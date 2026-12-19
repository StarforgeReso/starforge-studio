"""Non-injectable Graphics, DLSS 4, FPS/VSync, boot.config, and Photo Mode tooling for BPSR.

All game-file tweaks use exact-size in-place patching with automatic stock backups in
`bpsr_mod_data/backups/` so every change is 100% reversible and never touches `BPSR.exe`,
`GameAssembly.dll`, or memory.

NVIDIA driver settings (DLSS 4 Transformer Preset K, DLAA, VSync Fast/Force-Off for
240Hz FPS uncap, 16x Anisotropic Filtering, Prefer Max Performance) are written cleanly
to a dedicated `BPSR.exe` application profile via `nvapi64.dll` DRS.
"""

from __future__ import annotations

import ctypes
import hashlib
import json
import os
import shutil
import struct
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Optional

import bpsr_dance_core as core


# =============================================================================
# 1. NVIDIA DRS (NVAPI) — DLSS 4 Override, VSync / FPS Uncap, AF, Power
# =============================================================================

# Verified against installed NVIDIA 591.86 driver via NvAPI_DRS_EnumAvailableSettingValues
DRS_VSYNC_MODE = 0x00A879CF
DRS_VSYNC_APP = 0x60925292
DRS_VSYNC_FORCE_OFF = 0x08416747
DRS_VSYNC_FORCE_ON = 0x47814940
DRS_VSYNC_FAST = 0x18888888

DRS_DLSS_SR_OVERRIDE_ENABLE = 0x10E41E01      # 0=Off, 1=On
DRS_DLSS_SR_PRESET = 0x10E41DF3               # 0=Default, 1..15=A..O (10=J, 11=K), 0xFFFFFF=Latest
DRS_DLSS_SR_DLAA = 0x10E41DF4                 # 0=Off, 1=Force DLAA (100% native res)
DRS_DLSS_SR_PERF_MODE = 0x10AFB768            # 0=Perf, 1=Balanced, 2=Quality, 3=Default, 4=UltraPerf, 5=DLAA, 6=Custom
DRS_DLSS_SR_SCALE_RATIO = 0x10E41DF5          # 0=Default, 33..100 (0x21..0x64)

DRS_ANISO_MODE = 0x10D2BB16                   # 0=App, 1=User-defined
DRS_ANISO_SETTING = 0x101E61A9                # 1=App, 2/4/8/16
DRS_POWER_MODE = 0x1057EB71                   # 0=Adaptive, 1=MaxPerf, 5=Normal
DRS_MAX_PRERENDERED = 0x007BA09E              # 0=App, 1=Ultra-low latency (1 frame)
DRS_FRL_FPS = 0x10835002                      # 0=Off, or integer FPS limit (e.g. 237 for 240Hz G-Sync)

BPSR_NV_PROFILE_NAME = "Blue Protocol: Star Resonance"
BPSR_NV_APP_NAME = "bpsr.exe"

DLSS_PRESET_CHOICES = [
    ("latest", "DLSS 4 Latest (Auto Transformer — Recommended)", 0xFFFFFF),
    ("preset_k", "DLSS 4 Preset K (Transformer v2 — Sharpest Anime Lines)", 0x0B),
    ("preset_j", "DLSS 4 Preset J (Transformer v1)", 0x0A),
    ("default", "Game Default (Stock DLSS 3.1.11 CNN)", 0x00),
]

VSYNC_DRIVER_CHOICES = [
    ("app", "Application-Controlled (Default)", DRS_VSYNC_APP),
    ("force_off", "Force OFF (Pair w/ In-Game VSync ON to Bypass 120 FPS Cap!)", DRS_VSYNC_FORCE_OFF),
    ("fast", "Fast Sync (Uncapped Render + Zero Tearing)", DRS_VSYNC_FAST),
    ("force_on", "Force ON (Sync to Monitor Refresh)", DRS_VSYNC_FORCE_ON),
]


class _NVDRS_PROFILE_V1(ctypes.Structure):
    _fields_ = [
        ("version", ctypes.c_uint32),
        ("profileName", ctypes.c_wchar * 2048),
        ("gpuSupport", ctypes.c_uint32),
        ("isPredefined", ctypes.c_uint32),
        ("numOfApps", ctypes.c_uint32),
        ("numOfSettings", ctypes.c_uint32),
    ]


class _NVDRS_APPLICATION_V3(ctypes.Structure):
    _fields_ = [
        ("version", ctypes.c_uint32),
        ("isPredefined", ctypes.c_uint32),
        ("appName", ctypes.c_wchar * 2048),
        ("userFriendlyName", ctypes.c_wchar * 2048),
        ("launcher", ctypes.c_wchar * 2048),
        ("fileInFolder", ctypes.c_wchar * 2048),
        ("flags", ctypes.c_uint32),
    ]


class _NVDRS_BINARY_SETTING(ctypes.Structure):
    _fields_ = [
        ("valueLength", ctypes.c_uint32),
        ("valueData", ctypes.c_uint8 * 4096),
    ]


class _NVDRS_SETTING_UNION(ctypes.Union):
    _fields_ = [
        ("u32Value", ctypes.c_uint32),
        ("binaryValue", _NVDRS_BINARY_SETTING),
        ("wszValue", ctypes.c_wchar * 2048),
    ]


class _NVDRS_SETTING_V1(ctypes.Structure):
    _fields_ = [
        ("version", ctypes.c_uint32),
        ("settingName", ctypes.c_wchar * 2048),
        ("settingId", ctypes.c_uint32),
        ("settingType", ctypes.c_uint32),     # 0=DWORD
        ("settingLocation", ctypes.c_uint32), # 0=CurrentProfile
        ("isCurrentPredefined", ctypes.c_uint32),
        ("isPredefinedValid", ctypes.c_uint32),
        ("predefinedValue", _NVDRS_SETTING_UNION),
        ("currentValue", _NVDRS_SETTING_UNION),
    ]


class _NvApiDrs:
    def __init__(self) -> None:
        nvpath = Path(r"C:\Windows\System32\nvapi64.dll")
        if not nvpath.exists():
            raise RuntimeError("nvapi64.dll not found — NVIDIA driver is not installed.")
        self._nv = ctypes.WinDLL(str(nvpath))
        self._qi = self._nv.nvapi_QueryInterface
        self._qi.argtypes = [ctypes.c_uint32]
        self._qi.restype = ctypes.c_void_p

        self.Initialize = self._fn(0x0150E828, ctypes.c_int)
        self.Unload = self._fn(0xD22BDD7E, ctypes.c_int)
        self.CreateSession = self._fn(0x0694D52E, ctypes.c_int, ctypes.POINTER(ctypes.c_void_p))
        self.DestroySession = self._fn(0xDAD9CFF8, ctypes.c_int, ctypes.c_void_p)
        self.LoadSettings = self._fn(0x375DBD6B, ctypes.c_int, ctypes.c_void_p)
        self.SaveSettings = self._fn(0xFCBC7E14, ctypes.c_int, ctypes.c_void_p)
        self.FindApplicationByName = self._fn(
            0xEEE566B2, ctypes.c_int, ctypes.c_void_p, ctypes.c_wchar_p,
            ctypes.POINTER(ctypes.c_void_p), ctypes.c_void_p,
        )
        self.FindProfileByName = self._fn(
            0x7E4A9A0B, ctypes.c_int, ctypes.c_void_p, ctypes.c_wchar_p,
            ctypes.POINTER(ctypes.c_void_p),
        )
        self.CreateProfile = self._fn(
            0xCC176068, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p,
            ctypes.POINTER(ctypes.c_void_p),
        )
        self.DeleteProfile = self._fn(0x17093206, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)
        self.CreateApplication = self._fn(
            0x4347A9DE, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p,
        )
        self.GetSetting = self._fn(
            0x73BF8338, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p,
            ctypes.c_uint32, ctypes.c_void_p,
        )
        self.SetSetting = self._fn(
            0x577DD202, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p,
        )
        self.DeleteProfileSetting = self._fn(
            0xE4A26362, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32,
        )
        self.RestoreProfileDefault = self._fn(
            0xFA5F6134, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p,
        )
        self.RestoreProfileDefaultSetting = self._fn(
            0x53F0381E, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32,
        )

    def _fn(self, fid: int, restype, *argtypes):
        ptr = self._qi(fid)
        if not ptr:
            raise RuntimeError(f"NVAPI function 0x{fid:08X} unavailable in driver")
        return ctypes.CFUNCTYPE(restype, *argtypes)(ptr)

    def _find_or_create_bpsr_profile(self, sess, create: bool) -> Optional[ctypes.c_void_p]:
        prof = ctypes.c_void_p()
        app = _NVDRS_APPLICATION_V3()
        app.version = (3 << 16) | ctypes.sizeof(_NVDRS_APPLICATION_V3)
        rc = self.FindApplicationByName(sess, BPSR_NV_APP_NAME, ctypes.byref(prof), ctypes.byref(app))
        if rc == 0 and prof.value:
            return prof

        rc = self.FindProfileByName(sess, BPSR_NV_PROFILE_NAME, ctypes.byref(prof))
        if rc != 0 or not prof.value:
            if not create:
                return None
            pinfo = _NVDRS_PROFILE_V1()
            pinfo.version = (1 << 16) | ctypes.sizeof(_NVDRS_PROFILE_V1)
            pinfo.profileName = BPSR_NV_PROFILE_NAME
            pinfo.gpuSupport = 1  # GeForce
            rc = self.CreateProfile(sess, ctypes.byref(pinfo), ctypes.byref(prof))
            if rc != 0:
                raise RuntimeError(f"NvAPI_DRS_CreateProfile failed (rc={rc})")

        if create:
            app2 = _NVDRS_APPLICATION_V3()
            app2.version = (3 << 16) | ctypes.sizeof(_NVDRS_APPLICATION_V3)
            app2.appName = BPSR_NV_APP_NAME
            app2.userFriendlyName = BPSR_NV_PROFILE_NAME
            rc_app = self.CreateApplication(sess, prof, ctypes.byref(app2))
            if rc_app not in (0, -162):  # -162 = NVAPI_EXECUTABLE_ALREADY_IN_USE
                raise RuntimeError(f"NvAPI_DRS_CreateApplication failed (rc={rc_app})")
        return prof

    def _get_u32(self, sess, prof, setting_id: int, profile_only: bool = False) -> Optional[int]:
        s = _NVDRS_SETTING_V1()
        s.version = (1 << 16) | ctypes.sizeof(_NVDRS_SETTING_V1)
        rc = self.GetSetting(sess, prof, setting_id, ctypes.byref(s))
        if rc == 0:
            if profile_only and s.settingLocation != 0:
                return None
            return int(s.currentValue.u32Value)
        return None

    def _set_u32(self, sess, prof, setting_id: int, value: int) -> None:
        s = _NVDRS_SETTING_V1()
        s.version = (1 << 16) | ctypes.sizeof(_NVDRS_SETTING_V1)
        s.settingId = setting_id
        s.settingType = 0  # NVDRS_DWORD_TYPE
        s.settingLocation = 0
        s.currentValue.u32Value = int(value) & 0xFFFFFFFF
        rc = self.SetSetting(sess, prof, ctypes.byref(s))
        if rc != 0:
            raise RuntimeError(f"NvAPI_DRS_SetSetting(0x{setting_id:08X}={value}) failed (rc={rc})")


def nv_is_available() -> bool:
    return Path(r"C:\Windows\System32\nvapi64.dll").exists()


def read_nvidia_bpsr_profile() -> dict:
    """Read current NVIDIA driver overrides for `bpsr.exe`."""
    out = {
        "available": False,
        "profile_exists": False,
        "dlss_override": False,
        "dlss_preset_key": "default",
        "dlss_dlaa": False,
        "vsync_key": "app",
        "aniso_16x": False,
        "max_perf": False,
        "low_latency": False,
        "frl_fps": 0,
        "error": None,
    }
    if not nv_is_available():
        out["error"] = "NVIDIA driver (nvapi64.dll) not detected"
        return out
    try:
        api = _NvApiDrs()
        rc = api.Initialize()
        if rc != 0:
            out["error"] = f"NvAPI_Initialize rc={rc}"
            return out
        sess = ctypes.c_void_p()
        try:
            if api.CreateSession(ctypes.byref(sess)) != 0:
                out["error"] = "Failed to create NVAPI DRS session"
                return out
            api.LoadSettings(sess)
            out["available"] = True
            prof = api._find_or_create_bpsr_profile(sess, create=False)
            if not prof:
                return out
            out["profile_exists"] = True

            en = api._get_u32(sess, prof, DRS_DLSS_SR_OVERRIDE_ENABLE, profile_only=True)
            out["dlss_override"] = (en == 1)

            preset_val = api._get_u32(sess, prof, DRS_DLSS_SR_PRESET, profile_only=True) or 0
            preset_map = {v: k for k, _, v in DLSS_PRESET_CHOICES}
            out["dlss_preset_key"] = preset_map.get(preset_val, "latest" if en == 1 else "default")

            dlaa = api._get_u32(sess, prof, DRS_DLSS_SR_DLAA, profile_only=True)
            out["dlss_dlaa"] = (dlaa == 1)

            vs = api._get_u32(sess, prof, DRS_VSYNC_MODE, profile_only=True)
            vs_map = {v: k for k, _, v in VSYNC_DRIVER_CHOICES}
            out["vsync_key"] = vs_map.get(vs, "app")

            af_mode = api._get_u32(sess, prof, DRS_ANISO_MODE, profile_only=True)
            af_val = api._get_u32(sess, prof, DRS_ANISO_SETTING, profile_only=True)
            out["aniso_16x"] = (af_mode == 1 and af_val == 16)

            pwr = api._get_u32(sess, prof, DRS_POWER_MODE, profile_only=True)
            out["max_perf"] = (pwr == 1)

            ll = api._get_u32(sess, prof, DRS_MAX_PRERENDERED, profile_only=True)
            out["low_latency"] = (ll == 1)

            frl = api._get_u32(sess, prof, DRS_FRL_FPS, profile_only=True)
            out["frl_fps"] = int(frl) if frl else 0

            perf_mode = api._get_u32(sess, prof, DRS_DLSS_SR_PERF_MODE, profile_only=True)
            out["dlss_perf_mode_override"] = perf_mode is not None
            out["has_user_overrides"] = any(
                api._get_u32(sess, prof, sid, profile_only=True) is not None
                for sid in (
                    DRS_DLSS_SR_OVERRIDE_ENABLE,
                    DRS_DLSS_SR_PRESET,
                    DRS_DLSS_SR_DLAA,
                    DRS_DLSS_SR_PERF_MODE,
                    DRS_VSYNC_MODE,
                    DRS_ANISO_MODE,
                    DRS_ANISO_SETTING,
                    DRS_POWER_MODE,
                    DRS_MAX_PRERENDERED,
                    DRS_FRL_FPS,
                )
            )
        finally:
            if sess.value:
                api.DestroySession(sess)
            api.Unload()
    except Exception as exc:
        out["error"] = str(exc)
    return out


def apply_nvidia_bpsr_profile(
    dlss_preset_key: str = "latest",
    dlss_dlaa: bool = False,
    vsync_key: str = "app",
    aniso_16x: bool = True,
    max_perf: bool = True,
    low_latency: bool = True,
    frl_fps: int = 0,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Create/update the NVIDIA driver profile for `bpsr.exe` (zero game-file modification)."""
    api = _NvApiDrs()
    rc = api.Initialize()
    if rc != 0:
        raise RuntimeError(f"NvAPI_Initialize failed (rc={rc})")
    sess = ctypes.c_void_p()
    try:
        rc = api.CreateSession(ctypes.byref(sess))
        if rc != 0:
            raise RuntimeError(f"NvAPI_DRS_CreateSession failed (rc={rc})")
        rc = api.LoadSettings(sess)
        if rc != 0:
            raise RuntimeError(f"NvAPI_DRS_LoadSettings failed (rc={rc})")

        if progress_cb:
            progress_cb("Opening NVIDIA DRS profile for bpsr.exe...")
        prof = api._find_or_create_bpsr_profile(sess, create=True)

        # 1. DLSS 4 Override
        preset_lookup = {k: v for k, _, v in DLSS_PRESET_CHOICES}
        preset_val = preset_lookup.get(dlss_preset_key, 0xFFFFFF)
        if dlss_preset_key == "default" and not dlss_dlaa:
            api._set_u32(sess, prof, DRS_DLSS_SR_OVERRIDE_ENABLE, 0)
            api._set_u32(sess, prof, DRS_DLSS_SR_PRESET, 0)
            api._set_u32(sess, prof, DRS_DLSS_SR_DLAA, 0)
        else:
            api._set_u32(sess, prof, DRS_DLSS_SR_OVERRIDE_ENABLE, 1)
            api._set_u32(sess, prof, DRS_DLSS_SR_PRESET, preset_val)
            api._set_u32(sess, prof, DRS_DLSS_SR_DLAA, 1 if dlss_dlaa else 0)

        # 2. VSync Mode (Force OFF + in-game VSync ON bypasses 120 FPS cap!)
        vs_lookup = {k: v for k, _, v in VSYNC_DRIVER_CHOICES}
        api._set_u32(sess, prof, DRS_VSYNC_MODE, vs_lookup.get(vsync_key, DRS_VSYNC_APP))

        # 3. 16x Anisotropic Filtering
        if aniso_16x:
            api._set_u32(sess, prof, DRS_ANISO_MODE, 1)
            api._set_u32(sess, prof, DRS_ANISO_SETTING, 16)
        else:
            api._set_u32(sess, prof, DRS_ANISO_MODE, 0)
            api._set_u32(sess, prof, DRS_ANISO_SETTING, 1)

        # 4. Power Management
        api._set_u32(sess, prof, DRS_POWER_MODE, 1 if max_perf else 5)

        # 5. Max Pre-rendered Frames (Low Latency)
        api._set_u32(sess, prof, DRS_MAX_PRERENDERED, 1 if low_latency else 0)

        # 6. Driver Frame Rate Limiter (e.g. 237 for 240Hz G-Sync, or 0 for uncapped)
        frl_clamped = max(0, min(1000, int(frl_fps)))
        api._set_u32(sess, prof, DRS_FRL_FPS, frl_clamped)

        if progress_cb:
            progress_cb("Saving NVIDIA DRS profile...")
        rc = api.SaveSettings(sess)
        if rc != 0:
            raise RuntimeError(f"NvAPI_DRS_SaveSettings failed (rc={rc})")
        return read_nvidia_bpsr_profile()
    finally:
        if sess.value:
            api.DestroySession(sess)
        api.Unload()


def reset_nvidia_bpsr_profile(progress_cb: Optional[Callable[[str], None]] = None) -> bool:
    """Restore the `bpsr.exe` NVIDIA DRS profile completely back to NVIDIA driver defaults."""
    api = _NvApiDrs()
    if api.Initialize() != 0:
        return False
    sess = ctypes.c_void_p()
    try:
        if api.CreateSession(ctypes.byref(sess)) != 0:
            return False
        api.LoadSettings(sess)
        prof = api._find_or_create_bpsr_profile(sess, create=False)
        if not prof:
            return False
        if progress_cb:
            progress_cb("Restoring NVIDIA DRS profile for bpsr.exe to stock driver defaults...")
        # First call NvAPI_DRS_RestoreProfileDefault to wipe ALL user overrides cleanly
        # back to NVIDIA's predefined profile defaults!
        api.RestoreProfileDefault(sess, prof)
        # Also explicitly delete every setting we ever touch (including DLSS-SR Perf Mode & Scale Ratio!)
        # in case any setting wasn't covered by predefined defaults.
        for sid in (
            DRS_DLSS_SR_OVERRIDE_ENABLE,
            DRS_DLSS_SR_PRESET,
            DRS_DLSS_SR_DLAA,
            DRS_DLSS_SR_PERF_MODE,
            DRS_DLSS_SR_SCALE_RATIO,
            DRS_VSYNC_MODE,
            DRS_ANISO_MODE,
            DRS_ANISO_SETTING,
            DRS_POWER_MODE,
            DRS_MAX_PRERENDERED,
            DRS_FRL_FPS,
        ):
            api.DeleteProfileSetting(sess, prof, sid)
        rc = api.SaveSettings(sess)
        return rc == 0
    finally:
        if sess.value:
            api.DestroySession(sess)
        api.Unload()


# =============================================================================
# 2. DLL Info (nvngx_dlss.dll / libxess.dll) + Optional Local Swap w/ Backup
# =============================================================================

def _get_win_file_version(path: Path) -> str:
    if not path.is_file():
        return "Not found"
    try:
        v = ctypes.windll.version
        size = v.GetFileVersionInfoSizeW(str(path), None)
        if not size:
            return f"Unknown ({path.stat().st_size:,} B)"
        buf = ctypes.create_string_buffer(size)
        if not v.GetFileVersionInfoW(str(path), 0, size, buf):
            return "Unknown"
        lp = ctypes.c_void_p()
        lplen = ctypes.c_uint()
        if not v.VerQueryValueW(buf, "\\", ctypes.byref(lp), ctypes.byref(lplen)):
            return "Unknown"
        # VS_FIXEDFILEINFO: dwFileVersionMS at +8, dwFileVersionLS at +12
        ms, ls = struct.unpack_from("<II", ctypes.string_at(lp.value, 16), 8)
        return f"{ms >> 16}.{ms & 0xFFFF}.{ls >> 16}.{ls & 0xFFFF}"
    except Exception:
        return "Unknown"


def get_upscaler_info(game_root: Path) -> dict:
    dlss_dll = game_root / "nvngx_dlss.dll"
    xess_dll = game_root / "BPSR_Data" / "Plugins" / "x86_64" / "libxess.dll"
    dlss_bak = core.BACKUP_DIR / "nvngx_dlss.orig.dll"
    ngx_dir = Path(r"C:\ProgramData\NVIDIA\NGX\models\dlss_override\versions")
    ngx_versions = sorted([p.name for p in ngx_dir.iterdir() if p.is_dir()]) if ngx_dir.exists() else []
    return {
        "dlss_path": str(dlss_dll),
        "dlss_version": _get_win_file_version(dlss_dll),
        "dlss_has_backup": dlss_bak.is_file(),
        "xess_version": _get_win_file_version(xess_dll),
        "ngx_driver_override_ready": len(ngx_versions) > 0,
        "ngx_versions": ngx_versions,
    }


def swap_dlss_dll(game_root: Path, new_dll_path: Path, progress_cb: Optional[Callable[[str], None]] = None) -> dict:
    core.ensure_dirs()
    target = game_root / "nvngx_dlss.dll"
    if not target.is_file():
        raise FileNotFoundError(f"Game DLSS DLL not found: {target}")
    if not new_dll_path.is_file() or new_dll_path.suffix.lower() != ".dll":
        raise ValueError("Please select a valid nvngx_dlss.dll file.")
    bak = core.BACKUP_DIR / "nvngx_dlss.orig.dll"
    if not bak.exists():
        if progress_cb:
            progress_cb("Backing up stock nvngx_dlss.dll...")
        shutil.copy2(target, bak)
    if progress_cb:
        progress_cb(f"Installing {new_dll_path.name}...")
    shutil.copy2(new_dll_path, target)
    return get_upscaler_info(game_root)


def restore_dlss_dll(game_root: Path, progress_cb: Optional[Callable[[str], None]] = None) -> dict:
    target = game_root / "nvngx_dlss.dll"
    bak = core.BACKUP_DIR / "nvngx_dlss.orig.dll"
    if not bak.is_file():
        raise FileNotFoundError("No stock nvngx_dlss.dll backup found.")
    if progress_cb:
        progress_cb("Restoring stock nvngx_dlss.dll...")
    shutil.copy2(bak, target)
    return get_upscaler_info(game_root)


# =============================================================================
# 3. Unity `boot.config` Tuner (HDR Display, GC Time Slice, Native Gfx Jobs)
# =============================================================================

def _boot_config_path(game_root: Path) -> Path:
    return game_root / "BPSR_Data" / "boot.config"


def _boot_config_backup() -> Path:
    core.ensure_dirs()
    return core.BACKUP_DIR / "boot.config.orig"


def read_boot_config(game_root: Path) -> dict:
    p = _boot_config_path(game_root)
    if not p.is_file():
        return {"exists": False}
    kv = {}
    lines = p.read_text(encoding="utf-8", errors="replace").splitlines()
    for ln in lines:
        if "=" in ln:
            k, v = ln.split("=", 1)
            kv[k.strip()] = v.strip()
    return {
        "exists": True,
        "path": str(p),
        "hdr_enabled": kv.get("hdr-display-enabled", "0") == "1",
        "gc_max_time_slice": int(kv.get("gc-max-time-slice", "3") or "3"),
        "gfx_jobs": kv.get("gfx-enable-gfx-jobs", "1") == "1",
        "native_gfx_jobs": kv.get("gfx-enable-native-gfx-jobs", "1") == "1",
        "has_backup": _boot_config_backup().is_file(),
        "is_stock": (
            _boot_config_backup().is_file()
            and p.read_bytes() == _boot_config_backup().read_bytes()
        ),
    }


def apply_boot_config(
    game_root: Path,
    hdr_enabled: bool = False,
    gc_max_time_slice: int = 3,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    p = _boot_config_path(game_root)
    if not p.is_file():
        raise FileNotFoundError(f"boot.config not found at {p}")
    bak = _boot_config_backup()
    if not bak.exists():
        if progress_cb:
            progress_cb("Backing up stock boot.config...")
        shutil.copy2(p, bak)

    src_lines = bak.read_text(encoding="utf-8", errors="replace").splitlines()
    updates = {
        "hdr-display-enabled": "1" if hdr_enabled else "0",
        "gc-max-time-slice": str(max(1, min(16, int(gc_max_time_slice)))),
    }
    seen = set()
    out_lines = []
    for ln in src_lines:
        if "=" in ln:
            k, _ = ln.split("=", 1)
            ks = k.strip()
            if ks in updates:
                out_lines.append(f"{ks}={updates[ks]}")
                seen.add(ks)
                continue
        out_lines.append(ln)
    for k, v in updates.items():
        if k not in seen:
            out_lines.append(f"{k}={v}")

    if progress_cb:
        progress_cb("Writing tuned boot.config...")
    p.write_text("\n".join(out_lines) + "\n", encoding="utf-8")
    return read_boot_config(game_root)


def restore_boot_config(game_root: Path, progress_cb: Optional[Callable[[str], None]] = None) -> dict:
    p = _boot_config_path(game_root)
    bak = _boot_config_backup()
    if not bak.is_file():
        return read_boot_config(game_root)
    if progress_cb:
        progress_cb("Restoring stock boot.config...")
    shutil.copy2(bak, p)
    return read_boot_config(game_root)


# =============================================================================
# 4. Ultra+ Asset Tweaker (`resources.assets` & `globalgamemanagers.assets`)
#    Exact-size in-place patching of verified MonoBehaviour records w/ backups!
# =============================================================================

# Verified exact-match records from BPSR release_4.4 (Unity 2022.3.59f1):
# We locate each record dynamically via UnityPy on the stock backup so it remains
# safe even across minor game updates, and always patch exact byte length in-place.

ULTRA_PRESETS = {
    "stock": {
        "label": "Stock Ultra (Original Game Values)",
        "shadow_distance": 80.0,
        "char_shadow_distance": 40.0,
        "shadow_res": 2048,
        "scene_lod_bias": 2.0,
        "char_lod_scale": 1.0,
        "outline_scale": 1.2,
        "outline_enabled": True,
        "bloom_intensity": 1.5,
        "ssgi_enabled": True,
    },
    "ultra_plus": {
        "label": "Ultra+ Crisp (2x Shadows, Extended LODs, Sharper Outlines)",
        "shadow_distance": 160.0,
        "char_shadow_distance": 75.0,
        "shadow_res": 4096,
        "scene_lod_bias": 3.0,
        "char_lod_scale": 1.6,
        "outline_scale": 0.9,
        "outline_enabled": True,
        "bloom_intensity": 1.15,
        "ssgi_enabled": True,
    },
    "cinematic_photo": {
        "label": "Cinematic / Photo Mode Max (240m Shadows, 4K Cascades, Soft Bloom)",
        "shadow_distance": 240.0,
        "char_shadow_distance": 100.0,
        "shadow_res": 4096,
        "scene_lod_bias": 4.0,
        "char_lod_scale": 2.0,
        "outline_scale": 0.75,
        "outline_enabled": True,
        "bloom_intensity": 1.0,
        "ssgi_enabled": True,
    },
    "no_outline_clean": {
        "label": "Ultra+ Clean (No Anime Outlines — Realistic / Screenshot Look)",
        "shadow_distance": 180.0,
        "char_shadow_distance": 80.0,
        "shadow_res": 4096,
        "scene_lod_bias": 3.5,
        "char_lod_scale": 1.8,
        "outline_scale": 0.0,
        "outline_enabled": False,
        "bloom_intensity": 1.0,
        "ssgi_enabled": True,
    },
}


# =============================================================================
# 4B. Global World Look & Bloom Presets (World 3D LUTs + Hub VolumeProfiles!)
#     Transforms the ACTUAL live gameplay world (Asterleeds, Asteria Plains,
#     Zone 2, dungeons, interiors, day/evening/night) + real FastBloom/SSGI!
# =============================================================================

# Verified across all 1,695 playable scenes via BPSR's dependency table (630152020):
# Every bundle fits in-place inside its fixed .pkg slot with automatic stock backup!
WORLD_LUT_BUNDLES = [
    (3882399677, "combine_lut_pc_038"),            # Used by 56 scenes (primary PC world LUT!)
    (1407723309, "combine_lut_defult_055"),        # Used by 16 scenes (dungeons + default fallback)
    (1036064400, "t_env_cty01_lut_Flip"),          # Asterleeds City Day
    (1569040731, "t_env_cty01_lut_evening_Flip"),  # Asterleeds City Evening
    (37719529,   "t_env_cty01_lut_night_Flip"),    # Asterleeds City Night
    (3206193734, "t_env_fld001_lut_flip"),         # Asteria Plains Day
    (2310179601, "t_env_fld001_lut_evening_flip"), # Asteria Plains Evening
    (4215048735, "t_env_fld001_lut_night_flip"),   # Asteria Plains Night
    (3411003431, "t_env_fld002_lut_flip"),         # Zone 2 Day
    (1486619122, "t_env_fld002_lut_evening_flip"), # Zone 2 Evening
    (1843975360, "t_env_fld002_lut_night_flip"),   # Zone 2 Night
]

# Primary outdoor & hub VolumeProfiles (contain FastBloom, ZScreenSpaceGlobalIlluminationVolume,
# ZSSRVolume, ZDiffusionVolume, FastAnamorphicLensFlare, HBAO)
WORLD_VOLUME_BUNDLES = [
    (1603268944, "cty001 box volume profile"),
    (1607105500, "fld001 box volume profile"),
    (2686776062, "fld002 box volume profile"),
    (3911496039, "fld001 box volume_leibao profile"),
    (2984153665, "cty001 quest_box volume_01 profile"),
    (1190622496, "cty001_xushi box volume profile"),
]


def _grade_world_lut_rgb(rgb, preset_key: str):
    """Apply an artistic, non-destructive color grade ON TOP of each zone's stock day/evening/night LUT."""
    import numpy as np

    r = rgb[..., 0].astype(np.float32)
    g = rgb[..., 1].astype(np.float32)
    b = rgb[..., 2].astype(np.float32)
    lum = 0.2126 * r + 0.7152 * g + 0.0722 * b

    if preset_key == "anime_hdr_bloom":
        # Rich anime OLED contrast, crisp deep shadows, glowing warm highlights, vibrant sky/foliage
        r = np.clip((r - 0.025) / 0.975, 0.0, 1.0) ** 1.06
        g = np.clip((g - 0.025) / 0.975, 0.0, 1.0) ** 1.06
        b = np.clip((b - 0.025) / 0.975, 0.0, 1.0) ** 1.04
        # Gentle filmic S-curve
        def _s(x): return np.clip(x + 0.09 * np.sin(2.0 * np.pi * x - np.pi), 0.0, 1.0)
        r, g, b = _s(r), _s(g), _s(b)
        l2 = 0.2126 * r + 0.7152 * g + 0.0722 * b
        # Vibrance boost (stronger on muted tones, protects already-saturated skin/hair)
        sat = np.maximum(np.maximum(r, g), b) - np.minimum(np.minimum(r, g), b)
        vib = 1.32 - 0.16 * sat
        r = l2 + (r - l2) * vib
        g = l2 + (g - l2) * vib
        b = l2 + (b - l2) * vib
        # Subtle warm sunlight highlights + cool sky shadows
        r = r + 0.045 * (l2 ** 1.8)
        g = g + 0.018 * (l2 ** 1.8)
        b = b + 0.032 * ((1.0 - l2) ** 2.2)

    elif preset_key == "makoto_shinkai_dream":
        # Dreamy Makoto Shinkai / Your Name anime cinema: luminous azure skies, golden highlights,
        # rosy-violet twilight shadows, lifted ethereal bloom feel!
        r = np.clip(r, 0.0, 1.0) ** 0.96
        g = np.clip(g, 0.0, 1.0) ** 0.99
        b = np.clip(b, 0.0, 1.0) ** 0.95
        l2 = 0.2126 * r + 0.7152 * g + 0.0722 * b
        # Push saturation & sky/gold split
        r = l2 + (r - l2) * 1.42
        g = l2 + (g - l2) * 1.30
        b = l2 + (b - l2) * 1.45
        # Golden sun glow in highlights + indigo/magenta fairy-tale shadows
        hi = np.clip((l2 - 0.45) / 0.55, 0.0, 1.0) ** 1.5
        sh = np.clip((0.50 - l2) / 0.50, 0.0, 1.0) ** 1.6
        r = r + 0.11 * hi + 0.045 * sh
        g = g + 0.045 * hi - 0.015 * sh
        b = b - 0.035 * hi + 0.095 * sh

    elif preset_key == "nextgen_filmic_rtx":
        # Clean, grounded Next-Gen RPG look (FF7 Rebirth / UE5 vibe): deep rich blacks,
        # balanced natural skin tones, teal-slate shadows, crisp amber sun, zero washed-out haze
        r = np.clip((r - 0.04) / 0.96, 0.0, 1.0) ** 1.12
        g = np.clip((g - 0.04) / 0.96, 0.0, 1.0) ** 1.11
        b = np.clip((b - 0.04) / 0.96, 0.0, 1.0) ** 1.10
        l2 = 0.2126 * r + 0.7152 * g + 0.0722 * b
        r = l2 + (r - l2) * 1.18
        g = l2 + (g - l2) * 1.16
        b = l2 + (b - l2) * 1.18
        # Filmic teal shadows + warm tungsten/gold highlights
        r = r - 0.03 * ((1.0 - l2) ** 2.0) + 0.055 * (l2 ** 2.0)
        g = g + 0.015 * ((1.0 - l2) ** 2.0) + 0.020 * (l2 ** 2.0)
        b = b + 0.045 * ((1.0 - l2) ** 2.0) - 0.025 * (l2 ** 2.0)

    elif preset_key == "celestial_pastel_bloom":
        # Soft radiant idol / fantasy screenshot aesthetic: bright pearlescent highlights,
        # soft pastel skin glow, dreamy cherry-blossom warmth & gentle lavender shadows
        r = 0.025 + 0.975 * (np.clip(r, 0.0, 1.0) ** 0.92)
        g = 0.020 + 0.980 * (np.clip(g, 0.0, 1.0) ** 0.95)
        b = 0.035 + 0.965 * (np.clip(b, 0.0, 1.0) ** 0.93)
        l2 = 0.2126 * r + 0.7152 * g + 0.0722 * b
        r = l2 + (r - l2) * 1.24
        g = l2 + (g - l2) * 1.18
        b = l2 + (b - l2) * 1.26
        r = r + 0.065 * (l2 ** 1.4) + 0.03 * (1.0 - l2)
        g = g + 0.025 * (l2 ** 1.4)
        b = b + 0.045 * (l2 ** 1.6) + 0.055 * (1.0 - l2)

    elif preset_key == "cyber_neon_nightlife":
        # High-impact electric anime showcase (super obvious!): razor-deep OLED blacks,
        # vivid cyan/magenta specular pop, intense neon bloom — built to look insane in town & combat!
        r = np.clip((r - 0.05) / 0.95, 0.0, 1.0) ** 1.18
        g = np.clip((g - 0.05) / 0.95, 0.0, 1.0) ** 1.18
        b = np.clip((b - 0.05) / 0.95, 0.0, 1.0) ** 1.12
        l2 = 0.2126 * r + 0.7152 * g + 0.0722 * b
        r = l2 + (r - l2) * 1.60
        g = l2 + (g - l2) * 1.38
        b = l2 + (b - l2) * 1.65
        hi = l2 ** 1.7
        sh = (1.0 - l2) ** 2.0
        r = r + 0.14 * hi - 0.03 * sh
        g = g - 0.04 * hi + 0.04 * sh
        b = b + 0.09 * hi + 0.11 * sh

    else:
        return rgb

    return np.clip(np.stack([r, g, b], axis=-1), 0.0, 1.0)


WORLD_GRAPHICS_PRESETS = {
    "anime_hdr_bloom": {
        "name": "Anime HDR + Radiant Bloom (Recommended)",
        "tag": "Crisp OLED contrast + lush glowing highlights + 4K shadows",
        "description": (
            "The best all-around upgrade for daily play. Deepens washed-out shadows, adds rich anime "
            "vibrance to skies/grass/outfits, boosts real in-world FastBloom & SSGI bounce light, "
            "upgrades shadows to 200m 4K cascades, and sharpens character outlines (0.85x)."
        ),
        "lut_grade": "anime_hdr_bloom",
        "fastbloom": {"threshold": 0.75, "intensity": 2.75, "scatter": 0.80, "flare_intensity": 2.0},
        "ssgi": {"intensity": 1.6, "radius": 0.40},
        "ssr_enable": True,
        "diffusion_boost": 1.25,
        "ultra": {
            "shadow_distance": 200.0, "char_shadow_distance": 90.0, "shadow_res": 4096,
            "scene_lod_bias": 3.5, "char_lod_scale": 1.8,
            "outline_scale": 0.85, "outline_enabled": True, "bloom_intensity": 2.2, "ssgi_enabled": True,
        },
        "nvidia": {"dlss_preset_key": "preset_k", "dlss_dlaa": True},
    },
    "makoto_shinkai_dream": {
        "name": "Makoto Shinkai Anime Cinema",
        "tag": "Dreamy golden sunbeams, azure skies & big glowing anime bloom!",
        "description": (
            "Inspired by Your Name / Weathering With You. Pushes strong dreamy FastBloom & Anamorphic "
            "Lens Flares, lifts azure skies and golden sunbeams, adds indigo-violet twilight shadows, "
            "and uses soft diffusion + 240m 4K shadows for jaw-dropping vistas."
        ),
        "lut_grade": "makoto_shinkai_dream",
        "fastbloom": {"threshold": 0.625, "intensity": 3.75, "scatter": 0.875, "flare_intensity": 3.5},
        "ssgi": {"intensity": 2.0, "radius": 0.45},
        "ssr_enable": True,
        "diffusion_boost": 1.65,
        "ultra": {
            "shadow_distance": 240.0, "char_shadow_distance": 100.0, "shadow_res": 4096,
            "scene_lod_bias": 4.0, "char_lod_scale": 2.0,
            "outline_scale": 0.75, "outline_enabled": True, "bloom_intensity": 2.5, "ssgi_enabled": True,
        },
        "nvidia": {"dlss_preset_key": "preset_k", "dlss_dlaa": True},
    },
    "nextgen_filmic_rtx": {
        "name": "Next-Gen Filmic RPG (No Outlines)",
        "tag": "Zero anime ink lines, rich OLED blacks, natural skin & UE5 depth",
        "description": (
            "Removes the cartoon black Sobel outlines completely for a clean next-gen JRPG look "
            "(FF7 Rebirth / Granblue Relink feel). Deepens contrast, eliminates grey haze, boosts SSGI "
            "& reflections, and pairs controlled cinematic bloom with native 1440p DLAA."
        ),
        "lut_grade": "nextgen_filmic_rtx",
        "fastbloom": {"threshold": 0.875, "intensity": 2.25, "scatter": 0.75, "flare_intensity": 1.5},
        "ssgi": {"intensity": 1.85, "radius": 0.45},
        "ssr_enable": True,
        "diffusion_boost": 1.15,
        "ultra": {
            "shadow_distance": 220.0, "char_shadow_distance": 100.0, "shadow_res": 4096,
            "scene_lod_bias": 4.0, "char_lod_scale": 2.0,
            "outline_scale": 0.0, "outline_enabled": False, "bloom_intensity": 1.8, "ssgi_enabled": True,
        },
        "nvidia": {"dlss_preset_key": "preset_k", "dlss_dlaa": True},
    },
    "celestial_pastel_bloom": {
        "name": "Celestial Pastel Glow (Idol / Screenshot)",
        "tag": "Airy pearl highlights, soft rose-lavender glow & heavenly bloom",
        "description": (
            "Designed for character showcase, dancing, and taking dreamy screenshots anywhere in the world. "
            "Brightens shadows with a soft pastel tint, adds lush pearlescent bloom halos around lights and "
            "white outfits, and keeps delicate thin anime outlines (0.6x)."
        ),
        "lut_grade": "celestial_pastel_bloom",
        "fastbloom": {"threshold": 0.625, "intensity": 3.5, "scatter": 0.875, "flare_intensity": 2.75},
        "ssgi": {"intensity": 1.75, "radius": 0.40},
        "ssr_enable": True,
        "diffusion_boost": 1.8,
        "ultra": {
            "shadow_distance": 200.0, "char_shadow_distance": 110.0, "shadow_res": 4096,
            "scene_lod_bias": 3.5, "char_lod_scale": 2.2,
            "outline_scale": 0.6, "outline_enabled": True, "bloom_intensity": 2.4, "ssgi_enabled": True,
        },
        "nvidia": {"dlss_preset_key": "preset_k", "dlss_dlaa": True},
    },
    "cyber_neon_nightlife": {
        "name": "Neon Overdrive Showcase (Ultra Obvious!)",
        "tag": "Max neon magenta/cyan bloom, deep OLED blacks & dramatic glow",
        "description": (
            "Unmistakable showcase preset! Pushes electric neon saturation, deep OLED blacks, "
            "massive HDR bloom halos (4.5x intensity) and strong anamorphic lens flares across Asterleeds "
            "and open fields so every lantern, skill effect, and skyline pops off the screen."
        ),
        "lut_grade": "cyber_neon_nightlife",
        "fastbloom": {"threshold": 0.5, "intensity": 4.5, "scatter": 0.90, "flare_intensity": 4.5},
        "ssgi": {"intensity": 2.2, "radius": 0.50},
        "ssr_enable": True,
        "diffusion_boost": 1.75,
        "ultra": {
            "shadow_distance": 220.0, "char_shadow_distance": 100.0, "shadow_res": 4096,
            "scene_lod_bias": 3.8, "char_lod_scale": 2.0,
            "outline_scale": 1.35, "outline_enabled": True, "bloom_intensity": 2.5, "ssgi_enabled": True,
        },
        "nvidia": {"dlss_preset_key": "preset_k", "dlss_dlaa": True},
    },
}


def get_world_preset_status(game_root: Path) -> dict:
    """Inspect whether any world LUTs or VolumeProfiles are currently modded."""
    st = core.load_state()
    active_key = st.get("world_graphics_preset", "stock")
    mod_luts = sum(1 for bh, _ in WORLD_LUT_BUNDLES if not core.verify_bundle_is_stock(game_root, bh))
    mod_vols = sum(1 for bh, _ in WORLD_VOLUME_BUNDLES if not core.verify_bundle_is_stock(game_root, bh))
    if mod_luts == 0 and mod_vols == 0:
        active_key = "stock"
    return {
        "active_preset": active_key,
        "modded_luts": mod_luts,
        "total_luts": len(WORLD_LUT_BUNDLES),
        "modded_volumes": mod_vols,
        "total_volumes": len(WORLD_VOLUME_BUNDLES),
        "is_stock": (mod_luts == 0 and mod_vols == 0),
    }


def _patch_volume_profile_bundle(game_root: Path, bh: int, preset: dict) -> tuple[int, int]:
    """Patch FastBloom, SSGI, Diffusion, and AnamorphicLensFlare in a scene VolumeProfile bundle."""
    loc = core.locate_bundle(game_root, bh)
    bak = core.ensure_bundle_backup(game_root, bh)
    stock_bytes = bak.read_bytes()

    env = core.UnityPy.load(stock_bytes)
    fb = preset["fastbloom"]
    sg = preset["ssgi"]
    diff_boost = float(preset.get("diffusion_boost", 1.0))

    for obj in env.objects:
        if obj.type.name != "MonoBehaviour":
            continue
        nm = obj.peek_name() or ""
        if nm == "FastBloom":
            d = bytearray(obj.get_raw_data())
            nl = struct.unpack_from("<i", d, 28)[0]
            bo = 32 + ((nl + 3) & ~3)
            if bo + 20 * 4 <= len(d):
                # word[13]=threshold (stock 1.0), word[15]=intensity (stock 1.5), word[19]=scatter (stock 0.7)
                struct.pack_into("<f", d, bo + 13 * 4, float(fb["threshold"]))
                struct.pack_into("<f", d, bo + 15 * 4, float(fb["intensity"]))
                struct.pack_into("<f", d, bo + 19 * 4, float(fb["scatter"]))
                obj.set_raw_data(bytes(d))
        elif nm == "FastAnamorphicLensFlare":
            d = bytearray(obj.get_raw_data())
            nl = struct.unpack_from("<i", d, 28)[0]
            bo = 32 + ((nl + 3) & ~3)
            if bo + 10 * 4 <= len(d):
                # word[5]=threshold (stock 3.0), word[9]=intensity (stock 1.5)
                struct.pack_into("<f", d, bo + 5 * 4, max(1.0, 3.0 / max(0.5, float(fb["flare_intensity"]) * 0.5)))
                struct.pack_into("<f", d, bo + 9 * 4, float(fb["flare_intensity"]))
                obj.set_raw_data(bytes(d))
        elif nm == "ZScreenSpaceGlobalIlluminationVolume":
            d = bytearray(obj.get_raw_data())
            nl = struct.unpack_from("<i", d, 28)[0]
            bo = 32 + ((nl + 3) & ~3)
            if bo + 8 * 4 <= len(d):
                # word[3]=intensity (stock 1.0), word[5]=radius (stock 0.293)
                struct.pack_into("<f", d, bo + 3 * 4, float(sg["intensity"]))
                struct.pack_into("<f", d, bo + 5 * 4, float(sg["radius"]))
                obj.set_raw_data(bytes(d))
        elif nm == "ZDiffusionVolume" and diff_boost != 1.0:
            d = bytearray(obj.get_raw_data())
            nl = struct.unpack_from("<i", d, 28)[0]
            bo = 32 + ((nl + 3) & ~3)
            if bo + 8 * 4 <= len(d):
                # word[3]=radius (stock 2.0), word[7]=intensity (stock 1.0)
                struct.pack_into("<f", d, bo + 3 * 4, min(4.0, 2.0 * diff_boost))
                struct.pack_into("<f", d, bo + 7 * 4, min(2.5, 1.0 * diff_boost))
                obj.set_raw_data(bytes(d))

    # Try exact LZ4HC first; fall back to Unity-native LZMA (700+ bytes smaller) padded to exact slot size!
    cab_name = next(k for k in env.file.files if k.startswith("CAB-"))
    cab_bytes = env.file.files[cab_name].save()
    packed = None
    raw_tot = 0
    try:
        packed, raw_tot, _ = core.pack_unityfs_exact(
            cab_name, cab_bytes, target_size=loc.length if loc.source_type == "pkg" else None
        )
    except ValueError:
        lzma_bytes = env.file.save(packer="lzma")
        if loc.source_type == "pkg":
            if len(lzma_bytes) > loc.length:
                raise RuntimeError(f"VolumeProfile {bh} ({len(lzma_bytes)} B) exceeds slot ({loc.length} B)")
            raw_tot = len(lzma_bytes)
            packed = lzma_bytes + b"\x00" * (loc.length - len(lzma_bytes))
        else:
            raw_tot = len(lzma_bytes)
            packed = lzma_bytes

    core._write_bundle_bytes(loc, packed)
    return raw_tot, loc.length - raw_tot


def _patch_world_lut_bundle(game_root: Path, bh: int, preset_key: str) -> tuple[int, int]:
    """Grade one world Texture3D LUT bundle on top of its exact stock day/evening/night cube."""
    import numpy as np

    loc = core.locate_bundle(game_root, bh)
    bak = core.ensure_bundle_backup(game_root, bh)
    stock_bytes = bak.read_bytes()

    env = core.UnityPy.load(stock_bytes)
    cab_name = next(k for k in env.file.files if k.startswith("CAB-"))

    # Read original stock 32x32x32 ARGB8 cube
    orig_cubes = {}
    for obj in env.objects:
        if obj.type.name == "Texture3D":
            t = obj.read_typetree()
            raw = bytes(t["image data"])
            if len(raw) == 32 * 32 * 32 * 4:
                u8 = np.frombuffer(raw, dtype=np.uint8).reshape(32, 32, 32, 4).copy()
                rgb = u8[..., 1:4].astype(np.float32) / 255.0
                graded = _grade_world_lut_rgb(rgb, preset_key)
                orig_cubes[obj.path_id] = (t, u8, graded)

    chosen = None
    raw_tot = 0
    for q in (1, 2, 4):
        for obj in env.objects:
            if obj.path_id in orig_cubes:
                t, u8, graded = orig_cubes[obj.path_id]
                out = u8.copy()
                if q == 1:
                    out[..., 1:4] = np.clip(np.round(graded * 255.0), 0, 255).astype(np.uint8)
                else:
                    s = float(q)
                    out[..., 1:4] = np.clip(np.round(graded * 255.0 / s) * s, 0, 255).astype(np.uint8)
                t["image data"] = out.tobytes()
                obj.save_typetree(t)
        cb = env.file.files[cab_name].save()
        try:
            packed, raw_tot, _ = core.pack_unityfs_exact(
                cab_name, cb, target_size=loc.length if loc.source_type == "pkg" else None
            )
            chosen = packed
            break
        except ValueError:
            continue

    if chosen is None:
        raise RuntimeError(f"Could not pack world LUT {bh} into {loc.length:,} B")

    core._write_bundle_bytes(loc, chosen)
    return raw_tot, loc.length - raw_tot


def apply_world_graphics_preset(
    game_root: Path,
    preset_key: str,
    apply_ultra_engine: bool = True,
    apply_nvidia_dlaa: bool = False,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Apply a full One-Click World Graphics & Bloom Preset (World LUTs + Hub FastBloom/SSGI + Ultra+ Engine)."""
    if preset_key not in WORLD_GRAPHICS_PRESETS:
        raise KeyError(f"Unknown world graphics preset: {preset_key}")
    preset = WORLD_GRAPHICS_PRESETS[preset_key]

    # 1. Patch all 11 primary World 3D LUT bundles (preserve each zone's day/evening/night lighting!)
    for i, (bh, name) in enumerate(WORLD_LUT_BUNDLES, 1):
        if progress_cb:
            progress_cb(f"[{i}/{len(WORLD_LUT_BUNDLES)}] Grading World LUT '{name}' ({bh})...")
        _patch_world_lut_bundle(game_root, bh, preset["lut_grade"])

    # 2. Patch all 6 primary Hub/Field VolumeProfiles (real in-world FastBloom, LensFlare, SSGI, Diffusion!)
    for i, (bh, name) in enumerate(WORLD_VOLUME_BUNDLES, 1):
        if progress_cb:
            progress_cb(f"[{i}/{len(WORLD_VOLUME_BUNDLES)}] Tuning VolumeProfile '{name}' (FastBloom + SSGI)...")
        _patch_volume_profile_bundle(game_root, bh, preset)

    # 3. Also apply paired Ultra+ engine settings (resources.assets + globalgamemanagers.assets)
    if apply_ultra_engine:
        u = preset["ultra"]
        apply_ultra_graphics_settings(
            game_root,
            shadow_distance=u["shadow_distance"],
            char_shadow_distance=u["char_shadow_distance"],
            shadow_res=u["shadow_res"],
            scene_lod_bias=u["scene_lod_bias"],
            char_lod_scale=u["char_lod_scale"],
            outline_scale=u["outline_scale"],
            outline_enabled=u["outline_enabled"],
            bloom_intensity=u["bloom_intensity"],
            ssgi_enabled=u["ssgi_enabled"],
            progress_cb=progress_cb,
        )

    # 4. Optionally enable native-res DLAA + DLSS 4 Preset K (preserving user's existing VSync/FRL!)
    if apply_nvidia_dlaa:
        try:
            cur_nv = read_nvidia_bpsr_profile()
            if cur_nv.get("available"):
                apply_nvidia_bpsr_profile(
                    dlss_preset_key=preset["nvidia"]["dlss_preset_key"],
                    dlss_dlaa=preset["nvidia"]["dlss_dlaa"],
                    vsync_key=cur_nv.get("vsync_key", "force_off"),
                    aniso_16x=cur_nv.get("aniso_16x", True),
                    max_perf=cur_nv.get("max_perf", True),
                    low_latency=cur_nv.get("low_latency", True),
                    frl_fps=cur_nv.get("frl_fps", 237),
                    progress_cb=progress_cb,
                )
        except Exception:
            pass

    st = core.load_state()
    st["world_graphics_preset"] = preset_key
    core.save_state(st)
    return get_world_preset_status(game_root)


def restore_all_world_graphics(
    game_root: Path,
    restore_ultra_engine: bool = True,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Restore ALL World 3D LUTs, VolumeProfiles, and Ultra+ engine assets to exact stock bytes."""
    for bh, name in WORLD_LUT_BUNDLES:
        bak = core.get_backup_path(bh)
        if bak.is_file() and not core.verify_bundle_is_stock(game_root, bh):
            if progress_cb:
                progress_cb(f"Restoring stock World LUT '{name}' ({bh})...")
            loc = core.locate_bundle(game_root, bh)
            core._write_bundle_bytes(loc, bak.read_bytes())

    for bh, name in WORLD_VOLUME_BUNDLES:
        bak = core.get_backup_path(bh)
        if bak.is_file() and not core.verify_bundle_is_stock(game_root, bh):
            if progress_cb:
                progress_cb(f"Restoring stock VolumeProfile '{name}' ({bh})...")
            loc = core.locate_bundle(game_root, bh)
            core._write_bundle_bytes(loc, bak.read_bytes())

    if restore_ultra_engine:
        restore_ultra_graphics_settings(game_root, progress_cb=progress_cb)

    st = core.load_state()
    st["world_graphics_preset"] = "stock"
    core.save_state(st)
    return get_world_preset_status(game_root)


def _assets_backup_path(filename: str) -> Path:
    core.ensure_dirs()
    return core.BACKUP_DIR / f"{filename}.orig"


def _ensure_assets_backup(game_root: Path, filename: str) -> Path:
    live = game_root / "BPSR_Data" / filename
    if not live.is_file():
        raise FileNotFoundError(f"{filename} not found at {live}")
    bak = _assets_backup_path(filename)
    if not bak.exists():
        shutil.copy2(live, bak)
    return bak


def _find_monobehaviour_slice(asset_bytes: bytes, env, name: str) -> tuple[int, int, int]:
    """Return (file_offset, raw_len, body_offset_in_raw) for a named MonoBehaviour."""
    for obj in env.objects:
        if obj.type.name != "MonoBehaviour":
            continue
        try:
            if obj.peek_name() != name:
                continue
        except Exception:
            continue
        raw = obj.get_raw_data()
        pos = asset_bytes.find(raw)
        if pos < 0 or asset_bytes.count(raw) != 1:
            raise RuntimeError(f"Could not uniquely locate MonoBehaviour '{name}' in assets file")
        nlen = struct.unpack_from("<i", raw, 28)[0]
        body_off = 32 + ((nlen + 3) & ~3)
        return pos, len(raw), body_off
    raise KeyError(f"MonoBehaviour '{name}' not found")


def read_ultra_graphics_settings(game_root: Path) -> dict:
    """Read current active values directly from `resources.assets` & `globalgamemanagers.assets`."""
    res_path = game_root / "BPSR_Data" / "resources.assets"
    ggm_path = game_root / "BPSR_Data" / "globalgamemanagers.assets"
    if not res_path.is_file() or not ggm_path.is_file():
        return {"available": False}

    res_bytes = res_path.read_bytes()
    ggm_bytes = ggm_path.read_bytes()
    res_env = core.UnityPy.load(res_bytes)
    ggm_env = core.UnityPy.load(ggm_bytes)

    # quality_shadows_pc: cnt(4B) + 4 grades * 124B (grade 0 = Very High / Ultra)
    # In grade 0: word[9] = shadowDistance (80f), word[11] = shadowRes (2048), word[23] = charShadowDist (40f)
    sh_off, _, sh_bo = _find_monobehaviour_slice(res_bytes, res_env, "quality_shadows_pc")
    sh_g0 = sh_off + sh_bo + 4
    shadow_distance = struct.unpack_from("<f", res_bytes, sh_g0 + 9 * 4)[0]
    shadow_res = struct.unpack_from("<i", res_bytes, sh_g0 + 11 * 4)[0]
    char_shadow_distance = struct.unpack_from("<f", res_bytes, sh_g0 + 23 * 4)[0]

    # quality_scenedetails_pc: cnt(4B) + 4 grades * 56B
    # In grade 0: word[7] = lodBias (2.0f)
    sc_off, _, sc_bo = _find_monobehaviour_slice(res_bytes, res_env, "quality_scenedetails_pc")
    sc_g0 = sc_off + sc_bo + 4
    scene_lod_bias = struct.unpack_from("<f", res_bytes, sc_g0 + 7 * 4)[0]

    # quality_chardetails_pc: cnt(4B) + 4 grades * 96B
    # In grade 0: words[4..8] = 12f, 24f, 36f, 48f, 40f (baseline 48f at word[7])
    ch_off, _, ch_bo = _find_monobehaviour_slice(res_bytes, res_env, "quality_chardetails_pc")
    ch_g0 = ch_off + ch_bo + 4
    char_lod_d3 = struct.unpack_from("<f", res_bytes, ch_g0 + 7 * 4)[0]
    char_lod_scale = round(char_lod_d3 / 48.0, 2) if char_lod_d3 > 1.0 else 1.0

    # globalgamemanagers.assets passes
    # SobelOutlineFinal: word[2]=runtime enabled(1), word[9]=thickness/scale (1.2f)
    so_off, _, so_bo = _find_monobehaviour_slice(ggm_bytes, ggm_env, "SobelOutlineFinal")
    sobel_en = struct.unpack_from("<i", ggm_bytes, so_off + so_bo + 8)[0]
    outline_scale = struct.unpack_from("<f", ggm_bytes, so_off + so_bo + 9 * 4)[0]

    # Outline: word[2]=runtime enabled(1)
    ol_off, _, ol_bo = _find_monobehaviour_slice(ggm_bytes, ggm_env, "Outline")
    outline_en = struct.unpack_from("<i", ggm_bytes, ol_off + ol_bo + 8)[0]

    # AdvancedBloomRender: word[10]=intensity (1.5f)
    bl_off, _, bl_bo = _find_monobehaviour_slice(ggm_bytes, ggm_env, "AdvancedBloomRender")
    bloom_intensity = struct.unpack_from("<f", ggm_bytes, bl_off + bl_bo + 10 * 4)[0]

    # ScreenSpaceGlobalIllumination: word[2]=runtime enabled(1)
    gi_off, _, gi_bo = _find_monobehaviour_slice(ggm_bytes, ggm_env, "ScreenSpaceGlobalIllumination")
    ssgi_en = struct.unpack_from("<i", ggm_bytes, gi_off + gi_bo + 8)[0]

    res_bak = _assets_backup_path("resources.assets")
    ggm_bak = _assets_backup_path("globalgamemanagers.assets")
    is_stock = (
        (not res_bak.exists() or res_bytes == res_bak.read_bytes())
        and (not ggm_bak.exists() or ggm_bytes == ggm_bak.read_bytes())
    )

    return {
        "available": True,
        "is_stock": is_stock,
        "has_backups": res_bak.exists() or ggm_bak.exists(),
        "shadow_distance": round(float(shadow_distance), 1),
        "char_shadow_distance": round(float(char_shadow_distance), 1),
        "shadow_res": int(shadow_res),
        "scene_lod_bias": round(float(scene_lod_bias), 2),
        "char_lod_scale": float(char_lod_scale),
        "outline_scale": round(float(outline_scale), 2),
        "outline_enabled": bool(outline_en and sobel_en),
        "bloom_intensity": round(float(bloom_intensity), 2),
        "ssgi_enabled": bool(ssgi_en),
    }


def apply_ultra_graphics_settings(
    game_root: Path,
    shadow_distance: float = 160.0,
    char_shadow_distance: float = 75.0,
    shadow_res: int = 4096,
    scene_lod_bias: float = 3.0,
    char_lod_scale: float = 1.6,
    outline_scale: float = 0.9,
    outline_enabled: bool = True,
    bloom_intensity: float = 1.15,
    ssgi_enabled: bool = True,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Apply Ultra+ graphics overrides cleanly from stock backups (exact file sizes preserved)."""
    if progress_cb:
        progress_cb("Ensuring stock backups of resources.assets & globalgamemanagers.assets...")
    res_bak = _ensure_assets_backup(game_root, "resources.assets")
    ggm_bak = _ensure_assets_backup(game_root, "globalgamemanagers.assets")

    res_orig = res_bak.read_bytes()
    ggm_orig = ggm_bak.read_bytes()
    res_buf = bytearray(res_orig)
    ggm_buf = bytearray(ggm_orig)

    res_env = core.UnityPy.load(res_orig)
    ggm_env = core.UnityPy.load(ggm_orig)

    if progress_cb:
        progress_cb("Patching PC quality presets (shadows, scene LOD, character LOD)...")

    # 1. quality_shadows_pc — patch grade[0] (Ultra/Very High) and proportionally boost grade[1] (High)
    sh_off, _, sh_bo = _find_monobehaviour_slice(res_orig, res_env, "quality_shadows_pc")
    sh_g0 = sh_off + sh_bo + 4
    sres = 4096 if int(shadow_res) >= 4096 else 2048
    struct.pack_into("<f", res_buf, sh_g0 + 9 * 4, float(shadow_distance))
    struct.pack_into("<i", res_buf, sh_g0 + 11 * 4, sres)
    struct.pack_into("<f", res_buf, sh_g0 + 23 * 4, float(char_shadow_distance))

    # 2. quality_scenedetails_pc — patch grade[0] lodBias (word[7])
    sc_off, _, sc_bo = _find_monobehaviour_slice(res_orig, res_env, "quality_scenedetails_pc")
    sc_g0 = sc_off + sc_bo + 4
    struct.pack_into("<f", res_buf, sc_g0 + 7 * 4, float(scene_lod_bias))

    # 3. quality_chardetails_pc — scale character LOD transition distances & draw counts in grade[0]
    ch_off, _, ch_bo = _find_monobehaviour_slice(res_orig, res_env, "quality_chardetails_pc")
    ch_g0 = ch_off + ch_bo + 4
    scale = max(0.5, min(3.0, float(char_lod_scale)))
    for wi, base_dist in ((4, 12.0), (5, 24.0), (6, 36.0), (7, 48.0), (8, 40.0), (19, 20.0), (20, 30.0), (21, 50.0), (22, 120.0)):
        struct.pack_into("<f", res_buf, ch_g0 + wi * 4, base_dist * scale)
    # Also reduce screen-height culling thresholds inversely so characters don't pop out early
    inv_scale = max(0.35, 1.0 / scale)
    for wi, base_thr in ((9, 0.03), (10, 0.01), (11, 0.005), (12, 0.03), (13, 0.01), (14, 0.005)):
        struct.pack_into("<f", res_buf, ch_g0 + wi * 4, base_thr * inv_scale)

    if progress_cb:
        progress_cb("Patching ZRenderPipeline passes (Outlines, Bloom, SSGI)...")

    # 4. SobelOutlineFinal & Outline (ALWAYS keep w[0]=1 instantiated; toggle w[2] runtime enable!)
    so_off, _, so_bo = _find_monobehaviour_slice(ggm_orig, ggm_env, "SobelOutlineFinal")
    struct.pack_into("<i", ggm_buf, so_off + so_bo + 8, 1 if outline_enabled else 0)
    struct.pack_into("<f", ggm_buf, so_off + so_bo + 9 * 4, float(outline_scale if outline_enabled else 0.0))

    ol_off, _, ol_bo = _find_monobehaviour_slice(ggm_orig, ggm_env, "Outline")
    struct.pack_into("<i", ggm_buf, ol_off + ol_bo + 8, 1 if outline_enabled else 0)

    # 5. AdvancedBloomRender
    bl_off, _, bl_bo = _find_monobehaviour_slice(ggm_orig, ggm_env, "AdvancedBloomRender")
    struct.pack_into("<f", ggm_buf, bl_off + bl_bo + 10 * 4, float(bloom_intensity))

    # 6. ScreenSpaceGlobalIllumination (toggle w[2] runtime enable, keep w[0]=1 instantiated!)
    gi_off, _, gi_bo = _find_monobehaviour_slice(ggm_orig, ggm_env, "ScreenSpaceGlobalIllumination")
    struct.pack_into("<i", ggm_buf, gi_off + gi_bo + 8, 1 if ssgi_enabled else 0)

    assert len(res_buf) == len(res_orig) and len(ggm_buf) == len(ggm_orig)

    if progress_cb:
        progress_cb("Writing patched resources.assets & globalgamemanagers.assets...")
    (game_root / "BPSR_Data" / "resources.assets").write_bytes(bytes(res_buf))
    (game_root / "BPSR_Data" / "globalgamemanagers.assets").write_bytes(bytes(ggm_buf))

    # Clean separation from FPS Max mode: if FPS Max had patched globalgamemanagers (skinWeights/mipLimit/PhysX),
    # restore stock globalgamemanagers and mark FPS Max inactive so Ultra+ and FPS Max NEVER overlap!
    ggm_core_bak = _assets_backup_path("globalgamemanagers")
    if ggm_core_bak.is_file():
        if progress_cb:
            progress_cb("Clearing FPS-Max Unity core overrides (restoring stock globalgamemanagers)...")
        shutil.copy2(ggm_core_bak, game_root / "BPSR_Data" / "globalgamemanagers")
    fps_state_file = core.APP_DATA_DIR / "fps_max_state.json"
    if fps_state_file.exists():
        try:
            fps_state_file.write_text(json.dumps({"active": False}, indent=2), encoding="utf-8")
        except Exception:
            pass

    return read_ultra_graphics_settings(game_root)


def restore_ultra_graphics_settings(
    game_root: Path,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    for fname in ("resources.assets", "globalgamemanagers.assets"):
        bak = _assets_backup_path(fname)
        if bak.is_file():
            if progress_cb:
                progress_cb(f"Restoring stock {fname}...")
            shutil.copy2(bak, game_root / "BPSR_Data" / fname)
    return read_ultra_graphics_settings(game_root)


# =============================================================================
# 5. Photo Mode Album Manager & Upscaler (`AppData\LocalLow\bokura\BPSR`)
# =============================================================================

@dataclass
class PhotoItem:
    path: Path
    category: str       # "OriginalPhoto" | "RenderPhoto"
    filename: str
    size_bytes: int
    width: int
    height: int
    timestamp_str: str


def bpsr_photo_base_dir() -> Path:
    return Path(os.environ.get("USERPROFILE", str(Path.home()))) / "AppData" / "LocalLow" / "bokura" / "BPSR"


def _png_dimensions(path: Path) -> tuple[int, int]:
    try:
        with path.open("rb") as f:
            hdr = f.read(24)
        if len(hdr) >= 24 and hdr[:8] == b"\x89PNG\r\n\x1a\n":
            w, h = struct.unpack(">II", hdr[16:24])
            return int(w), int(h)
    except Exception:
        pass
    return 0, 0


def _format_photo_timestamp(filename: str, path: Path) -> str:
    stem = path.stem
    if len(stem) >= 14 and stem[:14].isdigit():
        s = stem[:14]
        return f"{s[0:4]}-{s[4:6]}-{s[6:8]} {s[8:10]}:{s[10:12]}:{s[12:14]}"
    try:
        return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(path.stat().st_mtime))
    except Exception:
        return ""


def scan_bpsr_photos(include_thumbnails: bool = False) -> list[PhotoItem]:
    """Scan BPSR's local Photo Mode folders (`OriginalPhoto`, `RenderPhoto`, optionally `ThumbnailPhoto`)."""
    base = bpsr_photo_base_dir()
    cats = ["OriginalPhoto", "RenderPhoto"]
    if include_thumbnails:
        cats.append("ThumbnailPhoto")
    items: list[PhotoItem] = []
    for cat in cats:
        d = base / cat
        if not d.is_dir():
            continue
        for p in d.rglob("*.png"):
            if not p.is_file():
                continue
            w, h = _png_dimensions(p)
            items.append(
                PhotoItem(
                    path=p,
                    category=cat,
                    filename=p.name,
                    size_bytes=p.stat().st_size,
                    width=w,
                    height=h,
                    timestamp_str=_format_photo_timestamp(p.name, p),
                )
            )
    items.sort(key=lambda x: x.timestamp_str, reverse=True)
    return items


def export_photo(
    src_path: Path,
    dest_path: Path,
    scale: float = 1.0,
    sharpen: bool = False,
    jpeg_quality: Optional[int] = None,
) -> Path:
    """Export a photo with optional Lanczos 2x/4K upscaling and subtle unsharp mask."""
    dest_path.parent.mkdir(parents=True, exist_ok=True)
    if abs(scale - 1.0) < 1e-3 and not sharpen and dest_path.suffix.lower() == ".png":
        shutil.copy2(src_path, dest_path)
        return dest_path

    from PIL import Image, ImageFilter

    with Image.open(src_path) as im:
        im.load()
        if scale > 1.01:
            new_size = (max(1, int(round(im.width * scale))), max(1, int(round(im.height * scale))))
            im = im.resize(new_size, Image.Resampling.LANCZOS)
        if sharpen:
            im = im.filter(ImageFilter.UnsharpMask(radius=1.2, percent=95, threshold=2))
        if dest_path.suffix.lower() in (".jpg", ".jpeg"):
            im.convert("RGB").save(dest_path, quality=jpeg_quality or 96, subsampling=0)
        else:
            im.save(dest_path, optimize=True)
    return dest_path


# =============================================================================
# 6. Photo Mode In-Game Filter 3D LUT Studio (6 Live-Swappable Shader LUT Slots)
#    Targets `lut_camerasys_001`..`006` Texture3D bundles in StreamingAssets/container/
#    Uses exact-size LZ4HC UnityFS v8 repacking from stock backups — 100% reversible!
# =============================================================================

CAMERA_LUT_SLOTS = [
    ("lut_camerasys_001", 3670278079, "Filter 1 (Slot 01)"),
    ("lut_camerasys_002", 666778752,  "Filter 2 (Slot 02)"),
    ("lut_camerasys_003", 1958246721, "Filter 3 (Slot 03)"),
    ("lut_camerasys_004", 3249714690, "Filter 4 (Slot 04)"),
    ("lut_camerasys_005", 246215363,  "Filter 5 (Slot 05)"),
    ("lut_camerasys_006", 1537683332, "Filter 6 (Slot 06)"),
]

# Slot 4 (`lut_camerasys_004`) is BPSR's neutral ACES/LogC cube — we grade directly on top of
# its verified stock baseline so all highlights, shadows, and HDR exposure stay calibrated!
_NEUTRAL_LUT_BUNDLE_HASH = 3249714690


def _scurve(v, strength: float):
    import numpy as np
    t = np.tanh(0.5 * strength)
    return np.clip(0.5 + np.tanh((v - 0.5) * strength) / (2.0 * t), 0.0, 1.0)


def _saturate(r, g, b, mult: float):
    import numpy as np
    l = 0.2126 * r + 0.7152 * g + 0.0722 * b
    return (
        np.clip(l + (r - l) * mult, 0.0, 1.0),
        np.clip(l + (g - l) * mult, 0.0, 1.0),
        np.clip(l + (b - l) * mult, 0.0, 1.0),
    )


def _lut_rtx_hdr(r, g, b):
    import numpy as np
    # Deep OLED blacks + punchy ACES highlights + vivid 1.6x color + warm-gold/cool-teal split
    r = _scurve(np.power(np.clip(r, 0, 1), 1.16), 2.8)
    g = _scurve(np.power(np.clip(g, 0, 1), 1.16), 2.8)
    b = _scurve(np.power(np.clip(b, 0, 1), 1.16), 2.8)
    l = 0.2126 * r + 0.7152 * g + 0.0722 * b
    sh, hi = (1.0 - l) ** 2, l ** 2
    r = np.clip(r + 0.16 * hi - 0.07 * sh, 0, 1)
    g = np.clip(g + 0.06 * hi + 0.03 * sh, 0, 1)
    b = np.clip(b - 0.09 * hi + 0.18 * sh, 0, 1)
    return _saturate(r, g, b, 1.60)


def _lut_cyberpunk_neon(r, g, b):
    import numpy as np
    # Hyper-obvious Cyberpunk Neon: electric indigo shadows + hot neon magenta/cyan highlights
    r, g, b = _scurve(r, 3.0), _scurve(g, 3.0), _scurve(b, 3.0)
    l = 0.2126 * r + 0.7152 * g + 0.0722 * b
    sh, mid, hi = (1.0 - l) ** 2, 4.0 * l * (1.0 - l), l ** 2
    r2 = np.clip(r * 1.20 + 0.36 * mid + 0.14 * hi - 0.10 * sh, 0, 1)
    g2 = np.clip(g * 0.65 + 0.26 * hi - 0.08 * sh, 0, 1)
    b2 = np.clip(b * 1.35 + 0.30 * sh + 0.22 * hi, 0, 1)
    return _saturate(r2, g2, b2, 1.65)


def _lut_shinkai_sunset(r, g, b):
    import numpy as np
    # Makoto Shinkai Anime Sunset: radiant golden-amber skies, crisp twilight violet shadows
    r, g, b = _scurve(r, 2.4), _scurve(g, 2.4), _scurve(b, 2.4)
    l = 0.2126 * r + 0.7152 * g + 0.0722 * b
    sh, hi = (1.0 - l) ** 2, l ** 2
    r2 = np.clip(r * 1.20 + 0.24 * hi + 0.06 * sh, 0, 1)
    g2 = np.clip(g * 1.00 + 0.10 * hi - 0.06 * sh, 0, 1)
    b2 = np.clip(b * 0.78 - 0.14 * hi + 0.24 * sh, 0, 1)
    return _saturate(r2, g2, b2, 1.50)


def _lut_moonlight_fantasy(r, g, b):
    import numpy as np
    # Ethereal Moonlight Fantasy: silver-cyan luminescent highlights + deep sapphire shadows
    r, g, b = _scurve(r, 2.5), _scurve(g, 2.5), _scurve(b, 2.5)
    l = 0.2126 * r + 0.7152 * g + 0.0722 * b
    sh, hi = (1.0 - l) ** 2, l ** 2
    r2 = np.clip(r * 0.70 + 0.12 * hi + 0.04 * sh, 0, 1)
    g2 = np.clip(g * 0.96 + 0.18 * hi - 0.02 * sh, 0, 1)
    b2 = np.clip(b * 1.36 + 0.24 * hi + 0.20 * sh, 0, 1)
    return _saturate(r2, g2, b2, 1.45)


def _lut_sincity_noir(r, g, b):
    import numpy as np
    # Dramatic Sin City B&W Noir with Selective Vivid Red/Rose Pop (impossible to miss!)
    l = 0.2126 * r + 0.7152 * g + 0.0722 * b
    bw = _scurve(l, 3.2)
    redness = np.clip((r - np.maximum(g, b)) * 4.0, 0.0, 1.0)
    return (
        np.clip(bw * (1.0 - redness) + np.clip(r * 1.45, 0, 1) * redness, 0, 1),
        np.clip(bw * (1.0 - redness) + (g * 0.24) * redness, 0, 1),
        np.clip(bw * (1.0 - redness) + (b * 0.32) * redness, 0, 1),
    )


def _lut_sakura_dream(r, g, b):
    import numpy as np
    # Dreamy Sakura Pastel Bloom: lifted rose-velvet shadows, luminous warm-pink highlights
    r, g, b = _scurve(r, 1.9), _scurve(g, 1.9), _scurve(b, 1.9)
    r2 = np.clip(0.08 + r * 1.06 + 0.11 * (1.0 - b), 0, 1)
    g2 = np.clip(0.02 + g * 0.87 + 0.06 * r, 0, 1)
    b2 = np.clip(0.09 + b * 0.96 + 0.13 * r, 0, 1)
    return _saturate(r2, g2, b2, 1.38)


CAMERA_LUT_PRESETS = {
    "rtx_hdr": {
        "label": "RTX HDR Ultra-Vivid (OLED Blacks + Gold/Teal Split)",
        "fn": _lut_rtx_hdr,
    },
    "cyberpunk_neon": {
        "label": "Cyberpunk Neon Overdrive (Electric Magenta/Cyan — Super Obvious!)",
        "fn": _lut_cyberpunk_neon,
    },
    "shinkai_sunset": {
        "label": "Makoto Shinkai Sunset Anime (Golden Sky + Twilight Shadows)",
        "fn": _lut_shinkai_sunset,
    },
    "moonlight_fantasy": {
        "label": "Moonlight Fantasy Glow (Silver-Cyan + Deep Sapphire)",
        "fn": _lut_moonlight_fantasy,
    },
    "sincity_noir": {
        "label": "Sin City Noir + Red Pop (B&W + Selective Crimson — Instant Proof!)",
        "fn": _lut_sincity_noir,
    },
    "sakura_dream": {
        "label": "Sakura Pastel Dream (Lifted Rose Glow + Soft HDR)",
        "fn": _lut_sakura_dream,
    },
}

DEFAULT_CAMERA_LUT_PACK = {
    "lut_camerasys_001": "rtx_hdr",
    "lut_camerasys_002": "cyberpunk_neon",
    "lut_camerasys_003": "shinkai_sunset",
    "lut_camerasys_004": "moonlight_fantasy",
    "lut_camerasys_005": "sincity_noir",
    "lut_camerasys_006": "sakura_dream",
}


def _load_neutral_lut_baseline(game_root: Path):
    import numpy as np
    bak = core.ensure_bundle_backup(game_root, _NEUTRAL_LUT_BUNDLE_HASH)
    env = core.UnityPy.load(bak.read_bytes())
    for obj in env.objects:
        if obj.type.name == "Texture3D":
            raw = bytes(obj.read_typetree()["image data"])
            arr = np.frombuffer(raw, dtype=np.uint8).reshape(32, 32, 32, 4)
            return arr[..., 1:4].astype(np.float32) / 255.0
    raise RuntimeError("Could not read baseline Texture3D from lut_camerasys_004")


def _build_graded_lut_bytes(base_f, preset_key: str, quant_step: int = 1) -> bytes:
    import numpy as np
    fn = CAMERA_LUT_PRESETS[preset_key]["fn"]
    r, g, b = fn(base_f[..., 0].copy(), base_f[..., 1].copy(), base_f[..., 2].copy())
    out = np.zeros((32, 32, 32, 4), dtype=np.uint8)
    if quant_step <= 1:
        out[..., 1] = np.clip(np.round(r * 255.0), 0, 255).astype(np.uint8)
        out[..., 2] = np.clip(np.round(g * 255.0), 0, 255).astype(np.uint8)
        out[..., 3] = np.clip(np.round(b * 255.0), 0, 255).astype(np.uint8)
    else:
        s = float(quant_step)
        out[..., 1] = np.clip(np.round(r * 255.0 / s) * s, 0, 255).astype(np.uint8)
        out[..., 2] = np.clip(np.round(g * 255.0 / s) * s, 0, 255).astype(np.uint8)
        out[..., 3] = np.clip(np.round(b * 255.0 / s) * s, 0, 255).astype(np.uint8)
    return out.tobytes()


def get_camera_lut_status(game_root: Path) -> dict:
    """Return current stock/modded status of all 6 Photo Mode LUT slots."""
    st = core.load_state()
    active_map = st.get("camera_luts", {})
    rows = []
    any_modded = False
    for slot_name, bh, ui_label in CAMERA_LUT_SLOTS:
        is_stock = core.verify_bundle_is_stock(game_root, bh)
        if not is_stock:
            any_modded = True
        rows.append({
            "slot": slot_name,
            "bundle_hash": bh,
            "ui_label": ui_label,
            "is_stock": is_stock,
            "preset_key": "stock" if is_stock else active_map.get(slot_name, "custom"),
        })
    return {"any_modded": any_modded, "slots": rows}


def apply_camera_lut_slot(
    game_root: Path,
    slot_name: str,
    preset_key: str,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Patch one Photo Mode LUT slot (`lut_camerasys_001`..`006`) with a dramatic custom 3D LUT."""
    slot_lookup = {s: bh for s, bh, _ in CAMERA_LUT_SLOTS}
    if slot_name not in slot_lookup:
        raise KeyError(f"Unknown Photo Mode LUT slot: {slot_name}")
    bh = slot_lookup[slot_name]
    loc = core.locate_bundle(game_root, bh)
    bak = core.ensure_bundle_backup(game_root, bh)

    if preset_key == "stock":
        if progress_cb:
            progress_cb(f"Restoring stock {slot_name} (bundle {bh})...")
        core._write_bundle_bytes(loc, bak.read_bytes())
        st = core.load_state()
        st.setdefault("camera_luts", {}).pop(slot_name, None)
        core.save_state(st)
        return {"slot": slot_name, "preset_key": "stock", "raw_size": loc.length, "headroom": 0, "quant_step": 0}

    if preset_key not in CAMERA_LUT_PRESETS:
        raise KeyError(f"Unknown LUT preset: {preset_key}")

    if progress_cb:
        progress_cb(f"Building 3D LUT '{preset_key}' for {slot_name} ({loc.file_path.name})...")
    base_f = _load_neutral_lut_baseline(game_root)
    stock_bytes = bak.read_bytes()

    # Try exact LZ4HC level 12 (identical codec=3 to stock) at highest precision that fits the fixed pkg slot!
    # Step 1 (full 8-bit) -> Step 2 -> Step 4 (indistinguishable with GPU trilinear 3D LUT sampling).
    chosen_packed = None
    chosen_raw = 0
    chosen_trail = 0
    chosen_q = 1
    for q in (1, 2, 4, 8):
        lut_bytes = _build_graded_lut_bytes(base_f, preset_key, quant_step=q)
        env = core.UnityPy.load(stock_bytes)
        cab_name = next(k for k in env.file.files if k.startswith("CAB-"))
        for obj in env.objects:
            if obj.type.name == "Texture3D":
                tree = obj.read_typetree()
                tree["image data"] = lut_bytes
                tree["m_DataSize"] = len(lut_bytes)
                obj.save_typetree(tree)
        cab_bytes = env.file.files[cab_name].save()
        try:
            packed, raw_tot, trailing = core.pack_unityfs_exact(
                cab_name,
                cab_bytes,
                target_size=loc.length if loc.source_type == "pkg" else None,
            )
            chosen_packed = packed
            chosen_raw = raw_tot
            chosen_trail = trailing
            chosen_q = q
            break
        except ValueError:
            continue

    if chosen_packed is None:
        raise RuntimeError(f"Could not pack LUT '{preset_key}' into {slot_name} ({loc.length:,} B)")

    if progress_cb:
        progress_cb(
            f"Writing {slot_name} -> {loc.file_path.name} (LZ4HC q={chosen_q}, {chosen_raw:,}/{loc.length:,} B, +{chosen_trail:,} B headroom)..."
        )
    core._write_bundle_bytes(loc, chosen_packed)
    st = core.load_state()
    st.setdefault("camera_luts", {})[slot_name] = preset_key
    core.save_state(st)
    return {
        "slot": slot_name,
        "preset_key": preset_key,
        "raw_size": chosen_raw,
        "headroom": chosen_trail,
        "quant_step": chosen_q,
    }


def apply_camera_lut_pack(
    game_root: Path,
    slot_to_preset: dict[str, str],
    progress_cb: Optional[Callable[[str], None]] = None,
) -> list[dict]:
    results = []
    for slot_name, preset_key in slot_to_preset.items():
        results.append(apply_camera_lut_slot(game_root, slot_name, preset_key, progress_cb=progress_cb))
    return results


def restore_all_camera_luts(
    game_root: Path,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> None:
    for slot_name, _, _ in CAMERA_LUT_SLOTS:
        apply_camera_lut_slot(game_root, slot_name, "stock", progress_cb=progress_cb)


# =============================================================================
# 7. NVIDIA DLSS On-Screen Verification HUD (Official NGXCore Registry Toggle)
# =============================================================================

def read_dlss_hud_indicator() -> bool:
    import winreg
    try:
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\NVIDIA Corporation\Global\NGXCore") as k:
            val, _ = winreg.QueryValueEx(k, "ShowDlssIndicator")
            return int(val) == 1024
    except Exception:
        return False


def set_dlss_hud_indicator(enabled: bool) -> bool:
    """Toggle NVIDIA's official bottom-left DLSS overlay (shows live version, Preset K, and render resolution)."""
    import winreg
    val = 1024 if enabled else 0
    try:
        with winreg.OpenKey(
            winreg.HKEY_LOCAL_MACHINE,
            r"SOFTWARE\NVIDIA Corporation\Global\NGXCore",
            0,
            winreg.KEY_SET_VALUE,
        ) as k:
            winreg.SetValueEx(k, "ShowDlssIndicator", 0, winreg.REG_DWORD, val)
        return True
    except PermissionError:
        # Escalate just the single reg.exe write cleanly via UAC if not running elevated
        import subprocess
        cmd = (
            f'reg add "HKLM\\SOFTWARE\\NVIDIA Corporation\\Global\\NGXCore" '
            f'/v ShowDlssIndicator /t REG_DWORD /d {val} /f'
        )
        rc = ctypes.windll.shell32.ShellExecuteW(None, "runas", "cmd.exe", f"/c {cmd}", None, 0)
        if rc <= 32:
            raise RuntimeError("Administrator permission was declined while toggling ShowDlssIndicator.")
        time.sleep(0.6)
        return read_dlss_hud_indicator() == enabled


# =============================================================================
# 8. Live BPSR.exe FPS, Frame-Time, VSync & Bottleneck Scanner (DXGI ETW)
# =============================================================================

def scan_live_bpsr_fps(
    duration_sec: float = 2.5,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Measure live BPSR.exe FPS, 1% low, frame times, SyncInterval, and GPU/CPU load via Windows DXGI ETW.

    Uses zero DLL injection and never touches BPSR.exe memory — reads kernel DXGI Present events
    directly via `logman` + `xperf` plus `nvidia-smi`.
    """
    import re
    import subprocess
    import tempfile

    out = {
        "running": False,
        "pid": None,
        "avg_fps": 0.0,
        "median_fps": 0.0,
        "low_1pct_fps": 0.0,
        "min_ms": 0.0,
        "max_ms": 0.0,
        "frames": 0,
        "duration_s": 0.0,
        "sync_intervals": [],
        "gpu_util_pct": None,
        "vram_used_mb": None,
        "vram_total_mb": None,
        "dlss_loaded": None,
        "summary": "",
        "error": None,
    }

    p = subprocess.run(
        ["tasklist", "/FI", "IMAGENAME eq BPSR.exe", "/FO", "CSV", "/NH"],
        capture_output=True, text=True, creationflags=0x08000000,
    )
    m = re.search(r'"BPSR\.exe","(\d+)"', p.stdout, re.I)
    if not m:
        out["error"] = "BPSR.exe is not currently running."
        return out

    pid = int(m.group(1))
    out["running"] = True
    out["pid"] = pid

    # Query GPU load via nvidia-smi (non-fatal if unavailable)
    try:
        nv = subprocess.run(
            ["nvidia-smi", "--query-gpu=utilization.gpu,memory.used,memory.total", "--format=csv,noheader,nounits"],
            capture_output=True, text=True, timeout=3, creationflags=0x08000000,
        )
        if nv.returncode == 0 and nv.stdout.strip():
            parts = [x.strip() for x in nv.stdout.strip().splitlines()[0].split(",")]
            if len(parts) >= 3:
                out["gpu_util_pct"] = int(float(parts[0]))
                out["vram_used_mb"] = int(float(parts[1]))
                out["vram_total_mb"] = int(float(parts[2]))
    except Exception:
        pass

    etl_path = Path(tempfile.gettempdir()) / f"bpsr_fps_scan_{pid}.etl"
    session = "BpsrModFpsScan"
    try:
        if etl_path.exists():
            etl_path.unlink()
        subprocess.run(["logman", "stop", session, "-ets"], capture_output=True, creationflags=0x08000000)
        if progress_cb:
            progress_cb(f"Scanning live DXGI Present events for BPSR.exe (PID {pid}) for {duration_sec:.1f}s...")
        r1 = subprocess.run(
            [
                "logman", "start", session,
                "-p", "{CA11C036-0102-4A2D-A6AD-F03CFED5D3C9}", "0xffffffff", "0x5",
                "-o", str(etl_path), "-ets",
            ],
            capture_output=True, text=True, creationflags=0x08000000,
        )
        if r1.returncode != 0:
            out["error"] = (
                "DXGI ETW capture requires elevated privileges or Performance Log Users access "
                f"(logman rc={r1.returncode}: {(r1.stderr or r1.stdout).strip()})."
            )
            return out

        time.sleep(max(1.0, float(duration_sec)))
        subprocess.run(["logman", "stop", session, "-ets"], capture_output=True, creationflags=0x08000000)

        if not etl_path.exists() or etl_path.stat().st_size == 0:
            out["error"] = "ETW trace file was empty."
            return out

        res = subprocess.run(
            ["xperf", "-i", str(etl_path), "-a", "dumper"],
            capture_output=True, text=True, errors="replace", creationflags=0x08000000,
        )
        ts: list[int] = []
        syncs: set[int] = set()
        pid_tag = f"({pid})"
        for ln in res.stdout.splitlines():
            if "Microsoft-Windows-DXGI/Present/win:Start" in ln and pid_tag in ln:
                parts = [x.strip() for x in ln.split(",")]
                if len(parts) >= 12 and parts[1].isdigit():
                    ts.append(int(parts[1]))
                    try:
                        syncs.add(int(parts[11]))
                    except ValueError:
                        pass

        out["frames"] = len(ts)
        out["sync_intervals"] = sorted(syncs)
        if len(ts) < 3:
            out["error"] = "Too few DXGI Present frames captured (is BPSR minimized?)."
            return out

        dur_s = (ts[-1] - ts[0]) / 1e6
        dts = [(ts[i + 1] - ts[i]) / 1000.0 for i in range(len(ts) - 1)]
        dts_s = sorted(dts)
        avg_fps = (len(ts) - 1) / dur_s if dur_s > 0 else 0.0
        med_ms = dts_s[len(dts_s) // 2]
        p99_ms = dts_s[min(len(dts_s) - 1, int(0.99 * len(dts_s)))]

        out["duration_s"] = round(dur_s, 3)
        out["avg_fps"] = round(avg_fps, 1)
        out["median_fps"] = round(1000.0 / med_ms, 1) if med_ms > 0 else 0.0
        out["low_1pct_fps"] = round(1000.0 / p99_ms, 1) if p99_ms > 0 else 0.0
        out["min_ms"] = round(min(dts), 2)
        out["max_ms"] = round(max(dts), 2)

        vsync_str = "In-Game VSync ON (SyncInterval=1, 120 FPS Lua cap bypassed!)" if 1 in syncs else "In-Game VSync OFF (SyncInterval=0)"
        gpu_str = f" | RTX GPU {out['gpu_util_pct']}% ({out['vram_used_mb']}/{out['vram_total_mb']} MB)" if out["gpu_util_pct"] is not None else ""
        bottleneck = ""
        if out["gpu_util_pct"] is not None and out["gpu_util_pct"] < 65 and avg_fps < 130:
            bottleneck = " — CPU/Town-bound (GPU has huge headroom; try an empty field/instance to see 160-240 FPS!)"
        out["summary"] = (
            f"Live BPSR.exe: {out['avg_fps']:.1f} FPS avg (1% Low: {out['low_1pct_fps']:.1f} FPS, "
            f"med {med_ms:.1f}ms) | {vsync_str}{gpu_str}{bottleneck}"
        )
        return out
    finally:
        try:
            if etl_path.exists():
                etl_path.unlink()
        except Exception:
            pass



