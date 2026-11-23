# tomos icon set

Seventeen application marks for tomos, drawn on a shared hex plate. One covers
every app the image ships that a person can launch, so the app grid never mixes
our marks with stock theme icons. The installer and editor entries name their
marks directly; the rest replace the icon on the stock entries (see the wiring
table below).

## Files

| File | Purpose |
|---|---|
| `tomos-{installer,terminal,files,browser,settings,editor}.svg` | the original six marks |
| `tomos-{video,images,archive,reader,audio,bluetooth,disks,passwords,vms,monitor,calculator}.svg` | the rest of the set |
| `gallery.html` | large-size review page |
| `review.html` | print layout used for `out/tomos-icons.pdf` (A4 landscape) |
| `contact-sheet.svg` | single-sheet overview |
| `marks` | the set's membership: one mark per line, the single owner of the list |
| `launcher/tomos-*-42.png` | 42 px references for the Pillow-only boot-harness icon checks |
| `../../build/check-icons.py` | build-time legibility/distinctness check |

## Geometry

- Canvas 512 × 512. Hex plate: vertices `(256,36) (446,142) (446,362)
  (256,468) (66,362) (66,142)`, a faint inner hairline at
  `(256,92) … (256,404)`.
- Glyphs are deliberately 190–280 px wide (37–55 % of the canvas). The first
  editor and installer drafts were ~176–196 px and collapsed into unreadable
  shapes at 32 px; do not shrink below ~190 px without re-running the check.
- Strokes: outer plate 6 px at 30 % plus a 2 px bright edge; glyph body
  15–19 px, glow 30–36 px at 15 %.

## Palette

| Token | Value |
|---|---|
| plate gradient | `#0a2439` → `#050b12` (diagonal) |
| ink gradient | `#d6fdff` → `#25ddff` → `#0a74cf` |
| plate edge | `#c8fbff` at 90 % |
| plate glow | `#2ee4ff` at 30 % |
| secondary detail | `#0a86c4` / `#2f8fb8` |

## What each mark is

| Mark | Shape |
|---|---|
| `installer` | download arrow into a tray |
| `terminal` | window frame with a chevron prompt |
| `files` | folder |
| `browser` | globe with meridian and equator |
| `settings` | three sliders with lit knobs |
| `editor` | page with a folded corner and text lines |
| `video` | play triangle |
| `images` | framed picture: sun over two hills |
| `archive` | squat parcel: wide body, lid seam, taped band down the middle |
| `reader` | open book |
| `audio` | speaker with two sound arcs |
| `bluetooth` | the bluetooth rune |
| `disks` | drive bay: seam, activity light, second bay |
| `passwords` | key |
| `vms` | display with an isometric cube on it |
| `monitor` | gauge with a needle, ticks and a baseline |
| `calculator` | body with a display panel and six keys |

## App wiring

`build/20-customize.sh` installs the SVGs, renders the rasters, then points each
entry at its mark:

| Desktop entry | Mark |
|---|---|
| `tomos-installer.desktop` | `installer` |
| `kitty.desktop`, `vim.desktop` | `terminal` |
| `thunar.desktop`, `thunar-bulk-rename.desktop` | `files` |
| `org.gnome.Epiphany.desktop` | `browser` |
| `io.github.bluemancz.hyprmod.desktop`, `thunar-settings.desktop`, `org.xfce.mousepad-settings.desktop` | `settings` |
| `tomos-worddocedit.desktop`, `org.xfce.mousepad.desktop` | `editor` |
| `mpv.desktop` | `video` |
| `imv.desktop`, `imv-dir.desktop` | `images` |
| `org.gnome.FileRoller.desktop` | `archive` |
| `org.pwmt.zathura.desktop`, `org.pwmt.zathura-pdf-poppler.desktop` | `reader` |
| `org.pulseaudio.pavucontrol.desktop` | `audio` |
| `blueman-manager.desktop`, `blueman-adapters.desktop` | `bluetooth` |
| `org.gnome.DiskUtility.desktop`, `gnome-disk-image-mounter.desktop`, `gnome-disk-image-writer.desktop` | `disks` |
| `org.gnome.seahorse.Application.desktop`, `gcr-prompter.desktop` | `passwords` |
| `virt-manager.desktop`, `qemu.desktop` | `vms` |
| `btop.desktop`, `htop.desktop` | `monitor` |
| `galculator.desktop` | `calculator` |

Chrome keeps its own brand mark. Folder, mimetype and status icons stay on the
system theme: this set is the app grid, and a plate at 16 px in a file
manager's sidebar would be noise.

## Rendering and checks

`build/20-customize.sh` reads `marks`, installs those SVGs into
`/usr/share/icons/hicolor/scalable/apps/`, renders PNGs at 16, 24, 32, 48, 64,
128, 256 and 512 px **inside the rootfs** with `rsvg-convert` from
`librsvg2-bin`, and then runs `build/check-icons.py … --marks`. The check fails
the build if a mark reaches its tile edge or if two icons look alike at 16/24/32
px — every mark is compared pairwise, so a new one must stay distinct from all
the others.

To add a mark: draw `tomos-<name>.svg`, add `<name>` to `marks`, and point the
entry at it in the wiring table in `build/20-customize.sh`. The checker and the
boot harness both read `marks`, so nothing else needs updating.

The image also ships `qt6-svg-plugins`, so Qt apps can read SVG icons directly;
the raster sizes remain as a fallback and for GTK.

The boot harness loads `launcher/*-42.png` with Pillow and resizes them in memory,
so it does not need `rsvg-convert` at runtime. It needs a reference for every
mark, so regenerate them all after changing the artwork:

```sh
while read -r n; do
  case "$n" in ''|\#*) continue ;; esac
  rsvg-convert -w 42 -h 42 -o "launcher/tomos-$n-42.png" "tomos-$n.svg"
done < marks
```

## Provenance

The artwork is original to tomos and contains no third-party icon assets. It is
covered by the repository's licence.
