import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

enum KaraogoBgVariant { stage, catalog }

class KaraogoBackground extends StatefulWidget {
  final KaraogoBgVariant variant;
  final Widget child;
  final double scrimOpacity;
  final bool animate;

  const KaraogoBackground({
    super.key,
    required this.variant,
    required this.child,
    this.scrimOpacity = 0.42,
    this.animate = true,
  });

  @override
  State<KaraogoBackground> createState() => _KaraogoBackgroundState();
}

class _KaraogoBackgroundState extends State<KaraogoBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 18),
    );
    if (widget.animate) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant KaraogoBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.animate && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _assetPath {
    switch (widget.variant) {
      case KaraogoBgVariant.stage:
        return 'assets/images/bg_stage.webp';
      case KaraogoBgVariant.catalog:
        return 'assets/images/bg_catalog.webp';
    }
  }

  @override
  Widget build(BuildContext context) {
    final isStage = widget.variant == KaraogoBgVariant.stage;

    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: Image.asset(
            _assetPath,
            fit: BoxFit.cover,
            filterQuality: !isStage && !widget.animate
                ? FilterQuality.low
                : FilterQuality.medium,
          ),
        ),
        if (widget.animate)
          RepaintBoundary(
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                return CustomPaint(
                  painter: _NeonStageOverlayPainter(
                    progress: _controller.value,
                    isStage: isStage,
                  ),
                  size: Size.infinite,
                );
              },
            ),
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                const Color(0xFF090616).withValues(
                  alpha: (widget.scrimOpacity * 0.85).clamp(0.0, 1.0),
                ),
                const Color(0xFF0E0824).withValues(
                  alpha: (widget.scrimOpacity * 0.65).clamp(0.0, 1.0),
                ),
                const Color(0xFF070412).withValues(
                  alpha: (widget.scrimOpacity + 0.12).clamp(0.0, 1.0),
                ),
              ],
            ),
          ),
        ),
        if (isStage) widget.child else RepaintBoundary(child: widget.child),
      ],
    );
  }
}

class _NeonStageOverlayPainter extends CustomPainter {
  final double progress;
  final bool isStage;

  static final List<TextPainter> _notePainters = _buildNotePainters();

  _NeonStageOverlayPainter({required this.progress, required this.isStage});

  static List<TextPainter> _buildNotePainters() {
    const glyphs = ['♪', '♫', '♩', '♬'];
    const colors = [
      Color(0x66EC4899),
      Color(0x6638BDF8),
      Color(0x66C084FC),
      Color(0x55F472B6),
    ];
    return List.generate(glyphs.length, (i) {
      final tp = TextPainter(
        text: TextSpan(
          text: glyphs[i],
          style: TextStyle(
            fontSize: 22.0 + (i % 3) * 5.0,
            color: colors[i],
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      return tp;
    });
  }

  @override
  void paint(Canvas canvas, Size size) {
    final twoPi = math.pi * 2.0;
    final t = progress * twoPi;

    // 1. Pulso de brilho ambiente na base
    final pulse = 0.5 + 0.5 * math.sin(t * 2.0);
    final ambientRect = Rect.fromLTWH(
      0,
      size.height * 0.45,
      size.width,
      size.height * 0.55,
    );
    final ambientPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(0.0, 0.95),
        radius: 1.05,
        colors: [
          const Color(
            0xFFEC4899,
          ).withValues(alpha: (isStage ? 0.14 : 0.10) + pulse * 0.06),
          const Color(0xFF9333EA).withValues(alpha: 0.06),
          Colors.transparent,
        ],
      ).createShader(ambientRect);
    canvas.drawRect(ambientRect, ambientPaint);

    // 2. Holofotes girando suavemente no topo
    _drawSpotlight(
      canvas: canvas,
      size: size,
      originX: size.width * 0.18,
      angle: 0.36 + math.sin(t) * 0.24,
      spread: 0.24,
      color: const Color(0xFFEC4899).withValues(alpha: isStage ? 0.16 : 0.11),
    );
    _drawSpotlight(
      canvas: canvas,
      size: size,
      originX: size.width * 0.82,
      angle: -0.36 + math.cos(t) * 0.24,
      spread: 0.24,
      color: const Color(0xFF38BDF8).withValues(alpha: isStage ? 0.16 : 0.11),
    );
    if (isStage) {
      _drawSpotlight(
        canvas: canvas,
        size: size,
        originX: size.width * 0.50,
        angle: math.sin(t * 2.0) * 0.28,
        spread: 0.20,
        color: const Color(0xFFA855F7).withValues(alpha: 0.12),
      );
    }

    // 3. Particulas luminosas + notas musicais flutuantes
    final particlePaint = Paint()..style = PaintingStyle.fill;
    final int count = isStage ? 18 : 12;

    for (int i = 0; i < count; i++) {
      final seed1 = ((i * 73 + 19) % 100) / 100.0;
      final seed2 = ((i * 41 + 7) % 100) / 100.0;
      final speed = (i % 2 == 0) ? 1.0 : 2.0;

      final cycle = (progress * speed + seed1) % 1.0;
      final y = size.height * (1.05 - cycle * 1.15);
      final sway = math.sin(t * speed + i * 1.3) * 18.0;
      final x = (size.width * seed2 + sway).clamp(12.0, size.width - 24.0);
      final edgeFade = math.sin(cycle * math.pi).clamp(0.0, 1.0);

      if (i % 3 == 0) {
        final tp = _notePainters[i % _notePainters.length];
        canvas.save();
        canvas.translate(x, y);
        canvas.rotate(math.sin(t + i) * 0.18);
        tp.paint(canvas, Offset.zero);
        canvas.restore();
      } else {
        final isPink = i % 2 == 0;
        particlePaint.color =
            (isPink ? const Color(0xFFEC4899) : const Color(0xFF38BDF8))
                .withValues(alpha: edgeFade * (isStage ? 0.45 : 0.32));
        final radius = 2.0 + (i % 3) * 1.1;
        canvas.drawCircle(Offset(x, y), radius, particlePaint);
      }
    }
  }

  void _drawSpotlight({
    required Canvas canvas,
    required Size size,
    required double originX,
    required double angle,
    required double spread,
    required Color color,
  }) {
    final origin = Offset(originX, -20.0);
    final length = size.height * 1.25;

    final leftAngle = math.pi / 2 + angle - spread;
    final rightAngle = math.pi / 2 + angle + spread;

    final p1 = Offset(
      origin.dx + math.cos(leftAngle) * length,
      origin.dy + math.sin(leftAngle) * length,
    );
    final p2 = Offset(
      origin.dx + math.cos(rightAngle) * length,
      origin.dy + math.sin(rightAngle) * length,
    );

    final path = Path()
      ..moveTo(origin.dx, origin.dy)
      ..lineTo(p1.dx, p1.dy)
      ..lineTo(p2.dx, p2.dy)
      ..close();

    final rect = Rect.fromLTWH(0, 0, size.width, size.height);
    final paint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          color,
          color.withValues(alpha: color.a * 0.35),
          Colors.transparent,
        ],
        stops: const [0.0, 0.55, 1.0],
      ).createShader(rect);

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _NeonStageOverlayPainter oldDelegate) {
    return oldDelegate.progress != progress || oldDelegate.isStage != isStage;
  }
}

class SongFocusCard extends StatefulWidget {
  final String title;
  final String subtitle;
  final VoidCallback onSelect;
  final bool autofocus;

  const SongFocusCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.onSelect,
    this.autofocus = false,
  });

  @override
  State<SongFocusCard> createState() => _SongFocusCardState();
}

class _SongFocusCardState extends State<SongFocusCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: widget.autofocus,
      onFocusChange: (value) => setState(() => _focused = value),
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey.keyLabel == 'Select' ||
                event.logicalKey.keyLabel == 'Enter')) {
          widget.onSelect();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        onTap: widget.onSelect,
        child: AnimatedScale(
          scale: _focused ? 1.02 : 1.0,
          duration: const Duration(milliseconds: 130),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            decoration: BoxDecoration(
              color: _focused
                  ? const Color(0xFF24144A).withValues(alpha: 0.88)
                  : const Color(0xFF120B29).withValues(alpha: 0.70),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _focused
                    ? const Color(0xFF00E5FF)
                    : Colors.white.withValues(alpha: 0.12),
                width: _focused ? 2.0 : 1.0,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.play_circle_fill_rounded,
                  size: 30,
                  color: _focused
                      ? const Color(0xFF00E5FF)
                      : const Color(0xFFE040FB),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.72),
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
