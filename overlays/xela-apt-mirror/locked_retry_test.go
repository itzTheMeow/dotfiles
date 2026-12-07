package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"sort"
	"sync"
	"testing"
	"time"
)

func TestSelectLockedRetry(t *testing.T) {
	keys := []string{"a", "b", "c", "d", "e", "f", "g", "h", "i", "j"}

	// 10 keys with n=3: runs of 3/3/3/1 cover the set exactly once, then
	// the cycle restarts
	seen := map[string]bool{}
	offset := 0
	for run := 0; run < 4; run++ {
		sel, next := selectLockedRetry(keys, 3, offset)
		if len(sel) != 3 && !(run == 3 && len(sel) == 1) {
			t.Fatalf("run %d: selected %d keys, unexpected", run, len(sel))
		}
		for k := range sel {
			if seen[k] {
				t.Fatalf("run %d re-selected %q within one cycle", run, k)
			}
			seen[k] = true
		}
		offset = next
	}
	if !seen["j"] || len(seen) != 10 {
		t.Fatalf("cycle covered %d/10 keys", len(seen))
	}
	// the cycle restarts from the beginning
	sel, next := selectLockedRetry(keys, 3, offset)
	if next != 3 || !sel["a"] || !sel["c"] || sel["j"] {
		t.Fatalf("post-cycle run wrong: next=%d sel=%v", next, sel)
	}

	// offset beyond the list length normalizes (start wraps to 7)
	sel, next = selectLockedRetry(keys, 3, 37)
	if next != 0 || len(sel) != 3 || !sel["h"] || !sel["i"] || !sel["j"] {
		t.Fatalf("offset 37: next=%d sel=%v", next, sel)
	}

	// n >= len selects everything and resets
	sel, next = selectLockedRetry(keys, 10, 4)
	if next != 0 || len(sel) != 10 {
		t.Fatalf("n=len: next=%d len(sel)=%d", next, len(sel))
	}

	// n <= 0 is the legacy escape hatch: everything, offset reset
	sel, next = selectLockedRetry(keys, 0, 7)
	if next != 0 || len(sel) != 10 {
		t.Fatalf("n=0: next=%d len(sel)=%d", next, len(sel))
	}

	// empty list
	if sel, next := selectLockedRetry(nil, 3, 2); len(sel) != 0 || next != 0 {
		t.Fatalf("empty keys: sel=%v next=%d", sel, next)
	}
}

// lockedTestServer serves a synthetic repo whose debs all answer 403, so
// every fresh-plan deb ends up locked, and records which deb paths each
// sync actually requested
type lockedTestServer struct {
	mu    sync.Mutex
	hits  map[string]int
	files []string
}

func (s *lockedTestServer) requested() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]string, 0, len(s.hits))
	for k := range s.hits {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

func (s *lockedTestServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	switch r.URL.Path {
	case "/Release":
		fmt.Fprint(w, "Origin: test\nLabel: test\nSuite: stable\nCodename: stable\nComponents: main\nArchitectures: iphoneos-arm\n")
	case "/Packages":
		for _, f := range s.files {
			fmt.Fprintf(w, "Package: pkg%s\nVersion: 1.0\nArchitecture: iphoneos-arm\nFilename: %s\nSize: 100\nMD5sum: 00000000000000000000000000000000\nSHA256: 0000000000000000000000000000000000000000000000000000000000000000\n\n", f, f)
		}
	default:
		if filepath.Ext(r.URL.Path) == ".deb" {
			s.mu.Lock()
			s.hits[r.URL.Path]++
			s.mu.Unlock()
			w.WriteHeader(http.StatusForbidden) // "paid"
			return
		}
		http.NotFound(w, r)
	}
}

func TestLockedRetryRotation(t *testing.T) {
	const total = 40
	srvH := &lockedTestServer{hits: map[string]int{}}
	for i := 0; i < total; i++ {
		srvH.files = append(srvH.files, fmt.Sprintf("debs/pkg%02d.deb", i))
	}
	srv := httptest.NewServer(srvH)
	defer srv.Close()

	cfg := &Config{
		DataDir:   t.TempDir(),
		PublicURL: srv.URL,
		Repos:     []RepoConfig{{URL: srv.URL, Name: "lockedtest"}},
	}
	repo := cfg.Repos[0]

	seen := map[string]bool{} // deb paths requested across all runs
	for run := 0; run < 4; run++ {
		srvH.mu.Lock()
		srvH.hits = map[string]int{}
		srvH.mu.Unlock()

		man := syncOne(cfg, repo, time.Now())
		if man.Status != statusSynced {
			t.Fatalf("run %d: status %s (error: %s)", run, man.Status, man.Error)
		}
		if man.Debs != total || man.OK != 0 || len(man.Locked) != total {
			t.Fatalf("run %d: debs=%d ok=%d locked=%d", run, man.Debs, man.OK, len(man.Locked))
		}
		req := srvH.requested()
		// run 0 attempts everything fresh; the rotation runs pick 16/16/8
		want := []int{total, 16, 16, 8}[run]
		if len(req) != want {
			t.Fatalf("run %d: %d deb requests, want %d", run, len(req), want)
		}
		// the no-repeat window starts at the first rotation run (run 0's
		// fresh attempts legitimately touch everything locked)
		if run >= 1 {
			for _, p := range req {
				if seen[p] {
					t.Fatalf("run %d re-requested %q within one cycle", run, p)
				}
				seen[p] = true
			}
		}
		if got := man.LockedRetryOffset; got != []int{0, 16, 32, 0}[run] {
			t.Fatalf("run %d: lockedRetryOffset=%d", run, got)
		}
	}
	if len(seen) != total {
		t.Fatalf("rotation cycle covered %d/%d locked debs", len(seen), total)
	}
}

func TestLockedRetryLegacyUnlimited(t *testing.T) {
	t.Setenv("APTM_LOCKED_RETRY", "0")
	const total = 20
	srvH := &lockedTestServer{hits: map[string]int{}}
	for i := 0; i < total; i++ {
		srvH.files = append(srvH.files, fmt.Sprintf("debs/pkg%02d.deb", i))
	}
	srv := httptest.NewServer(srvH)
	defer srv.Close()

	cfg := &Config{
		DataDir:   t.TempDir(),
		PublicURL: srv.URL,
		Repos:     []RepoConfig{{URL: srv.URL, Name: "legacy"}},
	}
	repo := cfg.Repos[0]

	syncOne(cfg, repo, time.Now())
	srvH.mu.Lock()
	srvH.hits = map[string]int{}
	srvH.mu.Unlock()

	// n=0 disables the cap: every locked deb is re-requested every run
	man := syncOne(cfg, repo, time.Now())
	if req := srvH.requested(); len(req) != total {
		t.Fatalf("legacy mode: %d deb requests, want %d", len(req), total)
	}
	if man.LockedRetryOffset != 0 {
		t.Fatalf("legacy mode: offset %d, want 0", man.LockedRetryOffset)
	}
}
