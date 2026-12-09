module bootstrap.archive;
// Windows x64 C ABI: four and three 8-byte fields, respectively.
const u64 MEMBER_BYTES=32u64;
const u64 SYMBOL_BYTES=24u64;
struct ArchiveMember {
    address name;u64 name_length;
    u64 byte_length;
    u64 offset;
};
struct ArchiveSymbol {address name;u64 name_length;u64 member;};
struct ArchiveInput {address members;u64 member_count;address symbols;u64 symbol_count;};
struct ArchiveLayout {u64 length;u64 first;u64 second;u64 names;u32 error;};
struct ArchiveEntry {address name;u64 name_length;u64 byte_length;u32 status;};
struct ArchiveWriteResult {u64 length;u32 error;};
extern "C" void declare_symbol(address writer,address name,u64 length) on cpu;
extern "C" ArchiveWriteResult write_archive(address context,cfn<ArchiveEntry,address,address> next,
    cfn<address,address,u64> allocate,cfn<void,address,address> body) on cpu
    requires nonzero(next) requires nonzero(allocate) requires nonzero(body);

struct ArchiveRange {u64 start;u64 length;};
struct ArchiveReadMember {ArchiveRange name;ArchiveRange body;};
struct ArchiveReadResult {u32 error;u64 at;ArchiveRange invalid_name;};
extern "C" bool has_signature(address bytes, u64 length) on cpu;
// List validated physical members in input order. The caller owns the bytes
// and releases the returned member list via release_member_list.
struct ArchiveMemberList { address members; u64 count; ArchiveReadResult read; };
extern "C" ArchiveMemberList list_members(address bytes, u64 length) on cpu;
extern "C" void release_member_list(address members) on cpu;

// A successful load transfers the directory. Its ranges borrow the original
// archive until library_destroy.
struct ArchiveLoad { address library; ArchiveReadResult read; };
// File arguments classified as archives use their COFF directory. An embedded entry uses its native COFF symbol table.
extern "C" ArchiveLoad load(address bytes, u64 length, bool external_archive) on cpu;

struct ArchiveMemberState {ArchiveReadMember member;u32 available;};
struct ArchiveSelection {ArchiveReadMember member;u32 result;};
extern "C" u64 library_member_count(address library) on cpu;
extern "C" ArchiveMemberState library_member(address library,u64 index) on cpu;
// On success the directory marks the row taken and returns its original ranges.
extern "C" ArchiveSelection library_take(address library,address name,u64 length) on cpu;
extern "C" void library_destroy(address library) on cpu;
