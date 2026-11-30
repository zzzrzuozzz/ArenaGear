"""
ArenaGear Stylized Low-Poly 3D Environment Asset Generator
Generates 10 standalone, Roblox Studio-ready glTF 2.0 (.glb) assets with:
  - Unified cartoon low-poly proportions, shapes, and bright ArenaGear palette
  - Strict bottom-center origin (X=0, Y=0, Z=0)
  - Clean opaque PBR materials (sRGB -> Linear) + emissive glow on crystals/runes
  - Separate named Mesh nodes per sub-part for clean Roblox Studio MeshPart import
  - Built-in GLB structural validator & 3D software preview renderer
"""

import json
import math
import os
import struct
from typing import Dict, List, Optional, Tuple

import numpy as np
from PIL import Image, ImageDraw, ImageFont

# =============================================================================
# Unified ArenaGear Color Palette (sRGB Hex -> Linear RGB for glTF 2.0)
# =============================================================================

def hex_to_srgb(h: str) -> Tuple[float, float, float]:
    h = h.lstrip("#")
    return tuple(int(h[i : i + 2], 16) / 255.0 for i in (0, 2, 4))


def srgb_to_linear_channel(c: float) -> float:
    if c <= 0.04045:
        return c / 12.92
    return ((c + 0.055) / 1.055) ** 2.4


def hex_to_linear(h: str) -> List[float]:
    r, g, b = hex_to_srgb(h)
    return [srgb_to_linear_channel(r), srgb_to_linear_channel(g), srgb_to_linear_channel(b)]


MATERIALS: Dict[str, dict] = {
    # Foliage
    "leaf_deep":      {"hex": "#3B9C47", "roughness": 0.78, "metallic": 0.0},
    "leaf_mid":       {"hex": "#52BD4E", "roughness": 0.75, "metallic": 0.0},
    "leaf_bright":    {"hex": "#7AD957", "roughness": 0.72, "metallic": 0.0},
    # Wood
    "bark_warm":      {"hex": "#8D5B3C", "roughness": 0.85, "metallic": 0.0},
    "bark_dark":      {"hex": "#6E432A", "roughness": 0.88, "metallic": 0.0},
    # Stone / Masonry
    "stone_cream":    {"hex": "#DFD8C8", "roughness": 0.82, "metallic": 0.0},
    "stone_light":    {"hex": "#CBC5B8", "roughness": 0.84, "metallic": 0.0},
    "stone_mid":      {"hex": "#AAA79E", "roughness": 0.86, "metallic": 0.0},
    "stone_dark":     {"hex": "#858682", "roughness": 0.88, "metallic": 0.0},
    "stone_mortar":   {"hex": "#70726F", "roughness": 0.92, "metallic": 0.0},
    # Smooth Stylized Rocks
    "rock_light":     {"hex": "#D7DADF", "roughness": 0.80, "metallic": 0.0},
    "rock_mid":       {"hex": "#B7BDC4", "roughness": 0.84, "metallic": 0.0},
    # Blue Glowing Crystal
    "crystal_blue_core":  {"hex": "#38ECFF", "roughness": 0.22, "metallic": 0.05, "emissive": "#1CC8E8", "emissive_strength": 0.85},
    "crystal_blue_deep":  {"hex": "#16B3E6", "roughness": 0.28, "metallic": 0.05, "emissive": "#0E82B8", "emissive_strength": 0.65},
    "crystal_blue_tip":   {"hex": "#A8FAFF", "roughness": 0.18, "metallic": 0.05, "emissive": "#5CEEFF", "emissive_strength": 0.95},
    # Purple Glowing Crystal
    "crystal_purple_core": {"hex": "#B866FF", "roughness": 0.22, "metallic": 0.05, "emissive": "#9338F0", "emissive_strength": 0.85},
    "crystal_purple_deep": {"hex": "#7D3AE8", "roughness": 0.28, "metallic": 0.05, "emissive": "#5922BA", "emissive_strength": 0.65},
    "crystal_purple_tip":  {"hex": "#E2B2FF", "roughness": 0.18, "metallic": 0.05, "emissive": "#C97DFF", "emissive_strength": 0.95},
    # Mushroom
    "mushroom_cap":   {"hex": "#EA593C", "roughness": 0.62, "metallic": 0.0},
    "mushroom_stem":  {"hex": "#F5ECD7", "roughness": 0.78, "metallic": 0.0},
    "mushroom_spot":  {"hex": "#FFF9EB", "roughness": 0.70, "metallic": 0.0},
    # Arcane Glow / Runes
    "rune_glow":      {"hex": "#7CEEFF", "roughness": 0.20, "metallic": 0.0, "emissive": "#4AD8FF", "emissive_strength": 1.0},
    "rune_ring":      {"hex": "#45C8FF", "roughness": 0.25, "metallic": 0.0, "emissive": "#22A6E8", "emissive_strength": 0.85},
    "portal_glow":    {"hex": "#B5F7FF", "roughness": 0.18, "metallic": 0.0, "emissive": "#66E6FF", "emissive_strength": 0.9},
}


# =============================================================================
# Mesh Geometry Helpers
# =============================================================================

class MeshPart:
    """Stores a single named mesh sub-part with positions, normals, uvs, indices, and material."""

    def __init__(
        self,
        name: str,
        material: str,
        positions: np.ndarray,
        indices: np.ndarray,
        normals: Optional[np.ndarray] = None,
        uvs: Optional[np.ndarray] = None,
        flat: bool = True,
    ):
        self.name = name
        self.material = material
        pos = np.asarray(positions, dtype=np.float32)
        idx = np.asarray(indices, dtype=np.uint32).reshape(-1, 3)

        if flat:
            # Expand vertices per triangle for crisp stylized low-poly faceted shading
            tri_pos = pos[idx]  # (T, 3, 3)
            v0 = tri_pos[:, 0, :]
            v1 = tri_pos[:, 1, :]
            v2 = tri_pos[:, 2, :]
            fn = np.cross(v1 - v0, v2 - v0)
            lens = np.linalg.norm(fn, axis=1, keepdims=True)
            lens = np.where(lens < 1e-8, 1.0, lens)
            fn = fn / lens
            self.positions = tri_pos.reshape(-1, 3).astype(np.float32)
            self.normals = np.repeat(fn, 3, axis=0).astype(np.float32)
            self.indices = np.arange(len(self.positions), dtype=np.uint32)
        else:
            self.positions = pos.astype(np.float32)
            self.indices = idx.reshape(-1).astype(np.uint32)
            if normals is None:
                nrm = np.zeros_like(self.positions, dtype=np.float32)
                v0 = pos[idx[:, 0]]
                v1 = pos[idx[:, 1]]
                v2 = pos[idx[:, 2]]
                fn = np.cross(v1 - v0, v2 - v0)
                for k in range(3):
                    np.add.at(nrm, idx[:, k], fn)
                lens = np.linalg.norm(nrm, axis=1, keepdims=True)
                lens = np.where(lens < 1e-8, 1.0, lens)
                self.normals = (nrm / lens).astype(np.float32)
            else:
                self.normals = np.asarray(normals, dtype=np.float32)

        if uvs is not None and not flat:
            self.uvs = np.asarray(uvs, dtype=np.float32)
        else:
            # Clean tri-planar style box UVs so Roblox textures/materials map neatly
            self.uvs = compute_box_uvs(self.positions, self.normals)

    def translate(self, dx: float, dy: float, dz: float) -> "MeshPart":
        self.positions = self.positions + np.array([dx, dy, dz], dtype=np.float32)
        return self

    def scale(self, sx: float, sy: float, sz: float) -> "MeshPart":
        self.positions = self.positions * np.array([sx, sy, sz], dtype=np.float32)
        inv = np.array([1.0 / sx, 1.0 / sy, 1.0 / sz], dtype=np.float32)
        n = self.normals * inv
        lens = np.linalg.norm(n, axis=1, keepdims=True)
        self.normals = (n / np.where(lens < 1e-8, 1.0, lens)).astype(np.float32)
        return self

    def rotate_euler(self, rx: float = 0.0, ry: float = 0.0, rz: float = 0.0) -> "MeshPart":
        cx, sx = math.cos(rx), math.sin(rx)
        cy, sy = math.cos(ry), math.sin(ry)
        cz, sz = math.cos(rz), math.sin(rz)
        Rx = np.array([[1, 0, 0], [0, cx, -sx], [0, sx, cx]], dtype=np.float32)
        Ry = np.array([[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]], dtype=np.float32)
        Rz = np.array([[cz, -sz, 0], [sz, cz, 0], [0, 0, 1]], dtype=np.float32)
        R = Rz @ Ry @ Rx
        self.positions = (self.positions @ R.T).astype(np.float32)
        self.normals = (self.normals @ R.T).astype(np.float32)
        return self


def compute_box_uvs(positions: np.ndarray, normals: np.ndarray) -> np.ndarray:
    an = np.abs(normals)
    uv = np.zeros((len(positions), 2), dtype=np.float32)
    x_dom = (an[:, 0] >= an[:, 1]) & (an[:, 0] >= an[:, 2])
    y_dom = (an[:, 1] > an[:, 0]) & (an[:, 1] >= an[:, 2])
    z_dom = ~(x_dom | y_dom)
    uv[x_dom, 0] = positions[x_dom, 2]
    uv[x_dom, 1] = positions[x_dom, 1]
    uv[y_dom, 0] = positions[y_dom, 0]
    uv[y_dom, 1] = positions[y_dom, 2]
    uv[z_dom, 0] = positions[z_dom, 0]
    uv[z_dom, 1] = positions[z_dom, 1]
    return uv * 0.25 + 0.5


def merge_parts(name: str, material: str, parts: List[MeshPart]) -> MeshPart:
    """Combines multiple MeshParts that share a material into one clean MeshPart."""
    all_pos, all_nrm, all_uv, all_idx = [], [], [], []
    offset = 0
    for p in parts:
        all_pos.append(p.positions)
        all_nrm.append(p.normals)
        all_uv.append(p.uvs)
        all_idx.append(p.indices + offset)
        offset += len(p.positions)
    out = MeshPart.__new__(MeshPart)
    out.name = name
    out.material = material
    out.positions = np.vstack(all_pos).astype(np.float32)
    out.normals = np.vstack(all_nrm).astype(np.float32)
    out.uvs = np.vstack(all_uv).astype(np.float32)
    out.indices = np.concatenate(all_idx).astype(np.uint32)
    return out


# =============================================================================
# Procedural Low-Poly Primitive Builders (CCW Outward Winding)
# =============================================================================

def make_box(name: str, mat: str, sx: float, sy: float, sz: float, bevel: float = 0.0) -> MeshPart:
    """Box centered in X/Z, resting on Y=0 (from y=0 to y=sy). Optional chamfer bevel."""
    if bevel <= 0.0:
        hx, hz = sx * 0.5, sz * 0.5
        verts = np.array([
            [-hx, 0, -hz], [hx, 0, -hz], [hx, sy, -hz], [-hx, sy, -hz],
            [-hx, 0,  hz], [hx, 0,  hz], [hx, sy,  hz], [-hx, sy,  hz],
        ], dtype=np.float32)
        faces = [
            # Front (+Z)
            (4, 5, 6), (4, 6, 7),
            # Back (-Z)
            (1, 0, 3), (1, 3, 2),
            # Right (+X)
            (5, 1, 2), (5, 2, 6),
            # Left (-X)
            (0, 4, 7), (0, 7, 3),
            # Top (+Y)
            (7, 6, 2), (7, 2, 3),
            # Bottom (-Y)
            (0, 1, 5), (0, 5, 4),
        ]
        return MeshPart(name, mat, verts, np.array(faces, dtype=np.uint32), flat=True)

    # Beveled box using 4 vertical profiles (bottom inset, lower wall, upper wall, top inset)
    b = min(bevel, sx * 0.25, sy * 0.25, sz * 0.25)
    hx, hz = sx * 0.5, sz * 0.5
    rings = [
        (0.0,      hx - b, hz - b),
        (b,        hx,     hz),
        (sy - b,   hx,     hz),
        (sy,       hx - b, hz - b),
    ]
    verts = []
    # Octagonal chamfered profile at each ring (8 verts per ring)
    for y, rx, rz in rings:
        cx = max(rx - b * 0.65, 1e-4)
        cz = max(rz - b * 0.65, 1e-4)
        ring_pts = [
            ( rx, y,  cz),
            ( cx, y,  rz),
            (-cx, y,  rz),
            (-rx, y,  cz),
            (-rx, y, -cz),
            (-cx, y, -rz),
            ( cx, y, -rz),
            ( rx, y, -cz),
        ]
        verts.extend(ring_pts)
    bot_c = len(verts)
    verts.append((0.0, 0.0, 0.0))
    top_c = len(verts)
    verts.append((0.0, sy, 0.0))

    faces = []
    n = 8
    for r in range(len(rings) - 1):
        base0 = r * n
        base1 = (r + 1) * n
        for i in range(n):
            j = (i + 1) % n
            # Outward CCW for angle increasing from +X toward +Z (Wait: let's verify orientation!)
            # Around Y: (+X, +cz) -> (+cx, +Z) -> (-cx, +Z)... That is clockwise when viewed from +Y!
            # So (base0+i, base1+j, base0+j) vs (base0+i, base0+j, base1+j):
            # Let's check cross product at +Z face: p0=(cx,0,rz), p1=(-cx,0,rz), p2=(-cx,1,rz)
            # (p1 - p0) = (-2cx, 0, 0), (p2 - p0) = (-2cx, 1, 0) -> cross = (0, 0, -2cx) = -Z (INWARD)!
            # So reverse winding: (base0+i, base1+i, base1+j) and (base0+i, base1+j, base0+j)!
            faces.append((base0 + i, base1 + i, base1 + j))
            faces.append((base0 + i, base1 + j, base0 + j))
    # Bottom cap (-Y normal)
    for i in range(n):
        j = (i + 1) % n
        faces.append((bot_c, i, j))
    # Top cap (+Y normal)
    top_base = (len(rings) - 1) * n
    for i in range(n):
        j = (i + 1) % n
        faces.append((top_c, top_base + j, top_base + i))

    return MeshPart(name, mat, np.array(verts, dtype=np.float32), np.array(faces, dtype=np.uint32), flat=True)


def make_lathe(
    name: str,
    mat: str,
    profile: List[Tuple[float, float]],
    segments: int = 8,
    flat: bool = True,
    cap_bottom: bool = True,
    cap_top: bool = True,
    phase: float = 0.0,
) -> MeshPart:
    """
    Revolves a (radius, y) profile around the Y axis.
    Profile should go from bottom (y_min) to top (y_max).
    """
    verts = []
    # Angle goes CCW when viewed from +Y: theta = 0 at +X, pi/2 at -Z so cross product points outward
    # Actually let's use x = r * cos(a), z = -r * sin(a) so increasing 'a' is CCW from +Y!
    for r, y in profile:
        for i in range(segments):
            a = phase + 2.0 * math.pi * i / segments
            verts.append((r * math.cos(a), y, -r * math.sin(a)))

    faces = []
    num_rings = len(profile)
    for r in range(num_rings - 1):
        b0 = r * segments
        b1 = (r + 1) * segments
        for i in range(segments):
            j = (i + 1) % segments
            # Verify outward normal at a=0 (+X):
            # v0 = (r, y0, 0), v1 = (r, y0, -eps), v2 = (r, y1, -eps)
            # (v1 - v0) = (0, 0, -eps), (v2 - v0) = (0, dy, -eps)
            # cross = (+eps*dy, 0, 0) = +X (OUTWARD)!
            faces.append((b0 + i, b0 + j, b1 + j))
            faces.append((b0 + i, b1 + j, b1 + i))

    if cap_bottom and profile[0][0] > 1e-5:
        bc = len(verts)
        verts.append((0.0, profile[0][1], 0.0))
        for i in range(segments):
            j = (i + 1) % segments
            # -Y normal: (bc, j, i)
            faces.append((bc, j, i))

    if cap_top and profile[-1][0] > 1e-5:
        tc = len(verts)
        verts.append((0.0, profile[-1][1], 0.0))
        tb = (num_rings - 1) * segments
        for i in range(segments):
            j = (i + 1) % segments
            # +Y normal: (tc, tb+i, tb+j)
            faces.append((tc, tb + i, tb + j))

    return MeshPart(name, mat, np.array(verts, dtype=np.float32), np.array(faces, dtype=np.uint32), flat=flat)


def make_icosphere(
    name: str,
    mat: str,
    radius: float = 1.0,
    subdivisions: int = 1,
    flat: bool = False,
    deform_fn=None,
) -> MeshPart:
    """Subdivided icosphere with optional deterministic stylized sculpting function."""
    phi = (1.0 + math.sqrt(5.0)) / 2.0
    verts = [
        [-1, phi, 0], [1, phi, 0], [-1, -phi, 0], [1, -phi, 0],
        [0, -1, phi], [0, 1, phi], [0, -1, -phi], [0, 1, -phi],
        [phi, 0, -1], [phi, 0, 1], [-phi, 0, -1], [-phi, 0, 1],
    ]
    verts = [np.array(v, dtype=np.float64) / np.linalg.norm(v) for v in verts]
    faces = [
        (0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11),
        (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
        (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9),
        (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1),
    ]

    for _ in range(subdivisions):
        mid_cache = {}

        def midpoint(a: int, b: int) -> int:
            key = (min(a, b), max(a, b))
            if key in mid_cache:
                return mid_cache[key]
            m = (verts[a] + verts[b]) * 0.5
            m = m / np.linalg.norm(m)
            idx = len(verts)
            verts.append(m)
            mid_cache[key] = idx
            return idx

        new_faces = []
        for a, b, c in faces:
            ab = midpoint(a, b)
            bc = midpoint(b, c)
            ca = midpoint(c, a)
            new_faces.extend([
                (a, ab, ca),
                (b, bc, ab),
                (c, ca, bc),
                (ab, bc, ca),
            ])
        faces = new_faces

    arr = np.array(verts, dtype=np.float32) * radius
    if deform_fn is not None:
        arr = deform_fn(arr).astype(np.float32)

    # Verify outward winding against centroid
    center = arr.mean(axis=0)
    fixed_faces = []
    for a, b, c in faces:
        n = np.cross(arr[b] - arr[a], arr[c] - arr[a])
        tri_c = (arr[a] + arr[b] + arr[c]) / 3.0 - center
        if np.dot(n, tri_c) < 0:
            fixed_faces.append((a, c, b))
        else:
            fixed_faces.append((a, b, c))

    return MeshPart(name, mat, arr, np.array(fixed_faces, dtype=np.uint32), flat=flat)


def make_ring_band(
    name: str,
    mat: str,
    inner_r: float,
    outer_r: float,
    y_bot: float,
    y_top: float,
    segments: int = 32,
) -> MeshPart:
    """Creates a clean flat solid annular ring (washer) from y_bot to y_top."""
    verts = []
    # 4 rings: (outer, y_bot), (outer, y_top), (inner, y_top), (inner, y_bot)
    ring_specs = [
        (outer_r, y_bot),
        (outer_r, y_top),
        (inner_r, y_top),
        (inner_r, y_bot),
    ]
    for r, y in ring_specs:
        for i in range(segments):
            a = 2.0 * math.pi * i / segments
            verts.append((r * math.cos(a), y, -r * math.sin(a)))

    faces = []
    for k in range(4):
        b0 = k * segments
        b1 = ((k + 1) % 4) * segments
        for i in range(segments):
            j = (i + 1) % segments
            faces.append((b0 + i, b0 + j, b1 + j))
            faces.append((b0 + i, b1 + j, b1 + i))

    return MeshPart(name, mat, np.array(verts, dtype=np.float32), np.array(faces, dtype=np.uint32), flat=True)


def make_crystal_shard(
    name: str,
    mat: str,
    base_r: float,
    mid_r: float,
    height: float,
    tip_h: float,
    sides: int = 6,
) -> MeshPart:
    """Faceted stylized pointed hexagonal crystal shard resting at Y=0."""
    verts = []
    # Ring 0: base (y=0), Ring 1: shoulder (y=height - tip_h)
    for r, y in [(base_r, 0.0), (mid_r, height - tip_h)]:
        for i in range(sides):
            a = 2.0 * math.pi * i / sides
            # Slight natural crystal facet width variation
            w = 1.0 + 0.08 * math.sin(i * 2.1)
            verts.append((r * w * math.cos(a), y, -r * w * math.sin(a)))
    bot_c = len(verts)
    verts.append((0.0, 0.0, 0.0))
    tip_v = len(verts)
    verts.append((0.0, height, 0.0))

    faces = []
    for i in range(sides):
        j = (i + 1) % sides
        # Side quad
        faces.append((i, j, sides + j))
        faces.append((i, sides + j, sides + i))
        # Tip pyramid face
        faces.append((sides + i, sides + j, tip_v))
        # Bottom cap
        faces.append((bot_c, j, i))

    return MeshPart(name, mat, np.array(verts, dtype=np.float32), np.array(faces, dtype=np.uint32), flat=True)


# =============================================================================
# 10 ArenaGear Stylized Low-Poly 3D Assets
# =============================================================================

def build_01_small_fantasy_tree() -> List[MeshPart]:
    """1. 小型幻想树木 — Rounded, bright 3-tier stylized cartoon fantasy tree."""
    parts = []
    # Trunk with slight flared base
    trunk = make_lathe(
        "Trunk", "bark_warm",
        [(0.42, 0.0), (0.30, 0.45), (0.24, 1.35), (0.18, 2.0)],
        segments=7, flat=True,
    )
    parts.append(trunk)

    # 3 plump rounded cartoon foliage puffs (smooth-shaded low-poly puffs matching concept art)
    def puff_deform(scale_x, scale_y, scale_z, seed):
        def fn(v):
            out = v.copy()
            # Gently flatten bottom of each cartoon puff + subtle organic lumpiness
            bump = 1.0 + 0.07 * np.sin(v[:, 0] * 3.1 + seed) * np.cos(v[:, 2] * 2.9 - seed)
            out[:, 0] *= scale_x * bump
            out[:, 2] *= scale_z * bump
            out[:, 1] = np.where(out[:, 1] < 0, out[:, 1] * scale_y * 0.72, out[:, 1] * scale_y * 1.05)
            return out
        return fn

    tier1 = make_icosphere("Foliage_Lower", "leaf_deep", 1.0, subdivisions=2, flat=False,
                           deform_fn=puff_deform(1.22, 0.92, 1.22, 1.0))
    tier1.translate(0.0, 1.65, 0.0)
    parts.append(tier1)

    tier2 = make_icosphere("Foliage_Mid", "leaf_mid", 1.0, subdivisions=2, flat=False,
                           deform_fn=puff_deform(0.96, 0.85, 0.96, 2.5))
    tier2.translate(0.04, 2.48, -0.03)
    parts.append(tier2)

    tier3 = make_icosphere("Foliage_Top", "leaf_bright", 1.0, subdivisions=1, flat=False,
                           deform_fn=puff_deform(0.62, 0.68, 0.62, 4.1))
    tier3.translate(-0.02, 3.22, 0.02)
    parts.append(tier3)
    return parts


def build_02_large_fantasy_tree() -> List[MeshPart]:
    """2. 大型幻想树木 — Lush multi-cluster heroic stylized low-poly fantasy tree."""
    parts = []
    # Main sturdy trunk
    trunk_pieces = [
        make_lathe(
            "Trunk_Core", "bark_warm",
            [(0.72, 0.0), (0.52, 0.7), (0.42, 2.0), (0.36, 3.2)],
            segments=8, flat=True,
        )
    ]
    # 4 stylized root buttresses seated cleanly at y=0
    for i in range(4):
        ang = i * (math.pi * 0.5) + 0.35
        root = make_lathe("Root", "bark_warm", [(0.26, 0.0), (0.20, 0.35), (0.08, 0.85)], segments=6, flat=True)
        root.rotate_euler(rx=0.42, ry=ang)
        root.translate(math.cos(ang) * 0.44, 0.08, -math.sin(ang) * 0.44)
        # Clamp root bottom cleanly to y >= 0 so trunk sits 100% flush
        root.positions[:, 1] = np.maximum(root.positions[:, 1], 0.0)
        trunk_pieces.append(root)
    # Two stubby cartoon branches supporting side canopy puffs
    for side, ang in [(1, 0.6), (-1, 3.5)]:
        br = make_lathe("Branch", "bark_warm", [(0.20, 0.0), (0.13, 1.1)], segments=6, flat=True)
        br.rotate_euler(rz=0.72 * side, ry=ang)
        br.translate(0.0, 2.0, 0.0)
        trunk_pieces.append(br)
    parts.append(merge_parts("Trunk", "bark_warm", trunk_pieces))

    def puff_fn(sx, sy, sz, seed):
        def fn(v):
            out = v.copy()
            bump = 1.0 + 0.08 * np.sin(v[:, 0] * 2.7 + seed) * np.cos(v[:, 2] * 2.5 + seed * 0.7)
            out[:, 0] *= sx * bump
            out[:, 2] *= sz * bump
            out[:, 1] = np.where(out[:, 1] < 0, out[:, 1] * sy * 0.70, out[:, 1] * sy * 1.04)
            return out
        return fn

    # Deep green lower canopy cluster (3 overlapping puffs, lean low-poly subdiv=1)
    low_puffs = []
    for idx, (dx, dy, dz, rx, ry, rz) in enumerate([
        (-0.85, 2.85,  0.45, 1.25, 0.98, 1.20),
        ( 0.85, 2.95,  0.30, 1.20, 0.95, 1.18),
        ( 0.05, 2.80, -0.85, 1.28, 0.96, 1.18),
    ]):
        p = make_icosphere("P", "leaf_deep", 1.0, subdivisions=1, flat=False,
                           deform_fn=puff_fn(rx, ry, rz, idx * 1.7))
        p.translate(dx, dy, dz)
        low_puffs.append(p)
    parts.append(merge_parts("Foliage_Lower", "leaf_deep", low_puffs))

    # Mid green hero canopy
    mid_puffs = []
    for idx, (dx, dy, dz, rx, ry, rz, sub) in enumerate([
        ( 0.0,  3.85,  0.10, 1.55, 1.18, 1.50, 2),
        (-0.70, 3.70, -0.40, 1.05, 0.92, 1.05, 1),
        ( 0.72, 3.75, -0.35, 1.02, 0.90, 1.02, 1),
    ]):
        p = make_icosphere("P", "leaf_mid", 1.0, subdivisions=sub, flat=False,
                           deform_fn=puff_fn(rx, ry, rz, 5.0 + idx * 1.9))
        p.translate(dx, dy, dz)
        mid_puffs.append(p)
    parts.append(merge_parts("Foliage_Mid", "leaf_mid", mid_puffs))

    # Bright sunlit crown puff
    crown = make_icosphere("Foliage_Crown", "leaf_bright", 1.0, subdivisions=1, flat=False,
                           deform_fn=puff_fn(1.12, 0.98, 1.08, 11.3))
    crown.translate(0.05, 4.95, 0.02)
    parts.append(crown)
    return parts


def build_03_low_poly_rock() -> List[MeshPart]:
    """3. 低多边形岩石 — Smooth-edged stylized low-poly boulder cluster with flat grounded base."""
    def rock_deform(sx, sy, sz, seed):
        def fn(v):
            out = v.copy()
            # Organic stylized faceted contour
            n1 = np.sin(v[:, 0] * 2.4 + seed) * np.cos(v[:, 2] * 2.1 - seed)
            n2 = np.cos(v[:, 1] * 2.7 + v[:, 0] * 1.6 + seed * 0.5)
            f = 1.0 + 0.14 * n1 + 0.08 * n2
            out[:, 0] *= sx * f
            out[:, 1] *= sy * f
            out[:, 2] *= sz * f
            # Flatten bottom cleanly so it sits solidly on grass/stone
            out[:, 1] = np.maximum(out[:, 1], -sy * 0.45)
            return out
        return fn

    main_rock = make_icosphere("Rock_Main", "rock_light", 1.0, subdivisions=2, flat=True,
                               deform_fn=rock_deform(1.15, 0.88, 0.95, 1.2))
    main_rock.translate(-0.18, 0.40, 0.05)

    side_rock = make_icosphere("Rock_Side", "rock_mid", 1.0, subdivisions=1, flat=True,
                               deform_fn=rock_deform(0.62, 0.52, 0.56, 3.8))
    side_rock.translate(0.85, 0.23, -0.32)

    pebble = make_icosphere("Rock_Pebble", "rock_light", 1.0, subdivisions=1, flat=True,
                            deform_fn=rock_deform(0.40, 0.30, 0.36, 7.1))
    pebble.translate(0.55, 0.14, 0.62)

    return [main_rock, side_rock, pebble]


def _build_crystal_pedestal() -> List[MeshPart]:
    """Shared ancient octagonal stone pedestal base for Blue & Purple glowing crystals."""
    base = make_lathe(
        "Pedestal_Base", "stone_mid",
        [(1.12, 0.0), (1.10, 0.24), (0.96, 0.34), (0.86, 0.72), (0.94, 0.80), (0.82, 0.94)],
        segments=8, flat=True, phase=math.pi / 8.0,
    )
    # 4 corner stone clasps gripping the crystal cluster
    clasps = []
    for i in range(4):
        a = i * math.pi * 0.5 + math.pi * 0.25
        c = make_box("Clasp", "stone_cream", 0.34, 0.62, 0.30, bevel=0.05)
        c.rotate_euler(rx=-0.18, ry=a)
        c.translate(math.cos(a) * 0.78, 0.28, -math.sin(a) * 0.78)
        clasps.append(c)
    return [base, merge_parts("Pedestal_Clasps", "stone_cream", clasps)]


def build_04_blue_glowing_crystal() -> List[MeshPart]:
    """4. 蓝色发光水晶 — Faceted cyan/aqua glowing landmark crystal on ancient stone pedestal."""
    parts = _build_crystal_pedestal()

    # Hero central crystal spire
    core = make_crystal_shard("Crystal_Core", "crystal_blue_core", 0.44, 0.54, 2.55, 0.78, sides=6)
    core.translate(0.0, 0.78, 0.0)
    parts.append(core)

    # Flanking deep-aqua shards
    deep_shards = []
    for (ang, tilt, r0, r1, h, th, dist) in [
        (0.35, 0.34, 0.28, 0.34, 1.75, 0.55, 0.36),
        (2.45, 0.38, 0.26, 0.32, 1.62, 0.50, 0.38),
        (4.55, 0.32, 0.27, 0.33, 1.70, 0.52, 0.34),
    ]:
        s = make_crystal_shard("S", "crystal_blue_deep", r0, r1, h, th, sides=6)
        s.rotate_euler(rx=tilt, ry=ang)
        s.translate(math.sin(ang) * dist, 0.72, math.cos(ang) * dist)
        deep_shards.append(s)
    parts.append(merge_parts("Crystal_Shards_Deep", "crystal_blue_deep", deep_shards))

    # Bright ice-cyan accent shards
    tip_shards = []
    for (ang, tilt, r0, r1, h, th, dist) in [
        (1.40, 0.46, 0.20, 0.24, 1.25, 0.42, 0.42),
        (3.60, 0.44, 0.21, 0.25, 1.30, 0.44, 0.40),
    ]:
        s = make_crystal_shard("S", "crystal_blue_tip", r0, r1, h, th, sides=6)
        s.rotate_euler(rx=tilt, ry=ang)
        s.translate(math.sin(ang) * dist, 0.70, math.cos(ang) * dist)
        tip_shards.append(s)
    parts.append(merge_parts("Crystal_Shards_Bright", "crystal_blue_tip", tip_shards))
    return parts


def build_05_purple_glowing_crystal() -> List[MeshPart]:
    """5. 紫色发光水晶 — Faceted arcane violet/lavender glowing landmark crystal on matching pedestal."""
    parts = _build_crystal_pedestal()

    # Twin-peaked heroic arcane purple silhouette (unified family with blue, distinct silhouette)
    core_main = make_crystal_shard("Crystal_Main", "crystal_purple_core", 0.43, 0.52, 2.60, 0.82, sides=6)
    core_main.rotate_euler(rz=0.06)
    core_main.translate(-0.08, 0.78, 0.0)
    core_twin = make_crystal_shard("Crystal_Twin", "crystal_purple_core", 0.32, 0.38, 2.05, 0.65, sides=6)
    core_twin.rotate_euler(rz=-0.22, rx=0.12)
    core_twin.translate(0.28, 0.76, 0.14)
    parts.append(merge_parts("Crystal_Core", "crystal_purple_core", [core_main, core_twin]))

    deep_shards = []
    for (ang, tilt, r0, r1, h, th, dist) in [
        (0.95, 0.36, 0.27, 0.33, 1.65, 0.52, 0.36),
        (3.15, 0.38, 0.28, 0.34, 1.72, 0.55, 0.36),
        (5.10, 0.35, 0.25, 0.31, 1.50, 0.48, 0.38),
    ]:
        s = make_crystal_shard("S", "crystal_purple_deep", r0, r1, h, th, sides=6)
        s.rotate_euler(rx=tilt, ry=ang)
        s.translate(math.sin(ang) * dist, 0.72, math.cos(ang) * dist)
        deep_shards.append(s)
    parts.append(merge_parts("Crystal_Shards_Deep", "crystal_purple_deep", deep_shards))

    tip_shards = []
    for (ang, tilt, r0, r1, h, th, dist) in [
        (2.05, 0.48, 0.20, 0.24, 1.28, 0.42, 0.42),
        (4.20, 0.45, 0.19, 0.23, 1.22, 0.40, 0.42),
    ]:
        s = make_crystal_shard("S", "crystal_purple_tip", r0, r1, h, th, sides=6)
        s.rotate_euler(rx=tilt, ry=ang)
        s.translate(math.sin(ang) * dist, 0.70, math.cos(ang) * dist)
        tip_shards.append(s)
    parts.append(merge_parts("Crystal_Shards_Bright", "crystal_purple_tip", tip_shards))
    return parts


def build_06_ancient_stone_pillar() -> List[MeshPart]:
    """6. 远古石柱 — Stepped stylized ancient arena pillar with beveled shaft and subtle glowing runes."""
    parts = []
    # Stepped plinth base
    plinth_low = make_box("Plinth_Low", "stone_mid", 1.76, 0.34, 1.76, bevel=0.06)
    plinth_hi = make_box("Plinth_Hi", "stone_light", 1.44, 0.32, 1.44, bevel=0.05)
    plinth_hi.translate(0.0, 0.34, 0.0)
    parts.append(plinth_low)

    # Main chamfered square/octagonal stone shaft (3 subtle stacked masonry drums)
    shaft_pieces = [plinth_hi]
    for idx, (y0, h, w) in enumerate([
        (0.66, 1.02, 1.12),
        (1.70, 1.02, 1.06),
        (2.74, 1.02, 1.04),
    ]):
        drum = make_box(f"Drum_{idx}", "stone_light", w, h, w, bevel=0.08)
        drum.translate(0.0, y0, 0.0)
        shaft_pieces.append(drum)
    parts.append(merge_parts("Pillar_Shaft", "stone_light", shaft_pieces))

    # Decorative carved trim bands & capital crown
    trim_pieces = []
    for y_band, w in [(1.64, 1.18), (2.68, 1.14), (3.76, 1.38)]:
        band = make_box("Band", "stone_cream", w, 0.14, w, bevel=0.04)
        band.translate(0.0, y_band, 0.0)
        trim_pieces.append(band)
    cap = make_box("Capital", "stone_cream", 1.66, 0.36, 1.66, bevel=0.07)
    cap.translate(0.0, 3.90, 0.0)
    trim_pieces.append(cap)
    cap_top = make_box("Capital_Top", "stone_cream", 1.30, 0.18, 1.30, bevel=0.05)
    cap_top.translate(0.0, 4.26, 0.0)
    trim_pieces.append(cap_top)
    parts.append(merge_parts("Pillar_Capital_Trim", "stone_cream", trim_pieces))

    # 4 subtle glowing sky-blue rune inlays on the four faces of the upper shaft
    runes = []
    for i in range(4):
        ang = i * math.pi * 0.5
        # Vertical glowing glyph bar + top diamond dot (lean 12-tri boxes)
        bar = make_box("R", "rune_glow", 0.12, 0.52, 0.05, bevel=0.0)
        bar.translate(0.0, 2.95, 0.525)
        bar.rotate_euler(ry=ang)
        dot = make_box("D", "rune_glow", 0.16, 0.16, 0.05, bevel=0.0)
        dot.rotate_euler(rz=math.pi * 0.25)
        dot.translate(0.0, 3.56, 0.525)
        dot.rotate_euler(ry=ang)
        runes.extend([bar, dot])
    parts.append(merge_parts("Pillar_Runes", "rune_glow", runes))
    return parts


def build_07_small_mushroom() -> List[MeshPart]:
    """7. 小型蘑菇 — Cute stylized red-capped fantasy mushroom duo with cream spots."""
    stems = []
    caps = []
    spots = []

    def add_mushroom(tx, tz, scale, tilt_x, tilt_z, spot_seed):
        # Chubby tapered cream stem
        stem = make_lathe(
            "Stem", "mushroom_stem",
            [(0.22 * scale, 0.0), (0.25 * scale, 0.16 * scale), (0.19 * scale, 0.42 * scale), (0.17 * scale, 0.56 * scale)],
            segments=10, flat=False,
        )
        # Plump domed cartoon cap (lathe profile with soft curved underside and rounded dome)
        cap = make_lathe(
            "Cap", "mushroom_cap",
            [
                (0.16 * scale, 0.48 * scale),
                (0.46 * scale, 0.46 * scale),
                (0.56 * scale, 0.54 * scale),
                (0.54 * scale, 0.68 * scale),
                (0.44 * scale, 0.83 * scale),
                (0.26 * scale, 0.94 * scale),
                (0.06 * scale, 0.99 * scale),
            ],
            segments=12, flat=False,
        )
        # Raised cute cream spots clearly hugging the dome surface
        local_spots = []
        # (azimuth_deg, radius_from_axis, y_height, spot_radius, spot_thickness)
        spot_configs = [
            (  0.0, 0.00, 0.99, 0.13, 0.06),
            ( 30.0, 0.40, 0.81, 0.12, 0.06),
            (125.0, 0.42, 0.79, 0.11, 0.06),
            (215.0, 0.41, 0.80, 0.12, 0.06),
            (310.0, 0.42, 0.78, 0.10, 0.06),
            ( 75.0, 0.52, 0.65, 0.09, 0.055),
            (265.0, 0.52, 0.64, 0.09, 0.055),
        ]
        for deg, rad, sy, sr, sh in spot_configs:
            a = math.radians(deg)
            sx = rad * math.cos(a)
            sz = rad * math.sin(a)
            sp = make_icosphere("Sp", "mushroom_spot", 1.0, subdivisions=0, flat=False)
            sp.scale(sr * scale, sh * scale, sr * scale)
            nx, ny, nz = sx, max(sy - 0.50, 0.08), sz
            ang_y = math.atan2(nx, nz)
            horiz = math.hypot(nx, nz)
            ang_x = math.atan2(horiz, ny)
            sp.rotate_euler(rx=ang_x, ry=ang_y)
            sp.translate(sx * scale, sy * scale, sz * scale)
            local_spots.append(sp)

        for p in [stem, cap] + local_spots:
            p.rotate_euler(rx=tilt_x, rz=tilt_z)
            p.translate(tx, 0.0, tz)
        stems.append(stem)
        caps.append(cap)
        spots.extend(local_spots)

    # Main plump hero mushroom + cute smaller companion
    add_mushroom(-0.14, 0.05, 1.0, 0.05, -0.07, 1)
    add_mushroom(0.42, -0.18, 0.64, -0.08, 0.14, 2)

    return [
        merge_parts("Mushroom_Stems", "mushroom_stem", stems),
        merge_parts("Mushroom_Caps", "mushroom_cap", caps),
        merge_parts("Mushroom_Spots", "mushroom_spot", spots),
    ]


def build_08_ancient_portal() -> List[MeshPart]:
    """8. 远古传送门 — Decorative southern ancient stone archway with glowing sky-blue runes."""
    parts = []

    # Wide flat stone threshold slab at bottom
    threshold = make_box("Portal_Threshold", "stone_cream", 5.6, 0.28, 1.75, bevel=0.06)
    parts.append(threshold)

    # Left & right sturdy stepped pillars
    pillar_blocks = []
    for side in (-1.0, 1.0):
        x = side * 2.10
        base = make_box("Base", "stone_mid", 1.38, 0.48, 1.56, bevel=0.06)
        base.translate(x, 0.24, 0.0)
        pillar_blocks.append(base)
        for j, (y0, h) in enumerate([(0.72, 0.88), (1.62, 0.88), (2.52, 0.62)]):
            blk = make_box("Blk", "stone_light", 1.12, h, 1.24, bevel=0.06)
            blk.translate(x, y0, 0.0)
            pillar_blocks.append(blk)
    parts.append(merge_parts("Portal_Pillars", "stone_light", pillar_blocks))

    # Rounded low-poly stone arch made of 9 beveled voussoir stone blocks + central keystone
    arch_stones = []
    arch_center_y = 2.95
    arch_r = 2.10
    num_seg = 9
    for i in range(num_seg):
        # Angle from 0 (right) to pi (left)
        t = (i + 0.5) / num_seg
        ang = t * math.pi
        cx = math.cos(ang) * arch_r
        cy = arch_center_y + math.sin(ang) * arch_r
        is_keystone = (i == num_seg // 2)
        bw = 1.06 if is_keystone else 0.90
        bh = 1.08 if is_keystone else 0.84
        bd = 1.34 if is_keystone else 1.16
        mat = "stone_cream" if is_keystone else "stone_mid"
        stone = make_box("V", mat, bw, bh, bd, bevel=0.06)
        stone.translate(0.0, -bh * 0.5, 0.0)
        stone.rotate_euler(rz=ang - math.pi * 0.5)
        stone.translate(cx, cy, 0.0)
        arch_stones.append((mat, stone))

    parts.append(merge_parts("Portal_Arch_Stones", "stone_mid", [s for m, s in arch_stones if m == "stone_mid"]))
    parts.append(merge_parts("Portal_Keystone", "stone_cream", [s for m, s in arch_stones if m == "stone_cream"]))

    # Glowing ancient sky-blue runes on front & back of the pillars and arch (opaque emissive, lean 12-tri boxes)
    runes = []
    for z_sign in (-1.0, 1.0):
        # Pillar runes
        for side in (-1.0, 1.0):
            px = side * 2.10
            for ry in (1.15, 2.05):
                rbar = make_box("PR", "rune_glow", 0.34, 0.10, 0.06, bevel=0.0)
                rbar.translate(px, ry, z_sign * 0.63)
                rv = make_box("PRV", "rune_glow", 0.10, 0.42, 0.06, bevel=0.0)
                rv.translate(px, ry - 0.16, z_sign * 0.63)
                runes.extend([rbar, rv])
        # Arch runes on 6 non-keystone arch blocks
        for i in (1, 2, 3, 5, 6, 7):
            t = (i + 0.5) / num_seg
            ang = t * math.pi
            cx = math.cos(ang) * arch_r
            cy = arch_center_y + math.sin(ang) * arch_r
            rg = make_box("AR", "rune_glow", 0.32, 0.14, 0.06, bevel=0.0)
            rg.translate(0.0, -0.07, 0.0)
            rg.rotate_euler(rz=ang - math.pi * 0.5)
            rg.translate(cx, cy, z_sign * 0.59)
            runes.append(rg)
        # Keystone diamond emblem
        kd = make_box("KD", "rune_glow", 0.34, 0.34, 0.06, bevel=0.0)
        kd.translate(0.0, -0.17, 0.0)
        kd.rotate_euler(rz=math.pi * 0.25)
        kd.translate(0.0, arch_center_y + arch_r, z_sign * 0.68)
        runes.append(kd)

    # Subtle glowing magic threshold strip embedded into floor slab
    strip = make_box("Threshold_Glow", "portal_glow", 3.10, 0.05, 0.24, bevel=0.0)
    strip.translate(0.0, 0.27, 0.0)
    runes.append(strip)
    parts.append(merge_parts("Portal_Runes", "rune_glow", runes))
    return parts


def build_09_circular_magic_circle() -> List[MeshPart]:
    """9. 圆形魔法阵 — Flat glowing sky-blue arcane floor circle for player spawn point."""
    parts = []

    # Clean thin circular stone inlay base disk (sits flush at y=0, total height ~0.08m)
    base_disk = make_lathe(
        "MagicCircle_StoneBase", "stone_cream",
        [(3.02, 0.0), (3.00, 0.03), (2.94, 0.045)],
        segments=32, flat=True,
    )
    parts.append(base_disk)

    # Concentric glowing blue rings
    rings = [
        make_ring_band("Outer", "rune_glow", 2.66, 2.86, 0.04, 0.078, segments=32),
        make_ring_band("Mid",   "rune_glow", 2.02, 2.16, 0.04, 0.076, segments=32),
        make_ring_band("Inner", "rune_glow", 1.10, 1.24, 0.04, 0.078, segments=28),
        make_ring_band("Core",  "rune_glow", 0.72, 0.82, 0.04, 0.074, segments=24),
    ]
    parts.append(merge_parts("MagicCircle_Rings", "rune_glow", rings))

    # Inscribed rotated double-square star geometry + 8 outer rune pips (lean 12-tri boxes)
    glyphs = []
    sq_r = 2.04  # Inscribed inside mid ring
    side_len = sq_r * math.sqrt(2.0)
    dist = sq_r * math.sqrt(2.0) * 0.5
    for rot_offset in (0.0, math.pi * 0.25):
        for k in range(4):
            ang = rot_offset + k * math.pi * 0.5
            bar = make_box("Bar", "rune_ring", side_len, 0.034, 0.11, bevel=0.0)
            bar.translate(0.0, 0.042, dist)
            bar.rotate_euler(ry=ang)
            glyphs.append(bar)

    # 8 glowing geometric rune markers evenly spaced between outer & mid ring
    for i in range(8):
        ang = i * (2.0 * math.pi / 8.0)
        r_mid = 2.41
        if i % 2 == 0:
            pip = make_box("Pip", "rune_ring", 0.24, 0.036, 0.24, bevel=0.0)
            pip.rotate_euler(ry=math.pi * 0.25)
        else:
            pip = make_box("Pip", "rune_ring", 0.34, 0.036, 0.13, bevel=0.0)
        pip.translate(0.0, 0.042, r_mid)
        pip.rotate_euler(ry=ang)
        glyphs.append(pip)

    parts.append(merge_parts("MagicCircle_Glyphs", "rune_ring", glyphs))
    return parts


def build_10_stone_tile_module() -> List[MeshPart]:
    """10. 石板地面模块 — Modular 4x4m beveled stylized stone flagstone floor tile."""
    parts = []
    # Solid mortar / under-bed base (4.0 x 0.24 x 4.0)
    bed = make_box("Tile_MortarBed", "stone_mortar", 4.0, 0.24, 4.0, bevel=0.0)
    parts.append(bed)

    # Modular arrangement of 7 stylized beveled stone flagstones covering 4.0 x 4.0 cleanly
    # Coordinates in [-2, 2] x [-2, 2], with crisp 0.08m mortar gaps between stones
    # (cx, cz, w, d, mat_key, h_offset)
    slab_specs = [
        (-1.10, -1.20, 1.72, 1.52, "stone_cream", 0.004),
        ( 0.82, -1.30, 2.02, 1.32, "stone_light", 0.000),
        (-1.26,  0.14, 1.40, 1.06, "stone_light", 0.002),
        ( 0.06,  0.04, 1.14, 1.26, "stone_cream", 0.006),
        ( 1.32,  0.18, 1.28, 1.54, "stone_mid",   0.000),
        (-0.88,  1.34, 2.16, 1.24, "stone_cream", 0.003),
        ( 1.08,  1.46, 1.66, 0.98, "stone_light", 0.001),
    ]
    by_mat: Dict[str, List[MeshPart]] = {"stone_cream": [], "stone_light": [], "stone_mid": []}
    for cx, cz, w, d, m, dh in slab_specs:
        slab = make_box("Slab", m, w, 0.13 + dh, d, bevel=0.035)
        slab.translate(cx, 0.22, cz)
        by_mat[m].append(slab)

    for m, label in [("stone_cream", "Slabs_Cream"), ("stone_light", "Slabs_Light"), ("stone_mid", "Slabs_Accent")]:
        if by_mat[m]:
            parts.append(merge_parts(label, m, by_mat[m]))
    return parts


# =============================================================================
# Grounding / Centering Normalization (Bottom Center = 0, 0, 0)
# =============================================================================

def normalize_bottom_center(parts: List[MeshPart]) -> List[MeshPart]:
    all_pos = np.vstack([p.positions for p in parts])
    min_xyz = all_pos.min(axis=0)
    max_xyz = all_pos.max(axis=0)
    cx = float((min_xyz[0] + max_xyz[0]) * 0.5)
    min_y = float(min_xyz[1])
    cz = float((min_xyz[2] + max_xyz[2]) * 0.5)
    for p in parts:
        p.translate(-cx, -min_y, -cz)
    return parts


# =============================================================================
# Strict glTF 2.0 Binary (.glb) Exporter
# =============================================================================

def export_glb(filepath: str, asset_name: str, parts: List[MeshPart]) -> dict:
    """Exports MeshParts into a strict glTF 2.0 binary (.glb) file and returns stats."""
    bin_chunks = bytearray()
    buffer_views = []
    accessors = []
    meshes = []
    nodes = []

    used_mat_keys = []
    mat_index_map = {}
    for p in parts:
        if p.material not in mat_index_map:
            mat_index_map[p.material] = len(used_mat_keys)
            used_mat_keys.append(p.material)

    gltf_materials = []
    for key in used_mat_keys:
        spec = MATERIALS[key]
        lin_rgb = hex_to_linear(spec["hex"])
        m_dict = {
            "name": key,
            "pbrMetallicRoughness": {
                "baseColorFactor": [lin_rgb[0], lin_rgb[1], lin_rgb[2], 1.0],
                "metallicFactor": float(spec.get("metallic", 0.0)),
                "roughnessFactor": float(spec.get("roughness", 0.8)),
            },
            "alphaMode": "OPAQUE",
            "doubleSided": False,
        }
        if "emissive" in spec:
            em_rgb = hex_to_linear(spec["emissive"])
            strength = float(spec.get("emissive_strength", 1.0))
            m_dict["emissiveFactor"] = [
                min(1.0, em_rgb[0] * strength),
                min(1.0, em_rgb[1] * strength),
                min(1.0, em_rgb[2] * strength),
            ]
        gltf_materials.append(m_dict)

    def append_buffer(data_bytes: bytes, target: Optional[int] = None) -> int:
        # 4-byte align start offset
        pad = (4 - (len(bin_chunks) % 4)) % 4
        if pad:
            bin_chunks.extend(b"\x00" * pad)
        offset = len(bin_chunks)
        bin_chunks.extend(data_bytes)
        bv = {
            "buffer": 0,
            "byteOffset": offset,
            "byteLength": len(data_bytes),
        }
        if target is not None:
            bv["target"] = target
        bv_idx = len(buffer_views)
        buffer_views.append(bv)
        return bv_idx

    total_verts = 0
    total_tris = 0

    for p in parts:
        pos = np.ascontiguousarray(p.positions, dtype=np.float32)
        nrm = np.ascontiguousarray(p.normals, dtype=np.float32)
        uv = np.ascontiguousarray(p.uvs, dtype=np.float32)

        use_u16 = int(p.indices.max()) < 65535
        idx = np.ascontiguousarray(p.indices, dtype=np.uint16 if use_u16 else np.uint32)
        idx_comp_type = 5123 if use_u16 else 5125

        bv_pos = append_buffer(pos.tobytes(), target=34962)
        bv_nrm = append_buffer(nrm.tobytes(), target=34962)
        bv_uv = append_buffer(uv.tobytes(), target=34962)
        bv_idx = append_buffer(idx.tobytes(), target=34963)

        acc_pos = len(accessors)
        accessors.append({
            "bufferView": bv_pos,
            "componentType": 5126,
            "count": len(pos),
            "type": "VEC3",
            "min": [float(x) for x in pos.min(axis=0)],
            "max": [float(x) for x in pos.max(axis=0)],
        })
        acc_nrm = len(accessors)
        accessors.append({
            "bufferView": bv_nrm,
            "componentType": 5126,
            "count": len(nrm),
            "type": "VEC3",
        })
        acc_uv = len(accessors)
        accessors.append({
            "bufferView": bv_uv,
            "componentType": 5126,
            "count": len(uv),
            "type": "VEC2",
        })
        acc_idx = len(accessors)
        accessors.append({
            "bufferView": bv_idx,
            "componentType": idx_comp_type,
            "count": len(idx),
            "type": "SCALAR",
        })

        mesh_idx = len(meshes)
        meshes.append({
            "name": p.name,
            "primitives": [{
                "attributes": {
                    "POSITION": acc_pos,
                    "NORMAL": acc_nrm,
                    "TEXCOORD_0": acc_uv,
                },
                "indices": acc_idx,
                "material": mat_index_map[p.material],
                "mode": 4,  # TRIANGLES
            }],
        })
        nodes.append({
            "name": p.name,
            "mesh": mesh_idx,
        })

        total_verts += len(pos)
        total_tris += len(idx) // 3

    # Root container node holding all child MeshPart nodes
    child_indices = list(range(len(nodes)))
    root_idx = len(nodes)
    nodes.append({
        "name": asset_name,
        "children": child_indices,
    })

    # Pad BIN buffer to 4-byte boundary
    bin_pad = (4 - (len(bin_chunks) % 4)) % 4
    if bin_pad:
        bin_chunks.extend(b"\x00" * bin_pad)

    gltf = {
        "asset": {
            "version": "2.0",
            "generator": "ArenaGear LowPoly Generator",
        },
        "scene": 0,
        "scenes": [{"name": asset_name, "nodes": [root_idx]}],
        "nodes": nodes,
        "meshes": meshes,
        "materials": gltf_materials,
        "accessors": accessors,
        "bufferViews": buffer_views,
        "buffers": [{"byteLength": len(bin_chunks)}],
    }

    json_bytes = json.dumps(gltf, separators=(",", ":")).encode("utf-8")
    json_pad = (4 - (len(json_bytes) % 4)) % 4
    if json_pad:
        json_bytes += b" " * json_pad

    total_length = 12 + 8 + len(json_bytes) + 8 + len(bin_chunks)
    header = struct.pack("<III", 0x46546C67, 2, total_length)
    json_chunk = struct.pack("<II", len(json_bytes), 0x4E4F534A) + json_bytes
    bin_chunk = struct.pack("<II", len(bin_chunks), 0x004E4942) + bytes(bin_chunks)

    os.makedirs(os.path.dirname(filepath), exist_ok=True)
    with open(filepath, "wb") as f:
        f.write(header)
        f.write(json_chunk)
        f.write(bin_chunk)

    all_pos = np.vstack([p.positions for p in parts])
    mn = all_pos.min(axis=0)
    mx = all_pos.max(axis=0)
    return {
        "file": filepath,
        "size_bytes": total_length,
        "parts": len(parts),
        "vertices": total_verts,
        "triangles": total_tris,
        "bbox_min": [round(float(v), 4) for v in mn],
        "bbox_max": [round(float(v), 4) for v in mx],
        "dimensions": [round(float(mx[i] - mn[i]), 3) for i in range(3)],
    }


def validate_glb(filepath: str) -> Tuple[bool, str]:
    """Reads back a .glb file and verifies glTF 2.0 structural integrity & bottom-center origin."""
    with open(filepath, "rb") as f:
        data = f.read()
    if len(data) < 28:
        return False, "File too short"
    magic, version, total_len = struct.unpack("<III", data[:12])
    if magic != 0x46546C67 or version != 2 or total_len != len(data):
        return False, f"Bad header: magic={hex(magic)} ver={version} len={total_len}/{len(data)}"
    jlen, jtype = struct.unpack("<II", data[12:20])
    if jtype != 0x4E4F534A:
        return False, "Missing JSON chunk"
    gltf = json.loads(data[20 : 20 + jlen].decode("utf-8"))
    b_off = 20 + jlen
    blen, btype = struct.unpack("<II", data[b_off : b_off + 8])
    if btype != 0x004E4942:
        return False, "Missing BIN chunk"
    if blen != gltf["buffers"][0]["byteLength"]:
        return False, "BIN length mismatch"

    # Check all POSITION accessors for NaN/Inf and overall origin
    bin_data = data[b_off + 8 : b_off + 8 + blen]
    mins, maxs = [], []
    for m in gltf["meshes"]:
        for prim in m["primitives"]:
            acc = gltf["accessors"][prim["attributes"]["POSITION"]]
            bv = gltf["bufferViews"][acc["bufferView"]]
            arr = np.frombuffer(bin_data, dtype=np.float32, count=acc["count"] * 3, offset=bv["byteOffset"]).reshape(-1, 3)
            if not np.isfinite(arr).all():
                return False, "Non-finite vertex detected"
            mins.append(arr.min(axis=0))
            maxs.append(arr.max(axis=0))
    gmin = np.vstack(mins).min(axis=0)
    gmax = np.vstack(maxs).max(axis=0)
    cx = (gmin[0] + gmax[0]) * 0.5
    cz = (gmin[2] + gmax[2]) * 0.5
    if abs(gmin[1]) > 1e-3 or abs(cx) > 1e-3 or abs(cz) > 1e-3:
        return False, f"Origin not bottom-center: min_y={gmin[1]:.4f}, cx={cx:.4f}, cz={cz:.4f}"
    return True, "OK"


# =============================================================================
# Software 3D Preview Renderer (Z-buffer + Directional/Ambient/Emissive Shading)
# =============================================================================

def render_asset_preview(parts: List[MeshPart], width: int = 360, height: int = 360) -> Image.Image:
    """Renders a crisp stylized 3/4 preview of the asset onto a soft sky backdrop."""
    # Soft gradient background
    bg = np.zeros((height, width, 3), dtype=np.float32)
    t = np.linspace(0.0, 1.0, height, dtype=np.float32)[:, None, None]
    top_col = np.array([0.84, 0.93, 0.99], dtype=np.float32)
    bot_col = np.array([0.94, 0.96, 0.98], dtype=np.float32)
    bg[:] = top_col * (1.0 - t) + bot_col * t
    zbuf = np.full((height, width), np.inf, dtype=np.float32)

    all_pos = np.vstack([p.positions for p in parts])
    mn = all_pos.min(axis=0)
    mx = all_pos.max(axis=0)
    center = (mn + mx) * 0.5
    radius = max(float(np.linalg.norm(mx - mn)) * 0.5, 0.5)

    # Camera looking from front-right elevated 3/4 view (higher angle for flat floor items)
    is_flat_item = (mx[1] - mn[1]) < 0.6
    elev = math.radians(52.0 if is_flat_item else 27.0)
    azim = math.radians(34.0)
    cam_dir = np.array([
        math.cos(elev) * math.sin(azim),
        math.sin(elev),
        math.cos(elev) * math.cos(azim),
    ], dtype=np.float32)
    cam_pos = center + cam_dir * (radius * 2.65)

    fwd = center - cam_pos
    fwd /= np.linalg.norm(fwd)
    up_world = np.array([0.0, 1.0, 0.0], dtype=np.float32)
    right = np.cross(fwd, up_world)
    right /= np.linalg.norm(right)
    up = np.cross(right, fwd)

    fov_scale = width * 0.95
    light_dir = np.array([0.45, 0.80, 0.38], dtype=np.float32)
    light_dir /= np.linalg.norm(light_dir)

    # Subtle ground shadow disk under the asset
    for p in parts:
        spec = MATERIALS[p.material]
        base_col = np.array(hex_to_srgb(spec["hex"]), dtype=np.float32)
        em_col = np.array(hex_to_srgb(spec["emissive"]), dtype=np.float32) * float(spec.get("emissive_strength", 0.0)) if "emissive" in spec else np.zeros(3, dtype=np.float32)

        idx = p.indices.reshape(-1, 3)
        pos = p.positions
        nrm = p.normals

        # Project all vertices
        rel = pos - cam_pos
        vz = rel @ fwd
        vx = rel @ right
        vy = rel @ up

        sx = (vx / np.maximum(vz, 0.05)) * fov_scale + width * 0.5
        sy = -(vy / np.maximum(vz, 0.05)) * fov_scale + height * 0.52

        for tri in idx:
            i0, i1, i2 = int(tri[0]), int(tri[1]), int(tri[2])
            z0, z1, z2 = vz[i0], vz[i1], vz[i2]
            if z0 <= 0.05 or z1 <= 0.05 or z2 <= 0.05:
                continue
            x0, y0 = sx[i0], sy[i0]
            x1, y1 = sx[i1], sy[i1]
            x2, y2 = sx[i2], sy[i2]

            # Screen-space backface culling (Y goes down, so front-facing CCW in 3D has negative area)
            area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)
            if area >= -1e-4:
                continue

            min_x = max(0, int(math.floor(min(x0, x1, x2))))
            max_x = min(width - 1, int(math.ceil(max(x0, x1, x2))))
            min_y = max(0, int(math.floor(min(y0, y1, y2))))
            max_y = min(height - 1, int(math.ceil(max(y0, y1, y2))))
            if min_x > max_x or min_y > max_y:
                continue

            # Face shading (hemisphere ambient + directional key + subtle rim + emissive)
            fn = (nrm[i0] + nrm[i1] + nrm[i2]) / 3.0
            fn_len = np.linalg.norm(fn)
            if fn_len > 1e-6:
                fn /= fn_len
            ndotl = max(0.0, float(np.dot(fn, light_dir)))
            hemi = 0.52 + 0.16 * float(fn[1])
            shade = hemi + 0.52 * ndotl
            col = np.clip(base_col * shade + em_col * 0.55, 0.0, 1.0)

            px = np.arange(min_x, max_x + 1, dtype=np.float32)[None, :] + 0.5
            py = np.arange(min_y, max_y + 1, dtype=np.float32)[:, None] + 0.5

            w0 = (x1 - x2) * (py - y2) - (y1 - y2) * (px - x2)
            w1 = (x2 - x0) * (py - y0) - (y2 - y0) * (px - x0)
            w2 = (x0 - x1) * (py - y1) - (y0 - y1) * (px - x1)

            # Note: area < 0 for front-facing CCW tris in Y-down screen space,
            # while edge functions w0, w1, w2 as defined above are >= 0 inside.
            inside = (w0 >= 0.0) & (w1 >= 0.0) & (w2 >= 0.0)
            if not inside.any():
                continue

            inv_area = -1.0 / area
            b0 = w0 * inv_area
            b1 = w1 * inv_area
            b2 = w2 * inv_area
            z_interp = b0 * z0 + b1 * z1 + b2 * z2

            sub_z = zbuf[min_y : max_y + 1, min_x : max_x + 1]
            mask = inside & (z_interp < sub_z)
            if mask.any():
                sub_z[mask] = z_interp[mask]
                bg[min_y : max_y + 1, min_x : max_x + 1][mask] = col

    img = Image.fromarray((np.clip(bg, 0.0, 1.0) * 255).astype(np.uint8), mode="RGB")
    return img


# =============================================================================
# Main Generation Pipeline
# =============================================================================

ASSET_BUILDERS = [
    ("01_SmallFantasyTree",    "01. Small Fantasy Tree",    build_01_small_fantasy_tree),
    ("02_LargeFantasyTree",    "02. Large Fantasy Tree",    build_02_large_fantasy_tree),
    ("03_LowPolyRock",         "03. Low Poly Rock",         build_03_low_poly_rock),
    ("04_BlueGlowingCrystal",  "04. Blue Glowing Crystal",  build_04_blue_glowing_crystal),
    ("05_PurpleGlowingCrystal","05. Purple Glowing Crystal",build_05_purple_glowing_crystal),
    ("06_AncientStonePillar",  "06. Ancient Stone Pillar",  build_06_ancient_stone_pillar),
    ("07_SmallMushroom",       "07. Small Mushroom",        build_07_small_mushroom),
    ("08_AncientPortal",       "08. Ancient Portal",        build_08_ancient_portal),
    ("09_CircularMagicCircle", "09. Circular Magic Circle", build_09_circular_magic_circle),
    ("10_StoneTileModule",     "10. Stone Tile Module",     build_10_stone_tile_module),
]


def main():
    out_dir = r"c:\roblox-map\roblox-Arena Gear\assets\models"
    preview_path = r"C:\Users\zzr\.gemini\antigravity\brain\be839e92-b372-42f0-a9c7-aa8c974c1124\arenagear_assets_preview.png"
    os.makedirs(out_dir, exist_ok=True)

    manifest = []
    tiles = []

    for slug, label, builder in ASSET_BUILDERS:
        parts = normalize_bottom_center(builder())
        glb_path = os.path.join(out_dir, f"{slug}.glb")
        stats = export_glb(glb_path, slug, parts)
        ok, msg = validate_glb(glb_path)
        stats["valid"] = ok
        stats["validation_msg"] = msg
        stats["label"] = label
        manifest.append(stats)

        print(f"[{ 'PASS' if ok else 'FAIL' }] {slug}.glb | tris={stats['triangles']:4d} | parts={stats['parts']} | size={stats['dimensions']}m | {stats['size_bytes']} B | {msg}")

        tile = render_asset_preview(parts, 360, 360)
        draw = ImageDraw.Draw(tile)
        # Clean top strip for preview sheet inspection only (NOT inside the 3D models!)
        draw.rectangle([0, 322, 360, 360], fill=(32, 40, 52))
        draw.text((12, 333), f"{label} ({stats['triangles']} tris)", fill=(242, 246, 250))
        tiles.append(tile)

    # Assemble 5x2 contact sheet preview image
    sheet = Image.new("RGB", (360 * 5 + 4 * 8, 360 * 2 + 8), (220, 228, 236))
    for i, tile in enumerate(tiles):
        col = i % 5
        row = i // 5
        sheet.paste(tile, (col * (360 + 8), row * (360 + 8)))
    sheet.save(preview_path)
    print(f"\nSaved preview sheet: {preview_path}")

    manifest_path = os.path.join(out_dir, "manifest.json")
    with open(manifest_path, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
    print(f"Saved manifest: {manifest_path}")


if __name__ == "__main__":
    main()
