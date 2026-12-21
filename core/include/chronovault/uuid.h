#pragma once
// UUID utilities (CV-01). IDs are stored as canonical lowercase strings
// ("xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx") everywhere: in memory, JSON, the
// C ABI and Supabase (uuid columns).

#include <array>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>

namespace chronovault {

class Uuid {
public:
    Uuid() = default;  // nil UUID
    explicit Uuid(std::array<std::uint8_t, 16> bytes) : bytes_(bytes) {}

    /// Random version-4 UUID from a thread-local CSPRNG-seeded generator.
    static Uuid v4();
    /// Parses canonical 8-4-4-4-12 hex form (case-insensitive). Returns nullopt otherwise.
    static std::optional<Uuid> parse(std::string_view text);
    static bool is_valid(std::string_view text) { return parse(text).has_value(); }

    std::string to_string() const;  // lowercase canonical
    bool is_nil() const noexcept;
    const std::array<std::uint8_t, 16>& bytes() const noexcept { return bytes_; }

    friend bool operator==(const Uuid&, const Uuid&) = default;
    friend bool operator<(const Uuid& a, const Uuid& b) { return a.bytes_ < b.bytes_; }

private:
    std::array<std::uint8_t, 16> bytes_{};
};

/// Convenience: new random v4 UUID as a canonical string.
std::string new_id();

} // namespace chronovault
