"""Clean public game-environment and pure-Lua pack manager for BPSR StarForge Studio.

Provides read-only game process detection, settings persistence, pure-Lua pack
deployment/removal, stage dance resource pack installation, ReShade preset sync,
and stock game launch. Contains zero memory patching, DLL injection, or
anti-cheat modification code.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path
from typing import Any, Callable, Optional

import reshade_manager

GAME_EXE = "BPSR.exe"

BASE_DIR = Path(sys._MEIPASS) if getattr(sys, "frozen", False) else Path(__file__).resolve().parent
APP_DIR = Path(sys.executable).resolve().parent if getattr(sys, "frozen", False) else BASE_DIR
PACKS_DIR = BASE_DIR / "runtime" / "packs"
STATE_DIR = APP_DIR / "bpsr_mod_data"
SETTINGS_FILE = STATE_DIR / "studio_settings.json"
DEPLOY_MARKER = ".starforge_pack.json"


# ---------------------------------------------------------------------------
# Settings persistence
# ---------------------------------------------------------------------------

def _default_settings() -> dict[str, Any]:
    return {
        "active_pack": "starforge_unified",
        "risk_acknowledged": False,
        "reshade_on_launch": False,
    }


def get_settings() -> dict[str, Any]:
    out = _default_settings()
    if SETTINGS_FILE.is_file():
        try:
            data = json.loads(SETTINGS_FILE.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                for key in out:
                    if key in data:
                        out[key] = data[key]
        except Exception:
            pass
    return out


def update_settings(**kwargs: Any) -> dict[str, Any]:
    st = get_settings()
    allowed = set(_default_settings().keys())
    for k, v in kwargs.items():
        if k in allowed:
            st[k] = v
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    SETTINGS_FILE.write_text(json.dumps(st, indent=2) + "\n", encoding="utf-8")
    return st


def get_reshade_on_launch() -> bool:
    return bool(get_settings().get("reshade_on_launch", False))


def set_reshade_on_launch(enabled: bool) -> bool:
    update_settings(reshade_on_launch=bool(enabled))
    return bool(enabled)


# ---------------------------------------------------------------------------
# Read-only game process detection (no OpenProcess / memory access)
# ---------------------------------------------------------------------------

def _query_running_game_processes() -> list[tuple[int, Optional[Path]]]:
    """Return [(pid, exe_path_or_none), ...] for running BPSR.exe instances."""
    if os.name != "nt":
        return []
    try:
        ps = (
            "Get-CimInstance Win32_Process -Filter \"Name='BPSR.exe'\" "
            "| ForEach-Object { \"$($_.ProcessId)|$($_.ExecutablePath)\" }"
        )
        proc = subprocess.run(
            ["powershell", "-NoProfile", "-Command", ps],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        if proc.returncode == 0:
            rows: list[tuple[int, Optional[Path]]] = []
            for raw in proc.stdout.splitlines():
                line = raw.strip()
                if not line or "|" not in line:
                    continue
                pid_s, path_s = line.split("|", 1)
                if pid_s.isdigit():
                    p = Path(path_s.strip()) if path_s.strip() else None
                    rows.append((int(pid_s), p))
            return rows
    except Exception:
        pass
    return []


def find_game_pid(game_root: Optional[Path] = None) -> Optional[int]:
    rows = _query_running_game_processes()
    if not rows:
        return None
    if game_root is not None:
        target = str(game_root.resolve()).lower()
        for pid, exe_path in rows:
            if exe_path and str(exe_path.parent.resolve()).lower() == target:
                return pid
    return rows[0][0]


def find_running_game_root() -> Optional[Path]:
    for _pid, exe_path in _query_running_game_processes():
        if exe_path and exe_path.is_file() and (exe_path.parent / "BPSR_Data").is_dir():
            return exe_path.parent.resolve()
    return None


# ---------------------------------------------------------------------------
# Pure-Lua pack discovery & deployment
# ---------------------------------------------------------------------------

def list_packs() -> list[dict[str, Any]]:
    packs: list[dict[str, Any]] = []
    if not PACKS_DIR.is_dir():
        return packs
    for child in sorted(PACKS_DIR.iterdir()):
        if not child.is_dir() or not (child / "Lua").is_dir():
            continue
        meta: dict[str, Any] = {
            "id": child.name,
            "name": child.name.replace("_", " ").title(),
            "version": "1.0.0",
            "description": "",
            "mode": "pure_lua",
        }
        pj = child / "pack.json"
        if pj.is_file():
            try:
                loaded = json.loads(pj.read_text(encoding="utf-8"))
                if isinstance(loaded, dict):
                    meta.update(loaded)
                    meta["id"] = child.name
            except Exception:
                pass
        packs.append(meta)
    return packs


def deployed_pack(game_root: Path) -> Optional[str]:
    marker = game_root / "Lua" / DEPLOY_MARKER
    if marker.is_file():
        try:
            data = json.loads(marker.read_text(encoding="utf-8"))
            if isinstance(data, dict) and data.get("pack_id"):
                return str(data["pack_id"])
        except Exception:
            pass
    if (game_root / "Lua").is_dir():
        return "custom"
    return None


def deploy_pack(game_root: Path, pack_id: str) -> dict[str, Any]:
    if not (game_root / "BPSR_Data").is_dir():
        raise RuntimeError("Invalid game folder: BPSR_Data not found.")
    if find_game_pid(game_root):
        raise RuntimeError("Close BPSR.exe before deploying or removing Lua packs.")
    src_pack = PACKS_DIR / pack_id / "Lua"
    if not src_pack.is_dir():
        raise RuntimeError(f"Unknown Lua pack: {pack_id}")

    dst_lua = game_root / "Lua"
    copied = 0
    for src_file in src_pack.rglob("*"):
        if not src_file.is_file():
            continue
        rel = src_file.relative_to(src_pack)
        dst_file = dst_lua / rel
        dst_file.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src_file, dst_file)
        copied += 1

    (dst_lua / DEPLOY_MARKER).write_text(
        json.dumps({"pack_id": pack_id, "files": copied}, indent=2) + "\n",
        encoding="utf-8",
    )
    return {"pack_id": pack_id, "files_copied": copied, "lua_dir": str(dst_lua)}


def undeploy(game_root: Path) -> dict[str, Any]:
    if find_game_pid(game_root):
        raise RuntimeError("Close BPSR.exe before removing Lua packs.")
    dst_lua = game_root / "Lua"
    if dst_lua.is_dir():
        shutil.rmtree(dst_lua)
        return {"removed": True}
    return {"removed": False}


# ---------------------------------------------------------------------------
# Stage dance resource pack helpers (pure file extraction into <game>/Lua)
# ---------------------------------------------------------------------------

def list_installed_dance_packs(game_root: Path) -> list[dict[str, Any]]:
    lib_dir = game_root / "Lua" / "features" / "dance" / "playback" / "data" / "library"
    if not lib_dir.is_dir():
        return []
    out: list[dict[str, Any]] = []
    for p in sorted(lib_dir.glob("dance-pack-*.json")):
        try:
            obj = json.loads(p.read_text(encoding="utf-8"))
            out.append({
                "id": str(obj.get("id") or p.stem),
                "title": str(obj.get("title") or p.stem),
                "file": p.name,
            })
        except Exception:
            out.append({"id": p.stem, "title": p.stem, "file": p.name})
    return out


def is_dance_resource_pack_zip(zip_path: Path) -> bool:
    if not zip_path.is_file():
        return False
    try:
        with zipfile.ZipFile(zip_path, "r") as zf:
            names = [n.replace("\\", "/").lower() for n in zf.namelist()]
        return any(
            "dance-pack-" in n
            or "lua/features/dance/playback/data/" in n
            or "/local_multi/" in n
            or "/local_solo/" in n
            or "/vmd_solo/" in n
            for n in names
        )
    except Exception:
        return False


def install_dance_resource_pack_zip(
    game_root: Path,
    zip_path: Path,
    emit: Optional[Callable[[str], None]] = None,
) -> dict[str, Any]:
    lua_root = game_root / "Lua"
    if not lua_root.is_dir():
        raise RuntimeError("Deploy a Lua pack before installing stage dance packs.")

    extracted = 0
    total_bytes = 0
    title = zip_path.stem

    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            if info.is_dir():
                continue
            raw_name = info.filename.replace("\\", "/").lstrip("/")
            if not raw_name or ".." in Path(raw_name).parts:
                continue
            low = raw_name.lower()
            if low.startswith("lua/"):
                rel = raw_name[4:]
            elif "/lua/" in low:
                rel = raw_name[low.index("/lua/") + 5 :]
            else:
                rel = f"features/dance/playback/data/library/{raw_name}"
            dst = (lua_root / rel).resolve()
            if not str(dst).startswith(str(lua_root.resolve())):
                continue
            dst.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, "r") as src_f, open(dst, "wb") as out_f:
                shutil.copyfileobj(src_f, out_f)
            extracted += 1
            total_bytes += info.file_size
            if dst.name.startswith("dance-pack-") and dst.suffix.lower() == ".json":
                try:
                    meta = json.loads(dst.read_text(encoding="utf-8"))
                    if meta.get("title"):
                        title = str(meta["title"])
                except Exception:
                    pass

    if emit:
        emit(f"Extracted {extracted} files for '{title}'.")
    return {
        "title": title,
        "files_extracted": extracted,
        "total_mb": round(total_bytes / (1024 * 1024), 2),
    }


# ---------------------------------------------------------------------------
# ReShade preset sync & stock game launch
# ---------------------------------------------------------------------------

def sync_reshade_for_launch(
    game_root: Path,
    enabled: bool,
    emit: Optional[Callable[[str], None]] = None,
) -> dict[str, Any]:
    """Enable/disable an already-installed ReShade dxgi.dll cleanly without shipping binaries."""
    dxgi = game_root / "dxgi.dll"
    dxgi_off = game_root / "dxgi.dll.starforge_disabled"

    if enabled:
        if dxgi.is_file():
            return {"ok": True, "action": "already_enabled"}
        if dxgi_off.is_file():
            dxgi_off.rename(dxgi)
            if emit:
                emit("Re-enabled ReShade (dxgi.dll).")
            return {"ok": True, "action": "re_enabled"}
        if reshade_manager.RESHADE_DLL_SRC.is_file() and reshade_manager.SHADERS_BUNDLE_ZIP.is_file():
            reshade_manager.install_reshade_suite(game_root, emit=emit)
            return {"ok": True, "action": "installed_from_local_bundle"}
        return {
            "ok": False,
            "error": (
                "ReShade is not installed in the game folder. Install ReShade from https://reshade.me "
                "into your BPSR folder first (StarForge Public does not redistribute third-party DLLs)."
            ),
        }

    # Disable ReShade by renaming dxgi.dll aside (reversible)
    if dxgi.is_file():
        if dxgi_off.is_file():
            dxgi_off.unlink()
        dxgi.rename(dxgi_off)
        if emit:
            emit("Disabled ReShade (renamed dxgi.dll -> dxgi.dll.starforge_disabled).")
        return {"ok": True, "action": "disabled"}
    return {"ok": True, "action": "already_disabled"}


def launch_game_clean(game_root: Path) -> dict[str, Any]:
    """Launch stock BPSR.exe normally with no hooks, DLL injection, or anti-cheat changes."""
    exe = game_root / GAME_EXE
    if not exe.is_file():
        raise RuntimeError(f"Game executable not found: {exe}")
    proc = subprocess.Popen([str(exe)], cwd=str(game_root))
    return {"ok": True, "pid": proc.pid, "exe": str(exe)}
