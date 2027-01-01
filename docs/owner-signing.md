# What a machine's owner signs

How the owner of a bunix machine changes it -- their own packages,
patches, modules, kernel, or whole `/usr` -- without waiting for a
release of bunix, and without giving up what bunix checks.  The owner
becomes a second signer, beside bunix.  Kernels per kind of machine are
`docs/boards.md`, whose terms (kernel image, board) are used here.

Status: design, written 2026-12-15; nothing built.

## What holds, and what does not

On x86 today, from power on:

```
firmware -> shim (Microsoft) -> systemd-boot, kernel image (bunix's key)
         -> kernel, locked down
         -> /usr, by the hash on the signed command line
         -> modules, signed with a key thrown away after the build
         -> extensions, by a root hash signed with bunix's key
```

With an owner's key, the same chain, with two signers:

> The kernel runs only code bunix or the machine's owner signed, and a
> machine starts only a kernel image, a `/usr` and extensions that bunix
> or its owner signed.  Root alone cannot become the owner.

Secure Boot, lockdown (`LOCK_DOWN_KERNEL_FORCE_INTEGRITY`) and
`MODULE_SIG_FORCE` stay on.  Updates stay atomic, with A/B rollback.

What this does not give, today or with this design:

* **Root on a running system is root.**  It can mount over `/usr` until
  the next start, and stay across starts through what is writable:
  a unit in `/etc`, a directory laid over `/usr` from `/etc/extensions`
  (systemd-sysext checks images, not directories).  What is checked is
  what starts, and what the kernel runs.  Running only files from
  signed images (the kernel's IPE) would close this; it is another
  design.
* **No floor.**  Every release ever signed can be started again by
  someone who can write the ESP and the disk: an old, vulnerable one
  too.  A minimum version, kept where root cannot lower it (a TPM
  counter), would close this; it is another design.

### Gaps to close first

1. **Extensions checked by systemd itself.**  Where the kernel refuses
   an extension's signature, systemd checks it again, against the
   certificates in `verity.d` -- and `/etc/verity.d` is root's to write.
   Every kernel image's signed command line gets
   `systemd.allow_userspace_verity=0`, so only the kernel decides.
2. **A `/usr` without its hash.**  With no `usrhash=` on the command
   line, systemd mounts the partition `root=` names as `/usr`, with no
   check at all.  Today's kernel images always carry the hash, but the
   owner's kernel (layer 2) takes it from an addon, a file root can
   delete.  Every kernel image's signed command line gets
   `mount.usr=/dev/mapper/usr`, the device only a checked `/usr` has, so
   without the hash nothing is mounted and nothing starts.
3. **Two hashes.**  systemd-stub adds the command line of every addon in
   `\loader\addons\` to every kernel image, and of `usrhash=` given
   twice, systemd takes the last.  Once releases publish usrhash addons
   (layer 2), an old release's addon put there would have today's
   kernel image start that old `/usr`.  The initrd stops the start when
   the command line has `usrhash=` other than exactly once.

## The owner's key

The owner signs with a key of their own, which the machine's firmware
and kernel are told to trust once, by a person at its console.  x86
only: an arm64 machine has no shim (see "On arm64").

* `bunix key create` makes the key and its certificate, where the
  machine can keep it (below), and prints where the certificate is.  On a
  fleet, the key is made once, on the owner's build machine.
* `bunix key enrol [<certificate>]` asks shim to enrol the certificate
  (the machine's own key's, if none is given) as a MOK, and to hand MOK
  certificates on to the kernel (`MokListTrustedRT`, what `mokutil
  --trust-mok` sets).  At the next start MokManager asks, on the
  console, for the password given here: the step a compromised root
  cannot do.
* `bunix key status` says which key the machine trusts, and of which
  kind; `bunix key remove` asks MokManager to delete it.

The kernel then loads the certificate into its `.machine` keyring, which
it trusts, through the secondary keyring, for module signatures and for
dm-verity's root hash signatures:

```
CONFIG_SECONDARY_TRUSTED_KEYRING=y
CONFIG_INTEGRITY_MACHINE_KEYRING=y
CONFIG_INTEGRITY_CA_MACHINE_KEYRING=y
CONFIG_DM_VERITY_VERIFY_ROOTHASH_SIG_SECONDARY_KEYRING=y
```

(and what they depend on: `INTEGRITY`, `INTEGRITY_ASYMMETRIC_KEYS`,
`SYSTEM_BLACKLIST_KEYRING`, `LOAD_UEFI_KEYS`; `linux.sh` fails the build
if any of them is not applied.)

### Other keys in MOK

`--trust-mok` hands the kernel every MOK, and shim starts a kernel image
signed by any of them.  A PC that also runs Ubuntu has Ubuntu's DKMS key
enrolled, whose private key is a file on Ubuntu's root, which root on
bunix can mount and read.

* For the kernel, `CA_MACHINE_KEYRING` takes only a CA that may sign
  certificates (`keyCertSign`): the owner's certificate is one; Ubuntu's
  DKMS key and bunix's own Secure Boot certificate are not.
* For shim, nothing tells them apart: a kernel image signed with
  Ubuntu's DKMS key starts, lockdown off, with a `/usr` of its own.  So
  `bunix key enrol` and `bunix key status` list every MOK that is
  neither bunix's nor the owner's, and ask to delete each.  A machine
  that keeps Ubuntu's starts what Ubuntu's DKMS key signs; the status
  says so.

### Where the key lives

A key root can use without the owner is a key root signs a malicious
module with.  So the key is made where it cannot be read, and each use
asks a person:

```
hardware token   made on it; each signature asks for a touch   strongest
(PKCS#11, PIV)   (touch policy "always": bunix key create
                 refuses a token without it), and its PIN
TPM              made in it; used through the tpm2 OpenSSL      the key cannot
                 provider; with a PIN, which bunix key create   leave the machine
                 refuses to go without
plain file       only when asked, see below                     none
```

A TPM's PIN is typed into the running system: a root that sees it once
can use the key after, without the owner.  It keeps the key on the
machine, not out of root's hands.  A token's touch cannot be replayed.

`sign-file` (modules), `osslsigncode` (kernel images) and `openssl`
(root hashes) each take a PKCS#11 URI or an OpenSSL provider's key, so
one key serves all three.

#### A plain file: allowed, never for production

On a machine with neither, an owner may still want to try a change; a
file key is better than turning Secure Boot off, which is what they
would do otherwise.  It says what it is, every time:

* `bunix key create --insecure-file` makes one, only when there is no
  TPM or token, after saying this and asking for `yes`:

  > This key is a file on this disk. Anyone who gets root on this
  > machine can sign code with it, and the kernel will run that code.
  > This removes the protection Secure Boot and module signing give.
  > Do not use it in production.  Use a TPM or a hardware token.

* The file is `0400 root`, under `/var/lib/bunix/keys/insecure/`.
* Its certificate's name says it: `CN=owner key of <host> (INSECURE
  file key, not for production)`, which MokManager shows at enrolment,
  and `mokutil --list-enrolled` and the kernel's keyring show after.
* Every signing with it says the warning again; `bunix key status`,
  `bunix version` and the login message say the machine trusts a file
  key, until it is removed.

### Where the owner signs

* **On the machine.**  Built on it, signed with its token or TPM.  A
  root that is already compromised when the owner signs can swap what
  was built for its own before the signature is asked for: a touch says
  that something was signed, not what.  So on the machine, the owner's
  presence is what root needs, and all it needs.
* **On the owner's build machine**, for a fleet, a machine that has to
  update unattended, or the stronger guarantee: built and signed there,
  and published as the owner's channel (layer 3).

## The three layers

Each is built with Nix, from bunix's sources with the owner's on top.
Building on the machine needs Nix there (`bunix tools add nix
--builder`).  What the owner did not change comes from bunix's binary
cache (`https://bunix-cache.bunasys.com`), so only what changed, and what
is built from it, is built again; what the cache signed
(`bunix-cache-1`) the owner signs on, so the owner trusts that key as
they trust bunix's release key.  Today the cache holds the builders'
seeds, not every release: publishing each release's packages to it is a
step below.

### Layer 1: extensions

A system extension laid over `/usr` (a package bunix does not have, a
file replaced, a library patched before bunix releases the fix, kernel
modules for bunix's kernel), or a configuration extension laid over
`/etc`.

* **Command.**  `bunix ext build <name>` builds it from a Nix expression
  of the owner's, signs its root hash, and its modules, with the owner's
  key, as `/var/lib/bunix/extensions/owner-<name>_<v>.raw`.  Built is
  enabled; `bunix ext list` shows it beside bunix's; `bunix ext remove
  <name>` deletes it.  Modules are built against the **kernel-dev
  extension** bunix publishes with each release (the kernel's headers,
  configuration and `Module.symvers`), and carry no index
  (`docs/boards.md`, "Modules from an extension").
* **On an update.**  Like any extension it is of one release, and
  merged only with that release's `/usr`: it is built and signed again
  for the new one (update, below).  The build says which files it
  replaces that the new `/usr` changed: a library patched before bunix's
  fix would otherwise hide the fix.
* **Costs.**  Minutes, from the cache.  A module the root file system,
  `/var` or `/usr` needs cannot be in one: it is merged from the disk it
  would drive.  That takes layer 2.

* **The first case.**  A MacBookPro10,1 without a battery: its power
  controller holds the processor's PROCHOT line, and it stays at 1.2 GHz
  of 3.4.  A module that has the processor ignore the line, under a limit
  on its power, solves it, and is one machine's: a Mac with a battery is
  safer without it.  So it is not in the `apple-intel` board
  (`docs/boards.md`), but in an extension of the owner's.  Until this
  layer is built, that machine runs a test build with the module in its
  kernel (branch `pro13-prochot`, not for a release).  To find out there:
  whether MokManager can enrol a key on a Mac of 2013, which starts shim
  but has no Secure Boot.

### Layer 2: the owner's kernel

* **Command.**  `bunix kernel build --config server.config` (or
  `--source` for a patched tree) builds a kernel from bunix's source and
  configuration with the owner's on top, as a low-priority service.  Its
  release (`uname -r`) ends in `-owner-<hash of its source and
  configuration>`, so it is never bunix's kernel's, nor an earlier
  build's: its modules are found by that name.
* **Signs.**  It trusts bunix's certificate and the owner's.  Its
  modules, its initrd's included, are signed with the owner's key; its
  initrd is built from the running release; its kernel image, with no
  `usrhash=`, is signed once, with the owner's key.  Its other modules
  are an extension of that kernel, not of a release
  (`owner-kernel_<release>.raw`, extension-release `ID=_any`), which
  `extensions-of-this-version` picks by the running kernel's release.
* **How it starts each release's `/usr`.**  Each release publishes a
  **usrhash addon** (`bunix_<v>.usrhash.efi`): a file in the form of a
  kernel image with no kernel, only a command line, `usrhash=` of that
  release's `/usr`, signed with bunix's Secure Boot key.  systemd-stub
  adds an addon's command line to the kernel image's own, if shim
  accepts its signature, from the directory named after the image
  (`bunix_<v>.efi.extra.d/`).  So `/usr` updates need no signature of
  the owner's.
* **Costs.**  About 20 GB and an hour or so on a machine in use.  The
  initrd ages until the next `bunix kernel build`: an initrd's systemd
  older than `/usr`'s works, but its fixes wait for that build.

### Layer 3: the owner's `/usr`

The whole system, built from bunix's source tree at a release with the
owner's changes on top (a branch of their own): a fix to systemd today,
a package in `/usr` rather than in an extension, a system without what
they do not want.

* **Command.**  `bunix usr build` makes the files a release of bunix is
  (`nix/images/update.nix`): `/usr`, its hashes, its root hash signed with
  the owner's key, a kernel image (bunix's kernel, or the owner's) with
  that `usrhash=`, signed with the owner's key, and the extensions the
  owner's machines use, built for that `/usr`.
* **Its version** is bunix's with one more number: `0.6.0.1`, `0.6.0.2`
  on 0.6.0.  It sorts after the release it is built on and before
  bunix's next, and has no `+`, `-` or `~`, which file names and
  systemd's comparison of versions read otherwise.  So bunix's own
  extensions of 0.6.0 are never merged with it.
* **Its channel.**  The owner publishes the files, and their list
  (`SHA256SUMS`, with the date until which it is good, as bunix's has:
  `docs/updates.md`) signed with the owner's OpenPGP key (RFC 9980
  `mldsa87-ed448`, matching bunix's release key), on a server of
  theirs; their build machine signs the list again before that date.
  The owner's `/usr` carries its channel: its sysupdate transfers name
  the owner's server, and its `import-pubring.pgp` the owner's
  certificate.  Nothing in `/etc` changes, and nothing in it goes stale.
* **Moving between channels.**  `bunix channel set <url> --certificate
  <file>` fetches the owner's newest release, checks its list with that
  certificate, and stages it; from then on the owner's `/usr` carries
  the channel.  `bunix channel set bunix` stages bunix's newest release
  by its version, older-sorting or not (from `0.6.0.1` back to `0.6.0`).
* **Costs.**  Hours, most of it from the cache.  When bunix publishes a
  release, the owner moves their branch onto it and builds again.

## An update, in order

What `bunix update` does:

1. Fetch the list of files of the channel the running `/usr` names,
   bunix's or the owner's, and check its signature and its date.
2. Stage the release: `/usr` into the other slot, the board's extension
   and the other extensions, then the kernel image, last, as now.
3. Restart into it.  If it does not come up, systemd-boot goes back to
   the release before.

What a machine adds to it:

```
owner's extensions,      before 2: fetch the new release's kernel-dev
on bunix's channel       extension alone, build the extensions, ask the
                         owner to sign them; if a build fails or nobody
                         signs, stop, and stay on the running release.
                         A timer's update waits here for the owner.
owner's kernel           after 2: in place of the release's kernel image,
                         copy the owner's, unchanged, as bunix_<v>.efi,
                         with the release's usrhash addon in its .extra.d
                         (systemd-stub finds it under the name with
                         systemd-boot's count of tries too).
rpi4                     after 2: the boot files to the other boot
                         partition (docs/boards.md).
```

A machine that has to update unattended with changes of its owner's
follows the owner's channel, where they were built and signed already.

`systemd-sysupdate` run by hand stages a release without the owner's
extensions.  So `bunix update` is the one way the documents give
(`devtools.feature` says the other today), and at every start a missing
owner extension of the running release is said by `bunix status` and the
login message: a library the owner patched would otherwise go back to
bunix's without a word.

## On arm64

arm64's kernels have no lockdown, no signed modules, and trust only
bunix's certificate (`nix/boot/linux/aarch64.config`), and an arm64
machine has no shim, so no MokManager to enrol a key in.  There the
owner's key means something only built into the owner's kernel (layer
2), with signed modules and lockdown turned on in it.  So on arm64,
layers 1 and 3 need layer 2: bunix's kernel refuses an extension, or a
`/usr`, the owner signed.  And root can replace the kernel image on the
ESP (`docs/boards.md`, "What holds on each board").

## Choices not taken

* **Signing a release's changes again on the machine at every update**,
  in place of layer 2's addons: every update would wait for the owner.
* **The owner's own Secure Boot keys (PK, KEK, db)** in place of a MOK:
  the firmware would then trust only what the owner signs, bunix's
  kernel images included only if the owner signs them too; a Microsoft
  key left out breaks some PCs' option ROMs.  MOK adds the owner beside
  bunix.
* **Usrhash addons for bunix's own kernel images too**, so a kernel
  could be updated without `/usr`: the release's modules would have to
  leave `/usr` (`docs/boards.md`, "Choices not taken").  Only the owner's
  kernel, which needs them, uses addons.
* **A channel set by copies of sysupdate's files in `/etc`**: the copies
  go stale as `/usr` moves on, and systemd takes `/etc`'s OpenPGP
  certificates in place of `/usr`'s, so bunix's own transfers would
  fail.  The owner's `/usr` carries its channel instead.
* **Changes to `/usr` written in place** (a package manager, an overlay
  nobody checks): the machine would start files nobody signed, and an
  update could not say what it replaces.
* **No plain file key at all**: an owner without a TPM or token would
  turn Secure Boot off to try a module, and lose more.

## Steps

Each step reviewed before the next.  They do not depend on the boards'
(`docs/boards.md`), except that this document is written with them.

1. This document.
2. The gaps: `systemd.allow_userspace_verity=0`, `mount.usr=/dev/mapper/usr`,
   one `usrhash=`, on every kernel image; tests that a certificate in
   `/etc/verity.d` lets no extension in, that a kernel image without its
   hash starts nothing, and that a second `usrhash=` stops the start.
3. The owner's key (x86): kernel options, `bunix key`, MokManager in
   QEMU (`tools/secure-boot-test.sh`), with a software TPM.
4. The binary cache: each release's packages published to it; a test
   that a build of an owner's extension fetches what it did not change.
5. Layer 1: `bunix ext build`, the kernel-dev extension, the build
   before an update, `devtools.feature`'s text.
6. Layer 3: `bunix usr build`, the owner's channel, `bunix channel set`.
7. Layer 2: `bunix kernel build`, the usrhash addon, the copy after an
   update.
