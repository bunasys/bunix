# Flatpak (docs/flatpak.md): ../meson.sh's lines, with what it is to run
# that the system has (bubblewrap, xdg-dbus-proxy), and what bunix adds:
# Flathub, and the system helper's user.
#
# No dconf, malcontent (parental controls), SELinux, X11's xauth, man
# pages or tests.  Wayland's security context on: Flatpak marks an
# application's Wayland connection as the sandbox's, for a compositor
# that limits what such a connection may ask for.
unpack $src
meson setup build --prefix=/usr --bindir=bin --sbindir=bin --libdir=lib/$triplet \
    --libexecdir=lib --sysconfdir=/etc --localstatedir=/var --buildtype=release \
    --wrap-mode=nodownload \
    -Dsystem_bubblewrap=/usr/bin/bwrap -Dsystem_dbus_proxy=/usr/bin/xdg-dbus-proxy \
    -Ddbus_config_dir=/usr/share/dbus-1/system.d -Ddbus_service_dir=/usr/share/dbus-1/services \
    -Dprivileged_group=wheel -Dsystem_helper=enabled -Dsystemd=enabled \
    -Dseccomp=enabled -Dlibzstd=enabled -Dwayland_security_context=enabled \
    -Ddconf=disabled -Dmalcontent=disabled -Dselinux_module=disabled -Dxauth=disabled \
    -Dgir=disabled -Dgtkdoc=disabled -Ddocbook_docs=disabled -Dman=disabled \
    -Dtests=false -Dinstalled_tests=false
ninja -C build -j$jobs
DESTDIR=$out ninja -C build install
# Python scripts for debugging Flatpak itself (bisecting an application's
# history, reading its core dumps): the extension has no Python
rm $out/usr/bin/flatpak-bisect $out/usr/bin/flatpak-coredumpctl

# Flathub, for the system installation (/var/lib/flatpak): Flatpak adds
# a remote it finds in /usr/share/flatpak/remotes.d the first time it
# opens the installation, once, and not again after a person removes it.
# /etc's remotes.d is the machine's own, which an extension cannot
# bring.  A person's own installation (--user) is not given it:
# `flatpak remote-add --user flathub
# https://dl.flathub.org/repo/flathub.flatpakrepo` adds it there.
install -D -m 644 $flathub $out/usr/share/flatpak/remotes.d/flathub.flatpakrepo

# The system helper is started by D-Bus, as a program asks for its name
# (extension-parts.sh lets that be what starts a service).  The user it
# checks a repository's owner against (sysusers.d/flatpak.conf) is made
# before it starts: the boot's sysusers may run before the extension is
# merged, as for greetd's.
install -D -m 644 /dev/stdin $out/usr/lib/systemd/system/flatpak-system-helper.service.d/bunix.conf <<'UNIT'
[Unit]
After=systemd-sysext.service

[Service]
ExecStartPre=/usr/bin/systemd-sysusers /usr/lib/sysusers.d/flatpak.conf
UNIT

# What the extension's tests and a person rely on: the remote's file,
# the D-Bus name the helper is started for, and the environment
# generators that put applications' .desktop files where a launcher
# looks (XDG_DATA_DIRS).  /etc/profile.d's script is the same for a
# login shell, and an extension has no /etc.
grep -q -x 'Url=https://dl.flathub.org/repo/' $out/usr/share/flatpak/remotes.d/flathub.flatpakrepo
grep -q -x 'SystemdService=flatpak-system-helper.service' \
    $out/usr/share/dbus-1/system-services/org.freedesktop.Flatpak.SystemHelper.service
[ -x $out/usr/lib/systemd/user-environment-generators/60-flatpak ]
[ -f $out/usr/lib/sysusers.d/flatpak.conf ]
