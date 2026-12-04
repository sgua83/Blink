module blink.unicode_scalar;
// Pure value facts shared by the Unicode API and source-text decoding.
// The bit layout preserves the original scalar encoder; valid Unicode units
// are consumed after the caller's is_scalar check.
struct Utf8Units {u32 length;u32 bits;};
bool is_scalar(u32 value) on cpu;
Utf8Units utf8_units(u32 value) on cpu;

enum Utf8Issue:u32 { None=0; InvalidLead=1; Truncated=2; InvalidContinuation=3; InvalidSequence=4; };
// The caller has at least one byte. Incomplete and malformed runs consume only their valid prefix.
struct Utf8Prefix { u32 value; u32 bytes; Utf8Issue issue; };
Utf8Prefix utf8_prefix(u32 first,u32 second,u32 third,u32 fourth,u64 available) on cpu;
