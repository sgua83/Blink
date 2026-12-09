module blink.windows.cpu_image;
import blink.windows.coff;

struct NativeLibraryOpen { handle value; u32 os_code; u32 allocation_failed; };
struct NativeLibrarySymbol { address value; u32 os_code; };

// Each successful open returns one reference. Callers retain it through the
// last consumer of the library's code and release it once.
extern "C" NativeLibraryOpen open_native_library(address name, u64 length) on cpu;
extern "C" NativeLibrarySymbol native_library_symbol(handle library, address nul_name) on cpu;
extern "C" void release_native_library(handle library) on cpu;

struct ImageName {
    ReadBytes library;
    ReadBytes symbol;
};
struct ImageCode {
    address original;
    ReadBytes bytes;
    ReadBytes unwind;
    u64 function_end;
    u64 patch_count;
};
enum ImageTarget:u32 { Missing=0; Root=1; Section=2; External=3; Print=4; };
struct CodePatch {
    u64 offset;
    ImageTarget target;
    u32 scalar;
    ImageName name;
};
struct ImageSection {
    ReadBytes bytes;
    u64 patch_count;
    u32 flags;
    ReadBytes name;
};
struct SectionPatch {
    u64 offset;
    u64 section_index;
    u64 section_value;
    u32 kind;
    u32 external;
    ImageName name;
};
struct SymbolPosition {
    u64 index;
    u64 value;
    ImageTarget target;
};
struct ImageInput {
    address context;
    u64 function_start;
    u64 function_count;
    u64 section_count;
    u32 has_module;
    ReadBytes runtime_library;
    cfn<ImageCode,address> next_code;
    cfn<ReadBytes,address,u64> function_name;
    cfn<CodePatch,address,u64> code_patch;
    cfn<ImageSection,address,u64> section;
    cfn<SectionPatch,address,u64,u64> section_patch;
    cfn<SymbolPosition,address,ReadBytes> module_symbol;
    cfn<address,address,ReadBytes> resource;
};
enum ImageFailure:u32 {
    None=0; Heap=1; Windows=2; Range=3; Unwind=4; Function=5;
    Library=6; Symbol=7; Nul=8; Resource=9;
    Relocation=10; RelocationPosition=11; RelocationValue=12;
};
struct ImageError { ImageFailure kind; u32 detail; ImageName name; };
struct ImageResult {
    address owner;
    address base;
    address table;
    u64 code_count;
    u64 factory_count;
    address factories;
    ImageError error;
};

// The input and its callbacks are synchronous borrows. The returned owner holds
// mapped pages, registered unwind tables and loaded libraries until release.
extern "C" ImageResult load_image(ImageInput input) on cpu
    requires nonzero(input.next_code) requires nonzero(input.function_name) requires nonzero(input.code_patch)
    requires nonzero(input.section) requires nonzero(input.section_patch)
    requires nonzero(input.module_symbol) requires nonzero(input.resource);
extern "C" void release_image(address owner) on cpu;

struct MemoryInformation {
    address base_address;
    address allocation_base;
    u32 allocation_protect;
    u16 partition_id;
    u64 region_size;
    u32 state;
    u32 protect;
    u32 kind;
};
struct MemoryResult { MemoryInformation info; u32 error; };
extern "C" MemoryResult query_image_memory(address entry) on cpu;
