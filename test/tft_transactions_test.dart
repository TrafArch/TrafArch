import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_hex.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';

const _sale = '0001000000000001230911223344556620261124173859';

Future<ApplicationEvidence> _scan(Map<(String, String), String> files) async {
  var directory = '';
  final scan = await LocalCardReader((bytes) async {
    final command = LocalHex.bytesToHex(bytes);
    if (bytes[1] == 0xA4) {
      directory = switch (command) {
        '00A404000DD156000015B9ABB9B2D3A6D3C3' => 'TFT',
        '00A40000021002' when directory == 'TFT' => '1002',
        _ => '',
      };
      return directory.isEmpty ? [0x6A, 0x82] : [0x90, 0];
    }
    final body = files[(directory, command)];
    return body == null
        ? [0x6A, 0x83]
        : [...LocalHex.hexToBytes(body), 0x90, 0];
  }).scan();
  return scan.applications.singleWhere((app) => app.appId == 'tft');
}

void main() {
  test('TFT history recognizes rotated slots by wallet, directory and complete body', () async {
    const firstNumber =
        '0123456789ABCDEF00009876543210112233445520200101202911300000';
    const otherNumber =
        '0123456789ABCDEF00009876543210112233445620200101202911300000';
    const otherSale = '0002000000000001230911223344556620261124173859';
    final first = await _scan({
      ('TFT', '00B095001E'): firstNumber,
      ('TFT', '00B201C417'): _sale,
      ('1002', '00B201C417'): _sale,
    });
    final rotated = await _scan({
      ('TFT', '00B095001E'): firstNumber,
      ('TFT', '00B201C417'): otherSale,
      ('TFT', '00B202C417'): _sale,
      ('1002', '00B201C417'): _sale,
    });
    final otherWallet = await _scan({
      ('TFT', '00B095001E'): otherNumber,
      ('TFT', '00B201C417'): _sale,
    });
    final batches = [
      for (final (id, app) in [
        ('new', rotated),
        ('old', first),
        ('other', otherWallet),
      ])
        ArchiveBatchEvidence(
          id: id,
          readAt: 0,
          storedParseVersion: 1,
          origin: 'nfc',
          timeSource: 'captured',
          issues: const [],
          decoded: CardSessionSnapshot.decodeResult(
            CardSessionSnapshot(
              extensions: {
                'applicationEvidence': [app.toJson()],
              },
            ).encode(),
          ),
        ),
    ];
    final rows = ArchiveHistory.projectLocalCardRecords(batches);
    expect(
      rows.map(
        (r) => (r.batchId, r.fields['directory'], r.fields['statusCode']),
      ),
      unorderedEquals([
        ('new', 'TFT', 2),
        ('new', 'TFT', 1),
        ('new', '1002', 1),
        ('other', 'TFT', 1),
      ]),
    );
  });

  test(
    'TFT counts mirrored slots once in each ledger, retaining raw reads',
    () async {
      const laterSale = '0002000000000001230911223344556620261124173859';
      const mirror = '0003000000000001230911223344556620261124173859';
      final wallet = await _scan({
        ('TFT', '00B201C417'): _sale,
        ('TFT', '00B202C417'): _sale,
        ('TFT', '00B203C417'): laterSale,
        ('TFT', '00B2018417'): mirror,
        ('TFT', '00B2014C17'): mirror,
        ('1002', '00B201C417'): _sale,
        ('1002', '00B2014C17'): mirror,
      });
      expect(wallet.trips.map((r) => (r.directory, r.statusCode)), [
        ('TFT', 1),
        ('TFT', 2),
        ('1002', 1),
      ]);
      expect(wallet.trips.map((r) => r.tripDelta), [null, null, -291]);
      expect(
        wallet.records.where(
          (r) => r.commandHex != null && r.response?.length == 25,
        ),
        hasLength(7),
      );
    },
  );

  test(
    'TFT preserves unknown terminals without treating their prefix as a city',
    () async {
      final wallet = await _scan({('TFT', '00B201C417'): _sale});
      expect(wallet.trips.single.terminalHex, '112233445566');
      expect(wallet.trips.single.cityCode, 0);
    },
  );

  test(
    'TFT keeps undated purse entries and skips undated auxiliary slots',
    () async {
      const missingTime = '0001000000000001230911223344556600000000000000';
      final wallet = await _scan({
        ('TFT', '00B201C417'): missingTime,
        ('TFT', '00B2018417'): missingTime,
        ('TFT', '00B2014C17'): missingTime,
        ('TFT', '00B2024C17'): _sale,
        ('1002', '00B2014C17'): missingTime,
      });
      expect(wallet.trips.map((r) => (r.fileSelector, r.recordNumber)), [
        (0xC4, 1),
        (0x4C, 2),
      ]);
      expect(wallet.trips.first.timestamp.millisecondsSinceEpoch, 0);
      expect(
        wallet.records.where(
          (r) => r.commandHex == '00B2014C17' && r.response?.length == 25,
        ),
        hasLength(2),
      );
    },
  );
}
