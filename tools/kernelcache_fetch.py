#!/usr/bin/env python3
"""Fetch, verify, and cache the exact Air 24A437 decompressed kernelcache.

The host voter (tools/kaslr_slide_host.py) needs the decompressed Mach-O
kernelcache to build valid __TEXT_EXEC call-return candidates and chained-fixup
data-pointer candidates.  The old hardcoded path under tmp/oe-shm-trust was a
different image (iPhone18,2 / 27.0.1 / 24A446 kernelcache.release.v54) that
merely shares the same kernel UUID.

This module pins the exact iPhone18,4 / iOS 27.0 / 24A437 image:

  IPSW member: kernelcache.release.d23
  decompressed SHA-256: 55e83b2d63dacd10536c62f5d45e9c53489eaf003b7f6df7477b2eb3e9a62037
  kernel UUID: A5A62616-FA9C-337E-9C97-41BB2D427C63

It fetches only the ~23.5 MB ZIP64 member with HTTP Range requests (not the
12.5 GB IPSW), inflates it, strips the IM4P wrapper, LZFSE-decompresses the
kernel, verifies size/SHA-256/UUID, and atomically caches the result under
<repo>/tmp/kernelcache/24A437/kernelcache.release.d23.decompressed.

Resolver precedence:
  1. explicit path / OVERNIGHT_KC / KERNELCACHE_PATH (legacy/manual override)
  2. verified default cache path
  3. auto-fetch into the default cache path (unless --no-fetch)

CLI:
  python3 tools/kernelcache_fetch.py                 # resolve / auto-fetch
  python3 tools/kernelcache_fetch.py --print-path    # print default path only
  python3 tools/kernelcache_fetch.py --check         # verify cached file
  python3 tools/kernelcache_fetch.py --fetch         # force re-fetch
"""
from __future__ import annotations

import argparse
import ctypes
import ctypes.util
import hashlib
import json
import os
import struct
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import zlib
from pathlib import Path

DEFAULT_REPO = Path(__file__).resolve().parents[1]
CACHE_REL = ("tmp", "kernelcache", "24A437", "kernelcache.release.d23.decompressed")

META = {
    "device": "iPhone18,4",
    "product": "iPhone Air",
    "product_version": "27.0",
    "build": "24A437",
    "ipsw_name": "iPhone18,4_27.0_24A437_Restore.ipsw",
    "ipsw_url": ("https://updates.cdn-apple.com/2026FallFCS/"
                 "fdb27442-4a14-48d1-bf30-574a47241a3f/"
                 "iPhone18,4_27.0_24A437_Restore.ipsw"),
    "ipsw_size": 12508323534,
    "ipsw_sha256": "c68d66dc9fafef659c6954e260fa61a46f4b77d0f86f46e6c5bd00d0fbe2ce41",
    "member": "kernelcache.release.d23",
    "member_compressed_size": 23492460,
    "member_uncompressed_size": 23513047,
    "member_crc32": 0x3FC3CCA7,
    "im4p_sha256": "d774fbdb7ab7822f6e36297d0058e0051e6061538d7577f2fc6267c782932cd9",
    "decompressed_size": 78528512,
    "decompressed_sha256": "55e83b2d63dacd10536c62f5d45e9c53489eaf003b7f6df7477b2eb3e9a62037",
    "kernel_uuid": "A5A62616-FA9C-337E-9C97-41BB2D427C63",
    "text_exec_base": 0xFFFFFE00084B0000,
    "text_exec_size": 0x2FF8000,
    "text_exec_fileoff": 0x14AC000,
    "text_candidates": 875601,
    "data_candidates": 141368,
}

USER_AGENT = "sl0pra1n-kernelcache-fetch/1"
MH_MAGIC_64 = 0xFEEDFACF
LC_SEGMENT_64 = 0x19
LC_UUID = 0x1B
LC_FILESET_ENTRY = 0x80000035


def cache_dir(repo=None, override=None):
    env = os.environ.get("KERNELCACHE_CACHE_DIR")
    if override:
        return Path(override).expanduser()
    if env:
        return Path(env).expanduser()
    base = Path(repo) if repo else DEFAULT_REPO
    return base / "tmp" / "kernelcache" / META["build"]


def default_cache_path(repo=None, override=None):
    return cache_dir(repo, override) / Path(CACHE_REL[-1])


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        while True:
            b = fh.read(1 << 20)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def parse_macho_meta(data):
    """Return UUID, kern_base, and segments from a decompressed Mach-O."""
    if len(data) < 32:
        raise ValueError("kernelcache too small")
    magic, cpuid, sub, ft, ncmds, sizeofcmds, flags = struct.unpack_from(
        "<IiiIIII", data, 0)
    if magic != MH_MAGIC_64:
        raise ValueError("not a Mach-O 64 kernelcache")
    off = 32
    segs = {}
    kern_base = None
    kern_uuid = None
    for _ in range(ncmds):
        if off + 8 > len(data):
            break
        cmd, cs = struct.unpack_from("<II", data, off)
        if cs < 8 or off + cs > len(data):
            break
        if cmd == LC_SEGMENT_64:
            name = data[off + 8:off + 24].split(b"\0")[0].decode("latin1")
            vm, vs, fo, fs = struct.unpack_from("<QQQQ", data, off + 24)
            segs[name] = (vm, vs, fo, fs)
        elif cmd == LC_FILESET_ENTRY:
            vm, fo = struct.unpack_from("<QQ", data, off + 8)
            eidoff = struct.unpack_from("<I", data, off + 24)[0]
            if eidoff < cs:
                eid = data[off + eidoff:off + cs].split(b"\0")[0].decode("latin1")
                if eid == "com.apple.kernel":
                    kern_base = vm
                    if fo + 32 <= len(data):
                        eh = data[fo:fo + 32]
                        if struct.unpack_from("<I", eh, 0)[0] == MH_MAGIC_64:
                            en = struct.unpack_from("<I", eh, 16)[0]
                            es = struct.unpack_from("<I", eh, 20)[0]
                            body = data[fo + 32:fo + 32 + es]
                            o = 0
                            for _ in range(en):
                                if o + 8 > len(body):
                                    break
                                c2, s2 = struct.unpack_from("<II", body, o)
                                if s2 < 8:
                                    break
                                if c2 == LC_UUID and o + 24 <= len(body):
                                    u = body[o + 8:o + 24]
                                    kern_uuid = ("%02X%02X%02X%02X-%02X%02X-%02X%02X-"
                                                 "%02X%02X-%02X%02X%02X%02X%02X%02X"
                                                 % tuple(u))
                                o += s2
        off += cs
    if "__TEXT_EXEC" not in segs:
        raise ValueError("no __TEXT_EXEC segment")
    return {"uuid": kern_uuid, "kern_base": kern_base, "segments": segs}


def _der_tlv(buf, off):
    if off + 2 > len(buf):
        raise ValueError("truncated DER")
    tag = buf[off]
    l = buf[off + 1]
    off += 2
    if l & 0x80:
        n = l & 0x7F
        if n == 0 or off + n > len(buf):
            raise ValueError("bad DER length")
        l = int.from_bytes(buf[off:off + n], "big")
        off += n
    end = off + l
    if end > len(buf):
        raise ValueError("truncated DER value")
    return tag, off, end


def extract_im4p_payload(im4p):
    """Return the LZFSE payload (or raw Mach-O) from an IM4P blob."""
    if not isinstance(im4p, (bytes, bytearray)):
        raise ValueError("IM4P must be bytes")
    im4p = bytes(im4p)
    if b"IM4P" not in im4p[:64]:
        raise ValueError("not an IM4P blob")
    try:
        tag, start, end = _der_tlv(im4p, 0)
        if tag != 0x30:
            raise ValueError("IM4P outer tag is not SEQUENCE")
        o = start
        while o < end:
            t, s, e = _der_tlv(im4p, o)
            if t == 0x04:
                payload = im4p[s:e]
                if payload.startswith((b"bvx2", b"bvxn", b"\xcf\xfa\xed\xfe")):
                    return payload
            o = e
    except Exception:
        pass
    idx = im4p.find(b"bvx2")
    if idx < 0:
        idx = im4p.find(b"\xcf\xfa\xed\xfe")
    if idx < 0:
        raise ValueError("IM4P payload not found")
    return im4p[idx:]


def _lzfse_apple_compress(payload, expected_size):
    import apple_compress
    alg = getattr(apple_compress.Algorithm, "LZFSE")
    return bytes(apple_compress.decompress(payload, alg, expected_size))


def _lzfse_libcompression(payload, expected_size):
    candidates = ["/usr/lib/libcompression.dylib", "libcompression.dylib"]
    found = ctypes.util.find_library("compression")
    if found:
        candidates.insert(0, found)
    lib = None
    last = None
    for c in candidates:
        try:
            lib = ctypes.CDLL(c)
            break
        except Exception as exc:
            last = exc
    if lib is None:
        raise RuntimeError("libcompression unavailable: %r" % (last,))
    fn = lib.compression_decode_buffer
    fn.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p,
                   ctypes.c_size_t, ctypes.c_void_p, ctypes.c_uint32]
    fn.restype = ctypes.c_size_t
    dst = ctypes.create_string_buffer(expected_size)
    src = ctypes.create_string_buffer(payload)
    n = fn(dst, expected_size, src, len(payload), None, 0x801)
    if n != expected_size:
        raise RuntimeError("libcompression decode returned %d != %d"
                           % (n, expected_size))
    return dst.raw[:n]


def _lzfse_liblzfse(payload, expected_size):
    candidates = ["/usr/lib/liblzfse.so", "liblzfse.so"]
    found = ctypes.util.find_library("lzfse")
    if found:
        candidates.insert(0, found)
    lib = None
    last = None
    for c in candidates:
        try:
            lib = ctypes.CDLL(c)
            break
        except Exception as exc:
            last = exc
    if lib is None:
        raise RuntimeError("liblzfse unavailable: %r" % (last,))
    fn = lib.lzfse_decode_buffer
    fn.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p,
                   ctypes.c_size_t, ctypes.c_void_p]
    fn.restype = ctypes.c_size_t
    dst = ctypes.create_string_buffer(expected_size)
    src = ctypes.create_string_buffer(payload)
    n = fn(dst, expected_size, src, len(payload), None)
    if n != expected_size:
        raise RuntimeError("liblzfse decode returned %d != %d"
                           % (n, expected_size))
    return dst.raw[:n]


def _lzfse_cli(payload, expected_size):
    exe = None
    for cand in ("lzfse", "/usr/bin/lzfse", "/usr/local/bin/lzfse"):
        if cand.startswith("/") and os.path.exists(cand):
            exe = cand
            break
        if not cand.startswith("/"):
            for d in os.environ.get("PATH", "").split(os.pathsep):
                p = os.path.join(d, cand)
                if os.path.isfile(p) and os.access(p, os.X_OK):
                    exe = p
                    break
        if exe:
            break
    if not exe:
        raise RuntimeError("lzfse CLI not found")
    with tempfile.TemporaryDirectory(prefix="kc-lzfse-") as td:
        inp = os.path.join(td, "in.bin")
        outp = os.path.join(td, "out.bin")
        with open(inp, "wb") as fh:
            fh.write(payload)
        p = subprocess.run([exe, "-decode", "-i", inp, "-o", outp],
                           capture_output=True, timeout=180)
        if p.returncode != 0:
            raise RuntimeError("lzfse CLI rc=%s %s"
                               % (p.returncode, (p.stderr or b"")[:200]))
        out = open(outp, "rb").read()
    if len(out) != expected_size:
        raise RuntimeError("lzfse CLI size %d != %d" % (len(out), expected_size))
    return out


def lzfse_decompress(payload, expected_size):
    if payload.startswith(b"\xcf\xfa\xed\xfe"):
        if len(payload) != expected_size:
            raise RuntimeError("raw Mach-O size %d != %d"
                               % (len(payload), expected_size))
        return payload
    errors = []
    for name, fn in (
            ("apple_compress", _lzfse_apple_compress),
            ("libcompression", _lzfse_libcompression),
            ("liblzfse", _lzfse_liblzfse),
            ("lzfse-cli", _lzfse_cli)):
        try:
            out = fn(payload, expected_size)
            if len(out) != expected_size:
                raise RuntimeError("decoded size %d != %d"
                                   % (len(out), expected_size))
            return out
        except Exception as exc:
            errors.append("%s: %r" % (name, exc))
    raise RuntimeError("LZFSE decode failed: " + "; ".join(errors))


def _http_open(url, method="GET", headers=None, timeout=60):
    hdrs = {"User-Agent": USER_AGENT}
    if headers:
        hdrs.update(headers)
    req = urllib.request.Request(url, method=method, headers=hdrs)
    return urllib.request.urlopen(req, timeout=timeout)


def http_head_size(url, timeout=30, retries=3):
    last = None
    for i in range(retries):
        try:
            with _http_open(url, method="HEAD", timeout=timeout) as r:
                length = r.headers.get("Content-Length")
                ar = r.headers.get("Accept-Ranges", "")
                if not length:
                    raise RuntimeError("HEAD missing Content-Length")
                if ar and "bytes" not in ar.lower():
                    raise RuntimeError("server does not advertise byte ranges")
                return int(length)
        except Exception as exc:
            last = exc
            if i + 1 < retries:
                time.sleep(1.5 * (i + 1))
    raise RuntimeError("HEAD failed: %r" % (last,))


def http_range(url, start, end, timeout=120, retries=3):
    if start < 0 or end < start:
        raise ValueError("bad range %s-%s" % (start, end))
    want = end - start + 1
    last = None
    for i in range(retries):
        try:
            hdrs = {"Range": "bytes=%d-%d" % (start, end),
                    "Accept-Encoding": "identity"}
            with _http_open(url, headers=hdrs, timeout=timeout) as r:
                status = getattr(r, "status", None) or r.getcode()
                if status != 206:
                    raise RuntimeError("expected HTTP 206, got %s" % status)
                data = r.read()
            if len(data) != want:
                raise RuntimeError("short range read %d != %d"
                                   % (len(data), want))
            return data
        except Exception as exc:
            last = exc
            if i + 1 < retries:
                time.sleep(1.5 * (i + 1))
    raise RuntimeError("range %d-%d failed: %r" % (start, end, last))


def parse_eocd_and_cd_offset(tail, base_offset, ipsw_size, url):
    pos = tail.rfind(b"PK\x05\x06")
    eocd_pos = -1
    while pos >= 0:
        if pos + 22 <= len(tail):
            com_len = struct.unpack_from("<H", tail, pos + 20)[0]
            if pos + 22 + com_len <= len(tail):
                eocd_pos = pos
                break
        pos = tail.rfind(b"PK\x05\x06", 0, pos)
    if eocd_pos < 0:
        raise RuntimeError("ZIP EOCD not found")
    (_sig, disk, cd_disk, n_disk, n_total, cd_size, cd_off,
     _clen) = struct.unpack_from("<4sHHHHIIH", tail, eocd_pos)
    need64 = (disk == 0xFFFF or cd_disk == 0xFFFF or
              n_disk == 0xFFFF or n_total == 0xFFFF or
              cd_size == 0xFFFFFFFF or cd_off == 0xFFFFFFFF)
    if need64:
        loc_pos = tail.rfind(b"PK\x06\x07", 0, eocd_pos)
        if loc_pos < 0:
            raise RuntimeError("ZIP64 locator not found")
        (_lsig, _ldisk, z64_off,
         _ldisks) = struct.unpack_from("<4sIQI", tail, loc_pos)
        if z64_off + 56 > ipsw_size:
            raise RuntimeError("ZIP64 EOCD offset out of range")
        z64 = http_range(url, z64_off, z64_off + 55)
        (sig, _size, _vm, _vn, _disk2, _cd_disk2, _n_disk2,
         n_total, cd_size, cd_off) = struct.unpack_from(
            "<4sQHHIIQQQQ", z64, 0)
        if sig != b"PK\x06\x06":
            raise RuntimeError("bad ZIP64 EOCD signature")
    return {"n_total": n_total, "cd_size": cd_size, "cd_off": cd_off}


def parse_central_directory(cd, member):
    i = 0
    found = None
    while i + 46 <= len(cd):
        if cd[i:i + 4] != b"PK\x01\x02":
            raise RuntimeError("bad central directory entry at %d" % i)
        (sig, _vm, _vn, flags, method, _mt, _md, crc, csize, usize,
         nlen, elen, clen, disk_start, _iattr, _eattr,
         lho) = struct.unpack_from("<4sHHHHHHIIIHHHHHII", cd, i)
        name = cd[i + 46:i + 46 + nlen]
        extra = cd[i + 46 + nlen:i + 46 + nlen + elen]
        if usize == 0xFFFFFFFF or csize == 0xFFFFFFFF or lho == 0xFFFFFFFF \
                or disk_start == 0xFFFF:
            j = 0
            while j + 4 <= len(extra):
                eid, esz = struct.unpack_from("<HH", extra, j)
                j += 4
                val = extra[j:j + esz]
                j += esz
                if eid == 0x0001:
                    k = 0
                    if usize == 0xFFFFFFFF and k + 8 <= len(val):
                        usize = struct.unpack_from("<Q", val, k)[0]
                        k += 8
                    if csize == 0xFFFFFFFF and k + 8 <= len(val):
                        csize = struct.unpack_from("<Q", val, k)[0]
                        k += 8
                    if lho == 0xFFFFFFFF and k + 8 <= len(val):
                        lho = struct.unpack_from("<Q", val, k)[0]
                        k += 8
                    if disk_start == 0xFFFF and k + 4 <= len(val):
                        disk_start = struct.unpack_from("<I", val, k)[0]
                    break
        if name.decode("utf-8", "replace") == member:
            found = {"name": member, "flags": flags, "method": method,
                     "crc32": crc, "compressed_size": csize,
                     "uncompressed_size": usize, "local_header_offset": lho}
            break
        i += 46 + nlen + elen + clen
    if found is None:
        raise RuntimeError("ZIP member not found: %s" % member)
    return found


def fetch_zip_member(url, ipsw_size, member, log=print, meta=None):
    meta = meta or META
    tail_len = min(1024 * 1024, ipsw_size)
    log("kernelcache: reading ZIP tail (%d bytes)" % tail_len)
    tail = http_range(url, ipsw_size - tail_len, ipsw_size - 1)
    cdinfo = parse_eocd_and_cd_offset(tail, ipsw_size - tail_len,
                                      ipsw_size, url)
    cd_off = cdinfo["cd_off"]
    cd_size = cdinfo["cd_size"]
    if cd_off + cd_size > ipsw_size:
        raise RuntimeError("central directory out of range")
    log("kernelcache: reading central directory (%d bytes)" % cd_size)
    cd = http_range(url, cd_off, cd_off + cd_size - 1)
    entry = parse_central_directory(cd, member)
    exp = meta.get("member_compressed_size")
    if exp is not None and entry["compressed_size"] != exp:
        raise RuntimeError("member compressed size %d != expected %d"
                           % (entry["compressed_size"], exp))
    lho = entry["local_header_offset"]
    hdr = http_range(url, lho, lho + 29)
    if hdr[:4] != b"PK\x03\x04":
        raise RuntimeError("bad local file header")
    _sig, _ver, _flag, _meth, _mt, _md, _crc, _cs, _us, nlen, elen = \
        struct.unpack_from("<4sHHHHHIIIHH", hdr, 0)
    data_off = lho + 30 + nlen + elen
    csize = entry["compressed_size"]
    log("kernelcache: fetching member %s (%d compressed bytes)"
        % (member, csize))
    comp = http_range(url, data_off, data_off + csize - 1, timeout=180)
    if entry["method"] == 8:
        dec = zlib.decompressobj(-15)
        try:
            raw = dec.decompress(comp) + dec.flush()
        except Exception as exc:
            raise RuntimeError("member inflate failed: %r" % (exc,))
    elif entry["method"] == 0:
        raw = comp
    else:
        raise RuntimeError("unsupported ZIP compression method %s"
                           % entry["method"])
    if len(raw) != entry["uncompressed_size"]:
        raise RuntimeError("member size %d != expected %d"
                           % (len(raw), entry["uncompressed_size"]))
    if zlib.crc32(raw) & 0xFFFFFFFF != entry["crc32"]:
        raise RuntimeError("member CRC32 mismatch")
    return raw


def verify_kernelcache(path, meta=None, strict=True):
    meta = meta or META
    p = Path(path)
    res = {"ok": False, "path": str(p), "strict": bool(strict),
           "exact": False, "reason": "", "size": None, "sha256": None,
           "uuid": None, "text_exec": None}
    if not p.is_file():
        res["reason"] = "missing"
        return res
    try:
        data = p.read_bytes()
    except Exception as exc:
        res["reason"] = "unreadable: %r" % (exc,)
        return res
    res["size"] = len(data)
    res["sha256"] = sha256_bytes(data)
    try:
        mm = parse_macho_meta(data)
    except Exception as exc:
        res["reason"] = "not a usable Mach-O: %r" % (exc,)
        return res
    res["uuid"] = mm.get("uuid")
    te = mm.get("segments", {}).get("__TEXT_EXEC")
    res["text_exec"] = list(te) if te else None
    exact = (len(data) == meta["decompressed_size"] and
             res["sha256"] == meta["decompressed_sha256"] and
             res["uuid"] == meta["kernel_uuid"] and te is not None and
             te[0] == meta["text_exec_base"] and
             te[1] == meta["text_exec_size"] and
             te[2] == meta["text_exec_fileoff"])
    res["exact"] = bool(exact)
    if strict:
        if len(data) != meta["decompressed_size"]:
            res["reason"] = ("size %d != expected %d"
                             % (len(data), meta["decompressed_size"]))
            return res
        if res["sha256"] != meta["decompressed_sha256"]:
            res["reason"] = "sha256 mismatch"
            return res
        if res["uuid"] != meta["kernel_uuid"]:
            res["reason"] = "kernel UUID mismatch: %s" % res["uuid"]
            return res
        if not exact:
            res["reason"] = ("__TEXT_EXEC mismatch: %r" % (te,))
            return res
    else:
        if res["uuid"] != meta["kernel_uuid"]:
            res["reason"] = "kernel UUID mismatch: %s" % res["uuid"]
            return res
    res["ok"] = True
    res["reason"] = "ok" if exact else "ok (non-canonical legacy image)"
    return res


def fetch_kernelcache(dest, meta=None, log=print, url=None):
    meta = meta or META
    url = url or meta["ipsw_url"]
    dest = Path(dest)
    log("kernelcache: fetching %s %s -> %s"
        % (meta["device"], meta["build"], dest))
    size = http_head_size(url)
    if size != meta["ipsw_size"]:
        raise RuntimeError("IPSW Content-Length %d != expected %d"
                           % (size, meta["ipsw_size"]))
    raw_im4p = fetch_zip_member(url, size, meta["member"], log=log, meta=meta)
    if len(raw_im4p) != meta["member_uncompressed_size"]:
        raise RuntimeError("IM4P size %d != expected %d"
                           % (len(raw_im4p), meta["member_uncompressed_size"]))
    if sha256_bytes(raw_im4p) != meta["im4p_sha256"]:
        raise RuntimeError("IM4P sha256 mismatch")
    payload = extract_im4p_payload(raw_im4p)
    log("kernelcache: LZFSE decoding %d bytes" % len(payload))
    data = lzfse_decompress(payload, meta["decompressed_size"])
    if len(data) != meta["decompressed_size"]:
        raise RuntimeError("decompressed size %d != expected %d"
                           % (len(data), meta["decompressed_size"]))
    if sha256_bytes(data) != meta["decompressed_sha256"]:
        raise RuntimeError("decompressed sha256 mismatch")
    mm = parse_macho_meta(data)
    if mm.get("uuid") != meta["kernel_uuid"]:
        raise RuntimeError("kernel UUID %s != expected %s"
                           % (mm.get("uuid"), meta["kernel_uuid"]))
    te = mm.get("segments", {}).get("__TEXT_EXEC")
    if (not te or te[0] != meta["text_exec_base"] or
            te[1] != meta["text_exec_size"] or
            te[2] != meta["text_exec_fileoff"]):
        raise RuntimeError("__TEXT_EXEC mismatch: %r" % (te,))
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(dest.name + ".part.%d" % os.getpid())
    try:
        with open(tmp, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, dest)
    finally:
        try:
            if tmp.exists():
                tmp.unlink()
        except OSError:
            pass
    info = verify_kernelcache(dest, meta=meta, strict=True)
    if not info.get("ok"):
        raise RuntimeError("post-fetch verify failed: %s" % info.get("reason"))
    log("kernelcache: cached %s size=%d sha256=%s uuid=%s"
        % (dest, info["size"], info["sha256"], info["uuid"]))
    return info


def resolve_kernelcache(repo=None, explicit=None, fetch=True, cache_dir_override=None,
                        force=False, log=None):
    def _log(msg):
        if log:
            log(msg)
    meta = META
    explicit_path = (explicit or os.environ.get("OVERNIGHT_KC")
                     or os.environ.get("KERNELCACHE_PATH") or "")
    if explicit_path:
        p = Path(explicit_path).expanduser()
        info = verify_kernelcache(p, meta=meta, strict=False)
        if not info.get("ok"):
            raise RuntimeError("kernelcache override %s invalid: %s"
                               % (p, info.get("reason")))
        info["source"] = "explicit"
        if not info.get("exact"):
            _log("kernelcache: WARNING using non-canonical override %s "
                 "(uuid=%s sha256=%s)" % (p, info.get("uuid"), info.get("sha256")))
        else:
            _log("kernelcache: using override %s (sha256=%s)"
                 % (p, info.get("sha256")))
        return info
    cache = default_cache_path(repo, cache_dir_override)
    if cache.is_file() and not force:
        info = verify_kernelcache(cache, meta=meta, strict=True)
        if info.get("ok"):
            info["source"] = "cache"
            _log("kernelcache: using cached %s (sha256=%s)"
                 % (cache, info.get("sha256")))
            return info
        _log("kernelcache: cached file invalid (%s); %s"
             % (info.get("reason"),
                "refetching" if fetch else "not refetching"))
    if not fetch:
        raise RuntimeError(
            "kernelcache missing/invalid at %s; run "
            "'python3 tools/kernelcache_fetch.py --fetch' or pass --kernelcache PATH"
            % cache)
    info = fetch_kernelcache(cache, meta=meta, log=_log or (lambda s: None))
    info["source"] = "fetched"
    return info


def main(argv=None):
    ap = argparse.ArgumentParser(
        prog="kernelcache_fetch.py",
        description="Fetch/verify/cache the exact Air 24A437 kernelcache")
    ap.add_argument("--print-path", action="store_true",
                    help="print the default cache path without fetching")
    ap.add_argument("--check", action="store_true",
                    help="verify the cached kernelcache")
    ap.add_argument("--fetch", action="store_true",
                    help="force download/decompress into the cache")
    ap.add_argument("--force", action="store_true",
                    help="force refetch even if cache looks valid")
    ap.add_argument("--out", default=None,
                    help="explicit cache file path for --fetch")
    ap.add_argument("--cache-dir", default=None,
                    help="cache directory override")
    ap.add_argument("--kernelcache", default=None,
                    help="explicit kernelcache path to verify/use")
    ap.add_argument("--json", action="store_true", help="print JSON")
    a = ap.parse_args(argv)
    repo = DEFAULT_REPO
    cache = default_cache_path(repo, a.cache_dir)
    if a.print_path:
        print(str(cache))
        return 0
    if a.check:
        info = verify_kernelcache(a.kernelcache or cache, strict=not bool(a.kernelcache))
        if a.json:
            print(json.dumps(info, indent=1, sort_keys=True))
        else:
            print("ok=%s path=%s size=%s sha256=%s uuid=%s reason=%s"
                  % (info["ok"], info["path"], info["size"],
                     info["sha256"], info["uuid"], info["reason"]))
        return 0 if info["ok"] else 1
    if a.fetch:
        dest = Path(a.out).expanduser() if a.out else cache
        try:
            info = fetch_kernelcache(dest, log=print)
        except Exception as exc:
            print("kernelcache fetch failed: %s" % exc, file=sys.stderr)
            return 1
        if a.json:
            print(json.dumps(info, indent=1, sort_keys=True))
        else:
            print(str(info["path"]))
        return 0
    try:
        info = resolve_kernelcache(repo=repo, explicit=a.kernelcache,
                                   fetch=not a.force,
                                   cache_dir_override=a.cache_dir,
                                   force=a.force, log=print)
    except Exception as exc:
        print("kernelcache resolve failed: %s" % exc, file=sys.stderr)
        return 1
    if a.json:
        print(json.dumps(info, indent=1, sort_keys=True))
    else:
        print(str(info["path"]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
