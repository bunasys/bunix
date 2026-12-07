# bunix as OCI images, for Docker, Podman and the like:
#
#   base   bunix: the system, as a container's root
#   dev    bunix-dev: the same, with the devtools, gcc and llvm extensions
#          laid over it, one layer each, as sysext lays them over /usr
#
#   nix-build /bunix/nix/images/oci.nix -A base
#   docker load -i result/bunix-0.5.5.arm64.oci.tar
#   docker run --rm -it bunix:0.5.5
#
# Each result is one file, an OCI image layout as a tar file, which
# `docker load`, `podman load` and `container image load` take.
#
#   signing, version
#           as images/system.nix takes them.  The extensions' layers are
#           the same whoever signs: their parts are (images/extension.nix).
{ system ? builtins.currentSystem, signing ? "development", version ? import ../release.nix }:

let
  base = import ../base.nix { inherit system; };
  tools = import ../tools.nix { inherit system; };
  stagedBuild = import ../stage.nix { inherit system; };
  architecture = import ../architecture.nix system;
  systemImage = import ./system.nix { inherit system signing version; };

  # The extension's file system, as images/extension.nix makes it: in its
  # parts, before it is signed.  A container has no use for the signature,
  # nor for the hashes beside it.
  extensionFileSystem = name:
    let extension = import (./. + "/${name}.nix") { inherit system version; };
    in "${extension.parts}/root.raw";

  image = { name, extensions }: stagedBuild {
    name = "${name}-oci-${version}";
    run = ./oci.sh;
    # libarchive: bsdtar, which writes the system's archive out as a tar
    # file without unpacking it.  erofs-utils: fsck.erofs, which unpacks
    # an extension's file system.  GNU tar: the tar files that are made
    # the same at every build, and what takes paths out of one.
    buildDepends = [
      base.libarchive base.erofs-utils
      tools.bash tools.coreutils tools.tar tools.gzip tools.findutils tools.grep
    ];
    env = {
      image_name = name;
      inherit version;
      architecture = architecture.ociArchitecture;
      system_archive = "${systemImage}/initramfs.cpio.gz";
      extension_file_systems = map extensionFileSystem extensions;
    };
  };
in
{
  base = image { name = "bunix"; extensions = []; };
  dev = image { name = "bunix-dev"; extensions = [ "devtools" "gcc" "llvm" ]; };
}
