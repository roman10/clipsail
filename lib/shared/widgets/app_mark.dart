import 'package:flutter/material.dart';

/// The Play Sail mark from assets/branding/icon.svg, drawn without an SVG
/// dependency. Decorative: callers label the surrounding control instead.
class AppMark extends StatelessWidget {
  const AppMark({super.key, this.size = 32});
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ClipRRect(
      borderRadius: BorderRadius.circular(size * .25),
      child: CustomPaint(size: Size.square(size), painter: _AppMarkPainter()),
    ),
  );
}

class _AppMarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 1024);
    const bounds = Rect.fromLTWH(0, 0, 1024, 1024);
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xff283659), Color(0xff121a30)],
        ).createShader(bounds),
    );
    final sail = Path()
      ..moveTo(348, 258)
      ..lineTo(348, 612)
      ..arcToPoint(
        const Offset(384, 632.8),
        radius: const Radius.circular(24),
        clockwise: false,
      )
      ..lineTo(691, 455.8)
      ..arcToPoint(
        const Offset(691, 414.2),
        radius: const Radius.circular(24),
        clockwise: false,
      )
      ..lineTo(384, 237.2)
      ..arcToPoint(
        const Offset(348, 258),
        radius: const Radius.circular(24),
        clockwise: false,
      )
      ..close();
    canvas.drawPath(sail, Paint()..color = const Color(0xfff7f4ef));
    final hull = Path()
      ..moveTo(282, 674)
      ..lineTo(742, 674)
      ..lineTo(690, 760)
      ..quadraticBezierTo(670, 788, 628, 788)
      ..lineTo(398, 788)
      ..quadraticBezierTo(370, 788, 351, 764)
      ..close();
    canvas.drawPath(hull, Paint()..color = const Color(0xffff8a5b));
  }

  @override
  bool shouldRepaint(_AppMarkPainter oldDelegate) => false;
}
