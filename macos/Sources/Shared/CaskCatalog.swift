import Foundation

/// Latest-version source for apps that have no App Store receipt or Sparkle feed: the public
/// Homebrew cask catalog (formulae.brew.sh). Entries are matched by the installed bundle's file
/// name (e.g. "Google Chrome.app"). The catalog is cached for 24 hours.
public actor CaskCatalog {
    public static let shared = CaskCatalog()

    public struct Entry: Sendable, Equatable {
        public let token: String
        public let version: String
        public let url: URL
        public let sha256: String?
        public let homepage: URL?
    }

    private var index: [String: Entry]?
    private var loading: Task<[String: Entry], Never>?

    public func entry(forAppNamed name: String) async -> Entry? {
        if index == nil {
            if loading == nil { loading = Task { await Self.loadIndex() } }
            index = await loading?.value
            loading = nil
        }
        return index?[name.lowercased()]
    }

    private static var cacheURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("AppGuardian", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cask.json")
    }

    private static func loadIndex() async -> [String: Entry] {
        let cache = cacheURL
        var data: Data?
        let modified = (try? FileManager.default.attributesOfItem(atPath: cache.path)[.modificationDate]) as? Date
        if let modified, Date().timeIntervalSince(modified) < 24 * 3600 { data = try? Data(contentsOf: cache) }
        if data == nil, let url = URL(string: "https://formulae.brew.sh/api/cask.json") {
            var request = URLRequest(url: url, timeoutInterval: 180)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let (body, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200, body.count < 100_000_000 {
                data = body
                try? body.write(to: cache, options: .atomic)
            }
        }
        if data == nil { data = try? Data(contentsOf: cache) }   // stale cache beats nothing
        guard let data, let casks = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        return build(from: casks)
    }

    static func build(from casks: [[String: Any]]) -> [String: Entry] {
        var result: [String: Entry] = [:]
        for cask in casks {
            guard cask["deprecated"] as? Bool != true, cask["disabled"] as? Bool != true,
                  let token = cask["token"] as? String,
                  let rawVersion = cask["version"] as? String,
                  let urlString = cask["url"] as? String, let url = URL(string: urlString), url.scheme == "https",
                  let artifacts = cask["artifacts"] as? [[String: Any]] else { continue }
            let version = String(rawVersion.split(separator: ",").first ?? "")
            guard version != "latest", LatestVersionLookup.numericParts(version) != nil else { continue }
            let sha = cask["sha256"] as? String
            let entry = Entry(token: token, version: version, url: url,
                              sha256: (sha == nil || sha == "no_check") ? nil : sha,
                              homepage: (cask["homepage"] as? String).flatMap(URL.init(string:)))
            for artifact in artifacts {
                for case let name as String in (artifact["app"] as? [Any]) ?? [] where name.hasSuffix(".app") {
                    let key = (name as NSString).lastPathComponent.lowercased()
                    if let existing = result[key], !isBetter(entry, than: existing) { continue }
                    result[key] = entry
                }
            }
        }
        return result
    }

    /// Prefer stable casks ("firefox") over variants ("firefox@beta"), then the shorter token.
    private static func isBetter(_ a: Entry, than b: Entry) -> Bool {
        let aVariant = a.token.contains("@"), bVariant = b.token.contains("@")
        if aVariant != bVariant { return !aVariant }
        return a.token.count < b.token.count
    }
}
