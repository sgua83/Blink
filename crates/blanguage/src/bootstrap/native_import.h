module bootstrap.native_import;
import bootstrap.bindings;

struct NativeImportMember { BindingBytes name; BindingBytes bytes; u64 slot_start; u64 slot_end; };
struct NativeImportArchive { address members; u64 count; u32 error; u32 coff_error; };

// Stored keys borrow the original relocation names until collection ends.
extern "C" bool collect_import(address owner,BindingKey key) on cpu;
extern "C" void release_imports(address storage) on cpu;
// The archive builder borrows these member names and full COFF bytes until writing finishes.
extern "C" NativeImportArchive build_members(address storage,BindingBytes runtime) on cpu;
extern "C" void release_members(address members,u64 count) on cpu;
