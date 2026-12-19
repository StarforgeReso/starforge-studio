"""StarForge Plugin Framework & Optional Hub Registry Manager.

Provides a modular plugin ecosystem for Global BPSR:
- Local plugin discovery under `runtime/packs/starforge_unified/Lua/plugins/<id>/`
  and user-installed plugins under `bpsr_mod_data/plugins/<id>/`.
- Per-plugin manifest (`plugin.json`), enabled state, and per-plugin config JSON.
- Optional remote HTTPS catalog synchronization configured via environment variables
  (`STARFORGE_HUB_ENDPOINT` and `STARFORGE_HUB_TOKEN`), with full offline-first fallback.
- Static Lua security audit + ZIP integrity verification (SHA-256) on all imported,
  downloaded, and submitted community plugins.
"""
from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import shutil
import ssl
import tempfile
import urllib.error
import urllib.request
import zipfile
from pathlib import Path
from typing import Any

# ---------------------------------------------------------------------------
# Optional Remote Plugin Hub Configuration (Environment Variables Only)
# Set STARFORGE_HUB_ENDPOINT and STARFORGE_HUB_TOKEN to connect a custom hub.
# When unset, StarForge operates 100% offline using local plugins.
# ---------------------------------------------------------------------------
_CACHED_ENDPOINT: tuple[str, str] | None = None

UNIFIED_PLUGINS_REL = Path("runtime") / "packs" / "starforge_unified" / "Lua" / "plugins"
MAX_PLUGIN_ZIP_BYTES = 1_572_864  # 1.5 MB hard cap for community plugins
MAX_PLUGIN_UNZIPPED_BYTES = 6 * 1024 * 1024
ALLOWED_PLUGIN_EXTS = {".lua", ".json", ".txt", ".md", ".png", ".jpg", ".jpeg"}

# Static Lua safety scanner — rejects dangerous OS/shell/FFI primitives in community uploads
_FORBIDDEN_LUA_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("os.execute", re.compile(r"\bos\s*\.\s*execute\b")),
    ("io.popen", re.compile(r"\bio\s*\.\s*popen\b")),
    ("package.loadlib", re.compile(r"\bpackage\s*\.\s*loadlib\b")),
    ("ffi.load / ffi.C", re.compile(r"\bffi\s*\.\s*(load|C|cdef)\b")),
    ("os.remove / os.rename", re.compile(r"\bos\s*\.\s*(remove|rename)\b")),
    ("debug.getregistry", re.compile(r"\bdebug\s*\.\s*(getregistry|setlocal|setupvalue|setfenv)\b")),
    ("loadfile / dofile", re.compile(r"\b(loadfile|dofile)\s*\(")),
]


def _unseal_hub_config() -> tuple[str, str]:
    """Read optional Plugin Hub endpoint and token from environment variables."""
    global _CACHED_ENDPOINT
    if _CACHED_ENDPOINT is not None:
        return _CACHED_ENDPOINT

    env_ep = os.environ.get("STARFORGE_HUB_ENDPOINT", "").strip().rstrip("/")
    env_tk = os.environ.get("STARFORGE_HUB_TOKEN", "").strip()
    if env_ep and env_tk:
        _CACHED_ENDPOINT = (env_ep, env_tk)
        return _CACHED_ENDPOINT
    return ("", "")


def _tls_context() -> ssl.SSLContext:
    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    return ctx


def _hub_request(
    path: str,
    method: str = "GET",
    body_obj: dict[str, Any] | None = None,
    timeout: float = 5.0,
) -> tuple[Any, str | None]:
    """Execute an encrypted HTTPS request to the StarForge Plugin Hub."""
    ep, tk = _unseal_hub_config()
    if not ep or not tk:
        return None, "Hub transport unavailable"

    url = f"{ep}{path}"
    data = json.dumps(body_obj).encode("utf-8") if body_obj is not None else None
    headers = {
        "apikey": tk,
        "Authorization": f"Bearer {tk}",
        "Accept": "application/json",
        "User-Agent": "StarForge-Studio/1.3",
    }
    if data is not None:
        headers["Content-Type"] = "application/json"

    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=_tls_context()) as resp:
            raw = resp.read().decode("utf-8")
            return (json.loads(raw) if raw.strip() else {}), None
    except urllib.error.HTTPError as exc:
        err_msg = f"HTTP {exc.code}"
        try:
            err_body = json.loads(exc.read().decode("utf-8"))
            if isinstance(err_body, dict) and err_body.get("message"):
                err_msg = str(err_body["message"])
        except Exception:
            pass
        return None, err_msg
    except Exception as exc:
        return None, str(exc)


def _studio_base_dir() -> Path:
    import sys
    return Path(sys._MEIPASS) if getattr(sys, "frozen", False) else Path(__file__).resolve().parent


def _user_data_dir() -> Path:
    import sys
    if getattr(sys, "frozen", False):
        base = Path(sys.executable).resolve().parent / "bpsr_mod_data"
    else:
        base = Path(__file__).resolve().parent / "bpsr_mod_data"
    base.mkdir(parents=True, exist_ok=True)
    return base


def _bundled_plugins_dir() -> Path:
    return _studio_base_dir() / UNIFIED_PLUGINS_REL


def _user_plugins_dir() -> Path:
    d = _user_data_dir() / "plugins"
    d.mkdir(parents=True, exist_ok=True)
    return d


def _state_file() -> Path:
    return _user_data_dir() / "plugins_state.json"


def _submissions_file() -> Path:
    return _user_data_dir() / "plugin_submissions.json"


def _load_state() -> dict[str, Any]:
    sf = _state_file()
    if sf.exists():
        try:
            data = json.loads(sf.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                data.setdefault("enabled", {})
                data.setdefault("configs", {})
                return data
        except Exception:
            pass
    return {"enabled": {}, "configs": {}}


def _save_state(state: dict[str, Any]) -> None:
    sf = _state_file()
    sf.parent.mkdir(parents=True, exist_ok=True)
    sf.write_text(json.dumps(state, indent=2), encoding="utf-8")


def _load_local_submissions() -> list[dict[str, Any]]:
    sf = _submissions_file()
    if sf.exists():
        try:
            rows = json.loads(sf.read_text(encoding="utf-8"))
            if isinstance(rows, list):
                return rows
        except Exception:
            pass
    return []


def _save_local_submissions(rows: list[dict[str, Any]]) -> None:
    sf = _submissions_file()
    sf.parent.mkdir(parents=True, exist_ok=True)
    sf.write_text(json.dumps(rows[-30:], indent=2), encoding="utf-8")


def _default_config_from_schema(schema: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    if not isinstance(schema, dict):
        return out
    for k, spec in schema.items():
        if isinstance(spec, dict) and "default" in spec:
            out[k] = spec["default"]
    return out


def _scan_dir(root: Path, source: str) -> dict[str, dict[str, Any]]:
    found: dict[str, dict[str, Any]] = {}
    if not root.exists():
        return found
    for child in sorted(root.iterdir()):
        if not child.is_dir():
            continue
        manifest_path = child / "plugin.json"
        if not manifest_path.exists():
            continue
        try:
            m = json.loads(manifest_path.read_text(encoding="utf-8"))
        except Exception:
            continue
        pid = str(m.get("id") or child.name).strip()
        if not pid:
            continue
        m["id"] = pid
        m["_dir"] = str(child)
        m["_source"] = source
        m.setdefault("name", pid)
        m.setdefault("version", "1.0.0")
        m.setdefault("author", "StarForge")
        m.setdefault("category", "qol")
        m.setdefault("description", "")
        m.setdefault("entrypoint", "main.lua")
        m.setdefault("icon", "fa-puzzle-piece")
        m.setdefault("tags", [])
        m.setdefault("config_schema", {})
        found[pid] = m
    return found


def validate_plugin_zip(zip_path: Path) -> tuple[dict[str, Any], bytes, str]:
    """Validate & statically audit a plugin ZIP archive before install or Hub upload.

    Returns (manifest_dict, raw_zip_bytes, sha256_hex).
    Raises ValueError on any security violation, missing file, or invalid manifest.
    """
    raw_bytes = zip_path.read_bytes()
    if len(raw_bytes) == 0:
        raise ValueError("Plugin ZIP is empty.")
    if len(raw_bytes) > MAX_PLUGIN_ZIP_BYTES:
        raise ValueError(f"Plugin ZIP exceeds maximum size ({MAX_PLUGIN_ZIP_BYTES // 1024} KB).")

    sha256_hex = hashlib.sha256(raw_bytes).hexdigest()

    with tempfile.TemporaryDirectory(prefix="sf_plugin_audit_") as tmp:
        tmp_path = Path(tmp)
        total_unpacked = 0
        with zipfile.ZipFile(zip_path, "r") as zf:
            for info in zf.infolist():
                # Block zip-slip path traversal
                target = (tmp_path / info.filename).resolve()
                if not str(target).startswith(str(tmp_path.resolve())):
                    raise ValueError(f"Blocked unsafe archive path: {info.filename}")
                if info.is_dir():
                    continue
                total_unpacked += info.file_size
                if total_unpacked > MAX_PLUGIN_UNZIPPED_BYTES:
                    raise ValueError("Unpacked plugin archive exceeds 6 MB safety limit.")
                ext = Path(info.filename).suffix.lower()
                if ext and ext not in ALLOWED_PLUGIN_EXTS:
                    raise ValueError(
                        f"Disallowed file type '{ext}' in plugin package. "
                        "Only .lua, .json, .txt, .md, and images are permitted."
                    )
            zf.extractall(tmp_path)

        manifests = list(tmp_path.rglob("plugin.json"))
        if not manifests:
            raise ValueError("ZIP does not contain a plugin.json manifest.")
        pkg_root = manifests[0].parent
        try:
            manifest = json.loads((pkg_root / "plugin.json").read_text(encoding="utf-8"))
        except Exception as exc:
            raise ValueError(f"Invalid plugin.json: {exc}") from exc

        pid = str(manifest.get("id") or "").strip().lower()
        if not re.fullmatch(r"[a-z0-9_]{3,48}", pid):
            raise ValueError("Manifest 'id' must be 3-48 lowercase letters, digits, or underscores.")
        manifest["id"] = pid

        entry = str(manifest.get("entrypoint") or "main.lua")
        entry_path = (pkg_root / entry).resolve()
        if not str(entry_path).startswith(str(pkg_root.resolve())) or not entry_path.is_file():
            raise ValueError(f"Plugin entrypoint '{entry}' is missing from archive.")

        # Static Lua security audit across every .lua file in the package
        for lua_file in pkg_root.rglob("*.lua"):
            src = lua_file.read_text(encoding="utf-8", errors="ignore")
            for label, pat in _FORBIDDEN_LUA_PATTERNS:
                if pat.search(src):
                    raise ValueError(
                        f"Security audit blocked '{lua_file.name}': disallowed API '{label}'."
                    )

        manifest.setdefault("name", pid)
        manifest.setdefault("version", "1.0.0")
        manifest.setdefault("author", "Community")
        cat = str(manifest.get("category") or "qol").strip().lower()
        manifest["category"] = cat if cat in ("combat", "qol", "gameplay", "appearance", "visuals") else "qol"
        manifest.setdefault("description", "Community StarForge plugin.")
        manifest.setdefault("icon", "fa-puzzle-piece")
        manifest.setdefault("tags", [])
        manifest.setdefault("config_schema", {})

    return manifest, raw_bytes, sha256_hex


def fetch_hub_catalog(timeout: float = 4.5) -> tuple[list[dict[str, Any]], str | None]:
    """Fetch approved official & community plugins from the StarForge Plugin Hub."""
    path = (
        "/rest/v1/plugins?select=id,name,version,author,category,description,tags,"
        "runtime_type,entrypoint,source_repo,download_url,icon,is_official,"
        "enabled_by_default,install_count,config_schema,sha256&order=category.asc,name.asc"
    )
    rows, err = _hub_request(path, method="GET", timeout=timeout)
    if err:
        return [], err
    if isinstance(rows, list):
        return rows, None
    return [], "Invalid catalog response"


def _bump_hub_install(plugin_id: str) -> None:
    """Fire-and-forget install counter update on the StarForge Hub."""
    try:
        _hub_request(
            "/rest/v1/rpc/increment_plugin_install",
            method="POST",
            body_obj={"p_plugin_id": plugin_id},
            timeout=2.5,
        )
    except Exception:
        pass


def list_plugins(include_remote: bool = True) -> dict[str, Any]:
    """Return merged local + Hub plugin catalog with live enabled state & configs."""
    state = _load_state()
    enabled_map: dict[str, bool] = state.get("enabled", {})
    configs_map: dict[str, dict[str, Any]] = state.get("configs", {})

    bundled = _scan_dir(_bundled_plugins_dir(), "bundled")
    user_installed = _scan_dir(_user_plugins_dir(), "user")
    local_all = {**bundled, **user_installed}

    remote_rows: list[dict[str, Any]] = []
    remote_err: str | None = None
    if include_remote:
        remote_rows, remote_err = fetch_hub_catalog()

    remote_by_id = {r["id"]: r for r in remote_rows if isinstance(r, dict) and r.get("id")}
    all_ids = list(dict.fromkeys([*local_all.keys(), *remote_by_id.keys()]))

    plugins: list[dict[str, Any]] = []
    for pid in all_ids:
        loc = local_all.get(pid)
        rem = remote_by_id.get(pid)
        base = dict(rem or {})
        if loc:
            base.update({k: v for k, v in loc.items() if not k.startswith("_")})
            if rem and rem.get("install_count") is not None:
                base["install_count"] = rem["install_count"]
            if rem and rem.get("source_repo") and not base.get("source_repo"):
                base["source_repo"] = rem["source_repo"]

        schema = base.get("config_schema") or {}
        defaults = _default_config_from_schema(schema)
        saved_cfg = configs_map.get(pid) or {}
        merged_cfg = {**defaults, **saved_cfg}

        installed = loc is not None
        if pid in enabled_map:
            is_enabled = bool(enabled_map[pid])
        else:
            is_enabled = bool(base.get("enabled_by_default", False)) and installed

        plugins.append({
            "id": pid,
            "name": base.get("name", pid),
            "version": base.get("version", "1.0.0"),
            "remote_version": rem.get("version") if rem else None,
            "author": base.get("author", "StarForge"),
            "category": base.get("category", "qol"),
            "description": base.get("description", ""),
            "tags": base.get("tags", []),
            "icon": base.get("icon", "fa-puzzle-piece"),
            "source_repo": base.get("source_repo"),
            "source": loc["_source"] if loc else "hub",
            "installed": installed,
            "enabled": is_enabled,
            "is_official": bool(base.get("is_official", loc is not None and loc.get("_source") == "bundled")),
            "install_count": int(base.get("install_count") or 0),
            "can_download": (not installed) and bool(rem and rem.get("sha256")),
            "config_schema": schema,
            "config": merged_cfg,
        })

    plugins.sort(key=lambda p: (not p["installed"], not p["enabled"], p["category"], p["name"].lower()))
    return {
        "plugins": plugins,
        "hub_connected": remote_err is None and include_remote,
        "enabled_count": sum(1 for p in plugins if p["installed"] and p["enabled"]),
        "installed_count": sum(1 for p in plugins if p["installed"]),
        "hub_available_count": sum(1 for p in plugins if not p["installed"]),
    }


def set_plugin_enabled(plugin_id: str, enabled: bool, game_root: Path | None = None) -> dict[str, Any]:
    state = _load_state()
    was_enabled = bool(state.get("enabled", {}).get(plugin_id, False))
    state.setdefault("enabled", {})[plugin_id] = bool(enabled)
    _save_state(state)
    if enabled and not was_enabled:
        _bump_hub_install(plugin_id)
    synced = sync_plugins_to_game(game_root) if game_root else False
    return {"ok": True, "id": plugin_id, "enabled": bool(enabled), "synced": synced}


def set_plugin_config(plugin_id: str, config: dict[str, Any], game_root: Path | None = None) -> dict[str, Any]:
    state = _load_state()
    cur = dict(state.get("configs", {}).get(plugin_id) or {})
    cur.update(config or {})
    state.setdefault("configs", {})[plugin_id] = cur
    _save_state(state)
    synced = sync_plugins_to_game(game_root) if game_root else False
    return {"ok": True, "id": plugin_id, "config": cur, "synced": synced}


def build_runtime_registry_payload() -> dict[str, Any]:
    """Build the clean Lua/plugins/registry.json manifest read by ext.plugins.host."""
    catalog = list_plugins(include_remote=False)
    entries = []
    for p in catalog["plugins"]:
        if not p["installed"]:
            continue
        entries.append({
            "id": p["id"],
            "name": p["name"],
            "version": p["version"],
            "author": p["author"],
            "category": p["category"],
            "description": p["description"],
            "entrypoint": "main.lua",
            "enabled": bool(p["enabled"]),
            "config": p["config"],
        })
    return {
        "schema_version": 1,
        "plugins": entries,
    }


def sync_plugins_to_game(game_root: Path | None) -> bool:
    """Copy bundled + user plugins and write live registry.json into <game_root>/Lua/plugins/."""
    if not game_root:
        return False
    lua_dir = Path(game_root) / "Lua"
    if not lua_dir.exists():
        return False

    dst_plugins = lua_dir / "plugins"
    dst_plugins.mkdir(parents=True, exist_ok=True)

    for src_root in (_bundled_plugins_dir(), _user_plugins_dir()):
        if not src_root.exists():
            continue
        for child in src_root.iterdir():
            if not child.is_dir() or not (child / "plugin.json").exists():
                continue
            target = dst_plugins / child.name
            if target.exists():
                shutil.rmtree(target, ignore_errors=True)
            shutil.copytree(child, target)

    payload = build_runtime_registry_payload()
    (dst_plugins / "registry.json").write_text(
        json.dumps(payload, indent=2),
        encoding="utf-8",
    )
    return True


def _extract_validated_zip_to_user_dir(zip_path: Path, pid: str) -> Path:
    dst = _user_plugins_dir() / pid
    if dst.exists():
        shutil.rmtree(dst, ignore_errors=True)
    with tempfile.TemporaryDirectory(prefix="sf_plugin_inst_") as tmp:
        tmp_path = Path(tmp)
        with zipfile.ZipFile(zip_path, "r") as zf:
            zf.extractall(tmp_path)
        pkg_root = next(tmp_path.rglob("plugin.json")).parent
        shutil.copytree(pkg_root, dst)
    return dst


def import_plugin_zip(zip_path: Path, game_root: Path | None = None) -> dict[str, Any]:
    """Validate, security-audit, and install a local custom plugin ZIP."""
    manifest, _raw, sha256_hex = validate_plugin_zip(zip_path)
    pid = manifest["id"]
    _extract_validated_zip_to_user_dir(zip_path, pid)

    state = _load_state()
    state.setdefault("enabled", {})[pid] = True
    _save_state(state)
    synced = sync_plugins_to_game(game_root) if game_root else False
    return {
        "ok": True,
        "id": pid,
        "name": manifest.get("name", pid),
        "version": manifest.get("version", "1.0.0"),
        "sha256": sha256_hex,
        "synced": synced,
    }


def submit_plugin_to_hub(
    zip_path: Path,
    submitter_note: str = "",
    author_override: str = "",
    also_install_locally: bool = True,
    game_root: Path | None = None,
) -> dict[str, Any]:
    """Validate, security-audit, and submit a community plugin ZIP for Hub review & approval."""
    manifest, raw_bytes, sha256_hex = validate_plugin_zip(zip_path)
    pid = manifest["id"]
    author = author_override.strip() or str(manifest.get("author") or "Community")

    payload = {
        "p_plugin_id": pid,
        "p_name": str(manifest.get("name", pid))[:64],
        "p_version": str(manifest.get("version", "1.0.0"))[:24],
        "p_author": author[:48],
        "p_category": manifest.get("category", "qol"),
        "p_description": str(manifest.get("description", ""))[:400],
        "p_icon": str(manifest.get("icon", "fa-puzzle-piece"))[:48],
        "p_tags": [str(t)[:24] for t in (manifest.get("tags") or [])[:8]],
        "p_config_schema": manifest.get("config_schema") or {},
        "p_package_b64": base64.b64encode(raw_bytes).decode("ascii"),
        "p_package_size": len(raw_bytes),
        "p_sha256": sha256_hex,
        "p_submitter_note": submitter_note.strip()[:300],
    }

    res, err = _hub_request(
        "/rest/v1/rpc/submit_community_plugin",
        method="POST",
        body_obj=payload,
        timeout=15.0,
    )
    if err or not isinstance(res, dict) or not res.get("ok"):
        raise RuntimeError(err or "Plugin Hub rejected the submission.")

    sub_id = str(res["submission_id"])
    local_subs = _load_local_submissions()
    local_subs.append({
        "submission_id": sub_id,
        "plugin_id": pid,
        "name": manifest.get("name", pid),
        "version": manifest.get("version", "1.0.0"),
        "status": "pending",
        "sha256": sha256_hex,
    })
    _save_local_submissions(local_subs)

    installed_locally = False
    if also_install_locally:
        _extract_validated_zip_to_user_dir(zip_path, pid)
        state = _load_state()
        state.setdefault("enabled", {})[pid] = True
        _save_state(state)
        if game_root:
            sync_plugins_to_game(game_root)
        installed_locally = True

    return {
        "ok": True,
        "submission_id": sub_id,
        "plugin_id": pid,
        "name": manifest.get("name", pid),
        "version": manifest.get("version", "1.0.0"),
        "status": "pending",
        "installed_locally": installed_locally,
    }


def list_my_submissions() -> list[dict[str, Any]]:
    """Refresh live review status for plugins submitted from this client."""
    subs = _load_local_submissions()
    updated: list[dict[str, Any]] = []
    changed = False
    for item in subs:
        sid = item.get("submission_id")
        if sid:
            res, err = _hub_request(
                "/rest/v1/rpc/get_submission_status",
                method="POST",
                body_obj={"p_submission_id": sid},
                timeout=4.0,
            )
            if not err and isinstance(res, dict) and res.get("found"):
                new_status = res.get("status", item.get("status", "pending"))
                if new_status != item.get("status") or res.get("review_notes") != item.get("review_notes"):
                    item["status"] = new_status
                    item["review_notes"] = res.get("review_notes", "")
                    changed = True
        updated.append(item)
    if changed:
        _save_local_submissions(updated)
    return list(reversed(updated))


def install_hub_plugin(plugin_id: str, game_root: Path | None = None) -> dict[str, Any]:
    """Download, verify SHA-256 + Lua security audit, and install an approved Hub plugin."""
    res, err = _hub_request(
        "/rest/v1/rpc/get_approved_plugin_package",
        method="POST",
        body_obj={"p_plugin_id": plugin_id},
        timeout=15.0,
    )
    if err or not isinstance(res, dict) or not res.get("ok"):
        raise RuntimeError(err or "Plugin package is not available on the Hub.")

    raw = base64.b64decode(res["package_b64"])
    expected_sha = str(res.get("sha256") or "").lower()
    actual_sha = hashlib.sha256(raw).hexdigest().lower()
    if expected_sha and actual_sha != expected_sha:
        raise RuntimeError("Integrity check failed: package checksum mismatch.")

    with tempfile.NamedTemporaryFile(suffix=".zip", delete=False) as tf:
        tf.write(raw)
        tmp_zip = Path(tf.name)
    try:
        out = import_plugin_zip(tmp_zip, game_root=game_root)
        _bump_hub_install(plugin_id)
        return out
    finally:
        tmp_zip.unlink(missing_ok=True)


def uninstall_user_plugin(plugin_id: str, game_root: Path | None = None) -> dict[str, Any]:
    target = _user_plugins_dir() / plugin_id
    if not target.exists():
        raise FileNotFoundError(f"User plugin '{plugin_id}' not found (bundled plugins cannot be deleted).")
    shutil.rmtree(target, ignore_errors=True)
    state = _load_state()
    state.get("enabled", {}).pop(plugin_id, None)
    _save_state(state)
    synced = sync_plugins_to_game(game_root) if game_root else False
    return {"ok": True, "id": plugin_id, "synced": synced}
