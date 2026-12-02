// What connector-ts uses that React Native's JavaScript engine (Hermes) lacks: on React Native
// 0.88, `crypto.randomUUID`, which makes the idempotency key of a write given none. It is made
// here from `crypto.getRandomValues`, which react-native-get-random-values provides from the
// platform's secure random source. Installed only when missing, so a React Native that has it
// keeps its own. Imported first, by index.js.

import "react-native-get-random-values";

if (typeof globalThis.crypto.randomUUID !== "function") {
  globalThis.crypto.randomUUID = () => {
    // A version 4 UUID (RFC 9562 §5.4): 122 random bits.
    const b = globalThis.crypto.getRandomValues(new Uint8Array(16));
    b[6] = ((b[6] ?? 0) & 0x0f) | 0x40;
    b[8] = ((b[8] ?? 0) & 0x3f) | 0x80;
    const hex = Array.from(b, (n) => n.toString(16).padStart(2, "0")).join("");
    return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
  };
}
