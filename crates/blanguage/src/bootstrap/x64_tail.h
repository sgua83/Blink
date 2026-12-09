module bootstrap.x64_tail;
import bootstrap.x64_encoding;
import codec.ir_dataflow;

struct LiteralUse {
    u64 bits;
    u64 field;
    u64 ordinal;
    u64 wide;
};

struct LiteralUses {
    address data;
    u64 count;
    u64 capacity;
};

enum TailRegionKind:u32 { StackProbe=0; Alignment=1; Literal=2; };

struct TailRegion { u64 end; TailRegionKind kind; };

struct CodeTail { u64 end; u64 region_count; u64 unwind_bytes; u64 function_end; u32 stack_bytes; };

struct TailStorage { address image; address regions; address unwind; };

struct TailReferenceOutput { address fields; address entry; };

struct TailReferenceHost {
    cfn<TailReferenceOutput,address,u64,u64> reserve;
    cfn<void,address,u64> publish;
};

struct TailHost {
    cfn<TailStorage,address,u64,u64,u64,u64> reserve;
    cfn<void,address,CodeTail> complete;
    TailReferenceHost references;
};

struct ApplicationEntry {
    u32 length;
    u32 frame;
    u32 prolog;
    u32 main_field;
    u32 exit_field;
};

// Windows x64 C ABI of resource::ModuleImage.
struct NativeImageDescriptor { address data; usize bytes; address code; usize codes; };

const usize IMAGE_DATA=0u64;

const usize IMAGE_BYTES=8u64;

const usize IMAGE_CODE=16u64;

const usize IMAGE_CODES=24u64;

struct ModuleFactoryCode {
    u64 length;
    u64 image_field;
    u64 ranges_field;
};

struct FrameCreateCode {
    u64 length;
    u64 factory_field;
    u64 count_field;
    u64 target_field;
};

struct ResourceTailCode {
    u64 length;
    u64 base_field;
    u64 target_field;
};

struct ResourceCallCode {
    u64 length;
    u32 function_end;
    u32 prolog;
};

enum ResourceCallStatus:u32 { Complete=0; NumberRange=1; StackRange=2; };

struct ProgramCallInput {
    usize index;
    usize datasets;
    usize textures;
    Span uniforms;
};

struct ProgramCallHost {
    Host ir;
    address code;
    cfn<address,address,u64> reserve;
};

struct ProgramCallImage {
    ResourceCallCode code;
    u64 base_field;
    u64 call_field;
    u32 frame;
    ResourceCallStatus status;
};

struct CompletionLimit {
    usize parameter;
    u32 distance;
};

struct CompletionInterval { u64 lower; u64 upper; };

struct CompletionField {
    u32 offset;
    u64 known_mask;
    u64 known_value;
    Span intervals;
    Span limits;
};

struct CompletionStorage { address code; address intervals; };

struct CompletionImage {
    ResourceCallCode code;
    u64 interval_bytes;
    u32 frame;
    ResourceCallStatus status;
};

struct CompletionHost {
    address output;
    cfn<CompletionField,address,u32> field;
    cfn<CompletionLimit,address,usize> limit;
    cfn<CompletionInterval,address,usize> interval;
    cfn<CompletionStorage,address,u64,u64,u32> reserve;
    cfn<void,address,u64,u64,u32> relocate;
};

struct LibraryRunLayout {
    u32 frame;
    u32 uniforms;
    u64 capacity;
};

struct LibraryEntryCode {
    u64 length;
    u32 function_end;
    u32 prolog;
    u32 frame;
    u64 call;
    u64 host;
};

struct LibraryCreateCode {
    LibraryEntryCode entry;
    u64 cpu;
    u64 gpu;
    u64 factories;
    u64 count;
};

struct LibraryDestroyCode { u64 length; u64 call; u64 host; };

struct PrintEncoding {
    u32 length;
    u32 unwind_length;
    u32 local;
    u32 create_locale;
    u32 format;
    u32 free_locale;
    u32 stdout_handle;
    u32 write;
};

void register_literal(inout LiteralUses uses, u64 field, u64 bits, bool wide) on cpu;

void drop_literal_uses(read LiteralUses uses) on cpu;

void tail_region(address regions,u64 ordinal,u64 end,TailRegionKind kind) on cpu;

u64 literal_start(u64 from) on cpu;

void literal_padding(u64 base, u64 from, u64 start) on cpu;

void write_tail_reference(address context,TailReferenceHost host,u64 target,Span fields) on cpu
    requires nonzero(host.reserve) requires nonzero(host.publish);

// The original owner lends the current image, tail records and unwind storage.
void write_code_tail(u64 end,u32 stack_bytes,u64 probe,read LiteralUses literals,Span operations,u8 prolog,
    address context,TailHost host) on cpu requires nonzero(host.reserve) requires nonzero(host.complete)
    requires nonzero(host.references.reserve) requires nonzero(host.references.publish);

// The caller owns seventeen output bytes. Offsets are relative to the entry.
extern "C" ApplicationEntry application_entry(address output) on cpu;

// The x64 C aggregate return uses the caller's output in RCX. The emitter
// writes at most 64 bytes and reports the two section-address relocations.
extern "C" ModuleFactoryCode module_factory_code(u64 bytes, u64 codes, address output) on cpu;

// Each caller owns 32 bytes. All fields locate x64 REL32 relocations.
extern "C" FrameCreateCode frame_create_code(address output) on cpu;

extern "C" ResourceTailCode resource_allocate_code(u32 index, address output) on cpu;

extern "C" ResourceTailCode task_start_code(address output) on cpu;

extern "C" ProgramCallImage emit_program_call(ProgramCallInput input, ProgramCallHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.reserve);

extern "C" CompletionImage emit_completion(address fields, u32 count, CompletionHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.limit) requires nonzero(host.interval)
    requires nonzero(host.reserve) requires nonzero(host.relocate);

// The create entry owns a 72-byte Win64 call frame and needs 128 output bytes.
extern "C" LibraryCreateCode library_create_code(u32 has_cpu, u32 has_gpu, u32 has_factories, address output) on cpu;

extern "C" LibraryRunLayout library_run_layout(u32 datasets, u32 dataset_addresses, u32 uniforms) on cpu;

// The caller provides one address flag per dataset and layout.capacity output bytes.
extern "C" LibraryEntryCode library_run_code(LibraryRunLayout layout, address dataset_addresses,
    u32 datasets, u32 uniforms, address output) on cpu;

extern "C" LibraryDestroyCode library_destroy_code(address output) on cpu;

// The caller owns 224 code bytes and 12 unwind bytes. UCRT offsets are zero
// for integer and boolean output. Other fields are relative to output.
extern "C" PrintEncoding print_helper(u32 scalar_code, address output, address unwind) on cpu;
