import type { ConnectorProvider, SchemaBuilder } from "@fluxvita/saveslot-connector-ts";

/**
 * The slot this connector writes to, and its tables. `init` creates the slot when it does not
 * exist yet. Declare your own slot and tables here.
 */
export class DemoProvider implements ConnectorProvider {
  /** The slot's IANA time zone. */
  constructor(private readonly timezone: string) {}

  defineSchema(schema: SchemaBuilder): SchemaBuilder {
    return schema.addSlot("demo", this.timezone).addTable({
      name: "taps",
      description: "One tap on the demo's Sync button",
      time: { type: "event", field: "tapped_at" },
      fields: [
        { name: "tap_id", type: "text", description: "A random ID of the tap", required: true },
        {
          name: "tapped_at",
          type: "zoned_datetime",
          description: "When the button was tapped",
          required: true,
        },
        { name: "device", type: "text", description: "The platform the app ran on" },
      ],
    });
  }
}
