package main

// Crash-report collector, read side (T4143).
//
// crash_ingest.go stores reports and, by design, never reads them back; the
// loop's crash intake (scripts/crash-intake.ps1) is what turns them into
// tasks. These two routes are how it reads them:
//
//	GET /api/{project}/crash-reports/?after=<cursor>&limit=<n>
//	    the stored reports, oldest first, each with its release, mode, kind,
//	    received time, stored files and the text report inline (the
//	    exception code and faulting module the intake groups by), plus the
//	    cursor to continue after. `more` says another page exists.
//	GET /api/{project}/crash-reports/{id}/{file}
//	    one stored file (the dump, for cdb), by the name the listing gave.
//
// Both authenticate with CRASH_READ_KEY as a Bearer token. That key is a
// SECRET held by the loop, unlike the ingest key every build carries, so a
// shipped build can write reports and never read anyone's. With the key unset
// both routes answer 404, like the ingest routes without theirs.
//
// Nothing here groups: a crash signature belongs to the reader, which can
// change how it groups without a relay deploy.

import (
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

const (
	crashReadDefaultLimit = 100
	crashReadMaxLimit     = 500
	// crashReportInlineMax bounds the text report carried inline. The client
	// writes a few hundred bytes; anything bigger is not one of ours.
	crashReportInlineMax = 16 << 10
)

type crashReadFile struct {
	Name string `json:"name"`
	Size int64  `json:"size"`
}

type crashReadEntry struct {
	ID       string            `json:"id"`
	Cursor   string            `json:"cursor"`
	Kind     string            `json:"kind"`
	Received string            `json:"received"`
	Release  string            `json:"release,omitempty"`
	Fields   map[string]string `json:"fields"`
	Files    []crashReadFile   `json:"files"`
	Report   string            `json:"report,omitempty"`
	dir      string
}

func (h *Handler) registerCrashRead(mux *http.ServeMux) {
	mux.HandleFunc("GET /api/{project}/crash-reports/{$}", h.handleCrashList)
	mux.HandleFunc("GET /api/{project}/crash-reports/{id}/{file}", h.handleCrashFile)
}

// crashReadAllowed answers 404 (disabled / wrong project) or 401 (bad key)
// itself and returns false; true means the request may read.
func (h *Handler) crashReadAllowed(w http.ResponseWriter, r *http.Request) bool {
	cfg := h.cfg
	if cfg.CrashReadKey == "" || r.PathValue("project") != cfg.CrashIngestProject {
		http.NotFound(w, r)
		return false
	}
	auth := r.Header.Get("Authorization")
	tok, ok := strings.CutPrefix(auth, "Bearer ")
	if !ok || subtle.ConstantTimeCompare([]byte(strings.TrimSpace(tok)), []byte(cfg.CrashReadKey)) != 1 {
		writeJSON(w, http.StatusUnauthorized, map[string]any{"detail": "bad read key"})
		return false
	}
	return true
}

// crashCursor orders reports by received time in nanoseconds, then id. The
// time is zero-padded to a fixed width, so the cursor compares as a plain
// string.
func crashCursor(receivedNs int64, id string) string { return fmt.Sprintf("%019d~%s", receivedNs, id) }

func isCrashID(s string) bool {
	if len(s) != 32 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// loadCrashEntries reads every stored report's meta.json. A directory without
// a readable meta (a report still being written, or a torn one) is skipped.
func loadCrashEntries(root string) []crashReadEntry {
	var out []crashReadEntry
	days, _ := os.ReadDir(root)
	for _, d := range days {
		if !d.IsDir() {
			continue
		}
		ids, _ := os.ReadDir(filepath.Join(root, d.Name()))
		for _, idEnt := range ids {
			if !idEnt.IsDir() || !isCrashID(idEnt.Name()) {
				continue
			}
			dir := filepath.Join(root, d.Name(), idEnt.Name())
			e, ok := readCrashEntry(dir, idEnt.Name())
			if ok {
				out = append(out, e)
			}
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Cursor < out[j].Cursor })
	return out
}

func readCrashEntry(dir, id string) (crashReadEntry, bool) {
	raw, err := os.ReadFile(filepath.Join(dir, "meta.json"))
	if err != nil {
		return crashReadEntry{}, false
	}
	var meta struct {
		ID       string `json:"id"`
		Kind     string `json:"kind"`
		Received string `json:"received"`
		// Absent on a report stored before T4143: its RFC3339 time stands in.
		ReceivedNs int64             `json:"received_ns"`
		Fields     map[string]string `json:"fields"`
		Files      []string          `json:"files"`
	}
	if json.Unmarshal(raw, &meta) != nil || meta.ID != id || meta.Received == "" {
		return crashReadEntry{}, false
	}
	ns := meta.ReceivedNs
	if ns <= 0 {
		t, err := time.Parse(time.RFC3339, meta.Received)
		if err != nil {
			return crashReadEntry{}, false
		}
		ns = t.UnixNano()
	}
	e := crashReadEntry{
		ID:       id,
		Cursor:   crashCursor(ns, id),
		Kind:     meta.Kind,
		Received: meta.Received,
		Release:  meta.Fields["sentry[release]"],
		Fields:   meta.Fields,
		Files:    []crashReadFile{},
		dir:      dir,
	}
	if e.Fields == nil {
		e.Fields = map[string]string{}
	}
	for _, f := range meta.Files {
		info, err := os.Stat(filepath.Join(dir, f))
		if err != nil {
			continue
		}
		e.Files = append(e.Files, crashReadFile{Name: f, Size: info.Size()})
		// The text report: upload.zig sends it as form part `report`, which
		// crashPartFileName stores as attachment-report.<ext>.
		if e.Report == "" && strings.HasPrefix(f, "attachment-report") && info.Size() <= crashReportInlineMax {
			if b, err := os.ReadFile(filepath.Join(dir, f)); err == nil {
				e.Report = string(b)
			}
		}
	}
	return e, true
}

func (h *Handler) handleCrashList(w http.ResponseWriter, r *http.Request) {
	if !h.crashReadAllowed(w, r) {
		return
	}
	q := r.URL.Query()
	limit := crashReadDefaultLimit
	if s := q.Get("limit"); s != "" {
		n, err := strconv.Atoi(s)
		if err != nil || n < 1 {
			writeJSON(w, http.StatusBadRequest, map[string]any{"detail": "limit must be a positive integer"})
			return
		}
		limit = min(n, crashReadMaxLimit)
	}
	after := q.Get("after")
	all := loadCrashEntries(h.cfg.CrashDir)
	start := sort.Search(len(all), func(i int) bool { return all[i].Cursor > after })
	page := all[start:]
	more := false
	if len(page) > limit {
		page, more = page[:limit], true
	}
	next := after
	if len(page) > 0 {
		next = page[len(page)-1].Cursor
	}
	if page == nil {
		page = []crashReadEntry{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"reports": page, "next": next, "more": more})
}

func (h *Handler) handleCrashFile(w http.ResponseWriter, r *http.Request) {
	if !h.crashReadAllowed(w, r) {
		return
	}
	id, file := r.PathValue("id"), r.PathValue("file")
	if !isCrashID(id) {
		http.NotFound(w, r)
		return
	}
	matches, _ := filepath.Glob(filepath.Join(h.cfg.CrashDir, "*", id))
	if len(matches) != 1 {
		http.NotFound(w, r)
		return
	}
	e, ok := readCrashEntry(matches[0], id)
	if !ok {
		http.NotFound(w, r)
		return
	}
	// Only a name the listing gave: the stored-files list is the allowlist,
	// so no path a client sends can reach outside the report's directory.
	var size int64 = -1
	for _, f := range e.Files {
		if f.Name == file {
			size = f.Size
		}
	}
	if size < 0 {
		http.NotFound(w, r)
		return
	}
	f, err := os.Open(filepath.Join(e.dir, file))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
	w.WriteHeader(http.StatusOK)
	_, _ = io.Copy(w, f)
}
