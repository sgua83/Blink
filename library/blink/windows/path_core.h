module blink.windows.path_core;
import blink.windows.path;

// Synchronous borrowed UTF16. The caller keeps all input, scratch and output
// storage alive through preparation and encoding; no address is retained.
struct UnitSpan { address data; u64 length; };
struct LexicalPrefix { u64 end; bool literal; };
struct ExtensionScan {
    bool found; u64 start; u64 stem; u64 size; bool only_dots;
    bool has_dot; u64 dot; u64 end;
};
struct JoinComponent { bool from_base; u64 start; u64 length; u64 kind; };
struct JoinPlan { u64 length; u64 components; u64 base_length; u64 separator; };
struct ExtensionPlan { u64 length; u64 copy; u64 append; };
extern "C" u32 GetFullPathNameW(address path,u32 capacity,address buffer,
    address file_part) on cpu from "KERNEL32.dll";

u16 unit(UnitSpan path,u64 index) on cpu;
bool lexical_separator(u16 unit,bool literal) on cpu;
LexicalPrefix lexical_prefix(UnitSpan path,bool nt_prefix) on cpu;
u64 component_capacity(UnitSpan path,bool literal) on cpu;
u64 join_components(UnitSpan path,u64 body,bool from_base,bool literal,
    address parts,u64 count) on cpu;
// Number of JoinComponent rows needed during this call, zero for direct copies.
extern "C" u64 join_scratch(UnitSpan base,UnitSpan path) on cpu;
extern "C" JoinPlan join_prepare(UnitSpan base,UnitSpan path,address scratch) on cpu;
extern "C" void join_encode(UnitSpan base,UnitSpan path,address scratch,
    JoinPlan plan,address output) on cpu;
extern "C" UnitSpan file_stem(UnitSpan path) on cpu;
UnitSpan file_extension(UnitSpan path) on cpu;
extern "C" ExtensionPlan extension_prepare(UnitSpan path,u64 extension_length) on cpu;
extern "C" void extension_encode(UnitSpan path,UnitSpan extension,
    ExtensionPlan plan,address output) on cpu;
// The input retains its NUL terminator. A nonempty allocation belongs to this call.
struct NativePath { address name; address allocation; usize units; u32 status; };
// Derived paths own their returned Windows storage until release_native_path.
result<bool,ExistsError> native_path_exists(address path) on cpu;
extern "C" NativePath executable_path() on cpu;
extern "C" NativePath join_owned_path(UnitSpan base,UnitSpan path) on cpu;
extern "C" NativePath extend_owned_path(UnitSpan path,UnitSpan suffix) on cpu;
extern "C" NativePath module_owned_path(UnitSpan root,UnitSpan name,u16 suffix) on cpu;

extern "C" NativePath absolute_path(address path,usize units) on cpu;
// Consume a successful absolute_path span. Nonliteral storage has six writable
// leading units; a literal span may borrow the original input. The returned
// NUL-terminated view keeps the same NativePath owner and is not retained.
UnitSpan extended_native_path(UnitSpan full) on cpu;
NativePath native_path(address path,usize units,bool prefer_verbatim) on cpu;
extern "C" void release_native_path(NativePath path) on cpu;
struct CanonicalSource { handle file; u32 status; bool input; };
struct CanonicalName { u32 units; u32 status; };
CanonicalSource normalized_canonical_source(address path,usize units) on cpu;
CanonicalName canonical_name(handle file,address output,u32 capacity) on cpu;
u32 close_canonical_source(handle file) on cpu;
extern "C" NativePath canonicalize_path(address path,usize units,address scratch,u32 capacity) on cpu;
// Parent length of a lexical file path. A root has no parent.
struct DestinationLeaf { u64 parent; u64 first; u64 last; };
DestinationLeaf destination_leaf(UnitSpan path,u64 root,bool literal) on cpu;
u64 canonical_parent_length(UnitSpan path) on cpu;
// The writable absolute input and both scratch buffers remain borrowed through
// result consumption. Nonempty NativePath allocations are released by the caller.
struct OutputDestination { NativePath directory; NativePath name; u32 case_sensitive; u32 exists; };
extern "C" OutputDestination output_destination(address path,usize units,address file_scratch,
    address directory_scratch,u32 capacity) on cpu;
extern "C" i32 output_name_order(UnitSpan left,UnitSpan right,u32 case_sensitive) on cpu;
result<void,DirectoryError> directory_tree(address path,usize units,bool prefer_verbatim) on cpu;
extern "C" u32 create_output_directories(address path,usize units) on cpu;

struct RenameInformation { address data; u32 bytes; };
enum RenameInformationError : u32 {
    LengthOverflow = 1;
    Allocation = 2;
    Nul(u32) = 3;
};
result<RenameInformation,RenameInformationError> rename_information(UnitSpan target,bool replace_existing) on cpu;
u32 rename_open_file(handle file,UnitSpan target,bool replace_existing) on cpu;
