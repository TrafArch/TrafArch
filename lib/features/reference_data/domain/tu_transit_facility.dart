/// Chongqing facilities that issue one ticket per use through the TU bus fields.
enum TuTransitFacility {
  yangtzeCableway('701', '长江索道', '索道'),
  kaixuanRoadElevator('703', '凯旋路电梯', '电梯'),
  crownEscalator('704', '皇冠大扶梯', '扶梯');

  const TuTransitFacility(this.routeNumber, this.nameLabel, this.modeLabel);

  final String routeNumber;
  final String nameLabel;
  final String modeLabel;

  /// Accept either the four-digit BCD line code or a saved numeric bus label.
  static TuTransitFacility? fromBusLine(String? acceptingCity, String? line) {
    if (acceptingCity != '6900') return null;
    for (final facility in values) {
      final number = facility.routeNumber;
      if (line == '0$number' || line == number || line == '$number路') {
        return facility;
      }
    }
    return null;
  }
}
