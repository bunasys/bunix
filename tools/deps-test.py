#!/usr/bin/env python3
"""Tests for the dependency classifier and the security / maintenance
pull-request selection (tools/deps.py, docs/dependencies.md).

    python3 tools/deps-test.py
"""

import importlib.util
import unittest
from datetime import date, timedelta
from pathlib import Path

SPEC = importlib.util.spec_from_file_location(
    "deps", Path(__file__).resolve().parent / "deps.py")
deps = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(deps)

TODAY = date(2026, 12, 22)  # a Tuesday
FIVE_DAYS_AGO = (TODAY - timedelta(days=5)).isoformat()
FOUR_DAYS_AGO = (TODAY - timedelta(days=4)).isoformat()
TEN_DAYS_AGO = (TODAY - timedelta(days=10)).isoformat()


def update(source, current, candidate, kind, published=TEN_DAYS_AGO, tracking="anitya"):
    return {
        "source": source,
        "from": current,
        "to": candidate,
        "kind": kind,
        "published": published,
        "tracking": tracking,
    }


def advisory(source, ident, cvss=None, kev=False, debian_urgency=None,
             fix=None, fix_kind=None, crate=None, crate_fix=None,
             distro_patch=False):
    return {
        "source": source,
        "id": ident,
        "cvss": cvss,
        "kev": kev,
        "debian_urgency": debian_urgency,
        "fix": fix,
        "fix_kind": fix_kind,
        "crate": crate,
        "crate_fix": crate_fix,
        "distro_patch": distro_patch,
    }


def plan(updates=None, advisories=None, parts=None, tracking=None):
    return {
        "updates": updates or [],
        "advisories": advisories or [],
        "part_of": parts or {},
        "tracking": tracking or {},
    }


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
    def test_cvss_at_least_nine_is_critical(self):
        self.assertTrue(deps.is_critical(advisory("openssl", "CVE-1", cvss=9.0)))
        self.assertTrue(deps.is_critical(advisory("openssl", "CVE-1", cvss=9.8)))

    def test_cvss_below_nine_is_not_critical(self):
        self.assertFalse(deps.is_critical(advisory("openssl", "CVE-1", cvss=8.9)))

    def test_kev_is_critical_even_without_cvss(self):
        self.assertTrue(deps.is_critical(advisory("openssl", "CVE-1", kev=True)))

    def test_debian_urgency_high_alone_is_not_critical(self):
        self.assertFalse(deps.is_critical(
            advisory("openssl", "CVE-1", cvss=7.5, debian_urgency="high")))

    def test_ghsa_score_counts_when_nvd_has_none(self):
        self.assertTrue(deps.is_critical(advisory("sqv", "GHSA-1", cvss=9.1)))


class TakeableFixTests(unittest.TestCase):
    def test_same_series_named_fix_is_takeable(self):
        item = advisory("python", "CVE-1", cvss=9.8, fix="3.15.3",
                        fix_kind="same-series")
        self.assertTrue(deps.has_takeable_fix(item))

    def test_crate_fix_osv_names_is_takeable(self):
        item = advisory("sqv", "RUSTSEC-1", cvss=9.1, crate="rustix",
                        crate_fix="1.1.6")
        self.assertTrue(deps.has_takeable_fix(item))

    def test_newer_series_fix_is_not_auto_takeable(self):
        item = advisory("curl", "CVE-1", cvss=9.8, fix="8.24.0",
                        fix_kind="newer-series")
        self.assertFalse(deps.has_takeable_fix(item))

    def test_newer_major_fix_is_not_auto_takeable(self):
        item = advisory("openssl", "CVE-1", cvss=9.8, fix="4.1.1",
                        fix_kind="newer-major")
        self.assertFalse(deps.has_takeable_fix(item))

    def test_distribution_only_patch_is_not_takeable(self):
        item = advisory("bzip2", "CVE-1", cvss=9.8, distro_patch=True)
        self.assertFalse(deps.has_takeable_fix(item))

    def test_open_cve_with_no_fix_is_not_takeable(self):
        self.assertFalse(deps.has_takeable_fix(
            advisory("glibc", "CVE-1", cvss=9.8)))


class SecuritySelectionTests(unittest.TestCase):
    def test_security_pr_takes_only_critical_takeable_pins(self):
        chosen = deps.select_security(plan(
            updates=[
                update("python", "3.15.2", "3.15.3", "same-series"),
                update("shadow", "4.20.4", "4.20.5", "same-series"),
            ],
            advisories=[
                advisory("python", "CVE-crit", cvss=9.8, fix="3.15.3",
                         fix_kind="same-series"),
                advisory("shadow", "CVE-low", cvss=5.0, fix="4.20.5",
                         fix_kind="same-series"),
            ],
        ), TODAY)
        self.assertEqual([pin["source"] for pin in chosen["pins"]], ["python"])
        self.assertEqual(chosen["unfixed"], [])

    def test_security_pr_includes_part_of_siblings(self):
        chosen = deps.select_security(plan(
            updates=[update("rustc-x86_64-linux", "1.99.1", "1.99.2",
                            "same-series")],
            advisories=[advisory("rustc-x86_64-linux", "CVE-crit", cvss=9.8,
                                 fix="1.99.2", fix_kind="same-series")],
            parts={"rustc-aarch64-linux": "rustc-x86_64-linux",
                   "cargo-x86_64-linux": "rustc-x86_64-linux"},
        ), TODAY)
        sources = sorted(pin["source"] for pin in chosen["pins"])
        self.assertEqual(sources, ["cargo-x86_64-linux", "rustc-aarch64-linux",
                                   "rustc-x86_64-linux"])

    def test_critical_without_takeable_fix_is_unfixed_not_a_pin(self):
        chosen = deps.select_security(plan(
            updates=[update("curl", "8.23.0", "8.24.0", "newer-series")],
            advisories=[advisory("curl", "CVE-crit", cvss=9.8, fix="8.24.0",
                                 fix_kind="newer-series")],
        ), TODAY)
        self.assertEqual(chosen["pins"], [])
        self.assertEqual(chosen["unfixed"][0]["id"], "CVE-crit")

    def test_critical_crate_fix_is_selected(self):
        chosen = deps.select_security(plan(
            advisories=[advisory("sqv", "RUSTSEC-1", cvss=9.1, crate="rustix",
                                 crate_fix="1.1.6")],
        ), TODAY)
        self.assertEqual(chosen["crates"][0]["crate"], "rustix")
        self.assertEqual(chosen["crates"][0]["to"], "1.1.6")

    def test_security_skips_follows_and_untracked(self):
        chosen = deps.select_security(plan(
            updates=[
                update("linux", "7.3.0", "7.3.1", "same-series",
                       tracking="follows"),
                update("linux-headers", "7.3", "7.4", "newer-series",
                       tracking="untracked"),
            ],
            advisories=[
                advisory("linux", "CVE-k", cvss=9.8, fix="7.3.1",
                         fix_kind="same-series"),
                advisory("linux-headers", "CVE-h", cvss=9.8, fix="7.4",
                         fix_kind="newer-series"),
            ],
            tracking={"linux": "follows", "linux-headers": "untracked"},
        ), TODAY)
        self.assertEqual(chosen["pins"], [])
        self.assertEqual(len(chosen["unfixed"]), 2)

    def test_critical_fix_skips_the_cooldown(self):
        chosen = deps.select_security(plan(
            updates=[update("python", "3.15.2", "3.15.3", "same-series",
                            published=FOUR_DAYS_AGO)],
            advisories=[advisory("python", "CVE-crit", cvss=9.8, fix="3.15.3",
                                 fix_kind="same-series")],
        ), TODAY)
        self.assertEqual(chosen["pins"][0]["to"], "3.15.3")


class MaintenanceSelectionTests(unittest.TestCase):
    def test_tuesday_takes_patch_and_dated_data(self):
        chosen = deps.select_maintenance(plan(
            updates=[
                update("python", "3.15.2", "3.15.3", "same-series"),
                update("linux-firmware", "20261019", "20261224", "same-series"),
                update("intel-microcode", "20260925", "20261110", "same-series"),
                update("tzdata", "2026f", "2026g", "same-series"),
            ],
        ), TODAY)
        sources = sorted(pin["source"] for pin in chosen["pins"])
        self.assertEqual(sources, ["intel-microcode", "linux-firmware",
                                   "python", "tzdata"])

    def test_maintenance_still_ships_when_feature_updates_are_pending(self):
        chosen = deps.select_maintenance(plan(
            updates=[
                update("python", "3.15.2", "3.15.3", "same-series"),
                update("curl", "8.23.0", "8.24.0", "newer-series"),
                update("openssl", "3.5.10", "4.1.1", "newer-major"),
                update("u-boot", "2026.07", "2026.10", "same-series",
                       tracking="follows"),
            ],
        ), TODAY)
        self.assertEqual([pin["source"] for pin in chosen["pins"]], ["python"])

    def test_non_critical_cve_waits_for_maintenance_if_fix_is_a_patch(self):
        chosen = deps.select_maintenance(plan(
            updates=[update("shadow", "4.20.4", "4.20.5", "same-series")],
            advisories=[advisory("shadow", "CVE-low", cvss=5.0, fix="4.20.5",
                                 fix_kind="same-series")],
        ), TODAY)
        self.assertEqual(chosen["pins"][0]["source"], "shadow")

    def test_non_critical_feature_fix_is_not_taken(self):
        chosen = deps.select_maintenance(plan(
            updates=[update("curl", "8.23.0", "8.24.0", "newer-series")],
            advisories=[advisory("curl", "CVE-low", cvss=5.0, fix="8.24.0",
                                 fix_kind="newer-series")],
        ), TODAY)
        self.assertEqual(chosen["pins"], [])

    def test_patch_younger_than_five_days_waits(self):
        chosen = deps.select_maintenance(plan(
            updates=[update("python", "3.15.2", "3.15.3", "same-series",
                            published=FOUR_DAYS_AGO)],
        ), TODAY)
        self.assertEqual(chosen["pins"], [])

    def test_patch_five_days_old_is_taken(self):
        chosen = deps.select_maintenance(plan(
            updates=[update("python", "3.15.2", "3.15.3", "same-series",
                            published=FIVE_DAYS_AGO)],
        ), TODAY)
        self.assertEqual(chosen["pins"][0]["to"], "3.15.3")

    def test_maintenance_does_not_run_on_other_days(self):
        chosen = deps.select_maintenance(plan(
            updates=[update("python", "3.15.2", "3.15.3", "same-series")],
        ), date(2026, 12, 21))  # Monday
        self.assertEqual(chosen["pins"], [])
        self.assertFalse(chosen["run"])

    def test_maintenance_includes_part_of_siblings(self):
        chosen = deps.select_maintenance(plan(
            updates=[update("qt6-base", "6.12.0", "6.12.1", "same-series")],
            parts={"qt6-svg": "qt6-base"},
        ), TODAY)
        sources = sorted(pin["source"] for pin in chosen["pins"])
        self.assertEqual(sources, ["qt6-base", "qt6-svg"])

    def test_undated_patch_waits(self):
        chosen = deps.select_maintenance(plan(
            updates=[update("python", "3.15.2", "3.15.3", "same-series",
                            published=None)],
        ), TODAY)
        self.assertEqual(chosen["pins"], [])


class VersionAndUrlTests(unittest.TestCase):
    def test_next_bunix_version_increments_the_last_number(self):
        self.assertEqual(deps.next_bunix_version("0.5.6"), "0.5.7")

    def test_rewrite_url_replaces_the_old_version(self):
        url = "https://www.python.org/ftp/python/3.15.2/Python-3.15.2.tar.xz"
        self.assertEqual(
            deps.rewrite_url(url, "3.15.2", "3.15.3"),
            "https://www.python.org/ftp/python/3.15.3/Python-3.15.3.tar.xz")

    def test_rewrite_sqlite_autoconf_id(self):
        url = "https://www.sqlite.org/2026/sqlite-autoconf-3540100.tar.gz"
        rewritten = deps.rewrite_url(url, "3.54.1", "3.54.2")
        self.assertIn("sqlite-autoconf-3540200", rewritten)

    def test_rewrite_url_fails_when_the_version_is_absent(self):
        self.assertIsNone(deps.rewrite_url(
            "https://codeload.github.com/aurora-silicon/linux/tar.gz/ca5ea53",
            "7.3.0", "7.3.1"))


class PlanShapeTests(unittest.TestCase):
    def test_nvd_cvss_is_read_from_the_cve_metrics(self):
        item = {"cve": {"id": "CVE-2026-1", "metrics": {
            "cvssMetricV31": [{"cvssData": {"baseScore": 9.8}}]}}}
        self.assertEqual(deps.nvd_cvss(item), 9.8)

    def test_nvd_falls_back_to_earlier_cvss(self):
        item = {"cve": {"metrics": {
            "cvssMetricV30": [{"cvssData": {"baseScore": 9.0}}]}}}
        self.assertEqual(deps.nvd_cvss(item), 9.0)


if __name__ == "__main__":
    unittest.main()
