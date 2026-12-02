"""Capture the running 幕间 window by its own rect (not the whole desktop).

usage: python tool/shot_window.py OUT.png [width height]
  optional width/height: resize the window first, so the capture is a known size.
"""
import ctypes
import ctypes.wintypes as w
import struct
import sys
import time
import zlib

user32 = ctypes.WinDLL('user32')
gdi32 = ctypes.WinDLL('gdi32')
user32.SetProcessDPIAware()


def find_window(needles):
    found = []

    @ctypes.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
    def cb(h, _):
        if not user32.IsWindowVisible(h):
            return True
        n = user32.GetWindowTextLengthW(h)
        buf = ctypes.create_unicode_buffer(n + 2)
        user32.GetWindowTextW(h, buf, n + 2)
        pid = w.DWORD()
        user32.GetWindowThreadProcessId(h, ctypes.byref(pid))
        title = buf.value
        for needle in needles:
            if needle in title:
                found.append((h, title, pid.value))
        return True

    user32.EnumWindows(cb, 0)
    return found


def shoot(path, L, T, W, H):
    hdc = user32.GetDC(0)
    mdc = gdi32.CreateCompatibleDC(hdc)
    bmp = gdi32.CreateCompatibleBitmap(hdc, W, H)
    gdi32.SelectObject(mdc, bmp)

    class BMI(ctypes.Structure):
        _fields_ = [('biSize', w.DWORD), ('biWidth', w.LONG), ('biHeight', w.LONG),
                    ('biPlanes', w.WORD), ('biBitCount', w.WORD), ('biCompression', w.DWORD),
                    ('biSizeImage', w.DWORD), ('biXPelsPerMeter', w.LONG),
                    ('biYPelsPerMeter', w.LONG), ('biClrUsed', w.DWORD),
                    ('biClrImportant', w.DWORD)]

    bi = BMI()
    bi.biSize = ctypes.sizeof(BMI)
    bi.biWidth = W
    bi.biHeight = -H
    bi.biPlanes = 1
    bi.biBitCount = 32
    buf = ctypes.create_string_buffer(W * H * 4)
    gdi32.BitBlt(mdc, 0, 0, W, H, hdc, L, T, 0x00CC0020)
    gdi32.GetDIBits(mdc, bmp, 0, H, buf, ctypes.byref(bi), 0)
    raw = bytearray()
    for y in range(H):
        line = buf.raw[y * W * 4:(y + 1) * W * 4]
        raw.append(0)
        rgb = bytearray(W * 3)
        rgb[0::3] = line[2::4]
        rgb[1::3] = line[1::4]
        rgb[2::3] = line[0::4]
        raw += rgb

    def chunk(t, data):
        return struct.pack('>I', len(data)) + t + data + struct.pack('>I', zlib.crc32(t + data) & 0xFFFFFFFF)

    open(path, 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', W, H, 8, 2, 0, 0, 0))
                            + chunk(b'IDAT', zlib.compress(bytes(raw), 6)) + chunk(b'IEND', b''))


if __name__ == '__main__':
    out = sys.argv[1]
    want_w = int(sys.argv[2]) if len(sys.argv) > 2 else 0
    want_h = int(sys.argv[3]) if len(sys.argv) > 3 else 0
    wins = find_window(['幕间', 'mujian', 'Mujian'])
    print('candidates:', wins)
    if not wins:
        sys.exit('no 幕间 window')
    h = wins[0][0]
    if want_w:
        user32.ShowWindow(h, 9)  # SW_RESTORE
        user32.SetWindowPos(h, 0, 0, 0, want_w, want_h, 0x0004 | 0x0010)  # NOZORDER | NOACTIVATE
    user32.ShowWindow(h, 9)
    user32.SetForegroundWindow(h)
    time.sleep(1.6)
    r = w.RECT()
    user32.GetClientRect(h, ctypes.byref(r))
    pt = w.POINT(0, 0)
    user32.ClientToScreen(h, ctypes.byref(pt))
    W, H = r.right - r.left, r.bottom - r.top
    print('client at', pt.x, pt.y, 'size', W, H, 'fg=', user32.GetForegroundWindow() == h)
    shoot(out, pt.x, pt.y, W, H)
    print('wrote', out)
