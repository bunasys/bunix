unpack $src
# After base/tpm2-tss.bst: the libraries systemd loads to use the TPM
# (esys, mu, rc, and the transport to /dev/tpmrm0), without the
# high-level FAPI and its policy library, which need JSON, curl and
# uuid, and without the transports for test adapters on USB and FTDI.
./configure $configure_for_usr --disable-static --disable-doxygen-doc \
    --disable-fapi --disable-policy --with-crypto=ossl \
    --disable-tcti-libtpms --disable-tcti-spi-ltt2go \
    --disable-tcti-spi-ftdi --disable-tcti-i2c-ftdi \
    --with-udevrulesdir=/usr/lib/udev/rules.d --with-udevrulesprefix=60- \
    --with-sysusersdir=/usr/lib/sysusers.d --with-tmpfilesdir=/usr/lib/tmpfiles.d
make
make DESTDIR=$out install

# /var is the running system's, not a package's: the install makes the
# FAPI's state directories there, and the FAPI is not built
rm -rf $out/var
# The tss group, which the udev rule gives /dev/tpm* to: the install
# leaves it out when it finds no systemd-sysusers to run.  And no rule
# for the USB adapter, whose transport is not built.
install -D -m 644 dist/sysusers.d/tpm2-tss.conf $out/usr/lib/sysusers.d/tpm2-tss.conf
rm -f $out/usr/lib/udev/rules.d/60-ltt2go-udev.rules
