package main

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestRetryAfterParsing(t *testing.T) {
	for raw, want := range map[string]time.Duration{
		"":                              0,
		"120":                           120 * time.Second,
		"  30 ":                         30 * time.Second,
		"0":                             0,
		"-5":                            0,
		"abc":                           0,
		"Wed, 21 Oct 2015 07:28:00 GMT": 0, // past date
	} {
		if got := retryAfter(raw); got != want {
			t.Errorf("retryAfter(%q) = %v, want %v", raw, got, want)
		}
	}
	// a future HTTP-date parses into a positive duration
	future := time.Now().Add(2 * time.Minute).UTC().Format(http.TimeFormat)
	if got := retryAfter(future); got <= 0 || got > 3*time.Minute {
		t.Errorf("retryAfter(future date) = %v", got)
	}
}

// newTestFetcher builds a Fetcher with tiny rate knobs for fast tests
func newTestFetcher(t *testing.T, base, max time.Duration, attempts int) *Fetcher {
	t.Helper()
	return &Fetcher{
		client:       &http.Client{Timeout: 10 * time.Second},
		ua:           "test",
		allowed:      map[string]bool{},
		throttle:     map[string]*hostThrottle{},
		rateBase:     base,
		rateMax:      max,
		rateAttempts: attempts,
	}
}

func TestPenalizeEscalation(t *testing.T) {
	f := newTestFetcher(t, time.Second, 8*time.Second, 3)
	host := "upstream.test"
	for i := 1; i <= 4; i++ {
		f.penalize(host, 0)
		th := f.throttle[host]
		want := time.Duration(1<<uint(i-1)) * time.Second // 1,2,4,8 (capped)
		if want > 8*time.Second {
			want = 8 * time.Second
		}
		rem := time.Until(th.cooldownUntil)
		if rem <= want-time.Second/2 || rem > want+time.Second {
			t.Errorf("penalize %d: cooldown %v, want ~%v", i, rem, want)
		}
		if th.strikes != i {
			t.Errorf("penalize %d: strikes = %d", i, th.strikes)
		}
	}
	// a Retry-After larger than the penalty wins, still capped at rateMax
	f2 := newTestFetcher(t, time.Second, 8*time.Second, 3)
	f2.penalize(host, 30*time.Second)
	if rem := time.Until(f2.throttle[host].cooldownUntil); rem > 8*time.Second+time.Second {
		t.Errorf("retry-after not capped: %v", rem)
	}
	// reward clears the state
	f.reward(host)
	if _, ok := f.throttle[host]; ok {
		t.Error("reward did not clear throttle state")
	}
}

// constant429 answers every request with 429 (+ optional Retry-After) and
// counts hits
type constant429 struct {
	retryAfter string
	hits       atomic.Int64
}

func (h *constant429) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	h.hits.Add(1)
	if h.retryAfter != "" {
		w.Header().Set("Retry-After", h.retryAfter)
	}
	w.WriteHeader(http.StatusTooManyRequests)
}

func TestDoRateLimitExhaustion(t *testing.T) {
	// 429 with no retries budget (retries=0): the extended rate budget of 2
	// allows 3 total attempts, then the error classifies as ErrRateLimited
	h := &constant429{}
	srv := httptest.NewServer(h)
	defer srv.Close()
	f := newTestFetcher(t, time.Millisecond, 5*time.Millisecond, 2)
	f.allowHost(srv.Listener.Addr().String())
	start := time.Now()
	_, err := f.do(http.MethodGet, srv.URL+"/x", "", 0)
	if !errors.Is(err, ErrRateLimited) {
		t.Fatalf("want ErrRateLimited, got %v", err)
	}
	if hits := h.hits.Load(); hits != 3 {
		t.Errorf("rate attempts = %d hits, want 3", hits)
	}
	if elapsed := time.Since(start); elapsed > 2*time.Second {
		t.Errorf("rate path took %v: linear backoff leaking into cooldown pacing?", elapsed)
	}
}

func TestDoRateLimitRecovers(t *testing.T) {
	// 429 twice (with Retry-After honored), then success; the extended
	// budget must carry the call through
	var hits atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if hits.Add(1) <= 2 {
			w.Header().Set("Retry-After", "0") // zero: parse to no hint
			w.WriteHeader(http.StatusTooManyRequests)
			return
		}
		w.WriteHeader(http.StatusOK)
	}))
	defer srv.Close()
	f := newTestFetcher(t, 5*time.Millisecond, 20*time.Millisecond, 3)
	f.allowHost(srv.Listener.Addr().String())
	resp, err := f.do(http.MethodGet, srv.URL+"/x", "", 0)
	if err != nil {
		t.Fatalf("expected recovery, got %v", err)
	}
	resp.Body.Close()
	if hits.Load() != 3 {
		t.Errorf("hits = %d, want 3", hits.Load())
	}
	// success clears the host throttle
	if _, ok := f.throttle[srv.Listener.Addr().String()]; ok {
		t.Error("reward did not clear throttle state")
	}
}

func TestDoNotFoundUnaffected(t *testing.T) {
	// 404 is terminal: returned immediately, no retry, error class kept
	var hits atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		w.WriteHeader(http.StatusNotFound)
	}))
	defer srv.Close()
	f := newTestFetcher(t, time.Millisecond, 5*time.Millisecond, 5)
	f.allowHost(srv.Listener.Addr().String())
	_, err := f.do(http.MethodGet, srv.URL+"/x", "", 1)
	if !errors.Is(err, ErrNotFound) {
		t.Fatalf("want ErrNotFound, got %v", err)
	}
	if hits.Load() != 1 {
		t.Errorf("hits = %d, want 1 (404 not retried)", hits.Load())
	}
}

// concurrent workers must not pile onto a throttled host: while one waits
// out the cooldown, others wait the same absolute deadline, not their own
func TestWaitHostShared(t *testing.T) {
	f := newTestFetcher(t, 300*time.Millisecond, time.Second, 1)
	host := "shared.test"
	f.penalize(host, 0)
	var wg sync.WaitGroup
	start := time.Now()
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			f.waitHost(host)
		}()
	}
	wg.Wait()
	if elapsed := time.Since(start); elapsed < 200*time.Millisecond {
		t.Errorf("waitHost returned after %v; cooldown not honored", elapsed)
	}
	if elapsed := time.Since(start); elapsed > 2*time.Second {
		t.Errorf("waitHost took %v; cooldowns stacking per-caller?", elapsed)
	}
}
