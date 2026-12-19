"""
BPSR Facial Expression & Stock Emote Remixer Backend
====================================================
1. Facial Expressions (bundle 2233962458 in m282.pkg):
   - Applies native one-eye wink swaps across all 21 female face presets (`f100-00`..`f300-06`).
   - Preserves each clip's original Rukhanka `Hash128` (bytes 36..52) and `flags` (bytes 92..96).
   - Default wink preset replaces `_e_close_02` -> `_e_close_02_l` (turning Joy & Grin into a
     crisp smiling left-eye wink while keeping normal idle blinking `_e_close_01` untouched).
   - Fully reversible via immutable stock bundle backup (`bundle_2233962458.orig.bundle`).

2. Stock Emote Remixer (works directly on BPSR's 432 native Rukhanka AnimationClipBlobs):
   - Zero-artifact resampling of native Rukhanka Hermite curves (`Primary` + `Secondary` + `Tertiary`).
   - Supports:
       * Medley / Stitch: Chain 2..N stock emotes seamlessly with smooth cubic cross-fades
         and automatic loop-closure blending.
       * Upper + Lower Body Blend: Take the upper body (spine/chest/neck/head/arms/hands/fingers)
         from one emote and combine it with the lower body (hips/legs/feet) of another!
       * Speed / Tempo scaling (0.4x..2.0x).
       * Left <-> Right Mirroring (swaps left/right humanoid muscles & IK goals and flips lateral axes).
       * Freeze Pose: Extract a single timestamp of any emote into a clean looping photo pose.
"""
from __future__ import annotations

import json
import math
import struct
import sys
from pathlib import Path
from typing import Callable, Optional

import numpy as np

_DEPS = Path(__file__).resolve().parent / ".bpsr-deps"
if _DEPS.exists() and str(_DEPS) not in sys.path:
    sys.path.insert(0, str(_DEPS))

import UnityPy
import bpsr_dance_core as core
import bake_ecs_dance as baker

FEMALE_FACE_BUNDLE = 2233962458

# Preset definitions: target_suffix -> source_suffix (applied to all 21 female face presets)
WINK_PRESETS: dict[str, dict] = {
    "joy_grin_left_wink": {
        "label": "Joy & Grin -> Happy Left-Eye Wink (Blinking Normal)",
        "target_suffix": "_e_close_02",
        "source_suffix": "_e_close_02_l",
        "description": "Replaces the happy curved-eye close (`e_close_02`, used by Joy & Grin) "
                       "with the native left-eye wink (`e_close_02_l`) across all 21 female face presets. "
                       "Normal blinking (`e_close_01`) is untouched.",
    },
    "joy_grin_right_wink": {
        "label": "Joy & Grin -> Happy Right-Eye Wink (Blinking Normal)",
        "target_suffix": "_e_close_02",
        "source_suffix": "_e_close_02_r",
        "description": "Replaces the happy curved-eye close (`e_close_02`, used by Joy & Grin) "
                       "with the native right-eye wink (`e_close_02_r`) across all 21 female face presets. "
                       "Normal blinking (`e_close_01`) is untouched.",
    },
    "joy_grin_left_scrunch": {
        "label": "Joy & Grin -> Scrunched Left-Eye Wink (>_o)",
        "target_suffix": "_e_close_02",
        "source_suffix": "_e_close_03_l",
        "description": "Replaces `e_close_02` (Joy & Grin) with the playful scrunched left-eye wink (`e_close_03_l`).",
    },
    "joy_grin_right_scrunch": {
        "label": "Joy & Grin -> Scrunched Right-Eye Wink (o_<)",
        "target_suffix": "_e_close_02",
        "source_suffix": "_e_close_03_r",
        "description": "Replaces `e_close_02` (Joy & Grin) with the playful scrunched right-eye wink (`e_close_03_r`).",
    },
    "joy_grin_left_gentle": {
        "label": "Joy & Grin -> Gentle Left-Eye Wink",
        "target_suffix": "_e_close_02",
        "source_suffix": "_e_close_01_l",
        "description": "Replaces `e_close_02` (Joy & Grin) with the gentle relaxed left-eye close (`e_close_01_l`).",
    },
    "sneer_left_wink": {
        "label": "Sneer -> Left-Eye Wink (Leaves Joy/Grin Normal)",
        "target_suffix": "_e_sharp_01",
        "source_suffix": "_e_close_02_l",
        "description": "Replaces `e_sharp_01` (used by Sneer & Doubt) with the happy left-eye wink (`e_close_02_l`).",
    },
}


# =============================================================================
# 1. FACIAL EXPRESSION / WINK MODDING
# =============================================================================


def get_wink_mod_status(game_root: Path = core.DEFAULT_GAME_ROOT) -> dict:
    """Inspect current wink mod state from state.json + bundle verification."""
    state = core.load_state()
    active_preset = state.get("wink_preset")
    is_stock = core.verify_bundle_is_stock(game_root, FEMALE_FACE_BUNDLE)
    if is_stock is True:
        active_preset = None
    return {
        "active_preset": active_preset,
        "is_stock": is_stock,
        "bundle_hash": FEMALE_FACE_BUNDLE,
    }


def apply_wink_preset(
    preset_id: str,
    game_root: Path = core.DEFAULT_GAME_ROOT,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Apply a native one-eye wink preset across all 21 female face presets in bundle 2233962458."""
    if preset_id not in WINK_PRESETS:
        raise KeyError(f"Unknown wink preset '{preset_id}'")
    preset = WINK_PRESETS[preset_id]
    target_suffix = preset["target_suffix"]
    source_suffix = preset["source_suffix"]

    if progress_cb:
        progress_cb("Ensuring immutable backup of facial bundle 2233962458...")
    backup = core.ensure_bundle_backup(game_root, FEMALE_FACE_BUNDLE)

    if progress_cb:
        progress_cb(f"Reading stock facial clips ({source_suffix} -> {target_suffix})...")
    env = UnityPy.load(backup.read_bytes())

    source_blobs: dict[str, bytes] = {}
    target_names: list[str] = []
    for obj in env.objects:
        if obj.type.name != "TextAsset":
            continue
        ta = obj.read()
        name = ta.m_Name
        if not name.startswith("as_f_emo_f"):
            continue
        if name.endswith(source_suffix):
            prefix = name[: -len(source_suffix)]
            raw = ta.m_Script.encode("utf-8", "surrogateescape") if isinstance(ta.m_Script, str) else ta.m_Script
            source_blobs[prefix] = raw
        elif name.endswith(target_suffix):
            target_names.append(name)

    slot_to_blob: dict[str, bytes] = {}
    for tname in sorted(target_names):
        prefix = tname[: -len(target_suffix)]
        if prefix in source_blobs:
            slot_to_blob[tname] = source_blobs[prefix]

    if not slot_to_blob:
        raise RuntimeError(
            f"No matching face preset pairs found for {source_suffix} -> {target_suffix}"
        )

    if progress_cb:
        progress_cb(f"Patching {len(slot_to_blob)} face presets in bundle 2233962458...")

    res = core.apply_bundle_overrides(
        game_root=game_root,
        bundle_hash=FEMALE_FACE_BUNDLE,
        slot_to_blob=slot_to_blob,
        preserve_clip_hash=True,
        force_loop_flag=True,
        progress_cb=progress_cb,
    )

    state = core.load_state()
    state["wink_preset"] = preset_id
    core.save_state(state)

    res["preset_id"] = preset_id
    res["presets_patched"] = len(slot_to_blob)
    return res


def restore_facial_expressions(
    game_root: Path = core.DEFAULT_GAME_ROOT,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Restore bundle 2233962458 to exact stock bytes."""
    res = core.apply_bundle_overrides(
        game_root=game_root,
        bundle_hash=FEMALE_FACE_BUNDLE,
        slot_to_blob={},
        progress_cb=progress_cb,
    )
    state = core.load_state()
    state.pop("wink_preset", None)
    core.save_state(state)
    return res


# =============================================================================
# 2. STOCK EMOTE CATALOG & RUKHANKA CURVE ENGINE
# =============================================================================


def list_all_stock_female_emotes(game_root: Path = core.DEFAULT_GAME_ROOT) -> list[tuple[str, int]]:
    """Return sorted list of (emote_name, bundle_hash) for all in-game emotes across all categories."""
    return [(e["name"], e["bundle_hash"]) for e in core.list_all_ingame_emotes(game_root)]


def _parse_rukhanka_clip(blob: bytes) -> dict:
    """Parse all primary, secondary, and tertiary track groups + keyframes from a Rukhanka clip."""
    hdr = core.parse_ecs_blob_header(blob)

    def read_groups(field_off: int, cnt: int) -> list[dict]:
        rel, _ = struct.unpack_from("<ii", blob, field_off)
        start = field_off + rel
        groups = []
        for gi in range(cnt):
            addr = start + gi * 28
            words = struct.unpack_from("<5I", blob, addr)
            trel, tcnt = struct.unpack_from("<ii", blob, addr + 20)
            tat = addr + 20 + trel
            tracks = []
            for ti in range(tcnt):
                packed, krel, kcnt = struct.unpack_from("<Iii", blob, tat + ti * 12)
                kat = tat + ti * 12 + 4 + krel
                if kcnt > 0:
                    arr = np.frombuffer(blob, dtype="<f4", count=kcnt * 4, offset=kat).reshape(kcnt, 4)
                    # Columns: 0=val, 1=inTan, 2=outTan, 3=time
                    kfs = arr.copy()
                else:
                    kfs = np.zeros((1, 4), dtype=np.float32)
                tracks.append({"packed": packed, "kfs": kfs})
            groups.append({"words": words, "hash": words[:4], "tracks": tracks})
        return groups

    p_cnt = hdr["primary_groups"]
    s_cnt = hdr["secondary_groups"]
    t_cnt = hdr["tertiary_groups"]
    return {
        "duration": float(hdr["duration"]),
        "flags": int(hdr["flags"]),
        "primary": read_groups(52, p_cnt),
        "secondary": read_groups(68, s_cnt),
        "tertiary": read_groups(76, t_cnt),
    }


def _eval_hermite_track(kfs: np.ndarray, sample_times: np.ndarray) -> np.ndarray:
    """Vectorized cubic Hermite evaluation of a Rukhanka keyframe array at `sample_times`."""
    n = len(kfs)
    if n == 0:
        return np.zeros(len(sample_times), dtype=np.float64)
    if n == 1:
        return np.full(len(sample_times), float(kfs[0, 0]), dtype=np.float64)

    kt = kfs[:, 3].astype(np.float64)
    kv = kfs[:, 0].astype(np.float64)
    kin = kfs[:, 1].astype(np.float64)
    kout = kfs[:, 2].astype(np.float64)

    t = np.clip(sample_times.astype(np.float64), kt[0], kt[-1])
    idx = np.searchsorted(kt, t, side="right") - 1
    idx = np.clip(idx, 0, n - 2)

    t0 = kt[idx]
    t1 = kt[idx + 1]
    dt = t1 - t0
    safe_dt = np.where(dt > 1e-8, dt, 1.0)
    s = np.where(dt > 1e-8, (t - t0) / safe_dt, 0.0)
    s2 = s * s
    s3 = s2 * s

    v0 = kv[idx]
    v1 = kv[idx + 1]
    m0 = kout[idx] * dt
    m1 = kin[idx + 1] * dt

    return (
        (2.0 * s3 - 3.0 * s2 + 1.0) * v0
        + (s3 - 2.0 * s2 + s) * m0
        + (-2.0 * s3 + 3.0 * s2) * v1
        + (s3 - s2) * m1
    )


def _sample_clip_on_template(
    clip: dict,
    tpl: dict,
    sample_times: np.ndarray,
) -> dict:
    """
    Sample a parsed Rukhanka clip onto the canonical 242-primary / 12-secondary / 4-tertiary
    template layout at `sample_times`. Returns dense float64 arrays indexed by group & track.
    """
    n_t = len(sample_times)

    # Index clip primary groups by their 4-word hash
    p_by_hash = {g["hash"]: g for g in clip["primary"]}
    p_samples: list[list[np.ndarray]] = []
    for tg in tpl["primary"]:
        h = tg["words"][:4]
        cg = p_by_hash.get(h)
        tr_by_packed = {tr["packed"]: tr["kfs"] for tr in cg["tracks"]} if cg else {}
        g_vals = []
        for ttr in tg["tracks"]:
            kfs = tr_by_packed.get(ttr["packed"])
            if kfs is not None:
                g_vals.append(_eval_hermite_track(kfs, sample_times))
            else:
                g_vals.append(np.full(n_t, float(ttr["rest_val"]), dtype=np.float64))
        p_samples.append(g_vals)

    # Secondary groups (12 groups matched by index/hash)
    s_by_hash = {g["hash"]: g for g in clip["secondary"]}
    s_samples: list[list[np.ndarray]] = []
    for gi, tg in enumerate(tpl["secondary"]):
        cg = s_by_hash.get(tg["words"][:4])
        if cg is None and gi < len(clip["secondary"]):
            cg = clip["secondary"][gi]
        tr_by_packed = {tr["packed"]: tr["kfs"] for tr in cg["tracks"]} if cg else {}
        g_vals = []
        for ttr in tg["tracks"]:
            kfs = tr_by_packed.get(ttr["packed"])
            if kfs is not None:
                g_vals.append(_eval_hermite_track(kfs, sample_times))
            else:
                g_vals.append(np.full(n_t, float(ttr["rest_val"]), dtype=np.float64))
        s_samples.append(g_vals)

    # Tertiary groups (4 groups)
    t_samples: list[list[np.ndarray]] = []
    for gi, tg in enumerate(tpl["tertiary"]):
        cg = clip["tertiary"][gi] if gi < len(clip["tertiary"]) else None
        tr_by_packed = {tr["packed"]: tr["kfs"] for tr in cg["tracks"]} if cg else {}
        g_vals = []
        for ttr in tg["tracks"]:
            kfs = tr_by_packed.get(ttr["packed"])
            if kfs is not None:
                g_vals.append(_eval_hermite_track(kfs, sample_times))
            else:
                g_vals.append(np.full(n_t, float(ttr["rest_val"]), dtype=np.float64))
        t_samples.append(g_vals)

    return {"primary": p_samples, "secondary": s_samples, "tertiary": t_samples}


def _smoothstep(x: np.ndarray) -> np.ndarray:
    c = np.clip(x, 0.0, 1.0)
    return c * c * (3.0 - 2.0 * c)


def _blend_quat_tracks(q_a: np.ndarray, q_b: np.ndarray, w: np.ndarray) -> np.ndarray:
    """Normalized shortest-arc quaternion blend between (N,4) arrays with weights w (N,)."""
    dot = np.sum(q_a * q_b, axis=-1, keepdims=True)
    q_b_aligned = np.where(dot < 0.0, -q_b, q_b)
    ww = w[:, None]
    q = (1.0 - ww) * q_a + ww * q_b_aligned
    norms = np.linalg.norm(q, axis=-1, keepdims=True)
    norms = np.where(norms < 1e-8, 1.0, norms)
    return q / norms


def _normalize_quats_in_sampled(sampled: dict, tpl: dict) -> None:
    """Ensure every 4-track quaternion group (primary rot tracks & secondary Q groups) is unit-length & continuous."""
    # Secondary odd indices (1=RootQ, 3=BodyQ, 5=LeftFootQ, 7=RightFootQ, 9=LeftHandQ, 11=RightHandQ)
    for gi in (1, 3, 5, 7, 9, 11):
        if gi < len(sampled["secondary"]) and len(sampled["secondary"][gi]) == 4:
            q = np.stack(sampled["secondary"][gi], axis=-1)
            q = baker._ensure_quat_continuity(q)
            for c in range(4):
                sampled["secondary"][gi][c] = q[:, c]

    # Primary groups that contain 4-component rotation tracks (packed = (channel << 16) | btype, btype == 1 is Rotation!)
    for gi, tg in enumerate(tpl["primary"]):
        rot_chs: dict[int, int] = {}
        for ti, tr in enumerate(tg["tracks"]):
            btype = tr["packed"] & 0xFFFF
            ch = tr["packed"] >> 16
            if btype == 1:
                rot_chs[ch] = ti
        if len(rot_chs) == 4 and sorted(rot_chs.keys()) == [0, 1, 2, 3]:
            idxs = [rot_chs[c] for c in (0, 1, 2, 3)]
            q = np.stack([sampled["primary"][gi][i] for i in idxs], axis=-1)
            norms = np.linalg.norm(q, axis=-1)
            if float(np.median(norms)) > 0.5 and float(np.median(norms)) < 1.5:
                q = baker._ensure_quat_continuity(q)
                for c_i, i in enumerate(idxs):
                    sampled["primary"][gi][i] = q[:, c_i]


_DEFORMER_CACHE: Optional[dict] = None


def _load_deformer_model() -> Optional[dict]:
    global _DEFORMER_CACHE
    if _DEFORMER_CACHE is not None:
        return _DEFORMER_CACHE
    p = baker.WORKSPACE / "bpsr_rig_deformer.json"
    if not p.is_file():
        return None
    _DEFORMER_CACHE = json.loads(p.read_text(encoding="utf-8"))
    return _DEFORMER_CACHE


def _pack_sampled_to_ecs_blob(
    sampled: dict,
    tpl: dict,
    times: np.ndarray,
    flags: int = 10,
    primary_tol: float = 0.0025,
    hlp_tol: float = 0.005,
    secondary_tol: float = 0.0015,
    compact_aux_bones: bool = True,
) -> bytes:
    """
    Decimate sampled curves back into a valid Rukhanka AnimationClipBlob binary.
    When `compact_aux_bones=True`, we KEEP full animated motion on:
      - all 51 active Humanoid muscle groups,
      - P[91] & P[155] (Hip_J / Pelvis local transform — essential for lower torso & hip tilt!),
      - all 36 `HLP_*` corrective deformation bones (Butt, Hip, UpLeg, Knee, Leg, Arm, Elbow, ForeArm, Shoulder),
    while compacting ONLY the 139 cloth (`bo_*`) and 11 weapon/prop (`ap_*`/`Rot_J_Prop*`) groups to
    their neutral `wait_loop` rest pose (cutting blob size by ~65% so long remixes fit easily inside
    fixed `.pkg` slots with 100% authentic leg, hip, knee, and lower-torso deformation!).
    """
    _normalize_quats_in_sampled(sampled, tpl)

    cats = _load_humanoid_group_categories() if compact_aux_bones else None
    deformer = _load_deformer_model()
    neutral_rest = deformer.get("neutral_rest", {}) if deformer else {}

    hum_groups = (cats["upper_groups"] | cats["lower_groups"] | cats["hip_groups"]) if cats else None
    hlp_groups = (cats["hlp_upper_groups"] | cats["hlp_lower_groups"]) if cats else set()

    duration = float(times[-1]) if len(times) > 0 else 0.0
    t_end = float(times[-1]) if len(times) > 0 else 0.0
    primary_groups = []
    for gi, tg in enumerate(tpl["primary"]):
        tracks_out = []
        keep_full = (hum_groups is None) or (gi in hum_groups)
        keep_hlp = (hum_groups is not None) and (gi in hlp_groups)
        nr_list = neutral_rest.get(str(gi))
        for ti, tr in enumerate(tg["tracks"]):
            if keep_full:
                kfs = baker.decimate_curve(times, sampled["primary"][gi][ti], tolerance=primary_tol)
            elif keep_hlp:
                kfs = baker.decimate_curve(times, sampled["primary"][gi][ti], tolerance=hlp_tol)
            else:
                rv = float(nr_list[ti]) if (nr_list and ti < len(nr_list)) else float(tr["rest_val"])
                kfs = [(rv, 0.0, 0.0, 0.0), (rv, 0.0, 0.0, t_end)]
            tracks_out.append((tr["packed"], kfs))
        primary_groups.append((tg["words"], tracks_out))

    secondary_groups = []
    for gi, tg in enumerate(tpl["secondary"]):
        tracks_out = []
        for ti, tr in enumerate(tg["tracks"]):
            kfs = baker.decimate_curve(times, sampled["secondary"][gi][ti], tolerance=secondary_tol)
            tracks_out.append((tr["packed"], kfs))
        secondary_groups.append((tg["words"], tracks_out))

    tertiary_groups = []
    for gi, tg in enumerate(tpl["tertiary"]):
        tracks_out = []
        for ti, tr in enumerate(tg["tracks"]):
            kfs = baker.decimate_curve(times, sampled["tertiary"][gi][ti], tolerance=primary_tol)
            tracks_out.append((tr["packed"], kfs))
        tertiary_groups.append((tg["words"], tracks_out))

    buf = bytearray(108)
    struct.pack_into("<I", buf, 16, 1)  # allocator = 1
    buf[36:52] = tpl["clip_hash"]
    struct.pack_into("<IIff", buf, 92, int(flags), 0, duration, 0.0)

    h_start = len(buf)
    struct.pack_into("<ii", buf, 60, h_start - 60, tpl["hash_count"])
    buf.extend(tpl["hash_table_bytes"])

    baker._pack_groups_blob(buf, 52, primary_groups)
    baker._pack_groups_blob(buf, 68, secondary_groups)
    baker._pack_groups_blob(buf, 76, tertiary_groups)

    while (len(buf) - 36) % 16 != 0:
        buf.append(0)

    payload_len = len(buf) - 36
    struct.pack_into("<I", buf, 12, payload_len)
    h = 2166136261
    for off in range(36, len(buf), 64):
        h = ((h ^ buf[off]) * 16777619) & 0xFFFFFFFF
    struct.pack_into("<I", buf, 20, h)

    blob = bytes(buf)
    core.parse_ecs_blob_header(blob)
    return blob


def _load_humanoid_group_categories() -> dict:
    """Classify all 242 primary groups into upper/lower muscles, Hip_J (91, 155), and upper/lower HLP_ bones."""
    hmap = json.loads(baker.HUMANOID_MAP_FILE.read_text(encoding="utf-8"))
    upper_groups: set[int] = set()
    lower_groups: set[int] = set()
    hip_groups: set[int] = {91, 155}
    hlp_upper_groups: set[int] = set()
    hlp_lower_groups: set[int] = set()
    # Map muscle_name -> (group_idx, track_channel_idx)
    name_to_loc: dict[str, tuple[int, int]] = {}
    group_tracks: dict[int, list[tuple[int, str]]] = {}

    for m in hmap["muscles"]:
        gi = m["group"]
        if gi in (139, 205, 208):
            continue
        names = [t["muscle_name"] for t in m["tracks"]]
        group_tracks[gi] = [(t["channel_index"], t["muscle_name"]) for t in m["tracks"]]
        for t in m["tracks"]:
            name_to_loc[t["muscle_name"]] = (gi, t["channel_index"])
        if any(
            k in names[0]
            for k in ("Leg", "Foot", "Toes")
        ):
            lower_groups.add(gi)
        else:
            upper_groups.add(gi)

    # Identify all 36 HLP_ corrective deformation bones (from ecs-track-matches.json + multi_property)
    hlp_mirror_pairs: list[tuple[int, int]] = []
    hlp_by_name: dict[str, int] = {}
    matches_path = baker.WORKSPACE / "ecs-track-matches.json"
    matches_by_g = {}
    if matches_path.is_file():
        matches_by_g = {m["group"]: m.get("path") or "" for m in json.loads(matches_path.read_text(encoding="utf-8"))}
    multi_by_g = {m["group"]: m for m in hmap.get("multi_property", [])}

    for gi in range(242):
        if gi in upper_groups or gi in lower_groups or gi in hip_groups:
            continue
        p = matches_by_g.get(gi, "")
        if not p and gi in multi_by_g:
            p = next(iter(multi_by_g[gi]["parts"].values()))["best_path"]
        if p and "HLP_" in p:
            leaf = p.split("/")[-1]
            hlp_by_name[leaf] = gi
            if any(k in leaf for k in ("Butt", "Hip", "UpLeg", "Knee", "Leg")):
                hlp_lower_groups.add(gi)
            else:
                hlp_upper_groups.add(gi)

    for leaf, gi in hlp_by_name.items():
        if "_L_" in leaf:
            other = leaf.replace("_L_", "_R_", 1)
            if other in hlp_by_name:
                hlp_mirror_pairs.append((gi, hlp_by_name[other]))

    # Also build left<->right mirror map for muscles
    mirror_pairs: list[tuple[int, int, int, int, float]] = []
    # Sign flip for center bones on Left-Right & Twist axes
    center_flip: list[tuple[int, int]] = []
    visited: set[str] = set()

    for mname, (gi, ch) in name_to_loc.items():
        if mname in visited:
            continue
        if mname.startswith("Left "):
            other = "Right " + mname[5:]
            if other in name_to_loc:
                ogi, och = name_to_loc[other]
                mirror_pairs.append((gi, ch, ogi, och, 1.0))
                visited.add(mname)
                visited.add(other)
        elif mname.startswith("Right "):
            other = "Left " + mname[6:]
            if other in name_to_loc:
                ogi, och = name_to_loc[other]
                mirror_pairs.append((gi, ch, ogi, och, 1.0))
                visited.add(mname)
                visited.add(other)
        else:
            # Center spine/chest/neck/head: flip Left-Right and Twist Left-Right
            if "Left-Right" in mname:
                center_flip.append((gi, ch))
            visited.add(mname)

    return {
        "upper_groups": upper_groups,
        "lower_groups": lower_groups,
        "hip_groups": hip_groups,
        "hlp_upper_groups": hlp_upper_groups,
        "hlp_lower_groups": hlp_lower_groups,
        "hlp_mirror_pairs": hlp_mirror_pairs,
        "mirror_pairs": mirror_pairs,
        "center_flip": center_flip,
    }


def _recompute_procedural_hip_and_hlp(sampled: dict, tpl: dict) -> None:
    """
    Recompute P[91]/P[155] (Hip_J) and all 36 HLP_ bones procedurally from the clip's
    Humanoid muscles + Secondary BodyT/BodyQ using `bpsr_rig_deformer.json`.
    Used after mirroring (or upper/lower blending) so Hip_J and all HLP_ bones stay
    100% consistent with the final mirrored/blended muscles!
    """
    model = _load_deformer_model()
    if not model:
        return

    hmap = json.loads(baker.HUMANOID_MAP_FILE.read_text(encoding="utf-8"))
    # Build lookup muscle_name -> (gi, ti)
    loc: dict[str, tuple[int, int]] = {}
    for m in hmap["muscles"]:
        gi = m["group"]
        if gi in (139, 205, 208):
            continue
        for t in m["tracks"]:
            ch = t["channel_index"]
            for ti, tr in enumerate(tpl["primary"][gi]["tracks"]):
                if (tr["packed"] & 0xFFFF) == 3 and (tr["packed"] >> 16) == ch:
                    loc[t["muscle_name"]] = (gi, ti)
                    break

    mus_names = model["muscle_names"]
    n_t = len(sampled["secondary"][2][0])
    M = np.zeros((n_t, len(mus_names)), dtype=np.float64)
    for i, nm in enumerate(mus_names):
        if nm in loc:
            gi, ti = loc[nm]
            M[:, i] = sampled["primary"][gi][ti]

    # 1. Recompute P[91] & P[155] (Hip_J) from BodyT, BodyQ + muscle residual
    body_t = np.stack(sampled["secondary"][2], axis=-1).astype(np.float64)
    body_q = np.stack(sampled["secondary"][3], axis=-1).astype(np.float64)
    bn = np.linalg.norm(body_q, axis=-1, keepdims=True)
    body_q = body_q / np.where(bn < 1e-8, 1.0, bn)

    Phi_lin = np.concatenate([np.ones((n_t, 1)), M], axis=1)
    W_dp = np.asarray(model["hip_dp_W"], dtype=np.float64)
    W_dr = np.asarray(model["hip_dr_W"], dtype=np.float64)

    dp_local = Phi_lin @ W_dp
    # Rotate dp_local from BodyQ space to world space
    t_cross = 2.0 * np.cross(body_q[:, :3], dp_local)
    dp_world = dp_local + body_q[:, 3:4] * t_cross + np.cross(body_q[:, :3], t_cross)
    world_hip = body_t * baker.BPSR_HUMAN_SCALE + dp_world
    hip_t = np.stack([world_hip[:, 0], -world_hip[:, 2], world_hip[:, 1] - 1.075], axis=-1)

    dr_vec = np.clip(Phi_lin @ W_dr, -0.45, 0.45)
    w_res = np.sqrt(np.clip(1.0 - np.sum(dr_vec ** 2, axis=-1, keepdims=True), 0.0, 1.0))
    q_res = np.concatenate([dr_vec, w_res], axis=-1)
    q_root_inv = baker._qconj(baker.BPSR_ROOT_ROT)
    q_rhs = baker._qmul(baker.BPSR_ROOT_ROT, baker.BPSR_HIP_ROT_REST)
    base_q = baker._qmul(baker._qmul(q_root_inv, body_q), q_rhs)
    hip_q = baker._ensure_quat_continuity(baker._qmul(base_q, q_res))

    for gi in (91, 155):
        for c in range(3):
            sampled["primary"][gi][c] = hip_t[:, c]
        for c in range(4):
            sampled["primary"][gi][3 + c] = hip_q[:, c]

    # 2. Recompute all 36 HLP_ bones from per-limb muscles
    for gi_str, info in model["hlp_groups"].items():
        gi = int(gi_str)
        idxs = info["muscle_idxs"]
        W = np.asarray(info["W"], dtype=np.float64)
        Xl = np.clip(M[:, idxs], -1.5, 1.5)
        cols = [np.ones((n_t, 1)), Xl, Xl ** 2]
        if info.get("use_interactions") and Xl.shape[1] <= 5:
            for a in range(Xl.shape[1]):
                for b in range(a + 1, Xl.shape[1]):
                    cols.append((Xl[:, a] * Xl[:, b])[:, None])
        Phi = np.concatenate(cols, axis=1)
        pred = Phi @ W
        n_tr = len(tpl["primary"][gi]["tracks"])
        if pred.shape[1] >= 4:
            pred[:, :4] = baker._ensure_quat_continuity(pred[:, :4])
        if pred.shape[1] >= 7:
            # Clamp slide scales cleanly to safe positive range
            pred[:, 4:7] = np.clip(pred[:, 4:7], 0.15, 1.5)
        for ti in range(min(n_tr, pred.shape[1])):
            sampled["primary"][gi][ti] = pred[:, ti]


def _apply_mirror_inplace(sampled: dict, tpl: dict, cats: dict) -> None:
    """Mirror a sampled clip left <-> right across humanoid muscles, secondary IK/Body tracks, Hip_J, and HLP_ bones."""
    # Helper to find track index in primary group by channel_index (packed = (ch << 16) | btype, btype == 3 for muscles!)
    def find_ti(gi: int, ch: int) -> Optional[int]:
        for ti, tr in enumerate(tpl["primary"][gi]["tracks"]):
            if (tr["packed"] & 0xFFFF) == 3 and (tr["packed"] >> 16) == ch:
                return ti
        return None

    # 1. Swap Left <-> Right muscles
    for gi1, ch1, gi2, ch2, sign in cats["mirror_pairs"]:
        ti1, ti2 = find_ti(gi1, ch1), find_ti(gi2, ch2)
        if ti1 is not None and ti2 is not None:
            a = sampled["primary"][gi1][ti1].copy()
            b = sampled["primary"][gi2][ti2].copy()
            sampled["primary"][gi1][ti1] = b * sign
            sampled["primary"][gi2][ti2] = a * sign

    # 2. Flip center Left-Right / Twist muscles
    for gi, ch in cats["center_flip"]:
        ti = find_ti(gi, ch)
        if ti is not None:
            sampled["primary"][gi][ti] = -sampled["primary"][gi][ti]

    # 3. Mirror Secondary tracks:
    #    - BodyT (idx 2): flip X
    #    - BodyQ (idx 3): mirror across YZ plane -> flip Y, Z (keep X, W)
    #    - LeftFootT (4) <-> RightFootT (6), flip X
    #    - LeftFootQ (5) <-> RightFootQ (7), flip Y, Z
    #    - LeftHandT (8) <-> RightHandT (10), flip X
    #    - LeftHandQ (9) <-> RightHandQ (11), flip Y, Z
    sec = sampled["secondary"]
    sec[2][0] = -sec[2][0]  # BodyT.x
    sec[3][1] = -sec[3][1]  # BodyQ.y
    sec[3][2] = -sec[3][2]  # BodyQ.z

    for l_idx, r_idx in ((4, 6), (8, 10)):
        lt = [c.copy() for c in sec[l_idx]]
        rt = [c.copy() for c in sec[r_idx]]
        sec[l_idx] = [-rt[0], rt[1], rt[2]]
        sec[r_idx] = [-lt[0], lt[1], lt[2]]

    for l_idx, r_idx in ((5, 7), (9, 11)):
        lq = [c.copy() for c in sec[l_idx]]
        rq = [c.copy() for c in sec[r_idx]]
        sec[l_idx] = [rq[0], -rq[1], -rq[2], rq[3]]
        sec[r_idx] = [lq[0], -lq[1], -lq[2], lq[3]]

    # 4. Recompute Hip_J (P[91]/P[155]) and all 36 HLP_ bones so they match the mirrored pose 100%!
    _recompute_procedural_hip_and_hlp(sampled, tpl)


# =============================================================================
# 3. HIGH-LEVEL REMIX OPERATIONS
# =============================================================================


def build_medley_emote(
    segments: list[dict],
    game_root: Path = core.DEFAULT_GAME_ROOT,
    crossfade_sec: float = 0.35,
    loop_seamless: bool = True,
    fps: float = 30.0,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> bytes:
    """
    Stitch 1..N stock emotes into a single seamless looping AnimationClipBlob!
    Each item in `segments`:
        {
            "emote": "as_f_base_emo_idoldance_loop",
            "bundle_hash": 496968637,
            "speed": 1.0,        # optional (default 1.0)
            "mirror": False,     # optional (default False)
            "repeats": 1,        # optional (default 1)
            "trim_start": 0.0,   # optional
            "trim_end": None,    # optional
        }
    """
    if not segments:
        raise ValueError("Medley requires at least 1 segment")

    if progress_cb:
        progress_cb("Loading stock Rukhanka template...")
    tpl_blob = baker.load_stock_template_blob(game_root)
    tpl = baker._parse_template_structure(tpl_blob)
    cats = _load_humanoid_group_categories()

    sampled_segs: list[dict] = []
    for idx, seg in enumerate(segments):
        ename = seg["emote"]
        bhash = int(seg["bundle_hash"])
        speed = max(0.25, min(3.0, float(seg.get("speed", 1.0))))
        mirror = bool(seg.get("mirror", False))
        repeats = max(1, int(seg.get("repeats", 1)))

        if progress_cb:
            progress_cb(f"Sampling segment {idx + 1}/{len(segments)}: {ename}...")
        raw = core.extract_stock_emote_blob(game_root, bhash, ename)
        clip = _parse_rukhanka_clip(raw)
        t0 = max(0.0, float(seg.get("trim_start", 0.0)))
        t1 = clip["duration"] if seg.get("trim_end") is None else min(clip["duration"], float(seg["trim_end"]))
        if t1 <= t0 + 0.05:
            t1 = clip["duration"]
            t0 = 0.0
        seg_dur = (t1 - t0) / speed
        n_frames = max(6, int(round(seg_dur * fps)) + 1)
        src_times = np.linspace(t0, t1, n_frames)

        s = _sample_clip_on_template(clip, tpl, src_times)
        if mirror:
            _apply_mirror_inplace(s, tpl, cats)

        for _ in range(repeats):
            sampled_segs.append(s)

    # Concatenate with smooth crossfade overlaps
    cf_frames = max(2, int(round(crossfade_sec * fps)))

    def concat_track(arrs: list[np.ndarray], is_quat_group: bool = False) -> np.ndarray:
        if len(arrs) == 1:
            return arrs[0].copy()
        out = arrs[0].copy()
        for nxt in arrs[1:]:
            ov = min(cf_frames, len(out) // 3, len(nxt) // 3)
            if ov >= 2:
                w = _smoothstep(np.linspace(0.0, 1.0, ov))
                if is_quat_group:
                    blended = _blend_quat_tracks(out[-ov:], nxt[:ov], w)
                else:
                    blended = (1.0 - w) * out[-ov:] + w * nxt[:ov]
                out = np.concatenate([out[:-ov], blended, nxt[ov:]], axis=0)
            else:
                out = np.concatenate([out, nxt], axis=0)
        return out

    # Identify primary groups with 4-channel rotation tracks (btype == 1, channels 0..3) so we use shortest-arc quat blending!
    primary_quat_spans: dict[int, list[int]] = {}
    for gi, tg in enumerate(tpl["primary"]):
        rot_chs = {}
        for ti, tr in enumerate(tg["tracks"]):
            if (tr["packed"] & 0xFFFF) == 1:
                rot_chs[tr["packed"] >> 16] = ti
        if len(rot_chs) == 4 and sorted(rot_chs.keys()) == [0, 1, 2, 3]:
            primary_quat_spans[gi] = [rot_chs[c] for c in (0, 1, 2, 3)]

    def stitch_section(sec_key: str, quat_spans: dict[int, list[int]]) -> list[list[np.ndarray]]:
        n_groups = len(tpl[sec_key])
        out_sec = []
        for gi in range(n_groups):
            n_tr = len(tpl[sec_key][gi]["tracks"])
            q_idxs = quat_spans.get(gi)
            if q_idxs is not None:
                # Blend non-quat tracks linearly and quat tracks via shortest-arc quaternion blend!
                q_arrs = [np.stack([seg[sec_key][gi][c] for c in q_idxs], axis=-1) for seg in sampled_segs]
                merged_q = concat_track(q_arrs, is_quat_group=True)
                q_pos = {ti: ci for ci, ti in enumerate(q_idxs)}
                out_g = []
                for ti in range(n_tr):
                    if ti in q_pos:
                        out_g.append(merged_q[:, q_pos[ti]])
                    else:
                        t_arrs = [seg[sec_key][gi][ti] for seg in sampled_segs]
                        out_g.append(concat_track(t_arrs, is_quat_group=False))
                out_sec.append(out_g)
            else:
                out_g = []
                for ti in range(n_tr):
                    t_arrs = [seg[sec_key][gi][ti] for seg in sampled_segs]
                    out_g.append(concat_track(t_arrs, is_quat_group=False))
                out_sec.append(out_g)
        return out_sec

    if progress_cb:
        progress_cb("Cross-fading segments & sealing loop seam...")

    sec_quat_spans = {gi: [0, 1, 2, 3] for gi in (1, 3, 5, 7, 9, 11)}
    merged = {
        "primary": stitch_section("primary", primary_quat_spans),
        "secondary": stitch_section("secondary", sec_quat_spans),
        "tertiary": stitch_section("tertiary", {}),
    }

    # Seamless loop closure: blend the last `cf_frames` smoothly back into frame 0 (using shortest-arc quat blending!)
    total_frames = len(merged["secondary"][2][0])
    if loop_seamless and total_frames > cf_frames * 3:
        w = _smoothstep(np.linspace(0.0, 1.0, cf_frames))
        span_by_sec = {"primary": primary_quat_spans, "secondary": sec_quat_spans, "tertiary": {}}
        for sec_key in ("primary", "secondary", "tertiary"):
            q_spans = span_by_sec[sec_key]
            for gi in range(len(merged[sec_key])):
                q_idxs = q_spans.get(gi)
                q_set = set(q_idxs) if q_idxs else set()
                if q_idxs is not None:
                    q_tail = np.stack([merged[sec_key][gi][c][-cf_frames:] for c in q_idxs], axis=-1)
                    q_head = np.repeat(
                        np.array([[merged[sec_key][gi][c][0] for c in q_idxs]]),
                        cf_frames,
                        axis=0,
                    )
                    q_fix = _blend_quat_tracks(q_tail, q_head, w)
                    for ci, c in enumerate(q_idxs):
                        merged[sec_key][gi][c][-cf_frames:] = q_fix[:, ci]
                for ti in range(len(merged[sec_key][gi])):
                    if ti in q_set:
                        continue
                    arr = merged[sec_key][gi][ti]
                    arr[-cf_frames:] = (1.0 - w) * arr[-cf_frames:] + w * arr[0]

    out_times = np.arange(total_frames, dtype=np.float64) / fps
    if progress_cb:
        progress_cb(f"Packing Rukhanka ECS blob ({out_times[-1]:.2f}s)...")
    return _pack_sampled_to_ecs_blob(merged, tpl, out_times, flags=10)


def build_upper_lower_blend(
    upper_emote: str,
    upper_bundle: int,
    lower_emote: str,
    lower_bundle: int,
    game_root: Path = core.DEFAULT_GAME_ROOT,
    speed: float = 1.0,
    mirror: bool = False,
    fps: float = 30.0,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> bytes:
    """
    Combine the UPPER BODY (spine, chest, neck, head, shoulders, arms, hands, fingers) of `upper_emote`
    with the LOWER BODY (hips, legs, knees, feet, toes, hip bounce/sway) of `lower_emote`!
    The shorter clip is smoothly time-stretched/looped to match the longer clip's duration.
    """
    if progress_cb:
        progress_cb("Loading stock Rukhanka template & humanoid mask...")
    tpl_blob = baker.load_stock_template_blob(game_root)
    tpl = baker._parse_template_structure(tpl_blob)
    cats = _load_humanoid_group_categories()

    if progress_cb:
        progress_cb(f"Extracting upper={upper_emote} and lower={lower_emote}...")
    up_clip = _parse_rukhanka_clip(core.extract_stock_emote_blob(game_root, upper_bundle, upper_emote))
    lo_clip = _parse_rukhanka_clip(core.extract_stock_emote_blob(game_root, lower_bundle, lower_emote))

    # Match duration to the longer clip (minimum 1.5s)
    target_dur = max(up_clip["duration"], lo_clip["duration"], 1.0) / max(0.25, min(3.0, speed))
    n_frames = max(12, int(round(target_dur * fps)) + 1)
    out_times = np.linspace(0.0, target_dur, n_frames)

    # Time-map each clip across the target timeline (loop cleanly if one is ~2x shorter)
    def map_times(clip_dur: float) -> np.ndarray:
        if clip_dur <= 1e-4:
            return np.zeros(n_frames, dtype=np.float64)
        ratio = max(1, int(round((target_dur * speed) / clip_dur)))
        phase = (np.linspace(0.0, ratio, n_frames) % 1.0) * clip_dur
        phase[-1] = clip_dur if ratio == 1 else phase[0]
        return phase

    if progress_cb:
        progress_cb("Blending upper-body muscles & hand IK with lower-body footwork...")
    s_up = _sample_clip_on_template(up_clip, tpl, map_times(up_clip["duration"]))
    s_lo = _sample_clip_on_template(lo_clip, tpl, map_times(lo_clip["duration"]))

    # Start from lower body as base (keeps exact stock lower muscles, Hip_J P[91]/P[155], lower HLP_ bones, BodyT/Q, Foot IK!)
    # Overwrite upper-body muscle groups, exact stock upper-body HLP_ bones, and hand IK from upper emote!
    blended = {
        "primary": [[arr.copy() for arr in g] for g in s_lo["primary"]],
        "secondary": [[arr.copy() for arr in g] for g in s_lo["secondary"]],
        "tertiary": [[arr.copy() for arr in g] for g in s_lo["tertiary"]],
    }

    for gi in (cats["upper_groups"] | cats["hlp_upper_groups"]):
        blended["primary"][gi] = [arr.copy() for arr in s_up["primary"][gi]]

    # Hand IK goals (secondary 8=LeftHandT, 9=LeftHandQ, 10=RightHandT, 11=RightHandQ) come from upper emote
    for si in (8, 9, 10, 11):
        blended["secondary"][si] = [arr.copy() for arr in s_up["secondary"][si]]

    # Smooth any seam when a shorter non-looping upper emote repeats multiple times over the longer lower emote
    up_ratio = max(1, int(round((target_dur * speed) / max(up_clip["duration"], 1e-4))))
    if up_ratio > 1 and n_frames > 24:
        cf = max(3, min(10, int(round(0.22 * fps))))
        # Identify quat groups in upper_groups | hlp_upper_groups
        up_quat_spans: dict[int, list[int]] = {}
        for gi in (cats["upper_groups"] | cats["hlp_upper_groups"]):
            rot_chs = {}
            for ti, tr in enumerate(tpl["primary"][gi]["tracks"]):
                if (tr["packed"] & 0xFFFF) == 1:
                    rot_chs[tr["packed"] >> 16] = ti
            if len(rot_chs) == 4 and sorted(rot_chs.keys()) == [0, 1, 2, 3]:
                up_quat_spans[gi] = [rot_chs[c] for c in (0, 1, 2, 3)]
        for k in range(1, up_ratio + 1):
            seam = int(round(k * (n_frames - 1) / up_ratio))
            s0 = max(0, seam - cf)
            s1 = min(n_frames - 1, seam + cf)
            if s1 <= s0 + 1:
                continue
            w = _smoothstep(np.linspace(0.0, 1.0, s1 - s0 + 1))
            for gi in (cats["upper_groups"] | cats["hlp_upper_groups"]):
                q_idxs = up_quat_spans.get(gi)
                q_set = set(q_idxs) if q_idxs else set()
                if q_idxs is not None:
                    qa = np.repeat(np.array([[blended["primary"][gi][c][s0] for c in q_idxs]]), len(w), axis=0)
                    qb = np.repeat(np.array([[blended["primary"][gi][c][s1] for c in q_idxs]]), len(w), axis=0)
                    qfix = _blend_quat_tracks(qa, qb, w)
                    for ci, c in enumerate(q_idxs):
                        blended["primary"][gi][c][s0 : s1 + 1] = qfix[:, ci]
                for ti in range(len(blended["primary"][gi])):
                    if ti in q_set:
                        continue
                    arr = blended["primary"][gi][ti]
                    arr[s0 : s1 + 1] = (1.0 - w) * arr[s0] + w * arr[s1]
            for si in (8, 10):
                for ti in range(len(blended["secondary"][si])):
                    arr = blended["secondary"][si][ti]
                    arr[s0 : s1 + 1] = (1.0 - w) * arr[s0] + w * arr[s1]
            for si in (9, 11):
                qa = np.repeat(np.array([[blended["secondary"][si][c][s0] for c in range(4)]]), len(w), axis=0)
                qb = np.repeat(np.array([[blended["secondary"][si][c][s1] for c in range(4)]]), len(w), axis=0)
                qfix = _blend_quat_tracks(qa, qb, w)
                for c in range(4):
                    blended["secondary"][si][c][s0 : s1 + 1] = qfix[:, c]

    if mirror:
        _apply_mirror_inplace(blended, tpl, cats)
    # Note: When NOT mirrored, we intentionally KEEP the exact stock `hlp_upper_groups` from `upper_emote`
    # and the exact stock `Hip_J` + `hlp_lower_groups` from `lower_emote` (0.000 error vs regression!).

    if progress_cb:
        progress_cb(f"Packing blended Rukhanka ECS blob ({target_dur:.2f}s)...")
    return _pack_sampled_to_ecs_blob(blended, tpl, out_times, flags=10)


def build_compact_stock_emote(
    emote: str,
    bundle_hash: int,
    speed: float = 1.0,
    mirror: bool = False,
    game_root: Path = core.DEFAULT_GAME_ROOT,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> bytes:
    """
    Repack a single native stock emote with full Humanoid + Hip_J + 36 HLP_ + IK fidelity and
    compacted cloth/prop bones so even huge 8-second stock dances (like `idoldance_loop`)
    shrink from ~1.6 MB down to ~410 KB and fit easily into any fixed `.pkg` slot!
    """
    return build_medley_emote(
        [{"emote": emote, "bundle_hash": bundle_hash, "speed": speed, "mirror": mirror}],
        game_root=game_root,
        crossfade_sec=0.0,
        loop_seamless=False,
        progress_cb=progress_cb,
    )


def build_freeze_pose_emote(
    emote: str,
    bundle_hash: int,
    pose_fraction: float = 0.5,
    duration: float = 4.0,
    mirror: bool = False,
    game_root: Path = core.DEFAULT_GAME_ROOT,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> bytes:
    """
    Freeze a single frame of any stock emote (`pose_fraction` in 0.0..1.0) into a clean
    looping pose clip (with subtle chest breathing motion) for screenshots & social poses!
    """
    tpl_blob = baker.load_stock_template_blob(game_root)
    tpl = baker._parse_template_structure(tpl_blob)
    cats = _load_humanoid_group_categories()

    clip = _parse_rukhanka_clip(core.extract_stock_emote_blob(game_root, bundle_hash, emote))
    t_pick = float(np.clip(pose_fraction, 0.0, 1.0)) * clip["duration"]
    n_frames = 31
    out_times = np.linspace(0.0, duration, n_frames)
    s = _sample_clip_on_template(clip, tpl, np.full(n_frames, t_pick, dtype=np.float64))

    # Add gentle breathing on Chest Front-Back (group 140, channel 2) and Spine Front-Back (group 152, channel 2)
    breath = 0.035 * np.sin(2.0 * math.pi * out_times / duration)
    for gi in (140, 152):
        for ti, tr in enumerate(tpl["primary"][gi]["tracks"]):
            if (tr["packed"] & 0xFFFF) == 3 and (tr["packed"] >> 16) == 2:
                s["primary"][gi][ti] = s["primary"][gi][ti] + breath

    if mirror:
        _apply_mirror_inplace(s, tpl, cats)

    return _pack_sampled_to_ecs_blob(s, tpl, out_times, flags=10)
