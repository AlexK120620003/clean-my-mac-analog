#!/usr/bin/env python3
"""Renders the Windows app icons from design/app-icon/variants/*.svg.

Needs Pillow and Google Chrome (headless Chrome draws the SVG; Pillow crops, scales and writes ICO).
Run: python windows/src/CleanAnalog.App/Assets/Icons/render-icons.py
Writes AppIcon-<style>-<light|dark>.png (256 px, for Settings) and .ico (16-256 px, window and taskbar).
"""
import os, subprocess, sys, tempfile
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", "..", "..", "..", ".."))
VARIANTS = os.path.join(ROOT, "design", "app-icon", "variants")
CHROME = os.environ.get("CHROME", r"C:\Program Files\Google\Chrome\Application\chrome.exe")
# Windows style name -> SVG name (the "mac" drawing is a computer with the sea on its screen).
STYLES = {"broom": "broom", "disk": "disk", "pc": "mac", "whirlpool": "whirlpool"}
ICO_SIZES = [16, 20, 24, 32, 40, 48, 64, 128, 256]

def render(svg, out, px=1024):
    profile = tempfile.mkdtemp(prefix="ca-icon-chrome-")
    subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-first-run", f"--user-data-dir={profile}",
                    "--hide-scrollbars", "--default-background-color=00000000", f"--window-size={px},{px}",
                    f"--screenshot={out}", "file:///" + svg.replace("\\", "/")], check=True, capture_output=True)

def main():
    tmp = tempfile.mkdtemp(prefix="ca-icons-")
    for style, svg_name in STYLES.items():
        for mode in ("light", "dark"):
            raw = os.path.join(tmp, f"{style}-{mode}.png")
            render(os.path.join(VARIANTS, f"{svg_name}-{mode}.svg"), raw)
            im = Image.open(raw).convert("RGBA")
            # The drawing's squircle spans 100..924 of the 1024 canvas; keep a little room for its shadow.
            im = im.crop((84, 84, 940, 940))
            base = os.path.join(HERE, f"AppIcon-{style}-{mode}")
            im.resize((256, 256), Image.LANCZOS).save(base + ".png")
            big = im.resize((256, 256), Image.LANCZOS)
            big.save(base + ".ico", sizes=[(s, s) for s in ICO_SIZES])
            print("wrote", base)

if __name__ == "__main__":
    sys.exit(main())
