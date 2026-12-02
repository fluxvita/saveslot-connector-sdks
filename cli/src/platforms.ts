// The platforms the CLI knows: each is an npm package holding an SDK and a template.

export interface Platform {
  readonly name: string;
  readonly displayName: string;
  /** The npm package holding the platform's SDK and template. */
  readonly packageName: string;
  /** Whether the package exists yet. */
  readonly available: boolean;
}

export const PLATFORMS: readonly Platform[] = [
  {
    name: "android",
    displayName: "Android",
    packageName: "@fluxvita/saveslot-connector-android",
    available: true,
  },
  {
    name: "ios",
    displayName: "iOS",
    packageName: "@fluxvita/saveslot-connector-ios",
    available: true,
  },
  {
    name: "react-native",
    displayName: "React Native",
    packageName: "@fluxvita/saveslot-connector-react-native",
    available: true,
  },
  {
    name: "flutter",
    displayName: "Flutter",
    packageName: "@fluxvita/saveslot-connector-flutter",
    available: true,
  },
];

export function findPlatform(name: string): Platform | undefined {
  return PLATFORMS.find((p) => p.name === name);
}
