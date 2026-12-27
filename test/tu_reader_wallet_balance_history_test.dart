import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_card_info.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_import.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/data/tu_reader_backup.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';

import 'support/test_database.dart';

TuReaderCard _observation(
  int? fen, {
  int appReadAt = 0,
  int lastReadAt = 0,
  String? number,
}) => TuReaderCard('source', '钱包', const [], {
  'card': {'card_id': 'source', 'last_read_at': lastReadAt},
  'apps': [
    {
      'app_id': 1,
      'selected_aid': 'A000000632010105',
      'app_card_number': ?number,
      'read_at': appReadAt,
      'balance_fen': fen,
    },
  ],
  'raw': [],
});

CardArchiveDocument _import(List<TuReaderCard> observations) {
  var cards = <CardArchiveDocument>[];
  for (final observation in observations) {
    cards = TuReaderImport([observation], cards).plan(null).documents;
  }
  return CardArchiveDocument.decode(cards.single.encode());
}

void main() {
  test('来源应用编号复用但应用卡号变化时，卡包和详情都不借用另一张卡的余额', () async {
    final repo = CardRepository(testDatabase());
    final old = _observation(1200, appReadAt: 200, number: '00001');
    final other = _observation(0, appReadAt: 100, number: '00002');
    final different = _observation(null, appReadAt: 250, number: '00002');
    final missing = _observation(null, appReadAt: 300);
    final unnumbered = _observation(800, appReadAt: 300);
    for (final (observations, expected) in [
      ([old, _observation(null, appReadAt: 300, number: '00002')], null),
      ([old, other], 0),
      ([old, _observation(null, appReadAt: 300, number: '00001')], 1200),
      ([old, missing], 1200),
      ([old, other, missing], null),
      ([old, different, missing], null),
      ([old, different, _observation(350, appReadAt: 100)], 350),
      (
        [old, different, _observation(null, appReadAt: 300, number: '00001')],
        1200,
      ),
      ([old, other, unnumbered], 800),
      ([old, unnumbered, other], 0),
    ]) {
      final archive = _import(observations);
      await repo.importDocuments([archive]);
      final preview = await repo.walletPreview(archive.card.id);
      final detail = await repo.getArchiveRows(archive.card.id);
      expect(tuReaderWalletBalanceFen(detail.cardExtensions), expected);
      expect(tuReaderWalletBalanceFen(preview!.extensions), expected);
      expect(
        tuReaderStoredCards(detail.cardExtensions, includeHistory: true),
        hasLength(observations.length),
      );
      await repo.deleteCard(archive.card.id);
    }
  });

  test('importing older history preserves the observed wallet balance', () {
    final old = _observation(2000, appReadAt: 100, lastReadAt: 400);
    final recent = _observation(1200, appReadAt: 200, lastReadAt: 300);
    final undated = _observation(750);
    for (final order in [
      [recent, old],
      [old, recent, old],
      [recent, old, undated, recent],
      [recent, _observation(750, lastReadAt: 900)],
    ]) {
      final document = _import(order);
      expect(tuReaderWalletBalanceFen(document.cardExtensions), 1200);
      final evidence = document.cardExtensions['tuReaderDatabase'] as Map;
      expect(evidence['source'], hasLength(order.toSet().length));
    }
  });

  test('dated card snapshots order balances when wallet reads are undated', () {
    final newer = _observation(0, lastReadAt: 200);
    final older = _observation(2000, lastReadAt: 100);
    expect(tuReaderWalletBalanceFen(_import([newer, older]).cardExtensions), 0);
  });

  test('conflicting balances with no ordering evidence remain unknown', () {
    for (final timestamp in [0, 150]) {
      final a = _observation(1200, appReadAt: timestamp);
      final b = _observation(2000, appReadAt: timestamp);
      expect(tuReaderWalletBalanceFen(_import([a, b]).cardExtensions), isNull);
      expect(tuReaderWalletBalanceFen(_import([b, a]).cardExtensions), isNull);
    }
  });
}
