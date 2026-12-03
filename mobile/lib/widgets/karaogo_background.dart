import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

enum KaraogoBgVariant { stage, catalog }

class KaraogoBackground extends StatelessWidget {
  final KaraogoBgVariant variant;
  final Widget child;
  final double scrimOpacity;

  const KaraogoBackground({
    super.key,
    required this.variant,
    required this.child,
    this.scrimOpacity = 0.42,
  });

  String get _assetPath {
    switch (variant) {
      case KaraogoBgVariant.stage:
        return 'assets/images/bg_stage.jpeg';
      case KaraogoBgVariant.catalog:
        return 'assets/images/bg_catalog.jpeg';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: Image.asset(
            _assetPath,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                const Color(0xFF090616).withValues(alpha: scrimOpacity * 0.85),
                const Color(0xFF0E0824).withValues(alpha: scrimOpacity * 0.65),
                const Color(0xFF070412).withValues(alpha: scrimOpacity + 0.12),
              ],
            ),
          ),
        ),
        child,
      ],
    );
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
                  color: _focused ? const Color(0xFF00E5FF) : const Color(0xFFE040FB),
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

