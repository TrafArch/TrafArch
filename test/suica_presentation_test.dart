import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/home/presentation/summary_formatters.dart';
import 'package:transit_card_analyzer/features/reference_data/data/suica_station_repository.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/suica_trip_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/protocols/felica/models/felica_card_type.dart';
import 'package:transit_card_analyzer/protocols/felica/models/felica_models.dart';
import 'package:transit_card_analyzer/protocols/felica/models/suica_transaction_details.dart';

import 'support/felica_cards.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a Suica scan exposes yen to shared currency consumers', () {
    final presentation = ScanPresentation(
      FelicaReadOutcome(suicaScan()),
      KnowledgeBase.empty(),
    );
    expect(presentation.cardCurrency.code, 'JPY');
    expect(presentation.cardCurrency.symbol, 'JP￥');
    expect(presentation.cardCurrency.unit, '日元');
  });

  test('Suica railway date does not invent a midnight time', () {
    final tx = suicaSample();
    expect(felicaTime(tx), '2025-10-20');
  });

  test('Suica purchase retains a real midnight time', () {
    final tx = suicaSample(
      terminal: 0xC7,
      process: 0x46,
      details: [0, 0, 1, 3],
    );
    expect(felicaTime(tx), '2025-10-20 00:00');
  });

  test('known Suica yen balance does not depend on a wallet object', () {
    expect(felicaAmountText(_record(), const []), 'JP￥900（残高）');
    expect(
      felicaAmountText(_record(balance: 12345), const []),
      'JP￥12,345（残高）',
    );
  });

  test('unknown transaction currency does not borrow a lone wallet', () {
    const transaction = FelicaTransaction(
      amountMinorUnits: 900,
      rawHex: '00',
      amountIsBalance: true,
    );
    expect(felicaAmountText(transaction, const [_yenWallet]), '900（币种未知）（残高）');
  });

  test('Suica trip does not infer yen from unconfirmed currency', () {
    final transaction = _record(currency: null);
    final trip = presentSuicaTrips([transaction]).single;
    expect(trip.journey.balanceAfterText, '900（币种未知）');
    expect(trip.entry.info.amountText, isNull);
    expect(trip.entry.info.fields.where((field) => field.$1 == '余额差'), isEmpty);
  });

  test('Suica zero balance and zero balance change remain integer yen', () {
    final trip = presentSuicaTrips([
      _record(kind: SuicaRecordKind.special, process: 2, balance: 0, change: 0),
    ]).single;
    expect(trip.journey.balanceAfterText, 'JP￥0');
    expect(trip.entry.info.amountText, '余额差 JP￥0');
  });

  test('invalid Suica date does not claim day precision', () {
    final transaction = suicaSample(date: [0, 0]);
    final trip = presentSuicaTrips([transaction]).single;
    final fields = _fields(trip);
    expect(trip.entry.info.timeText, '时间未解析');
    expect(trip.entry.dateText, '日期未知');
    expect(fields['时间精度'], '未知（日期未解析）');
  });

  test(
    'special single location is an occurrence place rather than an entry',
    () async {
      final stations = await _stations();
      final transaction = suicaSample(
        terminal: 0x12,
        process: 2,
        details: [1, 1, 0, 0],
      );
      final trip = presentSuicaTrips([transaction], stations: stations).single;
      final fields = _fields(trip);
      expect(trip.entry.info.title, '充值');
      expect(fields['发生地点'], '東京');
      expect(fields['地点原码'], '00/01/01');
      expect(
        fields.keys.where(
          (label) => label.startsWith('进站') || label.startsWith('出站'),
        ),
        isEmpty,
      );
      expect(trip.journey.start, isNull);
      expect(trip.journey.end, isNull);
    },
  );

  test(
    'one rail record owns both endpoints and keeps balance separate',
    () async {
      final stations = await _stations();
      final trips = presentSuicaTrips([
        _record(),
        _record(block: 1),
      ], stations: stations);
      expect(trips, hasLength(2));
      final trip = trips.first;
      expect(trip.journey.state, JourneyState.completed);
      expect(trip.journey.events, hasLength(1));
      expect(trip.journey.start?.station, '東京');
      expect(trip.journey.end?.station, '新橋');
      expect(trip.journey.start?.line, '東海道本');
      expect(trip.journey.start?.timeText, '仅记录日期');
      expect(trip.journey.cityLabel, '日本');
      expect(trip.journey.duration, isNull);
      expect(trip.entry.info.timeText, '2025-10-20');
      expect(trip.entry.info.amountText, '余额差 -JP￥100');
      expect(trip.journey.balanceAfterText, 'JP￥900');
      final fields = _fields(trip);
      expect(fields['历史块号'], '0');
      expect(fields['交易流水号'], '2');
      expect(fields['交易后余额'], 'JP￥900');
      expect(fields['进站原码'], contains('01'));
      expect(fields['站点数据 SHA256'], stations.hash);
    },
  );

  test('unknown and suppressed station codes stay visible without invented names', () async {
    final stations = await _stations();
    final unknown = presentSuicaTrips([
      _record(
        entry: const SuicaStationCode(
          areaCode: 2,
          lineCode: 255,
          stationCode: 254,
        ),
      ),
    ], stations: stations).single;
    expect(unknown.journey.start?.station, contains('未收录'));
    expect(unknown.journey.start?.station, contains('FF'));

    // This key exists in the database, but the record explicitly suppresses it.
    final suppressed = presentSuicaTrips([
      _record(
        entry: const SuicaStationCode(
          areaCode: 0,
          lineCode: 1,
          stationCode: 1,
          status: SuicaStationStatus.suppressed,
        ),
      ),
    ], stations: stations).single;
    expect(suppressed.journey.start?.station, isNot('東京'));
    expect(
      suppressed.entry.info.fields.where((f) => f.$1 == '进站原码').single.$2,
      contains('01'),
    );
  });

  test('公交充值按已保存的处理码恢复，保留原处理类型', () {
    final trip = presentSuicaTrips([
      _record(kind: SuicaRecordKind.bus, process: 0x1F, change: 500),
    ]).single;
    expect(trip.entry.info.title, '充值');
    expect(trip.entry.mode, TripModeFilter.other);
    final json = trip.toJson();
    final frozen = json['info'] as Map<String, dynamic>;
    frozen['title'] = '公交 / 路面电车 · 公交充值';
    json['mode'] = 'bus';
    final restored = SuicaTripPresentation.fromJson(json)!;
    expect(restored.entry.info.title, '充值');
    expect(restored.entry.mode, TripModeFilter.other);
    expect(restored.entry.info.fields, contains(('处理类型', '公交充值')));
  });

  test(
    'money direction never promotes unknown processing to recharge or purchase',
    () {
      final trip = presentSuicaTrips([
        _record(kind: SuicaRecordKind.unknown, process: 0xFE, change: 500),
      ]).single;
      expect(trip.entry.mode, TripModeFilter.other);
      expect(trip.entry.info.title, contains('0xFE'));
      expect(trip.entry.info.title, isNot(contains('充值')));
      expect(trip.entry.info.amountText, '余额差 +JP￥500');
      expect(trip.journey.start, isNull);
      expect(trip.journey.end, isNull);
    },
  );

  test(
    'frozen display survives JSON and a closed station repository',
    () async {
      final stations = await _stations();
      final original = presentSuicaTrips([
        _record(),
      ], stations: stations).single;
      final json = jsonDecode(jsonEncode(original.toJson()));
      stations.close();
      final restored = SuicaTripPresentation.fromJson(json);
      expect(restored, isNotNull);
      expect(restored!.journey.start?.station, '東京');
      expect(restored.journey.end?.station, '新橋');
      expect(restored.entry.info.rawHex, '16010000335401010103840300000200');
      expect(restored.entry.info.fields, original.entry.info.fields);
      expect(restored.entry.info.amountText, '余额差 -JP￥100');
      expect(restored.journey.cityLabel, '日本');
      expect(restored.toJson(), json);
      for (final invalid in [
        null,
        [],
        {},
        {'version': 9},
        {'version': 1, 'info': 3},
      ]) {
        expect(SuicaTripPresentation.fromJson(invalid), isNull);
      }
    },
  );

  test(
    'rail parsing resolves hex keys through trips and the read summary',
    () async {
      final stations = await _stations();
      for (final (entryLine, entryCode, exitLine, exitCode, start, end) in [
        (0xEF, 0x04, 0xAE, 0x09, '蔵前', '成田空港'),
        (0x03, 0x0D, 0x02, 0x03, '新宿', '秋葉原'),
      ]) {
        final tx = suicaSample(
          details: [entryLine, entryCode, exitLine, exitCode],
        );
        final trip = presentSuicaTrips([tx], stations: stations).single;
        expect(trip.journey.start?.station, start);
        expect(trip.journey.end?.station, end);
        expect(trip.entry.info.timeText, '2025-10-20');
        expect(trip.journey.start?.timeText, '仅记录日期');
        expect(trip.journey.cityLabel, '日本');
        expect(
          suicaTransactionSummary(tx, stations: stations),
          contains('$start → $end'),
        );
      }
    },
  );
}

Map<String, String> _fields(SuicaTripPresentation trip) => Map.fromEntries(
  trip.entry.info.fields.map((field) => MapEntry(field.$1, field.$2)),
);

const _yenWallet = FelicaWallet(
  walletId: 'suica.sf',
  kind: FelicaWalletKind.suicaJpy,
  name: 'Suica 电子货币',
  currency: 'JPY',
  balanceMinorUnits: 15000,
  readState: FelicaWalletReadState.success,
);

// Keep the decoded model independent from the raw record parser under test.
FelicaTransaction _record({
  SuicaRecordKind kind = SuicaRecordKind.rail,
  int process = 1,
  int block = 0,
  int balance = 900,
  int change = -100,
  String? currency = 'JPY',
  SuicaStationCode? entry,
}) {
  final rail = kind == SuicaRecordKind.rail;
  const tokyo = SuicaStationCode(areaCode: 0, lineCode: 1, stationCode: 1);
  const shimbashi = SuicaStationCode(areaCode: 0, lineCode: 1, stationCode: 3);
  return FelicaTransaction(
    time: DateTime(2025, 10, 20),
    amountMinorUnits: balance,
    decoded: true,
    sequence: block,
    currency: currency,
    walletKind: FelicaWalletKind.suicaJpy,
    amountIsBalance: true,
    rawHex: rail
        ? '16010000335401010103840300000200'
        : 'C7460000335400000103840300000200',
    suica: SuicaTransactionDetails(
      terminalCode: rail ? 0x16 : 0x12,
      processCode: process,
      recordSequence: 2,
      regionCode: 0,
      hasTime: false,
      kind: kind,
      balanceChangeYen: change,
      entryStation: rail ? entry ?? tokyo : null,
      exitStation: rail ? shimbashi : null,
    ),
  );
}

Future<SuicaStationRepository> _stations() async {
  final temporary = await Directory.systemTemp.createTemp('trafarch-suica-ui-');
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (_) async => temporary.path);
  final stations = await SuicaStationRepository.load(_PublishedBundle());
  addTearDown(() async {
    stations.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await temporary.delete(recursive: true);
  });
  return stations;
}

class _PublishedBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(await File(key).readAsBytes());
}
