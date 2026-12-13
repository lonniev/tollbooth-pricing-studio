import Foundation
import PricingStudioCore

/// Version, build, and the commit file the Watch target stamps at build time.
enum WatchBundleBuild {
    static func current(bundle: Bundle = .main) -> WatchRunningBuild {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return WatchRunningBuild(
            marketingVersion: version,
            build: build,
            commit: commitText(in: bundle)
        )
    }

    private static func commitText(in bundle: Bundle) -> String? {
        guard let url = bundle.url(forResource: "GitCommit", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return text
    }
}

/// Remembers the last catalog check across a force-quit so Restart cannot
/// fetch `watch-build.json` on every launch.
enum WatchUpdateStore {
    private static let attemptKey = "watch.updateCheck.lastAttempt"
    private static let noticeKey = "watch.updateCheck.notice"

    static func load(from defaults: UserDefaults = .standard) -> WatchUpdateClock {
        let notice = defaults.string(forKey: noticeKey)
        return WatchUpdateClock(
            lastAttempt: defaults.object(forKey: attemptKey) as? Date,
            notice: (notice?.isEmpty == false) ? notice : nil
        )
    }

    static func save(_ clock: WatchUpdateClock, to defaults: UserDefaults = .standard) {
        if let lastAttempt = clock.lastAttempt {
            defaults.set(lastAttempt, forKey: attemptKey)
        } else {
            defaults.removeObject(forKey: attemptKey)
        }
        if let notice = clock.notice, !notice.isEmpty {
            defaults.set(notice, forKey: noticeKey)
        } else {
            defaults.removeObject(forKey: noticeKey)
        }
    }
}
