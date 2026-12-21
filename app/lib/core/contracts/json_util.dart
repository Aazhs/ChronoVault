import 'dart:convert';

/// Helpers shared by the hand-written contract models.
///
/// Wire format rules (contracts/operation.schema.json): snake_case keys,
/// RFC 3339 UTC timestamps with millisecond precision, unknown fields ignored.
typedef Json = Map<String, dynamic>;

/// Parses an RFC 3339 timestamp into a UTC [DateTime].
DateTime parseTimestamp(Object? value, String field) {
  if (value is! String) {
    throw FormatException('Expected timestamp string for "$field"', value);
  }
  return DateTime.parse(value).toUtc();
}

/// Formats a [DateTime] as `2026-01-02T03:04:05.678Z`.
String formatTimestamp(DateTime value) => value.toUtc().toIso8601String();

T requireField<T>(Json json, String key) {
  final value = json[key];
  if (value is! T) {
    throw FormatException(
      'Field "$key" missing or not a ${T.toString()}',
      json,
    );
  }
  return value;
}

T? optionalField<T>(Json json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! T) {
    throw FormatException('Field "$key" is not a ${T.toString()}', json);
  }
  return value;
}

List<T> parseList<T>(Object? value, T Function(Json) parse, String field) {
  if (value == null) return const [];
  if (value is! List) {
    throw FormatException('Field "$field" is not a list', value);
  }
  return List.unmodifiable(
    value.map((e) => parse((e as Map).cast<String, dynamic>())),
  );
}

/// Value equality for immutable contract models based on their JSON form.
mixin JsonEquatable {
  Json toJson();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other.runtimeType == runtimeType &&
          jsonEncode(toJson()) ==
              jsonEncode((other as JsonEquatable).toJson()));

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;

  @override
  String toString() => '$runtimeType(${jsonEncode(toJson())})';
}

/// Removes null-valued entries, matching the core's "omit absent optional".
Json compact(Json json) => json..removeWhere((_, v) => v == null);
