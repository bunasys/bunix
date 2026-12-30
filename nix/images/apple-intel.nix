# The apple-intel extension: what a Mac with an Intel processor needs over
# any other PC (docs/boards.md, "The Intel Macs"): mbpfan, which has the
# fans follow the processor's temperature, and the driver of its Wi-Fi.
# x86_64 only.
#
#   nix-build /bunix/nix/images/apple-intel.nix -A image
#
#   signature, version
#           as images/extension.nix takes them
{ system ? builtins.currentSystem, signature ? null, version ? import ../release.nix }:

assert system == "x86_64-linux";

let
  base = import ../base.nix { inherit system; };
  boot = import ../boot.nix { inherit system; };
  extension = import ./extension.nix { inherit system signature version; };
in
extension {
  name = "apple-intel";
  contents = [ base.mbpfan boot.apple-intel-modules ];
}
