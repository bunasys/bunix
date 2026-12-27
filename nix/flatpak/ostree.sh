# OSTree for Flatpak: the library, and the ostree command to look into a
# repository with.  Not what makes it a system's own update method
# (bunix has its own, docs/updates.md): its boot units and generator,
# ostree-prepare-root, and its dracut, mkinitcpio and GRUB pieces are
# not built, or are taken out after the install.
#
# curl for HTTPS, GPGME for the signatures; no libsoup, composefs,
# SELinux, Avahi or rofiles-fuse.
unpack $src
for fix in $patches; do
    patch --fuzz=0 -p1 -i $fix
done
./configure $configure_for_usr --disable-static \
    --with-curl --without-soup --without-soup3 --with-gpgme --with-libarchive \
    --with-crypto=openssl --with-openssl --with-libmount --with-libsystemd \
    --without-composefs --without-selinux --without-smack --without-avahi \
    --without-dracut --without-mkinitcpio --without-builtin-grub2-mkconfig \
    --disable-rofiles-fuse --disable-man --disable-gtk-doc --disable-introspection
make
make DESTDIR=$out install
# A system that boots from an OSTree deployment is not this one: units
# that would remount /sysroot, finalize a staged deployment, or check a
# boot (the extension's build refuses a unit nothing starts, and these
# are none to start), and ostree-prepare-root's initramfs pieces.
rm -rf $out/usr/lib/systemd $out/usr/lib/ostree $out/usr/lib/dracut $out/usr/lib/tmpfiles.d/ostree-tmpfiles.conf
# the library and its pkg-config file, which Flatpak's build asks for
ls $out/usr/lib/$triplet/libostree-1.so.1 > /dev/null
[ -f $out/usr/lib/$triplet/pkgconfig/ostree-1.pc ]
