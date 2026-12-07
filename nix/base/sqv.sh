# sqv, as nix/cargo.sh builds a Rust program, with a Cargo.lock of
# bunix's in place of the one its crate has: $cargo_lock moves its crates
# past those sqv 1.5.0 was released with, for their security fixes
# (files/sqv/README.md).  A script of its own, as base/bindgen.sh is, so
# that the other Rust programs' builds stay as they are.
unpack $src
cp $cargo_lock Cargo.lock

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

# --no-track: without cargo's own list of what it installed, which is for
#   a person's home directory
cargo install --path . --root $out/usr --no-track --offline --locked -j$jobs ${cargo_arguments:-}
