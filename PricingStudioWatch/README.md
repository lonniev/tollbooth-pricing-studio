# Pricing Studio Watch

Independent watchOS app for Allow Access. It is **not** a member of
`PricingStudio.xcodeproj` and it is **not** embedded in the iOS archive.
`ExportOptions-appstore.plist` still maps only `com.tollbooth.dpyc.PricingStudio`.

The Watch holds its own APNs token. It does not use `WatchConnectivity`.
watchOS TN3135 blocks a raw relay WebSocket, so ciphertext moves over HTTPS
through [tollbooth-watchifier](https://github.com/lonniev/tollbooth-watchifier):

1. Register the APNs token (`POST /register`) with a NIP-98 header signed by the Patron key.
2. On a content-free push, or when the app is open, `GET /pending`.
3. Decrypt the kind-1059 wrap on the Watch, classify with `ProofApprovalService`, and check #243 provenance.
4. Sign the NIP-59 reply on the Watch and `POST /publish`.

The only screen is the Allow Access queue: operator, reason, duration, nonce, and an expiry countdown. Approve uses the notification action with `.authenticationRequired`. Reject is `.destructive` and sends no reply.

Until a Patron key is in the shared Keychain group, the app shows the pairing state and does not sign.

## Apple Developer Portal, when you are ready to sign

Do these before adding an Xcode target. Do not add the watch bundle to the iOS export plist until a Watch App Store profile exists.

1. Register the App ID `com.tollbooth.dpyc.PricingStudio.watchkitapp`.
2. Enable **Push Notifications** on that App ID.
3. Enable **Keychain Sharing** with the group `com.tollbooth.dpyc.PricingStudio.shared` on the Watch App ID. Add the same group to the iOS App ID in a follow-up, then point `KeychainService` at it so the iPhone writes the nsec this Watch reads. The iOS entitlements file is unchanged in this tree so the current App Store profile keeps signing.
4. Create (or reuse) an APNs Auth Key (`.p8`) and give it to tollbooth-watchifier. The bridge sends the content-free wake. The Watch never sees that key.
5. Create a **watchOS App Store** provisioning profile for `com.tollbooth.dpyc.PricingStudio.watchkitapp` (Team `JHPQNMW73Z`).
6. Add an independent watchOS target that uses `PricingStudioWatch/Info.plist` (`WKRunsIndependentlyOfCompanionApp = true`), `PricingStudioWatch.entitlements`, and the sources in this folder. Link `PricingStudioCore` and `DPYCAuthKit`. Do **not** embed the target in the iOS `PricingStudio` target.
7. After the profile exists, extend `ExportOptions-appstore.plist`, `scripts/provision_capabilities.py`, and `.github/workflows/testflight.yml` so the watch bundle exports beside the iOS app. Leave those files alone until then.

`DPYCAuthKit` already declares `.watchOS(.v10)`. `secp256k1.swift` 0.25.1 does not pin a platform list, so it follows the Watch target. This tree was not compiled as watchOS here; confirm that slice when the target is added.
