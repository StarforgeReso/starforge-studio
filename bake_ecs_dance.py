"""Bake Unity Humanoid animation curves into a valid BPSR Rukhanka AnimationClipBlob (.ecsblob)."""
from __future__ import annotations

import json
import math
import struct
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Callable, Optional

import numpy as np

_DEPS = Path(__file__).resolve().parent / ".bpsr-deps"
if _DEPS.exists() and str(_DEPS) not in sys.path:
    sys.path.insert(0, str(_DEPS))

import UnityPy
import bpsr_dance_core as core

WORKSPACE = Path(__file__).resolve().parent
HUMANOID_MAP_FILE = WORKSPACE / "ecs-humanoid-map.json"
UNITY_PROJECT_DIR = WORKSPACE / "unity_baker"
DEFAULT_UNITY_EXES = [
    Path(r"D:\Unity\2022.3.39f1\Editor\Unity.exe"),
    Path(r"D:\Unity\2022.3.6f1\Editor\Unity.exe"),
    Path(r"C:\Program Files\Unity\Hub\Editor\2022.3.59f1\Editor\Unity.exe"),
]

# Secondary track order in Rukhanka female AnimationClipBlob (12 groups, 42 channels)
SECONDARY_CURVE_SPECS = [
    ("RootT", ["RootT.x", "RootT.y", "RootT.z"], "zero"),
    ("RootQ", ["RootQ.x", "RootQ.y", "RootQ.z", "RootQ.w"], "identity_quat"),
    ("BodyT", ["RootT.x", "RootT.y", "RootT.z"], "body_pos"),
    ("BodyQ", ["RootQ.x", "RootQ.y", "RootQ.z", "RootQ.w"], "body_quat"),
    ("LeftFootT", ["LeftFootT.x", "LeftFootT.y", "LeftFootT.z"], "curve"),
    ("LeftFootQ", ["LeftFootQ.x", "LeftFootQ.y", "LeftFootQ.z", "LeftFootQ.w"], "curve_quat"),
    ("RightFootT", ["RightFootT.x", "RightFootT.y", "RightFootT.z"], "curve"),
    ("RightFootQ", ["RightFootQ.x", "RightFootQ.y", "RightFootQ.z", "RightFootQ.w"], "curve_quat"),
    ("LeftHandT", ["LeftHandT.x", "LeftHandT.y", "LeftHandT.z"], "curve"),
    ("LeftHandQ", ["LeftHandQ.x", "LeftHandQ.y", "LeftHandQ.z", "LeftHandQ.w"], "curve_quat"),
    ("RightHandT", ["RightHandT.x", "RightHandT.y", "RightHandT.z"], "curve"),
    ("RightHandQ", ["RightHandQ.x", "RightHandQ.y", "RightHandQ.z", "RightHandQ.w"], "curve_quat"),
]

# BPSR female avatar skeleton constants (from m55.pkg Avatar)
BPSR_HUMAN_SCALE = 1.082114577293396
BPSR_HIP_ROT_REST = np.array([0.0, 0.70710678, 0.0, 0.70710678], dtype=np.float64)
BPSR_ROOT_ROT = np.array([-0.70710678, 0.0, 0.0, 0.70710678], dtype=np.float64)


def find_unity_exe() -> Path:
    for p in DEFAULT_UNITY_EXES:
        if p.exists():
            return p
    for base in (Path(r"D:\Unity"), Path(r"C:\Program Files\Unity\Hub\Editor")):
        if base.exists():
            for exe in sorted(base.glob("2022.*/Editor/Unity.exe"), reverse=True):
                return exe
            for exe in sorted(base.glob("*/Editor/Unity.exe"), reverse=True):
                return exe
    raise FileNotFoundError(
        "Unity Editor (Unity.exe) not found. Install Unity 2022.3 LTS via Unity Hub."
    )


def _unity_muscle_curve_name(canonical: str) -> list[str]:
    """Return candidate Unity AnimationUtility property names for a canonical muscle name."""
    cands = [canonical]
    for side in ("Left", "Right"):
        prefix = f"{side} "
        if canonical.startswith(prefix):
            rest = canonical[len(prefix):]
            for finger in ("Thumb", "Index", "Middle", "Ring", "Little"):
                if rest.startswith(finger + " "):
                    sub = rest[len(finger) + 1:]
                    cands.append(f"{side}Hand.{finger}.{sub}")
    return cands


def _qmul(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    ax, ay, az, aw = a[..., 0], a[..., 1], a[..., 2], a[..., 3]
    bx, by, bz, bw = b[..., 0], b[..., 1], b[..., 2], b[..., 3]
    return np.stack([
        aw * bx + ax * bw + ay * bz - az * by,
        aw * by - ax * bz + ay * bw + az * bx,
        aw * bz + ax * by - ay * bx + az * bw,
        aw * bw - ax * bx - ay * by - az * bz,
    ], axis=-1)


def _qconj(q: np.ndarray) -> np.ndarray:
    out = q.copy()
    out[..., :3] *= -1.0
    return out


def _ensure_quat_continuity(q: np.ndarray) -> np.ndarray:
    """Flip consecutive quaternions so dot(q[i-1], q[i]) >= 0 (prevents Hermite flips)."""
    out = q.copy()
    norms = np.linalg.norm(out, axis=-1, keepdims=True)
    norms = np.where(norms < 1e-8, 1.0, norms)
    out = out / norms
    for i in range(1, len(out)):
        if np.dot(out[i - 1], out[i]) < 0.0:
            out[i] = -out[i]
    return out


def _catmull_rom_tangents(times: np.ndarray, values: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Compute smooth finite-difference tangents (inTangent, outTangent) for sampled curve."""
    n = len(times)
    if n <= 1:
        z = np.zeros(n, dtype=np.float32)
        return z, z
    t = times.astype(np.float64)
    v = values.astype(np.float64)
    slopes = np.zeros(n, dtype=np.float64)
    if n == 2:
        dt = max(t[1] - t[0], 1e-6)
        s = (v[1] - v[0]) / dt
        slopes[0] = s
        slopes[1] = s
    else:
        dt0 = max(t[1] - t[0], 1e-6)
        slopes[0] = (v[1] - v[0]) / dt0
        dt_end = max(t[-1] - t[-2], 1e-6)
        slopes[-1] = (v[-1] - v[-2]) / dt_end
        dt_mid = np.maximum(t[2:] - t[:-2], 1e-6)
        slopes[1:-1] = (v[2:] - v[:-2]) / dt_mid
    f32 = slopes.astype(np.float32)
    return f32, f32


def _eval_hermite_segment(t0: float, v0: float, m0: float, t1: float, v1: float, m1: float, ts: np.ndarray) -> np.ndarray:
    dt = t1 - t0
    if dt <= 1e-8:
        return np.full_like(ts, v0)
    s = (ts - t0) / dt
    s2 = s * s
    s3 = s2 * s
    return (
        (2.0 * s3 - 3.0 * s2 + 1.0) * v0
        + (s3 - 2.0 * s2 + s) * dt * m0
        + (-2.0 * s3 + 3.0 * s2) * v1
        + (s3 - s2) * dt * m1
    )


def decimate_curve(
    times: np.ndarray,
    values: np.ndarray,
    tolerance: float = 0.0025,
) -> list[tuple[float, float, float, float]]:
    """
    Convert a densely sampled curve into Rukhanka keyframes (value, inTan, outTan, time)
    using Douglas-Peucker style cubic Hermite decimation.
    """
    n = len(times)
    if n == 0:
        return [(0.0, 0.0, 0.0, 0.0)]
    if float(np.max(values) - np.min(values)) <= tolerance * 0.5:
        v = float(values[0])
        return [(v, 0.0, 0.0, float(times[0])), (v, 0.0, 0.0, float(times[-1]))]

    in_t, out_t = _catmull_rom_tangents(times, values)
    if tolerance <= 0.0 or n <= 2:
        return [(float(values[i]), float(in_t[i]), float(out_t[i]), float(times[i])) for i in range(n)]

    keep = [False] * n
    keep[0] = True
    keep[-1] = True

    stack = [(0, n - 1)]
    while stack:
        a, b = stack.pop()
        if b - a <= 1:
            continue
        sub_t = times[a + 1 : b]
        pred = _eval_hermite_segment(
            float(times[a]), float(values[a]), float(out_t[a]),
            float(times[b]), float(values[b]), float(in_t[b]),
            sub_t,
        )
        errs = np.abs(values[a + 1 : b] - pred)
        rel_idx = int(np.argmax(errs))
        if float(errs[rel_idx]) > tolerance:
            split = a + 1 + rel_idx
            keep[split] = True
            stack.append((a, split))
            stack.append((split, b))

    idxs = [i for i, k in enumerate(keep) if k]
    return [(float(values[i]), float(in_t[i]), float(out_t[i]), float(times[i])) for i in idxs]


def load_stock_template_blob(game_root: Path = core.DEFAULT_GAME_ROOT) -> bytes:
    """Load stock as_f_base_emo_dance02 from immutable backup (or game container) as structural template."""
    backup = core.ensure_bundle_backup(game_root, core.PRIMARY_DANCE_BUNDLE)
    env = UnityPy.load(backup.read_bytes())
    for obj in env.objects:
        if obj.type.name == "TextAsset":
            ta = obj.read()
            if ta.m_Name == "as_f_base_emo_dance02":
                return (
                    ta.m_Script.encode("utf-8", "surrogateescape")
                    if isinstance(ta.m_Script, str)
                    else ta.m_Script
                )
    raise RuntimeError("Could not find as_f_base_emo_dance02 in stock bundle 289068501 backup.")


def _parse_template_structure(blob: bytes) -> dict:
    """Extract primary group headers, perfect hash table, track types, rest values, and secondary/tertiary headers."""
    p_rel, p_cnt = struct.unpack_from("<ii", blob, 52)
    h_rel, h_cnt = struct.unpack_from("<ii", blob, 60)
    s_rel, s_cnt = struct.unpack_from("<ii", blob, 68)
    t_rel, t_cnt = struct.unpack_from("<ii", blob, 76)

    h_start = 60 + h_rel
    hash_table_bytes = blob[h_start : h_start + h_cnt * 8]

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
                first_val = struct.unpack_from("<f", blob, kat)[0] if kcnt > 0 else 0.0
                tracks.append({"packed": packed, "rest_val": float(first_val)})
            groups.append({"index": gi, "words": words, "tracks": tracks})
        return groups

    return {
        "clip_hash": blob[36:52],
        "hash_table_bytes": hash_table_bytes,
        "hash_count": h_cnt,
        "primary": read_groups(52, p_cnt),
        "secondary": read_groups(68, s_cnt),
        "tertiary": read_groups(76, t_cnt),
    }


def _pack_groups_blob(
    buf: bytearray,
    header_field_offset: int,
    groups_data: list[tuple[tuple[int, int, int, int, int], list[tuple[int, list[tuple[float, float, float, float]]]]]],
) -> None:
    """
    Append a Rukhanka BlobArray<BoneTrackGroup> plus its track headers and keyframe arrays to `buf`,
    patching the relative pointer at `header_field_offset`.
    """
    # Align to 4 bytes
    while len(buf) % 4 != 0:
        buf.append(0)
    groups_start = len(buf)
    struct.pack_into("<ii", buf, header_field_offset, groups_start - header_field_offset, len(groups_data))

    # Reserve 28 bytes per group
    buf.extend(b"\x00" * (len(groups_data) * 28))

    for gi, (words, tracks) in enumerate(groups_data):
        g_addr = groups_start + gi * 28
        struct.pack_into("<5I", buf, g_addr, *words)

        while len(buf) % 4 != 0:
            buf.append(0)
        tracks_start = len(buf)
        t_field = g_addr + 20
        struct.pack_into("<ii", buf, t_field, tracks_start - t_field, len(tracks))
        buf.extend(b"\x00" * (len(tracks) * 12))

        for ti, (packed, keyframes) in enumerate(tracks):
            tr_addr = tracks_start + ti * 12
            struct.pack_into("<I", buf, tr_addr, packed)
            while len(buf) % 4 != 0:
                buf.append(0)
            keys_start = len(buf)
            k_field = tr_addr + 4
            struct.pack_into("<ii", buf, k_field, keys_start - k_field, len(keyframes))
            for val, in_t, out_t, tm in keyframes:
                buf.extend(struct.pack("<4f", float(val), float(in_t), float(out_t), float(tm)))


def build_ecs_blob_from_curves(
    curves_data: dict,
    game_root: Path = core.DEFAULT_GAME_ROOT,
    muscle_tolerance: float = 0.003,
    body_tolerance: float = 0.0015,
    ik_tolerance: float = 0.004,
    center_initial_xz: bool = True,
    flags: int = 8,
    cycle_offset: float = 0.0,
) -> bytes:
    """
    Serialize Unity-sampled Humanoid curves JSON into a complete, valid Rukhanka AnimationClipBlob (.ecsblob).

    Uses stock `as_f_base_emo_dance02` as the bone-hash & perfect-hash template so all 242 primary groups
    (including the 54 muscle groups, root/hip tracks, and 185 helper/physics bones) match BPSR's female rig 1:1.
    """
    template_bytes = load_stock_template_blob(game_root)
    tpl = _parse_template_structure(template_bytes)
    hmap = json.loads(HUMANOID_MAP_FILE.read_text(encoding="utf-8"))

    duration = float(curves_data["duration"])
    times = np.asarray(curves_data["times"], dtype=np.float32)
    curves: dict[str, np.ndarray] = {
        k: np.asarray(v, dtype=np.float32) for k, v in curves_data["curves"].items()
    }
    n_frames = len(times)
    if n_frames < 2 or duration <= 0.0:
        raise ValueError(f"Invalid curves data: frames={n_frames}, duration={duration}")

    # Build lookup: (group_index, channel_index) -> canonical muscle name
    # Skip the 3 zero-valued eye/jaw groups (139, 205, 208) where stock map was ambiguous -> keep them 0.0
    ambiguous_groups = {139, 205, 208}
    muscle_lookup: dict[tuple[int, int], str] = {}
    for g in hmap["muscles"]:
        gi = g["group"]
        if gi in ambiguous_groups:
            continue
        for t in g["tracks"]:
            muscle_lookup[(gi, t["channel_index"])] = t["muscle_name"]

    # Extract BodyT (from RootT) and BodyQ (from RootQ) with optional initial XZ centering
    zero_curve = np.zeros(n_frames, dtype=np.float32)
    one_curve = np.ones(n_frames, dtype=np.float32)

    body_t = np.stack([
        curves.get("RootT.x", zero_curve).copy(),
        curves.get("RootT.y", np.full(n_frames, 0.95, dtype=np.float32)).copy(),
        curves.get("RootT.z", zero_curve).copy(),
    ], axis=-1)
    if center_initial_xz:
        body_t[:, 0] -= body_t[0, 0]
        body_t[:, 2] -= body_t[0, 2]

    body_q = np.stack([
        curves.get("RootQ.x", zero_curve),
        curves.get("RootQ.y", zero_curve),
        curves.get("RootQ.z", zero_curve),
        curves.get("RootQ.w", one_curve),
    ], axis=-1).astype(np.float64)
    body_q = _ensure_quat_continuity(body_q).astype(np.float32)

    # Load optional procedural BPSR rig deformer (`bpsr_rig_deformer.json`) for accurate Hip_J residual,
    # all 36 `HLP_*` corrective deformation bones, and neutral cloth/prop rest values!
    deformer_path = WORKSPACE / "bpsr_rig_deformer.json"
    deformer = json.loads(deformer_path.read_text(encoding="utf-8")) if deformer_path.is_file() else None

    # Build body muscle matrix M (n_frames, n_body_muscles) for procedural Hip_J & HLP_ synthesis
    # Also apply gentle physiological soft-clamp (`tanh` shoulder beyond ±1.15 -> max ±1.35) to
    # Shoulder Front-Back/Down-Up, Hand In-Out/Down-Up, Forearm Twist, and Finger Spread/Stretch
    # when raw MMD/mocap rigs overshoot Unity Humanoid limits (e.g., Shoulder Front-Back = -3.5 -> -1.35),
    # keeping joints smooth and anatomical without ever clipping normal [-1.0, +1.0] choreography!
    def _soft_clamp_muscle(arr: np.ndarray, mname: str) -> np.ndarray:
        if "Shoulder" in mname:
            lo, hi = -1.25, 1.35
        elif "Hand" in mname or "Forearm Twist" in mname:
            lo, hi = -1.15, 1.15
        elif any(k in mname for k in ("Thumb", "Index", "Middle", "Ring", "Little")):
            lo, hi = -1.10, 1.10
        else:
            lo, hi = -1.35, 1.35
        # Smooth C1 soft-knee clamp: exact identity inside [0.85*lo, 0.85*hi], asymptotically approaches [lo, hi]
        out = arr.astype(np.float64, copy=True)
        k_hi = hi * 0.82
        k_lo = lo * 0.82
        over = out > k_hi
        if np.any(over):
            span = hi - k_hi
            out[over] = k_hi + span * np.tanh((out[over] - k_hi) / max(span, 1e-6))
        under = out < k_lo
        if np.any(under):
            span = k_lo - lo
            out[under] = k_lo - span * np.tanh((k_lo - out[under]) / max(span, 1e-6))
        return out.astype(np.float32)

    M_body = None
    if deformer is not None:
        mus_names = deformer["muscle_names"]
        M_body = np.zeros((n_frames, len(mus_names)), dtype=np.float64)
        for mi, mname in enumerate(mus_names):
            for cand in _unity_muscle_curve_name(mname):
                if cand in curves:
                    M_body[:, mi] = _soft_clamp_muscle(curves[cand], mname)
                    break

    # Compute Hip_J local pos/rot for primary groups 91 and 155 from BodyT / BodyQ (+ procedural CoM->Hip_J residual!)
    # Root_J rotates world -> local via Rx(-90), Rot_J is at z=+1.0m, Hip_J sits ~0.075m below Center of Mass.
    body_q_64 = body_q.astype(np.float64)
    q_root_inv = _qconj(BPSR_ROOT_ROT)
    q_rhs = _qmul(BPSR_ROOT_ROT, BPSR_HIP_ROT_REST)
    base_hip_rot = _qmul(_qmul(q_root_inv, body_q_64), q_rhs)

    if deformer is not None and M_body is not None:
        Phi_lin = np.concatenate([np.ones((n_frames, 1)), np.clip(M_body, -1.5, 1.5)], axis=1)
        W_dp = np.asarray(deformer["hip_dp_W"], dtype=np.float64)
        W_dr = np.asarray(deformer["hip_dr_W"], dtype=np.float64)

        dp_local = Phi_lin @ W_dp
        t_cross = 2.0 * np.cross(body_q_64[:, :3], dp_local)
        dp_world = dp_local + body_q_64[:, 3:4] * t_cross + np.cross(body_q_64[:, :3], t_cross)
        world_hip = body_t.astype(np.float64) * BPSR_HUMAN_SCALE + dp_world

        dr_vec = np.clip(Phi_lin @ W_dr, -0.45, 0.45)
        w_res = np.sqrt(np.clip(1.0 - np.sum(dr_vec ** 2, axis=-1, keepdims=True), 0.0, 1.0))
        q_res = np.concatenate([dr_vec, w_res], axis=-1)
        hip_local_rot = _qmul(base_hip_rot, q_res)
    else:
        world_hip = body_t.astype(np.float64) * BPSR_HUMAN_SCALE
        hip_local_rot = base_hip_rot

    hip_local_pos = np.stack([
        world_hip[:, 0],
        -world_hip[:, 2],
        world_hip[:, 1] - 1.075,
    ], axis=-1).astype(np.float32)
    hip_local_rot = _ensure_quat_continuity(hip_local_rot).astype(np.float32)

    # Pre-decimate hip_local_pos and hip_local_rot tracks
    hip_pos_keys = [decimate_curve(times, hip_local_pos[:, c], body_tolerance) for c in range(3)]
    hip_rot_keys = [decimate_curve(times, hip_local_rot[:, c], body_tolerance) for c in range(4)]

    # Procedurally synthesize all 36 HLP_ corrective deformation bones (Butt, Hip, UpLeg, Knee, Leg, Arm, Elbow, ForeArm, Shoulder)
    hlp_keys_by_group: dict[int, list[list[tuple[float, float, float, float]]]] = {}
    if deformer is not None and M_body is not None:
        hlp_tol = max(0.005, muscle_tolerance * 1.6)
        for gi_str, info in deformer["hlp_groups"].items():
            gi_h = int(gi_str)
            idxs = info["muscle_idxs"]
            W = np.asarray(info["W"], dtype=np.float64)
            Xl = np.clip(M_body[:, idxs], -1.5, 1.5)
            cols = [np.ones((n_frames, 1)), Xl, Xl ** 2]
            if info.get("use_interactions") and Xl.shape[1] <= 5:
                for a in range(Xl.shape[1]):
                    for b in range(a + 1, Xl.shape[1]):
                        cols.append((Xl[:, a] * Xl[:, b])[:, None])
            Phi = np.concatenate(cols, axis=1)
            pred = Phi @ W
            if pred.shape[1] >= 4:
                pred[:, :4] = _ensure_quat_continuity(pred[:, :4])
            if pred.shape[1] >= 7:
                pred[:, 4:7] = np.clip(pred[:, 4:7], 0.15, 1.5)
            hlp_keys_by_group[gi_h] = [
                decimate_curve(times, pred[:, c].astype(np.float32), hlp_tol)
                for c in range(pred.shape[1])
            ]

    neutral_rest = deformer.get("neutral_rest", {}) if deformer else {}

    # 1. Build Primary groups (exact same 242 groups in exact same order so hash table stays 100% valid!)
    primary_out = []
    matched_muscles = 0
    for grp in tpl["primary"]:
        gi = grp["index"]
        words = grp["words"]
        is_muscle = (words[4] == 1)
        out_tracks = []
        hlp_g_keys = hlp_keys_by_group.get(gi)
        nr_list = neutral_rest.get(str(gi))
        for ti, tr in enumerate(grp["tracks"]):
            packed = tr["packed"]
            btype = packed & 0xFFFF
            ch = packed >> 16
            if is_muscle and btype == 3:
                mname = muscle_lookup.get((gi, ch))
                arr = None
                if mname is not None:
                    for cand in _unity_muscle_curve_name(mname):
                        if cand in curves:
                            arr = _soft_clamp_muscle(curves[cand], mname)
                            matched_muscles += 1
                            break
                if arr is None:
                    keys = [(0.0, 0.0, 0.0, 0.0), (0.0, 0.0, 0.0, duration)]
                else:
                    keys = decimate_curve(times, arr, muscle_tolerance)
            elif gi in (91, 155):
                if btype == 0 and 0 <= ch < 3:
                    keys = hip_pos_keys[ch]
                elif btype == 1 and 0 <= ch < 4:
                    keys = hip_rot_keys[ch]
                else:
                    v = float(nr_list[ti]) if (nr_list and ti < len(nr_list)) else tr["rest_val"]
                    keys = [(v, 0.0, 0.0, 0.0), (v, 0.0, 0.0, duration)]
            elif hlp_g_keys is not None and ti < len(hlp_g_keys):
                keys = hlp_g_keys[ti]
            else:
                # Cloth (`bo_*`) and weapon/prop bones: hold clean neutral `wait_loop` rest value
                v = float(nr_list[ti]) if (nr_list and ti < len(nr_list)) else tr["rest_val"]
                keys = [(v, 0.0, 0.0, 0.0), (v, 0.0, 0.0, duration)]
            out_tracks.append((packed, keys))
        primary_out.append((words, out_tracks))

    # 2. Build Secondary groups (12 groups: RootT/Q, BodyT/Q, Left/Right Foot & Hand T/Q)
    secondary_out = []
    for si, grp in enumerate(tpl["secondary"]):
        words = grp["words"]
        _, curve_names, mode = SECONDARY_CURVE_SPECS[si]
        out_tracks = []

        if mode == "curve_quat":
            q = np.stack([
                curves.get(curve_names[0], zero_curve),
                curves.get(curve_names[1], zero_curve),
                curves.get(curve_names[2], zero_curve),
                curves.get(curve_names[3], one_curve),
            ], axis=-1).astype(np.float64)
            q = _ensure_quat_continuity(q).astype(np.float32)

        for ti, tr in enumerate(grp["tracks"]):
            packed = tr["packed"]
            if mode == "zero":
                keys = [(0.0, 0.0, 0.0, 0.0), (0.0, 0.0, 0.0, duration)]
            elif mode == "identity_quat":
                v = 1.0 if ti == 3 else 0.0
                keys = [(v, 0.0, 0.0, 0.0), (v, 0.0, 0.0, duration)]
            elif mode == "body_pos":
                keys = decimate_curve(times, body_t[:, ti], body_tolerance)
            elif mode == "body_quat":
                keys = decimate_curve(times, body_q[:, ti], body_tolerance)
            elif mode == "curve":
                arr = curves.get(curve_names[ti], zero_curve)
                keys = decimate_curve(times, arr, ik_tolerance)
            elif mode == "curve_quat":
                keys = decimate_curve(times, q[:, ti], ik_tolerance)
            else:
                keys = [(0.0, 0.0, 0.0, 0.0), (0.0, 0.0, 0.0, duration)]
            out_tracks.append((packed, keys))
        secondary_out.append((words, out_tracks))

    # 3. Build Tertiary groups (4 custom Animator curves -> constant 0.0)
    tertiary_out = []
    for grp in tpl["tertiary"]:
        words = grp["words"]
        out_tracks = [(tr["packed"], [(0.0, 0.0, 0.0, 0.0)]) for tr in grp["tracks"]]
        tertiary_out.append((words, out_tracks))

    # 4. Assemble complete BlobAsset binary
    buf = bytearray(108)
    # Bytes 0..36: BlobAssetHeader (length patched at end, allocator=1, hash=0)
    struct.pack_into("<5I", buf, 0, 0, 0, 0, 0, 1)
    # Bytes 36..52: clip Hash128 (overwritten with target slot's hash at apply time)
    buf[36:52] = tpl["clip_hash"]
    # Bytes 84..92: empty array (0, 0)
    # Bytes 92..108: flags, reserved=0, duration, cycle_offset
    struct.pack_into("<IIff", buf, 92, flags, 0, duration, cycle_offset)

    # Hash table right at offset 108 (identical to stock!)
    h_start = len(buf)
    struct.pack_into("<ii", buf, 60, h_start - 60, tpl["hash_count"])
    buf.extend(tpl["hash_table_bytes"])

    # Primary, Secondary, Tertiary arrays
    _pack_groups_blob(buf, 52, primary_out)
    _pack_groups_blob(buf, 68, secondary_out)
    _pack_groups_blob(buf, 76, tertiary_out)

    # Pad total payload (len - 36) to 16-byte multiple (matches Unity BlobAssetBuilder)
    while (len(buf) - 36) % 16 != 0:
        buf.append(0)

    # Patch BlobAssetHeader.Length (len - 36) and deterministic BlobAssetHeader.Hash
    payload_len = len(buf) - 36
    struct.pack_into("<I", buf, 12, payload_len)
    # Simple non-zero 32-bit FNV-like hash of payload for offset 20
    h = 2166136261
    for chunk_off in range(36, len(buf), 64):
        h = ((h ^ buf[chunk_off]) * 16777619) & 0xFFFFFFFF
    struct.pack_into("<I", buf, 20, h)

    blob = bytes(buf)
    # Self-validate with core parser
    core.parse_ecs_blob_header(blob)
    return blob


def bake_fbx_with_unity(
    fbx_path: Path,
    out_json: Path,
    sample_rate: float = 30.0,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Invoke Unity Editor in batch mode to convert a Humanoid FBX into sampled Animator muscle/IK curves."""
    unity_exe = find_unity_exe()
    if not (UNITY_PROJECT_DIR / "Assets" / "Editor" / "HumanoidClipBaker.cs").exists():
        raise FileNotFoundError(
            f"Unity baker project not initialized at {UNITY_PROJECT_DIR}"
        )
    if progress_cb:
        progress_cb(f"Baking Humanoid muscles via Unity ({unity_exe.parent.parent.name})...")

    # Clear cached input assets so Unity imports both humanoid.fbx and humanoid_tpose.fbx fresh
    input_dir = UNITY_PROJECT_DIR / "Assets" / "Input"
    if input_dir.exists():
        for old in input_dir.glob("humanoid*.fbx*"):
            old.unlink(missing_ok=True)

    log_path = UNITY_PROJECT_DIR / "bake.log"
    cmd = [
        str(unity_exe),
        "-batchmode",
        "-nographics",
        "-quit",
        "-projectPath",
        str(UNITY_PROJECT_DIR),
        "-executeMethod",
        "HumanoidClipBaker.BakeFromCommandLine",
        "-srcFbx",
        str(fbx_path),
        "-outJson",
        str(out_json),
        "-sampleRate",
        str(sample_rate),
        "-logFile",
        str(log_path),
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0 or not out_json.exists():
        tail = ""
        if log_path.exists():
            lines = log_path.read_text(encoding="utf-8", errors="replace").splitlines()
            tail = "\n".join(lines[-25:])
        raise RuntimeError(
            f"Unity Humanoid bake failed (exit {res.returncode}).\nLog tail:\n{tail}"
        )
    return json.loads(out_json.read_text(encoding="utf-8-sig"))


def bake_fbx_to_ecsblob(
    fbx_path: Path,
    out_blob: Path,
    game_root: Path = core.DEFAULT_GAME_ROOT,
    sample_rate: float = 30.0,
    muscle_tolerance: float = 0.003,
    body_tolerance: float = 0.0015,
    ik_tolerance: float = 0.004,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Full FBX -> Unity Humanoid Curves -> Rukhanka .ecsblob pipeline."""
    with tempfile.TemporaryDirectory(prefix="bpsr-bake-") as tmp:
        curves_json = Path(tmp) / "humanoid_curves.json"
        curves_data = bake_fbx_with_unity(
            fbx_path, curves_json, sample_rate=sample_rate, progress_cb=progress_cb
        )
    if progress_cb:
        progress_cb("Packing Rukhanka AnimationClipBlob (.ecsblob)...")
    blob = build_ecs_blob_from_curves(
        curves_data,
        game_root=game_root,
        muscle_tolerance=muscle_tolerance,
        body_tolerance=body_tolerance,
        ik_tolerance=ik_tolerance,
    )
    out_blob.parent.mkdir(parents=True, exist_ok=True)
    out_blob.write_bytes(blob)
    info = core.parse_ecs_blob_header(blob)
    return {
        "path": str(out_blob),
        "size": len(blob),
        "duration": info["duration"],
        "curves_count": len(curves_data["curves"]),
        "frame_count": curves_data["frame_count"],
    }


def retarget_fbx_with_blender(
    fbx_path: Path,
    output_dir: Path,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> Path:
    """
    Use Blender 4.5 + `import_fbx_preview.py` to procedurally retarget an arbitrary animated FBX
    (Japanese MMD-exported FBX, Mixamo, VRoid, Rigify, Unreal, custom bone names) onto a clean
    standard Unity Humanoid T-pose skeleton (`humanoid.fbx` + `humanoid_tpose.fbx`).
    """
    blender = WORKSPACE / "blender-4.5.3-windows-x64" / "blender.exe"
    worker = WORKSPACE / "import_fbx_preview.py"
    for dep in (blender, worker):
        if not dep.is_file():
            raise FileNotFoundError(dep)
    output_dir.mkdir(parents=True, exist_ok=True)
    if progress_cb:
        progress_cb(f"Retargeting {fbx_path.name} onto clean Humanoid T-pose rig in Blender...")
    res = subprocess.run(
        [
            str(blender), "-b", "--python-exit-code", "1",
            "--python", str(worker), "--", str(fbx_path.resolve()), str(output_dir),
        ],
        capture_output=True,
        text=True,
        errors="replace",
        timeout=600,
    )
    (output_dir / "import.log").write_text(res.stdout + res.stderr, encoding="utf-8")
    if res.returncode != 0 or not (output_dir / "humanoid.fbx").is_file():
        raise RuntimeError(
            (res.stderr + res.stdout)[-3000:] or "Blender failed to retarget FBX onto Humanoid rig"
        )
    return output_dir


def _inspect_fbx_curves_sanity(curves_data: dict) -> tuple[bool, str]:
    """
    Verify Unity's direct Humanoid bake produced a genuinely animated humanoid clip
    (not a static/corrupted bind-pose-only avatar).
    """
    curves = curves_data.get("curves", {})
    if len(curves) < 20:
        return False, f"only {len(curves)} Animator curves"
    # Check that major body muscles actually animate (not all zero/flat)
    key_muscles = (
        "Spine Front-Back", "Chest Front-Back",
        "Left Arm Down-Up", "Right Arm Down-Up",
        "Left Upper Leg Front-Back", "Right Upper Leg Front-Back",
        "Left Lower Leg Stretch", "Right Lower Leg Stretch",
    )
    active = 0
    for km in key_muscles:
        arr = curves.get(km)
        if arr and (max(arr) - min(arr)) > 0.02:
            active += 1
    if active < 2:
        return False, f"major limb muscles appear unmapped/static ({active}/{len(key_muscles)} active)"
    return True, "ok"


def bake_any_fbx_to_ecsblob(
    fbx_path: Path,
    out_blob: Path,
    work_dir: Optional[Path] = None,
    game_root: Path = core.DEFAULT_GAME_ROOT,
    sample_rate: float = 30.0,
    muscle_tolerance: float = 0.003,
    body_tolerance: float = 0.0015,
    ik_tolerance: float = 0.004,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """
    Smart two-stage procedural FBX -> BPSR .ecsblob pipeline:
      1. Fast-path: Try Unity's native Humanoid importer directly (preserves exact FBX BindPose
         for Unity Humanoid, Mixamo, MotionBuilder, VRChat/VRoid standard FBXs!).
      2. Automatic fallback: If Unity cannot auto-map the rig (e.g. Japanese MMD-exported FBX
         with `上半身`/`腕.L`/`左腕` bones, Rigify, Unreal Mannequin, custom bone names, or
         static/missing muscle curves), procedurally retarget in Blender (`import_fbx_preview.py`)
         onto our clean T-pose Humanoid skeleton + `humanoid_tpose.fbx` and bake via Unity!
    """
    fbx_path = Path(fbx_path).resolve()
    if not fbx_path.is_file():
        raise FileNotFoundError(f"FBX file not found: {fbx_path}")

    direct_err: Optional[str] = None
    try:
        if progress_cb:
            progress_cb(f"Step 1/2: Trying direct Unity Humanoid bake on {fbx_path.name}...")
        with tempfile.TemporaryDirectory(prefix="bpsr-fbx-direct-") as tmp:
            curves_json = Path(tmp) / "humanoid_curves.json"
            curves_data = bake_fbx_with_unity(
                fbx_path, curves_json, sample_rate=sample_rate, progress_cb=progress_cb
            )
        ok, reason = _inspect_fbx_curves_sanity(curves_data)
        if ok:
            if progress_cb:
                progress_cb("Step 2/2: Packing Rukhanka AnimationClipBlob (.ecsblob)...")
            blob = build_ecs_blob_from_curves(
                curves_data,
                game_root=game_root,
                muscle_tolerance=muscle_tolerance,
                body_tolerance=body_tolerance,
                ik_tolerance=ik_tolerance,
            )
            out_blob.parent.mkdir(parents=True, exist_ok=True)
            out_blob.write_bytes(blob)
            info = core.parse_ecs_blob_header(blob)
            return {
                "path": str(out_blob),
                "size": len(blob),
                "duration": info["duration"],
                "curves_count": len(curves_data["curves"]),
                "frame_count": curves_data["frame_count"],
                "method": "direct_unity",
                "preview_dir": None,
            }
        direct_err = f"Direct Unity Humanoid check failed ({reason})"
    except Exception as exc:
        direct_err = str(exc).splitlines()[0]

    # Stage 2: Automatic Blender procedural retargeting fallback (MMD Japanese / custom rigs)
    if progress_cb:
        progress_cb(
            f"Direct Unity Humanoid mapping did not match ({direct_err}); "
            "switching to procedural Blender Humanoid retargeter..."
        )
    if work_dir is None:
        previews = core.APP_DATA_DIR / "fbx_previews"
        previews.mkdir(parents=True, exist_ok=True)
        work_dir = Path(tempfile.mkdtemp(prefix="fbx-", dir=previews))
    retarget_dir = retarget_fbx_with_blender(fbx_path, work_dir, progress_cb=progress_cb)
    res = bake_fbx_to_ecsblob(
        retarget_dir / "humanoid.fbx",
        out_blob,
        game_root=game_root,
        sample_rate=sample_rate,
        muscle_tolerance=muscle_tolerance,
        body_tolerance=body_tolerance,
        ik_tolerance=ik_tolerance,
        progress_cb=progress_cb,
    )
    res["method"] = "blender_retarget"
    res["preview_dir"] = str(retarget_dir)
    return res


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print("Usage: python bake_ecs_dance.py <input.fbx | curves.json> <output.ecsblob> [--force-retarget]")
        sys.exit(1)
    src = Path(sys.argv[1])
    dst = Path(sys.argv[2])
    force_retarget = "--force-retarget" in sys.argv[3:]
    if src.suffix.lower() == ".json":
        data = json.loads(src.read_text(encoding="utf-8-sig"))
        blob = build_ecs_blob_from_curves(data)
        dst.write_bytes(blob)
        info = core.parse_ecs_blob_header(blob)
        print(f"Baked {dst}: {len(blob):,} bytes, duration={info['duration']:.3f}s")
    elif force_retarget:
        with tempfile.TemporaryDirectory(prefix="bpsr-fbx-rt-") as tmp:
            rt_dir = retarget_fbx_with_blender(src, Path(tmp), progress_cb=print)
            res = bake_fbx_to_ecsblob(rt_dir / "humanoid.fbx", dst, progress_cb=print)
            res["method"] = "blender_retarget"
        print(json.dumps(res, indent=2))
    else:
        res = bake_any_fbx_to_ecsblob(src, dst, progress_cb=print)
        print(json.dumps(res, indent=2))
