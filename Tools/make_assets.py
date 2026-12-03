#!/usr/bin/env python3
"""Build the README assets from the shipped shader.

Pipeline:
  1. `agent-lume config show` -> the app's own palettes (single source of truth)
  2. Tools/DemoFrames renders the aura offscreen at 1920x1080 with alpha
  3. This script composites a neutral background, the platform label and the
     wordmark, then writes assets/presets.png, assets/demo.mp4 and assets/demo.gif.

Usage:
    python3 Tools/make_assets.py [--binary dist/agent-lume] [--keep-frames]
"""

from __future__ import annotations

import argparse
import json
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
# MacBook Pro camera-housing geometry at 1920x1080 (matches v1.3.0 notch SDF).
NOTCH_W, NOTCH_H, NOTCH_R = 248, 46, 14
CORNER_R = 26

# slug -> (title, subtitle). Colors and durations come from the app.
CAPTIONS = {
    "google": ("Antigravity / Gemini CLI", "Google spectrum"),
    "claude": ("Claude Code", "Anthropic terracotta"),
    "codex": ("Codex", "OpenAI indigo"),
    "grok": ("Grok Build", "eclipse monochrome"),
    "hermes": ("Hermes", "white and electric blue"),
    "approval": ("Approval needed", "bright yellow, waiting on you"),
    "error": ("Error state", "deep crimson alert, held longer"),
}
ORDER = ["google", "claude", "codex", "grok", "hermes", "approval", "error"]

BG_CENTER = (17, 21, 28)
BG_EDGE = (4, 5, 8)
BG_FLOOR = (2, 3, 5)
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


def background(width: int = W, height: int = H) -> Image.Image:
    mask = Image.radial_gradient("L").resize((width, height), Image.Resampling.LANCZOS)
    bg = Image.composite(
        Image.new("RGB", (width, height), BG_EDGE),
        Image.new("RGB", (width, height), BG_CENTER),
        mask,
    )
    floor = Image.linear_gradient("L").resize((width, height), Image.Resampling.LANCZOS)
    floor = floor.point(lambda v: int(v * 0.35))
    bg = Image.composite(Image.new("RGB", (width, height), BG_FLOOR), bg, floor)
    return bg


def draw_wordmark(img: Image.Image) -> None:
    draw = ImageDraw.Draw(img)
    face = font(16, "Medium")
    x, y = 74, 58
    draw.ellipse((x, y + 7, x + 6, y + 13), fill=(56, 189, 248))
    x += 16
    for char in WORDMARK:
        draw.text((x, y), char, font=face, fill=MARK)
        x += draw.textlength(char, font=face) + 3.4


def draw_caption(img: Image.Image, title: str, subtitle: str, colors: list[str]) -> None:
    draw = ImageDraw.Draw(img)
    swatch_w, swatch_h, gap = 30, 6, 10
    total = len(colors) * swatch_w + (len(colors) - 1) * gap
    start_x = (W - total) // 2
    y = 792
    # A dark track keeps near-black palette stops visible on the canvas.
    draw.rounded_rectangle(
        (start_x - 12, y - 7, start_x + total + 12, y + swatch_h + 7),
        radius=(swatch_h + 14) / 2,
        fill=(26, 30, 37),
        outline=(58, 64, 74),
        width=1,
    )
    x = start_x
    for color in colors:
        draw.rounded_rectangle(
            (x, y, x + swatch_w, y + swatch_h),
            radius=swatch_h / 2,
            fill=color,
            outline=(112, 118, 128),
            width=1,
        )
        x += swatch_w + gap

    draw.text((W // 2, 856), title, font=font(44, "Semibold"), fill=TEXT, anchor="mm")
    draw.text((W // 2, 904), subtitle, font=font(22, "Regular"), fill=SUBTEXT, anchor="mm")


def load_presets(binary: Path) -> list[dict]:
    raw = subprocess.run(
        [str(binary), "config", "show"], capture_output=True, text=True, check=True
    ).stdout
    config = json.loads(raw)
    presets = config["presets"]

    selected = []
    for slug in ORDER:
        key = "antigravity" if slug == "google" else slug
        preset = presets.get(key)
        if preset is None:
            sys.exit(f"preset missing from config: {key}")
        title, subtitle = CAPTIONS[slug]
        selected.append(
            {
                "slug": slug,
                "name": title,
                "subtitle": subtitle,
                "colors": preset["colors"],
                "duration": preset["durationMs"] / 1000.0,
            }
        )
    return selected


def run(cmd: list[str]) -> None:
    print("  $", " ".join(cmd))
    subprocess.run(cmd, check=True)


SHEET_W, SHEET_H = 2400, 940
FRAME_W, FRAME_H = 540, 303
BEZEL = 9
SCREEN_W, SCREEN_H = FRAME_W - 2 * BEZEL, FRAME_H - 2 * BEZEL

# The mockup was authored for a 730x410 tile. Every internal measurement scales
# with the frame so the 4-over-3 grid keeps the same proportions.
TILE_SCALE = FRAME_W / 730.0


def scaled(value: float) -> int:
    return max(1, round(value * TILE_SCALE))


def make_sheet(presets: list[dict], frames_dir: Path, out_path: Path) -> None:
    """Seven Mac screens, one per preset, laid out as a 4-over-3 catalog page."""
    sheet = background(SHEET_W, SHEET_H).convert("RGBA")
    draw = ImageDraw.Draw(sheet)
    margin = 64

    wordmark = font(26, "Semibold")
    x = margin
    draw.ellipse((x, 58, x + 8, 66), fill=(56, 189, 248))
    x += 20
    for char in WORDMARK:
        draw.text((x, 48), char, font=wordmark, fill=(238, 241, 246))
        x += draw.textlength(char, font=wordmark) + 1.0

    draw.text(
        (SHEET_W - margin, 54),
        "Seven presets for AI coding agents",
        font=font(19, "Regular"),
        fill=(120, 128, 140),
        anchor="ra",
    )
    draw.line((margin, 104, SHEET_W - margin, 104), fill=(28, 32, 39), width=1)

    # Four screens on the first row, three centred beneath them.
    top_columns, bottom_columns = 4, 3
    gap_x, row_gap = 32, 72
    start_y = 148

    # One wallpaper for all seven screens: dark, with two soft colour fields.
    wallpaper = Image.new("RGBA", (SCREEN_W, SCREEN_H))
    wd = ImageDraw.Draw(wallpaper)
    for y in range(SCREEN_H):
        t = y / max(SCREEN_H - 1, 1)
        wd.line(
            (0, y, SCREEN_W, y),
            fill=(
                int(12 + (6 - 12) * t),
                int(16 + (8 - 16) * t),
                int(23 + (11 - 23) * t),
                255,
            ),
        )
    for cx, cy, color, alpha in (
        (0.26, 0.20, (52, 57, 67), 55),
        (0.78, 0.82, (38, 42, 50), 45),
    ):
        blob = Image.new("RGBA", (SCREEN_W, SCREEN_H), (0, 0, 0, 0))
        bd = ImageDraw.Draw(blob)
        radius = int(min(SCREEN_W, SCREEN_H) * 0.55)
        bd.ellipse(
            (
                int(cx * SCREEN_W) - radius,
                int(cy * SCREEN_H) - radius,
                int(cx * SCREEN_W) + radius,
                int(cy * SCREEN_H) + radius,
            ),
            fill=color + (alpha,),
        )
        blob = blob.filter(
            ImageFilter.GaussianBlur(radius=min(SCREEN_W, SCREEN_H) * 0.16)
        )
        wallpaper.alpha_composite(blob)

    screen_mask = Image.new("L", (SCREEN_W, SCREEN_H), 0)
    ImageDraw.Draw(screen_mask).rounded_rectangle(
        (0, 0, SCREEN_W - 1, SCREEN_H - 1), radius=scaled(10), fill=255
    )

    for index, preset in enumerate(presets):
        files = sorted((frames_dir / preset["slug"]).glob("frame_*.png"))
        if not files:
            sys.exit(f"no frames rendered for {preset['slug']}")
        peak = files[len(files) // 2]
        aura = Image.open(peak).convert("RGBA").resize(
            (SCREEN_W, SCREEN_H), Image.Resampling.LANCZOS
        )

        screen = wallpaper.copy()
        sd = ImageDraw.Draw(screen)

        # Menu bar and dock first; the aura overlays them, as the real window does.
        notch_w_tile = round(NOTCH_W * SCREEN_W / W)
        notch_h_tile = round(NOTCH_H * SCREEN_H / H)
        notch_r_tile = max(3, round(NOTCH_R * SCREEN_H / H))
        menu_h = max(scaled(15), notch_h_tile)
        sd.rectangle((0, 0, SCREEN_W, menu_h), fill=(26, 30, 37, 255))
        sd.line((0, menu_h, SCREEN_W, menu_h), fill=(44, 49, 58, 255))
        sd.rounded_rectangle(
            (scaled(12), scaled(4), scaled(18), scaled(10)),
            radius=scaled(1.5),
            fill=(210, 214, 222, 255),
        )
        dot_size = scaled(4)
        for dot in range(3):
            dx = SCREEN_W - scaled(16) - dot * scaled(12)
            sd.ellipse((dx, scaled(6), dx + dot_size, scaled(6) + dot_size), fill=(160, 166, 176, 255))
        sd.text(
            (scaled(26), scaled(3)),
            "File   Edit   View",
            font=font(scaled(9), "Regular"),
            fill=(150, 156, 166),
        )
        sd.text(
            (SCREEN_W - scaled(26), scaled(3)),
            "9:41",
            font=font(scaled(9), "Medium"),
            fill=(185, 191, 201),
            anchor="ra",
        )

        # A synthetic terminal window: context, no readable content.
        win_w, win_h = scaled(430), scaled(182)
        win_x = (SCREEN_W - win_w) // 2
        win_y = scaled(66)
        sd.rounded_rectangle(
            (win_x, win_y, win_x + win_w, win_y + win_h),
            radius=scaled(8),
            fill=(9, 11, 15, 255),
            outline=(34, 39, 47, 255),
            width=1,
        )
        sd.rounded_rectangle(
            (win_x + 1, win_y + 1, win_x + win_w - 1, win_y + scaled(17)),
            radius=scaled(7),
            fill=(20, 23, 29, 255),
        )
        sd.rectangle(
            (win_x + 1, win_y + scaled(10), win_x + win_w - 1, win_y + scaled(17)),
            fill=(20, 23, 29, 255),
        )
        for dot, color in enumerate([(239, 68, 68), (245, 158, 11), (16, 185, 129)]):
            sd.ellipse(
                (
                    win_x + scaled(10) + dot * scaled(10),
                    win_y + scaled(6),
                    win_x + scaled(14) + dot * scaled(10),
                    win_y + scaled(10),
                ),
                fill=color,
            )
        bars = [
            (20, 34, 180, (70, 78, 92)),
            (20, 48, 260, (59, 130, 246)),
            (20, 62, 210, (70, 78, 92)),
            (20, 76, 300, (16, 185, 129)),
            (20, 90, 150, (70, 78, 92)),
            (20, 104, 240, (245, 158, 11)),
            (20, 118, 200, (70, 78, 92)),
            (20, 132, 120, (70, 78, 92)),
        ]
        for bx, by, bw, color in bars:
            sd.rounded_rectangle(
                (
                    win_x + scaled(bx),
                    win_y + scaled(by),
                    win_x + scaled(bx + bw),
                    win_y + scaled(by + 5),
                ),
                radius=scaled(2.5),
                fill=color,
            )

        dock_w, dock_h = scaled(210), scaled(18)
        dock_x = (SCREEN_W - dock_w) // 2
        dock_y = SCREEN_H - dock_h - scaled(8)
        sd.rounded_rectangle(
            (dock_x, dock_y, dock_x + dock_w, dock_y + dock_h),
            radius=scaled(9),
            fill=(24, 28, 35, 255),
            outline=(52, 58, 68, 255),
            width=1,
        )
        icons = [
            (120, 128, 142),
            (59, 130, 246),
            (16, 185, 129),
            (245, 158, 11),
            (239, 68, 68),
        ]
        for icon, color in enumerate(icons):
            ix = dock_x + scaled(22) + icon * scaled(38)
            sd.rounded_rectangle(
                (ix, dock_y + scaled(4), ix + scaled(9), dock_y + scaled(13)),
                radius=scaled(2.2),
                fill=color + (255,),
            )

        screen.alpha_composite(aura)

        frame = Image.new("RGBA", (FRAME_W, FRAME_H), (0, 0, 0, 0))
        fd = ImageDraw.Draw(frame)
        fd.rounded_rectangle(
            (0, 0, FRAME_W - 1, FRAME_H - 1),
            radius=scaled(16),
            fill=(10, 12, 16, 255),
            outline=(58, 64, 76, 255),
            width=1,
        )
        fd.line((scaled(18), 1, FRAME_W - scaled(18), 1), fill=(76, 82, 94, 255))
        frame.paste(screen, (BEZEL, BEZEL), screen_mask)

        # Physical MacBook Pro camera notch dropping seamlessly from the top glass bezel.
        nx0 = FRAME_W // 2 - notch_w_tile // 2
        nx1 = FRAME_W // 2 + notch_w_tile // 2
        ny1 = BEZEL + notch_h_tile
        fd.rounded_rectangle(
            (nx0, 2, nx1, ny1),
            radius=notch_r_tile,
            fill=(10, 12, 16, 255),
        )
        # Square off the top of the notch so it merges cleanly into the top bezel.
        fd.rectangle((nx0, 2, nx1, BEZEL + notch_r_tile), fill=(10, 12, 16, 255))
        # Subtle camera lens glint centered in the housing.
        cam_cx = FRAME_W // 2
        cam_cy = BEZEL + notch_h_tile // 2 - 1
        fd.ellipse((cam_cx - 2, cam_cy - 2, cam_cx + 2, cam_cy + 2), fill=(22, 26, 36, 255))
        fd.point((cam_cx, cam_cy), fill=(52, 68, 96, 255))

        # Row one holds four screens; row two holds three, centred beneath it.
        row, column = divmod(index, top_columns)
        columns_in_row = top_columns if row == 0 else bottom_columns
        row_width = columns_in_row * FRAME_W + (columns_in_row - 1) * gap_x
        row_x = (SHEET_W - row_width) // 2
        x = row_x + column * (FRAME_W + gap_x)
        y = start_y + row * (FRAME_H + row_gap)
        sheet.paste(frame, (x, y), frame)

        draw.rounded_rectangle(
            (x, y + FRAME_H + scaled(37), x + scaled(4), y + FRAME_H + scaled(51)),
            radius=scaled(2),
            fill=preset["colors"][0],
        )
        draw.text(
            (x + scaled(16), y + FRAME_H + scaled(30)),
            preset["name"],
            font=font(scaled(38), "Semibold"),
            fill=(240, 243, 248),
            anchor="la",
        )

    sheet.convert("RGB").save(out_path)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", default=str(ROOT / "dist" / "agent-lume"))
    parser.add_argument("--keep-frames", action="store_true")
    parser.add_argument("--sheet-only", action="store_true")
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

    presets = load_presets(binary)
    presets_json = work / "presets.json"
    presets_json.write_text(json.dumps(presets, indent=2))
    print(f"presets: {', '.join(p['slug'] for p in presets)}")

    renderer = work / "demo-frames"
    run(
        [
            "swiftc",
            "-O",
            str(ROOT / "Tools" / "DemoFrames" / "main.swift"),
            "-framework",
            "Metal",
            "-framework",
            "CoreGraphics",
            "-framework",
            "ImageIO",
            "-o",
            str(renderer),
        ]
    )
    render_args = [
        str(renderer),
        "--repo",
        str(ROOT),
        "--out",
        str(frames_dir),
        "--presets",
        str(presets_json),
        "--width",
        str(W),
        "--height",
        str(H),
        "--fps",
        str(FPS),
        "--notch-width",
        str(NOTCH_W),
        "--notch-height",
        str(NOTCH_H),
        "--notch-radius",
        str(NOTCH_R),
        "--corner-radius",
        str(CORNER_R),
    ]
    if args.sheet_only:
        render_args.append("--stills")
    run(render_args)

    if args.sheet_only:
        make_sheet(presets, frames_dir, assets / "presets.png")
        sheet_path = assets / "presets.png"
        print(f"  presets.png {sheet_path.stat().st_size / 1_000_000:.1f} MB")
        shutil.rmtree(work, ignore_errors=True)
        return

    bg = background()
    index = 0

    for preset in presets:
        source = frames_dir / preset["slug"]
        files = sorted(source.glob("frame_*.png"))
        if not files:
            sys.exit(f"no frames rendered for {preset['slug']}")
        for frame in files:
            img = bg.convert("RGBA")
            img.alpha_composite(Image.open(frame).convert("RGBA"))
            # Matte-black MacBook Pro camera housing so the notch contour reads cleanly.
            nd = ImageDraw.Draw(img)
            nx0, nx1 = W // 2 - NOTCH_W // 2, W // 2 + NOTCH_W // 2
            nd.rounded_rectangle((nx0, -NOTCH_R, nx1, NOTCH_H), radius=NOTCH_R, fill=(4, 5, 8, 255))
            cam_cx, cam_cy = W // 2, NOTCH_H // 2
            nd.ellipse((cam_cx - 6, cam_cy - 6, cam_cx + 6, cam_cy + 6), fill=(18, 22, 30, 255))
            nd.ellipse((cam_cx - 2, cam_cy - 2, cam_cx + 2, cam_cy + 2), fill=(44, 60, 88, 255))
            draw_caption(img, preset["name"], preset["subtitle"], preset["colors"])
            draw_wordmark(img)
            img.convert("RGB").save(labeled_dir / f"{index:04d}.png")
            index += 1

    print(f"composited {index} frames")

    make_sheet(presets, frames_dir, assets / "presets.png")

    run(
        [
            "ffmpeg",
            "-y",
            "-loglevel",
            "error",
            "-framerate",
            str(FPS),
            "-i",
            str(labeled_dir / "%04d.png"),
            "-c:v",
            "libx264",
            "-preset",
            "slow",
            "-crf",
            "18",
            "-pix_fmt",
            "yuv420p",
            "-movflags",
            "+faststart",
            str(assets / "demo.mp4"),
        ]
    )
    run(
        [
            "ffmpeg",
            "-y",
            "-loglevel",
            "error",
            "-framerate",
            str(FPS),
            "-ss",
            "0.3",
            "-i",
            str(labeled_dir / "%04d.png"),
            "-vf",
            "fps=12,scale=960:-1:flags=lanczos,split[s0][s1];[s0]palettegen=max_colors=160:stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle",
            "-loop",
            "0",
            str(assets / "demo.gif"),
        ]
    )

    for name in ("presets.png", "demo.mp4", "demo.gif"):
        path = assets / name
        print(f"  {name:<10} {path.stat().st_size / 1_000_000:.1f} MB")

    if args.keep_frames:
        print(f"frames kept in {work}")
    else:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
