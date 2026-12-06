# tomos

A small, blue-neon Hyprland live distro with a branded installer. Boots into
Hyprland as `tomos`, and can install itself to disk with the neon GRUB theme
intact.

```
tomos 1.0 (neon)  ·  hyprland  ·  live + installer  ·  amd64  ·  1.2 GB
```

Artifact: `out/tomos-1.0-neon-amd64.iso` (+ `.sha256`).

## Tom OS 26.10 release download

The published **v26.10** release instructions point to the repository's `main/download/` directory. The three Git LFS ISO parts and both checksum manifests are published there. Download all three parts as Git LFS raw files, then join them in order and verify the resulting image:

```sh
cat download/tomos-26.10-amd64.iso.part1 download/tomos-26.10-amd64.iso.part2 download/tomos-26.10-amd64.iso.part3 > tomos-26.10-amd64.iso
sha256sum -c download/tomos-26.10-amd64.iso.sha256
```

On Windows PowerShell, use binary concatenation (not text concatenation):

```powershell
$parts = @('download/tomos-26.10-amd64.iso.part1', 'download/tomos-26.10-amd64.iso.part2', 'download/tomos-26.10-amd64.iso.part3')
$out = [IO.File]::Create('tomos-26.10-amd64.iso')
try { foreach ($part in $parts) { $input = [IO.File]::OpenRead($part); try { $input.CopyTo($out) } finally { $input.Dispose() } } } finally { $out.Dispose() }
(Get-FileHash -Algorithm SHA256 'tomos-26.10-amd64.iso').Hash.ToLower()
```

Expected ISO SHA-256: `51ce25324e256481823bc3a957e3d74f06dc9c4bc6c16baea3e3c6ab97862b4f`.

The payload files are Git LFS pointers; use Git LFS or GitHub's **Download raw file** action to retrieve the actual binary parts. See [download/README.md](download/README.md) for details.

## Build from source

On an Ubuntu/Debian host (`sudo apt install git curl python3 zstd patch perl
librsvg2-bin util-linux`), one line:

```sh
git clone https://github.com/Spruhantom/tom-os-hyperland1 && ./tom-os-hyperland1/install.sh
```

`install.sh` checks those host tools, fetches the vendored shell and app sources
at their pinned commits (`vendor/` is too big to live in the repository), and
builds `out/tomos-1.0-neon-amd64.iso`. It needs no root and installs nothing
system-wide; re-running reuses the checkouts and build caches. The stages,
tests and switches are under [Build](#build).

## Why the base is Ubuntu 26.04

Debian ships no Hyprland package (blocked on wlroots versioning), so tomos is
built on the Debian-family base that packages the whole stack: Ubuntu 26.04
"resolute" with `hyprland` 0.53, `hyprpolkitagent`,
`xdg-desktop-portal-hyprland`, plus standard Debian-style
`live-boot`/`live-config`, Plymouth, GRUB, squashfs+overlay.

## Build

No root, no system installs, no host changes:

```sh
./build/build.sh              # toolchain -> rootfs -> customize -> iso
./build/build.sh iso          # run one stage
./build/40-verify.sh          # inspect the image
./build/41-boot-test.sh       # boot, sign in, open kitty+fastfetch and the editor, assert them
./build/42-installer-test.sh  # unattended install, then boot the installed disk
                              # TOMOS_TEST_FIRMWARE=uefi runs it under OVMF
./build/44-installer-luks-test.sh  # LUKS2 + LVM install, then unlock and boot it
                                   # TOMOS_TEST_FIRMWARE=uefi runs it under OVMF
./build/45-secureboot-guard-test.sh  # under enforced Secure Boot, a manual encrypted
                                     # plan must be refused before the first step
./build/46-installer-tests.sh  # 42, 44 and 45 in one run, under enforced Secure Boot
./build/47-auto-update-click-test.sh  # click the Updates page's automatic-updates
                                      # switch on and off with a USB tablet pointer
./build/check-installer-tests.sh  # 46's skip, pass and fail paths, with stub tests
./build/check-iso-record.sh  # the ISO record guard: match, edited ISO, stale installer
                                  # (no VM, well under a second)
./build/check-install.sh     # install.sh parses and its pinned vendor commits still
                                  # resolve upstream (no VM, no checkout)
./build/43-run-window.sh      # boot the ISO in a QEMU window on your desktop
./build/clean.sh             # delete rebuildable test images (25-30 GB)
                             # --all also drops rootfs, squashfs and downloads
```

`45-secureboot-guard-test.sh` boots the ISO on OVMF with Microsoft's keys and
SMM enforcement, so it needs the secboot code and MS-key variables the image
ships: `work/rootfs/usr/share/OVMF/OVMF_CODE_4M.secboot.fd` and
`OVMF_VARS_4M.ms.fd`. Without them it stops with that path named, which means
the rootfs was built without the `ovmf` package. `46-installer-tests.sh` runs
42 and 44 and then 45 in that same firmware by default, keeps a log per test in
`work/installer-tests/`, and reports every failure rather than stopping at the
first; `TOMOS_TEST_FIRMWARE=bios` runs 42 and 44 on plain firmware and skips 45.

`47-auto-update-click-test.sh` gives the VM a USB tablet and drives the pointer
with QMP absolute axis events, so the automatic-updates switch is clicked the
way a mouse clicks it: it moves the pointer, asserts the compositor put it on
the switch, clicks it on and off, and requires the helper, `20auto-upgrades` and
both apt-daily timers to agree after each click. The switch's position belongs
to the 1280x800 console layout; `TOMOS_TEST_SWITCH_X` and
`TOMOS_TEST_SWITCH_Y` move it.

`20-customize.sh` keeps the compile trees it cannot cheaply rebuild in
`work/cache/build/`: quickshell's CMake build dir, m3shapes', the caelestia
plugin's, and the two Rust target dirs plus the word editor's toolchain. Each is
keyed by a content hash of its sources, the flags it is built with and the
compiler versions, so an edited source discards the cache instead of reusing
objects from a different tree; `./build/clean.sh --all` removes it. ly's Zig build
embeds a cache-path hash that changes between two builds of the same sources, so
it is built once and kept (keyed by its two tarballs and flags in `work/ly.key`)
until those change.

Every ISO gets `out/<iso>.build` next to it, written from the finished image:
git revision, whether the tree was dirty, and the checksums of the ISO, its
squashfs and the installer inside it. The test harnesses refuse an ISO whose
record is missing, whose file no longer matches it, or whose installer differs
from `work/rootfs` — an image built before the last installer change fails at
the start of the run instead of being tested silently. If `work/rootfs` has been
cleaned away they warn that only the ISO hash could be checked and carry on; a
rootfs that exists but has no `usr/bin/tomos-installer` is refused.

`build.sh` re-executes itself inside a user namespace when it is not root,
builds its own toolchain in `.tools/`, the rootfs in `work/rootfs`, and masters
a hybrid BIOS+UEFI ISO. The squashfs is reused when a content fingerprint of
`work/rootfs` matches the one recorded beside it, so a warm rebuild that changed
no payload skips the several-minute squash (mtimes cannot decide this: every
build rewrites apt config and logs). Switches: `TOMOS_REBUILD_SQUASH=1` forces a
squashfs rebuild, `TOMOS_GRUB_EARLY=<file>` swaps the embedded GRUB config
(`branding/grub/early-debug.cfg` adds serial debug output).

## Guide

`out/tomos-guide.pdf` is generated from the repo, in two steps:

```sh
python3 work/doc-shots.py     # boot the ISO in QEMU, capture work/live-session/*.png
python3 work/make-guide.py    # build the HTML, print out/tomos-guide.pdf
```

`doc-shots.py` needs KVM, `google-chrome` and the ISO in `out/`; it drives the live
session over the serial console and QEMU monitor, and leaves its frames in
`work/live-session/`. `make-guide.py` reuses those frames, renders the advantage text,
icon sheet and keybindings into styled HTML and prints it with headless Chrome. The
contents page is not hand-numbered: the build prints once, reads the numbers back with
`pdftotext`, and prints again until they agree. The PDF and both scripts are tracked; the
ISO and the frames are not.

## See it running

```sh
./build/01-qemu-gui.sh     # once: fetch QEMU's GTK display plugin into .tools/
./build/43-run-window.sh   # boot the ISO in a window (needs a graphical session)
./build/43-snap.sh         # screendump the window VM to work/logs/window-frame.png
```

The ly login screen appears on tty2; log in as `tomos` (`neon`) to reach the
desktop. The VM gets 2 GB by default because it is cheap on a small
host; `TOMOS_VM_MEM=4096` gives Hyprland more headroom on a bigger machine. Boot messages go to
`work/logs/window-serial.log`, and the VM exposes a QEMU monitor on
`work/logs/qemu-monitor.sock`.

## Boot and login

Plymouth plays the `tomos` theme from the initramfs (logo, pulsing wordmark and
neon scan bar), and `tomos` stays selected as `default.plymouth`, so the splash
survives kernel upgrades. GRUB uses the same neon artwork.

After the splash, **ly** hosts the login screen on tty2: a TUI session picker
that authenticates with PAM and starts the Hyprland Wayland session. The login
screen is themed like the rest of the image — navy box, neon cyan border, the
tomos wordmark drawn in ASCII above it by ly's Lua animation hook
(`/etc/ly/tomos.lua`) — and `/etc/ly/config.ini` ships in the squashfs, so live
sessions and installs get the same screen. ly is not packaged for Ubuntu, so `20-customize.sh` builds
it from source with the pinned
Zig toolchain and installs `/usr/bin/ly`, `/etc/pam.d/ly`, `/etc/ly/config.ini`
and `ly@tty2.service`, which `display-manager.service` points at. The live media
keeps the `tomos` console on tty1 as a rescue shell; installs have no tty
autologin. NetworkManager is enabled on the live system and on installs, and the
bar's network module opens `nmtui`.

## Installer

The live session opens **tomos-installer**, a GTK 4 installer built from
`vendor/tomos-installer2` during the build and installed as a `.deb`. It uses
the same navy and cyan palette as the desktop.

* Seven pages: welcome checks, language/region, keyboard, disk, account,
  summary and install. Disks can be erased, or one existing partition formatted
  beside another OS (ext4 or btrfs, optional swap file, existing ESP reused).
* A fresh disk can be encrypted: LUKS2 with a passphrase asked at boot,
  optionally with `/` in an LVM volume. `/etc/crypttab` lets the initramfs
  unlock root, and `GRUB_ENABLE_CRYPTODISK=y` lets GRUB read it, since `/boot`
  stays inside the encrypted root.
* It installs GRUB for the active firmware with `GRUB_THEME` pointing at
  `/usr/share/tomos/grub-theme`, so the neon boot menu survives the install,
  and enables ly and NetworkManager on the target.
* The window never touches a disk: a root backend re-checks the plan and
  refuses the live USB. `--demo` shows the full UI with simulated disks.
* The `.deb` (`packaging/build-deb.sh` in the upstream repo) depends only on
  Debian packages, so it also installs on Debian/Ubuntu desktops:

  ```sh
  dpkg -i tomos-installer_0.1.0_amd64.deb
  ```

Limitations: the disk page handles whole-disk GPT layouts and a single existing
partition; there is no dual-boot editor.

## Snapshots (btrfs installs)

A btrfs install keeps `/` in the `@` subvolume and its snapshots in
`@snapshots`, mounted at `/.snapshots`. The installer takes one snapshot of the
fresh system, and `/etc/apt/apt.conf.d/80tomos-snapshot` takes another before
every `apt` run that changes packages. `tomos-snapshot` creates them, keeps the
last ten — dropping the oldest, never the one you are running from, since
another goes in its place — and rewrites `/boot/grub/custom.cfg`, which
`update-grub` sources — so the menu gets a **tomos snapshots** submenu whose
entries boot a snapshot with the kernel it was taken with. `unattended-upgrades`
is installed, but an image ships with automatic updates **off**, so the hook only
fires for package changes you or a tool you install make — unless you turn the
switch on, in which case the nightly run snapshots first like any other `apt`
run:

```sh
tomos-snapshot create before-experiment   # snapshot / now
tomos-snapshot list                       # what there is, oldest first
```

Booting a snapshot is the rollback: the system comes up as it was before the
upgrade, writable, with `/home` untouched (`@home` is not snapshotted). Use it to
copy work out, or to re-run the upgrade without the package that broke it.

## Apps

* **tomos worddocedit** — the tomos edition of WordCraft, built from
  `vendor/tomos-worddocedit` (needs rustc 1.95, so the build uses rustup in the
  chroot) and installed as `tomos-worddocedit` from a `.deb`. The dark theme is
  the tomos navy/cyan palette; Word, OpenDocument, RTF and Markdown open and
  save, with PDF export, comments and track changes.
* **Google Chrome** — the default browser for the live account and new users;
  installed from Google's `.deb`, with `mimeapps.list` pointing http/https/html
  at `google-chrome.desktop`.
* **tailscale** — the CLI and `tailscaled` from Tailscale's own repository (the
  image adds it with its signing key under `/usr/share/keyrings`), enabled at
  boot but not signed in; `tailscale up` joins the machine to a tailnet.
* **caelestia plugins** — `tailscale` and `apt` status pills in the shell, from
  `config/caelestia/plugins` in the skeleton. They are layer-shell windows
  rather than bar entries, because the bar's entries are a fixed list; the
  enabled state ships in `~/.local/state/caelestia/plugins.json`.
  `tomos-shell --no-plugins` starts the shell with every plugin off.
* **automatic updates** — the Updates page in Nexus has an *Install updates
  automatically* switch. It calls `/usr/local/bin/tomos-auto-updates` through the
  passwordless sudo rule the image already has; that helper writes
  `/etc/apt/apt.conf.d/20auto-upgrades` and enables or disables the
  `apt-daily`/`apt-daily-upgrade` timers, and `unattended-upgrades` does the work.
  Images ship it off — nothing installs packages at boot until you turn it on.
* **virt-manager** — KVM/QEMU with libvirt enabled at boot and its `default`
  NAT network marked autostart, so a guest can be created straight away. Users
  join the `kvm` and `libvirt` groups. The image also carries
  `qemu-guest-agent`, enabled only when the host attaches the guest-agent port,
  so the build's own VMs can ask the live session questions without a console
  login.
* **fastfetch** — every plain shell prints the tomos ASCII wordmark from
  `/usr/share/tomos/fastfetch-tomos.txt` with the neon modules from
  `/etc/fastfetch/config.jsonc`.
* **hyprmod** — `hyprmod` on PATH (a venv at `/opt/hyprmod`) for Hyprland
  settings.

## Live session

| | |
|---|---|
| user | `tomos` / `neon` |
| root | `neon` |
| sudo | passwordless for `%sudo` |
| login | ly (tty2) -> Hyprland |

Keys: `super+return` terminal, `super+d` launcher, `super+q` close window,
`super+l` lock, `super+1..6` workspaces, `super+shift+s` region screenshot,
`super+shift+q` leave the session.

`tomos-live-setup.service` creates the live user before the greeter starts, so
login never races user creation; `live-config` is masked for that reason.

Compressed swap is on from boot in the live session and in installed systems:
`systemd-zram-generator` creates `/dev/zram0` at half of RAM (capped at 4 GiB)
with zstd and priority 100.

## Size

A clean build (`TOMOS_REBUILD_SQUASH=1`, empty `work/rootfs`) measures:

| part | size |
|---|---|
| initrd | 33 MB |
| squashfs | 1.11 GiB (1,143 MiB) |
| ISO | 1.29 GB |

The initrd carries only the pinned storage and DRM modules: the packaged
`kms`, `live` and `framebuffer` initramfs hooks are trimmed, so the
amdgpu/nvidia/radeon firmware no longer comes with it. That is what keeps the
initrd at 33 MB and lets UEFI boot with 2 GB of RAM.

The rootfs is ~2,965 MiB on disk, so zstd -19 lands at about 2.6:1. Measured by
squashing each tree on its own with the build's settings, the 1,143 MiB
squashfs is made of:

| tree | on disk | in the squashfs |
|---|---|---|
| `usr/lib/firmware` (after the trim) | 303 MiB | 287 MiB (26%) |
| `opt/google/chrome` | 460 MiB | 168 MiB (15%) |
| `usr/lib/x86_64-linux-gnu` (mesa, LLVM, Qt, GTK) | 1,068 MiB | 282 MiB (26%) |
| `usr/lib/modules/7.0.0-44-generic` | 173 MiB | — |

The firmware is the largest and least compressible item: the blobs are already
compressed, so 303 MiB on disk stay 287 MiB in the image. Qt is not the driver
it was once assumed to be — every `libQt6*` together is 72 MiB raw — and dpkg's
`Installed-Size` overstates firmware badly, because it still counts blobs the
build deletes: the `linux-firmware-*` packages report 662 MiB against a 303 MiB
tree. Cutting further means firmware, not desktops: what remains is the Wi-Fi,
GPU and audio set laptops need, plus `intel-ucode`.

Compression: the build uses `-comp zstd -Xcompression-level 19 -b 1M`. The same
tree, measured with each compressor, plus the time each image takes to reach
the login screen:

| compressor | squashfs | build | read, 448 MiB of ELF | to greeter |
|---|---|---|---|---|
| zstd -19 (current) | 1,143 MiB | 344 s | 1,122 MB/s | 25.4 s |
| xz | 1,093 MiB | 378 s | 145 MB/s | 72.3 s |
| zstd -22 | 1,143 MiB | 386 s | — | — |
| zstd -15 | 1,208 MiB | 117 s | 1,196 MB/s | — |

xz made the smaller ISO but decompresses about eight times slower, and on the
real boot path that dominates every file the system reads: three QEMU boots of
each ISO (KVM, 3 GiB, four vCPUs, timed by detecting the greeter's box border)
put the medians at 72.3 s for xz and 25.4 s for zstd -19. The two images differ
only in `/live/filesystem.squashfs` — the initrd and kernel are byte-identical
— and the extra time sits in the plymouth phase, while userspace reads the
squashfs. The switch costs 50 MiB of squashfs (ISO 1.23 → 1.29 GB, +4%) and
buys back 47 s of boot; level 22 saved 91 KiB over 19, so 19 is the setting.

## Layout

```
build/       stages: toolchain, qemu, rootfs, customize, iso, verify, boot/install tests
config/      dotfiles for /etc/skel, session helpers, live setup, installer
branding/    SVG artwork, GRUB theme/config, plymouth theme, os-release, issue
work/        scratch: base rootfs, assets, ISO tree, screenshots
out/         finished ISO + sha256
```

## Theme

`#25ddff` is the accent everywhere: Hyprland borders/blur, the Caelestia
shell (its bar, launcher, notifications and lock screen, painted from the
static catppuccin mocha scheme the shell keeps in `~/.local/state/caelestia`), the ly login screen,
the GTK installer, the word editor's dark theme, fastfetch and the
GRUB/plymouth artwork. Change `col.active_border` in `config/hypr/hyprland.conf` and the
gradients in `branding/artwork/*.svg`.

Five alternate wallpapers in the same palette ship next to the default:
`/usr/share/tomos/wallpapers/tomos-neon-2-grid.jpg` through
`tomos-neon-6-crystal.jpg` (grid, ribbons, aurora, nebula, crystal). The rendered
`tomos-neon.png` stays the default; the others are there for `swaybg`, `hyprpaper`
or the image viewer to switch to.

**Super+W** runs `tomos-wallpaper`, which applies the next one through the shell
(`caelestia wallpaper -f`) and names it in a notification; the live session's own
variant is skipped so an installed system never advertises itself as live media.
`tomos-wallpaper --list`, `--current` and `--set nebula` are there for scripting.

The palette does not follow the wallpaper: the image pins the static catppuccin
mocha scheme, so the bar and launcher keep their colours whatever image is up.
Run `caelestia scheme set dynamic` to derive Material You colours from the
current wallpaper instead.

## Verified

* Hybrid El Torito: BIOS entry (`boot-info-table`, `grub2-boot-info`) and a
  16 MB EFI FAT image.
* QEMU BIOS boot: themed GRUB menu, kernel + initrd with the tomos Plymouth
  theme, `boot=live` mounts the squashfs, the ly login screen appears, and logging
  in starts Hyprland with the neon wallpaper and the Caelestia shell (vertical
  bar, launcher, notifications, lock screen); the Hyprland config parses with
  no errors.
* Clean build from an empty `work/rootfs`: working `sudo`, `awk` and `visudo`
  (the update-alternatives links the packages install), a 93 MB `MODULES=dep`
  initrd, 711 MB squashfs and an 840 MB ISO.
* Installer end-to-end (`build/42-installer-test.sh`) on **both** firmware
  paths: unattended `--auto` install from the live medium, GRUB finds
  `vmlinuz`/`initrd` on the target, and the installed disk boots into Hyprland
  with the wallpaper and neon Waybar — asserted from the captured desktop frame,
  not just photographed. With `TOMOS_TEST_FIRMWARE=uefi` the run happens under
  OVMF (`BdsDxe: starting Boot0009 "tomos"`), and the script fails if the live
  system did not report `boot mode: UEFI`. The script also exits with a clear
  error in about a minute when the installer never starts, instead of waiting
  out the install timeout.
* Installer `--dry-run` prints every destructive step without touching a disk.
* Encrypted install end to end (`build/44-installer-luks-test.sh`), on **both**
  firmware paths: an unattended LUKS2 + LVM btrfs install, the target image
  checked for a real LUKS2 header and keyslot, then the installed disk booted —
  GRUB asks for the passphrase, reads the kernel from the encrypted volume, the
  initramfs unlocks root from `/etc/crypttab`, and Hyprland comes up at the ly
  greeter. With `TOMOS_TEST_FIRMWARE=uefi` the whole run happens under OVMF: the
  installer sees UEFI, writes `/EFI/tomos/grubx64.efi` and an NVRAM boot entry,
  and the next boot is `BdsDxe: starting Boot0009 "tomos"`.

## Known limitations

* No installer support for dual-boot; one disk, one OS. Whole-disk LUKS2
  encryption and LVM are supported, and an encrypted install-and-reboot runs
  green on both BIOS and UEFI. An encrypted install keeps its kernel in a 1 GiB
  unencrypted `/boot`; the passphrase is asked once, by the initramfs.
* Secure Boot works on UEFI, from the stick to the desktop. The firmware verifies
  Canonical's shim (signed by the Microsoft UEFI CA), shim verifies Canonical's
  signed GRUB, and that GRUB verifies the Ubuntu-signed kernel — a live session
  booted under OVMF with Microsoft's keys and SMM enforcement reports
  `secure boot: enabled`. The installer detects the state, logs
  `secure boot: enabled/disabled`, and on a Secure Boot machine installs that
  same shim + signed-GRUB chain (`grub-install --uefi-secure-boot`). With
  `TOMOS_TEST_FIRMWARE=uefi TOMOS_TEST_SECUREBOOT=1` both installer tests (42
  unencrypted, 44 LUKS2 + LVM) install, reboot and reach the desktop under
  enforced Secure Boot. The signed GRUB cannot unlock LUKS2 or LVM itself — its
  crypto modules are not built in, and Secure Boot forbids loading them from the
  ESP — which is why encrypted installs get the separate `/boot`. A manual
  encrypted layout, with no room for a boot partition, still needs Secure Boot
  switched off, and the installer says so instead of trying anyway: asked to
  encrypt an existing partition on an enforced machine, the backend refuses
  before its first step runs — checked by running it from a live session booted
  under OVMF with Microsoft's keys — and tells you to erase the disk instead or
  turn Secure Boot off.
* Hyprland needs GPU/DRM+EGL; VM screenshots use software rendering.
* NVIDIA firmware was dropped to save ~60 MB; `linux-firmware-nvidia-graphics`
  can be added back post-install.
* `work/` is a ~3 GB cache; delete it to reclaim space.
