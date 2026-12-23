"""BPSR StarForge Studio — Clean Dark-Themed Desktop App Server & Native Launcher.

Serves a sleek, dead-simple dark UI over localhost and opens inside a native chromeless
desktop app window (Microsoft Edge `--app` mode with automatic default-browser fallback).

Features:
  1. Performance & FPS Uncap (NVIDIA 120 FPS Uncap, 1-click Esports/Raid/Potato presets,
     Boot Allocator Tuning, Windows GPU High-Performance, Live High Priority, 1-click Restore)
  2. Emotes, Dances & Attack Animations (Import `.bpsrdance` packs, swap any in-game emote
     or attack animation with exact length-matched swaps & stylizers, 1-click Restore)
  3. Custom HUD Studio (Drag-and-drop / click to upload custom PNGs for Boss Bar, Player Bar,
     Class Gauge, Pips, Minimap, Skill/Ult Rings, Quick-Item Frame, bundled Celestial Skin,
     plus 9 HUD Clutter Toggles & 1-click Restore)
  4. Color Wheel & Presets Studio (Interactive HSV Color Wheel + curated presets for BOTH
     In-Game Weapon Skins AND Skill Particle VFX across all 9 playable classes!)
  5. Custom 3D Models Studio (Drag-and-drop `.glb`/`.gltf`/`.obj` + texture to replace any
     class weapon or the Driftkit companion pet — zero Blender/Unity needed, plus bundled
     Lumifox & 1-click Restore!)
"""
from __future__ import annotations

import base64
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import uuid
import webbrowser
import zipfile
from io import BytesIO
from pathlib import Path
from typing import Any, Optional

# Ensure workspace + bundled deps are importable in both dev & PyInstaller frozen mode!
if getattr(sys, "frozen", False):
    BASE_DIR = Path(sys._MEIPASS)
    APP_DIR = Path(sys.executable).resolve().parent
else:
    BASE_DIR = Path(__file__).resolve().parent
    APP_DIR = BASE_DIR
    ROOT_DIR = BASE_DIR.parent
    for p in (str(ROOT_DIR), str(ROOT_DIR / ".bpsr-deps"), str(BASE_DIR)):
        if p not in sys.path:
            sys.path.insert(0, p)

from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel
import uvicorn

import bpsr_dance_core as core
import bpsr_fps_tools as fps_tools
import bpsr_attack_studio as atk
import bpsr_ui_tools as ui_tools
import custom_model_importer as model_imp
import custom_studio_engines as custom_eng
import reshade_manager
import game_env
import stellar_mmd_engine as stellar_mmd
import plugin_manager
import cloud_outfits_pack

# Ensure bundled HUD defaults exist inside SKIN_ASSETS_DIR on startup
ASSETS_DIR = BASE_DIR / "assets"
WEB_DIR = BASE_DIR / "web"
custom_eng.ensure_bundled_hud_defaults(ASSETS_DIR)


# ---------------------------------------------------------------------------
# Auto-detect BPSR Game Folder (Works cleanly on any user's PC!)
# ---------------------------------------------------------------------------

def _resolve_bpsr_folder(candidate: Path) -> Optional[Path]:
    """Resolve a user-selected or candidate path to the actual folder containing BPSR_Data.

    Users frequently pick a launcher parent folder like:
      - F:\\Games\\Blue Protocol Star Resonance
      - C:\\StarLauncher\\Blue Protocol Star Resonance
      - ...\\game\\release_4.4
      - ...\\BPSR_Data   (or BPSR.exe directly)
    This walks up if they picked inside BPSR_Data, or drills down up to 4 levels
    to find the real game root containing BPSR_Data.
    """
    try:
        p = Path(str(candidate).strip().strip('"').strip("'"))
        if not str(p):
            return None
        if p.is_file():
            p = p.parent
        if not p.exists():
            return None
        # Direct match
        if (p / "BPSR_Data").is_dir():
            return p.resolve()
        # User picked BPSR_Data itself or a subfolder inside it
        for ancestor in (p, *p.parents):
            if ancestor.name.lower() == "bpsr_data" and (ancestor.parent / "BPSR_Data").is_dir():
                return ancestor.parent.resolve()
        # User picked a parent launcher folder (e.g. StarLauncher\Blue Protocol Star Resonance)
        # Search breadth-first up to 4 levels deep for BPSR_Data (preferring latest release_* folder)
        matches: list[Path] = []
        queue: list[tuple[Path, int]] = [(p, 0)]
        while queue:
            cur, depth = queue.pop(0)
            if depth >= 4:
                continue
            try:
                children = sorted(cur.iterdir(), key=lambda x: x.name.lower(), reverse=True)
            except OSError:
                continue
            for child in children:
                try:
                    if not child.is_dir():
                        continue
                    name_low = child.name.lower()
                    if name_low == "bpsr_data":
                        matches.append(cur.resolve())
                        continue
                    if name_low in ("logs", "temp", "cache", "crashdumps", "__pycache__", "backups"):
                        continue
                    if (child / "BPSR_Data").is_dir():
                        matches.append(child.resolve())
                    elif depth + 1 < 4:
                        queue.append((child, depth + 1))
                except OSError:
                    continue
        if matches:
            # Prefer a match that actually has BPSR.exe or BPSR_EPIC.exe
            for m in matches:
                if (m / "BPSR.exe").is_file() or (m / "BPSR_EPIC.exe").is_file():
                    return m
            return matches[0]
    except OSError:
        return None
    return None


def _scan_installed_game_roots() -> list[dict[str, str]]:
    """Find all installed BPSR game clients across drives, launchers, and running process."""
    found: list[Path] = []
    seen: set[str] = set()

    def _add(p: Optional[Path]):
        if not p:
            return
        resolved = _resolve_bpsr_folder(p)
        if not resolved:
            return
        key = str(resolved).lower()
        if key not in seen:
            seen.add(key)
            found.append(resolved)

    # 1. Running client always takes top priority!
    try:
        running = game_env.find_running_game_root()
        if running:
            _add(running)
    except Exception:
        pass

    # 2. Check all existing Windows drive letters for common install layouts
    rel_patterns = [
        r"StarLauncher\Blue Protocol Star Resonance",
        r"bp\StarLauncher\Blue Protocol Star Resonance",
        r"Games\Blue Protocol Star Resonance",
        r"Games\StarLauncher\Blue Protocol Star Resonance",
        r"Blue Protocol Star Resonance",
        r"Program Files\StarLauncher\Blue Protocol Star Resonance",
        r"Program Files\Blue Protocol Star Resonance",
        r"Program Files (x86)\StarLauncher\Blue Protocol Star Resonance",
        r"Program Files (x86)\Steam\steamapps\common\Blue Protocol Star Resonance",
        r"SteamLibrary\steamapps\common\Blue Protocol Star Resonance",
        r"Program Files\Epic Games\BlueProtocolStarResonance",
        r"Program Files\Epic Games\Blue Protocol Star Resonance",
        r"Epic Games\Blue Protocol Star Resonance",
    ]
    for letter in "CDEFGHIJKLMNOPQRSTUVWXYZ":
        drive = Path(f"{letter}:\\")
        try:
            if not drive.exists():
                continue
        except OSError:
            continue
        for rel in rel_patterns:
            cand = drive / rel
            try:
                if cand.exists():
                    _add(cand)
            except OSError:
                continue

    results: list[dict[str, str]] = []
    for p in found:
        low = str(p).lower()
        if "steam" in low:
            tag = "Steam"
        elif "epic" in low or (p / "BPSR_EPIC.exe").is_file():
            tag = "Epic"
        elif "starlauncher" in low or "game_mini" in low or "release_" in low:
            tag = "Standalone"
        else:
            tag = "Client"
        results.append({"path": str(p), "label": tag})
    return results


def detect_game_root() -> Path:
    # 1. User's explicitly saved folder always wins (if valid)
    st = core.load_state()
    saved = st.get("game_root")
    if saved:
        resolved = _resolve_bpsr_folder(Path(saved))
        if resolved:
            return resolved
    # 2. Currently running game process
    try:
        running = game_env.find_running_game_root()
        if running:
            return running
    except Exception:
        pass
    # 3. Scan common drives/installers
    detected = _scan_installed_game_roots()
    if detected:
        return Path(detected[0]["path"])
    return Path(r"C:\Program Files (x86)\Steam\steamapps\common\Blue Protocol Star Resonance")


_GAME_ROOT_LOCK = threading.Lock()
_CURRENT_GAME_ROOT: Path = detect_game_root()
_USER_SELECTED_ROOT: bool = bool(core.load_state().get("game_root"))

# Background job state for live progress bar + toast notifications
_JOBS: dict[str, dict[str, Any]] = {}
_JOB_SEQ = 0


def _start_job(name: str, fn) -> str:
    global _JOB_SEQ
    _JOB_SEQ += 1
    jid = f"job_{_JOB_SEQ}_{int(time.time() * 1000)}"
    _JOBS[jid] = {"id": jid, "name": name, "status": "running", "logs": [f"Starting: {name}"], "result": None, "error": None}

    def emit(msg: str):
        _JOBS[jid]["logs"].append(str(msg))
        if len(_JOBS[jid]["logs"]) > 200:
            _JOBS[jid]["logs"] = _JOBS[jid]["logs"][-200:]

    def worker():
        try:
            res = fn(emit)
            _JOBS[jid]["result"] = res
            _JOBS[jid]["status"] = "done"
            emit("Done!")
        except Exception as exc:
            _JOBS[jid]["error"] = str(exc)
            _JOBS[jid]["status"] = "error"
            emit(f"ERROR: {exc}")

    threading.Thread(target=worker, daemon=True).start()
    return jid


def get_game_root() -> Path:
    global _CURRENT_GAME_ROOT
    with _GAME_ROOT_LOCK:
        cur = _CURRENT_GAME_ROOT
    # If the user hasn't explicitly pinned a folder yet (or current path is invalid),
    # automatically latch onto a live running BPSR client!
    if (not _USER_SELECTED_ROOT) or (not (cur / "BPSR_Data").exists()):
        try:
            running = game_env.find_running_game_root()
            if running and running != cur:
                with _GAME_ROOT_LOCK:
                    _CURRENT_GAME_ROOT = running
                return running
        except Exception:
            pass
    return cur


def set_game_root(new_path: Path) -> Path:
    global _CURRENT_GAME_ROOT, _USER_SELECTED_ROOT, _EMOTE_CATALOG_CACHE
    resolved = _resolve_bpsr_folder(new_path)
    if not resolved:
        raise ValueError(
            f"Could not find 'BPSR_Data' inside:\n{new_path}\n\n"
            "Select the folder containing BPSR.exe and BPSR_Data "
            "(for StarLauncher standalone, that's usually ...\\game\\release_X.X\\game_mini)."
        )
    with _GAME_ROOT_LOCK:
        _CURRENT_GAME_ROOT = resolved
        _USER_SELECTED_ROOT = True
    _EMOTE_CATALOG_CACHE = None
    st = core.load_state()
    st["game_root"] = str(resolved)
    core.save_state(st)
    return resolved


# ---------------------------------------------------------------------------
# FastAPI App
# ---------------------------------------------------------------------------

app = FastAPI(title="BPSR StarForge Studio")


@app.middleware("http")
async def _security_headers_and_origin_guard(request, call_next):
    # Guard against CSRF / DNS-rebinding from external websites hitting localhost
    host = (request.headers.get("host") or "").split(":")[0].lower()
    if host not in ("127.0.0.1", "localhost", "testserver", ""):
        return JSONResponse({"detail": "Forbidden host"}, status_code=403)
    origin = request.headers.get("origin")
    if origin:
        parsed = urllib.parse.urlparse(origin)
        if (parsed.hostname or "").lower() not in ("127.0.0.1", "localhost"):
            return JSONResponse({"detail": "Forbidden origin"}, status_code=403)
    response = await call_next(request)
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["X-Frame-Options"] = "DENY"
    response.headers["Referrer-Policy"] = "no-referrer"
    return response
if WEB_DIR.exists():
    app.mount("/static", StaticFiles(directory=str(WEB_DIR)), name="static")
    app.mount("/img", StaticFiles(directory=str(WEB_DIR / "img")), name="img")


@app.get("/", response_class=HTMLResponse)
def index():
    return (WEB_DIR / "index.html").read_text(encoding="utf-8")


@app.get("/api/status")
def api_status():
    root = get_game_root()
    valid = (root / "BPSR_Data").exists()
    fps_st = {}
    hud_st = {}
    try:
        if valid:
            fps_st = fps_tools.get_fps_max_status(root)
            hud_st = ui_tools.get_hud_skin_status()
    except Exception:
        pass
    lib = core.load_library()
    lib_entries = lib if isinstance(lib, list) else lib.get("entries", [])
    custom_manifest_p = core.APP_DATA_DIR / "custom_models_manifest.json"
    custom_models = json.loads(custom_manifest_p.read_text(encoding="utf-8")) if custom_manifest_p.exists() else {}
    return {
        "game_root": str(root),
        "game_valid": valid,
        "fps_status": fps_st,
        "hud_status": hud_st,
        "library_count": len(lib_entries),
        "custom_models": custom_models,
        "classes": [{"id": cid, "label": cfg["label"]} for cid, cfg in atk.PLAYABLE_CLASSES.items()],
    }


@app.get("/api/job/{job_id}")
def api_job(job_id: str):
    if job_id not in _JOBS:
        raise HTTPException(404, "Job not found")
    return _JOBS[job_id]


class PathReq(BaseModel):
    path: str


@app.post("/api/game-root")
def api_set_game_root(req: PathReq):
    try:
        p = set_game_root(Path(req.path.strip()))
        return {"game_root": str(p), "game_valid": True}
    except Exception as e:
        raise HTTPException(400, str(e))


@app.post("/api/detect-game-root")
def api_detect_game_root():
    """Detect the currently running BPSR client first, or scan all installed clients."""
    running = game_env.find_running_game_root()
    if running:
        p = set_game_root(running)
        return {"game_root": str(p), "game_valid": True, "source": "running"}
    detected = _scan_installed_game_roots()
    if detected:
        p = set_game_root(Path(detected[0]["path"]))
        return {"game_root": str(p), "game_valid": True, "source": "scan", "clients": detected}
    raise HTTPException(
        404,
        "No running or installed BPSR client was auto-detected. Launch the game first or paste/browse to the folder containing BPSR_Data.",
    )


@app.get("/api/game-clients")
def api_list_game_clients():
    """Return all detected BPSR installs (running client first) so users can switch between Standalone / Steam / Epic."""
    running = None
    try:
        r = game_env.find_running_game_root()
        running = str(r) if r else None
    except Exception:
        pass
    clients = _scan_installed_game_roots()
    return {"running": running, "clients": clients, "current": str(get_game_root())}


@app.post("/api/browse-folder")
def api_browse_folder():
    """Open native Windows folder picker for selecting BPSR game folder."""
    try:
        import tkinter as tk
        from tkinter import filedialog
        tk_root = tk.Tk()
        tk_root.withdraw()
        tk_root.attributes("-topmost", True)
        cur = get_game_root()
        init_dir = str(cur) if cur.exists() else None
        folder = filedialog.askdirectory(
            title="Select Blue Protocol: Star Resonance Folder (or parent launcher folder)",
            initialdir=init_dir,
        )
        tk_root.destroy()
        if folder:
            p = set_game_root(Path(folder))
            return {"game_root": str(p), "game_valid": True}
        return {"cancelled": True}
    except Exception as e:
        raise HTTPException(400, str(e))


# ===========================================================================
# PURE-LUA PACK DEPLOYMENT & LAUNCH CONTROLS (Zero Memory / Zero Injection)
# ===========================================================================

class RuntimeSettingsReq(BaseModel):
    risk_acknowledged: Optional[bool] = None
    active_pack: Optional[str] = None
    reshade_on_launch: Optional[bool] = None


class ReshadeOnLaunchReq(BaseModel):
    enabled: bool


def _runtime_status() -> dict:
    root = get_game_root()
    pid = None
    try:
        pid = game_env.find_game_pid(root)
    except Exception:
        pass
    st = game_env.get_settings()
    return {
        "game_exe": str(root / game_env.GAME_EXE),
        "game_valid": (root / "BPSR_Data").exists(),
        "game_running": bool(pid),
        "game_pid": pid,
        "deployed_pack": game_env.deployed_pack(root),
        "packs": game_env.list_packs(),
        "installed_dance_packs": game_env.list_installed_dance_packs(root),
        "reshade_dxgi_present": (root / "dxgi.dll").is_file(),
        **st,
    }


_launch_lock = threading.Lock()


@app.get("/api/launch/status")
def api_launch_status():
    return {
        "keeper": fps_tools.is_ccd1_affinity_keeper_running(),
    }


@app.post("/api/launch/game")
def api_launch_game():
    root = get_game_root()
    if not (root / "BPSR_Data").is_dir() or not (root / "BPSR.exe").is_file():
        raise HTTPException(400, "Select a folder containing BPSR.exe.")
    if not _launch_lock.acquire(blocking=False):
        raise HTTPException(409, "Launch already in progress.")
    try:
        if game_env.find_game_pid(root):
            raise HTTPException(409, "Game already running.")
        enabled = game_env.get_reshade_on_launch()
        sync = game_env.sync_reshade_for_launch(root, enabled, emit=lambda _: None)
        if not sync["ok"]:
            raise HTTPException(400, sync.get("error") or "Could not apply ReShade settings.")
        game_env.launch_game_clean(root)
        return {"ok": True}
    except (OSError, RuntimeError) as exc:
        raise HTTPException(400, str(exc)) from exc
    finally:
        _launch_lock.release()


@app.post("/api/launch/stop-keeper")
def api_stop_keeper():
    fps_tools.stop_ccd1_affinity_keeper()
    return {"keeper": fps_tools.is_ccd1_affinity_keeper_running()}


@app.get("/api/runtime/dance-packs")
def api_runtime_dance_packs():
    root = get_game_root()
    return {
        "deployed_pack": game_env.deployed_pack(root),
        "installed": game_env.list_installed_dance_packs(root),
        "data_dir": str(root / "Lua" / "features" / "dance" / "playback" / "data" / "library"),
    }


@app.post("/api/runtime/import-dance-pack-zip")
async def api_runtime_import_dance_pack_zip(file: UploadFile = File(...)):
    """Install a dance resource pack ZIP straight into <game_root>/Lua/."""
    fname = file.filename or "dance_pack.zip"
    if not fname.lower().endswith(".zip"):
        raise HTTPException(400, "Please select a .zip dance resource pack.")
    root = get_game_root()
    if not (root / "Lua").is_dir():
        raise HTTPException(
            400,
            "No Lua pack is deployed next to BPSR.exe yet. Deploy a Lua pack in Launch Options first.",
        )

    tmp_dir = Path(tempfile.mkdtemp(prefix="sf_dancepack_"))
    zip_path = tmp_dir / Path(fname).name
    with open(zip_path, "wb") as out_f:
        while True:
            chunk = await file.read(1024 * 1024)
            if not chunk:
                break
            out_f.write(chunk)

    if not game_env.is_dance_resource_pack_zip(zip_path):
        shutil.rmtree(tmp_dir, ignore_errors=True)
        raise HTTPException(
            400,
            "This ZIP does not look like a compatible dance pack "
            "(expected dance-pack-*.json, Lua/features/dance/playback/data/..., or local_multi/local_solo/vmd_solo folders).",
        )

    def run_install(emit):
        try:
            emit(f"Installing dance pack '{fname}' into {root / 'Lua'} ...")
            res = game_env.install_dance_resource_pack_zip(root, zip_path, emit=emit)
            emit(
                f"Done! Installed '{res['title']}' ({res['files_extracted']} files, {res['total_mb']} MB). "
                "Press F4 in-game (or relaunch) to load it!"
            )
            return res
        finally:
            shutil.rmtree(tmp_dir, ignore_errors=True)

    job_id = _start_job(f"Installing {fname}", run_install)
    return {"ok": True, "job_id": job_id}


@app.get("/api/runtime/status")
def api_runtime_status():
    return _runtime_status()


@app.post("/api/runtime/settings")
def api_runtime_settings(req: RuntimeSettingsReq):
    kwargs = {k: v for k, v in req.dict().items() if v is not None}
    game_env.update_settings(**kwargs)
    return _runtime_status()


@app.post("/api/runtime/deploy")
def api_runtime_deploy(req: PathReq):
    """Deploy the selected pure-Lua pack (req.path = pack id) next to the game."""
    pack_id = req.path.strip()
    try:
        game_env.update_settings(active_pack=pack_id)
        result = game_env.deploy_pack(get_game_root(), pack_id)
        return {"ok": True, **result}
    except Exception as e:
        raise HTTPException(400, str(e))


@app.post("/api/runtime/undeploy")
def api_runtime_undeploy():
    try:
        game_env.undeploy(get_game_root())
        game_env.update_settings(active_pack=None)
        return {"ok": True}
    except Exception as e:
        raise HTTPException(400, str(e))


@app.post("/api/runtime/reshade-on-launch")
def api_runtime_reshade_on_launch(req: ReshadeOnLaunchReq):
    """Persist ReShade-on-launch toggle and immediately apply to game folder if BPSR is not running."""
    root = get_game_root()
    enabled = game_env.set_reshade_on_launch(bool(req.enabled))
    pid = None
    try:
        pid = game_env.find_game_pid(root)
    except Exception:
        pass
    sync_res = None
    applied_immediately = False
    if not pid and (root / "BPSR_Data").is_dir():
        try:
            sync_res = game_env.sync_reshade_for_launch(root, enabled)
            applied_immediately = bool(sync_res.get("ok"))
            if not sync_res.get("ok"):
                raise HTTPException(400, sync_res.get("error") or "ReShade sync failed.")
        except HTTPException:
            raise
        except Exception as e:
            raise HTTPException(400, str(e))
    return {
        "ok": True,
        "reshade_on_launch": enabled,
        "applied_immediately": applied_immediately,
        "queued_for_next_launch": bool(pid),
        "sync": sync_res,
        "status": _runtime_status(),
    }


# ===========================================================================
# 0.5 PLUGIN FRAMEWORK & OPTIONAL HUB REGISTRY ENDPOINTS
# ===========================================================================

class PluginToggleReq(BaseModel):
    enabled: bool

class PluginConfigReq(BaseModel):
    config: dict[str, Any]


# Keep track of active UI heartbeats so closing the window cleanly shuts down the backend
_LAST_UI_PING = 0.0


@app.post("/api/ui/ping")
def api_ui_ping():
    global _LAST_UI_PING
    _LAST_UI_PING = time.time()
    return {"ok": True}


@app.post("/api/ui/shutdown")
def api_ui_shutdown():
    """Instant clean backend exit when the user closes the StarForge Studio window."""
    def _bye():
        time.sleep(0.25)
        os._exit(0)
    threading.Thread(target=_bye, daemon=True).start()
    return {"ok": True}


@app.get("/api/plugins")
def api_plugins_list(refresh: bool = False):
    try:
        data = plugin_manager.list_plugins(include_remote=True, force_refresh=refresh)
        gr = get_game_root()
        data["deployed"] = bool((gr / "Lua" / "plugins" / "registry.json").exists()) if gr else False
        return data
    except Exception as e:
        raise HTTPException(500, str(e))


@app.post("/api/plugins/{plugin_id}/toggle")
def api_plugin_toggle(plugin_id: str, req: PluginToggleReq):
    try:
        gr = get_game_root()
        return plugin_manager.set_plugin_enabled(plugin_id, req.enabled, game_root=gr)
    except Exception as e:
        raise HTTPException(400, str(e))


@app.post("/api/plugins/{plugin_id}/config")
def api_plugin_config(plugin_id: str, req: PluginConfigReq):
    try:
        gr = get_game_root()
        return plugin_manager.set_plugin_config(plugin_id, req.config, game_root=gr)
    except Exception as e:
        raise HTTPException(400, str(e))


@app.post("/api/plugins/sync")
def api_plugins_sync():
    try:
        gr = get_game_root()
        synced = plugin_manager.sync_plugins_to_game(gr)
        if not synced:
            raise HTTPException(400, "Deploy the Unified Lua pack first (in Settings or Plugins -> Sync).")
        return {"ok": True, "synced": True}
    except HTTPException:
        raise
    except Exception as e:
        raise HTTPException(400, str(e))


@app.post("/api/plugins/import")
async def api_plugins_import(file: UploadFile = File(...)):
    fname = file.filename or "plugin.zip"
    if not fname.lower().endswith(".zip"):
        raise HTTPException(400, "Upload a .zip plugin archive containing plugin.json + main.lua.")
    tmp_dir = Path(tempfile.mkdtemp(prefix="sf_plug_up_"))
    zip_path = tmp_dir / Path(fname).name
    try:
        with open(zip_path, "wb") as out_f:
            while True:
                chunk = await file.read(1024 * 1024)
                if not chunk:
                    break
                out_f.write(chunk)
        gr = get_game_root()
        return plugin_manager.import_plugin_zip(zip_path, game_root=gr)
    except Exception as e:
        raise HTTPException(400, str(e))
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


@app.post("/api/plugins/submit")
async def api_plugins_submit(
    file: UploadFile = File(...),
    author: str = Form(""),
    note: str = Form(""),
    install_local: str = Form("true"),
):
    """Upload a community plugin ZIP for security audit & Plugin Hub approval."""
    fname = file.filename or "plugin.zip"
    if not fname.lower().endswith(".zip"):
        raise HTTPException(400, "Upload a .zip plugin archive containing plugin.json + main.lua.")
    tmp_dir = Path(tempfile.mkdtemp(prefix="sf_plug_sub_"))
    zip_path = tmp_dir / Path(fname).name
    try:
        with open(zip_path, "wb") as out_f:
            while True:
                chunk = await file.read(1024 * 1024)
                if not chunk:
                    break
                out_f.write(chunk)
        gr = get_game_root()
        return plugin_manager.submit_plugin_to_hub(
            zip_path,
            submitter_note=note,
            author_override=author,
            also_install_locally=(install_local.lower() != "false"),
            game_root=gr,
        )
    except Exception as e:
        raise HTTPException(400, str(e))
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


@app.get("/api/plugins/submissions")
def api_plugins_submissions():
    try:
        return {"submissions": plugin_manager.list_my_submissions()}
    except Exception as e:
        raise HTTPException(500, str(e))


@app.post("/api/plugins/{plugin_id}/install")
def api_plugin_install_from_hub(plugin_id: str):
    try:
        gr = get_game_root()
        return plugin_manager.install_hub_plugin(plugin_id, game_root=gr)
    except Exception as e:
        raise HTTPException(400, str(e))


@app.delete("/api/plugins/{plugin_id}")
def api_plugin_uninstall(plugin_id: str):
    try:
        gr = get_game_root()
        return plugin_manager.uninstall_user_plugin(plugin_id, game_root=gr)
    except Exception as e:
        raise HTTPException(400, str(e))


# ===========================================================================
# 0B. OPT-IN SUPABASE CUSTOM OUTFITS PACK PLUGIN (`starforge_cloud_outfits`)
# ===========================================================================

@app.get("/api/cloud-outfits/status")
def api_cloud_outfits_status():
    try:
        st = cloud_outfits_pack.check_remote_catalog()
        gr = get_game_root()
        st["game_root_ready"] = bool(gr and (gr / "BPSR_Data").is_dir())
        st["game_running"] = cloud_outfits_pack.is_bpsr_running()
        return st
    except Exception as e:
        raise HTTPException(500, str(e))


@app.post("/api/cloud-outfits/sync")
def api_cloud_outfits_sync():
    root = get_game_root()
    if not root or not (root / "BPSR_Data").is_dir():
        raise HTTPException(400, "Select a valid BPSR game folder first.")
    if cloud_outfits_pack.is_bpsr_running():
        raise HTTPException(409, "Close BPSR.exe before syncing the Supabase Custom Outfits pack.")

    # Read user's opt-in plugin config (default: outfits ON, emotes OFF)
    catalog = plugin_manager.list_plugins(include_remote=False)
    plug = next((p for p in catalog["plugins"] if p["id"] == "starforge_cloud_outfits"), None)
    cfg = (plug or {}).get("config") or {}
    include_outfits = bool(cfg.get("include_outfits", True))
    include_emotes = bool(cfg.get("include_emotes", False))

    def _run(emit):
        res = cloud_outfits_pack.sync_cloud_pack(
            game_root=root,
            include_outfits=include_outfits,
            include_emotes=include_emotes,
            progress_cb=emit,
        )
        plugin_manager.set_plugin_enabled("starforge_cloud_outfits", True, game_root=root)
        return res

    return {"job_id": _start_job("Syncing Supabase Custom Outfits Pack", _run)}


@app.post("/api/cloud-outfits/restore")
def api_cloud_outfits_restore():
    root = get_game_root()
    if not root or not (root / "BPSR_Data").is_dir():
        raise HTTPException(400, "Select a valid BPSR game folder first.")
    if cloud_outfits_pack.is_bpsr_running():
        raise HTTPException(409, "Close BPSR.exe before restoring stock Wardrobe & Emotes.")

    def _run(emit):
        res = cloud_outfits_pack.restore_stock_pack(game_root=root, progress_cb=emit)
        plugin_manager.set_plugin_enabled("starforge_cloud_outfits", False, game_root=root)
        return res

    return {"job_id": _start_job("Restoring Stock Wardrobe & Emotes", _run)}


@app.get("/api/stage-dances")
def api_stage_dances_list():
    try:
        return cloud_outfits_pack.list_stage_dance_packs(game_root=get_game_root())
    except Exception as e:
        raise HTTPException(500, str(e))


@app.post("/api/stage-dances/{pack_id}/install")
def api_stage_dance_install(pack_id: str):
    root = get_game_root()
    if not root or not (root / "Lua").is_dir():
        raise HTTPException(400, "Select a valid BPSR game folder with Unified Lua deployed first.")

    def _run(emit):
        return cloud_outfits_pack.install_stage_dance_pack(game_root=root, pack_id=pack_id, progress_cb=emit)

    return {"job_id": _start_job(f"Downloading Stage Dance Pack ({pack_id})", _run)}


@app.post("/api/stage-dances/{pack_id}/uninstall")
def api_stage_dance_uninstall(pack_id: str):
    root = get_game_root()
    if not root or not (root / "Lua").is_dir():
        raise HTTPException(400, "Select a valid BPSR game folder first.")

    def _run(emit):
        return cloud_outfits_pack.uninstall_stage_dance_pack(game_root=root, pack_id=pack_id, progress_cb=emit)

    return {"job_id": _start_job(f"Removing Stage Dance Pack ({pack_id})", _run)}


# ===========================================================================
# 1. FPS UNCAP & PERFORMANCE ENDPOINTS
# ===========================================================================

_CLEAN_FPS_PRESET_META: dict[str, dict[str, str]] = {
    "lance_max_competitive": {
        "label": "Lance Max (230 Cap • Tick-Sync)",
        "description": "230 FPS cap, six worker threads",
    },
    "esports_smooth_low": {
        "label": "Balanced Low",
        "description": "Light shadows and reduced crowd detail",
    },
    "raid_worldboss_240": {
        "label": "Raid / High FPS",
        "description": "Fewer effects in crowded areas",
    },
    "potato_laptop_max": {
        "label": "Minimum / Max FPS",
        "description": "Half-resolution textures and no shadows",
    },
    "low_slot_only_clean": {
        "label": "Low Preset Only",
        "description": "Only changes the Low quality tier",
    },
}

_CUSTOMIZABLE_FPS_KEYS = (
    "target_scope", "shadow_enabled", "shadow_res", "shadow_dist", "char_shadow_res", "char_shadow_dist",
    "scene_lod_bias", "crowd_cap_near", "crowd_cap_mid", "crowd_cap_far", "char_lod_scale",
    "vfx_budget_scale", "render_scale",
    "strip_gi_ssr_ssao", "strip_volumetrics", "strip_planar_refl", "strip_bloom_dof_blur",
    "strip_outlines", "strip_all_shadows", "strip_grass_veg", "strip_snn_fog",
    "tune_unity_core", "skin_weights", "tex_mip_limit", "disable_lod_crossfade", "physx_solver_iters",
    "gc_time_slice", "job_worker_count", "frl_fps", "dlss_perf_mode", "uncap_fps_vsync_off",
)


class FpsApplyReq(BaseModel):
    preset_id: str = "uncap_only"
    uncap_fps: bool = True
    frl_fps: int = 0
    dlss_mode: str = "balanced"
    tune_boot: bool = True
    windows_gpu: bool = True
    apply_nvidia: bool = True
    target_scope: str = "all_tiers"
    gc_time_slice: Optional[int] = None
    job_worker_count: Optional[int] = None
    custom_overrides: Optional[dict[str, Any]] = None


@app.get("/api/fps/presets")
def api_fps_presets():
    out = [
        {
            "id": "uncap_only",
            "label": "FPS Uncap",
            "description": "Keep default graphics and remove the cap",
            "settings": {
                "target_scope": "all_tiers",
                "shadow_enabled": True, "shadow_res": 1024, "shadow_dist": 40.0,
                "scene_lod_bias": 1.0, "crowd_cap_near": 12, "crowd_cap_mid": 24, "crowd_cap_far": 48,
                "vfx_budget_scale": 1.0, "render_scale": 1.0,
                "strip_gi_ssr_ssao": False, "strip_volumetrics": False, "strip_planar_refl": False,
                "strip_bloom_dof_blur": False, "strip_outlines": False, "strip_all_shadows": False,
                "strip_grass_veg": False, "strip_snn_fog": False,
                "tex_mip_limit": 0, "gc_time_slice": 2, "job_worker_count": 0,
                "frl_fps": 0, "dlss_perf_mode": "balanced", "uncap_fps_vsync_off": True,
            },
        }
    ]
    for pid, cfg in fps_tools.FPS_PRESETS.items():
        meta = _CLEAN_FPS_PRESET_META.get(pid, {})
        out.append({
            "id": pid,
            "label": meta.get("label") or cfg.get("name") or pid,
            "description": meta.get("description") or cfg.get("description", ""),
            "settings": {k: cfg[k] for k in _CUSTOMIZABLE_FPS_KEYS if k in cfg},
        })
    out.append({
        "id": "custom",
        "label": "Custom",
        "description": "Edit graphics and engine settings",
        "settings": {k: fps_tools.FPS_PRESETS["lance_max_competitive"][k] for k in _CUSTOMIZABLE_FPS_KEYS if k in fps_tools.FPS_PRESETS["lance_max_competitive"]},
    })
    return {"presets": out}


@app.post("/api/fps/apply")
def api_fps_apply(req: FpsApplyReq):
    root = get_game_root()
    if req.preset_id == "uncap_only" and not req.custom_overrides:
        def run(emit):
            out = {}
            # First ensure graphics assets are stock if coming from a previous stripped preset!
            fps_tools.gfx.restore_ultra_graphics_settings(root, progress_cb=emit)
            fps_tools.restore_globalgamemanagers_core(root, progress_cb=emit)
            if req.apply_nvidia:
                out["nvidia"] = fps_tools.apply_nvidia_fps_max(
                    dlss_perf_mode=req.dlss_mode,
                    uncap_fps_vsync_off=req.uncap_fps,
                    frl_fps=req.frl_fps,
                    progress_cb=emit,
                )
            if req.tune_boot:
                out["boot"] = fps_tools.apply_fps_boot_config(
                    root,
                    gc_time_slice=req.gc_time_slice or 2,
                    job_worker_count=req.job_worker_count if (req.job_worker_count and req.job_worker_count > 0) else None,
                    progress_cb=emit,
                )
            else:
                fps_tools.gfx.restore_boot_config(root, progress_cb=emit)
            if req.windows_gpu:
                out["windows_gpu"] = fps_tools.apply_windows_gpu_optimization(root, progress_cb=emit)
            else:
                fps_tools.restore_windows_gpu_optimization(root)
            fps_tools._save_fps_state({
                "active": True,
                "preset_name": "FPS Uncap",
                "target_scope": "all_tiers",
                "frl_fps": int(req.frl_fps),
                "dlss_perf_mode": req.dlss_mode,
                "uncap_fps_vsync_off": bool(req.uncap_fps),
                "applied_at": time.strftime("%Y-%m-%d %H:%M:%S"),
            })
            return out
        return {"job_id": _start_job("FPS Uncap & Engine Tuning", run)}

    base_id = "lance_max_competitive" if req.preset_id in ("custom", "uncap_only") else req.preset_id
    preset = dict(fps_tools.FPS_PRESETS.get(base_id, fps_tools.FPS_PRESETS["esports_smooth_low"]))
    meta = _CLEAN_FPS_PRESET_META.get(req.preset_id, {})
    preset_name = "Custom Profile" if req.preset_id == "custom" else meta.get("label", preset.get("name", req.preset_id))
    for drop_k in ("name", "tag", "label", "description"):
        preset.pop(drop_k, None)

    # Apply any user-customized profile overrides cleanly
    if req.custom_overrides:
        for k, v in req.custom_overrides.items():
            if k in _CUSTOMIZABLE_FPS_KEYS:
                preset[k] = v
        # Keep char shadow settings synced if user edited shadows
        if "shadow_res" in req.custom_overrides:
            preset["char_shadow_res"] = int(req.custom_overrides["shadow_res"])
        if "shadow_dist" in req.custom_overrides:
            preset["char_shadow_dist"] = round(float(req.custom_overrides["shadow_dist"]) * 0.6, 1)
        if req.custom_overrides.get("strip_all_shadows"):
            preset["shadow_enabled"] = False

    if req.gc_time_slice is not None:
        preset["gc_time_slice"] = int(req.gc_time_slice)
    if req.job_worker_count is not None:
        preset["job_worker_count"] = int(req.job_worker_count) if int(req.job_worker_count) > 0 else None

    preset.update({
        "target_scope": req.custom_overrides.get("target_scope", req.target_scope) if req.custom_overrides else req.target_scope,
        "uncap_fps_vsync_off": req.uncap_fps,
        "frl_fps": int(req.frl_fps),
        "dlss_perf_mode": req.dlss_mode,
        "tune_boot_config": req.tune_boot,
        "windows_gpu_opt": req.windows_gpu,
        "apply_nvidia": req.apply_nvidia,
    })

    def run(emit):
        return fps_tools.apply_fps_max_preset(root, preset_name=preset_name, progress_cb=emit, **preset)
    return {"job_id": _start_job(f"Applying Performance Profile: {preset_name}", run)}


@app.post("/api/fps/priority")
def api_fps_priority():
    try:
        return fps_tools.boost_live_bpsr_process_priority()
    except Exception as e:
        raise HTTPException(400, str(e))


@app.post("/api/fps/restore")
def api_fps_restore():
    root = get_game_root()
    return {"job_id": _start_job("Restoring Stock Graphics & FPS Settings", lambda emit: fps_tools.restore_all_fps_max(root, restore_nvidia=True, progress_cb=emit))}


def _fps_overlay_cfg_paths() -> list[Path]:
    paths_list = []
    gr = get_game_root()
    if gr:
        paths_list.append(gr / "data" / "system" / "services" / "state" / "fps_overlay_config.json")
        paths_list.append(gr / "Lua" / "runtime" / "fps_overlay_config.json")
    pack_rt = game_env.PACKS_DIR / "starforge_unified" / "Lua" / "runtime" / "fps_overlay_config.json"
    paths_list.append(pack_rt)
    return paths_list


@app.get("/api/fps/overlay")
def api_fps_overlay_get():
    cfg = {
        "enabled": True,
        "position": "top_right",
        "show_frametime": True,
        "show_1pct_low": True,
        "opacity": 0.86,
        "native_uncap": False,
        "target_fps": 300,
        "adaptive_presets": False,
        "default_tier": "low",
        "enforce_optimal_runtime": False,
    }
    for p in _fps_overlay_cfg_paths():
        if p.exists():
            try:
                data = json.loads(p.read_text(encoding="utf-8"))
                if isinstance(data, dict):
                    cfg.update(data)
                    break
            except Exception:
                pass
    telemetry = None
    gr = get_game_root()
    if gr:
        for tf in (
            gr / "data" / "system" / "services" / "state" / "fps_telemetry.json",
            gr / "Lua" / "runtime" / "fps_telemetry.json",
        ):
            if tf.exists():
                try:
                    telemetry = json.loads(tf.read_text(encoding="utf-8"))
                    break
                except Exception:
                    pass
    return {"config": cfg, "telemetry": telemetry}


class FpsOverlayConfigReq(BaseModel):
    enabled: bool = True
    position: str = "top_right"
    show_frametime: bool = True
    show_1pct_low: bool = True
    opacity: float = 0.86
    native_uncap: Optional[bool] = None
    target_fps: Optional[int] = None
    adaptive_presets: Optional[bool] = None
    default_tier: Optional[str] = None
    enforce_optimal_runtime: Optional[bool] = None


@app.post("/api/fps/overlay")
def api_fps_overlay_set(req: FpsOverlayConfigReq):
    existing = api_fps_overlay_get()["config"]
    pos = req.position if req.position in ("top_left", "top_right", "bottom_left", "bottom_right") else "top_right"
    tier = (req.default_tier if req.default_tier is not None else existing.get("default_tier", "low"))
    if tier not in ("low", "medium", "high", "max"):
        tier = "low"
    cfg = {
        "enabled": bool(req.enabled),
        "position": pos,
        "show_frametime": bool(req.show_frametime),
        "show_1pct_low": bool(req.show_1pct_low),
        "opacity": max(0.25, min(0.98, float(req.opacity))),
        "native_uncap": bool(existing.get("native_uncap", False)) if req.native_uncap is None else bool(req.native_uncap),
        "target_fps": int(existing.get("target_fps", 300)) if req.target_fps is None else int(req.target_fps),
        "adaptive_presets": bool(existing.get("adaptive_presets", False)) if req.adaptive_presets is None else bool(req.adaptive_presets),
        "default_tier": tier,
        "enforce_optimal_runtime": bool(existing.get("enforce_optimal_runtime", False)) if req.enforce_optimal_runtime is None else bool(req.enforce_optimal_runtime),
    }
    raw = json.dumps(cfg, indent=2)
    for p in _fps_overlay_cfg_paths():
        try:
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(raw, encoding="utf-8")
        except Exception:
            pass
    return {"ok": True, "config": cfg}


# ===========================================================================
# 1B. RESHADE SHADER SANDBOX (172 SHADERS — RTGI / BLOOM / ANIME / DOF)
# ===========================================================================

@app.get("/api/reshade/status")
def api_reshade_status():
    return reshade_manager.get_reshade_status(get_game_root())


@app.post("/api/reshade/install")
def api_reshade_install():
    root = get_game_root()
    if not root or not (root / "BPSR_Data").is_dir():
        raise HTTPException(400, "Select a valid BPSR game folder first.")
    return {
        "job_id": _start_job(
            "Installing ReShade 6.8.0 & 172 Shaders",
            lambda emit: reshade_manager.install_reshade_suite(root, progress_cb=emit),
        )
    }


@app.post("/api/reshade/uninstall")
def api_reshade_uninstall():
    root = get_game_root()
    if not root or not root.is_dir():
        raise HTTPException(400, "Select a valid BPSR game folder first.")
    return {
        "job_id": _start_job(
            "Removing ReShade Shader Suite",
            lambda emit: reshade_manager.uninstall_reshade_suite(root, progress_cb=emit),
        )
    }


# ===========================================================================
# 2. EMOTE, DANCE & ATTACK ANIMATION ENDPOINTS
# ===========================================================================

_EMOTE_CATALOG_CACHE: Optional[list[dict]] = None


@app.get("/api/emotes/overview")
def api_emotes_overview():
    global _EMOTE_CATALOG_CACHE
    root = get_game_root()
    lib = core.load_library()
    st = core.load_state()
    overrides = st.get("overrides", {})

    if _EMOTE_CATALOG_CACHE is None and (root / "BPSR_Data").exists():
        try:
            raw_list = core.list_all_ingame_emotes(root)
            _EMOTE_CATALOG_CACHE = [
                {
                    "clip_name": e["name"] if isinstance(e, dict) else e.name,
                    "display_name": e.get("display_name", e["name"]) if isinstance(e, dict) else getattr(e, "display_name", e.name),
                    "category": e.get("category", "Emote") if isinstance(e, dict) else getattr(e, "category", "Emote"),
                    "bundle_hash": int(e["bundle_hash"] if isinstance(e, dict) else e.bundle_hash),
                    "duration": round(float(e.get("duration", 0.0) if isinstance(e, dict) else getattr(e, "duration", 0.0)), 2),
                }
                for e in raw_list
            ]
        except Exception:
            _EMOTE_CATALOG_CACHE = []

    return {
        "library": lib if isinstance(lib, list) else lib.get("entries", []),
        "ingame_emotes": _EMOTE_CATALOG_CACHE or [],
        "active_overrides": overrides,
    }


@app.post("/api/emotes/import-pack")
async def api_import_dance_pack(file: UploadFile = File(...)):
    """Import `.bpsrdance`, `.ecsblob`, `.fbx`, `.vmd`, or `.zip` (containing .vmd/.fbx/.bpsrdance or dance pack) into the library."""
    fname = file.filename or "dance.bpsrdance"
    ext = Path(fname).suffix.lower()
    root = get_game_root()

    # Fast synchronous path for .bpsrdance and .ecsblob
    if ext == ".bpsrdance":
        data = await file.read()
        imported = []
        with zipfile.ZipFile(BytesIO(data), "r") as zf:
            manifest = json.loads(zf.read("manifest.json").decode("utf-8"))
            dances = manifest.get("dances") or manifest.get("entries") or []
            for d in dances:
                blob_name = d.get("blob_file") or d.get("filename")
                if not blob_name or blob_name not in zf.namelist():
                    continue
                blob = zf.read(blob_name)
                entry = core.add_dance_to_library(
                    title=d.get("title", Path(blob_name).stem),
                    blob=blob,
                    source_label=f"pack:{fname}",
                    notes=d.get("notes", ""),
                )
                imported.append(entry["title"])
        return {"imported_count": len(imported), "titles": imported[:20]}

    if ext in (".ecsblob", ".bytes", ".bin"):
        data = await file.read()
        info = core.parse_ecs_blob_header(data)
        entry = core.add_dance_to_library(
            title=Path(fname).stem,
            blob=data,
            source_label=f"blob:{fname}",
            notes=f"Direct ECS animation clip ({info.get('duration', 0):.2f}s)",
        )
        return {"imported_count": 1, "titles": [entry["title"]]}

    # Stream uploaded file to disk in 1MB chunks so large 200MB-500MB dance pack ZIPs don't bloat RAM
    tmp_dir = Path(tempfile.mkdtemp(prefix="sf_dance_"))
    in_path = tmp_dir / Path(fname).name
    with open(in_path, "wb") as out_f:
        while True:
            chunk = await file.read(1024 * 1024)
            if not chunk:
                break
            out_f.write(chunk)

    if ext == ".zip":
        # Check if ZIP is a StarResonanceTools / Unified dance resource pack (e.g. Snow Halation, Natsuiro, DSOM)
        if game_env.is_dance_resource_pack_zip(in_path):
            def run_install_pack(emit):
                try:
                    emit(f"Detected Dance Resource Pack: {fname}")
                    res = game_env.install_dance_resource_pack_zip(root, in_path, emit=emit)
                    emit(
                        f"Installed '{res['title']}' ({res['files_extracted']} files, {res['total_mb']} MB). "
                        "Press F4 in-game to refresh the Dance Menu!"
                    )
                    return res
                finally:
                    shutil.rmtree(tmp_dir, ignore_errors=True)
            job_id = _start_job(f"Installing {fname}", run_install_pack)
            return {"job_id": job_id, "dance_resource_pack": True}

        # Otherwise check if ZIP contains .bpsrdance, .vmd, .vpd, or .fbx
        with zipfile.ZipFile(in_path, "r") as zf:
            names = [n.lower() for n in zf.namelist() if not n.endswith("/")]
            if "manifest.json" in names:
                imported = []
                manifest = json.loads(zf.read("manifest.json").decode("utf-8"))
                dances = manifest.get("dances") or manifest.get("entries") or []
                for d in dances:
                    blob_name = d.get("blob_file") or d.get("filename")
                    if blob_name and blob_name in zf.namelist():
                        entry = core.add_dance_to_library(
                            title=d.get("title", Path(blob_name).stem),
                            blob=zf.read(blob_name),
                            source_label=f"pack:{fname}",
                            notes=d.get("notes", ""),
                        )
                        imported.append(entry["title"])
                return {"imported_count": len(imported), "titles": imported[:20]}
            vmd_items = [i for i in zf.infolist() if not i.is_dir() and i.filename.lower().endswith((".vmd", ".vpd"))]
            fbx_items = [i for i in zf.infolist() if not i.is_dir() and i.filename.lower().endswith(".fbx")]
            if vmd_items:
                # Prefer a dance VMD over a camera/lip VMD when a ZIP ships multiple files
                chosen = vmd_items[0]
                for item in vmd_items:
                    p_tmp = tmp_dir / Path(item.filename).name
                    p_tmp.write_bytes(zf.read(item))
                    pk = stellar_mmd.peek_mmd_file(p_tmp)
                    if pk.get("kind") in ("Dance", "Pose"):
                        chosen = item
                        break
                ext = Path(chosen.filename).suffix.lower()
                in_path = tmp_dir / Path(chosen.filename).name
                in_path.write_bytes(zf.read(chosen))
            elif fbx_items:
                ext = ".fbx"
                in_path = tmp_dir / Path(fbx_items[0].filename).name
                in_path.write_bytes(zf.read(fbx_items[0]))
            else:
                raise HTTPException(400, "ZIP must contain a .vmd, .vpd, .fbx, or .bpsrdance pack.")

    if ext not in (".fbx", ".vmd", ".vpd"):
        raise HTTPException(400, f"Unsupported dance format '{ext}'. Supported: .bpsrdance, .ecsblob, .vmd, .vpd, .fbx, .zip")

    def run_convert(emit):
        title = in_path.stem
        out_blob = tmp_dir / f"{title}.ecsblob"
        if ext in (".vmd", ".vpd"):
            pk = stellar_mmd.peek_mmd_file(in_path)
            if pk.get("kind") == "Camera":
                raise ValueError(
                    f"'{in_path.name}' is an MMD Camera track ({pk.get('camera_keys', 0)} camera keys, 0 bone keys). "
                    "Import camera VMDs in the MMD Studio -> Camera Track section instead!"
                )
            tpose_deg = 30.0 if pk.get("tpose_hint") else 0.0
            if tpose_deg > 0:
                emit(f"Auto-detected T-pose source VMD (arm angle {pk.get('arm_angle_deg')}°) — applying +30° arm rest tilt!")
            bake_res = stellar_mmd.convert_mmd_to_ecsblob(
                root,
                in_path,
                out_blob,
                body_type="female",
                fps=30.0,
                tpose_deg=tpose_deg,
                skirt_strength=0.8,
                skirt_dynamic=True,
                progress_cb=emit,
            )
            dur = float(bake_res.get("verified_duration", bake_res.get("duration", 0.0)))
            notes = (
                f"Stellar Native MMD ({ext.upper()}, {dur:.2f}s, "
                f"{bake_res.get('bones_keyed', 0)} bones + {bake_res.get('skirt_chains', 0)} skirt chains)"
            )
        else:
            import bake_ecs_dance as baker
            emit(f"Converting FBX ({in_path.name}) to BPSR .ecsblob...")
            bake_res = baker.bake_any_fbx_to_ecsblob(in_path, out_blob, game_root=root, progress_cb=emit)
            dur = float(bake_res.get("duration", 0.0))
            notes = f"Converted from FBX ({dur:.2f}s)"

        blob = out_blob.read_bytes()
        entry = core.add_dance_to_library(
            title=title,
            blob=blob,
            source_label=f"stellar:{in_path.name}" if ext in (".vmd", ".vpd") else f"convert:{in_path.name}",
            notes=notes,
        )
        emit(f"Added '{entry['title']}' ({dur:.2f}s) to Dance Library!")
        return {"imported_count": 1, "titles": [entry["title"]], "duration": dur}

    return {"job_id": _start_job(f"Converting {in_path.name} ({ext.upper()})", run_convert)}


class EmoteAddSlotReq(BaseModel):
    source_type: str = "library"  # "library" or "ingame"
    source_id: str
    title: Optional[str] = None
    is_loop: bool = True


@app.get("/api/emotes/custom-slots")
def api_emotes_custom_slots():
    try:
        return {"slots": cloud_outfits_pack.list_custom_emote_slots(game_root=get_game_root())}
    except Exception as e:
        raise HTTPException(500, str(e))


@app.post("/api/emotes/add-slot")
def api_emote_add_slot(req: EmoteAddSlotReq):
    root = get_game_root()
    if not root or not (root / "BPSR_Data").is_dir():
        raise HTTPException(400, "Select a valid BPSR game folder first.")
    if cloud_outfits_pack.is_bpsr_running():
        raise HTTPException(409, "Close BPSR.exe before adding a standalone custom emote slot.")

    def run(emit):
        if req.source_type == "library":
            entry, blob = core.read_library_blob(req.source_id)
            title = (req.title or "").strip() or entry.get("title") or "Custom Emote"
        else:
            src_bh_s, src_clip = req.source_id.split("::", 1)
            src_bh = int(src_bh_s)
            emit(f"Extracting in-game emote {src_clip}...")
            blob = core.extract_stock_emote_blob(root, src_bh, src_clip)
            title = (req.title or "").strip() or core.get_emote_display_name(src_clip)
        return cloud_outfits_pack.add_local_emote_slot(
            game_root=root,
            ecsblob_bytes=blob,
            title=title,
            is_loop=req.is_loop,
            progress_cb=emit,
        )

    return {"job_id": _start_job("Adding Standalone Custom Emote Slot", run)}


@app.delete("/api/emotes/custom-slots/{action_id}")
def api_emote_delete_slot(action_id: int):
    root = get_game_root()
    if not root or not (root / "BPSR_Data").is_dir():
        raise HTTPException(400, "Select a valid BPSR game folder first.")
    if cloud_outfits_pack.is_bpsr_running():
        raise HTTPException(409, "Close BPSR.exe before removing a standalone custom emote slot.")

    def run(emit):
        return cloud_outfits_pack.remove_local_emote_slot(root, action_id, progress_cb=emit)

    return {"job_id": _start_job(f"Removing Custom Emote #{action_id}", run)}


class EmoteSwapReq(BaseModel):
    target_bundle_hash: int
    target_clip_name: str
    source_type: str  # "library" or "ingame"
    source_id: str    # library entry id OR "bundleHash::clipName"


@app.post("/api/emotes/swap")
def api_emote_swap(req: EmoteSwapReq):
    root = get_game_root()
    def run(emit):
        st = core.load_state()
        ov_all = st.get("overrides", {})
        bkey = str(req.target_bundle_hash)
        b_ov = dict(ov_all.get(bkey, {}))

        if req.source_type == "library":
            entry_id = req.source_id
        else:
            src_bh_s, src_clip = req.source_id.split("::", 1)
            src_bh = int(src_bh_s)
            emit(f"Extracting in-game emote {src_clip}...")
            blob = core.extract_stock_emote_blob(root, src_bh, src_clip)
            entry = core.add_dance_to_library(
                title=f"In-Game: {core.get_emote_display_name(src_clip)}",
                blob=blob,
                source_label=f"stock:{src_clip}",
            )
            entry_id = entry["id"]

        b_ov[req.target_clip_name] = entry_id
        slot_to_blob = {sname: core.read_library_blob(eid)[1] for sname, eid in b_ov.items()}
        emit(f"Applying emote swap to {req.target_clip_name}...")
        res = core.apply_bundle_overrides(
            root, req.target_bundle_hash, slot_to_blob,
            preserve_clip_hash=True, force_loop_flag=True, progress_cb=emit,
        )
        ov_all[bkey] = b_ov
        st["overrides"] = ov_all
        core.save_state(st)
        return res
    return {"job_id": _start_job(f"Swapping Emote -> {req.target_clip_name}", run)}


class EmoteRestoreReq(BaseModel):
    bundle_hash: Optional[int] = None


@app.post("/api/emotes/restore")
def api_emote_restore(req: EmoteRestoreReq):
    root = get_game_root()
    def run(emit):
        st = core.load_state()
        ov_all = st.get("overrides", {})
        bhs = [req.bundle_hash] if req.bundle_hash else [int(k) for k in list(ov_all.keys()) if k.isdigit()]
        restored = 0
        for bh in bhs:
            bak = core.get_backup_path(bh)
            if bak.exists():
                core.apply_bundle_overrides(root, bh, {}, sync_camera_duration=True, progress_cb=emit)
                emit(f"Restored bundle {bh} to stock.")
                restored += 1
            ov_all.pop(str(bh), None)
        st["overrides"] = ov_all
        core.save_state(st)
        return {"restored": restored}
    return {"job_id": _start_job("Restoring Emotes & Animations to Stock", run)}


# Attack Animation Studio endpoints
@app.get("/api/attacks/{class_id}")
def api_class_attacks(class_id: str):
    root = get_game_root()
    cfg = atk.PLAYABLE_CLASSES.get(class_id)
    if not cfg:
        raise HTTPException(404, "Unknown class")
    bh = cfg["anim_bundle"]
    clips = []
    try:
        for e in core.list_bundle_emotes(root, bh):
            cname = e.name if hasattr(e, "name") else e["name"]
            clips.append({
                "clip_name": cname,
                "short_name": cname.replace(f"as_f_{class_id}_", ""),
                "duration": round(float(e.duration), 2),
                "is_key": cname in cfg.get("key_attacks", []),
            })
        clips.sort(key=lambda c: (not c["is_key"], c["short_name"]))
    except Exception:
        pass
    return {
        "class_id": class_id,
        "label": cfg["label"],
        "anim_bundle": bh,
        "clips": clips,
        "styles": [
            {"id": "aerial_spin_360", "label": "360° Aerial Spin", "desc": "Smooth airborne 360° spin cast/slash"},
            {"id": "whirlwind_720", "label": "720° Whirlwind Spin", "desc": "High-energy double spin flourish"},
            {"id": "levitation_cast", "label": "Floating Levitation", "desc": "Graceful airborne hover cast"},
            {"id": "acrobatic_vault", "label": "Acrobatic Vault", "desc": "Dynamic leaping flip"},
            {"id": "backflip_360", "label": "360° Mid-Air Backflip", "desc": "Airborne backflip timed to exact attack length"},
            {"id": "anime_whip_hitstop", "label": "Snappy Anime Hitstop", "desc": "Punchy impact curve with exact duration"},
            {"id": "mirrored_stance", "label": "Mirrored Stance", "desc": "Crisp left/right handedness mirror"},
        ],
        "combo_packs": [
            {"id": "acrobatic_anime", "label": "Anime Acrobatic Combo Pack", "desc": "Mix of spins, levitation, vaults & hitstop across all key skills"},
            {"id": "cross_class_replace", "label": "Cross-Class Full Swap Pack", "desc": "Replaces attacks with stylish animations borrowed from other classes"},
            {"id": "arcane_levitation", "label": "Arcane Levitation Pack", "desc": "Hovering aerial cast animations across your kit"},
            {"id": "whirlwind_blademaster", "label": "Whirlwind Spin Pack", "desc": "360° & 720° spin flourishes on every strike"},
        ],
        "mesh_morphs": [
            {"id": mid, "label": mcfg["label"], "desc": mcfg["description"]}
            for mid, mcfg in atk.MESH_MORPH_PRESETS.items()
        ],
    }


class AttackStyleReq(BaseModel):
    class_id: str
    clip_name: str
    style_id: str


@app.post("/api/attacks/apply-style")
def api_attack_style(req: AttackStyleReq):
    root = get_game_root()
    cfg = atk.PLAYABLE_CLASSES[req.class_id]
    bh = cfg["anim_bundle"]
    def run(emit):
        if req.style_id == "backflip_360":
            blob = atk.build_athletic_backflip_ecs_blob(bh, req.clip_name, game_root=root, progress_cb=emit)
        else:
            blob = atk.build_stylized_attack_blob(bh, req.clip_name, req.style_id, game_root=root, progress_cb=emit)
        entry = core.add_dance_to_library(
            title=f"ATK [{req.class_id}] {req.clip_name} ({req.style_id})",
            blob=blob, source_label=f"atk_style:{req.style_id}",
        )
        st = core.load_state()
        ov_all = st.get("overrides", {})
        b_ov = dict(ov_all.get(str(bh), {}))
        b_ov[req.clip_name] = entry["id"]
        slot_to_blob = {sn: core.read_library_blob(eid)[1] for sn, eid in b_ov.items()}
        res = core.apply_bundle_overrides(root, bh, slot_to_blob, preserve_clip_hash=True, force_loop_flag=True, sync_camera_duration=False, progress_cb=emit)
        ov_all[str(bh)] = b_ov
        st["overrides"] = ov_all
        core.save_state(st)
        return res
    return {"job_id": _start_job(f"Styling Attack {req.clip_name}", run)}


class AttackSwapReq(BaseModel):
    target_class_id: str
    target_clip_name: str
    source_class_id: str
    source_clip_name: str


@app.post("/api/attacks/swap-clip")
def api_attack_swap_clip(req: AttackSwapReq):
    """Replace any attack animation with ANY other class's attack animation (exact 1:1 duration match!)."""
    root = get_game_root()
    t_cfg = atk.PLAYABLE_CLASSES.get(req.target_class_id)
    s_cfg = atk.PLAYABLE_CLASSES.get(req.source_class_id)
    if not t_cfg or not s_cfg:
        raise HTTPException(404, "Unknown class")
    t_bh, s_bh = t_cfg["anim_bundle"], s_cfg["anim_bundle"]

    def run(emit):
        blob = atk.build_length_matched_swap_blob(
            source_bundle_hash=s_bh,
            source_clip_name=req.source_clip_name,
            target_bundle_hash=t_bh,
            target_clip_name=req.target_clip_name,
            game_root=root,
            progress_cb=emit,
        )
        entry = core.add_dance_to_library(
            title=f"SWAP [{req.target_class_id}] {req.target_clip_name} <- {req.source_clip_name}",
            blob=blob, source_label=f"atk_swap:{req.source_clip_name}",
        )
        st = core.load_state()
        ov_all = st.get("overrides", {})
        b_ov = dict(ov_all.get(str(t_bh), {}))
        b_ov[req.target_clip_name] = entry["id"]
        slot_to_blob = {sn: core.read_library_blob(eid)[1] for sn, eid in b_ov.items()}
        res = core.apply_bundle_overrides(
            root, t_bh, slot_to_blob,
            preserve_clip_hash=True, force_loop_flag=True, sync_camera_duration=False, progress_cb=emit,
        )
        ov_all[str(t_bh)] = b_ov
        st["overrides"] = ov_all
        core.save_state(st)
        return res

    return {"job_id": _start_job(f"Swapping {req.target_clip_name} <- {req.source_clip_name}", run)}


class AttackPackReq(BaseModel):
    class_id: str
    pack_id: str


@app.post("/api/attacks/apply-pack")
def api_attack_pack(req: AttackPackReq):
    root = get_game_root()
    return {"job_id": _start_job(f"Applying {req.pack_id} to {req.class_id}", lambda emit: atk.apply_curated_class_combo_pack(root, req.class_id, req.pack_id, progress_cb=emit))}


class AttackMorphReq(BaseModel):
    class_id: str
    morph_id: str


@app.post("/api/attacks/apply-morph")
def api_attack_morph(req: AttackMorphReq):
    root = get_game_root()
    if req.morph_id not in atk.MESH_MORPH_PRESETS:
        raise HTTPException(400, "Unknown mesh morph preset")
    return {"job_id": _start_job(
        f"Sculpting 3D Attack Models ({req.morph_id}) -> {req.class_id}",
        lambda emit: atk.apply_mesh_morph_to_class(root, req.class_id, req.morph_id, progress_cb=emit),
    )}


@app.get("/api/models/attacks/{class_id}")
def api_list_attack_meshes(class_id: str):
    root = get_game_root()
    if not (root / "BPSR_Data").exists():
        return {"meshes": []}
    return {"meshes": model_imp.list_class_attack_meshes(root, class_id)}


@app.post("/api/models/upload-attack-mesh")
async def api_upload_attack_mesh(
    class_id: str = Form(...),
    bundle_hash: int = Form(...),
    scale: float = Form(1.0),
    rot_y: float = Form(0.0),
    model_file: UploadFile = File(...),
):
    root = get_game_root()
    tmp_dir = Path(tempfile.mkdtemp(prefix="sf_atkmesh_"))
    mpath = tmp_dir / (model_file.filename or "attack_model.glb")
    mpath.write_bytes(await model_file.read())

    def run(emit):
        return model_imp.inject_custom_attack_mesh(
            game_root=root,
            class_id=class_id,
            bundle_hash=int(bundle_hash),
            model_path=mpath,
            scale_mult=float(scale),
            rot_xyz=(0.0, float(rot_y), 0.0),
            progress_cb=emit,
        )
    return {"job_id": _start_job(f"Injecting 3D Attack Model ({mpath.name})", run)}


# ===========================================================================
# 3. CUSTOM HUD SKIN & CLUTTER TOGGLES ENDPOINTS
# ===========================================================================

@app.get("/api/hud/slots")
def api_hud_slots():
    slots = []
    for sid, spec in custom_eng.HUD_SLOT_SPECS.items():
        fpath = ui_tools.SKIN_ASSETS_DIR / spec["target_file"]
        slots.append({
            "id": sid,
            "label": spec["label"],
            "desc": spec["desc"],
            "size": spec["size"],
            "toggle_key": spec["toggle_key"],
            "preview_url": f"/api/hud/preview/{sid}?t={int(fpath.stat().st_mtime) if fpath.exists() else 0}",
        })
    clutter_meta = [
        ("hide_quest_tracker", "Hide Quest Tracker (Left Panel)"),
        ("hide_zone_line", "Hide Zone / Channel Line Indicator"),
        ("hide_bottom_hotkeys", "Hide Bottom Hotkey Legend"),
        ("hide_bottom_action_btns", "Hide Bottom-Right Action Buttons"),
        ("hide_uid_network", "Hide UID / Ping / Level Watermark"),
        ("hide_minimap", "Hide Minimap"),
        ("hide_chat", "Hide Chat Box"),
        ("hide_consumables", "Hide Consumable Quick-Item Bar"),
        ("hide_top_right_icons", "Hide Top-Right Menu Icons"),
    ]
    st = ui_tools.get_hud_skin_status()
    return {
        "slots": slots,
        "clutter": [{"id": k, "label": lbl, "checked": bool(st.get("hide_toggles", {}).get(k, False))} for k, lbl in clutter_meta],
        "skin_toggles": st.get("skin_toggles", ui_tools.DEFAULT_SKIN_TOGGLES),
    }


@app.get("/api/hud/preview/{slot_id}")
def api_hud_preview(slot_id: str):
    spec = custom_eng.HUD_SLOT_SPECS.get(slot_id)
    if not spec:
        raise HTTPException(404, "Unknown HUD slot")
    p = ui_tools.SKIN_ASSETS_DIR / spec["target_file"]
    if not p.exists():
        p = ASSETS_DIR / "hud_defaults" / spec["target_file"]
    if not p.exists():
        raise HTTPException(404, "Preview not found")
    return FileResponse(str(p), media_type="image/png")


@app.post("/api/hud/upload/{slot_id}")
async def api_hud_upload(slot_id: str, file: UploadFile = File(...)):
    tmp = Path(tempfile.mktemp(suffix=Path(file.filename or "img.png").suffix or ".png"))
    try:
        tmp.write_bytes(await file.read())
        return custom_eng.upload_custom_hud_image(slot_id, tmp)
    finally:
        if tmp.exists():
            tmp.unlink()


@app.post("/api/hud/reset-slot/{slot_id}")
def api_hud_reset_slot(slot_id: str):
    custom_eng.reset_hud_slot_to_default(ASSETS_DIR, slot_id)
    return {"reset": slot_id}


class HudApplyReq(BaseModel):
    skin_options: dict[str, bool]
    hide_toggles: dict[str, bool]


@app.post("/api/hud/apply")
def api_hud_apply(req: HudApplyReq):
    root = get_game_root()
    def run(emit):
        return ui_tools.apply_celestial_hud_skin(
            game_root=root,
            skin_boss_bar=bool(req.skin_options.get("skin_boss_bar", True)),
            skin_player_party_bars=bool(req.skin_options.get("skin_party_bars", True)),
            skin_options=req.skin_options,
            hide_toggles=req.hide_toggles,
            progress_cb=emit,
        )
    return {"job_id": _start_job("Applying Custom HUD Skin & Toggles", run)}


@app.post("/api/hud/restore")
def api_hud_restore():
    root = get_game_root()
    return {"job_id": _start_job("Restoring Stock HUD", lambda emit: ui_tools.restore_stock_hud(root, progress_cb=emit))}


# ===========================================================================
# 4. COLOR WHEEL & PRESETS STUDIO (WEAPONS + PARTICLES)
# ===========================================================================

USER_COLOR_PRESETS_PATH = core.APP_DATA_DIR / "user_color_presets.json"


def _load_user_color_presets() -> dict:
    try:
        if USER_COLOR_PRESETS_PATH.exists():
            data = json.loads(USER_COLOR_PRESETS_PATH.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return {
                    "weapon": list(data.get("weapon") or []),
                    "vfx": list(data.get("vfx") or []),
                }
    except Exception:
        pass
    return {"weapon": [], "vfx": []}


def _save_user_color_presets(data: dict) -> None:
    USER_COLOR_PRESETS_PATH.parent.mkdir(parents=True, exist_ok=True)
    USER_COLOR_PRESETS_PATH.write_text(
        json.dumps(
            {
                "weapon": list(data.get("weapon") or []),
                "vfx": list(data.get("vfx") or []),
            },
            indent=2,
        ),
        encoding="utf-8",
    )


def _norm_hex(val: str, fallback: str) -> str:
    s = str(val or "").strip().lower()
    if not s.startswith("#"):
        s = "#" + s
    if len(s) == 7 and all(c in "0123456789abcdef" for c in s[1:]):
        return s
    return fallback


@app.get("/api/colors/presets")
def api_color_presets():
    user_data = _load_user_color_presets()
    vfx = []
    for k, v in atk.VFX_THEMES.items():
        if k.startswith("_"):
            continue
        rgb = v.get("rgb") or (0.35, 0.78, 1.0)
        acc = v.get("accent_rgb") or rgb
        vfx.append({
            "id": k,
            "label": v["label"].split("—")[0].strip(),
            "full_label": v["label"],
            "desc": v.get("description", ""),
            "primary_hex": "#{:02x}{:02x}{:02x}".format(*(int(min(1, max(0, c)) * 255) for c in rgb)),
            "accent_hex": "#{:02x}{:02x}{:02x}".format(*(int(min(1, max(0, c)) * 255) for c in acc)),
            "is_custom": False,
        })
    for up in user_data.get("vfx", []):
        if isinstance(up, dict) and up.get("id"):
            vfx.append({
                "id": str(up["id"]),
                "label": str(up.get("label") or "Saved"),
                "full_label": str(up.get("label") or "Saved"),
                "desc": "",
                "primary_hex": _norm_hex(up.get("primary_hex"), "#0a38fa"),
                "accent_hex": _norm_hex(up.get("accent_hex"), "#61e0ff"),
                "size_mult": float(up.get("size_mult", 1.30)),
                "density_mult": float(up.get("density_mult", 1.65)),
                "is_custom": True,
            })

    wp = []
    for k, v in atk.WEAPON_SKIN_PRESETS.items():
        if k.startswith("_"):
            continue
        bl = v.get("body_lift")
        body = bl[2] if bl else (0.85, 0.88, 0.95)
        trim = v.get("trim_green") or (0.85, 0.78, 0.55)
        acc = v.get("accent_blue") or (0.2, 0.55, 1.0)
        glow = v.get("fx_color") or acc
        wp.append({
            "id": k,
            "label": v["label"].split("—")[0].strip(),
            "full_label": v["label"],
            "desc": v.get("description", ""),
            "body_hex": "#{:02x}{:02x}{:02x}".format(*(int(min(1, max(0, c)) * 255) for c in body)),
            "trim_hex": "#{:02x}{:02x}{:02x}".format(*(int(min(1, max(0, c)) * 255) for c in trim)),
            "accent_hex": "#{:02x}{:02x}{:02x}".format(*(int(min(1, max(0, c)) * 255) for c in acc)),
            "glow_hex": "#{:02x}{:02x}{:02x}".format(*(int(min(1, max(0, c)) * 255) for c in glow)),
            "is_custom": False,
        })
    for up in user_data.get("weapon", []):
        if isinstance(up, dict) and up.get("id"):
            wp.append({
                "id": str(up["id"]),
                "label": str(up.get("label") or "Saved"),
                "full_label": str(up.get("label") or "Saved"),
                "desc": "",
                "body_hex": _norm_hex(up.get("body_hex"), "#edf5ff"),
                "trim_hex": _norm_hex(up.get("trim_hex"), "#d8e4ff"),
                "accent_hex": _norm_hex(up.get("accent_hex"), "#1258e0"),
                "glow_hex": _norm_hex(up.get("glow_hex"), "#40d9ff"),
                "body_brightness": float(up.get("body_brightness", 0.78)),
                "glow_intensity": float(up.get("glow_intensity", 3.2)),
                "is_custom": True,
            })
    return {"vfx_presets": vfx, "weapon_presets": wp}


class SaveColorPresetReq(BaseModel):
    mode: str = "weapon"  # "weapon" | "vfx"
    label: Optional[str] = None
    body_hex: Optional[str] = None
    trim_hex: Optional[str] = None
    accent_hex: Optional[str] = None
    glow_hex: Optional[str] = None
    body_brightness: Optional[float] = 0.78
    glow_intensity: Optional[float] = 3.2
    primary_hex: Optional[str] = None
    size_mult: Optional[float] = 1.30
    density_mult: Optional[float] = 1.65


@app.post("/api/colors/presets/save")
def api_save_color_preset(req: SaveColorPresetReq):
    mode = "vfx" if req.mode == "vfx" else "weapon"
    data = _load_user_color_presets()
    pid = f"user_{mode}_{int(time.time() * 1000)}_{uuid.uuid4().hex[:6]}"
    if mode == "weapon":
        entry = {
            "id": pid,
            "label": (req.label or "").strip() or "Custom Weapon",
            "body_hex": _norm_hex(req.body_hex, "#edf5ff"),
            "trim_hex": _norm_hex(req.trim_hex, "#d8e4ff"),
            "accent_hex": _norm_hex(req.accent_hex, "#1258e0"),
            "glow_hex": _norm_hex(req.glow_hex, "#40d9ff"),
            "body_brightness": float(req.body_brightness if req.body_brightness is not None else 0.78),
            "glow_intensity": float(req.glow_intensity if req.glow_intensity is not None else 3.2),
        }
        data["weapon"].append(entry)
    else:
        entry = {
            "id": pid,
            "label": (req.label or "").strip() or "Custom VFX",
            "primary_hex": _norm_hex(req.primary_hex, "#0a38fa"),
            "accent_hex": _norm_hex(req.accent_hex, "#61e0ff"),
            "size_mult": float(req.size_mult if req.size_mult is not None else 1.30),
            "density_mult": float(req.density_mult if req.density_mult is not None else 1.65),
        }
        data["vfx"].append(entry)
    _save_user_color_presets(data)
    res = api_color_presets()
    res["saved"] = entry
    return res


@app.delete("/api/colors/presets/{mode}/{preset_id}")
def api_delete_color_preset(mode: str, preset_id: str):
    key = "vfx" if mode == "vfx" else "weapon"
    data = _load_user_color_presets()
    before = len(data.get(key, []))
    data[key] = [p for p in data.get(key, []) if str(p.get("id")) != preset_id]
    if len(data[key]) != before:
        _save_user_color_presets(data)
    return api_color_presets()


class CustomVfxReq(BaseModel):
    class_id: str
    preset_id: Optional[str] = None
    primary_hex: str = "#0a38fa"
    accent_hex: str = "#61e0ff"
    hdr_boost: float = 1.40
    size_mult: float = 1.25
    density_mult: float = 1.60
    core_only: bool = False


@app.post("/api/colors/apply-vfx")
def api_apply_vfx(req: CustomVfxReq):
    root = get_game_root()
    if req.preset_id and req.preset_id in atk.VFX_THEMES:
        return {"job_id": _start_job(
            f"Applying VFX Theme ({req.preset_id}) -> {req.class_id}",
            lambda emit: atk.apply_vfx_theme_to_class(
                root, req.class_id, req.preset_id,
                core_only=req.core_only, custom_size_mult=req.size_mult,
                custom_density_mult=req.density_mult, progress_cb=emit,
            ),
        )}
    return {"job_id": _start_job(
        f"Applying Custom Particle Colors -> {req.class_id}",
        lambda emit: custom_eng.apply_custom_vfx_color(
            root, req.class_id, req.primary_hex, req.accent_hex,
            hdr_boost=req.hdr_boost, size_mult=req.size_mult,
            density_mult=req.density_mult, core_only=req.core_only, progress_cb=emit,
        ),
    )}


@app.get("/api/colors/weapons/{class_id}")
def api_color_weapons(class_id: str):
    root = get_game_root()
    return {"weapons": custom_eng.list_class_weapon_skins(root, class_id)}


class CustomWeaponColorReq(BaseModel):
    class_id: str
    tiers: Optional[list[int]] = None
    preset_id: Optional[str] = None
    body_hex: str = "#edf5ff"
    trim_hex: str = "#d8e4ff"
    accent_hex: str = "#1258e0"
    glow_hex: str = "#40d9ff"
    body_brightness: float = 0.78
    glow_intensity: float = 3.2
    include_vfx: bool = True


@app.post("/api/colors/apply-weapon")
def api_apply_weapon_color(req: CustomWeaponColorReq):
    root = get_game_root()
    want_tiers = req.tiers if req.tiers else [14]
    skin_label = (
        "All Weapons" if len(want_tiers) > 1
        else custom_eng.get_weapon_tier_display_name(root, req.class_id, want_tiers[0])
    )
    if req.preset_id and req.preset_id in atk.WEAPON_SKIN_PRESETS:
        return {"job_id": _start_job(
            f"Applying {req.preset_id} -> {skin_label}",
            lambda emit: atk.apply_weapon_skin_preset(
                root, req.class_id, req.preset_id, tiers=want_tiers, include_vfx=req.include_vfx, progress_cb=emit,
            ),
        )}
    return {"job_id": _start_job(
        f"Applying Custom Colors -> {skin_label}",
        lambda emit: custom_eng.apply_custom_weapon_color(
            root, req.class_id, req.body_hex, req.trim_hex, req.accent_hex, req.glow_hex,
            body_brightness=req.body_brightness, glow_intensity=req.glow_intensity,
            include_vfx=req.include_vfx, tiers=want_tiers, progress_cb=emit,
        ),
    )}


class RestoreClassReq(BaseModel):
    class_id: str


@app.post("/api/colors/restore-class")
def api_restore_class(req: RestoreClassReq):
    root = get_game_root()
    def run(emit):
        r1 = atk.restore_class_vfx(root, req.class_id, progress_cb=emit)
        # Restore ALL weapon tiers (01..14) + aura VFX for that class!
        disc = atk.discover_class_weapon_bundles(root, req.class_id, tiers=list(range(1, 15)))
        restored_wp = 0
        for _, bh in disc.get("weapon_materials", []) + disc.get("vfx_prefabs", []) + disc.get("vfx_ext_materials", []):
            bak = core.get_backup_path(bh)
            if bak.exists():
                loc = core.locate_bundle(root, bh)
                core._write_bundle_bytes(loc, bak.read_bytes())
                restored_wp += 1
        emit(f"Restored {restored_wp} weapon material/aura bundle(s) across all tiers.")
        return {"vfx": r1, "weapons_restored": restored_wp}
    return {"job_id": _start_job(f"Restoring Stock Colors & VFX for {req.class_id}", run)}


# ===========================================================================
# 5. CUSTOM 3D MODELS STUDIO (WEAPONS + COMPANION PET)
# ===========================================================================

@app.get("/api/models/weapons/{class_id}")
def api_list_weapons(class_id: str):
    root = get_game_root()
    if not (root / "BPSR_Data").exists():
        return {"weapons": []}
    return {"weapons": model_imp.list_class_weapons_for_model_swap(root, class_id)}


@app.post("/api/models/upload-weapon")
async def api_upload_weapon_model(
    class_id: str = Form(...),
    tier: int = Form(...),
    scale: float = Form(1.0),
    rot_x: float = Form(0.0),
    rot_y: float = Form(0.0),
    rot_z: float = Form(0.0),
    auto_align: bool = Form(True),
    model_file: UploadFile = File(...),
    texture_file: Optional[UploadFile] = File(None),
):
    root = get_game_root()
    work_dir = core.APP_DATA_DIR / "uploads"
    work_dir.mkdir(parents=True, exist_ok=True)
    mpath = work_dir / f"wp_{int(time.time())}_{Path(model_file.filename or 'model.glb').name}"
    mpath.write_bytes(await model_file.read())
    tpath = None
    if texture_file and texture_file.filename:
        tpath = work_dir / f"wptex_{int(time.time())}_{Path(texture_file.filename).name}"
        tpath.write_bytes(await texture_file.read())

    return {"job_id": _start_job(
        f"Injecting 3D Weapon Model ({mpath.name})",
        lambda emit: model_imp.inject_custom_weapon_model(
            root, class_id, int(tier), mpath, texture_path=tpath,
            scale_mult=float(scale), rot_xyz=(float(rot_x), float(rot_y), float(rot_z)),
            auto_align=bool(auto_align), progress_cb=emit,
        ),
    )}


@app.post("/api/models/upload-pet")
async def api_upload_pet_model(
    scale: float = Form(1.0),
    rot_x: float = Form(0.0),
    rot_y: float = Form(0.0),
    rot_z: float = Form(0.0),
    model_file: UploadFile = File(...),
    texture_file: Optional[UploadFile] = File(None),
):
    root = get_game_root()
    work_dir = core.APP_DATA_DIR / "uploads"
    work_dir.mkdir(parents=True, exist_ok=True)
    mpath = work_dir / f"pet_{int(time.time())}_{Path(model_file.filename or 'pet.glb').name}"
    mpath.write_bytes(await model_file.read())
    tpath = None
    if texture_file and texture_file.filename:
        tpath = work_dir / f"pettex_{int(time.time())}_{Path(texture_file.filename).name}"
        tpath.write_bytes(await texture_file.read())

    return {"job_id": _start_job(
        f"Injecting Custom 3D Pet ({mpath.name})",
        lambda emit: model_imp.inject_custom_pet_model(
            root, mpath, texture_path=tpath,
            scale_mult=float(scale), rot_xyz=(float(rot_x), float(rot_y), float(rot_z)),
            progress_cb=emit,
        ),
    )}


class RestoreModelReq(BaseModel):
    key: Optional[str] = None


@app.post("/api/models/restore")
def api_restore_models(req: RestoreModelReq):
    root = get_game_root()
    return {"job_id": _start_job("Restoring Stock 3D Models", lambda emit: model_imp.restore_custom_models(root, key=req.key, progress_cb=emit))}


# ===========================================================================
# 6. STELLAR MMD STUDIO (NATIVE VMD/VPD CONVERTER + MMD CAMERA PLAYER)
# ===========================================================================

@app.get("/api/mmd/status")
def api_mmd_status():
    cli_ok = False
    cli_path = ""
    try:
        p = stellar_mmd.locate_stellar_vmd_cli()
        cli_ok = p.is_file()
        cli_path = str(p)
    except Exception:
        pass
    return {
        "cli_ready": cli_ok,
        "cli_path": cli_path,
        "cameras": stellar_mmd.list_saved_camera_tracks(),
    }


@app.post("/api/mmd/peek")
async def api_mmd_peek(file: UploadFile = File(...)):
    """Inspect a .vmd or .vpd file to classify it (Dance/FaceLip/Camera/Pose) and detect T-pose arms."""
    fname = file.filename or "motion.vmd"
    data = await file.read()
    tmp_dir = Path(tempfile.mkdtemp(prefix="sf_mmd_peek_"))
    p = tmp_dir / Path(fname).name
    p.write_bytes(data)
    try:
        return stellar_mmd.peek_mmd_file(p)
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


@app.post("/api/mmd/convert")
async def api_mmd_convert(
    file: UploadFile = File(...),
    title: str = Form(""),
    body_type: str = Form("female"),
    fps: float = Form(30.0),
    tpose_deg: float = Form(0.0),
    skirt_strength: float = Form(0.8),
    skirt_mode: str = Form("dynamic"),
    skirt_shared: bool = Form(False),
    no_ik: bool = Form(False),
    looped: bool = Form(True),
    start_frame: str = Form(""),
    end_frame: str = Form(""),
    layer_file: Optional[UploadFile] = File(None),
    pmx_file: Optional[UploadFile] = File(None),
    auto_apply_slot: str = Form(""),
):
    """Full-control Stellar Native MMD converter (.vmd / .vpd + optional layer VMD + custom PMX -> Global .ecsblob)."""
    root = get_game_root()
    tmp_dir = Path(tempfile.mkdtemp(prefix="sf_mmd_conv_"))
    fname = Path(file.filename or "motion.vmd").name
    in_path = tmp_dir / fname
    in_path.write_bytes(await file.read())

    layer_paths: list[Path] = []
    if layer_file and layer_file.filename:
        lp = tmp_dir / f"layer_{Path(layer_file.filename).name}"
        lp.write_bytes(await layer_file.read())
        layer_paths.append(lp)

    pmx_path: Optional[Path] = None
    if pmx_file and pmx_file.filename:
        pp = tmp_dir / f"skel_{Path(pmx_file.filename).name}"
        pp.write_bytes(await pmx_file.read())
        pmx_path = pp

    s_frame = int(start_frame) if start_frame.strip().isdigit() else None
    e_frame = int(end_frame) if end_frame.strip().isdigit() else None
    final_title = title.strip() or in_path.stem

    def run(emit):
        out_blob = tmp_dir / f"{in_path.stem}.ecsblob"
        res = stellar_mmd.convert_mmd_to_ecsblob(
            root,
            in_path,
            out_blob,
            body_type=body_type,
            layer_paths=layer_paths,
            pmx_path=pmx_path,
            fps=float(fps),
            tpose_deg=float(tpose_deg),
            skirt_strength=float(skirt_strength),
            skirt_dynamic=(skirt_mode != "fixed"),
            skirt_shared=bool(skirt_shared),
            start_frame=s_frame,
            end_frame=e_frame,
            no_ik=bool(no_ik),
            looped=bool(looped),
            progress_cb=emit,
        )
        blob = out_blob.read_bytes()
        dur = float(res.get("verified_duration", res.get("duration", 0.0)))
        entry = core.add_dance_to_library(
            title=final_title,
            blob=blob,
            source_label=f"stellar:{fname}",
            notes=(
                f"Stellar MMD ({body_type}, {fps:g} FPS, {dur:.2f}s, "
                f"{res.get('bones_keyed', 0)} bones, {res.get('skirt_chains', 0)} skirt chains"
                f"{f', T-pose +{tpose_deg:g}°' if tpose_deg else ''})"
            ),
        )
        emit(f"Added '{entry['title']}' ({dur:.2f}s) to Dance Library!")

        applied_slot = None
        if auto_apply_slot and "::" in auto_apply_slot:
            bh_s, clip_name = auto_apply_slot.split("::", 1)
            bh = int(bh_s)
            st = core.load_state()
            ov_all = st.get("overrides", {})
            b_ov = dict(ov_all.get(str(bh), {}))
            b_ov[clip_name] = entry["id"]
            slot_to_blob = {sn: core.read_library_blob(eid)[1] for sn, eid in b_ov.items()}
            emit(f"Applying directly to emote slot {clip_name} + syncing Camera Mode duration...")
            core.apply_bundle_overrides(
                root, bh, slot_to_blob,
                preserve_clip_hash=True, force_loop_flag=bool(looped), progress_cb=emit,
            )
            ov_all[str(bh)] = b_ov
            st["overrides"] = ov_all
            core.save_state(st)
            applied_slot = clip_name

        return {
            "entry": entry,
            "summary": {k: v for k, v in res.items() if k != "report"},
            "report": res.get("report", []),
            "applied_slot": applied_slot,
        }

    return {"job_id": _start_job(f"Stellar MMD Bake: {final_title}", run)}


@app.post("/api/mmd/camera/import")
async def api_mmd_camera_import(
    file: UploadFile = File(...),
    fps: float = Form(30.0),
    scale: float = Form(0.0889),
    deploy_now: bool = Form(True),
):
    """Import an MMD Camera .vmd, convert with cut detection + Bezier interpolation, and optionally deploy to Global FreeCam Lua."""
    root = get_game_root()
    fname = Path(file.filename or "camera.vmd").name
    tmp_dir = Path(tempfile.mkdtemp(prefix="sf_mmd_cam_"))
    in_path = tmp_dir / fname
    in_path.write_bytes(await file.read())

    cam_dir = core.APP_DATA_DIR / "mmd_cameras"
    cam_dir.mkdir(parents=True, exist_ok=True)
    safe_stem = "".join(ch if ch.isalnum() or ch in ("-", "_") else "_" for ch in in_path.stem).strip("_") or "mmd_camera"
    out_json = cam_dir / f"{safe_stem}.json"

    try:
        res = stellar_mmd.export_mmd_camera_track(in_path, out_json, fps=float(fps), scale=float(scale))
        deployed = None
        if deploy_now and (root / "BPSR_Data").exists():
            deployed = stellar_mmd.deploy_camera_track_to_lua(root, out_json)
        return {"ok": True, "camera": res, "deployed": deployed, "id": safe_stem}
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


class MmdCameraDeployReq(BaseModel):
    camera_id: str


@app.post("/api/mmd/camera/deploy")
def api_mmd_camera_deploy(req: MmdCameraDeployReq):
    root = get_game_root()
    cam_path = core.APP_DATA_DIR / "mmd_cameras" / f"{req.camera_id}.json"
    if not cam_path.is_file():
        raise HTTPException(404, f"Saved MMD camera '{req.camera_id}' not found.")
    return stellar_mmd.deploy_camera_track_to_lua(root, cam_path)


# ---------------------------------------------------------------------------
# Native Desktop App Window Launcher (Edge App Mode + Fallback)
# ---------------------------------------------------------------------------

def _pick_free_port(preferred: int = 17845) -> int:
    for p in (preferred, 0):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            try:
                s.bind(("127.0.0.1", p))
                return s.getsockname()[1]
            except OSError:
                continue
    return 17845


def _find_app_browser() -> Optional[str]:
    candidates = [
        shutil.which("msedge"),
        r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
        shutil.which("chrome"),
        r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    ]
    for cpath in candidates:
        if cpath and Path(cpath).exists():
            return str(cpath)
    return None


def _terminate_previous_studio_instances() -> None:
    """Ensure only one BPSR_StarForge_Studio.exe runs at a time (cleans up any orphaned background instances)."""
    if sys.platform != "win32" or not getattr(sys, "frozen", False):
        return
    try:
        import ctypes
        my_pid = os.getpid()
        out = subprocess.run(
            ["tasklist", "/FI", "IMAGENAME eq BPSR_StarForge_Studio.exe", "/FO", "CSV", "/NH"],
            capture_output=True, text=True, timeout=6, creationflags=0x08000000,
        ).stdout
        k32 = ctypes.windll.kernel32
        for line in out.splitlines():
            parts = [p.strip().strip('"') for p in line.split('","')]
            if len(parts) >= 2 and parts[0].lower() == "bpsr_starforge_studio.exe":
                try:
                    pid = int(parts[1].replace(",", "").replace(".", ""))
                except ValueError:
                    continue
                if pid != my_pid:
                    h = k32.OpenProcess(0x0001, False, pid)  # PROCESS_TERMINATE
                    if h:
                        try:
                            k32.TerminateProcess(h, 0)
                        finally:
                            k32.CloseHandle(h)
    except Exception:
        pass


def main():
    _terminate_previous_studio_instances()
    start_ts = time.time()
    port = _pick_free_port(17845)
    url = f"http://127.0.0.1:{port}"
    headless = "--headless" in sys.argv

    def launch_window():
        # Wait until local server actually responds before opening browser window
        deadline = time.time() + 12.0
        while time.time() < deadline:
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.4):
                    break
            except OSError:
                time.sleep(0.15)
        browser = _find_app_browser()
        if browser:
            # Use a fresh profile subfolder per build/version so old Edge sessions never hijack the window
            profile_dir = core.APP_DATA_DIR / "ui_profile_v130"
            profile_dir.mkdir(parents=True, exist_ok=True)
            subprocess.Popen(
                [
                    browser,
                    f"--app={url}",
                    "--new-window",
                    "--window-size=1260,820",
                    f"--user-data-dir={profile_dir}",
                    "--disable-extensions",
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        else:
            webbrowser.open(url)

    def _on_ready():
        pass

    if not headless:
        threading.Thread(target=launch_window, daemon=True).start()

    # Auto-exit backend cleanly when the user closes the app window (or if UI never connects)
    def _watchdog():
        global _LAST_UI_PING
        while True:
            time.sleep(3.0)
            now = time.time()
            if _LAST_UI_PING > 0 and (now - _LAST_UI_PING) > 12.0:
                os._exit(0)
            if _LAST_UI_PING == 0 and (now - start_ts) > 35.0:
                os._exit(0)

    if not headless:
        threading.Thread(target=_watchdog, daemon=True).start()

    # Publish Studio's live localhost URL for the in-game F1 Plugin Store handoff
    try:
        gr = get_game_root()
        if gr and (gr / "BPSR_Data").is_dir():
            url_file = gr / "data" / "system" / "services" / "state" / "studio_url.txt"
            url_file.parent.mkdir(parents=True, exist_ok=True)
            url_file.write_text(url, encoding="utf-8")
    except Exception:
        pass

    print(f"BPSR StarForge Studio running at {url}")
    uvicorn.run(app, host="127.0.0.1", port=port, log_config=None, access_log=False)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        import traceback
        log_p = Path.home() / "BPSR_StarForge_crash.log"
        log_p.write_text(traceback.format_exc(), encoding="utf-8")
        raise
