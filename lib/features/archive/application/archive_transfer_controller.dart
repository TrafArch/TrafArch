import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute, listEquals;

import '../../../platform/storage/archive_document_store.dart';
import '../../../shared/application/owned_notifier.dart';
import '../../reference_data/data/tunion_knowledge_base.dart';
import '../data/app_database.dart';
import '../data/archive_display_index.dart';
import '../data/archive_document_store.dart' show ArchiveDocumentInput;
import '../data/card_repository.dart';
import '../domain/archive_export_options.dart';
import '../domain/card_archive_document.dart';
import '../domain/card_types.dart';
import 'archive_history.dart';
import 'archive_records_json.dart';
import '../data/tu_reader_backup.dart';
import 'tu_reader_card_info.dart';
import 'tu_reader_import.dart';
import 'tu_reader_location.dart';

typedef TuReaderImportChoices = ({
  Set<String> excluded,
  Map<String, String> targets,
});

ArchiveImportDisplays _projectPreview(
  (List<CardArchiveDocument>, ArchiveDisplayBuilder) request,
) => ArchiveImportDisplays.build(request.$1, request.$2);

class ArchiveImportPreview {
  ArchiveImportPreview._({
    required this.name,
    required this.isPartial,
    required this.recordCount,
    required List<CardArchiveDocument> documents,
    this._planned,
    Map<String, String> legacyFields = const {},
    required this.result,
    this.tuReaderPlan,
  }) : _documents = List.unmodifiable(documents),
       _legacyFields = Map.unmodifiable(legacyFields);

  final String name;
  final bool isPartial;
  final int recordCount;
  final ArchiveImportResult result;
  final TuReaderImportPlan? tuReaderPlan;
  final List<CardArchiveDocument> _documents;
  final Map<String, String> _legacyFields;
  List<CardArchiveDocument>? _planned;
  Future<ArchiveImportDisplays?>? _displays;

  /// Start during the confirmation dialog, outside either database
  /// transaction. An unsupported projection never blocks a valid import.
  void prepareDisplays(ArchiveDisplayBuilder project) {
    final planned = _planned;
    if (planned == null) return;
    _planned = null;
    _displays =
        compute(_projectPreview, (
          planned,
          project,
        ), debugLabel: 'TrafArch import display').then<ArchiveImportDisplays?>(
          (output) => output,
          onError: (Object _) => null,
        );
  }

  int get cardCount => _documents.length;
  int get batchCount =>
      _documents.fold(0, (count, card) => count + card.batches.length);
  bool get hasSourceConflicts => result.sourceConflicts.isNotEmpty;
  String get importLabel => !hasSourceConflicts
      ? '导入'
      : result.sourceConflicts.length == 2
      ? '保留两份并导入'
      : '保留多份并导入';
  String get summary => switch (tuReaderPlan) {
    final plan? =>
      '$cardCount 张卡片 · $recordCount 条交易 · ${plan.rawCount} 条源数据库原始记录\n'
          '${plan.blockedCards == 0 ? '' : '已跳过 ${plan.blockedCards} 张来源或资料冲突的卡片\n'}'
          '已识别 ${plan.matchedApplications} 个卡片应用\n'
          '交易新增 ${result.addedRecords} 条，匹配已有交易 ${result.skippedRecords} 条'
          '，补充资料 ${plan.enriched} 条\n'
          '${plan.locations.entries.map((item) => '${tuReaderStatusLabel(item.key)} ${item.value} 条').join(' · ')}',
    null =>
      '$cardCount 张卡片 · $batchCount 个读取批次 · $recordCount 条记录\n'
          '新增 ${result.insertedCards} 张，合并 ${result.mergedCards} 张。'
          '${isPartial ? '\n此文件仅含已导出的字段，将作为导入记录保存。' : '\n保留本机已有的自定义名称，重复批次不会重复添加。'}'
          '${hasSourceConflicts ? '\n行旅录记录已关联其他卡片。导入后会分别保留，后续从行旅录补导时将跳过这些来源。' : ''}',
  };
}

/// Coordinates offline file exchange using the current local reference package.
class ArchiveTransferController extends OwnedNotifier {
  ArchiveTransferController(this.repository, this.documents, {this.knowledge});
  final KnowledgeBase? Function()? knowledge;
  TuReaderImport? tuReaderSelection;
  String? _tuReaderName;
  final CardRepository repository;
  final ArchiveDocumentStore documents;
  static const maxFileBytes = 32 * 1024 * 1024;
  final Set<Future<void>> _operations = {};
  ArchiveImportPreview? _pending;
  bool get hasPendingImport => _pending != null || tuReaderSelection != null;
  bool busy = false;

  Future<T> _run<T>(Future<T> Function() action) async {
    _ensureAlive();
    if (busy) throw StateError('正在处理另一个文件，请稍后重试');
    busy = true;
    final finished = Completer<void>();
    _operations.add(finished.future);
    notifyListeners();
    try {
      return await action();
    } finally {
      busy = false;
      _operations.remove(finished.future);
      finished.complete();
      notifyListeners();
    }
  }

  void _ensureAlive() {
    if (disposed) throw StateError('卡片导入导出已关闭');
  }

  /// An older dialog may finish closing after a newer preview was prepared.
  void discardPreview(ArchiveImportPreview? preview) {
    if (preview != null && identical(_pending, preview)) _clearImport();
  }

  void _clearImport() {
    _pending = null;
    tuReaderSelection = null;
    _tuReaderName = null;
  }

  Future<ArchiveImportPreview?> pickImport() => _run(_pickImport);

  /// Wait for card choices outside the file operation. The dialog only needs
  /// source ownership and conflicts, not a match for every transaction.
  Future<ArchiveImportPreview?> pickImportWithSelection(
    Future<TuReaderImportChoices?> Function(TuReaderImport selection) choose,
  ) async {
    final (preview, selection) = await _run(() async {
      final preview = await _pickImport(deferTuReader: true);
      return (preview, tuReaderSelection);
    });
    if (selection == null) return preview;

    // Another picker or preview may have taken over while the dialog was open.
    bool awaitingChoice() =>
        identical(tuReaderSelection, selection) && _pending == null;
    if (!awaitingChoice()) return null;
    try {
      final choices = await choose(selection);
      if (choices == null || !awaitingChoice()) return null;
      return await previewTuReader(
        excluded: choices.excluded,
        targets: choices.targets,
      );
    } finally {
      if (awaitingChoice()) _clearImport();
    }
  }

  Future<ArchiveImportPreview?> _pickImport({
    bool deferTuReader = false,
  }) async {
    _clearImport();
    final picker = documents;
    final PickedArchiveFile? file;
    if (picker is ArchiveFilePicker) {
      file = await (picker as ArchiveFilePicker).openImport();
    } else {
      final json = await picker.openJson();
      file = json == null
          ? null
          : PickedArchiveFile(
              json.name,
              Uint8List.fromList(utf8.encode(json.content)),
            );
    }
    _ensureAlive();
    if (file == null) return null;
    if (file.bytes.length > maxFileBytes) {
      throw const FormatException('文件超过 32 MiB，请分卡片导出');
    }
    if (isTuReaderSqlite(file.bytes)) {
      final cards = await readTuReaderDatabase(file.bytes);
      _ensureAlive();
      final existing = await repository.exportDocuments();
      _ensureAlive();
      final selection = TuReaderImport(cards, existing);
      tuReaderSelection = selection;
      _tuReaderName = file.name;
      // An empty or fully blocked file still reports the original plan error.
      if (deferTuReader &&
          selection.blockedReasons.length < selection.sourceCount) {
        return null;
      }
      return _previewTuReader();
    }
    final parsed = file.bytes.length >= _backgroundJsonSize
        ? await compute(_parseBackup, file.bytes)
        : _parseBackup(file.bytes);
    _ensureAlive();
    List<CardArchiveDocument>? planned;
    final result = await repository.previewImportDocuments(
      parsed.cards,
      legacyFields: parsed.legacyFields,
      onPlanned: (documents) => planned = documents,
    );
    _ensureAlive();
    return _pending = ArchiveImportPreview._(
      name: file.name,
      isPartial: parsed.partial,
      recordCount: parsed.records,
      documents: parsed.cards,
      planned: planned,
      legacyFields: parsed.legacyFields,
      result: result,
    );
  }

  Future<ArchiveImportPreview> previewTuReader({
    Set<String> excluded = const {},
    Map<String, String> targets = const {},
  }) => _run(() => _previewTuReader(excluded: excluded, targets: targets));

  Future<ArchiveImportPreview> _previewTuReader({
    Set<String> excluded = const {},
    Map<String, String> targets = const {},
  }) async {
    _pending = null;
    final selection = tuReaderSelection;
    if (selection == null) throw StateError('请重新选择行旅录文件');
    final TuReaderImportPlan plan;
    try {
      plan = selection.plan(
        knowledge?.call(),
        excluded: excluded,
        targets: targets,
      );
    } catch (_) {
      _clearImport();
      rethrow;
    }
    _ensureAlive();
    return _pending = ArchiveImportPreview._(
      name: _tuReaderName!,
      isPartial: true,
      recordCount: plan.locations.values.fold(
        0,
        (total, count) => total + count,
      ),
      result: plan.result,
      documents: plan.documents,
      tuReaderPlan: plan,
    );
  }

  Future<ArchiveImportPreview> previewTuReaderRematch(String id) =>
      _run(() async {
        _clearImport();
        final documents = await repository.exportDocuments(cardIds: {id});
        final original = documents.singleOrNull;
        if (original == null) throw StateError('卡片档案已不存在');
        final reference = knowledge?.call();
        if (reference == null) throw StateError('本地参考库尚未加载，请稍后重试');
        final rows = <Map<String, dynamic>>[];
        final locations = <String, int>{};
        var changed = 0;
        for (final row in original.importedRecords) {
          if (tuReaderOriginals(row).isEmpty) {
            rows.add(row);
            continue;
          }
          final matched = matchTuReaderLocation(row, reference);
          final next = matched['tu_reader_status'] == 'unavailable'
              ? row
              : matched;
          rows.add(next);
          final status = tuReaderText(next['tu_reader_status']) ?? 'unavailable';
          locations.update(status, (count) => count + 1, ifAbsent: () => 1);
          if ([
            'city',
            'line',
            'station',
          ].any((field) => next[field] != row[field])) {
            changed++;
          }
        }
        final updated = matchTuReaderCardInfo(
          original.copyWith(importedRecords: rows),
          reference,
        );
        final cardInfoChanged =
            jsonEncode(tuReaderMatchedApplications(updated.cardExtensions)) !=
            jsonEncode(tuReaderMatchedApplications(original.cardExtensions));
        final plan = TuReaderImportPlan(
          [updated],
          {id: original.encode()},
          const ArchiveImportResult(),
          locations,
        );
        _ensureAlive();
        return _pending = ArchiveImportPreview._(
          name: '卡片资料${cardInfoChanged ? '有更新' : '无变化'} · 地点发生变化 $changed 条',
          isPartial: true,
          recordCount: locations.values.fold(0, (sum, count) => sum + count),
          documents: plan.documents,
          result: plan.result,
          tuReaderPlan: plan,
        );
      });

  Future<ArchiveImportResult> confirmImport(
    ArchiveImportPreview preview, {
    bool keepBothSources = false,
  }) => _run(() async {
    if (!identical(preview, _pending)) {
      throw StateError('导入预览已失效，请重新选择文件');
    }
    _pending = null;
    try {
      // Rechecks conflicts in the same transaction as the write. The live
      // archive may have changed since the user read the preview.
      if (preview.tuReaderPlan case final plan?) {
        await repository.applyImportedRecordPreview(
          plan.documents,
          plan.expected,
          unassignedSources: plan.unassignedSources,
        );
        _clearImport();
        return plan.result;
      }
      final displays = await preview._displays;
      _ensureAlive();
      return await repository.importDocuments(
        preview._documents,
        displays: displays,
        legacyFields: preview._legacyFields,
        confirmedSources: keepBothSources
            ? preview.result.sourceConflicts
            : const {},
      );
    } catch (_) {
      if (!disposed) _pending = preview;
      rethrow;
    }
  });

  Future<String?> export({
    required ArchiveExportOptions options,
    Set<String>? cardIds,
    bool Function()? canPresent,
  }) => _run(() async {
    if (cardIds != null && cardIds.isEmpty) {
      throw const FormatException('请至少选择一张卡片');
    }
    final payloads = await repository.exportDocumentInputs(cardIds: cardIds);
    _ensureAlive();
    if (canPresent?.call() == false) return null;
    if (payloads.isEmpty) throw const FormatException('暂无卡片记录可导出');
    final now = DateTime.now().toUtc();
    final input = (payloads: payloads, options: options, time: now);
    final large =
        payloads.fold<int>(0, (sum, json) => sum + json.length) >=
        _backgroundJsonSize;
    final content = large
        ? await compute(_encodeBackup, input)
        : _encodeBackup(input);
    final prefix = options.mode == ArchiveExportMode.fullBackup
        ? 'trafarch_backup'
        : 'trafarch_records';
    _ensureAlive();
    if (canPresent?.call() == false) return null;
    final stamp = now.toIso8601String().replaceAll(RegExp(r'[^0-9]'), '');
    return documents.saveJson('${prefix}_$stamp.json', content);
  });

  Future<void> finishWrites() async {
    while (_operations.isNotEmpty) {
      await Future.wait(_operations.toList());
    }
  }

  @override
  void dispose() {
    _clearImport();
    super.dispose();
  }
}

// Keep large JSON validation, record projection and UTF-8 size checks off the
// UI isolate. The database and platform picker always remain with their owner.
const _backgroundJsonSize = 64 * 1024;

List<Map<String, dynamic>> _exportRows(CardArchiveDocument card) =>
    projectArchiveRecords([
      ArchiveHistory.project(
        ArchiveRows(
          card: card.card,
          batches: card.batches,
          importedRecords: card.importedRecords,
          retainedSummaries: card.retainedSummaries,
        ),
        balanceObservedAt: card.fieldObservationTimes['balanceFen'],
      ),
    ]);

({
  List<CardArchiveDocument> cards,
  Map<String, String> legacyFields,
  bool partial,
  int records,
})
_parseBackup(Uint8List bytes) {
  // The UTF-8 decoder consumes a leading BOM. trimLeft also accepts leading
  // whitespace without searching card names or other JSON values.
  final text = utf8.decode(bytes).trimLeft();
  if (!text.startsWith('{')) {
    throw const FormatException('请选择行旅录 SQLite 数据库或 TrafArch JSON 备份');
  }
  final decoded = jsonDecode(text);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('无法识别 TrafArch JSON 备份');
  }
  final legacyFields = <String, String>{};
  final List<CardArchiveDocument> cards;
  final bool partial;
  switch (decoded['format']) {
    case CardArchiveBundle.format:
      final bundle = CardArchiveBundle.fromJson(decoded);
      // Bundle-level metadata has no lossless home in a per-card merge.
      if (bundle.extensions.isNotEmpty) {
        throw const FormatException('备份包含尚不支持的顶层扩展，无法完整恢复；未导入任何数据');
      }
      cards = bundle.cards;
      partial = false;
    case ArchiveRecordsDocument.format:
      cards = _documentsForRecords(
        archiveRecordsFromJson(decoded),
        legacyFields,
      );
      partial = true;
    default:
      throw const FormatException('无法识别卡片 JSON 文件格式');
  }
  if (cards.isEmpty) throw const FormatException('文件没有可导入的卡片记录');
  return (
    cards: cards,
    legacyFields: legacyFields,
    partial: partial,
    records: cards.fold<int>(0, (sum, card) => sum + _exportRows(card).length),
  );
}

String _encodeBackup(
  ({
    List<ArchiveDocumentInput> payloads,
    ArchiveExportOptions options,
    DateTime time,
  }) input,
) {
  final cards = input.payloads.map((source) => source.decode());
  if (input.options.mode == ArchiveExportMode.fullBackup) {
    final bundle = CardArchiveBundle(
      cards: cards.toList(),
      exportedAt: input.time,
    );
    // Individual documents validate their own batches. The restore format
    // also requires each batch ID to have a single owner across the file.
    if (bundle.cards.length > 1) {
      final batchIds = <String>{};
      for (final card in bundle.cards) {
        for (final batch in card.batches) {
          if (!batchIds.add(batch.id)) {
            throw const FormatException('不同卡片的读取批次 ID 重复，无法合并备份。请分卡导出。');
          }
        }
      }
    }
    final content = bundle.encode();
    if (utf8.encode(content).length > ArchiveTransferController.maxFileBytes) {
      throw const FormatException('JSON 文件超过 32 MiB，请分卡片导出');
    }
    return content;
  }
  final rows = [for (final card in cards) ..._exportRows(card)];
  if (rows.isEmpty) throw const FormatException('所选卡片没有可导出的记录，请选择完整备份');
  return encodeArchiveRecords(
    rows,
    fields: input.options.fields,
    exportedAt: input.time,
  );
}

List<CardArchiveDocument> _documentsForRecords(
  ArchiveRecordsDocument file,
  Map<String, String> legacyFields,
) {
  final groups = <String, List<Map<String, dynamic>>>{};
  for (final row in file.records) {
    final group = jsonEncode([row['card_number'], row['card_name']]);
    (groups[group] ??= []).add(row);
  }
  // Export visits one archive at a time. Only cross-card interleaving can
  // change. The selected columns and every ordered row within a card matter.
  final fields = file.fields.map((f) => f.key).toList()..sort();
  String namespace(List<Map<String, dynamic>> rows) => sha256
      .convert(
        utf8.encode(
          jsonEncode(canonicalArchiveJson({'fields': fields, 'records': rows})),
        ),
      )
      .toString();
  final keys = groups.keys.toList()..sort();
  final ordered = [for (final key in keys) ...groups[key]!];
  final stable = namespace(ordered);
  final original = listEquals(ordered, file.records)
      ? stable
      : namespace(file.records);
  String keyFor(String hash, String group) =>
      sha256.convert(utf8.encode('$hash:$group')).toString();
  final documents = <CardArchiveDocument>[];
  for (final group in groups.entries) {
    final key = keyFor(stable, group.key);
    if (stable != original) {
      legacyFields['json-import:v1:$key'] =
          'json-import:v1:${keyFor(original, group.key)}';
    }
    documents.add(_importedDocument(file, key, group.value));
  }
  return documents;
}

CardArchiveDocument _importedDocument(
  ArchiveRecordsDocument file,
  String key,
  List<Map<String, dynamic>> rows,
) {
  final at = file.exportedAt.millisecondsSinceEpoch;
  return CardArchiveDocument(
    card: SavedCard(
      id: 'json-$key',
      cardFingerprint: 'json-import:v1:$key',
      cardType: CardTypes.importedJson,
      officialName: rows.first['card_name'] as String? ?? '导入的卡片记录',
      identificationSource: 'json_import',
      cardNumber: rows.first['card_number'] as String?,
      createdAt: at,
      updatedAt: at,
      // File export time is not an NFC read time or a balance observation.
    ),
    batches: const [],
    fieldObservationTimes: const {},
    importedRecords: rows,
    extensions: {'importOrigin': 'selected_records'},
  );
}
