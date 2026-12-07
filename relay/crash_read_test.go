package main

// T4143: the crash collector's read side. Reports go in through the real
// ingest route, exactly as upload.zig sends them, and come out through the
// read routes the loop's crash intake uses.

import (
	"bytes"
	"encoding/json"
	"io"
	"mime/multipart"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const testCrashReadKey = "read-secret-0123456789"

func newCrashReadServer(t *testing.T, mutate func(*Config)) (string, *Config) {
	t.Helper()
	ts, cfg := newCrashTestServer(t, func(c *Config) {
		c.CrashReadKey = testCrashReadKey
		if mutate != nil {
			mutate(c)
		}
	})
	return ts.URL, cfg
}

// postReport sends one minidump upload carrying the given text report.
func postReport(t *testing.T, base, release, report string) string {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	_ = mw.WriteField("sentry[release]", release)
	_ = mw.WriteField("sentry[tags][build_mode]", "ReleaseFast")
	fw, _ := mw.CreateFormFile("upload_file_minidump", "x.dmp")
	_, _ = fw.Write([]byte("MDMP-" + release))
	fw, _ = mw.CreateFormFile("report", "x.txt")
	_, _ = fw.Write([]byte(report))
	_ = mw.Close()
	resp, text := postCrash(t, base+"/api/1/minidump/?sentry_key="+testCrashKey, mw.FormDataContentType(), &buf)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("ingest status %d: %s", resp.StatusCode, text)
	}
	var reply struct{ ID string }
	_ = json.Unmarshal([]byte(text), &reply)
	return reply.ID
}

func getCrash(t *testing.T, url, key string) (int, []byte) {
	t.Helper()
	req, _ := http.NewRequest(http.MethodGet, url, nil)
	if key != "" {
		req.Header.Set("Authorization", "Bearer "+key)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("GET %s: %v", url, err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, b
}

type crashListReply struct {
	Reports []struct {
		ID       string
		Cursor   string
		Kind     string
		Received string
		Release  string
		Fields   map[string]string
		Files    []struct {
			Name string
			Size int64
		}
		Report string
	}
	Next string
	More bool
}

func listCrash(t *testing.T, url string) crashListReply {
	t.Helper()
	code, body := getCrash(t, url, testCrashReadKey)
	if code != http.StatusOK {
		t.Fatalf("list %s: status %d: %s", url, code, body)
	}
	var out crashListReply
	if err := json.Unmarshal(body, &out); err != nil {
		t.Fatalf("list reply %q: %v", body, err)
	}
	return out
}

func TestCrashReadListsReportsWithTheirReportText(t *testing.T) {
	base, _ := newCrashReadServer(t, nil)
	id := postReport(t, base, "ghoztty-windows@1.57.30", "kind=crash\r\ncode=0xC0000005\r\nmodule=ghoztty.exe+0x1A2B\r\n")
	got := listCrash(t, base+"/api/1/crash-reports/")
	if len(got.Reports) != 1 {
		t.Fatalf("reports = %d, want 1", len(got.Reports))
	}
	r := got.Reports[0]
	if r.ID != id || r.Kind != "minidump" || r.Release != "ghoztty-windows@1.57.30" {
		t.Fatalf("entry %+v", r)
	}
	if r.Fields["sentry[tags][build_mode]"] != "ReleaseFast" {
		t.Fatalf("fields %v lack the build mode", r.Fields)
	}
	if !strings.Contains(r.Report, "module=ghoztty.exe+0x1A2B") {
		t.Fatalf("report text not inline: %q", r.Report)
	}
	names := map[string]int64{}
	for _, f := range r.Files {
		names[f.Name] = f.Size
	}
	if names["minidump.dmp"] != int64(len("MDMP-ghoztty-windows@1.57.30")) {
		t.Fatalf("files %v lack the dump with its size", names)
	}
	if got.More || got.Next != r.Cursor {
		t.Fatalf("next=%q more=%v, want next=%q more=false", got.Next, got.More, r.Cursor)
	}
}

func TestCrashReadCursorPagesWithoutRepeatsOrGaps(t *testing.T) {
	base, _ := newCrashReadServer(t, nil)
	want := map[string]bool{}
	var posted []string
	for i := 0; i < 5; i++ {
		id := postReport(t, base, "ghoztty-windows@1.57.30", "code=0xC0000005\r\n")
		want[id] = true
		posted = append(posted, id)
	}
	var order []string
	seen := map[string]bool{}
	after := ""
	for pages := 0; ; pages++ {
		if pages > 5 {
			t.Fatal("pager did not terminate")
		}
		got := listCrash(t, base+"/api/1/crash-reports/?limit=2&after="+after)
		if len(got.Reports) > 2 {
			t.Fatalf("page of %d over limit 2", len(got.Reports))
		}
		for _, r := range got.Reports {
			if seen[r.ID] {
				t.Fatalf("report %s returned twice", r.ID)
			}
			seen[r.ID] = true
			order = append(order, r.ID)
		}
		after = got.Next
		if !got.More {
			break
		}
	}
	if len(seen) != len(want) {
		t.Fatalf("paged %d reports, stored %d", len(seen), len(want))
	}
	// Oldest first, even within one second (the five land in well under one).
	if strings.Join(order, ",") != strings.Join(posted, ",") {
		t.Fatalf("listing order %v, posted order %v", order, posted)
	}
	// A cursor past the end is an empty page that keeps its cursor.
	tail := listCrash(t, base+"/api/1/crash-reports/?after="+after)
	if len(tail.Reports) != 0 || tail.Next != after || tail.More {
		t.Fatalf("tail page %+v", tail)
	}
}

func TestCrashReadLimitIsCapped(t *testing.T) {
	base, _ := newCrashReadServer(t, nil)
	if code, _ := getCrash(t, base+"/api/1/crash-reports/?limit=0", testCrashReadKey); code != http.StatusBadRequest {
		t.Fatalf("limit=0 status %d, want 400", code)
	}
	if code, _ := getCrash(t, base+"/api/1/crash-reports/?limit=x", testCrashReadKey); code != http.StatusBadRequest {
		t.Fatalf("limit=x status %d, want 400", code)
	}
	for i := 0; i < 3; i++ {
		postReport(t, base, "ghoztty-windows@1.57.30", "code=1\r\n")
	}
	if got := listCrash(t, base+"/api/1/crash-reports/?limit=100000"); len(got.Reports) != 3 || got.More {
		t.Fatalf("huge limit: %d reports more=%v", len(got.Reports), got.More)
	}
}

func TestCrashReadNeedsTheSecretKeyNotTheIngestKey(t *testing.T) {
	base, _ := newCrashReadServer(t, nil)
	id := postReport(t, base, "ghoztty-windows@1.57.30", "code=1\r\n")
	for _, key := range []string{"", "wrong", testCrashKey} {
		if code, _ := getCrash(t, base+"/api/1/crash-reports/", key); code != http.StatusUnauthorized {
			t.Fatalf("list with key %q: status %d, want 401", key, code)
		}
		if code, _ := getCrash(t, base+"/api/1/crash-reports/"+id+"/minidump.dmp", key); code != http.StatusUnauthorized {
			t.Fatalf("file with key %q: status %d, want 401", key, code)
		}
	}
	// The ingest key in its own query form does not open the read side either.
	if code, _ := getCrash(t, base+"/api/1/crash-reports/?sentry_key="+testCrashKey, ""); code != http.StatusUnauthorized {
		t.Fatalf("sentry_key query: status %d, want 401", code)
	}
}

func TestCrashReadIsAbsentWithoutAKey(t *testing.T) {
	base, _ := newCrashReadServer(t, func(c *Config) { c.CrashReadKey = "" })
	if code, _ := getCrash(t, base+"/api/1/crash-reports/", testCrashReadKey); code != http.StatusNotFound {
		t.Fatalf("disabled list: status %d, want 404", code)
	}
	base2, _ := newCrashReadServer(t, nil)
	if code, _ := getCrash(t, base2+"/api/2/crash-reports/", testCrashReadKey); code != http.StatusNotFound {
		t.Fatalf("wrong project: status %d, want 404", code)
	}
}

func TestCrashReadServesOnlyListedFiles(t *testing.T) {
	base, _ := newCrashReadServer(t, nil)
	id := postReport(t, base, "ghoztty-windows@1.57.30", "code=1\r\n")
	code, body := getCrash(t, base+"/api/1/crash-reports/"+id+"/minidump.dmp", testCrashReadKey)
	if code != http.StatusOK || string(body) != "MDMP-ghoztty-windows@1.57.30" {
		t.Fatalf("dump: status %d body %q", code, body)
	}
	for _, path := range []string{
		id + "/meta.json",                         // stored, but not a listed part
		id + "/..%2f..%2fsecret",                  // traversal
		strings.Repeat("0", 32) + "/minidump.dmp", // no such report
		"NOTANID/minidump.dmp",
	} {
		if code, _ := getCrash(t, base+"/api/1/crash-reports/"+path, testCrashReadKey); code != http.StatusNotFound {
			t.Fatalf("%s: status %d, want 404", path, code)
		}
	}
}

func TestCrashReadListsAReportStoredBeforeReceivedNs(t *testing.T) {
	base, cfg := newCrashReadServer(t, nil)
	id := strings.Repeat("ab", 16)
	dir := filepath.Join(cfg.CrashDir, "20261201", id)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	meta := `{"id":"` + id + `","kind":"minidump","received":"2026-12-01T10:00:00Z","fields":{"sentry[release]":"ghoztty-windows@1.57.20"},"files":["minidump.dmp"]}`
	_ = os.WriteFile(filepath.Join(dir, "meta.json"), []byte(meta), 0o600)
	_ = os.WriteFile(filepath.Join(dir, "minidump.dmp"), []byte("MDMP"), 0o600)
	newer := postReport(t, base, "ghoztty-windows@1.57.30", "code=1\r\n")
	got := listCrash(t, base+"/api/1/crash-reports/")
	if len(got.Reports) != 2 || got.Reports[0].ID != id || got.Reports[1].ID != newer {
		t.Fatalf("legacy report not listed first: %+v", got.Reports)
	}
}
