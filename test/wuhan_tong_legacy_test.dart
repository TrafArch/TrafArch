import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/application/card_identification_service.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/scan/application/parser_diagnostic_capture.dart';
import 'package:transit_card_analyzer/features/scan/domain/captured_frame.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/local/cards/wuhan_tong_card.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/protocols/transport/transport_failure.dart';

import 'support/hex_fixture.dart';
import 'support/local_wallet_fixture.dart';
import 'support/test_database.dart';

const _selectWhctc = '00A40400094150312E5748435443';

Future<LocalReadOutcome> _read({
  List<int>? bulk,
  List<int>? slots,
  List<int> Function(int slot)? response,
  Map<String, List<int>> files = const {},
}) async {
  final link = GuardedCardLink((cmd) {
    if (bulk != null && toHex(cmd) == '00B201C500') return sw9000(bulk);
    if (response != null && cmd[1] == 0xB2 && cmd[3] == 0xC4) {
      slots?.add(cmd[2]);
      return response(cmd[2]);
    }
    final file = files[toHex(cmd)];
    return file == null ? _whctcResponse(cmd) : sw9000(file);
  });
  return (await LocalCardReader(link.call).read())!;
}

List<int> _tenRows() => [for (var i = 0; i < 10; i++) ..._logRecord];

List<int> _nextRow() => List.of(_logRecord)..[1] = 2;

ScanPresentation _presentation(LocalReadOutcome result) => ScanPresentation(
  TransitReadOutcome(result.parsedCard, applications: result.applications),
  KnowledgeBase.empty(),
);

ArchiveController _archive() {
  final controller = ArchiveController(CardRepository(testDatabase()));
  addTearDown(controller.dispose);
  return controller;
}

Future<ArchiveHistoryResult> _save(
  ArchiveController controller,
  LocalReadOutcome result,
  String id,
  DateTime at,
) async {
  controller.stage(_presentation(result), id, at, const []);
  expect(await controller.accept(controller.pending!.pendingSaveId), isTrue);
  final card = (await controller.repository.getAllCards()).single;
  return ArchiveHistory(controller.repository).load(card.id);
}

void main() {
  group('老版武汉通（WHCTC）', () {
    test('MF 10 的前五字节全为填充时不建立共用档案，保留文件原文和钱包', () async {
      final service = CardIdentificationService(KnowledgeBase.empty());
      for (final (number, expected) in [
        (List.filled(5, 0xFF), null),
        (List.filled(5, 0), null),
        ([0, 0, 0xFF, 0, 0xFF], '0000FF00FF'),
      ]) {
        final raw = [...number, ...List.filled(22, 1)];
        final outcome = await _read(files: {'00B08A0000': raw});
        final wallet = outcome.applications.singleApp('wuhan');
        final identified = service.identify(outcome.parsedCard);
        expect(
          identified?.fingerprint,
          expected == null ? null : 'local_card::$expected',
        );
        expect(wallet.cardNumber, expected);
        expect(wallet.balanceFen, 1000);
        expect(wallet.trips.single.balanceDelta, -1000);
        expect(
          wallet.records
              .singleWhere((r) => r.commandHex == '00B08A0000')
              .response,
          sw9000(raw),
        );
      }
    });

    test('普通钱包扣款不推定交通方式', () async {
      final result = await _read();
      final presentation = describeLocalTrip(
        result.readResult.trips.single,
        currencySymbol: '¥',
        profile: LocalTripProfile.wuhan,
      );
      expect(presentation.mode.name, 'other');
      expect(presentation.info.category, isNull);
      expect(presentation.info.sourceLabel, '武汉通钱包流水');
    });

    test('整批末条截断时只补读后续槽位', () async {
      final next = _nextRow();
      final slots = <int>[];
      final result = await _read(
        bulk: [..._logRecord, next.first],
        slots: slots,
        response: (slot) => slot == 2 ? sw9000(next) : [0x6A, 0x83],
      );
      expect(result.readResult.trips.map((r) => r.recordNumber), [1, 2]);
      expect(slots, [2, 3]);
    });

    test('整批只返回完整前缀时继续补读，遇相同原文回卷停止', () async {
      final older = List.of(_logRecord)..[8] = 0x80;
      final slots = <int>[];
      final result = await _read(
        bulk: [..._logRecord, ...List.filled(23, 0)],
        slots: slots,
        response: (slot) => sw9000(slot == 3 ? older : _logRecord),
      );
      final trips = result.readResult.trips;
      expect(trips.map((r) => r.recordNumber), [1, 3]);
      expect(trips.map((r) => r.balanceDelta), [-1000, -896]);
      expect(slots, [3, 4]);
      expect(result.applications.singleApp('tu').probed, isTrue);
    });

    test('武汉通单槽返回超长原文时不截取首笔计费，停止该文件并保留响应', () async {
      final older = _nextRow();
      for (final length in [24, 46]) {
        final raw = [...older, ..._logRecord].take(length).toList();
        final slots = <int>[];
        final result = await _read(
          bulk: _logRecord,
          slots: slots,
          response: (_) => sw9000(raw),
        );
        final app = result.applications.singleApp('wuhan');
        expect(app.trips.map((row) => row.balanceDelta), [-1000]);
        expect(slots, [2]);
        expect(app.state, ApplicationProbeState.partial);
        expect(app.readError, contains('长度 $length'));
        expect(app.transportFailure, isNull);
        final restored = ApplicationEvidence.tryParse(app.toJson())!;
        final malformed = restored.records.singleWhere((row) => row.hasError);
        expect(malformed.recordNumber, 2);
        expect(malformed.fileSelector, 0xC4);
        expect(malformed.response, raw);
        expect(restored.trips.single.response, _logRecord);
        expect(result.applications.last.probed, isTrue);
      }
    });

    test('武汉通单槽短读后保留原文和后续交易，空响应结束补读', () async {
      final older = _nextRow();
      for (final length in [1, 22]) {
        final short = _logRecord.take(length).toList();
        final slots = <int>[];
        final result = await _read(
          slots: slots,
          response: (slot) => sw9000(switch (slot) {
            1 => _logRecord,
            2 => short,
            3 => older,
            _ => [],
          }),
        );
        final app = result.applications.singleApp('wuhan');
        expect(app.trips.map((row) => row.recordNumber), [1, 3]);
        expect(slots, [1, 2, 3, 4]);
        expect(app.state, ApplicationProbeState.partial);
        expect(app.readError, contains('长度 $length'));
        final restored = ApplicationEvidence.tryParse(app.toJson())!;
        final malformed = restored.records.singleWhere((row) => row.hasError);
        expect(malformed.recordNumber, 2);
        expect(malformed.response, short);
        expect(restored.trips.last.response, older);
        expect(result.applications.last.probed, isTrue);
      }
    });

    test('武汉通整批续帧中断时仅保留完整槽位，空槽和尾部碎片原样可查', () async {
      for (final length in [70, 23, 22]) {
        final prefix = [
          ..._logRecord,
          ...List.filled(23, 0),
          ...(List.of(_logRecord)..[1] = 2),
          0xA5,
        ].take(length).toList();
        final commands = <String>[];
        final link = GuardedCardLink((cmd) {
          final key = toHex(cmd);
          commands.add(key);
          if (key == '00B201C500') return [...prefix.take(11), 0x61, 0x40];
          if (key == '00C0000040') return [...prefix.skip(11), 0x61, 0x16];
          if (key == '00C0000016') {
            if (length == 23) return [0x90];
            throw physicalTagLoss;
          }
          return _whctcResponse(cmd);
        });
        final scan = await LocalCardReader(link.call).scan();
        final app = scan.applications.singleApp('wuhan');
        expect(app.trips.map((r) => r.recordNumber), [
          if (length >= 23) 1,
          if (length == 70) 3,
        ]);
        expect(app.trips.map((r) => r.balanceDelta), everyElement(-1000));
        expect(app.balanceFen, 1000);
        expect(app.state, ApplicationProbeState.partial);
        expect(
          app.transportFailure?.kind,
          length == 23
              ? TransportFailureKind.malformedFrame
              : TransportFailureKind.tagLost,
        );
        final restored = ApplicationEvidence.tryParse(app.toJson())!;
        expect(
          restored.records.singleWhere((r) => r.hasError).response,
          prefix,
        );
        expect(commands.last, '00C0000016');
        expect(scan.applications.singleApp('cu').probed, isFalse);
      }
    });

    test('整批前缀补读时移卡保留已读流水，不再探测后续应用', () async {
      final link = GuardedCardLink((cmd) {
        if (toHex(cmd) == '00B201C500') return sw9000(_logRecord);
        if (toHex(cmd) == '00B202C400') throw physicalTagLoss;
        return _whctcResponse(cmd);
      });
      final result = (await LocalCardReader(link.call).read())!;
      expect(result.readResult.trips.single.response, _logRecord);
      expect(
        result.readResult.transportFailure?.kind,
        TransportFailureKind.tagLost,
      );
      expect(result.applications.singleApp('tu').probed, isFalse);
    });

    test('整包被拒且逐读十槽完全相同时只核实一笔，原始响应仍全部可查', () async {
      final result = await _read(response: (_) => sw9000(_logRecord));
      final app = result.applications.singleApp('wuhan');
      expect(result.readResult.trips.map((r) => r.balanceDelta), [-1000]);
      expect(app.recordCount, 1);
      expect(app.state, ApplicationProbeState.partial);
      expect(app.readError, contains('仅确认一笔'));
      expect(app.transportFailure, isNull);
      expect(result.applications.last.probed, isTrue);
      final restored = ApplicationEvidence.tryParse(app.toJson())!;
      expect(restored.trips.single.recordNumber, 1);
      expect(restored.readError, app.readError);
      final raw = restored.records.where((r) => r.fileSelector == 0xC4);
      expect(raw.map((r) => r.recordNumber), [for (var i = 1; i <= 10; i++) i]);
      expect(raw.map((r) => r.response), everyElement(_logRecord));

      final history = await _save(
        _archive(),
        result,
        'wuhan-replay',
        DateTime.utc(2026, 12, 27),
      );
      expect(history.localCardRecords.single.fields['rawBody'], _logRecord);
      expect(projectGalleryArchiveSpending(history).total, 1000);
      expect(projectArchiveRecords([history]).single['amount'], '-10.00');
    });

    for (final length in [1, 22, 23, 46]) {
      test('武汉通整包 $length 字节时按完整槽位区分逐槽回显与独立流水', () async {
        final slots = <int>[];
        final result = await _read(
          bulk: [..._logRecord, ..._logRecord].take(length).toList(),
          slots: slots,
          response: (_) => sw9000(_logRecord),
        );
        final app = result.applications.singleApp('wuhan');
        final count = length == 46 ? 2 : 1;
        expect(app.recordCount, count);
        expect(
          result.readResult.trips.map((r) => r.balanceDelta),
          List.filled(count, -1000),
        );
        if (length < 23) {
          expect(slots, [for (var i = 1; i <= 10; i++) i]);
          expect(app.readError, contains('仅确认一笔'));
          final raw = app.records.where((r) => r.fileSelector == 0xC4);
          expect(raw.map((r) => r.response), List.filled(10, _logRecord));
        } else {
          expect(slots, [count + 1]);
          expect(app.readError, isNull);
        }
      });
    }

    for (final scenario in ['正常到达末尾', '中途移卡', '末槽序号不同', '整包明确返回十槽']) {
      test('武汉通相同原文有独立槽位或证据不足时保留全部流水 $scenario', () async {
        final next = _nextRow();
        final result = await _read(
          bulk: scenario == '整包明确返回十槽' ? _tenRows() : null,
          response: (slot) {
            if (slot == 3 && scenario == '正常到达末尾') return [0x6A, 0x83];
            if (slot == 3 && scenario == '中途移卡') throw physicalTagLoss;
            return sw9000(slot == 10 ? next : _logRecord);
          },
        );
        final app = result.applications.singleApp('wuhan');
        final count = ['正常到达末尾', '中途移卡'].contains(scenario) ? 2 : 10;
        expect(app.trips, hasLength(count));
        expect(
          app.trips.last.response,
          scenario == '末槽序号不同' ? next : _logRecord,
        );
        if (scenario == '中途移卡') {
          expect(app.transportFailure?.kind, TransportFailureKind.tagLost);
        } else {
          expect(app.readError, isNull);
        }
      });
    }

    for (final (scenario, count) in [
      ('逐槽回显', 1),
      ('整包首槽不全', 1),
      ('完整批量', 10),
      ('缺帧', 10),
      ('其他应用', 10),
      ('不同响应', 10),
    ]) {
      test('旧版武汉通十笔相同流水按本次物理响应核对 $scenario', () async {
        final frames = <CapturedFrame>[];
        final at = DateTime.utc(2026, 12, 27);
        const attempt = 'legacy-whctc';
        final result = (await LocalCardReader((command) async {
          final response = switch (toHex(command)) {
            '00B201C500' when scenario == '完整批量' => sw9000(_tenRows()),
            '00B201C500' when scenario == '整包首槽不全' => sw9000([0, 1]),
            _ when command[1] == 0xB2 && command[3] == 0xC4 => sw9000(
              _logRecord,
            ),
            _ => _whctcResponse(command),
          };
          frames.add(
            CapturedFrame(
              sessionId: attempt,
              index: frames.length,
              transport: 'iso-dep',
              capturedAt: at,
              command: command,
              response: response,
            ),
          );
          return response;
        }).read())!;
        final controller = _archive();
        final repo = controller.repository;
        final view = _presentation(result);
        controller.stage(view, attempt, at, frames);
        final item = controller.pending!;
        final json = jsonDecode(item.sessionDataJson!) as Map;
        // Older versions projected every successful slot as a separate trip.
        final local = json['localCardTrips'] as Map;
        final first = (local['records'] as List).first as Map;
        local['records'] = [
          for (var i = 1; i <= 10; i++) {...first, 'recordNumber': i},
        ];
        final physical = (json['rawEvidence'] as List).where(
          (row) => row['kind'] == 'physical_frame',
        );
        for (final frame in physical) {
          final cmd = toHex(List<int>.from(frame['command']));
          if (scenario == '缺帧' && cmd == '00B205C400') frame['index'] = -1;
          if (scenario == '其他应用' && cmd == _selectWhctc) {
            frame['command'][5] = 0;
          }
          if (scenario == '不同响应' && cmd == '00B209C400') {
            frame['response'][1] = 2;
          }
        }
        await repo.saveIdentity(
          fingerprint: item.fingerprint,
          identity: item.identity,
          sessionDataJson: jsonEncode(json),
          readAt: at,
        );
        final doc = (await repo.exportDocuments()).single;
        final history = await ArchiveHistory(repo).load(doc.card.id);
        expect(history.localCardRecords, hasLength(count));
        expect(projectGalleryArchiveSpending(history).total, 1000 * count);
        expect(projectArchiveRecords([history]), hasLength(count));
        final stored = jsonDecode(doc.batches.single.payloadJson);
        expect(stored['rawEvidence'], json['rawEvidence']);
        expect(stored['localCardTrips'], local);
        if (count == 1) {
          controller.clearSession();
          controller.stage(
            view,
            'new',
            at.add(const Duration(days: 1)),
            const [],
          );
          expect(await controller.accept('new'), isTrue);
          final next = await ArchiveHistory(repo).load(doc.card.id);
          expect(next.localCardRecords, hasLength(1));
          expect(projectGalleryArchiveSpending(next).total, 1000);
        }
      });
    }

    test('非法交易时间保留原始记录并标记时间未知', () async {
      for (final date in [
        [0x20, 0x26, 2, 0x31],
        [0x20, 0x26, 0x0a, 1],
      ]) {
        final raw = List.of(_logRecord)..setRange(16, 20, date);
        final result = await _read(files: {'00B201C400': raw});
        final row = result.readResult.trips.single;
        expect(row.timestamp.millisecondsSinceEpoch, 0);
        expect(row.response, raw);
      }
    });

    test('信息文件只返回有效期时仍保留完整日期', () async {
      for (final length in [19, 20, 23, 24]) {
        final result = await _read(
          files: {'00B0850000': _infoFile.take(length).toList()},
        );
        final info = result.readResult.info;
        expect(info.expiryDate, length >= 20 ? DateTime(2030, 12, 31) : null);
        expect(info.startDate, length >= 24 ? DateTime(2024, 1, 1) : null);
      }
    });

    test('武汉通读到分钟时不补写交易秒数', () async {
      final result = await _read();
      final presentation = describeLocalTrip(
        result.readResult.trips.single,
        currencySymbol: '¥',
        profile: LocalTripProfile.wuhan,
      );
      expect(presentation.info.timeText, '2026-10-21 12:30');
    });

    test('未记录的武汉通交易后余额不进入诊断', () async {
      final result = await _read();
      final rows = captureParserRecords(TransitReadOutcome(result.parsedCard))
          .map((r) => r['fields'])
          .whereType<Map>()
          .where((r) => r['type'] == 2);
      expect(result.readResult.info.observedBalance, 1000);
      expect(rows.single.containsKey('balanceAfter'), isFalse);
    });

    for (final repeated in [false, true]) {
      test(
        repeated ? '武汉通同批不同槽的相同原文分别计入，重读换槽只新增一笔' : '新交易将旧流水推到下一槽时档案只保留两笔',
        () async {
          final controller = _archive();
          final next = _nextRow();
          final old = [_logRecord, if (repeated) _logRecord];
          for (final (day, records) in [
            (1, old),
            (2, [next, ...old]),
            if (repeated) (3, [next, _logRecord]),
          ]) {
            final result = await _read(bulk: records.expand((r) => r).toList());
            expect(result.readResult.trips, hasLength(records.length));
            final history = await _save(
              controller,
              result,
              'wuhan-$day',
              DateTime.utc(2026, 11, day),
            );
            final expected = [...old, if (day > 1) next];
            expect(history.batches, hasLength(day));
            expect(
              history.localCardRecords.map((r) => r.fields['rawBody']),
              unorderedEquals(expected),
            );
            expect(
              projectGalleryArchiveSpending(history).total,
              1000 * expected.length,
            );
            expect(
              projectArchiveRecords([history]).map((r) => r['amount']),
              List.filled(expected.length, '-10.00'),
            );
          }
        },
      );
    }

    test('AP1.WHCTC 确认后读取卡号 / 有效期 / 余额 / SFI 24 流水', () async {
      final link = GuardedCardLink(_whctcResponse);
      final result = await LocalCardReader(link.call).read();

      expect(result, isNotNull);

      final parsed = result!.parsedCard;
      expect(parsed.parserId, CardParserIds.localCard);
      expect(parsed.parserName, '地方交通卡 · 武汉通');
      expect(parsed.info.balanceFen, 1000);

      final info = result.readResult.info;
      expect(info.isWHCTC, isTrue);
      expect(info.isLocalCard, isTrue);
      expect(info.cardKindLabel, '武汉通');
      expect(info.cityCode, 5210);
      expect(info.cardNumber, '0102030405');
      expect(info.balance, 1000);
      expect(info.expiryDate, isNotNull);
      expect(info.expiryDate!.year, 2030);
      expect(info.expiryDate!.month, 12);
      expect(info.expiryDate!.day, 31);
      expect(info.startDate, isNotNull);
      expect(info.startDate!.year, 2024);
      expect(info.startDate!.month, 1);
      expect(info.startDate!.day, 1);

      final trip = result.readResult.trips.single;
      expect(trip.response, _logRecord);
      expect(trip.posType, 0x06);
      expect(trip.terminalHex, '123456789012');
      expect(trip.balanceDelta, -1000);
      expect(trip.timestamp.year, 2026);
      expect(trip.timestamp.month, 10);
      expect(trip.timestamp.day, 21);
      expect(trip.timestamp.hour, 12);
      expect(trip.timestamp.minute, 30);
    });

    test('到期日须为真实 BCD 日期，非法原文仍保留', () async {
      for (final (bytes, expected) in [
        ([0x20, 0x30, 0x02, 0x31], null),
        ([0x20, 0x30, 0x0A, 0x01], null),
        ([0x00, 0x00, 0x01, 0x01], null),
        ([0x20, 0x28, 0x02, 0x29], DateTime(2028, 2, 29)),
      ]) {
        final file = List.of(_infoFile)..setRange(16, 20, bytes);
        final result = await _read(files: {'00B0850000': file});
        expect(result.parsedCard.info.expireDate, expected);
        expect(result.readResult.info.rawInfo, file);
        expect(result.readResult.info.startDate, DateTime(2024, 1, 1));
      }
    });

    test('起始日在归档和诊断保留，旧钱包只从本应用有效原文恢复', () async {
      final result = await _read();
      final start = DateTime(2024, 1, 1);
      expect(result.parsedCard.info.effectiveDate, start);
      expect(result.readResult.info.issueDate, isNull);

      final app = result.applications.singleApp('wuhan');
      final capture = app.toJson();
      final payload = Map<String, dynamic>.from(capture['payload'] as Map);
      CardInfo restore(Map<String, dynamic> data) {
        final value = ApplicationEvidence.tryParse({
          ...capture,
          'payload': data,
        });
        return (value!.payload as ReadResult).info;
      }

      expect(payload['startDate'], start.toIso8601String());
      expect(restore({...payload, 'rawInfo': null}).startDate, start);

      final legacy = Map.of(payload)..remove('startDate');
      expect(restore(legacy).startDate, start);
      final truncated = _infoFile.take(23).toList();
      expect(restore({...legacy, 'rawInfo': truncated}).startDate, isNull);
      final invalid = List.of(_infoFile)
        ..setRange(20, 24, [0x20, 0x30, 2, 0x31]);
      expect(restore({...legacy, 'rawInfo': invalid}).startDate, isNull);
      expect(
        restore({
          ...legacy,
          'profiles': ['shenzhen'],
        }).startDate,
        isNull,
      );

      final outcome = TransitReadOutcome(
        result.parsedCard,
        applications: result.applications,
      );
      expect(
        captureParserRecords(outcome).map((row) => row['fields']),
        contains(containsPair('startDate', start.toIso8601String())),
      );
    });

    test('MF 或其文件拒绝时仍选择 AP1.WHCTC；余额只来自选中的应用', () async {
      for (final allowMf in [false, true]) {
        var selected = false;
        final balanceUnder = <bool>[];
        final link = GuardedCardLink((command) {
          final cmd = toHex(command);
          if (cmd == '00A40000023F00') {
            return allowMf ? sw9000([]) : [0x6a, 0x82];
          }
          if (cmd == '00B08A0000' || cmd == '00B0850000') return [0x6a, 0x82];
          if (cmd == _selectWhctc) {
            selected = true;
            return sw9000([]);
          }
          if (cmd == '805C000204') {
            balanceUnder.add(selected);
            return sw9000([0, 0, 0, selected ? 250 : 100]);
          }
          return [0x6a, 0x82];
        });
        final result = (await LocalCardReader(link.call).read())!;
        expect(result.readResult.info.observedBalance, 250);
        expect(result.readResult.info.cardNumber, isEmpty);
        expect(balanceUnder, [true]);
      }
    });

    test('余额高位为符号位时按参考实现还原为正数', () async {
      final link = GuardedCardLink((command) {
        if (toHex(command) == '805C000204') {
          return sw9000(const [0x80, 0x00, 0x03, 0xE8]);
        }
        return _whctcResponse(command);
      });
      final info = CardInfo();
      final records = <ApduRecord>[];
      final apdu = ApduExchange(transceive: link.call);

      expect(await WuhanTongCard(apdu).probe(info, records), isTrue);
      expect(info.balance, 1000);
    });

    test('AP1.WHCTC 选择失败时不认领卡片', () async {
      final link = GuardedCardLink((command) {
        if (toHex(command) == _selectWhctc) return const [0x6A, 0x82];
        return _whctcResponse(command);
      });
      final result = await LocalCardReader(link.call).read();

      expect(result, isNull);
    });

    test('应用确认后流水读取失败仍返回本地卡结果', () async {
      final link = GuardedCardLink((command) {
        if (command[1] == 0xB2) throw physicalTagLoss;
        return _whctcResponse(command);
      });
      final result = await LocalCardReader(link.call).read();

      expect(result, isNotNull);
      expect(result!.parsedCard.localCard!.info.isWHCTC, isTrue);
      expect(result.readResult.info.balance, 1000);
      expect(result.readResult.readError, isNotNull);
    });
  });
}

List<int> _whctcResponse(List<int> command) => switch (toHex(command)) {
  '00A40000023F00' || _selectWhctc => sw9000(const []),
  '00B08A0000' => sw9000(_serialFile),
  '00B0850000' => sw9000(_infoFile),
  '805C000204' => sw9000(const [0x00, 0x00, 0x03, 0xE8]),
  '00B201C500' => const [0x6A, 0x83], // 不支持整文件读取，回退逐条
  '00B201C400' => sw9000(_logRecord),
  _ => const [0x6A, 0x82],
};

final _serialFile = List<int>.filled(27, 0)
  ..setRange(0, 5, [0x01, 0x02, 0x03, 0x04, 0x05]);

final _infoFile = List<int>.filled(27, 0)
  ..setRange(16, 20, [0x20, 0x30, 0x12, 0x31]) // 有效期 2030-12-31
  ..setRange(20, 24, [0x20, 0x24, 0x01, 0x01]) // 起始日 2024-01-01
  ..[24] = 0x02;

const _logRecord = [
  0x00, 0x01, // 00-01 序号
  0x00, 0x00, 0x00, // 02-04 透支金额
  0x00, 0x00, 0x03, 0xE8, // 05-08 交易金额 1000
  0x06, // 09 交易类型：消费
  0x12, 0x34, 0x56, 0x78, 0x90, 0x12, // 10-15 终端编号
  0x20, 0x26, 0x10, 0x21, // 16-19 日期 2026-10-21
  0x12, 0x30, // 20-21 时间 12:30
  0x00, // 22 预留
];
