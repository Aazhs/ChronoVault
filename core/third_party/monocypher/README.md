# Monocypher 4.0.3

Source [release archive](https://github.com/LoupVaillant/Monocypher/releases/download/4.0.3/monocypher-4.0.3.tar.gz)
with SHA-256 `8cc9bc341a66249016db9bd70e9142d8d0aef9945973744b1ac05dbc55d8ee66`.

The files `src/monocypher.{c,h}`, `src/optional/monocypher-ed25519.{c,h}`
and `LICENCE.md` are unmodified, in one directory. The optional module supplies
HKDF and HMAC with SHA-512. The core uses the main module for XChaCha20-Poly1305
and memory wiping. See LICENCE.md for BSD-2-Clause or CC0-1.0 terms.
