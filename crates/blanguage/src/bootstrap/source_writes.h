module bootstrap.source_writes;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.c_function;
import bootstrap.scalar_fold;
import bootstrap.proof_facts;

enum WritePath:u32 { Direct=0; WhenTrue=1; WhenFalse=2; Unknown=3; TrueMoves=4; FalseMoves=5; Range=6; Elements=7; Loop=8; };
enum Truth:u32 { Absent=0; Conditional=1; False=2; True=3; };
enum Capture:u32 { Discard=0; Control=1; Right=2; };
enum ExpressionAction:u32 { Finish=0; Visit=1; Bool=2; NameEligible=3; Name=4; Comparison=5; Negate=6; And=7; Or=8; Call=9; Resource=10; Move=11; };
struct ExpressionStep {
    u32 phase;
    ExpressionAction action;
    u64 next_argument;
    ExprRef child;
    Access access;
    WritePath path;
    Capture capture;
    bootstrap.ast_storage::Text name;
};
extern "C" ExpressionStep expression_step(SignatureNode source, u32 phase, u64 argument,
    Access access, u32 current, u32 loop_scope, Truth truth, u32 fact) on cpu;

enum StatementAction:u32 { Finish=0; Expression=1; Block=2; Declare=3; Let=4; Element=5; MemoryQuery=6; Memory=7; Position=8; WhileBounds=9; Drain=10; RangeBounds=11; BindRange=12; BindElement=13; BindParallel=14; BindArm=15; Unbind=16; Advance=17; };
struct StatementCursor { u64 index; u64 arm; u32 phase; };
struct StatementStep {
    StatementCursor cursor;
    StatementAction action;
    WritePath path;
    Access access;
    ExprRef value;
    Optional<ExprRef> end;
    Slice body;
    bootstrap.ast_storage::Text name;
    bootstrap.ast_storage::Text variant;
    Optional<TypeRef> annotation;
    u32 local;
};
extern "C" StatementStep statement_step(StorageView storage, Slice body, StatementCursor cursor,
    u32 current, Truth truth, u32 present) on cpu;

enum CallForm:u32 { Named=0; Specialized=1; Cooperative=2; Indirect=3; };
struct CallSyntax { CallForm form; bootstrap.ast_storage::Text name; Slice arguments; ExprRef callee; };
extern "C" CallSyntax call_syntax(SignatureNode source) on cpu;
enum CallResolution:u32 { Missing=0; Unique=1; Ambiguous=2; };
enum CallAction:u32 {
    Finish=0; BoundType=1; Local=2; Target=3; Function=4; BadSignature=5; Declared=6; Instance=7;
    MemoryContract=8; ReadOnly=9; Parameter=10; Contents=11; Position=12; External=13; Visit=14;
    Worker=15; LengthNumber=16; LengthName=17; Factory=18; FactoryEffects=19; Generator=20; Advance=21;
    BuiltinType=22; RecordType=23; ReadPlace=24;
};
struct CallCursor { u64 index; u64 parameter; u32 phase; u32 signature; Access default_access; };
struct CallFacts {
    u32 current;
    u32 bound_type;
    u32 builtin_type;
    u32 record;
    u32 typed;
    u32 function;
    u64 parameter_count;
    Access parameter_access;
    CallResolution resolution;
    SignatureNode declaration;
    u32 known_memory_write;
    u32 instantiated;
    u32 read_only;
    u32 contents;
    u32 empty;
    u32 initialized_length;
    SignatureNode length;
    u32 factory_owns;
};
struct CallStep {
    CallCursor cursor;
    CallAction action;
    ExprRef value;
    bootstrap.ast_storage::Text worker;
    Access access;
    u64 parameter;
    u32 contents;
    u32 local;
};
extern "C" CallStep call_step(SignatureNode source, CallSyntax call, CallCursor cursor, CallFacts facts) on cpu;

enum NumericKind:u32 { Missing=0; Unknown=1; Ordered=2; Assign=3; Reflect=4; Shift=5; };
struct NumericTransfer {
    NumericKind kind;
    u32 flags;
    bootstrap.scalar_fold::IntegerWide low;
    bootstrap.scalar_fold::IntegerWide high;
    bootstrap.scalar_fold::IntegerWide least;
    bootstrap.scalar_fold::IntegerWide most;
};
enum NumericProofAction:u32 { None=0; Left=1; Right=2; Join=3; Retain=4; Shift=5; Reflect=6; };
struct NumericCombination { NumericTransfer effect; NumericProofAction proof; };
struct NumericRange { u32 lower; u32 upper; };
struct NumericIterations { u32 present; u64 count; };
struct NumericRanges { u32 present; NumericRange body; NumericRange header; };
struct NumericRetention { u32 flags; NumericProofAction proof; };
struct NumericBounds { NumericRanges ranges; NumericRetention retention; };
enum NumericLimitUse:u32 { Repeat=0; Write=1; };
struct NumericWriteRange { u32 present; NumericRange body; };
extern "C" NumericTransfer numeric_shift(u32 amount, u32 subtract) on cpu;
extern "C" bool numeric_identity(NumericTransfer effect) on cpu;
extern "C" bool numeric_zero_delta(NumericTransfer effect) on cpu;
extern "C" NumericCombination numeric_then(NumericTransfer left, NumericTransfer right) on cpu;
extern "C" NumericCombination numeric_join(NumericTransfer left, NumericTransfer right) on cpu;
extern "C" NumericTransfer numeric_nested_order(NumericTransfer effect, NumericRange guard, NumericRange assigned) on cpu;
extern "C" NumericIterations numeric_loop_limit(NumericIterations limit, NumericTransfer effect,
    NumericRange input, NumericRange guard, NumericLimitUse consumer) on cpu;
extern "C" NumericBounds numeric_loop_bounds(NumericTransfer effect, NumericRange input,
    NumericRange guard, NumericIterations limit) on cpu;
extern "C" NumericWriteRange numeric_write_range(NumericTransfer effect, NumericRange input,
    NumericIterations limit) on cpu;

// Local slot records reuse the compiler's ordered tree storage.
extern "C" u32 has_loop_slot(address slots, usize slot) on cpu;
extern "C" void insert_loop_slot(inout OrderedTree slots, usize slot) on cpu;

enum LoopWriteKind:u32 { Move=0; Position=1; Contents=2; Memory=3; External=4; };
enum StorageWriteKind:u32 { Descendants=0; Frame=1; Bytes=2; };
struct LoopBytes { u64 begin; u64 end; };
struct StorageWrite { usize root; LoopBytes range; StorageWriteKind kind; };
struct LoopStorage { address data; usize count; usize capacity; };
extern "C" void drop_loop_storage(inout LoopStorage storage) on cpu;
struct ApplicationWriteSpan { address items; usize count; };

struct ApplicationWriteSlot {
    ApplicationWriteSpan sources;
    ApplicationWriteSpan words;
    usize width;
    u32 present;
};

struct ApplicationWriteHost {
    address context;
    cfn<ApplicationWriteSlot,address> next;
    cfn<void,address,address,usize,usize> forget;
};

extern "C" void forget_application_writes(ApplicationWriteSpan sources, ApplicationWriteSpan changed,
    ApplicationWriteHost host) on cpu requires nonzero(host.next) requires nonzero(host.forget);

struct LoopStorageSite { usize root; u32 descendants; u32 declared; };
struct LoopStoragePart { u32 present; u32 word; u32 width; };
struct LoopStorageHost {
    address context;
    cfn<LoopStorageSite,address,usize> ensures memory(read) site;
    cfn<u32,address,usize> start_parts;
    cfn<LoopStoragePart,address> next_part;
};
extern "C" void project_loop_storage(inout LoopStorage output, LoopStorageHost host, usize count, u32 constant_index, u32 index) on cpu
    requires nonzero(host.site) requires nonzero(host.start_parts) requires nonzero(host.next_part);
struct LoopRowsOutput { address context; cfn<void,address,usize,usize> append; };
struct LoopLayoutPart { u32 scalar; u32 word; };
struct LoopLayoutInput { address context; usize count; cfn<LoopLayoutPart,address,u32,usize> part; };
struct LoopRowInput { address values; usize count; };
struct LoopRowsInput { address context; usize count; cfn<LoopRowInput,address,usize> read; };
extern "C" void loop_field_rows(address indices, usize count, LoopRowsOutput output) on cpu
    requires nonzero(output.append);
extern "C" void loop_array_rows(u32 length, usize width, u32 exact, u32 index, LoopRowsOutput output) on cpu
    requires nonzero(output.append);
extern "C" void loop_layout_rows(LoopLayoutInput layout, u32 offset, LoopRowsOutput output) on cpu
    requires nonzero(layout.part) requires nonzero(output.append);
extern "C" u32 loop_layout_covers(LoopLayoutInput layout, u32 offset, LoopRowsInput rows) on cpu
    requires nonzero(layout.part) requires nonzero(rows.read);
enum LoopProjectionAction:u32 { Done=0; Memory=1; Position=2; };
struct LoopProjectionCursor { usize next; u32 unknown_storage; u32 external; };
struct LoopProjectionRequest { usize index; LoopProjectionAction action; };
struct LoopWriteInfo { LoopWriteKind kind; u32 address_write; u32 iterator; };
struct LoopContentsInfo { usize root; u32 found; u32 owns_resources; };
struct LoopProjectionHost {
    address context;
    cfn<LoopWriteInfo,address,usize> write;
    cfn<LoopContentsInfo,address,usize> ensures memory(read) contents;
};
extern "C" LoopProjectionRequest advance_loop_projection(inout LoopProjectionCursor cursor,
    inout LoopStorage storage, usize count, LoopProjectionHost host) on cpu
    requires nonzero(host.write) requires nonzero(host.contents);

enum LoopPosition:u32 { Missing=0; Local=1; Reference=2; Other=3; };
struct LoopMemoryCursor { usize next; address origin; u32 located; };
struct LoopMemoryOrigin { address source; u32 resource; u32 active; };
struct LoopMemoryOwner { address slots; address components; usize count; LoopPosition position; u32 present; };
struct LoopMemoryRequest { address origin; address resource; };
struct LoopMemoryHost {
    address context;
    cfn<LoopMemoryOrigin,address,usize> ensures memory(read) origin;
    cfn<address,address,u32> resource;
    cfn<LoopMemoryOwner,address> owner;
};
extern "C" LoopMemoryRequest advance_loop_memory(inout LoopMemoryCursor cursor, inout LoopProjectionCursor projection,
    inout OrderedTree locals, usize origins, LoopMemoryHost host, u32 resolved, u32 located) on cpu
    requires nonzero(host.origin) requires nonzero(host.resource) requires nonzero(host.owner);
extern "C" void record_loop_resource(inout LoopProjectionCursor cursor, u32 located) on cpu;
extern "C" void record_loop_position(inout LoopProjectionCursor cursor, LoopPosition position,
    u32 written, u32 has_binding, u32 direct) on cpu;
enum LoopElementWrite:u32 { Done=0; Bytes=1; Unknown=2; Contents=3; Position=4; };
struct LoopElementCursor { usize next; u32 raw; u32 deferred; };
struct LoopElementInfo { LoopWriteKind kind; u32 address_write; address memory; };
struct LoopElementRequest { usize index; LoopElementWrite action; address memory; };
struct LoopElementInput { address context; cfn<LoopElementInfo,address,usize> write; };
extern "C" LoopElementRequest advance_loop_elements(inout LoopElementCursor cursor, usize count,
    LoopElementInput input) on cpu requires nonzero(input.write);
struct WriteIndexRange { u32 low; u32 high; };
extern "C" WriteIndexRange write_index_range(u32 constant, u32 index) on cpu;

enum AddressElementKind:u32 { End=0; Ignore=1; Direct=2; External=3; };
struct AddressElementOrigin {
    address resource;
    address condition;
    address operand;
    AddressElementKind kind;
    u32 writable;
    u32 constant;
    u32 index;
};
struct AddressElementStep { AddressElementOrigin origin; WriteIndexRange range; };
struct AddressElementHost {
    address context;
    cfn<AddressElementOrigin,address> next;
    cfn<u32,address> possible;
};
extern "C" AddressElementStep advance_address_element(AddressElementHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible);

struct WriteComponentHost {
    address context;
    cfn<u32,address,usize> ensures memory(read) word;
    cfn<u32,address,usize> written;
    cfn<void,address,usize> emit;
};
extern "C" void select_write_components(usize count, address words, usize word_count, u32 memory,
    WriteComponentHost host) on cpu
    requires nonzero(host.word) requires nonzero(host.written) requires nonzero(host.emit);

enum LoopResourceBorrow:u32 { Free=0; Held=1; Check=2; };
enum LoopRebind:u32 { Keep=0; Borrow=1; Forget=2; };
struct LoopRebindInput { address context; cfn<bootstrap.c_function::Text,address,usize> ensures memory(read) target; };
extern "C" LoopRebind select_loop_rebind(LoopResourceBorrow borrowed, bootstrap.c_function::Text name,
    usize count, LoopRebindInput input) on cpu requires nonzero(input.target);
enum LoopComponentWrite:u32 { Done=0; All=1; Memory=2; OutsideElement=3; Contents=4; Position=5; Inspect=6; };
enum LoopComponentPhase:u32 { Begin=0; Scan=1; Inspect=2; };
struct LoopComponentCursor { usize next; LoopComponentPhase phase; };
struct LoopComponentOwner { u32 conditional; u32 owned; u32 unsigned_scalar; LoopPosition position; u32 cursor; };
struct LoopComponentRequest { usize index; LoopComponentWrite action; };
struct LoopComponentInput { address context; cfn<LoopWriteKind,address,usize> kind; };
extern "C" LoopComponentRequest advance_loop_components(inout LoopComponentCursor cursor,
    read LoopComponentOwner owner, usize count, LoopComponentInput writes, u32 same_element) on cpu
    requires nonzero(writes.kind);
struct ElementOriginSource { address identity; usize component; u32 element; };
struct ElementOriginHost {
    address context;
    cfn<void,address,usize> row;
    cfn<ElementOriginSource,address> next;
    cfn<void,address,address,usize,u32> keep;
    cfn<void,address,usize> discard;
};
extern "C" void bind_element_origins(address registers, usize width, address writes, usize count,
    ElementOriginHost host) on cpu
    requires nonzero(host.row) requires nonzero(host.next) requires nonzero(host.keep) requires nonzero(host.discard);

struct LoopProofHost {
    address context;
    cfn<void,address> deferred;
    cfn<void,address> external;
    cfn<void,address,u32> forget;
};
struct LoopProofWords { address context; usize count; cfn<u32,address,usize> ensures memory(read) word; };
struct LoopProofMetadata { address context; usize count; cfn<LoopBytes,address,usize> ensures memory(read) range; };
struct LoopProofField { u32 word; u32 present; };
struct LoopProofFields { address context; usize count; cfn<LoopProofField,address,usize> ensures memory(read) field; };
struct LoopProofOutput { address context; cfn<void,address,usize> apply; };
extern "C" void apply_loop_proof(u32 raw, u32 deferred, u32 scoped, u32 entry,
    usize count, LoopProofHost host) on cpu
    requires nonzero(host.deferred) requires nonzero(host.external) requires nonzero(host.forget);
extern "C" void loop_deferred_components(LoopProofWords layout, LoopProofMetadata metadata, LoopProofOutput output) on cpu
    requires nonzero(layout.word) requires nonzero(metadata.range) requires nonzero(output.apply);
extern "C" void loop_external_components(address selected, usize count, LoopProofWords layout,
    LoopProofFields fields, LoopProofOutput output) on cpu
    requires nonzero(layout.word) requires nonzero(fields.field) requires nonzero(output.apply);
extern "C" void loop_local_inputs(address selected, usize count, address slots, read OrderedTree locals,
    LoopProofOutput output) on cpu requires nonzero(output.apply);

extern "C" bool numeric_contains_expression(SignatureNode root, SignatureNode selected) on cpu;
extern "C" bool numeric_contains_statement(SignatureNode root, SignatureNode selected) on cpu;
extern "C" bool numeric_loop_control(StorageView storage, Slice body, u32 seek) on cpu;

enum NumericPathAction:u32 { Next=0; Stop=1; Expression=2; Target=3; Assignment=4; Declare=5; Let=6;
    Condition=7; Yes=8; No=9; Arm=10; Reenter=11; Nested=12; NestedPoint=13; ObserveLoop=14; Finish=15; };
struct NumericPathCursor { u64 index; u64 arm; u32 phase; };
struct NumericPathStep {
    NumericPathCursor cursor;
    NumericPathAction action;
    StmtRef statement;
    ExprRef value;
    Slice body;
    Optional<bootstrap.ast_storage::Text> binding;
    bootstrap.ast_storage::Text variant;
    Optional<TypeRef> annotation;
    u32 local;
};
extern "C" NumericPathStep numeric_path_step(StorageView storage, Slice block, NumericPathCursor cursor,
    Truth truth, u32 reaches, Optional<SignatureNode> point) on cpu;

enum NumericRhsAction:u32 { Unknown=0; Preserve=1; Relative=2; Shift=3; Subtract=4; Reflect=5; Value=6; Resize=7; Length=8; };
struct NumericRhsStep { u32 phase; NumericRhsAction action; ExprRef value; };
extern "C" NumericRhsStep numeric_rhs_step(SignatureNode source, u32 phase, u32 accepted, u32 length, u32 same_name) on cpu;

enum ElementWriteTerm:u32 { Parents=0; Index=1; Unknown=2; When=3; };
enum ElementWriteCoverage:u32 { Partial=0; Whole=1; Singleton=2; };

extern "C" ElementWriteCoverage begin_element_write(u32 unique, u32 exact, u32 whole, u32 singleton,
    address index, address when, address context, cfn<void,address,ElementWriteTerm,address> select) on cpu
    requires nonzero(select);
enum ElementCoverageTerm:u32 { Length=0; When=1; };

extern "C" u32 finish_element_write(ElementWriteCoverage coverage, address one, address when, address context,
    cfn<void,address,ElementCoverageTerm,address> include, cfn<u32,address> complete) on cpu
    requires nonzero(include) requires nonzero(complete);

enum DatasetModelAction:u32 { Replace=0; Project=1; Merge=2; };
struct DatasetModelWrite { DatasetModelAction action; u32 precise; };
enum ApplicationPrefixNeed:u32 {
    Start=0; Binding=1; Resource=2; Scope=3; Descend=4; Publish=5; Commit=6; Complete=7;
};

struct ApplicationPrefixCursor {
    usize binding;
    usize resource;
    usize scope;
    usize parent;
    ApplicationPrefixNeed need;
    DatasetModelAction action;
};

struct ApplicationPrefixFacts {
    usize bindings;
    usize resources;
    usize scopes;
    usize parents;
    u32 exact;
    u32 minimum;
    u32 maximum;
};

extern "C" ApplicationPrefixCursor application_prefix_step(ApplicationPrefixCursor previous,
    ApplicationPrefixFacts facts) on cpu;

extern "C" DatasetModelWrite dataset_model_write(usize scopes, u32 exact, usize projected) on cpu;
extern "C" DatasetModelAction limit_dataset_model_write(DatasetModelAction action, u32 minimum, u32 maximum) on cpu;
