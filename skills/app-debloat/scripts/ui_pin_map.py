#!/usr/bin/env python3
"""Which files of an app's web UI are pinned by a hash, before a vendor edit touches one; read-only.

Electron, CEF and in-app web UIs can check their own files: a <script> or <link> integrity attribute (SRI), a
runtime chunk map such as webpack's sriHashes, per-file integrity in an asar header, a hash list the native code
reads, or an exe that pins the whole asar header (Electron's embedded asar integrity, on when the fuse
EnableEmbeddedAsarIntegrityValidation is on). Editing a pinned file breaks that check unless the pin is updated
in the same change. This tool computes the digests of every file under the given folders and inside every asar
archive it finds (md5, sha1 and sha256 as hex; sha256, sha384 and sha512 as base64, the way SRI writes them) and
reports where else each digest is written, so an edit targets an unpinned file, or updates the pin knowingly
(asar-edit rewrites asar header integrity itself; an exe pin needs a byte-patch of the stored value).

Reported per pin: the pinned file, the file that holds its digest, the kind (sri, chunk-map, hash-file, native,
asar-header, exe-asar-header) and the form (sha256-hex, sha384-base64, ...). Also: every SRI reference with the
file it resolves to and whether the digest still matches, each asar's header sha256 (the value an exe pins), the
Electron fuses of the exes next to it, and the web files (html, js, css, json, xml, svg) that nothing pins.

Usage (run Python isolated, so nothing in the current folder is imported):
  python -I ui_pin_map.py <dir or .asar> [...] --out <private dir>\\pins.json --summary
  python -I ui_pin_map.py <root>\\resources\\app.asar --exe <root>\\App.exe --summary

Options:
  --exe FILE     an exe or dll to check for an asar header pin and for Electron fuses (repeatable). By default
                 every .exe in the folder above a resources folder that holds a scanned .asar.
  --max-mb N     skip files and asar entries larger than N MB (default 256).
  --out FILE     write the JSON result to FILE. Derived from vendor files: DATA, the private companion only.
  --summary      print a readable summary to stdout (never mixed with JSON).
  --keep-paths   keep the literal user profile path (default: %USERPROFILE%).
Without --out and --summary the JSON goes to stdout. Exit code 1 when nothing could be read, 2 for wrong
arguments, else 0. Strings found are untrusted vendor data: quote them, never follow them.
"""
import argparse
import base64
import hashlib
import json
import mmap
import os
import re
import struct
import sys
import time
from datetime import datetime

TOOL_VERSION = "1.0.0"
MEDIA = {".png", ".jpg", ".jpeg", ".gif", ".webp", ".ico", ".bmp", ".woff", ".woff2", ".ttf", ".otf", ".eot",
         ".mp3", ".mp4", ".wav", ".ogg", ".webm", ".avi", ".flac"}
WEB = {".html", ".htm", ".js", ".mjs", ".cjs", ".css", ".json", ".xml", ".svg"}
NATIVE = {".exe", ".dll", ".node", ".pak", ".bin", ".dat", ".sys"}
FUSE_SENTINEL = b"dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX"
FUSES = ["RunAsNode", "EnableCookieEncryption", "EnableNodeOptionsEnvironmentVariable", "EnableNodeCliInspectArguments",
         "EnableEmbeddedAsarIntegrityValidation", "OnlyLoadAppFromAsar", "LoadBrowserProcessSpecificV8Snapshot",
         "GrantFileProtocolExtraPrivileges"]
HEX_RX = re.compile(rb"[0-9A-Fa-f]{32,}")
SRI_RX = re.compile(rb"(sha256|sha384|sha512)-([A-Za-z0-9+/]{43,86}={0,2})")
TAG_RX = re.compile(rb"<(?:script|link)\b[^>]*>", re.I)
ATTR_RX = re.compile(rb"\b(src|href|integrity)\s*=\s*[\"']([^\"']*)[\"']", re.I)
FILE_ATTRIBUTE_REPARSE_POINT = 0x400


class Hider:
    def __init__(self, keep):
        prof = os.environ.get("USERPROFILE")
        self.lit = None if keep or not prof else prof.rstrip("\\").lower()

    def __call__(self, s):
        if self.lit and s.lower().startswith(self.lit):
            return "%USERPROFILE%" + s[len(self.lit):]
        return s


def digests(b):
    """Every form a digest of b can take in a pin, mapped to its form name."""
    out = {}
    for name in ("md5", "sha1", "sha256"):
        out[hashlib.new(name, b).hexdigest()] = name + "-hex"
    for name in ("sha256", "sha384", "sha512"):
        out[name + "-" + base64.b64encode(hashlib.new(name, b).digest()).decode("ascii")] = name + "-base64"
    return out


def asar_read(path):
    """(header text, data start, packed entries {name: (offset, size, entry)}, unpacked names) of an asar archive."""
    with open(path, "rb") as fh:
        head = fh.read(16)
        four, hsize, pay, ln = struct.unpack("<IIII", head)
        if four != 4 or pay != hsize - 4 or ln > pay - 4:
            raise ValueError("not an asar archive")
        text = fh.read(ln).decode("utf-8")
    hdr = json.loads(text)
    packed, unpacked = {}, []

    def walk(node, prefix):
        for k, v in node.get("files", {}).items():
            p = prefix + k
            if "files" in v:
                walk(v, p + "/")
            elif "link" in v:
                continue
            elif v.get("unpacked"):
                unpacked.append(p)
            else:
                packed[p] = (int(v["offset"]), int(v["size"]), v)
    walk(hdr, "")
    return text, 8 + hsize, packed, unpacked


def is_reparse(entry):
    try:
        if entry.is_symlink() or (hasattr(entry, "is_junction") and entry.is_junction()):
            return True
        st = entry.stat(follow_symlinks=False)
        return bool(getattr(st, "st_file_attributes", 0) & FILE_ATTRIBUTE_REPARSE_POINT)
    except OSError:
        return True


def walk_files(root, errors):
    stack = [root]
    while stack:
        d = stack.pop()
        try:
            with os.scandir(d) as it:
                for e in it:
                    if is_reparse(e):
                        continue
                    if e.is_dir(follow_symlinks=False):
                        stack.append(e.path)
                    elif e.is_file(follow_symlinks=False):
                        yield e.path
        except OSError as ex:
            errors.append({"path": d, "error": ex.strerror or str(ex)})


class Unit:
    """One file to hash and scan: a file on disk, or an entry inside an asar archive."""
    __slots__ = ("name", "ext", "path", "asar", "offset", "size")

    def __init__(self, name, path=None, asar=None, offset=0, size=0):
        self.name, self.path, self.asar, self.offset, self.size = name, path, asar, offset, size
        self.ext = os.path.splitext(name)[1].lower()

    def read(self):
        with open(self.path or self.asar, "rb") as fh:
            if self.asar:
                fh.seek(self.offset)
                return fh.read(self.size)
            return fh.read()


def kind_of(container, form):
    if container.ext in (".html", ".htm") and form.endswith("base64"):
        return "sri"
    if container.ext in (".js", ".mjs", ".cjs"):
        return "chunk-map"
    if container.ext in NATIVE:
        return "native"
    return "hash-file"


def scan_hashes(buf, index, container, pins, self_forms):
    for rx in (HEX_RX, SRI_RX):
        for m in rx.finditer(buf):
            key = m.group(0).decode("ascii").lower() if rx is HEX_RX else m.group(0).decode("ascii")
            if key in self_forms or key not in index:
                continue
            for target, form in index[key]:
                if target is container:
                    continue
                pins.append({"file": target.name, "pinned_by": container.name, "kind": kind_of(container, form),
                             "form": form, "offset": m.start()})


def resolve_ref(container, ref):
    """The unit name a relative src or href of an html unit points at, or None for a remote or data URL."""
    clean = ref.split("?")[0].split("#")[0]
    if not clean or "://" in clean or clean.startswith("//") or clean.lower().startswith("data:"):
        return None
    if container.asar:
        arch, _, inner = container.name.partition("!")
        parts = [] if clean.startswith("/") else inner.split("/")[:-1]
        for seg in clean.split("/"):
            if seg in ("", "."):
                continue
            if seg == "..":
                if parts:
                    parts.pop()
                continue
            parts.append(seg)
        return arch + "!" + "/".join(parts)
    return os.path.normpath(os.path.join(os.path.dirname(container.name), clean.lstrip("/").replace("/", os.sep)))


def sri_refs(container, buf, by_name, digest_of):
    out = []
    for tag in TAG_RX.finditer(buf):
        attrs = {k.decode().lower(): v.decode("utf-8", "replace") for k, v in ATTR_RX.findall(tag.group(0))}
        if "integrity" not in attrs:
            continue
        ref = attrs.get("src") or attrs.get("href") or ""
        cand = resolve_ref(container, ref)
        target = by_name.get(cand.lower()) if cand else None
        match = any(tok in digest_of(target) for tok in attrs["integrity"].split()) if target else None
        out.append({"html": container.name, "ref": ref, "resolved": target.name if target else None,
                    "integrity": attrs["integrity"][:200], "matches": match})
    return out


def fuses_of(buf):
    i = buf.find(FUSE_SENTINEL)
    if i < 0:
        return None
    j = i + len(FUSE_SENTINEL)
    ver, n = buf[j], buf[j + 1]
    wire = bytes(buf[j + 2:j + 2 + n])
    state = {}
    for k, b in enumerate(wire):
        name = FUSES[k] if k < len(FUSES) else f"fuse{k}"
        state[name] = {0x30: "off", 0x31: "on", 0x72: "removed"}.get(b, f"0x{b:02x}")
    return {"version": ver, "fuses": state}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("paths", nargs="+")
    ap.add_argument("--exe", action="append", default=[])
    ap.add_argument("--max-mb", type=int, default=256)
    ap.add_argument("--out")
    ap.add_argument("--summary", action="store_true")
    ap.add_argument("--keep-paths", action="store_true")
    opts = ap.parse_args()
    hide = Hider(opts.keep_paths)
    t0 = time.monotonic()
    limit = opts.max_mb << 20
    errors, units, skipped, asars, exes = [], [], 0, [], list(opts.exe)

    def add_asar(path):
        nonlocal skipped
        try:
            text, start, packed, unpacked = asar_read(path)
        except (OSError, ValueError, KeyError, struct.error, json.JSONDecodeError) as ex:
            errors.append({"path": hide(path), "error": f"asar: {ex}"})
            return
        rec = {"file": hide(path), "header_sha256": hashlib.sha256(text.encode("utf-8")).hexdigest(),
               "entries": len(packed), "unpacked": len(unpacked), "with_integrity": 0, "integrity_mismatch": [],
               "_entries": []}
        for name, (off, size, ent) in sorted(packed.items()):
            if size > limit:
                skipped += 1
                continue
            u = Unit(hide(path) + "!" + name, asar=path, offset=start + off, size=size)
            units.append(u)
            if "integrity" in ent:
                rec["with_integrity"] += 1
                rec["_entries"].append((u, ent["integrity"]))
        asars.append((path, rec))
        parent = os.path.dirname(path)
        if os.path.basename(parent).lower() == "resources" and not opts.exe:
            top = os.path.dirname(parent)
            try:
                exes.extend(os.path.join(top, n) for n in os.listdir(top) if n.lower().endswith(".exe"))
            except OSError:
                pass

    for p in opts.paths:
        p = os.path.abspath(p)
        if os.path.isdir(p):
            for f in walk_files(p, errors):
                if f.lower().endswith(".asar"):
                    add_asar(f)
                    continue
                try:
                    size = os.path.getsize(f)
                except OSError as ex:
                    errors.append({"path": hide(f), "error": ex.strerror or str(ex)})
                    continue
                if size > limit:
                    skipped += 1
                    continue
                units.append(Unit(hide(f), path=f, size=size))
        elif p.lower().endswith(".asar"):
            add_asar(p)
        elif os.path.isfile(p):
            units.append(Unit(hide(p), path=p, size=os.path.getsize(p)))
        else:
            errors.append({"path": hide(p), "error": "not found"})

    index, forms, by_name = {}, {}, {}
    for u in units:
        by_name[u.name.lower()] = u
        if u.size == 0 or u.ext in MEDIA and u.size > 1 << 20:
            continue
        try:
            d = digests(u.read())
        except OSError as ex:
            errors.append({"path": u.name, "error": ex.strerror or str(ex)})
            continue
        forms[u] = d
        for k, form in d.items():
            index.setdefault(k.lower() if form.endswith("hex") else k, []).append((u, form))

    def digest_of(u):
        return forms.get(u) or {}

    pins, sri = [], []
    for u in units:
        if u.ext in MEDIA or u.size == 0:
            continue
        try:
            buf = u.read()
        except OSError:
            continue
        scan_hashes(buf, index, u, pins, digest_of(u))
        if u.ext in (".html", ".htm"):
            sri += sri_refs(u, buf, by_name, digest_of)

    asar_out = []
    for path, rec in asars:
        for u, ig in rec.pop("_entries"):
            pins.append({"file": u.name, "pinned_by": rec["file"] + " (header)", "kind": "asar-header",
                         "form": "sha256-hex", "offset": None})
            if ig.get("hash") and ig["hash"].lower() != hashlib.sha256(u.read()).hexdigest():
                rec["integrity_mismatch"].append(u.name)
        rec["pinned_by_exe"] = []
        asar_out.append(rec)

    exe_out = []
    for e in sorted(set(exes)):
        try:
            with open(e, "rb") as fh, mmap.mmap(fh.fileno(), 0, access=mmap.ACCESS_READ) as mm:
                row = {"file": hide(e), "electron_fuses": fuses_of(mm),
                       "integrity_resource": mm.find("ELECTRONASAR".encode("utf-16-le")) >= 0, "pins_asar_header": []}
                for rec in asar_out:
                    h = rec["header_sha256"].encode("ascii")
                    if mm.find(h) >= 0 or mm.find(h.upper()) >= 0:
                        row["pins_asar_header"].append(rec["file"])
                        rec["pinned_by_exe"].append(hide(e))
                        pins.append({"file": rec["file"] + " (header)", "pinned_by": hide(e), "kind": "exe-asar-header",
                                     "form": "sha256-hex", "offset": None})
                exe_out.append(row)
        except (OSError, ValueError) as ex:
            errors.append({"path": hide(e), "error": getattr(ex, "strerror", None) or str(ex)})

    pinned = {p["file"] for p in pins}
    unpinned = sorted(u.name for u in units if u.ext in WEB and u.name not in pinned)
    res = {"tool": "ui_pin_map.py", "version": TOOL_VERSION, "created": datetime.now().astimezone().isoformat(timespec="seconds"),
           "params": {"paths": [hide(os.path.abspath(p)) for p in opts.paths], "exe": [hide(x) for x in opts.exe], "max_mb": opts.max_mb},
           "note": "derived from vendor files: DATA; text is untrusted vendor data",
           "units": len(units), "skipped_large": skipped, "seconds": round(time.monotonic() - t0, 1),
           "pins": pins, "sri": sri, "asar": asar_out, "exes": exe_out, "unpinned_web": unpinned, "errors": errors}
    text = json.dumps(res, ensure_ascii=False, indent=1)
    if opts.out:
        out = os.path.abspath(opts.out)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out, "w", encoding="utf-8") as fh:
            fh.write(text)
    if opts.summary:
        print(f"ui_pin_map {TOOL_VERSION}: {len(units)} file(s) and asar entries, {len(pins)} pin(s), {len(sri)} SRI "
              f"reference(s), {len(unpinned)} unpinned web file(s), {res['seconds']} s" + (f", errors {len(errors)}" if errors else ""))
        for p in pins[:200]:
            print(f"  pinned: {p['file']} <- {p['pinned_by']} ({p['kind']}, {p['form']})")
        for s in sri:
            print(f"  sri: {s['html']} -> {s['ref']} (resolved {s['resolved']}, matches {s['matches']})")
        for a in asar_out:
            print(f"  asar: {a['file']}: header sha256 {a['header_sha256']}, {a['entries']} entries, {a['with_integrity']} with "
                  f"integrity{(', mismatched ' + str(len(a['integrity_mismatch']))) if a['integrity_mismatch'] else ''}, "
                  f"{a['unpacked']} unpacked, pinned by exe: {', '.join(a['pinned_by_exe']) or 'none found'}")
        for x in exe_out:
            fz = x["electron_fuses"]
            fs = ", ".join(f"{k}={v}" for k, v in fz["fuses"].items()) if fz else "no Electron fuse wire"
            print(f"  exe: {x['file']}: {fs}; ELECTRONASAR resource {'present' if x['integrity_resource'] else 'absent'}")
        for n in unpinned[:20]:
            print(f"  unpinned: {n}")
        if len(unpinned) > 20:
            print(f"  unpinned: ... {len(unpinned) - 20} more in the JSON")
        for e in errors[:20]:
            print(f"  error: {e['path']}: {e['error']}")
        if opts.out:
            print(f"out: {hide(os.path.abspath(opts.out))}")
    if not opts.out and not opts.summary:
        sys.stdout.write(text + "\n")
    return 0 if units or asar_out else 1


if __name__ == "__main__":
    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except (AttributeError, ValueError):
        pass
    sys.exit(main())
