module codec.native_code_store;
import codec.value_wire;

struct NcBytes {
    address data;
    u64 length;
};

struct NcTailRegion {
    u64 end;
    u32 kind;
    u32 reserved;
};

struct NcSummary {
    NcBytes bytes;
    NcBytes unwind;
    NcBytes tails;
    NcBytes saved_abi;
    NcBytes saved_ops;
    u64 function_end;
    u64 reloc_count;
    u64 call_count;
    u64 ref_count;
    u32 stack_bytes;
    u32 has_tails;
    u32 has_refs;
    u32 has_saved_sources;
};

struct NcRelocView {
    u64 offset;
    u32 kind; // 0=Print, 1=External, 2=Function
    u32 scalar;
    NcBytes first;
    NcBytes second;
};

struct NcCallView {
    u64 offset;
    u32 direct;
    u32 reserved;
};

struct NcRefView {
    u64 target;
    NcBytes fields; // data = *const u64, length = count of u64s
};

struct NcCodeBuf {
    address image;
    u64 end;
};

struct NcTailStorage {
    address image;
    address regions;
    address unwind;
};

struct NcTailRefOut {
    address fields;
    address entry;
};

struct NcCodeTail {
    u64 end;
    u64 region_count;
    u64 unwind_bytes;
    u64 function_end;
    u32 stack_bytes;
};

struct NcLeafOut {
    address image;
    address unwind;
    address regions;
};

struct NcRestoredRef {
    u64 target;
    NcBytes fields;
};

extern "C" address native_code_empty() on cpu;
extern "C" address native_code_for_emission() on cpu;
extern "C" address native_code_clone(address handle) on cpu;
extern "C" void native_code_drop(address handle) on cpu;
extern "C" address native_code_take_layout(address handle) on cpu;

extern "C" NcSummary native_code_summary(address handle) on cpu;
extern "C" NcRelocView native_code_reloc(address handle, u64 index) on cpu;
extern "C" NcCallView native_code_call(address handle, u64 index) on cpu;
extern "C" NcRefView native_code_ref(address handle, u64 index) on cpu;

extern "C" NcCodeBuf native_code_reserve_bytes(address handle, u64 extra) on cpu;
extern "C" void native_code_commit_bytes(address handle, u64 new_len) on cpu;
extern "C" void native_code_append_bytes(address handle, address data, u64 len) on cpu;
extern "C" void native_code_push_reloc(
    address handle,
    u64 offset,
    u32 kind,
    u32 scalar,
    address first_data,
    u64 first_len,
    address second_data,
    u64 second_len
) on cpu;
extern "C" void native_code_push_call(address handle, u64 offset, u32 direct) on cpu;

extern "C" NcTailStorage native_code_reserve_tail(
    address handle, u64 bytes_extra, u64 regions_count, u64 refs_count, u64 unwind_extra
) on cpu;
extern "C" NcTailRefOut native_code_reserve_tail_fields(address handle, u64 target, u64 count) on cpu;
extern "C" void native_code_publish_tail_ref(address handle, u64 count) on cpu;
extern "C" void native_code_complete_tail(address handle, NcCodeTail facts) on cpu;
extern "C" NcLeafOut native_code_reserve_leaf(address handle, u64 bytes_extra, u64 regions_count) on cpu;

extern "C" void native_code_apply_restored(
    address handle,
    NcBytes tails,
    u32 has_refs,
    NcBytes refs,
    NcBytes abi,
    NcBytes ops
) on cpu;
extern "C" void native_code_set_saved_sources(address handle, NcBytes abi, NcBytes ops) on cpu;

extern "C" void native_code_encode_tail_refs(
    address handle,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append);

extern "C" void native_code_encode_saved_sources(
    address handle,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append);

extern "C" void native_code_write(
    address handle,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append);
extern "C" NcBytes native_code_encode_bytes(address handle) on cpu;
extern "C" void native_code_free_bytes(address data) on cpu;

extern "C" ReadStatus native_code_read(
    Bytes input,
    inout u64 position,
    inout address handle,
    address fail_context,
    cfn<ReadStatus, address, address, u64> fail_utf8
) on cpu requires nonzero(fail_utf8);
