# bunix (Buna Linux)

An FHS Linux system built from source by [Nix](https://nixos.org/nix), for
arm64 (Apple Silicon Macs) and x86-64.  Its file system follows the UAPI
group's [Linux File System Hierarchy](https://uapi-group.org/specifications/specs/linux_file_system_hierarchy/),
including the multiarch library directory (`/usr/lib/aarch64-linux-gnu`,
`/usr/lib/x86_64-linux-gnu`).

A bunix system does not run from a Nix store: it has no `/nix`, its
programs are in `/usr`, and they find their loader and libraries at the
usual paths.  Nix is what builds it.  Each package is built in a sandbox
that has only the packages it declares, from sources pinned by checksum
(`nix/sources.json`), with a toolchain bootstrapped here.  (Up to
0.4.0, bunix was built by BuildStream, for x86-64 alone; that build is in
git at `v0.4.0`.)

## Using a release

Releases are on this repository's [releases page](https://github.com/bunasys/bunix/releases).

What can be installed today:

- **On an Apple Silicon Mac**, bunix is installed from a system started
  over USB from another Mac (`tools/boot-mac.sh`, then `bunix-install`:
  `docs/nix-usr-system.md`, "On a Mac").  Since 0.4.1 a release has the
  files of an update, for both architectures, and no image to install
  from yet.
- **On an x86-64 PC**, from the live image of a release
  (`bunix-x86-64-live.img`, since 0.5.1), written to a USB stick:
  `sudo dd if=bunix-x86-64-live.img of=/dev/<the stick> bs=4M`, then
  start the PC from it and run what its console says
  (`bunix-install /run/bunix/medium/install`).  It installs next to
  Windows, or in place of an earlier bunix, 0.4.0's included.  Since
  0.5.2 the stick and what it installs start with Secure Boot on,
  through shim, as 0.4.0's did: a PC that does not know bunix's key yet
  shows MokManager at the first start, where `bunix.cer` (on the stick,
  and beside shim on the ESP) is enrolled once.  Some PCs (Microsoft's
  "Secured-core") come with the certificate shim is signed by, Microsoft's
  third-party UEFI CA, turned off: it is turned on in the firmware's
  settings, or Secure Boot off.  0.5.1's stick and installs need Secure
  Boot off.  A system installed from 0.4.0's live
  image stays on 0.4.0: it does not find the later releases
  (`docs/release.md`).

A system that Nix built updates itself from the latest release:

```
bunix update
systemctl reboot
```

The new version goes beside the running one, and the system goes back by
itself from a version that does not start.  Every file is checked against
a signed list, and `/usr` against its signed hash (`docs/updates.md`).

What a machine does not need to run is in system extensions, each
downloaded and laid over `/usr` when it is turned on:

```
bunix ext                    # the extensions, and which are on
bunix ext enable devtools    # git, gdb, strace, file, bsdtar and unzip, Node.js
bunix ext enable llvm        # clang and lld, make, cmake, meson, ninja
bunix ext enable gcc         # gcc, binutils, make, bison, Python: what bunix is built with
```

Other programs are built on the machine, by the llvm extension, from
recipes it brings, and installed in `/usr/local`, which is on the root
partition:

```
bunix install                # the packages there are recipes for
bunix install htop
```

Homebrew and Nix come from their makers, each installed and removed
with a command (`docs/tools.md`):

```
bunix tools                  # the tools, and which are installed
bunix tools add homebrew     # in /opt/homebrew, for you (turns devtools on, for git)
bunix tools add nix          # the latest Nix, in /nix, with flakes and cache.nixos.org
bunix tools remove nix
```

`bunix`, the llvm extension and `/usr/local` are in systems after 0.4.1.
A 0.4.1 updates by `systemd-sysupdate update`, and has the devtools
extension by a file in `/etc` (`docs/nix-usr-system.md`).

## Building

Builds run on Linux: for arm64 in a virtual machine on an Apple Silicon
Mac (`tools/nix-builder/lima.yaml` sets it up, with the repository at
`/bunix`), for x86-64 on a PC with bunix, set up with `bunix tools add nix
--builder` (`docs/tools.md`).  In the Mac's builder (on the
PC, with the checkout's path in place of `/bunix`):

```
nix-build /bunix/nix/base.nix -A util-linux      # one package
nix-build /bunix/nix/images/system.nix           # the system, as an image for memory and for a /usr slot
nix-build /bunix/nix/images/disk.nix             # a disk with bunix installed
nix-build /bunix/nix/images/oci.nix -A base      # the system as an OCI image, for docker load
nix-build /bunix/nix/images/oci.nix -A dev       # and with devtools, gcc and llvm over it
```

```
nix/
  bootstrap/       the store's own start: a seed, and two stages built with it
  toolchain.nix    glibc, binutils, gcc
  tools.nix        what a build runs
  base.nix         the system's packages
  boot.nix         the kernel; for Apple Silicon Macs their boot loader and U-Boot
  packages.nix     what a person installs on their machine: recipes
  images/          what is made of packages: the system, the initrd, the kernel
                   image, a disk, an update's files, the extensions, OCI images
```

## Testing

In virtual machines, started from an Apple Silicon Mac; with
`BUNIX_ARCHITECTURE=x86_64` in front, the same for x86-64, built and
started on the x86-64 builder (`tools/test-machine.sh`):

```
tools/boot-vm.sh [disk] [check]     boot the system, from memory or from a disk
tools/install-test.sh               install it on two disks, and start them
tools/update-test.sh                update it, refuse what is not signed, go back from a bad update
tools/release-test.sh <directory> <version before>
                                    update to a release before it is uploaded
tools/secure-boot-test.sh           x86-64 with Secure Boot on: start, refuse a changed kernel image, and the live stick through shim, which installs a disk that starts so too
tools/desktop-test.sh               merge the desktop extension, bring up the login screen, log in to DMS, and play a sound
```

## Documents

- `docs/nix-usr-system.md`: the design, what works, and what does not yet.
- `docs/install.md`: what `bunix-install` does to a disk, next to
  Windows or macOS, or on a disk of its own.
- `docs/release.md`: making a release.
- `docs/updates.md`: how a running system is updated and extended.
- `docs/tools.md`: Homebrew and Nix, installed with `bunix tools`.
- `docs/dependencies.md`: the daily check of every source for new
  releases and known vulnerabilities, and the security and Tuesday
  maintenance pull requests it opens.

Hudhud, the browser that was built here, has its own repository,
[bunasys/hudhud](https://github.com/bunasys/hudhud): it is built with
bunix's toolchain and packages, at a bunix commit it pins, and is not
part of a bunix system or its extensions.

## Keys

Three keys, one per job, so that a leak of one does not give away the
others.  None is in the repository, and no build reads one: a hash is
signed outside the build, which is given the signature
(`docs/release.md`).

| Key | Signs | Trusted by |
| --- | --- | --- |
| image key (`keys/verity.crt`) | the hash of `/usr`, and of each extension (`tools/sign.sh`) | the kernel, which has the certificate built in |
| release key (OpenPGP) | the list of a release's files (`tools/sign-list.sh`) | sysupdate: `import-pubring.pgp` in the system |
| Secure Boot key (`keys/secureboot.crt`) | x86-64's kernel images, the live stick's, and systemd-boot, which shim starts (`tools/sign-kernel-image.sh`) | PCs that enrolled it with shim (MokManager, `bunix.cer`): 0.4.0's, and installs of 0.5.2 and later |
