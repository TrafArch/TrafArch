library;

import '../../bytes.dart';
import '../../iso7816/ber_tlv.dart';
import '../card_parser.dart';
import 'city_union_codec.dart';
import 'city_union_file_parser.dart';
import 'city_union_models.dart';
import 'cj_t331_public_info_parser.dart';
import 'qingdao_metro_tap.dart';
import '../tunion/tunion_apdu.dart';
import '../tunion/tunion_models.dart';
import '../local/apdu_exchange.dart';
import '../local/local_card_models.dart';
import '../local/local_hex.dart';

/// 城市一卡通通用单元（CU）：SELECT + CJ/T 331-2016 完整识读（新模块主体）。
///
/// 本单元已内联原 `CityUnionParser` 的全部读取实现（老模块移除）：
/// - 应用选择：MF 3F00 复位 + 住建部 AID A00000000386980701
///   按 CLA 0x00 / 0x80 双尝试；
/// - 文件读取：SFI 0x15 / 0x18 / 0x10 / 城市异地通道，产出带 [CityUnionFileView] 视图的
///   [ParsedCard]（parserId [CardParserIds.cityUnion]），继续供专家页与
///   卡片档案链路消费；
/// - 同步回填新架构 [CardInfo] 与交易流水（[ApduRecord.type] == 2）。
///
/// 表 7 / 表 9 未定义金额单位。仅在确认具体钱包的分位规则后回填差额。
/// 先读公共信息及可选余额，再读记录。失败证据与部分数据分别保存。
class CommonUnitCu {
  CommonUnitCu(this._apdu);

  final ApduExchange _apdu;

  /// 城市一卡通应用 AID（住建部 CPU 交通卡 / 数字城市一卡通）。
  static const List<int> walletAid = [
    0xA0,
    0x00,
    0x00,
    0x00,
    0x03,
    0x86,
    0x98,
    0x07,
    0x01,
  ];

  /// 公共应用基本信息文件（SFI 0x15）标准长度 0x1E = 30 字节。
  static const _publicFileSize = CjT331PublicInfoParser.expectedLength;

  /// TripReader CU 标准记录通道最多读取 31 条。
  static const _maxRecordNumber = 31;

  /// 展示 / 日志用的模块名（与原解析器同名，保持日志连续性）。
  static const String moduleName = '城市一卡通（CJ/T 331-2016）';

  /// The legacy Chongqing product shares the CU SELECT and public file.
  /// Keep a single probe and a single ledger even on multi-application cards.
  static String get probeName =>
      '${CuWalletProfile.chongqingLegacy.cardName} / 城市一卡通';

  /// 识读成功后的标准文件解析结果（未识读 / 失败时为 null）。
  ParsedCard? parsedCard;

  List<int>? _selectedAid;
  bool _fciNamesWallet = false;
  List<CityUnionFileView>? _capturedFiles;

  // Some chips return the shared application directory on this existing
  // MF selection, even when the CU SELECT that follows is rejected.
  List<int> _directoryFci = const [];
  List<int> get directoryFci => _directoryFci;

  /// 已选中的应用 AID；未选择时为 null。
  List<int>? get selectedAid => _selectedAid;

  Future<bool> select(CardInfo info, List<ApduRecord> records) async {
    // 历史发现标记不能证明当前仍选中 CU，必须实际选择应用。
    _selectedAid = null;
    parsedCard = null;
    _capturedFiles = null;
    _directoryFci = const [];
    observations.clear();
    _walletIssues.clear();
    _fciNamesWallet = false;
    balanceResponses.clear();
    stalePublicFile = false;
    if (!await _selectApplication()) return false;
    info.isCU = true;
    return true;
  }

  /// Each successful response is kept with its purse selector (P2).
  final balanceResponses = <String, String>{};
  final observations = <String, String>{};
  final _walletIssues = <String>[];
  List<String> get walletIssues => List.unmodifiable(_walletIssues);
  bool stalePublicFile = false;

  /// Read application-relative files first. The optional display-number file
  /// lives under MF and is read only after wallet records are safe.
  Future<ParsedCard?> read(
    CardInfo info,
    List<ApduRecord> records, {
    bool readBalance = false,
  }) async {
    if (_selectedAid == null) return null;
    try {
      await readSelectedWallet(readBalance: readBalance);
    } finally {
      resolveWallet(info, records);
    }
    return parsedCard;
  }

  /// Capture the selected CU files, including the prefix of an interrupted read.
  /// [resolveWallet] can then check their ownership once the TU probe finishes.
  Future<void> readSelectedWallet({bool readBalance = false}) async {
    if (_selectedAid == null) return;
    parsedCard = null;
    stalePublicFile = false;
    balanceResponses.clear();
    _walletIssues.clear();
    final files = _capturedFiles = <CityUnionFileView>[];
    await _readPublicInfo(files);
    final public = files.whereType<CjT331PublicInfo>().firstOrNull;
    final profile = public?.walletProfile ?? CuWalletProfile.standard;
    if (profile == CuWalletProfile.chongqingLegacy &&
        public?.applicationSerialNumber == null) {
      _walletIssues.add('CU 0x15 应用序列号未写入');
    }
    if (readBalance) await _readBalance(profile.balanceSelectors);
    for (final sfi in profile.recordFiles) {
      await _readRecords(sfi, files, profile: profile);
    }
    if (!profile.readSupplements) return;
    final debits = files.whereType<CityUnionWalletTransaction>().where(
      (r) => r.sfi == 0x18 && r.kind == CityUnionTransactionKind.consumption,
    );
    final pendingClocks = <int>{
      if (debits.any((r) => r.amountRaw == 0) &&
          debits.any((r) => r.amountRaw > 0)) ...[
        3,
        7,
      ],
    };
    await _readRecords(0x19, files, pendingClocks: pendingClocks);
    for (final slot in pendingClocks) {
      final data = await _exchange(TUnionApdu.readRecord(0x19, slot, le: 0x20));
      if (data == null) continue;
      final tap = QingdaoMetroTap(slot, data);
      if (tap.clock != null) {
        files.add(tap);
      } else if (data.length != 23 && !isPaddingOnly(data)) {
        files.add(
          CityUnionRawFileView(
            sfi: 0x19,
            recordNumber: slot,
            raw: data,
            reason: '第 $slot 槽未确认时间布局',
          ),
        );
      }
    }
    if (public != null) await _readDisplayNumber(public, files);
  }

  /// Publish one CU capture, using only bytes already read from the card.
  ParsedCard? resolveWallet(
    CardInfo info,
    List<ApduRecord> records, {
    ParsedCard? tuWallet,
  }) {
    final files = _capturedFiles;
    if (files == null) return parsedCard;
    _capturedFiles = null;
    final public = files.whereType<CjT331PublicInfo>().firstOrNull;
    stalePublicFile = _matchesTuIdentity(public, tuWallet);
    if (stalePublicFile) {
      for (final file in files) {
        final slot = switch (file) {
          CityUnionRawFileView(:final recordNumber) => recordNumber,
          CityUnionWalletTransaction(:final recordNumber) => recordNumber,
          _ => null,
        };
        final label = 'SFI ${CityUnionCodec.sfiLabel(file.sfi)}';
        final key = slot == null ? label : '$label #$slot';
        final raw = file.rawHex.replaceAll(' ', '');
        if (observations.containsKey(key) && observations[key] != raw) {
          observations['$key (${raw.length ~/ 2} B)'] = raw;
        } else {
          observations[key] = raw;
        }
      }
      return null;
    }
    // A later selector may have disconnected. Resolve only the observations
    // from this application, retaining unknown for conflicting responses.
    final raw = balanceResponses.values.toSet().singleOrNull;
    final walletFiles = public?.walletProfile == CuWalletProfile.chongqingLegacy
        ? _foldLogCopies(files)
        : files;
    _publish(
      info,
      records,
      _resolveMirrors(walletFiles, public, tuWallet),
      public: public,
      balance: raw == null ? null : decodeWalletBalance(raw),
    );
    return parsedCard;
  }

  bool _matchesTuIdentity(CjT331PublicInfo? public, ParsedCard? tuWallet) {
    final issuer = tuWallet?.info.issuerId;
    final serial = tuWallet?.info.applicationSerial;
    if (public == null || issuer == null || serial == null) return false;
    final raw = public.rawHex.replaceAll(' ', '');
    return raw.startsWith(issuer) && raw.substring(20, 40) == serial;
  }

  bool _hasIndependentIdentity(CjT331PublicInfo? public) =>
      _fciNamesWallet &&
      public != null &&
      public.issuerCode != null &&
      public.industryCode != null &&
      public.applicationSerialNumber != null &&
      !public.fields.any((f) => f.key == 'applicationStartDate' && f.hasError);

  /// Trip Reader L0.d.e compares whole records within a file and bytes
  /// [5, 23) across files. Match each occurrence once per source file.
  /// All physical slots remain available in the capture, including copies.
  static List<CityUnionFileView> _foldLogCopies(List<CityUnionFileView> files) {
    final seen = <(int, String)>{};
    final occurrences = <(int, String), int>{};
    final kept = <(String, int)>{};
    return files.map((file) {
      if (file is! CityUnionWalletTransaction) return file;
      final raw = file.rawHex.replaceAll(' ', '');
      if (seen.add((file.sfi, raw))) {
        final body = raw.substring(10);
        final occurrence = occurrences.update(
          (file.sfi, body),
          (count) => count + 1,
          ifAbsent: () => 1,
        );
        if (kept.add((body, occurrence))) return file;
      }
      return CityUnionRawFileView(
        sfi: file.sfi,
        recordNumber: file.recordNumber,
        raw: LocalHex.hexToBytes(raw),
        reason: '第 ${file.recordNumber} 槽 · 与同一钱包已读取的交易重复',
      );
    }).toList();
  }

  List<CityUnionFileView> _resolveMirrors(
    List<CityUnionFileView> files,
    CjT331PublicInfo? public,
    ParsedCard? tuWallet,
  ) {
    if (tuWallet == null || tuWallet.transactions.isEmpty) return files;
    if (_hasIndependentIdentity(public)) return files;
    final mirrors = <String, int>{};
    for (final record in tuWallet.transactions) {
      final raw = record.rawHex?.replaceAll(' ', '').toUpperCase();
      if (raw != null) mirrors.update(raw, (n) => n + 1, ifAbsent: () => 1);
    }
    return files.map((file) {
      if (file is! CityUnionWalletTransaction || file.sfi != 0x18) return file;
      final raw = file.rawHex.replaceAll(' ', '');
      final count = mirrors[raw] ?? 0;
      if (count == 0) return file;
      mirrors[raw] = count - 1;
      return CityUnionRawFileView(
        sfi: file.sfi,
        recordNumber: file.recordNumber,
        raw: LocalHex.hexToBytes(raw),
        reason: '第 ${file.recordNumber} 槽 · 与同次读取的交通联合 0x18 交易原始字节一致',
      );
    }).toList();
  }

  void _publish(
    CardInfo info,
    List<ApduRecord> records,
    List<CityUnionFileView> files, {
    required CjT331PublicInfo? public,
    required int? balance,
  }) {
    final expiryDate = _applyToCardInfo(info, public);
    final profile = public?.walletProfile ?? CuWalletProfile.standard;
    parsedCard = ParsedCard(
      parserId: CardParserIds.cityUnion,
      parserName: profile.cardName ?? moduleName,
      info: TUnionCardInfo(expireDate: expiryDate, balanceFen: balance),
      transactions: const [],
      cityUnionFiles: List.unmodifiable(files),
      selectedAidHex: CityUnionCodec.hex(walletAid),
    );
    if (balance != null) info.balance = balance;
    _appendRecords(records, files, profile);
  }

  // ---- CU 应用与文件读取 ----

  /// CU 专用 SELECT 兼容：保留带 Le 主路径，状态字拒绝后仅尝试一次
  /// 无 Le case 3。共享 exchange 按 hasLe 校正 6C，不会改写 FID/AID。
  /// 传输异常直接传播，不能继续尝试下一条命令。
  Future<List<int>?> _selectWithCompatibility(List<int> withLe) async {
    final response = await _exchange(withLe);
    if (response != null) return response;
    return _exchange(withLe.sublist(0, withLe.length - 1));
  }

  Future<List<int>?> _selectMf() =>
      _selectWithCompatibility(TUnionApdu.selectFile(const [0x3F, 0x00]));

  /// MF 状态字拒绝不阻止按 AID 选择；CLA 00 带/无 Le 后才尝试
  /// CLA 80 带/无 Le，每次成功立即停止，不改变 TU 的命令构建默认值。
  Future<bool> _selectApplication() async {
    _directoryFci = await _selectMf() ?? const [];
    for (final cla in const [0x00, 0x80]) {
      final fci = await _selectWithCompatibility(
        TUnionApdu.select(walletAid, cla: cla),
      );
      if (fci == null) continue;
      final matches = BerTlvParser.selectedAidMatches(fci, walletAid);
      if (matches == false) continue;
      _fciNamesWallet = matches == true;
      if (fci.isNotEmpty) {
        observations['SELECT FCI'] = CityUnionCodec.hex(fci);
      }
      _selectedAid = walletAid;
      return true;
    }
    return false;
  }

  /// 读取当前 CU 应用的 0x15 公共信息并保留非标准长度。
  Future<void> _readPublicInfo(List<CityUnionFileView> out) async {
    const sfi = CityUnionFileIds.publicBasicInfo;
    CityUnionFileView parsePrefix(List<int> data) {
      final body = data.length > _publicFileSize
          ? data.sublist(0, _publicFileSize)
          : data;
      try {
        return CityUnionFileParser.parse(sfi, body);
      } on FormatException catch (e) {
        return CityUnionRawFileView(sfi: sfi, raw: body, reason: e.message);
      }
    }

    final List<int>? public;
    try {
      public = await _readTransparentFile(sfi, _publicFileSize);
    } on ApduTransportException catch (error) {
      if (error.interruptedPrefix case final prefix?) {
        observations['SFI 0x15（续帧中断）'] = CityUnionCodec.hex(prefix);
        // The interruption precludes a later TU comparison. Require the
        // same independent CU ownership as for mirrored wallet records.
        if (prefix.length >= _publicFileSize) {
          final file = parsePrefix(prefix);
          if (file is CjT331PublicInfo && _hasIndependentIdentity(file)) {
            out.add(file);
          }
        }
      }
      rethrow;
    }
    if (public == null) return;
    out.add(parsePrefix(public));
    if (public.length > _publicFileSize) {
      out.add(
        CityUnionRawFileView(
          sfi: sfi,
          raw: public,
          reason: '公共信息响应 ${public.length} 字节：按前 30 字节解析，完整响应保留',
        ),
      );
    }
  }

  Future<void> _readDisplayNumber(
    CjT331PublicInfo public,
    List<CityUnionFileView> files,
  ) async {
    _selectedAid = null;
    if (await _selectMf() == null) return;
    final extra = await _readTransparentFile(0x05, 0x2C);
    if (extra == null) return;
    observations['MF SFI 0x05'] = CityUnionCodec.hex(extra);
    if (extra.length != 44) return;
    final digits = extra.sublist(32);
    if (digits.every((b) => b >= 0x30 && b <= 0x39)) {
      files[files.indexOf(public)] = public.withCityDisplayNumber(
        String.fromCharCodes(digits),
      );
    }
  }

  /// 0x1A may hold standard recharge or a consumption channel. 0x19
  /// may hold foreign transactions or 32-byte statistics. A file number
  /// alone provides neither a transaction type nor a debit/credit sign.
  Future<void> _readRecords(
    int sfi,
    List<CityUnionFileView> out, {
    Set<int>? pendingClocks,
    CuWalletProfile profile = CuWalletProfile.standard,
  }) async {
    final legacy = profile == CuWalletProfile.chongqingLegacy;
    List<int>? firstData;
    for (var slot = 1; slot <= _maxRecordNumber; slot++) {
      late final label = 'CU ${CityUnionCodec.sfiLabel(sfi)} #$slot';
      final data = await _exchange(
        TUnionApdu.readRecord(sfi, slot, le: sfi == 0x19 ? 0 : 0x17),
      );
      if (data == null) {
        final sw = _apdu.lastExchange?.response?.statusWord;
        if (legacy && sw != null && sw != 0x6A82 && sw != 0x6A83) {
          _walletIssues.add(
            '$label · ${sw.toRadixString(16).toUpperCase()} ${ApduSw.describe(sw)}',
          );
        }
        break;
      }
      if (data.isEmpty) break;
      if (isPaddingOnly(data)) continue;
      // The legacy reader skips a duplicate slot and continues up to 31.
      if (!legacy) {
        if (firstData != null && bytesEqual(firstData, data)) break;
        firstData ??= data;
      }
      // The ordinary read (including a 6C20 retry) can already supply the
      // complete statistics slot. Preserve it even if a later slot fails.
      if (pendingClocks != null && pendingClocks.contains(slot)) {
        final tap = QingdaoMetroTap(slot, data);
        if (tap.clock != null) {
          out.add(tap);
          pendingClocks.remove(slot);
          continue;
        }
      }
      final file = _walletRecord(sfi, slot, data, profile);
      if (legacy && file is CityUnionRawFileView) {
        final issue = data.length == 23
            ? '流水字段无法核实'
            : '长度 ${data.length}，预期 23';
        _walletIssues.add('$label · $issue');
      }
      out.add(file);
    }
  }

  static CityUnionFileView _walletRecord(
    int sfi,
    int slot,
    List<int> data,
    CuWalletProfile profile,
  ) {
    CityUnionFileView raw(String reason) => CityUnionRawFileView(
      sfi: sfi,
      recordNumber: slot,
      raw: data,
      reason: '第 $slot 槽 · $reason',
    );
    final kind = CityUnionFileParser.walletRecordKind(
      sfi,
      data,
      profile: profile,
    );
    if (kind == null) return raw('记录长度或交易类型与钱包布局不符');
    final record = CityUnionFileParser.parseWalletRecord(
      sfi,
      data,
      kind: kind,
      recordNumber: slot,
      profile: profile,
    );
    final verify =
        profile == CuWalletProfile.chongqingLegacy ||
        sfi == 0x18 ||
        (sfi == 0x06 && kind == CityUnionTransactionKind.recharge);
    if (verify &&
        !CityUnionFileParser.hasVerifiableWalletFields(
          record,
          profile: profile,
        )) {
      return raw('交易日期、时间或金额无法核实');
    }
    return record;
  }

  /// READ BINARY 读取透明（二进制）文件；全空数据返回 null。
  ///
  /// 首次读取使用明确长度（不再用 Le=0x00，避免部分卡片对“读到文件尾”
  /// 的解释不一致导致数据起点偏移）；成功响应不按长度丢弃或静默拼接，
  /// 由上层解析标准前缀并保留超长/短响应证据。
  Future<List<int>?> _readTransparentFile(int sfi, int length) async {
    final data = await _exchange(TUnionApdu.readBinary(sfi, le: length));
    if (data == null) return null;
    // 短成功响应也交给上层保存原始证据，不伪造有效公共信息。
    return data.length >= length && isPaddingOnly(data) ? null : data;
  }

  /// GET RESPONSE 独立修正本帧 Le。仅文件与余额读取允许 6700 / 6C00 校正。
  /// 仅依状态字提取数据。成功的空响应与拒绝（null）不同；
  /// SELECT 的 FCI 身份仍由应用选择步骤核实，不能把不匹配当作 Le 拒绝。
  Future<List<int>?> _exchange(List<int> apdu) async {
    const read = ExchangePolicy(
      correct6c00: true,
      retry6700: true,
      correctContinuationLe: true,
    );
    const select = ExchangePolicy(correctContinuationLe: true);
    final result = await _apdu.exchange(
      apdu,
      policy: switch (apdu[1]) {
        0xB0 || 0xB2 || 0x5C => read,
        _ => select,
      },
    );
    final response = result.response;
    return response != null && response.isSuccess
        ? List<int>.of(response.data)
        : null;
  }

  // ---- 卡片汇总与逐应用流水 ----

  /// 0x15 公共应用基本信息 → 新架构卡汇总（缺失字段不猜测、不覆盖）。
  DateTime? _applyToCardInfo(CardInfo info, CjT331PublicInfo? public) {
    if (public == null) return null;
    if (public.walletProfile == CuWalletProfile.chongqingLegacy) {
      info
        ..issuerCode2 = '${public.issuerCode}${public.cityCode}'
        ..currencyCode = 'CNY'
        ..timezoneOffsetMinutes = 8 * 60;
    }
    if (public.issuerCode != null) info.issuerCode = public.issuerCode!;
    final serial = public.cityCardNumber;
    if (serial != null && serial.isNotEmpty) info.cardNumber = serial;
    final city = public.displayCityCode ?? 0;
    if (city != 0) info.cityCode = city;
    // The parser preserves invalid BCD dates as raw digits for diagnostics.
    final expiry = public.fields
        .where(
          (field) => field.key == 'applicationExpiryDate' && !field.hasError,
        )
        .firstOrNull;
    final expiryDate = _dateTimeOf(expiry?.decoded, null);
    if (expiryDate != null) info.expiryDate = expiryDate;
    info.issueDate =
        _dateTimeOf(public.applicationStartDate, null) ?? info.issueDate;
    return expiryDate;
  }

  /// CU 消费、充值、异地通道 → 新架构流水（type == 2）。
  void _appendRecords(
    List<ApduRecord> records,
    List<CityUnionFileView> files,
    CuWalletProfile profile,
  ) {
    final legacy = profile == CuWalletProfile.chongqingLegacy;
    for (final f in files.whereType<CityUnionWalletTransaction>()) {
      final slot = f.recordNumber ?? f.sequence;
      final time = legacy
          ? CityUnionCodec.transactionTime(f.transactionDate, f.transactionTime)
          : f.transactionTime == null
          ? null
          : _dateTimeOf(f.transactionDate, f.transactionTime);
      records.add(
        ApduRecord()
          ..type = 2
          ..balanceDelta = legacy ? f.interpretedAmountFen! : 0
          ..label = 'CU ${CityUnionCodec.sfiLabel(f.sfi)}#$slot'
          ..timestamp = time ?? DateTime.fromMillisecondsSinceEpoch(0)
          ..response = [...LocalHex.hexToBytes(f.rawHex), 0x90, 0x00]
          ..recordNumber = slot
          ..posType = f.transactionType
          ..fileSelector = f.sfi
          ..terminalHex = f.terminalHex ?? '',
      );
    }
  }

  /// "YYYY-MM-DD" / "HH:MM:SS" 组合解析；任一非法返回 null（不猜测）。
  static DateTime? _dateTimeOf(String? date, String? time) {
    // Invalid BCD fields retain compact digits for diagnostics. Accept only
    // the parser's validated, formatted values and reject calendar rollover.
    if (date == null ||
        date.length != 10 ||
        (time != null && time.length != 8)) {
      return null;
    }
    final iso = time == null ? date : '${date}T$time';
    final parsed = DateTime.tryParse(iso);
    return parsed != null && parsed.toIso8601String().startsWith(iso)
        ? parsed
        : null;
  }

  /// 读取电子钱包余额（GET BALANCE，相对当前选中的住建部 CU 应用）。
  /// 跳过首字节；金额最高字节为 FF 且补码大于 -100000 时认负数。
  Future<void> _readBalance(List<int> selectors) async {
    for (final selector in selectors) {
      for (final cla in const [0x80, 0x00]) {
        final data = await _exchange([cla, 0x5C, 0x00, selector, 0x04]);
        if (data == null) continue;
        final key = CityUnionCodec.hexByte(selector);
        balanceResponses[key] = CityUnionCodec.hex(data);
        observations['GET BALANCE P2=$key'] = balanceResponses[key]!;
        break;
      }
    }
  }

  static int? decodeWalletBalance(String raw) {
    if (!RegExp(r'^[0-9A-Fa-f]{8}$').hasMatch(raw)) return null;
    final value = int.parse(raw.substring(2), radix: 16);
    final signed = value - 0x1000000;
    return raw.substring(2, 4).toUpperCase() == 'FF' && signed > -100000
        ? signed
        : value;
  }
}
