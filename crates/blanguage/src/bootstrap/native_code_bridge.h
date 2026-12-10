module bootstrap.native_code_bridge;
import bootstrap.bindings;
import bootstrap.object_build;
import bootstrap.artifact_encoding;

struct NativeCodeEntry {
    BindingBytes name;
    address code;
};

struct NativeBuildRequest {
    address entries;
    u64 entry_count;
    u64 factory_count;
    u32 application;
    u32 add_defined_symbols;
    address import_names;
    address import_contracts;
    u64 import_count;
    address export_names;
    address export_contracts;
    u64 export_count;
    BindingBytes prefix;
    BindingBytes runtime;
};

extern "C" EmittedObjectBuild object_build_from_native_codes(
    NativeBuildRequest req,
    ObjectBuildIdentity identity
) on cpu;

extern "C" ModuleImageResult module_code_write_report(
    address handle,
    ArtifactSink sink,
    address decode_ctx,
    cfn<u32, address, address, u64, u64, u64, u64, ArtifactSink> decode_cb
) on cpu requires nonzero(sink.append) requires nonzero(decode_cb);

extern "C" NativeCodeView native_code_artifact_view(address owner) on cpu;
extern "C" NativeOffset native_code_owner_call_site(address owner, u64 index) on cpu;
extern "C" RelocationRow native_code_reloc_row(address handle, u64 index) on cpu;
extern "C" NativeTailReference native_code_owner_reference(address owner, u64 index) on cpu;
extern "C" EncodedBytes native_code_coff_tail_ref(address handle, u64 index, inout u64 target) on cpu;
