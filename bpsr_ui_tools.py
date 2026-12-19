"""BPSR Custom HUD, Full Celestial Skin Suite & Clutter Toggle Engine (`bpsr_ui_tools.py`).

100% file-based, zero-injection client-side UI modding for Blue Protocol: Star Resonance:

1. **Full Celestial Gold & Teal HUD Skin Suite** (all textures packed cleanly into free
   slots of `ui/atlas/mainui` Patch bundle `2826037989.bundle` so zero `.pkg` size limits
   are hit, and every prefab in `Patch/*.bundle` references them natively!):
   - **Boss Health Bar** (`389745035.bundle`, `3136266844.bundle`):
     * `pro_bg_lifebar` -> Full `984x234` ornate winged halo frame (static "13%" stripped)
     * `blood_icon_1` -> `120x92` Center Medallion Plaque overlaid cleanly over the ruby HP fill
     * `lab_blood_percent` -> Live Boss HP `%` dead-center inside the medallion plaque
     * Micro-polished crimson fill extents tucked cleanly behind the gold side caps
   - **Player Twin HP + Stamina Bar** (`4148024477.bundle`):
     * `battle_bar_oneself_frame` -> `560x134` ornate twin-channel Celestial frame spanning
       both `group_blood` (HP) and `group_str` (Stamina) seamlessly, with bright jade HP and
       gold Stamina sliding cleanly inside the dark teal glass troughs!
   - **Frost Mage Class Gauge & Crystal Pips** (`1882047798.bundle`):
     * `map_frame_adorn_01` / `map_frame_adorn_02` -> `476x110` ornate Frost Snowflake Gauge
       (standard + energized states) with the frost bar aligned inside the teal trough
     * `handoff_dimension_frame` / `handoff_dimension_frame02` -> `64x76` ornate Celestial
       Crystal Pips (empty dark teal socket & glowing cyan ice crystal)
   - **Minimap Compass Ring** (`3801565776.bundle`):
     * `main_frame_map_pc` & `main_frame_map` -> `256x256` ornate winged compass bezel scaled
       around the circular minimap mask (`mask` centered inside the inner gold ring!)
   - **Skill & Ultimate Slot Rings** (`459198435.bundle`):
     * `skill_touch` -> `160x176` ornate Celestial crescent skill bezel for normal/resonance skills
     * `parkour_icon_skill_1` -> `180x180` ornate winged sun-crown bezel for Ultimate skills
   - **Consumable / Quick-Item Square Frame** (`1110101881.bundle`, `1590640032.bundle`, `3664090449.bundle`):
     * `qte_skill_par_2` -> `128x144` ornate winged Celestial square item frame for PC quick items
     * Also skins `item_aquare_bottom_empty` in `ui/atlas/item_prop` (`3664090449.bundle`)!
   - **Companion Party / Shield / Mob Bars** (`477143965.bundle`)

2. **Individual HUD Clutter Toggles** (safe RectTransform `m_LocalScale = (0, 0, 0)` hiding —
   never disables GameObjects so Lua UI scripts never throw `NullReferenceException`!):
   - Hide Quest Tracker (`node_left_track` in `820269171`, plus `621986331`)
   - Hide Zone / Line Indicator (`group_sceneline`, `group_sceneline_recycle`, `node_map_area_name`)
   - Hide Bottom Hotkey Legend (`1905847786`, `img_bottom` in `820269171`)
   - Hide Bottom-Right Action Buttons (`node_bottom_btns_sub` in `820269171`)
   - Hide UID / Network / Level Watermark (`lab_uid`, `node_experience`, `lab_lv` in `4148024477`; `node_bottom_ui_sub` in `820269171`)
   - Hide Minimap (`group_minimap` in `820269171`)
   - Hide Chat Box (`3775086157`)
   - Hide Consumable Quick-Item Bar (`takemedicine_sub` in `4148024477`)
   - Hide Top-Right Menu Icons (`group_upper_right` in `820269171`, keeps Party list `node_team` visible!)
"""

from __future__ import annotations

import copy
import json
import shutil
import sys
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

import numpy as np
from PIL import Image, ImageEnhance

if getattr(sys, "frozen", False):
    MODDING_ROOT = Path(sys.executable).resolve().parent
else:
    MODDING_ROOT = Path(__file__).resolve().parent
    if str(MODDING_ROOT) not in sys.path:
        sys.path.insert(0, str(MODDING_ROOT))
    DEPS_DIR = MODDING_ROOT / ".bpsr-deps"
    if DEPS_DIR.is_dir() and str(DEPS_DIR) not in sys.path:
        sys.path.insert(0, str(DEPS_DIR))

import UnityPy  # noqa: E402
from UnityPy.enums import TextureFormat  # noqa: E402
import bpsr_dance_core as core  # noqa: E402

# ---------------------------------------------------------------------------
# Patch bundle hashes touched by Celestial HUD Skin + Clutter Toggles
# ---------------------------------------------------------------------------
BH_MAINUI_ATLAS = 2826037989           # ui/atlas/mainui
BH_HUD_BASE_ATLAS = 477143965          # ui/atlas/hud_base
BH_ITEM_PROP_ATLAS = 3664090449        # ui/atlas/item_prop
BH_BOSS_PREFAB_PC = 389745035          # ui/prefabs/battle/battle_boss_blood_sub_pc
BH_BOSS_PREFAB_SUB1_PC = 3136266844    # ui/prefabs/battle/battle_boss_blood_sub1_pc
BH_BATTLE_HUD_PC = 4148024477          # ui/prefabs/battle/battle_main_node_window_pc
BH_MINIMAP_PC = 3801565776             # ui/prefabs/main/main_minimap_sub_pc
BH_FROST_GAUGE_TPL = 1882047798        # ui/prefabs/main/battle_weapon_snow/main_snow_tpl
BH_RES_BEAN_PREFAB = 3549780873        # ui/prefabs/battle/battle_res_bean & battle_res_bean_pc
BH_CLASS_RES_TPLS = (
    3488183849,  # main_thunder_tpl
    71941758,    # main_rock_tpl
    3657993714,  # main_lance_tpl
    2711737403,  # main_guitar_tpl
    3900600446,  # main_sword_tpl
    4024400019,  # main_shooter_tpl
    817483469,   # main_axe_tpl
    985306492,   # main_milk_tpl
)
BH_SKILL_BTN_PC = 459198435            # ui/prefabs/controller/controller_skill_new_tpl_pc
BH_SKILL_DRAWER_FOLD_PC = 2170171779   # ui/prefabs/battle/battle_main_node_window_skill_drawer_fold_pc
BH_SKILL_DRAWER_FOLD_TPL_PC = 75025314 # ui/prefabs/controller/controller_skill_drawer_fold_tpl_pc
BH_SKILL_DRAWER_EXPAND_PC = 795293502  # ui/prefabs/battle/battle_main_node_window_skill_drawer_expand_pc
BH_SKILL_DRAWER_EXPAND_TPL_PC = 1255922397  # ui/prefabs/controller/controller_skill_drawer_expand_tpl_pc
BH_SKILL_DRAWER_EXPAND_WRAP_PC = 4072047961 # ui/prefabs/controller/controller_expand_skill_tpl_pc
BH_MEDICINE_ITEM_PC = 1110101881       # ui/prefabs/controller/take_medicine_item_pc
BH_MAIN_HUD_PC = 820269171             # ui/prefabs/main/main_main_pc
BH_QUEST_TRACK_PC = 621986331          # ui/prefabs/main/track/quest_track_sub_pc
BH_KEY_BOTTOM_PC = 1905847786          # ui/prefabs/main/main_pc/main_key_bottom_tpl_pc
BH_CHAT_PC = 3775086157                # ui/prefabs/main/chat/main_chat_pc

ALL_MANAGED_BUNDLES = (
    BH_MAINUI_ATLAS,
    BH_HUD_BASE_ATLAS,
    BH_ITEM_PROP_ATLAS,
    BH_BOSS_PREFAB_PC,
    BH_BOSS_PREFAB_SUB1_PC,
    BH_BATTLE_HUD_PC,
    BH_MINIMAP_PC,
    BH_FROST_GAUGE_TPL,
    BH_RES_BEAN_PREFAB,
    *BH_CLASS_RES_TPLS,
    BH_SKILL_BTN_PC,
    BH_SKILL_DRAWER_FOLD_PC,
    BH_SKILL_DRAWER_FOLD_TPL_PC,
    BH_SKILL_DRAWER_EXPAND_PC,
    BH_SKILL_DRAWER_EXPAND_TPL_PC,
    BH_SKILL_DRAWER_EXPAND_WRAP_PC,
    BH_MEDICINE_ITEM_PC,
    BH_MAIN_HUD_PC,
    BH_QUEST_TRACK_PC,
    BH_KEY_BOTTOM_PC,
    BH_CHAT_PC,
)

# Verified `ui/atlas/mainui` (CAB-4ea26ed9e9ed534799c95751d7645224) PathIDs for our relocated host sprites
MAINUI_CAB = "CAB-4ea26ed9e9ed534799c95751d7645224"
SP_PID_BOSS_FRAME = -8572003954029944880        # pro_bg_lifebar
SP_PID_BOSS_MEDALLION = -3591230588692222795    # blood_icon_1
SP_PID_PLAYER_TWIN = -1912782580984053704       # battle_bar_oneself_frame
SP_PID_MINIMAP_PC = 2758804048369975300         # main_frame_map_pc
SP_PID_MINIMAP_BIG = 2766776277688090352        # main_frame_map
SP_PID_FROST_BAR_OFF = 2011074042220916465      # map_frame_adorn_01
SP_PID_FROST_BAR_ON = 5436746715159437888       # map_frame_adorn_02
SP_PID_FROST_PIP_OFF = -4323510261136845617     # handoff_dimension_frame
SP_PID_FROST_PIP_ON = -714002768003818853       # handoff_dimension_frame02
SP_PID_SKILL_RING = -7343216080721526541        # skill_touch
SP_PID_ULT_RING = -4574990662328164023          # parkour_icon_skill_1
SP_PID_ITEM_SQUARE = 621885180791272276         # qte_skill_par_2
SP_PID_WHEEL_PETAL_NORMAL = 5666841207650242863 # qte_skill_par_1 (196x164 Celestial 4-petal wheel idle)
SP_PID_WHEEL_PETAL_SELECT = -5702368210492600282 # qte_skill_bottom (196x164 Celestial 4-petal wheel hover)
SP_PID_WHEEL_BADGE = 8756214876122692197        # main_play_bubble_frame (32x32 Celestial dark-teal+gold charge badge)

UI_BACKUP_DIR = core.APP_DATA_DIR / "ui_backups"
UI_STATE_FILE = core.APP_DATA_DIR / "ui_skin_state.json"
SKIN_ASSETS_DIR = core.APP_DATA_DIR / "hud_skins" / "celestial_boss"

ASSETS_SRC_DIR = Path(__file__).resolve().parent / "assets" / "hud_defaults" / "raw"

# Bundled transparent PNG boss health bar
DEFAULT_BOSS_CONCEPT = ASSETS_SRC_DIR / "boss_bar.png"

# Bundled Celestial HUD PNG assets
DEFAULT_HUD_PNGS: Dict[str, Path] = {
    "player_twin_bar": ASSETS_SRC_DIR / "player_twin_bar.png",
    "frost_gauge": ASSETS_SRC_DIR / "frost_gauge.png",
    "frost_pip_off": ASSETS_SRC_DIR / "frost_pip_off.png",
    "frost_pip_on": ASSETS_SRC_DIR / "frost_pip_on.png",
    "minimap_ring": ASSETS_SRC_DIR / "minimap_ring.png",
    "skill_ring": ASSETS_SRC_DIR / "skill_ring.png",
    "ult_ring": ASSETS_SRC_DIR / "ult_ring.png",
    "item_square": ASSETS_SRC_DIR / "item_square.png",
    "ability_wheel_sheet": ASSETS_SRC_DIR / "ability_wheel_sheet.png",
}

DEFAULT_HIDE_TOGGLES: Dict[str, bool] = {
    "hide_quest_tracker": False,
    "hide_zone_line": False,
    "hide_bottom_hotkeys": False,
    "hide_bottom_action_btns": False,
    "hide_uid_network": False,
    "hide_minimap": False,
    "hide_chat": False,
    "hide_consumables": False,
    "hide_top_right_icons": False,
}

DEFAULT_SKIN_TOGGLES: Dict[str, bool] = {
    "skin_boss_bar": True,
    "skin_player_twin_bar": True,
    "skin_frost_gauge": True,
    "skin_minimap_ring": True,
    "skin_skill_rings": True,
    "skin_consumable_frames": True,
    "skin_party_bars": True,
}

ZDPS_HUD_ASSET_DIR = Path(r"E:\zdps\BPSR-ZDPS-src\BPSR-ZDPS\Resources\CelestialHud")
ZDPS_RELEASE_ASSET_DIR = Path(r"E:\zdps\BPSR-ZDPS-src\BPSR-ZDPS\bin\Release\net9.0\Resources\CelestialHud")


def _emit(cb: Optional[Callable[[str], None]], msg: str) -> None:
    if cb:
        cb(msg)


def _patch_bundle_path(game_root: Path, bundle_hash: int) -> Path:
    return core.container_dir(game_root) / "Patch" / f"{bundle_hash}.bundle"


def _ensure_ui_backup(game_root: Path, bundle_hash: int) -> Path:
    UI_BACKUP_DIR.mkdir(parents=True, exist_ok=True)
    bak = UI_BACKUP_DIR / f"{bundle_hash}.bundle.bak"
    if not bak.is_file():
        loc = core.locate_bundle(game_root, bundle_hash)
        if loc is None:
            raise FileNotFoundError(f"Could not locate bundle {bundle_hash} in {game_root}")
        bak.write_bytes(core.read_bundle_bytes(loc))
    return bak


def _find_external_file_id(env: UnityPy.Environment, cab_substr: str) -> Optional[int]:
    for f in env.files.values():
        if hasattr(f, "files"):
            for sf in f.files.values():
                if hasattr(sf, "externals"):
                    for i, ext in enumerate(sf.externals, 1):
                        if cab_substr in ext.path:
                            return i
    return None


def _ensure_external_file_id(env: UnityPy.Environment, cab_name: str = MAINUI_CAB) -> int:
    """Return 1-based m_FileID for `cab_name`, appending a clean FileIdentifier to the
    bundle's SerializedFile externals table if not already present."""
    existing = _find_external_file_id(env, cab_name)
    if existing is not None:
        return existing
    for f in env.files.values():
        if hasattr(f, "files"):
            for sf in f.files.values():
                if hasattr(sf, "externals") and sf.externals:
                    ext = copy.deepcopy(sf.externals[0])
                    ext.path = f"archive:/{cab_name}/{cab_name}"
                    ext.guid = b"\x00" * 16
                    ext.type = 0
                    ext.temp_empty = ""
                    sf.externals.append(ext)
                    return len(sf.externals)
    raise RuntimeError(f"Could not append external {cab_name} to bundle")


def _extract_wheel_petal_from_sheet(
    sheet_im: Image.Image,
    crop_box: Tuple[int, int, int, int],
    out_w: int = 196,
    out_h: int = 164,
    target_d_center: float = 66.5,
    is_hover: bool = False,
) -> Image.Image:
    """Slice a single top 90-degree Celestial Role Ability Wheel petal (normal or hover)
    from the user's ability wheel sheet with exact sub-pixel alignment across all 4 rotations."""
    crop = sheet_im.crop(crop_box)
    arr = np.array(crop, dtype=np.float32)
    h, w, _ = arr.shape
    r, g, b = arr[:, :, 0], arr[:, :, 1], arr[:, :, 2]

    # Locate central cyan diamond to establish exact wheel center
    cyan = (b > 165) & (g > 175) & (r < 175)
    mid = cyan.copy()
    mid[: h // 3, :] = False
    mid[2 * h // 3 :, :] = False
    mid[:, : w // 3] = False
    mid[:, 2 * w // 3 :] = False
    ys, xs = np.where(mid)
    cx, cy = float(xs.mean()), float(ys.mean())

    # Measure all 4 dark-teal circular troughs for exact symmetry center & scale
    def _seg_center_radius(indices: np.ndarray) -> Tuple[float, float]:
        splits = np.where(np.diff(indices) > 2)[0] + 1
        seg = max(np.split(indices, splits), key=len)
        return 0.5 * (float(seg[0]) + float(seg[-1])), 0.5 * (float(seg[-1]) - float(seg[0]))

    col_r = arr[:, int(round(cx)), 0]
    top_cy, top_r = _seg_center_radius(np.where(col_r[10 : int(cy - 12)] < 35)[0] + 10)
    bot_cy, bot_r = _seg_center_radius(np.where(col_r[int(cy + 12) : h - 10] < 35)[0] + int(cy + 12))

    row_r = arr[int(round(cy)), :, 0]
    lft_cx, lft_r = _seg_center_radius(np.where(row_r[10 : int(cx - 12)] < 35)[0] + 10)
    rgt_cx, rgt_r = _seg_center_radius(np.where(row_r[int(cx + 12) : w - 10] < 35)[0] + int(cx + 12))

    cx = 0.5 * (lft_cx + rgt_cx)
    cy = 0.5 * (top_cy + bot_cy)
    d_src = 0.25 * ((cy - top_cy) + (bot_cy - cy) + (cx - lft_cx) + (rgt_cx - cx))
    r_src = 0.25 * (top_r + bot_r + lft_r + rgt_r)

    # Convert studio black backdrop to clean alpha while keeping circular troughs & center diamond solid
    yy, xx = np.mgrid[0:h, 0:w]
    in_troughs = (
        ((xx - cx) ** 2 + (yy - top_cy) ** 2 <= (r_src + 5.0) ** 2)
        | ((xx - cx) ** 2 + (yy - bot_cy) ** 2 <= (r_src + 5.0) ** 2)
        | ((xx - lft_cx) ** 2 + (yy - cy) ** 2 <= (r_src + 5.0) ** 2)
        | ((xx - rgt_cx) ** 2 + (yy - cy) ** 2 <= (r_src + 5.0) ** 2)
        | ((np.abs(xx - cx) + np.abs(yy - cy)) <= 22.0)
    )
    maxc = np.maximum(np.maximum(r, g), b)
    if is_hover:
        alpha = np.clip((maxc - 6.0) / 38.0, 0.0, 1.0) * 255.0
    else:
        alpha = np.clip((maxc - 10.0) / 28.0, 0.0, 1.0) * 255.0
    alpha = np.where(in_troughs, 255.0, alpha)
    rad = np.hypot(xx - cx, yy - cy)
    alpha = np.where(rad > d_src * 2.15, 0.0, alpha)

    rgba = arr.copy()
    rgba[:, :, 3] = alpha

    # Affine resample with wheel center placed at vertex (out_w/2, out_h - 9)
    scale = target_d_center / d_src
    vx = out_w / 2.0
    vy = out_h - 9.0
    inv_s = 1.0 / scale
    src_im = Image.fromarray(np.clip(rgba, 0, 255).astype(np.uint8), "RGBA")
    warped = src_im.transform(
        (out_w, out_h),
        Image.Transform.AFFINE,
        (inv_s, 0.0, cx - vx * inv_s, 0.0, inv_s, cy - vy * inv_s),
        resample=Image.Resampling.BICUBIC,
    )
    warr = np.array(warped, dtype=np.float32)

    # Apply smooth anti-aliased 45° diagonal wedge mask so all 4 rotated petals fuse seamlessly
    oy, ox = np.mgrid[0:out_h, 0:out_w].astype(np.float32)
    dx_o = ox - vx
    dy_o = vy - oy
    wedge_mask = np.clip((dy_o - np.abs(dx_o) + 1.0) / 1.8, 0.0, 1.0)
    bot_mask = np.clip((dy_o + 1.0) / 1.5, 0.0, 1.0)
    warr[:, :, 3] = warr[:, :, 3] * wedge_mask * bot_mask
    return Image.fromarray(np.clip(warr, 0, 255).astype(np.uint8), "RGBA")


def _make_celestial_charge_badge(size: int = 32) -> Image.Image:
    """Create a razor-sharp 4x supersampled dark-teal + gold circular charge badge."""
    S = size * 4
    yy, xx = np.mgrid[0:S, 0:S].astype(np.float32)
    c = (S - 1) / 2.0
    r = np.hypot(xx - c, yy - c) / (S / 2.0)
    core_t = np.clip(1.0 - r / 0.72, 0.0, 1.0)
    core_r = 4.0 + 6.0 * core_t
    core_g = 22.0 + 20.0 * core_t
    core_b = 30.0 + 26.0 * core_t

    ang_shade = np.clip(0.5 - 0.5 * ((yy - c) * 0.7 + (xx - c) * 0.3) / (S * 0.45), 0.0, 1.0)
    ring_profile = np.clip(1.0 - np.abs(r - 0.82) / 0.12, 0.0, 1.0)
    gold_r = 165.0 + 88.0 * (0.45 * ang_shade + 0.55 * ring_profile)
    gold_g = 132.0 + 96.0 * (0.45 * ang_shade + 0.55 * ring_profile)
    gold_b = 76.0 + 92.0 * (0.50 * ang_shade + 0.50 * ring_profile)

    in_ring = np.clip((r - 0.68) / 0.05, 0.0, 1.0) * np.clip((0.95 - r) / 0.05, 0.0, 1.0)
    outer_a = np.clip((0.99 - r) / 0.06, 0.0, 1.0)
    rim_blend = np.clip((r - 0.91) / 0.05, 0.0, 1.0)

    rr = (core_r * (1.0 - in_ring) + gold_r * in_ring) * (1.0 - rim_blend) + 28.0 * rim_blend
    gg = (core_g * (1.0 - in_ring) + gold_g * in_ring) * (1.0 - rim_blend) + 22.0 * rim_blend
    bb = (core_b * (1.0 - in_ring) + gold_b * in_ring) * (1.0 - rim_blend) + 14.0 * rim_blend

    arr = np.zeros((S, S, 4), dtype=np.float32)
    arr[:, :, 0] = rr
    arr[:, :, 1] = gg
    arr[:, :, 2] = bb
    arr[:, :, 3] = outer_a * 255.0
    return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), "RGBA").resize(
        (size, size), Image.Resampling.LANCZOS
    )


def _crop_and_fit(
    src_path: Path,
    target_w: int,
    target_h: int,
    alpha_thresh: int = 10,
    pad: int = 2,
    center_on_canvas: bool = True,
) -> Image.Image:
    """Tight-crop a true-alpha PNG around its visible bounds and fit cleanly into target_w x target_h."""
    im = Image.open(src_path).convert("RGBA")
    arr = np.array(im)
    ys, xs = np.where(arr[:, :, 3] > alpha_thresh)
    if len(xs) and len(ys):
        x0 = max(0, int(xs.min()) - pad)
        y0 = max(0, int(ys.min()) - pad)
        x1 = min(im.width, int(xs.max()) + 1 + pad)
        y1 = min(im.height, int(ys.max()) + 1 + pad)
        im = im.crop((x0, y0, x1, y1))

    if not center_on_canvas:
        return im.resize((target_w, target_h), Image.Resampling.LANCZOS)

    scale = min(target_w / max(1, im.width), target_h / max(1, im.height))
    nw = max(1, int(round(im.width * scale)))
    nh = max(1, int(round(im.height * scale)))
    resized = im.resize((nw, nh), Image.Resampling.LANCZOS)
    canvas = Image.new("RGBA", (target_w, target_h), (0, 0, 0, 0))
    canvas.paste(resized, ((target_w - nw) // 2, (target_h - nh) // 2))
    return canvas


def _make_energized_variant(im: Image.Image) -> Image.Image:
    """Create a bright frost-energized glowing variant of a gauge frame."""
    rgb = im.convert("RGB")
    alpha = im.getchannel("A")
    bright = ImageEnhance.Brightness(rgb).enhance(1.18)
    sat = ImageEnhance.Color(bright).enhance(1.25)
    arr = np.array(sat, dtype=np.float32)
    # Subtle icy cyan highlight lift
    arr[:, :, 0] = np.clip(arr[:, :, 0] * 0.96, 0, 255)
    arr[:, :, 1] = np.clip(arr[:, :, 1] * 1.06 + 8.0, 0, 255)
    arr[:, :, 2] = np.clip(arr[:, :, 2] * 1.12 + 16.0, 0, 255)
    out = Image.fromarray(arr.astype(np.uint8), "RGB")
    out.putalpha(alpha)
    return out


def _make_gold_teal_bar_bg(w: int, h: int) -> Image.Image:
    arr = np.zeros((h, w, 4), dtype=np.uint8)
    for y in range(h):
        t = y / max(1, h - 1)
        if y == 0:
            col = (224, 204, 152, 255)
        elif y == h - 1:
            col = (176, 150, 96, 255)
        elif y == 1:
            col = (44, 62, 66, 240)
        elif y == h - 2:
            col = (36, 86, 92, 240)
        else:
            lift = 1.0 - abs(t - 0.5) * 2.0
            col = (int(14 + 10 * lift), int(28 + 18 * lift), int(34 + 22 * lift), 232)
        arr[y, :, :] = col
    for x in (0, w - 1):
        arr[:, x, :] = (232, 214, 162, 255)
        if h >= 4:
            arr[0, x, 3] = 0
            arr[h - 1, x, 3] = 0
    if w >= 12 and h >= 6:
        mid_y = h // 2
        for x in (1, 2, w - 2, w - 3):
            arr[mid_y, x, :] = (130, 245, 242, 255)
    return Image.fromarray(arr, "RGBA")


def _make_glossy_fill(
    w: int,
    h: int,
    top_rgb: Tuple[int, int, int],
    mid_rgb: Tuple[int, int, int],
    bot_rgb: Tuple[int, int, int],
    glow_tip_rgb: Optional[Tuple[int, int, int]] = None,
) -> Image.Image:
    arr = np.zeros((h, w, 4), dtype=np.uint8)
    for y in range(h):
        t = y / max(1, h - 1)
        if t < 0.35:
            u = t / 0.35
            c = [top_rgb[i] * (1 - u) + mid_rgb[i] * u for i in range(3)]
        else:
            u = (t - 0.35) / 0.65
            c = [mid_rgb[i] * (1 - u) + bot_rgb[i] * u for i in range(3)]
        for x in range(w):
            tx = x / max(1, w - 1)
            boost = 1.0 + 0.16 * (tx ** 6)
            if glow_tip_rgb and tx > 0.94:
                gt = (tx - 0.94) / 0.06
                rgb = [min(255, int(c[i] * (1 - gt) + glow_tip_rgb[i] * gt)) for i in range(3)]
            else:
                rgb = [min(255, int(c[i] * boost)) for i in range(3)]
            arr[y, x, :3] = rgb
            arr[y, x, 3] = 255
    return Image.fromarray(arr, "RGBA")


def build_celestial_skin_assets(
    source_image: Optional[Path] = None,
    out_dir: Path = SKIN_ASSETS_DIR,
    sync_to_zdps: bool = True,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> Dict[str, Path]:
    """Build & normalize all Celestial HUD PNG assets (Boss Bar + 8 Custom HUD PNGs)."""
    out_dir.mkdir(parents=True, exist_ok=True)
    paths: Dict[str, Path] = {}

    # ------------------------------------------------------------------
    # A) Boss Healthbar True-Alpha PNG (mirrored + "13%" stripped)
    # ------------------------------------------------------------------
    src = Path(source_image) if source_image else DEFAULT_BOSS_CONCEPT
    if src.is_file():
        _emit(progress_cb, f"Slicing true-alpha Celestial Boss Bar PNG from {src.name}...")
        im = Image.open(src).convert("RGBA")
        if im.size != (1024, 341):
            im = im.resize((1024, 341), Image.Resampling.LANCZOS)
        arr = np.array(im, dtype=np.float32)

        a_chan = arr[:, :, 3]
        spire = (a_chan[40:100, 480:545] > 60).astype(np.float32) * arr[40:100, 480:545, :3].mean(axis=2)
        cx_src = 480 + int(np.argmax(spire.mean(axis=0)))
        half_w = 492
        fx0 = max(0, cx_src - half_w)
        fx1 = min(arr.shape[1], cx_src + half_w)
        fy0, fy1 = 40, 274  # 984 x 234

        frame_raw = arr[fy0:fy1, fx0:fx1].copy()
        fh, fw, _ = frame_raw.shape
        cx = cx_src - fx0
        cy_track = 173.5 - fy0

        # Mirror pristine right half onto left half
        max_dx = min(cx, fw - 1 - cx)
        for dx in range(58, max_dx):
            frame_raw[100:fh, cx - dx, :] = frame_raw[100:fh, cx + dx, :]

        # Strip static "13%" text cleanly out of center medallion obsidian interior
        gy, gx = np.mgrid[0:fh, 0:fw]
        text_box = (np.abs(gx - cx) <= 32.0) & (gy >= 120.0) & (gy <= 147.0)
        vert_glow = np.clip(1.0 - np.abs((gy - cy_track) / 14.0), 0.0, 1.0)
        for c_i, (c_lo, c_hi) in enumerate(((2.0, 6.0), (14.0, 24.0), (16.0, 28.0))):
            grad_val = c_lo + vert_glow * (c_hi - c_lo)
            frame_raw[:, :, c_i] = np.where(text_box, grad_val, frame_raw[:, :, c_i])
        frame_raw[:, :, 3] = np.where(text_box, 253.0, frame_raw[:, :, 3])

        p_frame = out_dir / "boss_frame_clean.png"
        Image.fromarray(np.clip(frame_raw, 0, 255).astype(np.uint8), "RGBA").save(p_frame)

        # Center Medallion Overlay (120 x 92)
        med_x0, med_x1 = cx - 60, cx + 60
        med_y0, med_y1 = 92, 184
        med_arr = frame_raw[med_y0:med_y1, med_x0:med_x1].copy()
        mh, mw, _ = med_arr.shape
        my, mx = np.mgrid[0:mh, 0:mw]
        mcx, mcy = mw / 2.0, cy_track - med_y0
        in_plaque = ((np.abs(mx - mcx) / 47.0) ** 3.0 + (np.abs(my - mcy) / 23.0) ** 3.0) <= 1.0
        in_side_pips = (np.abs(mx - mcx) <= 57.0) & (
            np.abs(my - mcy) <= np.maximum(0.0, 11.0 - (np.abs(mx - mcx) - 43.0) * 0.78)
        )
        in_top_gem = (my <= mcy) & (np.abs(mx - mcx) <= 16.0)
        in_bot_gem = (my >= mcy) & (np.abs(mx - mcx) <= 19.0)
        keep_med = in_plaque | in_side_pips | in_top_gem | in_bot_gem
        med_arr[:, :, 3] = np.where(keep_med, med_arr[:, :, 3], 0.0)
        p_med = out_dir / "boss_medallion_overlay.png"
        Image.fromarray(np.clip(med_arr, 0, 255).astype(np.uint8), "RGBA").save(p_med)

        # Glossy Ruby-Crimson HP Fill
        red_v = np.median(arr[161:187, 78:170, :3], axis=1)
        fill_arr = np.zeros((26, 444, 4), dtype=np.uint8)
        for x in range(444):
            t = x / 443.0
            edge_boost = 1.0 + 0.18 * (t ** 5)
            fill_arr[:, x, :3] = np.clip(red_v * edge_boost, 0, 255).astype(np.uint8)
            fill_arr[:, x, 3] = 255
        p_hp = out_dir / "boss_hp_fill.png"
        Image.fromarray(fill_arr, "RGBA").save(p_hp)

        # Glossy Ivory-Gold Stagger Fill
        stag_v = np.median(arr[204:221, 95:430, :3], axis=1)
        stag_arr = np.zeros((17, 256, 4), dtype=np.uint8)
        for x in range(256):
            stag_arr[:, x, :3] = np.clip(stag_v, 0, 255).astype(np.uint8)
            stag_arr[:, x, 3] = 255
        p_stag = out_dir / "boss_stagger_fill.png"
        Image.fromarray(stag_arr, "RGBA").save(p_stag)

        paths.update({"frame": p_frame, "medallion": p_med, "hp_fill": p_hp, "stagger_fill": p_stag})
    elif (out_dir / "boss_frame_clean.png").is_file():
        paths.update({
            "frame": out_dir / "boss_frame_clean.png",
            "medallion": out_dir / "boss_medallion_overlay.png",
            "hp_fill": out_dir / "boss_hp_fill.png",
            "stagger_fill": out_dir / "boss_stagger_fill.png",
        })

    for k, fn in (("crest", "boss_crest_clean.png"), ("buff_frame", "boss_buff_frame.png")):
        if (out_dir / fn).is_file():
            paths[k] = out_dir / fn

    # ------------------------------------------------------------------
    # B) Process the 8 Newly Provided Celestial HUD PNGs
    # ------------------------------------------------------------------
    _emit(progress_cb, "Preparing all 8 custom Celestial HUD PNG components (Player Bars, Frost Gauge, Minimap, Skills, Items)...")

    # 1) Player Twin HP + Stamina Bar (cropped to 996x238 -> resized to crisp 560x134)
    p_twin_src = DEFAULT_HUD_PNGS["player_twin_bar"]
    if p_twin_src.is_file():
        twin_im = _crop_and_fit(p_twin_src, 560, 134, pad=2, center_on_canvas=False)
        p_twin = out_dir / "player_twin_bar.png"
        twin_im.save(p_twin)
        paths["player_twin_bar"] = p_twin

    # 2) Frost Mage Gauge Bar (476x110 standard + energized lit variant)
    p_fg_src = DEFAULT_HUD_PNGS["frost_gauge"]
    if p_fg_src.is_file():
        fg_off = _crop_and_fit(p_fg_src, 476, 110, pad=2, center_on_canvas=False)
        fg_on = _make_energized_variant(fg_off)
        p_fg_off = out_dir / "frost_gauge_off.png"
        p_fg_on = out_dir / "frost_gauge_on.png"
        fg_off.save(p_fg_off)
        fg_on.save(p_fg_on)
        paths["frost_gauge_off"] = p_fg_off
        paths["frost_gauge_on"] = p_fg_on

    # 3) Frost Crystal Pips (empty socket + lit cyan crystal, 64x76)
    for key, out_name in (("frost_pip_off", "frost_pip_off.png"), ("frost_pip_on", "frost_pip_on.png")):
        ps = DEFAULT_HUD_PNGS[key]
        if ps.is_file():
            pip_im = _crop_and_fit(ps, 64, 76, pad=2, center_on_canvas=True)
            po = out_dir / out_name
            pip_im.save(po)
            paths[key] = po

    # 4) Minimap Compass Ring (256x256, centered cleanly on inner map circle!)
    p_mm_src = DEFAULT_HUD_PNGS["minimap_ring"]
    if p_mm_src.is_file():
        # Preserve original 1024x1024 canvas centering because inner hole is already dead-center at (507.5, 507.0)!
        mm_im = Image.open(p_mm_src).convert("RGBA").resize((256, 256), Image.Resampling.LANCZOS)
        p_mm = out_dir / "minimap_ring.png"
        mm_im.save(p_mm)
        paths["minimap_ring"] = p_mm

    # 5) Skill Button Ring (160x176, aligned so inner icon hole sits cleanly on the skill icon!)
    p_sk_src = DEFAULT_HUD_PNGS["skill_ring"]
    if p_sk_src.is_file():
        sk_im = _crop_and_fit(p_sk_src, 160, 176, pad=2, center_on_canvas=True)
        p_sk = out_dir / "skill_ring.png"
        sk_im.save(p_sk)
        paths["skill_ring"] = p_sk

    # 6) Ultimate Skill Ring (180x180, centered on inner circular icon!)
    p_ult_src = DEFAULT_HUD_PNGS["ult_ring"]
    if p_ult_src.is_file():
        ult_im = Image.open(p_ult_src).convert("RGBA").resize((180, 180), Image.Resampling.LANCZOS)
        p_ult = out_dir / "ult_ring.png"
        ult_im.save(p_ult)
        paths["ult_ring"] = p_ult

    # 7) Consumable / Quick-Item Square Frame (128x144)
    p_it_src = DEFAULT_HUD_PNGS["item_square"]
    if p_it_src.is_file():
        it_im = _crop_and_fit(p_it_src, 128, 144, pad=2, center_on_canvas=True)
        p_it = out_dir / "item_square.png"
        it_im.save(p_it)
        paths["item_square"] = p_it

    # 8) Role Ability Wheel (Idle Petal 196x164, Hover Petal 196x164, Charge Counter Badge 32x32)
    p_wheel_src = DEFAULT_HUD_PNGS.get("ability_wheel_sheet")
    if p_wheel_src and p_wheel_src.is_file():
        sheet_im = Image.open(p_wheel_src).convert("RGBA")
        p_petal_norm = out_dir / "wheel_petal_normal.png"
        p_petal_sel = out_dir / "wheel_petal_select.png"
        p_badge = out_dir / "wheel_charge_badge.png"
        _extract_wheel_petal_from_sheet(sheet_im, (445, 22, 645, 222), is_hover=False).save(p_petal_norm)
        _extract_wheel_petal_from_sheet(sheet_im, (630, 22, 830, 222), is_hover=True).save(p_petal_sel)
        _make_celestial_charge_badge(32).save(p_badge)
        paths["wheel_petal_normal"] = p_petal_norm
        paths["wheel_petal_select"] = p_petal_sel
        paths["wheel_charge_badge"] = p_badge

    # Sync PNGs to ZDPS Resources
    if sync_to_zdps:
        for dst_dir in (ZDPS_HUD_ASSET_DIR, ZDPS_RELEASE_ASSET_DIR):
            if dst_dir.parent.is_dir():
                dst_dir.mkdir(parents=True, exist_ok=True)
                for p in paths.values():
                    shutil.copy2(p, dst_dir / p.name)
        _emit(progress_cb, f"Synced {len(paths)} lossless Celestial HUD PNGs to ZDPS.")

    return paths


def _paste_unity_rect(
    atlas_img: Image.Image,
    sprite_img: Image.Image,
    ux: int,
    uy: int,
    uw: int,
    uh: int,
) -> None:
    """Paste `sprite_img` into a Unity Texture2D PIL image (PIL top-down, Unity bottom-up)."""
    ah = atlas_img.height
    pil_y = ah - (uy + uh)
    resized = sprite_img.convert("RGBA").resize((uw, uh), Image.Resampling.LANCZOS)
    blank = Image.new("RGBA", (uw, uh), (0, 0, 0, 0))
    atlas_img.paste(blank, (ux, pil_y))
    atlas_img.paste(resized, (ux, pil_y))


def _relocate_sprite_in_atlas(
    env: UnityPy.Environment,
    sa_tt: dict,
    sprite_name: str,
    atlas_img: Image.Image,
    new_img: Image.Image,
    new_ux: int,
    new_uy: int,
    new_border: Tuple[float, float, float, float] = (0.0, 0.0, 0.0, 0.0),
) -> bool:
    """Place a high-res sprite into verified empty atlas space and update BOTH Sprite & SpriteAtlas."""
    nw, nh = new_img.size
    _paste_unity_rect(atlas_img, new_img, new_ux, new_uy, nw, nh)

    sp_obj = None
    sp_tt = None
    for o in env.objects:
        if o.type.name == "Sprite":
            tt = o.read_typetree()
            if tt.get("m_Name") == sprite_name:
                sp_obj = o
                sp_tt = tt
                break
    if sp_obj is None or sp_tt is None:
        return False

    rk = sp_tt["m_RenderDataKey"]
    sp_tt["m_Rect"] = {"x": 0.0, "y": 0.0, "width": float(nw), "height": float(nh)}
    sp_tt["m_Border"] = {
        "x": float(new_border[0]),
        "y": float(new_border[1]),
        "z": float(new_border[2]),
        "w": float(new_border[3]),
    }
    sp_tt["m_Pivot"] = {"x": 0.5, "y": 0.5}
    sp_tt["m_RD"]["textureRect"] = {"x": 0.0, "y": 0.0, "width": float(nw), "height": float(nh)}
    sp_obj.save_typetree(sp_tt)

    updated = False
    for entry in sa_tt["m_RenderDataMap"]:
        if entry[0] == rk:
            rd = entry[1]
            rd["textureRect"] = {
                "x": float(new_ux),
                "y": float(new_uy),
                "width": float(nw),
                "height": float(nh),
            }
            rd["textureRectOffset"] = {"x": 0.0, "y": 0.0}
            rd["atlasRectOffset"] = {"x": float(new_ux), "y": float(new_uy)}
            ppu = float(sp_tt.get("m_PixelsToUnits", 100.0))
            rd["uvTransform"] = {
                "x": ppu,
                "y": float(new_ux) + nw * 0.5,
                "z": ppu,
                "w": float(new_uy) + nh * 0.5,
            }
            updated = True
            break
    return updated


def _zero_scale_rt(rt_tt: dict) -> None:
    """Safely hide a uGUI node by zeroing its local scale (keeps GameObject active for Lua!)."""
    rt_tt["m_LocalScale"] = {"x": 0.0, "y": 0.0, "z": 0.0}


def _restore_single_bundle(game_root: Path, bundle_hash: int) -> bool:
    bak = UI_BACKUP_DIR / f"{bundle_hash}.bundle.bak"
    if bak.is_file():
        shutil.copy2(bak, _patch_bundle_path(game_root, bundle_hash))
        return True
    return False


def apply_celestial_hud_skin(
    game_root: Path,
    skin_boss_bar: bool = True,
    skin_player_party_bars: bool = True,
    skin_options: Optional[Dict[str, bool]] = None,
    hide_toggles: Optional[Dict[str, bool]] = None,
    source_image: Optional[Path] = None,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Apply the complete Celestial HUD Suite (all custom PNGs) + HUD Clutter Toggles.

    Every patched bundle starts cleanly from its pristine `.bak` backup so toggling any
    option ON or OFF cleanly updates or restores that exact element with zero drift!
    """
    sk = dict(DEFAULT_SKIN_TOGGLES)
    sk["skin_boss_bar"] = bool(skin_boss_bar)
    sk["skin_party_bars"] = bool(skin_player_party_bars)
    sk["skin_player_twin_bar"] = bool(skin_player_party_bars)
    if skin_options:
        for k, v in skin_options.items():
            if k in sk:
                sk[k] = bool(v)

    ht = dict(DEFAULT_HIDE_TOGGLES)
    if hide_toggles:
        for k, v in hide_toggles.items():
            if k in ht:
                ht[k] = bool(v)

    any_skin = any(sk.values())
    assets = build_celestial_skin_assets(
        source_image=source_image,
        sync_to_zdps=True,
        progress_cb=progress_cb,
    ) if any_skin else {}

    patched_bundles: List[int] = []

    # ------------------------------------------------------------------
    # 1. Patch `ui/atlas/mainui` (2826037989.bundle) — Master High-Res Atlas!
    #    All 11 custom high-res slots live in verified zero-overlap free space!
    # ------------------------------------------------------------------
    if any_skin:
        _emit(progress_cb, "Packing Celestial HUD textures into ui/atlas/mainui (2826037989.bundle)...")
        bak_ui = _ensure_ui_backup(game_root, BH_MAINUI_ATLAS)
        env_ui = UnityPy.load(bak_ui.read_bytes())
        tex_obj = next(o for o in env_ui.objects if o.type.name == "Texture2D")
        sa_obj = next(o for o in env_ui.objects if o.type.name == "SpriteAtlas")
        td = tex_obj.read()
        atlas_im = td.image.convert("RGBA").copy()
        sa_tt = sa_obj.read_typetree()

        rd_by_name: Dict[str, Tuple[int, int, int, int]] = {}
        for o in env_ui.objects:
            if o.type.name == "Sprite":
                tt = o.read_typetree()
                rk = tt["m_RenderDataKey"]
                for k, v in sa_tt["m_RenderDataMap"]:
                    if k == rk:
                        tr = v["textureRect"]
                        rd_by_name[tt["m_Name"]] = (
                            int(round(tr["x"])),
                            int(round(tr["y"])),
                            int(round(tr["width"])),
                            int(round(tr["height"])),
                        )
                        break

        # 1a. Boss Health Bar + Center Medallion
        if sk["skin_boss_bar"] and "frame" in assets:
            frame_im = Image.open(assets["frame"]).convert("RGBA")
            med_im = Image.open(assets["medallion"]).convert("RGBA")
            hp_fill_im = Image.open(assets["hp_fill"]).convert("RGBA")
            stagger_im = Image.open(assets["stagger_fill"]).convert("RGBA")
            crest_im = Image.open(assets["crest"]).convert("RGBA") if "crest" in assets else None

            _relocate_sprite_in_atlas(env_ui, sa_tt, "pro_bg_lifebar", atlas_im, frame_im, 640, 1760)
            _relocate_sprite_in_atlas(env_ui, sa_tt, "blood_icon_1", atlas_im, med_im, 1660, 1820)
            for sp_name in (
                "pro_boss_red_8_pc", "pro_boss_red_8_pc_1", "pro_boss_red_8_pc_2",
                "pro_boss_red_8", "pro_boss_red", "pro_boss_red1", "pro_boss_red2",
            ):
                if sp_name in rd_by_name:
                    _paste_unity_rect(atlas_im, hp_fill_im, *rd_by_name[sp_name])
            for sp_name in ("pro_boss_break", "blood_break"):
                if sp_name in rd_by_name:
                    _paste_unity_rect(atlas_im, stagger_im, *rd_by_name[sp_name])
            for bg_sp in ("boss_break_bg_10", "boss_break_bg_8", "boss_break_bg_6", "boss_self_bottom_pc"):
                if bg_sp in rd_by_name:
                    ux, uy, uw, uh = rd_by_name[bg_sp]
                    _paste_unity_rect(atlas_im, _make_gold_teal_bar_bg(uw, uh), ux, uy, uw, uh)
            if crest_im is not None:
                for crest_sp in ("blood_icon_2", "blood_icon_talent"):
                    if crest_sp in rd_by_name:
                        _paste_unity_rect(atlas_im, crest_im, *rd_by_name[crest_sp])

        # 1b. Player Twin HP + Stamina Bar Frame (560x134 -> `battle_bar_oneself_frame`)
        if sk["skin_player_twin_bar"] and "player_twin_bar" in assets:
            twin_im = Image.open(assets["player_twin_bar"]).convert("RGBA")
            _relocate_sprite_in_atlas(env_ui, sa_tt, "battle_bar_oneself_frame", atlas_im, twin_im, 640, 1590)

        # 1c. Frost Mage Gauge Frame & Crystal Pips
        if sk["skin_frost_gauge"] and "frost_gauge_off" in assets:
            fg_off = Image.open(assets["frost_gauge_off"]).convert("RGBA")
            fg_on = Image.open(assets["frost_gauge_on"]).convert("RGBA")
            _relocate_sprite_in_atlas(env_ui, sa_tt, "map_frame_adorn_01", atlas_im, fg_off, 640, 1460)
            _relocate_sprite_in_atlas(env_ui, sa_tt, "map_frame_adorn_02", atlas_im, fg_on, 1130, 1460)
            if "frost_pip_off" in assets and "frost_pip_on" in assets:
                pip_off = Image.open(assets["frost_pip_off"]).convert("RGBA")
                pip_on = Image.open(assets["frost_pip_on"]).convert("RGBA")
                _relocate_sprite_in_atlas(env_ui, sa_tt, "handoff_dimension_frame", atlas_im, pip_off, 1890, 1620)
                _relocate_sprite_in_atlas(env_ui, sa_tt, "handoff_dimension_frame02", atlas_im, pip_on, 1964, 1620)
            # Frost bar glossy cyan fill (`battle_bar_8` is used by `img_snow_bar`!)
            if "battle_bar_8" in rd_by_name:
                ux, uy, uw, uh = rd_by_name["battle_bar_8"]
                frost_cyan = _make_glossy_fill(uw, uh, (210, 255, 255), (60, 224, 246), (18, 128, 178), (248, 255, 255))
                _paste_unity_rect(atlas_im, frost_cyan, ux, uy, uw, uh)

        # 1d. Minimap Compass Ring (256x256 -> `main_frame_map_pc` + `main_frame_map`)
        if sk["skin_minimap_ring"] and "minimap_ring" in assets:
            mm_im = Image.open(assets["minimap_ring"]).convert("RGBA")
            _relocate_sprite_in_atlas(env_ui, sa_tt, "main_frame_map_pc", atlas_im, mm_im, 1620, 1460)
            # Also paint `main_frame_map` (236x236) in-place so mobile/large mode matches too!
            if "main_frame_map" in rd_by_name:
                _paste_unity_rect(atlas_im, mm_im, *rd_by_name["main_frame_map"])

        # 1e. Skill & Ultimate Rings (`skill_touch` & `parkour_icon_skill_1`) + Role Ability Wheel
        if sk["skin_skill_rings"] and "skill_ring" in assets and "ult_ring" in assets:
            sk_im = Image.open(assets["skill_ring"]).convert("RGBA")
            ult_im = Image.open(assets["ult_ring"]).convert("RGBA")
            _relocate_sprite_in_atlas(env_ui, sa_tt, "skill_touch", atlas_im, sk_im, 1220, 1574)
            _relocate_sprite_in_atlas(env_ui, sa_tt, "parkour_icon_skill_1", atlas_im, ult_im, 1400, 1574)
            if "wheel_petal_normal" in assets and "wheel_petal_select" in assets:
                wp_norm = Image.open(assets["wheel_petal_normal"]).convert("RGBA")
                wp_sel = Image.open(assets["wheel_petal_select"]).convert("RGBA")
                _relocate_sprite_in_atlas(env_ui, sa_tt, "qte_skill_par_1", atlas_im, wp_norm, 1620, 1270)
                _relocate_sprite_in_atlas(env_ui, sa_tt, "qte_skill_bottom", atlas_im, wp_sel, 1830, 1270)
            if "wheel_charge_badge" in assets:
                wb_im = Image.open(assets["wheel_charge_badge"]).convert("RGBA")
                _relocate_sprite_in_atlas(env_ui, sa_tt, "main_play_bubble_frame", atlas_im, wb_im, 1800, 1820)

        # 1f. Consumable Square Frame (`qte_skill_par_2`)
        if sk["skin_consumable_frames"] and "item_square" in assets:
            it_im = Image.open(assets["item_square"]).convert("RGBA")
            _relocate_sprite_in_atlas(env_ui, sa_tt, "qte_skill_par_2", atlas_im, it_im, 1890, 1460)

        # 1g. Companion Player/Action Glossy Fills
        if sk["skin_party_bars"] or sk["skin_player_twin_bar"]:
            player_jade = _make_glossy_fill(334, 8, (192, 255, 246), (54, 214, 200), (18, 120, 126), (244, 255, 252))
            champagne_gold = _make_glossy_fill(334, 8, (255, 252, 232), (238, 212, 140), (168, 134, 66), (255, 255, 248))
            for sp_name in ("battle_bar_blood_top", "battle_bar_num"):
                if sp_name in rd_by_name:
                    _paste_unity_rect(atlas_im, player_jade, *rd_by_name[sp_name])
            for sp_name in (
                "battle_bar_release", "battle_bar_release_pc",
                "boss_self_bar", "boss_self_bar_pc", "boss_self_bar_4", "boss_self_bar_8",
            ):
                if sp_name in rd_by_name:
                    _paste_unity_rect(atlas_im, champagne_gold, *rd_by_name[sp_name])
            for bg_sp in ("battle_bar_oneself_base", "battle_bar_bg", "battle_bar_release_bottom_pc"):
                if bg_sp in rd_by_name:
                    ux, uy, uw, uh = rd_by_name[bg_sp]
                    _paste_unity_rect(atlas_im, _make_gold_teal_bar_bg(uw, uh), ux, uy, uw, uh)

        sa_obj.save_typetree(sa_tt)
        td.set_image(atlas_im, target_format=TextureFormat.DXT5, mipmap_count=1)
        td.save()
        _patch_bundle_path(game_root, BH_MAINUI_ATLAS).write_bytes(env_ui.file.save(packer="lz4"))
        patched_bundles.append(BH_MAINUI_ATLAS)
    else:
        _restore_single_bundle(game_root, BH_MAINUI_ATLAS)

    # ------------------------------------------------------------------
    # 2. Patch Boss Bar Prefabs (`389745035` & `3136266844`) + Micro-Polished Extents
    # ------------------------------------------------------------------
    if sk["skin_boss_bar"]:
        for bh_prefab, label in (
            (BH_BOSS_PREFAB_PC, "battle_boss_blood_sub_pc"),
            (BH_BOSS_PREFAB_SUB1_PC, "battle_boss_blood_sub1_pc"),
        ):
            _emit(progress_cb, f"Aligning Boss Bar, Center Medallion & Live % in {label} ({bh_prefab}.bundle)...")
            bak_p = _ensure_ui_backup(game_root, bh_prefab)
            env_p = UnityPy.load(bak_p.read_bytes())

            go_names: Dict[int, str] = {}
            rt_by_pid: Dict[int, dict] = {}
            for o in env_p.objects:
                if o.type.name == "GameObject":
                    go_names[o.path_id] = o.read_typetree().get("m_Name", "")
                elif o.type.name == "RectTransform":
                    rt_by_pid[o.path_id] = o.read_typetree()

            main_go_pids = {pid for pid, nm in go_names.items() if nm == "img_boss_blood_main"}
            main_rt_orig_w: Dict[int, float] = {}
            for rt_pid, rt in rt_by_pid.items():
                if rt["m_GameObject"]["m_PathID"] in main_go_pids:
                    main_rt_orig_w[rt_pid] = float(rt["m_SizeDelta"].get("x", 456.0))

            lab_pct_go_pids = {pid for pid, nm in go_names.items() if nm == "lab_blood_percent"}

            for o in env_p.objects:
                if o.type.name == "MonoBehaviour":
                    try:
                        tt = o.read_typetree()
                    except Exception:
                        continue
                    gpid = tt.get("m_GameObject", {}).get("m_PathID")
                    if gpid in main_go_pids and "m_Type" in tt and "m_Sprite" in tt:
                        tt["m_Type"] = 0
                        tt["m_PreserveAspect"] = 0
                        o.save_typetree(tt)
                    elif gpid in lab_pct_go_pids and "m_text" in tt:
                        tt["m_fontSize"] = 13.5
                        tt["m_fontSizeBase"] = 13.5
                        tt["m_HorizontalAlignment"] = 2
                        tt["m_VerticalAlignment"] = 512
                        tt["m_fontStyle"] = 1
                        tt["m_fontColor"] = {"r": 0.98, "g": 0.96, "b": 0.90, "a": 1.0}
                        o.save_typetree(tt)
                elif o.type.name == "RectTransform":
                    tt = o.read_typetree()
                    gpid = tt["m_GameObject"]["m_PathID"]
                    gn = go_names.get(gpid, "")
                    father_pid = tt.get("m_Father", {}).get("m_PathID", 0)
                    parent_orig_w = main_rt_orig_w.get(father_pid)

                    if gpid in main_go_pids:
                        orig_w = float(tt["m_SizeDelta"].get("x", 456.0))
                        if orig_w >= 400.0:
                            new_w = 502.0
                            new_h = round(new_w * (234.0 / 984.0), 1)
                            tt["m_SizeDelta"]["x"] = new_w
                            tt["m_SizeDelta"]["y"] = new_h
                            tt["m_AnchoredPosition"]["x"] = float(tt["m_AnchoredPosition"]["x"]) - 23.0
                            tt["m_AnchoredPosition"]["y"] = float(tt["m_AnchoredPosition"]["y"]) + 4.0
                        elif orig_w >= 250.0:
                            new_w = 340.0
                            new_h = round(new_w * (234.0 / 984.0), 1)
                            tt["m_SizeDelta"]["x"] = new_w
                            tt["m_SizeDelta"]["y"] = new_h
                        else:
                            new_w = 152.0
                            new_h = round(new_w * (234.0 / 984.0), 1)
                            tt["m_SizeDelta"]["x"] = new_w
                            tt["m_SizeDelta"]["y"] = new_h
                        o.save_typetree(tt)
                    elif parent_orig_w is not None:
                        fw = 502.0 if parent_orig_w >= 400.0 else (340.0 if parent_orig_w >= 250.0 else 152.0)
                        fh = fw * (234.0 / 984.0)
                        track_y = round(-0.0705 * fh, 2)
                        track_h = round(fh * (24.0 / 234.0), 1)
                        # Micro-polish: inset by 98/984 (~50px per side) so crimson bar tucks cleanly behind gold caps!
                        inset_x = round(-fw * (98.0 / 984.0), 1)

                        if gn in (
                            "img_top_blood", "img_big_blood", "img_little_blood",
                            "addBlood_img", "img_bar_shield", "img_lock_blood", "img_rainbow",
                        ):
                            tt["m_SizeDelta"]["x"] = inset_x
                            tt["m_SizeDelta"]["y"] = track_h
                            tt["m_AnchoredPosition"]["y"] = track_y
                            o.save_typetree(tt)
                        elif gn == "img_icon":
                            tt["m_AnchorMin"] = {"x": 0.5, "y": 0.5}
                            tt["m_AnchorMax"] = {"x": 0.5, "y": 0.5}
                            tt["m_Pivot"] = {"x": 0.5, "y": 0.5}
                            tt["m_SizeDelta"]["x"] = round(fw * (120.0 / 984.0), 1)
                            tt["m_SizeDelta"]["y"] = round(fh * (92.0 / 234.0), 1)
                            tt["m_AnchoredPosition"]["x"] = 0.0
                            tt["m_AnchoredPosition"]["y"] = round(-0.0897 * fh, 2)
                            o.save_typetree(tt)
                        elif gn == "lab_blood_percent":
                            tt["m_AnchorMin"] = {"x": 0.5, "y": 0.5}
                            tt["m_AnchorMax"] = {"x": 0.5, "y": 0.5}
                            tt["m_Pivot"] = {"x": 0.5, "y": 0.5}
                            tt["m_AnchoredPosition"]["x"] = 0.0
                            tt["m_AnchoredPosition"]["y"] = track_y
                            tt["m_SizeDelta"]["x"] = round(fw * (96.0 / 984.0), 1)
                            tt["m_SizeDelta"]["y"] = round(fh * (30.0 / 234.0), 1)
                            o.save_typetree(tt)
                    elif gn == "node_boss_stage":
                        tt["m_AnchoredPosition"]["y"] = float(tt["m_AnchoredPosition"].get("y", -18.0)) - 9.0
                        o.save_typetree(tt)
                    elif gn in ("layout_top_name", "node_hate"):
                        tt["m_AnchoredPosition"]["y"] = float(tt["m_AnchoredPosition"].get("y", 10.0)) + 10.0
                        o.save_typetree(tt)

            _patch_bundle_path(game_root, bh_prefab).write_bytes(env_p.file.save(packer="lz4"))
            patched_bundles.append(bh_prefab)
    else:
        _restore_single_bundle(game_root, BH_BOSS_PREFAB_PC)
        _restore_single_bundle(game_root, BH_BOSS_PREFAB_SUB1_PC)

    # ------------------------------------------------------------------
    # 3. Patch `battle_main_node_window_pc` (4148024477.bundle)
    #    - Player Twin HP + Stamina Celestial Frame (`player_twin_bar`)
    #    - Clutter toggles: UID/Level/Exp (`hide_uid_network`) & Consumables (`hide_consumables`)
    # ------------------------------------------------------------------
    need_battle_patch = sk["skin_player_twin_bar"] or ht["hide_uid_network"] or ht["hide_consumables"]
    if need_battle_patch:
        _emit(progress_cb, "Patching Player Twin HP/Stamina Bar & Battle HUD toggles (4148024477.bundle)...")
        bak_b = _ensure_ui_backup(game_root, BH_BATTLE_HUD_PC)
        env_b = UnityPy.load(bak_b.read_bytes())
        mainui_fid = _find_external_file_id(env_b, MAINUI_CAB) or 14

        go_b = {o.path_id: o.read_typetree().get("m_Name", "") for o in env_b.objects if o.type.name == "GameObject"}
        rt_b = {o.path_id: o.read_typetree() for o in env_b.objects if o.type.name == "RectTransform"}
        rt_by_go_b = {t["m_GameObject"]["m_PathID"]: t for t in rt_b.values()}

        # Identify which `img_bg_player_state_bar` belongs to `group_blood` vs `group_str`
        blood_bg_gpid = None
        str_bg_gpid = None
        for gp, nm in go_b.items():
            if nm == "img_bg_player_state_bar" and gp in rt_by_go_b:
                fpid = rt_by_go_b[gp].get("m_Father", {}).get("m_PathID", 0)
                pnm = go_b.get(rt_b.get(fpid, {}).get("m_GameObject", {}).get("m_PathID", 0), "")
                if pnm == "group_blood":
                    blood_bg_gpid = gp
                elif pnm == "group_str":
                    str_bg_gpid = gp

        for o in env_b.objects:
            if o.type.name == "MonoBehaviour" and sk["skin_player_twin_bar"]:
                try:
                    tt = o.read_typetree()
                except Exception:
                    continue
                gp = tt.get("m_GameObject", {}).get("m_PathID")
                gn = go_b.get(gp, "")
                if gp == blood_bg_gpid and "m_Sprite" in tt:
                    # Point `group_blood/img_bg_player_state_bar` to our full 560x134 Twin Frame!
                    tt["m_Sprite"] = {"m_FileID": mainui_fid, "m_PathID": SP_PID_PLAYER_TWIN}
                    tt["m_Type"] = 0  # Simple
                    tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0}
                    o.save_typetree(tt)
                elif gp == str_bg_gpid and "m_Sprite" in tt:
                    # Make `group_str`'s duplicate black pill transparent so the unified twin frame shines!
                    tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 0.0}
                    o.save_typetree(tt)
                elif gn in ("lab_hp_num", "lab_str_num") and "m_text" in tt:
                    # Bold, crisp 14.5pt font centered cleanly over each outer rail zone (HP & Stamina labels hidden!)
                    tt["m_fontSize"] = 14.5
                    if "m_fontSizeBase" in tt:
                        tt["m_fontSizeBase"] = 14.5
                    tt["m_fontStyle"] = 1  # Bold
                    if "m_HorizontalAlignment" in tt:
                        tt["m_HorizontalAlignment"] = 2  # Center horizontally
                    if gn == "lab_hp_num":
                        tt["m_fontColor"] = {"r": 0.90, "g": 1.0, "b": 0.96, "a": 1.0}
                    elif gn == "lab_str_num":
                        tt["m_fontColor"] = {"r": 1.0, "g": 0.93, "b": 0.72, "a": 1.0}
                    o.save_typetree(tt)
            elif o.type.name == "RectTransform":
                tt = o.read_typetree()
                gp = tt["m_GameObject"]["m_PathID"]
                gn = go_b.get(gp, "")
                changed = False

                if sk["skin_player_twin_bar"]:
                    if gp == blood_bg_gpid:
                        # Group centers: group_blood=(-130,-150), group_str=(+129,-150) -> midpoint is x=+129.5 relative to group_blood!
                        # Twin frame (996x238 -> scaled to 570x136):
                        #   Left track spans x=[64..496] (width 433/996 = 43.47% -> 247.8px, matches group_blood 250px!)
                        #   Right track spans x=[528..960] (width 433/996 -> 247.8px, matches group_str 250px!)
                        #   Track vertical center in cropped 996x238 is at y=141.5/238 = 59.45% from top => frame shifted UP by +12.8px!
                        tt["m_AnchorMin"] = {"x": 0.5, "y": 0.5}
                        tt["m_AnchorMax"] = {"x": 0.5, "y": 0.5}
                        tt["m_Pivot"] = {"x": 0.5, "y": 0.5}
                        tt["m_SizeDelta"] = {"x": 570.0, "y": 136.0}
                        tt["m_AnchoredPosition"] = {"x": 129.5, "y": 12.8}
                        changed = True
                    elif gn == "group_blood":
                        # Slightly thicker inner bar height (14px) to fill the gorgeous glass trough cleanly
                        tt["m_SizeDelta"]["y"] = 14.0
                        changed = True
                    elif gn == "group_str":
                        tt["m_SizeDelta"]["y"] = 14.0
                        changed = True
                    elif gn == "bloodbg":
                        tt["m_SizeDelta"] = {"x": -10.0, "y": -2.0}
                        changed = True
                    elif gn in ("node_slider_top_blood", "node_slider_big_blood", "node_slider_little_blood", "node_slider_add_blood", "node_slider_shield_max"):
                        tt["m_SizeDelta"]["y"] = 11.0
                        changed = True
                    elif gn == "node_slider_str_blood":
                        tt["m_SizeDelta"] = {"x": -10.0, "y": 11.0}
                        changed = True
                    elif gn in ("node_hp", "node_str"):
                        # Lift live HP/Stamina numbers cleanly above the flat outer rail (top is +16.9px)
                        tt["m_AnchoredPosition"]["y"] = 25.0
                        changed = True
                    elif gn in ("lab_hp", "lab_str"):
                        # Hide static "HP" and "Stamina" text labels cleanly via scale=0 (Lua-safe!)
                        _zero_scale_rt(tt)
                        changed = True
                    elif gn == "lab_hp_num":
                        # Center numeric HP value over the clear left outer half (world x = -185, well clear of center wings!)
                        tt["m_AnchorMin"] = {"x": 0.5, "y": 0.5}
                        tt["m_AnchorMax"] = {"x": 0.5, "y": 0.5}
                        tt["m_Pivot"] = {"x": 0.5, "y": 0.5}
                        tt["m_SizeDelta"] = {"x": 160.0, "y": 24.0}
                        tt["m_AnchoredPosition"] = {"x": -55.0, "y": 0.0}
                        changed = True
                    elif gn == "lab_str_num":
                        # Center numeric Stamina value over the clear right outer half (world x = +184, symmetric with HP!)
                        tt["m_AnchorMin"] = {"x": 0.5, "y": 0.5}
                        tt["m_AnchorMax"] = {"x": 0.5, "y": 0.5}
                        tt["m_Pivot"] = {"x": 0.5, "y": 0.5}
                        tt["m_SizeDelta"] = {"x": 160.0, "y": 24.0}
                        tt["m_AnchoredPosition"] = {"x": 55.0, "y": 0.0}
                        changed = True

                if ht["hide_uid_network"] and gn in ("lab_uid", "node_experience", "lab_lv", "node_lv_max"):
                    _zero_scale_rt(tt)
                    changed = True

                if ht["hide_consumables"] and gn == "takemedicine_sub":
                    _zero_scale_rt(tt)
                    changed = True

                if changed:
                    o.save_typetree(tt)

        _patch_bundle_path(game_root, BH_BATTLE_HUD_PC).write_bytes(env_b.file.save(packer="lz4"))
        patched_bundles.append(BH_BATTLE_HUD_PC)
    else:
        _restore_single_bundle(game_root, BH_BATTLE_HUD_PC)

    # ------------------------------------------------------------------
    # 4. Patch Frost Mage Class Gauge (`1882047798.bundle` — `main_snow_tpl`)
    # ------------------------------------------------------------------
    if sk["skin_frost_gauge"]:
        _emit(progress_cb, "Patching Frost Mage Celestial Gauge & Crystal Pips (1882047798.bundle)...")
        bak_sn = _ensure_ui_backup(game_root, BH_FROST_GAUGE_TPL)
        env_sn = UnityPy.load(bak_sn.read_bytes())
        mainui_fid = _find_external_file_id(env_sn, MAINUI_CAB) or 8
        go_sn = {o.path_id: o.read_typetree().get("m_Name", "") for o in env_sn.objects if o.type.name == "GameObject"}

        for o in env_sn.objects:
            if o.type.name == "MonoBehaviour":
                try:
                    tt = o.read_typetree()
                except Exception:
                    continue
                gn = go_sn.get(tt.get("m_GameObject", {}).get("m_PathID"), "")
                if "m_Sprite" not in tt:
                    continue
                if gn == "img_snow_bottom":
                    tt["m_Sprite"] = {"m_FileID": mainui_fid, "m_PathID": SP_PID_FROST_BAR_OFF}
                    tt["m_Type"] = 0
                    o.save_typetree(tt)
                elif gn == "img_snow_bottom_on":
                    tt["m_Sprite"] = {"m_FileID": mainui_fid, "m_PathID": SP_PID_FROST_BAR_ON}
                    tt["m_Type"] = 3  # Filled horizontal (preserves animated frost charge glow!)
                    o.save_typetree(tt)
                elif gn == "img_snow_on":
                    # Our custom PNG already includes a razor-sharp snowflake medallion on the right!
                    tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 0.0}
                    o.save_typetree(tt)
                elif gn == "img_snow_bg":
                    # Transparent trough bg so the ornate dark-teal glass trough of our PNG shows!
                    tt["m_Color"] = {"r": 0.0, "g": 0.0, "b": 0.0, "a": 0.0}
                    o.save_typetree(tt)
                elif gn == "img_off":
                    tt["m_Sprite"] = {"m_FileID": mainui_fid, "m_PathID": SP_PID_FROST_PIP_OFF}
                    tt["m_Type"] = 0
                    o.save_typetree(tt)
                elif gn == "img_on":
                    tt["m_Sprite"] = {"m_FileID": mainui_fid, "m_PathID": SP_PID_FROST_PIP_ON}
                    tt["m_Type"] = 3
                    o.save_typetree(tt)
            elif o.type.name == "RectTransform":
                tt = o.read_typetree()
                gn = go_sn.get(tt["m_GameObject"]["m_PathID"], "")
                if gn in ("img_snow_bottom", "img_snow_bottom_on"):
                    # Keep native 238x52 width scaled slightly taller (256x60) to show crisp gold/snowflake wings
                    tt["m_SizeDelta"] = {"x": 256.0, "y": 60.0}
                    tt["m_AnchoredPosition"] = {"x": 0.0, "y": 2.0}
                    o.save_typetree(tt)
                elif gn == "line_root":
                    # Align live frost fill track inside the dark teal bar channel (left of snowflake medallion)
                    tt["m_SizeDelta"] = {"x": 182.0, "y": 11.0}
                    tt["m_AnchoredPosition"] = {"x": -18.0, "y": 0.0}
                    o.save_typetree(tt)
                elif gn in ("img_snow_bar", "img_snow_bg"):
                    tt["m_SizeDelta"] = {"x": 182.0, "y": 9.0}
                    o.save_typetree(tt)
                elif gn in ("img_off", "img_on"):
                    # Preserve 64:76 diamond crystal aspect ratio cleanly inside the 26x26 bean slots!
                    tt["m_SizeDelta"] = {"x": 26.0, "y": 31.0}
                    o.save_typetree(tt)
                elif gn == "dot":
                    # Slight vertical spacing so diamond tips never kiss the frost gauge frame
                    tt["m_AnchoredPosition"]["y"] = -4.0
                    o.save_typetree(tt)

        _patch_bundle_path(game_root, BH_FROST_GAUGE_TPL).write_bytes(env_sn.file.save(packer="lz4"))
        patched_bundles.append(BH_FROST_GAUGE_TPL)

        # 4b. Patch Universal Class Resource Gauge Frames & Crystal Pips across `battle_res_bean`
        #     + ALL 8 remaining class resource templates (Stormblade, Heavy Guardian, Wind Knight,
        #     Beat Performer, Shield Knight, Marksman, Soul Musician/Axe, Verdant Oracle)!
        #     Applies BOTH the custom resource gauge frame (`SP_PID_FROST_BAR_OFF` / `_ON`) AND
        #     the custom crystal pips (`SP_PID_FROST_PIP_OFF` / `_ON`) with per-class trough alignment.
        _CLASS_GAUGE_SPECS = {
            3488183849: {  # Stormblade (main_thunder_tpl)
                "bottom_off": ("img_thunder_bottom",),
                "bottom_on": ("img_thunder_bottom_on",),
                "bg_hide": ("img_thunder_bg",),
                "bar_names": ("img_thunder_bar", "img_thunder_bg"),
                "frame_sz": (256.0, 60.0), "frame_pos": (0.0, 2.0),
                "line_sz": (182.0, 11.0), "line_pos": (-18.0, 0.0),
                "bar_sz": (182.0, 9.0),
            },
            71941758: {  # Heavy Guardian (main_rock_tpl)
                "bottom_off": ("img_rock_bottom",),
                "bottom_on": ("img_rock_bottom_on",),
                "bg_hide": ("img_rock_bg",),
                "bar_names": ("img_rock_bar", "img_rock_bg"),
                "frame_sz": (256.0, 60.0), "frame_pos": (0.0, 2.0),
                "line_sz": (182.0, 11.0), "line_pos": (-18.0, 0.0),
                "bar_sz": (182.0, 9.0),
            },
            3657993714: {  # Wind Knight (main_lance_tpl)
                "bottom_off": ("img_lance_bottom",),
                "bottom_on": ("img_lance_bottom_on",),
                "bg_hide": ("img_lance_bg",),
                "bar_names": ("img_lance_bar", "img_lance_bg"),
                "frame_sz": (256.0, 60.0), "frame_pos": (0.0, 2.0),
                "line_sz": (182.0, 11.0), "line_pos": (-18.0, 0.0),
                "bar_sz": (182.0, 9.0),
            },
            2711737403: {  # Beat Performer (main_guitar_tpl)
                "bottom_off": ("img_guitar_bottom",),
                "bottom_on": ("img_guitar_bottom_on",),
                "bg_hide": (),
                "bar_names": (),
                "frame_sz": (256.0, 60.0), "frame_pos": (0.0, 2.0),
                "line_sz": (182.0, 14.0), "line_pos": (-18.0, 0.0),
                "bar_sz": None,
            },
            3900600446: {  # Shield Knight (main_sword_tpl)
                "bottom_off": ("img_sword_bottom",),
                "bottom_on": ("img_sword_bottom_on",),
                "bg_hide": ("img_sword_bg",),
                "bar_names": ("img_sword_bar", "img_sword_bg"),
                "frame_sz": (256.0, 60.0), "frame_pos": (0.0, 2.0),
                "line_sz": (182.0, 11.0), "line_pos": (-18.0, 0.0),
                "bar_sz": (182.0, 9.0),
            },
            4024400019: {  # Marksman (main_shooter_tpl)
                "bottom_off": ("img_shooter_bottom_nor_off", "img_shooter_bottom_bd_off"),
                "bottom_on": ("img_shooter_bottom_nor_on", "img_shooter_bottom_bd_on"),
                "bg_hide": ("img_shooter_bg",),
                "bar_names": ("img_shooter_bar", "img_shooter_bg"),
                "frame_sz": (256.0, 60.0), "frame_pos": (0.0, 2.0),
                "line_sz": (182.0, 10.0), "line_pos": (-18.0, 0.0),
                "bar_sz": (182.0, 8.0),
            },
            817483469: {  # Axe / Berserker (main_axe_tpl)
                "bottom_off": ("img_axe_bottom",),
                "bottom_on": ("img_axe_bottom_on",),
                "bg_hide": ("img_axe_bg",),
                "bar_names": ("img_axe_bar", "img_axe_bg"),
                "frame_sz": (256.0, 60.0), "frame_pos": (0.0, 2.0),
                "line_sz": (182.0, 11.0), "line_pos": (-18.0, 0.0),
                "bar_sz": (182.0, 9.0),
                "bar_pos": (0.0, 0.0),
            },
            985306492: {  # Verdant Oracle (main_milk_tpl)
                "bottom_off": ("img_milk_bottom",),
                "bottom_on": ("img_milk_bottom_on",),
                "bg_hide": ("img_milk_bg",),
                "bar_names": ("img_milk_bar", "img_milk_bg"),
                "frame_sz": (256.0, 60.0), "frame_pos": (0.0, 2.0),
                "line_sz": (182.0, 11.0), "line_pos": (-18.0, 0.0),
                "bar_sz": (182.0, 9.0),
            },
        }
        _emit(progress_cb, "Patching Custom Class Resource Gauge & Pips across all 9 classes (10 bundles)...")
        for bh_res in (BH_RES_BEAN_PREFAB, *BH_CLASS_RES_TPLS):
            bak_r = _ensure_ui_backup(game_root, bh_res)
            env_r = UnityPy.load(bak_r.read_bytes())
            res_mainui_fid = _ensure_external_file_id(env_r, MAINUI_CAB)
            go_r = {o.path_id: o.read_typetree().get("m_Name", "") for o in env_r.objects if o.type.name == "GameObject"}
            gspec = _CLASS_GAUGE_SPECS.get(bh_res)
            for o in env_r.objects:
                if o.type.name == "MonoBehaviour":
                    try:
                        tt = o.read_typetree()
                    except Exception:
                        continue
                    if "m_Sprite" not in tt:
                        continue
                    gn = go_r.get(tt.get("m_GameObject", {}).get("m_PathID"), "")
                    if gn == "img_off":
                        tt["m_Sprite"] = {"m_FileID": res_mainui_fid, "m_PathID": SP_PID_FROST_PIP_OFF}
                        tt["m_Type"] = 0
                        tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0}
                        o.save_typetree(tt)
                    elif gn == "img_on":
                        tt["m_Sprite"] = {"m_FileID": res_mainui_fid, "m_PathID": SP_PID_FROST_PIP_ON}
                        tt["m_Type"] = 3  # Filled vertical (preserves live partial/charge fill animation!)
                        tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0}
                        o.save_typetree(tt)
                    elif gn == "img_mask":
                        # Use the matching diamond crystal silhouette so the dark cooldown/dim mask fits cleanly!
                        tt["m_Sprite"] = {"m_FileID": res_mainui_fid, "m_PathID": SP_PID_FROST_PIP_OFF}
                        o.save_typetree(tt)
                    elif gspec and gn in gspec["bottom_off"]:
                        tt["m_Sprite"] = {"m_FileID": res_mainui_fid, "m_PathID": SP_PID_FROST_BAR_OFF}
                        tt["m_Type"] = 0
                        tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0}
                        o.save_typetree(tt)
                    elif gspec and gn in gspec["bottom_on"]:
                        tt["m_Sprite"] = {"m_FileID": res_mainui_fid, "m_PathID": SP_PID_FROST_BAR_ON}
                        if "m_Type" in tt and tt["m_Type"] is not None:
                            tt["m_Type"] = 3
                        tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0}
                        o.save_typetree(tt)
                    elif gspec and gn in gspec["bg_hide"]:
                        tt["m_Color"] = {"r": 0.0, "g": 0.0, "b": 0.0, "a": 0.0}
                        o.save_typetree(tt)
                elif o.type.name == "RectTransform":
                    tt = o.read_typetree()
                    gn = go_r.get(tt["m_GameObject"]["m_PathID"], "")
                    if gn in ("img_off", "img_on", "img_mask"):
                        # Preserve the 64:76 diamond crystal aspect ratio inside both 20px and 26px bean slots!
                        cur_w = float(tt["m_SizeDelta"].get("x", 26.0))
                        if cur_w <= 22.0:
                            tt["m_SizeDelta"] = {"x": 22.0, "y": 26.0}
                        else:
                            tt["m_SizeDelta"] = {"x": 28.0, "y": 33.0}
                        o.save_typetree(tt)
                    elif gspec and (gn in gspec["bottom_off"] or gn in gspec["bottom_on"]):
                        tt["m_SizeDelta"] = {"x": gspec["frame_sz"][0], "y": gspec["frame_sz"][1]}
                        tt["m_AnchoredPosition"] = {"x": gspec["frame_pos"][0], "y": gspec["frame_pos"][1]}
                        o.save_typetree(tt)
                    elif gspec and gn == "line_root":
                        tt["m_SizeDelta"] = {"x": gspec["line_sz"][0], "y": gspec["line_sz"][1]}
                        tt["m_AnchoredPosition"] = {"x": gspec["line_pos"][0], "y": gspec["line_pos"][1]}
                        o.save_typetree(tt)
                    elif gspec and gspec["bar_sz"] and gn in gspec["bar_names"]:
                        tt["m_SizeDelta"] = {"x": gspec["bar_sz"][0], "y": gspec["bar_sz"][1]}
                        if "bar_pos" in gspec:
                            tt["m_AnchoredPosition"] = {"x": gspec["bar_pos"][0], "y": gspec["bar_pos"][1]}
                        o.save_typetree(tt)
                    elif gspec and gn == "dot":
                        tt["m_AnchoredPosition"]["y"] = -4.0
                        o.save_typetree(tt)
            _patch_bundle_path(game_root, bh_res).write_bytes(env_r.file.save(packer="lz4"))
            patched_bundles.append(bh_res)
    else:
        _restore_single_bundle(game_root, BH_FROST_GAUGE_TPL)
        for bh_res in (BH_RES_BEAN_PREFAB, *BH_CLASS_RES_TPLS):
            _restore_single_bundle(game_root, bh_res)

    # ------------------------------------------------------------------
    # 5. Patch Minimap Compass Ring (`3801565776.bundle` — `main_minimap_sub_pc`)
    # ------------------------------------------------------------------
    if sk["skin_minimap_ring"]:
        _emit(progress_cb, "Aligning Celestial Minimap Compass Ring (3801565776.bundle)...")
        bak_mm = _ensure_ui_backup(game_root, BH_MINIMAP_PC)
        env_mm = UnityPy.load(bak_mm.read_bytes())
        go_mm = {o.path_id: o.read_typetree().get("m_Name", "") for o in env_mm.objects if o.type.name == "GameObject"}

        for o in env_mm.objects:
            if o.type.name == "RectTransform":
                tt = o.read_typetree()
                gn = go_mm.get(tt["m_GameObject"]["m_PathID"], "")
                if gn == "img_frame":
                    # Inner hole of our 1024x1024 minimap PNG is 677px wide (66.1% of canvas) and 600px tall.
                    # PC `mask` is 168x168 -> scaling `img_frame` to 244x244 makes the inner ring wrap 162..168px tightly!
                    cur_w = float(tt["m_SizeDelta"].get("x", 188.0))
                    if cur_w <= 200.0:
                        tt["m_SizeDelta"] = {"x": 244.0, "y": 244.0}
                    else:
                        tt["m_SizeDelta"] = {"x": 310.0, "y": 310.0}
                    o.save_typetree(tt)
                elif gn == "group_minimap":
                    # Shift slightly inward from the top-left corner so the winged crest never clips off-screen!
                    cur_x = float(tt["m_AnchoredPosition"].get("x", 48.2))
                    cur_y = float(tt["m_AnchoredPosition"].get("y", -30.2))
                    if cur_x < 52.0:
                        tt["m_AnchoredPosition"] = {"x": cur_x + 12.0, "y": cur_y - 12.0}
                    o.save_typetree(tt)

        _patch_bundle_path(game_root, BH_MINIMAP_PC).write_bytes(env_mm.file.save(packer="lz4"))
        patched_bundles.append(BH_MINIMAP_PC)
    else:
        _restore_single_bundle(game_root, BH_MINIMAP_PC)

    # ------------------------------------------------------------------
    # 6. Patch Skill & Ultimate Rings (`459198435.bundle` — `controller_skill_new_tpl_pc`)
    # ------------------------------------------------------------------
    if sk["skin_skill_rings"]:
        _emit(progress_cb, "Patching Celestial Skill & Ultimate Slot Rings (459198435.bundle)...")
        bak_sk = _ensure_ui_backup(game_root, BH_SKILL_BTN_PC)
        env_sk = UnityPy.load(bak_sk.read_bytes())
        mainui_fid = _find_external_file_id(env_sk, MAINUI_CAB) or 4
        go_sk = {o.path_id: o.read_typetree().get("m_Name", "") for o in env_sk.objects if o.type.name == "GameObject"}

        for o in env_sk.objects:
            if o.type.name == "MonoBehaviour":
                try:
                    tt = o.read_typetree()
                except Exception:
                    continue
                gn = go_sk.get(tt.get("m_GameObject", {}).get("m_PathID"), "")
                if "m_Sprite" not in tt:
                    continue
                if gn in ("img_bg_common_skill", "img_bg_resonance_skill"):
                    tt["m_Sprite"] = {"m_FileID": mainui_fid, "m_PathID": SP_PID_SKILL_RING}
                    tt["m_Type"] = 0
                    tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0}
                    o.save_typetree(tt)
                elif gn == "img_bg_ultimate_skill":
                    tt["m_Sprite"] = {"m_FileID": mainui_fid, "m_PathID": SP_PID_ULT_RING}
                    tt["m_Type"] = 0
                    tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0}
                    o.save_typetree(tt)
            elif o.type.name == "RectTransform":
                tt = o.read_typetree()
                gn = go_sk.get(tt["m_GameObject"]["m_PathID"], "")
                if gn in ("img_bg_common_skill", "img_bg_resonance_skill"):
                    # Large PC slot icon is 52x52 at y=+6.5; small PC slot icon is 36x36 at y=+10.0!
                    # Skill ring inner hole is ~78% of sprite width -> 72x79 around large 52px icon, 52x57 around small 36px icon!
                    cur_w = float(tt["m_SizeDelta"].get("x", 72.0))
                    if cur_w >= 60.0:
                        tt["m_SizeDelta"] = {"x": 74.0, "y": 82.0}
                        tt["m_AnchoredPosition"] = {"x": 0.5, "y": 7.5}
                    else:
                        tt["m_SizeDelta"] = {"x": 54.0, "y": 60.0}
                        tt["m_AnchoredPosition"] = {"x": 0.0, "y": 11.0}
                    o.save_typetree(tt)
                elif gn == "img_bg_ultimate_skill":
                    # Ultimate ring has ornate top sun crown & bottom wings -> slightly larger framing around icon!
                    cur_w = float(tt["m_SizeDelta"].get("x", 72.0))
                    if cur_w >= 60.0:
                        tt["m_SizeDelta"] = {"x": 86.0, "y": 86.0}
                        tt["m_AnchoredPosition"] = {"x": 0.5, "y": 6.5}
                    else:
                        tt["m_SizeDelta"] = {"x": 64.0, "y": 64.0}
                        tt["m_AnchoredPosition"] = {"x": 0.0, "y": 10.0}
                    o.save_typetree(tt)

        _patch_bundle_path(game_root, BH_SKILL_BTN_PC).write_bytes(env_sk.file.save(packer="lz4"))
        patched_bundles.append(BH_SKILL_BTN_PC)

        # 6b. Patch Celestial 4-Petal Role Ability Wheel (Fold & Expand PC prefabs + standalone templates!)
        #     - `2170171779`: battle_main_node_window_skill_drawer_fold_pc
        #     - `75025314`:   controller_skill_drawer_fold_tpl_pc
        #     - `795293502`:  battle_main_node_window_skill_drawer_expand_pc
        #     - `1255922397`: controller_skill_drawer_expand_tpl_pc
        #     - `4072047961`: controller_expand_skill_tpl_pc
        if "wheel_petal_normal" in assets and "wheel_petal_select" in assets:
            _emit(progress_cb, "Patching Celestial 4-Petal Role Ability Wheel (5 drawer bundles)...")

            def _patch_drawer_bundle(bh_drw: int, is_expand: bool) -> None:
                bak_d = _ensure_ui_backup(game_root, bh_drw)
                env_d = UnityPy.load(bak_d.read_bytes())
                drw_mainui_fid = _ensure_external_file_id(env_d, MAINUI_CAB)
                go_d = {o.path_id: o.read_typetree().get("m_Name", "") for o in env_d.objects if o.type.name == "GameObject"}
                rt_d = {o.path_id: o.read_typetree() for o in env_d.objects if o.type.name == "RectTransform"}
                rt_by_go_d = {t["m_GameObject"]["m_PathID"]: t for t in rt_d.values()}

                def _drawer_dir(gp: int) -> str:
                    cur = rt_by_go_d.get(gp)
                    seen = set()
                    while cur:
                        cgp = cur["m_GameObject"]["m_PathID"]
                        if cgp in seen:
                            break
                        seen.add(cgp)
                        nm = go_d.get(cgp, "")
                        if nm in ("node_drawer_top", "node_drawer_bottom", "node_drawer_left", "node_drawer_right"):
                            return nm
                        cur = rt_d.get(cur.get("m_Father", {}).get("m_PathID", 0))
                    return "node_drawer_top"

                # Scale parameters tuned to exact vertex/icon ratios of our 196x164 petals:
                #   Fold   (s = 0.54): petal = 105.8 x 88.6, d_petal = 38.9, d_icon = 35.9, icon = 38.0
                #   Expand (s = 0.94): petal = 184.2 x 154.2, d_petal = 67.7, d_icon = 62.5, icon = 66.0
                s_val = 0.94 if is_expand else 0.54
                pw = round(196.0 * s_val, 1)
                ph = round(164.0 * s_val, 1)
                d_petal = round(72.0 * s_val, 1)
                d_icon = round(66.5 * s_val, 1)
                icon_sz = 66.0 if is_expand else 38.0
                badge_sz = 20.0 if is_expand else 13.0
                badge_font = 13.0 if is_expand else 10.5
                half_parent = 114.0 if is_expand else 59.0
                # Distance from each edge-anchored node_drawer_* to parent edge:
                edge_in = round(half_parent - d_petal, 1)
                # Offset of icon center relative to petal center (petal is slightly further out than icon circle):
                icon_delta = round(d_icon - d_petal, 1)

                for o in env_d.objects:
                    if o.type.name == "MonoBehaviour":
                        try:
                            tt = o.read_typetree()
                        except Exception:
                            continue
                        gn = go_d.get(tt.get("m_GameObject", {}).get("m_PathID"), "")
                        if "m_Sprite" in tt:
                            if gn == "img_bg_common_skill":
                                tt["m_Sprite"] = {"m_FileID": drw_mainui_fid, "m_PathID": SP_PID_WHEEL_PETAL_NORMAL}
                                tt["m_Type"] = 0
                                tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0}
                                o.save_typetree(tt)
                            elif gn == "img_bg_common_skill_select":
                                tt["m_Sprite"] = {"m_FileID": drw_mainui_fid, "m_PathID": SP_PID_WHEEL_PETAL_SELECT}
                                tt["m_Type"] = 0
                                tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0}
                                o.save_typetree(tt)
                            elif gn == "node_skill_extra_info_up_pos" and "wheel_charge_badge" in assets:
                                tt["m_Sprite"] = {"m_FileID": drw_mainui_fid, "m_PathID": SP_PID_WHEEL_BADGE}
                                tt["m_Type"] = 0
                                tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0}
                                o.save_typetree(tt)
                        elif gn == "lab_num" and "m_fontColor" in tt:
                            # Crisp white/ivory charge number on our dark-teal + gold circular badge!
                            tt["m_fontColor"] = {"r": 0.96, "g": 0.98, "b": 1.0, "a": 1.0}
                            tt["m_fontStyle"] = 1  # Bold
                            tt["m_fontSize"] = badge_font
                            if "m_fontSizeBase" in tt:
                                tt["m_fontSizeBase"] = badge_font
                            o.save_typetree(tt)
                    elif o.type.name == "RectTransform":
                        tt = o.read_typetree()
                        gp = tt["m_GameObject"]["m_PathID"]
                        gn = go_d.get(gp, "")
                        changed = False

                        if gn == "node_drawer_top":
                            tt["m_AnchoredPosition"] = {"x": 0.0, "y": -edge_in}
                            changed = True
                        elif gn == "node_drawer_bottom":
                            tt["m_AnchoredPosition"] = {"x": 0.0, "y": edge_in}
                            changed = True
                        elif gn == "node_drawer_left":
                            tt["m_AnchoredPosition"] = {"x": edge_in, "y": 0.0}
                            changed = True
                        elif gn == "node_drawer_right":
                            tt["m_AnchoredPosition"] = {"x": -edge_in, "y": 0.0}
                            changed = True
                        elif gn in ("img_bg_common_skill", "img_bg_common_skill_select"):
                            # Center-anchored exact 196:164 petal so all 4 rotations (0°, 90°, 180°, -90°)
                            # fuse into a watertight Celestial 4-petal compass wheel with zero stretch!
                            tt["m_AnchorMin"] = {"x": 0.5, "y": 0.5}
                            tt["m_AnchorMax"] = {"x": 0.5, "y": 0.5}
                            tt["m_Pivot"] = {"x": 0.5, "y": 0.5}
                            tt["m_AnchoredPosition"] = {"x": 0.0, "y": 0.0}
                            tt["m_SizeDelta"] = {"x": pw, "y": ph}
                            changed = True
                        elif gn == "node_Item":
                            dd = _drawer_dir(gp)
                            tt["m_AnchorMin"] = {"x": 0.5, "y": 0.5}
                            tt["m_AnchorMax"] = {"x": 0.5, "y": 0.5}
                            tt["m_Pivot"] = {"x": 0.5, "y": 0.5}
                            tt["m_SizeDelta"] = {"x": icon_sz, "y": icon_sz}
                            if dd == "node_drawer_top":
                                tt["m_AnchoredPosition"] = {"x": 0.0, "y": icon_delta}
                            elif dd == "node_drawer_bottom":
                                tt["m_AnchoredPosition"] = {"x": 0.0, "y": -icon_delta}
                            elif dd == "node_drawer_left":
                                tt["m_AnchoredPosition"] = {"x": -icon_delta, "y": 0.0}
                            elif dd == "node_drawer_right":
                                tt["m_AnchoredPosition"] = {"x": icon_delta, "y": 0.0}
                            changed = True
                        elif gn == "img_skill_icon":
                            tt["m_SizeDelta"] = {"x": icon_sz, "y": icon_sz}
                            changed = True
                        elif gn == "node_skill_extra_info":
                            tt["m_AnchoredPosition"] = {"x": 0.0, "y": 4.0 if not is_expand else 7.0}
                            changed = True
                        elif gn == "node_skill_extra_info_up_pos":
                            tt["m_SizeDelta"] = {"x": badge_sz, "y": badge_sz}
                            changed = True

                        if changed:
                            o.save_typetree(tt)

                _patch_bundle_path(game_root, bh_drw).write_bytes(env_d.file.save(packer="lz4"))
                patched_bundles.append(bh_drw)

            for bh_f in (BH_SKILL_DRAWER_FOLD_PC, BH_SKILL_DRAWER_FOLD_TPL_PC):
                _patch_drawer_bundle(bh_f, is_expand=False)
            for bh_e in (BH_SKILL_DRAWER_EXPAND_PC, BH_SKILL_DRAWER_EXPAND_TPL_PC, BH_SKILL_DRAWER_EXPAND_WRAP_PC):
                _patch_drawer_bundle(bh_e, is_expand=True)
    else:
        _restore_single_bundle(game_root, BH_SKILL_BTN_PC)
        for bh_d in (
            BH_SKILL_DRAWER_FOLD_PC,
            BH_SKILL_DRAWER_FOLD_TPL_PC,
            BH_SKILL_DRAWER_EXPAND_PC,
            BH_SKILL_DRAWER_EXPAND_TPL_PC,
            BH_SKILL_DRAWER_EXPAND_WRAP_PC,
        ):
            _restore_single_bundle(game_root, bh_d)

    # ------------------------------------------------------------------
    # 7. Patch Consumable / Quick-Item Square Frames (`1110101881` + `3664090449`)
    # ------------------------------------------------------------------
    if sk["skin_consumable_frames"] and "item_square" in assets:
        _emit(progress_cb, "Patching Celestial Quick-Item / Consumable Frames (1110101881 & 3664090449)...")
        bak_med = _ensure_ui_backup(game_root, BH_MEDICINE_ITEM_PC)
        env_med = UnityPy.load(bak_med.read_bytes())
        mainui_fid = _find_external_file_id(env_med, MAINUI_CAB) or 7
        go_med = {o.path_id: o.read_typetree().get("m_Name", "") for o in env_med.objects if o.type.name == "GameObject"}

        for o in env_med.objects:
            if o.type.name == "MonoBehaviour":
                try:
                    tt = o.read_typetree()
                except Exception:
                    continue
                gn = go_med.get(tt.get("m_GameObject", {}).get("m_PathID"), "")
                if gn == "img_item_bg" and "m_Sprite" in tt:
                    tt["m_Sprite"] = {"m_FileID": mainui_fid, "m_PathID": SP_PID_ITEM_SQUARE}
                    tt["m_Type"] = 0
                    tt["m_Color"] = {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0}
                    o.save_typetree(tt)
            elif o.type.name == "RectTransform":
                tt = o.read_typetree()
                gn = go_med.get(tt["m_GameObject"]["m_PathID"], "")
                if gn == "img_item_bg":
                    # Wrap the 52x52 icon cleanly inside the square gold/teal bezel (66x74)!
                    tt["m_SizeDelta"] = {"x": 66.0, "y": 74.0}
                    tt["m_AnchoredPosition"] = {"x": 0.0, "y": 2.0}
                    o.save_typetree(tt)
        _patch_bundle_path(game_root, BH_MEDICINE_ITEM_PC).write_bytes(env_med.file.save(packer="lz4"))
        patched_bundles.append(BH_MEDICINE_ITEM_PC)

        # Also skin `item_aquare_bottom_empty` in `ui/atlas/item_prop` (used by quick-item drawer slots!)
        bak_ip = _ensure_ui_backup(game_root, BH_ITEM_PROP_ATLAS)
        env_ip = UnityPy.load(bak_ip.read_bytes())
        tex_ip = next(o for o in env_ip.objects if o.type.name == "Texture2D")
        sa_ip = next(o for o in env_ip.objects if o.type.name == "SpriteAtlas").read_typetree()
        td_ip = tex_ip.read()
        im_ip = td_ip.image.convert("RGBA").copy()
        it_im = Image.open(assets["item_square"]).convert("RGBA")
        for o in env_ip.objects:
            if o.type.name == "Sprite":
                tt = o.read_typetree()
                if tt.get("m_Name") == "item_aquare_bottom_empty":
                    rk = tt["m_RenderDataKey"]
                    for k, v in sa_ip["m_RenderDataMap"]:
                        if k == rk:
                            tr = v["textureRect"]
                            _paste_unity_rect(
                                im_ip, it_im,
                                int(round(tr["x"])), int(round(tr["y"])),
                                int(round(tr["width"])), int(round(tr["height"])),
                            )
                            break
        td_ip.set_image(im_ip, target_format=TextureFormat.DXT5, mipmap_count=1)
        td_ip.save()
        _patch_bundle_path(game_root, BH_ITEM_PROP_ATLAS).write_bytes(env_ip.file.save(packer="lz4"))
        patched_bundles.append(BH_ITEM_PROP_ATLAS)
    else:
        _restore_single_bundle(game_root, BH_MEDICINE_ITEM_PC)
        _restore_single_bundle(game_root, BH_ITEM_PROP_ATLAS)

    # ------------------------------------------------------------------
    # 8. Patch `ui/atlas/hud_base` (477143965.bundle) for Party/World HP & Shield bars
    # ------------------------------------------------------------------
    if sk["skin_party_bars"]:
        _emit(progress_cb, "Patching ui/atlas/hud_base (477143965.bundle) for Party/World HP & Shield bars...")
        bak_hb = _ensure_ui_backup(game_root, BH_HUD_BASE_ATLAS)
        env_hb = UnityPy.load(bak_hb.read_bytes())
        tex_hb = next(o for o in env_hb.objects if o.type.name == "Texture2D")
        sa_hb = next(o for o in env_hb.objects if o.type.name == "SpriteAtlas").read_typetree()
        td_hb = tex_hb.read()
        im_hb = td_hb.image.convert("RGBA").copy()

        hb_rects: Dict[str, Tuple[int, int, int, int]] = {}
        for o in env_hb.objects:
            if o.type.name == "Sprite":
                tt = o.read_typetree()
                rk = tt["m_RenderDataKey"]
                for k, v in sa_hb["m_RenderDataMap"]:
                    if k == rk:
                        tr = v["textureRect"]
                        hb_rects[tt["m_Name"]] = (
                            int(round(tr["x"])), int(round(tr["y"])),
                            int(round(tr["width"])), int(round(tr["height"])),
                        )
                        break

        party_teal = _make_glossy_fill(164, 6, (195, 252, 245), (68, 202, 194), (26, 118, 128), (240, 255, 252))
        shield_gold = _make_glossy_fill(120, 5, (255, 252, 232), (238, 212, 140), (168, 134, 66), (255, 255, 248))
        mob_crimson = _make_glossy_fill(120, 5, (255, 165, 145), (218, 36, 36), (118, 10, 16), (255, 215, 200))
        stagger_im = Image.open(assets["stagger_fill"]).convert("RGBA") if "stagger_fill" in assets else shield_gold
        for sp_name, src_im in (
            ("duiyoutopblood", party_teal),
            ("blood_shield", shield_gold),
            ("blood_guaiwupohuai", stagger_im),
            ("blood_shang", mob_crimson),
            ("partbloodxuetiao", mob_crimson),
        ):
            if sp_name in hb_rects:
                _paste_unity_rect(im_hb, src_im, *hb_rects[sp_name])
        if "duiyouxuetiaobg" in hb_rects:
            ux, uy, uw, uh = hb_rects["duiyouxuetiaobg"]
            _paste_unity_rect(im_hb, _make_gold_teal_bar_bg(uw, uh), ux, uy, uw, uh)

        td_hb.set_image(im_hb, target_format=TextureFormat.DXT5, mipmap_count=1)
        td_hb.save()
        _patch_bundle_path(game_root, BH_HUD_BASE_ATLAS).write_bytes(env_hb.file.save(packer="lz4"))
        patched_bundles.append(BH_HUD_BASE_ATLAS)
    else:
        _restore_single_bundle(game_root, BH_HUD_BASE_ATLAS)

    # ------------------------------------------------------------------
    # 9. Apply HUD Clutter Toggles (`820269171`, `621986331`, `1905847786`, `3775086157`)
    #    Uses safe RectTransform `m_LocalScale = (0, 0, 0)` so Lua never breaks!
    # ------------------------------------------------------------------
    main_hide_nodes = set()
    if ht["hide_quest_tracker"]:
        main_hide_nodes.update({"node_left_track", "node_track_sub", "node_track_title"})
    if ht["hide_zone_line"]:
        main_hide_nodes.update({"group_sceneline", "group_sceneline_recycle", "node_map_area_name"})
    if ht["hide_bottom_hotkeys"]:
        main_hide_nodes.update({"img_bottom", "node_shortcut_key"})
    if ht["hide_bottom_action_btns"]:
        main_hide_nodes.add("node_bottom_btns_sub")
    if ht["hide_uid_network"]:
        main_hide_nodes.add("node_bottom_ui_sub")
    if ht["hide_minimap"]:
        main_hide_nodes.add("group_minimap")
    if ht["hide_top_right_icons"]:
        main_hide_nodes.add("group_upper_right")

    if main_hide_nodes:
        _emit(progress_cb, f"Applying HUD Clutter Toggles in main_main_pc (820269171.bundle): {sorted(main_hide_nodes)}")
        bak_m = _ensure_ui_backup(game_root, BH_MAIN_HUD_PC)
        env_m = UnityPy.load(bak_m.read_bytes())
        go_m = {o.path_id: o.read_typetree().get("m_Name", "") for o in env_m.objects if o.type.name == "GameObject"}
        for o in env_m.objects:
            if o.type.name == "RectTransform":
                tt = o.read_typetree()
                gn = go_m.get(tt["m_GameObject"]["m_PathID"], "")
                if gn in main_hide_nodes:
                    _zero_scale_rt(tt)
                    o.save_typetree(tt)
        _patch_bundle_path(game_root, BH_MAIN_HUD_PC).write_bytes(env_m.file.save(packer="lz4"))
        patched_bundles.append(BH_MAIN_HUD_PC)
    else:
        _restore_single_bundle(game_root, BH_MAIN_HUD_PC)

    # Quest Tracker sub-prefab (`621986331`)
    if ht["hide_quest_tracker"]:
        bak_q = _ensure_ui_backup(game_root, BH_QUEST_TRACK_PC)
        env_q = UnityPy.load(bak_q.read_bytes())
        go_q = {o.path_id: o.read_typetree().get("m_Name", "") for o in env_q.objects if o.type.name == "GameObject"}
        for o in env_q.objects:
            if o.type.name == "RectTransform":
                tt = o.read_typetree()
                if go_q.get(tt["m_GameObject"]["m_PathID"]) in ("quest_track_sub", "quest_track_sub_pc"):
                    _zero_scale_rt(tt)
                    o.save_typetree(tt)
        _patch_bundle_path(game_root, BH_QUEST_TRACK_PC).write_bytes(env_q.file.save(packer="lz4"))
        patched_bundles.append(BH_QUEST_TRACK_PC)
    else:
        _restore_single_bundle(game_root, BH_QUEST_TRACK_PC)

    # Bottom hotkey strip (`1905847786`) — hide ONLY `main_key_bottom_tpl_pc` (leave `com_icon_key` skill keycaps intact!)
    if ht["hide_bottom_hotkeys"]:
        bak_k = _ensure_ui_backup(game_root, BH_KEY_BOTTOM_PC)
        env_k = UnityPy.load(bak_k.read_bytes())
        go_k = {o.path_id: o.read_typetree().get("m_Name", "") for o in env_k.objects if o.type.name == "GameObject"}
        for o in env_k.objects:
            if o.type.name == "RectTransform":
                tt = o.read_typetree()
                if go_k.get(tt["m_GameObject"]["m_PathID"]) == "main_key_bottom_tpl_pc":
                    _zero_scale_rt(tt)
                    o.save_typetree(tt)
        _patch_bundle_path(game_root, BH_KEY_BOTTOM_PC).write_bytes(env_k.file.save(packer="lz4"))
        patched_bundles.append(BH_KEY_BOTTOM_PC)
    else:
        _restore_single_bundle(game_root, BH_KEY_BOTTOM_PC)

    # Chat Box (`3775086157`)
    if ht["hide_chat"]:
        bak_c = _ensure_ui_backup(game_root, BH_CHAT_PC)
        env_c = UnityPy.load(bak_c.read_bytes())
        go_c = {o.path_id: o.read_typetree().get("m_Name", "") for o in env_c.objects if o.type.name == "GameObject"}
        for o in env_c.objects:
            if o.type.name == "RectTransform":
                tt = o.read_typetree()
                if go_c.get(tt["m_GameObject"]["m_PathID"]) == "main_chat_pc":
                    _zero_scale_rt(tt)
                    o.save_typetree(tt)
        _patch_bundle_path(game_root, BH_CHAT_PC).write_bytes(env_c.file.save(packer="lz4"))
        patched_bundles.append(BH_CHAT_PC)
    else:
        _restore_single_bundle(game_root, BH_CHAT_PC)

    active_skins = [k for k, v in sk.items() if v]
    active_hides = [k for k, v in ht.items() if v]
    state = {
        "active": bool(patched_bundles),
        "theme": f"Celestial Suite ({len(active_skins)} skins, {len(active_hides)} clutter hidden)",
        "skin_options": sk,
        "hide_toggles": ht,
        "patched_bundles": patched_bundles,
    }
    UI_STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
    UI_STATE_FILE.write_text(json.dumps(state, indent=2), encoding="utf-8")
    _emit(
        progress_cb,
        f"Celestial HUD Suite applied cleanly ({len(patched_bundles)} Patch bundles updated | "
        f"{len(active_skins)} skins active | {len(active_hides)} HUD clutter elements hidden)!",
    )
    return state


def restore_stock_hud(
    game_root: Path,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Restore ALL backed-up stock UI Patch bundles."""
    restored = 0
    for bh in ALL_MANAGED_BUNDLES:
        if _restore_single_bundle(game_root, bh):
            restored += 1
            _emit(progress_cb, f"  Restored stock {bh}.bundle")
    state = {
        "active": False,
        "theme": "Stock",
        "skin_options": dict(DEFAULT_SKIN_TOGGLES),
        "hide_toggles": dict(DEFAULT_HIDE_TOGGLES),
        "restored_count": restored,
    }
    UI_STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
    UI_STATE_FILE.write_text(json.dumps(state, indent=2), encoding="utf-8")
    _emit(progress_cb, f"Restored {restored} stock HUD bundles.")
    return state


def get_hud_skin_status() -> dict:
    if UI_STATE_FILE.is_file():
        try:
            return json.loads(UI_STATE_FILE.read_text(encoding="utf-8"))
        except Exception:
            pass
    return {
        "active": False,
        "theme": "Stock",
        "skin_options": dict(DEFAULT_SKIN_TOGGLES),
        "hide_toggles": dict(DEFAULT_HIDE_TOGGLES),
    }


if __name__ == "__main__":
    res = apply_celestial_hud_skin(
        core.DEFAULT_GAME_ROOT,
        skin_options=dict(DEFAULT_SKIN_TOGGLES),
        hide_toggles=dict(DEFAULT_HIDE_TOGGLES),
        progress_cb=print,
    )
    print("Done:", res)
