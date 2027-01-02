import '../features/archive/application/archive_records_json.dart'
    show archiveFieldDebitUsesExitDate, archiveFieldDisplayTime;

/// Compare the supplied calendar dates without converting the card's civil
/// time or depending on the length of a day in the device's local time zone.
DateTime galleryCalendarDay(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day);

/// The UTC rendering of a legacy epoch is export evidence only. It cannot
/// establish the card's calendar day for a ticket or a spending period.
String? galleryFieldRecordTime(Map<String, dynamic> row) {
  if (row['time_basis'] == 'stored_epoch_unverified') return null;
  // TU Reader has one transaction date. Unrelated extension fields must
  // not provide a substitute when its original time is missing.
  final keys =
      row.containsKey('tu_reader_originals') ||
          row.containsKey('tu_reader_wallet_transaction')
      ? const ['time']
      : const ['time', 'exit_time', 'entry_time'];
  for (final key in keys) {
    final value = row[key];
    if (value is String && value.trim().isNotEmpty) {
      if (key == 'entry_time' && archiveFieldDebitUsesExitDate(row)) return null;
      return archiveFieldDisplayTime(value.trim());
    }
  }
  return null;
}

String galleryTripDateLabel(DateTime date, DateTime today) {
  final days = galleryCalendarDay(today)
      .difference(galleryCalendarDay(date))
      .inDays;
  if (days == 0) return '今天';
  if (days == 1) return '昨天';
  if (date.year == today.year) return '${date.month}月${date.day}日';
  return '${date.year}年${date.month}月${date.day}日';
}
