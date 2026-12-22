#!/usr/bin/env python3
"""Draws the disk image's window background: Resources/dmg/background.png and background@2x.png.

The window is 640 by 340 points. Pillowcast's icon sits at (170, 190) and the Applications
shortcut at (470, 190), matching scripts/dmg-settings.py. Finder draws the icon labels itself
(black in Light Mode, white in Dark Mode), so the band behind them is a middle tone either reads on.
Needs Pillow and the Inter font. Run it again after changing the layout, and commit the PNGs.
"""
import math
import os
from PIL import Image, ImageDraw, ImageFilter, ImageFont

W, H = 640, 340
APP, APPS = (170, 190), (470, 190)
OUT = os.path.join(os.path.dirname(__file__), "..", "Resources", "dmg")
FONT_DIRS = ["/usr/share/fonts", "/usr/local/share/fonts", os.path.expanduser("~/Library/Fonts"), "/Library/Fonts"]


def font(name, size):
    for d in FONT_DIRS:
        for root, _, files in os.walk(d):
            if name in files:
                return ImageFont.truetype(os.path.join(root, name), size)
    raise SystemExit(f"Font {name} not found")


def lerp(a, b, t):
    return tuple(round(x + (y - x) * t) for x, y in zip(a, b))


def draw(scale):
    w, h = W * scale, H * scale
    # Night sky at the top, easing into a lavender band where Finder writes the labels:
    # that tone has about 4.5:1 contrast with both black and white text.
    top, band = (16, 14, 30), (126, 116, 200)
    img = Image.new("RGB", (w, h))
    px = ImageDraw.Draw(img)
    for y in range(h):
        t = min(1, y / (h * 0.62))
        t = t * t * (3 - 2 * t)
        px.line([(0, y), (w, y)], fill=lerp(top, band, t))

    # A soft moon glow behind the title, and a few stars.
    glow = Image.new("L", (w, h), 0)
    ImageDraw.Draw(glow).ellipse([w * 0.3, -h * 0.35, w * 0.7, h * 0.3], fill=90)
    glow = glow.filter(ImageFilter.GaussianBlur(60 * scale))
    img = Image.composite(Image.new("RGB", (w, h), (168, 153, 255)), img, glow)
    d = ImageDraw.Draw(img, "RGBA")
    for i in range(46):
        x = (i * 9301 + 49297) % 233280 / 233280 * w
        y = ((i * 7919 + 1237) % 104729) / 104729 * h * 0.42
        r = (0.6 + (i % 3) * 0.35) * scale
        a = 70 + (i * 37) % 120
        if abs(x - w / 2) < 190 * scale and 26 * scale < y < 92 * scale:
            continue  # Keep the title clear.
        d.ellipse([x - r, y - r, x + r, y + r], fill=(255, 255, 255, a))

    title = font_any(["Inter-SemiBold.otf", "Inter-SemiBold.ttf", "InterDisplay-SemiBold.otf"], 21 * scale)
    sub = font_any(["Inter-Regular.otf", "Inter-Regular.ttf"], 13 * scale)
    d.text((w / 2, 46 * scale), "Install Pillowcast", font=title, fill=(255, 255, 255, 245), anchor="mm")
    d.text((w / 2, 74 * scale), "Drag the app onto your Applications folder", font=sub, fill=(214, 208, 255, 210), anchor="mm")

    # The arrow from the app to Applications: a gentle arc with a rounded head.
    x0, x1, y = (APP[0] + 78) * scale, (APPS[0] - 78) * scale, (APP[1] - 6) * scale
    pts = []
    for i in range(41):
        t = i / 40
        pts.append((x0 + (x1 - x0) * t, y - math.sin(math.pi * t) * 16 * scale))
    for i in range(len(pts) - 1):
        a = 120 + round(120 * i / (len(pts) - 1))
        d.line([pts[i], pts[i + 1]], fill=(232, 226, 255, a), width=round(3.2 * scale))
    ex, ey = pts[-1]
    ang = math.atan2(pts[-1][1] - pts[-4][1], pts[-1][0] - pts[-4][0])
    s = 11 * scale
    for side in (-1, 1):
        hx = ex - s * math.cos(ang + side * 0.6)
        hy = ey - s * math.sin(ang + side * 0.6)
        d.line([(hx, hy), (ex, ey)], fill=(232, 226, 255, 240), width=round(3.2 * scale))
    r = 1.6 * scale
    d.ellipse([ex - r, ey - r, ex + r, ey + r], fill=(232, 226, 255, 240))
    return img


def font_any(names, size):
    for n in names:
        try:
            return font(n, size)
        except SystemExit:
            pass
    raise SystemExit(f"None of {names} found")


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    draw(1).save(os.path.join(OUT, "background.png"), optimize=True)
    draw(2).save(os.path.join(OUT, "background@2x.png"), optimize=True)
    print("Wrote", os.path.normpath(OUT))
