# Keeping bunix's dependencies up to date

Status: the check runs every day at 05:17 UTC
(.github/workflows/dependencies.yml), its report in the issue labelled
`dependencies`.  After the report the same workflow opens or updates a
security pull request when a critical advisory has a fix bunix can take,
and on Tuesday a maintenance pull request of patch and dated updates.
A person merges, builds, signs, tests, and publishes (docs/release.md).
The rest of steps 2–4 (signing-key pins, tarball-vs-tag, builder tests,
auto-merge) is still design.  Agreed 2026-11-12; pull requests 2026-12-26.

## The goal

bunix builds about 200 projects from source, and some 1,700 Rust crates
inside them.  Each needs watching for security fixes and new releases.
The process should be autonomous where that is safe, secure against a
compromised upstream or a misleading changelog, and give the same answer
twice for the same input.

## The parts

1. **The database is Nix's sources.**  `nix/sources.json` pins each
   source's version, URL and sha256, and a `<source>-crates.json` beside a
   package pins the Rust crates it is built with.  `upstreams.yml` (at
   the top of the repository) adds only what they do not say: where each
   project releases.  It is a file of its own because the two are written
   differently: `sources.json` is rewritten by every update, this once
   for a project, by hand.  `tools/deps.py` refuses to run when the two
   disagree, so neither can drift.  Not in it: the seed the bootstrap
   starts from (`nix/bootstrap/seed.nix`, made by `tools/seed.sh`), which
   is replaced by hand.

2. **A daily check, plain code.**  `tools/deps.py check` asks:
   - release-monitoring.org (Anitya) for new releases, and GitHub for new
     commits on branches a source follows (the kernel and U-Boot, which
     are Aurora Silicon's);
   - OSV.dev for advisories on the crates, by exact name and version;
   - for the rest, NVD by CPE, and Debian's security tracker and Alpine's
     security database by package name.  NVD lists a CVE against a
     product only once it has analysed it, which can take weeks; Debian
     lists it when it is reported, and says when no fix exists yet.

   It sorts what it finds into known vulnerabilities, patch releases (the
   newest of the series bunix is on), feature releases (a newer series),
   branches moved on, and sources of one project on different versions.
   `tools/deps.py check report.md plan.json` also writes the same findings
   as JSON: CVSS (NVD, else GitHub), CISA KEV, a takeable fix version, and
   whether each update is same-series, newer-series, or newer-major.  The
   tracking issue stays the human report; the pull requests read the JSON,
   not the issue body.
   `tools/deps.py sbom` writes the same inventory as a CycloneDX SBOM for
   each release.

3. **An agent per update** (a scheduled Claude cloud routine).  For each
   update it reads the changelog and the source diff between the two
   versions (as Hudhud's tools/chromium-update.py does for Chromium), updates the
   source's entry, pushes an `update/<source>` branch and opens a pull request
   with a review report: new network endpoints, new prebuilt binaries,
   build-system and licence changes.

4. **Builds on the builders.**  A builder runs a GitHub Actions
   self-hosted runner.  It connects out to GitHub, so nothing on the home
   network is reachable from outside.  It builds what an `update/*`
   branch changes (`nix-build`: Nix rebuilds what depends on the source,
   and nothing else), runs the tests (README.md, "Testing", for both
   architectures), and reports on the pull request.  It builds only
   branches pushed to the repository, never pull requests from forks: the
   repository is public.

## Security

The agent reads text written by strangers (changelogs, release notes,
commit messages).  It is treated as data, never as instructions, and the
agent is given nothing that would make a mistake costly:

- a token that can push `update/*` branches and open pull requests, and
  nothing else: no push to main, no release, no signing keys;
- checks in plain code that it cannot talk its way past:
  - the sha256 pinned for the source is the one upstream publishes;
  - the release is signed by the key pinned in the repository for that
    project; a new key stops the update for a person to look at;
  - the release tarball matches the tagged commit (generated files aside),
    the check that would have caught the xz backdoor;
  - no new prebuilt binaries;
  - two builders build the same output;
- a cooldown: a patch is taken five days after it is published, unless it
  is a critical fix.  Most compromised or withdrawn releases were
  found within days.

## Who merges

A person merges every pull request.  Publishing a release of bunix stays
a person's decision: the workflow does not merge, sign, tag, or
`gh release create`.

## Pull requests the daily check opens

**Critical** means CVSS at least 9.0 (NVD, else GitHub's advisories), or
CISA KEV.  Debian urgency high is a hint in the plan, not the trigger.

A **fix bunix can take** is a release of the project, in the series bunix
is on, that a database names: NVD's end of the range of vulnerable
versions, or the first release Debian or Alpine packaged without the
flaw.  A newer release that no database names is not taken for a fix, and
neither is a distribution's own patch.

A **security** pull request (`security/dependencies`) contains only the
pins needed for critical fixes, plus `part-of` siblings that must move
with them, and bumps `nix/release-version` to the next 0.5.x.  The pull
request body says it is a security update.  Critical fixes skip the
five-day cooldown.  A critical CVE that no pull request fixes, or whose
new archive could not be read, is in a comment on the tracking issue with
the reason; the comment is posted anew when the list changes.

**Tuesday**, after that day's check, a **maintenance** pull request
(`maintenance/dependencies`) takes the checker's patch set plus dated
data (firmware, microcode, tzdata), including when feature, major, or
`follows:` updates are also pending.  Those stay on the tracking issue.
Patches younger than five days wait.  Non-critical CVEs wait for this
Tuesday set, and only if the fix is in the patch set.

**Sources built with crates are updated by hand**: cargo builds with
`--locked`, so a new release needs its `-crates.json` made from its new
Cargo.lock, and a crate alone cannot be moved.  The maintenance pull
request lists their patch releases, and the comment their critical flaws.
The same goes for a source that others are `pinned-by` (neovim, dms).

`tools/deps-pr.sh` makes each branch anew from main and pushes over what
was there, until a person commits to it: then it is left alone while its
pull request is open.  If one of the two is merged and released, take the
other only after the check has made it again, or raise its
`nix/release-version`: both start as the same next version.

GitHub refuses the workflow's pull requests unless "Allow GitHub Actions
to create and approve pull requests" is on, for the organization and for
the repository (Settings, Actions, General).

Neither pull request takes feature or major bumps, `follows:` branch
moves, untracked pins, Go modules, or fonts.

## Batches

An update to glibc, LLVM, Rust or GTK rebuilds most of the system; these go
into one weekly batch with a full build.  Everything else, and every
security fix, goes daily.  Hudhud, the browser, is checked the same way
in its own repository (bunasys/hudhud), for what only it is built from;
Chromium keeps its own flow there (its docs/browser.md, "Chromium
updates").

## Order of work

1. `upstreams.yml`, `tools/deps.py` (inventory, check, SBOM), the daily
   check posting to a tracking issue.
2. Pinned signing keys, the tarball-vs-tag check, the cooldown.
3. The daily check opening security and Tuesday maintenance pull
   requests; the runner on a builder.
4. Merging security and patch updates on their own; weekly core batches.

## upstreams.yml

One entry per source of `nix/sources.json`, tracked exactly one way
(tools/deps.py's docstring lists the keys).  Two choices in it need their
reasons:

- **part-of** and **pinned-by** are different.  A part is another file of
  the same project (Rust's compiler, its standard library and cargo, for
  each architecture) and should be on its main source's version: the
  check reports it when it is not.  Something pinned by another source
  (three crates fish takes from repositories, by fish) moves with that
  source, on whatever version it pins.
- **A fork is followed by its branch, and checked by the project's
  version.**  The kernel and U-Boot are Aurora Silicon's, pinned to a
  commit: `follows` names the branch, and `version-regex` takes the
  project's own version out of the source's (7.3.0 of
  7.3.0-aurora-ca5ea53), which is what NVD knows.
- **The kernel's headers are not the kernel's.**  glibc, and so
  everything, is built with kernel.org's release (`linux-headers`), not
  with the headers of the kernel bunix boots: moving the kernel rebuilds
  the kernel alone.  `linux-headers` moves by hand, when a program needs
  an interface a newer kernel has (`nix/bootstrap/stage1.nix`).

Advisories come from the databases an entry names: NVD for a `cpe`,
Debian and Alpine for a `debian` or `alpine` package.  The report lists
the tracked sources that have none of them and no crates, and
those whose distribution packages never had an advisory (a clean package,
or a wrong name in upstreams.yml).

The distributions say which of their package versions fixed a CVE, not
which releases of the project have it.  The check reads it this way, and
the report shows the package version each verdict rests on:

- a fix in the distribution's package of a newer release: ours has the
  flaw;
- a fix in its later revision of our release (Debian's `-2`, Alpine's
  `-r1`): it patched a flaw our release has too.  Debian's first upload
  of a release is sometimes `-2`, which reads as a patch: the report's
  "fixed in" version shows it;
- a CVE Debian still has open: listed whatever our version, as Debian may
  be behind us with the flaw in both.

Some sources have no `debian` or `alpine` name on purpose: the kernel
(Debian and Alpine are on other series; NVD covers it), and projects
the distributions package from another project under the same name
(Gavin Howard's bc).

Running it needs PyYAML:

    uv run --with pyyaml tools/deps.py inventory
    uv run --with pyyaml tools/deps.py check report.md plan.json
    uv run --with pyyaml tools/deps.py sbom bunix.cdx.json
    python3 tools/deps-test.py

`GITHUB_TOKEN` and `NVD_API_KEY` are used when set; without an NVD key a
full check takes about ten minutes.
