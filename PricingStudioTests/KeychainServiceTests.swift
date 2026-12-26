import Security
import XCTest
@testable import PricingStudio

/// nsec storage attributes are load-bearing for two shipped behaviors:
/// AfterFirstUnlock lets the LOCKED iPhone sign a watch-tap approval, and
/// Synchronizable carries the key between the owner's devices via iCloud
/// Keychain. These tests read the attributes back from the live (simulator)
/// Keychain — the same proof-by-read-back the app's migration uses.
final class KeychainServiceTests: XCTestCase {

    private let npub = "npub1keychaintestfixture000000000000000000000000000000000000000"
    private let nsec = "nsec1keychaintestfixturevalue00000000000000000000000000000000000"
    private let nsecService = "com.tollbooth.dpyc.PricingStudio.nsec"

    override func tearDown() {
        KeychainService.deleteNsec(forNpub: npub)
        super.tearDown()
    }

    private func nsecItemAttributes(accessGroup: String = KeychainService.sharedNsecAccessGroup) -> [String: Any]? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: nsecService,
            kSecAttrAccount as String: npub,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        query[kSecAttrAccessGroup as String] = accessGroup
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? [String: Any]
    }

    func testSaveStoresSynchronizableAfterFirstUnlock() throws {
        try KeychainService.saveNsec(nsec, forNpub: npub)

        let attrs = try XCTUnwrap(nsecItemAttributes())
        XCTAssertEqual(attrs[kSecAttrAccessGroup as String] as? String, KeychainService.sharedNsecAccessGroup)
        XCTAssertEqual(attrs[kSecAttrAccessible as String] as? String,
                       kSecAttrAccessibleAfterFirstUnlock as String)
        XCTAssertEqual((attrs[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue, true)
        XCTAssertEqual(KeychainService.loadNsec(forNpub: npub), nsec)
        XCTAssertNil(nsecItemAttributes(accessGroup: KeychainService.legacyNsecAccessGroup))
    }

    func testLoadAndDeleteReachLegacyLocalItems() {
        plantLegacyItem()

        XCTAssertEqual(KeychainService.loadNsec(forNpub: npub), nsec,
                       "load must match pre-sync (non-synchronizable) items")
        KeychainService.deleteNsec(forNpub: npub)
        XCTAssertNil(KeychainService.loadNsec(forNpub: npub),
                     "delete must remove pre-sync items too")
    }

    func testResaveReplacesLegacyItemWithoutDuplicating() throws {
        plantLegacyItem()

        try KeychainService.saveNsec(nsec, forNpub: npub)

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: nsecService,
            kSecAttrAccount as String: npub,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        query[kSecAttrAccessGroup as String] = KeychainService.sharedNsecAccessGroup
        var result: AnyObject?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &result), errSecSuccess)
        let items = try XCTUnwrap(result as? [[String: Any]])
        XCTAssertEqual(items.count, 1, "re-save must replace the legacy item, not shadow it")
        XCTAssertEqual(items[0][kSecAttrAccessGroup as String] as? String, KeychainService.sharedNsecAccessGroup)
        XCTAssertEqual((items[0][kSecAttrSynchronizable as String] as? NSNumber)?.boolValue, true)
        XCTAssertNil(nsecItemAttributes(accessGroup: KeychainService.legacyNsecAccessGroup),
                     "the private-group copy is removed once the shared copy is in place")
    }

    @MainActor
    func testEnsureNsecAccessibilityMigratesLegacyItem() throws {
        plantLegacyItem()

        KeychainService.ensureNsecAccessibility()

        let attrs = try XCTUnwrap(nsecItemAttributes())
        XCTAssertEqual(attrs[kSecAttrAccessible as String] as? String,
                       kSecAttrAccessibleAfterFirstUnlock as String)
        XCTAssertEqual((attrs[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue, true)
        XCTAssertEqual(attrs[kSecAttrAccessGroup as String] as? String, KeychainService.sharedNsecAccessGroup)
        XCTAssertEqual(KeychainService.loadNsec(forNpub: npub), nsec, "value survives migration")
        XCTAssertNil(nsecItemAttributes(accessGroup: KeychainService.legacyNsecAccessGroup))
    }

    @MainActor
    func testEnsureNsecAccessibilityLeavesCurrentItemAlone() throws {
        try KeychainService.saveNsec(nsec, forNpub: npub)
        let before = try XCTUnwrap(nsecItemAttributes())

        KeychainService.ensureNsecAccessibility()

        let after = try XCTUnwrap(nsecItemAttributes())
        XCTAssertEqual(before[kSecAttrModificationDate as String] as? Date,
                       after[kSecAttrModificationDate as String] as? Date,
                       "already-correct items must not be rewritten")
    }

    // MARK: - Shared group (Watch reads this; the iPhone writes it)

    func testSaveWritesSharedGroupAndLoadReadsIt() throws {
        try KeychainService.saveNsec(nsec, forNpub: npub)

        XCTAssertEqual(
            nsecItemAttributes()?[kSecAttrAccessGroup as String] as? String,
            KeychainService.sharedNsecAccessGroup
        )
        XCTAssertEqual(KeychainService.loadNsec(forNpub: npub), nsec)
    }

    func testLoadFallsBackToLegacyGroupBeforeMigration() {
        plantLegacyItem(accessGroup: KeychainService.legacyNsecAccessGroup)

        XCTAssertNil(nsecItemAttributes())
        XCTAssertEqual(KeychainService.loadNsec(forNpub: npub), nsec,
                       "a key saved before Keychain Sharing must still load")
    }

    func testMigrationCopiesLegacyItemThenRemovesPrivateCopy() throws {
        let legacyValue = nsec + "-legacy"
        plantLegacyItem(accessGroup: KeychainService.legacyNsecAccessGroup, value: legacyValue)

        KeychainService.migrateNsecsToSharedAccessGroup()

        let attrs = try XCTUnwrap(nsecItemAttributes())
        XCTAssertEqual(attrs[kSecAttrAccessGroup as String] as? String, KeychainService.sharedNsecAccessGroup)
        XCTAssertEqual(KeychainService.loadNsec(forNpub: npub), legacyValue)
        XCTAssertNil(nsecItemAttributes(accessGroup: KeychainService.legacyNsecAccessGroup),
                     "private copy is removed only after the shared copy reads back")
    }

    func testMigrationKeepsBothCopiesWhenValuesDiffer() {
        let sharedValue = nsec + "-shared"
        let legacyValue = nsec + "-legacy"
        plantLegacyItem(accessGroup: KeychainService.sharedNsecAccessGroup, value: sharedValue,
                        accessible: kSecAttrAccessibleAfterFirstUnlock, synchronizable: true)
        plantLegacyItem(accessGroup: KeychainService.legacyNsecAccessGroup, value: legacyValue)

        KeychainService.migrateNsecsToSharedAccessGroup()

        XCTAssertEqual(KeychainService.loadNsec(forNpub: npub), sharedValue,
                       "the shared value wins when both groups already have a key")
        XCTAssertNotNil(nsecItemAttributes(accessGroup: KeychainService.legacyNsecAccessGroup),
                        "a different private value is not deleted")
    }

    /// Plant an item the way pre-sync builds stored it, optionally in a
    /// named access group. `nil` uses the default group, which is the iOS
    /// application-identifier while that group is first in the entitlement.
    private func plantLegacyItem(
        accessGroup: String? = nil,
        value: String? = nil,
        accessible: CFString = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        synchronizable: Bool = false
    ) {
        let payload = value ?? nsec
        var add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: nsecService,
            kSecAttrAccount as String: npub,
            kSecValueData as String: Data(payload.utf8),
            kSecAttrAccessible as String: accessible,
        ]
        if synchronizable {
            add[kSecAttrSynchronizable as String] = kCFBooleanTrue as Any
        }
        if let accessGroup {
            add[kSecAttrAccessGroup as String] = accessGroup
        }
        var wipe = add
        wipe.removeValue(forKey: kSecValueData as String)
        wipe.removeValue(forKey: kSecAttrAccessible as String)
        wipe[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        SecItemDelete(wipe as CFDictionary)
        XCTAssertEqual(SecItemAdd(add as CFDictionary, nil), errSecSuccess, "plant failed for group \(accessGroup ?? "default")")
    }

    // MARK: - OpenRouter key + legacy Anthropic/xAI migration (issue #161)

    private let openRouterService = "com.tollbooth.dpyc.PricingStudio.openrouter"
    private let legacyAnthropicService = "com.tollbooth.dpyc.PricingStudio.anthropic"
    private let legacyXAIService = "com.tollbooth.dpyc.PricingStudio.xai"
    private let apiKeyAccount = "api-key"
    private let migrationFlag = "com.tollbooth.dpyc.PricingStudio.migratedOpenRouterAPIKey.v1"
    private let migrationDefaultsSuite = "KeychainServiceTests.OpenRouterMigration"

    private func deleteKey(service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: apiKeyAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private func plantLegacyKey(service: String, value: String) {
        deleteKey(service: service)
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: apiKeyAccount,
            kSecValueData as String: Data(value.utf8),
        ]
        XCTAssertEqual(SecItemAdd(add as CFDictionary, nil), errSecSuccess)
    }

    private func loadKey(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: apiKeyAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func testOpenRouterAPIKeyRoundTrip() throws {
        deleteKey(service: openRouterService)
        defer {
            KeychainService.deleteOpenRouterAPIKey()
        }

        try KeychainService.saveOpenRouterAPIKey("sk-or-test-key")
        XCTAssertEqual(KeychainService.loadOpenRouterAPIKey(), "sk-or-test-key")
        KeychainService.deleteOpenRouterAPIKey()
        XCTAssertNil(KeychainService.loadOpenRouterAPIKey())
    }

    func testHorizonAPIKeyRoundTrip() throws {
        KeychainService.deleteHorizonAPIKey()
        defer { KeychainService.deleteHorizonAPIKey() }

        try KeychainService.saveHorizonAPIKey("fmcp_test_key")
        XCTAssertEqual(KeychainService.loadHorizonAPIKey(), "fmcp_test_key")
        KeychainService.deleteHorizonAPIKey()
        XCTAssertNil(KeychainService.loadHorizonAPIKey())
    }

    func testMigrateLegacyProviderAPIKeysRemovesOldSlotsOnce() {
        let defaults = UserDefaults(suiteName: "\(migrationDefaultsSuite).\(UUID().uuidString)")!
        defaults.removeObject(forKey: migrationFlag)

        plantLegacyKey(service: legacyAnthropicService, value: "sk-ant-legacy")
        plantLegacyKey(service: legacyXAIService, value: "xai-legacy")
        XCTAssertEqual(loadKey(service: legacyAnthropicService), "sk-ant-legacy")
        XCTAssertEqual(loadKey(service: legacyXAIService), "xai-legacy")

        KeychainService.migrateLegacyProviderAPIKeysIfNeeded(defaults: defaults)

        XCTAssertNil(loadKey(service: legacyAnthropicService), "Anthropic key deleted on migration")
        XCTAssertNil(loadKey(service: legacyXAIService), "xAI key deleted on migration")
        XCTAssertTrue(defaults.bool(forKey: migrationFlag))

        // Re-plant and migrate again — latch must prevent a second delete cycle
        // from being "required", but a second call is a no-op on the latch.
        plantLegacyKey(service: legacyAnthropicService, value: "sk-ant-replanted")
        KeychainService.migrateLegacyProviderAPIKeysIfNeeded(defaults: defaults)
        XCTAssertEqual(loadKey(service: legacyAnthropicService), "sk-ant-replanted",
                       "second migrate is a no-op once the latch is set")
        deleteKey(service: legacyAnthropicService)
        deleteKey(service: legacyXAIService)
    }

    func testSavedCredentialCardsAreRemovedOnce() {
        let defaults = UserDefaults(suiteName: "KeychainServiceTests.CredentialCards.\(UUID().uuidString)")!
        let service = "com.tollbooth.ncred"
        let accounts = ["npub1a:x:npub1op", "npub1b:schwab-operator:npub1op"]
        func plant(_ account: String) {
            let add: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecValueData as String: Data("ncred1test".utf8),
            ]
            SecItemDelete(add.filter { $0.key != kSecValueData as String } as CFDictionary)
            XCTAssertEqual(SecItemAdd(add as CFDictionary, nil), errSecSuccess)
        }
        func present(_ account: String) -> Bool {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
        }
        accounts.forEach(plant)
        XCTAssertTrue(accounts.allSatisfy(present))

        KeychainService.removeSavedCredentialCardsIfNeeded(defaults: defaults)
        XCTAssertFalse(accounts.contains(where: present), "every saved card is deleted")

        // The latch makes it a one-time sweep.
        plant(accounts[0])
        KeychainService.removeSavedCredentialCardsIfNeeded(defaults: defaults)
        XCTAssertTrue(present(accounts[0]), "a second call does nothing once latched")
        let cleanup: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        SecItemDelete(cleanup as CFDictionary)
    }
}
