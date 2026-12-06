#!/usr/bin/env python3
"""Build streamlined README and marketing assets directly from the shipped Metal shader.

Starring Antigravity (Google spectrum) and Hermes (electric blue & white) — one
iconic example per capability, zero redundant border parades:

  - assets/hero.png   (single 2x2 showcase: Screen edge, Camera notch, Active window, Light Mode)
  - assets/demo.mp4   (60 fps seamless 7-beat loop with smooth 0.35s cross-dissolves)
  - assets/demo.gif   (compact animated GIF for README)
  - optional --og-out (1280x640 iconic single-subject notch-crown social share card)
  - optional --studio-window (adds Beat 7: the real 2x Retina Mac Studio window)

Usage:
    python3 Tools/make_assets.py [--binary dist/agent-lume] [--og-out path/to/og.png] \
        [--studio-window ../agent-lume-pro/site/assets/studio-window.png] \
        [--poster-out path/poster.jpg] [--still-out path/beat7.jpg]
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
MONO_PATH = "/System/Library/Fonts/SFNSMono.ttf"
W, H = 1920, 1080
FPS = 60
CROSSFADE_SEC = 0.35  # silky ease-in-out cross-dissolve between every beat (and across the loop seam)

# MacBook Pro camera-housing geometry at 1920x1080.
NOTCH_W, NOTCH_H, NOTCH_R = 248, 46, 14
CORNER_R = 26
NOTCH_TEX_W, NOTCH_TEX_H, NOTCH_SCALE = 460, 150, 1.5
WIN_TEX_W, WIN_TEX_H = 1080, 520
WIN_X0, WIN_Y0 = (W - WIN_TEX_W) // 2, 260
PTR_SCALE = 1.9

# Single 2x2 GitHub README hero showcase (one capability per tile)
HERO_TILES = [
    ("bezel-agy", "Screen edge", "Antigravity · full bezel", "antigravity", "bezel", False),
    ("notch-agy", "Camera notch", "--shape notch", "antigravity", "notch", False),
    ("window-hermes", "Active window", "Hermes · --display window", "hermes", "window", False),
    ("light-agy", "Light Mode", "Automatic macOS Appearance", "antigravity", "bezel", True),
]

# Seamless looping video (15.15s net — 17.6s gross minus 7 × 0.35s cross-dissolves at 60 fps)
# Only ONE visual variable changes at a time for effortless flow:
#   Antigravity bezel -> Antigravity notch -> Hermes window -> Hermes pointer
#   -> Approval -> Error -> the real Mac Studio -> loops back!
VIDEO_BEATS = [
    ("bezel-agy", "Screen edge", 2.5),
    ("notch-agy", "Camera notch", 2.4),
    ("window-hermes", "Active window", 2.5),
    ("pointer-hermes", "Pointer ribbon", 2.5),
    ("greenlight", "Waiting for approval", 2.7),
    ("error", "Error state", 2.2),
]

# Beat 7, only when `--studio-window` points at a capture of the real window:
# the crisp 2x Retina Mac Studio UI centred on the obsidian desktop, breathing
# with a calm Antigravity bezel glow so it still belongs to the light.
STUDIO_BEAT = ("studio-ui", "Native Mac Studio", 2.8)
STUDIO_WINDOW_WIDTH = 1120
STUDIO_WINDOW_TOP = 118
STUDIO_GLOW_BASE = 0.40
STUDIO_GLOW_SWING = 0.18

BG_CENTER = (17, 21, 28)
BG_EDGE = (4, 5, 8)
BG_FLOOR = (2, 3, 5)


def font(size: int, weight: str = "Regular", mono: bool = False) -> ImageFont.FreeTypeFont:
    path = MONO_PATH if mono and Path(MONO_PATH).exists() else FONT_PATH
    face = ImageFont.truetype(path, size)
    try:
        face.set_variation_by_name(weight)
    except Exception:
        pass
    return face


def background(width: int = W, height: int = H) -> Image.Image:
    mask = Image.radial_gradient("L").resize((width, height), Image.Resampling.LANCZOS)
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
    pts = [
        (0.0, 0.0), (0.0, 26.5), (6.4, 20.6), (10.6, 29.8),
        (14.6, 28.0), (10.4, 18.8), (18.8, 18.8),
    ]
    scaled_pts = [(tip_x + px * scale, tip_y + py * scale) for px, py in pts]
    shadow = Image.new("RGBA", img.size, (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    sd.polygon([(x + 1.5 * scale, y + 2.5 * scale) for x, y in scaled_pts], fill=(0, 0, 0, 120))
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=max(1.5, 2.2 * scale)))
    img.alpha_composite(shadow)

    draw = ImageDraw.Draw(img)
    outline_w = max(2, round(2.2 * scale))
    draw.polygon(scaled_pts, fill=(14, 15, 18, 255), outline=(255, 255, 255, 255), width=outline_w)


def draw_notch_overlay(img: Image.Image) -> None:
    nd = ImageDraw.Draw(img)
    nx0, nx1 = W // 2 - NOTCH_W // 2, W // 2 + NOTCH_W // 2
    nd.rounded_rectangle((nx0, -NOTCH_R, nx1, NOTCH_H), radius=NOTCH_R, fill=(4, 5, 8, 255))
    cam_cx, cam_cy = W // 2, NOTCH_H // 2
    nd.ellipse((cam_cx - 6, cam_cy - 6, cam_cx + 6, cam_cy + 6), fill=(18, 22, 30, 255))
    nd.ellipse((cam_cx - 2, cam_cy - 2, cam_cx + 2, cam_cy + 2), fill=(44, 60, 88, 255))


def draw_video_terminal(img: Image.Image) -> None:
    d = ImageDraw.Draw(img)
    x0, y0, x1, y1 = WIN_X0, WIN_Y0, WIN_X0 + WIN_TEX_W, WIN_Y0 + WIN_TEX_H
    d.rounded_rectangle((x0, y0, x1, y1), radius=18, fill=(11, 13, 18, 245), outline=(42, 48, 58, 255), width=2)
    d.rounded_rectangle((x0 + 2, y0 + 2, x1 - 2, y0 + 44), radius=16, fill=(21, 24, 31, 255))
    d.rectangle((x0 + 2, y0 + 26, x1 - 2, y0 + 44), fill=(21, 24, 31, 255))
    for i, c in enumerate([(239, 68, 68), (245, 158, 11), (16, 185, 129)]):
        cx = x0 + 26 + i * 24
        d.ellipse((cx - 6, y0 + 17, cx + 6, y0 + 29), fill=c)

    lines = [
        (46, 86, 320, (62, 70, 84, 255)),
        (46, 122, 540, (59, 130, 246, 210)),
        (46, 158, 410, (62, 70, 84, 255)),
        (46, 194, 640, (16, 185, 129, 210)),
        (46, 230, 290, (62, 70, 84, 255)),
        (46, 266, 510, (245, 158, 11, 210)),
        (46, 302, 440, (62, 70, 84, 255)),
        (46, 338, 250, (62, 70, 84, 255)),
    ]
    for lx, ly, lw, col in lines:
        d.rounded_rectangle((x0 + lx, y0 + ly, x0 + lx + lw, y0 + ly + 13), radius=6, fill=col)


def load_render_items(binary: Path) -> list[dict]:
    raw = subprocess.run(
        [str(binary), "config", "show"], capture_output=True, text=True, check=True
    ).stdout
    presets = json.loads(raw)["presets"]

    def colors_for(key: str) -> list[str]:
        preset = presets.get(key)
        if preset is None:
            sys.exit(f"preset missing from config: {key}")
        return preset["colors"]

    return [
        {
            "slug": "bezel-agy",
            "name": "Screen edge",
            "subtitle": "Antigravity spectrum",
            "colors": colors_for("antigravity"),
            "duration": 2.5,
            "shape": "bezel",
            "lightMode": False,
        },
        {
            "slug": "notch-agy",
            "name": "Camera notch",
            "subtitle": "--shape notch",
            "colors": colors_for("antigravity"),
            "duration": 2.4,
            "shape": "notch",
            "lightMode": False,
            "renderWidth": NOTCH_TEX_W,
            "renderHeight": NOTCH_TEX_H,
            "scale": NOTCH_SCALE,
        },
        {
            "slug": "window-hermes",
            "name": "Active window",
            "subtitle": "--display window",
            "colors": colors_for("hermes"),
            "duration": 2.5,
            "shape": "window",
            "lightMode": False,
            "renderWidth": WIN_TEX_W,
            "renderHeight": WIN_TEX_H,
        },
        {
            "slug": "pointer-hermes",
            "name": "Pointer ribbon",
            "subtitle": "--shape pointer",
            "colors": colors_for("hermes"),
            "duration": 2.5,
            "shape": "pointer",
            "lightMode": False,
            "scale": PTR_SCALE,
        },
        {
            "slug": "light-agy",
            "name": "Light Mode",
            "subtitle": "Automatic macOS Appearance",
            "colors": colors_for("antigravity"),
            "duration": 2.2,
            "shape": "bezel",
            "lightMode": True,
        },
        {
            "slug": "greenlight",
            "name": "Waiting for approval",
            "subtitle": "amber hold to emerald wave",
            "colors": colors_for("approval"),
            "duration": 2.7,
            "shape": "bezel",
            "lightMode": False,
            "greenlight": True,
        },
        {
            "slug": "error",
            "name": "Error state",
            "subtitle": "deep crimson recoil",
            "colors": colors_for("error"),
            "duration": 2.2,
            "shape": "bezel",
            "lightMode": False,
            "motionStyle": 2,
        },
    ]


def run(cmd: list[str]) -> None:
    print("  $", " ".join(cmd))
    subprocess.run(cmd, check=True)


def make_mockup_screen(
    screen_w: int,
    screen_h: int,
    tile_scale: float,
    aura_img: Image.Image,
    shape: str = "bezel",
    light: bool = False,
) -> Image.Image:
    def sc(value: float) -> int:
        return max(1, round(value * tile_scale))

    screen = Image.new("RGBA", (screen_w, screen_h))
    sd = ImageDraw.Draw(screen)

    for y in range(screen_h):
        t = y / max(screen_h - 1, 1)
        if light:
            c = (int(240 + (222 - 240) * t), int(243 + (228 - 243) * t), int(249 + (239 - 249) * t), 255)
        else:
            c = (int(12 + (6 - 12) * t), int(16 + (8 - 16) * t), int(23 + (11 - 23) * t), 255)
        sd.line((0, y, screen_w, y), fill=c)

    if not light:
        for cx, cy, color, alpha in ((0.26, 0.20, (52, 57, 67), 55), (0.78, 0.82, (38, 42, 50), 45)):
            blob = Image.new("RGBA", (screen_w, screen_h), (0, 0, 0, 0))
            bd = ImageDraw.Draw(blob)
            radius = int(min(screen_w, screen_h) * 0.55)
            bd.ellipse(
                (int(cx * screen_w) - radius, int(cy * screen_h) - radius, int(cx * screen_w) + radius, int(cy * screen_h) + radius),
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

    win_w, win_h = sc(430), sc(182)
    win_x, win_y = (screen_w - win_w) // 2, sc(66)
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
    for bx, by, bw, color in [
        (20, 34, 180, b_muted), (20, 48, 260, b_blue), (20, 62, 210, b_muted),
        (20, 76, 300, b_green), (20, 90, 150, b_muted), (20, 104, 240, b_amber),
        (20, 118, 200, b_muted), (20, 132, 120, b_muted),
    ]:
        sd.rounded_rectangle(
            (win_x + sc(bx), win_y + sc(by), win_x + sc(bx + bw), win_y + sc(by + 5)),
            radius=sc(2.5), fill=color,
        )

    dock_w, dock_h = sc(210), sc(18)
    dock_x, dock_y = (screen_w - dock_w) // 2, screen_h - dock_h - sc(8)
    d_fill = (242, 245, 250, 235) if light else (24, 28, 35, 255)
    d_out = (206, 212, 222, 255) if light else (52, 58, 68, 255)
    sd.rounded_rectangle((dock_x, dock_y, dock_x + dock_w, dock_y + dock_h), radius=sc(9), fill=d_fill, outline=d_out, width=1)
    for icon, color in enumerate([(120, 128, 142), (59, 130, 246), (16, 185, 129), (245, 158, 11), (239, 68, 68)]):
        ix = dock_x + sc(22) + icon * sc(38)
        sd.rounded_rectangle((ix, dock_y + sc(4), ix + sc(9), dock_y + sc(13)), radius=sc(2.2), fill=color + (255,))

    if shape == "notch":
        nw = round(NOTCH_TEX_W * screen_w / W)
        nh = round(NOTCH_TEX_H * screen_h / H)
        screen.alpha_composite(aura_img.resize((nw, nh), Image.Resampling.LANCZOS), ((screen_w - nw) // 2, 0))
    elif shape == "window":
        screen.alpha_composite(aura_img.resize((win_w, win_h), Image.Resampling.LANCZOS), (win_x, win_y))
    else:
        screen.alpha_composite(aura_img.resize((screen_w, screen_h), Image.Resampling.LANCZOS))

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
    nx0, nx1, ny1 = frame_w // 2 - notch_w_tile // 2, frame_w // 2 + notch_w_tile // 2, bezel + notch_h_tile
    fd.rounded_rectangle((nx0, 2, nx1, ny1), radius=notch_r_tile, fill=(10, 12, 16, 255))
    fd.rectangle((nx0, 2, nx1, bezel + notch_r_tile), fill=(10, 12, 16, 255))
    cam_cx, cam_cy = frame_w // 2, bezel + notch_h_tile // 2 - 1
    fd.ellipse((cam_cx - 2, cam_cy - 2, cam_cx + 2, cam_cy + 2), fill=(22, 26, 36, 255))
    fd.point((cam_cx, cam_cy), fill=(52, 68, 96, 255))
    return frame


def peak_frame(frames_dir: Path, slug: str) -> Image.Image:
    files = sorted((frames_dir / slug).glob("frame_*.png"))
    if not files:
        sys.exit(f"no frames rendered for {slug}")
    return Image.open(files[len(files) // 2]).convert("RGBA")


def make_hero_sheet(frames_dir: Path, out_path: Path) -> None:
    """Single clean 2x2 hero image: Screen edge, Camera notch, Active window, Light Mode."""
    sheet_w, sheet_h = 2000, 1264
    frame_w, frame_h, bezel = 860, 484, 12
    tile_scale = frame_w / 730.0
    screen_w, screen_h = frame_w - 2 * bezel, frame_h - 2 * bezel

    sheet = background(sheet_w, sheet_h).convert("RGBA")
    draw = ImageDraw.Draw(sheet)
    gap_x, row_gap, start_y = 64, 130, 54

    for index, (slug, title, subtitle, _, shape, is_light) in enumerate(HERO_TILES):
        aura = peak_frame(frames_dir, slug)
        screen = make_mockup_screen(screen_w, screen_h, tile_scale, aura, shape=shape, light=is_light)
        frame = frame_macbook(screen, frame_w, frame_h, bezel, tile_scale)

        row, col = divmod(index, 2)
        row_w = 2 * frame_w + gap_x
        x = (sheet_w - row_w) // 2 + col * (frame_w + gap_x)
        y = start_y + row * (frame_h + row_gap)
        sheet.paste(frame, (x, y), frame)

        draw.text((x + frame_w // 2, y + frame_h + 22), title, font=font(32, "Semibold"), fill=(242, 245, 250), anchor="ma")
        draw.text((x + frame_w // 2, y + frame_h + 62), subtitle, font=font(21, "Regular"), fill=(146, 154, 168), anchor="ma")

    sheet.convert("RGB").save(out_path)


def make_og_image(frames_dir: Path, out_path: Path) -> None:
    """Iconic 1280x640 single-object social card: large Antigravity notch crown + clean typography."""
    og_w, og_h = 1280, 640
    og = background(og_w, og_h).convert("RGBA")

    # Large, crisp Antigravity camera-notch halo anchored flush to the top bezel
    notch_aura = peak_frame(frames_dir, "notch-agy")
    scale = 2.05
    scaled_w, scaled_h = round(NOTCH_TEX_W * scale), round(NOTCH_TEX_H * scale)
    og.alpha_composite(notch_aura.resize((scaled_w, scaled_h), Image.Resampling.LANCZOS), ((og_w - scaled_w) // 2, 0))

    # Matte-black camera cutout at matching 2.05x scale
    nd = ImageDraw.Draw(og)
    nw, nh, nr = round(NOTCH_W * scale), round(NOTCH_H * scale), round(NOTCH_R * scale)
    nx0, nx1 = og_w // 2 - nw // 2, og_w // 2 + nw // 2
    nd.rounded_rectangle((nx0, -nr, nx1, nh), radius=nr, fill=(4, 5, 8, 255))
    cam_cx, cam_cy = og_w // 2, nh // 2
    nd.ellipse((cam_cx - 10, cam_cy - 10, cam_cx + 10, cam_cy + 10), fill=(18, 22, 30, 255))
    nd.ellipse((cam_cx - 4, cam_cy - 4, cam_cx + 4, cam_cy + 4), fill=(52, 72, 108, 255))

    # Subtle top-edge bezel highlight line flanking the notch
    nd.line((0, 0, nx0, 0), fill=(48, 54, 66, 180), width=2)
    nd.line((nx1, 0, og_w, 0), fill=(48, 54, 66, 180), width=2)

    # Clean Apple-style typography below the crown
    nd.text((og_w // 2, 344), "agent-lume", font=font(76, "Semibold"), fill=(248, 250, 255), anchor="mm")
    nd.text(
        (og_w // 2, 424),
        "A quiet signal for deep work.",
        font=font(30, "Regular"),
        fill=(168, 176, 190),
        anchor="mm",
    )
    nd.text(
        (og_w // 2, 514),
        "brew install matthewbmerino/tap/agent-lume",
        font=font(21, "Regular", mono=True),
        fill=(112, 120, 136),
        anchor="mm",
    )

    og.convert("RGB").save(out_path)


def composite_video_frame(aura_path: Path, item: dict, frame_idx: int, bg_dark: Image.Image, fps: int) -> Image.Image:
    shape = item["shape"]
    aura = Image.open(aura_path).convert("RGBA")
    img = bg_dark.convert("RGBA")

    if shape == "window":
        draw_video_terminal(img)

    if shape == "notch":
        img.alpha_composite(aura, ((W - NOTCH_TEX_W) // 2, 0))
    elif shape == "window":
        img.alpha_composite(aura, (WIN_X0, WIN_Y0))
    else:
        img.alpha_composite(aura)

    if shape == "pointer":
        ox, oy = demo_pointer_offset_px(frame_idx / fps, item["duration"])
        draw_macos_cursor(img, W * 0.5 + ox, H * 0.5 - oy, scale=1.35)

    draw_notch_overlay(img)
    return img.convert("RGB")


# MARK: - Beat 7 · the real Mac Studio window

def load_studio_window(path: Path) -> Image.Image:
    """The 2x Retina capture, scaled to its place in the 1920x1080 frame."""
    if not path.exists():
        sys.exit(f"studio window capture not found: {path}")
    img = Image.open(path).convert("RGBA")
    if img.width < 1400:
        sys.exit(f"studio window capture is not 2x Retina: {img.width}px wide ({path})")
    scale = STUDIO_WINDOW_WIDTH / img.width
    height = max(1, round(img.height * scale))
    return img.resize((STUDIO_WINDOW_WIDTH, height), Image.Resampling.LANCZOS)


def studio_glow_layer(frames_dir: Path) -> Image.Image:
    """A calm Antigravity bezel glow, taken from the shipped Metal shader."""
    aura = peak_frame(frames_dir, "bezel-agy").resize((W, H), Image.Resampling.LANCZOS)
    return aura.filter(ImageFilter.GaussianBlur(radius=12))


def studio_plate(studio: Image.Image) -> Image.Image:
    """Soft macOS drop shadow + the real window, composited once for every frame."""
    plate = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    x0 = (W - studio.width) // 2
    y0 = STUDIO_WINDOW_TOP
    x1, y1 = x0 + studio.width, y0 + studio.height
    # The window's own 14 pt corners, carried to this scale.
    radius = max(6, round(14 * studio.width / 880))

    shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    sd.rounded_rectangle((x0 + 8, y0 + 24, x1 - 8, y1 + 26), radius=radius, fill=(0, 0, 0, 200))
    sd.rounded_rectangle((x0, y0 + 8, x1, y1 + 8), radius=radius, fill=(0, 0, 0, 130))
    plate.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(radius=26)))

    plate.alpha_composite(studio, (x0, y0))

    # A 1 px specular border keeps the frame legible against the living glow.
    ImageDraw.Draw(plate).rounded_rectangle(
        (x0, y0, x1 - 1, y1 - 1),
        radius=radius,
        outline=(255, 255, 255, 46),
        width=max(1, round(studio.width / 880)),
    )
    return plate


def composite_clip_frames(
    item: dict,
    frames_dir: Path,
    slug: str,
    bg_dark: Image.Image,
    fps: int,
    start: int,
    count: int,
) -> list[Image.Image]:
    """Composites `count` frames of one rendered beat, starting at `start`."""
    files = sorted((frames_dir / slug).glob("frame_*.png"))
    if not files:
        sys.exit(f"no frames rendered for {slug}")
    stop = min(len(files), start + count)
    return [
        composite_video_frame(path, item, index, bg_dark, fps)
        for index, path in enumerate(files[start:stop], start=start)
    ]


def studio_clip_builder(
    studio_path: Path,
    frames_dir: Path,
    bg_dark: Image.Image,
    frames: int,
):
    """Beat 7: the crisp Studio window, held still while the bezel glow breathes.

    The window itself never moves or scales — it is the only 2x Retina UI in the
    film, so it stays pixel-exact while the ambient light around it swells once
    across the beat and returns to where it started (a seamless loop seam).
    """
    studio = load_studio_window(studio_path)
    plate = studio_plate(studio)
    glow = studio_glow_layer(frames_dir)
    glow_alpha = glow.getchannel("A")

    def build(start: int, count: int) -> list[Image.Image]:
        clip: list[Image.Image] = []
        for index in range(start, min(start + count, frames)):
            phase = index / max(frames, 1)
            strength = STUDIO_GLOW_BASE + STUDIO_GLOW_SWING * math.sin(phase * math.tau)
            lookup = [int(value * strength) for value in range(256)]
            layer = glow.copy()
            layer.putalpha(glow_alpha.point(lookup))

            img = bg_dark.convert("RGBA")
            img.alpha_composite(layer)
            img.alpha_composite(plate)
            draw_notch_overlay(img)
            clip.append(img.convert("RGB"))
        return clip

    return build


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", default=str(ROOT / "dist" / "agent-lume"))
    parser.add_argument("--fps", type=int, default=FPS)
    parser.add_argument("--crf", type=int, default=13)
    parser.add_argument("--skip-gif", action="store_true")
    parser.add_argument("--keep-frames", action="store_true")
    parser.add_argument("--sheet-only", action="store_true")
    parser.add_argument("--og-out", default=None, help="Optional 1280x640 OG card output path")
    parser.add_argument(
        "--studio-window",
        default=None,
        help="Optional 2x Retina capture of the real Studio window; adds Beat 7",
    )
    parser.add_argument("--poster-out", default=None, help="Optional JPG poster from frame 0.6s")
    parser.add_argument(
        "--still-out",
        default=None,
        help="Optional JPG still from the middle of Beat 7 (Native Mac Studio)",
    )
    parser.add_argument(
        "--still-time",
        type=float,
        default=None,
        help="Seconds to sample for --still-out (defaults to the Beat 7 midpoint)",
    )
    args = parser.parse_args()
    fps = max(24, args.fps)
    cf = max(6, round(CROSSFADE_SEC * fps))

    binary = Path(args.binary)
    if not binary.exists():
        sys.exit(f"build first: {binary} not found")

    assets = ROOT / "assets"
    assets.mkdir(exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="agent-lume-demo-"))
    frames_dir = work / "frames"
    out_frames_dir = work / "final"
    out_frames_dir.mkdir(parents=True)

    items = load_render_items(binary)
    items_by_slug = {it["slug"]: it for it in items}
    # VIDEO_BEATS is the single source of timing truth: the rendered frame count,
    # the shader's own duration and the compositor all read these numbers, so a
    # retimed beat can never disagree with itself.
    for slug, _, duration in VIDEO_BEATS:
        items_by_slug[slug]["duration"] = duration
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
        "--fps", str(fps),
        "--notch-width", str(NOTCH_W),
        "--notch-height", str(NOTCH_H),
        "--notch-radius", str(NOTCH_R),
        "--corner-radius", str(CORNER_R),
    ]
    if args.sheet_only:
        render_args.append("--stills")
    run(render_args)

    make_hero_sheet(frames_dir, assets / "hero.png")
    if args.og_out:
        make_og_image(frames_dir, Path(args.og_out))

    if args.sheet_only:
        shutil.rmtree(work, ignore_errors=True)
        return

    bg_dark = background()

    # Composite one beat at a time and write each master frame straight to disk:
    # a 60 fps 1080p master would otherwise hold several gigabytes of RGB frames
    # in memory at once, on the same Mac that runs the rest of the desk.
    builders = []
    for slug, label, duration in VIDEO_BEATS:
        item = items_by_slug[slug]
        frames_in_beat = max(1, round(duration * fps))
        builders.append(
            (
                label,
                frames_in_beat,
                lambda start, count, item=item, slug=slug: composite_clip_frames(
                    item, frames_dir, slug, bg_dark, fps, start, count
                ),
            )
        )

    # Beat 7 sits after Error state and hands the loop back to the bezel: the
    # real Studio window on the same obsidian desktop, so the film ends on the
    # product rather than on a light cue.
    if args.studio_window:
        studio_frames = max(1, round(STUDIO_BEAT[2] * fps))
        print(f"beat 7: studio-ui ({studio_frames} frames from {args.studio_window})")
        builders.append(
            (
                STUDIO_BEAT[1],
                studio_frames,
                studio_clip_builder(
                    Path(args.studio_window), frames_dir, bg_dark, studio_frames
                ),
            )
        )

    # Build seamlessly cross-dissolved master frames (beat N -> beat N+1, and on
    # the last beat back into beat 0) one beat at a time.
    total_frames = 0
    segments: list[tuple[float, float, float, str]] = []
    print(f"video segments (fps={fps}, cf={cf} frames = {cf / fps:.4f}s):")
    for i, (label, beat_frames, build) in enumerate(builders):
        start_sec = total_frames / fps
        next_build = builders[(i + 1) % len(builders)][2]
        # Body of the beat (skipping its first `cf` frames, already blended by the
        # beat before) plus its own tail, which this beat dissolves out of.
        body_and_tail = build(cf, beat_frames - cf)
        body = body_and_tail[: beat_frames - 2 * cf]
        tail = body_and_tail[beat_frames - 2 * cf :]
        head = next_build(0, cf)

        fade_start = (total_frames + len(body)) / fps
        beat_end = (total_frames + len(body) + cf) / fps
        segments.append((start_sec, fade_start, beat_end, label))
        print(f"  [{start_sec:.4f}, {fade_start:.4f}, {beat_end:.4f}, '{label}'],")

        for frame in body:
            frame.save(out_frames_dir / f"{total_frames:04d}.png")
            total_frames += 1
        # Smooth ease-in-out cross-dissolve into the next beat (and on the last beat, back into beat 0!)
        for k in range(cf):
            t = (k + 1) / (cf + 1)
            alpha = t * t * (3.0 - 2.0 * t)
            Image.blend(tail[k], head[k], alpha).save(out_frames_dir / f"{total_frames:04d}.png")
            total_frames += 1
        del body_and_tail, body, tail, head

    print(f"composited {total_frames} frames ({total_frames / fps:.4f}s seamless loop)")

    run(
        [
            "ffmpeg", "-y", "-loglevel", "error",
            "-framerate", str(fps),
            "-i", str(out_frames_dir / "%04d.png"),
            "-c:v", "libx264", "-preset", "slow", "-crf", str(args.crf),
            "-x264-params", "aq-mode=3:aq-strength=0.9:deblock=-1,-1",
            "-pix_fmt", "yuv420p", "-movflags", "+faststart",
            str(assets / "demo.mp4"),
        ]
    )
    if not args.skip_gif:
        run(
            [
                "ffmpeg", "-y", "-loglevel", "error",
                "-framerate", str(fps),
                "-i", str(out_frames_dir / "%04d.png"),
                "-vf", "fps=12,scale=860:-1:flags=lanczos,split[s0][s1];[s0]palettegen=max_colors=160:stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle",
                "-loop", "0",
                str(assets / "demo.gif"),
            ]
        )

    # Crisp stills straight from the encoded master, so what is published is
    # exactly what the video shows.
    clip = assets / "demo.mp4"
    if args.poster_out:
        run([
            "ffmpeg", "-y", "-loglevel", "error",
            "-ss", "0.6", "-i", str(clip), "-frames:v", "1", "-q:v", "1",
            args.poster_out,
        ])
    if args.still_out:
        studio = next((seg for seg in segments if seg[3] == STUDIO_BEAT[1]), None)
        sample_at = args.still_time
        if sample_at is None:
            sample_at = (studio[0] + studio[2]) / 2 if studio else 0.6
        run([
            "ffmpeg", "-y", "-loglevel", "error",
            "-ss", f"{sample_at:.3f}", "-i", str(clip), "-frames:v", "1", "-q:v", "1",
            args.still_out,
        ])
        print(f"  still at {sample_at:.4f}s -> {args.still_out}")

    for name in ("hero.png", "demo.mp4", "demo.gif"):
        path = assets / name
        if path.exists():
            print(f"  {name:<10} {path.stat().st_size / 1_000_000:.2f} MB")
    for extra in (args.poster_out, args.still_out):
        if extra and Path(extra).exists():
            print(f"  {Path(extra).name:<10} {Path(extra).stat().st_size / 1_000_000:.2f} MB")

    if args.keep_frames:
        print(f"frames kept in {work}")
    else:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
