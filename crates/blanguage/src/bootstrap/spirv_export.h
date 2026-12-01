module bootstrap.spirv_export;

struct EncodedBytes { address data; u64 length; };
enum EncodeStatus:u32 { Ready=0; FormatError=1; NoMemory=2; };
struct Encoding {
    EncodedBytes bytes;
    u64 word_offset;
    EncodeStatus status;
};

// Ready transfers JSON; FormatError transfers the decoder's reason.
extern "C" Encoding encode_spirv(address words,u64 count) on cpu;
extern "C" void release_spirv(address data) on cpu;
