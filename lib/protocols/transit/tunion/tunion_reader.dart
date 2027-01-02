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
  CommonUnitTu(this._apdu, {this.walletAdvertised = false});

  final ApduExchange _apdu;
  final bool walletAdvertised;

  static const _aidPrefix = [0xA0, 0x00, 0x00, 0x06, 0x32, 0x01, 0x01];

  /// 交通部电子钱包应用 AID。
  static const List<int> walletAid = [..._aidPrefix, 0x05];

  /// 交通部电子现金应用 AID。
  static const List<int> cashAid = [..._aidPrefix, 0x06];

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
      final balance = await _readBalance();
      merged = merged!.withBalance(
        balance,
        overdraftQueryRawHex: _overdraftQueryRawHex,
      );
      await _readTransactions(transactions);
      await _readVarProcessRecords(variableRecords);
      await _readCycleProcessRecords(cycleRecords);
      await _readBenefitEvidence(merged, transactions.length);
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

  Future<List<int>?> _selectFile(
    List<int> withLe, {
    bool listed = false,
  }) async {
    final result = await selectTUnionFile(_apdu, withLe, walletListed: listed);
    final response = result.response;
    return response != null && response.isSuccess ? response.data : null;
  }

  Future<bool> _selectApplication(List<int> aid) async {
    final master = await _selectFile(TUnionApdu.selectFile(const [0x3F, 0x00]));
    final entries = directoryEntries(master ?? const []);
    _cashListed = entries.cash;
    final listed = walletAdvertised || entries.wallet;
    for (final cla in const [0x00, 0x80]) {
      final fci = await _selectFile(
        TUnionApdu.select(aid, cla: cla),
        listed: listed,
      );
      if (fci == null || BerTlvParser.selectedAidMatches(fci, aid) == false) {
        continue;
      }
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
    for (final p1 in const [0x00, 0x03]) {
      for (final cla in const [0x80, 0x00]) {
        final resp = await _exchange(TUnionApdu.getBalance(cla: cla, p1: p1));
        if (!ApduSw.isSuccess(resp)) continue;
        final raw = TUnionCodec.hexBytes(ApduSw.data(resp));
        if (raw != null) {
          observations['GET BALANCE P1=${TUnionCodec.hexByte(p1)}'] = raw;
        }
        // 零余额同样有效；P1=03 的首次成功响应只记录透支证据。
        if (p1 == 0x03) {
          _overdraftQueryRawHex = raw;
          return null;
        }
        if (resp.length == 6) return TUnionCodec.beInt(resp, 0, 4);
      }
    }
    return null;
  }

  Future<List<int>> _readRecord(int sfi, int number, {bool bulk = false}) =>
      _exchange(TUnionApdu.readRecord(sfi, number, mode: bulk ? 0x05 : 0x04));

  // A rejected record is distinct from a successful empty slot.
  static List<int>? _recordData(List<int> response) =>
      ApduSw.isSuccess(response) ? ApduSw.data(response) : null;

  /// Optional files belong to the selected TU wallet, never the CU or cash
  /// applications. A rejected slot is a local miss; a broken NFC exchange
  /// still terminates I/O through the normal partial-capture path above.
  Future<void> _readBenefitEvidence(TUnionCardInfo info, int shortRows) async {
    final public = observations['SFI 0x15'];
    if (public == null ||
        public.length < 40 ||
        public.substring(20, 40) != info.applicationSerial) {
      return;
    }
    Future<bool> slot(String region, int sfi, int number, int length) async {
      final raw = _recordData(
        await _exchange(TUnionApdu.readRecord(sfi, number, le: length)),
      );
      if (raw == null || raw.length != length || isPaddingOnly(raw)) {
        return false;
      }
      observations['benefit.$region.${TUnionCodec.hexByte(sfi)}.$number'] =
          compactHex(raw);
      return true;
    }

    // Use the issuer bytes directly, not the management/acceptance city.
    switch (public.substring(4, 8)) {
      case '2900':
        await slot('sh', 0x10, 2, 16);
        await slot('sh', 0x11, 2, 16);
        if (shortRows > 0) {
          await slot('sh', 0x11, 1, 16);
          await slot('sh', 0x14, 4, 16);
          await slot('sh', 0x14, 5, 16);
        }
        // One auxiliary row can match at most one short wallet transaction.
        for (var i = 1; i <= shortRows && i <= _maxTransactionRecords; i++) {
          if (!await slot('sh', 0x07, i, 16)) break;
        }
      case '1000':
        await slot('bj', 0x08, 1, 50);
      case '3010':
        await slot('nj', 0x07, 1, 64);
        await slot('nj', 0x07, 2, 64);
    }
  }

  Future<void> _readTransactions(List<TUnionTransaction> records) async {
    _transactionFileObserved = false;
    var nextRecord = 1;
    String? firstRaw;
    String? firstIndividualRaw;

    bool appendRows(List<int> payload, int number, {required bool bulk}) {
      final slots = payload.length ~/ _transactionRecordSize;
      for (var i = 0; i < slots && number + i <= _maxTransactionRecords; i++) {
        final offset = i * _transactionRecordSize;
        final record = decodeWalletTransaction(
          payload.sublist(offset, offset + _transactionRecordSize),
          recordNumber: number + i,
        );
        if (record == null) continue;
        // Some cards wrap or ignore P1. Compare the complete record, never just
        // its sequence, so distinct transactions with equal sequences survive.
        if (!bulk) {
          if (record.rawHex == firstRaw ||
              record.rawHex == firstIndividualRaw) {
            return false;
          }
          firstIndividualRaw ??= record.rawHex;
        }
        records.add(record);
      }
      if (bulk) firstRaw = records.firstOrNull?.rawHex;
      return true;
    }

    Future<List<int>?> readAt(int number, {bool bulk = false}) async {
      try {
        return _recordData(
          await _readRecord(_transactionFileSfi, number, bulk: bulk),
        );
      } on ApduTransportException catch (error) {
        final prefix = error.interruptedPrefix;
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
    final batch = bulk == null ? null : _transactionPayload(bulk);
    if (batch != null) {
      _transactionFileObserved = batch.length % _transactionRecordSize == 0;
      appendRows(batch, 1, bulk: true);
      // Empty and invalid rows occupy slots; reread an incomplete tail.
      nextRecord = batch.length ~/ _transactionRecordSize + 1;
    }

    for (var i = nextRecord; i <= _maxTransactionRecords;) {
      final data = await readAt(i);
      if (data == null || data.isEmpty) break;
      final payload = _transactionPayload(data);
      // Short and ambiguous replies establish only the requested P1.
      // Neither proves end of file or the alignment of a transaction.
      if (payload == null || payload.length < _transactionRecordSize) {
        observations['SFI 0x18 #$i'] = TUnionCodec.hexBytes(data)!;
        transactionIssue ??= 'TU 0x18 第 $i 槽未能确认完整交易';
        i++;
        continue;
      }
      final slots = payload.length ~/ _transactionRecordSize;
      if (payload.length % _transactionRecordSize == 0) {
        _transactionFileObserved = true;
      }
      // Keep the existing compatibility with cards returning several records
      // even for a single-record request, including their physical slot stride.
      if (!appendRows(payload, i, bulk: false)) return;
      i += slots;
    }
  }

  Future<List<int>?> _readProcessSlot(int sfi, int number) async {
    try {
      return _recordData(await _readRecord(sfi, number));
    } on ApduTransportException catch (error) {
      // Even a full-looking slot can be the start of a longer reply. Keep
      // the bytes as evidence only and let the caller stop the session.
      if (error.interruptedPrefix case final prefix?) {
        observations['SFI 0x${TUnionCodec.hexByte(sfi)} #$number（续帧中断）'] =
            TUnionCodec.hexBytes(prefix)!;
      }
      rethrow;
    }
  }

  Future<void> _readVarProcessRecords(List<TUnionProcessRecord> out) async {
    List<int>? firstData;
    for (var i = 1; i <= _maxVarProcessRecords; i++) {
      final data = await _readProcessSlot(_processVarFileSfi, i);
      if (data == null || data.isEmpty) break;
      if (i > 2 && isPaddingOnly(data)) continue;
      if (firstData != null && bytesEqual(data, firstData)) break;
      firstData ??= data;
      out.add(_buildVarProcessRecord(i, data));
    }
    if (out.isEmpty) {
      final blob = await _readWholeRecordFile(_processVarFileSfi, out);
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
      final info = TUnionCodec.recordTemplateAt(blob, pos);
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

  Future<void> _readCycleProcessRecords(List<TUnionProcessRecord> out) async {
    final blob = await _readWholeRecordFile(_processCycleFileSfi, out);
    var nextRecord = 1;
    List<int>? firstData;
    List<int>? previousShort;
    final unconfirmed = <TUnionProcessRecord>[];
    if (blob != null) {
      final split = _splitCycleRecords(blob.raw);
      // Retry physical slots after a bad first slot or truncated suffix.
      // Wrapped records have compatibility numbering, not proven physical P1.
      final items =
          split ??
          _splitCycleRecords(blob.raw, keepPrefix: true) ??
          const <TUnionProcessRecord>[];
      out.addAll(items);
      if (split != null && blob.raw.first != 0x70) {
        // A successful READ RECORD(S) may contain only a response-sized
        // prefix. Count raw slots, including blanks, before continuing.
        nextRecord = blob.raw.length ~/ _cycleRecordSize + 1;
        firstData = items.firstOrNull?.raw;
      } else {
        unconfirmed.addAll(items);
        if (split == null &&
            items.isNotEmpty &&
            items.length * _cycleRecordSize < blob.raw.length) {
          out.add(blob);
        }
      }
    }

    try {
      for (var i = nextRecord; i <= _maxCycleRecordNumber; i++) {
        final data = await _readProcessSlot(_processCycleFileSfi, i);
        if (data == null || data.isEmpty) break;
        final payload = _singleCyclePayload(data);
        if (payload == null || payload.length < _cycleRecordSize) {
          out.add(
            _cycleRecord(i, data, null, reliable: false, suffix: '（响应长度异常）'),
          );
          // A short value occupies this P1 only. Stop on unframed or multiple
          // records, or a chip returning the same short reply for every P1.
          if (payload == null) break;
          transactionIssue ??= 'TU 0x1E 第 $i 槽未取得完整循环记录';
          if (previousShort != null && bytesEqual(previousShort, data)) break;
          previousShort = data;
          continue;
        }
        previousShort = null;
        if (isPaddingOnly(payload)) continue;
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
        final trip = _processParser.parseCycleTrip(data);
        final record = _cycleRecord(i, data, trip);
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

  static TUnionProcessRecord _cycleRecord(
    int number,
    List<int> raw,
    TUnionTripRecord? trip, {
    bool reliable = true,
    String suffix = '',
  }) => TUnionProcessRecord(
    sfi: _processCycleFileSfi,
    recordNumber: number,
    recordNumberIsReliable: reliable,
    recordName: '循环记录 $number$suffix',
    raw: raw,
    trip: trip,
  );

  /// Keeps a short slot distinct from an ambiguous or oversized response.
  /// Only a full 48-byte payload can confirm a candidate or produce a trip.
  static List<int>? _singleCyclePayload(List<int> data) {
    for (var depth = 0; depth <= 3; depth++) {
      if (data.isEmpty) return null;
      if (data.first != 0x70) {
        return data.length <= _cycleRecordSize ? data : null;
      }
      final info = TUnionCodec.recordTemplateAt(data, 0, allowEmpty: true);
      if (info == null) return null;
      final (header, length) = info;
      if (length == _cycleRecordSize && header + length > data.length) {
        return data.sublist(header);
      }
      if (header + length != data.length) return null;
      if (length == 0) return const [];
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
        final info = TUnionCodec.recordTemplateAt(
          blob,
          pos,
          allowEmpty: keepPrefix,
        );
        if (info == null) {
          if (keepPrefix) break;
          return null;
        }
        final (header, length) = info;
        final start = pos + header;
        final end = start + length;
        if (length == 0) {
          // A definite empty child has no payload, but its header identifies
          // the next sibling even when the empty child ends the response.
          pos = end;
          continue;
        }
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
          // A complete nested envelope can still contain a malformed child.
          // Never truncate a complete flat value to a multiple of 48 bytes.
          keepPrefix: truncated || (keepPrefix && blob[start] == 0x70),
        );
        if (records == null) {
          if (!keepPrefix) return null;
          if (truncated) break;
          // A valid TLV boundary isolates this bad child from its siblings.
          pos = end;
          continue;
        }
        for (final record in records) {
          out.add(
            _cycleRecord(
              out.length + 1,
              length == _cycleRecordSize ? blob.sublist(pos, end) : record.raw,
              record.trip,
              // This compatibility path renumbers decoded child items. A
              // skipped blank inside a wrapper may have occupied a raw slot.
              reliable: false,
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
      if (isPaddingOnly(data)) continue;
      final trip = _processParser.parseCycleTrip(data);
      if (depth == 0 && !keepPrefix && out.isEmpty && trip == null) {
        return null;
      }
      out.add(
        _cycleRecord(
          offset ~/ _cycleRecordSize + 1,
          data,
          trip,
          reliable: !keepPrefix,
        ),
      );
    }
    if (depth == 0 && keepPrefix && out.every((r) => r.trip == null)) {
      return null;
    }
    return out;
  }

  Future<TUnionProcessRecord?> _readWholeRecordFile(
    int sfi,
    List<TUnionProcessRecord> out,
  ) async {
    final List<int>? data;
    try {
      data = _recordData(await _readRecord(sfi, 1, bulk: true));
    } on ApduTransportException catch (error) {
      final prefix = error.interruptedPrefix;
      if (prefix != null) {
        observations['SFI 0x${TUnionCodec.hexByte(sfi)} 批量（续帧中断）'] =
            TUnionCodec.hexBytes(prefix)!;
        // Only complete children can survive an interrupted transfer. Do not
        // expose an unfinished bulk response as a standalone rail record.
        final records = switch (sfi) {
          _processVarFileSfi => _splitVarProcessBlob(prefix),
          _processCycleFileSfi => _splitCycleRecords(prefix, keepPrefix: true),
          _ => null,
        };
        if (records != null) out.addAll(records);
      }
      rethrow;
    }
    if (data == null || isPaddingOnly(data)) return null;
    return TUnionProcessRecord(
      sfi: sfi,
      recordNumber: 0,
      recordName: '整体数据（未能按记录序号切分）',
      raw: data,
    );
  }

  Future<List<int>?> _readTransparentFile(int sfi, int length) async {
    final out = <int>[];
    await _readTransparentBytes(sfi, length, out);
    return _fileContents(out, length);
  }

  Future<void> _readTransparentBytes(int sfi, int length, List<int> out) async {
    try {
      final whole = await _exchange(
        TUnionApdu.readBinary(sfi, offset: 0, le: 0x00),
      );
      if (ApduSw.isSuccess(whole)) {
        out.addAll(ApduSw.data(whole));
      }

      while (out.length < length) {
        final want = (length - out.length).clamp(1, _readBinaryChunk);
        final resp = await _exchange(
          TUnionApdu.readBinary(sfi, offset: out.length, le: want),
        );
        if (!ApduSw.isSuccess(resp)) break;
        final chunk = ApduSw.data(resp);
        if (chunk.isEmpty) break;
        if (_matchesFromStart(out, chunk)) break;
        out.addAll(chunk);
        if (chunk.length < want) break;
      }
    } on ApduTransportException catch (error) {
      final prefix = error.interruptedPrefix;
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
    if (isPaddingOnly(data)) return null;
    return data;
  }

  Future<List<int>?> _readManagementFile() async {
    final binary = await _readTransparentFile(
      _managementFileSfi,
      _managementFileSize,
    );
    if (binary != null) return binary;

    for (var i = 1; i <= 10; i++) {
      final data = _recordData(await _readRecord(_managementFileSfi, i));
      if (data == null) break;
      if (data.length >= 11 && !isPaddingOnly(data)) {
        observations['SFI 0x17 #$i'] = TUnionCodec.hexBytes(data)!;
        return data;
      }
    }
    return null;
  }

  List<int>? _publicInfoFromFci() {
    final data = _fciDiscretionary;
    if (data == null || data.length < 12) return null;
    return _fileContents(data, _publicFileSize);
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
    // Preserve partial non-empty fields as evidence. Only a complete serial
    // may establish the wallet identity, and dates require four BCD bytes.
    List<int> field(List<int>? data, int offset, int length) {
      if (data == null || offset >= data.length) return const [];
      return data.sublist(offset, (offset + length).clamp(offset, data.length));
    }

    String? hex(List<int>? data, int start, [int length = 1]) {
      if (data == null || start >= data.length) return null;
      return length == 1
          ? TUnionCodec.hexByte(data[start])
          : TUnionCodec.hexBytes(field(data, start, length));
    }

    return TUnionCardInfo(
      issuerId: hex(public, 0, 8),
      appTypeId: hex(public, 8),
      appVersion: hex(public, 9),
      applicationSerial: public != null && public.length >= 20
          ? hex(public, 10, 10)
          : null,
      effectiveDate: TUnionCodec.parseBcdDate(field(public, 20, 4)),
      expireDate: TUnionCodec.parseBcdDate(field(public, 24, 4)),
      issuerFci: hex(public, 28, 2),
      cardTypeId: hex(holder, 0),
      employeeFlag: hex(holder, 1),
      holderName: hex(holder, 2, 20),
      idNumber: hex(holder, 22, 32),
      idType: hex(holder, 54),
      countryCode: hex(management, 0, 4),
      provinceCode: hex(management, 4, 2),
      cityCode: hex(management, 6, 2),
      interopCardType: hex(management, 8, 2),
      cardKind: hex(management, 10),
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
      sequence: TUnionCodec.beInt(payload, 0, 2),
      overdraftLimitFen: TUnionCodec.beInt(payload, 2, 3),
      amountFen: TUnionCodec.beInt(payload, 5, 4),
      rawType: payload[9],
      terminalId: TUnionCodec.bcdOrHex(payload.sublist(10, 16)),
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
      final template = TUnionCodec.recordTemplateAt(data, pos);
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
          TUnionCodec.recordTemplateAt(data, end) == null) {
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

  static bool _matchesFromStart(List<int> data, List<int> chunk) {
    if (data.length < chunk.length) return false;
    for (var i = 0; i < chunk.length; i++) {
      if (data[i] != chunk[i]) return false;
    }
    return true;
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
