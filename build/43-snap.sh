#!/usr/bin/env bash
# tomos :: 43-snap.sh — grab the screen of the window VM started by 43-run-window.sh.
# Usage: bash build/43-snap.sh [out.png]
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOCK="$HERE/work/logs/qemu-monitor.sock"
OUT="${1:-$HERE/work/logs/window-frame.png}"
PPM="${OUT%.png}.ppm"

[ -S "$SOCK" ] || { echo "tomos: no window VM (missing $SOCK)" >&2; exit 1; }

python3 - "$SOCK" "$PPM" <<-'PY'
	import socket, sys, time
	sock, out = sys.argv[1], sys.argv[2]
	s = socket.socket(socket.AF_UNIX)
	s.connect(sock)
	s.settimeout(5)
	time.sleep(0.2)
	s.sendall(("screendump %s\n" % out).encode())
	time.sleep(1.2)
	try:
	    s.recv(65536)
	except Exception:
	    pass
	s.close()
PY

# PPM (P6) -> PNG, no imaging libraries needed
python3 - "$PPM" "$OUT" <<-'PY'
	import struct, sys, zlib
	src, dst = sys.argv[1], sys.argv[2]
	data = open(src, "rb").read()
	parts = data.split(b"\n", 3)
	assert parts[0].strip() == b"P6", parts[0]
	w, h = map(int, parts[1].split())
	raw = parts[3]
	rows = bytearray()
	for y in range(h):
	    rows += b"\x00" + raw[y * w * 3:(y + 1) * w * 3]
	def chunk(tag, payload):
	    return (struct.pack(">I", len(payload)) + tag + payload
	            + struct.pack(">I", zlib.crc32(tag + payload) & 0xFFFFFFFF))
	png = b"\x89PNG\r\n\x1a\n"
	png += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
	png += chunk(b"IDAT", zlib.compress(bytes(rows), 6))
	png += chunk(b"IEND", b"")
	open(dst, "wb").write(png)
PY

rm -f "$PPM"
echo "$OUT"
