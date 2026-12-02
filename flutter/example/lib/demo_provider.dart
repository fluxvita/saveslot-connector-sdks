import 'package:saveslot_connector/saveslot_connector.dart';

/// The slot this connector writes to, and its tables. `init` creates the slot when it does not
/// exist yet. Declare your own slot and tables here.
class DemoProvider implements ConnectorProvider {
  /// The slot's IANA time zone.
  final String timezone;

  const DemoProvider(this.timezone);

  @override
  SchemaBuilder defineSchema(SchemaBuilder schema) => schema
      .addSlot('demo', timezone)
      .addTable(
        const TableDefinition(
          name: 'taps',
          description: "One tap on the demo's Sync button",
          time: TableTime.event('tapped_at'),
          fields: [
            FieldDefinition('tap_id', FieldType.text, 'A random ID of the tap', required: true),
            FieldDefinition(
              'tapped_at',
              FieldType.zonedDatetime,
              'When the button was tapped',
              required: true,
            ),
            FieldDefinition('device', FieldType.text, 'The platform the app ran on'),
          ],
        ),
      );
}
