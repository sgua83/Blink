module bootstrap.x64_encoding;
import bootstrap.scalar_values;
import codec.ir_dataflow;

struct Encoding {
    u32 displacement;
    u8 reg;
    u8 base;
    u8 index;
    u8 shift;
    u8 form;
    u8 prefix;
    u16 wide;
};

struct FrameEncoding {
    u64 length;
    u64 probe_field;
};

// The original emitter owns code and observations. The B entry owns the exit
// head and lends it to emitted bodies. Nested targets live for their scope.
struct NativeOperationRange { u64 start; u64 end; u32 nested; };

struct SymbolEncoding {
    u64 length;
    u64 field;
};

struct MoveLocation {
    u64 value;
    u8 kind;
    u8 base;
    u8 index;
    u8 shift;
};

struct MoveEncoding {
    u64 length;
    u64 literal_field;
};

enum ColorPlaceKind:u32 { Unseen=0; Immediate=1; Gpr=2; Xmm=3; Stack=4; Varying=5; };

struct ColorPlace { u64 value; ColorPlaceKind kind; u8 width; u8 floating; };

struct ColorPositions { Span rows; usize registers; };

struct ScalarValueHost {
    Host ir;
    ColorPositions positions;
    address registers;
};

// The caller owns the output and consumes the returned native memory operand.
// B retains no address after return; the emitter owns the code and memory operand.
struct AddressEncoding { u64 length; u32 offset; u8 base; u8 index; u8 shift; };

struct RangeEnd {
    u64 back_edge;
    u64 end;
};

enum ReductionOperator:u32 { Sum=0; Min=1; Max=2; BitAnd=3; BitOr=4; BitXor=5; };

struct NativeCodeBuffer { address image; u64 end; };

// R10 holds the lane base. Absent plane offsets are u32::MAX. The caller owns 48 bytes.
struct TileSlots {
    Span tiles;
    Span placed;
};

// Flat ABI observation record shared directly between x64 emitters and abi_observation.
struct AbiRecord {
    u64 start;
    u64 end;
    array<u64,9> values;
    u32 kind;
    u32 part;
    u32 collective;
};

struct TileBodyHost {
    Span reads;
    Span private_slots;
    u32 stack_end;
    cfn<void,address,address> observe;
};

struct IndexedAddressHost {
    ScalarValueHost values;
    TileSlots tiles;
    u32 buffer_bytes;
    u32 stride_field;
    u32 workgroup;
};

struct ScalarBodyHost {
    address code;
    cfn<void,address,address,NativeOperationRange> publish;
    IndexedAddressHost addresses;
    address literals;
    TileBodyHost tile;
    u32 abi_scalar_offset;
    u32 abi_field_offset;
    Span textures;
    usize buffer_count;
};

struct BinaryEncoding {
    u64 length;
    u64 left_literal;
    u64 right_literal;
};

const u8 NO_INDEX = u8(255);

struct AbiType {
    u32 size;
    u32 alignment;
    bool value;
    Span name;
    Span components;
};

enum ResultLocation:u32 { None=0; Integer=1; Float=2; Indirect=3; };

const u32 INDIRECT_CALL_TARGET = 2;

struct CallStack { u64 homes; u64 target; u64 bytes; };

const u8 MOVE_GPR = u8(0);

const u8 MOVE_XMM = u8(1);

const u8 MOVE_MEMORY = u8(2);

const u8 MOVE_IMMEDIATE = u8(3);

struct ScalarRangePrefix {
    u64 end;
    u64 exit_field;
    u64 skip_field;
};

u64 code_position(address code) on cpu;
NativeCodeBuffer code_reserve(address code, u64 extra) on cpu;
void code_commit(address code, u64 end) on cpu;
void code_push_external(address code, u64 offset, Span library, Span symbol) on cpu;
void code_push_defined(address code, u64 offset, Span name) on cpu;
void code_push_print(address code, u64 offset, u8 scalar) on cpu;
void code_push_direct_call(address code, u64 offset) on cpu;
void code_push_indirect_call(address code) on cpu;

u8 x64_register_scalar(address registers, usize register) on cpu;

ScalarEncoding register_encoding(address registers, usize register) on cpu;

// The caller owns the opcode and provides opcode_length + 8 output bytes.
// The result is the number of initialized bytes.
extern "C" u64 encode(Encoding input, address opcode, u64 opcode_length, address output) on cpu;

void write_word(u64 at, u32 word) on cpu;

// The field address refers to the four-byte displacement at offset in the image.
extern "C" void patch_relative(address field, u64 offset, u64 target) on cpu;

// The caller supplies a nonempty frame and seven destination bytes.
extern "C" u64 release_frame(u32 frame, address output) on cpu;

// The caller owns two output bytes. restore selects POP instead of PUSH.
extern "C" u64 stack_register(u8 register, bool restore, address output) on cpu;

// The destination has room for 17 bytes. The caller supplies a nonempty frame.
// probe_field is relative to the output, and zero when no call is emitted.
extern "C" FrameEncoding allocate_frame(u32 frame, address output) on cpu;

u64 register_instruction(u64 at, u16 opcode, u8 prefix, bool wide, u8 reg, u8 operand) on cpu;

void put_byte(u64 at, u8 value) on cpu;

u64 condition_field(u64 at, u8 condition) on cpu;

u64 jump_field(u64 at) on cpu;

// Known-target jump: output has five bytes and offset is its function-relative start.
extern "C" u64 jump_to(u64 offset, u64 target, address output) on cpu;

// The literal and helper writers share the original array of rel32 references.
extern "C" void patch_branches(address image, u64 target, address fields, u64 count) on cpu;

// condition is zero for JMP; test_bits is zero for flags, or 32/64 for EAX/RAX.
// The caller owns nine output bytes. The returned length includes the rel32.
void patch_control_branches(address image, u64 target, u64 pending) on cpu;

AbiType abi_type(Node source, Host ir) on cpu requires nonzero(ir.inspect);

u32 abi_float_width(Span name) on cpu;

u32 abi_padded(u32 size, u32 alignment) on cpu;

bool abi_indirect(u32 size, u32 alignment) on cpu;

bool abi_has_slot(AbiType value) on cpu;

u64 abi_slot_home(u64 first_slot, u64 position) on cpu;

ResultLocation abi_result_location(AbiType result, bool fallible) on cpu;

u64 copy_start(u64 end) on cpu;

CallStack call_stack(Span arguments, AbiType result, u64 first_slot, bool indirect_target,
    bool count_payloads, Host ir) on cpu requires nonzero(ir.inspect);

u64 outgoing_bytes(View call, Host ir) on cpu requires nonzero(ir.inspect);

Node call_argument(Span arguments, u64 index) on cpu;

MoveLocation abi_call_home(u64 offset) on cpu;

extern "C" u64 encode_branch(u8 condition, u32 test_bits, address output) on cpu;

MoveLocation move_gpr(u8 register) on cpu;

u64 encode_operand_instruction(u64 at, u16 opcode, u8 prefix, bool wide, u8 reg, MoveLocation operand) on cpu;

u64 move_immediate(u64 at, u8 register, u64 value, bool wide) on cpu;

u64 load_extended(u64 at, u8 dst, MoveLocation src, u32 size, bool signed) on cpu;

u64 load_bits(u64 at, u8 dst, MoveLocation src, bool wide) on cpu;

u64 load_float(u64 at, u8 dst, MoveLocation src, bool wide) on cpu;

u64 store_bits(u64 at, MoveLocation dst, u8 src, u32 size) on cpu;

u64 store_float(u64 at, MoveLocation dst, u8 src, bool wide) on cpu;

// The caller owns twelve bytes. Field locates the zeroed ABS64 address in
// the emitted sequence, with or without a following call through RAX.
extern "C" SymbolEncoding symbol_target(bool invoke, address output) on cpu;

// RIP-relative indirect call or tail jump through an import address slot.
// The caller owns six bytes. Field locates the zeroed REL32 displacement.
extern "C" SymbolEncoding import_transfer(bool tail, address output) on cpu;

MoveLocation resource_stack(u64 offset) on cpu;

// Call through an existing outgoing stack slot. The caller owns seven bytes.
extern "C" u64 call_slot(u32 offset, address output) on cpu;

// Positions zero through three are RCX, RDX, R8, and R9.
u8 argument_gpr(u8 slot) on cpu;

// slot is 0..3, float_size is 4 or 8 for scalar floats and zero for the GPR bank.
// to_home stores at the callee's entry, above the return address. Otherwise load from
// the caller's outgoing slot. The caller owns nine output bytes.
extern "C" u64 argument_register(u8 slot, u32 float_size, bool to_home, address output) on cpu;

u64 store_immediate(u64 at, MoveLocation dst, u64 value, u32 size) on cpu;

u64 copy_bits(u64 at, MoveLocation dst, MoveLocation src, u32 size) on cpu;

// The caller owns 24 output bytes. A nonzero literal_field is the offset
// of a disp32 to the caller's original f32 literal, including its exact bits.
extern "C" MoveEncoding copy_scalar_move(MoveLocation dst, MoveLocation src, u32 size, bool signed, address output) on cpu;

SymbolEncoding print_call(MoveLocation dst, MoveLocation src, ScalarEncoding value,
    ScalarEncoding result, address output) on cpu;

extern "C" u64 read_scalar_move(MoveLocation dst, MoveLocation memory, u32 size, bool signed, bool boolean, address output) on cpu;

extern "C" u64 write_scalar_move(MoveLocation memory, MoveLocation src, u32 size, address output) on cpu;

u64 integer_immediate(u64 at, u8 extension, u8 left, u64 bits, bool wide) on cpu;

bool same_move_location(MoveLocation left, MoveLocation right) on cpu;

MoveLocation packet_register(u8 reg) on cpu;

ColorPlace color_place_at(ColorPositions positions, usize slot) on cpu;

MoveLocation scalar_position(ColorPositions positions, usize slot) on cpu;

MoveLocation scalar_local_position(ColorPositions positions, usize slot) on cpu;

u64 address_scale_at(u64 at, u8 index, u32 stride) on cpu;

extern "C" AddressEncoding scaled_memory(u8 base, u8 index, u32 stride, u32 offset, address output) on cpu;

// value_memory needs 32 output bytes.
// scaled_memory and offset_address need 16 output bytes.
extern "C" AddressEncoding value_memory(u8 base, MoveLocation index, u32 stride, u32 offset, address output) on cpu;

// Place the effective address in RAX. An indexed address consumes RAX as its
// index. The caller owns eight output bytes.
extern "C" u64 effective_address(u8 target, MoveLocation memory, address output) on cpu;

u64 offset_address(u32 stride, address output) on cpu;

u64 load_index_at(u64 at, MoveLocation index, ScalarEncoding scalar) on cpu;

u64 indexed_address(MoveLocation index, ScalarEncoding scalar, u32 stride,
    u32 word, address output) on cpu;

AddressEncoding indexed_memory(MoveLocation index, ScalarEncoding scalar, u32 stride,
    u32 word, address output) on cpu;

// The caller supplies the actual descriptor field offsets in the table held by R12.
u64 buffer_field_at(u64 at, u32 offset, u16 opcode, u8 reg) on cpu;

u64 buffer_index_at(u64 at, u32 stride_offset, u8 index, u8 base) on cpu;

u64 dataset_index(u32 data, u32 stride, MoveLocation index, ScalarEncoding scalar,
    bool materialize, address output) on cpu;

MoveLocation buffer_element_operand(u32 offset) on cpu;

u64 buffer_selection_at(u64 at, u32 data_offset, u32 stride_offset, u32 word) on cpu;

// Scale an index by the stored u64 stride. Base 255 leaves the scaled index
// available as an operand; otherwise add it to the given pointer register.
// The caller owns twelve bytes for the range ABI register moves.
extern "C" u64 range_arguments(address output) on cpu;

u64 range_exit_field(u64 at, bool packet) on cpu;

// The caller owns sixteen bytes. The final four bytes are the exit rel32.
extern "C" u64 range_bounds(bool packet, address output) on cpu;

u64 range_step_at(u64 at, u8 reg, u8 count) on cpu;

ScalarRangePrefix scalar_range_prefix(address image, u64 begin, u32 selected,
    u32 data_offset, u32 stride_offset, u32 word) on cpu;

// The caller reserves eight bytes after at. A zero skip_field means there
// is no predicate branch. A zero step means the body advanced the index.
extern "C" RangeEnd finish_range(address image, u64 at, u64 begin, u64 exit_field,
    u64 skip_field, u8 step) on cpu;

u64 load_split_words(u64 at, MoveLocation low, MoveLocation high) on cpu;

u64 shift_high_word(u64 at, u8 source) on cpu;

u64 store_split_words(u64 at, MoveLocation low, MoveLocation high, u8 source) on cpu;

u8 reduction_opcode(ReductionOperator operation, bool floating) on cpu;

u64 collective_accumulate(u64 at, ReductionOperator operation, ScalarEncoding scalar, u8 register, MoveLocation operand) on cpu;

// The caller owns sixteen bytes for computing and writing a frame address.
extern "C" u64 abi_stack_pointer(u32 offset, u32 slot, address output) on cpu;

usize indexed_pair_word(Span pair, u64 index) on cpu;
