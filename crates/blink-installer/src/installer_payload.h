module installer_payload;

struct PayloadBytes { address data; u64 length; };
struct PayloadEntry { PayloadBytes name; PayloadBytes contents; };
struct PayloadFile { PayloadBytes name; address path; u64 path_units; };
enum PayloadError:u32 {
    None=0; Trailer=1; Layout=2; Name=3; Allocation=4; Compression=5; Decompression=6; File=7;
};
struct PayloadBuffer { PayloadBytes bytes; PayloadError error; u32 os_error; };
struct OpenPayload { PayloadBuffer content; u64 stub_length; u32 entries; };
struct PayloadCursor { u64 offset; u32 remaining; };

// A successful result owns its single allocation. Entries borrow from it.
extern "C" OpenPayload open_payload(PayloadBytes image) on cpu;
extern "C" PayloadEntry next_payload_entry(PayloadBytes content,inout PayloadCursor cursor) on cpu;
extern "C" PayloadBuffer pack_files(PayloadBytes stub,address files,u32 count) on cpu;
extern "C" void release_payload(PayloadBytes bytes) on cpu;
extern "C" PayloadBuffer read_installer_file(address name,u64 units) on cpu;

enum RecordError:u32 {
    None=0; Text=1; MissingFiles=2; FileField=3; NotArray=4; NotString=5;
    Unterminated=6; Escape=7; Unicode=8; Path=9; Unclosed=10; Allocation=11;
    MissingCommit=12; CommitField=13;
};
struct RecordIdentity { RecordError error; u32 has_commit; };
struct RecordFiles { PayloadBytes names; u64 count; RecordError error; };

extern "C" RecordIdentity read_release_identity(PayloadBytes record) on cpu;
// The complete list is validated before its single allocation is transferred.
extern "C" RecordFiles read_release_files(PayloadBytes record) on cpu;
extern "C" PayloadBytes next_release_file(PayloadBytes names,inout u64 offset) on cpu;

struct VersionText { PayloadBytes bytes; bool valid; };
// Returns a trimmed borrow of the validated input.
extern "C" VersionText read_version_text(PayloadBytes text) on cpu;
