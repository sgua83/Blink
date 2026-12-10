module bootstrap.object_encode;
import bootstrap.bindings;
import bootstrap.metadata;
import bootstrap.host_file;

struct ObjectCoffEncoded {
    HostBytes bytes;
    u32 metadata_error;
    u32 coff_error;
    MetadataBytes conflict;
};

extern "C" ObjectCoffEncoded object_store_encode_coff(
    address obj, u64 format, BindingBytes build_bytes, u32 has_build
) on cpu;

extern "C" u32 object_store_with_coff_plan(
    address obj, address context, cfn<void,address,address> consume
) on cpu requires nonzero(consume);
