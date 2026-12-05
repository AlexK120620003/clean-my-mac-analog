#!/usr/bin/env python3
"""Renders the app icons from design/app-icon/variants/*.svg (needs rsvg-convert: `brew install librsvg`).

Run from anywhere: `python3 design/app-icon/render.py`. It writes
- App/AppIcon.icon: the bundle icon in Icon Composer format, the "broom" with its light and dark
  drawings, so Finder, Launchpad and Spotlight follow the system appearance (macOS 26 and later).
  scripts/build-app.sh and Xcode compile it with actool;
- App/AppIcon.icns: the light broom, for builds without actool;
- App/Resources/AppIcons/AppIcon-<style>-<light|dark>.png: what Settings > General > App icon
  puts in the Dock while the app runs, following the system's light or dark appearance.
"""
import json, os, re, struct, subprocess, tempfile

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

def full_bleed(svg_path):
    """The drawing without its squircle, shadow and rim, filling the canvas: Icon Composer masks it."""
    svg = open(svg_path).read()
    sq = re.search(r'<clipPath id="body"><path d="([^"]+)"/></clipPath>', svg).group(1)
    rect = '<rect x="100" y="100" width="824" height="824"'
    svg = svg.replace('viewBox="0 0 1024 1024"', 'viewBox="100 100 824 824"', 1)
    svg = re.sub(r'<path d="[^"]+" fill="#000000"[^>]*filter="url\(#drop\)"[^>]*/>\n?', "", svg)
    svg = re.sub(r'<path d="[^"]+" fill="none" stroke="url\(#rim\)"[^>]*/>\n?', "", svg)
    svg = svg.replace(f'<path d="{sq}"/>', rect + "/>").replace(f'<path d="{sq}" fill=', rect + " fill=")
    tmp = tempfile.NamedTemporaryFile(suffix=".svg", delete=False, mode="w")
    tmp.write(svg)
    tmp.close()
    return tmp.name

# Bundle icon: Icon Composer document with a light and a dark drawing of the broom.
icon_dir = os.path.join(ROOT, "App", "AppIcon.icon")
os.makedirs(os.path.join(icon_dir, "Assets"), exist_ok=True)
for mode in ("light", "dark"):
    src = full_bleed(os.path.join(VARIANTS, f"broom-{mode}.svg"))
    open(os.path.join(icon_dir, "Assets", f"broom-{mode}.png"), "wb").write(png(src, 1024))
    os.remove(src)
icon_json = {
    "fill": {"solid": "srgb:0.81176,0.91765,0.94902,1.00000"},
    "groups": [{
        "layers": [{
            "glass": False,
            "image-name-specializations": [{"value": "broom-light.png"}, {"appearance": "dark", "value": "broom-dark.png"}],
            "name": "broom",
        }],
        "shadow": {"kind": "none", "opacity": 0.5},
        "translucency": {"enabled": False, "value": 0.5},
    }],
    "supported-platforms": {"squares": ["macOS"]},
}
json.dump(icon_json, open(os.path.join(icon_dir, "icon.json"), "w"), indent=2)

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
print("Wrote App/AppIcon.icon, App/AppIcon.icns and App/Resources/AppIcons")
