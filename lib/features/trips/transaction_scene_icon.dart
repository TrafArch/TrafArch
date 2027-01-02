import 'package:flutter/material.dart';

import '../transit_analysis/transaction_scene.dart';

/// Generic business and vehicle symbols, independent of downloaded city marks.
class TransactionSceneIcon extends StatelessWidget {
  const TransactionSceneIcon({
    super.key,
    required this.scene,
    this.size = 21,
    this.color,
  });

  final TransactionScene scene;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final glyph = switch (scene) {
      TransactionScene.bus => Icons.directions_bus_outlined,
      TransactionScene.metro => Icons.subway_outlined,
      TransactionScene.ferry => Icons.directions_boat_outlined,
      TransactionScene.railway => Icons.train_outlined,
      TransactionScene.taxi => Icons.local_taxi_outlined,
      TransactionScene.tram => Icons.tram_outlined,
      TransactionScene.coach => Icons.directions_bus_filled_outlined,
      TransactionScene.customBus => Icons.airport_shuttle_outlined,
      TransactionScene.lightRail => Icons.directions_railway_outlined,
      TransactionScene.rentalBike => Icons.pedal_bike_outlined,
      TransactionScene.elevator => Icons.elevator_outlined,
      TransactionScene.convenienceStore => Icons.storefront_outlined,
      TransactionScene.parking => Icons.local_parking_outlined,
      TransactionScene.fuel => Icons.local_gas_station_outlined,
      TransactionScene.highway => Icons.toll_outlined,
      TransactionScene.shopping => Icons.shopping_bag_outlined,
      TransactionScene.telephone => Icons.phone_outlined,
      TransactionScene.recharge => Icons.account_balance_wallet_outlined,
      TransactionScene.fareAdjustment => Icons.confirmation_number_outlined,
      TransactionScene.cardIssuance => Icons.add_card_outlined,
      TransactionScene.other => Icons.more_horiz,
      TransactionScene.unknown => Icons.help_outline,
      TransactionScene.maglev ||
      TransactionScene.monorail ||
      TransactionScene.cableway ||
      TransactionScene.trolleybus ||
      TransactionScene.brt => null,
    };
    final ink =
        color ??
        IconTheme.of(context).color ??
        Theme.of(context).colorScheme.primary;
    if (glyph != null) {
      return Icon(glyph, size: size, color: ink, semanticLabel: scene.label);
    }
    return Semantics(
      label: scene.label,
      child: CustomPaint(
        size: Size.square(size),
        painter: _VehiclePainter(scene, ink),
      ),
    );
  }
}

/// Original 24-unit silhouettes for modes without a distinct Material glyph.
class _VehiclePainter extends CustomPainter {
  const _VehiclePainter(this.scene, this.color);

  final TransactionScene scene;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.9
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    void line(double x, double y, double endX, double endY) =>
        canvas.drawLine(Offset(x, y), Offset(endX, endY), pen);
    void cabin(double left, double top, double right, double bottom) =>
        canvas.drawRRect(
          RRect.fromLTRBR(left, top, right, bottom, const Radius.circular(3)),
          pen,
        );

    switch (scene) {
      case TransactionScene.maglev:
        canvas.drawPath(
          Path()
            ..moveTo(3, 5)
            ..lineTo(10, 5)
            ..cubicTo(14, 5, 17, 8, 21, 13)
            ..quadraticBezierTo(23, 16, 18, 16)
            ..lineTo(3, 16)
            ..close(),
          pen,
        );
        line(9, 10, 18, 10);
        line(3, 20, 21, 20);
      case TransactionScene.monorail:
        cabin(4, 3, 20, 16);
        line(4, 10, 20, 10);
        line(9, 16, 9, 21);
        line(15, 16, 15, 21);
        line(6, 21, 18, 21);
      case TransactionScene.cableway:
        line(2, 6, 22, 2);
        line(12, 4, 12, 9);
        cabin(4, 9, 20, 21);
        line(4, 16, 20, 16);
        line(12, 9, 12, 16);
      case TransactionScene.trolleybus:
      case TransactionScene.brt:
        final express = scene == TransactionScene.brt;
        final left = express ? 8.0 : 5.0;
        final right = express ? 21.0 : 19.0;
        cabin(left, 6, right, 19);
        line(left, 13, right, 13);
        line(left + 2, 19, left + 2, 21);
        line(right - 2, 19, right - 2, 21);
        if (express) {
          line(2, 10, 5, 10);
          line(4, 14, 5, 14);
        } else {
          line(10, 6, 7, 2);
          line(16, 6, 13, 2);
        }
      default:
        break;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_VehiclePainter oldDelegate) =>
      oldDelegate.scene != scene || oldDelegate.color != color;
}
