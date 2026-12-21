/// A clock retained by the capture, with the original timezone evidence.
typedef CapturedArchiveTime = ({String text, String basis});

final _civilIso = RegExp(
  r'^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.\d{1,6})?'
  r'(Z|[+-](?:(?:0\d|1[0-3]):[0-5]\d|14:00))?$',
);

RegExpMatch? _checkedCivil(String civil) {
  final match = _civilIso.firstMatch(civil);
  if (match == null) return null;
  // DateTime.tryParse normalizes invalid dates such as February 30.
  final wall = match[1]!;
  final date = DateTime.tryParse('${wall}Z');
  return date != null && archiveCivilText(date) == wall ? match : null;
}

/// The device recorded this read, so a legacy timestamp without a zone
/// keeps its local-time semantics. Card clocks keep their own basis below.
DateTime? tryParseArchiveReadTime(Object? value) {
  if (value is! String || _checkedCivil(value.replaceFirst(' ', 'T')) == null) {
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
  final match = _checkedCivil(civil);
  if (match == null) return null;
  final zone = match[2];
  final utc =
      representation['basis'] == 'utc' || representation['isUtc'] == true;
  final local =
      representation['basis'] == 'parser-local-unverified' ||
      representation['isUtc'] == false;
  if ((utc || zone == 'Z') && local) return null;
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
