// swift-tools-version: 6.0
// The saveslot connector SDK for iOS: a Swift translation of connector-ts. The demo app in App/
// depends on this package as a local package (..); a created project depends on it under
// node_modules/@fluxvita/saveslot-connector-ios.

import PackageDescription

let package = Package(
    name: "SaveslotConnector",
    // The SDK's minimum. A project's IPHONEOS_DEPLOYMENT_TARGET (App/Config/Project.xcconfig)
    // must not be below it. macOS is here so `swift test` runs on a Mac.
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "SaveslotConnector", targets: ["SaveslotConnector"]),
    ],
    targets: [
        .target(name: "SaveslotConnector"),
        .testTarget(name: "SaveslotConnectorTests", dependencies: ["SaveslotConnector"]),
    ],
    swiftLanguageModes: [.v6]
)
