package main

// Crash-report collector (T4107): the relay's fallback for a Sentry project.
//
// Ghoztty's `+crash-report --send` (src/crash/upload.zig) speaks the two
// Sentry ingest endpoints without the Sentry SDK, so ANY server that answers
// them is a collector. This file makes the relay one:
//
//	POST /api/{project}/minidump/   multipart: the Windows .dmp as
//	                                `upload_file_minidump`, the text report and
//	                                log tail as further file parts, release and
//	                                tags as `sentry[...]` fields
//	POST /api/{project}/envelope/   a Mac Sentry envelope, the body as written
//
// Both authenticate with the DSN's PUBLIC key, as `?sentry_key=` (what
// upload.zig sends) or in an `X-Sentry-Auth` header (what the Sentry SDKs
// send). The key is baked into every shipped build, so it proves only "this
// came from a Ghoztty build"; what bounds abuse is the per-report size cap, the
// per-IP rate limit and the disk cap, each of which refuses BEFORE anything is
// kept.
//
// A report lands as one directory, CrashDir/<yyyymmdd>/<id>/, holding the
// parts as files plus meta.json. Nothing here symbolicates or reads a dump:
// the loop pulls the directory and runs its cdb recipe on it. The client IP is
// used for rate limiting only and is never written down.
//
// With CRASH_INGEST_KEY unset both routes answer 404, so a relay that has not
// opted in looks exactly like one that never had the feature.

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// crashIngest holds the collector's one piece of mutable state: a running
// total of the bytes under CrashDir, so the disk cap is not a directory walk
// per request. Seeded by one walk on the first request.
type crashIngest struct {
	mu     sync.Mutex
	seeded bool
	total  int64
}

func (h *Handler) registerCrashIngest(mux *http.ServeMux) {
	// `{$}` pins the exact path: `/api/1/minidump/x` is not a report.
	mux.HandleFunc("POST /api/{project}/minidump/{$}", func(w http.ResponseWriter, r *http.Request) {
		h.handleCrashIngest(w, r, "minidump")
	})
	mux.HandleFunc("POST /api/{project}/envelope/{$}", func(w http.ResponseWriter, r *http.Request) {
		h.handleCrashIngest(w, r, "envelope")
	})
}

// crashKeyFromRequest returns the public key a request authenticates with:
// the `sentry_key` query parameter, else `sentry_key=` inside X-Sentry-Auth.
func crashKeyFromRequest(r *http.Request) string {
	if k := r.URL.Query().Get("sentry_key"); k != "" {
		return k
	}
	auth := r.Header.Get("X-Sentry-Auth")
	auth = strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(auth), "Sentry"))
	for _, part := range strings.Split(auth, ",") {
		k, v, ok := strings.Cut(strings.TrimSpace(part), "=")
		if ok && strings.TrimSpace(k) == "sentry_key" {
			return strings.TrimSpace(v)
		}
	}
	return ""
}

func (h *Handler) handleCrashIngest(w http.ResponseWriter, r *http.Request, kind string) {
	cfg := h.cfg
	if cfg.CrashIngestKey == "" || r.PathValue("project") != cfg.CrashIngestProject {
		http.NotFound(w, r)
		return
	}
	key := crashKeyFromRequest(r)
	if subtle.ConstantTimeCompare([]byte(key), []byte(cfg.CrashIngestKey)) != 1 {
		writeJSON(w, http.StatusUnauthorized, map[string]any{"detail": "bad sentry_key"})
		return
	}
	if h.rl != nil {
		if ok, retry := h.rl.crash.Allow(clientIP(r)); !ok {
			setRetryAfter(w, retry)
			writeJSON(w, http.StatusTooManyRequests, map[string]any{"detail": "rate limited"})
			return
		}
	}
	if r.ContentLength > cfg.CrashMaxBytes {
		writeJSON(w, http.StatusRequestEntityTooLarge, map[string]any{"detail": "report too large"})
		return
	}
	if !h.crash.hasRoom(cfg.CrashDir, cfg.CrashMaxTotalBytes) {
		h.logger.Warn("crash ingest: disk cap reached; refusing", "cap", cfg.CrashMaxTotalBytes)
		writeJSON(w, http.StatusInsufficientStorage, map[string]any{"detail": "collector full"})
		return
	}

	id, err := newCrashID()
	if err != nil {
		http.Error(w, "internal error", http.StatusInternalServerError)
		return
	}
	now := time.Now().UTC()
	dir := filepath.Join(cfg.CrashDir, now.Format("20060102"), id)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		h.logger.Error("crash ingest: mkdir", "err", err)
		http.Error(w, "internal error", http.StatusInternalServerError)
		return
	}

	body := http.MaxBytesReader(w, r.Body, cfg.CrashMaxBytes)
	meta := map[string]any{
		"id":       id,
		"kind":     kind,
		"received": now.Format(time.RFC3339),
		// The read side's order (crash_read.go): RFC3339 is whole seconds,
		// and two reports in one second must still have a latest.
		"received_ns": now.UnixNano(),
		"user_agent":  r.Header.Get("User-Agent"),
		"fields":      map[string]string{},
		"files":       []string{},
		"content_len": r.ContentLength,
	}
	var written int64
	switch kind {
	case "envelope":
		written, err = writeCrashFile(filepath.Join(dir, "envelope.bin"), body)
		if err == nil {
			meta["files"] = []string{"envelope.bin"}
		}
	default:
		written, err = h.saveMinidumpParts(dir, r, body, meta)
	}
	if err != nil {
		_ = os.RemoveAll(dir)
		var tooBig *http.MaxBytesError
		switch {
		case errors.As(err, &tooBig):
			writeJSON(w, http.StatusRequestEntityTooLarge, map[string]any{"detail": "report too large"})
		case errors.Is(err, errBadCrashBody):
			writeJSON(w, http.StatusBadRequest, map[string]any{"detail": err.Error()})
		default:
			h.logger.Error("crash ingest: store", "err", err)
			http.Error(w, "internal error", http.StatusInternalServerError)
		}
		return
	}
	metaBytes, _ := json.MarshalIndent(meta, "", "  ")
	if _, err := writeCrashFile(filepath.Join(dir, "meta.json"), strings.NewReader(string(metaBytes))); err != nil {
		_ = os.RemoveAll(dir)
		http.Error(w, "internal error", http.StatusInternalServerError)
		return
	}
	h.crash.add(written + int64(len(metaBytes)))
	h.logger.Info("crash ingest: report received", "id", id, "kind", kind, "bytes", written)
	writeJSON(w, http.StatusOK, map[string]any{"id": id})
}

var errBadCrashBody = errors.New("malformed minidump upload")

// saveMinidumpParts streams a multipart minidump upload to disk: file parts as
// files (the dump always as minidump.dmp), text fields into meta["fields"].
// A body without an `upload_file_minidump` part is refused, as Sentry does.
func (h *Handler) saveMinidumpParts(dir string, r *http.Request, body io.Reader, meta map[string]any) (int64, error) {
	r.Body = io.NopCloser(body)
	mr, err := r.MultipartReader()
	if err != nil {
		return 0, errBadCrashBody
	}
	fields := map[string]string{}
	var files []string
	var total int64
	sawDump := false
	for {
		part, err := mr.NextPart()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			var tooBig *http.MaxBytesError
			if errors.As(err, &tooBig) {
				return 0, err
			}
			return 0, errBadCrashBody
		}
		name := part.FormName()
		if part.FileName() == "" {
			// A text field: small by nature, so cap it rather than trust it.
			v, err := io.ReadAll(io.LimitReader(part, 4096))
			if err != nil {
				return 0, err
			}
			if len(fields) < 64 && name != "" {
				fields[name] = string(v)
			}
			continue
		}
		file := crashPartFileName(name, part.FileName())
		if name == "upload_file_minidump" {
			file = "minidump.dmp"
			sawDump = true
		}
		if containsString(files, file) {
			return 0, errBadCrashBody
		}
		n, err := writeCrashFile(filepath.Join(dir, file), part)
		if err != nil {
			return 0, err
		}
		total += n
		files = append(files, file)
	}
	if !sawDump {
		return 0, errBadCrashBody
	}
	meta["fields"] = fields
	meta["files"] = files
	return total, nil
}

// crashPartFileName names an attachment on disk from its form name and the
// client's file name, reduced to a safe character set: nothing a client sends
// may pick a path.
func crashPartFileName(form, filename string) string {
	ext := strings.ToLower(filepath.Ext(filename))
	clean := func(s string, max int) string {
		var b strings.Builder
		for _, c := range s {
			if b.Len() >= max {
				break
			}
			switch {
			case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9', c == '-', c == '_':
				b.WriteRune(c)
			default:
				b.WriteByte('_')
			}
		}
		return b.String()
	}
	base := clean(form, 40)
	if base == "" {
		base = "part"
	}
	if e := clean(strings.TrimPrefix(ext, "."), 8); e != "" {
		return "attachment-" + base + "." + e
	}
	return "attachment-" + base
}

func containsString(xs []string, x string) bool {
	for _, s := range xs {
		if s == x {
			return true
		}
	}
	return false
}

func writeCrashFile(path string, src io.Reader) (int64, error) {
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return 0, err
	}
	n, err := io.Copy(f, src)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	return n, err
}

// newCrashID is a Sentry-shaped event id: 32 lowercase hex digits.
func newCrashID() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return hex.EncodeToString(b[:]), nil
}

// hasRoom reports whether CrashDir is under its cap, seeding the running total
// with one walk the first time it is asked.
func (c *crashIngest) hasRoom(dir string, limit int64) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	if !c.seeded {
		c.total = dirSize(dir)
		c.seeded = true
	}
	return limit <= 0 || c.total < limit
}

func (c *crashIngest) add(n int64) {
	c.mu.Lock()
	c.total += n
	c.mu.Unlock()
}

func dirSize(dir string) int64 {
	var total int64
	_ = filepath.WalkDir(dir, func(_ string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if !d.IsDir() {
			if info, err := d.Info(); err == nil {
				total += info.Size()
			}
		}
		return nil
	})
	return total
}
