import 'package:material_ui/material_ui.dart';

/// Adaptive layout breakpoints (logical pixels).
class Breakpoints {
  const Breakpoints._();

  /// At or above this width the shell uses a NavigationRail (desktop/tablet).
  static const double wide = 840;

  static bool isWide(double width) => width >= wide;
}

enum WindowSize {
  compact,
  wide;

  static WindowSize ofWidth(double width) =>
      Breakpoints.isWide(width) ? WindowSize.wide : WindowSize.compact;

  /// Size class of the current window.
  static WindowSize of(BuildContext context) =>
      ofWidth(MediaQuery.sizeOf(context).width);
}
