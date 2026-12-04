#!/usr/bin/env python3
"""Regenerates the app icon and in-app logo from one square image.
Usage: python3 GDPSTools/make_icons.py path/to/logo.png   (run from the repo root; needs Pillow)
Without an argument it draws the placeholder icon."""
import sys, os, json
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "Resources", "Assets.xcassets")
BG = (15, 17, 23)

def placeholder(size=1024):
    im = Image.new("RGBA", (size, size), BG + (255,))
    d = ImageDraw.Draw(im); s = size / 512
    d.rounded_rectangle([96*s, 96*s, 416*s, 416*s], radius=64*s, fill=(76, 217, 100, 255), outline=(11, 26, 15, 255), width=int(16*s))
    d.rounded_rectangle([176*s, 176*s, 336*s, 336*s], radius=24*s, fill=(23, 26, 35, 255))
    d.rectangle([224*s, 224*s, 288*s, 288*s], fill=(255, 200, 61, 255))
    return im

def load(path):
    im = Image.open(path).convert("RGBA")
    w, h = im.size; side = min(w, h)
    im = im.crop(((w - side) // 2, (h - side) // 2, (w + side) // 2, (h + side) // 2))
    return im.resize((1024, 1024), Image.LANCZOS)

src = load(sys.argv[1]) if len(sys.argv) > 1 else placeholder()

# App icon: iOS needs a square with no transparency (it rounds the corners itself).
flat = Image.new("RGB", (1024, 1024), BG); flat.paste(src, (0, 0), src)
icon_dir = os.path.join(ASSETS, "AppIcon.appiconset")
for name in ["AppIcon1024.png", "AppIconDark1024.png", "AppIconDark1024 1.png"]:
    flat.save(os.path.join(icon_dir, name))

# In-app logo (keeps transparency).
logo_dir = os.path.join(ASSETS, "GDPSLogo.imageset"); os.makedirs(logo_dir, exist_ok=True)
src.resize((256, 256), Image.LANCZOS).save(os.path.join(logo_dir, "GDPSLogo.png"))
json.dump({"images": [{"filename": "GDPSLogo.png", "idiom": "universal"}],
           "info": {"author": "xcode", "version": 1}},
          open(os.path.join(logo_dir, "Contents.json"), "w"), indent=2)
print("Icons updated.")
