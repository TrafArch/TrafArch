import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/expert/expert_transactions.dart';
import 'package:transit_card_analyzer/features/expert/recovered_process_evidence.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_region_live_source.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_station_repository.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tu_lookup_service.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/scan/application/parser_diagnostic_capture.dart';
import 'package:transit_card_analyzer/features/scan/application/response_diagnostic_capture.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_cash_log.dart';
import 'package:transit_card_analyzer/protocols/transport/transport_failure.dart';

import 'support/archive_captures.dart';
import 'support/hex_fixture.dart';
import 'support/test_database.dart';
import 'support/tu_scenario.dart';

// 一芯多应用卡只读取交通应用，APDU 由离线夹具重放。
void main() {
  for (final correction in ['6C12', '6C00', '重复 6C12']) {
    test('TU 公共文件只按非零 6C 校正一次 GET RESPONSE 长度 $correction', () async {
      const full = _ChipLink._tuPublic;
      final link = _ChipLink();
      final requests = <String>[];
      final scan = await link.intercept((hex) {
        if (link.selected != 'tu') return null;
        if (hex == '00B0950000' || hex.startsWith('00C0')) requests.add(hex);
        return switch (hex) {
          '00B0950000' => fromHex('${full.substring(0, 24)}6114'),
          '00C0000014' => fromHex(correction == '6C00' ? '6C00' : '6C12'),
          '00C0000012' when correction == '重复 6C12' => fromHex('6C12'),
          '00C0000012' => okHex(full.substring(24)),
          _ => null,
        };
      }).scan();
      final wallet = scan.applications.singleApp('tu');
      if (correction == '6C12') {
        expect(
          scan.result?.parsedCard.info.applicationSerial,
          _ChipLink._serial,
        );
        expect(wallet.observations['SFI 0x15'], full);
        expect(wallet.balanceFen, 10000);
      } else {
        expect(wallet.cardNumber, isNull);
        expect(wallet.balanceFen, isNull);
      }
      expect(requests, [
        '00B0950000',
        '00C0000014',
        if (correction != '6C00') '00C0000012',
      ]);
    });
  }

  for (final (prefix, fci, command, accepted) in [
    (_ChipLink._tuPublic.substring(0, 40), false, '00B095140A', true),
    ('', true, '00B0950000', true),
    (_ChipLink._tuPublic.substring(0, 24), true, '00B0950C12', true),
    ('FF${_ChipLink._tuPublic.substring(2, 24)}', true, '00B0950C12', false),
    (_ChipLink._tuPublic.substring(0, 24), false, '00B0950C12', false),
  ]) {
    test('TU 读取公共文件断场：$command FCI=$fci 完整身份=$accepted', () async {
      final link = _ChipLink(tuPublic: prefix);
      final scan = await LocalCardReader((apdu) async {
        final result = await link.call(apdu);
        final hex = toHex(apdu);
        if (fci && hex.contains(_ChipLink._tuAid)) {
          return okHex(
            '6F2B8408${_ChipLink._tuAid}9F0C1E${_ChipLink._tuPublic}',
          );
        }
        if (link.selected == 'tu' && hex == command) {
          throw const TransportFailure(
            kind: TransportFailureKind.tagLost,
            message: 'fixture lost tag',
          );
        }
        return result;
      }).scan();
      final tu = scan.applications.singleApp('tu');
      expect(link.commands.last, command);
      expect(tu.transportFailure?.kind, TransportFailureKind.tagLost);
      expect(tu.observations['SFI 0x15'], prefix.isEmpty ? null : prefix);
      expect(tu.balanceFen, isNull);
      if (accepted) {
        expect(
          scan.result?.parsedCard.info.applicationSerial,
          _ChipLink._serial,
        );
        expect(tu.state, ApplicationProbeState.partial);
      } else {
        expect(tu.cardNumber, isNull);
        expect(scan.result?.parsedCard.info.applicationSerial, isNull);
      }
    });
  }

  for (final (scenario, accepted) in [
    ('首次已收到完整序列号', true),
    ('续帧中补齐序列号', true),
    ('分次读取再续帧', true),
    ('序列号差一字节', false),
    ('已收前缀与 FCI 冲突', false),
  ]) {
    test('TU 公共文件 GET RESPONSE 断场保留已收字节，$scenario', () async {
      const full = _ChipLink._tuPublic;
      final conflict = scenario == '已收前缀与 FCI 冲突';
      final prefix = switch (scenario) {
        '已收前缀与 FCI 冲突' => 'FF${full.substring(2, 24)}',
        '序列号差一字节' => full.substring(0, 38),
        _ => full.substring(0, 40),
      };
      final link = _ChipLink(cashPresent: true);
      final scan = await LocalCardReader((command) async {
        final result = await link.call(command);
        final hex = toHex(command);
        if (conflict && hex.contains(_ChipLink._tuAid)) {
          return okHex('6F2B8408${_ChipLink._tuAid}9F0C1E$full');
        }
        if (link.selected != 'tu') return result;
        if (hex == '00B0950000') {
          if (scenario == '续帧中补齐序列号') {
            return fromHex('${prefix.substring(0, 24)}6112');
          }
          if (scenario == '分次读取再续帧') {
            return okHex(prefix.substring(0, 24));
          }
          return [...fromHex(prefix), 0x61, 30 - prefix.length ~/ 2];
        }
        if ((hex == '00C0000012' && !conflict) || hex == '00B0950C12') {
          return fromHex('${prefix.substring(24)}610A');
        }
        if (command[1] == 0xC0) {
          throw _tagLost;
        }
        return result;
      }).scan();
      final wallet = scan.applications.singleApp('tu');
      expect(wallet.transportFailure?.kind, TransportFailureKind.tagLost);
      expect(
        scan.result?.parsedCard.info.applicationSerial,
        accepted ? _ChipLink._serial : null,
      );
      expect(wallet.observations['SFI 0x15'], prefix);
      expect(wallet.balanceFen, isNull);
      expect(link.commands.last, startsWith('00C00000'));
      expect(scan.applications.last.probed, isFalse);
    });
  }

  test(
    'TU wallet completes a short public file only from consistent SELECT data',
    () async {
      const full = _ChipLink._tuPublic;
      final prefix = full.substring(0, 24);
      for (final (observed, accepted) in [
        (prefix, true),
        ('FF${prefix.substring(2)}', false),
      ]) {
        final link = _ChipLink(tuPublic: observed);
        final scan = await LocalCardReader((command) async {
          final result = await link.call(command);
          if (toHex(command).contains(_ChipLink._tuAid)) {
            return okHex('6F2B8408${_ChipLink._tuAid}9F0C1E$full');
          }
          return result;
        }).scan();
        final wallet = scan.applications.singleApp('tu');
        expect(link.commands, contains('00B0950C12'));
        if (accepted) {
          expect(
            scan.result?.parsedCard.info.applicationSerial,
            _ChipLink._serial,
          );
          expect(wallet.balanceFen, 10000);
          expect(scan.result?.parsedCard.transactions.single.rawHex, _tuFare);
        } else {
          expect(scan.result?.parsedCard.info.applicationSerial, isNull);
          expect(wallet.balanceFen, isNull);
          expect(link.commands, isNot(contains('00B201C500')));
        }
      }
    },
  );

  test(
    'Unrelated DF echoed by a successful local SELECT cannot claim that wallet',
    () async {
      final link = _ChipLink(tuPresent: false);
      final scan = await LocalCardReader((cmd) async {
        if (cmd.length > 5 && cmd[1] == 0xA4 && cmd[2] == 4) {
          return fromHex('6F0584035455559000');
        }
        return link.call(cmd);
      }).scan();
      expect(scan.result, isNull);
      expect(scan.applications.where((a) => a.confirmed), isEmpty);
      expect(scan.applications.last.probed, isTrue);
    },
  );

  test('TU and CU do not consume the third transport wallet', () async {
    final link = _ChipLink(cuPresent: true, macauPresent: true);
    final result = (await LocalCardReader(link.call).read())!;
    final confirmed = result.applications.where((a) => a.confirmed);
    expect(confirmed.map((a) => a.appId), containsAll(['tu', 'cu', 'macau']));
    expect(confirmed.singleApp('cu').balanceFen, 500);
    expect(confirmed.singleApp('macau').balanceFen, 650);
    expect(result.parsedCard.info.balanceFen, 10000);
    _expectNoBankCommands(link);
  });

  for (final walletsPresent in [false, true]) {
    test('TU wallet precedes electronic cash with no directory '
        '(wallets present: $walletsPresent)', () async {
      final chip = _ChipLink(
        tuPresent: walletsPresent,
        cuPresent: walletsPresent,
        macauPresent: walletsPresent,
        cashPresent: walletsPresent,
      );
      final names = <String>[];
      final scan = await LocalCardReader((command) async {
        if (command.length >= 5 && command[1] == 0xA4 && command[4] > 0) {
          names.add(toHex(command.sublist(5, 5 + command[4])));
        }
        return chip.call(command);
      }).scan();
      expect(names.toSet(), {
        '3F00',
        '5041592E41505059',
        '5041592E5449434C',
        _ChipLink._cuAid,
        'A000000632010106',
        'B0C4C3C5CDA8C7AEB0FC',
        '5041592E535A54',
        '4150312E5748435443',
        '1001',
        '91560000144D4F542E424D4143303031',
        '535558494E2E4444463031',
        '535A504B5F5A5959',
        'D156000015B9ABB9B2D3A6D3C3',
        _ChipLink._tuAid,
      });
      final probes = <String>[];
      for (final name in names.where((name) => name != '3F00')) {
        if (probes.lastOrNull != name) probes.add(name);
      }
      expect(probes.sublist(probes.length - 3), [
        _ChipLink._cuAid,
        _ChipLink._tuAid,
        'A000000632010106',
      ]);
      expect(
        scan.applications.map((app) => app.appId).toList().reversed.take(3),
        ['tuCash', 'tu', 'cu'],
      );
      expect(probes.where((name) => name == _ChipLink._tuAid), hasLength(1));
      expect(scan.result != null, walletsPresent);
      expect(scan.applications.every((a) => a.probed), isTrue);
      expect(
        scan.applications.where((a) => a.confirmed).map((a) => a.appId),
        unorderedEquals(walletsPresent ? ['tu', 'cu', 'tuCash', 'macau'] : []),
      );
    });
  }

  test('Only the bank app is available: transit detection never selects it or its directories', () async {
    final link = _ChipLink(tuPresent: false, bankInPse: true);

    expect(await LocalCardReader(link.call).read(), isNull);
    _expectNoBankCommands(link);
  });

  test(
    'An independently confirmed cash log survives a missing TU wallet',
    () async {
      final link = _ChipLink(tuPresent: false, cashPresent: true);
      final result = (await LocalCardReader(link.call).read())!;
      expect(result.parsedCard.parserId, CardParserIds.tunionCash);
      expect(result.parsedCard.info.balanceFen, isNull);
      expect(result.parsedCard.info.applicationSerial, isNull);
      expect(
        result.applications.where((a) => a.confirmed).map((a) => a.appId),
        ['tuCash'],
      );
      expect(result.applications.singleApp('tuCash').recordCount, 1);
      _expectNoBankCommands(link);
    },
  );

  test(
    'Truncated first response stops the session and preserves probe states',
    () async {
      var calls = 0;
      final scan = await LocalCardReader((_) async {
        calls++;
        return [0x90];
      }).scan();
      expect(calls, 1);
      expect(scan.result, isNull);
      expect(scan.terminalError, isNotNull);
      expect(
        scan.applications.first.transportFailure?.kind,
        TransportFailureKind.malformedFrame,
      );
      expect(scan.applications.skip(1).every((a) => !a.probed), isTrue);
    },
  );

  // MF returns a PPSE directory. Both transport AIDs are listed, but some
  // chips will not leave electronic cash via a subsequent MF selection.
  const dualDirectory =
      '6F49840E325041592E5359532E4444463031A537BF0C34'
      '61194F08A000000632010106500A4D4F545F545F43415348870101'
      '61174F08A00000063201010550084D4F545F545F4550870102';
  const walletSelect = '00A4040008A00000063201010500';
  const walletWithoutLe = '00A4040008A000000632010105';
  for (final accepted in [true, false]) {
    test('仅首次 MF 分段返回完整目录时保留钱包重试依据，接受无 Le=$accepted', () async {
      final link = _ChipLink(tuPresent: accepted, cashPresent: true);
      final sent = link.sent;
      var first = true;
      final scan = await link.intercept((hex) {
        if (first && hex == '00A40000023F00') {
          first = false;
          return [
            ...fromHex(dualDirectory.substring(0, dualDirectory.length - 32)),
            0x61,
            0x10,
          ];
        }
        if (hex == '00C0000010') {
          return okHex(dualDirectory.substring(dualDirectory.length - 32));
        }
        if (hex == walletSelect) return [0x6A, 0x82];
        if (hex.startsWith('80A4040008${_ChipLink._tuAid}')) {
          return [0x6E, 0];
        }
        return null;
      }).scan();

      expect(
        sent,
        containsAllInOrder([
          '00A40000023F00',
          '00C0000010',
          walletSelect,
          walletWithoutLe,
          _cashSelect,
          _cashRecord,
        ]),
      );
      final wallet = scan.applications.singleApp('tu');
      expect(wallet.listedWalletRejected, !accepted);
      expect(wallet.balanceFen, accepted ? 10000 : null);
      expect(
        scan.result!.parsedCard.parserId,
        accepted ? CardParserIds.tunion : CardParserIds.tunionCash,
      );
      _expectNoBankCommands(link);
    });
  }

  test('地方应用的 MF 声明仅在本次读取有效，拒绝响应和其他文件不能替代目录', () async {
    var advertise = true;
    var local = false;
    final link = _ChipLink(tuPresent: false, cashPresent: true);
    final reader = link.intercept((hex) {
      if (hex == '00A4040008535A504B5F5A5959') {
        local = true;
        return [0x90, 0];
      }
      if (local && hex == '00A40000023F00') {
        local = false;
        if (advertise) return okHex(dualDirectory);
        return [...fromHex(dualDirectory), 0x6A, 0x82];
      }
      if (hex == '00A40400094150312E5748435443') {
        return okHex(dualDirectory);
      }
      return null;
    });
    for (final available in [true, false]) {
      advertise = available;
      link.commands.clear();
      final scan = await reader.scan();
      final wallet = scan.applications.singleApp('tu');
      expect(wallet.listedWalletRejected, available);
      expect(link.commands.contains(walletWithoutLe), available);
      _expectNoBankCommands(link);
    }
  });

  for (final noLe in [false, true]) {
    test('扬州双应用目录在现金锁定前读出钱包卡号、余额和行程，无 Le=$noLe', () async {
      final link = _ChipLink(
        cashPresent: true,
        cashFci: '6F148408A000000632010106A508BF0C059F4D020B0A',
      );
      final sent = <String>[];
      final result = (await LocalCardReader((apdu) async {
        final command = toHex(apdu);
        sent.add(command);
        if (link.selected == 'tuCash') {
          if (command == _cashRecord) return [0x6A, 0x83];
          if (command.startsWith('00A40000023F00')) return [0x6A, 0x86];
          if (command.contains(_ChipLink._tuAid)) {
            return apdu.first == 0 ? [0x6A, 0x82] : [0x6E, 0x00];
          }
        }
        if (command.startsWith('00A40000023F00')) {
          link.selected = null;
          return okHex(dualDirectory);
        }
        if (noLe && command == walletSelect) return [0x6A, 0x82];
        return link.call(apdu);
      }).read())!;
      final card = result.parsedCard;
      expect(card.parserId, CardParserIds.tunion);
      expect(card.info.displayCardNumber, _ChipLink._serial.substring(1));
      expect(card.info.balanceFen, 10000);
      expect(card.transactions.single.amountFen, 200);
      expect(result.readResult.trips.single.balanceDelta, -200);
      expect(
        sent,
        containsAllInOrder([
          walletSelect,
          if (noLe) walletWithoutLe,
          '00B0950000',
          '805C000204',
          '00B201C500',
          _cashSelect,
          _cashFormat,
          _cashRecord,
        ]),
      );
      expect(sent.where((c) => c == _cashSelect), hasLength(1));
      expect(sent, isNot(contains(_secondCashRecord)));
      final cash = result.applications.singleApp('tuCash');
      expect(cash.confirmed, isTrue);
      expect(cash.recordCount, 0);
      _expectNoBankCommands(link);
    });
  }

  for (final loseTag in [false, true]) {
    test('已声明的电子现金只能从 MF 选择，钱包读完后尝试复位，断场=$loseTag', () async {
      final link = _ChipLink(cashPresent: true);
      final sent = link.sent;
      final scan = await link.intercept((command) {
        if (command == _ChipLink._mf) {
          if (loseTag && link.selected == 'tu') {
            throw _tagLost;
          }
          link.selected = null;
          return okHex(dualDirectory);
        }
        if (link.selected == 'tu' && command == _cashSelect) {
          return [0x6A, 0x82];
        }
        return null;
      }).scan();

      expect(
        sent,
        containsAllInOrder([
          walletSelect,
          '00B201C500',
          '00B201F400',
          _cashSelect,
          _ChipLink._mf,
          if (!loseTag) ...[_cashSelect, _cashFormat, _cashRecord],
        ]),
      );
      final wallet = scan.result!.parsedCard;
      expect(wallet.info.balanceFen, 10000);
      expect(wallet.transactions.single.amountFen, 200);
      final cash = scan.applications.singleApp('tuCash');
      if (loseTag) {
        expect(sent.last, _ChipLink._mf);
        expect(cash.transportFailure?.kind, TransportFailureKind.tagLost);
        expect(scan.terminalError, isNotNull);
      } else {
        expect((cash.payload as TUnionCashLog).records.single.amountFen, 180);
        expect(scan.terminalError, isNull);
      }
      _expectNoBankCommands(link);
    });
  }

  test('现金未声明、拒绝访问或续帧失败时不重复选卡', () async {
    for (final (directory, status) in [
      ('', '6A82'),
      (
        dualDirectory.replaceFirst(
          '4F08A000000632010106',
          '5008A000000632010106',
        ),
        '6A82',
      ),
      (dualDirectory, '6982'),
      (dualDirectory, '6101'),
    ]) {
      final link = _ChipLink();
      final sent = link.sent;
      final scan = await link.intercept((command) {
        if (command == _ChipLink._mf) return okHex(directory);
        if (command == _cashSelect) return fromHex(status);
        if (command == '00C0000001') return [0x6A, 0x82];
        return null;
      }).scan();
      expect(sent.skip(sent.indexOf(_cashSelect)), [
        _cashSelect,
        if (status == '6101') '00C0000001',
      ]);
      expect(scan.result!.parsedCard.info.balanceFen, 10000);
      expect(scan.applications.last.confirmed, isFalse);
      _expectNoBankCommands(link);
    }
  });

  test('双应用钱包已读完后现金日志断场，保留钱包和中断证据', () async {
    final link = _ChipLink(
      cashPresent: true,
      cashFci: '6F148408A000000632010106A508BF0C059F4D020B0A',
      interruptCash: true,
    );
    final scan = await link.directory(dualDirectory).scan();
    final wallet = scan.result!.parsedCard;
    expect(wallet.info.applicationSerial, _ChipLink._serial);
    expect(wallet.info.balanceFen, 10000);
    expect(wallet.transactions.single.amountFen, 200);
    final cash = scan.applications.singleApp('tuCash');
    expect(cash.state, ApplicationProbeState.partial);
    expect(cash.transportFailure?.kind, TransportFailureKind.tagLost);
    expect(scan.terminalError, isNotNull);
    expect(link.commands.last, _secondCashRecord);
  });

  test('钱包无 Le 选择后的 6Cxx 修正 GET RESPONSE，保留完整应用名', () async {
    final link = _ChipLink(cashPresent: true);
    final sent = link.sent;
    final scan = await link.intercept((hex) {
      if (hex == walletSelect) return [0x67, 0];
      if (hex == walletWithoutLe) return fromHex('6F0A84086110');
      if (hex == '00C0000010') return [0x6C, 8];
      if (hex == '00C0000008') {
        link.selected = 'tu';
        return okHex(_ChipLink._tuAid);
      }
      if (hex.contains(_ChipLink._tuAid)) return [0x6E, 0];
      return null;
    }).scan();
    expect(sent.skip(sent.indexOf(walletSelect)).take(5), [
      walletSelect,
      walletWithoutLe,
      '00C0000010',
      '00C0000008',
      '00B0950000',
    ]);
    final wallet = scan.applications.singleApp('tu');
    expect(wallet.observations['SELECT FCI'], '6F0A8408${_ChipLink._tuAid}');
    expect(wallet.balanceFen, 10000);
    expect(scan.applications.last.recordCount, 1);
    _expectNoBankCommands(link);
  });

  test('钱包选择的续帧拒绝不触发无 Le 重选', () async {
    for (final status in ['6700', '6A86', '6A82']) {
      final link = _ChipLink(tuPresent: false, cashPresent: true);
      final scan = await link.intercept((hex) {
        if (hex == _ChipLink._mf) return okHex(dualDirectory);
        if (hex == walletSelect) return [0x61, 8];
        if (hex == '00C0000008') return fromHex(status);
        if (hex.startsWith('80A4040008${_ChipLink._tuAid}')) {
          return [0x6E, 0];
        }
        return null;
      }).scan();
      expect(link.commands, isNot(contains(walletWithoutLe)));
      expect(scan.applications.last.recordCount, 1);
      _expectNoBankCommands(link);
    }
  });

  test('现金应用及回退 MF 选择收到长度或参数拒绝时只省略 Le', () async {
    for (final fromMf in [true, false]) {
      const noLeCash = '00A4040008A000000632010106';
      final link = _ChipLink(cashPresent: true);
      final sent = link.sent;
      final scan = await link.intercept((command) {
        if (command == _ChipLink._mf) {
          if (link.selected == 'tu') return [0x6A, 0x86];
          return okHex(dualDirectory);
        }
        if (link.selected == 'tu' && command == '00A40000023F00') {
          link.selected = null;
          return okHex(dualDirectory);
        }
        if (command == _cashSelect) {
          if (fromMf && link.selected == 'tu') return [0x6A, 0x82];
          return [0x67, 0];
        }
        if (command == noLeCash) {
          link.selected = 'tuCash';
          return okHex(link.cashFci);
        }
        return null;
      }).scan();
      expect(sent.skip(sent.indexOf(_cashSelect)), [
        _cashSelect,
        if (fromMf) ...[_ChipLink._mf, '00A40000023F00', _cashSelect],
        noLeCash,
        _cashFormat,
        _cashRecord,
      ]);
      expect(scan.result!.parsedCard.info.balanceFen, 10000);
      expect(scan.applications.last.recordCount, 1);
      _expectNoBankCommands(link);
    }
  });

  test('现金无 Le 选择不能借用钱包 FCI，续帧中断保留完整钱包', () async {
    for (final lost in [false, true]) {
      final link = _ChipLink(cashPresent: true);
      final sent = link.sent;
      final scan = await link.intercept((hex) {
        if (hex == _cashSelect) return [0x6A, 0x86];
        if (hex == '00A4040008A000000632010106') return [0x61, 0x16];
        if (hex == '00C0000016') {
          if (lost) {
            throw _tagLost;
          }
          return okHex(
            link.cashFci.replaceFirst('A000000632010106', _ChipLink._tuAid),
          );
        }
        return null;
      }).scan();
      expect(sent.last, '00C0000016');
      expect(sent, isNot(contains(_cashFormat)));
      expect(scan.result!.parsedCard.info.balanceFen, 10000);
      expect(scan.result!.parsedCard.transactions.single.amountFen, 200);
      expect(scan.applications.last.confirmed, isFalse);
      expect(scan.terminalError != null, lost);
      _expectNoBankCommands(link);
    }
  });

  test('CU 探测后 MF 报 6A86，按无 Le 复位再选钱包，最后探测现金', () async {
    final link = _ChipLink(cashPresent: true);
    final sent = link.sent;
    final result = (await link.intercept((hex) {
      if (link.cuSelects > 0) {
        if (hex == _ChipLink._mf) return [0x6A, 0x86];
        if (hex == '00A40000023F00') {
          link.selected = null;
          return okHex(dualDirectory);
        }
      }
      if (hex == walletSelect) return [0x6A, 0x82];
      return null;
    }).read())!;
    expect(
      sent,
      containsAllInOrder([
        _ChipLink._mf,
        '00A40000023F00',
        walletSelect,
        walletWithoutLe,
        '00B0950000',
        _cashSelect,
      ]),
    );
    expect(result.parsedCard.info.applicationSerial, _ChipLink._serial);
    expect(result.parsedCard.info.balanceFen, 10000);
    expect(result.parsedCard.transactions.single.amountFen, 200);
    _expectNoBankCommands(link);
  });

  test('双应用目录不能代替钱包确认，钱包未确认时保留独立现金流水', () async {
    for (final wrongFci in [true, false]) {
      final link = _ChipLink(cashPresent: true, tuPresent: false);
      final scan = await link.intercept((hex) {
        if (hex == _ChipLink._mf) return okHex(dualDirectory);
        if (wrongFci && hex.contains(_ChipLink._tuAid)) {
          return okHex(link.cashFci);
        }
        return null;
      }).scan();
      final card = scan.result!.parsedCard;
      expect(card.parserId, CardParserIds.tunionCash);
      expect(card.info.applicationSerial, isNull);
      expect(card.info.balanceFen, isNull);
      expect(card.transactions, isEmpty);
      final wallet = scan.applications.singleApp('tu');
      expect(wallet.confirmed, isFalse);
      expect(wallet.listedWalletRejected, isTrue);
      expect(
        ApplicationEvidence.tryParse(wallet.toJson())!.listedWalletRejected,
        isTrue,
      );
      expect(scan.applications.singleApp('tuCash').recordCount, 1);
      expect(link.commands, isNot(contains('805C000204')));
      _expectNoBankCommands(link);
    }
  });

  test('优先读取双应用钱包时移卡，保留已确认的身份且不再选择现金', () async {
    final link = _ChipLink(cashPresent: true);
    final scan = await link.intercept((hex) {
      if (hex == _ChipLink._mf) return okHex(dualDirectory);
      if (link.selected == 'tu' && hex == '805C000204') {
        throw _tagLost;
      }
      return null;
    }).scan();
    expect(scan.result!.parsedCard.info.applicationSerial, _ChipLink._serial);
    expect(scan.result!.parsedCard.info.balanceFen, isNull);
    expect(scan.applications.singleApp('tuCash').probed, isFalse);
    expect(link.commands, isNot(contains(_cashSelect)));
  });

  test('目录截断或钱包 AID 只在标签中出现时仍先选钱包，不额外重试未声明的应用', () async {
    for (final raw in [
      dualDirectory.substring(0, dualDirectory.length - 2),
      dualDirectory.replaceFirst(
        '4F08A000000632010105',
        '5008A000000632010105',
      ),
      dualDirectory.replaceFirst('32504159', '31504159'),
    ]) {
      final link = _ChipLink(cashPresent: true, tuPresent: false);
      await link.directory(raw).scan();
      expect(link.commands, containsAllInOrder([walletSelect, _cashSelect]));
      expect(link.commands, isNot(contains(walletWithoutLe)));
      _expectNoBankCommands(link);
    }
  });

  test('TU reads the known transit cash log AID directly', () async {
    final link = _ChipLink(cashPresent: true);
    final outcome = (await LocalCardReader(link.call).read())!;

    expect(outcome.parsedCard.transactions.single.amountFen, 200);
    final cash = outcome.applications.singleApp('tuCash');
    expect(cash.confirmed, isTrue);
    expect(cash.recordCount, 1);
    final restored = ApplicationEvidence.tryParse(cash.toJson())!;
    final record = (restored.payload as TUnionCashLog).records.single;
    expect(record.amountFen, 180);
    expect(record.time, DateTime(2026, 11, 14, 20, 38, 1));
    expect(
      cash.toJson()['payload']['records'].single,
      containsPair('amountFen', 180),
    );
    expect(
      link.commands,
      containsAllInOrder([_cashSelect, _cashFormat, _cashRecord]),
    );
    _expectNoBankCommands(link);
    expect(link.commands.where((c) => c == _cashSelect), hasLength(1));
  });

  test(
    'Incomplete TU cash log format keeps raw records and the TU wallet',
    () async {
      final link = _ChipLink(
        cashPresent: true,
        cashFormat: '9F4F039F0206',
        cashFci: '6F118408A000000632010106A5059F4D020B01',
      );
      final outcome = (await LocalCardReader(link.call).read())!;
      expect(outcome.parsedCard.transactions, hasLength(1));
      final cash = outcome.applications.singleApp('tuCash');
      final records = cash.toJson()['payload']['records'] as List;
      expect(records.single['rawHex'], isNotEmpty);
      expect(records.single['amountFen'], isNull);
      expect(records.single['time'], isNull);
      expect(link.pseSelects, 0);
    },
  );

  test('TU with a bank application still reads the transit cash log', () async {
    final link = _ChipLink(cashPresent: true, bankInPse: true);
    final result = (await LocalCardReader(link.call).read())!;

    expect(result.parsedCard.parserId, CardParserIds.tunion);
    expect(result.applications.any((app) => app.appId == 'bank'), isFalse);
    expect(result.applications.singleApp('tuCash').confirmed, isTrue);
    expect(
      link.commands,
      containsAllInOrder([_cashSelect, _cashFormat, _cashRecord]),
    );
    _expectNoBankCommands(link);
  });

  test(
    'Terminal loss during TU cash read preserves its prefix and stops I/O',
    () async {
      final link = _ChipLink(
        tuPresent: false,
        cashPresent: true,
        bankInPse: true,
        cashFci: '6F148408A000000632010106A508BF0C059F4D020B02',
        interruptCash: true,
      );
      final scan = await LocalCardReader(link.call).scan();
      final cash = scan.applications.singleApp('tuCash');
      expect(cash.state, ApplicationProbeState.partial);
      expect(cash.transportFailure?.kind, TransportFailureKind.tagLost);
      expect((cash.payload as TUnionCashLog).records.single.amountFen, 180);
      expect(scan.result!.parsedCard.parserId, CardParserIds.tunionCash);
      expect(
        scan.applications.singleApp('tu').state,
        ApplicationProbeState.selectRejected,
      );
      expect(link.commands.last, _secondCashRecord);
      _expectNoBankCommands(link);
    },
  );

  for (final length in [15, 19, 20]) {
    test('TU 身份文件返回 $length 字节时只接受完整序列号', () async {
      final public = _ChipLink._tuPublic.substring(0, length * 2);
      final link = _ChipLink(tuPublic: public);
      final result = (await LocalCardReader(link.call).scan()).result!;
      final tu = result.applications.firstWhere((app) => app.appId == 'tu');
      expect(tu.confirmed, isTrue);
      expect(tu.observations['SFI 0x15'], public);
      if (length < 20) {
        expect(tu.cardNumber, isNull);
        expect(result.parsedCard.info.applicationSerial, isNull);
        expect(tu.state, ApplicationProbeState.confirmed);
      } else {
        expect(result.parsedCard.info.applicationSerial, _ChipLink._serial);
        expect(tu.state, ApplicationProbeState.readSucceeded);
      }
    });
  }

  test('交通联合钱包保留夏令时跳时内的卡面民用时刻', () async {
    final row = '${_tuFare.substring(0, 32)}20260308023000';
    final result = (await _ChipLink().walletRecords(bulk: '7017$row').read())!;
    final tx = result.parsedCard.transactions.single;
    expect(
      [tx.time.year, tx.time.month, tx.time.day, tx.time.hour, tx.time.minute],
      [2026, 3, 8, 2, 30],
    );
    expect(tx.wallClockUsesUtcCarrier, DateTime(2026, 3, 8, 2, 30).hour != 2);
  });

  final firstFare = '7017${_tuFare.substring(4)}';
  final secondFare = '7016${_tuFare.substring(4)}';
  for (final (name, bulk, prefix, expected) in [
    ('平铺整笔和残尾', true, '${firstFare}0011', [firstFare]),
    ('合装模板内的完整扣款', true, '7045$firstFare$secondFare', [firstFare, secondFare]),
    ('不足一笔', true, _tuFare.substring(0, 44), <String>[]),
    ('第 2 槽已收整笔', false, secondFare, [firstFare, secondFare]),
    ('第 2 槽回卷', false, firstFare, [firstFare]),
  ]) {
    test('TU 0x18 GET RESPONSE 断场保留已核实交易，$name', () async {
      final link = _ChipLink(cashPresent: true);
      final sent = <String>[];
      final secondFrameBytes = prefix.length ~/ 2 - 6;
      final scan = await LocalCardReader((command) async {
        final hex = toHex(command);
        sent.add(hex);
        if (link.selected == 'tu') {
          if (!bulk && hex == '00B201C500') return okHex(firstFare);
          if (hex == (bulk ? '00B201C500' : '00B202C400')) {
            return [
              ...fromHex(prefix.substring(0, 12)),
              0x61,
              secondFrameBytes,
            ];
          }
          if (command[1] == 0xC0 && command[4] == secondFrameBytes) {
            return fromHex('${prefix.substring(12)}6117');
          }
          if (hex == '00C0000017') {
            throw _tagLost;
          }
        }
        return link.call(command);
      }).scan();
      expect(sent.last, '00C0000017');
      final card = scan.result!.parsedCard;
      expect(card.info.balanceFen, 10000);
      expect(card.transactions.map((r) => r.rawHex), expected);
      expect(card.transactions.map((r) => r.recordNumber), [
        for (var i = 1; i <= expected.length; i++) i,
      ]);
      expect(card.transactionFileObserved, !bulk);
      final tu = scan.applications.singleApp('tu');
      expect(tu.observations.values, contains(prefix));
      expect(tu.recordCount, expected.length);
      expect(tu.transportFailure?.kind, TransportFailureKind.tagLost);
      expect(scan.applications.last.probed, isFalse);
      expect(sent, isNot(contains(_cashSelect)));
    });
  }

  for (final (name, bulk, individual, expectedSlots) in [
    ('平铺流水', '$firstFare$secondFare', <int, String>{}, [3]),
    ('逐槽返回多笔', null, {1: '$firstFare$secondFare'}, [1, 3]),
    (
      '平铺流水及残缺尾槽',
      '$firstFare${secondFare.substring(0, 4)}',
      {2: secondFare},
      [2, 3],
    ),
    ('全文件模板', '702E$firstFare$secondFare', <int, String>{}, [3]),
    for (final bytes in [21, 22])
      (
        '首条不足 23 字节时从头补读 ($bytes)',
        '702E${firstFare.substring(0, bytes * 2)}',
        {1: firstFare, 2: secondFare},
        [1, 2, 3],
      ),
    (
      '首个合装模板尾槽差一字节',
      '702E$firstFare${secondFare.substring(0, 44)}',
      {2: secondFare},
      [2, 3],
    ),
    (
      '长模板只返回两条及一段尾部',
      '7081E6$firstFare${secondFare}0011',
      <int, String>{},
      [3],
    ),
    (
      '逐槽返回截断合装模板',
      null,
      {1: '7045$firstFare${secondFare.substring(0, 44)}', 2: secondFare},
      [1, 2, 3],
    ),
    ('连续单笔模板', '7017${firstFare}7017$secondFare', <int, String>{}, [3]),
    (
      '连续模板及残缺尾槽',
      '7017${firstFare}7017${secondFare.substring(0, 44)}',
      {2: secondFare},
      [2, 3],
    ),
  ]) {
    test('TU 0x18 $name 保留 0x7017 流水及物理记录号', () async {
      final slots = <int>[];
      final result = (await _ChipLink()
          .walletRecords(bulk: bulk, rows: individual, slots: slots)
          .read())!;
      final fares = result.parsedCard.transactions;
      expect(fares.map((r) => r.rawHex), [firstFare, secondFare]);
      expect(fares.map((r) => r.recordNumber), [1, 2]);
      expect(slots, expectedSlots);
    });
  }

  for (final sequence in ['7017', '702E', '7045', '7016']) {
    test('TU 0x18 逐槽返回的坏时钟不截断后续扣款，首槽序号 $sequence', () async {
      final bad = '$sequence${_tuFare.substring(4, 32)}20240231083000';
      final slots = <int>[];
      final result = (await _ChipLink()
          .walletRecords(rows: {1: bad, 2: secondFare}, slots: slots)
          .read())!;
      expect(slots, [1, 2, 3]);
      final fare = result.parsedCard.transactions.single;
      expect(fare.recordNumber, 2);
      expect(fare.amountFen, 200);
      expect(fare.rawHex, secondFare);
      expect(result.readResult.trips.single.balanceDelta, -200);
    });
  }

  for (final short in [
    '70',
    _tuFare.substring(0, 44),
    '7017${_tuFare.substring(0, 44)}',
    '708117${_tuFare.substring(0, 44)}',
  ]) {
    test('TU 0x18 逐槽短读 ${short.length ~/ 2} 字节保留原文并读取下一槽', () async {
      final link = _ChipLink(cashPresent: true);
      final slots = <int>[];
      final scan = await link
          .walletRecords(
            bulk: firstFare,
            rows: {2: short, 3: secondFare},
            slots: slots,
            emptyTail: true,
          )
          .scan();
      final card = scan.result!.parsedCard;
      expect(slots, [2, 3, 4]);
      expect(card.transactions.map((row) => row.rawHex), [
        firstFare,
        secondFare,
      ]);
      expect(card.transactions.map((row) => row.recordNumber), [1, 3]);
      final wallet = scan.applications.singleApp('tu');
      expect(wallet.observations['SFI 0x18 #2'], short);
      expect(wallet.state, ApplicationProbeState.partial);
      expect(wallet.notes.join(), contains('第 2 槽'));
      expect(wallet.balanceFen, 10000);
      expect(scan.applications.last.recordCount, 1);
      _expectNoBankCommands(link);
    });
  }

  test('TU 0x18 短槽后的移卡不覆盖余额，不推断文件为空', () async {
    final link = _ChipLink(cashPresent: true);
    final scan = await link.intercept((hex) {
      if (link.selected == 'tu') {
        switch (hex) {
          case '00B201C500':
            return [0x6A, 0x83];
          case '00B201C400':
            return okHex('001100');
          case '00B202C400':
            throw _tagLost;
        }
      }
      return null;
    }).scan();
    final card = scan.result!.parsedCard;
    expect(scan.terminalError, isNotNull);
    expect(card.info.balanceFen, 10000);
    expect(card.transactions, isEmpty);
    expect(card.transactionFileObserved, isFalse);
    final wallet = scan.applications.singleApp('tu');
    expect(wallet.observations['SFI 0x18 #1'], '001100');
    expect(wallet.transportFailure?.kind, TransportFailureKind.tagLost);
    expect(scan.applications.last.probed, isFalse);
    expect(link.commands, isNot(contains(_cashSelect)));
  });

  test('TU 0x18 单槽截断模板不能单独证明文件已完整读取', () async {
    final slots = <int>[];
    final result = (await _ChipLink()
        .walletRecords(
          rows: {1: '7017${_tuFare.substring(0, 42)}'},
          slots: slots,
        )
        .read())!;
    expect(slots, [1, 2]);
    expect(result.parsedCard.transactionFileObserved, isFalse);
    expect(result.parsedCard.transactions, isEmpty);
  });

  test('TU 0x18 逐槽仍有两种有效对齐时保留歧义原文并继续探测后续扣款', () async {
    const body = '0001000000000000C80612345620240520201215083000';
    for (final length in ['17', '2E']) {
      final ambiguous = '7081$length$body';
      final slots = <int>[];
      final scan = await _ChipLink(cashPresent: true)
          .walletRecords(
            bulk: ambiguous,
            rows: {1: ambiguous, 2: secondFare},
            slots: slots,
          )
          .scan();
      expect(slots, [1, 2, 3]);
      final card = scan.result!.parsedCard;
      expect(card.transactions.single.rawHex, secondFare);
      expect(card.transactions.single.recordNumber, 2);
      expect(card.transactionFileObserved, isTrue);
      final wallet = scan.applications.singleApp('tu');
      expect(wallet.observations['SFI 0x18 #1'], ambiguous);
      expect(wallet.state, ApplicationProbeState.partial);
      expect(wallet.notes.join(), contains('第 1 槽'));
      expect(scan.applications.last.recordCount, 1);
    }
  });

  test('TU 0x18 两种对齐都能解码时逐槽核对', () async {
    // At offset 0 the clock is 2024-05-20 20:12:15. At offset 3 it
    // is 2020-12-15 08:30:00, inside an apparent long-form 70 template.
    const body = '0001000000000000C80612345620240520201215083000';
    for (final length in ['17', '2E']) {
      final ambiguous = '7081$length$body';
      final firstSlot = ambiguous.substring(0, 46);
      for (final single in [firstSlot, ambiguous]) {
        final card = (await _ChipLink().tuFiles({
          '00B201C500': ambiguous,
          '00B201C400': single,
        }).read())!.parsedCard;
        expect(card.transactions.map((r) => r.rawHex), [
          if (single == firstSlot) firstSlot,
        ]);
        expect(card.transactionFileObserved, single == firstSlot);
      }
    }
  });

  Future<ParsedCard> probeFile(
    String command,
    String data, {
    Map<String, String> more = const {},
  }) async {
    var files = 0;
    final link = _ChipLink();
    final result = (await link.intercept((hex) {
      if (link.selected != 'tu') return null;
      if (hex == command) {
        files++;
        return okHex(data);
      }
      final row = more[hex];
      return row == null ? null : okHex(row);
    }).read())!;
    expect(files, 1);
    expect(
      result.applications.where((app) => app.confirmed).map((a) => a.appId),
      contains('tu'),
    );
    return result.parsedCard;
  }

  Future<ParsedCard> probeCycleFile(
    String hex, {
    List<String> slots = const [],
    String? application,
    String? wallet,
  }) => probeFile(
    '00B201F500',
    hex,
    more: {
      '00B201C500': ?wallet,
      '00B201D500': ?application,
      for (final (i, slot) in slots.indexed) '00B2${hexByte(i + 1)}F400': slot,
    },
  );

  String cycleRecord(String second) =>
      '0400003000890003400108001900300000000001F400000E01'
      '202412291417${second}100001011000FFFFFFFF000000000000';

  Future<ParsedCard> probeRailExit(String cycleCity, String railCity) {
    final rail = List<int>.filled(85, 0)
      ..[0] = 2
      ..setRange(0x03, 0x05, fromHex(railCity))
      ..setRange(0x1D, 0x25, fromHex('0000000000000034'))
      ..setRange(0x2D, 0x35, fromHex('0000123456789012'))
      ..setRange(0x3C, 0x43, fromHex('20240501083000'))
      ..[0x48] = 0x12
      ..[0x54] = 200;
    return probeCycleFile(
      '0400001234567890120108001900300000000000C800000E01'
      '20240501083000${cycleCity}01011000FFFFFFFF000000000000',
      application: '7055${toHex(rail)}',
    );
  }

  CardSessionSnapshot snapshotOf(
    ScanPresentation view, {
    String id = 'tu-rail',
    DateTime? capturedAt,
  }) {
    final archive = ArchiveController(CardRepository(testDatabase()));
    addTearDown(archive.dispose);
    archive.stage(view, id, capturedAt ?? DateTime.utc(2026, 12, 27), const []);
    return CardSessionSnapshot.decode(archive.pending!.sessionDataJson!)!;
  }

  KnowledgeBase terminalKnowledge(
    Map<String, String> cities, {
    List<Map<String, Object>> rules = const [],
    TuLookupService? lookup,
    StationCodeTable stations = StationCodeTable.empty,
  }) => KnowledgeBase(
    cities: CityTable.fromInfos([
      for (final city in cities.entries)
        CityInfo(code: city.key, name: city.value),
    ]),
    issuers: IssuerTable.fromJson(const {}),
    terminalRules: TerminalRuleSet.fromJson(rules),
    tuLookup: lookup,
    stationCodes: stations,
  );

  Map<String, Object> prefixRule(
    String id,
    String prefix, {
    List<int>? line,
    List<int>? station,
  }) => {
    'id': id,
    'match': {'terminalPrefix': prefix},
    'layout': {
      'cityCode': [0, 4],
      'lineCode': ?line,
      'stationCode': ?station,
    },
  };

  StationCodeTable liveStations(TuStationRepository source) =>
      StationCodeTable.empty.withLive(TuRegionLiveSource(source));
  for (final cycleCity in ['0000', 'FFFF']) {
    test('TU 过程城市为 $cycleCity 时采用同笔轨道应用受理地，保留原始城市码', () async {
      final card = await probeRailExit(cycleCity, '1610');
      final db = tuScenario((data) {
        data.add('1610', '123456789012', 'M0.n0.a', '受理地线', '受理地站');
      });
      addTearDown(db.close);
      final knowledge = terminalKnowledge(
        {'1610': '受理地', '1234': '终端前缀城市'},
        rules: [prefixRule('conflicting-terminal-city', '1234')],
        lookup: TuLookupService(TuStationRepository(db)),
      );
      final view = ScanPresentation(TransitReadOutcome(card), knowledge);
      expect(view.railTransitRecord!.exitCityCode, '1610');
      final snapshot = snapshotOf(view);
      for (final trip in [view.analysis!.trips.single, snapshot.trips.single]) {
        expect(trip.matchedProcessTrip!.cityCode, cycleCity);
        expect(trip.cityCode, '1610');
        expect(trip.cityName, '受理地');
        expect(trip.location, isNull);
        expect(trip.lineLabel, '受理地线');
        expect(trip.stationLabel, '受理地站');
      }
    });
  }

  for (final railCity in ['1000', '1610']) {
    test('TU 过程记录只用同城轨道应用补站，应用城市=$railCity', () async {
      final card = await probeRailExit('1000', railCity);
      final db = tuScenario((data) {
        data.add(railCity, '${railCity}1234', 'M0.i0.a', '应用线', '应用站');
      });
      addTearDown(db.close);
      final knowledge = terminalKnowledge({
        '1000': '过程城市',
        '1610': '应用城市',
      }, stations: liveStations(TuStationRepository(db)));
      final view = ScanPresentation(TransitReadOutcome(card), knowledge);
      final snapshot = snapshotOf(view);
      expect(view.railTransitRecord!.exitCityCode, railCity);
      expect(snapshot.rails.single.exitCityCode, railCity);
      for (final trip in [view.analysis!.trips.single, snapshot.trips.single]) {
        expect(trip.cityCode, '1000');
        expect(trip.cityName, '过程城市');
        expect(trip.displayApplicationKey, isNotNull);
        expect(trip.matchedProcessTrip!.cityCode, '1000');
        expect(trip.stationLabel, railCity == '1000' ? '应用站' : null);
        expect(trip.lineLabel, railCity == '1000' ? '应用线' : null);
      }
    });
  }

  for (final (embedded, covered, line, station) in [
    ('6510', true, '受理地线', '受理地站'),
    ('6510', false, null, null),
    ('0000', true, '发卡地线', '发卡地站'),
    (null, true, '发卡地线', '发卡地站'),
  ]) {
    test('TU 无过程记录时完整终端按已核实城市查表 城市=$embedded 受理地资料=$covered', () async {
      final terminal = "${embedded ?? '6510'}12345678";
      final raw = '0001000000000000C809${terminal}20240501083000';
      final result = (await _ChipLink().tuFiles({
        '00B0970000': "${'00' * 6}1610${'00' * 52}",
        '00B201C500': raw,
      }).read())!;
      final db = tuScenario((data) {
        data.add('1610', terminal, 'M0.n0.a', '发卡地线', '发卡地站');
        if (covered) {
          data.add('6510', terminal, 'M0.b.a', '受理地线', '受理地站');
        }
      });
      addTearDown(db.close);
      final knowledge = terminalKnowledge(
        {'1610': '发卡地', '6510': '受理地'},
        rules: [if (embedded != null) prefixRule('explicit-city', embedded)],
        lookup: TuLookupService(TuStationRepository(db)),
      );
      final view = ScanPresentation(
        TransitReadOutcome(
          result.parsedCard,
          applications: result.applications,
        ),
        knowledge,
      );
      expect(view.cardCityCode, '1610');
      expect(view.transitProcessRecords, isEmpty);
      final saved = snapshotOf(view);
      for (final trip in [view.analysis!.trips.single, saved.trips.single]) {
        expect(trip.cityCode, embedded == '6510' ? '6510' : null);
        expect(trip.lineLabel, line);
        expect(trip.stationLabel, station);
        expect(trip.terminalId, terminal);
        expect(trip.rawHex, raw);
      }
    });
  }

  Future<ScanPresentation> readTerminal(
    String raw,
    KnowledgeBase knowledge,
  ) async {
    final result = (await _ChipLink().tuFiles({'00B201C500': raw}).read())!;
    return ScanPresentation(
      TransitReadOutcome(result.parsedCard, applications: result.applications),
      knowledge,
    );
  }

  for (final (city, field) in [('1610', 'M0.n0.a'), ('3370', 'M0.C.b')]) {
    test('TU 双字段终端 $field 不把三字段附加值的类型、线路当作线路、站名', () async {
      final terminal = '${city}12345678';
      const extra = '["轨道","错位线路","错位站名"]';
      final db = tuScenario((data) {
        data.add(city, terminal, field, '独立线路', '独立站名', rawValueJson: extra);
      });
      addTearDown(db.close);
      final lookup = TuLookupService(TuStationRepository(db));
      final view = await readTerminal(
        '0001000000000000C809${terminal}20240501083000',
        terminalKnowledge(
          {city: '受理地'},
          rules: [prefixRule('terminal-city', city)],
          lookup: lookup,
        ),
      );
      final snapshot = snapshotOf(view);
      for (final trip in [view.analysis!.trips.single, snapshot.trips.single]) {
        expect(trip.terminalId, terminal);
        expect(trip.lineLabel, '独立线路');
        expect(trip.stationLabel, '独立站名');
      }
      final hit = lookup.resolveBasic(city: city, terminal: terminal);
      expect(hit.entry!.rawValueJson, extra);
    });
  }

  for (final hasSlicedStation in [true, false]) {
    test('TU 异地终端整号和分段都命中时线路与车站使用同一条证据 $hasSlicedStation', () async {
      const terminal = '161012345678';
      const raw = '0001000000000000C809${terminal}20240501083000';
      final db = tuScenario((data) {
        data.add('1610', terminal, 'M0.n0.a', '完整终端线', '完整终端站');
        data.add(
          '1610',
          hasSlicedStation ? '16101234' : '12',
          'M0.i0.a',
          '分段线',
          hasSlicedStation ? '分段站' : '',
        );
      });
      addTearDown(db.close);
      final source = TuStationRepository(db);
      final knowledge = terminalKnowledge(
        {'3100': '发卡地', '1610': '受理地'},
        rules: [
          prefixRule(
            'explicit-city-and-slices',
            '1610',
            line: [4, 6],
            station: [6, 8],
          ),
        ],
        lookup: TuLookupService(source),
        stations: liveStations(source),
      );
      final view = await readTerminal(raw, knowledge);
      final saved = snapshotOf(view);
      for (final trip in [view.analysis!.trips.single, saved.trips.single]) {
        expect(trip.cityCode, '1610');
        expect(trip.terminalId, terminal);
        expect(trip.rawHex, raw);
        expect(trip.location?.stationCode, '34');
        expect(trip.stationConfidence, StationMatchConfidence.exact);
        expect(trip.lineLabel, hasSlicedStation ? '分段线' : '完整终端线');
        expect(trip.stationLabel, hasSlicedStation ? '分段站' : '完整终端站');
      }
    });
  }

  for (final (alias, cutoff, previous) in [
    (null, '2024-05-01T08:30:01', true),
    ('00020001', '2024-05-01T08:30:01', true),
    ('00020099', '2024-05-01T08:30:01', true),
    ('00020001', '2024-05-01T08:30:00', false),
    ('00020001', '2024-05-01T08:30:01Z', false),
  ]) {
    test('TU 终端分段精确命中的线路站名遵循卡内交易日期，整号别名=$alias 截点=$cutoff', () async {
      const terminal = '331000020001';
      const raw = '0001000000000000C809${terminal}20240501083000';
      final db = tuScenario((data) {
        data.add('3310', terminal, 'M0.W.a', '现线路', '现站名');
        data.add('3310', '331000020099', 'M0.W.a', '别名线路', '别名站');
        if (alias != null) {
          data.aliases.add({
            'source_field': 'M0.s.a',
            'source_key': terminal,
            'raw_value': alias,
          });
        }
        data.history.add({
          'source_field': 'M0.W.b',
          'source_key': terminal,
          'raw_value': [
            [
              {r'$date_literal': cutoff},
              '*',
              '原线路',
              '原站名',
            ],
          ],
        });
      });
      addTearDown(db.close);
      final source = TuStationRepository(db);
      final knowledge = terminalKnowledge(
        {'3310': '受理地'},
        rules: [
          prefixRule(
            'city-line-station',
            '3310',
            line: [4, 8],
            station: [8, 12],
          ),
        ],
        lookup: TuLookupService(source),
        stations: liveStations(source),
      );
      final view = await readTerminal(raw, knowledge);
      final snapshot = snapshotOf(view);
      for (final trip in [view.analysis!.trips.single, snapshot.trips.single]) {
        expect(trip.cityCode, '3310');
        expect(trip.location?.stationCode, '0001');
        expect(trip.rawHex, raw);
        expect(trip.lineLabel, previous ? '原线路' : '现线路');
        expect(trip.stationLabel, previous ? '原站名' : '现站名');
      }
    });
  }

  for (final hasCityField in [false, true]) {
    test('TU 专家终端解码区分受理城市与未写入的终端城市，含城市字段=$hasCityField', () async {
      const terminal = '123400005678';
      final card = await probeCycleFile(
        '040000${terminal}0108001900300000000000C800000E01'
        '20240501083000100001011000FFFFFFFF000000000000',
        wallet: '0001000000000000C809${terminal}20240501083000',
      );
      final view = ScanPresentation(
        TransitReadOutcome(card),
        terminalKnowledge(
          {'1000': '受理地'},
          rules: [
            {
              'id': 'rail',
              'match': {'cityCode': '1000'},
              'layout': {
                if (hasCityField) 'cityCode': [4, 8],
                'lineCode': [0, 2],
                'stationCode': [2, 4],
              },
            },
          ],
        ),
      );
      final snapshot = snapshotOf(view);
      expect(
        snapshot.trips.single.location!.cityCode,
        hasCityField ? '0000' : null,
      );
      for (final row in [
        expertTransaction(view.analysis!.trips.single),
        recoveredExpertTransactions(snapshot, null).single,
      ]) {
        expect(row.terminal, terminal);
        expect(row.location, contains('受理城市 1000（受理地）'));
        expect(row.location, isNot(contains('0000（受理地）')));
        if (hasCityField) expect(row.location, contains('终端城市码 0000'));
      }
    });
  }

  for (final withStation in [false, true]) {
    test('TU 终端未含城市字段时按本次受理城市查表，不借发卡城市的同码地点 $withStation', () async {
      const raw =
          '0400001234567890120108001900300000000000C800000E01'
          '20240501083000100001011000FFFFFFFF000000000000';
      final card = await probeCycleFile(raw);
      expect(card.info.cityCode, '3100');
      for (final cities in [
        ['3100'],
        ['1000'],
        ['1000', '3100'],
      ]) {
        final knowledge = terminalKnowledge(
          {'3100': '发卡地', '1000': '受理地'},
          rules: const [
            {
              'id': 'terminal-without-city',
              'match': {'cityCode': '1000'},
              'layout': {
                'lineCode': [0, 2],
                'stationCode': [2, 4],
              },
            },
          ],
          stations: StationCodeTable.fromDatasets([
            for (final city in cities)
              StationDataset(
                file: 'synthetic',
                cityCode: city,
                kind: 'metro',
                codes: {
                  '${city}12${withStation ? '34' : '77'}': StationCodeEntry(
                    code: '${city}12${withStation ? '34' : '77'}',
                    station: '站点$city',
                    line: '12号线$city',
                  ),
                },
              ),
          ]),
        );
        final view = ScanPresentation(TransitReadOutcome(card), knowledge);
        final trip = view.analysis!.trips.single;
        expect(trip.cityCode, '1000');
        expect(trip.cityName, '受理地');
        expect(trip.location?.ruleId, 'terminal-without-city');
        final covered = cities.contains('1000');
        expect(trip.lineLabel, covered ? '12号线1000' : '12', reason: '$cities');
        expect(trip.stationLabel, covered && withStation ? '站点1000' : '34');
        expect(trip.matchedProcessTrip!.rawHex, raw);
      }
    });
  }

  for (final badFirst in [false, true]) {
    test('TU 0x1E 连续模板独立校验时钟 badFirst=$badFirst', () async {
      final good = '7030${cycleRecord('40')}';
      final bad = '7030${cycleRecord('99')}';
      final last = '7030${cycleRecord('41')}';
      final raw = [if (badFirst) bad, good, if (!badFirst) bad, last];
      final card = await probeCycleFile(raw.join());
      final records = card.transitProcessRecords.where((r) => r.sfi == 0x1E);
      expect(records.map((r) => toHex(r.raw)), raw);
      expect(records.where((r) => r.recordNumberIsReliable), isEmpty);
      final trips = records.where((r) => r.trip != null);
      expect(trips.map((r) => r.trip!.time.second), [40, 41]);
      expect(trips.map((r) => r.trip!.amountFen), [500, 500]);
    });
  }

  test('TU 0x1E 定长文件首槽坏时间保留后续扣款，逐槽回退不重复', () async {
    final bad = cycleRecord('99');
    final good = cycleRecord('41');
    for (final retry in [false, true]) {
      final card = await probeCycleFile(
        '$bad$good',
        slots: retry ? [bad, good] : [],
      );
      final records = card.transitProcessRecords.where((r) => r.sfi == 0x1E);
      final trip = records.singleWhere((r) => r.trip != null);
      expect(records, hasLength(2));
      expect(trip.trip!.time.second, 41);
      expect(trip.trip!.amountFen, 500);
      expect(trip.recordNumberIsReliable, retry);
      expect(trip.recordNumber, 2);
      expect(toHex(records.first.raw), bad);
      expect(records.first.trip, isNull);
    }
    final card = await probeCycleFile('$bad$bad');
    final record = card.transitProcessRecords.singleWhere((r) => r.sfi == 0x1E);
    expect(record.recordNumber, 0);
    expect(toHex(record.raw), '$bad$bad');
  });

  test('TU 0x1E 合装模板截断时保留每条完整扣款和整个响应', () async {
    final records = [for (var i = 40; i < 46; i++) cycleRecord('$i')];
    for (final (packet, prefix) in [
      ('70820120${records.join()}', ''),
      ('7082012C${records.map((r) => '7030$r').join()}', '7030'),
      ('7082012470820120${records.join()}', ''),
    ]) {
      final raw = packet.substring(0, 256 * 2);
      final card = await probeCycleFile(raw);
      final rows = card.transitProcessRecords.where((r) => r.sfi == 0x1E);
      final trips = rows.where((r) => r.trip != null);
      expect(trips.map((r) => r.trip!.time.second), [40, 41, 42, 43, 44]);
      expect(
        trips.map((r) => toHex(r.raw)),
        records.take(5).map((r) => '$prefix$r'),
      );
      expect(trips.where((r) => r.recordNumberIsReliable), isEmpty);
      expect(rows.last.recordNumber, 0);
      expect(toHex(rows.last.raw), raw);
    }
    for (final raw in [
      '7031${records.first}',
      '70820120${records.first.substring(0, 94)}',
      '70820120${cycleRecord('99')}',
    ]) {
      final card = await probeCycleFile(raw);
      final row = card.transitProcessRecords.singleWhere((r) => r.sfi == 0x1E);
      expect(row.trip, isNull);
      expect(toHex(row.raw), raw);
    }
  });

  test('TU 0x1E 逐槽短读保留残片并继续读取下一槽的完整扣款', () async {
    final clipped = cycleRecord('40').substring(0, 94);
    final good = cycleRecord('41');
    for (final short in [
      '01',
      clipped,
      '702F$clipped',
      '7030$clipped',
      '7000',
      '70027000',
    ]) {
      final link = _ChipLink(cashPresent: true);
      final scan = await link.tuFiles({
        '00B201F400': short,
        '00B202F400': good,
        '00B203F400': good,
      }).scan();
      final card = scan.result!.parsedCard;
      final rows = card.transitProcessRecords.where((r) => r.sfi == 0x1E);
      expect(rows.map((r) => r.recordNumber), [1, 2]);
      expect(toHex(rows.first.raw), short);
      expect(rows.first.trip, isNull);
      expect(rows.first.recordNumberIsReliable, isFalse);
      expect(rows.last.trip?.rawHex, good);
      expect(rows.last.trip?.amountFen, 500);
      expect(rows.last.recordNumberIsReliable, isTrue);
      final tu = scan.applications.singleApp('tu');
      expect(tu.state, ApplicationProbeState.partial);
      expect(tu.notes.join(), contains('0x1E 第 1 槽'));
      expect(scan.applications.last.recordCount, 1);
      expect(link.sent, isNot(contains('00B204F400')));
    }
  });

  test('TU 0x1E 逐槽重复短响应或多笔合装时停止，避免反复试读', () async {
    final good = cycleRecord('41');
    for (final (data, count) in [
      ('0102', 2),
      ('7000', 2),
      ('7080', 1),
      ('$good$good', 1),
    ]) {
      final link = _ChipLink();
      final scan = await link.tuFiles({
        '00B201F400': data,
        '00B202F400': data,
        '00B203F400': good,
      }).scan();
      final rows = scan.result!.parsedCard.transitProcessRecords;
      expect(rows.where((r) => r.trip != null), isEmpty);
      expect(rows.where((r) => r.sfi == 0x1E), hasLength(count));
      expect(link.sent, isNot(contains('00B203F400')));
    }
  });

  test('TU 0x1E 单个模板长度异常时仍保留两侧的完整扣款', () async {
    final good = cycleRecord('41');
    final next = cycleRecord('42');
    final last = cycleRecord('43');
    for (final bad in [
      '702F${next.substring(0, 94)}',
      '7031${next}00',
      '7000',
      '708100',
      '70820000',
    ]) {
      final body = '7030$good${bad}7030$last';
      for (final raw in [body, '7081${hexByte(body.length ~/ 2)}$body']) {
        for (final retry in [false, true]) {
          final card = await probeCycleFile(
            raw,
            slots: retry ? [good, last] : [],
          );
          final rows = card.transitProcessRecords.where((r) => r.sfi == 0x1E);
          final charges = rows.where((r) => r.trip != null);
          expect(charges.map((r) => r.trip!.rawHex), [good, last]);
          expect(charges.map((r) => r.trip!.amountFen), [500, 500]);
          expect(charges.map((r) => r.recordNumberIsReliable), [retry, retry]);
          final bulk = rows.singleWhere((r) => r.recordNumber == 0);
          expect(toHex(bulk.raw), raw);
        }
      }
    }
  });

  test('TU 0x1E 尾部空模板保留整份响应，不越过不定长模板猜测起点', () async {
    final good = cycleRecord('41');
    for (final tail in ['7000', '70807030${cycleRecord('42')}']) {
      final raw = '7030$good$tail';
      final card = await probeCycleFile(raw);
      final rows = card.transitProcessRecords.where((r) => r.sfi == 0x1E);
      final trips = rows.where((r) => r.trip != null);
      expect(trips.single.trip!.rawHex, good);
      expect(trips.single.recordNumberIsReliable, isFalse);
      expect(toHex(rows.singleWhere((r) => r.recordNumber == 0).raw), raw);
    }
  });

  test('TU 0x1E 连续模板时钟全部无效时保留整份原文', () async {
    final raw = '7030${cycleRecord('99')}7030${cycleRecord('97')}';
    final card = await probeCycleFile(raw);
    final record = card.transitProcessRecords.singleWhere((r) => r.sfi == 0x1E);
    expect(record.trip, isNull);
    expect(record.recordNumber, 0);
    expect(toHex(record.raw), raw);
  });

  Future<ParsedCard> probeWholeApplications(String hex) =>
      probeFile('00B201D500', hex);

  String railApplication({bool envelope = true}) {
    final raw = List<int>.filled(85, 0)
      ..[0] = 2
      ..setRange(0x3C, 0x43, fromHex('20261031143029'))
      ..[0x53] = 1
      ..[0x54] = 0x2C;
    return envelope
        ? '27017D${'00' * 11}${toHex(raw)}${'00' * 29}'
        : '7055${toHex(raw)}';
  }

  for (final envelope in [true, false]) {
    test('TU 0x1A 整体文件截断时保留完整前缀和未切分原文 envelope=$envelope', () async {
      final first = railApplication(envelope: envelope);
      final partial = envelope ? '27027D01ABCDEF' : '705802ABCDEF';
      final raw = '$first$partial';
      final card = await probeWholeApplications(raw);
      final records = card.transitProcessRecords.where((r) => r.sfi == 0x1A);
      expect(records.where((r) => r.isDecoded), hasLength(1));
      expect(records.first.railTransit!.exitAmountFen, 300);
      expect(toHex(records.first.raw), first);
      expect(records.map((r) => r.recordNumber), [1, 0]);
      expect(toHex(records.last.raw), raw);
      expect(records.last.isDecoded, isFalse);
      final complete = await probeWholeApplications(first);
      expect(
        complete.transitProcessRecords.where((r) => r.sfi == 0x1A),
        hasLength(1),
      );
    });
  }

  test('TU 0x1A 截断尾部不能将空白轨道前缀归档成一次行程', () async {
    final raw = '27017D${'00' * 125}27027D1234';
    final card = await probeWholeApplications(raw);
    final view = ScanPresentation(
      TransitReadOutcome(card),
      KnowledgeBase.empty(),
    );
    expect(view.railTransitRecord, isNull);
    final saved = snapshotOf(
      view,
      id: 'partial',
      capturedAt: DateTime(2026, 12, 21),
    );
    expect(saved.rails, isEmpty);
    expect(saved.buses, isEmpty);
    expect(
      saved.rawEvidence
          .where((e) => e['sfi'] == 0x1A && e['recordNumber'] == 0)
          .single['rawHex']
          .replaceAll(' ', ''),
      raw,
    );
  });

  String busApplication() {
    final raw = List<int>.filled(114, 0)
      ..[0] = 2
      ..setRange(0x4B, 0x52, fromHex('20261031143029'))
      ..[0x55] = 200;
    return '27027D${'00' * 11}${toHex(raw)}';
  }

  for (final (sfi, p2, first, prefix) in [
    ('1A', 'D4', railApplication(), busApplication().substring(0, 204)),
    ('1E', 'F4', cycleRecord('40'), '7030${cycleRecord('41')}'),
  ]) {
    test('TU 0x$sfi 逐槽续帧断场仅保留该槽原码，现场和档案均可核对', () async {
      final link = _ChipLink(cashPresent: true);
      final scan = await link.intercept((hex) {
        if (link.selected != 'tu') return null;
        if (hex == '00B201${p2}00') return okHex(first);
        if (hex == '00B202${p2}00') {
          return fromHex(
            '${prefix.substring(0, 12)}61${hexByte(prefix.length ~/ 2 - 6)}',
          );
        }
        if (hex == '00C0000017') throw _tagLost;
        if (hex.startsWith('00C00000')) {
          return fromHex('${prefix.substring(12)}6117');
        }
        return null;
      }).scan();
      expect(link.sent.last, '00C0000017');
      expect(scan.applications.singleApp('tuCash').probed, isFalse);
      final card = scan.result!.parsedCard;
      expect(card.info.balanceFen, 10000);
      expect(card.transactions.single.rawHex, _tuFare);
      final record = card.transitProcessRecords.single;
      expect(record.recordNumber, 1);
      expect(record.isDecoded, isTrue);
      expect(toHex(record.raw), first);

      final saved = snapshotOf(
        ScanPresentation(
          TransitReadOutcome(card, applications: scan.applications),
          KnowledgeBase.empty(),
        ),
      );
      final restored = ApplicationEvidence.parseList(
        saved.extensions['applicationEvidence'],
      );
      for (final tu in [
        scan.applications.singleApp('tu'),
        restored.singleApp('tu'),
      ]) {
        expect(tu.state, ApplicationProbeState.partial);
        expect(tu.transportFailure?.kind, TransportFailureKind.tagLost);
        expect(
          tu.rawRecords,
          contains((source: 'SFI 0x$sfi #2（续帧中断）', rawHex: prefix)),
        );
      }
    });
  }

  for (final (name, p2, prefix, amount) in [
    ('完整轨道和公交残片', 'D5', '${railApplication()}27027D01', 300),
    ('合装模板内的公交', 'D5', '70820100${busApplication()}27017D', 200),
    ('未收完整的轨道', 'D5', railApplication().substring(0, 222), null),
    ('定长记录和残片', 'F5', '${cycleRecord('41')}040000', 500),
    ('合装模板内的循环记录', 'F5', '7060${cycleRecord('41')}040000', 500),
    ('未收完整的循环记录', 'F5', cycleRecord('41').substring(0, 94), null),
    ('循环记录时钟无效', 'F5', cycleRecord('99'), null),
  ]) {
    test('TU 过程文件批量续帧中断保留已收完整记录，$name', () async {
      final link = _ChipLink(cashPresent: true);
      final scan = await link.intercept((hex) {
        if (link.selected != 'tu') return null;
        if (hex == '00B201${p2}00') {
          return fromHex(
            '${prefix.substring(0, 12)}61${hexByte(prefix.length ~/ 2 - 6)}',
          );
        }
        if (hex == '00C0000017') throw _tagLost;
        if (hex.startsWith('00C00000')) {
          return fromHex('${prefix.substring(12)}6117');
        }
        return null;
      }).scan();
      final card = scan.result!.parsedCard;
      expect(card.info.balanceFen, 10000);
      expect(card.transactions.single.rawHex, _tuFare);
      final records = card.transitProcessRecords.where((r) => r.isDecoded);
      expect(records, hasLength(amount == null ? 0 : 1));
      if (amount != null) {
        final record = records.single;
        expect(
          record.trip?.amountFen ??
              record.busTransit?.transactionAmountFen ??
              record.railTransit?.exitAmountFen,
          amount,
        );
        if (p2 == 'F5') expect(record.recordNumberIsReliable, isFalse);
      }
      final tu = scan.applications.singleApp('tu');
      expect(tu.observations.values, contains(prefix));
      expect(tu.transportFailure?.kind, TransportFailureKind.tagLost);
      expect(link.sent.last, '00C0000017');
      expect(scan.applications.last.probed, isFalse);
    });
  }

  test('TU 0x1A 合装模板外层截断时只解码边界完整的内层记录', () async {
    final rail = railApplication();
    final bus = busApplication();
    final wrappedRail = '708180$rail';
    for (final (prefix, first) in [
      ('70820100$rail$bus', rail),
      ('70820106${wrappedRail}708180$bus', wrappedRail),
      ('7082010470820100$rail$bus', rail),
    ]) {
      final raw = prefix.substring(0, 256 * 2);
      final card = await probeWholeApplications(raw);
      final records = card.transitProcessRecords.where((r) => r.sfi == 0x1A);
      expect(records.map((r) => r.recordNumber), [1, 0]);
      expect(records.first.railTransit!.exitAmountFen, 300);
      expect(toHex(records.first.raw), first);
      expect(records.last.isDecoded, isFalse);
      expect(toHex(records.last.raw), raw);
    }
    for (final partial in [
      '70820100${rail.substring(0, 242)}',
      '70820100${rail.substring(28)}',
      '70820100',
    ]) {
      final card = await probeWholeApplications(partial);
      final raw = card.transitProcessRecords.singleWhere((r) => r.sfi == 0x1A);
      expect(raw.isDecoded, isFalse);
      expect(raw.recordNumber, 0);
      expect(toHex(raw.raw), partial);
    }
  });

  test('TU 0x1A 未知记录号不能按排列位置解码成公交，后续有效公交仍能读取', () async {
    for (final number in [0, 19, 255]) {
      final invalid = '27${toHex([number])}7D${'00' * 125}';
      final raw = '${railApplication()}$invalid${busApplication()}';
      final card = await probeWholeApplications(raw);
      final records = card.transitProcessRecords
          .where((r) => r.sfi == 0x1A)
          .toList();
      expect(records, hasLength(3));
      expect(records.first.railTransit!.exitAmountFen, 300);
      expect(records[1].isDecoded, isFalse, reason: 'number=$number');
      expect(records[1].recordNumber, number);
      expect(records[1].recordNumberIsReliable, isFalse);
      expect(toHex(records[1].raw), invalid);
      expect(records.last.recordNumber, 2);
      expect(records.last.busTransit!.transactionAmountFen, 200);
    }
  });

  test('TU 0x1A 模板内的应用按明确记录号读取，单独公交和合装轨道都不丢失', () async {
    final rail = railApplication();
    final bus = busApplication();
    final wrappedBus = '708180$bus';
    final wrappedRail = '708180$rail';
    for (final (raw, slots) in [
      (wrappedBus, [2]),
      ('$wrappedBus$wrappedRail', [2, 1]),
      ('70820100$rail$bus', [1, 2]),
      ('70820100$bus$rail', [2, 1]),
      ('708183$wrappedBus', [2]),
      ('70820106$wrappedRail$wrappedBus', [1, 2]),
      ('7066${bus.substring(0, 102 * 2)}', [2]),
    ]) {
      final card = await probeWholeApplications(raw);
      final records = card.transitProcessRecords.where((r) => r.sfi == 0x1A);
      final split = records.where((r) => r.recordNumber > 0);
      expect(split.map((r) => r.recordNumber), slots);
      expect(
        split
            .where((r) => r.busTransit != null)
            .single
            .busTransit!
            .transactionAmountFen,
        200,
      );
      if (slots.contains(1)) {
        expect(
          split
              .where((r) => r.railTransit != null)
              .single
              .railTransit!
              .exitAmountFen,
          300,
        );
      }
      final retained = records.where((r) => r.recordNumber == 0);
      expect(
        retained.isEmpty
            ? split.map((r) => toHex(r.raw)).join()
            : toHex(retained.single.raw),
        raw,
      );
    }
  });

  Future<ParsedCard> probeBusSlot(List<int> raw) async {
    final result = (await _ChipLink().tuFiles({
      '00B201D400': railApplication(),
      '00B202D400': toHex(raw),
    }).read())!;
    return result.parsedCard;
  }

  test('TU 0x1A 泉城通空白公交槽的尾部不生成扣款或归档行程 (#153)', () async {
    // 合成记录。下车时间仅最后一字节非空，后六字节曾被读成车费和里程。
    final raw = fromHex('27027D0101${'00' * 123}')
      ..setRange(14 + 0x51, 14 + 0x59, fromHex('AB869AD43230305A'));
    final card = await probeBusSlot(raw);
    final view = ScanPresentation(
      TransitReadOutcome(card),
      KnowledgeBase.empty(),
    );
    expect(view.busTransitRecord, isNull);
    expect(view.railTransitRecord?.exitAmountFen, 300);
    expect(card.transactions.single.rawHex, _tuFare);
    final saved = snapshotOf(
      view,
      id: 'bus-tail',
      capturedAt: DateTime(2026, 12, 28),
    );
    expect(saved.buses, isEmpty);
    final evidence = saved.rawEvidence.singleWhere(
      (e) => e['sfi'] == 0x1A && e['recordNumber'] == 2,
    );
    expect(evidence['rawHex'].replaceAll(' ', ''), toHex(raw));
    expect(evidence['recordNumberIsReliable'], isTrue);
  });

  test('TU 0x1A 公交模板不能仅凭金额和里程产生行程，仍保留单侧时间或终端', () async {
    final body = List<int>.filled(88, 0)
      ..setRange(0x52, 0x58, fromHex('000000C80003'));
    for (final (payload, valid) in [
      (body, false),
      ([...body]..setRange(0x4B, 0x52, fromHex('20261228093000')), true),
      ([...body]..[0x4A] = 1, true),
    ]) {
      final slot = '7058${toHex(payload)}';
      final card = await probeWholeApplications(
        '${railApplication(envelope: false)}$slot',
      );
      final bus = card.transitProcessRecords.singleWhere(
        (r) => r.sfi == 0x1A && r.recordNumber == 2,
      );
      expect(toHex(bus.raw), slot);
      expect(bus.busTransit?.transactionAmountFen, valid ? 200 : null);
    }
  });

  final emptyRail = fromHex('27017D0101${'00' * 123}')
    ..fillRange(14 + 0x43, 14 + 0x55, 0xFF)
    ..[127] = 0x5A;
  for (final prefix in ['', '708180']) {
    test('TU 0x1A 仅有轨道发卡机构扩展时不把填充字节当作票价或余额 模板=$prefix', () async {
      final raw = emptyRail;
      final slot = '$prefix${toHex(raw)}';
      final card = await probeFile('00B201D400', slot);
      final view = ScanPresentation(
        TransitReadOutcome(card),
        KnowledgeBase.empty(),
      );
      final saved = snapshotOf(
        view,
        id: 'empty-rail',
        capturedAt: DateTime(2026, 12, 31),
      );
      for (final rail in [view.railTransitRecord!, saved.rails.single]) {
        expect(rail.issuerCustom, endsWith('5A'));
        expect(rail.entryAmountFen, isNull);
        expect(rail.entryBalanceFen, isNull);
        expect(rail.exitAmountFen, isNull);
        expect(rail.annotateAmountFen, isNull);
        expect(rail.entryLineCode, isNull);
      }
      final evidence = saved.rawEvidence.singleWhere(
        (e) => e['sfi'] == 0x1A && e['recordNumber'] == 1,
      );
      expect(evidence['rawHex'].replaceAll(' ', ''), slot);

      // Simulate an old archive that normalized the erased amount fields.
      final old = jsonDecode(saved.encode()) as Map;
      final rail = (old['rails'] as List).single as Map;
      for (final field in [
        'entryAmountFen',
        'entryBalanceFen',
        'exitAmountFen',
        'annotateAmountFen',
      ]) {
        rail[field] = 0xFFFFFFFF;
      }
      rail['entryLineCode'] = 0xFF;
      final payload = jsonEncode(old);
      final batch = capturedBatch('previous', payload);
      final restored = recoveredProcessEvidence(
        batch.decoded.snapshot,
        null,
        includeShanghaiOverdraft: false,
      ).records.singleWhere((r) => r.sfi == 0x1A && r.recordNumber == 1);
      expect(toHex(restored.raw), slot);
      expect(restored.railTransit?.issuerCustom, endsWith('5A'));
      expect(restored.railTransit?.entryBalanceFen, isNull);
      expect(restored.railTransit?.entryAmountFen, isNull);
      expect(restored.railTransit?.entryLineCode, isNull);
      expect(
        capturedHistory([batch]).records
            .where((r) => r.kind == ArchiveRecordKind.rail),
        isEmpty,
      );
      expect(batch.decoded.snapshot!.encode(), payload);
    });
  }

  test('TU 0x1A 轨道扩展被截断时仅保留原文', () async {
    final clipped = emptyRail.sublist(0, 127)..last = 0x5A;
    final card = await probeFile('00B201D400', toHex(clipped));
    final record = card.transitProcessRecords.singleWhere(
      (r) => r.sfi == 0x1A && r.recordNumber == 1,
    );
    expect(record.railTransit, isNull);
    expect(record.raw, clipped);
  });

  test('TU 0x1A 公交标准区只有填充值时保留扩展，不认定车费和里程', () async {
    final raw = fromHex('27027D0101${'00' * 123}')
      ..fillRange(14 + 0x52, 14 + 0x58, 0xFF)
      ..[127] = 0x5A;
    final card = await probeBusSlot(raw);
    final slot = card.transitProcessRecords.singleWhere(
      (r) => r.sfi == 0x1A && r.recordNumber == 2,
    );
    expect(slot.raw, raw);
    expect(slot.busTransit?.issuerCustomHex, endsWith('5A'));
    expect(slot.busTransit?.transactionAmountFen, isNull);
    expect(slot.busTransit?.mileage, isNull);
  });

  test('TU 逐条探测公交槽位收到错误记录头时保留原文，不从错位字节生成车费', () async {
    for (final header in ['27017D', '27037D', '270220']) {
      final malformed = fromHex('$header${'00' * 125}')
        ..setRange(0x4B, 0x52, fromHex('20261031143029'))
        ..[0x55] = 200;
      final card = await probeBusSlot(malformed);
      final records = card.transitProcessRecords.where((r) => r.sfi == 0x1A);
      expect(records.first.railTransit!.exitAmountFen, 300);
      expect(records.last.recordNumber, 2);
      expect(records.last.raw, malformed);
      expect(records.last.busTransit, isNull, reason: header);
    }
  });

  Future<ScanPresentation> scanCuSerial(
    String serial, {
    String city = '7100',
    bool withTu = false,
  }) async {
    final link = _ChipLink(tuPresent: withTu, cuPresent: true);
    final raw = '8622${city}010100000101$city${serial}20240101202912310000';
    final result = (await link.intercept((hex) {
      if (link.selected == 'cu' && hex == '00B095001E') {
        return okHex(raw);
      }
      if (city == '2120' && hex == '00B085002C') {
        return [...List.filled(32, 0), ...'012345678901'.codeUnits, 0x90, 0];
      }
      return null;
    }).read())!;
    final view = ScanPresentation(
      TransitReadOutcome(result.parsedCard, applications: result.applications),
      KnowledgeBase.empty(),
    );
    final public = view.cityUnionPublicInfo!;
    expect(public.rawHex.replaceAll(' ', ''), raw);
    expect(public.applicationSerialNumberRawHex, serial);
    expect(view.applications.singleApp('cu').balanceFen, 500);
    return view;
  }

  for (final fill in ['FF', '00']) {
    test('CU 序列号全 $fill 保留原文和余额，不派生卡号或生成档案指纹', () async {
      final view = await scanCuSerial(fill * 8);
      final controller = ArchiveController(CardRepository(testDatabase()));
      addTearDown(controller.dispose);
      controller.stage(view, 'empty-cu', DateTime.utc(2026, 12, 27), const []);
      expect(controller.fingerprint, isNull);
      expect(controller.pending, isNull);
      expect(view.cityUnionPublicInfo!.cityCardNumber, isNull);
      expect(view.applications.singleApp('cu').cardNumber, isNull);
      final number = await scanCuSerial(fill * 8, city: '2120');
      expect(number.cityUnionPublicInfo!.cityCardNumber, '012345678901');
      controller.stage(number, 'mf-cu', DateTime.utc(2026, 12, 27), const []);
      expect(controller.pending, isNull);
      final dual = await scanCuSerial(fill * 8, withTu: true);
      controller.stage(dual, 'dual', DateTime.utc(2026, 12, 27), const []);
      expect(controller.fingerprint, startsWith('tunion:'));
    });
  }

  test('CU 独立序列号保留完整八字节指纹，末四字节相同也分开建档', () async {
    final repository = CardRepository(testDatabase());
    final controller = ArchiveController(repository);
    addTearDown(controller.dispose);
    for (final serial in ['11223344FFFFFFFF', '00FF00FFFFFFFFFF']) {
      final view = await scanCuSerial(serial);
      expect(view.cityUnionPublicInfo!.applicationSerialNumber, isNotNull);
      expect(view.cityUnionPublicInfo!.cityCardNumber, '4294967295');
      controller.clearSession();
      controller.stage(view, serial, DateTime.utc(2026, 12, 27), const []);
      expect(controller.fingerprint, 'city_union:8622:$serial');
      expect(
        await controller.accept(controller.pending!.pendingSaveId),
        isTrue,
      );
    }
    expect(await repository.getAllCards(), hasLength(2));
  });

  test('普通 TU + CU：合并双应用卡并保留逐应用证据', () async {
    final link = _ChipLink(cuPresent: true);
    final result = (await LocalCardReader(link.call).read())!;

    final card = result.parsedCard;
    expect(card.parserId, CardParserIds.tunion);
    expect(card.dualApplication, isTrue);
    expect(card.info.balanceFen, 10000);
    expect(card.cityUnionBalanceFen, 500);
    expect(card.cityUnionFiles, isNotEmpty);
    expect(result.readResult.info.isTU, isTrue);
    expect(result.readResult.info.isCU, isTrue);

    ApplicationEvidence app(String id) =>
        result.applications.firstWhere((a) => a.appId == id);
    expect(app('tu').state, ApplicationProbeState.readSucceeded);
    expect(app('tu').balanceFen, 10000);
    expect(app('lingnan').state, ApplicationProbeState.selectRejected);
    expect(app('cu').confirmed, isTrue);
    expect(app('cu').state, ApplicationProbeState.readSucceeded);
    expect(app('cu').balanceFen, 500);
    expect(app('macau').state, ApplicationProbeState.selectRejected);
    expect(link.macauSelects, 1);
    _expectNoBankCommands(link);
    expect(
      link.commands,
      containsAllInOrder([
        _ChipLink._macauSelect,
        '00A4040009A0000000038698070100',
        '00A4040008A00000063201010500',
        _cashSelect,
      ]),
    );
  });

  Future<IsoDepScan> scanMacauHistory(
    String row, {
    bool cu = true,
    bool tu = false,
    String? otherPurse,
    bool cuZeroBalance = false,
  }) {
    final link = _ChipLink(tuPresent: tu, cuPresent: cu, macauPresent: true);
    return link.intercept((hex) {
      // The earlier PAY.APPY directory accepts SELECT but has no files.
      if (hex == '00A40400085041592E4150505900') return okHex('');
      if (hex == otherPurse) {
        link.selected = 'otherPurse';
        return okHex('');
      }
      if (link.selected == 'macau') {
        if (hex == '805C000204') return fromHex('6A82');
        if (hex == '00B201C417') return okHex(row);
      }
      if (link.selected == 'otherPurse' && hex == '805C000204') {
        return okHex('0000000A');
      }
      if (link.selected == 'cu') {
        if (hex == '00B095001E') return okHex('8698');
        if (hex.substring(2, 4) == '5C') {
          return cuZeroBalance ? okHex('00000000') : fromHex('6A82');
        }
      }
      return null;
    }).scan();
  }

  final undatedMacau = _macauRecord.replaceRange(32, 46, '00' * 7);
  for (final (name, row, cu) in [
    ('完整流水与空目录', _macauRecord, false),
    ('仅金额与 CU 残片', undatedMacau, true),
    ('仅时刻与 CU 残片', _macauRecord.replaceRange(18, 20, '77'), true),
  ]) {
    test('澳门通无卡号、余额时保留可用流水为主卡，$name', () async {
      final scan = await scanMacauHistory(row, cu: cu);
      final macau = scan.applications.singleApp('macau');
      expect(macau.state, ApplicationProbeState.partial);
      expect(macau.recordCount, 1);
      expect(scan.applications.singleApp('lingnan_appy').confirmed, isTrue);
      final card = scan.result!.parsedCard;
      expect(card.localCard?.info.isMacauPass, isTrue);
      expect(card.info.applicationSerial, isNull);
      expect(card.info.balanceFen, isNull);
      expect(toHex(card.localCard!.records.single.rawBody!), row);
      if (cu) {
        final payload = scan.applications.singleApp('cu').payload as ParsedCard;
        expect(payload.cityUnionFiles.single.rawHex, '86 98');
      }
    });
  }

  test('澳门通流水金额和时刻均未知时只保留原码，不占用主卡', () async {
    final row = undatedMacau.replaceRange(18, 20, '77');
    final scan = await scanMacauHistory(row);
    final macau = scan.applications.singleApp('macau');
    expect(macau.state, ApplicationProbeState.confirmed);
    expect(macau.rawRecords.single.rawHex, row);
    expect(scan.result!.parsedCard.parserId, CardParserIds.cityUnion);
  });

  test('澳门通只有流水时，按探测顺序选取第一份可用地方钱包', () async {
    final earlier = await scanMacauHistory(
      _macauRecord,
      otherPurse: '00A40400085041592E5449434C00', // PAY.TICL
    );
    expect(earlier.result!.readResult.info.isLNT, isTrue);
    expect(earlier.result!.parsedCard.info.balanceFen, 10);
    final later = await scanMacauHistory(
      _macauRecord,
      otherPurse: '00A40400075041592E535A54', // PAY.SZT
    );
    expect(later.applications.singleApp('shenzhen').balanceFen, 10);
    expect(later.result!.readResult.info.isMacauPass, isTrue);
    expect(later.result!.parsedCard.info.balanceFen, isNull);
  });

  test('只有流水的澳门通不覆盖已确认余额的 CU 或 TU 钱包', () async {
    final cu = await scanMacauHistory(_macauRecord, cuZeroBalance: true);
    expect(cu.result!.parsedCard.parserId, CardParserIds.cityUnion);
    expect(cu.result!.parsedCard.info.balanceFen, 0);
    final tu = await scanMacauHistory(_macauRecord, tu: true);
    expect(tu.result!.parsedCard.parserId, CardParserIds.tunion);
    expect(tu.result!.parsedCard.info.balanceFen, 10000);
  });

  test('澳门通 + TU：TU 保持主卡，澳门通钱包证据独立保留', () async {
    final link = _ChipLink(macauPresent: true);
    final result = (await LocalCardReader(link.call).read())!;

    final card = result.parsedCard;
    expect(card.parserId, CardParserIds.tunion);
    expect(card.dualApplication, isFalse, reason: '澳门通不冒充 CU 双应用');
    expect(card.selectedAidHex, _ChipLink._tuAid);
    expect(card.localCard, isNull);

    ApplicationEvidence app(String id) =>
        result.applications.firstWhere((a) => a.appId == id);
    expect(app('tu').confirmed, isTrue);
    expect(app('cu').state, ApplicationProbeState.selectRejected);
    final macau = app('macau');
    expect(macau.state, ApplicationProbeState.readSucceeded);
    expect(macau.confirmed, isTrue);
    expect(macau.balanceFen, 650);
    expect(macau.recordCount, 1);
    expect(link.macauSelects, 1);
    final outcome = TransitReadOutcome(card, applications: result.applications);
    final ledger = captureParserRecords(outcome).singleWhere(
      (record) =>
          record['parserId'] == 'macau' &&
          record['fieldCategory'] == 'localRecords',
    );
    expect((ledger['fields'] as Map)['sequence'], 23);
    final frames = captureResponseFields(outcome, [
      for (final aid in ['B0C4C3C5CDA8C7AEB0FC', _ChipLink._tuAid])
        {
          'index': 1,
          'selectedApplication': aid,
          'command': [0, 0xB2, 1, 0xC4, 0x17],
          'response': okHex(_macauRecord),
        },
    ]).toList();
    expect(frames.first['parserId'], 'macau');
    expect(frames.last['state'], 'unparsed');
  });

  test('CU with a bank application only reads CU', () async {
    final link = _ChipLink(tuPresent: false, cuPresent: true, bankInPse: true);
    final result = (await LocalCardReader(link.call).read())!;

    expect(result.parsedCard.parserId, CardParserIds.cityUnion);
    expect(result.parsedCard.cityUnionFiles, isNotEmpty);
    expect(result.applications.singleApp('cu').confirmed, isTrue);
    expect(result.applications.any((app) => app.appId == 'bank'), isFalse);
    _expectNoBankCommands(link);
  });

  test('TU cash reads no log data from a mismatched AID or SFI', () async {
    for (final cashFci in [
      '6F148408A000000333010101A508BF0C059F4D020B01',
      '6F148408A000000632010106A508BF0C059F4D020C01',
    ]) {
      final link = _ChipLink(cashPresent: true, cashFci: cashFci);
      final result = (await LocalCardReader(link.call).read())!;

      expect(result.parsedCard.transactions, hasLength(1));
      expect(link.commands, contains(_cashSelect));
      expect(link.commands, isNot(contains(_cashFormat)));
      expect(link.commands, isNot(contains(_cashRecord)));
    }
  });
}

const _tagLost = TransportFailure(
  kind: TransportFailureKind.tagLost,
  message: 'fixture',
);

extension on Iterable<ApplicationEvidence> {
  ApplicationEvidence singleApp(String id) => singleWhere((e) => e.appId == id);
}

void _expectNoBankCommands(_ChipLink link) {
  expect(link.pseSelects, 0);
  expect(link.ppseSelects, 0);
  expect(link.commands, isNot(contains(_unionPaySelect)));
}

class _ChipLink {
  _ChipLink({
    this.tuPresent = true,
    this.tuPublic = _tuPublic,
    this.cuPresent = false,
    this.macauPresent = false,
    this.cashPresent = false,
    this.cashFormat = '9F4F0D9A039F21039F02065F2A029C01',
    this.cashFci = '6F148408A000000632010106A508BF0C059F4D020B01',
    this.bankInPse = false,
    this.interruptCash = false,
  });

  final bool tuPresent;
  final String tuPublic;
  final bool cuPresent;
  final bool macauPresent;
  final bool cashPresent;
  final String cashFormat;
  final String cashFci;
  final bool bankInPse;
  final bool interruptCash;

  String? selected;
  int cuSelects = 0;
  int ppseSelects = 0;
  int pseSelects = 0;
  int macauSelects = 0;
  final commands = <String>[];

  // The intercepted script sees every command, including replies that do not
  // fall through to the chip's ordinary command ledger.
  final sent = <String>[];

  LocalCardReader intercept(List<int>? Function(String) respond) =>
      LocalCardReader((apdu) async {
        final hex = toHex(apdu);
        sent.add(hex);
        final reply = respond(hex);
        if (reply != null) return reply;
        return call(apdu);
      });

  LocalCardReader directory(String data) =>
      intercept((hex) => hex == _mf ? okHex(data) : null);

  LocalCardReader tuFiles(Map<String, String> responses) => intercept((hex) {
    if (selected != 'tu') return null;
    final data = responses[hex];
    return data == null ? null : okHex(data);
  });

  // Match P2 here, not the whole APDU: the tests deliberately exercise
  // different P1 record positions and retain their observed order.
  LocalCardReader walletRecords({
    String? bulk,
    Map<int, String> rows = const {},
    List<int>? slots,
    bool emptyTail = false,
  }) => LocalCardReader((command) async {
    if (selected == 'tu' && command[1] == 0xB2) {
      if (command[3] == 0xC5) return bulk == null ? [0x6A, 0x83] : okHex(bulk);
      if (command[3] == 0xC4) {
        slots?.add(command[2]);
        final row = rows[command[2]];
        if (row != null) return okHex(row);
        return emptyTail ? [0x90, 0] : [0x6A, 0x83];
      }
    }
    return call(command);
  });
  static const _mf = '00A40000023F0000';
  static const _tuAid = 'A000000632010105';
  static const _cuAid = 'A00000000386980701';
  static const _macauSelect = '00A404000AB0C4C3C5CDA8C7AEB0FC00';
  static const _ppse = '00A404000E325041592E5359532E444446303100';
  static const _pse = '00A404000E315041592E5359532E444446303100';
  static const _serial = '03100000000000000001';
  static const _tuPublic = '02002900123456780101${_serial}2024010120291231AABB';

  Future<List<int>> call(List<int> apdu) async {
    final hex = toHex(apdu);
    commands.add(hex);
    if (hex == _mf) {
      selected = null;
      return okHex('');
    }
    if (hex.contains(_tuAid)) {
      if (!tuPresent) return [0x6A, 0x82];
      selected = 'tu';
      return okHex('');
    }
    if (hex.contains(_cuAid)) {
      cuSelects++;
      if (!cuPresent) return [0x6A, 0x82];
      selected = 'cu';
      return okHex('');
    }
    if (hex == _ppse) {
      ppseSelects++;
      return [0x6A, 0x82];
    }
    if (hex == _pse) {
      pseSelects++;
      if (bankInPse) {
        selected = 'pse';
        return okHex('6F05A503880101');
      }
      return [0x6A, 0x82];
    }
    if (bankInPse && hex == _unionPaySelect) {
      selected = 'bank';
      return okHex('6F0A8408A000000333010101');
    }
    if (selected == 'pse' && hex == '00B2010C00') {
      return okHex('700C610A4F08A000000333010101');
    }
    if (selected == 'pse' && hex == '00B2020C00') return [0x6A, 0x83];
    if (hex == _macauSelect) {
      macauSelects++;
      if (!macauPresent) return [0x6A, 0x82];
      selected = 'macau';
      return okHex(toHex(MacauPassFci.walletNameFci));
    }
    if (cashPresent && hex == _cashSelect) {
      selected = 'tuCash';
      return okHex(cashFci);
    }
    if (selected == 'tuCash') {
      if (hex == _cashFormat) return okHex(cashFormat);
      if (hex == _cashRecord) return okHex('261114203801000000000180015600');
      if (hex == _secondCashRecord && interruptCash) {
        throw const TransportFailure(
          kind: TransportFailureKind.tagLost,
          message: 'fixture lost tag',
        );
      }
    }
    if (selected == 'tu') {
      if (hex == '00B0950000') {
        return okHex(tuPublic);
      }
      if (hex == '00B0960000') {
        return okHex(toHex(List<int>.filled(55, 0)..[0] = 1));
      }
      if (hex == '00B0970000') {
        return okHex(toHex(List<int>.filled(60, 0)..[6] = 0x31));
      }
      if (apdu[1] == 0x5C) return okHex('00002710');
      if (hex == '00B201C500') return okHex(_tuFare);
      return [0x6A, 0x82];
    }
    if (selected == 'cu') {
      if (hex == '00B095001E') {
        return okHex('86223000${'00' * 26}');
      }
      if (apdu[1] == 0x5C) return okHex('000001F4');
      return [0x6A, 0x83];
    }
    if (selected == 'macau') {
      if (apdu[1] == 0x5C) return okHex('000000A5');
      if (hex == '00B201C417') return okHex(_macauRecord);
      return [0x6A, 0x83];
    }
    return [0x6A, 0x82];
  }
}

/// 澳门通 FCI：只保留可让 [MacauPassCard.select] 认领的钱包名标签。
abstract final class MacauPassFci {
  static final List<int> walletNameFci = [
    0x6F,
    0x0C,
    0x84,
    0x0A,
    ...walletName,
  ];

  static const List<int> walletName = [
    0xB0,
    0xC4,
    0xC3,
    0xC5,
    0xCD,
    0xA8,
    0xC7,
    0xAE,
    0xB0,
    0xFC,
  ];
}

const _tuFare = '0001000000000000C80612345678901220240501083000';
const _cashSelect = '00A4040008A00000063201010600';
const _cashFormat = '80CA9F4F00';
const _cashRecord = '00B2015C00';
const _secondCashRecord = '00B2025C00';
const _unionPaySelect = '00A4040008A00000033301010100';

const _macauRecord = '00170000000000012C0900123456789020261031123456';
