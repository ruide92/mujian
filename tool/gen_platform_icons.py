"""Regenerate the Android and tvOS app icons from the mujian mark.

Same geometry as assets/mujian.svg and tool/gen_app_icon.py (white rounded
tile, two uprights and a lip). Android gets a dark adaptive background with
the white tile inside the 66dp safe zone, legacy mipmaps, the monochrome
(themed) layer, and status-bar notifications. tvOS gets its layered stack.

usage: python tool/gen_platform_icons.py
"""
import os
import struct
import sys
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ANDROID = os.path.join(ROOT, 'android', 'app', 'src', 'main', 'res')
TVOS = os.path.join(ROOT, 'tvos', 'Runner', 'Assets.xcassets', 'AppIcon.brandassets')

TILE = (0xFF, 0xFF, 0xFF, 0xFF)
INK = (0x0A, 0x0A, 0x0C, 0xFF)
SS = 4


def sd(px, py, x, y, w, h, r):
    qx = abs(px - (x + w / 2.0)) - (w / 2.0 - r)
    qy = abs(py - (y + h / 2.0)) - (h / 2.0 - r)
    ax, ay = max(qx, 0.0), max(qy, 0.0)
    return (ax * ax + ay * ay) ** 0.5 + min(max(qx, qy), 0.0) - r


def cov(px, py, shape, unit):
    # d is in unit space; convert to output pixels for a half-pixel feather.
    d = sd(px, py, *shape) * unit
    return max(0.0, min(1.0, 0.5 - d))


def render(w, h, layers, ss=SS):
    """layers: list of (rgba, shapes in 0..1 of the short edge), painted back to front."""
    unit = float(min(w, h))
    # A banner keeps the mark centred on its short edge.
    x0 = (w - unit) / 2.0 / unit
    out = []
    inv = 1.0 / (ss * ss)
    for j in range(h):
        row = []
        for i in range(w):
            cr = cg = cb = ca = 0.0
            for sj in range(ss):
                py = (j + (sj + 0.5) / ss) / unit
                for si in range(ss):
                    px = (i + (si + 0.5) / ss) / unit
                    # start transparent, paint layers back to front
                    col = (0.0, 0.0, 0.0, 0.0)
                    for rgba, shapes in layers:
                        c = 0.0
                        for s in shapes:
                            c = max(c, cov(px, py, (s[0] + x0,) + s[1:], unit))
                        if c <= 0:
                            continue
                        a = c + col[3] * (1 - c)
                        if a <= 0:
                            continue
                        col = tuple((rgba[k] * c + col[k] * col[3] * (1 - c)) / a for k in range(3)) + (a,)
                    cr += col[0] * col[3] * inv
                    cg += col[1] * col[3] * inv
                    cb += col[2] * col[3] * inv
                    ca += col[3] * inv
            if ca <= 0:
                row.append((0, 0, 0, 0))
            else:
                a = min(255, int(ca * 255 + 0.5))
                row.append((min(255, int(cr / ca + 0.5)), min(255, int(cg / ca + 0.5)), min(255, int(cb / ca + 0.5)), a))
        out.append(row)
    return out


def png_bytes(rows, w, h):
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        for p in rows[y]:
            raw += bytes(p)

    def chunk(tag, data):
        return struct.pack('>I', len(data)) + tag + data + struct.pack('>I', zlib.crc32(tag + data) & 0xFFFFFFFF)

    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(bytes(raw), 9)) + chunk(b'IEND', b''))


def write_png(path, rows, w, h):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'wb') as f:
        f.write(png_bytes(rows, w, h))
    print(f'  {path.replace(ROOT, "")} {w}x{h}')


def centered_tile(frac):
    s = frac
    o = (1.0 - s) / 2.0
    return (o, o, s)


def mark_layers(tile, r_ratio=0.28):
    x, y, s = tile
    r = s * r_ratio
    bw, bh = s * 0.18, s * 0.32
    side, top = x + s * 0.285, y + s * 0.21
    bars = [
        (side, top, bw, bh, bw / 2.0),
        (x + s - s * 0.285 - bw, top, bw, bh, bw / 2.0),
        (side, y + s - s * 0.21 - s * 0.18, s - 2 * s * 0.18, bw, bw / 2.0),
    ]
    return [(TILE, [(x, y, s, s, r)]), (INK, bars)]


def bars_only(tile):
    x, y, s = tile
    bw, bh = s * 0.18, s * 0.32
    side, top = x + s * 0.285, y + s * 0.21
    return [
        (side, top, bw, bh, bw / 2.0),
        (x + s - s * 0.285 - bw, top, bw, bh, bw / 2.0),
        (side, y + s - s * 0.21 - s * 0.18, s - 2 * s * 0.18, bw, bw / 2.0),
    ]


def android():
    print('Android')
    # Legacy launcher icons (pre-26): the adaptive look baked flat.
    for dpi, size in [('mdpi', 48), ('hdpi', 72), ('xhdpi', 96), ('xxhdpi', 144), ('xxxhdpi', 192)]:
        write_png(os.path.join(ANDROID, f'mipmap-{dpi}', 'ic_launcher.png'),
                  render(size, size, [(INK, [(0, 0, 1, 1, size * 0.22 / size)])] + mark_layers(centered_tile(0.61)), ss=3),
                  size, size)

    # Status-bar notification: white bars only, alpha mask.
    for dpi, size in [('mdpi', 24), ('hdpi', 36), ('xhdpi', 48), ('xxhdpi', 72), ('xxxhdpi', 96)]:
        write_png(os.path.join(ANDROID, f'drawable-{dpi}', 'ic_stat_notification.png'),
                  render(size, size, [((0xFF, 0xFF, 0xFF, 255), bars_only(centered_tile(0.86)))]),
                  size, size)


    # Android TV home banner: the mark on the brand dark.
    for dpi, w in [('xhdpi', 320), ('xxhdpi', 480), ('xxxhdpi', 640)]:
        h = w * 9 // 16
        write_png(os.path.join(ANDROID, f'drawable-{dpi}', 'tv_banner.png'),
                  render(w, h, [(INK, [(-1.0, -1.0, 9.0, 9.0, 0.0)])] + mark_layers(centered_tile(0.72)), ss=3), w, h)


VECTOR_HEAD = '''<?xml version="1.0" encoding="UTF-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
'''


def rr_path(x, y, w, h, r):
    k = 0.4477  # circle approximation for a quarter arc
    return (f'M{x + r},{y} L{x + w - r},{y} '
            f'C{x + w - r * (1 - k)},{y} {x + w},{y + r * (1 - k)} {x + w},{y + r} '
            f'L{x + w},{y + h - r} '
            f'C{x + w},{y + h - r * (1 - k)} {x + w - r * (1 - k)},{y + h} {x + w - r},{y + h} '
            f'L{x + r},{y + h} '
            f'C{x + r * (1 - k)},{y + h} {x},{y + h - r * (1 - k)} {x},{y + h - r} '
            f'L{x},{y + r} '
            f'C{x},{y + r * (1 - k)} {x + r * (1 - k)},{y} {x + r},{y} Z')


def android_vectors():
    # Foreground: the white tile with the dark bars, inside the 66dp safe zone.
    x = y = 21.0
    s = 66.0
    r = s * 0.28
    bw, bh = s * 0.18, s * 0.32
    side, top = x + s * 0.285, y + s * 0.21
    bars = [
        (side, top, bw, bh),
        (x + s - s * 0.285 - bw, top, bw, bh),
        (side, y + s - s * 0.21 - s * 0.18, s - 2 * s * 0.18, bw),
    ]
    fg = VECTOR_HEAD + f'    <path android:fillColor="#FFFFFFFF" android:pathData="{rr_path(x, y, s, s, r)}" />\n'
    fg += '    <path android:fillColor="#FF0A0A0C" android:pathData="' + ' '.join(rr_path(*b, bw / 2.0) for b in bars) + '" />\n</vector>\n'
    with open(os.path.join(ANDROID, 'drawable', 'ic_launcher_foreground.xml'), 'w', encoding='utf-8', newline='\n') as f:
        f.write(fg)
    # Monochrome (themed) layer: the bars alone, one colour.
    mono = VECTOR_HEAD + '    <path android:fillColor="#FFFFFFFF" android:pathData="' + ' '.join(rr_path(*b, bw / 2.0) for b in bars) + '" />\n</vector>\n'
    with open(os.path.join(ANDROID, 'drawable', 'ic_launcher_monochrome.xml'), 'w', encoding='utf-8', newline='\n') as f:
        f.write(mono)
    print('  adaptive foreground + monochrome vectors')


def set_bg_color(path, value):
    with open(path, encoding='utf-8') as f:
        text = f.read()
    import re
    new = re.sub(r'(<color name="ic_launcher_background">)[^<]*(</color>)', r'\g<1>' + value + r'\g<2>', text)
    if new != text:
        with open(path, 'w', encoding='utf-8', newline='\n') as f:
            f.write(new)
    print(f'  {path.replace(ROOT, "")} -> {value}')


def tvos():
    print('tvOS')
    for stack in ['App Icon.imagestack', 'App Icon - App Store.imagestack']:
        base = os.path.join(TVOS, stack)
        for layer, colour in [('Back', INK), ('Middle', None), ('Front', 'mark')]:
            d = os.path.join(base, f'{layer}.imagestacklayer', 'Content.imageset')
            for name in sorted(os.listdir(d)):
                if not name.endswith('.png'):
                    continue
                path = os.path.join(d, name)
                with open(path, 'rb') as f:
                    head = f.read(24)
                w, h = struct.unpack('>II', head[16:24])
                if layer == 'Middle':
                    rows = [[(0, 0, 0, 0)] * w for _ in range(h)]
                elif layer == 'Back':
                    rows = [[colour] * w for _ in range(h)]
                else:
                    rows = render(w, h, mark_layers(centered_tile(0.72)), ss=3)
                write_png(path, rows, w, h)


if __name__ == '__main__':
    only = sys.argv[1] if len(sys.argv) > 1 else 'all'
    if only in ('all', 'android'):
        android()
        android_vectors()
        set_bg_color(os.path.join(ANDROID, 'values', 'colors.xml'), '#0A0A0C')
        set_bg_color(os.path.join(ANDROID, 'values-night', 'colors.xml'), '#0A0A0C')
    if only in ('all', 'tvos'):
        tvos()
