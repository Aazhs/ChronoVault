import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../routes.dart';

/// A top-level navigation destination of the shell.
class ShellDestination {
  const ShellDestination({
    required this.route,
    required this.icon,
    required this.selectedIcon,
    required this.label,
    this.matchPrefixes = const [],
  });

  final String route;
  final IconData icon;
  final IconData selectedIcon;
  final String Function(AppLocalizations l10n) label;

  /// Extra location prefixes that keep this destination highlighted.
  final List<String> matchPrefixes;

  bool matches(String location) =>
      location.startsWith(route) ||
      matchPrefixes.any((p) => location.startsWith(p));
}

/// Order matters: it is the NavigationBar/NavigationRail order.
final shellDestinations = <ShellDestination>[
  ShellDestination(
    route: AppRoutes.workspace,
    icon: Icons.folder_outlined,
    selectedIcon: Icons.folder,
    label: (l) => l.navFiles,
    matchPrefixes: const [AppRoutes.stacks],
  ),
  ShellDestination(
    route: AppRoutes.history,
    icon: Icons.account_tree_outlined,
    selectedIcon: Icons.account_tree,
    label: (l) => l.navHistory,
  ),
  ShellDestination(
    route: AppRoutes.recovery,
    icon: Icons.restore_outlined,
    selectedIcon: Icons.restore,
    label: (l) => l.navRecovery,
  ),
  ShellDestination(
    route: AppRoutes.sync,
    icon: Icons.cloud_sync_outlined,
    selectedIcon: Icons.cloud_sync,
    label: (l) => l.navSync,
  ),
  ShellDestination(
    route: AppRoutes.settings,
    icon: Icons.settings_outlined,
    selectedIcon: Icons.settings,
    label: (l) => l.navSettings,
  ),
];

int shellIndexForLocation(String location) {
  final i = shellDestinations.indexWhere((d) => d.matches(location));
  return i < 0 ? 0 : i;
}
