import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('SQLite runtime includes security fixes through 3.55.0', () {
    const minimumVersionNumber = 3 * 1000000 + 55 * 1000;

    expect(
      sqlite3.version.versionNumber,
      greaterThanOrEqualTo(minimumVersionNumber),
      reason: 'Loaded SQLite ${sqlite3.version.libVersion} is older than 3.55.0',
    );
  });
}
