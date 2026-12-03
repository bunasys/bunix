# glibc's ldd, as its build made it (toolchain/glibc.sh keeps it in
# scripts/, outside its /usr)
install -D -m 755 $glibc/scripts/ldd $out/usr/bin/ldd
