import Observation
import SwiftData
import SwiftUI

/// A Patron, Operator or Authority sheet's NIP-05 Save: register (or free) the
/// `@tollbooth-dpyc.org` name with tollbooth-relay, publish the kind-0 claim,
/// and close only once that landed. When it did not, the sheet stays open and
/// shows why (a name another npub holds, no key the relay trusts, no network),
/// and Save tries again. The local record is saved either way.
@MainActor
@Observable
final class Nip05SaveState {
    private(set) var saving = false
    private(set) var problem: String?

    func run(
        npub: String,
        previousNip05: String?,
        nip05: String?,
        displayName: String,
        context: ModelContext,
        onSaved: @escaping @MainActor () -> Void
    ) {
        let vouchers = NostrProfileService.voucherNpubs(in: context)
        saving = true
        problem = nil
        Task {
            do {
                try await NostrProfileService().saveNip05(
                    npub: npub, previousNip05: previousNip05, nip05: nip05,
                    displayName: displayName, vouchers: vouchers
                )
                saving = false
                onSaved()
            } catch {
                problem = error.localizedDescription
                saving = false
            }
        }
    }
}

/// Why the last Save fell short, at the top of a sheet's form.
struct SaveProblemSection: View {
    let problem: String?

    var body: some View {
        if let problem {
            Section {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
    }
}
