/// Where a connector runs. Only [cloud] (a program that reaches the service where it runs) works
/// with the local service today; a connector on a device needs server mode, which comes later.
enum ConnectorPlatform {
  /// A server, a script or a cloud function.
  cloud('cloud'),

  /// A native iOS app. Needs server mode.
  ios('ios'),

  /// A native Android app. Needs server mode.
  android('android'),

  /// A Flutter app. Needs server mode.
  flutter('flutter'),

  /// A React Native app. Needs server mode.
  reactNative('react_native');

  /// The value the service knows the platform by.
  final String value;

  const ConnectorPlatform(this.value);
}

/// A connector's description of itself: what users see when they choose and connect it.
class ConnectorManifest {
  /// Unique identifier, e.g. `com.example.mail`.
  final String id;

  /// Display name, e.g. `Mail`.
  final String name;

  /// A short description of what it collects.
  final String description;

  /// The logo: a URL, or a `data:` URI of the image.
  final String logo;

  /// Version, e.g. `1.0.0`.
  final String version;

  /// Who publishes it.
  final String publisher;

  /// Where it runs: one platform or several, e.g. `[ConnectorPlatform.flutter]`.
  final List<ConnectorPlatform> platforms;

  /// The package address of each platform listed, except [ConnectorPlatform.cloud]: a package
  /// name or an app-store address.
  final Map<ConnectorPlatform, String>? packages;

  /// Homepage or documentation.
  final String? homepage;

  const ConnectorManifest({
    required this.id,
    required this.name,
    required this.description,
    required this.logo,
    required this.version,
    required this.publisher,
    required this.platforms,
    this.packages,
    this.homepage,
  });

  /// A copy with the given fields changed.
  ConnectorManifest copyWith({
    String? id,
    String? name,
    String? description,
    String? logo,
    String? version,
    String? publisher,
    List<ConnectorPlatform>? platforms,
    Map<ConnectorPlatform, String>? packages,
    String? homepage,
  }) => ConnectorManifest(
    id: id ?? this.id,
    name: name ?? this.name,
    description: description ?? this.description,
    logo: logo ?? this.logo,
    version: version ?? this.version,
    publisher: publisher ?? this.publisher,
    platforms: platforms ?? this.platforms,
    packages: packages ?? this.packages,
    homepage: homepage ?? this.homepage,
  );
}
