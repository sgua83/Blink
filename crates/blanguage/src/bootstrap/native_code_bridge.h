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

extern "C" EncodedBytes native_code_owner_bytes(address owner) on cpu;
extern "C" NativeEncoding write_native_code_owner(address owner, NativeCodeSource source, u64 ip, ArtifactSink sink) on cpu
    requires nonzero(sink.append) requires nonzero(source.decode) requires nonzero(source.origin);
extern "C" void write_native_source_owner(
    address owner, ImageRange range, ArtifactSink sink,
    cfn<void, address, ArtifactSink, ImageRange, ImageOriginKind> origin
) on cpu requires nonzero(sink.append) requires nonzero(origin);
extern "C" RelocationText encode_owner_relocations(address owner) on cpu;
