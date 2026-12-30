# The kernel image, on x86 its modules (boot/linux/ says of each
# architecture what it has), and the program that packs an initramfs for
# it.
#
# The configuration is the kernel's own default for the architecture
# (with, on a Mac's, the source's list of what a Mac needs), then bunix's
# options: $options_directory has one file of them per
# architecture.
#
# Built with clang and LLVM's linker and tools (LLVM=1), on every
# architecture: the kernel's Rust code (a Mac's drivers, and the QR code
# of a kernel that stops) requires it, Aurora's kernel is tested so, and
# x86 is built the same way.
#
# Installed in /usr/lib/modules/<release>/, the place UAPI.9 gives the
# kernel image, as vmlinuz whatever the architecture calls it.
unpack $src
for fix in $patches; do
    patch -p1 < $fix
done

case $system in
    aarch64-linux)
        kernel_arch=arm64
        # asahi.config: the source's own list of what a Mac needs
        default_configuration="defconfig asahi.config"
        wanted_options=$options_directory/aarch64.config
        # a Mac's boot loader hands the kernel the device tree of the
        # machine: a directory of arch/arm64/boot/dts/
        device_trees=apple
        image=arch/arm64/boot/Image
        # asahi.config has modules, and none is installed: what a Mac
        # needs is in the image (boot/linux/aarch64.config)
        install_modules=no
        ;;
    x86_64-linux)
        kernel_arch=x86
        default_configuration=x86_64_defconfig
        wanted_options=$options_directory/x86_64.config
        # a PC's firmware describes the machine itself
        device_trees=
        image=arch/x86/boot/bzImage
        install_modules=yes
        ;;
    *) echo "linux.sh: there is no kernel configuration for $system yet" >&2; exit 1 ;;
esac

# bindgen loads libclang, and looks for it where it is told
export LIBCLANG_PATH=/usr/lib/$triplet

# The kernel records who built it, where and when: always the same here.
kernel_make() {
    make ARCH=$kernel_arch LLVM=1 LOCALVERSION=-bunix \
        KBUILD_BUILD_USER=bunix KBUILD_BUILD_HOST=bunix \
        KBUILD_BUILD_TIMESTAMP="$(date -u -d @$SOURCE_DATE_EPOCH)" \
        "$@"
}

# where the configuration says the kernel's built-in certificate is,
# and its logo
install -D -m 644 $verity_certificate bunix/verity.crt
install -D -m 644 $logo bunix/logo-mono.pbm

kernel_make $default_configuration
scripts/kconfig/merge_config.sh -m .config $wanted_options
kernel_make olddefconfig

# An option whose requirements are not met is dropped without a word: make
# sure each one asked for is there.
grep -E '^(CONFIG_|# CONFIG_)' $wanted_options | while read -r option; do
    if ! grep -q -x -F "$option" .config; then
        echo "linux.sh: not applied: $option" >&2
        exit 1
    fi
done

kernel_make $(basename $image)

release=$(kernel_make -s kernelrelease)
install -D -m 644 $image $out/usr/lib/modules/$release/vmlinuz
install -m 644 .config $out/usr/lib/modules/$release/config

if [ $install_modules = yes ]; then
    kernel_make modules
    # Each is stripped, signed and compressed on the way, in that order.
    # depmod runs after, by hand: the kernel's own call would look for
    # the modules under <root>/lib.
    kernel_make INSTALL_MOD_PATH=$out/usr INSTALL_MOD_STRIP=1 DEPMOD=true modules_install
    rm -f $out/usr/lib/modules/$release/build
    depmod -b $out $release
    # A module left as it was built would be stripped again at the end
    # of this build (system-package.sh), after it was signed, and the
    # kernel would refuse it.  What is compressed is left alone there.
    if find $out/usr/lib/modules/$release -name '*.ko' | grep .; then
        echo "linux.sh: the modules above are not compressed" >&2
        exit 1
    fi

    # The modules of a board's extension go beside /usr, for the package
    # the extension takes them from (boot.nix: apple-intel-modules).
    # After depmod: /usr's index names them too, so once the extension
    # is laid over /usr they are found, and no index is made on the
    # machine.  Without the extension, loading one says that its file is
    # not there.
    modules=usr/lib/modules/$release
    for module in $apple_intel_modules; do
        file=$(cd $out && find $modules/kernel -name "$module.ko.zst")
        if [ ! -f "$out/$file" ]; then
            echo "linux.sh: there is not one module $module: '$file'" >&2
            exit 1
        fi
        install -d "$out/apple-intel/$(dirname "$file")"
        mv "$out/$file" "$out/apple-intel/$file"
    done
    # What stays in /usr is to work without the extension
    while IFS=: read -r module needs; do
        [ -e "$out/$modules/$module" ] || continue
        for needed in $needs; do
            if [ ! -e "$out/$modules/$needed" ]; then
                echo "linux.sh: $module stays in /usr, and needs $needed, which does not" >&2
                exit 1
            fi
        done
    done < $out/$modules/modules.dep
fi

if [ -n "$device_trees" ]; then
    # Every vendor's device trees are built and one directory kept: asked
    # for the one directory, make finds nothing to do.
    kernel_make dtbs
    install -d $out/usr/lib/modules/$release/dtb/$device_trees
    install -m 644 arch/$kernel_arch/boot/dts/$device_trees/*.dtb $out/usr/lib/modules/$release/dtb/$device_trees/
fi

# built with the kernel, for making the initramfs it unpacks
# (images/image.sh)
install -D -m 755 usr/gen_init_cpio $out/usr/bin/gen_init_cpio
