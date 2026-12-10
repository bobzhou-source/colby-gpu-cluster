#!/usr/bin/env python3
"""Visual-hull 4-view voxel carver and Atlas-Plate sprite-stack turntable baker.

Inspired by MIT-licensed danielwh2/sprite-stacking: carves a 3D RGBA voxel grid
from transparent orthographic TOP / SIDE / FRONT / BACK views, optionally
applies cylindrical rounding and directional Atlas-Plate shading, exports a
horizontal slice strip, and renders an isometric turntable sheet at exact
ColbyGPUCluster IsoProjection pitch squash (3.4 / 5.5 = ~0.61818).
"""

from __future__ import annotations

import argparse
import math
from pathlib import Path

import numpy as np
from PIL import Image

DEFAULT_SQUASH = 3.4 / 5.5
ATLAS_INK_RGBA = (40, 44, 62, 220)


def _trim_alpha_bbox(img: Image.Image) -> Image.Image:
    rgba = img.convert("RGBA")
    bbox = rgba.getbbox()
    return rgba.crop(bbox) if bbox else rgba


def _resize_view(img: Image.Image, size: tuple[int, int]) -> np.ndarray:
    resized = img.convert("RGBA").resize(size, Image.Resampling.NEAREST)
    return np.asarray(resized, dtype=np.uint8)


def carve_voxels_from_views(
    *,
    top: Image.Image,
    side: Image.Image | None = None,
    front: Image.Image | None = None,
    back: Image.Image | None = None,
    voxel_size: tuple[int, int, int] | None = None,
    round_hull: bool = False,
    shade_normals: bool = False,
) -> tuple[np.ndarray, int, int, int]:
    """Carve a `(H, D, W, 4)` RGBA voxel volume from orthographic views."""
    top_trim = _trim_alpha_bbox(top)
    front_trim = _trim_alpha_bbox(front) if front is not None else None
    back_trim = _trim_alpha_bbox(back) if back is not None else None
    side_trim = _trim_alpha_bbox(side) if side is not None else None

    if voxel_size is not None:
        w, d, h = voxel_size
    else:
        w = top_trim.width
        d = top_trim.height
        candidates = [v.height for v in (front_trim, back_trim, side_trim) if v is not None]
        h = max(candidates) if candidates else max(4, min(w, d))

    top_arr = _resize_view(top_trim, (w, d))  # (D, W, 4)
    top_mask = top_arr[:, :, 3] > 127

    if front_trim is not None:
        front_arr = _resize_view(front_trim, (w, h))[::-1, :, :]  # z=0 at bottom
        front_mask = front_arr[:, :, 3] > 127
    else:
        front_arr = np.broadcast_to(top_arr[d - 1 : d, :, :], (h, w, 4)).copy()
        front_mask = np.broadcast_to(top_mask.any(axis=0, keepdims=True), (h, w)).copy()

    if back_trim is not None:
        # Back view looks along -Y, so X is mirrored left-to-right relative to front
        back_arr = _resize_view(back_trim, (w, h))[::-1, ::-1, :]
        back_mask = back_arr[:, :, 3] > 127
    else:
        back_arr = front_arr.copy()
        back_mask = front_mask.copy()

    if side_trim is not None:
        side_arr = _resize_view(side_trim, (d, h))[::-1, :, :]  # (H, D, 4)
        side_mask = side_arr[:, :, 3] > 127
    else:
        side_arr = np.broadcast_to(top_arr[:, w - 1 : w, :].transpose(1, 0, 2), (h, d, 4)).copy()
        side_mask = np.broadcast_to(top_mask.any(axis=1, keepdims=True).T, (h, d)).copy()

    # Visual hull: solid iff inside all available orthographic silhouettes
    occ = (
        top_mask[None, :, :]
        & front_mask[:, None, :]
        & back_mask[:, None, :]
        & side_mask[:, :, None]
    )

    if round_hull:
        rounded = np.zeros_like(occ)
        for z in range(h):
            ys, xs = np.where(occ[z])
            if len(xs) == 0:
                continue
            x0, x1 = int(xs.min()), int(xs.max())
            y0, y1 = int(ys.min()), int(ys.max())
            rx = max(1.0, (x1 - x0) * 0.5)
            ry = max(1.0, (y1 - y0) * 0.5)
            if rx <= 1.5 or ry <= 1.5:
                rounded[z] = occ[z]
                continue
            cx = (x0 + x1) * 0.5
            cy = (y0 + y1) * 0.5
            yy, xx = np.ogrid[:d, :w]
            elliptical = (((xx - cx) / (rx + 0.35)) ** 2 + ((yy - cy) / (ry + 0.35)) ** 2) <= 1.0
            rounded[z] = occ[z] & elliptical
        occ = rounded

    vol = np.zeros((h, d, w, 4), dtype=np.uint8)
    solid_z, solid_y, solid_x = np.where(occ)
    if len(solid_z) == 0:
        return vol, w, d, h

    # Project exterior colors cleanly onto each carved voxel
    rgb = np.zeros((len(solid_z), 3), dtype=np.float32)
    weights = np.zeros(len(solid_z), dtype=np.float32)

    is_top_exposed = np.zeros(len(solid_z), dtype=bool)
    for idx, (z, y, x) in enumerate(zip(solid_z, solid_y, solid_x)):
        if z == h - 1 or not occ[z + 1, y, x]:
            is_top_exposed[idx] = True

    def accumulate(src_rgb: np.ndarray, src_alpha: np.ndarray, w_arr: np.ndarray) -> None:
        nonlocal rgb, weights
        valid = (src_alpha > 127) & (w_arr > 0)
        rgb[valid] += src_rgb[valid].astype(np.float32) * w_arr[valid, None]
        weights[valid] += w_arr[valid]

    top_w = np.where(is_top_exposed, 3.0, 0.35).astype(np.float32)
    accumulate(top_arr[solid_y, solid_x, :3], top_arr[solid_y, solid_x, 3], top_w)

    front_w = (solid_y.astype(np.float32) / max(1, d - 1)) * 1.5
    accumulate(front_arr[solid_z, solid_x, :3], front_arr[solid_z, solid_x, 3], front_w)

    back_w = (1.0 - solid_y.astype(np.float32) / max(1, d - 1)) * 1.5
    accumulate(back_arr[solid_z, solid_x, :3], back_arr[solid_z, solid_x, 3], back_w)

    side_w = (solid_x.astype(np.float32) / max(1, w - 1)) * 1.5
    accumulate(side_arr[solid_z, solid_y, :3], side_arr[solid_z, solid_y, 3], side_w)

    weights = np.maximum(weights, 1e-4)
    final_rgb = np.clip(rgb / weights[:, None], 0, 255)

    if shade_normals:
        padded = np.pad(occ.astype(np.float32), 1, mode="constant", constant_values=0.0)
        nx = padded[solid_z + 1, solid_y + 1, solid_x] - padded[solid_z + 1, solid_y + 1, solid_x + 2]
        ny = padded[solid_z + 1, solid_y, solid_x + 1] - padded[solid_z + 1, solid_y + 2, solid_x + 1]
        nz = padded[solid_z, solid_y + 1, solid_x + 1] - padded[solid_z + 2, solid_y + 1, solid_x + 1]
        norm = np.sqrt(nx * nx + ny * ny + nz * nz) + 1e-5
        nx, ny, nz = nx / norm, ny / norm, nz / norm
        # Atlas-Plate upper-left/top directional sun
        sun = (-0.42, -0.32, 0.85)
        dot = nx * sun[0] + ny * sun[1] + nz * sun[2]
        shade = 0.84 + 0.24 * np.clip(dot, -0.6, 1.0)
        final_rgb = np.clip(final_rgb * shade[:, None], 0, 255)

    vol[solid_z, solid_y, solid_x, :3] = final_rgb.astype(np.uint8)
    vol[solid_z, solid_y, solid_x, 3] = 255
    return vol, w, d, h


def volume_to_slice_strip(vol: np.ndarray) -> Image.Image:
    """Pack `(H, D, W, 4)` voxel volume into horizontal slice strip `(W * H, D)`."""
    h, d, w, _ = vol.shape
    strip = Image.new("RGBA", (w * h, d), (0, 0, 0, 0))
    for z in range(h):
        slice_img = Image.fromarray(vol[z], mode="RGBA")
        strip.paste(slice_img, (z * w, 0))
    return strip


def _apply_ink_outline(frame: Image.Image, ink_rgba: tuple[int, int, int, int] = ATLAS_INK_RGBA) -> Image.Image:
    arr = np.asarray(frame.convert("RGBA"), dtype=np.uint8).copy()
    alpha = arr[:, :, 3] > 20
    if not alpha.any():
        return frame
    h, w = alpha.shape
    padded = np.pad(alpha, 1, mode="constant", constant_values=False)
    neighbor = (
        padded[0:h, 1 : w + 1]
        | padded[2 : h + 2, 1 : w + 1]
        | padded[1 : h + 1, 0:w]
        | padded[1 : h + 1, 2 : w + 2]
    )
    edge = (~alpha) & neighbor
    arr[edge] = ink_rgba
    return Image.fromarray(arr, mode="RGBA")


def render_turntable_from_slices(
    strip: Image.Image,
    *,
    slice_count: int,
    slice_width: int | None = None,
    slice_height: int | None = None,
    angles: int = 16,
    squash: float = DEFAULT_SQUASH,
    slice_spacing: float = 1.0,
    outline: bool = False,
) -> tuple[Image.Image, dict[str, float | int]]:
    """Render a horizontal turntable sprite strip from a horizontal voxel slice strip."""
    rgba_strip = strip.convert("RGBA")
    sw = slice_width or (rgba_strip.width // max(1, slice_count))
    sh = slice_height or rgba_strip.height
    diag = math.ceil(math.hypot(sw, sh))
    cell_w = diag + 4
    base_center_y = math.ceil(diag * squash * 0.5) + 2
    cell_h = int(math.ceil(diag * squash + max(0, slice_count - 1) * slice_spacing)) + 4
    anchor_y = (cell_h - base_center_y) / float(cell_h)

    slices = [
        rgba_strip.crop((idx * sw, 0, (idx + 1) * sw, sh))
        for idx in range(slice_count)
    ]

    turntable = Image.new("RGBA", (cell_w * angles, cell_h), (0, 0, 0, 0))
    squashed_h = max(1, int(round(diag * squash)))

    for bucket in range(angles):
        theta = 2.0 * math.pi * bucket / angles
        frame = Image.new("RGBA", (cell_w, cell_h), (0, 0, 0, 0))
        # Clockwise screen rotation for +theta matches CoreGraphics -theta Y-up
        deg = -math.degrees(theta)
        for z, sl in enumerate(slices):
            padded = Image.new("RGBA", (diag, diag), (0, 0, 0, 0))
            padded.paste(sl, ((diag - sw) // 2, (diag - sh) // 2))
            rotated = padded.rotate(deg, resample=Image.Resampling.NEAREST, expand=False)
            squashed = rotated.resize((diag, squashed_h), resample=Image.Resampling.NEAREST)
            paste_x = (cell_w - diag) // 2
            paste_y = int(round((cell_h - base_center_y) - z * slice_spacing - squashed_h * 0.5))
            frame.alpha_composite(squashed, (paste_x, paste_y))
        if outline:
            frame = _apply_ink_outline(frame)
        turntable.paste(frame, (bucket * cell_w, 0))

    meta: dict[str, float | int] = {
        "angles": angles,
        "cols": angles,
        "rows": 1,
        "cellWidth": cell_w,
        "cellHeight": cell_h,
        "pixelWidth": turntable.width,
        "pixelHeight": turntable.height,
        "anchorX": 0.5,
        "anchorY": round(anchor_y, 6),
        "squash": round(squash, 6),
    }
    return turntable, meta


def parse_voxel_size(raw: str | None) -> tuple[int, int, int] | None:
    if not raw:
        return None
    parts = raw.lower().split("x")
    if len(parts) != 3:
        raise ValueError(f"--voxel-size must be WxDxH, got {raw!r}")
    return (int(parts[0]), int(parts[1]), int(parts[2]))


def main() -> int:
    parser = argparse.ArgumentParser(description="Carve 4-view voxel stacks and bake Atlas-Plate turntables.")
    parser.add_argument("--top", type=Path, help="Transparent RGBA TOP orthographic view")
    parser.add_argument("--side", type=Path, help="Transparent RGBA SIDE orthographic view")
    parser.add_argument("--front", type=Path, help="Transparent RGBA FRONT orthographic view")
    parser.add_argument("--back", type=Path, help="Transparent RGBA BACK orthographic view")
    parser.add_argument("--slices", type=Path, help="Existing horizontal slice strip PNG")
    parser.add_argument("--slice-count", type=int, help="Slice count when reading --slices")
    parser.add_argument("--slice-width", type=int, help="Per-slice width when reading --slices")
    parser.add_argument("--slices-out", type=Path, help="Optional path to save carved slice strip PNG")
    parser.add_argument("--output", "--turntable-out", dest="output", type=Path, required=True, help="Output turntable (or slice strip with --slices-only)")
    parser.add_argument("--slices-only", action="store_true", help="Write slice strip directly to --output instead of turntable")
    parser.add_argument("--voxel-size", help="Explicit WxDxH voxel dimensions")
    parser.add_argument("--round", dest="round_hull", action="store_true", help="Apply rounded hull carving mask")
    parser.add_argument("--normals", action="store_true", help="Apply directional Atlas-Plate normal shading")
    parser.add_argument("--outline", action="store_true", help="Apply 1px sumi ink outline to turntable views")
    parser.add_argument("--squash", type=float, default=DEFAULT_SQUASH, help="Vertical pitch squash (default 3.4/5.5)")
    parser.add_argument("--angles", type=int, default=16, help="Number of turntable views (default 16)")
    parser.add_argument("--slice-spacing", type=float, default=1.0, help="Vertical step in pixels per slice")
    parser.add_argument("--emissive", type=Path, help="Optional emissive slice strip or TOP mask to bake alongside")
    parser.add_argument("--emissive-out", type=Path, help="Output path for baked emissive turntable")
    args = parser.parse_args()

    if args.slices is not None:
        strip = Image.open(args.slices).convert("RGBA")
        slice_width = args.slice_width or strip.height
        slice_count = args.slice_count or max(1, strip.width // max(1, slice_width))
    else:
        if args.top is None:
            parser.error("Provide either --slices or --top (with optional --side/--front/--back).")
        vol, w, d, h = carve_voxels_from_views(
            top=Image.open(args.top),
            side=Image.open(args.side) if args.side else None,
            front=Image.open(args.front) if args.front else None,
            back=Image.open(args.back) if args.back else None,
            voxel_size=parse_voxel_size(args.voxel_size),
            round_hull=args.round_hull,
            shade_normals=args.normals,
        )
        strip = volume_to_slice_strip(vol)
        slice_count = h
        slice_width = w

    if args.slices_out:
        args.slices_out.parent.mkdir(parents=True, exist_ok=True)
        strip.save(args.slices_out)

    args.output.parent.mkdir(parents=True, exist_ok=True)
    if args.slices_only:
        strip.save(args.output)
        print(f"wrote slice strip {args.output} ({slice_count} slices, {slice_width}x{strip.height})")
        return 0

    turntable, meta = render_turntable_from_slices(
        strip,
        slice_count=slice_count,
        slice_width=slice_width,
        slice_height=strip.height,
        angles=args.angles,
        squash=args.squash,
        slice_spacing=args.slice_spacing,
        outline=args.outline,
    )
    turntable.save(args.output)
    print(f"wrote turntable {args.output}: {meta}")

    if args.emissive and args.emissive_out:
        emissive_strip = Image.open(args.emissive).convert("RGBA")
        emissive_tt, _ = render_turntable_from_slices(
            emissive_strip,
            slice_count=slice_count,
            slice_width=slice_width,
            slice_height=emissive_strip.height,
            angles=args.angles,
            squash=args.squash,
            slice_spacing=args.slice_spacing,
            outline=False,
        )
        args.emissive_out.parent.mkdir(parents=True, exist_ok=True)
        emissive_tt.save(args.emissive_out)
        print(f"wrote emissive turntable {args.emissive_out}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
