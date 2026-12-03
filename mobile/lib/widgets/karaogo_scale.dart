import 'package:flutter/material.dart';

class KaraogoScale {
  final double width;
  final double height;

  const KaraogoScale._(this.width, this.height);

  factory KaraogoScale.of(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return KaraogoScale._(size.width, size.height);
  }

  bool get isMobile => width < 760;
  bool get isTv => width >= 1200;

  double get factor {
    if (width < 760) return 0.96;
    if (width < 1200) return 1.12;
    return (width / 1280.0).clamp(1.25, 1.45);
  }

  double sp(double base) => (base * factor).roundToDouble();
}
