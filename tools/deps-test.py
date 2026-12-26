#!/usr/bin/env python3
"""Tests for the dependency classifier and the security / maintenance
pull-request selection (tools/deps.py, docs/dependencies.md).

    python3 tools/deps-test.py
"""

import importlib.util
import json
import tempfile
import unittest
from datetime import date, timedelta
from pathlib import Path
from unittest import mock

SPEC = importlib.util.spec_from_file_location(
    "deps", Path(__file__).resolve().parent / "deps.py")
deps = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(deps)

TODAY = date(2026, 12, 22)  # a Tuesday
FIVE_DAYS_AGO = (TODAY - timedelta(days=5)).isoformat()
FOUR_DAYS_AGO = (TODAY - timedelta(days=4)).isoformat()
TEN_DAYS_AGO = (TODAY - timedelta(days=10)).isoformat()


def update(source, current, candidate, kind="same-series", published=TEN_DAYS_AGO):
    return {"source": source, "from": current, "to": candidate, "kind": kind, "published": published}


def advisory(source, ident, cvss=None, kev=False, fix=None, why_no_fix=None):
    if not fix and not why_no_fix:
        why_no_fix = "no database names a release that fixes it"
    return {"source": source, "id": ident, "ids": [ident], "cvss": cvss, "kev": kev,
            "debian_urgency": None, "fix": fix, "why_no_fix": why_no_fix}


def plan(updates=(), advisories=(), part_of=None, by_hand=None):
    return {"updates": list(updates), "advisories": list(advisories),
            "part_of": part_of or {}, "by_hand": by_hand or {}}


def targets(chosen):
    return {pin["source"]: pin["to"] for pin in chosen["pins"]}


class SeriesKindTests(unittest.TestCase):
    def test_same_series_is_a_patch(self):
        self.assertEqual(deps.series_kind("3.15.2", "3.15.3"), "same-series")

    def test_newer_series_is_not_a_patch(self):
        self.assertEqual(deps.series_kind("8.23.0", "8.24.0"), "newer-series")

    def test_two_component_bump_is_a_newer_series(self):
        self.assertEqual(deps.series_kind("9.12", "9.13"), "newer-series")

    def test_newer_major(self):
        self.assertEqual(deps.series_kind("3.5.10", "4.1.1"), "newer-major")

    def test_dated_releases_are_same_series(self):
        self.assertEqual(deps.series_kind("20261019", "20261224"), "same-series")
        self.assertEqual(deps.series_kind("2026f", "2026g"), "same-series")


class CriticalTests(unittest.TestCase):
    def test_critical_from_cvss_nine_or_when_exploited(self):
        self.assertTrue(deps.is_critical(advisory("openssl", "CVE-1", cvss=9.0)))
        self.assertFalse(deps.is_critical(advisory("openssl", "CVE-1", cvss=8.9)))
        self.assertFalse(deps.is_critical(advisory("openssl", "CVE-1")))
        self.assertTrue(deps.is_critical(advisory("openssl", "CVE-1", kev=True)))


class ScoreTests(unittest.TestCase):
    def github(self, severity, v3, v4):
        answer = [{"severity": severity, "cvss_severities": {"cvss_v3": {"score": v3}, "cvss_v4": {"score": v4}}}]
        with mock.patch.object(deps, "http_json", return_value=answer):
            return deps.github_cvss("GHSA-qg5g-gv98-5ffh")

    def test_github_score_is_the_number_not_the_version_of_cvss(self):
        self.assertEqual(self.github("critical", 9.8, 0.0), 9.8)
        self.assertEqual(self.github("medium", 0.0, 6.9), 6.9)

    def test_github_critical_without_a_score_is_critical(self):
        self.assertEqual(self.github("critical", 0.0, 0.0), deps.CRITICAL_CVSS)
        self.assertIsNone(self.github("high", 0.0, 0.0))

    def test_github_is_asked_when_nvd_has_no_score(self):
        with mock.patch.object(deps, "nvd_cve_cvss", return_value=None), \
                mock.patch.object(deps, "github_cvss", return_value=9.1):
            self.assertEqual(deps.advisory_cvss(["RUSTSEC-2026-1", "CVE-2026-1000"]), (9.1, []))

    def test_a_failed_lookup_without_a_score_is_reported(self):
        with mock.patch.object(deps, "nvd_cve_cvss", side_effect=OSError("down")), \
                mock.patch.object(deps, "github_cvss", return_value=None):
            self.assertEqual(deps.advisory_cvss(["CVE-2026-1000"]), (None, ["CVE-2026-1000: down"]))

    def test_nvd_prefers_its_newest_cvss_3(self):
        metrics = {"cvssMetricV2": [{"cvssData": {"baseScore": 10.0}}],
                   "cvssMetricV31": [{"cvssData": {"baseScore": 9.8}}]}
        self.assertEqual(deps.nvd_cvss({"cve": {"metrics": metrics}}), 9.8)


class FixTests(unittest.TestCase):
    NEWER = ["4.1.1", "3.6.6", "3.5.12", "3.5.11"]

    def fix(self, *fixed_releases):
        return deps.takeable_fix("3.5.10", list(fixed_releases), self.NEWER)[0]

    def test_the_fix_in_our_series_wins_over_one_in_a_newer(self):
        self.assertEqual(self.fix("3.6.6", "3.5.11"), "3.5.11")

    def test_every_fix_in_our_series_is_included(self):
        self.assertEqual(self.fix("3.5.11", "3.5.12"), "3.5.12")

    def test_no_fix_is_assumed_from_a_newer_release(self):
        self.assertIsNone(self.fix())
        self.assertIsNone(self.fix("3.6.6"))
        self.assertIsNone(self.fix("3.5.13"))

    def test_nvd_fix_is_the_end_of_the_range_ours_is_in(self):
        def openssl(start, end):
            return {"vulnerable": True, "criteria": "cpe:2.3:a:openssl:openssl:*:*:*:*:*:*:*:*",
                    "versionStartIncluding": start, "versionEndExcluding": end}
        other = {"vulnerable": True, "criteria": "cpe:2.3:o:siemens:sinec_os:*:*:*:*:*:*:*:*",
                 "versionEndExcluding": "9.9"}
        matches = [other, openssl("3.4.0", "3.4.3"), openssl("3.5.0", "3.5.11")]
        item = {"cve": {"configurations": [{"nodes": [{"cpeMatch": matches}]}]}}
        self.assertEqual(deps.nvd_fixed_release(item, "a:openssl:openssl", "3.5.10"), "3.5.11")
        self.assertIsNone(deps.nvd_fixed_release(item, "a:openssl:openssl", "3.5.11"))
        self.assertTrue(deps.nvd_says_fixed(item, "a:openssl:openssl", "3.5.11"))
        self.assertFalse(deps.nvd_says_fixed(item, "a:openssl:openssl", "3.5.10"))
        # a series NVD does not name is not known to be fixed
        self.assertFalse(deps.nvd_says_fixed(item, "a:openssl:openssl", "3.6.1"))

    def debian_fix(self, release, fixed_version):
        cves = {"CVE-2026-1000": {"releases": {"sid": {"status": "resolved", "fixed_version": fixed_version}}}}
        return [fix for _, _, fix in deps.debian_advisories(cves, release)]

    def test_only_a_release_of_the_project_is_a_fix(self):
        self.assertEqual(self.debian_fix("1.3.1", "1.3.2-1"), ["1.3.2"])
        # Debian's patch to 1.3.2: the project's 1.3.2 still has the flaw
        self.assertEqual(self.debian_fix("1.3.1", "1.3.2-4"), [None])
        self.assertEqual(self.debian_fix("24.22.3", "24.22.3+~cs24.19.2-1"), [None])


class ReleaseTests(unittest.TestCase):
    def test_a_release_has_the_day_of_its_tag(self):
        answer = {"stable_versions": ["1.27.5", "7.5"],
                  "version_details": [{"version": "go1.27.5", "created_on": "2026-12-08T18:01:45"}]}
        with mock.patch.object(deps, "http_json", return_value=answer):
            _, published = deps.anitya_releases(1227)
        self.assertEqual(published, {"1.27.5": "2026-12-08"})


class ByHandTests(unittest.TestCase):
    def test_a_source_that_pins_others_or_has_crates_is_updated_by_hand(self):
        upstreams = {"neovim": {"anitya": 9037}, "neovim-luv": {"pinned-by": "neovim"}, "zlib": {"anitya": 5303}}
        self.assertIn("pins other sources", deps.by_hand_reason("neovim", {"crates": []}, upstreams))
        self.assertIn("Cargo.lock", deps.by_hand_reason("zlib", {"crates": [("a", "1")]}, upstreams))
        self.assertIsNone(deps.by_hand_reason("zlib", {"crates": []}, upstreams))


class SecuritySelectionTests(unittest.TestCase):
    def test_takes_only_critical_fixes(self):
        chosen = deps.select_security(plan(advisories=[
            advisory("python", "CVE-crit", cvss=9.8, fix="3.15.3"),
            advisory("shadow", "CVE-low", cvss=5.0, fix="4.20.5")]))
        self.assertEqual(targets(chosen), {"python": "3.15.3"})
        self.assertEqual(chosen["unfixed"], [])

    def test_takes_the_release_that_fixes_every_critical_flaw(self):
        chosen = deps.select_security(plan(advisories=[
            advisory("python", "CVE-a", cvss=9.8, fix="3.15.9"),
            advisory("python", "CVE-b", cvss=9.8, fix="3.15.10")]))
        self.assertEqual(targets(chosen), {"python": "3.15.10"})
        self.assertEqual(chosen["pins"][0]["ids"], ["CVE-a", "CVE-b"])

    def test_includes_the_other_files_of_a_project(self):
        chosen = deps.select_security(plan(
            advisories=[advisory("rustc-x86_64-linux", "CVE-crit", cvss=9.8, fix="1.99.2")],
            part_of={"rustc-aarch64-linux": "rustc-x86_64-linux", "go-aarch64-linux": "go-x86_64-linux"}))
        self.assertEqual(targets(chosen), {"rustc-x86_64-linux": "1.99.2", "rustc-aarch64-linux": "1.99.2"})

    def test_what_is_not_taken_is_left_with_the_reason(self):
        chosen = deps.select_security(plan(
            advisories=[advisory("curl", "CVE-a", cvss=9.8, why_no_fix="fixed in another series: 8.24.0"),
                        advisory("fish", "CVE-b", cvss=9.8, fix="4.9.4")],
            by_hand={"fish": "its list of crates has to follow its new Cargo.lock"}))
        self.assertEqual(chosen["pins"], [])
        self.assertEqual([(item["id"], item["why"]) for item in chosen["unfixed"]],
                         [("CVE-a", "fixed in another series: 8.24.0"),
                          ("CVE-b", "its list of crates has to follow its new Cargo.lock")])


class MaintenanceSelectionTests(unittest.TestCase):
    def test_takes_patches_and_dated_data_only(self):
        chosen = deps.select_maintenance(plan(updates=[
            update("python", "3.15.2", "3.15.3"),
            update("tzdata", "2026f", "2026g"),
            update("curl", "8.23.0", "8.24.0", "newer-series"),
            update("openssl", "3.5.10", "4.1.1", "newer-major")]), TODAY)
        self.assertEqual(targets(chosen), {"python": "3.15.3", "tzdata": "2026g"})

    def test_a_patch_waits_five_days(self):
        chosen = deps.select_maintenance(plan(updates=[
            update("python", "3.15.2", "3.15.3", published=FIVE_DAYS_AGO),
            update("shadow", "4.20.4", "4.20.5", published=FOUR_DAYS_AGO)]), TODAY)
        self.assertEqual(targets(chosen), {"python": "3.15.3"})
        self.assertEqual(chosen["left"], [])

    def test_a_patch_without_a_day_or_done_by_hand_is_left_to_a_person(self):
        chosen = deps.select_maintenance(plan(
            updates=[update("python", "3.15.2", "3.15.3", published=None),
                     update("librsvg", "2.63.4", "2.63.5")],
            by_hand={"librsvg": "its list of crates"}), TODAY)
        self.assertEqual(chosen["pins"], [])
        self.assertEqual([item["source"] for item in chosen["left"]], ["python", "librsvg"])


class ApplyTests(unittest.TestCase):
    PINS = {
        "libepoxy": {"version": "1.5.10", "url": "https://example.org/1.5.10.tar.gz", "sha256": "0" * 64,
                     "name": "libepoxy-1.5.10.tar.gz"},
        "rustc": {"version": "1.99.1", "url": "https://example.org/rustc-1.99.1.tar.xz", "sha256": "0" * 64},
        "cargo": {"version": "1.99.1", "url": "https://example.org/cargo-1.99.1.tar.xz", "sha256": "0" * 64},
    }

    def apply(self, the_plan, missing=()):
        """(apply's result, sources.json after it, the release version after it)"""
        def download(url):
            if any(name in url for name in missing):
                raise OSError("not there")
            return "1" * 64

        with tempfile.TemporaryDirectory() as directory:
            sources, version, plan_path = (Path(directory) / name for name in ("sources", "version", "plan"))
            sources.write_text(json.dumps(self.PINS))
            version.write_text("0.5.6\n")
            plan_path.write_text(json.dumps(the_plan))
            with mock.patch.multiple(deps, SOURCES=sources, RELEASE_VERSION=version, download_sha256=download):
                result = json.loads(deps.apply("security", plan_path))
            return result, json.loads(sources.read_text()), version.read_text()

    def test_a_pin_keeps_its_name_in_the_store(self):
        result, sources, version = self.apply(plan(
            advisories=[advisory("libepoxy", "CVE-a", cvss=9.8, fix="1.5.11")]))
        self.assertEqual(sources["libepoxy"], {
            "version": "1.5.11", "url": "https://example.org/1.5.11.tar.gz", "sha256": "1" * 64,
            "name": "libepoxy-1.5.11.tar.gz"})
        self.assertEqual((result["version"], version), ("0.5.7", "0.5.7\n"))

    def test_the_files_of_a_project_are_written_together_or_not_at_all(self):
        result, sources, version = self.apply(
            plan(advisories=[advisory("rustc", "CVE-a", cvss=9.8, fix="1.99.2")], part_of={"cargo": "rustc"}),
            missing=["cargo"])
        self.assertEqual(sources, self.PINS)
        self.assertEqual(version, "0.5.6\n")
        self.assertEqual({item["source"] for item in result["left"]}, {"rustc", "cargo"})
        # and the flaw is not forgotten
        self.assertEqual([item["id"] for item in result["unfixed"]], ["CVE-a"])


class UrlTests(unittest.TestCase):
    def test_the_new_version_replaces_the_old_everywhere(self):
        url = "https://www.python.org/ftp/python/3.15.2/Python-3.15.2.tar.xz"
        self.assertEqual(deps.rewritten_urls(url, "3.15.2", "3.15.3", 2026),
                         ["https://www.python.org/ftp/python/3.15.3/Python-3.15.3.tar.xz"])

    def test_sqlite_may_be_under_a_new_year(self):
        url = "https://www.sqlite.org/2026/sqlite-autoconf-3540100.tar.gz"
        self.assertEqual(deps.rewritten_urls(url, "3.54.1", "3.54.2", 2027),
                         ["https://www.sqlite.org/2026/sqlite-autoconf-3540200.tar.gz",
                          "https://www.sqlite.org/2027/sqlite-autoconf-3540200.tar.gz"])

    def test_a_url_without_the_version_has_no_new_one(self):
        self.assertEqual(deps.rewritten_urls("https://example.org/tar.gz/ca5ea53", "7.3.0", "7.3.1", 2026), [])


if __name__ == "__main__":
    unittest.main()
