#!/bin/bash
# Puts together one release's files, of every architecture, signed and
# ready to upload (docs/release.md):
#
#   tools/publish.sh out/updates            # -> out/updates/<release>/
#
# <release> is the version in nix/release-version.  What is built is
# the last commit, not what is in the working tree beside it: each
# builder is sent the commit's files, so both architectures are of the
# same source, and the commit is what docs/release.md tags.  The
# directory, if not given from /, is the repository's.  For each architecture
# (<arch>: arm64, x86-64) the directory holds
#
#   bunix_<release>.usr-<arch>*.<id>.raw  the three partitions of a /usr
#                                         slot (nix/images/update.nix)
#   bunix_<release>.<arch>.efi            the kernel image that starts it;
#                                         x86-64's signed for Secure Boot
#   devtools_<release>.<arch>.raw         the devtools extension
#                                         (nix/images/devtools.nix)
#   llvm_<release>.<arch>.raw             the llvm extension
#                                         (nix/images/llvm.nix)
#   gcc_<release>.<arch>.raw              the gcc extension
#                                         (nix/images/gcc.nix)
#   desktop_<release>.<arch>.raw          the desktop extension
#                                         (nix/images/desktop.nix)
#
# and for x86-64 alone
#
#   apple-intel_<release>.x86-64.raw      the board extension of Intel Macs
#                                         (nix/images/apple-intel.nix)
#   bunix-x86-64-live.img                 the live image, written to a USB
#                                         stick to install from
#                                         (nix/images/live.nix): this
#                                         release's system and files, as
#                                         signed here
#
# and, once, for all of them:
#
#   SHA256SUMS      their hashes, and a BEST-BEFORE-<date> entry: a
#                   machine refuses the list after that day, so that a
#                   mirror cannot keep machines on it forever
#   SHA256SUMS.gpg  the list's signature, by the release key
#
# Three keys sign, and none is in a file: 1Password asks for the image
# key once an image (the system and each of $extensions below, for each
# architecture; tools/sign.sh), for the Secure Boot key three times (on
# x86_64: systemd-boot, which shim starts, the kernel image, and the live
# stick's; tools/sign-kernel-image.sh), and for the release key once
# (tools/sign-list.sh).
#
# What a signature here vouches for is what the builders made of the
# commit: a builder says what the hash of its image is.  The x86_64 one
# takes from bunix's cache what is signed there, and builds the rest.  Each
# hash is shown before it is signed, and of what a builder sends back only
# its own architecture's files are taken.
#
# Nothing is uploaded here.  tools/release-test.sh tries the directory in
# a virtual machine first.  A run that fails leaves no <release>.
#
#   BUNIX_ARCHITECTURES  what to build for; default "aarch64 x86_64"
#   BUNIX_X86_BUILDER    where x86_64 is built, for ssh; default
#                        reenas-bunix.local.  A bunix machine set up with
#                        `bunix tools add nix --builder` (docs/tools.md)
#   BUNIX_AARCH64_BUILDER
#                        the Mac that has the builder of
#                        tools/nix-builder/lima.yaml, where aarch64 is
#                        built, for ssh; default: this Mac.  For a run
#                        on another Mac than the builder's: the one
#                        whose person is at it, for the password manager.
#   BUNIX_AARCH64_MACHINE
#                        in place of a Mac's builder: an aarch64 Linux
#                        machine that builds with its own Nix, for ssh
#   BUNIX_MANIFEST_DAYS  for how long the list is good; default 30
#   BUNIX_SIGNED_BY      `development`: test systems' files, whose images
#                        the builds sign with the development key
#                        (nix/development-key/README), and a list signed
#                        with the key in BUNIX_RELEASE_KEY_FILE.  To try
#                        this script and tools/release-test.sh without
#                        the real keys; the directory says -development
#                        in its name, and is never to be uploaded.
#
# Needs: git, limactl with the builder running (here, or on
# BUNIX_AARCH64_BUILDER; not with BUNIX_AARCH64_MACHINE), ssh to the
# x86_64 builder, and what tools/sign.sh, tools/sign-kernel-image.sh and
# tools/sign-list.sh need.
set -euo pipefail
cd "$(dirname "$0")/.."

out=${1:?usage: tools/publish.sh <output directory>}
architectures=${BUNIX_ARCHITECTURES:-aarch64 x86_64}
x86_builder=${BUNIX_X86_BUILDER:-reenas-bunix.local}
aarch64_builders_mac=${BUNIX_AARCH64_BUILDER:-}
aarch64_machine=${BUNIX_AARCH64_MACHINE:-}
days=${BUNIX_MANIFEST_DAYS:-30}
signed_by=${BUNIX_SIGNED_BY:-release}

die() {
    echo "publish.sh: $*" >&2
    exit 1
}

# What would stop this run is found now, not after the builds.
if [ -n "$aarch64_builders_mac" ] && [ -n "$aarch64_machine" ]; then
    die "aarch64 is built in one place: set BUNIX_AARCH64_BUILDER or BUNIX_AARCH64_MACHINE, not both"
fi
command -v sq > /dev/null || die "no sq to sign the list with (brew install sequoia-sq)"
case $signed_by in
    release)
        # A key from a file is for a trial; left in the environment, it
        # would sign a release in place of bunix's.
        if [ -n "${BUNIX_RELEASE_KEY_FILE:-}${BUNIX_TRANSITION_RELEASE_KEY_FILE:-}${BUNIX_VERITY_KEY_FILE:-}${BUNIX_SECURE_BOOT_KEY_FILE:-}" ]; then
            die "a release takes its keys from the password manager: unset BUNIX_RELEASE_KEY_FILE, BUNIX_TRANSITION_RELEASE_KEY_FILE, BUNIX_VERITY_KEY_FILE and BUNIX_SECURE_BOOT_KEY_FILE"
        fi
        # and its certificates from the repository
        if [ -n "${BUNIX_VERITY_CERTIFICATE:-}${BUNIX_SECURE_BOOT_CERTIFICATE:-}" ]; then
            die "a release's signatures are checked against bunix's certificates: unset BUNIX_VERITY_CERTIFICATE and BUNIX_SECURE_BOOT_CERTIFICATE"
        fi
        case " $architectures " in
            *" x86_64 "*)
                command -v osslsigncode > /dev/null \
                    || die "no osslsigncode to sign the x86_64 kernel image with (brew install osslsigncode)"
                [ -r keys/secureboot.crt ] \
                    || die "no keys/secureboot.crt: the certificate of the key the x86_64 kernel image is signed with" ;;
        esac ;;
    development)
        [ -r "${BUNIX_RELEASE_KEY_FILE:-}" ] \
            || die "BUNIX_SIGNED_BY=development needs a key for the list in BUNIX_RELEASE_KEY_FILE (from /, or from the repository)" ;;
    *) die "BUNIX_SIGNED_BY is development, or not set" ;;
esac

version=$(git show HEAD:nix/release-version)
commit=$(git rev-parse HEAD)
release=$out/$version
if [ $signed_by = development ]; then
    release=$release-development
fi
[ ! -e "$release" ] || die "$release is there already; move it away first"

# The tests build the working tree, and this the commit: what differs
# between the two was tested and is not released, or the other way round.
not_committed=$(git status --porcelain --untracked-files=no)
if [ -n "$not_committed" ]; then
    echo "publish.sh: changed since the commit, and NOT in this release:"
    echo "$not_committed"
fi

# The files are gathered beside where they are to be, and the directory
# gets its name once all of it is there and checked.
unfinished=$release.unfinished
# what is signed for Secure Boot here, kept beside them while it runs:
# the builds are handed each, and the kernel image's copy goes into the
# release
signed_here=$release.signed-here
rm -rf "$unfinished" "$signed_here"
mkdir -p "$unfinished" "$signed_here"
trap 'rm -rf "$unfinished" "$signed_here"' EXIT

# in_builder <architecture> <shell commands>: runs them where that
# architecture is built, in the home directory there (where ssh starts).
# The commands are to have no single quote in them: what goes to ssh
# goes inside a pair of them.
#
# A builder's own shell may not be bash, and what ssh runs there does not
# have Nix in its PATH.
nix_in_path='export PATH=/nix/var/nix/profiles/default/bin:$PATH'
in_builder() {
    case $1 in
        aarch64)
            if [ -n "$aarch64_machine" ]; then
                ssh "$aarch64_machine" "bash -c '$nix_in_path && $2'"
            elif [ -z "$aarch64_builders_mac" ]; then
                limactl shell bunix-builder bash -c "cd && $2"
            else
                ssh "$aarch64_builders_mac" "limactl shell bunix-builder bash -c 'cd && $2'"
            fi ;;
        x86_64) ssh "$x86_builder" "bash -c '$nix_in_path && $2'" ;;
        *) die "nothing builds for $1" ;;
    esac
}
# build <architecture> <nix-build's arguments>: prints where the builder
# has what was built, and nothing else, on its standard output.
#
# Called inside $(...), where bash leaves set -e off: a build that fails
# returns so, or it would print an empty store path, and what is sent
# back would be whatever that names (a trial run sent the x86_64
# builder's whole store).  (Not inherit_errexit: a Mac's bash is 3.2.)
build() {
    built_for=$1
    shift
    store_path=$(in_builder "$built_for" "nix-build $* --no-out-link") || return 1
    [ -n "$store_path" ] || return 1
    echo "$store_path"
}
# leave_signature <architecture> <root hash> <file at the builder>: signs
# the hash here, where the password manager is, and leaves the signature
# with the builder, for its build to take.
leave_signature() {
    echo "  $2"
    tools/sign.sh "$2" | in_builder "$1" "cat > $3"
}
# sign_for_secure_boot <a file at the x86_64 builder> <the signed one, to
# leave there>: brings it here, where the password manager is, signs it
# with the Secure Boot key, and leaves it with the builder, for its builds
# to take (they take it only if it is theirs: images/check-release-signed.sh).
# A copy stays in $signed_here.
sign_for_secure_boot() {
    local signed_name=${2##*/}
    in_builder x86_64 "cat $1" > "$signed_here/$signed_name.unsigned"
    tools/sign-kernel-image.sh "$signed_here/$signed_name.unsigned" "$signed_here/$signed_name"
    in_builder x86_64 "cat > $2" < "$signed_here/$signed_name"
    rm "$signed_here/$signed_name.unsigned"
}

# ---- Each architecture's files -------------------------------------------------

images=bunix-release/source/nix/images
system_signature=bunix-release/system.signature
# each has nix/images/<name>.nix, and a feature of its name in the system
extensions_of_both="devtools llvm gcc desktop"
for architecture in $architectures; do
    extensions=$extensions_of_both
    if [ "$architecture" = x86_64 ]; then
        extensions="$extensions apple-intel"
    fi
    echo "$architecture: sending the source, as of commit $commit"
    git archive "$commit" | in_builder "$architecture" \
        "rm -rf bunix-release && mkdir -p bunix-release/source && tar -xf - -C bunix-release/source"

    # A test system's images are signed in their builds.  A release's
    # are built up to their hashes, the hashes signed here, and the
    # builds then given the signatures.
    # A release's x86_64 files that Secure Boot checks are signed here, where
    # the password manager is: systemd-boot, which shim starts, and the
    # kernel images.  A test system's are signed in their builds, with the
    # development key.
    signs_for_secure_boot=no
    if [ $signed_by = release ] && [ "$architecture" = x86_64 ]; then
        signs_for_secure_boot=yes
    fi

    # x86_64's /usr has systemd-boot signed for Secure Boot, which shim
    # starts (images/signed-loader.nix): signed before the system is
    # built, as it is part of what the system's hash covers
    loader_signed=
    if [ $signs_for_secure_boot = yes ]; then
        echo "$architecture: signing systemd-boot for Secure Boot"
        systemd=$(build "$architecture" bunix-release/source/nix/base.nix -A systemd)
        sign_for_secure_boot "$systemd/usr/lib/systemd/boot/efi/systemd-bootx64.efi" bunix-release/systemd-boot.efi
        loader_signed="--arg secureBootLoader ./bunix-release/systemd-boot.efi"
    fi

    system_signed=
    if [ $signed_by = release ]; then
        echo "$architecture: building the system, up to what is signed, and signing its hash"
        system=$(build "$architecture" $images/system.nix --argstr signing release $loader_signed)
        system_hash=$(in_builder "$architecture" "cat $system/usr-partition/usrhash")
        leave_signature "$architecture" "$system_hash" $system_signature
        system_signed="--arg signature ./$system_signature"
    fi

    echo "$architecture: building the files of bunix $version"
    update=$(build "$architecture" $images/update.nix $system_signed $loader_signed)
    built_directories=$update
    # A release's x86_64 kernel image signed here, where the password
    # manager is: it goes into the release (below), and onto the live
    # stick.  A test system's was signed in its build, with the
    # development key (nix/images/uki.nix).
    if [ $signs_for_secure_boot = yes ]; then
        echo "$architecture: signing the kernel image for Secure Boot"
        sign_for_secure_boot "$update/bunix_$version.x86-64.efi" bunix-release/kernel-image.efi
    fi
    for extension in $extensions; do
        extension_signed=
        if [ $signed_by = release ]; then
            echo "$architecture: the $extension extension, up to what is signed, and signing its hash"
            extension_signature=bunix-release/$extension.signature
            extension_parts=$(build "$architecture" $images/$extension.nix -A parts)
            extension_hash=$(in_builder "$architecture" "cat $extension_parts/roothash")
            leave_signature "$architecture" "$extension_hash" $extension_signature
            extension_signed="--arg signature ./$extension_signature"
        fi
        extension_image=$(build "$architecture" $images/$extension.nix -A image $extension_signed)
        built_directories="$built_directories $extension_image"
    done
    # The live image, of what was just signed: the system's and the
    # desktop's signatures, which the builder has.  x86-64's: a Mac
    # starts the system in memory otherwise (tools/boot-mac.sh).
    has_live_image=no
    if [ "$architecture" = x86_64 ]; then
        has_live_image=yes
        live_signed=
        if [ $signed_by = release ]; then
            # Its own kernel image signed for Secure Boot first; and it has
            # the release's, signed above (images/live.nix)
            live_signed="--arg signature ./$system_signature --arg desktopSignature ./bunix-release/desktop.signature $loader_signed"
            echo "$architecture: signing the live stick's kernel image for Secure Boot"
            live_kernel_image=$(build "$architecture" $images/live.nix -A liveKernelImage $live_signed)
            sign_for_secure_boot "$live_kernel_image/bunix-live_$version.efi" bunix-release/live-kernel-image.efi
            live_signed="$live_signed --arg signedKernelImage ./bunix-release/kernel-image.efi --arg signedLiveKernelImage ./bunix-release/live-kernel-image.efi"
        fi
        echo "$architecture: building the live image"
        live_image=$(build "$architecture" $images/live.nix -A image $live_signed)
        built_directories="$built_directories $live_image"
    fi
    received=$unfinished/from-$architecture
    mkdir "$received"
    for directory in $built_directories; do
        in_builder "$architecture" "cd $directory && tar -cf - *" | tar -xf - -C "$received"
    done

    # Taken of what came: this architecture's files, and files they have
    # to be: the four of the system, and one for each extension.  A
    # builder is another machine, and what it sends goes into a list that
    # the release key signs: not a file under the other architecture's
    # name, and not a link to a file of this Mac's.
    case $architecture in
        aarch64) named=arm64 ;;
        x86_64) named=x86-64 ;;
    esac
    extension_files=
    for extension in $extensions; do
        extension_files="$extension_files ${extension}_$version.$named.raw"
    done
    for file in "$received"/*; do
        is_an_extension=no
        case " $extension_files " in
            *" ${file##*/} "*) is_an_extension=yes ;;
        esac
        case $is_an_extension:${file##*/} in
            yes:*) ;;
            no:"bunix_$version.usr-$named."*.raw | no:"bunix_$version.usr-$named-verity."*.raw) ;;
            no:"bunix_$version.usr-$named-verity-sig."*.raw) ;;
            no:"bunix_$version.$named.efi") ;;
            no:"bunix-$named-live.img") [ $has_live_image = yes ] || die "the $architecture builder sent a live image, which it has none of" ;;
            *) die "the $architecture builder sent ${file##*/}, which is no file of bunix $version for $named" ;;
        esac
        is_a_file=no
        if [ -f "$file" ] && [ ! -L "$file" ]; then
            is_a_file=yes
        fi
        [ $is_a_file = yes ] || die "the $architecture builder sent ${file##*/}, which is not a file"
    done
    number_received=$(ls "$received" | wc -l)
    number_of_extensions=$(echo $extensions | wc -w)
    number_expected=$((4 + number_of_extensions))
    if [ $has_live_image = yes ]; then
        number_expected=$((number_expected + 1))
    fi
    [ "$number_received" -eq "$number_expected" ] \
        || die "the $architecture builder sent $number_received files, not $number_expected"
    # out of a store they come read-only
    chmod u+w "$received"/*

    # A release's x86_64 kernel image, signed here when it was built
    if [ $signs_for_secure_boot = yes ]; then
        cp "$signed_here/kernel-image.efi" "$received/bunix_$version.$named.efi"
    fi
    mv "$received"/* "$unfinished/"
    rmdir "$received"
done

# ---- The list of them, and its signature ---------------------------------------

# The day is an entry of the list like a file's, with the hash of no
# bytes: that is how systemd reads it.  (date -v: this runs on a Mac.)
best_before=BEST-BEFORE-$(date -u -v+"$days"d +%F)
(cd "$unfinished" && touch "$best_before" && shasum -a 256 * > SHA256SUMS && rm "$best_before")

# During a release-key rollover (docs/updates.md), keys/release-ed25519-retiring.pgp
# is kept in the repository for the transition release so that publish.sh
# automatically co-signs SHA256SUMS with the retiring key and checks both
# signatures.  Remove that file for the cutover release after it.
retiring_cert=keys/release-ed25519-retiring.pgp
if [ "$signed_by" = release ] && [ -r "$retiring_cert" ]; then
    transition_doc=${BUNIX_TRANSITION_RELEASE_KEY_DOC:-"bunix release key (ed25519, retiring)"}
    echo "publish.sh: transition release -- co-signing SHA256SUMS with '$transition_doc'"
    BUNIX_TRANSITION_RELEASE_KEY_DOC="$transition_doc" \
        tools/sign-list.sh "$unfinished/SHA256SUMS" > "$unfinished/SHA256SUMS.gpg"
else
    tools/sign-list.sh "$unfinished/SHA256SUMS" > "$unfinished/SHA256SUMS.gpg"
fi

# Signed by the key machines take, and not by another document of the
# password manager: checked with the certificate they come with.  On a
# transition release, checked against the retiring certificate as well so
# existing machines on earlier releases can update to it.
if [ $signed_by = release ]; then
    sq --home none verify --signer-file nix/images/system/usr/lib/systemd/import-pubring.pgp \
        --signature-file "$unfinished/SHA256SUMS.gpg" "$unfinished/SHA256SUMS" > /dev/null
    if [ -r "$retiring_cert" ]; then
        sq --home none verify --signer-file "$retiring_cert" \
            --signature-file "$unfinished/SHA256SUMS.gpg" "$unfinished/SHA256SUMS" > /dev/null
    fi
fi

mv "$unfinished" "$release"
ls -l "$release"
if [ $signed_by = development ]; then
    echo "publish.sh: test systems' files, signed by no key of bunix's: NOT to be uploaded"
    exit 0
fi
echo "publish.sh: bunix $version is in $release"
echo "  next: tools/release-test.sh $release <the version before>"
if [ -r "$retiring_cert" ]; then
    echo "  and from the retiring key: BUNIX_LIST_CERTIFICATE=$retiring_cert tools/release-test.sh $release <the version before>"
fi
echo "  its tag, when it is published (docs/release.md): git tag v$version $commit"
