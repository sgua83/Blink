module bootstrap.object_read;
import blink.windows.coff;

import bootstrap.metadata_read;
import bootstrap.bindings;

// Borrowed rows replace the original physical-to-loaded section map.
struct ObjectSection {
    ReadBytes name;ReadBytes bytes;u64 flags;u64 relocations;u64 relocation_count;u64 mapped;u64 zero_fill;
    address decoded_relocations;u64 decoded_count;
};
struct ObjectParts { ReadBytes metadata; ReadBytes runtime; u64 build_section; };
struct ObjectRows {address values;u64 count;};
// Import rows borrow the contiguous DLL/name payload and store its split in value.
// An invalid import keeps its read error in value until a relocation uses the row.
struct ObjectSymbol {ReadBytes name;u32 value;i16 section;u8 external;u8 role;};
struct ObjectSymbols {address values;u64 count;};
struct SectionDefinition {u16 owner;u8 selection;u8 present;};
struct ObjectTarget {
    u64 kind;u64 section;u64 value;ReadBytes dll;ReadBytes name;u32 error;
};
struct ObjectScanStatus { u32 error; u32 complete; };
enum ArchiveExportState:u32 { Other=0; Module=1; MissingMetadata=2; InvalidSection=3; Allocation=4; };
struct ArchiveExportScan {u32 format_error;u32 metadata_error;ArchiveExportState state;};
struct ArchiveExportSink {
    address names;
    cfn<u32,address,ReadBytes> validate;
    address context;
    cfn<void,address,ReadBytes> emit;
};
extern "C" ArchiveExportScan archive_exports(ReadBytes input,ReadBytes headers,u64 format,ArchiveExportSink sink) on cpu
    requires nonzero(sink.validate) requires nonzero(sink.emit);
extern "C" ObjectScanStatus object_metadata_sections(ReadBytes input, ReadBytes headers, u32 include_runtime,
    inout ObjectParts parts, inout ReadSymbols table, address context, cfn<u32,address,ReadBytes> validate) on cpu
    requires nonzero(validate);
extern "C" ObjectScanStatus object_definitions(ReadBytes input, ReadSymbols table, address context,
    cfn<u32,address,ReadBytes> consume) on cpu requires nonzero(consume);
struct ReuseName { ReadBytes name; u64 defined; };
struct ReuseNames { address rows; u64 count; };
struct ReuseRead { ReuseNames names; ReadSymbols table; u32 metadata_error; u32 object_error; };
// The result owns the rows, including on error. Names borrow the original COFF
// bytes until the caller finishes the reuse decision and releases the rows.
extern "C" ReuseRead reuse_import_names(ReadBytes input, ReadSymbols table, MetaCursor bindings,
    u64 binding_count, address context, cfn<u32,address,ReadBytes> validate) on cpu requires nonzero(validate);
extern "C" void release_reuse_names(address rows) on cpu;
enum HostBuildError:u32 { None=0; Truncated=1; Placement=2; };
struct HostBuildSection {
    u64 index;u64 sections;u64 start;u64 end;u64 symbols;u64 length;HostBuildError error;
};
extern "C" void write_host_member(ReadBytes input,read HostBuildSection build,address output) on cpu;
struct HostGroupSpan {address rows;u64 count;};
struct HostSymbolView {HostGroupSpan external;HostGroupSpan anchors;};
struct HostCoffMember {
    address sections;u64 section_count;u64 bound_count;address symbols;BindingBytes namespace;u64 ordinal;
};
extern "C" HostSymbolView host_symbol_view(address symbols) on cpu;
extern "C" void host_release_symbols(address symbols) on cpu;
struct HostArchiveSink {
    address names;
    cfn<u32,address,ReadBytes> section_name;
    cfn<u32,address,ReadBytes,u64> symbol_name;
    address context;
    address imports;
    cfn<void,address,address,HostBuildSection,bool> whole;
    cfn<bool,address,HostCoffMember> group;
};
struct HostArchiveStatus {ArchiveExportScan scan;u32 object;HostBuildError build;};
// Member outputs retain symbol storage and borrow original bytes. Physical group rows are synchronous.
extern "C" HostArchiveStatus read_host_archive(ReadBytes input,ReadBytes headers,u64 format,
    BindingBytes runtime,HostArchiveSink sink) on cpu
    requires nonzero(sink.section_name) requires nonzero(sink.symbol_name)
    requires nonzero(sink.whole) requires nonzero(sink.group);
struct RestoreRelocations { address values; u64 count; };
struct RestoreSource {
    ReadBytes input;
    ReadBytes headers;
    ReadSymbols table;
    ReadBytes native_name;
    address reused_prefix;
    MetaCursor reused_cursor;
    u64 format;
    u64 relocation_stride;
    u32 stack_output;
};
struct RestoreObjectSink {
    address context;
    address name_context;
    cfn<u32,address,ReadBytes,u64> symbol_name;
    cfn<u32,address,ReadBytes> section_name;
    cfn<void,address,ReadBytes> archive;
    cfn<void,address,ReadBytes,ReadBytes,u64,u64> section;
    cfn<void,address,u64,u64> associate;
    cfn<void,address,u64,u64,u32,ObjectTarget> relocation;
    cfn<RestoreRelocations,address,u64> relocated;
    cfn<u32,address,ReadBytes,u32> bind_import;
    cfn<u32,address,ReadBytes> take_contract;
    cfn<void,address,ObjectSymbol,u64,u32> definition;
    cfn<void,address,MetaFrame> frame;
    cfn<void,address,MetaCall> call;
};
struct RestoreObjectStatus { u32 format; u32 object; u32 metadata; };
extern "C" RestoreObjectStatus restore_object(RestoreSource source, RestoreObjectSink sink,
    MetaNameSink names, MetaReceiver metadata) on cpu
    requires nonzero(sink.symbol_name) requires nonzero(sink.section_name)
    requires nonzero(sink.archive)
    requires nonzero(sink.section) requires nonzero(sink.associate) requires nonzero(sink.relocation)
    requires nonzero(sink.relocated) requires nonzero(sink.bind_import) requires nonzero(sink.take_contract) requires nonzero(sink.definition)
    requires nonzero(sink.frame) requires nonzero(sink.call)
    requires nonzero(names.emit)
    requires nonzero(metadata.kind) requires nonzero(metadata.valid_text) requires nonzero(metadata.binding)
    requires nonzero(metadata.resource) requires nonzero(metadata.code);
