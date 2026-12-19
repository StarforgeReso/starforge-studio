"""Core backend for BPSR Dance Mod Manager: inspect, pack, apply, and restore ECS dance emotes."""
from __future__ import annotations

import hashlib
import json
import shutil
import struct
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Optional

_FROZEN = getattr(sys, "frozen", False)
_BASE_DIR = Path(sys.executable).resolve().parent if _FROZEN else Path(__file__).resolve().parent
_DEPS = _BASE_DIR / ".bpsr-deps"
if not _FROZEN and _DEPS.exists() and str(_DEPS) not in sys.path:
    sys.path.insert(0, str(_DEPS))

import lz4.block
import UnityPy

DEFAULT_GAME_ROOT = Path(
    r"C:\Program Files (x86)\Steam\steamapps\common\Blue Protocol Star Resonance"
)
CONTAINER_SUBPATH = Path("BPSR_Data") / "StreamingAssets" / "container"
APP_DATA_DIR = _BASE_DIR / "bpsr_mod_data"
LIBRARY_DIR = APP_DATA_DIR / "library"
BACKUP_DIR = APP_DATA_DIR / "backups"
STATE_FILE = APP_DATA_DIR / "state.json"

# Known female ECS emote bundles (plus auto-discovered from catalog if available)
PRIMARY_DANCE_BUNDLE = 289068501

_META_PKG_CACHE: dict[tuple[str, int, int], dict[int, tuple[int, int, int, int]]] = {}


@dataclass
class BundleLocation:
    bundle_hash: int
    source_type: str  # "patch" or "pkg"
    file_path: Path
    offset: int
    length: int
    pkg_index: Optional[int] = None


@dataclass
class EmoteSlotInfo:
    name: str
    bundle_hash: int
    raw_size: int
    duration: float
    flags: int
    clip_hash_hex: str


def ensure_dirs() -> None:
    APP_DATA_DIR.mkdir(parents=True, exist_ok=True)
    LIBRARY_DIR.mkdir(parents=True, exist_ok=True)
    BACKUP_DIR.mkdir(parents=True, exist_ok=True)


def container_dir(game_root: Path) -> Path:
    return game_root / CONTAINER_SUBPATH


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def md5_file(path: Path) -> str:
    h = hashlib.md5()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def load_meta_pkg_index(game_root: Path) -> dict[int, tuple[int, int, int, int]]:
    """Return {bundle_key: (entry_type, pkg_index, offset, length)} from meta.pkg table 0."""
    meta_path = container_dir(game_root) / "meta.pkg"
    if not meta_path.exists():
        raise FileNotFoundError(f"meta.pkg not found at {meta_path}")
    st = meta_path.stat()
    cache_key = (str(meta_path), st.st_mtime_ns, st.st_size)
    cached = _META_PKG_CACHE.get(cache_key)
    if cached is not None:
        return cached
    entries: dict[int, tuple[int, int, int, int]] = {}
    with meta_path.open("rb") as f:
        f.seek(24)
        (n_pkgs,) = struct.unpack("<H", f.read(2))
        f.seek(16 * n_pkgs, 1)
        (num_entries,) = struct.unpack("<I", f.read(4))
        raw = f.read(15 * num_entries)
        for k, ty, idx, off, sz in struct.iter_unpack("<IBHii", raw):
            entries[k] = (ty, idx, off, sz)
    _META_PKG_CACHE.clear()
    _META_PKG_CACHE[cache_key] = entries
    return entries


def locate_bundle(game_root: Path, bundle_hash: int) -> BundleLocation:
    cdir = container_dir(game_root)
    patch_file = cdir / "Patch" / f"{bundle_hash}.bundle"
    if patch_file.exists():
        return BundleLocation(
            bundle_hash=bundle_hash,
            source_type="patch",
            file_path=patch_file,
            offset=0,
            length=patch_file.stat().st_size,
            pkg_index=None,
        )
    index = load_meta_pkg_index(game_root)
    if bundle_hash not in index:
        raise KeyError(f"Bundle {bundle_hash} not found in meta.pkg or Patch/")
    _, pkg_idx, offset, length = index[bundle_hash]
    pkg_path = cdir / f"m{pkg_idx}.pkg"
    if not pkg_path.exists():
        raise FileNotFoundError(f"Package file not found: {pkg_path}")
    return BundleLocation(
        bundle_hash=bundle_hash,
        source_type="pkg",
        file_path=pkg_path,
        offset=offset,
        length=length,
        pkg_index=pkg_idx,
    )


def classify_ingame_clip(clip_name: str) -> Optional[str]:
    """Classify a `bin/ecs/anim/` clip name into its human-readable in-game emote category, or None."""
    if clip_name.startswith("as_f_base_"):
        sex = "F"
        rest = clip_name[10:]
    elif clip_name.startswith("as_m_base_"):
        sex = "M"
        rest = clip_name[10:]
    else:
        return None

    if rest.startswith("emo_"):
        return "Female Emotes" if sex == "F" else "Male Emotes"
    if (rest.startswith("skin") and "perform" in rest) or rest.startswith("vampire01_perform"):
        return "Outfit Performs (F)" if sex == "F" else "Outfit Performs (M)"
    if rest.startswith(("iruna_", "rorola_", "daya_")):
        return "Character Showcases"
    if rest.startswith(("music_", "show_", "dance_")):
        return "Music & Shows (F)" if sex == "F" else "Music & Shows (M)"
    if rest.startswith("skt_"):
        return "Story Poses (F)" if sex == "F" else "Story Poses (M)"
    return None


def discover_female_emote_bundles(game_root: Path) -> dict[int, list[str]]:
    """Scan Patch/64180359.bytes for bin/ecs/anim/as_f_base_emo_* mappings."""
    catalog = container_dir(game_root) / "Patch" / "64180359.bytes"
    if not catalog.exists():
        return {PRIMARY_DANCE_BUNDLE: []}
    by_bundle: dict[int, list[str]] = {}
    with catalog.open("r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if "address:bin/ecs/anim/as_f_base_emo_" not in line:
                continue
            parts = line.strip().split(" ->>>> ")
            if len(parts) < 3:
                continue
            addr = parts[0].split("address:", 1)[1]
            try:
                bhash = int(parts[2].split("bundleHash:", 1)[1])
            except ValueError:
                continue
            by_bundle.setdefault(bhash, []).append(addr.rsplit("/", 1)[-1])
    for names in by_bundle.values():
        names.sort()
    return by_bundle


def discover_all_ingame_emote_bundles(game_root: Path) -> dict[int, list[str]]:
    """
    Scan Patch/64180359.bytes for EVERY playable in-game emote, outfit perform, character showcase,
    music/show, story pose, and male emote bundle (`as_f_base_*` and `as_m_base_*`).
    """
    catalog = container_dir(game_root) / "Patch" / "64180359.bytes"
    if not catalog.exists():
        return discover_female_emote_bundles(game_root)
    by_bundle: dict[int, list[str]] = {}
    with catalog.open("r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if "address:bin/ecs/anim/as_" not in line:
                continue
            parts = line.strip().split(" ->>>> ")
            if len(parts) < 3:
                continue
            addr = parts[0].split("address:", 1)[1]
            cname = addr.rsplit("/", 1)[-1]
            if classify_ingame_clip(cname) is None:
                continue
            try:
                bhash = int(parts[2].split("bundleHash:", 1)[1])
            except ValueError:
                continue
            by_bundle.setdefault(bhash, []).append(cname)
    for names in by_bundle.values():
        names.sort()
    return by_bundle


def list_all_ingame_emotes(game_root: Path) -> list[dict]:
    """
    Return the entire in-game emote library (~902 clips across all 16 bundles):
    Female Emotes, Male Emotes, Outfit Performs (F/M), Character Showcases (Airona/Rorola/Darya),
    Music & Shows (F/M), and Story Poses (F/M), each resolved to its Global English display name.
    """
    name_map = build_emote_display_name_map(game_root)
    by_bundle = discover_all_ingame_emote_bundles(game_root)
    entries: list[dict] = []
    seen: set[str] = set()
    for bhash, names in by_bundle.items():
        for cname in names:
            if cname in seen:
                continue
            seen.add(cname)
            cat = classify_ingame_clip(cname) or "Other"
            disp = get_emote_display_name(game_root, cname, name_map=name_map)
            entries.append(
                {
                    "name": cname,
                    "display_name": disp,
                    "category": cat,
                    "bundle_hash": bhash,
                }
            )
    cat_order = {
        "Female Emotes": 0,
        "Outfit Performs (F)": 1,
        "Character Showcases": 2,
        "Music & Shows (F)": 3,
        "Male Emotes": 4,
        "Outfit Performs (M)": 5,
        "Music & Shows (M)": 6,
        "Story Poses (F)": 7,
        "Story Poses (M)": 8,
    }
    entries.sort(key=lambda e: (cat_order.get(e["category"], 99), e["display_name"].lower(), e["name"]))
    return entries


def read_bundle_bytes(loc: BundleLocation) -> bytes:
    with loc.file_path.open("rb") as f:
        f.seek(loc.offset)
        data = f.read(loc.length)
    if len(data) != loc.length:
        raise IOError(f"Short read on {loc.file_path}: expected {loc.length}, got {len(data)}")
    return data


def get_backup_path(bundle_hash: int) -> Path:
    ensure_dirs()
    return BACKUP_DIR / f"bundle_{bundle_hash}.orig.bundle"


def ensure_bundle_backup(game_root: Path, bundle_hash: int) -> Path:
    """Create an immutable backup of the stock bundle bytes before any modification."""
    backup_path = get_backup_path(bundle_hash)
    if backup_path.exists():
        return backup_path
    loc = locate_bundle(game_root, bundle_hash)
    orig = read_bundle_bytes(loc)
    backup_path.write_bytes(orig)
    meta = {
        "bundle_hash": bundle_hash,
        "source_type": loc.source_type,
        "file_path": str(loc.file_path),
        "offset": loc.offset,
        "length": loc.length,
        "sha256": sha256_bytes(orig),
        "created_at": time.strftime("%Y-%m-%d %H:%M:%S"),
    }
    backup_path.with_suffix(".json").write_text(json.dumps(meta, indent=2), encoding="utf-8")
    return backup_path


def parse_ecs_blob_header(blob: bytes) -> dict:
    """Validate and inspect a Rukhanka AnimationClipBlob TextAsset payload."""
    if len(blob) < 108:
        raise ValueError(f"Blob too small ({len(blob)} bytes; need at least 108)")
    u0, u1, u2, payload_len, alloc = struct.unpack_from("<5I", blob, 0)
    if payload_len != len(blob) - 36:
        raise ValueError(
            f"BlobAssetHeader length mismatch: header says {payload_len}, actual len-36 is {len(blob) - 36}"
        )
    clip_hash = blob[36:52]
    p_rel, p_cnt = struct.unpack_from("<ii", blob, 52)
    h_rel, h_cnt = struct.unpack_from("<ii", blob, 60)
    s_rel, s_cnt = struct.unpack_from("<ii", blob, 68)
    t_rel, t_cnt = struct.unpack_from("<ii", blob, 76)
    flags = struct.unpack_from("<I", blob, 92)[0]
    duration = struct.unpack_from("<f", blob, 100)[0]
    if not (0.0 <= duration <= 3600.0):
        raise ValueError(f"Unreasonable duration in ECS blob: {duration}")
    if p_cnt < 0 or p_cnt > 10000 or s_cnt < 0 or s_cnt > 1000:
        raise ValueError(f"Unreasonable track group counts: primary={p_cnt}, secondary={s_cnt}")
    p_start = 52 + p_rel
    if not (0 <= p_start <= p_start + p_cnt * 28 <= len(blob)):
        raise ValueError("Primary track array out of bounds")
    return {
        "size": len(blob),
        "payload_len": payload_len,
        "allocator": alloc,
        "clip_hash_hex": clip_hash.hex(),
        "primary_groups": p_cnt,
        "hash_entries": h_cnt,
        "secondary_groups": s_cnt,
        "tertiary_groups": t_cnt,
        "flags": flags,
        "duration": float(duration),
    }


def list_bundle_emotes(game_root: Path, bundle_hash: int, use_backup: bool = False) -> list[EmoteSlotInfo]:
    """List all ECS emote TextAssets inside a bundle."""
    if use_backup and get_backup_path(bundle_hash).exists():
        raw = get_backup_path(bundle_hash).read_bytes()
    else:
        raw = read_bundle_bytes(locate_bundle(game_root, bundle_hash))
    env = UnityPy.load(raw)
    result: list[EmoteSlotInfo] = []
    for obj in env.objects:
        if obj.type.name != "TextAsset":
            continue
        ta = obj.read()
        blob = ta.m_Script.encode("utf-8", "surrogateescape") if isinstance(ta.m_Script, str) else ta.m_Script
        try:
            info = parse_ecs_blob_header(blob)
            dur = info["duration"]
            fl = info["flags"]
            ch = info["clip_hash_hex"]
        except ValueError:
            dur, fl, ch = 0.0, 0, ""
        result.append(
            EmoteSlotInfo(
                name=ta.m_Name,
                bundle_hash=bundle_hash,
                raw_size=len(blob),
                duration=dur,
                flags=fl,
                clip_hash_hex=ch,
            )
        )
    result.sort(key=lambda x: x.name)
    return result


def extract_stock_emote_blob(game_root: Path, bundle_hash: int, emote_name: str) -> bytes:
    """Extract an emote's raw ECS blob from the stock backup (or live bundle if not yet backed up)."""
    backup = get_backup_path(bundle_hash)
    raw = backup.read_bytes() if backup.exists() else read_bundle_bytes(locate_bundle(game_root, bundle_hash))
    env = UnityPy.load(raw)
    for obj in env.objects:
        if obj.type.name == "TextAsset":
            ta = obj.read()
            if ta.m_Name == emote_name:
                return ta.m_Script.encode("utf-8", "surrogateescape") if isinstance(ta.m_Script, str) else ta.m_Script
    raise KeyError(f"Emote '{emote_name}' not found in bundle {bundle_hash}")


def pack_unityfs_exact(
    cab_name: str,
    cab_bytes: bytes,
    target_size: Optional[int],
    engine_version: str = "2022.3.59f1",
    progress_cb: Optional[Callable[[str], None]] = None,
    extra_files: Optional[list[tuple[str, bytes, int]]] = None,
) -> tuple[bytes, int, int]:
    """Pack a single- or multi-file UnityFS v8 bundle (preserving .resS/.resource streams!) with LZ4HC(12)."""
    files_list: list[tuple[str, bytes, int]] = [(cab_name, cab_bytes, 4)]
    if extra_files:
        for fn, fb, flg in extra_files:
            files_list.append((fn, fb, flg))
    combined = bytearray()
    node_entries: list[tuple[int, int, int, str]] = []
    for fn, fb, flg in files_list:
        off_node = len(combined)
        combined += fb
        node_entries.append((off_node, len(fb), flg, fn))
    raw_stream = bytes(combined)

    block_size = 131072
    comp_blocks: list[bytes] = []
    block_infos: list[tuple[int, int, int]] = []
    total_blocks = (len(raw_stream) + block_size - 1) // block_size
    for idx, off in enumerate(range(0, len(raw_stream), block_size)):
        if progress_cb and idx % 50 == 0:
            progress_cb(f"Compressing UnityFS block {idx + 1}/{total_blocks}...")
        chunk = raw_stream[off : off + block_size]
        comp = lz4.block.compress(chunk, mode="high_compression", compression=12, store_size=False)
        if len(comp) < len(chunk):
            comp_blocks.append(comp)
            block_infos.append((len(chunk), len(comp), 3))
        else:
            comp_blocks.append(chunk)
            block_infos.append((len(chunk), len(chunk), 0))

    bi = bytearray(16)  # uncompressedDataHash (16 zero bytes, matching stock bundles)
    bi += struct.pack(">I", len(block_infos))
    for u, c, fl in block_infos:
        bi += struct.pack(">IIH", u, c, fl)
    bi += struct.pack(">I", len(node_entries))
    for off_n, sz_n, flg_n, fn in node_entries:
        bi += struct.pack(">QQI", off_n, sz_n, flg_n)
        bi += fn.encode("utf-8") + b"\x00"
    bi_uncomp_len = len(bi)
    bi_comp = lz4.block.compress(bytes(bi), mode="high_compression", compression=12, store_size=False)

    prefix = b"UnityFS\x00" + struct.pack(">I", 8) + b"5.x.x\x00" + engine_version.encode("utf-8") + b"\x00"
    hdr_end = len(prefix) + 20
    bi_pad = (16 - (hdr_end % 16)) % 16
    data_pad = (16 - ((hdr_end + bi_pad + len(bi_comp)) % 16)) % 16
    raw_total = hdr_end + bi_pad + len(bi_comp) + data_pad + sum(len(x) for x in comp_blocks)

    if target_size is not None:
        if raw_total > target_size:
            raise ValueError(
                f"Repacked bundle ({raw_total:,} bytes) exceeds fixed pkg slot size ({target_size:,} bytes) "
                f"by {raw_total - target_size:,} bytes. Use a smaller dance or target a Patch/*.bundle slot."
            )
        trailing = target_size - raw_total
    else:
        trailing = 0

    out = bytearray()
    out += prefix
    out += struct.pack(">QIII", raw_total, len(bi_comp), bi_uncomp_len, 0x243)
    out += b"\x00" * bi_pad
    out += bi_comp
    out += b"\x00" * data_pad
    for blk in comp_blocks:
        out += blk
    if trailing:
        out += b"\x00" * trailing
    return bytes(out), raw_total, trailing


def load_state() -> dict:
    ensure_dirs()
    if STATE_FILE.exists():
        return json.loads(STATE_FILE.read_text(encoding="utf-8"))
    return {"game_root": str(DEFAULT_GAME_ROOT), "overrides": {}}


def save_state(state: dict) -> None:
    ensure_dirs()
    STATE_FILE.write_text(json.dumps(state, indent=2), encoding="utf-8")


# --- Dance Library Management ---


def library_manifest_path() -> Path:
    ensure_dirs()
    return LIBRARY_DIR / "library.json"


def load_library() -> list[dict]:
    path = library_manifest_path()
    if not path.exists():
        return []
    return json.loads(path.read_text(encoding="utf-8"))


def save_library(items: list[dict]) -> None:
    library_manifest_path().write_text(json.dumps(items, indent=2), encoding="utf-8")


def add_dance_to_library(
    title: str,
    blob: bytes,
    source_label: str = "uploaded",
    notes: str = "",
) -> dict:
    """Validate an ECS AnimationClipBlob and store it in the local dance library."""
    ensure_dirs()
    header = parse_ecs_blob_header(blob)
    digest = sha256_bytes(blob)[:12]
    safe_slug = "".join(c if c.isalnum() or c in "-_" else "_" for c in title.strip()).strip("_") or "dance"
    filename = f"{safe_slug}_{digest}.ecsblob"
    dest = LIBRARY_DIR / filename
    dest.write_bytes(blob)

    items = load_library()
    entry_id = f"{safe_slug}_{digest}"
    entry = {
        "id": entry_id,
        "title": title.strip() or safe_slug,
        "file": filename,
        "size": len(blob),
        "duration": round(header["duration"], 3),
        "flags": header["flags"],
        "primary_groups": header["primary_groups"],
        "secondary_groups": header["secondary_groups"],
        "clip_hash_hex": header["clip_hash_hex"],
        "source": source_label,
        "notes": notes,
        "added_at": time.strftime("%Y-%m-%d %H:%M:%S"),
    }
    items = [it for it in items if it["id"] != entry_id]
    items.append(entry)
    save_library(items)
    return entry


def remove_dance_from_library(entry_id: str) -> None:
    items = load_library()
    kept = []
    for it in items:
        if it["id"] == entry_id:
            fpath = LIBRARY_DIR / it["file"]
            if fpath.exists():
                fpath.unlink()
        else:
            kept.append(it)
    save_library(kept)


def read_library_blob(entry_id: str) -> tuple[dict, bytes]:
    for it in load_library():
        if it["id"] == entry_id:
            data = (LIBRARY_DIR / it["file"]).read_bytes()
            return it, data
    raise KeyError(f"Library dance '{entry_id}' not found")


# --- Patching & Restoring ---


ANIMINFO_BUNDLE_HASH = 2080600840


def sync_animinfo_durations(
    game_root: Path,
    hash_to_duration: dict[str, Optional[float]],
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """
    Update `bin/animinfo` (bundleHash 2080600840) so Camera Mode's pose scrubber slider and
    loop duration match the actual length of every uploaded custom dance/emote!

    Format of `bin/animinfo` TextAsset:
      - uint32 count (9796 records)
      - count × 21-byte records: [16-byte Hash128][1-byte loop_flag][float32 duration_sec]

    Passing `duration=None` for a `clip_hash_hex` restores that record's stock duration from backup.
    """
    if not hash_to_duration:
        return {"updated": 0}
    try:
        loc = locate_bundle(game_root, ANIMINFO_BUNDLE_HASH)
    except Exception:
        return {"updated": 0, "skipped": "animinfo_not_found"}

    backup_path = ensure_bundle_backup(game_root, ANIMINFO_BUNDLE_HASH)
    orig_bundle = backup_path.read_bytes()
    cur_bundle = read_bundle_bytes(loc)

    def _extract_raw_script(bundle_bytes: bytes) -> tuple[UnityPy.Environment, object, bytearray]:
        env_x = UnityPy.load(bundle_bytes)
        for obj in env_x.objects:
            if obj.type.name == "TextAsset":
                raw_obj = obj.get_raw_data()
                nlen = struct.unpack_from("<I", raw_obj, 0)[0]
                pad = (4 - (nlen % 4)) % 4
                slen = struct.unpack_from("<I", raw_obj, 4 + nlen + pad)[0]
                payload = bytearray(raw_obj[8 + nlen + pad : 8 + nlen + pad + slen])
                return env_x, obj, payload
        raise RuntimeError("TextAsset not found in bin/animinfo")

    _, _, orig_payload = _extract_raw_script(orig_bundle)
    env, ta_obj, cur_payload = _extract_raw_script(cur_bundle)

    if len(orig_payload) < 4 or len(cur_payload) != len(orig_payload):
        cur_payload = bytearray(orig_payload)

    count = struct.unpack_from("<I", cur_payload, 0)[0]
    if 4 + count * 21 != len(cur_payload):
        return {"updated": 0, "skipped": "unexpected_animinfo_layout"}

    idx_map: dict[bytes, int] = {}
    for i in range(count):
        off = 4 + i * 21
        idx_map[bytes(cur_payload[off : off + 16])] = off

    updated = 0
    for hhex, dur in hash_to_duration.items():
        try:
            hb = bytes.fromhex(hhex)
        except ValueError:
            continue
        off = idx_map.get(hb)
        if off is None:
            continue
        if dur is None:
            cur_payload[off + 17 : off + 21] = orig_payload[off + 17 : off + 21]
            updated += 1
        else:
            struct.pack_into("<f", cur_payload, off + 17, float(max(0.1, dur)))
            updated += 1

    if updated == 0:
        return {"updated": 0}

    raw_obj = bytearray(ta_obj.get_raw_data())
    nlen = struct.unpack_from("<I", raw_obj, 0)[0]
    pad = (4 - (nlen % 4)) % 4
    start = 8 + nlen + pad
    raw_obj[start : start + len(cur_payload)] = cur_payload
    ta_obj.set_raw_data(bytes(raw_obj))

    cab_name, cab_file = next(iter(env.file.files.items()))
    cab_bytes = cab_file.save()
    target_size = loc.length if loc.source_type == "pkg" else None
    repacked, raw_total, trailing = pack_unityfs_exact(
        cab_name,
        cab_bytes,
        target_size=target_size,
        engine_version=env.file.version_engine or "2022.3.59f1",
    )
    _write_bundle_bytes(loc, repacked)
    if progress_cb:
        progress_cb(f"Synced Camera Mode pose duration for {updated} clip(s) in bin/animinfo.")
    return {"updated": updated, "bytes_written": len(repacked)}


def apply_bundle_overrides(
    game_root: Path,
    bundle_hash: int,
    slot_to_blob: dict[str, bytes],
    preserve_clip_hash: bool = True,
    force_loop_flag: bool = True,
    sync_camera_duration: bool = True,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """
    Build a fresh copy of `bundle_hash` from its stock backup with all requested slot overrides,
    verify round-trip readability, and write it cleanly into the game install.
    """
    if progress_cb:
        progress_cb("Ensuring stock bundle backup...")
    backup_path = ensure_bundle_backup(game_root, bundle_hash)
    loc = locate_bundle(game_root, bundle_hash)

    orig_bundle = backup_path.read_bytes()
    if not slot_to_blob:
        # Pure restore to exact original bytes
        if progress_cb:
            progress_cb("Restoring exact original bundle bytes...")
        _write_bundle_bytes(loc, orig_bundle)
        if sync_camera_duration:
            try:
                env_o = UnityPy.load(orig_bundle)
                restore_map: dict[str, Optional[float]] = {}
                for obj in env_o.objects:
                    if obj.type.name == "TextAsset":
                        ta = obj.read()
                        ob = ta.m_Script.encode("utf-8", "surrogateescape") if isinstance(ta.m_Script, str) else ta.m_Script
                        if len(ob) >= 52:
                            restore_map[bytes(ob[36:52]).hex()] = None
                sync_animinfo_durations(game_root, restore_map, progress_cb=progress_cb)
            except Exception:
                pass
        return {"restored": True, "bundle_hash": bundle_hash, "bytes_written": len(orig_bundle), "trailing_pad": 0}

    if progress_cb:
        progress_cb(f"Loading stock bundle {bundle_hash}...")
    env = UnityPy.load(orig_bundle)
    replaced = []
    animinfo_updates: dict[str, Optional[float]] = {}
    for obj in env.objects:
        if obj.type.name != "TextAsset":
            continue
        ta = obj.read()
        orig_blob = ta.m_Script.encode("utf-8", "surrogateescape") if isinstance(ta.m_Script, str) else ta.m_Script
        orig_hash_hex = bytes(orig_blob[36:52]).hex() if len(orig_blob) >= 52 else None
        if ta.m_Name not in slot_to_blob:
            if orig_hash_hex:
                animinfo_updates[orig_hash_hex] = None
            continue
        new_blob = bytearray(slot_to_blob[ta.m_Name])
        new_info = parse_ecs_blob_header(bytes(new_blob))
        if preserve_clip_hash and len(orig_blob) >= 52:
            new_blob[36:52] = orig_blob[36:52]
        if force_loop_flag and len(orig_blob) >= 96:
            orig_flags = struct.unpack_from("<I", orig_blob, 92)[0]
            if new_info["secondary_groups"] == 0:
                # Generic bone-transform clip (no humanoid secondary tracks):
                # only mirror the loop bit (0x02) and NEVER set bit 3 (0x08 Humanoid/RootMotion)!
                cur_flags = struct.unpack_from("<I", new_blob, 92)[0]
                merged = (cur_flags & ~0x0A) | (orig_flags & 0x02)
                struct.pack_into("<I", new_blob, 92, merged)
            else:
                # Humanoid clip: copy stock loop/humanoid flags word so looping emotes keep looping
                new_blob[92:96] = orig_blob[92:96]
        if orig_hash_hex and new_info.get("duration", 0.0) > 0.05:
            animinfo_updates[orig_hash_hex] = float(new_info["duration"])
        ta.m_Script = bytes(new_blob).decode("utf-8", "surrogateescape")
        ta.save()
        replaced.append((ta.m_Name, len(orig_blob), len(new_blob)))

    missing = set(slot_to_blob.keys()) - {r[0] for r in replaced}
    if missing:
        raise KeyError(f"Emote slot(s) not found in bundle {bundle_hash}: {sorted(missing)}")

    if progress_cb:
        progress_cb("Serializing Unity CAB archive...")
    cab_name, cab_file = next(iter(env.file.files.items()))
    cab_bytes = cab_file.save()

    target_size = loc.length if loc.source_type == "pkg" else None
    repacked, raw_total, trailing = pack_unityfs_exact(
        cab_name,
        cab_bytes,
        target_size=target_size,
        engine_version=env.file.version_engine or "2022.3.59f1",
        progress_cb=progress_cb,
    )

    if progress_cb:
        progress_cb("Verifying repacked bundle integrity...")
    verify_env = UnityPy.load(repacked)
    verified_names = {o.read().m_Name for o in verify_env.objects if o.type.name == "TextAsset"}
    for name, _, _ in replaced:
        if name not in verified_names:
            raise RuntimeError(f"Round-trip verification failed: {name} missing from repacked bundle")

    if progress_cb:
        progress_cb(f"Writing patched bundle to {loc.file_path.name}...")
    _write_bundle_bytes(loc, repacked)

    animinfo_res = {}
    if sync_camera_duration and animinfo_updates:
        try:
            animinfo_res = sync_animinfo_durations(game_root, animinfo_updates, progress_cb=progress_cb)
        except Exception as exc:
            animinfo_res = {"error": str(exc)}

    return {
        "restored": False,
        "bundle_hash": bundle_hash,
        "source_type": loc.source_type,
        "file_path": str(loc.file_path),
        "replaced": replaced,
        "raw_total": raw_total,
        "bytes_written": len(repacked),
        "trailing_pad": trailing,
        "animinfo_sync": animinfo_res,
    }


def _write_bundle_bytes(loc: BundleLocation, data: bytes) -> None:
    if loc.source_type == "patch":
        tmp = loc.file_path.with_suffix(".bundle.tmp")
        tmp.write_bytes(data)
        shutil.move(str(tmp), str(loc.file_path))
        return
    # In-place exact-size slice write inside m{i}.pkg
    if len(data) != loc.length:
        raise ValueError(f"Refusing to write {len(data)} bytes into fixed pkg slot of {loc.length} bytes")
    with loc.file_path.open("r+b") as f:
        f.seek(loc.offset)
        f.write(data)
        f.flush()


def verify_bundle_is_stock(game_root: Path, bundle_hash: int) -> Optional[bool]:
    """Compare live bundle SHA-256 against backup. Returns None if no backup exists yet."""
    backup = get_backup_path(bundle_hash)
    if not backup.exists():
        return None
    live = read_bundle_bytes(locate_bundle(game_root, bundle_hash))
    return sha256_bytes(live) == sha256_bytes(backup.read_bytes())


# --- Global In-Game English Emote Name Resolution ---

_EMOTE_NAME_CACHE: dict[str, dict[str, str]] = {}

# Curated fallback aliases for raw clip names that either have blank localization in Global
# or use slightly different stems than EmoteTable/ActionTable.
_MANUAL_EMOTE_ALIASES: dict[str, str] = {
    "emo_drink": "Drink",
    "emo_giggling": "Giggle",
    "emo_salsarock": "Salsa Rock",
    "emo_halloweenpoppers": "Halloween Poppers",
    "emo_fireworkshand": "Handheld Fireworks",
    "emo_usebottle": "Use Bottle",
    "emo_itemtakeout01": "Take Out Item I",
    "emo_itemtakeout02": "Take Out Item II",
    "emo_backpackdance": "Backpack Dance",
    "emo_balletdance": "Ballet Dance",
    "emo_bellydance01": "Belly Dance",
    "emo_cheerdance": "Cheer Dance",
    "emo_clubdance": "Club Dance",
    "emo_blowbubble": "Blow Bubbles",
    "emo_float": "Float",
    "emo_horn": "Blow Horn",
    "emo_mine": "Mining",
    "emo_reading": "Reading",
    "emo_selfie": "Selfie",
    "emo_sit": "Sit (Chair)",
    "emo_stomachache": "Stomachache",
    "emo_watergun": "Water Gun",
    "emo_wolfcool02": "Wolf Cool Pose",
    "emo_nobalstand02": "Noble Stand",
    "emo_throwkiss_cute02": "Cute Blow Kiss II",
    "emo_ip002dance": "Collab Idol Dance (Long)",
    "emo_actconcert01": "Concert Cheer I",
    "emo_actconcert02": "Concert Cheer II",
    "emo_actplay": "Play Instrument",
    "emo_actplay_flute": "Play Flute",
    "emo_actplayflute": "Play Flute II",
    "emo_mp_carry_p": "Carry (Partner)",
    "emo_mp_handholding_p": "Hold Hands (Partner)",
    "emo_pass01": "Pass Pose",
    "emo_statue_01": "Statue Pose I",
    "emo_statue_02": "Statue Pose II",
    "emo_statue_03": "Statue Pose III",
    "emo_statue_04": "Statue Pose IV",
    "emo_wait02": "Wait Pose II",
    "emo_wait03": "Wait Pose III",
    "music_drum_idle": "Play Drums (Idle)",
    "music_drum_play01": "Play Drums",
    "music_guita_idle": "Play Guitar (Idle)",
    "music_guita_play01": "Play Guitar",
    "music_piano_idle": "Play Piano (Idle)",
    "music_piano_play01": "Play Piano",
}


def _read_varint(buf: bytes, pos: int) -> tuple[int, int]:
    val = 0
    shift = 0
    while True:
        b = buf[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, pos
        shift += 7


def _find_ztable_string_pool(raw: bytes, after_rows: int) -> Optional[int]:
    """Locate the <u32 pool_len> + <u16 len, utf8>... string pool near the tail of a ZTable binary."""
    n = len(raw)
    for probe in range(after_rows, max(after_rows, n - 4)):
        plen = struct.unpack_from("<I", raw, probe)[0]
        if 1000 <= plen <= n - probe and abs((probe + 4 + plen) - n) <= 64:
            if probe + 6 <= n:
                slen = struct.unpack_from("<H", raw, probe + 4)[0]
                if 0 < slen < 128:
                    return probe + 4
    return None


def _read_ztable_str(raw: bytes, pool_start: int, off: int) -> str:
    pos = pool_start + off
    if pos + 2 > len(raw):
        return ""
    slen = struct.unpack_from("<H", raw, pos)[0]
    if pos + 2 + slen > len(raw):
        return ""
    return raw[pos + 2 : pos + 2 + slen].decode("utf-8", errors="replace")


def _load_english_lang_map(patch_dir: Path) -> dict[int, str]:
    """Auto-discover and decode Global BPSR's main English localization table in Patch/*.bytes."""
    candidates: list[tuple[int, Path]] = []
    for p in patch_dir.glob("*.bytes"):
        try:
            sz = p.stat().st_size
        except OSError:
            continue
        if not (6_000_000 <= sz <= 25_000_000):
            continue
        try:
            with p.open("rb") as f:
                hdr = f.read(4)
                if len(hdr) < 4:
                    continue
                cnt = struct.unpack("<I", hdr)[0]
                if not (50_000 <= cnt <= 500_000):
                    continue
                idx_end = 4 + cnt * 8
                if idx_end + 128 >= sz:
                    continue
                f.seek(idx_end)
                peek = f.read(160)
                if b"He crouched down" in peek or (b" the " in peek and b" and " in peek):
                    candidates.append((sz, p))
        except OSError:
            continue
    if not candidates:
        return {}
    candidates.sort(key=lambda x: -x[0])
    raw = candidates[0][1].read_bytes()
    cnt = struct.unpack_from("<I", raw, 0)[0]
    idx_end = 4 + cnt * 8
    str_cnt = struct.unpack_from("<I", raw, idx_end)[0]
    pos = idx_end + 4
    strings: list[str] = []
    for _ in range(str_cnt):
        slen, pos = _read_varint(raw, pos)
        strings.append(raw[pos : pos + slen].decode("utf-8", errors="replace"))
        pos += slen
    out: dict[int, str] = {}
    for i in range(cnt):
        kid, sidx = struct.unpack_from("<II", raw, 4 + i * 8)
        if sidx < len(strings):
            out[kid] = strings[sidx]
    return out


def build_emote_display_name_map(game_root: Path) -> dict[str, str]:
    """
    Auto-discover Global BPSR's EmoteTable, ActionTable, and English LangTable from
    `StreamingAssets/container/Patch/*.bytes` and map internal clip stems (e.g. `emo_dance02`,
    `emo_idoldance`, `emo_hiphop01`) to their exact in-game English display names (`Dance II`,
    `Dance III`, `Dance X`, etc.). Cached per game_root.
    """
    key_str = str(game_root.resolve()) if game_root.exists() else str(game_root)
    cached = _EMOTE_NAME_CACHE.get(key_str)
    if cached is not None:
        return cached

    stem_to_en: dict[str, str] = {}
    patch_dir = container_dir(game_root) / "Patch"
    if not patch_dir.is_dir():
        _EMOTE_NAME_CACHE[key_str] = dict(_MANUAL_EMOTE_ALIASES)
        return _EMOTE_NAME_CACHE[key_str]

    def _reg(stem: str, en: str) -> None:
        s = stem.lower().strip()
        if not s or not en:
            return
        stem_to_en.setdefault(s, en)
        for suf in ("_loop", "_start", "_end", "_idle", "_hold01", "_hold"):
            if s.endswith(suf):
                stem_to_en.setdefault(s[: -len(suf)], en)

    try:
        raw_emo: Optional[bytes] = None
        raw_act: Optional[bytes] = None
        for p in patch_dir.glob("*.bytes"):
            sz = p.stat().st_size
            if not (20_000 <= sz <= 500_000):
                continue
            buf = p.read_bytes()
            if raw_emo is None and b"emo_icon_action_dance02" in buf and b"emo_icon_action_applause" in buf:
                raw_emo = buf
            elif raw_act is None and b"emo_dance02" in buf and b"emo_idoldance_loop" in buf and b"emo_laugh" in buf:
                raw_act = buf
            if raw_emo is not None and raw_act is not None:
                break

        lang_en = _load_english_lang_map(patch_dir) if (raw_emo and raw_act) else {}
        if raw_emo and raw_act and lang_en:
            # Parse ActionTable: action_id -> clip stem
            _, _, anrows, _, adata_sz = struct.unpack_from("<IIIII", raw_act, 0)
            arow_sz = adata_sz // max(anrows, 1)
            arows_start = 20 + anrows * 8
            act_pool = _find_ztable_string_pool(raw_act, arows_start + adata_sz)
            act_to_clip: dict[int, str] = {}
            if act_pool is not None and arow_sz >= 8:
                for r in range(anrows):
                    akey = struct.unpack_from("<Q", raw_act, 20 + r * 8)[0]
                    off = struct.unpack_from("<I", raw_act, arows_start + r * arow_sz + 4)[0]
                    s = _read_ztable_str(raw_act, act_pool, off)
                    if s:
                        act_to_clip[akey] = s

            # Parse EmoteTable: emote_id -> (EN name_id @+8, icon_str @+37)
            # Register player emotes (key >= 9000) first using exact ActionTable clip names,
            # then icon fallbacks for player emotes, so pet emotes (key < 1000) never overwrite player emotes.
            _, _, nrows, _, data_sz = struct.unpack_from("<IIIII", raw_emo, 0)
            row_sz = data_sz // max(nrows, 1)
            rows_start = 20 + nrows * 8
            emo_pool = _find_ztable_string_pool(raw_emo, rows_start + data_sz)
            if emo_pool is not None and row_sz >= 45:
                icon_fallbacks: list[tuple[str, str]] = []
                for r in range(nrows):
                    ekey = struct.unpack_from("<Q", raw_emo, 20 + r * 8)[0]
                    if ekey < 9000 or ekey >= 10000:
                        continue
                    base = rows_start + r * row_sz
                    name_id = struct.unpack_from("<I", raw_emo, base + 8)[0]
                    en_name = lang_en.get(name_id, "").strip()
                    if not en_name:
                        continue
                    icon_off = struct.unpack_from("<I", raw_emo, base + 37)[0]
                    icon_s = _read_ztable_str(raw_emo, emo_pool, icon_off).rsplit("/", 1)[-1]
                    clip_s = act_to_clip.get(ekey, "")
                    if clip_s:
                        _reg(clip_s, en_name)
                    if icon_s.startswith("emo_icon_action_"):
                        icon_fallbacks.append(("emo_" + icon_s[len("emo_icon_action_") :], en_name))
                for ist, en_name in icon_fallbacks:
                    _reg(ist, en_name)
    except Exception:
        pass

    for k, v in _MANUAL_EMOTE_ALIASES.items():
        stem_to_en.setdefault(k, v)

    _EMOTE_NAME_CACHE[key_str] = stem_to_en
    return stem_to_en


def get_emote_display_name(game_root: Path, slot_name: str, name_map: Optional[dict[str, str]] = None) -> str:
    """
    Resolve an internal ECS slot name (e.g. `as_f_base_emo_hiphop01_loop`, `as_f_base_emo_dance02`)
    to its Global in-game English name + phase suffix (e.g. `Dance X (Loop)`, `Dance II`).
    """
    cmap = name_map if name_map is not None else build_emote_display_name_map(game_root)
    s = slot_name.lower()
    if s.startswith("as_f_base_"):
        s = s[len("as_f_base_") :]
    elif s.startswith("as_m_base_"):
        s = s[len("as_m_base_") :]

    phase = ""
    base = s
    for suf, tag in (
        ("_loop_end", "End"),
        ("_loop01", "Loop 1"),
        ("_loop02", "Loop 2"),
        ("_loop03", "Loop 3"),
        ("_loop", "Loop"),
        ("_start", "Start"),
        ("_end", "End"),
        ("_idle", "Idle"),
        ("_hold01", "Hold"),
        ("_hold", "Hold"),
        ("start", "Start"),
        ("end", "End"),
    ):
        if base.endswith(suf) and len(base) > len(suf) + 4:
            # Only apply bare "start"/"end" when preceded by a digit (e.g. wait02start)
            if suf in ("start", "end") and not base[-len(suf) - 1].isdigit():
                continue
            base = base[: -len(suf)]
            phase = tag
            break

    en = None
    for cand in (
        s,
        base,
        base.replace("-all", ""),
        base.replace("-", "_"),
        base + "01",
        base.rstrip("0123456789"),
    ):
        if cand in cmap:
            en = cmap[cand]
            break

    if not en:
        # Clean fallback prettifier for anything not in tables
        pretty = base.removeprefix("emo_").replace("_", " ").replace("-", " ").strip().title()
        en = pretty or slot_name

    return f"{en} ({phase})" if phase else en

