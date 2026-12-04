/// The saveslot connector SDK for Dart and Flutter: a translation of the TypeScript SDK
/// (`@fluxvita/saveslot-connector-ts`), API by API. `ConnectorClient` is the one entry; the
/// developer implements `ConnectorProvider` and extends `SlotRecord`.
library;

export 'src/connector_client.dart'
    show ConnectorClient, ConnectorClientBuilder, recordsPerWrite, sdkVersion;
export 'src/errors.dart' show SaveslotException;
export 'src/manifest.dart' show ConnectorManifest, ConnectorPlatform;
export 'src/record.dart' show RevokeResult, SlotRecord, WriteResult;
export 'src/saveslot_client.dart' show maxRetries, maxWait;
export 'src/schema.dart'
    show
        ConnectorProvider,
        FieldDefinition,
        FieldRef,
        FieldType,
        RefTarget,
        SchemaBuilder,
        StateGranularity,
        TableDefinition,
        TableTime;
