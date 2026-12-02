"""Regenerate a strictly standard multi-size Windows .ico from the app's SVG geometry.

Why this exists: the shipped app_icon.ico stored *every* frame as PNG. Windows
tolerates that for 256x256 only; small PNG frames break GDI+ / third-party
shells / some installer tooling even when user32!LoadImage happens to cope.
This writes uncompressed 32bpp DIB frames for 16..128 and a PNG frame for 256
(the one size Windows officially supports as PNG), with planes=1 and the AND
mask present, which is what every icon authoring tool emits.

Geometry is the same source as assets/mujian.svg (viewBox 0 0 1024 1024),
rasterised with signed-distance coverage so the result is resolution
independent and free of the aliasing a naive nearest-neighbour downscale gives.
"""
import os
import struct
import sys
import zlib

S = 1024.0
BG = (0xFF, 0xFF, 0xFF, 255)
FG = (0x0A, 0x0A, 0x0C, 255)

# (x, y, w, h, r) from assets/mujian.svg
# Same fractions as BrandMark in lib/widgets/brand_mark.dart: uprights at
# 28.5% from the left/right, 18% wide, 21% from the top and 32% tall; the lip
# spans between them, 18% tall, 21% from the bottom.
BG_RECT = (0.0, 0.0, 1024.0, 1024.0, 287.0)
CAPS = [
    (291.8, 215.0, 184.3, 327.7, 92.2),
    (547.8, 215.0, 184.3, 327.7, 92.2),
    (291.8, 522.3, 440.3, 184.3, 92.2),
]

SIZES = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]
SS = 4  # supersample factor per axis


def sd_round_rect(px, py, x, y, w, h, r):
    cx = x + w / 2.0
    cy = y + h / 2.0
    hw = w / 2.0
    hh = h / 2.0
    qx = abs(px - cx) - (hw - r)
    qy = abs(py - cy) - (hh - r)
    ax = qx if qx > 0 else 0.0
    ay = qy if qy > 0 else 0.0
    outside = (ax * ax + ay * ay) ** 0.5
    inside = qx if qx > qy else qy
    if inside > 0:
        inside = 0.0
    return outside + inside - r


def render(size):
    """Return list of RGBA rows, top-down, size x size."""
    n = size * SS
    scale = n / S              # device px per SVG unit
    unit = S / n               # SVG units per device px
    acc = [0.0] * (size * size * 4)
    inv = 1.0 / (SS * SS)
    for j in range(n):
        py = (j + 0.5) * unit
        row = j // SS
        for i in range(n):
            px = (i + 0.5) * unit
            # background coverage
            d = sd_round_rect(px, py, *BG_RECT) * scale
            cb = 0.5 - d
            cb = 0.0 if cb < 0 else (1.0 if cb > 1 else cb)
            if cb <= 0:
                continue
            col = BG
            # foreground layers composited over background
            for shp in CAPS:
                df = sd_round_rect(px, py, *shp) * scale
                cf = 0.5 - df
                cf = 0.0 if cf < 0 else (1.0 if cf > 1 else cf)
                if cf <= 0:
                    continue
                r = col[0] + (FG[0] - col[0]) * cf
                g = col[1] + (FG[1] - col[1]) * cf
                b = col[2] + (FG[2] - col[2]) * cf
                a = col[3] + (FG[3] - col[3]) * cf
                col = (r, g, b, a)
            k = (row * size + (i // SS)) * 4
            acc[k] += col[0] * cb * inv
            acc[k + 1] += col[1] * cb * inv
            acc[k + 2] += col[2] * cb * inv
            acc[k + 3] += col[3] * cb * inv
    out = []
    for y in range(size):
        row = []
        for x in range(size):
            k = (y * size + x) * 4
            row.append((int(acc[k] + 0.5), int(acc[k + 1] + 0.5),
                        int(acc[k + 2] + 0.5), int(acc[k + 3] + 0.5)))
        out.append(row)
    return out


def png_bytes(rows, size):
    raw = bytearray()
    for y in range(size):
        raw.append(0)
        for (r, g, b, a) in rows[y]:
            raw += bytes((r, g, b, a))

    def chunk(tag, data):
        return (struct.pack('>I', len(data)) + tag + data
                + struct.pack('>I', zlib.crc32(tag + data) & 0xFFFFFFFF))

    out = b'\x89PNG\r\n\x1a\n'
    out += chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0))
    out += chunk(b'IDAT', zlib.compress(bytes(raw), 9))
    out += chunk(b'IEND', b'')
    return out


def dib_bytes(rows, size):
    """BITMAPINFOHEADER + bottom-up BGRA + 1bpp AND mask (rows 4-byte aligned)."""
    hdr = struct.pack('<IiiHHIIiiII', 40, size, size * 2, 1, 32, 0,
                      size * size * 4, 0, 0, 0, 0)
    xor = bytearray()
    for y in range(size - 1, -1, -1):
        for (r, g, b, a) in rows[y]:
            xor += bytes((b, g, r, a))
    # AND mask: 1 = transparent. All-zero for a 32bpp alpha icon, but must exist.
    mask_row = ((size + 31) // 32) * 4
    mask = bytearray()
    for y in range(size - 1, -1, -1):
        bits = bytearray(mask_row)
        for x in range(size):
            if rows[y][x][3] == 0:
                bits[x // 8] |= (0x80 >> (x % 8))
        mask += bits
    return hdr + bytes(xor) + bytes(mask)


def build(out_path):
    frames = []
    for size in SIZES:
        rows = render(size)
        data = png_bytes(rows, size) if size == 256 else dib_bytes(rows, size)
        frames.append((size, data))
        print(f'  {size:3d}x{size:<3d} {"PNG" if size == 256 else "DIB 32bpp"}  {len(data):>7d} bytes')

    header = struct.pack('<HHH', 0, 1, len(frames))
    offset = 6 + 16 * len(frames)
    entries = b''
    payload = b''
    for size, data in frames:
        dim = 0 if size >= 256 else size
        entries += struct.pack('<BBBBHHII', dim, dim, 0, 0, 1, 32, len(data), offset)
        offset += len(data)
        payload += data
    blob = header + entries + payload
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    with open(out_path, 'wb') as f:
        f.write(blob)
    print(f'wrote {out_path} ({len(blob)} bytes, {len(frames)} frames)')


if __name__ == '__main__':
    build(sys.argv[1] if len(sys.argv) > 1
          else r'D:\mujian\windows\runner\resources\app_icon.ico')
