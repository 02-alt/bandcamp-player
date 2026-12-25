#!/usr/bin/env python3
"""Pack one album from the Mac's Cabin library into a .cabinalbum file (test/dev tool).

    scripts/make-cabinalbum.py "<title>" [-o out.cabinalbum] [--library path/to/library.json]

A .cabinalbum is an uncompressed zip: manifest.json + cover + the audio files in play order.
manifest.json = {"version": 1, "album": <portable Album>, "files": [...], "cover": "cover.jpg"}.
The album is the library's own JSON with device-specific file URLs and the inline cover
stripped (the cover travels as its own file), UUID kept — the same shape CloudKit sync sends.
"""
import argparse
import base64
import json
import os
import sys
import zipfile
from urllib.parse import unquote, urlparse

DEFAULT_LIBRARY = os.path.expanduser("~/Library/Application Support/Vinyl/library.json")


def file_path(u):
    if isinstance(u, dict):
        u = u.get("relative") or u.get("url")
    return unquote(urlparse(u).path) if u else None


def cover_ext(data):
    if data.startswith(b"\x89PNG"):
        return "png"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "webp"
    return "jpg"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("title", help="album title (exact, case-insensitive)")
    ap.add_argument("--artist", help="disambiguate by artist")
    ap.add_argument("-o", "--output", help="output path (default: ~/Desktop/<title>.cabinalbum)")
    ap.add_argument("--library", default=DEFAULT_LIBRARY)
    args = ap.parse_args()

    with open(args.library) as f:
        albums = json.load(f)
    matches = [a for a in albums
               if a.get("title", "").lower() == args.title.lower()
               and (not args.artist or a.get("artist", "").lower() == args.artist.lower())]
    if len(matches) != 1:
        sys.exit(f"expected one album titled {args.title!r}, found {len(matches)}")
    album = matches[0]

    tracks = album.get("localTracks") or ([album["url"]] if album.get("url") else [])
    paths = [file_path(t) for t in tracks]
    missing = [p for p in paths if not p or not os.path.exists(p)]
    if not paths or missing:
        sys.exit(f"album has no local audio files (missing: {missing})")

    portable = {k: v for k, v in album.items() if k not in ("url", "localTracks", "artworkData")}
    cover = base64.b64decode(album["artworkData"]) if album.get("artworkData") else None
    cover_name = f"cover.{cover_ext(cover)}" if cover else None

    # Plain, unique member names in play order.
    names, seen = [], set()
    for i, p in enumerate(paths, 1):
        name = os.path.basename(p)
        if name.startswith(".") or name in seen or name in ("manifest.json", cover_name):
            name = f"{i:02d} {name.lstrip('.')}"
        seen.add(name)
        names.append(name)

    manifest = {"version": 1, "album": portable, "files": names}
    if cover_name:
        manifest["cover"] = cover_name

    out = args.output or os.path.expanduser(f"~/Desktop/{album['title']}.cabinalbum")
    tmp = out + ".partial"
    with zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_STORED, allowZip64=True) as z:
        z.writestr("manifest.json", json.dumps(manifest, ensure_ascii=False, indent=1))
        if cover:
            z.writestr(cover_name, cover)
        for p, name in zip(paths, names):
            z.write(p, name)
    os.replace(tmp, out)
    size = os.path.getsize(out) / 1e6
    print(f"{out}: {album['artist']} – {album['title']}, {len(names)} files, {size:.1f} MB")


if __name__ == "__main__":
    main()
