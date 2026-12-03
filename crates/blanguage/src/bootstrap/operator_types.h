module bootstrap.operator_types;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.c_function;
import bootstrap.scalar_fold;
// Scalar IDs are the original compiler Scalar order. These records borrow no
// native containers and carry only actual type facts and the final decision.
struct Operand {u64 components;u64 rows;u64 columns;u32 scalar;u32 flags;};
struct Plan {
    u32 status;u32 kind;u32 scalar;u32 cast_left;u32 cast_right;u32 comparison;u32 operation;
    u64 rows;u64 inner;u64 columns;u64 count;
};
struct Queries {
    address context;
    cfn<bool,address> same;
    cfn<bool,address,u32,u32,u64> builtin;
    cfn<bool,address,u32> numeric;
    cfn<bool,address,u32> views;
};
extern "C" Plan numeric(Operand a,bool a_literal,Operand b,bool b_literal) on cpu;
extern "C" Plan binary(address bytes,u64 length,Operand a,bool a_literal,Operand b,bool b_literal,Queries queries) on cpu
    requires nonzero(queries.same)
    requires nonzero(queries.builtin)
    requires nonzero(queries.numeric)
    requires nonzero(queries.views);
extern "C" Plan unary(address bytes,u64 length,Operand value,Queries queries) on cpu
    requires nonzero(queries.builtin)
    requires nonzero(queries.numeric);

struct MathShape { u32 status; u32 scalar; usize width; };
struct MathQueries {
    address context;
    cfn<u32,address,usize> ensures memory(read) numeric;
    cfn<u32,address,usize> ensures memory(read) scalar;
    cfn<usize,address,usize> ensures memory(read) width;
};
extern "C" MathShape floating_math(usize count,MathQueries queries) on cpu
    requires nonzero(queries.scalar) requires nonzero(queries.width);


enum GeometryBuiltin:u32 { Unknown=0; Dot=1; Length=2; Normalize=3; Cross=4; };
enum GeometryStatus:u32 { Valid=0; Arity=1; Same=2; DotType=3; LengthType=4; CrossType=5; };
struct GeometryPlan { GeometryStatus status; u32 side; usize width; usize result_width; };
struct GeometryQueries {
    MathQueries values;
    cfn<u32,address> ensures memory(read) same;
    cfn<u32,address,usize> ensures memory(read) float3;
};
extern "C" GeometryBuiltin source_geometry(address bytes,usize length) on cpu;
extern "C" GeometryPlan geometry_plan(GeometryBuiltin builtin,usize count,GeometryQueries queries) on cpu
    requires nonzero(queries.values.numeric) requires nonzero(queries.values.scalar)
    requires nonzero(queries.values.width) requires nonzero(queries.same) requires nonzero(queries.float3);

enum GeometryAction:u32 { Add=0; Subtract=1; Multiply=2; Divide=3; Sqrt=4; };
struct GeometryEmitter {
    address context;
    cfn<void,address,u32,u32> copy_value;
    cfn<void,address,u32,u32> move_value;
    cfn<void,address,u32,u32,usize> project_component;
    cfn<void,address,u32> release_value;
    cfn<void,address,GeometryAction,u32,usize> emit;
    cfn<void,address,u32,u32> output;
};
extern "C" void expand_geometry(GeometryBuiltin builtin,usize width,GeometryEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output)
    requires nonzero(emitter.copy_value) requires nonzero(emitter.move_value)
    requires nonzero(emitter.project_component) requires nonzero(emitter.release_value);
struct GeometryOutcome {GeometryStatus status;u32 side;};
struct GeometryHost {
    GeometryQueries queries;
    GeometryEmitter emitter;
    cfn<u32,address,usize> ensures memory(read) uniform;
    cfn<void,address> inputs;
    cfn<void,address,usize,u32> cross;
};
extern "C" GeometryOutcome geometry_value(GeometryBuiltin builtin,usize count,GeometryHost host) on cpu
    requires nonzero(host.queries.values.numeric) requires nonzero(host.queries.values.scalar)
    requires nonzero(host.queries.values.width) requires nonzero(host.queries.same) requires nonzero(host.queries.float3)
    requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output)
    requires nonzero(host.emitter.copy_value) requires nonzero(host.emitter.move_value)
    requires nonzero(host.emitter.project_component) requires nonzero(host.emitter.release_value)
    requires nonzero(host.uniform) requires nonzero(host.inputs) requires nonzero(host.cross);

enum FixedIndexScope:u32 { Start=0; Hold=1; Evaluate=2; Release=3; Complete=4; };
extern "C" FixedIndexScope fixed_index_scope(FixedIndexScope previous, u32 value_borrows, u32 application_element) on cpu;

enum FixedProjectionKind:u32 { Components=0; Vector=1; Array=2; };
struct FixedIndexShape { usize width; u32 place; u32 array; u32 value_uniform; u32 index_uniform; };
struct FixedProjection { usize first; usize end; FixedProjectionKind kind; u32 valid; u32 uniform; };
struct FixedIndexHost {
    address context;
    cfn<u32,address> check_type;
    cfn<u32,address> ensures memory(read) in_bounds;
    cfn<void,address> observe;
    cfn<usize,address> ensures memory(read) constant;
};
extern "C" FixedProjection plan_fixed_index(FixedIndexShape shape, FixedIndexHost host) on cpu
    requires nonzero(host.check_type) requires nonzero(host.in_bounds)
    requires nonzero(host.observe) requires nonzero(host.constant);

struct FixedArrayAddress {
    u32 element_size;
    u32 alignment;
    u32 first_word;
    u32 nested;
    usize parent_offset;
    usize component_count;
};
struct FixedArrayEmitter {
    address context;
    cfn<usize,address,u32> scale_index;
    cfn<usize,address,usize,usize> add_offset;
    cfn<u32,address,usize> component_offset;
    cfn<void,address,u32> append_word;
};
extern "C" usize fixed_array_address(FixedArrayAddress layout, FixedArrayEmitter emitter) on cpu
    requires nonzero(layout.alignment) requires nonzero(emitter.scale_index) requires nonzero(emitter.add_offset)
    requires nonzero(emitter.component_offset) requires nonzero(emitter.append_word);

extern "C" void local_vector_words(address slots, usize count, usize start, address words,
    address context, cfn<u32,address,usize> ensures memory(read) component_word) on cpu
    requires nonzero(component_word);

struct IndexedOffsetEmitter {
    address context;
    cfn<usize,address,u32> constant_word;
    cfn<usize,address,usize,usize> add;
};
extern "C" usize join_vector_offset(u32 nested, usize parent, usize relative, IndexedOffsetEmitter emitter)
    on cpu requires nonzero(emitter.add);

// The caller keeps the actual component sources alive until this synchronous lowering returns.
struct ComponentChoice { u32 key; array<usize,2> registers; };
struct SelectedComponents { array<usize,2> registers; };
struct ComponentEmitter {
    address context;
    cfn<ComponentChoice,address,usize> choice;
    cfn<usize,address,usize,u32> equal;
    cfn<usize,address,usize,usize,usize> select;
};
extern "C" SelectedComponents select_indexed_components(usize index, usize count, u32 paired, ComponentEmitter emitter) on cpu
    requires nonzero(emitter.choice) requires nonzero(emitter.equal) requires nonzero(emitter.select);

enum IndexedMemoryBase:u32 { Dataset=0; Tile=1; View=2; Application=3; Contiguous=4; External=5; Borrowed=6; Components=7; };
enum IndexedMemorySource:u32 { Dataset=0; Tile=1; View=2; Application=3; ReferenceView=4; Pointer=5; BorrowedPointer=6; SelectedView=7; };
struct IndexedMemoryPlan { usize offset; usize reference_index; array<usize,2> registers; u32 byte; IndexedMemorySource source; };
struct IndexedMemoryEmitter {
    IndexedOffsetEmitter offset_emitter;
    cfn<SelectedComponents,address,usize> select;
};
extern "C" IndexedMemoryPlan plan_indexed_memory(IndexedMemoryBase base, usize offset, u32 byte, IndexedMemoryEmitter emitter) on cpu
    requires nonzero(emitter.offset_emitter.add) requires nonzero(emitter.offset_emitter.constant_word)
    requires nonzero(emitter.select);
extern "C" u32 indexed_local_byte(usize first_slot, usize storage_start, u32 byte, address layout,
    cfn<u32,address,usize> ensures memory(read) component_word) on cpu
    requires nonzero(component_word);

struct PlaceComponents { address indices; usize count; };
struct PlaceWordInput { address words; usize count; };
enum ProjectedPosition:u32 { Location=0; Initialization=1; };
struct PlacePositionProjection {
    address context; usize locations; usize initialization;
    cfn<void,address,usize,ProjectedPosition> emit;
};
extern "C" u32 project_place_words(PlaceComponents components, PlaceWordInput input, address output) on cpu;
extern "C" u32 project_place_slots(PlaceComponents components, PlaceWordInput input, address output) on cpu;
extern "C" u32 project_indexed_place(PlaceComponents components, PlaceWordInput input, address output,
    PlacePositionProjection positions) on cpu requires nonzero(positions.emit);
struct ValueComponentOutput { PlaceWordInput source; address output; };
struct ValueComponentColumns {
    ValueComponentOutput registers;
    ValueComponentOutput constants;
    ValueComponentOutput root;
};
extern "C" u32 project_value_components(PlaceComponents components, ValueComponentColumns columns) on cpu;

enum DatasetAddressOrigin:u32 { Root=0; Offset=1; Layout=2; Write=3; Field=4; BorrowStride=5; };
enum DatasetAddressOp:u32 { Constant32=0; Constant64=1; Cast32=2; Cast64=3; ShiftLeft=4; ShiftRight=5; Or=6; Multiply=7; Add=8; Add32=9; };
struct DatasetAddressIr {
    address context;
    cfn<usize,address,DatasetAddressOrigin,DatasetAddressOp,usize,usize> emit;
};
struct DatasetAddressPair { array<usize,2> registers; u32 valid; };
struct DatasetWriteComponent { u32 word; u32 bytes; };
struct DatasetAddressHost {
    DatasetAddressIr ir;
    cfn<u32,address> cpu_source;
    cfn<DatasetAddressPair,address,usize,u32,usize,usize> acquire;
};
struct DatasetMemoryInput {
    usize handle; usize row; usize relative; usize stride; usize field;
    u32 declared_stride; u32 direct; u32 write; u32 projected; u32 indexed;
};
struct DatasetMemoryAddress { array<usize,2> registers; usize index; u32 stride; u32 valid; };
extern "C" DatasetAddressPair generate_dataset_root(usize root, u32 direct, DatasetAddressHost host) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.cpu_source) requires nonzero(host.acquire);
extern "C" SelectedComponents generate_dataset_offset(SelectedComponents base, usize index, usize stride,
    usize field, DatasetAddressIr ir) on cpu requires nonzero(ir.emit);
extern "C" DatasetMemoryAddress generate_dataset_memory(DatasetMemoryInput input, DatasetAddressHost host,
    cfn<DatasetWriteComponent,address> component) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.cpu_source)
    requires nonzero(host.acquire) requires nonzero(component);

struct DatasetLoadHost {
    DatasetAddressHost address_host;
    cfn<void,address,DatasetMemoryAddress,usize,u32> load;
};
struct DatasetStoreHost {
    DatasetAddressHost address_host;
    cfn<u32,address,usize> field_width;
    cfn<u32,address,u32> mark_word;
    cfn<usize,address> zero;
    cfn<void,address,DatasetMemoryAddress,usize,usize,u32> store;
};
enum DatasetStoreResult:u32 { Complete=0; Duplicate=1; Access=2; };
struct DomainWriteField { u32 word; u32 bytes; };
struct DomainWriteRegion { u32 start; u32 end; u32 present; };
struct DomainWriteHost {
    address context;
    cfn<DomainWriteField,address,usize> field;
    cfn<DomainWriteRegion,address,u32> region;
    cfn<void,address,usize,u32> selected;
};

extern "C" void project_domain_write(usize fields, u32 root_offset, DomainWriteHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.region) requires nonzero(host.selected);

struct DatasetIoExtent { usize fields; usize words; usize values; };
extern "C" void generate_application_loads(DatasetMemoryInput input, address words, DatasetIoExtent extent,
    DatasetLoadHost host) on cpu
    requires nonzero(host.address_host.ir.emit) requires nonzero(host.address_host.cpu_source)
    requires nonzero(host.address_host.acquire) requires nonzero(host.load);
extern "C" DatasetStoreResult generate_application_stores(DatasetMemoryInput input, address words,
    DatasetIoExtent extent, DatasetStoreHost host) on cpu
    requires nonzero(host.address_host.ir.emit) requires nonzero(host.address_host.cpu_source)
    requires nonzero(host.address_host.acquire) requires nonzero(host.field_width)
    requires nonzero(host.mark_word) requires nonzero(host.zero) requires nonzero(host.store);

enum DatasetDescriptorKind:u32 { Domain=0; Handle=1; Address=2; };
struct DatasetDescriptorAbi {
    array<u32,4> widths; array<u32,4> offsets; u32 size; u32 alignment; u32 count; DatasetDescriptorKind kind;
};
extern "C" DatasetDescriptorAbi dataset_descriptor_abi(u32 access, u32 invocation, u32 domain_argument) on cpu;

enum DatasetLayoutValueKind:u32 { Existing=0; Constant=1; Field=2; };
struct DatasetLayoutValue { usize reg; u32 bits; DatasetLayoutValueKind kind; };
struct DatasetFieldInput {
    usize stride; usize offset; u32 size; u32 alignment; u32 field; u32 projected; u32 with_stride;
};
struct DatasetFields { DatasetLayoutValue stride; DatasetLayoutValue offset; };
extern "C" DatasetFields generate_dataset_fields(DatasetFieldInput input, DatasetAddressIr ir) on cpu
    requires nonzero(input.alignment) requires nonzero(ir.emit);

struct DatasetDescriptorInput {
    usize root; usize length; usize stride; usize offset;
    u32 root_wide; u32 stride_wide; u32 needs_root_wide; u32 needs_stride_wide;
};
struct DatasetStorageRoot { usize reg; u32 valid; };
struct DatasetDescriptor { array<usize,4> registers; u32 valid; };
extern "C" DatasetDescriptor generate_dataset_descriptor(DatasetDescriptorInput input, DatasetAddressIr ir,
    cfn<DatasetStorageRoot,address> storage_root) on cpu requires nonzero(ir.emit) requires nonzero(storage_root);
extern "C" SelectedComponents generate_dataset_domain(usize root, usize field) on cpu;
extern "C" SelectedComponents generate_dataset_stride_words(usize stride, DatasetAddressIr ir) on cpu
    requires nonzero(ir.emit);

enum ApplicationIndexStep:u32 {
    Start=0; Cpu=1; Hold=2; Evaluate=3; Release=4; Validate=5; Bounds=6; ElementKind=7;
    Observe=8; Expression=9; Normalize=10; Place=11; End=12;
};
struct ApplicationIndexFacts { u32 present; u32 owns; u32 expression; };
extern "C" ApplicationIndexStep application_index_step(ApplicationIndexStep previous, ApplicationIndexFacts facts) on cpu;

struct ApplicationElementStride { usize stride; usize offset; u32 declared; u32 parameter; };
extern "C" ApplicationElementStride application_element_stride(u32 root_size, u32 alignment, u32 parameter,
    usize stride, usize offset) on cpu requires nonzero(alignment);

extern "C" void application_field_words(u32 field, usize count, address layout, address output,
    cfn<u32,address,usize> ensures memory(read) word) on cpu requires nonzero(word);

// The f32 arithmetic IDs agree with binary_instruction.
enum MatrixAction:u32 { Copy=0; Add=1; Subtract=2; Multiply=3; Divide=4; Negate=5; Constant=6; };
struct MatrixConstant {u32 present;u32 bits;};
struct MatrixOperand { u32 slot; u32 take; };
struct MatrixStep {
    u32 action;
    MatrixOperand left;
    MatrixOperand right;
    u32 destination;
    u32 bits;
};
struct MatrixEmitter {
    address context;
    cfn<MatrixConstant,address,u32> ensures memory(read) constant;
    cfn<void,address,MatrixStep> emit;
    cfn<void,address,u32> output;
};
extern "C" void expand_square_matrix(u32 width, bool inverse, MatrixEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output) requires nonzero(emitter.constant);
extern "C" void expand_matrix_binary(Plan plan,u32 left_count,u32 input_count,MatrixEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output);

enum MatrixBuiltin:u32 { Unknown=0; Transpose=1; Determinant=2; Inverse=3; };
enum MatrixIntrinsicStatus:u32 { Valid=0; Arity=1; Matrix=2; Square=3; };
struct MatrixIntrinsicInput { u32 present; u32 rows; u32 columns; };
struct MatrixIntrinsicPlan {
    MatrixIntrinsicStatus status; u32 rows; u32 columns; u32 result_rows; u32 result_columns;
    u32 outputs; u32 transpose; u32 inverse;
};
extern "C" MatrixBuiltin source_matrix_intrinsic(address bytes,usize length) on cpu;
extern "C" MatrixIntrinsicPlan matrix_intrinsic(MatrixBuiltin builtin,usize count,address context,
    cfn<MatrixIntrinsicInput,address> ensures memory(read) inspect) on cpu requires nonzero(inspect);
extern "C" void expand_transpose(u32 rows,u32 columns,address context,
    cfn<void,address,u32> output) on cpu requires nonzero(output);

// Source operation IDs do not depend on either machine backend's opcode order.
enum AtomicSourceKind:u32 {
    Unknown=0; Load=1; Store=2; Add=3; Sub=4; Exchange=5; CompareExchange=6;
    Min=7; Max=8; And=9; Or=10; Xor=11;
};
struct AtomicBuiltin { AtomicSourceKind kind; Access access; u32 arity; u32 order_index; };
extern "C" AtomicBuiltin source_atomic(address bytes, usize length, bool statement) on cpu;
extern "C" AtomicBuiltin source_atomic_name(address bytes, usize length, bool statement) on cpu;
extern "C" u32 source_custom_reduce(address bytes, usize length) on cpu;
extern "C" bool atomic_order_allowed(AtomicSourceKind kind, u32 order, u32 failure) on cpu;

enum SubgroupRule:u32 { Unknown=0; Index=1; Elect=2; Vote=3; VoteCount=4; Transfer=5; Arithmetic=6; Bits=7; };
struct SubgroupBuiltin { SubgroupOperation operation; u32 arity; SubgroupRule rule; };
enum SubgroupFact:u32 { Shape=0; Numeric=1; Integer=2; };
enum SubgroupResult:u32 {
    U32=0; Bool=1; PredicateU32=2; PredicateBool=3; Operand=4; BadShape=5; BadBits=6;
};
extern "C" SubgroupBuiltin source_subgroup(address bytes, usize length) on cpu;
extern "C" SubgroupResult subgroup_result(SubgroupRule rule, address ty, cfn<u32,address,SubgroupFact> fact) on cpu
    requires nonzero(fact);

// The source form and operator are also consumed by the original compiler IR.
enum CollectiveForm:u32 { Unknown=0; TileReduce=1; TileScan=2; Reduce=3; SegmentedReduce=4; Scan=5; SegmentedScan=6; };
enum CollectiveOperator:u32 { Sum=0; Min=1; Max=2; BitAnd=3; BitOr=4; BitXor=5; };
struct CollectiveBuiltin { CollectiveForm form; CollectiveOperator operation; };
extern "C" CollectiveBuiltin source_collective(address bytes, usize length) on cpu;
extern "C" bool collective_accepts(CollectiveOperator operation, bool numeric, bool integer) on cpu;


enum ConstructFact:u32 { CFunction=0; Address=1; Handle=2; Variants=3; Enumeration=4; Array=5; Matrix=6; Views=7; Fields=8; Width=9; };
enum ConstructStatus:u32 {
    Valid=0; CFunctionTarget=1; CFunctionInput=2; AddressTarget=3; AddressInput=4;
    HandleTarget=5; HandleInput=6; Variants=7; Enumeration=8; Array=9; Matrix=10;
    Views=11; MatrixInput=12; Components=13; MatrixComponents=14;
};
struct ConstructQueries {
    address context;
    cfn<usize,address,usize,ConstructFact> ensures memory(read) fact;
    cfn<u32,address,usize> ensures memory(read) same;
    cfn<u32,address> ensures memory(read) scalar_identity;
};
enum ConstructArgument:u32 { Append=0; ReplaceProof=1; Matrix=2; Diagonal=3; };
enum ConstructComponent:u32 { Project=0; Diagonal=1; Zero=2; };
struct ConstructEmitter {
    address context;
    cfn<usize,address,u32,ConstructArgument> argument;
    cfn<void,address,ConstructComponent,usize,u32> component;
    cfn<void,address,usize> splat;
};
enum ConstructControl:u32 {Zero=0;Identity=1;Enumeration=2;Begin=3;};
struct ConstructHost {
    ConstructQueries queries;
    ConstructEmitter emitter;
    cfn<u32,address,usize> ensures memory(read) uniform;
    cfn<void,address,ConstructControl,usize,u32> action;
};
extern "C" ConstructStatus construct_value(Operand target,usize count,ConstructHost host) on cpu
    requires nonzero(host.queries.fact) requires nonzero(host.queries.same) requires nonzero(host.queries.scalar_identity)
    requires nonzero(host.emitter.argument) requires nonzero(host.emitter.component) requires nonzero(host.emitter.splat)
    requires nonzero(host.uniform) requires nonzero(host.action);


struct BitcastSignature { u32 present; u32 source; u32 target; usize maximum; };
enum BitcastStatus:u32 { Valid=0; Arity=1; Type=2; };
struct BitcastPlan { BitcastStatus status; u32 source; u32 target; usize width; };
extern "C" BitcastSignature source_bitcast(address bytes,usize length) on cpu;
extern "C" BitcastPlan bitcast_plan(BitcastSignature signature,usize count,address context,
    cfn<usize,address> ensures memory(read) width,
    cfn<u32,address,u32,usize> ensures memory(read) builtin) on cpu requires nonzero(width) requires nonzero(builtin);

enum ConversionMode:u32 { Numeric=0; Bitcast=1; };
enum ConversionSource:u32 { Type=0; Register=1; };
enum ConversionAction:u32 {
    DiscardConstants=0; CastProof=1; BitcastProof=2; ConstantValue=3;
    CastOrigin=4; BitcastOrigin=5; Reuse=6; Cast=7; Bitcast=8; ConstantBitcast=9; BeginConstants=10;
};
enum ConversionOutcome:u32 { Registers=0; Constant=1; };
struct ConversionInput {
    ConversionMode mode; u32 target; usize types; usize registers;
    address constants; usize constant_count; u32 constant_present;
};
struct ConversionEmitter {
    address context;
    cfn<u32,address,usize,ConversionSource> ensures memory(read) source;
    cfn<void,address,u64> constant;
    cfn<usize,address,ConversionAction,usize> action;
};
extern "C" ConversionOutcome convert_value(ConversionInput input,ConversionEmitter emitter) on cpu
    requires nonzero(emitter.source) requires nonzero(emitter.constant) requires nonzero(emitter.action);


enum MathPath:u32 { Floating=0; Minimum=1; Maximum=2; };
enum MathPreparationStatus:u32 {Valid=0;Arity=1;Type=2;};
struct MathPreparation { MathPreparationStatus status; MathPath path; u32 pair; };
extern "C" MathPreparation prepare_math(usize arity,u32 extremum,usize count,MathQueries queries) on cpu
    requires nonzero(queries.numeric) requires nonzero(queries.scalar);
extern "C" MathShape math_shape(MathPath path,usize count,MathQueries queries) on cpu
    requires nonzero(queries.scalar) requires nonzero(queries.width);
enum MathAction:u32 {
    IntegerProof=0; IntegerConstant=1; KnownOrigin=2; CompareMinimum=3; CompareMaximum=4;
    Select=5; FloatBegin=6; FloatInput=7; FloatEnd=8; FloatingProof=9; InputPreserve=10; ResultPreserve=11;
};
struct MathValueFacts { usize width; u32 literal; u32 uniform; };
struct MathStep { MathAction action; usize component; usize left; usize right; u32 float_preserve; };
struct MathEmitter {
    address context;
    cfn<MathValueFacts,address,usize> ensures memory(read) value;
    cfn<usize,address,MathStep> action;
};
struct MathOutcome { u32 constant; u32 literal; u32 uniform; };
extern "C" MathOutcome expand_math(MathPath path,u32 operation,usize count,usize width,MathEmitter emitter) on cpu
    requires nonzero(emitter.value) requires nonzero(emitter.action);


// operation is the original unary Plan instruction: 1 float negate, 2/3 integer negate,
// 4 logical not, 5 bit not. The identity plan returns the original value directly.
enum ValueUnaryAction:u32 { BeginConstants=0; Proof=1; ConstantValue=2; Origin=3; Emit=4; };
enum ValueUnaryOutcome:u32 { Registers=0; Constant=1; };
struct ValueUnaryInput { u32 operation; u32 scalar; usize registers; address constants; usize constant_count; u32 constant_present; };
struct ValueUnaryEmitter {
    address context;
    cfn<void,address,u64> constant;
    cfn<usize,address,ValueUnaryAction,usize> action;
};
extern "C" ValueUnaryOutcome expand_unary_value(ValueUnaryInput input,ValueUnaryEmitter emitter) on cpu
    requires nonzero(emitter.constant) requires nonzero(emitter.action);


// Borrowed original operands and divisor fields remain alive during this call.
struct BinaryWords { address constants; usize constant_count; usize registers; u32 constant_present; };
struct ValueBinaryInput {
    usize count; u32 scalar; u32 operation; u32 comparison; u32 remainder;
    BinaryWords left; BinaryWords right; usize divisor_count; u32 divisors_present;
};
struct ValueDivisor { u32 constant; u64 bits; };
enum ValueBinaryAction:u32 {
    BeginConstants=0; DiscardConstants=1; ArithmeticProof=2; ComparisonProof=3;
    KnownComparison=4; FoldConstantValue=5; KnownConstantValue=6;
    ConstantOrigin=7; KnownOrigin=8; Binary=9; Quotient=10; Remainder=11;
    Negate=12; Zero=13; PreserveFloat=14; FinishRegisters=15; ObserveInteger=16;
};
enum ValueBinaryOutcome:u32 { Registers=0; Constant=1; };
struct ValueBinaryStep { ValueBinaryAction action; usize component; usize left; usize right; usize divisor; };
struct ValueBinaryEmitter {
    address context;
    cfn<ValueDivisor,address,usize> ensures memory(read) divisor;
    cfn<void,address,u64> constant;
    cfn<usize,address,ValueBinaryStep> action;
};
extern "C" ValueBinaryOutcome expand_binary_value(ValueBinaryInput input,ValueBinaryEmitter emitter) on cpu
    requires nonzero(emitter.divisor)
    requires nonzero(emitter.constant) requires nonzero(emitter.action);


enum SourceBinaryAction:u32 {
    Identity=0; Handle=1; HandleLeft=2; HandleRight=3; DifferenceWithZero=4; Matrix=5;
    CastLeft=6; CastRight=7; IntegerDivisors=8; PendingDivisors=9;
    DeferredDivisors=10; MissingDivisors=11; Numeric=12;
};
enum SourceBinaryToken:u32 { Original=0; Xor=1; Or=2; };
struct SourceBinaryInput { Plan plan; u32 division; u32 left_literal; u32 right_literal; };
struct SourceBinaryEmitter {
    address context;
    cfn<u32,address,SourceBinaryAction,u32> action;
    cfn<u32,address,SourceBinaryToken> reenter;
};
extern "C" u32 lower_source_binary(SourceBinaryInput input,SourceBinaryEmitter emitter) on cpu
    requires nonzero(emitter.action) requires nonzero(emitter.reenter);


struct WordComponent { u32 scalar; u32 offset; };
struct WordConstants { u64 left; u64 right; u32 left_present; u32 right_present; };
struct WordInput { usize components; u32 offset; u32 target; };
enum WordOperation:u32 { ShiftRight=0; And=1; ShiftLeft=2; Or=3; };
enum WordAction:u32 {
    BeginComponent=0; Bitcast=1; Cast=2; CastKeepProof=3; Project=4; RightConstant=5;
    TakeJoined=6; Emit=7; Accumulate=8; TakeAccumulated=9; Zero=10; FinalComponent=11;
    NonzeroBytes=12; MarkNonzero=13;
};
struct WordStep { WordAction action; usize index; u32 scalar; WordOperation operation; u32 present; u64 bits; };
struct WordEmitter {
    address context;
    cfn<WordComponent,address,usize> ensures memory(read) component;
    cfn<WordConstants,address> ensures memory(read) known;
    cfn<u32,address,WordStep> action;
};
extern "C" void lower_variant_component(u32 source,u32 target,usize index,WordEmitter emitter) on cpu
    requires nonzero(emitter.action);
extern "C" void lower_variant_word(WordInput input,WordEmitter emitter) on cpu
    requires nonzero(emitter.component) requires nonzero(emitter.known) requires nonzero(emitter.action);


struct VariantInput { usize components; u32 offset; u32 payload; u32 unit; u32 scalar; u64 discriminant; };
enum VariantSide:u32 { Storage=0; Payload=1; Selected=2; };
struct VariantField { u32 scalar; u32 offset; };
struct VariantWord { u64 bits; u32 constant; };
struct VariantView { usize component; u32 present; };
enum VariantAction:u32 {
    InitializeBuild=0; Tag=1; StoreBuild=2; PayloadFacts=3; RetainBuild=4; StartActive=5;
    AddActive=6; Inactive=7; EndActive=8; InitializeRead=9; StoreRead=10; Borrow=11;
    FinishRead=12; ExpectedTag=13; CompareTag=14;
};
struct VariantStep { VariantAction action; usize component; usize other; u32 scalar; u32 offset; u32 known; u64 bits; };
struct VariantEmitter {
    address context;
    cfn<VariantField,address,VariantSide,usize> ensures memory(read) field;
    cfn<VariantWord,address,u32,u32> load;
    cfn<void,address,VariantSide> views;
    cfn<VariantView,address> next;
    cfn<u32,address,usize> ensures memory(read) active;
    cfn<void,address,VariantStep> action;
};
extern "C" void build_variant_value(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.field) requires nonzero(emitter.load) requires nonzero(emitter.views)
    requires nonzero(emitter.next) requires nonzero(emitter.active) requires nonzero(emitter.action);
extern "C" void read_variant_payload(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.field) requires nonzero(emitter.load) requires nonzero(emitter.views)
    requires nonzero(emitter.next) requires nonzero(emitter.action);
extern "C" void test_variant_tag(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.load) requires nonzero(emitter.action);

enum BuiltinValueKind:u32 {Other=0;FunctionAddress=1;UnsafeHandle=2;UnsafeAddress=3;AddressBits=4;Type=5;Bitcast=6;Math=7;Matrix=8;Geometry=9;Clamp=10;};
struct BuiltinValueCursor {u32 phase;BuiltinValueKind kind;};
struct BuiltinValueFacts {u32 present;u32 cpu;u64 count;u32 function;u32 low_known;u32 high_known;u32 low_uniform;u32 high_uniform;};
enum BuiltinValueNeed:u32 {Type=0;Bitcast=1;Math=2;Matrix=3;Geometry=4;Values=5;Empty=6;Unknown=7;Constructor=8;InvokeBitcast=9;InvokeMath=10;InvokeMatrix=11;InvokeGeometry=12;BadFunctionTarget=13;BadAddressTarget=14;BadFunctionCount=15;BadHandleCount=16;BadAddressCount=17;BadClampCount=18;Pop=19;FunctionKind=20;BadFunctionKind=21;FunctionToAddress=22;RequireU64=23;HandleLow=24;HandleHigh=25;HandlePackage=26;RequireAddress=27;RawToAddress=28;AddressToBits=29;ClampMax=30;ClampMin=31;Complete=32;};
struct BuiltinValueStep {BuiltinValueCursor cursor;BuiltinValueNeed need;u32 flags;};
extern "C" BuiltinValueCursor builtin_value_start(address bytes,u64 length) on cpu;
extern "C" BuiltinValueStep builtin_value_step(BuiltinValueCursor cursor,BuiltinValueFacts facts,address bytes,u64 length) on cpu;
struct FunctionFromAddressCursor {u32 phase;};
struct FunctionFromAddressFacts {u32 cpu;u32 explicit_type;u64 count;u32 function;u32 present;};
enum FunctionFromAddressNeed:u32 {BadTarget=0;BadArguments=1;Type=2;BadSignature=3;Argument=4;Empty=5;RequireAddress=6;Retype=7;Complete=8;};
struct FunctionFromAddressStep {FunctionFromAddressCursor cursor;FunctionFromAddressNeed need;};
extern "C" FunctionFromAddressStep function_from_address_step(FunctionFromAddressCursor cursor,FunctionFromAddressFacts facts) on cpu;

struct BuiltinCallCursor {u32 phase;CollectiveForm collective;usize index;};
struct BuiltinCallFacts {u32 present;u32 record;u32 in_function;usize count;};
enum BuiltinCallNeed:u32 {CFunction=0;ResultContext=1;Transfer=2;Println=3;TextureSample=4;Append=5;TileCollective=6;TilePublish=7;TileInput=8;Subgroup=9;SubgroupResult=10;RayQueryAny=11;UnsafeRead=12;Ordinal=13;IndexScope=14;Index=15;Unsupported=16;AtomicStore=17;Atomic=18;TileBarrier=19;RecordValues=20;RecordLookup=21;RecordExpression=22;AddressOf=23;Values=24;Argument=25;ArgumentValue=26;Empty=27;ArgumentsComplete=28;RayQueryClosest=29;};
struct BuiltinCallStep {BuiltinCallCursor cursor;BuiltinCallNeed need;AtomicBuiltin atomic;};
extern "C" BuiltinCallStep builtin_call_step(BuiltinCallCursor cursor,BuiltinCallFacts facts,address bytes,usize length) on cpu;

enum AtomicLocation:u32 {Invalid=0;Parameter=1;Data=2;Tile=3;Array=4;Reference=5;Application=6;};
struct AtomicTargetPlan {AtomicLocation location;u32 reference_effect;};
extern "C" AtomicTargetPlan atomic_target(u32 kind,u32 access,u32 indexed) on cpu;
extern "C" bool atomic_scalar_supported(u32 scalar) on cpu;
enum AtomicOrder:u32 {Unknown=0;Relaxed=1;Acquire=2;Release=3;AcquireRelease=4;};
extern "C" AtomicOrder source_atomic_order(u32 named,address bytes,usize length) on cpu;

enum AtomicArity:u32 {Valid=0;Store=1;Other=2;};
enum AtomicInputs:u32 {Load=0;Store=1;Update=2;Compare=3;};
enum AtomicUpdate:u32 {Unknown=0;Add=1;Sub=2;Exchange=3;Min=4;Max=5;And=6;Or=7;Xor=8;};
struct AtomicOperationPlan {AtomicArity arity;AtomicInputs inputs;AtomicUpdate update;u32 proof_value;u32 result;};
extern "C" AtomicOperationPlan atomic_operation_plan(AtomicBuiltin builtin,usize count) on cpu;

extern "C" SubgroupBuiltin source_subgroup_name(address bytes,usize length) on cpu;
struct SubgroupCursor {u32 phase;SubgroupResult result;u64 index;};
struct SubgroupFacts {u64 count;u64 components;u32 gpu;u32 present;};
enum SubgroupNeed:u32 {BadTarget=0;BadArity=1;Value=2;Argument=3;ArgumentType=4;Predicate=5;U32=6;Bool=7;Operand=8;Component=9;CompleteScalar=10;CompleteOperand=11;Empty=12;BadShape=13;BadBits=14;};
struct SubgroupStep {SubgroupCursor cursor;SubgroupNeed need;};
extern "C" SubgroupStep subgroup_step(SubgroupCursor cursor,SubgroupBuiltin builtin,SubgroupFacts facts,address ty,
 cfn<u32,address,SubgroupFact> fact) on cpu requires nonzero(fact);

enum MatrixControl:u32 {Cast=0;Select=1;Whole=2;Part=3;Release=4;OriginalType=5;TransposeBegin=6;ResultBegin=7;ResultPart=8;Scalar=9;Width=10;Reserve=11;};
struct MatrixCommand {MatrixControl need;u64 first;u64 second;};
struct MatrixHost {
 MatrixEmitter emitter;
 cfn<u64,address,MatrixCommand> action;
 cfn<MatrixIntrinsicInput,address> ensures memory(read) inspect;
 cfn<void,address,u32> transpose;
};
extern "C" void matrix_binary_value(Plan plan,MatrixHost host) on cpu
 requires nonzero(host.action) requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output);
extern "C" MatrixIntrinsicStatus matrix_intrinsic_value(MatrixBuiltin builtin,u64 count,MatrixHost host) on cpu
 requires nonzero(host.action) requires nonzero(host.inspect) requires nonzero(host.transpose)
 requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output) requires nonzero(host.emitter.constant);
