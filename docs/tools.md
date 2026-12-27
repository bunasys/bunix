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

Up to 0.5.5 the devtools extension had its own Nix (`/usr/bin/nix`).
It has none since (#46).  On a machine that used it:

- `nix` is not found after the update, unless `bunix tools add nix` was
  run before: that Nix is the machine's, and stays;
- `/nix` and its store stay.  `bunix tools add nix` takes up what is in
  the store;
- `/etc/nix/nix.conf`, which devtools put there, stays too, as any file
  that is not bunix's copy does.  It has no cache and no flakes:
  `tools add nix` shows the diff, and says how to take bunix's instead.

### Building bunix with it

bunix's own builds need what Nix's defaults and the `nix.conf` above do
not have, and most people using Nix never build bunix.  So it is a
choice of its own:

```
bunix tools add nix --builder
```

installs Nix if it is not, then writes `/etc/nix/bunix-builder.conf`,
which bunix's `nix.conf` reads (`!include bunix-builder.conf`), makes
`/nix/var/nix/builds` and restarts the daemon.  The file has:

- bunix's cache, https://bunix-cache.bunasys.com, and the key it is
  signed with: what the builders have built is downloaded, not built
  again.  Nix takes only what is signed (`docs/cache.md` says how
  it is filled);
- `/bin/sh` in a build: the seed's bash, not Nix's BusyBox ash, as
  bunix's builds run scripts with bash syntax through `/bin/sh`.
  Without it, stage 2's util-linux fails with `./tools/all_errnos: line
  18: syntax error: unexpected redirection`.  The path is what
  `nix-build nix/bootstrap/sh.nix` prints on that architecture, and
  changes only with the seed;
- `build-dir = /nix/var/nix/builds`: builds unpack on the disk, as
  `/tmp` is in memory on bunix, and too small for gcc or LLVM.

Like `nix.conf`, the file is the machine's: it is never written over.
A `nix.conf` that was changed and does not read it is kept, and `tools
add` fails with the line to add to it.  A `nix.conf` an earlier bunix
wrote, which does not have the line, is replaced by this one, as nobody
chose it.

Then, in a clone of the repository:

```
bunix ext enable devtools          # git
git clone https://github.com/bunasys/bunix
cd bunix && tools/build.sh         # the disk, and every extension
```

`tools/build.sh` first builds the seed's bash, `nix/bootstrap/sh.nix`,
and keeps it in `~/.cache/bunix/seed-sh`: no other build makes it, and
without it a build has no `/bin/sh` at all.  It stops there if Nix does
not have the settings above.

What the cache does not have is built on the machine, from the seed up
the first time (`docs/nix-bootstrap.md`): hours, and about 100 GB in
`/nix`.  The seed itself is downloaded from the cache's bucket, pinned
by its hash.
