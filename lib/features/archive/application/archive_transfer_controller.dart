import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../platform/storage/archive_document_store.dart';
import '../../../shared/application/owned_notifier.dart';
import '../../reference_data/data/tunion_knowledge_base.dart';
import '../data/app_database.dart';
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

class ArchiveImportPreview {
  ArchiveImportPreview._({
    required this.name,
    required this.isPartial,
    required this.recordCount,
    required List<CardArchiveDocument> documents,
    required this.result,
    this.tuReaderPlan,
  }) : _documents = List.unmodifiable(documents);

  final String name;
  final bool isPartial;
  final int recordCount;
  final ArchiveImportResult result;
  final TuReaderImportPlan? tuReaderPlan;
  final List<CardArchiveDocument> _documents;
  int get cardCount => _documents.length;
  int get batchCount =>
      _documents.fold(0, (count, card) => count + card.batches.length);
  String get summary => switch (tuReaderPlan) {
    final plan? =>
      '$cardCount 张卡片 · $recordCount 条交易 · ${plan.rawCount} 条源数据库原始记录\n'
          '已识别 ${plan.matchedApplications} 个卡片应用\n'
          '交易新增 ${result.addedRecords} 条，匹配已有交易 ${result.skippedRecords} 条'
          '，补充资料 ${plan.enriched} 条\n'
          '${plan.locations.entries.map((item) => '${tuReaderStatusLabel(item.key)} ${item.value} 条').join(' · ')}',
    null =>
      '$cardCount 张卡片 · $batchCount 个读取批次 · $recordCount 条记录\n'
          '新增 ${result.insertedCards} 张，合并 ${result.mergedCards} 张。'
          '${isPartial ? '\n此文件仅含已导出的字段，将作为导入记录保存。' : '\n保留本机已有的自定义名称，重复批次不会重复添加。'}',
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

  Future<ArchiveImportPreview?> pickImport() => _run(() async {
    _pending = null;
    tuReaderSelection = null;
    _tuReaderName = null;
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
      final existing = await repository.exportDocuments();
      _ensureAlive();
      tuReaderSelection = TuReaderImport(cards, existing);
      _tuReaderName = file.name;
      return _previewTuReader();
    }
    final text = utf8
        .decode(file.bytes)
        .trimLeft()
        .replaceFirst('\uFEFF', '')
        .trimLeft();
    if (!text.startsWith('{')) {
      throw const FormatException('请选择行旅录 SQLite 数据库或 TrafArch JSON 备份');
    }
    final value = jsonDecode(text);
    if (value is! Map<String, dynamic>) {
      throw const FormatException('无法识别 TrafArch JSON 备份');
    }
    return _previewNative(file.name, text, value);
  });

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
    final plan = selection.plan(
      knowledge?.call(),
      excluded: excluded,
      targets: targets,
    );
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
        _pending = null;
        tuReaderSelection = null;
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
          final status = (next['tu_reader_status'] as String?) ?? 'unknown';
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

  Future<ArchiveImportPreview> _previewNative(
    String name,
    String text,
    Map<String, dynamic> decoded,
  ) async {
    final List<CardArchiveDocument> cards;
    final bool partial;
    switch (decoded['format']) {
      case 'trafarch.archive':
        final bundle = CardArchiveBundle.decode(text);
        // Card-scoped extensions survive merges. Bundle-scoped metadata has no
        // lossless home when selecting or combining cards, so never discard it.
        if (bundle.extensions.isNotEmpty) {
          throw const FormatException('备份包含尚不支持的顶层扩展，无法完整恢复；未导入任何数据');
        }
        cards = bundle.cards;
        partial = false;
      case 'trafarch.records':
        cards = _documentsForRecords(decodeArchiveRecords(text));
        partial = true;
      default:
        throw const FormatException('无法识别卡片 JSON 文件格式');
    }
    if (cards.isEmpty) throw const FormatException('文件没有可导入的卡片记录');
    final result = await repository.previewImportDocuments(cards);
    _ensureAlive();
    final rows = projectArchiveRecords([
      for (final card in cards)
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
    return _pending = ArchiveImportPreview._(
      name: name,
      isPartial: partial,
      recordCount: rows.length,
      documents: cards,
      result: result,
    );
  }

  Future<ArchiveImportResult> confirmImport(ArchiveImportPreview preview) =>
      _run(() async {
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
            );
            tuReaderSelection = null;
            return plan.result;
          }
          return await repository.importDocuments(preview._documents);
        } catch (_) {
          if (!disposed) _pending = preview;
          rethrow;
        }
      });

  Future<String?> export({
    required ArchiveExportOptions options,
    Set<String>? cardIds,
  }) => _run(() async {
    if (cardIds != null && cardIds.isEmpty) {
      throw const FormatException('请至少选择一张卡片');
    }
    final cards = await repository.exportDocuments(cardIds: cardIds);
    _ensureAlive();
    if (cards.isEmpty) throw const FormatException('暂无卡片记录可导出');
    final now = DateTime.now().toUtc();
    final String content;
    final String prefix;
    if (options.mode == ArchiveExportMode.fullBackup) {
      content = CardArchiveBundle(cards: cards, exportedAt: now).encode();
      prefix = 'trafarch_backup';
    } else {
      final rows = projectArchiveRecords([
        for (final card in cards)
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
      if (rows.isEmpty) {
        throw const FormatException('所选卡片没有可导出的记录，请选择完整备份');
      }
      content = encodeArchiveRecords(
        rows,
        fields: options.fields,
        exportedAt: now,
      );
      prefix = 'trafarch_records';
    }
    if (utf8.encode(content).length > maxFileBytes) {
      throw const FormatException('JSON 文件超过 32 MiB，请分卡片导出');
    }
    _ensureAlive();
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
    _pending = null;
    tuReaderSelection = null;
    super.dispose();
  }
}

List<CardArchiveDocument> _documentsForRecords(ArchiveRecordsDocument file) {
  // Content-based namespace prevents matching a real card by an unverified
  // exported name/number and remains stable across repeat imports and filenames.
  final fileHash = sha256
      .convert(
        utf8.encode(
          jsonEncode(
            _canonical({
              'fields': file.fields.map((field) => field.key).toList()..sort(),
              'records': file.records,
            }),
          ),
        ),
      )
      .toString();
  final groups = <String, List<Map<String, dynamic>>>{};
  for (final row in file.records) {
    final group = jsonEncode([row['card_number'], row['card_name']]);
    (groups[group] ??= []).add(row);
  }
  return [
    for (final group in groups.entries)
      _importedDocument(file, fileHash, group.key, group.value),
  ];
}

CardArchiveDocument _importedDocument(
  ArchiveRecordsDocument file,
  String fileHash,
  String group,
  List<Map<String, dynamic>> rows,
) {
  final key = sha256.convert(utf8.encode('$fileHash:$group')).toString();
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

Object? _canonical(Object? value) => switch (value) {
  Map<String, dynamic>() => {
    for (final key in value.keys.toList()..sort()) key: _canonical(value[key]),
  },
  List() => value.map(_canonical).toList(),
  _ => value,
};
