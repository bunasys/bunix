# Tools: Homebrew and Nix

`bunix tools` installs two package managers that are not part of bunix,
and takes them away again, with a command each:

```
bunix tools                          # the tools, and which are installed
bunix tools add homebrew             # Homebrew, in /opt/homebrew
bunix tools add nix                  # Nix, the latest release, in /nix
bunix tools remove homebrew nix      # both again
bunix tools remove nix --purge       # and Nix's store, and /etc/nix
```

A tool comes from its makers, as they publish it, and lives outside
`/usr`.  What `bunix tools` does is what a person would otherwise have
to know of bunix: which extension a tool needs, which directory has to
be theirs, and what of an installer bunix does not want.  It runs as
the person who typed it, not as root; each step that needs root asks
for their password through `run0` (src/bunix/src/tools.rs).

Both come on `PATH` after `/usr/local/bin` and before `/usr/bin`: what
a person installed is what they mean by its name.  A shell that was
open before the install has them after a new start, or by hand; `tools
add` says how.

- Nix's profiles are on every login's `PATH`
  (`usr/lib/bunix/login-environment`): the default profile is root's,
  and `~/.nix-profile` each person's own.
- Homebrew's directories are on its owner's `PATH` alone, in fish
  (`/usr/share/fish/vendor_conf.d/homebrew.fish`).  `/opt/homebrew` is
  that person's, and what is in it runs as whoever finds it on `PATH`:
  on root's, or anyone else's, it would let them run what that person
  put there.  In bash, the owner adds `eval "$(/opt/homebrew/bin/brew
  shellenv)"` to `~/.bashrc`.

## Homebrew

Homebrew belongs to a person: `/opt/homebrew` is theirs, and it runs as
them.  `bunix tools add homebrew`:

1. checks that the system has `/usr/bin/ldd`, which Homebrew calls by
   that path (since #39), and that `/opt/homebrew` is not someone else's;
2. turns on the devtools extension, for git, if it is off;
3. makes `/opt/homebrew` the person's (`run0 install -d -o ...`), so
   that Homebrew's installer needs no sudo, which bunix does not have;
4. runs Homebrew's own installer, as the person, with no prompts
   (`NONINTERACTIVE=1 install.sh --path=/opt/homebrew`).  If it stops,
   running `bunix tools add homebrew` again picks up where it stopped;
5. runs `brew completions link`.

Run with `run0`, as root, it is refused: Homebrew's installer refuses
root as well.

Fish finds the completions of `brew` and of what it installs
(`gh.fish`) through `/usr/share/fish/vendor_conf.d/homebrew.fish`, in
the system: for Homebrew's owner, it puts
`/opt/homebrew/share/fish/vendor_completions.d` right after their own
completions, and does nothing while there is no Homebrew.  Not for
anyone else: a completion file is fish code, run by whoever completes
the command it is named for.

`bunix tools remove homebrew`, by the person whose it is, runs
Homebrew's own uninstaller, then removes `/opt/homebrew` with `run0
rmdir`.  What is left in it is listed, and stays.  It asks first if
packages go with it.  The devtools extension stays on: nothing in
`bunix tools` turns an extension off.

Homebrew updates itself and what it installed: `brew update` and
`brew upgrade`.

## Nix

`bunix tools add nix` installs the release `https://nixos.org/nix/install`
names, as upstream's multi-user installer would, the bunix way.  That
installer is read, never run: it calls sudo, makes `nixbld` users and
writes `/etc/profile.d`.

1. As the person: the installer's `hash=` for this machine, and the
   release's tarball from `releases.nixos.org`, into `~/.cache/bunix/`.
   A tarball that does not have that SHA-256, or an installer laid out
   otherwise than bunix reads it, installs nothing.
2. As root, in one `run0`: the tarball's store paths copied into
   `/nix/store` (those that are there are kept), registered in Nix's
   database, and Nix put in the default profile,
   `/nix/var/nix/profiles/default`; the three files below written where
   they are missing; and `nix-daemon.socket` enabled and started.

Nix updates itself: `run0 nix upgrade-nix` updates the default profile.

### The files in /etc

| File | What it is |
|---|---|
| `/etc/nix/nix.conf` | every build in a sandbox, with users made up for each (no `nixbld`); `nix-command` and flakes on; packages from `cache.nixos.org`, as Nix's default is; the daemon for `wheel` only |
| `/etc/systemd/system/nix-daemon.socket` | enabled, for `sockets.target` |
| `/etc/systemd/system/nix-daemon.service` | the default profile's `nix-daemon` |

bunix's copies are in `src/bunix/files/nix/`, built into the command.
A file there is the machine's to change, and bunix never writes over it:

- `tools add nix` writes a file that is missing, and leaves one that is
  bunix's copy.  One that differs is kept, and a diff shows what bunix's
  would have set.  To take bunix's instead: `run0 rm <file>`, then
  `bunix tools add nix` again.  With Nix installed, that is all it does,
  which is how a half-installed Nix is repaired;
- `tools remove nix` deletes a unit that is bunix's copy, and keeps (and
  lists) one that differs, stopped and disabled.  `nix.conf` stays unless
  `--purge` is given.

Changes to the units go in drop-ins, which bunix never touches:

```
run0 systemctl edit nix-daemon.service
```

### Removing it

`bunix tools remove nix` stops and disables the daemon, deletes its
units (above) and the default profile's links, so `nix` is off `PATH`.
The store stays, and its size is said: `tools add nix` takes up what is
in it again.  `bunix tools remove nix --purge` asks, then deletes `/nix`
and `/etc/nix` as well.  People's `~/.nix-profile` links point into what
was removed.

### Nix from devtools

The devtools extension has had its own Nix (`/usr/bin/nix`).  It leaves
devtools over two releases, so that nobody's `nix` goes in one update:

- in this release, devtools keeps it.  `bunix tools` and `bunix update`
  say it is going away.  `bunix tools add nix` installs Nix beside it:
  the default profile is before `/usr/bin` on `PATH`, and the units in
  `/etc/systemd/system` take the place of devtools' of the same name, so
  it is that Nix that runs, with the store that is in `/nix` already.
  A `nix.conf` that is devtools' copy, which devtools puts in `/etc` at
  a start when there is none, is replaced by bunix's; one that was
  changed is kept, and the diff shows the cache and flakes it does not
  have.  `--purge` removes `/nix` and `/etc/nix`, which devtools makes
  again at the next start while it carries Nix;
- in the next release, devtools has no Nix (#46).

### Building bunix with it

bunix's own builds need two settings that its builder VM has
(`tools/nix-builder/nix.conf`) and Nix's defaults do not.  They are not
in the `nix.conf` that `tools add nix` writes: the first depends on the
architecture and on bunix's seed, and most people using Nix never build
bunix.  Whoever does adds them to `/etc/nix/nix.conf`:

```
# /bin/sh in a build is the seed's bash, not Nix's BusyBox ash: bunix's
# builds run scripts with bash syntax through /bin/sh.  The path is what
# `nix-build nix/bootstrap/sh.nix` prints (aarch64's here; the same on
# every machine of one architecture).
sandbox-paths = /bin/sh=/nix/store/bx1q05b2c2kh3qzkldmri51cwgpnayg3-sh?
# Builds unpack on the disk: /tmp is in memory on bunix, and too small
# for gcc or LLVM.
build-dir = /nix/var/nix/builds
```

then `run0 mkdir -p /nix/var/nix/builds` and
`run0 systemctl restart nix-daemon.service`.  Without the first,
stage 2's util-linux fails with `./tools/all_errnos: line 18: syntax
error: unexpected redirection`.
