library;

import '../../bytes.dart';
import '../../iso7816/ber_tlv.dart';
import '../card_parser.dart';
import 'tunion_apdu.dart';
import 'tunion_codec.dart';
import 'tunion_models.dart';
import 'tunion_process_parser.dart';
import 'tunion_selection.dart';
import '../local/apdu_exchange.dart';
import '../local/local_card_models.dart';

/// 交通联合通用单元（TU）：SELECT + JT/T 978.2 完整识读（新模块主体）。
///
/// 本单元已内联原 `TUnionParser` 的全部读取实现（老模块移除）：
/// - 应用选择：MF 复位 / 交通联合电子钱包 AID / CLA 0x00、0x80 双尝试；
/// - 文件读取：0x15 / 0x16 / 0x17 / 0x18 / 0x1A / 0x1E + GET BALANCE，
///   产出 [ParsedCard]（parserId [CardParserIds.tunion]）供既有分析与展示链路；
/// - 同步回填新架构 [CardInfo] 字段与行程流水（[ApduRecord.type] == 2）。
///
/// 读取遵循 JT/T 978.2，逐条 APDU 日志由注入的 transceive 承载，
/// 保留 TU 文件读取顺序；异常时保留此前已观察到的数据。
class CommonUnitTu {
  CommonUnitTu(this._apdu, {this.onProgress, this.walletAdvertised = false});

  final ApduExchange _apdu;
  final bool walletAdvertised;

  /// 模块内部识读进度（0.0–1.0）：供统一识读流程映射为整体百分比；可空。
  final void Function(double progress)? onProgress;

  void _report(double progress) => onProgress?.call(progress);

  /// 交通部电子钱包应用 AID。
  static const List<int> walletAid = [
    0xA0,
    0x00,
    0x00,
    0x06,
    0x32,
    0x01,
    0x01,
    0x05,
  ];

  /// 交通部电子现金应用 AID。
  static const List<int> cashAid = [
    0xA0,
    0x00,
    0x00,
    0x06,
    0x32,
    0x01,
    0x01,
    0x06,
  ];

  /// Only consider direct application entries in an already returned PPSE.
  /// This is a retry hint, never a substitute for the wallet SELECT or
  /// for its identity file. No extra payment directory is selected.
  static ({bool wallet, bool cash}) directoryEntries(List<int> directory) {
    const none = (wallet: false, cash: false);
    if (directory.isEmpty) return none;
    final parsed = BerTlvParser.parse(directory);
    final fci = parsed.roots.singleOrNull;
    if (!parsed.accepted ||
        parsed.diagnostics.isNotEmpty ||
        fci == null ||
        fci.tagHex != '6F') {
      return none;
    }
    RawBerTlv? child(RawBerTlv? node, String tag) =>
        node?.children.where((c) => c.tagHex == tag).singleOrNull;
    final name = child(fci, '84');
    if (name == null || !bytesEqual(name.value, '2PAY.SYS.DDF01'.codeUnits)) {
      return none;
    }
    final entries = child(child(fci, 'A5'), 'BF0C');
    if (entries == null) return none;
    var wallet = false;
    var cash = false;
    for (final entry in entries.children) {
      if (entry.tagHex != '61') continue;
      final aid = child(entry, '4F');
      if (aid == null) continue;
      if (bytesEqual(aid.value, walletAid)) wallet = true;
      if (bytesEqual(aid.value, cashAid)) cash = true;
    }
    return (wallet: wallet, cash: cash);
  }

  static bool directoryListsWallet(List<int> directory) =>
      directoryEntries(directory).wallet;

  /// 电子钱包应用标准文件 SFI。
  static const _publicFileSfi = 0x15; // 公共应用信息文件
  static const _holderFileSfi = 0x16; // 持卡人基本信息文件
  static const _managementFileSfi = 0x17; // 管理信息文件
  static const _transactionFileSfi = 0x18; // 交易明细文件
  static const _processVarFileSfi = 0x1A; // 公共交通过程信息变长记录文件
  static const _processCycleFileSfi = 0x1E; // 公共交通过程信息循环记录文件

  /// 标准文件与记录长度（字节）。
  static const _publicFileSize = 30;
  static const _holderFileSize = 55;
  static const _managementFileSize = 60;
  static const _transactionRecordSize = 23;

  /// 交易明细为循环记录文件，最多读取 10 条。
  static const _maxTransactionRecords = 10;

  /// 变长记录文件最多 18 条记录（附录 B.2.4 记录号 1~18）。
  static const _maxVarProcessRecords = 18;

  /// 循环记录（0x1E）逐条读取的记录号物理上限（P1 单字节，协议边界）。
  static const _maxCycleRecordNumber = 0xFE;

  /// 循环记录文件（SFI 0x1E）单条记录长度：48 字节定长。
  static const _cycleRecordSize = 0x30;

  /// 变长记录文件（SFI 0x1A）记录号与记录名称对照（附录 B.2.4）。
  static const _varRecordNames = [
    '城市轨道应用信息记录', // 1
    '公共汽电车应用信息记录', // 2
    '城市水上客运应用信息记录', // 3
    '出租汽车应用信息记录', // 4
    '租赁汽车应用信息记录', // 5
    '公共自行车应用信息记录', // 6
    '停车收费应用信息记录', // 7
    '长途客运应用信息记录', // 8
    '轮渡应用信息记录', // 9
    '城际铁路应用信息记录', // 10
    '民航应用信息记录', // 11
    '高速公路收费应用信息记录', // 12
    '优惠信息记录', // 13
    '市郊铁路应用信息记录', // 14（2023 版）
    '公共充电桩应用信息记录', // 15（2023 版）
    '预留记录', // 16
    '预留记录', // 17
    '行业巡检信息记录', // 18（2023 版）
  ];

  /// 单次 READ BINARY 请求的最大长度。
  static const _readBinaryChunk = 64;

  /// 过程记录解析器：0x1E 行程解码与 0x1A 进出站记录挂载点。
  static const _processParser = TUnionProcessParser();

  /// 展示 / 日志用的模块名（与原解析器同名，保持日志连续性）。
  static const String moduleName = '交通联合电子钱包（JT/T 978.2）';

  /// 已验证身份对应的完整或部分结果；读取异常仍由调用方独立处理。
  ParsedCard? parsedCard;
  final observations = <String, String>{};
  String? transactionIssue;
  bool _transactionFileObserved = false;

  /// 最近一次读取到的交通联合卡信息（含应用序列号 / 发卡机构标识）。
  ///
  /// 即使 [read] 因应用序列号校验失败返回 null，也保留原始身份字段。
  TUnionCardInfo? _lastCardInfo;

  /// 最近一次读取的卡信息（失败时同样保留）；未读取时为 null。
  TUnionCardInfo? get lastCardInfo => _lastCardInfo;

  List<int>? _selectedAid;
  List<int>? _fciDiscretionary;
  bool _cashListed = false;
  bool get cashListed => _cashListed;

  Future<bool> select(CardInfo info, List<ApduRecord> records) async {
    _selectedAid = null;
    _fciDiscretionary = null;
    _cashListed = false;
    _lastCardInfo = null;
    parsedCard = null;
    observations.clear();
    transactionIssue = null;
    if (!await _selectApplication(walletAid)) return false;
    info.isTU = true;
    return true;
  }

  /// 完整识读：卡信息 → 余额 → 交易明细 → 过程记录。
  /// 应用未选择时返回 null（由调用方转入下一个卡型模块）。
  Future<ParsedCard?> read(CardInfo info, List<ApduRecord> records) async {
    if (_selectedAid == null) return null;

    parsedCard = null;
    _lastCardInfo = null;
    TUnionCardInfo? merged;
    final transactions = <TUnionTransaction>[];
    final variableRecords = <TUnionProcessRecord>[];
    final cycleRecords = <TUnionProcessRecord>[];
    _transactionFileObserved = false;
    transactionIssue = null;
    try {
      merged = await _readCardInfo();
      if (!_isValidTUnionSerial(merged)) {
        info.isTU = false;
        return null;
      }
      _report(0.25);
      final balance = await _readBalance();
      merged = merged!.withBalance(
        balance,
        overdraftQueryRawHex: _overdraftQueryRawHex,
      );
      _report(0.4);
      await _readTransactions(transactions);
      _report(0.6);
      await _readVarProcessRecords(variableRecords);
      _report(0.8);
      await _readCycleProcessRecords(cycleRecords);
      _report(1);
    } finally {
      // Publish the observed prefix even if a later physical exchange fails.
      // The caller retains the exception independently from this partial card.
      final observed = merged ?? _lastCardInfo;
      if (_isValidTUnionSerial(observed)) {
        parsedCard = ParsedCard(
          parserId: CardParserIds.tunion,
          parserName: moduleName,
          info: observed!,
          transactions: List.unmodifiable(transactions),
          transactionFileObserved: _transactionFileObserved,
          transitProcessRecords: List.unmodifiable([
            ...variableRecords,
            ...cycleRecords,
          ]),
          selectedAidHex: TUnionCodec.hexBytes(_selectedAid ?? const []) ?? '',
        );
        _applyToCardInfo(info, observed);
        _appendTrips(info, records, transactions);
      }
    }
    return parsedCard;
  }

  /// 校验应用序列号是否符合交通联合 IIN 标准（JT/T 978.2）：
  /// 10 字节 BCD 纯数字，去前导零后以"31"开头；
  /// 不满足时视为非交通联合卡（即使 AID SELECT 成功也拒绝认定）。
  static bool _isValidTUnionSerial(TUnionCardInfo? info) {
    final serial = info?.applicationSerial;
    if (serial == null || serial.isEmpty) return false;
    if (!RegExp(r'^[0-9]+$').hasMatch(serial)) return false;
    final trimmed = serial.replaceFirst(RegExp(r'^0+'), '');
    return trimmed.length >= 8 && trimmed.startsWith('31');
  }

  // ---- TU 应用与文件读取 ----

  Future<List<int>> _selectFile(List<int> withLe, {bool listed = false}) async {
    final result = await selectTUnionFile(_apdu, withLe, walletListed: listed);
    return result.response?.raw ?? const [];
  }

  Future<bool> _selectApplication(List<int> aid) async {
    final master = await _selectFile(TUnionApdu.selectFile(const [0x3F, 0x00]));
    final entries = directoryEntries(
      _isSuccess(master) ? _stripSw(master) : const [],
    );
    _cashListed = entries.cash;
    final listed = walletAdvertised || entries.wallet;
    for (final cla in const [0x00, 0x80]) {
      final resp = await _selectFile(
        TUnionApdu.select(aid, cla: cla),
        listed: listed,
      );
      if (!_isSuccess(resp)) continue;
      final fci = _stripSw(resp);
      if (BerTlvParser.selectedAidMatches(fci, aid) == false) continue;
      _selectedAid = aid;
      if (fci.isNotEmpty) {
        observations['SELECT FCI'] = TUnionCodec.hexBytes(fci)!;
      }
      _fciDiscretionary = extractFciDiscretionary(fci);
      return true;
    }
    // The directory can establish a missing wallet, never its balance or
    // serial. Retain only the public wallet AID on a rejected selection.
    if (listed) observations['PPSE 4F'] = compactHex(aid);
    return false;
  }

  Future<TUnionCardInfo?> _readCardInfo() async {
    final prefix = <int>[];
    List<int>? holder, management;
    try {
      await _readTransparentBytes(_publicFileSfi, _publicFileSize, prefix);
      holder = await _readTransparentFile(_holderFileSfi, _holderFileSize);
      management = await _readManagementFile();
    } finally {
      // A failed first read may still have a usable SELECT response. A failed
      // continuation may already have delivered the complete serial number.
      var public = _fileContents(prefix, _publicFileSize);
      final selected = _publicInfoFromFci();
      if (public == null ||
          (selected != null &&
              selected.length > public.length &&
              _matchesFromStart(selected, public))) {
        public = selected;
      }
      _lastCardInfo = public == null && holder == null && management == null
          ? null
          : decodeCardInfo(public, holder, management);
    }
    return _lastCardInfo;
  }

  String? _overdraftQueryRawHex;

  Future<int?> _readBalance() async {
    _overdraftQueryRawHex = null;
    final standard = await _queryBalance(0x00);
    // 零余额同样有效；P1=03 是透支数据，绝不作为钱包锚点。
    if (standard != null) return standard;
    for (final cla in const [0x80, 0x00]) {
      final resp = await _exchange(TUnionApdu.getBalance(cla: cla, p1: 0x03));
      if (!_isSuccess(resp)) continue;
      _overdraftQueryRawHex = TUnionCodec.hexBytes(_stripSw(resp));
      if (_overdraftQueryRawHex case final raw?) {
        observations['GET BALANCE P1=03'] = raw;
      }
      break;
    }
    return null;
  }

  Future<int?> _queryBalance(int p1) async {
    for (final cla in const [0x80, 0x00]) {
      final resp = await _exchange(TUnionApdu.getBalance(cla: cla, p1: p1));
      if (!_isSuccess(resp)) continue;
      final raw = TUnionCodec.hexBytes(_stripSw(resp));
      if (raw != null) {
        observations['GET BALANCE P1=${TUnionCodec.hexByte(p1)}'] = raw;
      }
      if (resp.length != 6) continue;
      return (resp[0] << 24) | (resp[1] << 16) | (resp[2] << 8) | resp[3];
    }
    return null;
  }

  Future<void> _readTransactions(List<TUnionTransaction> records) async {
    _transactionFileObserved = false;
    var nextRecord = 1;
    String? firstRaw;
    String? firstIndividualRaw;

    bool appendRows(List<int> payload, int number, {required bool bulk}) {
      final decoded = _decodeRecords(payload, firstRecordNumber: number);
      if (bulk) {
        records.addAll(decoded);
        firstRaw = records.firstOrNull?.rawHex;
        return true;
      }
      for (final record in decoded) {
        // Some cards wrap or ignore P1. Compare the complete record, never just
        // its sequence, so distinct transactions with equal sequences survive.
        if (record.rawHex == firstRaw || record.rawHex == firstIndividualRaw) {
          return false;
        }
        firstIndividualRaw ??= record.rawHex;
        records.add(record);
      }
      return true;
    }

    Future<List<int>> readAt(int number, {bool bulk = false}) async {
      try {
        return await _exchange(
          TUnionApdu.readRecord(
            _transactionFileSfi,
            number,
            mode: bulk ? 0x05 : 0x04,
          ),
        );
      } on ApduTransportException catch (error) {
        final prefix = _interruptedPrefix(error);
        if (prefix != null) {
          final source = bulk ? '批量' : '#$number';
          observations['SFI 0x18 $source（续帧中断）'] = TUnionCodec.hexBytes(
            prefix,
          )!;
          // Complete slots are usable. The response as a whole never arrived,
          // so it cannot establish an empty or successfully read file.
          final payload = _transactionPayload(prefix);
          if (payload != null) appendRows(payload, number, bulk: bulk);
        }
        rethrow;
      }
    }

    final bulk = await readAt(1, bulk: true);
    if (_isSuccess(bulk)) {
      final payload = _transactionPayload(_stripSw(bulk));
      if (payload != null) {
        _transactionFileObserved = payload.length % _transactionRecordSize == 0;
        appendRows(payload, 1, bulk: true);
        // Empty and invalid rows occupy slots; reread an incomplete tail.
        nextRecord = payload.length ~/ _transactionRecordSize + 1;
      }
    }

    for (var i = nextRecord; i <= _maxTransactionRecords;) {
      final resp = await readAt(i);
      if (!_isSuccess(resp)) break;
      final data = _stripSw(resp);
      if (data.isEmpty) break;
      final payload = _transactionPayload(data);
      // A short slot or a clipped template is not an end-of-file signal.
      // Count only this P1 and keep the original body, including any header.
      final header = payload == null ? _templateLengthInfo(data, 0)?.$1 : null;
      if (data.length - (header ?? 0) < _transactionRecordSize) {
        observations['SFI 0x18 #$i'] = TUnionCodec.hexBytes(data)!;
        transactionIssue ??= 'TU 0x18 第 $i 槽未取得完整交易';
        i++;
        continue;
      }
      if (payload == null) break;
      final slots = payload.length ~/ _transactionRecordSize;
      if (slots == 0) break;
      if (payload.length % _transactionRecordSize == 0) {
        _transactionFileObserved = true;
      }
      // Keep the existing compatibility with cards returning several records
      // even for a single-record request, including their physical slot stride.
      if (!appendRows(payload, i, bulk: false)) return;
      i += slots;
    }
  }

  Future<void> _readVarProcessRecords(List<TUnionProcessRecord> out) async {
    List<int>? firstData;
    for (var i = 1; i <= _maxVarProcessRecords; i++) {
      final resp = await _exchange(
        TUnionApdu.readRecord(_processVarFileSfi, i),
      );
      if (!_isSuccess(resp)) break;
      final data = _stripSw(resp);
      if (data.isEmpty) break;
      if (_isBlankRecord(data) && i > 2) continue;
      if (firstData != null && bytesEqual(data, firstData)) break;
      firstData ??= data;
      out.add(_buildVarProcessRecord(i, data));
    }
    if (out.isEmpty) {
      final blob = await _readWholeRecordFile(_processVarFileSfi);
      if (blob != null) {
        // A truncated next record does not invalidate a complete prefix.
        // Keep the original response as evidence, without inventing a slot
        // or decoding the suffix as an independent application record.
        out.addAll(_splitVarProcessBlob(blob.raw) ?? const []);
        final covered = out.fold<int>(0, (n, record) => n + record.raw.length);
        if (covered < blob.raw.length) out.add(blob);
      }
    }
  }

  static TUnionProcessRecord _buildVarProcessRecord(
    int number,
    List<int> data,
  ) => TUnionProcessRecord(
    sfi: _processVarFileSfi,
    recordNumber: number,
    recordNumberIsReliable: number >= 1 && number <= _maxVarProcessRecords,
    recordName: number >= 1 && number <= _varRecordNames.length
        ? _varRecordNames[number - 1]
        : '未识别记录号 $number',
    raw: data,
    railTransit: _processParser.parseRailTransit(number, data),
    busTransit: _processParser.parseBusTransit(number, data),
  );

  static List<TUnionProcessRecord>? _splitVarProcessBlob(
    List<int> blob, {
    int depth = 0,
    int firstSlot = 1,
  }) {
    if (blob.isNotEmpty && blob[0] == 0x27) {
      return _splitRecordHeaderBlob(blob);
    }
    final out = <TUnionProcessRecord>[];
    var pos = 0;
    while (pos < blob.length && blob[pos] == 0x70) {
      final info = _templateLengthInfo(blob, pos);
      if (info == null) break;
      final (headerLen, contentLen) = info;
      if (contentLen < 0x10) break;
      final start = pos + headerLen;
      if (start >= blob.length) break;
      final end = start + contentLen;
      final slot = firstSlot + out.length;
      final numbered = blob[start] == 0x27;
      final nested = blob[start] == 0x70 && depth < 2;
      if (end > blob.length) {
        // The transport can cut a combined response at 256 bytes. Only
        // independently framed children prove where a complete record ends.
        if (numbered || nested) {
          final prefix = _splitVarProcessBlob(
            blob.sublist(start),
            depth: depth + 1,
            firstSlot: slot,
          );
          if (prefix != null) out.addAll(prefix);
        }
        break;
      }
      // A template can contain one numbered application, multiple complete
      // applications, or another template. Match the parser's three layers.
      final inner = (numbered && blob[start + 2] + 3 < contentLen) || nested
          ? _splitVarProcessBlob(
              blob.sublist(start, end),
              depth: depth + 1,
              firstSlot: slot,
            )
          : null;
      if (inner == null ||
          (inner.length == 1 && inner.single.raw.length == contentLen)) {
        // A single application keeps its physical wrapper in raw evidence.
        out.add(
          _buildVarProcessRecord(
            inner?.single.recordNumber ?? (numbered ? blob[start + 1] : slot),
            blob.sublist(pos, end),
          ),
        );
      } else {
        // The caller retains the original response alongside these slices.
        out.addAll(inner);
      }
      pos = end;
    }
    return out.isEmpty ? null : out;
  }

  static List<TUnionProcessRecord>? _splitRecordHeaderBlob(List<int> blob) {
    final out = <TUnionProcessRecord>[];
    var pos = 0;
    while (pos + 3 <= blob.length && blob[pos] == 0x27) {
      final contentLength = blob[pos + 2];
      if (contentLength < 0x10) break;
      final end = pos + 3 + contentLength;
      if (end > blob.length) break;
      // An explicit, unknown record number cannot acquire another
      // application's layout solely by its position in this response.
      out.add(_buildVarProcessRecord(blob[pos + 1], blob.sublist(pos, end)));
      pos = end;
    }
    return out.isEmpty ? null : out;
  }

  static (int, int)? _templateLengthInfo(List<int> data, int pos) {
    if (pos + 1 >= data.length || data[pos] != 0x70) return null;
    var p = pos + 1;
    var len = data[p++];
    if (len == 0x81) {
      if (p >= data.length) return null;
      len = data[p++];
    } else if (len == 0x82) {
      if (p + 1 >= data.length) return null;
      len = (data[p] << 8) | data[p + 1];
      p += 2;
    } else if (len >= 0x80) {
      return null;
    }
    if (len == 0) return null;
    return (p - pos, len);
  }

  Future<void> _readCycleProcessRecords(List<TUnionProcessRecord> out) async {
    final blob = await _readWholeRecordFile(_processCycleFileSfi);
    var nextRecord = 1;
    List<int>? firstData;
    final unconfirmed = <TUnionProcessRecord>[];
    if (blob != null) {
      final split = _splitCycleRecords(blob.raw);
      if (split == null) {
        // Retry the original physical slots as before. Preserve independently
        // valid records after a bad first slot or before a truncated suffix.
        unconfirmed.addAll(
          _splitCycleRecords(blob.raw, keepPrefix: true) ?? const [],
        );
        if (unconfirmed.isNotEmpty) {
          out.addAll(unconfirmed);
          if (unconfirmed.length * _cycleRecordSize < blob.raw.length) {
            out.add(blob);
          }
        }
      } else {
        out.addAll(split);
        if (blob.raw.first != 0x70) {
          // A successful READ RECORD(S) may contain only a response-sized
          // prefix. Count raw slots, including blanks, before continuing.
          nextRecord = blob.raw.length ~/ _cycleRecordSize + 1;
          if (split.isNotEmpty) firstData = split.first.raw;
        } else {
          // Templates have compatibility numbering, not proven physical P1.
          // Confirm them one at a time without discarding the bulk prefix.
          unconfirmed.addAll(split);
        }
      }
    }

    try {
      for (var i = nextRecord; i <= _maxCycleRecordNumber; i++) {
        final resp = await _exchange(
          TUnionApdu.readRecord(_processCycleFileSfi, i),
        );
        if (!_isSuccess(resp)) break;
        final data = _stripSw(resp);
        if (data.isEmpty) break;
        final payload = _singleCyclePayload(data);
        if (payload == null) {
          // A malformed or multi-record response does not prove a single
          // physical slot. Retain it for diagnostics and stop this scan.
          out.add(
            TUnionProcessRecord(
              sfi: _processCycleFileSfi,
              recordNumber: i,
              recordNumberIsReliable: false,
              recordName: '循环记录 $i（响应长度异常）',
              raw: data,
            ),
          );
          break;
        }
        if (_isBlankRecord(payload)) continue;
        final confirmed = unconfirmed.indexWhere((bulk) {
          final body = _singleCyclePayload(bulk.raw);
          return body != null && bytesEqual(payload, body);
        });
        // A duplicate already observed in the template is still a distinct
        // candidate to confirm. Only an unaccounted first-record repeat wraps.
        if (confirmed < 0 &&
            firstData != null &&
            bytesEqual(payload, firstData)) {
          break;
        }
        firstData ??= payload;
        final record = TUnionProcessRecord(
          sfi: _processCycleFileSfi,
          recordNumber: i,
          recordName: '循环记录 $i',
          raw: data,
          trip: _processParser.parseCycleTrip(data),
        );
        if (confirmed >= 0) {
          final bulk = unconfirmed.removeAt(confirmed);
          out[out.indexOf(bulk)] = record;
        } else {
          out.add(record);
        }
      }
    } finally {
      // read() publishes this prefix even when a later exchange disconnects.
      if (out.isEmpty && blob != null) out.add(blob);
    }
  }

  static List<int>? _singleCyclePayload(List<int> data) {
    for (var depth = 0; depth <= 3; depth++) {
      if (data.isEmpty) return null;
      if (data.first != 0x70) {
        return data.length == _cycleRecordSize ? data : null;
      }
      final info = _templateLengthInfo(data, 0);
      if (info == null) return null;
      final (header, length) = info;
      if (header + length != data.length) return null;
      data = data.sublist(header);
    }
    return null;
  }

  List<TUnionProcessRecord>? _splitCycleRecords(
    List<int> blob, {
    int depth = 0,
    bool keepPrefix = false,
  }) {
    if (depth > 3 || blob.length < _cycleRecordSize) return null;
    // Some cards wrap each record, others wrap the complete cyclic file.
    // Respect TLV boundaries before applying the 48-byte record stride.
    if (blob[0] == 0x70) {
      final out = <TUnionProcessRecord>[];
      var pos = 0;
      while (pos < blob.length) {
        final info = _templateLengthInfo(blob, pos);
        if (info == null) {
          if (keepPrefix) break;
          return null;
        }
        final (header, length) = info;
        final start = pos + header;
        final end = start + length;
        final truncated = end > blob.length;
        if (truncated) {
          if (!keepPrefix) return null;
          // A clipped outer template can still contain complete templates
          // or a declared whole number of fixed-size records. Never round
          // down an incompatible length to make an apparent trip fit.
          if (start >= blob.length ||
              (blob[start] != 0x70 && length % _cycleRecordSize != 0)) {
            break;
          }
        }
        final records = _splitCycleRecords(
          blob.sublist(start, truncated ? blob.length : end),
          depth: depth + 1,
          keepPrefix: truncated,
        );
        if (records == null) {
          if (truncated) break;
          return null;
        }
        for (final record in records) {
          out.add(
            TUnionProcessRecord(
              sfi: _processCycleFileSfi,
              recordNumber: out.length + 1,
              // This compatibility path renumbers decoded child items. A
              // skipped blank inside a wrapper may have occupied a raw slot.
              recordNumberIsReliable: false,
              recordName: '循环记录 ${out.length + 1}',
              raw: length == _cycleRecordSize
                  ? blob.sublist(pos, end)
                  : record.raw,
              trip: record.trip,
            ),
          );
        }
        pos = end;
      }
      // Validate the complete file once. A single bad clock in an otherwise
      // well-framed child must not invalidate its siblings or lose their raw data.
      if (depth == 0 && out.isNotEmpty && out.every((r) => r.trip == null)) {
        return null;
      }
      return out;
    }
    if (!keepPrefix && blob.length % _cycleRecordSize != 0) return null;
    final out = <TUnionProcessRecord>[];
    for (
      var offset = 0;
      offset + _cycleRecordSize <= blob.length;
      offset += _cycleRecordSize
    ) {
      final data = blob.sublist(offset, offset + _cycleRecordSize);
      if (_isBlankRecord(data)) continue;
      final trip = _processParser.parseCycleTrip(data);
      if (depth == 0 && !keepPrefix && out.isEmpty && trip == null) {
        return null;
      }
      out.add(
        TUnionProcessRecord(
          sfi: _processCycleFileSfi,
          recordNumber: offset ~/ _cycleRecordSize + 1,
          recordNumberIsReliable: !keepPrefix,
          recordName: '循环记录 ${offset ~/ _cycleRecordSize + 1}',
          raw: data,
          trip: trip,
        ),
      );
    }
    if (depth == 0 && keepPrefix && out.every((r) => r.trip == null)) {
      return null;
    }
    return out;
  }

  Future<TUnionProcessRecord?> _readWholeRecordFile(int sfi) async {
    final resp = await _exchange(
      TUnionApdu.readRecord(sfi, 1, mode: 0x05, le: 0x00),
    );
    if (!_isSuccess(resp)) return null;
    final data = _stripSw(resp);
    if (data.isEmpty || _isBlankRecord(data)) return null;
    return TUnionProcessRecord(
      sfi: sfi,
      recordNumber: 0,
      recordName: '整体数据（未能按记录序号切分）',
      raw: data,
    );
  }

  List<TUnionTransaction> _decodeRecords(
    List<int> payload, {
    int firstRecordNumber = 1,
  }) {
    final out = <TUnionTransaction>[];
    for (
      var s = 0;
      s + _transactionRecordSize <= payload.length &&
          firstRecordNumber + s ~/ _transactionRecordSize <=
              _maxTransactionRecords;
      s += _transactionRecordSize
    ) {
      final record = decodeWalletTransaction(
        payload.sublist(s, s + _transactionRecordSize),
        recordNumber: firstRecordNumber + s ~/ _transactionRecordSize,
      );
      if (record != null) out.add(record);
    }
    return out;
  }

  Future<List<int>?> _readTransparentFile(int sfi, int length) async {
    final out = <int>[];
    await _readTransparentBytes(sfi, length, out);
    return _fileContents(out, length);
  }

  /// The engine keeps the last assembled 61xx prefix when GET RESPONSE
  /// fails. The failed frame itself and its status bytes are never file data.
  static List<int>? _interruptedPrefix(ApduTransportException error) {
    final result = error.result;
    final response = result.response;
    if (!error.failure.stopsSession ||
        response == null ||
        response.sw1 != 0x61 ||
        response.data.isEmpty ||
        result.frames.last.command[1] != 0xC0) {
      return null;
    }
    return response.data;
  }

  Future<void> _readTransparentBytes(int sfi, int length, List<int> out) async {
    try {
      final whole = await _exchange(
        TUnionApdu.readBinary(sfi, offset: 0, le: 0x00),
      );
      if (_isSuccess(whole)) {
        out.addAll(_stripSw(whole));
      }

      while (out.length < length) {
        final want = (length - out.length) > _readBinaryChunk
            ? _readBinaryChunk
            : length - out.length;
        final resp = await _exchange(
          TUnionApdu.readBinary(sfi, offset: out.length, le: want),
        );
        if (!_isSuccess(resp)) break;
        final chunk = _stripSw(resp);
        if (chunk.isEmpty) break;
        if (_matchesFromStart(out, chunk)) break;
        out.addAll(chunk);
        if (chunk.length < want) break;
      }
    } on ApduTransportException catch (error) {
      final prefix = _interruptedPrefix(error);
      if (prefix != null && !_matchesFromStart(out, prefix)) {
        out.addAll(prefix);
      }
      rethrow;
    } finally {
      if (out.isNotEmpty) {
        observations['SFI 0x${TUnionCodec.hexByte(sfi)}'] =
            TUnionCodec.hexBytes(out)!;
      }
    }
  }

  static List<int>? _fileContents(List<int> out, int length) {
    if (out.isEmpty) return null;
    final data = out.length > length ? out.sublist(0, length) : out;
    if (data.every((b) => b == 0x00 || b == 0xFF)) return null;
    return data;
  }

  Future<List<int>?> _readManagementFile() async {
    final binary = await _readTransparentFile(
      _managementFileSfi,
      _managementFileSize,
    );
    if (binary != null) return binary;

    for (var i = 1; i <= 10; i++) {
      final resp = await _exchange(
        TUnionApdu.readRecord(_managementFileSfi, i),
      );
      if (!_isSuccess(resp)) break;
      final data = _stripSw(resp);
      if (data.length >= 11 && data.any((b) => b != 0x00 && b != 0xFF)) {
        observations['SFI 0x17 #$i'] = TUnionCodec.hexBytes(data)!;
        return data;
      }
    }
    return null;
  }

  List<int>? _publicInfoFromFci() {
    final data = _fciDiscretionary;
    if (data == null || data.length < 12) return null;
    final info = data.length >= _publicFileSize
        ? data.sublist(0, _publicFileSize)
        : data;
    if (info.every((b) => b == 0x00 || b == 0xFF)) return null;
    return info;
  }

  /// Public information embedded in the selected TU application's FCI.
  static List<int>? extractFciDiscretionary(List<int> fci) {
    if (fci.isEmpty) return null;
    return _findTlvValue(fci, 0x9F0C) ?? _findTlvValue(fci, 0xBF0C);
  }

  static List<int>? _findTlvValue(List<int> data, int wanted) {
    var pos = 0;
    while (pos < data.length) {
      final first = data[pos];
      if (first == 0x00 || first == 0xFF) {
        pos++;
        continue;
      }
      var tag = first;
      pos++;
      if ((first & 0x1F) == 0x1F) {
        while (pos < data.length && (data[pos - 1] & 0x80) != 0) {
          tag = (tag << 8) | data[pos];
          pos++;
          if (tag > 0xFFFF) return null;
        }
      }
      if (pos >= data.length) return null;
      var len = data[pos++];
      if (len == 0x81 && pos < data.length) {
        len = data[pos++];
      } else if (len == 0x82 && pos + 1 < data.length) {
        len = (data[pos] << 8) | data[pos + 1];
        pos += 2;
      } else if (len > 0x82) {
        return null;
      }
      if (pos + len > data.length) return null;
      final value = data.sublist(pos, pos + len);
      if (tag == wanted) return value;
      if ((first & 0x20) != 0) {
        final nested = _findTlvValue(value, wanted);
        if (nested != null) return nested;
      }
      pos += len;
    }
    return null;
  }

  /// Pure decoder shared with local diagnostics; never performs card I/O.
  static TUnionCardInfo decodeCardInfo(
    List<int>? public,
    List<int>? holder,
    List<int>? management,
  ) {
    String? issuerId, appTypeId, appVersion, applicationSerial, issuerFci;
    DateTime? effectiveDate, expireDate;
    if (public != null) {
      issuerId = TUnionCodec.hexBytes(_sub(public, 0, 8));
      appTypeId = public.length > 8 ? TUnionCodec.hexByte(public[8]) : null;
      appVersion = public.length > 9 ? TUnionCodec.hexByte(public[9]) : null;
      if (public.length >= 20) {
        applicationSerial = TUnionCodec.hexBytes(public.sublist(10, 20));
      }
      effectiveDate = TUnionCodec.parseBcdDate(_sub(public, 20, 4));
      expireDate = TUnionCodec.parseBcdDate(_sub(public, 24, 4));
      issuerFci = TUnionCodec.hexBytes(_sub(public, 28, 2));
    }

    String? cardTypeId, employeeFlag, holderName, idNumber, idType;
    if (holder != null) {
      cardTypeId = holder.isEmpty ? null : TUnionCodec.hexByte(holder[0]);
      employeeFlag = holder.length > 1 ? TUnionCodec.hexByte(holder[1]) : null;
      holderName = TUnionCodec.hexBytes(_sub(holder, 2, 20));
      idNumber = TUnionCodec.hexBytes(_sub(holder, 22, 32));
      idType = holder.length > 54 ? TUnionCodec.hexByte(holder[54]) : null;
    }

    String? countryCode, provinceCode, cityCode, interopCardType, cardKind;
    if (management != null) {
      countryCode = TUnionCodec.hexBytes(_sub(management, 0, 4));
      provinceCode = TUnionCodec.hexBytes(_sub(management, 4, 2));
      cityCode = TUnionCodec.hexBytes(_sub(management, 6, 2));
      interopCardType = TUnionCodec.hexBytes(_sub(management, 8, 2));
      cardKind = management.length > 10
          ? TUnionCodec.hexByte(management[10])
          : null;
    }

    return TUnionCardInfo(
      issuerId: issuerId,
      appTypeId: appTypeId,
      appVersion: appVersion,
      applicationSerial: applicationSerial,
      effectiveDate: effectiveDate,
      expireDate: expireDate,
      issuerFci: issuerFci,
      cardTypeId: cardTypeId,
      employeeFlag: employeeFlag,
      holderName: holderName,
      idNumber: idNumber,
      idType: idType,
      countryCode: countryCode,
      provinceCode: provinceCode,
      cityCode: cityCode,
      interopCardType: interopCardType,
      cardKind: cardKind,
    );
  }

  static TUnionTransaction? decodeWalletTransaction(
    List<int> data, {
    required int recordNumber,
    DateTime Function(int, int, int, int, int, int) localCalendar =
        DateTime.new,
  }) {
    final payload = _transactionPayload(data);
    if (payload == null || payload.length < _transactionRecordSize) return null;
    if (payload.every((b) => b == 0x00)) return null;
    final civil = TUnionCodec.parseBcdDateTime(
      payload.sublist(16, 23),
      utcOffsetMinutes: 0,
    );
    if (civil == null) return null;
    final local = localCalendar(
      civil.year,
      civil.month,
      civil.day,
      civil.hour,
      civil.minute,
      civil.second,
    );
    // Calendar construction can roll forward during a gap in the device's zone.
    final gap = !local.isAtSameMomentAs(civil.subtract(local.timeZoneOffset));

    return TUnionTransaction(
      recordNumber: recordNumber,
      sequence: (payload[0] << 8) | payload[1],
      overdraftLimitFen: (payload[2] << 16) | (payload[3] << 8) | payload[4],
      amountFen:
          (payload[5] << 24) |
          (payload[6] << 16) |
          (payload[7] << 8) |
          payload[8],
      rawType: payload[9],
      terminalId:
          TUnionCodec.bcdString(payload.sublist(10, 16)) ??
          TUnionCodec.hexBytes(payload.sublist(10, 16)) ??
          '',
      time: gap ? civil : local,
      wallClockUsesUtcCarrier: gap,
      rawHex: TUnionCodec.hexBytes(payload),
    );
  }

  static List<int>? _transactionPayload(List<int> data) {
    if (data.length < _transactionRecordSize || data.first != 0x70) {
      return data;
    }
    // Both a sequence number and a record template can start with 70.
    bool hasClock(int start) =>
        TUnionCodec.parseBcdDateTime(
          data.sublist(start + 16, start + 23),
          utcOffsetMinutes: 0,
        ) !=
        null;
    final payload = <int>[];
    var pos = 0;
    while (pos < data.length) {
      final template = _templateLengthInfo(data, pos);
      if (template == null) break;
      final (header, length) = template;
      if (length % _transactionRecordSize != 0) break;
      final start = pos + header;
      final end = start + length;
      if (end > data.length) {
        // A clipped file template may be the first response. Count slots from
        // its body, including blanks, only if the alignment can be verified.
        bool hasCompleteClock(int offset) {
          while (offset + _transactionRecordSize <= data.length) {
            if (hasClock(offset)) return true;
            offset += _transactionRecordSize;
          }
          return false;
        }

        final wrapped = hasCompleteClock(start);
        final flat = hasCompleteClock(pos);
        if (flat && !wrapped) break;
        if (flat || !wrapped && payload.isEmpty) {
          return payload.isEmpty ? null : payload;
        }
        payload.addAll(data.getRange(start, data.length));
        return payload;
      }
      final rawClock = hasClock(pos);
      final wrappedClock = hasClock(start);
      if (rawClock) {
        // Two valid alignments need a separate physical-slot response. Retain
        // the preceding slots and let the caller reread from this position.
        if (wrappedClock) return payload.isEmpty ? null : payload;
        break;
      }
      if (!wrappedClock &&
          end < data.length &&
          _templateLengthInfo(data, end) == null) {
        break;
      }
      payload.addAll(data.getRange(start, end));
      pos = end;
    }
    if (payload.isEmpty) return data;
    payload.addAll(data.getRange(pos, data.length));
    return payload;
  }

  /// 收发 APDU：自动处理 6CXX 重发与 61XX 链式响应（支持多段，段数上限 32）。
  Future<List<int>> _exchange(List<int> apdu) => _apdu.exchangeTransit(apdu);

  bool _isSuccess(List<int> resp) => ApduSw.isSuccess(resp);

  static List<int> _stripSw(List<int> resp) =>
      resp.length >= 2 ? resp.sublist(0, resp.length - 2) : const [];

  static bool _isBlankRecord(List<int> d) =>
      d.every((b) => b == 0x00 || b == 0xFF);

  static bool _matchesFromStart(List<int> data, List<int> chunk) {
    if (data.length < chunk.length) return false;
    for (var i = 0; i < chunk.length; i++) {
      if (data[i] != chunk[i]) return false;
    }
    return true;
  }

  static List<int> _sub(List<int> d, int start, int len) {
    if (d.length <= start) return const [];
    final end = (start + len).clamp(start, d.length);
    return d.sublist(start, end);
  }

  // ---- 新架构回填（保持不变） ----

  /// 将 JT/T 978.2 解析结果回填新架构卡汇总（不猜测缺失字段）。
  void _applyToCardInfo(CardInfo info, TUnionCardInfo c) {
    if (c.issuerId != null) info.issuerCode = c.issuerId!;
    final number = c.displayCardNumber ?? c.applicationSerial;
    if (number != null) info.cardNumber = number;
    final city = _cityCodeOf(c.cityCode);
    if (city != 0) info.cityCode = city;
    if (c.balanceFen != null) info.balance = c.balanceFen!;
    info.issueDate = c.effectiveDate ?? info.issueDate;
    info.expiryDate = c.expireDate ?? info.expiryDate;
  }

  /// 0x18 交易明细 → 新架构流水（type == 2）。
  void _appendTrips(
    CardInfo info,
    List<ApduRecord> records,
    List<TUnionTransaction> transactions,
  ) {
    for (final t in transactions) {
      records.add(
        ApduRecord()
          ..type = 2
          ..label = 'TU 0x18#${t.sequence}'
          ..timestamp = t.time
          ..terminalHex = t.terminalId
          ..cityCode = info.cityCode
          ..balanceDelta = t.isConsume
              ? -t.amountFen
              : (t.isRecharge ? t.amountFen : 0),
      );
    }
  }

  static int _cityCodeOf(String? raw) {
    if (raw == null || raw.isEmpty) return 0;
    return int.tryParse(raw) ?? int.tryParse(raw, radix: 16) ?? 0;
  }
}
