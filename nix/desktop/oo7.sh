unpack $src

# ../cargo.sh's lines that give cargo its crates
mkdir vendor
for crate in $crates; do
    name=$(basename $crate .crate)
    # the store's name is <hash>-<name>-<version>.crate
    name=${name#*-}
    unpack $crate vendor/$name
    checksum=$(sha256sum < $crate)
    echo "{\"files\":{},\"package\":\"${checksum%% *}\"}" > vendor/$name/.cargo-checksum.json
done
export CARGO_HOME=$PWD/cargo-home
mkdir -p $CARGO_HOME
cat > $CARGO_HOME/config.toml <<END
[source.crates-io]
replace-with = "vendored"
[source.vendored]
directory = "$PWD/vendor"
END

# Three of the workspace's members: the daemon (with oo7-daemon-login,
# which holds a login's password until the daemon takes it), the PAM
# module that hands it the password, and oo7-cli, a person's way to the
# keyring from a terminal.  Not the others: the portal, the git and cargo
# credential helpers, the KWallet tools and the Python binding.
# The PAM module starts oo7-daemon-login itself, at the path it is built
# with; bunix's helpers are in /usr/lib, not /usr/libexec.
export OO7_DAEMON_LOGIN_PATH=/usr/lib/oo7/oo7-daemon-login
cargo build --release --frozen -j$jobs -p oo7-daemon -p oo7-pam -p oo7-cli
install -D -m 755 target/release/oo7-daemon $out/usr/lib/oo7/oo7-daemon
install -D -m 755 target/release/oo7-daemon-login $out/usr/lib/oo7/oo7-daemon-login
install -D -m 755 target/release/libpam_oo7.so $out/usr/lib/$triplet/security/pam_oo7.so
install -D -m 755 target/release/oo7-cli $out/usr/bin/oo7-cli

# The user unit, from upstream's template as its meson build fills it in.
# It starts with each person's services (default.target), so that the
# keyring is there before the first program asks for it: upstream ships
# no D-Bus activation file.
units=$out/usr/lib/systemd/user
mkdir -p $units/default.target.wants
sed -e 's|@dbus_known_name@|org.freedesktop.secrets|' \
    -e 's|@libexecdir@/@binary@|/usr/lib/oo7/oo7-daemon|' \
    server/data/oo7-daemon.service.in > $units/oo7-daemon.service
if grep -n '@' $units/oo7-daemon.service; then
    echo "oo7.sh: a template left unfilled" >&2
    exit 1
fi
ln -s oo7-daemon.service $units/dbus-org.freedesktop.secrets.service
ln -s ../oo7-daemon.service $units/default.target.wants/oo7-daemon.service

# x86_64: the TPM key that opens a person's keyring in place of their
# login password, which greetd's PAM file makes at a first login
# (keyring-tpm-key), and the command they look after it with
# (bunix-keyring).  Not on a Mac, which has no TPM.
case $system in
    x86_64-linux)
        install -D -m 755 $files/keyring-tpm-key $out/usr/lib/bunix/keyring-tpm-key
        install -D -m 755 $files/bunix-keyring $out/usr/bin/bunix-keyring
        ;;
    aarch64-linux) ;;
    *) echo "oo7.sh: no keyring choice made for $system" >&2; exit 1 ;;
esac
