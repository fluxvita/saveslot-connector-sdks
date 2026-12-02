// The part of the Web Crypto API this app uses: React Native's types have no DOM library.
// `getRandomValues` comes from react-native-get-random-values, `randomUUID` from polyfills.ts.

export {};

declare global {
  interface Crypto {
    getRandomValues<T extends Uint8Array>(array: T): T;
    randomUUID(): string;
  }
  var crypto: Crypto;
}
