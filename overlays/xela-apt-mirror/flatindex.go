package main

// Root-level index support for URL-scheme add flows and dead-upstream repair.
//
// Zebra's zbra://sources/add handler special-cases a hardcoded upstream-host
// list (apt.thebigboss.org, apt.modmyi.com, ...) and adds every other source
// as a flat repo ("deb <url> ./"), verifying it by HEADing
// <url>/Packages{,.gz,.bz2,.xz,.lzma} at the repo root. Dists-layout mirrors
// have nothing at their root, so the add reported "404 not found" even though
// the mirror was perfectly usable via its dists/ tree. The flat index built
// here gives those probes (and flat clients generally) a real, merged index.

import (
	"bytes"
	"log"
	"os"
	"path/filepath"
	"strings"
)

var pngMagic = []byte("\x89PNG\r\n\x1a\n")

// isPNG guards icon shims: dead upstreams happily serve 200 HTML pages at
// icon paths, and a garbage root icon is worse than none
func isPNG(b []byte) bool {
	return len(b) >= len(pngMagic) && bytes.Equal(b[:len(pngMagic)], pngMagic)
}

// splitStanzas splits an apt index body into stanza texts (fields, separated
// by a blank line), normalizing CRLF. A stanza's terminating blank line is
// not part of the returned text; a trailing stanza without one is flushed.
func splitStanzas(decoded []byte) []string {
	text := strings.ReplaceAll(string(decoded), "\r\n", "\n")
	var out []string
	var cur []string
	flush := func() {
		if len(cur) != 0 {
			out = append(out, strings.Join(cur, "\n"))
			cur = nil
		}
	}
	for _, line := range strings.Split(text, "\n") {
		if line == "" {
			flush()
			continue
		}
		cur = append(cur, line)
	}
	flush()
	return out
}

// buildFlatIndex merges this sync's verified dists indexes into one plain
// root-level Packages body: every component/arch contributes, duplicate
// stanzas (same package/version/arch/filename) are dropped, and stanza bytes
// pass through verbatim (continuation lines included). Returns nil when no
// verified index decoded; callers only enable it for dists-layout repos —
// flat repos already have root-level indexes.
func buildFlatIndex(fetched map[string][]byte, verified map[string]bool) ([]byte, int) {
	var order []string
	byKey := map[string]string{}
	for _, p := range sortedKeys(fetched) {
		if !isIndexPath(p) || !verified[p] {
			continue
		}
		decoded, err := decodeIndex(fetched[p])
		if err != nil {
			continue
		}
		for _, s := range splitStanzas(decoded) {
			es := parsePackages([]byte(s))
			if len(es) == 0 || es[0].ID() == "" {
				continue
			}
			e := es[0]
			key := e.ID() + "\x00" + e.Version() + "\x00" + e.Get("architecture") + "\x00" + e.Filename()
			if _, dup := byKey[key]; dup {
				continue
			}
			byKey[key] = s
			order = append(order, key)
		}
	}
	if len(order) == 0 {
		return nil, 0
	}
	var b strings.Builder
	for _, k := range order {
		s := byKey[k]
		b.WriteString(s)
		if !strings.HasSuffix(s, "\n") {
			b.WriteString("\n")
		}
		b.WriteString("\n")
	}
	return []byte(b.String()), len(order)
}

// indexPathBase strips the index-variant extension ("Packages.gz" ->
// ".../Packages"); plain "Packages" paths pass through unchanged.
func indexPathBase(p string) string {
	for _, e := range indexExts {
		if e != "" && strings.HasSuffix(p, e) {
			return strings.TrimSuffix(p, e)
		}
	}
	return p
}

// verifyIndexFile checks an on-disk index against its Release checksum entry.
func verifyIndexFile(path string, entry ReleaseEntry) bool {
	b, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	return verifyIndex(b, entry) == nil
}

// reconstructIndexes rebuilds index variants the mirror could not fetch or
// could not verify this run, from verified siblings of the same index. A dead
// upstream can freeze its Release (still listing the original files) while
// serving redirects where the data used to be (bigboss); a sibling (fetched
// this run, or stored by an earlier one when upstream no longer serves it)
// must hash-match the Release entries, so this never stores invented data —
// the reconstructed bytes have to verify or they are dropped. Returns the
// branch-relative paths stored.
func reconstructIndexes(repoDir, distRel string, ri *ReleaseInfo, fetched map[string][]byte, verified map[string]bool, lg *log.Logger) map[string]bool {
	if ri == nil || !ri.HasChecksums {
		return nil
	}
	stored := map[string]bool{}
	for _, p := range sortedKeys(ri.Entries) {
		if !isIndexPath(p) {
			continue
		}
		if _, ok := fetched[p]; ok && verified[p] {
			continue
		}
		c, ok := safeRel(distRel + p)
		if !ok {
			continue
		}
		dest := filepath.Join(repoDir, filepath.FromSlash(c))
		if verifyIndexFile(dest, ri.Entries[p]) {
			continue // a verified copy is already on disk
		}
		base := indexPathBase(p)
		for _, ext := range indexExts {
			sib := base + ext
			if sib == p {
				continue
			}
			decoded, okSib := siblingDecoded(repoDir, distRel, ri, sib, fetched, verified)
			if !okSib {
				continue
			}
			rebuilt, okR := indexReencode(p, decoded)
			if !okR {
				continue // a format the stdlib cannot regenerate
			}
			if err := verifyIndex(rebuilt, ri.Entries[p]); err != nil {
				continue
			}
			if err := writeAtomic(dest, rebuilt); err != nil {
				lg.Printf("reconstruct %s: %v", p, err)
				continue
			}
			stored[p] = true
			lg.Printf("reconstructed index %s from verified %s (matches Release checksums)", p, sib)
			break
		}
	}
	return stored
}

// synthesizeFlatRelease builds a root-level Release for flat clients. Zebra
// probes <url>/Release after its InRelease fallback and reads Origin/Label
// for the source title; without it the refresh reports a 404 and the source
// shows its URL as the name. Fields carry over from the verified dists
// Release, and the checksum sections describe the actual root flat files —
// real sums, never invented. The file is deliberately unsigned and no root
// InRelease is written: an unsigned InRelease makes apt error out, while the
// InRelease-404 → Release → Release.gpg-absent chain is Zebra's graceful
// unsigned path (and apt dists clients never see this file at all).
func synthesizeFlatRelease(ri *ReleaseInfo, flat map[string][]byte) []byte {
	fields := []struct{ key, val string }{
		{"Origin", ri.Get("origin")},
		{"Label", ri.Get("label")},
		{"Suite", ri.Get("suite")},
		{"Version", ri.Get("version")},
		{"Codename", ri.Get("codename")},
		{"Date", ri.Get("date")},
		{"Architectures", ri.Get("architectures")},
		{"Components", ri.Get("components")},
		{"Description", ri.Get("description")},
	}
	var b strings.Builder
	for _, f := range fields {
		if f.val == "" {
			continue
		}
		b.WriteString(f.key + ": " + f.val + "\n")
	}
	for _, sec := range []struct{ header, algo string }{
		{"MD5Sum:", "md5sum"},
		{"SHA1:", "sha1"},
		{"SHA256:", "sha256"},
		{"SHA512:", "sha512"},
	} {
		var lines []string
		for _, name := range sortedKeys(flat) {
			lines = append(lines, " "+checksumHex(sec.algo, flat[name])+" "+
				itoa(int64(len(flat[name])))+" "+name)
		}
		if len(lines) == 0 {
			continue
		}
		b.WriteString("\n" + sec.header + "\n")
		for _, l := range lines {
			b.WriteString(l + "\n")
		}
	}
	return []byte(b.String())
}

// siblingDecoded resolves a reconstruction source for one index variant: a
// fetched-and-verified sibling body, or — when upstream no longer serves
// that sibling — a stored copy from an earlier run that hash-matches the
// sibling's own Release entry, so no invented data is ever used as a
// source. Returns the decompressed index body.
func siblingDecoded(repoDir, distRel string, ri *ReleaseInfo, sib string, fetched map[string][]byte, verified map[string]bool) ([]byte, bool) {
	if body, ok := fetched[sib]; ok && verified[sib] {
		d, err := decodeIndex(body)
		return d, err == nil
	}
	entry, ok := ri.Entries[sib]
	if !ok || entry.Path == "" {
		return nil, false // sibling not listed in the Release: unusable
	}
	c, ok := safeRel(distRel + sib)
	if !ok {
		return nil, false
	}
	b, err := os.ReadFile(filepath.Join(repoDir, filepath.FromSlash(c)))
	if err != nil || verifyIndex(b, entry) != nil {
		return nil, false
	}
	d, err := decodeIndex(b)
	return d, err == nil
}
