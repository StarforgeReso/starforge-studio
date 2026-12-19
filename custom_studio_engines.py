"""Custom Color-Wheel Engine & Custom HUD Image Uploader for BPSR StarForge Studio.

Adds two release-ready user-customizable engines on top of the verified BPSR core modules:
  1. Live Custom Color-Wheel Recoloring for:
     - Any class's Skill Particle VFX (`apply_custom_vfx_color`) — accepts any Primary + Accent
       hex colors from the UI color wheel + HDR glow, particle size & density sliders!
     - Any class's In-Game Weapons (`apply_custom_weapon_color`) — accepts Body Tint, Trim/Metal,
       Gem/Accent, and Glow/Rune hex colors from the UI color wheel + optional matching aura!
  2. Direct User Image Upload for Custom HUD Skins (`apply_custom_hud_images`) — lets users
     upload their own PNGs for any of the modded HUD slots (Boss Bar, Player HP/Stamina Bar,
     Class Gauge, Crystal Pips, Minimap Ring, Skill Ring, Ultimate Ring, Quick-Item Frame,
     Ability Wheel) OR use the bundled Celestial Gold & Teal skin + Clutter Toggles!
"""
from __future__ import annotations

import shutil
from pathlib import Path
from typing import Callable, Optional

from PIL import Image

import bpsr_dance_core as core
import bpsr_attack_studio as atk
import bpsr_ui_tools as ui


def hex_to_rgb01(hex_str: str) -> tuple[float, float, float]:
    h = hex_str.strip().lstrip("#")
    if len(h) == 3:
        h = "".join(ch * 2 for ch in h)
    if len(h) != 6:
        return (0.35, 0.78, 1.0)
    return (int(h[0:2], 16) / 255.0, int(h[2:4], 16) / 255.0, int(h[4:6], 16) / 255.0)


def apply_custom_vfx_color(
    game_root: Path,
    class_id: str,
    primary_hex: str,
    accent_hex: str,
    hdr_boost: float = 1.40,
    size_mult: float = 1.25,
    density_mult: float = 1.50,
    core_only: bool = False,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Register a dynamic custom color-wheel theme into `bpsr_attack_studio.VFX_THEMES` and apply it."""
    rgb = hex_to_rgb01(primary_hex)
    acc = hex_to_rgb01(accent_hex)
    edge = tuple(min(1.0, 0.45 + 0.55 * c) for c in acc)
    deep = tuple(max(0.01, c * 0.48) for c in rgb)

    custom_id = "_starforge_custom_vfx"
    atk.VFX_THEMES[custom_id] = {
        "label": f"Custom Color ({primary_hex} / {accent_hex})",
        "description": "User color-wheel VFX palette.",
        "rgb": rgb,
        "accent_rgb": acc,
        "edge_rgb": edge,
        "deep_rgb": deep,
        "hdr_boost": float(hdr_boost),
        "size_mult": float(size_mult),
        "speed_mult": 1.12,
        "density_mult": float(density_mult),
        "noise_boost": 0.35,
    }
    return atk.apply_vfx_theme_to_class(
        game_root=game_root,
        class_id=class_id,
        theme_id=custom_id,
        core_only=core_only,
        include_external_materials=True,
        custom_size_mult=float(size_mult),
        custom_density_mult=float(density_mult),
        progress_cb=progress_cb,
    )


def apply_custom_weapon_color(
    game_root: Path,
    class_id: str,
    body_hex: str,
    trim_hex: str,
    accent_hex: str,
    glow_hex: str,
    body_brightness: float = 0.72,
    glow_intensity: float = 3.2,
    include_vfx: bool = True,
    tiers: Optional[list[int]] = None,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Apply a user-chosen 4-channel color-wheel recolor to a class's in-game weapons + aura."""
    body_rgb = hex_to_rgb01(body_hex)
    trim_rgb = hex_to_rgb01(trim_hex)
    acc_rgb = hex_to_rgb01(accent_hex)
    glow_rgb = hex_to_rgb01(glow_hex)

    # Register matching VFX aura theme
    vfx_id = "_starforge_custom_wp_vfx"
    atk.VFX_THEMES[vfx_id] = {
        "label": f"Custom Weapon Aura ({glow_hex})",
        "description": "Weapon-matched custom glow.",
        "rgb": acc_rgb,
        "accent_rgb": glow_rgb,
        "edge_rgb": tuple(min(1.0, 0.35 + 0.65 * c) for c in glow_rgb),
        "deep_rgb": tuple(max(0.02, c * 0.45) for c in acc_rgb),
        "hdr_boost": 1.42,
        "size_mult": 1.15,
        "speed_mult": 1.12,
        "density_mult": 1.30,
        "noise_boost": 0.30,
    }

    preset_id = "_starforge_custom_weapon"
    hdr_core = tuple(c * float(glow_intensity) for c in glow_rgb)
    fresnel = tuple(min(1.0, 0.30 + 0.70 * c) for c in glow_rgb)
    outline = tuple(c * 0.22 for c in acc_rgb)

    atk.WEAPON_SKIN_PRESETS[preset_id] = {
        "label": f"Custom Color Wheel ({body_hex} / {glow_hex})",
        "description": "Custom color-wheel weapon skin.",
        "body_lift": (float(body_brightness), 0.52, body_rgb),
        "trim_green": trim_rgb,
        "filigree_red": trim_rgb,
        "accent_blue": acc_rgb,
        "hdr_core": hdr_core,
        "fx_color": glow_rgb,
        "fresnel": fresnel,
        "outline": outline,
        "vfx_theme": vfx_id,
    }
    return atk.apply_weapon_skin_preset(
        game_root=game_root,
        class_id=class_id,
        preset_id=preset_id,
        tiers=tiers,
        include_vfx=include_vfx,
        progress_cb=progress_cb,
    )


# ---------------------------------------------------------------------------
# Official In-Game English Weapon Skin Name Resolver (Patch Table 1404907283)
# ---------------------------------------------------------------------------

CLASS_WEAPON_SKIN_CODE: dict[str, int] = {
    "olvera-01": 731,   # Stormblade
    "boyce-01": 732,    # Frost Mage
    "tata-01": 733,     # Heavy Guardian
    "tina-01": 734,     # Wind Knight
    "iruna-01": 735,    # Verdant Oracle / Ring
    "comeau-01": 737,   # Blade / Edge
    "rodri-01": 739,    # Marksman
    "farfara-01": 740,  # Shield Knight (Aegis)
    "guitar-01": 741,   # Beat Performer
}

# Fallback tier labels if the game's WeaponSkinTable isn't present
FALLBACK_TIER_LABELS: dict[int, str] = {
    1: "Magna Memory",
    2: "Mirrorlight",
    3: "Twilight Wish",
    4: "Sakura",
    5: "Doomlord",
    6: "Far Sea (Ocean)",
    7: "Emberglow",
    8: "Gilded Promise",
    9: "Voidborn",
    10: "Nocturnal Trickery",
    11: "Astral Snowfall",
    12: "Radiant Ceremonial",
    13: "Emberheart",
    14: "Eternal Radiance (Sun)",
}

_WEAPON_NAMES_CACHE: Optional[dict[int, dict[int, str]]] = None


def load_ingame_weapon_skin_names(game_root: Path) -> dict[int, dict[int, str]]:
    """Decode exact English weapon skin names (`class_code -> {tier: name}`) from BPSR's Patch tables."""
    global _WEAPON_NAMES_CACHE
    if _WEAPON_NAMES_CACHE is not None:
        return _WEAPON_NAMES_CACHE

    import struct
    result: dict[int, dict[int, str]] = {}
    try:
        patch_dir = core.container_dir(game_root) / "Patch"
        tbl_path = patch_dir / "1404907283.bytes"
        if not tbl_path.is_file():
            return result
        en_map = core._load_english_lang_map(patch_dir)
        raw = tbl_path.read_bytes()
        nrows = struct.unpack_from("<I", raw, 8)[0]
        data_sz = struct.unpack_from("<I", raw, 16)[0]
        row_sz = data_sz // max(1, nrows)
        rows_start = 20 + nrows * 8
        for i in range(nrows):
            off = rows_start + i * row_sz
            if off + 12 > len(raw):
                break
            wid = struct.unpack_from("<I", raw, off)[0]
            nid = struct.unpack_from("<I", raw, off + 4)[0]
            if wid % 10000 < 100:
                nm = en_map.get(nid, "")
                if nm:
                    cc = wid // 10000
                    tier = wid % 100
                    result.setdefault(cc, {})[tier] = nm
    except Exception:
        pass

    if result:
        _WEAPON_NAMES_CACHE = result
    return result


def get_weapon_tier_display_name(game_root: Path, class_id: str, tier: int) -> str:
    """Return the exact in-game English weapon name for `(class_id, tier)`."""
    names_by_cc = load_ingame_weapon_skin_names(game_root)
    cc = CLASS_WEAPON_SKIN_CODE.get(class_id)
    if cc and cc in names_by_cc and tier in names_by_cc[cc]:
        return names_by_cc[cc][tier]
    return FALLBACK_TIER_LABELS.get(tier, f"Weapon Tier {tier:02d}")


def list_class_weapon_skins(game_root: Path, class_id: str) -> list[dict]:
    """Return a clean dropdown list of weapon skins with official in-game English names."""
    # Preferred order: Eternal Radiance (14), Far Sea (6), then remaining skins in-game
    preferred_order = [14, 6, 8, 7, 1, 9, 10, 11, 12, 13, 4, 5, 3, 2]
    out = []
    for tier in preferred_order:
        nm = get_weapon_tier_display_name(game_root, class_id, tier)
        tag = ""
        if tier == 14:
            tag = " [Sun / Aura]"
        elif tier == 6:
            tag = " [Ocean / Aura]"
        elif tier == 8:
            tag = " [Aura]"
        out.append({
            "tier": tier,
            "name": nm,
            "label": f"{nm}{tag}",
        })
    return out


# ---------------------------------------------------------------------------
# Custom HUD Image Uploader (Supports ANY user PNG per HUD slot!)
# ---------------------------------------------------------------------------

HUD_SLOT_SPECS = {
    "boss_bar": {
        "label": "Boss Health Bar Frame",
        "target_file": "boss_frame_clean.png",
        "size": (984, 234),
        "toggle_key": "skin_boss_bar",
        "desc": "Wide ornate boss bar frame (recommended transparent PNG, ~984×234)",
    },
    "boss_medallion": {
        "label": "Boss Center % Medallion",
        "target_file": "boss_medallion_overlay.png",
        "size": (120, 92),
        "toggle_key": "skin_boss_bar",
        "desc": "Center plaque behind live boss HP % (recommended transparent PNG, ~120×92)",
    },
    "player_twin_bar": {
        "label": "Player HP & Stamina Bar",
        "target_file": "player_twin_bar.png",
        "size": (560, 134),
        "toggle_key": "skin_player_twin_bar",
        "desc": "Player health + stamina twin frame (transparent PNG, ~560×134)",
    },
    "frost_gauge": {
        "label": "Class Resource Gauge Bar (All Classes)",
        "target_file": "frost_gauge_off.png",
        "also_copy_to": "frost_gauge_on.png",
        "size": (476, 110),
        "toggle_key": "skin_frost_gauge",
        "desc": "Applies to all 9 classes (Frost Mage, Stormblade, Heavy Guardian, Wind Knight, Beat Performer, Shield Knight, Marksman, Berserker, Verdant Oracle)",
    },
    "frost_pip_off": {
        "label": "Class Resource Pip — Empty (All Classes)",
        "target_file": "frost_pip_off.png",
        "size": (64, 76),
        "toggle_key": "skin_frost_gauge",
        "desc": "Empty class resource pip socket across all 9 classes (~64×76)",
    },
    "frost_pip_on": {
        "label": "Class Resource Pip — Full (All Classes)",
        "target_file": "frost_pip_on.png",
        "size": (64, 76),
        "toggle_key": "skin_frost_gauge",
        "desc": "Charged class resource pip across all 9 classes (~64×76)",
    },
    "minimap_ring": {
        "label": "Minimap Compass Ring",
        "target_file": "minimap_ring.png",
        "size": (256, 256),
        "toggle_key": "skin_minimap_ring",
        "desc": "Circular minimap bezel with hollow transparent center (~256×256)",
    },
    "skill_ring": {
        "label": "Skill Button Frame",
        "target_file": "skill_ring.png",
        "size": (160, 176),
        "toggle_key": "skin_skill_rings",
        "desc": "Normal & resonance skill button ring (~160×176)",
    },
    "ult_ring": {
        "label": "Ultimate Skill Crown Frame",
        "target_file": "ult_ring.png",
        "size": (180, 180),
        "toggle_key": "skin_skill_rings",
        "desc": "Ultimate skill ornate bezel (~180×180)",
    },
    "item_square": {
        "label": "Quick-Item / Potion Frame",
        "target_file": "item_square.png",
        "size": (128, 144),
        "toggle_key": "skin_consumable_frames",
        "desc": "Square consumable/quick-item slot frame (~128×144)",
    },
}


def ensure_bundled_hud_defaults(studio_assets_dir: Path) -> Path:
    """Seed `bpsr_ui_tools.SKIN_ASSETS_DIR` from bundled `hud_defaults` so standalone release
    builds work with zero dependency on developer folders!"""
    defaults_dir = studio_assets_dir / "hud_defaults"
    dst = ui.SKIN_ASSETS_DIR
    dst.mkdir(parents=True, exist_ok=True)
    if defaults_dir.exists():
        for png in defaults_dir.glob("*.png"):
            target = dst / png.name
            if not target.exists():
                shutil.copy2(png, target)
    return dst


def reset_hud_slot_to_default(studio_assets_dir: Path, slot_id: str) -> None:
    """Restore a single HUD slot image back to the bundled Celestial default PNG."""
    spec = HUD_SLOT_SPECS[slot_id]
    defaults_dir = studio_assets_dir / "hud_defaults"
    dst = ui.SKIN_ASSETS_DIR
    dst.mkdir(parents=True, exist_ok=True)
    for fn in [spec["target_file"]] + ([spec["also_copy_to"]] if "also_copy_to" in spec else []):
        src = defaults_dir / fn
        if src.exists():
            shutil.copy2(src, dst / fn)


def upload_custom_hud_image(slot_id: str, uploaded_png: Path) -> dict:
    """Save & aspect-fit a user-uploaded PNG/JPG into a HUD slot inside `SKIN_ASSETS_DIR`."""
    if slot_id not in HUD_SLOT_SPECS:
        raise ValueError(f"Unknown HUD slot: {slot_id}")
    spec = HUD_SLOT_SPECS[slot_id]
    w, h = spec["size"]
    im = Image.open(uploaded_png).convert("RGBA")
    # Smart resize to exact Unity atlas host sprite dimensions while keeping crisp alpha
    resized = im.resize((w, h), Image.Resampling.LANCZOS)
    ui.SKIN_ASSETS_DIR.mkdir(parents=True, exist_ok=True)
    out_p = ui.SKIN_ASSETS_DIR / spec["target_file"]
    resized.save(out_p)
    if "also_copy_to" in spec:
        resized.save(ui.SKIN_ASSETS_DIR / spec["also_copy_to"])
    return {"slot": slot_id, "file": out_p.name, "size": [w, h]}
