import Foundation
import SaveslotConnector

/// One record of the `taps` table: how one thing the connector collected becomes a row.
struct DemoRecord: SlotRecord {
    let tapId: String
    let tappedAt: Date
    let device: String

    func table() -> String { "taps" }

    func fields() -> [String: JSONValue] {
        [
            "tap_id": .string(tapId),
            // A time is RFC 3339 text with its zone: 2026-11-24T15:00:00+08:00[Asia/Shanghai].
            "tapped_at": .string(zoned(tappedAt, in: .current)),
            "device": .string(device),
        ]
    }
}

/// `date` as RFC 3339 text in `zone`, to the second, followed by the zone's name.
private func zoned(_ date: Date, in zone: TimeZone) -> String {
    let format = ISO8601DateFormatter()
    format.timeZone = zone
    format.formatOptions = [.withInternetDateTime]
    return "\(format.string(from: date))[\(zone.identifier)]"
}
