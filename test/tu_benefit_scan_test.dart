import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/scan/application/tu_cu_wallet_scan.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transport/transport_failure.dart';

import 'support/hex_fixture.dart';

void main() {
  final commands = <String>[];
  setUp(commands.clear);
  Future<TuCuWalletScanResult> scan(
    String issuer,
    Map<String, String> replies, {
    String? loseAt,
  }) => TuCuWalletScan(
    ApduExchange(
      transceive: (apdu) async {
        final command = toHex(apdu);
        commands.add(command);
        if (command == loseAt) {
          throw const TransportFailure(
            kind: TransportFailureKind.tagLost,
            message: 'fixture',
          );
        }
        if (command.contains('A000000632010105')) return [0x90, 0];
        if (command == '00B0950000') {
          return okHex(
            '0200${issuer}123456780101031047700000000000012024010120291231AABB',
          );
        }
        if (command == '00B0970000') {
          return okHex('${'00' * 6}2900000001${'00' * 49}');
        }
        if (command == '805C000204') return okHex('0000012C');
        if (command == '00B201C500') {
          return okHex(
            [
              for (var i = 3; i > 0; i--)
                '000${i}000000000000C8061234567890122024050108300$i',
            ].join(),
          );
        }
        if (replies[command] case final body?) return okHex(body);
        return [0x6A, 0x82];
      },
    ),
  ).read();

  test('上海 TU 只保留完整辅助文件，逐笔遇到截短停止，不增加主流水', () async {
    final result = await scan('2900', {
      '00B2028410': '01' * 16,
      '00B2028C10': '02' * 16,
      '00B205A410': '04' * 16,
      '00B2013C10': '05' * 16,
      '00B2023C10': '03' * 15,
    });
    final evidence = result.tu.evidence;
    expect(evidence.readSucceeded, isTrue);
    expect(result.tu.card!.transactions, hasLength(3));
    expect(evidence.observations['benefit.sh.10.2'], '01' * 16);
    expect(evidence.observations['benefit.sh.11.2'], '02' * 16);
    expect(evidence.observations['benefit.sh.14.5'], '04' * 16);
    expect(evidence.observations['benefit.sh.07.1'], '05' * 16);
    expect(evidence.observations.containsKey('benefit.sh.07.2'), isFalse);
    expect(commands, isNot(contains('00B2033C10')));
    expect(
      commands.indexOf('00B2013C10'),
      lessThan(commands.indexWhere((s) => s.contains('A000000632010106'))),
    );
  });

  test('南京 TU 辅助槽独立，拒绝填充和错长记录', () async {
    final result = await scan('3010', {
      '00B2013C40': 'FF' * 64,
      '00B2023C40': '20' * 64,
    });
    final evidence = result.tu.evidence;
    expect(evidence.observations.containsKey('benefit.nj.07.1'), isFalse);
    expect(evidence.observations['benefit.nj.07.2'], '20' * 64);
    expect(commands, isNot(contains('00B2013C10')));
    final partial = await scan('3010', {
      '00B2013C40': '20' * 64,
      '00B2023C40': '01' * 16,
    });
    expect(partial.tu.evidence.observations['benefit.nj.07.1'], '20' * 64);
    expect(
      partial.tu.evidence.observations.containsKey('benefit.nj.07.2'),
      isFalse,
    );
  });

  test('北京 TU 只观察当前应用 0x08，拒读不会影响主钱包', () async {
    final result = await scan('1000', {'00B2014432': '01' * 50});
    expect(result.tu.evidence.observations['benefit.bj.08.1'], '01' * 50);
    expect(commands, isNot(contains('00B2011C32')));
    final rejected = await scan('1000', {});
    expect(rejected.tu.evidence.readSucceeded, isTrue);
    expect(rejected.tu.evidence.balanceFen, 300);
    expect(rejected.tu.card!.transactions, hasLength(3));
  });

  test('不依据 TU17 管理城市单独读取辅助文件', () async {
    await scan('4520', {});
    for (final command in [
      '00B2014432',
      '00B2013C40',
      '00B2028410',
      '00B2028C10',
      '00B2013C10',
    ]) {
      expect(commands, isNot(contains(command)));
    }
  });

  test('TU 辅助文件读取断卡保留前缀及主钱包，停止后续 I/O', () async {
    final result = await scan('3010', {
      '00B2013C40': '20' * 64,
    }, loseAt: '00B2023C40');
    expect(commands.last, '00B2023C40');
    expect(
      result.tu.evidence.transportFailure?.kind,
      TransportFailureKind.tagLost,
    );
    expect(result.tu.evidence.observations['benefit.nj.07.1'], '20' * 64);
    expect(result.tu.card!.transactions, hasLength(3));
  });
}
