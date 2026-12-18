#!/usr/bin/env python3
"""Regenerate the modern Nextup PNG assets from the shared vector play mark.

Requires Inkscape and Pillow. Run from the repository root with the platform
whose release assets are present: ios, mac, or android. The tile, shadow,
adaptive background, and TV banner wordmark stay from the platform artwork.
"""
import argparse
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from PIL import Image, PngImagePlugin

APPLE = Path("apple/App/Resources/Assets.xcassets/AppIcon.appiconset")
ANDROID = Path("android-native/app/src/main/res/drawable-nodpi")


def save(image, path, mode, color_space=None):
    info = PngImagePlugin.PngInfo()
    if color_space is not None:
        info.add(b"sRGB", bytes([color_space]))
    image.convert(mode).save(path, optimize=True, pnginfo=info)


def replace_mark(path, master, box, backdrop_x=None):
    """Render the mark into its platform box, preserving everything outside it."""
    original = Image.open(path)
    image = original.convert("RGBA")
    x, y, w, h = box
    gap = max(2, round(w * .008))
    if backdrop_x is None:
        image.paste((0, 0, 0, 0), (x-gap, y-gap, x+w+gap, y+h+gap))
    else:
        for row in range(y-gap, y+h+gap):
            image.paste(image.getpixel((backdrop_x, row)),
                        (x-gap, row, x+w+gap, row + 1))
    image.alpha_composite(master.resize((w, h), Image.Resampling.LANCZOS), (x, y))
    save(image, path, original.mode, original.info.get("srgb"))
    return image


def render(platform, master):
    if platform == "ios":
        replace_mark(APPLE / "icon-ios-1024.png", master, (277, 189, 510, 648), 0)
    elif platform == "mac":
        top = APPLE / "icon-mac-512@2x.png"
        face = replace_mark(top, master, (323, 257, 410, 509), 299)
        for path in APPLE.glob("icon-mac-*.png"):
            if path != top:
                with Image.open(path) as old:
                    dims, mode = old.size, old.mode
                    color_space = old.info.get("srgb")
                save(face.resize(dims, Image.Resampling.LANCZOS), path, mode, color_space)
    else:
        replace_mark(ANDROID / "nextup_icon.png", master, (52, 35, 96, 122), 0)
        replace_mark(ANDROID / "nextup_adaptive_foreground.png",
                     master, (146, 128, 139, 175))
        replace_mark(ANDROID / "nextup_tv.png", master, (45, 52, 61, 76), 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=("ios", "mac", "android"))
    args = parser.parse_args()
    source = Path(__file__).with_name("nextup-purple-mark.svg").resolve()
    with TemporaryDirectory() as temp:
        sample = Path(temp) / "mark.png"
        subprocess.run(["inkscape", str(source), "--export-width=2040",
                        f"--export-filename={sample}"], check=True)
        with Image.open(sample) as master:
            render(args.platform, master.convert("RGBA"))
