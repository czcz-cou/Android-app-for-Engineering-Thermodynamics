# -*- coding: utf-8 -*-
"""Prepare bundled web assets (data_bundle.js + www/) and 1024x1024 opaque AppIcon for iOS build."""
import json
import math
import shutil
from pathlib import Path
from PIL import Image, ImageDraw

REPO_ROOT = Path(__file__).resolve().parent.parent
ASSETS_SRC = REPO_ROOT / "assets_src"
IOS_WWW = REPO_ROOT / "ios" / "ThermoQuizApp" / "www"
ICON_OUT = REPO_ROOT / "ios" / "ThermoQuizApp" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon-1024.png"


def generate_ios_app_icon(out_path: Path):
    """Generate 1024x1024 opaque RGB AppIcon matching the Android pure-blue T-s dome icon."""
    M = 1024
    im = Image.new("RGB", (M, M), (0, 88, 208))
    draw = ImageDraw.Draw(im)

    # Pure Apple blue vertical gradient (#108EFF -> #005EE0)
    for y in range(M):
        t = y / (M - 1)
        r = int(16 + (0 - 16) * t)
        g = int(142 + (94 - 142) * t)
        b = int(255 + (224 - 255) * t)
        draw.line([(0, y), (M, y)], fill=(r, g, b))

    # Draw semi-transparent white T-s axes, saturation dome, and Carnot cycle on RGBA overlay
    overlay = Image.new("RGBA", (M, M), (0, 0, 0, 0))
    d2 = ImageDraw.Draw(overlay)

    # Axes (scaled 2x from 512 master)
    d2.line([(216, 784), (820, 784)], fill=(255, 255, 255, 175), width=20)
    d2.line([(216, 784), (216, 224)], fill=(255, 255, 255, 175), width=20)

    # T-s saturation dome
    dome_pts = []
    for i in range(61):
        u = i / 60.0
        x = 264 + u * 480
        y = 756 - 440 * math.sin(math.pi * u) ** 1.35
        dome_pts.append((x, y))
    d2.line(dome_pts, fill=(255, 255, 255, 240), width=24, joint="curve")

    # Thermodynamic cycle highlight (Rankine / Carnot loop inside dome)
    loop = [(370, 680), (370, 444), (636, 444), (636, 680), (370, 680)]
    d2.polygon(loop[:-1], fill=(255, 255, 255, 58))
    d2.line(loop, fill=(255, 255, 255, 255), width=18, joint="curve")

    # Crisp state nodes
    for px, py in loop[:-1]:
        d2.ellipse((px - 22, py - 22, px + 22, py + 22), fill=(255, 255, 255, 255))

    final = Image.alpha_composite(im.convert("RGBA"), overlay).convert("RGB")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    final.save(out_path, "PNG", optimize=True)
    print(f"Generated iOS AppIcon: {out_path} ({final.size}, {final.mode})")


def prepare_www():
    questions = json.loads((ASSETS_SRC / "questions.json").read_text(encoding="utf-8"))
    formulas = json.loads((ASSETS_SRC / "formulas.json").read_text(encoding="utf-8"))

    if IOS_WWW.exists():
        shutil.rmtree(IOS_WWW)
    IOS_WWW.mkdir(parents=True, exist_ok=True)

    # Copy core static files
    for fname in ("index.html", "styles.css", "app.js"):
        shutil.copy2(ASSETS_SRC / fname, IOS_WWW / fname)

    # Copy subdirectories (figures, vendor, katex)
    for subdir in ("figures", "vendor", "katex"):
        src_dir = ASSETS_SRC / subdir
        if src_dir.exists():
            shutil.copytree(src_dir, IOS_WWW / subdir)

    # Generate data_bundle.js
    bundle = (
        "window.THERMO_QUESTIONS = " + json.dumps(questions, ensure_ascii=False) + ";\n"
        "window.THERMO_FORMULAS = " + json.dumps(formulas, ensure_ascii=False) + ";\n"
    )
    (IOS_WWW / "data_bundle.js").write_text(bundle, encoding="utf-8")

    figs = list((IOS_WWW / "figures").glob("*"))
    print(f"Prepared iOS www/: {len(questions)} questions, {len(formulas)} formula groups, {len(figs)} figures.")


if __name__ == "__main__":
    generate_ios_app_icon(ICON_OUT)
    prepare_www()
