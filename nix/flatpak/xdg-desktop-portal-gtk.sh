# xdg-desktop-portal-gtk, as ../meson.sh builds a Meson project, and the
# portal's configuration, which makes it the backend (docs/flatpak.md).
#
# Without three of its parts, each of which reads GNOME's GSettings
# schemas (gsettings-desktop-schemas), which bunix does not have, and
# with no dconf to keep what a person sets in them:
#   wallpaper  also needs gnome-desktop; DMS sets the wallpaper
#   settings   dark mode, the accent colour and fonts, read from
#              org.gnome.desktop.interface: with nothing to set them, it
#              would answer GNOME's defaults whatever DMS shows
#   lockdown   GLib stops a program that asks for a schema it does not
#              have, so the backend would not start at all
unpack $src
meson setup build --prefix=/usr --bindir=bin --sbindir=bin --libdir=lib/$triplet \
    --libexecdir=lib --sysconfdir=/etc --localstatedir=/var --buildtype=release \
    --wrap-mode=nodownload \
    -Dappchooser=enabled -Dwallpaper=disabled -Dsettings=disabled -Dlockdown=disabled
ninja -C build -j$jobs
DESTDIR=$out ninja -C build install

# GTK's backend for every interface it has, whatever the desktop: an
# interface it does not have stays unanswered either way.  But Secret,
# which is the keyring's: oo7's backend (../desktop/oo7.sh), which the
# portal would not take unnamed, since it offers itself to GNOME alone.
# For no desktop in particular (portals.conf, not niri-portals.conf), so
# that it holds when the portal starts before niri has given the session
# XDG_CURRENT_DESKTOP.  Without a configuration the portal takes GTK's
# anyway, as a last resort, with a warning for each interface.  In
# /usr/share, below what a machine's /etc and a person's
# ~/.config/xdg-desktop-portal say: an interface theirs gives no backend
# for is still looked up here.
cat > $out/usr/share/xdg-desktop-portal/portals.conf <<'END'
# bunix's: docs/flatpak.md, "Portal backend"
[preferred]
default=gtk
org.freedesktop.impl.portal.Secret=oo7-portal
END
