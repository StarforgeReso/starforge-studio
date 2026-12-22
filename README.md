# BPSR StarForge Studio (Public)

A clean, open-source desktop companion and pure-Lua plugin studio for **Blue Protocol: Star Resonance**.

> **Public Scope & Safety Design**
>
> This public repository contains **zero** native DLL injectors, **zero** memory patching/hooking code, **zero** anti-cheat modifications, and **zero** redistributed third-party binaries. All runtime Lua modules use pure Lua / Unity reflection, and all asset/graphics/HUD/dance utilities run offline with immutable backups.

## Features

- **Desktop Studio UI (`studio_app.py` + `web/index.html`)** — FastAPI localhost server with a clean dark UI and native chromeless window launch.
- **Opt-In Performance & Graphics Presets (`bpsr_fps_tools.py`, `bpsr_graphics_tools.py`, `fps_overlay.lua`)** — By default, StarForge leaves your in-game graphics settings, VSync, and FPS cap completely untouched (`Stock`). Opt in anytime with 1-click presets (`Low 200+ Max FPS` with 43 stripped heavy render passes, `Medium`, `High DLSS`, `Max Photo`) right from the F1 menu or Studio, and revert to `Stock` in 1 click.
- **Zero-Stutter In-Game FPS Overlay (`fps_overlay.lua`)** — Frame-time and 1%/0.1% low metrics tuned for minimal Lua heap allocation.
- **Modular Pure-Lua Plugin Framework (`plugin_manager.py`, `plugin_host.lua`)** — **18 built-in reflection-only plugins**, including:
  - **Custom Outfits Pack (Supabase)** (`starforge_cloud_outfits` v1.0.0, **off by default**) — Opt-in Supabase cloud pack that downloads SHA-256 verified additive custom outfits (and optional emotes) into standalone Wardrobe slots without replacing any stock outfits or `m0..m355.pkg` files, with 1-click **Restore Stock** uninstall.
  - **FPS Presets, Memory & Clock Guard** (`starforge_perf_guard` v1.2.0) — Opt-in FPS presets + Stock restore, non-conflicting high-watermark Lua GC safety guard, live `maximumDeltaTime` / `timeScale` clock guard, and 12-source Stuck Key (`Q` / `F`) recovery.
  - **Smart 5-Slot Module Auto-Locker** (`starforge_module_locker` v3.3.1) — Exact 5-slot `6/6/6` (Life Wave + DMG Stack) / `6/6/6/5` / `6/6/6/6` combo solver with native chunked bag locking (`world_proxy.LockItem`) and one-click trash unlocking.
  - **Smart Tab Targeting & Focus Lock** (`starforge_smart_tab_target`) — Priority targeting (Boss/Elite/Max-HP) and lock-on focus tracking.
  - **Camera UID Pull & Place Studio** (`starforge_camera_uid_studio`) — Clean UID actor spawning into Photo Mode with automatic despawn and input restoration on exit.
  - **Dungeon Hub & Raid Manager** (`stellar_dungeon_hub`, `stellar_raid_manager`), **Wardrobe Loadouts & Auto-Default Dyes**, **Combat Meter**, **Cooldown Bar**, **Entity/Stat Inspectors**, **Target Lens**, and **Photo Essentials** — all with static Lua safety scanning and optional environment-configured remote hub sync.
- **Pure-Lua Poser & Reflection Studio** — Camera/lighting/time-of-day/visibility controls (`features/reflection/`) and full pure-Lua character posing (`features/photography/poser_studio/`, credited to **mrarm**).
- **MMD / VMD Dance & Emote Studio (`stellar_mmd_engine.py`, `stellar_vmd_cli/`)** — Retarget `.vmd` / `.vpd` animations from source with the included C# `.NET` CLI project.
- **Custom HUD, Color Wheel & 3D Asset Studio** — Offline HUD PNG slotting, weapon/VFX HSV color presets, and `.glb`/`.obj` model conversion with backups.

## Quick Start (From Source)

### 1. Python Environment (Windows, Python 3.11+)

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt
python studio_app.py
```

Or double-click `Launch_StarForge_Studio.bat`.

### 2. Optional: Build `StellarVmdCli` (C# VMD Retargeter)

Requires the [.NET 10 SDK](https://dotnet.microsoft.com/) (or matching target framework in `stellar_vmd_cli/StellarVmdCli.csproj`):

```powershell
dotnet publish stellar_vmd_cli\StellarVmdCli.csproj -c Release -o stellar_vmd_cli\publish
```

### 3. Optional: Configure a Custom Plugin Hub

By default, StarForge Studio runs **100% offline** using local plugins in `runtime/packs/starforge_unified/Lua/plugins/` and `bpsr_mod_data/plugins/`. To connect your own REST Plugin Hub, set these environment variables before launching:

```powershell
$env:STARFORGE_HUB_ENDPOINT = "https://your-hub.example.com/rest/v1"
$env:STARFORGE_HUB_TOKEN    = "your-public-read-token"
```

### 4. Optional: ReShade

StarForge Public does **not** redistribute `ReShade64.dll` or shader packs. Install ReShade directly from [reshade.me](https://reshade.me) into your BPSR game folder to use the ReShade toggle and Unity Reversed-Z depth preset helpers.

## Plugin Development & Contributing

- Want to build a pure-Lua plugin for StarForge Studio? Read the full **[Plugin Development Guide](docs/PLUGIN_DEVELOPMENT.md)** covering `plugin.json` manifests, `OnLoad(api)` lifecycle, Reflection SDK services, and security validation rules.
- Want to submit a PR? See **[CONTRIBUTING.md](CONTRIBUTING.md)**.

## Credits

See [CREDITS.md](CREDITS.md) for full attribution to **mrarm**, **StellarProtocol / StellarResonance**, and community contributors.

## License

Released under the [MIT License](LICENSE).
