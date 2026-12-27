import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_package.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tft_terminal_analysis.dart';
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_hex.dart';

import 'support/test_database.dart';
import 'support/tu_scenario.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final raw in ['["类型","线路"]', '["类型","线路",null]', '{"x":']) {
    test('只安装 TU 时畸形终端附加值不影响读卡，保留独立站名列和余额 $raw', () async {
      final temp = Directory.systemTemp.createTempSync('trafarch-tft-');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => temp.path);
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        temp.deleteSync(recursive: true);
      });
      final fixture = stationScenario((data) {
        data.add(
          '6510', '000100212401', 'M0.b.a', '原始线路', '原始站名',
          kind: 'bus',
          rawValueJson: raw,
        );
      });
      final app = AppDependencies(
        channel: _TftReader(),
        bundle: StationPackageBundle(rootBundle, {'TU': fixture.packages['TU']!}),
        database: testDatabase(),
        settingsStore: MemorySettingsStore(),
      );
      addTearDown(app.dispose);
      await app.scan.scanOnce();
      final knowledge = app.knowledgeBase!;
      expect(knowledge.packageHashes, contains('TU'));
      expect(knowledge.packageHashes, isNot(contains('CU')));
      expect(app.error, isNull);
      final capture = app.completedCardCapture!;
      expect(capture.balanceFen, 1000);
      final snapshot = CardSessionSnapshot.decode(capture.sessionDataJson!)!;
      final trips = (snapshot.extensions['localCardTrips'] as Map)['records'] as List;
      expect(trips, hasLength(3));
      expect(trips.first['terminalStation'], '原始站名');
      expect(trips.first['balanceDelta'], -336);
      final match = knowledge.tuLookup!.resolveBasic(
        city: '6510', terminal: '000100212401',
      );
      expect(match.lineName, '原始线路');
      expect(match.entry!.rawValueJson, raw);
    });
  }

  test(
    'an unavailable BRT dictionary preserves unknown count-purse terminals',
    () async {
      final scan = await LocalCardReader(_TftReader().transceive).scan();
      identifyTftTerminals(scan.applications, null);
      final wallet = scan.applications.singleWhere((app) => app.appId == 'tft');
      final trip = wallet.trips.singleWhere((r) => r.directory == '1002');
      expect(trip.terminalCarrier, isNull);
      expect(trip.tripDelta, -1);
    },
  );
  test('TFT scan freezes BRT station, count-purse bus and unknown terminal independently', () async {
    final temp = Directory.systemTemp.createTempSync('trafarch-tft-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => temp.path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      temp.deleteSync(recursive: true);
    });
    final app = AppDependencies(
      channel: _TftReader(),
      bundle: stationScenario(
        (data) =>
            data.add('6510', '000100212401', 'M0.b.a', '', '测试站', kind: 'bus'),
      ),
      database: testDatabase(),
      settingsStore: MemorySettingsStore(),
    );
    addTearDown(app.dispose);
    await app.scan.scanOnce();
    final snapshot = CardSessionSnapshot.decodeResult(
      app.completedCardCapture!.sessionDataJson!,
    ).snapshot!;
    final apps = snapshot.extensions['applicationEvidence'] as List;
    final wallet = apps.singleWhere((a) => a['appId'] == 'tft');
    final trips = (wallet['payload']['records'] as List)
        .whereType<Map<String, dynamic>>()
        .where((r) => r['type'] == 2)
        .toList();
    expect(trips.map((r) => r['terminalCarrier']), [13, null, 1]);
    expect(trips.map((r) => r['terminalStation']), ['测试站', null, null]);
    expect(trips.map((r) => r['cityCode']), [6100, 0, 6100]);
    final displays = trips
        .map(
          (row) => describeLocalTrip(
            restoreLocalTripRecord(row, profile: LocalTripProfile.tft)!,
            profile: LocalTripProfile.tft,
            currencySymbol: '¥',
          ),
        )
        .toList();
    expect(displays.map((d) => d.mode), [
      TripModeFilter.bus,
      TripModeFilter.other,
      TripModeFilter.bus,
    ]);
    expect(displays.first.info.subText, contains('测试站'));
    expect(displays.last.info.amountText, isNull);

    final standalone = snapshot.extensions['localCardTrips'] as Map;
    expect(standalone['cardNumber'], '12345678901234567890');
    final compatibilitySnapshot = CardSessionSnapshot(
      context: snapshot.context,
      extensions: {'localCardTrips': standalone},
    );
    final history = ArchiveHistory.projectLocalCardRecords([
      ArchiveBatchEvidence(
        id: 'local-only',
        readAt: 0,
        storedParseVersion: 1,
        origin: 'nfc',
        timeSource: 'captured',
        decoded: CardSessionSnapshot.decodeResult(
          compatibilitySnapshot.encode(),
        ),
        issues: const [],
      ),
    ]);
    expect(history, hasLength(3));
    final spending = projectGalleryArchiveSpending(
      ArchiveHistoryResult(card: null, localCardRecords: history),
    );
    expect(spending.categories, {'公共汽电车': 336, '其他': 256});
    expect(spending.rideCount, 1);
    final brt = history.singleWhere((r) => r.fields['terminalCarrier'] == 13);
    expect(brt.fields['directory'], 'TFT');
    expect(brt.fields['terminalStation'], '测试站');
    final fields = history
        .singleWhere((r) => r.fields['directory'] == '1002')
        .fields;
    final profile = localTripProfileOf(fields);
    expect(profile, LocalTripProfile.tft);
    final pass = restoreLocalTripRecord(fields, profile: profile)!;
    expect(pass.tripDelta, -1);
    expect(pass.timestamp, DateTime.utc(2026, 12, 6, 3));
    expect(pass.terminalCarrier, 1);
  });
}

class _TftReader implements NfcChannel {
  String directory = '';
  @override
  Future<NfcScanResult> scanOnce() async => NfcScanResult(
    uid: '01020304',
    technologies: const ['IsoDep'],
    isoDepConnected: true,
    timestamp: DateTime(2026, 12, 6),
  );
  @override
  Future<void> stopScan() async {}
  @override
  Future<List<int>> transceive(List<int> bytes) async {
    final command = LocalHex.bytesToHex(bytes);
    if (bytes[1] == 0xA4) {
      directory = switch (command) {
        '00A404000DD156000015B9ABB9B2D3A6D3C3' => 'TFT',
        '00A40000021002' when directory == 'TFT' => '1002',
        _ => '',
      };
      return directory.isEmpty ? [0x6A, 0x82] : [0x90, 0];
    }
    return LocalHex.hexToBytes(switch ((directory, command)) {
      ('TFT', '00B095001E') =>
        '0000610000000000000012345678901234567890202012012029120600009000',
      ('TFT', '805C000204') => '000003E89000',
      ('TFT', '00B201C417') =>
        '00010000000000015009000100212401202612060900009000',
      ('TFT', '00B202C417') =>
        '00020000000000010009112233445566202612061000009000',
      ('1002', '00B201C417') =>
        '00030000000000000109112233445566202612061100009000',
      _ => '6A83',
    });
  }
}
