# -*- mode: python ; coding: utf-8 -*-
"""PyInstaller spec for BPSR StarForge Studio standalone Windows release."""
import sys
from pathlib import Path
from PyInstaller.utils.hooks import collect_all, collect_submodules

STUDIO_DIR = Path(SPECPATH).resolve()
for _p in (str(STUDIO_DIR),):
    if _p not in sys.path:
        sys.path.insert(0, _p)

datas = [
    (str(STUDIO_DIR / "web"), "web"),
    (str(STUDIO_DIR / "assets"), "assets"),
    (str(STUDIO_DIR / "runtime" / "packs"), "runtime/packs"),
]
for _json_data in ("ecs-humanoid-map.json", "ecs-track-matches.json", "bpsr_rig_deformer.json"):
    _p = STUDIO_DIR / _json_data
    if _p.is_file():
        datas.append((str(_p), "."))

_vmd_exe = STUDIO_DIR / "stellar_vmd_cli" / "publish" / "StellarVmdCli.exe"
if _vmd_exe.is_file():
    datas.append((str(_vmd_exe), "stellar_vmd_cli"))

binaries = []
hiddenimports = [
    "uvicorn.logging",
    "uvicorn.loops",
    "uvicorn.loops.auto",
    "uvicorn.protocols",
    "uvicorn.protocols.http",
    "uvicorn.protocols.http.auto",
    "uvicorn.protocols.websockets",
    "uvicorn.protocols.websockets.auto",
    "uvicorn.lifespan",
    "uvicorn.lifespan.on",
    "multipart",
    "python_multipart",
    "bpsr_dance_core",
    "bpsr_fps_tools",
    "bpsr_graphics_tools",
    "bpsr_attack_studio",
    "bpsr_ui_tools",
    "bpsr_emote_remix",
    "bpsr_weapon_injector",
    "bake_ecs_dance",
    "custom_model_importer",
    "custom_studio_engines",
    "game_env",
    "plugin_manager",
    "cloud_outfits_pack",
    "reshade_manager",
    "stellar_mmd_engine",
]

for pkg in ("UnityPy", "lz4", "PIL", "archspec", "texture2ddecoder", "etcpak", "astc_encoder", "tpk_ar", "brotli"):
    try:
        d, b, h = collect_all(pkg)
        datas += d
        binaries += b
        hiddenimports += h
    except Exception:
        pass

a = Analysis(
    [str(STUDIO_DIR / "studio_app.py")],
    pathex=[str(STUDIO_DIR)],
    binaries=binaries,
    datas=datas,
    hiddenimports=hiddenimports,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=["torch", "tensorflow", "matplotlib", "scipy", "cv2", "PyQt5", "PyQt6", "PySide6"],
    noarchive=False,
)

pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name="BPSR_StarForge_Studio",
    icon=str(STUDIO_DIR / "assets" / "starforge_logo.ico"),
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=False,
    console=False,
    disable_windowed_traceback=False,
)

coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=False,
    upx_exclude=[],
    name="BPSR_StarForge_Studio",
)
