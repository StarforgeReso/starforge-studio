"""ReShade 6.8.0 (Full Add-on) + Multi-Pack Shader Sandbox Manager for BPSR StarForge Studio.

Installs ReShade 6.8.0 and 11 open-source shader packs (172 .fx shaders: iMMERSE/SOLARIS,
DH Raytracing & Anime, qUINT MXAO/SSR/Bloom, AstrayFX RadiantGI, OtisFX AdaptiveFog/DoF,
SweetFX, Prod80, Fubax, Glamarye, CShade, Crosire standard) cleanly into the BPSR game
directory with Unity's Reversed-Z + Upside-Down depth buffer pre-configured.

No custom presets are forced — users start with a clean canvas and press Home in-game
to mix and match shaders freely.
"""
from __future__ import annotations

import shutil
import sys
import zipfile
from pathlib import Path
from typing import Callable, Optional

BASE_DIR = Path(sys._MEIPASS) if getattr(sys, "frozen", False) else Path(__file__).resolve().parent
RESHADE_ASSET_DIR = BASE_DIR / "assets" / "reshade_suite"
RESHADE_DLL_SRC = RESHADE_ASSET_DIR / "ReShade64.dll"
SHADERS_BUNDLE_ZIP = RESHADE_ASSET_DIR / "reshade_shaders_bundle.zip"

PACK_LABELS = [
    "iMMERSE (SOLARIS / MXAO / Launchpad)",
    "DH Raytracing & Anime (DH_UBER_RT / DH_Anime)",
    "qUINT (MXAO+SSIL / SSR / Bloom / ADOF)",
    "AstrayFX (RadiantGI / BloomingHDR / Clarity)",
    "OtisFX (AdaptiveFog / CinematicDOF / DepthHaze)",
    "SweetFX (Vibrance / Curves / CAS / Tonemap)",
    "Prod80 (Filmic / Bloom / Color Temp)",
    "Fubax (SunsetFilter / FilmicSharpen)",
    "Glamarye (Fast Fake GI / AO)",
    "CShade (AutoExposure Bloom / Lens)",
]

UNITY_DEPTH_PREPROCS = (
    "RESHADE_DEPTH_LINEARIZATION_FAR_PLANE=1000.0,"
    "RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN=1,"
    "RESHADE_DEPTH_INPUT_IS_REVERSED=1,"
    "RESHADE_DEPTH_INPUT_IS_LOGARITHMIC=0,"
    "USE_MARTY_LAUNCHPAD_MOTION=1,"
    "MXAO_ENABLE_IL=1,"
    "MXAO_TWO_LAYER=1,"
    "MXAO_HIGH_QUALITY=1"
)

DEFAULT_RESHADE_INI = f"""[ADDON]
AddonPath=.
DisabledAddons=

[DEPTH]
DepthCopyAtClearIndex=0
DepthCopyBeforeClears=0
UseAspectRatioHeuristics=1

[GENERAL]
EffectSearchPaths=.\\reshade-shaders\\Shaders\\**
TextureSearchPaths=.\\reshade-shaders\\Textures\\**
PerformanceMode=0
PreprocessorDefinitions={UNITY_DEPTH_PREPROCS}
PresetPath=.\\ReShadePreset.ini
ShowClock=0
ShowFPS=0
ShowFrameTime=0
ShowScreenshotMessage=1
TutorialProgress=4

[INPUT]
KeyEffects=35,0,0,0
KeyOverlay=36,0,0,0

[OVERLAY]
ShowForceLoadEffectsButton=0
"""

DEFAULT_BLANK_PRESET = f"""PreprocessorDefinitions={UNITY_DEPTH_PREPROCS}
Techniques=
TechniqueSorting=
"""


def get_reshade_status(game_root: Optional[Path]) -> dict:
    """Return install state of ReShade + Shader Sandbox for game_root."""
    bundled = RESHADE_DLL_SRC.is_file() and SHADERS_BUNDLE_ZIP.is_file()
    out = {
        "bundled_ready": bundled,
        "installed": False,
        "dxgi_present": False,
        "shader_count": 0,
        "ini_present": False,
        "depth_configured": False,
        "packs": PACK_LABELS,
        "game_root": str(game_root) if game_root else "",
    }
    if not game_root or not game_root.is_dir():
        return out

    dxgi = game_root / "dxgi.dll"
    sh_dir = game_root / "reshade-shaders" / "Shaders"
    ini_path = game_root / "ReShade.ini"

    out["dxgi_present"] = dxgi.is_file()
    out["ini_present"] = ini_path.is_file()
    if sh_dir.is_dir():
        out["shader_count"] = sum(1 for _ in sh_dir.rglob("*.fx"))

    # Check depth buffer config in ReShadePreset.ini or ReShade.ini
    for cfg in (game_root / "ReShadePreset.ini", ini_path):
        if cfg.is_file():
            try:
                txt = cfg.read_text(encoding="utf-8", errors="ignore")
                if "RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN=1" in txt and "RESHADE_DEPTH_INPUT_IS_REVERSED=1" in txt:
                    out["depth_configured"] = True
                    break
            except Exception:
                pass

    out["installed"] = bool(out["dxgi_present"] and out["shader_count"] > 0)
    return out


def install_reshade_suite(
    game_root: Path,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Install ReShade 6.8.0 (Full Add-on) + 172 shaders into game_root with Unity depth config."""
    if not game_root or not (game_root / "BPSR_Data").is_dir():
        raise FileNotFoundError(f"Valid BPSR game folder not found: {game_root}")
    if not RESHADE_DLL_SRC.is_file() or not SHADERS_BUNDLE_ZIP.is_file():
        raise FileNotFoundError(
            "Bundled ReShade suite assets are missing from StarForge Studio (assets/reshade_suite)."
        )

    dxgi_dst = game_root / "dxgi.dll"
    if progress_cb:
        progress_cb("Installing ReShade 6.8.0 (Full Add-on Build) as dxgi.dll...")
    try:
        shutil.copy2(RESHADE_DLL_SRC, dxgi_dst)
    except PermissionError as exc:
        raise RuntimeError(
            "BPSR.exe is currently running and locking dxgi.dll. Close BPSR first, then click Install again."
        ) from exc

    sh_root = game_root / "reshade-shaders"
    if progress_cb:
        progress_cb("Extracting 11 shader packs (172 .fx shaders + textures)...")
    sh_root.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(SHADERS_BUNDLE_ZIP, "r") as zf:
        zf.extractall(sh_root)

    if progress_cb:
        progress_cb("Configuring ReShade.ini for Unity Reversed-Z + flipped depth buffer...")
    ini_path = game_root / "ReShade.ini"
    ini_path.write_text(DEFAULT_RESHADE_INI, encoding="utf-8")

    preset_path = game_root / "ReShadePreset.ini"
    if not preset_path.exists():
        preset_path.write_text(DEFAULT_BLANK_PRESET, encoding="utf-8")

    st = get_reshade_status(game_root)
    if progress_cb:
        progress_cb(
            f"Installed ReShade 6.8.0 + {st['shader_count']} shaders! "
            "Press Home in-game to browse & customize shaders (End toggles effects on/off)."
        )
    return st


def uninstall_reshade_suite(
    game_root: Path,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Cleanly remove ReShade, shader packs, and generated configs from game_root."""
    if not game_root or not game_root.is_dir():
        raise FileNotFoundError(f"Game folder not found: {game_root}")

    dxgi_dst = game_root / "dxgi.dll"
    if dxgi_dst.exists():
        if progress_cb:
            progress_cb("Removing dxgi.dll (ReShade)...")
        try:
            dxgi_dst.unlink()
        except PermissionError as exc:
            raise RuntimeError(
                "BPSR.exe is currently running and locking dxgi.dll. Close BPSR first, then click Uninstall."
            ) from exc

    for fname in ("ReShade.ini", "ReShade.log", "ReShadePreset.ini"):
        p = game_root / fname
        if p.exists():
            try:
                p.unlink()
            except Exception:
                pass

    sh_root = game_root / "reshade-shaders"
    if sh_root.exists():
        if progress_cb:
            progress_cb("Removing reshade-shaders/...")
        shutil.rmtree(sh_root, ignore_errors=True)

    st = get_reshade_status(game_root)
    if progress_cb:
        progress_cb("ReShade Shader Suite completely removed from BPSR.")
    return st
