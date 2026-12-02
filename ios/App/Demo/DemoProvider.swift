import Foundation
import SaveslotConnector

/// The slot this connector writes to, and its tables. `initialize()` creates the slot when it does
/// not exist yet. Declare your own slot and tables here.
struct DemoProvider: ConnectorProvider {
    func defineSchema(_ schema: SchemaBuilder) throws -> SchemaBuilder {
        try schema
            .addSlot("demo", timezone: TimeZone.current.identifier)
            .addTable(TableDefinition(
                name: "taps",
                description: "One tap on the demo's Sync button",
                time: .event(field: "tapped_at"),
                fields: [
                    FieldDefinition("tap_id", .text, "A random ID of the tap", required: true),
                    FieldDefinition("tapped_at", .zonedDatetime, "When the button was tapped", required: true),
                    FieldDefinition("device", .text, "The device the app ran on"),
                ]))
    }
}
