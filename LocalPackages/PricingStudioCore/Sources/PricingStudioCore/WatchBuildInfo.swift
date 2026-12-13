import Foundation

/// The build this Watch is running, as All Clear should print it.
///
/// `marketingVersion` and `build` are `CFBundleShortVersionString` and
/// `CFBundleVersion`. `commit` is the short git sha stamped at build time,
/// when the archive had one. The face line is a single line so a 41mm
/// watch can scale it instead of wrapping mid-token.
public struct WatchRunningBuild: Equatable, Sendable {
    public var marketingVersion: String
    public var build: String
    public var commit: String?

    public init(marketingVersion: String, build: String, commit: String?) {
        self.marketingVersion = marketingVersion
        self.build = build
        self.commit = commit
    }

    /// `CFBundleVersion` when it is a positive integer. TestFlight stamps
    /// `github.run_number`. Anything else cannot be compared with the catalog.
    public var buildNumber: Int? {
        let trimmed = build.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), value > 0 else { return nil }
        return value
    }

    /// `1.23.4 (482)` or `1.23.4 (482) · 08d2aaa`. Never contains a newline.
    public var faceLine: String {
        let version = marketingVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = build.trimmingCharacters(in: .whitespacesAndNewlines)
        let shownVersion = version.isEmpty ? "—" : version
        let shownBuild = number.isEmpty ? "—" : number
        var line = "\(shownVersion) (\(shownBuild))"
        if let stamp = Self.normalizedCommit(commit) {
            line += " · \(stamp)"
        }
        return line
    }

    /// Seven hex characters, or nil when `raw` is not a git sha.
    ///
    /// A full 40-character sha is shortened. An unexpanded build setting
    /// (`$(GIT_COMMIT)`), a dirty suffix, and a blank file are omitted.
    public static func normalizedCommit(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !text.isEmpty,
              !text.contains("$") else { return nil }
        if let newline = text.firstIndex(of: "\n") {
            text = String(text[..<newline])
        }
        guard (7...40).contains(text.count), text.allSatisfy(\.isHexDigit) else { return nil }
        return String(text.prefix(7))
    }
}

/// One published TestFlight build, from the catalog the archive workflow writes.
public struct WatchPublishedBuild: Equatable, Sendable {
    public var marketingVersion: String
    public var build: Int
    public var commit: String?

    public init(marketingVersion: String, build: Int, commit: String?) {
        self.marketingVersion = marketingVersion
        self.build = build
        self.commit = commit
    }
}

/// The latest build number the Watch may read without calling Watchifier.
///
/// `testflight.yml` uploads `watch-build.json` onto the GitHub Release it
/// already creates, and only after App Store Connect has accepted the IPA.
/// The Watch reads that one file. A failure here is silence: the face keeps
/// whatever notice it already had.
public enum WatchBuildCatalog {
    public static let latestBuildURL = URL(
        string: "https://github.com/lonniev/tollbooth-pricing-studio/releases/latest/download/watch-build.json"
    )!

    /// Nil when `data` is not the catalog. Callers treat nil as a failed check.
    public static func parse(_ data: Data) -> WatchPublishedBuild? {
        // The file is a few dozen bytes. A bigger body is an HTML error page
        // or something else we must not try to interpret.
        guard data.count <= 4_096,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = trimmedString(object["version"]),
              isMarketingVersion(version),
              let build = integer(object["build"]),
              build > 0 else { return nil }
        return WatchPublishedBuild(
            marketingVersion: version,
            build: build,
            commit: WatchRunningBuild.normalizedCommit(trimmedString(object["commit"]))
        )
    }

    private static func trimmedString(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func isMarketingVersion(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy(\.isNumber)
        }
    }

    private static func integer(_ value: Any?) -> Int? {
        if let text = value as? String {
            return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // JSONSerialization yields NSNumber. Booleans are NSNumbers too;
        // `true` must not become build 1.
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let int = number.intValue
        guard number.doubleValue == Double(int) else { return nil }
        return int
    }
}

/// One GET of the build catalog. Tests pass a fake. The app uses `URLSession`.
public protocol WatchBuildCatalogTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionBuildCatalogTransport: WatchBuildCatalogTransport {
    public init() {}

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}

public enum WatchBuildCatalogClient {
    /// Catalog bytes, or nil when the check failed. Never throws.
    public static func payload(
        from url: URL,
        transport: any WatchBuildCatalogTransport
    ) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await transport.data(for: request)
            guard (200..<300).contains(response.statusCode), !data.isEmpty else { return nil }
            return data
        } catch {
            return nil
        }
    }
}

/// Whether All Clear should mention a newer TestFlight build.
public enum WatchUpdateNotice {
    /// Long enough that a force-quit habit cannot turn the check into polling.
    /// Launch and Restart ask, and so does a Watch left open, but never sooner
    /// than this.
    public static let minimumInterval: TimeInterval = 4 * 60 * 60

    public static func shouldCheck(
        lastAttempt: Date?,
        now: Date,
        interval: TimeInterval = minimumInterval
    ) -> Bool {
        guard interval > 0 else { return false }
        guard let lastAttempt else { return true }
        return now.timeIntervalSince(lastAttempt) >= interval
    }

    /// Two short sentences. Nil when `publishedBuild` is not newer.
    public static func text(runningBuild: Int, publishedBuild: Int) -> String? {
        guard publishedBuild > runningBuild else { return nil }
        return "Update available, build \(publishedBuild).\nOpen TestFlight on your iPhone."
    }

    /// Apply one check. A nil or unreadable payload leaves `previousNotice`.
    /// A readable catalog replaces it, including clearing it when the running
    /// build is already current.
    public static func apply(
        previousNotice: String?,
        runningBuild: Int?,
        payload: Data?
    ) -> String? {
        guard let payload,
              let published = WatchBuildCatalog.parse(payload),
              let runningBuild else { return previousNotice }
        return text(runningBuild: runningBuild, publishedBuild: published.build)
    }
}

/// The last catalog check and the notice it left, with no `UserDefaults`.
///
/// `attempt` is the order the Watch uses: decide, stamp the time, then fetch.
/// A fetch that returns nil still consumes the interval, so a down network
/// is not retried on every Restart.
public struct WatchUpdateClock: Equatable, Sendable {
    public var lastAttempt: Date?
    public var notice: String?

    public init(lastAttempt: Date? = nil, notice: String? = nil) {
        self.lastAttempt = lastAttempt
        self.notice = notice
    }

    /// True when `fetch` ran. False when the interval has not elapsed;
    /// `fetch` is not called.
    @discardableResult
    public mutating func attempt(
        now: Date,
        runningBuild: Int?,
        fetch: () -> Data?
    ) -> Bool {
        guard WatchUpdateNotice.shouldCheck(lastAttempt: lastAttempt, now: now) else {
            return false
        }
        lastAttempt = now
        notice = WatchUpdateNotice.apply(
            previousNotice: notice,
            runningBuild: runningBuild,
            payload: fetch()
        )
        return true
    }
}
