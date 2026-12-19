# StarForge Plugin Development Guide

StarForge Studio includes a modular, pure-Lua plugin runtime (`ext.plugins.host`) inspired by StellarProtocol / StellarResonance. Plugins run inside the game's Lua VM using safe reflection helpers—no C++, native DLLs, or raw memory offsets required.

---

## 1. Plugin Folder Structure

Place your plugin under `runtime/packs/starforge_unified/Lua/plugins/<plugin_id>/` (for bundled development) or `bpsr_mod_data/plugins/<plugin_id>/` (for local user installs):

```text
my_cool_plugin/
├── plugin.json      # Required manifest
├── main.lua         # Required entrypoint (or custom filename set in manifest)
└── README.md        # Optional documentation
```

For ZIP distribution (importable directly in StarForge Studio's **Plugins** tab), zip the plugin folder so `plugin.json` and `main.lua` sit at the archive root or inside a single top-level directory.

---

## 2. Manifest Reference (`plugin.json`)

```json
{
  "id": "hello_studio",
  "name": "Hello Studio",
  "version": "1.0.0",
  "author": "YourName",
  "category": "qol",
  "description": "Minimal example plugin showing actions, config, timers, and reflection services.",
  "tags": ["example", "qol"],
  "icon": "fa-wand-magic-sparkles",
  "enabled_by_default": false,
  "entrypoint": "main.lua",
  "config_schema": {
    "greet_on_load": {
      "type": "bool",
      "label": "Show toast on load",
      "default": true
    },
    "interval_sec": {
      "type": "number",
      "label": "Status refresh interval (s)",
      "default": 5
    }
  }
}
```

### Field Constraints (Enforced by `plugin_manager.py`)

| Field | Required | Rules / Notes |
| --- | --- | --- |
| `id` | Yes | 3–48 characters, lowercase letters, digits, and underscores only (`^[a-z0-9_]{3,48}$`). |
| `name` | Yes | Display name shown in the Desktop Studio and in-game F1 Plugins panel. |
| `version` | Yes | Semantic version string (e.g. `"1.0.0"`). |
| `author` | Yes | Author handle or team name. |
| `category` | Yes | One of `combat`, `qol`, `gameplay`, `appearance`, `visuals`, `photography`, `social`. |
| `description` | Yes | Concise summary of what the plugin does. |
| `entrypoint` | No | Defaults to `"main.lua"`. Must resolve inside the plugin directory. |
| `icon` | No | Font Awesome Free icon class (default `"fa-puzzle-piece"`). |
| `enabled_by_default` | No | Boolean (`false` recommended for new community plugins). |
| `config_schema` | No | Key/spec dictionary used by the Studio UI to render toggles and fields automatically. |

---

## 3. Plugin Lifecycle (`main.lua`)

Every plugin module returns a table implementing `OnLoad(api)` and optionally `OnUnload()`:

```lua
local Plugin = {}
local api = nil

function Plugin.OnLoad(a)
  api = a

  if api.GetConfig("greet_on_load", true) then
    api.Toast("Hello, " .. api.GetPlayerName() .. "!")
  end

  -- Register an interactive button in the in-game F1 -> Plugins panel
  -- Pass a unique 3rd argument (shortcutId) to make the action keybindable.
  api.RegisterAction("Apply Soft Anime Lights", function()
    local sl = api.Lights()
    if not sl then return "StudioLights unavailable" end
    local ok, label = sl.ApplyPreset("soft_anime")
    return ok and ("Applied " .. tostring(label)) or tostring(label)
  end, "hello_studio.soft_lights")

  -- Expose a live status summary line in the F1 Plugins panel
  api.SetStatusProvider(function()
    local ready = api.IsWorldReady() and "In World" or "Loading"
    return string.format("Player: %s | State: %s", api.GetPlayerName(), ready)
  end)

  -- Lightweight repeating timer (automatically cancelled on unload / F4 reload)
  api.Every(api.GetConfig("interval_sec", 5), function()
    if api.IsWorldReady() then
      api.Log("World heartbeat OK")
    end
  end)
end

function Plugin.OnUnload()
  -- Optional extra teardown; hooks registered via api.HookMethod and
  -- callbacks registered via api.OnCleanup are restored automatically.
end

return Plugin
```

---

## 4. Runtime `api` Reference (`plugin_host.lua`)

### Logging & Notifications
- `api.Log(msg)` / `api.Warn(msg)` / `api.Error(msg)` — Writes to the plugin ring buffer and the F1 Logs viewer.
- `api.Toast(msg)` — Shows an in-game tip banner and system chat line.

### Persistent Configuration
- `api.GetConfig(key, defaultVal)` — Reads a persisted setting from `registry.json`.
- `api.SetConfig(key, val)` — Saves a setting back to `registry.json` (returns `ok, err`).

### Timers, Coroutines & Lifecycle Safety
- `api.Every(intervalSec, fn)` — Repeating timer (clamped to `>= 0.01s`, auto-stopped on unload).
- `api.After(delaySec, fn)` — One-shot delayed callback (auto-stopped on unload).
- `api.RunCoro(fn)` — Runs `fn` inside a protected `Z.CoroUtil.create_coro_xpcall` coroutine.
- `api.HookMethod(tbl, methodName, wrapperFactory)` — Wraps `tbl[methodName]` and **automatically restores the original function** when the plugin unloads or reloads (`F4`).
- `api.OnCleanup(fn)` — Registers a cleanup callback invoked automatically on unload.

### Player & UI Helpers
- `api.IsWorldReady()` — Returns `true` when `Z.EntityMgr.PlayerEnt` and `Z.UIMgr` are active.
- `api.GetPlayer()` — Returns `Z.EntityMgr.PlayerEnt` (or `nil`).
- `api.GetPlayerName()` / `api.GetPlayerCharId()` — Safe accessors for the active character.
- `api.RegisterAction(label, callback[, shortcutId])` — Adds an action button in the F1 Plugins panel (providing `shortcutId` makes it keybindable).
- `api.SetStatusProvider(fn)` — Supplies a short dynamic status string shown on the plugin's card.

### Pure-Reflection SDK Services (Lazy-Loaded)
All SDK services return `nil` gracefully if unavailable:
- `api.Reflection()` — `ext.reflection.interop` (cached `tolua.getmethod` / C# reflection helpers)
- `api.ModelVisibility()` — `ext.reflection.model_visibility` (Hide Me & camera actor visibility)
- `api.SceneHides()` — `ext.reflection.scene_hides` (scene object visibility toggles)
- `api.Lights()` — `ext.reflection.studio_lights` (multi-light studio presets & lamps)
- `api.Quality()` — `ext.reflection.render_quality` (render scale & photo quality presets)
- `api.TimeLook()` — `ext.reflection.time_look` (time-of-day & look controls)
- `api.Bridge()` — `ext.reflection.remote_bridge` (localhost JSON-RPC studio bridge)
- `api.Poser()` — `ext.camera.poser` (pure-Lua Poser Studio, credited to **mrarm**)

---

## 5. Security & Packaging Rules

When importing a plugin `.zip` into StarForge Studio, `plugin_manager.validate_plugin_zip()` enforces the following hard rules:

1. **Archive Limits:** Maximum **1.5 MB** compressed, **6 MB** unpacked, and strict zip-slip path-traversal protection.
2. **Allowed File Extensions Only:** `.lua`, `.json`, `.txt`, `.md`, `.png`, `.jpg`, `.jpeg` (no `.exe`, `.dll`, `.bat`, `.ps1`, or compiled binaries).
3. **Static Lua Audit:** Packages are rejected if any `.lua` file contains:
   - `os.execute`, `io.popen`
   - `package.loadlib`
   - `ffi.load`, `ffi.C`, `ffi.cdef`
   - `os.remove`, `os.rename`
   - `debug.getregistry`, `debug.setlocal`, `debug.setupvalue`, `debug.setfenv`
   - `loadfile(...)`, `dofile(...)`

---

## 6. Performance Best Practices

- **Avoid per-frame table allocations:** Cache tables and lookup handles outside callbacks so Lua GC never causes frame-time spikes.
- **Prefer `api.Every(0.25..1.0, fn)` over per-frame polling** unless frame-accurate motion is required.
- **Always guard external Unity/game calls with `pcall`** and check `api.IsWorldReady()` before touching entity or UI state.
- **Keep reload clean:** Always use `api.HookMethod` and `api.OnCleanup` so pressing `F4` leaves zero orphaned hooks or timers.

---

## 7. Testing Locally

1. Put your plugin folder in `runtime/packs/starforge_unified/Lua/plugins/<your_plugin_id>/`.
2. Start StarForge Studio (`python studio_app.py`) and verify your plugin appears in the **Plugins** tab and toggles cleanly.
3. Optional ZIP validation check from Python:

```powershell
python -c "from pathlib import Path; import plugin_manager; m, _, h = plugin_manager.validate_plugin_zip(Path('my_plugin.zip')); print('OK:', m['id'], h[:12])"
```
