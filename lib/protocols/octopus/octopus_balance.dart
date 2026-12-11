/// Reserve in HKD cents for an identified Octopus issuance class.
enum OctopusIssueType {
  sold('销售版', 3500),
  onLoan('租用版', 5000),
  legacyOnLoan('旧版租用卡', 3500),
  unknown('卡类未确认', null);

  const OctopusIssueType(this.label, this.reserveMinor);
  final String label;
  final int? reserveMinor;
}

/// Physical product profile observed during Polling of the 8008 system.
/// The companion ISO-DEP application, when present, is verified separately.
enum OctopusPhysicalProfile {
  chinaTUnion(OctopusIssueType.sold),
  mini(OctopusIssueType.sold),
  onLoan(OctopusIssueType.onLoan),
  unknown(OctopusIssueType.unknown);

  const OctopusPhysicalProfile(this.issueType);
  final OctopusIssueType issueType;

  bool get conflictsWithChinaTUnion => this == mini || this == onLoan;
}

/// Service 0117 block zero stores the amount including the reserve in HKD
/// tenths. Subtraction only applies when the issuance class is known.
class OctopusPurseValue {
  const OctopusPurseValue(this.raw, {this.issueType = OctopusIssueType.unknown})
    : assert(raw >= 0 && raw <= 0xFFFFFFFF);

  final int raw;
  final OctopusIssueType issueType;
  int get includingReserveMinor => raw * 10;
  int? get reserveMinor => issueType.reserveMinor;
  int? get balanceMinor {
    final reserve = reserveMinor;
    return reserve == null ? null : includingReserveMinor - reserve;
  }

  OctopusPurseValue withIssueType(OctopusIssueType type) =>
      OctopusPurseValue(raw, issueType: type);
}

class OctopusBalanceResult {
  const OctopusBalanceResult({
    required this.purseValue,
    required this.idmHex,
    required this.readAt,
  });

  final OctopusPurseValue purseValue;
  final String idmHex;
  final DateTime readAt;

  int? get balanceMinor => purseValue.balanceMinor;
}
