# Pricing Studio Watch

Independent watchOS app for Grant Proxy. It is a target of
`PricingStudio.xcodeproj` and it is embedded in the iOS app's `Watch`
folder, so the existing TestFlight pipeline ships both under the one App
Store Connect record. At runtime it does not depend on the iPhone:
`WKRunsIndependentlyOfCompanionApp` is true, and there is no
`WatchConnectivity` session.

The Watch holds its own APNs token. watchOS TN3135 blocks a raw relay
WebSocket, so ciphertext moves over HTTPS through
[tollbooth-watchifier](https://github.com/lonniev/tollbooth-watchifier):

1. Register the APNs token (`POST /register`) with a NIP-98 header signed by the Patron key. A token and identity that succeeded in the last day are not posted again.
2. On a push, or when the app is open, `GET /pending`. A push that carries `dpyc` (`eventId`, `recipient`) is written down before any network call. The tap stops a roster pass that was already walking, including one watchOS had suspended, and fetches that recipient alone. The face says "Opening the request…" until that request is on screen. The roster does not keep walking while the approval is up, and it waits out the foreground interval after Grant or Decline. An interrupted pass continues at the key it did not finish. The open face does not start a second full pass from the top inside that interval. All Clear is only a completed check that found nothing, and only when no push is still unresolved.
3. Decrypt the kind-1059 wrap on the Watch, classify `payment_approval` alongside `ProofApprovalService`, and check #243 provenance for Grant Proxy.
4. Sign the NIP-59 reply on the Watch and `POST /publish`. A payment Approve on a live invoice publishes a patron-signed consent self-DM; iPhone or iPad pays. Dry-run Approve and Deny reply to Agentic Pay from the Watch. NWC secrets stay off the Watch.

The Watch handles Grant Proxy and payment consent. Checking, pairing, opening a request, the queue, and All Clear are titled "Tollbooth DPYC...". A loaded npub-proof request is titled "Grant Proxy?". A `payment_approval` wrap opens "Approve Payment?" with the amount, origin, and Approve / Deny. A Grant Proxy request pins its three-part clue (the nonce, such as `bold-hawk-42`) under the title, where it stays while the screen scrolls to Approve. The person approves only if the app or agent that asked shows the same code. A nonce too long to pin wraps in full at the top of the scroll. One pending request opens on the decision itself: operator, reason, and the duration, chosen on that screen (`15 min`, `2 hours`, `1 day`, and the form's other `cache_duration` values, starting from the form's default). Provenance and the npub sit under Details. Two or more requests show a queue first, with each grant's clue on its row. A later push opens the request it named and leaves every earlier still-pending request in that queue. Grant or Decline of one request shows the next one that is still waiting. All Clear is only when none remain. Grant and Decline run on the decision screen. There is no notification action and no second local banner: Watchifier's "Grant Proxy?" alert is the tap that opens this screen. Grant Proxy Decline sends no reply. Payment Deny sends a signed `payment_approval_response`.

The iPhone writes the Patron nsec into the shared Keychain group
`$(AppIdentifierPrefix)com.tollbooth.dpyc.PricingStudio.shared`
(`JHPQNMW73Z.com.tollbooth.dpyc.PricingStudio.shared`). `KeychainService`
copies a key saved by an older build out of the private
application-identifier group, reads the shared copy back, and only then
removes the private item. Until that key is present, the Watch shows the
pairing state and does not sign.

The Watchifier address defaults to `https://watchifier.tollbooth-dpyc.com`
on the iPhone and on the Watch. A Patron who self-hosts replaces it in
Settings. The Watch reads the same preference.

`CFBundleShortVersionString` and `CFBundleVersion` expand
`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`, the same variables the
iOS app uses. `testflight.yml` passes one pair of values into the archive,
which applies to both targets, and then checks the built plists match.
The Watch target's Stamp Git Commit phase writes the short git commit
into `GitCommit.txt` from `GIT_COMMIT` or `GITHUB_SHA`. TestFlight sets
`GIT_COMMIT` to `github.sha`. All Clear shows the version, the build,
and that commit on one line.

Restart, on the trailing side of the title, clears the queue,
the face, and remembered decisions, cancels in-flight Watchifier calls, and
asks again through `WatchTrafficGuard`. It does not call `exit`, and it does
not send inside the guard's floor. A publish that has already left the wrist
can still land; the next poll is what shows it.

After App Store Connect accepts a build, the same workflow attaches
`watch-build.json` to that build's GitHub Release. The Watch reads
`releases/latest/download/watch-build.json` at most every four hours, on
launch and on Restart, and says nothing when the check fails. A newer build
number is the line "Update available, build N. Open TestFlight on your iPhone."

## Signing

Team `JHPQNMW73Z`. Both App IDs and App Store profiles are already active:

| Bundle ID | Profile |
|---|---|
| `com.tollbooth.dpyc.PricingStudio` | `PricingStudio AppStore` |
| `com.tollbooth.dpyc.PricingStudio.watchkitapp` | `PricingStudio Watch AppStore` |

The Watch App ID (`24C6M43V2P`) has Push Notifications. The Watch target's
Release configuration is manual: `DEVELOPMENT_TEAM = JHPQNMW73Z`,
`CODE_SIGN_STYLE = Manual`, `CODE_SIGN_IDENTITY = Apple Distribution`,
`PROVISIONING_PROFILE_SPECIFIER = PricingStudio Watch AppStore`.

`ExportOptions-appstore.plist` maps both bundle IDs. `testflight.yml`
fetches and installs both profiles before archiving.
`scripts/provision_capabilities.py` regenerates either profile
(`--bundle-id`, `--profile-name`, `--entitlements`, `--profile-type`).
watchOS App Store profiles use profile type `IOS_APP_STORE`. Keychain
Sharing is not an App Store Connect API capability; enable that group on
the App ID in the developer portal before regenerating a profile.

The target links `PricingStudioCore` and `DPYCAuthKit`. Both packages
declare `.watchOS(.v10)`. CI builds the `PricingStudioWatch` scheme for
the watchOS Simulator with `CODE_SIGNING_ALLOWED=NO`.
