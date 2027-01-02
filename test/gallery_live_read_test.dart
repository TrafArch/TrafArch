import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart'
    show
        ApplyInterceptor,
        DatabaseConnection,
        QueryExecutor,
        QueryInterceptor,
        Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/app/app_info.dart';
import 'package:transit_card_analyzer/app/trafarch_app.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/application/card_records_export.dart';
import 'package:transit_card_analyzer/features/archive/application/cu_archive_projection.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_import.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_location.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/archive_display_index.dart';
import 'package:transit_card_analyzer/features/archive/data/archive_projection_pages.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/data/tu_reader_backup.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_export_options.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_name_extension.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/archive/domain/pending_card_save.dart';
import 'package:transit_card_analyzer/features/recovery/recovery_state.dart';
import 'package:transit_card_analyzer/features/reference_data/data/card_provider_registry_asset.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/reference_match.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tft_balances.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/features/updates/cnb_release.dart';
import 'package:transit_card_analyzer/features/updates/cnb_transport.dart';
import 'package:transit_card_analyzer/features/updates/update_dialog.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart'
    show GalleryFaceCrop, GalleryRecord;
import 'package:transit_card_analyzer/gallery/gallery_feedback.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/memory/memory_platform.dart';
import 'package:transit_card_analyzer/platform/nfc/felica_channel.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/qr/qr_image_picker.dart';
import 'package:transit_card_analyzer/platform/storage/archive_document_store.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/local/card_aid.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_hex.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_process_parser.dart';
import 'package:transit_card_analyzer/services/downloaded_visual_pack.dart';
import 'package:transit_card_analyzer/shared/domain/archive_conflict_policy.dart';
import 'package:transit_card_analyzer/shared/domain/tft_balance_source.dart';

import 'beijing_bmac_test.dart'
    show beijingWalletSnapshot, beijingNewYearSnapshot;
import 'qingdao_cu_wallet_regression_test.dart' show qingdaoMetroReplay;
import 'support/archive_fixtures.dart' show capturedCuConsumption;
import 'shanghai_local_terminal_regression_test.dart'
    show scanHarbinMirrorLedger;
import 'support/gallery_actions.dart';
import 'support/gallery_view.dart';
import 'support/test_app.dart';
import 'support/gallery_async.dart';
import 'support/gallery_capture.dart';
import 'support/gallery_scroll.dart';
import 'support/gallery_wallpaper.dart';
import 'support/hex_fixture.dart';
import 'support/rail_visual_fixture.dart';
import 'support/test_database.dart';
import 'support/jt_t1179_sample.dart';

class _WalletDetailReads extends QueryInterceptor {
  final selected = <String>[];
  int largeTransfers = 0;
  int detailQueries = 0;
  int detailSourceChecks = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    if (statement.contains('FROM archive_display_index v') &&
        statement.contains('WHERE v.card_id=?') &&
        statement.contains('v.body') &&
        statement.contains('v.format')) {
      detailQueries++;
      if (statement.contains('d.payload_json')) detailSourceChecks++;
    }
    for (final row in rows) {
      if (row.values.whereType<String>().any((s) => s.length > 256 * 1024)) {
        largeTransfers++;
      }
    }
    if (statement.contains('s.*, d.payload_json, d.dirty')) {
      selected.addAll(rows.map((row) => row['id'] as String));
    }
    return rows;
  }
}

Future<void> _awaitStoredView(
  WidgetTester tester,
  AppDatabase db,
  String id,
) async {
  final index = ArchiveDisplayIndex(db);
  for (var i = 0; i < 250; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    final indexed = await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return await index.read(id) != null;
    });
    if (indexed == true) return;
  }
  fail('保存后无需点开详情就能生成跨进程投影');
}

CardArchiveDocument _journeyCard(
  String id,
  int count, {
  required int numberSuffix,
  int credits = 0,
  String line = '1号线',
  int fareFen = 250,
  String cityCode = '1000',
  String? cityName,
  String cardCityCode = '1000',
  String from = '火车站',
  String to = '市民中心',
}) {
  TUnionTripRecord cycle(int day, bool exit) {
    final end = exit ? '02' : '01';
    final fare = (exit ? fareFen : 0).toRadixString(16).padLeft(8, '0');
    final raw =
        '${exit ? '04' : '03'}00000030000100${end}01'
        '001500${end}000100${fare}00002710'
        '202611${day.toString().padLeft(2, '0')}08${exit ? '36' : '12'}00'
        '${cityCode}01011000FFFFFFFF000000000000';
    return const TUnionProcessParser().parseCycleTrip(fromHex(raw))!;
  }

  final cycles = [
    for (var day = count; day > 0; day--) ...[
      cycle(day, true),
      cycle(day, false),
    ],
  ];
  final data = CardSessionSnapshot(
    parseVersion: 20,
    context: const ArchiveContext(
      systemId: 'TU',
      applicationId: 'A000000632010105',
      timeZoneOffsetMinutes: 480,
      clockBasis: 'device-local-card-time-unverified',
      currencyCode: 'CNY',
      minorUnitDigits: 2,
      observedFields: {'balanceFen': true},
    ),
    cardCityCode: cardCityCode,
    recordProvenance: {
      for (var p = 0; p < count * 2; p++)
        'cycle[$p]': {
          'sfi': 0x1E,
          'recordNumber': p + 1,
          'recordNumberIsReliable': true,
          'rawHex': cycles[p].rawHex,
          'capturedDisplay': {
            'line': line,
            'cityName': ?cityName,
            'station': p.isEven ? to : from,
          },
        },
    },
    processTrips: cycles,
    trips: [
      for (var i = credits; i > 0; i--)
        TransitTrip(
          time: DateTime(2026, 10, i, 12),
          amountFen: 1000,
          overdraftLimitFen: 0,
          isConsume: false,
          typeName: '充值',
          sequence: i,
          terminalId: '000001',
        ),
    ],
  ).encode();
  final timestamp = DateTime(2026, 12, 1).millisecondsSinceEpoch;
  final number = numberSuffix.toString().padLeft(16, '0');
  final fingerprint = 'tunion:0200100000000000:$number';
  return CardArchiveDocument(
    card: SavedCard(
      id: id,
      cardFingerprint: fingerprint,
      cardType: CardTypes.chinaTunion,
      cardNumber: number,
      officialName: '通勤卡 · $count 组行程',
      identificationSource: 'unknown',
      createdAt: 1,
      updatedAt: 1,
      lastReadAt: timestamp,
      sessionDataJson: data,
      balanceFen: 10000 - count * 250,
      currencyCode: 'CNY',
    ),
    batches: [
      CardReadBatch(
        id: 'batch-$id',
        cardId: id,
        cardFingerprint: fingerprint,
        readAt: timestamp,
        parseVersion: 20,
        payloadJson: data,
      ),
    ],
    fieldObservationTimes: const {},
  );
}

class _BlockedArchiveRead extends QueryInterceptor {
  _BlockedArchiveRead({
    this.fingerprintOnly = false,
    this.revisionOnly = false,
    this.holdAll = false,
  });
  final bool fingerprintOnly;
  final bool revisionOnly;
  final bool holdAll;
  bool armed = false;
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (armed &&
        (!entered.isCompleted || (holdAll && !release.isCompleted)) &&
        (!revisionOnly || statement.contains('v.revision=? AND')) &&
        (!fingerprintOnly || statement.contains('card_fingerprint'))) {
      if (!entered.isCompleted) entered.complete();
      await release.future;
    }
    return executor.runSelect(statement, args);
  }
}

class _BlockedCardInsert extends QueryInterceptor {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool armed = false;

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (armed && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    return executor.runInsert(statement, args);
  }
}

class _RecoveryMemory extends NoopMemoryPlatform {
  String? checkpoint;
  Completer<void>? delayRead;
  int failedReads = 0;

  @override
  Future<String?> readRecovery() async {
    await delayRead?.future;
    if (failedReads > 0) {
      failedReads--;
      throw StateError('read failed');
    }
    return checkpoint;
  }

  @override
  Future<void> clearRecovery() async => checkpoint = null;

  @override
  Future<void> writeRecovery(String content) async => checkpoint = content;
}

// Observe where the actual field-ledger projection reads the first imported
// row after the repository has loaded the selected card from SQLite.
class _ObservedDetailFields extends MapView<String, dynamic> {
  _ObservedDetailFields(super.map, this.report);
  final SendPort report;
  bool reported = false;

  @override
  dynamic operator [](Object? key) {
    if (key == 'time' && !reported) {
      reported = true;
      report.send(Isolate.current.controlPort);
    }
    return super[key];
  }
}

class _ObservedDetailRepository extends CardRepository {
  _ObservedDetailRepository(super.db, this.report);
  final SendPort report;
  bool delivered = false;

  @override
  Stream<List<ArchiveRows>> watchArchiveRowsForDetail(
    String id, {
    ArchiveDetailCache? cache,
  }) => super.watchArchiveRowsForDetail(id, cache: cache).map((rows) {
    delivered = true;
    return [
      for (final row in rows)
        ArchiveRows(
          card: row.card,
          batches: row.batches,
          importedRecords: [
            _ObservedDetailFields(row.importedRecords.first, report),
            ...row.importedRecords.skip(1),
          ],
        ),
    ];
  });
}

class _FailSavedCardLookup extends CardRepository {
  _FailSavedCardLookup(super.db);
  bool failLookup = false;

  @override
  Future<SavedCard?> cardByFingerprint(String fingerprint) {
    if (failLookup) throw StateError('读取刚保存的卡片失败');
    return super.cardByFingerprint(fingerprint);
  }
}

class _ObservedDetailApp extends AppDependencies {
  _ObservedDetailApp(this.cardRepository, {super.channel})
    : super(
        database: cardRepository.db,
        bundle: MissingTestAssets(),
        settingsStore: MemorySettingsStore(),
        logger: AppLogger(store: MemoryLogStore()),
      );

  @override
  final CardRepository cardRepository;
}

/// The initial lookup races an automatic insertion. Delay only delivery of
/// the committed row, leaving the read and the real database write untouched.
class _HeldSavedRead extends CardRepository {
  _HeldSavedRead(super.db);

  final inserted = Completer<void>();
  final release = Completer<void>();

  @override
  Stream<List<ArchiveRows>> watchArchiveRowsForRead({
    required String? fingerprint,
    required Set<String> tuReaderFingerprints,
  }) async* {
    if (fingerprint != null) yield const [];
    await for (final rows in super.watchArchiveRowsForRead(
      fingerprint: fingerprint,
      tuReaderFingerprints: tuReaderFingerprints,
    )) {
      if (rows.isNotEmpty) {
        if (!inserted.isCompleted) inserted.complete();
        await release.future;
      }
      yield rows;
    }
  }
}

class _ObservedPreviewRepository extends CardRepository {
  _ObservedPreviewRepository(
    super.db, {
    this.previewReady,
    this.previewId,
    this.inputReady,
  });

  final Future<void>? previewReady;
  final String? previewId;
  final Future<void>? inputReady;
  final requested = <String>[];
  int materializedRows = 0;
  int indexSubscriptions = 0;

  @override
  Stream<List<SavedCard>> watchWalletIndex() {
    indexSubscriptions++;
    return super.watchWalletIndex();
  }

  @override
  Future<WalletDetailInput?> walletDetailInput(String id) async {
    requested.add(id);
    final input = await super.walletDetailInput(id);
    await inputReady;
    return input;
  }

  @override
  Future<({SavedCard card, Map<String, dynamic> extensions})?> walletPreview(
    String id,
  ) async {
    if (previewReady != null && (previewId == null || previewId == id)) {
      await previewReady;
    }
    return super.walletPreview(id);
  }

  @override
  Future<ArchiveRows> getArchiveRows(String cardId) {
    materializedRows++;
    return super.getArchiveRows(cardId);
  }
}

class _DelayedRenameRepository extends CardRepository {
  _DelayedRenameRepository(super.db);

  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> renameCard(String id, String? customName) async {
    entered.complete();
    await release.future;
    await super.renameCard(id, customName);
  }
}

class _MemoryFaceStore implements GalleryFaceStore {
  final values = <String, GalleryFaceSnapshot>{};
  final reads = <String>[];
  Completer<void>? readGate;
  final readGates = <String, Completer<void>>{};
  void Function(String id)? onRead;

  @override
  Future<GalleryFaceSnapshot?> read(String cardId) async {
    reads.add(cardId);
    onRead?.call(cardId);
    if (readGates[cardId] ?? readGate case final gate?) await gate.future;
    if (failReads) throw StateError('face storage temporarily unavailable');
    return values[cardId];
  }

  bool failReads = false;

  @override
  Future<void> write(String cardId, GalleryFaceSnapshot snapshot) async {
    values[cardId] = snapshot;
  }

  @override
  Future<void> delete(String cardId) async => values.remove(cardId);
}

void main() {
  setUpAll(() async {
    // The shared catalog future must outlive each widget test's fake clock.
    await loadDownloadedVisualPack();
  });
  // Memory pressure clears rootBundle. A later launch can cache the registry
  // Future on a widget's fake clock, which the next runAsync cannot advance.
  tearDown(() => rootBundle.evict(CardProviderRegistryAsset.path));

  group('首页读卡与自动保存', () {
    testWidgets('旧卡策略读取失败时先询问，不改原卡和偏好，允许明确选择询问', (tester) async {
      final store = _UnreadablePolicyStore();
      final app = (await _showGallery(tester, settingsStore: store)).app;
      final imported = _tuReaderArchive();
      final repo = app.cardRepository;
      await tester.runAsync(() => repo.importDocuments([imported]));
      await _read(tester, '开始读取');
      final saved = (await tester.savedCards(repo))!.single;
      expect(saved.cardFingerprint, imported.card.cardFingerprint);
      expect(saved.lastReadAt, isNull);
      expect(store.values[SettingsKeys.archiveConflictPolicy], 'skip');
      expect(find.text('更新'), findsOneWidget);
      await tester.tapAndLoad(find.text('更新'));
      final updated = (await tester.savedCards(repo))!.single;
      expect(updated.id, saved.id);
      expect(updated.cardFingerprint, app.lastCardFingerprint);
      await _openSettingsControl(tester, find.text('已存在的记录'));
      expect(find.textContaining('未能读取原设置'), findsOneWidget);
      await tester.tapAndSettle(find.text('已存在的记录'));
      await tester.tapAndSettle(find.text('每次询问'));
      expect(store.values[SettingsKeys.archiveConflictPolicy], 'ask');
      expect(find.textContaining('未能读取原设置'), findsNothing);
      await _unmount(tester);
    });

    testWidgets('异步重算同一份账本不丢失仍有效的行程筛选', (tester) async {
      final app = (await _showGallery(tester)).app;
      final imported = _tuReaderArchive();
      await tester.runAsync(
        () => app.cardRepository.importDocuments([imported]),
      );
      await app.setAutoSaveEnabled(true);
      await app.setArchiveConflictPolicy(ArchiveConflictPolicy.skip);
      await _read(tester, '开始读取');
      final controller = tester.gallery;
      await tester.waitUntil(
        () => controller.trips.length == 2,
        '本次未保存结果和导入历史应合并展示',
      );
      await _navigate(tester, 'trips');
      final mode = controller.trips.first['mode'] as String;
      const source = 'TU-Reader 行旅录';
      for (final (menu, value) in [('全部来源', source), ('全部方式', mode)]) {
        await tester.tapAndSettle(find.text(menu));
        await tester.tapKeyAndSettle(ValueKey('menu-option-$value'));
      }
      expect((controller.source, controller.mode), (source, mode));
      final before = controller.trips;
      final writing = app.setIncludeShanghaiOverdraft(
        !app.includeShanghaiOverdraft,
      );
      await tester.pump();
      expect(controller.trips, isEmpty);
      expect(find.text('暂无本次读取结果'), findsNothing);
      expect(find.text('请在首页重新读取卡片'), findsNothing);
      expect(find.text('正在整理行程'), findsNothing);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('正在整理行程'), findsOneWidget);
      await writing;
      await tester.waitUntil(
        () =>
            !identical(controller.trips, before) &&
            controller.trips.length == 2,
        '原账本按新设置异步计算完成',
      );
      await tester.pump();
      expect(find.text('正在整理行程'), findsNothing);
      expect((controller.source, controller.mode), (source, mode));
      expect(app.recoveryFilters['gallery:trips'], [source, mode]);
      expect(controller.filteredTrips, isNotEmpty);
      await _unmount(tester);
    });

    testWidgets('已导入的同卡按策略跳过，确认更新前保留导入指纹', (tester) async {
      final app = (await _showGallery(tester)).app;
      final imported = _tuReaderArchive();
      final repo = app.cardRepository;
      await tester.runAsync(() => repo.importDocuments([imported]));
      await app.setAutoSaveEnabled(true);
      await app.setArchiveConflictPolicy(ArchiveConflictPolicy.skip);
      await _read(tester, '开始读取');
      expect(app.archive.saveDisposition, CaptureSaveDisposition.skipped);
      final skipped = (await tester.savedCards(repo))!.single;
      expect(skipped.cardFingerprint, imported.card.cardFingerprint);
      expect(skipped.lastReadAt, isNull);
      await app.setArchiveConflictPolicy(ArchiveConflictPolicy.ask);
      await _read(tester, '再次读取');
      expect(find.text('更新'), findsOneWidget);
      expect((await tester.savedCards(repo))!.single, skipped);
      await tester.tapAndLoad(find.text('更新'));
      final updated = (await tester.savedCards(repo))!.single;
      expect(updated.id, skipped.id);
      expect(updated.cardFingerprint, app.lastCardFingerprint);
      expect(updated.balanceFen, 10000);
      await _unmount(tester);
    });

    for (final policy in ArchiveConflictPolicy.values) {
      testWidgets('恢复现场能认出已导入的行旅录同卡，无需重新命名 ${policy.name}', (tester) async {
        final app = (await _showGallery(tester)).app;
        final repo = app.cardRepository;
        await _read(tester, '开始读取');
        final item = app.pendingCardSave!;
        final imported = _tuReaderArchive();
        await tester.runAsync(() => repo.importDocuments([imported]));
        app.archive.clearSession();
        app.recoveredCapture = _recoverableCapture(item);
        await app.setArchiveConflictPolicy(policy);
        await _settleIo(tester);
        await tester.tapAndLoad(find.text('保存卡片'));
        expect(find.byType(TextField), findsNothing);
        if (policy == ArchiveConflictPolicy.ask) {
          expect(find.text('记录已存在'), findsOneWidget);
          expect(app.recoveredCapture!.canSave, isTrue);
          final unchanged = (await tester.savedCards(repo))!.single;
          expect(unchanged.cardFingerprint, imported.card.cardFingerprint);
          await tester.tapAndLoad(find.text('覆盖'));
        }
        final saved = (await tester.savedCards(repo))!.single;
        final skipped = policy == ArchiveConflictPolicy.skip;
        expect(saved.id, imported.card.id);
        expect(
          saved.cardFingerprint,
          skipped ? imported.card.cardFingerprint : item.fingerprint,
        );
        expect(saved.lastReadAt == null, skipped);
        expect(app.recoveredCapture!.canSave, isFalse);
        if (!skipped) {
          final controller = tester.gallery;
          await tester.waitUntil(
            () => controller.current.saved && controller.current.id == saved.id,
            '首页收到行旅录档案绑定实卡后的结果',
          );
          await tester.pumpAndSettle();
        }
        expect(find.text(skipped ? '已跳过' : '已保存'), findsOneWidget);
        await _unmount(tester);
      });
    }

    testWidgets('旧偏好和自动保存不会启动监听，首页手动读取后即释放会话', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final reader = _ForegroundReader();
      final store = MemorySettingsStore({
        SettingsKeys.readAnytimeEnabled: 'true',
        SettingsKeys.autoSaveEnabled: 'true',
      });
      final fixture = await _showGallery(
        tester,
        reader: reader,
        settingsStore: store,
      );
      expect(reader.armed, isFalse);
      final autoSave = find.widgetWithText(SwitchListTile, '自动保存');
      await _openSettingsControl(tester, autoSave);
      expect(find.text('随时读取'), findsNothing);
      expect(tester.widget<SwitchListTile>(autoSave).value, isTrue);
      expect(reader.armed, isFalse);
      await tester.popAndSettle();
      expect(reader.armed, isFalse);
      await tester.tap(find.widgetWithText(TextButton, '开始读取'));
      await tester.waitUntil(() => reader.armed, '点击后等待贴卡');
      expect(reader.tap(), isTrue);
      await tester.waitForText('已自动保存', '首页自动保存');
      await tester.pumpAndSettle();
      expect(reader.closes, 1);
      expect(reader.armed, isFalse);
      expect(await tester.savedCards(fixture.repository), hasLength(1));
      await _unmount(tester);
    });

    const connectionIssue = NfcMetadataIssue(
      stage: 'ISO-DEP',
      exception: 'java.io.IOException',
    );
    PlatformException tagLost() => PlatformException(
      code: 'TRANSCEIVE_FAILED',
      details: {'exception': 'android.nfc.TagLostException'},
    );

    Future<_Fixture> startForegroundRead(
      WidgetTester tester,
      _ForegroundReader reader,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final fixture = await _showGallery(tester, reader: reader);
      await tester.tap(find.text('开始读取'));
      await tester.pump();
      expect(reader.armed, isTrue);
      return fixture;
    }

    void coverHome(WidgetTester tester) {
      unawaited(
        showDialog<void>(
          context: tester.element(find.byKey(const ValueKey('nav-home'))),
          builder: (_) => const AlertDialog(title: Text('其他操作')),
        ),
      );
    }

    Future<void> lockAndResume(WidgetTester tester) async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();
      }
    }

    for (final cover in ['弹窗', '锁屏']) {
      for (final failed in [false, true]) {
        testWidgets('扫码等 NFC 关闭时被$cover遮挡，恢复后不再执行旧请求 关闭失败=$failed', (
          tester,
        ) async {
          final reader = _ForegroundReader();
          final app = (await startForegroundRead(tester, reader)).app;
          final first = reader.current;
          final closing = reader.close = Completer<void>();
          reader.closeFails = failed;
          await tester.tapAndPump(find.byTooltip('扫码'));
          expect(reader.closeRequests, [first]);
          expect(tester.gallery.page, GalleryPage.home);
          if (cover == '弹窗') {
            coverHome(tester);
            await tester.pumpFromStart(300);
            expect(find.text('其他操作'), findsOneWidget);
            await tester.binding.handlePopRoute();
            await tester.pumpFromStart(300);
          } else {
            await lockAndResume(tester);
          }
          closing.complete();
          await tester.pumpAndSettle();
          expect(app.nfcReleaseFailed, failed);
          expect(tester.gallery.page, GalleryPage.home);
          expect(find.text('NFC 尚未关闭，无法进入扫码。请重试。'), findsNothing);
          expect(reader.armed, isFalse);
          reader.closeFails = false;
          await tester.tapAndSettle(find.byTooltip('扫码'));
          expect(tester.gallery.page, GalleryPage.qr);
          expect(reader.closeRequests, [first, if (failed) first]);
          await _unmount(tester);
        });
      }
    }

    for (final action in ['切页', '弹窗遮挡', '进入扫码页', '从相册导入', '取消档案导入']) {
      testWidgets('首页本地整理时$action，返回后仍可保存已读完的卡片', (tester) async {
        final reader = _ForegroundReader();
        final fixture = await startForegroundRead(tester, reader);
        final app = fixture.app;
        final processing = Completer<void>();
        final complete = app.scan.onCompleted!;
        app.scan.onCompleted = (result, id, time, current) async {
          await processing.future;
          await complete(result, id, time, current);
        };
        expect(reader.tap(), isTrue);
        await tester.waitUntil(() => app.finishingReadLocally, '进入本地整理');
        expect(reader.closes, 1);
        if (action == '切页') {
          await tester.tap(find.byKey(const ValueKey('nav-trips')));
        } else if (action == '弹窗遮挡') {
          coverHome(tester);
        } else if (action == '取消档案导入') {
          final row = find.text('导入卡片记录');
          await _openSettingsControl(tester, row);
          await tester.tapAndPump(row);
          await tester.waitUntil(() => fixture.documents.opens == 1, '打开文件选择器');
        } else {
          await tester.tapAndPump(find.byTooltip('扫码'), advanceMs: 400);
          expect(tester.gallery.page, GalleryPage.qr);
          if (action == '从相册导入') {
            final messenger = tester.binding.defaultBinaryMessenger;
            var picks = 0;
            messenger.setMockMethodCallHandler(qrImagePickerChannel, (_) async {
              picks++;
              return null;
            });
            addTearDown(
              () => messenger.setMockMethodCallHandler(
                qrImagePickerChannel,
                null,
              ),
            );
            await tester.tapAndPump(find.text('从相册导入'));
            expect(picks, 1);
          }
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        processing.complete();
        await _settleIo(tester);
        expect(app.pendingCardSave?.balanceFen, 10000);
        if (action == '切页') {
          final c = tester.gallery;
          expect(c.page, GalleryPage.trips);
          expect(c.trips, isNotEmpty);
          await _navigate(tester, 'home');
        } else {
          if (action == '弹窗遮挡') {
            expect(find.text('其他操作'), findsOneWidget);
          } else if (action == '取消档案导入') {
            expect(tester.gallery.page, GalleryPage.settings);
          } else {
            expect(tester.gallery.page, GalleryPage.qr);
          }
          await tester.popAndSettle();
        }
        expect(reader.closes, 1);
        expect(reader.armed, isFalse);
        expect(find.text('保存到卡包'), findsOneWidget);
        await _unmount(tester);
      });
    }

    for (final listed in [true, false]) {
      testWidgets('现金日志为空时区分钱包未读到与单一现金应用，目录声明钱包=$listed', (tester) async {
        final reader = _ForegroundReader(
          replayApdu: (frame) async =>
              LocalHex.hexToBytes(switch (LocalHex.bytesToHex(frame)) {
                '00A40000023F0000' when listed =>
                  '6F2D840E325041592E5359532E4444463031A51BBF0C18'
                      '610A4F08A000000632010106610A4F08A0000006320101059000',
                '00A4040008A00000063201010600' =>
                  '6F148408A000000632010106A508BF0C059F4D020B0A9000',
                '80CA9F4F00' => '9F4F0D9A039F21039F02065F2A029C019000',
                '00B2015C00' => '6A83',
                _ => '6A82',
              }),
        );
        final fixture = await startForegroundRead(tester, reader);
        expect(reader.tap(), isTrue);
        await tester.waitUntil(() => fixture.app.hasCompletedRead, '现金应用已确认');
        await tester.pumpAndSettle();
        expect(fixture.app.parsedCard?.parserId, CardParserIds.tunionCash);
        expect(fixture.app.pendingCardSave, isNull);
        expect(
          find.textContaining('部分读取'),
          listed ? findsOneWidget : findsNothing,
        );
        expect(
          find.textContaining('未能读取电子钱包'),
          listed ? findsOneWidget : findsNothing,
        );
        expect(find.text('暂无行程记录'), listed ? findsNothing : findsOneWidget);
        expect(find.text('再次读取').hitTestable(), findsOneWidget);
        void expectUnknownCurrency(String label) {
          final row = find.ancestor(
            of: find.text(label),
            matching: find.byType(Row),
          );
          _expectIn(row.first, find.text('未知'));
        }

        await _navigate(tester, 'expert');
        expectUnknownCurrency('货币');
        await tester.tapAndSettle(find.text('交通数据解析'));
        expectUnknownCurrency('币种');
        await _unmount(tester);
      });
    }

    for (final failedConnect in [true, false]) {
      testWidgets('首页首次${failedConnect ? "连接失败" : "收包前丢卡"}时自动重连一次并完成逐应用读取', (
        tester,
      ) async {
        final replies = _Reader(_CardKind.tu);
        var loseFirstFrame = !failedConnect;
        final reader = _ForegroundReader(
          replayApdu: (frame) {
            if (loseFirstFrame) {
              loseFirstFrame = false;
              throw tagLost();
            }
            return replies.transceive(frame);
          },
        )..close = Completer<void>();
        final fixture = await startForegroundRead(tester, reader);
        final first = reader.current;
        expect(
          reader.tap(issue: failedConnect ? connectionIssue : null),
          isTrue,
        );
        await tester.waitUntil(() => reader.closes == 1, '原会话关闭');
        expect(reader.armed, isFalse);
        reader.close!.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(reader.armed, isTrue);
        expect(reader.current, isNot(first));
        expect(fixture.app.pendingCardSave, isNull);
        await tester.pump(const Duration(milliseconds: 900));
        expect(reader.armed, isTrue);
        expect(reader.silentWaits, [false, true]);
        final exchanging = reader.block = Completer<void>();
        expect(reader.tap(), isTrue);
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        expect(reader.closes, 1, reason: '重新发现的时限不限制已经开始的逐应用读取');
        exchanging.complete();
        await tester.waitUntil(
          () => fixture.app.pendingCardSave != null,
          '重新发现成功后完成逐应用读取',
        );
        expect(fixture.app.pendingCardSave!.balanceFen, 10000);
        expect(reader.closeRequests, [first, reader.current]);
        expect(reader.armed, isFalse);
        await _unmount(tester);
      });
    }

    testWidgets('恢复卡片后重读丢卡，重连超时只保留旧摘要，不沿用旧行程和专家证据', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final memory = _RecoveryMemory();
      final original = await _showGallery(tester, memoryPlatform: memory);
      await _read(tester, '开始读取');
      expect(
        await tester.runAsync(() => original.app.handleMemoryPressure(true)),
        isTrue,
      );
      await _unmount(tester);
      final reader = _ForegroundReader(replayApdu: (_) => throw tagLost());
      final fixture = await _showGallery(
        tester,
        database: original.app.cardRepository.db,
        memoryPlatform: memory,
        reader: reader,
      );
      final c = tester.gallery;
      expect(c.trips, isNotEmpty);
      final previous = c.current.id;
      await tester.tap(find.text('再次读取'));
      await tester.pump();
      expect(reader.tap(), isTrue);
      await tester.pump();
      expect(reader.silentWaits, [false, true]);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(fixture.app.recoveredCapture, isNull);
      expect(fixture.app.pendingCardSave, isNull);
      expect(find.text('读取失败，保留上次结果'), findsOneWidget);
      expect(c.current.id, previous);
      expect(c.trips, isEmpty);
      await _navigate(tester, 'expert');
      expect(find.text('暂无本次读取结果'), findsOneWidget);
      await _unmount(tester);
    });

    for (final end in ['再次失败', '超时', '切页', '后台', '弹窗遮挡', '取消', '系统停止']) {
      testWidgets('首页自动重连遇到$end，不自行重开', (tester) async {
        final reader = _ForegroundReader();
        final fixture = await startForegroundRead(tester, reader);
        final c = tester.gallery;
        expect(reader.tap(issue: connectionIssue), isTrue);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(reader.armed, isTrue);
        expect(find.text('正在重新连接卡片'), findsOneWidget);
        switch (end) {
          case '再次失败':
            expect(reader.tap(issue: connectionIssue), isTrue);
          case '切页':
            await _navigate(tester, 'trips');
            await _navigate(tester, 'home');
          case '后台':
            await lockAndResume(tester);
          case '弹窗遮挡':
            coverHome(tester);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            expect(reader.armed, isFalse);
            await tester.binding.handlePopRoute();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
          case '取消':
            c.cancelRead();
          case '系统停止':
            final waiting = reader.waiting!;
            reader.waiting = null;
            waiting.completeError(PlatformException(code: 'NFC_STOPPED'));
        }
        await tester.pump();
        expect(reader.silentWaits, [false, true]);
        if (end != '超时') expect(reader.armed, isFalse);
        await tester.pump(const Duration(seconds: 3));
        expect(reader.armed, isFalse);
        expect(reader.closes, 2);
        expect(c.readState, GalleryReadState.failed);
        expect(fixture.app.pendingCardSave, isNull);
        if (end == '弹窗遮挡') {
          await tester.pumpAndSettle();
          await tester.tap(find.text('重新读取'));
          await tester.pump();
          expect(reader.silentWaits, [false, true, false]);
          expect(reader.tap(), isTrue);
          await _settleIo(tester);
          expect(fixture.app.pendingCardSave?.balanceFen, 10000);
        }
        await _unmount(tester);
      });
    }

    for (final reason in ['已有响应', '普通通信异常', '释放失败', '不支持的卡']) {
      testWidgets('首页不自动重连（$reason）', (tester) async {
        var exchanges = 0;
        final reader = _ForegroundReader(
          replayApdu: (frame) async {
            if (reason == '普通通信异常') {
              throw PlatformException(code: 'TRANSCEIVE_FAILED');
            }
            if (reason == '不支持的卡' || exchanges++ == 0) {
              return [0x6a, 0x82];
            }
            throw tagLost();
          },
        )..closeFails = reason == '释放失败';
        final fixture = await startForegroundRead(tester, reader);
        expect(
          reader.tap(issue: reader.closeFails ? connectionIssue : null),
          isTrue,
        );
        await tester.waitUntil(
          () => reader.closes == 1 && !fixture.app.scanning,
          '首次会话已结束',
        );
        expect(reader.armed, isFalse);
        expect(fixture.app.hasCompletedRead, reason == '不支持的卡');
        if (reason == '已有响应') {
          expect(fixture.app.scan.frames.first.response, [0x6a, 0x82]);
          expect(fixture.app.scan.frames.last.errorCode, 'TRANSCEIVE_FAILED');
        }
        await _unmount(tester);
      });
    }

    testWidgets('首页等卡反复失败不无限自动重连，未收到新标签仍可保存原卡', (tester) async {
      final reader = _ForegroundReader();
      final fixture = await startForegroundRead(tester, reader);
      expect(reader.tap(), isTrue);
      await _settleIo(tester);
      final pending = fixture.app.pendingCardSave!;
      await tester.tap(find.text('再次读取'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('正在等待 NFC 卡片'), findsOneWidget);
      expect(find.text('已读完卡片，可以移开'), findsNothing);
      for (var i = 0; i < 2; i++) {
        final waiting = reader.waiting!;
        reader.waiting = null;
        waiting.completeError(PlatformException(code: 'NFC_SCAN_FAILED'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }
      expect(reader.armed, isFalse);
      expect(reader.closes, 3);
      expect(fixture.app.pendingCardSave, same(pending));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('保存到卡包'), findsOneWidget);
      final retry = find.text('读取中断，请点按读取按钮重试');
      expect(retry, findsOneWidget);
      await tester.tap(find.text('再次读取'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(reader.armed, isTrue);
      expect(retry, findsNothing);
      expect(reader.tap(), isTrue);
      await _settleIo(tester);
      expect(
        fixture.app.pendingCardSave!.pendingSaveId,
        isNot(pending.pendingSaveId),
      );
      await _unmount(tester);
    });

    for (final action in ['切页', '重开', '后台恢复', '弹窗返回', '留在原页']) {
      testWidgets('等卡失败的关闭回执迟到，只给仍在等卡的页面提示 $action', (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final reader = _ForegroundReader();
        final fixture = await _showGallery(tester, reader: reader);
        await tester.tap(find.text('开始读取'));
        await tester.waitUntil(() => reader.armed, '首次等卡');
        final old = reader.current!;
        final closing = reader.close = Completer<void>();
        final waiting = reader.waiting!;
        reader.waiting = null;
        waiting.completeError(
          PlatformException(
            code: 'NFC_SCAN_FAILED',
            details: {'sessionId': old},
          ),
        );
        await tester.pump();
        expect(fixture.app.scan.releasing, isTrue);
        if (action == '后台恢复') {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        } else if (action == '弹窗返回') {
          coverHome(tester);
          await tester.pumpFromStart(300);
          expect(find.text('其他操作'), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpFromStart(300);
          expect(reader.armed, isFalse);
        } else if (action != '留在原页') {
          await _navigate(tester, 'cards');
          expect(tester.gallery.page, GalleryPage.cards);
          if (action == '重开') {
            await _navigate(tester, 'home');
            await tester.tap(find.text('开始读取'));
            await tester.pump();
            expect(reader.armed, isFalse);
          }
        }
        closing.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));
        final message = find.text('读取中断，请重新贴卡');
        if (action != '留在原页') {
          expect(message, findsNothing);
          if (action == '切页') {
            await _navigate(tester, 'home');
            await tester.tap(find.text('开始读取'));
            await tester.pump();
          } else if (action == '后台恢复' || action == '弹窗返回') {
            // The old wait must not use up reconnection for a newly found tag.
            expect(reader.tap(issue: connectionIssue), isTrue);
            await tester.pump();
            expect(reader.silentWaits, [false, false, true]);
          }
        } else {
          expect(message, findsOneWidget);
          expect(reader.armed, isFalse);
          await tester.pump(const Duration(seconds: 1));
        }
        expect(reader.armed, isTrue);
        expect(reader.current, isNot(old));
        expect(reader.tap(), isTrue);
        await tester.waitUntil(
          () => fixture.app.hasCompletedRead,
          '新等卡会话可完成逐应用读取',
        );
        expect(reader.commands, isNotEmpty);
        await tester.pump(const Duration(milliseconds: 300));
        expect(message, findsNothing);
        await _unmount(tester);
      });
    }

    testWidgets('等卡时切到后台关闭失败，回到首页能重试并完成逐应用读取', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final reader = _ForegroundReader();
      final fixture = await _showGallery(tester, reader: reader);
      final controller = tester.gallery;
      await tester.tap(find.text('开始读取'));
      await tester.waitUntil(() => reader.armed, '首次等卡');
      final first = reader.current;
      reader.closeFails = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.waitUntil(() => fixture.app.nfcReleaseFailed, '后台释放等卡会话失败');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(controller.readState, GalleryReadState.failed);
      await tester.pumpAndSettle();
      expect(reader.armed, isFalse);
      expect(find.text('正在等待 NFC 卡片'), findsNothing);
      reader.closeFails = false;
      await tester.tap(find.text('重新读取'));
      await tester.waitUntil(() => reader.armed, '释放后重试');
      expect(reader.current, isNot(first));
      expect(fixture.app.nfcReleaseFailed, isFalse);
      expect(reader.tap(), isTrue);
      await tester.waitForSuccess(controller, '重新贴卡成功');
      await tester.pumpAndSettle();
      expect(fixture.app.pendingCardSave, isNotNull);
      expect(reader.armed, isFalse);
      await _unmount(tester);
    });

    for (final interrupt in ['切页', '后台']) {
      testWidgets('重新读取等待旧连接关闭时$interrupt，返回后不自动寻卡', (tester) async {
        final reader = _ForegroundReader()..closeFails = true;
        final fixture = await startForegroundRead(tester, reader);
        expect(reader.tap(issue: connectionIssue), isTrue);
        await tester.pumpAndSettle();
        expect(fixture.app.nfcReleaseFailed, isTrue);
        final failed = reader.current;
        reader.closeFails = false;
        final closing = reader.close = Completer<void>();
        await tester.tap(find.text('重新读取'));
        await tester.pump();
        expect(reader.closeRequests, [failed, failed]);
        if (interrupt == '切页') {
          await _navigate(tester, 'trips');
          await _navigate(tester, 'home');
        } else {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
        closing.complete();
        await tester.pump();
        expect(fixture.app.nfcReleaseFailed, isFalse);
        expect(reader.armed, isFalse);
        await tester.pumpAndSettle();
        await tester.tap(find.text('重新读取'));
        await tester.pump();
        expect(reader.silentWaits, [false, false]);
        expect(reader.tap(), isTrue);
        await _settleIo(tester);
        expect(fixture.app.pendingCardSave?.balanceFen, 10000);
        await _unmount(tester);
      });
    }

    for (final restored in [false, true]) {
      testWidgets('前台等卡被拒绝时标明失败，仍可按原读数保存旧卡 恢复现场=$restored', (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final memory = _RecoveryMemory();
        final states = _adapterStates();
        var reader = _ForegroundReader();
        var app = (await _showGallery(
          tester,
          reader: reader,
          memoryPlatform: memory,
          nfcAdapterStates: states.stream,
        )).app;
        await tester.tapAndPump(find.text('开始读取'));
        expect(reader.tap(), isTrue);
        await _settleIo(tester);
        final previous = app.pendingCardSave!;
        if (restored) {
          expect(
            await tester.runAsync(() => app.handleMemoryPressure(true)),
            isTrue,
          );
          await _unmount(tester);
          reader = _ForegroundReader();
          app = (await _showGallery(
            tester,
            reader: reader,
            memoryPlatform: memory,
            database: app.cardRepository.db,
            nfcAdapterStates: states.stream,
          )).app;
          expect(app.recoveredCapture?.canSave, isTrue);
        }
        states.add(NfcAdapterState.enabled);
        await tester.tapAndPump(find.text('再次读取'));
        expect(reader.armed, isTrue);
        if (restored) {
          final waiting = reader.waiting!;
          reader.waiting = null;
          waiting.completeError(PlatformException(code: 'NFC_DISABLED'));
        } else {
          states.add(NfcAdapterState.disabled);
        }
        await tester.pumpAndSettle();
        expect(find.textContaining('请先打开系统 NFC'), findsOneWidget);
        expect(find.text('读取失败，保留上次结果'), findsOneWidget);
        expect(find.textContaining('读取完成'), findsNothing);
        states.add(NfcAdapterState.enabled);
        await tester.pumpAndSettle();
        expect(reader.armed, isFalse);
        expect(find.text('重新读取'), findsOneWidget);
        await tester.tapAndLoad(find.text(restored ? '保存卡片' : '保存到卡包'));
        if (restored) {
          await tester.tapAndLoad(find.widgetWithText(FilledButton, '确认'));
        }
        final saved = (await tester.savedCards(app.cardRepository))!.single;
        expect(saved.cardFingerprint, previous.fingerprint);
        expect(saved.balanceFen, 10000);
        expect(saved.lastReadAt, previous.readAt!.millisecondsSinceEpoch);
        await _unmount(tester);
      });
    }

    testWidgets('等卡断电后在关闭回执前重新开启 NFC，迟到错误不遮住读取入口', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final states = _adapterStates();
      final reader = _ForegroundReader();
      final fixture = await _showGallery(
        tester,
        reader: reader,
        nfcAdapterStates: states.stream,
      );
      states.add(NfcAdapterState.enabled);
      await tester.tap(find.text('开始读取'));
      await tester.waitUntil(() => reader.armed, '首次等卡');
      final first = reader.current!;
      final close = reader.close = Completer<void>();
      final waiting = reader.waiting!;
      reader.waiting = null;
      waiting.completeError(
        PlatformException(code: 'NFC_DISABLED', details: {'sessionId': first}),
      );
      await tester.pump();
      expect(fixture.app.scan.releasing, isTrue);
      states.add(NfcAdapterState.disabled);
      await tester.pump();
      states.add(NfcAdapterState.enabled);
      await tester.pump();
      close.complete();
      await tester.pumpAndSettle();
      expect(fixture.app.nfcUnavailableMessage, isNull);
      expect(reader.armed, isFalse);
      await tester.tap(find.text('开始读取'));
      await tester.waitUntil(() => reader.armed, '重新开启后可等卡');
      expect(reader.current, isNot(first));
      expect(reader.tap(), isTrue);
      await tester.waitUntil(() => fixture.app.hasCompletedRead, '逐应用读取成功');
      expect(reader.commands, isNotEmpty);
      await _unmount(tester);
    });

    testWidgets('新一次等卡关闭失败，仍能直接保存上次读完的卡片', (tester) async {
      final reader = _ForegroundReader();
      final fixture = await startForegroundRead(tester, reader);
      final app = fixture.app;
      expect(reader.tap(), isTrue);
      await tester.waitForSuccess(tester.gallery, '首次读卡成功');
      await tester.pumpAndSettle();
      final pending = app.pendingCardSave!;
      await tester.tap(find.text('再次读取'));
      await tester.waitUntil(() => reader.armed, '再次等卡');
      reader.closeFails = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.waitUntil(() => app.nfcReleaseFailed, '后台关闭失败');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(app.pendingCardSave, same(pending));
      expect(find.text('重新读取'), findsOneWidget);
      expect(find.text('保存到卡包'), findsOneWidget);
      await tester.tapAndLoad(find.text('保存到卡包'));
      final saved = (await tester.savedCards(fixture.repository))!.single;
      expect(saved.cardFingerprint, pending.fingerprint);
      expect(saved.lastReadAt, pending.readAt!.millisecondsSinceEpoch);
      expect(saved.balanceFen, 10000);
      expect(app.nfcReleaseFailed, isTrue);
      expect(reader.armed, isFalse);
      expect(find.text('保存到卡包'), findsNothing);
      reader.closeFails = false;
      await _unmount(tester);
    });

    testWidgets('等卡关闭失败后重试，未贴新卡就切页仍能保存上一张卡', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final reader = _ForegroundReader();
      final fixture = await _showGallery(tester, reader: reader);
      final controller = tester.gallery;
      await tester.tap(find.text('开始读取'));
      await tester.waitUntil(() => reader.armed, '首次等卡');
      expect(reader.tap(), isTrue);
      await tester.waitForSuccess(controller, '首次读卡成功');
      await tester.pumpAndSettle();
      final pending = fixture.app.pendingCardSave!;
      final frames = fixture.app.scan.frames;
      expect(frames, isNotEmpty);
      await tester.tap(find.text('再次读取'));
      await tester.waitUntil(() => reader.armed, '再次等卡');
      final interrupted = reader.current;
      reader.closeFails = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.waitUntil(() => fixture.app.nfcReleaseFailed, '后台关闭失败');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      reader.closeFails = false;
      await tester.tap(find.text('重新读取'));
      await tester.waitUntil(() => reader.armed, '重试等卡');
      expect(reader.closeRequests.last, interrupted);
      await _navigate(tester, 'trips');
      await _navigate(tester, 'home');
      expect(reader.armed, isFalse);
      expect(fixture.app.pendingCardSave, same(pending));
      expect(fixture.app.scan.frames, frames);
      expect(find.text('保存到卡包'), findsOneWidget);
      await _unmount(tester);
    });

    Future<void> retryAfterRelease(
      WidgetTester tester, {
      required bool afterSecondRead,
    }) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final states = _adapterStates();
      final response = Completer<void>();
      final reader = _ForegroundReader()..block = response;
      final fixture = await _showGallery(
        tester,
        reader: reader,
        nfcAdapterStates: states.stream,
      );
      await tester.tap(find.text('开始读取'));
      await tester.waitUntil(() => reader.armed, '首次等卡');
      final first = reader.current;
      expect(reader.tap(), isTrue);
      await tester.waitUntil(() => reader.commands.isNotEmpty, '首次逐应用探测');
      states.add(NfcAdapterState.disabled);
      await tester.pumpAndSettle();
      expect(reader.closes, 1);
      states.add(NfcAdapterState.enabled);
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始读取'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(reader.armed, isTrue);
      reader.block = null;
      if (!afterSecondRead) {
        response.complete();
        await tester.pump();
      }
      expect(reader.current, isNot(first));
      expect(reader.closes, 1);
      expect(fixture.app.pendingCardSave, isNull);
      expect(reader.tap(), isTrue);
      await tester.waitUntil(
        () => fixture.app.pendingCardSave != null,
        '新会话读卡成功',
      );
      final capture = fixture.app.pendingCardSave;
      if (afterSecondRead) {
        response.complete();
        await tester.pumpAndSettle();
      }
      expect(fixture.app.pendingCardSave, same(capture));
      expect(reader.closeRequests, [first, reader.current]);
      expect(reader.closes, 2);
      expect(reader.armed, isFalse);
      await _unmount(tester);
    }

    testWidgets(
      '旧连接已释放但回包迟到时，前台重试仍能等卡和读卡',
      (tester) => retryAfterRelease(tester, afterSecondRead: false),
    );
    testWidgets(
      '前台新卡读取完成后旧回包才到，不重复释放旧会话',
      (tester) => retryAfterRelease(tester, afterSecondRead: true),
    );

    for (final action in ['切页', '锁屏', '扫码']) {
      testWidgets('逐应用重读时$action中断，返回首页仅保留上次摘要并可重新读取', (tester) async {
        final reader = _ForegroundReader();
        final app = (await startForegroundRead(tester, reader)).app;
        final c = tester.gallery;
        expect(reader.tap(), isTrue);
        await tester.waitForSuccess(c, '首次读卡成功');
        await tester.pumpAndSettle();
        final previous = c.current;
        expect(app.pendingCardSave?.balanceFen, 10000);
        expect(c.trips, isNotEmpty);

        await tester.tapAndPump(find.text('再次读取'));
        reader.commands.clear();
        final blocked = reader.block = Completer<void>();
        expect(reader.tap(), isTrue);
        await tester.waitUntil(() => reader.commands.isNotEmpty, '重读逐应用探测');
        if (action == '切页') {
          await _navigate(tester, 'trips');
          await _navigate(tester, 'home');
        } else if (action == '扫码') {
          await tester.tapAndSettle(find.byTooltip('扫码'));
          expect(c.page, GalleryPage.qr);
          await tester.popAndSettle();
        } else {
          await lockAndResume(tester);
        }
        blocked.complete();
        await tester.pumpAndSettle();
        expect(reader.closes, 2);
        expect(c.hasRead, isTrue, reason: '首页应保留旧卡摘要');
        expect(find.text('读取失败，保留上次结果'), findsOneWidget);
        expect(c.current.id, previous.id);
        expect(c.current.rawBalance, previous.rawBalance);
        expect(app.pendingCardSave, isNull);
        expect(find.text('保存到卡包'), findsNothing);
        expect(c.trips, isEmpty);
        await _navigate(tester, 'expert');
        expect(find.text('暂无本次读取结果'), findsOneWidget);
        await _navigate(tester, 'home');
        await tester.tapAndPump(find.text('重新读取'));
        expect(reader.tap(), isTrue);
        await _settleIo(tester);
        expect(app.pendingCardSave?.balanceFen, 10000);
        expect(c.trips, isNotEmpty);
        await _unmount(tester);
      });
    }

    testWidgets('前台重读中关闭 NFC 仅保留上次摘要，重新开启后可以再读', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final states = _adapterStates();
      final reader = _ForegroundReader();
      final fixture = await _showGallery(
        tester,
        reader: reader,
        nfcAdapterStates: states.stream,
      );
      final controller = tester.gallery;
      Future<void> tapCard(String button) async {
        await tester.tap(find.text(button));
        await tester.waitUntil(() => reader.armed, '手动等卡');
        expect(reader.tap(), isTrue);
        await tester.pump();
      }

      await tapCard('开始读取');
      await tester.waitForSuccess(controller, '首次读取成功');
      await tester.pumpAndSettle();
      final first = controller.current;
      expect(fixture.app.pendingCardSave, isNotNull);
      reader.commands.clear();
      reader.block = Completer<void>();
      await tapCard('再次读取');
      await tester.waitUntil(() => reader.commands.isNotEmpty, '逐应用探测');
      states.add(NfcAdapterState.disabled);
      await tester.pump();
      reader.block!.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('请先打开系统 NFC'), findsOneWidget);
      states.add(NfcAdapterState.enabled);
      await tester.pumpAndSettle();
      expect(find.text('读取失败，保留上次结果'), findsOneWidget);
      expect(controller.current.id, first.id);
      expect(fixture.app.pendingCardSave, isNull);
      expect(find.text('保存卡片'), findsNothing);
      expect(controller.trips, isEmpty);
      expect(reader.armed, isFalse);
      await tester.tap(find.text('重新读取'));
      await tester.waitUntil(() => reader.armed, '重试时等卡');
      await _navigate(tester, 'trips');
      expect(reader.armed, isFalse);
      expect(controller.trips, isEmpty);
      await _navigate(tester, 'home');
      expect(find.text('读取失败，保留上次结果'), findsOneWidget);
      expect(controller.current.id, first.id);
      expect(fixture.app.pendingCardSave, isNull);
      await tapCard('重新读取');
      await tester.waitForSuccess(controller, '重试读取成功');
      expect(fixture.app.pendingCardSave, isNotNull);
      await _unmount(tester);
    });

    testWidgets('第二张卡核对档案时关闭 NFC，首页保存按钮只对应当前卡面', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final states = _adapterStates();
      final reader = _ForegroundReader();
      final gate = _BlockedArchiveRead(holdAll: true);
      final fixture = await _showGallery(
        tester,
        reader: reader,
        database: _interceptedArchive(gate),
        nfcAdapterStates: states.stream,
      );
      final app = fixture.app;
      final controller = tester.gallery;
      states.add(NfcAdapterState.enabled);
      await tester.tapAndPump(find.text('开始读取'));
      expect(reader.tap(), isTrue);
      await _settleIo(tester);
      final first = app.pendingCardSave!;
      expect(first.balanceFen, 10000);
      expect(find.text('3105 0600 1234 5678 900'), findsOneWidget);

      await tester.tapAndPump(find.text('再次读取'), advanceMs: 300);
      await tester.pump(const Duration(seconds: 1));
      reader.tuPublic = _Reader._tuPublic.toList()..[19] = 1;
      reader.balanceFen = 8000;
      reader.readAt = _readAt.add(const Duration(minutes: 1));
      gate.armed = true;
      final save = find.text('保存到卡包');
      try {
        expect(reader.tap(), isTrue);
        await tester.waitUntil(
          () => gate.entered.isCompleted && app.hasCompletedRead,
          '第二张卡已完成逐应用读取，正在核对档案',
        );
        expect(reader.closes, 2);
        expect(app.pendingCardSave?.cardNumber, isNot(first.cardNumber));
        expect(app.pendingCardSave?.balanceFen, 8000);
        states.add(NfcAdapterState.disabled);
        await tester.pump();
        expect(find.text('3105 0600 1234 5678 900'), findsNothing);
        expect(save, findsNothing);
      } finally {
        gate.release.complete();
      }
      await _settleIo(tester);
      final second = app.pendingCardSave!;
      expect(find.text('3105 0600 1234 5678 901'), findsOneWidget);
      expect(find.text('80.00'), findsOneWidget);
      expect(controller.current.pan, second.cardNumber);
      await tester.tapAndLoad(save);
      final saved = (await tester.savedCards(fixture.repository))!.single;
      expect(saved.cardNumber, second.cardNumber);
      expect(saved.cardFingerprint, second.fingerprint);
      expect(saved.balanceFen, 8000);
      expect(saved.lastReadAt, reader.readAt.millisecondsSinceEpoch);
      expect(reader.closes, 2);
      await _unmount(tester);
    });

    testWidgets('手动点按开始读取也使用全局自动保存，关闭后新卡仍能手动保存', (tester) async {
      final fixture = await _showGallery(tester);
      final app = fixture.app;
      await app.setAutoSaveEnabled(true);
      await _read(tester, '开始读取');
      expect(app.archive.readDecision, ArchiveSaveResult.created);
      expect(find.text('已自动保存'), findsOneWidget);
      expect(find.text('保存到卡包'), findsNothing);
      await app.setAutoSaveEnabled(false);
      fixture.native.tuPublic = _Reader._tuPublic.toList()..[19] = 1;
      fixture.native.readAt = _readAt.add(const Duration(seconds: 1));
      await _read(tester, '再次读取');
      expect(find.text('保存到卡包'), findsOneWidget);
      expect(app.pendingCardSave, isNotNull);
      expect(await tester.savedCards(app.cardRepository), hasLength(1));
      await _unmount(tester);
    });

    testWidgets('首页新卡自动保存失败后保留手动保存按钮，重试不需重新贴卡', (tester) async {
      final gate = _BlockedCardInsert();
      final fixture = await _showGallery(
        tester,
        database: _interceptedArchive(gate),
      );
      final app = fixture.app;
      await app.setAutoSaveEnabled(true);
      gate.armed = true;
      await tester.tap(find.text('开始读取'));
      await tester.waitUntil(
        () => gate.entered.isCompleted || app.archive.readDecision != null,
        '首页自动保存',
      );
      expect(gate.entered.isCompleted, isTrue);
      gate.release.completeError(StateError('failed insert'));
      await tester.waitUntil(
        () =>
            find.text('保存到卡包').evaluate().isNotEmpty ||
            find.text('识别到新卡').evaluate().isNotEmpty,
        '首页保留待保存项',
      );
      await tester.pumpAndSettle();
      expect(find.text('识别到新卡'), findsNothing);
      expect(find.text('卡片保存失败，请重试。'), findsOneWidget);
      expect(app.pendingCardSave, same(app.completedCardCapture));
      await tester.tap(find.text('保存到卡包'));
      await tester.waitUntil(
        () => app.archive.saveDisposition == CaptureSaveDisposition.saved,
        '重试成功',
      );
      expect(await tester.savedCards(app.cardRepository), hasLength(1));
      expect(fixture.native.discoveries, 1);
      await _unmount(tester);
    });

    testWidgets('自动保存开启或关闭时，旧卡行程都按已有记录策略更新或跳过', (tester) async {
      final fixture = await _showGallery(tester);
      final app = fixture.app;
      final repo = app.cardRepository;
      await app.setAutoSaveEnabled(true);
      await _read(tester, '开始读取');
      final saved = (await tester.savedCards(repo))!.single;
      await tester.runAsync(() => repo.renameCard(saved.id, '通勤卡'));
      for (final day in [2, 3, 4]) {
        await app.setAutoSaveEnabled(day == 2);
        if (day == 4) {
          await app.setArchiveConflictPolicy(ArchiveConflictPolicy.skip);
        }
        // Each additional trip debits ¥10, keeping prior post-trip balances stable.
        fixture.native.balanceFen -= 1000;
        fixture.native.transactions = [
          _Reader._transaction.toList()
            ..[1] = day
            ..[19] = day,
          ...fixture.native.transactions,
        ];
        fixture.native.readAt = _readAt.add(Duration(days: day - 1));
        await _read(tester, '再次读取');
        expect(
          app.archive.readDecision,
          day == 4 ? ArchiveSaveResult.skipped : ArchiveSaveResult.updated,
        );
        final card = (await tester.savedCards(repo))!.single;
        expect(card.id, saved.id);
        expect(card.customName, '通勤卡');
        expect(card.balanceFen, day == 2 ? 9000 : 8000);
        final history = (await tester.runAsync(
          () => ArchiveHistory(repo).load(card.id),
        ))!;
        final trips = history.records.where(
          (r) => r.kind == ArchiveRecordKind.transaction,
        );
        expect(
          trips.map((r) => r.time?.day),
          unorderedEquals(day == 2 ? [1, 2] : [1, 2, 3]),
        );
      }
      await _unmount(tester);
    });

    testWidgets('设备时钟回拨后重读相同内容，覆盖成功仍使用已有卡片，跳过不误报保存', (tester) async {
      final fixture = await _showGallery(tester);
      final app = fixture.app;
      final repo = app.cardRepository;
      final controller = tester.gallery;
      await app.setAutoSaveEnabled(true);
      await _read(tester, '开始读取');
      final saved = (await tester.savedCards(repo))!.single;
      await tester.runAsync(() => repo.renameCard(saved.id, '通勤卡'));
      fixture.native.readAt = _readAt.subtract(const Duration(minutes: 2));
      await app.setArchiveConflictPolicy(ArchiveConflictPolicy.overwrite);
      await _read(tester, '再次读取');
      await _settleIo(tester);
      expect(app.archive.readDecision, ArchiveSaveResult.updated);
      final history = (await tester.runAsync(
        () => ArchiveHistory(repo).load(saved.id),
      ))!;
      expect(history.batches, hasLength(1));
      expect(history.card!.lastReadAt, saved.lastReadAt);
      expect(controller.current.saved, isTrue);
      expect(controller.current.id, saved.id);
      expect(controller.current.name, '通勤卡');
      fixture.native.readAt = _readAt;
      await _read(tester, '再次读取');
      await _settleIo(tester);
      expect(app.archive.readDecision, ArchiveSaveResult.updated);
      expect(controller.current.saved, isTrue);
      expect(controller.current.id, saved.id);
      await app.setArchiveConflictPolicy(ArchiveConflictPolicy.skip);
      await _read(tester, '再次读取');
      await _settleIo(tester);
      expect(app.archive.readDecision, ArchiveSaveResult.skipped);
      expect(controller.current.saved, isFalse);
      await _unmount(tester);
    });

    for (final action in ['重读', '手动保存']) {
      testWidgets('$action确认时原卡已删除，保留待保存项并说明需要重新确认', (tester) async {
        final fixture = await _showGallery(tester);
        final app = fixture.app;
        await app.setArchiveConflictPolicy(ArchiveConflictPolicy.ask);
        if (action == '重读') {
          await _read(tester, '开始读取', saveNew: true);
          fixture.native.balanceFen = 8000;
          fixture.native.readAt = _readAt.add(const Duration(minutes: 1));
          await _read(tester, '再次读取');
        } else {
          fixture.native.balanceFen = 8000;
          await _read(tester, '开始读取');
          await _saveEarlier(tester, app, app.pendingCardSave!);
          await tester.tapAndLoad(find.text('保存到卡包'));
        }
        final saved = (await tester.savedCards(fixture.repository))!.single;
        final pending = app.pendingCardSave!;
        await tester.openDeleteConfirmation();
        await tester.tapAndLoad(find.text('删除卡片'));
        await tester.tapAndLoad(find.text('更新'));
        expect(await tester.savedCards(fixture.repository), isEmpty);
        expect(app.pendingCardSave, same(pending));
        expect(find.text('原卡片已变化，请重新确认保存'), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        await tester.tapAndLoad(find.text('撤回'));
        expect(await tester.savedCards(fixture.repository), [saved]);
        await _navigate(tester, 'home');
        await tester.tapAndLoad(find.text('保存到卡包'));
        await tester.tapAndLoad(find.text('更新'));
        final updated = (await tester.savedCards(fixture.repository))!.single;
        expect(updated.id, saved.id);
        expect(updated.balanceFen, 8000);
        await _unmount(tester);
      });
    }

    for (final choice in ['跳过', '覆盖']) {
      testWidgets('恢复保存确认时原卡已删除，$choice 不应新建同卡或阻止撤回', (tester) async {
        final fixture = await _recoverOverExisting(tester);
        final app = fixture.app;
        final repo = app.cardRepository;
        final saved = (await tester.savedCards(repo))!.single;
        await tester.tapAndLoad(find.text('保存卡片'));
        expect(find.text('记录已存在'), findsOneWidget);
        final deletion = await tester.runAsync(
          () => repo.deleteCardWithUndo(saved.id),
        );
        await _settleIo(tester);
        await tester.tapAndLoad(find.text(choice));
        expect(await tester.savedCards(repo), isEmpty);
        expect(app.recoveredCapture!.canSave, isTrue);
        _expectLabels(['保存卡片', '原卡片已变化，请重新确认保存']);
        expect(
          await tester.runAsync(() => repo.undoCardDeletion(deletion!)),
          isTrue,
        );
        expect(await tester.savedCards(repo), [saved]);
        await _unmount(tester);
      });
    }

    testWidgets('恢复现场查卡包失败时保留待保存结果，重试仍按旧卡策略处理', (tester) async {
      final gate = _BlockedArchiveRead(fingerprintOnly: true);
      final app = (await _showGallery(
        tester,
        database: _interceptedArchive(gate),
      )).app;
      await _read(tester, '开始读取');
      final item = app.pendingCardSave!;
      await _saveEarlier(tester, app, item);
      app.archive.clearSession();
      app.recoveredCapture = _recoverableCapture(item);
      await app.setArchiveConflictPolicy(ArchiveConflictPolicy.skip);
      await _settleIo(tester);
      gate.armed = true;
      await tester.tap(find.text('保存卡片'));
      await tester.waitUntil(() => gate.entered.isCompleted, '核对同卡');
      gate.release.completeError(StateError('temporary lookup failure'));
      await _settleIo(tester);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('无法核对已有卡片，请重试。'), findsOneWidget);
      expect(app.recoveredCapture!.canSave, isTrue);
      await tester.tapAndLoad(find.text('保存卡片'));
      expect(find.text('已跳过'), findsOneWidget);
      expect(app.recoveredCapture!.canSave, isFalse);
      final saved = (await tester.savedCards(app.cardRepository))!.single;
      expect(saved.balanceFen, 123);
      await _unmount(tester);
    });

    testWidgets('自动保存匹配档案失败时不把卡片当作新卡', (tester) async {
      final gate = _BlockedArchiveRead(fingerprintOnly: true);
      final app = (await _showGallery(
        tester,
        database: _interceptedArchive(gate),
      )).app;
      await app.setAutoSaveEnabled(true);
      app.addListener(() {
        if (app.hasCompletedRead) gate.armed = true;
      });
      await tester.tap(find.widgetWithText(TextButton, '开始读取'));
      await tester.waitUntil(() => gate.entered.isCompleted, '查询同卡档案');
      gate.release.completeError(StateError('failed lookup'));
      await tester.waitUntil(
        () => app.archive.readDecision != null,
        '匹配失败后结束保存',
      );
      expect(app.archive.readDecision, ArchiveSaveResult.failed);
      expect(app.archive.autoSaveNotice, contains('自动保存失败'));
      expect(app.pendingCardSave, isNotNull);
      await tester.pump();
      expect(find.text('识别到新卡'), findsNothing);
      expect(await tester.savedCards(app.cardRepository), isEmpty);
      await _unmount(tester);
    });
  });

  for (final replace in [false, true]) {
    testWidgets('清除乘车码后离开页面，失败时${replace ? '保留新码且不误报' : '恢复原码并提示重试'}', (
      tester,
    ) async {
      final memory = _RecoveryMemory();
      final app = (await _showGallery(tester, memoryPlatform: memory)).app;
      final captured = DateTime.utc(2025);
      final bytes = sampleQr(generated: captured);
      expect(app.qr.restoreQrBytes(bytes, captured), isTrue);
      final c = tester.gallery;
      c.navigate(GalleryPage.qr);
      await tester.pumpAndSettle();
      final clear = find.text('清除解析结果');
      await tester.scrollGalleryTo(clear, 240);
      await tester.reveal(clear);
      memory
        ..checkpoint = jsonEncode({
          'qrBytes': bytes,
          'qrCapturedAt': captured.toIso8601String(),
        })
        ..delayRead = Completer<void>()
        ..failedReads = 1;
      await tester.tap(clear);
      await tester.pump();
      expect(app.qrRaw, isNull);
      c.back();
      await tester.pumpAndSettle();
      expect(clear, findsNothing);
      final expectedTime = replace ? DateTime.utc(2026) : captured;
      final expected = sampleQr(generated: expectedTime);
      if (replace) {
        expect(app.parseQrBytes(expected, capturedAt: expectedTime), isTrue);
      }
      memory.delayRead!.complete();
      await _settleIo(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(app.qrRaw, expected);
      expect(app.qr.capturedAt, expectedTime);
      expect(jsonDecode(memory.checkpoint!)['qrBytes'], expected);
      expect(
        find.text('清除乘车码失败，请重试。'),
        replace ? findsNothing : findsOneWidget,
      );
      await _unmount(tester);
    });
  }

  for (final action in ['保留原码', '换新码', '重扫同一码', '同一时刻重扫同一码']) {
    testWidgets('清除乘车码失败已排队后$action，仅保留仍有效的窗口提示', (tester) async {
      final memory = _RecoveryMemory();
      final app = (await _showGallery(tester, memoryPlatform: memory)).app;
      final captured = DateTime.utc(2025);
      final original = sampleQr(generated: captured);
      expect(app.qr.restoreQrBytes(original, captured), isTrue);
      tester.gallery.navigate(GalleryPage.qr);
      await tester.pumpAndSettle();
      final clear = find.text('清除解析结果');
      await tester.scrollGalleryTo(clear, 240);
      await tester.reveal(clear);
      final feedback = GalleryFeedbackHost.messengerOf(tester.element(clear));
      feedback('已保存卡片', actionLabel: '重命名', onAction: () {});
      await tester.pumpFromStart(300);
      memory
        ..checkpoint = jsonEncode({
          'qrBytes': original,
          'qrCapturedAt': captured.toIso8601String(),
        })
        ..failedReads = 1;
      await tester.tap(clear);
      await tester.pump();
      await _settleIo(tester);
      expect(await app.qrCheckpointSaved, isFalse);
      expect(app.qrRaw, original);
      feedback('另一条提示');
      tester.gallery.back();
      await tester.pumpAndSettle();
      expect(clear, findsNothing);
      final replace = action != '保留原码';
      final time = replace && action != '同一时刻重扫同一码'
          ? captured.add(const Duration(seconds: 15))
          : captured;
      final expected = action == '换新码' ? sampleQr(generated: time) : original;
      if (replace) {
        expect(app.parseQrBytes(expected, capturedAt: time), isTrue);
        await _settleIo(tester);
        expect(await app.qrCheckpointSaved, isTrue);
      }
      await tester.pumpAndSettle();
      expect(find.text('已保存卡片'), findsOneWidget);
      expect(find.text('重命名'), findsOneWidget);
      await _dismissFeedback(tester);
      expect(
        find.text('清除乘车码失败，请重试。'),
        replace ? findsNothing : findsOneWidget,
      );
      if (!replace) await _dismissFeedback(tester);
      expect(find.text('另一条提示'), findsOneWidget);
      expect(app.qrRaw, expected);
      expect(app.qr.capturedAt, time);
      final checkpoint = jsonDecode(memory.checkpoint!);
      expect(checkpoint['qrBytes'], expected);
      expect(checkpoint['qrCapturedAt'], time.toIso8601String());
      await _unmount(tester);
    });
  }

  testWidgets('恢复现场后获取时的判断与当前过期状态分别显示', (tester) async {
    final fixture = await _showGallery(tester);
    final generated = DateTime(2020, 1, 3, 8, 10);
    final captured = generated.add(const Duration(seconds: 30));
    expect(
      fixture.app.qr.restoreQrBytes(
        sampleQr(generated: generated),
        captured.toUtc(),
      ),
      isTrue,
    );
    final c = tester.gallery;
    c.navigate(GalleryPage.qr);
    await tester.pumpAndSettle();
    expect(find.text('获取时有效'), findsOneWidget);
    expect(find.text('获取时间'), findsOneWidget);
    expect(find.text('2020-01-03 08:10:30'), findsOneWidget);
    expect(find.text('2020-01-03 08:10:00'), findsOneWidget);
    // This restored scan is long expired; the capture verdict is historical.
    expect(find.text('已超出生效窗口', skipOffstage: false), findsOneWidget);
    c.update(() {});
    await tester.pumpAndSettle();
    expect(find.text('获取时有效'), findsOneWidget);
  });

  testWidgets('未能解析的乘车码仍显示真实获取时间，未记录时不借用上一条', (tester) async {
    final app = (await _showGallery(tester)).app;
    tester.gallery.navigate(GalleryPage.qr);
    final captured = DateTime(2026, 12, 1, 15, 8, 21).toUtc();
    expect(app.qr.restoreQrBytes([1, 2, 3], captured), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('原始数据（3 字节）'), findsOneWidget);
    expect(find.text('2026-12-01 15:08:21'), findsOneWidget);
    expect(app.qr.restoreQrBytes([4, 5], null), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('获取时间未记录'), findsOneWidget);
    expect(find.text('2026-12-01 15:08:21'), findsNothing);
    expect(app.qr.restoreQrBytes(sampleQr(), null), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('获取时间未记录'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('生成时间尚未到达的乘车码显示未生效', (tester) async {
    final fixture = await _showGallery(tester);
    final later = DateTime.now().add(const Duration(hours: 1));
    expect(fixture.app.parseQrBytes(sampleQr(generated: later)), isTrue);
    tester.gallery.navigate(GalleryPage.qr);
    await tester.pumpAndSettle();
    expect(find.text('获取时尚未生效'), findsOneWidget);
    expect(find.text('获取时有效'), findsNothing);
  });
  testWidgets('未入包卡片恢复时显示现场已确认的发卡地与卡种', (tester) async {
    _size(tester);
    const identity = CardArchiveIdentity(
      cardType: CardTypes.shanghaiTransitUnion,
      officialName: '上海交通卡',
      cityName: '上海',
    );
    final memory = _RecoveryMemory()
      ..checkpoint = RecoveryState(
        savedAt: DateTime.now(),
        tab: 0,
        capture: RecoveryCapture(
          readAt: DateTime.now(),
          summary: const {
            'cardType': CardTypes.shanghaiTransitUnion,
            'cardName': '上海交通卡',
          },
          frames: const [],
          canSave: true,
          pending: const PendingCardSave(
            pendingSaveId: 'attempt-123',
            fingerprint: 'test-shanghai',
            identity: identity,
          ),
        ),
      ).encode();
    final fixture = _Fixture(memoryPlatform: memory);
    final app = fixture.app;
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    final preferences = _memoryPreferences();
    await tester.pumpWidget(GalleryApp(liveApp: app, preferences: preferences));
    await _settleIo(tester);
    final recoveredIdentity = app.recoveredCapture!.pending!.identity;
    expect(recoveredIdentity.cityName, '上海');
    expect(recoveredIdentity.cardType, CardTypes.shanghaiTransitUnion);
    final card = tester.gallery.current;
    expect(card.city, '上海');
    expect(card.type, '上海交通卡（交通联合版）');
    await _unmount(tester);
  });

  String previousCardCheckpoint({int tab = 0, String? route}) => RecoveryState(
    savedAt: DateTime.now(),
    tab: tab,
    route: route,
    qrBytes: const [1, 2, 3],
    capture: RecoveryCapture(
      readAt: DateTime.now(),
      summary: const {'cardName': '旧卡'},
      frames: const [],
      canSave: true,
      pending: const PendingCardSave(
        pendingSaveId: 'previous',
        fingerprint: 'test-previous',
        identity: CardArchiveIdentity(
          cardType: CardTypes.chinaTunion,
          officialName: '旧卡',
        ),
      ),
    ),
  ).encode();

  testWidgets('冷启动点开始读取保留首页等卡，取消后仍有待保存卡片和乘车码', (tester) async {
    _size(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final memory = _RecoveryMemory()
      ..delayRead = Completer<void>()
      ..checkpoint = previousCardCheckpoint(tab: 2, route: '/settings');
    final reader = _ForegroundReader();
    final app = _Fixture(memoryPlatform: memory, reader: reader).app;
    // Keep platform initializers on the real event loop. Recovery remains
    // blocked while the production entry point mounts and accepts the tap.
    await tester.runAsync(() async {
      unawaited(app.init());
      await app.settings.initialize();
    });
    await tester.mountAndSettle(appWithoutUpdates(app));
    expect(app.recoveryReady, isFalse);
    await tester.tap(find.text('开始读取'));
    await tester.pump();
    expect(reader.armed, isFalse);
    memory.delayRead!.complete();
    await tester.waitUntil(() => app.recoveryReady, '启动恢复完成');
    final c = tester.gallery;
    expect(c.page, GalleryPage.home);
    expect(reader.armed, isTrue);
    c.cancelRead();
    await tester.pumpAndSettle();
    expect(reader.armed, isFalse);
    expect(app.recoveredCapture?.pending?.pendingSaveId, 'previous');
    expect(app.qrRaw, [1, 2, 3]);
    expect(find.text('保存卡片'), findsOneWidget);
    await _unmount(tester);
  });

  for (final action in ['发起等卡', '保持等卡', '接收新卡']) {
    testWidgets('冷启动旧卡面仍在加载时可以$action', (tester) async {
      _size(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final reader = _ForegroundReader();
      final repo = _HeldSavedRead(testDatabase());
      final app = _ObservedDetailApp(repo, channel: reader);
      addTearDown(app.dispose);
      await tester.runAsync(app.init);
      final state = RecoveryState.decode(previousCardCheckpoint());
      app.recoveredCapture = state.capture;
      app.qr.restoreQrBytes(state.qrBytes!, state.qrCapturedAt);
      final previous = state.capture!.pending!;
      final saved = await tester.runAsync(() async {
        await repo.saveIdentity(
          fingerprint: previous.fingerprint,
          identity: previous.identity,
          readAt: DateTime.now().subtract(const Duration(days: 1)),
        );
        return repo.cardByFingerprint(previous.fingerprint);
      });
      final gate = Completer<void>();
      final store = _MemoryFaceStore()..readGate = gate;
      store.values[saved!.id] = GalleryFaceSnapshot(
        image: File('assets/icon/app_icon.png').readAsBytesSync(),
        width: 512,
        height: 512,
        detail: const GalleryFaceCrop(),
        list: const GalleryFaceCrop(),
      );
      final preferences = GalleryPreferences(faceStore: store);
      addTearDown(preferences.dispose);
      await tester.pumpWidget(
        GalleryApp(liveApp: app, preferences: preferences),
      );
      await tester.waitUntil(
        () => repo.inserted.isCompleted,
        '旧现场对应的档案已查到，等待交给首页',
      );
      await tester.pumpAndSettle();
      final adapter = _liveAdapter(tester);
      final controller = adapter.controller;
      final restored = controller.current;
      Future<void> startWaiting() async {
        await tester.tap(find.text('再次读取'));
        await tester.pump();
        expect(reader.armed, isTrue);
        expect(controller.readState, GalleryReadState.reading);
      }

      if (action != '发起等卡') await startWaiting();
      // The wallet can warm up the same image. Wait for the Home projection
      // to receive the matching row as well, before testing the next tap.
      repo.release.complete();
      await tester.waitUntil(
        () =>
            store.reads.contains(saved.id) &&
            ((adapter.notifier as dynamic).savedCards as List).isNotEmpty,
        '已开始读取旧现场卡面',
      );
      // Check before the one-second artwork fallback can hide a lost tap.
      if (action == '发起等卡') {
        expect(controller.current, same(restored));
        await startWaiting();
        controller.cancelRead();
        await tester.pump();
        expect(reader.armed, isFalse);
        expect(controller.readState, GalleryReadState.success);
        expect(app.recoveredCapture?.pending?.pendingSaveId, 'previous');
        expect(app.qrRaw, [1, 2, 3]);
      } else {
        if (action == '保持等卡') {
          await app.setHapticEnabled(!app.hapticEnabled);
          await tester.pump();
          expect(reader.closeRequests, isEmpty);
        }
        expect(reader.tap(), isTrue);
        await tester.pump();
        expect(reader.commands, isNotEmpty);
        expect(app.recoveredCapture, isNull);
        await tester.waitUntil(
          () =>
              app.hasCompletedRead &&
              controller.readState == GalleryReadState.success,
          '旧卡面返回前已展示新卡',
        );
      }
      gate.complete();
      await _settleIo(tester);
      if (action == '发起等卡') {
        expect(find.text('保存卡片'), findsOneWidget);
        expect(controller.current.image, store.values[saved.id]!.image);
      } else {
        expect(reader.silentWaits, [false]);
        expect(app.pendingCardSave?.balanceFen, 10000);
        expect(controller.current.rawBalance, contains('100.00'));
        expect(controller.current.image, isNull);
      }
      await _unmount(tester);
    });
  }

  test('冷启动手动读取新卡后保留新卡和待保存操作', () async {
    final memory = _RecoveryMemory()
      ..delayRead = Completer<void>()
      ..checkpoint = RecoveryState(
        savedAt: DateTime.now(),
        tab: 2,
        route: '/settings',
        qrBytes: const [1, 2, 3],
        capture: RecoveryCapture(
          readAt: DateTime.now(),
          summary: const {'cardName': '旧卡'},
          frames: const [],
        ),
      ).encode();
    final app = _Fixture(memoryPlatform: memory).app;
    addTearDown(app.dispose);
    final init = app.init();
    await app.scanOnceForGallery();
    final read = app.pendingCardSave!;
    expect(read.balanceFen, 10000);
    memory.delayRead!.complete();
    await init;
    expect(app.recoveredCapture, isNull);
    expect(app.pendingRecoveryNavigation, isFalse);
    expect(app.qrRaw, [1, 2, 3]);
    expect(await app.handleMemoryPressure(true), isTrue);
    final state = RecoveryState.decode(memory.checkpoint!);
    expect(state.capture!.pending!.pendingSaveId, read.pendingSaveId);
    expect(state.capture!.canSave, isTrue);
    expect(state.route, isNull);
  });

  for (final received in [0, 1]) {
    testWidgets('逐应用探测取消后再回收，重启提示中断并保留已收到的 $received 帧', (tester) async {
      _size(tester);
      final memory = _RecoveryMemory();
      final tag = _Reader(_CardKind.tu);
      late final Completer<void> started;
      late final Completer<void> release;
      var sent = 0;
      final reader = _Reader(
        _CardKind.tu,
        replayApdu: (frame) async {
          if (sent++ == received) {
            started.complete();
            await release.future;
          }
          return tag.transceive(frame);
        },
      );
      final app = _Fixture(reader: reader, memoryPlatform: memory).app;
      addTearDown(app.dispose);
      await tester.runAsync(() async {
        started = Completer<void>();
        release = Completer<void>();
        await app.init();
        final scan = app.scanOnceForGallery();
        try {
          await started.future.timeout(const Duration(seconds: 3));
          await app.stop();
        } finally {
          release.complete();
          await scan;
        }
      });
      expect(app.hasCompletedRead, isFalse);
      expect(sent, received + 1);
      expect(
        await tester.runAsync(() => app.handleMemoryPressure(true)),
        isTrue,
      );
      final checkpoint = RecoveryState.decode(memory.checkpoint!).capture!;
      expect(checkpoint.frames, hasLength(received));
      expect(checkpoint.canSave, isFalse);
      expect(checkpoint.interrupted, isTrue);
      final restarted = _Fixture(
        database: app.cardRepository.db,
        memoryPlatform: memory,
      ).app;
      addTearDown(restarted.dispose);
      await tester.runAsync(restarted.init);
      await tester.mountAndSettle(GalleryApp(liveApp: restarted));
      expect(find.text('重新读取'), findsOneWidget);
      expect(find.textContaining('上次读取已中断'), findsOneWidget);
      expect(
        find.textContaining('原始证据已保留'),
        received == 0 ? findsNothing : findsOneWidget,
      );
      expect(find.textContaining('读取完成'), findsNothing);
      expect(find.text('保存卡片'), findsNothing);
      expect(await tester.savedCards(restarted.cardRepository), isEmpty);
      await _unmount(tester);
    });
  }

  test('完成读取后停止监听不把待保存现场标为中断', () async {
    final memory = _RecoveryMemory();
    final app = _Fixture(memoryPlatform: memory).app;
    addTearDown(app.dispose);
    await app.init();
    await app.scanOnceForGallery();
    expect(app.hasCompletedRead, isTrue);
    await app.stop();
    expect(await app.handleMemoryPressure(true), isTrue);
    final capture = RecoveryState.decode(memory.checkpoint!).capture!;
    expect(capture.interrupted, isFalse);
    expect(capture.canSave, isTrue);
  });

  test('ISO-DEP 首次档案匹配准备与逐应用 APDU 同时进行', () async {
    final gate = _BlockedArchiveRead();
    final db = AppDatabase(NativeDatabase.memory().interceptWith(gate));
    addTearDown(db.close);
    final apdu = Completer<void>();
    final releaseRadio = Completer<void>();
    final tag = _Reader(_CardKind.tu);
    final reader = _Reader(
      _CardKind.tu,
      replayApdu: (frame) async {
        if (!apdu.isCompleted) {
          apdu.complete();
          await releaseRadio.future;
        }
        return tag.transceive(frame);
      },
    );
    final fixture = _Fixture(reader: reader, database: db);
    addTearDown(fixture.app.dispose);
    await fixture.app.init();
    await db.customSelect('SELECT 1').get();
    gate.armed = true;
    final scan = fixture.app.scanOnceForGallery();
    try {
      await Future.wait([apdu.future, gate.entered.future])
          .timeout(const Duration(seconds: 3));
    } finally {
      gate.release.complete();
      releaseRadio.complete();
      await scan;
    }
    expect(fixture.app.hasCompletedRead, isTrue);
  });

  for (final count in [301, 1000]) {
    testWidgets('已有 $count 张卡时首页和逐应用读卡只准备本次卡片的账单', (tester) async {
      _size(tester);
      final fixture = _Fixture();
      final repo = fixture.repository;
      final preferences = _memoryPreferences();
      addTearDown(fixture.app.dispose);
      final snapshot = CardSessionSnapshot(
        trips: [
          for (var i = 0; i < 10; i++)
            TransitTrip(
              time: DateTime.utc(2026, 1, 1, 8, i),
              amountFen: 100,
              overdraftLimitFen: 0,
              isConsume: true,
              typeName: '消费',
              sequence: i + 1,
              terminalId: '000001',
            ),
        ],
      ).encode();
      await tester.runAsync(() async {
        await fixture.app.init();
        await repo.importDocuments([
          for (var i = 0; i < count; i++)
            CardArchiveDocument(
              card: SavedCard(
                id: 'unrelated-$i',
                cardFingerprint: 'fixture-$i',
                cardType: CardTypes.chinaTunion,
                identificationSource: 'unknown',
                createdAt: 1,
                updatedAt: 1,
                lastReadAt: 1,
                sessionDataJson: snapshot,
              ),
              batches: [
                CardReadBatch(
                  id: 'batch-$i',
                  cardId: 'unrelated-$i',
                  cardFingerprint: 'fixture-$i',
                  readAt: 1,
                  parseVersion: 1,
                  payloadJson: snapshot,
                ),
              ],
              fieldObservationTimes: const {},
            ),
        ]);
      });
      await tester.pumpWidget(
        GalleryApp(
          liveApp: fixture.app,
          preferences: preferences,
          railLineCatalog: GalleryRailLineCatalog.empty(),
        ),
      );
      await _settleIo(tester);
      final controller = tester.gallery;
      expect(controller.liveLedgers, isEmpty);
      await _read(tester, '开始读取', saveNew: true);
      await _settleIo(tester);
      expect(controller.current.saved, isTrue);
      expect(controller.ledger(controller.current), isNotEmpty);
      expect(controller.liveLedgers.keys, [controller.current.id]);
      await tester.openLoadedWallet();
      expect(controller.savedCards, hasLength(count + 1));
      expect(controller.liveLedgers.keys, [controller.current.id]);
      controller.openCardId('unrelated-0');
      await _settleIo(tester);
      expect(controller.selectedCard.id, 'unrelated-0');
      expect(controller.ledger(controller.selectedCard), hasLength(10));
      expect(
        controller.liveLedgers.keys,
        unorderedEquals(['unrelated-0', controller.current.id]),
      );
      controller.back();
      await _settleIo(tester);
      expect(controller.liveLedgers.keys, [controller.current.id]);
      await _navigate(tester, 'home');
      await _settleIo(tester);
      expect(controller.liveLedgers.keys, [controller.current.id]);
      await _unmount(tester);
    });
  }

  testWidgets(
    'failed appearance write stays visible until that choice is retried',
    (tester) async {
      final store = _FailThemeWrite();
      final fixture = await _showGallery(tester, settingsStore: store);
      const navigation = FakeViewPadding(bottom: 48);
      tester.view.padding = navigation;
      tester.view.viewPadding = navigation;
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await tester.pumpAndSettle();
      final dark = find.text('深色');
      await _openSettingsControl(tester, dark);
      await tester.tapAndSettle(dark);
      expect(find.text('部分设置尚未保存到本机').hitTestable(), findsOneWidget);
      await fixture.app.settings.setHapticEnabled(false);
      await tester.pumpAndSettle();
      expect(find.text('部分设置尚未保存到本机').hitTestable(), findsOneWidget);
      final retry = find.widgetWithText(TextButton, '重试保存');
      expect(
        tester.getBottomLeft(retry).dy,
        lessThanOrEqualTo(
          (tester.view.physicalSize.height - navigation.bottom) /
              tester.view.devicePixelRatio,
        ),
      );
      store.fail = false;
      await tester.tapAndSettle(find.text('重试保存'));
      expect(store.values[SettingsKeys.themeMode], 'dark');
      expect(find.text('部分设置尚未保存到本机'), findsNothing);
    },
  );

  testWidgets(
    'live trip date follows midnight without reading the card again',
    (tester) async {
      var now = DateTime(2024, 5, 1, 23, 59, 30);
      await _showGallery(tester, now: () => now);
      await _read(tester, '开始读取');
      final c = tester.gallery;
      c.navigate(GalleryPage.trips);
      await tester.pumpAndSettle();
      _expectKey(const ValueKey('trip-date-今天'));
      now = DateTime(2024, 5, 2, 0, 0, 1);
      await tester.pump(const Duration(seconds: 31));
      _expectKey(const ValueKey('trip-date-昨天'));
      c.navigate(GalleryPage.home);
      await tester.pumpAndSettle();
      expect(find.text('昨天'), findsOneWidget);
      await _unmount(tester);
    },
  );

  testWidgets('重启后恢复外观模式、手动配色和底栏样式', (tester) async {
    final store = MemorySettingsStore();
    final database = testDatabase();
    Future<_Fixture> launch() =>
        _showGallery(tester, settingsStore: store, database: database);
    await launch();
    final monet = find.widgetWithText(SwitchListTile, '莫奈取色');
    await _openSettingsControl(tester, monet);
    await tester.tapAndSettle(monet);
    for (final label in ['深色', '藤紫', '下沉']) {
      final choice = find.text(label);
      await tester.reveal(choice);
      await tester.tapAndSettle(choice);
    }
    await _unmount(tester);
    await launch();
    final restored = tester.gallery;
    expect(
      (restored.themeMode, restored.palette, restored.docked, restored.monet),
      (ThemeMode.dark, 'violet', true, false),
    );
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );
    await _unmount(tester);
  });

  testWidgets('live settings use and persist wallpaper Monet before reading', (
    tester,
  ) async {
    mockGalleryWallpaper(tester, () => const Color(0xff76527d));
    final store = MemorySettingsStore();
    final fixture = await _showGallery(tester, settingsStore: store);
    final app = fixture.app;
    expect(fixture.native.discoveries, 0);
    expect(app.monetEnabled, isTrue);
    final control = find.widgetWithText(SwitchListTile, '莫奈取色');
    await _openSettingsControl(tester, control);
    GalleryTokens tokens() =>
        Theme.of(tester.element(control)).extension<GalleryTokens>()!;
    expect(tokens().dynamic, isTrue);

    await tester.tapAndSettle(control);
    expect(tokens().dynamic, isFalse);
    expect(app.monetEnabled, isFalse);
    expect(store.values[SettingsKeys.monetEnabled], 'false');

    await tester.tapAndSettle(control);
    expect(tokens().dynamic, isTrue);
    expect(app.monetEnabled, isTrue);
    expect(store.values[SettingsKeys.monetEnabled], 'true');
    await _unmount(tester);
  });

  for (final kind in _CardKind.values) {
    testWidgets(
      '2.x uses one ${kind.name} result across three pages and saves supported cards',
      (tester) async {
        final fixture = await _showGallery(tester, kind: kind);
        final app = fixture.app;
        expect(fixture.native.discoveries, 0);
        _expectLabels(['模拟数据', '读取自 NFC'], findsNothing);
        expect(find.byTooltip('扫码'), findsOneWidget);

        await _read(tester, '开始读取', saveNew: true);
        expect(app.hasCompletedRead, isTrue, reason: '${app.error}');
        final balanceNumber = switch (kind) {
          _CardKind.tu || _CardKind.cu => '100.00',
          _CardKind.suica => '1,000',
          _CardKind.octopus => '50.00',
        };
        final balanceText = switch (kind) {
          _CardKind.tu || _CardKind.cu => '¥100.00',
          _CardKind.suica => 'JP￥1,000',
          _CardKind.octopus => r'HK$50.00',
        };
        expect(find.text(balanceNumber), findsWidgets);
        if (kind == _CardKind.tu) {
          expect(find.text('3105 0600 1234 5678 900'), findsOneWidget);
          expect(find.textContaining('最近读取'), findsNothing);
        }
        expect(app.pendingCardSave, isNull);
        final saved = (await tester.savedCards(app.cardRepository))!;
        expect(saved, hasLength(1));
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();

        await _navigate(tester, 'trips');
        expect(find.text(balanceText), findsWidgets);
        if (kind == _CardKind.octopus) {
          expect(find.text('暂无行程记录'), findsOneWidget);
        } else if (kind == _CardKind.tu || kind == _CardKind.cu) {
          // These bare debits carry no transport-mode evidence.
          _expectKey(const ValueKey('gallery-transaction'));
          expect(find.text('公交'), findsNothing);
        } else {
          expect(
            find
                    .byKey(const ValueKey('trip-endpoints'))
                    .evaluate()
                    .isNotEmpty ||
                find
                    .byKey(const ValueKey('trip-one-way'))
                    .evaluate()
                    .isNotEmpty,
            isTrue,
          );
        }
        if (kind == _CardKind.suica) {
          expect(find.textContaining('不会补造进出站时刻'), findsOneWidget);
        }

        await _navigate(tester, 'expert');
        final raw = find.text('APDU / Raw Data');
        await tester.ensureVisible(raw);
        await tester.tapAndSettle(raw);
        expect(find.textContaining('APDU 命令 / 响应'), findsOneWidget);
        expect(fixture.native.discoveries, 1);
        expect(find.byTooltip('导出卡片记录'), findsNothing);

        await tester.openLoadedWallet();
        expect(
          find.text(saved.firstOrNull?.displayName ?? '还没有保存的卡片'),
          findsOneWidget,
        );
        await _unmount(tester);
      },
    );
  }

  testWidgets(
    'home marks a partial Suzhou wallet and clears its warning for the next card',
    (tester) async {
      final reader = _SuzhouHomeReader();
      final fixture = await _showGallery(tester, reader: reader);
      await _read(tester, '开始读取');
      final wallet = fixture.app.applications.singleWhere(
        (a) => a.appId == 'suzhou_suxin',
      );
      expect(wallet.confirmed, isTrue);
      expect(wallet.balanceFen, isNull);
      expect(find.textContaining('部分读取'), findsOneWidget);
      expect(find.textContaining('读取完成'), findsNothing);
      expect(find.text('本次未读到交易记录'), findsOneWidget);
      expect(find.text('暂无行程记录'), findsNothing);

      reader.suzhou = false;
      reader.readAt = _readAt.add(const Duration(minutes: 1));
      await _read(tester, '再次读取');
      expect(find.textContaining('部分读取'), findsNothing);
      expect(find.textContaining('读取完成'), findsOneWidget);
      expect(find.text('本次未读到交易记录'), findsNothing);
      expect(find.text('100.00'), findsWidgets);
      await _unmount(tester);
    },
  );

  testWidgets(
    '2.x shows the current Suzhou card name on recovery and in the wallet',
    (tester) async {
      final app = (await _showGallery(tester)).app;
      await tester.runAsync(
        () => app.cardRepository.saveIdentity(
          fingerprint: 'local_card::12345',
          identity: const CardArchiveIdentity(
            cardType: 'local_card',
            officialName: '苏州·苏薪卡',
          ),
          readAt: _readAt,
        ),
      );
      app.recoveredCapture = RecoveryCapture(
        readAt: _readAt,
        summary: const {'cardType': 'local_card', 'cardName': '地方交通卡 · 苏州·苏薪卡'},
        frames: const [],
      );
      await tester.toggleAutoSave(app);
      expect(tester.gallery.current.name, '苏州市民卡');
      expect(app.recoveredCapture!.summary['cardName'], '地方交通卡 · 苏州·苏薪卡');
      await tester.openLoadedWallet();
      expect(find.text('苏州市民卡'), findsOneWidget);
      final saved = (await tester.savedCards(app.cardRepository))!.single;
      expect(saved.officialName, '苏州·苏薪卡');
      await _unmount(tester);
    },
  );

  test('上一笔保存超时时仍保留下一次已读完的现场', () async {
    final gate = _BlockedCardInsert();
    final db = AppDatabase(NativeDatabase.memory().interceptWith(gate));
    addTearDown(db.close);
    final memory = _RecoveryMemory();
    final fixture = _Fixture(database: db, memoryPlatform: memory);
    final app = fixture.app;
    addTearDown(app.dispose);
    await app.init();
    await app.scanOnceForGallery();
    final first = app.pendingCardSave!;
    gate.armed = true;
    final save = app.savePendingCard(first.pendingSaveId);
    await gate.entered.future;
    try {
      fixture.native.balanceFen = 8000;
      fixture.native.readAt = _readAt.add(const Duration(minutes: 2));
      await app.scanOnceForGallery();
      final second = app.pendingCardSave!;
      expect(second.pendingSaveId, isNot(first.pendingSaveId));
      expect(second.balanceFen, 8000);
      expect(app.hasCompletedRead, isTrue);
      expect(await app.handleMemoryPressure(true), isFalse);
      final captured = RecoveryState.decode(memory.checkpoint!).capture!;
      expect(captured.canSave, isTrue);
      expect(captured.pending!.pendingSaveId, second.pendingSaveId);
      expect(captured.pending!.balanceFen, 8000);
      expect(app.pendingCardSave!.pendingSaveId, second.pendingSaveId);
    } finally {
      gate.release.complete();
      await save;
    }
    await Future<void>.delayed(Duration.zero);
    final after = RecoveryState.decode(memory.checkpoint!).capture!;
    expect(after.pending!.pendingSaveId, app.pendingCardSave!.pendingSaveId);
    expect(after.pending!.balanceFen, 8000);
  });

  test('上一张卡保存中遇到 KILL 会立即中止下一次 NFC 发现', () async {
    final gate = _BlockedCardInsert();
    final db = AppDatabase(NativeDatabase.memory().interceptWith(gate));
    addTearDown(db.close);
    final fixture = _Fixture(database: db, memoryPlatform: _RecoveryMemory());
    final app = fixture.app;
    addTearDown(app.dispose);
    await app.init();
    await app.scanOnceForGallery();
    gate.armed = true;
    final save = app.savePendingCard(app.pendingCardSave!.pendingSaveId);
    await gate.entered.future;
    final discovery = fixture.native.response = Completer<NfcScanResult?>();
    final read = app.scanOnceForGallery();
    expect(app.scan.scanning, isTrue);
    final kill = app.handleMemoryPressure(true);
    try {
      expect(app.scan.scanning, isFalse);
    } finally {
      gate.release.complete();
      discovery.complete(null);
      await read;
      await save;
      await kill;
    }
  });

  for (final outcome in [
    '提交',
    '恢复提交',
    '回滚',
    '新现场',
    '核对期间接管',
    '另一笔读取',
    '指纹冲突',
  ]) {
    test('保存已开始写档案时退出，事务结束后核对原现场 $outcome', () async {
      final gate = _BlockedCardInsert();
      final db = AppDatabase(NativeDatabase.memory().interceptWith(gate));
      addTearDown(db.close);
      final memory = _RecoveryMemory();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final checkingAfterDisposal = Completer<void>();
      const channel = AndroidMemoryPlatform.channel;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'readRecovery':
            if (memory.delayRead != null) checkingAfterDisposal.complete();
            return memory.readRecovery();
          case 'writeRecovery':
            await memory.writeRecovery(call.arguments['content'] as String);
          case 'clearRecovery':
            await memory.clearRecovery();
          default:
            fail('unexpected memory call ${call.method}');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      // Every instance creates a separate bridge to the same Android file.
      AppDependencies launch() {
        final app =
            _Fixture(database: db, memoryPlatform: AndroidMemoryPlatform()).app;
        addTearDown(() {
          if (!app.disposed) app.dispose();
        });
        return app;
      }

      var app = launch();
      await app.init();
      String? other;
      if (outcome == '另一笔读取') {
        final alternate = _Reader(_CardKind.tu)
          ..tuPublic = (_Reader._tuPublic.toList()..[19] = 1)
          ..balanceFen = 8000;
        final separate = _RecoveryMemory();
        final second = _Fixture(
          database: db,
          reader: alternate,
          memoryPlatform: separate,
        ).app;
        try {
          await second.init();
          await second.scanOnceForGallery();
          expect(await second.handleMemoryPressure(true), isTrue);
          other = separate.checkpoint!;
        } finally {
          second.dispose();
        }
      }
      await app.scanOnceForGallery();
      final item = app.pendingCardSave!;
      expect(await app.handleMemoryPressure(true), isTrue);
      final recovered = outcome == '恢复提交';
      if (recovered) {
        app.dispose();
        app = launch();
        await app.init();
        expect(await app.handleMemoryPressure(true), isTrue);
      }
      final previous = memory.checkpoint!;
      gate.armed = true;
      final save = recovered
          ? app.saveRecoveredCapture()
          : app.savePendingCard(item.pendingSaveId);
      await gate.entered.future;
      app.dispose();
      Future<void> writeNextCheckpoint() async {
        final next = launch();
        await next.init();
        expect(next.parseQrBytes(sampleQr()), isTrue);
        expect(await next.handleMemoryPressure(true), isTrue);
      }

      if (outcome == '新现场') {
        await writeNextCheckpoint();
      } else if (outcome == '核对期间接管') {
        memory.delayRead = Completer<void>();
      } else if (outcome == '另一笔读取') {
        memory.checkpoint = other!;
      } else if (outcome == '指纹冲突') {
        final replacement = jsonDecode(previous);
        replacement['capture']['pending']['fingerprint'] = 'test-previous';
        memory.checkpoint = jsonEncode(replacement);
      }
      final consume = outcome == '提交' || recovered;
      var expected = consume ? null : memory.checkpoint;
      if (outcome == '回滚') {
        gate.release.completeError(StateError('archive insert failed'));
        expect(await save, ArchiveSaveResult.failed);
        expect(memory.checkpoint, previous);
      } else {
        gate.release.complete();
        expect(await save, ArchiveSaveResult.created);
      }
      if (outcome == '核对期间接管') {
        final delayed = memory.delayRead!;
        await checkingAfterDisposal.future.timeout(const Duration(seconds: 2));
        memory.delayRead = null;
        await writeNextCheckpoint();
        expected = memory.checkpoint;
        delayed.complete();
      }
      await Future<void>.delayed(Duration.zero);
      expect(memory.checkpoint == expected, isTrue);
      final restarted = launch();
      await restarted.init();
      if (consume) {
        expect(restarted.recoveredCapture, isNull);
      } else if (outcome == '回滚') {
        expect(restarted.recoveredCapture?.canSave, isTrue);
      } else if (outcome == '新现场' || outcome == '核对期间接管') {
        expect(restarted.qrRaw, sampleQr());
      } else if (outcome == '指纹冲突') {
        expect(restarted.recoveredCapture?.canSave, isFalse);
        expect(restarted.recoveredCapture?.pending, isNull);
        expect(restarted.recoveredCapture?.snapshotJson, item.sessionDataJson);
        expect(restarted.unreadRecoveryNotice, contains('重新贴卡'));
      } else {
        final replacement = RecoveryState.decode(other!).capture!;
        expect(replacement.pending!.fingerprint, isNot(item.fingerprint));
        expect(restarted.recoveredCapture?.toJson(), replacement.toJson());
        expect(restarted.recoveredCapture?.canSave, isTrue);
        expect(restarted.recoveredCapture?.pending?.balanceFen, 8000);
      }
    });
  }

  for (final recovered in [false, true]) {
    test('存档回滚后仍可从之前写好的现场重启保存 recovered=$recovered', () async {
      final gate = _BlockedCardInsert();
      final db = AppDatabase(NativeDatabase.memory().interceptWith(gate));
      addTearDown(db.close);
      final memory = _RecoveryMemory();
      Future<AppDependencies> launch() async {
        final app = _Fixture(database: db, memoryPlatform: memory).app;
        addTearDown(app.dispose);
        await app.init();
        return app;
      }

      var app = await launch();
      await app.scanOnceForGallery();
      final item = app.pendingCardSave!;
      expect(await app.handleMemoryPressure(true), isTrue);
      if (recovered) {
        app = await launch();
        expect(app.recoveredCapture?.canSave, isTrue);
        expect(await app.handleMemoryPressure(true), isTrue);
      }
      final checkpoint = memory.checkpoint!;
      gate.armed = true;
      final save = recovered
          ? app.saveRecoveredCapture()
          : app.savePendingCard(item.pendingSaveId);
      await gate.entered.future;
      gate.release.completeError(StateError('archive insert failed'));
      expect(await save, ArchiveSaveResult.failed);
      expect(await app.cardRepository.getAllCards(), isEmpty);
      expect(memory.checkpoint == checkpoint, isTrue);

      // No second memory warning is guaranteed before process death.
      final retry = await launch();
      expect(retry.recoveredCapture?.pending?.pendingSaveId, item.pendingSaveId);
      expect(await retry.handleMemoryPressure(true), isTrue);
      expect(await retry.saveRecoveredCapture(), ArchiveSaveResult.created);
      await Future<void>.delayed(Duration.zero);
      expect(memory.checkpoint, isNull);
      final saved = (await retry.cardRepository.getAllCards()).single;
      expect(saved.cardFingerprint, item.fingerprint);
      expect(saved.balanceFen, item.balanceFen);
    });
  }

  for (final (label, reader) in [
    ('交通联合', () => _Reader(_CardKind.tu)),
    ('城市一卡通', () => _Reader(_CardKind.cu)),
    ('上海双应用', () => _ShanghaiWalletReader()),
    ('深圳通双应用', () => _ShenzhenReader(withTu: true)),
    ('八达通全国版', () => _OctopusTunionReader()),
  ]) {
    test('$label 恢复时拒绝指向另一张卡的待保存项，保留原始证据与独立乘车码', () async {
      final db = testDatabase();
      addTearDown(db.close);
      final channel = reader();
      final app = _Fixture(
        database: db,
        reader: channel,
        kind: channel.kind,
      ).app;
      addTearDown(app.dispose);
      await app.init();
      await app.scanOnceForGallery();
      final item = app.pendingCardSave!;
      final repo = app.cardRepository;
      final frames = [for (final frame in app.scan.frames) frame.toJson()];
      expect(frames, isNotEmpty);
      final wire = jsonDecode(
        RecoveryState(
          savedAt: DateTime.now(),
          tab: 0,
          capture: RecoveryCapture(
            readAt: item.readAt!,
            summary: const {},
            frames: frames,
            pending: item,
            snapshotJson: item.sessionDataJson,
            canSave: true,
          ),
          qrBytes: sampleQr(),
        ).encode(),
      ) as Map;
      final original = RecoveryState.decode(jsonEncode(wire));
      expect(original.capture?.canSave, isTrue);
      final parts = item.fingerprint.split(':');
      expect(parts, hasLength(3));
      final pending = wire['capture']['pending'] as Map;
      final partial = jsonDecode(item.sessionDataJson!) as Map;
      if (parts.first == CardParserIds.cityUnion) {
        final public = (partial['rawEvidence'] as List).where(
          (row) => row['kind'] == 'cu_file' && row['sfi'] == '0x15',
        ).single;
        public.remove('issuerCode');
        public['parserId'] = CardParserIds.shanghaiTunion;
        partial['context']['systemId'] = CardParserIds.shanghaiTunion;
      } else {
        partial['recordProvenance'].remove('rawApplicationSerial');
      }
      wire['capture']['snapshotJson'] = jsonEncode(partial);
      expect(RecoveryState.decode(jsonEncode(wire)).capture?.canSave, isTrue);
      pending['fingerprint'] = '${parts[0]}:${parts[1]}:987654321';
      expect(RecoveryState.decode(jsonEncode(wire)).capture?.canSave, isFalse);
      wire['capture']['snapshotJson'] = item.sessionDataJson;
      app.archive.clearSession();
      for (final field in [2, 1]) {
        final different = [...parts];
        different[field] = parts[field].replaceRange(0, 1, '9');
        final other = different.join(':');
        expect(other, isNot(item.fingerprint));
        await repo.saveIdentity(
          fingerprint: other,
          identity: item.identity,
          balanceFen: 123,
          readAt: item.readAt!.subtract(const Duration(days: 1)),
        );
        final existing = await repo.getAllCards();
        pending['fingerprint'] = other;
        final restored = RecoveryState.decode(jsonEncode(wire));
        app.recoveredCapture = restored.capture;
        expect(
          await app.saveRecoveredCapture(
            conflictPolicy: ArchiveConflictPolicy.overwrite,
          ),
          ArchiveSaveResult.stale,
          reason: '不应更新指纹为 $other 的档案',
        );
        expect(restored.capture?.pending, isNull);
        expect(restored.capture?.canSave, isFalse);
        expect(restored.capture?.snapshotJson, item.sessionDataJson);
        expect(restored.capture?.frames, frames);
        expect(restored.qrBytes, sampleQr());
        expect(await repo.getAllCards(), existing);
      }
      app.recoveredCapture = original.capture;
      expect(await app.saveRecoveredCapture(), ArchiveSaveResult.created);
      expect(await repo.getAllCards(), hasLength(3));
    });
  }

  for (final (outcome, rollback, takeover) in [
    ('回滚时补存唯一副本', true, false),
    ('提交后不再待保存', false, false),
    ('回滚时已有新实例接管', true, true),
    ('提交时已有新实例接管', false, true),
  ]) {
    test('普通新卡首次保存遇到 KILL 后退出，$outcome', () async {
      final gate = _BlockedCardInsert();
      final db = AppDatabase(NativeDatabase.memory().interceptWith(gate));
      addTearDown(db.close);
      final memory = _RecoveryMemory();
      Future<AppDependencies> launch() async {
        final app = _Fixture(database: db, memoryPlatform: memory).app;
        addTearDown(() {
          if (!app.disposed) app.dispose();
        });
        await app.init();
        return app;
      }

      final app = await launch();
      await app.scanOnceForGallery();
      final item = app.pendingCardSave!;
      final frames = [for (final frame in app.scan.frames) frame.toJson()];
      expect(frames, isNotEmpty);
      expect(memory.checkpoint, isNull);
      gate.armed = true;
      final save = app.savePendingCard(item.pendingSaveId);
      await gate.entered.future;
      expect(app.pendingCardSave, isNull);
      final kill = app.handleMemoryPressure(true);
      app.dispose();
      String? replacement;
      try {
        if (takeover) {
          final next = await launch();
          expect(next.parseQrBytes(sampleQr()), isTrue);
          expect(await next.handleMemoryPressure(true), isTrue);
          replacement = memory.checkpoint!;
        }
      } finally {
        if (rollback) {
          gate.release.completeError(StateError('archive insert failed'));
        } else {
          gate.release.complete();
        }
      }
      expect(
        await save,
        rollback ? ArchiveSaveResult.failed : ArchiveSaveResult.created,
      );
      expect(await kill, isFalse);
      expect(app.pendingCardSave, isNull);
      if (takeover || !rollback) expect(memory.checkpoint, replacement);
      final reopened = await launch();
      final repo = reopened.cardRepository;
      expect(await repo.getAllCards(), rollback ? isEmpty : hasLength(1));
      if (takeover || !rollback) {
        expect(reopened.recoveredCapture, isNull);
        expect(reopened.qrRaw, takeover ? sampleQr() : isNull);
        return;
      }
      final capture = reopened.recoveredCapture;
      expect(capture?.canSave, isTrue);
      expect(capture!.pending?.pendingSaveId, item.pendingSaveId);
      expect(capture.snapshotJson, item.sessionDataJson);
      expect(capture.frames, frames);
      expect(await reopened.saveRecoveredCapture(), ArchiveSaveResult.created);
      final saved = (await repo.getAllCards()).single;
      expect(saved.cardFingerprint, item.fingerprint);
      expect(saved.balanceFen, item.balanceFen);
      expect(saved.lastReadAt, item.readAt!.millisecondsSinceEpoch);
    });
  }

  for (final failed in [true, false]) {
    test('普通保存过程中 KILL 保留最终保存状态 failed=$failed', () async {
      final gate = _BlockedCardInsert();
      final db = AppDatabase(NativeDatabase.memory().interceptWith(gate));
      addTearDown(db.close);
      final memory = _RecoveryMemory();
      final app = _Fixture(database: db, memoryPlatform: memory).app;
      addTearDown(app.dispose);
      await app.init();
      await app.scanOnceForGallery();
      final item = app.pendingCardSave!;
      gate.armed = true;
      final save = app.savePendingCard(item.pendingSaveId);
      await gate.entered.future;
      expect(app.pendingCardSave, isNull);
      final kill = app.handleMemoryPressure(true);
      if (failed) {
        gate.release.completeError(StateError('archive insert failed'));
      } else {
        gate.release.complete();
      }
      expect(
        await save,
        failed ? ArchiveSaveResult.failed : ArchiveSaveResult.created,
      );
      expect(await kill, isTrue);
      final restored = RecoveryState.decode(memory.checkpoint!).capture!;
      expect(restored.canSave, failed);
      expect(restored.saveDisposition?.name, failed ? isNull : 'saved');
      expect(restored.pending!.pendingSaveId, item.pendingSaveId);
      expect(
        await app.cardRepository.getAllCards(),
        failed ? isEmpty : hasLength(1),
      );
      if (failed) {
        app.archive.clearSession();
        app.recoveredCapture = restored;
        expect(await app.saveRecoveredCapture(), ArchiveSaveResult.created);
      }
    });
  }

  for (final outcome in ['created', 'skipped', 'failed', 'timeout']) {
    test('恢复保存期间的二次 KILL 等待最终结果 $outcome', () async {
      final gate = _BlockedArchiveRead();
      final db = AppDatabase(NativeDatabase.memory().interceptWith(gate));
      addTearDown(db.close);
      final memory = _RecoveryMemory();
      final app = _Fixture(database: db, memoryPlatform: memory).app;
      addTearDown(app.dispose);
      await app.init();
      await app.scanOnceForGallery();
      final item = app.pendingCardSave!;
      app.archive.clearSession();
      app.recoveredCapture = RecoveryCapture(
        readAt: item.readAt!,
        summary: const {},
        frames: const [],
        pending: item,
        snapshotJson: item.sessionDataJson,
        canSave: true,
      );
      if (outcome == 'skipped') {
        await app.cardRepository.saveIdentity(
          fingerprint: item.fingerprint,
          identity: item.identity,
          readAt: item.readAt!,
        );
      }
      gate.armed = true;
      final save = app.saveRecoveredCapture(
        conflictPolicy: ArchiveConflictPolicy.skip,
      );
      await gate.entered.future;
      final kill = app.handleMemoryPressure(true);
      if (outcome == 'timeout') {
        try {
          expect(await kill.timeout(const Duration(seconds: 3)), isFalse);
          expect(memory.checkpoint == null, isTrue);
        } finally {
          gate.release.complete();
          await save;
        }
        expect(memory.checkpoint, isNull);
        return;
      }
      if (outcome == 'failed') {
        gate.release.completeError(StateError('archive read failed'));
      } else {
        gate.release.complete();
      }
      expect((await save).name, outcome);
      expect(await kill, isTrue);
      expect(memory.checkpoint, isNotNull);
      final capture = RecoveryState.decode(memory.checkpoint!).capture!;
      expect(capture.pending!.pendingSaveId, item.pendingSaveId);
      expect(capture.canSave, outcome == 'failed');
      if (capture.canSave) {
        expect(await app.saveRecoveredCapture(), ArchiveSaveResult.created);
      }
    });
  }

  for (final policy in [
    ArchiveConflictPolicy.overwrite,
    ArchiveConflictPolicy.skip,
    ArchiveConflictPolicy.ask,
  ]) {
    testWidgets('恢复现场保存遵循名称与冲突设置 ${policy.name}', (tester) async {
      final app = (await _showGallery(tester)).app;
      await _read(tester, '开始读取');
      final item = app.pendingCardSave!;
      if (policy != ArchiveConflictPolicy.overwrite) {
        await _saveEarlier(tester, app, item);
      }
      final capture = _recoverableCapture(item);
      app.archive.clearSession();
      app.recoveredCapture = capture;
      await app.setArchiveConflictPolicy(policy);
      await _settleIo(tester);
      await tester.tapAndLoad(find.text('保存卡片'));
      if (policy == ArchiveConflictPolicy.ask) {
        expect(find.text('记录已存在'), findsOneWidget);
        await tester.popAndSettle();
        expect(app.recoveredCapture!.canSave, isTrue);
        await tester.tapAndLoad(find.text('保存卡片'));
        await tester.tapAndLoad(find.text('覆盖'));
      } else if (policy == ArchiveConflictPolicy.overwrite) {
        await tester.enterText(find.byType(TextField), '恢复后的通勤卡');
        await tester.tapAndLoad(find.widgetWithText(FilledButton, '确认'));
      }
      final saved = (await tester.savedCards(app.cardRepository))!.single;
      expect(
        saved.balanceFen,
        policy == ArchiveConflictPolicy.skip ? 123 : item.balanceFen,
      );
      if (policy == ArchiveConflictPolicy.overwrite) {
        expect(saved.customName, '恢复后的通勤卡');
      }
      expect(app.recoveredCapture!.canSave, isFalse);
      app.recoveredCapture = RecoveryCapture.fromJson(
        app.recoveredCapture!.toJson(),
      );
      // Changing the preference cannot relabel a manual save as automatic.
      await tester.toggleAutoSave(app);
      expect(
        find.text(policy == ArchiveConflictPolicy.skip ? '已跳过' : '已保存'),
        findsOneWidget,
      );
      expect(find.text('保存卡片'), findsNothing);
      expect(find.text('再次读取'), findsOneWidget);
      if (policy != ArchiveConflictPolicy.skip) {
        expect(tester.gallery.current.id, saved.id);
      }
      await _unmount(tester);
    });
  }

  for (final decision in ['saved', 'skipped', 'discarded', 'restored-old']) {
    testWidgets('恢复卡的当前流水和卡包详情按实际保存结果展示 $decision', (tester) async {
      final fixture = await _showGallery(tester);
      final app = fixture.app;
      final previous = _Reader._transaction.toList()..[9] = 0x02;
      fixture.native.transactions = [previous];
      await _read(tester, '开始读取', saveNew: true);
      await app.setArchiveConflictPolicy(ArchiveConflictPolicy.skip);
      final saved = (await tester.savedCards(app.cardRepository))!.single;
      final repo = app.cardRepository;
      await _settleIo(tester);
      final older = decision == 'restored-old'
          ? await tester.runAsync(repo.exportDocuments)
          : null;
      final overwrite = decision == 'saved' || older != null;
      final latest = previous.toList()
        ..[1] = 2
        ..setRange(7, 9, [0x13, 0x88])
        ..[19] = 2;
      fixture.native.transactions = [latest];
      fixture.native.readAt = _readAt.add(const Duration(minutes: 1));
      await _read(tester, '再次读取');
      final item = app.completedCardCapture!;
      app.archive.clearSession();
      app.recoveredCapture = _recoverableCapture(item);
      if (decision == 'discarded') {
        app.declineRecoveredCapture();
      } else {
        final result = await tester.runAsync(
          () => app.saveRecoveredCapture(
            conflictPolicy: overwrite
                ? ArchiveConflictPolicy.overwrite
                : ArchiveConflictPolicy.skip,
          ),
        );
        expect(
          result,
          overwrite ? ArchiveSaveResult.updated : ArchiveSaveResult.skipped,
        );
      }
      app.recoveredCapture = RecoveryCapture.fromJson(
        app.recoveredCapture!.toJson(),
      );
      await tester.toggleAutoSave(app);
      final controller = tester.gallery;
      List<String> credits(List<GalleryRecord> rows) => [
        for (final row in rows)
          if (row['kind'] == 'recharge')
            (row['amount'] as String).replaceAll(' ', ''),
      ];
      final completeLedger = ['+¥50.00', '+¥10.00'];
      if (overwrite) {
        await tester.waitUntil(
          () => controller.current.saved && controller.trips.length == 2,
          '恢复现场应收到本次覆盖保存后的两条流水',
        );
        expect(credits(controller.trips), completeLedger);
      }
      if (older != null) {
        await _settleIo(tester);
        await tester.runAsync(() => repo.deleteCardWithUndo(saved.id));
        await tester.waitUntil(() => !controller.current.saved, '删卡后应回到现场快照');
        await _settleIo(tester);
        await tester.runAsync(() => repo.importDocuments(older));
        await tester.waitUntil(
          () =>
              controller.trips.length == 1 &&
              controller.liveLedgers.containsKey(saved.id),
          '卡包应回到较早备份的单笔流水',
        );
        expect(find.text('未保存'), findsOneWidget);
      }
      expect(controller.current.saved, decision == 'saved');
      expect(
        credits(controller.trips),
        decision == 'saved' ? completeLedger : ['+¥50.00'],
      );
      await tester.openLoadedWallet();
      await tester.tapAndLoad(find.text(saved.displayName));
      expect(controller.selectedCard.id, saved.id);
      expect(
        credits(controller.ledger(controller.selectedCard)),
        decision == 'saved' ? completeLedger : ['+¥10.00'],
      );
      await _unmount(tester);
    });
  }

  testWidgets('回拨后确认复用旧批次，重启仍能认出已保存的现场', (tester) async {
    _size(tester);
    final memory = _RecoveryMemory();
    final fixture = _Fixture(memoryPlatform: memory);
    final app = fixture.app;
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    await tester.mountAndSettle(GalleryApp(liveApp: app));
    await app.setAutoSaveEnabled(true);
    await _read(tester, '开始读取');
    fixture.native.readAt = _readAt.subtract(const Duration(minutes: 2));
    await app.setArchiveConflictPolicy(ArchiveConflictPolicy.overwrite);
    await _read(tester, '再次读取');
    await _settleIo(tester);
    final documents = (await tester.runAsync(
      app.cardRepository.exportDocuments,
    ))!;
    final batch = documents.single.batches.single;
    expect(
      app.archive.committedBatchFor(app.completedCardCapture!.pendingSaveId),
      batch.id,
    );
    expect(await tester.runAsync(() => app.handleMemoryPressure(true)), isTrue);
    await _unmount(tester);

    final restored = _Fixture(
      database: app.cardRepository.db,
      memoryPlatform: memory,
    ).app;
    addTearDown(restored.dispose);
    await tester.runAsync(restored.init);
    await tester.mountAndSettle(GalleryApp(liveApp: restored));
    final controller = tester.gallery;
    await tester.waitUntil(
      () => controller.current.saved,
      '回拨读卡复用的档案批次应在重启后继续生效',
    );
    expect(controller.current.id, documents.single.card.id);
    await _unmount(tester);
  });

  testWidgets('旧现场核实本次读取的批次，放弃的现场不重新显示保存', (tester) async {
    final app = (await _showGallery(tester)).app;
    await _read(tester, '开始读取');
    final item = app.pendingCardSave!;
    final original = RecoveryCapture(
      readAt: item.readAt!,
      summary: {'cardName': item.displayName},
      frames: const [],
      pending: item,
      snapshotJson: item.sessionDataJson,
    );
    final legacy = original.toJson();
    await tester.runAsync(() => app.acceptPendingSave(item.pendingSaveId));
    app.recoveredCapture = RecoveryCapture.fromJson(legacy);
    await app.setAutoSaveEnabled(!app.autoSaveEnabled);
    await tester.waitForText('已保存', '旧现场应在核实保存批次后更新状态');
    expect(find.text('已保存'), findsOneWidget);
    _expectLabels(['已自动保存', '保存卡片'], findsNothing);
    final pending = Map<String, dynamic>.from(legacy['pending']! as Map);
    app.recoveredCapture = RecoveryCapture.fromJson({
      ...legacy,
      'pending': {...pending, 'id': 'another-attempt'},
    });
    await tester.toggleAutoSave(app);
    expect(find.text('未保存'), findsOneWidget);
    expect(find.text('保存卡片'), findsNothing);
    app.recoveredCapture = RecoveryCapture.fromJson({
      ...legacy,
      'canSave': true,
    });
    app.declineRecoveredCapture();
    app.recoveredCapture = RecoveryCapture.fromJson(
      app.recoveredCapture!.toJson(),
    );
    await tester.toggleAutoSave(app);
    expect(find.text('已放弃'), findsOneWidget);
    expect(find.text('保存卡片'), findsNothing);
    await _unmount(tester);
  });

  for (final retained in [true, false]) {
    testWidgets('冷启动等完整流水再核对仅旧批次包含的充值筛选，保留卡包=$retained', (tester) async {
      _size(tester);
      final memory = _RecoveryMemory();
      final gate = _BlockedArchiveRead(fingerprintOnly: true);
      final fixture = _Fixture(
        memoryPlatform: memory,
        database: _interceptedArchive(gate),
      );
      final app = fixture.app;
      addTearDown(app.dispose);
      await tester.runAsync(app.init);
      await tester.mountAndSettle(GalleryApp(liveApp: app));
      await app.setAutoSaveEnabled(true);
      await app.setArchiveConflictPolicy(ArchiveConflictPolicy.overwrite);
      final previous = _Reader._transaction.toList()..[9] = 0x02;
      fixture.native.transactions = [previous];
      await _read(tester, '开始读取');
      fixture.native.transactions = [
        previous.toList()
          ..[1] = 2
          ..[9] = 0x06
          ..[19] = 2,
      ];
      fixture.native.readAt = _readAt.add(const Duration(days: 1));
      await _read(tester, '再次读取');
      await _navigate(tester, 'trips');
      final navigation = tester.gallery;
      await tester.waitUntil(
        () => navigation.trips.length == 2,
        '最新扣款和上一批次的充值都应可筛选',
      );
      await tester.tapAndSettle(find.text('全部方式'));
      await tester.tapKeyAndSettle(const ValueKey('menu-option-充值'));
      expect(navigation.filteredTrips.single['kind'], 'recharge');
      expect(
        await tester.runAsync(() => app.handleMemoryPressure(true)),
        isTrue,
      );
      final id = navigation.current.id;
      await _unmount(tester);
      if (!retained) {
        await tester.runAsync(() => app.cardRepository.deleteCardWithUndo(id));
      }

      final restored = _Fixture(
        database: app.cardRepository.db,
        memoryPlatform: memory,
      ).app;
      addTearDown(restored.dispose);
      await tester.runAsync(restored.init);
      expect(restored.recoveryFilters['gallery:trips']?.last, '充值');
      gate.armed = true;
      try {
        await tester.mountAndSettle(GalleryApp(liveApp: restored));
        await tester.waitUntil(() => gate.entered.isCompleted, '等候同卡历史');
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.gallery.mode, '充值');
        expect(tester.gallery.filteredTrips, isEmpty);
        expect(find.text('当前筛选下没有记录'), findsNothing);
        expect(find.text('正在整理行程'), findsOneWidget);
      } finally {
        gate.release.complete();
      }
      final controller = tester.gallery;
      expect(controller.page, GalleryPage.trips);
      await tester.waitUntil(
        () =>
            retained ? controller.trips.length == 2 : controller.mode == '全部方式',
        '卡包加载后核对筛选',
      );
      await tester.pump();
      expect(find.text('正在整理行程'), findsNothing);
      expect(controller.mode, retained ? '充值' : '全部方式');
      expect(
        controller.filteredTrips.single['kind'],
        retained ? 'recharge' : 'other',
      );
      expect(restored.recoveryFilters['gallery:trips']?.last, controller.mode);
      await _unmount(tester);
    });
  }

  Future<AppDependencies> recoverWallet(
    WidgetTester tester,
    _Reader reader,
    String expected,
  ) async {
    _size(tester);
    final memory = _RecoveryMemory();
    final database = testDatabase();
    Future<AppDependencies> launch(_Reader? channel) async {
      final app = _Fixture(
        kind: reader.kind,
        reader: channel,
        database: database,
        memoryPlatform: memory,
      ).app;
      addTearDown(app.dispose);
      await tester.runAsync(app.init);
      await tester.mountAndSettle(GalleryApp(liveApp: app));
      return app;
    }

    final original = await launch(reader);
    await _read(tester, '开始读取');
    expect(find.text(expected), findsOneWidget);
    expect(
      await tester.runAsync(() => original.handleMemoryPressure(true)),
      isTrue,
    );
    await _unmount(tester);
    final restored = await launch(null);
    expect(restored.recoveredCapture, isNotNull);
    expect(find.text(expected), findsOneWidget);
    return restored;
  }

  testWidgets('上海交通卡恢复后按当次透支选项显示余额，切换时不累计扣除', (tester) async {
    final app = await recoverWallet(tester, _ShanghaiWalletReader(), '74.00');
    final capture = app.recoveredCapture!;
    expect(capture.pending?.balanceFen, 8200);
    for (final include in [true, false]) {
      await app.setIncludeShanghaiOverdraft(include);
      await tester.pumpAndSettle();
      expect(find.text(include ? '82.00' : '74.00'), findsOneWidget);
      expect(capture.pending?.balanceFen, 8200);
    }
    await _unmount(tester);
  });

  for (final withTu in [true, false]) {
    testWidgets('恢复深圳通已读取的本地钱包余额 withTu=$withTu', (tester) async {
      final app = await recoverWallet(
        tester,
        _ShenzhenReader(withTu: withTu),
        '123.45',
      );
      expect(app.recoveredCapture?.pending?.balanceFen, 12345);
      expect(find.text('余额未读取'), findsNothing);
      await _unmount(tester);
    });
  }

  testWidgets('天府通只选中空目录时，不能遮住同次已读取的主钱包余额', (tester) async {
    final reader = _TftReader.partial(_CardKind.cu, _TftFragment.empty);
    final db = testDatabase();
    final store = MemorySettingsStore();
    final fixture = await _showGallery(
      tester,
      database: db,
      settingsStore: store,
      reader: reader,
    );
    await _read(tester, '开始读取', saveNew: true);
    final app = fixture.app;
    final tft = app.applications.singleWhere((a) => a.appId == 'tft');
    expect(tft.confirmed, isTrue);
    expect(tft.balanceFen, isNull);
    expect(app.parsedCard!.parserId, CardParserIds.cityUnion);
    expect(app.parsedCard!.primaryBalanceFen, 10000);
    expect(find.text('100.00'), findsOneWidget);
    await app.settings.setTftBalanceSource(
      TftCardKind.standalone,
      TftBalanceSource.busPass,
    );
    await tester.pumpAndSettle();
    expect(find.text('100.00'), findsOneWidget);
    await tester.openTransitData();
    _expectLabels(['城市一卡通钱包', '¥100.00'], findsWidgets);
    final saved = (await tester.savedCards(fixture.repository))!.single;
    await _awaitStoredView(tester, db, saved.id);
    await _unmount(tester);

    final cold = await _showGallery(tester, database: db, settingsStore: store);
    await tester.openLoadedWallet();
    expect(find.text('100.00'), findsWidgets);
    await tester.tapKeyAndLoad(ValueKey('wallet-card-${saved.id}'));
    expect(find.text('100.00'), findsWidgets);
    expect(cold.native.discoveries, 0);
    await _unmount(tester);
  });

  for (final (fragment, legacy, label) in [
    (_TftFragment.credit, false, '充值流水'),
    (_TftFragment.credit, true, '未记条数的充值流水'),
    (_TftFragment.zeroPass, false, '当月零次'),
  ]) {
    test('天府通只有$label时，实读和卡包摘要都保留钱包来源', () async {
      final reader = _TftReader.partial(_CardKind.tu, fragment);
      final app = _Fixture(reader: reader).app;
      addTearDown(app.dispose);
      await app.init();
      await app.scanOnceForGallery();
      final capture = app.pendingCardSave!;
      final tft = app.applications.singleWhere((a) => a.appId == 'tft');
      final credit = fragment == _TftFragment.credit;
      expect(tft.cardNumber, isNull);
      expect(tft.balanceFen, isNull);
      expect(tft.recordCount, credit ? 1 : 0);
      if (credit) expect(tft.trips.single.balanceDelta, 1000);

      void check(List<ApplicationEvidence> apps) {
        final values = TftBalances.fromApplications(apps, reader.readAt)!;
        expect(values.kind, TftCardKind.tunion);
        expect(values.tuFen, 10000);
        expect(values.localFen, isNull);
        expect(values.remainingTrips, credit ? null : 0);
      }

      check(app.applications);
      final snapshot = jsonDecode(capture.sessionDataJson!) as Map;
      final evidence = snapshot['applicationEvidence'] as List;
      if (legacy) {
        final local = evidence.whereType<Map>().singleWhere(
          (a) => a['appId'] == 'tft',
        );
        local.remove('recordCount');
      }
      check(ApplicationEvidence.parseList(evidence));
      final repo = app.cardRepository;
      await repo.saveIdentity(
        fingerprint: capture.fingerprint,
        identity: capture.identity,
        sessionDataJson: jsonEncode(snapshot),
        readAt: reader.readAt,
      );
      final saved = (await repo.getAllCards()).single;
      final preview = (await repo.walletPreview(saved.id))!;
      check(
        ApplicationEvidence.parseList(
          preview.card.sessionSnapshot!.extensions['applicationEvidence'],
        ),
      );
    });
  }

  testWidgets('天府通仅有逐应用记录时，恢复现场的专家页与卡面使用相同的余额币种', (tester) async {
    final app = await recoverWallet(tester, _TftReader(withTu: true), '100.00');
    final capture = app.recoveredCapture!;
    final snapshot = CardSessionSnapshot.decode(capture.snapshotJson!)!;
    app.recoveredCapture = RecoveryCapture(
      readAt: capture.readAt,
      summary: {'applications': snapshot.extensions['applicationEvidence']},
      frames: const [],
    );
    await app.settings.setTftBalanceSource(
      TftCardKind.tunion,
      TftBalanceSource.local,
    );
    await _settleIo(tester);
    expect(find.text('12.34'), findsOneWidget);
    expect(find.text('CN ¥'), findsOneWidget);
    await _navigate(tester, 'expert');
    expect(find.text('CNY'), findsWidgets);
    await tester.tapAndSettle(find.text('交通数据解析'));
    _expectLabels(['地方钱包余额', '¥12.34', 'CNY'], findsWidgets);
    await app.settings.setTftBalanceSource(
      TftCardKind.tunion,
      TftBalanceSource.tu,
    );
    await tester.pumpAndSettle();
    _expectLabels(['交通联合（TU）余额', '¥100.00', 'CNY'], findsWidgets);
    await app.settings.setTftBalanceSource(
      TftCardKind.tunion,
      TftBalanceSource.busPass,
    );
    await tester.pumpAndSettle();
    _expectLabels(['剩余次数', '剩余 7 次'], findsWidgets);
    expect(find.text('币种'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('天府通恢复后按原读取月份切换次卡，不借用其他月份或钱包余额', (tester) async {
    final app = await recoverWallet(tester, _TftReader(withTu: true), '100.00');
    final capture = app.recoveredCapture!;
    await app.settings.setTftBalanceSource(
      TftCardKind.tunion,
      TftBalanceSource.busPass,
    );
    await tester.pumpAndSettle();
    expect(find.text('剩余 7 次'), findsOneWidget);
    expect(capture.pending?.balanceFen, 10000);

    // A recovery checkpoint can have application evidence but no snapshot yet.
    final applications = capture.applications(
      CardSessionSnapshot.decode(capture.snapshotJson!),
    );
    app.recoveredCapture = RecoveryCapture(
      readAt: DateTime.utc(2026, 10, 15),
      summary: {
        'applications': [for (final a in applications) a.toJson()],
        'balanceFen': 10000,
        'currencyCode': 'CNY',
      },
      frames: const [],
    );
    await app.setIncludeShanghaiOverdraft(true);
    await _settleIo(tester);
    expect(find.text('当月余次未读取'), findsOneWidget);
    expect(find.text('100.00'), findsNothing);
    await app.settings.setTftBalanceSource(
      TftCardKind.tunion,
      TftBalanceSource.local,
    );
    await tester.pumpAndSettle();
    expect(find.text('12.34'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('恢复城市一卡通时保留明确的零余额', (tester) async {
    final app = await recoverWallet(
      tester,
      _Reader(_CardKind.cu)..balanceFen = 0,
      '0.00',
    );
    expect(app.recoveredCapture?.pending?.balanceFen, 0);
    await _unmount(tester);
  });

  testWidgets('城市一卡通恢复已读取的余额，切换上海透支设置不改变金额', (tester) async {
    final app = await recoverWallet(tester, _Reader(_CardKind.cu), '100.00');
    expect(app.recoveredCapture?.pending?.balanceFen, 10000);
    await app.setIncludeShanghaiOverdraft(true);
    await tester.pumpAndSettle();
    expect(find.text('100.00'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('交通联合重启后专家页仍可核对本次交易、卡内时间和终端原文', (tester) async {
    final app = await recoverWallet(tester, _Reader(_CardKind.tu), '100.00');
    final capture = app.recoveredCapture!;
    final trip = CardSessionSnapshot.decode(capture.snapshotJson!)!
        .trips
        .single;
    expect(app.analysis, isNull);
    await tester.openTransitData();
    final transactions = find.text('交易明细');
    expect(transactions, findsOneWidget);
    await tester.reveal(transactions);
    await tester.tapAndSettle(transactions);
    expect(find.text('交易 1 · 2024-05-01 08:30:00'), findsOneWidget);
    expect(find.text(trip.amountText), findsOneWidget);
    expect(find.text(trip.typeName), findsOneWidget);
    expect(find.text('交易序号'), findsOneWidget);
    expect(find.text(trip.terminalId), findsOneWidget);
    expect(find.text('终端解码'), findsOneWidget);
    expect(find.text(trip.rawHex!), findsOneWidget);
    expect(app.recoveredCapture, same(capture));
    expect(app.analysis, isNull);
    await _unmount(tester);
  });

  testWidgets('行程来源和方式筛选随真实读取现场恢复', (tester) async {
    _size(tester);
    final memory = _RecoveryMemory();
    AppDependencies create() {
      final app = _Fixture(memoryPlatform: memory).app;
      addTearDown(app.dispose);
      return app;
    }

    final app = create();
    await tester.runAsync(app.init);
    await tester.mountAndSettle(GalleryApp(liveApp: app));
    await _read(tester, '开始读取');
    await _navigate(tester, 'trips');
    final navigation = tester.gallery;
    final row = navigation.trips.first;
    final source = (row['sources'] as List).first as String;
    final mode = row['mode'] as String;
    for (final (control, value) in [('source', source), ('mode', mode)]) {
      await tester.tapKeyAndSettle(ValueKey('filter-$control'));
      await tester.tapAndSettle(find.text(value).last);
    }
    expect((navigation.source, navigation.mode), (source, mode));
    expect(await tester.runAsync(() => app.handleMemoryPressure(true)), isTrue);
    await _unmount(tester);
    final restarted = create();
    await tester.runAsync(restarted.init);
    await tester.mountAndSettle(GalleryApp(liveApp: restarted));
    final restored = tester.gallery;
    expect(restored.page, GalleryPage.trips);
    expect((restored.source, restored.mode), (source, mode));
    expect(restored.filteredTrips, isNotEmpty);
    await _unmount(tester);
  });

  testWidgets('恢复八达通专家信息只取本次现场，不能借用档案较新批次', (tester) async {
    _size(tester);
    final memory = _RecoveryMemory();
    final database = testDatabase();
    Future<AppDependencies> launch() async {
      final app = _Fixture(
        kind: _CardKind.octopus,
        database: database,
        memoryPlatform: memory,
      ).app;
      addTearDown(app.dispose);
      await tester.runAsync(app.init);
      await tester.mountAndSettle(GalleryApp(liveApp: app));
      return app;
    }

    final original = await launch();
    await original.setAutoSaveEnabled(true);
    await _read(tester, '开始读取');
    expect(
      await tester.runAsync(() => original.handleMemoryPressure(true)),
      isTrue,
    );
    final capture = RecoveryState.decode(memory.checkpoint!).capture!;
    final first = capture.pending!;
    await _unmount(tester);
    final later = jsonDecode(capture.snapshotJson!) as Map<String, dynamic>;
    expect(later['octopusPurse']['issueType'], 'sold');
    later['octopusPurse'] = {
      ...later['octopusPurse'] as Map,
      'issueType': 'unknown',
      'amountMinor': null,
      'reserveMinor': null,
    };
    later['felicaSystems'] = {
      '8008': {'displayName': '较晚批次', 'idm': later['octopusPurse']['idm']},
    };
    later['captureAttemptId'] = 'later-capture';
    await tester.runAsync(
      () => original.cardRepository.saveIdentity(
        fingerprint: first.fingerprint,
        identity: first.identity,
        currencyCode: 'HKD',
        sessionDataJson: jsonEncode(later),
        readAt: capture.readAt.add(const Duration(days: 1)),
      ),
    );
    final saved = (await tester.runAsync(
      original.cardRepository.exportDocuments,
    ))!.single;
    expect(saved.batches, hasLength(2));

    final restored = await launch();
    final controller = tester.gallery;
    await tester.waitUntil(() => controller.current.saved, '现场仍能认出原批次');
    expect(controller.current.id, saved.card.id);
    expect(restored.recoveredCapture!.snapshotJson, capture.snapshotJson);
    await _navigate(tester, 'expert');
    expect(find.textContaining('较晚批次'), findsNothing);
    expect(find.textContaining('FeliCa 8008'), findsOneWidget);
    await tester.tapAndSettle(find.text('交通数据解析'));
    _expectLabels(['销售版', r'HK$35.00（按卡类）']);
    expect(find.text('卡类未确认'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('恢复 FeliCa 现场按已识别的产品展示应用', (tester) async {
    final fixture = await _showGallery(tester);
    for (final (product, type, expected) in [
      ('unknown', 'felica_generic', <String>[]),
      (null, 'felica_generic', <String>[]),
      (null, null, <String>[]),
      ('suica', 'suica', ['suica']),
      ('amusementIc', 'amusement_ic', <String>[]),
      ('octopusLingnanDual', 'octopus_lingnan_dual', ['octopus']),
      (null, 'octopus', ['octopus']),
    ]) {
      fixture.app.recoveredCapture = RecoveryCapture(
        readAt: _readAt,
        summary: {'idm': _idm, 'productType': ?product, 'cardType': ?type},
        frames: const [],
      );
      await tester.toggleAutoSave(fixture.app);
      expect(
        tester.gallery.current.applications,
        expected,
        reason: '$product / $type',
      );
    }
    await _unmount(tester);
  });

  Future<void> expandExpert(WidgetTester tester, String title) async {
    final header = find.text(title);
    expect(header, findsOneWidget);
    await tester.reveal(header);
    await tester.tapAndSettle(header);
  }

  testWidgets('恢复专家余额来源以主钱包为准，不把上海 TU 的城市一卡通副应用当主钱包', (tester) async {
    final app = await recoverWallet(tester, _ShanghaiWalletReader(), '74.00');
    final decoded = app.recoveredCapture!.summary['decoded'] as Map;
    expect(decoded['cityUnionFiles'], isNotEmpty);
    await tester.openTransitData();
    expect(find.text('城市一卡通应用'), findsOneWidget);
    expect(find.text('城市一卡通钱包'), findsNothing);
    expect(find.text('读取结果'), findsOneWidget);
    await _unmount(tester);
  });

  for (final restore in [false, true]) {
    testWidgets('专家核对当次 CU 公共文件、交易和异常原文，重启恢复=$restore', (tester) async {
      final reader = _Reader(_CardKind.cu)
        ..cuRecharge = (_Reader._transaction.toList()..[9] = 0x02)
        ..transactions = [
          _Reader._transaction,
          [0x13, 0x57],
        ];
      final AppDependencies app;
      final List<Map> files;
      if (restore) {
        app = await recoverWallet(tester, reader, '100.00');
        final decoded = app.recoveredCapture!.summary['decoded'] as Map;
        files = (decoded['cityUnionFiles'] as List).cast<Map>();
        expect(app.cityUnionFiles, isEmpty);
      } else {
        app = (await _showGallery(
          tester,
          kind: _CardKind.cu,
          reader: reader,
        )).app;
        await _read(tester, '开始读取');
        files = [for (final file in app.cityUnionFiles) file.toJson()];
      }
      final capture = app.recoveredCapture;
      expect(files.map((f) => f['sfi']), ['0x15', '0x18', '0x18', '0x10']);
      await tester.openTransitData();

      expect(find.text('城市一卡通钱包'), findsOneWidget);
      await expandExpert(tester, '城市一卡通应用');
      expect(find.text('4 项'), findsOneWidget);
      await expandExpert(tester, '0x15 · 公共应用基本信息文件');
      expect(find.text(files.first['rawHex'] as String), findsOneWidget);
      expect(
        find.text((files.first['fields'] as List).first['name'] as String),
        findsOneWidget,
      );
      await expandExpert(tester, '电子钱包本地消费交易明细 · 0x18 · 记录 1');
      expect(find.text(files[1]['rawHex'] as String), findsOneWidget);
      await expandExpert(tester, '电子钱包充值交易明细 · 0x10 · 记录 1');
      expect(find.text(files.last['rawHex'] as String), findsOneWidget);
      await expandExpert(tester, '未解析记录 · 0x18 · 记录 2');
      expect(find.text('13 57'), findsOneWidget);
      expect(find.textContaining('记录长度或交易类型与钱包布局不符'), findsOneWidget);
      expect(app.recoveredCapture, same(capture));
      expect(app.cityUnionFiles.length, restore ? 0 : 4);
      await _unmount(tester);
    });
  }

  testWidgets('专家页按 CU 主应用的闰日有效期显示天数并跨日刷新', (tester) async {
    final reader = _Reader(_CardKind.cu)
      ..cuPublic = (_Reader._cuPublic.toList()
        ..setRange(24, 28, [0x20, 0x28, 0x02, 0x29]));
    var now = DateTime(2028, 2, 28, 23, 59);
    await _showGallery(
      tester,
      kind: _CardKind.cu,
      reader: reader,
      now: () => now,
    );
    await _read(tester, '开始读取', saveNew: true);
    await tester.openTransitData();
    _expectLabels(['剩余有效天数', '1 天']);
    now = DateTime(2028, 2, 29);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(find.text('0 天'), findsOneWidget);
    expect(find.text('1 天'), findsNothing);
    await _unmount(tester);
  });

  for (final local in [false, true]) {
    testWidgets('专家页恢复后的剩余有效天数只采用主应用日期 地方卡=$local', (tester) async {
      final fixture = await _showGallery(
        tester,
        now: () => DateTime(2030, 1, 1, 13),
      );
      fixture.app.recoveredCapture = RecoveryCapture(
        readAt: _readAt,
        summary: {
          'decoded': {
            'parserId': local ? CardParserIds.localCard : CardParserIds.tunion,
            if (!local) 'info': {'expireDate': '2029-12-31'},
            'localCard': {'expiryDate': '2030-01-03'},
            'cityUnionFiles': [
              {'sfi': '0x15', 'applicationExpiryDate': '2030-01-04'},
            ],
          },
        },
        frames: const [],
      );
      await tester.toggleAutoSave(fixture.app);
      await tester.openTransitData();
      expect(find.text('剩余有效天数'), findsOneWidget);
      expect(find.text(local ? '2 天' : '已过期 1 天'), findsOneWidget);
      expect(find.text('3 天'), findsNothing);
      await _unmount(tester);
    });
  }

  testWidgets('恢复读卡现场只使用主应用的有效期', (tester) async {
    final fixture = await _showGallery(tester);
    for (final (parserId, primaryDate, expected) in [
      (CardParserIds.cityUnion, null, '2030-05-28'),
      (CardParserIds.tunion, '2029-12-31T00:00:00.000', '2029-12-31'),
      (CardParserIds.tunion, null, '未知'),
      (CardParserIds.localCard, null, '2031-06-15'),
      (null, null, '未知'),
    ]) {
      fixture.app.recoveredCapture = RecoveryCapture(
        readAt: _readAt,
        summary: {
          'decoded': {
            'parserId': ?parserId,
            'info': {'expireDate': primaryDate},
            'localCard': {'expiryDate': '2031-06-15T00:00:00.000'},
            'cityUnionFiles': [
              {'sfi': '0x15', 'applicationExpiryDate': '2030-05-28'},
            ],
          },
        },
        frames: const [],
      );
      await tester.toggleAutoSave(fixture.app);
      expect(tester.gallery.current.valid, expected);
    }
    await _unmount(tester);
  });

  testWidgets('恢复现场缺少读卡摘要时仍可显示快照中的有效期', (tester) async {
    final fixture = await _showGallery(tester);
    fixture.app.recoveredCapture = RecoveryCapture(
      readAt: _readAt,
      summary: const {},
      frames: const [],
      snapshotJson: const CardSessionSnapshot(
        extensions: {'cardExpiryDate': '2029-12-31'},
      ).encode(),
    );
    await tester.toggleAutoSave(fixture.app);
    expect(tester.gallery.current.valid, '2029-12-31');
    await _unmount(tester);
  });

  for (final observed in [true, false]) {
    testWidgets('澳门通详情区分未能确认履历和已读空记录 observed=$observed', (tester) async {
      final repo = (await _showGallery(tester)).repository;
      await tester.runAsync(
        () => repo.saveIdentity(
          fingerprint: 'local_card::123456789',
          identity: const CardArchiveIdentity(
            cardType: CardTypes.macauPass,
            officialName: '澳门通',
          ),
          sessionDataJson: CardSessionSnapshot(
            extensions: {
              'macauPass': {
                'historyObserved': observed,
                'records': [],
                'currencyCode': 'MOP',
              },
            },
          ).encode(),
        ),
      );
      final card = (await tester.savedCards(repo))!.single;
      await _navigate(tester, 'cards');
      await tester.tapKeyAndLoad(ValueKey('wallet-card-${card.id}'));
      expect(find.text('暂无交易记录'), observed ? findsOneWidget : findsNothing);
      expect(
        find.text('未能确认澳门通交易记录'),
        observed ? findsNothing : findsOneWidget,
      );
      await _unmount(tester);
    });
  }

  const cashPurchase = '240501083000000000001000015600';
  const cashSource = '交通联合电子现金 · 0x0B';
  _Reader cashReader({
    bool wallet = true,
    String? purchase = cashPurchase,
    bool validFormat = true,
  }) {
    final tag = _Reader(_CardKind.tu);
    var cash = false;
    return _Reader(
      _CardKind.tu,
      replayApdu: (command) async {
        final hex = toHex(command);
        if (command[1] == 0xA4) {
          cash = hex == '00A4040008A00000063201010600';
          if (cash) {
            return LocalHex.hexToBytes(
              '6F148408A000000632010106A508BF0C059F4D020B039000',
            );
          }
        }
        if (!cash) return wallet ? tag._apdu(command) : [0x6A, 0x82];
        return switch (hex) {
          '80CA9F4F00' when validFormat => LocalHex.hexToBytes(
            '9F4F0D9A039F21039F02065F2A029C019000',
          ),
          '00B2015C00' when purchase != null => _Reader._ok(List.filled(15, 0)),
          '00B2025C00' when purchase != null => _Reader._ok(
            LocalHex.hexToBytes(purchase),
          ),
          _ => [0x6A, 0x83],
        };
      },
    );
  }

  for (final wallet in [true, false]) {
    testWidgets('电子现金消费独立展示并从本次现场恢复，电子钱包=$wallet', (tester) async {
      final memory = _RecoveryMemory();
      final fixture = await _showGallery(
        tester,
        reader: cashReader(wallet: wallet),
        memoryPlatform: memory,
      );
      await _read(tester, '开始读取');
      final app = fixture.app;
      final evidence = app.applications.singleWhere((e) => e.appId == 'tuCash');
      expect(evidence.confirmed, isTrue);
      expect(evidence.rawRecords.single.rawHex, cashPurchase);
      expect(app.parsedCard!.info.balanceFen, wallet ? 10000 : null);
      expect(app.parsedCard!.transactions, hasLength(wallet ? 1 : 0));
      expect(find.text('暂无行程记录'), findsNothing);
      expect(find.text('已读到电子现金消费'), wallet ? findsNothing : findsOneWidget);
      await _navigate(tester, 'trips');
      expect(find.text('交通联合电子现金消费'), findsOneWidget);
      expect(find.text('暂无行程记录'), findsNothing);
      if (!wallet) {
        expect(tester.gallery.current.type, '交通联合电子现金');
      }
      expect(find.text('-¥ 10.00'), findsNWidgets(wallet ? 2 : 1));
      await tester.tapAndSettle(find.text('全部来源'));
      await tester.tapKeyAndSettle(const ValueKey('menu-option-$cashSource'));
      expect(find.text('-¥ 10.00'), findsOneWidget);
      expect(
        await tester.runAsync(() => app.handleMemoryPressure(true)),
        isTrue,
      );
      await _unmount(tester);
      final restored = await _showGallery(
        tester,
        database: app.cardRepository.db,
        memoryPlatform: memory,
      );
      expect(restored.app.recoveredCapture, isNotNull);
      final c = tester.gallery;
      expect(c.source, cashSource);
      expect(c.ledger(c.current), hasLength(wallet ? 1 : 0));
      _expectLabels(['交通联合电子现金消费', '-¥ 10.00']);
      await tester.tapAndSettle(find.text('交通联合电子现金消费'));
      if (!wallet) {
        expect(find.text('未识别交通卡'), findsNothing);
        expect(c.current.type, '交通联合电子现金');
        expect(c.current.currencyCode, isNull);
      }
      expect(find.text('08:30:00'), findsWidgets);
      _expectLabels(['记录槽位', '2']);
      expect(find.text(cashPurchase), findsOneWidget);
      _expectLabels(['城市轨道交通', '公共汽电车'], findsNothing);
      expect(c.filteredTrips.single['balanceAfter'], isNull);
      c.back();
      await tester.pumpAndSettle();
      await _navigate(tester, 'expert');
      expect(find.text('交通联合电子现金 · 读取成功'), findsOneWidget);
      expect(find.text('CNY'), wallet ? findsOneWidget : findsNothing);
      final raw = find.text('查看记录原码').last;
      await tester.reveal(raw);
      await tester.tapAndSettle(raw);
      expect(find.text('交通联合电子现金 · 记录原码'), findsOneWidget);
      expect(find.text('#2\n$cashPurchase'), findsOneWidget);
      await _unmount(tester);
    });
  }

  testWidgets('手机大字下可完整显示和取消电子现金来源筛选', (tester) async {
    await _showGallery(tester, reader: cashReader());
    await _read(tester, '开始读取');
    await _navigate(tester, 'trips');
    await tester.tapAndSettle(find.text('全部来源'));
    await tester.tapKeyAndSettle(const ValueKey('menu-option-$cashSource'));

    tester.view.physicalSize = const Size(360, 820);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(cashSource).hitTestable(), findsOneWidget);
    await tester.tapAndSettle(find.text(cashSource));
    await tester.tapKeyAndSettle(const ValueKey('menu-option-全部来源'));
    expect(tester.gallery.filteredTrips, hasLength(2));
    await _unmount(tester);
  });

  testWidgets('电子现金同秒同额不重复计入钱包、今日笔数与花销', (tester) async {
    final fixture = await _showGallery(
      tester,
      reader: cashReader(),
      now: () => DateTime(2024, 5, 1, 12),
    );
    await _read(tester, '开始读取', saveNew: true);
    final c = tester.gallery;
    expect(c.ledger(c.current).single['source'], '0x18 交易明细');
    expect(find.text('交通联合电子现金消费'), findsNothing);
    tester.view.physicalSize = const Size(1200, 900);
    await fixture.preferences.setGlance(
      GalleryGlanceConfig(
        types: const [
          GalleryGlanceType.todayTrips,
          GalleryGlanceType.todaySpending,
        ],
        hideAmounts: false,
      ),
    );
    await _settleIo(tester);
    c.navigate(GalleryPage.trips);
    await _settleIo(tester);
    expect(find.text('交通联合电子现金消费'), findsOneWidget);
    expect(c.filteredTrips.map((row) => row['source']), [
      '0x18 交易明细',
      cashSource,
    ]);
    for (final (item, text) in [
      ('todayTrips', '1'),
      ('todaySpending', '¥10.00'),
    ]) {
      _expectIn(find.byKey(ValueKey('gallery-glance-$item')), find.text(text));
    }
    await _unmount(tester);
  });

  testWidgets('电子现金按交易日期显示，较新的现金记录不替换首页钱包交易', (tester) async {
    final fixture = await _showGallery(
      tester,
      reader: cashReader(purchase: '240502121301000000000180015600'),
    );
    await _read(tester, '开始读取', saveNew: true);
    expect(find.text('-¥ 10.00'), findsOneWidget);
    expect(find.text('-¥ 1.80'), findsNothing);
    final c = tester.gallery;
    await _navigate(tester, 'trips');
    expect(c.filteredTrips.map((r) => r['isoDate']), [
      '2024-05-02',
      '2024-05-01',
    ]);
    expect(find.text('-¥ 1.80'), findsOneWidget);
    expect(fixture.app.completedCardCapture!.balanceFen, 10000);
    await _unmount(tester);
  });

  testWidgets('电子现金恢复时未确认或探测状态矛盾，不用残留现金数据补消费', (tester) async {
    final app = (await _showGallery(tester, reader: cashReader())).app;
    await _read(tester, '开始读取');
    final cash = app.applications.singleWhere((a) => a.appId == 'tuCash');
    await _navigate(tester, 'trips');
    expect(find.text('交通联合电子现金消费'), findsOneWidget);
    for (final override in [
      {'confirmed': false},
      {'probed': false},
      {'state': 'selectRejected'},
    ]) {
      app.recoveredCapture = RecoveryCapture(
        readAt: _readAt,
        summary: {
          'applications': [
            {...cash.toJson(), ...override},
          ],
        },
        frames: const [],
      );
      await tester.toggleAutoSave(app);
      expect(find.text('交通联合电子现金消费'), findsNothing);
      expect(find.text('暂无行程记录'), findsOneWidget);
    }
    await _unmount(tester);
  });

  testWidgets('电子现金再次探测被拒绝时不沿用同卡已保存的消费', (tester) async {
    final first = cashReader();
    final second = _Reader(_CardKind.tu);
    var tag = first;
    final fixture = await _showGallery(
      tester,
      reader: _Reader(
        _CardKind.tu,
        replayApdu: (frame) => tag.transceive(frame),
      ),
    );
    await _read(tester, '开始读取', saveNew: true);
    final c = tester.gallery;
    expect(c.filteredTrips, hasLength(2));
    tag = second;
    await _read(tester, '再次读取');
    final app = fixture.app.applications.singleWhere(
      (a) => a.appId == 'tuCash',
    );
    expect(app.confirmed, isFalse);
    await _navigate(tester, 'trips');
    expect(c.filteredTrips.single['source'], '0x18 交易明细');
    expect(find.text('交通联合电子现金消费'), findsNothing);
    await _unmount(tester);
  });

  for (final (label, purchase, format) in [
    ('空日志', null, true),
    ('格式缺失', cashPurchase, false),
    ('币种不符', '240501083000000000001000034400', true),
    ('交易类型不符', '240501083000000000001000015601', true),
    ('零金额', '240501083000000000000000015600', true),
    ('无效时间', '240501283000000000001000015600', true),
  ]) {
    testWidgets('电子现金$label 保留原始证据且不补造消费', (tester) async {
      final fixture = await _showGallery(
        tester,
        reader: cashReader(purchase: purchase, validFormat: format),
      );
      await _read(tester, '开始读取');
      final cash = fixture.app.applications.singleWhere(
        (a) => a.appId == 'tuCash',
      );
      expect(cash.rawRecords.map((r) => r.rawHex), [?purchase]);
      await _navigate(tester, 'trips');
      expect(find.text('交通联合电子现金消费'), findsNothing);
      expect(find.text('-¥ 10.00'), findsOneWidget);
      await tester.tapAndSettle(find.text('全部来源'));
      _expectKey(const ValueKey('menu-option-$cashSource'), findsNothing);
      await _unmount(tester);
    });
  }

  testWidgets('澳门通卡面与流水使用同一 MOP 口径及澳门本地日期', (tester) async {
    var selected = false;
    final reader = _Reader(
      _CardKind.tu,
      replayApdu: (command) async {
        final hex = LocalHex.bytesToHex(command);
        if (command[1] == 0xA4) {
          selected = hex == '00A404000AB0C4C3C5CDA8C7AEB0FC00';
          if (selected) {
            return [
              0x6F,
              0x3E,
              0x84,
              0x0A,
              ...LocalHex.hexToBytes('B0C4C3C5CDA8C7AEB0FC'),
              0xA5,
              0x30,
              0x9F,
              0x0C,
              0x2D,
              ...List.filled(35, 0),
              1,
              0x23,
              0x45,
              0x67,
              0x89,
              ...List.filled(5, 0),
              0x90,
              0,
            ];
          }
        }
        if (!selected) return [0x6A, 0x82];
        if (hex == '805C000204') return LocalHex.hexToBytes('000002F39000');
        if (hex == '00B201C417') {
          return LocalHex.hexToBytes(
            '00150000000000019006100000000001202510020058129000',
          );
        }
        return [0x6A, 0x83];
      },
    );
    await _showGallery(tester, reader: reader);
    await _read(tester, '开始读取', saveNew: true);
    expect(find.text('65.50'), findsWidgets);
    final controller = tester.gallery;
    final row = controller.ledger(controller.current).single;
    expect(row['amount'], r'-MOP$40.00');
    expect(row['isoDate'], '2025-10-02');
    expect(row['time'], contains('00:58'));
    expect(row['kind'], 'other');
    await _unmount(tester);
  });

  for (final withExitClock in [true, false]) {
    testWidgets('青岛双应用卡片详情按 CU 进出站时刻配对：出站时刻 $withExitClock', (tester) async {
      final fixture = await _showGallery(
        tester,
        reader: _Reader(
          _CardKind.tu,
          replayApdu: qingdaoMetroReplay(withExitClock: withExitClock),
        ),
      );
      await _read(tester, '开始读取', saveNew: true);
      expect(
        fixture.app.applications
            .where((app) => app.confirmed)
            .map((app) => app.appId),
        containsAll(['tu', 'cu']),
      );
      final controller = tester.gallery;
      final records = controller.ledger(controller.current);
      final metro = records.where((row) => row['kind'] == 'rail');
      expect(metro, hasLength(withExitClock ? 1 : 0));
      if (withExitClock) {
        final ride = metro.single;
        expect(ride['oneWay'], isFalse);
        expect(ride['entryTime'], contains('16:47:13'));
        expect(ride['exitTime'], contains('16:52:40'));
        expect(ride['amount'], '-¥1.80');
        expect(ride['events'], hasLength(2));
        await _navigate(tester, 'trips');
        final endpoints = find.byKey(const ValueKey('trip-endpoints'));
        _expectIn(endpoints, find.text('站点未记录'), findsNWidgets(2));
      } else {
        expect(records.where((row) => row['amount'] == '-¥1.80'), hasLength(1));
        expect(records.where((row) => row['amount'] == '-¥0.00'), hasLength(1));
      }
      await _unmount(tester);
    });
  }

  for (final (raw, line, station) in [
    ('00080036000000', '0008', '0036'),
    ('000A003B000000', '000A', '003B'),
    ('0008', null, null),
  ]) {
    testWidgets('档案1E详情保留线路站点原码且缺失时不借用名称 $raw', (tester) async {
      final fixture = await _showGallery(tester);
      final snapshot = CardSessionSnapshot(
        context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
        cardCityCode: '4401',
        recordProvenance: const {
          'cycle[0]': {
            'capturedDisplay': {'line': '10号线', 'station': '测试站'},
          },
        },
        processTrips: [
          TUnionTripRecord(
            typeCode: 6,
            appTypeCode: 3,
            cityCode: '2500',
            terminalId: '0000000000000073',
            lineStationCode: raw,
            time: DateTime(2025, 7, 12, 10, 34),
            amountFen: 100,
            balanceFen: 5000,
          ),
        ],
      );
      await tester.runAsync(
        () => fixture.repository.saveIdentity(
          fingerprint: 'test-process-codes',
          identity: const CardArchiveIdentity(
            cardType: 'china_tunion',
            officialName: '原码测试卡',
          ),
          sessionDataJson: snapshot.encode(),
          readAt: _readAt,
        ),
      );
      await tester.openLoadedWallet();
      await tester.tapAndLoad(find.text('原码测试卡'));
      final controller = tester.gallery;
      final record = controller
          .ledger(controller.cards.singleWhere((card) => card.name == '原码测试卡'))
          .single;
      final evidence =
          record['processEvidence']
              as List<(String, String?, String, String?, String?)>;
      expect(evidence.single.$4, line);
      expect(evidence.single.$5, station);
      await _unmount(tester);
    });
  }

  testWidgets('年度足迹按需汇总已保存档案，按年下钻并保留返回路径', (tester) async {
    final fixture = await _showGallery(
      tester,
      now: () => DateTime(2026, 12, 27, 12),
    );
    final controller = tester.gallery;
    final annual = find.byTooltip('年度总结');
    expect(
      tester.getCenter(annual).dx,
      lessThan(tester.getCenter(find.byTooltip('扫码')).dx),
    );
    expect(GalleryController.visibleMainPages, hasLength(4));

    await tester.tap(annual);
    await tester.waitForText('还没有已保存的行程', '空卡包应显示空态而非合成示例');

    for (final (id, name, year) in [
      ('annual-first', '年度测试卡甲', 2025),
      ('annual-second', '年度测试卡乙', 2026),
      ('annual-third', '年度测试卡丙', 2026),
    ]) {
      final snapshot = CardSessionSnapshot(
        context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
        cardCityCode: '4401',
        recordProvenance: const {
          'cycle[0]': {
            'capturedDisplay': {'line': '703路', 'cityName': '重庆市'},
          },
        },
        processTrips: [
          TUnionTripRecord(
            typeCode: 6,
            appTypeCode: 2,
            cityCode: '6900',
            terminalId: '0000000000000073',
            lineStationCode: '07030000000000',
            time: DateTime(year, 7, 12, 10, 34),
            amountFen: 100,
            balanceFen: 5000,
          ),
        ],
      );
      await tester.runAsync(
        () => fixture.repository.saveIdentity(
          fingerprint: id,
          identity: CardArchiveIdentity(
            cardType: 'china_tunion',
            officialName: name,
          ),
          sessionDataJson: snapshot.encode(),
          readAt: DateTime(year, 7, 12, 11),
        ),
      );
    }

    await tester.waitUntil(
      () => find.textContaining('2 张卡 · 截至').evaluate().isNotEmpty,
      '年度报告应由已保存档案生成',
    );
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.annual);
    expect(find.text('2026 年'), findsOneWidget);
    final annualTicket = find.byKey(const ValueKey('annual-ticket'));
    final annualScene = find.byKey(const ValueKey('annual-ticket-scene'));
    for (final (mode, paper, sky) in [
      (ThemeMode.light, const Color(0xffffffff), const Color(0xffd7e9fc)),
      (ThemeMode.dark, const Color(0xff202b37), const Color(0xff223a56)),
    ]) {
      controller.update(() => controller.themeMode = mode);
      await tester.pumpAndSettle();
      expect(
        (tester.widget<Container>(annualTicket).decoration as BoxDecoration)
            .color,
        paper,
      );
      final svg = find.descendant(
        of: annualScene,
        matching: find.byType(SvgPicture),
      );
      expect(svg, findsOneWidget);
      expect(tester.widget<SvgPicture>(svg).fit, BoxFit.fill);
      expect(
        tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: annualScene,
                matching: find.byType(DecoratedBox),
              ),
            )
            .map((box) => (box.decoration as BoxDecoration).gradient)
            .whereType<LinearGradient>()
            .single
            .colors
            .first,
        sky,
      );
      expect(tester.takeException(), isNull);
    }
    expect(find.text('7 月乘车最多，共 2 趟'), findsOneWidget);
    _expectLabels(['统计说明', '已确认的交通支出'], findsNothing);
    final all = find.byKey(const ValueKey('annual-all-trips'));
    await tester.ensureVisible(all);
    await tester.tapAndSettle(all);
    final dateHeading = find.byKey(const ValueKey('trip-date-7月12日'));
    final tickets = find.byKey(const ValueKey('trip-one-way'));
    expect(dateHeading, findsOneWidget);
    expect(tickets, findsNWidgets(2));
    expect(find.byType(Divider), findsOneWidget);
    final footer = find.text('年度测试卡乙');
    expect(tester.getRect(tickets.first).left, tester.getRect(footer).left);
    expect(
      tester.getRect(tickets.first).left - tester.getRect(dateHeading).left,
      14,
    );
    controller.back();
    await tester.pumpAndSettle();
    await tester.tapKeyAndSettle(const ValueKey('annual-year-selector'));
    final yearMenu = find.byKey(const ValueKey('gallery-dropdown'));
    expect(yearMenu, findsOneWidget);
    expect(find.byType(PopupMenuButton<int>), findsNothing);
    expect(
      (tester.widget<Material>(yearMenu).shape! as RoundedRectangleBorder).side,
      BorderSide.none,
    );
    _expectIn(yearMenu, find.byType(Divider));
    await tester.tapKeyAndSettle(const ValueKey('menu-option-2025 年'));
    expect(controller.annualYear, 2025);
    final milestone = find.byKey(const ValueKey('annual-milestone'));
    await tester.ensureVisible(milestone);
    await tester.tap(milestone);
    await tester.pump();
    expect(controller.overlay, GalleryOverlay.trip);
    expect(controller.navigationStack.last.anchor, isNotNull);
    _expectKey(const ValueKey('gallery-trip-transform'));
    await tester.pumpAndSettle();
    expect(find.text('行程详情'), findsOneWidget);
    controller.back();
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.annual);
    await tester.ensureVisible(all);
    await tester.tapAndSettle(all);
    expect(controller.page, GalleryPage.annualList);
    expect(find.text('年度测试卡甲'), findsOneWidget);
    expect(find.text('年度测试卡乙'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('trip-one-way')));
    await tester.pump();
    expect(controller.overlay, GalleryOverlay.trip);
    expect(controller.navigationStack.last.anchor, isNotNull);
    _expectKey(const ValueKey('gallery-trip-transform'));
    await tester.pumpAndSettle();
    expect(find.text('行程详情'), findsOneWidget);
    controller.back();
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.annualList);
    controller.back();
    await tester.pumpAndSettle();
    expect(find.text('2025 年'), findsOneWidget);
    controller.back();
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.home);
    expect(annual, findsOneWidget);
    await _unmount(tester);
  });

  for (final indexed in [false, true]) {
    testWidgets('年度详情按上海透支设置显示余额（${indexed ? '索引' : '原档案'}）', (tester) async {
      tester.disableGalleryAnimations();
      final db = testDatabase();
      final repo = CardRepository(db);
      CardArchiveDocument card(String id, bool shanghai) {
        final base = _journeyCard(id, 0, numberSuffix: shanghai ? 71 : 72);
        final data = CardSessionSnapshot(
          parseVersion: base.batches.single.parseVersion,
          context: ArchiveContext(
            systemId: shanghai ? CardParserIds.shanghaiTunion : 'TU',
            applicationId: 'A000000632010105',
            currencyCode: 'CNY',
            minorUnitDigits: 2,
          ),
          trips: [
            for (final hour in shanghai ? [10, 8] : [9])
              TransitTrip(
                time: DateTime(2026, 11, 1, hour),
                amountFen: 300,
                overdraftLimitFen: 0,
                isConsume: true,
                typeName: '消费',
                sequence: hour == 10 ? 2 : 1,
                terminalId: '000000000001',
                appTypeName: '公共汽电车',
                resolvedBusLineLabel: '$hour路',
                balanceAfterFen: hour == 10 ? 600 : 900,
                balanceAfterIsRecorded: false,
              ),
          ],
        ).encode();
        return base.copyWith(
          card: base.card.copyWith(
            cardType: shanghai
                ? CardTypes.shanghaiTransitUnion
                : CardTypes.chinaTunion,
            balanceFen: Value(shanghai ? 600 : 900),
            sessionDataJson: Value(data),
          ),
          batches: [base.batches.single.copyWith(payloadJson: data)],
        );
      }

      final docs = [card('annual-sh', true), card('annual-tu', false)];
      await tester.runAsync(() async {
        await repo.importDocuments(docs);
        if (!indexed) {
          for (final key in await repo.displayIndex.pending()) {
            await repo.displayIndex.publish(key, null);
          }
        }
      });
      final fixture = await _showGallery(tester, database: db);
      if (indexed) {
        for (final doc in docs) {
          await _awaitStoredView(tester, db, doc.card.id);
        }
      }
      final input = (await tester.runAsync(() => repo.reportInput()))!;
      expect(input.indexed, hasLength(indexed ? 2 : 0));
      expect(input.decodeRows(), hasLength(indexed ? 0 : 2));
      final c = tester.gallery;
      Future<void> check(Finder target, String balance) async {
        await tester.ensureVisibleAndSettle(target);
        await tester.tapAndSettle(target);
        expect(c.overlay, GalleryOverlay.trip);
        _expectIn(
          find.byKey(const ValueKey('trip-detail-field-交易金额')),
          find.text('-¥ 3.00'),
        );
        expect(c.selectedTrip?['balanceAfter'], balance);
        _expectIn(
          find.byKey(const ValueKey('trip-detail-field-交易后余额')),
          find.text(balance),
        );
        c.back();
        await tester.pumpAndSettle();
      }

      for (final include in [false, true]) {
        await fixture.app.setIncludeShanghaiOverdraft(include);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('年度总结'));
        await tester.waitForAnnualTicket('年度报告应保留所有乘车');
        await tester.pumpAndSettle();
        expect(find.text('11 月乘车最多，共 3 趟'), findsOneWidget);
        final first = find.byKey(const ValueKey('annual-milestone'));
        final balance = include ? '¥ 9.00' : '¥ 1.00';
        _expectIn(first, find.text('交易后余额 $balance'));
        await check(first, balance);
        await tester.tapKeyAndSettle(const ValueKey('annual-all-trips'));
        await check(find.text('10路'), include ? '¥ 6.00' : '¥ -2.00');
        await check(find.text('9路'), '¥ 9.00');
        c.back();
        await tester.pumpAndSettle();
        c.back();
        await tester.pumpAndSettle();
      }
      final saved = (await tester.runAsync(() => repo.exportDocuments()))!;
      expect(
        saved.map((doc) => doc.batches.single.payloadJson),
        unorderedEquals(docs.map((doc) => doc.batches.single.payloadJson)),
      );
      await _unmount(tester);
    });
  }

  testWidgets('CU 公交同一笔流水重读补站名时年度只计一趟，仍可查看两份地点证据', (tester) async {
    final db = testDatabase();
    final fixture = await _showGallery(
      tester,
      database: db,
      now: () => DateTime(2024, 12),
    );
    const id = 'cu-annotations';
    final base = _journeyCard(id, 0, numberSuffix: 73);
    String snapshot(bool found) => CardSessionSnapshot(
      context: const ArchiveContext(
        systemId: CardParserIds.cityUnion,
        applicationId: 'A00000000386980701',
        currencyCode: 'CNY',
        minorUnitDigits: 2,
      ),
      extensions: {
        'cuProjection': captureCuProjection([
          capturedCuConsumption(
            sfi: 0x1A,
            recordNumber: found ? 2 : 1,
            carrier: 1,
            location: found
                ? ReferenceMatch(ReferenceMatchStatus.matched, const [
                    StationCodeEntry(code: '01', station: '补全车站'),
                  ])
                : ReferenceMatch(ReferenceMatchStatus.unavailable, const []),
          ),
        ]),
      },
    ).encode();
    final doc = base.copyWith(
      card: base.card.copyWith(
        cardType: CardTypes.cityUnion,
        sessionDataJson: Value(snapshot(true)),
      ),
      batches: [
        base.batches.single.copyWith(payloadJson: snapshot(true)),
        base.batches.single.copyWith(
          id: 'offline',
          readAt: 1,
          payloadJson: snapshot(false),
        ),
      ],
    );
    await tester.runAsync(() => fixture.repository.importDocuments([doc]));
    await _awaitStoredView(tester, db, id);
    tester.binding.handleMemoryPressure();
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForAnnualTicket('CU 公交应有年度票据');
    await tester.pumpAndSettle();
    expect(find.text('9 月乘车最多，共 1 趟'), findsOneWidget);
    await tester.popAndSettle();
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
    expect(tester.gallery.liveLedgers[id], hasLength(2));
    await tester.tapAndSettle(find.text('消费统计'));
    expect(find.text('1 次'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('年度足迹对已关联的实卡和行旅录只计一次', (tester) async {
    final repository = (await _showGallery(
      tester,
      now: () => DateTime(2026, 12, 27, 12),
    )).repository;
    await _read(tester, '开始读取', saveNew: true);
    final saved = (await tester.savedCards(repository))!.single;

    final raw = List.filled(48, 0)
      ..[0] = 6
      ..[8] = 0x73
      ..[9] = 2
      ..[10] = 0x07
      ..[11] = 0x03
      ..[20] = 100
      ..setRange(25, 32, [0x20, 0x26, 0x07, 0x12, 0x10, 0x34, 0x00])
      ..[32] = 0x69;
    final cycle = const TUnionProcessParser().parseCycleTrip(raw)!;
    final snapshot = CardSessionSnapshot(
      context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
      processTrips: [cycle],
    );
    await tester.runAsync(
      () => repository.saveIdentity(
        fingerprint: saved.cardFingerprint,
        identity: const CardArchiveIdentity(cardType: 'china_tunion'),
        sessionDataJson: snapshot.encode(),
        readAt: _readAt.add(const Duration(days: 1)),
      ),
    );

    final imported = _tuReaderArchive();
    await tester.runAsync(
      () => repository.importDocuments([
        imported.copyWith(
          importedRecords: [
            {
              'time': '2026-07-12T10:34:00',
              'tu_reader_originals': jsonEncode([
                {
                  'cardId': imported.card.id,
                  'selectedAid': 'A000000632010105',
                  'sfi': '0x1E',
                  'hex': toHex(raw),
                },
              ]),
            },
          ],
        ),
      ]),
    );
    expect(await tester.savedCards(repository), hasLength(2));
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForText('7 月乘车最多，共 1 趟', '两份档案中的同一趟乘车应只计一次');
    expect(find.textContaining('1 张卡 · 截至'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('重庆一票制设施详情保留票面名称并以原始编码展示1E线路站点', (tester) async {
    final fixture = await _showGallery(tester);
    final snapshot = CardSessionSnapshot(
      context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
      cardCityCode: '4401',
      recordProvenance: const {
        'cycle[0]': {
          'capturedDisplay': {'line': '703路', 'cityName': '重庆市'},
        },
      },
      processTrips: [
        TUnionTripRecord(
          typeCode: 6,
          appTypeCode: 2,
          cityCode: '6900',
          terminalId: '0000000000000073',
          lineStationCode: '07030000000000',
          time: DateTime(2025, 7, 12, 10, 34),
          amountFen: 100,
          balanceFen: 5000,
        ),
      ],
    );
    await tester.runAsync(
      () => fixture.repository.saveIdentity(
        fingerprint: 'test-facility',
        identity: const CardArchiveIdentity(
          cardType: 'china_tunion',
          officialName: '重庆行程测试卡',
        ),
        sessionDataJson: snapshot.encode(),
        readAt: _readAt,
      ),
    );
    await tester.openLoadedWallet();
    await tester.tapAndLoad(find.text('重庆行程测试卡'));
    final records = tester.gallery.ledger(
      tester.gallery.cards.singleWhere((card) => card.name == '重庆行程测试卡'),
    );
    expect(records.single['processEvidence'], [
      ('0x1E 过程记录', null, 'EP 单次消费', '0703', '0000'),
    ]);
    final ticket = find.byKey(const ValueKey('trip-one-way'));
    expect(ticket, findsOneWidget);
    for (final value in ['703', '凯旋路电梯', '10:34']) {
      _expectIn(ticket, find.text(value));
    }
    _expectLabels(['电梯', '-¥ 1.00']);
    expect(
      find.bySemanticsLabel(RegExp(RegExp.escape('凯旋路电梯，10:34，-¥ 1.00'))),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.elevator_outlined), findsOneWidget);
    _expectIn(ticket, find.text('未记录'), findsNothing);
    _expectKey(const ValueKey('trip-direction-arrow'), findsNothing);
    await tester.ensureVisible(ticket);
    await tester.tapAndSettle(ticket);
    final surface = find.byKey(const ValueKey('gallery-modal-surface'));
    Finder detail(String value) =>
        find.descendant(of: surface, matching: find.text(value));
    expect(detail('电梯'), findsNWidgets(2));
    expect(detail('0x1E 过程记录 · 类型'), findsOneWidget);
    expect(detail('EP 单次消费'), findsOneWidget);
    expect(detail('0x1E 过程记录 · 线路'), findsOneWidget);
    expect(detail('0703'), findsOneWidget);
    expect(detail('0x1E 过程记录 · 站点'), findsOneWidget);
    expect(detail('0000'), findsOneWidget);
    expect(detail('凯旋路电梯'), findsOneWidget);
    expect(detail('-¥ 1.00'), findsWidgets);
    tester.view.physicalSize = const Size(1200, 900);
    await tester.pumpAndSettle();
    expect(detail('电梯'), findsNWidgets(2));
    expect(detail('0x1E 过程记录 · 线路'), findsOneWidget);
    expect(detail('0703'), findsOneWidget);
    expect(detail('0x1E 过程记录 · 站点'), findsOneWidget);
    expect(detail('0000'), findsOneWidget);
    expect(detail('凯旋路电梯'), findsOneWidget);
    expect(detail('703'), findsOneWidget);
    expect(detail('-¥ 1.00'), findsWidgets);
    _expectIn(surface, find.byIcon(Icons.elevator_outlined));
    _expectIn(surface, ticket);
    await _unmount(tester);
  });

  testWidgets('厦门 BRT 档案按乘车端城市码显示标识', (tester) async {
    final catalog = await tester.runAsync(() async {
      final catalog = await loadRailVisualFixture(
        code: '3930',
        label: 'BRT',
        city: '厦门',
      );
      await SvgBytesLoader(catalog.downloadedLineSvg('3930/download.svg')!)
          .loadBytes(null);
      return catalog;
    });
    final fixture = await _showGallery(tester, railLineCatalog: catalog!);
    final snapshot = CardSessionSnapshot(
      cardCityCode: '3930',
      recordProvenance: const {
        'cycle[0]': {
          'capturedDisplay': {'line': 'BRT', 'station': '第一码头'},
        },
      },
      processTrips: [
        TUnionTripRecord(
          typeCode: 6,
          appTypeCode: 2,
          cityCode: '3930',
          terminalId: '0000000000000001',
          lineStationCode: '21010000000000',
          time: DateTime(2026, 11, 29, 8, 7),
          amountFen: 200,
          balanceFen: 1000,
        ),
      ],
    );
    await tester.runAsync(
      () => fixture.repository.saveIdentity(
        fingerprint: 'test-xiamen-brt',
        identity: const CardArchiveIdentity(
          cardType: 'china_tunion',
          officialName: '厦门行程测试卡',
        ),
        sessionDataJson: snapshot.encode(),
        readAt: _readAt,
      ),
    );
    await tester.openLoadedWallet();
    await tester.tapAndLoad(find.text('厦门行程测试卡'));

    final controller = tester.gallery;
    final trips = controller.ledger(controller.selectedCard);
    expect(trips, hasLength(1));
    final trip = trips.single;
    expect(trip['kind'], 'bus');
    expect(trip['entryLineCity'], {'system': 'tu', 'code': '3930'});
    final ticket = find.byKey(const ValueKey('trip-one-way'));
    await tester.scrollGalleryTo(ticket, 200);
    await tester.pumpAndSettle();
    final badge = find.descendant(
      of: ticket,
      matching: find.byKey(const ValueKey('trip-entry-line-badge')),
    );
    final icon = find.descendant(of: badge, matching: find.byType(SvgPicture));
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      controller.update(() => controller.themeMode = theme);
      await tester.pumpAndSettle();
      expect(icon, findsOneWidget);
      expect(
        Theme.of(tester.element(icon)).brightness,
        theme == ThemeMode.dark ? Brightness.dark : Brightness.light,
      );
      final svg = tester.widget<SvgPicture>(icon);
      expect(svg.bytesLoader, isA<SvgBytesLoader>());
      expect(tester.getSize(icon).height, closeTo(24, .1));
      expect(tester.getSize(icon).width, closeTo(48, .1));
    }
    _expectIn(ticket, find.text('第一码头'));
    _expectIn(ticket, find.text('BRT'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('哈尔滨卡卡片详情显示 CU 镜像核实的站点，保留未知方向', (tester) async {
    final fixture = await _showGallery(tester);
    final view = await scanHarbinMirrorLedger();
    final trip = view.analysis!.trips.first;
    expect(trip.rideStatusName, isNull);
    expect(trip.stationLabel, '上海火车站');
    fixture.app.archive.stage(view, 'harbin-mirror', _readAt, const []);
    await tester.runAsync(fixture.app.archive.autoSave);
    await tester.openLoadedWallet();
    final saved = (await tester.savedCards(fixture.repository))!.single;
    await tester.tapAndLoad(find.text(saved.displayName));
    final controller = tester.gallery;
    final row = controller.ledger(controller.selectedCard).first;
    expect(row['kind'], 'rail');
    expect(row['oneWay'], isTrue);
    expect(row['exitTime'], isNull);
    _expectIn(
      find.byKey(const ValueKey('trip-one-way')).first,
      find.text('上海火车站'),
    );
    await _unmount(tester);
  });

  testWidgets('杭州双应用只显示一次相同的消费与充值，并保留独立流水', (tester) async {
    // The two ledgers have different windows. Both contain the latest
    // debits, while the CU recharge is stored separately in SFI 0x1A.
    // All identities, terminals and dates in this replay are synthetic.
    const debit = '0165000000000001C20912345600000120240504123000';
    const zero = '0164000000000000000912345600000120240504113000';
    const credit = '0009000000000013880200000000000120240503100000';
    const earlierCredit = '0008000000000013880200000000000120240502100000';
    // Only the counter differs from the TU zero-fare record.
    const cuOnlyZero = '015C000000000000000912345600000120240504113000';
    final files = {
      ('tu', 0xC4): [debit, zero, credit],
      ('cu', 0xC4): [debit, zero, cuOnlyZero],
      ('cu', 0xD4): [credit, earlierCredit],
    };
    var wallet = '';
    final reader = _Reader(
      _CardKind.tu,
      replayApdu: (frame) async {
        final command = LocalHex.bytesToHex(frame);
        if (frame[1] == 0xA4) {
          final aid = frame.skip(5).take(frame[4]).toList();
          wallet = switch (LocalHex.bytesToHex(aid)) {
            'A000000632010105' => 'tu',
            'A00000000386980701' => 'cu',
            _ => '',
          };
          if (wallet.isNotEmpty) {
            return _Reader._ok([
              0x6F,
              aid.length + 2,
              0x84,
              aid.length,
              ...aid,
            ]);
          }
          return listEquals(aid, [0x3F, 0]) ? _Reader._ok([]) : [0x6A, 0x82];
        }
        if (wallet.isEmpty) return [0x6A, 0x82];
        if (command == '805C000204') return _Reader._ok([0, 0, 0x20, 0x08]);
        if (frame[1] == 0xB0 && frame[2] == 0x95) {
          return _Reader._ok(
            LocalHex.hexToBytes(
              wallet == 'tu'
                  ? '01663310FFFFFFFF01010310488010000000000120240101203012310000'
                  : '847531000000000001023100000000000000000120240101203012310000',
            ),
          );
        }
        if (wallet == 'tu' && frame[1] == 0xB0 && frame[2] == 0x97) {
          return _Reader._ok([
            0,
            0,
            1,
            0x56,
            0x33,
            0,
            0x33,
            0x10,
            ...List.filled(52, 0),
          ]);
        }
        if (frame[1] == 0xB2) {
          final rows = files[(wallet, frame[3])];
          final index = frame[2] - 1;
          if (rows != null && index >= 0 && index < rows.length) {
            return _Reader._ok(LocalHex.hexToBytes(rows[index]));
          }
        }
        return [0x6A, 0x83];
      },
    );
    final fixture = await _showGallery(tester, reader: reader);
    await _read(tester, '开始读取', saveNew: true);
    expect(
      fixture.app.applications
          .where((app) => app.confirmed)
          .map((app) => app.appId),
      containsAll(['tu', 'cu']),
    );
    await _navigate(tester, 'trips');
    final controller = tester.gallery;
    void checkRows(List<GalleryRecord> rows) {
      expect(
        rows.map(
          (row) =>
              (row['isoDate'], (row['amount'] as String).replaceAll(' ', '')),
        ),
        unorderedEquals([
          ('2024-05-04', '-¥4.50'),
          ('2024-05-04', '¥0.00'),
          ('2024-05-04', '-¥0.00'),
          ('2024-05-03', '+¥50.00'),
          ('2024-05-02', '+¥50.00'),
        ]),
      );
    }

    checkRows(controller.trips);
    await _navigate(tester, 'cards');
    final saved = (await tester.savedCards(fixture.repository))!.single;
    await tester.tapAndLoad(find.text(saved.displayName));
    checkRows(controller.ledger(controller.selectedCard));
    await _unmount(tester);
  });

  testWidgets(
    'Shanghai TU/CU mirrors and CU-only older recharges appear once',
    (tester) async {
      final fixture = await _showGallery(
        tester,
        reader: _ShanghaiWalletReader(),
      );
      await _read(tester, '开始读取', saveNew: true);
      await _navigate(tester, 'trips');
      final controller = tester.gallery;
      void checkRecords(List<GalleryRecord> rows) {
        String amount(GalleryRecord row) =>
            (row['amount'] as String).replaceAll(' ', '');
        final credits = rows.where((row) => row['kind'] == 'recharge');
        expect(credits.map((row) => (row['isoDate'], amount(row))), [
          ('2024-05-04', '+¥20.00'),
          ('2024-05-03', '+¥50.00'),
          ('2024-05-02', '+¥20.00'),
          ('2024-05-01', '+¥10.00'),
        ]);
        expect(credits.map((row) => row['title']), everyElement('充值'));
        expect(rows.where((row) => row['kind'] != 'recharge').map(amount), [
          '-¥4.00',
        ]);
        expect(rows.map((row) => row['isoDate']), [
          '2024-05-04',
          '2024-05-04',
          '2024-05-03',
          '2024-05-02',
          '2024-05-01',
        ]);
      }

      checkRecords(controller.trips);
      await _navigate(tester, 'home');
      fixture.native.readAt = _readAt.add(const Duration(minutes: 1));
      await _read(tester, '再次读取');
      expect(fixture.native.discoveries, 2);
      checkRecords(controller.trips);
      await tester.openLoadedWallet();
      final saved = (await tester.savedCards(fixture.repository))!.single;
      await tester.tapAndLoad(find.text(saved.displayName));
      checkRecords(controller.ledger(controller.selectedCard));

      final liveRecords = controller.trips;
      fixture.app.recoveredCapture = RecoveryCapture(
        readAt: _readAt,
        summary: {'cardName': saved.displayName},
        frames: const [],
        snapshotJson: saved.sessionDataJson,
      );
      await tester.toggleAutoSave(fixture.app);
      expect(identical(controller.trips, liveRecords), isFalse);
      checkRecords(controller.trips);
      await _unmount(tester);
    },
  );

  testWidgets(
    'skipping a saved card keeps its new recharge in the current read',
    (tester) async {
      final fixture = await _showGallery(tester);
      final app = fixture.app;
      final previous = _Reader._transaction.toList()..[9] = 0x02;
      fixture.native.transactions = [previous];
      await _read(tester, '开始读取', saveNew: true);
      await _settleIo(tester);
      final saved = (await tester.savedCards(app.cardRepository))!.single;
      await app.setArchiveConflictPolicy(ArchiveConflictPolicy.skip);

      final next = previous.toList()
        ..[1] = 2
        ..setRange(7, 9, [0x13, 0x88])
        ..[19] = 2;
      fixture.native.transactions = [next, previous];
      fixture.native.readAt = _readAt.add(const Duration(minutes: 1));
      await _read(tester, '再次读取');
      await _settleIo(tester);
      expect(fixture.native.discoveries, 2);
      expect(app.pendingCardSave, isNull);
      final existing = (await tester.savedCards(app.cardRepository))!.single;
      expect(existing.sessionDataJson, saved.sessionDataJson);
      expect(find.text('已跳过'), findsOneWidget);
      expect(find.text('保存卡片'), findsNothing);
      expect(find.text('再次读取'), findsOneWidget);

      await _navigate(tester, 'trips');
      final controller = tester.gallery;
      List<String> credits(List<GalleryRecord> rows) => [
        for (final row in rows)
          if (row['kind'] == 'recharge')
            (row['amount'] as String).replaceAll(' ', ''),
      ];
      expect(credits(controller.trips), ['+¥50.00', '+¥10.00']);
      await tester.openLoadedWallet();
      await tester.tapAndLoad(find.text(saved.displayName));
      expect(credits(controller.ledger(controller.selectedCard)), ['+¥10.00']);
      await _unmount(tester);
    },
  );

  testWidgets('2.x keeps a wallet recharge between its adjacent transactions', (
    tester,
  ) async {
    final fixture = await _showGallery(tester);
    // The wallet stores the newest record first. All three share a minute.
    List<int> transaction(int sequence, int type, int seconds) =>
        _Reader._transaction.toList()
          ..[1] = sequence
          ..[9] = type
          ..[22] = seconds;
    fixture.native.transactions = [
      transaction(3, 0x06, 3),
      transaction(2, 0x02, 2),
      transaction(1, 0x06, 1),
    ];
    await _read(tester, '开始读取', saveNew: true);
    await _navigate(tester, 'trips');
    expect(find.text('充值'), findsOneWidget);
    final credit = find.text('+¥ 10.00');
    expect(credit, findsOneWidget);
    expect(find.text('公交'), findsNothing);
    expect(find.byIcon(Icons.directions_bus_outlined), findsNothing);
    final controller = tester.gallery;
    expect(controller.trips.map((record) => record['kind']), [
      'other',
      'recharge',
      'other',
    ]);
    expect(controller.trips.map((record) => record['time']), [
      '08:30:03',
      '08:30:02',
      '08:30:01',
    ]);
    await tester.tapAndSettle(find.text('全部方式'));
    await tester.tapKeyAndSettle(const ValueKey('menu-option-充值'));
    expect(controller.filteredTrips, hasLength(1));
    await tester.tapAndSettle(credit);
    _expectLabels(['交易类型', '08:30:02']);
    expect(find.text('交通方式'), findsNothing);
    controller.back();
    await tester.pumpAndSettle();
    await tester.openLoadedWallet();
    final saved = (await tester.savedCards(fixture.repository))!.single;
    await tester.tapAndLoad(find.text(saved.displayName));
    expect(find.text('充值'), findsOneWidget);
    expect(credit, findsOneWidget);
    expect(find.text('公交'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('天府通单条超限时钟不妨碍卡包与年度足迹读取其余乘车', (tester) async {
    final fixture = await _showGallery(
      tester,
      reader: _TftReader.partial(_CardKind.tu, _TftFragment.debit),
      now: () => DateTime(2026, 12, 14),
    );
    await _read(tester, '开始读取');
    final capture = fixture.app.pendingCardSave!;
    final snapshot = jsonDecode(capture.sessionDataJson!) as Map;
    final app = (snapshot['applicationEvidence'] as List)
        .whereType<Map>()
        .singleWhere((e) => e['appId'] == 'tft');
    final rides = (app['payload']['records'] as List)
        .whereType<Map>()
        .where((r) => r['type'] == 2)
        .toList();
    expect(rides, hasLength(2));
    // Restore a valid Chengdu ride and a legacy clock at DateTime's limit.
    for (final ride in rides) {
      ride['terminalCarrier'] = 1;
      ride['cityCode'] = 6100;
      ride['utc'] = true;
    }
    rides.first['timestamp'] = 8640000000000000;
    rides.last['timestamp'] = DateTime.utc(
      2026,
      11,
      30,
      17,
    ).millisecondsSinceEpoch;
    final repo = fixture.repository;
    await tester.runAsync(
      () => repo.saveIdentity(
        identity: capture.identity,
        fingerprint: capture.fingerprint,
        sessionDataJson: jsonEncode(snapshot),
        readAt: capture.readAt,
      ),
    );
    final saved = (await tester.savedCards(repo))!.single;
    final history = await tester.runAsync(
      () => ArchiveHistory(repo).load(saved.id),
    );
    expect(history!.localCardRecords, hasLength(2));
    await _awaitStoredView(tester, repo.db, saved.id);
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForAnnualTicket('单条异常日期不能中断年度足迹');
    await tester.pumpAndSettle();
    expect(find.text('12 月乘车最多，共 1 趟'), findsOneWidget);
    expect(find.text('2026 年'), findsOneWidget);
    expect(
      (await tester.savedCards(repo))!.single.sessionDataJson,
      saved.sessionDataJson,
    );
    await _unmount(tester);
  });

  testWidgets('北京互通卡跨年乘车按卡内日期归入新年，明细日期一致', (tester) async {
    final fixture = await _showGallery(tester, now: () => DateTime(2026, 1, 3));
    final capture = await beijingNewYearSnapshot();
    await tester.runAsync(
      () => fixture.repository.saveIdentity(
        fingerprint: 'test:local-new-year',
        identity: const CardArchiveIdentity(cardType: CardTypes.localCard),
        sessionDataJson: capture.encode(),
        readAt: DateTime(2026, 1, 2),
      ),
    );
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForAnnualTicket('北京互通卡应依卡内日历归年');
    await tester.pumpAndSettle();
    expect(find.text('2026 年'), findsOneWidget);
    expect(find.text('1 月乘车最多，共 1 趟'), findsOneWidget);
    final all = find.byKey(const ValueKey('annual-all-trips'));
    await tester.reveal(all);
    await tester.tapAndSettle(all);
    expect(find.text('1月1日'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('年度足迹核对北京互通卡的消费类型，排除未知交易和充值', (tester) async {
    final fixture = await _showGallery(
      tester,
      now: () => DateTime(2026, 12, 31),
    );
    for (final primary in [true, false]) {
      final capture = await beijingWalletSnapshot([
        (20, 0x7f),
        (19, 0x09),
        (18, 0x06),
        (17, 0x02),
      ], primary: primary);
      await tester.runAsync(
        () => fixture.repository.saveIdentity(
          fingerprint: 'test:local-$primary',
          identity: const CardArchiveIdentity(cardType: CardTypes.localCard),
          sessionDataJson: capture.encode(),
          readAt: DateTime(2026, 10, 21, 13),
        ),
      );
    }
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForAnnualTicket('北京互通卡的主钱包和附属钱包均应核对消费类型');
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.textContaining('轨道交通 ')).data, '轨道交通 4 趟');
    await _unmount(tester);
  });

  testWidgets('年度足迹只计 Suica 乘车，不计公交终端的取消、发卡和购票', (tester) async {
    final fixture = await _showGallery(
      tester,
      kind: _CardKind.suica,
      now: () => DateTime(2026, 12, 31),
    );
    final blocks = [
      (0x16, 0x01),
      (0x16, 0x13),
      (0x05, 0x0c),
      (0x35, 0x0d),
      (0x36, 0x0f),
      (0x05, 0x1b),
      (0x05, 0x1d),
      (0x05, 0x33),
      (0x35, 0x07),
      (0x36, 0x11),
      (0x05, 0x23),
      (0x05, 0x1f),
      (0x05, 0x46),
    ];
    fixture.native.suicaBlocks = [
      for (final (index, (terminal, process)) in blocks.indexed)
        _Reader._suicaBlock.toList()
          ..[0] = terminal
          ..[1] = process
          ..[14] = blocks.length - index,
    ];
    await _read(tester, '开始读取', saveNew: true);
    expect(tester.gallery.trips, hasLength(blocks.length));
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForAnnualTicket('Suica 已保存的履历应按处理码核对');
    await tester.pumpAndSettle();
    expect(find.text('轨道交通 2 趟'), findsOneWidget);
    expect(
      tester.widget<Text>(find.textContaining('公共汽电车 ')).data,
      '公共汽电车 5 趟',
    );
    expect(find.text('11 月乘车最多，共 7 趟'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('年度足迹排除 Suica 处理码或流水冲突，旧履历缺失处理码仍可核对', (tester) async {
    final source = await _showGallery(tester, kind: _CardKind.suica);
    source.native.suicaBlocks = [
      for (final (process, sequence) in [(0x33, 3), (0x1b, 2), (0x1d, 1)])
        _Reader._suicaBlock.toList()
          ..[0] = 0x05
          ..[1] = process
          ..[14] = sequence,
    ];
    await _read(tester, '开始读取', saveNew: true);
    final doc = (await tester.runAsync(
      () => source.repository.exportDocuments(),
    ))!.single;
    await _unmount(tester);
    final payload = jsonDecode(doc.batches.single.payloadJson);
    final records = payload['suica']['records'] as List;
    records[0]['details']['processCode'] = 0x1b;
    records[1]['details'].remove('processCode');
    records[2]['details'].remove('processCode');
    records[2]['details']['recordSequence'] = 7;
    final raw = jsonEncode(payload);
    final fixture = await _showGallery(
      tester,
      kind: _CardKind.suica,
      now: () => DateTime(2026, 12, 31),
    );
    await tester.runAsync(
      () => fixture.repository.importDocuments([
        doc.copyWith(
          card: doc.card.copyWith(sessionDataJson: Value(raw)),
          batches: [doc.batches.single.copyWith(payloadJson: raw)],
        ),
      ]),
    );
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForAnnualTicket('仍有一条处理码缺失、可核对原块的乘车');
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.textContaining('11 月乘车最多')).data,
      '11 月乘车最多，共 1 趟',
    );
    await _unmount(tester);
  });

  testWidgets('Suica 行程详情区分余额差和交易金额并说明来源', (tester) async {
    final fixture = await _showGallery(tester, kind: _CardKind.suica);
    fixture.native.suicaBlocks = [
      _Reader._suicaBlock.toList()
        ..[10] = 0x84
        ..[14] = 2,
      _Reader._suicaBlock,
    ];
    await _read(tester, '开始读取', saveNew: true);
    await _navigate(tester, 'trips');
    final controller = tester.gallery;
    final record = controller.trips.first;
    expect(record['amount'], '-JP￥100');
    controller.showOverlay(GalleryOverlay.trip, trip: record);
    await tester.pumpAndSettle();
    Finder field(String label) =>
        find.byKey(ValueKey('trip-detail-field-$label'));
    expect(field('交易金额'), findsNothing);
    _expectIn(field('余额差'), find.text('-JP￥100'));
    expect(find.textContaining('不保证等同单笔票价'), findsOneWidget);
    _expectIn(field('交易后余额'), find.text('JP￥900'));
    await _unmount(tester);
  });

  testWidgets('2.x preserves mixed-precision Suica block order', (
    tester,
  ) async {
    final fixture = await _showGallery(tester, kind: _CardKind.suica);
    fixture.native.suicaBlocks = [
      _Reader._suicaBlock.toList()
        ..[1] = 0x02
        ..[14] = 2,
      _Reader._suicaBlock.toList()
        ..[1] = 0x46
        ..[6] = 0x49
        ..[7] = 0xE0,
    ];
    await _read(tester, '开始读取', saveNew: true);
    await _navigate(tester, 'trips');
    final records = tester.gallery.trips;
    expect(records, hasLength(2));
    final record = records.first;
    expect(record['kind'], 'recharge');
    expect(record['isoDate'], isNotNull);
    expect(record['time'], '时刻未记录');
    expect(record.containsKey('entryTime'), isFalse);
    expect(records.last['time'], '09:15');
    expect(records.last['isoDate'], record['isoDate']);
    expect(find.text('充值'), findsOneWidget);
    expect(find.text('00:00'), findsNothing);
    final app = fixture.app;
    Future<String> roundTrip() async {
      await app.archiveTransfer.export(options: ArchiveExportOptions());
      final preview = (await app.archiveTransfer.pickImport())!;
      await app.archiveTransfer.confirmImport(preview);
      final cards = await app.cardRepository.getAllCards();
      return cards.singleWhere((c) => c.cardType == CardTypes.importedJson).id;
    }

    String? importedId;
    unawaited(roundTrip().then((id) => importedId = id));
    await tester.waitUntil(() => importedId != null, '已保存的 Suica 应支持默认字段导出及导回');
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(ValueKey('wallet-card-$importedId'));
    final live = tester.gallery;
    final imported = live.ledger(live.selectedCard);
    expect(imported, hasLength(2));
    expect(imported.first['kind'], 'recharge');
    expect(imported.first['isoDate'], record['isoDate']);
    expect(imported.last['time'], '09:15');
    await _unmount(tester);
  });

  for (final (year, expected) in [(0x28, '2028-02-29'), (0x29, null)]) {
    testWidgets('CU 主应用只保存有效的闰日：20${year.toRadixString(16)}', (tester) async {
      final reader = _Reader(_CardKind.cu)
        ..cuPublic = (_Reader._cuPublic.toList()
          ..setRange(24, 28, [0x20, year, 0x02, 0x29]));
      final fixture = await _showGallery(
        tester,
        kind: _CardKind.cu,
        reader: reader,
      );
      await _read(tester, '开始读取', saveNew: true);
      expect(fixture.app.parsedCard?.parserId, CardParserIds.cityUnion);
      expect(
        fixture.app.parsedCard?.info.expireDate,
        expected == null ? isNull : DateTime(2028, 2, 29),
      );
      final saved = (await tester.savedCards(fixture.repository))!.single;
      final snapshot = CardSessionSnapshot.decode(saved.sessionDataJson!)!;
      expect(snapshot.extensions['cardExpiryDate'], expected);
      await _unmount(tester);
    });
  }

  testWidgets('字段导回的越界时间不参与排序，详情保留原字段', (tester) async {
    final fixture = await _showGallery(tester);
    const id = 'invalid-field-clock';
    const times = [
      '2026-02-30T22:00:00',
      '2026-04-30T25:00:00',
      '2026-04-30T12:00:00+14:15',
      '2026-04-30T08:20:00+08:00',
      '2026-04-30',
      '07:30',
    ];
    await tester.runAsync(
      () => fixture.repository.importDocuments([
        CardArchiveDocument(
          card: const SavedCard(
            id: id,
            cardFingerprint: 'synthetic-field-clock',
            cardType: CardTypes.importedJson,
            identificationSource: 'fields',
            createdAt: 1,
            updatedAt: 1,
          ),
          batches: const [],
          fieldObservationTimes: const {},
          importedRecords: [
            for (final time in times) {'time': time, 'record_type': '消费'},
          ],
        ),
      ]),
    );
    await _navigate(tester, 'cards');
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
    final live = tester.gallery;
    final rows = live.ledger(live.selectedCard);
    expect(rows.map((r) => r['fieldJson']['time']), [
      times[3],
      times[1],
      times[2],
      times[4],
      times[5],
      times[0],
    ]);
    expect(rows.first['time'], '08:20:00+08:00');
    expect(rows.skip(1).map((r) => r['time']), [
      '未记录',
      '未记录',
      '未记录',
      '07:30',
      '未记录',
    ]);
    expect(rows.take(4).map((r) => r['isoDate']), everyElement('2026-04-30'));
    expect(rows.last['isoDate'], isNull);
    await _unmount(tester);
  });

  testWidgets('字段导回的旧 TU 时间戳不当作卡内日期，保留时间依据', (tester) async {
    final app = (await _showGallery(tester)).app;
    final card = _journeyCard('legacy-time', 0, numberSuffix: 1, credits: 2);
    final data = jsonDecode(card.batches.single.payloadJson);
    data['context'].remove('timeZoneOffsetMinutes');
    final time = DateTime.utc(2026, 11, 30, 16, 30);
    data['trips'][0].remove('capturedTimes');
    data['trips'][0]['time'] = time.millisecondsSinceEpoch;
    final payload = jsonEncode(data);
    final importedId = await tester.runAsync(() async {
      await app.cardRepository.importDocuments([_withPayload(card, payload)]);
      await app.archiveTransfer.export(options: ArchiveExportOptions());
      final preview = (await app.archiveTransfer.pickImport())!;
      await app.archiveTransfer.confirmImport(preview);
      return (await app.cardRepository.getAllCards())
          .singleWhere((c) => c.cardType == CardTypes.importedJson)
          .id;
    });
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(ValueKey('wallet-card-$importedId'));
    final live = tester.gallery;
    final rows = live.ledger(live.selectedCard);
    expect(rows.map((row) => row['isoDate']), ['2026-10-01', null]);
    expect(rows.last['date'], '日期未记录');
    expect(rows.last['time'], '未记录');
    expect(rows.last['fieldJson']['time'], time.toIso8601String());
    expect(rows.last['fieldJson']['time_basis'], 'stored_epoch_unverified');
    await _unmount(tester);
  });

  testWidgets('卡包旧时间戳保留 UTC 证据，不从说明文字推测交易日期', (tester) async {
    final fixture = await _showGallery(tester);
    final card = _journeyCard('epoch-test', 0, numberSuffix: 1, credits: 2);
    final data = jsonDecode(card.batches.single.payloadJson);
    data['context'].remove('timeZoneOffsetMinutes');
    final time = DateTime.utc(2026, 11, 30, 16, 30);
    data['trips'][0].remove('capturedTimes');
    data['trips'][0]['time'] = time.millisecondsSinceEpoch;
    final payload = jsonEncode(data);
    await tester.runAsync(
      () => fixture.repository.importDocuments([_withPayload(card, payload)]),
    );
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-epoch-test'));
    final live = tester.gallery;
    final rows = live.ledger(live.selectedCard);
    expect(rows.map((row) => row['isoDate']), ['2026-10-01', null]);
    expect(rows.last['date'], '日期未记录');
    expect(rows.last['time'], '未记录');
    expect(rows.last['events'].single['time'], contains('16:30:00 UTC'));
    expect(rows.last['events'].single['time'], contains('时区未知'));
    await _unmount(tester);
  });

  testWidgets('升级前漏记日期的交通联合扣款，首次打开详情即可按月统计', (tester) async {
    final db = testDatabase();
    final fixture = await _showGallery(
      tester,
      database: db,
      now: () => DateTime(2026, 4, 30),
    );
    const id = 'wallet-day-only';
    final card = _journeyCard(id, 0, numberSuffix: 2, credits: 1);
    final snapshot = jsonDecode(card.batches.single.payloadJson);
    final trip = (snapshot['trips'] as List).single;
    trip['typeName'] = '消费';
    trip['consume'] = true;
    trip['amountFen'] = 325;
    trip['capturedTimes']['time']['civil'] = '2026-04-30T25:00:00';
    await tester.runAsync(
      () => fixture.repository.importDocuments([
        // Large archives go straight to the persisted detail after restart.
        _withPayload(card, jsonEncode(snapshot)).copyWith(
          extensions: {'opaque': 'x' * (256 * 1024)},
        ),
      ]),
    );
    await _awaitStoredView(tester, db, id);
    final index = fixture.repository.displayIndex;
    final entry = (await tester.runAsync(() => index.read(id)))!;
    final pages = ArchiveProjectionPages.open(entry.body);
    final writer = ArchiveProjectionWriter();
    final records = pages.rows('records', (e) => e);
    writer.add('records', records.length, (i) => records[i]);
    final oldDebit = pages.rows('debits0', (e) => e as List).single.toList();
    oldDebit[0] = Map.of(oldDebit[0] as Map)..remove('isoDate');
    oldDebit[1] = null;
    writer.add('debits0', 1, (_) => oldDebit);
    final old = writer.finish({
      ...pages.metadata,
      'undatedCount': 1,
      'datedTotal': 0,
      'daily': [],
      'dayGroups': [],
    });
    await tester.runAsync(
      () => db.customStatement(
        'UPDATE archive_display_index SET format=11,body=? WHERE card_id=?',
        [old, id],
      ),
    );
    tester.binding.handleMemoryPressure();
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
    await tester.tapAndSettle(find.text('消费统计'));
    await tester.tapAndSettle(find.text('本月'));
    expect(find.textContaining('3.25'), findsWidgets);
    expect(find.textContaining('25:00'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('卡包不会把档案中的二月三十日和越界时钟自动推到另一天', (tester) async {
    final fixture = await _showGallery(tester);
    final card = _journeyCard('clock-test', 0, numberSuffix: 1, credits: 4);
    final data = jsonDecode(card.batches.single.payloadJson);
    final trips = data['trips'] as List;
    trips[0]['capturedTimes']['time']['civil'] = '2026-02-30T08:30:00';
    trips[1]['capturedTimes']['time']['civil'] = '2026-04-30T25:00:00';
    trips[2]['capturedTimes']['time']['civil'] = '2024-02-29T23:59:00';
    trips[3]['capturedTimes']['time']['civil'] = '2026-04-30T23:59:00';
    final payload = jsonEncode(data);
    await tester.runAsync(
      () => fixture.repository.importDocuments([_withPayload(card, payload)]),
    );
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-clock-test'));
    final live = tester.gallery;
    final ledger = live.ledger(live.selectedCard);
    expect(ledger.map((row) => row['isoDate']), [
      '2026-04-30',
      '2026-04-30',
      '2024-02-29',
      null,
    ]);
    expect(ledger.first['time'], contains('23:59'));
    expect(ledger[1]['time'], '时刻未记录');
    expect(ledger[1]['events'].single['time'], contains('25:00:00'));
    expect(ledger.last['time'], '未记录');
    expect(ledger.last['date'], '日期未记录');
    final docs = await tester.runAsync(
      () => fixture.repository.exportDocuments(),
    );
    expect(docs!.single.batches.single.payloadJson, payload);
    await _unmount(tester);
  });

  testWidgets('城市一卡通单笔消费在行程和卡包详情保留受理地区', (tester) async {
    final fixture = await _showGallery(tester, kind: _CardKind.cu);
    fixture.native.transactions = [
      _Reader._transaction.toList()
        ..setRange(10, 16, [0x51, 0x80, 0x20, 0, 0, 1]),
    ];
    await _read(tester, '开始读取', saveNew: true);
    await _navigate(tester, 'trips');
    final controller = tester.gallery;
    final card = (await tester.savedCards(fixture.repository))!.single;
    for (final fromArchive in [false, true]) {
      if (fromArchive) {
        await _navigate(tester, 'cards');
        await tester.tapKeyAndLoad(ValueKey('wallet-card-${card.id}'));
      }
      final row = fromArchive
          ? controller.ledger(controller.selectedCard).single
          : controller.trips.single;
      expect(row['city'], '地区 5180');
      controller.showOverlay(GalleryOverlay.trip, trip: row);
      await tester.pumpAndSettle();
      _expectIn(
        find.byKey(const ValueKey('trip-detail-field-受理城市')),
        find.text('地区 5180'),
      );
      controller.back();
      await tester.pumpAndSettle();
    }
    await _unmount(tester);
  });

  testWidgets('城市一卡通旧流水缺少金额精度，卡包不按人民币分推算票价', (tester) async {
    final fixture = await _showGallery(tester, kind: _CardKind.cu);
    fixture.native.cuRecharge = _Reader._transaction.toList()..[9] = 0x02;
    await _read(tester, '开始读取');
    final capture = fixture.app.pendingCardSave!;
    final data = jsonDecode(capture.sessionDataJson!) as Map;
    data['context'].remove('minorUnitDigits');
    final repo = fixture.repository;
    await tester.runAsync(
      () => repo.saveIdentity(
        fingerprint: 'legacy-cu',
        identity: capture.identity,
        sessionDataJson: jsonEncode(data),
        readAt: capture.readAt,
      ),
    );
    final card = (await tester.savedCards(repo))!.single;
    await _navigate(tester, 'cards');
    await tester.tapKeyAndLoad(ValueKey('wallet-card-${card.id}'));
    final live = tester.gallery;
    final rows = live.ledger(live.selectedCard);
    final row = rows.singleWhere((record) => record['kind'] == 'recharge');
    expect(row['amount'], '金额未知');
    expect(row['events'].single['amount'], '金额未知');
    expect(row['infoFields'], contains(equals(['金额四字节原始值', '1000'])));
    await _unmount(tester);
  });

  testWidgets('2.x retains a CU recharge date when the card clock is invalid', (
    tester,
  ) async {
    final fixture = await _showGallery(tester, kind: _CardKind.cu);
    fixture.native.cuRecharge = _Reader._transaction.toList()
      ..[9] = 0x02
      ..[20] = 0xFF;
    await _read(tester, '开始读取', saveNew: true);
    await _navigate(tester, 'trips');
    final record = tester.gallery.trips.singleWhere(
      (row) => row['kind'] == 'recharge',
    );
    expect(record['isoDate'], '2024-05-01');
    expect(record['time'], '交易时间未知');
    expect(record.containsKey('entryTime'), isFalse);
    expect(record.containsKey('exitTime'), isFalse);
    await _unmount(tester);
  });

  testWidgets(
    'Shanghai card numbers appear on faces and stay out of the wallet row',
    (tester) async {
      final fixture = await _showGallery(
        tester,
        reader: _ShanghaiWalletReader(),
      );
      await _read(tester, '开始读取', saveNew: true);
      final current = tester.gallery.current;
      final numbers = current.applicationNumbers;
      expect(numbers.keys.take(2), ['TU', 'CU']);
      const displayedNumbers = '3104 7700 0000 0000 001\nCU 4328 6773 214';
      expect(find.text(displayedNumbers), findsOneWidget);
      await _navigate(tester, 'expert');
      await tester.tapAndSettle(find.text('信息获取'));
      expect(find.text('逐应用探测'), findsOneWidget);
      expect(find.text('查看记录原码'), findsWidgets);
      expect(
        tester.getTopLeft(find.text('TU 卡号')).dy,
        lessThan(tester.getTopLeft(find.text('CU 卡号')).dy),
      );
      for (final number in numbers.values) {
        expect(find.text(number), findsWidgets);
      }

      await tester.openLoadedWallet();
      final saved = (await tester.savedCards(fixture.repository))!.single;
      final walletCard = find.byKey(ValueKey('wallet-card-${saved.id}'));
      _expectIn(
        walletCard,
        find.textContaining(RegExp(r'3104 ?7700|4328 ?6773')),
        findsNothing,
      );
      final row = tester.getRect(walletCard);
      await tester.swipeWalletRow(row);
      await tester.tapKeyAndSettle(ValueKey('wallet-face-${saved.id}'));
      expect(find.text(displayedNumbers), findsOneWidget);
      await tester.tapAndSettle(find.byTooltip('关闭').last);
      await tester.tapAndLoad(find.text(saved.displayName));
      expect(find.text(displayedNumbers), findsOneWidget);
      await tester.tapAndSettle(find.text('卡片信息'));
      _expectLabels(['TU 卡号', 'CU 卡号']);
      await tester.reveal(find.text('协议'));
      _expectLabels(['逐应用探测', '查看记录原码'], findsNothing);
      await _unmount(tester);
    },
  );

  testWidgets('卡包追溯早期余额时不在界面线程展开完整档案', (tester) async {
    _size(tester);
    final repo = _ObservedPreviewRepository(testDatabase());
    final app = _ObservedDetailApp(repo);
    addTearDown(app.dispose);
    final preferences = _memoryPreferences();
    const id = 'partial-wallet-preview';
    final earlier = CardSessionSnapshot(
      context: const ArchiveContext(
        currencyCode: 'CNY',
        minorUnitDigits: 2,
        observedFields: {'balanceFen': true},
      ),
      extensions: {
        'observations': {'balanceFen': 2345, 'currencyCode': 'CNY'},
        'syntheticEvidence': '0' * (80 * 1024),
      },
    ).encode();
    final latest = const CardSessionSnapshot(
      context: ArchiveContext(
        currencyCode: 'CNY',
        minorUnitDigits: 2,
        observedFields: {'balanceFen': false},
      ),
    ).encode();
    await tester.runAsync(() async {
      await app.init();
      await repo.importDocuments([
        CardArchiveDocument(
          card: SavedCard(
            id: id,
            cardFingerprint: id,
            cardType: CardTypes.chinaTunion,
            identificationSource: 'unknown',
            createdAt: 1,
            updatedAt: 2,
            lastReadAt: 2,
            balanceFen: 2345,
            currencyCode: 'CNY',
            sessionDataJson: latest,
          ),
          batches: [
            for (final (at, payload) in [(1, earlier), (2, latest)])
              CardReadBatch(
                id: '$id-$at',
                cardId: id,
                cardFingerprint: id,
                readAt: at,
                parseVersion: 1,
                payloadJson: payload,
              ),
          ],
          fieldObservationTimes: const {},
        ),
      ]);
    });
    await tester.pumpWidget(GalleryApp(liveApp: app, preferences: preferences));
    await _settleIo(tester);
    await _navigate(tester, 'cards');
    await tester.waitForText('23.45', '沿用上次已核实的余额');
    expect(repo.materializedRows, 0);
    expect(tester.gallery.liveLedgers, isEmpty);
    await _unmount(tester);
  });

  testWidgets('冷启动卡包按同次逐应用结果同时展示 TU 和 CU 标志', (tester) async {
    final database = testDatabase();
    final source = await _showGallery(
      tester,
      database: database,
      reader: _Reader(
        _CardKind.tu,
        replayApdu: qingdaoMetroReplay(withExitClock: true),
      ),
    );
    await _read(tester, '开始读取', saveNew: true);
    final repo = source.app.cardRepository;
    final saved = (await tester.savedCards(repo))!.single;
    final observed = source.app.applications
        .where((app) => app.confirmed)
        .toList();
    expect(observed.map((app) => app.appId), containsAll(['tu', 'cu']));
    await _unmount(tester);
    final cold = await _showGallery(tester, database: database);
    await tester.openLoadedWallet();
    for (final badge in ['tunion', 'cu']) {
      _expectKey(ValueKey('wallet-$badge-${saved.id}'));
    }
    final preview = await tester.runAsync(() => repo.walletPreview(saved.id));
    final evidence =
        preview!.card.sessionSnapshot!.extensions['applicationEvidence'];
    expect(
      ApplicationEvidence.parseList(evidence)
          .where((app) => app.confirmed)
          .map((app) => (app.appId, app.cardNumber)),
      observed.map((app) => (app.appId, app.cardNumber)),
    );
    expect(cold.native.discoveries, 0);
    expect((await tester.savedCards(repo))!.single, saved);
    await _unmount(tester);
  });

  testWidgets('冷启动卡包使用本次观察的标志，卡面保留早期批次中的副应用卡号', (tester) async {
    final fixture = await _showGallery(tester);
    final repo = fixture.repository;
    const id = 'mixed-history';
    const tu = '3104770000000000001';
    const cu = '43286773214';
    String snapshot(String application, String number) => CardSessionSnapshot(
      context: const ArchiveContext(
        currencyCode: 'CNY',
        minorUnitDigits: 2,
        observedFields: {'balanceFen': true},
      ),
      extensions: {
        'observations': {'balanceFen': 2345, 'currencyCode': 'CNY'},
        'applicationEvidence': [
          ApplicationEvidence.succeeded(
            application,
            application,
            cardNumber: number,
          ).toJson(),
        ],
      },
    ).encode();
    final latest = snapshot('tu', tu);
    final icon = (await tester.runAsync(
      () => rootBundle.load('assets/icon/app_icon.png'),
    ))!;
    final artwork = icon.buffer.asUint8List(
      icon.offsetInBytes,
      icon.lengthInBytes,
    );
    await fixture.preferences.faceStore.write(
      id,
      GalleryFaceSnapshot(
        image: artwork,
        width: 512,
        height: 512,
        detail: const GalleryFaceCrop(),
        list: const GalleryFaceCrop(),
      ),
    );
    await tester.runAsync(
      () => repo.importDocuments([
        CardArchiveDocument(
          card: SavedCard(
            id: id,
            cardFingerprint: id,
            cardType: CardTypes.chinaTunion,
            identificationSource: 'unknown',
            createdAt: 1,
            updatedAt: 2,
            lastReadAt: 2,
            balanceFen: 2345,
            currencyCode: 'CNY',
            sessionDataJson: latest,
          ),
          batches: [
            for (final (at, payload) in [(1, snapshot('cu', cu)), (2, latest)])
              CardReadBatch(
                id: '$id-$at',
                cardId: id,
                cardFingerprint: id,
                readAt: at,
                parseVersion: 1,
                payloadJson: payload,
              ),
          ],
          fieldObservationTimes: const {},
        ),
      ]),
    );
    await tester.openLoadedWallet();
    final controller = tester.gallery;
    expect(controller.liveLedgers, isEmpty);
    final row = find.byKey(const ValueKey('wallet-card-$id'));
    expect(
      controller.savedCards.single.image,
      isNull,
      reason: 'archive index rows stay lightweight when their previews request an image',
    );
    _expectIn(
      row,
      find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image is MemoryImage &&
            identical((widget.image as MemoryImage).bytes, artwork),
      ),
    );
    _expectKey(const ValueKey('wallet-tunion-$id'));
    _expectKey(const ValueKey('wallet-cu-$id'), findsNothing);
    _expectIn(row, find.text('23.45'));
    final rect = tester.getRect(row);
    await tester.swipeWalletRow(rect);
    await tester.tapKeyAndLoad(const ValueKey('wallet-face-$id'));
    expect(controller.selectedCard.applicationNumbers, {'TU': tu, 'CU': cu});
    expect(
      find.text('3104 7700 0000 0000 001\nCU 4328 6773 214'),
      findsOneWidget,
    );
    await _unmount(tester);
  });

  testWidgets(
    'probing an imported TU card updates that archive and combines both ledgers',
    (tester) async {
      final fixture = await _showGallery(tester);
      final repository = fixture.repository;
      final imported = _tuReaderArchive();
      final id = imported.card.id;
      await tester.runAsync(() => repository.importDocuments([imported]));
      await _settleIo(tester);
      await _read(tester, '开始读取');
      await _settleIo(tester);

      final controller = tester.gallery;
      expect(fixture.app.applications.any((app) => app.confirmed), isTrue);
      expect(controller.trips.map((row) => row['isoDate']), [
        '2024-05-01',
        '2024-04-01',
      ]);
      expect(controller.trips.first['sources'], ['0x18 交易明细', 'TU-Reader 行旅录']);
      expect(
        controller.trips.first['tuReaderRaw'],
        toHex(_Reader._transaction),
      );
      await _navigate(tester, 'trips');
      await tester.tapAndSettle(find.text('全部来源'));
      await tester.tapKeyAndSettle(const ValueKey('menu-option-TU-Reader 行旅录'));
      expect(controller.filteredTrips, hasLength(2));
      await _navigate(tester, 'cards');
      await tester.tapKeyAndLoad(ValueKey('wallet-card-$id'));
      expect(controller.ledger(controller.selectedCard), controller.trips);

      expect(fixture.app.pendingCardSave, isNull);
      expect(fixture.app.archive.readDecision, ArchiveSaveResult.updated);
      final documents = (await tester.runAsync(repository.exportDocuments))!;
      final combined = documents.single;
      expect(combined.card.id, id);
      expect(combined.card.cardFingerprint, fixture.app.lastCardFingerprint);
      expect(combined.importedRecords, imported.importedRecords);
      expect(combined.cardExtensions, imported.cardExtensions);
      expect(combined.batches, hasLength(1));
      final history = (await tester.runAsync(
        () => ArchiveHistory(repository).load(id),
      ))!;
      final charges = projectArchiveRecords([history])
          .where((row) => row['amount'] != null);
      expect(charges, hasLength(2));
      expect(
        charges.map((row) => (row['time'] as String).substring(0, 10)).toSet(),
        {'2024-04-01', '2024-05-01'},
      );
      expect(controller.ledger(controller.selectedCard), hasLength(2));
      await _unmount(tester);
    },
  );

  testWidgets(
    'same TU card number from a different issuer keeps a separate ledger',
    (tester) async {
      final repository = (await _showGallery(tester)).repository;
      final imported = _tuReaderArchive(otherIssuer: true);
      await tester.runAsync(() => repository.importDocuments([imported]));
      await _settleIo(tester);
      await _read(tester, '开始读取', saveNew: true);
      await _settleIo(tester);

      final controller = tester.gallery;
      expect(controller.trips.single['sources'], ['0x18 交易明细']);
      final cards = (await tester.savedCards(repository))!;
      expect(cards, hasLength(2));
      expect(
        cards.singleWhere((card) => card.id == imported.card.id).lastReadAt,
        isNull,
      );
      await _unmount(tester);
    },
  );

  testWidgets('probing an imported CU card matches its non-BCD issuer bytes', (
    tester,
  ) async {
    final reader = _Reader(_CardKind.cu);
    final public = _Reader._cuPublic.toList()..[0] = 0xEA;
    reader.cuPublic = public;
    final repository = (await _showGallery(
      tester,
      kind: _CardKind.cu,
      reader: reader,
    )).repository;
    final imported = _tuReaderArchive(cuPublic: public);
    await tester.runAsync(() => repository.importDocuments([imported]));
    await _settleIo(tester);
    await _read(tester, '开始读取');
    await _settleIo(tester);

    final controller = tester.gallery;
    expect(controller.trips, hasLength(2));
    expect(controller.trips.first['sources'], contains('TU-Reader 行旅录'));
    expect(controller.trips.first['sources'], hasLength(2));
    final cards = (await tester.savedCards(repository))!;
    expect(cards.single.id, imported.card.id);
    await _unmount(tester);
  });

  testWidgets('字段卡关联行旅录再保存实卡，两个入口都保留原交易和消费', (tester) async {
    final repository = (await _showGallery(tester)).repository;
    final mixed = _tuReaderArchive(
      target: CardArchiveDocument(
        card: const SavedCard(
          id: 'field-with-import',
          cardFingerprint: 'json-import:field-with-import',
          cardType: CardTypes.importedJson,
          identificationSource: 'json_import',
          createdAt: 1,
          updatedAt: 1,
        ),
        batches: const [],
        fieldObservationTimes: const {},
        importedRecords: const [
          {
            'station': '原字段站',
            'amount': '-3.00',
            'currency': 'CNY',
            'time': '2024-03-01T07:30:00',
          },
        ],
      ),
    );
    await tester.runAsync(() => repository.importDocuments([mixed]));
    await _read(tester, '开始读取', saveNew: true);
    await _settleIo(tester);
    final documents = (await tester.runAsync(repository.exportDocuments))!;
    final saved = documents.singleWhere((d) => d.card.id != mixed.card.id);
    final ids = [mixed.card.id, saved.card.id];
    final current = tester.gallery;
    await tester.waitUntil(
      () => ids.every(current.liveLedgers.containsKey),
      '两份档案都已完成读取',
    );
    for (final id in ids) {
      final rows = current.liveLedgers[id]!;
      expect(rows, hasLength(3));
      expect(
        rows.singleWhere((r) => r['fieldJson'] != null)['fieldJson']['station'],
        '原字段站',
      );
    }
    await _unmount(tester);

    final cold = await _showGallery(tester);
    await tester.runAsync(
      () => cold.app.cardRepository.importDocuments(documents),
    );
    await _navigate(tester, 'cards');
    final controller = tester.gallery;
    for (final id in ids) {
      controller.openCardId(id);
      await _settleIo(tester);
      await tester.waitUntil(
        () => controller.liveLedgers.containsKey(id),
        '重新打开时应保留原始字段交易',
      );
      expect(controller.liveLedgers[id], hasLength(3));
      await tester.tapAndSettle(find.text('消费统计'));
      _expectIn(
        find.byKey(const ValueKey('spending-overview')),
        find.text('¥23.00'),
        findsWidgets,
      );
      controller.back();
      await _settleIo(tester);
    }
    await _unmount(tester);
  });

  testWidgets(
    'previously separate NFC and TU-Reader archives show the same ledger',
    (tester) async {
      final repository = (await _showGallery(tester)).repository;
      await _read(tester, '开始读取', saveNew: true);
      await _settleIo(tester);
      final saved = (await tester.savedCards(repository))!.single;
      final imported = _tuReaderArchive();
      await tester.runAsync(() => repository.importDocuments([imported]));
      final controller = tester.gallery;
      await tester.waitUntil(
        () => controller.liveLedgers.containsKey(imported.card.id),
        '导入的行旅录档案应进入本次 NFC 读卡的交易列表',
      );
      final nativeLedger = controller.liveLedgers[saved.id];
      expect(nativeLedger, hasLength(2));
      expect(controller.liveLedgers[imported.card.id], same(nativeLedger));
      expect(controller.trips, nativeLedger);

      // On a fresh launch neither half is the current NFC read. Opening
      // either archive still resolves the same unambiguous pair.
      final documents = (await tester.runAsync(repository.exportDocuments))!;
      await _unmount(tester);
      final cold = await _showGallery(tester);
      await tester.runAsync(
        () => cold.app.cardRepository.importDocuments(documents),
      );
      await tester.openLoadedWallet();
      final wallet = tester.gallery;
      expect(wallet.liveLedgers, isEmpty);
      for (final id in [imported.card.id, saved.id]) {
        wallet.openCardId(id);
        await tester.waitUntil(
          () => wallet.liveLedgers.containsKey(id),
          '打开的档案应完成交易投影',
        );
        expect(wallet.selectedCard.id, id);
        expect(wallet.ledger(wallet.selectedCard), nativeLedger);
        expect(
          wallet.liveLedgers[imported.card.id],
          same(wallet.liveLedgers[saved.id]),
        );
        wallet.back();
        await _settleIo(tester);
        expect(wallet.liveLedgers, isEmpty);
      }
      await _unmount(tester);
    },
  );

  testWidgets(
    'TU-Reader balance, numbers and protocol logos appear on archive surfaces',
    (tester) async {
      final fixture = await _showGallery(tester);
      const id = 'imported-tu-reader';
      const tuAid = 'A000000632010105';
      const cuAid = 'A00000000386980701';
      const card = SavedCard(
        id: id,
        cardFingerprint: id,
        cardType: CardTypes.importedTuReader,
        officialName: '行旅录测试卡',
        identificationSource: 'tu_reader',
        createdAt: 1,
        updatedAt: 1,
      );
      await tester.runAsync(
        () => fixture.repository.importDocuments([
          CardArchiveDocument(
            card: card,
            batches: const [],
            fieldObservationTimes: const {},
            cardExtensions: const {
              'tuReaderDatabase': {
                id: [
                  {
                    'card': {'card_id': id},
                    'apps': [
                      {
                        'app_id': 1,
                        'selected_aid': tuAid,
                        'app_card_number': '3104770012345678901',
                        'balance_resp': '000003E8',
                      },
                      {'app_id': 2, 'selected_aid': cuAid, 'balance_fen': 0},
                    ],
                    'raw': [
                      {
                        'app_id': 1,
                        'sfi': '0x15',
                        'rec_no': 0,
                        'hex': '020029000000000001010310477001234567890120240828203111160000',
                      },
                      {
                        'app_id': 2,
                        'sfi': '0x15',
                        'rec_no': 0,
                        'hex': '869831200001000000013120000012340000567820240828203111160000',
                      },
                    ],
                  },
                ],
              },
              'tuReaderCardInfo': [
                {
                  'sourceCardId': id,
                  'appId': 2,
                  'aid': cuAid,
                  'protocol': 'CU',
                  'cardNumber': '0000123400005678',
                },
              ],
            },
          ),
        ]),
      );
      await tester.openLoadedWallet();
      final walletCard = find.byKey(
        const ValueKey('wallet-card-imported-tu-reader'),
      );
      final walletTail = find.descendant(
        of: walletCard,
        matching: find.textContaining('尾号'),
      );
      expect(walletTail, findsNothing);
      _expectIn(walletCard, find.text('10.00'));
      _expectKey(const ValueKey('wallet-tunion-imported-tu-reader'));
      _expectKey(const ValueKey('wallet-cu-imported-tu-reader'));
      await tester.tap(walletCard);
      final faceNumber = find.byKey(
        const ValueKey('face-card-number-imported-tu-reader'),
      );
      await tester.waitUntil(
        () =>
            faceNumber.evaluate().isNotEmpty &&
            tester.gallery.liveLedgers.containsKey(id),
        '卡面预览后应完成档案和交易加载',
      );
      await tester.pumpAndSettle();
      _expectIn(faceNumber, find.text('0000 1234 0000 5678'));

      final tuLogo = find.byKey(
        const ValueKey('detail-face-tunion-imported-tu-reader'),
      );
      final cuLogo = find.byKey(
        const ValueKey('detail-face-cu-imported-tu-reader'),
      );
      expect(tuLogo, findsOneWidget);
      expect(cuLogo, findsOneWidget);
      expect(find.text('10.00'), findsOneWidget);
      expect(
        tester.getTopLeft(tuLogo).dy,
        lessThan(tester.getTopLeft(cuLogo).dy),
      );

      await tester.tapAndLoad(find.text('用当前数据库重新匹配'));
      expect(find.text('重新解析行旅录档案'), findsOneWidget);
      final controller = tester.gallery;
      await tester.tap(find.widgetWithText(FilledButton, '应用'));
      const numbers = '3104 7700 1234 5678 901\nCU 0000 1234 0000 5678';
      await tester.waitUntil(
        () => controller.selectedCard.applicationNumbers.length == 2,
        '重新匹配后的卡面应收到两个应用的卡号',
      );
      await tester.pumpAndSettle();
      _expectIn(faceNumber, find.text(numbers));

      await _dismissFeedback(tester);
      await tester.tapAndSettle(find.byTooltip('返回').first);
      expect(walletTail, findsNothing);
      _expectIn(walletCard, find.text('10.00'));
      _expectKey(const ValueKey('wallet-tunion-imported-tu-reader'));
      _expectKey(const ValueKey('wallet-cu-imported-tu-reader'));
      _expectIn(walletCard, find.text(numbers), findsNothing);
      final row = tester.getRect(walletCard);
      await tester.swipeWalletRow(row);
      await tester.tap(
        find.byKey(const ValueKey('wallet-face-imported-tu-reader')),
      );
      await tester.waitUntil(
        () => faceNumber.evaluate().isNotEmpty,
        '更换卡面时应完成档案读取并显示预览',
      );
      await tester.pumpAndSettle();
      _expectIn(faceNumber, find.text(numbers));
      _expectKey(const ValueKey('face-tunion-imported-tu-reader'));
      _expectKey(const ValueKey('face-cu-imported-tu-reader'));
      expect(find.text('10.00'), findsWidgets);
      await _unmount(tester);
    },
  );

  testWidgets('Lingnan Pass uses the LNP prefix next to the TU number', (
    tester,
  ) async {
    final fixture = await _showGallery(tester);
    fixture.app.recoveredCapture = RecoveryCapture(
      readAt: _readAt,
      summary: {
        'cardType': 'lingnan_tunion',
        'cardName': '岭南通（交通联合版）',
        'applications': [
          ApplicationEvidence.succeeded(
            'lingnan_appy',
            '岭南通资料（PAY.APPY）',
            cardNumber: '1234567890',
          ).toJson(),
          ApplicationEvidence.succeeded(
            'tu',
            '交通联合',
            cardNumber: '310487030000000001',
          ).toJson(),
        ],
      },
      frames: const [],
    );
    await tester.toggleAutoSave(fixture.app);
    expect(
      find.text('3104 8703 0000 0000 01\nLNP 1234 5678 90'),
      findsOneWidget,
    );
    await _unmount(tester);
  });

  testWidgets('删除等待卡面备份期间保存了同卡新读数，保留新档案和卡面', (tester) async {
    final fixture = await _recoverOverExisting(tester);
    final app = fixture.app;
    final repo = app.cardRepository;
    final saved = (await tester.savedCards(repo))!.single;
    final pending = app.recoveredCapture!.pending!;
    await app.setArchiveConflictPolicy(ArchiveConflictPolicy.overwrite);
    await tester.openDeleteConfirmation();
    final store = fixture.preferences.faceStore as _MemoryFaceStore;
    const face = GalleryFaceSnapshot.preset('blue');
    store.values[saved.id] = face;
    final previousReads = store.reads.length;
    final gate = store.readGate = Completer<void>();
    try {
      await tester.tap(find.text('删除卡片'));
      await tester.waitUntil(
        () => store.reads.length > previousReads,
        '等待本次删除的卡面备份',
      );
      store.readGate = null;
      await _navigate(tester, 'home');
      await tester.tapAndLoad(find.text('保存卡片'));
      expect(app.recoveredCapture!.canSave, isFalse);
      expect(
        (await tester.savedCards(repo))!.single.balanceFen,
        pending.balanceFen,
      );
      expect(find.text('已保存到卡包'), findsOneWidget);
      await tester.tapKeyAndSettle(const ValueKey('gallery-feedback-dismiss'));
    } finally {
      gate.complete();
    }
    await _settleIo(tester);
    final cards = (await tester.savedCards(repo))!;
    expect(cards, hasLength(1));
    expect(cards.single.id, saved.id);
    expect(cards.single.balanceFen, pending.balanceFen);
    expect(await store.read(saved.id), same(face));
    expect(find.text('卡片已有更新，未删除。请重新确认。'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('同源行旅录已导入新卡时撤回先提示，明确保留两张后原卡资料仍能恢复', (tester) async {
    final db = testDatabase();
    final repo = CardRepository(db);
    final imported = _tuReaderArchive();
    final saved = _journeyCard('original', 1, numberSuffix: 1).copyWith(
      cardExtensions: imported.cardExtensions,
      importedRecords: imported.importedRecords,
    );
    await tester.runAsync(() => repo.importDocuments([saved]));
    final fixture = await _showGallery(tester, database: db);
    expect(saved.batches, isNotEmpty);
    expect(saved.card.id, isNot(imported.card.id));
    final store = fixture.preferences.faceStore as _MemoryFaceStore;
    const face = GalleryFaceSnapshot.preset('blue');
    store.values[saved.card.id] = face;
    await tester.openDeleteConfirmation();
    await tester.tapAndLoad(find.text('删除卡片'));
    expect(await tester.savedCards(repo), isEmpty);
    await tester.runAsync(() => repo.importDocuments([imported]));
    await _settleIo(tester);
    await tester.tapAndLoad(find.text('撤回'));
    expect((await tester.savedCards(repo))!.map((card) => card.id), [
      imported.card.id,
    ]);
    expect(await store.read(saved.card.id), isNull);
    expect(find.textContaining('行旅录记录已关联其他卡片'), findsOneWidget);
    await tester.tapAndLoad(find.text('仍要恢复'));
    final restored = (await tester.runAsync(repo.exportDocuments))!;
    expect(restored, hasLength(2));
    expect(
      restored.singleWhere((d) => d.card.id == saved.card.id).toJson(),
      saved.toJson(),
    );
    expect(
      restored.singleWhere((d) => d.card.id == imported.card.id).toJson(),
      imported.toJson(),
    );
    expect(await store.read(saved.card.id), same(face));
    await _unmount(tester);
  });

  testWidgets('撤回删除时写入短暂失败，可重试恢复原读数和卡面', (tester) async {
    final gate = _BlockedCardInsert();
    final db = _interceptedArchive(gate);
    final fixture = await _showGallery(tester, database: db);
    await _read(tester, '开始读取', saveNew: true);
    final repo = fixture.repository;
    final saved = (await tester.savedCards(repo))!.single;
    final store = fixture.preferences.faceStore as _MemoryFaceStore;
    const face = GalleryFaceSnapshot.preset('blue');
    store.values[saved.id] = face;
    await tester.openDeleteConfirmation();
    await tester.tapAndLoad(find.text('删除卡片'));
    expect(await tester.savedCards(repo), isEmpty);
    gate.armed = true;
    await tester.tap(find.text('撤回'));
    await tester.waitUntil(() => gate.entered.isCompleted, '撤回写入');
    gate.release.completeError(StateError('temporary storage failure'));
    await _settleIo(tester);
    expect(await tester.savedCards(repo), isEmpty);
    expect(await store.read(saved.id), isNull);
    expect(find.text('重试撤回'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 12));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('重试撤回'), findsOneWidget);
    await tester.tapAndLoad(find.text('重试撤回'));
    expect(await tester.savedCards(repo), [saved]);
    expect(await store.read(saved.id), same(face));
    expect(find.text('重试撤回'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('删除前读取卡面失败时可重试，撤回保留原图', (tester) async {
    final fixture = await _showGallery(tester);
    final store = fixture.preferences.faceStore as _MemoryFaceStore;
    store.failReads = true;
    await _read(tester, '开始读取', saveNew: true);
    final repo = fixture.repository;
    final saved = (await tester.savedCards(repo))!.single;
    final png = (await tester.runAsync(
      () => rootBundle.load('assets/icon/app_icon.png'),
    ))!;
    final snapshot = GalleryFaceSnapshot(
      image: png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      width: 64,
      height: 64,
      detail: const GalleryFaceCrop(scale: 1.5),
      list: const GalleryFaceCrop(),
    );
    store.values[saved.id] = snapshot;
    await _navigate(tester, 'cards');
    final controller = tester.gallery;
    Future<void> confirmDeletion() async {
      controller.showOverlay(
        GalleryOverlay.delete,
        card: controller.savedCards.single,
      );
      await tester.pumpAndSettle();
      await tester.tapAndLoad(find.text('删除卡片'));
    }

    await confirmDeletion();
    expect(await tester.savedCards(repo), [saved]);
    store.failReads = false;
    expect(await store.read(saved.id), same(snapshot));
    await tester.tapKeyAndSettle(const ValueKey('gallery-feedback-dismiss'));
    await confirmDeletion();
    expect(await tester.savedCards(repo), isEmpty);
    expect(await store.read(saved.id), isNull);
    await tester.tapAndLoad(find.text('撤回'));
    expect(await tester.savedCards(repo), [saved]);
    expect(await store.read(saved.id), same(snapshot));
    await _unmount(tester);
  });

  testWidgets('已确认的卡面颜色在重开档案后恢复', (tester) async {
    final fixture = await _showGallery(tester);
    await _read(tester, '开始读取', saveNew: true);
    await _settleIo(tester);
    final controller = tester.gallery;
    await tester.tapAndLoad(find.text('更换卡面'));
    await tester.applyFaceHex('#CE8B52');
    final id = controller.current.id;
    expect(controller.current.face, '#CE8B52');
    await _unmount(tester);

    final reopened = GalleryPreferences(
      faceStore: fixture.preferences.faceStore,
    );
    addTearDown(reopened.dispose);
    await tester.pumpWidget(
      GalleryApp(liveApp: fixture.app, preferences: reopened),
    );
    await _settleIo(tester);
    final next = tester.gallery;
    await tester.waitUntil(() => next.current.id == id, '档案重新载入');
    await tester.pumpAndSettle();
    expect(next.current.face, '#CE8B52');
    await _unmount(tester);
  });

  testWidgets('恢复新卡保存失败后保留名称并能直接重试', (tester) async {
    final (app, gate) = await _openRecoveredCardNameForm(tester);
    const name = '通勤卡自定义名称';
    final submit = find.widgetWithText(FilledButton, '确认');
    await tester.enterText(find.byType(TextField), name);
    gate.armed = true;
    await tester.tap(submit);
    await gate.entered.future;
    gate.release.completeError(StateError('temporary save failure'));
    await _settleIo(tester);
    expect(find.text('卡片保存失败'), findsOneWidget);
    expect(tester.gallery.overlay, GalleryOverlay.save);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      name,
    );
    expect(app.recoveredCapture!.canSave, isTrue);
    await tester.tapAndLoad(submit);
    final cards = await tester.savedCards(app.cardRepository);
    expect(cards!.single.customName, name);
    expect(tester.gallery.overlay, isNull);
    await _unmount(tester);
  });

  testWidgets('恢复新卡连续确认只保存一次并显示成功', (tester) async {
    final (app, gate) = await _openRecoveredCardNameForm(tester);
    final submit = find.widgetWithText(FilledButton, '确认');
    gate.armed = true;
    await tester.tap(submit);
    await gate.entered.future;
    try {
      expect(app.savingRecoveredCapture, isTrue);
      await tester.tapAndSettle(submit);
      expect(find.text('卡片保存失败'), findsNothing);
      expect(tester.gallery.overlay, GalleryOverlay.save);
    } finally {
      gate.release.complete();
    }
    final rows = await tester.savedCards(app.cardRepository);
    await _settleIo(tester);
    expect(rows, hasLength(1));
    expect(app.recoveredCapture!.saveDisposition?.name, 'saved');
    expect(find.text('已保存到卡包'), findsOneWidget);
    expect(tester.gallery.overlay, isNull);
    await _unmount(tester);
  });

  testWidgets('手动保存已提交后名称查询失败仍如实提示成功并能重命名', (tester) async {
    _size(tester);
    final repo = _FailSavedCardLookup(testDatabase());
    final app = _ObservedDetailApp(repo, channel: _Reader(_CardKind.tu));
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    final preferences = _memoryPreferences();
    await tester.showLiveApp(app, preferences);
    await _read(tester, '开始读取');
    repo.failLookup = true;
    await tester.tapAndLoad(find.text('保存到卡包'));
    final saved = (await tester.savedCards(repo))!.single;
    expect(app.pendingCardSave, isNull);
    expect(find.text('卡片保存未完成'), findsNothing);
    expect(find.text('已保存“${saved.displayName}”'), findsOneWidget);
    expect(find.text('重命名'), findsOneWidget);
    repo.failLookup = false;
    await tester.tapAndLoad(find.text('重命名'));
    final name = find.byType(TextField);
    await tester.enterText(name, '通勤卡');
    await tester.tapAndLoad(find.text('确认'));
    final renamed = (await tester.savedCards(repo))!.single;
    expect(renamed.id, saved.id);
    expect(renamed.displayName, '通勤卡');
    await _unmount(tester);
  });

  testWidgets('手动保存完成后保留后来打开的行程筛选', (tester) async {
    _size(tester);
    final gate = _BlockedCardInsert();
    final db = _interceptedArchive(gate);
    final fixture = _Fixture(database: db);
    final app = fixture.app;
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    final preferences = _memoryPreferences();
    await tester.showLiveApp(app, preferences);
    await _read(tester, '开始读取');
    gate.armed = true;
    await tester.tap(find.text('保存到卡包'));
    await gate.entered.future;
    final navigation = tester.gallery;
    try {
      await _navigate(tester, 'trips');
      await tester.tapKeyAndSettle(const ValueKey('filter-mode'));
      expect(navigation.overlay, GalleryOverlay.mode);
    } finally {
      gate.release.complete();
    }
    final saved = await tester.savedCards(app.cardRepository);
    await _settleIo(tester);
    expect(navigation.overlay, GalleryOverlay.mode);
    expect(find.text('已保存到卡包'), findsNothing);
    expect(saved, hasLength(1));
    await _unmount(tester);
  });

  testWidgets('改名完成后保留后来打开的卡面编辑', (tester) async {
    _size(tester);
    final repo = _DelayedRenameRepository(testDatabase());
    final app = _ObservedDetailApp(repo);
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    await tester.runAsync(
      () => repo.importDocuments([
        for (final id in ['a', 'b'])
          CardArchiveDocument(
            card: SavedCard(
              id: id,
              cardFingerprint: id,
              cardType: CardTypes.chinaTunion,
              officialName: 'card-$id',
              identificationSource: 'unknown',
              createdAt: 1,
              updatedAt: 1,
            ),
            batches: [],
            fieldObservationTimes: {},
          ),
      ]),
    );
    final preferences = _memoryPreferences();
    await tester.showLiveApp(app, preferences);
    await _navigate(tester, 'cards');
    final c = tester.gallery;
    c.showOverlay(GalleryOverlay.rename, card: c.savedCards.first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '新名称');
    await tester.tap(find.widgetWithText(FilledButton, '确认'));
    await repo.entered.future;
    c.back();
    await tester.pumpAndSettle();
    c.showOverlay(GalleryOverlay.face, card: c.savedCards.last);
    await _settleIo(tester);
    repo.release.complete();
    await tester.savedCards(repo);
    await _settleIo(tester);
    expect(c.overlay, GalleryOverlay.face);
    expect(find.text('已更新卡片名称'), findsNothing);
    expect(
      (await tester.savedCards(repo))!
          .singleWhere((card) => card.id == 'a')
          .customName,
      '新名称',
    );
    await _unmount(tester);
  });

  testWidgets('交通联合卡归档后重新打开详情保留完整有效期', (tester) async {
    final fixture = await _showGallery(tester);
    await _read(tester, '开始读取', saveNew: true);
    expect(fixture.app.parsedCard?.info.expireDate, DateTime(2029, 12, 31));
    final repository = fixture.repository;
    final saved = (await tester.savedCards(repository))!.single;
    final snapshot = CardSessionSnapshot.decode(saved.sessionDataJson!)!;
    expect(snapshot.extensions['cardExpiryDate'], '2029-12-31');
    await _unmount(tester);

    final reopened = AppDependencies(
      database: repository.db,
      bundle: MissingTestAssets(),
      channel: fixture.native,
      logger: AppLogger(store: MemoryLogStore()),
      settingsStore: MemorySettingsStore(),
    );
    addTearDown(reopened.dispose);
    await tester.runAsync(reopened.init);
    expect(reopened.parsedCard, isNull);
    await tester.pumpWidget(
      GalleryApp(liveApp: reopened, preferences: fixture.preferences),
    );
    await _settleIo(tester);
    await tester.openLoadedWallet();
    for (var visit = 0; visit < 2; visit++) {
      await tester.tapAndLoad(find.text(saved.displayName));
      await tester.tapAndSettle(find.text('卡片信息'));
      expect(find.text('2029-12-31'), findsOneWidget);
      await tester.tapAndSettle(find.byTooltip('返回'));
    }
    expect(fixture.native.discoveries, 1);
    await _unmount(tester);
  });

  CardArchiveDocument walletCard(String id, {int? balanceFen}) =>
      CardArchiveDocument(
        card: SavedCard(
          id: id,
          cardFingerprint: id,
          cardType: CardTypes.chinaTunion,
          officialName: 'card-$id',
          balanceFen: balanceFen,
          currencyCode: balanceFen == null ? null : 'CNY',
          identificationSource: 'unknown',
          createdAt: 1,
          updatedAt: 1,
        ),
        batches: [],
        fieldObservationTimes: {},
      );

  GalleryFaceSnapshot customFace() => GalleryFaceSnapshot(
    image: File('assets/icon/app_icon.png').readAsBytesSync(),
    width: 512,
    height: 512,
    detail: const GalleryFaceCrop(scale: 1.5, offsetX: .25, offsetY: -.2),
    list: const GalleryFaceCrop(scale: 1.8, offsetX: -.4),
  );

  void expectPaintedImage(WidgetTester tester, Finder card, MemoryImage image) {
    final art = find.descendant(of: card, matching: find.image(image));
    expect(art, findsOneWidget);
    final pixels = find.descendant(of: art, matching: find.byType(RawImage));
    expect(tester.widget<RawImage>(pixels).image, isNotNull);
  }

  final captureDir = Platform.environment['GALLERY_LIVE_READ_CAPTURE_DIR'];
  Future<GlobalKey?> prepareCapture(WidgetTester tester) async {
    if (captureDir == null) return null;
    await prepareGalleryCapture(tester, outputDirectory: captureDir);
    return GlobalKey();
  }

  void checkBusinessHeader(
    WidgetTester tester,
    Finder ticket, {
    bool foreign = false,
    bool largeText = false,
  }) {
    Finder inside(Finder item) => find.descendant(of: ticket, matching: item);
    final city = inside(find.text('北京'));
    final seat = inside(find.text('商务座'));
    final plane = inside(find.byIcon(Icons.flight_takeoff_rounded));
    final away = inside(find.text('异地用卡'));
    final fare = inside(find.textContaining('50.00'));
    expect(seat, findsOneWidget);
    expect(away, foreign ? findsOneWidget : findsNothing);
    expect(
      tester.getTopLeft(plane).dx - tester.getTopRight(city).dx,
      inInclusiveRange(7, 16),
    );
    final onSeatRow = closeTo(tester.getCenter(seat).dy, 1);
    expect(tester.getCenter(city).dy, onSeatRow);
    if (!largeText) {
      expect(tester.getCenter(inside(find.text('轨道交通'))).dy, onSeatRow);
    }
    if (foreign) {
      expect(tester.getCenter(away).dy, onSeatRow);
      expect(tester.getTopRight(seat).dx, lessThan(tester.getTopLeft(away).dx));
    }
    expect(
      tester.getTopRight(fare).dx,
      closeTo(tester.getTopRight(ticket).dx - 15, 1),
    );
    // Ahem's full-width digits can require a separate row on small cards.
    final gap = tester.getTopLeft(fare).dx - tester.getTopRight(seat).dx - 7;
    if (!foreign && gap >= 4) {
      expect(tester.getCenter(fare).dy, onSeatRow);
    } else {
      expect(
        tester.getTopLeft(fare).dy,
        greaterThan(tester.getBottomLeft(seat).dy),
      );
    }
    expect(tester.takeException(), isNull);
  }

  testWidgets('大兴机场线商务座黑金票在卡包、详情和年度列表沿用同笔扣款', (tester) async {
    tester.disableGalleryAnimations();
    final boundary = await prepareCapture(tester);
    final db = testDatabase();
    final fixture = await _showGallery(
      tester,
      captureBoundary: boundary,
      database: db,
      now: () => DateTime(2026, 12, 31),
    );
    final airport = _journeyCard(
      'daxing',
      1,
      numberSuffix: 7601,
      line: '大兴机场线',
      fareFen: 5000,
      cityName: '北京',
      from: '草桥',
      to: '大兴机场',
    );
    await tester.runAsync(() => fixture.repository.importDocuments([airport]));
    await _awaitStoredView(tester, db, airport.card.id);
    // Old tickets can omit the seat or infer it from a stale exit.
    final index = fixture.repository.displayIndex;
    for (final version in [8, 9, 10]) {
      await tester.runAsync(
        () => db.customStatement(
          'UPDATE archive_display_index SET format=? WHERE card_id=?',
          [version, airport.card.id],
        ),
      );
      expect(await tester.runAsync(() => index.read(airport.card.id)), isNull);
      expect(
        await tester.runAsync(() => index.header(airport.card.id)),
        isNotNull,
      );
    }
    await tester.runAsync(
      () => db.customStatement(
        'UPDATE archive_display_index SET format=? WHERE card_id=?',
        [ArchiveDisplayIndex.format, airport.card.id],
      ),
    );
    tester.binding.handleMemoryPressure();
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-daxing'));
    final c = tester.gallery;
    final row = c.liveLedgers['daxing']!.single;
    expect(row['seatLabel'], '商务座');
    final vip = find.byKey(const ValueKey('trip-vip-ticket'));
    expect(vip, findsOneWidget);
    expect(
      find.descendant(of: vip, matching: find.text('商务座')),
      findsOneWidget,
    );
    expect(find.textContaining('VIP'), findsNothing);
    expect(find.text('草桥'), findsOneWidget);
    expect(find.text('大兴机场'), findsOneWidget);
    await tester.ensureVisibleAndSettle(vip);
    checkBusinessHeader(tester, vip);
    if (boundary != null) {
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'daxing-vip',
        outputDirectory: captureDir,
      );
    }
    await tester.tapAndSettle(find.text('草桥'));
    expect(c.overlay, GalleryOverlay.trip);
    final summary = find.byKey(const ValueKey('trip-vip-summary'));
    expect(summary, findsOneWidget);
    checkBusinessHeader(tester, summary);
    expect(find.textContaining('VIP'), findsNothing);
    expect(find.textContaining('50.00'), findsWidgets);
    if (boundary != null) {
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'daxing-summary',
        outputDirectory: captureDir,
      );
    }
    c.back();
    await tester.pumpAndSettle();
    c.back();
    await tester.pumpAndSettle();
    await _navigate(tester, 'home');
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForAnnualTicket('已确认的商务座计一趟乘车');
    await tester.pumpAndSettle();
    await tester.tapKeyAndSettle(const ValueKey('annual-all-trips'));
    expect(vip, findsOneWidget);
    tester.view.physicalSize = const Size(360, 820);
    await tester.pumpAndSettle();
    checkBusinessHeader(tester, vip);
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    checkBusinessHeader(tester, vip, largeText: true);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('恢复现场只给北京大兴机场线的单笔人民币50元扣款加商务座', (tester) async {
    tester.disableGalleryAnimations();
    final boundary = await prepareCapture(tester);
    final fixture = await _showGallery(tester, captureBoundary: boundary);
    for (final (line, amount, city, label, expected) in [
      ('大兴机场线', 5000, '1000', '北京', true),
      ('北京地铁大兴机场线', 5000, '1000', '北京市', true),
      ('首都机场线', 5000, '1000', '北京', false),
      ('大兴机场线', 5000, '3100', '上海', false),
      ('大兴机场线', 3500, '1000', '北京', false),
      ('大兴机场线', 4999, '1000', '北京', false),
      ('大兴机场线', 5001, '1000', '北京', false),
    ]) {
      final doc = _journeyCard(
        'airport',
        1,
        numberSuffix: 7100,
        line: line,
        fareFen: amount,
        cityCode: city,
        cityName: label,
        cardCityCode: '3100',
        from: '草桥',
        to: '大兴机场',
      );
      fixture.app.recoveredCapture = RecoveryCapture(
        readAt: DateTime(2026, 11, 2),
        summary: const {'cardName': '合成卡'},
        frames: const [],
        snapshotJson: doc.card.sessionDataJson,
      );
      await fixture.app.setAutoSaveEnabled(!fixture.app.autoSaveEnabled);
      await _settleIo(tester);
      final row = tester.gallery.trips.single;
      expect(
        row['seatLabel'],
        expected ? '商务座' : null,
        reason: '$line/$amount/$city',
      );
      expect(
        find.byKey(const ValueKey('trip-vip-ticket')),
        expected ? findsOneWidget : findsNothing,
      );
      if (line == '大兴机场线' && expected) {
        await _navigate(tester, 'trips');
        final ticket = find.byKey(const ValueKey('trip-vip-ticket'));
        checkBusinessHeader(tester, ticket, foreign: true);
        if (boundary != null) {
          await captureGalleryFrame(
            tester,
            boundary: boundary,
            name: 'daxing-both',
            outputDirectory: captureDir,
          );
        }
        tester.view.physicalSize = const Size(360, 820);
        await tester.pumpAndSettle();
        checkBusinessHeader(tester, ticket, foreign: true);
        tester.platformDispatcher.textScaleFactorTestValue = 1.8;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        checkBusinessHeader(tester, ticket, foreign: true, largeText: true);
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        tester.view.physicalSize = const Size(412, 892);
        await tester.pumpAndSettle();
        await _navigate(tester, 'home');
      }
    }
    await _unmount(tester);
  });

  testWidgets('冷启动在首页预渲染卡包图片，首个列表帧直接复用裁切和字色', (tester) async {
    _size(tester);
    final boundary = await prepareCapture(tester);
    final preview = Completer<void>();
    final repo = _ObservedPreviewRepository(
      testDatabase(),
      previewReady: preview.future,
    );
    final app = _ObservedDetailApp(repo);
    addTearDown(app.dispose);
    await tester.runAsync(() async {
      await app.init();
      await repo.importDocuments([walletCard('a', balanceFen: 1234)]);
    });
    final face = customFace();
    final image = MemoryImage(face.image!);
    final store = _MemoryFaceStore()..values['a'] = face;
    final preferences = GalleryPreferences(faceStore: store);
    addTearDown(preferences.dispose);
    final before = debugFaceAnalysisCounts;
    final gallery = GalleryApp(liveApp: app, preferences: preferences);
    await tester.mountAndSettle(
      boundary == null
          ? gallery
          : RepaintBoundary(key: boundary, child: gallery),
    );
    expect(find.text('开始读取'), findsOneWidget);
    await tester.waitUntil(
      () =>
          debugFaceAnalysisCounts.viewports > before.viewports &&
          imageCache.statusForKey(image).keepAlive,
      '切页前应已解码图片并分析实际列表裁切',
    );
    final warmed = debugFaceAnalysisCounts;
    final controller = tester.gallery;
    expect(controller.page, GalleryPage.home);
    expect(controller.savedCards, isEmpty);
    expect(controller.liveLedgers, isEmpty);
    expect(repo.materializedRows, 0);
    expect(find.image(image), findsNothing);
    final row = find.byKey(const ValueKey('wallet-card-a'));
    controller.navigate(GalleryPage.cards);
    await tester.waitUntil(() => row.evaluate().isNotEmpty, '首个卡包列表帧');
    expectPaintedImage(tester, row, image);
    final source = find.byKey(const ValueKey('face-source-image'));
    Rect cropRect() => tester.getRect(source).shift(-tester.getTopLeft(row));
    final initial = cropRect();
    await tester.pumpAndSettle();
    expect(cropRect().left, closeTo(initial.left, .01));
    expect(cropRect().top, closeTo(initial.top, .01));
    expect(cropRect().size, initial.size);
    expect(debugFaceAnalysisCounts, warmed);
    preview.complete();
    await tester.waitForText('12.34', '余额就绪');
    expectPaintedImage(tester, row, image);
    expect(store.reads, ['a']);
    expect(controller.savedCards.single.image, isNull);
    if (boundary != null) {
      await tester.pumpAndSettle();
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'cold-wallet',
        outputDirectory: captureDir,
      );
    }
    await _unmount(tester);
  });

  testWidgets('首屏图片已就绪时，屏外卡面的慢读取不拖住整页卡包', (tester) async {
    final db = testDatabase();
    final repo = CardRepository(db);
    await tester.runAsync(
      () => repo.importDocuments([
        for (final id in 'abcdefgh'.split('')) walletCard(id),
      ]),
    );
    final face = customFace();
    final gate = Completer<void>();
    final initial = debugFaceAnalysisCounts;
    int? analyzedAtSecondRead;
    final store = _MemoryFaceStore()
      ..values['a'] = face
      ..values['h'] = customFace()
      ..readGates['h'] = gate
      ..onRead = (id) {
        if (id == 'b') analyzedAtSecondRead = debugFaceAnalysisCounts.viewports;
      };
    await _showGallery(tester, database: db, faceStore: store);
    try {
      await tester.waitUntil(() => store.reads.contains('h'), '最后一张仍在读图');
      expect(analyzedAtSecondRead, initial.viewports, reason: '首图分析尚未结束即预读下一张');
      expect(debugFaceAnalysisCounts.viewports, greaterThan(initial.viewports));
      final controller = tester.gallery;
      expect(controller.savedCards, isEmpty);
      controller.navigate(GalleryPage.cards);
      await tester.pump();
      await tester.runAsync(() => repo.watchWalletIndex().first);
      await tester.pump(const Duration(milliseconds: 260));
      await tester.pump();
      final row = find.byKey(const ValueKey('wallet-card-a'));
      expectPaintedImage(tester, row, MemoryImage(face.image!));
      expect(controller.savedCards, hasLength(8));
      expect(store.reads.where((id) => id == 'a'), hasLength(1));
      expect(gate.isCompleted, isFalse);
      // Late speculative reads must not resume offstage work under pressure.
      tester.binding.handleMemoryPressure();
      final before = debugFaceAnalysisCounts;
      gate.complete();
      await tester.pumpAndSettle();
      expect(debugFaceAnalysisCounts, before);
      expect(tester.takeException(), isNull);
    } finally {
      if (!gate.isCompleted) gate.complete();
      await _unmount(tester);
    }
  });

  testWidgets('卡包等图期间窗口变化会重算首屏，列表出现后重进不再等屏外慢图', (tester) async {
    final db = testDatabase();
    final repo = CardRepository(db);
    await tester.runAsync(
      () => repo.importDocuments([
        for (final id in 'abcde'.split('')) walletCard(id),
      ]),
    );
    final first = Completer<void>();
    final fifth = Completer<void>();
    final store = _MemoryFaceStore()
      ..values['e'] = customFace()
      ..readGates['a'] = first
      ..readGates['e'] = fifth;
    await _showGallery(tester, database: db, faceStore: store);
    try {
      const small = Size(412, 400);
      const tall = Size(412, 892);
      tester.view.physicalSize = small;
      await tester.waitUntil(() => store.reads.contains('a'), '第一张正在读图');
      final controller = tester.gallery;
      final row = find.byKey(const ValueKey('wallet-card-a'));
      Future<void> enter() async {
        controller.navigate(GalleryPage.cards);
        await tester.pump();
        await tester.runAsync(() => repo.watchWalletIndex().first);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
      }

      await enter();
      expect(row, findsNothing);
      tester.view.physicalSize = tall;
      await tester.pump();
      first.complete();
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pump();
      expect(store.reads, contains('e'));
      expect(row, findsNothing, reason: '放大后第五张仍在首屏，不能闪默认图');

      tester.view.physicalSize = small;
      await tester.pump();
      await tester.pump();
      expect(row, findsOneWidget, reason: '缩回小窗后第五张已在屏外');
      controller.navigate(GalleryPage.home);
      await tester.pumpAndSettle();
      tester.view.physicalSize = tall;
      await tester.pump();
      await enter();
      expect(fifth.isCompleted, isFalse);
      expect(row, findsOneWidget, reason: '第二次打开沿用已展示过的列表行为');
    } finally {
      if (!first.isCompleted) first.complete();
      if (!fifth.isCompleted) fifth.complete();
      await _unmount(tester);
    }
  });

  testWidgets('启动后立即打开卡包，等待同一份预渲染，不先闪默认卡面', (tester) async {
    final db = testDatabase();
    final repo = CardRepository(db);
    await tester.runAsync(() => repo.importDocuments([walletCard('a')]));
    final face = customFace();
    final gate = Completer<void>();
    final store = _MemoryFaceStore()
      ..values['a'] = face
      ..readGate = gate;
    final fixture = await _showGallery(tester, database: db, faceStore: store);
    await tester.waitUntil(() => store.reads.isNotEmpty, '后台卡面读取已开始');
    final controller = tester.gallery;
    expect(fixture.app.scanning, isFalse);
    expect(controller.page, GalleryPage.home);
    controller.navigate(GalleryPage.cards);
    final row = find.byKey(const ValueKey('wallet-card-a'));
    await tester.pump();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('还没有保存的卡片'), findsNothing);
    await tester.runAsync(() => repo.watchWalletIndex().first);
    await tester.pump(const Duration(milliseconds: 260));
    expect(row, findsNothing);
    gate.complete();
    await tester.waitUntil(() => row.evaluate().isNotEmpty, '首个卡包列表帧');
    expectPaintedImage(tester, row, MemoryImage(face.image!));
    expect(store.reads, ['a']);
    await _unmount(tester);
  });

  testWidgets('后台读图挂起时卡包能按时打开，退出后迟到的结果不会触发渲染', (tester) async {
    final db = testDatabase();
    final repo = CardRepository(db);
    await tester.runAsync(() => repo.importDocuments([walletCard('a')]));
    final gate = Completer<void>();
    final store = _MemoryFaceStore()
      ..values['a'] = customFace()
      ..readGate = gate;
    await _showGallery(tester, database: db, faceStore: store);
    await tester.waitUntil(() => store.reads.isNotEmpty, '卡面文件读取已发起');
    tester.gallery.navigate(GalleryPage.cards);
    await tester.pump();
    await tester.runAsync(() => repo.watchWalletIndex().first);
    await tester.pump(const Duration(seconds: 1));
    final row = find.byKey(const ValueKey('wallet-card-a'));
    await tester.waitUntil(() => row.evaluate().isNotEmpty, '卡包等候超时后仍可用');
    expect(store.reads, ['a']);
    await _unmount(tester);
    final before = debugFaceAnalysisCounts;
    gate.complete();
    await tester.pumpAndSettle();
    expect(debugFaceAnalysisCounts, before);
    expect(tester.takeException(), isNull);
  });

  Future<void> checkWalletDrag(
    WidgetTester tester, {
    bool reorder = false,
    bool delayedPreview = false,
  }) async {
    _size(tester);
    final gate = delayedPreview ? Completer<void>() : null;
    final repo = _ObservedPreviewRepository(
      testDatabase(),
      previewReady: gate?.future,
    );
    final app = _ObservedDetailApp(repo);
    addTearDown(app.dispose);
    await tester.runAsync(() async {
      await app.init();
      await repo.importDocuments([
        walletCard('a', balanceFen: 1234),
        if (reorder) walletCard('b'),
      ]);
    });
    final bytes = File('assets/icon/app_icon.png').readAsBytesSync();
    final store = _MemoryFaceStore();
    store.values['a'] = GalleryFaceSnapshot(
      image: bytes,
      width: 512,
      height: 512,
      detail: const GalleryFaceCrop(),
      list: const GalleryFaceCrop(scale: 1.5, offsetX: .5),
    );
    final preferences = GalleryPreferences(faceStore: store);
    addTearDown(preferences.dispose);
    await tester.pumpWidget(GalleryApp(liveApp: app, preferences: preferences));
    await _settleIo(tester);
    final before = debugFaceAnalysisCounts;
    await _navigate(tester, 'cards');
    final row = find.byKey(const ValueKey('wallet-card-a'));
    final amount = find.byKey(const ValueKey('wallet-number-a'));
    final image = find.descendant(
      of: row,
      matching: find.image(MemoryImage(bytes)),
    );
    await tester.waitUntil(
      () =>
          debugFaceAnalysisCounts.viewports > before.viewports &&
          (delayedPreview || amount.evaluate().isNotEmpty),
      '卡包应从已保存的卡面解析列表裁切',
    );
    await tester.pumpAndSettle();
    final provider = tester.widget<Image>(image).image;
    final width = tester.getSize(row).width;
    void expectFace() {
      expect(image, findsOneWidget);
      final pixels = find.descendant(
        of: image,
        matching: find.byType(RawImage),
      );
      expect(tester.widget<RawImage>(pixels).image, isNotNull);
      expect(tester.getSize(image).width, closeTo(width * 1.5, .01));
      final left = tester.getTopLeft(row).dx;
      final paintedWidth = tester.getTopRight(row).dx - left;
      // The selected offset keeps half of the excess left margin visible.
      expect(
        tester.getTopLeft(image).dx - left,
        closeTo(-paintedWidth / 8, .01),
      );
      expect(tester.widget<Image>(image).image, provider);
      if (gate == null || gate.isCompleted) {
        expect(tester.widget<Text>(amount).data, '12.34');
      }
    }

    expectFace();
    final handle = find.byKey(const ValueKey('wallet-drag-a'));
    final start = tester.getCenter(handle);
    final last = reorder ? find.byKey(const ValueKey('wallet-card-b')) : row;
    final distance =
        tester.getBottomLeft(last).dy - tester.getTopLeft(row).dy + 64;
    final drag = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600));
    expectFace();
    await drag.moveBy(Offset(0, distance));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getCenter(handle).dy, closeTo(start.dy + distance, 2));
    expectFace();
    if (gate != null) {
      expect(amount, findsNothing);
      gate.complete();
      await tester.waitUntil(
        () => amount.evaluate().isNotEmpty,
        '拖动期间完成卡包摘要加载',
      );
      expectFace();
    }
    await drag.up();
    await tester.pumpAndSettle();
    expectFace();
    expect(tester.gallery.savedCards.last.id, 'a');
    await _unmount(tester);
  }

  testWidgets('卡包长按拖动已保存的图片卡面，原位放回全程保留裁切与原图', checkWalletDrag);
  testWidgets(
    '卡包长按拖动已保存的图片卡面，换位全程保留裁切与原图',
    (tester) => checkWalletDrag(tester, reorder: true),
  );
  testWidgets(
    '卡包长按拖动已保存的图片卡面，摘要迟到时保留裁切与原图',
    (tester) => checkWalletDrag(tester, delayedPreview: true),
  );

  testWidgets('删除等待卡面备份期间更换了同卡颜色，保留卡片和新卡面', (tester) async {
    final store = _MemoryFaceStore();
    final repo = (await _showGallery(tester, faceStore: store)).repository;
    await tester.runAsync(() => repo.importDocuments([walletCard('a')]));
    await _navigate(tester, 'cards');
    final c = tester.gallery;
    c.showOverlay(GalleryOverlay.delete, card: c.savedCards.single);
    await tester.pumpAndSettle();
    final reads = store.reads.length;
    final gate = store.readGate = Completer<void>();
    try {
      await tester.tap(find.text('删除卡片'));
      await tester.waitUntil(() => store.reads.length > reads, '等待删除前的卡面备份');
      store.readGate = null;
      c.showOverlay(GalleryOverlay.face, card: c.savedCards.single);
      await _settleIo(tester);
      await tester.applyFaceHex('#C27648');
      expect(store.values['a']?.preset, '#C27648');
    } finally {
      gate.complete();
    }
    await _settleIo(tester);
    expect((await tester.savedCards(repo))!, hasLength(1));
    expect(store.values['a']?.preset, '#C27648');
    expect(find.text('卡片已有更新，未删除。请重新确认。'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('重启后恢复卡包的最后一次手动排序', (tester) async {
    final store = _PendingSettingsStore({});
    final database = testDatabase();
    Future<_Fixture> launch() =>
        _showGallery(tester, settingsStore: store, database: database);
    final fixture = await launch();
    await tester.runAsync(
      () => fixture.repository.importDocuments([
        for (final id in ['a', 'b', 'c']) walletCard(id),
      ]),
    );
    await _navigate(tester, 'cards');
    List<String> ids() => [
      for (final card in tester.gallery.savedCards) card.id,
    ];
    expect(ids(), ['a', 'b', 'c']);
    final reorder = tester
        .widget<SliverReorderableList>(find.byType(SliverReorderableList))
        .onReorderItem!;
    reorder(0, 2);
    reorder(1, 0);
    expect(ids(), ['c', 'b', 'a']);
    await tester.pumpAndSettle();
    expect(store.pendingWrites, 1);
    store.releaseAll();
    await tester.pumpAndSettle();
    expect(store.pendingWrites, 1);
    store.releaseAll();
    await tester.pumpAndSettle();
    await _unmount(tester);
    await launch();
    await _navigate(tester, 'cards');
    expect(ids(), ['c', 'b', 'a']);
    double rowTop(String id) =>
        tester.getTopLeft(find.byKey(ValueKey('wallet-card-$id'))).dy;
    expect(rowTop('c'), lessThan(rowTop('b')));
    expect(rowTop('b'), lessThan(rowTop('a')));
    await _unmount(tester);
  });

  for (final reorder in [false, true]) {
    testWidgets('撤回未手动排序的新卡不改变其余卡片的顺序，删除期间重排=$reorder', (tester) async {
      final store = MemorySettingsStore({
        SettingsKeys.galleryWalletOrder: '["d","c"]',
      });
      final database = testDatabase();
      Future<_Fixture> launch() =>
          _showGallery(tester, settingsStore: store, database: database);
      final repo = (await launch()).repository;
      await tester.runAsync(
        () => repo.importDocuments([
          for (final id in ['a', 'b', 'c', 'd']) walletCard(id),
        ]),
      );
      await _navigate(tester, 'cards');
      List<String> ids() => [
        for (final card in tester.gallery.savedCards) card.id,
      ];
      expect(ids(), ['a', 'b', 'd', 'c']);
      final c = tester.gallery;
      c.showOverlay(GalleryOverlay.delete, card: c.savedCards[1]);
      await tester.pumpAndSettle();
      await tester.tapAndLoad(find.text('删除卡片'));
      expect(ids(), ['a', 'd', 'c']);
      if (reorder) {
        c.reorderSavedCards(0, 2);
        await tester.pumpAndSettle();
        expect(ids(), ['d', 'c', 'a']);
      }
      await tester.tapAndLoad(find.text('撤回'));
      final restored = reorder ? ['d', 'b', 'c', 'a'] : ['a', 'b', 'd', 'c'];
      expect(ids(), restored);
      expect(
        store.values[SettingsKeys.galleryWalletOrder],
        reorder ? '["d","c","a"]' : '["d","c"]',
      );
      await _unmount(tester);
      await launch();
      await _navigate(tester, 'cards');
      expect(ids(), restored);
      await _unmount(tester);
    });
  }

  testWidgets('连续删除后调整余下卡片顺序，逐张撤回时原卡回到手动排序的位置', (tester) async {
    final repo = (await _showGallery(tester)).repository;
    await tester.runAsync(
      () => repo.importDocuments([
        for (final id in ['a', 'b', 'c', 'd']) walletCard(id),
      ]),
    );
    await _navigate(tester, 'cards');
    final c = tester.gallery;
    List<String> ids() => [for (final card in c.savedCards) card.id];
    void reorder() => tester
        .widget<SliverReorderableList>(find.byType(SliverReorderableList))
        .onReorderItem!(0, 1);
    expect(ids(), ['a', 'b', 'c', 'd']);
    reorder();
    await tester.pumpAndSettle();
    expect(ids(), ['b', 'a', 'c', 'd']);
    for (var i = 0; i < 2; i++) {
      c.showOverlay(GalleryOverlay.delete, card: c.savedCards.first);
      await tester.pumpAndSettle();
      await tester.tapAndLoad(find.text('删除卡片'));
    }
    expect(ids(), ['c', 'd']);
    reorder();
    await tester.pumpAndSettle();
    expect(ids(), ['d', 'c']);
    await tester.tapAndLoad(find.text('撤回'));
    expect(ids(), ['b', 'd', 'c']);
    await tester.tapAndLoad(find.text('撤回'));
    expect(ids(), ['b', 'a', 'd', 'c']);
    await _unmount(tester);
  });

  testWidgets('侧栏花销只核对本时段币种，历史混币不影响今日或本月', (tester) async {
    final reader = _Reader(_CardKind.tu)
      ..transactions = [_Reader._transaction.toList()..[19] = 2];
    var now = DateTime(2024, 5, 2, 12);
    final fixture = await _showGallery(tester, reader: reader, now: () => now);
    await _read(tester, '开始读取', saveNew: true);
    final app = fixture.app;
    final capture = app.completedCardCapture!;
    final controller = tester.gallery;
    tester.view.physicalSize = const Size(1200, 900);
    await fixture.preferences.setGlance(
      GalleryGlanceConfig(
        types: const [
          GalleryGlanceType.todaySpending,
          GalleryGlanceType.monthSpending,
        ],
        hideAmounts: false,
      ),
    );
    await _settleIo(tester);
    final today = find.byKey(const ValueKey('gallery-glance-todaySpending'));
    final month = find.byKey(const ValueKey('gallery-glance-monthSpending'));
    void expectAmount(Finder item, String amount) {
      _expectIn(item, find.text(amount));
    }

    expectAmount(today, '¥10.00');
    expectAmount(month, '¥10.00');
    for (final (i, date) in [
      DateTime.utc(2024, 4, 30),
      DateTime.utc(2024, 5, 1),
      DateTime.utc(2024, 5, 2),
    ].indexed) {
      final snapshot = CardSessionSnapshot(
        context: const ArchiveContext(currencyCode: 'HKD', minorUnitDigits: 2),
        trips: [
          TransitTrip(
            time: date,
            amountFen: 220,
            currency: Currency.hkd,
            overdraftLimitFen: 0,
            isConsume: true,
            typeName: '消费',
            sequence: i + 2,
            terminalId: '010203040506',
          ),
        ],
      );
      await tester.runAsync(
        () => app.cardRepository.saveIdentity(
          fingerprint: capture.fingerprint,
          identity: capture.identity,
          readAt: date,
          sessionDataJson: snapshot.encode(),
        ),
      );
      await tester.waitUntil(
        () => controller.trips.length == i + 2,
        '当前卡片应收到完整交易历史',
      );
      await tester.pumpAndSettle();
      expectAmount(today, i < 2 ? '¥10.00' : '?');
      expectAmount(month, i < 1 ? '¥10.00' : '?');
    }
    now = DateTime(2024, 6, 2, 12);
    await tester.pump(const Duration(hours: 13));
    await tester.pumpAndSettle();
    expectAmount(today, '—');
    expectAmount(month, '—');
    await _unmount(tester);
  });

  testWidgets('侧栏花销区分只有充值、当月其他日期有未支持币种扣款和空月份', (tester) async {
    var now = DateTime(2024, 5, 2, 12);
    final fixture = await _showGallery(
      tester,
      reader: _Reader(_CardKind.tu)
        ..transactions = [_Reader._transaction.toList()..[9] = 0x02],
      now: () => now,
    );
    await _read(tester, '开始读取', saveNew: true);
    final app = fixture.app;
    final capture = app.completedCardCapture!;
    final controller = tester.gallery;
    expect(controller.trips.single['kind'], 'recharge');
    tester.view.physicalSize = const Size(1200, 900);
    await fixture.preferences.setGlance(
      GalleryGlanceConfig(
        types: const [
          GalleryGlanceType.todaySpending,
          GalleryGlanceType.monthSpending,
        ],
        hideAmounts: false,
      ),
    );
    await _settleIo(tester);
    void expectAmounts(String today, String month) {
      for (final (period, amount) in [('today', today), ('month', month)]) {
        final item = find.byKey(ValueKey('gallery-glance-${period}Spending'));
        _expectIn(item, find.text(amount));
      }
    }

    expectAmounts('—', '—');
    final date = DateTime.utc(2024, 5, 1, 14);
    final snapshot = CardSessionSnapshot(
      context: const ArchiveContext(currencyCode: 'USD', minorUnitDigits: 2),
      trips: [
        TransitTrip(
          time: date,
          amountFen: 220,
          currency: const Currency(code: 'USD', symbol: 'USD', unit: '美元'),
          overdraftLimitFen: 0,
          isConsume: true,
          typeName: '消费',
          sequence: 2,
          terminalId: '010203040506',
        ),
      ],
    );
    await tester.runAsync(
      () => app.cardRepository.saveIdentity(
        fingerprint: capture.fingerprint,
        identity: capture.identity,
        readAt: date,
        sessionDataJson: snapshot.encode(),
      ),
    );
    await tester.waitUntil(() => controller.trips.length == 2, '当前卡片应收到完整交易历史');
    await tester.pumpAndSettle();
    expectAmounts('—', '?');
    now = DateTime(2024, 6, 2, 12);
    await tester.pump(const Duration(hours: 13));
    await tester.pumpAndSettle();
    expectAmounts('—', '—');
    await _unmount(tester);
  });

  testWidgets('重读中断后侧栏花销不打开已失效的临时卡档案', (tester) async {
    final fixture = await _showGallery(tester);
    await _read(tester, '开始读取');
    final controller = tester.gallery;
    expect(controller.current.saved, isFalse);
    expect(fixture.app.pendingCardSave, isNotNull);
    fixture.native.noTag = true;
    await _read(tester, '再次读取');
    expect(find.text('读取失败，保留上次结果'), findsOneWidget);
    expect(fixture.app.pendingCardSave, isNull);
    tester.view.physicalSize = const Size(1200, 900);
    await tester.pumpAndSettle();
    await tester.tapKeyAndSettle(const ValueKey('gallery-rail-toggle'));
    await tester.tapKeyAndLoad(const ValueKey('gallery-glance-todaySpending'));
    expect(controller.page, GalleryPage.trips);
    expect(find.text('未找到这张卡片'), findsNothing);
    expect(find.text('暂无本次读取结果'), findsOneWidget);
    await _unmount(tester);
  });

  for (final fromHome in [false, true]) {
    testWidgets('侧栏多层返回恢复原卡片详情、栏目和恢复地址 首页入口=$fromHome', (tester) async {
      final fixture = await _showGallery(tester);
      final repo = fixture.repository;
      if (!fromHome) await _read(tester, '开始读取', saveNew: true);
      await tester.runAsync(
        () => repo.saveIdentity(
          fingerprint: 'wallet-b',
          identity: const CardArchiveIdentity(
            cardType: CardTypes.chinaTunion,
            officialName: '侧栏卡片 B',
          ),
          balanceFen: 555,
          currencyCode: 'CNY',
          readAt: _readAt,
        ),
      );
      final b = (await tester.savedCards(repo))!
          .singleWhere((card) => card.cardFingerprint == 'wallet-b');
      if (!fromHome) await _navigate(tester, 'cards');
      tester.view.physicalSize = const Size(1200, 900);
      await fixture.preferences.setGlance(
        GalleryGlanceConfig(
          types: const [
            GalleryGlanceType.knowledge,
            GalleryGlanceType.todaySpending,
            GalleryGlanceType.recentCard,
          ],
          hideAmounts: true,
        ),
      );
      await _settleIo(tester);
      final controller = tester.gallery;
      await tester.tapKeyAndLoad(const ValueKey('gallery-rail-toggle'));
      await tester.tapKeyAndLoad(
        fromHome
            ? const ValueKey('gallery-glance-recentCard')
            : ValueKey('wallet-card-${b.id}'),
      );
      expect(controller.navigationStack.last.cardId, b.id);
      expect(find.text('5.55'), findsOneWidget);
      await tester.tapAndSettle(find.text('卡片信息'));
      expect(controller.detailTab, 2);
      await tester.tap(find.byKey(const ValueKey('gallery-glance-knowledge')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(controller.page, GalleryPage.knowledge);
      if (!fromHome) {
        await tester.tapKeyAndLoad(
          const ValueKey('gallery-glance-todaySpending'),
        );
        expect(controller.navigationStack.last.cardId, controller.current.id);
        expect(controller.detailTab, 1);
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(controller.page, GalleryPage.knowledge);
      }
      await tester.binding.handlePopRoute();
      await _settleIo(tester);
      expect(controller.navigationStack.last.cardId, b.id);
      expect(controller.selectedCardId, b.id);
      expect(controller.detailTab, 2);
      expect(fixture.app.recoveryRoute, '/card/${b.id}');
      expect(find.text('未找到这张卡片'), findsNothing);
      _expectLabels(['5.55', '完整卡号']);
      await _unmount(tester);
    });
  }

  for (final item in ['recentCard', 'todaySpending']) {
    testWidgets('卡片详情点侧栏 $item 切换到另一张卡的详情和账本', (tester) async {
      final repo = (await _showGallery(tester)).repository;
      await _read(tester, '开始读取', saveNew: true);
      final original = (await tester.savedCards(repo))!.single;
      await tester.runAsync(
        () => repo.importDocuments([walletCard('b', balanceFen: 555)]),
      );
      await _navigate(tester, 'cards');
      tester.view.physicalSize = const Size(1200, 900);
      await _settleIo(tester);
      final controller = tester.gallery;
      await tester.tapKeyAndLoad(const ValueKey('wallet-card-b'));
      final previous = controller.navigationStack.last;
      expect(previous.cardId, 'b');
      expect(find.byTooltip('card-b 管理'), findsOneWidget);
      await tester.tapAndSettle(find.text('卡片信息'));
      expect(controller.detailTab, 2);
      await tester.tapKeyAndLoad(const ValueKey('gallery-rail-toggle'));
      await tester.tapKeyAndLoad(ValueKey('gallery-glance-$item'));
      expect(controller.selectedCardId, original.id);
      expect(controller.navigationStack.last.cardId, original.id);
      expect(controller.navigationStack.last.id, isNot(previous.id));
      expect(find.byTooltip('card-b 管理'), findsNothing);
      _expectKey(
        PageStorageKey(
          'gallery-${controller.generation}-detail-${original.id}',
        ),
      );
      expect(controller.detailTab, item == 'recentCard' ? 0 : 1);
      expect(controller.ledger(controller.selectedCard), isNotEmpty);
      await tester.popAndSettle();
      expect(controller.page, GalleryPage.cards);
      await _unmount(tester);
    });
  }

  testWidgets('卡包同一次会话返回后保留手动顺序和新增卡片', (tester) async {
    final repo = (await _showGallery(tester)).repository;
    await tester.runAsync(
      () => repo.importDocuments([walletCard('a'), walletCard('b')]),
    );
    await _navigate(tester, 'cards');
    final c = tester.gallery;
    List<String> ids() => [for (final card in c.savedCards) card.id];
    expect(ids(), ['a', 'b']);
    tester
        .widget<SliverReorderableList>(find.byType(SliverReorderableList))
        .onReorderItem!(0, 1);
    await tester.pumpAndSettle();
    expect(ids(), ['b', 'a']);
    await _navigate(tester, 'home');
    await tester.runAsync(() => repo.importDocuments([walletCard('c')]));
    await _navigate(tester, 'cards');
    expect(ids().where((id) => id != 'c'), ['b', 'a']);
    expect(ids(), contains('c'));
    await _unmount(tester);
  });

  testWidgets(
    'saved card information omits captured frame JSON and raw actions',
    (tester) async {
      final fixture = await _showGallery(tester);
      await _read(tester, '开始读取', saveNew: true);
      await tester.openLoadedWallet();
      final saved = (await tester.savedCards(fixture.repository))!.single;
      final snapshot = CardSessionSnapshot.decode(saved.sessionDataJson!)!;
      expect(
        snapshot.rawEvidence.any((row) => row['kind'] == 'physical_frame'),
        isTrue,
      );

      await tester.tapAndLoad(find.text(saved.displayName));
      await tester.tapAndSettle(find.text('卡片信息'));
      await tester.reveal(find.text('协议'));
      expect(find.text('完整卡号'), findsOneWidget);
      _expectLabels(['原始数据', '捕获时的原始读取证据'], findsNothing);
      expect(find.textContaining('physical_frame'), findsNothing);
      expect(find.byTooltip('复制原始数据'), findsNothing);
      expect(find.byTooltip('原始数据反馈预览'), findsNothing);
      await _unmount(tester);
    },
  );

  testWidgets('transit data parsing includes the 1.x expert fields', (
    tester,
  ) async {
    await _showGallery(tester);
    await _read(tester, '开始读取', saveNew: true);
    await tester.openTransitData();

    expect(find.text('交通应用信息'), findsOneWidget);
    _expectLabels(['钱包与余额', '读取内容', '应用序列号'], findsNothing);
    _expectLabels(['余额', '币种']);
    await tester.tapAndSettle(find.text('交通应用信息'));
    expect(find.text('应用类型标识'), findsOneWidget);
    final applicationType = find.text('应用类型标识');
    await tester.scrollGalleryTo(applicationType, 260);
    _expectLabels(['应用类型标识', '应用版本', '生效日期', '失效日期', '发卡机构 FCI']);

    final process = find.text('过程记录 · 0x1A / 0x1E');
    await tester.scrollGalleryTo(process, 260);
    await tester.reveal(process);
    await tester.tapAndSettle(process);
    expect(find.textContaining('未读取到过程记录'), findsOneWidget);

    final transactions = find.text('交易明细');
    await tester.scrollGalleryTo(transactions, 260);
    await tester.reveal(transactions);
    await tester.tapAndSettle(transactions);
    expect(find.textContaining('交易 1 ·'), findsOneWidget);
    _expectLabels(['交易序号', '终端编号', '终端解码', '原始数据']);

    await _unmount(tester);
  });

  testWidgets('2.x provider information uses the standard expert section', (
    tester,
  ) async {
    final fixture = await _showGallery(tester);
    fixture.native.historicalBytes = '4D 54 00 8C 00 30 86 65 12 34 56 78';
    await _read(tester, '开始读取', saveNew: true);
    await _navigate(tester, 'expert');

    _expectLabels([
      '机构信息',
      '芯片提供机构',
      'IC卡提供机构',
      '北京清华同方微电子（008C）',
      '金邦达（8665）',
    ]);

    await tester.tapAndSettle(find.text('机构信息'));
    expect(find.text('芯片提供机构'), findsNothing);
    await tester.tapAndSettle(find.text('机构信息'));
    expect(find.text('芯片提供机构'), findsOneWidget);

    await _unmount(tester);
  });

  testWidgets('expert read time uses the device-local instant', (tester) async {
    final fixture = await _showGallery(tester);
    fixture.native.readAt = DateTime.utc(2026, 11, 21, 2, 42);
    await _read(tester, '开始读取', saveNew: true);
    await _navigate(tester, 'expert');

    final local = fixture.native.readAt.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    final expected =
        '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
    await tester.scrollGalleryTo(find.text('读取时间'), 260);
    await tester.reveal(find.text('读取时间'));
    expect(find.text('读取时间'), findsOneWidget);
    expect(find.text(expected), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('苏州计次卡逐笔显示扣次和充次，文本和 JSON 导出均保留次数', (tester) async {
    final reader = _SuzhouHomeReader()
      ..withCika = true
      ..cikaCount = 1
      ..walletLog = [(7, 0x09), (6, 0x12)];
    final fixture = await _showGallery(tester, reader: reader);
    await _read(tester, '开始读取', saveNew: true);
    final controller = tester.gallery;
    final counted = controller.trips.where((r) => r['source'] == '苏州计次卡流水');
    expect(counted.map((r) => r['amount']), unorderedEquals(['-1 次', '+1 次']));
    final repo = fixture.repository;
    final card = (await tester.savedCards(repo))!.single;
    final history = (await tester.runAsync(
      () => ArchiveHistory(repo).load(card.id),
    ))!;
    expect(counted.map((r) => r['title']), unorderedEquals(['扣次', '充次']));
    final rows = projectArchiveRecords([history])
        .where((r) => r['amount_unit'] == '次');
    expect(rows.map((r) => r['record_type']), unorderedEquals(['扣次', '充次']));
    expect(
      rows.every((r) => r['amount'] == null && r['currency'] == null),
      isTrue,
    );
    final text = buildArchiveHistoryExport([history]);
    expect(text, contains('次数变化 -1 次'));
    expect(text, contains('次数变化 +1 次'));
    await _navigate(tester, 'trips');
    _expectLabels(['-1 次', '+1 次']);
    await _unmount(tester);
  });

  testWidgets('本月消费在午夜切换到新月份，手动翻到的历史月份保持不变', (tester) async {
    var now = DateTime(2026, 12, 31, 23, 59, 30);
    Future<void> resumeAt(DateTime after) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      now = after;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    }

    final fixture = await _showGallery(tester, now: () => now);
    await tester.readAndOpenSpending(fixture);
    final monthButton = find.byKey(const ValueKey('spending-period-month'));
    await tester.tapAndSettle(monthButton);
    const firstMonth = '2026-12-01 ～ 2026-12-31';
    expect(find.text(firstMonth), findsOneWidget);
    now = DateTime(2027, 1, 1, 0, 0, 1);
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.text('2027-01-01 ～ 2027-01-31'), findsOneWidget);
    bool selected() => tester
        .getSemantics(monthButton)
        .flagsCollection
        .isSelected
        .toBoolOrNull()!;
    expect(selected(), isTrue);
    await tester.tapAndSettle(find.byTooltip('上一时段'));
    expect(find.text(firstMonth), findsOneWidget);
    expect(selected(), isFalse);
    await resumeAt(DateTime(2027, 2, 1));
    expect(find.text(firstMonth), findsOneWidget);
    await tester.tapAndSettle(monthButton);
    expect(find.text('2027-02-01 ～ 2027-02-28'), findsOneWidget);
    expect(selected(), isTrue);
    await tester.tapKeyAndSettle(const ValueKey('spending-period-week'));
    await resumeAt(DateTime(2027, 2, 8));
    expect(find.text('2027-02-08 ～ 2027-02-14'), findsOneWidget);
    await tester.tapKeyAndSettle(const ValueKey('spending-period-year'));
    await resumeAt(DateTime(2028, 1, 1));
    expect(find.text('2028-01-01 ～ 2028-12-31'), findsOneWidget);
    await _unmount(tester);
  });

  Future<void> openFieldSpending(
    WidgetTester tester,
    List<(String, String)> debits,
  ) async {
    final fixture = await _showGallery(
      tester,
      now: () => DateTime(2026, 11, 30, 12),
    );
    const id = 'large-field-card';
    await tester.runAsync(
      () => fixture.repository.importDocuments([
        CardArchiveDocument(
          card: const SavedCard(
            id: id,
            cardFingerprint: 'json-import:large-field-card',
            cardType: CardTypes.importedJson,
            identificationSource: 'fields',
            createdAt: 1,
            updatedAt: 1,
          ),
          batches: const [],
          fieldObservationTimes: const {},
          importedRecords: [
            for (final (date, amount) in debits)
              {
                'time': date,
                'record_type': '公交',
                'amount': '-$amount',
                'currency': 'CNY',
              },
          ],
        ),
      ]),
    );
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
    await tester.tapAndSettle(find.text('消费统计'));
  }

  for (final (amount, expected) in [
    ('80000000000000000.00', '¥80,000,000,000,000,000.00'),
    ('92233720368547758.07', '¥92,233,720,368,547,758.07'),
  ]) {
    testWidgets('单笔可表示的大额字段记录不使消费趋势崩溃，金额 $amount', (tester) async {
      await openFieldSpending(tester, [('2026-11-30', amount)]);
      expect(tester.takeException(), isNull);
      expect(find.text('消费趋势'), findsOneWidget);
      _expectIn(
        find.byKey(const ValueKey('spending-overview')),
        find.text(expected),
        findsNWidgets(2),
      );
      await _unmount(tester);
    });
  }

  testWidgets('总额超限时提示缩小时段，切换到本月可看正常消费', (tester) async {
    await openFieldSpending(tester, [
      ('2026-10-01', '50000000000000000.00'),
      ('2026-10-02', '50000000000000000.00'),
      ('2026-11-01', '1.25'),
    ]);
    final overview = find.byKey(const ValueKey('spending-overview'));
    final warning = find.text('消费总额超出显示范围');
    expect(warning, findsOneWidget);
    expect(overview, findsNothing);
    await tester.tapAndSettle(find.text('本月'));
    expect(warning, findsNothing);
    _expectIn(overview, find.text('¥1.25'));
    await tester.tapAndSettle(find.byTooltip('上一时段'));
    expect(warning, findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('混币时说明不能合计，切换月份区分可统计、暂不支持和没有扣款', (tester) async {
    final fixture = await _showGallery(
      tester,
      now: () => DateTime(2026, 11, 30, 12),
    );
    const id = 'mixed-field-card';
    await tester.runAsync(
      () => fixture.repository.importDocuments([
        CardArchiveDocument(
          card: const SavedCard(
            id: id,
            cardFingerprint: 'json-import:mixed-field-card',
            cardType: CardTypes.importedJson,
            customName: '混币导入',
            identificationSource: 'fields',
            createdAt: 1,
            updatedAt: 1,
          ),
          batches: const [],
          fieldObservationTimes: const {},
          importedRecords: const [
            {
              'time': '2026-11-30',
              'record_type': '公交',
              'amount': '-1.25',
              'currency': 'CNY',
            },
            {
              'time': '2026-12-01',
              'record_type': '地铁',
              'amount': '-100',
              'currency': 'JPY',
            },
            {
              'time': '2027-01-04',
              'record_type': '公交',
              'amount': '-1.05',
              'currency': 'USD',
            },
          ],
        ),
      ]),
    );
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
    await tester.tapAndSettle(find.text('消费统计'));
    final warning = find.textContaining('币种或金额单位不同');
    final unsupported = find.textContaining('暂不支持合计');
    expect(warning, findsOneWidget);
    expect(unsupported, findsNothing);
    _expectLabels(['0 次', '暂无支出数据'], findsNothing);
    await tester.tapAndSettle(find.text('本月'));
    expect(warning, findsNothing);
    final summary = find.byKey(const ValueKey('spending-overview'));
    _expectIn(summary, find.text('¥1.25'));
    _expectIn(summary, find.text('1 次'));
    await tester.tapAndSettle(find.byTooltip('下一时段'));
    _expectIn(summary, find.textContaining('100'));
    await tester.tapAndSettle(find.byTooltip('下一时段'));
    expect(find.text('2027-01-01 ～ 2027-01-31'), findsOneWidget);
    _expectLabels(['0 次', '暂无支出数据'], findsNothing);
    expect(summary, findsNothing);
    expect(warning, findsNothing);
    expect(unsupported, findsOneWidget);
    expect(find.textContaining('最近交易中查看明细'), findsOneWidget);
    await tester.tapAndSettle(find.byTooltip('下一时段'));
    expect(find.text('2027-02-01 ～ 2027-02-28'), findsOneWidget);
    expect(unsupported, findsNothing);
    expect(warning, findsNothing);
    _expectIn(summary, find.text('0 次'));
    await tester.tapAndSettle(find.byTooltip('上一时段'));
    expect(unsupported, findsOneWidget);
    await tester.tapAndSettle(find.text('全部'));
    expect(warning, findsOneWidget);
    expect(unsupported, findsNothing);
    await tester.tapAndSettle(find.text('最近交易'));
    expect(find.textContaining('1.05 USD'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('苏州市民卡消费统计只汇总钱包扣款，排除充值和同卡计次', (tester) async {
    final reader = _SuzhouHomeReader()
      ..withCika = true
      ..walletLog = [(7, 0x09), (6, 0x01)];
    final fixture = await _showGallery(tester, reader: reader);
    await tester.readAndOpenSpending(fixture);
    final summary = find.byKey(const ValueKey('spending-overview'));
    _expectIn(summary, find.text('¥10.00'), findsWidgets);
    _expectIn(summary, find.text('0 次'));
    await _unmount(tester);
  });

  test('苏州钱包与计次应用换槽重读，分别保留交易且不随槽号重复导出', () async {
    final reader = _SuzhouHomeReader()
      ..withCika = true
      ..walletLog = [(7, 0x09), (6, 0x01)];
    final app = _Fixture(reader: reader).app;
    addTearDown(app.dispose);
    await app.init();
    await app.setAutoSaveEnabled(true);
    await app.scanOnceForGallery();
    final first = (await app.cardRepository.getAllCards()).single;
    final archive = ArchiveHistory(app.cardRepository);
    final initial = await archive.load(first.id);
    expect(initial.localCardRecords, hasLength(4));
    reader.readAt = reader.readAt.add(const Duration(days: 1));
    reader.walletLog = [(8, 0x09), ...reader.walletLog];
    await app.scanOnceForGallery();
    final history = await archive.load(first.id);
    expect(history.batches, hasLength(2));
    expect(history.localCardRecords, hasLength(6));
    final rows = projectArchiveRecords([history]);
    expect(
      rows.where((r) => r['amount_unit'] == '分').map((r) => r['amount']),
      unorderedEquals(['-10.00', '-10.00', '10.00']),
    );
    final counted = rows.where((r) => r['amount_unit'] == '次');
    expect(counted, hasLength(3));
    expect(counted.every((r) => r['amount'] == null), isTrue);
  });

  for (final withTu in [false, true]) {
    testWidgets('深圳通本地钱包的扣款计入消费，充值不抵扣也不猜乘车次数 TU=$withTu', (tester) async {
      final fixture = await _showGallery(
        tester,
        shenzhen: true,
        tuWallet: withTu,
      );
      await tester.readAndOpenSpending(fixture);
      final summary = find.byKey(const ValueKey('spending-overview'));
      _expectIn(summary, find.text('¥3.00'), findsWidgets);
      _expectIn(summary, find.text('0 次'));
      await _unmount(tester);
    });

    test('深圳通换槽重读不重复列出旧流水，保留同批独立槽位与新序号 TU=$withTu', () async {
      final reader = _ShenzhenReader(withTu: withTu)
        ..walletLog = [(0x17, 0x09), (0x17, 0x09), (0x16, 0x02)];
      final app = _Fixture(reader: reader).app;
      addTearDown(app.dispose);
      await app.init();
      await app.setAutoSaveEnabled(true);
      await app.scanOnceForGallery();
      reader.readAt = reader.readAt.add(const Duration(days: 1));
      reader.walletLog = [(0x18, 0x09), ...reader.walletLog];
      await app.scanOnceForGallery();
      final card = (await app.cardRepository.getAllCards()).single;
      final history = await ArchiveHistory(app.cardRepository).load(card.id);
      expect(history.batches, hasLength(2));
      expect(history.localCardRecords, hasLength(4));
      final rows = projectArchiveRecords([history]);
      expect(
        rows.map((row) => row['amount']),
        unorderedEquals(['-3.00', '-3.00', '-3.00', '3.00']),
      );
    });
  }

  for (final size in [28, 0]) {
    for (final shortFirst in [false, true]) {
      test('双应用深圳通副卡信息短读不重复计算同一扣款 size=$size first=$shortFirst', () async {
        final reader = _ShenzhenReader(withTu: true);
        final app = _Fixture(reader: reader).app;
        addTearDown(app.dispose);
        await app.init();
        await app.setAutoSaveEnabled(true);
        await app.setArchiveConflictPolicy(ArchiveConflictPolicy.overwrite);
        for (final partial in [shortFirst, !shortFirst]) {
          reader.basicLength = partial ? size : 32;
          reader.readAt = reader.readAt.add(const Duration(days: 1));
          await app.scanOnceForGallery();
          final wallet = app.parsedCard!.localCard!;
          expect(wallet.info.cardNumber.isEmpty, partial);
          expect(wallet.trips, hasLength(2));
        }
        final card = (await app.cardRepository.getAllCards()).single;
        final history = await ArchiveHistory(app.cardRepository).load(card.id);
        expect(history.batches, hasLength(2));
        expect(projectGalleryArchiveSpending(history).total, 300);
        expect(history.localCardRecords, hasLength(2));
        expect(
          projectArchiveRecords([history]).map((row) => row['amount']),
          unorderedEquals(['-3.00', '3.00']),
        );
        expect(
          history.batches.map((batch) {
            final ext = batch.decoded.snapshot!.extensions['shenzhenTong'];
            return (ext as Map)['cardNumber'];
          }),
          unorderedEquals(['', '4045620583']),
        );
      });
    }
  }

  test('双应用深圳通副钱包编号冲突时不合并同样的扣款', () async {
    final reader = _ShenzhenReader(withTu: true);
    final app = _Fixture(reader: reader).app;
    addTearDown(app.dispose);
    await app.init();
    await app.setAutoSaveEnabled(true);
    await app.setArchiveConflictPolicy(ArchiveConflictPolicy.overwrite);
    for (final (size, firstByte) in [(32, 0x67), (28, 0x68), (32, 0x69)]) {
      reader.basicLength = size;
      reader.numberByte = firstByte;
      reader.readAt = reader.readAt.add(const Duration(days: 1));
      await app.scanOnceForGallery();
      final card = (await app.cardRepository.getAllCards()).single;
      final history = await ArchiveHistory(app.cardRepository).load(card.id);
      expect(
        projectGalleryArchiveSpending(history).total,
        300 * history.batches.length,
      );
    }
  });

  testWidgets('2.x shows the Shenzhen local wallet when TU balance is absent', (
    tester,
  ) async {
    final fixture = await _showGallery(tester, shenzhen: true);
    await _read(tester, '开始读取');

    expect(fixture.app.parsedCard?.parserId, CardParserIds.shenzhenTunion);
    expect(fixture.app.parsedCard?.info.balanceFen, isNull);
    expect(fixture.app.parsedCard?.localCard?.info.observedBalance, 12345);
    expect(find.text('余额未知'), findsNothing);
    expect(find.text('123.45'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image ==
                const AssetImage('assets/gallery/shenzhen-tong-logo.png'),
      ),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('交通联合 CHINA T-UNION'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('2.x shows a standalone Shenzhen local wallet balance', (
    tester,
  ) async {
    final fixture = await _showGallery(tester, shenzhen: true, tuWallet: false);
    await _read(tester, '开始读取');

    expect(fixture.app.parsedCard?.parserId, CardParserIds.localCard);
    expect(fixture.app.parsedCard?.localCard?.info.observedBalance, 12345);
    expect(find.text('余额未知'), findsNothing);
    expect(find.text('123.45'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image ==
                const AssetImage('assets/gallery/shenzhen-tong-logo.png'),
      ),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('交通联合 CHINA T-UNION'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('重读失败后从卡包改名和删除不受首页上次结果影响，且可撤回', (tester) async {
    final fixture = await _showGallery(tester);
    final repo = fixture.repository;
    await _read(tester, '开始读取', saveNew: true);
    final saved = (await tester.savedCards(repo))!.single;
    final controller = tester.gallery;
    final balance = controller.current.rawBalance;
    fixture.native.noTag = true;
    await _read(tester, '再次读取');
    expect(find.text('读取失败，保留上次结果'), findsOneWidget);
    expect(controller.trips, isEmpty);
    await _navigate(tester, 'cards');
    await tester.tapKeyAndLoad(ValueKey('wallet-card-${saved.id}'));
    await tester.tapAndSettle(find.byTooltip('${saved.displayName} 管理'));
    await tester.tapAndSettle(find.text('重命名'));
    await tester.enterText(find.byType(TextField), '新卡名');
    await tester.tapAndLoad(find.widgetWithText(FilledButton, '确认'));
    expect((await tester.savedCards(repo))!.single.displayName, '新卡名');
    await tester.waitUntil(
      () => controller.savedCards.singleOrNull?.name == '新卡名',
      '卡包和详情应接收重命名后的档案',
    );
    expect(controller.ledger(controller.selectedCard), isNotEmpty);
    await tester.tapKeyAndSettle(const ValueKey('gallery-feedback-dismiss'));
    await tester.tapAndSettle(find.byTooltip('新卡名 管理'));
    await tester.tapAndSettle(find.text('删除本卡'));
    await tester.tapAndLoad(find.text('删除卡片'));
    expect(await tester.savedCards(repo), isEmpty);
    await tester.waitUntil(
      () => controller.savedCards.isEmpty,
      '首页上次读卡的摘要不能继续出现在卡包中',
    );
    expect(find.text('还没有保存的卡片'), findsOneWidget);
    expect(controller.current.rawBalance, balance);
    expect(controller.trips, isEmpty);
    await tester.tapAndLoad(find.text('撤回'));
    await tester.waitUntil(
      () => controller.savedCards.singleOrNull?.name == '新卡名',
      '撤回后恢复刚改名的卡片',
    );
    await _unmount(tester);
  });

  for (final systemBack in [false, true]) {
    testWidgets('裁切中目标卡已移除，确认失效且一次关闭可返回 systemBack=$systemBack', (
      tester,
    ) async {
      final repo = (await _showGallery(tester)).repository;
      await tester.runAsync(() => repo.importDocuments([walletCard('b')]));
      await _navigate(tester, 'cards');
      final controller = tester.gallery;
      controller.showOverlay(
        GalleryOverlay.face,
        card: controller.cards.singleWhere((card) => card.id == 'b'),
      );
      await _settleIo(tester);
      controller.beginFaceCrop(
        'b',
        customFace().image!,
        const Size.square(512),
      );
      controller.updateFaceCrop(detail: const GalleryFaceCrop(scale: 2));
      final draft = controller.faceCrop!;
      await tester.pumpAndSettle();
      await tester.tapAndSettle(find.text('重置全部'));
      final action = find.byKey(const ValueKey('gallery-feedback-action'));
      final reset = tester.widget<TextButton>(action).onPressed!;
      await tester.runAsync(() => repo.deleteCardWithUndo('b'));
      await tester.waitForText('未找到这张卡片', '删除已完成，裁切器应退出');
      await tester.pumpAndSettle();
      expect(controller.faceCrop, isNull);
      expect(action, findsNothing);
      reset();
      expect(draft.detail.scale, 2);
      if (systemBack) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.byTooltip('关闭').last);
      }
      await _settleIo(tester);
      expect(controller.overlay, isNull);
      expect(controller.page, GalleryPage.cards);
      expect(find.text('未找到这张卡片'), findsNothing);
      await _unmount(tester);
    });
  }

  testWidgets('删除另一张卡期间打开的卡面颜色和裁切不能写到首页卡片', (tester) async {
    final store = _MemoryFaceStore();
    final repo = (await _showGallery(tester, faceStore: store)).repository;
    await _read(tester, '开始读取', saveNew: true);
    final original = (await tester.savedCards(repo))!.single;
    await tester.runAsync(() => repo.importDocuments([walletCard('b')]));
    await _navigate(tester, 'cards');
    final controller = tester.gallery;
    expect(controller.current.id, original.id);
    final face = controller.current.face;
    final snapshot = store.values[original.id];
    controller.showOverlay(
      GalleryOverlay.delete,
      card: controller.cards.singleWhere((card) => card.id == 'b'),
    );
    await tester.pumpAndSettle();
    final gate = store.readGate = Completer<void>();
    late final VoidCallback commitColor;
    late final VoidCallback commit;
    try {
      final reads = store.reads.length;
      await tester.tap(find.text('删除卡片'));
      await tester.waitUntil(() => store.reads.length > reads, '等待删除前的卡面备份');
      store.readGate = null;
      await tester.pumpAndSettle();
      final row = tester.getRect(find.byKey(const ValueKey('wallet-card-b')));
      await tester.swipeWalletRow(row);
      await tester.tapKeyAndLoad(const ValueKey('wallet-face-b'));
      expect(controller.navigationStack.last.cardId, 'b');
      controller.beginFaceCrop(
        'b',
        customFace().image!,
        const Size.square(512),
      );
      controller.exitFaceCrop();
      await tester.pumpAndSettle();
      VoidCallback action(String label) => tester
          .widget<TextButton>(find.widgetWithText(TextButton, label))
          .onPressed!;
      commit = action('完成');
      await tester.enterFaceHex('#581DAB');
      commitColor = action('完成');
    } finally {
      gate.complete();
    }
    await tester.waitUntil(
      () => controller.cards.every((card) => card.id != 'b'),
      '被删除的卡片应从卡包移除',
    );
    await tester.pumpAndSettle();
    // Even a callback queued by the previous frame must still target B.
    commit();
    commitColor();
    await _settleIo(tester);
    expect(store.values[original.id], same(snapshot));
    expect(controller.current.face, face);
    expect(controller.current.image, isNull);
    expect(store.values.containsKey('b'), isFalse);
    expect(find.text('未找到这张卡片'), findsOneWidget);
    expect(find.text('从相册选择图片'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('删除另一张卡期间打开的重命名不能写到首页卡片', (tester) async {
    final store = _MemoryFaceStore();
    final repo = (await _showGallery(tester, faceStore: store)).repository;
    await _read(tester, '开始读取', saveNew: true);
    final original = (await tester.savedCards(repo))!.single;
    await tester.runAsync(() => repo.importDocuments([walletCard('b')]));
    await _navigate(tester, 'cards');
    final controller = tester.gallery;
    expect(controller.current.id, original.id);
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-b'));
    final menu = find.byTooltip('card-b 管理');
    await tester.tapAndSettle(menu);
    await tester.tapAndSettle(find.text('删除本卡'));
    final gate = store.readGate = Completer<void>();
    try {
      await tester.tapAndSettle(find.text('删除卡片'));
      await tester.tapAndSettle(menu);
      await tester.tapAndSettle(find.text('重命名'));
      expect(controller.navigationStack.last.cardId, 'b');
      expect(find.byType(TextField), findsOneWidget);
    } finally {
      gate.complete();
    }
    await tester.waitUntil(
      () => controller.cards.every((card) => card.id != 'b'),
      '被删除的卡片应从卡包移除',
    );
    await tester.pumpAndSettle();
    // A submit dispatched from the old form must never fall back to A.
    controller.rename('仅用于第二张卡');
    await _settleIo(tester);
    final remaining = (await tester.savedCards(repo))!.single;
    expect(remaining.id, original.id);
    expect(remaining.displayName, original.displayName);
    expect(find.byType(TextField), findsNothing);
    await _unmount(tester);
  });

  testWidgets(
    '2.x manually saves, shows frozen history, renames and confirms delete',
    (tester) async {
      final fixture = await _showGallery(tester);
      final app = fixture.app;
      await _read(tester, '开始读取');
      expect(await tester.savedCards(app.cardRepository), isEmpty);
      await tester.tapAndLoad(find.text('保存到卡包'));
      expect(find.byType(TextField), findsNothing);
      expect(find.text('重命名'), findsOneWidget);
      await tester.tapKeyAndSettle(const ValueKey('gallery-feedback-dismiss'));
      expect(app.pendingCardSave, isNull);
      final card = (await tester.savedCards(app.cardRepository))!.single;

      await tester.openLoadedWallet();
      await tester.tapAndLoad(find.text(card.displayName));
      expect(find.text('最近交易'), findsOneWidget);
      _expectKey(const ValueKey('gallery-transaction'));
      expect(find.text('公交'), findsNothing);
      await tester.tapAndSettle(find.text('消费统计'));
      expect(find.text('总消费'), findsOneWidget);
      expect(find.text('¥10.00'), findsWidgets);

      await tester.tapAndSettle(find.text('卡片信息'));
      await tester.tapAndSettle(find.byTooltip('${card.displayName} 管理'));
      // The save confirmation survives navigation and can cover the top menu item.
      if (find.text('已保存到卡包').evaluate().isNotEmpty) {
        await tester.tapKeyAndSettle(
          const ValueKey('gallery-feedback-dismiss'),
        );
      }
      await tester.tapAndSettle(find.text('重命名'));
      await tester.enterText(find.byType(TextField), '阶段二档案');
      await tester.tapAndLoad(find.widgetWithText(FilledButton, '确认'));
      final renamed = (await tester.savedCards(app.cardRepository))!.single;
      expect(renamed.id, card.id);
      expect(renamed.sessionDataJson, card.sessionDataJson);
      expect(renamed.displayName, '阶段二档案');
      final bytes = (await tester.runAsync(
        () => rootBundle.load('assets/icon/app_icon.png'),
      ))!.buffer.asUint8List();
      final face = tester.gallery.selectedCard
        ..image = bytes
        ..imageSize = const Size(64, 64)
        ..detailCrop = const GalleryFaceCrop(scale: 1.5);
      await fixture.preferences.saveFaceImage(face);
      final faceStore = fixture.preferences.faceStore;

      final cardMenu = find.byWidgetPredicate(
        (widget) =>
            widget is Tooltip && (widget.message?.endsWith(' 管理') ?? false),
      );
      await _dismissFeedback(tester);
      await tester.tapAndSettle(cardMenu);
      await tester.tapAndSettle(find.text('删除本卡'));
      await tester.tapAndSettle(find.widgetWithText(TextButton, '取消'));
      expect(await tester.savedCards(app.cardRepository), hasLength(1));
      await tester.tapAndSettle(cardMenu);
      await tester.tapAndSettle(find.text('删除本卡'));
      expect(await tester.savedCards(app.cardRepository), [renamed]);
      final originalRows = await tester.runAsync(
        () => app.cardRepository.getArchiveRows(card.id),
      );
      await tester.tapAndLoad(find.text('删除卡片'));
      expect(await tester.savedCards(app.cardRepository), isEmpty);
      expect(find.text('还没有保存的卡片'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(await faceStore.read(card.id), isNull);
      await tester.tapAndLoad(find.text('撤回'));
      final restoredRows = await tester.runAsync(
        () => app.cardRepository.getArchiveRows(card.id),
      );
      expect(restoredRows!.card, renamed);
      expect(restoredRows.batches, originalRows!.batches);
      final restoredFace = await faceStore.read(card.id);
      expect(restoredFace?.image, bytes);
      expect(restoredFace?.detail.scale, 1.5);
      expect(find.text(renamed.displayName), findsOneWidget);
      await _unmount(tester);
    },
  );

  for (final (supported, expected) in <(bool?, String)>[
    (true, '及部分 FeliCa 卡片'),
    (false, '此设备不支持 FeliCa 识别'),
    (null, '无法确认此设备是否支持 FeliCa 识别'),
  ]) {
    testWidgets(
      'home distinguishes FeliCa capability $supported, NFC off and absent hardware',
      (tester) async {
        final states = _adapterStates();
        const channel = MethodChannel('transit_card_analyzer/nfc');
        final messenger = tester.binding.defaultBinaryMessenger;
        int capabilityRequests = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'getFelicaReaderSupport');
          capabilityRequests++;
          return supported;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final fixture = await _showGallery(
          tester,
          nfcAdapterStates: states.stream,
          felicaReaderSupport: () => getFelicaReaderSupport(isAndroid: true),
        );
        expect(capabilityRequests, 1);
        expect(find.textContaining(expected), findsOneWidget);
        states.add(NfcAdapterState.disabled);
        await tester.pumpAndSettle();
        expect(find.text('请先打开系统 NFC'), findsOneWidget);
        expect(fixture.app.felicaReaderSupported, supported);
        states.add(NfcAdapterState.unavailable);
        await tester.pumpAndSettle();
        expect(find.text('该手机不支持NFC识别'), findsOneWidget);
        expect(fixture.app.felicaReaderSupported, isFalse);
        final start = find.widgetWithText(TextButton, '开始读取');
        expect(tester.widget<TextButton>(start).onPressed, isNull);
        expect(fixture.native.discoveries, 0);
        await _unmount(tester);
      },
    );
  }

  testWidgets(
    'turning NFC off ends the waiting prompt and turning it on restores manual reading',
    (tester) async {
      final states = _adapterStates();
      final fixture = await _showGallery(
        tester,
        kind: _CardKind.suica,
        nfcAdapterStates: states.stream,
      );
      final start = find.widgetWithText(TextButton, '开始读取');
      final response = fixture.native.response = Completer<NfcScanResult?>();
      await tester.tap(start);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      _expectKey(const ValueKey('home-read-progress'));

      states.add(NfcAdapterState.disabled);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('请先打开系统 NFC'), findsOneWidget);
      _expectKey(const ValueKey('home-read-progress'), findsNothing);
      expect(tester.widget<TextButton>(start).onPressed, isNull);

      states.add(NfcAdapterState.enabled);
      await tester.pumpAndSettle();
      expect(tester.widget<TextButton>(start).onPressed, isNotNull);
      expect(fixture.native.discoveries, 1);
      response.complete(fixture.native.tag);
      fixture.native.response = null;
      await tester.pumpAndSettle();
      expect(fixture.app.hasCompletedRead, isFalse);
      await _read(tester, '开始读取');
      expect(find.text('1,000'), findsWidgets);

      states.add(NfcAdapterState.disabled);
      await tester.pumpAndSettle();
      expect(find.text('1,000'), findsWidgets);
      expect(find.textContaining('请先打开系统 NFC'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '再次读取'))
            .onPressed,
        isNull,
      );
      await _unmount(tester);
    },
  );

  for (final reduceMotion in [false, true]) {
    testWidgets(
      'reading shows a determinate bar while a percentage exists, reduce=$reduceMotion',
      (tester) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: reduceMotion);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        final firstExchange = Completer<void>();
        final card = _Reader(_CardKind.tu);
        final reader = _Reader(
          _CardKind.tu,
          replayApdu: (frame) async {
            await firstExchange.future;
            return card.transceive(frame);
          },
        );
        final fixture = await _showGallery(tester, reader: reader);
        final app = fixture.app;
        final bar = find.byKey(const ValueKey('home-read-progress'));
        LinearProgressIndicator indicator() =>
            tester.widget<LinearProgressIndicator>(bar);
        final response = fixture.native.response = Completer<NfcScanResult?>();
        await tester.tap(find.widgetWithText(TextButton, '开始读取'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        // Discovery is still pending: no percentage exists, so the bar loops.
        expect(indicator().value, isNull);
        expect(find.text('正在等待 NFC 卡片'), findsOneWidget);
        expect(find.textContaining('正在读取余额与行程'), findsNothing);
        expect(indicator().semanticsLabel, '正在等待 NFC 卡片');
        expect(indicator().semanticsValue, isNull);
        expect(find.text('42%'), findsNothing);
        // The caption row is already reserved, so the bar itself does not move.
        final loopTop = tester.getTopLeft(bar).dy;

        response.complete(fixture.native.tag);
        fixture.native.response = null;
        await tester.idle();
        await tester.pump();
        expect(app.scan.tag, isNotNull);
        expect(app.readProgress, isNull);
        expect(find.textContaining('正在读取余额与行程'), findsOneWidget);
        expect(find.text('正在等待 NFC 卡片'), findsNothing);
        expect(indicator().semanticsLabel, '正在读取卡片');
        expect(indicator().semanticsValue, '读取中');

        // ScanController.progress carries the reader's own percentage; the next
        // notification (here a settings toggle) repaints the prompt with it.
        app.scan.progress = 42;
        await app.setHapticEnabled(!app.hapticEnabled);
        await tester.pump();
        expect(indicator().value, .42);
        expect(indicator().semanticsValue, '42%');
        expect(find.text('42%'), findsOneWidget);
        expect(tester.getTopLeft(bar).dy, loopTop);
        app.scan.progress = 80;
        await app.setHapticEnabled(!app.hapticEnabled);
        await tester.pump();
        expect(indicator().value, .8);
        expect(find.text('80%'), findsOneWidget);
        expect(tester.getTopLeft(bar).dy, loopTop);

        firstExchange.complete();
        await tester.waitUntil(
          () => tester.gallery.readState == GalleryReadState.success,
          '档案与卡面就绪后结束读卡进度，减少动画模式也不依赖持续刷帧',
        );
        await tester.pumpAndSettle();
        expect(app.hasCompletedRead, isTrue, reason: '${app.error}');
        expect(bar, findsNothing);
        expect(find.text('80%'), findsNothing);
        await _unmount(tester);
      },
    );
  }

  testWidgets('后台整理完旧卡后回到前台仍可选择更新', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final fixture = await _showGallery(tester);
    final app = fixture.app;
    await _read(tester, '开始读取', saveNew: true);
    await app.setArchiveConflictPolicy(ArchiveConflictPolicy.ask);
    fixture.native.balanceFen = 8000;
    fixture.native.readAt = _readAt.add(const Duration(minutes: 1));
    final processing = Completer<void>();
    final entered = Completer<void>();
    final complete = app.scan.onCompleted!;
    app.scan.onCompleted = (result, id, time, current) async {
      entered.complete();
      await processing.future;
      await complete(result, id, time, current);
    };
    await tester.tap(find.widgetWithText(TextButton, '再次读取'));
    await tester.waitUntil(() => entered.isCompleted, '进入本地整理');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    processing.complete();
    try {
      await tester.waitUntil(
        () => !app.scanning && app.archive.matchedCard != null,
        '识别已有卡片',
      );
      await tester.pump(const Duration(seconds: 12));
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await tester.pumpAndSettle();
    expect(find.text('更新'), findsOneWidget);
    await tester.tapAndLoad(find.text('更新'));
    final cards = await tester.savedCards(app.cardRepository);
    expect(cards!.single.balanceFen, 8000);
    await _unmount(tester);
  });

  for (final pause in [true, false]) {
    testWidgets('已读完卡片的本地整理遇到${pause ? "切后台" : "关闭 NFC"}仍保留结果', (tester) async {
      _size(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final states = _adapterStates();
      final fixture = _Fixture(
        kind: _CardKind.suica,
        nfcAdapterStates: states.stream,
      );
      final app = fixture.app;
      final processing = Completer<void>();
      final entered = Completer<void>();
      final complete = app.scan.onCompleted!;
      app.scan.onCompleted = (result, id, time, current) async {
        entered.complete();
        await processing.future;
        await complete(result, id, time, current);
      };
      await tester.mountAndSettle(appWithoutUpdates(app));
      states.add(NfcAdapterState.enabled);
      await tester.tap(find.text('开始读取'));
      await tester.waitUntil(() => entered.isCompleted, '进入本地整理');
      expect(fixture.native.closes, 1);
      expect(app.pendingCardSave, isNull);
      if (pause) {
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
      } else {
        states.add(NfcAdapterState.disabled);
        states.add(NfcAdapterState.enabled);
      }
      processing.complete();
      await tester.waitUntil(() => !app.scanning, '结束本地整理');
      await tester.pumpAndSettle();
      expect(app.hasCompletedRead, isTrue);
      expect(fixture.native.discoveries, 1);
      expect(fixture.native.closes, 1);
      expect(app.pendingCardSave, isNotNull);
      _expectLabels(['1,000', '保存到卡包']);
      await _unmount(tester);
    });
  }

  testWidgets('the bar follows the percentage the reader reports mid-read', (
    tester,
  ) async {
    final reader = _GatedProgressReader(_CardKind.tu);
    final fixture = await _showGallery(tester, reader: reader);
    reader.app = fixture.app;
    final processing = Completer<void>();
    final onCompleted = fixture.app.scan.onCompleted!;
    fixture.app.scan.onCompleted = (result, id, time, current) async {
      await processing.future;
      await onCompleted(result, id, time, current);
    };
    final bar = find.byKey(const ValueKey('home-read-progress'));
    await tester.tap(find.widgetWithText(TextButton, '开始读取'));
    for (var frame = 0; frame < 5 && !reader.held; frame++) {
      await tester.pump();
    }
    expect(reader.held, isTrue, reason: 'the read never reached 55 %');
    expect(fixture.app.readProgress, 55);
    // The held exchange keeps the percentage on screen while the read stage
    // finishes its exit and mounts the reading prompt.
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(bar, findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(bar).value, .55);
    expect(tester.widget<LinearProgressIndicator>(bar).semanticsValue, '55%');
    expect(find.text('55%'), findsOneWidget);
    // Only the percentage moved: the card projection is still the previous one.
    expect(fixture.app.hasCompletedRead, isFalse);

    reader.gate.complete();
    await tester.pump();
    expect(find.text('正在整理读卡结果'), findsOneWidget);
    expect(find.textContaining('请保持贴卡'), findsNothing);
    expect(
      tester.widget<LinearProgressIndicator>(bar).semanticsLabel,
      '正在整理读卡结果',
    );
    processing.complete();
    await tester.waitUntil(
      () => tester.gallery.readState == GalleryReadState.success,
      '完成读卡结果整理',
    );
    await tester.pumpAndSettle();
    expect(
      fixture.app.hasCompletedRead,
      isTrue,
      reason: '${fixture.app.error}',
    );
    expect(bar, findsNothing);
    await _unmount(tester);
  });

  testWidgets('首页读卡完成后，查询到空档案时复用刚整理好的交易', (tester) async {
    final fixture = await _showGallery(tester);
    final controller = tester.gallery;
    final ledgers = <List<GalleryRecord>>{};
    void observe() {
      if (fixture.app.hasCompletedRead && controller.trips.isNotEmpty) {
        ledgers.add(controller.trips);
      }
    }

    controller.addListener(observe);
    try {
      await _read(tester, '开始读取');
      await _settleIo(tester);
      expect(controller.trips, isNotEmpty);
      expect(ledgers.length, 1);
    } finally {
      controller.removeListener(observe);
      await _unmount(tester);
    }
  });

  _Reader processReader({
    bool withApplications = false,
    bool wholeRail = false,
    bool denied = false,
  }) {
    final tag = _Reader(_CardKind.tu);
    const rail =
        '0239103501'
        '00000000000000100000000000000008'
        '08001900300001230800190030000456'
        '000000000000000A000000000000000B'
        '2026080809060220260808091231'
        '0000012C020200000000000009C40000012C';
    return _Reader(
      _CardKind.tu,
      replayApdu: (command) async {
        if (withApplications &&
            tag._selected &&
            command[1] == 0xB2 &&
            command[3] == 0xD4) {
          return switch (command[2]) {
            1 => LocalHex.hexToBytes('7055${rail}9000'),
            2 => LocalHex.hexToBytes(
              '27027D0000000000000000000000'
              '02391000000000000000100001000802'
              '00000000000000230000000000001A5A'
              '202608081006020000012C00'
              '350100000000000000080001000803'
              '00000000000000360000000000001568'
              '202608081012310000012C00059000',
            ),
            _ => [0x6A, 0x83],
          };
        }
        if (tag._selected &&
            command[1] == 0xB2 &&
            command[2] == 2 &&
            command[3] == 0xF4) {
          return [0x13, 0x57, 0x90, 0];
        }
        if (tag._selected && command[1] == 0xB2 && command[2] == 1) {
          if (command[3] == 0xD5) {
            if (denied) return [0x69, 0x82];
            return wholeRail
                ? LocalHex.hexToBytes('${rail}9000')
                : [0x12, 0x34, 0x90, 0];
          }
          if (command[3] == 0xF4) {
            return LocalHex.hexToBytes(
              '0400000010090015480201590005000100000000C800003746'
              '20261018102352100011011000FFFFFFFF0000000000009000',
            );
          }
        }
        return tag.transceive(command);
      },
    );
  }

  for (final restore in [false, true]) {
    testWidgets('专家未拆分的 0x1A 原文不归为轨道或声称公交未写入，重启恢复=$restore', (tester) async {
      if (restore) {
        await recoverWallet(tester, processReader(), '100.00');
      } else {
        await _showGallery(tester, reader: processReader());
        await _read(tester, '开始读取');
      }
      await tester.openTransitData();
      await expandExpert(tester, '0x1A · 整体数据（未能按记录序号切分）');
      expect(find.text('12 34'), findsOneWidget);
      expect(find.text('0x1A · 城市轨道应用信息记录'), findsNothing);
      expect(find.text('0x1A · 公共汽电车应用信息记录'), findsNothing);
      expect(find.textContaining('卡片未写入该记录'), findsNothing);
      await _unmount(tester);
    });
  }

  testWidgets('专家仅取得 0x1E 时不把 0x1A 读取被拒说成未写入', (tester) async {
    await _showGallery(tester, reader: processReader(denied: true));
    await _read(tester, '开始读取');
    await tester.openTransitData();
    await expandExpert(tester, '0x1A · 城市轨道应用信息记录');
    expect(find.text('本次未读取到该记录（0x1A 记录 1）'), findsOneWidget);
    await expandExpert(tester, '0x1A · 公共汽电车应用信息记录');
    expect(find.text('本次未读取到该记录（0x1A 记录 2）'), findsOneWidget);
    expect(find.textContaining('卡片未写入该记录'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('专家恢复整份读取的 0x1A 轨道字段，不虚构物理记录号或公交解码', (tester) async {
    final app = await recoverWallet(
      tester,
      processReader(wholeRail: true),
      '100.00',
    );
    final snapshot = CardSessionSnapshot.decode(
      app.recoveredCapture!.snapshotJson!,
    )!;
    expect(snapshot.rails.single.entryBalanceFen, 2500);
    expect(snapshot.recordProvenance['rails[0]']['recordNumber'], 0);
    expect(snapshot.buses, isEmpty);
    await tester.openTransitData();
    await expandExpert(tester, '0x1A · 城市轨道应用信息记录');
    expect(find.text('2026/08/08 09:06:02'), findsOneWidget);
    expect(find.text('(000009c4)25.0元'), findsOneWidget);
    expect(find.text('整体数据（未能按记录序号切分）'), findsOneWidget);
    expect(find.text('乘车里程'), findsNothing);
    expect(find.textContaining('记录 1）'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('专家交通数据恢复当次轨道、公交与循环过程记录，保留未解码记录', (tester) async {
    final app = await recoverWallet(
      tester,
      processReader(withApplications: true),
      '100.00',
    );
    final snapshot = CardSessionSnapshot.decode(
      app.recoveredCapture!.snapshotJson!,
    )!;
    expect(snapshot.rails, hasLength(1));
    expect(snapshot.buses, hasLength(1));
    expect(snapshot.buses.single.hasRecordHeader, isTrue);
    expect(snapshot.processTrips, hasLength(1));
    expect(app.transitProcessRecords, isEmpty);
    await tester.openTransitData();

    await expandExpert(tester, '0x1A · 城市轨道应用信息记录');
    _expectLabels(['2026/08/08 09:06:02', '(000009c4)25.0元']);
    await expandExpert(tester, '0x1A · 公共汽电车应用信息记录');
    _expectLabels(['2026/08/08 10:12:31', '(0005)5']);
    await expandExpert(tester, '0x1E · 循环记录（2 条）');
    expect(find.text('循环记录 1 · 20261018102352 · 2.00 元'), findsOneWidget);
    expect(find.text('20261018102352'), findsOneWidget);
    expect(find.text('(000000c8)2.0元'), findsOneWidget);
    expect(find.textContaining('展示序号 2（原记录号未核实）'), findsOneWidget);
    expect(find.text('13 57'), findsOneWidget);
    expect(app.transitProcessRecords, isEmpty);
    await _unmount(tester);
  });

  testWidgets('专家交通数据解析与原始页区分循环记录号和展示序号', (tester) async {
    await _showGallery(tester, reader: processReader());
    await _read(tester, '开始读取');
    await tester.openTransitData();
    final group = find.text('0x1E · 循环记录（2 条）');
    expect(group, findsOneWidget);
    await tester.reveal(group);
    await tester.tapAndSettle(group);
    expect(find.textContaining('循环记录 1 ·'), findsOneWidget);
    expect(find.textContaining('展示序号 2（原记录号未核实）'), findsOneWidget);
    expect(find.textContaining('循环记录 2 ·'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('专家原始页沿用逐应用探测的实际记录号，整体读取的文件不编号', (tester) async {
    final reader = processReader();
    final fixture = await _showGallery(tester, reader: reader);
    await _read(tester, '开始读取');
    final records = fixture.app.transitProcessRecords;
    expect(records.map((r) => (r.sfi, r.recordNumber)), [
      (0x1A, 0),
      (0x1E, 1),
      (0x1E, 2),
    ]);
    expect(records.last.recordNumberIsReliable, isFalse);
    await _navigate(tester, 'expert');
    final raw = find.text('APDU / Raw Data');
    await tester.ensureVisible(raw);
    await tester.tapAndSettle(raw);
    expect(find.textContaining('SFI 0x1E · 记录 1\n04 00'), findsOneWidget);
    expect(find.textContaining('SFI 0x1A · 整体数据'), findsOneWidget);
    expect(find.textContaining('SFI 0x1A · 记录 1'), findsNothing);
    expect(find.textContaining('展示序号 2（原记录号未核实）'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('首页整理较大的 NFC 快照时不阻塞读取完成通知', (tester) async {
    final tag = _Reader(_CardKind.tu);
    final reader = _Reader(
      _CardKind.tu,
      replayApdu: (command) async {
        final slot = command[2];
        if (tag._selected &&
            command[1] == 0xB2 &&
            command[3] == 0xF4 &&
            slot >= 1 &&
            slot <= 30) {
          final record = LocalHex.hexToBytes(
            '0400000010090015480201590005000100000000C800003746'
            '20261018102352100011011000FFFFFFFF000000000000',
          );
          record[31] = int.parse(slot.toString(), radix: 16);
          return [...record, 0x90, 0];
        }
        return tag.transceive(command);
      },
    );
    final app = (await _showGallery(tester, reader: reader)).app;
    final controller = tester.gallery;
    bool? ledgerWasReadyAtCapture;
    void onCapture() {
      if (app.hasCompletedRead && app.pendingCardSave != null) {
        ledgerWasReadyAtCapture ??= controller.trips.isNotEmpty;
      }
    }

    app.addListener(onCapture);
    try {
      await tester.tap(find.widgetWithText(TextButton, '开始读取'));
      await tester.waitUntil(() => controller.trips.isNotEmpty, '后台行程应发布到首页');
      expect(ledgerWasReadyAtCapture, isFalse);
      expect(controller.trips.length, greaterThanOrEqualTo(30));
      expect(controller.readState, GalleryReadState.success);
    } finally {
      app.removeListener(onCapture);
      await _unmount(tester);
    }
  });

  testWidgets(
    'NFC off after close preserves the new card for explicit saving',
    (tester) async {
      final states = _adapterStates();
      final app = (await _showGallery(
        tester,
        kind: _CardKind.suica,
        nfcAdapterStates: states.stream,
      )).app;
      var switchedOff = false;
      void switchOffDuringSave() {
        if (!switchedOff &&
            app.hasCompletedRead &&
            app.scanning &&
            app.pendingCardSave != null) {
          switchedOff = true;
          states.add(NfcAdapterState.disabled);
        }
      }

      app.addListener(switchOffDuringSave);
      await _read(tester, '开始读取');
      app.removeListener(switchOffDuringSave);
      expect(switchedOff, isTrue);
      expect(find.textContaining('请先打开系统 NFC'), findsOneWidget);
      _expectLabels(['1,000', '保存到卡包']);
      expect(await tester.savedCards(app.cardRepository), isEmpty);

      states.add(NfcAdapterState.enabled);
      await tester.pumpAndSettle();
      expect(find.text('读取失败，保留上次结果'), findsNothing);
      expect(find.text('再次读取'), findsOneWidget);
      await _unmount(tester);
    },
  );

  testWidgets(
    'failed repeat retains the previous summary without exposing stale trips',
    (tester) async {
      final states = _adapterStates();
      final fixture = await _showGallery(
        tester,
        kind: _CardKind.suica,
        nfcAdapterStates: states.stream,
      );
      await _read(tester, '开始读取');
      fixture.native.noTag = true;
      await _read(tester, '再次读取');
      _expectLabels(['读取失败，保留上次结果', '1,000']);
      states.add(NfcAdapterState.disabled);
      await tester.pumpAndSettle();
      states.add(NfcAdapterState.enabled);
      await tester.pumpAndSettle();
      _expectLabels(['1,000', '重新读取']);
      expect(fixture.app.pendingCardSave, isNull);

      final response = fixture.native.response = Completer<NfcScanResult?>();
      await tester.tap(find.text('重新读取'));
      await tester.pump();
      states.add(NfcAdapterState.disabled);
      await tester.pumpAndSettle();
      expect(find.textContaining('请先打开系统 NFC'), findsOneWidget);
      expect(find.text('1,000'), findsOneWidget);
      expect(find.text('保存卡片'), findsNothing);
      states.add(NfcAdapterState.enabled);
      response.complete(fixture.native.tag);
      await tester.pumpAndSettle();
      expect(find.text('重新读取'), findsOneWidget);
      expect(find.text('保存卡片'), findsNothing);
      expect(fixture.app.pendingCardSave, isNull);
      await _navigate(tester, 'trips');
      expect(find.text('暂无本次读取结果'), findsOneWidget);
      _expectKey(const ValueKey('trips-summary'), findsNothing);
      expect(find.text('1,000'), findsNothing);
      expect(find.textContaining('Suica 履历仅含日期'), findsNothing);
      for (final label in ['全部来源', '全部方式']) {
        await tester.tapAndSettle(find.text(label));
        final options = find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('menu-option-'),
        );
        expect(options, findsOneWidget);
        await tester.tapKeyAndSettle(ValueKey('menu-option-$label'));
      }
      await _navigate(tester, 'home');
      _expectLabels(['读取失败，保留上次结果', '1,000']);
      await _unmount(tester);
    },
  );

  test(
    'gallery auto-save cannot stage or write before NFC close succeeds',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final fixture = _Fixture();
      final app = fixture.app;
      addTearDown(app.dispose);
      await app.init();
      final reached = fixture.native.closeReached = Completer<void>();
      final close = fixture.native.close = Completer<void>();
      fixture.native.closeFails = true;
      final reading = app.scanOnceForGallery();
      await reached.future;
      expect(app.pendingCardSave, isNull);
      expect(await app.cardRepository.getAllCards(), isEmpty);
      close.complete();
      await reading;
      expect(app.hasCompletedRead, isFalse);
      expect(app.pendingCardSave, isNull);
      expect(await app.cardRepository.getAllCards(), isEmpty);
    },
  );

  testWidgets('旧卡等候确认时打开扫码，返回仍能更新原卡余额', (tester) async {
    final fixture = await _showGallery(tester);
    tester.view.physicalSize = const Size(1024, 768);
    await tester.pumpAndSettle();
    final app = fixture.app;
    await app.setArchiveConflictPolicy(ArchiveConflictPolicy.ask);
    await _read(tester, '开始读取', saveNew: true);
    final original = (await tester.savedCards(fixture.repository))!.single;
    fixture.native.balanceFen = 8000;
    fixture.native.readAt = _readAt.add(const Duration(minutes: 1));
    await _read(tester, '再次读取');
    final pending = app.pendingCardSave!;
    expect(find.text('更新'), findsOneWidget);
    await tester.tapAndSettle(find.byTooltip('扫码'));
    expect(tester.gallery.page, GalleryPage.qr);
    await tester.popAndSettle();
    expect(app.pendingCardSave, same(pending));
    expect((await tester.savedCards(fixture.repository))!.single, original);
    await tester.tapAndLoad(find.text('更新'));
    final updated = (await tester.savedCards(fixture.repository))!.single;
    expect(updated.id, original.id);
    expect(updated.balanceFen, 8000);
    expect(app.pendingCardSave, isNull);
    await _unmount(tester);
  });

  testWidgets(
    '2.x settings persist and apply ask/skip/overwrite to the same archive',
    (tester) async {
      final fixture = await _showGallery(tester);
      final app = fixture.app;
      await _read(tester, '开始读取', saveNew: true);
      final saved = (await tester.savedCards(app.cardRepository))!.single;
      await tester.runAsync(
        () => app.cardRepository.renameCard(saved.id, '我的通勤卡'),
      );
      final original = (await tester.savedCards(app.cardRepository))!.single;
      await tester.tapAndSettle(find.byTooltip('设置'));
      final conflictRow = find.text('已存在的记录');
      await tester.scrollGalleryTo(conflictRow, 200);
      await tester.tapAndSettle(conflictRow);
      await tester.tapAndSettle(find.text('每次询问'));
      expect(app.archiveConflictPolicy, ArchiveConflictPolicy.ask);
      expect(
        await app.settings.store.read(SettingsKeys.archiveConflictPolicy),
        'ask',
      );
      await tester.popAndSettle();

      fixture.native.balanceFen = 8000;
      fixture.native.readAt = _readAt.add(const Duration(minutes: 1));
      await _read(tester, '再次读取');
      await _settleIo(tester);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('记录已存在'), findsNothing);
      expect(find.text('更新'), findsOneWidget);
      expect((await tester.savedCards(app.cardRepository))!.single, original);
      await tester.tapKeyAndLoad(const ValueKey('gallery-feedback-dismiss'));
      expect(app.pendingCardSave, isNull);

      await app.setArchiveConflictPolicy(ArchiveConflictPolicy.skip);
      await _read(tester, '再次读取');
      expect(find.text('记录已存在'), findsNothing);
      expect((await tester.savedCards(app.cardRepository))!.single, original);
      await app.setArchiveConflictPolicy(ArchiveConflictPolicy.overwrite);
      await _read(tester, '再次读取');
      final updated = (await tester.savedCards(app.cardRepository))!.single;
      expect(updated.id, original.id);
      expect(updated.balanceFen, 8000);
      expect(updated.displayName, '我的通勤卡');
      await _unmount(tester);
    },
  );

  testWidgets('实读只检测到交通联合时专家页不会展示其他批次的 FeliCa 应用', (tester) async {
    final fixture = await _showGallery(tester);
    await _read(tester, '开始读取', saveNew: true);
    final app = fixture.app;
    final controller = tester.gallery;
    final current = controller.current;
    final first = app.completedCardCapture!;
    expect(app.felicaResult, isNull);
    final later = jsonDecode(first.sessionDataJson!) as Map<String, dynamic>;
    later['felicaSystems'] = {
      '8008': {'displayName': '其他批次的钱包', 'idm': '0101030405060708'},
    };
    later['captureAttemptId'] = 'another-attempt';
    await tester.runAsync(
      () => app.cardRepository.saveIdentity(
        fingerprint: first.fingerprint,
        identity: first.identity,
        balanceFen: 8000,
        currencyCode: 'CNY',
        sessionDataJson: jsonEncode(later),
        readAt: first.readAt!.add(const Duration(days: 1)),
      ),
    );
    await tester.waitUntil(
      () =>
          !identical(current, controller.current) &&
          controller.savedCards.single.rawBalance.contains('80.00'),
      '卡包已使用较新批次，本次实读信息仍应独立',
    );
    await _navigate(tester, 'expert');
    expect(find.textContaining('其他批次的钱包'), findsNothing);
    expect(find.textContaining('FeliCa 8008'), findsNothing);
    expect(controller.current.rawBalance, current.rawBalance);
    await _unmount(tester);
  });

  testWidgets('同一卡导入较新完整备份后卡包采用更新的余额和日期，首页保留本次读卡', (tester) async {
    final document = await tester.runAsync(() async {
      final db = AppDatabase(NativeDatabase.memory());
      final source = _Fixture(database: db);
      source.native
        ..readAt = _readAt.add(const Duration(days: 1))
        ..balanceFen = 8000;
      try {
        await source.app.init();
        await source.app.setAutoSaveEnabled(true);
        await source.app.scanOnceForGallery();
        await source.app.archiveTransfer.export(
          options: ArchiveExportOptions(mode: ArchiveExportMode.fullBackup),
        );
        return source.documents.file!;
      } finally {
        source.app.dispose();
        await db.close();
      }
    });
    final fixture = await _showGallery(tester);
    await _read(tester, '开始读取', saveNew: true);
    final app = fixture.app;
    final controller = tester.gallery;
    final original = controller.current;
    expect(original.rawBalance, contains('100.00'));
    fixture.documents.file = document;
    await tester.runAsync(() async {
      final preview = (await app.archiveTransfer.pickImport())!;
      await app.archiveTransfer.confirmImport(preview);
    });
    final card = (await tester.savedCards(app.cardRepository))!.single;
    expect(card.balanceFen, 8000);
    await tester.waitUntil(
      () => !identical(original, controller.current),
      '同卡备份应刷新已加载的档案',
    );
    await _navigate(tester, 'cards');
    expect(controller.savedCards.single.rawBalance, contains('80.00'));
    expect(controller.savedCards.single.when, '2026-11-22 10:42');
    await tester.tapKeyAndLoad(ValueKey('wallet-card-${card.id}'));
    expect(controller.selectedCard.rawBalance, contains('80.00'));
    expect(controller.selectedCard.when, '2026-11-22 10:42');
    expect(controller.current.rawBalance, original.rawBalance);
    expect(controller.current.when, original.when);
    await _unmount(tester);
  });

  testWidgets('默认字段 JSON 导出再导入后保留扣次和充次的显示', (tester) async {
    final reader = _SuzhouHomeReader()
      ..withCika = true
      ..cikaCount = 1
      ..walletLog = [(7, 0x09), (6, 0x12)];
    final document = await tester.runAsync(() async {
      final db = AppDatabase(NativeDatabase.memory());
      final source = _Fixture(reader: reader, database: db);
      final app = source.app;
      try {
        await app.init();
        await app.setAutoSaveEnabled(true);
        await app.scanOnceForGallery();
        await app.archiveTransfer.export(options: ArchiveExportOptions());
        return source.documents.file!;
      } finally {
        app.dispose();
        await db.close();
      }
    });
    final target = await _showGallery(tester);
    target.documents.file = document;
    final app = target.app;
    final id = await tester.runAsync(() async {
      final preview = (await app.archiveTransfer.pickImport())!;
      expect(preview.recordCount, 4);
      await app.archiveTransfer.confirmImport(preview);
      return (await app.cardRepository.getAllCards()).single.id;
    });
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(ValueKey('wallet-card-$id'));
    final live = tester.gallery;
    final counts = live
        .ledger(live.selectedCard)
        .where((r) => r['source'] == '苏州计次卡流水');
    expect(counts.map((r) => r['amount']), unorderedEquals(['-1 次', '+1 次']));
    expect(
      counts.map((r) => r['fieldJson']['amount_raw']),
      unorderedEquals(['-1', '1']),
    );
    await _unmount(tester);
  });

  testWidgets('行旅录钱包与同次过程各保留原码，只有钱包标作交易金额', (tester) async {
    final fixture = await _showGallery(tester);
    final original = _tuReaderArchive();
    Map<String, dynamic> capture(String file, String hex) =>
        matchTuReaderLocation({
          'tu_reader_originals': jsonEncode([
            {
              'cardId': original.card.id,
              'selectedAid': 'A000000632010105',
              'sfi': file,
              'hex': hex,
              'data': {'app_id': 1, 'resolved_date': '20261026'},
            },
          ]),
        }, null);
    const wallet = '0029000000000002BC0930094900021020261026113749';
    const process =
        '040000300949000210015E0021004A0000000002BC0000310620261026113749100001011000FFFFFFFF000000000000';
    final rows = [capture('0x18', wallet), capture('0x1E', process)];
    fixture.documents.file = PickedArchiveDocument(
      name: 'tu-reader-backup.json',
      content: CardArchiveBundle(
        cards: [original.copyWith(importedRecords: rows)],
        exportedAt: DateTime.utc(2026, 12, 20),
      ).encode(),
    );
    final app = fixture.app;
    final id = await tester.runAsync(() async {
      final preview = (await app.archiveTransfer.pickImport())!;
      await app.archiveTransfer.confirmImport(preview);
      return (await app.cardRepository.getAllCards()).single.id;
    });
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(ValueKey('wallet-card-$id'));
    final live = tester.gallery;
    final ledger = live.ledger(live.selectedCard);
    expect(ledger, hasLength(2));
    expect(find.text('地铁 · 过程记录'), findsOneWidget);
    for (final (hex, label) in [(process, '过程金额'), (wallet, '交易金额')]) {
      final row = ledger.singleWhere((r) => r['tuReaderRaw'] == hex);
      live.showOverlay(GalleryOverlay.trip, trip: row);
      await tester.pumpAndSettle();
      _expectIn(
        find.byKey(ValueKey('trip-detail-field-$label')),
        find.text('-¥7.00'),
      );
      if (hex == process) {
        expect(find.text('交易金额'), findsNothing);
        expect(find.text('过程金额不另计入消费'), findsOneWidget);
      }
      live.back();
      await tester.pumpAndSettle();
    }
    await _unmount(tester);
  });

  testWidgets('完整备份中行旅录日期残缺或字段类型异常时仍能打开整张卡', (tester) async {
    final fixture = await _showGallery(tester);
    final original = _tuReaderArchive();
    final rows = [
      original.importedRecords.first,
      {...original.importedRecords.last, 'time': '2024-05-01T25:00:00'},
      {...original.importedRecords.last, 'time': '2024-04-30 12:15'},
      for (final time in ['2024-04', 20240401, '2024-02-31T08:00:00'])
        {...original.importedRecords.last, 'time': time},
      {
        ...original.importedRecords.last,
        'time': '2024-04-01',
        'record_type': 12,
        'amount': true,
        'city': 3100,
        'balance': false,
      },
    ];
    fixture.documents.file = PickedArchiveDocument(
      name: 'tu-reader-backup.json',
      content: CardArchiveBundle(
        cards: [original.copyWith(importedRecords: rows)],
        exportedAt: DateTime.utc(2026, 12, 20),
      ).encode(),
    );
    final app = fixture.app;
    final id = await tester.runAsync(() async {
      final preview = (await app.archiveTransfer.pickImport())!;
      await app.archiveTransfer.confirmImport(preview);
      return (await app.cardRepository.getAllCards()).single.id;
    });
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(ValueKey('wallet-card-$id'));
    final live = tester.gallery;
    final ledger = live.ledger(live.selectedCard);
    expect(ledger, hasLength(7));
    expect(ledger.first['isoDate'], '2024-05-01');
    expect(ledger.first['time'], '08:30:00');
    expect(ledger[1]['isoDate'], '2024-05-01');
    expect(ledger[1]['time'], '未记录');
    expect(ledger[2]['isoDate'], '2024-04-30');
    expect(ledger[2]['time'], '12:15');
    expect(ledger[3]['isoDate'], '2024-04-01');
    expect(ledger[3]['title'], '交易记录');
    expect(ledger[3]['amount'], '未知');
    expect(ledger[3]['balanceAfter'], isNull);
    expect(ledger.skip(4).every((row) => row['isoDate'] == null), isTrue);
    expect(ledger.skip(3).every((row) => row['time'] == '未记录'), isTrue);
    expect(ledger.every((row) => row['tuReaderRaw'] != null), isTrue);
    final saved = await tester.runAsync(
      () => app.cardRepository.exportDocuments(),
    );
    expect(saved!.single.importedRecords, rows);
    await _unmount(tester);
  });

  testWidgets('字段 JSON 导入后卡包逐条展示记录并可查看原始字段', (tester) async {
    final fixture = await _showGallery(tester);
    final rows = [
      {
        'source': 'TU 0x1A',
        'exit_station': '出口甲',
        'exit_time': '2026-01-15T23:45:00-05:00',
        'amount_raw': '00050',
        'amount_unit': null,
      },
      {'amount': '-1.75'},
      {'amount': '-1.75'},
      {'source': '另一来源', 'amount_raw': '0xFF', 'amount_unit': '次'},
      {'amount': '-2.75', 'currency': 'HKD'},
    ];
    fixture.documents.file = PickedArchiveDocument(
      name: 'rows.json',
      content: jsonEncode({
        'format': 'trafarch.records',
        'version': 1,
        'exportedAt': '2026-03-02T00:00:00Z',
        'fields': [
          'source',
          'exit_station',
          'exit_time',
          'amount',
          'currency',
          'amount_raw',
          'amount_unit',
        ],
        'records': rows,
      }),
    );
    final app = fixture.app;
    final id = await tester.runAsync(() async {
      final preview = (await app.archiveTransfer.pickImport())!;
      expect(preview.recordCount, 5);
      await app.archiveTransfer.confirmImport(preview);
      return (await app.cardRepository.getAllCards()).single.id;
    });
    await tester.openLoadedWallet();
    await tester.tapKeyAndLoad(ValueKey('wallet-card-$id'));
    final live = tester.gallery;
    final ledger = live.ledger(live.selectedCard);
    expect(ledger, hasLength(5));
    expect(ledger.where((row) => row['amount'] == '-1.75'), hasLength(2));
    expect(ledger.where((row) => row['amount'] == '-2.75 HKD'), hasLength(1));
    expect(ledger.first['isoDate'], '2026-01-15');
    expect(ledger.skip(1).every((row) => row['isoDate'] == null), isTrue);
    expect(ledger.first['amount'], '未知');
    expect(
      ledger.singleWhere((row) => row['source'] == '另一来源')['amount'],
      '未知',
    );
    expect(find.text('暂无交易记录'), findsNothing);
    final station = find.textContaining('出口甲');
    await tester.scrollGalleryTo(station, 150);
    await tester.tapAndSettle(station.first);
    expect(find.text('离开站点'), findsOneWidget);
    expect(find.text('出口甲'), findsWidgets);
    _expectLabels(['2026-01-15T23:45:00-05:00', '00050', '原始金额单位']);
    _expectLabels(['进入站点', '币种'], findsNothing);
    expect(tester.takeException(), isNull);
    await tester.popAndSettle();
    // A field-import card can also be chosen as a TU-Reader import target.
    await tester.runAsync(() async {
      final doc = (await app.cardRepository.exportDocuments()).single;
      await app.cardRepository.importDocuments([
        doc.copyWith(
          importedRecords: [
            ...doc.importedRecords,
            _tuReaderArchive().importedRecords.first,
          ],
        ),
      ]);
    });
    await tester.waitUntil(
      () => !identical(live.ledger(live.selectedCard), ledger),
      '再次导入后应刷新已打开档案的交易列表',
    );
    final mixed = live.ledger(live.selectedCard);
    expect(mixed, hasLength(6));
    expect(mixed.where((row) => row['tuReaderRaw'] != null), hasLength(1));
    await _unmount(tester);
  });

  testWidgets('恢复完整备份遇到已有行旅录来源，取消或明确保留两份', (tester) async {
    final fixture = await _showGallery(tester);
    final repository = fixture.repository;
    final local = _tuReaderArchive();
    await tester.runAsync(() => repository.importDocuments([local]));
    final other = local.copyWith(
      card: local.card.copyWith(id: 'other', cardFingerprint: 'another-card'),
    );
    fixture.documents.file = PickedArchiveDocument(
      name: 'backup.json',
      content: CardArchiveBundle(
        cards: [other],
        exportedAt: DateTime.utc(2026),
      ).encode(),
    );
    await tester.tapAndSettle(find.byTooltip('设置'));
    final row = find.text('导入卡片记录');
    await tester.scrollGalleryTo(row, 220);
    for (final cancel in [true, false]) {
      await tester.tapAndLoad(row);
      expect(find.textContaining('行旅录记录已关联其他卡片'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '导入'), findsNothing);
      await tester.tapAndLoad(find.text(cancel ? '取消' : '保留两份并导入'));
      final cards = (await tester.runAsync(repository.exportDocuments))!;
      expect(cards, hasLength(cancel ? 1 : 2));
      for (final card in cards) {
        expect(card.importedRecords, local.importedRecords);
      }
    }
    await _unmount(tester);
  });

  testWidgets('2.x local backup supports export and import cancel/confirm', (
    tester,
  ) async {
    final fixture = await _showGallery(tester, kind: _CardKind.suica);
    final app = fixture.app;
    await _read(tester, '开始读取', saveNew: true);
    final card = (await tester.savedCards(app.cardRepository))!.single;
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.byTooltip('设置'));
    final exportRow = find.text('导出卡片记录');
    await tester.scrollGalleryTo(exportRow, 220);
    await tester.tapAndSettle(exportRow);
    await tester.tapAndSettle(find.text('完整备份'));
    await tester.tapAndLoad(find.text('选择保存位置'));
    expect(fixture.documents.file!.content, contains('trafarch.archive'));
    await tester.runAsync(() => app.cardRepository.deleteCard(card.id));
    await _settleIo(tester);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    final importRow = find.text('导入卡片记录');
    await tester.scrollGalleryTo(importRow, 220);

    Future<void> preview() async {
      await tester.tapAndLoad(importRow);
      expect(find.text('选择导入来源'), findsNothing);
      expect(find.textContaining('读卡识途'), findsNothing);
      expect(find.text('导入卡片 JSON'), findsOneWidget);
    }

    await preview();
    expect(fixture.documents.opens, 1);
    await tester.tapAndLoad(find.widgetWithText(TextButton, '取消'));
    expect(await tester.savedCards(app.cardRepository), isEmpty);
    await preview();
    await tester.tapAndLoad(find.widgetWithText(FilledButton, '导入'));
    final restored = (await tester.savedCards(app.cardRepository))!.single;
    expect(restored.sessionDataJson, card.sessionDataJson);
    await tester.popAndSettle();
    await tester.openLoadedWallet();
    expect(find.text(card.displayName), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('Octopus close failure stops progress and permits a retry', (
    tester,
  ) async {
    final fixture = await _showGallery(tester, kind: _CardKind.octopus);
    fixture.native.closeFails = true;
    final close = fixture.native.close = Completer<void>();
    await tester.tap(find.widgetWithText(TextButton, '开始读取'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('正在读取余额与行程'), findsOneWidget);
    final navigation = tester.gallery;
    close.complete();
    await tester.waitUntil(
      () => navigation.readState == GalleryReadState.failed,
      '关闭失败后应进入失败状态',
    );
    _expectKey(const ValueKey('home-read-progress'));
    expect(find.text('正在等待 NFC 卡片'), findsNothing);
    await tester.pumpAndSettle();
    expect(fixture.app.nfcReleaseFailed, isTrue);
    expect(fixture.app.scanning, isFalse, reason: '显示重试操作时上次读卡已结束');
    expect(fixture.app.hasCompletedRead, isFalse);
    expect(find.text('未能读到卡片'), findsOneWidget);
    expect(find.text('50.00'), findsNothing);

    fixture.native.closeFails = false;
    final retry = fixture.native.response = Completer<NfcScanResult?>();
    await tester.tap(find.widgetWithText(TextButton, '重新读取'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('正在等待 NFC 卡片'), findsOneWidget);
    retry.complete(fixture.native.tag);
    await tester.waitForSuccess(navigation, '重试后完成逐应用读取');
    await tester.pumpAndSettle();
    expect(fixture.app.hasCompletedRead, isTrue);
    expect(find.text('50.00'), findsWidgets);
    expect(fixture.native.discoveries, 2);
    expect(fixture.app.pendingCardSave, isNotNull);
    expect(find.text('保存到卡包'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('八达通每次在逐应用读取中直接取得港币余额', (tester) async {
    final fixture = await _showGallery(tester, kind: _CardKind.octopus);
    for (final label in ['开始读取', '再次读取']) {
      await _read(tester, label, saveNew: true);
      expect(find.text('确认八达通卡号格式'), findsNothing);
      expect(fixture.app.currentOctopusResult?.balanceMinor, 5000);
      expect(find.text('50.00'), findsWidgets);
    }
    expect(fixture.native.discoveries, 2);
    await _unmount(tester);
  });

  testWidgets(
    'navigate away cancels one discovery and ignores its late reply',
    (tester) async {
      final reader = _GatedProgressReader(_CardKind.tu);
      final fixture = await _showGallery(tester, reader: reader);
      reader.app = fixture.app;
      final response = fixture.native.response = Completer<NfcScanResult?>();
      final close = fixture.native.close = Completer<void>();
      final start = find.text('开始读取');
      await tester.tap(start);
      await tester.tap(start);
      await tester.pump();
      expect(fixture.native.discoveries, 1);

      await _navigate(tester, 'expert');
      expect(fixture.native.closes, 1);
      expect(find.text('暂无本次读取结果'), findsOneWidget);
      await _navigate(tester, 'home');
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '开始读取'))
            .onPressed,
        isNull,
      );

      close.complete();
      response.complete(fixture.native.tag);
      await tester.pumpAndSettle();
      expect(fixture.app.hasCompletedRead, isFalse);
      expect(fixture.app.felicaResult, isNull);
      expect(fixture.app.pendingCardSave, isNull);
      expect(fixture.native.discoveries, 1);

      reader.response = null;
      await tester.tap(start);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(reader.held, isTrue);
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('正在读取余额与行程'), findsOneWidget);
      tester.gallery.cancelRead();
      await tester.idle();
      await tester.pump();
      expect(find.textContaining('正在读取余额与行程'), findsOneWidget);
      expect(find.text('正在等待 NFC 卡片'), findsNothing);
      reader.gate.complete();
      await tester.pumpAndSettle();
      expect(fixture.app.hasCompletedRead, isFalse);
      await _unmount(tester);
    },
  );

  testWidgets('production root directly opens the 2.x live UI', (tester) async {
    _size(tester);
    final fixture = _Fixture(kind: _CardKind.suica);
    var created = 0;
    await tester.mountAndSettle(
      TransitCardAnalyzerApp(
        enableUpdateChecks: false,
        createDependencies: () {
          created++;
          return fixture.app;
        },
      ),
    );
    expect(find.byType(GalleryApp), findsOneWidget);
    expect(find.text('开始读取'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      tester.widget<GalleryApp>(find.byType(GalleryApp)).liveApp,
      same(fixture.app),
    );
    expect(fixture.native.discoveries, 0);
    expect(created, 1);
    await tester.tapAndSettle(find.byTooltip('设置'));
    expect(find.textContaining('备用界面', skipOffstage: false), findsNothing);
    expect(fixture.app.disposed, isFalse);
    await _unmount(tester);
    expect(fixture.app.disposed, isTrue);
  });

  group('CNB 应用内更新', () {
    final release = File('test/fixtures/cnb/latest-2338.json')
        .readAsBytesSync();
    UpdateService latestUpdate() => UpdateService(
      currentBuild: 1,
      manifestUrl: CnbRelease.latest,
      fetch: (_, _) async => release,
    );
    const channel = MethodChannel('transit_card_analyzer/updates');
    late int installed;
    late List<String> calls;
    setUp(() {
      installed = 2337;
      calls = [];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'device' => {
            'build': installed,
            'version': '2.0.0-beta.5',
            'sdk': 37,
            'abis': ['arm64-v8a', 'armeabi-v7a'],
            'distributionChannel': 'direct',
            'trusted': true,
          },
          'claimColdStart' => true,
          'status' => {'state': 'idle'},
          'cached' => false,
          'discard' => null,
          _ => fail('unexpected ${call.method}'),
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    });

    testWidgets('冷启动与设置复用弹窗，关闭后仍等待手动读卡', (tester) async {
      _size(tester);
      mockGalleryWallpaper(tester, () => const Color(0xff76527d));
      final boundary = await prepareCapture(tester);
      if (boundary != null) {
        final before = debugDisableShadows;
        debugDisableShadows = false;
        addTearDown(() => debugDisableShadows = before);
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      var fetches = 0;
      final response = Completer<void>();
      final reader = _ForegroundReader();
      final fixture = _Fixture(
        reader: reader,
        updateService: UpdateService(
          currentBuild: 9999,
          manifestUrl: CnbRelease.latest,
          fetch: (_, _) async {
            fetches++;
            await response.future;
            return release;
          },
        ),
      );
      await tester.runAsync(fixture.app.init);
      final root = TransitCardAnalyzerApp(
        createDependencies: () => fixture.app,
      );
      await tester.pumpWidget(
        boundary == null ? root : RepaintBoundary(key: boundary, child: root),
      );
      await tester.waitUntil(
        () => fetches == 1 && find.text('开始读取').evaluate().isNotEmpty,
        '首次检查与首页加载',
      );
      response.complete();
      await tester.pumpAndSettle();
      expect(find.byType(UpdateDialog), findsOneWidget);
      expect(reader.armed, isFalse);
      expect(find.textContaining('2338'), findsOneWidget);
      if (boundary != null) {
        await captureGalleryFrame(
          tester,
          boundary: boundary,
          name: 'update-available',
          outputDirectory: captureDir,
        );
      }
      await tester.tapAndSettle(find.text('暂不更新'));
      expect(reader.armed, isFalse);
      final entry = find.text('检查更新');
      if (boundary != null) {
        final context = tester.element(find.byType(Scaffold).first);
        await tester.runAsync(
          () => precacheImage(
            const AssetImage('assets/icon/app_icon.png'),
            context,
          ),
        );
      }
      await _openSettingsControl(tester, entry);
      final referenceEntry = find.text('检查交通资料更新');
      expect(referenceEntry, findsOneWidget);
      final referenceY = tester.getCenter(referenceEntry).dy;
      expect(referenceY, greaterThan(tester.getCenter(entry).dy));
      expect(referenceY, lessThan(tester.getCenter(find.text('致谢')).dy));
      expect(
        tester.getTopLeft(referenceEntry).dx,
        closeTo(tester.getTopLeft(entry).dx, 1),
      );
      expect(
        tester.getSize(referenceEntry).height,
        closeTo(tester.getSize(entry).height, 1),
      );
      await tester.tapAndSettle(entry);
      expect(fetches, 2);
      expect(find.byType(UpdateDialog), findsOneWidget);
      expect(find.text('下载更新'), findsOneWidget);
      await tester.popAndSettle();
      expect(find.byType(UpdateDialog), findsOneWidget);
      await tester.tapAndSettle(find.text('暂不更新'));
      expect(find.byType(UpdateDialog), findsNothing);
      expect(entry, findsOneWidget);
      GalleryFeedbackHost.debugAnimateCountdown = true;
      addTearDown(() => GalleryFeedbackHost.debugAnimateCountdown = false);
      installed = 2338;
      await tester.tap(entry);
      await tester.waitForText('当前版本已是最新版本', '手动检查完成并显示最新版本提示');
      await tester.pump(const Duration(milliseconds: 300));
      _expectLabels(['当前版本已是最新版本', '版本 2.0.0-beta.5 (2338)']);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('gallery-feedback'))).dy,
        12,
      );
      expect(find.byIcon(Icons.check_circle_rounded), findsWidgets);
      final fill = find.byKey(const ValueKey('update-countdown-fill'));
      final colors = Theme.of(tester.element(entry))
          .extension<GalleryTokens>()!;
      expect(colors.dynamic, isTrue);
      expect(tester.widget<ColoredBox>(fill).color, colors.updateCountdownFill);
      final width = tester.getSize(fill).width;
      await tester.pump(const Duration(seconds: 1));
      expect(tester.getSize(fill).width, lessThan(width));
      expect(fetches, 3);
      if (boundary != null) {
        await tester.ensureVisible(find.text('开放源代码许可'));
        await tester.pump(const Duration(milliseconds: 450));
        await captureGalleryFrame(
          tester,
          boundary: boundary,
          name: 'update-current',
          outputDirectory: captureDir,
        );
      }
      await tester.tapKeyAndSettle(const ValueKey('gallery-feedback-dismiss'));
      expect(find.text('当前版本已是最新版本'), findsNothing);
      expect(calls.where((it) => it == 'claimColdStart'), hasLength(1));
      if (boundary != null) debugDisableShadows = true;
      await _unmount(tester);
    });

    testWidgets('读卡中只记录更新，期间不关闭会话', (tester) async {
      _size(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final response = Completer<Uint8List>();
      final reader = _ForegroundReader()..block = Completer<void>();
      final fixture = _Fixture(
        reader: reader,
        updateService: UpdateService(
          currentBuild: 1,
          manifestUrl: CnbRelease.latest,
          fetch: (_, _) => response.future,
        ),
      );
      await tester.runAsync(fixture.app.init);
      await tester.pumpWidget(
        TransitCardAnalyzerApp(createDependencies: () => fixture.app),
      );
      await tester.waitForText('开始读取', '加载首页');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '开始读取'));
      await tester.waitUntil(() => reader.armed, '等卡');
      expect(reader.tap(), isTrue);
      await tester.waitUntil(() => reader.commands.isNotEmpty, '开始交换');
      final closed = reader.closes;
      response.complete(release);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(fixture.app.appUpdate!.automaticPending, isTrue);
      expect(find.byType(UpdateDialog), findsNothing);
      expect(reader.closes, closed);
      reader.block!.complete();
      await tester.waitUntil(
        () => find.byType(UpdateDialog).evaluate().isNotEmpty,
        '读卡完成后提示',
      );
      expect(fixture.app.pendingCardSave, isNotNull);
      await tester.pumpAndSettle();
      await _unmount(tester);
    });

    test('关闭日志写入失败时提示重试保存，再次写入完成后才允许安装', () async {
      final store = _PendingSettingsStore({
        SettingsKeys.loggingEnabled: 'true',
      });
      final fixture = _Fixture(
        settingsStore: store,
        updateService: latestUpdate(),
      );
      final app = fixture.app;
      addTearDown(app.dispose);
      await app.init();
      final write = app.setLoggingEnabled(false);
      final check = app.appUpdate!.beforeInstall();
      final validation = expectLater(
        check,
        throwsA(
          isA<UpdateFailure>().having(
            (failure) => failure.message,
            '指引',
            contains('重试保存'),
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      store._pending.removeAt(0).$3.completeError(StateError('写入失败'));
      await Future.wait([write, validation]);
      expect(app.loggingEnabled, isFalse);
      expect(store.values[SettingsKeys.loggingEnabled], 'true');
      final retry = app.settings.retryUnsavedSettings();
      await Future<void>.delayed(Duration.zero);
      store.releaseAll();
      await retry;
      expect(store.values[SettingsKeys.loggingEnabled], 'false');
      await expectLater(app.appUpdate!.beforeInstall(), completes);
    });

    Future<AppDependencies> sortedWallet(
      WidgetTester tester,
      _PendingSettingsStore store,
    ) async {
      _size(tester);
      final app = _Fixture(
        memoryPlatform: _RecoveryMemory(),
        settingsStore: store,
        updateService: latestUpdate(),
      ).app;
      await tester.runAsync(() async {
        await app.init();
        await app.cardRepository.importDocuments([
          for (final id in ['a', 'b', 'c']) walletCard(id),
        ]);
      });
      await tester.mountAndSettle(appWithoutUpdates(app));
      await _navigate(tester, 'cards');
      tester.gallery.reorderSavedCards(0, 2);
      await tester.pump();
      expect(store._pending.single.$1, SettingsKeys.galleryWalletOrder);
      return app;
    }

    for (final install in [true, false]) {
      testWidgets('${install ? "安装" : "回收"}前等待卡包连续两次调序的最后一次写入', (tester) async {
        final store = _PendingSettingsStore({});
        final app = await sortedWallet(tester, store);
        var finished = false;
        final handoff = (install
                ? app.appUpdate!.beforeInstall().then((_) => true)
                : app.handleMemoryPressure(true))
            .whenComplete(() => finished = true);
        await tester.pump();
        final beforeFirst = finished;
        tester.gallery.reorderSavedCards(1, 0);
        store.releaseAll();
        await tester.pump();
        final beforeLast = finished;
        expect(store._pending.single.$1, SettingsKeys.galleryWalletOrder);
        store.releaseAll();
        await tester.waitUntil(() => finished, '等待最后一次排序交接完成');
        expect(await handoff, isTrue);
        expect(beforeFirst, isFalse);
        expect(beforeLast, isFalse);
        expect(store.values[SettingsKeys.galleryWalletOrder], '["c","b","a"]');
        await _unmount(tester);
      });
    }

    testWidgets('卡包排序写入失败时交接受阻，关闭顶部提示仍能从设置重试', (tester) async {
      final store = _PendingSettingsStore({});
      final app = await sortedWallet(tester, store);
      final pending = store._pending.removeAt(0);
      pending.$3.completeError(StateError('disk full'));
      await tester.pumpAndSettle();
      expect(find.text('卡包顺序未保存。'), findsOneWidget);
      await _dismissFeedback(tester);
      expect(app.settings.hasUnsavedSettings, isTrue);
      await expectLater(
        app.appUpdate!.beforeInstall(),
        throwsA(isA<UpdateFailure>().having(
          (failure) => failure.message, '提示', contains('重试保存'),
        )),
      );
      bool? saved;
      unawaited(app.handleMemoryPressure(true).then((value) => saved = value));
      await tester.waitUntil(() => saved != null, '回收请求已结束');
      expect(saved, isFalse);
      await _openSettingsControl(tester, find.text('重试保存'));
      await tester.tap(find.text('重试保存'));
      await tester.pump();
      expect(store._pending.single.$1, SettingsKeys.galleryWalletOrder);
      store.releaseAll();
      await tester.pumpAndSettle();
      expect(find.text('重试保存'), findsNothing);
      expect(store.values[SettingsKeys.galleryWalletOrder], '["b","c","a"]');
      await expectLater(app.appUpdate!.beforeInstall(), completes);
      await _unmount(tester);
    });

    for (final glance in [true, false]) {
      testWidgets('安装与内存回收前识别${glance ? "速览" : "手势"}保存失败，重试只写未落盘的偏好', (
        tester,
      ) async {
        _size(tester);
        final store = _PendingSettingsStore({});
        final memory = _RecoveryMemory();
        final app = _Fixture(
          memoryPlatform: memory,
          settingsStore: store,
          updateService: latestUpdate(),
        ).app;
        await tester.runAsync(app.init);
        await tester.mountAndSettle(appWithoutUpdates(app));
        final preferences = tester
            .widget<GalleryApp>(find.byType(GalleryApp))
            .preferences!;
        final write = glance
            ? preferences.setGlance(
                GalleryGlanceConfig(
                  types: [GalleryGlanceType.todaySpending],
                  hideAmounts: true,
                ),
              )
            : preferences.setEnabled(false);
        await tester.pump();
        final key = glance
            ? SettingsKeys.gallerySidebarGlance
            : SettingsKeys.galleryPredictiveBackEnabled;
        final pending = store._pending.removeAt(0);
        expect(pending.$1, key);
        pending.$3.completeError(StateError('写入失败'));
        await tester.pump();
        await write;
        Future<bool> checkpoint() async {
          bool? saved;
          final result = app.handleMemoryPressure(true).then((v) => saved = v);
          await tester.waitUntil(() => saved != null, '保存现场完成');
          return result;
        }

        await expectLater(
          app.appUpdate!.beforeInstall(),
          throwsA(
            isA<UpdateFailure>().having(
              (failure) => failure.message,
              '指引',
              contains('重试保存'),
            ),
          ),
        );
        expect(await checkpoint(), isFalse);
        expect(memory.checkpoint, isNotNull);
        await _openSettingsControl(tester, find.text('重试保存'));
        await tester.tap(find.text('重试保存'));
        await tester.pump();
        expect(store._pending.map((e) => e.$1), [key]);
        store.releaseAll();
        await tester.pumpAndSettle();
        expect(store.values[key], pending.$2);
        expect(find.text('重试保存'), findsNothing);
        expect(await checkpoint(), isTrue);
        await expectLater(app.appUpdate!.beforeInstall(), completes);
        await _unmount(tester);
      });

      testWidgets('更新安装前等待${glance ? "侧栏速览" : "返回手势"}的最后一次选择', (tester) async {
        _size(tester);
        final store = _PendingSettingsStore({});
        final fixture = _Fixture(
          settingsStore: store,
          updateService: latestUpdate(),
        );
        await tester.runAsync(fixture.app.init);
        await tester.mountAndSettle(
          TransitCardAnalyzerApp(
            createDependencies: () => fixture.app,
            enableUpdateChecks: false,
          ),
        );
        final preferences = tester
            .widget<GalleryApp>(find.byType(GalleryApp))
            .preferences!;
        Future<void> select(bool value) => glance
            ? preferences.setGlance(
                GalleryGlanceConfig(
                  types: [GalleryGlanceType.todayTrips],
                  hideAmounts: value,
                ),
              )
            : preferences.setEnabled(value);
        final first = select(false);
        await tester.pump();
        expect(store.pendingWrites, 1);
        var finished = false;
        final check = fixture.app.appUpdate!.beforeInstall().whenComplete(() {
          finished = true;
        });
        await tester.pump();
        final beforeFirstWrite = finished;
        final last = select(true);
        store.releaseAll();
        await tester.pump();
        final beforeLastWrite = finished;
        expect(store.pendingWrites, 1);
        store.releaseAll();
        await tester.pump();
        await Future.wait([first, last, check]);
        await _unmount(tester);
        expect(beforeFirstWrite, isFalse);
        expect(beforeLastWrite, isFalse);
        expect(finished, isTrue);
        if (glance) {
          expect(
            store.values[SettingsKeys.gallerySidebarGlance],
            preferences.glance.encode(),
          );
        } else {
          expect(
            store.values[SettingsKeys.galleryPredictiveBackEnabled],
            'true',
          );
        }
      });
    }

    test('更新安装前等待隐私选择，确认失败保留重试入口', () async {
      final app = _Fixture(updateService: latestUpdate()).app;
      addTearDown(app.dispose);
      await app.init();
      final first = Completer<bool>();
      final second = Completer<bool>();
      Future<bool>? pending = first.future;
      app.settings.pendingConsentWrite = () => pending;
      var finished = false;
      final check = app.appUpdate!.beforeInstall().whenComplete(() {
        finished = true;
      });
      final validation = expectLater(
        check,
        throwsA(
          isA<UpdateFailure>().having(
            (failure) => failure.message,
            '指引',
            contains('Firebase 分析'),
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      pending = second.future;
      first.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      pending = null;
      second.complete(false);
      await validation;
      await expectLater(app.appUpdate!.beforeInstall(), completes);
    });

    test('更新安装前等待最后一次日志开关落盘', () async {
      final store = _PendingSettingsStore({
        SettingsKeys.loggingEnabled: 'true',
      });
      final fixture = _Fixture(
        settingsStore: store,
        updateService: latestUpdate(),
      );
      final app = fixture.app;
      addTearDown(app.dispose);
      await app.init();
      final write = app.setLoggingEnabled(false);
      var finished = false;
      final check = app.appUpdate!.beforeInstall().whenComplete(() {
        finished = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(store.pendingWrites, 1);
      expect(finished, isFalse);
      store.releaseAll();
      await Future.wait([write, check]);
      expect(store.values[SettingsKeys.loggingEnabled], 'false');
    });

    for (final succeeds in [true, false]) {
      test('安装前等待已认领的存档写入，${succeeds ? "成功后放行" : "回滚后阻止"}', () async {
        final gate = _BlockedCardInsert();
        final db = AppDatabase(NativeDatabase.memory().interceptWith(gate));
        addTearDown(db.close);
        final fixture = _Fixture(database: db, updateService: latestUpdate());
        final app = fixture.app;
        addTearDown(app.dispose);
        await app.init().timeout(const Duration(seconds: 4));
        await app.scanOnceForGallery().timeout(const Duration(seconds: 4));
        final first = app.pendingCardSave!;
        final protect = app.appUpdate!.beforeInstall;
        await expectLater(protect(), throwsA(isA<UpdateFailure>()));
        gate.armed = true;
        final save = app.savePendingCard(first.pendingSaveId);
        await gate.entered.future.timeout(const Duration(seconds: 4));
        expect(app.pendingCardSave, isNull);
        var finished = false;
        final checking = protect().whenComplete(() => finished = true);
        final result = expectLater(
          checking,
          succeeds ? completes : throwsA(isA<UpdateFailure>()),
        );
        try {
          await Future<void>.delayed(Duration.zero);
          expect(finished, isFalse);
        } finally {
          if (succeeds) {
            gate.release.complete();
          } else {
            gate.release.completeError(StateError('test rollback'));
          }
          await save;
        }
        await result;
        expect(
          app.pendingCardSave?.pendingSaveId,
          succeeds ? null : first.pendingSaveId,
        );
      });
    }
  });

  testWidgets('手动检查自定义源不能打断启动恢复，恢复完成后可再次查看', (tester) async {
    _size(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final memory = _RecoveryMemory()..delayRead = Completer<void>();
    var requests = 0;
    final fixture = _Fixture(
      kind: _CardKind.suica,
      memoryPlatform: memory,
      updateService: UpdateService(
        currentBuild: 1,
        manifestUrl: 'https://example.com/manifest.json',
        fetch: (_, _) async => Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'format_version': 1,
              'app': {
                'build': ++requests == 1 ? 1 : 2,
                'version': '2.0.0',
                'notes': '更新说明',
                'download_url': 'https://example.com/app.apk',
              },
            }),
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      TransitCardAnalyzerApp(createDependencies: () => fixture.app),
    );
    await tester.waitUntil(() => requests == 1, '初始清单已返回');
    final check = find.text('检查更新');
    await _openSettingsControl(tester, check);
    await tester.tapAndSettle(check);
    expect(fixture.app.recoveryReady, isFalse);
    expect(requests, 2);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('请先完成当前操作，再查看更新'), findsOneWidget);
    memory.delayRead!.complete();
    await tester.waitUntil(() => fixture.app.recoveryReady, '启动恢复完成');
    await _dismissFeedback(tester);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tapAndSettle(check);
    expect(find.text('发现新版本 2.0.0'), findsOneWidget);
    expect(requests, 3);
    await tester.tapAndSettle(find.text('暂不更新'));
    await _unmount(tester);
  });

  testWidgets(
    '2.x offers configured updates and only prompts once per launch',
    (tester) async {
      _size(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      var checks = 0;
      final service = UpdateService(
        currentBuild: 1,
        manifestUrl: 'https://example.com/manifest.json',
        fetch: (_, _) async => Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'format_version': 1,
              'app': {
                'build': ++checks == 1 ? 2 : 1,
                'version': '2.0.0',
                'notes': '更新说明',
                'download_url': 'https://example.com/app.apk',
              },
            }),
          ),
        ),
      );
      final memory = _RecoveryMemory()..delayRead = Completer<void>();
      final fixture = _Fixture(
        kind: _CardKind.suica,
        updateService: service,
        memoryPlatform: memory,
      );
      await tester.pumpWidget(
        TransitCardAnalyzerApp(createDependencies: () => fixture.app),
      );
      await tester.waitUntil(() => checks == 1, '启动检查已收到自定义清单');
      await tester.pumpAndSettle();
      expect(fixture.app.recoveryReady, isFalse);
      expect(find.byType(AlertDialog), findsNothing);
      memory.delayRead!.complete();
      await tester.waitUntil(
        () =>
            fixture.app.recoveryReady &&
            find.byType(AlertDialog).evaluate().isNotEmpty,
        '自定义更新提示应在启动恢复完成后展示',
      );
      await tester.pumpAndSettle();
      final updateDialog = find.byType(AlertDialog);
      expect(find.text('发现新版本 2.0.0'), findsOneWidget);
      expect(checks, 1);
      expect(
        Theme.of(tester.element(updateDialog)).extension<GalleryTokens>(),
        isNotNull,
      );
      await tester.tapAndSettle(find.text('暂不更新'));

      final checkUpdates = find.text('检查更新');
      await _openSettingsControl(tester, checkUpdates);
      final updateRow = find.ancestor(
        of: checkUpdates,
        matching: find.byType(ListTile),
      );
      expect(updateRow, findsOneWidget);
      expect(
        tester.getTopLeft(checkUpdates).dy,
        greaterThan(
          tester.getTopLeft(find.textContaining('版本 ${AppInfo.version}')).dy,
        ),
      );
      expect(
        tester.getTopLeft(checkUpdates).dy,
        lessThan(tester.getTopLeft(find.text('致谢')).dy),
      );
      await tester.tap(checkUpdates);
      await tester.waitForText('当前版本已是最新版本', '旧清单手动检查完成');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('当前版本已是最新版本'), findsOneWidget);
      _expectKey(const ValueKey('gallery-feedback-dismiss'));
      expect(checks, 2);

      await tester.popAndSettle();
      expect(find.byType(GalleryApp), findsOneWidget);
      expect(find.text('开始读取'), findsOneWidget);
      expect(updateDialog, findsNothing);
      expect(checks, 2);
      await _unmount(tester);
    },
  );

  group('settings toggles after a completed read', () {
    testWidgets('独立八达通恢复时钱包与系统 IDm 冲突，不能按任一标识展示或保存余额', (tester) async {
      final app = await recoverWallet(
        tester,
        _Reader(_CardKind.octopus),
        '50.00',
      );
      final capture = app.recoveredCapture!;
      final wire = capture.toJson();
      final snapshot = jsonDecode(capture.snapshotJson!) as Map;
      snapshot['octopusPurse']['idm'] = '0101010203040507';
      wire['snapshotJson'] = jsonEncode(snapshot);
      app.recoveredCapture = RecoveryCapture.fromJson(wire);
      final controller = tester.gallery;
      for (final include in [true, false]) {
        await app.setIncludeOctopusOverdraft(include);
        await _settleIo(tester);
        expect(controller.balanceFor(controller.current), '港币余额未读取');
      }
      expect(app.recoveredCapture?.canSave, isFalse);
      expect(app.recoveredCapture?.frames, capture.frames);
      await tester.openTransitData();
      expect(find.text('港币余额未读取'), findsWidgets);
      expect(find.text('可透支额度'), findsNothing);
      expect((await tester.savedCards(app.cardRepository))!, isEmpty);
      await _unmount(tester);
    });

    for (final fill in [0, 0xFF]) {
      testWidgets('八达通旧现场和卡包不把整块 $fill 填充的历史读数当成港币余额', (tester) async {
        final app = await recoverWallet(
          tester,
          _Reader(_CardKind.octopus),
          '50.00',
        );
        final capture = app.recoveredCapture!;
        final pending = capture.pending!;
        final raw = fill == 0 ? 0 : 0xFFFFFFFF;
        final amount = raw * 10 - 3500;
        final old = jsonDecode(capture.snapshotJson!) as Map<String, dynamic>;
        // Earlier readers recorded both the complete 0117 block and a
        // normalized amount, even if all sixteen bytes were padding.
        old['octopusPurse']['raw'] = raw;
        old['octopusPurse']['amountMinor'] = amount;
        final system = old['felicaSystems']['8008'];
        final block = (system['rawBlocks'] as List).single;
        expect(block['label'], '0117 / 0');
        block['bytes'] = List.filled(16, fill);
        final json = jsonEncode(old);
        final legacyText = 'HK\$${(amount / 100).toStringAsFixed(2)}';
        app.recoveredCapture = RecoveryCapture(
          readAt: capture.readAt,
          frames: capture.frames,
          summary: {
            ...capture.summary,
            'balanceText': legacyText,
            'octopusInclusiveBalanceMinor': raw * 10,
          },
          snapshotJson: json,
        );
        final controller = tester.gallery;
        for (final include in [true, false]) {
          await app.setIncludeOctopusOverdraft(include);
          await _settleIo(tester);
          expect(controller.balanceFor(controller.current), '港币余额未读取');
        }
        await tester.openTransitData();
        expect(find.text('港币余额未读取'), findsWidgets);
        expect(find.text(legacyText), findsNothing);
        final repo = app.cardRepository;
        await tester.runAsync(
          () => repo.saveIdentity(
            fingerprint: pending.fingerprint,
            identity: pending.identity,
            currencyCode: 'HKD',
            balanceFen: amount,
            sessionDataJson: json,
            readAt: capture.readAt,
          ),
        );
        final card = (await tester.savedCards(repo))!.single;
        expect(card.balanceFen, amount);
        expect(card.balanceText, '港币余额未读取');
        final preview = await tester.runAsync(
          () => repo.walletPreview(card.id),
        );
        expect(preview!.card.balanceText, '港币余额未读取');
        final history = await tester.runAsync(
          () => ArchiveHistory(repo).load(card.id),
        );
        expect(history!.balanceText, '港币余额未读取');
        await _unmount(tester);
        final cold = await _showGallery(tester, database: repo.db);
        await tester.openLoadedWallet();
        expect(find.text('港币余额未读取'), findsWidgets);
        await cold.app.setIncludeOctopusOverdraft(true);
        await _settleIo(tester);
        expect(find.text('港币余额未读取'), findsWidgets);
        _expectKey(ValueKey('wallet-number-${card.id}'), findsNothing);
        expect((await tester.savedCards(repo))!.single, card);
        await _unmount(tester);
      });
    }

    for (final dual in [false, true]) {
      testWidgets('八达通 8008 专家钱包仅取同一 IDm 的已读金额，含 TU=$dual', (tester) async {
        final app = await recoverWallet(
          tester,
          dual
              ? (_OctopusTunionReader()..balanceFen = 4205)
              : _Reader(_CardKind.octopus),
          '50.00',
        );
        final capture = app.recoveredCapture!;
        await _navigate(tester, 'expert');
        final header = find.textContaining('FeliCa 8008');
        await tester.ensureVisibleAndSettle(header);
        await tester.tapAndSettle(header);
        _expectLabels(['八达通钱包 · HKD', r'HK$50.00']);
        await app.setIncludeOctopusOverdraft(true);
        await _settleIo(tester);
        expect(find.text(r'HK$85.00'), findsOneWidget);

        for (final missing in [false, true]) {
          final snapshot = jsonDecode(capture.snapshotJson!) as Map;
          final system = snapshot['felicaSystems']['8008'] as Map;
          if (missing) {
            system.remove('idm');
          } else {
            system['idm'] = '0101090909090909';
          }
          app.recoveredCapture = RecoveryCapture(
            readAt: capture.readAt,
            summary: capture.summary,
            frames: capture.frames,
            snapshotJson: jsonEncode(snapshot),
          );
          await app.setIncludeOctopusOverdraft(missing);
          await _settleIo(tester);
          expect(find.text('港币余额未读取'), findsOneWidget);
          _expectLabels([r'HK$50.00', r'HK$85.00', '¥42.05'], findsNothing);
        }
        await _unmount(tester);
      });
    }

    testWidgets('八达通全国版重启恢复后保留同次港币余额与人民币 TU 侧金额', (tester) async {
      final app = await recoverWallet(
        tester,
        _OctopusTunionReader()..balanceFen = 4205,
        '50.00',
      );
      final capture = app.recoveredCapture!;
      final snapshot = CardSessionSnapshot.decode(capture.snapshotJson!)!;
      expect(snapshot.recordProvenance['tuBalanceFen'], 4205);
      expect(app.parsedCard, isNull);
      await tester.openTransitData();
      _expectLabels(['HKD', r'HK$50.00'], findsWidgets);
      _expectLabels(['TU侧金额', '¥42.05']);
      await app.setIncludeOctopusOverdraft(true);
      await tester.pumpAndSettle();
      expect(find.text(r'HK$85.00'), findsWidgets);
      expect(find.text('¥42.05'), findsOneWidget);
      expect(app.recoveredCapture, same(capture));

      final inconsistent = jsonDecode(capture.snapshotJson!) as Map;
      inconsistent['recordProvenance']['rawApplicationSerial'] = 'different';
      app.recoveredCapture = RecoveryCapture(
        readAt: capture.readAt,
        summary: capture.summary,
        frames: capture.frames,
        snapshotJson: jsonEncode(inconsistent),
      );
      await app.setIncludeOctopusOverdraft(false);
      await _settleIo(tester);
      expect(find.text(r'HK$50.00'), findsWidgets);
      _expectLabels(['TU侧金额', '¥42.05'], findsNothing);

      // A checkpoint can finish before its archive snapshot is prepared.
      app.recoveredCapture = RecoveryCapture(
        readAt: capture.readAt,
        summary: capture.summary,
        frames: capture.frames,
      );
      await app.setIncludeOctopusOverdraft(true);
      await _settleIo(tester);
      _expectLabels(['TU侧金额', '¥42.05']);
      await _unmount(tester);
    });

    testWidgets('八达通全国版专家页的账户货币是 HKD，TU 观察金额仍以人民币显示', (tester) async {
      final fixture = await _showGallery(
        tester,
        kind: _CardKind.octopus,
        reader: _OctopusTunionReader()..balanceFen = 4205,
      );
      await _read(tester, '开始读取', saveNew: true);
      expect(fixture.app.currentOctopusResult?.balanceMinor, 5000);
      expect(fixture.app.parsedCard?.info.balanceFen, 4205);
      await _navigate(tester, 'expert');
      expect(find.text('HKD'), findsWidgets);
      expect(find.text('CNY'), findsNothing);
      await tester.tapAndSettle(find.text('交通数据解析'));
      _expectLabels(['HKD', r'HK$50.00'], findsWidgets);
      _expectLabels(['TU侧金额', '¥42.05']);
      await _unmount(tester);
    });

    for (final withTu in [true, false]) {
      testWidgets('天府通${withTu ? '交通联合卡' : '单标卡'}切换余额并在重启后的卡包和详情保留余次', (
        tester,
      ) async {
        final db = testDatabase();
        final store = MemorySettingsStore();
        final fixture = await _showGallery(
          tester,
          database: db,
          reader: _TftReader(withTu: withTu),
          settingsStore: store,
        );
        await _read(tester, '开始读取', saveNew: true);
        final before = (await tester.savedCards(fixture.repository))!.single;
        final controller = tester.gallery;
        expect(before.balanceFen, withTu ? 10000 : 1234);
        expect(find.text(withTu ? '100.00' : '12.34'), findsWidgets);
        final ledger = controller.trips;
        final selector = ValueKey(
          withTu
              ? 'tft-tunion-balance-selector'
              : 'tft-standalone-balance-selector',
        );
        Future<void> selectBalance(String option) async {
          final menu = find.text('余额与透支额度');
          await _openSettingsControl(tester, menu);
          await tester.tapAndSettle(menu);
          await tester.tapKeyAndSettle(selector);
          await tester.tapKeyAndSettle(ValueKey('menu-option-$option'));
          await tester.popAndSettle();
          await tester.popAndSettle();
        }

        if (withTu) {
          await selectBalance('地方钱包余额');
          expect(find.text('12.34'), findsWidgets);
        }
        await selectBalance('公交次卡余额');
        expect(find.text('剩余 7 次'), findsWidgets);
        expect(find.text('CN ¥'), findsNothing);
        expect(controller.trips, same(ledger));
        expect(fixture.native.discoveries, 1);
        await _navigate(tester, 'trips');
        expect(find.text('剩余 7 次'), findsWidgets);
        await tester.openTransitData();
        expect(find.text('剩余次数'), findsOneWidget);
        expect(find.text('剩余 7 次'), findsWidgets);
        await _awaitStoredView(tester, db, before.id);
        final preview = await tester.runAsync(
          () => fixture.repository.walletPreview(before.id),
        );
        final apps = ApplicationEvidence.parseList(
          preview!.card.sessionSnapshot!.extensions['applicationEvidence'],
        );
        final balances = TftBalances.fromApplications(
          apps,
          fixture.native.readAt,
        )!;
        expect(balances.localFen, 1234);
        expect(balances.tuFen, withTu ? 10000 : null);
        expect(balances.remainingTrips, 7);
        await _unmount(tester);

        final cold = await _showGallery(
          tester,
          database: db,
          settingsStore: store,
        );
        await tester.openLoadedWallet();
        expect(find.text('剩余 7 次'), findsWidgets);
        await tester.tapKeyAndLoad(ValueKey('wallet-card-${before.id}'));
        expect(find.text('剩余 7 次'), findsWidgets);
        await tester.popAndSettle();
        await selectBalance('地方钱包余额');
        expect(find.text('12.34'), findsWidgets);
        if (withTu) {
          await selectBalance('交通联合（TU）余额');
          expect(find.text('100.00'), findsWidgets);
        }
        expect(cold.native.discoveries, 0);
        expect((await tester.savedCards(cold.repository))!.single, before);
        await _unmount(tester);
        // Old derived headers contain only the primary balance. They must
        // yield to the preview query even before re-indexing finishes.
        await tester.runAsync(() async {
          await db.customStatement('UPDATE archive_display_index SET format=2');
          expect(await cold.repository.displayIndex.header(before.id), isNull);
          expect(await cold.repository.displayIndex.read(before.id), isNull);
        });
      });
    }

    testWidgets('八达通开关即时切换港币余额，卡包使用同一份已保存的读数', (tester) async {
      final fixture = await _showGallery(tester, kind: _CardKind.octopus);
      await _read(tester, '开始读取', saveNew: true);
      expect(find.text('50.00'), findsWidgets);
      final before = (await tester.savedCards(fixture.repository))!.single;
      final menu = find.text('余额与透支额度');
      await _openSettingsControl(tester, menu);
      await tester.tapAndSettle(menu);
      await tester.tapAndSettle(
        find.widgetWithText(SwitchListTile, '八达通可透支余额'),
      );
      expect(fixture.app.includeOctopusOverdraft, isTrue);
      expect(fixture.app.includeShanghaiOverdraft, isFalse);
      await tester.popAndSettle();
      await tester.popAndSettle();
      expect(find.text('85.00'), findsWidgets);
      await _navigate(tester, 'expert');
      expect(find.text('HKD'), findsWidgets);
      await tester.tapAndSettle(find.text('交通数据解析'));
      _expectLabels([r'HK$85.00', 'HKD'], findsWidgets);
      await _navigate(tester, 'cards');
      final value = find.byKey(ValueKey('wallet-number-${before.id}'));
      await tester.waitUntil(
        () =>
            value.evaluate().isNotEmpty &&
            tester.widget<Text>(value).data == '85.00',
        '卡包应显示含透支额度的港币余额',
      );
      final after = (await tester.savedCards(fixture.repository))!.single;
      expect(after.sessionDataJson, before.sessionDataJson);
      expect(after.balanceFen, before.balanceFen);
      expect(fixture.native.discoveries, 1);
      await _unmount(tester);
    });

    Future<void> checkColdOctopusBalance(
      WidgetTester tester, {
      required bool dual,
    }) async {
      final database = testDatabase();
      final source = await _showGallery(
        tester,
        kind: _CardKind.octopus,
        reader: dual ? (_OctopusTunionReader()..balanceFen = 4205) : null,
        database: database,
      );
      await _read(tester, '开始读取', saveNew: true);
      final saved = (await tester.savedCards(source.app.cardRepository))!
          .single;
      if (dual) {
        expect(saved.cardType, CardTypes.chinaTunion);
        expect(saved.balanceFen, 4205);
        expect(saved.currencyCode, 'CNY');
      }
      await _unmount(tester);
      final restored = await _showGallery(tester, database: database);
      await tester.openLoadedWallet();
      final number = find.byKey(ValueKey('wallet-number-${saved.id}'));
      String? shown() =>
          number.evaluate().isEmpty ? null : tester.widget<Text>(number).data;
      expect(shown(), '50.00');
      await restored.app.setIncludeOctopusOverdraft(true);
      await _settleIo(tester);
      expect(shown(), '85.00');
      expect(restored.native.discoveries, 0);
      final unchanged = await tester.savedCards(restored.app.cardRepository);
      expect(unchanged!.single, saved);
      await _unmount(tester);
    }

    testWidgets('冷启动的卡包行保留八达通港币净额和含额度读数', (tester) async {
      await checkColdOctopusBalance(tester, dual: false);
    });

    testWidgets('未下载卡种资料时，全国通按通用交通联合存档也可切换港币额度', (tester) async {
      await checkColdOctopusBalance(tester, dual: true);
    });

    testWidgets('冷启动后从 FeliCa 快照恢复两个金额和按卡类确定的额度', (tester) async {
      final database = testDatabase();
      final source = await _showGallery(
        tester,
        kind: _CardKind.octopus,
        database: database,
      );
      await _read(tester, '开始读取', saveNew: true);
      final saved = (await tester.savedCards(source.app.cardRepository))!
          .single;
      await _unmount(tester);

      final restored = await _showGallery(tester, database: database);
      restored.app.recoveredCapture = RecoveryCapture(
        readAt: _readAt,
        summary: {'cardName': saved.displayName},
        frames: const [],
        snapshotJson: saved.sessionDataJson,
        canSave: false,
      );
      await restored.app.setIncludeOctopusOverdraft(true);
      await tester.pumpAndSettle();
      expect(find.text('85.00'), findsWidgets);
      await _navigate(tester, 'expert');
      expect(find.text('HKD'), findsWidgets);
      await tester.tapAndSettle(find.text('交通数据解析'));
      _expectLabels([r'HK$85.00', r'HK$35.00（按卡类）'], findsWidgets);
      await restored.app.setIncludeOctopusOverdraft(false);
      await tester.pumpAndSettle();
      expect(find.text(r'HK$50.00'), findsWidgets);
      expect(restored.native.discoveries, 0);
      await _unmount(tester);
    });

    testWidgets('keep the read projection and publish once per tap', (
      tester,
    ) async {
      final fixture = await _showGallery(tester);
      await _read(tester, '开始读取');
      await _settleIo(tester);
      await tester.tapAndSettle(find.byTooltip('设置'));

      final autoSave = find.widgetWithText(SwitchListTile, '自动保存');
      await tester.scrollGalleryTo(autoSave, 200);
      await tester.reveal(autoSave);
      final overdraft = find.widgetWithText(SwitchListTile, '上海交通卡可透支余额');
      final logs = find.widgetWithText(SwitchListTile, '记录运行日志');

      final live = _liveAdapter(tester);
      final controller = live.controller;
      var liveNotifies = 0;
      live.notifier.addListener(() => liveNotifies++);
      var prefsNotifies = 0;
      fixture.preferences.addListener(() => prefsNotifies++);

      final trips = controller.trips;
      final cards = controller.cards;
      final ledgers = controller.liveLedgers;
      expect(trips, isNotEmpty);
      expect(prefsNotifies, 0);

      // Toggling a setting must publish the switch in the same frame while the
      // read projection stays untouched: trips, cards and ledgers are the
      // expensive objects that used to be rebuilt on every notification.
      await tester.tap(autoSave);
      await tester.pump();
      expect(controller.autoSaveEnabled, isTrue);
      expect(tester.widget<SwitchListTile>(autoSave).value, isTrue);
      expect(identical(controller.trips, trips), isTrue);
      expect(identical(controller.cards, cards), isTrue);
      expect(identical(controller.liveLedgers, ledgers), isTrue);
      expect(prefsNotifies, 0, reason: 'card faces must not be restored again');
      expect(
        liveNotifies,
        1,
        reason: 'one publish per tap, not one per listener',
      );

      await tester.tap(autoSave);
      await tester.pump();
      expect(controller.autoSaveEnabled, isFalse);
      expect(liveNotifies, 2);
      expect(prefsNotifies, 0);
      expect(identical(controller.trips, trips), isTrue);
      await tester.pumpAndSettle();

      // Rapid reversals stay one publish per intent.
      for (final expected in [true, false, true, false]) {
        await tester.tap(autoSave);
        await tester.pump();
        expect(tester.widget<SwitchListTile>(autoSave).value, expected);
        expect(controller.autoSaveEnabled, expected);
      }
      expect(liveNotifies, 6);
      expect(prefsNotifies, 0);
      expect(identical(controller.trips, trips), isTrue);
      await tester.pumpAndSettle();

      // The overdraft interpretation genuinely reprojects the records, but only
      // once per change and still without duplicate publishes.
      await tester.tapAndSettle(find.text('余额与透支额度'));
      final beforeOverdraft = liveNotifies;
      final projected = controller.trips;
      await tester.tap(overdraft);
      await tester.pump();
      expect(controller.includeOverdraft, isTrue);
      expect(find.textContaining('总余额包含固定 8 元额度'), findsOneWidget);
      expect(identical(controller.trips, projected), isFalse);
      expect(liveNotifies, beforeOverdraft + 1);
      await tester.pumpAndSettle();

      await tester.popAndSettle();
      await tester.scrollGalleryTo(logs, 200);
      await tester.reveal(logs);
      final loggedTrips = controller.trips;
      final beforeLogs = liveNotifies;
      final beforeLogsPrefs = prefsNotifies;
      await tester.tap(logs);
      await tester.pump();
      expect(controller.logsEnabled, isTrue);
      expect(tester.widget<SwitchListTile>(logs).value, isTrue);
      expect(identical(controller.trips, loggedTrips), isTrue);
      expect(prefsNotifies, beforeLogsPrefs);
      expect(liveNotifies, beforeLogs + 1);
      await tester.pumpAndSettle();
      await _unmount(tester);
    });

    testWidgets('publish the new value before the write completes', (
      tester,
    ) async {
      final store = _PendingSettingsStore({
        SettingsKeys.autoSaveEnabled: 'true',
      });
      final fixture = await _showGallery(tester, settingsStore: store);
      await _read(tester, '开始读取');
      await _settleIo(tester);
      await tester.tapAndSettle(find.byTooltip('设置'));

      final autoSave = find.widgetWithText(SwitchListTile, '自动保存');
      await tester.scrollGalleryTo(autoSave, 200);
      await tester.reveal(autoSave);

      await tester.tap(autoSave);
      await tester.pump();
      expect(tester.widget<SwitchListTile>(autoSave).value, isFalse);
      expect(fixture.app.autoSaveEnabled, isFalse);
      expect(store.pendingWrites, 1);
      expect(
        store.values[SettingsKeys.autoSaveEnabled],
        'true',
        reason: 'the UI must not wait for the queued disk write',
      );
      store.releaseAll();
      await tester.pumpAndSettle();
      expect(store.values[SettingsKeys.autoSaveEnabled], 'false');

      final logs = find.widgetWithText(SwitchListTile, '记录运行日志');
      await tester.scrollGalleryTo(logs, 200);
      await tester.reveal(logs);
      await tester.tap(logs);
      await tester.pump();
      expect(tester.widget<SwitchListTile>(logs).value, isTrue);
      expect(fixture.app.loggingEnabled, isTrue);
      expect(store.values.containsKey(SettingsKeys.loggingEnabled), isFalse);
      store.releaseAll();
      await tester.pumpAndSettle();
      expect(store.values[SettingsKeys.loggingEnabled], 'true');
      await _unmount(tester);
    });

    testWidgets('recovery capture reprojects when the overdraft flag changes', (
      tester,
    ) async {
      final fixture = await _showGallery(tester);
      await _read(tester, '开始读取');
      await _settleIo(tester);
      final pending = fixture.app.pendingCardSave;
      expect(pending?.sessionDataJson, isNotNull);
      // A recovered capture replays the same snapshot after a restart: the
      // projection is memoized while nothing changes, but the overdraft flag
      // still decides how the records are read.
      fixture.app.recoveredCapture = RecoveryCapture(
        readAt: _readAt,
        summary: {'cardName': pending!.displayName, 'balanceText': '余额未知'},
        frames: const [],
        pending: pending,
        snapshotJson: pending.sessionDataJson,
        canSave: true,
      );
      final live = _liveAdapter(tester);
      final controller = live.controller;
      final autoSave = find.widgetWithText(SwitchListTile, '自动保存');
      await _openSettingsControl(tester, autoSave);
      // The first tap after the capture is installed publishes the recovery
      // projection; the next one must still reproject because the overdraft
      // flag decides how those records are read.
      await tester.tap(autoSave);
      await tester.pump();
      final projected = controller.trips;
      expect(projected, isNotEmpty);
      await tester.tapAndSettle(find.text('余额与透支额度'));
      final overdraft = find.widgetWithText(SwitchListTile, '上海交通卡可透支余额');
      expect(overdraft, findsOneWidget);
      await tester.tap(overdraft);
      await tester.pump();
      expect(controller.includeOverdraft, isTrue);
      expect(
        identical(controller.trips, projected),
        isFalse,
        reason: 'the overdraft flag is part of the projection signature',
      );
      await tester.pumpAndSettle();
      await _unmount(tester);
    });
  });

  Future<GalleryController> showStartupWallet(
    WidgetTester tester,
    _ObservedPreviewRepository repo,
    List<CardArchiveDocument> cards, {
    _Reader? reader,
  }) async {
    _size(tester);
    final app = _ObservedDetailApp(repo, channel: reader);
    addTearDown(app.dispose);
    final preferences = _memoryPreferences();
    await tester.runAsync(() async {
      await app.init();
      await repo.importDocuments(cards);
    });
    await tester.pumpWidget(GalleryApp(liveApp: app, preferences: preferences));
    await tester.pump();
    expect(repo.requested, isEmpty, reason: '首帧不触发档案读取');
    await _settleIo(tester);
    return tester.gallery;
  }

  testWidgets('首页空闲只准备卡包前 3 张，首次切页保留结果且不提前发布流水', (tester) async {
    final repo = _ObservedPreviewRepository(testDatabase());
    final controller = await showStartupWallet(tester, repo, [
      for (var i = 0; i < 25; i++)
        walletCard('card-${i.toString().padLeft(2, '0')}'),
    ]);
    await tester.waitForPrepared(controller, 3, '首页闲置时按顺序完成前三张卡的详情准备');
    await tester.pump(const Duration(seconds: 2));
    expect(repo.requested, ['card-00', 'card-01', 'card-02']);
    expect(repo.indexSubscriptions, 0);
    expect(controller.savedCards, isEmpty);
    expect(controller.liveLedgers, isEmpty);
    await tester.tap(find.byKey(const ValueKey('nav-cards')));
    await tester.waitUntil(
      () => find
          .byKey(const ValueKey('wallet-card-card-00'))
          .evaluate()
          .isNotEmpty,
      '卡包列表首次挂载',
    );
    expect(repo.indexSubscriptions, 1);
    expect(debugPreparedWalletDetails(controller), 3);
    expect(controller.liveLedgers, isEmpty);
    await tester.pumpAndSettle();
    await tester.waitForPrepared(controller, 4, '停稳后仅补第 4 张可见卡');
    expect(repo.requested, ['card-00', 'card-01', 'card-02', 'card-03']);
    await _navigate(tester, 'home');
    await tester.pump(const Duration(seconds: 2));
    expect(debugPreparedWalletDetails(controller), 0);
    expect(repo.requested, hasLength(4), reason: '退出卡包后不会再次启动冷启动任务');
    await _unmount(tester);
  });

  testWidgets('首页空闲任务让出滚动和切页，内存压力后不再追加读取', (tester) async {
    final repo = _ObservedPreviewRepository(testDatabase());
    final controller = await showStartupWallet(tester, repo, [
      walletCard('a'),
      walletCard('b'),
      walletCard('c'),
    ]);
    await tester.waitForPrepared(controller, 1, '首张准备完成');
    tester.view.physicalSize = const Size(412, 374);
    await tester.pump();
    final scroll = tester.state<ScrollableState>(galleryVerticalScroll());
    final drag = await tester.startGesture(
      tester.getCenter(galleryVerticalScroll()),
    );
    await drag.moveBy(const Offset(0, -50));
    await tester.pump();
    expect(scroll.position.isScrollingNotifier.value, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(repo.requested, ['a']);
    await drag.up();
    tester.view.physicalSize = const Size(412, 892);
    await tester.pump();
    await _navigate(tester, 'trips');
    await tester.pump(const Duration(seconds: 1));
    expect(repo.requested, ['a']);
    expect(repo.indexSubscriptions, 0);
    tester.binding.handleMemoryPressure();
    expect(debugPreparedWalletDetails(controller), 0);
    await _navigate(tester, 'home');
    await tester.pump(const Duration(seconds: 2));
    expect(repo.requested, ['a']);
    await _unmount(tester);
  });

  testWidgets('首页空闲预取期间开始读卡，暂停后台任务直到读卡结束', (tester) async {
    final waiting = Completer<void>();
    final repo = _ObservedPreviewRepository(
      testDatabase(),
      inputReady: waiting.future,
    );
    final response = Completer<NfcScanResult?>();
    final reader = _Reader(_CardKind.tu)..response = response;
    final controller = await showStartupWallet(tester, repo, [
      walletCard('a'),
      walletCard('b'),
    ], reader: reader);
    await tester.waitUntil(() => repo.requested.isNotEmpty, '首页已请求第一张');
    await tester.tap(find.widgetWithText(TextButton, '开始读取'));
    await tester.waitUntil(() => reader.discoveries == 1, 'NFC 发现不等待预取');
    waiting.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(controller.readState, GalleryReadState.reading);
    expect(repo.requested, ['a']);
    expect(debugPreparedWalletDetails(controller), 0);
    response.complete(null);
    await _settleIo(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(reader.discoveries, 1);
    await tester.waitForPrepared(controller, 2, '读卡结束后恢复闲时准备');
    expect(repo.indexSubscriptions, 0);
    expect(controller.liveLedgers, isEmpty);
    await _unmount(tester);
  });

  testWidgets('首页空闲预加载不因个别列表摘要迟到丢失，点卡仍核验新名称', (tester) async {
    final pending = Completer<void>();
    final repo = _ObservedPreviewRepository(
      testDatabase(),
      previewReady: pending.future,
      previewId: 'b',
    );
    final controller = await showStartupWallet(tester, repo, [
      walletCard('a'),
      walletCard('b'),
      walletCard('c'),
    ]);
    await tester.waitForPrepared(controller, 3, '首页已就绪');
    await tester.runAsync(() => repo.renameCard('b', '改名后的卡'));
    await _navigate(tester, 'cards');
    await tester.pump(const Duration(milliseconds: 300));
    expect(debugPreparedWalletDetails(controller), 3, reason: '摘要正在加载的可见卡仍应保留');
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-b'));
    expect(controller.selectedCard.name, '改名后的卡');
    expect(repo.requested, ['a', 'b', 'c']);
    pending.complete();
    await _unmount(tester);
  });

  testWidgets('卡包只在停稳后预热可见卡，滚动、切页和内存压力限制后台读取', (tester) async {
    final reads = _WalletDetailReads();
    final db = _interceptedArchive(reads);
    await tester.runAsync(
      () => CardRepository(
        db,
      ).importDocuments([for (var i = 0; i < 25; i++) walletCard('card-$i')]),
    );
    await _showGallery(tester, database: db);
    final controller = tester.gallery;
    for (final page in ['trips', 'expert']) {
      await _navigate(tester, page);
      await tester.pump(const Duration(seconds: 1));
      expect(reads.selected, isEmpty);
    }
    await _navigate(tester, 'cards');
    Finder tile(String id) => find.byKey(ValueKey('wallet-card-$id'));
    List<String> visible() {
      final viewport = tester.getRect(find.byType(CustomScrollView).last);
      final header = tester.getRect(
        find.byKey(const ValueKey('wallet-summary')),
      );
      final content = Rect.fromLTRB(
        viewport.left,
        header.bottom,
        viewport.right,
        viewport.bottom,
      );
      return [
        for (final card in controller.savedCards)
          if (tile(card.id).evaluate().isNotEmpty &&
              tester.getRect(tile(card.id)).overlaps(content))
            card.id,
      ].take(4).toList();
    }

    final initial = visible();
    expect(initial, isNotEmpty);
    await tester.waitUntil(
      () => debugPreparedWalletDetails(controller) == initial.length,
      '首屏预加载',
    );
    expect(reads.selected, unorderedEquals(initial));
    expect(controller.liveLedgers, isEmpty);
    final drag = await tester.startGesture(tester.getCenter(tile(initial[1])));
    await drag.moveBy(const Offset(0, -48));
    await tester.pump();
    await drag.moveBy(const Offset(0, -920));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(reads.selected, unorderedEquals(initial), reason: '手指拖动期间不追加详情请求');
    await drag.up();
    await tester.pumpAndSettle();
    final next = visible();
    expect(next, isNotEmpty);
    final added = next.where((id) => !initial.contains(id)).toList();
    expect(added, isNotEmpty);
    await tester.waitUntil(
      () =>
          reads.selected.length >= initial.length + added.length &&
          debugPreparedWalletDetails(controller) == next.length,
      '只保留滚动后可见的卡片',
    );
    expect(reads.selected, unorderedEquals([...initial, ...added]));
    expect(controller.liveLedgers, isEmpty);
    tester.view.physicalSize = const Size(412, 490);
    await tester.pumpAndSettle();
    final compact = visible();
    expect(compact.length, lessThan(next.length));
    await tester.waitUntil(
      () => debugPreparedWalletDetails(controller) == compact.length,
      '分屏缩小后释放被移出视口的详情',
    );
    expect(reads.selected, unorderedEquals([...initial, ...added]));
    tester.view.physicalSize = const Size(412, 892);
    await tester.pump();
    await _navigate(tester, 'home');
    expect(debugPreparedWalletDetails(controller), 0);
    final outside = reads.selected.length;
    await tester.pump(const Duration(seconds: 1));
    expect(reads.selected, hasLength(outside));
    await _navigate(tester, 'cards');
    await tester.waitUntil(
      () => debugPreparedWalletDetails(controller) > 0,
      '重进卡包后恢复预加载',
    );
    tester.binding.handleMemoryPressure();
    final pressure = reads.selected.length;
    await tester.pump(const Duration(seconds: 1));
    expect(debugPreparedWalletDetails(controller), 0);
    expect(reads.selected, hasLength(pressure));
    await _unmount(tester);
  });

  testWidgets('卡包预取原文迟到不阻塞点卡，迟到的后台结果不覆盖已显示详情', (tester) async {
    final pending = Completer<void>();
    final repo = _ObservedPreviewRepository(
      testDatabase(),
      inputReady: pending.future,
    );
    final controller = await showStartupWallet(tester, repo, [walletCard('a')]);
    await tester.waitUntil(() => repo.requested.isNotEmpty, '已在首页发出预取请求');
    try {
      await _navigate(tester, 'cards');
      await tester.tap(find.byKey(const ValueKey('wallet-card-a')));
      await tester.pump();
      expect(controller.liveLedgers, contains('a'));
      expect(find.text('最近交易'), findsOneWidget);
    } finally {
      pending.complete();
    }
    final shown = controller.liveLedgers['a'];
    await _settleIo(tester);
    expect(controller.liveLedgers['a'], same(shown));
    expect(repo.requested, ['a']);
    await _unmount(tester);
  });

  for (final (count, credits, background, size) in [
    (22, 0, false, 1),
    (4, 4, false, 1),
    (22, 0, true, 1),
    (22, 0, true, 8),
  ]) {
    final storage = size > 1
        ? '后台文件库 $size 张卡点第 3 张'
        : background
        ? '后台文件库'
        : '内存库';
    testWidgets('首页空闲预加载 $count 组进出站与 $credits 笔充值，进卡包立即点卡（$storage）', (
      tester,
    ) async {
      final reads = _WalletDetailReads();
      final folder = background
          ? Directory.systemTemp.createTempSync('trafarch-wallet-')
          : null;
      if (folder != null) addTearDown(() => folder.deleteSync(recursive: true));
      final executor = folder == null
          ? NativeDatabase.memory()
          : await tester.runAsync(
              () async => NativeDatabase.createInBackground(
                File('${folder.path}/wallet.sqlite'),
              ),
            );
      final db = AppDatabase(
        DatabaseConnection(
          executor!.interceptWith(reads),
          closeStreamsSynchronously: true,
        ),
      );
      addTearDown(db.close);
      final docs = [
        for (var i = 0; i < size; i++)
          _journeyCard(
            'commute-$i',
            count,
            numberSuffix: count + i,
            credits: credits,
          ),
      ];
      final first = docs.take(3).map((doc) => doc.card.id).toList();
      final id = first.last;
      final boundary = background ? null : await prepareCapture(tester);
      await tester.runAsync(() => CardRepository(db).importDocuments(docs));
      final fixture = await _showGallery(
        tester,
        database: db,
        captureBoundary: boundary,
        railLineCatalog: boundary == null
            ? null
            : await tester.runAsync(loadRailVisualFixture),
      );
      final controller = tester.gallery;
      await tester.waitUntil(
        () => debugPreparedWalletDetails(controller) == first.length,
        '进入卡包前应在首页完成解码与行程配对',
      );
      expect(controller.page, GalleryPage.home);
      expect(controller.liveLedgers, isEmpty);
      final preloaded = reads.selected.toList();
      await tester.tap(find.byKey(const ValueKey('nav-cards')));
      final tile = find.byKey(ValueKey('wallet-card-$id'));
      await tester.waitUntil(
        () => tile.hitTestable().evaluate().isNotEmpty,
        '卡片刚可点按',
      );
      expect(debugPreparedWalletDetails(controller), first.length);
      expect(controller.liveLedgers, isEmpty);
      await tester.tap(tile);
      var frames = 0, progressFrames = 0;
      await tester.pump();
      while (!controller.liveLedgers.containsKey(id) && frames < 100) {
        _expectKey(ValueKey('detail-card-face-$id'));
        expect(find.text('暂无交易记录'), findsNothing);
        expect(find.byTooltip('导出本卡记录'), findsNothing);
        if (find.byType(LinearProgressIndicator).evaluate().isNotEmpty ||
            find.byType(CircularProgressIndicator).evaluate().isNotEmpty) {
          progressFrames++;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 16)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        frames++;
      }
      if (captureDir != null) {
        debugPrint(
          'wallet $count + $credits ($storage), prefetched=$preloaded '
          'reads=${reads.selected} frames=$frames progress=$progressFrames',
        );
      }
      final ledger = controller.liveLedgers[id]!;
      expect(ledger.where((r) => r['kind'] == 'rail').length, count);
      expect(ledger.where((r) => r['kind'] == 'recharge').length, credits);
      expect(ledger, hasLength(count + credits));
      expect(find.text('最近交易'), findsOneWidget);
      expect(find.text('暂无交易记录'), findsNothing);
      expect(fixture.app.scanning, isFalse);
      expect(preloaded, first);
      expect(reads.selected, [...first, id], reason: '点按后只核验选中卡的一次原文');
      if (!background) {
        expect(frames, 0, reason: '内存库核验后首帧即挂载完整流水，无需再等工作线程');
      }
      expect(progressFrames, 0);
      if (boundary != null) {
        await tester.pumpAndSettle();
        await captureGalleryFrame(
          tester,
          boundary: boundary,
          name: 'wallet-detail-$count-$credits',
          outputDirectory: captureDir,
        );
        if (credits > 0) {
          await tester.drag(galleryVerticalScroll(), const Offset(0, -1060));
          await tester.pumpAndSettle();
          await captureGalleryFrame(
            tester,
            boundary: boundary,
            name: 'wallet-detail-recharges',
            outputDirectory: captureDir,
          );
        }
      }
      await _unmount(tester);
    });
  }

  testWidgets('核验卡片详情时撤回另一张卡的删除，保留已展开的卡面和分段', (tester) async {
    const id = 'loading-card';
    final gate = _BlockedArchiveRead(revisionOnly: true);
    final db = _interceptedArchive(gate);
    await tester.runAsync(
      () => CardRepository(db).importDocuments([
        _journeyCard(id, 22, numberSuffix: 458),
        walletCard('other'),
      ]),
    );
    final repo = (await _showGallery(tester, database: db)).repository;
    await _awaitStoredView(tester, db, id);
    tester.binding.handleMemoryPressure();
    await _navigate(tester, 'cards');
    final c = tester.gallery;
    c.showOverlay(GalleryOverlay.delete, card: c.savedCards.last);
    await tester.pumpAndSettle();
    await tester.tapAndLoad(find.text('删除卡片'));
    expect(c.savedCards.single.id, id);
    gate.armed = true;
    try {
      await tester.tap(find.byKey(const ValueKey('wallet-card-$id')));
      await tester.waitUntil(() => gate.entered.isCompleted, '等候本卡核验');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('消费统计'));
      await tester.pump();
      expect(c.detailTab, 1);
      await tester.tap(find.text('撤回'));
      await tester.waitUntil(() => c.savedCards.length == 2, '另一张卡已撤回');
      await tester.pump(const Duration(milliseconds: 400));
      _expectKey(const ValueKey('detail-card-face-$id'));
      expect(find.text('卡片信息'), findsOneWidget);
      expect(find.byTooltip('导出本卡记录'), findsNothing);
      expect(c.liveLedgers, isEmpty);
      await tester.tap(find.text('卡片信息'));
      await tester.pump();
      expect(c.detailTab, 2);
      await tester.runAsync(() => repo.renameCard(id, '目标卡新名称'));
      await tester.waitUntil(
        () => c.selectedCard.name == '目标卡新名称',
        '目标卡索引已变化',
      );
      await tester.pump();
      _expectKey(const ValueKey('detail-card-face-$id'), findsNothing);
      expect(c.liveLedgers, isEmpty);
    } finally {
      gate.release.complete();
      await _settleIo(tester);
    }
    expect(c.selectedCard.id, id);
    expect(c.selectedCard.name, '目标卡新名称');
    expect(c.detailTab, 2);
    expect(find.byTooltip('导出本卡记录'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('已取到本机投影时可直接选择消费统计，核验前不显示金额或导出', (tester) async {
    const id = 'pending-verification';
    final gate = _BlockedArchiveRead(revisionOnly: true);
    final db = _interceptedArchive(gate);
    await tester.runAsync(
      () =>
          CardRepository(db)
              .importDocuments([_journeyCard(id, 22, numberSuffix: 457)]),
    );
    await _showGallery(tester, database: db);
    await _awaitStoredView(tester, db, id);
    tester.binding.handleMemoryPressure();
    await _navigate(tester, 'cards');
    final c = tester.gallery;
    gate.armed = true;
    try {
      await tester.tap(find.byKey(const ValueKey('wallet-card-$id')));
      await tester.waitUntil(() => gate.entered.isCompleted, '核对修订');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byTooltip('导出本卡记录'), findsNothing);
      expect(c.liveLedgers, isEmpty);
      expect(find.text('暂无交易记录'), findsNothing);
      await tester.tap(find.text('消费统计'));
      await tester.pump();
      expect(c.detailTab, 1);
      expect(find.text('总消费'), findsNothing);
    } finally {
      gate.release.complete();
      await _settleIo(tester);
    }
    expect(find.text('22 次'), findsOneWidget);
    expect(find.byTooltip('导出本卡记录'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('卡包按下旧卡后取消不扫描档案正文，确认进入时仍核对旧详情', (tester) async {
    const id = 'legacy-press';
    final reads = _WalletDetailReads();
    final db = _interceptedArchive(reads);
    final repo = CardRepository(db);
    await _showGallery(tester, database: db);
    await tester.runAsync(
      () => repo.importDocuments([_journeyCard(id, 22, numberSuffix: 498)]),
    );
    await _awaitStoredView(tester, db, id);
    await _navigate(tester, 'cards');
    await _settleIo(tester);
    // Exercise the press itself without a prepared in-memory detail.
    tester.binding.handleMemoryPressure();
    await tester.runAsync(
      () => db.customStatement(
        'UPDATE archive_display_index SET format=9 WHERE card_id=?',
        [id],
      ),
    );
    reads.detailQueries = 0;
    reads.detailSourceChecks = 0;
    const key = ValueKey('wallet-card-$id');
    final gesture = await tester.startGesture(tester.getCenter(find.byKey(key)));
    try {
      await tester.waitUntil(() => reads.detailQueries > 0, '按下即核对本卡索引');
    } finally {
      await gesture.cancel();
    }
    await _settleIo(tester);
    expect(reads.detailSourceChecks, 0);
    expect(tester.gallery.liveLedgers, isEmpty);
    await tester.tapKeyAndLoad(key);
    expect(tester.gallery.liveLedgers[id], hasLength(22));
    expect(reads.detailSourceChecks, 1);
    await _unmount(tester);
  });

  for (final annual in [true, false]) {
    testWidgets('按下即开始读取，滑走或取消不能打开页面或复用旧结果 annual=$annual', (tester) async {
      const id = 'pressed-revision';
      final gate = _BlockedArchiveRead();
      final db = _interceptedArchive(gate);
      final repo = CardRepository(db);
      await _showGallery(tester, database: db);
      await tester.runAsync(
        () => repo.importDocuments([_journeyCard(id, 22, numberSuffix: 491)]),
      );
      await _awaitStoredView(tester, db, id);
      tester.binding.handleMemoryPressure();
      if (!annual) await _navigate(tester, 'cards');
      await _settleIo(tester);
      final c = tester.gallery;
      final before = c.page;
      final target = annual
          ? find.byTooltip('年度总结')
          : find.byKey(const ValueKey('wallet-card-$id'));
      gate.armed = true;
      final gesture = await tester.startGesture(tester.getCenter(target));
      try {
        for (var i = 0; i < 15 && !gate.entered.isCompleted; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 5));
        }
        expect(gate.entered.isCompleted, isTrue, reason: '数据库应和点击手势并行');
        expect(c.page, before);
        expect(c.liveLedgers, isEmpty);
      } finally {
        await gesture.cancel();
        gate.release.complete();
      }
      await _settleIo(tester);
      expect(c.page, before);
      expect(c.liveLedgers, isEmpty);
      await tester.runAsync(() => repo.deleteCard(id));
      await _settleIo(tester);
      if (annual) {
        await tester.tap(target);
        await tester.waitForText('还没有已保存的行程', '已取消的年度读取不能在删卡后发布');
        _expectKey(const ValueKey('annual-ticket'), findsNothing);
      } else {
        expect(target, findsNothing);
      }
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });
  }

  testWidgets('年度足迹等待原始查询时保留票面场景和返回，不显示零值或进度圈', (tester) async {
    final gate = _BlockedArchiveRead();
    final db = _interceptedArchive(gate);
    await _showGallery(tester, database: db);
    await _settleIo(tester);
    final c = tester.gallery;
    gate.armed = true;
    try {
      await tester.tap(find.byTooltip('年度总结'));
      await tester.waitUntil(() => gate.entered.isCompleted, '年度输入');
      await tester.pump(const Duration(milliseconds: 520));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      _expectKey(const ValueKey('annual-opening-scene'));
      _expectLabels(['乘车趟数', '还没有已保存的行程'], findsNothing);
      await tester.tapAndSettle(find.byTooltip('返回'));
      expect(c.page, GalleryPage.home);
    } finally {
      gate.release.complete();
      await _settleIo(tester);
    }
    expect(c.page, GalleryPage.home);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('展开超过 16 MiB 的流水能在冷开时从已核验分块直接跳到末笔', (tester) async {
    final reads = _WalletDetailReads();
    final db = _interceptedArchive(reads);
    const id = 'paged-field-card';
    final retained = 'x' * 9000;
    final doc = CardArchiveDocument(
      card: const SavedCard(
        id: id,
        cardFingerprint: 'test:paged',
        cardType: CardTypes.importedJson,
        officialName: '长流水',
        identificationSource: 'fields',
        createdAt: 1,
        updatedAt: 1,
      ),
      batches: const [],
      fieldObservationTimes: const {},
      importedRecords: [
        for (var i = 0; i < 2001; i++)
          {
            'time': '2026-11-22T08:11:11',
            'station': '站点$i',
            'record_type': '消费',
            'currency': 'CNY',
            'amount': '-1.50',
            'retained': retained,
          },
      ],
    );
    await tester.runAsync(() => CardRepository(db).importDocuments([doc]));
    await _showGallery(tester, database: db);
    await _awaitStoredView(tester, db, id);
    tester.binding.handleMemoryPressure();
    reads.largeTransfers = 0;
    await _navigate(tester, 'cards');
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
    final ledger = tester.gallery.liveLedgers[id]!;
    expect(ledger, hasLength(2001));
    expect(ledger.first['sub'], '站点0');
    expect(ledger.last['sub'], '站点2000');
    expect(ledger[1234]['fieldJson']['retained'], retained);
    expect(reads.largeTransfers, 0);
    await tester.tapAndSettle(find.text('消费统计'));
    expect(find.textContaining('001.50'), findsWidgets);
    await _unmount(tester);
  });

  test('逐批次计算与串行投影的原始槽位、顺序、来源完全一致', () {
    const id = 'prepared-batches';
    final doc = _journeyCard(id, 22, numberSuffix: 2208);
    final batches = [
      for (final n in [15, 11, 18, 18, 22])
        _journeyCard(
          id,
          n,
          numberSuffix: 2208,
        ).batches.single.copyWith(id: 'same-id', readAt: n),
      doc.batches.single.copyWith(id: 'invalid', payloadJson: '{'),
    ];
    final rows = ArchiveRows.fromDocument(doc.copyWith(batches: batches));
    final slots = ArchiveBatchRecords();
    final check = ArchiveBatchRecords();
    final wrong = ArchivePreparedBatch.decode(batches.first);
    expect(() => check.attach(batches[1], wrong), throwsArgumentError);
    for (final b in batches) {
      slots.attach(b, ArchivePreparedBatch.decode(b));
    }
    final direct = ArchiveHistory.project(rows, batchRecords: check);
    final merged = ArchiveHistory.project(rows, batchRecords: slots);
    Object facts(ArchiveHistoryRecord r) => [
      r.kind,
      r.fields,
      r.context.systemId,
      r.cardCityCode,
      [
        for (final s in r.sources)
          [s.batchId, s.path, s.provenance, s.busDisplay],
      ],
    ];
    expect(merged.records.map(facts), direct.records.map(facts));
    expect(
      merged.batches.map((b) => b.decoded.status),
      direct.batches.map((b) => b.decoded.status),
    );
    for (final (i, b) in merged.batches.indexed) {
      expect(slots[b]?.map(facts), check[direct.batches[i]]?.map(facts));
    }
  });

  testWidgets('旧档案尚未建索引时，详情和年度仍保留所有来源与重复观察的去重', (tester) async {
    const id = 'legacy-overlapping';
    final db = testDatabase();
    final repo = CardRepository(db);
    final base = _journeyCard(id, 22, numberSuffix: 309);
    await tester.runAsync(() async {
      await repo.importDocuments([
        base.copyWith(
          batches: [
            for (var n = 8; n <= 22; n++)
              _journeyCard(
                id,
                n,
                numberSuffix: 309,
              ).batches.single.copyWith(id: 'observed-$n', readAt: n),
          ],
        ),
      ]);
      final key = (await repo.displayIndex.pending()).single;
      await repo.displayIndex.publish(key, null);
    });
    await _showGallery(tester, database: db);
    final c = tester.gallery;
    tester.binding.handleMemoryPressure();
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForAnnualTicket('未索引卡片的年度投影');
    await tester.pumpAndSettle();
    expect(find.text('11 月乘车最多，共 22 趟'), findsOneWidget);
    c.back();
    await tester.pumpAndSettle();
    await _navigate(tester, 'cards');
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
    expect(c.liveLedgers[id], hasLength(22));
    expect(find.text('火车站'), findsWidgets);
    await tester.tapAndSettle(find.text('消费统计'));
    expect(find.text('22 次'), findsOneWidget);
    expect(find.textContaining('55.00'), findsWidgets);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  for (final ghost in [true, false]) {
    testWidgets('旧详情只在尾页有空白轨道槽时核对原档，保留正常行程 ghost=$ghost', (tester) async {
      final reads = _WalletDetailReads();
      final db = AppDatabase(
        DatabaseConnection(
          NativeDatabase.memory().interceptWith(reads),
          closeStreamsSynchronously: true,
        ),
      );
      addTearDown(db.close);
      final fixture = await _showGallery(tester, database: db);
      const id = 'legacy-rail';
      final card = _journeyCard(id, 25, numberSuffix: 42);
      final blank = '27017D${'00' * 11}${'FF' * 85}${'01' * 29}';
      final earlier = CardSessionSnapshot(
        rails: [
          TransitRecord(
            statusCode: 255,
            entryBalanceFen: 0xFFFFFFFF,
            exitAmountFen: 0xFFFFFFFF,
            rawHex: blank,
          ),
        ],
      ).encode();
      final document = card.copyWith(
        extensions: {'futureData': 'x' * (2 * 1024 * 1024)},
        batches: [
          ...card.batches,
          card.batches.single.copyWith(
            id: 'old',
            readAt: 2,
            payloadJson: earlier,
          ),
        ],
      );
      final repo = fixture.app.cardRepository;
      await tester.runAsync(() => repo.importDocuments([document]));
      await _awaitStoredView(tester, db, id);
      final current = (await tester.runAsync(
        () => repo.displayIndex.read(id),
      ))!;
      final pages = ArchiveProjectionPages.open(current.body);
      final records = pages.rows('records', (e) => e as Map);
      expect(records, hasLength(25));
      // Simulate an earlier projection that treated the fill bytes as a ride.
      final writer = ArchiveProjectionWriter();
      writer.add('records', records.length + 1, (i) {
        if (i < records.length) return records[i];
        return {
          ...records.first,
          'date': '日期未记录',
          'isoDate': null,
          'source': '0x1A 轨道记录',
          'sources': ['0x1A 轨道记录'],
          'rawHex': blank,
        };
      });
      final currencies = pages.metadata['currencies'] as List;
      for (var i = 0; i < currencies.length; i++) {
        final group = 'debits$i';
        final rows = pages.rows(group, (e) => e);
        writer.add(group, rows.length, (j) => rows[j]);
      }
      final stale = writer.finish({
        ...pages.metadata,
        'dayStarts': [...pages.metadata['dayStarts'] as List, records.length],
      });
      await tester.runAsync(
        () => db.customStatement(
          'UPDATE archive_display_index SET format=3,body=? WHERE card_id=?',
          [ghost ? stale : current.body, id],
        ),
      );
      reads.largeTransfers = 0;
      final c = tester.gallery;
      tester.binding.handleMemoryPressure();
      await _navigate(tester, 'cards');
      await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
      expect(c.liveLedgers[id], hasLength(25));
      expect(
        c.liveLedgers[id]!.where((row) => row['rawHex'] == blank),
        isEmpty,
      );
      if (!ghost) expect(reads.largeTransfers, 0);
      final saved = await tester.runAsync(() => repo.getArchiveRows(id));
      expect(
        saved!.batches.singleWhere((b) => b.id == 'old').payloadJson,
        earlier,
      );
      await _unmount(tester);
    });
  }

  testWidgets('大卡归档后冷开详情与年度足迹均不取回完整档案', (tester) async {
    final folder = Directory.systemTemp.createTempSync('trafarch-index-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final file = File('${folder.path}/cold.sqlite');
    final reads = _WalletDetailReads();
    AppDatabase open() => AppDatabase(
      DatabaseConnection(
        NativeDatabase(file).interceptWith(reads),
        closeStreamsSynchronously: true,
      ),
    );
    const id = 'many-overlapping-captures';
    final base = _journeyCard(id, 22, numberSuffix: 1234);
    final large = base.copyWith(
      batches: [
        for (var day = 8; day <= 22; day++)
          _journeyCard(
            id,
            day,
            numberSuffix: 1234,
          ).batches.single.copyWith(id: 'read-$day', readAt: day),
      ],
      extensions: {'unknownFutureField': 'x' * (2 * 1024 * 1024)},
    );
    final initial = open();
    addTearDown(initial.close);
    await _showGallery(tester, database: initial);
    await tester.runAsync(
      () => CardRepository(initial).importDocuments([large]),
    );
    await _awaitStoredView(tester, initial, id);
    await _unmount(tester);
    await tester.runAsync(initial.close);

    for (final annual in [false, true]) {
      final cold = open();
      addTearDown(cold.close);
      reads.largeTransfers = 0;
      await _showGallery(tester, database: cold);
      final c = tester.gallery;
      tester.binding.handleMemoryPressure();
      expect(debugPreparedWalletDetails(c), 0);
      expect(c.liveLedgers, isEmpty);
      if (annual) {
        await tester.tap(find.byTooltip('年度总结'));
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await tester.waitForAnnualTicket('年度足迹应使用已归档的乘车依据');
        await tester.pumpAndSettle();
        expect(find.text('22'), findsWidgets);
        await tester.tapKeyAndSettle(const ValueKey('annual-all-trips'));
        expect(c.page, GalleryPage.annualList);
        expect(find.text('火车站'), findsWidgets);
        await tester.tapAt(tester.getCenter(find.text('火车站').first));
        await tester.pumpAndSettle();
        expect(c.overlay, GalleryOverlay.trip);
        expect(find.text('行程详情'), findsOneWidget);
        expect(find.textContaining('0x1E 过程记录'), findsWidgets);
        c.back();
        await tester.pumpAndSettle();
        expect(c.page, GalleryPage.annualList);
      } else {
        await _navigate(tester, 'cards');
        await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
        expect(c.liveLedgers[id], hasLength(22));
        expect(find.text('火车站'), findsWidgets);
        expect(find.byTooltip('导出本卡记录'), findsOneWidget);
        await tester.tapAndSettle(find.text('消费统计'));
        expect(find.text('22 次'), findsOneWidget);
        expect(find.textContaining('55.00'), findsWidgets);
      }
      expect(reads.largeTransfers, 0, reason: '打开页面不应搬运原始大文档');
      expect(tester.takeException(), isNull);
      await _unmount(tester);
      await tester.runAsync(cold.close);
    }
  });

  testWidgets('年度分块汇总与原始小卡合并，同日去重且站点和最早日期可下钻', (tester) async {
    final db = testDatabase();
    final repo = CardRepository(db);
    await _showGallery(tester, database: db);
    await tester.runAsync(
      () => repo.importDocuments([
        _journeyCard('stored-1', 22, numberSuffix: 81),
        _journeyCard('stored-2', 18, numberSuffix: 82),
        _journeyCard('single', 1, numberSuffix: 83),
      ]),
    );
    await _awaitStoredView(tester, db, 'stored-1');
    await _awaitStoredView(tester, db, 'stored-2');
    await _awaitStoredView(tester, db, 'single');
    // Simulate a mixed wallet with one legacy, unindexed document.
    await tester.runAsync(
      () => db.customStatement(
        "DELETE FROM archive_display_index WHERE card_id='single'",
      ),
    );
    final input = (await tester.runAsync(() => repo.reportInput()))!;
    expect(input.indexed, hasLength(2));
    expect(input.decodeRows().single.card?.id, 'single');
    final c = tester.gallery;
    tester.binding.handleMemoryPressure();
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForAnnualTicket('已保存的排名与小卡行程应在一次投影内合并');
    await tester.pumpAndSettle();
    expect(find.text('41'), findsWidgets);
    expect(find.text('11 月乘车最多，共 41 趟'), findsOneWidget);
    final station = find.text('火车站').first;
    await tester.ensureVisible(station);
    await tester.tapAt(tester.getCenter(station));
    await tester.pumpAndSettle();
    expect(c.page, GalleryPage.annualList);
    expect(find.text('2026 年 · 41 趟'), findsOneWidget);
    expect(find.text('通勤卡 · 22 组行程'), findsWidgets);
    c.back();
    await tester.pumpAndSettle();
    final first = find.byKey(const ValueKey('annual-milestone'));
    await tester.ensureVisible(first);
    await tester.tapAt(tester.getCenter(first));
    await tester.pumpAndSettle();
    expect(c.page, GalleryPage.annualList);
    expect(find.text('2026 年 · 3 趟'), findsOneWidget);
    for (final count in [22, 18, 1]) {
      expect(find.text('通勤卡 · $count 组行程'), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('千笔字段账本按币种分组，选择月份后仍能按原金额合计', (tester) async {
    const id = 'mixed-field-ledger';
    final db = testDatabase();
    final doc = CardArchiveDocument(
      card: const SavedCard(
        id: id,
        cardFingerprint: 'test:multi-currency',
        cardType: CardTypes.importedJson,
        identificationSource: 'fields',
        officialName: '混合币种账本',
        createdAt: 1,
        updatedAt: 1,
      ),
      batches: const [],
      fieldObservationTimes: const {},
      importedRecords: [
        for (var i = 0; i < 1250; i++)
          {
            'time': '2026-12-03T08:00:00',
            'station': '测试站点$i',
            'record_type': '消费',
            'currency': 'CNY',
            'amount': '-1.50',
          },
        {
          'time': '2026-11-03T08:00:00',
          'record_type': '消费',
          'currency': 'HKD',
          'amount': '-2.00',
        },
      ],
    );
    await tester.runAsync(() => CardRepository(db).importDocuments([doc]));
    await _showGallery(tester, database: db, now: () => DateTime(2026, 12, 15));
    await _awaitStoredView(tester, db, id);
    tester.binding.handleMemoryPressure();
    await _navigate(tester, 'cards');
    await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
    expect(tester.gallery.liveLedgers[id], hasLength(1251));
    await tester.tapAndSettle(find.text('消费统计'));
    expect(find.text('币种或金额单位不同，无法合计'), findsOneWidget);
    await tester.tapAndSettle(find.text('本月'));
    expect(find.textContaining('875.00'), findsWidgets);
    await tester.tapAndSettle(find.byTooltip('上一时段'));
    expect(find.textContaining(r'HK$2.00'), findsWidgets);
    await _unmount(tester);
  });

  testWidgets('大档案的 Suica 余额差与手工编号随索引打开，仍可修改', (tester) async {
    final first = await _showGallery(tester, kind: _CardKind.suica);
    first.native.suicaBlocks = [
      _Reader._suicaBlock.toList()
        ..[10] = 0x84
        ..[14] = 2,
      _Reader._suicaBlock,
    ];
    await _read(tester, '开始读取', saveNew: true);
    final doc = (await tester.runAsync(
      () => first.app.cardRepository.exportDocuments(),
    ))!.single;
    await _unmount(tester);
    final reads = _WalletDetailReads();
    final db = _interceptedArchive(reads);
    final repo = CardRepository(db);
    final id = doc.card.id;
    await tester.runAsync(() async {
      await repo.importDocuments([
        doc.copyWith(
          extensions: {...doc.extensions, 'reserved': 'x' * (300 * 1024)},
        ),
      ]);
      await repo.setSuicaManualNumber(id, 'JE000123456789012');
    });
    await _showGallery(tester, kind: _CardKind.suica, database: db);
    await _awaitStoredView(tester, db, id);
    tester.binding.handleMemoryPressure();
    reads.largeTransfers = 0;
    await _navigate(tester, 'cards');
    await tester.tapKeyAndLoad(ValueKey('wallet-card-$id'));
    final c = tester.gallery;
    expect(c.liveLedgers[id]!.first['amount'], '-JP￥100');
    await tester.tapAndSettle(find.text('卡片信息'));
    expect(find.text('JE000 1234 5678 9012'), findsOneWidget);
    expect(reads.largeTransfers, 0);
    await tester.tapAndSettle(find.text('修改卡面编号'));
    await tester.enterText(find.byType(TextFormField), 'JE000123456789013');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.waitForText('JE000 1234 5678 9013', '修改后应广播新档案，原索引失效');
    await _unmount(tester);
  });

  testWidgets('一张卡的年度摘要损坏，不重新搬运相邻大卡的原档案', (tester) async {
    final reads = _WalletDetailReads();
    final db = _interceptedArchive(reads);
    final repo = CardRepository(db);
    await _showGallery(tester, database: db);
    await tester.runAsync(
      () => repo.importDocuments([
        _journeyCard(
          'intact',
          22,
          numberSuffix: 989,
        ).copyWith(extensions: {'extra': 'x' * 600000}),
        _journeyCard('damaged', 8, numberSuffix: 990),
      ]),
    );
    for (final id in ['intact', 'damaged']) {
      await _awaitStoredView(tester, db, id);
    }
    tester.binding.handleMemoryPressure();
    await tester.runAsync(
      () => db.customStatement(
        "UPDATE archive_display_index SET annual=x'00' WHERE card_id='damaged'",
      ),
    );
    reads.largeTransfers = 0;
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForAnnualTicket('年度摘要恢复后两张卡均应计入');
    await tester.pumpAndSettle();
    expect(find.text('11 月乘车最多，共 30 趟'), findsOneWidget);
    expect(reads.largeTransfers, 0);
    expect(
      (await tester.runAsync(repo.displayIndex.pending))!.single.id,
      'damaged',
    );
    await _unmount(tester);
  });

  for (final annual in [false, true]) {
    testWidgets('损坏的展示索引回退原档案且标记重建 annual=$annual', (tester) async {
      final db = testDatabase();
      const id = 'corrupt-index';
      final repo = CardRepository(db);
      final index = repo.displayIndex;
      await tester.runAsync(() async {
        final card = _journeyCard(id, 6, numberSuffix: 321);
        await repo.importDocuments([card]);
        final key = (await index.pending()).single;
        await index.publish(
          key,
          ArchiveDisplayData(
            identities: {card.card.cardFingerprint},
            header: 'broken',
            body: Uint8List.fromList([1, 2, 3]),
            annual: Uint8List.fromList([4, 5, 6]),
          ),
        );
      });
      await _showGallery(tester, database: db);
      tester.binding.handleMemoryPressure();
      if (annual) {
        await tester.tap(find.byTooltip('年度总结'));
        await tester.waitForAnnualTicket('派生摘要损坏不应使原行程消失');
        await tester.pumpAndSettle();
        expect(find.text('6'), findsWidgets);
      } else {
        await _navigate(tester, 'cards');
        await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
        expect(tester.gallery.liveLedgers[id], hasLength(6));
      }
      expect(await tester.runAsync(index.pending), hasLength(1));
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });
  }

  testWidgets('卡包重开只复用核验过的流水，离开详情立即撤下，改名和透支设置重新投影', (tester) async {
    _size(tester);
    final app = AppDependencies(
      database: testDatabase(),
      bundle: MissingTestAssets(),
      settingsStore: MemorySettingsStore(),
      logger: AppLogger(store: MemoryLogStore()),
    );
    addTearDown(app.dispose);
    final preferences = _memoryPreferences();
    const id = 'reopen-saved-card';
    await tester.runAsync(() async {
      await app.init();
      await app.cardRepository.importDocuments([
        CardArchiveDocument(
          card: const SavedCard(
            id: id,
            cardFingerprint: 'synthetic-reopen',
            cardType: CardTypes.importedJson,
            customName: '重开回放',
            identificationSource: 'fields',
            createdAt: 1,
            updatedAt: 1,
          ),
          batches: const [],
          fieldObservationTimes: const {},
          importedRecords: [
            for (var i = 0; i < 64; i++)
              {
                'time': '2026-10-31T12:00:00',
                'station': '重开站点$i',
                'currency': 'CNY',
                'amount': '-1.50',
              },
          ],
        ),
      ]);
    });
    await tester.pumpWidget(GalleryApp(liveApp: app, preferences: preferences));
    await _settleIo(tester);
    await tester.openLoadedWallet();
    final controller = tester.gallery;
    Future<Object> open() async {
      await tester.tapKeyAndLoad(const ValueKey('wallet-card-$id'));
      expect(controller.selectedCardId, id);
      expect(controller.liveLedgers[id], hasLength(64));
      return controller.liveLedgers[id]!;
    }

    Future<void> leave() async {
      controller.back();
      await _settleIo(tester);
      expect(controller.liveLedgers, isNot(contains(id)));
    }

    final first = await open();
    final oldCard = controller.selectedCard;
    await leave();
    expect(identical(await open(), first), isTrue);
    expect(controller.selectedCard, isNot(same(oldCard)));
    await leave();
    tester.binding.handleMemoryPressure();
    final afterPressure = await open();
    expect(identical(afterPressure, first), isFalse);
    await leave();
    await tester.runAsync(() => app.cardRepository.renameCard(id, '新名称'));
    await _settleIo(tester);
    final renamed = await open();
    expect(identical(renamed, afterPressure), isFalse);
    expect(controller.selectedCard.name, '新名称');
    await leave();
    await tester.runAsync(
      () => app.setIncludeShanghaiOverdraft(!app.includeShanghaiOverdraft),
    );
    await _settleIo(tester);
    expect(identical(await open(), renamed), isFalse);
    await _unmount(tester);
  });

  testWidgets('从卡包打开大量历史记录时在界面线程外准备完整详情', (tester) async {
    _size(tester);
    final port = ReceivePort();
    final projectionIsolate = port.first;
    addTearDown(port.close);
    // Hold the newly opened route's own query as well as the cancelled one.
    final gate = _BlockedArchiveRead(holdAll: true);
    final db = _interceptedArchive(gate);
    final repository = _ObservedDetailRepository(db, port.sendPort);
    final app = _ObservedDetailApp(repository);
    addTearDown(app.dispose);
    final preferences = _memoryPreferences();
    const id = 'large-field-ledger';
    await tester.runAsync(() async {
      await app.init();
      await repository.importDocuments([
        CardArchiveDocument(
          card: const SavedCard(
            id: id,
            cardFingerprint: 'synthetic-field-ledger',
            cardType: CardTypes.importedJson,
            customName: '大档案回放',
            identificationSource: 'fields',
            createdAt: 1,
            updatedAt: 1,
          ),
          batches: const [],
          fieldObservationTimes: const {},
          importedRecords: [
            for (var i = 0; i < 1000; i++)
              {
                'time': '2026-10-31T12:00:00',
                'station': '站点$i',
                'currency': 'CNY',
                'amount': '-1.50',
              },
          ],
        ),
      ]);
      // Exercise the checked fallback independently of the indexed reader.
      // A derived projection may be absent even when the document is valid.
      final index = repository.displayIndex;
      await index.publish((await index.pending()).single, null);
    });
    await tester.pumpWidget(GalleryApp(liveApp: app, preferences: preferences));
    await _settleIo(tester);
    await tester.openLoadedWallet();
    gate.armed = true;
    try {
      await tester.tap(find.text('大档案回放'));
      // Measure from the first frame. Waiting for the real SQLite worker
      // also advances the frame clock and can outlast the feedback delay.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      _expectKey(const ValueKey('detail-card-face-$id'));
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('暂无交易记录'), findsNothing);
      expect(find.byTooltip('导出本卡记录'), findsNothing);
      await tester.pump(const Duration(milliseconds: 110));
      expect(
        find.byType(LinearProgressIndicator),
        findsNothing,
        reason: '展开动画期间卡面保持稳定',
      );
      await tester.pump(const Duration(milliseconds: 340));
      _expectKey(const ValueKey('detail-card-face-$id'));
      expect(find.byTooltip('返回'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      _expectLabels(['暂无交易记录', '消费统计'], findsNothing);
      expect(find.byTooltip('导出本卡记录'), findsNothing);
      expect(find.byTooltip('大档案回放 管理'), findsNothing);
      await tester.waitUntil(() => gate.entered.isCompleted, '详情请求已到达数据库');
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pump();
      expect(find.text('正在加载卡片档案'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      await tester.pump();
      // Back must not wait for SQLite. Reopening the same id while that
      // request is still blocked must keep the new view in its loading state.
      await tester.tapAndSettle(find.byTooltip('返回'));
      final controller = tester.gallery;
      expect(controller.page, GalleryPage.cards);
      expect(controller.liveLedgers, isNot(contains(id)));
      await tester.tap(find.byKey(const ValueKey('wallet-card-$id')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byTooltip('导出本卡记录'), findsNothing);
      expect(controller.liveLedgers, isNot(contains(id)));
      gate.release.complete();
      await tester.waitUntil(() => repository.delivered, '已核验的原档案交给后台整理');
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('消费统计'), findsOneWidget);
      await tester.tap(find.text('消费统计'));
    } finally {
      if (!gate.release.isCompleted) gate.release.complete();
      await _settleIo(tester);
    }
    expect(find.byTooltip('导出本卡记录'), findsOneWidget);
    expect(find.text('消费统计'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    final controller = tester.gallery;
    expect(controller.ledger(controller.selectedCard), hasLength(1000));
    expect(controller.detailTab, 1);
    expect(await projectionIsolate, isNot(Isolate.current.controlPort));
    await _unmount(tester);
  });

  testWidgets('归档详情等候指定卡片，缺失时保留返回操作', (tester) async {
    await _showGallery(tester);
    await _read(tester, '开始读取');
    await _settleIo(tester);
    final controller = tester.gallery;
    final current = controller.current.id;
    controller.openCardId('missing-card');
    await tester.pump();
    _expectKey(ValueKey('detail-face-$current'), findsNothing);
    expect(find.byTooltip('导出本卡记录'), findsNothing);
    await _settleIo(tester);
    expect(controller.selectedCardId, 'missing-card');
    expect(find.text('未找到这张卡片'), findsOneWidget);
    expect(find.byTooltip('导出本卡记录'), findsNothing);
    await tester.tapAndSettle(find.byTooltip('返回'));
    expect(controller.page, GalleryPage.home);
    await _unmount(tester);
  });

  testWidgets('卡包查询失败时详情和卡包均不展示上一次读取的档案', (tester) async {
    final fixture = await _showGallery(tester);
    await _read(tester, '开始读取', saveNew: true);
    await _settleIo(tester);
    final controller = tester.gallery;
    expect(controller.current.saved, isTrue);
    // Only this in-memory connection sees the incomplete archive view.
    await tester.runAsync(
      () => fixture.repository.db.customStatement(
        'CREATE TEMP VIEW saved_cards AS SELECT id FROM main.saved_cards',
      ),
    );
    controller.openCardId('other-card');
    await _settleIo(tester);
    expect(find.text('卡片档案加载失败'), findsOneWidget);
    expect(find.byTooltip('导出本卡记录'), findsNothing);
    await tester.tapAndSettle(find.byTooltip('返回'));
    controller.navigate(GalleryPage.cards);
    await _settleIo(tester);
    expect(find.text('卡包加载失败'), findsOneWidget);
    expect(find.text('还没有保存的卡片'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('旧卡自动更新与查询交错时，第一张成功卡片已是保存后的身份', (tester) async {
    _size(tester);
    final repo = _HeldSavedRead(testDatabase());
    final app = _ObservedDetailApp(repo, channel: _Reader(_CardKind.tu));
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    await tester.runAsync(() async {
      await app.scanOnceForGallery();
      await app.acceptPendingSave(app.pendingCardSave!.pendingSaveId);
    });
    app.scan.onStarted!();
    final preferences = _memoryPreferences();
    await tester.showLiveApp(app, preferences);
    final controller = tester.gallery;
    final results = <String>{};
    void observe() {
      if (controller.readState == GalleryReadState.success) {
        results.add(controller.current.id);
      }
    }

    controller.addListener(observe);
    await tester.tap(find.widgetWithText(TextButton, '开始读取'));
    await tester.waitUntil(
      () => repo.inserted.isCompleted && !app.scanning,
      'NFC 已关闭且自动写入完成',
    );
    await tester.pump(const Duration(milliseconds: 180));
    expect(results, isEmpty);
    expect(controller.readState, GalleryReadState.reading);
    repo.release.complete();
    await _settleIo(tester);
    final saved = (await tester.savedCards(repo))!.single;
    expect(results, {saved.id});
    expect(find.text('已自动保存'), findsOneWidget);
    expect(find.text('未保存'), findsNothing);
    controller.removeListener(observe);
    await _unmount(tester);
  });

  testWidgets('普通卡读卡成功首帧已解码品牌标识', (tester) async {
    await _showGallery(tester, kind: _CardKind.cu);
    final controller = tester.gallery;
    const logo = AssetImage('assets/gallery/city-union-logo.png');
    final key = (await tester.runAsync(
      () => logo.obtainKey(ImageConfiguration.empty),
    ))!;
    imageCache.evict(key);
    bool? ready;
    void observe() {
      if (controller.readState == GalleryReadState.success) {
        ready ??= imageCache.statusForKey(key).keepAlive;
      }
    }

    controller.addListener(observe);
    await tester.tap(find.widgetWithText(TextButton, '开始读取'));
    await tester.waitUntil(() => ready != null, '普通卡读卡成功');
    await tester.pump();
    expect(ready, isTrue);
    final mark = find.byKey(ValueKey('face-cu-${controller.current.id}'));
    final pixels = find.descendant(of: mark, matching: find.byType(RawImage));
    expect(tester.widget<RawImage>(pixels).image, isNotNull);
    controller.removeListener(observe);
    await _unmount(tester);
  });

  testWidgets('冷启动重读旧卡在整理阶段等到卡面可绘制，临时卡号不提前发布成功', (tester) async {
    final boundary = await prepareCapture(tester);
    final db = testDatabase();
    final seed = await _showGallery(tester, database: db);
    await _read(tester, '开始读取', saveNew: true);
    final saved = (await tester.savedCards(seed.app.cardRepository))!.single;
    await _unmount(tester);

    final face = customFace();
    final image = MemoryImage(face.image!);
    final gate = Completer<void>();
    final store = _MemoryFaceStore()
      ..values[saved.id] = face
      ..readGate = gate;
    final fixture = await _showGallery(
      tester,
      database: db,
      faceStore: store,
      captureBoundary: boundary,
    );
    final controller = tester.gallery;
    final before = debugFaceAnalysisCounts;
    final successes = <bool>[];
    void observe() {
      if (controller.readState == GalleryReadState.success) {
        successes.add(
          controller.current.image == face.image &&
              imageCache.statusForKey(image).keepAlive &&
              debugFaceAnalysisCounts.viewports > before.viewports,
        );
      }
    }

    controller.addListener(observe);
    await tester.tap(find.widgetWithText(TextButton, '开始读取'));
    await tester.waitUntil(
      () =>
          fixture.app.hasCompletedRead &&
          !fixture.app.scanning &&
          store.reads.contains(saved.id),
      '逐应用探测完成，等待本机卡面',
    );
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pump(const Duration(milliseconds: 220));
    expect(successes, isEmpty);
    expect(controller.readState, GalleryReadState.reading);
    _expectLabels(['正在整理读卡结果', '已读完卡片，可以移开']);
    expect(find.text('正在等待 NFC 卡片'), findsNothing);
    expect(find.text('把交通卡贴近手机背面'), findsNothing);
    final progress = tester.widget<LinearProgressIndicator>(
      find.byKey(const ValueKey('home-read-progress')),
    );
    expect(progress.semanticsLabel, '正在整理读卡结果');
    expect(find.textContaining('读取完成'), findsNothing);
    if (boundary != null) {
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'cold-read-preparing',
        outputDirectory: captureDir,
      );
    }
    gate.complete();
    await tester.waitUntil(() => successes.isNotEmpty, '准备完成后呈现读卡结果');
    await tester.pump();
    expect(successes, everyElement(isTrue));
    expect(controller.current.saved, isTrue);
    expect(controller.current.id, saved.id);
    expect(controller.current.detailCrop, face.detail);
    final result = find.byKey(ValueKey('card-face-${controller.current.id}'));
    expectPaintedImage(tester, result, image);
    final title = find.byKey(ValueKey('face-title-${controller.current.id}'));
    final firstColor = tester.widget<Text>(title).style!.color;
    await tester.pumpAndSettle();
    _expectKey(const ValueKey('home-read-progress'), findsNothing);
    expect(tester.widget<Text>(title).style!.color, firstColor);
    expectPaintedImage(tester, result, image);
    expect(store.reads.where((id) => id == saved.id), hasLength(1));
    if (boundary != null) {
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'cold-read-ready',
        outputDirectory: captureDir,
      );
    }
    controller.removeListener(observe);
    await _unmount(tester);
  });

  testWidgets('首页读卡结果首帧复用已保存卡面且通知不重播入场', (tester) async {
    final captureBoundary = await prepareCapture(tester);
    final fixture = await _showGallery(
      tester,
      captureBoundary: captureBoundary,
    );
    await _read(tester, '开始读取', saveNew: true);
    await _settleIo(tester);
    final controller = tester.gallery;
    final card = controller.current;
    expect(card.saved, isTrue);
    final id = card.id;
    final png = (await tester.runAsync(
      () => rootBundle.load('assets/icon/app_icon.png'),
    ))!;
    final bytes = png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
    const crop = GalleryFaceCrop(scale: 1.5, offsetX: .25, offsetY: -.2);
    controller.update(() {
      final liveCard = controller.current;
      liveCard.image = bytes;
      liveCard.imageSize = const Size(64, 64);
      liveCard.detailCrop = crop;
      liveCard.listCrop = const GalleryFaceCrop();
    });
    await tester.pumpAndSettle();
    final warmBefore = debugFaceAnalysisCounts;
    final titleFinder = find.byKey(ValueKey('face-title-$id'));
    final initialInk = tester.widget<Text>(titleFinder).style?.color;
    await tester.waitUntil(
      () =>
          debugFaceAnalysisCounts != warmBefore &&
          tester.widget<Text>(titleFinder).style?.color != initialInk,
      '已保存的卡面在首页完成解析',
    );
    await tester.pumpAndSettle();
    _expectKey(const ValueKey('face-source-image'));
    final foregroundBefore = tester.widget<Text>(titleFinder).style?.color;
    await tester.runAsync(
      () => fixture.preferences.saveFaceImage(controller.current),
    );
    final analysisBefore = debugFaceAnalysisCounts;

    await tester.tap(find.widgetWithText(TextButton, '再次读取'));
    await tester.pump();
    expect(controller.readState, GalleryReadState.reading);
    final stage = find.byKey(const ValueKey('home-read-stage'));
    var sawSuccess = false;
    double? previousOpacity;
    void expectFace(String faceId, {String? reason}) {
      final current = controller.current;
      expect(current.id, faceId);
      expect(
        current.image,
        same(bytes),
        reason: 'id=${current.id} saved=${current.saved}',
      );
      expect(current.detailCrop.scale, crop.scale);
      expect(current.detailCrop.offsetX, crop.offsetX);
      expect(current.detailCrop.offsetY, crop.offsetY);
      final face = find.byKey(ValueKey('card-face-$faceId'));
      expect(face, findsOneWidget, reason: reason);
      _expectKey(const ValueKey('home-read-prompt'), findsNothing);
      _expectKey(const ValueKey('home-read-progress'), findsNothing);
      final images = tester.widgetList<Image>(
        find.descendant(of: face, matching: find.byType(Image)),
      );
      expect(
        images.any(
          (image) =>
              image.image is MemoryImage &&
              identical((image.image as MemoryImage).bytes, bytes),
        ),
        isTrue,
      );
      final faceWidth = tester.getSize(face).width;
      final positioned = tester.widgetList<Positioned>(
        find.descendant(of: face, matching: find.byType(Positioned)),
      );
      expect(
        positioned.any((item) => item.width != null && item.width! > faceWidth),
        isTrue,
        reason: 'result frame uses the saved crop scale',
      );
      _expectIn(face, find.byKey(const ValueKey('face-source-image')));
      expect(
        tester
            .widget<Text>(find.byKey(ValueKey('face-title-$faceId')))
            .style
            ?.color,
        foregroundBefore,
      );
      final opacity = tester.widget<FadeTransition>(stage).opacity.value;
      if (previousOpacity != null) {
        expect(
          opacity,
          greaterThanOrEqualTo(previousOpacity!),
          reason: 'result entrance must not replay',
        );
      }
      previousOpacity = opacity;
    }

    for (var frame = 0; frame < 250; frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 16));
      if (controller.readState != GalleryReadState.success) continue;
      sawSuccess = true;
      expectFace(controller.current.id, reason: 'first result frame');
      if (captureDir != null) {
        // The success frame starts the fade from zero; advance one frame so
        // the captured artifact shows the first visibly painted result.
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          tester.widget<FadeTransition>(stage).opacity.value,
          greaterThan(0),
        );
        await captureGalleryFrame(
          tester,
          boundary: captureBoundary!,
          name: 'live-read-result-first-visible',
          outputDirectory: captureDir,
        );
      }
      break;
    }
    expect(sawSuccess, isTrue);
    await tester.waitUntil(() => controller.current.id == id, '自动保存结果合并到已保存卡面');
    expectFace(id, reason: 'auto-save result');
    await tester.pumpAndSettle();
    expect(debugFaceAnalysisCounts, analysisBefore);
    expect(tester.widget<FadeTransition>(stage).opacity.value, 1);
    if (captureDir != null) {
      await captureGalleryFrame(
        tester,
        boundary: captureBoundary!,
        name: 'live-read-result-stable',
        outputDirectory: captureDir,
      );
    }
    final stableFace = tester.element(find.byKey(ValueKey('card-face-$id')));
    final stableTitle = tester
        .widget<Text>(find.byKey(ValueKey('face-title-$id')))
        .style
        ?.color;
    await tester.runAsync(() async {
      await fixture.app.setHapticEnabled(!fixture.app.hapticEnabled);
    });
    await tester.pump();
    expect(tester.widget<FadeTransition>(stage).opacity.value, 1);
    expect(
      tester.element(find.byKey(ValueKey('card-face-$id'))),
      same(stableFace),
    );
    expect(
      tester.widget<Text>(find.byKey(ValueKey('face-title-$id'))).style?.color,
      stableTitle,
    );
    expect(debugFaceAnalysisCounts, analysisBefore);
    _expectKey(const ValueKey('home-read-prompt'), findsNothing);
    _expectKey(const ValueKey('home-read-progress'), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('删除已保存卡片后再次读卡不沿用已删除卡面', (tester) async {
    final fixture = await _showGallery(tester);
    await _read(tester, '开始读取', saveNew: true);
    await _settleIo(tester);
    final controller = tester.gallery;
    final savedId = controller.current.id;
    final png = (await tester.runAsync(
      () => rootBundle.load('assets/icon/app_icon.png'),
    ))!;
    final bytes = png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
    controller.update(() {
      final card = controller.current;
      card.image = bytes;
      card.imageSize = const Size(64, 64);
      card.face = 'amber';
      card.detailCrop = const GalleryFaceCrop(scale: 1.5);
      card.listCrop = const GalleryFaceCrop();
    });
    await tester.runAsync(
      () => fixture.preferences.saveFaceImage(controller.current),
    );
    await tester.runAsync(() async {
      await fixture.repository.deleteCard(savedId);
      await fixture.preferences.clearFaceImage(savedId);
    });
    await _settleIo(tester);
    expect(controller.current.id, isNot(savedId));
    fixture.native.readAt = _readAt.add(const Duration(minutes: 1));
    await _read(tester, '再次读取');
    await _settleIo(tester);
    expect(controller.current.image, isNull);
    expect(controller.current.face, 'blue');
    await _unmount(tester);
  });

  testWidgets('保存卡面读取挂起不会永久挡住自动保存结果', (tester) async {
    final blocked = Completer<void>();
    final fixture = await _showGallery(
      tester,
      faceStore: _MemoryFaceStore()..readGate = blocked,
    );
    await _read(tester, '开始读取', saveNew: true);
    await _settleIo(tester);
    final controller = tester.gallery;
    expect(controller.readState, GalleryReadState.success);
    final saved = (await tester.savedCards(fixture.repository))!.single;
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(controller.current.id, saved.id);
    expect(controller.current.saved, isTrue);
    blocked.complete();
    await _settleIo(tester);
    expect(controller.readState, GalleryReadState.success);
    await _unmount(tester);
  });
}

/// The live shell is created inside [GalleryApp]; its adapter exposes the
/// controller and the notifier the settings page listens to.
({Listenable notifier, GalleryController controller}) _liveAdapter(
  WidgetTester tester,
) {
  final notifier = tester
      .widgetList<InheritedNotifier>(
        find.byWidgetPredicate((widget) => widget is InheritedNotifier),
      )
      .map((widget) => widget.notifier)
      .firstWhere((candidate) => '$candidate'.contains('GalleryLiveRead'))!;
  return (
    notifier: notifier,
    controller: (notifier as dynamic).navigation as GalleryController,
  );
}

class _FailThemeWrite extends MemorySettingsStore {
  bool fail = true;
  @override
  Future<void> write(String key, String value) async {
    if (key == SettingsKeys.themeMode && fail) throw StateError('disk full');
    await super.write(key, value);
  }
}

class _UnreadablePolicyStore extends MemorySettingsStore {
  _UnreadablePolicyStore()
    : super({SettingsKeys.archiveConflictPolicy: 'skip'});

  @override
  Future<String?> read(String key) async {
    if (key == SettingsKeys.archiveConflictPolicy) {
      throw StateError('settings unavailable');
    }
    return super.read(key);
  }
}

class _PendingSettingsStore implements SettingsStore {
  _PendingSettingsStore(this.values);

  final Map<String, String> values;
  final List<(String, String, Completer<void>)> _pending = [];

  int get pendingWrites => _pending.length;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) {
    final completer = Completer<void>();
    _pending.add((key, value, completer));
    return completer.future;
  }

  void releaseAll() {
    final writes = List.of(_pending);
    _pending.clear();
    for (final (key, value, completer) in writes) {
      values[key] = value;
      completer.complete();
    }
  }
}

extension _GalleryActions on WidgetTester {
  GalleryController get gallery => _liveAdapter(this).controller;

  Future<void> waitForAnnualTicket(String reason) => waitUntil(
    () => find.byKey(const ValueKey('annual-ticket')).evaluate().isNotEmpty,
    reason,
  );

  Future<void> waitForSuccess(GalleryController controller, String reason) =>
      waitUntil(() => controller.readState == GalleryReadState.success, reason);

  Future<void> waitForPrepared(
    GalleryController controller,
    int count,
    String reason,
  ) => waitUntil(() => debugPreparedWalletDetails(controller) == count, reason);

  // Archive and NFC operations also need the real event loop to advance.
  Future<void> tapAndLoad(Finder target) async {
    await tap(target);
    await _settleIo(this);
  }

  Future<void> tapKeyAndSettle(Key key) => tapAndSettle(find.byKey(key));

  Future<void> tapKeyAndLoad(Key key) => tapAndLoad(find.byKey(key));

  Future<void> reveal(Finder target) async {
    await ensureVisible(target);
    await pumpAndSettle();
  }

  Future<void> showLiveApp(
    AppDependencies app,
    GalleryPreferences preferences,
  ) => mountAndSettle(GalleryApp(liveApp: app, preferences: preferences));

  Future<List<SavedCard>?> savedCards(CardRepository repo) =>
      runAsync(repo.getAllCards);

  Future<void> toggleAutoSave(AppDependencies app) async {
    await app.setAutoSaveEnabled(!app.autoSaveEnabled);
    await _settleIo(this);
  }

  // Wait for the wallet rows as well as the page transition.
  Future<void> openLoadedWallet() async {
    await _navigate(this, 'cards');
    await _settleIo(this);
  }

  Future<void> swipeWalletRow(Rect row) async {
    await dragFrom(Offset(row.center.dx, row.top + 24), const Offset(-280, 0));
    await pumpAndSettle();
  }

  Future<void> readAndOpenSpending(_Fixture fixture) async {
    await _read(this, '开始读取', saveNew: true);
    final card = (await savedCards(fixture.repository))!.single;
    await _navigate(this, 'cards');
    await tapAndLoad(find.text(card.displayName));
    await tapAndSettle(find.text('消费统计'));
  }

  Future<void> openDeleteConfirmation() async {
    await _navigate(this, 'cards');
    final controller = gallery;
    controller.showOverlay(
      GalleryOverlay.delete,
      card: controller.savedCards.single,
    );
    await pumpAndSettle();
  }

  Future<void> openTransitData() async {
    await _navigate(this, 'expert');
    await tapAndSettle(find.text('交通数据解析'));
  }
}

void _expectIn(
  Finder scope,
  Finder target, [
  Matcher matcher = findsOneWidget,
]) {
  expect(find.descendant(of: scope, matching: target), matcher);
}

void _expectKey(Key key, [Matcher matcher = findsOneWidget]) {
  expect(find.byKey(key), matcher);
}

void _expectLabels(List<String> labels, [Matcher matcher = findsOneWidget]) {
  for (final label in labels) {
    expect(find.text(label), matcher);
  }
}

StreamController<NfcAdapterState> _adapterStates() {
  final states = StreamController<NfcAdapterState>.broadcast(sync: true);
  addTearDown(states.close);
  return states;
}

GalleryPreferences _memoryPreferences() {
  final preferences = GalleryPreferences(faceStore: _MemoryFaceStore());
  addTearDown(preferences.dispose);
  return preferences;
}

AppDatabase _interceptedArchive(QueryInterceptor gate) {
  final db = AppDatabase(
    DatabaseConnection(
      NativeDatabase.memory().interceptWith(gate),
      closeStreamsSynchronously: true,
    ),
  );
  addTearDown(db.close);
  return db;
}

Future<void> _saveEarlier(
  WidgetTester tester,
  AppDependencies app,
  PendingCardSave item,
) => tester.runAsync(
  () => app.cardRepository.saveIdentity(
    fingerprint: item.fingerprint,
    identity: item.identity,
    balanceFen: 123,
    readAt: item.readAt!.subtract(const Duration(days: 1)),
  ),
);

CardArchiveDocument _withPayload(CardArchiveDocument card, String payload) =>
    card.copyWith(
      card: card.card.copyWith(sessionDataJson: Value(payload)),
      batches: [card.batches.single.copyWith(payloadJson: payload)],
    );

Future<void> _dismissFeedback(WidgetTester tester) async {
  final dismiss = find.byKey(const ValueKey('gallery-feedback-dismiss'));
  if (dismiss.evaluate().isEmpty) return;
  await tester.tapAndSettle(dismiss);
}

Future<void> _openSettingsControl(WidgetTester tester, Finder control) async {
  await _dismissFeedback(tester);
  await tester.tapAndSettle(find.byTooltip('设置'));
  await tester.scrollGalleryTo(control, 250);
  await tester.reveal(control);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

Future<void> _read(
  WidgetTester tester,
  String label, {
  bool saveNew = false,
}) async {
  final controller = tester.gallery;
  await tester.tap(find.widgetWithText(TextButton, label));
  await tester.waitUntil(
    () => controller.readState != GalleryReadState.reading,
    '读取与行程整理应完成',
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  if (saveNew && find.text('保存到卡包').evaluate().isNotEmpty) {
    await tester.tap(find.text('保存到卡包'));
    await tester.waitUntil(() => controller.current.saved, '保存新卡并接收档案');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final dismiss = find.byKey(const ValueKey('gallery-feedback-dismiss'));
    if (dismiss.evaluate().isNotEmpty) {
      await tester.tap(dismiss);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
    }
  }
}

Future<void> _navigate(WidgetTester tester, String page) =>
    tester.tapKeyAndLoad(ValueKey('nav-$page'));

Future<void> _settleIo(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.waitUntil(
    () =>
        find
            .byWidgetPredicate(
              (widget) =>
                  widget.key == const ValueKey('pending-wallet-detail') ||
                  widget.key == const ValueKey('pending-wallet-index') ||
                  widget is ProgressIndicator &&
                      (widget.semanticsLabel == '正在加载卡片档案' ||
                          widget.semanticsLabel == '正在加载卡包'),
            )
            .evaluate()
            .isEmpty &&
        tester.gallery.readState != GalleryReadState.reading,
    '卡包、详情与读取结果应加载完成',
  );
  await tester.pumpAndSettle();
}

void _size(WidgetTester tester) {
  tester.view.physicalSize = const Size(412, 892);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

RecoveryCapture _recoverableCapture(PendingCardSave item) => RecoveryCapture(
  readAt: item.readAt!,
  summary: {'cardName': item.displayName},
  frames: const [],
  pending: item,
  snapshotJson: item.sessionDataJson,
  canSave: true,
);

Future<(AppDependencies, _BlockedCardInsert)> _openRecoveredCardNameForm(
  WidgetTester tester,
) async {
  _size(tester);
  final gate = _BlockedCardInsert();
  final db = _interceptedArchive(gate);
  final fixture = _Fixture(database: db);
  final app = fixture.app;
  addTearDown(app.dispose);
  await tester.runAsync(app.init);
  final preferences = _memoryPreferences();
  await tester.showLiveApp(app, preferences);
  await _read(tester, '开始读取');
  final item = app.pendingCardSave!;
  app.archive.clearSession();
  app.recoveredCapture = _recoverableCapture(item);
  await app.setArchiveConflictPolicy(ArchiveConflictPolicy.overwrite);
  await _settleIo(tester);
  await tester.tapAndLoad(find.text('保存卡片'));
  return (app, gate);
}

Future<_Fixture> _recoverOverExisting(WidgetTester tester) async {
  final fixture = await _showGallery(tester);
  final app = fixture.app;
  await _read(tester, '开始读取');
  final item = app.pendingCardSave!;
  await _saveEarlier(tester, app, item);
  app.archive.clearSession();
  app.recoveredCapture = _recoverableCapture(item);
  await app.setArchiveConflictPolicy(ArchiveConflictPolicy.ask);
  await _settleIo(tester);
  return fixture;
}

Future<_Fixture> _showGallery(
  WidgetTester tester, {
  _CardKind kind = _CardKind.tu,
  DateTime Function() now = DateTime.now,
  _Reader? reader,
  bool shenzhen = false,
  bool tuWallet = true,
  SettingsStore? settingsStore,
  AppDatabase? database,
  Stream<NfcAdapterState>? nfcAdapterStates,
  Future<bool?> Function()? felicaReaderSupport,
  GalleryRailLineCatalog? railLineCatalog,
  GlobalKey? captureBoundary,
  GalleryFaceStore? faceStore,
  MemoryPlatform? memoryPlatform,
}) async {
  _size(tester);
  final fixture = _Fixture(
    kind: kind,
    memoryPlatform: memoryPlatform,
    reader: reader,
    shenzhen: shenzhen,
    tuWallet: tuWallet,
    settingsStore: settingsStore,
    database: database,
    nfcAdapterStates: nfcAdapterStates,
    felicaReaderSupport: felicaReaderSupport,
  );
  addTearDown(fixture.app.dispose);
  await tester.runAsync(fixture.app.init);
  final preferences = GalleryPreferences(
    faceStore: faceStore ?? _MemoryFaceStore(),
  );
  addTearDown(preferences.dispose);
  fixture.preferences = preferences;
  final gallery = GalleryApp(
    liveApp: fixture.app,
    now: now,
    preferences: preferences,
    railLineCatalog: railLineCatalog,
  );
  await tester.mountAndSettle(
    captureBoundary == null
        ? gallery
        : RepaintBoundary(key: captureBoundary, child: gallery),
  );
  return fixture;
}

enum _CardKind { tu, cu, suica, octopus }

CardArchiveDocument _tuReaderArchive({
  CardArchiveDocument? target,
  bool otherIssuer = false,
  List<int>? cuPublic,
}) {
  const id = 'tu-reader-test-source';
  final aid = cuPublic == null ? 'A000000632010105' : 'A00000000386980701';
  final public = cuPublic ?? _Reader._tuPublic.toList();
  if (otherIssuer) public[7] = 1;
  final oldTransaction = _Reader._transaction.toList()
    ..[1] = 2
    ..[18] = 4;
  Map<String, dynamic> importedRecord(List<int> bytes, String date) => {
    'tu_reader_originals': jsonEncode([
      {
        'cardId': id,
        'selectedAid': aid,
        'sfi': '0x18',
        'hex': toHex(bytes),
        'data': {'app_id': 1, 'resolved_date': date},
      },
    ]),
  };
  return TuReaderImport(
        [
          TuReaderCard(
            id,
            '行旅录回放卡',
            [
              importedRecord(_Reader._transaction, '20240501'),
              importedRecord(oldTransaction, '20240401'),
            ],
            {
              'card': {'card_id': id},
              'apps': [
                {'app_id': 1, 'selected_aid': aid},
              ],
              'raw': [
                {'app_id': 1, 'sfi': '0x15', 'rec_no': 0, 'hex': toHex(public)},
              ],
            },
          ),
        ],
        [?target],
      )
      .plan(null, targets: {if (target != null) id: target.card.id})
      .documents
      .single;
}

final _readAt = DateTime(2026, 11, 21, 10, 42);
const _idmBytes = [1, 2, 3, 4, 5, 6, 7, 8];
const _idm = '0102030405060708';

class _Fixture {
  _Fixture({
    _CardKind kind = _CardKind.tu,
    _Reader? reader,
    bool shenzhen = false,
    bool tuWallet = true,
    AppDatabase? database,
    MemoryPlatform? memoryPlatform,
    UpdateService? updateService,
    SettingsStore? settingsStore,
    Stream<NfcAdapterState>? nfcAdapterStates,
    Future<bool?> Function()? felicaReaderSupport,
  }) : native =
           reader ??
           (shenzhen ? _ShenzhenReader(withTu: tuWallet) : _Reader(kind)) {
    app = AppDependencies(
      database: database ?? testDatabase(),
      memoryPlatform: memoryPlatform,
      bundle: MissingTestAssets(),
      channel: native,
      nfcAdapterStates: nfcAdapterStates,
      felicaReaderSupport: felicaReaderSupport,
      felicaChannel: native,
      logger: AppLogger(store: MemoryLogStore()),
      updateService: updateService,
      archiveDocumentStore: documents,
      settingsStore: settingsStore ?? MemorySettingsStore(),
    );
  }

  final _Reader native;
  final documents = _ArchiveFiles();
  late final AppDependencies app;
  CardRepository get repository => app.cardRepository;
  late GalleryPreferences preferences;
}

class _OctopusTunionReader extends _Reader {
  _OctopusTunionReader() : super(_CardKind.octopus);

  @override
  NfcScanResult get tag => NfcScanResult(
    uid: super.tag.uid,
    technologies: const ['NfcF', 'IsoDep'],
    isoDepConnected: true,
    felicaConnected: true,
    nfcFSystemCode: '8008',
    timestamp: readAt,
  );

  @override
  Future<List<int>> transceive(List<int> frame) async {
    if (frame[0] == frame.length) return _felica(frame);
    final response = _apdu(frame);
    if (frame[1] == 0xB0 && frame[2] == 0x95 && response.length > 20) {
      return [...response]
        ..setRange(10, 20, [0, 0x31, 0x04, 0x85, 0, 0, 0, 0, 0, 1]);
    }
    return response;
  }
}

class _Reader implements NfcChannel, FelicaChannel {
  _Reader(this.kind, {this.replayApdu});
  final _CardKind kind;
  final Future<List<int>> Function(List<int>)? replayApdu;
  bool get isIsoDep => kind == _CardKind.tu || kind == _CardKind.cu;
  bool noTag = false;
  bool closeFails = false;
  bool _selected = false;
  int discoveries = 0;
  int closes = 0;
  Completer<NfcScanResult?>? response;
  Completer<void>? close;
  Completer<void>? closeReached;
  DateTime readAt = _readAt;
  int balanceFen = 10000;
  List<List<int>> transactions = [_transaction];
  List<List<int>> suicaBlocks = [_suicaBlock];
  List<int> tuPublic = _tuPublic;
  List<int> cuPublic = _cuPublic;
  List<int>? cuRecharge;
  String? historicalBytes;

  NfcScanResult get tag => NfcScanResult(
    uid: kind == _CardKind.octopus ? '0101030405060708' : _idm,
    technologies: [isIsoDep ? 'IsoDep' : 'NfcF'],
    isoDepConnected: isIsoDep,
    felicaConnected: !isIsoDep,
    nfcFSystemCode: isIsoDep
        ? null
        : kind == _CardKind.suica
        ? '0003'
        : '8008',
    historicalBytes: historicalBytes,
    timestamp: readAt,
  );

  @override
  Future<NfcScanResult?> scanOnce() async {
    discoveries++;
    return response == null ? (noTag ? null : tag) : await response!.future;
  }

  @override
  Future<void> stopScan() async {
    closes++;
    if (closeReached case final reached? when !reached.isCompleted) {
      reached.complete();
    }
    await close?.future;
    if (closeFails) throw StateError('close failed');
  }

  @override
  Future<List<int>> transceive(List<int> frame) async {
    final replay = replayApdu;
    if (isIsoDep && replay != null) return replay(frame);
    return isIsoDep ? _apdu(frame) : _felica(frame);
  }

  List<int> _apdu(List<int> frame) {
    final cu = kind == _CardKind.cu;
    const rejected = [0x6A, 0x82];
    const missing = [0x6A, 0x83];
    if (frame[1] == 0xA4) {
      final aid = frame.skip(5).take(frame[4]).toList();
      _selected = listEquals(
        aid,
        cu
            ? [0xA0, 0, 0, 0, 3, 0x86, 0x98, 7, 1]
            : [0xA0, 0, 0, 6, 0x32, 1, 1, 5],
      );
      return _selected || frame[2] == 0 ? _ok(const []) : rejected;
    }
    if (!_selected) return rejected;
    if (frame[1] == 0x5C) {
      return _ok([0, 0, balanceFen >> 8, balanceFen & 0xFF]);
    }
    if (frame[1] == 0xB0) {
      return switch (frame[2] & 0x1F) {
        0x15 => _ok(cu ? cuPublic : tuPublic),
        0x16 when !cu => _ok(List.filled(55, 0)),
        0x17 when !cu => _ok(List.filled(60, 0)),
        _ => rejected,
      };
    }
    if (frame[1] == 0xB2) {
      if (cu && frame[3] == 0x84 && frame[2] == 1 && cuRecharge != null) {
        return _ok(cuRecharge!);
      }
      if (frame[3] == 0xC4 &&
          frame[2] >= 1 &&
          frame[2] <= transactions.length) {
        return _ok(transactions[frame[2] - 1]);
      }
      return missing;
    }
    return rejected;
  }

  List<int> _felica(List<int> frame) {
    if (kind == _CardKind.octopus) {
      const idm = [1, 1, 3, 4, 5, 6, 7, 8];
      return switch (frame[1]) {
        0 => _packet([1, ...idm, 4, 0x3b, ...List.filled(6, 0), 0x80, 8]),
        0x0c => _packet([0x0d, ...idm, 1, 0x80, 8]),
        6 => _packet([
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
        ]),
        _ => throw StateError('Unexpected Octopus command'),
      };
    }
    final system = kind == _CardKind.suica ? [0, 3] : [0x80, 8];
    return switch (frame[1]) {
      0 => _packet([1, ..._idmBytes, ...List.filled(8, 0), ...system]),
      0x0C => _packet([0x0D, ..._idmBytes, 1, ...system]),
      0x02 => _packet([0x03, ..._idmBytes, 1, 0, 0]),
      0x06 => _suicaBlocks(frame),
      _ => throw StateError('Unexpected command'),
    };
  }

  List<int> _suicaBlocks(List<int> frame) {
    final countOffset = 11 + frame[10] * 2;
    final count = frame[countOffset];
    final blocks = [
      for (var index = 0; index < count; index++)
        frame[countOffset + 2 + index * 2],
    ];
    return _packet([
      0x07,
      ..._idmBytes,
      0,
      0,
      count,
      for (final block in blocks)
        ...(block < suicaBlocks.length
            ? suicaBlocks[block]
            : List<int>.filled(16, 0)),
    ]);
  }

  static const _suicaBlock = [
    0x16,
    1,
    0,
    2,
    0x35,
    0x70,
    1,
    2,
    1,
    3,
    0xE8,
    3,
    0,
    0,
    1,
    0,
  ];

  static List<int> _ok(List<int> payload) => [...payload, 0x90, 0];
  static List<int> _packet(List<int> payload) => [
    payload.length + 1,
    ...payload,
  ];

  static const _tuPublic = [
    0,
    0,
    0x30,
    0x50,
    0,
    0,
    0,
    0,
    1,
    1,
    0x03,
    0x10,
    0x50,
    0x60,
    1,
    0x23,
    0x45,
    0x67,
    0x89,
    0,
    0x20,
    0x24,
    1,
    1,
    0x20,
    0x29,
    0x12,
    0x31,
    0,
    0,
  ];
  static const _cuPublic = [
    1,
    0x23,
    0x0A,
    1,
    1,
    0x26,
    0,
    0,
    1,
    2,
    0x0A,
    1,
    0x11,
    0x22,
    0x33,
    0x44,
    0x55,
    0x66,
    0x77,
    0x88,
    0x20,
    0x24,
    1,
    1,
    0x20,
    0x30,
    0x12,
    0x31,
    0,
    0,
  ];
  static const _transaction = [
    0,
    1,
    0,
    0,
    0,
    0,
    0,
    3,
    0xE8,
    6,
    0x12,
    0x34,
    0x56,
    0x78,
    0x90,
    0x12,
    0x20,
    0x24,
    5,
    1,
    8,
    0x30,
    0,
  ];
}

class _ForegroundReader extends _Reader implements ForegroundNfcChannel {
  _ForegroundReader({super.replayApdu}) : super(_CardKind.tu);
  final closeRequests = <String>[];
  final silentWaits = <bool>[];
  Completer<NfcScanResult>? waiting;
  String? current;
  final commands = <List<int>>[];
  Completer<void>? block;
  bool get armed => waiting != null;

  @override
  Future<NfcScanResult> waitForTag(
    String sessionId, {
    bool silentRetry = false,
  }) {
    expectSync(waiting, isNull);
    silentWaits.add(silentRetry);
    current = sessionId;
    waiting = Completer<NfcScanResult>();
    return waiting!.future;
  }

  bool tap({NfcMetadataIssue? issue}) {
    final pending = waiting;
    if (pending == null) return false;
    waiting = null;
    pending.complete(
      NfcScanResult(
        sessionId: current,
        uid: tag.uid,
        technologies: tag.technologies,
        isoDepConnected: issue == null,
        metadataIssues: [?issue],
        timestamp: readAt,
      ),
    );
    return true;
  }

  @override
  Future<NfcScanResult?> scanSession(String sessionId) =>
      throw StateError('重复寻卡');

  @override
  Future<List<int>> exchangeSession(String sessionId, List<int> apdu) async {
    expectSync(sessionId, current);
    commands.add(apdu);
    await block?.future;
    return transceive(apdu);
  }

  @override
  Future<void> closeSession(String sessionId) async {
    closeRequests.add(sessionId);
    expectSync(sessionId, current);
    waiting?.completeError(PlatformException(code: 'NFC_STOPPED'));
    waiting = null;
    await stopScan();
  }
}

class _GatedProgressReader extends _Reader {
  _GatedProgressReader(super.kind);

  AppDependencies? app;
  final gate = Completer<void>();
  bool held = false;

  @override
  Future<List<int>> transceive(List<int> frame) async {
    // Hold one exchange right after the reader reported 55 %, so the pending
    // percentage stays on screen long enough to assert it.
    if (!held && app?.scan.progress == 55) {
      held = true;
      await gate.future;
    }
    return super.transceive(frame);
  }
}

enum _TftFragment { empty, credit, zeroPass, debit }

class _TftReader extends _Reader {
  _TftReader({required bool withTu})
    : fragment = null,
      standardWallet = withTu,
      super(_CardKind.tu);
  _TftReader.partial(super.kind, this.fragment) : standardWallet = true;

  final bool standardWallet;
  final _TftFragment? fragment;
  String? _directory;

  @override
  List<int> _apdu(List<int> frame) {
    if (frame[1] == 0xA4) {
      if (listEquals(frame, CardAid.tft)) {
        _directory = 'TFT';
      } else if (_directory == 'TFT' && listEquals(frame, CardAid.select1002)) {
        _directory = '1002';
      } else {
        _directory = null;
      }
      if (_directory != null) return _Reader._ok([]);
    }
    if (_directory == null) {
      return standardWallet ? super._apdu(frame) : [0x6A, 0x82];
    }
    if (fragment != null) {
      return switch ((fragment, _directory, toHex(frame))) {
        (_TftFragment.debit, 'TFT', '00B201C417') => _Reader._ok(
          fromHex('0001000000000001500900010021240120261206090000'),
        ),
        (_TftFragment.debit, 'TFT', '00B202C417') => _Reader._ok(
          fromHex('0002000000000001000911223344556620261201010000'),
        ),
        (_TftFragment.credit, 'TFT', '00B201C417') => _Reader._ok(
          _Reader._transaction.toList()..[9] = 2,
        ),
        (_TftFragment.zeroPass, '1002', '00B09A0030') => _Reader._ok(
          List.filled(48, 0)..setRange(40, 44, [0x20, 0x26, 0, 0]),
        ),
        _ => [0x6A, 0x83],
      };
    }
    return switch ((_directory, toHex(frame))) {
      ('TFT', '00B095001E') => _Reader._ok(
        fromHex('0123610089ABCDEF00009876543210112233445520200101202911300000'),
      ),
      ('TFT', '805C000204') => _Reader._ok([0, 0, 4, 0xD2]),
      ('1002', '00B09A0030') => _Reader._ok(
        List.filled(48, 0)
          ..setRange(40, 44, [0x20, 0x26, 0, 7])
          ..setRange(44, 48, [0x20, 0x26, 0, 15]),
      ),
      _ => [0x6A, 0x83],
    };
  }
}

class _SuzhouHomeReader extends _Reader {
  _SuzhouHomeReader() : super(_CardKind.tu);

  bool suzhou = true;
  bool withCika = false;
  int? cikaCount;
  List<(int, int)> walletLog = [];
  String? _directory;

  @override
  List<int> _apdu(List<int> frame) {
    if (!suzhou) return super._apdu(frame);
    if (frame[1] == 0xA4) {
      final aid = frame.skip(5).toList();
      _directory = switch (aid) {
        [0x3F, 0x00] when withCika => '3F00',
        _ when listEquals(aid, 'SUXIN.DDF01'.codeUnits) => 'SUXIN.DDF01',
        _ when withCika && listEquals(aid, 'SZPK_ZYY'.codeUnits) => 'SZPK_ZYY',
        _ => null,
      };
      return _directory != null ? _Reader._ok([]) : [0x6A, 0x82];
    }
    if (_directory == null) return [0x6A, 0x82];
    if (_directory == '3F00') {
      if (frame[1] != 0xB0 || frame[2] != 0x86) return [0x6A, 0x82];
      return _Reader._ok(List.filled(26, 0)..[6] = 2);
    }
    if (frame[1] == 0xB2 && frame[3] == 0xC4 && walletLog.isNotEmpty) {
      final index = frame[2] - 1;
      if (index < 0 || index >= walletLog.length) return [0x6A, 0x83];
      final (sequence, type) = walletLog[index];
      final body = _Reader._transaction.toList()
        ..[1] = sequence
        ..[9] = type;
      if (_directory == 'SZPK_ZYY' && cikaCount != null) {
        body.setRange(6, 9, [0, 0, cikaCount!]);
      }
      return _Reader._ok(body);
    }
    if (_directory == 'SZPK_ZYY') {
      return frame[1] == 0x5C ? _Reader._ok([0, 0, 0, 5]) : [0x6A, 0x83];
    }
    return switch (frame) {
      [0, 0x20, 0, 0, 3, 0x12, 0x34, 0x56] => _Reader._ok([]),
      [0, 0xB0, 0x95, 0, 0x1E] => _Reader._ok(_Reader._cuPublic),
      [0x80, 0x5C, 0, 1, 4] || [0, 0xB2, 1, 0xC4, 0x17] => [0x69, 0x82],
      _ => [0x6A, 0x83],
    };
  }
}

// Synthetic responses reproduce the Shanghai capture's overlapping file
// windows without retaining its card, terminal or transaction details.
class _ShanghaiWalletReader extends _Reader {
  _ShanghaiWalletReader() : super(_CardKind.tu);

  String? application;
  static List<int> _record(int sequence, int type, int fen, int day) =>
      _Reader._transaction.toList()
        ..[1] = sequence
        ..[7] = fen >> 8
        ..[8] = fen & 0xff
        ..[9] = type
        ..[19] = day;
  final _credits = [
    _record(6, 0x02, 2000, 4),
    _record(5, 0x02, 5000, 3),
    _record(4, 0x02, 2000, 2),
    _record(3, 0x02, 1000, 1),
  ];

  @override
  List<int> _apdu(List<int> frame) {
    const rejected = [0x6A, 0x82];
    if (frame[1] == 0xA4) {
      final aid = frame.skip(5).take(frame[4]).toList();
      if (listEquals(aid, [0x3F, 0x00])) {
        application = null;
        return _Reader._ok([]);
      }
      application = listEquals(aid, [0xA0, 0, 0, 6, 0x32, 1, 1, 5])
          ? 'tu'
          : listEquals(aid, [0xA0, 0, 0, 0, 3, 0x86, 0x98, 7, 1])
          ? 'cu'
          : null;
      if (application == null) return rejected;
      // Each application explicitly identifies its own AID in its FCI.
      return _Reader._ok([0x6F, aid.length + 2, 0x84, aid.length, ...aid]);
    }
    if (application == null) return rejected;
    if (frame[1] == 0x5C) return _Reader._ok([0, 0, 0x20, 0x08]);
    if (frame[1] == 0xB0 && frame[2] == 0x95) {
      final public = application == 'cu'
          ? (_Reader._cuPublic.toList()..setRange(2, 4, [0x20, 0]))
          : (_Reader._tuPublic.toList()
              ..setRange(0, 4, [0x02, 0, 0x29, 0])
              ..setRange(10, 20, [3, 0x10, 0x47, 0x70, 0, 0, 0, 0, 0, 1]));
      return _Reader._ok(public);
    }
    if (frame[1] != 0xB2) return rejected;
    final rows = switch (frame[3]) {
      // The same wallet purchase and two recent credits are visible in both
      // applications. The purchase shares the latest credit's clock and POS.
      0xC4 => [_record(7, 0x09, 400, 4), ..._credits.take(2)],
      0x34 when application == 'cu' => _credits,
      _ => const <List<int>>[],
    };
    final index = frame[2] - 1;
    return index >= 0 && index < rows.length
        ? _Reader._ok(rows[index])
        : [0x6A, 0x83];
  }
}

class _ShenzhenReader extends _Reader {
  _ShenzhenReader({required this.withTu}) : super(_CardKind.tu);

  final bool withTu;
  int basicLength = 32;
  int numberByte = 0x67;
  List<(int, int)> walletLog = [(0x17, 0x09), (0x17, 0x02)];
  String? _application;

  @override
  bool get isIsoDep => true;

  @override
  List<int> _apdu(List<int> frame) {
    const rejected = [0x6A, 0x82];
    const missing = [0x6A, 0x83];
    if (frame[1] == 0xA4) {
      final aid = frame.skip(5).take(frame[4]).toList();
      if (listEquals(aid, [0x3F, 0x00])) {
        _application = null;
        return _Reader._ok(const []);
      }
      if (listEquals(aid, [0xA0, 0, 0, 6, 0x32, 1, 1, 5])) {
        if (!withTu) return rejected;
        _application = 'TU';
        return _Reader._ok(const []);
      }
      if (listEquals(aid, [0x50, 0x41, 0x59, 0x2E, 0x53, 0x5A, 0x54])) {
        _application = 'SZT';
        return _Reader._ok(const []);
      }
      return rejected;
    }
    if (_application == 'TU') {
      if (frame[1] == 0x5C) return [0x69, 0x85];
      if (frame[1] == 0xB0 && frame[2] == 0x95) {
        const data =
            '0221584012345678010103104870400000000001'
            '2024010120291231AABB';
        return _Reader._ok(fromHex(data));
      }
    }
    if (_application == 'SZT') {
      if (frame[1] == 0x5C) return _Reader._ok(const [0, 0, 0x30, 0x39]);
      if (frame[1] == 0xB0 && frame[2] == 0x95) {
        if (basicLength == 0) return missing;
        final basic = List<int>.filled(32, 0)
          ..setRange(16, 20, [numberByte, 0x45, 0x23, 0xF1])
          ..setRange(20, 24, [0x20, 0x24, 0x01, 0x02])
          ..setRange(24, 28, [0x20, 0x30, 0x12, 0x31]);
        return _Reader._ok(basic.sublist(0, basicLength));
      }
      if (frame[1] == 0xB2 && frame[3] == 0xC4) {
        if (frame[2] >= 1 && frame[2] <= walletLog.length) {
          final (sequence, kind) = walletLog[frame[2] - 1];
          return _Reader._ok([
            0,
            sequence,
            0,
            0,
            0,
            0,
            0,
            0x01,
            0x2C,
            kind,
            0,
            0x12,
            0x34,
            0x56,
            0x78,
            0x90,
            0x20,
            0x26,
            0x10,
            0x31,
            0x12,
            0x34,
            0x56,
          ]);
        }
        return missing;
      }
    }
    return rejected;
  }
}

class _ArchiveFiles implements ArchiveDocumentStore {
  PickedArchiveDocument? file;
  int opens = 0;

  @override
  Future<PickedArchiveDocument?> openJson() async {
    opens++;
    return file;
  }

  @override
  Future<String?> saveJson(String fileName, String content) async {
    file = PickedArchiveDocument(name: fileName, content: content);
    return fileName;
  }
}
