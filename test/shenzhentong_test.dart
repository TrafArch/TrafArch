import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/card_identification_service.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/scan/application/response_diagnostic_capture.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/local/cards/shenzhentong.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_hex.dart';
import 'package:transit_card_analyzer/protocols/transport/transport_failure.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';

import 'support/hex_fixture.dart';
import 'support/local_wallet_fixture.dart';

const _tagLost = TransportFailure(
  kind: TransportFailureKind.tagLost,
  code: 'TAG_LOST',
  message: 'synthetic tag loss',
);

Future<LocalReadOutcome> _balance(List<int>? body, {List<int>? basic}) async {
  final reader = LocalCardReader((command) async {
    final cmd = toHex(command);
    if (basic != null && cmd == '00B0950020') return sw9000(basic);
    if (cmd == '805C000204') {
      return body == null ? [0x69, 0x85] : sw9000(body);
    }
    return _respond(command);
  });
  return (await reader.read())!;
}

Future<(CardInfo, List<ApduRecord>)> _readLogs(
  List<int> basic,
  List<int> first,
  List<int> second,
) async {
  final info = CardInfo();
  final records = <ApduRecord>[];
  final reader = Shenzhentong(
    ApduExchange(
      transceive: (cmd) async => switch (toHex(cmd)) {
        '00B0950020' => sw9000(basic),
        '00B201C400' => sw9000(first),
        '00B202C400' => sw9000(second),
        _ => [0x6A, 0x83],
      },
    ),
  );
  await reader.read(info, records);
  return (info, records);
}

void main() {
  test('PAY.SZT 空白编号不转换为十进制档案号，余额高位仍按钱包布局解释', () async {
    final service = CardIdentificationService(KnowledgeBase.empty());
    for (final (serial, number) in [
      ('FFFFFFFF', null),
      ('00000000', null),
      ('FEFFFFFF', '4294967294'),
      ('00FF00FF', '4278255360'),
    ]) {
      final basic = _basic()..setRange(16, 20, LocalHex.hexToBytes(serial));
      final result = await _balance(List.filled(4, 0xFF), basic: basic);
      final wallet = result.applications.singleApp('shenzhen');
      final identity = service.identify(result.parsedCard);
      expect(
        identity?.fingerprint,
        number == null ? null : 'local_card::$number',
      );
      expect(wallet.cardNumber, number);
      expect(result.readResult.info.rawInfo, basic);
      expect(result.readResult.info.expiryDate, DateTime(2030, 12, 31));
      expect(wallet.balanceFen, -1);
      expect(wallet.trips.map((r) => r.balanceDelta), [-300, 300]);
    }
  });

  test('深圳 TU 展示识别要求已确认应用和精确数字前缀', () {
    for (final serial in ['03104870400000000001', '00310487040000000001']) {
      expect(
        Shenzhentong.matchesTuIdentity(confirmed: true, cardNumber: serial),
        isTrue,
      );
      expect(
        Shenzhentong.matchesTuIdentity(confirmed: false, cardNumber: serial),
        isFalse,
      );
    }
    for (final serial in [null, '', '31048703', '31048704ABC', '02215840']) {
      expect(
        Shenzhentong.matchesTuIdentity(confirmed: true, cardNumber: serial),
        isFalse,
      );
    }
  });

  for (final serial in ['03104870400000000001', '03100000000000000001']) {
    test('PAY.SZT 与地区无关，TU 目录只影响卡名 serial=$serial', () async {
      final link = _TuLink(serial: serial);
      final outcome = (await LocalCardReader(link.call).read())!;
      final isShenzhen = serial.startsWith('031048704');
      final card = outcome.parsedCard;
      expect(
        card.parserId,
        isShenzhen ? CardParserIds.shenzhenTunion : CardParserIds.tunion,
      );
      expect(CardParserIds.isTUnionFamily(card.parserId), isTrue);
      expect(link.sztSelects, 1);
      expect(link.cuSelects, 4);
      expect(link.tuReads, 1);
      expect(card.info.balanceFen, 500);
      final szt = outcome.applications.singleApp('shenzhen');
      expect(szt.confirmed, isTrue);
      expect(szt.balanceFen, 12345);
      expect(szt.recordCount, 2);
      if (isShenzhen) {
        final service = CardIdentificationService(KnowledgeBase.empty());
        final identified = service.identify(card)!;
        final ordinary = service.identify(
          ParsedCard(
            parserId: CardParserIds.tunion,
            parserName: '交通联合',
            info: card.info,
            transactions: card.transactions,
          ),
        )!;
        expect(identified.identity.cardType, CardTypes.shenzhenTunion);
        expect(identified.fingerprint, ordinary.fingerprint);
        expect(card.localCard!.info.observedBalance, 12345);
        expect(card.localCard!.info.cardNumber, '4045620583');
        expect(card.localCard!.trips, hasLength(2));
        expect(outcome.readResult.info.cardNumber, isNot('4045620583'));
        expect(outcome.readResult.trips, isEmpty);
        expect(szt.payload, same(card.localCard));
        expect(card.dualApplication, isFalse, reason: '该字段专指 TU+CU，不冒充 CU');
      }
    });
  }

  for (final failSelect in [false, true]) {
    test('PAY.SZT 选择后继续读取 TU，TU 余额被拒时两侧独立 failSelect=$failSelect', () async {
      final link = _TuLink(rejectTuBalance: true, failSztSelect: failSelect);
      final outcome = (await LocalCardReader(link.call).read())!;
      expect(
        outcome.parsedCard.parserId,
        failSelect ? CardParserIds.tunion : CardParserIds.shenzhenTunion,
      );
      expect(outcome.parsedCard.info.balanceFen, isNull);
      expect(
        outcome.applications.singleApp('tu').state,
        ApplicationProbeState.partial,
      );
      expect(link.sztSelects, 1);
      final evidence = outcome.applications.singleApp('shenzhen');
      expect(evidence.confirmed, !failSelect);
      expect(evidence.balanceFen, failSelect ? null : 12345);
    });
  }

  for (final failAt in ['805C000204', '00B201C400']) {
    test('双应用中断保留独立部分结果且不继续 APDU at=$failAt', () async {
      final link = _TuLink(failAt: failAt);
      final outcome = (await LocalCardReader(link.call).read())!;
      expect(outcome.parsedCard.parserId, CardParserIds.localCard);
      expect(
        outcome.readResult.transportFailure!.kind,
        TransportFailureKind.tagLost,
      );
      expect(link.afterFailure, 0);
      expect(link.sztSelects, 1);
      final shenzhen = outcome.applications.singleApp('shenzhen');
      expect(shenzhen.state, ApplicationProbeState.partial);
      expect(shenzhen.balanceFen, failAt == '805C000204' ? null : 12345);
      expect(outcome.parsedCard.info.balanceFen, shenzhen.balanceFen);
      expect(
        outcome.applications.singleApp('tu').state,
        ApplicationProbeState.notProbed,
      );
    });
  }

  test('选择 PAY.SZT 时移卡，记录故障并停止后续钱包探测', () async {
    final link = _TuLink(failAt: '00A40400075041592E535A54');
    final scan = await LocalCardReader(link.call).scan();
    expect(scan.result, isNull);
    final shenzhen = scan.applications.singleApp('shenzhen');
    expect(shenzhen.transportFailure?.kind, TransportFailureKind.tagLost);
    expect(shenzhen.confirmed, isFalse);
    expect(
      scan.applications.singleApp('tu').state,
      ApplicationProbeState.notProbed,
    );
    expect(link.afterFailure, 0);
  });

  test('PAY.SZT 独立识别并按 Wiki 偏移读取专用文件', () async {
    final commands = <String>[];
    final result = await LocalCardReader((command) async {
      commands.add(toHex(command));
      return _respond(command);
    }).read();
    expect(result, isNotNull);
    final info = result!.readResult.info;
    expect(info.isSZT, isTrue);
    expect(info.cardNumber, '4045620583');
    expect(info.startDate, DateTime(2024, 1, 2));
    expect(result.parsedCard.info.effectiveDate, DateTime(2024, 1, 2));
    expect(info.expiryDate, DateTime(2030, 12, 31));
    expect(info.observedBalance, 12345);
    expect(info.rawInfo, _basic());
    final trips = result.readResult.trips;
    expect(trips, hasLength(2));
    expect(trips[0].balanceDelta, -300);
    expect(trips[1].balanceDelta, 300);
    expect(trips[0].timestamp, DateTime(2026, 10, 31, 12, 34, 56));
    expect(trips[0].terminalHex, '001234567890');
    expect(trips[0].identity!.take(2), [0x00, 0x17]);
    expect(trips[0].fileSelector, 0xC4);
    final selected = commands.indexOf('00A40400075041592E535A54');
    expect(selected, greaterThanOrEqualTo(0));
    expect(commands.skip(selected + 1).take(5), [
      '00B0950020',
      '805C000204',
      '00B201C400',
      '00B202C400',
      '00B203C400',
    ]);
  });

  // Boundary vectors follow PAY.SZT's 31-bit binary compatibility decoding.
  // 80000000 is also confirmed by physical frame 30 in the user's
  // transit_card_log_20261112_081207(1).json (official balance: zero).
  for (final (hex, fen, bcdFen) in <(String, int, int?)>[
    ('00000000', 0, 0),
    ('80000000', 0, 80000000),
    ('00000001', 1, 1),
    ('80000001', 1, 80000001),
    ('00003039', 12345, 3039),
    ('80003039', 12345, 80003039),
    ('00001234', 4660, 1234),
    ('0000007B', 123, null),
    ('8000007B', 123, null),
    ('7FFFFFFF', -1, null),
    ('FFFFFFFF', -1, null),
    ('7FFFFF9C', -100, null),
    ('FFFFFF9C', -100, null),
  ]) {
    test('PAY.SZT 余额 $hex 解码为 $fen 分，BCD 仅作对照且保留原文', () async {
      final body = LocalHex.hexToBytes(hex);
      final result = await _balance(body);
      final local = result.readResult;
      expect(local.info.observedBalance, fen);
      expect(result.parsedCard.info.balanceFen, fen);
      expect(local.extras.slots['szt.balanceRaw'], body);
      expect(local.extras.slots['szt.balanceBcdFen'], bcdFen);
      expect(local.extras.slots['szt.balanceEncoding'], 'binary-be-signed31');
      final record = local.records.singleWhere(
        (r) => r.commandHex == '805C000204',
      );
      expect(record.response, [...body, 0x90, 0x00]);
    });
  }

  for (final body in <List<int>>[
    [],
    [0, 0, 1],
    [0, 0, 0, 0, 1],
  ]) {
    test('PAY.SZT 余额长度 ${body.length} 无效时保留未知与原文', () async {
      final result = await _balance(body);
      expect(result.readResult.info.observedBalance, isNull);
      expect(result.parsedCard.info.balanceFen, isNull);
      expect(result.readResult.info.isSZT, isTrue);
      expect(result.readResult.extras.slots['szt.balanceRaw'], body);
    });
  }

  test('PAY.SZT 余额拒绝不伪造零余额且仍保留卡片身份', () async {
    final result = await _balance(null);
    expect(result.readResult.info.observedBalance, isNull);
    expect(result.parsedCard.info.balanceFen, isNull);
    expect(result.readResult.info.isSZT, isTrue);
    expect(result.readResult.extras.slots['szt.balanceRaw'], isNull);
  });

  test('TU 主钱包与 PAY.SZT 高位余额独立，不能对 TU 套深圳本地编码', () async {
    final link = _TuLink();
    final result = (await LocalCardReader((command) async {
      if (link.selected == 'SZT' && toHex(command) == '805C000204') {
        return sw9000([0x80, 0, 0x30, 0x39]);
      }
      return link.call(command);
    }).read())!;
    expect(result.parsedCard.parserId, CardParserIds.shenzhenTunion);
    expect(result.parsedCard.info.balanceFen, 500);
    expect(result.readResult.info.observedBalance, 500);
    final local = result.parsedCard.localCard!;
    expect(local.info.observedBalance, 12345);
    expect(local.extras.slots['szt.balanceHexFen'], 2147495993);
    expect(local.extras.slots['szt.balanceBcdFen'], 80003039);
  });

  test('实卡零余额日志冻结 HEX、BCD 对照和采用编码，不借用其他应用响应', () async {
    final result = await _balance([0x80, 0, 0, 0]);
    Map<String, Object?> frame(int index, String aid, String stage) => {
      'index': index,
      'selectedApplication': aid,
      'protocolStage': stage,
      'transport': 'iso-dep',
      'command': [0x80, 0x5C, 0, 2, 4],
      'response': [0x80, 0, 0, 0, 0x90, 0],
    };
    final fields = captureResponseFields(
      TransitReadOutcome(result.parsedCard),
      [
        frame(0, '5041592E535A54', Shenzhentong.moduleName),
        frame(1, '5041592E5449434C', '岭南通'),
        frame(2, '5041592E5449434C', Shenzhentong.moduleName),
      ],
    ).toList();
    expect(fields[0]['state'], 'decoded');
    expect(fields[0]['fields'], {
      'balanceFen': 0,
      'encoding': 'binary-be-signed31',
      'rawHex': '80000000',
      'unsignedHexFen': 2147483648,
      'bcdCandidateFen': 80000000,
      'bit31': 1,
    });
    expect(fields[1]['state'], 'unparsed');
    expect(fields[2]['state'], 'unparsed');
  });

  test('未知交易类型不猜收支，非法 BCD 和日历日期保留原文', () async {
    final basic = _basic()..setRange(20, 24, [0x20, 0x25, 0x02, 0x29]);
    final invalid = _log(0x09)..[22] = 0x6A;
    final unknown = _log(0x06);
    final (info, records) = await _readLogs(basic, invalid, unknown);
    expect(info.startDate, isNull);
    expect(info.observedBalance, isNull);
    final logs = records.where((r) => r.fileSelector == 0xC4).toList();
    expect(logs[0].hasError, isTrue);
    expect(logs[0].timestamp.millisecondsSinceEpoch, 0);
    expect(logs[0].rawBody, invalid);
    expect(logs[1].posType, 0x06);
    expect(logs[1].type, 0);
    expect(logs[1].balanceDelta, 0);
    expect(logs[1].rawBody, unknown);
  });

  test('截短信息不解析卡号，畸形记录保留并继续读取下一条', () async {
    final (info, records) = await _readLogs(_basic().sublist(0, 28), [
      1,
      2,
      3,
    ], _log(0x02));
    expect(info.cardNumber, isEmpty);
    expect(info.rawInfo, hasLength(28));
    expect(records.where((r) => r.hasError).single.rawBody, [1, 2, 3]);
    expect(records.where((r) => r.type == 2).single.balanceDelta, 300);
  });

  test('SELECT 失败时不认领深圳通', () async {
    final result = await LocalCardReader((_) async => [0x6A, 0x82]).read();
    expect(result, isNull);
  });

  test('应用确认后移卡保留深圳通身份及已读资料，不继续发送 APDU', () async {
    var lost = false;
    final result = await LocalCardReader((cmd) async {
      expect(lost, isFalse);
      if (toHex(cmd) == '00B201C400') {
        lost = true;
        throw _tagLost;
      }
      return _respond(cmd);
    }).read();
    expect(result!.readResult.info.isSZT, isTrue);
    expect(result.readResult.info.cardNumber, '4045620583');
    expect(result.readResult.readError, isNotNull);
  });

  test('循环记录读取有界，保留相同内容的不同槽位', () async {
    var calls = 0;
    final records = <ApduRecord>[];
    await Shenzhentong(
      ApduExchange(
        transceive: (cmd) async {
          if (cmd[1] == 0xB2) {
            calls++;
            return sw9000(_log(0x09));
          }
          return [0x6A, 0x82];
        },
      ),
    ).read(CardInfo(), records);
    expect(calls, 20);
    expect(records.where((r) => r.type == 2), hasLength(20));
  });
}

List<int> _respond(List<int> cmd) => switch (toHex(cmd)) {
  '00A40400075041592E535A54' => sw9000([]),
  '00B0950020' => sw9000(_basic()),
  '805C000204' => sw9000([0, 0, 0x30, 0x39]),
  '00B201C400' => sw9000(_log(0x09)),
  '00B202C400' => sw9000(_log(0x02)),
  _ => [0x6A, 0x82],
};

List<int> _basic() => List<int>.filled(32, 0)
  ..setRange(16, 20, [0x67, 0x45, 0x23, 0xF1])
  ..setRange(20, 24, [0x20, 0x24, 0x01, 0x02])
  ..setRange(24, 28, [0x20, 0x30, 0x12, 0x31]);

List<int> _log(int kind) => walletRecord(
  sequence: 0x17,
  amount: 0x012c,
  kind: kind,
  terminal: '001234567890',
  timestamp: '20261031123456',
);

class _TuLink {
  _TuLink({
    this.serial = '03104870400000000001',
    this.rejectTuBalance = false,
    this.failSztSelect = false,
    this.failAt,
  });
  final String serial;
  final bool rejectTuBalance;
  final bool failSztSelect;
  final String? failAt;
  String? selected;
  int sztSelects = 0;
  int cuSelects = 0;
  int tuReads = 0;
  bool failed = false;
  int afterFailure = 0;

  Future<List<int>> call(List<int> command) async {
    final hex = toHex(command);
    if (failed) afterFailure++;
    if (hex == failAt && (failAt != '00B201C400' || selected == 'SZT')) {
      failed = true;
      throw _tagLost;
    }
    if (hex == '00A40000023F0000') {
      selected = null;
      return sw9000([]);
    }
    if (hex.contains('A000000632010105')) {
      selected = 'TU';
      return sw9000([]);
    }
    if (hex.contains('A00000000386980701')) cuSelects++;
    if (hex == '00A40400075041592E535A54') {
      sztSelects++;
      if (failSztSelect) return [0x6A, 0x82];
      selected = 'SZT';
      return sw9000([]);
    }
    if (selected == 'TU') {
      if (hex == '00B0950000') {
        tuReads++;
        return okHex(tuPublicFile(serial, issuer: '0221584012345678'));
      }
      if (hex == '805C000204') {
        return rejectTuBalance ? [0x69, 0x85] : sw9000([0, 0, 1, 0xF4]);
      }
    }
    if (selected == 'SZT') return _respond(command);
    return [0x6A, 0x82];
  }
}
