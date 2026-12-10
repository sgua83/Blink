module bootstrap.object_restore;
import blink.windows.coff;
import bootstrap.object_read;

struct DecodedContract {
    u32 ok;
    u32 reserved;
    address bytes;
    u64 length;
};

struct RestoredObjectHandle {
    address object;
    RestoreObjectStatus status;
    u32 has_invalid_utf8;
    u32 invalid_contract;
    ReadBytes invalid_utf8;
};

extern "C" RestoredObjectHandle object_store_restore(
    RestoreSource source,
    u32 is_native,
    u32 same_producer,
    address reused_libs,
    u64 reused_lib_count,
    address contract_ctx,
    cfn<DecodedContract,address,ReadBytes,u32> decode_contract,
    cfn<void,address,address,u64> release_contract
) on cpu;
