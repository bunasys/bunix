# The gcc extension: what bunix itself is built with.  gcc and binutils,
# and the build tools of every bunix package that the system does not have
# already (make, patch, xz, m4, bison, Python): together with the system,
# tools.nix's buildEnvironment, the one each package is built in.
#
#   nix-build /bunix/nix/images/gcc.nix -A image
#
# The way to building a bunix release on a bunix machine: glibc builds
# only with gcc, which the llvm extension does not have.  Nix is not here:
# it comes from `bunix tools add nix` (#45).
#
# What is kept of what every extension is stripped of: the C++ library's
# headers, and its static libraries, with which a C++ program is linked
# static (the seed's gcc is: tools/seed.sh).  libatomic's are among them:
# gcc 16 links every C++ program with -latomic_asneeded.  gcc's own headers and
# libgcc.a are under lib/gcc/, which no extension is stripped of.  The C
# library's headers and static libraries are the system's (an image is of
# whole packages, images/system.nix).
#
# binutils, make and patch are in the llvm extension too: either works
# without the other, and with both on, the two copies are the same files.
#
# Not cc and c++: they are the llvm extension's, clang's.  With both on,
# which one a name ran would depend on the order sysext lays them in.  Here
# gcc is gcc and g++; a build that asks for cc alone is told CC=gcc.  A
# bunix package's build never sees these: it has its own /usr.
#
#   signature, version
#           as images/extension.nix takes them
{ system ? builtins.currentSystem, signature ? null, version ? import ../release.nix }:

let
  toolchain = import ../toolchain.nix { inherit system; };
  tools = import ../tools.nix { inherit system; };
  architecture = import ../architecture.nix system;
  extension = import ./extension.nix { inherit system signature version; };
  libraries = "lib/${architecture.triplet}";
in
extension {
  name = "gcc";
  contents = [
    toolchain.gcc
    tools.make tools.patch tools.xz tools.m4 tools.bison tools.python
  ];
  keep = [
    "include/c++"
    "${libraries}/libstdc++.a" "${libraries}/libsupc++.a"
    "${libraries}/libstdc++exp.a" "${libraries}/libstdc++fs.a"
    "${libraries}/libatomic.a" "${libraries}/libatomic_asneeded.a"
  ];
  without = [ "bin/cc" "bin/c++" ];
}
