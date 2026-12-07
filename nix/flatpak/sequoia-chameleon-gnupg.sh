# Sequoia's gpg (sequoia-chameleon-gnupg) for GPGME, as nix/cargo.sh
# builds a Rust program: gpg-sq alone, as /usr/lib/sequoia-gpg/gpg
# (flatpak.nix says why there).  Not gpgv-sq, which GPGME does not run.
unpack $src

# Cargo is given the crates as a directory of their sources, one
# directory a crate, each with the checksum of the archive it came from.
mkdir vendor
for crate in $crates; do
    name=$(basename $crate .crate)
    # the store's name is <hash>-<name>-<version>.crate
    name=${name#*-}
    unpack $crate vendor/$name
    checksum=$(sha256sum < $crate)
    echo "{\"files\":{},\"package\":\"${checksum%% *}\"}" > vendor/$name/.cargo-checksum.json
done

# The patches are of sequoia-ipc, a crate it is made of
# (files/sequoia-chameleon-gnupg/).
# --fuzz=0: one that no longer fits exactly is to be looked at, not applied.
for fix in $patches; do
    patch --fuzz=0 -p1 -d vendor/sequoia-ipc-[0-9]* -i $fix
done

# bindgen, which makes the Rust bindings to OpenSSL, loads libclang, and
# looks for it where it is told
export LIBCLANG_PATH=/usr/lib/$triplet

export CARGO_HOME=$PWD/cargo-home
mkdir -p $CARGO_HOME
cat > $CARGO_HOME/config.toml <<END
[source.crates-io]
replace-with = "vendored"
[source.vendored]
directory = "$PWD/vendor"
END

cargo build --release --offline --locked -j$jobs --bin gpg-sq $cargo_arguments
install -D -m 755 target/release/gpg-sq $out/usr/lib/sequoia-gpg/gpg

# GPGME takes the version a gpg says it is from the end of the first line
# of its --version ("gpg (GnuPG-compatible Sequoia Chameleon) 2.2.40"):
# a gpg that does not run, or says none, is none to it
$out/usr/lib/sequoia-gpg/gpg --version | head -1 | grep -q '^gpg (GnuPG.* 2\.[0-9.]*$'
