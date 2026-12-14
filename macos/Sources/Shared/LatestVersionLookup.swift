import Foundation

/// The newest version a trusted, public channel advertises for an installed app.
public struct LatestVersionInfo: Equatable, Sendable {
    public enum Source: String, Sendable {
        case appStore
        case sparkle
        case homebrewCask
        case endpointCentral

        public var label: String {
            switch self {
            case .appStore: "Mac App Store"
            case .sparkle: "Vendor update feed"
            case .homebrewCask: "Homebrew cask catalog"
            case .endpointCentral: "Endpoint Central"
            }
        }
    }

    public let version: String
    public let source: Source
    /// True when `version` is a build number (CFBundleVersion) rather than a marketing version.
    public let isBuildNumber: Bool
    /// App Store page for App Store apps; nil for Sparkle apps (they update through their own UI).
    public let storeURL: URL?
    /// HTTPS archive (zip/dmg/pkg) advertised by a Sparkle feed; nil for App Store apps.
    public let downloadURL: URL?
    /// Base64 Ed25519 signature of the archive from the feed, when provided.
    public let edSignature: String?
    public let expectedLength: Int64?
    /// SHA-256 of the archive when the source publishes one (Homebrew cask).
    public var sha256: String? = nil
    /// Vendor page for apps that can't be installed silently and aren't on the App Store.
    public var webURL: URL? = nil

    public init(version: String, source: Source, isBuildNumber: Bool, storeURL: URL?, downloadURL: URL?,
                edSignature: String?, expectedLength: Int64?, sha256: String? = nil, webURL: URL? = nil) {
        self.version = version; self.source = source; self.isBuildNumber = isBuildNumber
        self.storeURL = storeURL; self.downloadURL = downloadURL; self.edSignature = edSignature
        self.expectedLength = expectedLength; self.sha256 = sha256; self.webURL = webURL
    }
}

/// Read-only latest-version discovery. It only reads two public, vendor-controlled channels:
/// the Mac App Store lookup API (apps with an App Store receipt) and the app's own HTTPS Sparkle
/// appcast (`SUFeedURL`). It never downloads or installs anything; "Update" in the UI hands off to
/// the App Store or to the app's own updater.
public enum LatestVersionLookup {
    public static func lookup(
        bundleID: String,
        bundlePath: String,
        urlSession: URLSession = .shared
    ) async -> LatestVersionInfo? {
        let bundleURL = URL(fileURLWithPath: bundlePath)
        if FileManager.default.fileExists(atPath: bundleURL.appendingPathComponent("Contents/_MASReceipt/receipt").path) {
            return await appStoreLookup(bundleID: bundleID, urlSession: urlSession)
        }
        if let feed = sparkleFeedURL(bundleURL: bundleURL),
           let info = await sparkleLookup(feedURL: feed, urlSession: urlSession) { return info }
        // Helper apps nested inside another bundle share generic names with unrelated casks.
        if bundleURL.deletingLastPathComponent().path.contains(".app/") { return nil }
        return await caskLookup(appName: bundleURL.lastPathComponent)
    }

    /// True when `candidate` is strictly newer than `installed`. Compares dotted numeric components,
    /// ignoring any non-numeric suffix such as "-beta"; unparseable input is never "newer".
    public static func isNewer(_ candidate: String, than installed: String) -> Bool {
        guard let lhs = numericParts(candidate), let rhs = numericParts(installed) else { return false }
        for index in 0..<max(lhs.count, rhs.count) {
            let a = index < lhs.count ? lhs[index] : 0
            let b = index < rhs.count ? rhs[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    public static func numericParts(_ version: String) -> [UInt64]? {
        let core = version.trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { !$0.isNumber && $0 != "." }).first.map(String.init) ?? ""
        let parts = core.split(separator: ".", omittingEmptySubsequences: true).compactMap { UInt64($0) }
        return parts.isEmpty ? nil : parts
    }

    // MARK: - Mac App Store

    private static func appStoreLookup(bundleID: String, urlSession: URLSession) async -> LatestVersionInfo? {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleID),
            URLQueryItem(name: "entity", value: "macSoftware"),
        ]
        guard let url = components?.url,
              let (data, response) = try? await urlSession.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (root["results"] as? [[String: Any]])?.first,
              let version = first["version"] as? String, !version.isEmpty
        else { return nil }
        let store = (first["trackViewUrl"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        return LatestVersionInfo(version: version, source: .appStore, isBuildNumber: false, storeURL: store, downloadURL: nil, edSignature: nil, expectedLength: nil)
    }

    // MARK: - Homebrew cask catalog

    private static func caskLookup(appName: String) async -> LatestVersionInfo? {
        guard let entry = await CaskCatalog.shared.entry(forAppNamed: appName) else { return nil }
        let installable = ["zip", "dmg", "pkg"].contains(entry.url.pathExtension.lowercased())
        return LatestVersionInfo(version: entry.version, source: .homebrewCask, isBuildNumber: false, storeURL: nil,
                                 downloadURL: installable ? entry.url : nil, edSignature: nil, expectedLength: nil,
                                 sha256: installable ? entry.sha256 : nil, webURL: entry.homepage)
    }

    // MARK: - Sparkle

    private static func sparkleFeedURL(bundleURL: URL) -> URL? {
        guard let info = NSDictionary(contentsOf: bundleURL.appendingPathComponent("Contents/Info.plist")),
              let feed = info["SUFeedURL"] as? String,
              let url = URL(string: feed),
              url.scheme == "https"
        else { return nil }
        return url
    }

    private static func sparkleLookup(feedURL: URL, urlSession: URLSession) async -> LatestVersionInfo? {
        var request = URLRequest(url: feedURL, timeoutInterval: 15)
        request.setValue("application/xml, text/xml, */*", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await urlSession.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 5_000_000
        else { return nil }
        let parser = AppcastParser(data: data)
        guard let best = parser.parse() else { return nil }
        let download = best.url.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        return LatestVersionInfo(version: best.version, source: .sparkle, isBuildNumber: best.isBuild, storeURL: nil,
                                 downloadURL: download, edSignature: best.edSignature, expectedLength: best.length)
    }
}

/// Minimal Sparkle appcast reader. Each `<item>` yields one candidate (version + enclosure);
/// beta-channel and non-macOS items are skipped and the highest version wins.
private final class AppcastParser: NSObject, XMLParserDelegate {
    struct Candidate {
        var short: String?
        var build: String?
        var url: String?
        var edSignature: String?
        var length: Int64?
    }

    private let parser: XMLParser
    private var candidates: [Candidate] = []
    private var item: Candidate?
    private var skipItem = false
    private var text = ""

    init(data: Data) {
        parser = XMLParser(data: data)
        super.init()
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
    }

    func parse() -> (version: String, isBuild: Bool, url: String?, edSignature: String?, length: Int64?)? {
        _ = parser.parse()
        let usable = candidates.filter { LatestVersionLookup.numericParts($0.short ?? $0.build ?? "") != nil }
        let useShort = usable.contains { $0.short != nil }
        let comparable = usable.compactMap { c -> (String, Candidate)? in
            guard let v = useShort ? c.short : c.build else { return nil }
            return (v, c)
        }
        guard let best = comparable.reduce(nil as (String, Candidate)?, { best, next in
            guard let best else { return next }
            return LatestVersionLookup.isNewer(next.0, than: best.0) ? next : best
        }) else { return nil }
        return (best.0, !useShort, best.1.url, best.1.edSignature, best.1.length)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch elementName {
        case "item":
            item = Candidate(); skipItem = false
        case "enclosure":
            item?.short = attributes["sparkle:shortVersionString"]
            item?.build = attributes["sparkle:version"]
            item?.url = attributes["url"]
            item?.edSignature = attributes["sparkle:edSignature"]
            item?.length = attributes["length"].flatMap(Int64.init)
            if let os = attributes["sparkle:os"], os != "macos" { skipItem = true }
        case "sparkle:channel": skipItem = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "sparkle:shortVersionString" where !value.isEmpty: item?.short = value
        case "sparkle:version" where !value.isEmpty: item?.build = value
        case "item":
            if let item, !skipItem, item.url != nil { candidates.append(item) }
            item = nil
        default: break
        }
        text = ""
    }
}
