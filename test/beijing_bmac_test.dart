import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/features/archive/application/card_identification_service.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';
import 'package:transit_card_analyzer/features/home/presentation/result_labels.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/local/cards/beijing_bmac.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transport/transport_failure.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_hex.dart';

import 'support/archive_field_round_trip.dart';
import 'support/hex_fixture.dart';
import 'support/local_wallet_fixture.dart';
import 'support/local_wallet_history.dart';
import 'support/local_wallet_recovery.dart';

LocalCardReader _legacyReader(
  _Link link, {
  List<int>? expiry,
  String clock = '20261021123020',
  (int, int)? Function(List<int> command)? rowFor,
}) => LocalCardReader((cmd) async {
  final response = await link.call(cmd);
  if (LocalHex.bytesToHex(cmd) == '00B084003C') {
    response.setRange(0, 10, [0x10, 0, 0, 0, 0, 0, 0x12, 0x34, 0x56, 0x78]);
    if (expiry != null) response.setRange(28, 32, expiry);
  }
  final row = rowFor?.call(cmd);
  if (row == null) return response;
  return sw9000(
    walletRecord(
      sequence: row.$1,
      amount: 100,
      kind: row.$2,
      terminal: '100000010203',
      timestamp: clock,
    ),
  );
});

Future<Map<String, dynamic>> _beijing(List<(int, int)> rows) async {
  final scan = await _legacyReader(
    _Link(),
    rowFor: (cmd) => cmd[1] == 0xB2 && cmd[3] == 0xc4 && cmd[2] <= rows.length
        ? rows[cmd[2] - 1]
        : null,
  ).scan();
  return scan.applications.singleApp('df1001').toJson();
}

Future<CardSessionSnapshot> beijingWalletSnapshot(
  List<(int, int)> rows, {
  bool primary = false,
}) async => _capture(await _beijing(rows), primary: primary);

Future<CardSessionSnapshot> beijingNewYearSnapshot() async {
  final scan = await _legacyReader(
    _Link(),
    clock: '20260101001500',
    rowFor: (cmd) => toHex(cmd) == '00B201C417' ? (19, 6) : null,
  ).scan();
  final app = scan.applications.singleApp('df1001').toJson();
  final rows = app['payload']['records'] as List;
  final trip = rows.singleWhere((row) => row['type'] == 2);
  // Emulate the original device at UTC+08, regardless of the test runner.
  trip['timestamp'] = DateTime.utc(2025, 12, 31, 16, 15).millisecondsSinceEpoch;
  return _capture(app);
}

CardSessionSnapshot _capture(
  Map<String, dynamic> app, {
  bool primary = false,
}) => CardSessionSnapshot(
  context: const ArchiveContext(
    systemId: CardParserIds.localCard,
    currencyCode: 'CNY',
    minorUnitDigits: 2,
  ),
  extensions: {
    'applicationEvidence': [app],
    if (primary)
      'localCardTrips': {
        'cardKindLabel': '北京互通卡',
        'records': [
          for (final row in app['payload']['records'] as List)
            if (row['type'] == 2) row,
        ],
      },
  },
);

void main() {
  test('恢复北京一卡通核对本次 BMAC 应用号', () async {
    final scan = await LocalCardReader(_Link().call).scan();
    expectLocalWalletRecovery(
      scan,
      fingerprint: 'beijing_bmac::1234567890123456',
    );
  });

  const motSelect = '00A404001091560000144D4F542E424D4143303031';
  const motRecord = '00B2011C32';
  Future<IsoDepScan> scanMot(List<String> commands, {bool lost = false}) =>
      LocalCardReader((cmd) async {
        final hex = LocalHex.bytesToHex(cmd);
        commands.add(hex);
        if (hex == motSelect) return [0x90, 0];
        if (hex == motRecord) {
          if (lost) throw _lost;
          return [0xAB, 0xCD, 0x90, 0];
        }
        return [0x6A, 0x82];
      }).scan();

  test('MOT.BMAC001 alone retains its raw file without inventing any wallet fields', () async {
    final commands = <String>[];
    final scan = await scanMot(commands);
    final evidence = scan.applications.singleApp('mot_bmac');
    expect(evidence.confirmed, isTrue);
    expect(evidence.observations['SFI 0x03 #1'], 'ABCD');
    expect(evidence.recordCount, 0);
    expect(evidence.cardNumber, isNull);
    expect(evidence.balanceFen, isNull);
    expect(scan.result?.parsedCard.parserName, 'MOT.BMAC001');
    expect(scan.result?.parsedCard.info.balanceFen, isNull);
    expect(
      commands,
      containsAllInOrder([
        '00A40000021001',
        motSelect,
        motRecord,
        '00A404000B535558494E2E4444463031',
      ]),
    );
    expect(commands.where((c) => c == motSelect), hasLength(1));
    expect(commands, isNot(contains('805C000204')));
  });
  test('MOT.BMAC001 tag loss preserves the selected application and stops the next probe', () async {
    final commands = <String>[];
    final scan = await scanMot(commands, lost: true);
    final ev = scan.applications.singleApp('mot_bmac');
    expect(ev.confirmed, isTrue);
    expect(ev.state, ApplicationProbeState.partial);
    expect(ev.transportFailure?.kind, TransportFailureKind.tagLost);
    expect(commands.last, motRecord);
    expect(scan.applications.singleApp('suzhou_suxin').probed, isFalse);
  });

  for (final mfPresent in [false, true]) {
    test(
      'one unclassified DF1001 after MF present=$mfPresent never claims a Beijing balance',
      () async {
        final commands = <String>[];
        final scan = await LocalCardReader((cmd) async {
          final hex = LocalHex.bytesToHex(cmd);
          commands.add(hex);
          if (hex == '00A40000023F00' && mfPresent) return [0x90, 0];
          if (hex == '00A40000021001') return [0x90, 0];
          if (hex == '805C000204') return [0, 0, 0, 23, 0x90, 0];
          return [0x6A, 0x82];
        }).scan();
        expect(commands.where((c) => c == '00A40000021001'), hasLength(1));
        final evidence = scan.applications.singleApp('df1001');
        expect(evidence.state, ApplicationProbeState.confirmed);
        expect(evidence.displayName, 'DF 1001');
        expect(evidence.balanceFen, isNull);
        expect(
          commands.skip(commands.indexOf('00A40000021001') + 1).first,
          startsWith('00A404'),
        );
        expect(scan.result, isNull);
      },
    );
  }

  test('legacy issuer marker keeps the ten-byte number and original overdraft offset', () async {
    final link = _Link()..balance = 0;
    final result = await _legacyReader(link).read();
    final evidence = result!.applications.singleApp('df1001');
    expect(evidence.confirmed, isTrue);
    expect(evidence.cardNumber, '10000000000012345678');
    expect(evidence.balanceFen, -99);
    expect(result.readResult.info.isBeijing, isTrue);
    expect(result.readResult.info.isBmac, isFalse);
    expect(
      link.commands
          .map(LocalHex.bytesToHex)
          .where((hex) => hex == '00A40000021001'),
      hasLength(1),
    );
  });
  test('北京互通钱包保留同秒同额但交易序号不同的流水', () async {
    final result = await _legacyReader(
      _Link(),
      rowFor: (cmd) =>
          const [
            '00B201C417',
            '00B202C417',
            '00B203C417',
          ].contains(LocalHex.bytesToHex(cmd))
          ? (cmd[2] == 1 ? 19 : 18, 6)
          : null,
    ).read();
    expect(result!.readResult.info.isBeijing, isTrue);
    expect(result.readResult.trips.map((row) => row.statusCode), [19, 18]);
  });

  test('北京互通卡主钱包与多应用档案的两笔同秒消费均与字段回导一致', () async {
    final app = await _beijing([(19, 6), (18, 6), (17, 2)]);
    for (final primary in [true, false]) {
      final snapshot = _capture(app, primary: primary);
      final history = localHistory([localBatch('read', snapshot)]);
      final spending = projectGalleryArchiveSpending(history);
      expect(spending.total, 200);
      expect(spending.entries, hasLength(2));
      final imported = await reimportArchiveFields(snapshot.encode());
      expect(projectGalleryArchiveSpending(imported).total, spending.total);
    }
  });

  test('北京互通卡跨年时只采用能核对完整流水的卡内时钟', () async {
    final snapshot = await beijingNewYearSnapshot();
    final history = localHistory([localBatch('read', snapshot)]);
    final fields = history.localCardRecords.single.fields;
    final raw = (fields['rawBody'] as List).cast<int>();
    final saved = DateTime.fromMillisecondsSinceEpoch(fields['timestamp']);
    DateTime restored(Map<String, dynamic> row) =>
        restoreLocalTripRecord(row, profile: .beijing)!.timestamp;
    expect(restored(fields), DateTime.utc(2026, 1, 1, 0, 15));
    expect(fields['timestamp'], saved.millisecondsSinceEpoch);
    for (final changes in [
      {'fileSelector': 0x4c},
      {'posType': 0x09},
      {'statusCode': 20},
      {'balanceDelta': -99},
      {'terminalHex': '100000010204'},
      {'timeZoneOffsetMinutes': 0},
      {
        'capturedTimes': {
          'timestamp': {'civil': '2025-12-31T16:15:00'},
        },
      },
      {'rawBody': raw.sublist(1)},
      {'rawBody': raw.toList()..[5] = 256},
      {'rawBody': raw.toList()..[19] = 0x32},
      {'rawBody': raw.toList()..[22] = 0x15},
    ]) {
      expect(restored({...fields, ...changes}), saved, reason: '$changes');
    }
    expect(restored({...fields, 'utc': true}), saved.toUtc());
    final old = DateTime(2024, 1, 1);
    expect(restored({...fields, 'timestamp': old.millisecondsSinceEpoch}), old);
    expect(restored({...fields, 'timestamp': 0}).millisecondsSinceEpoch, 0);
    expect(restoreLocalTripRecord(fields, profile: .general)!.timestamp, saved);
  });

  test('北京互通卡的复合消费计入支出，充值保留正数', () async {
    final snapshot = _capture(await _beijing([(19, 9), (18, 0x12)]));
    final history = localHistory([localBatch('read', snapshot)]);
    expect(projectGalleryArchiveSpending(history).total, 100);
    final fields = await reimportArchiveFields(snapshot.encode());
    expect(
      fields.importedRecords.map((row) => row['amount']),
      unorderedEquals(['-1.00', '1.00']),
    );
  });

  test('北京互通卡重读换槽后按流水原文保留三笔，字段回导不重复', () async {
    final first = await _beijing([(19, 6), (18, 6)]);
    final second = await _beijing([(20, 6), (19, 6), (18, 6)]);
    for (final primary in [true, false]) {
      final before = _capture(first, primary: primary);
      final after = _capture(second, primary: !primary);
      final history = localHistory([
        localBatch('later', after),
        localBatch('first', before),
      ]);
      expect(projectGalleryArchiveSpending(history).total, 300);
      expect(
        history.localCardRecords.map((r) => r.fields['statusCode']),
        unorderedEquals([18, 19, 20]),
      );
      final fields = await reimportArchiveFields(
        after.encode(),
        previousSnapshots: [before.encode()],
      );
      expect(projectGalleryArchiveSpending(fields).total, 300);
    }
  });

  test('仅有主钱包的旧快照与后来补齐应用号的流水按完整原文核对', () async {
    final first = _capture(await _beijing([(19, 6)]), primary: true);
    final old = CardSessionSnapshot(
      extensions: {'localCardTrips': first.extensions['localCardTrips']},
    );
    final after = _capture(await _beijing([(20, 6), (19, 6)]));
    final history = localHistory([
      localBatch('old', old),
      localBatch('new', after),
    ]);
    expect(projectGalleryArchiveSpending(history).total, 200);
  });

  test('两个北京互通钱包的相同流水不互相抵消', () async {
    final app = await _beijing([(19, 6)]);
    final other = _capture({
      ...app,
      'cardNumber': '10000000000000000002',
      'payload': {
        ...app['payload'] as Map,
        'cardNumber': '10000000000000000002',
      },
    });
    final history = localHistory([
      localBatch('first', _capture(app)),
      localBatch('second', other),
    ]);
    expect(projectGalleryArchiveSpending(history).total, 200);
  });

  test('共享 DF 1001 的目录、BMAC 和未知交易类型不能当成北京互通卡扣款', () async {
    final app = await _beijing([(19, 6)]);
    for (final profiles in [
      <String>[],
      ['bmac'],
      ['bmac', 'beijing'],
    ]) {
      final snapshot = _capture({
        ...app,
        'payload': {...app['payload'] as Map, 'profiles': profiles},
      });
      expect(
        projectGalleryArchiveSpending(
          localHistory([localBatch('read', snapshot)]),
        ).entries,
        isEmpty,
      );
    }
    final unknown = _capture(await _beijing([(19, 0x7f)]));
    expect(
      projectGalleryArchiveSpending(localHistory([localBatch('read', unknown)]))
          .entries,
      isEmpty,
    );
  });

  test('北京互通卡有效期只取卡内日期，非法日保留未知', () async {
    for (final (raw, expected) in [
      ([0x20, 0x29, 0x10, 0x01], DateTime(2029, 10, 1)),
      ([0x20, 0x29, 0x02, 0x31], null),
    ]) {
      final result = await _legacyReader(_Link(), expiry: raw).read();
      expect(result!.readResult.info.expiryDate, expected);
    }
  });

  test('explicit different FID cannot supply a Beijing balance', () async {
    final link = _Link();
    final result = await LocalCardReader((cmd) async {
      final response = await link.call(cmd);
      if (LocalHex.bytesToHex(cmd) == '00A40000021001') {
        return LocalHex.hexToBytes('620483023F009000');
      }
      return response;
    }).scan();
    expect(result.result, isNull);
    final evidence = result.applications.singleApp('df1001');
    expect(evidence.confirmed, isFalse);
    expect(
      link.commands.map(LocalHex.bytesToHex),
      isNot(contains('805C000204')),
    );
  });
  test('BMAC reads documented offsets and keeps ambiguous years raw', () async {
    final link = _Link();
    final info = CardInfo();
    final extras = CardExtras();
    final records = <ApduRecord>[];
    final reader = BeijingBmac(ApduExchange(transceive: link.call));
    expect(await reader.select(info, records, extras), isTrue);
    await reader.read(info, records, extras);
    expect(info.cardNumber, '1234567890123456');
    expect(info.issueDate, DateTime.utc(2020, 1, 2));
    expect(info.expiryDate, DateTime.utc(2030, 12, 31));
    expect(info.observedBalance, 12345);
    expect(info.issuerCode, isEmpty);
    expect(info.isBeijing, isFalse);
    expect(info.copy().isBmac, isTrue);
    expect(extras.slots['bmac.overdraftRaw'], 123);
    expect(extras.slots['bmac.transactionCount'], 0x1234);
    final recharges = extras.slots['bmac.recharges']! as List;
    expect(recharges.length, 3);
    expect(recharges.first, containsPair('balanceBeforeRaw', 100));
    expect(recharges.first, containsPair('balanceAfterRaw', 200));
    expect(recharges.first, containsPair('dateBcd', '241031'));
    expect(recharges.first, containsPair('terminalHex', '300040000570'));
    final bus = extras.slots['bmac.bus']! as Map;
    expect(bus['lineCode'], 0x1234);
    expect(bus['directionRaw'], 0xAB);
    expect(bus['boardingTimeBcd'], '241031123456');
    expect(bus['boardingTimeBcdValid'], isTrue);
    expect(records.where((r) => r.type == 2), isEmpty);
    expect(link.commands.where((c) => c[1] == 0xB2).length, 3);
  });

  Future<(CardInfo, CardExtras)> readWallet(_Link link) async {
    final info = CardInfo();
    final extras = CardExtras();
    final reader = BeijingBmac(ApduExchange(transceive: link.call));
    expect(await reader.select(info, [], extras), isTrue);
    await reader.read(info, [], extras);
    return (info, extras);
  }

  for (final balance in [0, 12345]) {
    test('wallet $balance uses documented overdraft offset', () async {
      final link = _Link()..balance = balance;
      final (info, _) = await readWallet(link);
      expect(info.observedBalance, balance == 0 ? -123 : balance);
    });
  }

  for (final mutation in ['short', 'bcd', 'date', 'order', 'basic', 'df']) {
    test('rejects invalid identity: $mutation', () async {
      final link = _Link()..mutation = mutation;
      final info = CardInfo();
      final reader = BeijingBmac(ApduExchange(transceive: link.call));
      expect(await reader.select(info, [], CardExtras()), isFalse);
      expect(info.isLocalCard, isFalse);
      expect(info.cardNumber, isEmpty);
    });
  }

  test(
    'rejected balance stays unknown and malformed optional data stays raw',
    () async {
      final link = _Link()
        ..rejectBalance = true
        ..badOptional = true;
      final (info, extras) = await readWallet(link);
      expect(info.observedBalance, isNull);
      final entries = extras.slots['bmac.recharges']! as List;
      expect((entries.first as Map)['dateBcdValid'], isFalse);
      expect(
        (extras.slots['bmac.bus']! as Map)['boardingTimeBcdValid'],
        isFalse,
      );
    },
  );

  test(
    'pipeline produces independent BMAC identity and no generic trips',
    () async {
      final link = _Link();
      final result = await LocalCardReader(link.call).read();
      final parsed = result!.parsedCard;
      expect(parsed.parserId, CardParserIds.beijingBmac);
      expect(parsed.info.applicationSerial, '1234567890123456');
      expect(parsed.localCard!.extras.slots['bmac.recharges'], hasLength(3));
      expect(parsed.localCard!.trips, isEmpty);
      final identity = CardIdentificationService(KnowledgeBase.empty())
          .identify(parsed)!;
      expect(identity.identity.cardType, CardTypes.beijingBmac);
      expect(identity.identity.cityName, '北京');
      expect(identity.cardNumber, '1234567890123456');
      expect(identity.fingerprint, 'beijing_bmac::1234567890123456');
      expect(CardParserIds.isTUnionFamily(parsed.parserId), isFalse);
      expect(transitTypeLabel(parsed.parserId), BeijingBmac.moduleName);
      expect(link.commands.first, [
        0,
        0xA4,
        4,
        0,
        8,
        ...'PAY.APPY'.codeUnits,
        0,
      ]);
    },
  );

  test('BMAC 充值首槽短读保留原文，后续两槽仍按原编号读取', () async {
    final link = _Link();
    final scan = await LocalCardReader((command) async {
      if (toHex(command) == '00B2019C17') return sw9000([0x12, 0x34]);
      return link.call(command);
    }).scan();
    final card = scan.result!.parsedCard;
    expect(card.parserId, CardParserIds.beijingBmac);
    expect(card.info.applicationSerial, '1234567890123456');
    expect(card.info.balanceFen, 12345);
    expect(card.localCard!.trips, isEmpty);
    final entries = card.localCard!.extras.slots['bmac.recharges']! as List;
    expect(entries.map((row) => row['recordNumber']), [1, 2, 3]);
    expect(entries.first, {
      'recordNumber': 1,
      'rawHex': '1234',
      'malformed': true,
    });
    for (final row in entries.skip(1)) {
      expect(row['balanceBeforeRaw'], 100);
      expect(row['balanceAfterRaw'], 200);
    }
  });

  for (final end in ['9000', '6A83']) {
    test('BMAC 充值文件第 2 槽结束时停止补读，仍读取公交过程 ($end)', () async {
      final link = _Link();
      final scan = await LocalCardReader((command) async {
        if (toHex(command) == '00B2029C17') return fromHex(end);
        return link.call(command);
      }).scan();
      final slots = scan.result!.parsedCard.localCard!.extras.slots;
      expect(slots['bmac.recharges'], hasLength(1));
      expect(link.commands.map(toHex), isNot(contains('00B2039C17')));
      expect(slots['bmac.bus'], containsPair('lineCode', 0x1234));
    });
  }

  for (final failAt in ['805C000204', '00B2029C17', '00B0940018']) {
    test(
      'confirmed BMAC preserves partial result on loss at $failAt',
      () async {
        final link = _Link()..failAt = failAt;
        final result = await LocalCardReader(link.call).read();
        expect(result!.parsedCard.parserId, CardParserIds.beijingBmac);
        expect(result.parsedCard.info.applicationSerial, '1234567890123456');
        expect(
          result.parsedCard.info.balanceFen,
          failAt == '805C000204' ? isNull : 12345,
        );
        expect(result.readResult.transportFailure, same(_lost));
        expect(result.readResult.readError, isA<ApduTransportException>());
        expect(link.callsAfterFailure, 0);
        if (failAt == '00B2029C17') {
          expect(
            result.readResult.extras.slots['bmac.recharges'],
            hasLength(1),
          );
        }
      },
    );
  }
}

const _lost = TransportFailure(
  kind: TransportFailureKind.tagLost,
  message: 'synthetic BMAC tag loss',
);

class _Link {
  final commands = <List<int>>[];
  String? mutation;
  int balance = 12345;
  bool rejectBalance = false;
  bool badOptional = false;
  String? failAt;
  bool failed = false;
  int callsAfterFailure = 0;

  Future<List<int>> call(List<int> command) async {
    commands.add(List.of(command));
    if (failed) callsAfterFailure++;
    final hex = toHex(command);
    if (hex == failAt) {
      failed = true;
      throw _lost;
    }
    switch (hex) {
      case '00A40000023F00':
        return [0x90, 0];
      case '00A40000021001':
        return mutation == 'df' ? [0x6A, 0x82] : [0x90, 0];
      case '00B084003C':
        final raw = List<int>.filled(60, 0);
        raw.setRange(0, 8, [0x12, 0x34, 0x56, 0x78, 0x90, 0x12, 0x34, 0x56]);
        raw.setRange(24, 32, [0x20, 0x20, 0x01, 0x02, 0x20, 0x30, 0x12, 0x31]);
        if (mutation == 'bcd') raw[0] = 0xFA;
        if (mutation == 'date') raw[30] = 0x13;
        if (mutation == 'order') raw[29] = 0x10;
        return [...(mutation == 'short' ? raw.sublist(0, 32) : raw), 0x90, 0];
      case '00B0850020':
        final raw = List<int>.filled(mutation == 'basic' ? 10 : 32, 0);
        raw.setRange(0, 5, [0, 0, 123, 0x12, 0x34]);
        raw.setRange(6, 9, [0, 0, 99]);
        return [...raw, 0x90, 0];
      case '805C000204':
        return rejectBalance
            ? [0x69, 0x85]
            : [0, 0, balance >> 8, balance & 255, 0x90, 0];
      case '00B0940018':
        final raw = List<int>.filled(24, 0);
        raw.setRange(0, 7, [0x24, 0x10, 0x31, 0x12, 0x34, 0x56, 0xAB]);
        raw.setRange(9, 11, [0x34, 0x12]);
        if (badOptional) raw[3] = 0x25;
        return [...raw, 0x90, 0];
    }
    if (command[1] == 0xB2 && command[3] == 0x9C) {
      final raw = List<int>.filled(23, 0);
      raw.setRange(0, 6, [0, 0, 100, 0, 0, 200]);
      raw.setRange(8, 11, [0x24, 0x10, 0x31]);
      raw.setRange(11, 17, [0x30, 0, 0x40, 0, 0x05, 0x70]);
      if (badOptional) raw[9] = 0x1A;
      return [...raw, 0x90, 0];
    }
    return [0x6A, 0x82];
  }
}
