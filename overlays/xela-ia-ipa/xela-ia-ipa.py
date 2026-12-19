#!/usr/bin/env python3
"""ia-ipa: upload iOS .ipa files to archive.org as individual items.

Point it at one or more IPAs; each becomes its own archive.org item with
metadata parsed from the IPA itself:

    <name>-version-<ver>-ios-<minos>
        title:  <Name> (Version <ver>) (iOS <minos>)
        desc:   App Version / Minimum iOS Version / Bundle ID / 64-bit
        files:  the .ipa and the largest app icon (CgBI-normalized PNG)

Credentials resolve from $IA_S3_ACCESS/$IA_S3_SECRET, then the
/run/secrets/ia_ipa-{access,secret} sops files, then ~/.config/ia.ini.
"""

import argparse
import glob
import html
import json
import os
import re
import struct
import sys
import tempfile
import unicodedata
import urllib.error
import urllib.request
import zipfile
import zlib

PNG_SIG = b"\x89PNG\r\n\x1a\n"

# 1Password item for the sops ia_ipa group (referenced by common.nix):
# op://Private/4i6oijpxkyb7wv27wadiv33hiq/S3 API/{Access,Secret} Key
SECRET_ACCESS = "/run/secrets/ia_ipa-access"
SECRET_SECRET = "/run/secrets/ia_ipa-secret"


# ---------------------------------------------------------------- IPA parsing


def parse_ipa(path, with_icon=True):
    """Extract (info, icon_png_bytes_or_None) from an .ipa."""
    with zipfile.ZipFile(path) as ipa:
        # find the single Payload/<X>.app bundle
        appdir = None
        for entry in ipa.namelist():
            parts = entry.split("/")
            if (
                len(parts) >= 3
                and parts[0] == "Payload"
                and parts[1].endswith(".app")
                and parts[2] == "Info.plist"
            ):
                appdir = "Payload/" + parts[1] + "/"
                break
        if appdir is None:
            raise ValueError("no Payload/<X>.app/Info.plist found in IPA")

        import plistlib

        plist = plistlib.loads(ipa.read(appdir + "Info.plist"))

        name = (
            plist.get("CFBundleDisplayName")
            or plist.get("CFBundleName")
            or appdir[8:-5]
        )
        version = (
            plist.get("CFBundleShortVersionString")
            or plist.get("CFBundleVersion")
            or ""
        )
        minos = plist.get("MinimumOSVersion") or ""
        bundleid = plist.get("CFBundleIdentifier") or ""
        exe = plist.get("CFBundleExecutable") or ""

        bits64 = None
        if exe:
            exe_path = f"{appdir}{exe}"
            if exe_path in ipa.namelist():
                bits64 = macho_arch(ipa.read(exe_path))

        icon = None
        if with_icon:
            icon = extract_icon(ipa, appdir, plist)

    info = {
        "name": name,
        "version": str(version),
        "minos": str(minos),
        "bundleid": bundleid,
        "arch": bits64,
    }
    return info, icon


def macho_arch(data):
    """'32-bit'/'64-bit'/'both' from a Mach-O thin or fat header; None if unrecognized."""
    if data[:4] in (b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"):
        order = b">" if data[:4] == b"\xca\xfe\xba\xbe" else b"<"
        (nfat,) = struct.unpack(order + b"I", data[4:8])
        seen = set()
        for i in range(nfat):
            (cpu,) = struct.unpack(order + b"I", data[8 + i * 20 : 12 + i * 20])
            seen.add(bool(cpu & 0x01000000))  # ABI64 flag
        if seen == {True}:
            return "64-bit"
        if seen == {False}:
            return "32-bit"
        return "64-bit, 32-bit"
    if data[:4] in (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf"):  # 64-bit LE/BE
        return "64-bit"
    if data[:4] in (b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xce"):  # 32-bit LE/BE
        return "32-bit"
    return None


def extract_icon(ipa, appdir, plist):
    """Extract the largest icon PNG from the .app bundle, CgBI-normalized."""
    candidates = []
    for key, sub in (
        ("CFBundleIcons", ("CFBundlePrimaryIcon", "CFBundleIconFiles")),
        ("CFBundleIcons~ipad", ("CFBundlePrimaryIcon", "CFBundleIconFiles")),
    ):
        icons = plist.get(key) or {}
        for field in (sub, ("CFBundlePrimaryIcon", "CFBundleIconName")):
            node = icons
            for k in field:
                node = (node or {}).get(k) if isinstance(node, dict) else None
            if isinstance(node, list):
                candidates += [str(c).removesuffix(".png") for c in node]
            elif isinstance(node, str):
                candidates.append(node.removesuffix(".png"))
    for key in ("CFBundleIconFiles", "CFBundleIconFile"):
        node = plist.get(key)
        if isinstance(node, list):
            candidates += [str(c).removesuffix(".png") for c in node]
        elif isinstance(node, str):
            candidates.append(node.removesuffix(".png"))

    names = ipa.namelist()
    found = []  # (size, entry)
    for base in dict.fromkeys(candidates):
        for suffix in (
            "",
            "@2x",
            "@3x",
            "~iphone",
            "~ipad",
            "@2x~iphone",
            "@3x~iphone",
            "@2x~ipad",
        ):
            entry = f"{appdir}{base}{suffix}.png"
            if entry in names:
                found.append((ipa.getinfo(entry).file_size, entry))
    # fallback: largest *icon*.png in the bundle
    if not found:
        prefix = len(appdir)
        for entry in names:
            if (
                len(entry) > prefix
                and entry.startswith(appdir)
                and "/" not in entry[prefix:]
                and entry.endswith(".png")
                and "icon" in entry.lower()
            ):
                found.append((ipa.getinfo(entry).file_size, entry))
    if not found:
        return None

    size, entry = max(found)
    data = ipa.read(entry)
    normalized = normalize_cgbi_png(data)
    return (normalized or data) if size else None


def normalize_cgbi_png(data):
    """Convert Apple's CgBI (premultiplied BGR, raw-deflate) PNG to plain RGBA.

    Returns None for non-CgBI or unsupported images (they're used as-is).
    """
    if data[:8] != PNG_SIG:
        return None
    chunks = []
    pos = 8
    while pos + 8 <= len(data):
        (length,) = struct.unpack(b">I", data[pos : pos + 4])
        ctype = data[pos + 4 : pos + 8]
        chunks.append((ctype, data[pos + 8 : pos + 8 + length]))
        pos += 12 + length
    try:
        ihdr = next(c[1] for c in chunks if c[0] == b"IHDR")
    except StopIteration:
        return None
    if not any(c[0] == b"CgBI" for c in chunks):
        return None
    w, h, depth, colortype, _, _, interlace = struct.unpack(b">IIBBBBB", ihdr)
    if depth != 8 or colortype not in (2, 6) or interlace != 0:
        return None

    idat = b"".join(c[1] for c in chunks if c[0] == b"IDAT")
    try:  # CgBI strips the zlib header/checksum from IDAT
        dec = zlib.decompressobj(-15)
        raw = dec.decompress(idat) + dec.flush()
    except zlib.error:
        try:
            raw = zlib.decompress(idat)
        except zlib.error:
            return None

    bpp = 4 if colortype == 6 else 3
    stride = w * bpp
    if len(raw) < (stride + 1) * h:
        return None

    # undo PNG per-scanline filters
    out = bytearray(w * h * bpp)
    prev = bytearray(stride)
    src = 0
    for y in range(h):
        ftype = raw[src]
        src += 1
        line = bytearray(raw[src : src + stride])
        src += stride
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0
            b = prev[x]
            c = prev[x - bpp] if x >= bpp else 0
            if ftype == 1:
                line[x] = (line[x] + a) & 0xFF
            elif ftype == 2:
                line[x] = (line[x] + b) & 0xFF
            elif ftype == 3:
                line[x] = (line[x] + ((a + b) >> 1)) & 0xFF
            elif ftype == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pred = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[x] = (line[x] + pred) & 0xFF
        out[y * stride : (y + 1) * stride] = line
        prev = line

    # unpremultiply alpha and swap BGR(A) -> RGB(A)
    for i in range(0, len(out), bpp):
        bch, g, r = out[i], out[i + 1], out[i + 2]
        if bpp == 4:
            al = out[i + 3]
            if al == 0:
                r = g = bch = 0
            else:
                # unpremultiply each channel from its own stored value
                r = min(255, (r * 255 + al // 2) // al)
                g = min(255, (g * 255 + al // 2) // al)
                bch = min(255, (bch * 255 + al // 2) // al)
            out[i + 3] = al
        out[i], out[i + 1], out[i + 2] = r, g, bch

    # re-encode with filter type 0 everywhere
    body = bytearray()
    for y in range(h):
        body.append(0)
        body += out[y * stride : (y + 1) * stride]

    def chunk(ctype, cdata):
        return (
            struct.pack(b">I", len(cdata))
            + ctype
            + cdata
            + struct.pack(b">I", zlib.crc32(ctype + cdata) & 0xFFFFFFFF)
        )

    compressed = zlib.compress(bytes(body), 9)
    ihdr_out = struct.pack(b">IIBBBBB", w, h, depth, colortype, 0, 0, 0)
    return (
        PNG_SIG
        + chunk(b"IHDR", ihdr_out)
        + chunk(b"IDAT", compressed)
        + chunk(b"IEND", b"")
    )


# ------------------------------------------------------------- identifiers


def slugify(s, fallback):
    s = unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode()
    s = re.sub(r"[^a-zA-Z0-9.]+", "-", s).strip("-").lower()
    s = re.sub(r"-{2,}", "-", s).strip("-")
    return s or fallback


def version_slug(s):
    s = re.sub(r"[^a-zA-Z0-9.]+", "-", s).strip("-.")
    return s


def identifier_taken(ident):
    req = urllib.request.Request(f"https://archive.org/metadata/{ident}")
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            data = json.loads(resp.read() or b"{}")
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return False
        raise
    return bool(data.get("files")) or bool(data.get("metadata"))


def fresh_identifier(base):
    if not identifier_taken(base):
        return base
    for n in range(1, 50):
        candidate = f"{base}-{n}"
        if not identifier_taken(candidate):
            return candidate
    raise ValueError(f"could not find a free identifier for {base}")


# ------------------------------------------------------------- credentials


def get_credentials():
    access = os.environ.get("IA_S3_ACCESS")
    secret = os.environ.get("IA_S3_SECRET")
    if access and secret:
        return access, secret
    try:
        with open(SECRET_ACCESS) as f:
            access = f.read().strip()
        with open(SECRET_SECRET) as f:
            secret = f.read().strip()
    except OSError:
        access = secret = None
    if access and secret:
        return access, secret
    sys.exit(
        "error: no archive.org credentials.\n"
        "set IA_S3_ACCESS / IA_S3_SECRET, or rebuild a host with the\n"
        "ia_ipa sops group (missing " + SECRET_ACCESS + " / " + SECRET_SECRET + ")"
    )


# ------------------------------------------------------------------- upload


def describe(info, ident, collection):
    version = version_slug(info["version"]) or "1"
    title = f"{info['name']} (Version {version})"
    if info["minos"]:
        minos = version_slug(info["minos"])
        title += f" (iOS {minos})"
    desc = (
        f"<div>App Version: {html.escape(str(info['version']))}</div>"
        f"<div>Minimum iOS Version: {html.escape(str(info['minos']))}</div>"
        f"<div>Bundle ID: {html.escape(str(info['bundleid']))}</div>"
        f"<div>Architecture: {html.escape(info['arch'] or 'unknown')}</div>"
    )
    return {
        "title": title,
        "description": desc,
        "collection": collection,
        "identifier": ident,
    }


def item_url(ident):
    return f"https://archive.org/details/{ident}"


def process_ipa(session, path, args, tmpdir):
    info, icon = parse_ipa(path, with_icon=not args.no_icon)
    ident = args.prefix + slugify(info["name"], "app")
    if info["version"]:
        ident += f"-version-{version_slug(info['version']) or '1'}"
    if info["minos"]:
        ident += f"-ios-{version_slug(info['minos']) or '0'}"
    ident = fresh_identifier(ident)
    meta = describe(info, ident, args.collection)

    subjects = list(
        dict.fromkeys(
            args.subject
            + [
                "ipa",
                "ipaarchive",
                "ios",
                "apple",
            ]
            + (
                ["64-bit", "32-bit"]
                if info["arch"] == "64-bit, 32-bit"
                else ([info["arch"]] if info["arch"] else [])
            )
        )
    )

    files = [path]
    icon_path = None
    if icon:
        icon_path = os.path.join(tmpdir, f"{slugify(info['name'], 'app')}-icon.png")
        with open(icon_path, "wb") as f:
            f.write(icon)
        files.append(icon_path)

    if args.dry_run:
        print(f"dry run — would create {ident}")
        print(f"  collection:   {args.collection}")
        print(f"  title:        {meta['title']}")
        print(f"  arch:         {info['arch'] or 'unknown'}")
        print(f"  bundle id:    {info['bundleid']}")
        print(f"  subjects:     {', '.join(subjects)}")
        print(f"  files:        {', '.join(os.path.basename(f) for f in files)}")
        print(f"  link:         {item_url(ident)}")
        return (os.path.basename(path), ident, "dry-run")

    item = session.get_item(ident)
    responses = item.upload(
        files,
        metadata={
            "mediatype": "software",
            "collection": args.collection,
            "title": meta["title"],
            "description": meta["description"],
            "subject": subjects,
        },
        verbose=True,
    )
    statuses = [getattr(r, "status_code", 0) for r in responses]
    if any(s != 200 for s in statuses):
        raise ValueError(f"upload rejected (status {statuses})")
    return (os.path.basename(path), ident, "ok")


def main():
    ap = argparse.ArgumentParser(description=__doc__, prog="ia-ipa")
    ap.add_argument(
        "ipas", nargs="*", help=".ipa file(s), each uploaded as its own item"
    )
    ap.add_argument("--dir", help="upload every .ipa in this directory")
    ap.add_argument(
        "-n", "--dry-run", action="store_true", help="show what would be uploaded"
    )
    ap.add_argument(
        "--collection", default="open_source_software", help="archive.org collection"
    )
    ap.add_argument("--no-icon", action="store_true", help="skip icon extraction")
    ap.add_argument("--prefix", default="", help="identifier prefix, e.g. 'xela-'")
    ap.add_argument(
        "--subject",
        action="append",
        default=[],
        help="extra archive.org subject/tag (repeatable)",
    )
    args = ap.parse_args()

    paths = list(
        dict.fromkeys(
            args.ipas
            + (sorted(glob.glob(os.path.join(args.dir, "*.ipa"))) if args.dir else [])
        )
    )
    if not paths:
        ap.error("no .ipa files given (pass files or --dir)")
    for p in paths:
        if not p.endswith(".ipa") or not os.path.isfile(p):
            sys.exit(f"error: not an .ipa file: {p}")

    session = None
    if not args.dry_run:
        import internetarchive

        access, secret = get_credentials()
        session = internetarchive.get_session(
            config={"s3": {"access": access, "secret": secret}}
        )

    tmpdir = tempfile.mkdtemp(prefix="ia-ipa-")
    results = []
    try:
        for p in paths:
            try:
                results.append(process_ipa(session, p, args, tmpdir))
            except KeyboardInterrupt:
                raise
            except Exception as e:  # noqa: BLE001 - keep batch going
                results.append((os.path.basename(p), None, f"fail: {e}"))
    finally:
        for f in os.listdir(tmpdir):
            os.unlink(os.path.join(tmpdir, f))
        os.rmdir(tmpdir)

    print()
    for path, ident, status in results:
        if status.startswith("fail"):
            print(f"  FAIL  {path:<40} {status}")
        else:
            print(f"  {status:<4}  {path:<40} {item_url(ident)}")
    failed = sum(1 for _, _, s in results if s.startswith("fail"))
    if failed:
        sys.exit(1)


if __name__ == "__main__":
    main()
