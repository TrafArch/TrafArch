import '../../../protocols/transit/card_parser.dart';
import '../../../protocols/transit/city_union/city_union_reader.dart';
import '../../../protocols/transit/city_union/city_union_models.dart';
import '../../../protocols/transit/city_union/cj_t331_public_info_parser.dart';
import '../../../protocols/transit/local/cards/lingnan_tong.dart';
import '../../../protocols/transit/local/cards/shenzhentong.dart';
import '../../../protocols/transit/multiapp/application_evidence.dart';
import '../../../protocols/transit/tunion/tunion_models.dart';
import '../../../protocols/transit/tunion/tunion_reader.dart';
import '../../reference_data/data/tunion_knowledge_base.dart';
import '../../transit_analysis/balance_interpretation.dart';
import '../../transit_analysis/tunion_card_identifier.dart';
import '../data/tu_reader_backup.dart';
import '../domain/card_archive_document.dart';
import '../domain/card_archive_identity.dart';
import '../domain/card_fingerprint.dart';
import '../domain/card_types.dart';
import 'card_identification_service.dart';

const _projection = 'tuReaderCardInfo';
// Rebuild only the fields owned by this decoder. Other app-specific fields
// can come from newer backup versions and must survive a reference refresh.
const _applicationFields = {
  'sourceCardId',
  'appId',
  'aid',
  'protocol',
  'cardType',
  'applicationName',
  'cardNumber',
  'serial',
  'issuerCode',
  'cityCode',
  'effectiveDate',
  'expiryDate',
  'applicationVersion',
  'interop',
  'balanceFen',
  ...tuReaderReferenceFields,
};
const tuReaderReferenceFields = {
  'officialName',
  'cityName',
  'issuerName',
  'identificationSource',
  'referenceVersion',
  'referenceHash',
};
const _ticlAid = '5041592E5449434C';
const _cashAid = 'A000000632010106';
const _sztAid = '5041592E535A54'; // PAY.SZT

List<TuReaderFields> _applicationRows(TuReaderFields extensions) {
  final rows = extensions[_projection];
  return rows is List ? rows.whereType<TuReaderFields>().toList() : const [];
}

Set<(String, int, String)> tuReaderApplicationKeys(TuReaderFields extensions) =>
    {
      for (final snapshot in tuReaderStoredCards(extensions))
        if (snapshot case {
          'card': {'card_id': final String id},
          'apps': final List apps,
        })
          for (final app in apps.whereType<TuReaderFields>())
            if ((app['app_id'], tuReaderHex(app['selected_aid'])) case (
              final int appId,
              final String aid,
            ))
              (id, appId, aid),
    };

bool _hasExtensions(TuReaderFields row) =>
    row.keys.any((key) => !_applicationFields.contains(key));

List<TuReaderFields> tuReaderMatchedApplications(TuReaderFields extensions) {
  final rows = _applicationRows(extensions);
  if (extensions['tuReaderDatabase'] is! Map || !rows.any(_hasExtensions)) {
    return rows;
  }
  final active = tuReaderApplicationKeys(extensions);
  return [
    for (final row in rows)
      if (active.contains((row['sourceCardId'], row['appId'], row['aid']))) row,
  ];
}

Set<String> tuReaderApplicationBrands(TuReaderFields extensions) => {
  for (final snapshot in tuReaderStoredCards(extensions))
    if (snapshot['apps'] case final List apps)
      for (final app in apps.whereType<TuReaderFields>())
        ?_applicationBrand(tuReaderHex(app['selected_aid'])),
};

String? _applicationBrand(String? aid) => switch (aid) {
  tuReaderAppyAid || _ticlAid => 'lingnan',
  _sztAid => 'shenzhen',
  _ => tuReaderProtocolForAid(aid)?.toLowerCase(),
};

typedef _WalletKey = (Object?, Object?, String);

// SQLite application IDs can be reused. A missing number alone does not
// invalidate an earlier balance, but two known numbers cannot share one.
Map<_WalletKey, TuReaderFields> _walletNumberConflicts(
  Iterable<TuReaderFields> snapshots,
) {
  final current = <_WalletKey, TuReaderFields>{};
  final numbers = <_WalletKey, Set<String>>{};
  for (final snapshot in snapshots) {
    final card = snapshot['card'];
    final apps = snapshot['apps'];
    if (card is! Map || apps is! List) continue;
    for (final app in apps.whereType<TuReaderFields>()) {
      final aid = tuReaderHex(app['selected_aid']);
      if (aid == null || _walletFamily(aid) == null) continue;
      final key = (card['card_id'], app['app_id'], aid);
      current[key] = app;
      // A numbered observation without a balance still proves a change of
      // wallet if a later partial read omits its number.
      final number = tuReaderText(app['app_card_number']);
      if (number != null) (numbers[key] ??= {}).add(number);
    }
  }
  current.removeWhere((key, _) => (numbers[key]?.length ?? 0) < 2);
  return current;
}

/// Headline balance from an archived wallet. Keep amounts isolated by AID,
/// including when an archive contains a separate electronic cash application.
int? tuReaderWalletBalanceFen(TuReaderFields extensions) {
  final matched = {
    for (final app in tuReaderMatchedApplications(extensions))
      (app['sourceCardId'], app['appId'], app['aid']): app,
  };
  final latest =
      <
        _WalletKey,
        ({String wallet, bool appDated, int at, Set<int> amounts})
      >{};
  final snapshots = tuReaderStoredCards(extensions, includeHistory: true);
  final conflicts = _walletNumberConflicts(snapshots);
  for (final snapshot in snapshots) {
    final card = snapshot['card'];
    final apps = snapshot['apps'];
    if (card is! Map || apps is! List) continue;
    if (tuReaderText(card['card_type'])?.toUpperCase() == 'OCTOPUS') continue;
    for (final app in apps.whereType<TuReaderFields>()) {
      final aid = tuReaderHex(app['selected_aid']);
      final wallet = _walletFamily(aid);
      if (aid == null || wallet == null) continue;
      final key = (card['card_id'], app['app_id'], aid);
      if (conflicts[key] case final current?) {
        final selected = tuReaderText(current['app_card_number']);
        if (selected == null
            ? !identical(current, app)
            : tuReaderText(app['app_card_number']) != selected) {
          continue;
        }
      }
      final decoded = matched[key];
      final number =
          tuReaderText(decoded?['cardNumber']) ??
          tuReaderText(app['app_card_number']);
      final cardType = tuReaderText(decoded?['cardType']);
      if (wallet == 'tu' &&
          (cardType == CardTypes.octopusTunion ||
              (number
                      ?.replaceFirst(RegExp(r'^0+'), '')
                      .startsWith(BalanceInterpretation.octopusPrefix) ??
                  false))) {
        continue;
      }
      final source = app['balance_fen'];
      final fen =
          _decodeWalletBalance(wallet, _balanceBody(app['balance_resp'])) ??
          (source is int ? source : null);
      if (fen == null) continue;
      // A card-level clock is only a fallback when this wallet has no dated
      // observations. Other applications can advance the card's last read.
      final appAt = app['read_at'];
      final cardAt = card['last_read_at'];
      final appDated = appAt is int && appAt > 0;
      final at = appDated ? appAt : (cardAt is int && cardAt > 0 ? cardAt : 0);
      final previous = latest[key];
      if (previous == null ||
          (appDated && !previous.appDated) ||
          (appDated == previous.appDated && at > previous.at)) {
        latest[key] = (
          wallet: wallet,
          appDated: appDated,
          at: at,
          amounts: {fen},
        );
      } else if (appDated == previous.appDated && at == previous.at) {
        previous.amounts.add(fen);
      }
    }
  }
  for (final wallet in ['tu', 'cu', 'lingnan', 'shenzhen']) {
    final candidates = {
      for (final observation in latest.values)
        if (observation.wallet == wallet) ...observation.amounts,
    };
    if (candidates.isNotEmpty) return candidates.singleOrNull;
  }
  return null;
}

String? _walletFamily(String? aid) => switch (aid) {
  _ticlAid => 'lingnan',
  _sztAid => 'shenzhen',
  _ => tuReaderProtocolForAid(aid)?.toLowerCase(),
};

int? _decodeWalletBalance(String? wallet, String? balance) {
  if (balance == null) return null;
  return switch (wallet) {
    'tu' => int.parse(balance, radix: 16),
    'cu' => CommonUnitCu.decodeWalletBalance(balance),
    'lingnan' => LingnanTong.decodeWalletBalance(_bytes(balance)),
    'shenzhen' => Shenzhentong.decodeWalletBalance(
      int.parse(balance, radix: 16),
    ),
    _ => null,
  };
}

/// Use the same application identity as the NFC capture. The card name,
/// displayed number and imported SQLite ID do not establish this match.
Set<String> tuReaderCardFingerprints(TuReaderFields extensions) =>
    tuReaderSnapshotFingerprints(tuReaderStoredCards(extensions));

Set<String> tuReaderSnapshotFingerprints(Iterable<TuReaderFields> snapshots) {
  final fingerprints = <String>{};
  for (final snapshot in snapshots) {
    final apps = snapshot['apps'];
    if (apps is! List) continue;
    final files = _binaryFiles(snapshot['raw']);
    for (final app in apps.whereType<TuReaderFields>()) {
      final aid = tuReaderHex(app['selected_aid']);
      final appId = app['app_id'];
      if (appId is! int) continue;
      final protocol = tuReaderProtocolForAid(aid);
      final body = _fileBody(
        _publicInfo(aid, files[(appId, 0x15)]),
        length: aid == tuReaderAppyAid ? 70 : 30,
        allowLonger: protocol == 'CU',
      );
      if (body == null) continue;
      final CjT331PublicInfo? cuPublic;
      if (protocol == 'CU') {
        cuPublic = CjT331PublicInfoParser.parse(body);
        if (_cuRawFingerprint(cuPublic) case final raw?) fingerprints.add(raw);
      } else {
        cuPublic = null;
      }
      final (system, issuer, number) = switch (protocol) {
        'TU' => _tuIdentity(CommonUnitTu.decodeCardInfo(body, null, null)),
        'CU' => _cuIdentity(cuPublic!),
        _ when aid == tuReaderAppyAid => _lingnanIdentity(
          LingnanTong.decodeAppyInfo(body),
        ),
        _ => (null, null, null),
      };
      if (system == null ||
          !_validIdentifier(issuer) ||
          !_validIdentifier(number)) {
        continue;
      }
      if (CardFingerprint.build(
            system: system,
            issuerId: issuer,
            cardNumber: number,
          )
          case final fingerprint?) {
        fingerprints.add(fingerprint);
      }
    }
  }
  return fingerprints;
}

/// CU cards with a non-BCD issuer still have a raw issuer and application
/// serial. Check those bytes in the confirmed CU application on both sides.
Set<String> tuReaderCuCaptureFingerprints(
  Iterable<ApplicationEvidence> applications,
) => {
  for (final application in applications)
    if (application.confirmed && application.appId == 'cu')
      if (application.payloadSummary()
          case {'selectedAid': final String aid, 'records': final List records}
          when tuReaderProtocolForAid(tuReaderHex(aid)) == 'CU')
        for (final record in records)
          if (record case {'sfi': 0x15, 'rawHex': final String hex})
            if (_fileBody(tuReaderHex(hex), length: 30) case final body?)
              ?_cuRawFingerprint(CjT331PublicInfoParser.parse(body)),
};

String? _cuRawFingerprint(CjT331PublicInfo public) {
  final raw = tuReaderHex(public.rawHex);
  final issuer = raw?.substring(0, 4);
  final serial = public.applicationSerialNumberRawHex;
  if (!_validIdentifier(issuer) || !_validIdentifier(serial)) return null;
  return CardFingerprint.build(
    system: 'city_union_raw_issuer',
    issuerId: raw!.substring(0, 8),
    cardNumber: serial,
  );
}

(String, String?, String?) _tuIdentity(TUnionCardInfo info) =>
    (CardParserIds.tunion, info.issuerId, info.displayCardNumber);

(String, String?, String?) _cuIdentity(CjT331PublicInfo info) => (
  CardParserIds.cityUnion,
  info.issuerCode,
  info.applicationSerialNumberRawHex,
);

(String, String?, String?) _lingnanIdentity(
  ({
    String? cardNumber,
    String? issuerCode,
    DateTime? issueDate,
    DateTime? expiryDate,
  })
  info,
) => (CardParserIds.lingnanTong, info.issuerCode, info.cardNumber);

String? _publicInfo(String? aid, Set<String>? observations) => observations
    ?.map((hex) => tuReaderPublicInfoBody(aid, hex))
    .toSet()
    .singleOrNull;

Map<(int, int), Set<String>> _binaryFiles(Object? raw) {
  final files = <(int, int), Set<String>>{};
  if (raw is! List) return files;
  for (final row in raw.whereType<TuReaderFields>()) {
    // 行旅录将 READ BINARY 数据存为槽位 0。
    if (row['rec_no'] != 0) continue;
    if ((row['app_id'], tuReaderSfi(row['sfi']), tuReaderHex(row['hex'])) case (
      final int appId,
      final int sfi,
      final String hex,
    )) {
      (files[(appId, sfi)] ??= {}).add(hex);
    }
  }
  return files;
}

// A database ID can be reused by another installation. A serial is local
// to its issuer. Check older observations too when a later file is missing.
String? tuReaderIdentityConflict(TuReaderCard card, TuReaderFields extensions) {
  final incoming = _applicationIdentities(card.evidence);
  if (incoming.isEmpty) return null;
  final history = extensions['tuReaderDatabase'];
  if (history is! Map || history[card.id] is! List) return null;
  for (final snapshot
      in (history[card.id] as List).whereType<TuReaderFields>()) {
    for (final entry in _applicationIdentities(snapshot).entries) {
      final next = incoming[entry.key];
      if (next == null) continue;
      if (next.serial != entry.value.serial) {
        return entry.key.$2 == tuReaderAppyAid ? '应用卡号' : '应用序列号';
      }
      if (next.issuer != null &&
          entry.value.issuer != null &&
          next.issuer != entry.value.issuer) {
        return '发卡方';
      }
    }
  }
  return null;
}

typedef _ApplicationIdentity = ({String serial, String? issuer});

Map<(int, String), _ApplicationIdentity> _applicationIdentities(
  TuReaderFields snapshot,
) {
  final apps = snapshot['apps'];
  if (apps is! List) return const {};
  final files = _binaryFiles(snapshot['raw']);
  final result = <(int, String), _ApplicationIdentity>{};
  for (final app in apps.whereType<TuReaderFields>()) {
    final id = app['app_id'];
    final aid = tuReaderHex(app['selected_aid']);
    if (id is! int || aid == null) continue;
    final protocol = tuReaderProtocolForAid(aid);
    final body = _fileBody(
      _publicInfo(aid, files[(id, 0x15)]),
      length: aid == tuReaderAppyAid ? 70 : 30,
      allowLonger: protocol == 'CU',
    );
    if (body == null) continue;
    final String? serial;
    final String? issuer;
    switch (protocol) {
      case 'TU':
        final info = CommonUnitTu.decodeCardInfo(body, null, null);
        serial = info.applicationSerial;
        issuer = info.issuerId;
      case 'CU':
        final info = CjT331PublicInfoParser.parse(body);
        serial = info.applicationSerialNumberRawHex;
        // The first two bytes can be non-BCD. The next two are the city.
        issuer = tuReaderHex(info.rawHex)?.substring(0, 4);
      case _ when aid == tuReaderAppyAid:
        final info = LingnanTong.decodeAppyInfo(body);
        serial = info.cardNumber;
        issuer = info.issuerCode;
      default:
        continue;
    }
    if (_validIdentifier(serial)) {
      result[(id, aid)] = (
        serial: serial!,
        issuer: _validIdentifier(issuer) ? issuer : null,
      );
    }
  }
  return result;
}

CardArchiveDocument matchTuReaderCardInfo(
  CardArchiveDocument document,
  KnowledgeBase? knowledge,
) {
  final previouslyMatched = {
    for (final row in _applicationRows(document.cardExtensions))
      (row['sourceCardId'], row['appId'], row['aid']): row,
  };
  final next = <TuReaderFields>[];
  for (final snapshot in tuReaderStoredCards(document.cardExtensions)) {
    final card = snapshot['card'];
    final raw = snapshot['raw'];
    final apps = snapshot['apps'];
    if (card is! Map || raw is! List || apps is! List) continue;
    final files = _binaryFiles(raw);
    for (final app in apps.whereType<TuReaderFields>()) {
      final id = app['app_id'];
      final aid = tuReaderHex(app['selected_aid']);
      if (id is! int || aid == null) continue;
      final protocol = tuReaderProtocolForAid(aid);
      final cardId = card['card_id'];
      final decoded = _decodeApplication(
        aid,
        protocol,
        _publicInfo(aid, files[(id, 0x15)]),
        files[(id, 0x17)]?.singleOrNull,
        knowledge,
      );
      final previous = previouslyMatched.remove((cardId, id, aid));
      final reference = knowledge?.packageVersions[protocol];
      next.add({
        'sourceCardId': cardId,
        'appId': id,
        'aid': aid,
        ...decoded,
        'balanceFen': ?_decodeWalletBalance(
          _walletFamily(aid),
          _balanceBody(app['balance_resp']),
        ),
        if (protocol != null && reference == null && previous != null)
          for (final key in tuReaderReferenceFields)
            if (previous.containsKey(key)) key: previous[key],
        'referenceVersion': ?reference,
        'referenceHash': ?knowledge?.packageHashes[protocol],
        if (previous != null)
          for (final entry in previous.entries)
            if (!_applicationFields.contains(entry.key)) entry.key: entry.value,
      });
    }
  }
  // An incomplete export can omit an application entirely. Preserve only
  // its lookup key and opaque fields until the application appears again.
  for (final row in previouslyMatched.values.where(_hasExtensions)) {
    next.add({
      'sourceCardId': row['sourceCardId'],
      'appId': row['appId'],
      'aid': row['aid'],
      for (final entry in row.entries)
        if (!_applicationFields.contains(entry.key)) entry.key: entry.value,
    });
  }
  return document.copyWith(
    cardExtensions: {...document.cardExtensions, _projection: next},
  );
}

TuReaderFields _decodeApplication(
  String aid,
  String? protocol,
  String? publicHex,
  String? managementHex,
  KnowledgeBase? knowledge,
) {
  final service = CardIdentificationService(knowledge ?? KnowledgeBase.empty());
  switch (protocol) {
    case 'TU':
      final public = _fileBody(publicHex, length: 30);
      final management = _fileBody(managementHex, length: 60);
      final info = CommonUnitTu.decodeCardInfo(public, null, management);
      final number = _validIdentifier(info.applicationSerial)
          ? info.displayCardNumber
          : null;
      final identified = service.identify(
        ParsedCard(
          parserId: CardParserIds.tunion,
          parserName: '交通联合',
          info: info,
          transactions: const [],
          selectedAidHex: aid,
        ),
        analysisIdentity: CardIdentifier(service.knowledge).identify(info),
      );
      final identity = identified?.identity;
      return {
        'protocol': protocol,
        'cardType': identity?.cardType ?? CardTypes.chinaTunion,
        ..._identified(identity),
        'cardNumber': ?number,
        if (number != null) 'serial': info.applicationSerial,
        if (_validIdentifier(info.issuerId)) 'issuerCode': info.issuerId,
        if (_validIdentifier(info.cityCode)) 'cityCode': info.cityCode,
        'effectiveDate': ?_date(info.effectiveDate),
        'expiryDate': ?_date(info.expireDate),
        'applicationVersion': ?info.appVersion,
        'interop': ?info.isNationalInteropEnabled,
      };
    case 'CU':
      // CU 实卡读取对非标准长响应同样解析前 30 字节。
      final body = _fileBody(publicHex, length: 30, allowLonger: true);
      final public = body == null ? null : CjT331PublicInfoParser.parse(body);
      final identified = service.identify(
        ParsedCard(
          parserId: CardParserIds.cityUnion,
          parserName: '城市一卡通',
          info: const TUnionCardInfo(),
          transactions: const [],
          selectedAidHex: aid,
          cityUnionFiles: [?public],
        ),
      );
      return {
        'protocol': protocol,
        'cardType': CardTypes.cityUnion,
        ..._identified(identified?.identity),
        if (_validIdentifier(public?.applicationSerialNumberRawHex)) ...{
          'serial': public!.applicationSerialNumberRawHex,
          'cardNumber': ?public.cityCardNumber,
        },
        if (_validIdentifier(public?.issuerCode))
          'issuerCode': public!.issuerCode,
        if (_validIdentifier(public?.cityCode)) 'cityCode': public!.cityCode,
        'effectiveDate': ?public?.applicationStartDate,
        'expiryDate': ?public?.applicationExpiryDate,
        'applicationVersion': ?public?.applicationVersion,
        if (public?.interconnectionEnabled != null)
          'interop': public!.isInterconnectionEnabled,
      };
  }

  if (aid == tuReaderAppyAid || aid == _ticlAid) {
    final body = aid == tuReaderAppyAid
        ? _fileBody(publicHex, length: 70)
        : null;
    final info = body == null ? null : LingnanTong.decodeAppyInfo(body);
    return {
      'protocol': '岭南通',
      'cardType': CardTypes.lingnanTong,
      'applicationName': aid == tuReaderAppyAid ? 'PAY.APPY' : 'PAY.TICL',
      if (_validIdentifier(info?.cardNumber)) 'cardNumber': info?.cardNumber,
      if (_validIdentifier(info?.issuerCode)) 'issuerCode': info?.issuerCode,
      'effectiveDate': ?_date(info?.issueDate),
      'expiryDate': ?_date(info?.expiryDate),
    };
  }
  if (aid == _cashAid) return {'protocol': 'TU', 'applicationName': '交通联合电子现金'};
  return const {};
}

TuReaderFields _identified(CardArchiveIdentity? identity) => {
  'officialName': ?identity?.officialName,
  'cityName': ?identity?.cityName,
  'issuerName': ?identity?.issuerName,
  if (identity != null) 'identificationSource': identity.identificationSource,
};

bool _validIdentifier(String? text) =>
    text != null && text.isNotEmpty && !RegExp(r'^(?:0+|F+)$').hasMatch(text);
String? _date(DateTime? value) => value?.toIso8601String().split('T').first;

List<int> _bytes(String hex) => [
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
];

List<int>? _fileBody(
  String? hex, {
  required int length,
  bool allowLonger = false,
}) {
  if (hex == null) return null;
  final size = length * 2;
  if (hex.length == size ||
      (hex.length == size + 4 && hex.endsWith('9000')) ||
      (allowLonger && hex.length > size)) {
    final bytes = _bytes(hex.substring(0, size));
    if (bytes.every((byte) => byte == 0) ||
        bytes.every((byte) => byte == 0xFF)) {
      return null;
    }
    return bytes;
  }
  return null;
}

String? _balanceBody(Object? value) {
  final hex = tuReaderHex(value);
  if (hex?.length == 8) return hex;
  if (hex?.length == 12 && hex!.endsWith('9000')) return hex.substring(0, 8);
  return null;
}

String tuReaderCardSourceLabel(Object? source) => switch (source) {
  CardIdentificationSources.cardCatalog => '卡种目录',
  CardIdentificationSources.issuerFingerprint => '发卡机构指纹',
  CardIdentificationSources.cityCode => '城市代码表',
  _ => '应用原码',
};
