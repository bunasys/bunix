# The build cache

https://bunix-cache.bunasys.com has what the builders have built, so that
another machine downloads it instead of building it for hours.  It is a
Nix binary cache in a Cloudflare R2 bucket, `bunix-cache`.  A machine
reads it once it is set up with `bunix tools add nix --builder`
(`docs/tools.md`), and takes from it only what bunix's key has signed.

A builder uploads what it built and signs it (`tools/cache-upload.sh`, on
a timer).  So every machine that reads the cache trusts the builder, and
so does a release that takes packages from it: whoever gets into the
builder's account can sign anything, on any machine, until bunix has a new
key.  Give the key to few builders, and to none where strangers' code runs
as the same user.

## A builder

A machine set up with `bunix tools add nix --builder`, with the bucket's
key pair as the profile `bunix-cache` in `~/.aws/credentials`, and the
signing key.  That one is in 1Password; from a machine with `op`, signed
in, it goes to the builder through a pipe, into a file only its user can
read:

```
op document get "bunix cache signing key" --vault Buna |
    ssh <builder> 'sh -c "umask 077; mkdir -p ~/.config/bunix; cd ~/.config/bunix; cat > new-key; test -s new-key && mv new-key cache-signing-key"'
```

(`sh -c`, as the login shell there may be fish.  A new file first, so that
an `op` that fails does not empty the key that is there.)

Then from a checkout, on the builder:

```
install -D -m 755 tools/cache-upload.sh ~/.local/bin/cache-upload.sh
install -D -m 644 -t ~/.config/systemd/user tools/nix-builder/cache-upload.service tools/nix-builder/cache-upload.timer
systemctl --user daemon-reload
systemctl --user enable --now cache-upload.timer
loginctl enable-linger          # it runs with nobody logged in, too
```

The copy in `~/.local/bin` is not updated with the checkout.

The timer uploads the packages the machine built from bunix's seed.
Images (systems, disks, updates, extensions) stay on it, and so does what
is not bunix.  The cache is public: **a package built from work that is
not pushed yet goes up too, signed**, a security fix under embargo for
one.  Stop the timer for that.  `journalctl --user -u cache-upload` says
what it did.

A builder can have a **helper**, another x86_64 machine that Nix sends
packages to while the builder works on others (`/etc/nix/machines`, Nix's
"remote builds").  What it built is uploaded and signed with the rest, so
a helper is trusted as much as the builder.  Give it no signing key: what
came back signed would be taken for downloaded, and not uploaded.  A
package of bunix copied to the builder by hand, unsigned, is taken for
built, and signed.

Nix sends a package to the helper first.  One that takes much memory to
build (LLVM, Node.js, the kernel) asks for the feature `big-parallel`: it
stays on the builder if the helper's line in `/etc/nix/machines` does not
list that.  `nix-build --builders ''` keeps every package there.

The aarch64 builder (`tools/nix-builder/lima.yaml`) is not set up this
way yet: Debian's Nix cannot write to S3.

## When a machine does not take a path

- **It asked before the path was there.**  It remembers that for a while,
  and builds the path itself.  To make it ask again, on that machine:

  ```
  run0 sh -c 'rm -f /root/.cache/nix/binary-cache-v*.sqlite*'
  ```

- **The path has no signature**, and the uploader names it and fails.
  Somebody uploaded it without the key, and Nix neither replaces nor signs
  what is there.  Delete `<hash>.narinfo` (the hash that starts the path's
  name) in the bucket: the timer uploads it again, signed.  A machine that
  saw it unsigned remembers that for 30 days; make it ask again, as above.
- **The cache lost it.**  Delete its line in `~/cache-uploads`, on the
  builder that built it.

## If the key gets out

Who has the key probably has the bucket's key pair too, as they are on the
same machine.  So nothing in the bucket can be trusted, nor what that
builder has in its store.

1. Stop the timer on every builder (`systemctl --user disable --now
   cache-upload.timer`), and replace the bucket's key pair in Cloudflare.
2. Delete everything in the bucket but `seeds/`, which every build starts
   from.  The seeds are pinned by hash.
3. Make a new key under a new name (`bunix-cache-2`).  Put its public half
   in `src/bunix/files/nix/bunix-builder.conf` in place of the old one, and
   its name in `tools/cache-upload.sh`; release that.
4. On each machine that reads the cache, with that release:
   `run0 rm /etc/nix/bunix-builder.conf`, then
   `bunix tools add nix --builder`.  Without the `rm`, the command leaves
   the old file as it is, and **the machine still trusts the old key**.
   What it took from the cache since the key got out is still in its
   store.
5. On a builder with an empty store: the new keys, no `~/cache-uploads`,
   and the timer again.
