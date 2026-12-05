package main

// T4107: the relay as a crash collector. Every test drives the real mux over
// HTTP, with request bodies shaped exactly like src/crash/upload.zig's.

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const testCrashKey = "0123456789abcdef0123456789abcdef"

func newCrashTestServer(t *testing.T, mutate func(*Config)) (*httptest.Server, *Config) {
	t.Helper()
	state := t.TempDir()
	cfg := &Config{
		ListenAddr:         "127.0.0.1:0",
		StateDir:           state,
		CrashIngestKey:     testCrashKey,
		CrashIngestProject: "1",
		CrashDir:           filepath.Join(state, "crash"),
		CrashMaxBytes:      1 << 20,
		CrashMaxTotalBytes: 1 << 30,
		RateCrashPerMin:    0,
	}
	if mutate != nil {
		mutate(cfg)
	}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	auth, err := NewAuthenticator(context.Background(), cfg, logger)
	if err != nil {
		t.Fatalf("NewAuthenticator: %v", err)
	}
	store, err := LoadStore(cfg.DBPath(), cfg.DevicesPath(), logger)
	if err != nil {
		t.Fatalf("LoadStore: %v", err)
	}
	// Close the store after the server (cleanups run last-first), or Windows
	// cannot delete the temp dir under the still-open database.
	t.Cleanup(func() { _ = store.Close() })
	h := NewHandler(cfg, auth, store, NewDirectory(logger), logger)
	mux := http.NewServeMux()
	h.Register(mux)
	ts := httptest.NewServer(mux)
	t.Cleanup(ts.Close)
	return ts, cfg
}

// minidumpBody builds the multipart body upload.zig's writeMinidumpBody does.
func minidumpBody(t *testing.T, dump []byte, withDump bool) (string, *bytes.Buffer) {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	_ = mw.WriteField("sentry[release]", "ghoztty-windows@1.57.19")
	_ = mw.WriteField("sentry[platform]", "native")
	_ = mw.WriteField("sentry[tags][os]", "windows")
	if withDump {
		fw, _ := mw.CreateFormFile("upload_file_minidump", "20261205-1234.dmp")
		_, _ = fw.Write(dump)
	}
	fw, _ := mw.CreateFormFile("report", "20261205-1234.txt")
	_, _ = fw.Write([]byte("build=1.57.19\n"))
	fw, _ = mw.CreateFormFile("log", "../../etc/passwd.log")
	_, _ = fw.Write([]byte("tail\n"))
	_ = mw.Close()
	return mw.FormDataContentType(), &buf
}

func postCrash(t *testing.T, url, ctype string, body io.Reader) (*http.Response, string) {
	t.Helper()
	resp, err := http.Post(url, ctype, body)
	if err != nil {
		t.Fatalf("POST %s: %v", url, err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp, string(b)
}

func reportDirs(t *testing.T, cfg *Config) []string {
	t.Helper()
	var dirs []string
	days, _ := os.ReadDir(cfg.CrashDir)
	for _, d := range days {
		ids, _ := os.ReadDir(filepath.Join(cfg.CrashDir, d.Name()))
		for _, id := range ids {
			dirs = append(dirs, filepath.Join(cfg.CrashDir, d.Name(), id.Name()))
		}
	}
	return dirs
}

func TestCrashIngestMinidumpStoresEveryPart(t *testing.T) {
	ts, cfg := newCrashTestServer(t, nil)
	dump := append([]byte("MDMP"), bytes.Repeat([]byte{0xAB}, 4096)...)
	ctype, body := minidumpBody(t, dump, true)
	resp, text := postCrash(t, ts.URL+"/api/1/minidump/?sentry_key="+testCrashKey, ctype, body)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status %d: %s", resp.StatusCode, text)
	}
	var reply struct{ ID string }
	if err := json.Unmarshal([]byte(text), &reply); err != nil || len(reply.ID) != 32 {
		t.Fatalf("reply %q is not {\"id\":<32 hex>}", text)
	}
	dirs := reportDirs(t, cfg)
	if len(dirs) != 1 || filepath.Base(dirs[0]) != reply.ID {
		t.Fatalf("report dirs %v, want one named %s", dirs, reply.ID)
	}
	got, err := os.ReadFile(filepath.Join(dirs[0], "minidump.dmp"))
	if err != nil || !bytes.Equal(got, dump) {
		t.Fatalf("minidump.dmp not stored byte for byte (err %v, %d bytes)", err, len(got))
	}
	if b, err := os.ReadFile(filepath.Join(dirs[0], "attachment-report.txt")); err != nil || string(b) != "build=1.57.19\n" {
		t.Fatalf("text report not stored: %v %q", err, b)
	}
	// The client's file name never picks a path: only the extension survives.
	if _, err := os.Stat(filepath.Join(dirs[0], "attachment-log.log")); err != nil {
		t.Fatalf("log part not stored under its sanitized name: %v", err)
	}
	var meta struct {
		Kind   string
		Fields map[string]string
		Files  []string
	}
	mb, _ := os.ReadFile(filepath.Join(dirs[0], "meta.json"))
	if err := json.Unmarshal(mb, &meta); err != nil {
		t.Fatalf("meta.json: %v", err)
	}
	if meta.Kind != "minidump" || meta.Fields["sentry[release]"] != "ghoztty-windows@1.57.19" || len(meta.Files) != 3 {
		t.Fatalf("meta = %+v", meta)
	}
	if strings.Contains(string(mb), "127.0.0.1") {
		t.Fatalf("meta.json records the client IP: %s", mb)
	}
}

func TestCrashIngestEnvelopeAndAuthHeader(t *testing.T) {
	ts, cfg := newCrashTestServer(t, nil)
	env := "{\"event_id\":\"abc\"}\n{\"type\":\"event\"}\n{}\n"
	req, _ := http.NewRequest("POST", ts.URL+"/api/1/envelope/", strings.NewReader(env))
	req.Header.Set("X-Sentry-Auth", "Sentry sentry_version=7, sentry_key="+testCrashKey+", sentry_client=x/1")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status %d", resp.StatusCode)
	}
	dirs := reportDirs(t, cfg)
	if len(dirs) != 1 {
		t.Fatalf("dirs %v", dirs)
	}
	if b, _ := os.ReadFile(filepath.Join(dirs[0], "envelope.bin")); string(b) != env {
		t.Fatalf("envelope not stored verbatim: %q", b)
	}
}

func TestCrashIngestRefusals(t *testing.T) {
	ts, cfg := newCrashTestServer(t, nil)
	dump := []byte("MDMP")
	cases := []struct {
		name string
		url  string
		with bool
		want int
	}{
		{"wrong key", "/api/1/minidump/?sentry_key=nope", true, http.StatusUnauthorized},
		{"no key", "/api/1/minidump/", true, http.StatusUnauthorized},
		{"wrong project", "/api/2/minidump/?sentry_key=" + testCrashKey, true, http.StatusNotFound},
		{"path under the endpoint", "/api/1/minidump/x?sentry_key=" + testCrashKey, true, http.StatusNotFound},
		{"no dump part", "/api/1/minidump/?sentry_key=" + testCrashKey, false, http.StatusBadRequest},
	}
	for _, c := range cases {
		ctype, body := minidumpBody(t, dump, c.with)
		resp, text := postCrash(t, ts.URL+c.url, ctype, body)
		if resp.StatusCode != c.want {
			t.Errorf("%s: status %d (%s), want %d", c.name, resp.StatusCode, text, c.want)
		}
	}
	if dirs := reportDirs(t, cfg); len(dirs) != 0 {
		t.Fatalf("a refused report left a directory behind: %v", dirs)
	}
}

func TestCrashIngestDisabledWithoutKey(t *testing.T) {
	ts, _ := newCrashTestServer(t, func(c *Config) { c.CrashIngestKey = "" })
	ctype, body := minidumpBody(t, []byte("MDMP"), true)
	resp, _ := postCrash(t, ts.URL+"/api/1/minidump/?sentry_key=", ctype, body)
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status %d, want 404 while the collector is off", resp.StatusCode)
	}
}

func TestCrashIngestCaps(t *testing.T) {
	t.Run("size", func(t *testing.T) {
		ts, cfg := newCrashTestServer(t, func(c *Config) { c.CrashMaxBytes = 2048 })
		ctype, body := minidumpBody(t, bytes.Repeat([]byte{1}, 8192), true)
		resp, _ := postCrash(t, ts.URL+"/api/1/minidump/?sentry_key="+testCrashKey, ctype, body)
		if resp.StatusCode != http.StatusRequestEntityTooLarge {
			t.Fatalf("status %d, want 413", resp.StatusCode)
		}
		if dirs := reportDirs(t, cfg); len(dirs) != 0 {
			t.Fatalf("an oversized report left %v", dirs)
		}
	})
	t.Run("disk", func(t *testing.T) {
		ts, _ := newCrashTestServer(t, func(c *Config) { c.CrashMaxTotalBytes = 100 })
		url := ts.URL + "/api/1/minidump/?sentry_key=" + testCrashKey
		ctype, body := minidumpBody(t, bytes.Repeat([]byte{1}, 512), true)
		if resp, text := postCrash(t, url, ctype, body); resp.StatusCode != http.StatusOK {
			t.Fatalf("first report: %d %s", resp.StatusCode, text)
		}
		ctype, body = minidumpBody(t, []byte("MDMP"), true)
		if resp, _ := postCrash(t, url, ctype, body); resp.StatusCode != http.StatusInsufficientStorage {
			t.Fatalf("over the disk cap: status %d, want 507", resp.StatusCode)
		}
	})
	t.Run("rate", func(t *testing.T) {
		ts, _ := newCrashTestServer(t, func(c *Config) { c.RateCrashPerMin = 1 })
		url := ts.URL + "/api/1/minidump/?sentry_key=" + testCrashKey
		ctype, body := minidumpBody(t, []byte("MDMP"), true)
		postCrash(t, url, ctype, body)
		ctype, body = minidumpBody(t, []byte("MDMP"), true)
		if resp, _ := postCrash(t, url, ctype, body); resp.StatusCode != http.StatusTooManyRequests {
			t.Fatalf("second report in a minute: status %d, want 429", resp.StatusCode)
		}
	})
}
