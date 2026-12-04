module bootstrap.x64_instruction;
import bootstrap.scalar_fold;
import codec.type_layout;
import bootstrap.ir_dataflow;
import bootstrap.cpu_range;
import codec.ir_dataflow;
import bootstrap.stage_fusion;
import bootstrap.frame_layout;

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

// The caller owns the opcode and provides opcode_length + 8 output bytes.
// The result is the number of initialized bytes.
extern "C" u64 encode(Encoding input, address opcode, u64 opcode_length, address output) on cpu;

struct FrameEncoding {
    u64 length;
    u64 probe_field;
};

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
extern "C" void release_literal_uses(read LiteralUses uses) on cpu;

enum TailRegionKind:u32 { StackProbe=0; Alignment=1; Literal=2; };
struct TailRegion { u64 end; TailRegionKind kind; };
struct CodeTail { u64 end; u64 region_count; u64 unwind_bytes; u64 function_end; u32 stack_bytes; };
struct TailStorage { address image; address regions; address unwind; };
struct TailReferenceHost {
    cfn<address,address,u64> reserve;
    cfn<void,address,u64,u64> publish;
};
struct TailHost {
    cfn<TailStorage,address,u64,u64,u64,u64> reserve;
    TailReferenceHost references;
};

// The destination has room for 17 bytes. The caller supplies a nonempty frame.
// probe_field is relative to the output, and zero when no call is emitted.
extern "C" FrameEncoding allocate_frame(u32 frame, address output) on cpu;
// The caller supplies a nonempty frame and seven destination bytes.
extern "C" u64 release_frame(u32 frame, address output) on cpu;
// The caller owns two output bytes. restore selects POP instead of PUSH.
extern "C" u64 stack_register(u8 register, bool restore, address output) on cpu;

// slot is 0..3, float_size is 4 or 8 for scalar floats and zero for the GPR bank.
// to_home stores at the callee's entry, above the return address. Otherwise load from
// the caller's outgoing slot. The caller owns nine output bytes.
extern "C" u64 argument_register(u8 slot, u32 float_size, bool to_home, address output) on cpu;


// The caller owns sixteen bytes for computing and writing a frame address.
extern "C" u64 abi_stack_pointer(u32 offset, u32 slot, address output) on cpu;

// The original owner lends the current image, tail records and unwind storage.
extern "C" CodeTail finish_tail(u64 end,u32 stack_bytes,u64 probe,read LiteralUses literals,Span operations,u8 prolog,
    address context,TailHost host) on cpu requires nonzero(host.reserve)
    requires nonzero(host.references.reserve) requires nonzero(host.references.publish);
// The field address refers to the four-byte displacement at offset in the image.
extern "C" void patch_relative(address field, u64 offset, u64 target) on cpu;
// Known-target jump: output has five bytes and offset is its function-relative start.
extern "C" u64 jump_to(u64 offset, u64 target, address output) on cpu;
// The literal and helper writers share the original array of rel32 references.
extern "C" void patch_branches(address image, u64 target, address fields, u64 count) on cpu;

// condition is zero for JMP; test_bits is zero for flags, or 32/64 for EAX/RAX.
// The caller owns nine output bytes. The returned length includes the rel32.
void patch_control_branches(address image, u64 target, u64 pending) on cpu;
// The original emitter owns code and observations. The B entry owns the exit
// head and lends it to emitted bodies. Nested targets live for their scope.
struct NativeReferenceHost {
    cfn<void,address,u64,Span,Span> external;
    cfn<void,address,u64,Span> defined;
    cfn<void,address,u64,u8> print;
    cfn<void,address,u64> direct_call;
    cfn<void,address> indirect_call;
};
struct NativeOperationRange { u64 start; u64 end; u32 nested; };
enum ScalarBodyStatus:u32 { Done=0; Unlowered=1; Subgroup=2; RayQuery=3; };
extern "C" u64 encode_branch(u8 condition, u32 test_bits, address output) on cpu;

struct SymbolEncoding {
    u64 length;
    u64 field;
};

// The caller owns twelve bytes. Field locates the zeroed ABS64 address in
// the emitted sequence, with or without a following call through RAX.
extern "C" SymbolEncoding symbol_target(bool invoke, address output) on cpu;
// RIP-relative indirect call or tail jump through an import address slot.
// The caller owns six bytes. Field locates the zeroed REL32 displacement.
extern "C" SymbolEncoding import_transfer(bool tail, address output) on cpu;

struct ApplicationEntry {
    u32 length;
    u32 frame;
    u32 prolog;
    u32 main_field;
    u32 exit_field;
};

// The caller owns seventeen output bytes. Offsets are relative to the entry.
extern "C" ApplicationEntry application_entry(address output) on cpu;

struct ModuleFactoryCode {
    u64 length;
    u64 image_field;
    u64 ranges_field;
};

// The x64 C aggregate return uses the caller's output in RCX. The emitter
// writes at most 64 bytes and reports the two section-address relocations.
extern "C" ModuleFactoryCode module_factory_code(u64 bytes, u64 codes, address output) on cpu;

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

// Each caller owns 32 bytes. All fields locate x64 REL32 relocations.
extern "C" FrameCreateCode frame_create_code(address output) on cpu;
extern "C" ResourceTailCode resource_allocate_code(u32 index, address output) on cpu;
extern "C" ResourceTailCode task_start_code(address output) on cpu;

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

extern "C" ProgramCallImage emit_program_call(ProgramCallInput input, ProgramCallHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.reserve);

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

extern "C" CompletionImage emit_completion(address fields, u32 count, CompletionHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.limit) requires nonzero(host.interval)
    requires nonzero(host.reserve) requires nonzero(host.relocate);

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
};
struct LibraryCreateCode {
    LibraryEntryCode entry;
    u64 cpu;
    u64 gpu;
    u64 factories;
    u64 count;
};

// The create entry owns a 72-byte Win64 call frame and needs 128 output bytes.
extern "C" LibraryCreateCode library_create_code(u32 has_cpu, u32 has_gpu, u32 has_factories, address output) on cpu;
extern "C" LibraryRunLayout library_run_layout(u32 datasets, u32 dataset_addresses, u32 uniforms) on cpu;
// The caller provides one address flag per dataset and layout.capacity output bytes.
extern "C" LibraryEntryCode library_run_code(LibraryRunLayout layout, address dataset_addresses,
    u32 datasets, u32 uniforms, address output) on cpu;
extern "C" SymbolEncoding library_destroy_code(address output) on cpu;

// Call through an existing outgoing stack slot. The caller owns seven bytes.
extern "C" u64 call_slot(u32 offset, address output) on cpu;

struct DivisionPlan {
    u32 magic;
    u8 shift;
    u8 mode;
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

// The caller owns 24 output bytes. A nonzero literal_field is the offset
// of a disp32 to the caller's original f32 literal, including its exact bits.
extern "C" MoveEncoding copy_scalar_move(MoveLocation dst, MoveLocation src, u32 size, bool signed, address output) on cpu;
extern "C" u64 read_scalar_move(MoveLocation dst, MoveLocation memory, u32 size, bool signed, bool boolean, address output) on cpu;
extern "C" u64 write_scalar_move(MoveLocation memory, MoveLocation src, u32 size, address output) on cpu;

// These identities follow the original IR UnaryOp, including its bit-copy operation.
enum ValueUnaryOperation:u32 {
    FloatNegate=0; SignedNegate=1; UnsignedNegate=2; LogicalNot=3; BitNot=4; Bitcast=5;
};
extern "C" bool bit_copy(ScalarEncoding from, ScalarEncoding into) on cpu;
// These discriminants are the IR MathOp identities.
enum ScalarMathOperation:u32 {
    Abs=0; Floor=1; Sin=2; Cos=3; Pow=4; Exp=5; Log=6;
    Exp2=7; Log2=8; Sqrt=9; Min=10; Max=11; Ceil=12;
};
extern "C" u64 scalar_math_outgoing(ScalarMathOperation operation) on cpu;
enum PacketMathOperation:u32 { Sqrt=0; Abs=1; Min=2; Max=3; };
// Packet entries borrow the existing four-lane allocation; scratch XMM0..3 and
// EAX/ECX follow that allocation. Constant has 24 output bytes; load/store 16;
// multiply 64; the full numeric entries have 256 bytes.
// Constants, indices and uniforms write the assigned vector register or stack slot.
extern "C" u64 packet_constant(MoveLocation dst, u32 bits, address output) on cpu;
// The caller owns 48 bytes; EBX is the dense range index, slots is the sparse group.
extern "C" u64 packet_index(MoveLocation dst, bool sparse, u32 slots, address output) on cpu;
// The caller owns 64 bytes. The uniform table is in R13.
extern "C" u64 packet_uniform(MoveLocation dst, u32 offset, bool boolean, address output) on cpu;

extern "C" u64 packet_copy(MoveLocation dst, MoveLocation src, address output) on cpu;
extern "C" u64 packet_binary(MoveLocation dst, MoveLocation left, MoveLocation right,
    ScalarEncoding scalar, BinaryOperation operation, bool uniform_count, address output) on cpu;
extern "C" u64 packet_unary(MoveLocation dst, MoveLocation src, ValueUnaryOperation operation, address output) on cpu;
extern "C" u64 packet_cast(MoveLocation dst, MoveLocation src, ScalarEncoding from,
    ScalarEncoding into, address output) on cpu;
extern "C" u64 packet_math(MoveLocation dst, MoveLocation left, MoveLocation right,
    PacketMathOperation operation, address output) on cpu;
extern "C" u64 packet_select(MoveLocation dst, MoveLocation condition, MoveLocation left,
    MoveLocation right, address output) on cpu;

enum ColorPlaceKind:u32 { Unseen=0; Immediate=1; Gpr=2; Xmm=3; Stack=4; Varying=5; };
struct ColorPlace { u64 value; ColorPlaceKind kind; u8 width; u8 floating; };
struct ColorPositions { Span rows; usize registers; };

struct ScalarValueHost {
    Host ir;
    ColorPositions positions;
    address registers;
};

enum PacketPlanOperation:u32 {
    Constant=0; Index=1; Uniform=2; LocalLoad=3; LocalStore=4; Load=5; ViewLoad=6;
    Store=7; Unary=8; Binary=9; Divide=10; Cast=11; Copy=12; Math=13; Select=14;
    If=15; Loop=16; Scope=17; Exit=18; Break=19; Continue=20;
};
struct PacketPlanDecision {
    PacketPlanOperation operation;u32 uniform_count;PacketAddress dataset;PacketViewAddress view;PacketMathOperation math;
};
struct PacketPlanView { Span code; ColorPositions positions; };
// The caller owns the output and consumes the returned native memory operand.
// B retains no address after return; the emitter owns the code and memory operand.
struct AddressEncoding { u64 length; u32 offset; u8 base; u8 index; u8 shift; };
// value_memory needs 32 output bytes.
// scaled_memory and offset_address need 16 output bytes.
extern "C" AddressEncoding value_memory(u8 base, MoveLocation index, u32 stride, u32 offset, address output) on cpu;
extern "C" AddressEncoding scaled_memory(u8 base, u8 index, u32 stride, u32 offset, address output) on cpu;
// Place the effective address in RAX. An indexed address consumes RAX as its
// index. The caller owns eight output bytes.
extern "C" u64 effective_address(u8 target, MoveLocation memory, address output) on cpu;

// Scale an index by the stored u64 stride. Base 255 leaves the scaled index
// available as an operand; otherwise add it to the given pointer register.
// The caller owns twelve bytes for the range ABI register moves.
extern "C" u64 range_arguments(address output) on cpu;
// The caller owns sixteen bytes. The final four bytes are the exit rel32.
extern "C" u64 range_bounds(bool packet, address output) on cpu;
struct RangeEnd {
    u64 back_edge;
    u64 end;
};

// The caller reserves eight bytes after at. A zero skip_field means there
// is no predicate branch. A zero step means the body advanced the index.
extern "C" RangeEnd finish_range(address image, u64 at, u64 begin, u64 exit_field,
    u64 skip_field, u8 step) on cpu;

// Packet inputs use their original allocated XMM/stack lanes; no source is retained.
// The condition emits the first packet lane into EAX and needs 16 output bytes.
// Either packet view entry needs 64 bytes.
extern "C" AddressEncoding packet_view_memory(u8 base, MoveLocation index, u8 lane, u64 stride, u32 offset, address output) on cpu;
extern "C" AddressEncoding packet_view_memory_dynamic(u8 base, MoveLocation index, MoveLocation low, MoveLocation high, u8 lane, u32 offset, address output) on cpu;

// The plan passes IR facts and retains the returned addressing mode through emission.
enum PacketAddress:u32 { Unsupported=0; Dense=1; Contiguous=2; Selected=3; Uniform=4; Gather=5; };
enum PacketViewAddress:u32 { Unsupported=0; Varying=1; Shared=2; Broadcast=3; };
extern "C" PacketAddress packet_dataset_address(u32 stride, u32 word, bool selected,
    bool writes_binding, bool element, bool uniform) on cpu;
extern "C" PacketViewAddress packet_view_address(u32 word, bool uniform_base,
    bool uniform_index, bool uniform_stride) on cpu;


// The caller lends the body capacity plus 16 bytes for GPR saves and
// 20 bytes for the original Windows x64 unwind stream.
struct LeafOutput { address image; address unwind; };
struct LeafRange { u64 end; u64 unwind_bytes; u32 stack_bytes; };

// A collective may append one 4-byte unit identity and two tail regions.
struct CollectiveLeafOutput { LeafOutput range; address regions; };

struct CompactScatter {
    u32 source; u32 target; u32 flags; u32 prefix;
    u32 stride_offset; u32 flag_word; u32 record_bytes;
};

// Body capacities are 96 count bytes and 224 scatter bytes.
extern "C" LeafRange compact_count(u32 flags, u32 stride_offset, u32 flag_word, LeafOutput output) on cpu;
extern "C" LeafRange compact_scatter(CompactScatter input, LeafOutput output) on cpu;

struct SortKeyEmission {
    u32 buffer_bytes;
    u32 stride_offset;
    u32 word;
    u32 bytes;
    u32 bias;
    u32 floating;
    u32 descending;
    u32 first;
};

// Body capacities are 160, 96, 128 and 192 bytes, respectively.
extern "C" LeafRange sort_key(SortKeyEmission input, LeafOutput output) on cpu;
extern "C" LeafRange sort_histogram(u32 buffer_bytes, LeafOutput output) on cpu;
extern "C" LeafRange sort_scatter(u32 buffer_bytes, LeafOutput output) on cpu;
extern "C" LeafRange sort_gather(u32 buffer_bytes, u32 stride_offset, u32 record_bytes, LeafOutput output) on cpu;


enum ReductionOperator:u32 { Sum=0; Min=1; Max=2; BitAnd=3; BitOr=4; BitXor=5; };

struct ReductionRange {
    u64 identity;
    ScalarEncoding scalar;
    u32 source;
    u32 stride_offset;
    u32 source_word;
    ReductionOperator operation;
    u32 count;
    array<u32,4> offsets;
};



enum TextureColor:u32 { Rgba8=1; Srgb=2; R8=3; Rg16=4; Rgb10A2=5; Rg11B10=6; R16=7; };
enum SampleOp:u32 {
    Register=0; Constant=1; Cast=2; Bitcast=3; Select=4;
    IntegerAdd=5; IntegerSubtract=6; FloatAdd=7; FloatSubtract=8; Divide=9;
    Multiply=10; LessEqual=11; Equal=12; Less=13; GreaterEqual=14;
    NotEqual=15; ShiftRight=16; ShiftLeft=17; And=18; Or=19;
    Power=20; Minimum=21; Maximum=22; Floor=23; Format=24;
    AddressMode=25; Levels=26;
};
enum SampleBlock:u32 {
    Output=0; FloatArm=1; FormatTest=2; ByteArm=3; PackedArm=4;
    FormatArm=5; PreviousArm=6; FormatChoice=7; SrgbArm=8; Empty=9;
};
enum SampleBlockAction:u32 { Append=0; Branch=1; };
enum SampleReadKind:u32 { Size=0; Float=1; Byte=2; Word=3; Half=4; };
struct SampleRegisters { array<u64,4> values; };
struct SampleRead {
    SampleReadKind kind;
    SampleBlock block;
    u32 dimensions;
    u64 level;
    u64 dst;
    SampleRegisters coordinate;
    SampleRegisters result;
};
struct SampleInstruction {
    SampleBlock block;
    SampleOp op;
    u64 dst;
    u64 a;
    u64 b;
    u64 c;
    u8 scalar;
    u32 fresh;
};
struct SampleHost {
    address context;
    cfn<void,address,SampleInstruction> instruction;
    cfn<void,address,SampleRead> read_texture;
    cfn<void,address,SampleBlockAction,SampleBlock,SampleBlock,SampleBlock,u64> block;
};
// The host only materializes the original IR nodes. The coordinate span has
// two or three entries, as determined by the typed texture instruction.
extern "C" void texture_sample_ir(address coordinate, u32 dimensions, u64 lod, address result, u64 first_register, SampleHost storage) on cpu
    requires nonzero(storage.instruction) requires nonzero(storage.read_texture) requires nonzero(storage.block);

struct NativeCodeBuffer { address image; u64 end; };

struct TilePublishInput {
    MoveLocation location;
    ScalarEncoding scalar;
    u32 low_offset;
    u32 high_offset;
};

struct TilePublishCode {
    u64 length;
    u64 value_end;
    u64 high_start;
    u64 high_store;
};

// The caller owns 36 bytes for the lane index and shared plane base.
extern "C" u64 tile_index_base(MoveLocation index, ScalarEncoding scalar, u32 storage_offset, address output) on cpu;
// R15 holds the lane base and EAX the logical byte offset. The caller owns 40 bytes.
extern "C" u64 tile_field_address(u32 width, u32 byte_offset, address output) on cpu;
// The caller owns 48 bytes for reading the two shared words into the original value location.
extern "C" u64 tile_read_split(MoveLocation dst, MoveLocation low, MoveLocation high, address output) on cpu;
// R10 holds the lane base. Absent plane offsets are u32::MAX. The caller owns 48 bytes.
struct TileSlots {
    Span tiles;
    Span placed;
};

struct TileCollectiveLayout {
    u32 length_offset;
    u32 plane_stride;
};

struct TileCollectiveField {
    u64 identity;
    u32 output_offset;
    u32 word;
    usize result;
};

struct TileCollectiveInput { u32 offset; u32 high_delta; };

struct TileCollectiveCode {
    u64 length;
    u64 identity_start;
    u64 loop_start;
    u64 accumulate_start;
    u64 fill_start;
    u64 fill_loop_start;
};

enum ParallelRangeKind:u32 {
    Enter=0; ScalarBounds=1; ScalarSelection=2; ScalarAdvance=3; ScalarBackEdge=4; Exit=5;
    PacketBounds=6; PacketCollect=7; PacketAdvance=8; PacketBackEdge=9; PacketTail=10;
    TileInputBoundary=11; TileInputCopy=12; TileBase=13; TilePhaseEnter=14; TilePhaseAdvance=15;
    TilePrivatePointer=16; TilePrivate=17; TilePublishPointer=18; TilePublishLoad=19;
    TilePublishShift=20; TilePublishStore=21; TileCollective=22;
};
struct ParallelMachineRange { array<u64,9> values; ParallelRangeKind kind; u32 collective; };
struct TileBodyHost {
    Span reads;
    Span private_slots;
    u32 stack_end;
    cfn<void,address,u64,u64,ParallelMachineRange> observe;
};

// Reduction body capacity is 256 bytes.
extern "C" CodeTail reduce_range(ReductionRange input, CollectiveLeafOutput output, address context, TailReferenceHost references) on cpu
    requires nonzero(references.reserve) requires nonzero(references.publish);

struct SegmentedRange {
    ReductionRange values;
    u32 target;
    u32 target_word;
    u32 parameters;
    u32 head_word;
    u32 value_words;
};

// Each segmented reduction pass has a 512-byte body capacity.
extern "C" LeafRange segmented_reduce_range(SegmentedRange input, u32 finish, LeafOutput output) on cpu;

struct ScanRange {
    ReductionRange values;
    u32 target;
    u32 target_word;
    u32 parameters;
};

// Each scan pass has a 512-byte body capacity.
extern "C" CodeTail scan_range(ScanRange input, u32 add, CollectiveLeafOutput output, address context, TailReferenceHost references) on cpu
    requires nonzero(references.reserve) requires nonzero(references.publish);

struct SegmentedScanRange {
    ScanRange scan;
    u32 head_word;
    u32 value_words;
};

// Each segmented scan pass has a 512-byte body capacity.
extern "C" LeafRange segmented_scan_range(SegmentedScanRange input, u32 add, LeafOutput output) on cpu;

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

// The caller owns 224 code bytes and 12 unwind bytes. UCRT offsets are zero
// for integer and boolean output. Other fields are relative to output.
extern "C" PrintEncoding print_helper(u32 scalar_code, address output, address unwind) on cpu;

struct PacketPlanHeader {u64 registers;u64 slots;u32 selected;};
struct PacketPlanState {address bytes;u64 count;};
struct PacketPlanFlow {PacketPlanState next;PacketPlanState breaks;PacketPlanState continues;PacketPlanState exits;};
struct PacketPlanHost {
    Host ir;
    cfn<u32,address,usize> stride;
    cfn<u32,address,usize> written;
    address registers;
};
struct PacketPlanProduct { Span code; Span uses; };
// Coloring consumes the uses. The code borrows the original instructions through emission.
bool packet_plan(address context, Span code, PacketPlanHeader header, address output, PacketPlanHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.stride) requires nonzero(host.written);
extern "C" void packet_plan_drop(Span plan) on cpu;
extern "C" u32 packet_plan_uniform_operand(address bytes,u64 reg) on cpu;
extern "C" u32 packet_plan_mark_operand(address bytes,u64 reg) on cpu;

enum RangeEntry:u32 {
    Map=0; Reduce=1; CustomReduce=2; CustomScan=3; CustomSegmentedReduce=4;
    SegmentedReduce=5; Scan=6; Compact=7; Sort=8; ReduceTail=9; ScanPrefix=10; ScanApply=11;
    SegmentPrefix=12; SegmentApply=13; SegmentedFinish=14; ScanAdd=15; CompactScatter=16;
    SortKey=17; SortHistogram=18; SortScatter=19; SortGather=20;
};
// The host lends three distinct NativeCode slots. B chooses their product roles.
struct RangeSlots { address first; address second; address third; };
// Each publication takes the slots generated for that completed stage.
struct RangeStageSink {
    cfn<void,address,RangeSlots> map;
    cfn<void,address,RangeSlots,usize> values;
    cfn<void,address,RangeSlots,usize> reduction;
    cfn<void,address,RangeSlots,usize,usize,usize> scan;
    cfn<void,address,RangeSlots,usize> segmented;
    cfn<void,address,RangeSlots,usize> scan_add;
    cfn<void,address,RangeSlots,usize> compact;
    cfn<void,address,RangeSlots,usize,usize> sort;
};
struct RangeSource { Node operation; Span buffers; u32 buffer_bytes; u32 stride_field; Host ir; };
struct RangeLeafStorage {
    address context;
    cfn<CollectiveLeafOutput,address,u64,u64> reserve;
    TailReferenceHost references;
};
struct CustomSource {
    address values;
    address head;
    usize count_binding;
    u32 count_word;
    u32 counted;
};
struct RangeSink {
    address context;
    RangeLeafStorage leaf;
    RangeSlots slots;
    cfn<void,address,address,CodeTail> publish;
    cfn<void,address,CodeTail> initialize;
    cfn<u32,address,address> map;
    cfn<u32,address,CustomSource,CpuRangePass,address> custom;
    RangeStageSink stage;
};
extern "C" CodeTail emit_builtin_range(RangeSource source, RangeEntry entry, usize key, RangeLeafStorage storage)
    on cpu requires nonzero(source.ir.inspect) requires nonzero(storage.reserve)
    requires nonzero(storage.references.reserve) requires nonzero(storage.references.publish);
extern "C" void emit_ranges(RangeSource source, u32 complete, RangeSink sink)
    on cpu requires nonzero(source.ir.inspect) requires nonzero(sink.leaf.reserve)
    requires nonzero(sink.leaf.references.reserve) requires nonzero(sink.leaf.references.publish)
    requires nonzero(sink.publish) requires nonzero(sink.initialize) requires nonzero(sink.map)
    requires nonzero(sink.custom) requires nonzero(sink.stage.map) requires nonzero(sink.stage.values)
    requires nonzero(sink.stage.reduction) requires nonzero(sink.stage.scan)
    requires nonzero(sink.stage.segmented) requires nonzero(sink.stage.scan_add)
    requires nonzero(sink.stage.compact) requires nonzero(sink.stage.sort);
extern "C" CustomSource resolve_custom_range(RangeSource source,CpuRangePass pass) on cpu
    requires nonzero(source.ir.inspect);


struct ScalarLiteral {
    u64 bits;
    u64 field;
    u32 wide;
};
struct ScalarMathReference {
    u64 field;
    u32 length;
    array<u8,6> name;
};
struct ScalarValueEncoding {
    u64 length;
    ScalarLiteral first;
    ScalarLiteral second;
    ScalarMathReference math;
};

struct MapRangeInput {
    Span code;
    Span inputs;
    address packet; // Optional PacketPlanView loan for this range.
    u64 phase_count;
    usize binding;
    u32 word;
    u32 selected;
    u32 tile_scope;
    FrameSaveLayout storage;
    u64 data_end;
};
struct TilePhaseView { Span code; Node step; Span live_in; Span saved; };
struct ScalarStorageEncoding { u64 length; u64 literal; u64 field; };
struct ScalarStorageHost {
    ScalarValueHost values;
    u32 buffer_bytes;
    u32 stride_field;
};
struct IndexedAddressHost {
    ScalarValueHost values;
    TileSlots tiles;
    u32 buffer_bytes;
    u32 stride_field;
    u32 workgroup;
};

u64 outgoing_bytes(View call, Host ir) on cpu requires nonzero(ir.inspect);

struct ScalarBodyHost {
    cfn<u64,address> ensures memory(read) position;
    cfn<void,address,address,NativeOperationRange> publish;
    IndexedAddressHost addresses;
    cfn<NativeCodeBuffer,address,u64> reserve;
    cfn<void,address,u64> commit;
    address literals;
    NativeReferenceHost references;
    TileBodyHost tile;
    u32 abi_scalar_offset;
    u32 abi_field_offset;
    Span textures;
    usize buffer_count;
};
enum FunctionRangeKind:u32 { HiddenHome=0; Home=1; Input=2; ResultAddress=3;
    ScratchSave=4; FrameAllocate=5; NonvolatileSave=6; IntegerResult=7; FloatResult=8;
    IndirectResult=9; SuccessStatus=10; NonvolatileRestore=11; FrameRelease=12;
    ScratchRestore=13; FunctionReturn=14; };
struct FunctionRange { u64 start; u64 end; u64 index; u64 position; FunctionRangeKind kind; };
struct FunctionHost {
    Host ir;
    cfn<Node,address,u64> ensures memory(read) parameter;
    cfn<void,address,FunctionRange> publish;
};


struct FunctionCodeInput {
    FrameSaveLayout storage;
    Span code;
    address emitter;
    Node result;
    u32 flags;
    u64 parameters;
    Span inputs;
    Span outputs;
};
struct FunctionCode { u64 stack; u32 oversized; u32 status; };

extern "C" FunctionCode emit_function_code(address context, FunctionCodeInput input, FunctionHost abi, RangeFrameHost storage, ScalarBodyHost scalar) on cpu
    requires nonzero(abi.ir.inspect) requires nonzero(abi.parameter)
    requires nonzero(abi.publish)
    requires nonzero(storage.reserve) requires nonzero(storage.publish)
    requires nonzero(scalar.addresses.values.ir.inspect)
 requires nonzero(scalar.reserve) requires nonzero(scalar.commit)
    requires nonzero(scalar.references.external) requires nonzero(scalar.references.defined)
    requires nonzero(scalar.references.print) requires nonzero(scalar.references.direct_call)
    requires nonzero(scalar.references.indirect_call)
    requires nonzero(scalar.tile.observe)
    requires nonzero(scalar.position) requires nonzero(scalar.publish);

struct RangeBodyProduct { u32 stack_bytes; u32 status; u32 oversized; };

struct MapRangeHost {
    address emitter;
    address plan;
    RangeFrameHost frame;
    ScalarBodyHost scalar;
    cfn<TilePhaseView,address,u64> phase;
};

// The frame, range body and phase steps write to the same emitter.
extern "C" RangeBodyProduct emit_map_range(MapRangeInput input, MapRangeHost host) on cpu
    requires nonzero(host.frame.reserve) requires nonzero(host.frame.publish)
    requires nonzero(host.phase)
    requires nonzero(host.scalar.addresses.values.ir.inspect)

    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.position) requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.references.external) requires nonzero(host.scalar.references.defined)
    requires nonzero(host.scalar.references.print) requires nonzero(host.scalar.references.direct_call)
    requires nonzero(host.scalar.references.indirect_call)
    requires nonzero(host.scalar.tile.observe);

struct CustomRangeInput {
    Span code;
    Span summary;
    CpuRangeBody body;
    CpuRangePlan plan;
    FrameSaveLayout storage;
};

// B owns the frame and lexical control targets for this emission. The original
// emitter lends its buffers and owns the final image and source observations.
extern "C" RangeBodyProduct emit_custom_range(address emitter, CustomRangeInput input,
    ScalarBodyHost scalar, RangeFrameHost frame) on cpu
    requires nonzero(frame.reserve) requires nonzero(frame.publish)
    requires nonzero(scalar.addresses.values.ir.inspect)
 requires nonzero(scalar.reserve) requires nonzero(scalar.commit)
    requires nonzero(scalar.references.external) requires nonzero(scalar.references.defined)
    requires nonzero(scalar.references.print) requires nonzero(scalar.references.direct_call)
    requires nonzero(scalar.references.indirect_call)
    requires nonzero(scalar.tile.observe)
    requires nonzero(scalar.position) requires nonzero(scalar.publish);
