"""StarForge Opt-In Supabase Custom Outfits (& Optional Emotes) Pack Engine.

Self-contained, additive-only installer hooked directly into the StarForge Supabase catalog:
  - By default (when the `starforge_cloud_outfits` plugin is OFF), ZERO game files are touched.
  - When the user enables/syncs the plugin:
      1. Queries Supabase (`get_catalog_manifest` RPC) for published additive outfits (7099001+)
         and optionally emotes (99001+, OFF by default so dances stay stock unless opted in).
      2. Downloads ONLY new/changed loose `.bundle` files from Supabase public CDN Storage with
         strict SHA-256 verification and atomic temp-file replacement.
      3. Atomically rebuilds additive Patch tables (`630152020.bytes`, `1775301618.bytes`,
         `2871405756.bytes`, `3425461443.bytes`, `1220401673.bundle`, `1987847729.bundle`,
         and optional emote tables) from immutable `.orig` backups.
      4. Packs custom bundles into additive `m356+.pkg` shards & registers them in `meta.pkg`
         without ever modifying stock `m0..m355.pkg` files.
      5. Writes the synced outfit metadata into `<game_root>/Lua/features/global/qol/data/custom_outfits.json`
         so F1 -> Wardrobe & Dyes immediately lists all installed outfits and 10-slot defaults.
  - When the user disables/restores the plugin:
      Removes all `9900*` / `9910*` loose bundles & additive `m356+.pkg` shards, restores every
      `.orig` Patch table & `meta.pkg`, and resets `custom_outfits.json` back to empty (`[]`).
"""
from __future__ import annotations

import bisect
import hashlib
import json
import os
import shutil
import struct
import subprocess
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Callable

import bpsr_dance_core as core


def _require_unitypy():
    import UnityPy  # lazy import so status checks & Studio boot never fail if optional deps are missing
    return UnityPy

# Public read-only Supabase catalog endpoint & publishable key (RLS-enforced: SELECT published only).
# Overridable via STARFORGE_SUPABASE_URL / STARFORGE_SUPABASE_ANON_KEY environment variables.
DEFAULT_SUPABASE_URL = "https://ahoppodutvkznenvpqqa.supabase.co"
DEFAULT_SUPABASE_ANON_KEY = "sb_publishable_k9FD9al79sF79R599gptiw_eEVzOcPm"
DEFAULT_PACK_ID = "community_default"

PATCH_BACKUP_DIR = core.BACKUP_DIR / "patch_tables"
STATE_PATH = core.APP_DATA_DIR / "cloud_catalog_state.json"
LOCAL_EMOTES_PATH = core.APP_DATA_DIR / "local_custom_emotes.json"

CUSTOM_BUNDLE_BASE = 990000000
LOCAL_EMOTE_ACTION_START = 99501
LOCAL_EMOTE_ACTION_END = 99899
LOCAL_EMOTE_BUNDLE_BASE = 991000000
LOCAL_EMOTE_TEXT_BASE = 2147100000
MODEL_STRING_POOL_BH = 1220401673
MODEL_EQUIP_COLOR_RT_BH = 1987847729
MODEL_LOD_CONFIG_BH = 3392914736
TEX_NAME_PC_CONFIG_BH = 1941973315
EQUIP_COLOR_CONFIG_BH = 2712351059
SHORTNAME_ANIMTPL_BHS = (3284919440, 1565550074, 423620023)  # ch_f_skeleton, ch_f_skeleton_delta10, ch_m_skeleton
ENGLISH_TEXT_TABLE_V2 = "3281192900.bytes"
ENGLISH_TEXT_TABLE_V1 = "1775301618.bytes"
PKG_SHARD_MAX_BYTES = 95 * 1024 * 1024

ICON_ITEM_IDS = {
    "magic01up02": 7015160,
    "winter01up02": 7015130,
    "vampire01up02": 7015150,
    "flower01up02": 7015136,
    "school01": 7015126,
    "flower01": 7015136,
    "band01": 7015146,
}

EMOTE_ICONS = {
    "dance": "ui/atlas/emote_icon/emo_icon_action_dance",
    "dance01": "ui/atlas/emote_icon/emo_icon_action_dance",
    "dance02": "ui/atlas/emote_icon/emo_icon_action_dance02",
    "idol": "ui/atlas/emote_icon/emo_icon_action_idolpose",
    "pose": "ui/atlas/emote_icon/emo_icon_action_liedowndcute01",
    "liedown": "ui/atlas/emote_icon/emo_icon_action_liedowndcute01",
    "cheer": "ui/atlas/emote_icon/emo_icon_action_cheer01",
}


def resolve_supabase_config(
    supabase_url: str | None = None,
    anon_key: str | None = None,
    pack_id: str | None = None,
) -> tuple[str, str, str]:
    url = (supabase_url or os.environ.get("STARFORGE_SUPABASE_URL") or DEFAULT_SUPABASE_URL).strip().rstrip("/")
    key = (anon_key or os.environ.get("STARFORGE_SUPABASE_ANON_KEY") or DEFAULT_SUPABASE_ANON_KEY).strip()
    pid = (pack_id or os.environ.get("STARFORGE_PACK_ID") or DEFAULT_PACK_ID).strip() or DEFAULT_PACK_ID
    return url, key, pid


def is_bpsr_running() -> bool:
    if os.name != "nt":
        return False
    try:
        out = subprocess.check_output(
            ["tasklist", "/FI", "IMAGENAME eq BPSR.exe", "/NH"],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=5,
        )
        return "BPSR.exe" in out
    except Exception:
        return False


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def djb2(s: str) -> int:
    h = 5381
    for b in s.encode("utf-8"):
        h = ((h << 5) + h + b) & 0xFFFFFFFF
    return h


_XXH3_SECRET = bytes([
    0xb8, 0xfe, 0x6c, 0x39, 0x23, 0xa4, 0x4b, 0xbe, 0x7c, 0x01, 0x81, 0x2c, 0xf7, 0x21, 0xad, 0x1c,
    0xde, 0xd4, 0x6d, 0xe9, 0x83, 0x90, 0x97, 0xdb, 0x72, 0x40, 0xa4, 0xa4, 0xb7, 0xb3, 0x67, 0x1f,
    0xcb, 0x79, 0xe6, 0x4e, 0xcc, 0xc0, 0xe5, 0x78, 0x82, 0x5a, 0xd0, 0x7d, 0xcc, 0xff, 0x72, 0x21,
    0xb8, 0x08, 0x46, 0x74, 0xf7, 0x43, 0x24, 0x8e, 0xe0, 0x35, 0x90, 0xe6, 0x81, 0x3a, 0x26, 0x4c,
    0x3c, 0x28, 0x52, 0xbb, 0x91, 0xc3, 0x00, 0xcb, 0x88, 0xd0, 0x65, 0x8b, 0x1b, 0x53, 0x2e, 0xa3,
    0x71, 0x64, 0x48, 0x97, 0xa2, 0x0d, 0xf9, 0x4e, 0x38, 0x19, 0xef, 0x46, 0xa9, 0xde, 0xac, 0xd8,
    0xa8, 0xfa, 0x76, 0x3f, 0xe3, 0x9c, 0x34, 0x3f, 0xf9, 0xdc, 0xbb, 0xc7, 0xc7, 0x0b, 0x4f, 0x1d,
    0x8a, 0x51, 0xe0, 0x4b, 0xcd, 0xb4, 0x59, 0x31, 0xc8, 0x9f, 0x7e, 0xc9, 0xd9, 0x78, 0x73, 0x64,
    0xea, 0xc5, 0xac, 0x83, 0x34, 0xd3, 0xeb, 0xc3, 0xc5, 0x81, 0xa0, 0xff, 0xfa, 0x13, 0x63, 0xeb,
    0x17, 0x0d, 0xdd, 0x51, 0xb7, 0xf0, 0xda, 0x49, 0xd3, 0x16, 0x55, 0x26, 0x29, 0xd4, 0x68, 0x9e,
    0x2b, 0x16, 0xbe, 0x58, 0x7d, 0x47, 0xa1, 0xfc, 0x8f, 0xf8, 0xb8, 0xd1, 0x7a, 0xd0, 0x31, 0xce,
    0x45, 0xcb, 0x3a, 0x8f, 0x95, 0x16, 0x04, 0x28, 0xaf, 0xd7, 0xfb, 0xca, 0xbb, 0x4b, 0x40, 0x7e,
])
_XXH_P32_2 = 0x85EBCA77
_XXH_P64_1 = 0x9E3779B185EBCA87
_XXH_P64_2 = 0xC2B2AE3D27D4EB4F
_XXH_P64_3 = 0x165667B19E3779F9
_XXH_P64_4 = 0x85EBCA77C2B2AE63
_XXH_M64 = 0xFFFFFFFFFFFFFFFF
_XXH_M32 = 0xFFFFFFFF


def _xxh3_128(text: str, seed: int = 0) -> bytes:
    """Exact Unity/Rukhanka `FixedStringExtensions.CalculateHash128(text)` (XXH3_128bits)."""
    def _u32(b: bytes, o: int) -> int:
        return struct.unpack_from("<I", b, o)[0]

    def _u64(b: bytes, o: int) -> int:
        return struct.unpack_from("<Q", b, o)[0]

    def _bswap32(x: int) -> int:
        return struct.unpack(">I", struct.pack("<I", x & _XXH_M32))[0]

    def _bswap64(x: int) -> int:
        return struct.unpack(">Q", struct.pack("<Q", x & _XXH_M64))[0]

    def _mul128(a: int, b: int) -> tuple[int, int]:
        p = (a & _XXH_M64) * (b & _XXH_M64)
        return p & _XXH_M64, (p >> 64) & _XXH_M64

    def _mul128_fold64(a: int, b: int) -> int:
        lo_, hi_ = _mul128(a, b)
        return (lo_ ^ hi_) & _XXH_M64

    def _avalanche(h: int) -> int:
        h = (h ^ (h >> 37)) & _XXH_M64
        h = (h * 0x165667919E3779F9) & _XXH_M64
        return (h ^ (h >> 32)) & _XXH_M64

    def _xxh64_avalanche(h: int) -> int:
        h = (h ^ (h >> 33)) & _XXH_M64
        h = (h * _XXH_P64_2) & _XXH_M64
        h = (h ^ (h >> 29)) & _XXH_M64
        h = (h * _XXH_P64_3) & _XXH_M64
        return (h ^ (h >> 32)) & _XXH_M64

    data = text.encode("utf-8")
    n = len(data)
    if n == 0:
        lo = _xxh64_avalanche((seed ^ _u64(_XXH3_SECRET, 64) ^ _u64(_XXH3_SECRET, 72)) & _XXH_M64)
        hi = _xxh64_avalanche((seed ^ _u64(_XXH3_SECRET, 80) ^ _u64(_XXH3_SECRET, 88)) & _XXH_M64)
    elif 1 <= n <= 3:
        c1, c2, c3 = data[0], data[n >> 1], data[n - 1]
        combined_l = ((c1 << 16) | (c2 << 24) | c3 | (n << 8)) & _XXH_M32
        combined_h = (((_bswap32(combined_l) << 13) | (_bswap32(combined_l) >> 19)) & _XXH_M32)
        bitflipl = ((_u32(_XXH3_SECRET, 0) ^ _u32(_XXH3_SECRET, 4)) + seed) & _XXH_M64
        bitfliph = ((_u32(_XXH3_SECRET, 8) ^ _u32(_XXH3_SECRET, 12)) - seed) & _XXH_M64
        lo = _xxh64_avalanche((combined_l ^ bitflipl) & _XXH_M64)
        hi = _xxh64_avalanche((combined_h ^ bitfliph) & _XXH_M64)
    elif 4 <= n <= 8:
        s = seed ^ (_bswap32(seed & _XXH_M32) << 32)
        in64 = (_u32(data, 0) + (_u32(data, n - 4) << 32)) & _XXH_M64
        bitflip = ((_u64(_XXH3_SECRET, 16) ^ _u64(_XXH3_SECRET, 24)) + s) & _XXH_M64
        lo, hi = _mul128(in64 ^ bitflip, (_XXH_P64_1 + (n << 2)) & _XXH_M64)
        hi = (hi + (lo << 1)) & _XXH_M64
        lo ^= (hi >> 3)
        lo ^= (lo >> 35)
        lo = (lo * 0x9FB21C651E98DF25) & _XXH_M64
        lo ^= (lo >> 28)
        hi = _avalanche(hi)
    elif 9 <= n <= 16:
        bitflip1 = ((_u64(_XXH3_SECRET, 32) ^ _u64(_XXH3_SECRET, 40)) - seed) & _XXH_M64
        bitflip2 = ((_u64(_XXH3_SECRET, 48) ^ _u64(_XXH3_SECRET, 56)) + seed) & _XXH_M64
        in_lo = _u64(data, 0)
        in_hi = _u64(data, n - 8)
        lo, hi = _mul128(in_lo ^ in_hi ^ bitflip1, _XXH_P64_1)
        lo = (lo + ((n - 1) << 54)) & _XXH_M64
        in_hi ^= bitflip2
        hi = (hi + in_hi + ((in_hi & _XXH_M32) * (_XXH_P32_2 - 1))) & _XXH_M64
        lo ^= _bswap64(hi)
        h128_lo, h128_hi = _mul128(lo, _XXH_P64_2)
        h128_hi = (h128_hi + hi * _XXH_P64_2) & _XXH_M64
        lo, hi = _avalanche(h128_lo), _avalanche(h128_hi)
    elif 17 <= n <= 128:
        acc_lo = (n * _XXH_P64_1) & _XXH_M64
        acc_hi = 0

        def _mix32(off_a: int, off_b: int, sec_off: int) -> None:
            nonlocal acc_lo, acc_hi
            d0, d1 = _u64(data, off_a), _u64(data, off_a + 8)
            d2, d3 = _u64(data, off_b), _u64(data, off_b + 8)
            s0, s1 = _u64(_XXH3_SECRET, sec_off), _u64(_XXH3_SECRET, sec_off + 8)
            s2, s3 = _u64(_XXH3_SECRET, sec_off + 16), _u64(_XXH3_SECRET, sec_off + 24)
            acc_lo = (acc_lo + _mul128_fold64((d0 ^ (s0 + seed)) & _XXH_M64, (d1 ^ (s1 - seed)) & _XXH_M64)) & _XXH_M64
            acc_lo = (acc_lo ^ ((d2 + d3) & _XXH_M64)) & _XXH_M64
            acc_hi = (acc_hi + _mul128_fold64((d2 ^ (s2 + seed)) & _XXH_M64, (d3 ^ (s3 - seed)) & _XXH_M64)) & _XXH_M64
            acc_hi = (acc_hi ^ ((d0 + d1) & _XXH_M64)) & _XXH_M64

        if n > 32:
            if n > 64:
                if n > 96:
                    _mix32(48, n - 64, 96)
                _mix32(32, n - 48, 64)
            _mix32(16, n - 32, 32)
        _mix32(0, n - 16, 0)
        lo = _avalanche((acc_lo + acc_hi) & _XXH_M64)
        hi = (-_avalanche(((acc_lo * _XXH_P64_1) + (acc_hi * _XXH_P64_4) + ((n - seed) * _XXH_P64_2)) & _XXH_M64)) & _XXH_M64
    else:
        raise ValueError(f"Unsupported string length for XXH3_128: {n}")
    return struct.pack("<QQ", lo, hi)


def _deterministic_emote_cab(bundle_hash: int) -> str:
    return "CAB-" + hashlib.md5(f"starforge_emote:{int(bundle_hash)}".encode("utf-8")).hexdigest()


def _build_raw_textasset(name: str, payload: bytes) -> bytes:
    nb = name.encode("utf-8")
    pad_n = (4 - (len(nb) % 4)) % 4
    pad_p = (4 - (len(payload) % 4)) % 4
    return (
        struct.pack("<I", len(nb))
        + nb
        + (b"\x00" * pad_n)
        + struct.pack("<I", len(payload))
        + payload
        + (b"\x00" * pad_p)
    )


def _replace_textasset_raw(raw_obj: bytes, new_name: str, new_payload: bytes) -> bytes:
    nlen = struct.unpack_from("<I", raw_obj, 0)[0]
    pad_old = (4 - (nlen & 3)) & 3
    slen = struct.unpack_from("<I", raw_obj, 4 + nlen + pad_old)[0]
    pad_val = (4 - (slen & 3)) & 3
    tail = raw_obj[8 + nlen + pad_old + slen + pad_val :]
    return _build_raw_textasset(new_name, new_payload) + tail


def _extract_textasset_payload(raw_obj: bytes) -> tuple[str, bytes]:
    nlen = struct.unpack_from("<I", raw_obj, 0)[0]
    name = raw_obj[4 : 4 + nlen].decode("utf-8", errors="replace")
    pad = (4 - (nlen & 3)) & 3
    slen = struct.unpack_from("<I", raw_obj, 4 + nlen + pad)[0]
    start = 8 + nlen + pad
    return name, raw_obj[start : start + slen]


def _md5_file(path: Path) -> str:
    h = hashlib.md5()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest().lower()


_MD5LIST_CACHE: dict[str, tuple[float, dict[str, tuple[str, int]]]] = {}


def _load_md5list(game_root: Path) -> dict[str, tuple[str, int]]:
    """Parse `<game_root>/md5list.txt` -> `{rel_posix_path: (md5_hex, size_bytes)}` (cached by mtime)."""
    md5_path = game_root / "md5list.txt"
    if not md5_path.exists():
        return {}
    try:
        mtime = md5_path.stat().st_mtime
    except OSError:
        return {}
    cache_key = str(md5_path.resolve()).lower()
    cached = _MD5LIST_CACHE.get(cache_key)
    if cached and cached[0] == mtime:
        return cached[1]
    table: dict[str, tuple[str, int]] = {}
    try:
        for line in md5_path.read_text(encoding="utf-8", errors="ignore").splitlines():
            parts = line.strip().split(",")
            if len(parts) < 3:
                continue
            digest = parts[0].strip().lower()
            try:
                size = int(parts[1].strip())
            except ValueError:
                continue
            rel = parts[2].strip().replace("\\", "/")
            if len(digest) == 32 and rel:
                table[rel] = (digest, size)
    except Exception:
        return {}
    _MD5LIST_CACHE[cache_key] = (mtime, table)
    return table


def _game_root_from_patch_dir(patch_dir: Path) -> Path | None:
    try:
        cand = patch_dir.resolve().parents[3]
        if (cand / "md5list.txt").exists() or (cand / "BPSR_Data").exists():
            return cand
    except IndexError:
        pass
    return None


def _is_stock_english_text_table(path: Path) -> bool:
    """Return True if `1775301618.bytes` parses cleanly with zero StarForge keys (>= 2147000000)."""
    try:
        d = path.read_bytes()
        if len(d) < 4:
            return False
        cnt = struct.unpack_from("<I", d, 0)[0]
        p = 4
        max_k = 0
        for _ in range(cnt):
            if p + 6 > len(d):
                return False
            k, sl = struct.unpack_from("<IH", d, p)
            if k > max_k:
                max_k = k
            p += 6 + sl
        return p == len(d) and max_k < 2147000000
    except Exception:
        return False


def _ensure_versioned_backup(
    src: Path,
    bk: Path,
    game_root: Path | None,
    md5list_rel: str,
    label: str,
) -> Path:
    """Ensure `.orig` backup matches the currently installed BPSR build (`md5list.txt`).

    - When the live file matches `md5list.txt`, automatically refreshes missing/stale `.orig`
      backups so BPSR updates are picked up seamlessly.
    - When `md5list.txt` expects a newer hash and NEITHER live NOR `.orig` matches it, raises
      a clear RuntimeError instead of silently rolling back a newer game update.
    - For region hot-downloaded tables absent from `md5list.txt` (`1775301618.bytes`), auto-
      refreshes `.orig` whenever the live file is verified unmodded stock.
    """
    bk.parent.mkdir(parents=True, exist_ok=True)
    expected: tuple[str, int] | None = None
    if game_root is not None:
        expected = _load_md5list(game_root).get(md5list_rel)

    if expected is not None:
        exp_md5, exp_size = expected
        if src.exists() and src.stat().st_size == exp_size and _md5_file(src) == exp_md5:
            if not bk.exists() or bk.stat().st_size != exp_size or _md5_file(bk) != exp_md5:
                shutil.copy2(src, bk)
            return bk
        if bk.exists() and bk.stat().st_size == exp_size and _md5_file(bk) == exp_md5:
            return bk
        ver_note = ""
        if game_root is not None and (game_root / "verlist.txt").exists():
            try:
                ver_txt = (game_root / "verlist.txt").read_text(encoding="utf-8", errors="ignore").strip().split(",")[0].strip()
                if ver_txt:
                    ver_note = f" (build {ver_txt})"
            except Exception:
                pass
        raise RuntimeError(
            f"BPSR updated{ver_note} and `{label}` does not match the cached stock backup "
            f"(expected MD5 {exp_md5[:10]}). Close BPSR, run StarLauncher -> Verify / Repair "
            f"once (restores stock Patch tables in a few seconds), then click Sync again."
        )

    if src.exists() and src.name == "1775301618.bytes" and _is_stock_english_text_table(src):
        if not bk.exists() or _md5_file(src) != _md5_file(bk):
            shutil.copy2(src, bk)
        return bk
    if not bk.exists():
        if not src.exists():
            raise FileNotFoundError(f"Missing Patch file to back up: {src}")
        shutil.copy2(src, bk)
    return bk


def _restore_patch_file_safe(patch_dir: Path, filename: str, legacy_bk: Path | None = None) -> bool:
    """Restore a Patch file from its `.orig` backup ONLY if that backup matches `md5list.txt`."""
    if not patch_dir.exists():
        return False
    game_root = _game_root_from_patch_dir(patch_dir)
    expected = (
        _load_md5list(game_root).get(f"BPSR_Data/StreamingAssets/container/Patch/{filename}")
        if game_root is not None
        else None
    )
    src = patch_dir / filename
    candidates = [PATCH_BACKUP_DIR / f"{filename}.orig"]
    if legacy_bk is not None and legacy_bk not in candidates:
        candidates.append(legacy_bk)

    if expected is not None:
        exp_md5, exp_size = expected
        if src.exists() and src.stat().st_size == exp_size and _md5_file(src) == exp_md5:
            # Live file is already stock for the current patch; refresh primary backup and drop stale backups.
            PATCH_BACKUP_DIR.mkdir(parents=True, exist_ok=True)
            primary = candidates[0]
            if not primary.exists() or primary.stat().st_size != exp_size or _md5_file(primary) != exp_md5:
                shutil.copy2(src, primary)
            return False
        for bk in candidates:
            if bk.exists() and bk.stat().st_size == exp_size and _md5_file(bk) == exp_md5:
                shutil.copy2(bk, src)
                return True
        # Never overwrite a newer game patch with a stale .orig backup!
        return False

    if filename == "1775301618.bytes" and src.exists() and _is_stock_english_text_table(src):
        PATCH_BACKUP_DIR.mkdir(parents=True, exist_ok=True)
        primary = candidates[0]
        if not primary.exists() or _md5_file(src) != _md5_file(primary):
            shutil.copy2(src, primary)
        return False
    for bk in candidates:
        if bk.exists():
            shutil.copy2(bk, src)
            return True
    return False


def _ensure_patch_backup(patch_dir: Path, filename: str) -> Path:
    bk = PATCH_BACKUP_DIR / f"{filename}.orig"
    src = patch_dir / filename
    game_root = _game_root_from_patch_dir(patch_dir)
    return _ensure_versioned_backup(
        src=src,
        bk=bk,
        game_root=game_root,
        md5list_rel=f"BPSR_Data/StreamingAssets/container/Patch/{filename}",
        label=f"Patch/{filename}",
    )


def _ensure_meta_pkg_backup(game_root: Path) -> Path:
    bk = PATCH_BACKUP_DIR / "meta.pkg.orig"
    src = core.container_dir(game_root) / "meta.pkg"
    return _ensure_versioned_backup(
        src=src,
        bk=bk,
        game_root=game_root,
        md5list_rel="BPSR_Data/StreamingAssets/container/meta.pkg",
        label="container/meta.pkg",
    )


def _active_english_text_table(patch_dir: Path) -> str:
    if (patch_dir / ENGLISH_TEXT_TABLE_V2).exists():
        return ENGLISH_TEXT_TABLE_V2
    return ENGLISH_TEXT_TABLE_V1


def _encode_7bit_int(n: int) -> bytes:
    out = bytearray()
    while n >= 0x80:
        out.append((n & 0x7F) | 0x80)
        n >>= 7
    out.append(n)
    return bytes(out)


def _preflight_stock_backups(
    game_root: Path,
    need_outfits: bool,
    need_emotes: bool,
) -> None:
    """Validate/refresh all needed `.orig` stock backups against `md5list.txt` before mutating files."""
    patch_dir = core.container_dir(game_root) / "Patch"
    _ensure_meta_pkg_backup(game_root)
    files = ["630152020.bytes", _active_english_text_table(patch_dir)]
    if need_outfits:
        files.extend([
            "2871405756.bytes",
            "3425461443.bytes",
            f"{MODEL_STRING_POOL_BH}.bundle",
            f"{MODEL_EQUIP_COLOR_RT_BH}.bundle",
        ])
    if need_emotes:
        files.extend([
            "3413812338.bytes",
            "1218259662.bytes",
            f"{core.ANIMINFO_BUNDLE_HASH}.bundle",
        ])
        for st_bh in SHORTNAME_ANIMTPL_BHS:
            if (patch_dir / f"{st_bh}.bundle").exists():
                files.append(f"{st_bh}.bundle")
    for fn in files:
        _ensure_patch_backup(patch_dir, fn)


def load_local_state() -> dict[str, Any]:
    if not STATE_PATH.exists():
        return {"catalog_version": 0, "bundles": {}, "outfits": [], "emotes": [], "installed": False}
    try:
        data = json.loads(STATE_PATH.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            return data
    except Exception:
        pass
    return {"catalog_version": 0, "bundles": {}, "outfits": [], "emotes": [], "installed": False}


def save_local_state(state: dict[str, Any]) -> None:
    STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    tmp = STATE_PATH.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, indent=2), encoding="utf-8")
    tmp.replace(STATE_PATH)


# ---------------------------------------------------------------------------
# Supabase REST / RPC Helpers
# ---------------------------------------------------------------------------

def _supabase_headers(anon_key: str) -> dict[str, str]:
    headers = {
        "apikey": anon_key,
        "Accept": "application/json",
        "User-Agent": "StarForge-Studio/1.4",
    }
    if anon_key.startswith("eyJ"):
        headers["Authorization"] = f"Bearer {anon_key}"
    return headers


def check_remote_catalog(
    supabase_url: str | None = None,
    anon_key: str | None = None,
    pack_id: str | None = None,
    timeout: float = 8.0,
) -> dict[str, Any]:
    """Lightweight status check against Supabase `catalog_meta` + local install state."""
    url, key, pid = resolve_supabase_config(supabase_url, anon_key, pack_id)
    local = load_local_state()
    local_ver = int(local.get("catalog_version") or 0)
    installed_outfits = len(local.get("outfits") or [])
    installed_emotes = len(local.get("emotes") or [])
    installed = bool(local.get("installed") or installed_outfits > 0 or installed_emotes > 0)

    out: dict[str, Any] = {
        "connected": False,
        "supabase_url": url,
        "pack_id": pid,
        "installed": installed,
        "local_version": local_ver,
        "installed_outfits": installed_outfits,
        "installed_emotes": installed_emotes,
        "include_outfits": bool(local.get("include_outfits", True)),
        "include_emotes": bool(local.get("include_emotes", False)),
        "remote_version": None,
        "remote_outfits": 0,
        "remote_emotes": 0,
        "update_available": False,
        "outfits": [
            {"fashion_id": o.get("fashion_id"), "name": o.get("name"), "dye_slots": o.get("dye_slots", 10)}
            for o in (local.get("outfits") or [])
        ],
        "error": None,
    }
    try:
        req = urllib.request.Request(
            f"{url}/rest/v1/catalog_meta?select=catalog_version,published_outfits_count,published_emotes_count,updated_at&id=eq.1",
            headers=_supabase_headers(key),
            method="GET",
        )
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            rows = json.loads(resp.read().decode("utf-8"))
        if isinstance(rows, list) and rows:
            meta = rows[0]
            rver = int(meta.get("catalog_version") or 0)
            out["connected"] = True
            out["remote_version"] = rver
            out["remote_outfits"] = int(meta.get("published_outfits_count") or 0)
            out["remote_emotes"] = int(meta.get("published_emotes_count") or 0)
            out["updated_at"] = meta.get("updated_at")
            out["update_available"] = (not installed) or (rver > local_ver)
    except Exception as exc:
        out["error"] = str(exc)
    return out


def fetch_catalog_manifest(
    supabase_url: str,
    anon_key: str,
    since_version: int = 0,
    pack_id: str = DEFAULT_PACK_ID,
    timeout: float = 20.0,
) -> dict[str, Any]:
    """Fetch full published catalog manifest from Supabase via PostgREST RPC `get_catalog_manifest`."""
    base = supabase_url.rstrip("/")
    headers = {**_supabase_headers(anon_key), "Content-Type": "application/json"}
    body = json.dumps({"p_since_version": int(since_version), "p_pack_id": pack_id}).encode("utf-8")
    req = urllib.request.Request(f"{base}/rest/v1/rpc/get_catalog_manifest", data=body, headers=headers, method="POST")
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        data = json.loads(resp.read().decode("utf-8"))
        if isinstance(data, dict):
            data.setdefault("storage_base_url", f"{base}/storage/v1/object/public")
            return data
        raise RuntimeError("Invalid manifest response from Supabase.")


def _download_verified(url: str, dest: Path, expected_sha256: str, timeout: float = 60.0) -> int:
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists() and expected_sha256 and _sha256_file(dest).lower() == expected_sha256.lower():
        return 0
    req = urllib.request.Request(url, headers={"User-Agent": "StarForge-Studio/1.4"})
    fd, tmp_name = tempfile.mkstemp(prefix="sf_dl_", suffix=".tmp", dir=str(dest.parent))
    os.close(fd)
    tmp_path = Path(tmp_name)
    try:
        h = hashlib.sha256()
        total = 0
        with urllib.request.urlopen(req, timeout=timeout) as resp, tmp_path.open("wb") as out:
            while True:
                chunk = resp.read(256 * 1024)
                if not chunk:
                    break
                out.write(chunk)
                h.update(chunk)
                total += len(chunk)
        got = h.hexdigest().lower()
        if expected_sha256 and got != expected_sha256.lower():
            raise RuntimeError(f"SHA-256 mismatch for {dest.name}: expected {expected_sha256[:12]}, got {got[:12]}")
        tmp_path.replace(dest)
        return total
    finally:
        if tmp_path.exists():
            try:
                tmp_path.unlink()
            except OSError:
                pass


# ---------------------------------------------------------------------------
# Additive Binary Patch Table & Custom Shard Rebuilders (100% Reversible)
# ---------------------------------------------------------------------------

def _parse_ztable(raw: bytes) -> dict[str, Any]:
    schema_hash = raw[:8]
    n_rows, ver, fixed_bytes = struct.unpack_from("<III", raw, 8)
    assert fixed_bytes % n_rows == 0
    stride = fixed_bytes // n_rows
    keys = list(struct.unpack_from(f"<{n_rows}q", raw, 20))
    rows_base = 20 + n_rows * 8
    rows = [bytearray(raw[rows_base + i * stride : rows_base + (i + 1) * stride]) for i in range(n_rows)]
    p = rows_base + fixed_bytes
    pools: list[tuple[int, bytearray]] = []
    while p + 8 <= len(raw):
        pid, plen = struct.unpack_from("<II", raw, p)
        pools.append((pid, bytearray(raw[p + 8 : p + 8 + plen])))
        p += 8 + plen
    assert p == len(raw), f"ZTable parse mismatch: {p} != {len(raw)}"
    return {"schema_hash": schema_hash, "ver": ver, "stride": stride, "keys": keys, "rows": rows, "pools": pools}


def _serialize_ztable(zt: dict[str, Any]) -> bytes:
    n_rows = len(zt["keys"])
    stride = zt["stride"]
    out = bytearray()
    out += zt["schema_hash"]
    out += struct.pack("<III", n_rows, zt["ver"], n_rows * stride)
    out += struct.pack(f"<{n_rows}q", *zt["keys"])
    for r in zt["rows"]:
        out += r
    for pid, pbuf in zt["pools"]:
        out += struct.pack("<II", pid, len(pbuf))
        out += pbuf
    return bytes(out)


def _append_ztable_string(zt: dict[str, Any], text: str) -> int:
    for pid, pbuf in zt["pools"]:
        if pid == 6:
            off = len(pbuf)
            tb = text.encode("utf-8")
            pbuf += struct.pack("<H", len(tb)) + tb
            return off
    raise RuntimeError("Pool 6 (string pool) not found in ZTable")


def _append_ztable_pool1_u32_list(zt: dict[str, Any], values: list[int]) -> int:
    for pid, pbuf in zt["pools"]:
        if pid == 1:
            off = len(pbuf)
            pbuf += struct.pack(f"<H{len(values)}I", len(values), *values)
            return off
    raise RuntimeError("Pool 1 not found in ZTable")


def _extract_bundle_container_addrs(bundle_path: Path, bundle_hash: int) -> list[tuple[int, int]]:
    UnityPy = _require_unitypy()
    env = UnityPy.load(bundle_path.read_bytes())
    out: list[tuple[int, int]] = []
    for obj in env.objects:
        if obj.type.name == "AssetBundle":
            tt = obj.read_typetree()
            for k, _ in tt.get("m_Container", []):
                ks = str(k).strip()
                if ks.isdigit():
                    out.append((int(ks), int(bundle_hash)))
            break
    return out


def _repack_stock_patch_bundle(env) -> bytes:
    items = list(env.file.files.items())
    cab_name, cab_file = items[0]
    cab_bytes = cab_file.save()
    extra = []
    for fn, fo in items[1:]:
        eb = fo.save() if hasattr(fo, "save") else bytes(fo.bytes)
        extra.append((fn, eb, 0))
    repacked, _, _ = core.pack_unityfs_exact(
        cab_name=cab_name,
        cab_bytes=cab_bytes,
        target_size=None,
        engine_version="2022.3.59f1",
        extra_files=extra or None,
    )
    return repacked


def _patch_resource_catalog(patch_dir: Path, new_addrs: list[tuple[int, int]], new_bhs: list[int]) -> dict[str, int]:
    bk = _ensure_patch_backup(patch_dir, "630152020.bytes")
    b = bk.read_bytes()
    n0 = struct.unpack_from("<I", b, 0)[0]
    sec0_end = 4 + n0 * 8
    sec0_body = b[4:sec0_end]
    existing_addrs = {struct.unpack_from("<I", b, 4 + i * 8)[0] for i in range(n0)}
    deduped = []
    seen = set()
    for ah, bh in new_addrs:
        iah = int(ah)
        if iah in existing_addrs or iah in seen:
            continue
        seen.add(iah)
        deduped.append((iah, int(bh)))

    p = sec0_end
    n1 = struct.unpack_from("<I", b, p)[0]
    p += 4
    for _ in range(n1):
        p += 1 + b[p] + 4
    sec1_bytes = b[sec0_end:p]

    sec2_start = p
    n2 = struct.unpack_from("<I", b, p)[0]
    p += 4
    for _ in range(n2):
        _, nd = struct.unpack_from("<II", b, p)
        p += 8 + nd * 4
    sec2_body = b[sec2_start + 4 : p]
    tail_bytes = b[p:]

    add_sec0 = b"".join(struct.pack("<II", ah, bh) for ah, bh in deduped)
    add_sec2 = b"".join(struct.pack("<II", bh, 0) for bh in new_bhs)
    out = (
        struct.pack("<I", n0 + len(deduped))
        + sec0_body
        + add_sec0
        + sec1_bytes
        + struct.pack("<I", n2 + len(new_bhs))
        + sec2_body
        + add_sec2
        + tail_bytes
    )
    (patch_dir / "630152020.bytes").write_bytes(out)
    return {"orig_addrs": n0, "added_addrs": len(deduped), "added_bundles": len(new_bhs)}


def _patch_english_text_table(patch_dir: Path, text_entries: list[tuple[int, str]]) -> dict[str, Any]:
    fn = _active_english_text_table(patch_dir)
    bk = _ensure_patch_backup(patch_dir, fn)
    d = bk.read_bytes()

    if fn == ENGLISH_TEXT_TABLE_V2:
        # BPSR 1.0.47613.269+ indexed English string-pool table (3281192900.bytes)
        pair_cnt = struct.unpack_from("<I", d, 0)[0]
        pairs_end = 4 + pair_cnt * 8
        keys: list[int] = []
        idxs: list[int] = []
        for i in range(pair_cnt):
            k, sidx = struct.unpack_from("<II", d, 4 + i * 8)
            keys.append(k)
            idxs.append(sidx)
        str_cnt = struct.unpack_from("<I", d, pairs_end)[0]
        p = pairs_end + 4
        for _ in range(str_cnt):
            length = 0
            shift = 0
            while True:
                b = d[p]
                p += 1
                length |= (b & 0x7F) << shift
                if (b & 0x80) == 0:
                    break
                shift += 7
            p += length
        str_body = d[pairs_end + 4 : p]
        tail = d[p:]
        assert len(tail) == 8, f"Unexpected trailing bytes in {fn}: {len(tail)}"

        existing = set(keys)
        extra_strings = bytearray()
        added = 0
        next_str_idx = str_cnt
        for k, txt in sorted(dict(text_entries).items(), key=lambda x: x[0]):
            ik = int(k)
            if ik in existing:
                continue
            tb = str(txt).encode("utf-8")
            extra_strings += _encode_7bit_int(len(tb)) + tb
            pos = bisect.bisect_left(keys, ik)
            keys.insert(pos, ik)
            idxs.insert(pos, next_str_idx)
            existing.add(ik)
            next_str_idx += 1
            added += 1

        pairs_out = bytearray(struct.pack("<I", len(keys)))
        for k, sidx in zip(keys, idxs):
            pairs_out += struct.pack("<II", k, sidx)
        out = bytes(pairs_out) + struct.pack("<I", next_str_idx) + str_body + bytes(extra_strings) + tail
        (patch_dir / fn).write_bytes(out)
        return {"orig_count": pair_cnt, "added": added, "table": fn}

    # Legacy V1 format (1775301618.bytes)
    cnt = struct.unpack_from("<I", d, 0)[0]
    p = 4
    last_k = 0
    for _ in range(cnt):
        k, sl = struct.unpack_from("<IH", d, p)
        last_k = k
        p += 6 + sl
    assert p == len(d), "Unexpected trailing bytes in 1775301618.bytes"
    sorted_new = sorted(dict(text_entries).items(), key=lambda x: x[0])
    assert sorted_new[0][0] > last_k, f"Text IDs must exceed max stock key {last_k}"
    extra = bytearray()
    for k, txt in sorted_new:
        tb = txt.encode("utf-8")
        extra += struct.pack("<IH", k, len(tb)) + tb
    out = struct.pack("<I", cnt + len(sorted_new)) + d[4:] + bytes(extra)
    (patch_dir / fn).write_bytes(out)
    return {"orig_count": cnt, "added": len(sorted_new), "table": fn}


def _patch_fashion_table(patch_dir: Path, outfits: list[dict[str, Any]]) -> dict[str, Any]:
    bk = _ensure_patch_backup(patch_dir, "2871405756.bytes")
    zt = _parse_ztable(bk.read_bytes())
    keys = zt["keys"]
    is_sorted = keys == sorted(keys)
    tpl_10 = bytes(zt["rows"][keys.index(701516002)])
    tpl_4 = bytes(zt["rows"][keys.index(7015146)])
    for spec in outfits:
        fid = int(spec["fashion_id"])
        if fid in zt["keys"]:
            continue
        str_off = _append_ztable_string(zt, str(spec["prefix"]))
        row = bytearray(tpl_10 if int(spec["dye_slots"]) == 10 else tpl_4)
        struct.pack_into("<I", row, 0, fid)
        struct.pack_into("<I", row, 4, 701)
        struct.pack_into("<I", row, 12, int(spec["sort_id"]))
        struct.pack_into("<I", row, 16, str_off)
        struct.pack_into("<I", row, 20, 0)
        struct.pack_into("<I", row, 24, 0)
        if is_sorted:
            pos = bisect.bisect_left(zt["keys"], fid)
            zt["keys"].insert(pos, fid)
            zt["rows"].insert(pos, row)
        else:
            zt["keys"].append(fid)
            zt["rows"].append(row)
    out = _serialize_ztable(zt)
    assert len(_parse_ztable(out)["keys"]) == len(zt["keys"])
    (patch_dir / "2871405756.bytes").write_bytes(out)
    return {"total_rows": len(zt["keys"]), "added": len(outfits)}


def _patch_item_table(patch_dir: Path, outfits: list[dict[str, Any]]) -> dict[str, Any]:
    bk = _ensure_patch_backup(patch_dir, "3425461443.bytes")
    zt = _parse_ztable(bk.read_bytes())
    keys = zt["keys"]
    is_sorted = keys == sorted(keys)
    for spec in outfits:
        fid = int(spec["fashion_id"])
        if fid in zt["keys"]:
            continue
        icon_tpl_id = ICON_ITEM_IDS.get(str(spec["template_slot"]), 7015160)
        row = bytearray(zt["rows"][keys.index(icon_tpl_id)])
        struct.pack_into("<I", row, 0, fid)
        struct.pack_into("<I", row, 4, int(spec["text_id"]))
        slot_num = int(spec["slot_num"])
        icon_bh_256 = CUSTOM_BUNDLE_BASE + slot_num * 1000 + 40
        icon_addr = spec.get("icon_addr") or f"simplesuit_icon_f_sf{slot_num:02d}"
        if (patch_dir / f"{icon_bh_256}.bundle").exists():
            icon_off = _append_ztable_string(zt, icon_addr)
            struct.pack_into("<I", row, 8, icon_off)
        struct.pack_into("<I", row, 16, 701)
        struct.pack_into("<I", row, 28, fid)
        struct.pack_into("<I", row, 40, 2)
        struct.pack_into("<I", row, 60, fid)
        if is_sorted:
            pos = bisect.bisect_left(zt["keys"], fid)
            zt["keys"].insert(pos, fid)
            zt["rows"].insert(pos, row)
        else:
            zt["keys"].append(fid)
            zt["rows"].append(row)
    out = _serialize_ztable(zt)
    assert len(_parse_ztable(out)["keys"]) == len(zt["keys"])
    (patch_dir / "3425461443.bytes").write_bytes(out)
    return {"total_rows": len(zt["keys"]), "added": len(outfits)}


def _parse_model_string_pool(payload: bytes):
    out = []
    j = 0
    for extra in (5, 1):
        start = j
        count = struct.unpack_from("<I", payload, j)[0]
        j += 4
        indexes: dict[int, tuple[int, int]] = {}
        for _ in range(count):
            key, off = struct.unpack_from("<II", payload, j)
            indexes[key] = (off, j)
            j += 8
        words = struct.unpack_from("<I", payload, j)[0]
        j += 4
        records = {}
        end = 0
        for key, (off, _) in sorted(indexes.items(), key=lambda it: it[1][0]):
            rec_cnt = struct.unpack_from("<I", payload, j + off * 4)[0]
            n = 2 * rec_cnt + extra
            assert end == off
            records[key] = struct.unpack_from(f"<{n}I", payload, j + off * 4)
            end += n
        assert end == words
        out.append((start, indexes, j, words, records))
        j += words * 4
    assert j + 4 == len(payload) and struct.unpack_from("<I", payload, j)[0] == 0
    return out


def _patch_model_config_bundles(patch_dir: Path, outfits: list[dict[str, Any]]) -> dict[str, Any]:
    UnityPy = _require_unitypy()
    for legacy_bh in (MODEL_LOD_CONFIG_BH, TEX_NAME_PC_CONFIG_BH, EQUIP_COLOR_CONFIG_BH):
        _restore_patch_file_safe(patch_dir, f"{legacy_bh}.bundle")

    # 1. bin/model/modelstringpool (1220401673.bundle)
    bk_pool = _ensure_patch_backup(patch_dir, f"{MODEL_STRING_POOL_BH}.bundle")
    env_pool = UnityPy.load(bk_pool.read_bytes())
    ta_pool = next(o for o in env_pool.objects if o.type.name == "TextAsset")
    ta_name, orig_payload = _extract_textasset_payload(ta_pool.get_raw_data())
    parsed = _parse_model_string_pool(orig_payload)

    new_chunks: list[bytes] = []
    added_models = 0
    for group_idx, (start, indexes, data_pos, words, _) in enumerate(parsed):
        new_pairs = bytearray()
        new_data = bytearray()
        existing_keys = set(indexes.keys())
        group_added = 0
        for spec in outfits:
            pref = str(spec["prefix"])
            k_hash = djb2(pref)
            if k_hash in existing_keys:
                continue
            existing_keys.add(k_hash)
            group_added += 1
            is_10 = int(spec.get("dye_slots", 10)) == 10
            if group_idx == 0:
                row = [5]
                for lod in (0, 1, 2, 3, 3):
                    row.append(djb2(f"{pref}_lod{lod}"))
                    row.append(djb2(f"{pref}_lod{lod}_bones"))
                row.extend([djb2(f"{pref}_mat"), djb2(f"{pref}_a"), djb2(f"{pref}_b"), djb2(f"{pref}_c")])
            else:
                row = [
                    4,
                    djb2(f"{pref}_pc1024_d"),
                    djb2(f"{pref}_pc2048_di"),
                    djb2(f"{pref}_pc1024_id"),
                    djb2(f"{pref}_pc1024_exid") if is_10 else 0,
                    djb2(f"{pref}_pc2048_d"),
                    djb2(f"{pref}_pc4096_di"),
                    djb2(f"{pref}_pc2048_id"),
                    djb2(f"{pref}_pc2048_exid") if is_10 else 0,
                ]
            new_pairs += struct.pack("<II", k_hash, words + len(new_data) // 4)
            new_data += struct.pack(f"<{len(row)}I", *row)
        if group_idx == 0:
            added_models = group_added
        new_chunks.extend([
            struct.pack("<I", len(indexes) + group_added),
            orig_payload[start + 4 : data_pos - 4],
            bytes(new_pairs),
            struct.pack("<I", words + len(new_data) // 4),
            orig_payload[data_pos : data_pos + words * 4],
            bytes(new_data),
        ])

    new_payload = b"".join(new_chunks) + orig_payload[-4:]
    _parse_model_string_pool(new_payload)
    ta_pool.set_raw_data(_build_raw_textasset(ta_name, new_payload))
    pool_bundle = _repack_stock_patch_bundle(env_pool)
    (patch_dir / f"{MODEL_STRING_POOL_BH}.bundle").write_bytes(pool_bundle)

    # 2. bin/model/modelequipcolorconfig (1987847729.bundle)
    bk_col = _ensure_patch_backup(patch_dir, f"{MODEL_EQUIP_COLOR_RT_BH}.bundle")
    env_col = UnityPy.load(bk_col.read_bytes())
    ta_col = next(o for o in env_col.objects if o.type.name == "TextAsset")
    col_name, col_payload = _extract_textasset_payload(ta_col.get_raw_data())
    entry_count = struct.unpack_from("<I", col_payload, 0)[0]
    p = 4
    col_map: dict[str, tuple[int, int, int, int]] = {}
    for _ in range(entry_count):
        nl = col_payload[p]
        p += 1
        nm = col_payload[p : p + nl].decode("utf-8", errors="replace")
        p += nl
        idxs = struct.unpack_from("<4i", col_payload, p)
        p += 16
        col_map[nm] = idxs
    vec_count = struct.unpack_from("<I", col_payload, p)[0]
    vec_tail = col_payload[p:]
    assert 4 + vec_count * 16 == len(vec_tail), f"modelequipcolorconfig vector tail mismatch: {vec_count} vs {len(vec_tail)}"

    def _extract_mat_colors(spec: dict[str, Any]) -> tuple[list[tuple[float, float, float, float]] | None, list[tuple[float, float, float, float]] | None]:
        dm = spec.get("default_mat") or spec.get("defaultMat")
        if isinstance(dm, dict) and isinstance(dm.get("base_0"), list) and len(dm["base_0"]) == 5:
            b0 = [tuple(float(v) for v in (list(c) + [1.0, 1.0, 1.0, 1.0])[:4]) for c in dm["base_0"]]
            ex_raw = dm.get("ex_02")
            ex = [tuple(float(v) for v in (list(c) + [1.0, 1.0, 1.0, 1.0])[:4]) for c in ex_raw] if (isinstance(ex_raw, list) and len(ex_raw) == 4) else None
            return b0, ex
        # Fallback: parse custom _mat bundle on disk (e.g. 9900XX030.bundle) for 4-slot or legacy outfits
        fid = int(spec.get("fashion_id") or 0)
        slot_num = int(spec.get("slot_num") or (fid - 7099000 if fid > 7099000 else 0))
        mat_bh = 990000000 + slot_num * 1000 + 30
        mp_b = patch_dir / f"{mat_bh}.bundle"
        if slot_num > 0 and mp_b.exists():
            try:
                env_m = UnityPy.load(str(mp_b))
                mb = next((o for o in env_m.objects if o.type.name == "MonoBehaviour"), None)
                if mb is not None:
                    raw_m = mb.get_raw_data()
                    nlen = struct.unpack_from("<I", raw_m, 28)[0]
                    off = 32 + ((nlen + 3) & ~3)
                    c0 = struct.unpack_from("<I", raw_m, off)[0]
                    off += 4
                    if c0 == 5:
                        b0 = [struct.unpack_from("<4f", raw_m, off + i * 16) for i in range(5)]
                        off += 80
                        ex = None
                        if off + 4 <= len(raw_m):
                            c1 = struct.unpack_from("<I", raw_m, off)[0]
                            off += 4
                            if c1 == 4 and off + 64 <= len(raw_m):
                                ex = [struct.unpack_from("<4f", raw_m, off + i * 16) for i in range(4)]
                        return b0, ex
            except Exception:
                pass
        return None, None

    added_colors = 0
    extra_col = bytearray()
    extra_vecs = bytearray()
    cur_vec_count = vec_count
    for spec in outfits:
        pref = str(spec["prefix"])
        if pref in col_map:
            continue
        tpl_slot = spec.get("template_slot") or ("magic01up02" if int(spec.get("dye_slots", 10)) == 10 else "band01")
        fallback_idxs = col_map.get(f"ch_f_simplesuit_{tpl_slot}", col_map.get("ch_f_simplesuit_magic01up02", (0, 5, 6, 5)))
        b0, ex = _extract_mat_colors(spec)
        if b0 is not None:
            idx_b0 = cur_vec_count
            for rgba in b0:
                extra_vecs += struct.pack("<4f", *rgba)
            cur_vec_count += 5
            if ex is not None and int(spec.get("dye_slots", 10)) >= 8:
                idx_ex = cur_vec_count
                for rgba in ex:
                    extra_vecs += struct.pack("<4f", *rgba)
                cur_vec_count += 4
            else:
                idx_ex = 6  # stock 5x[0,0,0,0] empty Ex_02 slice for 4-slot outfits
            idxs = (idx_b0, 5, idx_ex, 5)
        else:
            idxs = fallback_idxs
        nb = pref.encode("utf-8")
        extra_col += bytes([len(nb)]) + nb + struct.pack("<4i", *idxs)
        col_map[pref] = idxs
        added_colors += 1

    if extra_vecs:
        extra_vecs += struct.pack("<4f", 0.0, 0.0, 0.0, 0.0)
        cur_vec_count += 1
    new_vec_tail = struct.pack("<I", cur_vec_count) + vec_tail[4:] + bytes(extra_vecs)
    new_col_payload = struct.pack("<I", entry_count + added_colors) + col_payload[4:p] + bytes(extra_col) + new_vec_tail
    ta_col.set_raw_data(_build_raw_textasset(col_name, new_col_payload))
    (patch_dir / f"{MODEL_EQUIP_COLOR_RT_BH}.bundle").write_bytes(_repack_stock_patch_bundle(env_col))
    return {"added_models": added_models, "added_colors": added_colors, "vector_count": cur_vec_count}


def _patch_action_table(patch_dir: Path, emotes: list[dict[str, Any]]) -> dict[str, int]:
    bk = _ensure_patch_backup(patch_dir, "3413812338.bytes")
    zt = _parse_ztable(bk.read_bytes())
    keys = zt["keys"]
    is_sorted = keys == sorted(keys)
    tpl_row = bytes(zt["rows"][keys.index(9020)])
    for spec in emotes:
        aid = int(spec["action_id"])
        if aid in zt["keys"]:
            continue
        anim_off = _append_ztable_string(zt, str(spec["anim_name"]))
        row = bytearray(tpl_row)
        struct.pack_into("<i", row, 0, aid)
        struct.pack_into("<I", row, 4, anim_off)
        struct.pack_into("<f", row, 14, float(spec.get("fade_in", 0.30)))
        struct.pack_into("<i", row, 18, 0)
        struct.pack_into("<H", row, 26, 1 if spec.get("is_loop", True) else 0)
        struct.pack_into("<I", row, 28, 6)
        if is_sorted:
            pos = bisect.bisect_left(zt["keys"], aid)
            zt["keys"].insert(pos, aid)
            zt["rows"].insert(pos, row)
        else:
            zt["keys"].append(aid)
            zt["rows"].append(row)
    (patch_dir / "3413812338.bytes").write_bytes(_serialize_ztable(zt))
    return {"added": len(emotes)}


def _patch_emote_table(patch_dir: Path, emotes: list[dict[str, Any]]) -> dict[str, int]:
    bk = _ensure_patch_backup(patch_dir, "1218259662.bytes")
    zt = _parse_ztable(bk.read_bytes())
    keys = zt["keys"]
    is_sorted = keys == sorted(keys)
    tpl_row = bytes(zt["rows"][keys.index(9020)])
    for idx, spec in enumerate(emotes, start=1):
        aid = int(spec["action_id"])
        if aid in zt["keys"]:
            continue
        icon_path = EMOTE_ICONS.get(str(spec.get("icon", "dance")), EMOTE_ICONS["dance"])
        icon_off = _append_ztable_string(zt, icon_path)
        anim_str_off = _append_ztable_string(zt, str(spec["anim_name"]))
        anim_arr_off = _append_ztable_pool1_u32_list(zt, [anim_str_off])
        row = bytearray(tpl_row)
        struct.pack_into("<i", row, 0, aid)
        struct.pack_into("<i", row, 8, int(spec["text_id"]))
        struct.pack_into("<i", row, 12, 2)
        struct.pack_into("<I", row, 37, icon_off)
        struct.pack_into("<i", row, 55, int(spec.get("sort_id", 900 + idx)))
        struct.pack_into("<I", row, 59, anim_arr_off)
        if is_sorted:
            pos = bisect.bisect_left(zt["keys"], aid)
            zt["keys"].insert(pos, aid)
            zt["rows"].insert(pos, row)
        else:
            zt["keys"].append(aid)
            zt["rows"].append(row)
    (patch_dir / "1218259662.bytes").write_bytes(_serialize_ztable(zt))
    return {"added": len(emotes)}


def _patch_animinfo_bundle(game_root: Path, emotes: list[dict[str, Any]]) -> dict[str, int]:
    UnityPy = _require_unitypy()
    patch_dir = core.container_dir(game_root) / "Patch"
    orig_backup = _ensure_patch_backup(patch_dir, f"{core.ANIMINFO_BUNDLE_HASH}.bundle")
    env = UnityPy.load(orig_backup.read_bytes())
    ta_obj = next((o for o in env.objects if o.type.name == "TextAsset"), None)
    if ta_obj is None:
        raise RuntimeError("bin/animinfo TextAsset not found")
    raw_obj = ta_obj.get_raw_data()
    ta_name, orig_bytes = _extract_textasset_payload(raw_obj)
    payload = bytearray(orig_bytes)
    orig_count = struct.unpack_from("<I", payload, 0)[0]
    existing_hashes = {bytes(payload[4 + i * 21 : 4 + i * 21 + 16]) for i in range(orig_count)}
    added = 0
    for spec in emotes:
        dur = float(spec.get("duration") if spec.get("duration") is not None else spec.get("duration_sec", 4.0))
        is_loop = 1 if spec.get("is_loop", True) else 0
        anim_name = str(spec.get("anim_name") or "").strip()
        cand_hashes: list[bytes] = []
        if anim_name:
            cand_hashes.append(_xxh3_128(f"as_f_base_{anim_name}"))
            cand_hashes.append(_xxh3_128(f"as_m_base_{anim_name}"))
        elif spec.get("clip_hash_hex"):
            try:
                cand_hashes.append(bytes.fromhex(str(spec["clip_hash_hex"])))
            except ValueError:
                pass
        for hbytes in cand_hashes:
            if len(hbytes) != 16 or hbytes in existing_hashes:
                continue
            payload += hbytes + struct.pack("<Bf", is_loop, dur)
            existing_hashes.add(hbytes)
            added += 1
    struct.pack_into("<I", payload, 0, orig_count + added)
    ta_obj.set_raw_data(_replace_textasset_raw(raw_obj, ta_name, bytes(payload)))
    out_path = core.container_dir(game_root) / "Patch" / f"{core.ANIMINFO_BUNDLE_HASH}.bundle"
    out_path.write_bytes(_repack_stock_patch_bundle(env))
    return {"added": added}


def _pack_unity_str_array(items: list[str]) -> bytes:
    buf = bytearray(struct.pack("<I", len(items)))
    for s in items:
        sb = s.encode("utf-8")
        pad = (4 - (len(sb) & 3)) & 3
        buf += struct.pack("<I", len(sb)) + sb + (b"\x00" * pad)
    return bytes(buf)


def _patch_shortname_animtpl_bundles(patch_dir: Path, emotes: list[dict[str, Any]]) -> dict[str, Any]:
    """Append `emo_sf_* -> as_f_base_emo_sf_*` mappings to stock `shortname/animtpl/ch_*_skeleton*` bundles."""
    UnityPy = _require_unitypy()
    patched = 0
    added_total = 0
    for bh in SHORTNAME_ANIMTPL_BHS:
        fn = f"{bh}.bundle"
        if not (patch_dir / fn).exists():
            continue
        bk = _ensure_patch_backup(patch_dir, fn)
        env = UnityPy.load(bk.read_bytes())
        mb = next((o for o in env.objects if o.type.name == "MonoBehaviour"), None)
        if mb is None:
            continue
        raw = mb.get_raw_data()
        nlen = struct.unpack_from("<I", raw, 28)[0]
        off = 32 + ((nlen + 3) & ~3)
        c1 = struct.unpack_from("<I", raw, off)[0]
        p = off + 4
        arr1: list[str] = []
        for _ in range(c1):
            sl = struct.unpack_from("<I", raw, p)[0]
            arr1.append(raw[p + 4 : p + 4 + sl].decode("utf-8", errors="replace"))
            p += 4 + ((sl + 3) & ~3)
        c2 = struct.unpack_from("<I", raw, p)[0]
        p2 = p + 4
        arr2: list[str] = []
        for _ in range(c2):
            sl = struct.unpack_from("<I", raw, p2)[0]
            arr2.append(raw[p2 + 4 : p2 + 4 + sl].decode("utf-8", errors="replace"))
            p2 += 4 + ((sl + 3) & ~3)
        assert c1 == c2 and p2 == len(raw), f"Unexpected shortname/animtpl layout in {fn}: c1={c1} c2={c2} rem={len(raw)-p2}"

        existing = set(arr1)
        added = 0
        for spec in emotes:
            anim = str(spec.get("anim_name") or "").strip()
            if not anim or anim in existing:
                continue
            arr1.append(anim)
            arr2.append(f"as_f_base_{anim}")
            existing.add(anim)
            added += 1

        new_raw = raw[:off] + _pack_unity_str_array(arr1) + _pack_unity_str_array(arr2)
        mb.set_raw_data(new_raw)
        (patch_dir / fn).write_bytes(_repack_stock_patch_bundle(env))
        patched += 1
        added_total += added
    return {"bundles_patched": patched, "entries_added": added_total}


def _pack_custom_bundles_into_pkg(game_root: Path, bundle_hashes: list[int]) -> dict[str, Any]:
    cont_dir = core.container_dir(game_root)
    patch_dir = cont_dir / "Patch"
    bk = _ensure_meta_pkg_backup(game_root)
    orig = bk.read_bytes()

    header_24 = orig[:24]
    ver0, ver1, build_num = struct.unpack_from("<III", orig, 0)
    magic = struct.unpack_from("<I", orig, 20)[0]
    assert magic == 0xE24C39D5, f"Unexpected meta.pkg magic: 0x{magic:08x}"

    orig_n_pkgs = struct.unpack_from("<H", orig, 24)[0]
    md5_end = 26 + orig_n_pkgs * 16
    orig_md5s = orig[26:md5_end]
    orig_t0_count = struct.unpack_from("<I", orig, md5_end)[0]
    t0_start = md5_end + 4
    t0_end = t0_start + orig_t0_count * 15
    tables_1_to_5 = orig[t0_end:]

    for f in sorted(cont_dir.glob("m*.pkg")):
        stem = f.stem
        if stem.startswith("m") and stem[1:].isdigit() and int(stem[1:]) >= orig_n_pkgs:
            f.unlink()

    unique_bhs = sorted({int(bh) for bh in bundle_hashes if (patch_dir / f"{int(bh)}.bundle").exists()})
    if not unique_bhs:
        shutil.copy2(bk, cont_dir / "meta.pkg")
        return {"custom_pkgs": [], "packed_bundles": 0}

    orig_t0_entries = [struct.unpack_from("<IBHii", orig, t0_start + i * 15) for i in range(orig_t0_count)]
    stock_bhs = {e[0] for e in orig_t0_entries}
    for bh in unique_bhs:
        assert bh not in stock_bhs, f"Custom bundle hash {bh} collides with stock meta.pkg"

    shards: list[list[tuple[int, bytes]]] = []
    cur_shard: list[tuple[int, bytes]] = []
    cur_size = 32
    for bh in unique_bhs:
        raw = (patch_dir / f"{bh}.bundle").read_bytes()
        assert raw.startswith(b"UnityFS\x00"), f"Custom bundle {bh} is not a valid UnityFS archive"
        if cur_shard and cur_size + len(raw) > PKG_SHARD_MAX_BYTES:
            shards.append(cur_shard)
            cur_shard = []
            cur_size = 32
        cur_shard.append((bh, raw))
        cur_size += len(raw)
    if cur_shard:
        shards.append(cur_shard)

    new_md5s = bytearray()
    new_t0_entries: list[tuple[int, int, int, int, int]] = []
    shard_names: list[str] = []
    for s_idx, shard in enumerate(shards):
        pkg_idx = orig_n_pkgs + s_idx
        buf = bytearray()
        buf += struct.pack("<IHHIIII", 0xE24C39D5, pkg_idx, 0x0200, ver0, ver1, build_num, len(shard))
        for bh, raw in shard:
            off = len(buf)
            buf += raw
            new_t0_entries.append((bh, 0, pkg_idx, off, len(raw)))
        total_size = len(buf) + 8
        buf += struct.pack("<Q", total_size)
        pkg_bytes = bytes(buf)
        pkg_path = cont_dir / f"m{pkg_idx}.pkg"
        pkg_path.write_bytes(pkg_bytes)
        new_md5s += hashlib.md5(pkg_bytes).digest()
        shard_names.append(pkg_path.name)

    merged_t0 = sorted(orig_t0_entries + new_t0_entries, key=lambda e: e[0])
    out = bytearray()
    out += header_24
    out += struct.pack("<H", orig_n_pkgs + len(shards))
    out += orig_md5s
    out += new_md5s
    out += struct.pack("<I", len(merged_t0))
    for e in merged_t0:
        out += struct.pack("<IBHii", *e)
    out += tables_1_to_5
    (cont_dir / "meta.pkg").write_bytes(bytes(out))
    return {"custom_pkgs": shard_names, "packed_bundles": len(new_t0_entries)}


def _write_lua_outfits_manifest(game_root: Path, outfits: list[dict[str, Any]]) -> None:
    """Write installed custom outfit metadata into `<game_root>/Lua/features/global/qol/data/custom_outfits.json`."""
    lua_dir = game_root / "Lua"
    if not lua_dir.exists():
        return
    dst = lua_dir / "features" / "global" / "qol" / "data" / "custom_outfits.json"
    dst.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "schema_version": 1,
        "outfits": [
            {
                "fashionId": int(o["fashion_id"]),
                "prefix": str(o["prefix"]),
                "name": str(o["name"]),
                "dyeSlots": int(o.get("dye_slots", 10)),
                "sortId": int(o.get("sort_id", 100)),
                "defaultMat": o.get("default_mat") or None,
            }
            for o in outfits
        ],
    }
    dst.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


# ---------------------------------------------------------------------------
# High-Level Public API (Sync / Restore)
# ---------------------------------------------------------------------------

def sync_cloud_pack(
    game_root: Path,
    include_outfits: bool = True,
    include_emotes: bool = False,
    supabase_url: str | None = None,
    anon_key: str | None = None,
    pack_id: str | None = None,
    progress_cb: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    """Download verified additive outfits (and optional emotes) from Supabase and register them."""
    def emit(msg: str) -> None:
        if progress_cb:
            progress_cb(msg)

    if is_bpsr_running():
        raise RuntimeError("Close BPSR.exe before installing or updating the Supabase Custom Outfits pack.")

    patch_dir = core.container_dir(game_root) / "Patch"
    if not patch_dir.exists():
        raise FileNotFoundError(f"Game Patch directory not found: {patch_dir}")

    url, key, pid = resolve_supabase_config(supabase_url, anon_key, pack_id)
    emit("Fetching published catalog manifest from Supabase…")
    manifest = fetch_catalog_manifest(url, key, since_version=0, pack_id=pid)

    remote_ver = int(manifest.get("catalog_version") or 0)
    storage_base = str(manifest.get("storage_base_url") or f"{url}/storage/v1/object/public").rstrip("/")
    cloud_outfits = list(manifest.get("outfits") or []) if include_outfits else []
    cloud_emotes = list(manifest.get("emotes") or []) if include_emotes else []

    if not cloud_outfits and not cloud_emotes:
        return restore_stock_pack(game_root, progress_cb=progress_cb)

    local_custom_emotes = _load_local_custom_emotes()
    need_emotes = bool(cloud_emotes) or any(
        (patch_dir / f"{int(le['bundle_hash'])}.bundle").exists() for le in local_custom_emotes
    )
    emit("Verifying stock Patch backups against current BPSR version (md5list.txt)…")
    _preflight_stock_backups(game_root, need_outfits=bool(cloud_outfits), need_emotes=need_emotes)

    # Count total bundles for progress reporting
    total_bundles = sum(len(o.get("bundle_manifest") or []) for o in cloud_outfits) + len(cloud_emotes)
    done_bundles = 0
    downloaded_bundles = 0
    downloaded_bytes = 0
    active_bundles: dict[str, str] = {}

    all_addrs: list[tuple[int, int]] = []
    all_bhs: list[int] = []
    all_texts: list[tuple[int, str]] = []

    # 1. Download verified outfit bundles
    for outfit in cloud_outfits:
        oname = str(outfit.get("name") or outfit.get("prefix"))
        for b in outfit.get("bundle_manifest") or []:
            bh = int(b["bundle_hash"])
            sha = str(b.get("sha256") or "")
            spath = str(b["storage_path"]).lstrip("/")
            dl_url = f"{storage_base}/outfit-bundles/{spath}"
            dest = patch_dir / f"{bh}.bundle"
            nbytes = _download_verified(dl_url, dest, sha)
            done_bundles += 1
            if nbytes > 0:
                downloaded_bundles += 1
                downloaded_bytes += nbytes
            if done_bundles == 1 or done_bundles == total_bundles or done_bundles % 5 == 0:
                emit(f"Syncing bundles ({done_bundles}/{total_bundles}) · {oname}")
            active_bundles[str(bh)] = sha
            all_bhs.append(bh)
            if b.get("addr_entries"):
                for pair in b["addr_entries"]:
                    all_addrs.append((int(pair[0]), int(pair[1])))
            else:
                all_addrs.extend(_extract_bundle_container_addrs(dest, bh))
        all_texts.append((int(outfit["text_id"]), oname))

    # 2. Optionally download verified standalone emote bundles (opt-in only!)
    for emote in cloud_emotes:
        ename = str(emote.get("name") or emote.get("anim_name"))
        bh = int(emote["bundle_hash"])
        sha = str(emote.get("sha256") or "")
        spath = str(emote["storage_path"]).lstrip("/")
        dl_url = f"{storage_base}/emote-bundles/{spath}"
        dest = patch_dir / f"{bh}.bundle"
        nbytes = _download_verified(dl_url, dest, sha)
        done_bundles += 1
        if nbytes > 0:
            downloaded_bundles += 1
            downloaded_bytes += nbytes
        if done_bundles == total_bundles or done_bundles % 5 == 0:
            emit(f"Syncing emote bundles ({done_bundles}/{total_bundles}) · {ename}")
        active_bundles[str(bh)] = sha
        all_bhs.append(bh)
        if emote.get("addr_entries"):
            for pair in emote["addr_entries"]:
                all_addrs.append((int(pair[0]), int(pair[1])))
        else:
            anim = str(emote["anim_name"])
            all_addrs.append((djb2(f"bin/ecs/anim/as_f_base_{anim}"), bh))
            all_addrs.append((djb2(f"bin/ecs/anim/as_m_base_{anim}"), bh))
        all_texts.append((int(emote["text_id"]), ename))

    # 2B. Preserve locally added standalone custom emotes (ActionID 99501..99899)
    all_emotes_for_tables: list[dict[str, Any]] = list(cloud_emotes)
    cloud_aids = {int(e["action_id"]) for e in cloud_emotes}
    for le in local_custom_emotes:
        laid = int(le["action_id"])
        lbh = int(le["bundle_hash"])
        if laid in cloud_aids or not (patch_dir / f"{lbh}.bundle").exists():
            continue
        active_bundles[str(lbh)] = str(le.get("sha256") or "")
        all_bhs.append(lbh)
        for pair in le.get("addr_entries") or []:
            all_addrs.append((int(pair[0]), int(pair[1])))
        all_texts.append((int(le["text_id"]), str(le["name"])))
        all_emotes_for_tables.append(le)

    # 3. Prune obsolete cloud bundles no longer in the active selection
    prev = load_local_state()
    for old_bh in set((prev.get("bundles") or {}).keys()) - set(active_bundles.keys()):
        old_p = patch_dir / f"{old_bh}.bundle"
        if old_p.exists():
            old_p.unlink()

    all_bhs_sorted = sorted(set(all_bhs))

    # 4. Rebuild additive Patch tables atomically from immutable .orig backups
    emit("Rebuilding additive Patch catalog & Wardrobe tables from stock backups…")
    _patch_resource_catalog(patch_dir, all_addrs, all_bhs_sorted)
    _patch_english_text_table(patch_dir, all_texts)

    if cloud_outfits:
        _patch_fashion_table(patch_dir, cloud_outfits)
        _patch_item_table(patch_dir, cloud_outfits)
        _patch_model_config_bundles(patch_dir, cloud_outfits)

    if all_emotes_for_tables:
        _patch_action_table(patch_dir, all_emotes_for_tables)
        _patch_emote_table(patch_dir, all_emotes_for_tables)
        _patch_animinfo_bundle(game_root, all_emotes_for_tables)
        _patch_shortname_animtpl_bundles(patch_dir, all_emotes_for_tables)
    else:
        for fn in ("3413812338.bytes", "1218259662.bytes"):
            _restore_patch_file_safe(patch_dir, fn)
        for st_bh in SHORTNAME_ANIMTPL_BHS:
            _restore_patch_file_safe(patch_dir, f"{st_bh}.bundle")
        _restore_patch_file_safe(
            patch_dir,
            f"{core.ANIMINFO_BUNDLE_HASH}.bundle",
            legacy_bk=core.get_backup_path(core.ANIMINFO_BUNDLE_HASH),
        )

    # 5. Pack custom bundles into additive m356+.pkg shards + meta.pkg
    emit("Packing additive outfit shards into meta.pkg (stock m0..m355.pkg untouched)…")
    pkg_res = _pack_custom_bundles_into_pkg(game_root, all_bhs_sorted)

    # 6. Sync Lua Wardrobe manifest so F1 -> Wardrobe & Dyes lists them immediately
    _write_lua_outfits_manifest(game_root, cloud_outfits)

    new_state = {
        "installed": True,
        "catalog_version": remote_ver,
        "pack_id": pid,
        "include_outfits": bool(include_outfits),
        "include_emotes": bool(include_emotes),
        "bundles": active_bundles,
        "outfits": [
            {
                "fashion_id": int(o["fashion_id"]),
                "prefix": str(o["prefix"]),
                "name": str(o["name"]),
                "dye_slots": int(o.get("dye_slots", 10)),
            }
            for o in cloud_outfits
        ],
        "emotes": [
            {"action_id": int(e["action_id"]), "name": str(e["name"])}
            for e in cloud_emotes
        ],
    }
    save_local_state(new_state)
    emit(f"Synced {len(cloud_outfits)} custom outfits" + (f" + {len(cloud_emotes)} emotes" if cloud_emotes else "") + f" (catalog v{remote_ver}).")
    return {
        "ok": True,
        "catalog_version": remote_ver,
        "outfits_count": len(cloud_outfits),
        "emotes_count": len(cloud_emotes),
        "downloaded_bundles": downloaded_bundles,
        "downloaded_mb": round(downloaded_bytes / (1024 * 1024), 2),
        "custom_pkgs": pkg_res.get("custom_pkgs", []),
    }


def restore_stock_pack(
    game_root: Path,
    progress_cb: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    """Remove all Supabase custom outfit/emote bundles & restore stock Patch tables + meta.pkg."""
    def emit(msg: str) -> None:
        if progress_cb:
            progress_cb(msg)

    if is_bpsr_running():
        raise RuntimeError("Close BPSR.exe before uninstalling the Supabase Custom Outfits pack.")

    cont_dir = core.container_dir(game_root)
    patch_dir = cont_dir / "Patch"
    emit("Removing custom outfit & emote bundles…")

    removed_bundles = 0
    if patch_dir.exists():
        for pat in ("9900*.bundle", "9910*.bundle"):
            for f in patch_dir.glob(pat):
                f.unlink()
                removed_bundles += 1

    emit("Restoring stock Patch tables & meta.pkg from version-checked .orig backups…")
    restored_tables: list[str] = []
    for fn in (
        "630152020.bytes",
        ENGLISH_TEXT_TABLE_V2,
        ENGLISH_TEXT_TABLE_V1,
        "2871405756.bytes",
        "3425461443.bytes",
        "3413812338.bytes",
        "1218259662.bytes",
        f"{MODEL_STRING_POOL_BH}.bundle",
        f"{MODEL_EQUIP_COLOR_RT_BH}.bundle",
        f"{MODEL_LOD_CONFIG_BH}.bundle",
        f"{TEX_NAME_PC_CONFIG_BH}.bundle",
        f"{EQUIP_COLOR_CONFIG_BH}.bundle",
        *(f"{st_bh}.bundle" for st_bh in SHORTNAME_ANIMTPL_BHS),
    ):
        if _restore_patch_file_safe(patch_dir, fn):
            restored_tables.append(fn)

    if _restore_patch_file_safe(
        patch_dir,
        f"{core.ANIMINFO_BUNDLE_HASH}.bundle",
        legacy_bk=core.get_backup_path(core.ANIMINFO_BUNDLE_HASH),
    ):
        restored_tables.append(f"{core.ANIMINFO_BUNDLE_HASH}.bundle")

    removed_pkgs: list[str] = []
    meta_bk = PATCH_BACKUP_DIR / "meta.pkg.orig"
    meta_live = cont_dir / "meta.pkg"
    meta_expected = _load_md5list(game_root).get("BPSR_Data/StreamingAssets/container/meta.pkg")
    if meta_expected is not None and meta_live.exists() and meta_live.stat().st_size == meta_expected[1] and _md5_file(meta_live) == meta_expected[0]:
        orig_n_pkgs = struct.unpack_from("<H", meta_live.read_bytes(), 24)[0]
        for f in sorted(cont_dir.glob("m*.pkg")):
            stem = f.stem
            if stem.startswith("m") and stem[1:].isdigit() and int(stem[1:]) >= orig_n_pkgs:
                f.unlink()
                removed_pkgs.append(f.name)
        PATCH_BACKUP_DIR.mkdir(parents=True, exist_ok=True)
        shutil.copy2(meta_live, meta_bk)
    elif meta_bk.exists() and (
        meta_expected is None or (meta_bk.stat().st_size == meta_expected[1] and _md5_file(meta_bk) == meta_expected[0])
    ):
        orig = meta_bk.read_bytes()
        orig_n_pkgs = struct.unpack_from("<H", orig, 24)[0]
        for f in sorted(cont_dir.glob("m*.pkg")):
            stem = f.stem
            if stem.startswith("m") and stem[1:].isdigit() and int(stem[1:]) >= orig_n_pkgs:
                f.unlink()
                removed_pkgs.append(f.name)
        shutil.copy2(meta_bk, meta_live)

    _write_lua_outfits_manifest(game_root, [])
    _save_local_custom_emotes([])
    save_local_state({
        "installed": False,
        "catalog_version": 0,
        "bundles": {},
        "outfits": [],
        "emotes": [],
    })
    emit("Restored 100% stock Wardrobe & Emotes.")
    return {
        "ok": True,
        "removed_bundles": removed_bundles,
        "removed_pkgs": removed_pkgs,
        "restored_tables": restored_tables,
    }


# ---------------------------------------------------------------------------
# Default Additive Standalone Custom Emote Slots (ActionID 99501..99899)
# Appears in Camera Mode -> Local Dance · Solo & Out-of-Camera Emote Unlocker
# without replacing ANY stock emote or modifying stock m0..m355.pkg files!
# ---------------------------------------------------------------------------

def _load_local_custom_emotes() -> list[dict[str, Any]]:
    if not LOCAL_EMOTES_PATH.exists():
        return []
    try:
        data = json.loads(LOCAL_EMOTES_PATH.read_text(encoding="utf-8"))
        if isinstance(data, dict) and isinstance(data.get("emotes"), list):
            return list(data["emotes"])
    except Exception:
        pass
    return []


def _save_local_custom_emotes(emotes: list[dict[str, Any]]) -> None:
    LOCAL_EMOTES_PATH.parent.mkdir(parents=True, exist_ok=True)
    tmp = LOCAL_EMOTES_PATH.with_suffix(".tmp")
    tmp.write_text(json.dumps({"schema_version": 1, "emotes": emotes}, indent=2), encoding="utf-8")
    tmp.replace(LOCAL_EMOTES_PATH)


def _build_standalone_emote_bundle(
    game_root: Path,
    ecsblob_bytes: bytes,
    action_id: int,
    anim_name: str,
    bundle_hash: int,
    out_bundle_path: Path,
    is_loop: bool = True,
) -> dict[str, Any]:
    UnityPy = _require_unitypy()
    hdr = core.parse_ecs_blob_header(ecsblob_bytes)
    if len(ecsblob_bytes) < 64 or float(hdr.get("duration") or 0) <= 0:
        raise ValueError(f"Invalid .ecsblob payload (len={len(ecsblob_bytes)}, hdr={hdr})")

    clip_f = f"as_f_base_{anim_name}"
    clip_m = f"as_m_base_{anim_name}"
    clip_hash = _xxh3_128(clip_f)
    stamped = bytearray(ecsblob_bytes)
    stamped[36:52] = clip_hash
    if len(stamped) >= 96:
        cur_flags = struct.unpack_from("<I", stamped, 92)[0]
        loop_bit = 0x02 if is_loop else 0x00
        if int(hdr.get("secondary_groups") or 0) == 0:
            # Generic bone-transform clip (no root-motion secondary curves): never set 0x08!
            new_flags = (cur_flags & ~0x0A) | loop_bit
        else:
            new_flags = (cur_flags & ~0x02) | loop_bit | 0x08
        struct.pack_into("<I", stamped, 92, new_flags)
    stamped_bytes = bytes(stamped)

    tpl_backup = _ensure_patch_backup(core.container_dir(game_root) / "Patch", f"{core.ANIMINFO_BUNDLE_HASH}.bundle")
    env = UnityPy.load(tpl_backup.read_bytes())

    djb_f = djb2(f"bin/ecs/anim/{clip_f}")
    djb_m = djb2(f"bin/ecs/anim/{clip_m}")

    ta_found = False
    for obj in env.objects:
        if obj.type.name == "TextAsset":
            obj.set_raw_data(_build_raw_textasset(clip_f, stamped_bytes))
            ta_found = True
            break
    if not ta_found:
        raise RuntimeError("Template bundle 2080600840 missing TextAsset")

    for obj in env.objects:
        if obj.type.name == "AssetBundle":
            tt = obj.read_typetree()
            bname = f"{bundle_hash}.bundle"
            tt["m_Name"] = bname
            tt["m_AssetBundleName"] = bname
            orig_cont = tt.get("m_Container", [])
            if not orig_cont:
                raise RuntimeError("Template bundle 2080600840 has empty m_Container")
            asset_info = orig_cont[0][1]
            tt["m_Container"] = sorted(
                [(str(djb_f), asset_info), (str(djb_m), asset_info)],
                key=lambda pair: pair[0],
            )
            obj.save_typetree(tt)
            break

    items = list(env.file.files.items())
    _, cab_file = items[0]
    cab_bytes = cab_file.save()
    unique_cab = _deterministic_emote_cab(bundle_hash)
    bundle_bytes, _, _ = core.pack_unityfs_exact(
        cab_name=unique_cab,
        cab_bytes=cab_bytes,
        target_size=None,
        engine_version="2022.3.59f1",
    )
    out_bundle_path.parent.mkdir(parents=True, exist_ok=True)
    out_bundle_path.write_bytes(bundle_bytes)
    return {
        "clip_hash_hex": clip_hash.hex(),
        "duration": float(hdr["duration"]),
        "size_bytes": len(bundle_bytes),
        "sha256": hashlib.sha256(bundle_bytes).hexdigest(),
        "addr_entries": [[djb_f, bundle_hash], [djb_m, bundle_hash]],
    }


def _collect_existing_installed_outfits(patch_dir: Path) -> list[dict[str, Any]]:
    st = load_local_state()
    outfits: list[dict[str, Any]] = []
    for o in st.get("outfits") or []:
        fid = int(o.get("fashion_id") or 0)
        if fid <= 7099000:
            continue
        slot_num = fid - 7099000
        base = CUSTOM_BUNDLE_BASE + slot_num * 1000
        if not (patch_dir / f"{base + 1}.bundle").exists():
            continue
        outfits.append({
            "fashion_id": fid,
            "slot_num": slot_num,
            "prefix": str(o.get("prefix") or f"ch_f_simplesuit_sf{slot_num:02d}"),
            "name": str(o.get("name") or f"Custom Outfit #{slot_num}"),
            "dye_slots": int(o.get("dye_slots", 10)),
            "sort_id": int(o.get("sort_id", slot_num)),
            "text_id": int(o.get("text_id", 2147000000 + slot_num)),
            "template_slot": str(o.get("template_slot") or ("magic01up02" if int(o.get("dye_slots", 10)) == 10 else "band01")),
        })
    return outfits


def _collect_existing_cloud_emotes(patch_dir: Path) -> list[dict[str, Any]]:
    # Read cloud emotes from local custom_emotes.json or state when present and on disk
    ce_path = core.APP_DATA_DIR / "custom_emotes.json"
    out: list[dict[str, Any]] = []
    seen: set[int] = set()
    if ce_path.exists():
        try:
            data = json.loads(ce_path.read_text(encoding="utf-8"))
            for e in data.get("emotes") or []:
                aid = int(e.get("action_id") or 0)
                bh = int(e.get("bundle_hash") or 0)
                if 99001 <= aid < LOCAL_EMOTE_ACTION_START and (patch_dir / f"{bh}.bundle").exists() and aid not in seen:
                    seen.add(aid)
                    out.append(e)
        except Exception:
            pass
    return out


def _rebuild_additive_tables_preserving_all(
    game_root: Path,
    local_emotes: list[dict[str, Any]],
    progress_cb: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    def emit(msg: str) -> None:
        if progress_cb:
            progress_cb(msg)

    patch_dir = core.container_dir(game_root) / "Patch"
    outfits = _collect_existing_installed_outfits(patch_dir)
    cloud_emotes = _collect_existing_cloud_emotes(patch_dir)
    valid_local = [e for e in local_emotes if (patch_dir / f"{int(e['bundle_hash'])}.bundle").exists()]
    all_emotes = cloud_emotes + valid_local

    all_addrs: list[tuple[int, int]] = []
    all_bhs: list[int] = []
    all_texts: list[tuple[int, str]] = []

    for o in outfits:
        base = CUSTOM_BUNDLE_BASE + int(o["slot_num"]) * 1000
        for off in (1, 2, 3, 4, 11, 12, 13, 14, 20, 30, 40, 41):
            bh = base + off
            bp = patch_dir / f"{bh}.bundle"
            if bp.exists():
                all_bhs.append(bh)
                all_addrs.extend(_extract_bundle_container_addrs(bp, bh))
        all_texts.append((int(o["text_id"]), str(o["name"])))

    for e in all_emotes:
        bh = int(e["bundle_hash"])
        all_bhs.append(bh)
        if e.get("addr_entries"):
            for pair in e["addr_entries"]:
                all_addrs.append((int(pair[0]), int(pair[1])))
        else:
            anim = str(e["anim_name"])
            all_addrs.append((djb2(f"bin/ecs/anim/as_f_base_{anim}"), bh))
            all_addrs.append((djb2(f"bin/ecs/anim/as_m_base_{anim}"), bh))
        all_texts.append((int(e["text_id"]), str(e["name"])))

    all_bhs_sorted = sorted(set(all_bhs))
    emit("Rebuilding additive Patch catalog & Emote tables (stock emotes untouched)…")
    if all_addrs or all_bhs_sorted:
        _patch_resource_catalog(patch_dir, all_addrs, all_bhs_sorted)
    else:
        _restore_patch_file_safe(patch_dir, "630152020.bytes")

    if all_texts:
        _patch_english_text_table(patch_dir, all_texts)
    else:
        _restore_patch_file_safe(patch_dir, _active_english_text_table(patch_dir))

    if outfits:
        _patch_fashion_table(patch_dir, outfits)
        _patch_item_table(patch_dir, outfits)
        _patch_model_config_bundles(patch_dir, outfits)

    if all_emotes:
        _patch_action_table(patch_dir, all_emotes)
        _patch_emote_table(patch_dir, all_emotes)
        _patch_animinfo_bundle(game_root, all_emotes)
        _patch_shortname_animtpl_bundles(patch_dir, all_emotes)
    else:
        for fn in ("3413812338.bytes", "1218259662.bytes"):
            _restore_patch_file_safe(patch_dir, fn)
        for st_bh in SHORTNAME_ANIMTPL_BHS:
            _restore_patch_file_safe(patch_dir, f"{st_bh}.bundle")
        _restore_patch_file_safe(
            patch_dir,
            f"{core.ANIMINFO_BUNDLE_HASH}.bundle",
            legacy_bk=core.get_backup_path(core.ANIMINFO_BUNDLE_HASH),
        )

    emit("Packing additive emote bundle shards into meta.pkg…")
    pkg_res = _pack_custom_bundles_into_pkg(game_root, all_bhs_sorted)
    return {
        "outfits_count": len(outfits),
        "cloud_emotes_count": len(cloud_emotes),
        "local_emotes_count": len(valid_local),
        "custom_pkgs": pkg_res.get("custom_pkgs", []),
    }


def list_custom_emote_slots(game_root: Path | None = None) -> list[dict[str, Any]]:
    patch_dir = (core.container_dir(game_root) / "Patch") if game_root else None
    rows: list[dict[str, Any]] = []
    for e in _load_local_custom_emotes():
        bh = int(e.get("bundle_hash") or 0)
        installed = True if patch_dir is None else (patch_dir / f"{bh}.bundle").exists()
        rows.append({
            "action_id": int(e["action_id"]),
            "name": str(e["name"]),
            "duration": float(e.get("duration") or 0),
            "is_loop": bool(e.get("is_loop", True)),
            "source": "local",
            "removable": True,
            "installed": installed,
        })
    if patch_dir is not None:
        for e in _collect_existing_cloud_emotes(patch_dir):
            rows.append({
                "action_id": int(e["action_id"]),
                "name": str(e["name"]),
                "duration": float(e.get("duration") or 0),
                "is_loop": bool(e.get("is_loop", True)),
                "source": "supabase",
                "removable": False,
                "installed": True,
            })
    rows.sort(key=lambda r: (0 if r["source"] == "local" else 1, r["name"].lower(), r["action_id"]))
    return rows


def add_local_emote_slot(
    game_root: Path,
    ecsblob_bytes: bytes,
    title: str,
    icon: str = "dance02",
    is_loop: bool = True,
    progress_cb: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    """Install a custom dance/emote into its own standalone slot (99501..99899) without replacing any vanilla emote."""
    def emit(msg: str) -> None:
        if progress_cb:
            progress_cb(msg)

    if is_bpsr_running():
        raise RuntimeError("Close BPSR.exe before adding a standalone custom emote slot.")

    patch_dir = core.container_dir(game_root) / "Patch"
    if not patch_dir.exists():
        raise FileNotFoundError(f"Game Patch directory not found: {patch_dir}")

    clean_title = str(title or "").strip()[:60] or "Custom Emote"
    local_emotes = _load_local_custom_emotes()
    used_aids = {int(e["action_id"]) for e in local_emotes}

    # Reuse existing slot if same title is re-installed, otherwise allocate next free 99501..99899 slot
    existing = next((e for e in local_emotes if str(e.get("name", "")).lower() == clean_title.lower()), None)
    if existing:
        aid = int(existing["action_id"])
        local_emotes = [e for e in local_emotes if int(e["action_id"]) != aid]
    else:
        aid = next((cand for cand in range(LOCAL_EMOTE_ACTION_START, LOCAL_EMOTE_ACTION_END + 1) if cand not in used_aids), None)
        if aid is None:
            raise RuntimeError("Maximum local custom emote slots (399) reached.")

    slot_num = aid - 99000
    bh = LOCAL_EMOTE_BUNDLE_BASE + slot_num
    tid = LOCAL_EMOTE_TEXT_BASE + slot_num
    anim_name = f"emo_sf_{slot_num:04d}"

    emit(f"Packaging '{clean_title}' into standalone slot #{aid} (zero vanilla replacements)…")
    built = _build_standalone_emote_bundle(
        game_root=game_root,
        ecsblob_bytes=ecsblob_bytes,
        action_id=aid,
        anim_name=anim_name,
        bundle_hash=bh,
        out_bundle_path=patch_dir / f"{bh}.bundle",
        is_loop=bool(is_loop),
    )
    entry = {
        "slot_num": slot_num,
        "action_id": aid,
        "text_id": tid,
        "bundle_hash": bh,
        "anim_name": anim_name,
        "name": clean_title,
        "icon": icon,
        "is_loop": bool(is_loop),
        "fade_in": 0.30,
        "sort_id": 1500 + slot_num,
        "clip_hash_hex": built["clip_hash_hex"],
        "duration": built["duration"],
        "size_bytes": built["size_bytes"],
        "sha256": built["sha256"],
        "addr_entries": built["addr_entries"],
    }
    local_emotes.append(entry)
    _save_local_custom_emotes(local_emotes)

    rebuild = _rebuild_additive_tables_preserving_all(game_root, local_emotes, progress_cb=emit)
    emit(f"Added '{clean_title}' as standalone slot #{aid}! Find it in Camera Mode -> Local Dance · Solo.")
    return {"ok": True, "emote": entry, "rebuild": rebuild}


def remove_local_emote_slot(
    game_root: Path,
    action_id: int,
    progress_cb: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    """Remove a locally installed standalone custom emote slot (99501..99899) cleanly."""
    if is_bpsr_running():
        raise RuntimeError("Close BPSR.exe before removing a standalone custom emote slot.")
    aid = int(action_id)
    local_emotes = _load_local_custom_emotes()
    target = next((e for e in local_emotes if int(e["action_id"]) == aid), None)
    if not target:
        raise FileNotFoundError(f"Local custom emote slot #{aid} not found.")

    patch_dir = core.container_dir(game_root) / "Patch"
    bp = patch_dir / f"{int(target['bundle_hash'])}.bundle"
    if bp.exists():
        bp.unlink()

    remaining = [e for e in local_emotes if int(e["action_id"]) != aid]
    _save_local_custom_emotes(remaining)
    rebuild = _rebuild_additive_tables_preserving_all(game_root, remaining, progress_cb=progress_cb)
    return {"ok": True, "removed_action_id": aid, "name": target["name"], "rebuild": rebuild}


# ---------------------------------------------------------------------------
# Stage Dance Packs (Supabase Chunked Storage CDN -> Pure Lua Extraction)
# Works even while BPSR.exe is running (zero .pkg edits — just press F4!).
# ---------------------------------------------------------------------------

def _lua_enabled_path(game_root: Path) -> Path:
    return game_root / "data" / "system" / "services" / "state" / "settings" / "lua_enabled.json"


def _update_lua_enabled_modules(game_root: Path, add_modules: list[str] | None = None, remove_modules: list[str] | None = None) -> None:
    p = _lua_enabled_path(game_root)
    if not p.exists():
        return
    # Never write non-selectable internal dependency modules into `explicit` (causes selection.Resolve to fail).
    non_selectable = {"ext.dances.dance_cast", "ext.dances.registry", "ext.dances.backend"}
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            return
        exp = {str(m) for m in (data.get("explicit") or []) if str(m) not in non_selectable}
        for m in (add_modules or []):
            sm = str(m)
            if sm and sm not in non_selectable:
                exp.add(sm)
        for m in (remove_modules or []):
            exp.discard(str(m))
        data["explicit"] = sorted(exp)
        p.write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")
    except Exception:
        pass


def _is_stage_dance_installed(game_root: Path | None, pack: dict[str, Any]) -> bool:
    if not game_root:
        return False
    lua_dir = game_root / "Lua"
    song_id = str(pack.get("song_id") or "")
    pack_id = str(pack.get("id") or "")
    if not song_id:
        return False
    song_dir = lua_dir / "features" / "dance" / "playback" / "data" / "library" / "local_multi" / song_id
    meta_file = lua_dir / "features" / "dance" / "playback" / "data" / "library" / "package_metadata" / f"{pack_id}.json"
    if not (song_dir.is_dir() and any(song_dir.rglob("*"))):
        return False
    if meta_file.exists():
        return True
    return any(f.is_file() and f.stat().st_size > 1024 * 1024 for f in song_dir.rglob("*"))


def _check_chunk_uploaded(url: str, timeout: float = 5.0) -> bool:
    try:
        req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "StarForge-Studio/1.4"})
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status == 200
    except Exception:
        return False


def list_stage_dance_packs(
    game_root: Path | None = None,
    supabase_url: str | None = None,
    anon_key: str | None = None,
    timeout: float = 10.0,
) -> dict[str, Any]:
    """Fetch published Stage Dance Packs from Supabase `stage_dance_packs` with live install status."""
    url, key, _ = resolve_supabase_config(supabase_url, anon_key)
    storage_base = f"{url}/storage/v1/object/public"
    try:
        req = urllib.request.Request(
            f"{url}/rest/v1/stage_dance_packs?select=*&status=eq.published&order=name.asc",
            headers=_supabase_headers(key),
            method="GET",
        )
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            rows = json.loads(resp.read().decode("utf-8"))
        packs = []
        for r in (rows if isinstance(rows, list) else []):
            bucket = str(r.get("storage_bucket") or "stage-dance-packs")
            chunks = r.get("chunks") or []
            cdn_ready = bool(r.get("direct_url"))
            if not cdn_ready and chunks:
                first_path = str(chunks[0].get("storage_path") or "").lstrip("/")
                if first_path:
                    cdn_ready = _check_chunk_uploaded(f"{storage_base}/{bucket}/{first_path}")
            packs.append({
                "id": r["id"],
                "song_id": r["song_id"],
                "name": r["name"],
                "description": r.get("description") or "",
                "people": int(r.get("people") or 1),
                "version": str(r.get("version") or "1.0.0"),
                "required_modules": r.get("required_modules") or [],
                "total_size_bytes": int(r.get("total_size_bytes") or 0),
                "size_mb": round(int(r.get("total_size_bytes") or 0) / (1024 * 1024), 1),
                "zip_sha256": r.get("zip_sha256") or "",
                "storage_bucket": bucket,
                "chunks": chunks,
                "direct_url": r.get("direct_url"),
                "installed": _is_stage_dance_installed(game_root, r),
                "cdn_ready": cdn_ready,
            })
        return {"ok": True, "connected": True, "packs": packs, "storage_base_url": storage_base}
    except Exception as exc:
        return {"ok": False, "connected": False, "packs": [], "error": str(exc)}


def install_stage_dance_pack(
    game_root: Path,
    pack_id: str,
    supabase_url: str | None = None,
    anon_key: str | None = None,
    progress_cb: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    """Download a chunked Stage Dance Pack from Supabase Storage CDN, verify SHA-256, extract into Lua/ & enable modules."""
    import concurrent.futures
    import zipfile

    def emit(msg: str) -> None:
        if progress_cb:
            progress_cb(msg)

    lua_dir = game_root / "Lua"
    if not lua_dir.exists():
        raise RuntimeError("Deploy the StarForge Unified Lua pack first before installing Stage Dance Packs.")

    emit(f"Fetching '{pack_id}' manifest from Supabase…")
    listing = list_stage_dance_packs(game_root=game_root, supabase_url=supabase_url, anon_key=anon_key)
    pack = next((p for p in listing.get("packs", []) if p["id"] == pack_id), None)
    if not pack:
        raise FileNotFoundError(f"Stage dance pack '{pack_id}' not found on Supabase.")

    storage_base = listing["storage_base_url"]
    bucket = pack["storage_bucket"]
    chunks = sorted(pack.get("chunks") or [], key=lambda c: int(c.get("index", 0)))
    direct_url = pack.get("direct_url")
    expected_zip_sha = str(pack.get("zip_sha256") or "").lower()
    cache_dir = core.APP_DATA_DIR / "stage_dance_cache" / pack_id
    cache_dir.mkdir(parents=True, exist_ok=True)
    zip_path = cache_dir / f"{pack_id}.zip"

    if not (zip_path.exists() and expected_zip_sha and _sha256_file(zip_path).lower() == expected_zip_sha):
        if chunks:
            total_chunks = len(chunks)
            chunk_files: list[Path] = [cache_dir / f"part{int(c['index']):02d}.bin" for c in chunks]
            done_cnt = 0

            def _dl_one(i: int, ch: dict[str, Any]) -> None:
                spath = str(ch["storage_path"]).lstrip("/")
                url = f"{storage_base}/{bucket}/{spath}"
                _download_verified(url, chunk_files[i], str(ch.get("sha256") or ""), timeout=120.0)

            emit(f"Downloading {pack['name']} from Supabase CDN (0/{total_chunks} chunks · {pack['size_mb']} MB)…")
            with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
                futs = {pool.submit(_dl_one, i, c): i for i, c in enumerate(chunks)}
                for fut in concurrent.futures.as_completed(futs):
                    fut.result()
                    done_cnt += 1
                    emit(f"Downloading {pack['name']} ({done_cnt}/{total_chunks} chunks verified)…")

            emit("Assembling & verifying full ZIP SHA-256…")
            h = hashlib.sha256()
            tmp_zip = zip_path.with_suffix(".tmp")
            with tmp_zip.open("wb") as out_f:
                for cf in chunk_files:
                    data = cf.read_bytes()
                    out_f.write(data)
                    h.update(data)
            got_sha = h.hexdigest().lower()
            if expected_zip_sha and got_sha != expected_zip_sha:
                tmp_zip.unlink(missing_ok=True)
                raise RuntimeError(f"ZIP SHA-256 mismatch: expected {expected_zip_sha[:12]}, got {got_sha[:12]}")
            tmp_zip.replace(zip_path)
            for cf in chunk_files:
                cf.unlink(missing_ok=True)
        elif direct_url:
            emit(f"Downloading {pack['name']} ({pack['size_mb']} MB)…")
            _download_verified(str(direct_url), zip_path, expected_zip_sha, timeout=300.0)
        else:
            raise RuntimeError(f"Pack '{pack_id}' has no downloadable chunks or direct_url configured.")

    emit(f"Extracting {pack['name']} into Lua/…")
    extracted = 0
    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            if info.is_dir():
                continue
            norm = info.filename.replace("\\", "/").lstrip("/")
            if ".." in norm.split("/"):
                raise ValueError(f"Blocked unsafe zip path: {info.filename}")
            if norm.lower().startswith("lua/"):
                rel = norm[4:]
                dest = (lua_dir / rel).resolve()
                if not str(dest).startswith(str(lua_dir.resolve())):
                    raise ValueError(f"Blocked path escape: {info.filename}")
            elif norm.startswith("dance-pack-") and norm.endswith(".json"):
                dest = (lua_dir / "features" / "dance" / "playback" / "data" / "library" / norm).resolve()
            else:
                continue
            dest.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, "r") as src_f, dest.open("wb") as dst_f:
                shutil.copyfileobj(src_f, dst_f)
            extracted += 1

    # Enable required dance Lua modules so pressing F4 makes the song immediately playable!
    req_mods = [str(m) for m in (pack.get("required_modules") or []) if m]
    if req_mods:
        _update_lua_enabled_modules(game_root, add_modules=req_mods)

    emit(f"Installed {pack['name']} ({extracted} files). Press F4 in-game to see it in Dance!")
    return {
        "ok": True,
        "id": pack_id,
        "name": pack["name"],
        "extracted_files": extracted,
        "enabled_modules": req_mods,
    }


def uninstall_stage_dance_pack(
    game_root: Path,
    pack_id: str,
    song_id: str | None = None,
    progress_cb: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    """Remove an installed Stage Dance Pack so it cleanly disappears from F1 -> Dance."""
    def emit(msg: str) -> None:
        if progress_cb:
            progress_cb(msg)

    lua_dir = game_root / "Lua"
    if not song_id:
        listing = list_stage_dance_packs(game_root=game_root)
        pack = next((p for p in listing.get("packs", []) if p["id"] == pack_id), None)
        song_id = pack["song_id"] if pack else pack_id.replace("dance-", "")

    removed: list[str] = []
    song_dir = lua_dir / "features" / "dance" / "playback" / "data" / "library" / "local_multi" / str(song_id)
    if song_dir.exists():
        shutil.rmtree(song_dir, ignore_errors=True)
        removed.append(str(song_dir.relative_to(lua_dir)))

    meta_file = lua_dir / "features" / "dance" / "playback" / "data" / "library" / "package_metadata" / f"{pack_id}.json"
    if meta_file.exists():
        meta_file.unlink()
        removed.append(str(meta_file.relative_to(lua_dir)))

    for p in (lua_dir / "features" / "dance" / "playback" / "data" / "library").glob("dance-pack-*.json"):
        try:
            d = json.loads(p.read_text(encoding="utf-8"))
            if d.get("pack_id") == pack_id:
                p.unlink()
                removed.append(str(p.relative_to(lua_dir)))
        except Exception:
            pass

    _update_lua_enabled_modules(game_root, remove_modules=[f"ext.dances.{song_id}"])
    emit(f"Removed {pack_id}. Press F4 in-game to refresh Dance.")
    return {"ok": True, "id": pack_id, "song_id": song_id, "removed": removed}
