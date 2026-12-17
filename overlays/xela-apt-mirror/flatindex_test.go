package main

import (
	"bytes"
	"crypto/md5"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"log"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func testLogger(t *testing.T) *log.Logger {
	t.Helper()
	return log.New(io.Discard, "", 0)
}

func stanzaOf(fields ...string) string {
	return strings.Join(fields, "\n") + "\n"
}

func TestSplitStanzas(t *testing.T) {
	body := []byte("Package: a\r\nVersion: 1\r\nDepends: x,\r\n y\r\n\r\nPackage: b\r\nVersion: 2\r\n")
	got := splitStanzas(body)
	if len(got) != 2 {
		t.Fatalf("want 2 stanzas, got %d: %q", len(got), got)
	}
	// CRLF normalized, continuation line preserved, no trailing blank line
	want := "Package: a\nVersion: 1\nDepends: x,\n y"
	if got[0] != want {
		t.Fatalf("stanza 0: want %q got %q", want, got[0])
	}
	if got[1] != "Package: b\nVersion: 2" {
		t.Fatalf("stanza 1: got %q", got[1])
	}
	// trailing stanza without a terminating blank line still flushed
	got = splitStanzas([]byte("Package: c\nVersion: 3\n"))
	if len(got) != 1 || got[0] != "Package: c\nVersion: 3" {
		t.Fatalf("trailing stanza: got %q", got)
	}
}

func TestBuildFlatIndex(t *testing.T) {
	arm := []byte(stanzaOf("Package: a", "Version: 1", "Architecture: iphoneos-arm", "Filename: debs/a_1.deb") + "\n" +
		stanzaOf("Package: shared", "Version: 2", "Architecture: iphoneos-arm", "Filename: debs/shared_2_arm.deb") + "\n" +
		stanzaOf("Package: shared", "Version: 2", "Architecture: iphoneos-arm", "Filename: debs/shared_2_arm.deb"))
	arm64 := []byte(stanzaOf("Package: b", "Version: 1", "Architecture: iphoneos-arm64", "Filename: debs/b_1.deb") + "\n" +
		stanzaOf("Package: shared", "Version: 2", "Architecture: iphoneos-arm64", "Filename: debs/shared_2_arm64.deb"))
	garbage := []byte("<html>not an index</html>")

	fetched := map[string][]byte{
		"main/binary-iphoneos-arm/Packages":     arm,
		"main/binary-iphoneos-arm64/Packages":   arm64,
		"main/binary-iphoneos-arm/Packages.bz2": garbage, // verified but undecodable: skipped
		"Release":                               []byte("not an index path"),
	}
	verified := map[string]bool{
		"main/binary-iphoneos-arm/Packages":     true,
		"main/binary-iphoneos-arm64/Packages":   true,
		"main/binary-iphoneos-arm/Packages.bz2": true,
	}
	// the bz2 garbage would also be skipped when unverified
	delete(verified, "main/binary-iphoneos-arm/Packages.bz2")

	flat, n := buildFlatIndex(fetched, verified)
	// 4 stanzas: a, shared@arm (dup within the index dropped), b,
	// shared@arm64 (per-arch entries both kept — the key includes arch)
	if n != 4 {
		t.Fatalf("want 4 stanzas, got %d:\n%s", n, flat)
	}
	if got := strings.Count(string(flat), "Filename: debs/shared_2_arm.deb"); got != 1 {
		t.Fatalf("dup stanza not deduped: %d occurrences", got)
	}
	for _, want := range []string{
		"Package: a", "Architecture: iphoneos-arm",
		"Package: b", "Architecture: iphoneos-arm64",
		"Filename: debs/shared_2_arm64.deb",
	} {
		if !bytes.Contains(flat, []byte(want)) {
			t.Fatalf("flat index missing %q:\n%s", want, flat)
		}
	}
	if !bytes.HasSuffix(bytes.TrimRight(flat, "\n"), []byte("Filename: debs/shared_2_arm64.deb")) {
		t.Fatalf("unexpected tail:\n%s", flat)
	}

	// unverified indexes must never contribute
	verified["main/binary-iphoneos-arm/Packages"] = false
	if flat, n = buildFlatIndex(fetched, verified); n != 2 || bytes.Contains(flat, []byte("Package: a")) {
		t.Fatalf("unverified index contributed: n=%d\n%s", n, flat)
	}
}

func TestBuildFlatIndexEmpty(t *testing.T) {
	if flat, n := buildFlatIndex(map[string][]byte{"Packages": []byte("garbage")}, map[string]bool{"Packages": true}); n != 0 || flat != nil {
		t.Fatalf("want nil/0 for undecodable input, got n=%d", n)
	}
}

func TestReconstructIndexes(t *testing.T) {
	plain := []byte(stanzaOf("Package: a", "Version: 1", "Filename: debs/a.deb"))
	sum := sha256.Sum256(plain)
	sha := hex.EncodeToString(sum[:])
	gz := gzipOf(t, plain)
	sumGz := sha256.Sum256(gz)

	ri := parseRelease([]byte(
		"Origin: t\nSuite: stable\nArchitectures: iphoneos-arm\n" +
			"SHA256:\n" +
			" " + sha + " " + itoa(int64(len(plain))) + " main/binary-iphoneos-arm/Packages\n" +
			" " + hex.EncodeToString(sumGz[:]) + " " + itoa(int64(len(gz))) + " main/binary-iphoneos-arm/Packages.gz\n"))
	if !ri.HasChecksums {
		t.Fatal("parseRelease lost checksums")
	}

	t.Run("repairs clobbered plain from verified gz sibling", func(t *testing.T) {
		dir := t.TempDir()
		repoDir := filepath.Join(dir, "bigboss")
		armDir := filepath.Join(repoDir, "dists", "stable", "main", "binary-iphoneos-arm")
		if err := os.MkdirAll(armDir, 0o755); err != nil {
			t.Fatal(err)
		}
		// the redirect-page garbage upstream now serves where the index used to be
		if err := os.WriteFile(filepath.Join(armDir, "Packages"), []byte("<html>302 page</html>"), 0o644); err != nil {
			t.Fatal(err)
		}
		fetched := map[string][]byte{
			"main/binary-iphoneos-arm/Packages":     []byte("<html>302 page</html>"), // unverified
			"main/binary-iphoneos-arm/Packages.gz":  gzipOf(t, plain),                // verified sibling
			"main/binary-iphoneos-arm/Packages.bz2": nil,
		}
		verified := map[string]bool{
			"main/binary-iphoneos-arm/Packages":    false,
			"main/binary-iphoneos-arm/Packages.gz": true,
		}
		stored := reconstructIndexes(repoDir, "dists/stable/", ri, fetched, verified, testLogger(t))
		if !stored["main/binary-iphoneos-arm/Packages"] {
			t.Fatalf("plain Packages not reconstructed: %v", stored)
		}
		got, err := os.ReadFile(filepath.Join(armDir, "Packages"))
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(got, plain) {
			t.Fatalf("reconstructed body mismatch:\nwant %q\ngot  %q", plain, got)
		}
	})

	t.Run("keeps an already-verified disk copy", func(t *testing.T) {
		dir := t.TempDir()
		repoDir := filepath.Join(dir, "bigboss")
		armDir := filepath.Join(repoDir, "dists", "stable", "main", "binary-iphoneos-arm")
		if err := os.MkdirAll(armDir, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(armDir, "Packages"), plain, 0o644); err != nil {
			t.Fatal(err)
		}
		fetched := map[string][]byte{
			"main/binary-iphoneos-arm/Packages":    []byte("<html>302 page</html>"),
			"main/binary-iphoneos-arm/Packages.gz": gzipOf(t, plain),
		}
		verified := map[string]bool{
			"main/binary-iphoneos-arm/Packages":    false,
			"main/binary-iphoneos-arm/Packages.gz": true,
		}
		stored := reconstructIndexes(repoDir, "dists/stable/", ri, fetched, verified, testLogger(t))
		if len(stored) != 0 {
			t.Fatalf("reconstructed despite verified disk copy: %v", stored)
		}
	})

	t.Run("repairs plain from a verified on-disk gz when upstream serves neither", func(t *testing.T) {
		dir := t.TempDir()
		repoDir := filepath.Join(dir, "bigboss")
		armDir := filepath.Join(repoDir, "dists", "stable", "main", "binary-iphoneos-arm")
		if err := os.MkdirAll(armDir, 0o755); err != nil {
			t.Fatal(err)
		}
		// a previous run stored a verified .gz; this run upstream serves
		// garbage for the plain path and nothing at all for the .gz path
		if err := os.WriteFile(filepath.Join(armDir, "Packages.gz"), gzipOf(t, plain), 0o644); err != nil {
			t.Fatal(err)
		}
		fetched := map[string][]byte{
			"main/binary-iphoneos-arm/Packages": []byte("<html>302 page</html>"),
		}
		verified := map[string]bool{
			"main/binary-iphoneos-arm/Packages": false,
		}
		stored := reconstructIndexes(repoDir, "dists/stable/", ri, fetched, verified, testLogger(t))
		if !stored["main/binary-iphoneos-arm/Packages"] {
			t.Fatalf("plain Packages not reconstructed from disk sibling: %v", stored)
		}
		got, err := os.ReadFile(filepath.Join(armDir, "Packages"))
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(got, plain) {
			t.Fatalf("reconstructed body mismatch:\nwant %q\ngot  %q", plain, got)
		}
	})

	t.Run("never blesses invented data", func(t *testing.T) {
		dir := t.TempDir()
		repoDir := filepath.Join(dir, "bigboss")
		// only an unverifiable sibling available: nothing must be stored
		fetched := map[string][]byte{
			"main/binary-iphoneos-arm/Packages":    []byte("<html>302 page</html>"),
			"main/binary-iphoneos-arm/Packages.gz": gzipOf(t, []byte("different data entirely")),
		}
		verified := map[string]bool{
			"main/binary-iphoneos-arm/Packages":    false,
			"main/binary-iphoneos-arm/Packages.gz": true,
		}
		stored := reconstructIndexes(repoDir, "dists/stable/", ri, fetched, verified, testLogger(t))
		if len(stored) != 0 {
			t.Fatalf("stored unverified reconstruction: %v", stored)
		}
	})
}

func TestVerifyIndexFile(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "Packages")
	if err := os.WriteFile(p, []byte("data"), 0o644); err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256([]byte("data"))
	entry := ReleaseEntry{Path: "Packages", Sha: hex.EncodeToString(sum[:]), Size: itoa(4)}
	if !verifyIndexFile(p, entry) {
		t.Fatal("good copy should verify")
	}
	if err := os.WriteFile(p, []byte("tampered"), 0o644); err != nil {
		t.Fatal(err)
	}
	if verifyIndexFile(p, entry) {
		t.Fatal("tampered copy should not verify")
	}
	if verifyIndexFile(filepath.Join(dir, "missing"), entry) {
		t.Fatal("missing file should not verify")
	}
}

func TestIndexPathBase(t *testing.T) {
	cases := map[string]string{
		"main/binary-x/Packages":     "main/binary-x/Packages",
		"main/binary-x/Packages.gz":  "main/binary-x/Packages",
		"main/binary-x/Packages.bz2": "main/binary-x/Packages",
		"Packages.lzma":              "Packages",
	}
	for in, want := range cases {
		if got := indexPathBase(in); got != want {
			t.Fatalf("indexPathBase(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestIsPNG(t *testing.T) {
	if !isPNG(append([]byte{}, pngMagic...)) {
		t.Fatal("png magic not detected")
	}
	if isPNG([]byte("<html>302 page</html>")) {
		t.Fatal("html detected as png")
	}
	if isPNG(pngMagic[:3]) {
		t.Fatal("truncated png detected")
	}
}

func TestSynthesizeFlatRelease(t *testing.T) {
	ri := parseRelease([]byte(
		"Origin: BigBoss\nLabel: BigBoss\nSuite: stable\nCodename: BigBoss\n" +
			"Version: 1.0\nDate: Mon, 01 Jan 2024 00:00:00 UTC\n" +
			"Architectures: iphoneos-arm iphoneos-arm64\nComponents: main\n" +
			"Description: hosting\n" +
			"SHA256:\n" +
			" deadbeef 8255304 main/binary-iphoneos-arm/Packages\n"))
	pkg := []byte("Package: a\nVersion: 1\nFilename: debs/a.deb\n")
	gz := gzipOf(t, pkg)
	rel := synthesizeFlatRelease(ri, map[string][]byte{"Packages": pkg, "Packages.gz": gz})
	s := string(rel)
	for _, want := range []string{
		"Origin: BigBoss", "Label: BigBoss", "Suite: stable", "Codename: BigBoss",
		"Date: Mon, 01 Jan 2024 00:00:00 UTC",
		"Architectures: iphoneos-arm iphoneos-arm64", "Components: main",
		"Description: hosting",
		"\nMD5Sum:\n", "\nSHA1:\n", "\nSHA256:\n", "\nSHA512:\n",
	} {
		if !strings.Contains(s, want) {
			t.Fatalf("flat Release missing %q:\n%s", want, s)
		}
	}
	if !bytes.Contains(rel, []byte("main/binary")) {
		t.Logf("ok: no dists-relative paths expected")
	}
	// checksum lines must describe the real root files, root-relative
	for _, f := range []struct {
		name string
		body []byte
	}{
		{"Packages", pkg}, {"Packages.gz", gz},
	} {
		sum := sha256.Sum256(f.body)
		want := " " + hex.EncodeToString(sum[:]) + " " + itoa(int64(len(f.body))) + " " + f.name
		if !strings.Contains(s, want+"\n") {
			t.Fatalf("SHA256 line for %s wrong:\nwant %q\ngot:\n%s", f.name, want, s)
		}
	}
	// md5 section must also carry the real sums
	m5 := md5.Sum(pkg)
	if !strings.Contains(s, hex.EncodeToString(m5[:])+" "+itoa(int64(len(pkg)))+" Packages") {
		t.Fatalf("MD5Sum line for Packages wrong:\n%s", s)
	}
	// deliberately unsigned
	if bytes.Contains(rel, []byte("PGP")) || bytes.Contains(rel, []byte("InRelease")) {
		t.Fatalf("flat Release must be unsigned:\n%s", s)
	}
}

func TestSynthesizeFlatReleaseEmptyFields(t *testing.T) {
	ri := parseRelease([]byte("Origin: x\nSHA256:\n"))
	rel := synthesizeFlatRelease(ri, nil)
	if string(rel) != "Origin: x\n" {
		t.Fatalf("empty flat map must yield header fields only, checksum sections skipped:\n%q", rel)
	}
}
