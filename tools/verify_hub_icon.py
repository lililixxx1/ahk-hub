#!/usr/bin/env python3
"""校验 hub.ico 的结构合法性 + 做基本的像素统计（不依赖视觉模型）。

检查项：
1. ICONDIR 头正确（type=1，count 正确）
2. 每个目录项偏移/大小落在文件范围内，不重叠
3. BMP 尺寸项与声明一致
4. 256 PNG 能解出 IHDR 且尺寸正确
5. 统计 256 PNG 中的不透明像素占比、主要颜色，确认不是空白/纯色
"""
import struct
import zlib
import sys
import os

ICO = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'icons', 'hub.ico')
ok = True


def fail(msg):
    global ok
    ok = False
    print('  FAIL:', msg)


with open(ICO, 'rb') as f:
    data = f.read()

print(f'file size = {len(data)} bytes')

# ---- ICONDIR ----
reserved, itype, count = struct.unpack('<HHH', data[:6])
print(f'ICONDIR: reserved={reserved} type={itype} count={count}')
if reserved != 0:
    fail('reserved 应为 0')
if itype != 1:
    fail('type 应为 1 (icon)')
if count != 6:
    fail(f'count 应为 6，实际 {count}')

entries = []
for i in range(count):
    off = 6 + i * 16
    w, h, ncol, res, planes, bpp, size, dataoff = struct.unpack('<BBBBHHII', data[off:off + 16])
    tw = 256 if w == 0 else w
    entries.append(dict(i=i, w=tw, h=(256 if h == 0 else h), planes=planes,
                        bpp=bpp, size=size, dataoff=dataoff))
    print(f'  entry {i}: {tw}x{(256 if h == 0 else h)}, {bpp}bpp, {size} bytes @ {dataoff}')

# ---- 范围与重叠检查 ----
for e in entries:
    if e['dataoff'] + e['size'] > len(data):
        fail(f"entry {e['i']} 数据超出文件末尾")
    if e['planes'] != 1:
        fail(f"entry {e['i']} planes 应为 1")
    if e['bpp'] != 32:
        fail(f"entry {e['i']} bpp 应为 32")

spans = sorted([(e['dataoff'], e['dataoff'] + e['size']) for e in entries])
for a, b in zip(spans, spans[1:]):
    if a[1] > b[0]:
        fail(f'数据区间重叠: {a} 与 {b}')

# ---- BMP 项校验 ----
for e in entries:
    if e['w'] == 256:
        continue
    payload = data[e['dataoff']:e['dataoff'] + e['size']]
    hdr = struct.unpack('<IiiHHIIiiII', payload[:40])
    hs, bw, bh, pl, bc, comp, img, xr, yr, cu, ci = hdr
    if hs != 40:
        fail(f"entry {e['i']} BMP header size 应为 40，实际 {hs}")
    if bw != e['w']:
        fail(f"entry {e['i']} BMP 宽度 {bw} != 声明 {e['w']}")
    if bh != e['h'] * 2:
        fail(f"entry {e['i']} BMP 高度 {bh} != 声明 {e['h']*2}")
    if comp != 0:
        fail(f"entry {e['i']} BMP 压缩应 0，实际 {comp}")
    expected = e['w'] * e['h'] * 4 + ((e['w'] + 31) // 32) * 4 * e['h']
    if img != expected:
        fail(f"entry {e['i']} BMP 位图大小 {img} != 预期 {expected}")

# ---- 256 PNG 校验 ----
png_entry = [e for e in entries if e['w'] == 256]
if not png_entry:
    fail('找不到 256 尺寸的 PNG 项')
else:
    pe = png_entry[0]
    raw = data[pe['dataoff']:pe['dataoff'] + pe['size']]
    if raw[:8] != b'\x89PNG\r\n\x1a\n':
        fail('256 项不是合法 PNG 签名')
    # 解析 IHDR
    ihdr_len, ihdr_tag = struct.unpack('>I4s', raw[8:16])
    if ihdr_tag != b'IHDR':
        fail('PNG 第一块不是 IHDR')
    pw, ph, depth, ctype = struct.unpack('>IIBB', raw[16:26])
    print(f'  PNG: {pw}x{ph} depth={depth} colorType={ctype}')
    if (pw, ph) != (256, 256):
        fail(f'PNG 尺寸应为 256x256，实际 {pw}x{ph}')
    if depth != 8 or ctype != 6:
        fail('PNG 应为 8bit RGBA (ctype=6)')

    # 解 IDAT，统计像素
    idat = b''
    pos = 8
    while pos < len(raw):
        clen, ctag = struct.unpack('>I4s', raw[pos:pos + 8])
        cdata = raw[pos + 8:pos + 8 + clen]
        crc = struct.unpack('>I', raw[pos + 8 + clen:pos + 12 + clen])[0]
        calc = zlib.crc32(ctag + cdata) & 0xFFFFFFFF
        if crc != calc:
            fail(f'PNG 块 {ctag} CRC 不匹配')
        if ctag == b'IDAT':
            idat += cdata
        pos += 12 + clen

    pixels = zlib.decompress(idat)
    opaque = 0
    color_keys = {}
    stride = 256 * 4 + 1
    for y in range(256):
        row = pixels[y * stride:(y + 1) * stride]
        if row[0] != 0:
            fail(f'PNG 第 {y} 行 filter 不是 0（本脚本只生成 filter 0）')
            break
        for x in range(256):
            r, g, b, a = row[1 + x * 4:1 + x * 4 + 4]
            if a > 200:
                opaque += 1
                color_keys[(r // 32, g // 32, b // 32)] = color_keys.get((r // 32, g // 32, b // 32), 0) + 1

    opaque_pct = opaque / (256 * 256) * 100
    print(f'  不透明像素: {opaque} ({opaque_pct:.1f}%)')
    if opaque_pct < 40:
        fail(f'不透明像素过少 ({opaque_pct:.1f}%)，图标可能大部分透明')
    if opaque_pct > 99:
        fail(f'不透明像素过多 ({opaque_pct:.1f}%)，可能有背景没抠')

    print('  主要颜色簇（RGB 各按 32 分桶）:')
    for k, v in sorted(color_keys.items(), key=lambda kv: -kv[1])[:6]:
        print(f'    ~({k[0]*32}-{k[0]*32+31}, {k[1]*32}-{k[1]*32+31}, {k[2]*32}-{k[2]*32+31}): {v} px')

    if len(color_keys) < 3:
        fail(f'颜色种类过少 ({len(color_keys)} 种)，图形可能过简')

print()
print('RESULT:', 'PASS' if ok else 'FAIL')
sys.exit(0 if ok else 1)
