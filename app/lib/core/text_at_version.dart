import 'contracts/contracts.dart';

/// Rebuilds a text file's content from a comparison against an empty tree
/// (the workspace root version), where the file is `added` and every hunk
/// line is `+text`. Handles git-style `\ No newline at end of file` markers.
///
/// Throws [CoreException] `unsupported` for binary files and for files whose
/// hunks the core omitted (content not on this device, or over 2 MiB).
String textFromAddedFile(FileChange change) {
  if (change.isBinary) {
    throw CoreException(
      CoreErrorCode.unsupported,
      '${change.path} is a binary file',
    );
  }
  final hunks = change.hunks;
  if (hunks == null) {
    throw CoreException(
      CoreErrorCode.unsupported,
      'Content of ${change.path} is not available on this device',
    );
  }
  final buffer = StringBuffer();
  var trailingNewline = true;
  var first = true;
  for (final hunk in hunks) {
    for (final line in hunk.lines) {
      if (line.startsWith(r'\')) {
        trailingNewline = false;
        continue;
      }
      if (!line.startsWith('+')) continue;
      if (!first) buffer.write('\n');
      buffer.write(line.substring(1));
      first = false;
    }
  }
  if (!first && trailingNewline) buffer.write('\n');
  return buffer.toString();
}
