package com.example.demo

import com.fluxvita.saveslot.connector.ConnectorProvider
import com.fluxvita.saveslot.connector.FieldDefinition
import com.fluxvita.saveslot.connector.FieldType
import com.fluxvita.saveslot.connector.SchemaBuilder
import com.fluxvita.saveslot.connector.TableDefinition
import com.fluxvita.saveslot.connector.TableTime
import java.time.ZoneId

/**
 * The slot this connector writes to, and its tables. `init` creates the slot when it does not
 * exist yet. Declare your own slot and tables here.
 */
class DemoProvider : ConnectorProvider {
    override fun defineSchema(schema: SchemaBuilder): SchemaBuilder =
        schema
            .addSlot("demo", ZoneId.systemDefault().id)
            .addTable(
                TableDefinition(
                    name = "taps",
                    description = "One tap on the demo's Sync button",
                    time = TableTime.Event(field = "tapped_at"),
                    fields =
                        listOf(
                            FieldDefinition("tap_id", FieldType.TEXT, "A random ID of the tap", required = true),
                            FieldDefinition("tapped_at", FieldType.ZONED_DATETIME, "When the button was tapped", required = true),
                            FieldDefinition("device", FieldType.TEXT, "The device the app ran on"),
                        ),
                ),
            )
}
