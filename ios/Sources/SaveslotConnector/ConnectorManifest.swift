// The connector protocol: how a connector describes itself.

/// Where a connector runs. Only `cloud` (a program that reaches the service where it runs) works
/// with the local service today; a connector on a device needs server mode, which comes later.
public enum ConnectorPlatform: String, Sendable, CaseIterable, Hashable {
    /// A server, a script or a cloud function.
    case cloud
    /// A native iOS app. Needs server mode.
    case ios
    /// A native Android app. Needs server mode.
    case android
    /// A Flutter app. Needs server mode.
    case flutter
    /// A React Native app. Needs server mode.
    case reactNative = "react_native"
}

/// A connector's description of itself: what users see when they choose and connect it.
public struct ConnectorManifest: Sendable, Hashable {
    /// Unique identifier, e.g. `"com.example.mail"`.
    public var id: String
    /// Display name, e.g. `"Mail"`.
    public var name: String
    /// A short description of what it collects.
    public var description: String
    /// The logo: a URL, or a `data:` URI of the image.
    public var logo: String
    /// Version, e.g. `"1.0.0"`.
    public var version: String
    /// Who publishes it.
    public var publisher: String
    /// Where it runs: one platform or several, e.g. `[.ios]`.
    public var platforms: [ConnectorPlatform]
    /// The package address of each platform listed, except `cloud`: a package name or an
    /// app-store address, e.g. `[.ios: "https://apps.apple.com/app/id000"]`.
    public var packages: [ConnectorPlatform: String]?
    /// Homepage or documentation.
    public var homepage: String?

    public init(
        id: String,
        name: String,
        description: String,
        logo: String,
        version: String,
        publisher: String,
        platforms: [ConnectorPlatform],
        packages: [ConnectorPlatform: String]? = nil,
        homepage: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.logo = logo
        self.version = version
        self.publisher = publisher
        self.platforms = platforms
        self.packages = packages
        self.homepage = homepage
    }
}

extension ConnectorManifest {
    /// The manifest once its required fields are there and its platforms and packages agree.
    /// Throws `invalid_config` naming the field.
    func checked() throws -> ConnectorManifest {
        let required: [(String, String)] = [
            ("id", id), ("name", name), ("description", description), ("logo", logo),
            ("version", version), ("publisher", publisher),
        ]
        for (field, value) in required where isBlank(value) {
            throw invalidConfig("manifest.\(field)", "the manifest has no \(field)")
        }
        if platforms.isEmpty {
            throw invalidConfig("manifest.platforms", "the manifest needs at least one platform")
        }
        var seen = Set<ConnectorPlatform>()
        for p in platforms where !seen.insert(p).inserted {
            throw invalidConfig("manifest.platforms", "the platform \(p.rawValue) is listed twice")
        }
        let given = packages ?? [:]
        for p in platforms where p != .cloud {
            if isBlank(given[p] ?? "") {
                throw invalidConfig(
                    "manifest.packages.\(p.rawValue)",
                    "the platform \(p.rawValue) needs its package address"
                )
            }
        }
        // In the order of `ConnectorPlatform`, so the error names the same key every run.
        for p in ConnectorPlatform.allCases where given[p] != nil {
            if !platforms.contains(p) || p == .cloud {
                throw invalidConfig(
                    "manifest.packages.\(p.rawValue)",
                    "a package address for \(p.rawValue), which is not listed"
                )
            }
        }
        return self
    }
}

/// Empty or only white space, as JavaScript's `trim()` sees it.
func isBlank(_ s: String) -> Bool {
    s.unicodeScalars.allSatisfy(isJavaScriptWhiteSpace)
}

func invalidConfig(_ field: String, _ message: String) -> SaveslotError {
    SaveslotError("invalid_config", message, details: ["field": .string(field)])
}
