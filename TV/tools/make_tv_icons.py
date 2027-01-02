#!/usr/bin/env python3
"""Builds the Apple TV app icon (two layers, for the tvOS parallax tilt) and Top Shelf images
from the iPhone icon, into TV/Assets.xcassets. Run again after changing App/.../AppIcon.png."""
import json
import os
import sys
from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SRC = os.path.join(ROOT, "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
OUT = os.path.join(ROOT, "TV/Assets.xcassets/App Icon & Top Shelf Image.brandassets")
INFO = {"author": "xcode", "version": 1}


def split(icon):
    """Front: the white K. Back: the sky with the K painted over in the row's sky colour."""
    icon = icon.convert("RGB")
    w, h = icon.size
    front = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    back = icon.copy()
    src, f, b = icon.load(), front.load(), back.load()
    for y in range(h):
        row = src[8, y]
        for x in range(w):
            r, g, bl = src[x, y]
            white = min(r, g, bl)
            if white > 200 and abs(r - bl) < 30:
                # Soft edge: how white the pixel is decides how opaque it is in front.
                a = int(max(0, min(255, (white - 200) * 255 / 55)))
                f[x, y] = (255, 255, 255, a)
                if a > 40:
                    b[x, y] = row
    return front, back


def canvas(layer, size, opaque, icon_h_frac=1.0):
    """Puts a square layer in the middle of a wide canvas; the sides get each row's sky colour."""
    W, H = size
    side = int(H * icon_h_frac)
    scaled = layer.resize((side, side), Image.LANCZOS)
    if opaque:
        out = Image.new("RGB", (W, H))
        px, sp = out.load(), scaled.load()
        for y in range(H):
            sy = min(side - 1, max(0, y - (H - side) // 2))
            left, right = sp[2, sy][:3], sp[side - 3, sy][:3]
            for x in range(W):
                px[x, y] = left if x < W // 2 else right
        out.paste(scaled, ((W - side) // 2, (H - side) // 2))
        return out
    out = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    out.paste(scaled, ((W - side) // 2, (H - side) // 2), scaled)
    return out


def write_json(path, data):
    os.makedirs(path, exist_ok=True)
    with open(os.path.join(path, "Contents.json"), "w") as fh:
        json.dump(data, fh, indent=2)
        fh.write("\n")


def imageset(path, name, images):
    """images: list of (scale, PIL image)."""
    entries = []
    for scale, im in images:
        fn = f"{name}{'' if scale == '1x' else '@' + scale}.png"
        os.makedirs(path, exist_ok=True)
        im.save(os.path.join(path, fn))
        entries.append({"filename": fn, "idiom": "tv", "scale": scale})
    write_json(path, {"images": entries, "info": INFO})


def stack(path, front, back, size, scales):
    W, H = size
    write_json(path, {"info": INFO, "layers": [{"filename": "Front.imagestacklayer"}, {"filename": "Back.imagestacklayer"}]})
    for lname, layer, opaque in (("Front", front, False), ("Back", back, True)):
        lpath = os.path.join(path, f"{lname}.imagestacklayer")
        write_json(lpath, {"info": INFO})
        imgs = []
        for s in scales:
            k = int(s[0])
            imgs.append((s, canvas(layer, (W * k, H * k), opaque, 1.0)))
        imageset(os.path.join(lpath, "Content.imageset"), lname.lower(), imgs)


def main():
    icon = Image.open(SRC)
    front, back = split(icon)
    write_json(os.path.dirname(OUT), {"info": INFO})
    write_json(OUT, {"assets": [
        {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
        {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
        {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
        {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
    ], "info": INFO})
    stack(os.path.join(OUT, "App Icon.imagestack"), front, back, (400, 240), ["1x", "2x"])
    stack(os.path.join(OUT, "App Icon - App Store.imagestack"), front, back, (1280, 768), ["1x"])
    full = icon.convert("RGB")
    for name, (W, H) in (("Top Shelf Image", (1920, 720)), ("Top Shelf Image Wide", (2320, 720))):
        imageset(os.path.join(OUT, f"{name}.imageset"), "topshelf",
                 [("1x", canvas(full, (W, H), True, 0.8)), ("2x", canvas(full, (W * 2, H * 2), True, 0.8))])
    print("wrote", OUT)


if __name__ == "__main__":
    sys.exit(main())
