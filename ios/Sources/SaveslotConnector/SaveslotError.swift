// The one error the SDK throws.

import Foundation

/// An error from the service (`code` is the contract's error code) or from the SDK itself.
///
/// The SDK's own codes:
/// - `unreachable`: no answer; `bad_reply`: an answer that is not the contract's;
/// - `invalid_config`: the builder was set up wrong (`details["field"]` names what);
///   `invalid_argument` without a `status`: a task, key or header value the SDK cannot send,
///   refused before anything is sent (with a `status`, the service refused the request);
/// - `key_reused`: a `write` under a `key` already used with other records; `written` says what
///   this call had applied before it;
/// - `invalid_schema`: `defineSchema` declared something unusable;
/// - `schema_mismatch`: the slot lacks a declared required field (which `initialize()` does not
///   add), or a table's source key is not the declared one;
/// - `schema_pending`: creating the slot waits for the user's confirmation; or a write to a table
///   a draft adding to it waits for;
/// - `not_built`: `ConnectorClient.with()` before `build()`; `already_built`: `build()` a second
///   time;
/// - `not_initialized`: `initialize()` has not succeeded;
/// - `unknown_table`: a record for a table not declared.
public struct SaveslotError: Error, Sendable, CustomStringConvertible {
    public let code: String
    public let message: String
    /// The HTTP status, when the service answered.
    public let status: Int?
    /// The service's whole error object, when it answered with one; or the SDK's own details.
    public let details: [String: JSONValue]?
    /// On an error from `write` once it has started sending: what the call had applied before the
    /// error. Writes it counts are applied, and stay applied.
    public let written: WriteResult?
    /// The error this one comes from, if any. Never one that quotes the credential.
    public let cause: (any Error)?
    /// On a refusal of a `write` or `revoke` part by the service that names ops of that part (by
    /// `param`, a detail, or `ops`): the indexes, in the records given to the call, of the records
    /// those ops were made from, in ascending order. `details` keeps the service's indexes, which
    /// count within the part.
    public let records: [Int]?

    public init(
        _ code: String,
        _ message: String,
        status: Int? = nil,
        details: [String: JSONValue]? = nil,
        written: WriteResult? = nil,
        cause: (any Error)? = nil,
        records: [Int]? = nil
    ) {
        self.code = code
        self.message = message
        self.status = status
        self.details = details
        self.written = written
        self.cause = cause
        self.records = records
    }

    public var description: String { "\(code): \(message)" }
}

/// Lets `localizedDescription` (and SwiftUI's error text) show the code and the message.
extension SaveslotError: LocalizedError {
    public var errorDescription: String? { description }
}
