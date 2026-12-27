#!/usr/bin/env bash
# Signs what a builder has uploaded to bunix's Nix cache
# (bunix-cache.bunasys.com).  A builder uploads unsigned, as it never has
# the cache's key, and no machine takes a path until it is signed.
#
#   tools/cache-sign.sh <builder, for ssh>
#
# Run where 1Password's `op` is, signed in.  The builder's ~/cache-uploads
# lists what it uploaded.  A path is signed only if all a signature covers
# (its contents, their size, the paths it needs) is in the cache as it is
# in the builder's own store: whoever else can write to the cache does not
# get their files signed.  One that differs is named and left out, and the
# script fails.
#
#   BUNIX_BUILDER_STORE  the builder's store, if it is not in /nix there
#   BUNIX_CACHE          the cache, for reading and writing; default the
#                        real one, with the R2 key pair of the profile
#                        bunix-cache in ~/.aws/credentials
#   BUNIX_CACHE_KEY      a file with the key, in place of 1Password's: for
#                        trying this on a cache of one's own
#
# Needs: nix (with S3 in it), jq, ssh, op.
set -euo pipefail

if [ $# != 1 ]; then
    echo "usage: tools/cache-sign.sh <builder, for ssh>" >&2
    exit 2
fi
builder=$1
builder_store=${BUNIX_BUILDER_STORE:-auto}
# (as in tools/cache-upload.sh, but for how what is uploaded is compressed)
cache=${BUNIX_CACHE:-"s3://bunix-cache?endpoint=https://db80ec22fc16e117c1371b76a521b198.r2.cloudflarestorage.com&region=auto&profile=bunix-cache"}
export NIX_CONFIG="extra-experimental-features = nix-command"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Nix remembers for days what a cache said of a path.  Each run asks anew,
# and then signs what it was told here, not what the cache says later.
export XDG_CACHE_HOME=$work/nix-cache

echo "Asking $builder what it uploaded..."
# (sh -s: the builder's login shell may be fish)
ssh "$builder" sh -s > "$work/built.json" <<REMOTE
export PATH=/nix/var/nix/profiles/default/bin:\$PATH
export NIX_CONFIG="extra-experimental-features = nix-command"
nix path-info --store $builder_store --json --json-format 1 --stdin < ~/cache-uploads
REMOTE

# The builder is not trusted with this machine: Nix would take a name like
# github:someone/something for a program to run here.
jq -r 'keys[]' "$work/built.json" > "$work/paths"
store_path='/nix/store/[a-z0-9]{32}-[A-Za-z0-9+._?=-]+'
if grep -v -x -E "$store_path" "$work/paths" >&2; then
    echo "cache-sign.sh: $builder names the above, which are no store paths; nothing is signed" >&2
    exit 1
fi

echo "Asking the cache what it has of that..."
nix path-info --store "$cache" --json --json-format 1 --stdin < "$work/paths" > "$work/cached.json"

# One line a path: what is to be done with it, and the path.  One with a
# signature already is signed again, which changes nothing if it was good:
# whether it was is not looked at.
jq -r --slurpfile cached "$work/cached.json" '
    def what_a_signature_covers: {narHash, narSize, references: (.references | sort)};
    to_entries[]
    | .key as $path | .value as $built | $cached[0][$path] as $in_cache
    | if $built == null then "gone"
      elif $in_cache == null then "missing"
      elif ($built | what_a_signature_covers) != ($in_cache | what_a_signature_covers) then "different"
      else "sign" end
    | "\(.) \($path)"
' "$work/built.json" > "$work/verdicts"

# (What needs a path that is left out can be signed all the same: a
# machine that fetches it refuses the one that is not signed.)
some_left_out=no
if grep -v '^sign ' "$work/verdicts" >&2; then
    some_left_out=yes
    echo "cache-sign.sh: NOT signed, the paths above (docs/cache.md, \"What is not signed\"):" >&2
    echo "  different: the cache has it, but not as $builder built it" >&2
    echo "  missing: the cache does not have it.  gone: $builder does not" >&2
fi
sed -n 's/^sign //p' "$work/verdicts" > "$work/to-sign"
count=$(grep -c . "$work/to-sign" || true)

if [ "$count" -gt 0 ]; then
    echo "Signing $count paths..."
    # The key goes from 1Password to nix through a pipe, and is in no file
    read_key() {
        if [ -n "${BUNIX_CACHE_KEY:-}" ]; then
            cat "$BUNIX_CACHE_KEY"
        else
            op document get "bunix cache signing key" --vault Buna
        fi
    }
    nix store sign --store "$cache" --key-file <(read_key) --stdin < "$work/to-sign"
    echo "Signed $count paths."
fi
if [ $some_left_out = yes ]; then
    exit 1
fi
