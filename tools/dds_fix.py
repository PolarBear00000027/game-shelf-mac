#!/usr/bin/env python3
"""Convert a DXT1 or DXT3 .dds image to a 1024x1024 DXT3 .dds with no mipmaps,
matching Victoria II's own loading screens. Pure Python, no extra packages.

Usage: python3 dds_fix.py SOURCE.dds DEST.dds [--preview PREVIEW.png]
"""
import struct
import sys
import zlib

SIZE = 1024


def rgb565(c):
    r = (c >> 11) & 31
    g = (c >> 5) & 63
    b = c & 31
    return ((r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2))


def read_dds(path):
    data = open(path, "rb").read()
    if data[:4] != b"DDS ":
        raise ValueError(f"{path} is not a DDS file")
    height, width = struct.unpack_from("<II", data, 12)
    fourcc = data[84:88]
    if fourcc == b"DXT1":
        block_size, color_off = 8, 0
    elif fourcc == b"DXT3":
        block_size, color_off = 16, 8
    else:
        raise ValueError(f"{path}: unsupported format {fourcc!r}")
    bw, bh = (width + 3) // 4, (height + 3) // 4
    # padded planes, one byte per pixel per channel
    pw = bw * 4
    R = bytearray(pw * bh * 4)
    G = bytearray(pw * bh * 4)
    B = bytearray(pw * bh * 4)
    pos = 128
    dxt1 = fourcc == b"DXT1"
    for by in range(bh):
        for bx in range(bw):
            c0, c1, idx = struct.unpack_from("<HHI", data, pos + color_off)
            pos += block_size
            p0, p1 = rgb565(c0), rgb565(c1)
            if c0 > c1 or not dxt1:
                pal = (p0, p1,
                       tuple((2 * a + b) // 3 for a, b in zip(p0, p1)),
                       tuple((a + 2 * b) // 3 for a, b in zip(p0, p1)))
            else:
                pal = (p0, p1, tuple((a + b) // 2 for a, b in zip(p0, p1)), (0, 0, 0))
            base = by * 4 * pw + bx * 4
            for i in range(16):
                r, g, b = pal[(idx >> (2 * i)) & 3]
                o = base + (i >> 2) * pw + (i & 3)
                R[o] = r
                G[o] = g
                B[o] = b
    return width, height, pw, R, G, B


def weights(src, dst):
    """Area-average (box) weights mapping src samples onto dst samples."""
    scale = src / dst
    out = []
    for d in range(dst):
        lo, hi = d * scale, (d + 1) * scale
        taps = []
        s = int(lo)
        while s < hi and s < src:
            w = min(hi, s + 1) - max(lo, s)
            if w > 1e-9:
                taps.append((s, w / scale))
            s += 1
        out.append(taps)
    return out


def resize(width, height, stride, planes):
    wx = weights(width, SIZE)
    wy = weights(height, SIZE)
    result = []
    for P in planes:
        # horizontal pass: height rows of SIZE floats
        rows = []
        for y in range(height):
            o = y * stride
            rows.append([sum(P[o + s] * w for s, w in taps) for taps in wx])
        out = bytearray(SIZE * SIZE)
        for y, taps in enumerate(wy):
            acc = [0.0] * SIZE
            for s, w in taps:
                row = rows[s]
                acc = [a + v * w for a, v in zip(acc, row)]
            o = y * SIZE
            out[o:o + SIZE] = bytes(min(255, max(0, int(a + 0.5))) for a in acc)
        result.append(out)
    return result


def to565(r, g, b):
    return ((r * 31 + 127) // 255) << 11 | ((g * 63 + 127) // 255) << 5 | ((b * 31 + 127) // 255)


def encode_dxt3(R, G, B):
    out = bytearray()
    alpha = b"\xff" * 8  # fully opaque
    for by in range(SIZE // 4):
        for bx in range(SIZE // 4):
            px = []
            for yy in range(4):
                o = (by * 4 + yy) * SIZE + bx * 4
                for xx in range(4):
                    px.append((R[o + xx], G[o + xx], B[o + xx]))
            # endpoints: brightest and darkest pixel by luma, refined by the colour range
            lum = [r * 299 + g * 587 + b * 114 for r, g, b in px]
            hi = px[lum.index(max(lum))]
            lo = px[lum.index(min(lum))]
            c0, c1 = to565(*hi), to565(*lo)
            if c0 < c1:
                c0, c1 = c1, c0
            p0, p1 = rgb565(c0), rgb565(c1)
            pal = (p0, p1,
                   tuple((2 * a + b) // 3 for a, b in zip(p0, p1)),
                   tuple((a + 2 * b) // 3 for a, b in zip(p0, p1)))
            idx = 0
            for i, (r, g, b) in enumerate(px):
                best, bd = 0, 1 << 30
                for k, (pr, pg, pb) in enumerate(pal):
                    d = (r - pr) ** 2 + (g - pg) ** 2 + (b - pb) ** 2
                    if d < bd:
                        best, bd = k, d
                idx |= best << (2 * i)
            out += alpha + struct.pack("<HHI", c0, c1, idx)
    return bytes(out)


def dds_header():
    flags = 0x1 | 0x2 | 0x4 | 0x1000 | 0x80000  # caps, height, width, pixelformat, linearsize
    h = struct.pack("<4s7I", b"DDS ", 124, flags, SIZE, SIZE, SIZE * SIZE, 0, 0)
    h += b"\0" * 44
    h += struct.pack("<II4s5I", 32, 0x4, b"DXT3", 0, 0, 0, 0, 0)
    h += struct.pack("<5I", 0x1000, 0, 0, 0, 0)
    assert len(h) == 128
    return h


def write_png(path, R, G, B):
    raw = bytearray()
    for y in range(SIZE):
        raw.append(0)
        o = y * SIZE
        for x in range(SIZE):
            raw += bytes((R[o + x], G[o + x], B[o + x]))

    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b"")
    open(path, "wb").write(png)


def main():
    args = sys.argv[1:]
    preview = None
    if "--preview" in args:
        i = args.index("--preview")
        preview = args[i + 1]
        del args[i:i + 2]
    src, dst = args
    w, h, stride, R, G, B = read_dds(src)
    R, G, B = resize(w, h, stride, (R, G, B))
    body = encode_dxt3(R, G, B)
    with open(dst, "wb") as f:
        f.write(dds_header() + body)
    if preview:
        # preview what the game will show: decode the file we just wrote
        _, _, s2, R2, G2, B2 = read_dds(dst)
        write_png(preview, R2, G2, B2)
    print(f"{src}: {w}x{h} -> {dst}: {SIZE}x{SIZE} DXT3")


if __name__ == "__main__":
    main()
