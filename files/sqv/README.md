# sqv's Cargo.lock

sqv 1.5.0's own Cargo.lock, with crates moved for their security fixes
(nix/base/sqv.sh builds with this one):

- sequoia-openpgp 2.4.0 → 2.5.1: RUSTSEC-2026-0609 to -0615 (fixed in
  2.5.0), and the RustCrypto crates it moved with;
- rustix 1.1.4 → 1.1.6: RUSTSEC-2026-0486.

Made with cargo, from the crate's own lock:

    curl -LO https://static.crates.io/crates/sequoia-sqv/sequoia-sqv-1.5.0.crate
    tar -xzf sequoia-sqv-1.5.0.crate && cd sequoia-sqv-1.5.0
    cargo update -p sequoia-openpgp --precise 2.5.1
    cargo update -p rustix

nix/base/sqv-crates.json lists its crates from crates.io, as the lock has
them.  When a new sqv is released with these or newer, go back to its own
lock and nix/cargo.sh, and remove this directory.
