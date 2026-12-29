"""Enable the App ID capabilities the app's entitlements need, then regenerate
the App Store profile.

One-shot companion to the release pipeline, run when an entitlement change
(e.g. adding aps-environment or associated domains) invalidates the existing
distribution profile. The capabilities come from the entitlements file itself,
so a new entitlement only needs a line in CAPABILITY_FOR_ENTITLEMENT.
Reuses the release pipeline's App Store Connect API-key secrets via
asc_common.

Re-enabling a capability that is already on still modifies the App ID, and
Apple then marks every OTHER profile for that App ID invalid. The iOS
profile "PricingStudio AppStore" and the Mac Catalyst profile
"PricingStudio Mac AppStore" share one App ID, so the script reads the
App ID's existing capabilities first and only enables the missing ones.
A run that changes no capability leaves the other profiles alone.

When a capability really is enabled, Apple invalidates the App ID's other
profiles. That run therefore regenerates every App Store profile of the
App ID (the requested one plus its siblings, such as "PricingStudio
AppStore" and "PricingStudio Mac AppStore"), so no run leaves a sibling
profile invalid.

Steps:
  1. Find the bundle ID resource for --bundle-id.
  2. Read the capabilities already enabled on the App ID, and enable only
     the ones the entitlements file declares that are missing.
  3. Find the newest valid Apple Distribution certificate.
  4. Delete any existing profile named --profile-name (profiles are immutable;
     a capability change makes the old one stale). If step 2 enabled a
     capability, do the same for every other App Store profile of the App ID.
  5. Create a fresh distribution profile with the SAME name, so
     ExportOptions-appstore.plist keeps working unchanged. watchOS App
     Store profiles use profile type IOS_APP_STORE as well; the Mac Catalyst
     profile ("PricingStudio Mac AppStore") uses MAC_CATALYST_APP_STORE.

Keychain Sharing is not an App Store Connect capability type. The API
cannot enable it. When the entitlements file lists keychain-access-groups,
this script prints the groups and continues with the capabilities it can
enable. Turn Keychain Sharing on for the App ID in Certificates,
Identifiers & Profiles (group suffix, without the Team ID prefix) before
regenerating the profile, or the new profile will not authorize the group.
"""

from __future__ import annotations

import argparse
import plistlib
from datetime import datetime, timezone
from pathlib import Path

from asc_common import api, fail, first_error_detail, make_token

#: Entitlement key → App Store Connect capability type. iCloud is left out on
#: purpose: it needs container settings the API sets separately, and it is
#: already enabled on the App ID.
CAPABILITY_FOR_ENTITLEMENT = {
    "aps-environment": "PUSH_NOTIFICATIONS",
    "com.apple.developer.associated-domains": "ASSOCIATED_DOMAINS",
}


def load_entitlements(entitlements: Path) -> dict:
    return plistlib.loads(entitlements.read_bytes())


def capabilities_for(entitlements: Path) -> list[str]:
    """The capability types the entitlements file needs, in a stable order."""
    declared = load_entitlements(entitlements)
    return [cap for key, cap in CAPABILITY_FOR_ENTITLEMENT.items() if key in declared]


def note_keychain_groups(entitlements: Path) -> None:
    """Keychain Sharing has no ASC capabilityType. Say so, do not POST it."""
    groups = load_entitlements(entitlements).get("keychain-access-groups") or []
    if not groups:
        return
    print("Keychain Sharing groups declared in the entitlements file:")
    for group in groups:
        suffix = group.removeprefix("$(AppIdentifierPrefix)")
        print(f"  {group}")
        if suffix != group:
            print(f"    portal group (no Team ID prefix): {suffix}")
    print("App Store Connect has no KEYCHAIN_SHARING capability type, so this")
    print("script cannot enable it. Enable Keychain Sharing on the App ID in")
    print("Certificates, Identifiers & Profiles before relying on the profile")
    print("this script regenerates. A profile created first will omit the group.")


def find_bundle_id(token: str, identifier: str) -> str:
    status, data = api("GET", "/v1/bundleIds", token,
                       query={"filter[identifier]": identifier})
    if status != 200:
        fail(f"Could not list bundle IDs (HTTP {status}).", data)
    matches = [b for b in data.get("data", [])
               if b["attributes"].get("identifier") == identifier]
    if not matches:
        fail(f"No bundle ID resource found for '{identifier}'.")
    return matches[0]["id"]


def enabled_capabilities(token: str, bundle_resource_id: str) -> set[str]:
    """The capability types already enabled on the App ID."""
    status, data = api(
        "GET", f"/v1/bundleIds/{bundle_resource_id}/bundleIdCapabilities", token,
        query={"fields[bundleIdCapabilities]": "capabilityType", "limit": "200"},
    )
    if status != 200:
        fail(f"Could not list the App ID's capabilities (HTTP {status}).", data)
    return {c["attributes"].get("capabilityType") for c in data.get("data", [])}


def enable_capability(token: str, bundle_resource_id: str, capability: str) -> bool:
    """Enable a missing capability. Returns True if the App ID changed."""
    status, data = api("POST", "/v1/bundleIdCapabilities", token, body={
        "data": {
            "type": "bundleIdCapabilities",
            "attributes": {"capabilityType": capability},
            "relationships": {
                "bundleId": {
                    "data": {"type": "bundleIds", "id": bundle_resource_id}
                }
            },
        }
    })
    if status == 201:
        print(f"{capability} ENABLED on the App ID.")
        return True
    detail = first_error_detail(data)
    if status in (400, 409) and ("already" in detail.lower() or "duplicate" in detail.lower()):
        print(f"{capability} already enabled — OK.")
        return False
    fail(f"Could not enable {capability} (HTTP {status}): {detail}", data)


def find_distribution_cert(token: str) -> str:
    status, data = api("GET", "/v1/certificates", token, query={
        "filter[certificateType]": "DISTRIBUTION",
        "limit": "20",
    })
    if status != 200:
        fail(f"Could not list certificates (HTTP {status}).", data)
    now = datetime.now(timezone.utc)
    certs = sorted(data.get("data", []),
                   key=lambda c: c["attributes"].get("expirationDate", ""),
                   reverse=True)
    for cert in certs:
        expires = cert["attributes"].get("expirationDate", "")
        try:
            if datetime.fromisoformat(expires.replace("Z", "+00:00")) > now:
                print(f"Using distribution certificate {cert['id']} "
                      f"(expires {expires}).")
                return cert["id"]
        except ValueError:
            continue
    fail("No valid Apple Distribution certificate found.")


def app_store_profiles(token: str, bundle_resource_id: str) -> dict[str, str]:
    """Name → profileType of every App Store profile of the App ID."""
    status, data = api(
        "GET", f"/v1/bundleIds/{bundle_resource_id}/profiles", token,
        query={"fields[profiles]": "name,profileType", "limit": "200"},
    )
    if status != 200:
        fail(f"Could not list the App ID's profiles (HTTP {status}).", data)
    profiles = {}
    for profile in data.get("data", []):
        attrs = profile["attributes"]
        if attrs.get("profileType", "").endswith("_APP_STORE"):
            profiles[attrs["name"]] = attrs["profileType"]
    return profiles


def delete_stale_profiles(token: str, name: str) -> None:
    status, data = api("GET", "/v1/profiles", token,
                       query={"filter[name]": name})
    if status != 200:
        fail(f"Could not list profiles (HTTP {status}).", data)
    for profile in data.get("data", []):
        pid = profile["id"]
        status, resp = api("DELETE", f"/v1/profiles/{pid}", token)
        if status not in (204, 404):
            fail(f"Could not delete stale profile {pid} (HTTP {status}).", resp)
        print(f"Deleted stale profile {pid} ('{name}').")


def create_profile(token: str, name: str, bundle_resource_id: str, cert_id: str,
                   profile_type: str) -> None:
    status, data = api("POST", "/v1/profiles", token, body={
        "data": {
            "type": "profiles",
            "attributes": {"name": name, "profileType": profile_type},
            "relationships": {
                "bundleId": {
                    "data": {"type": "bundleIds", "id": bundle_resource_id}
                },
                "certificates": {
                    "data": [{"type": "certificates", "id": cert_id}]
                },
            },
        }
    })
    if status != 201:
        fail(f"Could not create profile (HTTP {status}): "
             f"{first_error_detail(data)}", data)
    attrs = data["data"]["attributes"]
    print(f"Created profile '{attrs['name']}' "
          f"(id {data['data']['id']}, expires {attrs.get('expirationDate')}).")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle-id", default="com.tollbooth.dpyc.PricingStudio")
    parser.add_argument("--profile-name", default="PricingStudio AppStore")
    parser.add_argument("--entitlements", default="PricingStudio/PricingStudio.entitlements",
                        type=Path)
    parser.add_argument("--profile-type", default="IOS_APP_STORE",
                        help="ASC profileType. watchOS App Store profiles use IOS_APP_STORE; "
                             "Mac Catalyst uses MAC_CATALYST_APP_STORE.")
    args = parser.parse_args()

    token = make_token()
    bundle_resource_id = find_bundle_id(token, args.bundle_id)
    note_keychain_groups(args.entitlements)
    already_enabled = enabled_capabilities(token, bundle_resource_id)
    # Listed before any capability change, which can invalidate profiles.
    siblings = app_store_profiles(token, bundle_resource_id)
    capability_changed = False
    for capability in capabilities_for(args.entitlements):
        if capability in already_enabled:
            print(f"{capability} already enabled — OK.")
            continue
        if enable_capability(token, bundle_resource_id, capability):
            capability_changed = True

    # The requested profile always; its siblings only when a capability
    # change invalidated them.
    targets = {args.profile_name: args.profile_type}
    if capability_changed:
        print("A capability changed, so every App Store profile of this App ID "
              "is regenerated.")
        for name, profile_type in siblings.items():
            targets.setdefault(name, profile_type)

    cert_id = find_distribution_cert(token)
    for name, profile_type in targets.items():
        delete_stale_profiles(token, name)
        create_profile(token, name, bundle_resource_id, cert_id, profile_type)
    print("Done. The next testflight.yml run fetches this profile automatically.")


if __name__ == "__main__":
    main()
