# Argon2 (reference implementation)

The recovery code's key derivation (circles, jagajaga/suslik `frontdesk/PROTOCOL.md` §6: Argon2id, t = 3,
m = 262144 KiB, p = 1, 64 bytes) uses the reference C implementation of Argon2 by its authors, unchanged:

- source: https://github.com/P-H-C/phc-winner-argon2, tag `20190702`, commit `62358ba2123abd17fccf2a108a301d4b52c01a7c`;
- licence: CC0 1.0 or Apache 2.0, at the user's option (`LICENSE`);
- files: `include/argon2.h`, and from `src/` the portable core (`argon2.c`, `core.c`, `encoding.c`, `ref.c`,
  `thread.c` and their headers, `blake2/blake2b.c` and its headers). The SSE path (`opt.c`), the command line, the
  benchmarks and the test generators are left out. It builds with `ARGON2_NO_THREADS` (one lane).

`Package.swift` builds it as the C target `CArgon2`; `Sources/CirclesCore/Recovery.swift` calls `argon2id_hash_raw`.
`Tests/CirclesCoreTests` checks it against RFC 9106's Argon2id test vector and the recovery vector.
