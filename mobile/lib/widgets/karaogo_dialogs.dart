import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Tracks only KaraoGO dialogs, never the page underneath them.
class KaraogoDialogs {
  static final List<PopupRoute<dynamic>> _routes = [];
  static int generation = 0;
  static bool get hasOpen => _routes.any((r) => r.isActive);

  static void closeAll() {
    generation++;
    for (final route in _routes.reversed.toList()) {
      if (route.isActive) route.navigator?.removeRoute(route);
    }
  }

  static bool _installed = false;
  static bool _backHeld = false;

  static void _installBackHandler() {
    if (_installed) return;
    _installed = true;
    FocusManager.instance.addEarlyKeyEventHandler((event) {
      if (event.logicalKey != LogicalKeyboardKey.escape &&
          event.logicalKey != LogicalKeyboardKey.goBack) {
        return KeyEventResult.ignored;
      }
      if (event is KeyUpEvent && _backHeld) {
        _backHeld = false;
        return KeyEventResult.handled;
      }
      if (_backHeld && event is KeyRepeatEvent) return KeyEventResult.handled;
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      _backHeld = false;
      for (final route in _routes.reversed) {
        if (route.isCurrent) {
          _backHeld = true;
          route.navigator?.maybePop();
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    });
  }

  static Future<T?> _push<T>(NavigatorState navigator, PopupRoute<T> route) async {
    _routes.add(route);
    _installBackHandler();
    // A dialog opened by Back must not consume repeats from that same press.
    final pressed = HardwareKeyboard.instance.logicalKeysPressed;
    if (pressed.contains(LogicalKeyboardKey.escape) ||
        pressed.contains(LogicalKeyboardKey.goBack)) {
      _backHeld = true;
    }
    try {
      return await navigator.push<T>(route);
    } finally {
      _routes.remove(route);
    }
  }

  static Future<T?> show<T>({required BuildContext context,
    required WidgetBuilder builder, bool barrierDismissible = true,
    Color? barrierColor, bool useRootNavigator = true}) {
    final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
    return _push(navigator, DialogRoute<T>(context: context,
      builder: builder, barrierDismissible: barrierDismissible,
      barrierColor: barrierColor ?? Colors.black54,
      themes: InheritedTheme.capture(from: context, to: navigator.context)));
  }

  static Future<T?> general<T>({required BuildContext context,
    required RoutePageBuilder pageBuilder, bool barrierDismissible = false,
    String? barrierLabel, Color barrierColor = Colors.black54,
    Duration transitionDuration = const Duration(milliseconds: 200),
    RouteTransitionsBuilder? transitionBuilder}) {
    return _push(Navigator.of(context, rootNavigator: true), RawDialogRoute<T>(
      pageBuilder: pageBuilder, barrierDismissible: barrierDismissible,
      barrierLabel: barrierLabel, barrierColor: barrierColor,
      transitionDuration: transitionDuration, transitionBuilder: transitionBuilder));
  }
}
