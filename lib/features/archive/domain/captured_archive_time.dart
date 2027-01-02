/// A clock retained by the capture, with the original timezone evidence.
typedef CapturedArchiveTime = ({String text, String basis});

// Both archive envelopes require a zone. Keep the compact dates and shorter
// clocks accepted by earlier imports, but reject normalized overflow.
final _exportIso = RegExp(
  r'^([+-]?\d{4,6})-?(\d\d)-?(\d\d)[ T](?:[01]\d|2[0-3])'
  r'(?::?[0-5]\d(?::?[0-5]\d(?:[.,]\d+)?)?)?'
  r' ?(?:Z|[+-](?:(?:0\d|1[0-3]):[0-5]\d|14:00))$',
);

DateTime? tryParseArchiveExportTime(Object? value) {
  if (value is! String) return null;
  final stamp = _exportIso.firstMatch(value);
  if (stamp == null) return null;
  // Validate the printed day before applying an offset that may change it.
  final date = DateTime.tryParse('${stamp[1]}-${stamp[2]}-${stamp[3]}T00:00Z');
  if (date == null ||
      date.month != int.parse(stamp[2]!) ||
      date.day != int.parse(stamp[3]!)) {
    return null;
  }
  return DateTime.tryParse(value);
}

final _civilIso = RegExp(
  r'^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.\d{1,6})?'
  r'(Z|[+-](?:(?:0\d|1[0-3]):[0-5]\d|14:00))?$',
);

/// Decode the printed calendar fields before interpreting a zone or offset.
/// UTC here is an arithmetic carrier, not a claim about the card's timezone.
({DateTime wall, String? zone})? archiveCivilClock(String text) {
  final match = _civilIso.firstMatch(text);
  if (match == null) return null;
  final zone = match[2];
  final wall = text.substring(0, text.length - (zone?.length ?? 0));
  final date = DateTime.tryParse('${wall}Z');
  // DateTime.tryParse normalizes invalid dates such as February 30.
  if (date == null || archiveCivilText(date) != match[1]) return null;
  return (wall: date, zone: zone);
}

/// Null indicates conflicting claims. An explicit numeric offset is checked
/// separately by the import and display rules that support offset timestamps.
bool? archiveClockUsesUtc(Map clock, String? zone) {
  final utc = zone == 'Z' || clock['basis'] == 'utc' || clock['isUtc'] == true;
  final local =
      clock['basis'] == 'parser-local-unverified' || clock['isUtc'] == false;
  return utc && local ? null : utc;
}

/// A local card clock can have a valid calendar day but an invalid time.
/// Never turn that day into an instant or use it to pair journey endpoints.
String? archiveDayWithInvalidClock(Map<String, dynamic> fields, String key) {
  final epoch = archiveRecordEpoch(fields, key);
  if (epoch == null || epoch < -8640000000000000 || epoch > 8640000000000000) {
    return null;
  }
  final captured = fields['capturedTimes'];
  final clock = captured is Map ? captured[key] : null;
  if (clock is! Map || archiveClockUsesUtc(clock, null) != false) return null;
  final civil = clock['civil'];
  if (civil is! String) return null;
  final match = _civilIso.firstMatch(civil);
  if (match == null || match[2] != null || archiveCivilClock(civil) != null) {
    return null;
  }
  final day = civil.substring(0, 10);
  final date = DateTime.tryParse('${day}T00:00:00Z');
  return date != null && date.year > 0 && date.toIso8601String().startsWith(day)
      ? day
      : null;
}

/// The device recorded this read, so a legacy timestamp without a zone
/// keeps its local-time semantics. Card clocks keep their own basis below.
DateTime? tryParseArchiveReadTime(Object? value) {
  if (value is! String ||
      archiveCivilClock(value.replaceFirst(' ', 'T')) == null) {
    return null;
  }
  return DateTime.tryParse(value)?.toLocal();
}

/// Reject normalized civil dates and contradictory claims about an instant.
CapturedArchiveTime? readCapturedArchiveTime(
  Object? representation,
  Object? epoch,
) {
  if (representation is! Map) return null;
  final civil = representation['civil'];
  if (civil is! String) return null;
  final clock = archiveCivilClock(civil);
  if (clock == null) return null;
  final zone = clock.zone;
  final utc = archiveClockUsesUtc(representation, zone);
  if (utc == null) return null;
  if (zone == null && !utc) {
    return (text: civil, basis: 'card_local_unverified');
  }

  final offset = zone == null || zone == 'Z' ? '+00:00' : zone;
  if (utc && offset != '+00:00') return null;
  final capturedOffset = representation['conversionOffsetMinutes'];
  if (capturedOffset != null &&
      (capturedOffset is! int || archiveOffsetText(capturedOffset) != offset)) {
    return null;
  }
  final text = zone == null ? '${civil}Z' : civil;
  final instant = DateTime.tryParse(text);
  if (instant == null ||
      (epoch is int && instant.millisecondsSinceEpoch != epoch)) {
    return null;
  }
  return (text: text, basis: 'UTC$offset');
}

/// Legacy archives used zero when no clock was available. It can only be
/// interpreted as an actual instant if an independent captured clock supports it.
int? archiveRecordEpoch(Map<String, dynamic> fields, String key) {
  final epoch = fields[key];
  if (epoch is! int) return null;
  if (epoch != 0) return epoch;
  final captured = fields['capturedTimes'];
  return captured is Map &&
          readCapturedArchiveTime(captured[key], epoch) != null
      ? epoch
      : null;
}

/// After boarding, an application can still contain the last ride's exit.
/// Compare only confirmed, representable instants, including across midnight.
bool archiveExitPredatesEntry(int? entry, int? exit) =>
    entry != null &&
    exit != null &&
    entry <= 8640000000000000 &&
    exit >= -8640000000000000 &&
    exit < entry;

String archiveCivilText(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-${_two(value.month)}-${_two(value.day)}T${_two(value.hour)}:${_two(value.minute)}:${_two(value.second)}';
String _two(int value) => value.toString().padLeft(2, '0');
String archiveOffsetText(int minutes) =>
    '${minutes < 0 ? '-' : '+'}${_two(minutes.abs() ~/ 60)}:${_two(minutes.abs() % 60)}';
