# The bunix release being built, as a string: the one line of
# nix/release-version.  tools/publish.sh reads it too, so one place says it.
#
# It is what a system says its version is (IMAGE_VERSION), the version in
# the labels of its /usr partitions and in the names of its update files:
# what an update is compared by (images/system.nix).  An extension built
# for one release is refused by every other, because its programs must
# run on that system's own C library.
let
  line = builtins.readFile ./release-version;
  found = builtins.match "([0-9]+(\\.[0-9]+)*)\n?" line;
in
if found == null
then throw "nix/release.nix: nix/release-version is not one version of digits and dots"
else builtins.head found
