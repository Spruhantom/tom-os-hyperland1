# Tom OS 26.10 ISO download

The v26.10 release uses three Git LFS parts. These files are published on the repository's `main` branch so the release page's existing `main/download/` link resolves correctly.

## Files

- [Part 1](tomos-26.10-amd64.iso.part1) — 1,048,576,000 bytes
- [Part 2](tomos-26.10-amd64.iso.part2) — 1,048,576,000 bytes
- [Part 3](tomos-26.10-amd64.iso.part3) — 664,059,904 bytes
- [Part checksums](parts.sha256)
- [Joined ISO checksum](tomos-26.10-amd64.iso.sha256)

Download the raw Git LFS content for each part. Do not concatenate the small pointer text files; they only identify the stored LFS objects.

Linux/macOS:

```sh
cat tomos-26.10-amd64.iso.part1 tomos-26.10-amd64.iso.part2 tomos-26.10-amd64.iso.part3 > tomos-26.10-amd64.iso
sha256sum -c tomos-26.10-amd64.iso.sha256
```

Expected SHA-256: `51ce25324e256481823bc3a957e3d74f06dc9c4bc6c16baea3e3c6ab97862b4f`.
