import 'package:flutter/material.dart';

/// Shared visual shell. Navigation and actions remain owned by each dialog.
class KaraogoModalPanel extends StatelessWidget {
  const KaraogoModalPanel({super.key, required this.child, this.width,
    this.height, this.constraints, this.padding, this.decoration});
  final Widget child;
  final double? width, height;
  final BoxConstraints? constraints;
  final EdgeInsetsGeometry? padding;
  // Accepted for migration of existing panels; the shared style takes precedence.
  final Decoration? decoration;

  @override
  Widget build(BuildContext context) => Container(
    width: width, height: height, constraints: constraints,
    child: Padding(
      padding: const EdgeInsets.only(top: 26),
      child: Stack(clipBehavior: Clip.none, alignment: Alignment.topCenter, children: [
        Container(
          padding: const EdgeInsets.only(top: 30),
          decoration: BoxDecoration(
            gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
              colors: [Color(0xFF231147), Color(0xFF141136), Color(0xFF101942)]),
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: const Color(0xFFEC4899).withValues(alpha: .72), width: 1.8),
            boxShadow: [BoxShadow(color: const Color(0xFFEC4899).withValues(alpha: .28), blurRadius: 26),
              BoxShadow(color: const Color(0xFF38BDF8).withValues(alpha: .15), blurRadius: 24)],
          ),
          child: Padding(padding: padding ?? EdgeInsets.zero, child: child),
        ),
        const Positioned(top: -26, child: IgnorePointer(child: _ModalEmblem())),
      ]),
    ),
  );
}

class _ModalEmblem extends StatelessWidget {
  const _ModalEmblem();
  Widget wave(bool left) => Row(mainAxisSize: MainAxisSize.min, children: [
    for (final h in (left ? [8.0,16.0,11.0,24.0,30.0,18.0,26.0,14.0] : [14.0,26.0,18.0,30.0,24.0,11.0,16.0,8.0]))
      Container(width: 3, height: h, margin: const EdgeInsets.symmetric(horizontal: 1.5),
        decoration: BoxDecoration(color: left ? const Color(0xFFC084FC) : const Color(0xFF38BDF8), borderRadius: BorderRadius.circular(3))),
  ]);
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
    wave(true), const SizedBox(width: 10),
    Container(width: 52, height: 52, decoration: BoxDecoration(shape: BoxShape.circle,
      gradient: const LinearGradient(colors: [Color(0xFF3B1A6E), Color(0xFF1A103C)]),
      border: Border.all(color: const Color(0xFFEC4899), width: 2),
      boxShadow: [BoxShadow(color: const Color(0xFFEC4899).withValues(alpha: .55), blurRadius: 18)]),
      child: const Icon(Icons.mic_rounded, color: Color(0xFFF9A8D4), size: 27)),
    const SizedBox(width: 10), wave(false),
  ]);
}

class KaraogoModal extends StatelessWidget {
  const KaraogoModal({super.key, this.title, this.content, this.actions,
    this.backgroundColor, this.surfaceTintColor, this.shape, this.scrollable = false,
    this.insetPadding = const EdgeInsets.symmetric(horizontal: 24, vertical: 16)});
  final Widget? title, content;
  final List<Widget>? actions;
  final Color? backgroundColor, surfaceTintColor;
  final ShapeBorder? shape;
  final bool scrollable;
  final EdgeInsets insetPadding;

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: Colors.transparent, surfaceTintColor: Colors.transparent,
    elevation: 0, insetPadding: insetPadding,
    child: KaraogoModalPanel(padding: const EdgeInsets.fromLTRB(22, 8, 22, 18),
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640),
        child: IntrinsicWidth(child: Column(mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (title != null) Padding(padding: const EdgeInsets.only(bottom: 14),
            child: DefaultTextStyle(style: Theme.of(context).textTheme.headlineSmall!.copyWith(color: Colors.white), child: title!)),
          if (content != null) Flexible(child: DefaultTextStyle(style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: Colors.white),
            child: scrollable ? SingleChildScrollView(child: content!) : content!)),
          if (actions != null && actions!.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 16),
            child: OverflowBar(alignment: MainAxisAlignment.end, spacing: 10, overflowSpacing: 8, children: actions!)),
        ]))),
    ),
  );
}
