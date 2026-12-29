# Night Reader patches for `fast_gbk`

## Source

- Package: [`fast_gbk` 1.0.0](https://pub.dev/packages/fast_gbk/versions/1.0.0)
- Archive: `https://pub.dev/api/archives/fast_gbk-1.0.0.tar.gz`
- Archive SHA-256: `3f0dc0309986f615404ea8d1fccf00a535dc00ee90b88d71492866bd95586489`
- Upstream repository: <https://github.com/lixiangthinker/fast_gbk>
- Vendored version: `1.0.0+nightreader.1`
- License: BSD 3-Clause; the upstream [`LICENSE`](LICENSE) is retained unchanged.
- Vendored files: `lib/`, `LICENSE`, `CHANGELOG.md`, `README.md`.

## Patch `nightreader.1`: compact character table

Upstream keeps the character table as two top-level map literals with about
24,000 entries each. The AOT compiler turns them into code that inserts every
entry, which takes 1.67 MB of `libapp.so`, and each isolate that touches GBK
builds both maps on the heap.

- `lib/src/gbk_table.dart` (new) replaces `gbk_decoder_map.dart` and
  `gbk_encoder_map.dart`: one constant string with the 23,940 double-byte
  characters in code order, plus the 66 private-use code points that upstream
  accepts only when encoding.
- `lib/src/gbk_lookup.dart` (new) indexes that string to decode, and inverts it
  into a 128 KB `Uint16List` on the first encode.
- `lib/src/gbk.dart` calls the two lookups instead of the maps. The codec's
  behaviour, including malformed input and chunked conversion, is unchanged.
  Lint fixes only: constant names, one empty statement and two overrides that
  just called `super.bind`.

`test/core/utils/gbk_table_test.dart` compares every byte pair and every UTF-16
code unit with hashes taken from the upstream maps.
