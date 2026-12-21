# Contracts (M1 freeze)

Shared, versioned interfaces between the C++ core, the Flutter app and Supabase.

| File | What |
|------|------|
| `operation.schema.json` | JSON shapes crossing the C ABI and stored in Supabase |
| `error_codes.md` | Error code numbers/names (C ABI + JSON) |
| `../core/include/chronovault/chronovault_c.h` | The C ABI consumed by Dart FFI |
| `fixtures/` | Sample payloads used by C++, Dart and SQL tests |

Rules: extend compatibly (new optional fields, appended codes); never rename or
renumber. Readers ignore unknown fields.
