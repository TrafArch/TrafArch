import '../../../protocols/felica/models/amusement_ic_data.dart';
import 'card_fingerprint.dart';

/// Display identity from one validated frozen capture. Scalar card names and
/// IDm never fill missing fields; a damaged capture remains explicitly unknown.
class AmusementIcArchiveIdentity {
  const AmusementIcArchiveIdentity._({this.issuer, this.formattedAccessCode});

  factory AmusementIcArchiveIdentity.fromCapturedData(AmusementIcData? data) {
    final read = AmusementIcArchiveIdentity.fromRead(data);
    return read.formattedAccessCode == null
        ? const AmusementIcArchiveIdentity._()
        : read;
  }

  /// A reader can confirm the issuer before the Access Code block is read.
  /// Partial reads stay on the current view and cannot become saved identities.
  factory AmusementIcArchiveIdentity.fromRead(AmusementIcData? data) {
    final issuer = data?.issuer?.trim();
    if (issuer == null || issuer.isEmpty) {
      return const AmusementIcArchiveIdentity._();
    }
    return AmusementIcArchiveIdentity._(
      issuer: issuer,
      formattedAccessCode:
          CardFingerprint.buildAmusementIc(data?.accessCode) == null
          ? null
          : data?.formattedAccessCode,
    );
  }

  final String? issuer;
  final String? formattedAccessCode;

  String? get accessCode => formattedAccessCode?.replaceAll(' ', '');

  String get displayName =>
      issuer == null ? 'Amusement IC' : 'Amusement IC（$issuer）';

  @override
  bool operator ==(Object other) =>
      other is AmusementIcArchiveIdentity &&
      issuer == other.issuer &&
      formattedAccessCode == other.formattedAccessCode;

  @override
  int get hashCode => Object.hash(issuer, formattedAccessCode);
}
