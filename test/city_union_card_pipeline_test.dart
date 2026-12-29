import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_models.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_reader.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';

import 'support/hex_fixture.dart';
import 'support/reader_apdu.dart';
import 'support/reader_cu.dart';

/// 驱动新模块 CU 单元完成一次识读（等价原 CityUnionParser.parse()，
/// APDU 序列完全一致；老模块已移除，测试改为直接调用单元）。
Future<ParsedCard?> _parseCu(LocalTransceive link) async {
  final apdu = ApduExchange(transceive: link);
  final info = CardInfo();
  final records = <ApduRecord>[];
  final cu = CommonUnitCu(apdu);
  if (!await cu.select(info, records)) return null;
  return cu.read(info, records);
}

void main() {
  test(
    'conflicting CU purse selectors preserve both raw values and no balance',
    () async {
      final info = CardInfo();
      final cu = CommonUnitCu(
        ApduExchange(
          transceive: (command) async {
            if (command[1] == 0xA4) return [0x90, 0];
            if (command[1] == 0xB0 && command[2] == 0x95) {
              return sw9000(cuPublicFile());
            }
            if (command[1] == 0x5C) return sw9000([0, 0, 0, command[3]]);
            return [0x6A, 0x82];
          },
        ),
      );
      expect(await cu.select(info, []), isTrue);
      final card = (await cu.read(info, [], readBalance: true))!;
      expect(card.info.balanceFen, isNull);
      expect(info.observedBalance, isNull);
      expect(cu.balanceResponses, {'02': '00000002', '01': '00000001'});
    },
  );
  group('CU SELECT 兼容严格 APDU（合成状态字）', () {
    const commands = [
      '00A40000023F0000',
      '00A40000023F00',
      '00A4040009A0000000038698070100',
      '00A4040009A00000000386980701',
      '80A4040009A0000000038698070100',
      '80A4040009A00000000386980701',
    ];
    // 仅复现已知 SELECT 状态字，不含实卡卡号或交易数据。
    const rejected = [
      [0x6A, 0x86],
      [0x6A, 0x86],
      [0x6A, 0x82],
      [0x6A, 0x82],
      [0x6E, 0x00],
      [0x6E, 0x00],
    ];
    for (final successAt in [2, 3, 4, 5, -1]) {
      test('日志失败分支有界选择 successAt=$successAt', () async {
        await _selectExact([
          for (var i = 0; i < (successAt < 0 ? 6 : successAt + 1); i++)
            (commands[i], i == successAt ? [0x90, 0] : rejected[i]),
        ], succeeds: successAt >= 0);
      });
    }
    test('MF 无Le恢复后 CU 主策略成功', () async {
      await _selectExact([
        (commands[0], rejected[0]),
        (commands[1], [0x90, 0]),
        (commands[2], [0x90, 0]),
      ], succeeds: true);
    });
    test('原成功路径没有额外尝试', () async {
      await _selectExact([
        (commands[0], [0x90, 0]),
        (commands[2], [0x90, 0]),
      ], succeeds: true);
    });
    for (var failAt = 0; failAt < commands.length; failAt++) {
      test('SELECT 传输异常立即停止 step=$failAt', () async {
        await _selectExact([
          for (var i = 0; i <= failAt; i++)
            (
              commands[i],
              i == failAt ? StateError('disconnected') : rejected[i],
            ),
        ], transportFailure: true);
      });
    }
    for (final sw2 in [0x00, 0x10]) {
      test('无Le MF及两种CLA SELECT遇6C不改写FID/AID sw2=$sw2', () async {
        await _selectExact([
          for (var i = 0; i < commands.length; i++)
            (commands[i], i.isOdd ? [0x6C, sw2] : rejected[i]),
        ]);
      });
    }
    test('MF 显示号在钱包记录后读取并兼容无 Le', () async {
      final data = cuPublicFile()
        ..[2] = 0x21
        ..[3] = 0x20;
      final result = await _runExact([
        ('00B095001E', sw9000(data)),
        ('805C000204', sw9000([0, 0, 0, 5])),
        ..._otherPurseRejected,
        ..._emptyRecords,
        (commands[0], rejected[0]),
        (commands[1], [0x90, 0]),
        (
          '00B085002C',
          sw9000([...List.filled(32, 0), ...'000000000001'.codeUnits]),
        ),
      ], balance: true);
      expect(result.$1.parsedCard!.info.balanceFen, 5);
      expect(
        (result.$1.parsedCard!.cityUnionFiles.first as CjT331PublicInfo)
            .cityDisplayNumber,
        '000000000001',
      );
    });
  });
  group('CU 读取修复严格 APDU', () {
    test('32 字节公共信息按前30解析并保留完整证据', () async {
      final data = [...cuPublicFile(), 0xAB, 0xCD];
      final result = await _strictCu(data);
      final public = result.$1.cityUnionFiles.first as CjT331PublicInfo;
      expect(public.applicationSerialNumber, '1122334455667788');
      expect(public.rawHex.replaceAll(' ', ''), toHex(data.sublist(0, 30)));
      final raw = result.$1.cityUnionFiles.last as CityUnionRawFileView;
      expect(raw.rawHex.replaceAll(' ', ''), toHex(data));
      expect(raw.errors.single, contains('前 30 字节'));
    });
    for (final sw in [0x67, 0x6C]) {
      for (final succeeds in [true, false]) {
        test('${sw.toRadixString(16)}00 记录校正一次 success=$succeeds', () async {
          final result = await _runExact([
            ('00B095001E', sw9000(cuPublicFile())),
            ('00B201C417', [sw, 0]),
            ('00B201C400', succeeds ? sw9000(cuRecord()) : [sw, 0]),
            if (succeeds) ('00B202C417', [0x6A, 0x83]),
            ..._rechargeAndDisplay(),
          ]);
          expect(result.$2, hasLength(succeeds ? 2 : 1));
          expect(result.$2.last.fileSelector, 0x10);
        });
      }
    }
    test('公共信息与余额只读指令也支持长度校正', () async {
      final result = await _runExact([
        ('00B095001E', [0x67, 0]),
        ('00B0950000', sw9000(cuPublicFile())),
        ('805C000204', [0x6C, 0]),
        ('805C000200', sw9000([0, 0, 0, 5])),
        ..._otherPurseRejected,
        ..._emptyRecords,
        ..._missingDisplay,
      ], balance: true);
      expect(result.$1.parsedCard!.info.balanceFen, 5);
    });
    for (final balance in [0, 5]) {
      test('记录传输异常保留已读余额 $balance 并停止', () async {
        final result = await _runExact(
          [
            ('00B095001E', sw9000(cuPublicFile())),
            ('805C000204', sw9000([0, 0, 0, balance])),
            ..._otherPurseRejected,
            ('00B201C417', sw9000(cuRecord())),
            ('00B202C417', StateError('disconnected')),
          ],
          balance: true,
          fails: true,
        );
        expect(result.$1.parsedCard!.info.balanceFen, balance);
        expect(result.$2, hasLength(1));
      });
    }
    test('余额状态字失败保留后续消费与充值', () async {
      final result = await _runExact([
        ('00B095001E', sw9000(cuPublicFile())),
        ('805C000204', [0x6A, 0x81]),
        ('005C000204', [0x6A, 0x81]),
        ..._otherPurseRejected,
        ('00B201C417', sw9000(cuRecord())),
        ('00B202C417', [0x6A, 0x83]),
        ..._rechargeAndDisplay(),
      ], balance: true);
      expect(result.$1.parsedCard!.info.balanceFen, isNull);
      expect(result.$2.map((r) => r.fileSelector), [0x18, 0x10]);
    });
    test('2120 MF补充读取断连不再恢复SELECT', () async {
      final data = cuPublicFile()
        ..[2] = 0x21
        ..[3] = 0x20;
      final result = await _runExact(
        [
          ('00B095001E', sw9000(data)),
          ('805C000204', sw9000([0, 0, 0, 9])),
          ..._otherPurseRejected,
          ..._emptyRecords,
          ('00A40000023F0000', [0x90, 0]),
          ('00B085002C', StateError('disconnected')),
        ],
        balance: true,
        fails: true,
      );
      expect(result.$1.parsedCard!.cityUnionFiles, hasLength(1));
      expect(result.$2, isEmpty);
    });
    test('余额传输异常不尝试另一CLA或记录', () async {
      final result = await _runExact(
        [
          ('00B095001E', sw9000(cuPublicFile())),
          ('805C000204', StateError('disconnected')),
        ],
        balance: true,
        fails: true,
      );
      expect(result.$1.parsedCard!.info.balanceFen, isNull);
      expect(result.$1.parsedCard!.cityUnionFiles, hasLength(1));
      expect(result.$2, isEmpty);
    });
  });
  group('TripReader CU 完整 APDU 回归', () {
    test('部分记录失败保留证据、无效时间不猜测、余额 CLA 回退', () async {
      for (final fail in [false, true]) {
        final row = cuRecord()..[22] = 0xFF;
        final result = await _strictCu(
          cuPublicFile(),
          rows: [row, List.filled(20, 0x5A)],
          balance: [0, 0, 0, 0],
          balanceFallback: true,
          balanceFailure: fail,
        );
        expect(result.$1.cityUnionFiles.last, isA<CityUnionRawFileView>());
        expect(result.$3, isEmpty);
        expect(
          result.$1.cityUnionFiles.whereType<CityUnionRawFileView>(),
          hasLength(2),
        );
        expect(result.$2.observedBalance, fail ? isNull : 0);
      }
    });
    for (final city in [
      1160,
      2253,
      2000,
      2140,
      2153,
      3000,
      3100,
      3120,
      3150,
      3500,
      2300,
      5240,
      3250,
      4500,
      7100,
      9999,
    ]) {
      test('城市 $city 派生显示且标准字段不变', () async {
        final data = cuPublicFile();
        final code = city.toString();
        data[2] = int.parse(code.substring(0, 2), radix: 16);
        data[3] = int.parse(code.substring(2), radix: 16);
        // 1234567890 -> 90 78 56 34 12；右侧起加倍得到前缀 3。
        data.setRange(16, 20, [0x49, 0x96, 0x02, 0xD2]);
        final expected = switch (city) {
          1160 || 2253 => '441234567890',
          2000 || 2140 => '39078563412',
          2300 || 5240 => '499602D2',
          3250 => '0A0111223344499602D2',
          4500 => '3344499602D2',
          7100 || 9999 => '1234567890',
          _ => '11223344499602D2',
        };
        final result = await _strictCu(data);
        final public = result.$1.cityUnionFiles.first as CjT331PublicInfo;
        expect(result.$2.cardNumber, expected);
        expect(public.cityCardNumber, expected);
        expect(public.applicationSerialNumber, '11223344499602D2');
        expect(public.applicationSerialNumberRawHex, '11223344499602D2');
        expect(public.issuerCode, '0123');
        expect(public.rawHex.replaceAll(' ', ''), toHex(data));
        expect(
          public.withCityDisplayNumber('000000000001').toJson(),
          public.toJson(),
        );
        expect(public.toJson()['applicationSerialNumber'], '11223344499602D2');
      });
    }
    test('默认纯数字 HEX、无效城市与零校验位', () async {
      for (final entry in [
        (0x99, 0x99, '1122334455667788'),
        (0x0A, 0x01, '1122334455667788'),
        (0x20, 0x00, '00000000000'),
      ]) {
        final data = cuPublicFile()
          ..[2] = entry.$1
          ..[3] = entry.$2;
        if (entry.$1 == 0x20) data.setRange(16, 20, [0, 0, 0, 0]);
        expect((await _strictCu(data)).$2.cardNumber, entry.$3);
      }
    });
    for (final value in [
      ([0, 0, 0, 0], 0),
      ([0xFF, 0xFF, 0xFF, 0x9C], -100),
      ([0x00, 0xFF, 0xFF, 0x9C], -100),
      ([0xFF, 0xFE, 0x79, 0x61], 16677217),
      ([0xFF, 0xFE, 0x79, 0x60], 16677216),
      ([1, 0, 0, 5], 5),
    ]) {
      test('2150 余额 ${value.$2}', () async {
        final data = cuPublicFile()
          ..[2] = 0x21
          ..[3] = 0x50;
        final result = await _strictCu(data, balance: value.$1);
        expect(result.$2.observedBalance, value.$2);
      });
    }
    test('31条边界、HEX终端、秒与标准金额保留', () async {
      final rows = [
        for (var i = 1; i <= 31; i++)
          cuRecord()
            ..[1] = i
            ..[6] = 1
            ..[10] = 0xAB
            ..[22] = 0x59,
      ];
      final result = await _strictCu(cuPublicFile(), rows: rows);
      expect(result.$3, hasLength(31));
      expect(result.$3.last.recordNumber, 31);
      expect(result.$3.first.terminalHex, 'AB3456789012');
      expect(result.$3.first.timestamp.second, 59);
      expect(result.$3.first.posType, 6);
      expect(result.$3.first.response, sw9000(rows.first));
      expect(result.$3.first.balanceDelta, 0);
      expect(
        (result.$1.cityUnionFiles[1] as CjT331WalletLocalConsumption).amountHex,
        '000103E8',
      );
    });
    test('卡号末四字节按无符号大端处理，保留前导零', () async {
      for (final entry in [
        ([0, 0, 0, 0], '0000000000'),
        ([0, 0, 0, 1], '0000000001'),
        ([0, 0xFF, 0xFF, 0xFF], '0016777215'),
        ([0x80, 0, 0, 0], '2147483648'),
        ([0xFF, 0xFF, 0xFF, 0xFF], '4294967295'),
      ]) {
        final data = cuPublicFile()
          ..[2] = 0x71
          ..[3] = 0x00
          ..setRange(16, 20, entry.$1);
        expect((await _strictCu(data)).$2.cardNumber, entry.$2);
      }
    });
    test('默认 BCD 判断仅限末四字节，城市必须严格 BCD', () async {
      for (final city in [0x0000, 0x0099, 0x9999, 0x0A01, 0x1A60, 0xFFFF]) {
        final data = cuPublicFile(serial: [0, 0xAB, 0, 1, 0, 0, 0, 9])
          ..[2] = city >> 8
          ..[3] = city & 0xFF;
        final result = await _strictCu(data);
        final public = result.$1.cityUnionFiles.first as CjT331PublicInfo;
        expect(public.cityCardNumber, '00AB000100000009');
        expect(
          public.displayCityCode,
          city == 0x0A01 || city == 0x1A60 || city == 0xFFFF
              ? isNull
              : int.parse(city.toRadixString(16)),
        );
      }
    });
    test('短数据与非法原始 HEX 的展示回退不抛异常', () async {
      for (final raw in ['', '00' * 19, '00' * 16 + 'GG000001']) {
        final public = CjT331PublicInfo(
          cityCode: '2000',
          applicationSerialNumber: '00123',
          fields: const [],
          rawHex: raw,
        );
        expect(public.cityCardNumber, '0000000000000123');
      }
      for (final data in [
        <int>[],
        List.filled(19, 1),
        List.filled(29, 1),
        List.filled(30, 0),
        List.filled(30, 0xFF),
      ]) {
        final result = await _strictCu(data);
        if (data.length < 30) {
          final raw = result.$1.cityUnionFiles.single;
          expect(raw, isA<CityUnionRawFileView>());
          expect(raw.rawHex.replaceAll(' ', ''), toHex(data));
          expect(raw.errors.single, contains('实际 ${data.length} 字节'));
        } else {
          expect(result.$1.cityUnionFiles, isEmpty);
        }
        expect(result.$2.cardNumber, isEmpty);
      }
    });
    test('上海成对反转及右起加倍校验，含非全零的零校验位', () async {
      for (final entry in [
        ([0, 0, 0, 1], '80100000000'),
        ([0, 0, 0, 0x13], '01900000000'),
        ([0xFF, 0xFF, 0xFF, 0xFF], '29572969442'),
      ]) {
        final data = cuPublicFile()
          ..[2] = 0x20
          ..[3] = 0
          ..setRange(16, 20, entry.$1);
        expect((await _strictCu(data)).$2.cardNumber, entry.$2);
      }
    });
    test('MF 显示号读取失败或不符合十二位数字布局时保留钱包数据', () async {
      for (final response in [
        [0x6A, 0x82],
        sw9000(List.filled(43, 1)),
        sw9000([...List.filled(32, 1), ...'BAD012345678'.codeUnits]),
      ]) {
        final data = cuPublicFile()
          ..[2] = 0x21
          ..[3] = 0x20;
        final result = await _strictCu(
          data,
          extraResponse: response,
          balance: [0, 0, 0, 1],
          rows: [cuRecord()],
        );
        final public = result.$1.cityUnionFiles.first as CjT331PublicInfo;
        expect(public.cityDisplayNumber, isNull);
        expect(result.$2.cardNumber, '1122334455667788');
        expect(result.$2.observedBalance, 1);
        expect(result.$3, hasLength(1));
      }
    });
  });
  group('城市一卡通（CU）解析管道', () {
    test('完整读取：0x15 公共信息 + 0x18 本地消费 + 0x10 充值', () async {
      final parsed = await _parseCu(_baseLink().call);

      expect(parsed, isNotNull);
      expect(parsed!.parserId, CardParserIds.cityUnion);
      expect(parsed.parserName, '城市一卡通（CJ/T 331-2016）');
      expect(parsed.selectedAidHex, 'A00000000386980701');
      expect(parsed.info.issuerId, isNull); // 交通联合载荷保持为空
      expect(parsed.transactions, isEmpty);

      final files = parsed.cityUnionFiles;
      expect(files, hasLength(3));

      final info = files[0];
      expect(info, isA<CjT331PublicInfo>());
      expect((info as CjT331PublicInfo).issuerCode, '0123');
      expect(info.applicationSerialNumber, '1122334455667788');

      final local = files[1];
      expect(local, isA<CjT331WalletLocalConsumption>());
      expect((local as CjT331WalletLocalConsumption).amountHex, '000003E8');
      expect(local.transactionTypeName, '消费');

      final recharge = files[2];
      expect(recharge, isA<CjT331WalletRecharge>());
      expect((recharge as CjT331WalletRecharge).isRecharge, isTrue);
    });

    test('非 BCD 应用序列号：卡号按原始 HEX 展示而非读取失败', () async {
      final link = ReaderApduScript.cu()
        ..enqueue(
          0xB0,
          sw9000(
            cuPublicFile(
              serial: const [0xB9, 0x21, 0xDC, 0xAD, 0x7E, 0x32, 0xED, 0xA7],
            ),
          ),
        )
        ..records([null, null]); // 0x18、0x10 均未找到

      final apdu = ApduExchange(transceive: link.call);
      final info = CardInfo();
      final cu = CommonUnitCu(apdu);
      expect(await cu.select(info, <ApduRecord>[]), isTrue);
      final parsed = await cu.read(info, <ApduRecord>[]);

      expect(parsed, isNotNull);
      // 新架构卡汇总使用 CU 卡号（原始 HEX），不因非 BCD 而留空。
      expect(info.cardNumber, 'B921DCAD7E32EDA7');
      final public = parsed!.cityUnionFiles
          .whereType<CjT331PublicInfo>()
          .single;
      expect(public.applicationSerialNumber, 'B921DCAD7E32EDA7');
      expect(public.displayApplicationSerialNumber, 'B921DCAD7E32EDA7');
    });

    test('非城市一卡通卡：CLA 00 / 80 应用选择均失败返回 null', () async {
      final link = ReaderApduScript.cu(selectWallet: false); // 仅选择主文件 MF
      link.enqueue(0xA4, const [0x6A, 0x82]); // AID CLA 00 失败
      link.enqueue(0xA4, const [0x6A, 0x82]); // AID CLA 80 失败

      final parsed = await _parseCu(link.call);
      expect(parsed, isNull);
    });

    test('CLA 0x00 选择失败后回退 CLA 0x80 选择成功', () async {
      final link = ReaderApduScript.cu(selectWallet: false); // 仅选择主文件 MF
      link.enqueue(0xA4, const [0x6A, 0x82]); // AID CLA 00 带 Le 失败
      link.enqueue(0xA4, const [0x6A, 0x82]); // AID CLA 00 无 Le 失败
      link.enqueue(0xA4, sw9000(const [])); // AID CLA 80 成功
      link.enqueue(0xB0, sw9000(cuPublicFile()));
      link.records([null, null]); // 0x18、0x10 记录未找到

      final parsed = await _parseCu(link.call);
      expect(parsed, isNotNull);
      expect(parsed!.cityUnionFiles, hasLength(1)); // 仅 0x15 公共信息
    });

    test('文件缺失时跳过：仅命中部分文件仍产出解析结果', () async {
      final link = _cuWithoutPublic()
        ..records([
          null,
          cuRecord(recharge: true),
          null,
        ]); // 0x18 未找到，0x10 仅命中记录 1

      final parsed = await _parseCu(link.call);
      expect(parsed, isNotNull);
      expect(parsed!.cityUnionFiles, hasLength(1));
      expect(parsed.cityUnionFiles.single, isA<CjT331WalletRecharge>());
    });

    test('记录不符合标准布局时保留原始字节（CityUnionRawFileView）', () async {
      final link = _cuWithPublic()
        ..records([
          List.filled(20, 0x5A),
          null,
          null,
        ]); // 0x18 记录 20 字节（非 23），0x10 未找到

      final parsed = await _parseCu(link.call);

      final files = parsed!.cityUnionFiles;
      expect(files, hasLength(2)); // 0x15 正常 + 0x18 原始占位
      final raw = files[1];
      expect(raw, isA<CityUnionRawFileView>());
      expect(raw.sfi, 0x18);
      expect(raw.fields, isEmpty);
      expect(raw.errors, isNotEmpty); // 保留解析器给出的长度错误说明
      expect(raw.rawHex, contains('5A'));
    });

    test('空白记录跳过、忽略记录号的重复内容终止读取', () async {
      final link = _cuWithoutPublic()
        ..records([
          List.filled(23, 0x00), // 0x18 记录 1 空白
          cuRecord(), // 0x18 记录 2 有效
          cuRecord(), // 0x18 记录 3 与记录 2 相同
          null, // 0x10 未找到
        ]);

      final parsed = await _parseCu(link.call);

      final local = parsed!.cityUnionFiles.where((f) => f.sfi == 0x18).toList();
      expect(local, hasLength(1)); // 重复内容停止，不产出重复条目
      expect(local.single, isA<CjT331WalletLocalConsumption>());
    });
  });
}

// Check every command in order, including failed exchanges. An exhausted
// script and unused responses are separate failures.
(CommonUnitCu, void Function()) _exactCu(List<(String, Object)> script) {
  var index = 0;
  final cu = CommonUnitCu(
    ApduExchange(
      transceive: (command) async {
        expect(index, lessThan(script.length));
        final step = script[index++];
        expect(toHex(command), step.$1);
        if (step.$2 is! List<int>) throw step.$2;
        return step.$2 as List<int>;
      },
    ),
  );
  return (cu, () => expect(index, script.length));
}

Future<void> _selectExact(
  List<(String, Object)> script, {
  bool succeeds = false,
  bool transportFailure = false,
}) async {
  final (cu, expectComplete) = _exactCu(script);
  final info = CardInfo();
  final records = <ApduRecord>[];
  final selection = cu.select(info, records);
  if (transportFailure) {
    await expectLater(selection, throwsA(isA<ApduTransportException>()));
  } else {
    expect(await selection, succeeds);
  }
  expect(cu.selectedAid, succeeds ? CommonUnitCu.walletAid : isNull);
  if (!succeeds) {
    expect(await cu.read(info, records, readBalance: true), isNull);
  }
  expectComplete();
}

Future<(CommonUnitCu, List<ApduRecord>)> _runExact(
  List<(String, Object)> reads, {
  bool balance = false,
  bool fails = false,
}) async {
  final script = <(String, Object)>[..._cuSelect, ...reads];
  final (cu, expectComplete) = _exactCu(script);
  final info = CardInfo();
  final records = <ApduRecord>[];
  expect(await cu.select(info, records), isTrue);
  final read = cu.read(info, records, readBalance: balance);
  if (fails) {
    await expectLater(read, throwsA(isA<ApduTransportException>()));
  } else {
    await read;
  }
  expectComplete();
  expect(info.observedBalance, cu.parsedCard!.info.balanceFen);
  return (cu, records);
}

const _cuSelect = <(String, List<int>)>[
  ('00A40000023F0000', [0x90, 0]),
  ('00A4040009A0000000038698070100', [0x90, 0]),
];
List<(String, List<int>)> _rechargeAndDisplay() => [
  ('00B2018417', sw9000(cuRecord(recharge: true))),
  ('00B2028417', [0x6A, 0x83]),
  ('00B201D417', [0x6A, 0x83]),
  ..._remainingFiles,
  ..._missingDisplay,
];
const _otherPurseRejected = <(String, List<int>)>[
  ('805C000104', [0x6A, 0x82]),
  ('005C000104', [0x6A, 0x82]),
];
const _remainingFiles = <(String, List<int>)>[
  ('00B2013417', [0x6A, 0x83]),
  ('00B201CC00', [0x6A, 0x83]),
];
const _emptyRecords = <(String, List<int>)>[
  ('00B201C417', [0x6A, 0x83]),
  ('00B2018417', [0x6A, 0x83]),
  ('00B201D417', [0x6A, 0x83]),
  ..._remainingFiles,
];
const _missingDisplay = <(String, List<int>)>[
  ('00A40000023F0000', [0x90, 0]),
  ('00B085002C', [0x6A, 0x82]),
];

Future<(ParsedCard, CardInfo, List<ApduRecord>)> _strictCu(
  List<int> data, {
  List<int>? balance,
  List<List<int>> rows = const [],
  List<int>? extraResponse,
  bool balanceFallback = false,
  bool balanceFailure = false,
}) async {
  final script = <(String, List<int>)>[
    ..._cuSelect,
    ('00B095001E', sw9000(data)),
    if (balance != null) ...[
      ('805C000204', balanceFallback ? [0x6A, 0x82] : sw9000(balance)),
      if (balanceFallback)
        ('005C000204', balanceFailure ? [0x6A, 0x82] : sw9000(balance)),
      ..._otherPurseRejected,
    ],
    for (final (i, row) in rows.indexed)
      ('00B2${hexByte(i + 1)}C417', sw9000(row)),
    if (rows.length < 31) ('00B2${hexByte(rows.length + 1)}C417', [0x6A, 0x83]),
    ('00B2018417', [0x6A, 0x83]),
    ('00B201D417', [0x6A, 0x83]),
    ..._remainingFiles,
    if (data.length >= 30 && data.any((b) => b != 0 && b != 0xFF)) ...[
      ('00A40000023F0000', [0x90, 0]),
      ('00B085002C', extraResponse ?? [0x6A, 0x82]),
    ],
  ];
  final info = CardInfo();
  final records = <ApduRecord>[];
  final (cu, expectComplete) = _exactCu(script);
  expect(await cu.select(info, records), isTrue);
  final parsed = await cu.read(info, records, readBalance: balance != null);
  expectComplete();
  return (parsed!, info, records);
}

/// 历史 INS 脚本；上方新兼容规则使用严格全命令脚本验证。
ReaderApduScript _cuWithoutPublic() => ReaderApduScript.cu()
  ..enqueue(0xB0, const [0x6A, 0x82]) // 0x15 整体读取失败
  ..enqueue(0xB0, const [0x6A, 0x82]); // 0x15 按偏移补读同样失败

ReaderApduScript _cuWithPublic() =>
    ReaderApduScript.cu()..enqueue(0xB0, sw9000(cuPublicFile())); // 0x15 整体读取

/// 完整读取脚本：MF → AID → 0x15 → 0x18 (1 条) → 0x10 (1 条)。
ReaderApduScript _baseLink() =>
    _cuWithPublic()
      ..records([cuRecord(), null, cuRecord(recharge: true), null]);
