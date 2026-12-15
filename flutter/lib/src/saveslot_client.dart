// `SaveslotClient`: the SDK's internal class that calls the service over HTTP. Its state is
// private; the public `ConnectorClient` holds one and is the only way in.
//
// The credential is sent in `Authorization` and nowhere else, and is in no error message. A call
// with no answer, or answered with 429 / 503, is tried again after a wait; a write carries an
// idempotency key, so trying it again is safe.
//
// Header values go out as UTF-8 bytes: a task like "整理账单" is encoded, not refused, and a value
// that cannot be sent is an `invalid_argument` before anything is sent, not a request tried again
// as if the service had not answered. So is a body that cannot be serialized: it is serialized
// once, before the first try.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'errors.dart';

/// The most tries `retries` may ask for after the first.
const int maxRetries = 10;

/// The longest wait between tries, whatever `Retry-After` says.
const Duration maxWait = Duration(seconds: 60);

/// The catalog reads at most this many tables at once.
const int _tablesPerRead = 10;

/// Headers the SDK sets itself; extra headers may not name them.
const List<String> reservedHeaders = [
  'authorization',
  'content-type',
  'accept',
  'user-agent',
  'x-task-id',
  'idempotency-key',
  'prefer',
];

/// One slot as the catalog lists it.
class SlotSummary {
  final String slot;
  final String slotId;

  /// The slot's schema version.
  final int sv;
  final String timezone;

  /// Every table of the slot, over all pages of the catalog: name and kind.
  final List<(String, String)> tables;

  const SlotSummary(this.slot, this.slotId, this.sv, this.timezone, this.tables);
}

/// One table as the catalog describes it.
class TableInfo {
  final String slot;
  final String table;

  /// The slot's schema version, sent back with writes.
  final int sv;

  /// `base` or `derived`; empty when the answer has none.
  final String kind;
  final List<String> fields;

  /// The table's source key (`external_key`): its field names; null when it has none.
  final List<String>? externalKey;

  const TableInfo(this.slot, this.table, this.sv, this.kind, this.fields, [this.externalKey]);
}

/// The parts of a write receipt the SDK reads.
class WriteReceipt {
  /// `saved`: in effect. `pending`: some of it waits for the user. `write` refuses any other
  /// value, or none, as connector-ts does.
  final String status;

  /// The items the write opened for the user; absent or not a list is none.
  final int pending;

  /// The service had already applied a write with this idempotency key: this is its receipt.
  final bool replayed;

  /// Writes by source key: how many of its ops ended each way (`external_key_summary`), and, for
  /// revokes by source key, how many took a record away (`revoked`, optional). The first receipt
  /// of a write with ops by source key always has it, with the five counts; null otherwise.
  final Map<String, Object?>? summary;

  const WriteReceipt(this.status, this.pending, this.replayed, {this.summary});
}

/// A slot's schema document, to change and hand back as a draft.
class SlotSchema {
  /// The slot's schema version: the document's `base_version`.
  final num sv;

  /// The whole document, as the service gives it (`base_version` and, from the service, IDs
  /// filled in).
  final Map<String, Object?> document;

  const SlotSchema(this.sv, this.document);
}

/// The parts of a schema-draft receipt the SDK reads.
class DraftReceipt {
  final String draft;

  /// `applied`, or `pending` when the user is to confirm.
  final String outcome;

  const DraftReceipt(this.draft, this.outcome);
}

/// `X-Task-Id` and `Idempotency-Key`: not empty, at most 256 characters, no control characters,
/// no leading or trailing white space (HTTP would strip it on the way).
void checkHeaderText(String name, String value) {
  if (value.isEmpty ||
      value.runes.length > 256 ||
      value != value.trim() ||
      value.codeUnits.any((c) => c <= 0x1f || (c >= 0x7f && c <= 0x9f)) ||
      !_isWellFormed(value)) {
    throw SaveslotException(
      'invalid_argument',
      '$name must be 1–256 characters, with no control characters and no surrounding white space',
      details: {'header': name},
    );
  }
}

/// No lone surrogate: the text is valid Unicode, so it has a UTF-8 encoding.
bool _isWellFormed(String s) {
  final units = s.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final c = units[i];
    if (c >= 0xD800 && c <= 0xDBFF) {
      if (i + 1 >= units.length || units[i + 1] < 0xDC00 || units[i + 1] > 0xDFFF) return false;
      i++;
    } else if (c >= 0xDC00 && c <= 0xDFFF) {
      return false;
    }
  }
  return true;
}

/// A header value as HTTP clients send it: one character per byte of the value's UTF-8
/// encoding, so the bytes on the wire are UTF-8. ASCII is unchanged.
String utf8Header(String value) => String.fromCharCodes(utf8.encode(value));

/// Whether this runs in a browser, where the HTTP client sends header values as UTF-8.
const bool _onWeb = bool.fromEnvironment('dart.library.js_interop');

/// Waits between tries; replaceable in tests.
typedef Sleep = Future<void> Function(Duration duration);

Future<void> _sleep(Duration d) => Future<void>.delayed(d);

class SaveslotClient {
  final Uri _baseUrl;
  final String _credential;
  final http.Client _http;
  final Duration _timeout;
  final int _retries;
  final Sleep _wait;
  final String? _userAgent;
  final Map<String, String> _headers;

  /// Whether header values must be ASCII: dart:io's client (Android, iOS, desktop) refuses any
  /// other, and only once connected. Known only for the client the SDK makes itself.
  final bool _asciiHeaders;

  SaveslotClient({
    required String baseUrl,
    required String credential,
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 30),
    int retries = 4,
    Sleep? sleep,
    String? userAgent,
    Map<String, String> headers = const {},
  }) : _baseUrl = _parseBase(baseUrl),
       _credential = credential,
       _http = httpClient ?? http.Client(),
       _timeout = timeout,
       _retries = retries,
       _wait = sleep ?? _sleep,
       _userAgent = userAgent,
       _headers = Map.of(headers),
       _asciiHeaders = httpClient == null && !_onWeb {
    if (credential.isEmpty) {
      throw const SaveslotException('invalid_config', 'the credential is empty');
    }
  }

  static Uri _parseBase(String baseUrl) {
    final uri = Uri.tryParse(baseUrl.endsWith('/') ? baseUrl : '$baseUrl/');
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw const SaveslotException('invalid_config', 'the base URL is not a URL');
    }
    return uri;
  }

  /// One slot, its tables over every page; null when the credential cannot see it.
  Future<SlotSummary?> getSlot(String slot) async {
    final path = 'v1/slots/${Uri.encodeComponent(slot)}';
    SlotSummary? found;
    final tables = <(String, String)>[];
    String? cursor;
    do {
      Object? reply;
      try {
        reply = await _call('GET', cursor == null ? path : '$path?${_form({'cursor': cursor})}');
      } on SaveslotException catch (e) {
        if (e.status == 404) return null;
        rethrow;
      }
      final slots = reply is Map<String, Object?> ? reply['slots'] : null;
      if (slots is! List<Object?>) {
        throw const SaveslotException('bad_reply', 'the catalog answer has no slots');
      }
      if (slots.isEmpty) return found == null ? null : _withTables(found, tables);
      final page = _readSlot(slots.first);
      found ??= page;
      tables.addAll(page.tables);
      final next = (reply as Map<String, Object?>)['next_cursor'];
      cursor = next is String ? next : null;
    } while (cursor != null);
    return _withTables(found, tables);
  }

  static SlotSummary _withTables(SlotSummary s, List<(String, String)> tables) =>
      SlotSummary(s.slot, s.slotId, s.sv, s.timezone, tables);

  /// A slot's schema document (`GET /v1/slots/{slot}/schema`).
  Future<SlotSchema> getSchema(String slot) async {
    final reply = await _call('GET', 'v1/slots/${Uri.encodeComponent(slot)}/schema');
    if (reply is! Map<String, Object?> ||
        reply['sv'] is! num ||
        reply['document'] is! Map<String, Object?> ||
        (reply['document']! as Map<String, Object?>)['tables'] is! List<Object?>) {
      throw const SaveslotException('bad_reply', 'the schema answer has no document');
    }
    return SlotSchema(reply['sv']! as num, reply['document']! as Map<String, Object?>);
  }

  /// The named tables of a slot.
  Future<List<TableInfo>> getTables(String slot, List<String> tables) async {
    final out = <TableInfo>[];
    for (var from = 0; from < tables.length; from += _tablesPerRead) {
      final part = tables.sublist(from, min(from + _tablesPerRead, tables.length));
      final reply = await _call(
        'GET',
        'v1/slots/${Uri.encodeComponent(slot)}/tables?${_form({'tables': part.join(',')})}',
      );
      final listed = reply is Map<String, Object?> ? reply['tables'] : null;
      if (listed is! List<Object?>) {
        throw const SaveslotException('bad_reply', 'the catalog answer has no tables');
      }
      out.addAll(listed.map(_readTable));
    }
    return out;
  }

  /// One write: `{ sv, ops }`.
  Future<WriteReceipt> write(
    Map<String, Object?> request, {
    String? idempotencyKey,
    String? task,
  }) async {
    final reply = await _call(
      'POST',
      'v1/writes',
      body: request,
      extra: _writeHeaders(idempotencyKey, task),
    );
    if (reply is! Map<String, Object?>) {
      throw const SaveslotException('bad_reply', 'the write answer is not an object');
    }
    final status = reply['status'];
    if (status != 'saved' && status != 'pending') {
      throw const SaveslotException('bad_reply', 'the write answer has no status');
    }
    final pending = reply['pending'];
    final replayed = reply['replayed'] == true;
    final summary = reply['external_key_summary'];
    // A first receipt of a write with ops by source key counts how they ended (04-contract §5.4).
    final ops = request['ops'];
    final keyed =
        ops is List<Object?> &&
        ops.any((op) => op is Map<String, Object?> && op.containsKey('external_key'));
    if (!replayed && keyed && !_isSummary(summary)) {
      throw const SaveslotException('bad_reply', 'the write answer has no external_key_summary');
    }
    return WriteReceipt(
      status as String,
      pending is List<Object?> ? pending.length : 0,
      replayed,
      summary: summary is Map<String, Object?> ? summary : null,
    );
  }

  /// A schema draft.
  Future<DraftReceipt> submitDraft(Map<String, Object?> document, {String? task}) async {
    final reply = await _call(
      'POST',
      'v1/drafts',
      body: {'document': document},
      extra: _writeHeaders(null, task),
    );
    final o = reply is Map<String, Object?> ? reply : null;
    final draft = o?['draft'];
    final outcome = o?['outcome'];
    if (draft is! String || (outcome != 'applied' && outcome != 'pending')) {
      throw const SaveslotException('bad_reply', 'the draft answer has no draft or outcome');
    }
    return DraftReceipt(draft, outcome as String);
  }

  Future<Object?> _call(
    String method,
    String path, {
    Object? body,
    Map<String, String> extra = const {},
  }) async {
    final url = _baseUrl.resolve(path);
    final values = <String, String>{
      ..._headers,
      if (_userAgent != null) 'user-agent': _userAgent,
      'accept': 'application/json',
      if (body != null) 'content-type': 'application/json',
      ...extra,
    };
    final sent = _sendable(values);
    // Refused here, before connecting: dart:io would refuse it only after connecting, and a
    // service that cannot be reached would make it `unreachable` after every retry.
    if (_asciiHeaders) {
      for (final MapEntry(:key, :value) in sent.entries) {
        if (value.codeUnits.any((c) => c > 0x7f)) {
          throw SaveslotException(
            'invalid_argument',
            'the $key header is not ASCII, and dart:io sends header values in ASCII only',
            details: {'header': key},
          );
        }
      }
    }
    // Apart from the others, and with no cause: the credential is quoted in no error.
    final bearer = 'Bearer $_credential';
    if (!_canSend(bearer)) {
      throw const SaveslotException(
        'invalid_argument',
        'the credential cannot be sent in a header',
        details: {'header': 'Authorization'},
      );
    }
    sent['authorization'] = utf8Header(bearer);
    final text = body == null ? null : _serialize(body);
    for (var attempt = 0; ; attempt++) {
      final request = http.Request(method, url)..headers.addAll(sent);
      // Set as bytes: the body's encoding does not touch the content-type header.
      if (text != null) request.bodyBytes = utf8.encode(text);
      http.Response response;
      try {
        response = await () async {
          return http.Response.fromStream(await _http.send(request));
        }().timeout(_timeout);
      } on FormatException catch (cause) {
        // The HTTP client refused the request before sending it. dart:io (Android, iOS, desktop)
        // takes header values in ASCII only, so a task, key or extra header outside it cannot go
        // out there; it is the caller's value, refused at once, not a service that did not answer.
        throw SaveslotException(
          'invalid_argument',
          'the HTTP client cannot send a header value (dart:io takes ASCII only): ${cause.message}',
          cause: cause,
        );
      } on Object catch (cause) {
        if (cause is SaveslotException) rethrow;
        if (attempt < _retries) {
          await _wait(_backoff(attempt));
          continue;
        }
        throw SaveslotException('unreachable', '$method ${url.path}: no answer', cause: cause);
      }
      if ((response.statusCode == 429 || response.statusCode == 503) && attempt < _retries) {
        final wait = retryAfter(response.headers['retry-after']) ?? _backoff(attempt);
        await _wait(wait > maxWait ? maxWait : wait);
        continue;
      }
      return _answer(method, url, response);
    }
  }

  Object? _answer(String method, Uri url, http.Response response) {
    Object? parsed;
    try {
      parsed = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException catch (cause) {
      throw SaveslotException(
        'bad_reply',
        '$method ${url.path}: the answer is not JSON',
        status: response.statusCode,
        cause: cause,
      );
    }
    if (response.statusCode >= 200 && response.statusCode < 300) return parsed;
    final error = parsed is Map<String, Object?> ? parsed['error'] : null;
    final code = error is Map<String, Object?> ? error['code'] : null;
    if (error is! Map<String, Object?> || code is! String) {
      throw SaveslotException(
        'bad_reply',
        '$method ${url.path}: status ${response.statusCode}',
        status: response.statusCode,
      );
    }
    final message = error['message'];
    throw SaveslotException(
      code,
      message is String ? message : code,
      status: response.statusCode,
      details: error,
    );
  }
}

/// Every header value as UTF-8 bytes, checked before the first try: a value HTTP cannot carry (a
/// line break in an extra header, say) is the caller's mistake, refused at once. Surrounding
/// spaces and tabs are dropped, as HTTP drops them.
Map<String, String> _sendable(Map<String, String> values) {
  final out = <String, String>{};
  for (final MapEntry(:key, :value) in values.entries) {
    final trimmed = value.replaceAll(RegExp(r'^[ \t]+|[ \t]+$'), '');
    if (!RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$").hasMatch(key) || !_canSend(trimmed)) {
      throw const SaveslotException('invalid_argument', 'a header value cannot be sent');
    }
    out[key] = utf8Header(trimmed);
  }
  return out;
}

/// A header value HTTP can carry: no NUL, no line break, and valid Unicode.
bool _canSend(String value) =>
    !value.contains('\u0000') &&
    !value.contains('\r') &&
    !value.contains('\n') &&
    _isWellFormed(value);

/// The body as JSON; a value JSON cannot carry is refused, not retried.
String _serialize(Object body) {
  try {
    return jsonEncode(body);
  } on Object catch (cause) {
    throw SaveslotException(
      'invalid_argument',
      'the request body cannot be serialized as JSON',
      cause: cause,
    );
  }
}

/// `Idempotency-Key` (given, or a new one) and `X-Task-Id` (when given) of a write or a draft.
Map<String, String> _writeHeaders(String? idempotencyKey, String? task) {
  final key = idempotencyKey ?? _uuid();
  checkHeaderText('Idempotency-Key', key);
  if (task != null) checkHeaderText('X-Task-Id', task);
  return {'idempotency-key': key, 'x-task-id': ?task};
}

final Random _random = Random.secure();

/// A random UUID (version 4).
String _uuid() {
  final b = List<int>.generate(16, (_) => _random.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

/// As `URLSearchParams` encodes a query: `application/x-www-form-urlencoded`.
String _form(Map<String, String> query) => query.entries
    .map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
    .join('&');

SlotSummary _readSlot(Object? s) {
  final o = s is Map<String, Object?> ? s : null;
  final slot = o?['slot'];
  final sv = o?['sv'];
  final tables = o?['tables'];
  if (slot is! String || sv is! num || tables is! List<Object?>) {
    throw const SaveslotException('bad_reply', 'a slot in the catalog answer is not readable');
  }
  return SlotSummary(slot, _text(o!['slot_id']) ?? '', sv.toInt(), _text(o['timezone']) ?? '', [
    for (final t in tables)
      t is Map<String, Object?> ? (_plain(t['table']), _text(t['kind']) ?? '') : ('', ''),
  ]);
}

TableInfo _readTable(Object? t) {
  final o = t is Map<String, Object?> ? t : null;
  final table = o?['table'];
  final slot = o?['slot'];
  final sv = o?['sv'];
  final fields = o?['fields'];
  if (table is! String || slot is! String || sv is! num || fields is! List<Object?>) {
    throw const SaveslotException('bad_reply', 'a table in the catalog answer is not readable');
  }
  final key = o!['external_key'];
  return TableInfo(
    slot,
    table,
    sv.toInt(),
    _text(o['kind']) ?? '',
    [for (final f in fields) f is Map<String, Object?> ? _plain(f['name']) : ''],
    key is List<Object?> ? [for (final k in key) _plain(k)] : null,
  );
}

/// The five outcome counts of `external_key_summary`.
const summaryCounts = ['created', 'updated', 'unchanged', 'pending', 'skipped'];

/// Five outcome counts, each a non-negative integer.
bool _isSummary(Object? s) =>
    s is Map<String, Object?> && summaryCounts.every((c) => countOf(s[c]) != null);

/// JavaScript's `Number.MAX_SAFE_INTEGER`.
const maxSafeInteger = 9007199254740991;

/// A count: a JSON number that is a non-negative integer JavaScript holds exactly
/// (`Number.isSafeInteger`; 2.0 is the whole number 2); null for anything else.
int? countOf(Object? n) =>
    n is num && n >= 0 && n <= maxSafeInteger && n == n.truncateToDouble() ? n.toInt() : null;

/// A JSON value when it is text; null otherwise.
String? _text(Object? v) => v is String ? v : null;

/// A JSON value as text, as `String(value)` gives it: `undefined` for a missing one.
String _plain(Object? v) => v == null ? 'undefined' : (v is String ? v : jsonEncode(v));

/// Seconds, or an HTTP date; a value that is neither is ignored.
Duration? retryAfter(String? header) {
  if (header == null) return null;
  final text = header.trim();
  final seconds = text.isEmpty ? 0.0 : double.tryParse(text);
  if (seconds != null && seconds.isFinite && seconds >= 0) {
    // Above a day it is waited for no longer than the cap anyway; a larger number of
    // milliseconds would overflow.
    return Duration(milliseconds: (min(seconds, 86400) * 1000).round());
  }
  final at = _httpDate(text);
  if (at == null) return null;
  final wait = at.difference(DateTime.now());
  return wait.isNegative ? Duration.zero : wait;
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// An HTTP date, `Wed, 21 Oct 2015 07:28:00 GMT` (RFC 9110 IMF-fixdate); null for anything else.
DateTime? _httpDate(String text) {
  final m = RegExp(
    r'^[A-Za-z]{3}, (\d{2}) ([A-Za-z]{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$',
  ).firstMatch(text);
  if (m == null) return null;
  final month = _months.indexOf(m.group(2)!) + 1;
  if (month == 0) return null;
  int n(int i) => int.parse(m.group(i)!);
  return DateTime.utc(n(3), month, n(1), n(4), n(5), n(6));
}

/// 1 s, 2 s, 4 s … at most 30 s.
Duration _backoff(int attempt) =>
    Duration(milliseconds: min(30000, 1000 * pow(2, min(attempt, 5)).toInt()));
