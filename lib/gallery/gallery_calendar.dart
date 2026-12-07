/// Compare the supplied calendar dates without converting the card's civil
/// time or depending on the length of a day in the device's local time zone.
DateTime galleryCalendarDay(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day);

String galleryTripDateLabel(DateTime date, DateTime today) {
  final days = galleryCalendarDay(today)
      .difference(galleryCalendarDay(date))
      .inDays;
  if (days == 0) return '今天';
  if (days == 1) return '昨天';
  if (date.year == today.year) return '${date.month}月${date.day}日';
  return '${date.year}年${date.month}月${date.day}日';
}
