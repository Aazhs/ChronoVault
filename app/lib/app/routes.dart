/// Central route table. Feature code navigates with these helpers
/// (`context.go(AppRoutes.history)`) instead of hard-coding strings.
class AppRoutes {
  const AppRoutes._();

  static const onboarding = '/onboarding';
  static const workspace = '/workspace';
  static const editorBase = '/workspace/file';
  static const fileHistoryBase = '/workspace/file-history';
  static const history = '/history';
  static const compareBase = '/compare';
  static const recovery = '/recovery';
  static const stacks = '/stacks';
  static const sync = '/sync';
  static const signIn = '/sign-in';
  static const reviewBase = '/review';
  static const settings = '/settings';

  /// `/onboarding`; with [change] the redirect guard lets users who already
  /// finished onboarding re-pick their workspace.
  static String onboardingRoute({bool change = false}) =>
      change ? '$onboarding?change=1' : onboarding;

  static String editor(String path) =>
      Uri(path: editorBase, queryParameters: {'path': path}).toString();

  static String fileHistory(String path) =>
      Uri(path: fileHistoryBase, queryParameters: {'path': path}).toString();

  static String compare(String fromVersionId, String toVersionId) => Uri(
    path: compareBase,
    queryParameters: {'from': fromVersionId, 'to': toVersionId},
  ).toString();

  static String review(String fromVersionId, String toVersionId) => Uri(
    path: reviewBase,
    queryParameters: {'from': fromVersionId, 'to': toVersionId},
  ).toString();
}
