import '../../../protocols/felica/models/amusement_ic_data.dart';

/// Display identity from one validated frozen capture. Scalar card names and
/// IDm never fill missing fields; a damaged capture remains explicitly unknown.
class AmusementIcArchiveIdentity {
  const AmusementIcArchiveIdentity._({this.issuer, this.formattedAccessCode});

  factory AmusementIcArchiveIdentity.fromCapturedData(AmusementIcData? data) {
    final issuer = data?.issuer?.trim();
    final formatted = data?.formattedAccessCode;
    if (issuer == null || issuer.isEmpty || formatted == null) {
      return const AmusementIcArchiveIdentity._();
    }
    return AmusementIcArchiveIdentity._(
      issuer: issuer,
      formattedAccessCode: formatted,
    );
  }

  final String? issuer;
  final String? formattedAccessCode;

  @override
  bool operator ==(Object other) =>
      other is AmusementIcArchiveIdentity &&
      issuer == other.issuer &&
      formattedAccessCode == other.formattedAccessCode;

  @override
  int get hashCode => Object.hash(issuer, formattedAccessCode);
}
