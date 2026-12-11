# Zstandard decoder (vendored)

Receipts reads Codex's compressed rollouts (`rollout-*.jsonl.zst`) with the decompressor from Zstandard 1.6.0. macOS has
no public zstd library (the Compression framework and the system libarchive have no zstd decoder), so the decoder is
compiled into the app and nothing has to be installed.

- Upstream: https://github.com/facebook/zstd, release v1.6.0 (published 2026-11-23)
- Archive: `zstd-1.6.0.tar.gz`, SHA-256 `2ba599ae2a257976278e7e71e998433a387bfd18aa7b78678229fd5d84f5e9b8`,
  matching the release's `zstd-1.6.0.tar.gz.sha256`
- Signature: `zstd-1.6.0.tar.gz.sig` verifies with the Zstandard Release Signing Key `<signing@zstd.net>`,
  fingerprint `4EF4 AC63 455F C9F4 545D  9B7D EF8F E995 28B5 2FFD`, the key the v1.5.0 release notes name for all
  later releases
- License: dual BSD / GPLv2 at the user's option (see `LICENSE` and `COPYING`); Receipts uses it under the BSD license.
  The app bundle carries `LICENSE` as `Contents/Resources/Zstandard-LICENSE.txt`.

## Files

Only the files the single-file decoder recipe includes, at their upstream paths and byte-for-byte unchanged, each with
its own copyright notice: `LICENSE`, `COPYING`, `build/single_file_libs/zstddeclib-in.c`, `lib/zstd.h`,
`lib/zstd_errors.h`, and the headers and sources it includes from `lib/common` and `lib/decompress`.

`zstddeclib-in.c` is compiled directly with `-I Sources/zstd/lib` instead of being merged into one file with
upstream's `combine.py`; the result is the same code, with the settings that file sets (no legacy formats, no
assembly, no tracing, error strings stripped). `scripts/build.sh` compiles it for arm64 and x86_64.

To check the files against a release archive, unpack it and compare each file listed here, for example:

```sh
cd Sources/zstd && find . -type f ! -name PROVENANCE.md | while read -r f; do cmp "$f" "/path/to/zstd-1.6.0/$f"; done
```

To update: download the new release with its `.sha256` and `.sig`, verify both, replace these files with the new
release's copies of the same paths, add any new file the compiler reports as missing, and update this note.
