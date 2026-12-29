// swift-tools-version: 6.0
import PackageDescription

// PricingStudioCore — host-free pure-logic extracted from the app so its tests
// run in CI via `swift test` (no simulator, no app launch). Slices:
// Secure-Courier request forms (CourierForm, CourierPayload), resuming an
// already-open credential channel onto the ready card from the form DM the
// mailbox already holds (CourierChannelResume), npub-proof approval classification
// (ProofApprovalService), proof provenance, notification prefs (including Approvals
// Only and Approvals-on-Watch banner suppression), the Watchifier HTTPS client
// (WatchifierClient), multi-identity Watch registration and pending merge
// (WatchApprovalRoster), the Watch poll/register cadence that keeps the
// wrist from hammering Watchifier (WatchTrafficGuard, one wire for pending,
// register, and publish, including Restart's cancel that keeps the floor),
// the pushed-request payload (WatchPushPayload), the persisted pending-focus
// state machine (WatchPendingFocus) that remembers why a push just buzzed,
// the roster walk that resumes uncovered keys and spaces full passes
// (WatchRosterCadence), the pending queue that keeps every wrap a later
// push did not name (WatchPendingQueue), and the register ledger,
// the Watch build line and TestFlight update
// notice (WatchBuildInfo), screening mismatched npub/nsec pairs
// (PatronIdentityFilter), Watch face copy (WatchAllowAccessFace), Grant Proxy
// routing and the confirmation hold (WatchRootRouting, WatchOutcomeHold), the
// Courier Bridge wake doctrine
// (CourierBridgeDoctrine), content-free wake recognition +
// device-token registration shape (CourierBridgeWake), live-subscription
// roster reconciliation (SubscriptionRoster, issue #148), OpenRouter
// per-role model selection + request building (ModelRole / OpenRouterRequestBuilder,
// issue #161), and Patron detail reload rules so switching sidebar Patrons
// drops the previous Patron's invoices and NWC rows (PatronDetailReload),
// Patron Active Grants decoding, fleet fan-out, and revoke batching,
// and Agentic Pay payment_approval parsing, consent, NIP-47 pay_invoice,
// consent drain / watermark rules, iPhone Watchifier registration, and
// DPYC relay-registry cache / Secure Courier rendezvous inclusion
// (PaymentApproval, NWCClient, PaymentConsentInbox, WatchifierPhoneRegistration,
// RelayRegistry),
// and in-memory fleet observability (NodeVitals decoding, lens weighting,
// vendor-edge filtering, Layer 1 + Layer 2 vendor-edge merge, topology
// canvas zoom / fit-to-screen, Fleet Telemetry Bar aggregation, and Layer 2
// vendor-spend snapshot decoding / operator-slug reconciliation,
// concurrent fleet vitals streaming so topology nodes light up as
// each `service_status` read returns, and Authority read refresh policy
// so a manual Refresh or courier delivery skips the hourly vendor-spend
// cache while automatic polls honor it),
// operator setup diagnosis so an Oracle-adopted operator is never shown as
// unregistered (OperatorSetupDiagnosis, OracleMemberLookup),
// and Prefect Horizon / FastMCP Gateway `/api/v0` metrics (HorizonMetricsClient,
// HorizonTargetResolver, HorizonMetricsPresentation, HorizonTopology,
// HorizonFleetAggregator, HorizonAccountPresenter) so operator observability
// and Network Topology can read live usage, deployments, log volume,
// hosting edges, org billing, and fleet rollups from a Horizon API key).
// Mirrors the DPYCAuthKit local-package pattern.
let package = Package(
    name: "PricingStudioCore",
    platforms: [
        .iOS(.v17),
        .watchOS(.v10),
        .macOS(.v14),
    ],
    products: [
        .library(name: "PricingStudioCore", targets: ["PricingStudioCore"]),
    ],
    dependencies: [
        .package(path: "../DPYCAuthKit"),
    ],
    targets: [
        .target(
            name: "PricingStudioCore",
            dependencies: [
                .product(name: "DPYCAuthKit", package: "DPYCAuthKit"),
            ]
        ),
        .testTarget(
            name: "PricingStudioCoreTests",
            dependencies: [
                "PricingStudioCore",
                .product(name: "DPYCAuthKit", package: "DPYCAuthKit"),
            ],
            // Golden courier forms copied from tollbooth-dpyc
            // tests/fixtures/courier_form/ — the cross-repo contract.
            resources: [.copy("Fixtures")]
        ),
    ]
)
