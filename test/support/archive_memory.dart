import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';

/// Keep Drift's normal asynchronous stream closing for storage tests.
(AppDatabase, CardRepository) memoryArchive() {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return (db, CardRepository(db));
}

/// Simulate an external writer. Preserve the original dirty flag and indexes.
Future<void> overwriteArchivePayload(
  AppDatabase db,
  String payload,
  String cardId,
) => db.customStatement(
  'UPDATE archive_documents SET payload_json=? WHERE card_id=?',
  [payload, cardId],
);

class ArchiveTestWallet {
  const ArchiveTestWallet(
    this.fingerprint, {
    this.identity = const CardArchiveIdentity(cardType: 'china_tunion'),
  });

  final String fingerprint;
  final CardArchiveIdentity identity;

  Future<void> save(
    CardRepository repo, {
    String? cardNumber,
    int? balanceFen,
    String? currencyCode,
    int? transactionCount,
    String? sessionDataJson,
    DateTime? readAt,
  }) => repo.saveIdentity(
    fingerprint: fingerprint,
    identity: identity,
    cardNumber: cardNumber,
    balanceFen: balanceFen,
    currencyCode: currencyCode,
    transactionCount: transactionCount,
    sessionDataJson: sessionDataJson,
    readAt: readAt,
  );
}
