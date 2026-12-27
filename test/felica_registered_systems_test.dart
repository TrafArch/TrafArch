import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/octopus_archive_capture.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/recovery/capture_read_result.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/application/card_read_coordinator.dart';
import 'package:transit_card_analyzer/features/scan/application/parser_diagnostic_capture.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/storage/log_exporter.dart';
import 'package:transit_card_analyzer/protocols/felica/felica.dart';

import 'support/test_database.dart';

List<int> _packet(List<int> payload) => [payload.length + 1, ...payload];

List<int> _blocks(List<int> cmd, List<int> idm, List<int> blockZero) => [
  7, ...idm, 0, 0, cmd[13],
  for (var i = 0; i < cmd[13]; i++)
    ...(cmd[15 + i * 2] == 0 ? blockZero : List.filled(16, 0)),
];

Future<ScanPresentation> _readF(
  Future<List<int>> Function(List<int>) exchange, {
  String? system,
}) async {
  final outcome = await const CardReadCoordinator().read(
    NfcScanResult(
      uid: '0102030405060708',
      isoDepConnected: false,
      felicaConnected: true,
      technologies: const ['NfcF'],
      nfcFSystemCode: system,
      timestamp: DateTime.utc(2026, 12, 27),
    ),
    apdu: (_) => fail('不应访问其他接口'),
    felica: exchange,
    onStage: (_) {},
    onProgress: (_) {},
  );
  return ScanPresentation(outcome, KnowledgeBase.empty());
}

void main() {
  for (final (system, product) in [(0x0003, 'suica'), (0x8008, 'octopus')]) {
    test('$product 逐应用读取保留全 FF IDm 和钱包原文，拒绝用全 FF 合档', () async {
      final repository = CardRepository(testDatabase());
      final archive = ArchiveController(
        repository,
        const MethodChannelLogExporter(),
        (_) {},
      );
      addTearDown(archive.dispose);
      final date = DateTime.utc(2026, 12, 27);
      final systemBytes = [system >> 8, system & 255];
      for (final hex in ['FF' * 8, '01FFFFFFFFFFFFFF', '00FF00FF00FF00FF']) {
        final idm = FelicaHex.hexToBytes(hex);
        final block = system == 3
            ? FelicaHex.hexToBytes('12070000351600000000F40100000100')
            : [0, 0, 1, 0x5E, ...List.filled(12, 0)];
        final view = await _readF(
          (cmd) async => _packet(switch (cmd[1]) {
            0 => [1, ...idm, ...List.filled(8, 0), if (cmd[4] == 1) ...systemBytes],
            12 => [13, ...idm, 1, ...systemBytes],
            2 => [3, ...idm, 1, 0, 0],
            6 => _blocks(cmd, idm, block),
            _ => fail('非预期命令 $cmd'),
          }),
          system: FelicaHex.bytesToHex(systemBytes),
        );
        final card = view.felicaResult!;
        expect(card.idm, hex);
        expect(card.rawBlocks.first.bytes, block);
        expect(card.frames.first.response!.sublist(2, 10), idm);
        if (system == 3) {
          expect(card.wallets.single.balanceMinorUnits, 500);
        } else {
          expect(card.wallets.single.octopusPurseValue!.raw, 350);
        }
        archive.clearSession();
        archive.stage(view, hex, date, const []);
        if (hex == 'FF' * 8) {
          expect(archive.fingerprint, isNull);
          expect(archive.pending, isNull);
        } else {
          expect(archive.fingerprint, 'felica:$product:idm:$hex');
          expect(await archive.accept(hex), isTrue);
        }
      }
      expect(await repository.getAllCards(), hasLength(2));
    });
  }

  test('通配发现仅列出 8008 也须重新确认系统并使用该系统的 IDm', () async {
    const wildcard = [1, 2, 3, 4, 5, 6, 7, 8];
    const selected = [1, 1, 3, 4, 5, 6, 7, 8];
    final block = [0, 0, 1, 0x5E, ...List.filled(12, 0)];
    for (final confirmed in [true, false]) {
      final commands = <List<int>>[];
      final view = await _readF((cmd) async {
        commands.add(cmd);
        return _packet(switch (cmd[1]) {
          0 when cmd[2] == 0xFF => [1, ...wildcard, ...List.filled(8, 0)],
          12 => [13, ...wildcard, 1, 0x80, 8],
          0 => [
            1, ...selected, 4, 0x3B, ...List.filled(6, 0),
            if (confirmed) ...[0x80, 8] else ...[0, 3],
          ],
          6 => [7, ...cmd.sublist(2, 10), 0, 0, 1, ...block],
          _ => fail('非预期命令 $cmd'),
        });
      });
      expect(commands[2], [6, 0, 0x80, 8, 1, 0]);
      expect(view.applications.single.probed, isTrue);
      expect(view.applications.single.readSucceeded, confirmed);
      if (confirmed) {
        expect(commands.last.sublist(2, 10), selected);
        expect(view.octopusBalance?.idmHex, FelicaHex.bytesToHex(selected));
        expect(view.octopusBalance?.balanceMinor, 0);
      } else {
        expect(commands, hasLength(3));
        expect(view.octopusSystem, isNull);
        expect(view.applications.single.readError, isNotNull);
      }
    }
  });

  test('八达通 0117 整块填充保留原文且不记录余额，计数非空的零金额仍可读', () async {
    const idm = [1, 1, 3, 4, 5, 6, 7, 8];
    for (final fill in [0xFF, 0, null]) {
      final block = fill == null
          ? [...List.filled(15, 0), 1]
          : List.filled(16, fill);
      final view = await _readF(
        (cmd) async => _packet(switch (cmd[1]) {
          0 => [1, ...idm, 4, 0x3B, ...List.filled(6, 0), 0x80, 8],
          12 => [13, ...idm, 1, 0x80, 8],
          6 => [7, ...idm, 0, 0, 1, ...block],
          _ => fail('非预期命令 $cmd'),
        }),
        system: '8008',
      );
      final raw = view.octopusSystem!.rawBlocks.single;
      expect(raw.bytes, block);
      expect(view.octopusBalance?.balanceMinor, fill == null ? -3500 : null);
      expect(raw.isSuccess, fill == null);
      expect(view.applications.single.readSucceeded, fill == null);
      final pending = captureOctopusArchive(
        view, 'read', DateTime.utc(2026, 12, 27), const [], const [],
      )!;
      final saved = CardSessionSnapshot.decode(pending.sessionDataJson!)!;
      expect(saved.context.observedFields['balanceFen'], fill == null);
      expect(saved.extensions.containsKey('octopusPurse'), fill == null);
    }
  });

  test('未选择 8008 时不把 Amusement IC 拒读或 Suica 离场记成八达通失败', () async {
    const idm = [1, 2, 3, 4, 5, 6, 7, 8];
    final identity = [...idm, 0, 0x78, ...List.filled(6, 0)];
    final lite = await _readF(
      (cmd) async => _packet(switch (cmd[1]) {
        0 => [1, ...idm, ...List.filled(8, 0)],
        6 when cmd.last == 0x82 => [7, ...idm, 0, 0, 1, ...identity],
        6 => [7, ...idm, 1, 0xA1],
        _ => fail('非预期命令 $cmd'),
      }),
      system: '88B4',
    );
    expect(lite.felicaResult!.amusementIc?.issuer, 'Aime');
    expect(lite.felicaResult!.state, FelicaReadState.accessDenied);
    final multi = await _readF((cmd) async => _packet(switch (cmd[1]) {
      0 => [1, ...idm, ...List.filled(8, 0)],
      12 => [13, ...idm, 2, 0, 3, 0x80, 8],
      2 => throw const TransportFailure(
        kind: TransportFailureKind.tagLost,
        message: 'removed',
      ),
      _ => fail('非预期命令 $cmd'),
    }));
    expect(multi.felicaResult!.systemResults.keys, [3]);
    expect(multi.felicaResult!.state, FelicaReadState.tagLost);
    for (final view in [lite, multi]) {
      final octopus = view.applications.singleWhere((a) => a.appId == 'octopus');
      expect(octopus.probed, isFalse);
      expect(octopus.readError, isNull);
    }
  });

  test(
    'listed public systems select their own IDm and retain independent data',
    () async {
      var current = 0;
      final polls = <int>[];
      final result = await FelicaReader((cmd) async {
        if (cmd[1] == 0) {
          current = (cmd[2] << 8) | cmd[3];
          polls.add(current);
          if (current == 0x8008) expect(cmd, [6, 0, 0x80, 8, 1, 0]);
          return _packet([
            1,
            ...List.filled(8, current & 255),
            ...List.filled(8, 0),
            if (current == 0x8008) ...[0x80, 8],
          ]);
        }
        final idm = List.filled(8, current & 255);
        expect(cmd.sublist(2, 10), idm);
        if (cmd[1] == 0x0C) {
          return _packet([
            0x0D,
            ...idm,
            5,
            0x88,
            0xB4,
            0x12,
            0x34,
            0x80,
            8,
            0,
            3,
            0,
            3,
          ]);
        }
        if (cmd[1] == 2) return _packet([3, ...idm, 1, 0, 0]);
        if (current == 3) return _packet([7, ...idm, 0xA1, 0xB2]);
        if (current == 0x8008) {
          expect(cmd.sublist(10), [1, 0x17, 1, 1, 0x80, 0]);
          return _packet([
            7,
            ...idm,
            0,
            0,
            1,
            0,
            0,
            3,
            0x52,
            ...List.filled(12, 0),
          ]);
        }
        if (current == 0x88B4) {
          return _packet([7, ...idm, 0, 0, 1, ...List.filled(16, 0)]);
        }
        fail('Unexpected command $cmd on system $current');
      }).read();
      expect(polls, [0xFFFF, 3, 0x8008, 0x88B4]);
      expect(result.cardProductType, FelicaCardType.suica);
      expect(result.systemResults.keys, [3, 0x8008, 0x88B4]);
      expect(result.systemResults[0x8008]!.idm, '0808080808080808');
      final wallet = result.systemResults[0x8008]!.wallets.single;
      expect(wallet.balanceMinorUnits, isNull);
      final purse = wallet.octopusPurseValue!;
      expect(purse.raw, 850);
      expect(purse.includingReserveMinor, 8500);
      expect(purse.reserveMinor, isNull);
      expect(result.wallets.single.currency, 'JPY');
      expect(result.systemResults[0x88B4]!.idm, 'B4B4B4B4B4B4B4B4');
      expect(result.systemResults[0x88B4]!.rawBlocks, hasLength(1));
      expect(result.systemResults[0x88B4]!.frames.map((f) => f.command[1]), [
        0,
        6,
      ]);
      final captured = jsonDecode(
        jsonEncode(captureReadResult(FelicaReadOutcome(result))),
      ) as Map;
      expect(captured['systemResults']['8008']['idm'], '0808080808080808');
      expect(captured['systemResults']['88B4']['rawBlocks'], hasLength(1));
      expect(
        captureParserRecords(FelicaReadOutcome(result))
            .where((r) => (r['fields'] as Map)['systemCode'] == 0x8008),
        isNotEmpty,
      );
    },
  );

  test('逐系统探测在八达通钱包保留原始值的高位', () async {
    const idm = [1, 2, 3, 4, 5, 6, 7, 8];
    final result = await FelicaReader((cmd) async {
      switch (cmd[1]) {
        case 0x00:
          return _packet([
            1,
            ...idm,
            ...List.filled(8, 0),
            if (cmd[4] == 1) ...[0x80, 8],
          ]);
        case 0x0C:
          return _packet([0x0D, ...idm, 2, 0x80, 8, 0x12, 0x34]);
        case 0x06:
          final block = [0, 1, 1, 0xD0, ...List.filled(12, 0)];
          return _packet([7, ...idm, 0, 0, 1, ...block]);
        default:
          fail('Unexpected command $cmd');
      }
    }).read();
    final wallet = result.systemResults[0x8008]!.wallets.single;
    expect(wallet.balanceMinorUnits, isNull);
    expect(wallet.octopusPurseValue!.raw, 66000);
  });

  test('8008 定向确认返回其他系统时保留先读钱包并终止后续系统探测', () async {
    const idm = [1, 2, 3, 4, 5, 6, 7, 8];
    final block = FelicaHex.hexToBytes('12070000351600000000F40100000100');
    final polls = <int>[];
    final view = await _readF((cmd) async {
      if (cmd[1] == 0) polls.add((cmd[2] << 8) | cmd[3]);
      return _packet(switch (cmd[1]) {
        0 => [1, ...idm, ...List.filled(8, 0), if (cmd[4] == 1) ...[0, 3]],
        12 => [13, ...idm, 3, 0, 3, 0x80, 8, 0x88, 0xB4],
        2 => [3, ...idm, 1, 0, 0],
        6 => _blocks(cmd, idm, block),
        _ => fail('非预期命令 $cmd'),
      });
    });
    final card = view.felicaResult!;
    expect(polls, [0xFFFF, 3, 0x8008]);
    expect(card.systemResults.keys, [3, 0x8008]);
    expect(card.systemResults[0x8008]!.state, FelicaReadState.malformed);
    expect(card.wallets.single.balanceMinorUnits, 500);
    expect(card.frames.last.response!.sublist(18), [0, 3]);
  });

  test('多系统同内容重读只更新采集时钟，其他钱包或交易时刻变化仍可区分', () async {
    final repository = CardRepository(testDatabase());
    final archive = ArchiveController(
      repository,
      const MethodChannelLogExporter(),
      (_) {},
    );
    addTearDown(archive.dispose);
    final date = DateTime.utc(2026, 12, 27);
    final block = FelicaHex.hexToBytes('12070000351600000000F40100000100');
    Future<void> save(int minute, int counter) async {
      var system = 0;
      final view = await _readF((cmd) async {
        if (cmd[1] == 0) system = (cmd[2] << 8) | cmd[3];
        final idm = [1, ...List.filled(7, system & 255)];
        return _packet(switch (cmd[1]) {
          0 => [1, ...idm, ...List.filled(8, 0), if (cmd[4] == 1) ...[0x80, 8]],
          12 => [13, ...idm, 2, 0, 3, 0x80, 8],
          2 => [3, ...idm, 1, 0, 0],
          6 when system == 0x8008 => [
            7, ...idm, 0, 0, 1, 0, 0, 1, 0x5E, ...List.filled(11, 0), counter,
          ],
          6 => _blocks(cmd, idm, block),
          _ => fail('非预期命令 $cmd'),
        });
      });
      archive.clearSession();
      final at = date.add(Duration(minutes: minute));
      archive.stage(view, 'read-$minute', at, const []);
      expect(await archive.accept('read-$minute'), isTrue);
    }

    await save(1, 1);
    final original = (await repository.exportDocuments()).single.batches.single;
    await save(2, 1);
    final saved = (await repository.exportDocuments()).single;
    final reread = saved.batches;
    expect(reread.length, 1);
    expect(reread.single.id, original.id);
    expect(reread.single.readAt, original.readAt);
    expect(reread.single.payloadJson, contains('read-2'));
    final data = jsonDecode(reread.single.payloadJson) as Map;
    final systems = data['felicaSystems'] as Map;
    final suica = systems['0003'] as Map;
    final transaction = (suica['transactions'] as List).single as Map;
    String? identity() => CardSessionSnapshot.contentIdentity(jsonEncode(data));
    final stable = identity();
    const otherTime = '2026-12-26T00:00:00.000';
    suica['scannedAt'] = '2026-02-30T00:00:00.000';
    final invalid = saved.copyWith(
      batches: [reread.single.copyWith(payloadJson: jsonEncode(data))],
    );
    await expectLater(
      repository.previewImportDocuments([invalid]),
      throwsFormatException,
    );
    await expectLater(
      repository.importDocuments([invalid]),
      throwsFormatException,
    );
    expect(
      (await repository.exportDocuments()).single.encode(),
      saved.encode(),
    );
    suica['scannedAt'] = otherTime;
    expect(identity(), stable);
    transaction['time'] = otherTime;
    expect(identity(), isNot(stable));
    systems['1234'] = {...suica, 'systemCodes': [0x1234]};
    final unknown = identity();
    systems['1234']['scannedAt'] = date.toIso8601String();
    expect(identity(), isNot(unknown));
    await save(3, 2);
    expect((await repository.exportDocuments()).single.batches, hasLength(2));
  });

  test('later terminal failure retains earlier system data and skips remaining systems', () async {
    var selected = 0;
    final polls = <int>[];
    final result = await FelicaReader((cmd) async {
      if (cmd[1] == 0) {
        selected = (cmd[2] << 8) | cmd[3];
        polls.add(selected);
        if (selected == 0x8008) {
          throw const TransportFailure(
            kind: TransportFailureKind.tagLost,
            message: 'removed',
          );
        }
        return _packet([1, ...List.filled(8, 1), ...List.filled(8, 0)]);
      }
      if (cmd[1] == 0x0C) {
        return _packet([
          0x0D,
          ...List.filled(8, 1),
          3,
          0,
          3,
          0x80,
          8,
          0x88,
          0xB4,
        ]);
      }
      if (cmd[1] == 2) return _packet([3, ...List.filled(8, 1), 1, 0, 0]);
      return _packet([7, ...List.filled(8, 1), 0xA1, 0]);
    }).read();
    expect(polls, [0xFFFF, 3, 0x8008]);
    expect(result.systemResults[3]!.wallets, isNotEmpty);
    expect(result.systemResults[0x8008]!.idm, isNull);
    expect(result.systemResults[0x8008]!.state, FelicaReadState.tagLost);
    expect(result.systemResults.containsKey(0x88B4), isFalse);
  });
}
