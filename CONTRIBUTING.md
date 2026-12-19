# Contributing to BPSR StarForge Studio

Contributions are welcome! Whether you are building a pure-Lua plugin, improving the Desktop Studio UI, or refining offline asset/VMD tooling, please follow the guidelines below.

## Scope & Safety Rules

To keep this public repository safe, auditable, and maintainable for everyone:

1. **Pure-Lua & Offline Tooling Only:** Pull requests must **not** introduce native DLL injectors, memory patching/hooking code, anti-cheat modifications, or obfuscated/encrypted opaque payloads.
2. **No Binaries or Secrets:** Never commit `.exe`, `.dll`, `.pdb`, `.zip`, `.pkg`, `.bundle`, game assets, personal local paths, or API tokens/URLs.
3. **Attribution:** Credit upstream authors or reference projects clearly in [CREDITS.md](CREDITS.md) and your plugin manifest (`author` / `source_repo`).

## Ways to Contribute

- **New Plugins:** Read [docs/PLUGIN_DEVELOPMENT.md](docs/PLUGIN_DEVELOPMENT.md), place your plugin under `runtime/packs/starforge_unified/Lua/plugins/<plugin_id>/`, and ensure it passes `plugin_manager.validate_plugin_zip()`.
- **Desktop Studio UI & Backend:** Edit `studio_app.py`, `game_env.py`, `plugin_manager.py`, or `web/index.html`.
- **VMD / Motion Tooling:** C# source lives in `stellar_vmd_cli/` (commit source files only; `bin/`, `obj/`, and `publish/` are gitignored).

## Local Checks Before Opening a PR

Run these quick checks from the repo root:

```powershell
# 1. Verify all Python modules compile cleanly
python -m compileall -q .

# 2. Smoke-test FastAPI startup without external workspace dependencies
python -c "import studio_app; print('Routes:', len(studio_app.app.routes))"

# 3. Validate any plugin ZIP you created
python -c "from pathlib import Path; import plugin_manager; print(plugin_manager.validate_plugin_zip(Path('your_plugin.zip'))[0]['id'])"
```

## Pull Request Checklist

- [ ] Code is clean, readable, and free of hardcoded user paths or secrets.
- [ ] All Lua plugins pass the static safety rules in `plugin_manager.py` and clean up hooks/timers on unload (`OnUnload` / `api.HookMethod` / `api.OnCleanup`).
- [ ] New dependencies (if any) are added to `requirements.txt`.
- [ ] Any third-party inspiration or ported code is credited in [CREDITS.md](CREDITS.md).
