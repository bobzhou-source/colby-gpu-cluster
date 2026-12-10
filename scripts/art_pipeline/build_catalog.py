#!/usr/bin/env python3
"""Pack all verified Nano Banana 3 Unified Hi-Bit Pixel Art assets and 3D sprite stacks
into Sources/ColbyGPUCluster/Resources/Sprites/ + manifest.json."""

from __future__ import annotations

import argparse
import json
import math
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image

SQUASH = 3.4 / 5.5  # Exact IsoProjection.fy / IsoProjection.s


def clean_alpha(img: Image.Image, thresh: int = 10) -> Image.Image:
    rgba = img.convert("RGBA")
    arr = np.array(rgba, dtype=np.uint8)
    arr[arr[:, :, 3] < thresh] = 0
    return Image.fromarray(arr, "RGBA")


def crop_tight(img: Image.Image, pad: int = 2) -> tuple[Image.Image, tuple[int, int, int, int]]:
    arr = np.array(img)
    ys, xs = np.where(arr[:, :, 3] > 10)
    if len(xs) == 0:
        return img, (0, 0, img.width, img.height)
    x0 = max(0, int(xs.min()) - pad)
    y0 = max(0, int(ys.min()) - pad)
    x1 = min(img.width, int(xs.max()) + 1 + pad)
    y1 = min(img.height, int(ys.max()) + 1 + pad)
    return img.crop((x0, y0, x1, y1)), (x0, y0, x1, y1)


def downscale_crisp(img: Image.Image, max_dim: int) -> Image.Image:
    w, h = img.size
    if max(w, h) <= max_dim:
        return img
    scale = max_dim / max(w, h)
    nw = max(1, int(round(w * scale)))
    nh = max(1, int(round(h * scale)))
    return img.resize((nw, nh), Image.Resampling.NEAREST)


def extract_amber_emissive(img: Image.Image) -> Image.Image | None:
    """Extract strictly saturated warm amber/orange glowing pixels (excludes pale limestone)."""
    arr = np.array(img.convert("RGBA"), dtype=np.float32)
    r, g, b, a = arr[:, :, 0], arr[:, :, 1], arr[:, :, 2], arr[:, :, 3]
    sat = (r - b) / np.maximum(r, 1.0)
    warm_glow = (a > 60) & (r > 210) & (g > 140) & (b < 135) & ((r - b) > 105) & (sat > 0.48) & (r >= g)
    bright_core = (a > 60) & (r > 240) & (g > 195) & (b < 135) & ((r - b) > 110)
    mask = warm_glow | bright_core
    if int(mask.sum()) < 8:
        return None
    out = np.zeros_like(arr, dtype=np.uint8)
    out[mask, 0] = np.clip(arr[mask, 0], 0, 255).astype(np.uint8)
    out[mask, 1] = np.clip(arr[mask, 1], 0, 255).astype(np.uint8)
    out[mask, 2] = np.clip(arr[mask, 2], 0, 255).astype(np.uint8)
    out[mask, 3] = np.clip(arr[mask, 3], 0, 255).astype(np.uint8)
    return Image.fromarray(out, "RGBA")


def extract_diff_emissive(idle_img: Image.Image, active_img: Image.Image) -> Image.Image | None:
    """Extract pixels that lit up warmly between paired idle and active silhouettes."""
    if idle_img.size != active_img.size:
        active_img = active_img.resize(idle_img.size, Image.Resampling.NEAREST)
    a0 = np.array(idle_img.convert("RGBA"), dtype=np.float32)
    a1 = np.array(active_img.convert("RGBA"), dtype=np.float32)
    lum0 = 0.299 * a0[:, :, 0] + 0.587 * a0[:, :, 1] + 0.114 * a0[:, :, 2]
    lum1 = 0.299 * a1[:, :, 0] + 0.587 * a1[:, :, 1] + 0.114 * a1[:, :, 2]
    r1, g1, b1, al1 = a1[:, :, 0], a1[:, :, 1], a1[:, :, 2], a1[:, :, 3]
    lit_up = (
        (al1 > 40)
        & ((lum1 - lum0 > 22) | ((r1 - b1) - (a0[:, :, 0] - a0[:, :, 2]) > 45))
        & (r1 > 165)
        & (g1 > 110)
    )
    if int(lit_up.sum()) < 10:
        return extract_amber_emissive(active_img)
    out = np.zeros_like(a1, dtype=np.uint8)
    out[lit_up] = np.clip(a1[lit_up], 0, 255).astype(np.uint8)
    return Image.fromarray(out, "RGBA")


def make_drained_variant(idle_img: Image.Image) -> Image.Image:
    arr = np.array(idle_img.convert("RGBA"), dtype=np.float32)
    lum = 0.299 * arr[:, :, 0] + 0.587 * arr[:, :, 1] + 0.114 * arr[:, :, 2]
    for c, target in enumerate([150.0, 144.0, 176.0]):
        desat = arr[:, :, c] * 0.55 + lum * 0.45
        arr[:, :, c] = np.clip(desat * 0.80 + target * 0.20, 0, 255)
    return Image.fromarray(arr.astype(np.uint8), "RGBA")


def split_grid(path: Path, cols: int, rows: int) -> list[Image.Image]:
    img = clean_alpha(Image.open(path))
    cw, ch = img.width // cols, img.height // rows
    cells = []
    for r in range(rows):
        for c in range(cols):
            cells.append(img.crop((c * cw, r * ch, (c + 1) * cw, (r + 1) * ch)))
    return cells


def normalize_sheet(cells: list[Image.Image], cell_max: int, cols: int, rows: int) -> tuple[Image.Image, int, int]:
    trimmed = [crop_tight(c, pad=2)[0] for c in cells]
    max_w = max(im.width for im in trimmed)
    max_h = max(im.height for im in trimmed)
    scale = min(1.0, cell_max / max(max_w, max_h))
    cw = max(16, int(round(max_w * scale)))
    ch = max(16, int(round(max_h * scale)))
    sheet = Image.new("RGBA", (cw * cols, ch * rows), (0, 0, 0, 0))
    for idx, im in enumerate(trimmed):
        nw = max(1, int(round(im.width * scale)))
        nh = max(1, int(round(im.height * scale)))
        resized = im.resize((nw, nh), Image.Resampling.NEAREST)
        col = idx % cols
        row = idx // cols
        dx = col * cw + (cw - nw) // 2
        dy = row * ch + (ch - nh)
        sheet.paste(resized, (dx, dy), resized)
    return sheet, cw, ch


def bake_turntable_from_slices(slices_path: Path, n_slices: int, angles: int = 16, squash: float = SQUASH) -> tuple[Image.Image, int, int]:
    strip = clean_alpha(Image.open(slices_path))
    sw = strip.width // n_slices
    sh = strip.height
    layers = [strip.crop((i * sw, 0, (i + 1) * sw, sh)) for i in range(n_slices)]
    diag = int(math.ceil(math.hypot(sw, sh))) + 4
    out_w = diag
    base_cy = math.ceil(diag * squash * 0.5) + 2
    out_h = int(math.ceil(diag * squash + (n_slices - 1) * 1.0)) + 4
    sheet = Image.new("RGBA", (out_w * angles, out_h), (0, 0, 0, 0))
    for a_idx in range(angles):
        deg = -(a_idx * 360.0 / angles)
        frame = Image.new("RGBA", (out_w, out_h), (0, 0, 0, 0))
        for z, layer in enumerate(layers):
            rot = layer.rotate(deg, resample=Image.Resampling.NEAREST, expand=True)
            sq_h = max(1, int(round(rot.height * squash)))
            squashed = rot.resize((rot.width, sq_h), Image.Resampling.NEAREST)
            px = (out_w - squashed.width) // 2
            py = int(round((out_h - base_cy) - z - squashed.height / 2))
            frame.alpha_composite(squashed, (px, py))
        sheet.paste(frame, (a_idx * out_w, 0), frame)
    return sheet, out_w, out_h


def main() -> None:
    parser = argparse.ArgumentParser(description="Pack Hi-Bit Pixel Art sprites into Resources/Sprites.")
    repo_default = Path(__file__).resolve().parents[2]
    parser.add_argument("--source-dir", type=Path, required=True, help="Directory holding generated NB3 PNG sheets")
    parser.add_argument("--out-dir", type=Path, default=repo_default / "Sources/ColbyGPUCluster/Resources/Sprites")
    parser.add_argument("--slicer", type=Path, default=repo_default / "scripts/art_pipeline/sprite_stack.py")
    parser.add_argument("--views-to-slices", type=Path, default=None, help="Optional views_to_slices.py path")
    parser.add_argument("--work-dir", type=Path, default=Path("/tmp/mleh-sprite-pack-work"))
    args = parser.parse_args()

    src_dir: Path = args.source_dir
    out_dir: Path = args.out_dir
    slicer_script: Path = args.views_to_slices or args.slicer
    use_vts = args.views_to_slices is not None

    out_dir.mkdir(parents=True, exist_ok=True)
    for p in out_dir.glob("*.png"):
        p.unlink()

    manifest: dict[str, dict] = {}

    def save_static(key: str, img: Image.Image, *, max_dim: int, world_width: float | None = None,
                    world_height: float | None = None, footprint_width: float | None = None,
                    anchor_x: float = 0.5, anchor_y: float = 0.88,
                    emissive: Image.Image | None = None) -> None:
        cleaned = clean_alpha(img)
        trimmed, crop_box = crop_tight(cleaned, pad=2)
        scaled = downscale_crisp(trimmed, max_dim)
        fname = f"{key.replace('.', '_')}.png"
        scaled.save(out_dir / fname)
        entry: dict = {
            "kind": "static",
            "file": fname,
            "pixelWidth": scaled.width,
            "pixelHeight": scaled.height,
            "anchorX": anchor_x,
            "anchorY": anchor_y,
        }
        if world_width is not None:
            entry["worldWidth"] = world_width
        if world_height is not None:
            entry["worldHeight"] = world_height
        if footprint_width is not None:
            entry["footprintWidth"] = footprint_width
        if emissive is not None:
            em_clean = clean_alpha(emissive)
            if em_clean.size != cleaned.size:
                raise ValueError(f"{key}: emissive size {em_clean.size} != base size {cleaned.size}")
            em_cropped = em_clean.crop(crop_box)
            em_scaled = em_cropped.resize(scaled.size, Image.Resampling.NEAREST)
            # Clip emissive mask strictly to non-transparent base pixels so zero glow leaks into alpha=0 air
            base_arr = np.array(scaled)
            em_arr = np.array(em_scaled)
            em_arr[base_arr[:, :, 3] <= 10] = 0
            if int((em_arr[:, :, 3] > 20).sum()) > 0:
                em_name = f"{key.replace('.', '_')}_emissive.png"
                Image.fromarray(em_arr, "RGBA").save(out_dir / em_name)
                entry["emissiveFile"] = em_name
        manifest[key] = entry

    def save_paired_building(base_key: str, sheet_path: Path, *, max_dim: int,
                             world_width: float, footprint_width: float, anchor_y: float = 0.85) -> None:
        left, right = split_grid(sheet_path, 2, 1)
        l_trim, _ = crop_tight(left, pad=2)
        r_trim, _ = crop_tight(right, pad=2)
        w = max(l_trim.width, r_trim.width)
        h = max(l_trim.height, r_trim.height)
        def fit_canvas(im: Image.Image) -> Image.Image:
            c = Image.new("RGBA", (w, h), (0, 0, 0, 0))
            c.paste(im, ((w - im.width) // 2, h - im.height), im)
            return c
        idle = fit_canvas(l_trim)
        active = fit_canvas(r_trim)
        emissive = extract_diff_emissive(idle, active)
        drained = make_drained_variant(idle)

        save_static(f"{base_key}.free", idle, max_dim=max_dim, world_width=world_width,
                    footprint_width=footprint_width, anchor_y=anchor_y)
        save_static(f"{base_key}.allocated", active, max_dim=max_dim, world_width=world_width,
                    footprint_width=footprint_width, anchor_y=anchor_y, emissive=emissive)
        save_static(f"{base_key}.drained", drained, max_dim=max_dim, world_width=world_width,
                    footprint_width=footprint_width, anchor_y=anchor_y)
        save_static(f"{base_key}.unknown", drained, max_dim=max_dim, world_width=world_width,
                    footprint_width=footprint_width, anchor_y=anchor_y)

    # 1. GPU District Buildings — matched variant parity + crisp courtyard breathing room
    save_paired_building("building.metropolis.v0", src_dir / "h200_observatory_tower_sheet_v2_1796877734505.png",
                         max_dim=320, world_width=10.6, footprint_width=11.0, anchor_y=0.85)
    save_paired_building("building.metropolis.v1", src_dir / "h200_indigo_compute_tower_v2_sheet_crisp_1796877867309.png",
                         max_dim=320, world_width=10.1, footprint_width=11.0, anchor_y=0.85)
    for st in ("free", "allocated", "drained", "unknown"):
        manifest[f"building.metropolis.{st}"] = dict(manifest[f"building.metropolis.v0.{st}"])

    save_paired_building("building.large.v0", src_dir / "rtx_pro_6000_engine_house_sheet_clean_1796877746918.png",
                         max_dim=300, world_width=10.0, footprint_width=10.5, anchor_y=0.85)
    save_paired_building("building.large.v1", src_dir / "rtx_pro_6000_brick_v2_spritesheet_1796877840616.png",
                         max_dim=300, world_width=9.6, footprint_width=10.5, anchor_y=0.85)
    for st in ("free", "allocated", "drained", "unknown"):
        manifest[f"building.large.{st}"] = dict(manifest[f"building.large.v0.{st}"])

    save_paired_building("building.mid.v0", src_dir / "ochre_market_hall_spritesheet_clean_1796877730701.png",
                         max_dim=280, world_width=9.1, footprint_width=9.5, anchor_y=0.85)
    save_paired_building("building.mid.v1", src_dir / "ochre_guild_hall_v2_spritesheet_clean_1796880907037.png",
                         max_dim=280, world_width=9.2, footprint_width=9.5, anchor_y=0.85)
    for st in ("free", "allocated", "drained", "unknown"):
        manifest[f"building.mid.{st}"] = dict(manifest[f"building.mid.v0.{st}"])
    save_paired_building("building.town", src_dir / "l4_celadon_tramstop_rowhouse_sheet_v2_1796877733693.png",
                         max_dim=250, world_width=8.1, footprint_width=8.5, anchor_y=0.85)
    save_paired_building("building.hamlet", src_dir / "mig_hamlet_cottage_spritesheet_v2_1796877726370.png",
                         max_dim=230, world_width=7.3, footprint_width=7.5, anchor_y=0.84)

    # 2. CPU Floating Sky Islands — HIGH-DETAIL fine 32-bit pixel clusters (640px native!)
    isl_asm, isl_wk = split_grid(src_dir / "sky_islands_spritesheet_1796880889404.png", 2, 1)
    isl_ood, isl_dbg = split_grid(src_dir / "sky_islands_sprite_sheet_1796880889072.png", 2, 1)
    for key, im, ay in [
        ("island.assembly", isl_asm, 0.46),
        ("island.workshop", isl_wk, 0.46),
        ("island.ood", isl_ood, 0.44),
        ("island.courtyard", isl_ood, 0.44),
        ("island.debug", isl_dbg, 0.44),
    ]:
        em = extract_amber_emissive(im)
        save_static(key, im, max_dim=640, world_width=27.5, footprint_width=38.0,
                    anchor_x=0.5, anchor_y=ay, emissive=em)

    # 3. Works Quarter Sky-Island Buildings — sit squarely inside each floating island plateau
    wk_asm, wk_wk, wk_ct, wk_silo = split_grid(src_dir / "cpu_works_buildings_sheet_v2_1796877736453.png", 2, 2)
    for key, im, ww, ay in [
        ("building.civic.assembly", wk_asm, 15.4, 0.80),
        ("building.civic.workshop", wk_wk, 14.8, 0.80),
        ("building.civic.courtyard", wk_ct, 14.2, 0.78),
        ("building.civic.silo", wk_silo, 2.8, 0.88),
    ]:
        em = extract_amber_emissive(im)
        save_static(key, im, max_dim=320, world_width=ww, anchor_x=0.5, anchor_y=ay, emissive=em)

    # 4. Graceful Horizontal Reactive Clouds (new 1x3 woodblock pixel sheet, clean sky proportions)
    c_calm, c_act, c_storm = split_grid(src_dir / "cloud_spritesheet_1x3_1796879724858.png", 3, 1)
    save_static("weather.cloud.calm", c_calm, max_dim=260, world_width=14.0, anchor_y=0.5)
    save_static("weather.cloud.active", c_act, max_dim=280, world_width=15.5, anchor_y=0.5)
    save_static("weather.cloud.storm", c_storm, max_dim=300, world_width=17.5, anchor_y=0.5,
                emissive=extract_amber_emissive(c_storm))

    # 5. Nature, Trees, Rocks & Campground
    t_pine, t_blossom, r_boulder, r_mtn = split_grid(src_dir / "isometric_nature_spritesheet_1796877599477.png", 2, 2)
    t_poplar, t_birch, t_oak, p_camp = split_grid(src_dir / "woodland_trees_campground_sheet_1796877597870.png", 2, 2)
    save_static("tree.pine", t_pine, max_dim=160, world_height=5.2, anchor_y=0.92)
    save_static("tree.blossom", t_blossom, max_dim=160, world_height=4.8, anchor_y=0.92)
    save_static("tree.poplar", t_poplar, max_dim=160, world_height=5.6, anchor_y=0.94)
    save_static("tree.birch", t_birch, max_dim=160, world_height=5.2, anchor_y=0.94)
    save_static("tree.oak", t_oak, max_dim=190, world_height=5.0, anchor_y=0.90)
    save_static("tree.lollipop", t_oak, max_dim=170, world_height=4.6, anchor_y=0.90)
    save_static("tree.giant", t_oak, max_dim=280, world_height=20.0, anchor_y=0.90)
    save_static("rock.boulder.0", r_boulder, max_dim=180, world_height=9.0, anchor_y=0.86)
    save_static("rock.mountain", r_mtn, max_dim=240, world_height=18.0, anchor_y=0.86)

    # 5b. Wave 5: Varied Horizon Mountains & Foothills (1x3 RGBA)
    m_twin, m_foot, m_crag = split_grid(src_dir / "atlas_horizon_mountains_sheet_1796930032602.png", 3, 1)
    save_static("rock.mountain.0", m_twin, max_dim=260, world_height=19.5, anchor_y=0.88)
    save_static("rock.mountain.1", m_foot, max_dim=240, world_height=14.5, anchor_y=0.88)
    save_static("rock.mountain.2", m_crag, max_dim=240, world_height=16.0, anchor_y=0.88)

    # 5c. Wave 5: Works Quarter Sky-Chasm Cloud-Sea Mist Banks (1x2 RGBA)
    mist_wide, mist_plume = split_grid(src_dir / "sky_chasm_cloud_banks_sheet_1796930034557.png", 2, 1)
    save_static("chasm.mist.0", mist_wide, max_dim=360, world_width=32.0, anchor_y=0.55)
    save_static("chasm.mist.1", mist_plume, max_dim=320, world_width=24.0, anchor_y=0.55)

    # 5d. Wave 5: Seamless 32-bit Fine-Pixel Ground Tiles (2x2 opaque -> inset crop -> RGBA PNG)
    g_src = Image.open(src_dir / "atlas_ground_tiles_2x2_1796930031864.jpg").convert("RGBA")
    gw, gh = g_src.width // 2, g_src.height // 2
    inset = 6  # clip away any quadrant seam pixels cleanly
    ground_quads = [
        ("ground.meadow", (inset, inset, gw - inset, gh - inset), 256),
        ("ground.pasture", (gw + inset, inset, g_src.width - inset, gh - inset), 256),
        ("ground.plaza", (inset, gh + inset, gw - inset, g_src.height - inset), 256),
        ("ground.gravel", (gw + inset, gh + inset, g_src.width - inset, g_src.height - inset), 256),
    ]
    def make_seamless_blend(tile: Image.Image, blend_px: int = 12) -> Image.Image:
        """Cross-fade opposite edges so periodic tiling has zero visible grid seams at province zoom."""
        arr = np.array(tile.convert("RGBA"), dtype=np.float32)
        h, w, _ = arr.shape
        out = arr.copy()
        for i in range(blend_px):
            t = (i + 1) / (blend_px + 1)
            # Horizontal edge blend
            out[:, i, :3] = arr[:, i, :3] * (0.5 + 0.5 * t) + arr[:, w - 1 - i, :3] * (0.5 - 0.5 * t)
            out[:, w - 1 - i, :3] = arr[:, w - 1 - i, :3] * (0.5 + 0.5 * t) + arr[:, i, :3] * (0.5 - 0.5 * t)
        arr2 = out.copy()
        for i in range(blend_px):
            t = (i + 1) / (blend_px + 1)
            # Vertical edge blend
            out[i, :, :3] = arr2[i, :, :3] * (0.5 + 0.5 * t) + arr2[h - 1 - i, :, :3] * (0.5 - 0.5 * t)
            out[h - 1 - i, :, :3] = arr2[h - 1 - i, :, :3] * (0.5 + 0.5 * t) + arr2[i, :, :3] * (0.5 - 0.5 * t)
        return Image.fromarray(np.clip(out, 0, 255).astype(np.uint8), "RGBA")

    def make_iso_diamond_tile(square_tile: Image.Image, period_px: int = 160) -> Image.Image:
        """Rotate a periodic square tile 45 deg and squash by IsoProjection fy/s (3.4/5.5),
        cropping the exact periodic rectangle W = L*sqrt(2), H = L*sqrt(2)*squash so stone joints
        align parallel to isometric building walls with zero seams."""
        sq = make_seamless_blend(square_tile.resize((period_px, period_px), Image.Resampling.NEAREST), blend_px=8)
        tiled = Image.new("RGBA", (period_px * 3, period_px * 3), (0, 0, 0, 0))
        for ry in range(3):
            for rx in range(3):
                tiled.paste(sq, (rx * period_px, ry * period_px))
        rot = tiled.rotate(45, resample=Image.Resampling.NEAREST, expand=True)
        sq_h = max(1, int(round(rot.height * SQUASH)))
        squashed = rot.resize((rot.width, sq_h), Image.Resampling.NEAREST)
        pw = int(round(period_px * math.sqrt(2.0)))
        ph = int(round(pw * SQUASH))
        cx, cy = squashed.width // 2, squashed.height // 2
        return squashed.crop((cx - pw // 2, cy - ph // 2, cx - pw // 2 + pw, cy - ph // 2 + ph))

    for gkey, box, max_dim in ground_quads:
        raw_tile = g_src.crop(box)
        if gkey == "ground.plaza":
            tile = make_iso_diamond_tile(raw_tile, period_px=144)
        else:
            tile = make_seamless_blend(raw_tile.resize((max_dim, max_dim), Image.Resampling.NEAREST), blend_px=12)
        fname = f"{gkey.replace('.', '_')}.png"
        tile.save(out_dir / fname)
        manifest[gkey] = {
            "kind": "static",
            "file": fname,
            "pixelWidth": tile.width,
            "pixelHeight": tile.height,
            "anchorX": 0.5,
            "anchorY": 0.5,
            "worldWidth": 26.0,
        }
    save_static("prop.campground", p_camp, max_dim=210, world_width=13.5, anchor_y=0.72,
                emissive=extract_amber_emissive(p_camp))

    # 6. Street & City Whimsy Props
    p_lantern, p_fountain, p_bakery, p_hoist = split_grid(src_dir / "isometric_street_props_spritesheet_1796877599798.png", 2, 2)
    p_cart, p_dock, p_picnic, p_crane = split_grid(src_dir / "whimsical_city_props_2x2_spritesheet_1796877714804.png", 2, 2)
    save_static("prop.lantern", p_lantern, max_dim=120, world_height=2.8, anchor_y=0.94,
                emissive=extract_amber_emissive(p_lantern))
    save_static("prop.fountain", p_fountain, max_dim=150, world_width=4.2, anchor_y=0.82)
    save_static("prop.bakery", p_bakery, max_dim=190, world_width=6.0, anchor_y=0.82,
                emissive=extract_amber_emissive(p_bakery))
    save_static("prop.hoist", p_hoist, max_dim=190, world_height=5.4, anchor_y=0.86,
                emissive=extract_amber_emissive(p_hoist))
    save_static("prop.cart", p_cart, max_dim=140, world_height=3.0, anchor_y=0.90)
    save_static("prop.dock", p_dock, max_dim=170, world_width=6.5, anchor_y=0.75,
                emissive=extract_amber_emissive(p_dock))
    save_static("prop.picnic", p_picnic, max_dim=160, world_width=4.8, anchor_y=0.80)
    save_static("prop.crane", p_crane, max_dim=220, world_height=8.5, anchor_y=0.90,
                emissive=extract_amber_emissive(p_crane))
    p_bridge = clean_alpha(Image.open(src_dir / "isometric_stone_timber_bridge_1796880888349.png"))
    save_static("prop.bridge", p_bridge, max_dim=320, world_width=15.0, anchor_x=0.5, anchor_y=0.62,
                emissive=extract_amber_emissive(p_bridge))

    # 7. Characters & Hero Creatures (per-cell pixelWidth/pixelHeight!)
    def save_sheet(key: str, src: Path, cols: int, rows: int, cell_max: int,
                   world_height: float, fps: float, with_emissive: bool = False) -> None:
        cells = split_grid(src, cols, rows)
        sheet, cw, ch = normalize_sheet(cells, cell_max=cell_max, cols=cols, rows=rows)
        fname = f"{key.replace('.', '_')}.png"
        sheet.save(out_dir / fname)
        entry: dict = {
            "kind": "sheet",
            "file": fname,
            "pixelWidth": cw,
            "pixelHeight": ch,
            "cols": cols,
            "rows": rows,
            "frameCount": cols * rows,
            "fps": fps,
            "anchorX": 0.5,
            "anchorY": 0.94,
            "worldHeight": world_height,
            "supportsHorizontalFlip": True,
        }
        if with_emissive:
            em = extract_amber_emissive(sheet)
            if em is not None:
                em_name = f"{key.replace('.', '_')}_emissive.png"
                em.save(out_dir / em_name)
                entry["emissiveFile"] = em_name
        manifest[key] = entry

    save_sheet("actor.own.walk", src_dir / "ml_researcher_walk_spritesheet_v2_1796877564766.png",
               2, 2, cell_max=96, world_height=1.85, fps=5.5, with_emissive=True)
    save_sheet("actor.agent.walk", src_dir / "lease_courier_walk_spritesheet_v2_1796877571884.png",
               2, 2, cell_max=96, world_height=1.85, fps=5.5, with_emissive=True)
    save_sheet("actor.researcher.walk", src_dir / "campus_peer_researcher_spritesheet_v3_1796877570420.png",
               2, 2, cell_max=96, world_height=1.78, fps=5.0, with_emissive=False)
    manifest["actor.shopper.walk"] = dict(manifest["actor.researcher.walk"])
    save_sheet("actor.worker.work", src_dir / "construction_worker_spritesheet_1796877524804.png",
               2, 2, cell_max=96, world_height=1.85, fps=4.5, with_emissive=False)
    save_sheet("landmark.kaiju", src_dir / "patrol_kaiju_spritesheet_v2_1796877544637.png",
               2, 2, cell_max=208, world_height=18.0, fps=3.5, with_emissive=True)

    titan_sleep, titan_awake = split_grid(src_dir / "mossy_stone_titan_golem_spritesheet_1796877524507.png", 2, 1)
    save_static("landmark.titan.sleeping", titan_sleep, max_dim=440, world_width=34.0, anchor_y=0.80)
    save_static("landmark.titan.awake", titan_awake, max_dim=440, world_width=34.0, anchor_y=0.80,
                emissive=extract_amber_emissive(titan_awake))

    # 8. Rotatable 3D Sprite-Stacked Vehicles & Aerial Landmarks (per-cell pixelWidth/pixelHeight!)
    stack_tmp = args.work_dir
    stack_tmp.mkdir(parents=True, exist_ok=True)
    stacks = [
        ("vehicle.sedan", src_dir / "campus_compute_shuttle_orthographic_sheet_v2_1796876711764.png",
         36, ["--order", "reading", "--top-nose", "down", "--side-nose", "left"], 3.1, 0.80, True),
        ("vehicle.taxi", src_dir / "campus_taxi_orthographic_sheet_crisp_1796876933058.png",
         36, ["--order", "reading", "--top-nose", "down", "--side-nose", "left"], 3.1, 0.80, True),
        ("vehicle.van", src_dir / "kei_supply_van_4view_orthographic_1796876896587.png",
         36, ["--order", "reading", "--top-nose", "down", "--side-nose", "left"], 3.1, 0.80, True),
        ("vehicle.ferry", src_dir / "paddle_ferry_orthographic_sheet_v2_1796877264463.png",
         36, ["--order", "reading", "--top-nose", "down", "--side-nose", "left"], 5.8, 0.78, True),
        ("landmark.ufo", src_dir / "ufo_orthographic_sheet_1796876781274.png",
         28, ["--round", "--order", "reading", "--top-nose", "up", "--side-nose", "left"], 12.5, 0.72, True),
        ("landmark.balloon", src_dir / "atlas_hot_air_balloon_sheet_final_1796876819244.png",
         48, ["--round", "--order", "reading", "--top-nose", "down", "--side-nose", "left"], 13.5, 0.92, False),
    ]
    for key, src, n_slices, extra_flags, ww, ay, has_em in stacks:
        sl_path = stack_tmp / f"{key.replace('.', '_')}_slices.png"
        em_sl_path = stack_tmp / f"{key.replace('.', '_')}_emissive_slices.png"
        if use_vts:
            cmd = [
                sys.executable, str(slicer_script), str(src), str(sl_path),
                "--slices", str(n_slices), "--colours", "0", "--shade", "0.14",
                *extra_flags,
            ]
            if has_em:
                cmd += ["--emissive", str(em_sl_path)]
        else:
            cmd = [sys.executable, str(slicer_script), "carve", str(src), str(sl_path), "--slices", str(n_slices)]
            if "--round" in extra_flags:
                cmd.append("--round")
        subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)

        tt, cw, ch = bake_turntable_from_slices(sl_path, n_slices=n_slices, angles=16, squash=SQUASH)
        fname = f"{key.replace('.', '_')}_turntable.png"
        tt.save(out_dir / fname)
        entry: dict = {
            "kind": "turntable",
            "file": fname,
            "pixelWidth": cw,
            "pixelHeight": ch,
            "angles": 16,
            "cols": 16,
            "rows": 1,
            "anchorX": 0.5,
            "anchorY": ay,
            "worldWidth": ww,
            "squash": SQUASH,
        }
        if has_em:
            if key.startswith("vehicle."):
                # Extract strictly saturated warm amber headlights / coral taillights (never cream roofs!)
                tt_em = extract_amber_emissive(tt)
            elif em_sl_path.exists():
                tt_em, _, _ = bake_turntable_from_slices(em_sl_path, n_slices=n_slices, angles=16, squash=SQUASH)
            else:
                tt_em = None
            if tt_em is not None:
                em_name = f"{key.replace('.', '_')}_turntable_emissive.png"
                tt_em.save(out_dir / em_name)
                entry["emissiveFile"] = em_name
        manifest[key] = entry

    rb = dict(manifest["vehicle.ferry"])
    rb["worldWidth"] = 3.2
    manifest["vehicle.rowboat"] = rb

    # 9. Wave 6: Multi-State Character Sheets, Animated Living Props, Swaying Trees & Emotes
    def save_cells_sheet(key: str, cells: list[Image.Image], cell_max: int,
                         world_height: float | None = None, world_width: float | None = None,
                         fps: float = 4.5, anchor_y: float = 0.94,
                         with_emissive: bool = False, flip: bool = True) -> None:
        cols = len(cells)
        sheet, cw, ch = normalize_sheet(cells, cell_max=cell_max, cols=cols, rows=1)
        fname = f"{key.replace('.', '_')}.png"
        sheet.save(out_dir / fname)
        entry: dict = {
            "kind": "sheet",
            "file": fname,
            "pixelWidth": cw,
            "pixelHeight": ch,
            "cols": cols,
            "rows": 1,
            "frameCount": cols,
            "fps": fps,
            "anchorX": 0.5,
            "anchorY": anchor_y,
            "supportsHorizontalFlip": flip,
        }
        if world_height is not None:
            entry["worldHeight"] = world_height
        if world_width is not None:
            entry["worldWidth"] = world_width
        if with_emissive:
            em = extract_amber_emissive(sheet)
            if em is not None:
                b_arr = np.array(sheet)
                e_arr = np.array(em)
                e_arr[b_arr[:, :, 3] <= 10] = 0
                if int((e_arr[:, :, 3] > 20).sum()) > 0:
                    em_name = f"{key.replace('.', '_')}_emissive.png"
                    Image.fromarray(e_arr, "RGBA").save(out_dir / em_name)
                    entry["emissiveFile"] = em_name
        manifest[key] = entry

    # 9a. Campus Researcher 4-state behavior sheet (4x4: idle, sit, work, wait[0:2]+cheer[2:4])
    res_cells = split_grid(src_dir / "campus_researcher_actions_sheet_1796934785443.png", 4, 4)
    save_cells_sheet("actor.researcher.idle", res_cells[0:4], cell_max=96, world_height=1.78, fps=2.4)
    save_cells_sheet("actor.researcher.sit", res_cells[4:8], cell_max=96, world_height=1.52, fps=2.2)
    save_cells_sheet("actor.researcher.work", res_cells[8:12], cell_max=96, world_height=1.78, fps=5.2, with_emissive=True)
    save_cells_sheet("actor.researcher.wait", res_cells[12:14], cell_max=96, world_height=1.78, fps=2.2)
    save_cells_sheet("actor.researcher.cheer", res_cells[14:16], cell_max=96, world_height=1.95, fps=5.5, with_emissive=True)

    # 9b. Own-Job ML Researcher active states (4x2: work, cheer)
    own_cells = split_grid(src_dir / "ml_researcher_active_sprite_sheet_crisp_1796934804252.png", 4, 2)
    save_cells_sheet("actor.own.work", own_cells[0:4], cell_max=96, world_height=1.88, fps=5.5, with_emissive=True)
    save_cells_sheet("actor.own.cheer", own_cells[4:8], cell_max=96, world_height=2.05, fps=6.0, with_emissive=True)

    # 9c. Animated Corgi + Wind-Driven Kite (4x2)
    ck_cells = split_grid(src_dir / "corgi_kite_spritesheet_v3_1796934822003.png", 4, 2)
    save_cells_sheet("prop.corgi.anim", ck_cells[0:4], cell_max=96, world_height=1.18, fps=4.5)
    save_cells_sheet("prop.kite.anim", ck_cells[4:8], cell_max=112, world_height=2.1, fps=5.0, anchor_y=0.85, flip=False)

    # 9d. Living World Effects (4x4: fountain, campfire, hoist, compute vent + sparks)
    fx_cells = split_grid(src_dir / "living_world_effects_spritesheet_v2_1796934806394.png", 4, 4)
    save_cells_sheet("prop.fountain.anim", fx_cells[0:4], cell_max=144, world_width=4.2, fps=4.5, anchor_y=0.82, flip=False)
    save_cells_sheet("prop.campfire.anim", fx_cells[4:8], cell_max=112, world_width=2.6, fps=6.0, anchor_y=0.82, with_emissive=True, flip=False)
    save_cells_sheet("prop.hoist.anim", fx_cells[8:12], cell_max=176, world_height=5.4, fps=3.5, anchor_y=0.86, with_emissive=True, flip=False)
    save_cells_sheet("fx.vent.anim", fx_cells[12:16], cell_max=120, world_width=2.5, fps=5.0, anchor_y=0.82, with_emissive=True, flip=False)

    # 9e. Swaying Wind Trees & Crisp Pixel Emote Bubbles (4x3)
    te_cells = split_grid(src_dir / "trees_emotes_spritesheet_1796934786406.png", 4, 3)
    save_cells_sheet("tree.pine.anim", te_cells[0:4], cell_max=144, world_height=5.2, fps=2.4, anchor_y=0.92, flip=False)
    save_cells_sheet("tree.blossom.anim", te_cells[4:8], cell_max=144, world_height=4.8, fps=2.4, anchor_y=0.92, flip=False)
    for em_key, em_img in [
        ("emote.heart", te_cells[8]),
        ("emote.spark", te_cells[9]),
        ("emote.clock", te_cells[10]),
        ("emote.coffee", te_cells[11]),
    ]:
        save_static(em_key, em_img, max_dim=72, world_height=1.15, anchor_y=1.0)

    # 9f. Cascading Sky-Island Waterfall + Clean Picnic Blanket + Paddling River Duck (4x2)
    wp_cells = split_grid(src_dir / "water_picnic_spritesheet_2x4_1796934831425.png", 4, 2)
    save_cells_sheet("fx.waterfall.anim", wp_cells[0:4], cell_max=120, world_width=2.6, fps=6.0, anchor_y=0.10, flip=False)
    save_static("prop.picnic.blanket", wp_cells[4], max_dim=160, world_width=4.4, anchor_y=0.65)
    save_cells_sheet("prop.duck.anim", wp_cells[5:8], cell_max=80, world_width=1.45, fps=3.5, anchor_y=0.72)

    # Verify 100% spatial alignment of every emissive overlay against its base sprite
    for key, entry in manifest.items():
        em_file = entry.get("emissiveFile")
        if not em_file:
            continue
        b_arr = np.array(Image.open(out_dir / entry["file"]).convert("RGBA"))
        e_arr = np.array(Image.open(out_dir / em_file).convert("RGBA"))
        if b_arr.shape != e_arr.shape:
            raise AssertionError(f"{key}: base {b_arr.shape} != emissive {e_arr.shape}")
        outside = int(((e_arr[:, :, 3] > 20) & (b_arr[:, :, 3] <= 10)).sum())
        if outside > 0:
            raise AssertionError(f"{key}: {outside} emissive pixels outside base alpha mask!")

    manifest_path = out_dir / "manifest.json"
    manifest_path.write_text(json.dumps({"schemaVersion": 1, "sprites": manifest}, indent=2) + "\n")
    total_bytes = sum(p.stat().st_size for p in out_dir.iterdir() if p.is_file())
    print(f"Packed {len(manifest)} sprite keys into {out_dir} ({total_bytes / (1024*1024):.2f} MiB total)")


if __name__ == "__main__":
    main()
