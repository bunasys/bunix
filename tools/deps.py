#!/usr/bin/env python3
r"""bunix's dependencies: what bunix is built from, and whether each source
is out of date or has known vulnerabilities (docs/dependencies.md).

    tools/deps.py inventory [out]   one line per source: version, how it is tracked
    tools/deps.py check [report] [plan]
                                    new releases and advisories, as Markdown;
                                    plan is the same findings as JSON, for the
                                    security and maintenance pull requests
    tools/deps.py sbom [out]        CycloneDX software bill of materials
    tools/deps.py select security|maintenance plan [day]
                                    which pins a pull request would take
    tools/deps.py apply security|maintenance plan [day]
                                    rewrite those pins, and nix/release-version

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

import hashlib
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, datetime, timedelta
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
# Weekly maintenance runs on this weekday (Monday is 0).
MAINTENANCE_WEEKDAY = 1
RELEASE_VERSION = REPO / "nix" / "release-version"
SKIP_TRACKING = ("follows", "untracked", "pinned-by")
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


def anitya_versions(project_id):
    """Anitya's stable versions of a project, newest first, from its HTTP
    API v2.  stable_versions is marked deprecated there in favour of
    version_details, but only it has the versions with the project's tag
    prefix taken off (1.4, not v1.4; 2.42, not glibc-2.42), as the
    nix/sources.json has them."""
    versions, _dates = anitya_versions_and_dates(project_id)
    return versions


_ANITYA_CACHE = {}


def anitya_versions_and_dates(project_id):
    """(stable versions newest first, {version: YYYY-MM-DD})."""
    if project_id in _ANITYA_CACHE:
        return _ANITYA_CACHE[project_id]
    answer = http_json(f"https://release-monitoring.org/api/v2/versions/?project_id={project_id}")
    versions = answer.get("stable_versions") or []
    dates = {}
    for item in answer.get("version_details") or []:
        raw = item.get("version") or ""
        created = item.get("created_on")
        if not created:
            continue
        day = str(created)[:10]
        dates[raw] = day
        dates[raw.removeprefix("v")] = day
    _ANITYA_CACHE[project_id] = (versions, dates)
    return versions, dates


def github_versions(repo):
    """A GitHub project's newest release, as a one-version list."""
    versions, _dates = github_versions_and_dates(repo)
    return versions


def github_versions_and_dates(repo):
    release = http_json(f"https://api.github.com/repos/{repo}/releases/latest", headers=github_headers())
    version = release["tag_name"].removeprefix("v")
    published = (release.get("published_at") or "")[:10] or None
    return [version], {version: published} if published else {}


def release_findings(name, version, versions):
    """Findings for a source whose project released versions (newest
    first): the newest release of our own series, a patch, and a newer
    series, a feature release.  Both are reported: Go 1.26.11 is a fix
    that should not wait behind Go 1.27."""
    # Strings of another form are left out (Anitya's glibc has an old
    # fedora/glibc-2.12.90-6); only the newest one being such needs a look,
    # as it could hide a release
    if versions and not SAFE_VERSION.fullmatch(versions[0]):
        return [("failures", f"`{name}`: the newest version string is of an unexpected form; "
                             "the project's data needs a look")]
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
        return [("unknown", f"`{name}` `{version}`: not among the project's versions "
                            f"(newest `{'`, `'.join(versions[:3])}`): check the mapping")]
    newer = versions[:versions.index(version)]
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
    """OSV's record of one advisory, or {}."""
    try:
        return http_json("https://api.osv.dev/v1/vulns/" + urllib.parse.quote(advisory_id))
    except Exception:
        return {}


def osv_cvss(record):
    """A CVSS score from an OSV record: a numeric base score, or None.
    GitHub's severity label is used only when no score is present:
    CRITICAL is 9.0, which is the critical threshold."""
    for item in record.get("severity") or []:
        score = item.get("score")
        if isinstance(score, (int, float)):
            return float(score)
        if isinstance(score, str):
            match = re.search(r"(\d+\.\d+)", score)
            if match:
                return float(match.group(1))
            try:
                return float(score)
            except ValueError:
                pass
    label = ((record.get("database_specific") or {}).get("severity") or "").upper()
    return {"CRITICAL": 9.0, "HIGH": 7.0, "MODERATE": 5.0, "MEDIUM": 5.0, "LOW": 2.0}.get(label)


def osv_fixed_version(record, crate_name):
    """The crate version OSV names as the fix, or None."""
    for affected in record.get("affected") or []:
        package = affected.get("package") or {}
        if package.get("name") and package.get("name") != crate_name:
            continue
        for range_ in affected.get("ranges") or []:
            for event in range_.get("events") or []:
                fixed = event.get("fixed")
                if fixed and SAFE_VERSION.fullmatch(str(fixed)):
                    return str(fixed)
    return None


def cisa_kev_ids():
    """CVE ids in CISA's Known Exploited Vulnerabilities catalog."""
    try:
        answer = http_json("https://www.cisa.gov/sites/default/files/feeds/"
                           "known_exploited_vulnerabilities.json")
    except Exception:
        return set()
    found = set()
    for item in answer.get("vulnerabilities") or []:
        cve_id = item.get("cveID") or ""
        if CVE_ID.fullmatch(cve_id):
            found.add(cve_id)
    return found


def nvd_cve(cve_id):
    """NVD's record of one CVE, for a score the CPE query did not give."""
    key = nvd_key()
    headers = {"apiKey": key} if key else {}
    try:
        answer = http_json("https://services.nvd.nist.gov/rest/json/cves/2.0?cveId="
                           + urllib.parse.quote(cve_id), headers=headers)
    except Exception:
        return None
    finally:
        time.sleep(2 if key else 6.5)
    items = answer.get("vulnerabilities") or []
    return nvd_cvss(items[0]) if items else None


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
    metrics = ((item or {}).get("cve") or {}).get("metrics") or {}
    for key in ("cvssMetricV31", "cvssMetricV30", "cvssMetricV40", "cvssMetricV2"):
        entries = metrics.get(key) or []
        if not entries:
            continue
        score = ((entries[0] or {}).get("cvssData") or {}).get("baseScore")
        if isinstance(score, (int, float)):
            return float(score)
    return None


def nvd_advisories(cpe, version):
    """{CVE id: CVSS or None} for the CVEs NVD says affect this version of
    this product.  As NVD's CVE API documents it: cpeName names the version,
    and isVulnerable keeps the CVEs where it is the vulnerable product, not
    only what that runs on (Django on Python, Apache with OpenSSL).  Unlike
    a virtualMatchString, it also matches the CVEs NVD files against every
    version of the product."""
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
                found[cve_id] = nvd_cvss(item)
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
    """[(CVE id, note)] from Debian's security tracker entries for one
    source package, by Debian's unstable release.  An open CVE is listed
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
            found.append((cve_id, f"open in {debian_has}" if has_readable_version else "open"))
            continue
        fixed_version = unstable.get("fixed_version") or ""
        # "0": Debian's package never had the flaw
        if fixed_version in ("", "0"):
            continue
        fixed_release, revision = debian_release(fixed_version)
        fixed_by_patch = not DEBIAN_FIRST_REVISION.fullmatch(revision)
        if still_affected(release, fixed_release, fixed_by_patch):
            found.append((cve_id, fixed_note(fixed_version)))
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
    """[(CVE id, note)] from Alpine's security database entry for one
    package: the CVEs each of its package versions fixed.  Its release 1 or
    later of a project's release is its own patch to it."""
    found = []
    for fixed_version, entries in secfixes.items():
        # "0": Alpine's package never had the flaw
        if fixed_version == "0" or not isinstance(entries, list):
            continue
        fixed_release, package_release = alpine_release(fixed_version)
        if not still_affected(release, fixed_release, package_release > 0):
            continue
        for text in entries:
            found += [(cve_id, fixed_note(fixed_version)) for cve_id in CVE_ID.findall(str(text))]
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
    """[(section, line)]: the known vulnerabilities every database the
    entry names lists, merged by CVE, each with what the databases say
    about it.  feeds holds the distributions' data that could be read, by
    key."""
    findings = []
    listed_by = {}  # CVE id: ["NVD", "Debian: fixed in 1.3.2-4", ...]

    def add(database, found):
        for cve_id, note in found:
            listed_by.setdefault(cve_id, []).append(f"{database}: {note}" if note else database)

    def failed(database, error):
        findings.append(("failures", f"`{name}`: {database}: {type(error).__name__}: {str(error)[:120]}"))

    for cpe in entry.get("cpe", []):
        try:
            nvd_found = nvd_advisories(cpe, version)
            feeds.setdefault("nvd_scores", {}).update(nvd_found)
            add("NVD", [(cve_id, "") for cve_id in nvd_found])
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
        return findings
    cves = sorted(listed_by, key=year_and_number, reverse=True)
    listed = [f"{cve_id} ({'; '.join(sorted(listed_by[cve_id]))})" for cve_id in cves[:10]]
    more_note = f" and {len(cves) - 10} more" if len(cves) > 10 else ""
    findings.append(("security", f"`{name}` `{version}`: {', '.join(listed)}{more_note}"))
    records = feeds.setdefault("records", [])
    scores = feeds.setdefault("nvd_scores", {})
    for cve_id in cves:
        records.append({
            "source": name,
            "from": version,
            "id": cve_id,
            "notes": listed_by[cve_id],
            "cvss": scores.get(cve_id),
        })
    return findings


# --- Classification and pull-request selection -----------------------------

def series_kind(current, candidate):
    """same-series, newer-series, or newer-major: how candidate sits
    against current.  Dated versions are one series.  A newer major is a
    newer series whose first number is larger."""
    if series(current) == series(candidate):
        return "same-series"
    current_major = re.match(r"\d+", current)
    candidate_major = re.match(r"\d+", candidate)
    if (current_major and candidate_major
            and int(candidate_major.group(0)) > int(current_major.group(0))
            and series(current) != "dated"):
        return "newer-major"
    return "newer-series"


def is_critical(item):
    """CVSS >= 9.0, or CISA KEV.  Debian urgency is a hint only."""
    if item.get("kev"):
        return True
    score = item.get("cvss")
    return isinstance(score, (int, float)) and score >= CRITICAL_CVSS


def has_takeable_fix(item):
    """A fix bunix can take automatically: a same-series upstream release,
    or a crate version OSV names.  Feature, major, and distribution-only
    patches are left for a person."""
    if item.get("distro_patch"):
        return False
    if item.get("crate_fix"):
        return True
    return item.get("fix_kind") == "same-series" and bool(item.get("fix"))


def tracking_kind(entry):
    for key in TRACKING_KEYS:
        if key in (entry or {}):
            return key
    return None


def skip_source(name, plan):
    tracking = (plan.get("tracking") or {}).get(name)
    return tracking in SKIP_TRACKING


def with_part_of(pins, plan):
    """The pins, plus every part-of sibling of a source already taken."""
    taken = {pin["source"]: pin for pin in pins}
    parts = plan.get("part_of") or {}
    updates = {item["source"]: item for item in plan.get("updates") or []}
    for sibling, main in parts.items():
        if main in taken and sibling not in taken:
            source_update = updates.get(sibling) or updates.get(main)
            if not source_update:
                continue
            taken[sibling] = {
                "source": sibling,
                "from": source_update.get("from"),
                "to": taken[main]["to"],
                "kind": "same-series",
            }
    return [taken[name] for name in sorted(taken)]


def published_day(value):
    if not value:
        return None
    try:
        return date.fromisoformat(str(value)[:10])
    except ValueError:
        return None


def past_cooldown(published, today):
    day = published_day(published)
    if day is None:
        return False
    return today - day >= timedelta(days=COOLDOWN_DAYS)


def select_security(plan, today):
    """Pins and crate bumps for a security pull request, and critical
    advisories that have no takeable fix."""
    pins, crates, unfixed = [], [], []
    updates = {item["source"]: item for item in plan.get("updates") or []}
    taken_sources = set()
    for item in plan.get("advisories") or []:
        if not is_critical(item):
            continue
        source = item["source"]
        if skip_source(source, plan) or not has_takeable_fix(item):
            unfixed.append(item)
            continue
        if item.get("crate_fix"):
            crates.append({
                "source": source,
                "crate": item["crate"],
                "from": item.get("crate_version"),
                "to": item["crate_fix"],
                "id": item["id"],
            })
            continue
        if source in taken_sources:
            continue
        update = updates.get(source) or {}
        pins.append({
            "source": source,
            "from": item.get("from") or update.get("from"),
            "to": item["fix"],
            "kind": "same-series",
            "id": item["id"],
        })
        taken_sources.add(source)
    return {"pins": with_part_of(pins, plan), "crates": crates, "unfixed": unfixed}


def select_maintenance(plan, today):
    """Patch and dated pins for Tuesday's maintenance pull request.
    Feature, major, follows, and untracked stay on the tracking issue.
    Other patches younger than five days wait."""
    if today.weekday() != MAINTENANCE_WEEKDAY:
        return {"run": False, "pins": [], "crates": []}
    pins = []
    for item in plan.get("updates") or []:
        if item.get("kind") != "same-series":
            continue
        if item.get("tracking") in SKIP_TRACKING or skip_source(item["source"], plan):
            continue
        if not past_cooldown(item.get("published"), today):
            continue
        pins.append({
            "source": item["source"],
            "from": item["from"],
            "to": item["to"],
            "kind": "same-series",
        })
    return {"run": True, "pins": with_part_of(pins, plan), "crates": []}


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


def rewrite_url(url, old, new):
    """The same URL with the old version replaced by the new, or None
    when the version is not in the URL (a commit pin, sqlite aside)."""
    if "sqlite-autoconf-" in url:
        old_id, new_id = sqlite_autoconf_id(old), sqlite_autoconf_id(new)
        if old_id not in url:
            return None
        rewritten = url.replace(old_id, new_id)
        year = re.search(r"/(20\d\d)/", url)
        # sqlite.org files each year's archives under that year; a later
        # year is tried by the download if this path is missing
        return rewritten if not year else rewritten
    if old not in url:
        return None
    return url.replace(old, new)


def pypi_sdist(project, version):
    """(url, sha256) of a PyPI project's source archive."""
    answer = http_json(f"https://pypi.org/pypi/{project}/{version}/json")
    for file in answer.get("urls") or []:
        if file.get("packagetype") == "sdist":
            digest = (file.get("digests") or {}).get("sha256")
            return file.get("url"), digest
    return None, None


def crate_sha256(name, version):
    answer = http_json(f"https://crates.io/api/v1/crates/{name}/{version}")
    return ((answer.get("version") or {}).get("checksum"))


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
    package = (entry or {}).get("debian")
    if not package or "debian" not in feeds:
        return None
    cve = ((feeds["debian"].get(package) or {}).get(cve_id) or {})
    return ((cve.get("releases") or {}).get("sid") or {}).get("urgency")


def named_fix_from_note(note, current):
    """The upstream release a distribution's 'fixed in' names, when that
    is a newer release of the project rather than a distro patch."""
    match = re.match(r"fixed in (\S+)", note or "")
    if not match:
        return None, False
    distro = match.group(1)
    if not DISTRIBUTION_VERSION.fullmatch(distro):
        return None, False
    if re.search(r"-r\d+$", distro):
        release, revision = alpine_release(distro)
        distro_patch = revision > 0
    else:
        release, revision = debian_release(distro)
        distro_patch = bool(revision) and not DEBIAN_FIRST_REVISION.fullmatch(revision)
    if distro_patch and compare_versions(comparable_release(current), release) == 0:
        return None, True
    if SAFE_VERSION.fullmatch(release) and compare_versions(comparable_release(current), release) < 0:
        return release, False
    return None, distro_patch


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
    """[(section, line)] for one source.  Each check runs on its own, so
    one service failing leaves the others' findings."""
    version = source["version"]
    findings = []

    main = entry.get("part-of")
    main_version = sources[main]["version"] if main else None
    if main and version != main_version:
        findings.append(("drifted", f"`{name}` `{version}`, but `{main}` is `{main_version}`"))

    def run(label, check):
        try:
            findings.extend(check())
        except Exception as error:
            findings.append(("failures", f"`{name}`: {label}: {str(error)[:120]}"))

    if "anitya" in entry:
        run("Anitya", lambda: release_findings(name, version, anitya_versions(entry["anitya"])))
    elif "github" in entry:
        run("GitHub release", lambda: release_findings(name, version, github_versions(entry["github"])))
    elif "follows" in entry:
        run("GitHub branch", lambda: branch_findings(name, entry["follows"], source["commit"]))

    is_tracked = any(key in entry for key in ("anitya", "github", "follows"))
    has_advisory_database = any(key in entry for key in ADVISORY_KEYS)
    if has_advisory_database and version:
        findings += advisory_findings(name, version, entry, feeds)
    elif is_tracked and not source["crates"]:
        findings.append(("no-advisories", f"`{name}`"))
    return findings


def check(sources, upstreams):
    """(Markdown report, plan dict).  The report is for people; the plan
    is the same findings with severity, KEV, a takeable fix, and whether
    each update is same-series, newer-series, or newer-major."""
    findings = []
    plan = {
        "generated": time.strftime("%Y-%m-%d"),
        "updates": [],
        "advisories": [],
        "part_of": {},
        "tracking": {},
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
    kev = cisa_kev_ids()
    crates = [crate for source in sources.values() for crate in source["crates"]]
    try:
        crate_advisories = osv_advisories(crates)
    except Exception as error:
        crate_advisories = {}
        findings.append(("failures", f"OSV, for every crate: {str(error)[:120]}"))
    osv_cache = {}
    nvd_scores = {}
    for name, source in sources.items():
        print(f"{name} ...", file=sys.stderr)
        entry = upstreams[name]
        plan["tracking"][name] = tracking_kind(entry)
        if "part-of" in entry:
            plan["part_of"][name] = entry["part-of"]
        source_findings, updates, advisories, scores = check_source_plan(
            name, source, entry, sources, feeds)
        findings += source_findings
        plan["updates"].extend(updates)
        nvd_scores.update(scores)
        for item in advisories:
            item["kev"] = item["id"] in kev
            if item.get("cvss") is None and CVE_ID.fullmatch(item["id"]):
                if item["id"] not in nvd_scores:
                    nvd_scores[item["id"]] = nvd_cve(item["id"])
                item["cvss"] = nvd_scores.get(item["id"])
            item["debian_urgency"] = debian_urgency_of(feeds, entry, item["id"])
            plan["advisories"].append(item)
        for crate in source["crates"]:
            if crate not in crate_advisories:
                continue
            crate_name, crate_version = crate
            ids = crate_advisories[crate]
            findings.append(("security", f"`{name}` is built with the crate `{crate_name}` "
                                         f"`{crate_version}`: {', '.join(ids)}"))
            for advisory_id in ids:
                if advisory_id not in osv_cache:
                    osv_cache[advisory_id] = osv_vulnerability(advisory_id)
                record = osv_cache[advisory_id]
                plan["advisories"].append({
                    "source": name,
                    "from": source["version"],
                    "id": advisory_id,
                    "cvss": osv_cvss(record),
                    "kev": advisory_id in kev,
                    "debian_urgency": None,
                    "fix": None,
                    "fix_kind": None,
                    "crate": crate_name,
                    "crate_version": crate_version,
                    "crate_fix": osv_fixed_version(record, crate_name),
                    "distro_patch": False,
                })
    return report(findings, len(sources), len(set(crates))), plan


def check_source_plan(name, source, entry, sources, feeds):
    """Findings for the report, plus structured updates and advisories."""
    findings = check_source(name, source, entry, sources, feeds)
    updates, advisories, scores = [], [], dict(feeds.get("nvd_scores") or {})
    version = source["version"]
    tracking = tracking_kind(entry)
    dates = {}
    versions = []
    cache = feeds.setdefault("versions", {})
    try:
        if "anitya" in entry:
            key = ("anitya", entry["anitya"])
            if key not in cache:
                cache[key] = anitya_versions_and_dates(entry["anitya"])
            versions, dates = cache[key]
        elif "github" in entry:
            key = ("github", entry["github"])
            if key not in cache:
                cache[key] = github_versions_and_dates(entry["github"])
            versions, dates = cache[key]
    except Exception:
        versions, dates = [], {}
    if versions and version:
        try:
            release_kinds = release_findings(name, version, versions)
        except Exception:
            release_kinds = []
        for kind, line in release_kinds:
            if kind not in ("patch", "feature"):
                continue
            match = re.search(r"\*\*`([^`]+)`\*\*", line)
            if not match:
                continue
            candidate = match.group(1)
            updates.append({
                "source": name,
                "from": version,
                "to": candidate,
                "kind": series_kind(version, candidate),
                "published": dates.get(candidate) or dates.get("v" + candidate),
                "tracking": tracking,
            })
    patch_to = next((item["to"] for item in updates if item["kind"] == "same-series"), None)
    for record in feeds.get("records") or []:
        if record["source"] != name:
            continue
        fix, distro_patch = None, False
        for note in record.get("notes") or []:
            named, only_distro = named_fix_from_note(
                note.split(": ", 1)[-1] if ": " in note else note, version)
            if only_distro:
                distro_patch = True
            if named:
                fix = named
        if not fix and patch_to and not distro_patch:
            fix = patch_to
        advisories.append({
            "source": name,
            "from": version,
            "id": record["id"],
            "cvss": record.get("cvss") if record.get("cvss") is not None else scores.get(record["id"]),
            "kev": False,
            "debian_urgency": None,
            "fix": fix,
            "fix_kind": series_kind(version, fix) if fix else None,
            "crate": None,
            "crate_fix": None,
            "distro_patch": distro_patch and not fix,
        })
    feeds["records"] = [record for record in feeds.get("records") or [] if record["source"] != name]
    return findings, updates, advisories, scores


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


def crates_json_path(source):
    matches = list((REPO / "nix").rglob(source + CRATES_SUFFIX))
    return matches[0] if matches else None


def apply_pins(pins, crates):
    """Rewrite nix/sources.json and crate lists.  Returns the pins that
    were written, and those that could not be (URL or download failed)."""
    document = json.loads(SOURCES.read_text())
    written, failed = [], []
    for pin in pins:
        name, new = pin["source"], pin["to"]
        if name not in document:
            failed.append({**pin, "why": "no source"})
            continue
        current = document[name]
        old = current["version"]
        if name in PYPI_PROJECT:
            url, sha256 = pypi_sdist(PYPI_PROJECT[name], new)
        else:
            url = rewrite_url(current["url"], old, new)
            sha256 = None
        if not url:
            failed.append({**pin, "why": "URL does not contain the version"})
            continue
        try:
            sha256 = sha256 or download_sha256(url)
        except Exception as error:
            # sqlite.org files each year's archives under that year
            retried = None
            if "sqlite-autoconf-" in (url or ""):
                year = date.today().year
                retried = re.sub(r"/20\d\d/", f"/{year}/", url)
                if retried != url:
                    try:
                        sha256 = download_sha256(retried)
                        url = retried
                        error = None
                    except Exception as retry_error:
                        error = retry_error
            if error is not None:
                failed.append({**pin, "why": f"{type(error).__name__}: {error}"[:120]})
                continue
        if not SHA256.fullmatch(sha256 or ""):
            failed.append({**pin, "why": "no sha256"})
            continue
        document[name] = {"version": new, "url": url, "sha256": sha256}
        written.append({**pin, "url": url, "sha256": sha256})
    if written:
        SOURCES.write_text(json.dumps(document, indent=2) + "\n")
    crate_written, crate_failed = [], []
    for crate in crates:
        path = crates_json_path(crate["source"])
        if path is None:
            crate_failed.append({**crate, "why": "no crates.json"})
            continue
        try:
            sha256 = crate_sha256(crate["crate"], crate["to"])
        except Exception as error:
            crate_failed.append({**crate, "why": str(error)[:120]})
            continue
        if not sha256 or not SHA256.fullmatch(sha256):
            crate_failed.append({**crate, "why": "no crate sha256"})
            continue
        listing = json.loads(path.read_text())
        found = False
        for item in listing:
            if item["name"] == crate["crate"] and (
                    not crate.get("from") or item["version"] == crate["from"]):
                item["version"] = crate["to"]
                item["sha256"] = sha256
                found = True
        if not found:
            crate_failed.append({**crate, "why": "crate not in the list"})
            continue
        path.write_text(json.dumps(listing, indent=1) + "\n")
        crate_written.append(crate)
    return written, failed, crate_written, crate_failed


def parse_day(text):
    return date.fromisoformat(text) if text else date.today()


def run_select(kind, plan_path, day_text):
    plan = json.loads(Path(plan_path).read_text())
    today = parse_day(day_text)
    chosen = select_security(plan, today) if kind == "security" else select_maintenance(plan, today)
    return json.dumps(chosen, indent=2)


def run_apply(kind, plan_path, day_text):
    plan = json.loads(Path(plan_path).read_text())
    today = parse_day(day_text)
    chosen = select_security(plan, today) if kind == "security" else select_maintenance(plan, today)
    if kind == "maintenance" and not chosen.get("run"):
        return json.dumps(chosen, indent=2)
    written, failed, crate_written, crate_failed = apply_pins(
        chosen.get("pins") or [], chosen.get("crates") or [])
    version = None
    if written or crate_written:
        version = next_bunix_version(RELEASE_VERSION.read_text())
        RELEASE_VERSION.write_text(version + "\n")
    result = {
        "kind": kind,
        "version": version,
        "written": written,
        "failed": failed,
        "crates": crate_written,
        "crate_failed": crate_failed,
        "unfixed": chosen.get("unfixed") or [],
    }
    return json.dumps(result, indent=2)


def main():
    commands = {"inventory": inventory, "sbom": sbom}
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command in ("select", "apply"):
        if len(sys.argv) < 4 or sys.argv[2] not in ("security", "maintenance"):
            sys.exit(__doc__)
        day_text = sys.argv[4] if len(sys.argv) > 4 else ""
        text = (run_select if command == "select" else run_apply)(
            sys.argv[2], sys.argv[3], day_text)
        print(text)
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
