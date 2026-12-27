unpack $src
# Only the program: its makefile's `all` builds its tests as well, and
# `install` has directories bunix does not.
make -j$jobs CC=cc bin/mbpfan
install -D -m 755 bin/mbpfan $out/usr/bin/mbpfan
install -D -m 644 $udev_rules $out/usr/lib/udev/rules.d/90-mbpfan.rules
install -D -m 644 $service $out/usr/lib/systemd/system/mbpfan.service
