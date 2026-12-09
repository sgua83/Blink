module bootstrap.spirv_words;
import bootstrap.ir_dataflow;
import bootstrap.shader_requirements;
import codec.builtin_type;
import codec.ir_dataflow;
import codec.type_layout;

struct Features {
    u32 atomic64;
    u32 float64;
    u32 integer8;
    u32 integer16;
    u32 preserve32;
    u32 preserve64;
    u32 subgroup_basic;
    u32 subgroup_vote;
    u32 subgroup_arithmetic;
    u32 subgroup_ballot;
    u32 subgroup_shuffle;
    u32 subgroup_shuffle_relative;
    u32 acceleration;
    u32 position_fetch;
    u32 descriptor_indexing;
    u32 maximal_reconvergence;
};

struct Envelope {
    u32 bound;
    u32 ext;
    u32 entry;
    u32 workgroup_width;
    u32 prepare;
    Features features;
};

struct TextureObjectType { u32 object; u32 pointer; };

struct ShaderResourceIds {
    u32 vec3;
    u32 vec2;
    u32 vec4;
    u32 acceleration;
    u32 ray_pointer;
    u32 index_type;
    u32 global;
    u32 num_groups;
    u32 words32;
    u32 words64;
    u32 bytes;
    u32 shorts;
    u32 table_pointer;
    u32 push;
    u32 push_pointer;
    TextureObjectType sampled2;
    TextureObjectType sampled3;
    u32 texel_coordinate;
    u32 storage_rgba32f;
    u32 storage_rgba8;
};

struct ShaderEntryIds {
    array<u32,2> workgroup_inputs;
    array<u32,2> subgroup_inputs;
    array<u32,3> subgroup_builtins;
    array<u32,2> tile_inputs;
};

struct ShaderResourceTable { address data; usize pages; usize accelerations; usize textures; };

// Word streams remain owned by one shader until assembly or failure.
struct ShaderWordStream { address data; usize capacity; usize used; };

struct ShaderLocals { address slots; address arrays; usize array_count; };

const u32 SHADER_SCALAR_COUNT = u32(BuiltinScalar::I16) + 1;

struct ShaderScalarTypes {
    array<u32,SHADER_SCALAR_COUNT> types;
    array<u32,SHADER_SCALAR_COUNT> pointers;
};

struct ShaderConstantPool { address rows; usize slots; usize used; };

struct EmitStorage { address data; usize capacity; };

struct ShaderTileState { EmitStorage components; u32 lane; u32 length; };

enum ShaderFailure:u32 { None=0; Print=1; CpuCall=2; CpuTexture=3; CpuAddress=4; CpuFunction=5; FloatMath=6; AtomicAddress=7; SortPass=8; SegmentedPass=9; SharedLength=10; StorageImageFormat=11; };

struct ShaderStreams {
    ShaderWordStream definitions; ShaderWordStream decorations; ShaderWordStream body;
    ShaderLocals locals;
    u32 next_id; u32 current_label;
    ShaderResourceTable resources;
    ShaderResourceIds resource_ids;
    array<u32,2> ray_types;
    u32 ray_base;
    ShaderScalarTypes scalar_types;
    ShaderConstantPool constants;
    ShaderTileState tile;
    ShaderFailure rejection;
    u32 index;
};

enum TypeShape:u32 { Void=0; Vector=1; Matrix=2; SampledImage=3; Array=4; Function=5; Acceleration=6; RayQuery=7; Image=8; Pointer=9; StorageImage2D=10; };

// A zero length ID selects the runtime array for the page table.
struct ShaderResourceInput {
    usize buffers;
    usize slots;
    usize indirect;
    usize textures;
    usize accelerations;
    u32 uniform_bytes;
    u32 publishes_summary;
    u32 single_group;
    u32 argument_pass;
    u32 grid;
};

enum TextureImageFormat:u32 { Sampled=0; Rgba32f=1; Rgba8=4; UnsupportedStorage=4294967295; };

struct TextureDeclaration { u32 dimensions; u32 arrayed; u32 length; TextureImageFormat image_format; };

struct ShaderResourceHost {
    address textures;
    cfn<TextureDeclaration,address,usize> texture;
};

enum StorageClass:u32 {
    UniformConstant=0; Input=1; Workgroup=4; Function=7; PushConstant=9; StorageBuffer=12; PhysicalStorageBuffer=5349;
};

enum VariableAnnotation:u32 { Descriptor=0; PageTable=1; BuiltIn=2; };

struct FunctionLocal { usize end; Node ty; };

// Pinned to the original local declarations for the duration of this shader.
struct PrivateArray { usize end; Span components; u32 variable; BuiltinScalar unit; };

struct FunctionStorageInput {
    ShaderInstructions code;
    usize slots;
    usize rays; u32 ray_pointer;
};

struct FunctionStorageHost {
    address context;
    Host ir;
    cfn<Node,address,usize> ensures memory(read) local_type;
    cfn<FunctionLocal,address> next_local;
};

enum FlagDecoration:u32 { NoContraction=42; NonUniform=5300; };

struct ScalarWords { u64 body; u64 decorations; };

struct ScalarStreams { address body; address decorations; };

struct ControlWords { u64 words; u32 label; u32 reaches_next; };

struct SharedAddress {
    u32 index_type;
    u32 pointer_type;
    u32 variable;
    u32 node;
    u32 scale;
    u32 count;
    u32 next;
};

struct SharedAddressWords { u64 words; u32 next; };

struct PrivateAddress {
    u32 index_type;
    u32 pointer_type;
    u32 variable;
    u32 index;
    u32 offset;
    u32 width;
    u32 count;
    u32 next;
};

struct PrivateAddressWords { u64 words; u32 next; };

struct Words { address data; u64 count; };

struct ScalarDefinition { u32 opcode; u32 width; u32 signed; };

struct ResourceCursor {
    address definitions;
    address decorations;
    u64 words;
    u64 annotations;
    u32 next;
};

const u32 EMIT_HEAP_EXCEPTIONS = 4;

struct ConstantSlot { u64 bits; BuiltinScalar scalar; u32 id; };

struct LoopLabels { u32 header; u32 check; u32 run; u32 next; u32 end; };

address spirv_word_at(address words, u64 index) on cpu;

address resource_accelerations(ShaderResourceTable resources) on cpu;

address resource_textures(ShaderResourceTable resources) on cpu;

void put(address output, u64 at, u32 word) on cpu;

u32 instruction(u32 opcode, u32 words) on cpu;

ScalarDefinition scalar_definition(BuiltinScalar scalar) on cpu;

u64 words_one(address words, u64 at, u32 opcode, u32 id) on cpu;

u64 words_two(address words, u64 at, u32 opcode, u32 id, u32 first) on cpu;

u64 words_three(address words, u64 at, u32 opcode, u32 id, u32 first, u32 second) on cpu;

void variable_declaration(StorageClass storage, u32 pointer, u32 id, address words) on cpu;

u32 definition_id(inout ResourceCursor out) on cpu;

u32 define_type(inout ResourceCursor out, TypeShape shape, u32 first, u32 second) on cpu;

u32 define_pointer(inout ResourceCursor out, StorageClass storage, u32 pointee) on cpu;

extern "C" u32 shader_constant(address streams,BuiltinScalar scalar,u64 bits) on cpu;

u32 define_word(inout ResourceCursor out, inout ShaderConstantPool constants, u32 word_type, u32 bits) on cpu;

extern "C" u32 shader_scalars(u32 float64,u32 integer8,u32 integer16,inout ShaderStreams streams) on cpu;

u32 define_annotated(inout ResourceCursor out, VariableAnnotation annotation, u32 pointer, u32 operand) on cpu;

// Borrow the original texture list. Initialize every interface slot
// and write declarations into the emitter's definition and decoration buffers.
extern "C" bool shader_resources(ShaderResourceInput input, ShaderResourceHost host, inout ShaderStreams streams) on cpu
    requires nonzero(host.texture);

View function_component(Span components, usize index, Host ir) on cpu requires nonzero(ir.inspect);

address private_array_at(address arrays, usize index) on cpu;

// The shader owns the local slots and sorted private array descriptors through emission.
extern "C" void function_storage(FunctionStorageInput input, FunctionStorageHost host,
    inout ShaderStreams streams) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.local_type)
    requires nonzero(host.next_local);

u64 flag_decoration(address decorations, u64 at, FlagDecoration decoration, u32 id) on cpu;

u64 words_four(address words, u64 at, u32 opcode, u32 id, u32 first, u32 second, u32 third) on cpu;

BuiltinScalar unsigned_scalar(u32 width) on cpu;

u64 words_five(address body, u64 at, u32 opcode, u32 a, u32 b, u32 c, u32 d, u32 e) on cpu;

u64 select_words(address body, u64 at, u32 result_type, u32 result,
                            u32 condition, u32 yes, u32 no) on cpu;

u32 read_word(address words, u32 part) on cpu;

u32 scalar_id(address ids, BuiltinScalar scalar) on cpu;

u32 shader_scalar_id(address streams, BuiltinScalar scalar) on cpu;

u64 open_conditional(address body, u64 at, u32 merge, u32 condition, u32 yes, u32 no) on cpu;

// The emitter supplies allocated labels and the actual exit status of each
// child block. A zero result label means the fragment opened no new block.
// The return edge slice contains label/returned u32 pairs.
extern "C" ControlWords begin_shader_body(u32 result_type, u32 function, u32 signature, u32 entry, address body) on cpu;

extern "C" ControlWords end_shader_body(address body) on cpu;

extern "C" ControlWords open_selection(u32 merge, u32 condition, u32 yes, u32 no, address body) on cpu;

ControlWords open_index_selection(u32 bool_type, u32 test, u32 index, u32 bound,
    bool less, u32 run, u32 end, address body) on cpu;

ControlWords open_tile_padding(u32 uint_type, u32 bool_type, u32 lane, u32 width,
    u32 capacity, u32 index, u32 test, u32 run, u32 end, address body) on cpu;

u64 branch_if_reached(address body, u64 at, u32 target, u32 reaches) on cpu;

extern "C" ControlWords next_control_block(u32 target, u32 label, u32 reaches, address body) on cpu;

ControlWords close_selection(u32 merge, u32 yes_reaches, u32 no_reaches, address body) on cpu;

void reserve_emit_storage(inout EmitStorage storage, usize needed, usize stride) on cpu;

void release_emit_storage(EmitStorage storage) on cpu;

address shader_stream_tail(inout ShaderWordStream stream,usize count) on cpu;

extern "C" void release_shader_streams(inout ShaderStreams streams) on cpu;

extern "C" address shader_body_tail(address streams,usize count) on cpu;

extern "C" void finish_shader_body(address streams,u64 count) on cpu;

ScalarStreams reserve_scalar_words(address streams,usize body,usize decorations) on cpu;

void finish_scalar_words(address streams,ScalarWords words) on cpu;

u32 shader_next_id(address streams) on cpu;

extern "C" u32 shader_ids(address streams,u32 count) on cpu;

u32 shader_label(address streams) on cpu;

extern "C" void finish_control_words(address streams,ControlWords words) on cpu;

extern "C" u32 declare_shader_type(address streams,TypeShape shape,u32 first,u32 second) on cpu;

extern "C" u32 shader_physical_pointer(address streams,BuiltinScalar scalar) on cpu;

extern "C" u64 shader_module_capacity(Envelope input,read ShaderStreams streams) on cpu;

extern "C" u64 assemble_shader(Envelope input,read ShaderEntryIds builtins,read ShaderStreams streams,address output) on cpu;

address shader_constant_by_id(read ShaderConstantPool pool, u32 id) on cpu;

ControlWords open_loop(LoopLabels labels, address body) on cpu;

ControlWords test_loop(LoopLabels labels, u32 test, address body) on cpu;

u32 block_register(address registers, usize reg) on cpu;

void reject_shader(address streams, ShaderFailure rejection) on cpu;

u32 block_span_register(address registers, Span values, usize index) on cpu;

u64 phi_two(address body, u64 at, u32 type, u32 result,
            u32 first_value, u32 first_block, u32 second_value, u32 second_block) on cpu;

extern "C" u64 workgroup_barrier(address body, u64 at, u32 scope, u32 semantics) on cpu;

SharedAddressWords write_shared_addresses(SharedAddress input, address offsets, address pointers, address body) on cpu;

SharedAddressWords shared_addresses(SharedAddress input, address offsets, address body) on cpu;

PrivateAddressWords private_address(PrivateAddress input, address parts, address pointers, address body) on cpu;

void release_emit_memory(address data) on cpu;
