import DPYCAuthKit
import Foundation
import PricingStudioCore
import SwiftData

// MARK: - kind-0 Profile (NIP-01)

/// NIP-01 kind-0 profile metadata. `picture`/`banner` are public URLs
/// (Iconify SVGs, hosted images) — never bitmap bytes. nil optionals are
/// omitted from the JSON (synthesized `encodeIfPresent`).
struct NostrProfileMetadata: Codable, Sendable, Equatable {
    var name: String? = nil
    var display_name: String? = nil
    var about: String? = nil
    var picture: String? = nil
    var nip05: String? = nil
    var website: String? = nil
    var lud16: String? = nil
    var banner: String? = nil

    /// Trim whitespace and drop empty strings so blank fields don't publish.
    func normalized() -> NostrProfileMetadata {
        func clean(_ s: String?) -> String? {
            let t = s?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t?.isEmpty ?? true) ? nil : t
        }
        return NostrProfileMetadata(
            name: clean(name), display_name: clean(display_name), about: clean(about),
            picture: clean(picture), nip05: clean(nip05), website: clean(website),
            lud16: clean(lud16), banner: clean(banner)
        )
    }
}

enum NostrProfileError: LocalizedError {
    case noSigningKey

    var errorDescription: String? {
        switch self {
        case .noSigningKey:
            return "No signing key (nsec) is held for this identity. Profiles are signed by your own key — add the nsec first."
        }
    }
}

/// Read and publish a holder's own Nostr kind-0 profile. Studio signs with the
/// identity's Keychain nsec and publishes straight to relays — self-sovereign,
/// no nsec ever leaves the device, no operator/MCP intermediary. `picture` is a
/// public URL (no image upload).
struct NostrProfileService {
    let relayService: NostrRelayService

    init(relayService: NostrRelayService = NostrRelayService()) {
        self.relayService = relayService
    }

    /// Read the latest kind-0 for `npub` from relays. nil if none / unreachable.
    func fetch(npub: String) async -> NostrProfileMetadata? {
        guard let hex = try? NostrKeyService.publicKeyHexFromNpub(npub) else { return nil }
        guard let event = await relayService.fetchProfileEvent(pubkeyHex: hex),
              let data = event.content.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(NostrProfileMetadata.self, from: data)
    }

    /// Sign a kind-0 with `npub`'s Keychain nsec and publish to relays.
    func publish(npub: String, metadata: NostrProfileMetadata) async throws -> [(URL, Bool, String)] {
        guard let nsec = KeychainService.loadNsec(forNpub: npub) else {
            throw NostrProfileError.noSigningKey
        }
        let privHex = try NostrKeyService.privateKeyHexFromNsec(nsec)
        let pubHex = try NostrKeyService.publicKeyHexFromNpub(npub)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        let content = String(
            data: try encoder.encode(metadata.normalized()), encoding: .utf8
        ) ?? "{}"

        let event = try NostrEvent.signed(
            kind: .metadata, content: content, tags: [],
            privateKeyHex: privHex, publicKeyHex: pubHex
        )
        return await relayService.publish(event)
    }

    /// The profile `npub` would carry once it claims `nip05` under `displayName`:
    /// the relays' current kind-0 with `nip05` set and `display_name` set to
    /// Studio's Display Name. `name` follows too where it is empty or still reads
    /// the old display name; a `name` chosen on its own (a handle such as
    /// `thebrain-mcp`) is kept. Every other field is kept, because a kind-0
    /// replaces the whole profile.
    ///
    /// 2026-11-20: Task Booth was renamed in Studio and nothing published; the
    /// name was filled only when empty, so the relays kept "TaskQueue MCP".
    static func merged(
        _ current: NostrProfileMetadata?, nip05: String?, displayName: String
    ) -> NostrProfileMetadata {
        var meta = current?.normalized() ?? NostrProfileMetadata()
        meta.nip05 = nip05
        let shown = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !shown.isEmpty {
            let name = meta.name ?? ""
            if name.isEmpty || name == (meta.display_name ?? "") { meta.name = shown }
            meta.display_name = shown
        }
        return meta.normalized()
    }

    /// Whether the relays' profile for `npub` already reads as Studio would
    /// publish it: claiming `nip05`, under `displayName`.
    func matches(npub: String, nip05: String?, displayName: String) async -> Bool {
        let current = await fetch(npub: npub)?.normalized()
        return current == Self.merged(current, nip05: nip05, displayName: displayName)
    }

    /// Publish `npub`'s profile claiming `nip05` under `displayName`, signed by its Keychain nsec.
    /// Does nothing when no nsec is held or the relays already match.
    func publishNip05(npub: String, nip05: String?, displayName: String) async throws {
        guard KeychainService.loadNsec(forNpub: npub) != nil else { return }
        let current = await fetch(npub: npub)?.normalized()
        let meta = Self.merged(current, nip05: nip05, displayName: displayName)
        guard meta != current else { return }
        _ = try await publish(npub: npub, metadata: meta)
    }

    /// A Save's NIP-05: hold an `@tollbooth-dpyc.org` name in tollbooth-relay's
    /// `nostr.json` (or free the one `previousNip05` held), then publish the
    /// kind-0 claiming it. Throws why it fell short, so the sheet can say so;
    /// the kind-0 is not published while the relay refuses the name, so a
    /// profile never claims a name `nostr.json` does not verify.
    func saveNip05(
        npub: String,
        previousNpub: String? = nil,
        previousNip05: String?,
        nip05: String?,
        displayName: String,
        vouchers: [String]
    ) async throws {
        try await Self.registerNip05(
            npub: npub, previousNpub: previousNpub,
            previousNip05: previousNip05, nip05: nip05, vouchers: vouchers
        )
        try await publishNip05(npub: npub, nip05: nip05, displayName: displayName)
    }

    /// Register, rename or clear `npub`'s `@tollbooth-dpyc.org` name with
    /// NIP-86 `setnip05`. Names on other domains are left alone. When the
    /// key was rotated (`previousNpub`), the old pubkey's name is freed first
    /// so the new one can take it. Signers are `npub`'s own key, then each
    /// voucher's: an identity the relay does not trust yet (a new one) is
    /// vouched for by one it does.
    static func registerNip05(
        npub: String,
        previousNpub: String? = nil,
        previousNip05: String?,
        nip05: String?,
        vouchers: [String],
        registrar: TollboothNip05Registrar = TollboothNip05Registrar()
    ) async throws {
        if let previousNpub, previousNpub != npub,
           let local = TollboothNip05.localPart(of: previousNip05) {
            _ = try await registrar.apply(
                .clear(local: local),
                pubkeyHex: try NostrKeyService.publicKeyHexFromNpub(previousNpub),
                signers: signers(for: previousNpub, vouchers: vouchers)
            )
        }
        let change = TollboothNip05.change(from: previousNip05, to: nip05)
        guard change != .none else { return }
        _ = try await registrar.apply(
            change,
            pubkeyHex: try NostrKeyService.publicKeyHexFromNpub(npub),
            signers: signers(for: npub, vouchers: vouchers)
        )
    }

    /// NIP-98 signers for `npub` from the Keychain, in `Nip86Signer.candidateNpubs` order.
    static func signers(for npub: String, vouchers: [String]) -> [Nip86Signer] {
        Nip86Signer.candidateNpubs(for: npub, vouchers: vouchers).compactMap { candidate in
            guard let nsec = KeychainService.loadNsec(forNpub: candidate),
                  let privateKeyHex = try? NostrKeyService.privateKeyHexFromNsec(nsec),
                  let publicKeyHex = try? NostrKeyService.publicKeyHexFromNpub(candidate)
            else { return nil }
            return Nip86Signer(privateKeyHex: privateKeyHex, publicKeyHex: publicKeyHex)
        }
    }

    /// The identities whose keys may vouch for a new name: Authorities (Prime
    /// first), then Operators, then Patrons. Only those with a Keychain nsec sign.
    @MainActor
    static func voucherNpubs(in context: ModelContext) -> [String] {
        let authorities = ((try? context.fetch(FetchDescriptor<Authority>())) ?? [])
            .sorted { $0.isPrime && !$1.isPrime }
        let operators = (try? context.fetch(FetchDescriptor<Operator>())) ?? []
        let patrons = (try? context.fetch(FetchDescriptor<Patron>())) ?? []
        return authorities.map(\.npub) + operators.map(\.npub) + patrons.map(\.npub)
    }
}
