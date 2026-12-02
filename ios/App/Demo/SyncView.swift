import SaveslotConnector
import SwiftUI
import UIKit

/// One sync run: its records and its key are kept until it succeeds, so a retry is applied once.
private struct Run {
    let key: String
    let records: [DemoRecord]
}

struct SyncView: View {
    let manifest: ConnectorManifest

    // The service's address and a connection credential, entered by hand for now.
    @State private var baseURL = ""
    @State private var credential = ""
    @State private var status = "Enter the service's address and a credential, then sync."
    @State private var syncing = false
    @State private var pending: Run?

    var body: some View {
        Form {
            Section {
                TextField("Service URL", text: $baseURL)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Credential", text: $credential)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Section {
                Button("Sync") { Task { await sync() } }
                    .disabled(syncing || isBlank(baseURL) || isBlank(credential))
                Text(status)
            }
        }
    }

    private func sync() async {
        syncing = true
        status = "Syncing…"
        defer { syncing = false }
        let run = pending ?? newRun()
        pending = run
        do {
            let sdk = try connect(baseURL: trimmed(baseURL), credential: trimmed(credential))
            try await sdk.initialize()
            let result = try await sdk.write(run.records, key: run.key)
            pending = nil
            status = "Written: \(result.created) created, \(result.replayed) already written, "
                + "\(result.pending) waiting for you."
        } catch let e as SaveslotError {
            status = "Failed (\(e.code)): \(e.message)" + (e.cause.map { "\n\($0.localizedDescription)" } ?? "")
        } catch {
            status = "Failed: \(error.localizedDescription)"
        }
    }

    /// The SDK, built with these settings: built again when they change.
    private func connect(baseURL: String, credential: String) throws -> ConnectorClient {
        ConnectorClient.reset()
        return try ConnectorClient.builder()
            .setManifest(manifest)
            .setBaseUrl(baseURL)
            .setCredential(credential)
            .setProvider(DemoProvider())
            .build()
    }
}

/// What the connector collected: here, one tap.
@MainActor
private func newRun() -> Run {
    let device = UIDevice.current
    return Run(
        key: UUID().uuidString.lowercased(),
        records: [DemoRecord(
            tapId: UUID().uuidString.lowercased(),
            tappedAt: Date(),
            device: "\(device.model), \(device.systemName) \(device.systemVersion)")])
}

private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

private func isBlank(_ s: String) -> Bool { trimmed(s).isEmpty }
