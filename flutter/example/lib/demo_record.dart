import 'package:saveslot_connector/saveslot_connector.dart';

/// One record of the `taps` table: how one thing the connector collected becomes a row.
class DemoRecord extends SlotRecord {
  final String tapId;
  final DateTime tappedAt;
  final String device;

  const DemoRecord(this.tapId, this.tappedAt, this.device);

  @override
  String table() => 'taps';

  @override
  Map<String, Object?> fields() => {
    'tap_id': tapId,
    'tapped_at': rfc3339(tappedAt),
    'device': device,
  };
}

/// A time as RFC 3339 text with its UTC offset, to the second: `2026-11-24T15:00:00+08:00`.
String rfc3339(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  final offset = t.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final minutes = offset.inMinutes.abs();
  return '${t.year.toString().padLeft(4, '0')}-${two(t.month)}-${two(t.day)}'
      'T${two(t.hour)}:${two(t.minute)}:${two(t.second)}'
      '$sign${two(minutes ~/ 60)}:${two(minutes % 60)}';
}
