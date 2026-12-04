# AppStream, as ../meson.sh builds a Meson project.  A script of its own
# for its tarball, whose paths start ./AppStream-<version>/: one directory
# more than unpack (system-package.sh) takes off.
tar -xf $src --strip-components=2 --no-same-owner
[ -f meson.build ] || { echo "appstream.sh: no meson.build where the tarball was unpacked" >&2; exit 1; }
# Without data/: appstreamcli's own metainfo, translated with itstool,
# which bunix does not have, gettext's rules for metainfo files, and a
# template appstream.conf.  The library, which is what Flatpak uses, needs
# none of them, and nothing else in the build uses what data/ defines.
if ! grep -q -x "subdir('data/')" meson.build; then
    echo "appstream.sh: meson.build has no subdir('data/') line to take out" >&2
    exit 1
fi
sed -i "/^subdir('data\/')\$/d" meson.build
meson setup build --prefix=/usr --bindir=bin --sbindir=bin --libdir=lib/$triplet \
    --libexecdir=lib --sysconfdir=/etc --localstatedir=/var --buildtype=release \
    --wrap-mode=nodownload ${meson_arguments:-}
ninja -C build -j$jobs
DESTDIR=$out ninja -C build install
