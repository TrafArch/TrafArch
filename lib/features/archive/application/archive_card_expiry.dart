import '../../../protocols/transit/card_parser.dart';
import '../../../protocols/transit/local/local_hex.dart';
import '../../../protocols/transit/tunion/tunion_models.dart';
import '../../../protocols/transit/tunion/tunion_reader.dart';
import '../domain/card_session_snapshot.dart';

/// Resolve the primary card's calendar date within a single captured read.
DateTime? capturedCardExpiryDate(CardSessionSnapshot? snapshot) {
  if (snapshot == null) return null;
  if (snapshot.extensions.containsKey('cardExpiryDate')) {
    return parseCardExpiryDate(snapshot.extensions['cardExpiryDate']);
  }
  final system = snapshot.context.systemId;
  if (system == CardParserIds.cityUnion) {
    return capturedCityUnionExpiryDate(
      snapshot.rawEvidence.where(
        (row) => row['kind'] == 'cu_file' && row['parserId'] == system,
      ),
    );
  }

  final serial = snapshot.recordProvenance['rawApplicationSerial'];
  if (CardParserIds.isTUnionFamily(system)) {
    final info = capturedTUnionPublicInfo(snapshot);
    if (serial != null && serial != info?.applicationSerial) return null;
    return info?.expireDate;
  }
  final evidence = snapshot.extensions['applicationEvidence'];
  if (evidence is! List) return null;
  final confirmed = evidence.whereType<Map>().where(
    (a) => a['confirmed'] == true,
  );

  // Generic local-card archives stored the primary wallet's raw serial even
  // when several local applications supplied their own, different dates.
  if (serial is! String || serial.isEmpty) return null;
  final wallets = confirmed.where(
    (a) => switch (system) {
      CardParserIds.beijingBmac => a['appId'] == 'df1001',
      CardParserIds.lingnanTong =>
        a['appId'] == 'lingnan_appy' || a['appId'] == 'lingnan',
      CardParserIds.localCard => true,
      _ => false,
    },
  );
  final primary = wallets
      .map((a) => a['payload'])
      .whereType<Map>()
      .where((p) => p['kind'] == 'read_result' && p['cardNumber'] == serial)
      .singleOrNull;
  return parseCardExpiryDate(primary?['expiryDate']);
}

/// Only the confirmed TU application's own public file can identify its issuer.
TUnionCardInfo? capturedTUnionPublicInfo(CardSessionSnapshot snapshot) {
  final evidence = snapshot.extensions['applicationEvidence'];
  if (evidence is! List) return null;
  final tu = evidence
      .whereType<Map>()
      .where((a) => a['confirmed'] == true && a['appId'] == 'tu')
      .singleOrNull;
  final observations = tu?['observations'];
  if (observations is! Map) return null;
  var public = _bytes(observations['SFI 0x15']);
  if (public == null || public.every((b) => b == 0 || b == 0xFF)) {
    final fci = _bytes(observations['SELECT FCI']);
    if (fci == null) return null;
    public = CommonUnitTu.extractFciDiscretionary(fci);
  }
  return CommonUnitTu.decodeCardInfo(public, null, null);
}

List<int>? _bytes(Object? hex) =>
    hex is String && RegExp(r'^(?:[0-9A-Fa-f]{2})+$').hasMatch(hex)
    ? LocalHex.hexToBytes(hex)
    : null;

/// Project the date already decoded from the CU public application file.
DateTime? capturedCityUnionExpiryDate(Iterable<Map> files) {
  final public = files.where((row) => row['sfi'] == '0x15').singleOrNull;
  return parseCardExpiryDate(public?['applicationExpiryDate']);
}

/// Accept the ISO date or timestamp emitted by capture writers. A card
/// expires on a civil day regardless of the device reading the archive.
DateTime? parseCardExpiryDate(Object? value) {
  if (value is! String ||
      !RegExp(r'^\d{4}-\d{2}-\d{2}(?:T|$)').hasMatch(value) ||
      DateTime.tryParse(value) == null) {
    return null;
  }
  final original = value.substring(0, 10);
  final day = DateTime.tryParse(original);
  return day != null &&
          day.year > 0 &&
          day.toIso8601String().startsWith('${original}T')
      ? day
      : null;
}
