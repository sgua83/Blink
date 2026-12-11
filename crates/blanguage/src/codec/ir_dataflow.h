module codec.ir_dataflow;

// Typed loans to the original instruction and its actual fields.
const u32 N_CALL=1;const u32 N_TARGET=2;
const u32 N_DATASET_BORROW=4;const u32 N_REFERENCE=5;const u32 N_STORAGE=6;
const u32 N_INDEXED=7;const u32 N_STRIDE=8;const u32 N_TEXTURE=9;const u32 N_ATOMIC_OP=10;
const u32 N_DIVISION=13;
const u32 N_DIVISOR=14;const u32 N_WORDS3=15;
const u32 N_STAGE=17;

const u32 N_VALUE_CODE=22;const u32 N_SCALAR=24;
const u32 N_INSTRUCTION=0;const u32 N_ARGUMENT=3;const u32 N_COMPARISON=32;
const u32 ARGUMENT_REFERENCE=1;const u32 STORAGE_INDEXED=1;
const u32 N_COMPONENT=16;const u32 N_UNIFORM=21;const u32 N_TILE=25;
const u32 N_TEXTURE_BINDING=43;
const u32 N_MEMORY_ALIAS=11;const u32 N_MEMORY_EFFECT=12;
const u32 INDEXED_DATA=0;const u32 INDEXED_POINTER=2;const u32 INDEXED_TILE=3;const u32 ALIAS_LOCAL=0;
const u8 COMPARE_NOT_EQUAL=u8(1);
const u32 COMPARE_LESS=2;const u32 COMPARE_GREATER=3;const u32 COMPARE_GREATER_EQUAL=5;
const u32 OP_TEXTURE_BINDING_ADDRESS=0;const u32 OP_TEXTURE_SAMPLE=1;const u32 OP_TEXTURE_SIZE=2;
const u32 OP_TEXTURE_LEVELS=3;const u32 OP_TEXTURE_ADDRESS=4;const u32 OP_TEXTURE_FORMAT=5;
const u32 OP_TEXTURE_READ=6;const u32 OP_TEXTURE_FETCH=7;const u32 OP_LOAD_INDEXED=8;
const u32 OP_STORE_INDEXED=9;const u32 OP_ATOMIC=10;const u32 OP_APPEND=11;
const u32 OP_TILE_BARRIER=12;const u32 OP_TILE_PUBLISH=13;const u32 OP_TILE_COLLECTIVE=14;
const u32 OP_TILE_LENGTH=15;const u32 OP_TILE_LANE=16;const u32 OP_TILE_LOAD=17;
const u32 OP_SUBGROUP=18;const u32 OP_PRINT=19;const u32 OP_INVOKE=20;const u32 OP_VIEW_LOAD=21;
const u32 OP_RAY_QUERY=22;const u32 OP_CONSTANT=23;const u32 OP_FUNCTION_ADDRESS=24;
const u32 OP_POSITION_ADDRESS=25;const u32 OP_BUFFER_STRIDE=26;const u32 OP_INDEX_VALUE=27;
const u32 OP_UNIFORM=28;const u32 OP_LOAD_LOCAL=29;const u32 OP_STORE_LOCAL=30;
const u32 OP_LOAD_LOCAL_INDEXED=31;const u32 OP_STORE_LOCAL_INDEXED=32;
const u32 OP_LOAD=33;const u32 OP_STORE=34;const u32 OP_UNARY=35;const u32 OP_BINARY=36;
const u32 OP_INTEGER_DIVIDE=37;const u32 OP_CAST=38;const u32 OP_MATH=39;const u32 OP_SELECT_VALUE=40;
const u32 OP_BRANCH=41;const u32 OP_LOOP_VALUE=42;const u32 OP_BREAK_VALUE=43;
const u32 OP_CONTINUE_VALUE=44;const u32 OP_SCOPE=45;const u32 OP_EXIT_VALUE=46;
const u32 OP_RAISE=47;const u32 OP_CLEANUP=48;const u32 OP_TEXTURE_STORE=49;


struct Node { address data; u32 kind; };
struct Span { address data; usize count; usize stride; };
// For LoadLocalIndexed and StoreLocalIndexed, first borrows the original u32 byte offset.
// a/b/c/d retain the register and local-range fields of their respective instruction.
// ViewLoad.c is the original byte offset. Indexed pointer.b and constant stride.a are byte strides.
// Atomic.a/b/c are byte offset, width in bytes, and signedness.
// RayQuery.right borrows the single optional cull register, or its data is null.
// Reference argument.first borrows the type; second borrows its scalar components.
// Reference.a is the byte offset, first is the optional offset register, and left is the actual storage.
// Append.first and second borrow the registers and u32 field offsets of the same records; d is the counter byte offset.
struct View {
 u32 tag; usize a; usize b; usize c; usize d;
 Span first; Span second; Node left; Node right;
};
enum AtomicOperation:u32 {
    Load=0; Store=1; Add=2; Sub=3; Exchange=4; CompareExchange=5;
    Min=6; Max=7; And=8; Or=9; Xor=10;
};

struct InstructionStorage { address first_code; address second_code; };
extern "C" InstructionStorage instruction_storage(address instruction) on cpu;
extern "C" Span native_list_span(address list,usize stride) on cpu;
void write_division_result(address instruction,u32 retained,usize quotient,usize remainder) on cpu;
address collective_payload(address instruction) on cpu;
address loop_test_slot(address instruction) on cpu;
extern "C" u32 atomic_effect(address operation) on cpu;
extern "C" u32 atomic_order_from_name(address bytes,usize length) on cpu;

struct Host { cfn<View,Node> ensures memory(read) inspect; };
const u32 N_TILE_AT=44;const u32 N_SCALAR_AT=45;
const u32 N_LENGTH_BUFFER=46;const u32 N_LENGTH_RELATION=47;
struct SpanIndex { Span values; usize index; };

usize word_at(Span span,usize index) on cpu;
Node node_at(Span span,usize index,u32 kind) on cpu;
u32 register_scalar(Span registers, usize index, Host host) on cpu requires nonzero(host.inspect);

extern "C" u32 texture_binding_elements(Node texture, Host host) on cpu requires nonzero(host.inspect);
extern "C" usize texture_slot_count(Span textures, usize prefix, Host host) on cpu requires nonzero(host.inspect);
extern "C" u32 texture_indexing(Span textures, Host host) on cpu requires nonzero(host.inspect);

extern "C" u32 visit_span(Span values, address context, cfn<u32,address,usize> visit) on cpu
 requires nonzero(visit);
extern "C" u32 visit_reference(Node source, Host host, address context, cfn<u32,address,usize> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit);
extern "C" u32 visit_instruction(View value, Host host, address context, cfn<u32,address,usize> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit);
extern "C" u32 operands(Node source, Host host, address context, cfn<u32,address,usize> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit);

struct MutableCallFields { Span first; Span second; u32 call; u32 cleanup; };
extern "C" void visit_mutable_calls(Span code, cfn<MutableCallFields,address> fields, address context,
    cfn<void,address,address,u32> visit) on cpu requires nonzero(fields) requires nonzero(visit);

// The native instruction tag and scalar-only fields are written in the final InstKind.
// The Rust container owner transfers its opaque code blocks into the selected fields.
const u8 NATIVE_U32=u8(1);
const u8 NATIVE_BOOL=u8(3);
const u8 NATIVE_U64=u8(4);
const u32 NATIVE_ADD=4;
const u32 NATIVE_SUBTRACT=5;
const u32 NATIVE_MULTIPLY=6;
const u8 NATIVE_BITCAST=u8(5);
const u32 NATIVE_COMPARE=7;
const u32 NATIVE_AND=8;
const u32 NATIVE_OR=9;
const u32 NATIVE_SHIFT_LEFT=11;
const u32 NATIVE_SHIFT_RIGHT_LOGICAL=12;

struct NativeEmitter {
    address context;
    address output;
    cfn<usize,address,u8> reg;
    cfn<void,address,address> emit;
};
usize emit_constant(NativeEmitter code,u8 scalar,u64 bits) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit);
usize emit_comparison(NativeEmitter code,u8 comparison,usize left,usize right) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit);
usize emit_select_word(NativeEmitter code,usize condition,usize yes,usize no) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit);
void write_raise(address output,usize error) on cpu;
void write_exit(address output) on cpu;
void write_scope(address output,address body) on cpu;
void write_local(address output,u32 operation,usize first,usize second) on cpu;
void write_constant(address output,usize dst,u8 scalar,u64 bits) on cpu;
void write_cast(address output,usize dst,usize source) on cpu;
void write_local_indexed_store(address output,usize base,usize length,usize index,u32 word,usize value) on cpu;
void write_binary(address output,usize dst,u32 operation,u8 comparison,usize left,usize right) on cpu;
void write_unary(address output,usize dst,u8 operation,usize source) on cpu;
void write_select(address output,usize dst,usize condition,usize yes,usize no) on cpu;
void write_register(address output,u32 tag,usize reg) on cpu;
void write_uniform(address output,usize dst,u32 slot) on cpu;
void write_bound_load(address output,usize dst,usize binding,usize index,u32 word) on cpu;
void write_bound_store(address output,usize binding,usize index,u32 word,usize value) on cpu;
void write_branch(address output,usize test,address yes,address no) on cpu;
void write_loop(address output,usize test,address condition,address body) on cpu;

struct NativeOptionalReg { usize value; u32 present; };
struct NativeList { address data; usize count; usize capacity; };
struct NativeWordReg { u32 word; usize reg; };
struct NativePublication { usize tile; NativeList values; };
struct NativeTileCollective { u8 op; usize tile; NativeList results; };

struct NativeAppendCount { usize binding; u32 word; };
extern "C" usize emit_append_ir(NativeEmitter emitter,usize target,NativeAppendCount count,NativeList fields) on cpu
 requires nonzero(emitter.reg) requires nonzero(emitter.emit);
extern "C" void emit_clear_prefix_ir(address context,address output,cfn<void,address,address> emit,usize binding,u32 word,u64 bits) on cpu
 requires nonzero(emit);

void write_call(address output, usize payload_offset, address context, cfn<void,address,address> take) on cpu
    requires nonzero(take);
extern "C" usize native_function_address(NativeEmitter code, address target, cfn<void,address,address> take) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(take);
struct CallInputSpan { usize first; usize count; };
extern "C" u32 binary_op_from_source(address bytes, usize length, u8 floating, u8 signed_int, address output) on cpu;
extern "C" u32 tile_op_operator(u8 op) on cpu;
extern "C" u32 tile_op_exclusive(u8 op) on cpu;
struct DataflowLayout {
    usize variant_size;
    usize field_size;
    usize field_ty_offset;
    usize component_size;
    usize component_scalar;
    usize component_byte;
    usize sort_word;
    usize sort_scalar;
    usize sort_order;
    usize pair_first;
    usize pair_second;
    usize tile_ty_offset;
    usize op_payload;
    usize reduce_ty_offset;
    usize reduce_op_offset;
    usize seg_reduce_head;
    usize custom_seg_head;
    usize custom_seg_count;
    usize rt_seg_head;
    usize rt_seg_count;
    usize inst_stride;
    usize inst_float_preserve;
    usize call_arg_stride;
    usize call_failure_offset;
    usize arg_ref_ty_offset;
    usize ty_size;
    usize custom_scan_head;
    usize scan_ty_offset;
    usize scan_op_offset;
    usize scan_head_offset;
    usize sort_key_size;
    usize custom_reduce_ty;
    usize custom_reduce_project;
    usize custom_reduce_identity;
    usize custom_reduce_combine;
    usize value_code_size;
    usize uniform_ty;
    usize uniform_ranges;
    usize uniform_range_size;
    usize stage_prefix_present;
    usize stage_selection_present;
    usize stage_operation;
    usize stage_locals;
    usize buffer_count;
};
extern "C" View inspect_c_node(Node node) on cpu;
extern "C" View inspect_c_layout_node(Node node, address layout_ptr) on cpu;
extern "C" View inspect_c_storage_node(Node node) on cpu;
extern "C" CallInputSpan call_input_span(inout usize offset, usize components, u32 reference) on cpu;
