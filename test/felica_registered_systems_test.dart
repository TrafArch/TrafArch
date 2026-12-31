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
import 'package:transit_card_analyzer/protocols/felica/felica.dart';

import 'support/felica_frames.dart';
import 'support/test_database.dart';

List<int> _blocks(List<int> cmd, List<int> idm, List<int> blockZero) =>
    blocksReply(idm, [
      for (var i = 0; i < cmd[13]; i++)
        cmd[15 + i * 2] == 0 ? blockZero : List.filled(16, 0),
    ], count: cmd[13]);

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
      final archive = ArchiveController(repository);
      addTearDown(archive.dispose);
      final date = DateTime.utc(2026, 12, 27);
      final systemBytes = [system >> 8, system & 255];
      for (final hex in ['FF' * 8, '01FFFFFFFFFFFFFF', '00FF00FF00FF00FF']) {
        final idm = FelicaHex.hexToBytes(hex);
        final block = system == 3
            ? FelicaHex.hexToBytes('12070000351600000000F40100000100')
            : octopusBlock(0x015E);
        final view = await _readF(
          (cmd) async => switch (cmd[1]) {
            0 => pollReply(idm, system: cmd[4] == 1 ? system : null),
            12 => systemsReply(idm, [system]),
            2 => serviceReply(idm),
            6 => _blocks(cmd, idm, block),
            _ => fail('非预期命令 $cmd'),
          },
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

  test('Suica 090F 返回 FFFF 时不读块，零版本和零余额仍有效', () async {
    final block = FelicaHex.hexToBytes('12070000351600000000000000000100');
    for (final version in [0xFFFF, 0, 0x00FF, 0xFF00]) {
      final commands = <int>[];
      final reply = felicaFrame([
        3,
        ...sampleIdm,
        1,
        version & 255,
        version >> 8,
      ]);
      final view = await _readF((cmd) async {
        commands.add(cmd[1]);
        return switch (cmd[1]) {
          0 => pollReply(sampleIdm),
          12 => systemsReply(sampleIdm, [3]),
          2 => reply,
          6 when version == 0xFFFF => felicaFrame([7, ...sampleIdm, 1, 0xA1]),
          6 => _blocks(cmd, sampleIdm, block),
          _ => fail('非预期命令 $cmd'),
        };
      }, system: '0003');
      final card = view.felicaResult!;
      expect(card.frames[2].response, reply);
      if (version == 0xFFFF) {
        expect(commands, [0, 12, 2]);
        expect(card.cardProductType, FelicaCardType.unknown);
        expect(card.wallets, isEmpty);
      } else {
        expect(commands, [0, 12, 2, 6, 6, 6, 6]);
        expect(card.cardProductType, FelicaCardType.suica);
        expect(card.wallets.single.balanceMinorUnits, 0);
      }
    }
  });

  test('通配发现仅列出 8008 也须重新确认系统并使用该系统的 IDm', () async {
    const wildcard = [1, 2, 3, 4, 5, 6, 7, 8];
    const selected = [1, 1, 3, 4, 5, 6, 7, 8];
    final block = octopusBlock(0x015E);
    for (final confirmed in [true, false]) {
      final commands = <List<int>>[];
      final view = await _readF((cmd) async {
        commands.add(cmd);
        return switch (cmd[1]) {
          0 when cmd[2] == 0xFF => pollReply(wildcard),
          12 => systemsReply(wildcard, [0x8008]),
          0 => pollReply(selected, ic: 0x043B, system: confirmed ? 0x8008 : 3),
          6 => blocksReply(cmd.sublist(2, 10), [block]),
          _ => fail('非预期命令 $cmd'),
        };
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
        (cmd) async => switch (cmd[1]) {
          0 => pollReply(idm, ic: 0x043B, system: 0x8008),
          12 => systemsReply(idm, [0x8008]),
          6 => blocksReply(idm, [block]),
          _ => fail('非预期命令 $cmd'),
        },
        system: '8008',
      );
      final raw = view.octopusSystem!.rawBlocks.single;
      expect(raw.bytes, block);
      expect(view.octopusBalance?.balanceMinor, fill == null ? -3500 : null);
      expect(raw.isSuccess, fill == null);
      expect(view.applications.single.readSucceeded, fill == null);
      final pending = captureOctopusArchive(
        view,
        'read',
        DateTime.utc(2026, 12, 27),
        const [],
        const [],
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
      (cmd) async => switch (cmd[1]) {
        0 => pollReply(idm),
        6 when cmd.last == 0x82 => blocksReply(idm, [identity]),
        6 => felicaFrame([7, ...idm, 1, 0xA1]),
        _ => fail('非预期命令 $cmd'),
      },
      system: '88B4',
    );
    expect(lite.felicaResult!.amusementIc?.issuer, 'Aime');
    expect(lite.felicaResult!.state, FelicaReadState.accessDenied);
    final multi = await _readF(
      (cmd) async => switch (cmd[1]) {
        0 => pollReply(idm),
        12 => systemsReply(idm, [3, 0x8008]),
        2 => throw const TransportFailure(
          kind: TransportFailureKind.tagLost,
          message: 'removed',
        ),
        _ => fail('非预期命令 $cmd'),
      },
    );
    expect(multi.felicaResult!.systemResults.keys, [3]);
    expect(multi.felicaResult!.state, FelicaReadState.tagLost);
    for (final view in [lite, multi]) {
      final octopus = view.applications.singleWhere(
        (a) => a.appId == 'octopus',
      );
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
          return pollReply(
            List.filled(8, current & 255),
            system: current == 0x8008 ? 0x8008 : null,
          );
        }
        final idm = List.filled(8, current & 255);
        expect(cmd.sublist(2, 10), idm);
        if (cmd[1] == 0x0C) {
          return systemsReply(idm, [0x88B4, 0x1234, 0x8008, 3, 3]);
        }
        if (cmd[1] == 2) return serviceReply(idm);
        if (current == 3) return felicaFrame([7, ...idm, 0xA1, 0xB2]);
        if (current == 0x8008) {
          expect(cmd.sublist(10), [1, 0x17, 1, 1, 0x80, 0]);
          return blocksReply(idm, [octopusBlock(0x0352)]);
        }
        if (current == 0x88B4) {
          return blocksReply(idm, [List.filled(16, 0)]);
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
    final result = await FelicaReader(
      (cmd) async => switch (cmd[1]) {
        0 => pollReply(idm, system: cmd[4] == 1 ? 0x8008 : null),
        12 => systemsReply(idm, [0x8008, 0x1234]),
        6 => blocksReply(idm, [octopusBlock(0x000101D0)]),
        _ => fail('Unexpected command $cmd'),
      },
    ).read();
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
      return switch (cmd[1]) {
        0 => pollReply(idm, system: cmd[4] == 1 ? 3 : null),
        12 => systemsReply(idm, [3, 0x8008, 0x88B4]),
        2 => serviceReply(idm),
        6 => _blocks(cmd, idm, block),
        _ => fail('非预期命令 $cmd'),
      };
    });
    final card = view.felicaResult!;
    expect(polls, [0xFFFF, 3, 0x8008]);
    expect(card.systemResults.keys, [3, 0x8008]);
    expect(card.systemResults[0x8008]!.state, FelicaReadState.malformed);
    expect(card.wallets.single.balanceMinorUnits, 500);
    expect(card.frames.last.response!.sublist(18), [0, 3]);
  });

  for (final (first, system) in [(0x8008, '8008'), (3, '0003')]) {
    test('多系统优先读已定向选择的 $system，不重复 Polling 或借用其他系统的 IDm', () async {
      const codes = [3, 0x8008];
      final next = codes.singleWhere((code) => code != first);
      final block = FelicaHex.hexToBytes('12070000351600000000F40100000100');
      const idms = {
        3: sampleIdm,
        0x8008: [1, 1, 3, 4, 5, 6, 7, 8],
      };
      for (final lost in [true, false]) {
        final polls = <int>[];
        var selected = 0;
        final view = await _readF((cmd) async {
          if (cmd[1] == 0) {
            selected = cmd[2] << 8 | cmd[3];
            polls.add(selected);
            if (lost && selected == next) {
              throw const TransportFailure(
                kind: TransportFailureKind.tagLost,
                message: 'removed',
              );
            }
            return pollReply(
              idms[selected]!,
              ic: 0x043B,
              system: cmd[4] == 1 ? 0x8008 : null,
            );
          }
          final idm = idms[selected]!;
          return switch (cmd[1]) {
            12 => systemsReply(idm, codes),
            2 => serviceReply(idm),
            6 when selected == 0x8008 => blocksReply(idm, [octopusBlock(350)]),
            6 => _blocks(cmd, idm, block),
            _ => fail('非预期命令 $cmd'),
          };
        }, system: system);
        final card = view.felicaResult!;
        final systems = card.systemResults;
        expect(polls, [first, next]);
        expect(systems.keys, [first, next]);
        for (final code in codes) {
          final frames = systems[code]!.frames;
          expect(frames.first.pollingSystemCode, code);
          for (final frame in frames.skip(1)) {
            expect(frame.command.sublist(2, 10), idms[code]);
          }
        }
        expect(systems.values.expand((s) => s.frames), card.frames);
        expect(
          systems[first]!.wallets.single.balanceMinorUnits,
          first == 3 ? 500 : 0,
        );
        if (lost) {
          expect(systems[next]!.state, FelicaReadState.tagLost);
          expect(card.cardType, systems[first]!.cardType);
        } else {
          expect(card.cardProductType, FelicaCardType.suica);
          expect(card.wallets.single.balanceMinorUnits, 500);
          expect(view.octopusBalance?.balanceMinor, 0);
        }
        expect(
          view.applications.single.readSucceeded,
          first == 0x8008 || !lost,
        );
      }
    });
  }

  test('多系统同内容重读只更新采集时钟，其他钱包或交易时刻变化仍可区分', () async {
    final repository = CardRepository(testDatabase());
    final archive = ArchiveController(repository);
    addTearDown(archive.dispose);
    final date = DateTime.utc(2026, 12, 27);
    final block = FelicaHex.hexToBytes('12070000351600000000F40100000100');
    Future<void> save(int minute, int counter) async {
      var system = 0;
      final view = await _readF((cmd) async {
        if (cmd[1] == 0) system = (cmd[2] << 8) | cmd[3];
        final idm = [1, ...List.filled(7, system & 255)];
        return switch (cmd[1]) {
          0 => pollReply(idm, system: cmd[4] == 1 ? 0x8008 : null),
          12 => systemsReply(idm, [3, 0x8008]),
          2 => serviceReply(idm),
          6 when system == 0x8008 => blocksReply(idm, [
            octopusBlock(0x015E, counter: counter),
          ]),
          6 => _blocks(cmd, idm, block),
          _ => fail('非预期命令 $cmd'),
        };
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
    systems['1234'] = {
      ...suica,
      'systemCodes': [0x1234],
    };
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
        return pollReply(List.filled(8, 1));
      }
      if (cmd[1] == 0x0C) {
        return systemsReply(List.filled(8, 1), [3, 0x8008, 0x88B4]);
      }
      if (cmd[1] == 2) return serviceReply(List.filled(8, 1));
      return felicaFrame([7, ...List.filled(8, 1), 0xA1, 0]);
    }).read();
    expect(polls, [0xFFFF, 3, 0x8008]);
    expect(result.systemResults[3]!.wallets, isNotEmpty);
    expect(result.systemResults[0x8008]!.idm, isNull);
    expect(result.systemResults[0x8008]!.state, FelicaReadState.tagLost);
    expect(result.systemResults.containsKey(0x88B4), isFalse);
  });
}
