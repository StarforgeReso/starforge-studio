# Credits & Acknowledgments

StarForge Studio (Public) builds on and adapts ideas, reflection patterns, and open community work from the Blue Protocol: Star Resonance modding ecosystem:

## Core Credits

- **[mrarm](https://github.com/mrarm)** — Pure-Lua Poser Studio architecture, bone/IK posing workflow, and C#/XLua reflection patterns (`runtime/packs/starforge_unified/Lua/features/photography/poser_studio/`). Used with permission and credited here.
- **[StellarProtocol / StellarResonance](https://github.com/StellarProtocol)** — Open-source JP/SEA plugin architecture, reflection-based photo/HUD/QoL plugin patterns, and VMD motion retargeting concepts that inspired our modular Lua plugin host and `stellar_vmd_cli` retargeting pipeline.
- **Global BPSR Community Contributors** — Community QoL, camera, and wardrobe Lua scripts (`runtime/packs/global_community/` and `runtime/packs/starforge_unified/Lua/features/global/`).

## Third-Party Libraries & Tools

- **FastAPI & Uvicorn** — Localhost Studio UI backend.
- **UnityPy & lz4** — Offline Unity asset/bundle inspection and customization tooling.
- **Pillow & NumPy** — Offline HUD texture compositing and color/mesh tooling.
- **Font Awesome Free** — UI iconography (`web/vendor/fontawesome/`).
- **ReShade** — Optional user-installed post-processing framework (not redistributed in this repository; install directly from [reshade.me](https://reshade.me)).
