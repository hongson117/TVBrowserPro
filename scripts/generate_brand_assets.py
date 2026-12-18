#!/usr/bin/env python3
"""Generates valid Apple TV layered App Icon, Top Shelf brandassets, and fallback PNG icons."""

import json
import math
from pathlib import Path
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources"
XCASSETS = SOURCES / "Assets" / "Assets.xcassets"
BRAND = XCASSETS / "App Icon & Top Shelf Image.brandassets"


def write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def draw_gradient_bg(w: int, h: int) -> Image.Image:
    img = Image.new("RGB", (w, h))
    px = img.load()
    for y in range(h):
        ty = y / max(1, h - 1)
        for x in range(w):
            tx = x / max(1, w - 1)
            r = int(10 + 18 * tx + 16 * ty)
            g = int(18 + 38 * tx + 24 * (1 - ty))
            b = int(42 + 88 * (1 - tx) + 52 * ty)
            px[x, y] = (min(255, r), min(255, g), min(255, b))
    return img


def draw_foreground_globe(w: int, h: int, opaque_bg: bool = False) -> Image.Image:
    if opaque_bg:
        img = draw_gradient_bg(w, h).convert("RGBA")
    else:
        img = Image.new("RGBA", (w, h), (0, 0, 0, 0))

    draw = ImageDraw.Draw(img)
    cx, cy = w // 2, h // 2
    radius = int(min(w, h) * 0.30)
    stroke = max(3, int(radius * 0.09))

    # Outer glowing ring
    ring_pad = int(radius * 0.14)
    draw.ellipse(
        [cx - radius - ring_pad, cy - radius - ring_pad, cx + radius + ring_pad, cy + radius + ring_pad],
        outline=(56, 189, 248, 120),
        width=max(2, stroke // 2),
    )

    # Main globe circle
    draw.ellipse(
        [cx - radius, cy - radius, cx + radius, cy + radius],
        fill=(14, 165, 233, 55),
        outline=(240, 249, 255, 255),
        width=stroke,
    )

    # Meridian & equator curves
    meridian_rx = int(radius * 0.48)
    draw.ellipse(
        [cx - meridian_rx, cy - radius, cx + meridian_rx, cy + radius],
        outline=(186, 230, 253, 230),
        width=max(2, int(stroke * 0.72)),
    )
    draw.line(
        [(cx - radius, cy), (cx + radius, cy)],
        fill=(186, 230, 253, 230),
        width=max(2, int(stroke * 0.72)),
    )
    lat_y = int(radius * 0.48)
    lat_half_w = int(math.sqrt(max(1, radius * radius - lat_y * lat_y)))
    draw.line(
        [(cx - lat_half_w, cy - lat_y), (cx + lat_half_w, cy - lat_y)],
        fill=(186, 230, 253, 210),
        width=max(2, int(stroke * 0.65)),
    )
    draw.line(
        [(cx - lat_half_w, cy + lat_y), (cx + lat_half_w, cy + lat_y)],
        fill=(186, 230, 253, 210),
        width=max(2, int(stroke * 0.65)),
    )

    # Cursor pointer triangle at bottom-right of globe
    px0 = cx + int(radius * 0.56)
    py0 = cy + int(radius * 0.34)
    csize = int(radius * 0.55)
    cursor_poly = [
        (px0, py0),
        (px0, py0 + csize),
        (px0 + int(csize * 0.32), py0 + int(csize * 0.74)),
        (px0 + int(csize * 0.74), py0 + int(csize * 0.66)),
    ]
    draw.polygon(cursor_poly, fill=(56, 189, 248, 255), outline=(255, 255, 255, 255))

    return img.convert("RGB") if opaque_bg else img


def save_imagestack(stack_dir: Path, sizes: list[tuple[str, int, int]]) -> None:
    write_json(
        stack_dir / "Contents.json",
        {
            "info": {"author": "xcode", "version": 1},
            "layers": [
                {"filename": "Front.imagestacklayer"},
                {"filename": "Back.imagestacklayer"},
            ],
        },
    )
    for layer_name, is_back in [("Back", True), ("Front", False)]:
        layer_dir = stack_dir / f"{layer_name}.imagestacklayer"
        write_json(layer_dir / "Contents.json", {"info": {"author": "xcode", "version": 1}})
        content_dir = layer_dir / "Content.imageset"
        content_dir.mkdir(parents=True, exist_ok=True)
        images_meta = []
        for scale, w, h in sizes:
            suffix = "" if scale == "1x" else f"@{scale}"
            fname = f"{layer_name.lower()}{suffix}.png"
            img = draw_gradient_bg(w, h) if is_back else draw_foreground_globe(w, h, opaque_bg=False)
            img.save(content_dir / fname, format="PNG")
            images_meta.append({"filename": fname, "idiom": "tv", "scale": scale})
        write_json(
            content_dir / "Contents.json",
            {"images": images_meta, "info": {"author": "xcode", "version": 1}},
        )


def main() -> None:
    write_json(XCASSETS / "Contents.json", {"info": {"author": "xcode", "version": 1}})
    write_json(
        BRAND / "Contents.json",
        {
            "assets": [
                {
                    "filename": "App Icon - Large.imagestack",
                    "idiom": "tv",
                    "role": "primary-app-icon",
                    "size": "1280x768",
                },
                {
                    "filename": "App Icon.imagestack",
                    "idiom": "tv",
                    "role": "primary-app-icon",
                    "size": "400x240",
                },
                {
                    "filename": "Top Shelf Image.imageset",
                    "idiom": "tv",
                    "role": "top-shelf-image",
                    "size": "1920x720",
                },
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )

    save_imagestack(BRAND / "App Icon.imagestack", [("1x", 400, 240), ("2x", 800, 480)])
    save_imagestack(BRAND / "App Icon - Large.imagestack", [("1x", 1280, 768)])

    top_shelf_dir = BRAND / "Top Shelf Image.imageset"
    top_shelf_dir.mkdir(parents=True, exist_ok=True)
    for scale, w, h, fname in [
        ("1x", 1920, 720, "top_shelf.png"),
        ("2x", 3840, 1440, "top_shelf@2x.png"),
    ]:
        draw_foreground_globe(w, h, opaque_bg=True).save(top_shelf_dir / fname, format="PNG")
    write_json(
        top_shelf_dir / "Contents.json",
        {
            "images": [
                {"filename": "top_shelf.png", "idiom": "tv", "scale": "1x"},
                {"filename": "top_shelf@2x.png", "idiom": "tv", "scale": "2x"},
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )

    # Flattened fallback icons copied into .app bundle by IPA packaging step
    for fname, w, h in [
        ("AppIcon.png", 400, 240),
        ("Icon.png", 400, 240),
        ("AppIcon400x240.png", 400, 240),
        ("AppIcon800x480.png", 800, 480),
        ("AppIcon1280x768.png", 1280, 768),
    ]:
        draw_foreground_globe(w, h, opaque_bg=True).save(SOURCES / fname, format="PNG")

    print("Generated tvOS Assets.xcassets brandassets and fallback icons successfully.")


if __name__ == "__main__":
    main()
