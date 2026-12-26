#!/bin/sh
# Builds bunix on this machine, with its own Nix: a disk with the system on
# it, and each extension, as a test build (development signature).  For a
# bunix machine set up with `bunix tools add nix --builder` (docs/tools.md,
# "Building bunix with it"); in a clone of bunasys/bunix:
#
#   tools/build.sh                  the disk and every extension
#   tools/build.sh desktop gcc      only these extensions
#
# What the cache has signed is downloaded; the rest is built here, from
# the seed up the first time: hours, and about 100 GB in /nix.  Each
# result is printed as it is built, a store path:
#
#   <path>/disk.raw                 the disk (tools/boot-vm.sh starts one)
#   <path>/<name>_<version>.raw     an extension's image
set -eu

source=$(cd "$(dirname "$0")/.." && pwd)
images=$source/nix/images

# Every build's /bin/sh is the seed's bash (bunix-builder.conf), and
# nothing else makes it: built first, and kept from the garbage collector
# by a link in ~/.cache/bunix.  A build that cannot find it has no /bin/sh
# at all, and fails hours in.
mkdir -p "$HOME/.cache/bunix"
seed_sh=$(nix-build --out-link "$HOME/.cache/bunix/seed-sh" "$source/nix/bootstrap/sh.nix")
sandbox_paths=$(nix config show sandbox-paths)
build_dir=$(nix config show build-dir)
reads_builder_conf=yes
[ "$sandbox_paths" = "/bin/sh=$seed_sh?" ] || reads_builder_conf=no
[ "$build_dir" = /nix/var/nix/builds ] || reads_builder_conf=no
if [ $reads_builder_conf = no ]; then
    echo "build.sh: Nix is not set up to build bunix:" >&2
    echo "  sandbox-paths = $sandbox_paths  (wanted: /bin/sh=$seed_sh?)" >&2
    echo "  build-dir = $build_dir  (wanted: /nix/var/nix/builds)" >&2
    echo "Set it up with:  bunix tools add nix --builder" >&2
    exit 1
fi

# An extension's file gives its parts and its image: the image is what
# a machine takes.
build_extension() {
    if [ ! -e "$images/$1.nix" ]; then
        echo "build.sh: there is no extension named $1 in $images" >&2
        exit 1
    fi
    echo "== $1" >&2
    nix-build --no-out-link "$images/$1.nix" -A image
}

if [ $# -gt 0 ]; then
    for extension in "$@"; do
        build_extension "$extension"
    done
    exit 0
fi

echo "== the disk" >&2
nix-build --no-out-link "$images/disk.nix"
# The extensions a release publishes (tools/publish.sh)
extensions="devtools llvm gcc desktop"
[ "$(uname -m)" != x86_64 ] || extensions="$extensions apple-intel"
for extension in $extensions; do
    build_extension "$extension"
done
