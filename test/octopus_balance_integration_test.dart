import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/recovery/recovery_state.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/platform/memory/memory_platform.dart';
import 'package:transit_card_analyzer/platform/nfc/felica_channel.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transport/transport_failure.dart';

import 'support/felica_frames.dart';
import 'support/test_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final first in NfcProbeRadio.values) {
    test('全国通从 ${first.name} 进入同一次逐应用读取', () async {
      final fFirst = first == NfcProbeRadio.nfcF;
      final radio = _Radio(first)
        ..firstUid = fFirst ? '01 01 02 03 04 05 06 07' : 'ab cd 12 34'
        ..returnUid = fFirst ? '0101020304050607' : 'ABCD1234';
      final app = radio.app();
      await app.scanOnceForGallery();
      expect(app.hasCompletedRead, isTrue, reason: app.error);
      expect(app.currentOctopusResult?.balanceMinor, 0);
      expect(app.currentOctopusResult?.purseValue.reserveMinor, 3500);
      expect(app.parsedCard?.info.balanceFen, 4205);
      expect(app.accountCurrency.code, 'HKD');
      expect(app.cardCurrency.code, 'CNY');
      final ids = app.applications
          .where((a) => a.confirmed)
          .map((a) => a.appId);
      expect(ids, containsAllInOrder(['octopus', 'tu']));
      expect(app.applications.first.observations['跨接口核对'], contains('首个接口'));
      expect(app.pendingCardSave?.balanceFen, 4205);
      final snapshot = app.snapshot;
      expect((snapshot.extensions['octopusPurse'] as Map)['amountMinor'], 0);
      expect(app.pendingCardSave?.currencyCode, 'CNY');
      expect(radio.discoveries, [
        first,
        first == NfcProbeRadio.nfcF ? NfcProbeRadio.isoDep : NfcProbeRadio.nfcF,
        first,
      ]);
      expect(radio.sessionIds.toSet().length, radio.discoveries.length);
      expect(app.transports, {'iso-dep', 'nfc-f'});
      expect(
        app.scan.frames.map((f) => f.index),
        List.generate(app.scan.frames.length, (i) => i),
      );
      expect(radio.activeId, isNull);
    });
  }

  test('图 1 安卓元数据 08 80 进入空口 8008，随后读取全国通', () async {
    final radio = _Radio(NfcProbeRadio.nfcF)..metadataSystem = '08 80';
    final app = radio.app();
    await app.scanOnce();
    expect(app.currentOctopusResult?.balanceMinor, 0);
    expect(app.parsedCard?.info.balanceFen, 4205);
    expect(radio.fCommands, [0, 12, 6]);
  });

  for (final system in ['80 08', '08 80']) {
    test('首页 NFC-F 元数据 $system 首次 Polling 离场时保留失败帧，不切换到 ISO-DEP', () async {
      final radio = _Radio(NfcProbeRadio.nfcF)
        ..metadataSystem = system
        ..lostAtFCommand = 0;
      final app = radio.app();
      await app.scanOnceForGallery();
      expect(radio.discoveries, [NfcProbeRadio.nfcF]);
      expect(radio.activeId, isNull);
      expect(radio.fCommands, [0]);
      expect(app.hasCompletedRead, isFalse);
      expect(app.scan.lostBeforeFirstResponse, isTrue);
      expect(app.pendingCardSave, isNull);
      expect(app.scan.error, contains('TRANSCEIVE_FAILED'));
      final frame = app.scan.frames.single;
      expect(frame.command, [6, 0, 0x80, 8, 1, 0]);
      expect(frame.response, isNull);
      expect(frame.errorCode, 'TRANSCEIVE_FAILED');
      final card = (app.scan.outcome as FelicaReadOutcome).card;
      expect(
        card.frames.single.transportFailure?.kind,
        TransportFailureKind.tagLost,
      );
    });
  }

  test('首页 NFC-F 已确认全国通特征后余额读取离场，仍核对并保留 ISO-DEP 钱包和失败帧', () async {
    final radio = _Radio(NfcProbeRadio.nfcF)..lostAtFCommand = 6;
    final app = radio.app();
    await app.scanOnceForGallery();
    expect(radio.discoveries, [
      NfcProbeRadio.nfcF,
      NfcProbeRadio.isoDep,
      NfcProbeRadio.nfcF,
    ]);
    expect(radio.activeId, isNull);
    expect(app.parsedCard?.info.balanceFen, 4205);
    expect(app.currentOctopusResult, isNull);
    expect(app.scan.frames[2].errorCode, 'TRANSCEIVE_FAILED');
    expect(app.scan.lostBeforeFirstResponse, isFalse);
    expect(app.scan.frames[2].response, isNull);
    expect(app.scan.frames[3].transport, 'iso-dep');
  });

  for (final code in ['NFC_STOPPED', 'STALE_SESSION', 'NFC_DISABLED']) {
    for (final cash in [false, true]) {
      final stage = cash ? '选择电子现金' : '读取钱包流水';
      test('全国通定向 ISO-DEP $stage 时 $code，停止复核并隔离未核实钱包', () async {
        final radio = _Radio(NfcProbeRadio.nfcF)
          ..tuFailure = (cash: cash, code: code);
        final app = radio.app();
        await app.scanOnceForGallery();

        expect(radio.tuFailureSent, isTrue);
        expect(radio.activeId, isNull);
        expect(app.transports, {'nfc-f'});
        expect(radio.discoveries, [NfcProbeRadio.nfcF, NfcProbeRadio.isoDep]);
        expect(app.currentOctopusResult?.balanceMinor, 0);
        expect(app.parsedCard, isNull);
        expect(app.applications.single.appId, 'octopus');
        expect(app.applications.single.observations, isNot(contains('跨接口核对')));
      });
    }

    for (final (first, same) in [
      (NfcProbeRadio.nfcF, false),
      (NfcProbeRadio.isoDep, false),
      (NfcProbeRadio.nfcF, true),
    ]) {
      final start = same ? '同次双接口' : first.name;
      test('全国通从 $start 读到 0117 时 $code，不再切换接口或复核', () async {
        final radio = _Radio(first)
          ..sameDiscovery = same
          ..purseFailure = code;
        final app = radio.app();
        await app.scanOnceForGallery();

        final fFirst = first == NfcProbeRadio.nfcF;
        expect(radio.discoveries, [
          if (!fFirst) NfcProbeRadio.isoDep,
          NfcProbeRadio.nfcF,
        ]);
        expect(radio.activeId, isNull);
        expect(radio.fCommands, [0, 12, 6]);
        expect(app.transports, {fFirst ? 'nfc-f' : 'iso-dep'});
        expect(app.currentOctopusResult, isNull);
        if (fFirst) {
          expect(app.scan.error, contains(code));
          expect(app.scan.failedForNfcAdapter, code == 'NFC_DISABLED');
          expect(app.scan.frames.last.errorCode, code);
          expect(app.parsedCard, isNull);
          expect(app.applications.single.appId, 'octopus');
        } else {
          expect(app.pendingCardSave?.balanceFen, 4205);
          expect(app.snapshot.extensions.containsKey('felicaSystems'), isFalse);
          expect(app.applications.first.confirmed, isFalse);
        }
      });
    }
  }

  test('先读 A 时 FeliCa 原始帧不继承 ISO-DEP AID 或目录', () async {
    final app = _Radio(NfcProbeRadio.isoDep).app();
    await app.settings.initialize();
    await app.setLoggingEnabled(true);
    await app.scanOnce();
    final session = (await app.diagnostics.sessions()).single;
    final frames = session.events.where(
      (e) => e.type == 'physical_frame' && e.data['transport'] == 'nfc-f',
    );
    expect(frames, hasLength(3));
    expect(
      frames.every(
        (e) =>
            e.data['selectedApplication'] == null &&
            e.data['selectedDirectory'] == null,
      ),
      isTrue,
    );
  });

  test('纯 FeliCa 取得图 1 港币余额，A 侧发现失败不丢失', () async {
    final radio = _Radio(NfcProbeRadio.nfcF)..failCompanion = true;
    final app = radio.app();
    await app.scanOnce();
    expect(app.currentOctopusResult?.balanceMinor, 0);
    expect(app.parsedCard, isNull);
    expect(app.applications.single.appId, 'octopus');
    expect(app.hasCompletedRead, isTrue);
  });

  for (final wallet in [true, false]) {
    test('首页普通 ISO-DEP 不切换到无法关联的 NFC-F，已确认钱包=$wallet', () async {
      final radio = _Radio(NfcProbeRadio.isoDep)
        ..tuPresent = wallet
        ..crossBorder = false;
      final app = radio.app();
      await app.scanOnceForGallery();
      expect(radio.discoveries, [NfcProbeRadio.isoDep]);
      expect(radio.activeId, isNull);
      expect(radio.fCommands, isEmpty);
      expect(app.hasCompletedRead, isTrue, reason: app.error);
      expect(app.parsedCard?.info.balanceFen, wallet ? 4205 : null);
      expect(
        app.applications.singleWhere((a) => a.appId == 'octopus').probed,
        isFalse,
      );
      expect(
        app.applications.singleWhere((a) => a.appId == 'tu').probed,
        isTrue,
      );
    });
  }

  test('全国通从 ISO-DEP 进入时，即使 F 侧不存在也保留原钱包', () async {
    final radio = _Radio(NfcProbeRadio.isoDep)..failCompanion = true;
    final app = radio.app();
    await app.scanOnce();
    expect(app.parsedCard?.info.balanceFen, 4205);
    expect(app.currentOctopusResult, isNull);
    expect(radio.discoveries, [NfcProbeRadio.isoDep, NfcProbeRadio.nfcF]);
    expect(app.hasCompletedRead, isTrue);
  });

  for (final first in NfcProbeRadio.values) {
    for (final failedAt in [1, 2]) {
      test('${first.name} 第 $failedAt 次切换接口关闭失败后重试成功，仅保留首个接口', () async {
        final radio = _CloseFailureRadio(first, failedAt);
        final app = radio.app();
        await app.scanOnceForGallery();
        expect(app.hasCompletedRead, isTrue, reason: app.error);
        expect(radio.discoveries, hasLength(failedAt));
        expect(radio.closed, [...radio.sessionIds, radio.sessionIds.last]);
        expect(radio.activeId, isNull);
        final fFirst = first == NfcProbeRadio.nfcF;
        expect(app.currentOctopusResult?.balanceMinor, fFirst ? 0 : null);
        expect(app.parsedCard?.info.balanceFen, fFirst ? null : 4205);
        expect(app.transports, {fFirst ? 'nfc-f' : 'iso-dep'});
      });
    }
  }

  test('切换接口后仍无法确认关闭时保留原读数，禁止保存和开启新会话', () async {
    final radio = _CloseFailureRadio(NfcProbeRadio.isoDep, 1)..failures = 2;
    final app = radio.app();
    await app.scanOnceForGallery();
    expect(app.nfcReleaseFailed, isTrue);
    expect(app.hasCompletedRead, isFalse);
    expect(app.parsedCard?.info.balanceFen, 4205);
    expect(app.pendingCardSave, isNull);
    expect(radio.discoveries, [NfcProbeRadio.isoDep]);
    await app.stop();
    expect(radio.closed, List.filled(3, radio.sessionIds.single));
    expect(app.nfcReleaseFailed, isFalse);
    expect(radio.activeId, isNull);
  });

  for (final first in NfcProbeRadio.values) {
    test('${first.name} 仍在核对首个接口时，首页读卡进度不提前到达 100%', () async {
      final radio = _RecheckingRadio(first)..blocked = Completer<void>();
      final app = radio.app();
      final reading = app.scanOnceForGallery();
      await radio.entered.future;
      final switching = app.readProgress;
      radio.blocked!.complete();
      await radio.rechecking.future;
      final rechecking = app.readProgress;
      radio.resume.complete();
      await reading;
      expect(switching, inInclusiveRange(1, 99));
      expect(rechecking, inInclusiveRange(switching!, 99));
      expect(app.hasCompletedRead, isTrue);
      expect(app.readProgress, 100);
    });

    test('${first.name} 复核首个接口前中断，恢复现场不混入未经核实的另一张卡', () async {
      final memory = _Checkpoint();
      final radio = _RecheckingRadio(first);
      final app = radio.app(memory: memory);
      await app.init();
      await app.setLoggingEnabled(true);
      final reading = app.scanOnceForGallery();
      await radio.rechecking.future;
      expect(await app.handleMemoryPressure(true), isTrue);
      radio.resume.complete();
      await reading;

      final capture = RecoveryState.decode(memory.saved).capture!;
      expect(capture.interrupted, isTrue);
      expect(capture.canSave, isFalse);
      final primary = first == NfcProbeRadio.nfcF ? 'nfc-f' : 'iso-dep';
      expect(capture.frames.map((f) => f['transport']).toSet(), {primary});
      expect(app.transports, {primary});
      expect(
        app.apduLog.where((s) => s.startsWith('>> ')).length,
        capture.frames.length,
      );
      final session = (await app.diagnostics.sessions()).single;
      expect(
        session.events
            .where((e) => e.type == 'physical_frame')
            .map((e) => e.data['transport'])
            .toSet(),
        {'nfc-f', 'iso-dep'},
      );
    });

    final fFirst = first == NfcProbeRadio.nfcF;
    test('${first.name} 身份复核改变时只归档原接口，排除另一张卡', () async {
      final radio = _Radio(first)
        ..returnUid = fFirst ? '0101020304050608' : 'DEADBEEF';
      final app = radio.app();
      await app.scanOnce();
      expect(app.hasCompletedRead, isTrue);
      expect(radio.discoveries, hasLength(3));
      expect(app.currentOctopusResult?.balanceMinor, fFirst ? 0 : null);
      expect(app.parsedCard?.info.balanceFen, fFirst ? null : 4205);
      expect(app.transports, {fFirst ? 'nfc-f' : 'iso-dep'});
    });

    for (final invalid in {
      '全 FF': 'FF ' * (fFirst ? 8 : 4),
      '全 00': '00 ' * (fFirst ? 8 : 4),
      '空': '',
      '残缺': fFirst ? '01010203040506' : '1234567',
      '非十六进制': fFirst ? '01010203040506GG' : '123456ZZ',
    }.entries) {
      test('${first.name} 起始 UID ${invalid.key} 时只归档原接口，跳过切换与复核', () async {
        final radio = _Radio(first)..firstUid = invalid.value;
        final app = radio.app();
        await app.scanOnceForGallery();
        expect(radio.discoveries, [first]);
        expect(radio.activeId, isNull);
        expect(radio.fCommands, fFirst ? [0, 12, 6] : isEmpty);
        expect(app.hasCompletedRead, isTrue, reason: app.error);
        expect(app.currentOctopusResult?.balanceMinor, fFirst ? 0 : null);
        expect(app.parsedCard?.info.balanceFen, fFirst ? null : 4205);
        final snapshot = app.snapshot;
        expect(snapshot.extensions.containsKey('octopusPurse'), fFirst);
        expect(app.transports, {fFirst ? 'nfc-f' : 'iso-dep'});
      });
    }
  }

  test('同次发现同时连接两个接口时，起始 UID 为空也正常合并全国通', () async {
    final radio = _Radio(NfcProbeRadio.nfcF)
      ..sameDiscovery = true
      ..firstUid = '';
    final app = radio.app();
    await app.scanOnceForGallery();
    expect(radio.discoveries, [NfcProbeRadio.nfcF]);
    expect(radio.activeId, isNull);
    expect(app.hasCompletedRead, isTrue, reason: app.error);
    expect(app.currentOctopusResult?.balanceMinor, 0);
    expect(app.parsedCard?.info.balanceFen, 4205);
    expect(app.applications.first.observations['跨接口核对'], contains('同一次标签发现'));
    expect(app.transports, {'nfc-f', 'iso-dep'});
  });

  for (final ic in [0x0332, 0x0144, 0x0999]) {
    test(
      '普通 NFC-F 钱包不重新寻卡读取无法关联的 ISO-DEP 端 IC ${ic.toRadixString(16)}',
      () async {
        final radio = _Radio(NfcProbeRadio.nfcF)..ic = ic;
        final app = radio.app();
        await app.scanOnceForGallery();
        expect(radio.discoveries, [NfcProbeRadio.nfcF]);
        expect(radio.activeId, isNull);
        expect(radio.fCommands, [0, 12, 6]);
        expect(app.hasCompletedRead, isTrue, reason: app.error);
        expect(app.currentOctopusResult?.purseValue.raw, 350);
        expect(app.parsedCard, isNull);
        expect(app.applications.single.appId, 'octopus');
        final snapshot = app.snapshot;
        expect(snapshot.extensions['octopusPurse'], isNotNull);
        expect(app.transports, {'nfc-f'});
      },
    );

    test('同一 NFC 场内另一张八达通（IC ${ic.toRadixString(16)}）不绑定全国通', () async {
      final radio = _Radio(NfcProbeRadio.isoDep)..ic = ic;
      final app = radio.app();
      await app.scanOnce();
      expect(app.hasCompletedRead, isTrue);
      expect(app.currentOctopusResult, isNull);
      expect(app.parsedCard?.info.balanceFen, 4205);
      expect(radio.discoveries, [NfcProbeRadio.isoDep, NfcProbeRadio.nfcF]);
      expect(app.transports, {'iso-dep'});
    });
  }
  test('定向 NFC-F 应答换卡时，错误中的 IDm 不混入原卡的应用证据和快照', () async {
    final radio = _Radio(NfcProbeRadio.isoDep)
      ..systemReplyIdm = [1, 1, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFE];
    final app = radio.app();
    await app.settings.initialize();
    await app.setLoggingEnabled(true);
    await app.scanOnceForGallery();
    expect(radio.fCommands, [0, 12]);
    expect(radio.activeId, isNull);
    expect(app.hasCompletedRead, isTrue, reason: app.error);
    expect(app.pendingCardSave?.balanceFen, 4205);
    expect(app.transports, {'iso-dep'});
    final session = (await app.diagnostics.sessions()).single;
    final last = session.events.lastWhere((e) => e.type == 'physical_frame');
    expect(last.data['response'], [
      13,
      13,
      ...radio.systemReplyIdm,
      1,
      0x80,
      8,
    ]);
    final evidence = app.applications.first;
    expect(evidence.probed, isTrue);
    expect(evidence.confirmed, isFalse);
    final snapshot = app.pendingCardSave!.sessionDataJson!;
    expect(snapshot.contains('0101AABBCCDDEEFE'), isFalse);
    expect(evidence.readError, isNull);
  });

  test('二次发现回传其他会话编号时拒绝合并并关闭本次句柄', () async {
    final radio = _Radio(NfcProbeRadio.nfcF)..staleDiscovery = true;
    final app = radio.app();
    await app.scanOnce();
    expect(app.hasCompletedRead, isFalse);
    expect(app.error, isNotNull);
    expect(app.pendingCardSave, isNull);
    expect(radio.activeId, isNull);
  });

  for (final stopped in [false, true]) {
    test('逐应用切换接口时拒绝登记不会阻塞下次读取 stopped=$stopped', () async {
      final radio = _RejectedProbe();
      final app = radio.app();
      final reading = app.scanOnce();
      await radio.switching.future;
      expect(radio.activeId, isNull);
      if (stopped) await app.stop();
      radio.reject.complete();
      await reading;
      expect(app.nfcReleaseFailed, isFalse);
      expect(app.pendingCardSave, isNull);
      expect(radio.closed.first, radio.sessionIds.first);
      if (!stopped) expect(radio.closed, [radio.sessionIds.first]);
      await app.scanOnce();
      expect(app.hasCompletedRead, isTrue, reason: app.error);
      expect(app.parsedCard?.info.balanceFen, 4205);
      expect(radio.activeId, isNull);
    });
  }

  test('定向寻卡登记失败保留已关闭接口的读数，不关闭未登记的 ID', () async {
    final radio = _RejectedProbe()..registrationFailed = true;
    final app = radio.app();
    final reading = app.scanOnceForGallery();
    await radio.switching.future;
    radio.reject.complete();
    await reading;
    expect(app.nfcReleaseFailed, isFalse);
    expect(app.hasCompletedRead, isTrue, reason: app.error);
    expect(app.pendingCardSave?.balanceFen, 4205);
    expect(radio.closed, [radio.sessionIds.first]);
  });

  test('逐应用切换已登记后断电必须关闭新接口', () async {
    final radio = _RejectedProbe()..registered = true;
    final app = radio.app();
    final reading = app.scanOnce();
    await radio.switching.future;
    radio.reject.complete();
    await reading;
    expect(radio.closed, [radio.sessionIds.first, radio.rejected]);
    expect(app.nfcReleaseFailed, isTrue);
    radio.registered = false;
    radio.rejected = null;
    await app.stop();
    expect(radio.closed.last, radio.closed[1]);
    expect(app.nfcReleaseFailed, isFalse);
  });

  test('定向发现中取消关闭正在使用的物理会话，迟到响应不发布', () async {
    final radio = _Radio(NfcProbeRadio.nfcF)..blocked = Completer<void>();
    final app = radio.app();
    final reading = app.scanOnce();
    await radio.entered.future;
    await app.stop();
    expect(radio.activeId, isNull);
    radio.blocked!.complete();
    await reading;
    expect(app.currentOctopusResult, isNull);
    expect(app.pendingCardSave, isNull);
  });
}

extension on AppDependencies {
  Set<String> get transports => scan.frames.map((f) => f.transport).toSet();
  CardSessionSnapshot get snapshot =>
      CardSessionSnapshot.decode(pendingCardSave!.sessionDataJson!)!;
}

class _Checkpoint extends NoopMemoryPlatform {
  late String saved;
  @override
  Future<void> writeRecovery(String content) async => saved = content;
}

class _RecheckingRadio extends _Radio {
  _RecheckingRadio(super.first);
  final rechecking = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<NfcScanResult?> probeSession(
    String sessionId,
    NfcProbeRadio radio,
  ) async {
    final tag = await super.probeSession(sessionId, radio);
    if (discoveries.length == 3) {
      rechecking.complete();
      await resume.future;
    }
    return tag;
  }
}

class _CloseFailureRadio extends _Radio {
  _CloseFailureRadio(super.first, this.failedAt);
  final int failedAt;
  final closed = <String>[];
  int failures = 1;

  @override
  Future<void> closeSession(String sessionId) async {
    closed.add(sessionId);
    if (discoveries.length == failedAt && failures > 0) {
      failures--;
      if (failedAt == 2) throw TimeoutException('close');
      throw PlatformException(code: 'NFC_CLOSE_FAILED');
    }
    await super.closeSession(sessionId);
  }
}

class _RejectedProbe extends _Radio {
  _RejectedProbe() : super(NfcProbeRadio.isoDep);

  final switching = Completer<void>();
  final reject = Completer<void>();
  final closed = <String>[];
  String? rejected;
  bool registered = false;
  bool registrationFailed = false;

  @override
  Future<NfcScanResult?> probeSession(
    String sessionId,
    NfcProbeRadio radio,
  ) async {
    if (rejected != null) return super.probeSession(sessionId, radio);
    rejected = sessionId;
    switching.complete();
    await reject.future;
    if (registrationFailed) {
      throw PlatformException(
        code: 'NFC_SCAN_FAILED',
        message: '无法登记 NFC 会话，请重试',
      );
    }
    throw PlatformException(
      code: 'NFC_DISABLED',
      details: registered ? {'sessionId': sessionId} : null,
    );
  }

  @override
  Future<void> closeSession(String sessionId) async {
    closed.add(sessionId);
    if (sessionId == rejected) {
      throw PlatformException(
        code: registered ? 'NFC_CLOSE_FAILED' : 'STALE_SESSION',
      );
    }
    await super.closeSession(sessionId);
  }
}

class _Radio implements NfcProbeChannel {
  _Radio(this.first);

  final NfcProbeRadio first;
  final discoveries = <NfcProbeRadio>[];
  final sessionIds = <String>[];
  String? activeId;
  String? firstUid;
  String? returnUid;
  bool sameDiscovery = false;
  bool staleDiscovery = false;
  int ic = 0x043b;
  String metadataSystem = '8008';
  final fCommands = <int>[];
  List<int> systemReplyIdm = idm;
  int? lostAtFCommand;
  String? purseFailure;
  ({bool cash, String code})? tuFailure;
  bool tuFailureSent = false;
  bool failCompanion = false;
  bool tuPresent = true;
  bool crossBorder = true;
  Completer<void>? blocked;
  final entered = Completer<void>();
  bool selected = false;
  static const idm = [1, 1, 2, 3, 4, 5, 6, 7];

  AppDependencies app({MemoryPlatform? memory}) {
    final app = AppDependencies(
      channel: this,
      memoryPlatform: memory,
      felicaChannel: _F(this),
      database: testDatabase(),
      logger: AppLogger(store: MemoryLogStore()),
      settingsStore: MemorySettingsStore(),
      bundle: MissingTestAssets(),
    );
    addTearDown(app.dispose);
    return app;
  }

  @override
  Future<NfcScanResult?> scanSession(String sessionId) =>
      open(sessionId, first);
  @override
  Future<NfcScanResult?> probeSession(String sessionId, NfcProbeRadio radio) =>
      open(sessionId, radio);

  Future<NfcScanResult?> open(String id, NfcProbeRadio radio) async {
    expect(activeId, isNull, reason: 'close barrier before every successor');
    activeId = id;
    sessionIds.add(id);
    discoveries.add(radio);
    if (discoveries.length == 2) {
      entered.complete();
      await blocked?.future;
      if (failCompanion) throw PlatformException(code: 'NFC_SCAN_FAILED');
    }
    final f = radio == NfcProbeRadio.nfcF;
    return NfcScanResult(
      sessionId: staleDiscovery && discoveries.length == 2 ? 'wrong' : id,
      uid: returnUid != null && discoveries.length == 3
          ? returnUid!
          : radio == first && firstUid != null
          ? firstUid!
          : f
          ? '0101020304050607'
          : '12345678',
      technologies: [
        if (f) 'NfcF',
        if (!f || sameDiscovery) ...['NfcA', 'IsoDep'],
      ],
      isoDepConnected: !f || sameDiscovery,
      felicaConnected: f,
      nfcFSystemCode: f ? metadataSystem : null,
      timestamp: DateTime.utc(2026, 12, 11),
    );
  }

  @override
  Future<void> closeSession(String sessionId) async {
    if (activeId == sessionId) activeId = null;
  }

  @override
  Future<List<int>> exchangeSession(String sessionId, List<int> apdu) async {
    expect(activeId, sessionId);
    if (!sameDiscovery) expect(discoveries.last, NfcProbeRadio.isoDep);
    const rejected = [0x6a, 0x82];
    if (tuFailure case final failure? when selected) {
      if (failure.cash
          ? apdu[1] == 0xa4 && apdu.length >= 13 && apdu[12] == 6
          : apdu[1] == 0xb2 && apdu[3] == 0xc5) {
        tuFailureSent = true;
        throw PlatformException(
          code: failure.code,
          details: failure.code == 'NFC_DISABLED'
              ? {'sessionId': sessionId}
              : null,
        );
      }
    }
    if (apdu[1] == 0xa4) {
      selected =
          tuPresent &&
          apdu.length >= 13 &&
          apdu.skip(5).take(8).join(',') == '160,0,0,6,50,1,1,5';
      return selected ? [0x90, 0] : rejected;
    }
    if (!selected) return rejected;
    if (apdu[1] == 0xb0 && apdu[2] == 0x95) {
      return [
        0,
        0,
        0x03,
        0x44,
        0,
        0,
        0,
        0,
        1,
        1,
        0x03,
        0x10,
        0x48,
        crossBorder ? 0x50 : 0x51,
        0x00,
        0x20,
        0x01,
        0x23,
        0x45,
        0x67,
        0x20,
        0x24,
        1,
        1,
        0x20,
        0x39,
        1,
        1,
        0,
        0,
        0x90,
        0,
      ];
    }
    if (apdu[1] == 0x5c) return [0, 0, 0x10, 0x6d, 0x90, 0];
    return rejected;
  }

  @override
  Future<NfcScanResult?> scanOnce() => throw UnimplementedError();
  @override
  Future<void> stopScan() => throw UnimplementedError();
  @override
  Future<List<int>> transceive(List<int> _) => throw UnimplementedError();
}

class _F implements SessionFelicaChannel {
  _F(this.radio);
  final _Radio radio;
  @override
  Future<List<int>> transceive(List<int> _) => throw UnimplementedError();
  @override
  Future<List<int>> exchangeSession(String id, List<int> frame) async {
    expect(radio.activeId, id);
    expect(radio.discoveries.last, NfcProbeRadio.nfcF);
    radio.fCommands.add(frame[1]);
    if (radio.purseFailure case final code? when frame[1] == 6) {
      throw PlatformException(
        code: code,
        details: code == 'NFC_DISABLED' ? {'sessionId': id} : null,
      );
    }
    if (frame[1] == radio.lostAtFCommand) {
      throw PlatformException(
        code: 'TRANSCEIVE_FAILED',
        details: {'exception': 'android.nfc.TagLostException'},
      );
    }
    if (frame[1] == 0 && frame.join(',') != '6,0,128,8,1,0') {
      throw PlatformException(code: 'TRANSCEIVE_FAILED');
    }
    return switch (frame[1]) {
      0 => pollReply(_Radio.idm, ic: radio.ic, system: 0x8008),
      12 => systemsReply(radio.systemReplyIdm, [0x8008]),
      6 => blocksReply(_Radio.idm, [octopusBlock(0x015E)]),
      _ => throw StateError('Unexpected FeliCa command'),
    };
  }
}
