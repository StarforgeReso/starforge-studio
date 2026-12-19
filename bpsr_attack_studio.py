"""
BPSR Attack Animation & Particle VFX Studio
===========================================
Safe, offline, 100% reversible combat animation & skill particle VFX modding for Blue Protocol:
Star Resonance (Global).

Capabilities:
1. Attack Animation Modifier (Length-Matched):
   - Discovers every playable class combat bundle (`boyce-01` Frost Mage, `olvera-01` Stormblade,
     `tina-01` Wind Knight, `rodri-01` Marksman, `guitar-01` Beat Performer, `iruna-01` Soul Musician,
     `tata-01` Heavy Guardian, `comeau-01` Shield Knight, `farfara-01` Verdant Oracle).
   - Supports:
       * Procedural Stylizers (exact 1:1 duration match, zero hitbox/timing drift!):
           - Aerial 360° Spin Cast/Slash (smooth 360° body yaw + slight levitation lift)
           - Reverse 720° Whirlwind (double-spin + aggressive leaning flair)
           - Floating Levitation Cast (hover +0.28m off the ground with heroic arms/spine)
           - Anime Dash-Flip / Acrobatic Vault (mid-attack elevated flip flourish)
           - Mirrored Stance (crisp Left <-> Right handedness mirror)
           - Snappy Anime Hitstop / Whip-Curve (faster windup + dramatic impact apex + crisp follow-through, exact same total duration!)
       * Length-Matched Swap (replace any attack/skill clip with ANY other class's attack,
         outfit perform, or in-game emote automatically time-warped to match the target attack's
         EXACT stock duration down to the millisecond!).
   - Automatically compacts cloth/prop tracks + preserves original Rukhanka clip Hash128 & flags
     so modded bundles fit inside fixed `.pkg` slots with massive headroom.

2. Skill Particle VFX Overhauler (Color, Scale, Burst Density, Speed, Trails):
   - Discovers every skill particle prefab (`effect/skill/<class>/*`) for all 9 playable classes.
   - Modifies Unity `ParticleSystem` (`InitialModule`, `EmissionModule`, `ColorModule` gradients,
     `NoiseModule` turbulence) and embedded `Material` HDR tint colors (`_MainColor`, `_EdgeColor`,
     `_FresnelColor`, `_SubColor`) right inside the prefab bundle.
   - Curated One-Click VFX Themes:
       * Cosmic Void / Abyssal Violet-Magenta (1.4x scale, 1.8x particles, arcane violet HDR glow)
       * Sakura Blossom / Rose Gold (1.35x scale, 1.7x particles, petal pink-gold glow)
       * Solar Supernova / Molten Gold (1.45x scale, 2.0x particles, blazing amber-gold HDR)
       * Emerald Astral / Cyber Mint (1.35x scale, 1.7x particles, neon jade-cyan glow)
       * Crimson Bloodmoon / Scarlet Flare (1.4x scale, 1.9x particles, deep ruby-crimson HDR)
       * Cryo Diamond Overdrive (1.45x scale, 2.2x particles, hyper-crisp electric ice-blue + white)
       * Ultra-Clean Minimalist FPS (0.65x scale, 0.5x particles for clean raid visibility)
   - Uses LZ4HC(12) first and automatically falls back to UnityFS LZMA exact-size packing when
     modifying `.pkg` bundles so every single VFX bundle fits inside its exact stock byte slot
     with 0 errors!
   - Every touched bundle is backed up immutably to `bpsr_mod_data/backups/bundle_<hash>.orig.bundle`
     before modification and can be restored to exact stock bytes with 1 click.
"""
from __future__ import annotations

import json
import lzma
import math
import re
import struct
import sys
from pathlib import Path
from typing import Callable, Optional

import numpy as np

_DEPS = Path(__file__).resolve().parent / ".bpsr-deps"
if _DEPS.exists() and str(_DEPS) not in sys.path:
    sys.path.insert(0, str(_DEPS))

import lz4.block
import UnityPy

import bake_ecs_dance as baker
import bpsr_dance_core as core
import bpsr_emote_remix as remix


# =============================================================================
# 1. CLASS CATALOG (ALL 9 PLAYABLE BPSR CLASSES)
# =============================================================================

PLAYABLE_CLASSES: dict[str, dict] = {
    "boyce-01": {
        "label": "Frost Mage (Boyce / Staff)",
        "anim_bundle": 1467464505,
        "vfx_folder": "boyce",
        "key_attacks": [
            "as_f_boyce-01_attack01",
            "as_f_boyce-01_attack02",
            "as_f_boyce-01_attack03",
            "as_f_boyce-01_attack04",
            "as_f_boyce-01_attack11",
            "as_f_boyce-01_attack11_ex",
            "as_f_boyce-01_skill01",
            "as_f_boyce-01_skill02",
            "as_f_boyce-01_skill_sp01",
            "as_f_boyce-01_spattack01_start",
            "as_f_boyce-01_spattack02",
            "as_f_boyce-01_spskill01",
            "as_f_boyce-01_spskill02",
            "as_f_boyce-01_spskill02_start",
            "as_f_boyce-01_spskill02_end",
            "as_f_boyce-01_spskill03_start",
            "as_f_boyce-01_spskill07_end",
            "as_f_boyce-01_spskill07_end02",
            "as_f_boyce-01_spskill08",
            "as_f_boyce-01_supskill01",
            "as_f_boyce-01_skill_ult01",
        ],
        "key_vfx_keywords": (
            "attack", "icespear", "waterspear", "icicle", "chargedattack",
            "iceengry", "ult", "utl", "meteorite", "blizzard", "spskill",
            "spattack", "skill01", "skill02", "skill03", "talent",
        ),
    },
    "olvera-01": {
        "label": "Stormblade (Olvera / Dual Blades)",
        "anim_bundle": 2327753040,
        "vfx_folder": "tooknife_new",
        "key_attacks": [
            "as_f_olvera-01_attack01",
            "as_f_olvera-01_attack02",
            "as_f_olvera-01_attack03",
            "as_f_olvera-01_attack04",
            "as_f_olvera-01_attack01_ex",
            "as_f_olvera-01_attack02_ex",
            "as_f_olvera-01_attack03_ex",
            "as_f_olvera-01_attack11",
            "as_f_olvera-01_dodge_attack",
            "as_f_olvera-01_skill01",
            "as_f_olvera-01_skill02_sp01",
            "as_f_olvera-01_skill02_sp02",
            "as_f_olvera-01_skill02_sp03",
            "as_f_olvera-01_spcl001_attack01",
            "as_f_olvera-01_spcl001_attack02",
            "as_f_olvera-01_spcl002",
            "as_f_olvera-01_spcl003",
            "as_f_olvera-01_spcl004",
            "as_f_olvera-01_spcl006",
            "as_f_olvera-01_spskill07",
            "as_f_olvera-01_spskill08",
            "as_f_olvera-01_ult01",
            "as_f_olvera-01_ult02",
        ],
        "key_vfx_keywords": ("attack", "juhe", "spcal", "kairen", "slash", "ult", "boom"),
    },
    "tina-01": {
        "label": "Wind Knight (Tina / Spear & Blade)",
        "anim_bundle": 1698215859,
        "vfx_folder": "dina_new",
        "key_attacks": [
            "as_f_tina-01_attack01",
            "as_f_tina-01_attack02",
            "as_f_tina-01_attack02_ex",
            "as_f_tina-01_attack03",
            "as_f_tina-01_attack04",
            "as_f_tina-01_attack11",
            "as_f_tina-01_dodge_attack",
            "as_f_tina-01_skill01",
            "as_f_tina-01_skill01_sp01",
            "as_f_tina-01_skill01_sp02",
            "as_f_tina-01_skill02",
            "as_f_tina-01_skill02_sp01",
            "as_f_tina-01_spattack02_attack",
            "as_f_tina-01_spskill01",
            "as_f_tina-01_spskill02",
            "as_f_tina-01_spskill03",
            "as_f_tina-01_spskill04",
            "as_f_tina-01_spskill06",
            "as_f_tina-01_spskill07",
            "as_f_tina-01_spskill08_atk_01",
            "as_f_tina-01_skill_ult01",
        ],
        "key_vfx_keywords": ("attack", "balde", "blade", "wind", "hit", "skill", "ult"),
    },
    "rodri-01": {
        "label": "Marksman (Rodri / Bow)",
        "anim_bundle": 3953808679,
        "vfx_folder": "rodri",
        "key_attacks": [
            "as_f_rodri-01_attack01",
            "as_f_rodri-01_attack02",
            "as_f_rodri-01_attack03",
            "as_f_rodri-01_attack04",
            "as_f_rodri-01_attack11_start",
            "as_f_rodri-01_attack11_end",
            "as_f_rodri-01_dodge_attack",
            "as_f_rodri-01_skill01",
            "as_f_rodri-01_skill02_01_airshoot",
            "as_f_rodri-01_skill02_02_end",
            "as_f_rodri-01_spattack01",
            "as_f_rodri-01_spattack02_start",
            "as_f_rodri-01_spattack02_end",
            "as_f_rodri-01_spskill02",
            "as_f_rodri-01_spskill03",
            "as_f_rodri-01_spskill05_start",
            "as_f_rodri-01_spskill05_end",
            "as_f_rodri-01_spskill07",
            "as_f_rodri-01_spskill08_start",
            "as_f_rodri-01_skill_ult_01",
        ],
        "key_vfx_keywords": ("attack", "arrow", "baozha", "charge", "bullet", "hit", "ult"),
    },
    "guitar-01": {
        "label": "Beat Performer (Guitar)",
        "anim_bundle": 1850319539,
        "vfx_folder": "guitar",
        "key_attacks": [
            "as_f_guitar-01_attack01",
            "as_f_guitar-01_attack01a",
            "as_f_guitar-01_attack02",
            "as_f_guitar-01_attack02a",
            "as_f_guitar-01_attack03",
            "as_f_guitar-01_attack03a",
            "as_f_guitar-01_attack04",
            "as_f_guitar-01_attack04a",
            "as_f_guitar-01_skill01_01",
            "as_f_guitar-01_skill01_02",
            "as_f_guitar-01_skill01_03",
            "as_f_guitar-01_skill01_04",
            "as_f_guitar-01_skill02",
            "as_f_guitar-01_skill03_start",
            "as_f_guitar-01_skill05",
            "as_f_guitar-01_skill07",
            "as_f_guitar-01_skill08_01",
            "as_f_guitar-01_spattack01",
            "as_f_guitar-01_spattack02",
            "as_f_guitar-01_skill_ult01",
            "as_f_guitar-01_skill_ult02",
        ],
        "key_vfx_keywords": ("attack", "kxskill", "boom", "note", "string", "hit", "ult"),
    },
    "iruna-01": {
        "label": "Soul Musician / Mage (Iruna)",
        "anim_bundle": 2879618342,
        "vfx_folder": "yiluna",
        "key_attacks": [
            "as_f_iruna-01_attack01",
            "as_f_iruna-01_attack02",
            "as_f_iruna-01_attack03",
            "as_f_iruna-01_attack04",
            "as_f_iruna-01_attack11",
            "as_f_iruna-01_dodge_attack",
            "as_f_iruna-01_skill01",
            "as_f_iruna-01_skill02",
            "as_f_iruna-01_skill03",
            "as_f_iruna-01_skill04",
            "as_f_iruna-01_skill05",
            "as_f_iruna-01_spattack01",
            "as_f_iruna-01_spattack03",
            "as_f_iruna-01_spattack05",
            "as_f_iruna-01_spattack06",
            "as_f_iruna-01_spattack07",
            "as_f_iruna-01_spattack08",
            "as_f_iruna-01_spattack11",
            "as_f_iruna-01_spattack13",
            "as_f_iruna-01_ult01_start",
            "as_f_iruna-01_ult01_end",
        ],
        "key_vfx_keywords": ("attack", "spattack", "baozha", "xingxing", "daodan", "skill", "ult"),
    },
    "tata-01": {
        "label": "Heavy Guardian (Tata / Great Axe)",
        "anim_bundle": 1392248241,
        "vfx_folder": "tatta",
        "key_attacks": [
            "as_f_tata-01_attack01",
            "as_f_tata-01_attack01_ex",
            "as_f_tata-01_attack02",
            "as_f_tata-01_attack02_ex",
            "as_f_tata-01_attack03",
            "as_f_tata-01_attack03_ex",
            "as_f_tata-01_attack04",
            "as_f_tata-01_attack04_ex",
            "as_f_tata-01_attack11",
            "as_f_tata-01_dodge_attack",
            "as_f_tata-01_skill01",
            "as_f_tata-01_skill02_ex",
            "as_f_tata-01_skill02_knife01",
            "as_f_tata-01_skill02_knife02",
            "as_f_tata-01_skill03_start",
            "as_f_tata-01_skill04_start",
            "as_f_tata-01_skill06_release01",
            "as_f_tata-01_skill07",
            "as_f_tata-01_skill08_release01",
            "as_f_tata-01_spattack02",
            "as_f_tata-01_skill_ult01",
            "as_f_tata-01_skill_ult02",
        ],
        "key_vfx_keywords": ("attack", "knife", "boom", "hit", "skill", "ult"),
    },
    "comeau-01": {
        "label": "Shield Knight (Comeau / Sword & Shield)",
        "anim_bundle": 599398433,
        "vfx_folder": "comeau",
        "key_attacks": [
            "as_f_comeau-01_attack01",
            "as_f_comeau-01_attack02",
            "as_f_comeau-01_attack03",
            "as_f_comeau-01_attack04",
            "as_f_comeau-01_attack05",
            "as_f_comeau-01_dodge_attack",
            "as_f_comeau-01_fracture_attack",
            "as_f_comeau-01_skill01_01",
            "as_f_comeau-01_skill02_01",
            "as_f_comeau-01_skill02_02",
            "as_f_comeau-01_spattack01",
            "as_f_comeau-01_spattack02",
            "as_f_comeau-01_spattack03",
            "as_f_comeau-01_spattack04",
            "as_f_comeau-01_spattack05",
            "as_f_comeau-01_spattack07",
            "as_f_comeau-01_spattack08",
            "as_f_comeau-01_spattack09",
            "as_f_comeau-01_spattack10",
            "as_f_comeau-01_spattack11",
            "as_f_comeau-01_skill_ult01",
        ],
        "key_vfx_keywords": ("attack", "slash", "counterattack", "hit", "shield", "buff", "ult"),
    },
    "farfara-01": {
        "label": "Verdant Oracle (Farfara / Nature)",
        "anim_bundle": 846738490,
        "vfx_folder": "fafala",
        "key_attacks": [
            "as_f_farfara-01_attack01",
            "as_f_farfara-01_attack02",
            "as_f_farfara-01_attack03",
            "as_f_farfara-01_attack04",
            "as_f_farfara-01_attack11_ex",
            "as_f_farfara-01_attack_ex01",
            "as_f_farfara-01_attack_ex02",
            "as_f_farfara-01_dodge_attack",
            "as_f_farfara-01_exskill01",
            "as_f_farfara-01_skill01",
            "as_f_farfara-01_skill02",
            "as_f_farfara-01_skill03",
            "as_f_farfara-01_skill04",
            "as_f_farfara-01_skill06",
            "as_f_farfara-01_skill07",
            "as_f_farfara-01_skill08",
            "as_f_farfara-01_skill09",
            "as_f_farfara-01_spattack01",
            "as_f_farfara-01_spattack02",
            "as_f_farfara-01_skill_ult01",
            "as_f_farfara-01_skill_ult02",
        ],
        "key_vfx_keywords": ("attack", "aoyi", "spattack", "zhiliao", "hit", "shock"),
    },
}


# =============================================================================
# 2. PROCEDURAL ATTACK STYLIZERS (EXACT 1:1 DURATION MATCH)
# =============================================================================

ATTACK_STYLES: dict[str, dict] = {
    "aerial_spin_360": {
        "label": "Aerial 360° Spin Cast / Slash (Exact Length)",
        "description": "Adds a smooth, weightless 360° mid-attack spin with +0.22m hover lift while preserving exact start/end poses and exact stock duration.",
    },
    "whirlwind_720": {
        "label": "Double 720° Whirlwind Flair (Exact Length)",
        "description": "High-energy 720° tornado spin with elevated hop (+0.30m) and snappy whip timing — exact same duration.",
    },
    "levitation_cast": {
        "label": "Arcane Levitation Hover (Exact Length)",
        "description": "Character smoothly floats +0.34m into the air with an arched heroic caster silhouette during the attack apex.",
    },
    "anime_whip_hitstop": {
        "label": "Anime Whip-Curve & Impact Snap (Exact Length)",
        "description": "Applies non-linear S-curve time-remapping: snappy windup, explosive strike apex, brief impact hang-time, crisp recovery — identical total duration!",
    },
    "acrobatic_vault": {
        "label": "Acrobatic Mid-Air Back-Vault (Exact Length)",
        "description": "High-altitude (+0.45m) mid-attack aerial vault with tilted spinning flourish — lands cleanly back on frame 100%.",
    },
    "backflip_360": {
        "label": "Full 360° Mid-Air Backflip Cast (Exact Length)",
        "description": "Springs +0.82m into the air and executes a crisp full 360° tucked backward somersault mid-cast, landing cleanly back on feet at exact stock duration!",
    },
    "mirrored_stance": {
        "label": "Mirrored Left/Right Stance (Exact Length)",
        "description": "Cleanly mirrors the entire attack animation left-to-right (muscles, IK hands/feet, body yaw, and helper bones) at exact stock duration.",
    },
}


def _quat_mul(q1: np.ndarray, q2: np.ndarray) -> np.ndarray:
    """Multiply arrays of quaternions (N, 4) in Unity (x, y, z, w) order."""
    x1, y1, z1, w1 = q1[:, 0], q1[:, 1], q1[:, 2], q1[:, 3]
    x2, y2, z2, w2 = q2[:, 0], q2[:, 1], q2[:, 2], q2[:, 3]
    return np.stack(
        [
            w1 * x2 + x1 * w2 + y1 * z2 - z1 * y2,
            w1 * y2 - x1 * z2 + y1 * w2 + z1 * x2,
            w1 * z2 + x1 * y2 - y1 * x2 + z1 * w2,
            w1 * w2 - x1 * x2 - y1 * y2 - z1 * z2,
        ],
        axis=1,
    )


def _quat_from_axis_angle(axis: tuple[float, float, float], angles: np.ndarray) -> np.ndarray:
    ax = np.asarray(axis, dtype=np.float64)
    ax = ax / max(float(np.linalg.norm(ax)), 1e-12)
    half = 0.5 * angles
    s = np.sin(half)
    c = np.cos(half)
    return np.stack([ax[0] * s, ax[1] * s, ax[2] * s, c], axis=1)


def _fix_quat_hemisphere(q: np.ndarray) -> np.ndarray:
    out = q.copy()
    for i in range(1, len(out)):
        if float(np.dot(out[i - 1], out[i])) < 0.0:
            out[i] = -out[i]
    return out


def _rotate_vec3_by_quat(v: np.ndarray, q: np.ndarray) -> np.ndarray:
    """Rotate (N, 3) vectors by unit quaternions (N, 4) in (x, y, z, w) format."""
    qv = q[:, :3]
    qw = q[:, 3:4]
    t = 2.0 * np.cross(qv, v)
    return v + qw * t + np.cross(qv, t)


def build_stylized_attack_blob(
    bundle_hash: int,
    clip_name: str,
    style_id: str,
    game_root: Path = core.DEFAULT_GAME_ROOT,
    fps: float = 30.0,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> bytes:
    """
    Create a procedurally stylized version of an existing combat clip at its EXACT stock duration!
    Zero hitbox/timing drift, compact size so it always fits inside fixed `.pkg` bundles.
    """
    if style_id not in ATTACK_STYLES:
        raise KeyError(f"Unknown attack style '{style_id}'")
    if progress_cb:
        progress_cb(f"Stylizing {clip_name} with '{ATTACK_STYLES[style_id]['label']}'...")

    raw = core.extract_stock_emote_blob(game_root, bundle_hash, clip_name)
    clip = remix._parse_rukhanka_clip(raw)
    orig_dur = float(clip["duration"])
    orig_flags = int(clip["flags"])
    if orig_dur <= 0.01:
        raise ValueError(f"Clip {clip_name} has zero duration ({orig_dur}s)")

    tpl_blob = baker.load_stock_template_blob(game_root)
    tpl = baker._parse_template_structure(tpl_blob)
    cats = remix._load_humanoid_group_categories()

    n_frames = max(12, int(round(orig_dur * fps)) + 1)
    out_times = np.linspace(0.0, orig_dur, n_frames, dtype=np.float64)
    u = np.linspace(0.0, 1.0, n_frames, dtype=np.float64)

    # Time-warping curve for anime hitstop / whip snap (exact same start=0, end=orig_dur)
    if style_id == "anime_whip_hitstop":
        # Fast windup (0..0.32), brief dramatic apex slow-mo (0.32..0.52), whip snap follow-through!
        u_src = u + 0.085 * np.sin(2.0 * math.pi * u) - 0.045 * np.sin(4.0 * math.pi * u)
        u_src = np.clip(u_src, 0.0, 1.0)
        u_src[0] = 0.0
        u_src[-1] = 1.0
        sample_times = u_src * orig_dur
    else:
        sample_times = out_times.copy()

    sampled = remix._sample_clip_on_template(clip, tpl, sample_times)

    if style_id == "mirrored_stance":
        remix._apply_mirror_inplace(sampled, tpl, cats)
        return remix._pack_sampled_to_ecs_blob(sampled, tpl, out_times, flags=orig_flags)

    # Smooth window envelope (0 at t=0 and t=1, smoothly peaks in the middle of the attack)
    env = np.sin(math.pi * u) ** 2

    # Smooth monotonic angle progress (0 at start, 1 at end, zero velocity at both ends)
    smooth_s = 0.5 - 0.5 * np.cos(math.pi * u)
    # Double smoothstep for snappy center spin
    smooth_s2 = smooth_s * smooth_s * (3.0 - 2.0 * smooth_s)

    # Determine spin angle, pitch tilt, and vertical hover lift
    yaw_rad = np.zeros(n_frames, dtype=np.float64)
    pitch_rad = np.zeros(n_frames, dtype=np.float64)
    lift_y = np.zeros(n_frames, dtype=np.float64)
    back_z = np.zeros(n_frames, dtype=np.float64)
    tuck_env = np.zeros(n_frames, dtype=np.float64)
    is_full_flip = False
    muscle_boost = 0.0

    if style_id == "aerial_spin_360":
        yaw_rad = 2.0 * math.pi * smooth_s2
        lift_y = 0.22 * env
        pitch_rad = 0.14 * env
        muscle_boost = 0.12
    elif style_id == "whirlwind_720":
        yaw_rad = 4.0 * math.pi * smooth_s2
        lift_y = 0.30 * env
        pitch_rad = 0.22 * env
        muscle_boost = 0.18
    elif style_id == "levitation_cast":
        lift_y = 0.34 * env
        pitch_rad = -0.18 * env  # heroic slight back-arch while hovering
        yaw_rad = 0.25 * np.sin(2.0 * math.pi * u) * env
        muscle_boost = 0.15
    elif style_id == "acrobatic_vault":
        yaw_rad = 2.0 * math.pi * smooth_s2
        pitch_rad = 0.45 * np.sin(math.pi * u) * env
        lift_y = 0.45 * (np.sin(math.pi * u) ** 1.5)
        muscle_boost = 0.16
    elif style_id == "backflip_360":
        # Crisp, instant-response tucked 360° BACKFLIP tuned for rapid-cast Frost Lance / Ice Spear spam!
        # Even when spamming instant-cast Frost Lances every ~0.45s (canceling out of a 2.00s clip early),
        # the full 360° backward somersault completes cleanly inside the first ~0.45s!
        if orig_dur <= 0.55:
            flip_end = 0.94
        elif orig_dur <= 1.05:
            flip_end = min(0.88, 0.48 / orig_dur)
        else:
            flip_end = min(0.50, max(0.22, 0.48 / orig_dur))
        uf = np.clip(u / flip_end, 0.0, 1.0)
        # Single-order smoothstep (fast, unmistakable launch from t=0.05s, inverted apex at ~0.24s, crisp landing at ~0.48s)
        sf = 0.5 - 0.5 * np.cos(math.pi * uf)
        pitch_rad = -2.0 * math.pi * sf
        # High acrobatic jump arc (returns smoothly to 0.0m on landing so there is zero position drift!)
        arc = np.sin(math.pi * uf)
        lift_y = 0.92 * (arc ** 1.05)
        # Subtle backward recoil at apex (returns to 0 on landing!)
        back_z = -0.24 * (arc ** 1.3)
        tuck_env = arc ** 1.2
        is_full_flip = True
        muscle_boost = 0.20
    elif style_id == "anime_whip_hitstop":
        # Subtle punchy vertical bounce + expressive exaggeration
        lift_y = 0.09 * env
        muscle_boost = 0.22

    # Apply BodyT (S[2]), BodyQ (S[3]), and Feet/Hands IK Goals (S[4..11]) cleanly!
    # In Unity HumanoidPose:
    #   S[2] = BodyT (x, y, z)
    #   S[3] = BodyQ (x, y, z, w)
    #   S[4,6,8,10] = LeftFootT, RightFootT, LeftHandT, RightHandT (body-relative offsets!)
    #   S[5,7,9,11] = LeftFootQ, RightFootQ, LeftHandQ, RightHandQ
    q_yaw = _quat_from_axis_angle((0.0, 1.0, 0.0), yaw_rad)
    q_pitch = _quat_from_axis_angle((1.0, 0.0, 0.0), pitch_rad)
    q_delta = _quat_mul(q_yaw, q_pitch)

    # 1. Lift BodyT (S[2])
    if len(sampled["secondary"]) >= 4:
        body_t = np.stack([sampled["secondary"][2][0], sampled["secondary"][2][1], sampled["secondary"][2][2]], axis=1)
        body_t[:, 1] += lift_y
        body_t[:, 2] += back_z
        for c in range(3):
            sampled["secondary"][2][c] = body_t[:, c]

        # 2. Rotate BodyQ (S[3])
        body_q = np.stack([sampled["secondary"][3][c] for c in range(4)], axis=1)
        new_bq = _fix_quat_hemisphere(_quat_mul(q_delta, body_q))
        norms = np.linalg.norm(new_bq, axis=1, keepdims=True)
        new_bq = new_bq / np.maximum(norms, 1e-8)
        for c in range(4):
            sampled["secondary"][3][c] = new_bq[:, c]

        # 3. Rotate IK goals S[4..11] cleanly with the body!
        # Notice S[4,6,8,10] are already in BodyT-relative coordinates (feet around y = -0.80, hands around y = 0.0):
        # For a full backflip, tuck the feet closer to BodyT at the apex (`1 - 0.38 * tuck_env`) BEFORE rotating
        # so the character forms a crisp aerial gymnastics tuck instead of rigid straight-legged plank!
        for pos_idx, rot_idx in ((4, 5), (6, 7), (8, 9), (10, 11)):
            if rot_idx < len(sampled["secondary"]):
                g_pos = np.stack([sampled["secondary"][pos_idx][c] for c in range(3)], axis=1)
                if is_full_flip:
                    if pos_idx in (4, 6):
                        # Tuck feet up toward hips & slightly forward during mid-air flip apex!
                        g_pos[:, 1] *= (1.0 - 0.42 * tuck_env)
                        g_pos[:, 2] += 0.16 * tuck_env
                    g_pos = _rotate_vec3_by_quat(g_pos, q_delta)
                else:
                    g_pos = _rotate_vec3_by_quat(g_pos, q_delta)
                    g_pos[:, 1] += lift_y * 0.85
                for c in range(3):
                    sampled["secondary"][pos_idx][c] = g_pos[:, c]

                g_rot = np.stack([sampled["secondary"][rot_idx][c] for c in range(4)], axis=1)
                new_gr = _fix_quat_hemisphere(_quat_mul(q_delta, g_rot))
                new_gr = new_gr / np.maximum(np.linalg.norm(new_gr, axis=1, keepdims=True), 1e-8)
                for c in range(4):
                    sampled["secondary"][rot_idx][c] = new_gr[:, c]

    # 4. Expressive upper-body muscle exaggeration (makes strikes look snappier/flashier!)
    if muscle_boost > 0.0:
        for gi in cats.get("upper_groups", set()):
            if gi >= len(sampled["primary"]):
                continue
            for ti, tr in enumerate(tpl["primary"][gi]["tracks"]):
                if (tr["packed"] & 0xFFFF) == 3:  # Humanoid muscle channel
                    vals = sampled["primary"][gi][ti]
                    base = vals[0] * (1.0 - u) + vals[-1] * u
                    delta = vals - base
                    sampled["primary"][gi][ti] = np.clip(base + delta * (1.0 + muscle_boost * env), -1.35, 1.35)

    # 5. CRITICAL: Recompute P[91]/P[155] (`Hip_J` pelvis bone transform) and all 36 `HLP_`
    #    helper bones from the updated BodyT/BodyQ + muscles! Without this, Rukhanka ECS drives
    #    the skeleton's `Hip_J` using the unmodified stock pelvis transform and ignores BodyT/BodyQ!
    remix._recompute_procedural_hip_and_hlp(sampled, tpl)

    return remix._pack_sampled_to_ecs_blob(sampled, tpl, out_times, flags=orig_flags)


def build_length_matched_swap_blob(
    source_bundle_hash: int,
    source_clip_name: str,
    target_bundle_hash: int,
    target_clip_name: str,
    mirror: bool = False,
    game_root: Path = core.DEFAULT_GAME_ROOT,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> bytes:
    """
    Take ANY source animation (another class's attack, an outfit perform, or an emote) and
    automatically time-warp & compact it to match `target_clip_name`'s EXACT stock duration
    and flags!
    """
    tgt_raw = core.extract_stock_emote_blob(game_root, target_bundle_hash, target_clip_name)
    tgt_hdr = core.parse_ecs_blob_header(tgt_raw)
    tgt_dur = float(tgt_hdr["duration"])

    src_raw = core.extract_stock_emote_blob(game_root, source_bundle_hash, source_clip_name)
    src_hdr = core.parse_ecs_blob_header(src_raw)
    src_dur = float(src_hdr["duration"])

    if tgt_dur <= 0.01 or src_dur <= 0.01:
        raise ValueError("Source or target clip has invalid duration.")

    speed_ratio = src_dur / tgt_dur
    if progress_cb:
        progress_cb(
            f"Length-matching {source_clip_name} ({src_dur:.2f}s) -> {target_clip_name} ({tgt_dur:.2f}s) at {speed_ratio:.2f}x..."
        )
    return remix.build_compact_stock_emote(
        source_clip_name,
        source_bundle_hash,
        speed=speed_ratio,
        mirror=mirror,
        game_root=game_root,
        progress_cb=progress_cb,
    )


# =============================================================================
# 3. SKILL PARTICLE VFX OVERHAULER (COLOR, SCALE, BURST DENSITY, TURBULENCE)
# =============================================================================

VFX_THEMES: dict[str, dict] = {
    "abyssal_glacier_ultralight": {
        "label": "Abyssal Glacier (Zero-Stutter Raid/Dummy Max FPS) — Hidden Lance/Comet + Ultra-Light AoEs",
        "description": "Baked directly into skill prefab bundles (0.00ms Lua overhead, zero stutters, hair & weapon 100% untouched!): completely hides Frost Lance & Frost Comet spam VFX, strips veryhigh/high/middle/low layers + Noise/Collision/Trails/SubEmitters on Meteor Storm, Blizzard, Crystal Veil & Permafrost, leaving only crisp minimal cobalt-blue core AoE silhouettes.",
        "rgb": (0.04, 0.22, 0.98),
        "accent_rgb": (0.38, 0.88, 1.00),
        "deep_rgb": (0.02, 0.08, 0.42),
        "edge_rgb": (0.78, 0.97, 1.00),
        "hdr_boost": 1.25,
        "size_mult": 0.65,
        "speed_mult": 1.05,
        "density_mult": 0.20,
        "strip_noise": True,
        "strip_collision": True,
        "strip_trails": True,
        "strip_subemitters": True,
        "strip_vfx_tiers": ("veryhigh", "high", "middle", "low"),
        "hide_prefab_tokens": ("icespear", "waterspear", "icicle", "icecomet", "fallice", "spattack01_skin01", "spskill08", "utl_meteorite", "utl_boom"),
        "skip_prefab_tokens": ("p_fx_wp_",),
        "max_particles_cap": 3,
        "max_rate_cap": 8.0,
        "max_burst_cap": 2,
    },
    "abyssal_glacier_fps": {
        "label": "Abyssal Glacier (Ultra-FPS Combat) — Clean Cobalt & Diamond Blue",
        "description": "Keeps your signature Abyssal Glacier cobalt & diamond-blue colors while stripping 65%+ of combat particle overdraw, disabling CPU-heavy 3D particle Noise & Collision modules, and capping burst spam so Frost Lance / Meteor / Blizzard bursts stay locked at high FPS!",
        "rgb": (0.04, 0.22, 0.98),
        "accent_rgb": (0.38, 0.88, 1.00),
        "deep_rgb": (0.02, 0.08, 0.42),
        "edge_rgb": (0.78, 0.97, 1.00),
        "hdr_boost": 1.35,
        "size_mult": 0.72,
        "speed_mult": 1.08,
        "density_mult": 0.35,
        "strip_noise": True,
        "strip_collision": True,
        "max_particles_cap": 35,
        "max_rate_cap": 45.0,
        "max_burst_cap": 16,
    },
    "abyssal_glacier": {
        "label": "Abyssal Glacier — Deep Cobalt & Glacial Diamond Blue",
        "description": "High-contrast Frost Mage signature: deep midnight sapphire cores, electric glacier-cyan arcs & icy white-blue HDR crystal edges (1.42x scale, 1.95x bursts).",
        "rgb": (0.04, 0.22, 0.98),          # Deep royal cobalt / midnight sapphire
        "accent_rgb": (0.38, 0.88, 1.00),   # Electric glacial ice-blue
        "edge_rgb": (0.76, 0.96, 1.00),     # Crisp icy diamond specular/fresnel
        "deep_rgb": (0.02, 0.10, 0.52),     # Abyssal dark ocean-indigo core
        "hdr_boost": 1.48,
        "size_mult": 1.42,
        "speed_mult": 1.22,
        "density_mult": 1.95,
        "noise_boost": 0.40,
    },
    "cosmic_void": {
        "label": "Cosmic Void — Abyssal Violet & Magenta",
        "description": "Transforms attacks into glowing violet-magenta cosmic energy with 1.4x larger bursts & 1.8x more particles.",
        "rgb": (0.78, 0.18, 1.00),
        "accent_rgb": (1.00, 0.35, 0.85),
        "hdr_boost": 1.35,
        "size_mult": 1.40,
        "speed_mult": 1.20,
        "density_mult": 1.85,
        "noise_boost": 0.45,
    },
    "sakura_rose": {
        "label": "Sakura Blossom — Rose Pink & Gold",
        "description": "Soft glowing cherry-blossom pink & rose-gold skill bursts with 1.35x particle scale and swirling petals.",
        "rgb": (1.00, 0.38, 0.68),
        "accent_rgb": (1.00, 0.82, 0.45),
        "hdr_boost": 1.30,
        "size_mult": 1.35,
        "speed_mult": 1.15,
        "density_mult": 1.75,
        "noise_boost": 0.55,
    },
    "solar_supernova": {
        "label": "Solar Supernova — Molten Gold & Ember",
        "description": "Blazing golden-amber solar flares with 1.45x larger explosions and 2.0x particle density.",
        "rgb": (1.00, 0.65, 0.10),
        "accent_rgb": (1.00, 0.92, 0.45),
        "hdr_boost": 1.45,
        "size_mult": 1.45,
        "speed_mult": 1.25,
        "density_mult": 2.00,
        "noise_boost": 0.35,
    },
    "emerald_astral": {
        "label": "Emerald Astral — Neon Jade & Mint",
        "description": "Hyper-clean iridescent jade/emerald starlight attacks with 1.35x scale and crisp trails.",
        "rgb": (0.12, 1.00, 0.62),
        "accent_rgb": (0.45, 1.00, 0.95),
        "hdr_boost": 1.35,
        "size_mult": 1.35,
        "speed_mult": 1.20,
        "density_mult": 1.75,
        "noise_boost": 0.30,
    },
    "crimson_bloodmoon": {
        "label": "Crimson Bloodmoon — Ruby & Scarlet Flare",
        "description": "Dramatic crimson-scarlet anime boss-tier impact sparks with 1.4x scale and 1.9x burst count.",
        "rgb": (1.00, 0.10, 0.22),
        "accent_rgb": (1.00, 0.42, 0.15),
        "edge_rgb": (1.00, 0.72, 0.55),
        "deep_rgb": (0.48, 0.02, 0.08),
        "hdr_boost": 1.45,
        "size_mult": 1.40,
        "speed_mult": 1.30,
        "density_mult": 1.90,
        "noise_boost": 0.40,
    },
    "storm_lightning": {
        "label": "Tempest Lightning — Arc Violet & High-Voltage Cyan",
        "description": "Crackling storm-arc indigo lightning with blinding white-blue electric plasma cores and 1.4x shock bursts.",
        "rgb": (0.28, 0.52, 1.00),
        "accent_rgb": (0.68, 0.88, 1.00),
        "edge_rgb": (0.90, 0.96, 1.00),
        "deep_rgb": (0.18, 0.06, 0.68),
        "hdr_boost": 1.55,
        "size_mult": 1.38,
        "speed_mult": 1.30,
        "density_mult": 1.90,
        "noise_boost": 0.45,
    },
    "verdant_nature": {
        "label": "Verdant Sylvan — Bioluminescent Emerald & Sun-Gold",
        "description": "Enchanted forest energy: luminous emerald-jade leaves, spring mint rim glow, and warm sunlit pollen bursts.",
        "rgb": (0.10, 0.82, 0.36),
        "accent_rgb": (0.58, 1.00, 0.52),
        "edge_rgb": (0.96, 1.00, 0.62),
        "deep_rgb": (0.04, 0.34, 0.18),
        "hdr_boost": 1.40,
        "size_mult": 1.35,
        "speed_mult": 1.15,
        "density_mult": 1.85,
        "noise_boost": 0.50,
    },
    "abyssal_amethyst": {
        "label": "Abyssal Void — Obsidian Indigo & Neon Amethyst",
        "description": "Dark celestial eclipse energy: pitch-indigo shadow cores wrapped in electric violet-lavender arcs.",
        "rgb": (0.48, 0.12, 0.98),
        "accent_rgb": (0.82, 0.48, 1.00),
        "edge_rgb": (0.95, 0.82, 1.00),
        "deep_rgb": (0.12, 0.02, 0.32),
        "hdr_boost": 1.45,
        "size_mult": 1.40,
        "speed_mult": 1.22,
        "density_mult": 1.90,
        "noise_boost": 0.40,
    },
    "cryo_overdrive": {
        "label": "Cryo Diamond Overdrive — Hyper Electric Ice",
        "description": "Keeps Frost Mage's iconic ice palette but cranked to 11: blinding cyan-diamond HDR glow, 1.45x scale, 2.2x bursts!",
        "rgb": (0.25, 0.88, 1.00),
        "accent_rgb": (0.82, 0.97, 1.00),
        "hdr_boost": 1.50,
        "size_mult": 1.45,
        "speed_mult": 1.25,
        "density_mult": 2.20,
        "noise_boost": 0.35,
    },
    "clean_raid_fps": {
        "label": "Clean Raid Visibility (Smaller Particles + Max FPS)",
        "description": "Shrinks cluttered particle clouds to 0.62x size and 0.55x density so you can always see boss telegraphs cleanly.",
        "rgb": None,
        "accent_rgb": None,
        "hdr_boost": 1.00,
        "size_mult": 0.62,
        "speed_mult": 1.00,
        "density_mult": 0.55,
        "noise_boost": 0.0,
    },
}


def discover_class_vfx_prefabs(
    game_root: Path,
    class_id: str,
    include_cash_skins: bool = False,
) -> list[dict]:
    """Return all skill VFX prefabs for `class_id` from Patch/64180359.bytes."""
    cfg = PLAYABLE_CLASSES[class_id]
    vfx_folder = cfg["vfx_folder"]
    catalog = core.container_dir(game_root) / "Patch" / "64180359.bytes"
    if not catalog.exists():
        return []
    prefix = f"address:effect/skill/{vfx_folder}/"
    out: list[dict] = []
    seen: set[int] = set()
    with catalog.open("r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if prefix not in line:
                continue
            parts = line.strip().split(" ->>>> ")
            if len(parts) < 3:
                continue
            addr = parts[0].split("address:", 1)[1]
            name = addr.rsplit("/", 1)[-1]
            if not include_cash_skins and any(s in name for s in ("_skin0", "_halloween", "_inkwash", "_platinum")):
                continue
            try:
                bh = int(parts[2].split("bundleHash:", 1)[1])
            except ValueError:
                continue
            if bh in seen:
                continue
            seen.add(bh)
            is_core = any(kw in name.lower() for kw in cfg["key_vfx_keywords"])
            out.append({"name": name, "address": addr, "bundle_hash": bh, "is_core": is_core})
    out.sort(key=lambda x: (not x["is_core"], x["name"]))
    return out


def pack_unityfs_lzma_exact(
    cab_name: str,
    cab_bytes: bytes,
    target_size: Optional[int],
    engine_version: str = "2022.3.59f1",
    extra_files: Optional[list[tuple[str, bytes, int]]] = None,
) -> tuple[bytes, int, int]:
    """Pack a single- or multi-file UnityFS v8 bundle (preserving .resS/.resource!) using Unity-native LZMA."""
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

    filters = [{"id": lzma.FILTER_LZMA1, "lc": 3, "lp": 0, "pb": 2, "dict_size": 1 << 19}]
    comp_data = lzma.compress(raw_stream, format=lzma.FORMAT_RAW, filters=filters)
    props = struct.pack("<BI", (2 * 5 + 0) * 9 + 3, 1 << 19)
    lzma_block = props + comp_data

    bi = bytearray(16)
    bi += struct.pack(">I", 1)
    bi += struct.pack(">IIH", len(raw_stream), len(lzma_block), 1)  # flag 1 = LZMA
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
    raw_total = hdr_end + bi_pad + len(bi_comp) + data_pad + len(lzma_block)

    if target_size is not None:
        if raw_total > target_size:
            raise ValueError(
                f"LZMA repacked VFX bundle ({raw_total:,} B) still exceeds fixed slot ({target_size:,} B)."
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
    out += lzma_block
    if trailing:
        out += b"\x00" * trailing
    return bytes(out), raw_total, trailing


def _tint_color_dict(col: dict, rgb: tuple[float, float, float], preserve_hdr: bool = True, hdr_boost: float = 1.0) -> None:
    if not isinstance(col, dict) or "r" not in col:
        return
    r, g, b = float(col["r"]), float(col["g"]), float(col["b"])
    mag = max(r, g, b)
    if mag <= 0.005:
        return
    if preserve_hdr:
        scale = mag * hdr_boost
        col["r"] = float(rgb[0] * scale)
        col["g"] = float(rgb[1] * scale)
        col["b"] = float(rgb[2] * scale)
    else:
        lum = max(0.25, min(1.0, mag))
        col["r"] = float(min(1.0, rgb[0] * lum))
        col["g"] = float(min(1.0, rgb[1] * lum))
        col["b"] = float(min(1.0, rgb[2] * lum))


def apply_vfx_theme_to_bundle(
    game_root: Path,
    bundle_hash: int,
    theme_id: str,
    custom_size_mult: Optional[float] = None,
    custom_density_mult: Optional[float] = None,
) -> dict:
    """
    Backup `bundle_hash` if needed, apply particle scale / density / speed / color-over-lifetime /
    HDR material tinting, verify round-trip readability, and write back into game install.
    """
    theme = VFX_THEMES[theme_id]
    size_mult = float(custom_size_mult if custom_size_mult is not None else theme["size_mult"])
    density_mult = float(custom_density_mult if custom_density_mult is not None else theme["density_mult"])
    speed_mult = float(theme["speed_mult"])
    strip_noise = bool(theme.get("strip_noise", False))
    strip_collision = bool(theme.get("strip_collision", False))
    strip_trails = bool(theme.get("strip_trails", False))
    strip_subemitters = bool(theme.get("strip_subemitters", False))
    strip_vfx_tiers = {str(t).lower() for t in (theme.get("strip_vfx_tiers") or ())}
    hide_tokens = tuple(str(t).lower() for t in (theme.get("hide_prefab_tokens") or ()))
    skip_tokens = tuple(str(t).lower() for t in (theme.get("skip_prefab_tokens") or ()))
    max_p_cap = int(theme.get("max_particles_cap", 500))
    max_rate_cap = theme.get("max_rate_cap")
    max_burst_cap = theme.get("max_burst_cap")
    rgb = theme["rgb"]
    accent_rgb = theme["accent_rgb"]
    edge_rgb = theme.get("edge_rgb") or accent_rgb or rgb
    deep_rgb = theme.get("deep_rgb") or rgb
    hdr_boost = float(theme["hdr_boost"])

    backup_path = core.ensure_bundle_backup(game_root, bundle_hash)
    loc = core.locate_bundle(game_root, bundle_hash)
    orig = backup_path.read_bytes()
    env = UnityPy.load(orig)

    # Detect prefab root names so we can safely skip weapon VFX (`p_fx_wp_*`) and cleanly hide Lance/Comet spam!
    go_names_lower = []
    if skip_tokens or hide_tokens:
        for obj in env.objects:
            if obj.type.name == "GameObject":
                try:
                    nm = (obj.read().m_Name or "").lower()
                    if nm:
                        go_names_lower.append(nm)
                except Exception:
                    pass
    if skip_tokens and any(tok in nm for nm in go_names_lower for tok in skip_tokens):
        return {"bundle_hash": bundle_hash, "skipped": True, "ps": 0, "mats": 0}
    hide_entire_prefab = bool(hide_tokens and any(tok in nm for nm in go_names_lower for tok in hide_tokens))

    # Build Transform parent map so stripped tier children (`veryhigh`/`high`/`middle`/`low`) also get their
    # ParticleSystem Emission + Renderer disabled (prevents BPSR C# EffectLod from re-enabling them at runtime!)
    stripped_go_ids: set[int] = set()
    if strip_vfx_tiers and not hide_entire_prefab:
        go_names_by_id: dict[int, str] = {}
        tr_parent: dict[int, int] = {}
        go_to_tr: dict[int, int] = {}
        tr_to_go: dict[int, int] = {}
        for obj in env.objects:
            if obj.type.name == "GameObject":
                tt = obj.read_typetree()
                go_names_by_id[obj.path_id] = str(tt.get("m_Name", "")).lower()
            elif obj.type.name == "Transform":
                tt = obj.read_typetree()
                gp = tt.get("m_GameObject", {}).get("m_PathID", 0)
                fp = tt.get("m_Father", {}).get("m_PathID", 0)
                tr_parent[obj.path_id] = fp
                go_to_tr[gp] = o_pid = obj.path_id
                tr_to_go[o_pid] = gp
        for gid in go_names_by_id:
            cur_tr = go_to_tr.get(gid, 0)
            depth = 0
            while cur_tr and depth < 10:
                cg = tr_to_go.get(cur_tr, 0)
                if go_names_by_id.get(cg, "") in strip_vfx_tiers:
                    stripped_go_ids.add(gid)
                    break
                cur_tr = tr_parent.get(cur_tr, 0)
                depth += 1

    ps_edited = 0
    mat_edited = 0
    go_edited = 0

    for obj in env.objects:
        if obj.type.name == "GameObject" and (strip_vfx_tiers or hide_entire_prefab):
            tt = obj.read_typetree()
            nm_low = str(tt.get("m_Name", "")).lower()
            if (hide_entire_prefab and nm_low in ("veryhigh", "high", "middle", "low", "verylow")) or (nm_low in strip_vfx_tiers):
                if tt.get("m_IsActive", 1) != 0:
                    tt["m_IsActive"] = 0
                    obj.save_typetree(tt)
                    go_edited += 1
        elif obj.type.name in ("ParticleSystemRenderer", "MeshRenderer", "TrailRenderer", "LineRenderer"):
            tt = obj.read_typetree()
            gp = tt.get("m_GameObject", {}).get("m_PathID", 0)
            if hide_entire_prefab or (gp in stripped_go_ids):
                if tt.get("m_Enabled", 1) != 0:
                    tt["m_Enabled"] = 0
                    obj.save_typetree(tt)
                    ps_edited += 1
        elif obj.type.name == "ParticleSystem":
            tt = obj.read_typetree()
            gp = tt.get("m_GameObject", {}).get("m_PathID", 0)
            kill_this_ps = hide_entire_prefab or (gp in stripped_go_ids)
            init = tt.get("InitialModule")
            if isinstance(init, dict):
                # 1. Scale particle count cap (allow scaling DOWN for FPS optimization!)
                if "maxNumParticles" in init and init["maxNumParticles"] > 0:
                    scaled_mp = 1 if kill_this_ps else int(round(init["maxNumParticles"] * density_mult))
                    init["maxNumParticles"] = max(1, min(max_p_cap, scaled_mp))
                # 2. Scale particle size (handles uniform & 3D size curves)
                for skey in ("startSize", "startSizeY", "startSizeZ"):
                    ss = init.get(skey)
                    if isinstance(ss, dict) and "scalar" in ss:
                        ss["scalar"] = 0.0 if kill_this_ps else float(ss["scalar"]) * size_mult
                # 3. Scale start speed slightly for punchier spread
                sp = init.get("startSpeed")
                if isinstance(sp, dict) and "scalar" in sp:
                    sp["scalar"] = float(sp["scalar"]) * speed_mult
                # 4. Tint StartColor (dark royal cobalt <-> electric glacial light blue)
                if rgb is not None and isinstance(init.get("startColor"), dict):
                    sc = init["startColor"]
                    _tint_color_dict(sc.get("maxColor"), accent_rgb or rgb, preserve_hdr=False)
                    _tint_color_dict(sc.get("minColor"), deep_rgb or rgb, preserve_hdr=False)

            # 5. Scale emission rate & bursts (or disable completely when hiding Lance/Comet spam!)
            emis = tt.get("EmissionModule")
            if isinstance(emis, dict):
                if kill_this_ps:
                    emis["enabled"] = False
                rot = emis.get("rateOverTime")
                if isinstance(rot, dict) and "scalar" in rot and rot["scalar"] > 0:
                    new_rate = 0.0 if kill_this_ps else float(rot["scalar"]) * density_mult
                    if max_rate_cap is not None:
                        new_rate = min(float(max_rate_cap), new_rate)
                    rot["scalar"] = new_rate
                for b in emis.get("m_Bursts", []):
                    cc = b.get("countCurve")
                    if isinstance(cc, dict) and "scalar" in cc and cc["scalar"] > 0:
                        new_burst = 0.0 if kill_this_ps else max(1.0, round(float(cc["scalar"]) * density_mult))
                        if max_burst_cap is not None:
                            new_burst = min(float(max_burst_cap), new_burst)
                        cc["scalar"] = new_burst

            # 5B. Strip CPU-heavy 3D Curl Noise, Collisions, Trails & SubEmitters when optimizing for combat FPS
            if strip_noise or kill_this_ps:
                nm = tt.get("NoiseModule")
                if isinstance(nm, dict) and nm.get("enabled"):
                    nm["enabled"] = False
            if strip_collision or kill_this_ps:
                cm_col = tt.get("CollisionModule")
                if isinstance(cm_col, dict) and cm_col.get("enabled"):
                    cm_col["enabled"] = False
            if strip_trails or kill_this_ps:
                tm = tt.get("TrailModule")
                if isinstance(tm, dict) and tm.get("enabled"):
                    tm["enabled"] = False
            if strip_subemitters or kill_this_ps:
                sm = tt.get("SubModule")
                if isinstance(sm, dict) and sm.get("enabled"):
                    sm["enabled"] = False

            # 6. Tint ColorOverLifetime gradients (bright glacial start -> rich cobalt mid -> deep midnight fade)
            if rgb is not None:
                cm = tt.get("ColorModule")
                if isinstance(cm, dict) and cm.get("enabled"):
                    grad_wrap = cm.get("gradient", {})
                    for gname in ("maxGradient", "minGradient"):
                        g = grad_wrap.get(gname)
                        if isinstance(g, dict):
                            nkeys = int(g.get("m_NumColorKeys", 0))
                            for ki in range(nkeys):
                                kname = f"key{ki}"
                                if kname in g:
                                    if ki == 0:
                                        use_rgb = accent_rgb or rgb
                                    elif ki == nkeys - 1:
                                        use_rgb = deep_rgb or rgb
                                    else:
                                        use_rgb = rgb
                                    _tint_color_dict(g[kname], use_rgb, preserve_hdr=False)

            obj.save_typetree(tt)
            ps_edited += 1

        elif obj.type.name == "Material" and rgb is not None:
            tt = obj.read_typetree()
            props = tt.get("m_SavedProperties", {})
            changed = False
            for k, col in props.get("m_Colors", []):
                # Standard VFX & Trail shader channels
                if k in ("_MainColor", "_Color", "_TintColor", "_BaseColor"):
                    _tint_color_dict(col, rgb, preserve_hdr=True, hdr_boost=hdr_boost)
                    changed = True
                elif k in ("_SubColor", "_ColorIn", "_GradientColorA1", "_GradientColorA2"):
                    # Inner crystal core & deep secondary shadows -> rich dark sapphire/cobalt!
                    _tint_color_dict(col, deep_rgb, preserve_hdr=True, hdr_boost=min(hdr_boost, 1.25))
                    changed = True
                elif k in ("_EdgeColor", "_FresnelColor", "_EmissiveColor", "_DissolutionColor01", "_DissolveRangeCol", "_DisslutionLineColor", "_ColorOut", "_OutLightColor", "_SpecularColor", "_GradientColorB1", "_GradientColorB2"):
                    # Crystal facets, Fresnel rim, dissolve highlights & specular shine -> electric glacial light-blue/diamond!
                    use_c = edge_rgb if k in ("_ColorOut", "_OutLightColor", "_SpecularColor", "_EdgeColor", "_GradientColorB1", "_GradientColorB2") else (accent_rgb or rgb)
                    _tint_color_dict(col, use_c, preserve_hdr=True, hdr_boost=hdr_boost)
                    changed = True
            if changed:
                obj.save_typetree(tt)
                mat_edited += 1

    if ps_edited == 0 and mat_edited == 0 and go_edited == 0:
        return {"bundle_hash": bundle_hash, "skipped": True, "ps": 0, "mats": 0}

    items = list(env.file.files.items())
    cab_name, cab_file = items[0]
    cab_bytes = cab_file.save()
    extra_files = []
    for extra_name, extra_obj in items[1:]:
        if hasattr(extra_obj, "save"):
            eb = extra_obj.save()
        elif hasattr(extra_obj, "bytes"):
            eb = bytes(extra_obj.bytes)
        else:
            eb = bytes(extra_obj)
        extra_files.append((extra_name, eb, 0))
    eng = env.file.version_engine or "2022.3.59f1"
    target_size = loc.length if loc.source_type == "pkg" else None

    try:
        repacked, raw_tot, pad = core.pack_unityfs_exact(
            cab_name, cab_bytes, target_size=target_size, engine_version=eng, extra_files=extra_files or None
        )
        comp_mode = "lz4hc"
    except ValueError:
        repacked, raw_tot, pad = pack_unityfs_lzma_exact(
            cab_name, cab_bytes, target_size=target_size, engine_version=eng, extra_files=extra_files or None
        )
        comp_mode = "lzma"

    # Verify round-trip load before writing to disk
    venv = UnityPy.load(repacked)
    if sum(1 for _ in venv.objects) == 0:
        raise RuntimeError(f"VFX round-trip verification failed for bundle {bundle_hash}")

    core._write_bundle_bytes(loc, repacked)
    return {
        "bundle_hash": bundle_hash,
        "skipped": False,
        "ps": ps_edited,
        "mats": mat_edited,
        "comp_mode": comp_mode,
        "raw_total": raw_tot,
        "trailing_pad": pad,
    }


def _repack_and_write_vfx_env(game_root: Path, bundle_hash: int, env) -> dict:
    """Repack a modified UnityPy env with LZ4HC -> LZMA fallback, verify round-trip, and write to disk."""
    loc = core.locate_bundle(game_root, bundle_hash)
    items = list(env.file.files.items())
    cab_name, cab_file = items[0]
    cab_bytes = cab_file.save()
    extra_files = []
    for extra_name, extra_obj in items[1:]:
        if hasattr(extra_obj, "save"):
            eb = extra_obj.save()
        elif hasattr(extra_obj, "bytes"):
            eb = bytes(extra_obj.bytes)
        else:
            eb = bytes(extra_obj)
        extra_files.append((extra_name, eb, 0))
    eng = env.file.version_engine or "2022.3.59f1"
    target_size = loc.length if loc.source_type == "pkg" else None

    try:
        repacked, raw_tot, pad = core.pack_unityfs_exact(
            cab_name, cab_bytes, target_size=target_size, engine_version=eng, extra_files=extra_files or None
        )
        comp_mode = "lz4hc"
    except ValueError:
        repacked, raw_tot, pad = pack_unityfs_lzma_exact(
            cab_name, cab_bytes, target_size=target_size, engine_version=eng, extra_files=extra_files or None
        )
        comp_mode = "lzma"

    venv = UnityPy.load(repacked)
    if sum(1 for _ in venv.objects) == 0:
        raise RuntimeError(f"Round-trip verification failed for bundle {bundle_hash}")

    core._write_bundle_bytes(loc, repacked)
    return {
        "bundle_hash": bundle_hash,
        "comp_mode": comp_mode,
        "raw_total": raw_tot,
        "trailing_pad": pad,
    }


# =============================================================================
# 4. 3D PROJECTILE / SUMMON MODEL SCULPTOR & EXTERNAL MATERIAL RECOLORER
# =============================================================================

MESH_MORPH_PRESETS: dict[str, dict] = {
    "spiral_colossal": {
        "label": "Spiral Helical Lance & Colossal Crystal (1.45x + 450° Twist)",
        "description": "Transforms 3D Ice Spears, Meteors, & Spikes into massive 1.45x twisted helical energy lances & faceted crystal meteors.",
        "scale_long": 1.45,
        "scale_rad": 1.32,
        "twist_turns": 1.25,
        "flute_amp": 0.22,
        "flute_lobes": 4.0,
        "spike_amp": 0.14,
    },
    "colossal_titan": {
        "label": "Colossal Boss-Tier Scale (1.75x Giant Spears & Meteors)",
        "description": "Scales summoned 3D Ice Spears, Comets, and Meteorites up to giant 1.75x raid-boss proportions with crisp faceted edges.",
        "scale_long": 1.75,
        "scale_rad": 1.55,
        "twist_turns": 0.25,
        "flute_amp": 0.12,
        "flute_lobes": 6.0,
        "spike_amp": 0.10,
    },
    "vortex_drill": {
        "label": "Hyper Vortex Drill (2.5-Turn Corkscrew + Razor Fins)",
        "description": "Twists spears, icicles, and meteors into aggressive spinning anime corkscrew drills with sharp fin ridges.",
        "scale_long": 1.50,
        "scale_rad": 1.25,
        "twist_turns": 2.50,
        "flute_amp": 0.30,
        "flute_lobes": 3.0,
        "spike_amp": 0.18,
    },
    "crystalline_blade": {
        "label": "Razor Crystalline Greatsword (Long, Sleek, Flattened)",
        "description": "Reshapes spears & spikes into razor-thin elongated crystal greatsword blades (1.85x long, sleek flattened cross-section).",
        "scale_long": 1.85,
        "scale_rad": 1.05,
        "flatten_axis": 0.38,
        "twist_turns": 0.0,
        "flute_amp": 0.15,
        "flute_lobes": 2.0,
        "spike_amp": 0.08,
    },
    "clean_compact": {
        "label": "Compact Sleek Projectiles (0.70x Clean Raid Sightlines)",
        "description": "Shrinks bulky summoned ice pillars/meteors to 0.70x so bosses and ground telegraphs stay crystal clear.",
        "scale_long": 0.72,
        "scale_rad": 0.68,
        "twist_turns": 0.0,
        "flute_amp": 0.0,
        "flute_lobes": 0.0,
        "spike_amp": 0.0,
    },
}


def discover_class_dependency_assets(
    game_root: Path,
    class_id: str,
    prefabs: Optional[list[dict]] = None,
) -> dict[str, list[dict]]:
    """
    Parse the BPSR catalog dependency table (`DepsDictCount` in Patch/64180359.bytes) to find all
    dedicated external Material bundles and 3D Projectile/Summon Mesh bundles used by `class_id`.
    """
    if prefabs is None:
        prefabs = discover_class_vfx_prefabs(game_root, class_id, include_cash_skins=False)
    cfg = PLAYABLE_CLASSES[class_id]
    vfx_folder = cfg["vfx_folder"].lower()
    class_tokens = {vfx_folder, class_id.split("-")[0].lower()}
    if class_id == "boyce-01":
        class_tokens.update({"ice", "frost", "bing", "snow", "water", "spear", "comet", "meteor"})
    elif class_id == "olvera-01":
        class_tokens.update({"olvera", "tooknife", "blade", "knife", "slash"})
    elif class_id == "tina-01":
        class_tokens.update({"dina", "tina", "wind", "spear", "blade"})
    elif class_id == "rodri-01":
        class_tokens.update({"rodri", "arrow", "bow"})
    elif class_id == "guitar-01":
        class_tokens.update({"guitar", "note", "yinfu"})
    elif class_id == "iruna-01":
        class_tokens.update({"iruna", "yiluna", "star", "xingxing"})
    elif class_id == "tata-01":
        class_tokens.update({"tata", "tatta", "axe", "flame"})
    elif class_id == "comeau-01":
        class_tokens.update({"comeau", "shield", "sword"})
    elif class_id == "farfara-01":
        class_tokens.update({"farfara", "fafala", "flower", "vine", "leaf"})

    target_bhs = {p["bundle_hash"]: p["name"] for p in prefabs}
    cat = core.container_dir(game_root) / "Patch" / "64180359.bytes"
    if not cat.exists():
        return {"materials": [], "meshes": []}

    # Build dependency ownership across ALL 9 classes so class-exclusive materials & 3D attack
    # meshes (e.g. Marksman arrows, Heavy Guardian waves, Shield Knight slashes) are automatically
    # discovered even if their internal Unity asset name doesn't contain the class name!
    other_class_prefab_bhs: set[int] = set()
    for ocid in PLAYABLE_CLASSES:
        if ocid != class_id:
            for op in discover_class_vfx_prefabs(game_root, ocid, include_cash_skins=False):
                other_class_prefab_bhs.add(op["bundle_hash"])

    dep_bhs: set[int] = set()
    other_dep_bhs: set[int] = set()
    cur_bh: Optional[int] = None
    in_deps = False
    with cat.open("r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if not in_deps:
                if line.startswith("DepsDictCount:"):
                    in_deps = True
                continue
            s = line.strip()
            if s.startswith("bundleHash:"):
                bh = int(s.split(":", 1)[1])
                if bh in target_bhs:
                    cur_bh = bh
                elif bh in other_class_prefab_bhs:
                    cur_bh = -bh
                else:
                    cur_bh = None
            elif cur_bh is not None and s.startswith("-------> bundleHash:"):
                dbh = int(s.split(":", 1)[1])
                if cur_bh > 0:
                    dep_bhs.add(dbh)
                else:
                    other_dep_bhs.add(dbh)

    skip_mat_names = {
        "defaultlit", "lambert3", "material #3", "sprites-default", "sprites-mask",
        "default-particlesystem", "default-skybox", "worldgridmaterial", "defaulteffect",
        "particlesunlit", "default_material", "24 - default",
    }
    materials: list[dict] = []
    meshes: list[dict] = []
    for bh in sorted(dep_bhs):
        if bh == 4294967295:
            continue
        is_exclusive = bh not in other_dep_bhs
        try:
            loc = core.locate_bundle(game_root, bh)
            if loc.length > 600_000:
                continue
            bpath = core.get_backup_path(bh)
            raw = bpath.read_bytes() if bpath.exists() else core.read_bundle_bytes(loc)
            env = UnityPy.load(raw)
            mat_names = []
            mesh_names = []
            for o in env.objects:
                if o.type.name == "Material":
                    nm = o.read().m_Name or ""
                    low = nm.lower()
                    if low in skip_mat_names:
                        continue
                    if any(tok in low for tok in class_tokens) or (is_exclusive and nm):
                        mat_names.append(nm)
                elif o.type.name == "Mesh":
                    nm = o.read().m_Name or ""
                    low = nm.lower()
                    if any(tok in low for tok in class_tokens) or (is_exclusive and nm):
                        mesh_names.append(nm)
            if mat_names:
                materials.append({"bundle_hash": bh, "names": mat_names, "size": loc.length})
            if mesh_names:
                meshes.append({"bundle_hash": bh, "names": mesh_names, "size": loc.length})
        except Exception:
            continue

    return {"materials": materials, "meshes": meshes}


def _morph_mesh_typetree(tt: dict, preset: dict) -> bool:
    """Sculpt a Unity Mesh TypeTree's vertex buffer (positions + normals + AABB) in-place."""
    vd = tt.get("m_VertexData")
    if not isinstance(vd, dict):
        return False
    vcount = int(vd.get("m_VertexCount", 0))
    raw_data = vd.get("m_DataSize", b"")
    if vcount < 8 or not raw_data:
        return False
    chans = vd.get("m_Channels", [])
    if not chans or chans[0].get("format", -1) != 0 or chans[0].get("dimension", 0) != 3:
        return False
    if len(raw_data) % vcount != 0:
        return False
    stride = len(raw_data) // vcount
    if stride < 12 or stride % 4 != 0:
        return False

    arr = np.frombuffer(bytes(raw_data), dtype="<f4").reshape(vcount, stride // 4).copy()
    pos = arr[:, 0:3]
    mn = pos.min(axis=0)
    mx = pos.max(axis=0)
    extents = mx - mn
    if float(extents.max()) < 1e-4:
        return False

    long_ax = int(np.argmax(extents))
    other = [a for a in (0, 1, 2) if a != long_ax]
    center = 0.5 * (mn + mx)
    rel = pos - center
    t_norm = rel[:, long_ax] / max(float(extents[long_ax]), 1e-6)  # [-0.5 .. +0.5]

    scale_long = float(preset.get("scale_long", 1.0))
    scale_rad = float(preset.get("scale_rad", 1.0))
    flatten_axis = float(preset.get("flatten_axis", 1.0))
    twist_turns = float(preset.get("twist_turns", 0.0))
    flute_amp = float(preset.get("flute_amp", 0.0))
    flute_lobes = float(preset.get("flute_lobes", 4.0))
    spike_amp = float(preset.get("spike_amp", 0.0))

    u0 = rel[:, other[0]].copy()
    v0 = rel[:, other[1]].copy()
    ang = np.arctan2(v0, u0)

    flute = 1.0
    if flute_amp > 0.0 and flute_lobes > 0.0:
        flute = 1.0 + flute_amp * np.sin(flute_lobes * ang + 6.0 * t_norm)
    if spike_amp > 0.0:
        flute = flute + spike_amp * np.cos(10.0 * t_norm + 2.0 * ang)

    theta = t_norm * (2.0 * math.pi * twist_turns)
    c, s = np.cos(theta), np.sin(theta)
    u_rot = (u0 * c - v0 * s) * scale_rad * flute
    v_rot = (u0 * s + v0 * c) * scale_rad * flatten_axis * flute

    rel[:, other[0]] = u_rot
    rel[:, other[1]] = v_rot
    rel[:, long_ax] *= scale_long
    arr[:, 0:3] = rel + center

    # Rotate vertex normals (channel 1 if float3 at offset 12) so shading follows the helical twist!
    has_nrm = len(chans) > 1 and chans[1].get("format") == 0 and chans[1].get("dimension") == 3 and chans[1].get("offset") == 12
    if has_nrm and (stride // 4) >= 6:
        nrm = arr[:, 3:6]
        nu, nv = nrm[:, other[0]].copy(), nrm[:, other[1]].copy()
        nrm[:, other[0]] = nu * c - nv * s
        nrm[:, other[1]] = nu * s + nv * c
        nlen = np.maximum(np.linalg.norm(nrm, axis=1, keepdims=True), 1e-6)
        arr[:, 3:6] = nrm / nlen

    vd["m_DataSize"] = arr.tobytes()

    # Recompute m_LocalAABB so enlarged 3D spears/meteors are NEVER frustum-culled!
    new_pos = arr[:, 0:3]
    nmin = new_pos.min(axis=0)
    nmax = new_pos.max(axis=0)
    ncen = 0.5 * (nmin + nmax)
    nextent = 0.5 * (nmax - nmin) * 1.15
    aabb = tt.get("m_LocalAABB")
    if isinstance(aabb, dict) and "m_Center" in aabb and "m_Extent" in aabb:
        aabb["m_Center"]["x"], aabb["m_Center"]["y"], aabb["m_Center"]["z"] = float(ncen[0]), float(ncen[1]), float(ncen[2])
        aabb["m_Extent"]["x"], aabb["m_Extent"]["y"], aabb["m_Extent"]["z"] = float(nextent[0]), float(nextent[1]), float(nextent[2])
    return True


def apply_mesh_morph_to_class(
    game_root: Path,
    class_id: str,
    morph_id: str,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """
    Sculpt every 3D projectile / summon Mesh belonging to `class_id` — both external shared Mesh
    bundles (like `bingmao02` Ice Spear, `sm_fx_ice_16_htn` Ice Comet, `sm_fx_ice_18_htn` Blizzard
    Spikes) AND embedded Meshes inside VFX prefabs (like `sm_fx_ice_23_htn` Meteorite)!
    """
    preset = MESH_MORPH_PRESETS[morph_id]
    prefabs = discover_class_vfx_prefabs(game_root, class_id, include_cash_skins=False)
    deps = discover_class_dependency_assets(game_root, class_id, prefabs=prefabs)

    target_bhs: list[tuple[int, str]] = []
    seen: set[int] = set()
    for m in deps["meshes"]:
        if m["bundle_hash"] not in seen:
            seen.add(m["bundle_hash"])
            target_bhs.append((m["bundle_hash"], ", ".join(m["names"])))
    # Also scan prefabs that have embedded Meshes (e.g. Meteorite `p_fx_boyce_utl_meteorite`)
    for p in prefabs:
        bh = p["bundle_hash"]
        if bh in seen:
            continue
        try:
            bpath = core.get_backup_path(bh)
            raw = bpath.read_bytes() if bpath.exists() else core.read_bundle_bytes(core.locate_bundle(game_root, bh))
            env = UnityPy.load(raw)
            if any(o.type.name == "Mesh" for o in env.objects):
                seen.add(bh)
                target_bhs.append((bh, p["name"]))
        except Exception:
            pass

    patched = []
    meshes_sculpted = 0
    errors = []
    for idx, (bh, label) in enumerate(target_bhs, 1):
        if progress_cb:
            progress_cb(f"3D Model [{idx}/{len(target_bhs)}] Sculpting {label}...")
        try:
            bpath = core.ensure_bundle_backup(game_root, bh)
            # Load from CURRENT disk bundle if it's a prefab (to preserve applied VFX colors!), else backup
            loc = core.locate_bundle(game_root, bh)
            is_prefab = any(p["bundle_hash"] == bh for p in prefabs)
            src_raw = core.read_bundle_bytes(loc) if is_prefab else bpath.read_bytes()
            env = UnityPy.load(src_raw)
            # For embedded prefab meshes, restore original mesh vertices first from backup so repeated morphs don't compound!
            orig_meshes = {}
            if is_prefab:
                orig_env = UnityPy.load(bpath.read_bytes())
                for oo in orig_env.objects:
                    if oo.type.name == "Mesh":
                        orig_meshes[oo.path_id] = oo.read_typetree()

            edited = 0
            for o in env.objects:
                if o.type.name == "Mesh":
                    tt = orig_meshes.get(o.path_id, o.read_typetree())
                    if _morph_mesh_typetree(tt, preset):
                        o.save_typetree(tt)
                        edited += 1
            if edited > 0:
                _repack_and_write_vfx_env(game_root, bh, env)
                patched.append(bh)
                meshes_sculpted += edited
        except Exception as exc:
            errors.append((label, str(exc)))

    state = core.load_state()
    vfx_state = dict(state.get("attack_vfx", {}))
    entry = dict(vfx_state.get(class_id, {}))
    prev = set(entry.get("bundles", []))
    prev.update(patched)
    entry["bundles"] = sorted(prev)
    entry["mesh_morph_id"] = morph_id
    entry["mesh_morph_label"] = preset["label"]
    vfx_state[class_id] = entry
    state["attack_vfx"] = vfx_state
    core.save_state(state)

    return {
        "class_id": class_id,
        "morph_id": morph_id,
        "targeted": len(target_bhs),
        "patched_count": len(patched),
        "meshes_sculpted": meshes_sculpted,
        "errors": errors,
    }


def apply_vfx_theme_to_class(
    game_root: Path,
    class_id: str,
    theme_id: str,
    core_only: bool = False,
    include_external_materials: bool = True,
    include_cash_skins: bool = True,
    custom_size_mult: Optional[float] = None,
    custom_density_mult: Optional[float] = None,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """
    Apply a particle VFX theme across a class's skill VFX prefabs (including cash-skin variants!) AND (by default) every dedicated
    external 3D Material bundle (Ice Spear crystal shader, Meteorite rock shader, Blizzard trails, etc.)!
    """
    prefabs = discover_class_vfx_prefabs(game_root, class_id, include_cash_skins=include_cash_skins)
    targets = [p for p in prefabs if p["is_core"]] if core_only else prefabs
    patched = []
    skipped = 0
    errors = []
    total_ps = 0
    total_mats = 0

    for idx, p in enumerate(targets, 1):
        if progress_cb and (idx == 1 or idx % 8 == 0 or idx == len(targets)):
            progress_cb(f"VFX Prefab [{idx}/{len(targets)}] {p['name']}...")
        try:
            res = apply_vfx_theme_to_bundle(
                game_root,
                p["bundle_hash"],
                theme_id,
                custom_size_mult=custom_size_mult,
                custom_density_mult=custom_density_mult,
            )
            if res.get("skipped"):
                skipped += 1
            else:
                patched.append(p["bundle_hash"])
                total_ps += res["ps"]
                total_mats += res["mats"]
        except Exception as exc:
            errors.append((p["name"], str(exc)))

    # Also recolor dedicated external Material bundles (this is what actually colors 3D Ice Spears, Meteors, & Ice Spikes!)
    ext_mats_patched = 0
    if include_external_materials and VFX_THEMES[theme_id].get("rgb") is not None:
        if progress_cb:
            progress_cb("Scanning external 3D skill Material dependencies...")
        deps = discover_class_dependency_assets(game_root, class_id, prefabs=targets)
        mat_list = deps["materials"]
        for idx, m in enumerate(mat_list, 1):
            if progress_cb and (idx == 1 or idx % 15 == 0 or idx == len(mat_list)):
                progress_cb(f"3D Material [{idx}/{len(mat_list)}] {m['names'][0]}...")
            try:
                res = apply_vfx_theme_to_bundle(
                    game_root,
                    m["bundle_hash"],
                    theme_id,
                    custom_size_mult=custom_size_mult,
                    custom_density_mult=custom_density_mult,
                )
                if not res.get("skipped"):
                    patched.append(m["bundle_hash"])
                    total_mats += res["mats"]
                    ext_mats_patched += 1
            except Exception as exc:
                errors.append((m["names"][0], str(exc)))

    # Record patched VFX bundles in state.json so 1-click Restore can revert every single one cleanly!
    state = core.load_state()
    vfx_state = dict(state.get("attack_vfx", {}))
    entry = dict(vfx_state.get(class_id, {}))
    prev = set(entry.get("bundles", []))
    prev.update(patched)
    entry["theme_id"] = theme_id
    entry["theme_label"] = VFX_THEMES[theme_id]["label"]
    entry["bundles"] = sorted(prev)
    vfx_state[class_id] = entry
    state["attack_vfx"] = vfx_state
    core.save_state(state)

    return {
        "class_id": class_id,
        "theme_id": theme_id,
        "targeted": len(targets),
        "patched_count": len(patched),
        "ext_mats_patched": ext_mats_patched,
        "skipped": skipped,
        "total_ps": total_ps,
        "total_mats": total_mats,
        "errors": errors,
    }


def restore_class_vfx(
    game_root: Path,
    class_id: str,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Restore every modified VFX bundle for `class_id` back to exact stock bytes."""
    state = core.load_state()
    vfx_state = dict(state.get("attack_vfx", {}))
    entry = vfx_state.get(class_id, {})
    bhashes = list(entry.get("bundles", []))
    # Also scan known class prefabs in case backups exist on disk
    for p in discover_class_vfx_prefabs(game_root, class_id, include_cash_skins=True):
        if core.get_backup_path(p["bundle_hash"]).exists() and p["bundle_hash"] not in bhashes:
            bhashes.append(p["bundle_hash"])

    restored = 0
    for idx, bh in enumerate(bhashes, 1):
        bpath = core.get_backup_path(bh)
        if not bpath.exists():
            continue
        if progress_cb and (idx == 1 or idx % 8 == 0 or idx == len(bhashes)):
            progress_cb(f"Restoring VFX bundle {idx}/{len(bhashes)} ({bh})...")
        loc = core.locate_bundle(game_root, bh)
        core._write_bundle_bytes(loc, bpath.read_bytes())
        restored += 1

    vfx_state.pop(class_id, None)
    state["attack_vfx"] = vfx_state
    core.save_state(state)
    return {"class_id": class_id, "restored_count": restored}


def apply_curated_class_combo_pack(
    game_root: Path,
    class_id: str,
    pack_id: str,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """
    Generate & apply a full length-matched attack combo overhaul for `class_id`!
    Every single attack clip keeps its EXACT stock duration so combat timing & hitboxes are 100% untouched.
    """
    cfg = PLAYABLE_CLASSES[class_id]
    bh = cfg["anim_bundle"]
    slots = {s.name: s for s in core.list_bundle_emotes(game_root, bh, use_backup=True)}
    key_attacks = [k for k in cfg["key_attacks"] if k in slots]
    if not key_attacks:
        raise ValueError(f"No key attack clips found for {class_id} in bundle {bh}")

    state = core.load_state()
    overrides_all = dict(state.get("overrides", {}))
    bkey = str(bh)
    bundle_overrides = dict(overrides_all.get(bkey, {}))

    # Define per-combo stylization recipe!
    if pack_id == "acrobatic_anime":
        style_cycle = ["anime_whip_hitstop", "aerial_spin_360", "levitation_cast", "whirlwind_720", "acrobatic_vault", "aerial_spin_360", "whirlwind_720"]
        pack_label = "Anime Acrobatic Combo"
    elif pack_id == "arcane_levitation":
        style_cycle = ["levitation_cast", "aerial_spin_360", "levitation_cast", "aerial_spin_360", "levitation_cast", "whirlwind_720", "levitation_cast"]
        pack_label = "Arcane Levitation Combo"
    elif pack_id == "whirlwind_blademaster":
        style_cycle = ["aerial_spin_360", "whirlwind_720", "acrobatic_vault", "whirlwind_720", "aerial_spin_360", "whirlwind_720", "acrobatic_vault"]
        pack_label = "Whirlwind Spin Combo"
    elif pack_id == "mirrored_whip":
        style_cycle = ["mirrored_stance", "anime_whip_hitstop", "mirrored_stance", "aerial_spin_360", "anime_whip_hitstop", "mirrored_stance", "aerial_spin_360"]
        pack_label = "Mirrored Anime Whip Combo"
    elif pack_id == "cross_class_replace":
        # Complete animation replacement: hand-curated choreography per skill archetype!
        # Uses Soul Mage (iruna-01) astral levitations, Verdant Oracle (farfara-01) floating casts,
        # Wind Knight (tina-01) aerial lance thrusts, Stormblade (olvera-01) acrobatic dashes,
        # Beat Performer (guitar-01) leaps, & Marksman (rodri-01) aerial shots — every one length-matched to 0.000s!
        curated_boyce_map = {
            "as_f_boyce-01_attack01":         (2879618342, "as_f_iruna-01_skill02"),          # Astral mage flick-cast
            "as_f_boyce-01_attack02":         (846738490,  "as_f_farfara-01_skill04"),        # Floating floral/arcane twirl cast
            "as_f_boyce-01_attack03":         (2879618342, "as_f_iruna-01_attack03"),         # Mid-air pirouette orb release
            "as_f_boyce-01_attack04":         (2879618342, "as_f_iruna-01_skill04"),          # Dramatic astral slam finisher
            "as_f_boyce-01_attack11":         (1698215859, "as_f_tina-01_attack04"),          # Aerial lance thrust (Ice Spear!)
            "as_f_boyce-01_attack11_ex":      (2879618342, "as_f_iruna-01_spattack03"),       # Levitating astral barrage (Empowered Ice Spear!)
            "as_f_boyce-01_skill01":          (2879618342, "as_f_iruna-01_skill01"),          # Rising star-circle summon
            "as_f_boyce-01_skill02":          (2879618342, "as_f_iruna-01_skill05"),          # Majestic celestial orb conjure (Crystal Veil / Orb!)
            "as_f_boyce-01_skill_sp01":       (846738490,  "as_f_farfara-01_skill07"),        # Graceful aerial veil flourish
            "as_f_boyce-01_spattack01_start": (2879618342, "as_f_iruna-01_spattack05_start"), # Floating laser channel start
            "as_f_boyce-01_spattack02":       (3953808679, "as_f_rodri-01_skill01"),          # Snappy ranged spear snipe
            "as_f_boyce-01_spskill01":        (2327753040, "as_f_olvera-01_attack04"),        # Acrobatic leaping Ice Spear launch!
            "as_f_boyce-01_spskill02":        (2879618342, "as_f_iruna-01_spattack05"),       # Levitating celestial storm cast (Blizzard / Meteor!)
            "as_f_boyce-01_spskill02_start":  (846738490,  "as_f_farfara-01_skill_ult01"),    # Instant levitation rise
            "as_f_boyce-01_spskill02_end":    (846738490,  "as_f_farfara-01_skill_ult02"),    # Grand sky-call drop
            "as_f_boyce-01_spskill03_start":  (1698215859, "as_f_tina-01_skill01_sp01"),      # Whirlwind spiral launch
            "as_f_boyce-01_spskill07_end":    (2879618342, "as_f_iruna-01_ult01_end"),        # Astral shockwave burst
            "as_f_boyce-01_spskill07_end02":  (1850319539, "as_f_guitar-01_skill01_03"),      # Aerial jump-smash drop
            "as_f_boyce-01_spskill08":        (2879618342, "as_f_iruna-01_spattack13"),       # Chaos-star meteor descent (Meteor Storm!)
            "as_f_boyce-01_supskill01":       (846738490,  "as_f_farfara-01_skill02_ex"),     # Radiant arcane buff ascension
            "as_f_boyce-01_skill_ult01":      (3953808679, "as_f_rodri-01_skill_ult_01"),     # High-altitude celestial rain Ultimate!
        }
        swap_pool = [
            (2879618342, "as_f_iruna-01_skill01"),
            (846738490,  "as_f_farfara-01_skill04"),
            (2327753040, "as_f_olvera-01_attack04"),
            (1698215859, "as_f_tina-01_attack04"),
            (2879618342, "as_f_iruna-01_spattack03"),
            (1850319539, "as_f_guitar-01_skill01_03"),
            (3953808679, "as_f_rodri-01_skill_ult_01"),
        ]
        swap_pool = [pair for pair in swap_pool if pair[0] != bh]
        pack_label = "Cross-Class Full Animation Swap"
        generated = []
        for i, clip_name in enumerate(key_attacks):
            if class_id == "boyce-01" and clip_name in curated_boyce_map:
                src_bh, src_clip = curated_boyce_map[clip_name]
            else:
                src_bh, src_clip = swap_pool[i % len(swap_pool)]
            blob = build_length_matched_swap_blob(
                source_bundle_hash=src_bh,
                source_clip_name=src_clip,
                target_bundle_hash=bh,
                target_clip_name=clip_name,
                game_root=game_root,
                progress_cb=progress_cb,
            )
            short = clip_name.replace(f"as_f_{class_id}_", "")
            src_short = src_clip.replace("as_f_", "")
            entry = core.add_dance_to_library(
                title=f"SWAP [{class_id}] {short} <- {src_short}",
                blob=blob,
                source_label=f"atk_swap:{src_clip}",
                notes=f"{pack_label} — exact duration match ({slots[clip_name].duration:.2f}s)",
            )
            bundle_overrides[clip_name] = entry["id"]
            generated.append((clip_name, src_short, slots[clip_name].duration, entry["size"]))

        slot_to_blob = {}
        for sname, eid in bundle_overrides.items():
            _, blob = core.read_library_blob(eid)
            slot_to_blob[sname] = blob

        res = core.apply_bundle_overrides(
            game_root,
            bh,
            slot_to_blob,
            preserve_clip_hash=True,
            force_loop_flag=True,
            progress_cb=progress_cb,
        )
        overrides_all[bkey] = bundle_overrides
        state["overrides"] = overrides_all
        core.save_state(state)
        return {
            "class_id": class_id,
            "pack_id": pack_id,
            "bundle_hash": bh,
            "generated": generated,
            "apply_result": res,
        }
    else:
        raise KeyError(f"Unknown combo pack '{pack_id}'")

    generated = []
    for i, clip_name in enumerate(key_attacks):
        st = style_cycle[i % len(style_cycle)]
        blob = build_stylized_attack_blob(bh, clip_name, st, game_root=game_root, progress_cb=progress_cb)
        short = clip_name.replace(f"as_f_{class_id}_", "")
        entry = core.add_dance_to_library(
            title=f"ATK [{class_id}] {short} ({st})",
            blob=blob,
            source_label=f"atk_style:{st}",
            notes=f"{pack_label} — exact duration match ({slots[clip_name].duration:.2f}s)",
        )
        bundle_overrides[clip_name] = entry["id"]
        generated.append((clip_name, st, slots[clip_name].duration, entry["size"]))

    slot_to_blob = {}
    for sname, eid in bundle_overrides.items():
        _, blob = core.read_library_blob(eid)
        slot_to_blob[sname] = blob

    res = core.apply_bundle_overrides(
        game_root,
        bh,
        slot_to_blob,
        preserve_clip_hash=True,
        force_loop_flag=True,
        progress_cb=progress_cb,
    )
    overrides_all[bkey] = bundle_overrides
    state["overrides"] = overrides_all
    core.save_state(state)

    return {
        "class_id": class_id,
        "pack_id": pack_id,
        "bundle_hash": bh,
        "generated": generated,
        "apply_result": res,
    }


# =============================================================================
# 5. UNIVERSAL WEAPON SKIN STUDIO (ALL 9 PLAYABLE CLASSES, ANY TIER 01..14, + AURA VFX)
# =============================================================================

# Curated multi-zone weapon palettes!
# Every tier weapon in BPSR shares the 4-zone shader + `_d`/`_id`/`_di` texture architecture:
#   - `body_lift`: transforms the dark unmasked ZERO body zone on `_d` (base_floor, contrast, tint_rgb)
#                  or `None` to keep original dark obsidian body!
#   - `trim_green`: `_BaseColor_Green_0` (metallic plates / trim)
#   - `filigree_red`: `_BaseColor_Red_0` (ornate filigree — None preserves original rich Gold!)
#   - `accent_blue`: `_BaseColor_Blue_0` (gem / secondary jewel accents)
#   - `hdr_core`: `_BaseColor_Black_0` (HDR glowing energy core & runes — can exceed 1.0 for bloom!)
#   - `fx_color`: `_FxColor` / `_FXOutLineColor`
#   - `fresnel`: `_FresnelColor`
#   - `outline`: `_OutLineColor`
#   - `vfx_theme`: matching VFX_THEMES key applied to the weapon's particle aura & external HDR shaders!
WEAPON_SKIN_PRESETS: dict[str, dict] = {
    "glacier_silver": {
        "label": "Glacier Sovereign — White/Silver, Gold & Icicle Blue (Frost Mage Signature)",
        "description": "Pearlescent white-silver body, preserved rich gold filigree, deep sapphire gems, and blazing HDR icicle-blue runes + light/dark blue aura.",
        "body_lift": (0.80, 0.50, (0.94, 0.97, 1.00)),
        "trim_green": (0.88, 0.93, 0.99),
        "filigree_red": None,  # Keep original rich Gold!
        "accent_blue": (0.06, 0.34, 0.88),
        "hdr_core": (0.28, 1.55, 3.60),
        "fx_color": (0.25, 0.85, 1.00),
        "fresnel": (0.55, 0.82, 1.00),
        "outline": (0.08, 0.14, 0.24),
        "vfx_theme": "abyssal_glacier",
    },
    "tempest_lightning": {
        "label": "Tempest Thunderlord — Gunmetal Titanium, Platinum & High-Voltage Arc Blue/Violet (Stormblade / Wind Knight)",
        "description": "Sleek storm-titanium body with bright electric-platinum trim, indigo-cobalt accents, and crackling 3.8x HDR arc-lightning core & particles.",
        "body_lift": (0.36, 0.55, (0.78, 0.84, 1.00)),
        "trim_green": (0.82, 0.88, 1.00),
        "filigree_red": (0.72, 0.82, 0.98),  # Cold storm-platinum filigree
        "accent_blue": (0.24, 0.14, 0.95),
        "hdr_core": (0.55, 1.65, 4.20),
        "fx_color": (0.45, 0.78, 1.00),
        "fresnel": (0.58, 0.72, 1.00),
        "outline": (0.06, 0.08, 0.22),
        "vfx_theme": "storm_lightning",
    },
    "sylvan_nature": {
        "label": "Sylvan Worldtree — Ivory Bark, Antique Gold & Bioluminescent Emerald (Verdant Oracle / Marksman)",
        "description": "Sunlit ivory-pearl & moss-gold filigree with glowing jade-emerald runes and lush forest bioluminescent particles.",
        "body_lift": (0.78, 0.48, (0.95, 0.98, 0.90)),
        "trim_green": (0.18, 0.52, 0.32),
        "filigree_red": (0.52, 0.44, 0.18),  # Warm sunlit antique gold
        "accent_blue": (0.08, 0.68, 0.36),
        "hdr_core": (0.32, 3.40, 1.15),
        "fx_color": (0.35, 1.00, 0.55),
        "fresnel": (0.52, 0.95, 0.65),
        "outline": (0.06, 0.16, 0.09),
        "vfx_theme": "verdant_nature",
    },
    "celestial_seraph": {
        "label": "Celestial Seraph — Pure Marble White, Radiant Gold & Sunfire Halo (Shield Knight / Wind Knight)",
        "description": "Angelic alabaster-white marble body, gleaming 24k solar gold trim, amber-topaz gems, and molten golden halo aura.",
        "body_lift": (0.86, 0.42, (1.00, 0.99, 0.95)),
        "trim_green": (0.94, 0.92, 0.86),
        "filigree_red": (0.68, 0.52, 0.16),  # Radiant bright gold
        "accent_blue": (0.92, 0.62, 0.12),
        "hdr_core": (3.80, 2.55, 0.42),
        "fx_color": (1.00, 0.82, 0.30),
        "fresnel": (1.00, 0.90, 0.62),
        "outline": (0.22, 0.16, 0.06),
        "vfx_theme": "solar_supernova",
    },
    "sakura_kitsune": {
        "label": "Sakura Kitsune — Porcelain White, Rose Gold & Cherry Blossom Pink (Soul Mage / Beat Performer)",
        "description": "Lustrous porcelain-ivory frame, soft rose-gold metalwork, ruby-sakura jewels, and glowing blossom-pink energy core.",
        "body_lift": (0.84, 0.44, (1.00, 0.95, 0.97)),
        "trim_green": (0.95, 0.82, 0.86),
        "filigree_red": (0.68, 0.42, 0.42),  # Rose gold
        "accent_blue": (0.92, 0.24, 0.58),
        "hdr_core": (3.60, 0.95, 2.25),
        "fx_color": (1.00, 0.48, 0.78),
        "fresnel": (1.00, 0.68, 0.85),
        "outline": (0.22, 0.08, 0.15),
        "vfx_theme": "sakura_rose",
    },
    "abyssal_amethyst": {
        "label": "Abyssal Eclipse — Void Obsidian, Silver & Neon Amethyst (Stormblade / Heavy Guardian)",
        "description": "Deep void-obsidian armor accented with polished moon-silver filigree and scorching neon violet-amethyst eclipse energy.",
        "body_lift": (0.14, 0.65, (0.76, 0.66, 0.98)),
        "trim_green": (0.68, 0.66, 0.82),
        "filigree_red": (0.74, 0.76, 0.86),  # Moonlit silver filigree
        "accent_blue": (0.48, 0.10, 0.96),
        "hdr_core": (2.25, 0.45, 4.10),
        "fx_color": (0.72, 0.30, 1.00),
        "fresnel": (0.72, 0.45, 1.00),
        "outline": (0.12, 0.04, 0.22),
        "vfx_theme": "abyssal_amethyst",
    },
    "cyber_emerald": {
        "label": "Cyber Mint Overdrive — Carbon Graphite, Brushed Chrome & Neon Teal-Jade (Beat Performer / Marksman)",
        "description": "Stealth carbon-graphite chassis with sharp chrome plating and hyper-bright holographic cyan-mint plasma lines.",
        "body_lift": (0.22, 0.60, (0.72, 0.96, 0.94)),
        "trim_green": (0.82, 0.94, 0.95),
        "filigree_red": (0.58, 0.72, 0.76),  # Brushed chrome
        "accent_blue": (0.04, 0.82, 0.72),
        "hdr_core": (0.22, 3.65, 2.85),
        "fx_color": (0.18, 1.00, 0.86),
        "fresnel": (0.38, 1.00, 0.90),
        "outline": (0.03, 0.18, 0.16),
        "vfx_theme": "emerald_astral",
    },
    "bloodmoon_inferno": {
        "label": "Bloodmoon Emperor — Matte Snow-White, Obsidian Gold & Molten Ruby (Heavy Guardian / Shield Knight)",
        "description": "Inverted Verdict aesthetic: stark royal white armor with blazing molten crimson-ruby core and bloodmoon aura.",
        "body_lift": (0.82, 0.46, (0.98, 0.96, 0.96)),
        "trim_green": (0.22, 0.20, 0.22),
        "filigree_red": None,  # Keep Gold
        "accent_blue": (0.82, 0.06, 0.14),
        "hdr_core": (4.00, 0.22, 0.35),
        "fx_color": (1.00, 0.16, 0.28),
        "fresnel": (1.00, 0.42, 0.48),
        "outline": (0.20, 0.04, 0.06),
        "vfx_theme": "crimson_bloodmoon",
    },
}

# Signature default weapon skin combo recommended per class (used for "All Classes Signature Pack"!)
CLASS_SIGNATURE_WEAPON_COMBOS: dict[str, str] = {
    "boyce-01":   "glacier_silver",     # Frost Mage      -> White/Silver + Gold + Icicle Blue
    "olvera-01":  "tempest_lightning",  # Stormblade      -> Storm Titanium + Platinum + High-Voltage Lightning
    "tina-01":    "celestial_seraph",   # Wind Knight     -> Pure Marble White + Radiant Gold + Sunfire
    "farfara-01": "sylvan_nature",      # Verdant Oracle  -> Ivory Bark + Antique Gold + Bioluminescent Emerald
    "rodri-01":   "sylvan_nature",      # Marksman        -> Sylvan Emerald Hunter Bow
    "guitar-01":  "cyber_emerald",      # Beat Performer  -> Carbon Chrome + Holographic Neon Teal
    "iruna-01":   "sakura_kitsune",     # Soul Mage       -> Porcelain White + Rose Gold + Sakura Blossom
    "tata-01":    "abyssal_amethyst",   # Heavy Guardian  -> Void Obsidian + Moon Silver + Neon Amethyst
    "comeau-01":  "celestial_seraph",   # Shield Knight   -> Celestial Marble + Radiant Gold Paladin
}


def discover_class_weapon_bundles(
    game_root: Path,
    class_id: str,
    tiers: Optional[list[int]] = None,
) -> dict:
    """
    Auto-discover ALL weapon Material bundles (with embedded `_d` / `_id` / `_di` textures)
    AND ALL attached weapon aura VFX prefabs + their external Material dependencies for `class_id`!
    `tiers`: list of tier integers (e.g. [14] for Verdict 360, or [8, 9, 10, 11, 12, 13, 14] for all endgame skins).
    """
    if class_id not in PLAYABLE_CLASSES:
        raise KeyError(f"Unknown class_id '{class_id}'")
    # Weapon prefabs & weapon skin VFX always use the base class stem (`boyce`, `olvera`, `tina`, `farfara`, `iruna`, `tata`, etc.)
    prefix = class_id.split("-", 1)[0].lower()
    want_tiers = set(tiers) if tiers else {14}

    cat = core.container_dir(game_root) / "Patch" / "64180359.bytes"
    if not cat.is_file():
        raise FileNotFoundError(f"Global catalog missing: {cat}")

    # Match `ch_wp_<prefix>-<tier>_<var>` AND `ch_wp_<prefix>01-<tier>_<var>` / `02` (for dual-weapon Verdant Oracle!)
    prefab_re = re.compile(rf"^ch_wp_{re.escape(prefix)}\d*-(\d+)_\d+$")
    wp_prefab_bhs: dict[int, tuple[str, int]] = {}  # bh -> (addr, tier)
    vfx_prefabs: list[tuple[str, int]] = []

    with cat.open("r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if not line.startswith("address:") or "bundleHash:" not in line:
                continue
            parts = line.strip().split(" ->>>> ")
            if len(parts) < 3:
                continue
            addr = parts[0].split("address:", 1)[1]
            bh = int(parts[2].split("bundleHash:", 1)[1])
            low = addr.lower()

            m = prefab_re.match(low)
            if m:
                tier = int(m.group(1))
                if tier in want_tiers:
                    wp_prefab_bhs[bh] = (addr, tier)
            elif ("effect/skill/skin_sea/p_fx_" in low or "effect/common_new/weaponball/p_fx_ch_wp_" in low) and prefix in low:
                # Filter VFX to requested tiers:
                # Note: Far Sea (tier 06) uses `p_fx_weapon_<prefix>_vfx_01*`, while tier 08/09/14 use `_08_`/`_09_`/`_14_`!
                matched_tier = False
                for t in want_tiers:
                    if t == 6 and f"weapon_{prefix}_vfx" in low:
                        matched_tier = True
                        break
                    if t != 1 and (f"_{t:02d}_" in low or low.endswith(f"_{t:02d}")):
                        matched_tier = True
                        break
                if matched_tier or (len(want_tiers) > 1 and f"weapon_{prefix}_vfx" in low):
                    vfx_prefabs.append((addr, bh))

    # Parse dependency section for both weapon prefabs (to get Material bundles) and VFX prefabs (to get ext VFX Materials)
    watch_bhs = set(wp_prefab_bhs.keys()) | {bh for _, bh in vfx_prefabs}
    deps_map: dict[int, list[int]] = {bh: [] for bh in watch_bhs}
    cur: Optional[int] = None
    in_deps = False
    with cat.open("r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if not in_deps:
                if line.startswith("DepsDictCount:"):
                    in_deps = True
                continue
            s = line.strip()
            if s.startswith("bundleHash:"):
                bh = int(s.split(":", 1)[1])
                cur = bh if bh in watch_bhs else None
            elif cur is not None and s.startswith("-------> bundleHash:"):
                deps_map[cur].append(int(s.split(":", 1)[1]))

    # Resolve weapon Material bundles
    weapon_materials: list[tuple[str, int]] = []
    seen_wmat: set[int] = set()
    for pbh, (paddr, _) in sorted(wp_prefab_bhs.items(), key=lambda x: x[1][0]):
        for dbh in deps_map.get(pbh, []):
            if dbh in seen_wmat:
                continue
            try:
                dloc = core.locate_bundle(game_root, dbh)
                if dloc.length > 2_500_000:
                    continue
                bpath = core.get_backup_path(dbh)
                raw = bpath.read_bytes() if bpath.exists() else core.read_bundle_bytes(dloc)
                denv = UnityPy.load(raw)
                for o in denv.objects:
                    if o.type.name == "Material":
                        tt = o.read_typetree()
                        cnames = {k for k, _ in tt.get("m_SavedProperties", {}).get("m_Colors", [])}
                        if {"_BaseColor_Red_0", "_BaseColor_Green_0", "_BaseColor_Blue_0", "_BaseColor_Black_0"}.issubset(cnames):
                            seen_wmat.add(dbh)
                            weapon_materials.append((tt.get("m_Name", paddr), dbh))
                            break
            except Exception:
                pass

    # Resolve external VFX Material bundles (skip shared Unity defaults like 4294967295 / defaultLit / lambert3)
    skip_mat_names = {"defaultlit", "lambert3", "material #3", "sprites-default", "sprites-mask", "default-particlesystem", "default-skybox"}
    vfx_ext_materials: list[tuple[str, int]] = []
    seen_vmat: set[int] = set()
    for _, vbh in vfx_prefabs:
        for dbh in deps_map.get(vbh, []):
            if dbh in seen_vmat or dbh == 4294967295:
                continue
            try:
                dloc = core.locate_bundle(game_root, dbh)
                if dloc.length > 400_000:
                    continue
                bpath = core.get_backup_path(dbh)
                raw = bpath.read_bytes() if bpath.exists() else core.read_bundle_bytes(dloc)
                denv = UnityPy.load(raw)
                for o in denv.objects:
                    if o.type.name == "Material":
                        mname = o.read().m_Name or ""
                        if mname.lower() not in skip_mat_names and ("wp_" in mname.lower() or "weapon" in mname.lower() or prefix in mname.lower()):
                            seen_vmat.add(dbh)
                            vfx_ext_materials.append((mname, dbh))
                            break
            except Exception:
                pass

    return {
        "class_id": class_id,
        "tiers": sorted(want_tiers),
        "weapon_materials": weapon_materials,
        "vfx_prefabs": vfx_prefabs,
        "vfx_ext_materials": vfx_ext_materials,
    }


def apply_weapon_skin_preset(
    game_root: Path,
    class_id: str,
    preset_id: str,
    tiers: Optional[list[int]] = None,
    include_vfx: bool = True,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """
    Universal Weapon Skin Recolorer: works for ANY of the 9 playable classes and ANY weapon tier(s)
    (e.g. [14] for Verdict 360, or [8, 9, 10, 11, 12, 13, 14] for all high-tier weapons)!
    Modifies:
      1. The 3D weapon's `_d` diffuse texture (lifting/tinting the unmasked body zone while preserving
         metallic/roughness `_di` and dye mask `_id` intact in `.resS`).
      2. All 4 shader dye channels (`_BaseColor_Red_0`, `_BaseColor_Green_0`, `_BaseColor_Blue_0`,
         `_BaseColor_Black_0`) plus Fresnel/FX/Outline colors.
      3. All attached weapon particle auras (`p_fx_wp_*`) & their external HDR glow/flame/line shaders.
    Every single bundle is backed up before patching and reverts via `restore_class_vfx(game_root, class_id)`.
    """
    from PIL import Image
    from UnityPy.enums import TextureFormat

    if preset_id not in WEAPON_SKIN_PRESETS:
        raise KeyError(f"Unknown weapon skin preset '{preset_id}'")
    preset = WEAPON_SKIN_PRESETS[preset_id]
    cfg = PLAYABLE_CLASSES[class_id]
    want_tiers = tiers or [14]

    if progress_cb:
        progress_cb(f"[{cfg['label']}] Discovering weapon tiers {want_tiers} & aura VFX...")
    disc = discover_class_weapon_bundles(game_root, class_id, tiers=want_tiers)

    patched: list[int] = []
    errors: list[tuple[str, str]] = []
    body_lift = preset.get("body_lift")
    vfx_theme = preset["vfx_theme"]

    # 1. Patch all discovered 3D weapon Material + Texture bundles
    for mname, mat_bh in disc["weapon_materials"]:
        if progress_cb:
            progress_cb(f"[{cfg['label']}] Styling 3D weapon {mname} -> {preset['label'].split('—')[0].strip()}...")
        try:
            bpath = core.ensure_bundle_backup(game_root, mat_bh)
            loc = core.locate_bundle(game_root, mat_bh)
            env = UnityPy.load(bpath.read_bytes())

            id_rgba = None
            for o in env.objects:
                if o.type.name == "Texture2D":
                    t = o.read()
                    if t.m_Name.lower().endswith("_id"):
                        id_rgba = np.asarray(t.image.convert("RGBA"), dtype=np.float32) / 255.0

            if body_lift is not None and id_rgba is not None:
                floor_val, contrast, tint = body_lift
                for o in env.objects:
                    if o.type.name == "Texture2D":
                        t = o.read()
                        if t.m_Name.lower().endswith("_d"):
                            arr = np.asarray(t.image.convert("RGBA"), dtype=np.float32) / 255.0
                            # Ensure matching dimensions with _id mask
                            if arr.shape[:2] != id_rgba.shape[:2]:
                                id_pil = Image.fromarray((id_rgba * 255).astype(np.uint8)).resize((arr.shape[1], arr.shape[0]), Image.BILINEAR)
                                id_use = np.asarray(id_pil, dtype=np.float32) / 255.0
                            else:
                                id_use = id_rgba
                            r, g, b, a = id_use[:, :, 0], id_use[:, :, 1], id_use[:, :, 2], id_use[:, :, 3]
                            is_body = (r < 0.25) & (g < 0.25) & (b < 0.25) & (a < 0.25)
                            lum = 0.299 * arr[:, :, 0] + 0.587 * arr[:, :, 1] + 0.114 * arr[:, :, 2]
                            lifted = np.clip(floor_val + (lum - 0.22) * contrast, max(0.05, floor_val - 0.06), 0.99)
                            arr[is_body, 0] = np.clip(lifted[is_body] * tint[0], 0.0, 1.0)
                            arr[is_body, 1] = np.clip(lifted[is_body] * tint[1], 0.0, 1.0)
                            arr[is_body, 2] = np.clip(lifted[is_body] * tint[2], 0.0, 1.0)
                            new_im = Image.fromarray((np.clip(arr, 0, 1) * 255).astype(np.uint8), mode="RGBA")
                            mips = max(1, int(getattr(t, "m_MipCount", 10) or 10))
                            t.set_image(new_im, target_format=TextureFormat.DXT5, mipmap_count=mips)
                            if hasattr(t, "m_StreamData"):
                                t.m_StreamData.offset = 0
                                t.m_StreamData.size = 0
                                t.m_StreamData.path = ""
                            t.save()

            for o in env.objects:
                if o.type.name == "Material":
                    tt = o.read_typetree()
                    for k, col in tt.get("m_SavedProperties", {}).get("m_Colors", []):
                        if k == "_BaseColor_Green_0" and preset.get("trim_green") is not None:
                            col["r"], col["g"], col["b"] = preset["trim_green"]
                        elif k == "_BaseColor_Red_0" and preset.get("filigree_red") is not None:
                            col["r"], col["g"], col["b"] = preset["filigree_red"]
                        elif k == "_BaseColor_Blue_0" and preset.get("accent_blue") is not None:
                            col["r"], col["g"], col["b"] = preset["accent_blue"]
                        elif k == "_BaseColor_Black_0" and preset.get("hdr_core") is not None:
                            col["r"], col["g"], col["b"] = preset["hdr_core"]
                        elif k in ("_FxColor", "_FXOutLineColor") and preset.get("fx_color") is not None:
                            col["r"], col["g"], col["b"] = preset["fx_color"]
                        elif k == "_FresnelColor" and preset.get("fresnel") is not None:
                            col["r"], col["g"], col["b"] = preset["fresnel"]
                        elif k == "_OutLineColor" and preset.get("outline") is not None:
                            col["r"], col["g"], col["b"] = preset["outline"]
                    o.save_typetree(tt)

            saved = env.file.save(packer="lzma")
            if loc.source_type == "pkg":
                if len(saved) > loc.length:
                    raise ValueError(f"Weapon bundle overflow on {mname}: {len(saved):,} B > {loc.length:,} B")
                saved = saved + b"\x00" * (loc.length - len(saved))
            venv = UnityPy.load(saved)
            if sum(1 for _ in venv.objects) == 0:
                raise RuntimeError(f"Round-trip verification failed for {mname}")
            core._write_bundle_bytes(loc, saved)
            patched.append(mat_bh)
        except Exception as exc:
            errors.append((f"{mname}({mat_bh})", str(exc)))

    # 2. Patch attached weapon aura ParticleSystems & external HDR shaders
    if include_vfx:
        for vaddr, vbh in disc["vfx_prefabs"]:
            try:
                res = apply_vfx_theme_to_bundle(
                    game_root, vbh, vfx_theme, custom_size_mult=1.12, custom_density_mult=1.25
                )
                if not res.get("skipped"):
                    patched.append(vbh)
            except Exception as exc:
                errors.append((f"{vaddr}({vbh})", str(exc)))

        for emname, embh in disc["vfx_ext_materials"]:
            try:
                res = apply_vfx_theme_to_bundle(
                    game_root, embh, vfx_theme, custom_size_mult=1.0, custom_density_mult=1.0
                )
                if not res.get("skipped"):
                    patched.append(embh)
            except Exception as exc:
                errors.append((f"{emname}({embh})", str(exc)))

    # Record patched bundles under class's attack_vfx state so 1-click Restore reverts everything cleanly!
    state = core.load_state()
    vfx_state = dict(state.get("attack_vfx", {}))
    entry = dict(vfx_state.get(class_id, {}))
    prev = set(entry.get("bundles", []))
    prev.update(patched)
    entry["bundles"] = sorted(prev)
    entry["weapon_recolor"] = f"{preset_id} (tiers {want_tiers})"
    vfx_state[class_id] = entry
    state["attack_vfx"] = vfx_state
    core.save_state(state)

    return {
        "class_id": class_id,
        "preset_id": preset_id,
        "tiers": want_tiers,
        "weapon_mats_count": len(disc["weapon_materials"]),
        "vfx_prefabs_count": len(disc["vfx_prefabs"]),
        "vfx_ext_mats_count": len(disc["vfx_ext_materials"]),
        "patched_count": len(patched),
        "bundles": patched,
        "errors": errors,
    }


def apply_all_classes_signature_weapons(
    game_root: Path = core.DEFAULT_GAME_ROOT,
    tiers: Optional[list[int]] = None,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Apply every playable class's signature custom Verdict/endgame weapon skin combo in one shot!"""
    want_tiers = tiers or [14]
    results = {}
    total_patched = 0
    total_errors = 0
    for cid, pid in CLASS_SIGNATURE_WEAPON_COMBOS.items():
        res = apply_weapon_skin_preset(
            game_root, cid, pid, tiers=want_tiers, include_vfx=True, progress_cb=progress_cb
        )
        results[cid] = res
        total_patched += res["patched_count"]
        total_errors += len(res["errors"])
    return {
        "classes": results,
        "total_patched": total_patched,
        "total_errors": total_errors,
        "tiers": want_tiers,
    }


def apply_verdict360_frost_silver_recolor(
    game_root: Path = core.DEFAULT_GAME_ROOT,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Shortcut for Frost Mage Verdict 360 -> Glacier Sovereign (White/Silver, Gold & Icicle Blue)."""
    return apply_weapon_skin_preset(
        game_root, "boyce-01", "glacier_silver", tiers=[14], include_vfx=True, progress_cb=progress_cb
    )


ICE_SPEAR_CLIPS: list[str] = [
    # Primary Frost Lance / Ice Spear (Icicle & Water Spear) clips — confirmed in bin/datas/show_data!
    "as_f_boyce-01_spattack02",
    "as_f_boyce-01_spattack02_start",
    "as_f_boyce-01_spattack02_loop",
    "as_f_boyce-01_spattack02_end",
    # Charged / alternate lance & spear variants
    "as_f_boyce-01_attack11",
    "as_f_boyce-01_attack11_ex",
    "as_f_boyce-01_attack11_ex_start",
    "as_f_boyce-01_attack11_ex_end",
    "as_f_boyce-01_skill_sp01",
    "as_f_boyce-01_skill_sp01_start",
    "as_f_boyce-01_skill_sp01_end",
    "as_f_boyce-01_spskill01",
]


def discover_standalone_animclip_bundles(
    game_root: Path,
    clip_names: list[str],
) -> dict[str, int]:
    """
    Resolve standalone Unity `AnimationClip` bundle hashes (`address:<clip_name>`)
    used by the local player's Mecanim/Humanoid Animator (in addition to Rukhanka ECS `bin/ecs/anim/`).
    """
    want = set(clip_names)
    found: dict[str, int] = {}
    cat = core.container_dir(game_root) / "Patch" / "64180359.bytes"
    if not cat.exists():
        return found
    with cat.open("r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if not line.startswith("address:"):
                continue
            parts = line.strip().split(" ->>>> ")
            if len(parts) < 3:
                continue
            addr = parts[0].split("address:", 1)[1]
            if addr in want:
                found[addr] = int(parts[2].split("bundleHash:", 1)[1])
                if len(found) == len(want):
                    break
    return found


def apply_style_to_standalone_animclip(
    game_root: Path,
    bundle_hash: int,
    style_id: str,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """
    Apply a procedural combat style (`backflip_360`, `aerial_spin_360`, `levitation_cast`,
    `whirlwind_720`, `acrobatic_vault`, `anime_whip_hitstop`) directly to a standalone Unity
    Humanoid `AnimationClip` bundle (exact stock duration & frame count preserved!).
    Backs up the stock bundle automatically before modifying.
    """
    backup_path = core.ensure_bundle_backup(game_root, bundle_hash)
    orig_bytes = backup_path.read_bytes()
    env = UnityPy.load(orig_bytes)

    edited_clip_name = ""
    for obj in env.objects:
        if obj.type.name != "AnimationClip":
            continue
        tt = obj.read_typetree()
        edited_clip_name = tt.get("m_Name", str(bundle_hash))
        mc = tt.get("m_MuscleClip") or {}
        clip_data = (mc.get("m_Clip") or {}).get("data") or {}
        sc_n = int((clip_data.get("m_StreamedClip") or {}).get("curveCount", 0))
        dc = clip_data.get("m_DenseClip") or {}
        dc_n = int(dc.get("m_CurveCount", 0))
        n_frames = int(dc.get("m_FrameCount", 0))
        idx_arr = mc.get("m_IndexArray") or []
        if n_frames < 2 or dc_n <= 0 or len(idx_arr) < 42:
            continue
        # Ensure BodyT, BodyQ, Feet & Hands IK slots (7..41) are present in DenseClip
        if not all(sc_n <= idx_arr[s] < sc_n + dc_n for s in range(7, 42)):
            continue

        arr = np.array(dc["m_SampleArray"], dtype=np.float32).reshape(n_frames, dc_n)
        orig_dur = max(0.05, float(mc.get("m_StopTime", 1.0)) - float(mc.get("m_StartTime", 0.0)))
        u = np.linspace(0.0, 1.0, n_frames, dtype=np.float64)
        env_curve = np.sin(math.pi * u) ** 1.35
        smooth_s = 0.5 - 0.5 * np.cos(math.pi * u)
        smooth_s2 = smooth_s * smooth_s * (3.0 - 2.0 * smooth_s)

        yaw_rad = np.zeros(n_frames, dtype=np.float64)
        pitch_rad = np.zeros(n_frames, dtype=np.float64)
        lift_y = np.zeros(n_frames, dtype=np.float64)
        back_z = np.zeros(n_frames, dtype=np.float64)
        tuck_env = np.zeros(n_frames, dtype=np.float64)
        is_full_flip = False

        if style_id == "aerial_spin_360":
            yaw_rad = 2.0 * math.pi * smooth_s2
            lift_y = 0.34 * env_curve
        elif style_id == "levitation_cast":
            yaw_rad = 0.35 * np.sin(2.0 * math.pi * u) * env_curve
            pitch_rad = -0.18 * env_curve
            lift_y = 0.56 * (np.sin(math.pi * u) ** 0.9)
        elif style_id == "whirlwind_720":
            yaw_rad = 4.0 * math.pi * smooth_s2
            lift_y = 0.24 * env_curve
        elif style_id == "acrobatic_vault":
            yaw_rad = 2.0 * math.pi * smooth_s2
            pitch_rad = 0.45 * np.sin(math.pi * u) * env_curve
            lift_y = 0.45 * (np.sin(math.pi * u) ** 1.5)
        elif style_id == "backflip_360":
            if orig_dur <= 0.55:
                flip_end = 0.94
            elif orig_dur <= 1.05:
                flip_end = min(0.88, 0.48 / orig_dur)
            else:
                flip_end = min(0.50, max(0.22, 0.48 / orig_dur))
            uf = np.clip(u / flip_end, 0.0, 1.0)
            sf = 0.5 - 0.5 * np.cos(math.pi * uf)
            pitch_rad = -2.0 * math.pi * sf
            arc = np.sin(math.pi * uf)
            lift_y = 0.92 * (arc ** 1.05)
            back_z = -0.24 * (arc ** 1.3)
            tuck_env = arc ** 1.2
            is_full_flip = True
        elif style_id == "anime_whip_hitstop":
            lift_y = 0.09 * env_curve

        q_yaw = _quat_from_axis_angle((0.0, 1.0, 0.0), yaw_rad)
        q_pitch = _quat_from_axis_angle((1.0, 0.0, 0.0), pitch_rad)
        q_delta = _quat_mul(q_yaw, q_pitch)

        # 1. BodyT (slots 7, 8, 9)
        bt_cols = [idx_arr[s] - sc_n for s in (7, 8, 9)]
        arr[:, bt_cols[1]] += lift_y.astype(np.float32)
        arr[:, bt_cols[2]] += back_z.astype(np.float32)

        # 2. BodyQ (slots 10, 11, 12, 13)
        bq_cols = [idx_arr[s] - sc_n for s in (10, 11, 12, 13)]
        body_q = arr[:, bq_cols].astype(np.float64)
        new_bq = _fix_quat_hemisphere(_quat_mul(q_delta, body_q))
        new_bq /= np.maximum(np.linalg.norm(new_bq, axis=1, keepdims=True), 1e-8)
        arr[:, bq_cols] = new_bq.astype(np.float32)

        # 3. Feet & Hands IK Goals (slots 14..41)
        for p_start, q_start, is_foot in ((14, 17, True), (21, 24, True), (28, 31, False), (35, 38, False)):
            p_cols = [idx_arr[s] - sc_n for s in range(p_start, p_start + 3)]
            q_cols = [idx_arr[s] - sc_n for s in range(q_start, q_start + 4)]
            g_pos = arr[:, p_cols].astype(np.float64)
            if is_full_flip:
                if is_foot:
                    g_pos[:, 1] *= (1.0 - 0.42 * tuck_env)
                    g_pos[:, 2] += 0.16 * tuck_env
                g_pos = _rotate_vec3_by_quat(g_pos, q_delta)
            else:
                g_pos = _rotate_vec3_by_quat(g_pos, q_delta)
                g_pos[:, 1] += lift_y * 0.85
            arr[:, p_cols] = g_pos.astype(np.float32)

            g_rot = arr[:, q_cols].astype(np.float64)
            new_gr = _fix_quat_hemisphere(_quat_mul(q_delta, g_rot))
            new_gr /= np.maximum(np.linalg.norm(new_gr, axis=1, keepdims=True), 1e-8)
            arr[:, q_cols] = new_gr.astype(np.float32)

        dc["m_SampleArray"] = arr.reshape(-1).tolist()
        obj.save_typetree(tt)

    if progress_cb:
        progress_cb(f"Writing standalone AnimationClip {edited_clip_name} ({bundle_hash})...")
    wres = _repack_and_write_vfx_env(game_root, bundle_hash, env)
    wres["clip_name"] = edited_clip_name
    return wres


STANDING_BACKFLIP_LIBRARY_ID = "Standing_Backflip__Procedural_5b8c935e07e3"


def _load_ecs_muscle_attr_map() -> list[tuple[int, int, int]]:
    """
    Return `(primary_group_idx, track_idx_in_group, unity_attr_slot)` for all 90+ body
    humanoid muscles mapped in `ecs-humanoid-map.json` (Unity MuscleClip slots 42..136).
    """
    base = Path(sys._MEIPASS) if getattr(sys, "frozen", False) else Path(__file__).resolve().parent
    map_path = base / "ecs-humanoid-map.json"
    if not map_path.exists():
        return []
    data = json.loads(map_path.read_text(encoding="utf-8"))
    out: list[tuple[int, int, int]] = []
    for g in data.get("muscles", []):
        gi = int(g["group"])
        for t in g.get("tracks", []):
            out.append((gi, int(t["channel_index"]), int(t["unity_attr"])))
    return out


def _sample_athletic_backflip_for_duration(
    orig_dur: float,
    out_times: np.ndarray,
    tpl: dict,
    game_root: Path = core.DEFAULT_GAME_ROOT,
) -> dict:
    """
    Sample our proven full-body Unity-baked `Standing_Backflip` (all 95 humanoid muscles,
    `P[91]`/`P[155]` `Hip_J`, 36 `HLP_` bones, `BodyT`, `BodyQ`, and Foot/Hand IK) onto `out_times`
    so the complete athletic backflip (crouch -> explosive launch -> inverted tuck -> crisp landing)
    finishes within the visible combat cast window (~0.50-0.65s on long clips, or full clip on
    short clips <= 0.65s), matching the exact target duration!
    """
    _, bf_blob = core.read_library_blob(STANDING_BACKFLIP_LIBRARY_ID)
    bf_clip = remix._parse_rukhanka_clip(bf_blob)

    # In Standing_Backflip (2.40s):
    #   0.25s = wind-up start, 0.45s = deep crouch, 0.60s = takeoff,
    #   1.00s = fully inverted apex (BodyY=1.77m, BodyQ.x=-0.996, Hip_J.z=+0.83m),
    #   1.42s = touchdown, 1.72s = clean standing recover.
    src_start = 0.28
    src_end = 1.72

    if orig_dur <= 0.68:
        # Short clips (spattack02_start 0.53s, skill_sp01_end 0.38s): play the whole backflip across the clip!
        src_times = np.interp(out_times, [0.0, max(orig_dur, 1e-4)], [src_start, src_end])
    else:
        # Longer clips (spattack02 2.00s, spattack02_loop 1.00s, spattack02_end 1.30s):
        # Complete the first crisp backflip within the instant Frost Lance GCD window (0.58s),
        # and if the clip continues (hardcast / animation follow-through), do a second stylish flip!
        flip_win = min(0.62, max(0.46, orig_dur * 0.45))
        src_times = np.empty_like(out_times, dtype=np.float64)
        for i, t in enumerate(out_times):
            if t <= flip_win:
                src_times[i] = src_start + (t / flip_win) * (src_end - src_start)
            elif orig_dur >= 1.5 and t <= flip_win * 2.0:
                src_times[i] = src_start + ((t - flip_win) / flip_win) * (src_end - src_start)
            else:
                # Settle smoothly into athletic recovery stance
                src_times[i] = src_end

    sampled = remix._sample_clip_on_template(bf_clip, tpl, src_times)
    # Recompute Hip_J (P[91]/P[155]) & 36 HLP_ deformers cleanly so everything is 100% consistent
    remix._recompute_procedural_hip_and_hlp(sampled, tpl)
    return sampled


def build_athletic_backflip_ecs_blob(
    bundle_hash: int,
    clip_name: str,
    game_root: Path = core.DEFAULT_GAME_ROOT,
    fps: float = 30.0,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> bytes:
    """
    Build a full-body athletic backflip Rukhanka `.ecsblob` for `clip_name` using our proven
    Unity-baked `Standing_Backflip` (replacing ALL 95 primary humanoid muscles, `P[91]`/`P[155]`
    `Hip_J` pelvis bone, 36 `HLP_` deformers, `BodyT`/`BodyQ`, and Foot/Hand IK) while preserving
    the EXACT stock clip duration and flags!
    """
    if progress_cb:
        progress_cb(f"Baking full-body backflip for {clip_name}...")
    orig_raw = core.extract_stock_emote_blob(game_root, bundle_hash, clip_name)
    orig_hdr = core.parse_ecs_blob_header(orig_raw)
    orig_dur = float(orig_hdr["duration"])
    orig_flags = int(orig_hdr["flags"])

    tpl = baker._parse_template_structure(baker.load_stock_template_blob(game_root))
    n_frames = max(12, int(round(orig_dur * fps)) + 1)
    out_times = np.linspace(0.0, orig_dur, n_frames, dtype=np.float64)

    sampled = _sample_athletic_backflip_for_duration(orig_dur, out_times, tpl, game_root=game_root)
    return remix._pack_sampled_to_ecs_blob(sampled, tpl, out_times, flags=orig_flags)


def apply_athletic_backflip_to_standalone_animclip(
    game_root: Path,
    bundle_hash: int,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """
    Overwrite a standalone Unity Humanoid `AnimationClip` bundle's FULL pose — `BodyT`, `BodyQ`,
    all 4 Foot/Hand IK goals, AND all 90+ body humanoid muscle curves — with our proven athletic
    `Standing_Backflip` time-warped to the clip's exact stock duration and frame count!
    """
    backup_path = core.ensure_bundle_backup(game_root, bundle_hash)
    orig_bytes = backup_path.read_bytes()
    env = UnityPy.load(orig_bytes)

    tpl = baker._parse_template_structure(baker.load_stock_template_blob(game_root))
    muscle_map = _load_ecs_muscle_attr_map()
    edited_clip_name = ""

    for obj in env.objects:
        if obj.type.name != "AnimationClip":
            continue
        tt = obj.read_typetree()
        edited_clip_name = tt.get("m_Name", str(bundle_hash))
        mc = tt.get("m_MuscleClip") or {}
        clip_data = (mc.get("m_Clip") or {}).get("data") or {}
        sc_n = int((clip_data.get("m_StreamedClip") or {}).get("curveCount", 0))
        dc = clip_data.get("m_DenseClip") or {}
        dc_n = int(dc.get("m_CurveCount", 0))
        n_frames = int(dc.get("m_FrameCount", 0))
        idx_arr = mc.get("m_IndexArray") or []
        if n_frames < 2 or dc_n <= 0 or len(idx_arr) < 137:
            continue

        arr = np.array(dc["m_SampleArray"], dtype=np.float32).reshape(n_frames, dc_n)
        orig_dur = max(0.05, float(mc.get("m_StopTime", 1.0)) - float(mc.get("m_StartTime", 0.0)))
        out_times = np.linspace(0.0, orig_dur, n_frames, dtype=np.float64)
        sampled = _sample_athletic_backflip_for_duration(orig_dur, out_times, tpl, game_root=game_root)

        # 1. Copy BodyT (slots 7..9), BodyQ (10..13), and 4x IK goals (14..41) from sampled["secondary"][2..11]
        sec_slot_offsets = [
            (2, 7, 3),   # BodyT
            (3, 10, 4),  # BodyQ
            (4, 14, 3),  # LeftFootT
            (5, 17, 4),  # LeftFootQ
            (6, 21, 3),  # RightFootT
            (7, 24, 4),  # RightFootQ
            (8, 28, 3),  # LeftHandT
            (9, 31, 4),  # LeftHandQ
            (10, 35, 3), # RightHandT
            (11, 38, 4), # RightHandQ
        ]
        for s_grp, u_start, n_comp in sec_slot_offsets:
            if s_grp < len(sampled["secondary"]):
                for c in range(n_comp):
                    slot = u_start + c
                    col = idx_arr[slot] - sc_n
                    if 0 <= col < dc_n:
                        arr[:, col] = sampled["secondary"][s_grp][c].astype(np.float32)

        # 2. Copy ALL 90+ body humanoid muscle curves (slots 42..136) so the entire skeleton
        #    visibly performs the crouch -> launch -> tuck -> backflip even if Root Motion is off!
        for gi, chan_idx, u_attr in muscle_map:
            if u_attr >= len(idx_arr) or gi >= len(sampled["primary"]):
                continue
            col = idx_arr[u_attr] - sc_n
            if not (0 <= col < dc_n):
                continue
            # Find track index inside tpl["primary"][gi] matching bt==3 and channel==chan_idx
            for ti, tr in enumerate(tpl["primary"][gi]["tracks"]):
                if (tr["packed"] & 0xFFFF) == 3 and (tr["packed"] >> 16) == chan_idx:
                    arr[:, col] = sampled["primary"][gi][ti].astype(np.float32)
                    break

        dc["m_SampleArray"] = arr.reshape(-1).tolist()
        obj.save_typetree(tt)

    if progress_cb:
        progress_cb(f"Writing full-body backflip standalone AnimationClip {edited_clip_name} ({bundle_hash})...")
    wres = _repack_and_write_vfx_env(game_root, bundle_hash, env)
    wres["clip_name"] = edited_clip_name
    return wres


def apply_backflip_ice_spear_pack(
    game_root: Path = core.DEFAULT_GAME_ROOT,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """
    Make EVERY Ice Spear / Frost Lance cast animation on Frost Mage (`boyce-01`) perform our
    proven full-body athletic 360° backflip (`Standing_Backflip`, exact stock duration, zero
    hitbox/GCD drift).
    Patches BOTH:
      1) The Rukhanka ECS animation bundle (`bin/ecs/anim/as_f_boyce-01_*`, bh=1467464505)
         with FULL `P[91]`/`P[155]` (`Hip_J` pelvis bone), 36 `HLP_` deformers, all 95 humanoid
         muscles, and `BodyT`/`BodyQ`/IK!
      2) Every standalone Unity `AnimationClip` bundle (`as_f_boyce-01_*`) with all 90+ humanoid
         muscles + `BodyT`/`BodyQ`/IK replaced!
    """
    bh = PLAYABLE_CLASSES["boyce-01"]["anim_bundle"]
    slots = {s.name: s for s in core.list_bundle_emotes(game_root, bh, use_backup=True)}
    targets = [c for c in ICE_SPEAR_CLIPS if c in slots]

    state = core.load_state()
    overrides_all = dict(state.get("overrides", {}))
    bkey = str(bh)
    bundle_overrides = dict(overrides_all.get(bkey, {}))

    generated = []
    for clip_name in targets:
        blob = build_athletic_backflip_ecs_blob(
            bh,
            clip_name,
            game_root=game_root,
            progress_cb=progress_cb,
        )
        short = clip_name.replace("as_f_boyce-01_", "")
        entry = core.add_dance_to_library(
            title=f"BACKFLIP FULL [boyce-01] {short} (Athletic 360°)",
            blob=blob,
            source_label="atk_style:athletic_backflip_full",
            notes=f"Full-body athletic 360° backflip (Hip_J + 95 muscles + BodyT/Q) for {clip_name} ({slots[clip_name].duration:.2f}s exact match)",
        )
        bundle_overrides[clip_name] = entry["id"]
        generated.append((clip_name, slots[clip_name].duration, len(blob)))

    slot_to_blob = {}
    for sname, eid in bundle_overrides.items():
        _, blob = core.read_library_blob(eid)
        slot_to_blob[sname] = blob

    res = core.apply_bundle_overrides(
        game_root,
        bh,
        slot_to_blob,
        preserve_clip_hash=True,
        force_loop_flag=False,
        progress_cb=progress_cb,
    )
    overrides_all[bkey] = bundle_overrides
    state["overrides"] = overrides_all

    # Also patch ALL standalone Unity `AnimationClip` bundles for these Frost Lance clips!
    standalone_map = discover_standalone_animclip_bundles(game_root, targets)
    standalone_patched = []
    vfx_state = dict(state.get("vfx_overrides", {}))
    for cname, sbh in sorted(standalone_map.items()):
        sres = apply_athletic_backflip_to_standalone_animclip(game_root, sbh, progress_cb=progress_cb)
        standalone_patched.append((cname, sbh, sres.get("compression", "")))
        vfx_state[str(sbh)] = {
            "preset": "athletic_backflip_full",
            "type": "standalone_animclip",
            "clip_name": cname,
        }
    state["vfx_overrides"] = vfx_state
    core.save_state(state)
    return {
        "bundle_hash": bh,
        "generated": generated,
        "standalone_patched": standalone_patched,
        "apply_result": res,
    }
