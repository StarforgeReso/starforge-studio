"""Pure-Python 3D Model Importer (.obj / .glb / .gltf) + Custom Weapon & Pet Injector
for BPSR StarForge Studio.

Zero Blender / Unity required for end users:
  - Parses Wavefront `.obj` (vertices, normals, UVs, triangulates n-gons)
  - Parses glTF 2.0 `.glb` binary and `.gltf` (external/embedded buffers, embedded PNG/JPEG textures,
    node TRS transforms, multiple mesh primitives)
  - Automatically scales & aligns imported models to match the stock BPSR weapon or Driftkit pet
    bounding box & orientation, generates tangents, normalizes weights, builds LOD0-LOD3, and
    injects cleanly into BPSR bundles with immutable stock backups!
"""
from __future__ import annotations

import base64
import json
import math
import re
import struct
from pathlib import Path
from typing import Callable, Optional

import numpy as np
from PIL import Image
import UnityPy
from UnityPy.enums import TextureFormat

import bpsr_dance_core as core
import bpsr_attack_studio as atk
import bpsr_weapon_injector as winj


# ---------------------------------------------------------------------------
# 1. Pure-Python .OBJ & .GLB/.GLTF Mesh Parser
# ---------------------------------------------------------------------------

def _parse_obj(path: Path) -> dict:
    """Parse a Wavefront .obj file into flat triangles (pos, nrm, uv, indices)."""
    verts: list[tuple[float, float, float]] = []
    norms: list[tuple[float, float, float]] = []
    uvs: list[tuple[float, float]] = []

    vmap: dict[tuple[int, int, int], int] = {}
    out_pos: list[tuple[float, float, float]] = []
    out_nrm: list[tuple[float, float, float]] = []
    out_uv: list[tuple[float, float]] = []
    indices: list[int] = []

    with path.open("r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("v "):
                parts = line.split()
                if len(parts) >= 4:
                    verts.append((float(parts[1]), float(parts[2]), float(parts[3])))
            elif line.startswith("vn "):
                parts = line.split()
                if len(parts) >= 4:
                    norms.append((float(parts[1]), float(parts[2]), float(parts[3])))
            elif line.startswith("vt "):
                parts = line.split()
                if len(parts) >= 3:
                    uvs.append((float(parts[1]), float(parts[2])))
            elif line.startswith("f "):
                tokens = line.split()[1:]
                face_idxs: list[int] = []
                for tok in tokens:
                    sp = tok.split("/")
                    vi = int(sp[0])
                    vi = vi - 1 if vi > 0 else len(verts) + vi
                    ti = -1
                    if len(sp) >= 2 and sp[1]:
                        ti = int(sp[1])
                        ti = ti - 1 if ti > 0 else len(uvs) + ti
                    ni = -1
                    if len(sp) >= 3 and sp[2]:
                        ni = int(sp[2])
                        ni = ni - 1 if ni > 0 else len(norms) + ni
                    key = (vi, ti, ni)
                    if key not in vmap:
                        vmap[key] = len(out_pos)
                        out_pos.append(verts[vi] if 0 <= vi < len(verts) else (0.0, 0.0, 0.0))
                        out_uv.append(uvs[ti] if 0 <= ti < len(uvs) else (0.5, 0.5))
                        out_nrm.append(norms[ni] if 0 <= ni < len(norms) else (0.0, 1.0, 0.0))
                    face_idxs.append(vmap[key])
                for k in range(1, len(face_idxs) - 1):
                    indices.extend([face_idxs[0], face_idxs[k], face_idxs[k + 1]])

    pos = np.asarray(out_pos, dtype=np.float32)
    nrm = np.asarray(out_nrm, dtype=np.float32)
    uv = np.asarray(out_uv, dtype=np.float32)
    idx = np.asarray(indices, dtype=np.uint32)
    if len(norms) == 0:
        nrm = _recompute_smooth_normals(pos, idx)
    return {"pos": pos, "nrm": nrm, "uv": uv, "idx": idx, "embedded_image": None}


_GLTF_COMP_DTYPE = {
    5120: np.int8,
    5121: np.uint8,
    5122: np.int16,
    5123: np.uint16,
    5125: np.uint32,
    5126: np.float32,
}
_GLTF_TYPE_COUNT = {
    "SCALAR": 1,
    "VEC2": 2,
    "VEC3": 3,
    "VEC4": 4,
    "MAT4": 16,
}


def _quat_to_mat4(q: list[float]) -> np.ndarray:
    x, y, z, w = q
    m = np.eye(4, dtype=np.float64)
    m[0, 0] = 1 - 2 * (y * y + z * z)
    m[0, 1] = 2 * (x * y - z * w)
    m[0, 2] = 2 * (x * z + y * w)
    m[1, 0] = 2 * (x * y + z * w)
    m[1, 1] = 1 - 2 * (x * x + z * z)
    m[1, 2] = 2 * (y * z - x * w)
    m[2, 0] = 2 * (x * z - y * w)
    m[2, 1] = 2 * (y * z + x * w)
    m[2, 2] = 1 - 2 * (x * x + y * y)
    return m


def _node_local_mat4(node: dict) -> np.ndarray:
    if "matrix" in node:
        return np.asarray(node["matrix"], dtype=np.float64).reshape(4, 4).T
    t = node.get("translation", [0.0, 0.0, 0.0])
    r = node.get("rotation", [0.0, 0.0, 0.0, 1.0])
    s = node.get("scale", [1.0, 1.0, 1.0])
    T = np.eye(4, dtype=np.float64)
    T[:3, 3] = t
    R = _quat_to_mat4(r)
    S = np.diag([s[0], s[1], s[2], 1.0])
    return T @ R @ S


def _parse_gltf_or_glb(path: Path) -> dict:
    """Parse glTF 2.0 `.glb` or `.gltf` including embedded albedo texture if present."""
    raw = path.read_bytes()
    bin_chunk = b""
    if raw[:4] == b"glTF":
        _, _ver, _length = struct.unpack_from("<4sII", raw, 0)
        off = 12
        gltf = None
        while off + 8 <= len(raw):
            clen, ctype = struct.unpack_from("<II", raw, off)
            off += 8
            chunk = raw[off : off + clen]
            off += clen
            if ctype == 0x4E4F534A:  # JSON
                gltf = json.loads(chunk.decode("utf-8"))
            elif ctype == 0x004E4942:  # BIN
                bin_chunk = chunk
        if gltf is None:
            raise ValueError("Invalid GLB: missing JSON chunk.")
    else:
        gltf = json.loads(raw.decode("utf-8"))

    buffers: list[bytes] = []
    for buf in gltf.get("buffers", []):
        uri = buf.get("uri")
        if uri is None:
            buffers.append(bin_chunk)
        elif uri.startswith("data:"):
            buffers.append(base64.b64decode(uri.split(",", 1)[1]))
        else:
            buffers.append((path.parent / uri).read_bytes())

    bviews = gltf.get("bufferViews", [])
    accessors = gltf.get("accessors", [])

    def read_accessor(acc_idx: int) -> np.ndarray:
        acc = accessors[acc_idx]
        bv = bviews[acc["bufferView"]]
        buf = buffers[bv["buffer"]]
        comp_dt = np.dtype(_GLTF_COMP_DTYPE[acc["componentType"]]).newbyteorder("<")
        cnt = _GLTF_TYPE_COUNT[acc["type"]]
        n = int(acc["count"])
        base_off = int(bv.get("byteOffset", 0)) + int(acc.get("byteOffset", 0))
        stride = int(bv.get("byteStride") or (comp_dt.itemsize * cnt))
        elem_bytes = comp_dt.itemsize * cnt
        if stride == elem_bytes:
            arr = np.frombuffer(buf, dtype=comp_dt, count=n * cnt, offset=base_off)
            return arr.reshape((n, cnt)) if cnt > 1 else arr.copy()
        out = np.empty((n, cnt), dtype=comp_dt)
        for i in range(n):
            o = base_off + i * stride
            out[i] = np.frombuffer(buf, dtype=comp_dt, count=cnt, offset=o)
        return out if cnt > 1 else out.reshape((n,))

    # Traverse scene graph to gather world transforms per mesh
    nodes = gltf.get("nodes", [])
    mesh_transforms: list[tuple[int, np.ndarray]] = []
    if nodes:
        child_set = {c for n in nodes for c in n.get("children", [])}
        roots = [i for i in range(len(nodes)) if i not in child_set]
        def walk(ni: int, parent_m: np.ndarray):
            m = parent_m @ _node_local_mat4(nodes[ni])
            if "mesh" in nodes[ni]:
                mesh_transforms.append((nodes[ni]["mesh"], m))
            for ch in nodes[ni].get("children", []):
                walk(ch, m)
        for r in roots:
            walk(r, np.eye(4, dtype=np.float64))
    else:
        for mi in range(len(gltf.get("meshes", []))):
            mesh_transforms.append((mi, np.eye(4, dtype=np.float64)))

    all_pos, all_nrm, all_uv, all_idx = [], [], [], []
    v_off = 0
    meshes = gltf.get("meshes", [])
    for mi, xform in mesh_transforms:
        rot_m = xform[:3, :3]
        try:
            nrm_m = np.linalg.inv(rot_m).T
        except np.linalg.LinAlgError:
            nrm_m = np.eye(3)
        det_neg = np.linalg.det(rot_m) < 0.0
        for prim in meshes[mi].get("primitives", []):
            attrs = prim.get("attributes", {})
            if "POSITION" not in attrs:
                continue
            p = read_accessor(attrs["POSITION"]).astype(np.float64)
            p_h = np.concatenate([p, np.ones((len(p), 1))], axis=1)
            p_w = (p_h @ xform.T)[:, :3].astype(np.float32)

            if "NORMAL" in attrs:
                n = read_accessor(attrs["NORMAL"]).astype(np.float64)
                n_w = (n @ nrm_m.T).astype(np.float32)
                n_len = np.maximum(np.linalg.norm(n_w, axis=1, keepdims=True), 1e-8)
                n_w /= n_len
            else:
                n_w = None

            if "TEXCOORD_0" in attrs:
                uv = read_accessor(attrs["TEXCOORD_0"]).astype(np.float32)
                # glTF V=0 is top; Unity V=0 is bottom
                uv = np.stack([uv[:, 0], 1.0 - uv[:, 1]], axis=1)
            else:
                uv = np.full((len(p_w), 2), 0.5, dtype=np.float32)

            if "indices" in prim:
                ix = read_accessor(prim["indices"]).astype(np.uint32).reshape(-1)
            else:
                ix = np.arange(len(p_w), dtype=np.uint32)
            if det_neg and len(ix) >= 3:
                ix = ix.reshape(-1, 3)[:, [0, 2, 1]].reshape(-1)
            if n_w is None:
                n_w = _recompute_smooth_normals(p_w, ix)

            all_pos.append(p_w)
            all_nrm.append(n_w)
            all_uv.append(uv)
            all_idx.append(ix + v_off)
            v_off += len(p_w)

    if not all_pos:
        raise ValueError("No 3D mesh geometry found in glTF/GLB file.")

    # Extract first embedded baseColor texture if present
    embedded_image: Optional[Image.Image] = None
    try:
        from io import BytesIO
        images = gltf.get("images", [])
        textures = gltf.get("textures", [])
        mats = gltf.get("materials", [])
        img_idx = None
        for mt in mats:
            bc = mt.get("pbrMetallicRoughness", {}).get("baseColorTexture")
            if bc is not None and "index" in bc:
                img_idx = textures[bc["index"]].get("source")
                break
        if img_idx is None and images:
            img_idx = 0
        if img_idx is not None and img_idx < len(images):
            im_info = images[img_idx]
            if "bufferView" in im_info:
                bv = bviews[im_info["bufferView"]]
                buf = buffers[bv["buffer"]]
                off = int(bv.get("byteOffset", 0))
                blen = int(bv["byteLength"])
                embedded_image = Image.open(BytesIO(buf[off : off + blen])).convert("RGBA")
            elif "uri" in im_info:
                u = im_info["uri"]
                if u.startswith("data:"):
                    embedded_image = Image.open(BytesIO(base64.b64decode(u.split(",", 1)[1]))).convert("RGBA")
                elif (path.parent / u).exists():
                    embedded_image = Image.open(path.parent / u).convert("RGBA")
    except Exception:
        embedded_image = None

    return {
        "pos": np.concatenate(all_pos, axis=0),
        "nrm": np.concatenate(all_nrm, axis=0),
        "uv": np.concatenate(all_uv, axis=0),
        "idx": np.concatenate(all_idx, axis=0),
        "embedded_image": embedded_image,
    }


def _recompute_smooth_normals(pos: np.ndarray, idx: np.ndarray) -> np.ndarray:
    nrm = np.zeros_like(pos, dtype=np.float64)
    tris = idx.reshape(-1, 3)
    v0, v1, v2 = pos[tris[:, 0]], pos[tris[:, 1]], pos[tris[:, 2]]
    fn = np.cross(v1 - v0, v2 - v0)
    np.add.at(nrm, tris[:, 0], fn)
    np.add.at(nrm, tris[:, 1], fn)
    np.add.at(nrm, tris[:, 2], fn)
    lens = np.maximum(np.linalg.norm(nrm, axis=1, keepdims=True), 1e-8)
    return (nrm / lens).astype(np.float32)


def load_3d_model(model_path: Path) -> dict:
    """Load `.obj`, `.glb`, or `.gltf` into Unity-ready arrays (pos, nrm, uv, idx, embedded_image)."""
    ext = model_path.suffix.lower()
    if ext == ".obj":
        data = _parse_obj(model_path)
    elif ext in (".glb", ".gltf"):
        data = _parse_gltf_or_glb(model_path)
    else:
        raise ValueError(f"Unsupported 3D model format '{ext}'. Please upload .glb, .gltf, or .obj!")

    # Convert standard right-handed glTF/OBJ (X-right, Y-up, Z-forward) -> Unity left-handed (-X, Y, Z)
    # Determinant = -1 (reflection on X), so flip triangle winding [0, 2, 1] to preserve outward normals!
    pos = data["pos"].copy()
    nrm = data["nrm"].copy()
    pos[:, 0] = -pos[:, 0]
    nrm[:, 0] = -nrm[:, 0]
    idx = data["idx"].reshape(-1, 3)[:, [0, 2, 1]].reshape(-1).astype(np.uint32)

    # Verify outward winding against vertex normals (auto-correct if artist exported inverted)
    tris = pos[idx.reshape(-1, 3)]
    fn = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    vn = nrm[idx.reshape(-1, 3)].mean(axis=1)
    if (fn * vn).sum(axis=1).mean() < 0.0:
        idx = idx.reshape(-1, 3)[:, [0, 2, 1]].reshape(-1)

    return {
        "pos": pos.astype(np.float32),
        "nrm": nrm.astype(np.float32),
        "uv": data["uv"].astype(np.float32),
        "idx": idx,
        "embedded_image": data.get("embedded_image"),
    }


def _apply_rotation_xyz(pts: np.ndarray, rx_deg: float, ry_deg: float, rz_deg: float) -> np.ndarray:
    rx, ry, rz = math.radians(rx_deg), math.radians(ry_deg), math.radians(rz_deg)
    cx, sx = math.cos(rx), math.sin(rx)
    cy, sy = math.cos(ry), math.sin(ry)
    cz, sz = math.cos(rz), math.sin(rz)
    Rx = np.array([[1, 0, 0], [0, cx, -sx], [0, sx, cx]], dtype=np.float32)
    Ry = np.array([[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]], dtype=np.float32)
    Rz = np.array([[cz, -sz, 0], [sz, cz, 0], [0, 0, 1]], dtype=np.float32)
    M = Rz @ Ry @ Rx
    return pts @ M.T


# ---------------------------------------------------------------------------
# 2. Discover ALL Stock Weapons for Any Class (LOD0..3 + Material + Diffuse)
# ---------------------------------------------------------------------------

WEAPON_CLASS_PREFIXES = {
    "boyce-01": ("boyce", "Frost Mage (Staff)"),
    "tina-01": ("tina", "Wind Knight (Spear / Halberd)"),
    "olvera-01": ("olvera", "Stormblade (Dual Blades)"),
    "rodri-01": ("rodri", "Marksman (Bow)"),
    "guitar-01": ("guitar", "Beat Performer (Guitar)"),
    "iruna-01": ("iruna", "Soul Musician (Orb / Instrument)"),
    "tata-01": ("tata", "Heavy Guardian (Great Axe)"),
    "comeau-01": ("comeau", "Shield Knight (Sword & Shield)"),
    "farfara-01": ("farfara01", "Verdant Oracle (Tome / Ring)"),
}


def list_class_weapons_for_model_swap(game_root: Path, class_id: str) -> list[dict]:
    """Discover every weapon tier (01..14) for `class_id` with its LOD0-3 and Material bundles."""
    prefix, _ = WEAPON_CLASS_PREFIXES.get(class_id, (class_id.split("-")[0], class_id))
    cat = core.container_dir(game_root) / "Patch" / "64180359.bytes"
    if not cat.exists():
        return []

    by_tier: dict[int, dict] = {}
    pat_lod = re.compile(rf"address:ch_wp_{re.escape(prefix)}-(\d+)_lod([0-3])\s+->>>>\s+hash:\d+\s+->>>>\s+bundleHash:(\d+)", re.I)
    pat_mat = re.compile(rf"address:(?:m_)?ch_wp_{re.escape(prefix)}-(\d+)_01(?:_m)?\s+->>>>\s+hash:\d+\s+->>>>\s+bundleHash:(\d+)", re.I)
    pat_diff = re.compile(rf"address:ch_wp_{re.escape(prefix)}-(\d+)_01_d\s+->>>>\s+hash:\d+\s+->>>>\s+bundleHash:(\d+)", re.I)

    with cat.open("r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if f"ch_wp_{prefix}-" not in line.lower():
                continue
            m = pat_lod.search(line)
            if m:
                tier, lod, bh = int(m.group(1)), int(m.group(2)), int(m.group(3))
                rec = by_tier.setdefault(tier, {"tier": tier, "name": f"{prefix}-{tier:02d}", "lods": {}, "material": None, "diffuse_tex": None})
                rec["lods"][lod] = bh
                continue
            m = pat_mat.search(line)
            if m:
                tier, bh = int(m.group(1)), int(m.group(2))
                rec = by_tier.setdefault(tier, {"tier": tier, "name": f"{prefix}-{tier:02d}", "lods": {}, "material": None, "diffuse_tex": None})
                # Prefer bundle that actually has Material (non-prefab)
                if rec["material"] is None or "m_ch_wp_" in line.lower():
                    rec["material"] = bh
                continue
            m = pat_diff.search(line)
            if m:
                tier, bh = int(m.group(1)), int(m.group(2))
                rec = by_tier.setdefault(tier, {"tier": tier, "name": f"{prefix}-{tier:02d}", "lods": {}, "material": None, "diffuse_tex": None})
                rec["diffuse_tex"] = bh

    # Also match material via attack studio discovery
    try:
        disc = atk.discover_class_weapon_bundles(game_root, class_id)
        for mname, mbh in disc.get("weapon_materials", []):
            mm = re.search(rf"ch_wp_{re.escape(prefix)}-(\d+)", mname, re.I)
            if mm:
                tier = int(mm.group(1))
                if tier in by_tier:
                    by_tier[tier]["material"] = mbh
    except Exception:
        pass

    import custom_studio_engines as custom_eng
    out = []
    # Put Eternal Radiance (14) & Far Sea (6) first, then the rest in ascending order
    ordered_tiers = [t for t in (14, 6, 8, 7, 1) if t in by_tier] + [t for t in sorted(by_tier) if t not in (14, 6, 8, 7, 1)]
    for tier in ordered_tiers:
        r = by_tier[tier]
        if not r["lods"]:
            continue
        ingame_name = custom_eng.get_weapon_tier_display_name(game_root, class_id, tier)
        r["ingame_name"] = ingame_name
        r["label"] = f"{ingame_name} (Tier {tier:02d})"
        out.append(r)
    return out


def inject_custom_weapon_model(
    game_root: Path,
    class_id: str,
    tier: int,
    model_path: Path,
    texture_path: Optional[Path] = None,
    scale_mult: float = 1.0,
    rot_xyz: tuple[float, float, float] = (0.0, 0.0, 0.0),
    auto_align: bool = True,
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Import any `.glb`/`.gltf`/`.obj` model and replace a BPSR weapon's LOD0..3 meshes + diffuse texture."""
    weapons = list_class_weapons_for_model_swap(game_root, class_id)
    target = next((w for w in weapons if w["tier"] == tier), None)
    if not target:
        raise ValueError(f"Could not find weapon tier {tier:02d} for {class_id}.")

    if progress_cb:
        progress_cb(f"Parsing 3D model {model_path.name}...")
    mesh = load_3d_model(model_path)
    pos, nrm, uv, idx = mesh["pos"], mesh["nrm"], mesh["uv"], mesh["idx"]

    # Measure stock LOD0 bounding box so the custom weapon auto-scales & aligns naturally in the hand!
    lod0_bh = target["lods"].get(0) or next(iter(target["lods"].values()))
    if auto_align:
        bak0 = core.ensure_bundle_backup(game_root, lod0_bh)
        env0 = UnityPy.load(bak0.read_bytes())
        m0 = next(o for o in env0.objects if o.type.name == "Mesh").read_typetree()
        aabb = m0["m_LocalAABB"]
        sc = np.array([aabb["m_Center"]["x"], aabb["m_Center"]["y"], aabb["m_Center"]["z"]], dtype=np.float32)
        se = np.array([aabb["m_Extent"]["x"], aabb["m_Extent"]["y"], aabb["m_Extent"]["z"]], dtype=np.float32)
        stock_len = float(np.max(se) * 2.0)
        stock_axis = int(np.argmax(se))  # Longest axis of stock weapon (e.g. Z or Y)

        # Center model
        m_min, m_max = pos.min(axis=0), pos.max(axis=0)
        m_cen = 0.5 * (m_min + m_max)
        m_ext = m_max - m_min
        pos = pos - m_cen

        # Align longest axis of imported model to longest axis of stock weapon
        mod_axis = int(np.argmax(m_ext))
        if mod_axis != stock_axis:
            if (mod_axis, stock_axis) in ((1, 2), (2, 1)):
                pos = _apply_rotation_xyz(pos, 90.0 if mod_axis == 1 else -90.0, 0.0, 0.0)
                nrm = _apply_rotation_xyz(nrm, 90.0 if mod_axis == 1 else -90.0, 0.0, 0.0)
            elif (mod_axis, stock_axis) in ((0, 2), (2, 0)):
                pos = _apply_rotation_xyz(pos, 0.0, -90.0 if mod_axis == 0 else 90.0, 0.0)
                nrm = _apply_rotation_xyz(nrm, 0.0, -90.0 if mod_axis == 0 else 90.0, 0.0)
            elif (mod_axis, stock_axis) in ((0, 1), (1, 0)):
                pos = _apply_rotation_xyz(pos, 0.0, 0.0, 90.0 if mod_axis == 0 else -90.0)
                nrm = _apply_rotation_xyz(nrm, 0.0, 0.0, 90.0 if mod_axis == 0 else -90.0)

        m_len = float(np.max(pos.max(axis=0) - pos.min(axis=0))) or 1.0
        pos = pos * (stock_len / m_len) * float(scale_mult) + sc
    else:
        pos = pos * float(scale_mult)

    if any(abs(a) > 0.01 for a in rot_xyz):
        cen = 0.5 * (pos.min(axis=0) + pos.max(axis=0))
        pos = _apply_rotation_xyz(pos - cen, *rot_xyz) + cen
        nrm = _apply_rotation_xyz(nrm, *rot_xyz)

    # Normalize normals & compute tangents
    nrm = nrm / np.maximum(np.linalg.norm(nrm, axis=1, keepdims=True), 1e-8)
    tan = winj.compute_tangents(pos, nrm, uv, idx)

    patched_bhs: list[int] = []
    for lod_i, bh in sorted(target["lods"].items()):
        if progress_cb:
            progress_cb(f"Injecting custom mesh into {target['name']}_lod{lod_i} ({bh})...")
        winj.inject_mesh_into_bundle(
            game_root, bh, pos, nrm, uv, idx, tangents=tan
        )
        patched_bhs.append(bh)

    # Inject custom texture (user uploaded PNG/JPG or GLB embedded texture)
    tex_img: Optional[Image.Image] = None
    if texture_path and texture_path.exists():
        tex_img = Image.open(texture_path).convert("RGBA")
    elif mesh.get("embedded_image") is not None:
        tex_img = mesh["embedded_image"].convert("RGBA")

    if tex_img is not None:
        tmp_d = core.APP_DATA_DIR / "custom_models"
        tmp_d.mkdir(parents=True, exist_ok=True)
        d_png = tmp_d / f"weapon_{target['name']}_d.png"
        id_png = tmp_d / f"weapon_{target['name']}_id.png"
        di_png = tmp_d / f"weapon_{target['name']}_di.png"
        tex_img.resize((1024, 1024), Image.Resampling.LANCZOS).save(d_png)
        Image.new("RGBA", (256, 256), (0, 0, 0, 0)).save(id_png)
        Image.new("RGBA", (256, 256), (255, 115, 16, 255)).save(di_png)
        bmap = {
            "material": target["material"],
            "diffuse_tex": target["diffuse_tex"],
        }
        if target["material"]:
            if progress_cb:
                progress_cb(f"Injecting custom weapon texture into material ({target['material']})...")
            winj.inject_weapon_textures_and_material(
                tex_d_path=d_png,
                tex_id_path=id_png,
                tex_di_path=di_png,
                float_overrides={"_EquipColorSwitch": 0.0, "_SpecularIntensity": 1.0},
                color_overrides={
                    "_BaseColor_Black_0": (1.0, 1.0, 1.0, 1.0),
                    "_BaseColor_Red_0": (1.0, 1.0, 1.0, 1.0),
                    "_BaseColor_Green_0": (1.0, 1.0, 1.0, 1.0),
                    "_BaseColor_Blue_0": (1.0, 1.0, 1.0, 1.0),
                },
                bundle_map=bmap,
                game_root=game_root,
            )
            patched_bhs.append(target["material"])
            if target["diffuse_tex"]:
                patched_bhs.append(target["diffuse_tex"])

    # Record in custom model manifest for 1-click restore
    _record_custom_model_manifest("weapon", target["name"], patched_bhs, str(model_path))
    return {
        "target": target["name"],
        "verts": int(len(pos)),
        "tris": int(len(idx) // 3),
        "patched_bundles": patched_bhs,
        "has_texture": tex_img is not None,
    }


# ---------------------------------------------------------------------------
# 3. Custom 3D Companion Pet Injector (Driftkit / Star Sugar Driftkit)
# ---------------------------------------------------------------------------

PET_DRIFTKIT_LODS = {
    "farsea01": [3103050801, 99551474, 1391019443, 2682487412],
    "farseaup01": [3970713563, 967214236, 2258682205, 3550150174],
}
PET_DRIFTKIT_TEX = {
    "part03_d": 2722929503,
    "part03_di": 1745845138,
    "part03_id": 1935592498,
    "part02_d": 2518119806,
    "part02_di": 1561043175,
    "part02_id": 1750790535,
}
PET_DRIFTKIT_MATS = [1911163916, 3792545179, 1912349837, 3793731100]


def _pack_exact_or_patch(game_root: Path, bh: int, env: UnityPy.Environment) -> bool:
    """Pack bundle exact-size into .pkg if it fits, else write clean Patch/{bh}.bundle overlay."""
    loc = core.locate_bundle(game_root, bh)
    cab_name, cab_file = next(iter(env.file.files.items()))
    raw_cab = cab_file.save()
    eng = env.file.version_engine or "2022.3.59f1"
    if loc.source_type == "pkg":
        try:
            repacked, _, _ = core.pack_unityfs_exact(cab_name, raw_cab, target_size=loc.length, engine_version=eng)
            core._write_bundle_bytes(loc, repacked)
            return False
        except ValueError:
            pass
    repacked, _, _ = core.pack_unityfs_exact(cab_name, raw_cab, target_size=None, engine_version=eng)
    patch_file = core.container_dir(game_root) / "Patch" / f"{bh}.bundle"
    patch_file.parent.mkdir(parents=True, exist_ok=True)
    patch_file.write_bytes(repacked)
    return True


def inject_custom_pet_model(
    game_root: Path,
    model_path: Path,
    texture_path: Optional[Path] = None,
    scale_mult: float = 1.0,
    rot_xyz: tuple[float, float, float] = (0.0, 0.0, 0.0),
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Import any `.glb`/`.gltf`/`.obj` model as a floating companion pet replacing Driftkit!
    Automatically skins to `Body_J` (bone 0) so it inherits Driftkit's buoyant hover & follow flight!
    """
    if progress_cb:
        progress_cb(f"Parsing custom pet 3D model {model_path.name}...")
    mesh = load_3d_model(model_path)
    pos, nrm, uv, idx = mesh["pos"], mesh["nrm"], mesh["uv"], mesh["idx"]

    if len(pos) > 65000:
        raise ValueError(f"Pet mesh has {len(pos):,} vertices (Unity 16-bit skinned mesh limit is 65,000). Please decimate it slightly first.")

    # Auto-fit to Driftkit's cute 0.65m floating pet scale centered at y = 0.58m!
    m_min, m_max = pos.min(axis=0), pos.max(axis=0)
    m_cen = 0.5 * (m_min + m_max)
    m_ext = float(np.max(m_max - m_min)) or 1.0
    pos = (pos - m_cen) * (0.68 / m_ext) * float(scale_mult)
    if any(abs(a) > 0.01 for a in rot_xyz):
        pos = _apply_rotation_xyz(pos, *rot_xyz)
        nrm = _apply_rotation_xyz(nrm, *rot_xyz)
    pos[:, 1] += 0.58
    nrm = nrm / np.maximum(np.linalg.norm(nrm, axis=1, keepdims=True), 1e-8)
    tan = winj.compute_tangents(pos, nrm, uv, idx)

    vc = len(pos)
    # Pack exact 3-stream Unity 2022.3 SkinnedMesh layout matching Driftkit
    s0 = np.zeros(vc, dtype=np.dtype([("p", "<f4", 3), ("n", "<f4", 3), ("t", "<f4", 4)]))
    s0["p"], s0["n"], s0["t"] = pos, nrm, tan
    b0 = s0.tobytes()
    b0_pad = b0 + b"\x00" * (((len(b0) + 15) & ~15) - len(b0))

    s1 = np.zeros(vc, dtype=np.dtype([("c", "u1", 4), ("uv", "<f2", 4)]))
    s1["c"] = 255
    s1["uv"][:, 0:2] = uv.astype("<f2")
    b1 = s1.tobytes()
    b1_pad = b1 + b"\x00" * (((len(b1) + 15) & ~15) - len(b1))

    s2 = np.zeros(vc, dtype=np.dtype([("w", "<f2", 4), ("i", "<u2", 4)]))
    s2["w"][:, 0] = np.float16(1.0)
    s2["i"][:, 0] = 0  # Body_J root hover bone!
    vdata = b0_pad + b1_pad + s2.tobytes()

    idx_u16 = idx.astype("<u2")
    mn, mx = pos.min(axis=0), pos.max(axis=0)
    cen, ext = 0.5 * (mn + mx), 0.5 * (mx - mn) * 1.15
    aabb = {
        "m_Center": {"x": float(cen[0]), "y": float(cen[1]), "z": float(cen[2])},
        "m_Extent": {"x": float(ext[0]), "y": float(ext[1]), "z": float(ext[2])},
    }
    empty_sub = {"firstByte": 0, "indexCount": 0, "topology": 0, "baseVertex": 0, "firstVertex": 0, "vertexCount": 0, "localAABB": aabb}
    body_sub = {"firstByte": 0, "indexCount": int(len(idx_u16)), "topology": 0, "baseVertex": 0, "firstVertex": 0, "vertexCount": vc, "localAABB": aabb}

    patched_bhs: list[int] = []
    for variant, bhs in PET_DRIFTKIT_LODS.items():
        is_up = (variant == "farseaup01")
        for li, bh in enumerate(bhs):
            if progress_cb:
                progress_cb(f"Injecting custom pet into {variant}_lod{li} ({bh})...")
            bpath = core.ensure_bundle_backup(game_root, bh)
            env = UnityPy.load(bpath.read_bytes())
            mo = next(o for o in env.objects if o.type.name == "Mesh")
            tt = mo.read_typetree()
            tt["m_VertexData"]["m_VertexCount"] = vc
            tt["m_VertexData"]["m_DataSize"] = vdata
            tt["m_IndexBuffer"] = list(idx_u16.tobytes())
            tt["m_IndexFormat"] = 0
            # Put custom pet on Submesh 2 (`part03` Creature/Normal opaque cel-shaded material!)
            tt["m_SubMeshes"] = [empty_sub, empty_sub, body_sub, empty_sub] if is_up else [empty_sub, empty_sub, body_sub]
            tt["m_LocalAABB"] = aabb
            mo.save_typetree(tt)
            _pack_exact_or_patch(game_root, bh, env)
            patched_bhs.append(bh)

    # Inject BC7 non-streaming texture into part03 (`_d`, `_di`, `_id`) + neutral white material tint!
    tex_img: Optional[Image.Image] = None
    if texture_path and texture_path.exists():
        tex_img = Image.open(texture_path).convert("RGBA")
    elif mesh.get("embedded_image") is not None:
        tex_img = mesh["embedded_image"].convert("RGBA")
    else:
        tex_img = Image.new("RGBA", (512, 512), (235, 240, 250, 255))

    def patch_tex(bh: int, img: Image.Image, sz: int):
        bpath = core.ensure_bundle_backup(game_root, bh)
        env = UnityPy.load(bpath.read_bytes())
        for k in list(env.file.files.keys()):
            if k.endswith(".resS"):
                del env.file.files[k]
        to = next(o for o in env.objects if o.type.name == "Texture2D")
        t = to.read()
        t.set_image(img.convert("RGBA").resize((sz, sz), Image.Resampling.LANCZOS), target_format=TextureFormat.BC7, mipmap_count=1)
        t.m_StreamingMipmaps = False
        t.m_MipCount = 1
        t.m_StreamData.offset = 0
        t.m_StreamData.size = 0
        t.m_StreamData.path = ""
        t.save()
        _pack_exact_or_patch(game_root, bh, env)
        patched_bhs.append(bh)

    if progress_cb:
        progress_cb("Encoding pet BC7 diffuse & non-metallic shader maps...")
    patch_tex(PET_DRIFTKIT_TEX["part03_d"], tex_img, 1024)
    patch_tex(PET_DRIFTKIT_TEX["part03_di"], Image.new("RGBA", (128, 128), (255, 115, 0, 255)), 128)
    patch_tex(PET_DRIFTKIT_TEX["part03_id"], Image.new("RGBA", (128, 128), (0, 0, 0, 0)), 128)

    for mbh in (1912349837, 3793731100):
        bpath = core.ensure_bundle_backup(game_root, mbh)
        env = UnityPy.load(bpath.read_bytes())
        mo = next(o for o in env.objects if o.type.name == "Material")
        tt = mo.read_typetree()
        cols = tt["m_SavedProperties"]["m_Colors"]
        for i, (k, c) in enumerate(cols):
            if k in ("_BaseColor_Black_0", "_BaseColor_Red_0", "_BaseColor_Green_0", "_BaseColor_Blue_0"):
                cols[i] = (k, {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0})
        mo.save_typetree(tt)
        _pack_exact_or_patch(game_root, mbh, env)
        patched_bhs.append(mbh)

    _record_custom_model_manifest("pet", "driftkit", patched_bhs, str(model_path))
    return {
        "target": "Driftkit Companion Pet",
        "verts": int(vc),
        "tris": int(len(idx) // 3),
        "patched_bundles": patched_bhs,
        "has_texture": True,
    }


# ---------------------------------------------------------------------------
# 4. Custom 3D Attack / Projectile Model Importer (All 9 Playable Classes)
# ---------------------------------------------------------------------------

def list_class_attack_meshes(game_root: Path, class_id: str) -> list[dict]:
    """List every replaceable 3D projectile / summon / slash mesh bundle for `class_id`."""
    deps = atk.discover_class_dependency_assets(game_root, class_id)
    out: list[dict] = []
    seen: set[int] = set()
    # Skip primitive helper quads/planes so the dropdown shows real 3D attack models first
    prim_prefixes = ("plane", "quad", "cube", "sphere", "cylinder", "cone", "box")
    for m in deps.get("meshes", []):
        bh = int(m["bundle_hash"])
        if bh in seen:
            continue
        names = [n for n in m.get("names", []) if n]
        if not names:
            continue
        is_prim = all(n.lower().startswith(prim_prefixes) for n in names)
        seen.add(bh)
        primary = names[0]
        extra = f" (+{len(names) - 1} more)" if len(names) > 1 else ""
        out.append({
            "bundle_hash": bh,
            "names": names,
            "primary_name": primary,
            "label": f"{primary}{extra}",
            "size": int(m.get("size", 0)),
            "is_primitive": is_prim,
        })
    # Sort real 3D attack models first, primitive planes last
    out.sort(key=lambda x: (x["is_primitive"], x["primary_name"].lower()))
    return out


def inject_custom_attack_mesh(
    game_root: Path,
    class_id: str,
    bundle_hash: int,
    model_path: Path,
    scale_mult: float = 1.0,
    rot_xyz: tuple[float, float, float] = (0.0, 0.0, 0.0),
    progress_cb: Optional[Callable[[str], None]] = None,
) -> dict:
    """Replace every 3D Mesh inside an attack/projectile VFX bundle with a user's .glb/.gltf/.obj model."""
    if progress_cb:
        progress_cb(f"Loading custom 3D attack model {model_path.name}...")
    parsed = parse_3d_model(model_path)
    pos, nrm, uv, idx = parsed["pos"], parsed["nrm"], parsed["uv"], parsed["idx"]
    if len(pos) < 3 or len(idx) < 3:
        raise ValueError("Uploaded 3D model has no valid triangles.")

    bpath = core.ensure_bundle_backup(game_root, bundle_hash)
    env = UnityPy.load(bpath.read_bytes())
    mesh_objs = [o for o in env.objects if o.type.name == "Mesh"]
    if not mesh_objs:
        raise RuntimeError(f"Bundle {bundle_hash} does not contain any replaceable 3D Mesh objects.")

    replaced_names = []
    for mo in mesh_objs:
        tt = mo.read_typetree()
        mname = tt.get("m_Name", "AttackMesh")
        if progress_cb:
            progress_cb(f"Fitting & injecting {mname} ({len(pos):,} verts)...")

        # Match stock bounding box so the custom projectile fits naturally into the skill!
        aabb = tt.get("m_LocalAABB") or {}
        st_ext = aabb.get("m_Extent") or {"x": 0.5, "y": 0.5, "z": 0.5}
        st_cen = aabb.get("m_Center") or {"x": 0.0, "y": 0.0, "z": 0.0}
        target_span = max(float(st_ext.get("x", 0.5)), float(st_ext.get("y", 0.5)), float(st_ext.get("z", 0.5)), 0.15) * 2.0

        p = pos.astype(np.float64).copy()
        n = nrm.astype(np.float64).copy()
        # Optional Euler rotation
        rx, ry, rz = [math.radians(a) for a in rot_xyz]
        if rx or ry or rz:
            cx, sx = math.cos(rx), math.sin(rx)
            cy, sy = math.cos(ry), math.sin(ry)
            cz, sz = math.cos(rz), math.sin(rz)
            R = (
                np.array([[cz, -sz, 0], [sz, cz, 0], [0, 0, 1]])
                @ np.array([[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]])
                @ np.array([[1, 0, 0], [0, cx, -sx], [0, sx, cx]])
            )
            p = p @ R.T
            n = n @ R.T

        pmin, pmax = p.min(axis=0), p.max(axis=0)
        pcen = 0.5 * (pmin + pmax)
        pspan = max(float(np.max(pmax - pmin)), 1e-4)
        sc = (target_span / pspan) * float(scale_mult)
        p = (p - pcen) * sc + np.array([float(st_cen.get("x", 0.0)), float(st_cen.get("y", 0.0)), float(st_cen.get("z", 0.0))])
        nlen = np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-6)
        n = n / nlen

        p32 = p.astype(np.float32)
        n32 = n.astype(np.float32)
        u32 = uv.astype(np.float32)
        vc = len(p32)

        # Pack simple Position(float3) + Normal(float3) + UV0(float2) = 32 bytes/vertex
        vbuf = np.zeros((vc, 8), dtype=np.float32)
        vbuf[:, 0:3] = p32
        vbuf[:, 3:6] = n32
        vbuf[:, 6:8] = u32[:, 0:2]
        vraw = vbuf.tobytes()

        # Index buffer (uint16 if <65535 else uint32)
        if vc < 65535:
            ibuf = idx.astype(np.uint16).tobytes()
            tt["m_IndexFormat"] = 0
        else:
            ibuf = idx.astype(np.uint32).tobytes()
            tt["m_IndexFormat"] = 1

        tt["m_IndexBuffer"] = list(ibuf) if isinstance(tt.get("m_IndexBuffer"), list) else ibuf
        tt["m_VertexData"]["m_VertexCount"] = int(vc)
        tt["m_VertexData"]["m_DataSize"] = vraw
        # Define 14 Unity 2022 channels: ch0=Pos(off 0,f3), ch1=Nrm(off 12,f3), ch4=UV0(off 24,f2)
        chans = []
        for ci in range(14):
            if ci == 0:
                chans.append({"stream": 0, "offset": 0, "format": 0, "dimension": 3})
            elif ci == 1:
                chans.append({"stream": 0, "offset": 12, "format": 0, "dimension": 3})
            elif ci == 4:
                chans.append({"stream": 0, "offset": 24, "format": 0, "dimension": 2})
            else:
                chans.append({"stream": 0, "offset": 0, "format": 0, "dimension": 0})
        tt["m_VertexData"]["m_Channels"] = chans
        if "m_CompressedMesh" in tt and isinstance(tt["m_CompressedMesh"], dict):
            cm = tt["m_CompressedMesh"]
            for k_arr in ("m_Vertices", "m_UV", "m_Normals", "m_Tangents", "m_Weights", "m_NormalSigns", "m_TangentSigns", "m_FloatColors", "m_BoneIndices", "m_Triangles"):
                if k_arr in cm and isinstance(cm[k_arr], dict) and "m_NumItems" in cm[k_arr]:
                    cm[k_arr]["m_NumItems"] = 0
                    if "m_Data" in cm[k_arr]:
                        cm[k_arr]["m_Data"] = b""

        nmin, nmax = p32.min(axis=0), p32.max(axis=0)
        ncen = 0.5 * (nmin + nmax)
        nextent = 0.5 * (nmax - nmin) * 1.15
        tt["m_LocalAABB"] = {
            "m_Center": {"x": float(ncen[0]), "y": float(ncen[1]), "z": float(ncen[2])},
            "m_Extent": {"x": float(nextent[0]), "y": float(nextent[1]), "z": float(nextent[2])},
        }
        tt["m_SubMeshes"] = [{
            "firstByte": 0,
            "indexCount": int(len(idx)),
            "topology": 0,
            "baseVertex": 0,
            "firstVertex": 0,
            "vertexCount": int(vc),
            "localAABB": tt["m_LocalAABB"],
        }]
        if "m_StreamData" in tt and isinstance(tt["m_StreamData"], dict):
            tt["m_StreamData"]["offset"] = 0
            tt["m_StreamData"]["size"] = 0
            tt["m_StreamData"]["path"] = ""
        mo.save_typetree(tt)
        replaced_names.append(mname)

    _pack_exact_or_patch(game_root, bundle_hash, env)
    _record_custom_model_manifest("attack_mesh", f"{class_id}_{bundle_hash}", [bundle_hash], str(model_path))
    if progress_cb:
        progress_cb(f"Injected {model_path.name} into {', '.join(replaced_names)}!")
    return {
        "class_id": class_id,
        "bundle_hash": bundle_hash,
        "replaced_meshes": replaced_names,
        "verts": int(len(pos)),
        "tris": int(len(idx) // 3),
    }


def _manifest_path() -> Path:
    return core.APP_DATA_DIR / "custom_models_manifest.json"


def _record_custom_model_manifest(kind: str, slot_name: str, bhs: list[int], src_file: str) -> None:
    p = _manifest_path()
    data = json.loads(p.read_text(encoding="utf-8")) if p.exists() else {}
    data[f"{kind}:{slot_name}"] = {
        "kind": kind,
        "slot": slot_name,
        "bundles": sorted(set(int(b) for b in bhs)),
        "source": src_file,
    }
    p.write_text(json.dumps(data, indent=2), encoding="utf-8")


def restore_custom_models(game_root: Path, key: Optional[str] = None, progress_cb: Optional[Callable[[str], None]] = None) -> dict:
    """Restore one or all custom 3D models back to exact stock backups."""
    p = _manifest_path()
    data = json.loads(p.read_text(encoding="utf-8")) if p.exists() else {}
    keys = [key] if key and key in data else list(data.keys())
    restored = 0
    for k in keys:
        rec = data[k]
        for bh in rec.get("bundles", []):
            bak = core.get_backup_path(bh)
            if not bak.exists():
                continue
            patch_f = core.container_dir(game_root) / "Patch" / f"{bh}.bundle"
            # Check if backup originally came from pkg or patch
            meta_p = bak.with_suffix(".json")
            orig_src = "pkg"
            if meta_p.exists():
                try:
                    orig_src = json.loads(meta_p.read_text(encoding="utf-8")).get("source_type", "pkg")
                except Exception:
                    pass
            if orig_src == "pkg" and patch_f.exists():
                patch_f.unlink()
            loc = core.locate_bundle(game_root, bh)
            core._write_bundle_bytes(loc, bak.read_bytes())
            restored += 1
        data.pop(k, None)
    p.write_text(json.dumps(data, indent=2), encoding="utf-8")
    if progress_cb:
        progress_cb(f"Restored {restored} bundle(s) back to stock.")
    return {"restored_bundles": restored, "remaining": list(data.keys())}
