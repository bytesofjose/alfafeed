#!/usr/bin/env python3
import struct
import sys
import zlib


def decode(path):
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG: " + path)
    pos = 8
    idat = b""
    palette = []
    width = height = bit_depth = color_type = interlace = None
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        chunk = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            width, height, bit_depth, color_type, _, _, interlace = struct.unpack(">IIBBBBB", chunk)
        elif kind == b"PLTE":
            palette = [tuple(chunk[i:i + 3]) for i in range(0, len(chunk), 3)]
        elif kind == b"IDAT":
            idat += chunk
        pos += 12 + length
    if bit_depth != 8 or interlace != 0:
        raise ValueError("unsupported PNG encoding bit_depth=%s interlace=%s" % (bit_depth, interlace))
    channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[color_type]
    raw = zlib.decompress(idat)
    stride = width * channels
    rows = []
    prev = bytearray(stride)
    offset = 0
    for _ in range(height):
        filt = raw[offset]
        offset += 1
        line = bytearray(raw[offset:offset + stride])
        offset += stride
        if filt == 1:
            for i in range(channels, stride):
                line[i] = (line[i] + line[i - channels]) & 0xFF
        elif filt == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif filt == 3:
            for i in range(stride):
                left = line[i - channels] if i >= channels else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 0xFF
        elif filt == 4:
            for i in range(stride):
                a = line[i - channels] if i >= channels else 0
                b = prev[i]
                c = prev[i - channels] if i >= channels else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pred = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pred) & 0xFF
        elif filt != 0:
            raise ValueError("unknown filter " + str(filt))
        rows.append(bytes(line))
        prev = line
    pixels = []
    for row in rows:
        if color_type == 6:
            pixels.append([row[i:i + 3] for i in range(0, len(row), 4)])
        elif color_type == 2:
            pixels.append([row[i:i + 3] for i in range(0, len(row), 3)])
        elif color_type == 4:
            pixels.append([bytes((row[i], row[i], row[i])) for i in range(0, len(row), 2)])
        elif color_type == 0:
            pixels.append([bytes((v, v, v)) for v in row])
        elif color_type == 3:
            pixels.append([bytes(palette[v]) for v in row])
    return width, height, pixels


def main():
    if len(sys.argv) != 4:
        print("usage: compare_png.py BEFORE AFTER MAX_DIFF_FRACTION", file=sys.stderr)
        return 2
    max_fraction = float(sys.argv[3])
    try:
        wb, hb, a = decode(sys.argv[1])
        wa, ha, b = decode(sys.argv[2])
    except Exception as err:
        print("decode error: " + str(err))
        return 1
    if (wb, hb) != (wa, ha):
        print("size mismatch %sx%s vs %sx%s" % (wb, hb, wa, ha))
        return 1
    max_nonzero_fraction = float(sys.argv[4]) if len(sys.argv) > 4 else 0.0005
    max_delta_limit = int(sys.argv[5]) if len(sys.argv) > 5 else 16
    total = wb * hb
    diff = 0
    nonzero = 0
    max_delta = 0
    for y in range(hb):
        row_a, row_b = a[y], b[y]
        for x in range(wb):
            pa, pb = row_a[x], row_b[x]
            delta = max(abs(pa[0] - pb[0]), abs(pa[1] - pb[1]), abs(pa[2] - pb[2]))
            if delta > 8:
                diff += 1
            if delta > 0:
                nonzero += 1
            if delta > max_delta:
                max_delta = delta
    fraction = diff / total if total else 0.0
    nonzero_fraction = nonzero / total if total else 0.0
    print("diff_pixels=%d total=%d fraction=%.6f max=%.6f nonzero=%d nonzero_fraction=%.6f max_nonzero=%.6f max_delta=%d max_delta_limit=%d" % (diff, total, fraction, max_fraction, nonzero, nonzero_fraction, max_nonzero_fraction, max_delta, max_delta_limit))
    if fraction > max_fraction or nonzero_fraction > max_nonzero_fraction or max_delta > max_delta_limit:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
