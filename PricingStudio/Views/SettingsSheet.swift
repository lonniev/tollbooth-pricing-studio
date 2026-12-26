import SwiftUI
import PricingStudioCore

extension Bundle {
    var appName: String { infoDictionary?["CFBundleName"] as? String ?? "–" }
    var appVersion: String { infoDictionary?["CFBundleShortVersionString"] as? String ?? "–" }
    var buildNumber: String { infoDictionary?["CFBundleVersion"] as? String ?? "–" }
    var buildTimestamp: String {
        guard let url = self.url(forResource: "BuildTimestamp", withExtension: "txt"),
              let stamp = try? String(contentsOf: url).trimmingCharacters(in: .whitespacesAndNewlines)
        else { return "–" }
        return stamp
    }
}

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    // API Key
    @State private var openRouterKey: String = ""
    @State private var keySaveStatus: String?
    @State private var horizonKey: String = ""
    @State private var horizonSaveStatus: String?
    @State private var horizonTestStatus: String?
    @State private var horizonTesting = false
    @State private var pollInterval: Double = DMPollingService.shared.pollIntervalSeconds
    @State private var notificationMode: DMPollingService.NotificationMode = DMPollingService.shared.notificationMode
    @State private var watchifierURL: String = WatchifierPreferences.load().bridgeURLString
    @State private var approvalsOnWatch: Bool = WatchifierPreferences.approvalsOnWatchEnabled()
    @State private var watchifierURLError: String?
    @State private var relaySettings = RelaySettings.shared
    @State private var refreshingRelays = false

    // Per-role model slugs (not secret — UserDefaults)
    @State private var owlSlug: String = ModelRoleSettings.slug(for: .owl)
    @State private var advisorSlug: String = ModelRoleSettings.slug(for: .advisor)
    @State private var adversarySlug: String = ModelRoleSettings.slug(for: .adversary)
    @State private var modelsSaveStatus: String?

    var body: some View {
        NavigationStack {
            Form {
                // MARK: - About

                Section {
                    LabeledContent("App", value: Bundle.main.appName)
                    LabeledContent("Version", value: Bundle.main.appVersion)
                    LabeledContent("Build", value: Bundle.main.buildTimestamp)
                    LabeledContent("Patent", value: "Pending — US 64/045,999")
                } header: {
                    Label("About", systemImage: "info.circle")
                }

                // MARK: - OpenRouter API Key

                Section {
                    SecureField("sk-or-...", text: $openRouterKey)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Label("OpenRouter API Key", systemImage: "key.fill")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Powers Owl, the Pricing Consultant advisors, and the adversarial second opinion through one key.")
                        Link("Get a key at openrouter.ai/keys",
                             destination: URL(string: "https://openrouter.ai/keys")!)
                    }
                }

                if let status = keySaveStatus {
                    Section {
                        Label(status, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }

                Section {
                    Button("Save API Key") {
                        saveAPIKey()
                    }
                    .disabled(openRouterKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button(role: .destructive) {
                        KeychainService.deleteOpenRouterAPIKey()
                        openRouterKey = ""
                        keySaveStatus = nil
                    } label: {
                        Label("Remove OpenRouter Key", systemImage: "trash")
                    }
                    .disabled(
                        KeychainService.loadOpenRouterAPIKey() == nil
                        && openRouterKey.isEmpty
                    )
                }

                // MARK: - Horizon API Key

                Section {
                    SecureField("fmcp_...", text: $horizonKey)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("Save Horizon Key") {
                        saveHorizonAPIKey()
                    }
                    .disabled(horizonKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button {
                        testHorizonConnection()
                    } label: {
                        HStack {
                            Text("Test Connection")
                            if horizonTesting {
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(
                        horizonTesting
                        || (horizonKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && KeychainService.loadHorizonAPIKey() == nil)
                    )
                    Button(role: .destructive) {
                        KeychainService.deleteHorizonAPIKey()
                        horizonKey = ""
                        horizonSaveStatus = nil
                        horizonTestStatus = nil
                        HorizonCatalogInvalidation.noteChanged()
                    } label: {
                        Label("Remove Horizon Key", systemImage: "trash")
                    }
                    .disabled(
                        KeychainService.loadHorizonAPIKey() == nil
                        && horizonKey.isEmpty
                    )
                    if let status = horizonSaveStatus {
                        Label(status, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    if let status = horizonTestStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(status.hasPrefix("Connected") ? Color.green : Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Label("Horizon API Key", systemImage: "chart.xyaxis.line")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Reads live FastMCP Gateway usage, deployments, and log volume for operator observability.")
                        Link("Create a key at horizon.prefect.io",
                             destination: URL(string: "https://horizon.prefect.io")!)
                    }
                }

                // MARK: - Models

                Section {
                    modelRow(role: .owl, slug: $owlSlug)
                    modelRow(role: .advisor, slug: $advisorSlug)
                    modelRow(role: .adversary, slug: $adversarySlug)

                    Button("Save Models") {
                        ModelRoleSettings.setSlug(owlSlug, for: .owl)
                        ModelRoleSettings.setSlug(advisorSlug, for: .advisor)
                        ModelRoleSettings.setSlug(adversarySlug, for: .adversary)
                        // Reload trimmed values (empty → default)
                        owlSlug = ModelRoleSettings.slug(for: .owl)
                        advisorSlug = ModelRoleSettings.slug(for: .advisor)
                        adversarySlug = ModelRoleSettings.slug(for: .adversary)
                        modelsSaveStatus = "Models saved"
                    }
                } header: {
                    Label("Models", systemImage: "brain")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("OpenRouter slugs chosen per role. Changing a slug affects the next reply only — earlier answers keep the model that produced them.")
                        if let status = modelsSaveStatus {
                            Text(status).foregroundStyle(.green)
                        }
                    }
                }

                // MARK: - Relays

                Section {
                    if relaySettings.relays.isEmpty {
                        Text("Loading relays…")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(relaySettings.relays, id: \.self) { relay in
                            Text(URL(string: relay)?.host ?? relay)
                                .font(.body.monospaced())
                        }
                    }
                    Button {
                        refreshRelays()
                    } label: {
                        HStack {
                            Text("Refresh Relays")
                            if refreshingRelays {
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(refreshingRelays)
                    .accessibilityIdentifier("refreshRelaysButton")
                } header: {
                    Label("Relays", systemImage: "antenna.radiowaves.left.and.right")
                }

                // MARK: - Nostr Polling

                Section {
                    HStack {
                        Text("Poll Interval")
                        Spacer()
                        Text("\(Int(pollInterval))s")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $pollInterval, in: 2...60, step: 1)
                        .onChange(of: pollInterval) {
                            DMPollingService.shared.pollIntervalSeconds = pollInterval
                        }
                } header: {
                    Label("Nostr Polling", systemImage: "timer")
                } footer: {
                    Text("How often to check relays for new messages. Lower = faster updates, more bandwidth.")
                }

                // MARK: - Notifications

                Section {
                    // Full-width rows, not a menu or segmented picker. On a
                    // phone the selected value used to sit beside the title
                    // and wrap; on a tablet a four-segment control does the
                    // same. The title stays one line and the description
                    // wraps underneath, across the row.
                    ForEach(DMPollingService.NotificationMode.allCases, id: \.self) { mode in
                        notificationModeRow(mode)
                    }
                } header: {
                    Label("Notifications", systemImage: "bell")
                } footer: {
                    Text("Allow Access uses its own banner. Off is the only mode that silences it. Muting one identity, under that identity, silences ordinary DMs only. Approvals on Watch, below, keeps Allow Access off this iPhone and iPad.")
                        .fixedSize(horizontal: false, vertical: true)
                }

                // MARK: - Watchifier

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Watchifier URL")
                            .font(.subheadline.weight(.semibold))
                        TextField(WatchifierPreferences.productionBridgeURLString, text: $watchifierURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .font(.system(.body, design: .monospaced))
                            .onChange(of: watchifierURL) {
                                if WatchifierPreferences.setBridgeURLString(watchifierURL) == nil {
                                    watchifierURLError = nil
                                }
                            }
                            .onSubmit { persistWatchifierURL() }
                    }
                    Toggle(isOn: $approvalsOnWatch) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Approvals on Watch")
                            Text("Allow Access banners stay on the Watch. This iPhone and iPad stay quiet for those banners.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .onChange(of: approvalsOnWatch) {
                        WatchifierPreferences.setApprovalsOnWatchEnabled(approvalsOnWatch)
                    }
                    Text(watchifierStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Label("Watchifier (Apple Watch)", systemImage: "applewatch")
                } footer: {
                    Text("The Watch fetches encrypted Allow Access requests over HTTPS and signs the reply on the Watch. Ordinary DM banners on this device follow the mode above.")
                        .fixedSize(horizontal: false, vertical: true)
                }

            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(content: settingsToolbar)
            .onAppear {
                if let existing = KeychainService.loadOpenRouterAPIKey() {
                    openRouterKey = existing
                }
                if let existing = KeychainService.loadHorizonAPIKey() {
                    horizonKey = existing
                }
                owlSlug = ModelRoleSettings.slug(for: .owl)
                advisorSlug = ModelRoleSettings.slug(for: .advisor)
                adversarySlug = ModelRoleSettings.slug(for: .adversary)
                let watch = WatchifierPreferences.load()
                watchifierURL = watch.bridgeURLString
                approvalsOnWatch = watch.approvalsOnWatchEnabled
            }
        }
    }

    private var watchifierStatusText: String {
        let prefs = WatchifierPreferences.load()
        var lines: [String] = []
        if approvalsOnWatch {
            lines.append("Allow Access banners stay off this iPhone and iPad.")
        } else {
            lines.append("Allow Access banners still appear on this iPhone and iPad.")
        }
        if let preview = prefs.registeredTokenPreview {
            lines.append("A Watch token is saved (\(preview)).")
        } else {
            lines.append("The Watch registers its own APNs token with Watchifier.")
        }
        if let at = prefs.lastRegisteredAt {
            lines.append("Last registration \(at.formatted(date: .abbreviated, time: .shortened)).")
        }
        if let error = watchifierURLError ?? prefs.lastError, !error.isEmpty {
            lines.append(error)
        }
        return lines.joined(separator: " ")
    }

    private func refreshRelays() {
        refreshingRelays = true
        Task {
            await RelaySettings.shared.refresh(force: true)
            refreshingRelays = false
        }
    }

    private func persistWatchifierURL() {
        watchifierURLError = WatchifierPreferences.setBridgeURLString(watchifierURL)
        if watchifierURLError == nil {
            watchifierURL = WatchifierPreferences.load().bridgeURLString
        }
    }

    private func notificationModeRow(_ mode: DMPollingService.NotificationMode) -> some View {
        let selected = notificationMode == mode
        return Button {
            notificationMode = mode
            DMPollingService.shared.notificationMode = mode
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.label)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    Text(mode.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func modelRow(role: ModelRole, slug: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(role.displayLabel(slug: slug.wrappedValue.isEmpty ? role.defaultSlug : slug.wrappedValue))
                .font(.subheadline.weight(.semibold))
            TextField(role.defaultSlug, text: slug)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(role.suggestedSlugs, id: \.self) { suggestion in
                        Button(suggestion) {
                            slug.wrappedValue = suggestion
                        }
                        .font(.caption2.monospaced())
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ToolbarContentBuilder
    private func settingsToolbar() -> some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
        }
    }

    private func saveAPIKey() {
        let trimmed = openRouterKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            keySaveStatus = nil
            return
        }
        try? KeychainService.saveOpenRouterAPIKey(trimmed)
        keySaveStatus = "OpenRouter key saved"
    }

    private func saveHorizonAPIKey() {
        let trimmed = horizonKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            horizonSaveStatus = nil
            return
        }
        try? KeychainService.saveHorizonAPIKey(trimmed)
        horizonSaveStatus = "Horizon key saved"
        horizonTestStatus = nil
        HorizonCatalogInvalidation.noteChanged()
    }

    private func testHorizonConnection() {
        horizonTesting = true
        horizonTestStatus = nil
        let typed = horizonKey.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                if !typed.isEmpty {
                    try KeychainService.saveHorizonAPIKey(typed)
                    horizonSaveStatus = "Horizon key saved"
                    HorizonCatalogInvalidation.noteChanged()
                }
                let organization = try await HorizonMetricsService.testConnection(
                    apiKey: typed.isEmpty ? nil : typed
                )
                if let organization {
                    let slug = organization.slug.isEmpty ? organization.id : organization.slug
                    horizonTestStatus = "Connected to \(organization.name) (\(slug))"
                } else {
                    horizonTestStatus = "Connected. This key has no organizations."
                }
            } catch {
                horizonTestStatus = HorizonMetricsErrorCopy.display(error)
            }
            horizonTesting = false
        }
    }
}
