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
    RestoreError error;
    ReadBytes failed_member;
};

struct RestoredObjectBatch {
    address handles;
    u64 count;
    RestoreError error;
    ObjectArchiveRead archive_read;
    ReadBytes failed_member;
};

extern "C" RestoredObjectHandle object_store_restore(
    ReadBytes input,
    ReadBytes section_headers,
    ReadBytes native_name,
    address reuse_state,
    u64 format,
    RestoreMode mode,
    u32 is_native,
    address contract_ctx,
    cfn<DecodedContract,address,ReadBytes,u32> decode_contract,
    cfn<void,address,address,u64> release_contract
) on cpu;

extern "C" RestoredObjectBatch object_store_restore_interfaces(
    ReadBytes input,
    u64 format,
    address contract_ctx,
    cfn<DecodedContract,address,ReadBytes,u32> decode_contract,
    cfn<void,address,address,u64> release_contract
) on cpu;

extern "C" RestoredObjectBatch object_store_restore_library(
    address library,
    ReadBytes input,
    u64 format,
    u32 is_native,
    RestoreMode mode,
    address contract_ctx,
    cfn<DecodedContract,address,ReadBytes,u32> decode_contract,
    cfn<void,address,address,u64> release_contract
) on cpu;

extern "C" RestoredObjectHandle object_store_extract_library_member(
    address library,
    ReadBytes input,
    ReadBytes symbol,
    u64 format,
    u32 is_native,
    RestoreMode mode,
    address contract_ctx,
    cfn<DecodedContract,address,ReadBytes,u32> decode_contract,
    cfn<void,address,address,u64> release_contract
) on cpu;

extern "C" void release_restored_batch(address handles) on cpu;
