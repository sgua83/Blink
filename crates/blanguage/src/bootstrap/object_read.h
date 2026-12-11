module bootstrap.object_read;
import blink.windows.coff;

import bootstrap.metadata_read;
import bootstrap.bindings;
import bootstrap.build_digest;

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
struct ObjectScanStatus { ReadBytes invalid_utf8; u32 error; u32 complete; };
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
    inout ObjectParts parts, inout ReadSymbols table) on cpu;
struct ReuseName { ReadBytes name; u64 defined; };
struct ReuseNames { address rows; u64 count; };
struct ReuseRead { ReuseNames names; ReadSymbols table; ReadBytes invalid_utf8; u32 metadata_error; u32 object_error; };
// The result owns the rows, including on error. Names borrow the original COFF
// bytes until the caller finishes the reuse decision and releases the rows.
extern "C" ReuseRead reuse_import_names(ReadBytes input, ReadSymbols table, MetaCursor bindings,
    u64 binding_count) on cpu;
extern "C" void release_reuse_names(address rows) on cpu;
enum HostBuildError:u32 { None=0; Truncated=1; Placement=2; };
struct HostBuildSection {
    u64 index;u64 sections;u64 start;u64 end;u64 symbols;u64 length;HostBuildError error;
};
enum HostMemberKind:u32 { Borrowed=0; Trimmed=1; Generated=2; };
struct HostBuffer {address rows;u64 count;u64 capacity;};
struct HostArchiveMember {
    ReadBytes name;
    ReadBytes bytes;
    address symbols;
    HostBuildSection build;
    HostMemberKind kind;
};
struct HostArchiveSink {
    address names;
    cfn<u32,address,ReadBytes> section_name;
    cfn<u32,address,ReadBytes,u64> symbol_name;
    ReadBytes source;
    address imports;
    address members;
};
struct HostArchiveStatus {ArchiveExportScan scan;u32 object;HostBuildError build;u32 coff;};
// The member table owns generated groups and symbols; whole members borrow the original input.
extern "C" HostArchiveStatus read_host_archive(ReadBytes input,ReadBytes headers,u64 format,
    BindingBytes runtime,HostArchiveSink sink) on cpu
    requires nonzero(sink.section_name) requires nonzero(sink.symbol_name);
address archive_member_at(address rows,u64 index) on cpu;
extern "C" void declare_host_member(read HostArchiveMember member,address writer) on cpu;
extern "C" void write_host_archive_member(read HostArchiveMember member,address output) on cpu;
extern "C" void release_host_members(address rows,u64 count) on cpu;
enum RestoreMode:u32 { Full=0; LinkNoStack=1; LinkWithStack=2; InterfaceOnly=3; LibrariesOnly=4; };
struct RestoreSource {
    ReadBytes input;
    ReadBytes headers;
    ReadSymbols table;
    ReadBytes native_name;
    address reused_prefix;
    MetaCursor reused_cursor;
    u64 format;
    RestoreMode mode;
    u32 has_archive;
};
struct RestoreObjectStatus { u32 format; u32 object; u32 metadata; };
struct RestoredRequirement { ReadBytes name; u64 kind; };
struct RestoredBinding { ReadBytes name; ReadBytes value; u32 consumed; u32 reserved; };
struct RestoredSection {
    ReadBytes name;
    ReadBytes body;
    u64 flags;
    u64 zero_fill;
    u64 reloc_start;
    u64 reloc_count;
};
struct RestoredAssociation { u64 parent; u64 child; };
struct RestoredRelocation {
    u64 offset;
    u64 section;
    u64 target_kind;
    u64 target_section;
    u64 target_value;
    ReadBytes dll;
    ReadBytes name;
    u32 kind;
    u32 reserved;
};
struct RestoredDefinition {
    ObjectSymbol symbol;
    u64 section;
    u64 binding_index;
};
struct RestoredResource {
    ReadBytes prefix;
    u64 types;
    u64 programs;
    ReadBytes abi;
    u32 present;
    u32 reserved;
};
struct RestoredObject {
    RestoreObjectStatus status;
    u32 has_invalid_utf8;
    ReadBytes invalid_utf8;
    MetaHeader header;
    ReadBytes archive;
    RestoredResource resource;
    address requirements;
    u64 requirement_count;
    address libraries;
    u64 library_count;
    address exports;
    u64 export_count;
    address resource_codes;
    u64 resource_code_count;
    address bindings;
    u64 binding_count;
    address sections;
    u64 section_count;
    address associations;
    u64 association_count;
    address relocations;
    u64 relocation_count;
    address definitions;
    u64 definition_count;
    address frames;
    u64 frame_count;
    address calls;
    u64 call_count;
    address owner;
};
struct RestoreError {
    u32 group;
    u32 code;
    ReadBytes invalid_utf8;
};

struct ObjectArchiveRange { u64 start; u64 length; };
struct ObjectArchiveMember { ObjectArchiveRange name; ObjectArchiveRange body; };
struct ObjectArchiveRead { u32 error; u64 at; ObjectArchiveRange invalid_name; };
struct ObjectArchiveList { address members; u64 count; ObjectArchiveRead read; };
struct ObjectArchiveMemberState { ObjectArchiveMember member; u32 available; };
struct ObjectArchiveSelection { ObjectArchiveMember member; u32 result; };

struct ReusePrepared {
    address state;
    address import_rows;
    u64 import_count;
    RestoreError error;
};
extern "C" MetaPrefix read_metadata_prefix(inout MetaCursor cursor, u64 format) on cpu;
extern "C" RestoredObject restore_object(RestoreSource source) on cpu;
extern "C" RestoredObject restore_from_reuse(address reuse_state, ReadBytes input, ReadBytes headers,
    ReadBytes native_name, u64 format, RestoreMode mode) on cpu;
extern "C" ReusePrepared begin_reuse_inputs(ReadBytes input, ReadBytes headers, u64 format) on cpu;
extern "C" void release_reuse_inputs(address state) on cpu;
extern "C" void release_restored_object(address owner) on cpu;
extern "C" bool object_archive_has_signature(ReadBytes input) on cpu;
extern "C" ObjectArchiveList object_archive_list_members(ReadBytes input) on cpu;
extern "C" void object_archive_release_members(address members) on cpu;
extern "C" u64 object_library_member_count(address library) on cpu;
extern "C" ObjectArchiveMemberState object_library_member(address library, u64 index) on cpu;
extern "C" ObjectArchiveSelection object_library_take(address library, ReadBytes name) on cpu;

// Write the 69 ASCII bytes of the cache filename into the caller's buffer.
extern "C" void entry_image_name(DigestField source, DigestField root, DigestField entry,
    DigestField target, address output) on cpu;
