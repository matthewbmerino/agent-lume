#!/usr/bin/env python3
"""Build the README and marketing assets directly from the shipped Metal shader.

Pipeline:
  1. `agent-lume config show` -> the app's own palettes (single source of truth)
  2. Tools/DemoFrames renders every preset & v1.5.0 mode offscreen via Metal
  3. This script composites authentic dark/light macOS scenes, MacBook camera
     notch, terminal window, and macOS pointer arrow, then writes:
       - assets/presets.png  (7-preset catalog, 4-over-3)
       - assets/shapes.png   (4-feature v1.5.0 showcase: notch, window, pointer, Light Mode)
       - assets/demo.mp4     (25.2s full showcase across presets + v1.5.0 optics)
       - assets/demo.gif     (compact animated GIF for README)
       - optional --og-out   (1280x640 social share card)

Usage:
    python3 Tools/make_assets.py [--binary dist/agent-lume] [--og-out path/to/og.png]
"""

from __future__ import annotations

import argparse
import json
import math
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent
FONT_PATH = "/System/Library/Fonts/SFNS.ttf"
W, H = 1920, 1080
FPS = 30
WORDMARK = "agent-lume"

# MacBook Pro camera-housing geometry at 1920x1080.
NOTCH_W, NOTCH_H, NOTCH_R = 248, 46, 14
CORNER_R = 26
NOTCH_TEX_W, NOTCH_TEX_H, NOTCH_SCALE = 460, 150, 1.5
WIN_TEX_W, WIN_TEX_H = 1080, 520
WIN_X0, WIN_Y0 = (W - WIN_TEX_W) // 2, 260
PTR_SCALE = 1.85

# Brand/state catalog presets (presets.png)
PRESET_CAPTIONS = {
    "google": ("Antigravity / Gemini CLI", "Google spectrum"),
    "claude": ("Claude Code", "Anthropic terracotta"),
    "codex": ("Codex", "OpenAI indigo"),
    "grok": ("Grok Build", "eclipse monochrome"),
    "hermes": ("Hermes", "white and electric blue"),
    "approval": ("Approval needed", "bright yellow, waiting on you"),
    "error": ("Error state", "deep crimson alert, held longer"),
}
PRESET_ORDER = ["google", "claude", "codex", "grok", "hermes", "approval", "error"]

# v1.5.0 feature showcase tiles (shapes.png, 2x2 grid)
SHAPE_SLUGS = [
    ("shape-notch", "Camera-notch halo", "--shape notch", "google", "notch", False),
    ("shape-window", "Window-locked halo", "--display window", "hermes", "window", False),
    ("shape-pointer", "Pointer ribbon", "--shape pointer", "google", "pointer", False),
    ("shape-light", "Light Mode optics", "Automatic Appearance", "claude", "bezel", True),
]

# Full 25.2s demo video timeline (keeps exact sync with matthewmerino.com/agent-lume)
VIDEO_TIMELINE = [
    ("google", "Antigravity / Gemini CLI"),
    ("claude", "Claude Code"),
    ("codex", "Codex"),
    ("grok", "Grok Build"),
    ("hermes", "Hermes"),
    ("shape-notch", "Camera-notch halo"),
    ("shape-window", "Window-locked halo"),
    ("shape-pointer", "Pointer ribbon"),
    ("shape-light", "Light Mode optics"),
    ("greenlight", "Approval → Touch ID"),
    ("error", "Error state"),
]

BG_CENTER = (17, 21, 28)
BG_EDGE = (4, 5, 8)
BG_FLOOR = (2, 3, 5)
LIGHT_CENTER = (244, 246, 250)
LIGHT_EDGE = (224, 229, 238)
TEXT = (242, 245, 250)
SUBTEXT = (148, 156, 170)
MARK = (124, 132, 145)


def font(size: int, weight: str = "Regular") -> ImageFont.FreeTypeFont:
    face = ImageFont.truetype(FONT_PATH, size)
    try:
        face.set_variation_by_name(weight)
    except Exception:
        pass
    return face


def background(width: int = W, height: int = H, light: bool = False) -> Image.Image:
    mask = Image.radial_gradient("L").resize((width, height), Image.Resampling.LANCZOS)
    if light:
        return Image.composite(
            Image.new("RGB", (width, height), LIGHT_EDGE),
            Image.new("RGB", (width, height), LIGHT_CENTER),
            mask,
        )
    bg = Image.composite(
        Image.new("RGB", (width, height), BG_EDGE),
        Image.new("RGB", (width, height), BG_CENTER),
        mask,
    )
    floor = Image.linear_gradient("L").resize((width, height), Image.Resampling.LANCZOS)
    floor = floor.point(lambda v: int(v * 0.35))
    return Image.composite(Image.new("RGB", (width, height), BG_FLOOR), bg, floor)


def demo_pointer_offset_px(time_sec: float, duration_sec: float) -> tuple[float, float]:
    """Exact mirror of `demoPointerOffsetPx` in Tools/DemoFrames/main.swift."""
    p = max(0.0, min(1.0, time_sec / max(duration_sec, 0.1)))
    x = -220.0 + 440.0 * p
    y = math.sin(p * math.pi * 2.0) * 80.0
    return (x, y)


def draw_macos_cursor(img: Image.Image, tip_x: float, tip_y: float, scale: float = 1.0) -> None:
    """Draws an authentic macOS black arrow cursor with a crisp white outline."""
    # Standard macOS arrow polygon anchored at tip (0, 0)
    pts = [
        (0.0, 0.0),
        (0.0, 26.5),
        (6.4, 20.6),
        (10.6, 29.8),
        (14.6, 28.0),
        (10.4, 18.8),
        (18.8, 18.8),
    ]
    scaled_pts = [(tip_x + px * scale, tip_y + py * scale) for px, py in pts]
    draw = ImageDraw.Draw(img)
    # Soft drop shadow
    shadow = Image.new("RGBA", img.size, (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    sh_pts = [(x + 1.5 * scale, y + 2.5 * scale) for x, y in scaled_pts]
    sd.polygon(sh_pts, fill=(0, 0, 0, 120))
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=max(1.5, 2.2 * scale)))
    img.alpha_composite(shadow)

    # Crisp white outline + black fill
    draw = ImageDraw.Draw(img)
    outline_w = max(2, round(2.2 * scale))
    draw.polygon(scaled_pts, fill=(14, 15, 18, 255), outline=(255, 255, 255, 255), width=outline_w)


def draw_notch_overlay(img: Image.Image) -> None:
    """Draws the matte-black MacBook Pro camera housing at 1920x1080."""
    nd = ImageDraw.Draw(img)
    nx0, nx1 = W // 2 - NOTCH_W // 2, W // 2 + NOTCH_W // 2
    nd.rounded_rectangle((nx0, -NOTCH_R, nx1, NOTCH_H), radius=NOTCH_R, fill=(4, 5, 8, 255))
    cam_cx, cam_cy = W // 2, NOTCH_H // 2
    nd.ellipse((cam_cx - 6, cam_cy - 6, cam_cx + 6, cam_cy + 6), fill=(18, 22, 30, 255))
    nd.ellipse((cam_cx - 2, cam_cy - 2, cam_cx + 2, cam_cy + 2), fill=(44, 60, 88, 255))


def draw_video_terminal(img: Image.Image, light: bool = False) -> None:
    """Draws a minimal macOS terminal/editor window for the 1920x1080 video."""
    d = ImageDraw.Draw(img)
    x0, y0, x1, y1 = WIN_X0, WIN_Y0, WIN_X0 + WIN_TEX_W, WIN_Y0 + WIN_TEX_H
    if light:
        body, bar, border = (255, 255, 255, 245), (242, 244, 248, 255), (206, 212, 222, 255)
        code_muted, code_accent = (182, 190, 204, 255), (59, 130, 246, 220)
        code_green, code_amber = (16, 165, 115, 220), (217, 119, 87, 230)
    else:
        body, bar, border = (11, 13, 18, 245), (21, 24, 31, 255), (42, 48, 58, 255)
        code_muted, code_accent = (62, 70, 84, 255), (59, 130, 246, 210)
        code_green, code_amber = (16, 185, 129, 210), (245, 158, 11, 210)

    d.rounded_rectangle((x0, y0, x1, y1), radius=18, fill=body, outline=border, width=2)
    d.rounded_rectangle((x0 + 2, y0 + 2, x1 - 2, y0 + 44), radius=16, fill=bar)
    d.rectangle((x0 + 2, y0 + 26, x1 - 2, y0 + 44), fill=bar)
    for i, c in enumerate([(239, 68, 68), (245, 158, 11), (16, 185, 129)]):
        cx = x0 + 26 + i * 24
        d.ellipse((cx - 6, y0 + 17, cx + 6, y0 + 29), fill=c)

    lines = [
        (46, 86, 320, code_muted),
        (46, 122, 540, code_accent),
        (46, 158, 410, code_muted),
        (46, 194, 640, code_green),
        (46, 230, 290, code_muted),
        (46, 266, 510, code_amber),
        (46, 302, 440, code_muted),
        (46, 338, 250, code_muted),
    ]
    for lx, ly, lw, col in lines:
        d.rounded_rectangle((x0 + lx, y0 + ly, x0 + lx + lw, y0 + ly + 13), radius=6, fill=col)


def draw_light_menubar(img: Image.Image) -> None:
    d = ImageDraw.Draw(img)
    d.rectangle((0, 0, W, NOTCH_H), fill=(238, 241, 246, 245))
    d.line((0, NOTCH_H, W, NOTCH_H), fill=(210, 216, 226, 255), width=1)
    d.text((48, 13), "File    Edit    View    Window", font=font(20, "Medium"), fill=(58, 64, 76))
    d.text((W - 48, 13), "9:41", font=font(20, "Semibold"), fill=(48, 54, 64), anchor="ra")


def load_all_items(binary: Path) -> list[dict]:
    raw = subprocess.run(
        [str(binary), "config", "show"], capture_output=True, text=True, check=True
    ).stdout
    config = json.loads(raw)
    presets = config["presets"]

    def colors_for(key: str) -> list[str]:
        actual = "antigravity" if key == "google" else key
        preset = presets.get(actual)
        if preset is None:
            sys.exit(f"preset missing from config: {actual}")
        return preset["colors"]

    items: list[dict] = []
    # 7 standard bezel presets
    for slug in PRESET_ORDER:
        key = "antigravity" if slug == "google" else slug
        preset = presets[key]
        title, subtitle = PRESET_CAPTIONS[slug]
        items.append(
            {
                "slug": slug,
                "name": title,
                "subtitle": subtitle,
                "colors": preset["colors"],
                "duration": preset["durationMs"] / 1000.0,
                "shape": "bezel",
                "lightMode": False,
            }
        )

    # 4 v1.5.0 feature showcase items (shapes.png + demo video)
    for slug, name, subtitle, color_key, shape, is_light in SHAPE_SLUGS:
        entry: dict = {
            "slug": slug,
            "name": name,
            "subtitle": subtitle,
            "colors": colors_for(color_key),
            "duration": 2.4 if shape != "bezel" else 2.2,
            "shape": shape,
            "lightMode": is_light,
        }
        if shape == "notch":
            entry["renderWidth"] = NOTCH_TEX_W
            entry["renderHeight"] = NOTCH_TEX_H
            entry["scale"] = NOTCH_SCALE
        elif shape == "window":
            entry["renderWidth"] = WIN_TEX_W
            entry["renderHeight"] = WIN_TEX_H
        elif shape == "pointer":
            entry["scale"] = PTR_SCALE
        items.append(entry)

    # Touch ID greenlight morph (video)
    items.append(
        {
            "slug": "greenlight",
            "name": "Approval → Touch ID",
            "subtitle": "amber hold to emerald wave",
            "colors": colors_for("approval"),
            "duration": 2.4,
            "shape": "bezel",
            "lightMode": False,
            "greenlight": True,
        }
    )
    return items


def run(cmd: list[str]) -> None:
    print("  $", " ".join(cmd))
    subprocess.run(cmd, check=True)


# MARK: - Catalog mockup renderer

def make_mockup_screen(
    screen_w: int,
    screen_h: int,
    tile_scale: float,
    aura_img: Image.Image,
    shape: str = "bezel",
    light: bool = False,
    pointer_time: tuple[float, float] | None = None,
) -> Image.Image:
    """Renders one authentic MacBook screen tile with menu bar, window, dock, and aura."""
    def sc(value: float) -> int:
        return max(1, round(value * tile_scale))

    screen = Image.new("RGBA", (screen_w, screen_h))
    sd = ImageDraw.Draw(screen)

    # Desktop wallpaper
    for y in range(screen_h):
        t = y / max(screen_h - 1, 1)
        if light:
            c = (
                int(240 + (222 - 240) * t),
                int(243 + (228 - 243) * t),
                int(249 + (239 - 249) * t),
                255,
            )
        else:
            c = (
                int(12 + (6 - 12) * t),
                int(16 + (8 - 16) * t),
                int(23 + (11 - 23) * t),
                255,
            )
        sd.line((0, y, screen_w, y), fill=c)

    if not light:
        for cx, cy, color, alpha in (
            (0.26, 0.20, (52, 57, 67), 55),
            (0.78, 0.82, (38, 42, 50), 45),
        ):
            blob = Image.new("RGBA", (screen_w, screen_h), (0, 0, 0, 0))
            bd = ImageDraw.Draw(blob)
            radius = int(min(screen_w, screen_h) * 0.55)
            bd.ellipse(
                (
                    int(cx * screen_w) - radius,
                    int(cy * screen_h) - radius,
                    int(cx * screen_w) + radius,
                    int(cy * screen_h) + radius,
                ),
                fill=color + (alpha,),
            )
            blob = blob.filter(ImageFilter.GaussianBlur(radius=min(screen_w, screen_h) * 0.16))
            screen.alpha_composite(blob)

    sd = ImageDraw.Draw(screen)
    notch_h_tile = round(NOTCH_H * screen_h / H)
    menu_h = max(sc(15), notch_h_tile)
    if light:
        sd.rectangle((0, 0, screen_w, menu_h), fill=(242, 245, 250, 240))
        sd.line((0, menu_h, screen_w, menu_h), fill=(210, 216, 226, 255))
        menu_txt, menu_time, dot_col = (72, 78, 90), (48, 54, 66), (110, 118, 130, 255)
    else:
        sd.rectangle((0, 0, screen_w, menu_h), fill=(26, 30, 37, 255))
        sd.line((0, menu_h, screen_w, menu_h), fill=(44, 49, 58, 255))
        menu_txt, menu_time, dot_col = (150, 156, 166), (185, 191, 201), (160, 166, 176, 255)

    sd.rounded_rectangle((sc(12), sc(4), sc(18), sc(10)), radius=sc(1.5), fill=dot_col)
    dot_size = sc(4)
    for dot in range(3):
        dx = screen_w - sc(16) - dot * sc(12)
        sd.ellipse((dx, sc(6), dx + dot_size, sc(6) + dot_size), fill=dot_col)
    sd.text((sc(26), sc(3)), "File   Edit   View", font=font(sc(9), "Regular"), fill=menu_txt)
    sd.text((screen_w - sc(56), sc(3)), "9:41", font=font(sc(9), "Medium"), fill=menu_time, anchor="ra")

    # Terminal / editor window
    win_w, win_h = sc(430), sc(182)
    win_x = (screen_w - win_w) // 2
    win_y = sc(66)
    if light:
        w_bg, w_bar, w_out = (255, 255, 255, 255), (242, 244, 248, 255), (206, 212, 222, 255)
        b_muted, b_blue, b_green, b_amber = (194, 200, 212), (59, 130, 246), (16, 165, 115), (217, 119, 87)
    else:
        w_bg, w_bar, w_out = (9, 11, 15, 255), (20, 23, 29, 255), (34, 39, 47, 255)
        b_muted, b_blue, b_green, b_amber = (70, 78, 92), (59, 130, 246), (16, 185, 129), (245, 158, 11)

    sd.rounded_rectangle((win_x, win_y, win_x + win_w, win_y + win_h), radius=sc(8), fill=w_bg, outline=w_out, width=1)
    sd.rounded_rectangle((win_x + 1, win_y + 1, win_x + win_w - 1, win_y + sc(17)), radius=sc(7), fill=w_bar)
    sd.rectangle((win_x + 1, win_y + sc(10), win_x + win_w - 1, win_y + sc(17)), fill=w_bar)
    for dot, color in enumerate([(239, 68, 68), (245, 158, 11), (16, 185, 129)]):
        sd.ellipse(
            (win_x + sc(10) + dot * sc(10), win_y + sc(6), win_x + sc(14) + dot * sc(10), win_y + sc(10)),
            fill=color,
        )
    bars = [
        (20, 34, 180, b_muted), (20, 48, 260, b_blue), (20, 62, 210, b_muted),
        (20, 76, 300, b_green), (20, 90, 150, b_muted), (20, 104, 240, b_amber),
        (20, 118, 200, b_muted), (20, 132, 120, b_muted),
    ]
    for bx, by, bw, color in bars:
        sd.rounded_rectangle(
            (win_x + sc(bx), win_y + sc(by), win_x + sc(bx + bw), win_y + sc(by + 5)),
            radius=sc(2.5), fill=color,
        )

    # Dock
    dock_w, dock_h = sc(210), sc(18)
    dock_x = (screen_w - dock_w) // 2
    dock_y = screen_h - dock_h - sc(8)
    d_fill = (242, 245, 250, 235) if light else (24, 28, 35, 255)
    d_out = (206, 212, 222, 255) if light else (52, 58, 68, 255)
    sd.rounded_rectangle((dock_x, dock_y, dock_x + dock_w, dock_y + dock_h), radius=sc(9), fill=d_fill, outline=d_out, width=1)
    for icon, color in enumerate([(120, 128, 142), (59, 130, 246), (16, 185, 129), (245, 158, 11), (239, 68, 68)]):
        ix = dock_x + sc(22) + icon * sc(38)
        sd.rounded_rectangle((ix, dock_y + sc(4), ix + sc(9), dock_y + sc(13)), radius=sc(2.2), fill=color + (255,))

    # Composite the Metal aura according to shape
    if shape == "notch":
        nw = round(NOTCH_TEX_W * screen_w / W)
        nh = round(NOTCH_TEX_H * screen_h / H)
        aura_resized = aura_img.resize((nw, nh), Image.Resampling.LANCZOS)
        screen.alpha_composite(aura_resized, ((screen_w - nw) // 2, 0))
    elif shape == "window":
        aura_resized = aura_img.resize((win_w, win_h), Image.Resampling.LANCZOS)
        screen.alpha_composite(aura_resized, (win_x, win_y))
    else:
        aura_resized = aura_img.resize((screen_w, screen_h), Image.Resampling.LANCZOS)
        screen.alpha_composite(aura_resized)

    if shape == "pointer" and pointer_time is not None:
        ox, oy = demo_pointer_offset_px(pointer_time[0], pointer_time[1])
        tip_x = (W * 0.5 + ox) * (screen_w / W)
        tip_y = (H * 0.5 - oy) * (screen_h / H)
        draw_macos_cursor(screen, tip_x, tip_y, scale=max(0.55, tile_scale * 0.85))

    return screen


def frame_macbook(screen: Image.Image, frame_w: int, frame_h: int, bezel: int, tile_scale: float) -> Image.Image:
    def sc(value: float) -> int:
        return max(1, round(value * tile_scale))

    screen_w, screen_h = screen.size
    screen_mask = Image.new("L", (screen_w, screen_h), 0)
    ImageDraw.Draw(screen_mask).rounded_rectangle((0, 0, screen_w - 1, screen_h - 1), radius=sc(10), fill=255)

    frame = Image.new("RGBA", (frame_w, frame_h), (0, 0, 0, 0))
    fd = ImageDraw.Draw(frame)
    fd.rounded_rectangle(
        (0, 0, frame_w - 1, frame_h - 1),
        radius=sc(16), fill=(10, 12, 16, 255), outline=(58, 64, 76, 255), width=1,
    )
    fd.line((sc(18), 1, frame_w - sc(18), 1), fill=(76, 82, 94, 255))
    frame.paste(screen, (bezel, bezel), screen_mask)

    notch_w_tile = round(NOTCH_W * screen_w / W)
    notch_h_tile = round(NOTCH_H * screen_h / H)
    notch_r_tile = max(3, round(NOTCH_R * screen_h / H))
    nx0 = frame_w // 2 - notch_w_tile // 2
    nx1 = frame_w // 2 + notch_w_tile // 2
    ny1 = bezel + notch_h_tile
    fd.rounded_rectangle((nx0, 2, nx1, ny1), radius=notch_r_tile, fill=(10, 12, 16, 255))
    fd.rectangle((nx0, 2, nx1, bezel + notch_r_tile), fill=(10, 12, 16, 255))
    cam_cx, cam_cy = frame_w // 2, bezel + notch_h_tile // 2 - 1
    fd.ellipse((cam_cx - 2, cam_cy - 2, cam_cx + 2, cam_cy + 2), fill=(22, 26, 36, 255))
    fd.point((cam_cx, cam_cy), fill=(52, 68, 96, 255))
    return frame


def peak_frame(frames_dir: Path, slug: str) -> tuple[Image.Image, int, int]:
    files = sorted((frames_dir / slug).glob("frame_*.png"))
    if not files:
        sys.exit(f"no frames rendered for {slug}")
    idx = len(files) // 2
    return Image.open(files[idx]).convert("RGBA"), idx, len(files)


def make_presets_sheet(items_by_slug: dict[str, dict], frames_dir: Path, out_path: Path) -> None:
    """Seven Mac screens, one per preset, laid out as a 4-over-3 catalog page."""
    sheet_w, sheet_h = 2400, 846
    frame_w, frame_h, bezel = 540, 303, 9
    tile_scale = frame_w / 730.0
    screen_w, screen_h = frame_w - 2 * bezel, frame_h - 2 * bezel

    sheet = background(sheet_w, sheet_h).convert("RGBA")
    draw = ImageDraw.Draw(sheet)
    gap_x, row_gap, start_y = 32, 82, 52

    for index, slug in enumerate(PRESET_ORDER):
        preset = items_by_slug[slug]
        aura, _, _ = peak_frame(frames_dir, slug)
        screen = make_mockup_screen(screen_w, screen_h, tile_scale, aura, shape="bezel", light=False)
        frame = frame_macbook(screen, frame_w, frame_h, bezel, tile_scale)

        row, col = divmod(index, 4)
        cols = 4 if row == 0 else 3
        row_w = cols * frame_w + (cols - 1) * gap_x
        x = (sheet_w - row_w) // 2 + col * (frame_w + gap_x)
        y = start_y + row * (frame_h + row_gap)
        sheet.paste(frame, (x, y), frame)

        draw.text(
            (x + frame_w // 2, y + frame_h + max(1, round(28 * tile_scale))),
            preset["name"],
            font=font(max(1, round(38 * tile_scale)), "Semibold"),
            fill=(240, 243, 248),
            anchor="ma",
        )

    sheet.convert("RGB").save(out_path)


def make_shapes_sheet(items_by_slug: dict[str, dict], frames_dir: Path, out_path: Path) -> None:
    """Four Mac screens in a 2x2 showcase of v1.5.0 optical shapes & Light Mode."""
    sheet_w, sheet_h = 2000, 1264
    frame_w, frame_h, bezel = 860, 484, 12
    tile_scale = frame_w / 730.0
    screen_w, screen_h = frame_w - 2 * bezel, frame_h - 2 * bezel

    sheet = background(sheet_w, sheet_h).convert("RGBA")
    draw = ImageDraw.Draw(sheet)
    gap_x, row_gap, start_y = 64, 130, 54

    for index, (slug, title, subtitle, _, shape, is_light) in enumerate(SHAPE_SLUGS):
        item = items_by_slug[slug]
        aura, idx, total = peak_frame(frames_dir, slug)
        ptr_t = ((idx / FPS) if total > 1 else item["duration"] * 0.48, item["duration"]) if shape == "pointer" else None
        screen = make_mockup_screen(screen_w, screen_h, tile_scale, aura, shape=shape, light=is_light, pointer_time=ptr_t)
        frame = frame_macbook(screen, frame_w, frame_h, bezel, tile_scale)

        row, col = divmod(index, 2)
        row_w = 2 * frame_w + gap_x
        x = (sheet_w - row_w) // 2 + col * (frame_w + gap_x)
        y = start_y + row * (frame_h + row_gap)
        sheet.paste(frame, (x, y), frame)

        draw.text(
            (x + frame_w // 2, y + frame_h + 22),
            title,
            font=font(32, "Semibold"),
            fill=(242, 245, 250),
            anchor="ma",
        )
        draw.text(
            (x + frame_w // 2, y + frame_h + 62),
            subtitle,
            font=font(21, "Regular"),
            fill=(146, 154, 168),
            anchor="ma",
        )

    sheet.convert("RGB").save(out_path)


def make_og_image(presets_sheet_path: Path, out_path: Path) -> None:
    """Renders a crisp 1280x640 Open Graph social share card from the fresh seamless presets."""
    og_w, og_h = 1280, 640
    og = background(og_w, og_h).convert("RGBA")
    draw = ImageDraw.Draw(og)

    draw.text((og_w // 2, 82), "agent-lume", font=font(56, "Semibold"), fill=(246, 248, 252), anchor="mm")
    draw.text(
        (og_w // 2, 134),
        "Bezel, camera notch, window & pointer glow for AI agents on macOS",
        font=font(23, "Regular"),
        fill=(158, 166, 180),
        anchor="mm",
    )

    sheet = Image.open(presets_sheet_path).convert("RGBA")
    target_w = 1180
    target_h = round(sheet.height * target_w / sheet.width)
    sheet_small = sheet.resize((target_w, target_h), Image.Resampling.LANCZOS)
    og.paste(sheet_small, ((og_w - target_w) // 2, 178), sheet_small)
    og.convert("RGB").save(out_path)


def composite_video_frame(
    aura_path: Path,
    item: dict,
    frame_idx: int,
    bg_dark: Image.Image,
    bg_light: Image.Image,
) -> Image.Image:
    shape = item["shape"]
    is_light = item.get("lightMode", False)
    aura = Image.open(aura_path).convert("RGBA")

    img = (bg_light if is_light else bg_dark).convert("RGBA")
    if is_light:
        draw_light_menubar(img)
        draw_video_terminal(img, light=True)
    elif shape == "window":
        draw_video_terminal(img, light=False)

    if shape == "notch":
        img.alpha_composite(aura, ((W - NOTCH_TEX_W) // 2, 0))
    elif shape == "window":
        img.alpha_composite(aura, (WIN_X0, WIN_Y0))
    else:
        img.alpha_composite(aura)

    if shape == "pointer":
        ox, oy = demo_pointer_offset_px(frame_idx / FPS, item["duration"])
        draw_macos_cursor(img, W * 0.5 + ox, H * 0.5 - oy, scale=1.35)

    draw_notch_overlay(img)
    return img.convert("RGB")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", default=str(ROOT / "dist" / "agent-lume"))
    parser.add_argument("--keep-frames", action="store_true")
    parser.add_argument("--sheet-only", action="store_true")
    parser.add_argument("--og-out", default=None, help="Optional 1280x640 OG card output path")
    args = parser.parse_args()

    binary = Path(args.binary)
    if not binary.exists():
        sys.exit(f"build first: {binary} not found")

    assets = ROOT / "assets"
    assets.mkdir(exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="agent-lume-demo-"))
    frames_dir = work / "frames"
    labeled_dir = work / "labeled"
    labeled_dir.mkdir(parents=True)

    items = load_all_items(binary)
    items_by_slug = {it["slug"]: it for it in items}
    presets_json = work / "presets.json"
    presets_json.write_text(json.dumps(items, indent=2))
    print(f"items: {', '.join(it['slug'] for it in items)}")

    renderer = work / "demo-frames"
    run(
        [
            "swiftc", "-O",
            str(ROOT / "Tools" / "DemoFrames" / "main.swift"),
            "-framework", "Metal",
            "-framework", "CoreGraphics",
            "-framework", "ImageIO",
            "-o", str(renderer),
        ]
    )
    render_args = [
        str(renderer),
        "--repo", str(ROOT),
        "--out", str(frames_dir),
        "--presets", str(presets_json),
        "--width", str(W),
        "--height", str(H),
        "--fps", str(FPS),
        "--notch-width", str(NOTCH_W),
        "--notch-height", str(NOTCH_H),
        "--notch-radius", str(NOTCH_R),
        "--corner-radius", str(CORNER_R),
    ]
    if args.sheet_only:
        render_args.append("--stills")
    run(render_args)

    make_presets_sheet(items_by_slug, frames_dir, assets / "presets.png")
    make_shapes_sheet(items_by_slug, frames_dir, assets / "shapes.png")
    if args.og_out:
        make_og_image(assets / "presets.png", Path(args.og_out))

    if args.sheet_only:
        shutil.rmtree(work, ignore_errors=True)
        return

    bg_dark = background(light=False)
    bg_light = background(light=True)
    frame_num = 0
    cursor_sec = 0.0
    print("video segments:")

    for slug, label in VIDEO_TIMELINE:
        item = items_by_slug[slug]
        files = sorted((frames_dir / slug).glob("frame_*.png"))
        if not files:
            sys.exit(f"no frames rendered for {slug}")
        print(f"  [{cursor_sec:4.1f}, '{label}'],  // {len(files)} frames")
        for idx, aura_path in enumerate(files):
            out = composite_video_frame(aura_path, item, idx, bg_dark, bg_light)
            out.save(labeled_dir / f"{frame_num:04d}.png")
            frame_num += 1
        cursor_sec += len(files) / FPS

    print(f"composited {frame_num} frames ({cursor_sec:.1f}s)")

    run(
        [
            "ffmpeg", "-y", "-loglevel", "error",
            "-framerate", str(FPS),
            "-i", str(labeled_dir / "%04d.png"),
            "-c:v", "libx264", "-preset", "slow", "-crf", "18",
            "-pix_fmt", "yuv420p", "-movflags", "+faststart",
            str(assets / "demo.mp4"),
        ]
    )
    run(
        [
            "ffmpeg", "-y", "-loglevel", "error",
            "-framerate", str(FPS), "-ss", "0.3",
            "-i", str(labeled_dir / "%04d.png"),
            "-vf", "fps=10,scale=840:-1:flags=lanczos,split[s0][s1];[s0]palettegen=max_colors=144:stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle",
            "-loop", "0",
            str(assets / "demo.gif"),
        ]
    )

    for name in ("presets.png", "shapes.png", "demo.mp4", "demo.gif"):
        path = assets / name
        print(f"  {name:<11} {path.stat().st_size / 1_000_000:.2f} MB")

    if args.keep_frames:
        print(f"frames kept in {work}")
    else:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
