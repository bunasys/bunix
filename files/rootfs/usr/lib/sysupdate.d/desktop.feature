# The graphical system as a system extension: Mesa, Wayland, libinput,
# seatd, fonts, niri with DMS and its login screen, PipeWire and
# Alacritty; no browser (docs/schematics.md, "Desktop or console").  Enabled by the installer for a desktop install.
#
#   mkdir -p /etc/sysupdate.d/desktop.feature.d
#   printf '[Feature]\nEnabled=true\n' > /etc/sysupdate.d/desktop.feature.d/enable.conf
#   /usr/lib/systemd/systemd-sysupdate update && systemd-sysext refresh
[Feature]
Description=Desktop (niri with DMS, Alacritty)
Enabled=false
