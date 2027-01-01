# Delivering software and updates to a running bunix

How a running bunix is updated, and given, as extensions, what not
every machine needs.  How Nix builds each part is in `docs/nix-usr-system.md`
("Where this is going", "Extensions", "Who signs").

Status: steps 1 and 2 built and tested; step 3 is design.  Written
2026-11-02.

## The problem

Two needs, one mechanism:

1. **Now:** a booted bunix should be able to download the toolchain (gcc,
   binutils, headers, make, pkgconf) and compile software, without
   the toolchain living in the base image for everyone.
2. **Later:** an installed bunix should update itself: the whole system,
   safely, with a way back when an update does not boot.

Whatever delivers the toolchain is the update mechanism's first user, so it
should be the same mechanism.

## What "safe" means here

* **Authentic.** Only bytes built and signed by bunix run.  A compromised
  mirror, a man-in-the-middle, or a tampered disk must not be able to change
  what executes.
* **Atomic.** A machine is on the old version or the new one, never on a mix.
  A power cut halfway through an update leaves the old version working.
* **Recoverable.** A new version that does not boot is rolled back
  automatically.
* **Fresh and monotonic.** A mirror cannot hold a machine on an old,
  vulnerable version forever (freeze attack), or serve it an older signed
  version (rollback attack).
* **Tested as shipped.** What a machine runs is exactly what CI built and
  tested -- not a combination of package versions nobody tested together.

## Options considered

| Approach | Examples | Fit for bunix |
| --- | --- | --- |
| Per-package binary package manager | apk, pacman, dpkg/apt, rpm/dnf | Changes /usr file by file, runs maintainer scripts; every machine becomes a unique combination of versions.  Not atomic without extra layers (snapper, etc.).  Would need a second packaging of everything the build already composes into images. |
| File-level content-addressed trees | OSTree, composefs, bootc (OCI images + composefs) | Atomic, deduplicated deltas.  More machinery (a repository format, its own tooling, or a container registry); bootc assumes the OCI/podman stack. |
| Image-based, partition A/B | systemd-sysupdate, RAUC, Mender, SWUpdate, ChromeOS | Atomic and simple: a whole verified /usr image is the unit.  Full-image downloads (no deltas yet in sysupdate). |
| Image-based extensions | systemd-sysext / confext | Optional bundles (like the toolchain) as signed images overlaid on /usr; nothing is unpacked into the base. |

## Recommendation: images, the systemd way

Ship bunix the way GNOME OS is moving to:
**signed, verity-protected disk images, fetched by systemd-sysupdate**, with
optional parts as **system extensions**.  Everything is already in systemd 261,
which bunix builds; it follows the UAPI group's specifications the file system
already follows (Discoverable Partitions, Discoverable Disk Images, Boot
Loader Specification, Unified Kernel Images).

### The units of delivery

```
bunix_<v>.usr-<arch>.<id>.raw             the whole /usr: erofs, with a dm-verity
bunix_<v>.usr-<arch>-verity.<id>.raw        hash tree and a signature over its
bunix_<v>.usr-<arch>-verity-sig.<id>.raw    root hash
bunix_<v>.<arch>.efi       Unified Kernel Image: kernel + initrd + command line
                           (which carries the /usr root hash), Secure Boot
                           signed on x86-64
<name>_<v>.<arch>.raw      an extension: devtools, llvm, gcc, desktop, and on
                           x86-64 apple-intel (sysext DDI, signed verity)
SHA256SUMS                 hashes of all of the above, with BEST-BEFORE-<date>
SHA256SUMS.gpg             OpenPGP signature over SHA256SUMS (RFC 9980
                           ML-DSA-87+Ed448, made with Sequoia's sq, not
                           GnuPG)
```

`<arch>` is `arm64` or `x86-64`; docs/release.md lists a release's files.

All of it is static files on HTTPS: any web server, bucket or CDN.  No
server-side logic.

### The trust chain

```
UEFI db (Microsoft) -> shim -> MOK (bunix key) -> systemd-boot -> UKI    (x86-64)
UKI command line: usrhash=<root hash>   -> kernel verifies every /usr block
kernel keyring (bunix verity key)       -> verifies each sysext's root hash
                                           signature before mounting it
OpenPGP certificate in /usr (bunix release key), checked by Sequoia
                                        -> verifies SHA256SUMS
SHA256SUMS                              -> verifies each download
```

* dm-verity checks every block as it is read, so a tampered disk or image is
  caught at read time, not just at download time.
* The root-hash signature is checked by the kernel against a certificate
  built into the kernel (`CONFIG_SYSTEM_TRUSTED_KEYS`), which works
  without Secure Boot too, as on a Mac, which has none.
* Freeze attacks: `BEST-BEFORE-YYYY-MM-DD` in SHA256SUMS; before it
  passes, a new release is published or the manifest signed again
  (docs/release.md, "The list expires").  Rollback attacks:
  sysupdate only moves to a *newer* version, and `MinVersion=` can mark
  known-bad versions obsolete.
* Separate keys for separate jobs, so one leak does not give everything
  away: **Secure Boot** (MOK, signs boot loader and UKIs), **verity** (signs
  image root hashes), **release** (signs SHA256SUMS).  Kept in a password
  manager, never in a file or a build: each is handed through a pipe to
  the program that signs (docs/release.md).

### Step 1: the toolchain as a system extension (built)

A sysext is a disk image with a `usr/` tree and
`usr/lib/extension-release.d/extension-release.<name>`.  `systemd-sysext
merge` overlays it on /usr read-only; `unmerge` removes it without a
trace.  A system keeps two versions' extensions in
`/var/lib/bunix/extensions`, and merges the running version's
(`/usr/lib/bunix/extensions-of-this-version`).

On a running bunix:

```
bunix ext enable gcc        # fetch, verify, install, merge: gcc, make, ... appear
```

By hand, which is what `bunix ext enable` does:

```
mkdir -p /etc/sysupdate.d/gcc.feature.d
printf '[Feature]\nEnabled=true\n' > /etc/sysupdate.d/gcc.feature.d/enable.conf
/usr/lib/systemd/systemd-sysupdate update     # fetch, verify, install
systemctl restart systemd-sysext              # merge
```

(`updatectl enable gcc` would write the same drop-in, but systemd 261's
update service sees no update target while all of a system's transfers
belong to disabled features.)

Build side:

* `nix/images/gcc.nix`: what goes in -- gcc, binutils, make, patch, xz,
  m4, bison and Python: with the system, the environment every bunix
  package is built in.  The other extensions are made the same way
  (`devtools.nix`, `llvm.nix`, `desktop.nix`).
* `nix/images/extension.nix` (`extension-parts.sh`, `extension.sh`): the
  packages and all they need to run, minus every path `/usr` has, minus
  headers, static libraries, pkg-config and cmake files but those an
  extension keeps (the gcc extension keeps the C++ library's); packed by
  `systemd-repart` as a DDI: erofs with LZ4HC, dm-verity hash tree, root
  hash signed by `tools/sign.sh` (a test system's with the development
  key, `nix/development-key/`).
* The image is published as `gcc_<release>.<arch>.raw`, and kept as
  `gcc_<release>.raw` -- sysext takes the extension's name from the file
  name up to the first `_` -- and its extension-release has `ID=bunix`,
  `SYSEXT_LEVEL=<release>`.  The system's os-release has the same
  `SYSEXT_LEVEL` and `IMAGE_VERSION`, from `nix/release-version`, so an
  extension merges only into the release it was built with.
* `tools/publish.sh <dir>`: `<dir>/<release>/` with the images, SHA256SUMS
  (with `BEST-BEFORE-<date>`, 30 days by default) and SHA256SUMS.gpg,
  signed with the release key from a password manager
  (`docs/release.md`).

System side:

* `/usr/lib/sysupdate.d/gcc.feature` (disabled) and `51-gcc.transfer`:
  `url-file` from the base URL into `/var/lib/bunix/extensions/`; the
  other extensions have a feature and a transfer each.
* `/usr/lib/systemd/import-pubring.pgp`: the release certificate (v6,
  ML-DSA-87+Ed448).  `/usr/bin/gpg` hands systemd-pull's check to `sqv`.
* `/usr/lib/systemd/sysext.conf.d/bunix.conf`:
  `ImagePolicy=root=signed+absent:usr=signed+absent` -- systemd's default
  also accepts unsigned images.
* Kernel: overlayfs, erofs, dm-verity with root hash signatures, and the
  image signing certificate built into the system keyring.
* systemd: sysupdate(d), importd (systemd-pull), sysext, repart, with
  libcryptsetup, libcurl, xz, zlib, fdisk (`nix/base/systemd.sh`).

Tested (`tools/update-test.sh`, in a virtual machine, for both
architectures): lists that are unsigned, signed by a stranger, changed
after signing, or past their day are refused before anything is
written; the devtools extension, asked for before an update, is there
and runs after the restart into it; and an extension that is not
signed, or signed as of another hash, is not merged.

### Step 2: an installed, updatable system (built)

`bunix-install` puts bunix on a machine's disk (docs/install.md);
`nix/images/disk.nix` makes a disk for a virtual machine, with bunix
alone on it.  GPT, by the Discoverable Partitions Specification:

```
ESP           systemd-boot (EFI/BOOT/, or EFI/bunix/ beside another system's);
              on a PC that bunix-install set up, shim before it, with
              MokManager and bunix.cer; UKIs in EFI/Linux/ (bunix_<v>.efi,
              bunix_<v>+3-0.efi while untried), or on an XBOOTLDR partition
              where the ESP is too small
usr A         erofs (LZ4HC), its dm-verity hash tree, the signed root hash
usr B         three partitions labelled _empty, for the next release
root          ext4, named bunix-root: made by bunix-install, or on a
              disk image at the first boot by systemd-repart in the initrd
              (/usr/lib/repart.d/50-root.conf), with the merged-/usr links;
              grown at every boot into free space right after it
```

Boot: firmware -> (on a PC, shim, signed by Microsoft) -> systemd-boot
(on a PC, signed with bunix's Secure Boot key) -> the newest UKI
(`nix/images/uki.nix`: kernel, `nix/images/initrd.nix`, os-release,
`usrhash=<root hash>`, signed on x86-64) -> the initrd finds /usr's
partitions by the UUIDs derived from the root hash, sets up dm-verity,
mounts /usr, creates the root partition if there is none, mounts it by
its name, and switches to it.  On an Apple Silicon Mac the firmware is
U-Boot, started by aura (docs/nix-usr-system.md, "A Mac starts from its
disk"), and nothing is signed for Secure Boot.

/usr is hermetic: `/etc` starts empty and is filled by systemd-tmpfiles from
`/usr/share/factory/etc` (configuration copied, so local edits survive
updates; the CA bundle linked, so updates bring new certificates); users
come from sysusers at boot; services are enabled by links in /usr (and a
preset that enables nothing else), so what runs is part of the image.

Updates: `/usr/lib/sysupdate.d/10-usr`, `11-usr-verity`, `12-usr-verity-sig`
(partitions; source names carry the partition UUIDs, `@u`) and `90-uki`
(the UKI, written last, with `TriesLeft=3`), from
`https://github.com/bunasys/bunix/releases/latest/download/`.  The
extensions' transfers (`50-llvm`, `51-gcc`, `53-devtools`, `54-desktop`)
are in the same target, each behind its feature, so they move in
lock-step.  `tools/publish.sh` publishes all of it per release.

Tested in a virtual machine (`tools/update-test.sh`, for both
architectures, and with `BUNIX_EFI=u-boot` started by U-Boot): an
update, the restart into it, and `systemd-bless-boot` marking it good;
then an update that cannot start, which uses up its three tries, and the
return to the version before.  `tools/release-test.sh` updates a machine
to a release as it will be downloaded (docs/release.md).

Learned on the way: the UKI must not be read-only on the ESP (systemd-boot
skips boot counting for read-only entries, so no `Mode=0444`); the initrd
needs device-mapper's udev rules for /dev/mapper/usr to become ready.

### Step 3: release pipeline

```
change merged -> CI: nix-build -> the tests (install, Secure Boot, update
from the previous version, rollback) -> sign -> publish
```

* Channels as separate directories (`stable/`, `testing/`), each with its own
  SHA256SUMS.
* Versions are monotonic, e.g. `2026.11.2`; the version is written into
  os-release `IMAGE_VERSION` and into every artifact name.
* Reproducible builds (the step we deferred) let anyone check that a
  published image matches the sources -- the last link in "only bunix-built
  bytes run".

## Signing the manifest without GnuPG

systemd 261's sysupdate knows one manifest signature format: OpenPGP.
`src/import/pull-common.c` looks only for `SHA256SUMS.gpg` / `.asc` and runs
`gpg2`, then `gpg`, as `gpg --batch --no-default-keyring --trust-model=always
--keyring=<file> --verify <sig> -` against
`/etc/systemd/import-pubring.pgp` or `/usr/lib/systemd/import-pubring.pgp`.
Nothing else (minisign, signify, SSH signatures, PKCS#7, Sigstore) is
accepted.  So the format stays OpenPGP, but the implementation does not have
to be GnuPG:

* **Signing:** Sequoia's `sq` (Rust) with an RFC 9980 ML-DSA-87+Ed448 key,
  from a password manager, outside the build (`tools/sign-list.sh`).
* **Verifying (on bunix):** Sequoia's verify-only `sqv` behind a small `gpg`
  wrapper (`nix/images/system/usr/bin/gpg`) that accepts exactly systemd-pull's
  command line.  (Sequoia's GnuPG-compatible front end, sequoia-chameleon-
  gnupg, has had no release since March 2025.)
* **Cryptography:** OpenSSL, the system's libcrypto.  Of Sequoia's
  backends fit for use, it is the one that checks post-quantum signatures
  as well (ML-DSA, RFC 9980; Botan, used through 0.5.5, does not).  Its
  Rust bindings are made by bindgen, with llvm's libclang, which the
  kernel's build has too.  Sequoia's pure Rust backend is marked not
  production-ready and not constant-time.
* **Key rollover (Ed25519 → ML-DSA-87+Ed448):** The transition release
  replaces `/usr/lib/systemd/import-pubring.pgp` with the new
  ML-DSA-87+Ed448 certificate alone, while `tools/publish.sh` dual-signs
  `SHA256SUMS.gpg` with both the new key and the retiring Ed25519 key
  (triggered by `keys/release-ed25519-retiring.pgp`).  Existing 0.5.6+
  machines accept the transition release via the Ed25519 signature and
  reboot onto `/usr` trusting only the ML-DSA-87+Ed448 key; the next
  release removes `keys/release-ed25519-retiring.pgp` and signs with
  ML-DSA-87+Ed448 alone.  A 0.5.6+ machine that skips the transition
  release can still recover without reinstalling by placing the new
  certificate (verified out-of-band by fingerprint) at
  `/etc/systemd/import-pubring.pgp`, running `bunix update && systemctl
  reboot`, and then deleting `/etc/systemd/import-pubring.pgp` so future
  rotations from `/usr` are not shadowed.

The manifest signature is the second line of defence anyway.  The first is
the kernel: every image's dm-verity root hash carries a PKCS#7 signature
(X.509, the same family as the Secure Boot keys), checked before the image is
mounted, whatever the download path.  What only the manifest signature adds
is freshness (`BEST-BEFORE`) and catching a bad download before it is
written.  Dropping it (`Verify=no`) would still never run unsigned code, but
would allow freeze attacks; not recommended.

Rejected: patching sysupdate to call minisign or `ssh-keygen -Y verify` --
a patch carried forever against every systemd release.

## Efficiency

* Full images, compressed: erofs with LZ4HC keeps /usr small (about
  400 MiB for x86-64, most of it firmware).  At that size, full downloads
  are fine.
* Optional parts stay optional: the extensions are downloaded only where
  enabled.
* If image size grows: chunk-based deltas (casync/desync-style content-defined
  chunking, served as static files) can be added behind the same signed
  manifest.  sysupdate does not do deltas today.

## Open points

* Settled: the files are GitHub releases of `bunasys/bunix`
  (`releases/latest/download/`).  Secure Boot (shim + MOK, systemd-boot
  verifying UKIs through shim) is tested in a virtual machine
  (`tools/secure-boot-test.sh`).
* Settled: signing happens outside the builds, with the keys from a
  password manager (docs/nix-usr-system.md, "Who signs").
* The kernel side is tested for extensions (one not signed, or signed as
  of another hash, is not merged) and for the UKI under Secure Boot (a
  changed one is refused); nothing yet refuses a /usr whose signature is
  missing (docs/nix-usr-system.md, "Who signs").
* Settled: an encrypted root (LUKS2, TPM2 + PIN, a recovery key) is an
  installer choice in phase 6 (docs/desktop.md); /usr stays unencrypted,
  guarded by dm-verity.
* Where to host the files (a bucket behind a CDN is enough).

## References

* systemd-sysupdate transfer files: https://www.freedesktop.org/software/systemd/man/latest/sysupdate.d.html
* systemd-sysext: https://www.freedesktop.org/software/systemd/man/latest/systemd-sysext.html
* UAPI Discoverable Partitions / Disk Images, Boot Loader Specification,
  Unified Kernel Images: https://uapi-group.org/specifications/
* GNOME OS and sysupdate: https://cfp.all-systems-go.io/all-systems-go-2024/talk/MGDHYQ/
* GNOME OS development tree as a sysext: https://discourse.gnome.org/t/towards-a-better-way-to-hack-and-test-your-system-components/21075
* The Update Framework (threat model for freeze and rollback attacks): https://theupdateframework.io/
