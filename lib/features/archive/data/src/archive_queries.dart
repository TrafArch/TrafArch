import 'package:drift/drift.dart';

import '../app_database.dart';

/// Index reads shared by capture, projection, document refresh and undo.
/// The caller owns the transaction. An indexed batch alone is not evidence
/// that its owner matches the card being refreshed.
extension ArchiveIndexQueries on AppDatabase {
  Future<List<QueryRow>> archiveRows(String sql, List<Variable> variables) =>
      customSelect(sql, variables: variables).get();

  Future<QueryRow?> archiveRow(String sql, List<Variable> variables) =>
      customSelect(sql, variables: variables).getSingleOrNull();

  Selectable<SavedCard> archiveCardById(String id) =>
      select(savedCards)..where((card) => card.id.equals(id));

  Future<List<CardReadBatch>> archiveBatchesFor(
    String id, {
    bool newestFirst = false,
  }) {
    final query = select(cardReadBatches)
      ..where((batch) => batch.cardId.equals(id));
    if (newestFirst) {
      query.orderBy([
        (batch) => OrderingTerm.desc(batch.readAt),
        (batch) => OrderingTerm.desc(batch.id),
      ]);
    }
    return query.get();
  }

  Future<List<QueryRow>> archiveObservationRows(String id) => archiveRows(
    'SELECT field_name, observed_at FROM archive_field_observation_times WHERE card_id=?',
    [Variable(id)],
  );

  Future<QueryRow?> archiveBalanceTime(String id) => archiveRow(
    'SELECT observed_at FROM archive_field_observation_times '
    'WHERE card_id=? AND field_name=?',
    [Variable(id), Variable('balanceFen')],
  );
}
