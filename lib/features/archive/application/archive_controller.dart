import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, Variable;

import '../../../protocols/transit/card_parser.dart';
import '../../../protocols/transit/multiapp/local_application_capture.dart';
import '../../../protocols/octopus/octopus_balance.dart';
import '../../transit_analysis/balance_interpretation.dart';
import '../../transit_analysis/tunion_analysis_models.dart';
import '../../../shared/domain/archive_conflict_policy.dart';
import '../../transit_analysis/process_journey_positions.dart';
import '../../../platform/storage/log_exporter.dart';
import '../../../platform/nfc/nfc_models.dart';
import '../../../protocols/transit/tunion/tunion_models.dart';
import '../../../protocols/transit/tunion/tunion_process_parser.dart';
import 'card_records_export.dart';
import 'cu_archive_projection.dart';
import 'macau_pass_archive_record.dart';
import 'suica_archive_capture.dart';
import 'amusement_ic_archive_capture.dart';
import 'octopus_archive_capture.dart';
import '../domain/card_session_snapshot.dart';
import '../domain/pending_card_save.dart';
import '../data/card_repository.dart';
import '../data/app_database.dart';
import '../domain/archive_balance.dart';
import 'archive_history.dart';
import 'archive_application_display.dart';
import 'card_identification_service.dart';
import '../../../shared/application/owned_notifier.dart';
import '../../scan/domain/captured_frame.dart';
import '../../scan/domain/scan_presentation.dart';

enum ArchiveSaveResult {
  created,
  updated,
  skipped,
  needsConfirmation,
  stale,
  failed;

  bool get succeeded => this == created || this == updated || this == skipped;
}

/// Owns pending-save identity and archive side effects. A dialog can only act
/// on the exact read that was shown, even after the next NFC session starts.
class ArchiveController extends OwnedNotifier {
  ArchiveController(this.repository, this.exporter, this.log);
  final CardRepository repository;
  final LogExporter exporter;
  final void Function(String) log;
  PendingCardSave? pending;
  IdentifiedCard? identified;
  String? fingerprint;
  String? autoSaveNotice;
  CaptureSaveDisposition? saveDisposition;
  int _generation = 0;
  final Map<Future<void>, String> _writes = {};
  bool savingCapture(String id) => _writes.containsValue(id);

  void clearSession() {
    ++_generation;
    pending = null;
    identified = null;
    fingerprint = null;
    autoSaveNotice = null;
    saveDisposition = null;
    notifyListeners();
  }

  void stage(
    ScanPresentation view,
    String attemptId,
    DateTime readAt,
    List<CapturedFrame> frames, {
    List<NfcMetadataIssue> metadataIssues = const [],
    bool prepareSave = true,
  }) {
    if (disposed) return;
    final parsed = view.parsedCard;
    if (parsed == null) {
      try {
        final item =
            captureAmusementIcArchive(
              view,
              attemptId,
              readAt,
              frames,
              metadataIssues,
            ) ??
            captureSuicaArchive(
              view,
              attemptId,
              readAt,
              frames,
              metadataIssues,
            ) ??
            captureOctopusArchive(
              view,
              attemptId,
              readAt,
              frames,
              metadataIssues,
            );
        if (item == null) return;
        if (prepareSave) pending = item;
        fingerprint = item.fingerprint;
        identified = IdentifiedCard(
          fingerprint: item.fingerprint,
          identity: item.identity,
        );
        notifyListeners();
      } catch (e) {
        log('FeliCa 归档准备失败：$e');
      }
      return;
    }
    try {
      final identity = CardIdentificationService(view.knowledge)
          .identify(parsed, analysisIdentity: view.analysis?.identity);
      if (identity == null) return;
      if (!prepareSave) {
        identified = identity;
        fingerprint = identity.fingerprint;
        notifyListeners();
        return;
      }
      final balance = view.balanceInterpretation;
      final separateObservation =
          CardParserIds.isTUnionFamily(parsed.parserId) &&
          balance?.semantics != BalanceSemantics.direct;
      final observedBalanceFen = parsed.primaryBalanceFen;
      // Ordinary cards retain their established currency policy. Unknown TU
      // identities keep the integer but cannot acquire a currency from metadata.
      final currency = separateObservation
          ? balance?.observedCurrency
          : parsed.localCard?.info.isMacauPass == true &&
                parsed.parserId == CardParserIds.localCard
          ? 'MOP'
          : view.cardCurrency.code;
      final packages = <String, dynamic>{
        for (final e in view.knowledge.packageVersions.entries)
          e.key: {
            'contentVersion': e.value,
            'sha256': view.knowledge.packageHashes[e.key],
          },
      };
      final trips = view.analysis?.trips ?? const <TransitTrip>[];
      // Archive protocol observations before the current-page presentation
      // suppresses a same-mode record from a different file.
      final railSources = <TUnionProcessRecord>[];
      final rails = <TransitRecord>[];
      final busSources = <TUnionProcessRecord>[];
      final buses = <BusTransitRecord>[];
      for (final record in parsed.transitProcessRecords) {
        if (record.sfi != 0x1A || record.isBlank) continue;
        final rail = record.railTransit;
        final bus = record.busTransit;
        if (rail != null) {
          rails.add(rail);
          railSources.add(record);
        }
        if (bus != null) {
          buses.add(bus);
          busSources.add(record);
        }
      }
      if (rails.isEmpty) {
        for (final record in parsed.transitProcessRecords) {
          if (record.sfi != 0x1A ||
              record.recordNumber != 0 ||
              record.isBlank) {
            continue;
          }
          final rail = const TUnionProcessParser().parseRailTransit(
            1,
            record.raw,
          );
          if (rail != null) {
            rails.add(rail);
            railSources.add(record);
          }
        }
      }
      final localWallet = parsed.localCard;
      final macauRecords = localWallet != null && localWallet.info.isMacauPass
          ? [
              for (final record in localWallet.records)
                if (record.label == '澳门通交易记录' &&
                    record.recordNumber > 0 &&
                    record.rawBody != null)
                  captureMacauPassRecord(record),
            ]
          : null;
      final macauHistoryObserved =
          macauRecords != null &&
          (macauRecords.isNotEmpty ||
              macauPassRecordsReadWithoutError(localWallet!.extras.slots));
      final transactionsObserved =
          parsed.transactionFileObserved ||
          parsed.transactions.isNotEmpty ||
          (parsed.localCard?.trips.isNotEmpty ?? false) ||
          macauHistoryObserved ||
          (parsed.parserId == CardParserIds.cityUnion &&
              view.cityUnionTransactions.isNotEmpty);
      final processPositions = buildProcessJourneyPositions(
        parsed.transitProcessRecords,
      );
      final context = ArchiveContext(
        systemId: parsed.parserId,
        applicationId: parsed.selectedAidHex,
        currencyCode: currency,
        minorUnitDigits: 2,
        timeZoneOffsetMinutes: macauRecords == null ? null : 480,
        extensions: {
          'captureDeviceOffsetMinutes': readAt.timeZoneOffset.inMinutes,
          'displayCardType': identity.identity.cardType,
          if (separateObservation) 'balanceInterpretation': balance!.toJson(),
        },
        clockBasis: macauRecords == null
            ? 'device-local-card-time-unverified'
            : 'Asia/Macau',
        referencePackages: Map.unmodifiable(packages),
        observedFields: {
          'cardNumber': identity.cardNumber != null,
          'balanceFen': observedBalanceFen != null,
          'transactionCount': transactionsObserved,
        },
      );
      final snapshot = CardSessionSnapshot(
        parseVersion: kTripParseVersion,
        context: context,
        extensions: {
          'captureAttemptId': attemptId,
          if (parsed.expiryDate case final date?) ...{
            'cardExpiryDate': date.toIso8601String().split('T').first,
            'capturedAt': readAt.toUtc().toIso8601String(),
          },
          if (view.applications.isNotEmpty)
            'applicationEvidence': [
              for (final application in view.applications) application.toJson(),
            ],
          if (parsed.localCard?.info.isBmac == true)
            'beijingBmac': {
              'cardNumber': parsed.localCard!.info.cardNumber,
              'balanceFen': parsed.localCard!.info.observedBalance,
              'readError': parsed.localCard!.readError?.toString(),
              'observations': parsed.localCard!.extras.slots,
            },
          if (parsed.localCard?.info.isLNT == true)
            'lingnanTong': {
              'cardNumber': parsed.localCard!.info.cardNumber,
              'issuerCode': parsed.localCard!.info.issuerCode,
              'balanceFen': parsed.localCard!.info.observedBalance,
              'readError': parsed.localCard!.readError?.toString(),
              'observations': parsed.localCard!.extras.slots,
              'records': [
                for (final record in parsed.localCard!.trips)
                  {
                    'profile': 'lingnan',
                    'recordNumber': record.recordNumber,
                    'fileSelector': record.fileSelector,
                    'timestamp': record.timestamp.millisecondsSinceEpoch,
                    'type': record.type,
                    'subtype': record.posType,
                    'statusCode': record.statusCode,
                    'amountDelta': record.balanceDelta,
                    'terminalHex': record.terminalHex,
                    'isMetro': record.isMetro,
                    'yearInferred': true,
                    'secondsKnown': false,
                    'rawBody': record.rawBody == null
                        ? null
                        : List<int>.of(record.rawBody!),
                  },
              ],
            },
          if (macauRecords != null)
            'macauPass': {
              'version': 2,
              'cardNumber': localWallet!.info.cardNumber,
              'balance': localWallet.info.observedBalance,
              'currencyCode': localWallet.info.currencyCode,
              'historyObserved': macauHistoryObserved,
              'records': macauRecords,
            },
          // 通用地方卡（武汉通 / 北京互通卡 / 深圳通本地 / 苏州苏薪·计次 /
          // 天府通，parserId=localCard）：保存解析出的行程流水，历史详情与
          // 恢复现场经同一票据式行程卡展示；澳门通 / BMAC 保留专属扩展。
          if (parsed.parserId == CardParserIds.localCard &&
              localWallet != null &&
              !localWallet.info.isMacauPass)
            'localCardTrips': {
              'cardKindLabel': localWallet.info.cardKindLabel,
              if (localWallet.info.isTFT &&
                  localWallet.info.cardNumber.isNotEmpty)
                'cardNumber': localWallet.info.cardNumber,
              'version': 1,
              'records': [
                for (final record in localWallet.trips)
                  if (localWallet.info.isTFT)
                    captureLocalRecord(record)
                  else
                    {
                      if (localWallet.info.isSZT) 'profile': 'shenzhen',
                      'recordNumber': record.recordNumber,
                      'fileSelector': record.fileSelector,
                      'statusCode': record.statusCode,
                      'posType': record.posType,
                      'timestamp': record.timestamp.millisecondsSinceEpoch,
                      'balanceDelta': record.balanceDelta,
                      'cityCode': record.cityCode,
                      'isMetro': record.isMetro,
                      'isBus': record.isBus,
                      'isFerry': record.isFerry,
                      'isOtherA': record.isOtherA,
                      'isOtherB': record.isOtherB,
                      'terminalHex': record.terminalHex,
                      'label': record.label,
                      // 原始字节：rawBody 缺失时回退 response（武汉通 /
                      // TripRecordReader 行程仅写入 response）。
                      'rawBody': (record.rawBody ?? record.response) == null
                          ? null
                          : List<int>.of(record.rawBody ?? record.response!),
                    },
              ],
            },
          if (parsed.parserId == CardParserIds.shenzhenTunion &&
              parsed.localCard != null)
            'shenzhenTong': {
              'cardNumber': parsed.localCard!.info.cardNumber,
              'balanceFen': parsed.localCard!.info.observedBalance,
              'rawInfo': parsed.localCard!.info.rawInfo,
              'readError': parsed.localCard!.readError?.toString(),
              'observations': parsed.localCard!.extras.slots,
              'records': [
                for (final record in parsed.localCard!.trips)
                  {
                    'profile': 'shenzhen',
                    'recordNumber': record.recordNumber,
                    'fileSelector': record.fileSelector,
                    'statusCode': record.statusCode,
                    'posType': record.posType,
                    'timestamp': record.timestamp.millisecondsSinceEpoch,
                    'balanceDelta': record.balanceDelta,
                    'cityCode': record.cityCode,
                    'isMetro': record.isMetro,
                    'isBus': record.isBus,
                    'terminalHex': record.terminalHex,
                    'label': record.label,
                    'rawBody': (record.rawBody ?? record.response) == null
                        ? null
                        : List<int>.of(record.rawBody ?? record.response!),
                    'hasError': record.hasError,
                  },
              ],
            },
          if (view.cityUnionTransactions.isNotEmpty)
            'cuProjection': captureCuProjection(view.cityUnionTransactions),
        },
        cardCityCode: view.cardCityCode,
        trips: view.analysis?.trips ?? const [],
        rails: rails,
        buses: buses,
        processTrips: view.cycleProcessTrips,
        rawEvidence: [
          for (final issue in metadataIssues)
            {
              'kind': 'native_metadata_issue',
              'sessionId': attemptId,
              ...issue.toJson(),
            },
          for (final frame in frames) frame.toJson(),
          for (final file in parsed.cityUnionFiles)
            {'kind': 'cu_file', 'parserId': parsed.parserId, ...file.toJson()},
          for (final record in parsed.transitProcessRecords)
            {
              'kind': 'tu_process_record',
              'sfi': record.sfi,
              'recordNumber': record.recordNumber,
              'recordNumberIsReliable': record.recordNumberIsReliable,
              'rawHex': record.rawHex,
            },
          for (final transaction in parsed.transactions)
            {'kind': 'tu_transaction', 'rawHex': transaction.rawHex},
        ],
        recordProvenance: {
          'parserId': parsed.parserId,
          'parseVersion': kTripParseVersion,
          'referencePackages': packages,
          for (var i = 0; i < trips.length; i++)
            'trips[$i]': {
              'parseVersion': kTripParseVersion,
              'referencePackages': packages,
              'rawHex': trips[i].rawHex,
              'terminalId': trips[i].terminalId,
              'ruleId': trips[i].location?.ruleId,
              'lineCode': trips[i].location?.lineCode,
              'stationCode': trips[i].location?.stationCode,
              'stationConfidence': trips[i].stationConfidence?.name,
            },
          for (var i = 0; i < rails.length; i++)
            'rails[$i]': {
              'parseVersion': kTripParseVersion,
              'referencePackages': packages,
              'rawHex': rails[i].rawHex,
              'sfi': railSources[i].sfi,
              'recordNumber': railSources[i].recordNumber,
              'capturedDisplay': captureRailApplicationDisplay(
                view.knowledge,
                rails[i],
              ),
            },
          for (var i = 0; i < buses.length; i++)
            'buses[$i]': {
              'parseVersion': kTripParseVersion,
              'referencePackages': packages,
              'rawHex': buses[i].rawHex,
              'sfi': busSources[i].sfi,
              'recordNumber': busSources[i].recordNumber,
              'capturedDisplay': captureBusApplicationDisplay(
                view.knowledge,
                buses[i],
              ),
            },
          for (var i = 0; i < view.cycleProcessTrips.length; i++)
            'cycle[$i]': {
              'parseVersion': kTripParseVersion,
              'referencePackages': packages,
              'rawHex': view.cycleProcessTrips[i].rawHex,
              'capturedDisplay': captureProcessDisplay(
                view.knowledge,
                view.cycleProcessTrips[i],
              ),
              if (processPositions[view.cycleProcessTrips[i]]?['live']
                  case final position?) ...{
                'sfi': 0x1E,
                'recordNumber': position,
                'recordNumberIsReliable': true,
              },
            },
          'rawApplicationSerial': parsed.info.applicationSerial,
          'rawCityCode': parsed.info.cityCode,
          'tuBalanceFen': parsed.info.balanceFen,
          'cuBalanceFen': parsed.cityUnionBalanceFen,
        },
      );
      identified = identity;
      fingerprint = identity.fingerprint;
      pending = PendingCardSave(
        pendingSaveId: attemptId,
        readAt: readAt,
        fingerprint: identity.fingerprint,
        identity: identity.identity,
        cardNumber: identity.cardNumber,
        balanceFen: observedBalanceFen,
        currencyCode: currency,
        transactionCount: transactionsObserved
            ? (macauRecords != null
                  ? macauRecords.length
                  : parsed.parserId == CardParserIds.lingnanTong
                  ? parsed.localCard!.trips.length
                  : parsed.parserId == CardParserIds.lingnanTunion ||
                        parsed.parserId == CardParserIds.shenzhenTunion
                  ? parsed.transactions.length + parsed.localCard!.trips.length
                  : parsed.parserId == CardParserIds.localCard
                  ? parsed.localCard!.trips.length
                  : parsed.parserId == CardParserIds.cityUnion
                  ? view.cityUnionTransactions.length
                  : parsed.transactions.length)
            : null,
        sessionDataJson: snapshot.encode(),
      );
      notifyListeners();
    } catch (e) {
      log('卡片归档准备失败：$e');
    }
  }

  Future<bool> accept(
    String id, {
    int? capturedParseVersion,
    ArchiveConflictPolicy conflictPolicy = ArchiveConflictPolicy.overwrite,
  }) async => (await savePending(
    id,
    capturedParseVersion: capturedParseVersion,
    conflictPolicy: conflictPolicy,
  )).succeeded;

  Future<ArchiveSaveResult> savePending(
    String id, {
    int? capturedParseVersion,
    ArchiveConflictPolicy conflictPolicy = ArchiveConflictPolicy.overwrite,
    String? initialCustomName,
    void Function()? onClaim,
    bool automatic = false,
  }) async {
    final staged = pending;
    if (disposed || staged == null || staged.pendingSaveId != id) {
      return ArchiveSaveResult.stale;
    }
    final generation = _generation;
    PendingCardSave? claimed;
    final done = Completer<void>();
    _writes[done.future] = id;
    try {
      final result = await repository.db.transaction(() async {
        final existing = await repository.cardByFingerprint(staged.fingerprint);
        final item = pending;
        if (disposed ||
            generation != _generation ||
            item == null ||
            item.pendingSaveId != id) {
          return ArchiveSaveResult.stale;
        }
        if (existing != null && conflictPolicy == ArchiveConflictPolicy.ask) {
          return ArchiveSaveResult.needsConfirmation;
        }
        claimed = item;
        pending = null;
        onClaim?.call();
        if (existing != null && conflictPolicy == ArchiveConflictPolicy.skip) {
          return ArchiveSaveResult.skipped;
        }
        await _save(item, existing, capturedParseVersion, initialCustomName);
        return existing == null
            ? ArchiveSaveResult.created
            : ArchiveSaveResult.updated;
      });
      if (claimed != null && !disposed && generation == _generation) {
        saveDisposition = result == ArchiveSaveResult.skipped
            ? CaptureSaveDisposition.skipped
            : automatic
            ? CaptureSaveDisposition.autoSaved
            : CaptureSaveDisposition.saved;
        if (result == ArchiveSaveResult.skipped) {
          autoSaveNotice = '已跳过：${staged.displayName}（记录已存在）';
        }
        notifyListeners();
      }
      return result;
    } catch (e) {
      log('卡片档案保存失败：$e');
      if (claimed != null &&
          !disposed &&
          generation == _generation &&
          pending == null) {
        pending = claimed;
        notifyListeners();
      }
      return ArchiveSaveResult.failed;
    } finally {
      _writes.remove(done.future);
      done.complete();
    }
  }

  bool stageOctopusBalance({
    required String pendingSaveId,
    required OctopusBalanceResult result,
    required OctopusCardNumberFormat format,
  }) {
    final item = pending;
    final purse = result.purseValue;
    if (disposed ||
        item == null ||
        item.pendingSaveId != pendingSaveId ||
        purse == null) {
      return false;
    }
    final verified = VerifiedAccountBalance(
      amountMinor: purse.minorFor(format),
      currency: 'HKD',
      evidenceSource:
          'octopus.nfc-f:${result.idmHex}:${result.readAt.toUtc().toIso8601String()}',
    );
    final updated = withOctopusPurse(
      item,
      result,
      format,
      verifiedTuPayload: _withVerifiedAccountBalance(
        item.sessionDataJson,
        verified,
      ),
    );
    if (updated == null) return false;
    pending = updated;
    notifyListeners();
    return true;
  }

  Future<OctopusCardNumberFormat?> savedOctopusFormat(String idmHex) async {
    try {
      return await readSavedOctopusFormat(repository, idmHex);
    } catch (e) {
      log('八达通卡号格式读取失败：$e');
      return null;
    }
  }

  /// Add the locally read HKD wallet balance to this read's archive snapshot.
  ///
  /// The TU scalar stays in [SavedCards.balanceFen] as the original CNY
  /// observation. The independent NFC-F reading is stored as a
  /// [VerifiedAccountBalance] inside the captured balance interpretation, which
  /// is what archive history uses to show the account balance. Only the current
  /// read is updated: a card saved by this attempt is matched by `lastReadAt`,
  /// and a still-pending save carries the same evidence when the user confirms.
  Future<void> attachVerifiedAccountBalance({
    required String fingerprint,
    required DateTime readAt,
    required int balanceMinor,
    required String evidenceSource,
    bool persistSaved = true,
  }) async {
    if (disposed || fingerprint != this.fingerprint) return;
    final verified = VerifiedAccountBalance(
      amountMinor: balanceMinor,
      currency: 'HKD',
      evidenceSource: evidenceSource,
    );
    final item = pending;
    if (item != null && item.fingerprint == fingerprint) {
      final updated = _withVerifiedAccountBalance(
        item.sessionDataJson,
        verified,
      );
      if (updated != null && updated != item.sessionDataJson) {
        pending = PendingCardSave(
          pendingSaveId: item.pendingSaveId,
          readAt: item.readAt,
          fingerprint: item.fingerprint,
          identity: item.identity,
          cardNumber: item.cardNumber,
          balanceFen: item.balanceFen,
          currencyCode: item.currencyCode,
          transactionCount: item.transactionCount,
          sessionDataJson: updated,
        );
        notifyListeners();
      }
    }
    if (!persistSaved) return;
    try {
      final saved = await (repository.db.select(
        repository.db.savedCards,
      )..where((t) => t.cardFingerprint.equals(fingerprint))).getSingleOrNull();
      if (saved == null || saved.lastReadAt != readAt.millisecondsSinceEpoch) {
        return;
      }
      final updated = _withVerifiedAccountBalance(
        saved.sessionDataJson,
        verified,
      );
      if (updated == null || updated == saved.sessionDataJson) return;
      await (repository.db.update(repository.db.savedCards)
            ..where((t) => t.id.equals(saved.id)))
          .write(SavedCardsCompanion(sessionDataJson: Value(updated)));
      await repository.refreshDocument(saved.id);
      if (!disposed) notifyListeners();
    } catch (e) {
      log('八达通余额写入档案失败：$e');
    }
  }

  String? _withVerifiedAccountBalance(
    String? payload,
    VerifiedAccountBalance verified,
  ) {
    if (payload == null) return null;
    final decoded = CardSessionSnapshot.decodeResult(payload);
    if (decoded.formatVersion != 3 ||
        decoded.status != SnapshotDecodeStatus.supported) {
      return null;
    }
    final root = jsonDecode(payload);
    if (root is! Map<String, dynamic>) return null;
    final context = root['context'];
    if (context is! Map<String, dynamic>) return null;
    final raw = context['balanceInterpretation'];
    if (raw is! Map<String, dynamic>) return null;
    final interpretation = Map<String, dynamic>.of(raw)
      ..['verifiedAccountBalance'] = verified.toJson()
      ..['accountCurrency'] = 'HKD'
      ..['accountBalanceMinor'] = verified.amountMinor;
    final resolved = BalanceInterpretation.fromJson(interpretation);
    if (!resolved.isOctopusTunion ||
        resolved.accountBalanceMinor != verified.amountMinor) {
      return null;
    }
    context['balanceInterpretation'] = interpretation;
    root['context'] = context;
    return jsonEncode(root);
  }

  Future<bool> cardExists(String fingerprint) async {
    try {
      final match = await repository.db
          .customSelect(
            'SELECT 1 FROM saved_cards WHERE card_fingerprint = ? LIMIT 1',
            variables: [Variable<String>(fingerprint)],
          )
          .getSingleOrNull();
      return match != null;
    } catch (e) {
      log('卡片档案存在性检查失败：$e');
      return false;
    }
  }

  Future<void> _save(
    PendingCardSave item,
    SavedCard? existing,
    int? parseVersion,
    String? initialCustomName,
  ) async {
    var payload = item.sessionDataJson;
    if (item.balanceFen == null &&
        existing?.balanceFen != null &&
        payload != null) {
      final source = (await ArchiveHistory(repository).load(existing!.id))
          .balanceSource;
      if (source != null) payload = withRetainedBalanceSource(payload, source);
    }
    final at = item.readAt?.millisecondsSinceEpoch;
    final mayKeepPartialEnvelope =
        item.balanceFen == null ||
        (at != null &&
            existing?.lastReadAt != null &&
            at < existing!.lastReadAt!);
    await repository.writeReadInTransaction(
      item,
      existing: existing,
      payloadWithRetainedBalance: payload,
      parseVersion: parseVersion ?? kTripParseVersion,
      initialCustomName: initialCustomName,
      beforeDocumentRefresh: mayKeepPartialEnvelope
          ? (id) => _updateRetainedBalanceSource(id, item)
          : null,
    );
  }

  // A late full observation may update the retained balance while the newest
  // envelope remains partial. Resolve from the indexes inside the pending
  // transaction, before materializing its complete archive document.
  Future<void> _updateRetainedBalanceSource(
    String id,
    PendingCardSave item,
  ) async {
    final db = repository.db;
    final saved = await (db.select(
      db.savedCards,
    )..where((row) => row.id.equals(id))).getSingle();
    final latest = saved.sessionDataJson;
    if (latest == null) return;
    final snapshot = CardSessionSnapshot.decode(latest);
    if (snapshot?.formatVersion != 3 || snapshotObservesBalance(snapshot)) {
      return;
    }

    ArchiveBalanceSource? source;
    if (saved.balanceFen != null) {
      final batches = await (db.select(
        db.cardReadBatches,
      )..where((row) => row.cardId.equals(id))).get();
      final time = await db
          .customSelect(
            "SELECT observed_at FROM archive_field_observation_times WHERE card_id=? AND field_name='balanceFen'",
            variables: [Variable<String>(id)],
          )
          .getSingleOrNull();
      final readAt = item.readAt?.millisecondsSinceEpoch;
      final balanceObservedAt = time?.read<int>('observed_at');
      // Ordinary balance resolution excludes imported summaries. When selecting
      // by attempt, a matching displaced import also makes that link ambiguous.
      final matchAttempt = item.balanceFen != null &&
          readAt != null &&
          balanceObservedAt == readAt;
      final history = ArchiveHistory.project(
        ArchiveRows(
          card: saved,
          batches: batches,
          retainedSummaries: matchAttempt
              ? await repository.retainedSummariesForSave(id)
              : const [],
        ),
        balanceObservedAt: balanceObservedAt,
      );
      source = history.balanceSource;
      if (matchAttempt) {
        final captures = history.batches.where(
          (batch) =>
              batch.decoded.snapshot?.extensions['captureAttemptId'] ==
                  item.pendingSaveId &&
              snapshotBalanceMatches(saved, batch.decoded.snapshot),
        );
        final capture = captures.length == 1 ? captures.single : null;
        source = capture == null
            ? null
            : ArchiveBalanceSource(
                payloadJson: capture.decoded.rawJson,
                batchId: capture.id,
                observedAt: readAt,
              );
      }
    }
    final updated = withRetainedBalanceSource(latest, source);
    if (updated != latest) {
      await (db.update(db.savedCards)..where((row) => row.id.equals(id))).write(
        SavedCardsCompanion(sessionDataJson: Value(updated)),
      );
    }
  }

  void decline(String id) {
    if (pending?.pendingSaveId != id) return;
    pending = null;
    saveDisposition = CaptureSaveDisposition.discarded;
    notifyListeners();
  }

  Future<void> autoSave({
    ArchiveConflictPolicy policy = ArchiveConflictPolicy.overwrite,
  }) async {
    final item = pending;
    if (item == null) return;
    final generation = _generation;
    final result = await savePending(
      item.pendingSaveId,
      conflictPolicy: policy,
      automatic: true,
    );
    if (disposed || generation != _generation) return;
    switch (result) {
      case ArchiveSaveResult.stale:
      case ArchiveSaveResult.skipped:
        return;
      case ArchiveSaveResult.needsConfirmation:
        break;
      case ArchiveSaveResult.created:
        autoSaveNotice = '已自动保存：${item.displayName}';
      case ArchiveSaveResult.updated:
        autoSaveNotice = '已更新保存：${item.displayName}（历史记录已保留）';
      case ArchiveSaveResult.failed:
        autoSaveNotice = '自动保存失败：${item.displayName}';
    }
    notifyListeners();
  }

  void clearNotice() {
    autoSaveNotice = null;
    notifyListeners();
  }

  Future<void> finishWrites({String? captureId}) async => Future.wait([
    for (final entry in _writes.entries)
      if (captureId == null || entry.value == captureId) entry.key,
  ]);

  Future<String> exportCards() async {
    try {
      final histories = await ArchiveHistory(repository).loadAll();
      if (histories.isEmpty) return '暂无卡片记录可导出';
      final now = DateTime.now();
      final content = buildArchiveHistoryExport(histories, exportedAt: now);
      final stamp = now.toIso8601String().replaceAll(RegExp(r'[^0-9]'), '');
      final path = await exporter.saveToDownloads(
        'transit_card_records_$stamp.txt',
        content,
      );
      return '已导出 ${histories.length} 张卡片到下载目录：$path';
    } catch (e) {
      log('卡片导出失败：$e');
      return '导出失败：$e';
    }
  }
}
