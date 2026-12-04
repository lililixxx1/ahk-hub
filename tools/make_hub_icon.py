#!/usr/bin/env python3
"""生成 AHK Hub 的托盘图标：一个"集线器/汇流"图形（多个小点汇入一个大点）。

纯标准库（struct + zlib），无第三方依赖，与 boss-key/tools/make_icons.py 同思路但不共享代码。

    python tools/make_hub_icon.py

输出到 ../icons/ 下：
    hub.ico   —— 多尺寸（16/20/24/32/48 BMP + 256 PNG）
"""

import math
import os
import struct
import zlib

SMALL_SIZES = (16, 20, 24, 32, 48)
PNG_SIZE = 256

# 调色板：深蓝灰底 + 亮青汇流点（与 BossKey 的键帽蓝作区分）
BG_DARK = (0x1A, 0x24, 0x33)
CYAN = (0x22, 0xC5, 0xE0)
CYAN_DIM = (0x16, 0x7C, 0x92)
WHITE = (0xFF, 0xFF, 0xFF)


def sdf_circle(x, y, cx, cy, r):
    return math.sqrt((x - cx) ** 2 + (y - cy) ** 2) - r


def sdf_round_rect(x, y, cx, cy, hw, hh, r):
    qx = abs(x - cx) - hw + r
    qy = abs(y - cy) - hh + r
    ax, ay = max(qx, 0.0), max(qy, 0.0)
    return math.sqrt(ax * ax + ay * ay) + min(max(qx, qy), 0.0) - r


def draw(x, y):
    """归一化坐标 [0,1] -> RGBA。中心一个大的汇流点，四周三个小点用线连到中心。

    形态：一个圆环状底座 + 中心亮点 + 三条辐条 → 表达"多合一"。
    """
    cx, cy = 0.5, 0.5

    # 底座：圆角方形，深蓝灰
    d_base = sdf_round_rect(x, y, cx, cy, 0.42, 0.42, 0.12)
    a_base = 1.0 if d_base < 0 else 0.0
    if a_base == 0.0:
        return (0, 0, 0, 0)

    # 三条辐条：从中心指向三个方向（0°, 120°, 240°）
    spoke_r = 0.30
    spoke_w = 0.030
    best_spoke = 1e9
    for deg in (270, 30, 150):          # 上、右下、左下
        ang = math.radians(deg)
        ex, ey = cx + math.cos(ang) * spoke_r, cy + math.sin(ang) * spoke_r
        # 线段 SDF
        px, py = x - cx, y - cy
        dx, dy = ex - cx, ey - cy
        L2 = dx * dx + dy * dy
        t = max(0.0, min(1.0, (px * dx + py * dy) / L2))
        qx, qy = px - t * dx, py - t * dy
        d = math.sqrt(qx * qx + qy * qy) - spoke_w
        if d < best_spoke:
            best_spoke = d

    # 三个端点小圆
    best_dot = 1e9
    for deg in (270, 30, 150):
        ang = math.radians(deg)
        ex, ey = cx + math.cos(ang) * spoke_r, cy + math.sin(ang) * spoke_r
        d = sdf_circle(x, y, ex, ey, 0.075)
        if d < best_dot:
            best_dot = d

    # 中心大圆
    d_hub = sdf_circle(x, y, cx, cy, 0.125)

    # 合成：底座深色；辐条暗青；端点青；中心亮青偏白
    r, g, b = BG_DARK
    if best_spoke < 0:
        r, g, b = CYAN_DIM
    if best_dot < 0:
        r, g, b = CYAN
    if d_hub < 0:
        # 中心做一个高光渐变，从左上偏白到右下青
        t = ((x - (cx - 0.12)) / 0.24) * 0.5 + ((y - (cy - 0.12)) / 0.24) * 0.5
        t = max(0.0, min(1.0, t))
        r = int(WHITE[0] * (1 - t) + CYAN[0] * t)
        g = int(WHITE[1] * (1 - t) + CYAN[1] * t)
        b = int(WHITE[2] * (1 - t) + CYAN[2] * t)

    return (r, g, b, 255)


def render_bmp(size):
    """渲染出 size×size 的 BGRA 行（自下而上），返回 (header_bytes, pixel_bytes)。"""
    rows = []
    sub = 4  # 每像素超采样 4×4 做抗锯齿
    for py in range(size - 1, -1, -1):
        row = bytearray()
        for px in range(size):
            acc_r = acc_g = acc_b = acc_a = 0
            for sy in range(sub):
                for sx in range(sub):
                    x = (px + (sx + 0.5) / sub) / size
                    y = (py + (sy + 0.5) / sub) / size
                    cr, cg, cb, ca = draw(x, y)
                    acc_r += cr * ca
                    acc_g += cg * ca
                    acc_b += cb * ca
                    acc_a += ca
            n = sub * sub
            if acc_a > 0:
                r = int(acc_r / acc_a)
                g = int(acc_g / acc_a)
                b = int(acc_b / acc_a)
            else:
                r = g = b = 0
            a = int(acc_a / n)
            row += bytes((b, g, r, a))     # BGRA
        rows.append(bytes(row))
    pixels = b''.join(rows)

    # AND 掩码：32bpp 时 alpha 通道生效，掩码应全 0，每行按 4 字节对齐
    mask_row = ((size + 31) // 32) * 4
    mask = b'\x00' * (mask_row * size)
    body = pixels + mask

    # BITMAPINFOHEADER: biSizeImage 应包含 XOR 位图 + AND 掩码的总字节数
    hdr = struct.pack('<IiiHHIIiiII', 40, size, size * 2, 1, 32, 0, len(body), 0, 0, 0, 0)
    return hdr, body


def render_png(size):
    raw = bytearray()
    for py in range(size):
        raw.append(0)  # filter type 0
        for px in range(size):
            r, g, b, a = draw((px + 0.5) / size, (py + 0.5) / size)
            raw += bytes((r, g, b, a))

    def make_chunk(tag, data):
        # PNG chunk 格式：长度(4) + 类型(4) + 数据 + CRC(4)
        t = tag.encode('ascii')
        return struct.pack('>I', len(data)) + t + data + struct.pack(
            '>I', zlib.crc32(t + data) & 0xFFFFFFFF)

    ihdr = struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0)  # 8bit RGBA
    idat = zlib.compress(bytes(raw), 9)
    png = (b'\x89PNG\r\n\x1a\n'
           + make_chunk('IHDR', ihdr)
           + make_chunk('IDAT', idat)
           + make_chunk('IEND', b''))
    return png


def build_ico(entries):
    """entries: [(size, is_png, payload)] -> ico 字节流"""
    count = len(entries)
    header = struct.pack('<HHH', 0, 1, count)
    offset = 6 + 16 * count
    dir_entries = b''
    data = b''
    for size, is_png, payload in entries:
        w = 0 if size >= 256 else size
        h = 0 if size >= 256 else size
        bpp = 32
        nplanes = 1
        size_bytes = len(payload)
        dir_entries += struct.pack('<BBBBHHII', w, h, 0, 0, nplanes, bpp, size_bytes, offset)
        data += payload
        offset += size_bytes
    return header + dir_entries + data


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    out_dir = os.path.join(here, '..', 'icons')
    os.makedirs(out_dir, exist_ok=True)

    entries = []
    for s in SMALL_SIZES:
        hdr, px = render_bmp(s)
        entries.append((s, False, hdr + px))
    entries.append((PNG_SIZE, True, render_png(PNG_SIZE)))

    ico = build_ico(entries)
    out = os.path.join(out_dir, 'hub.ico')
    with open(out, 'wb') as f:
        f.write(ico)
    print(f'wrote {out} ({len(ico)} bytes, {len(entries)} sizes)')

    # 同时导出 PNG 预览，方便肉眼确认
    png_out = os.path.join(out_dir, 'hub-preview.png')
    with open(png_out, 'wb') as f:
        f.write(render_png(256))
    print(f'wrote {png_out}')


if __name__ == '__main__':
    main()
