import '../contracts/contracts.dart';

/// Splits text into lines (a trailing newline does not add an empty line).
List<String> splitLines(String text) {
  if (text.isEmpty) return const [];
  final lines = text.split('\n');
  if (lines.last.isEmpty) lines.removeLast();
  return lines;
}

/// Deterministic LCS line diff producing unified-style hunks, matching the
/// `FileChange.hunks` contract (lines prefixed ' ', '+', '-').
List<DiffHunk> diffLines(
  List<String> oldLines,
  List<String> newLines, {
  int context = 3,
}) {
  final n = oldLines.length;
  final m = newLines.length;
  // lcs[i][j] = LCS length of oldLines[i..] and newLines[j..].
  final lcs = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      lcs[i][j] = oldLines[i] == newLines[j]
          ? lcs[i + 1][j + 1] + 1
          : (lcs[i + 1][j] >= lcs[i][j + 1] ? lcs[i + 1][j] : lcs[i][j + 1]);
    }
  }

  final tags = <String>[];
  final texts = <String>[];
  final oldNo = <int>[]; // 1-based old line number before each op
  final newNo = <int>[];
  var i = 0, j = 0;
  void emit(String tag, String text) {
    tags.add(tag);
    texts.add(text);
    oldNo.add(i + 1);
    newNo.add(j + 1);
  }

  while (i < n || j < m) {
    if (i < n && j < m && oldLines[i] == newLines[j]) {
      emit(' ', oldLines[i]);
      i++;
      j++;
    } else if (i < n && (j == m || lcs[i + 1][j] >= lcs[i][j + 1])) {
      emit('-', oldLines[i]);
      i++;
    } else {
      emit('+', newLines[j]);
      j++;
    }
  }

  final changes = [
    for (var k = 0; k < tags.length; k++)
      if (tags[k] != ' ') k,
  ];
  if (changes.isEmpty) return const [];

  final hunks = <DiffHunk>[];
  void flush(int first, int last) {
    final from = first - context < 0 ? 0 : first - context;
    final to = last + context >= tags.length ? tags.length - 1 : last + context;
    var oc = 0, nc = 0;
    final lines = <String>[];
    for (var k = from; k <= to; k++) {
      if (tags[k] != '+') oc++;
      if (tags[k] != '-') nc++;
      lines.add('${tags[k]}${texts[k]}');
    }
    hunks.add(
      DiffHunk(
        oldStart: oc == 0 ? oldNo[from] - 1 : oldNo[from],
        oldLines: oc,
        newStart: nc == 0 ? newNo[from] - 1 : newNo[from],
        newLines: nc,
        lines: lines,
      ),
    );
  }

  var start = changes.first, end = changes.first;
  for (final c in changes.skip(1)) {
    if (c - end - 1 <= 2 * context) {
      end = c;
    } else {
      flush(start, end);
      start = end = c;
    }
  }
  flush(start, end);
  return hunks;
}
