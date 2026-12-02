package com.fluxvita.saveslot.connector

/**
 * Where a connector runs. Only [CLOUD] (a program that reaches the service where it runs) works
 * with the local service today; a connector on a device needs server mode, which comes later.
 */
enum class ConnectorPlatform(
    /** The value the service knows the platform by. */
    val value: String,
) {
    /** A server, a script or a cloud function. */
    CLOUD("cloud"),

    /** A native iOS app. Needs server mode. */
    IOS("ios"),

    /** A native Android app. Needs server mode. */
    ANDROID("android"),

    /** A Flutter app. Needs server mode. */
    FLUTTER("flutter"),

    /** A React Native app. Needs server mode. */
    REACT_NATIVE("react_native"),
}

/** A connector's description of itself: what users see when they choose and connect it. */
data class ConnectorManifest(
    /** Unique identifier, e.g. `"com.example.mail"`. */
    val id: String,
    /** Display name, e.g. `"Mail"`. */
    val name: String,
    /** A short description of what it collects. */
    val description: String,
    /** The logo: a URL, or a `data:` URI of the image. */
    val logo: String,
    /** Version, e.g. `"1.0.0"`. */
    val version: String,
    /** Who publishes it. */
    val publisher: String,
    /** Where it runs: one platform or several, e.g. `listOf(ConnectorPlatform.ANDROID)`. */
    val platforms: List<ConnectorPlatform>,
    /**
     * The package address of each platform listed, except [ConnectorPlatform.CLOUD]: a package
     * name or an app-store address, e.g. `mapOf(ConnectorPlatform.ANDROID to "com.example.mail")`.
     */
    val packages: Map<ConnectorPlatform, String>? = null,
    /** Homepage or documentation. */
    val homepage: String? = null,
)
