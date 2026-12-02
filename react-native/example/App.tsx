import {
  ConnectorClient,
  type ConnectorManifest,
  ConnectorPlatform,
  SaveslotError,
} from "@fluxvita/saveslot-connector-ts";
import { useState } from "react";
import { Platform, Pressable, StatusBar, StyleSheet, Text, TextInput, View } from "react-native";
import { SafeAreaProvider, useSafeAreaInsets } from "react-native-safe-area-context";
import { DemoProvider } from "./DemoProvider";
import { DemoRecord } from "./DemoRecord";

/** How the connector describes itself to the user. */
const manifest: ConnectorManifest = {
  id: "com.example.connectordemo",
  name: "Saveslot Demo",
  description: "Records each tap on the Sync button.",
  logo: "https://example.com/logo.png",
  version: "1.0.0",
  publisher: "Example",
  platforms: [ConnectorPlatform.ReactNative],
  packages: { [ConnectorPlatform.ReactNative]: "com.example.connectordemo" },
};

/** One sync run: its records and its key are kept until it succeeds, so a retry is applied once. */
interface Run {
  readonly key: string;
  readonly records: readonly DemoRecord[];
}

/** What the connector collected: here, one tap. */
function newRun(): Run {
  return {
    key: crypto.randomUUID(),
    records: [new DemoRecord(crypto.randomUUID(), new Date(), Platform.OS)],
  };
}

/** The SDK, built with these settings: built again when they change. */
function connect(baseUrl: string, credential: string): ConnectorClient {
  ConnectorClient.reset();
  return (
    ConnectorClient.builder()
      .setManifest(manifest)
      .setBaseUrl(baseUrl)
      .setCredential(credential)
      // The slot's IANA time zone: the device's own.
      .setProvider(new DemoProvider(Intl.DateTimeFormat().resolvedOptions().timeZone))
      .build()
  );
}

export default function App() {
  return (
    <SafeAreaProvider>
      <StatusBar barStyle="dark-content" />
      <SyncScreen />
    </SafeAreaProvider>
  );
}

function SyncScreen() {
  const insets = useSafeAreaInsets();
  // The service's address and a connection credential, entered by hand for now.
  const [baseUrl, setBaseUrl] = useState("");
  const [credential, setCredential] = useState("");
  const [status, setStatus] = useState("Enter the service's address and a credential, then sync.");
  const [syncing, setSyncing] = useState(false);
  const [pending, setPending] = useState<Run | undefined>();

  const ready = !syncing && baseUrl.trim() !== "" && credential.trim() !== "";

  async function sync() {
    const run = pending ?? newRun();
    setPending(run);
    setSyncing(true);
    setStatus("Syncing…");
    try {
      const sdk = connect(baseUrl.trim(), credential.trim());
      await sdk.init();
      const result = await sdk.write(run.records, { key: run.key });
      setPending(undefined);
      setStatus(
        `Written: ${result.created} created, ${result.replayed} already written, ` +
          `${result.pending} waiting for you.`,
      );
    } catch (e) {
      if (!(e instanceof SaveslotError)) throw e;
      setStatus(`Failed (${e.code}): ${e.message}${e.cause === undefined ? "" : `\n${e.cause}`}`);
    } finally {
      setSyncing(false);
    }
  }

  return (
    <View style={[styles.screen, { paddingTop: insets.top + 16, paddingBottom: insets.bottom }]}>
      <Text style={styles.title}>{manifest.name}</Text>
      <TextInput
        style={styles.input}
        placeholder="Service URL"
        value={baseUrl}
        onChangeText={setBaseUrl}
        autoCapitalize="none"
        autoCorrect={false}
        keyboardType="url"
      />
      <TextInput
        style={styles.input}
        placeholder="Credential"
        value={credential}
        onChangeText={setCredential}
        autoCapitalize="none"
        autoCorrect={false}
        secureTextEntry
      />
      <Pressable
        style={[styles.button, !ready && styles.disabled]}
        onPress={sync}
        disabled={!ready}
        accessibilityRole="button"
      >
        <Text style={styles.buttonText}>Sync</Text>
      </Pressable>
      <Text>{status}</Text>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1, paddingHorizontal: 16, gap: 12, backgroundColor: "#fff" },
  title: { fontSize: 22, fontWeight: "600" },
  input: { borderWidth: 1, borderColor: "#999", borderRadius: 4, padding: 12 },
  button: {
    alignSelf: "flex-start",
    backgroundColor: "#00796b",
    borderRadius: 20,
    paddingHorizontal: 24,
    paddingVertical: 10,
  },
  disabled: { opacity: 0.4 },
  buttonText: { color: "#fff", fontWeight: "600" },
});
