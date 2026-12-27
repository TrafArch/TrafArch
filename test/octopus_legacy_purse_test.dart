import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_balance.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_name_extension.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';

void main() {
  test('旧快照只有 0117 原始块时只恢复本卡的含额度金额', () {
    const idm = '0101010203040506';
    CardSessionSnapshot captured(String id, {int? fill}) => CardSessionSnapshot(
      context: const ArchiveContext(systemId: 'felica_octopus'),
      extensions: {
        'felicaSystems': {
          '8008': {
            'idm': id,
            'rawBlocks': [
              {
                'label': '0117 / 0',
                'bytes': fill == null
                    ? [0, 0, 1, 0x5e, ...List.filled(12, 0)]
                    : List.filled(16, fill),
              },
            ],
          },
        },
      },
    );
    final card = SavedCard(
      id: '1',
      cardFingerprint: 'felica:octopus:idm:$idm',
      createdAt: 1,
      updatedAt: 1,
      cardType: CardTypes.octopus,
      identificationSource: 'parser_only',
    );
    expect(archivedOctopusInclusiveBalanceMinor(card, captured(idm)), 3500);
    for (final fill in [0xFF, 0]) {
      expect(
        archivedOctopusInclusiveBalanceMinor(card, captured(idm, fill: fill)),
        isNull,
      );
    }
    expect(
      archivedOctopusInclusiveBalanceMinor(card, captured('0101010203040599')),
      isNull,
    );
    CardSessionSnapshot normalized(CardSessionSnapshot evidence) =>
        CardSessionSnapshot(
          extensions: {
            ...evidence.extensions,
            'octopusPurse': {
              'version': 2,
              'idm': idm,
              'raw': 0,
              'issueType': 'sold',
              'amountMinor': -3500,
              'reserveMinor': 3500,
            },
          },
        );
    expect(capturedOctopusPurse(normalized(captured(idm, fill: 0))), isNull);
    for (final evidence in [
      const CardSessionSnapshot(),
      captured(idm, fill: 0xFF),
      captured('0101010203040599', fill: 0),
    ]) {
      expect(capturedOctopusPurse(normalized(evidence))?.raw, 0);
    }
  });
  // Old captures interpreted the same raw 350 using the printed number length.
  // The archive must keep the bytes and never reuse that choice as a card type.
  for (final (format, oldNet) in [('8+1', 0), ('9+1', -1500)]) {
    test('旧卡面格式 $format 不能决定净余额，含额度读数可还原', () {
      final snap = CardSessionSnapshot(
        parseVersion: 1,
        context: const ArchiveContext(
          systemId: 'felica_octopus',
          currencyCode: 'HKD',
          minorUnitDigits: 2,
          observedFields: {'balanceFen': true},
        ),
        extensions: {
          'octopusPurse': {
            'idm': '0101010203040506',
            'raw': 350,
            'format': format,
            'amountMinor': oldNet,
            'capturedAt': '2026-11-01T00:00:00Z',
          },
          'observations': {'balanceFen': oldNet, 'currencyCode': 'HKD'},
        },
      );
      final card = SavedCard(
        id: '1',
        cardFingerprint: 'felica:octopus:idm:0101010203040506',
        createdAt: 1,
        updatedAt: 1,
        cardType: CardTypes.octopus,
        identificationSource: 'parser_only',
        balanceFen: oldNet,
        currencyCode: 'HKD',
        sessionDataJson: snap.encode(),
      );
      expect(card.balanceText, contains('额度未确认'));
      expect(archivedOctopusInclusiveBalanceMinor(card, snap), 3500);
    });
  }
}
