import Foundation

/// Pure matcher from an operator MCP endpoint URL to a Horizon project/target.
public enum HorizonTargetResolver {

    /// Map `endpointURL` onto the org catalog. Prefers an exact `servingUrl`
    /// match, then host / slug matches, then `environment == "production"`.
    public static func resolve(
        endpointURL: String,
        projects: [HorizonProject],
        targetsByProjectId: [String: [HorizonTarget]]
    ) -> (project: HorizonProject, target: HorizonTarget)? {
        let needle = normalize(endpointURL)
        guard !needle.host.isEmpty else { return nil }

        var scored: [(score: Int, project: HorizonProject, target: HorizonTarget)] = []
        for project in projects {
            let targets = targetsByProjectId[project.id] ?? []
            for target in targets {
                let score = matchScore(needle: needle, project: project, target: target)
                guard score > 0 else { continue }
                scored.append((score, project, target))
            }
        }
        guard !scored.isEmpty else { return nil }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.target.isProduction != rhs.target.isProduction {
                return lhs.target.isProduction && !rhs.target.isProduction
            }
            return lhs.target.id < rhs.target.id
        }
        let winner = scored[0]
        return (winner.project, winner.target)
    }

    /// Lowercased host, ignored scheme, trailing `/` and `/mcp` stripped.
    public static func normalize(_ raw: String) -> (host: String, path: String, slugHint: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", "", "") }

        let candidate: String
        if trimmed.contains("://") {
            candidate = trimmed
        } else {
            candidate = "https://\(trimmed)"
        }
        guard let url = URL(string: candidate), let host = url.host, !host.isEmpty else {
            return fallbackNormalize(trimmed)
        }
        let path = normalizePath(url.path)
        let loweredHost = host.lowercased()
        return (loweredHost, path, slugHint(fromHost: loweredHost))
    }

    static func matchScore(
        needle: (host: String, path: String, slugHint: String),
        project: HorizonProject,
        target: HorizonTarget
    ) -> Int {
        let serving = normalize(target.servingUrl)
        var score = 0

        if !serving.host.isEmpty, serving.host == needle.host, serving.path == needle.path {
            score = 1000
        } else if !serving.host.isEmpty, serving.host == needle.host {
            score = 900
        } else if hostsMatchFastMCP(needle.host, slug: target.servingSlug)
                    || hostsMatchFastMCP(needle.host, slug: target.slug)
                    || hostsMatchFastMCP(needle.host, slug: project.slug) {
            score = 800
        } else if hostLabelEquals(needle.host, target.servingSlug)
                    || hostLabelEquals(needle.host, target.slug)
                    || hostLabelEquals(needle.host, project.slug) {
            // Custom domain whose first label is the Horizon slug.
            score = 700
        } else if needle.slugHint == target.servingSlug.lowercased()
                    || needle.slugHint == target.slug.lowercased()
                    || needle.slugHint == project.slug.lowercased() {
            score = 650
        }

        guard score > 0 else { return 0 }
        if target.isProduction { score += 50 }
        if target.lifecycle.lowercased() == "persistent" { score += 5 }
        return score
    }

    static func normalizePath(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix("/") { value.removeLast() }
        if value.hasSuffix("/mcp") {
            value = String(value.dropLast(4))
            while value.hasSuffix("/") { value.removeLast() }
        }
        if value == "/" { return "" }
        return value
    }

    static func slugHint(fromHost host: String) -> String {
        let labels = host.split(separator: ".").map(String.init)
        guard let first = labels.first, !first.isEmpty else { return host }
        return first
    }

    static func hostsMatchFastMCP(_ host: String, slug: String) -> Bool {
        let trimmed = slug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        return host == "\(trimmed).fastmcp.app"
    }

    static func hostLabelEquals(_ host: String, _ slug: String) -> Bool {
        let trimmed = slug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        return slugHint(fromHost: host) == trimmed
    }

    private static func fallbackNormalize(_ raw: String) -> (host: String, path: String, slugHint: String) {
        var value = raw.lowercased()
        if let range = value.range(of: "://") {
            value = String(value[range.upperBound...])
        }
        let parts = value.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let host = String(parts.first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = parts.count > 1 ? normalizePath("/" + parts[1]) : ""
        return (host, path, slugHint(fromHost: host))
    }
}
