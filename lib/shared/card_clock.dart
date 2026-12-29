String _two(int value) => value.toString().padLeft(2, '0');

/// Use the calendar fields selected by the caller, including the original year.
String cardDateText(DateTime t) => '${t.year}-${_two(t.month)}-${_two(t.day)}';

String cardClockText(DateTime t, {bool secondsKnown = true}) =>
    '${_two(t.hour)}:${_two(t.minute)}'
    '${secondsKnown ? ':${_two(t.second)}' : ''}';

String cardDateTimeText(DateTime t, {bool secondsKnown = true}) =>
    '${cardDateText(t)} ${cardClockText(t, secondsKnown: secondsKnown)}';
