# AppStream, as ../meson.sh builds a Meson project.  A script of its own
# for its tarball, whose paths start ./AppStream-<version>/: one directory
# more than unpack (system-package.sh) takes off.
tar -xf $src --strip-components=2 --no-same-owner
[ -f meson.build ] || { echo "appstream.sh: no meson.build where the tarball was unpacked" >&2; exit 1; }
meson setup build --prefix=/usr --bindir=bin --sbindir=bin --libdir=lib/$triplet \
    --libexecdir=lib --sysconfdir=/etc --localstatedir=/var --buildtype=release \
    --wrap-mode=nodownload ${meson_arguments:-}
ninja -C build -j$jobs
DESTDIR=$out ninja -C build install
