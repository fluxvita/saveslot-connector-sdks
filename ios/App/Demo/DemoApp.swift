import SaveslotConnector
import SwiftUI

@main
struct DemoApp: App {
    var body: some Scene {
        WindowGroup {
            SyncView(manifest: manifest())
        }
    }

    /// How the connector describes itself to the user.
    private func manifest() -> ConnectorManifest {
        let info = Bundle.main.infoDictionary ?? [:]
        let bundleId = Bundle.main.bundleIdentifier ?? ""
        return ConnectorManifest(
            id: "com.example.demo",
            name: info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? "",
            description: "Records each tap on the Sync button.",
            logo: "https://example.com/logo.png",
            version: info["CFBundleShortVersionString"] as? String ?? "",
            publisher: "Example",
            platforms: [.ios],
            packages: [.ios: bundleId])
    }
}
