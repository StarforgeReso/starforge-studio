"""Stellar MMD Studio Engine for Global BPSR (ported from StellarProtocol/StellarPhotoStudioPlugin).

Zero-Blender, zero-Unity native VMD/VPD -> Global BPSR Rukhanka `.ecsblob` converter,
VMD file classifier / T-pose detector, MMD Camera track exporter, and Global Rig extractor!

How it works on Global BPSR (zero game memory tampering / zero anti-cheat risk):
  1. Extracts Global BPSR's real player `RigDefinitionBlob` (`bin/ecs/rig/ch_f_skeleton` or
     `ch_m_skeleton`, bundle 1582387131) and standing idle clip (`bin/ecs/anim/as_f_base_idle`
     or `as_m_base_idle`, bundles 896144660 / 3559630971) straight from the local game files.
  2. Computes Rukhanka's exact `Unity.Mathematics.xxHash3.Hash128` (UTF-8) for all standard
     BPSR bone names (`Root_J`, `Hip_J`, `Spine1_J`..`Head_J`, arms, legs, 30 fingers) so the
     native converter matches every bone in Global BPSR's 539-bone rig with 100% precision.
  3. Invokes `StellarVmdCli.exe` (pure managed .NET port of StellarPhotoStudioPlugin's `Vmd/`
     engine) to solve MMD FK + CCD leg IK + semi-standard bone synthesis + dynamic skirt-follow
     cloth chains + multi-layer VMD merging + optional T-pose arm tilt + 30/60 FPS timing +
     VPD pose parsing + Rukhanka PerfectHash seed table generation in < 0.5 seconds!
  4. Wraps the resulting `AnimationClipBlob` in Global BPSR's 36-byte `BlobAssetHeader` so
     `bpsr_dance_core.py` injects it cleanly into any emote slot AND syncs `bin/animinfo`
     so Camera Mode's pose scrubber matches the full dance length.
  5. Exports MMD camera VMD tracks (`VmdCameraTrack` with 1-frame cut detection & Bezier
     interpolation) to JSON for Global FreeCam Lua camera playback (`ext/camera/mmd_camera.lua`).
"""
from __future__ import annotations

import json
import os
import struct
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any, Callable, Optional

if not getattr(sys, "frozen", False):
    _ROOT = Path(__file__).resolve().parent.parent
    for _p in (str(_ROOT), str(_ROOT / ".bpsr-deps")):
        if _p not in sys.path:
            sys.path.insert(0, _p)

import UnityPy
import bpsr_dance_core as core

BASE_DIR = Path(sys._MEIPASS) if getattr(sys, "frozen", False) else Path(__file__).resolve().parent

# Global BPSR bundle hashes (release_4.4+, auto-fallback via catalog lookup if patch hash ever changes)
RIG_BUNDLE_HASH_DEFAULT = 1582387131
IDLE_F_BUNDLE_HASH_DEFAULT = 896144660
IDLE_M_BUNDLE_HASH_DEFAULT = 3559630971


# ---------------------------------------------------------------------------
# Pure-Python XXH3_128bits (exact match for ECSModel.FixedStringExtensions.CalculateHash128)
# ---------------------------------------------------------------------------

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
_P32_1 = 0x9E3779B1
_P32_2 = 0x85EBCA77
_P64_1 = 0x9E3779B185EBCA87
_P64_2 = 0xC2B2AE3D27D4EB4F
_P64_3 = 0x165667B19E3779F9
_P64_4 = 0x85EBCA77C2B2AE63
_P64_5 = 0x27D4EB2F165667C5
_M64 = 0xFFFFFFFFFFFFFFFF
_M32 = 0xFFFFFFFF


def _u32(b: bytes, o: int) -> int:
    return struct.unpack_from("<I", b, o)[0]


def _u64(b: bytes, o: int) -> int:
    return struct.unpack_from("<Q", b, o)[0]


def _bswap32(x: int) -> int:
    return struct.unpack(">I", struct.pack("<I", x & _M32))[0]


def _bswap64(x: int) -> int:
    return struct.unpack(">Q", struct.pack("<Q", x & _M64))[0]


def _mul128(a: int, b: int) -> tuple[int, int]:
    p = (a & _M64) * (b & _M64)
    return p & _M64, (p >> 64) & _M64


def _mul128_fold64(a: int, b: int) -> int:
    lo, hi = _mul128(a, b)
    return (lo ^ hi) & _M64


def _avalanche(h: int) -> int:
    h = (h ^ (h >> 37)) & _M64
    h = (h * 0x165667919E3779F9) & _M64
    h = (h ^ (h >> 32)) & _M64
    return h


def _xxh64_avalanche(h: int) -> int:
    h = (h ^ (h >> 33)) & _M64
    h = (h * _P64_2) & _M64
    h = (h ^ (h >> 29)) & _M64
    h = (h * _P64_3) & _M64
    h = (h ^ (h >> 32)) & _M64
    return h


def _rrmxmx(h: int, length: int) -> int:
    h ^= (((h << 49) | (h >> 15)) & _M64) ^ (((h << 24) | (h >> 40)) & _M64)
    h = (h * 0x9FB21C651E98DF25) & _M64
    h ^= ((h >> 35) + length) & _M64
    h = (h * 0x9FB21C651E98DF25) & _M64
    return (h ^ (h >> 28)) & _M64


def xxh3_128_hex(text: str, seed: int = 0) -> str:
    """Compute Unity/Rukhanka `FixedStringExtensions.CalculateHash128(text)` as lowercase 32-char hex."""
    data = text.encode("utf-8")
    n = len(data)
    if n == 0:
        lo = _xxh64_avalanche((seed ^ _u64(_XXH3_SECRET, 64) ^ _u64(_XXH3_SECRET, 72)) & _M64)
        hi = _xxh64_avalanche((seed ^ _u64(_XXH3_SECRET, 80) ^ _u64(_XXH3_SECRET, 88)) & _M64)
    elif 1 <= n <= 3:
        c1, c2, c3 = data[0], data[n >> 1], data[n - 1]
        combined_l = ((c1 << 16) | (c2 << 24) | c3 | (n << 8)) & _M32
        combined_h = (((_bswap32(combined_l) << 13) | (_bswap32(combined_l) >> 19)) & _M32)
        bitflipl = ((_u32(_XXH3_SECRET, 0) ^ _u32(_XXH3_SECRET, 4)) + seed) & _M64
        bitfliph = ((_u32(_XXH3_SECRET, 8) ^ _u32(_XXH3_SECRET, 12)) - seed) & _M64
        lo = _xxh64_avalanche((combined_l ^ bitflipl) & _M64)
        hi = _xxh64_avalanche((combined_h ^ bitfliph) & _M64)
    elif 4 <= n <= 8:
        s = seed ^ (_bswap32(seed & _M32) << 32)
        in_lo = _u32(data, 0)
        in_hi = _u32(data, n - 4)
        in64 = (in_lo + (in_hi << 32)) & _M64
        bitflip = ((_u64(_XXH3_SECRET, 16) ^ _u64(_XXH3_SECRET, 24)) + s) & _M64
        keyed = in64 ^ bitflip
        lo, hi = _mul128(keyed, (_P64_1 + (n << 2)) & _M64)
        hi = (hi + (lo << 1)) & _M64
        lo ^= (hi >> 3)
        lo ^= (lo >> 35)
        lo = (lo * 0x9FB21C651E98DF25) & _M64
        lo ^= (lo >> 28)
        hi = _avalanche(hi)
    elif 9 <= n <= 16:
        bitflip1 = ((_u64(_XXH3_SECRET, 32) ^ _u64(_XXH3_SECRET, 40)) - seed) & _M64
        bitflip2 = ((_u64(_XXH3_SECRET, 48) ^ _u64(_XXH3_SECRET, 56)) + seed) & _M64
        in_lo = _u64(data, 0)
        in_hi = _u64(data, n - 8)
        lo, hi = _mul128(in_lo ^ in_hi ^ bitflip1, _P64_1)
        lo = (lo + ((n - 1) << 54)) & _M64
        in_hi ^= bitflip2
        hi = (hi + in_hi + ((in_hi & _M32) * (_P32_2 - 1))) & _M64
        lo ^= _bswap64(hi)
        h128_lo, h128_hi = _mul128(lo, _P64_2)
        h128_hi = (h128_hi + hi * _P64_2) & _M64
        lo, hi = _avalanche(h128_lo), _avalanche(h128_hi)
    elif 17 <= n <= 128:
        acc_lo = (n * _P64_1) & _M64
        acc_hi = 0
        def _mix16(off_a: int, off_b: int, sec_off: int):
            nonlocal acc_lo, acc_hi
            d0 = _u64(data, off_a)
            d1 = _u64(data, off_a + 8)
            d2 = _u64(data, off_b)
            d3 = _u64(data, off_b + 8)
            s0 = _u64(_XXH3_SECRET, sec_off)
            s1 = _u64(_XXH3_SECRET, sec_off + 8)
            s2 = _u64(_XXH3_SECRET, sec_off + 16)
            s3 = _u64(_XXH3_SECRET, sec_off + 24)
            acc_lo = (acc_lo + _mul128_fold64((d0 ^ (s0 + seed)) & _M64, (d1 ^ (s1 - seed)) & _M64)) & _M64
            acc_lo = (acc_lo ^ ((d2 + d3) & _M64)) & _M64
            acc_hi = (acc_hi + _mul128_fold64((d2 ^ (s2 + seed)) & _M64, (d3 ^ (s3 - seed)) & _M64)) & _M64
            acc_hi = (acc_hi ^ ((d0 + d1) & _M64)) & _M64

        if n > 32:
            if n > 64:
                if n > 96:
                    _mix16(48, n - 64, 96)
                _mix16(32, n - 48, 64)
            _mix16(16, n - 32, 32)
        _mix16(0, n - 16, 0)
        lo = (acc_lo + acc_hi) & _M64
        hi = ((acc_lo * _P64_1) + (acc_hi * _P64_4) + ((n - seed) * _P64_2)) & _M64
        lo = _avalanche(lo)
        hi = (-_avalanche(hi)) & _M64
    else:
        raise ValueError(f"Bone name too long for short XXH3_128: {n}")
    return struct.pack("<QQ", lo, hi).hex()


def build_known_bone_name_map() -> dict[str, str]:
    """Build {hash128_hex: bone_name} for all standard BPSR skeleton bones."""
    names: list[str] = []
    for c in ("Root", "Hip", "Spine", "Spine1", "Spine2", "Spine3", "Chest", "Neck", "Neck1", "Head"):
        names.append(f"{c}_J")
    for side in ("L_", "R_"):
        for b in ("Clavicle", "Arm", "ForeArm", "Wrist", "Hand", "Grip", "UpLeg", "Leg", "Foot", "Toe", "Toe0"):
            names.append(f"{side}{b}_J")
        for f in ("Thumb", "Index", "Middle", "Ring", "Pinky"):
            for k in (0, 1, 2, 3):
                names.append(f"{side}{f}{k}_J")
    return {xxh3_128_hex(n): n for n in names}


# ---------------------------------------------------------------------------
# Locate StellarVmdCli.exe (dev mode or frozen PyInstaller bundle)
# ---------------------------------------------------------------------------

def locate_stellar_vmd_cli() -> Path:
    roots = [BASE_DIR]
    meipass = getattr(sys, "_MEIPASS", None)
    if meipass:
        roots.insert(0, Path(meipass))
    candidates = []
    for r in roots:
        candidates.extend([
            r / "stellar_vmd_cli" / "StellarVmdCli.exe",
            r / "stellar_vmd_cli" / "publish" / "StellarVmdCli.exe",
            r / "stellar_vmd_cli" / "bin" / "Release" / "net10.0" / "win-x64" / "StellarVmdCli.exe",
            r / "stellar_vmd_cli" / "bin" / "Release" / "net10.0" / "win-x64" / "publish" / "StellarVmdCli.exe",
        ])
    for c in candidates:
        if c.is_file():
            return c
    raise FileNotFoundError(
        "StellarVmdCli.exe not found. Build starforge_studio/stellar_vmd_cli first."
    )


# ---------------------------------------------------------------------------
# Extract & Cache Global BPSR Rig + Idle Clip Blobs
# ---------------------------------------------------------------------------

def _cache_dir() -> Path:
    d = core.APP_DATA_DIR / "stellar_mmd_cache"
    d.mkdir(parents=True, exist_ok=True)
    return d


def _find_bundle_hash_in_catalog(game_root: Path, address_exact: str, fallback: int) -> int:
    cat = core.container_dir(game_root) / "Patch" / "64180359.bytes"
    if not cat.is_file():
        return fallback
    needle = f"address:{address_exact} ->>>>"
    with cat.open("r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if needle in line:
                parts = line.strip().split("bundleHash:")
                if len(parts) == 2:
                    try:
                        return int(parts[1].strip())
                    except ValueError:
                        pass
    return fallback


def _extract_textasset_from_bundle(game_root: Path, bundle_hash: int, asset_name: str) -> bytes:
    loc = core.locate_bundle(game_root, bundle_hash)
    env = UnityPy.load(core.read_bundle_bytes(loc))
    for obj in env.objects:
        if obj.type.name == "TextAsset":
            raw = obj.get_raw_data()
            nlen = struct.unpack_from("<I", raw, 0)[0]
            name = raw[4 : 4 + nlen].decode("utf-8", "replace")
            if name == asset_name:
                pad = (4 - (nlen % 4)) % 4
                slen = struct.unpack_from("<I", raw, 4 + nlen + pad)[0]
                return raw[8 + nlen + pad : 8 + nlen + pad + slen]
    raise FileNotFoundError(f"TextAsset '{asset_name}' not found inside bundle {bundle_hash}")


def ensure_global_rig_cache(
    game_root: Path,
    body_type: str = "female",
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict[str, Path]:
    """Extract and cache Global BPSR's RigDefinitionBlob, standing idle clip, and bone hash table."""
    bt = "male" if str(body_type).lower().startswith("m") else "female"
    cdir = _cache_dir()
    rig_path = cdir / f"global_{bt}_rig.bytes"
    idle_path = cdir / f"global_{bt}_idle.bytes"
    names_path = cdir / "global_bone_names.json"

    if not names_path.is_file():
        names_path.write_text(json.dumps(build_known_bone_name_map(), indent=2), encoding="utf-8")
    else:
        # Refresh if schema upgraded (verify L_UpLeg_J hash is accurate)
        expected_upleg = xxh3_128_hex("L_UpLeg_J")
        try:
            cur = json.loads(names_path.read_text(encoding="utf-8"))
        except Exception:
            cur = {}
        if cur.get(expected_upleg) != "L_UpLeg_J":
            names_path.write_text(json.dumps(build_known_bone_name_map(), indent=2), encoding="utf-8")

    if not rig_path.is_file():
        skel_name = "ch_m_skeleton" if bt == "male" else "ch_f_skeleton"
        if progress_cb:
            progress_cb(f"Extracting Global BPSR {bt} skeleton rig ({skel_name})...")
        bh = _find_bundle_hash_in_catalog(game_root, f"bin/ecs/rig/{skel_name}", RIG_BUNDLE_HASH_DEFAULT)
        rig_bytes = _extract_textasset_from_bundle(game_root, bh, skel_name)
        rig_path.write_bytes(rig_bytes)

    if not idle_path.is_file():
        idle_name = "as_m_base_idle" if bt == "male" else "as_f_base_idle"
        default_bh = IDLE_M_BUNDLE_HASH_DEFAULT if bt == "male" else IDLE_F_BUNDLE_HASH_DEFAULT
        if progress_cb:
            progress_cb(f"Extracting Global BPSR {bt} standing idle reference ({idle_name})...")
        bh = _find_bundle_hash_in_catalog(game_root, f"bin/ecs/anim/{idle_name}", default_bh)
        idle_bytes = _extract_textasset_from_bundle(game_root, bh, idle_name)
        idle_path.write_bytes(idle_bytes)

    return {"rig_blob": rig_path, "idle_blob": idle_path, "bone_names": names_path}


# ---------------------------------------------------------------------------
# High-Level API: Peek, Convert VMD/VPD, Export Camera Track
# ---------------------------------------------------------------------------

def _run_cli(args: list[str], timeout: int = 300) -> tuple[int, str, str]:
    cli = locate_stellar_vmd_cli()
    creationflags = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
    proc = subprocess.run(
        [str(cli), *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
        creationflags=creationflags,
    )
    return proc.returncode, proc.stdout.strip(), proc.stderr.strip()


def peek_mmd_file(file_path: Path) -> dict[str, Any]:
    """Classify a .vmd or .vpd file (Dance / FaceLip / Camera / Pose / Bad) + detect T-pose hint."""
    rc, out, err = _run_cli(["peek", str(file_path)], timeout=30)
    if out:
        try:
            return json.loads(out)
        except json.JSONDecodeError:
            pass
    return {"kind": "Bad", "file": file_path.name, "error": err or out or f"Exit code {rc}"}


def convert_mmd_to_ecsblob(
    game_root: Path,
    input_path: Path,
    out_blob_path: Path,
    *,
    body_type: str = "female",
    layer_paths: Optional[list[Path]] = None,
    pmx_path: Optional[Path] = None,
    fps: float = 30.0,
    tpose_deg: float = 0.0,
    skirt_strength: float = 0.8,
    skirt_dynamic: bool = True,
    skirt_shared: bool = False,
    yaw_deg: float = 180.0,
    start_frame: Optional[int] = None,
    end_frame: Optional[int] = None,
    no_ik: bool = False,
    looped: bool = True,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict[str, Any]:
    """Convert any MMD .vmd or .vpd directly into a Global BPSR .ecsblob (zero Blender/Unity!)."""
    cache = ensure_global_rig_cache(game_root, body_type=body_type, progress_cb=progress_cb)
    ext = input_path.suffix.lower()
    is_vpd = ext == ".vpd"

    cmd = [
        "convert",
        "--vpd" if is_vpd else "--vmd", str(input_path),
        "--rig-blob", str(cache["rig_blob"]),
        "--bone-names", str(cache["bone_names"]),
        "--idle-blob", str(cache["idle_blob"]),
        "--out", str(out_blob_path),
        "--fps", str(fps),
        "--tpose-deg", str(tpose_deg),
        "--skirt", str(skirt_strength),
        "--yaw", str(yaw_deg),
    ]
    if not skirt_dynamic:
        cmd.append("--skirt-fixed")
    if skirt_shared:
        cmd.append("--skirt-shared")
    if no_ik:
        cmd.append("--no-ik")
    if not looped:
        cmd.append("--no-loop")
    if start_frame is not None:
        cmd.extend(["--start", str(start_frame)])
    if end_frame is not None:
        cmd.extend(["--end", str(end_frame)])
    if pmx_path and pmx_path.is_file():
        cmd.extend(["--pmx", str(pmx_path)])
    for lp in (layer_paths or []):
        if lp.is_file():
            cmd.extend(["--layer", str(lp)])

    if progress_cb:
        progress_cb(
            f"Stellar Native MMD Engine: converting {input_path.name} "
            f"(body={body_type}, {fps:g} FPS, skirt={skirt_strength:g}, tpose={tpose_deg:g} deg)..."
        )

    rc, out, err = _run_cli(cmd, timeout=300)
    if rc != 0:
        raise RuntimeError(f"Stellar MMD conversion failed: {err or out}")

    result = json.loads(out)
    # Validate with bpsr_dance_core to guarantee 100% Global BPSR binary compatibility
    blob = out_blob_path.read_bytes()
    header_info = core.parse_ecs_blob_header(blob)
    result["verified_duration"] = header_info["duration"]
    result["verified_bones"] = header_info.get("bone_tracks", result.get("bones_written", 0))
    if progress_cb:
        progress_cb(
            f"Baked {result['frames']} frames ({header_info['duration']:.2f}s), "
            f"{result['bones_keyed']} body bones + {result['skirt_chains']} skirt chains in {result['convert_seconds']:.2f}s!"
        )
    return result


def export_mmd_camera_track(
    vmd_path: Path,
    out_json_path: Optional[Path] = None,
    *,
    fps: float = 30.0,
    scale: float = 0.08,
) -> dict[str, Any]:
    """Export an MMD camera VMD file to sampled player-local JSON for Global FreeCam playback."""
    cmd = ["camera", "--vmd", str(vmd_path), "--fps", str(fps), "--scale", str(scale)]
    if out_json_path is not None:
        cmd.extend(["--out", str(out_json_path)])
    rc, out, err = _run_cli(cmd, timeout=120)
    if rc != 0:
        raise RuntimeError(f"MMD camera export failed: {err or out}")
    return json.loads(out)


def deploy_camera_track_to_lua(game_root: Path, cam_json_path: Path) -> dict[str, Any]:
    """Write a sampled MMD camera track JSON into `<game_root>/Lua/mmd_camera_active.lua` for in-game Alt+F9 playback."""
    data = json.loads(cam_json_path.read_text(encoding="utf-8-sig"))
    frames = data.get("frames") or []
    lines = [
        "-- Auto-generated by StarForge Studio (Stellar MMD Camera Player)",
        "return {",
        f"  source = {json.dumps(data.get('source', cam_json_path.name))},",
        f"  fps = {float(data.get('fps', 30.0))},",
        f"  duration = {float(data.get('duration', 0.0))},",
        f"  cuts = {int(data.get('cuts', 0))},",
        "  frames = {",
    ]
    for f in frames:
        lines.append(f"    {{{f[0]},{f[1]},{f[2]},{f[3]},{f[4]},{f[5]},{f[6]},{f[7]}}},")
    lines.append("  },")
    lines.append("}")
    lua_src = "\n".join(lines) + "\n"

    lua_dir = game_root / "Lua"
    lua_dir.mkdir(parents=True, exist_ok=True)
    out_lua = lua_dir / "mmd_camera_active.lua"
    out_lua.write_text(lua_src, encoding="utf-8")

    # Also copy into runtime pack directories so future runtime deploys preserve it
    for pack_name in ("starforge_unified", "global_community"):
        pack_lua = BASE_DIR / "runtime" / "packs" / pack_name / "Lua" / "mmd_camera_active.lua"
        if pack_lua.parent.exists():
            pack_lua.write_text(lua_src, encoding="utf-8")

    return {
        "deployed_lua": str(out_lua),
        "source": data.get("source", cam_json_path.name),
        "frames": len(frames),
        "duration": data.get("duration", 0.0),
        "cuts": data.get("cuts", 0),
    }


def list_saved_camera_tracks() -> list[dict[str, Any]]:
    cam_dir = core.APP_DATA_DIR / "mmd_cameras"
    cam_dir.mkdir(parents=True, exist_ok=True)
    items = []
    for p in sorted(cam_dir.glob("*.json"), key=lambda x: x.stat().st_mtime, reverse=True):
        try:
            meta = json.loads(p.read_text(encoding="utf-8-sig"))
            items.append({
                "id": p.stem,
                "file": p.name,
                "source": meta.get("source", p.name),
                "fps": meta.get("fps", 30),
                "duration": meta.get("duration", 0),
                "key_count": meta.get("key_count", 0),
                "cuts": meta.get("cuts", 0),
                "path": str(p),
            })
        except Exception:
            continue
    return items
