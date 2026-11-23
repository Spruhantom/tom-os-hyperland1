#!/usr/bin/env python3
"""Check the rasterised tomos icons at the sizes a launcher actually asks for.

Two failure modes are easy to miss when artwork is only reviewed at 512 px:
an icon whose visible mark has no margin and bleeds off its tile, and two
icons that collapse into the same shape once scaled down. This reads the
PNGs with the standard library (no Pillow on the build host) and checks both.

Usage: check-icons.py <hicolor-dir> [size...] [--marks FILE]

The list of marks is read from branding/icons/marks, which the build installs
next to this script and passes with --marks, so the artwork has one owner.
"""

import struct
import sys
import zlib
from pathlib import Path

SIZES = (16, 24, 32)
MARGIN_FRACTION = 0.03  # 1 px at 32, still 1 px at 16
# Only the marks in branding/icons/marks are checked: the image also carries
# tomos-worddocedit.png from the editor package, which this set does not own.
DEFAULT_MARKS = Path(__file__).resolve().parent.parent / "branding" / "icons" / "marks"


def read_png(path):
    data = Path(path).read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path}: not a PNG")
    pos, idat, ihdr = 8, bytearray(), None
    while pos < len(data):
        length = struct.unpack(">I", data[pos:pos + 4])[0]
        kind = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            ihdr = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat += body
        elif kind == b"IEND":
            break
    width, height, depth, colour, _, _, interlace = ihdr
    if depth != 8 or colour not in (2, 6) or interlace != 0:
        raise ValueError(f"{path}: unsupported PNG ({depth}-bit, colour {colour})")
    channels = 4 if colour == 6 else 3
    stride = width * channels
    raw = zlib.decompress(bytes(idat))
    rows, prev, p = [], bytearray(stride), 0
    for _ in range(height):
        filt = raw[p]
        p += 1
        line = bytearray(raw[p:p + stride])
        p += stride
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
                left = line[i - channels] if i >= channels else 0
                up = prev[i]
                corner = prev[i - channels] if i >= channels else 0
                pa, pb, pc = abs(up - corner), abs(left - corner), abs(left + up - 2 * corner)
                pred = left if pa <= pb and pa <= pc else (up if pb <= pc else corner)
                line[i] = (line[i] + pred) & 0xFF
        elif filt != 0:
            raise ValueError(f"{path}: bad filter {filt}")
        rows.append(bytes(line))
        prev = line
    return width, height, channels, rows


def alpha_bounds(width, height, channels, rows):
    if channels != 4:
        return 0, 0, width, height  # no alpha channel: assume fully opaque
    x0, y0, x1, y1 = width, height, -1, -1
    for y, row in enumerate(rows):
        for x in range(width):
            if row[x * 4 + 3] > 8:
                x0, x1 = min(x0, x), max(x1, x)
                y0, y1 = min(y0, y), max(y1, y)
    if x1 < 0:
        return None
    return x0, y0, x1, y1


def pixels(width, height, channels, rows):
    for row in rows:
        for x in range(width):
            yield row[x * channels:(x + 1) * channels]


def main():
    args = sys.argv[1:]
    marks = DEFAULT_MARKS
    if "--marks" in args:
        index = args.index("--marks")
        if index + 1 >= len(args):
            print("check-icons.py: --marks needs a file", file=sys.stderr)
            return 2
        marks = Path(args[index + 1])
        del args[index:index + 2]
    if not args:
        print("usage: check-icons.py <hicolor-dir> [size...] [--marks FILE]", file=sys.stderr)
        return 2
    base = Path(args[0])
    sizes = [int(s) for s in args[1:]] or list(SIZES)
    try:
        names = [line.strip() for line in marks.read_text().splitlines()
                 if line.strip() and not line.startswith("#")]
    except OSError as exc:
        print(f"check-icons.py: cannot read the mark list {marks}: {exc}", file=sys.stderr)
        return 2
    if not names:
        print(f"check-icons.py: {marks} lists no marks", file=sys.stderr)
        return 2
    failures = []

    for size in sizes:
        paths = [base / f"{size}x{size}" / "apps" / f"tomos-{name}.png" for name in names]
        missing = [str(p) for p in paths if not p.exists()]
        if missing:
            failures.append(f"{size}px: missing {', '.join(missing)}")
            continue
        images = {}
        margin = max(1, round(size * MARGIN_FRACTION))
        for path in paths:
            width, height, channels, rows = read_png(path)
            if (width, height) != (size, size):
                failures.append(f"{path.name}: {width}x{height}, expected {size}x{size}")
                continue
            bounds = alpha_bounds(width, height, channels, rows)
            if bounds is None:
                failures.append(f"{path.name}: fully transparent at {size}px")
                continue
            x0, y0, x1, y1 = bounds
            if x0 < margin or y0 < margin or x1 > width - 1 - margin or y1 > height - 1 - margin:
                failures.append(
                    f"{path.name}: artwork reaches the edge at {size}px "
                    f"(bounds {x0},{y0}-{x1},{y1}, margin {margin})")
            images[path.name] = (width, height, channels, rows)

        loaded = sorted(images)
        for i, first in enumerate(loaded):
            a = list(pixels(*images[first]))
            for second in loaded[i + 1:]:
                b = list(pixels(*images[second]))
                differing = sum(1 for pa, pb in zip(a, b)
                                if max(abs(x - y) for x, y in zip(pa, pb)) > 24)
                required = max(8, round(len(a) * 0.03))
                if differing < required:
                    failures.append(
                        f"{first} and {second} look alike at {size}px "
                        f"({differing} pixels differ, need {required})")

    if failures:
        for failure in failures:
            print(f"icon check FAIL: {failure}", file=sys.stderr)
        return 1
    print(f"icon check ok: {', '.join(f'{s}px' for s in sizes)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
