#!/bin/bash
# tomos :: 43-grub-boot-test.sh — one minute BIOS boot test for an installed ext4.
#
#   BOOTLOADER_SRC=/tmp/bootarea.bin DISK_MB=1024 ROOT_MB=960 \
#       unshare --map-root-user --mount --pid --fork --mount-proc \
#       env TOMOS_NS=1 bash build/43-grub-boot-test.sh
#
# A "known-good" 2 MiB boot area (MBR + core.img) is taken from an installed
# disk, so only the filesystem is under test:
#     head -c 2097152 work/installer-test/target.img > /tmp/bootarea.bin
# Without BOOTLOADER_SRC the script installs its own boot.img/core.img, which
# needs the sector map grub-bios-setup would patch in and so does not boot.
#
# CFG_ENTRIES=0 writes the header-only grub.cfg update-grub produces when the
# target has no kernel: that reproduces the "drops to a grub> prompt" bug.
# Vars: DISK_MB, ROOT_MB, CFG_SIZE, CFG_ENTRIES, MKFS_OPTS, BOOTLOADER_SRC.
set -euo pipefail
. /home/tom/Documents/tom/build/lib.sh

D=${D:-/tmp/gh}
DISK_MB=${DISK_MB:-1024}
ROOT_MB=${ROOT_MB:-960}
CFG_SIZE=${CFG_SIZE:-5110}
CFG_ENTRIES=${CFG_ENTRIES:-1}
MKFS_OPTS=${MKFS_OPTS:-}
BOOTLOADER_SRC=${BOOTLOADER_SRC:-}

cat > /tmp/gh-inner.sh <<'INNER'
set -euo pipefail
: "${D:=/tmp/gh}" "${DISK_MB:=1024}" "${ROOT_MB:=960}" "${CFG_SIZE:=5110}"
: "${MKFS_OPTS:=}" "${BOOTLOADER_SRC:=}"

rm -rf "$D"
mkdir -p "$D/tree/boot/grub"
cp -a /usr/lib/grub/i386-pc "$D/tree/boot/grub/i386-pc"
python3 - "$CFG_SIZE" > "$D/tree/boot/grub/grub.cfg" <<'PY'
import sys
n = int(sys.argv[1])
line = '# filler line %05d\n'
body = ''
i = 0
while len(body) < n:
    body += line % i
    i += 1
sys.stdout.write(body[:n])
PY
if [ "${CFG_ENTRIES:-1}" = 1 ]; then
	printf 'echo CFG_LOADED\nset timeout=30\nmenuentry "tomos test" { echo ENTRY_RUNNABLE; sleep 300 }\n' >> "$D/tree/boot/grub/grub.cfg"
else
	# What update-grub writes when /boot has no kernel: header only, no entries.
	printf 'echo CFG_LOADED\nset timeout=2\n' >> "$D/tree/boot/grub/grub.cfg"
fi

truncate -s "${DISK_MB}M" "$D/disk.img"

if [ -n "$BOOTLOADER_SRC" ]; then
	python3 - "$D" "$BOOTLOADER_SRC" <<'PY'
import sys
d, src = sys.argv[1], sys.argv[2]
bl = open(src, "rb").read(2 * 1024 * 1024)
with open(d + "/disk.img", "r+b") as disk:
    disk.seek(0)
    disk.write(bl)
print("boot area copied from %s" % src)
PY
fi

sfdisk --quiet "$D/disk.img" >/dev/null <<SF
label: gpt
size=1MiB, type=21686148-6449-6E6F-744E-656564454649, name="BIOS boot"
size=32MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI system"
type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="tomos"
SF

# Use the starts sfdisk actually chose (it 1 MiB-aligns each start).
eval "$(sfdisk -d "$D/disk.img" 2>/dev/null | python3 -c '
import re, sys
starts = [int(m.group(1)) for m in re.finditer(r"start=\s*(\d+)", sys.stdin.read())]
print("ESP_LBA=%d ROOT_LBA=%d" % (starts[1], starts[2]))
')"

truncate -s 32M "$D/esp.img"
mkfs.fat -F 32 -n TOMOS-EFI "$D/esp.img" >/dev/null 2>&1
dd if="$D/esp.img" of="$D/disk.img" bs=512 seek="$ESP_LBA" conv=notrunc,sparse status=none
rm -f "$D/esp.img"

truncate -s "${ROOT_MB}M" "$D/root.img"
# shellcheck disable=SC2086
mkfs.ext4 -F -q $MKFS_OPTS -d "$D/tree" "$D/root.img"
dd if="$D/root.img" of="$D/disk.img" bs=512 seek="$ROOT_LBA" conv=notrunc,sparse status=none
rm -f "$D/root.img"

if [ -z "$BOOTLOADER_SRC" ]; then
	python3 - "$D" <<'PY'
import struct, sys
d = sys.argv[1]
boot = bytearray(open("/usr/lib/grub/i386-pc/boot.img", "rb").read())
core = open(d + "/core.img", "rb").read()
ksector = 2048
struct.pack_into("<Q", boot, 0x5c, ksector)
with open(d + "/disk.img", "r+b") as disk:
    disk.seek(0x1be)
    pte = bytearray(disk.read(16))
    pte[0] = 0
    disk.seek(0)
    disk.write(boot[:0x1be])
    disk.seek(0x1be)
    disk.write(pte)
    disk.seek(ksector * 512)
    disk.write(core)
print("local core.img installed")
PY
fi

python3 - "$D" <<'PY'
import struct, sys
f = open(sys.argv[1] + "/disk.img", "rb")
f.seek(512); h = f.read(92)
e = struct.unpack_from("<Q", h, 72)[0]
num, size = struct.unpack_from("<II", h, 80)
f.seek(e * 512); ents = f.read(num * size)
for i in range(3):
    x = ents[i*size:(i+1)*size]
    print("gpt%d start_lba=%d" % (i + 1, struct.unpack_from("<Q", x, 32)[0]))
ruf = open(sys.argv[1] + "/disk.img", "rb").read(512)
print("mbr kernel_sector=%d boot_flag=%02x" % (int.from_bytes(ruf[0x5c:0x64], "little"), ruf[0x1be]))
PY
echo "BUILT $D/disk.img ($(du -h "$D/disk.img" | cut -f1))"
INNER

cp /tmp/gh-inner.sh "$ROOTFS/tmp/gh-inner.sh"
if [ -n "$BOOTLOADER_SRC" ]; then
	cp "$BOOTLOADER_SRC" "$ROOTFS/tmp/bootarea.bin"
	BOOTLOADER_SRC=/tmp/bootarea.bin
fi
in_rootfs "D='$D' DISK_MB='$DISK_MB' ROOT_MB='$ROOT_MB' CFG_SIZE='$CFG_SIZE' CFG_ENTRIES='${CFG_ENTRIES:-1}' MKFS_OPTS='$MKFS_OPTS' BOOTLOADER_SRC='$BOOTLOADER_SRC' bash /tmp/gh-inner.sh"
