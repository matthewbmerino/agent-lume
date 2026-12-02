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

# slug -> (title, subtitle). Colors and durations come from the app.
CAPTIONS = {
    "google": ("Antigravity / Gemini CLI", "Google spectrum"),
    "claude": ("Claude Code", "Anthropic terracotta"),
    "codex": ("Codex", "OpenAI indigo"),
    "grok": ("Grok Build", "eclipse monochrome"),
    "hermes": ("Hermes", "white and electric blue"),
    "error": ("Error state", "deep crimson alert, held longer"),
}
ORDER = ["google", "claude", "codex", "grok", "hermes", "error"]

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


SHEET_W, SHEET_H = 2400, 1170
FRAME_W, FRAME_H = 730, 410
BEZEL = 12
SCREEN_W, SCREEN_H = FRAME_W - 2 * BEZEL, FRAME_H - 2 * BEZEL


def make_sheet(presets: list[dict], frames_dir: Path, out_path: Path) -> None:
    """Six Mac screens, one per preset, laid out as a catalog page."""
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
        "Six presets for AI coding agents",
        font=font(19, "Regular"),
        fill=(120, 128, 140),
        anchor="ra",
    )
    draw.line((margin, 104, SHEET_W - margin, 104), fill=(28, 32, 39), width=1)

    columns = 3
    gap_x, row_gap = 40, 96
    start_x = (SHEET_W - (columns * FRAME_W + (columns - 1) * gap_x)) // 2
    start_y = 148

    # One wallpaper for all six screens: dark, with two soft colour fields.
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
        (0, 0, SCREEN_W - 1, SCREEN_H - 1), radius=10, fill=255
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
        sd.rectangle((0, 0, SCREEN_W, 15), fill=(26, 30, 37, 255))
        sd.line((0, 15, SCREEN_W, 15), fill=(44, 49, 58, 255))
        sd.rounded_rectangle((12, 4, 18, 10), radius=1.5, fill=(210, 214, 222, 255))
        for dot in range(3):
            dx = SCREEN_W - 16 - dot * 12
            sd.ellipse((dx, 6, dx + 3, 9), fill=(160, 166, 176, 255))
        sd.text((26, 3), "File   Edit   View", font=font(9, "Regular"), fill=(150, 156, 166))
        sd.text(
            (SCREEN_W - 26, 3),
            "9:41",
            font=font(9, "Medium"),
            fill=(185, 191, 201),
            anchor="ra",
        )

        # A synthetic terminal window: context, no readable content.
        win_w, win_h = 430, 182
        win_x = (SCREEN_W - win_w) // 2
        win_y = 66
        sd.rounded_rectangle(
            (win_x, win_y, win_x + win_w, win_y + win_h),
            radius=8,
            fill=(9, 11, 15, 255),
            outline=(34, 39, 47, 255),
            width=1,
        )
        sd.rounded_rectangle(
            (win_x + 1, win_y + 1, win_x + win_w - 1, win_y + 17),
            radius=7,
            fill=(20, 23, 29, 255),
        )
        sd.rectangle(
            (win_x + 1, win_y + 10, win_x + win_w - 1, win_y + 17),
            fill=(20, 23, 29, 255),
        )
        for dot, color in enumerate([(239, 68, 68), (245, 158, 11), (16, 185, 129)]):
            sd.ellipse(
                (win_x + 10 + dot * 10, win_y + 6, win_x + 14 + dot * 10, win_y + 10),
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
                (win_x + bx, win_y + by, win_x + bx + bw, win_y + by + 5),
                radius=2.5,
                fill=color,
            )

        dock_w, dock_h = 210, 18
        dock_x = (SCREEN_W - dock_w) // 2
        dock_y = SCREEN_H - dock_h - 8
        sd.rounded_rectangle(
            (dock_x, dock_y, dock_x + dock_w, dock_y + dock_h),
            radius=9,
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
            ix = dock_x + 22 + icon * 38
            sd.rounded_rectangle(
                (ix, dock_y + 4, ix + 9, dock_y + 13),
                radius=2.2,
                fill=color + (255,),
            )

        screen.alpha_composite(aura)

        frame = Image.new("RGBA", (FRAME_W, FRAME_H), (0, 0, 0, 0))
        fd = ImageDraw.Draw(frame)
        fd.rounded_rectangle(
            (0, 0, FRAME_W - 1, FRAME_H - 1),
            radius=16,
            fill=(28, 32, 38, 255),
            outline=(54, 60, 70, 255),
            width=1,
        )
        fd.line((18, 1, FRAME_W - 18, 1), fill=(70, 76, 86, 255))
        fd.rounded_rectangle(
            (FRAME_W // 2 - 35, 3, FRAME_W // 2 + 35, 9),
            radius=3,
            fill=(4, 5, 7, 255),
        )
        frame.paste(screen, (BEZEL, BEZEL), screen_mask)

        row, column = divmod(index, columns)
        x = start_x + column * (FRAME_W + gap_x)
        y = start_y + row * (FRAME_H + row_gap)
        sheet.paste(frame, (x, y), frame)

        draw.rounded_rectangle(
            (x, y + FRAME_H + 37, x + 4, y + FRAME_H + 51),
            radius=2,
            fill=preset["colors"][0],
        )
        draw.text(
            (x + 16, y + FRAME_H + 30),
            preset["name"],
            font=font(38, "Semibold"),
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
