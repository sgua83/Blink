module bootstrap.source_writes;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.c_function;
import bootstrap.integer_ranges;
import bootstrap.names;
import bootstrap.ordered_tree;
import bootstrap.ownership_projection;
import bootstrap.condition_evaluation;
import bootstrap.source_call;
import bootstrap.generic_bindings;
import bootstrap.numeric_literal;

enum WritePath:u32 { Direct=0; WhenTrue=1; WhenFalse=2; Unknown=3; TrueMoves=4; FalseMoves=5; Range=6; Elements=7; Loop=8; };
enum Truth:u32 { Absent=0; Conditional=1; False=2; True=3; };
enum Capture:u32 { Discard=0; Control=1; Right=2; };
enum ExpressionAction:u32 { Finish=0; Visit=1; Name=2; Comparison=3; Call=4; Resource=5; Move=6; };
struct ExpressionCursor {
    u32 phase; u64 argument; Capture capture;
    EvaluatedCondition control; EvaluatedCondition right;
};
struct ExpressionStep {
    ExpressionAction action;
    ExprRef child;
    Access access;
    WritePath path;
    EvaluatedCondition condition;
};
struct ExpressionBindings { address uses; cfn<u32,address,NameBytes> ensures memory(read) mutable_name; };
enum SnapshotNeed:u32 {
    Place=0; Value=1; Ordinal=2; Initializer=3; DatasetLength=4; AddressOf=5; Position=6;
    AddressMember=7; AddressElement=8; Number=9; Boolean=10; Comparison=11; Literal=12; Missing=13;
};
enum WriteComparisonKind:u32 { Ordered=0; Equality=1; };
struct WriteComparison { WriteComparisonKind kind; u32 reverse; u32 strict; u32 negate; };
struct SnapshotSource {
    SnapshotNeed need;
    u32 value;
    usize limit;
    ExprRef query;
    ExprRef peer;
    bootstrap.ast_storage::Text text;
    Slice types;
    WriteComparison comparison;
};
extern "C" SnapshotSource snapshot_source(SignatureNode source,EffectBindingTable locals,BindingView bindings,
    NameBytes ordinal,ExpressionBindings uses) on cpu requires nonzero(uses.mutable_name);
enum SnapshotRootKind:u32 { Missing=0; Current=1; Element=2; };
struct SnapshotRoot { SnapshotRootKind kind; NameBytes name; NameBytes element; };
extern "C" SnapshotRoot snapshot_root(bootstrap.ownership_projection::Source source,EffectBindingTable locals) on cpu;
extern "C" EvaluatedCondition write_boolean(address left,address right,u32 any) on cpu;
extern "C" ExpressionStep expression_step(SignatureNode source,inout ExpressionCursor cursor,
    Access access,ExpressionBindings bindings,u32 loop_scope,EvaluatedCondition previous,u32 fact)
    on cpu requires nonzero(bindings.mutable_name);
extern "C" void release_write_condition(read EvaluatedCondition value) on cpu;
extern "C" void restrict_write_position(inout EvaluatedCondition previous,EvaluatedCondition condition) on cpu;
extern "C" void restrict_write_path(WritePath path,inout EvaluatedCondition previous,address predicate) on cpu;

enum StatementAction:u32 { Finish=0; Expression=1; Block=2; MemoryQuery=3; Memory=4; Position=5; WhileBounds=6; Drain=7; Range=8; };
enum StatementFeedback:u32 { Discard=0; Branch=1; Range=2; Routed=3; };
struct StatementCursor {
    u64 index; u64 arm; u32 phase; StatementFeedback feedback;
    EvaluatedCondition condition; EvaluatedCondition range;
};
struct StatementStep {
    StatementAction action;
    WritePath path;
    Access access;
    ExprRef value;
    Slice body;
    bootstrap.ast_storage::Text name;
    u32 local;
    WriteComparison comparison;
};
struct LoopStorage { address data; usize count; usize capacity; };
struct DeferredWrites { LoopStorage storage; usize next; };
extern "C" address append_deferred_write(inout DeferredWrites writes,usize width) on cpu requires nonzero(width);
extern "C" address take_deferred_write(inout DeferredWrites writes,usize width) on cpu;
extern "C" void drop_deferred_writes(inout DeferredWrites writes,usize width,cfn<void,address> release) on cpu
    requires nonzero(release);
extern "C" void parallel_effect_binding(inout LoopStorage rows,SignatureNode domain,bootstrap.ast_storage::Text name) on cpu;
extern "C" LoopStorage copy_effect_bindings(EffectBindingTable table) on cpu;
extern "C" StatementStep statement_step(StorageView storage,Slice body,inout StatementCursor cursor,
    u32 current,EvaluatedCondition previous,u32 present,inout LoopStorage locals,usize outer) on cpu;

enum CallAction:u32 {
    Finish=0; Local=1; Target=2; BadSignature=3; Instance=4;
    ReadOnly=5; Contents=6; Position=7; External=8; Visit=9;
    LengthProblem=10; Factory=11; FactoryEffects=12; Generator=13; ReadPlace=14;
};
struct IndirectSignature { address function; u64 parameters; u32 typed; u32 writes_memory; };
struct EffectCallHost {
    address context;
    EffectDeclarationHost names;
    BindingView bindings;
    cfn<Access,address,u64> ensures memory(read) parameter;
    EffectBindingTable locals;
    ExpressionBindings uses;
    address current;
    cfn<u32,address,NameBytes> ensures memory(read) empty_extent;
};
enum WriteCallForm:u32 { Named=0; Specialized=1; Cooperative=2; Indirect=3; };
struct WriteCallSource {
    WriteCallForm form;
    bootstrap.ast_storage::Text text;
    Optional<Slice> types;
    Slice arguments;
    ExprRef callee;
};
struct CallCursor {
    u64 index; u64 parameter; u32 phase; u32 signature; Access default_access;
    SignatureNode declaration;
    WriteCallSource syntax;
    u32 instantiated;
    u32 read_only;
};
struct CallStep {
    CallAction action;
    ExprRef value;
    NameBytes name;
    Span span;
    Literal literal;
    Optional<Slice> types;
    Slice arguments;
    Access access;
    u32 contents;
    u32 local;
};
extern "C" u32 can_close_factory_effect(SignatureNode declaration) on cpu;
extern "C" CallCursor start_call(SignatureNode source) on cpu;
extern "C" CallStep call_step(SignatureNode source,inout CallCursor cursor,u32 previous,
    IndirectSignature signature, EffectCallHost host) on cpu
    requires nonzero(host.names.declared_type) requires nonzero(host.names.function)
    requires nonzero(host.parameter) requires nonzero(host.uses.mutable_name) requires nonzero(host.empty_extent);

enum NumericKind:u32 { Missing=0; Unknown=1; Ordered=2; Assign=3; Reflect=4; Shift=5; };
struct NumericTransfer {
    NumericKind kind;
    u32 flags;
    bootstrap.integer_ranges::IntegerWide low;
    bootstrap.integer_ranges::IntegerWide high;
    bootstrap.integer_ranges::IntegerWide least;
    bootstrap.integer_ranges::IntegerWide most;
};
enum NumericProofAction:u32 { None=0; Left=1; Right=2; Join=3; Retain=4; Shift=5; Reflect=6; };
struct NumericCombination { NumericTransfer effect; NumericProofAction proof; };
struct NumericRange { u32 lower; u32 upper; };
struct NumericIterations { u32 present; u64 count; };
struct NumericRanges { u32 present; NumericRange body; NumericRange header; };
struct NumericRetention { u32 flags; NumericProofAction proof; };
struct NumericBounds { NumericRanges ranges; NumericRetention retention; };
enum NumericLimitUse:u32 { Repeat=0; Write=1; };
enum NumericCandidateKind:u32 { Finish=0; Local=1; Ambient=2; };
struct NumericCandidate {
    NumericCandidateKind kind;
    usize index;
    NameBytes name;
    address owner;
    ExprRef initializer;
    Slice prefix;
};
struct NumericAmbient { u32 present; NameBytes name; address owner; u32 ordinal; u32 located; };
struct NumericCandidateHost {
    EffectBindingTable locals;
    address environment;
    cfn<NumericAmbient,address> ambient;
};
struct NumericWriteBound { NameBytes name; NumericTransfer transfer; NumericRange input; };
struct NumericWriteSet { LoopStorage rows; NumericIterations limit; };
enum NumericPreparationNeed:u32 { Next=0; Type=1; Initializer=2; Entry=3; Before=4; Guard=5; Body=6; Complete=7; };
struct NumericPreparation {
    usize next;
    NumericPreparationNeed need;
    NumericCandidate candidate;
    NumericRange input;
    NumericRange guard;
};
struct NumericPreparationResult { u32 present; NumericTransfer transfer; NumericRange range; };
extern "C" NumericPreparationNeed prepare_numeric_write(inout NumericPreparation cursor,inout NumericWriteSet writes,
    read NumericPreparationResult result,u32 ambient_live,NumericCandidateHost host) on cpu
    requires nonzero(host.ambient);
enum NumericWriteSelectionKind:u32 { None=0; Never=1; Guard=2; Range=3; };
struct NumericWriteSelection { NumericWriteSelectionKind kind; NumericRange range; };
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
extern "C" NumericWriteSelection numeric_write_selection(read NumericWriteSet writes,
    bootstrap.c_function::Text name, address guard) on cpu;
extern "C" EvaluatedCondition numeric_write_condition(NumericWriteSelection selection, address guard,
    NumericTransfer observed) on cpu;

// Local slot records reuse the compiler's ordered tree storage.
extern "C" u32 has_loop_slot(address slots, usize slot) on cpu;
extern "C" void insert_loop_slot(inout OrderedTree slots, usize slot) on cpu;

enum LoopWriteKind:u32 { Move=0; Position=1; Contents=2; Memory=3; External=4; };
enum StorageWriteKind:u32 { Descendants=0; Frame=1; Bytes=2; };
struct LoopBytes { u64 begin; u64 end; };
struct StorageWrite { usize root; LoopBytes range; StorageWriteKind kind; };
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

enum NumericPathAction:u32 { Next=0; Stop=1; Expression=2; Target=3; Assignment=4; Condition=5;
    Yes=6; No=7; Arm=8; Reenter=9; Nested=10; NestedPoint=11; ObserveLoop=12; Finish=13; };
struct NumericPathCursor { u64 index; u64 arm; u32 phase; u32 child_binding; };
struct NumericPathStep {
    NumericPathCursor cursor;
    NumericPathAction action;
    StmtRef statement;
    ExprRef value;
    Slice body;
    u32 observe;
};
extern "C" NumericPathStep numeric_path_step(StorageView storage, Slice block, NumericPathCursor cursor,
    Truth truth, u32 reaches, Optional<SignatureNode> point,inout LoopStorage locals,usize outer) on cpu;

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
enum DatasetWriteNeed:u32 {
    Start=0; Binding=1; Resource=2; Scope=3; Descend=4; Publish=5; Commit=6; Complete=7; Discard=8;
};

struct DatasetWriteCursor {
    usize binding;
    usize resource;
    usize scope;
    usize parent;
    DatasetWriteNeed need;
    DatasetModelAction action;
    u32 precise;
};

struct DatasetWriteFacts {
    usize bindings;
    usize resources;
    usize scopes;
    usize parents;
    usize projected;
    u32 exact;
    u32 minimum;
    u32 maximum;
    u32 present;
};

extern "C" DatasetWriteCursor application_dataset_write_step(DatasetWriteCursor previous,
    DatasetWriteFacts facts) on cpu;

struct WriteRoute {
    address parent;
    WritePath path;
    address predicate;
    address range;
    NameBytes name;
    ExprRef operand;
    address source;
};
enum RouteAction:u32 { Done=0; Range=1; Element=2; };
struct RoutePosition { RouteAction action; address route; };
extern "C" void route_move(inout EvaluatedCondition when,address next) on cpu;
extern "C" RoutePosition route_position(inout address next,address condition,
    bootstrap.ownership_projection::Source source) on cpu;
extern "C" Optional<NameBytes> dataset_write_index(SignatureNode expression,u32 dataset,NameBytes selected) on cpu;
