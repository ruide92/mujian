#!/usr/bin/env python3
"""Regenerate the Windows brand icon set from the mark defined in assets/mujian.svg.

Everything here is drawn from the same four numbers as the SVG, so the three
artefacts cannot drift apart:

* windows/runner/resources/app_icon.ico - embedded in mujian.exe by Runner.rc
  (IDI_APP_ICON). 16-128 are BMP entries and 256 is a PNG entry, the layout
  Windows itself writes. An all-PNG ICO renders in Explorer's folder view but
  fails when used as an icon *source* (shortcut IconLocation, LoadImage), which
  is what made the desktop shortcut show a blank page.
* assets/mujian.png - the in-app mark (sign-in screen 64px, About 80px).
* assets/tray_icon.ico - the system tray icon. tray_manager's Windows side
  loads it with LoadImage, so it must be an ICO; the black plate is kept
  because a bare white glyph disappears on a light taskbar.

The MSIX tile images under windows/msix/assets are a separate set with their
own size list; regenerate those alongside this script when the mark changes.

    python scripts/codegen/generate_windows_icons.py
"""

from __future__ import annotations

import struct
from io import BytesIO
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]

# Geometry in the SVG's 1024 viewBox.
BASE = 1024
SS = 4  # supersampling factor for the master
CANVAS = BASE * SS

PLATE = (0x0A, 0x0A, 0x0C, 255)
MARK = (0xFF, 0xFF, 0xFF, 255)

R_PLATE = 287.0
R_MARK = 92.2
EYE_LEFT = (291.8, 200.0, 184.3, 400.0)
EYE_RIGHT = (547.8, 200.0, 184.3, 400.0)
MOUTH = (291.8, 640.0, 440.3, 184.3)

APP_ICON_SIZES = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]
TRAY_ICON_SIZES = [16, 20, 24, 32, 48, 64]


def render_master() -> Image.Image:
    img = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    def rounded(x, y, w, h, r, fill):
        draw.rounded_rectangle(
            [round(x * SS), round(y * SS), round((x + w) * SS) - 1, round((y + h) * SS) - 1],
            radius=round(r * SS),
            fill=fill,
        )

    rounded(0, 0, BASE, BASE, R_PLATE, PLATE)
    for x, y, w, h in (EYE_LEFT, EYE_RIGHT, MOUTH):
        rounded(x, y, w, h, R_MARK, MARK)
    return img


def scaled(master: Image.Image, size: int, pad_ratio: float = 0.0) -> Image.Image:
    """Downsample the master, optionally insetting it inside a transparent box."""
    if pad_ratio <= 0:
        return master.resize((size, size), Image.LANCZOS)
    inner = max(1, round(size * (1 - 2 * pad_ratio)))
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    offset = (size - inner) // 2
    out.alpha_composite(master.resize((inner, inner), Image.LANCZOS), (offset, offset))
    return out


def png_bytes(img: Image.Image) -> bytes:
    buf = BytesIO()
    img.save(buf, format="PNG", optimize=True)
    return buf.getvalue()


def bmp_entry(img: Image.Image) -> bytes:
    """32bpp BGRA, bottom-up, followed by the 1bpp AND mask Windows expects."""
    width, height = img.size
    pixels = img.convert("RGBA").load()
    rows = []
    for y in range(height - 1, -1, -1):
        row = bytearray()
        for x in range(width):
            r, g, b, a = pixels[x, y]
            row += bytes((b, g, r, a))
        rows.append(bytes(row))
    xor = b"".join(rows)
    mask_stride = ((width + 31) // 32) * 4
    and_mask = b"\x00" * (mask_stride * height)
    header = struct.pack(
        "<IiiHHIIiiII", 40, width, height * 2, 1, 32, 0, len(xor) + len(and_mask), 0, 0, 0, 0
    )
    return header + xor + and_mask


def write_ico(path: Path, master: Image.Image, sizes: list[int], pad_ratio: float = 0.0) -> int:
    blobs: list[tuple[int, bytes]] = []
    for size in sizes:
        img = scaled(master, size, pad_ratio)
        # 256 is stored as PNG by every Windows tool; small sizes stay BMP.
        blobs.append((size, png_bytes(img) if size >= 256 else bmp_entry(img)))

    out = bytearray(struct.pack("<HHH", 0, 1, len(blobs)))
    offset = 6 + 16 * len(blobs)
    for size, blob in blobs:
        dim = 0 if size >= 256 else size
        out += struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(blob), offset)
        offset += len(blob)
    for _, blob in blobs:
        out += blob

    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(bytes(out))
    return len(out)


def main() -> None:
    master = render_master()

    app_ico = ROOT / "windows" / "runner" / "resources" / "app_icon.ico"
    size = write_ico(app_ico, master, APP_ICON_SIZES)
    print(f"{app_ico.relative_to(ROOT)}  {size} bytes  {len(APP_ICON_SIZES)} entries")

    png_path = ROOT / "assets" / "mujian.png"
    scaled(master, 1024).save(png_path, format="PNG", optimize=True)
    print(f"{png_path.relative_to(ROOT)}  {png_path.stat().st_size} bytes")

    tray_ico = ROOT / "assets" / "tray_icon.ico"
    size = write_ico(tray_ico, master, TRAY_ICON_SIZES, pad_ratio=0.02)
    print(f"{tray_ico.relative_to(ROOT)}  {size} bytes  {len(TRAY_ICON_SIZES)} entries")


if __name__ == "__main__":
    main()
