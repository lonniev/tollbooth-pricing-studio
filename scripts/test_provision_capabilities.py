"""Unit tests for scripts/provision_capabilities.py.

Run from the repo root:  python3 -m unittest discover -s scripts -p 'test_*.py'

The App Store Connect API is replaced by an in-memory fake, so these tests
need no network, no secrets, and no third-party packages.
"""

from __future__ import annotations

import contextlib
import io
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPTS))

# asc_common imports PyJWT, which the provisioning workflow installs but a
# plain checkout may not have. The tests never sign a token.
try:
    import jwt  # noqa: F401
except ImportError:
    sys.modules["jwt"] = types.ModuleType("jwt")

import provision_capabilities as pc

BUNDLE = "com.tollbooth.dpyc.PricingStudio"
RESOURCE = "BUNDLE1"
ENTITLEMENTS = SCRIPTS.parent / "PricingStudio" / "PricingStudio.entitlements"


class FakeASC:
    """Just enough of the App Store Connect API for the provisioning script."""

    def __init__(self, capabilities, profiles=()):
        self.capabilities = list(capabilities)
        self.profiles = [dict(p) for p in profiles]
        self.calls = []
        self.created = 0

    def api(self, method, path, token, body=None, query=None):
        self.calls.append((method, path))
        if method == "GET" and path == "/v1/bundleIds":
            return 200, {"data": [{"id": RESOURCE, "attributes": {"identifier": BUNDLE}}]}
        if method == "GET" and path == f"/v1/bundleIds/{RESOURCE}/bundleIdCapabilities":
            if "limit" in (query or {}):
                # The real API rejects paging on this relationship (HTTP 400).
                return 400, {"errors": [{"status": "400", "detail":
                    "The parameter 'limit' can not be used with this request"}]}
            return 200, {"data": [
                {"id": f"CAP{i}", "attributes": {"capabilityType": c}}
                for i, c in enumerate(self.capabilities)
            ]}
        if method == "GET" and path == f"/v1/bundleIds/{RESOURCE}/profiles":
            return 200, {"data": self.profiles}
        if method == "POST" and path == "/v1/bundleIdCapabilities":
            self.capabilities.append(body["data"]["attributes"]["capabilityType"])
            return 201, {"data": {"id": "CAPNEW"}}
        if method == "GET" and path == "/v1/certificates":
            return 200, {"data": [{"id": "CERT1", "attributes": {
                "expirationDate": "2099-01-01T00:00:00.000+00:00"}}]}
        if method == "GET" and path == "/v1/profiles":
            name = query["filter[name]"]
            return 200, {"data": [p for p in self.profiles if p["attributes"]["name"] == name]}
        if method == "DELETE" and path.startswith("/v1/profiles/"):
            pid = path.rsplit("/", 1)[1]
            self.profiles = [p for p in self.profiles if p["id"] != pid]
            return 204, {}
        if method == "POST" and path == "/v1/profiles":
            self.created += 1
            attrs = dict(body["data"]["attributes"], profileState="ACTIVE")
            pid = f"NEW{self.created}"
            self.profiles.append({"id": pid, "attributes": attrs})
            return 201, {"data": {"id": pid, "attributes": attrs}}
        raise AssertionError(f"unexpected call {method} {path}")

    def writes(self):
        return [c for c in self.calls if c[0] in ("POST", "PATCH", "DELETE")
                and c[1] != "/v1/profiles"]


def profile(pid, name, profile_type):
    return {"id": pid, "attributes": {"name": name, "profileType": profile_type,
                                      "profileState": "ACTIVE"}}


class ProvisionCapabilitiesTest(unittest.TestCase):
    def run_script(self, fake, *extra):
        argv = ["provision_capabilities.py", "--bundle-id", BUNDLE,
                "--entitlements", str(ENTITLEMENTS), *extra]
        out = io.StringIO()
        with mock.patch.object(pc, "api", fake.api), \
                mock.patch.object(pc, "make_token", lambda: "token"), \
                mock.patch.object(sys, "argv", argv), \
                contextlib.redirect_stdout(out):
            pc.main()
        return out.getvalue()

    def test_entitlements_need_push_and_associated_domains(self):
        self.assertEqual(pc.capabilities_for(ENTITLEMENTS),
                         ["PUSH_NOTIFICATIONS", "ASSOCIATED_DOMAINS"])

    def test_already_enabled_capabilities_are_not_written(self):
        fake = FakeASC(["IN_APP_PURCHASE", "PUSH_NOTIFICATIONS", "ASSOCIATED_DOMAINS"],
                       [profile("MAC1", "PricingStudio Mac AppStore", "MAC_CATALYST_APP_STORE")])
        out = self.run_script(fake)
        self.assertEqual(fake.writes(), [])
        self.assertIn("PUSH_NOTIFICATIONS already enabled — OK.", out)
        self.assertIn("ASSOCIATED_DOMAINS already enabled — OK.", out)
        # The requested iOS profile is still regenerated.
        self.assertIn(("POST", "/v1/profiles"), fake.calls)
        # The Mac profile for the same App ID is left alone.
        self.assertIn("MAC1", [p["id"] for p in fake.profiles])
        self.assertNotIn(("DELETE", "/v1/profiles/MAC1"), fake.calls)

    def test_missing_capability_is_enabled(self):
        fake = FakeASC(["PUSH_NOTIFICATIONS"])
        out = self.run_script(fake)
        self.assertEqual(fake.writes(), [("POST", "/v1/bundleIdCapabilities")])
        self.assertIn("ASSOCIATED_DOMAINS", fake.capabilities)
        self.assertIn("PUSH_NOTIFICATIONS already enabled — OK.", out)
        self.assertIn("ASSOCIATED_DOMAINS ENABLED on the App ID.", out)

    def test_no_capabilities_enables_all_declared(self):
        fake = FakeASC([])
        self.run_script(fake)
        self.assertEqual(fake.writes(), [("POST", "/v1/bundleIdCapabilities")] * 2)
        self.assertEqual(sorted(fake.capabilities),
                         ["ASSOCIATED_DOMAINS", "PUSH_NOTIFICATIONS"])

    def test_capability_list_failure_stops_before_any_write(self):
        fake = FakeASC(["PUSH_NOTIFICATIONS", "ASSOCIATED_DOMAINS"])
        real = fake.api

        def failing(method, path, token, body=None, query=None):
            if path.endswith("/bundleIdCapabilities") and method == "GET":
                return 500, {"errors": [{"detail": "boom"}]}
            return real(method, path, token, body, query)

        fake.api = failing
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
            self.run_script(fake)
        self.assertEqual([c for c in fake.calls if c[0] != "GET"], [])

    def active_profiles(self, fake):
        return {p["attributes"]["name"]: p["attributes"]["profileType"]
                for p in fake.profiles if p["attributes"]["profileState"] == "ACTIVE"}

    def test_capability_change_regenerates_every_app_store_sibling(self):
        fake = FakeASC(["PUSH_NOTIFICATIONS"], [
            profile("IOS1", "PricingStudio AppStore", "IOS_APP_STORE"),
            profile("MAC1", "PricingStudio Mac AppStore", "MAC_CATALYST_APP_STORE"),
            profile("DEV1", "PricingStudio Development", "IOS_APP_DEVELOPMENT"),
        ])
        out = self.run_script(fake)
        self.assertIn("ASSOCIATED_DOMAINS ENABLED on the App ID.", out)
        self.assertIn(("DELETE", "/v1/profiles/IOS1"), fake.calls)
        self.assertIn(("DELETE", "/v1/profiles/MAC1"), fake.calls)
        # Development profiles are not App Store profiles and are left alone.
        self.assertNotIn(("DELETE", "/v1/profiles/DEV1"), fake.calls)
        self.assertEqual(self.active_profiles(fake), {
            "PricingStudio AppStore": "IOS_APP_STORE",
            "PricingStudio Mac AppStore": "MAC_CATALYST_APP_STORE",
            "PricingStudio Development": "IOS_APP_DEVELOPMENT",
        })

    def test_capability_change_from_mac_run_regenerates_ios_sibling(self):
        fake = FakeASC([], [
            profile("IOS1", "PricingStudio AppStore", "IOS_APP_STORE"),
            profile("MAC1", "PricingStudio Mac AppStore", "MAC_CATALYST_APP_STORE"),
        ])
        self.run_script(fake, "--profile-name", "PricingStudio Mac AppStore",
                        "--profile-type", "MAC_CATALYST_APP_STORE")
        self.assertIn(("DELETE", "/v1/profiles/IOS1"), fake.calls)
        self.assertIn(("DELETE", "/v1/profiles/MAC1"), fake.calls)
        self.assertEqual(self.active_profiles(fake), {
            "PricingStudio AppStore": "IOS_APP_STORE",
            "PricingStudio Mac AppStore": "MAC_CATALYST_APP_STORE",
        })

    def test_no_capability_change_leaves_sibling_alone(self):
        fake = FakeASC(["PUSH_NOTIFICATIONS", "ASSOCIATED_DOMAINS"], [
            profile("IOS1", "PricingStudio AppStore", "IOS_APP_STORE"),
            profile("MAC1", "PricingStudio Mac AppStore", "MAC_CATALYST_APP_STORE"),
        ])
        self.run_script(fake)
        self.assertIn(("DELETE", "/v1/profiles/IOS1"), fake.calls)
        self.assertNotIn(("DELETE", "/v1/profiles/MAC1"), fake.calls)
        self.assertIn("MAC1", [p["id"] for p in fake.profiles])


if __name__ == "__main__":
    unittest.main()
