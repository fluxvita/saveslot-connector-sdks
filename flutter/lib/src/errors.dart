import 'record.dart';

/// An error from the service (`code` is the contract's error code) or from the SDK itself.
class SaveslotException implements Exception {
  /// The contract's error code (`unauthenticated`, `unknown_table`, `validation_failed`, …), or
  /// one of the SDK's own:
  /// - `unreachable`: no answer; `bad_reply`: an answer that is not the contract's;
  /// - `invalid_config`: the builder was set up wrong; `invalid_argument` without a [status]: a
  ///   task, key, header value or record the SDK cannot send, refused before anything is sent
  ///   (with a [status], the service refused the request);
  /// - `key_reused`: a `write` under a `key` already used with other records; [written] says what
  ///   this call had applied before it;
  /// - `invalid_schema`: `defineSchema` declared something unusable;
  /// - `schema_mismatch`: the slot lacks a declared required field (which `init` does not add),
  ///   or a table's source key is not the declared one;
  /// - `schema_pending`: creating the slot waits for the user's confirmation; or a write to a
  ///   table a draft adding to it waits for;
  /// - `not_built`: [ConnectorClient.instance] before `build()`; `already_built`: `build()` a
  ///   second time;
  /// - `not_initialized`: `init` has not succeeded;
  /// - `unknown_table`: a record for a table not declared.
  final String code;

  final String message;

  /// The HTTP status, when the service answered.
  final int? status;

  /// The service's whole error object, when it answered with one.
  final Map<String, Object?>? details;

  /// On an error from `write` once it has started sending: what the call had applied before the
  /// error. Writes it counts are applied, and stay applied.
  final WriteResult? written;

  /// What caused it, when it was not the service's answer.
  final Object? cause;

  const SaveslotException(
    this.code,
    this.message, {
    this.status,
    this.details,
    this.written,
    this.cause,
  });

  @override
  String toString() => 'SaveslotException($code): $message';
}
