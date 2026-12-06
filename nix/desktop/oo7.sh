unpack $src

# ashpd 0.14.3 (oo7-crates.json), not the 0.14.2 of oo7 0.7.3's
# Cargo.lock: with 0.14.2 the portal's backend refuses a request that
# brings no token from an earlier one, and Chromium and Electron bring
# none, so that they would get no secret at all.  0.14.3 is that fix
# alone.  To go with an oo7 whose Cargo.lock has it.
if ! grep -x -A1 'name = "ashpd"' Cargo.lock | grep -q -x 'version = "0.14.2"'; then
    echo "oo7.sh: Cargo.lock's ashpd is not the 0.14.2 this replaces" >&2
    exit 1
fi
sed -i -e '/^name = "ashpd"$/,/^checksum = /{' \
    -e 's/^version = "0.14.2"$/version = "0.14.3"/' \
    -e 's/^checksum = ".*"$/checksum = "b60a01f4fbcba6a522ec4d285893bd0ce36f5987a8b3bf636e6aeb2d2acdf8ac"/' \
    -e '}' Cargo.lock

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

# Four of the workspace's members: the daemon (with oo7-daemon-login,
# which holds a login's password until the daemon takes it), the PAM
# module that hands it the password, oo7-cli, a person's way to the
# keyring from a terminal, and the portal's backend, a sandboxed
# application's way to it (below).  Not the others: the git and cargo
# credential helpers, the KWallet tools and the Python binding.
# The PAM module starts oo7-daemon-login itself, at the path it is built
# with; bunix's helpers are in /usr/lib, not /usr/libexec.
export OO7_DAEMON_LOGIN_PATH=/usr/lib/oo7/oo7-daemon-login
cargo build --release --frozen -j$jobs -p oo7-daemon -p oo7-pam -p oo7-cli -p oo7-portal
install -D -m 755 target/release/oo7-daemon $out/usr/lib/oo7/oo7-daemon
install -D -m 755 target/release/oo7-daemon-login $out/usr/lib/oo7/oo7-daemon-login
install -D -m 755 target/release/libpam_oo7.so $out/usr/lib/$triplet/security/pam_oo7.so
install -D -m 755 target/release/oo7-cli $out/usr/bin/oo7-cli
install -D -m 755 target/release/oo7-portal $out/usr/lib/oo7/oo7-portal

# The user unit, from upstream's template as its meson build fills it in.
# It starts with each person's services (default.target), so that the
# keyring is there before the first program asks for it: upstream ships
# no D-Bus activation file.
units=$out/usr/lib/systemd/user
mkdir -p $units/default.target.wants
sed -e 's|@dbus_known_name@|org.freedesktop.secrets|' \
    -e 's|@libexecdir@/@binary@|/usr/lib/oo7/oo7-daemon|' \
    server/data/oo7-daemon.service.in > $units/oo7-daemon.service
ln -s oo7-daemon.service $units/dbus-org.freedesktop.secrets.service
ln -s ../oo7-daemon.service $units/default.target.wants/oo7-daemon.service

# The portal's backend (org.freedesktop.impl.portal.Secret): a sandboxed
# application has no way to the Secret Service itself, and asks the
# desktop portal for one secret of its own, which this makes, keeps in
# the person's keyring and hands back each time.  Electron's and
# Chromium's Flatpaks keep their passwords' key so.  Its three files,
# from upstream's templates as its meson build fills them in: what tells
# the portal of it, its user unit, and the D-Bus service file through
# which the session bus starts that unit when the portal asks.  The
# portal takes it for Secret because bunix's portals.conf says so
# (../flatpak/xdg-desktop-portal-gtk.sh): its UseIn names GNOME alone.
portal_name=org.freedesktop.impl.portal.desktop.oo7
fill_portal_template() {
    sed -e "s|@dbus_name@|$portal_name|" \
        -e 's|@libexecdir@/@bin_name@|/usr/lib/oo7/oo7-portal|' \
        portal/data/$1 > $2
}
mkdir -p $out/usr/share/xdg-desktop-portal/portals $out/usr/share/dbus-1/services
fill_portal_template oo7-portal.portal.in $out/usr/share/xdg-desktop-portal/portals/oo7-portal.portal
fill_portal_template oo7-portal.service.in $units/oo7-portal.service
fill_portal_template $portal_name.service.in $out/usr/share/dbus-1/services/$portal_name.service
ln -s oo7-portal.service $units/dbus-$portal_name.service

if grep -rn '@' $units $out/usr/share; then
    echo "oo7.sh: a template left unfilled" >&2
    exit 1
fi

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
