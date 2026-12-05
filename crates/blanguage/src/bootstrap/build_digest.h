module bootstrap.build_digest;

// The caller borrows the input and owns the 32 output bytes.
extern "C" void sha256(address input,u64 length,address output) on cpu;
// Writes exactly 64 ASCII characters into the caller's buffer.
extern "C" void sha256_hex(address input,u64 length,address output) on cpu;

struct DigestField { address bytes; u64 length; };

// Write the 69 ASCII bytes of the cache filename into the caller's buffer.
extern "C" void entry_image_name(DigestField source, DigestField root, DigestField entry,
    DigestField target, address output) on cpu;

// One caller-owned state per input stream. Update borrows the bytes only for the call.
struct DigestState {
    array<u32,8> words;
    array<u64,16> tail;
    u64 pending;
    u64 length;
};
extern "C" void digest_field(inout DigestState state, DigestField field) on cpu;
extern "C" DigestState sha256_start() on cpu;
extern "C" void sha256_update(inout DigestState state,address input,u64 length) on cpu;
extern "C" void sha256_finish(inout DigestState state,address output) on cpu;
