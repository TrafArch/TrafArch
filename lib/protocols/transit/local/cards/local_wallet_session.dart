import '../../tunion/tunion_codec.dart';
import '../../tunion/tunion_apdu.dart';
import '../../../transport/transport_failure.dart';
import '../apdu_exchange.dart';
import '../card_aid.dart';
import '../local_card_models.dart';
import '../local_hex.dart';
import '../trips/trip_records.dart';

abstract interface class LocalWalletReader {
  Future<bool> select(CardInfo info, List<ApduRecord> records);
  Future<void> read(LocalWalletSession session);
}

/// Evidence from a single publicly selected local wallet. Physical frames
/// retain their directory even when a command retries or the tag is lost.
class LocalWalletSession {
  LocalWalletSession(
    LocalTransceive transceive,
    this.directory, {
    void Function(ApduExchangeResult)? onExchange,
  }) {
    apdu = ApduExchange(
      transceive: transceive,
      onExchange: (result) {
        _recordFrames(result);
        onExchange?.call(result);
      },
    );
  }
  late final ApduExchange apdu;
  String directory;
  String label = 'SELECT';
  final info = CardInfo();
  final records = <ApduRecord>[];
  final extras = CardExtras();
  final issues = <String>[];
  TransportFailure? failure;

  void _recordFrames(ApduExchangeResult result) {
    for (final frame in result.frames) {
      records.add(
        ApduRecord.frame(
            LocalHex.bytesToHex(frame.command),
            frame.response,
            label,
            directory: directory,
          )
          ..hasError =
              frame.failure != null ||
              (identical(frame, result.frames.last) && !result.isSuccess),
      );
    }
  }

  Future<List<int>?> read(
    List<int> command,
    String description, {
    int? length,
    bool optional = false,
  }) async {
    label = description;
    final result = await apdu.exchange(command);
    final error = result.failure;
    if (error != null) {
      if (error.stopsSession) throw error;
      // Missing optional directory/file/record is an ordinary end condition.
      if (!optional || !const {0x6A82, 0x6A83}.contains(error.details)) {
        final status = error.details;
        final reason =
            error.kind == TransportFailureKind.rejectedStatus && status is int
            ? '${status.toRadixString(16).toUpperCase()} ${ApduSw.describe(status)}'
            : error.toString();
        issues.add('$directory / $description · $reason');
        failure ??= error;
      }
      return null;
    }
    final data = result.response!.data;
    if (length != null && !_matchesLength(data, length)) return null;
    return data;
  }

  bool _matchesLength(List<int> data, int expected) {
    if (data.length == expected) return true;
    issues.add('$directory / $label · 长度 ${data.length}，预期 $expected');
    return false;
  }

  /// The same SFI and length drive the wire command and the evidence label.
  /// Transaction logs have their own short-record recovery in readTransactions.
  Future<List<int>?> readFile(
    int sfi,
    int length, {
    int? record,
    bool optional = false,
  }) {
    final file = '0x${TUnionCodec.hexByte(sfi)}';
    final command = record == null
        ? TUnionApdu.readBinary(sfi, le: length)
        : TUnionApdu.readRecord(sfi, record, le: length);
    return read(
      command,
      record == null ? file : '$file #$record',
      length: length,
      optional: optional,
    );
  }

  Future<void> readPurse({required bool suxin}) async {
    final raw = await readFile(0x15, 30);
    if (raw != null) {
      info.rawInfo = raw;
      info.issuerCode2 = LocalHex.bytesToHex(raw.sublist(0, 4));
      final serial = raw.sublist(10, 20);
      if (LocalHex.isUnwrittenIdentifier(serial)) {
        issues.add('$directory / 0x15 · 应用序列号未写入');
      } else {
        info.cardNumber = LocalHex.bytesToHex(serial);
      }
      final display = suxin ? raw.sublist(0, 8) : serial;
      if (!LocalHex.isUnwrittenIdentifier(display)) {
        info.displayCardNumber = LocalHex.bytesToHex(display);
      }
      if (suxin) {
        info.cityCode = 2150;
        info.issueDate = TUnionCodec.parseBcdDate(raw.sublist(20, 24));
      } else if (raw.sublist(2, 4).every(TUnionCodec.isBcdByte)) {
        info.cityCode = TUnionCodec.bcdToInt(raw.sublist(2, 4));
      }
      info.expiryDate = TUnionCodec.parseBcdDate(raw.sublist(24, 28));
    }
    final balance = await read(
      suxin ? CardAid.balanceCheck3 : CardAid.balanceCheck,
      '钱包余额',
      length: 4,
    );
    if (balance != null) {
      final value = LocalHex.readBEInt(balance.sublist(1));
      final signed = value - 0x1000000;
      info.balance = balance[1] == 0xFF && signed > -100000 ? signed : value;
    }
    info.currencyCode = 'CNY';
  }

  Future<void> readTransactions(TripFile file) async {
    // Each auxiliary file may mirror more than one purchase with identical
    // amount, terminal and second. Match prior entries once per file, keeping
    // the monetary and ride-count directories independent.
    final priorTftEntries = [
      if (info.isTFT)
        for (final record in records)
          if (record.directory == directory && record.identity != null)
            LocalHex.bytesToHex(record.identity!),
    ];
    final seenBodies = <String>{};
    for (var number = 1; number <= 31; number++) {
      final data = await read(
        file.readCommand(number),
        file.recordLabel(number),
        optional: true,
      );
      if (data == null) break;
      if (!_matchesLength(data, 23)) {
        // A short body with SW 9000 belongs to this slot only. Keep the
        // frame and warning, then try the next physical slot.
        if (data.isEmpty || data.length > 23) break;
        continue;
      }
      final record = TripRecordReader.decode(
        info,
        data,
        file,
        number,
        directory: directory,
      );
      if (record == null) continue;
      if (info.isTFT) {
        if (!seenBodies.add(LocalHex.bytesToHex(data))) continue;
        if (priorTftEntries.remove(LocalHex.bytesToHex(record.identity!))) {
          continue;
        }
      }
      records.add(record);
    }
  }
}
