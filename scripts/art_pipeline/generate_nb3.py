#!/usr/bin/env python3
"""Nano Banana 3 (gemini-nano-banana-3) sprite generator with Atlas-Plate Style Bible.

Generates transparent-background isometric RGBA sprites conditioned on optional
clay silhouette PNGs from `--export-clay`, locked to ColbyGPUCluster's
Atlas-Plate woodblock palette and exact isometric projection (`fy / s = 3.4 / 5.5`).
"""

from __future__ import annotations

import argparse
import base64
import os
import sys
from pathlib import Path

STYLE_BIBLE = (
    "Atlas-Plate architectural miniature illustration in woodblock-on-washi print style. "
    "Clean blue-black sumi ink keyline outlines (#282C3E), matte mineral pigments: "
    "warm paper (#F4ECDB), vermilion coral (#D0563E), ochre marigold (#E4AA46), "
    "pine spruce (#548C74), wisteria lavender (#9690B0), and shared kawara slate roof tile (#46546C). "
    "Orthographic isometric projection at exact 31.7-degree camera pitch (vertical squash 3.4/5.5 = 0.618), "
    "viewing southwest and southeast facades cleanly from above-front. "
    "Flat crisp shading with subtle sunlit top planes, NO photorealistic textures, NO perspective foreshortening, "
    "NO cast ground shadows, NO base ground slab, NO text labels, and a pure 100% transparent alpha background."
)

ASSET_PROMPTS: dict[str, str] = {
    "building.metropolis": (
        "Tall three-tier H200 GPU compute skyscraper in cool indigo-washed concrete (#B0BECE) "
        "with kawara slate roof parapet, rooftop mechanical crown, and AC chillers."
    ),
    "building.large": (
        "Mid-rise two-tier RTX PRO 6000 compute foundry in warm fired brick (#C46A4E) "
        "with kawara slate roof cap and industrial rooftop vents."
    ),
    "building.mid": (
        "Two-tier A100/L40S research studio in warm ochre plaster (#D6AC68) "
        "with kawara slate eaves and tidy industrial glazing."
    ),
    "building.town": (
        "Compact L4 GPU pavilion in calm celadon render (#96AE98) "
        "with kawara slate roof and brick chimney stack."
    ),
    "building.hamlet": (
        "Small MIG timber-and-plaster workshop cottage (#AA968C) "
        "with kawara slate roof and cozy chimney."
    ),
    "building.civic.assembly": (
        "CPU Works Quarter sawtooth-roof limestone and clay brick assembly hall "
        "with skylight clerestory panes, annex roof vents, and tall brick chimney."
    ),
    "building.civic.workshop": (
        "CPU Works Quarter twin-gable limestone and dusk-stone machine workshop "
        "with terracotta roof tiles, rose gable window, and brick stack."
    ),
    "building.civic.courtyard": (
        "CPU Works Quarter U-wing limestone courtyard complex with central rooftop monitor skylight."
    ),
    "building.civic.silo": (
        "Compact square limestone memory silo tower with dark slate pyramidal roof cap."
    ),
    "landmark.titan": (
        "Reclining colossal carved stone golem asleep on its side in wisteria-grey granite (#9690B0), "
        "one arm folded as a pillow beneath its cheek, rounded boulder torso and folded legs."
    ),
    "landmark.kaiju": (
        "Playful miniature green-spruce isometric kaiju monster (#548C74) with warm ochre dorsal plates (#E4AA46), "
        "stubby folded arms, thick tapering tail, and rounded blocky snout."
    ),
    "landmark.ufo": (
        "Miniature retro-atlas flying saucer in pale wisteria metal (#9690B0) "
        "with domed cyan glass canopy and rim navigation lamps."
    ),
    "landmark.balloon": (
        "Festive hot-air balloon in vermilion coral and warm paper gores (#D0563E, #F4ECDB) "
        "with suspended woven wicker basket and tiny brass burner."
    ),
}


def build_prompt(asset_id: str | None, custom_prompt: str | None, *, state: str | None = None, has_clay: bool = False) -> str:
    parts = [STYLE_BIBLE]
    if asset_id:
        base_key = asset_id.split(".v")[0]
        for suffix in (".allocated", ".free", ".drained", ".unknown"):
            if base_key.endswith(suffix):
                base_key = base_key[: -len(suffix)]
                break
        if base_key in ASSET_PROMPTS:
            parts.append(ASSET_PROMPTS[base_key])
    if state == "allocated":
        parts.append("Operational state: warm amber-gold lit windows (#E4AA46) and lively rooftop vents.")
    elif state == "free":
        parts.append("Operational state: calm cool teal-blue daytime glass and open loading bay doors.")
    elif state == "drained":
        parts.append("Operational state: neat timber maintenance scaffolding and green safety mesh wrap on one facade.")
    elif state == "unknown":
        parts.append("Operational state: muted slate-grey frosted facade with subtle pale mist veil.")
    if has_clay:
        parts.append(
            "Strictly match the exact silhouette, proportions, setbacks, and isometric edge angles of the attached clay reference image."
        )
    if custom_prompt:
        parts.append(custom_prompt)
    return " ".join(parts)


def generate_image(
    *,
    prompt: str,
    output_path: Path,
    clay_path: Path | None,
    model: str,
) -> None:
    try:
        from google import genai
        from google.genai import types
    except ImportError as exc:
        raise RuntimeError(
            "google-genai is not installed (`pip install google-genai`). "
            "Use --dry-run to inspect prompts or generate PNGs via Antigravity's image-generator subagent."
        ) from exc

    api_key = os.environ.get("GEMINI_API_KEY") or os.environ.get("GOOGLE_API_KEY")
    if not api_key:
        raise RuntimeError("Set GEMINI_API_KEY (or GOOGLE_API_KEY) before invoking generate_nb3.py.")

    client = genai.Client(api_key=api_key)
    contents: list[object] = [prompt]
    if clay_path is not None:
        clay_bytes = clay_path.read_bytes()
        contents.append(types.Part.from_bytes(data=clay_bytes, mime_type="image/png"))

    image_format_cls = getattr(types, "ImageResponseFormat", None)
    config_kwargs: dict[str, object] = {}
    if image_format_cls is not None:
        config_kwargs["response_format"] = image_format_cls(
            type="image",
            mime_type="image/png",
            background="transparent",
        )
    else:
        config_kwargs["response_mime_type"] = "image/png"

    config = types.GenerateContentConfig(**config_kwargs) if hasattr(types, "GenerateContentConfig") else config_kwargs
    response = client.models.generate_content(
        model=model,
        contents=contents,
        config=config,
    )

    image_bytes: bytes | None = None
    for candidate in getattr(response, "candidates", []) or []:
        content = getattr(candidate, "content", None)
        for part in getattr(content, "parts", []) or []:
            inline = getattr(part, "inline_data", None)
            if inline and getattr(inline, "data", None):
                raw = inline.data
                image_bytes = base64.b64decode(raw) if isinstance(raw, str) else bytes(raw)
                break
        if image_bytes:
            break

    if not image_bytes:
        raise RuntimeError(f"Model {model} returned no image payload.")

    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_bytes(image_bytes)


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate Atlas-Plate transparent RGBA sprites via gemini-nano-banana-3.")
    parser.add_argument("--asset-id", help="Asset ID for built-in Atlas-Plate prompt (e.g. building.metropolis.v0.allocated)")
    parser.add_argument("--state", choices=["allocated", "free", "drained", "unknown"], help="Operational state prompt modifier")
    parser.add_argument("--prompt", help="Additional custom prompt instructions")
    parser.add_argument("--clay", type=Path, help="Optional clay silhouette PNG from --export-clay")
    parser.add_argument("--output", type=Path, required=True, help="Output PNG path")
    parser.add_argument("--model", default="gemini-nano-banana-3", help="Model ID (default gemini-nano-banana-3)")
    parser.add_argument("--dry-run", action="store_true", help="Print the full prompt and config without calling the API")
    args = parser.parse_args()

    full_prompt = build_prompt(
        args.asset_id,
        args.prompt,
        state=args.state,
        has_clay=args.clay is not None,
    )

    if args.dry_run:
        print(f"model: {args.model}")
        print(f"clay: {args.clay}")
        print(f"output: {args.output}")
        print("response_format: ImageResponseFormat(type='image', mime_type='image/png', background='transparent')")
        print(f"prompt: {full_prompt}")
        return 0

    generate_image(
        prompt=full_prompt,
        output_path=args.output,
        clay_path=args.clay,
        model=args.model,
    )
    print(f"wrote {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
