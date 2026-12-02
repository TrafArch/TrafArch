/// Number of printed digits preceding the check digit in parentheses.
enum OctopusCardNumberFormat {
  eightDigits('8+1', 350),
  nineDigits('9+1', 500);

  const OctopusCardNumberFormat(this.label, this.offsetTenths);

  final String label;
  final int offsetTenths;
}

/// Unsigned big-endian value from bytes 0..3 of service 0117, block 0.
class OctopusPurseValue {
  const OctopusPurseValue(this.raw) : assert(raw >= 0 && raw <= 0xFFFFFFFF);

  final int raw;

  int minorFor(OctopusCardNumberFormat format) =>
      (raw - format.offsetTenths) * 10;
}

/// A read of the HKD wallet may still need the printed card-number format.
class OctopusBalanceResult {
  const OctopusBalanceResult({
    required int this.balanceMinor,
    required this._idmHex,
    required this.readAt,
  }) : purseValue = null,
       format = null;

  OctopusBalanceResult.fromPurse({
    required OctopusPurseValue this.purseValue,
    required this._idmHex,
    required this.readAt,
    this.format,
  }) : balanceMinor = format == null ? null : purseValue.minorFor(format);

  final int? balanceMinor;
  final OctopusPurseValue? purseValue;
  final OctopusCardNumberFormat? format;
  final String _idmHex;
  String get idmHex => _idmHex.toUpperCase();
  final DateTime readAt;
}

class OctopusBalanceException implements Exception {
  const OctopusBalanceException(this.message, {this.code = 'balance'});

  final String message;
  final String code;
}

/// The protocol owns polling and card identity checks; the owner supplies an
/// exclusively read-only NFC-F transport and an immediate cancellation signal.
typedef OctopusBalanceExecute = Future<OctopusBalanceResult> Function({
  required Future<List<int>> Function(List<int>) transceiveFelica,
  required bool Function() isCancelled,
  String? expectedCardIdm,
});
