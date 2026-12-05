#!/usr/bin/env python3
"""Renders the app icons from design/app-icon/variants/*.svg (needs rsvg-convert: `brew install librsvg`).

Run from anywhere: `python3 design/app-icon/render.py`. It writes
- App/AppIcon.icns and App/Resources/Assets.xcassets/AppIcon.appiconset: the bundle icon,
  the default "broom" in its light version (Finder, Launchpad, the Dock before launch);
- App/Resources/AppIcons/AppIcon-<style>-<light|dark>.png: what Settings > General > App icon
  puts in the Dock while the app runs, following the system's light or dark appearance.
"""
import json, os, struct, subprocess, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))
VARIANTS = os.path.join(HERE, "variants")
DEFAULT = os.path.join(VARIANTS, "broom-light.svg")
STYLES = ["broom", "disk", "mac", "whirlpool"]

def png(svg, px):
    with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as f:
        out = f.name
    subprocess.run(["rsvg-convert", "-w", str(px), "-h", str(px), svg, "-o", out], check=True)
    data = open(out, "rb").read()
    os.remove(out)
    return data

# Bundle icon: asset catalog for Xcode builds, .icns for SwiftPM builds (scripts/build-app.sh).
set_dir = os.path.join(ROOT, "App", "Resources", "Assets.xcassets", "AppIcon.appiconset")
os.makedirs(set_dir, exist_ok=True)
images = []
for pt in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        name = f"icon_{pt}x{pt}{'@2x' if scale == 2 else ''}.png"
        open(os.path.join(set_dir, name), "wb").write(png(DEFAULT, pt * scale))
        images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{pt}x{pt}"})
json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, open(os.path.join(set_dir, "Contents.json"), "w"), indent=2)

chunks = b""
for kind, px in (("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024)):
    data = png(DEFAULT, px)
    chunks += kind.encode() + struct.pack(">I", len(data) + 8) + data
open(os.path.join(ROOT, "App", "AppIcon.icns"), "wb").write(b"icns" + struct.pack(">I", len(chunks) + 8) + chunks)

# Dock icons for the Settings picker. 512 px covers the largest Dock magnification on Retina.
dock_dir = os.path.join(ROOT, "App", "Resources", "AppIcons")
os.makedirs(dock_dir, exist_ok=True)
for style in STYLES:
    for mode in ("light", "dark"):
        open(os.path.join(dock_dir, f"AppIcon-{style}-{mode}.png"), "wb").write(png(os.path.join(VARIANTS, f"{style}-{mode}.svg"), 512))
print("Wrote App/AppIcon.icns, the AppIcon asset set and App/Resources/AppIcons")
