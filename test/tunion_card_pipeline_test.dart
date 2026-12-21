import 'dart:convert';

import 'package:transit_card_analyzer/features/transit_analysis/balance_reconstruction.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_codec.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_engine.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tunion_terminal_decoder.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_reader.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_trip_matcher.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_process_parser.dart';

/// 驱动新模块 TU 单元完成一次识读（等价原 TUnionParser.parse()，
/// APDU 序列完全一致；老模块已移除，测试改为直接调用单元）。
Future<ParsedCard?> _parseTu(LocalTransceive link) async {
  final apdu = ApduExchange(transceive: link);
  final info = CardInfo();
  final records = <ApduRecord>[];
  final tu = CommonUnitTu(apdu);
  if (!await tu.select(info, records)) return null;
  return tu.read(info, records);
}

void main() {
  group('交通联合（TU）解析管道', () {
    test('1E 模板中已观察到重复首条时逐一确认，不过早判断回卷', () async {
      final first = _cycleProcessRecord();
      final second = [...first]..[0x1F] = 0x41;
      final third = [...first]..[0x1F] = 0x42;
      final body = [...first, ...first, ...second];
      final link = _baseLink();
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, _sw9000([0x70, 0x81, body.length, ...body]));
      for (final slot in [first, first, second, third]) {
        link.enqueue(0xB2, _sw9000(slot));
      }
      link.enqueue(0xB2, const [0x6A, 0x83]);
      final parsed = (await _parseTu(link.call))!;
      final records = parsed.transitProcessRecords.where((r) => r.sfi == 0x1E);
      expect(records.map((r) => r.recordNumber), [1, 2, 3, 4]);
      expect(records.every((r) => r.recordNumberIsReliable), isTrue);
      expect(records.map((r) => r.trip!.time.second), [40, 40, 41, 42]);
    });

    test('1E 模板外壳恰好48字节但正文不足时不确认物理槽', () async {
      final short = [0x70, 46, ..._cycleProcessRecord().take(46)];
      final link = _baseLink();
      for (var i = 0; i < 3; i++) {
        link.enqueue(0xB2, const [0x6A, 0x83]);
      }
      link.enqueue(0xB2, _sw9000(short));
      final parsed = (await _parseTu(link.call))!;
      final record = parsed.transitProcessRecords
          .where((r) => r.sfi == 0x1E)
          .single;
      expect(record.raw, short);
      expect(record.trip, isNull);
      expect(record.recordNumberIsReliable, isFalse);
    });

    test('1E 模板批量后从真实P1补读，空槽不被人工编号覆盖', () async {
      final first = _cycleProcessRecord();
      final second = [...first]..[0x1F] = 0x41;
      final third = [...first]..[0x1F] = 0x42;
      final body = [...first, ...List.filled(48, 0), ...second];
      final link = _baseLink();
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, _sw9000([0x70, 0x81, body.length, ...body]));
      for (final slot in [first, List.filled(48, 0), second, third]) {
        link.enqueue(0xB2, _sw9000(slot));
      }
      link.enqueue(0xB2, const [0x6A, 0x83]);
      final parsed = (await _parseTu(link.call))!;
      final records = parsed.transitProcessRecords.where((r) => r.sfi == 0x1E);
      expect(records.map((r) => r.recordNumber), [1, 3, 4]);
      expect(records.every((r) => r.recordNumberIsReliable), isTrue);
      expect(records.map((r) => r.trip!.time.second), [40, 41, 42]);
    });

    test('1E 逐条意外返回多记录时保留原文，不伪造单槽行程', () async {
      final first = _cycleProcessRecord();
      final second = [...first]..[0x1F] = 0x41;
      final link = _baseLink();
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, _sw9000([...first, ...second]));
      final parsed = (await _parseTu(link.call))!;
      final record = parsed.transitProcessRecords
          .where((r) => r.sfi == 0x1E)
          .single;
      expect(record.raw, [...first, ...second]);
      expect(record.trip, isNull);
      expect(record.recordNumberIsReliable, isFalse);
    });

    for (final count in [7, 30, 32]) {
      test('1E 成功批量只有五槽时继续读取到$count槽且不压缩空槽', () async {
        final slots = [
          for (var i = 0; i < count; i++)
            _cycleProcessRecord()..[0x1F] = _bcd('${i + 10}').single,
        ];
        slots[1] = List.filled(48, 0);
        final link = _baseLink();
        link.enqueue(0xB2, const [0x6A, 0x83]);
        link.enqueue(0xB2, const [0x6A, 0x83]);
        link.enqueue(0xB2, _sw9000(slots.take(5).expand((r) => r).toList()));
        for (final slot in slots.skip(5)) {
          link.enqueue(0xB2, _sw9000(slot));
        }
        link.enqueue(0xB2, const [0x6A, 0x83]);
        final requests = <int>[];
        final parsed = (await _parseTu((apdu) async {
          if (apdu[1] == 0xB2 && apdu[3] == 0xF4) requests.add(apdu[2]);
          return link.call(apdu);
        }))!;
        final records = parsed.transitProcessRecords.where(
          (r) => r.sfi == 0x1E,
        );
        expect(records.map((r) => r.recordNumber), [
          1,
          for (var i = 3; i <= count; i++) i,
        ]);
        expect(records.map((r) => r.trip!.time.second), [
          10,
          for (var i = 12; i < count + 10; i++) i,
        ]);
        expect(requests, [for (var i = 6; i <= count + 1; i++) i]);
        expect(records.every((r) => r.recordNumberIsReliable), isTrue);
      });
    }

    test('1E 批量后的卡片回卷停止且不重复添加第一条', () async {
      final first = _cycleProcessRecord();
      final second = [...first]..[0x1F] = 0x41;
      final link = _baseLink();
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, _sw9000([...first, ...second]));
      link.enqueue(0xB2, _sw9000(first));
      final requests = <int>[];
      final parsed = (await _parseTu((apdu) async {
        if (apdu[1] == 0xB2 && apdu[3] == 0xF4) requests.add(apdu[2]);
        return link.call(apdu);
      }))!;
      expect(
        parsed.transitProcessRecords.where((r) => r.sfi == 0x1E),
        hasLength(2),
      );
      expect(requests, [3]);
    });

    test('1E 补读通信中断仍保留批量和已经成功的后续槽', () async {
      final first = _cycleProcessRecord();
      final second = [...first]..[0x1F] = 0x41;
      final link = _baseLink();
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, _sw9000(first));
      final tu = CommonUnitTu(
        ApduExchange(
          transceive: (apdu) async {
            if (apdu[1] == 0xB2 && apdu[3] == 0xF4) {
              if (apdu[2] == 2) return _sw9000(second);
              throw StateError('simulated physical disconnect');
            }
            return link.call(apdu);
          },
        ),
      );
      final info = CardInfo();
      final ledger = <ApduRecord>[];
      expect(await tu.select(info, ledger), isTrue);
      await expectLater(
        tu.read(info, ledger),
        throwsA(isA<ApduTransportException>()),
      );
      final records = tu.parsedCard!.transitProcessRecords.where(
        (r) => r.sfi == 0x1E,
      );
      expect(records.map((r) => r.recordNumber), [1, 2]);
      expect(records.map((r) => r.trip!.time.second), [40, 41]);
    });

    test('1E模板重编号保留读取结果但不得作为原始连续槽位证据', () async {
      final link = _baseLink();
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, const [0x6A, 0x83]);
      final first = _cycleProcessRecord();
      final second = [...first]..[0x1F] = 0x41;
      final body = [...first, ...List.filled(48, 0), ...second];
      link.enqueue(0xB2, _sw9000([0x70, 0x81, body.length, ...body]));
      final parsed = await _parseTu(link.call);
      final records = parsed!.transitProcessRecords
          .where((r) => r.sfi == 0x1E)
          .toList();
      expect(records, hasLength(2));
      expect(records.every((record) => !record.recordNumberIsReliable), isTrue);
      expect(records[0].trip!.time.second, 40);
      expect(records[1].trip!.time.second, 41);
    });

    for (final individual in [false, true]) {
      for (final missing in [0, 1]) {
        test('APDU 到余额：逐条=$individual 缺槽=$missing 不跨缺口', () async {
          final slots = [
            _record(seq: 3, day: 3),
            _record(seq: 2, day: 2),
            _record(seq: 1),
          ];
          slots[missing] = List.filled(23, 0);
          final link = _baseLink(
            b2Response: individual
                ? [0x6A, 0x83]
                : _sw9000(slots.expand((r) => r).toList()),
          );
          if (individual) {
            for (final slot in slots) {
              link.enqueue(0xB2, _sw9000(slot));
            }
            link.enqueue(0xB2, [0x6A, 0x83]);
          }
          final parsed = (await _parseTu(link.call))!;
          expect(
            parsed.transactions.map((t) => t.recordNumber),
            missing == 0 ? [2, 3] : [1, 3],
          );
          final balances = reconstructTransactionBalances(
            parsed.transactions,
            openingBalanceFen: parsed.info.balanceFen,
          );
          expect(
            balances.map((b) => b?.fen),
            missing == 0 ? [null, null] : [10000, null],
          );
        });
      }
    }

    for (final stamp in [
      [0x20, 0x24, 0x02, 0x30, 0x08, 0x30, 0x00],
      [0x20, 0x23, 0x02, 0x29, 0x08, 0x30, 0x00],
      [0x20, 0x24, 0x05, 0x02, 0x24, 0x00, 0x00],
      [0x20, 0x24, 0x05, 0x02, 0x08, 0x60, 0x00],
      [0x20, 0x24, 0x05, 0x02, 0x08, 0x30, 0x60],
      [0x20, 0x24, 0x05, 0x02, 0xFA, 0x30, 0x00],
    ]) {
      test('非法时间 $stamp 不归零/归一化且保留槽位缺口', () async {
        final bad = _record(seq: 2)..setRange(16, 23, stamp);
        final parsed = (await _parseTu(
          _baseLink(
            b2Response: _sw9000([
              ..._record(seq: 3, day: 3),
              ...bad,
              ..._record(),
            ]),
          ).call,
        ))!;
        expect(parsed.transactions.map((t) => t.recordNumber), [1, 3]);
        expect(
          reconstructTransactionBalances(
            parsed.transactions,
            openingBalanceFen: 10000,
          ).map((b) => b?.fen),
          [10000, null],
        );
        expect(TUnionCodec.parseBcdDateTime(stamp), isNull);
      });
    }

    test('日期严格校验且接受真实闰日', () {
      expect(TUnionCodec.parseBcdDate([0x20, 0x24, 0x02, 0x30]), isNull);
      expect(
        TUnionCodec.parseBcdDate([0x20, 0x24, 0x02, 0x29]),
        DateTime(2024, 2, 29),
      );
    });

    for (final olderSequence in [3, 4, 0xFFFF]) {
      test('APDU 异时重复/反向消费序号 $olderSequence 中断倒推', () async {
        final parsed = (await _parseTu(
          _baseLink(
            b2Response: _sw9000([
              ..._record(seq: 3, day: 2),
              ..._record(seq: olderSequence),
            ]),
          ).call,
        ))!;
        expect(
          reconstructTransactionBalances(
            parsed.transactions,
            openingBalanceFen: 10000,
          ).map((b) => b?.fen),
          [10000, null],
        );
      });
    }

    test('标准余额失败：P1=03 仅保留原始观察，不伪造钱包', () async {
      final link = _baseLink();
      final queries = <List<int>>[];
      final parsed = (await _parseTu((apdu) async {
        if (apdu[1] == 0x5C) {
          queries.add(apdu);
          return apdu[2] == 0
              ? [0x6A, 0x82]
              : _sw9000([0, 0, 0x27, 0x10, 0, 0, 0, 0]);
        }
        return link.call(apdu);
      }))!;
      expect(queries.map((a) => a[2]), [0, 0, 3]);
      expect(parsed.info.balanceFen, isNull);
      expect(parsed.info.overdraftQueryRawHex, '0000271000000000');
      expect(
        reconstructTransactionBalances(
          parsed.transactions,
          openingBalanceFen: parsed.info.balanceFen,
        ),
        everyElement(isNull),
      );
    });

    test('0x1E 整体读取的连续 70 模板保留两条完整记录', () async {
      final link = _baseLink();
      link.enqueue(0xB2, const [0x6A, 0x83]); // 1A record 1
      link.enqueue(0xB2, const [0x6A, 0x83]); // 1A whole file
      final first = _cycleProcessRecord();
      final second = [...first]..[0x1F] = 0x41;
      link.enqueue(
        0xB2,
        _sw9000([0x70, first.length, ...first, 0x70, second.length, ...second]),
      );
      final parsed = await _parseTu(link.call);
      final records = parsed!.transitProcessRecords
          .where((r) => r.sfi == 0x1E)
          .toList();
      expect(records, hasLength(2));
      expect(records[0].trip!.time.second, 40);
      expect(records[1].trip!.time.second, 41);
      expect(records[0].raw, [0x70, first.length, ...first]);
      expect(records[1].raw, [0x70, second.length, ...second]);
    });

    test('0x1E 整个记录文件包一层 70 模板仍保留全部记录', () async {
      final link = _baseLink();
      link.enqueue(0xB2, const [0x6A, 0x83]);
      link.enqueue(0xB2, const [0x6A, 0x83]);
      final first = _cycleProcessRecord();
      final second = [...first]..[0x1F] = 0x41;
      link.enqueue(
        0xB2,
        _sw9000([0x70, first.length * 2, ...first, ...second]),
      );
      final parsed = await _parseTu(link.call);
      final records = parsed!.transitProcessRecords
          .where((r) => r.sfi == 0x1E)
          .toList();
      expect(records, hasLength(2));
      expect(records[1].trip!.time.second, 41);
    });

    test('完整读取：标准文件 + 余额 + 交易记录', () async {
      final parsed = await _parseTu(_baseLink().call);

      expect(parsed, isNotNull);
      final info = parsed!.info;
      expect(info.issuerId, '1122334455667788');
      expect(info.applicationSerial, '03100000000000000001');
      expect(info.effectiveDate, DateTime(2024, 1, 1));
      expect(info.expireDate, DateTime(2029, 12, 31));
      expect(info.cityCode, '3910');
      expect(info.balanceFen, 10000);
      expect(parsed.selectedAidHex, 'A000000632010105');
      expect(parsed.transactions, hasLength(2));

      final first = parsed.transactions.first;
      expect(first.amountFen, 4660);
      expect(first.terminalId, '123456789012');
      expect(first.time, DateTime(2024, 5, 1, 8, 30, 0));
      expect(first.typeName, '消费');
      expect(first.isConsume, isTrue);
    });

    test('70 模板包裹的交易记录可解码', () async {
      final link = _baseLink(b2Response: _sw9000([0x70, 0x17, ..._record()]));
      final parsed = await _parseTu(link.call);
      expect(parsed, isNotNull);
      expect(parsed!.transactions, hasLength(1));
      expect(parsed.transactions.first.amountFen, 4660);
    });

    test('全零记录被跳过', () async {
      final link = _baseLink(
        b2Response: _sw9000([
          ...List.filled(23, 0),
          ..._record(seq: 2, day: 2),
        ]),
      );
      final parsed = await _parseTu(link.call);
      expect(parsed!.transactions, hasLength(1));
      expect(parsed.transactions.first.sequence, 2);
    });

    test('0x18 充值交易（类型 0x02）按实测表解码为充值', () async {
      final link = _baseLink(
        b2Response: _sw9000(_record(amountFen: 5000, rawType: 0x02)),
      );
      final parsed = await _parseTu(link.call);

      final txn = parsed!.transactions.single;
      expect(txn.typeName, '充值');
      expect(txn.isRecharge, isTrue);
      expect(txn.isConsume, isFalse);
      expect(txn.amountFen, 5000);
    });

    test('过程记录：0x1A 变长记录与 0x1E 循环记录', () async {
      final link = _ScriptedLink();
      link.enqueue(0xA4, const [0x90, 0x00]); // 选择主文件 MF
      link.enqueue(0xA4, _sw9000(const [])); // 选择电子钱包 AID
      link.enqueue(0xB0, _sw9000(_publicFile()));
      link.enqueue(0xB0, _sw9000(_holderFile()));
      link.enqueue(0xB0, _sw9000(_managementFile()));
      link.enqueue(0x5C, const [0x00, 0x00, 0x27, 0x10, 0x90, 0x00]);
      link.enqueue(0xB2, _sw9000(_record())); // 0x18 交易明细整体读取
      link.enqueue(0xB2, _sw9000(_varProcessRecord(0x01))); // 0x1A 记录 1
      link.enqueue(0xB2, _sw9000(_varProcessRecord(0x02))); // 0x1A 记录 2
      link.enqueue(0xB2, const [0x6A, 0x83]); // 0x1A 记录 3 未找到
      link.enqueue(0xB2, _sw9000(_cycleProcessRecord())); // 0x1E 记录 1
      link.enqueue(0xB2, const [0x6A, 0x83]); // 0x1E 记录 2 未找到

      final parsed = await _parseTu(link.call);

      expect(parsed, isNotNull);
      final records = parsed!.transitProcessRecords;
      expect(records, hasLength(3));
      expect(records[0].sfi, 0x1A);
      expect(records[0].recordName, '城市轨道应用信息记录');
      expect(records[0].rawHex, '01 02 20 24 05 01 00 78 35 09');
      expect(records[0].trip, isNull); // trip 仅用于 0x1E 循环记录
      expect(records[0].railTransit, isNull); // 10 字节占位数据过短，不解析
      expect(records[1].recordName, '公共汽电车应用信息记录');
      expect(records[2].sfi, 0x1E);
      expect(records[2].recordName, '循环记录 1');

      final trip = records[2].trip;
      expect(trip, isNotNull);
      expect(trip!.typeName, 'EP 出站/下车/出场等');
      expect(trip.appTypeCode, 0x01);
      expect(trip.appTypeName, '城市轨道交通');
      expect(trip.terminalId, '0000300089000340');
      expect(trip.lineStationCode, '08001900300000');
      expect(trip.amountFen, 500);
      expect(trip.amountText, '5.00 元');
      expect(trip.balanceFen, 3585);
      expect(trip.balanceText, '35.85 元');
      expect(trip.time, DateTime(2024, 12, 29, 14, 17, 40));
      expect(trip.cityCode, '1000');
      expect(trip.acquirerId, '01011000FFFFFFFF');
    });

    test('0x1A 逐条读取不可用时，整体数据按 70 模板切分并解析记录 1/2', () async {
      final link = _ScriptedLink();
      link.enqueue(0xA4, const [0x90, 0x00]); // 选择主文件 MF
      link.enqueue(0xA4, _sw9000(const [])); // 选择电子钱包 AID
      link.enqueue(0xB0, _sw9000(_publicFile()));
      link.enqueue(0xB0, _sw9000(_holderFile()));
      link.enqueue(0xB0, _sw9000(_managementFile()));
      link.enqueue(0x5C, const [0x00, 0x00, 0x27, 0x10, 0x90, 0x00]);
      link.enqueue(0xB2, _sw9000([..._record(), ..._record(seq: 2, day: 2)]));
      link.enqueue(0xB2, const [0x6A, 0x83]); // 0x1A 记录 1：逐条读取不支持
      final rail = _railTransitRecord();
      final bus = _busTransitRecord();
      link.enqueue(
        0xB2,
        _sw9000([0x70, rail.length, ...rail, 0x70, bus.length, ...bus]),
      ); // 0x1A 整体读取：70 模板拼接
      link.enqueue(0xB2, const [0x6A, 0x83]); // 0x1E 整体读取失败
      link.enqueue(0xB2, const [0x6A, 0x83]); // 0x1E 逐条读取失败

      final parsed = await _parseTu(link.call);

      expect(parsed, isNotNull);
      final varRecords = parsed!.transitProcessRecords
          .where((r) => r.sfi == 0x1A)
          .toList();
      expect(varRecords, hasLength(2));
      expect(varRecords[0].recordNumber, 1);
      expect(varRecords[0].recordName, '城市轨道应用信息记录');
      expect(varRecords[0].railTransit, isNotNull);
      // 记录头内的交易流水号仅用于结构探测，模型不产出该字段（见类注释）
      expect(varRecords[0].railTransit!.entryTimeBcd, '20260808090602');
      expect(varRecords[0].railTransit!.exitAmountFen, 300);
      expect(varRecords[1].recordNumber, 2);
      expect(varRecords[1].busTransit, isNotNull); // 完整格式头按记录体偏移解析
    });

    test('0x1A 逐条读取不可用时，完整格式整体数据按 27 记录头切分', () async {
      final link = _ScriptedLink();
      link.enqueue(0xA4, const [0x90, 0x00]); // 选择主文件 MF
      link.enqueue(0xA4, _sw9000(const [])); // 选择电子钱包 AID
      link.enqueue(0xB0, _sw9000(_publicFile()));
      link.enqueue(0xB0, _sw9000(_holderFile()));
      link.enqueue(0xB0, _sw9000(_managementFile()));
      link.enqueue(0x5C, const [0x00, 0x00, 0x27, 0x10, 0x90, 0x00]);
      link.enqueue(0xB2, _sw9000(_record())); // 0x18 交易明细整体读取
      link.enqueue(0xB2, const [0x6A, 0x83]); // 0x1A 记录 1：逐条读取不支持
      final rail = _railFullRecord();
      final bus = [
        0x27,
        0x02,
        0x7D,
        ...List.filled(11, 0x00),
        ..._busTransitRecordFilled(),
        ...List.filled(26, 0x00),
      ];
      link.enqueue(0xB2, _sw9000([...rail, ...bus])); // 0x1A 整体读取
      link.enqueue(0xB2, const [0x6A, 0x83]); // 0x1E 整体读取失败
      link.enqueue(0xB2, const [0x6A, 0x83]); // 0x1E 逐条读取失败

      final parsed = await _parseTu(link.call);

      expect(parsed, isNotNull);
      final varRecords = parsed!.transitProcessRecords
          .where((r) => r.sfi == 0x1A)
          .toList();
      expect(varRecords, hasLength(2));
      expect(varRecords[0].recordNumber, 1);
      expect(varRecords[0].recordName, '城市轨道应用信息记录');
      expect(varRecords[0].railTransit, isNotNull);
      expect(varRecords[0].railTransit!.exitAmountFen, 300);
      expect(varRecords[1].recordNumber, 2);
      expect(varRecords[1].busTransit, isNotNull); // 完整格式记录头命中，按偏移解析
    });
  });

  group('TUnionProcessParser 过程记录解析', () {
    const parser = TUnionProcessParser();

    test('0x1E 循环记录按已知布局完整解码', () {
      final trip = parser.parseCycleTrip(_cycleProcessRecord());

      expect(trip, isNotNull);
      expect(trip!.typeName, 'EP 出站/下车/出场等');
      expect(trip.appTypeCode, 0x01);
      expect(trip.appTypeName, '城市轨道交通');
      expect(trip.terminalId, '0000300089000340');
      expect(trip.lineStationCode, '08001900300000');
      expect(trip.lineCode, '0800'); // [0A-10] 前 4 位
      expect(trip.stationCode, '1900'); // 中间 4 位
      expect(trip.operatorCode, '3000'); // 后 4 位（余 2 位不展示）
      expect(trip.amountFen, 500);
      expect(trip.amountText, '5.00 元');
      expect(trip.balanceFen, 3585);
      expect(trip.balanceText, '35.85 元');
      expect(trip.time, DateTime(2024, 12, 29, 14, 17, 40));
      expect(trip.cityCode, '1000');
      expect(trip.acquirerId, '01011000FFFFFFFF');
    });

    test('0x1E 交易类型与应用分类码按标准表解码', () {
      final base = parser.parseCycleTrip(_cycleProcessRecord())!;
      expect(base.appTypeCode, 0x01);
      expect(base.appTypeLabel, '城市轨道交通');

      final entry = parser.parseCycleTrip(_cycleProcessRecord()..[0] = 0x03)!;
      expect(entry.typeName, 'EP 入站/上车/进场等');
      expect(entry.isEntry, isTrue);

      final consume = parser.parseCycleTrip(_cycleProcessRecord()..[0] = 0x05)!;
      expect(consume.typeName, 'EC 单次消费');
      expect(consume.isEntry, isFalse);

      final bus = parser.parseCycleTrip(_cycleProcessRecord()..[9] = 0x02)!;
      expect(bus.appTypeName, '公共汽电车');

      final reserved = parser.parseCycleTrip(
        _cycleProcessRecord()..[9] = 0x10,
      )!;
      expect(reserved.appTypeLabel, isNull);
      expect(reserved.appTypeName, '未知(0x10)');
    });

    test('行程状态短名：轨道进/出站、公交上/下车与未收录类型', () {
      expect(
        parser.parseCycleTrip(_cycleProcessRecord())!.statusShortName,
        '出站',
      );
      expect(
        parser
            .parseCycleTrip(_cycleProcessRecord()..[0] = 0x03)!
            .statusShortName,
        '进站',
      );
      final busEntry = _cycleProcessRecord()
        ..[0] = 0x03
        ..[9] = 0x02;
      expect(parser.parseCycleTrip(busEntry)!.statusShortName, '上车');
      expect(
        parser
            .parseCycleTrip(_cycleProcessRecord()..[9] = 0x02)!
            .statusShortName,
        '下车',
      );
      expect(
        parser
            .parseCycleTrip(_cycleProcessRecord()..[0] = 0x05)!
            .statusShortName,
        '单次消费',
      );
      // 未收录类型短名保持 null（展示层不替换，不猜测）
      expect(
        parser
            .parseCycleTrip(_cycleProcessRecord()..[0] = 0x0B)!
            .statusShortName,
        isNull,
      );
    });

    test('0x1E 未写入 / 过短 / 时间非法时返回 null（不猜测）', () {
      expect(parser.parseCycleTrip(const []), isNull);
      expect(parser.parseCycleTrip(List.filled(48, 0x00)), isNull);
      expect(parser.parseCycleTrip(List.filled(48, 0xFF)), isNull);
      expect(parser.parseCycleTrip(const [0x04, 0x01, 0x02]), isNull);
    });

    test('0x1A 记录过短时不解析（保持 null，不猜测）', () {
      final data = _varProcessRecord(0x01); // 10 字节占位数据
      expect(parser.parseRailTransit(1, data), isNull);
      expect(parser.parseRailTransit(2, data), isNull); // 非记录 1 恒为 null
      expect(parser.parseRailTransit(1, const []), isNull);
    });

    test('0x1A 记录：70 记录模板包裹时先剥离再解析', () {
      final rail = _railTransitRecord();
      final rec = parser.parseRailTransit(1, [0x70, rail.length, ...rail]);
      expect(rec, isNotNull);
      expect(rec!.statusCode, 0x02);
      expect(rec.entryCityCode, '2900');
      expect(rec.entryTime, DateTime(2026, 8, 8, 9, 6, 2));
      expect(rec.exitAmountFen, 300);

      final bus = _busTransitRecord();
      expect(parser.parseBusTransit(2, [0x70, bus.length, ...bus]), isNotNull);
    });

    test('0x1A 记录：多层嵌套 70 模板逐层剥离后再解析', () {
      final rail = _railTransitRecord();
      final nested = [0x70, rail.length + 2, 0x70, rail.length, ...rail];
      final rec = parser.parseRailTransit(1, nested);
      expect(rec, isNotNull);
      expect(rec!.statusCode, 0x02);
      expect(rec.entryCityCode, '2900');
      expect(rec.exitTime, DateTime(2026, 8, 8, 9, 12, 31));
      expect(rec.exitAmountFen, 300);
    });

    test('0x1A 记录：不足标准长度时按可用字节解析（越界字段为 null）', () {
      final railPartial = _railTransitRecord().sublist(0, 0x35); // 53 字节
      final rail = parser.parseRailTransit(1, railPartial);
      expect(rail, isNotNull);
      expect(rail!.entryTerminalId, '0000000000001A23');
      expect(rail.exitTerminalId, '0000000000001568');
      expect(rail.entryTime, isNull); // [0x35-0x3B] 越界
      expect(rail.exitAmountFen, isNull); // [0x51-0x54] 越界

      final busPartial = _busTransitRecord().sublist(0, 0x20); // 32 字节
      final bus = parser.parseBusTransit(2, busPartial);
      expect(bus, isNotNull);
      expect(bus!.entryTerminalId, '0000000000000000');
      expect(bus.entryTime, isNull); // [0x20-0x26] 越界
    });

    test('0x1A 记录 1：128 字节完整格式按记录头偏移解析', () {
      final rec = parser.parseRailTransit(1, _railFullRecord());
      expect(rec, isNotNull);
      expect(rec!.statusCode, 0x02);
      expect(rec.statusName, '出闸');
      expect(rec.entryCityCode, '2900'); // 字段体与 85 字节布局一致
      expect(rec.entryTime, DateTime(2026, 8, 8, 9, 6, 2));
      expect(rec.exitAmountFen, 300);
      expect(rec.issuerCustom, List.filled(29, '5A').join());
    });

    test('0x1A 记录 1：发卡机构自定义全零视为未读取到有效信息，不产出', () {
      final full = [..._railFullRecord()];
      full.fillRange(99, 128, 0x00); // 尾部自定义区写入全零
      final rec = parser.parseRailTransit(1, full);
      expect(rec, isNotNull);
      expect(rec!.issuerCustom, isNull);
    });

    test('0x1A 记录 1：完整格式被 70 模板包裹时先剥离再解析', () {
      final full = _railFullRecord();
      final rec = parser.parseRailTransit(1, [
        0x70,
        0x81,
        full.length,
        ...full,
      ]);
      expect(rec, isNotNull);
      expect(rec!.entryCityCode, '2900'); // 剥离模板后记录头偏移仍生效
      expect(rec.issuerCustom, List.filled(29, '5A').join());
    });

    test('0x1A 记录 1：记录头不合法时返回 null（不按错位偏移猜测）', () {
      final wrongNumber = [..._railFullRecord()];
      wrongNumber[1] = 0x02;
      expect(parser.parseRailTransit(1, wrongNumber), isNull);

      final wrongLength = [..._railFullRecord()];
      wrongLength[2] = 0x44;
      expect(parser.parseRailTransit(1, wrongLength), isNull);
    });

    test('0x1A 记录 1：交易状态 0x01 显示进闸', () {
      final body = [..._railTransitRecord()];
      body[0] = 0x01;
      expect(parser.parseRailTransit(1, body)!.statusName, '进闸');
    });

    test('0x1A 记录 2：完整格式（27 02 7D 记录头）命中后按偏移解析', () {
      final busFull = [0x27, 0x02, 0x7D, ...List.filled(0x7D, 0x00)];
      busFull[0x0F] =
          0x10; // Nonblank business body; header alone is not a trip.
      final rec = parser.parseBusTransit(2, busFull);
      expect(rec, isNotNull);
      expect(rec!.hasRecordHeader, isTrue);
      expect(rec.statusCode, 0x00);
    });

    test('0x1A 记录 2：携带 14 字节记录头时记录体偏移自动后移', () {
      final body = _busTransitRecordFilled(); // 按公共汽电车布局构造的非零 88 字节体
      final withHeader = [
        0x27, 0x02, 0x7D, 0x01, // 记录标识 / 记录长度 / 应用有效标识
        0x00, 0x00, // 互联互通交易标识 / 应用锁定标志
        ..._bcd('2026010100000001'), // [06-13] 交易流水号
        ...body,
        ...List.filled(26, 0x00), // 发卡机构自定义
      ];
      final rec = parser.parseBusTransit(2, withHeader);
      expect(rec, isNotNull);
      expect(rec!.hasRecordHeader, isTrue);
      expect(rec.statusCode, 0x02); // 记录体字段按后移偏移读取
      expect(rec.entryCityCode, '2900');
      expect(rec.entryTime, DateTime(2026, 8, 8, 9, 6, 2));
      expect(rec.transactionAmountFen, 300);
      expect(rec.mileage, 5);

      final bare = parser.parseBusTransit(2, body);
      expect(bare!.hasRecordHeader, isFalse);
      expect(rec.entryCityCode, bare.entryCityCode); // 体字段两种形态一致
      expect(rec.transactionAmountFen, bare.transactionAmountFen);
    });

    test('0x1A 记录 2：发卡机构自定义含数据时保留，全 0 时视为无有效信息', () {
      final filledTail = [..._busTransitRecord(), ...List.filled(26, 0x5A)];
      final rec = parser.parseBusTransit(2, filledTail);
      expect(rec, isNotNull);
      expect(rec!.hasRecordHeader, isFalse);
      expect(rec.hasIssuerCustomData, isTrue);
      expect(rec.issuerCustomHex, List.filled(26, '5A').join());

      final zeroTail = [..._busTransitRecord(), ...List.filled(26, 0x00)];
      expect(parser.parseBusTransit(2, zeroTail)!.hasIssuerCustomData, isFalse);
    });

    test('0x1A 记录 1：城市轨道应用信息记录按目标格式解码', () {
      final rec = parser.parseRailTransit(1, _railTransitRecord());
      expect(rec, isNotNull);
      expect(rec!.statusCode, 0x02);
      expect(rec.statusName, '出闸');
      expect(rec.issuerCustom, isNull); // 裸 85 字节字段体无记录头，不产出自定义区
      expect(rec.entryCityCode, '2900');
      expect(rec.exitCityCode, '2900');
      expect(rec.entryAgencyId, '0000000000000010');
      expect(rec.exitAgencyId, '0000000000000008');
      expect(rec.entryStationId, '0000000000000057');
      expect(rec.exitStationId, '0000000000000036');
      expect(rec.entryTerminalId, '0000000000001A23');
      expect(rec.exitTerminalId, '0000000000001568');
      expect(rec.entryTime, DateTime(2026, 8, 8, 9, 6, 2));
      expect(rec.entryTimeBcd, '20260808090602');
      expect(rec.exitTime, DateTime(2026, 8, 8, 9, 12, 31));
      expect(rec.exitTimeBcd, '20260808091231');
      expect(rec.annotateAmountFen, 0);
      expect(rec.entryLineCode, 0);
      expect(rec.exitLineCode, 0);
      expect(rec.entryAmountFen, 0);
      expect(rec.entryBalanceFen, 0);
      expect(rec.exitAmountFen, 300);
    });

    test('0x1A 记录 2：公共汽电车应用信息记录按目标格式解码', () {
      final rec = parser.parseBusTransit(2, _busTransitRecord());
      expect(rec, isNotNull);
      expect(rec!.statusCode, 0x00);
      expect(rec.statusName, '初始值');
      expect(rec.entryCityCode, '0000');
      expect(rec.entryAgencyId, '0000000000000000');
      expect(rec.entryOperatorCode, '0000');
      expect(rec.entryLineCode, '0000');
      expect(rec.entryStationCode, '00');
      expect(rec.entryTime, isNull);
      expect(rec.entryTimeBcd, '00000000000000');
      expect(rec.annotateAmountFen, 0);
      expect(rec.directionCode, 0);
      expect(rec.directionName, '未知方向');
      expect(rec.exitTime, isNull);
      expect(rec.exitTimeBcd, '00000000000000');
      expect(rec.transactionAmountFen, 0);
      expect(rec.mileage, 0);
      // 非记录 2 恒为 null；长度不足不解析
      expect(parser.parseBusTransit(1, _busTransitRecord()), isNull);
      expect(parser.parseBusTransit(2, _varProcessRecord(0x02)), isNull);
    });

    test('TransitRecord 目标格式：进出站配对与金额文本契约', () {
      final rec = TransitRecord(
        statusCode: 0x02,
        entryAgencyId: '0001',
        entryStationId: '08001900300000',
        entryTime: DateTime(2024, 12, 29, 8, 5, 0),
        exitAgencyId: '0001',
        exitStationId: '08001900300001',
        exitTime: DateTime(2024, 12, 29, 14, 17, 40),
        entryLineCode: 8,
        exitLineCode: 8,
        entryAmountFen: 800,
        exitAmountFen: 1800,
        transactionAmountFen: 200,
      );

      expect(rec.statusName, '出闸');
      expect(rec.entryAmountText, '8.00 元');
      expect(rec.exitAmountText, '18.00 元');
      expect(rec.transactionAmountText, '2.00 元');
      expect(rec.entryStationName, isNull); // 线路库接入前留空
      expect(rec.exitStationName, isNull);
      expect(rec.lineName, isNull);
    });
  });

  group('TerminalDecoder 终端编号解码', () {
    test('按规则切分城市/线路/站点', () {
      final rules = TerminalRuleSet.fromJson({
        'rules': [
          {
            'id': 'test-rule',
            'priority': 1,
            'match': {'terminalPrefix': '1234'},
            'layout': {
              'cityCode': [0, 4],
              'lineCode': [4, 7],
              'stationCode': [7, 12],
            },
            'note': '测试规则',
          },
        ],
      });
      final decoder = TerminalDecoder(rules);

      final loc = decoder.decode('123456789012');
      expect(loc, isNotNull);
      expect(loc!.ruleId, 'test-rule');
      expect(loc.cityCode, '1234');
      expect(loc.lineCode, '567');
      expect(loc.stationCode, '89012');
      expect(loc.hasLocation, isTrue);

      // 无匹配规则 → null（保持未知，不猜测）
      expect(decoder.decode('999999999999'), isNull);
      // 非 12 位十进制 → null
      expect(decoder.decode('123456'), isNull);
    });

    test('三个匹配条件全空的规则不生效（防空规则误配）', () {
      final rules = TerminalRuleSet.fromJson({
        'rules': [
          {
            'id': 'catch-all',
            'layout': {
              'lineCode': [0, 4],
            },
          },
        ],
      });
      expect(TerminalDecoder(rules).decode('123456789012'), isNull);
    });
  });

  group('StationCodeTable 站点代码表', () {
    // 数据集顺序刻意让公交在前、地铁在后，验证冲突时按类别优先级取地铁。
    final table = StationCodeTable.fromDatasets(const [
      StationDataset(
        file: 'Yunnan/Kunming/bus-tu.csv',
        cityCode: '3910',
        system: 'tu',
        kind: 'bus',
        codes: {
          '0231': StationCodeEntry(
            code: '0231',
            type: '公交',
            line: '31路',
            station: '某站',
          ),
        },
      ),
      StationDataset(
        file: 'Fujian/Fuzhou/metro-tu.csv',
        cityCode: '3910',
        system: 'tu',
        kind: 'metro',
        codes: {
          '02': StationCodeEntry(code: '02', type: '地铁', line: '2号线'),
          '0231': StationCodeEntry(
            code: '0231',
            type: '地铁',
            line: '2号线',
            station: '苏洋',
          ),
        },
      ),
      StationDataset(
        file: 'Guangdong/Guangzhou/bus-yct.csv',
        system: 'yct',
        kind: 'bus',
        codes: {
          '01001': StationCodeEntry(code: '01001', type: '公交', line: '1路'),
        },
      ),
    ]);

    test('按城市 + 编码精确查询，未收录返回 null（不猜测）', () {
      final entry = table.lookup(code: '0231', cityCode: '3910');
      expect(entry, isNotNull);
      expect(entry!.line, '2号线');
      expect(entry.station, '苏洋');
      expect(entry.displayLabel, '地铁 · 2号线 · 苏洋');
      expect(table.lookup(code: '0231', cityCode: '1100'), isNull);
      expect(table.lookup(code: '9999', cityCode: '3910'), isNull);
      expect(table.lookup(code: '0231', cityCode: null), isNull);
    });

    test('同编码多数据集冲突时保留高优先级类别（地铁 > 公交）', () {
      // 公交数据集先加载、地铁后加载；地铁优先级更高，应覆盖公交条目
      expect(table.lookup(code: '0231', cityCode: '3910')!.type, '地铁');
    });

    test('prefix 模式数据集（无城市键）不参与查询', () {
      expect(table.lookup(code: '01001', cityCode: '0100'), isNull);
    });

    test('资产缺失降级为空表', () {
      expect(
        StationCodeTable.fromDatasets(const [])
            .lookup(code: '02', cityCode: '3910'),
        isNull,
      );
      expect(
        StationCodeTable.empty.lookup(code: '02', cityCode: '3910'),
        isNull,
      );
    });
  });

  group('识别与分析引擎', () {
    final kb = KnowledgeBase.fromJsonStrings(
      cardPrefixes: jsonEncode({
        'entries': [
          {
            'prefix': '31050600',
            'issuer': '01283910',
            'cardName': '福路通·榕城通',
            'city': '福州市',
            'province': '福建省',
          },
        ],
      }),
      issuerFingerprints: jsonEncode({
        'entries': [
          {
            'issuerId': '1122334455667788',
            'cityCode': '3910',
            'cityName': '福州市',
            'operator': '示例运营方',
            'cardFamily': '测试卡',
          },
        ],
      }),
      terminalRules: jsonEncode({
        'rules': [
          {
            'id': 'r1',
            'match': {'terminalPrefix': '3910'},
            'layout': {
              'cityCode': [0, 4],
              'lineCode': [4, 6],
              'stationCode': [8, 10],
            },
          },
        ],
      }),
      stationCodes: StationCodeTable.fromDatasets(const [
        StationDataset(
          file: 'Fujian/Fuzhou/metro-tu.csv',
          cityCode: '3910',
          system: 'tu',
          kind: 'metro',
          codes: {
            '02': StationCodeEntry(code: '02', type: '地铁', line: '2号线'),
            '0231': StationCodeEntry(
              code: '0231',
              type: '地铁',
              line: '2号线',
              station: '苏洋',
            ),
          },
        ),
      ]),
    );

    for (final source in ['1E', '1A']) {
      test('$source 重复终端只给精确时间的交易补进站，不抢占其他日期交易', () {
        final older = DateTime(2026, 10, 27, 9);
        final newer = DateTime(2026, 10, 28, 9);
        final process = source == '1E'
            ? _entryRecord(time: older)
            : _railEntryRecord(time: older);
        final parsed = ParsedCard(
          parserName: 'reused terminal',
          info: const TUnionCardInfo(cityCode: '3910'),
          transactions: [
            _txn(seq: 2, time: newer, amountFen: 500, rawType: 9),
            _txn(seq: 1, time: older, amountFen: 0, rawType: 9),
          ],
          transitProcessRecords: [process],
          selectedAidHex: 'A000000632010105',
        );
        // The raw terminals differ between 0x18 and the transit application;
        // make the reusable POS explicit without changing either timestamp.
        final withPos = source == '1E'
            ? TUnionProcessRecord(
                sfi: 0x1E,
                recordNumber: 1,
                recordName: 'synthetic reused terminal',
                raw: const [],
                trip: TUnionTripRecord(
                  typeCode: 3,
                  terminalId: '0000999999999999',
                  appTypeCode: 1,
                  lineStationCode: process.trip!.lineStationCode,
                  amountFen: 0,
                  balanceFen: 10000,
                  time: older,
                  cityCode: '3910',
                ),
              )
            : TUnionProcessRecord(
                sfi: 0x1A,
                recordNumber: 1,
                recordName: 'synthetic reused terminal',
                raw: const [],
                railTransit: TransitRecord(
                  statusCode: 1,
                  entryTime: older,
                  entryTerminalId: '0000999999999999',
                  entryCityCode: '3910',
                  entryStationId: process.railTransit!.entryStationId,
                ),
              );
        final trips = AnalysisEngine(kb)
            .analyze(
              ParsedCard(
                parserName: parsed.parserName,
                info: parsed.info,
                transactions: parsed.transactions,
                transitProcessRecords: [withPos],
                selectedAidHex: parsed.selectedAidHex,
              ),
            )
            .trips;
        expect(trips.first.isEntry, isFalse);
        expect(trips.first.displayProcessKey, isNull);
        expect(trips.first.displayApplicationKey, isNull);
        expect(trips.last.isEntry, isTrue);
        expect(
          source == '1E'
              ? trips.last.displayProcessKey
              : trips.last.displayApplicationKey,
          isNotNull,
        );
        expect(trips.map((trip) => trip.amountFen), [500, 0]);
      });
    }

    test('卡片名称：发卡机构标识前 8 位反查卡前缀库', () {
      // 前 8 位为发卡机构代码（issuer 字段）→ 直接命中
      expect(
        kb.cardPrefixes.lookupByIssuerId('01283910AABBCCDD')?.cardName,
        '福路通·榕城通',
      );
      // 小写、带分隔符同样可识别
      expect(
        kb.cardPrefixes.lookupByIssuerId('01283910-aabb-ccdd')?.cardName,
        '福路通·榕城通',
      );
      // 前 8 位为 IIN（31 开头）→ 回退按 prefix 字段命中
      expect(
        kb.cardPrefixes.lookupByIssuerId('31050600AABBCCDD')?.cardName,
        '福路通·榕城通',
      );
      expect(kb.cardPrefixes.lookupByIssuerId('1122334455667788'), isNull);
      expect(kb.cardPrefixes.lookupByIssuerId(null), isNull);
    });

    test('指纹 + 城市码证据融合', () {
      final engine = AnalysisEngine(kb);
      final parsed = const ParsedCard(
        parserName: 't',
        info: TUnionCardInfo(issuerId: '1122334455667788', cityCode: '3910'),
        transactions: [],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      expect(result.identity.cityName, '福州市');
      expect(result.identity.provinceName, '福建省');
      expect(result.identity.operatorName, '示例运营方');
      expect(result.identity.cardFamily, '测试卡');
      expect(result.identity.confidence, closeTo(0.85, 0.001));
      expect(result.identity.evidence, hasLength(2));
    });

    test('证据冲突产生异常；过期卡片符合性判定失败', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: TUnionCardInfo(
          issuerId: '1122334455667788',
          cityCode: '1100',
          effectiveDate: DateTime(2024, 1, 1),
          expireDate: DateTime(2024, 12, 31),
          balanceFen: 10000,
        ),
        transactions: [
          _txn(seq: 1, time: DateTime(2024, 5, 1), amountFen: 200),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      expect(
        result.anomalies.any((a) => a.code == 'identity-conflict'),
        isTrue,
      );
      expect(result.anomalies.any((a) => a.code == 'card-expired'), isTrue);
      expect(result.compliance.scorePercent, inInclusiveRange(0, 100));
      expect(
        result.compliance.items.any(
          (i) => i.id == 'not-expired' && i.status == ComplianceStatus.fail,
        ),
        isTrue,
      );
      expect(result.trips, hasLength(1));
      // 终端 999… 不匹配规则 → 线路保持 null（不猜测）
      expect(result.trips.first.lineLabel, isNull);
    });

    test('行程按时间倒序排列', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(),
        transactions: [
          _txn(seq: 1, time: DateTime(2024, 5, 1), amountFen: 100),
          _txn(seq: 2, time: DateTime(2024, 6, 1), amountFen: 200),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));
      expect(result.trips.first.time, DateTime(2024, 6, 1));
    });

    test('充值交易：行程保留充值类型，金额按收入展示（+）', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(),
        transactions: [
          _txn(
            seq: 1,
            time: DateTime(2024, 5, 1),
            amountFen: 5000,
            rawType: 0x02,
          ),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      final trip = result.trips.single;
      expect(trip.typeName, '充值');
      expect(trip.isConsume, isFalse);
      expect(trip.amountText, '+¥50.00');
    });

    for (final byPos in [false, true]) {
      test('充值与乘车过程按交易类型分配，同一终端 POS 兜底=$byPos', () {
        final time = DateTime(2024, 5, 1, 8, 30);
        final processTime = byPos ? time.add(const Duration(minutes: 5)) : time;
        const walletPos = '300089000340';
        final boarding = _entryRecord(time: processTime, appTypeCode: 0x02);
        final load = _entryRecord(
          time: processTime,
          typeCode: 0x0A,
          appTypeCode: 0x02,
          amountFen: 5000,
        );
        final side = _busEntryRecord(
          time: processTime,
          terminalId: '0000300089000340',
        );
        final card = ParsedCard(
          parserName: 't',
          info: const TUnionCardInfo(),
          transactions: [
            _txn(
              seq: 2,
              time: time,
              amountFen: 5000,
              rawType: 0x02,
              terminalId: walletPos,
            ),
            _txn(
              seq: 1,
              time: time,
              amountFen: 0,
              rawType: 0x09,
              terminalId: walletPos,
            ),
          ],
          transitProcessRecords: [boarding, load, side],
          selectedAidHex: 'A000000632010105',
        );
        final trips = AnalysisEngine(kb).analyze(card).trips;
        final recharge = trips.first;
        final ride = trips.last;
        expect(recharge.displayProcessKey, cycleDisplayKey(load.trip!));
        expect(recharge.displayApplicationKey, isNull);
        expect(recharge.isEntry, isFalse);
        expect(recharge.typeName, '充值');
        expect(recharge.amountText, '+¥50.00');
        expect(recharge.matchedProcessTrip, byPos ? isNull : same(load.trip));
        expect(ride.displayProcessKey, cycleDisplayKey(boarding.trip!));
        expect(ride.displayApplicationKey, isNotNull);
        expect(ride.rideStatusName, '上车');
      });
    }

    test('只有充值过程时，同秒消费不占用后续充值的 1E 记录', () {
      final time = DateTime(2024, 5, 1, 8, 30);
      final load = _entryRecord(time: time, typeCode: 0x09, amountFen: 5000);
      final card = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(),
        transactions: [
          _txn(seq: 2, time: time, amountFen: 5000),
          _txn(seq: 1, time: time, amountFen: 5000, rawType: 0x02),
        ],
        transitProcessRecords: [load],
        selectedAidHex: 'A000000632010105',
      );
      final trips = AnalysisEngine(kb).analyze(card).trips;
      expect(trips.first.displayProcessKey, isNull);
      expect(trips.last.displayProcessKey, cycleDisplayKey(load.trip!));
    });

    test('八达通 HKD 账户元数据不改标 TU 观察、行程与合规明细', () {
      final octopusKb = KnowledgeBase.fromJsonStrings(
        cardPrefixes: jsonEncode({
          'entries': [
            {
              'prefix': '31048500',
              'cardName': '八达通-全国通卡',
              'city': '香港',
              'currency': 'HKD',
            },
          ],
        }),
      );
      final engine = AnalysisEngine(octopusKb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(
          applicationSerial: '03104850000000001234', // 前 8 位 31048500
          balanceFen: 5340,
        ),
        transactions: [
          _txn(seq: 1, time: DateTime(2024, 5, 1), amountFen: 200),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      expect(result.currency.code, 'CNY');
      expect(result.wallet.balanceText, '¥53.40');
      expect(result.trips.single.amountText, '-¥2.00');
      expect(
        result.compliance.items.firstWhere((i) => i.id == 'balance').detail,
        '余额 53.40 元',
      );
    });

    test('前缀库声明货币的卡片：余额、行程与合规明细按声明货币展示', () {
      final foreignKb = KnowledgeBase.fromJsonStrings(
        cardPrefixes: jsonEncode({
          'entries': [
            {
              'prefix': '99999999',
              'cardName': '示例外币卡',
              'city': '示例城市',
              'currency': 'HKD',
            },
          ],
        }),
      );
      final engine = AnalysisEngine(foreignKb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(
          applicationSerial: '99999999000000001234',
          balanceFen: 5340,
        ),
        transactions: [
          _txn(seq: 1, time: DateTime(2024, 5, 1), amountFen: 200),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      expect(result.currency.code, 'HKD');
      expect(result.wallet.balanceText, 'HK\$53.40');
      expect(result.trips.single.amountText, '-HK\$2.00');
      expect(
        result.compliance.items.firstWhere((i) => i.id == 'balance').detail,
        '余额 53.40 港元',
      );
    });

    test('前缀库未声明货币的卡片：金额保持人民币缺省口径', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(balanceFen: 100),
        transactions: [
          _txn(seq: 1, time: DateTime(2024, 5, 1), amountFen: 200),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      expect(result.currency.code, 'CNY');
      expect(result.wallet.balanceText, '¥1.00');
      expect(result.trips.single.amountText, '-¥2.00');
    });

    test('0 元交易配对 0x1E 入站记录：标记进站并补齐线路/站点', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(cityCode: '3910'),
        transactions: [
          _txn(seq: 1, time: DateTime(2024, 5, 1, 8, 30), amountFen: 0),
        ],
        transitProcessRecords: [
          _entryRecord(time: DateTime(2024, 5, 1, 8, 30)),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      final trip = result.trips.single;
      expect(trip.isEntry, isTrue);
      expect(trip.lineLabel, '2号线'); // "90020031…" 分段布局 → "0231" 查表
      expect(trip.stationLabel, '苏洋');
      expect(trip.appTypeName, '城市轨道交通');
    });

    test('复合消费（0x09）配对 0x1E 出站：产出状态短名与交易城市码', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(cityCode: '3910'),
        transactions: [
          _txn(
            seq: 1,
            time: DateTime(2024, 12, 29, 14, 17, 40),
            amountFen: 500,
            rawType: 0x09,
          ),
        ],
        transitProcessRecords: [
          TUnionProcessRecord(
            sfi: 0x1E,
            recordNumber: 1,
            recordName: '循环记录 1',
            raw: const [],
            trip: const TUnionProcessParser().parseCycleTrip(
              _cycleProcessRecord(),
            ),
          ),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      final trip = result.trips.single;
      expect(trip.isConsume, isTrue);
      expect(trip.rideStatusName, '出站'); // EP 出站（城市轨道交通）
      expect(trip.cityCode, '1000'); // 0x1E 受理方城市代码（原样保留）
    });

    test('复合消费（0x09）未配对 0x1E：状态短名与城市码保持 null（不猜测）', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(cityCode: '3910'),
        transactions: [
          _txn(
            seq: 1,
            time: DateTime(2024, 5, 1),
            amountFen: 200,
            rawType: 0x09,
          ),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      final trip = result.trips.single;
      expect(trip.rideStatusName, isNull);
      expect(trip.cityCode, isNull);
    });

    test('0 元交易无 0x1E 入站记录配对：不标记进站（不猜测）', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(cityCode: '3910'),
        transactions: [
          _txn(seq: 1, time: DateTime(2024, 5, 1, 8, 30), amountFen: 0),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      final trip = result.trips.single;
      expect(trip.isEntry, isFalse);
      expect(trip.stationLabel, isNull); // 配对未命中 → 无 0x1E 注解补齐
    });

    test('0 元交易配对 0x1A 记录 1 进站：标记进站并补齐进站城市/站点', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(cityCode: '3910'),
        transactions: [
          _txn(seq: 1, time: DateTime(2024, 5, 1, 8, 30), amountFen: 0),
        ],
        transitProcessRecords: [
          _railEntryRecord(time: DateTime(2024, 5, 1, 8, 30)),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      final trip = result.trips.single;
      expect(trip.isEntry, isTrue);
      expect(trip.cityName, '福州市'); // 进闸城市 3910 → 城市表
      expect(trip.stationLabel, '0800190030000123'); // 进闸站点原始编码
      expect(trip.lineLabel, isNull); // 0x1A 记录不产出线路（不猜测）
    });

    for (final byPos in [false, true]) {
      test('两来源独立关联、金额不等不产生余额锚点，POS=$byPos', () {
        final time = DateTime(2024, 5, 1, 8, 30);
        final extendedTime = byPos
            ? time.add(const Duration(minutes: 10))
            : time;
        final process = _entryRecord(time: extendedTime, amountFen: 123);
        final rail = TUnionProcessRecord(
          sfi: 0x1A,
          recordNumber: 1,
          recordName: 'rail',
          raw: const [],
          railTransit: TransitRecord(
            statusCode: 2,
            entryTime: time.subtract(const Duration(hours: 1)),
            exitTime: extendedTime,
            exitTerminalId: '0000300089000340',
            exitCityCode: '3910',
            exitStationId: '0231',
            exitAmountFen: 456,
          ),
        );
        final card = ParsedCard(
          parserName: 't',
          info: const TUnionCardInfo(),
          transactions: [
            _txn(
              seq: 1,
              time: time,
              amountFen: 999,
              terminalId: byPos ? '300089000340' : '111111111111',
            ),
          ],
          transitProcessRecords: [process, rail],
          selectedAidHex: 'A000000632010105',
        );
        final trip = AnalysisEngine(kb).analyze(card).trips.single;
        expect(trip.displayProcessKey, isNotNull);
        expect(trip.displayApplicationKey, isNotNull);
        expect(trip.time, time);
        expect(trip.amountFen, 999);
        expect(trip.matchedProcessTrip, isNull);
        expect(trip.balanceAfterFen, isNull);
        expect(trip.isEntry, isTrue); // 1E 优先于 1A 出站状态
        final stream = buildTripStream(
          trips: [trip],
          rails: [rail.railTransit!],
          processTrips: [process.trip!],
        );
        expect(stream, hasLength(2));
        expect(stream.whereType<RailRecordEntry>().single.isEntry, isTrue);
      });
    }
    test('跨日同 POS 保留站点关联和独立的 1E 公交扣款', () {
      final moment = DateTime(2026, 10, 2, 8);
      final cycle = TUnionTripRecord(
        typeCode: 6,
        terminalId: '0000300089000340',
        appTypeCode: 2,
        lineStationCode: '00010002000300',
        amountFen: 200,
        balanceFen: 9000,
        time: moment.subtract(const Duration(days: 1)),
      );
      final card = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(),
        transactions: [
          _txn(
            seq: 2,
            time: moment,
            amountFen: 300,
            terminalId: '300089000340',
          ),
        ],
        transitProcessRecords: [
          TUnionProcessRecord(
            sfi: 0x1E,
            recordNumber: 1,
            recordName: '循环记录 1',
            raw: const [],
            trip: cycle,
          ),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final trip = AnalysisEngine(kb).analyze(card).trips.single;
      expect(trip.displayProcessKey, isNotNull);
      expect(trip.matchedProcessTrip, isNull);
      final stream = buildTripStream(trips: [trip], processTrips: [cycle]);
      expect(stream.map((row) => row.time), [moment, cycle.time]);
      expect(stream.last, isA<ProcessTripEntry>());
    });

    test('0x1A 与 0x1E 均可配对：0x1E 注解优先', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(cityCode: '3910'),
        transactions: [
          _txn(seq: 1, time: DateTime(2024, 5, 1, 8, 30), amountFen: 0),
        ],
        transitProcessRecords: [
          _railEntryRecord(time: DateTime(2024, 5, 1, 8, 30)),
          _entryRecord(time: DateTime(2024, 5, 1, 8, 30)),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      final trip = result.trips.single;
      expect(trip.isEntry, isTrue);
      expect(trip.lineLabel, '2号线'); // 0x1E 注解查表结果
      expect(trip.stationLabel, '苏洋'); // 不用 0x1A 原始编码兜底
      expect(trip.appTypeName, '城市轨道交通');
    });

    test('0x1A进站金额不同仍按时间融合，不改变基础金额', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(cityCode: '3910'),
        transactions: [
          _txn(seq: 1, time: DateTime(2024, 5, 1, 8, 30), amountFen: 0),
        ],
        transitProcessRecords: [
          _railEntryRecord(
            time: DateTime(2024, 5, 1, 8, 30),
            entryAmountFen: 200,
          ),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      final trip = result.trips.single;
      expect(trip.isEntry, isTrue);
      expect(trip.displayApplicationKey, isNotNull);
      expect(trip.amountFen, 0);
      expect(trip.matchedProcessTrip, isNull);
    });

    test('0 元交易配对 0x1A 记录 2 上车：标记进站并补齐进站城市/站点', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(cityCode: '3910'),
        transactions: [
          _txn(seq: 1, time: DateTime(2024, 5, 1, 8, 30), amountFen: 0),
        ],
        transitProcessRecords: [
          _busEntryRecord(time: DateTime(2024, 5, 1, 8, 30)),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      final trip = result.trips.single;
      expect(trip.isEntry, isTrue);
      expect(trip.cityName, '福州市');
      expect(trip.stationLabel, '02'); // 上车站点原始编码
    });

    test('终端解码编码 → 站点代码表补齐线路/站点名称', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(cityCode: '3910'),
        transactions: [
          _txn(
            seq: 1,
            time: DateTime(2024, 5, 1),
            amountFen: 200,
            // 12 位终端号（6 字节 BCD）：城市 3910 / 线路 02 / 站点 31
            terminalId: '391002003100',
          ),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      final trip = result.trips.first;
      expect(trip.location, isNotNull);
      expect(trip.location!.lineCode, '02');
      expect(trip.location!.stationCode, '31');
      expect(trip.cityName, '福州市');
      // 候选编码 "02"+"31" 拼接为 "0231" 命中站点代码表
      expect(trip.lineLabel, '2号线');
      expect(trip.stationLabel, '苏洋');
      expect(trip.stationType, '地铁');
    });

    test('站点未收录时保持原始编码（不猜测）', () {
      final engine = AnalysisEngine(kb);
      final parsed = ParsedCard(
        parserName: 't',
        info: const TUnionCardInfo(cityCode: '3910'),
        transactions: [
          _txn(
            seq: 1,
            time: DateTime(2024, 5, 1),
            amountFen: 100,
            // 12 位终端号：城市 3910 / 线路 02 / 站点 99（"0299"/"99" 未收录）
            terminalId: '391002999999',
          ),
        ],
        selectedAidHex: 'A000000632010105',
      );
      final result = engine.analyze(parsed, now: DateTime(2026, 10, 7));

      final trip = result.trips.first;
      expect(trip.lineLabel, '2号线'); // "02" 单独命中线路条目
      expect(trip.stationLabel, '99'); // "0299"/"99" 未收录 → 回退原始编码
    });
  });
}

/// 按 INS 字节匹配的脚本化 APDU 链路（无需真机）。
class _ScriptedLink {
  final Map<int, List<List<int>>> _queues = {};
  bool _transactionBulkSucceeded = false;

  void enqueue(int ins, List<int> resp) =>
      _queues.putIfAbsent(ins, () => []).add(resp);

  Future<List<int>> call(List<int> apdu) async {
    final ins = apdu.length > 1 ? apdu[1] : -1;
    // These legacy fixtures describe the complete 0x18 file in their bulk
    // response. Its continuation ends here; later B2 responses belong to 1A/1E.
    // Individual-only fixtures still consume their explicitly queued records.
    if (ins == 0xB2 && apdu[3] == 0xC4 && _transactionBulkSucceeded) {
      return const [0x6A, 0x83];
    }
    final queue = _queues[ins];
    if (queue == null || queue.isEmpty) return const [0x6A, 0x82];
    final response = queue.removeAt(0);
    if (ins == 0xB2 && apdu[3] == 0xC5) {
      _transactionBulkSucceeded =
          response.length >= 2 &&
          response[response.length - 2] == 0x90 &&
          response.last == 0;
    }
    return response;
  }
}

List<int> _sw9000(List<int> data) => [...data, 0x90, 0x00];

/// 将十进制数字串按压缩 BCD（每字节两位、高位半字节在前）打包为字节序列。
/// 若长度为奇数，则最高字节补 0 前导。
List<int> _bcd(String digits) {
  if (digits.length.isOdd) digits = '0$digits';
  return [
    for (var i = 0; i < digits.length; i += 2)
      (int.parse(digits[i]) << 4) | int.parse(digits[i + 1]),
  ];
}

_ScriptedLink _baseLink({List<int>? b2Response}) {
  final link = _ScriptedLink();
  link.enqueue(0xA4, const [0x90, 0x00]); // 选择主文件 MF
  link.enqueue(0xA4, _sw9000(const [])); // 选择电子钱包 AID
  link.enqueue(0xB0, _sw9000(_publicFile()));
  link.enqueue(0xB0, _sw9000(_holderFile()));
  link.enqueue(0xB0, _sw9000(_managementFile()));
  link.enqueue(0x5C, const [0x00, 0x00, 0x27, 0x10, 0x90, 0x00]);
  link.enqueue(
    0xB2,
    b2Response ?? _sw9000([..._record(), ..._record(seq: 2, day: 2)]),
  );
  return link;
}

List<int> _publicFile() {
  final b = List.filled(30, 0);
  for (var i = 0; i < 8; i++) {
    b[i] = 0x11 * (i + 1);
  }
  b[8] = 0x01;
  b[9] = 0x01;
  const serial = [0x03, 0x10, 0, 0, 0, 0, 0, 0, 0, 1];
  for (var i = 0; i < 10; i++) {
    b[10 + i] = serial[i];
  }
  b[20] = 0x20;
  b[21] = 0x24;
  b[22] = 0x01;
  b[23] = 0x01; // 20240101
  b[24] = 0x20;
  b[25] = 0x29;
  b[26] = 0x12;
  b[27] = 0x31; // 20291231
  b[28] = 0xAA;
  b[29] = 0xBB;
  return b;
}

List<int> _holderFile() {
  final b = List.filled(55, 0);
  b[0] = 0x01;
  b[54] = 0x01;
  return b;
}

List<int> _managementFile() {
  final b = List.filled(60, 0);
  b[6] = 0x39;
  b[7] = 0x10; // 城市代码 3910
  b[10] = 0x01;
  return b;
}

List<int> _record({
  int seq = 1,
  int amountFen = 4660,
  int day = 1,
  int rawType = 0x06,
}) => [
  (seq >> 8) & 0xFF,
  seq & 0xFF,
  0, 0, 0,
  (amountFen >> 24) & 0xFF,
  (amountFen >> 16) & 0xFF,
  (amountFen >> 8) & 0xFF,
  amountFen & 0xFF,
  rawType,
  0x12, 0x34, 0x56, 0x78, 0x90, 0x12, // 终端 123456789012
  0x20, 0x24, 0x05, day, // 2024050d
  0x08, 0x30, 0x00, // 08:30:00
];

TUnionTransaction _txn({
  required int seq,
  required DateTime time,
  required int amountFen,
  String terminalId = '999999999999',
  int rawType = 0x06,
}) => TUnionTransaction(
  sequence: seq,
  overdraftLimitFen: 0,
  amountFen: amountFen,
  rawType: rawType,
  terminalId: terminalId,
  time: time,
);

List<int> _varProcessRecord(int type) => [
  type,
  0x02,
  0x20,
  0x24,
  0x05,
  0x01,
  0x00,
  0x78,
  0x35,
  0x09,
];

/// 0x1E 入站类记录（EC 0x01 / EP 0x03）模型构造：进站不承载扣费金额
/// （默认 0 分）；线路和站点代码按福州分段布局 "90020031000000" →
/// 第 3-4 位线路 "02" + 第 7-8 位站点 "31" → 编码 "0231" 查表。
TUnionProcessRecord _entryRecord({
  required DateTime time,
  int amountFen = 0,
  int typeCode = 0x03,
  int appTypeCode = 0x01,
}) => TUnionProcessRecord(
  sfi: 0x1E,
  recordNumber: 1,
  recordName: '循环记录 1',
  raw: const [],
  trip: TUnionTripRecord(
    typeCode: typeCode,
    terminalId: '0000300089000340',
    appTypeCode: appTypeCode,
    lineStationCode: '90020031000000',
    amountFen: amountFen,
    balanceFen: 5340,
    time: time,
    cityCode: '3910',
  ),
);

/// 0x1A 记录 1（城市轨道应用信息记录）进站模型构造：进闸城市 3910，
/// 进闸站点 0800190030000123（线路库接入前仅产出原始编码）；进站交易
/// 金额默认 0 分（进站不承载扣费金额）。
TUnionProcessRecord _railEntryRecord({
  required DateTime time,
  int? entryAmountFen = 0,
}) => TUnionProcessRecord(
  sfi: 0x1A,
  recordNumber: 1,
  recordName: '城市轨道应用信息记录',
  raw: const [],
  railTransit: TransitRecord(
    statusCode: 0x02,
    entryCityCode: '3910',
    entryStationId: '0800190030000123',
    entryTime: time,
    entryAmountFen: entryAmountFen,
  ),
);

/// 0x1A 记录 2（公共汽电车应用信息记录）上车模型构造：上车城市 3910，
/// 上车站点原始编码 02。
TUnionProcessRecord _busEntryRecord({
  required DateTime time,
  String? terminalId,
}) => TUnionProcessRecord(
  sfi: 0x1A,
  recordNumber: 2,
  recordName: '公共汽电车应用信息记录',
  raw: const [],
  busTransit: BusTransitRecord(
    statusCode: 0x02,
    entryCityCode: '3910',
    entryStationCode: '02',
    entryTime: time,
    entryTerminalId: terminalId,
  ),
);

/// 0x1A 记录 1 示例数据（85 字节，按目标输出格式构造，仅用于验证解析偏移）：
/// 出站；进/出闸城市码 2900；2026-08-08 09:06:02 进站 / 09:12:31 出站；
/// 出站交易金额 300 分。
List<int> _railTransitRecord() => [
  0x02, // 交易状态：出站
  0x29, 0x00, 0x29, 0x00, // 进/出闸城市代码 2900
  ...List.filled(7, 0), 0x10, // 进闸机构标识
  ...List.filled(7, 0), 0x08, // 出闸机构标识
  ...List.filled(7, 0), 0x57, // 进闸站点
  ...List.filled(7, 0), 0x36, // 出闸站点
  ...List.filled(6, 0), 0x1A, 0x23, // 进闸终端编号
  ...List.filled(6, 0), 0x15, 0x68, // 出闸终端编号
  0x20, 0x26, 0x08, 0x08, 0x09, 0x06, 0x02, // 进站时间
  0x20, 0x26, 0x08, 0x08, 0x09, 0x12, 0x31, // 出站时间
  0x00, 0x00, 0x00, 0x00, // 标注金额
  0x00, 0x00, // 入/出站线路号
  0x00, 0x00, 0x00, 0x00, // 进站交易金额
  0x00, 0x00, 0x00, 0x00, // 进站钱包余额
  0x00, 0x00, 0x01, 0x2C, // 出站交易金额 300 分
];

/// 0x1A 记录 1 完整格式示例数据（128 字节）：27 记录头（14 字节）+
/// 85 字节字段体 + 29 字节发卡机构自定义。记录头：应用有效标识 01、
/// 互联互通交易标识 01、应用锁定标志 00、交易流水号 0000000000000001。
List<int> _railFullRecord() => [
  0x27, 0x01, 0x7D, // 记录 ID / 记录号 / 记录长度（125 = 128 − 3）
  0x01, 0x01, 0x00, // 应用有效标识 / 互联互通交易标识 / 应用锁定标志
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, // 交易流水号（BCD）
  ..._railTransitRecord(), // 字段体 85 字节
  ...List.filled(29, 0x5A), // 发卡机构自定义
];

/// 最小非空公交体：车辆号有值，其余字段保留初始值以验证空字段解码。
/// 全空记录的过滤由 tunion_empty_application_record_test 覆盖。
List<int> _busTransitRecord() => List.filled(88, 0x00)..[0x17] = 1;

/// 0x1A 记录 2 示例数据（88 字节，按公共汽电车记录体布局构造的非零记录体）。
List<int> _busTransitRecordFilled() => [
  0x02, // [00] 交易状态
  0x29, 0x00, // [01-02] 上车城市代码 2900
  ...List.filled(7, 0), 0x10, // [03-0A] 上车机构标识
  0x00, 0x01, // [0B-0C] 上车运营商代码
  0x00, 0x08, // [0D-0E] 上车线路号
  0x02, // [0F] 上车站点
  ...List.filled(7, 0), 0x23, // [10-17] 上车车辆号
  ...List.filled(6, 0), 0x1A, 0x5A, // [18-1F] 上车终端编号
  0x20, 0x26, 0x08, 0x08, 0x09, 0x06, 0x02, // [20-26] 上车时间
  0x00, 0x00, 0x01, 0x2C, // [27-2A] 标注金额 300 分
  0x00, // [2B] 方向标识
  0x29, 0x00, // [2C-2D] 下车城市代码 2900
  ...List.filled(7, 0), 0x08, // [2E-35] 下车机构标识
  0x00, 0x01, // [36-37] 下车运营商代码
  0x00, 0x08, // [38-39] 下车线路号
  0x03, // [3A] 下车站点
  ...List.filled(7, 0), 0x36, // [3B-42] 下车车辆号
  ...List.filled(6, 0), 0x15, 0x68, // [43-4A] 下车终端编号
  0x20, 0x26, 0x08, 0x08, 0x09, 0x12, 0x31, // [4B-51] 下车时间
  0x00, 0x00, 0x01, 0x2C, // [52-55] 交易金额 300 分
  0x00, 0x05, // [56-57] 乘车里程 5
];

/// 0x1E 循环记录示例数据（48 字节）：出站 · 城市轨道交通 · 交易金额 500 分 ·
/// 交易后余额 3585 分 · 2024-12-29 14:17:40 · 城市码 1000。
/// 仅用于验证字段布局，为构造示例数据。
List<int> _cycleProcessRecord() => [
  0x04, // 交易类型
  0x00, 0x00, 0x30, 0x00, 0x89, 0x00, 0x03, 0x40, // 终端编号
  0x01, // 应用分类码：城市轨道交通
  0x08, 0x00, 0x19, 0x00, 0x30, 0x00, 0x00, // 线路和站点代码
  0x00, 0x00, 0x01, 0xF4, // 交易金额 500 分
  0x00, 0x00, 0x0E, 0x01, // 交易后余额 3585 分
  0x20, 0x24, 0x12, 0x29, 0x14, 0x17, 0x40, // 交易时间 2024-12-29 14:17:40
  0x10, 0x00, // 城市代码
  0x01, 0x01, 0x10, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, // 收单机构代码
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // 保留
];
