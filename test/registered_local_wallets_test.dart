import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/card_identification_service.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/scan/application/registered_local_wallets.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tft_balances.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_hex.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/protocols/transport/transport_failure.dart';
import 'package:transit_card_analyzer/shared/presentation/application_evidence_panel.dart';

import 'support/local_wallet_recovery.dart';

const suxin = '00A404000B535558494E2E4444463031';
const suzhouPinVerify = '0020000003123456';
const cika = '00A4040008535A504B5F5A5959';
const tft = '00A404000DD156000015B9ABB9B2D3A6D3C3';
const mf = '00A40000023F00';
const folder1002 = '00A40000021002';
const missing = [0x6A, 0x82];
const ok = [0x90, 0];
const common = '0123456789ABCDEF00009876543210112233445520200101202911300000';
const sale = '0001000000000001230911223344556620261124173859';

LocalCardReader _wallet(
  String aid,
  List<int> Function(String command, List<int> bytes) respond, {
  List<int>? fci,
  bool retainMf = false,
}) {
  var selected = false;
  return LocalCardReader((bytes) async {
    final cmd = LocalHex.bytesToHex(bytes);
    if (bytes[1] == 0xA4) {
      if (selected && retainMf && cmd == mf) return ok;
      selected = cmd == aid;
      if (!selected) return missing;
      return fci == null ? ok : [...fci, ...ok];
    }
    return selected ? respond(cmd, bytes) : missing;
  });
}

Future<List<ApplicationEvidence>> _registered(
  List<int> Function(String cmd) respond, {
  List<String>? commands,
}) => readRegisteredLocalWallets((bytes) async {
  final cmd = LocalHex.bytesToHex(bytes);
  commands?.add(cmd);
  return respond(cmd);
});

List<int> _stats(List<int> clock, {int count = 40}) => List<int>.filled(50, 0)
  ..setRange(8, 12, clock)
  ..[38] = count;

List<int> _file(String hex) => [...LocalHex.hexToBytes(hex), ...ok];

void main() {
  for (final aid in [suxin, tft]) {
    test('$aid 恢复地方钱包按原始应用号核对，不把展示号当作存档指纹', () async {
      final scan = await _wallet(
        aid,
        (cmd, _) => switch (cmd) {
          suzhouPinVerify => ok,
          '00B095001E' => _file(common),
          '805C000104' || '805C000204' => [0, 0, 0, 56, ...ok],
          _ => missing,
        },
      ).scan();
      expectLocalWalletRecovery(
        scan,
        fingerprint: 'local_card::98765432101122334455',
        display: aid == suxin ? '0123456789ABCDEF' : null,
      );
    });
  }

  for (final aid in [suxin, tft]) {
    test('$aid 空白应用号不能合档，独立展示号、余额和原始数据仍保留', () async {
      final service = CardIdentificationService(KnowledgeBase.empty());
      for (final serial in ['FF' * 10, '00' * 10, '00FF' * 5]) {
        final valid = serial == '00FF' * 5;
        final display = valid ? 'FF' * 8 : '0123456789ABCDEF';
        final body = LocalHex.hexToBytes(
          '${display}0000${serial}20200101202911300000',
        );
        final result = (await _wallet(
          aid,
          (cmd, _) => switch (cmd) {
            suzhouPinVerify => ok,
            '00B095001E' => [...body, ...ok],
            '805C000104' || '805C000204' => [0, 0, 0, 56, ...ok],
            '00B201C417' => _file(sale),
            _ => missing,
          },
        ).read())!;
        final app = result.applications.singleWhere((a) => a.confirmed);
        final restored = ApplicationEvidence.tryParse(app.toJson())!;
        final info = (restored.payload as ReadResult).info;
        expect(info.rawInfo, body);
        expect(info.observedBalance, 56);
        expect(restored.trips.single.balanceDelta, -291);
        final identity = service.identify(result.parsedCard);
        if (valid) {
          expect(identity?.fingerprint, 'local_card::$serial');
          expect(identity?.cardNumber, serial);
          expect(restored.cardNumber, serial);
        } else {
          expect(identity, isNull);
          expect(info.cardNumber, isEmpty);
          expect(restored.cardNumber, aid == suxin ? display : null);
        }
      }
    });
  }

  for (final aid in [suxin, cika, tft]) {
    test('$aid 单槽短读保留原文并继续读取后续有效流水', () async {
      final rows = <int>[];
      final short = [...LocalHex.hexToBytes(sale).take(22), ...ok];
      final scan = await _wallet(aid, (cmd, bytes) {
        if (bytes[1] == 0xB2 && bytes[3] == 0xC4) {
          rows.add(bytes[2]);
          return switch (bytes[2]) {
            1 => short,
            2 => _file(sale),
            3 => ok,
            _ => fail('空响应后不再尝试下一槽'),
          };
        }
        return switch (cmd) {
          suzhouPinVerify => ok,
          '00B086001A' => [...(List.filled(26, 0)..[6] = 2), ...ok],
          '00B095001E' => _file(common),
          '805C000104' || '805C000204' => [0, 0, 0, 1, ...ok],
          _ => missing,
        };
      }, retainMf: aid == cika).scan();
      final app = scan.applications.singleWhere((app) => app.confirmed);
      expect(rows, [1, 2, 3]);
      expect(app.state, ApplicationProbeState.partial);
      expect(app.notes.first, contains('0x18 #1 · 长度 22，预期 23'));
      expect(
        app.records.singleWhere((r) => r.label == '0x18 #1').response,
        short,
      );
      final trip = app.trips.single;
      expect(trip.recordNumber, 2);
      expect(trip.rawBody, LocalHex.hexToBytes(sale));
      expect(trip.balanceDelta, aid == cika ? 0 : -291);
      expect(trip.tripDelta, aid == cika ? -291 : null);
    });
  }

  test(
    'SUXIN keeps public fields when balance and transactions return 6982',
    () async {
      final publicInfo = LocalHex.hexToBytes(common);
      final stats = _stats([0x6A, 0xEF, 0x48, 0x72]);
      const denied = [0x69, 0x82];
      final fci = [
        0x6F,
        0x30,
        0x84,
        11,
        ...'SUXIN.DDF01'.codeUnits,
        0xA5,
        0x21,
        0x9F,
        0x0C,
        30,
        ...publicInfo,
      ];
      final commands = <String>[];
      final scan = await _wallet(suxin, (cmd, _) {
        if (cmd == suzhouPinVerify) return ok;
        commands.add(cmd);
        return switch (cmd) {
          '00B095001E' => [...publicInfo, ...ok],
          '805C000104' || '00B201C417' => denied,
          '00B201CC32' => [...stats, ...ok],
          _ => fail('Unexpected command in SUXIN: $cmd'),
        };
      }, fci: fci).scan();
      expect(commands, [
        '00B095001E',
        '805C000104',
        '00B201CC32',
        '00B201C417',
      ]);
      final wallet = scan.applications.singleWhere((app) => app.confirmed);
      expect(wallet.appId, 'suzhou_suxin');
      expect(wallet.state, ApplicationProbeState.partial);
      expect(wallet.balanceFen, isNull);
      expect(wallet.trips, isEmpty);
      expect(wallet.records.where((r) => r.hasError).map((r) => r.response), [
        denied,
        denied,
      ]);
      expect(wallet.records.singleWhere((r) => r.label == '0x19 #1').response, [
        ...stats,
        ...ok,
      ]);
      final result = scan.result!.readResult;
      expect(result.info.issueDate, DateTime(2020, 1, 1));
      expect(result.info.expiryDate, DateTime(2029, 11, 30));
      expect(
        result.extras.slots['suxin.discountTime'],
        '2026-11-23T20:33:50+08:00',
      );
      expect(result.extras.slots['suxin.statsCount'], 40);
      expect(wallet.notes, [
        contains('钱包余额 · 6982 安全状态不满足'),
        contains('0x18 #1 · 6982 安全状态不满足'),
      ]);
    },
  );

  test(
    'SUXIN preserves a successful purse read and dated statistics',
    () async {
      final stats = _stats([0x6A, 0xC2, 0x00, 0x00], count: 0);
      final apps = await _registered(
        (cmd) => switch (cmd) {
          suxin => ok,
          suzhouPinVerify => ok,
          '00B095001E' => _file(common),
          '805C000104' => [0, 0, 0x07, 0xD0, ...ok],
          '00B201CC32' => [...stats, ...ok],
          '00B201C417' => _file(sale),
          _ => missing,
        },
      );
      final wallet = apps.first;
      expect(wallet.state, ApplicationProbeState.readSucceeded);
      expect(wallet.balanceFen, 2000);
      expect(wallet.trips.single.balanceDelta, -291);
      final slots = (wallet.payload as ReadResult).extras.slots;
      expect(slots['suxin.discountTime'], '2026-11-01T00:00:00+08:00');
      expect(slots['suxin.statsCount'], 0);
    },
  );

  test('SUXIN rejected PIN stops before protected reads', () async {
    final sent = <String>[];
    final apps = await _registered((cmd) {
      return switch (cmd) {
        suxin => ok,
        suzhouPinVerify => [0x63, 0xC2],
        _ => missing,
      };
    }, commands: sent);
    final wallet = apps.first;
    expect(wallet.confirmed, isFalse);
    expect(wallet.state, ApplicationProbeState.selectRejected);
    expect(wallet.transportFailure?.kind, TransportFailureKind.rejectedStatus);
    expect(sent.take(2), [suxin, suzhouPinVerify]);
    expect(sent, isNot(contains('00B095001E')));
  });

  test(
    'SUXIN keeps undated and malformed discount records as raw observations',
    () async {
      for (final clock in [
        [0, 0, 0, 0],
        [0x68, 0xBC, 0, 0], // 2026-02-30
        [0x6A, 0xEF, 0x88, 0x72], // hour 24
        [0x6A, 0xEF, 0x4F, 0x32], // minute 60
        [0x6A, 0xEF, 0x48, 0x7C], // second 60
        [0x20, 0x26, 0x11, 0x01], // valid BCD date, invalid packed month
      ]) {
        final stats = _stats(clock);
        final apps = await _registered(
          (cmd) => switch (cmd) {
            suxin => ok,
            suzhouPinVerify => ok,
            '00B201CC32' => [...stats, ...ok],
            _ => missing,
          },
        );
        final wallet = apps.first.payload as ReadResult;
        expect(wallet.extras.slots, isEmpty, reason: 'clock $clock');
        expect(
          wallet.records.singleWhere((r) => r.label == '0x19 #1').response,
          [...stats, ...ok],
        );
      }
    },
  );

  test('two Suzhou applications keep independent identities, expiry, balances and access failures', () async {
    var directory = '';
    final apps = await _registered((cmd) {
      if (cmd == suzhouPinVerify) return ok;
      if ([suxin, cika, mf].contains(cmd)) {
        directory = cmd;
        return ok;
      }
      return switch ((directory, cmd)) {
        (suxin, '00B095001E') => _file(common),
        (suxin, '805C000104') => [0x69, 0x82],
        (suxin, '00B201C417') => _file(sale),
        (mf, '00B086001A') => [
          ...(List.filled(26, 0)
            ..[6] = 2
            ..[9] = 0x50),
          ...ok,
        ],
        (cika, '805C000204') => [0, 0, 0, 0, ...ok],
        _ => missing,
      };
    });
    expect(apps.map((a) => a.appId), ['suzhou_suxin', 'suzhou_cika', 'tft']);
    final wallet = apps[0];
    final info = (wallet.payload as ReadResult).info;
    expect(info.cardNumber, '98765432101122334455');
    expect(info.displayCardNumber, '0123456789ABCDEF');
    expect(wallet.cardNumber, info.displayCardNumber);
    expect(info.expiryDate, DateTime(2029, 11, 30));
    expect(wallet.balanceFen, isNull);
    expect(wallet.state, ApplicationProbeState.partial);
    expect(wallet.transportFailure?.kind, TransportFailureKind.rejectedStatus);
    expect(wallet.trips.single.balanceDelta, -291);
    final counts = (apps[1].payload as ReadResult).info;
    expect(apps[1].state, ApplicationProbeState.readSucceeded);
    expect(counts.observedRemainingTrips, 0);
    expect(
      counts.expiryDate,
      DateTime.utc(1970).add(const Duration(days: 0x5000)),
    );
    expect(apps[1].balanceFen, isNull);
    expect(apps[1].cardNumber, isNull);
    expect(apps[2].state, ApplicationProbeState.selectRejected);
  });

  Future<List<ApplicationEvidence>> readTftPass() async {
    var directory = '';
    final scan = await LocalCardReader((bytes) async {
      final cmd = LocalHex.bytesToHex(bytes);
      if (bytes[1] == 0xA4) {
        directory = cmd;
        return cmd == tft || cmd == folder1002 ? ok : missing;
      }
      if (directory == tft && cmd == '805C000204') return [0, 0, 0, 9, ...ok];
      if (directory == folder1002 && cmd == '00B09A0030') {
        final table = List.filled(48, 0)
          ..setRange(0, 4, [0x19, 0x70, 0, 0])
          ..setRange(44, 48, [0x20, 0x99, 0, 7]);
        return [...table, ...ok];
      }
      return missing;
    }).scan();
    return scan.applications;
  }

  test('天府通恢复损坏的月份或余次时，专家页和卡面只采用有效表项', () async {
    final apps = await readTftPass();
    final captured = apps.singleWhere((a) => a.appId == 'tft').toJson();
    final slots = captured['payload']['observations'] as Map;
    final counts = slots['tft.monthlyCounts'] as Map<String, Object?>;
    counts.addAll({
      '1969-12': 6,
      '2026-10': 65535,
      '2026-11': -1,
      '2026-12': 65536,
      '2026-13': 1,
      '2100-01': 8,
    });
    final original = Map.of(counts);
    final restored = ApplicationEvidence.tryParse(captured)!;
    final wallet = TftBalances.fromApplications([
      restored,
    ], DateTime.utc(2026, 11))!;
    expect(wallet.remainingTrips, isNull);
    expect(applicationObservationText(restored), [
      '余额 9 分',
      '2099-12 次卡剩余 7 次（当月有效）',
      '2026-10 次卡剩余 65535 次（当月有效）',
      '1970-01 次卡剩余 0 次（当月有效）',
    ]);
    final rejected = ApplicationEvidence.tryParse({
      ...captured,
      'confirmed': false,
    })!;
    expect(
      applicationObservationText(rejected).where((s) => s.contains('次卡')),
      isEmpty,
    );
    expect(
      restored.toJson()['payload']['observations']['tft.monthlyCounts'],
      original,
    );
  });

  test('天府通读卡时间换算到成都月份越界时保留钱包，余次未知', () async {
    final apps = await readTftPass();
    final boundary = DateTime.utc(1969, 12, 31, 16);
    expect(TftBalances.fromApplications(apps, boundary)!.remainingTrips, 0);
    final end = DateTime.utc(2099, 12, 31, 16);
    final last = end.subtract(const Duration(microseconds: 1));
    expect(TftBalances.fromApplications(apps, last)!.remainingTrips, 7);
    expect(TftBalances.fromApplications(apps, end)!.remainingTrips, isNull);
    final lastInstant = DateTime.fromMillisecondsSinceEpoch(8640000000000000);
    final balances = TftBalances.fromApplications(apps, lastInstant)!;
    expect(balances.localFen, 9);
    expect(balances.remainingTrips, isNull);
  });

  test('天府通只有按月余次时，空目录或 CU 碎片不遮住次卡读数', () async {
    const appy = '00A40400085041592E4150505900';
    const cu = '00A4040009A0000000038698070100';
    for (final (count, fragment) in [(0, false), (7, true), (null, true)]) {
      var selected = '';
      final scan = await LocalCardReader((bytes) async {
        final cmd = LocalHex.bytesToHex(bytes);
        if (bytes[1] == 0xA4) {
          selected = cmd;
          return {appy, tft, folder1002, if (fragment) cu}.contains(cmd)
              ? ok
              : missing;
        }
        if (selected == folder1002 && cmd == '00B09A0030') {
          final table = List.filled(48, 0);
          if (count != null) table.setRange(0, 4, [0x20, 0x26, 0, count]);
          return [...table, ...ok];
        }
        if (selected == cu && cmd == '00B095001E') return [0x86, 0x98, ...ok];
        return missing;
      }).scan();
      final primary = scan.result!.readResult;
      expect(primary.info.isTFT, count != null);
      expect(primary.info.isCU, count == null);
      expect(primary.info.observedBalance, isNull);
      expect(primary.info.observedRemainingTrips, isNull);
      expect(primary.info.cardNumber, isEmpty);
      expect(
        primary.extras.slots['tft.monthlyCounts'],
        count == null ? null : {'2026-01': count},
      );
      expect(scan.applications.first.confirmed, isTrue);
      expect(scan.applications.last.probed, isTrue);
    }
  });

  test(
    'TFT monthly statistics and the 1002 directory retain their own evidence',
    () async {
      var directory = '';
      final apps = await _registered((cmd) {
        if (cmd == tft || cmd == folder1002) {
          directory = cmd;
          return ok;
        }
        if (directory == tft && cmd == '00B095001E') {
          return _file(common);
        }
        if (directory == tft && cmd == '805C000204') {
          return [0, 0, 0x05, 0xDC, ...ok];
        }
        if (directory == tft && cmd == '00B202D433') {
          final stats = List.filled(51, 0)
            ..[38] = 0x12
            ..[40] = 0x03
            ..[41] = 0x84
            ..[46] = 0x26
            ..[47] = 0x11;
          return [...stats, ...ok];
        }
        if (directory == folder1002 && cmd == '00B09A0030') {
          final table = List.filled(48, 0)
            ..setRange(0, 4, [0x19, 0, 0, 1])
            ..setRange(4, 8, [0x20, 0x26, 1, 0x23]);
          return [...table, ...ok];
        }
        if ((directory == tft || directory == folder1002) &&
            cmd == '00B201C417') {
          return _file(sale);
        }
        return missing;
      });
      final wallet = apps.last;
      expect(wallet.state, ApplicationProbeState.readSucceeded);
      expect(wallet.balanceFen, 1500);
      final payload = wallet.payload as ReadResult;
      expect(payload.extras.slots['tft.statsMonth'], 202611);
      expect(payload.extras.slots['tft.statsCount'], 18);
      expect(payload.extras.slots['tft.statsAmountFen'], 900);
      expect(payload.extras.slots['tft.monthlyCounts'], {'2026-02': 291});
      expect(wallet.trips.map((t) => t.directory), ['TFT', '1002']);
      expect(wallet.trips.map((t) => t.balanceDelta), [-291, 0]);
      expect(wallet.trips.map((t) => t.tripDelta), [null, -291]);
      expect(wallet.recordCount, 2);
      expect(
        payload.records
            .where((r) => r.commandHex == '00B2018417')
            .map((r) => r.directory),
        ['TFT'],
      );
      expect(
        payload.records
            .where((r) => r.commandHex == '00B2014C17')
            .map((r) => r.directory),
        ['TFT', '1002'],
      );
    },
  );

  test(
    'CIKA failed MF selection never reads 0x06 in the old directory',
    () async {
      final sent = <String>[];
      final apps = await _registered(
        (cmd) => cmd == cika ? ok : missing,
        commands: sent,
      );
      expect(apps[1].confirmed, isTrue);
      expect(apps[1].state, ApplicationProbeState.partial);
      expect(
        (apps[1].payload as ReadResult).info.observedRemainingTrips,
        isNull,
      );
      expect(sent, isNot(contains('00B086001A')));
      expect(sent, isNot(contains('805C000204')));
    },
  );

  test(
    'tag loss stops all later APDUs and preserves successfully read fields',
    () async {
      final sent = <String>[];
      final apps = await _registered((cmd) {
        if (cmd == suxin) return ok;
        if (cmd == suzhouPinVerify) return ok;
        if (cmd == '00B095001E') return _file(common);
        throw const TransportFailure(
          kind: TransportFailureKind.tagLost,
          message: 'removed',
        );
      }, commands: sent);
      expect(apps.single.state, ApplicationProbeState.partial);
      expect(apps.single.cardNumber, '0123456789ABCDEF');
      expect(apps.single.transportFailure?.kind, TransportFailureKind.tagLost);
      expect(apps.single.records.last.hasError, isTrue);
      expect(sent, isNot(contains(cika)));
    },
  );

  test(
    'truncated SELECT frame is a transport failure distinct from refusal',
    () async {
      final apps = await readRegisteredLocalWallets((_) async => [0x90]);
      expect(apps.single.state, ApplicationProbeState.failed);
      expect(apps.single.confirmed, isFalse);
      expect(
        apps.single.transportFailure?.kind,
        TransportFailureKind.malformedFrame,
      );
    },
  );

  test(
    'missing optional TFT folder keeps purse success and raw rejection',
    () async {
      final apps = await _registered(
        (cmd) => switch (cmd) {
          tft => ok,
          '00B095001E' => _file(common),
          '805C000204' => [0xFF, 0xFF, 0xFF, 0x88, ...ok],
          _ => missing,
        },
      );
      final wallet = apps.last;
      expect(wallet.state, ApplicationProbeState.readSucceeded);
      expect(wallet.balanceFen, -120);
      expect(wallet.records.last.commandHex, folder1002);
      expect(wallet.records.last.response, missing);
    },
  );
}
