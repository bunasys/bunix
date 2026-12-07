# The Nix store's own start: a seed and two stages

How bunix's toolchain comes into a Nix store that has nothing in it:
`nix/bootstrap/`, and the seed it starts from, `tools/seed.sh`.  What is
built with it, the system in `/usr`, is in `docs/nix-usr-system.md`.

## The principles

- **Everything from source, ours.**  No nixpkgs, no binary cache.  The
  only programs that enter the store without being built in it are the
  seed's, once; everything after is built from source by derivations in
  this repository.
- **The seed leaves.**  Stage 1's glibc, binutils and gcc, and every
  package of stage 2, may not depend on the seed (`mustNotDependOn`): the
  build fails if the seed's store path is in what they need.  Nothing of
  the system depends on it.
- **Pinned and fixed-output.**  Every download is a fixed-output
  derivation with its sha256 (`nix/fetch.nix`, `nix/sources.json`).  No
  substituters: the store fills only from our own builds.
- **Nix is the builder's.**  The builders run a Nix they did not build:
  Debian's package in the aarch64 VM (`tools/nix-builder/lima.yaml`), and
  upstream's static `nix` on the x86_64 machine
  (`tools/nix-builder/home-store/nix.conf`).  Nothing of it enters the
  store.  On a bunix machine it is `bunix tools add nix`'s, with the two
  settings `docs/tools.md` gives ("Building bunix with it").

## The shape

```
seed      gcc, binutils, glibc, bash and    tools/seed.sh, outside Nix:
          the usual tools, all static       cross-compiled on an x86_64 bunix machine
stage 1   glibc, binutils, gcc              built by the seed's gcc
stage 2   bash, make, tar, ...              built by stage 1's gcc, with the seed's tools
then      the system's toolchain, in /usr   built by stage 1's gcc, with stage 2's tools
```

Each stage is one file: `seed.nix`, `stage1.nix`, `stage2.nix`.  Each
architecture, aarch64 and x86_64, has a seed of its own and goes through
the same stages.

## The seed

`tools/seed.sh aarch64` (or `x86_64`) builds it on an x86_64 bunix
machine with the gcc extension, with bunix's own gcc, as a cross build in two parts: a cross
toolchain (binutils, gcc, glibc), then the programs that run on the
target, linked with it.  The x86_64 seed is a cross build too: its
triplet (`x86_64-bunix-linux-gnu`) differs from the machine's in the
vendor field, which is enough for every configure to treat it as another
machine's and not look in this one's `/usr`.

It differs from a toolchain anyone would use in two ways, both because a
Nix build starts with nothing but `/nix/store`, at a path not known until
the seed is unpacked:

- every program is statically linked: there is no loader to find;
- gcc and ld have their sysroot (glibc and the kernel's headers) inside
  their prefix, so both look for headers and libraries relative to where
  they are, wherever that is.

It has gcc 16.2 (C and C++), binutils 2.47, glibc 2.44, and bash,
coreutils, sed, grep, gawk, findutils, diffutils, make, patch, tar, gzip
and xz.  No m4, bison or Python: stage 1 builds what it needs of them.
The sources are the same versions and checksums as `nix/sources.json`.
The tarball is the same on every run at the same path: its file times
are fixed, and its owners, and everything is stripped.

`nix/bootstrap/seed.nix` pins each architecture's tarball by the sha256
of what it unpacks to, and gives its url: bunix's cache bucket,
https://bunix-cache.bunasys.com/seeds/, where each seed is published
beside a README (`nix/bootstrap/seed-README.md`) that says which
commit's script built it, from which sources.  A published seed is
fixed for good: making it again with a single byte changed would change
every path in the store.  It is the one download Nix makes while
evaluating, as nothing in the store could unpack a tarball before it.  `nix/bootstrap/sh.nix` copies the seed's bash into a
store path of its own, which the builder's `nix.conf` gives every build
as `/bin/sh`.

`nix/tests/seed-hello` checks that the seed compiles C and C++ programs,
static and dynamic, inside a Nix build, and that they run.

## Stage 1: glibc, binutils and gcc in the store

`nix/bootstrap/stage1.nix`, built by the seed:

```
linuxHeaders ─┐
m4 ─ bison ───┼─ glibc ─┬─ binutils ─┐
python ───────┘         └────────────┴─ gcc
```

- The kernel's headers are kernel.org's release, not the kernel bunix
  boots: glibc, and so everything, is built with them, so a new kernel
  rebuilds the kernel alone.
- m4, bison and Python are what glibc's build needs and the seed does
  not have.  They are linked with the seed, and not used after this
  stage.
- gcc is told where glibc is in the store, its headers
  (`--with-native-system-header-dir`), its start files and its loader,
  so that a plain `gcc hello.c` gives a program that runs, with no flags
  and no wrapper.
- binutils and gcc are static programs, as the seed's are; gcc's own
  libgcc and libstdc++ are static only.  So this gcc cannot link a shared
  library written in C++, which stage 2 and the system's toolchain do not
  need.

`nix/tests/stage1-hello` checks that stage 1's gcc builds C and C++
programs for stage 1's glibc with no flags, and that nothing of the seed
is in them.

## Stage 2: the tools a build runs

`nix/bootstrap/stage2.nix`: bash, coreutils, diffutils, findutils, gawk,
grep, gzip, make, patch, sed, tar, xz, m4, bison and Python, built by
stage 1's gcc for stage 1's glibc.  The seed's tools are on PATH for the
last time.  A configure script that finds a program such as `sort` there
would write the seed's path into what it installs, so those packages are
told the program's plain name.

`nix/tests/stage2-hello` builds a small package with stage 2's tools and
stage 1's compiler, and nothing of the seed's but `/bin/sh`.

## After the bootstrap

The system's own toolchain, glibc, binutils and gcc for `/usr`
(`nix/toolchain.nix`), is built by stage 1's gcc with stage 2's tools,
and everything after by that toolchain (`docs/nix-usr-system.md`, "The
chain").  `nix/tests/usr-build-environment` builds glibc again with the
system's own compiler and tools alone, and checks that it comes out the
same, file for file.
