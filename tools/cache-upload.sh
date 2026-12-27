#!/usr/bin/env bash
# Uploads the packages of bunix this builder has built to bunix's Nix cache
# (bunix-cache.bunasys.com), so that the next machine to build the same
# downloads it instead.  Run on the builder: cache-upload.timer does,
# every ten minutes (docs/cache.md).
#
#   tools/cache-upload.sh
#
# The paths go up unsigned, and no machine takes them until
# tools/cache-sign.sh has signed them: a builder never has the cache's
# key.  ~/cache-uploads lists what went up, for that.  A path it lists
# is not uploaded again.
#
#   BUNIX_CACHE  the cache; default the real one, with the R2 key pair of
#                the profile bunix-cache in ~/.aws/credentials
#
# Needs: nix (with S3 in it).
set -euo pipefail

cache=${BUNIX_CACHE:-"s3://bunix-cache?endpoint=https://db80ec22fc16e117c1371b76a521b198.r2.cloudflarestorage.com&region=auto&profile=bunix-cache&compression=zstd"}
uploads=$HOME/cache-uploads
export PATH=/nix/var/nix/profiles/default/bin:$PATH
export NIX_CONFIG="extra-experimental-features = nix-command"
export LC_ALL=C # one order for sort and comm

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Nix remembers for days what the cache has.  Each run asks anew, so that
# what was deleted there is uploaded again.
export XDG_CACHE_HOME=$work/nix-cache

# What this machine built, and did not download: "ultimate" is Nix's word
# for it.
nix path-info --all --sigs > "$work/store"
awk '{ print $1 }' "$work/store" | sort > "$work/here"
awk '/[[:space:]]ultimate([[:space:]]|$)/ { print $1 }' "$work/store" | sort > "$work/built"

# What the garbage collector took since is off the list: it cannot be
# compared with the cache any more, which is what signing asks for.
touch "$uploads"
sort -u "$uploads" | comm -12 - "$work/here" > "$work/uploaded"
replace_list() {
    mv "$1" "$uploads.new"
    mv "$uploads.new" "$uploads"
}

# Of what was built, only bunix's packages: the cache is public, and the
# store may have a person's other projects.  All of bunix is built from
# its seed (nix/bootstrap/seed.nix), and nothing else is.
grep -E '^/nix/store/[a-z0-9]+-bunix-seed-[a-z0-9_]+$' "$work/here" > "$work/seeds" || {
    echo "cache-upload.sh: no bunix was built here yet: its seed is not in the store"
    exit 0
}
xargs nix-store --query --referrers-closure < "$work/seeds" | sed -n '/\.drv$/p' > "$work/builds"
xargs nix-store --query --outputs < "$work/builds" | sort -u > "$work/bunix"

# Not the images (bunix-system, bunix-disk, bunix-update-...): they are
# large, of use to no other build, and have the files of the working tree
# they were tested from, committed or not.
comm -12 "$work/built" "$work/bunix" | comm -23 - "$work/uploaded" |
    sed '/^\/nix\/store\/[a-z0-9]*-bunix-/d' > "$work/new"
if [ ! -s "$work/new" ]; then
    replace_list "$work/uploaded"
    echo "cache-upload.sh: nothing new to upload"
    exit 0
fi

# Everything a path needs goes up with it, and has to be signed with it: a
# machine refuses a path if one it needs is not.
nix copy --to "$cache" --stdin < "$work/new"
nix path-info --recursive --stdin < "$work/new" > "$work/needed"
sort -u "$work/uploaded" "$work/needed" > "$work/list"
replace_list "$work/list"
echo "cache-upload.sh: uploaded $(grep -c . "$work/new") paths, for tools/cache-sign.sh to sign"
