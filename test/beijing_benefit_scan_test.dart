import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_discount_evidence.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_hex.dart';

void main() {
  for (final (length, year) in [(50, 0x25), (49, 0x25), (50, 0x90)]) {
    test('逐应用北京 DF1001 与 MOT.BMAC001 隔离累计证据，长度 $length 年字节 $year', () async {
      final local = List.filled(length, 0)
        ..setRange(37, 43, [year, 6, 0x15, 0xf8, 0x2a, 0]);
      final mot = List.filled(length, 0)
        ..setRange(9, 15, [0x25, 6, 0x15, 0, 0x31, 0x40]);
      final issuer = List.filled(60, 0)
        ..[0] = 0x10
        ..setRange(24, 32, [0x20, 0x20, 1, 1, 0x20, 0x30, 1, 1]);
      final commands = <String>[];
      final scan = await LocalCardReader((cmd) async {
        final hex = LocalHex.bytesToHex(cmd);
        commands.add(hex);
        return switch (hex) {
          '00A40000023F00' ||
          '00A40000021001' ||
          '00A404001091560000144D4F542E424D4143303031' => [0x90, 0],
          '00B084003C' => [...issuer, 0x90, 0],
          '00B0850020' => [...List.filled(32, 0), 0x90, 0],
          '805C000204' => [0, 0, 0, 20, 0x90, 0],
          '00B0950032' => [...local, 0x90, 0],
          '00B2011C32' => [...mot, 0x90, 0],
          _ => [0x6a, 0x82],
        };
      }).scan();
      for (final cmd in ['00B0950032', '00B2011C32']) {
        expect(commands.where((item) => item == cmd), hasLength(1));
      }
      final df = scan.applications.singleWhere((a) => a.appId == 'df1001');
      final bj = scan.applications.singleWhere((a) => a.appId == 'mot_bmac');
      expect(df.balanceFen, 20);
      expect(bj.balanceFen, isNull);
      expect(bj.observations['SFI 0x03 #1'], LocalHex.bytesToHex(mot));
      expect(df.observations['SFI 0x03 #1'], isNull);
      final payload = df.toJson()['payload'] as Map;
      final extras = payload['observations'] as Map?;
      if (length == 50) {
        final raw = (payload['records'] as List).whereType<Map>().singleWhere(
          (r) => r['commandHex'] == '00B0950032',
        );
        expect(raw['rawBody'], [...local, 0x90, 0]);
        expect(raw['type'], 0);
      }
      final valid = length == 50 && year == 0x25;
      final aux = ArchiveDiscountEvidence(
        CardSessionSnapshot(
          extensions: {
            'applicationEvidence': [df.toJson(), bj.toJson()],
          },
        ),
      );
      expect(aux.localTotal?.amountFen, valid ? 11000 : null);
      expect(aux.tuTotal, isNull);
      expect(extras?['displayAmount'], valid ? 11000 : null);
      expect(extras?['displayDate'], valid ? startsWith('2025-06-15') : isNull);
      expect(extras?['displayCategory'], valid ? 'f806b' : null);
    });
  }
}
