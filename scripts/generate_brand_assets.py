#!/usr/bin/env python3
"""Packages studio 3D layered Apple TV App Icon (Back/Middle/Front parallax), Top Shelf, and BrandLogo3D assets."""

import collections
import json
from pathlib import Path
import numpy as np
from PIL import Image, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources"
XCASSETS = SOURCES / "Assets" / "Assets.xcassets"
BRAND = XCASSETS / "App Icon & Top Shelf Image.brandassets"

ARTIFACT_DIR = Path(r"C:\Users\ASUS\.gemini\antigravity\brain\5c9d55b1-076f-49d7-b379-0a0f7685f920")
RAW_BG = ARTIFACT_DIR / "tvbp_3d_bg_1797562582297.jpg"
RAW_EMBLEM = ARTIFACT_DIR / "tvbp_3d_emblem_v2_1797562619966.jpg"
RAW_TOPSHELF = ARTIFACT_DIR / "tvbp_3d_topshelf_1797562638360.jpg"
PREVIEW_DIR = ARTIFACT_DIR / "scratch"


def write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def center_crop_resize(img: Image.Image, target_w: int, target_h: int) -> Image.Image:
    sw, sh = img.size
    target_ratio = target_w / target_h
    src_ratio = sw / sh
    if src_ratio > target_ratio:
        new_w = int(round(sh * target_ratio))
        left = (sw - new_w) // 2
        box = (left, 0, left + new_w, sh)
    else:
        new_h = int(round(sw / target_ratio))
        top = (sh - new_h) // 2
        box = (0, top, sw, top + new_h)
    return img.crop(box).resize((target_w, target_h), Image.Resampling.LANCZOS)


def extract_clean_3d_emblem(raw_path: Path) -> Image.Image:
    """Extracts crisp halo-free RGBA cutout of the 3D globe + chrome cursor from pure white background."""
    rgb = np.array(Image.open(raw_path).convert("RGB"), dtype=np.float32)
    h, w, _ = rgb.shape

    min_c = rgb.min(axis=2)
    max_c = rgb.max(axis=2)
    sat = max_c - min_c

    # 1. BFS flood-fill from image borders for outer pure-white background
    is_outer_white = (min_c >= 238.0) & (sat <= 18.0)
    bg_mask = np.zeros((h, w), dtype=bool)
    q = collections.deque()

    for x in range(w):
        if is_outer_white[0, x] and not bg_mask[0, x]:
            bg_mask[0, x] = True
            q.append((0, x))
        if is_outer_white[h - 1, x] and not bg_mask[h - 1, x]:
            bg_mask[h - 1, x] = True
            q.append((h - 1, x))
    for y in range(h):
        if is_outer_white[y, 0] and not bg_mask[y, 0]:
            bg_mask[y, 0] = True
            q.append((y, 0))
        if is_outer_white[y, w - 1] and not bg_mask[y, w - 1]:
            bg_mask[y, w - 1] = True
            q.append((y, w - 1))

    while q:
        cy, cx = q.popleft()
        for ny, nx in ((cy - 1, cx), (cy + 1, cx), (cy, cx - 1), (cy, cx + 1)):
            if 0 <= ny < h and 0 <= nx < w and not bg_mask[ny, nx] and is_outer_white[ny, nx]:
                bg_mask[ny, nx] = True
                q.append((ny, nx))

    # 2. Detect enclosed pure-white holes between the outer orbital rings and the globe
    #    (strict min>=249 & sat<=7 so metallic cursor surface [~227] stays 100% opaque).
    strict_hole = (~bg_mask) & (min_c >= 249.0) & (sat <= 7.0)
    visited = np.zeros((h, w), dtype=bool)
    for y in range(h):
        for x in range(w):
            if strict_hole[y, x] and not visited[y, x]:
                comp = []
                cq = collections.deque([(y, x)])
                visited[y, x] = True
                while cq:
                    cy, cx = cq.popleft()
                    comp.append((cy, cx))
                    for ny, nx in ((cy - 1, cx), (cy + 1, cx), (cy, cx - 1), (cy, cx + 1)):
                        if 0 <= ny < h and 0 <= nx < w and strict_hole[ny, nx] and not visited[ny, nx]:
                            visited[ny, nx] = True
                            cq.append((ny, nx))
                # Only treat medium/large pure-white enclosed gaps (>= 180 px) as ring holes;
                # tiny specular glints on metal/glass remain opaque.
                if len(comp) >= 180:
                    for py, px in comp:
                        bg_mask[py, px] = True

    # 3. Expand soft transition band 2px around background boundary to eliminate white JPEG halo
    bg_img = Image.fromarray((bg_mask.astype(np.uint8) * 255), mode="L")
    dilated_bg = np.array(bg_img.filter(ImageFilter.MaxFilter(5)), dtype=np.uint8) > 0
    edge_band = dilated_bg & (~bg_mask)

    alpha = np.where(bg_mask, 0.0, 1.0).astype(np.float32)

    # Soft luminance-based alpha ONLY inside the 2px boundary rim against white background
    lum = (rgb[:, :, 0] * 0.299 + rgb[:, :, 1] * 0.587 + rgb[:, :, 2] * 0.114)
    # Pixels near pure white on the edge band get smooth fractional alpha
    edge_alpha = np.clip((252.0 - lum) / 56.0, 0.0, 1.0)
    # Preserve bright cyan ring edges by also considering saturation
    edge_sat_alpha = np.clip(sat / 28.0, 0.0, 1.0)
    combined_edge_alpha = np.maximum(edge_alpha, edge_sat_alpha)
    alpha = np.where(edge_band, combined_edge_alpha, alpha)

    # Mild Gaussian feather on alpha boundary (0.6px) for silky anti-aliasing
    alpha_img = Image.fromarray(np.clip(alpha * 255.0, 0, 255).astype(np.uint8), mode="L")
    alpha_smooth = np.array(alpha_img.filter(ImageFilter.GaussianBlur(radius=0.55)), dtype=np.float32) / 255.0
    alpha = np.where(bg_mask, 0.0, np.where(edge_band, alpha_smooth, alpha))

    # 4. White-matte color decontamination on semi-transparent boundary pixels:
    #    C_observed = a * C_fg + (1 - a) * 255  =>  C_fg = (C_observed - (1 - a) * 255) / a
    out_rgb = rgb.copy()
    semi = (alpha > 0.03) & (alpha < 0.99)
    a_safe = np.maximum(alpha[semi], 0.15)[:, None]
    out_rgb[semi] = np.clip((rgb[semi] - (1.0 - alpha[semi, None]) * 255.0) / a_safe, 0.0, 255.0)
    out_rgb[alpha <= 0.03] = 0.0

    rgba = np.dstack([
        out_rgb[:, :, 0],
        out_rgb[:, :, 1],
        out_rgb[:, :, 2],
        np.clip(alpha * 255.0, 0, 255),
    ]).astype(np.uint8)

    full = Image.fromarray(rgba, mode="RGBA")
    bbox = full.getbbox()
    return full.crop(bbox) if bbox else full


def make_middle_ribbon_layer(topshelf_img: Image.Image, bg_img: Image.Image, w: int, h: int) -> Image.Image:
    """Creates a translucent mid-depth parallax layer with soft cyan glass light ribbons & ambient drop shadow."""
    ts = center_crop_resize(topshelf_img, w, h).convert("RGB")
    bg = center_crop_resize(bg_img, w, h).convert("RGB")

    ts_arr = np.array(ts, dtype=np.float32)
    bg_arr = np.array(bg, dtype=np.float32)

    # Extract ribbon highlights that exist in topshelf outside the central globe ellipse
    diff = np.maximum(ts_arr - bg_arr * 0.9, 0.0)
    intensity = diff.max(axis=2)

    yy, xx = np.mgrid[0:h, 0:w]
    nx = (xx - w * 0.5) / (w * 0.24)
    ny = (yy - h * 0.5) / (h * 0.42)
    dist = np.sqrt(nx * nx + ny * ny)
    # Hide center where the globe sits in topshelf so only outer sweeping glass ribbons float in Middle layer
    outer_mask = np.clip((dist - 1.05) / 0.45, 0.0, 1.0)
    # Soft vignette toward frame edges
    edge_fade = np.clip(1.0 - ((xx - w * 0.5) / (w * 0.55)) ** 4, 0.2, 1.0)

    ribbon_alpha = np.clip((intensity - 16.0) / 135.0, 0.0, 1.0) * outer_mask * edge_fade * 0.78

    # Soft cyan-indigo ambient glow behind the globe for rich 3D depth separation
    glow = np.exp(-((xx - w * 0.5) ** 2 / (2.0 * (w * 0.18) ** 2) + (yy - h * 0.52) ** 2 / (2.0 * (h * 0.28) ** 2)))
    glow_alpha = glow * 0.28

    total_alpha = np.clip(np.maximum(ribbon_alpha, glow_alpha), 0.0, 1.0)
    glow_color = np.array([45.0, 185.0, 255.0], dtype=np.float32)

    mix_w = (ribbon_alpha / np.maximum(ribbon_alpha + glow_alpha, 1e-4))[:, :, None]
    out_rgb = np.clip(ts_arr * mix_w + glow_color * (1.0 - mix_w), 0.0, 255.0)

    rgba = np.dstack([out_rgb[:, :, 0], out_rgb[:, :, 1], out_rgb[:, :, 2], total_alpha * 255.0]).astype(np.uint8)
    return Image.fromarray(rgba, mode="RGBA")


def place_front_emblem(emblem: Image.Image, w: int, h: int, height_ratio: float = 0.76) -> Image.Image:
    canvas = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    target_h = int(round(h * height_ratio))
    scale = target_h / emblem.height
    target_w = int(round(emblem.width * scale))
    if target_w > int(w * 0.84):
        scale = (w * 0.84) / emblem.width
        target_w = int(round(emblem.width * scale))
        target_h = int(round(emblem.height * scale))

    resized = emblem.resize((target_w, target_h), Image.Resampling.LANCZOS)

    # Subtle dark contact/elevation shadow underneath the floating 3D emblem
    shadow = Image.new("RGBA", (target_w, target_h), (0, 0, 0, 0))
    alpha_ch = resized.getchannel("A")
    shadow.paste((2, 6, 20, 115), mask=alpha_ch)
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=max(4, int(h * 0.022))))

    x = (w - target_w) // 2
    y = (h - target_h) // 2
    canvas.alpha_composite(shadow, (x, min(h - target_h, y + max(3, int(h * 0.018)))))
    canvas.alpha_composite(resized, (x, y))
    return canvas


def build_top_shelf_banner(bg_raw: Image.Image, topshelf_raw: Image.Image, emblem: Image.Image, w: int, h: int) -> Image.Image:
    """Builds an unclipped panoramic 16:6 Top Shelf banner (1920x720 or 3840x1440) with sweeping 3D glass ribbons."""
    # Start with wide deep studio backdrop
    base = bg_raw.resize((w, h), Image.Resampling.LANCZOS).convert("RGBA")

    # Blend the full 16:9 topshelf hero (scaled to match height h, so ribbons & bokeh stay razor sharp and unclipped)
    hero_w = int(round(h * (topshelf_raw.width / topshelf_raw.height)))
    hero_scaled = topshelf_raw.resize((hero_w, h), Image.Resampling.LANCZOS).convert("RGB")

    # Create smooth horizontal feather mask so the 16:9 hero melts invisibly into the wider 16:6 sapphire wings
    mask = np.ones((h, hero_w), dtype=np.float32)
    fade_px = int(hero_w * 0.20)
    ramp = np.linspace(0.0, 1.0, fade_px, dtype=np.float32)
    ramp = ramp * ramp * (3.0 - 2.0 * ramp)  # smoothstep
    mask[:, :fade_px] *= ramp[None, :]
    mask[:, -fade_px:] *= ramp[::-1][None, :]

    # Also create mirrored faint ribbon extensions on far left and far right wings
    wing_w = max(1, (w - hero_w) // 2)
    left_strip = hero_scaled.crop((0, 0, min(hero_w // 3, wing_w + fade_px), h)).transpose(Image.Transpose.FLIP_LEFT_RIGHT)
    right_strip = hero_scaled.crop((hero_w - min(hero_w // 3, wing_w + fade_px), 0, hero_w, h)).transpose(Image.Transpose.FLIP_LEFT_RIGHT)

    left_wing = left_strip.resize((wing_w + fade_px, h), Image.Resampling.LANCZOS).convert("RGBA")
    l_alpha = np.linspace(0.0, 0.55, left_wing.width, dtype=np.float32)
    left_wing.putalpha(Image.fromarray(np.tile((l_alpha * 255).astype(np.uint8), (h, 1)), mode="L"))
    base.alpha_composite(left_wing, (0, 0))

    right_wing = right_strip.resize((wing_w + fade_px, h), Image.Resampling.LANCZOS).convert("RGBA")
    r_alpha = np.linspace(0.55, 0.0, right_wing.width, dtype=np.float32)
    right_wing.putalpha(Image.fromarray(np.tile((r_alpha * 255).astype(np.uint8), (h, 1)), mode="L"))
    base.alpha_composite(right_wing, (w - right_wing.width, 0))

    hero_rgba = hero_scaled.convert("RGBA")
    hero_rgba.putalpha(Image.fromarray((mask * 255.0).astype(np.uint8), mode="L"))
    base.alpha_composite(hero_rgba, ((w - hero_w) // 2, 0))

    return base.convert("RGB")


def save_3layer_imagestack(
    stack_dir: Path,
    bg_raw: Image.Image,
    topshelf_raw: Image.Image,
    emblem: Image.Image,
    sizes: list[tuple[str, int, int]],
) -> None:
    write_json(
        stack_dir / "Contents.json",
        {
            "info": {"author": "xcode", "version": 1},
            "layers": [
                {"filename": "Front.imagestacklayer"},
                {"filename": "Middle.imagestacklayer"},
                {"filename": "Back.imagestacklayer"},
            ],
        },
    )
    for layer_name in ("Back", "Middle", "Front"):
        layer_dir = stack_dir / f"{layer_name}.imagestacklayer"
        write_json(layer_dir / "Contents.json", {"info": {"author": "xcode", "version": 1}})
        content_dir = layer_dir / "Content.imageset"
        content_dir.mkdir(parents=True, exist_ok=True)
        images_meta = []
        for scale, w, h in sizes:
            suffix = "" if scale == "1x" else f"@{scale}"
            fname = f"{layer_name.lower()}{suffix}.png"
            if layer_name == "Back":
                img = center_crop_resize(bg_raw, w, h).convert("RGB")
            elif layer_name == "Middle":
                img = make_middle_ribbon_layer(topshelf_raw, bg_raw, w, h)
            else:
                img = place_front_emblem(emblem, w, h, height_ratio=0.77)
            img.save(content_dir / fname, format="PNG")
            images_meta.append({"filename": fname, "idiom": "tv", "scale": scale})
        write_json(
            content_dir / "Contents.json",
            {"images": images_meta, "info": {"author": "xcode", "version": 1}},
        )


def composite_flat_icon(bg_raw: Image.Image, topshelf_raw: Image.Image, emblem: Image.Image, w: int, h: int) -> Image.Image:
    back = center_crop_resize(bg_raw, w, h).convert("RGBA")
    mid = make_middle_ribbon_layer(topshelf_raw, bg_raw, w, h)
    front = place_front_emblem(emblem, w, h, height_ratio=0.77)
    back.alpha_composite(mid)
    back.alpha_composite(front)
    return back.convert("RGB")


def save_brand_logo_imageset(emblem: Image.Image) -> None:
    logo_dir = XCASSETS / "BrandLogo3D.imageset"
    logo_dir.mkdir(parents=True, exist_ok=True)
    for fname, side in (("brand_logo_3d.png", 256), ("brand_logo_3d@2x.png", 512)):
        sq = place_front_emblem(emblem, side, side, height_ratio=0.86)
        sq.save(logo_dir / fname, format="PNG")
    write_json(
        logo_dir / "Contents.json",
        {
            "images": [
                {"filename": "brand_logo_3d.png", "idiom": "universal", "scale": "1x"},
                {"filename": "brand_logo_3d@2x.png", "idiom": "universal", "scale": "2x"},
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )


def main() -> None:
    bg_raw = Image.open(RAW_BG).convert("RGB")
    topshelf_raw = Image.open(RAW_TOPSHELF).convert("RGB")
    emblem = extract_clean_3d_emblem(RAW_EMBLEM)
    print(f"Extracted 3D emblem RGBA size: {emblem.size}")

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

    save_3layer_imagestack(BRAND / "App Icon.imagestack", bg_raw, topshelf_raw, emblem, [("1x", 400, 240), ("2x", 800, 480)])
    save_3layer_imagestack(BRAND / "App Icon - Large.imagestack", bg_raw, topshelf_raw, emblem, [("1x", 1280, 768)])

    top_shelf_dir = BRAND / "Top Shelf Image.imageset"
    top_shelf_dir.mkdir(parents=True, exist_ok=True)
    for w, h, fname in ((1920, 720, "top_shelf.png"), (3840, 1440, "top_shelf@2x.png")):
        build_top_shelf_banner(bg_raw, topshelf_raw, emblem, w, h).save(top_shelf_dir / fname, format="PNG")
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

    save_brand_logo_imageset(emblem)

    # Flattened fallback icons for IPA bundle
    for fname, w, h in (
        ("AppIcon.png", 400, 240),
        ("Icon.png", 400, 240),
        ("AppIcon400x240.png", 400, 240),
        ("AppIcon800x480.png", 800, 480),
        ("AppIcon1280x768.png", 1280, 768),
    ):
        composite_flat_icon(bg_raw, topshelf_raw, emblem, w, h).save(SOURCES / fname, format="PNG")

    # Save visual inspection previews in scratch
    PREVIEW_DIR.mkdir(parents=True, exist_ok=True)
    composite_flat_icon(bg_raw, topshelf_raw, emblem, 1280, 768).save(PREVIEW_DIR / "preview_3d_icon_1280x768.png")
    build_top_shelf_banner(bg_raw, topshelf_raw, emblem, 1920, 720).save(PREVIEW_DIR / "preview_3d_topshelf_1920x720.png")
    print("Generated 3D layered Apple TV brandassets, Top Shelf, BrandLogo3D, and previews successfully.")


if __name__ == "__main__":
    main()
