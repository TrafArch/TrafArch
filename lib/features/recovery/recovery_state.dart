import 'dart:convert';

import '../../protocols/transit/card_parser.dart';
import '../../protocols/transit/multiapp/application_evidence.dart';
import '../../protocols/transit/tunion/tunion_models.dart';
import '../archive/application/archive_card_expiry.dart';
import '../archive/domain/captured_archive_time.dart';
import '../archive/domain/card_archive_identity.dart';
import '../archive/domain/card_fingerprint.dart';
import '../archive/domain/card_session_snapshot.dart';
import '../archive/domain/card_types.dart';
import '../archive/domain/pending_card_save.dart';

/// Temporary continuation data. Captured JSON is never reparsed by a protocol
/// reader, migrated, imported, or silently committed to the card archive.
class RecoveryCapture {
  const RecoveryCapture({
    required this.readAt,
    required this.summary,
    required this.frames,
    this.pending,
    this.snapshotJson,
    this.canSave = false,
    this.interrupted = false,
    this.saveDisposition,
    this.savedBatchId,
  });
  final DateTime readAt;
  final Map<String, Object?> summary;
  final List<Map<String, dynamic>> frames;
  final PendingCardSave? pending;
  final String? snapshotJson;
  final bool canSave;
  final bool interrupted;
  final CaptureSaveDisposition? saveDisposition;
  final String? savedBatchId;

  List<ApplicationEvidence> applications(CardSessionSnapshot? snapshot) {
    return ApplicationEvidence.parseList(
      snapshot?.extensions['applicationEvidence'] ?? summary['applications'],
    );
  }

  RecoveryCapture withoutPendingSave(
    CaptureSaveDisposition disposition, {
    String? savedBatchId,
  }) => RecoveryCapture(
    readAt: readAt,
    summary: summary,
    frames: frames,
    pending: pending,
    snapshotJson: snapshotJson,
    interrupted: interrupted,
    saveDisposition: disposition,
    savedBatchId: savedBatchId,
  );

  Map<String, Object?> toJson() => {
    'readAt': readAt.toUtc().toIso8601String(),
    'summary': summary,
    'frames': frames,
    'snapshotJson': snapshotJson,
    'interrupted': interrupted,
    'canSave': canSave,
    if (saveDisposition != null) 'saveDisposition': saveDisposition!.name,
    if (savedBatchId != null) 'savedBatchId': savedBatchId,
    if (pending case final item?)
      'pending': {
        'id': item.pendingSaveId,
        'fingerprint': item.fingerprint,
        'cardNumber': item.cardNumber,
        'balanceFen': item.balanceFen,
        'currencyCode': item.currencyCode,
        'transactionCount': item.transactionCount,
        'readAt': item.readAt?.toUtc().toIso8601String(),
        // Explicitly distinguish a shared snapshot from a legacy capture
        // that never had one. Keep unequal copies to detect conflicts.
        if (item.sessionDataJson != null &&
            item.sessionDataJson == snapshotJson)
          'usesSharedSnapshot': true
        else if (item.sessionDataJson != null)
          'snapshot': item.sessionDataJson,
        'identity': {
          'cardType': item.identity.cardType,
          'officialName': item.identity.officialName,
          'issuerName': item.identity.issuerName,
          'cityName': item.identity.cityName,
          'source': item.identity.identificationSource,
          'confidence': item.identity.confidence,
        },
      },
  };

  factory RecoveryCapture.fromJson(Map<String, dynamic> json) {
    final p = json['pending'] as Map<String, dynamic>?;
    final display = json['snapshotJson'] as String?;
    final queued = p?['snapshot'] as String?;
    if (display != null && queued != null && display != queued) {
      throw const FormatException('Mismatched recovery capture');
    }
    final snapshot = display ?? queued;
    if (snapshot == null && p?['usesSharedSnapshot'] == true) {
      throw const FormatException('Missing shared recovery snapshot');
    }
    final decoded = snapshot == null
        ? null
        : CardSessionSnapshot.decode(snapshot);
    if (snapshot != null && decoded == null) {
      throw const FormatException('Invalid recovery snapshot');
    }
    final readAt = tryParseArchiveReadTime(json['readAt']);
    final identity = p?['identity'] as Map<String, dynamic>?;
    final pending = p == null || identity == null
        ? null
        : PendingCardSave(
            pendingSaveId: p['id'] as String,
            fingerprint: p['fingerprint'] as String,
            // Older pending entries can omit their own timestamp. The
            // checkpoint still records the read, so confirmation time must
            // never make this capture newer than a later wallet observation.
            readAt: tryParseArchiveReadTime(p['readAt']) ?? readAt,
            cardNumber: p['cardNumber'] as String?,
            balanceFen: p['balanceFen'] as int?,
            currencyCode: p['currencyCode'] as String?,
            transactionCount: p['transactionCount'] as int?,
            sessionDataJson: snapshot,
            identity: CardArchiveIdentity(
              cardType: identity['cardType'] as String,
              officialName: identity['officialName'] as String?,
              issuerName: identity['issuerName'] as String?,
              cityName: identity['cityName'] as String?,
              identificationSource: identity['source'] as String,
              confidence: (identity['confidence'] as num?)?.toDouble(),
            ),
          );
    final captureTime = readAt ?? pending?.readAt;
    if (captureTime == null) {
      throw const FormatException('Invalid recovery read time');
    }
    // A pending entry is also the key used to find the matching wallet card.
    // Keep the captured evidence, but never attach a conflicting entry to it.
    final attempt = decoded?.extensions['captureAttemptId'];
    final matchingPending =
        pending != null &&
            pending.readAt?.isAtSameMomentAs(captureTime) == true &&
            (attempt == null || attempt == pending.pendingSaveId) &&
            _matchesCapturedIdentity(pending, decoded)
        ? pending
        : null;
    final disposition = CaptureSaveDisposition.values
        .where((value) => value.name == json['saveDisposition'])
        .firstOrNull;
    // The summary and frame list are auxiliary views of a verified snapshot.
    // Neither participates in the archive write. Keep valid frames in order,
    // without relaxing the checks on a standalone legacy capture.
    final summary = json['summary'];
    final source = json['frames'];
    final frames = [
      if (source is List)
        for (final frame in source.whereType<Map<String, dynamic>>())
          Map<String, dynamic>.of(frame),
    ];
    if (snapshot == null &&
        (summary is! Map || source is! List || source.length != frames.length)) {
      throw const FormatException('Invalid recovery evidence');
    }
    return RecoveryCapture(
      readAt: captureTime,
      summary: summary is Map ? Map<String, Object?>.from(summary) : const {},
      frames: frames,
      snapshotJson: snapshot,
      pending: matchingPending,
      canSave:
          json['canSave'] == true &&
          disposition == null &&
          matchingPending != null &&
          json['interrupted'] != true,
      interrupted: json['interrupted'] == true,
      saveDisposition: disposition,
      savedBatchId: switch (json['savedBatchId']) {
        final String id when id.isNotEmpty => id,
        _ => null,
      },
    );
  }

  // Some older snapshots have only one of these two identity fields.
  static Set<String> _octopusIdms(CardSessionSnapshot snapshot) {
    final fields = snapshot.extensions;
    String normalize(String idm) => idm.replaceAll(' ', '').toUpperCase();
    return {
      if (fields['felicaSystems'] case {'8008': {'idm': final String idm}})
        normalize(idm),
      if (fields['octopusPurse'] case {'idm': final String idm}) normalize(idm),
    };
  }

  static bool hasConflictingOctopusIds(CardSessionSnapshot? snapshot) =>
      snapshot != null && _octopusIdms(snapshot).length > 1;

  static bool _matchesTransitFingerprint(
    String fingerprint,
    CardSessionSnapshot snapshot,
  ) {
    final system = snapshot.context.systemId;
    final aid = snapshot.context.applicationId
        ?.replaceAll(' ', '')
        .toUpperCase();
    final legacyDual =
        system == CardParserIds.shanghaiTunion ||
        system == CardParserIds.harbinTunion;
    // If the issuer was not captured we can only check the namespace and
    // serial. An explicitly empty issuer, however, must match the empty key.
    bool matches(String family, String? number, String? issuer, bool known) {
      final parts = fingerprint.split(':');
      return parts.length == 3 &&
          fingerprint ==
              CardFingerprint.build(
                system: family,
                issuerId: known ? issuer : parts[1],
                cardNumber: number,
              );
    }

    if (system != null && CardParserIds.isLocalWalletPrimary(system)) {
      // Local applications keep their original number, including leading
      // zeroes. The printed number and other wallets can be different.
      final wallet = switch (system) {
        CardParserIds.beijingBmac => snapshot.extensions['beijingBmac'],
        CardParserIds.lingnanTong => snapshot.extensions['lingnanTong'],
        _ =>
          snapshot.extensions['macauPass'] ??
              snapshot.extensions['localCardTrips'],
      };
      final raw = snapshot.recordProvenance['rawApplicationSerial'];
      final number = wallet is Map ? wallet['cardNumber'] : null;
      final serial = raw is String && raw.isNotEmpty ? raw : number;
      if (serial is! String || serial.isEmpty) return true;
      if (number is String && number.isNotEmpty && number != serial) {
        return false;
      }
      if (system != CardParserIds.lingnanTong) {
        return matches(system, serial, null, true);
      }
      final issuer = wallet is Map ? wallet['issuerCode'] : null;
      if (issuer != null && issuer is! String) return false;
      return matches(
        system,
        serial,
        issuer as String?,
        wallet is Map && wallet.containsKey('issuerCode'),
      );
    }
    if (system == CardParserIds.cityUnion ||
        (legacyDual && aid == 'A00000000386980701')) {
      // CU display numbers can differ from the original serial bytes.
      for (final file in snapshot.rawEvidence) {
        if (file['kind'] != 'cu_file' ||
            file['parserId'] != system ||
            file['sfi'] != '0x15') {
          continue;
        }
        final fields = file['fields'];
        if (fields is! List) continue;
        final serial = fields
            .whereType<Map>()
            .where((f) => f['key'] == 'applicationSerialNumber')
            .singleOrNull?['rawHex'];
        if (serial is! String) continue;
        final issuer = file['issuerCode'];
        if (issuer != null && issuer is! String) return false;
        return matches(
          CardParserIds.cityUnion,
          serial,
          issuer as String?,
          file.containsKey('issuerCode'),
        );
      }
    } else if (CardParserIds.isTUnionFamily(system)) {
      final raw = snapshot.recordProvenance['rawApplicationSerial'];
      final info = capturedTUnionPublicInfo(snapshot);
      final serial = raw is String && raw.isNotEmpty
          ? raw
          : info?.applicationSerial;
      if (serial == null) return true;
      if (info?.applicationSerial case final String observed
          when observed != serial) {
        return false;
      }
      return matches(
        CardParserIds.tunion,
        TUnionCardInfo(applicationSerial: serial).displayCardNumber,
        info?.issuerId,
        info?.applicationSerial != null,
      );
    }
    return true;
  }

  // Only compare a primary wallet's own frozen identity. A dual application
  // TU capture may include the Octopus purse without using its IDm as a key.
  static bool _matchesCapturedIdentity(
    PendingCardSave item,
    CardSessionSnapshot? snapshot,
  ) {
    if (snapshot == null) return true;
    final fields = snapshot.extensions;
    switch (snapshot.context.systemId) {
      case 'felica_suica':
        if (fields['suica'] case {'version': 1, 'idm': final String idm}) {
          return item.identity.cardType == CardTypes.suica &&
              !CardFingerprint.isPlaceholderIdm(idm) &&
              item.fingerprint == CardFingerprint.buildSuica(idm);
        }
      case 'felica_amusement_ic':
        if (fields['amusementIc'] case {
          'version': 1,
          'data': {'accessCode': final String code},
        }) {
          return item.identity.cardType == CardTypes.amusementIc &&
              item.fingerprint == CardFingerprint.buildAmusementIc(code);
        }
      case 'felica_octopus':
        final ids = _octopusIdms(snapshot);
        if (ids.isNotEmpty) {
          final hex = ids.singleOrNull;
          return item.identity.cardType == CardTypes.octopus &&
              hex != null &&
              !CardFingerprint.isPlaceholderIdm(hex) &&
              item.fingerprint == 'felica:octopus:idm:$hex';
        }
    }
    // Older checkpoints may have no application identity section.
    return _matchesTransitFingerprint(item.fingerprint, snapshot);
  }
}

class RecoveryState {
  const RecoveryState({
    required this.savedAt,
    required this.tab,
    this.route,
    this.capture,
    this.captureRejected = false,
    this.pendingRejected = false,
    this.qrBytes,
    this.qrCapturedAt,
    this.filters = const {},
  });
  static const maxBytes = 8 * 1024 * 1024;
  static const maxAge = Duration(hours: 24);
  final DateTime savedAt;
  final int tab;
  final String? route;
  final RecoveryCapture? capture;
  // Describes this decode only. Do not carry a stale warning into a new file.
  final bool captureRejected;
  final bool pendingRejected;
  final List<int>? qrBytes;
  final DateTime? qrCapturedAt;
  final Map<String, List<String>> filters;

  String encode() {
    final text = jsonEncode({
      'version': 1,
      'savedAt': savedAt.toUtc().toIso8601String(),
      'tab': tab,
      'route': route,
      'capture': capture?.toJson(),
      'qrBytes': qrBytes,
      if (qrBytes != null && qrCapturedAt != null)
        'qrCapturedAt': qrCapturedAt!.toUtc().toIso8601String(),
      'filters': filters,
    });
    if (text.length > maxBytes || utf8.encode(text).length > maxBytes) {
      throw const FormatException('Recovery state too large');
    }
    return text;
  }

  static RecoveryState decode(String text, {DateTime? now}) {
    if (text.length > maxBytes || utf8.encode(text).length > maxBytes) {
      throw const FormatException('Recovery state too large');
    }
    final data = jsonDecode(text) as Map<String, dynamic>;
    if (data['version'] != 1) throw const FormatException('Recovery version');
    // Reject impossible dates before checking the checkpoint lifetime.
    // DateTime.parse alone normalizes e.g. February 30 into March.
    final savedAt = tryParseArchiveReadTime(data['savedAt'])?.toUtc();
    if (savedAt == null) {
      throw const FormatException('Invalid recovery save time');
    }
    final age = (now ?? DateTime.now()).difference(savedAt);
    if (age > maxAge || age < const Duration(minutes: -5)) {
      throw const FormatException('Recovery expired');
    }
    // View preferences are independent of the pending read. Validate whole
    // filter groups now, before a lazy cast can fail while building a page.
    final tab = data['tab'];
    final filters = <String, List<String>>{};
    if (data['filters'] case final Map<String, dynamic> groups) {
      for (final entry in groups.entries) {
        final values = entry.value;
        if (values is List && values.every((item) => item is String)) {
          filters[entry.key] = List<String>.from(values, growable: false);
        }
      }
    }
    // The QR payload is independent of the NFC capture. Never salvage a
    // subset of its bytes, which would present a different code to the user.
    final rawQr = data['qrBytes'];
    final qr =
        rawQr is List && rawQr.every((b) => b is int && b >= 0 && b <= 255)
        ? rawQr.cast<int>()
        : null;
    RecoveryCapture? capture;
    final rawCapture = data['capture'];
    if (rawCapture != null) {
      // The envelope and lifetime have already been checked. Reject a bad
      // card as a whole, without losing an independent QR in the same file.
      try {
        capture = RecoveryCapture.fromJson(rawCapture as Map<String, dynamic>);
      } on FormatException {
        if (qr == null || qr.isEmpty) rethrow;
      } on TypeError {
        if (qr == null || qr.isEmpty) rethrow;
      }
    }
    return RecoveryState(
      savedAt: savedAt,
      tab: tab is int && tab >= 0 && tab <= 3 ? tab : 0,
      route: _restoreRoute(data['route']),
      capture: capture,
      captureRejected: rawCapture != null && capture == null,
      pendingRejected:
          capture != null &&
          !capture.interrupted &&
          capture.saveDisposition == null &&
          capture.pending == null &&
          rawCapture is Map &&
          rawCapture['canSave'] == true,
      qrBytes: qr,
      qrCapturedAt: qr == null
          ? null
          : tryParseArchiveReadTime(data['qrCapturedAt'])?.toUtc(),
      filters: filters,
    );
  }

  static String? _restoreRoute(Object? route) {
    if (route is! String) return null;
    if (route.startsWith('/card/')) {
      try {
        Uri.decodeComponent(route.substring(6));
      } on ArgumentError {
        return null;
      } on FormatException {
        return null;
      }
    }
    return route;
  }
}
