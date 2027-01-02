import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../reference_data/data/tunion_knowledge_base.dart';
import '../data/app_database.dart';
import '../data/tu_reader_backup.dart';
import '../domain/card_archive_document.dart';
import '../domain/card_name_extension.dart';
import '../domain/card_types.dart';
import 'tu_reader_card_info.dart';
import 'tu_reader_location.dart';

class TuReaderImportPlan {
  const TuReaderImportPlan(
    this.documents,
    this.expected,
    this.result,
    this.locations, {
    this.rawCount = 0,
    this.enriched = 0,
    this.blockedCards = 0,
    this.unassignedSources = const {},
    this.existingSourceOwners = const {},
  });
  final List<CardArchiveDocument> documents;
  final Map<String, String?> expected;
  final ArchiveImportResult result;
  final Map<String, int> locations;
  final int rawCount;
  final int enriched;
  final int blockedCards;

  /// A source about to be linked for the first time must still be unassigned
  /// at confirmation, even when the target is a manually selected local card.
  final Set<String> unassignedSources;

  /// Only selected supplements require a unique, unchanged source owner.
  final Map<String, String> existingSourceOwners;
  int get matchedApplications => documents.fold(
    0,
    (count, document) =>
        count +
        tuReaderMatchedApplications(document.cardExtensions)
            .where((app) => app['protocol'] != null)
            .length,
  );
}

class TuReaderImport {
  TuReaderImport(this.cards, List<CardArchiveDocument> existing)
    : _existing = {
        for (final document in existing) document.card.id: document,
      } {
    final names = <String, String>{};
    for (final document in _existing.values) {
      final id = document.card.id;
      _fingerprints.add(document.card.cardFingerprint);
      final evidence = document.cardExtensions['tuReaderDatabase'];
      if (evidence == null) {
        names[id] = document.card.displayName;
      } else if (evidence is Map) {
        for (final source in evidence.keys.whereType<String>()) {
          if (_owners.containsKey(source)) _ambiguous.add(source);
          _owners[source] = id;
        }
      }
    }
    cardNames = Map.unmodifiable(names);
    final blocked = <String, String>{};
    final sources = <String>{};
    for (final card in cards) {
      if (!sources.add(card.id)) {
        blocked[card.id] = '文件内来源标识冲突，已跳过此卡';
        continue;
      }
      if (_ambiguous.contains(card.id)) {
        blocked[card.id] = '已关联多个档案，无法确定补导目标，已跳过此卡';
        continue;
      }
      final owner = _existing[_owners[card.id]];
      if (owner == null) continue;
      final extensions = owner.cardExtensions;
      final history = extensions['tuReaderDatabase'];
      final snapshots = history is Map ? history[card.id] : null;
      if (snapshots is List &&
          snapshots.any(
            (snapshot) => switch (snapshot) {
              {'card': {'card_id': final String raw}} => raw != card.sourceId,
              _ => false,
            },
          )) {
        blocked[card.id] = '来源标识与已有档案的原文不符，已跳过此卡';
      } else if (tuReaderIdentityConflict(card, extensions) case final field?) {
        blocked[card.id] = '$field与已有档案不符，已跳过此卡';
      }
    }
    sourceCount = sources.length;
    blockedReasons = Map.unmodifiable(blocked);
  }

  final List<TuReaderCard> cards;
  final Map<String, CardArchiveDocument> _existing;

  final _owners = <String, String>{};
  final _fingerprints = <String>{};
  final _ambiguous = <String>{};
  late final Map<String, String> cardNames;
  late final Map<String, String> blockedReasons;
  late final int sourceCount;

  String? existingTarget(String sourceId) {
    if (_ambiguous.contains(sourceId)) {
      throw const FormatException('行旅录卡片已关联多个档案');
    }
    return _owners[sourceId];
  }

  // A generated ID alone is not evidence of a previous source association.
  // Both ID and fingerprint must be free for a new independent archive.
  String _newId(String source) {
    final base = 'tu-reader-${sha256.convert(utf8.encode(source))}';
    var id = base;
    var suffix = 2;
    while (_existing.containsKey(id) || _fingerprints.contains(id)) {
      id = '$base-${suffix++}';
    }
    return id;
  }

  TuReaderImportPlan plan(
    KnowledgeBase? knowledge, {
    Set<String> excluded = const {},
    Map<String, String> targets = const {},
  }) {
    final output = <CardArchiveDocument>[];
    final expected = <String, String?>{};
    final unassignedSources = <String>{};
    final existingSourceOwners = <String, String>{};
    final locations = <String, int>{};
    var rawCount = 0;
    var inserted = 0;
    var merged = 0;
    var added = 0;
    var skipped = 0;
    var enriched = 0;
    for (final card in cards) {
      if (excluded.contains(card.id) || blockedReasons.containsKey(card.id)) {
        continue;
      }
      final existingId = existingTarget(card.id);
      if (existingId == null) {
        unassignedSources.add(card.id);
      } else {
        existingSourceOwners[card.id] = existingId;
      }
      final target = targets[card.id];
      if (existingId == null &&
          target != null &&
          !cardNames.containsKey(target)) {
        throw const FormatException('所选 TrafArch 档案已关联其他行旅录卡片');
      }
      final id = existingId ?? target ?? _newId(card.id);
      if (expected.containsKey(id)) {
        throw const FormatException('请选择不同的目标档案');
      }
      final previous = _existing[id];
      expected[id] = previous?.encode();
      previous == null ? inserted++ : merged++;
      final document = previous ?? _newDocument(id, card);
      final evidence = {
        if (document.cardExtensions['tuReaderDatabase'] case final Map existing)
          ...existing.cast<String, dynamic>(),
      };
      final snapshots = (evidence[card.id] as List?) ?? const [];
      final incomingEvidence = jsonEncode(card.evidence);
      if (!snapshots.any((item) => jsonEncode(item) == incomingEvidence)) {
        evidence[card.id] = [...snapshots, card.evidence];
      }
      rawCount += (card.evidence['raw'] as List).length;
      final rows = document.importedRecords.toList();
      final incoming = <Object, List<TuReaderFields>>{};
      final existing = <Object, List<int>>{};
      final mixedDates = <(Object, Object, int)>[];
      final bySource = <Object, Map<String?, int?>>{};
      final knownNumbers = <int, String>{};
      final sourceId = card.sourceId;
      for (final (index, row) in rows.indexed) {
        final originals = tuReaderOriginals(row);
        if (originals.isEmpty || originals.first['cardId'] != sourceId) {
          continue;
        }
        final numbers = {
          for (final source in originals)
            ?tuReaderText(source['applicationNumber']),
        };
        if (numbers.length > 1) continue;
        if (numbers.isNotEmpty) knownNumbers[index] = numbers.single;
        final key = _recordKey(originals.first, number: knownNumbers[index]);
        final day = originals.first['data']['resolved_date'];
        final byRow =
            originals.length > 1 &&
                originals.any((s) => s['data']['resolved_date'] != day)
            ? <Object, Object>{}
            : null;
        Object? alternate;
        for (final source in originals) {
          if (_sourceRowKey(source) case final sourceKey?) {
            // The same verified row may have been seen with and without its
            // archive date. A renumbered payment can use either actual form.
            if (byRow != null && source['cardId'] == sourceId) {
              final form = _recordKey(source, number: knownNumbers[index]);
              final prior = byRow.putIfAbsent(sourceKey, () => form);
              if (prior != form && (prior == key || form == key)) {
                alternate = prior == key ? form : prior;
              }
            }
            final observed = bySource[sourceKey] ??= {};
            observed.update(
              tuReaderText(source['applicationNumber']),
              (prior) => prior == index ? index : null,
              ifAbsent: () => index,
            );
          }
        }
        if (alternate == null) {
          (existing[key] ??= []).add(index);
        } else {
          mixedDates.add((key, alternate, index));
        }
      }
      // Match single-form occurrences first so a dated row does not consume
      // the only occurrence that can also account for an undated row.
      for (final (key, alternate, index) in mixedDates) {
        (existing[key] ??= []).add(index);
        (existing[alternate] ??= []).add(index);
      }
      // Reserve exact row identities first. A card number may be absent in
      // one export, but a different known number must never reuse that row.
      final exact = Map<TuReaderFields, int>.identity();
      final reserved = <int>{};
      for (final row in card.records) {
        final source = tuReaderOriginals(row).single;
        final number = tuReaderText(source['applicationNumber']);
        (incoming[_recordKey(source, number: number)] ??= []).add(row);
        if (bySource.isEmpty) continue;
        final observed = bySource[_sourceRowKey(source)];
        if (observed == null) continue;
        // Once two numbered cards disagree, only a previously observed
        // version (including a blank one) can still locate its original row.
        final index = observed.containsKey(number)
            ? observed[number]
            : observed.values.toSet().singleOrNull;
        if (index == null) continue;
        final previousNumber = knownNumbers[index];
        if (number != null &&
            previousNumber != null &&
            number != previousNumber) {
          continue;
        }
        if (reserved.add(index)) exact[row] = index;
      }
      // Archive rows keep their multiplicity even when a file contains
      // two transactions with identical bytes and resolved dates.
      for (final group in incoming.entries) {
        final available = (existing[group.key] ?? const <int>[])
            .where((index) => !reserved.contains(index))
            .iterator;
        for (final row in group.value) {
          final previousIndex =
              exact[row] ?? (available.moveNext() ? available.current : null);
          // An occurrence indexed by both date forms is still only one payment.
          if (mixedDates.isNotEmpty && previousIndex != null) {
            reserved.add(previousIndex);
          }
          final old = previousIndex == null ? null : rows[previousIndex];
          final originals = {
            for (final source in [
              if (old != null) ...tuReaderOriginals(old),
              ...tuReaderOriginals(row),
            ])
              jsonEncode(source): source,
          };
          final matched = matchTuReaderLocation({
            ...?old,
            'tu_reader_originals': jsonEncode(originals.values.toList()),
          }, knowledge);
          final next =
              matched['tu_reader_status'] == 'unavailable' && old != null
              ? {...old, 'tu_reader_originals': matched['tu_reader_originals']}
              : matched;
          // With no reference pack, the original row may carry a legacy
          // non-text status. Count it as pending without rewriting that row.
          final status = tuReaderText(next['tu_reader_status']) ?? 'unavailable';
          locations.update(status, (count) => count + 1, ifAbsent: () => 1);
          if (previousIndex == null) {
            rows.add(next);
            added++;
          } else {
            rows[previousIndex] = next;
            if (jsonEncode(next) == jsonEncode(old)) {
              skipped++;
            } else {
              enriched++;
            }
          }
        }
      }
      output.add(
        matchTuReaderCardInfo(
          document.copyWith(
            importedRecords: rows,
            cardExtensions: {
              ...document.cardExtensions,
              'tuReaderDatabase': evidence,
            },
          ),
          knowledge,
        ),
      );
    }
    if (output.isEmpty) {
      throw FormatException(blockedReasons.values.firstOrNull ?? '请选择要导入的卡片');
    }
    return TuReaderImportPlan(
      output,
      expected,
      ArchiveImportResult(
        insertedCards: inserted,
        mergedCards: merged,
        addedRecords: added,
        skippedRecords: skipped,
      ),
      locations,
      rawCount: rawCount,
      enriched: enriched,
      // Every duplicate selection key is blocked, including its first card.
      blockedCards: blockedReasons.length + (cards.length - sourceCount),
      unassignedSources: Set.unmodifiable(unassignedSources),
      existingSourceOwners: Map.unmodifiable(existingSourceOwners),
    );
  }
}

Object? _sourceRowKey(TuReaderFields source) {
  final data = source['data'] as Map;
  final app = data['app_id'];
  final row = data['row_id'];
  if (app is! int || row is! int) return null;
  return (
    source['cardId'],
    row,
    _recordKey(source, number: null, sameSourceRow: true),
  );
}

Object _recordKey(
  TuReaderFields source, {
  required String? number,
  bool sameSourceRow = false,
}) {
  final data = source['data'] as Map;
  final key = tuReaderWalletKey(source);
  if (key == null) return jsonEncode(source);
  final (aid, sfi, hex) = key;
  return (
    aid,
    number,
    number == null ? data['app_id'] : null,
    sfi,
    hex,
    sameSourceRow ? tuReaderSourceDay(source) : data['resolved_date'],
  );
}

CardArchiveDocument _newDocument(String id, TuReaderCard card) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return CardArchiveDocument(
    card: SavedCard(
      id: id,
      cardFingerprint: id,
      cardType: CardTypes.importedTuReader,
      officialName: card.name,
      identificationSource: 'tu_reader',
      createdAt: now,
      updatedAt: now,
    ),
    batches: const [],
    fieldObservationTimes: const {},
  );
}
