package main

import (
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

var (
	ErrNotFound    = errors.New("http 404")
	ErrLocked      = errors.New("http 4xx locked")
	ErrRateLimited = errors.New("http 429 rate limited")
)

// hostThrottle is the shared rate-limit state for one upstream host: when
// requests to it must pause until, and how many consecutive 429/503
// responses have been seen (drives the escalating cooldown)
type hostThrottle struct {
	cooldownUntil time.Time
	strikes       int
}

type Fetcher struct {
	client *http.Client
	ua     string
	// allowed exempts operator-configured upstream hosts from internal-host
	// screening (requests and redirects); never seed it with URLs derived
	// from upstream (repo content) — those stay screened
	allowed map[string]bool

	mu       sync.Mutex
	throttle map[string]*hostThrottle
	// rate knobs: cooldown starts at rateBase and doubles per consecutive
	// strike, capped at rateMax; a request whose failure is a rate limit
	// gets up to rateAttempts retries (instead of the caller's budget),
	// paced entirely by the host cooldown
	rateBase     time.Duration
	rateMax      time.Duration
	rateAttempts int
}

func NewFetcher(insecure bool) *Fetcher {
	t := http.DefaultTransport.(*http.Transport).Clone()
	if insecure {
		cfg := t.TLSClientConfig
		if cfg == nil {
			cfg = new(tls.Config)
		}
		clone := cfg.Clone()
		clone.InsecureSkipVerify = true
		t.TLSClientConfig = clone
	}
	f := &Fetcher{
		ua:           "xela-apt-mirror/1.0",
		allowed:      map[string]bool{},
		throttle:     map[string]*hostThrottle{},
		rateBase:     envDuration("APTM_RATE_BASE", 15*time.Second),
		rateMax:      envDuration("APTM_RATE_MAX", 5*time.Minute),
		rateAttempts: envInt("APTM_RATE_ATTEMPTS", 5),
	}
	// closed over so CheckRedirect sees later allowHost calls
	f.client = &http.Client{
		Transport: t,
		Timeout:   envDuration("APTM_CLIENT_TIMEOUT", 120*time.Second),
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 10 {
				return fmt.Errorf("too many redirects")
			}
			if req.URL.Scheme != "http" && req.URL.Scheme != "https" {
				return fmt.Errorf("redirect to non-http scheme %q", req.URL.Scheme)
			}
			// same exemption as initial requests: an operator-configured
			// internal upstream may legitimately redirect to itself
			// (http->https, trailing slash); content-derived URLs stay
			// screened
			if f.blockedHost(req.URL.Host) {
				return fmt.Errorf("redirect to internal host %q", req.URL.Host)
			}
			return nil
		},
	}
	return f
}

// allowHost exempts one host (with port if present) from internal-host
// screening on requests and redirects. Call it only for hosts the operator
// configured as an upstream — a repo legitimately served from a LAN host
// must keep working. Check with the exact lowercased "host[:port]" form.
func (f *Fetcher) allowHost(host string) {
	f.allowed[strings.ToLower(host)] = true
}

// blockedHost reports whether host must not be contacted: it is internal
// (literal IP, localhost, or — for names — resolving to internal addresses,
// best-effort against DNS rebinding) and not the operator-configured
// upstream. Non-internal hosts return false without any lookup.
func (f *Fetcher) blockedHost(host string) bool {
	if !screenInternal(host) {
		return false
	}
	return !f.allowed[strings.ToLower(host)]
}

// waitHost blocks until the host's rate-limit cooldown expires; all callers
// (deb workers, depictions, icons) share one cooldown per host, so a
// throttled upstream pauses every worker together instead of each hammering
// independently
func (f *Fetcher) waitHost(host string) {
	f.mu.Lock()
	var wait time.Duration
	if th := f.throttle[host]; th != nil {
		if d := time.Until(th.cooldownUntil); d > 0 {
			wait = d
		}
	}
	f.mu.Unlock()
	if wait > 0 {
		time.Sleep(wait)
	}
}

// penalize records a 429/503 for the host: the cooldown escalates per
// consecutive strike (rateBase × 2^(strikes-1), capped at rateMax), but a
// larger Retry-After from the server always wins; the cooldown is capped at
// rateMax so a hostile Retry-After cannot stall a run indefinitely
func (f *Fetcher) penalize(host string, retryAfter time.Duration) {
	f.mu.Lock()
	defer f.mu.Unlock()
	th := f.throttle[host]
	if th == nil {
		th = &hostThrottle{}
		f.throttle[host] = th
	}
	th.strikes++
	penalty := f.rateBase
	for i := 1; i < th.strikes && penalty < f.rateMax; i++ {
		penalty *= 2
	}
	if penalty > f.rateMax {
		penalty = f.rateMax
	}
	cool := retryAfter
	if penalty > cool {
		cool = penalty
	}
	if cool > f.rateMax {
		cool = f.rateMax
	}
	if until := time.Now().Add(cool); until.After(th.cooldownUntil) {
		th.cooldownUntil = until
	}
}

// reward clears a host's rate state after a successful response
func (f *Fetcher) reward(host string) {
	f.mu.Lock()
	delete(f.throttle, host)
	f.mu.Unlock()
}

// retryAfter parses a Retry-After header value: a second count or an
// HTTP-date; anything else (including a date in the past) is 0
func retryAfter(v string) time.Duration {
	v = strings.TrimSpace(v)
	if v == "" {
		return 0
	}
	if secs, err := strconv.Atoi(v); err == nil {
		if secs <= 0 {
			return 0
		}
		return time.Duration(secs) * time.Second
	}
	if t, err := http.ParseTime(v); err == nil {
		if d := time.Until(t); d > 0 {
			return d
		}
	}
	return 0
}

func envInt(name string, def int) int {
	if v := os.Getenv(name); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			return n
		}
		log.Printf("env: bad %s %q, using %d", name, v, def)
	}
	return def
}

func (f *Fetcher) do(method, rawurl, accept string, retries int) (*http.Response, error) {
	var lastErr error
	wasRate := false // previous attempt ended in a 429/503
	for attempt := 0; ; attempt++ {
		if attempt > 0 {
			if !wasRate {
				time.Sleep(time.Duration(attempt) * 3 * time.Second)
			}
			// rate-limited failures get an extended budget (rateAttempts
			// retries instead of the caller's), paced by the host cooldown;
			// any other failure ends the call
			budget := retries
			if wasRate {
				budget = f.rateAttempts
			}
			if attempt > budget {
				if wasRate {
					return nil, fmt.Errorf("%s: %w", rawurl, ErrRateLimited)
				}
				return nil, lastErr
			}
		}
		req, err := http.NewRequest(method, rawurl, nil)
		if err != nil {
			return nil, fmt.Errorf("build request: %w", err)
		}
		// mirror the redirect guard: never send an initial request to an
		// internal/loopback host unless the operator configured it as an
		// upstream (external-Filename, icon and depiction URLs are
		// untrusted and stay screened)
		if f.blockedHost(req.URL.Host) {
			return nil, fmt.Errorf("%s: internal host %q blocked", rawurl, req.URL.Host)
		}
		// wait out a host-wide rate-limit cooldown before sending
		f.waitHost(req.URL.Host)
		req.Header.Set("User-Agent", f.ua)
		if accept != "" {
			req.Header.Set("Accept", accept)
		}
		resp, err := f.client.Do(req)
		if err != nil {
			wasRate = false
			lastErr = fmt.Errorf("%s: %w", rawurl, err)
			continue
		}
		switch resp.StatusCode {
		case http.StatusOK:
			f.reward(req.URL.Host)
			return resp, nil
		case http.StatusNotFound, http.StatusGone:
			resp.Body.Close()
			return nil, fmt.Errorf("%s: %w", rawurl, ErrNotFound)
		case http.StatusUnauthorized, http.StatusForbidden, http.StatusPaymentRequired, http.StatusTeapot:
			resp.Body.Close()
			return nil, fmt.Errorf("%s: %w", rawurl, ErrLocked)
		case http.StatusTooManyRequests, http.StatusServiceUnavailable:
			resp.Body.Close()
			f.penalize(req.URL.Host, retryAfter(resp.Header.Get("Retry-After")))
			lastErr = fmt.Errorf("%s: %s", rawurl, resp.Status)
			wasRate = true
			continue
		default:
			body, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
			resp.Body.Close()
			return nil, fmt.Errorf("%s: %s: %s", rawurl, resp.Status, body)
		}
	}
}

func (f *Fetcher) Fetch(rawurl string) ([]byte, string, error) {
	resp, err := f.do(http.MethodGet, rawurl, "", 2)
	if err != nil {
		return nil, "", err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxFetchBytes+1))
	if err != nil {
		return nil, "", fmt.Errorf("read %s: %w", rawurl, err)
	}
	if int64(len(body)) > maxFetchBytes {
		return nil, "", fmt.Errorf("read %s: response exceeds %d bytes", rawurl, maxFetchBytes)
	}
	return body, resp.Header.Get("Content-Type"), nil
}

func (f *Fetcher) Download(rawurl, dest, size, sha256Hex, md5Hex string) (int64, error) {
	resp, err := f.do(http.MethodGet, rawurl, "", 2)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	if size != "" {
		want, _ := strconv.ParseInt(size, 10, 64)
		if want > 0 && resp.ContentLength > 0 && resp.ContentLength != want {
			return 0, fmt.Errorf("%s: content-length %d != expected %s", rawurl, resp.ContentLength, size)
		}
	}
	dir := filepath.Dir(dest)
	fh, err := os.CreateTemp(dir, filepath.Base(dest)+".*.tmp")
	if err != nil {
		return 0, fmt.Errorf("open tmp: %w", err)
	}
	tmp := fh.Name()
	n, readErr := io.Copy(fh, io.LimitReader(resp.Body, maxDebBytes+1))
	closeErr := fh.Close()
	if err2 := os.Chmod(tmp, 0o644); err2 != nil && closeErr == nil {
		closeErr = err2
	}
	if readErr != nil {
		os.Remove(tmp)
		return 0, fmt.Errorf("download body: %w", readErr)
	}
	if n > maxDebBytes {
		os.Remove(tmp)
		return 0, fmt.Errorf("%s: download exceeds %d bytes", rawurl, maxDebBytes)
	}
	if closeErr != nil {
		os.Remove(tmp)
		return 0, closeErr
	}
	if size != "" {
		want, _ := strconv.ParseInt(size, 10, 64)
		if want > 0 && n != want {
			os.Remove(tmp)
			return 0, fmt.Errorf("%s: got %d bytes, expected %s", rawurl, n, size)
		}
	}
	if err := verifyFileHash(tmp, sha256Hex, md5Hex); err != nil {
		os.Remove(tmp)
		return n, err
	}
	if err := os.Rename(tmp, dest); err != nil {
		os.Remove(tmp)
		return n, fmt.Errorf("rename: %w", err)
	}
	return n, nil
}

func writeAtomic(dest string, data []byte) error {
	dir := filepath.Dir(dest)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	// CreateTemp (in dir — /tmp won't do, rename must stay on one fs) hands
	// out a unique tmp per call so concurrent same-content writers of a
	// content-hash dest never share one tmp file
	fh, err := os.CreateTemp(dir, "."+filepath.Base(dest)+".*.tmp")
	if err != nil {
		return err
	}
	tmp := fh.Name()
	if _, err := fh.Write(data); err != nil {
		fh.Close()
		os.Remove(tmp)
		return err
	}
	if err := fh.Close(); err != nil {
		os.Remove(tmp)
		return err
	}
	if err := os.Chmod(tmp, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, dest)
}
