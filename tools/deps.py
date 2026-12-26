#!/usr/bin/env python3
r"""bunix's dependencies: what bunix is built from, and whether each source
is out of date or has known vulnerabilities (docs/dependencies.md).

    tools/deps.py inventory [out]   one line per source: version, how it is tracked
    tools/deps.py check [report] [plan]
                                    new releases and advisories, as Markdown;
                                    plan is the same findings as JSON, for the
                                    security and maintenance pull requests
    tools/deps.py sbom [out]        CycloneDX software bill of materials
    tools/deps.py apply security|maintenance plan
                                    rewrite the pins such a pull request takes,
                                    and nix/release-version; what was written
                                    and what was not, as JSON

Nix's sources are the database: nix/sources.json pins each one's version,
URL and sha256, and a <source>-crates.json beside the package that uses
it pins the Rust crates it is built with.  What they do not say is where
each project releases, so upstreams.yml (at the top of the repository)
names it for every source.  It is a file of its own because the two are
written differently: sources.json has what a build needs and is rewritten
by every update; this is written once for a project, by hand.

Each entry is tracked exactly one way:

    anitya: 5303                   release-monitoring.org project id
    github: gavinhoward/bc         the project's newest GitHub release
    follows: aurora-silicon/u-boot@aurora-wip
                                   pinned to a commit of this branch, which
                                   its URL names
    part-of: rustc-x86_64-linux    another file of that source's project,
                                   meant to be on its version (the same
                                   release for the other architecture)
    pinned-by: fish                pinned by that source's project, and
                                   moved with it
    untracked: <why>               replaced by hand

and may also have:

    cpe: a:zlib:zlib               NVD's part:vendor:product, for advisories:
                                   a for an application, o for an operating
                                   system; a list when NVD files them under
                                   several vendors
    debian: glib2.0                the project's Debian source package and
    alpine: glib                   Alpine package, for their advisories
    version-regex: ([\d.]+)-aurora
                                   one group: the project's own version,
                                   when the source's says more (a fork's
                                   name and commit after it)

Every command first checks that upstreams.yml and the sources agree, and
stops if they do not.

check asks release-monitoring.org (Anitya) or GitHub for new releases,
GitHub for new commits on followed branches, OSV.dev for advisories on the
Rust crates, NVD for advisories by CPE, and Debian's and Alpine's security
data by package.  Debian lists a CVE against a package when it is reported,
NVD only once it has analysed it, weeks later; Alpine lists the CVEs its
updates fixed.  GITHUB_TOKEN and NVD_API_KEY are used when set (NVD allows
5 requests in 30 seconds without a key, so a full check then takes about
ten minutes; a key NVD refuses is reported, and the check goes on without
it).  Needs PyYAML: uv run --with pyyaml tools/deps.py.

The report is read by people and by an agent, and much of it comes from
outside: version strings are checked against a strict pattern before they
are written, and written as code.
"""

import functools
import hashlib
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, timedelta
from pathlib import Path

import yaml

REPO = Path(__file__).resolve().parent.parent
UPSTREAMS = REPO / "upstreams.yml"
SOURCES = REPO / "nix" / "sources.json"
CRATES_SUFFIX = "-crates.json"
# This repository's own code that is built with crates: no source in
# nix/sources.json, but its crates are checked as any source's are.  Each
# with its version, as its Cargo.toml has it (and the .nix that builds it).
# upstreams.yml has it as untracked.  None now: Hudhud's Shields was the
# one, and is in Hudhud's repository (bunasys/hudhud) with its check.
OWN_CODE = {}

TRACKING_KEYS = ("anitya", "github", "follows", "part-of", "pinned-by", "untracked")
ADVISORY_KEYS = ("cpe", "debian", "alpine")
OTHER_KEYS = ADVISORY_KEYS + ("version-regex",)

# (not the first 40 of a longer run of such digits, as a file's path at
# pythonhosted.org has)
COMMIT = re.compile(r"(?<![0-9a-f])[0-9a-f]{40}(?![0-9a-f])")
SHA256 = re.compile(r"[0-9a-f]{64}")
# What a version from outside may look like before it goes into the report
SAFE_VERSION = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+~-]{0,63}")
CPE = re.compile(r"[aoh]:[a-z0-9_.\-]+:[a-z0-9_.+\-]+")
PACKAGE_NAME = re.compile(r"[a-z0-9][a-z0-9.+_-]*")
CVE_ID = re.compile(r"CVE-\d{4}-\d{4,}")
# A Debian or Alpine package version, as it may go into the report
DISTRIBUTION_VERSION = re.compile(r"[0-9][A-Za-z0-9.:+~_-]{0,63}")
# Debian's first package of a release: revision 1 (1~exp1 in experimental),
# 0.1 when not by its maintainer, none for a package of Debian's own
DEBIAN_FIRST_REVISION = re.compile(r"|1(~\S*)?|0\.1")
# Critical: CVSS at least this, or CISA's Known Exploited Vulnerabilities.
CRITICAL_CVSS = 9.0
# A patch is taken this many days after it is published, unless it is a
# critical fix (docs/dependencies.md).
COOLDOWN_DAYS = 5
RELEASE_VERSION = REPO / "nix" / "release-version"
PYPI_PROJECT = {
    "python-markupsafe": "markupsafe",
    "python-jinja2": "jinja2",
    "python-mako": "mako",
    "python-packaging": "packaging",
    "python-pefile": "pefile",
    "python-pyelftools": "pyelftools",
    "python-pyparsing": "pyparsing",
    "python-pyyaml": "pyyaml",
}


# --- The network -----------------------------------------------------------

def http_json(url, data=None, headers=None):
    """GET (or POST data) and decode JSON, waiting and retrying when the
    service says it is busy: NVD answers 403 when it is asked too often."""
    for attempt in range(4):
        request = urllib.request.Request(url, data=data, headers=headers or {})
        request.add_header("User-Agent", "bunix-deps (https://github.com/bunasys/bunix)")
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                return json.load(response)
        except urllib.error.HTTPError as error:
            is_busy = error.code in (403, 429, 502, 503, 504)
            if not is_busy or attempt == 3:
                raise
            time.sleep(int(error.headers.get("Retry-After") or 30 * (attempt + 1)))


def github_headers():
    token = os.environ.get("GITHUB_TOKEN")
    return {"Authorization": f"Bearer {token}"} if token else {}


# --- upstreams.yml and the sources -----------------------------------------

def load_upstreams():
    """upstreams.yml, every entry a dict and every cpe a list."""
    upstreams = yaml.safe_load(UPSTREAMS.read_text()) or {}
    for name, entry in upstreams.items():
        entry = entry or {}
        if isinstance(entry.get("cpe"), str):
            entry["cpe"] = [entry["cpe"]]
        upstreams[name] = entry
    return upstreams


def project_version(version, entry):
    """The project's own version of a source: the source's, or the part of
    it the entry's version-regex takes; None when that finds nothing, or
    is not a regex of one group (disagreements says so)."""
    regex = entry.get("version-regex")
    if not regex:
        return version
    if re.compile(regex).groups != 1:
        return None
    match = re.search(regex, version)
    return match.group(1) if match else None


def read_crates():
    """{source: [(name, version)]} from every list of crates under nix/:
    <source>-crates.json, beside the package it is for.  All of them are
    crates.io's: one from a repository is a source of its own."""
    crates = {}
    for path in sorted((REPO / "nix").rglob("*" + CRATES_SUFFIX)):
        source = path.name[:-len(CRATES_SUFFIX)]
        crates[source] = [(crate["name"], crate["version"]) for crate in json.loads(path.read_text())]
    return crates


def read_sources(upstreams, crates):
    """{source: {"version", "commit", "url", "sha256", "crates"}} for every
    source of nix/sources.json.  The version is the project's own
    (project_version), which is what its releases and advisories are
    known by; the commit is the one the URL names, for an archive of a
    commit; the crates are those pinned for it."""
    sources = {}
    for name, pin in json.loads(SOURCES.read_text()).items():
        commit = COMMIT.search(pin["url"])
        sha256 = pin["sha256"]
        sources[name] = {"version": project_version(pin["version"], upstreams.get(name) or {}),
                         "commit": commit.group(0) if commit else None,
                         "url": pin["url"], "crates": crates.get(name, []),
                         "sha256": sha256 if SHA256.fullmatch(sha256) else None}
    for name, version in OWN_CODE.items():
        sources[name] = {"version": version, "commit": None, "url": None,
                         "crates": crates.get(name, []), "sha256": None}
    return sources


def disagreements(sources, upstreams, crates):
    """What keeps upstreams.yml from describing the sources as they are."""
    problems = []
    for name in sorted(set(crates) - set(sources)):
        problems.append(f"{name}{CRATES_SUFFIX}: a list of crates for no source of nix/sources.json")
    for name in sorted(set(sources) - set(upstreams)):
        problems.append(f"{name}: a source ({sources[name]['url']}) that is not in upstreams.yml")
    for name in sorted(set(upstreams) - set(sources)):
        problems.append(f"{name}: in upstreams.yml but no source (removed or renamed?)")
    for name in sorted(set(upstreams) & set(sources)):
        entry, version = upstreams[name], sources[name]["version"]
        ways = [key for key in TRACKING_KEYS if key in entry]
        unknown_keys = sorted(set(entry) - set(TRACKING_KEYS) - set(OTHER_KEYS))
        if len(ways) != 1:
            problems.append(f"{name}: needs exactly one of {', '.join(TRACKING_KEYS)}")
        if unknown_keys:
            problems.append(f"{name}: unknown keys {', '.join(unknown_keys)}")
        for key in ("part-of", "pinned-by"):
            if key in entry and entry[key] not in sources:
                problems.append(f"{name}: {key} {entry[key]}, which is no source")
        regex = entry.get("version-regex")
        if regex and re.compile(regex).groups != 1:
            problems.append(f"{name}: version-regex needs exactly one group")
        if regex and not version:
            problems.append(f"{name}: its version-regex finds nothing in the source's version")
        if "follows" in entry and not sources[name]["commit"]:
            problems.append(f"{name}: follows a branch, but its URL names no commit")
        for cpe in entry.get("cpe", []):
            if not CPE.fullmatch(cpe):
                problems.append(f"{name}: cpe {cpe} is not part:vendor:product")
        for key in ("debian", "alpine"):
            if key in entry and not PACKAGE_NAME.fullmatch(str(entry[key])):
                problems.append(f"{name}: {key} {entry[key]} is not a package name")
    return problems


# --- New releases ----------------------------------------------------------

def series(version):
    """What a release must share with ours to be a patch release of it: the
    first two numbers (1.3 of 1.3.2; 10.6 of OpenSSH's 10.6p1).  Dated
    releases (tzdata 2026f, firmware 20261019, wireless-regdb 2026.09.03)
    are refreshed data: each is a patch release of the one before."""
    if re.match(r"(19|20)\d\d", version):
        return "dated"
    match = re.match(r"\d+(?:\.\d+)?", version)
    return match.group(0) if match else version


def anitya_releases(project_id):
    """(versions, {version: day published}) of a project's stable releases,
    newest first, from Anitya's HTTP API v2.  stable_versions is marked
    deprecated there in favour of version_details, but only it has the
    versions with the project's tag prefix taken off (1.4, not v1.4; 2.42,
    not glibc-2.42), as nix/sources.json has them.  The days are only in
    version_details, by tag: a version's day is that of the tag it ends."""
    answer = http_json(f"https://release-monitoring.org/api/v2/versions/?project_id={project_id}")
    versions = answer.get("stable_versions") or []
    published = {}
    for tag in answer.get("version_details") or []:
        for version in versions:
            prefix = tag["version"].removesuffix(version)
            # (11.4 is no tag of 1.4)
            is_tag_of_version = prefix != tag["version"] and not re.search(r"[\d.]$", prefix)
            if is_tag_of_version and tag.get("created_on"):
                published[version] = tag["created_on"][:10]
    return versions, published


def github_releases(repo):
    """A GitHub project's newest release, as anitya_releases has them."""
    release = http_json(f"https://api.github.com/repos/{repo}/releases/latest", headers=github_headers())
    version = release["tag_name"].removeprefix("v")
    return [version], {version: release["published_at"][:10]}


def newer_releases(version, versions):
    """Those of the project's versions (newest first) that are newer than
    ours, or None when ours is not among them."""
    # Strings of another form are left out (Anitya's glibc has an old
    # fedora/glibc-2.12.90-6)
    versions = [v for v in versions if SAFE_VERSION.fullmatch(v)]
    # a dated release may be written 2026-10-20 here and 20261020 there
    if version not in versions and version.replace("-", "") in versions:
        version = version.replace("-", "")
    # and a project may write a release's day after its version (json-c's
    # 0.19-20260627), where the source has the version alone
    with_its_day = [v for v in versions if re.fullmatch(re.escape(version) + r"-(19|20)\d{6}", v)]
    if version not in versions and with_its_day:
        version = with_its_day[0]
    if version not in versions:
        return None
    return versions[:versions.index(version)]


def release_findings(name, version, versions):
    """Findings for a source whose project released versions (newest
    first): the newest release of our own series, a patch, and a newer
    series, a feature release.  Both are reported: Go 1.26.11 is a fix
    that should not wait behind Go 1.27."""
    # Only the newest string being of another form needs a look, as it could
    # hide a release
    if versions and not SAFE_VERSION.fullmatch(versions[0]):
        return [("failures", f"`{name}`: the newest version string is of an unexpected form; "
                             "the project's data needs a look")]
    newer = newer_releases(version, versions)
    if newer is None:
        newest = [v for v in versions if SAFE_VERSION.fullmatch(v)][:3]
        return [("unknown", f"`{name}` `{version}`: not among the project's versions "
                            f"(newest `{'`, `'.join(newest)}`): check the mapping")]
    if not newer:
        return []
    findings = []
    same_series = [v for v in newer if series(v) == series(version)]
    if same_series:
        findings.append(("patch", f"`{name}` `{version}` → **`{same_series[0]}`**"))
    if series(newer[0]) != series(version):
        releases_note = f", {len(newer)} releases newer" if len(newer) > 1 else ""
        findings.append(("feature", f"`{name}` `{version}` → **`{newer[0]}`**{releases_note}"))
    return findings


def branch_findings(name, follows, pinned_commit):
    """Findings for a source pinned to a commit of a branch."""
    repo, _, branch = follows.partition("@")
    compare = http_json(f"https://api.github.com/repos/{repo}/compare/{pinned_commit}...{branch}",
                        headers=github_headers())
    # the comparison lists at most 250 commits: the branch's own head is asked for
    head = http_json(f"https://api.github.com/repos/{repo}/commits/{branch}", headers=github_headers())["sha"]
    if compare["status"] == "identical":
        return []
    if compare["status"] != "ahead":
        return [("behind", f"`{name}` `{pinned_commit[:10]}`: no longer on {follows} "
                           f"({compare['status']}); now `{head[:10]}`")]
    return [("behind", f"`{name}` `{pinned_commit[:10]}`: {follows} is {compare['ahead_by']} "
                       f"commits ahead, now `{head[:10]}`")]


# --- Advisories ------------------------------------------------------------

def osv_advisories(crates):
    """{(name, version): [advisory ids]} for the crates that have any."""
    found = {}
    crates = sorted(set(crates))
    for start in range(0, len(crates), 500):
        batch = crates[start:start + 500]
        queries = [{"package": {"ecosystem": "crates.io", "name": name}, "version": version}
                   for name, version in batch]
        answer = http_json("https://api.osv.dev/v1/querybatch",
                           data=json.dumps({"queries": queries}).encode(),
                           headers={"Content-Type": "application/json"})
        for package, result in zip(batch, answer["results"]):
            ids = [vulnerability["id"] for vulnerability in result.get("vulns") or []]
            if ids:
                found[package] = ids
    return found


def osv_vulnerability(advisory_id):
    """OSV's record of one advisory."""
    return http_json("https://api.osv.dev/v1/vulns/" + urllib.parse.quote(advisory_id))


def osv_fixed_versions(record, crate_name):
    """The versions of the crate that OSV says fixed the flaw, one for each
    range of versions that had it."""
    events = [event for affected in record.get("affected") or []
              if (affected.get("package") or {}).get("name") == crate_name
              for affected_range in affected.get("ranges") or []
              for event in affected_range.get("events") or []]
    fixed = [event["fixed"] for event in events if "fixed" in event]
    return [version for version in fixed if SAFE_VERSION.fullmatch(version)]


def cisa_kev_ids():
    """CVE ids in CISA's Known Exploited Vulnerabilities catalog."""
    catalog = http_json("https://www.cisa.gov/sites/default/files/feeds/"
                        "known_exploited_vulnerabilities.json")
    return {item["cveID"] for item in catalog["vulnerabilities"]}


def nvd_cve(cve_id):
    """NVD's record of one CVE, or None."""
    key = nvd_key()
    try:
        answer = http_json("https://services.nvd.nist.gov/rest/json/cves/2.0?cveId="
                           + urllib.parse.quote(cve_id), headers={"apiKey": key} if key else {})
    finally:
        # as nvd_advisories waits
        time.sleep(2 if key else 6.5)
    items = answer.get("vulnerabilities") or []
    return items[0] if items else None


def nvd_cve_cvss(cve_id):
    item = nvd_cve(cve_id)
    return nvd_cvss(item) if item else None


def github_cvss(advisory_id):
    """The CVSS score in GitHub's advisory database of a CVE or GHSA id, or
    None.  An advisory with only a severity gets the lowest score of it
    when that is critical: no other severity decides anything here."""
    query = "cve_id" if CVE_ID.fullmatch(advisory_id) else "ghsa_id"
    advisories = http_json(f"https://api.github.com/advisories?{query}={urllib.parse.quote(advisory_id)}",
                           headers=github_headers())
    if not advisories:
        return None
    scores = [(cvss or {}).get("score") for cvss in (advisories[0].get("cvss_severities") or {}).values()]
    # (0.0 is how GitHub writes that there is none)
    highest = max((score for score in scores if score), default=None)
    if highest is None and advisories[0].get("severity") == "critical":
        return CRITICAL_CVSS
    return highest


def advisory_cvss(ids):
    """(CVSS score or None, [errors]) of an advisory by all of its ids:
    NVD's score, else GitHub's."""
    cve_ids = [advisory_id for advisory_id in ids if CVE_ID.fullmatch(advisory_id)]
    ghsa_ids = [advisory_id for advisory_id in ids if advisory_id.startswith("GHSA-")]
    lookups = [(nvd_cve_cvss, cve_id) for cve_id in cve_ids]
    lookups += [(github_cvss, advisory_id) for advisory_id in cve_ids + ghsa_ids]
    errors = []
    for lookup, advisory_id in lookups:
        try:
            score = lookup(advisory_id)
        except Exception as error:
            errors.append(f"{advisory_id}: {str(error)[:120]}")
            continue
        if score is not None:
            return score, []
    return None, errors


def nvd_key():
    """NVD_API_KEY, without the spaces and line ends a pasted secret may
    carry, or None."""
    return os.environ.get("NVD_API_KEY", "").strip() or None


def nvd_refuses_key():
    """Whether NVD refuses NVD_API_KEY: it answers every request made with
    a key it does not accept (mistyped, or not yet activated from NVD's
    email) with 404, so the key is tried once before the check."""
    key = nvd_key()
    if not key:
        return False
    try:
        http_json("https://services.nvd.nist.gov/rest/json/cves/2.0?resultsPerPage=1",
                  headers={"apiKey": key})
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return True
        raise
    return False


def nvd_cvss(item):
    """The CVSS base score NVD published for this CVE, or None.  Prefers
    3.1, then 3.0, then 4.0, then 2."""
    metrics = item["cve"].get("metrics") or {}
    for key in ("cvssMetricV31", "cvssMetricV30", "cvssMetricV40", "cvssMetricV2"):
        if metrics.get(key):
            return float(metrics[key][0]["cvssData"]["baseScore"])
    return None


def nvd_vulnerable_ranges(item, cpe):
    """[(first version or "", fixed release)] NVD has for this product.  It
    has one for each series a project maintains: OpenSSL's 3.4.0 to 3.4.3,
    and 3.5.0 to 3.5.4."""
    matches = [match for configuration in item["cve"].get("configurations") or []
               for node in configuration.get("nodes") or []
               for match in node.get("cpeMatch") or []]
    return [(match.get("versionStartIncluding") or "", match["versionEndExcluding"]) for match in matches
            if match["vulnerable"] and match["criteria"].startswith(f"cpe:2.3:{cpe}:")
            and "versionEndExcluding" in match]


def nvd_fixed_release(item, cpe, version):
    """The release that ends the vulnerable range ours is in, or None."""
    for first, fixed_release in nvd_vulnerable_ranges(item, cpe):
        if compare_versions(first, version) <= 0 and compare_versions(version, fixed_release) < 0:
            return fixed_release
    return None


def nvd_says_fixed(item, cpe, version):
    """Whether NVD names a release of our own series as the fix, and ours is
    that one or later.  A distribution on a newer series cannot tell: its
    package was fixed with OpenSSL 3.6.2, and 3.5.6 had the fix too."""
    return any(series(fixed_release) == series(version) and compare_versions(version, fixed_release) >= 0
               for _, fixed_release in nvd_vulnerable_ranges(item, cpe))


def nvd_advisories(cpe, version):
    """{CVE id: (CVSS or None, fixed release or None)} for the CVEs NVD says
    affect this version of this product.  As NVD's CVE API documents it:
    cpeName names the version, and isVulnerable keeps the CVEs where it is
    the vulnerable product, not only what that runs on (Django on Python,
    Apache with OpenSSL).  Unlike a virtualMatchString, it also matches the
    CVEs NVD files against every version of the product."""
    key = nvd_key()
    headers = {"apiKey": key} if key else {}
    cpe_name = urllib.parse.quote(f"cpe:2.3:{cpe}:{version}")
    found, start = {}, 0
    while True:
        try:
            answer = http_json("https://services.nvd.nist.gov/rest/json/cves/2.0"
                               f"?cpeName={cpe_name}&isVulnerable&noRejected&startIndex={start}",
                               headers=headers)
        finally:
            # NVD allows 50 requests in 30 seconds with a key and 5 without,
            # and asks for a pause of several seconds between requests
            time.sleep(2 if key else 6.5)
        for item in answer.get("vulnerabilities", []):
            cve_id = item["cve"]["id"]
            if CVE_ID.fullmatch(cve_id):
                found[cve_id] = (nvd_cvss(item), nvd_fixed_release(item, cpe, version))
        start += answer["resultsPerPage"]
        if answer["resultsPerPage"] == 0 or start >= answer["totalResults"]:
            break
    return found


def compare_versions(ours, theirs):
    """-1, 0 or 1, as dpkg orders versions.  A version is read as runs of
    text and of digits: digits compare as numbers, text character by
    character, where ~ comes before anything, even the end of the text
    (1.0~rc1 before 1.0), and letters before other signs."""
    def rank(character):
        if character == "~":
            return -1
        if character == "":
            return 0
        if character.isalpha():
            return ord(character)
        return ord(character) + 256

    while ours or theirs:
        our_text, our_digits, ours = re.match(r"(\D*)(\d*)(.*)", ours).groups()
        their_text, their_digits, theirs = re.match(r"(\D*)(\d*)(.*)", theirs).groups()
        for index in range(max(len(our_text), len(their_text))):
            our_rank = rank(our_text[index] if index < len(our_text) else "")
            their_rank = rank(their_text[index] if index < len(their_text) else "")
            if our_rank != their_rank:
                return -1 if our_rank < their_rank else 1
        our_number, their_number = int(our_digits or 0), int(their_digits or 0)
        if our_number != their_number:
            return -1 if our_number < their_number else 1
    return 0


def still_affected(release, fixed_release, fixed_by_patch):
    """Whether our release still has a flaw a distribution fixed in its
    package of fixed_release: with a newer release, or with its own patch
    to that one (then the release itself still has it)."""
    order = compare_versions(release, fixed_release)
    return order < 0 or (order == 0 and fixed_by_patch)


def comparable_release(version):
    """Our version as the distributions write the project's release:
    json-c's tag date (0.19-20260627) and Swift's -RELEASE are only in the
    archive's name."""
    return re.sub(r"-(\d{8}|RELEASE)$", "", version)


def upstream_fix(release, fixed_release, fixed_by_patch):
    """The project's release that has the fix, as a distribution's package
    shows it, or None: a package with a patch of its own says nothing about
    the release it patches, and one of a snapshot (ncurses' 6.6+20251231)
    or a bundle (nodejs' 24.22.3+~cs24.19.2) is no release of the project."""
    is_release_of_project = "+" not in fixed_release and SAFE_VERSION.fullmatch(fixed_release)
    is_newer = compare_versions(release, fixed_release) < 0
    return fixed_release if is_release_of_project and is_newer and not fixed_by_patch else None


def fixed_note(distribution_version):
    """Where a distribution fixed a CVE, for the report: its package version
    says whether the fix came with a release or as its own patch, and in
    which series."""
    if not DISTRIBUTION_VERSION.fullmatch(distribution_version):
        return "fixed, in a version of an unexpected form"
    return f"fixed in {distribution_version}"


def debian_release(debian_version):
    """('1.3.2', '4') for '1:1.3.dfsg+really1.3.2-4': the project's release,
    without Debian's marks for a repacked or reverted archive, and Debian's
    revision of its package.  A snapshot's tail stays: ncurses'
    6.6+20251231 has patches 6.6 does not."""
    without_epoch = debian_version.split(":", 1)[-1]
    release, _, revision = without_epoch.rpartition("-")
    if not release:
        release, revision = without_epoch, ""
    release = release.split("+really")[-1]
    release = re.sub(r"[.+~](?:dfsg|ds|repack)\d*", "", release)
    return release, revision


def debian_advisories(cves, release):
    """[(CVE id, note, upstream_fix)] from Debian's security tracker entries
    for one source package, by Debian's unstable release.  An open CVE is listed
    whatever our version: Debian may be behind us (glibc 2.43 to our 2.44)
    with the flaw in both."""
    found = []
    for cve_id, cve in cves.items():
        unstable = (cve.get("releases") or {}).get("sid") or {}
        is_relevant = CVE_ID.fullmatch(cve_id) and unstable.get("urgency") != "unimportant"
        if not is_relevant:
            continue
        if unstable.get("status") in ("open", "undetermined"):
            debian_has = next(iter((unstable.get("repositories") or {}).values()), "")
            has_readable_version = DISTRIBUTION_VERSION.fullmatch(debian_has)
            found.append((cve_id, f"open in {debian_has}" if has_readable_version else "open", None))
            continue
        fixed_version = unstable.get("fixed_version") or ""
        # "0": Debian's package never had the flaw
        if fixed_version in ("", "0"):
            continue
        fixed_release, revision = debian_release(fixed_version)
        fixed_by_patch = not DEBIAN_FIRST_REVISION.fullmatch(revision)
        if still_affected(release, fixed_release, fixed_by_patch):
            found.append((cve_id, fixed_note(fixed_version),
                          upstream_fix(release, fixed_release, fixed_by_patch)))
    return found


def alpine_release(alpine_version):
    """('10.6p2', 1) for '10.6_p2-r1': the project's release, with Alpine's
    suffixes written so that they order as upstream's (_p2 after the
    release, _rc1 before it), and Alpine's own release of its package."""
    release, separator, package_release = alpine_version.rpartition("-r")
    if not separator or not package_release.isdigit():
        release, package_release = alpine_version, "0"
    release = release.replace("_p", "p")
    release = re.sub(r"_(rc|pre|alpha|beta)", r"~\1", release)
    return release, int(package_release)


def alpine_advisories(secfixes, release):
    """[(CVE id, note, upstream_fix)] from Alpine's security database entry
    for one package: the CVEs each of its package versions fixed.  Its release 1 or
    later of a project's release is its own patch to it."""
    found = []
    for fixed_version, entries in secfixes.items():
        # "0": Alpine's package never had the flaw
        if fixed_version == "0" or not isinstance(entries, list):
            continue
        fixed_release, package_release = alpine_release(fixed_version)
        fixed_by_patch = package_release > 0
        if not still_affected(release, fixed_release, fixed_by_patch):
            continue
        fix = upstream_fix(release, fixed_release, fixed_by_patch)
        for text in entries:
            found += [(cve_id, fixed_note(fixed_version), fix) for cve_id in CVE_ID.findall(str(text))]
    return found


def debian_tracker():
    """Debian's security tracker: {source package: {CVE id: ...}}, 90 MB."""
    return http_json("https://security-tracker.debian.org/tracker/data/json")


def alpine_secdb():
    """Alpine's security database: {package: secfixes}."""
    secdb = {}
    for repository in ("main", "community"):
        answer = http_json(f"https://secdb.alpinelinux.org/edge/{repository}.json")
        for package in answer["packages"]:
            secdb[package["pkg"]["name"]] = package["pkg"].get("secfixes") or {}
    return secdb


def year_and_number(cve_id):
    _, year, number = cve_id.split("-")
    return int(year), int(number)


def advisory_findings(name, version, entry, feeds):
    """([(section, line)], {CVE id: {"cvss", "fixed_releases"}}): the known
    vulnerabilities every database the entry names lists, merged by CVE,
    each with what the databases say about it.  feeds holds the
    distributions' data that could be read, by key."""
    findings = []
    cves = {}
    listed_by = {}  # CVE id: ["NVD", "Debian: fixed in 1.3.2-4", ...]

    def add(database, found):
        for cve_id, note, fixed_release in found:
            cve = cves.setdefault(cve_id, {"cvss": None, "fixed_releases": []})
            if fixed_release:
                cve["fixed_releases"].append(fixed_release)
            listed_by.setdefault(cve_id, []).append(f"{database}: {note}" if note else database)

    def failed(database, error):
        findings.append(("failures", f"`{name}`: {database}: {type(error).__name__}: {str(error)[:120]}"))

    for cpe in entry.get("cpe", []):
        try:
            nvd_found = nvd_advisories(cpe, version)
            add("NVD", [(cve_id, "", fixed_release) for cve_id, (_, fixed_release) in nvd_found.items()])
            for cve_id, (cvss, _) in nvd_found.items():
                cves[cve_id]["cvss"] = cvss
        except Exception as error:
            failed("NVD", error)

    # Both feeds list only packages that have had a CVE: a name they lack is
    # a clean package, or a wrong name
    release = comparable_release(version)
    unlisted = []
    debian_package = entry.get("debian")
    if debian_package and "debian" in feeds:
        if debian_package in feeds["debian"]:
            try:
                add("Debian", debian_advisories(feeds["debian"][debian_package], release))
            except Exception as error:
                failed("Debian", error)
        else:
            unlisted.append(f"Debian's `{debian_package}`")
    alpine_package = entry.get("alpine")
    if alpine_package and "alpine" in feeds:
        if alpine_package in feeds["alpine"]:
            try:
                add("Alpine", alpine_advisories(feeds["alpine"][alpine_package], release))
            except Exception as error:
                failed("Alpine", error)
        else:
            unlisted.append(f"Alpine's `{alpine_package}`")
    named_packages = [key for key in ("debian", "alpine") if key in entry]
    if not entry.get("cpe") and named_packages and len(unlisted) == len(named_packages):
        findings.append(("no-advisories", f"`{name}`: {' and '.join(unlisted)} never had one"))

    if not listed_by:
        return findings, cves
    newest_first = sorted(listed_by, key=year_and_number, reverse=True)
    listed = [f"{cve_id} ({'; '.join(sorted(listed_by[cve_id]))})" for cve_id in newest_first[:10]]
    more_note = f" and {len(newest_first) - 10} more" if len(newest_first) > 10 else ""
    findings.append(("security", f"`{name}` `{version}`: {', '.join(listed)}{more_note}"))
    return findings, cves


# --- Classification and pull-request selection -----------------------------

def series_kind(current, candidate):
    """same-series, newer-series, or newer-major: how candidate sits
    against current.  Dated versions are one series.  A newer major is a
    newer series whose first number is larger."""
    if series(current) == series(candidate):
        return "same-series"
    if series(current) == "dated":
        return "newer-series"
    current_major = re.match(r"\d+", current)
    candidate_major = re.match(r"\d+", candidate)
    if not current_major or not candidate_major:
        return "newer-series"
    is_newer_major = int(candidate_major.group(0)) > int(current_major.group(0))
    return "newer-major" if is_newer_major else "newer-series"


def is_critical(advisory):
    """CVSS >= 9.0, or CISA KEV.  Debian urgency is a hint only."""
    has_critical_score = advisory["cvss"] is not None and advisory["cvss"] >= CRITICAL_CVSS
    return advisory["kev"] or has_critical_score


def takeable_fix(version, fixed_releases, newer):
    """(release, None), or (None, why a person has to look): the oldest of
    the project's newer releases, in our series, that every database which
    names a fix in our series agrees has it.  A newer release that no
    database names is not taken for a fix: the flaw may be open in it."""
    if not fixed_releases:
        return None, "no database names a release that fixes it"
    in_our_series = [fixed for fixed in fixed_releases if series(fixed) == series(version)]
    if not in_our_series:
        return None, f"fixed in another series: {', '.join(sorted(set(fixed_releases)))}"
    with_fix = [release for release in newer
                if series(release) == series(version)
                and all(compare_versions(release, fixed) >= 0 for fixed in in_our_series)]
    if not with_fix:
        return None, f"fixed in {', '.join(sorted(set(in_our_series)))}, not among the project's releases"
    return with_fix[-1], None


def by_hand_reason(name, source, upstreams):
    """Why no pull request takes this source's updates, or None."""
    entry = upstreams[name]
    if source["crates"]:
        return "its list of crates has to follow its new Cargo.lock"
    if "follows" in entry:
        return "follows a branch"
    if "pinned-by" in entry:
        return f"pinned by {entry['pinned-by']}"
    if "untracked" in entry:
        return "replaced by hand"
    if any(other.get("pinned-by") == name for other in upstreams.values()):
        return "pins other sources, which have to move with it"
    return None


def with_part_of(pins, plan):
    """The pins, and every source that is part of one of them: they are
    files of the same release."""
    target = {pin["source"]: pin["to"] for pin in pins}
    parts = [{"source": part, "to": target[main], "part_of": main}
             for part, main in plan["part_of"].items() if main in target and part not in target]
    return pins + parts


def past_cooldown(published, today):
    return today - date.fromisoformat(published) >= timedelta(days=COOLDOWN_DAYS)


def select_security(plan):
    """The pins of a security pull request, and the critical advisories
    that are left to a person.  Critical fixes do not wait for the
    cooldown."""
    fixed_by_source, unfixed = {}, []
    for advisory in plan["advisories"]:
        if not is_critical(advisory):
            continue
        why = advisory["why_no_fix"] or plan["by_hand"].get(advisory["source"])
        if why:
            unfixed.append({"source": advisory["source"], "id": advisory["id"], "why": why})
            continue
        fixed_by_source.setdefault(advisory["source"], []).append(advisory)
    pins = []
    for source, advisories in fixed_by_source.items():
        fixes = [advisory["fix"] for advisory in advisories]
        pins.append({"source": source,
                     "to": max(fixes, key=functools.cmp_to_key(compare_versions)),
                     "ids": [advisory["id"] for advisory in advisories]})
    return {"pins": with_part_of(pins, plan), "left": [], "unfixed": unfixed}


def select_maintenance(plan, today):
    """The pins of a maintenance pull request: patch releases past the
    cooldown.  Those of sources updated by hand are left to a person."""
    pins, left = [], []
    for update in plan["updates"]:
        if update["kind"] != "same-series":
            continue
        source, release, published = update["source"], update["to"], update["published"]
        if published and not past_cooldown(published, today):
            continue
        why_left = plan["by_hand"].get(source) or (None if published else "the day it was published is not known")
        if why_left:
            left.append({"source": source, "to": release, "why": why_left})
            continue
        pins.append({"source": source, "to": release})
    return {"pins": with_part_of(pins, plan), "left": left, "unfixed": []}


def next_bunix_version(current):
    """The next 0.5.x (or whatever the last number is)."""
    parts = current.strip().split(".")
    parts[-1] = str(int(parts[-1]) + 1)
    return ".".join(parts)


def sqlite_autoconf_id(version):
    """3540100 for 3.54.1, as sqlite.org names the autoconf archive."""
    numbers = [int(part) for part in re.findall(r"\d+", version)]
    while len(numbers) < 3:
        numbers.append(0)
    major, minor, patch = numbers[:3]
    return f"{major}{minor:02d}{patch:02d}00"


def rewritten_urls(url, old, new, year):
    """Where the new version's archive may be: the same URL with the new
    version in place of the old.  Empty when the version is not in it."""
    if "sqlite-autoconf-" in url:
        rewritten = url.replace(sqlite_autoconf_id(old), sqlite_autoconf_id(new))
        # sqlite.org keeps an archive under the year it was released in
        in_this_year = re.sub(r"/20\d\d/", f"/{year}/", rewritten)
        return list(dict.fromkeys([rewritten, in_this_year])) if rewritten != url else []
    return [url.replace(old, new)] if old in url else []


def pypi_sdist(project, version):
    """(url, sha256) of a PyPI project's source archive: its URL has a
    hash in it, so the old one does not lead to it."""
    answer = http_json(f"https://pypi.org/pypi/{project}/{version}/json")
    for file in answer.get("urls") or []:
        if file.get("packagetype") == "sdist":
            return file["url"], file["digests"]["sha256"]
    raise ValueError(f"no source archive of {project} {version} at PyPI")


def download_sha256(url):
    request = urllib.request.Request(url, headers={"User-Agent": "bunix-deps (https://github.com/bunasys/bunix)"})
    digest = hashlib.sha256()
    with urllib.request.urlopen(request, timeout=120) as response:
        while True:
            chunk = response.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def debian_urgency_of(feeds, entry, cve_id):
    """Debian's own word for how urgent a CVE is, a hint in the plan."""
    package_cves = feeds.get("debian", {}).get(entry.get("debian")) or {}
    releases = package_cves.get(cve_id, {}).get("releases") or {}
    return releases.get("sid", {}).get("urgency")


# --- check -----------------------------------------------------------------

REPORT_SECTIONS = {
    "security": "Known vulnerabilities",
    "patch": "Patch releases",
    "feature": "Feature releases",
    "behind": "Behind their branch",
    "drifted": "Not on the version of the source they are part of",
    "unknown": "Versions the project's releases do not list",
    "no-advisories": "No advisory database, or only ones that never listed the project",
    "failures": "Could not check",
}


def check_source(name, source, entry, sources, feeds):
    """([(section, line)], updates, advisories) for one source: the
    report's lines, and the same releases and CVEs for the plan.  Each
    check runs on its own, so one service failing leaves the others'
    findings."""
    version = source["version"]
    findings, updates, cves = [], [], {}

    main = entry.get("part-of")
    main_version = sources[main]["version"] if main else None
    if main and version != main_version:
        findings.append(("drifted", f"`{name}` `{version}`, but `{main}` is `{main_version}`"))

    newer, published = [], {}
    try:
        if "follows" in entry:
            findings += branch_findings(name, entry["follows"], source["commit"])
        elif "anitya" in entry or "github" in entry:
            versions, published = (anitya_releases(entry["anitya"]) if "anitya" in entry
                                   else github_releases(entry["github"]))
            findings += release_findings(name, version, versions)
            newer = newer_releases(version, versions) or []
    except Exception as error:
        findings.append(("failures", f"`{name}`: new releases: {str(error)[:120]}"))

    newest_patch = next((v for v in newer if series(v) == series(version)), None)
    newest = newer[0] if newer else None
    for release in dict.fromkeys([newest_patch, newest]):
        if release:
            updates.append({"source": name, "from": version, "to": release,
                            "kind": series_kind(version, release),
                            "published": published.get(release)})

    is_tracked = any(key in entry for key in ("anitya", "github", "follows"))
    has_advisory_database = any(key in entry for key in ADVISORY_KEYS)
    if has_advisory_database and version:
        advisory_lines, cves = advisory_findings(name, version, entry, feeds)
        findings += advisory_lines
    elif is_tracked and not source["crates"]:
        findings.append(("no-advisories", f"`{name}`"))

    advisories = []
    for cve_id, cve in cves.items():
        fix, why_no_fix = takeable_fix(version, cve["fixed_releases"], newer)
        advisories.append({"source": name, "id": cve_id, "ids": [cve_id], "cvss": cve["cvss"],
                           "debian_urgency": debian_urgency_of(feeds, entry, cve_id),
                           "fix": fix, "why_no_fix": why_no_fix})
    return findings, updates, advisories


def crate_advisory(source_name, crate, advisory_id):
    """The plan's record of an advisory on a crate.  Its fix is never taken
    on its own: cargo builds with --locked, so the crate's version is the
    one in the Cargo.lock of the source."""
    crate_name, crate_version = crate
    record = osv_vulnerability(advisory_id)
    fixed = ", ".join(osv_fixed_versions(record, crate_name)) or "no version OSV names"
    return {"source": source_name, "id": advisory_id, "ids": [advisory_id] + (record.get("aliases") or []),
            "cvss": None, "debian_urgency": None, "fix": None,
            "why_no_fix": f"in its crate {crate_name} {crate_version}, fixed in {fixed}"}


def check(sources, upstreams):
    """(Markdown report, plan).  The report is for people; the plan is the
    same releases and advisories for apply, with each advisory's severity
    and the release that fixes it."""
    findings = []
    plan = {
        "generated": time.strftime("%Y-%m-%d"),
        "updates": [],
        "advisories": [],
        "part_of": {name: entry["part-of"] for name, entry in upstreams.items() if "part-of" in entry},
        "by_hand": {},
    }
    if nvd_refuses_key():
        findings.append(("failures", "NVD refuses NVD_API_KEY (mistyped, or not activated from "
                                     "NVD's email): checked without it, more slowly"))
        # nvd_advisories reads the key from the environment
        del os.environ["NVD_API_KEY"]
    # Each distribution's data is read once; without it, its advisories are
    # reported missing and the rest of the check goes on.
    feeds = {}
    try:
        feeds["debian"] = debian_tracker()
    except Exception as error:
        findings.append(("failures", f"Debian's security tracker, for every source: {str(error)[:120]}"))
    try:
        feeds["alpine"] = alpine_secdb()
    except Exception as error:
        findings.append(("failures", f"Alpine's security database, for every source: {str(error)[:120]}"))
    exploited = set()
    try:
        exploited = cisa_kev_ids()
    except Exception as error:
        findings.append(("failures", f"CISA's exploited vulnerabilities, for every CVE: {str(error)[:120]}"))
    crates = [crate for source in sources.values() for crate in source["crates"]]
    try:
        crate_advisories = osv_advisories(crates)
    except Exception as error:
        crate_advisories = {}
        findings.append(("failures", f"OSV, for every crate: {str(error)[:120]}"))
    for name, source in sources.items():
        print(f"{name} ...", file=sys.stderr)
        entry = upstreams[name]
        why_by_hand = by_hand_reason(name, source, upstreams)
        if why_by_hand:
            plan["by_hand"][name] = why_by_hand
        source_findings, updates, advisories = check_source(name, source, entry, sources, feeds)
        findings += source_findings
        plan["updates"] += updates
        plan["advisories"] += advisories
        for crate in source["crates"]:
            if crate not in crate_advisories:
                continue
            crate_name, crate_version = crate
            findings.append(("security", f"`{name}` is built with the crate `{crate_name}` "
                                         f"`{crate_version}`: {', '.join(crate_advisories[crate])}"))
            for advisory_id in crate_advisories[crate]:
                try:
                    plan["advisories"].append(crate_advisory(name, crate, advisory_id))
                except Exception as error:
                    findings.append(("failures", f"`{name}`: OSV's {advisory_id}: {str(error)[:120]}"))

    # The same advisory may be on several sources: its score is asked for once
    scores = {}
    for advisory in plan["advisories"]:
        advisory_id = advisory["id"]
        advisory["kev"] = not exploited.isdisjoint(advisory["ids"])
        if advisory["cvss"] is not None:
            continue
        if advisory_id not in scores:
            scores[advisory_id], errors = advisory_cvss(advisory["ids"])
            findings += [("failures", f"the severity of {error}") for error in errors]
        advisory["cvss"] = scores[advisory_id]

    # Only the critical ones alert a person, so only they are looked up
    for advisory in filter(is_critical, plan["advisories"]):
        name, advisory_id = advisory["source"], advisory["id"]
        cpes = upstreams[name].get("cpe", [])
        if advisory["fix"] or not cpes or not CVE_ID.fullmatch(advisory_id):
            continue
        try:
            item = nvd_cve(advisory_id)
        except Exception as error:
            findings.append(("failures", f"`{name}`: NVD's {advisory_id}: {str(error)[:120]}"))
            continue
        advisory["already_fixed"] = item is not None and any(
            nvd_says_fixed(item, cpe, sources[name]["version"]) for cpe in cpes)
    plan["advisories"] = [advisory for advisory in plan["advisories"] if not advisory.get("already_fixed")]
    return report(findings, len(sources), len(set(crates))), plan


def report(findings, source_count, crate_count):
    count = {section: sum(1 for kind, _ in findings if kind == section) for section in REPORT_SECTIONS}
    lines = [f"# bunix dependencies, {time.strftime('%Y-%m-%d')}", "",
             "Made by tools/deps.py check.", "",
             f"{source_count} sources, {crate_count} crates: {count['security']} "
             f"with advisories, {count['patch']} patch and {count['feature']} feature releases, "
             f"{count['behind']} behind their branch, {count['failures']} not checked.", "",
             "Each CVE names the databases that list it.  NVD lists a CVE only once it has "
             "analysed it, which can take weeks; Debian lists it when it is reported. "
             "\"Fixed in\": the distribution's first package version with the fix; a "
             "revision after its first package of a release (Debian's -2, Alpine's -r1) "
             "is its own patch.  \"Open in\": Debian's package has no fix yet.", ""]
    for section, title in REPORT_SECTIONS.items():
        section_lines = [f"- {line}" for kind, line in findings if kind == section]
        lines += [f"## {title}", ""] + (section_lines or ["None."]) + [""]
    return "\n".join(lines)


# --- inventory and sbom ----------------------------------------------------

def inventory(sources, upstreams):
    lines = []
    for name, source in sources.items():
        entry = upstreams[name]
        tracking = next(f"{key} {entry[key]}" for key in TRACKING_KEYS if key in entry)
        crates_note = f"  +{len(source['crates'])} crates" if source["crates"] else ""
        version = str(source["version"] or "-")[:20]
        lines.append(f"{name:42} {version:20} {tracking}{crates_note}")
    return "\n".join(lines)


def sbom(sources, upstreams):
    """CycloneDX 1.6: one component per source, with its crates as
    components of it."""
    def crate_component(crate):
        name, version = crate
        return {"type": "library", "name": name, "version": version, "purl": f"pkg:cargo/{name}@{version}"}

    components = []
    for name, source in sources.items():
        entry = upstreams[name]
        component = {"type": "library", "bom-ref": name, "name": name}
        # bunix's own code is in bunix: nowhere else to get it from
        if source["url"]:
            component["externalReferences"] = [{"type": "distribution", "url": source["url"]}]
        if source["version"]:
            component["version"] = source["version"]
        if source["sha256"]:
            component["hashes"] = [{"alg": "SHA-256", "content": source["sha256"]}]
        if entry.get("cpe") and source["version"]:
            # CycloneDX takes one CPE: the first is the project's main name
            component["cpe"] = f"cpe:2.3:{entry['cpe'][0]}:{source['version']}:*:*:*:*:*:*:*"
        if source["crates"]:
            component["components"] = [crate_component(crate) for crate in sorted(set(source["crates"]))]
        components.append(component)
    return json.dumps({"bomFormat": "CycloneDX", "specVersion": "1.6", "version": 1,
                       "metadata": {"component": {"type": "operating-system", "name": "bunix"}},
                       "components": components}, indent=2)


# --- apply -----------------------------------------------------------------

def new_pin(name, pin, release):
    """The entry of nix/sources.json for a source's new release."""
    old = pin["version"]
    if name in PYPI_PROJECT:
        url, sha256 = pypi_sdist(PYPI_PROJECT[name], release)
    else:
        urls = rewritten_urls(pin["url"], old, release, date.today().year)
        if not urls:
            raise ValueError("its URL does not contain the version")
        url, sha256 = first_download(urls)
    updated = {**pin, "version": release, "url": url, "sha256": sha256}
    # the archive's name in the store, for a source whose URL does not end in one
    if "name" in pin:
        updated["name"] = pin["name"].replace(old, release)
    return updated


def first_download(urls):
    """(url, sha256) of the first of the URLs that is there."""
    for url in urls[:-1]:
        try:
            return url, download_sha256(url)
        except urllib.error.HTTPError:
            continue
    return urls[-1], download_sha256(urls[-1])


def apply_pins(pins):
    """Rewrite nix/sources.json; (written, failed).  A source and the parts
    of it are written together or not at all: a rustc of one release does
    not build with the cargo of another."""
    document = json.loads(SOURCES.read_text())
    updated, failed = {}, []
    for pin in pins:
        name = pin["source"]
        try:
            updated[name] = new_pin(name, document[name], pin["to"])
        except Exception as error:
            failed.append({**pin, "why": f"{type(error).__name__}: {str(error)[:120]}"})
    failed_projects = {pin.get("part_of", pin["source"]) for pin in failed}
    written = []
    for pin in pins:
        name = pin["source"]
        if name not in updated:
            continue
        project = pin.get("part_of", name)
        if project in failed_projects:
            failed.append({**pin, "why": f"another file of {project} could not be updated"})
            continue
        written.append({**pin, "from": document[name]["version"]})
        document[name] = updated[name]
    if written:
        SOURCES.write_text(json.dumps(document, indent=2) + "\n")
    return written, failed


def apply(kind, plan_path):
    """Rewrite the pins a pull request of this kind takes, and the release
    version; what was done, as JSON for tools/deps-pr.sh."""
    plan = json.loads(Path(plan_path).read_text())
    chosen = select_security(plan) if kind == "security" else select_maintenance(plan, date.today())
    written, failed = apply_pins(chosen["pins"])
    version = None
    if written:
        version = next_bunix_version(RELEASE_VERSION.read_text())
        RELEASE_VERSION.write_text(version + "\n")
    # a critical fix that could not be written still needs a person
    unwritten = [{"source": pin["source"], "id": advisory_id, "why": f"{pin['to']} fixes it: {pin['why']}"}
                 for pin in failed for advisory_id in pin.get("ids", [])]
    return json.dumps({"version": version, "written": written, "left": chosen["left"] + failed,
                       "unfixed": chosen["unfixed"] + unwritten}, indent=2)


def main():
    commands = {"inventory": inventory, "sbom": sbom}
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command == "apply":
        if len(sys.argv) != 4 or sys.argv[2] not in ("security", "maintenance"):
            sys.exit(__doc__)
        print(apply(sys.argv[2], sys.argv[3]))
        return
    if command != "check" and command not in commands:
        sys.exit(__doc__)
    upstreams = load_upstreams()
    crates = read_crates()
    sources = read_sources(upstreams, crates)
    problems = disagreements(sources, upstreams, crates)
    if problems:
        sys.exit("upstreams.yml and the sources disagree:\n  " + "\n  ".join(problems))
    if command == "check":
        text, plan = check(sources, upstreams)
        if len(sys.argv) > 2:
            Path(sys.argv[2]).write_text(text + "\n")
        else:
            print(text)
        if len(sys.argv) > 3:
            Path(sys.argv[3]).write_text(json.dumps(plan, indent=2) + "\n")
        return
    text = commands[command](sources, upstreams)
    if len(sys.argv) > 2:
        Path(sys.argv[2]).write_text(text + "\n")
    else:
        print(text)


if __name__ == "__main__":
    main()
