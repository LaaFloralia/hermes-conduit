#!/usr/bin/env python3
"""widget_stills.py --write|--check [ids]: derive the widget stills from the adopted staff art.

LAAEmployee-<id>-hero    <id>-hero-1024.png trimmed to its figure, 560 px tall (LAAEmployeeWidgetConfigurationTests)
LAAStaffAvatar-<id>      <id>-avatar-512.png at 144 px
Run it after every change under docs/laa/assets/staff; --check fails when a widget still shows older art.
"""
import os, sys
import numpy as np
from PIL import Image

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../../.."))
ART = f"{ROOT}/docs/laa/assets/staff"
RES = f"{ROOT}/ConduitWidgets/Resources"
HEIGHT, AVATAR, LIMIT = 560, 144, 6.0


def trim(image):
    return image.crop(image.getchannel("A").point(lambda v: 255 * (v > 8)).getbbox())


def hero(path):
    figure = trim(Image.open(path).convert("RGBA"))
    return trim(figure.resize((round(figure.width * HEIGHT / figure.height), HEIGHT), Image.LANCZOS))


def figure(image):
    solid = image.crop(image.getchannel("A").point(lambda v: 255 * (v > 128)).getbbox()).resize((64, 64), Image.LANCZOS)
    flat = Image.new("RGB", (64, 64), "#888888")
    flat.paste(solid, (0, 0), solid)
    return np.asarray(flat).astype(float)


def main():
    mode, only = sys.argv[1], set(sys.argv[2:])
    stale = []
    for name in sorted(os.listdir(ART)):
        slots = [(f"{RES}/LAAStaff.xcassets/LAAEmployee-{name}-hero.imageset/LAAEmployee-{name}-hero.png", f"{ART}/{name}/{name}-hero-1024.png", hero),
                 (f"{RES}/LAAStaffAvatars.xcassets/LAAStaffAvatar-{name}.imageset/LAAStaffAvatar-{name}.png", f"{ART}/{name}/{name}-avatar-512.png",
                  lambda p: Image.open(p).convert("RGBA").resize((AVATAR, AVATAR), Image.LANCZOS))]
        for target, source, make in slots:
            if (only and name not in only) or not os.path.exists(target) or not os.path.exists(source):
                continue
            if mode == "--write":
                make(source).save(target, optimize=True)
            image = Image.open(target).convert("RGBA")
            difference = np.abs(figure(image) - figure(Image.open(source).convert("RGBA"))).mean()
            loose = make is hero and trim(image).size != image.size
            if difference > LIMIT or loose:
                stale.append(f"{os.path.basename(target)}: {'not trimmed' if loose else f'differs from the adopted art ({difference:.1f})'}")
    print("\n".join(stale) or "widget stills match the adopted art")
    sys.exit(1 if stale else 0)


if __name__ == "__main__":
    main()
