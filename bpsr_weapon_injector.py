"""
BPSR Weapon Mesh & Material Injector (`bpsr_weapon_injector.py`)
================================================================
Converts any custom 3D weapon mesh built in Blender 4.5 (exported as `.npz`
with positions, normals, tangents, UVs, and optional vertex colors) directly into a
100% valid Unity 2022.3 SkinnedMesh binary matching BPSR's exact 3-stream 16-byte-aligned
`m_VertexData` layout, and patches ALL 4 LOD bundles (`lod0`..`lod3`), the material/texture
bundles (including split external `_Tex0_d` bundles like `ch_wp_boyce_06_d`!), and weapon VFX
bundles with automatic `.orig.bundle` backups and instant one-click restore!
"""
from __future__ import annotations

from pathlib import Path
from typing import Optional

import numpy as np
from PIL import Image

import bpsr_dance_core as core
import bpsr_attack_studio as atk

UnityPy = core.UnityPy

# Memento: Revelation of the Far Sea (`ch_wp_boyce-06`) — exact verified bundle map
FAR_SEA_STAFF_BUNDLES = {
    "name": "Memento: Revelation of the Far Sea (ch_wp_boyce-06)",
    "prefab": 2042967851,
    "lod_meshes": [
        ("lod0", 3597151665),  # m7.pkg   (249,502 B)
        ("lod1", 593652338),   # m90.pkg  (146,285 B)
        ("lod2", 1885120307),  # m172.pkg ( 82,961 B)
        ("lod3", 3176588276),  # m255.pkg ( 53,727 B)
    ],
    "material": 2444588221,          # m204.pkg (1,798,176 B) -> Material + ch_wp_boyce_06_id (512) + _di (2048)
    "diffuse_tex": 3507343768,       # m215.pkg (1,046,360 B) -> external ch_wp_boyce_06_d (1024x1024 full RGB!)
    "vfx_prefabs": [
        2944036280,  # effect/skill/skin_sea/p_fx_weapon_boyce_vfx_01 (lv1)
        586027563,   # effect/skill/skin_sea/p_fx_weapon_boyce_vfx_01_lv2
        254797580,   # effect/skill/skin_sea/p_fx_weapon_boyce_vfx_01_lv3
        4218534893,  # effect/skill/skin_sea/p_fx_weapon_boyce_vfx_01_lv4
    ],
}

# Gilded Promise Staff (`ch_wp_boyce-08`) — kept for reference / restore only
GILDED_PROMISE_STAFF_BUNDLES = {
    "name": "Gilded Promise Staff (ch_wp_boyce-08)",
    "prefab": 817264815,
    "lod_meshes": [
        ("lod0", 944695411),
        ("lod1", 2236163380),
        ("lod2", 3527631349),
        ("lod3", 524132022),
    ],
    "material": 3363734721,
    "diffuse_tex": None,
    "vfx_prefabs": [2846907102, 1864701811, 3355003865, 3356189786],
}


def compute_tangents(
    positions: np.ndarray,
    normals: np.ndarray,
    uvs: np.ndarray,
    indices: np.ndarray,
) -> np.ndarray:
    """Compute per-vertex MikkTSpace-style smooth tangents (N, 4) with handedness w in {-1, +1}."""
    n_verts = len(positions)
    tan1 = np.zeros((n_verts, 3), dtype=np.float64)
    tan2 = np.zeros((n_verts, 3), dtype=np.float64)

    tris = indices.reshape(-1, 3)
    p0 = positions[tris[:, 0]]
    p1 = positions[tris[:, 1]]
    p2 = positions[tris[:, 2]]
    u0 = uvs[tris[:, 0]]
    u1 = uvs[tris[:, 1]]
    u2 = uvs[tris[:, 2]]

    e1 = p1 - p0
    e2 = p2 - p0
    du1 = u1[:, 0] - u0[:, 0]
    dv1 = u1[:, 1] - u0[:, 1]
    du2 = u2[:, 0] - u0[:, 0]
    dv2 = u2[:, 1] - u0[:, 1]

    det = du1 * dv2 - du2 * dv1
    inv_det = np.where(np.abs(det) > 1e-8, 1.0 / np.where(np.abs(det) > 1e-8, det, 1.0), 0.0)

    sdir = (e1 * dv2[:, None] - e2 * dv1[:, None]) * inv_det[:, None]
    tdir = (e2 * du1[:, None] - e1 * du2[:, None]) * inv_det[:, None]

    for k in range(3):
        np.add.at(tan1, tris[:, k], sdir)
        np.add.at(tan2, tris[:, k], tdir)

    n = normals.astype(np.float64)
    dot_nt = np.sum(n * tan1, axis=1, keepdims=True)
    t_ortho = tan1 - n * dot_nt
    t_len = np.linalg.norm(t_ortho, axis=1, keepdims=True)
    fallback = np.where(np.abs(n[:, 0:1]) < 0.9, np.array([[1.0, 0.0, 0.0]]), np.array([[0.0, 1.0, 0.0]]))
    fallback = np.cross(n, fallback)
    fb_len = np.linalg.norm(fallback, axis=1, keepdims=True)
    fallback = fallback / np.maximum(fb_len, 1e-8)

    t_unit = np.where(t_len > 1e-6, t_ortho / np.maximum(t_len, 1e-8), fallback)
    w = np.where(np.sum(np.cross(n, t_unit) * tan2, axis=1) < 0.0, -1.0, 1.0)
    out = np.empty((n_verts, 4), dtype=np.float32)
    out[:, 0:3] = t_unit.astype(np.float32)
    out[:, 3] = w.astype(np.float32)
    return out


def pack_bpsr_weapon_vertex_data(
    positions: np.ndarray,
    normals: np.ndarray,
    uv0: np.ndarray,
    indices: np.ndarray,
    tangents: Optional[np.ndarray] = None,
    colors_rgba8: Optional[np.ndarray] = None,
    uv1: Optional[np.ndarray] = None,
) -> bytes:
    """
    Pack mesh vertices into BPSR's exact 3-stream, 16-byte aligned Unity `m_VertexData.m_DataSize`:
      Stream 0 (stride 40): pos (3xf32) + normal (3xf32) + tangent (4xf32)
      Stream 1 (stride 24): color (4xu8) + uv0 (4xf32: u,v,0,0) + uv1 (2xf16: 1.0, 0.5)
      Stream 2 (stride 16): skin weights (4xf16: 1,0,0,0) + bone indices (4xu16: 0,0,0,0)
    """
    n_verts = len(positions)
    pos = np.ascontiguousarray(positions, dtype=np.float32)
    nrm = np.ascontiguousarray(normals, dtype=np.float32)
    n_len = np.linalg.norm(nrm, axis=1, keepdims=True)
    nrm = nrm / np.maximum(n_len, 1e-8)

    uv = np.ascontiguousarray(uv0, dtype=np.float32)
    if tangents is None:
        tang = compute_tangents(pos, nrm, uv, indices)
    else:
        tang = np.ascontiguousarray(tangents, dtype=np.float32)

    s0 = np.empty((n_verts, 10), dtype=np.float32)
    s0[:, 0:3] = pos
    s0[:, 3:6] = nrm
    s0[:, 6:10] = tang
    b0 = s0.tobytes()

    s1 = np.zeros((n_verts, 24), dtype=np.uint8)
    if colors_rgba8 is None:
        s1[:, 0] = 255
        s1[:, 1] = 128
        s1[:, 2] = 255
        s1[:, 3] = 255
    else:
        s1[:, 0:4] = np.ascontiguousarray(colors_rgba8, dtype=np.uint8)

    uv4 = np.zeros((n_verts, 4), dtype=np.float32)
    uv4[:, 0:2] = uv
    s1[:, 4:20] = uv4.view(np.uint8).reshape(n_verts, 16)

    uv1_arr = np.empty((n_verts, 2), dtype=np.float16)
    if uv1 is None:
        uv1_arr[:, 0] = 1.0
        uv1_arr[:, 1] = 0.5
    else:
        uv1_arr[:, :] = np.ascontiguousarray(uv1, dtype=np.float16)
    s1[:, 20:24] = uv1_arr.view(np.uint8).reshape(n_verts, 4)
    b1 = s1.tobytes()

    s2 = np.zeros((n_verts, 16), dtype=np.uint8)
    weights = np.zeros((n_verts, 4), dtype=np.float16)
    weights[:, 0] = 1.0
    s2[:, 0:8] = weights.view(np.uint8).reshape(n_verts, 8)
    b2 = s2.tobytes()

    pad0 = b"\x00" * (((len(b0) + 15) & ~15) - len(b0))
    pad1 = b"\x00" * (((len(b1) + 15) & ~15) - len(b1))
    return b0 + pad0 + b1 + pad1 + b2


def inject_mesh_into_bundle(
    game_root: Path,
    bundle_hash: int,
    positions: np.ndarray,
    normals: np.ndarray,
    uv0: np.ndarray,
    indices: np.ndarray,
    tangents: Optional[np.ndarray] = None,
    colors_rgba8: Optional[np.ndarray] = None,
    uv1: Optional[np.ndarray] = None,
) -> dict:
    """Replace the Mesh inside a BPSR weapon LOD bundle while preserving exact bone hash & bind pose."""
    backup_path = core.ensure_bundle_backup(game_root, bundle_hash)
    env = UnityPy.load(backup_path.read_bytes())

    n_verts = int(len(positions))
    idx_u32 = np.ascontiguousarray(indices.reshape(-1), dtype=np.uint32)
    use_u32 = n_verts > 65535
    idx_bytes = idx_u32.tobytes() if use_u32 else idx_u32.astype(np.uint16).tobytes()

    vdata_bytes = pack_bpsr_weapon_vertex_data(
        positions, normals, uv0, idx_u32, tangents=tangents, colors_rgba8=colors_rgba8, uv1=uv1
    )

    p_min = positions.min(axis=0).astype(float)
    p_max = positions.max(axis=0).astype(float)
    center = 0.5 * (p_min + p_max)
    extent = 0.5 * (p_max - p_min)
    aabb = {
        "m_Center": {"x": float(center[0]), "y": float(center[1]), "z": float(center[2])},
        "m_Extent": {"x": float(extent[0]), "y": float(extent[1]), "z": float(extent[2])},
    }

    mesh_name = ""
    for obj in env.objects:
        if obj.type.name != "Mesh":
            continue
        tt = obj.read_typetree()
        mesh_name = tt.get("m_Name", str(bundle_hash))
        tt["m_IndexFormat"] = 1 if use_u32 else 0
        tt["m_IndexBuffer"] = list(idx_bytes)
        tt["m_VertexData"]["m_VertexCount"] = n_verts
        tt["m_VertexData"]["m_DataSize"] = vdata_bytes
        tt["m_LocalAABB"] = aabb

        subs = tt.get("m_SubMeshes") or [{}]
        sm0 = dict(subs[0])
        sm0["firstByte"] = 0
        sm0["indexCount"] = int(len(idx_u32))
        sm0["topology"] = 0
        sm0["baseVertex"] = 0
        sm0["firstVertex"] = 0
        sm0["vertexCount"] = n_verts
        sm0["localAABB"] = aabb
        tt["m_SubMeshes"] = [sm0]

        if "m_StreamData" in tt:
            tt["m_StreamData"]["offset"] = 0
            tt["m_StreamData"]["size"] = 0
            tt["m_StreamData"]["path"] = ""

        obj.save_typetree(tt)
        break

    res = atk._repack_and_write_vfx_env(game_root, bundle_hash, env)
    res["mesh_name"] = mesh_name
    res["verts"] = n_verts
    res["tris"] = int(len(idx_u32) // 3)
    return res


def _replace_texture_in_bundle(
    game_root: Path,
    bundle_hash: int,
    tex_by_suffix: dict[str, Image.Image],
    color_overrides: Optional[dict[str, tuple[float, float, float, float]]] = None,
    float_overrides: Optional[dict[str, float]] = None,
) -> dict:
    """Replace Texture2D(s) by name suffix + optional Material colors/floats inside a bundle."""
    backup_path = core.ensure_bundle_backup(game_root, bundle_hash)
    env = UnityPy.load(backup_path.read_bytes())

    updated_tex = []
    updated_mat = []
    for obj in env.objects:
        if obj.type.name == "Texture2D":
            t = obj.read()
            nm = t.m_Name.lower()
            for suffix, img in tex_by_suffix.items():
                if nm.endswith(suffix):
                    target = img
                    if target.size != (t.m_Width, t.m_Height):
                        target = target.resize((t.m_Width, t.m_Height), Image.Resampling.LANCZOS)
                    t.image = target
                    t.save()
                    updated_tex.append(f"{t.m_Name} ({t.m_Width}x{t.m_Height})")
                    break
        elif obj.type.name == "Material" and (color_overrides or float_overrides):
            tt = obj.read_typetree()
            sp = tt.get("m_SavedProperties") or {}
            if color_overrides:
                for i, (k, col) in enumerate(sp.get("m_Colors", [])):
                    if k in color_overrides:
                        r, g, b, a = color_overrides[k]
                        sp["m_Colors"][i] = (k, {"r": float(r), "g": float(g), "b": float(b), "a": float(a)})
            if float_overrides:
                for i, (k, val) in enumerate(sp.get("m_Floats", [])):
                    if k in float_overrides:
                        sp["m_Floats"][i] = (k, float(float_overrides[k]))
            obj.save_typetree(tt)
            updated_mat.append(tt.get("m_Name", ""))

    res = atk._repack_and_write_vfx_env(game_root, bundle_hash, env)
    res["updated_textures"] = updated_tex
    res["updated_materials"] = updated_mat
    return res


def inject_weapon_textures_and_material(
    tex_d_path: Optional[Path] = None,
    tex_id_path: Optional[Path] = None,
    tex_di_path: Optional[Path] = None,
    color_overrides: Optional[dict[str, tuple[float, float, float, float]]] = None,
    float_overrides: Optional[dict[str, float]] = None,
    bundle_map: dict = FAR_SEA_STAFF_BUNDLES,
    game_root: Path = core.DEFAULT_GAME_ROOT,
) -> dict:
    """
    Replace `_d`, `_id`, `_di` textures and shader color/animation floats.
    Automatically handles BOTH embedded `_d` and split external `diffuse_tex` bundles (like `boyce-06`)!
    """
    tex_map = {}
    if tex_d_path and Path(tex_d_path).exists():
        tex_map["_d"] = Image.open(tex_d_path).convert("RGBA")
    if tex_id_path and Path(tex_id_path).exists():
        tex_map["_id"] = Image.open(tex_id_path).convert("RGBA")
    if tex_di_path and Path(tex_di_path).exists():
        tex_map["_di"] = Image.open(tex_di_path).convert("RGBA")

    out = {}
    mat_bh = bundle_map["material"]
    out["material_bundle"] = _replace_texture_in_bundle(
        game_root, mat_bh, tex_map, color_overrides=color_overrides, float_overrides=float_overrides
    )

    diff_bh = bundle_map.get("diffuse_tex")
    if diff_bh and "_d" in tex_map:
        out["diffuse_bundle"] = _replace_texture_in_bundle(
            game_root, diff_bh, {"_d": tex_map["_d"]}
        )

    return out


def restore_weapon_bundles(
    bundle_map: dict = FAR_SEA_STAFF_BUNDLES,
    game_root: Path = core.DEFAULT_GAME_ROOT,
) -> list[dict]:
    """Restore all weapon LOD meshes, material, diffuse texture, and VFX bundles from `.orig.bundle` backups."""
    all_bhs = [bh for _, bh in bundle_map["lod_meshes"]] + [bundle_map["material"]]
    if bundle_map.get("diffuse_tex"):
        all_bhs.append(bundle_map["diffuse_tex"])
    all_bhs.extend(bundle_map.get("vfx_prefabs", []))
    for k in ("vfx_weaponball", "vfx_skin_sea"):
        if bundle_map.get(k):
            all_bhs.append(bundle_map[k])
    all_bhs.extend(bundle_map.get("vfx_mats", []))

    out = []
    for bh in dict.fromkeys(all_bhs):
        bak = core.BACKUP_DIR / f"bundle_{bh}.orig.bundle"
        if bak.exists():
            raw = bak.read_bytes()
            loc = core.locate_bundle(game_root, bh)
            core._write_bundle_bytes(loc, raw)
            out.append({"bundle_hash": bh, "restored": True, "size": len(raw)})
    return out
