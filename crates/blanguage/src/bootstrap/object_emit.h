module bootstrap.object_emit;
import bootstrap.bindings;
import bootstrap.unwind;

struct NativeFunctionPlan {
    u32 text_flags;
    u32 unwind_flags;
    usize pdata;
    usize xdata;
    RuntimeFunctionFields fields;
};
extern "C" NativeFunctionPlan function_sections(usize text,u32 end,u32 unwind,address record) on cpu;

enum NativeTargetKind:u32 { Print=0; External=1; Function=2; };
struct EmittedInputRelocation {
    usize offset;
    NativeTargetKind kind;
    u32 scalar;
    BindingBytes first;
    BindingBytes second;
};
struct EmittedInputCall {
    usize offset;
    u32 direct;
    u32 reserved;
};
struct EmittedFunctionInput {
    BindingBytes name;
    address code;
    u64 function_end;
    u32 stack_bytes;
    u32 entry;
    usize reloc_start;
    usize reloc_count;
    usize call_start;
    usize call_count;
};
struct EmitObjectInput {
    address functions;
    usize function_count;
    usize factory_count;
    u32 application;
    u32 reserved;
    address relocations;
    address calls;
    address imports;
    usize import_count;
    BindingBytes prefix;
    BindingBytes runtime;
};

enum EmitObjectStatus:u32 { Ready=0; FunctionEndOverflow=1; MissingFunction=2; };
enum EmittedSectionKind:u32 {
    InputText=0;
    InputXdata=1;
    GeneratedText=2;
    GeneratedPdata=3;
    GeneratedXdata=4;
};
enum EmittedRelocTarget:u32 { Section=0; Symbol=1; Import=2; };
struct EmittedRelocation {
    usize section;
    usize offset;
    u16 kind;
    u16 reserved;
    EmittedRelocTarget target;
    usize target_section;
    BindingBytes dll;
    BindingBytes name;
};
struct EmittedSection {
    EmittedSectionKind kind;
    u32 flags;
    usize source_index;
    address bytes;
    usize length;
    usize pdata;
    usize xdata;
    u32 has_associated;
    u32 layout_kind;
    u32 layout_scalar;
    u32 reserved;
};
enum EmittedFrameKind:u32 { Startup=0; Entry=1; Defined=2; PrintHelper=3; ThunkHelper=4; };
struct EmittedFrame {
    EmittedFrameKind kind;
    u32 local;
    usize section;
    usize source_index;
    usize call_start;
    usize call_count;
};
struct EmittedCall {
    usize relocation;
    u32 kind;
    u32 reserved;
};
struct EmittedFactory {
    usize offset;
    u16 kind;
    u16 reserved;
    u32 pad;
    usize section;
};
struct EmittedObject {
    EmitObjectStatus status;
    u32 stack_bytes;
    usize first_factory_frame;
    usize main_section;
    u32 has_main;
    u32 reserved;
    BindingBytes missing_function;
    address sections;
    usize section_count;
    address relocations;
    usize relocation_count;
    address frames;
    usize frame_count;
    address calls;
    usize call_count;
    address factories;
    usize factory_count;
    address owner;
};

extern "C" EmittedObject emit_native_object(EmitObjectInput input) on cpu;
extern "C" void release_emitted_object(address owner) on cpu;
