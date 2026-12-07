# bunix seeds

`bunix-seed-aarch64.tar.xz` and `bunix-seed-x86_64.tar.xz` are what the
Nix store of each architecture starts from, before anything in it is
built: a static gcc, binutils and glibc, with bash and the usual tools.
They are downloaded by `nix/bootstrap/seed.nix` in
https://github.com/bunasys/bunix, which pins each by the sha256 of what
it unpacks to.  Nothing of a bunix system is made of them: they build
the toolchain that builds the system (`docs/nix-bootstrap.md`).

## Their source

Each seed was built from the upstream release tarballs below, unchanged
but for the few lines its script edits, by that script at this commit of
https://github.com/bunasys/bunix:

| Seed | Script | Commit |
|---|---|---|
| `bunix-seed-aarch64.tar.xz` | `tools/aarch64-seed.sh` | [`2f24172`](https://github.com/bunasys/bunix/blob/2f24172/tools/aarch64-seed.sh) |
| `bunix-seed-x86_64.tar.xz` | `tools/seed.sh x86_64` | [`ff53ab0`](https://github.com/bunasys/bunix/blob/ff53ab0/tools/seed.sh) |

The script is the rest of the source: how each package was configured
and built, and its edits (`sed` lines), which are:

- gcc: 64-bit libraries go in `lib`, not `lib64`;
- gcc: libgcc and libstdc++ are built for POSIX threads
  (`gthr-posix.h`);
- gawk: its awk profile scripts (`extras`) are not installed;
- gzip: `<signal.h>` is included before `gzip.h`, so that it builds on
  aarch64.

The script lists every tarball by its sha256, and checks each as it
downloads it:

| Package | Version | Licence | Source |
|---|---|---|---|
| binutils | 2.47 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/binutils/binutils-2.47.tar.xz |
| gcc | 16.2.0 | GPL-3.0-or-later, with the GCC Runtime Library Exception | https://mirrors.kernel.org/gnu/gcc/gcc-16.2.0/gcc-16.2.0.tar.xz |
| gmp | 6.3.0 | LGPL-3.0-or-later or GPL-2.0-or-later | https://mirrors.kernel.org/gnu/gmp/gmp-6.3.0.tar.xz |
| mpfr | 4.2.2 | LGPL-3.0-or-later | https://mirrors.kernel.org/gnu/mpfr/mpfr-4.2.2.tar.xz |
| mpc | 1.4.1 | LGPL-3.0-or-later | https://mirrors.kernel.org/gnu/mpc/mpc-1.4.1.tar.xz |
| glibc | 2.44 | LGPL-2.1-or-later | https://mirrors.kernel.org/gnu/glibc/glibc-2.44.tar.xz |
| Linux (its user-space headers) | 6.18.52 | GPL-2.0 WITH Linux-syscall-note | https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.18.52.tar.xz |
| bash | 5.3 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/bash/bash-5.3.tar.gz |
| coreutils | 9.12 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/coreutils/coreutils-9.12.tar.xz |
| sed | 4.10 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/sed/sed-4.10.tar.xz |
| gawk | 5.3.2 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/gawk/gawk-5.3.2.tar.xz |
| grep | 3.12 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/grep/grep-3.12.tar.xz |
| tar | 1.35 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/tar/tar-1.35.tar.xz |
| xz | 5.8.4 | 0BSD, and GPL for some of its scripts | https://github.com/tukaani-project/xz/releases/download/v5.8.4/xz-5.8.4.tar.xz |
| gzip | 1.15 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/gzip/gzip-1.15.tar.xz |
| patch | 2.8.1 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/patch/patch-2.8.1.tar.xz |
| findutils | 4.11.0 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/findutils/findutils-4.11.0.tar.xz |
| diffutils | 3.12 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/diffutils/diffutils-3.12.tar.xz |
| make | 4.4.1 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/make/make-4.4.1.tar.gz |
| bison | 3.8.2 | GPL-3.0-or-later | https://mirrors.kernel.org/gnu/bison/bison-3.8.2.tar.xz |

bison is used while building, and is not in the seeds.

## Making one again

On an x86_64 bunix machine with the gcc extension, in a clone of the
repository at the commit above:

```
bunix ext enable gcc
tools/seed.sh x86_64        # or, at 2f24172: tools/aarch64-seed.sh
```

The tarball comes out the same on every run at the same path: its file
times and owners are fixed, and everything is stripped.
