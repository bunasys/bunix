# The build cache

https://bunix-cache.bunasys.com has what the builders have built, so that
another machine downloads it instead of building it for hours.  It is a
Nix binary cache in a Cloudflare R2 bucket, `bunix-cache`.  A machine
reads it once it is set up with `bunix tools add nix --builder`
(`docs/tools.md`), and takes from it only what bunix's key has signed.

Two machines fill it, so that neither can do it alone:

1. **A builder uploads**, unsigned (`tools/cache-upload.sh`, on a timer).
   It never has the key.
2. **A person signs**, from the machine they sit at
   (`tools/cache-sign.sh`).  A path is signed only if the cache has it
   as the builder built it.  The key is in 1Password ("bunix cache
   signing key"), and in no file.

## A builder

A machine set up with `bunix tools add nix --builder`, with the bucket's
key pair as the profile `bunix-cache` in `~/.aws/credentials`.  From a
checkout, on the builder:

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
not pushed yet goes up too**, a security fix under embargo for one.  Stop
the timer for that.  `journalctl --user -u cache-upload` says what it did.

The aarch64 builder (`tools/nix-builder/lima.yaml`) is not set up this
way yet: Debian's Nix cannot write to S3.

## Signing

On a Mac with Nix, jq and 1Password's `op`, signed in, and the same
profile in `~/.aws/credentials`:

```
tools/cache-sign.sh khaled@reenas-bunix.local
```

It reads the builder's `~/cache-uploads`.  Sign soon after a build: a
machine that asks for a path before it is signed remembers it as unsigned
for 30 days, and builds it itself.  To make it ask again, on that machine:

```
run0 sh -c 'rm -f /root/.cache/nix/binary-cache-v*.sqlite*'
```

## What is not signed

The script names each path it leaves out, signs the rest, and fails.

- **different**: the cache has other contents under that name than the
  builder.  Either somebody else wrote to the bucket, or the package was
  built twice before it was signed, and is not the same each time: the
  x86_64 kernel is not, as each build makes its own key for its modules.
  Nix does not upload over what is there.  Once you know which it is,
  delete `<hash>.narinfo` (the hash that starts the path's name) in the
  bucket, and the path's line in the builder's `~/cache-uploads`.  The
  timer uploads it again.
- **missing**: the cache lost it.  Delete its line in `~/cache-uploads`.
- **gone**: the builder's garbage collector took it.  The timer takes it
  off the list.
