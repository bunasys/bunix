mkdir -p $out
cp -r --no-preserve=ownership $kernel/apple-intel/usr $out/
# Which kernel they are of: another build's, of the same source even, does
# not take them (each signs with a key of its own).  The extension's build
# compares it with the system's (images/extension-parts.sh).
sha256sum < $kernel/usr/lib/modules/*/vmlinuz > $out/of-kernel
