import SwiftUI
import PricingStudioCore

/// Compact Patron identity: avatar, name, nsec status, created time, npub, NIP-05.
struct PatronDetailHeader: View {
    let patron: Patron

    private var hasNsec: Bool {
        KeychainService.loadNsec(forNpub: patron.npub) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                titleRow(showsCreatedOnTrailing: true)
                VStack(alignment: .leading, spacing: 2) {
                    titleRow(showsCreatedOnTrailing: false)
                    createdCaption
                }
            }

            Text(PatronDetailPresentation.identityLine(npub: patron.npub, nip05: patron.nip05))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
                .accessibilityIdentifier("patronIdentityLine")
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("patronDetailHeader")
    }

    private func titleRow(showsCreatedOnTrailing: Bool) -> some View {
        HStack(spacing: 8) {
            PatronAvatar(pictureURL: patron.pictureURL, size: 28)

            Text(patron.displayName)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.tail)

            Image(systemName: PatronDetailPresentation.nsecSymbolName(hasNsec: hasNsec))
                .font(.subheadline)
                .foregroundStyle(hasNsec ? Color.green : Color.secondary)
                .accessibilityLabel(PatronDetailPresentation.nsecAccessibilityLabel(hasNsec: hasNsec))
                .accessibilityIdentifier("patronNsecStatus")

            if showsCreatedOnTrailing {
                Spacer(minLength: 8)
                createdCaption
            }
        }
    }

    private var createdCaption: some View {
        Text(PatronDetailPresentation.createdCaption(addedAt: patron.addedAt))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .layoutPriority(1)
            .accessibilityIdentifier("patronCreatedCaption")
    }
}
