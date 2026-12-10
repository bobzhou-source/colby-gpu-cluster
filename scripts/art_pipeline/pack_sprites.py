#!/usr/bin/env python3
"""Validate, normalize, and pack RGBA sprites into ColbyGPUCluster's manifest."""

from __future__ import annotations

import argparse
import json
import shutil
import sys
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

PIPELINE_DIR = Path(__file__).resolve().parent
if str(PIPELINE_DIR) not in sys.path:
    sys.path.insert(0, str(PIPELINE_DIR))

import sprite_stack  # noqa: E402

REPO_ROOT = PIPELINE_DIR.parent.parent
DEFAULT_SPRITE_ROOT = REPO_ROOT / "Sources" / "ColbyGPUCluster" / "Resources" / "Sprites"


def validate_rgba_transparency(
    img: Image.Image,
    *,
    label: str,
    allow_opaque_border: bool = False,
    is_slice_strip: bool = False,
) -> Image.Image:
    """Verify the PNG carries a real alpha channel with transparent background."""
    if "A" not in img.getbands():
        raise ValueError(f"{label}: image has no alpha channel (mode={img.mode}); RGBA transparency is required.")
    rgba = img.convert("RGBA")
    arr = np.asarray(rgba, dtype=np.uint8)
    alpha = arr[:, :, 3]
    if int(alpha.max()) == 0:
        raise ValueError(f"{label}: image is completely transparent.")

    if not allow_opaque_border:
        if is_slice_strip:
            if int(alpha.min()) > 16:
                raise ValueError(
                    f"{label}: no transparent background pixels found in slice strip; suspected un-keyed background."
                )
        else:
            h, w = alpha.shape
            corners = [int(alpha[0, 0]), int(alpha[0, w - 1]), int(alpha[h - 1, 0]), int(alpha[h - 1, w - 1])]
            if any(c > 16 for c in corners):
                raise ValueError(
                    f"{label}: opaque corner pixels detected ({corners}); suspected un-keyed background box."
                )
            border = np.concatenate([alpha[0, :], alpha[-1, :], alpha[:, 0], alpha[:, -1]])
            transparent_frac = float((border <= 16).sum()) / float(len(border))
            if transparent_frac < 0.70:
                raise ValueError(
                    f"{label}: only {transparent_frac:.0%} of border pixels are transparent; suspected background box."
                )
    return rgba


def compute_bottom_center_anchor(rgba: Image.Image) -> tuple[float, float]:
    """Return normalized `(anchorX, anchorY)` at the bottom-center of visible pixels."""
    bbox = rgba.getbbox()
    if bbox is None:
        return 0.5, 1.0
    x0, y0, x1, y1 = bbox
    ax = ((x0 + x1) * 0.5) / float(rgba.width)
    ay = float(y1) / float(rgba.height)
    return round(min(1.0, max(0.0, ax)), 6), round(min(1.0, max(0.0, ay)), 6)


def trim_box_for_transparent(rgba: Image.Image, pad: int = 2) -> tuple[int, int, int, int] | None:
    bbox = rgba.getbbox()
    if bbox is None:
        return None
    x0 = max(0, bbox[0] - pad)
    y0 = max(0, bbox[1] - pad)
    x1 = min(rgba.width, bbox[2] + pad)
    y1 = min(rgba.height, bbox[3] + pad)
    return (x0, y0, x1, y1)


def trim_transparent(rgba: Image.Image, pad: int = 2) -> Image.Image:
    box = trim_box_for_transparent(rgba, pad=pad)
    return rgba if box is None else rgba.crop(box)


def normalize_sheet(
    rgba: Image.Image,
    *,
    cols: int,
    rows: int,
    pad_cells: bool,
) -> tuple[Image.Image, int, int]:
    """Validate grid alignment or trim/pad cells into uniform dimensions."""
    if not pad_cells:
        if rgba.width % cols != 0 or rgba.height % rows != 0:
            raise ValueError(
                f"Sprite sheet size {rgba.width}x{rgba.height} is not divisible by {cols}x{rows} (pass --pad-cells to normalize)."
            )
        return rgba, rgba.width // cols, rgba.height // rows

    raw_cw = max(1, rgba.width // cols)
    raw_ch = max(1, rgba.height // rows)
    cells: list[Image.Image] = []
    max_w, max_h = 1, 1
    for r in range(rows):
        for c in range(cols):
            cell = rgba.crop((c * raw_cw, r * raw_ch, (c + 1) * raw_cw, (r + 1) * raw_ch))
            trimmed = trim_transparent(cell, pad=1)
            max_w = max(max_w, trimmed.width)
            max_h = max(max_h, trimmed.height)
            cells.append(trimmed)

    out = Image.new("RGBA", (max_w * cols, max_h * rows), (0, 0, 0, 0))
    for idx, cell in enumerate(cells):
        r, c = divmod(idx, cols)
        ox = c * max_w + (max_w - cell.width) // 2
        oy = r * max_h + (max_h - cell.height)
        out.paste(cell, (ox, oy))
    return out, max_w, max_h


def load_manifest(manifest_path: Path) -> dict[str, Any]:
    if manifest_path.is_file():
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
        if isinstance(data, dict) and isinstance(data.get("sprites"), dict):
            data.setdefault("schemaVersion", 1)
            return data
    return {"schemaVersion": 1, "sprites": {}}


def save_manifest(manifest_path: Path, data: dict[str, Any]) -> None:
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    ordered = {
        "schemaVersion": int(data.get("schemaVersion", 1)),
        "sprites": {k: data["sprites"][k] for k in sorted(data["sprites"].keys())},
    }
    tmp = manifest_path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(ordered, indent=2) + "\n", encoding="utf-8")
    tmp.replace(manifest_path)


def pack_sprite(args: argparse.Namespace) -> dict[str, Any]:
    sprite_root = Path(args.sprite_root).resolve()
    manifest_path = Path(args.manifest).resolve() if args.manifest else (sprite_root / "manifest.json")
    subdir = args.subdir.strip("/") if args.subdir else args.kind + "s"
    filename = args.filename or f"{args.id.replace('.', '_')}.png"
    rel_file = f"{subdir}/{filename}" if subdir else filename
    dest_path = sprite_root / rel_file
    dest_path.parent.mkdir(parents=True, exist_ok=True)

    entry: dict[str, Any] = {
        "kind": args.kind,
        "file": rel_file,
    }

    clay_entry: dict[str, Any] | None = None
    if args.clay_manifest:
        clay_data = json.loads(Path(args.clay_manifest).read_text(encoding="utf-8"))
        clay_key = args.clay_key or args.id
        clay_entry = clay_data.get("assets", {}).get(clay_key)

    source_img = Image.open(args.input)
    is_slice_strip = args.kind == "stack" or (args.kind == "turntable" and args.from_slices)
    rgba = validate_rgba_transparency(
        source_img,
        label=str(args.input),
        allow_opaque_border=args.allow_opaque_border,
        is_slice_strip=is_slice_strip,
    )

    trim_crop_box: tuple[int, int, int, int] | None = None
    untrimmed_size = rgba.size
    if args.kind == "static":
        if args.trim and clay_entry is None:
            trim_crop_box = trim_box_for_transparent(rgba, pad=2)
            if trim_crop_box is not None:
                rgba = rgba.crop(trim_crop_box)
        rgba.save(dest_path)
        ax, ay = compute_bottom_center_anchor(rgba)
        if clay_entry is not None:
            ax = float(clay_entry["anchorX"])
            ay = float(clay_entry["anchorY"])
        entry["pixelWidth"] = rgba.width
        entry["pixelHeight"] = rgba.height
        entry["anchorX"] = args.anchor_x if args.anchor_x is not None else ax
        entry["anchorY"] = args.anchor_y if args.anchor_y is not None else ay

    elif args.kind == "sheet":
        cols = args.cols
        rows = args.rows
        normalized, cell_w, cell_h = normalize_sheet(rgba, cols=cols, rows=rows, pad_cells=args.pad_cells)
        normalized.save(dest_path)
        first_cell = normalized.crop((0, 0, cell_w, cell_h))
        ax, ay = compute_bottom_center_anchor(first_cell)
        entry["cols"] = cols
        entry["rows"] = rows
        entry["frameCount"] = args.frame_count or (cols * rows)
        entry["fps"] = args.fps
        entry["pixelWidth"] = cell_w
        entry["pixelHeight"] = cell_h
        entry["anchorX"] = args.anchor_x if args.anchor_x is not None else ax
        entry["anchorY"] = args.anchor_y if args.anchor_y is not None else ay
        entry["supportsHorizontalFlip"] = not args.no_flip_x

    elif args.kind == "turntable":
        if args.from_slices:
            slice_w = args.slice_width or rgba.height
            slice_count = args.slice_count or max(1, rgba.width // max(1, slice_w))
            turntable, tt_meta = sprite_stack.render_turntable_from_slices(
                rgba,
                slice_count=slice_count,
                slice_width=slice_w,
                slice_height=rgba.height,
                angles=args.angles,
                squash=args.squash,
                slice_spacing=args.slice_spacing,
                outline=args.outline,
            )
            turntable.save(dest_path)
            entry.update({
                "angles": tt_meta["angles"],
                "cols": tt_meta["cols"],
                "rows": tt_meta["rows"],
                "pixelWidth": tt_meta["cellWidth"],
                "pixelHeight": tt_meta["cellHeight"],
                "squash": tt_meta["squash"],
                "anchorX": args.anchor_x if args.anchor_x is not None else tt_meta["anchorX"],
                "anchorY": args.anchor_y if args.anchor_y is not None else tt_meta["anchorY"],
            })
        else:
            angles = args.angles
            cols = args.cols or angles
            rows = args.rows or max(1, (angles + cols - 1) // cols)
            normalized, cell_w, cell_h = normalize_sheet(rgba, cols=cols, rows=rows, pad_cells=args.pad_cells)
            normalized.save(dest_path)
            first_cell = normalized.crop((0, 0, cell_w, cell_h))
            ax, ay = compute_bottom_center_anchor(first_cell)
            entry.update({
                "angles": angles,
                "cols": cols,
                "rows": rows,
                "pixelWidth": cell_w,
                "pixelHeight": cell_h,
                "squash": round(args.squash, 6),
                "anchorX": args.anchor_x if args.anchor_x is not None else ax,
                "anchorY": args.anchor_y if args.anchor_y is not None else ay,
            })

    elif args.kind == "stack":
        slice_w = args.slice_width or rgba.height
        slice_count = args.slice_count or max(1, rgba.width // max(1, slice_w))
        if rgba.width != slice_count * slice_w:
            raise ValueError(
                f"Stack strip width {rgba.width} != slice_count({slice_count}) * slice_width({slice_w})."
            )
        rgba.save(dest_path)
        entry.update({
            "sliceCount": slice_count,
            "sliceWidth": slice_w,
            "sliceHeight": rgba.height,
            "sliceSpacing": args.slice_spacing,
            "squash": round(args.squash, 6),
            "angles": args.angles,
            "anchorX": args.anchor_x if args.anchor_x is not None else 0.5,
        })
        if args.anchor_y is not None:
            entry["anchorY"] = args.anchor_y

    if args.world_width is not None:
        entry["worldWidth"] = args.world_width
    elif clay_entry is not None:
        entry["worldWidth"] = round(float(clay_entry["worldWidth"]) + float(clay_entry["worldDepth"]), 4)
        entry["footprintWidth"] = round(float(clay_entry["worldWidth"]) + float(clay_entry["worldDepth"]), 4)
    if args.world_height is not None:
        entry["worldHeight"] = args.world_height
    if args.footprint_width is not None:
        entry["footprintWidth"] = args.footprint_width

    if args.emissive:
        em_img = Image.open(args.emissive)
        em_rgba = validate_rgba_transparency(
            em_img,
            label=str(args.emissive),
            allow_opaque_border=True,
        )
        em_rel = rel_file.replace(".png", "_emissive.png")
        em_dest = sprite_root / em_rel
        if args.kind == "turntable" and args.from_slices:
            slice_w = args.slice_width or em_rgba.height
            slice_count = args.slice_count or max(1, em_rgba.width // max(1, slice_w))
            em_tt, _ = sprite_stack.render_turntable_from_slices(
                em_rgba,
                slice_count=slice_count,
                slice_width=slice_w,
                slice_height=em_rgba.height,
                angles=args.angles,
                squash=args.squash,
                slice_spacing=args.slice_spacing,
                outline=False,
            )
            em_tt.save(em_dest)
        elif trim_crop_box is not None:
            if em_rgba.size != untrimmed_size:
                raise ValueError(
                    f"{args.emissive}: emissive dimensions {em_rgba.size} do not match untrimmed base dimensions {untrimmed_size} under --trim."
                )
            em_rgba.crop(trim_crop_box).save(em_dest)
        else:
            shutil.copy2(args.emissive, em_dest) if em_img.mode == "RGBA" else em_rgba.save(em_dest)
        entry["emissiveFile"] = em_rel

    manifest = load_manifest(manifest_path)
    manifest["sprites"][args.id] = entry
    save_manifest(manifest_path, manifest)
    return entry


def main() -> int:
    parser = argparse.ArgumentParser(description="Validate & pack RGBA sprites into ColbyGPUCluster manifest.json.")
    parser.add_argument("--id", required=True, help="Sprite key (e.g. building.metropolis.v0.allocated)")
    parser.add_argument("--kind", required=True, choices=["static", "sheet", "turntable", "stack"])
    parser.add_argument("--input", type=Path, required=True, help="Input RGBA PNG path")
    parser.add_argument("--emissive", type=Path, help="Optional emissive overlay RGBA PNG")
    parser.add_argument("--sprite-root", type=Path, default=DEFAULT_SPRITE_ROOT, help="Sprite directory root")
    parser.add_argument("--manifest", type=Path, help="Manifest JSON path (default <sprite-root>/manifest.json)")
    parser.add_argument("--subdir", default="", help="Subdirectory inside sprite-root")
    parser.add_argument("--filename", help="Output filename override")
    parser.add_argument("--world-width", type=float)
    parser.add_argument("--world-height", type=float)
    parser.add_argument("--footprint-width", type=float)
    parser.add_argument("--anchor-x", type=float)
    parser.add_argument("--anchor-y", type=float)
    parser.add_argument("--clay-manifest", type=Path, help="Optional clay-manifest.json for anchor & footprint metadata")
    parser.add_argument("--clay-key", help="Key inside clay-manifest.json if different from --id")
    parser.add_argument("--trim", action="store_true", help="Trim excess transparent padding on static sprites")
    parser.add_argument("--allow-opaque-border", action="store_true", help="Skip transparent border heuristic")
    # Sheet
    parser.add_argument("--cols", type=int, default=1)
    parser.add_argument("--rows", type=int, default=1)
    parser.add_argument("--frame-count", type=int)
    parser.add_argument("--fps", type=float, default=8.0)
    parser.add_argument("--pad-cells", action="store_true", help="Normalize non-uniform sheet cells")
    parser.add_argument("--no-flip-x", action="store_true")
    # Turntable / Stack
    parser.add_argument("--from-slices", action="store_true", help="Bake turntable from a horizontal slice strip")
    parser.add_argument("--angles", type=int, default=16)
    parser.add_argument("--slice-count", type=int)
    parser.add_argument("--slice-width", type=int)
    parser.add_argument("--slice-spacing", type=float, default=1.0)
    parser.add_argument("--squash", type=float, default=sprite_stack.DEFAULT_SQUASH)
    parser.add_argument("--outline", action="store_true", help="Add 1px sumi ink outline to baked turntable")

    args = parser.parse_args()
    entry = pack_sprite(args)
    print(json.dumps({args.id: entry}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
