module bootstrap.spirv_observation;

struct Words { address data; u64 count; };
struct Text { address bytes; u64 count; };
struct Host {
    address summary;
    address instructions;
    address diagnostic;
    cfn<void,address,address,u64> append;
};
struct ReadOutcome {
    u64 word_offset;
    bool valid;
};
extern "C" ReadOutcome read_module(Words input,Host host) on cpu requires nonzero(host.append);

struct BytesOutcome { ReadOutcome decoded; bool partial_word; };
// The caller owns a native file buffer with the original little-endian bytes.
extern "C" BytesOutcome read_bytes(address data,u64 length,Host host) on cpu requires nonzero(host.append);
extern "C" void finish(address output,Text instructions,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
