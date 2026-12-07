# The seed: the one thing in the store that was not built in it.  A static
# toolchain (gcc, binutils, glibc, bash and the usual tools) for one
# architecture, built outside Nix: cross-compiled on an x86_64 bunix
# machine by tools/seed.sh.
# Stage 1 is built with it; nothing of the system depends on it.  Its bash
# is still /bin/sh in a build of the bootstrap (sh.nix).
#
#   import ./bootstrap/seed.nix { system = "aarch64-linux"; }
#
# Evaluates to the store path of the unpacked tarball.  The sha256 is of the
# unpacked tree, so it pins every file of the seed: what is downloaded
# needs no signature.  The store path comes from the name and the sha256,
# not the url: the url can change and nothing is rebuilt.
#
# Each is published in bunix's cache bucket, beside a README that says
# where its sources are and which commit's tools/seed.sh built it
# (nix/bootstrap/seed-README.md, as uploaded).
#
# This is the only download made while evaluating, by Nix itself: before the
# seed there is no program in the store that could unpack a tarball.  Every
# other source is a fixed-output derivation.
{ system }:

let
  # One seed for each architecture bunix builds on.
  seeds = {
    aarch64-linux = {
      name = "bunix-seed-aarch64";
      url = "https://bunix-cache.bunasys.com/seeds/bunix-seed-aarch64.tar.xz";
      sha256 = "1glm6rh0xbf431damk1qb0gqapa3azgi1xgnqwqw00mmszhfq75s";
    };
    x86_64-linux = {
      name = "bunix-seed-x86_64";
      url = "https://bunix-cache.bunasys.com/seeds/bunix-seed-x86_64.tar.xz";
      sha256 = "1jik92g40w37lcscmqcphdqw72z4cz1hfmy5hld5v26kqlhvlyl1";
    };
  };
in
if builtins.hasAttr system seeds
then builtins.fetchTarball seeds.${system}
else throw "there is no seed for ${system}: nix/seed.nix lists the ones that exist"
