import 'dart:convert';

import '../../../protocols/octopus/octopus_balance.dart';
import '../../../protocols/octopus/octopus_balance_reader.dart';
import '../../../protocols/transit/local/cards/macau_pass_card.dart';
import '../../transit_analysis/balance_interpretation.dart';
import '../data/app_database.dart';
import 'card_session_snapshot.dart';
import 'card_types.dart';

/// Exact capture evidence plus the time at which it supplied the retained
/// balance. Payload deduplication may leave the batch's original time earlier.
class ArchiveBalanceSource {
  final String payloadJson;
  final int observedAt;
  final String? batchId;

  const ArchiveBalanceSource({
    required this.payloadJson,
    required this.observedAt,
    this.batchId,
  });

  CardSessionSnapshot? get snapshot => CardSessionSnapshot.decode(payloadJson);

  static ArchiveBalanceSource? fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['version'] != 1 ||
        value['payloadJson'] is! String ||
        value['observedAt'] is! int ||
        (value['batchId'] != null && value['batchId'] is! String)) {
      return null;
    }
    final source = ArchiveBalanceSource(
      payloadJson: value['payloadJson'] as String,
      observedAt: value['observedAt'] as int,
      batchId: value['batchId'] as String?,
    );
    return snapshotObservesBalance(source.snapshot) ? source : null;
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'payloadJson': payloadJson,
    'observedAt': observedAt,
    'batchId': batchId,
  };
}

Map<String, dynamic>? _balanceObservation(CardSessionSnapshot? snapshot) {
  final values = snapshot?.extensions['observations'];
  return snapshot?.context.observedFields['balanceFen'] == true &&
          values is Map<String, dynamic> &&
          values['balanceFen'] is int
      ? values
      : null;
}

bool snapshotObservesBalance(CardSessionSnapshot? snapshot) =>
    _balanceObservation(snapshot) != null;

bool snapshotBalanceMatches(SavedCard card, CardSessionSnapshot? snapshot) {
  final values = _balanceObservation(snapshot);
  return values != null &&
      values['balanceFen'] == card.balanceFen &&
      values['currencyCode'] == card.currencyCode;
}

/// A source link is added only to a supported partial envelope. Its current
/// observations remain null; no historical raw capture is rewritten.
String withRetainedBalanceSource(String payload, ArchiveBalanceSource? source) {
  final decoded = CardSessionSnapshot.decodeResult(payload);
  if (decoded.formatVersion != 3 ||
      decoded.status != SnapshotDecodeStatus.supported ||
      snapshotObservesBalance(decoded.snapshot)) {
    return payload;
  }
  final json = {...decoded.snapshot!.extensions};
  if (source == null) {
    if (!json.containsKey('retainedBalanceSource')) return payload;
    json.remove('retainedBalanceSource');
  } else {
    json['retainedBalanceSource'] = source.toJson();
  }
  return jsonEncode(json);
}

/// A later balance observation can update just the link in the card
/// summary. Both capture envelopes must already exist, and rebuilding the
/// link must reproduce the exact summary, including all unknown fields.
bool isDerivedBalanceSummary(
  SavedCard card,
  List<CardReadBatch> batches, {
  int? balanceObservedAt,
}) {
  final raw = card.sessionDataJson;
  final at = card.lastReadAt;
  if (raw == null || at == null || !raw.contains('"retainedBalanceSource"')) {
    return false;
  }
  final latest = CardSessionSnapshot.decode(raw);
  if (latest == null) return false;
  final attempt = latest.extensions['captureAttemptId'];
  if (latest.extensions.containsKey('captureAttemptId') &&
      (attempt is! String || attempt.isEmpty)) {
    return false;
  }
  final source = ArchiveBalanceSource.fromJson(
    latest.extensions['retainedBalanceSource'],
  );
  if (source == null ||
      source.observedAt > at ||
      (balanceObservedAt != null && source.observedAt != balanceObservedAt) ||
      !snapshotBalanceMatches(card, source.snapshot) ||
      !batches.any(
        (b) =>
            b.id == source.batchId &&
            b.readAt <= source.observedAt &&
            b.payloadJson == source.payloadJson,
      )) {
    return false;
  }
  return batches.any(
    (b) =>
        // Without an attempt ID an older snapshot must match the exact
        // capture time. Only an identified replay can reuse an earlier batch.
        (b.readAt == at || (attempt != null && b.readAt < at)) &&
        b.payloadJson != raw &&
        withRetainedBalanceSource(b.payloadJson, source) == raw,
  );
}

CardSessionSnapshot? retainedBalanceSnapshot(
  SavedCard card,
  CardSessionSnapshot? latest,
) {
  if (snapshotBalanceMatches(card, latest) || card.balanceFen == null) {
    return latest;
  }
  // An explicit but inconsistent current observation must never fall through
  // to an older, coincidentally equal interpretation.
  if (snapshotObservesBalance(latest)) return null;
  final retained = ArchiveBalanceSource.fromJson(
    latest?.extensions['retainedBalanceSource'],
  )?.snapshot;
  return snapshotBalanceMatches(card, retained) ? retained : null;
}

/// An interpretation belongs to the capture that produced the retained
/// scalar amount. A later partial session cannot relabel that amount.
BalanceInterpretation? capturedBalanceInterpretation(
  SavedCard card,
  CardSessionSnapshot? snapshot,
) {
  return _checkedInterpretation(
    retainedBalanceSnapshot(card, snapshot),
    card.balanceFen,
    card.currencyCode,
  );
}

/// The recovered expert view belongs to one read. Never substitute the
/// account balance, a retained balance source or a later archive batch.
BalanceInterpretation? recoveredTuBalanceInterpretation(
  CardSessionSnapshot? snapshot,
) {
  final amount = snapshot?.recordProvenance['tuBalanceFen'];
  if (snapshot == null ||
      amount is! int ||
      snapshot.context.observedFields['balanceFen'] != true ||
      snapshot.context.minorUnitDigits != 2) {
    return null;
  }
  return _checkedInterpretation(
    snapshot,
    amount,
    snapshot.context.currencyCode,
  );
}

BalanceInterpretation? _checkedInterpretation(
  CardSessionSnapshot? snapshot,
  int? amount,
  String? currency,
) {
  final raw = snapshot?.context.extensions['balanceInterpretation'];
  if (raw is! Map<String, dynamic>) return null;
  final interpretation = BalanceInterpretation.fromJson(raw);
  if (interpretation.observedAmountMinor != amount ||
      interpretation.parserId != snapshot!.context.systemId ||
      interpretation.selectedAidHex.toUpperCase() !=
          (snapshot.context.applicationId ?? '').toUpperCase() ||
      (snapshot.recordProvenance.containsKey('rawApplicationSerial') &&
          interpretation.rawApplicationSerial !=
              snapshot.recordProvenance['rawApplicationSerial']) ||
      (interpretation.semantics != BalanceSemantics.unknown &&
          interpretation.observedCurrency != currency)) {
    return null;
  }
  return interpretation;
}

/// Old Macau wallet captures stored the unsigned counter under the same
/// scalar name as the corrected minor-unit value. Use its owning capture.
String? archivedMacauBalanceText(SavedCard card, CardSessionSnapshot? source) {
  if (card.balanceFen == null) return null;
  final wallet = source?.extensions['macauPass'];
  if (wallet is! Map || wallet['balance'] != card.balanceFen) return '余额未知';
  final minor = MacauPassCard.capturedBalanceMinor(
    card.balanceFen!,
    wallet['version'],
  );
  return minor == null
      ? '余额未知'
      : const ArchiveContext(
          currencyCode: 'MOP',
          minorUnitDigits: 2,
        ).formatAmount(minor);
}

/// Legacy numbers remain untouched. Product identity only prevents the old
/// scalar from being presented as a verified HKD account balance.
bool isOctopusArchiveCard(SavedCard card) {
  if (card.cardType == CardTypes.octopusTunion) return true;
  if (card.cardType != CardTypes.chinaTunion) return false;
  final serial = card.cardNumber;
  return serial != null &&
      RegExp(r'^[0-9]{8,20}$').hasMatch(serial) &&
      serial
          .replaceFirst(RegExp(r'^0+'), '')
          .startsWith(BalanceInterpretation.octopusPrefix);
}

const unknownHistoricalOctopusBalance = '港币余额未读取（历史金额口径待核验）';

CardSessionSnapshot? _octopusSource(
  SavedCard card,
  CardSessionSnapshot? latest,
) => latest?.extensions['octopusPurse'] != null
    ? latest
    : retainedBalanceSnapshot(card, latest);

/// Prefer the FeliCa observation from this read, including a partial read
/// with an unknown issue type. Fall back only to the source of a retained balance.
OctopusPurseValue? _archivedOctopusPurse(
  SavedCard card,
  CardSessionSnapshot? latest,
) {
  final standalone = card.cardType == CardTypes.octopus;
  if (!standalone && !isOctopusArchiveCard(card)) return null;
  if (standalone && latest?.extensions['octopusPurse'] == null) {
    final block = _legacyOctopusBlock(card, latest);
    if (block != null) return block;
  }
  final snapshot = _octopusSource(card, latest);
  final entry = snapshot?.extensions['octopusPurse'];
  if (entry is! Map) {
    return standalone ? _legacyOctopusBlock(card, snapshot) : null;
  }
  final idm = entry['idm'];
  if (standalone &&
      card.cardFingerprint.toUpperCase() !=
          'felica:octopus:idm:$idm'.toUpperCase()) {
    return null;
  }
  if (entry['version'] == null && entry.containsKey('format')) {
    if (hasBlankOctopusPurse(snapshot)) return null;
    final purse = _capturedOctopusRaw(entry);
    if (purse == null) return null;
    return standalone ? purse : purse.withIssueType(OctopusIssueType.sold);
  }
  return capturedOctopusPurse(snapshot);
}

/// Older single-system captures may contain the read block without a
/// normalized purse. Only a complete block belonging to this card is usable.
OctopusPurseValue? _legacyOctopusBlock(
  SavedCard card,
  CardSessionSnapshot? snapshot,
) {
  final block = _capturedOctopusBlock(_octopusSystem(snapshot));
  if (block == null ||
      card.cardFingerprint.toUpperCase() != 'FELICA:OCTOPUS:IDM:${block.idm}' ||
      OctopusBalanceReader.isBlankBalanceBlock(block.bytes)) {
    return null;
  }
  return OctopusBalanceReader.decodeBalanceBlock(block.bytes);
}

Map? _octopusSystem(CardSessionSnapshot? snapshot) =>
    switch (snapshot?.extensions['felicaSystems']) {
      {'8008': final Map system} => system,
      _ => null,
    };

({String idm, List<int> bytes})? _capturedOctopusBlock(Map? system) {
  if (system == null || system['idm'] is! String) return null;
  final idm = (system['idm'] as String).replaceAll(' ', '').toUpperCase();
  if (!OctopusBalanceReader.isValidIdm(idm)) return null;
  final blocks = system['rawBlocks'];
  if (blocks is! List) return null;
  final block = blocks
      .whereType<Map>()
      .where((b) => b['label'] == '0117 / 0' && b['error'] == null)
      .singleOrNull;
  final bytes = block?['bytes'];
  if (bytes is! List ||
      bytes.length != OctopusBalanceReader.blockSize ||
      !bytes.every((b) => b is int && b >= 0 && b <= 255)) {
    return null;
  }
  return (idm: idm, bytes: bytes.cast<int>());
}

/// Older captures normalized an all-00 or all-FF block as an amount. Only
/// reject it when the full block from this purse confirms the fill pattern.
bool hasBlankOctopusPurse(CardSessionSnapshot? snapshot) =>
    switch (snapshot?.extensions['octopusPurse']) {
      {'idm': final String idm, 'raw': final int raw} =>
        hasBlankOctopusBalanceBlock(
          _octopusSystem(snapshot),
          idm: idm,
          raw: raw,
        ),
      _ => false,
    };

/// A secondary 8008 wallet can have its own 0117 block without a top-level purse.
bool hasBlankOctopusBalanceBlock(
  Map? system, {
  required String idm,
  required int raw,
}) {
  if (raw != 0 && raw != 0xFFFFFFFF) return false;
  final block = _capturedOctopusBlock(system);
  return block != null &&
      block.idm == idm &&
      block.bytes.first == (raw & 0xFF) &&
      OctopusBalanceReader.isBlankBalanceBlock(block.bytes);
}

OctopusPurseValue? _capturedOctopusRaw(Map entry) {
  final raw = entry['raw'];
  final idm = entry['idm'];
  if (raw is! int ||
      raw < 0 ||
      raw > 0xFFFFFFFF ||
      idm is! String ||
      !OctopusBalanceReader.isValidIdm(idm)) {
    return null;
  }
  return OctopusPurseValue(raw);
}

/// A v2 capture records the issue class alongside its IDm and raw purse.
OctopusPurseValue? capturedOctopusPurse(CardSessionSnapshot? snapshot) {
  final entry = snapshot?.extensions['octopusPurse'];
  if (entry is! Map || entry['version'] != 2) return null;
  final purse = _capturedOctopusRaw(entry);
  if (purse == null || hasBlankOctopusPurse(snapshot)) return null;
  final type = OctopusIssueType.values
      .where((type) => type.name == entry['issueType'])
      .singleOrNull;
  if (type == null) return null;
  final classified = purse.withIssueType(type);
  return entry['amountMinor'] == classified.balanceMinor &&
          entry['reserveMinor'] == classified.reserveMinor
      ? classified
      : null;
}

int? archivedOctopusInclusiveBalanceMinor(
  SavedCard card,
  CardSessionSnapshot? latest,
) => _archivedOctopusPurse(card, latest)?.includingReserveMinor;

String? archivedOctopusNetBalanceText(
  SavedCard card,
  CardSessionSnapshot? latest,
) {
  final purse = _archivedOctopusPurse(card, latest);
  if (purse == null) {
    if ((card.cardType == CardTypes.octopus || isOctopusArchiveCard(card)) &&
        hasBlankOctopusPurse(_octopusSource(card, latest))) {
      return '港币余额未读取';
    }
    return null;
  }
  final net = purse.balanceMinor;
  return net == null
      ? '港币净余额未知（额度未确认）'
      : const ArchiveContext(
          currencyCode: 'HKD',
          minorUnitDigits: 2,
        ).formatAmount(net).replaceFirst('HK\$ ', 'HK\$');
}
