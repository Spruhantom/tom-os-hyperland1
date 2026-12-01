# How the Tom OS Installer works

The installer is one program, `tomos-installer`, with two halves:

| Half | Runs as | Job |
|------|---------|-----|
| **Window** (`src/gui/`) | the live user | Asks the questions, builds an *install plan*, shows progress. Never touches a disk. |
| **Backend** (`src/backend.rs`) | root | Reads the plan from stdin, checks it again, runs the install, prints progress as JSON lines. |

The window starts the backend with `sudo -n` (the live user has passwordless sudo), or `pkexec` if that isn't allowed, or directly when it is already root. The plan is sent on **stdin**, never written to a file, because it contains the password.

## The install plan

```json
{
  "storage":    { "mode": "erase", "disk": "/dev/nvme0n1" },
  "filesystem": "ext4",
  "swap_mib":   2048,
  "locale":     "en_GB.UTF-8",
  "keyboard":   { "layout": "gb", "variant": "" },
  "timezone":   "Europe/London",
  "hostname":   "tom-tomos",
  "user":       { "full_name": "Tom Smith", "username": "tom", "password": "…", "autologin": false },
  "source":     null,
  "crypt":      { "passphrase": "…" },
  "lvm":        true
}
```

`crypt` is `null` (or missing) for an unencrypted install; when it is set the root partition
becomes a LUKS2 container and the passphrase is unlocked at boot. `lvm` puts the file system in
an LVM logical volume — inside the LUKS container when both are chosen. Both are only offered
for *erase disk* installs, where the whole layout is being rebuilt anyway.

An encrypted erase install also gets a **separate, unencrypted 1 GiB `/boot`**, and root moves
to the next partition. The shim + signed-GRUB chain that Secure Boot accepts has no built-in
LUKS2 or LVM support, and Secure Boot forbids GRUB from loading those modules from the ESP, so
a GRUB that has to read `/boot` from inside the container ends at a `grub>` prompt instead. The
passphrase is therefore asked once, by the initramfs.

`storage` can also be `{ "mode": "manual", "root": "/dev/sda5", "esp": "/dev/sda1", "disk": "/dev/sda" }` to install to an existing partition (formatted) and reuse an existing EFI partition (kept as it is). `filesystem` is `ext4` or `btrfs`. `source` is `null` to use the live USB's `live/filesystem.squashfs`, or a path to a squashfs image or a root directory.

Check a plan without installing:

```sh
tomos-installer check-plan < plan.json
sudo tomos-installer backend --dry-run < plan.json     # prints every step and command
```

## Steps

Every step is a list of explicit actions built by `build_steps()`; `--dry-run` prints them and the unit tests check them.

| # | Step | What happens |
|---|------|--------------|
| 1 | Checking the computer | Must be root; the disk must be a real block device, not the live USB, not read-only, at least 12 GB. Desktop automounts under `/media` are unmounted and swap on the disk is turned off; anything else that's mounted stops the install. |
| 2 | Partitioning (erase only) | `wipefs -a`, then `sfdisk` writes GPT: **1 MiB BIOS boot**, **512 MiB EFI system**, **1 GiB boot** (encrypted installs only), **rest Tom OS**. Without encryption root is #3; with it the separate `/boot` is #3 and the LUKS container is #4. |
| 3 | Formatting | `mkfs.fat -F 32 -n TOMOS-EFI` (erase only — an existing EFI partition is never formatted). Encrypted installs get `mkfs.ext4 -L TOMOS-BOOT` on the separate `/boot`, then `wipefs -a` on the root partition. Then the layers: with encryption, `cryptsetup luksFormat --type luks2 --pbkdf pbkdf2` and `cryptsetup open`, both fed the passphrase on stdin (pbkdf2 rather than argon2 keeps the volume openable from the signed GRUB's rescue shell); with LVM, `pvcreate` → `vgcreate tomos` → `lvcreate -l 100%FREE -n root`. Finally `mkfs.ext4 -L tomos`/`mkfs.btrfs -L tomos` on whatever device the layers end at, with `-O ^metadata_csum_seed` for ext4 because GRUB 2.14 cannot follow that feature. UUIDs are chosen up front so `/etc/fstab` can be written without probing. |
| 4 | Mounting | Target at `/mnt/tomos-target`. Btrfs gets subvolumes `@`, `@home`, `@swap` and `@snapshots`, mounted with `compress=zstd:1,noatime`. The separate `/boot` is mounted first, then the ESP on `/boot/efi`. |
| 5 | Copying tomos | `unsquashfs -f -percentage` from the live medium (or `rsync -aHAXx` from a directory). This is ~60% of the progress bar. |
| 6 | Language, time, keyboard | `/etc/fstab`, `/etc/crypttab` for encrypted installs (the initramfs unlocks root from it; `none` means "ask on the console"), swap file (`fallocate`+`mkswap`, or `btrfs filesystem mkswapfile`), hostname and hosts, a fresh machine ID, `locale-gen`, `/etc/default/locale`, `/etc/localtime`, `/etc/default/keyboard` (`XKBLAYOUT`/`XKBVARIANT`, which the console and X11 read), and `kb_layout`/`kb_variant` in the Hyprland skeleton config `/etc/skel/.config/hypr/hyprland.conf`. |
| 7 | Creating the user | `useradd -m` with the groups `adm cdrom dip lpadmin plugdev sudo audio video netdev users` that exist, password through `chpasswd` on stdin (shown as `(hidden)` in logs), root locked. Optional automatic sign-in writes `auto_login_user` and `auto_login_session = Hyprland` into `/etc/ly/config.ini`. |
| 8 | Removing the live tools | Binds `/dev`, `/dev/pts`, `/proc`, `/sys`, `/run` (and `efivarfs` on UEFI), purges `live-boot`, `live-config`, `live-tools` and Calamares if installed, removes the live-only launchers, the live setup unit and its passwordless-sudo rule, and live-build's `policy-rc.d`. Then ly is the display manager: `systemctl --root=… enable ly@tty2.service NetworkManager.service`, `/etc/systemd/system/display-manager.service` pointed at `ly@tty2.service`, and `graphical.target` as the default. |
| 9 | Boot loader | The squashfs is built without a kernel, so the live kernel is installed into the new system and a fresh initramfs built from the target's own modules with `MODULES=most`. Encrypted installs already have `/etc/crypttab` from step 6; only a *manual* encrypted layout, whose `/boot` sits inside the container, adds `GRUB_ENABLE_CRYPTODISK=y`, while an erase install's separate `/boot` needs no unlocking. GRUB defaults: `GRUB_DISTRIBUTOR="tomos"`, the neon theme, `quiet splash`, a hidden 2 s menu on erase installs and a 5 s menu with os-prober on partition installs. The backend reads the firmware's `SecureBoot` efivar, logs `secure boot: enabled/disabled`, and when it is enabled and shim-signed is present installs with `grub-install --uefi-secure-boot` (shim → Canonical's signed GRUB → signed kernel); otherwise it installs the unsigned loader. The signed binaries cannot be edited, so their compiled expectations are met instead: `/EFI/ubuntu/grub.cfg` is filled with the real config, `/boot/grub/grub.cfg` on the ESP gets the same copy, and `EFI/BOOT/BOOTX64.EFI` + `grubx64.efi` become shim and the signed GRUB. Then `update-grub`, plus `grub-install --target=i386-pc` for BIOS and `--target=x86_64-efi --removable` as the fallback path, with an NVRAM entry "tomos" when booted in UEFI mode. Btrfs installs also get the snapshot apt hook and a `fresh-install` snapshot. |
| 10 | Finishing up | Copies the log to `/var/log/tomos-installer.log` in the new system, `sync`, `umount -R`. |

If any required action fails, the backend unmounts everything, closes the LUKS mapper and deactivates the volume group, reports the error and the window shows the failure page. The full log is always in `/var/log/tomos-installer.log` on the live system.

## Progress protocol

One JSON object per line on stdout:

```json
{"type":"step","index":4,"total":10,"title":"Copying tomos"}
{"type":"progress","value":0.42}
{"type":"log","text":"$ mkfs.ext4 -F -q -L tomos -U … /dev/nvme0n1p3"}
{"type":"done"}
{"type":"error","text":"/dev/sda1 is in use (mounted at /home). Unmount it and try again."}
```

That makes the backend easy to drive from scripts or a different front end.

## Safety

- The window only *describes* what will happen; the backend re-validates the plan (device names, username, hostname, locale, time zone, keyboard names) before running anything.
- The live USB is detected (`/run/live/medium`) and refused, both in the disk list and in the backend.
- Loop devices are refused unless `--allow-loop` is given (for testing).
- Nothing is written before the confirmation dialog on the Summary page.
- Commands are run directly (no shell), so names can't inject commands.
