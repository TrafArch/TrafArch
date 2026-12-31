import 'dart:convert';

import 'package:flutter/services.dart';

import '../features/archive/domain/amusement_ic_archive_identity.dart';
import '../features/transit_analysis/tft_balances.dart';
import '../protocols/felica/models/jpy_amount_formatter.dart';
import 'gallery_balance_presentation.dart';

typedef GalleryRecord = Map<String, dynamic>;

/// Normalized crop parameters relative to the centered-cover baseline.
/// [scale] multiplies the cover fit (>= 1); offsets are fractions of the
/// overflow margin, so the same values render identically at any window size.
class GalleryFaceCrop {
  const GalleryFaceCrop({
    this.scale = 1,
    this.offsetX = 0,
    this.offsetY = 0,
    this.rotation = 0,
  });

  final double scale;
  final double offsetX;
  final double offsetY;
  final double rotation;

  GalleryFaceCrop copyWith({double? scale, double? offsetX, double? offsetY}) =>
      GalleryFaceCrop(
        scale: scale ?? this.scale,
        offsetX: offsetX ?? this.offsetX,
        offsetY: offsetY ?? this.offsetY,
        rotation: rotation,
      );
}

/// A frozen design snapshot. This loader never opens production reference DBs.
class GalleryData {
  GalleryData(this.json);
  GalleryData.live()
    : json = {
        'cards': [
          {
            'id': 'live-current',
            'saved': false,
            'name': '待读取',
            'tail': '——',
            'pan': '未提供',
            'balance': '——',
            'city': '未知',
            'type': '交通卡',
            'valid': '未知',
            'when': '尚未读取',
            'count': '0 条',
            'face': 'blue',
          },
        ],
        'trips': <GalleryRecord>[],
        'ledgers': <String, dynamic>{},
        'raw': <String, dynamic>{},
        'footprints': <GalleryRecord>[],
        'sources': <String>['全部来源'],
        'modes': <String>['全部方式'],
        'expertTabs': <String>['信息获取', '交通数据解析', 'APDU / Raw Data'],
        'knowledge': {
          'captured': '',
          'systems': {
            for (final system in ['tu', 'cu'])
              system: {
                'name': system == 'tu' ? '交通联合' : '城市一卡通',
                'formatVersion': 1,
                'version': '不可用',
                'source': '未启用',
                'sha256': '',
                'regions': <GalleryRecord>[],
                'entries': 0,
              },
          },
        },
        'qrValid': <String, dynamic>{},
        'qrExpired': <String, dynamic>{},
        'expert': {
          'card': <GalleryRecord>[],
          'bank': <GalleryRecord>[],
          'felica': <GalleryRecord>[],
          'transit': <GalleryRecord>[],
        },
        'scenes': <dynamic>[],
      };

  final GalleryRecord json;

  static Future<GalleryData> load() async {
    // This bounded UI fixture is decoded in the owning isolate. Avoid spawning
    // a transient decode isolate while the previous application is disposing.
    final bytes = await rootBundle.load('assets/gallery/fixtures.json');
    return GalleryData(
      jsonDecode(
        utf8.decode(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        ),
      ) as GalleryRecord,
    );
  }

  List<GalleryRecord> records(String key) =>
      (json[key] as List).cast<GalleryRecord>();

  List<GalleryRecord> get cards => records('cards');
  List<GalleryRecord> get trips => records('trips');
  List<GalleryRecord> get footprints => records('footprints');
  GalleryRecord get knowledge => json['knowledge'] as GalleryRecord;
  GalleryRecord get raw => json['raw'] as GalleryRecord;
  GalleryRecord get expert => json['expert'] as GalleryRecord;
  List<GalleryScene> get scenes => (json['scenes'] as List)
      .map((row) => GalleryScene.fromList(row as List))
      .toList(growable: false);

  List<GalleryRecord> ledger(String cardId) =>
      ((json['ledgers'] as GalleryRecord)[cardId] as List? ?? [])
          .cast<GalleryRecord>();
}

class GalleryScene {
  // Keep the original positions and type checks for the fixture's group,
  // title and preview width. Only the scene command is retained.
  GalleryScene(this.id, String _, String _, this.query, this.variant, int? _);

  factory GalleryScene.fromList(List<dynamic> row) => GalleryScene(
    row[0] as String,
    row[1] as String,
    row[2] as String,
    (row[3] as Map).cast<String, dynamic>(),
    row.length > 4 ? row[4] as String? : null,
    row.length > 5 ? row[5] as int? : null,
  );

  final String id;
  final GalleryRecord query;
  final String? variant;
}

class GalleryCard {
  GalleryCard.fromJson(GalleryRecord json)
    : id = json['id'] as String,
      saved = json['saved'] as bool,
      name = json['name'] as String,
      tail = json['tail'] as String,
      pan = json['pan'] as String,
      rawBalance = json['balance'] as String,
      amusementIc = null,
      octopusInclusiveBalanceMinor = null,
      tftBalances = null,
      city = json['city'] as String,
      type = json['type'] as String,
      valid = json['valid'] as String,
      when = json['when'] as String,
      count = json['count'] as String,
      face = json['face'] as String,
      detailCrop = const GalleryFaceCrop(),
      listCrop = const GalleryFaceCrop(),
      applicationNumbers = const {},
      _currencyCode = null,
      _live = false,
      // Explicit applications win over the frozen sample's known identity.
      // A user-editable name is never evidence of a card's brand or protocol.
      applications = List.unmodifiable(
        (json['applications'] as List?)?.cast<String>() ??
            switch (json['id']) {
              'shanghai' => ['tu', 'cu'],
              'suica' => ['suica'],
              'octopus' => ['octopus'],
              _ => switch (json['type']) {
                '交通联合卡' => ['tu'],
                '城市一卡通' || '城市一卡通卡' => ['cu'],
                _ => <String>[],
              },
            },
      );

  GalleryCard.live({
    required this.id,
    required this.saved,
    required this.name,
    required this.tail,
    required this.pan,
    required this.rawBalance,
    this.amusementIc,
    this.octopusInclusiveBalanceMinor,
    this.tftBalances,
    required this.city,
    required this.type,
    required this.valid,
    required this.when,
    required this.count,
    required this.face,
    required this.applications,
    this.applicationNumbers = const {},
    required this._currencyCode,
  }) : _live = true,
       detailCrop = const GalleryFaceCrop(),
       listCrop = const GalleryFaceCrop();

  final String id;
  bool saved;
  String name;
  final String tail;
  final String pan;
  String rawBalance;
  // Keep a game identity separate from transit PAN, application and wallet fields.
  final AmusementIcArchiveIdentity? amusementIc;
  final int? octopusInclusiveBalanceMinor;
  final TftBalances? tftBalances;
  final String city;
  final String type;
  final String valid;
  final String when;
  final String count;
  final List<String> applications;
  final Map<String, String> applicationNumbers;

  final String? _currencyCode;
  final bool _live;
  String face;
  Uint8List? image;
  Size? imageSize;
  GalleryFaceCrop detailCrop;
  GalleryFaceCrop listCrop;

  /// A session preview copy: shares the frozen identity fields while the
  /// cropper's temporary image and crop parameters stay uncommitted.
  GalleryCard.preview(
    GalleryCard other, {
    Uint8List? image,
    Size? imageSize,
    GalleryFaceCrop? detailCrop,
    GalleryFaceCrop? listCrop,
  }) : id = other.id,
       saved = other.saved,
       name = other.name,
       tail = other.tail,
       pan = other.pan,
       rawBalance = other.rawBalance,
       amusementIc = other.amusementIc,
       octopusInclusiveBalanceMinor = other.octopusInclusiveBalanceMinor,
       tftBalances = other.tftBalances,
       city = other.city,
       type = other.type,
       valid = other.valid,
       when = other.when,
       count = other.count,
       face = other.face,
       applications = other.applications,
       applicationNumbers = other.applicationNumbers,
       image = image ?? other.image,
       imageSize = imageSize ?? other.imageSize,
       detailCrop = detailCrop ?? other.detailCrop,
       listCrop = listCrop ?? other.listCrop,
       _currencyCode = other._currencyCode,
       _live = other._live;

  String get validityLabel {
    if (valid == '—') return '未知';
    return RegExp(r'^\d{4}-\d{2}$').hasMatch(valid) ? '$valid（未记录日）' : valid;
  }

  /// Display precision only; the original captured label remains unchanged.
  String get readDateLabel {
    final date = when
        .replaceFirst(
          RegExp(
            r'\s*T?\d{1,2}:\d{2}(?::\d{2})?(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?$',
          ),
          '',
        )
        .trim();
    return date.isEmpty ? '日期未记录' : date;
  }

  // These currencies belong to the frozen samples, not inferred real cards.
  GalleryCurrency? get currency => _live
      ? GalleryCurrency.fromCode(_currencyCode)
      : switch (id) {
          'shanghai' || 'shenzhen' => GalleryCurrency.cny,
          'suica' => GalleryCurrency.jpy,
          'octopus' => GalleryCurrency.hkd,
          _ => null,
        };

  String? get currencyCode => _currencyCode;

  bool get unknownBalance => !RegExp(r'\d').hasMatch(rawBalance);

  String balance(bool includeOverdraft) {
    if (_live) return rawBalance;
    if (unknownBalance) return '暂不可用';
    if (currency == GalleryCurrency.jpy) {
      return GalleryBalancePresentation.parse(
        rawBalance,
        currencyCode: 'JPY',
      ).displayText;
    }
    if (id != 'shanghai') {
      return RegExp(r'^-?[\d,.]+$').hasMatch(rawBalance)
          ? '¥$rawBalance'
          : rawBalance;
    }
    final value = double.tryParse(rawBalance.replaceAll(',', ''));
    if (value == null) return rawBalance;
    final fen = (value * 100).round() - (includeOverdraft ? 0 : 800);
    return '¥${formatGalleryMoney(fen)}';
  }
}

enum GalleryCurrency {
  cny(100),
  jpy(1),
  hkd(100),
  mop(100);

  const GalleryCurrency(this.scale);
  static GalleryCurrency? fromCode(String? code) => switch (code) {
    'CNY' => cny,
    'JPY' => jpy,
    'HKD' => hkd,
    'MOP' => mop,
    _ => null,
  };
  final int scale;

  String format(int amount) => switch (this) {
    cny => '¥${formatGalleryMoney(amount)}',
    jpy => formatJpyAmount(amount),
    hkd => 'HK\$${formatGalleryMoney(amount)}',
    mop => 'MOP\$${formatGalleryMoney(amount)}',
  };

  /// Only explicit debits in this sample's currency count as spending.
  int? debit(String value) {
    final pattern = switch (this) {
      cny => r'^[−-]¥([\d,]+(?:\.\d{1,2})?)$',
      jpy => r'^[−-]([\d,]+) JPY$',
      mop => r'^[−-]MOP\$([\d,]+(?:\.\d{1,2})?)$',
      hkd => r'^[−-]HK\$([\d,]+(?:\.\d{1,2})?)$',
    };
    final number = RegExp(pattern).firstMatch(value)?.group(1);
    if (number == null) return null;
    final parts = number.replaceAll(',', '').split('.');
    final whole = int.tryParse(parts.first);
    if (whole == null) return null;
    return whole * scale +
        (parts.length == 1 ? 0 : int.parse(parts[1].padRight(2, '0')));
  }
}

String formatGalleryMoney(int fen) {
  final absolute = fen.abs();
  final whole = (absolute ~/ 100).toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+$)'),
    (match) => '${match[1]},',
  );
  return '${fen < 0 ? '-' : ''}$whole.${(absolute % 100).toString().padLeft(2, '0')}';
}

String galleryHex(List<dynamic> bytes) => bytes
    .map((b) => (b as int).toRadixString(16).padLeft(2, '0').toUpperCase())
    .join(' ');
