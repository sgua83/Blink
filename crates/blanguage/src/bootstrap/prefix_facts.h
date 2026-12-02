module bootstrap.prefix_facts;
import codec.scalar_ranges;
import codec.builtin_type;
import codec.type_layout;
import bootstrap.type_layout;
import bootstrap.call_arguments;
import bootstrap.condition_graph;
import bootstrap.common_facts;
import bootstrap.proof_origins;

struct PrefixRow {
    u64 domain;
    u64 counter;
    u32 start;
    u32 bytes;
    u32 word;
    u32 projected;
};

struct ContractBuffer { address value; u64 binding; u32 single; u32 readable; };
enum BindProblem:u32 { None=0; Domain=1; Counter=2; CounterField=3; CounterType=4; CounterShape=5; CounterAccess=6; UnsupportedContract=7; Unproved=8; };
struct BoundPrefix { PrefixRow row; BindProblem problem; };
struct BindHost {
    PathHost paths;
    cfn<ContractBuffer,address,Text> ensures memory(read) buffer;
    cfn<u32,address> ensures memory(read) counter_type;
};
extern "C" BoundPrefix bind_prefix(Text data, Text count, Text counter_path, u32 requires_access,
    address context, BindHost host) on cpu
    requires nonzero(host.buffer) requires nonzero(host.counter_type)
    requires nonzero(host.paths.fields.types.inspect) requires nonzero(host.paths.fields.part)
    requires nonzero(host.paths.entry) requires nonzero(host.paths.tag);

enum CallBindingKind:u32 { Missing=0; Domain=1; Application=2; };
struct CallLayout {
    CallBindingKind kind;
    address value;
    address application;
    u64 binding;
    u32 offset;
    u32 bytes;
    u32 readable_count;
};
enum CounterProjection:u32 { Length=0; Swizzle=1; };
enum CallPrefixKind:u32 { Missing=0; Alias=1; InvalidCounter=2; Member=3; Domain=4; Application=5; };
enum CounterMemberIssue:u32 { Missing=0; Variant=1; HiddenView=2; UnknownComponent=6; ComponentBounds=7; };
struct CallPrefix {
    PrefixRow row;
    address application;
    address member_type;
    Text member_name;
    CallPrefixKind kind;
    CounterMemberIssue issue;
};
struct CallPrefixHost {
    MemberHost members;
    cfn<CallLayout,address,Text> ensures memory(read) layout;
    cfn<u32,address,u32> ensures memory(read) component_offset;
    cfn<address,address,address,CounterProjection,u32> materialize;
    cfn<u32,address> ensures memory(read) counter_type;
};
extern "C" CallPrefix bind_call_prefix(Text domain, Text count, Text field, address context, CallPrefixHost host) on cpu
    requires nonzero(host.layout) requires nonzero(host.component_offset)
    requires nonzero(host.materialize) requires nonzero(host.counter_type)
    requires nonzero(host.members.inspect) requires nonzero(host.members.entry)
    requires nonzero(host.members.swizzle_width);

extern "C" address push_scope(address parent, u64 outputs, address rows, u64 count,
    cfn<PrefixRow,address,u64> read_row) on cpu requires nonzero(read_row);
extern "C" address pop_scope(address scope) on cpu;
extern "C" void release_scopes(address scope) on cpu;
extern "C" void grant(address scope, PrefixRow row) on cpu;
extern "C" void invalidate(address scope, u64 binding, u32 start, u32 end) on cpu;
extern "C" u64 outputs_start(address scope) on cpu;
extern "C" u32 holds(address scope, PrefixRow required, u32 domain_bytes) on cpu;
extern "C" void collect_relations(address scope, address output, cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(emit);

struct CoverageBorrow {
    BorrowEdgeGroup sources;
    BorrowEdgeGroup inputs;
    BorrowEdgeGroup calls;
    u32 empty;
};

enum CoverageKind:u32 { Excluded=0; Root=1; Projection=2; };
struct CoverageSource { address parent; address fields; usize count; CoverageKind kind; };
struct CoverageHost {
    cfn<CoverageBorrow,address> borrow_edges;
    cfn<CoverageSource,address> source;
    cfn<u32,address,address> same_source;
    cfn<i32,address,address> input_order;
    cfn<i32,address,address> call_order;
    cfn<address> unconditional;
    cfn<u32,address,address,address> implied;
};

extern "C" u32 covers_application(address known, address required, address path, CoverageHost host) on cpu
    requires nonzero(host.borrow_edges) requires nonzero(host.source) requires nonzero(host.same_source)
    requires nonzero(host.input_order) requires nonzero(host.call_order)
    requires nonzero(host.unconditional) requires nonzero(host.implied);

struct PrefixWrite { u32 start; u32 end; u32 present; };

extern "C" u32 proves_domain(address scope, address rows, u64 count, cfn<PrefixRow,address,u64> read_row,
    PrefixRow required, u32 domain_bytes, address writes, cfn<PrefixWrite,address> next_write) on cpu
    requires nonzero(read_row) requires nonzero(next_write);

struct PrefixFieldTree { address owner; usize stride; usize value; };
struct PrefixFieldSpot { address row; u32 inserted; };

extern "C" PrefixFieldSpot prefix_field_at(PrefixFieldTree tree, u32 word, u32 create) on cpu
    requires nonzero(tree.stride);
extern "C" void clear_prefix_fields(PrefixFieldTree fields,cfn<void,address> drop) on cpu
    requires nonzero(drop);
extern "C" void invalidate_prefix_fields(PrefixFieldTree tree, address written, usize count,
    address layout, cfn<u32,address,usize> word, cfn<void,address> drop) on cpu
    requires nonzero(tree.stride) requires nonzero(word) requires nonzero(drop);

extern "C" void join_prefix_fields(PrefixFieldTree left, PrefixFieldTree right, address output, address choice,
    cfn<void,address,u32,address,address,address> emit) on cpu requires nonzero(emit);

extern "C" void common_prefix_borrow(BorrowOutputShape output, BorrowOutputShape left, BorrowOutputShape right,
    BorrowOutputKey sources, BorrowOutputKey inputs, BorrowOutputKey calls, cfn<u32,address> possible) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride) requires nonzero(output.calls.stride)
    requires nonzero(sources.compare) requires nonzero(inputs.compare) requires nonzero(calls.compare)
    requires nonzero(sources.key) requires nonzero(inputs.key) requires nonzero(calls.key)
    requires nonzero(possible);

struct CapturedLayout { address ty; PrefixFieldTree facts; u32 base; u32 readable_single; };
struct CapturedType { usize fields; u32 bytes; };
struct CapturedField { address ty; u32 offset; };
struct CapturedRegion { u64 domain; address ty; u32 start; u32 projected; };
struct CapturedVisit { CapturedRegion region; address counters; usize count; address rows; };
struct CapturedHost {
    cfn<CapturedLayout,address,usize> capture;
    cfn<CapturedType,address> type_layout;
    cfn<CapturedField,address,usize> field;
    cfn<u32,address> counter_type;
    cfn<void,address,address,usize,CapturedVisit> project;
    cfn<void,address,PrefixRow> emit;
};

extern "C" void collect_captured_prefixes(address context, usize count, CapturedHost host) on cpu
    requires nonzero(host.capture) requires nonzero(host.type_layout) requires nonzero(host.field)
    requires nonzero(host.counter_type)
    requires nonzero(host.project) requires nonzero(host.emit);

extern "C" void collect_captured_region(address context, address resource, address path, CapturedVisit visit,
    CapturedHost host, CoverageHost coverage) on cpu
    requires nonzero(host.type_layout) requires nonzero(host.field) requires nonzero(host.project) requires nonzero(host.emit)
    requires nonzero(coverage.borrow_edges) requires nonzero(coverage.source) requires nonzero(coverage.same_source)
    requires nonzero(coverage.input_order) requires nonzero(coverage.call_order)
    requires nonzero(coverage.unconditional) requires nonzero(coverage.implied);

struct PrefixPublicationBatch { address output; u32 base; };

struct PrefixPublicationHost {
    cfn<PrefixPublicationBatch,address,u64> begin;
    cfn<void,address,u64,u32> emit;
};

extern "C" void group_prefix_publications(address rows, usize count, usize bindings,
    cfn<PrefixRow,address,u64> read_row, address context, PrefixPublicationHost host) on cpu
    requires nonzero(read_row) requires nonzero(host.begin) requires nonzero(host.emit);

enum PrefixDeclarationMode:u32 { Require=0; BindEnsure=1; ProveInline=2; };
enum PrefixPredicate:u32 { Prefix=0; SameLength=1; Index=2; Range=3; Nonzero=4; Other=5; };
struct PrefixDeclaration { Text data; Text count; Text field; u32 kind; PrefixPredicate predicate; };
struct PrefixDeclarationProblem { u64 index; BindProblem problem; };
struct PrefixDeclarationHost {
    BindHost bind;
    cfn<PrefixDeclaration,address,u64> read;
    cfn<u32,address,u64> bytes;
    cfn<void,address,PrefixRow> emit;
    cfn<void,address,address,PrefixRow,u64> emit_bound;
};

extern "C" PrefixDeclarationProblem select_prefix_declarations(address rows, u64 count, PrefixDeclarationMode mode,
    address binding, address layouts, address scope, address relations, address bound, PrefixDeclarationHost host) on cpu
    requires nonzero(host.bind.buffer) requires nonzero(host.bind.counter_type)
    requires nonzero(host.bind.paths.fields.types.inspect) requires nonzero(host.bind.paths.fields.part)
    requires nonzero(host.bind.paths.entry) requires nonzero(host.bind.paths.tag)
    requires nonzero(host.read) requires nonzero(host.bytes) requires nonzero(host.emit) requires nonzero(host.emit_bound);

extern "C" PrefixDeclarationProblem prove_bound_prefixes(address rows, u64 count, address layouts, address scope,
    address output, cfn<PrefixRow,address,u64> read_row, cfn<u32,address,u64> bytes,
    cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(read_row) requires nonzero(bytes) requires nonzero(emit);

enum ElementDeclarationState:u32 {
    End=0; Ready=1; Output=2; Path=3; Resource=4; Access=5;
    Member=6; IndexType=7; IndexTarget=8;
};

struct ElementDeclaration {
    u64 index;
    u64 binding;
    u64 target;
    ElementDeclarationState state;
};

struct ElementDataset { u64 binding; u32 found; u32 readable; };
struct ElementType { u64 components; u32 numeric; };

struct ElementDeclarationHost {
    cfn<PrefixDeclaration,address,u64> read;
    cfn<ElementDataset,address,Text,u32> dataset;
    cfn<u32,address,Text,u64> member;
    cfn<ElementType,address> selected;
    cfn<u32,address,u64> component_u32;
};

extern "C" ElementDeclaration bind_element_declaration(address rows, u64 count, u64 first,
    address context, ElementDeclarationHost host) on cpu
    requires nonzero(host.read) requires nonzero(host.dataset) requires nonzero(host.member)
    requires nonzero(host.selected) requires nonzero(host.component_u32);

struct ElementOrderHost {
    cfn<bool,address,address,address> before;
    cfn<void,address,u64,u64> swap;
};

extern "C" u64 order_element_requirements(address facts,u64 count,ElementOrderHost host) on cpu
    requires nonzero(host.before) requires nonzero(host.swap);

extern "C" PrefixFieldSpot element_proof_slot(PrefixFieldTree tree,u64 binding,u32 create) on cpu requires nonzero(tree.stride);
extern "C" void drop_element_proofs(PrefixFieldTree fields,cfn<void,address> drop) on cpu requires nonzero(drop);
extern "C" void visit_element_proofs(PrefixFieldTree fields,address context,cfn<void,address,u64,address> visit) on cpu
    requires nonzero(visit);

struct ElementComponentSpan { u32 word; u32 bytes; };
struct ElementWriteSpan { u32 first; u32 last; };
struct ElementContractField { ElementComponentSpan span; address scalar; };
struct ElementContractBuffer { address layout; usize width; u32 empty; u32 count; };
struct ElementContractFact { usize binding; u32 word; u32 index; usize target; address scalar; BitPattern known; address ranges; usize count; };
struct ElementProofView { address ranges; usize count; address domains; u32 nonzero; };
struct ElementContractInput {
    address environment;
    cfn<ElementContractFact,address,usize> requirement;
    cfn<ElementContractBuffer,address,usize> buffer;
    cfn<ElementContractField,address,usize> field;
    cfn<BitRange,address,usize> range;
};
struct ElementProofWrite {
    cfn<void,address> initialize;
    cfn<address,address,usize> range_slot;
    cfn<address,address,usize> domain_slot;
    cfn<void,address,usize> nonzero;
};
struct ElementProofRead {
    cfn<ElementProofView,address,usize> component;
    cfn<u32,address,usize,usize> same_length;
};
struct ElementContractOutput {
    address context;
    address writes;
    cfn<PrefixWrite,address> next;
    cfn<void,address,ElementContractFact> emit;
};
extern "C" void assume_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input,ElementProofWrite write) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range) requires nonzero(write.initialize) requires nonzero(write.range_slot)
    requires nonzero(write.domain_slot) requires nonzero(write.nonzero);
extern "C" u32 prove_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input,ElementProofRead read) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range) requires nonzero(read.component) requires nonzero(read.same_length);
extern "C" void emit_element_contracts(address proof,usize binding,ElementContractBuffer layout,u32 indices,
    cfn<ElementContractField,address,usize> field,cfn<ElementProofView,address,usize> component,
    ElementContractOutput output) on cpu
    requires nonzero(field) requires nonzero(component) requires nonzero(output.next)
    requires nonzero(output.emit);
extern "C" u32 proof_element_covers(ElementProofView proof,address scalar,BitPattern known,RangeInput required) on cpu
    requires nonzero(required.get);
extern "C" void restrict_element_proof(address slot,RangeInput requirement) on cpu requires nonzero(requirement.get);

struct ApplicationElementSource { address layout; u32 root_offset; u32 empty; };
struct ApplicationElementStep { usize next; usize binding; usize component; u32 present; };
struct ApplicationElementInput {
    address data;
    cfn<ApplicationElementSource,address,usize> source;
    cfn<ElementContractField,address,usize> field;
    cfn<ElementContractFact,address,usize> requirement;
};

extern "C" ApplicationElementStep next_application_element_requirement(address requirements,usize count,usize start,
    ApplicationElementInput input) on cpu
    requires nonzero(input.source) requires nonzero(input.field) requires nonzero(input.requirement);

extern "C" u32 prove_application_element(address requirements,usize at,ElementProofView proof,
    cfn<ElementContractFact,address,usize> requirement,cfn<BitRange,address,usize> range,
    address context,cfn<u32,address,usize> index) on cpu
    requires nonzero(requirement) requires nonzero(range) requires nonzero(index);

extern "C" void proof_element_ranges(ElementProofView proof,address scalar,address output) on cpu;
extern "C" BitRange proof_element_hull(ElementProofView proof,address scalar) on cpu;

struct ElementProjectionSlots { address ranges; address domains; };
struct ElementTarget { address ranges; usize count; address domains; };
struct ElementProjectionHost {
    address context;
    cfn<ElementTarget,address,usize> target;
    cfn<ElementProjectionSlots,address,usize,usize> prepare;
    cfn<void,address,usize> nonzero;
};
extern "C" void project_element_domains(address proof,usize component,address original,
    ElementProjectionSlots output,ElementProjectionHost host) on cpu
    requires nonzero(host.target) requires nonzero(host.nonzero);

enum ProofFieldMode:u32 { Assign=0; Forget=1; Reset=2; Select=3; Copy=4; Move=5; Take=6; NumericCopy=7; Conjoin=8; Length=9; };
struct ProofFieldInput {
    address origins; address conditions; address ranges; usize range_count;
    address domains; usize domain_count; address nonzero; usize nonzero_count;
};
struct ProofFieldOutput { address origins; address conditions; address ranges; address domains; address nonzero; };
struct ProofFieldHost {
    cfn<ProofFieldOutput,address,usize,ProofFieldMode,address> prepare;
    cfn<ProofFieldInput,address> input;
    cfn<ProofFieldInput,address> owned;
    cfn<void,address,usize,address,usize,ProofFieldMode> storage;
};

extern "C" void project_element_facts(address output,ProofFieldInput original,address components,
    usize count,usize width,ElementProjectionHost host) on cpu
    requires nonzero(host.target) requires nonzero(host.prepare) requires nonzero(host.nonzero);

extern "C" void assign_proof_fields(address proof,address fresh,address components,usize count,usize width,
    ProofFieldHost host) on cpu requires nonzero(host.prepare) requires nonzero(host.input);
extern "C" void forget_proof_fields(address proof,address components,usize count,usize width,
    ProofFieldHost host) on cpu requires nonzero(host.prepare) requires nonzero(host.storage);
extern "C" void copy_proof_fields(address result,address source,ProofFieldHost host) on cpu
    requires nonzero(host.prepare) requires nonzero(host.input);
extern "C" void select_proof_fields(address output,address source,address components,usize count,usize width,
    ProofFieldHost host) on cpu requires nonzero(host.prepare) requires nonzero(host.input) requires nonzero(host.storage);
extern "C" void write_element_proof(PrefixFieldTree proofs,usize binding,ElementWriteSpan write,
    address layout,usize width,address fresh,cfn<ElementComponentSpan,address,usize> field,
    cfn<void,address> initialize,ProofFieldHost host) on cpu requires nonzero(proofs.stride)
    requires nonzero(field) requires nonzero(initialize) requires nonzero(host.prepare)
    requires nonzero(host.input) requires nonzero(host.storage);

extern "C" void copy_selected_proof_fields(address proof,address source,address components,usize count,usize width,
    ProofFieldHost host) on cpu requires nonzero(host.prepare) requires nonzero(host.input) requires nonzero(host.storage);
extern "C" void move_proof_fields(address proof,address fresh,address components,usize count,usize width,
    u32 same_indices,ProofFieldHost host) on cpu
    requires nonzero(host.prepare) requires nonzero(host.owned) requires nonzero(host.storage);
extern "C" void copy_numeric_proof_fields(address result,address source,ProofFieldHost host) on cpu
    requires nonzero(host.prepare) requires nonzero(host.input);
extern "C" void conjoin_proof_fields(address proof,address source,usize width,ProofFieldHost host) on cpu
    requires nonzero(host.prepare) requires nonzero(host.input);
extern "C" void share_proof_length(address proof,address source,ProofFieldHost host) on cpu
    requires nonzero(host.prepare) requires nonzero(host.input);

struct CapturedLengthPair { usize first; usize second; };
struct CapturedLengthHost {
    cfn<u32,address,usize,usize> same;
    cfn<void,address,CapturedLengthPair> emit;
};
extern "C" void collect_captured_lengths(address context, usize count, CapturedLengthHost host) on cpu
    requires nonzero(host.same) requires nonzero(host.emit);
extern "C" u32 capture_elements_from(CallAccess access) on cpu;
struct CapturedElementLayout {
    address root;
    address projected;
    usize width;
    usize binding;
    usize targets;
    u32 base;
};
struct CapturedElementHost {
    cfn<ElementContractField,address,usize> field;
    cfn<address,address,usize,address> observe;
    cfn<u32,address,usize,usize,u64,u32> index_known;
    cfn<void,address,ElementContractFact> emit;
};
extern "C" void collect_captured_elements(CapturedElementLayout layout, address model, address context,
    address output, CapturedElementHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.observe)
    requires nonzero(host.index_known) requires nonzero(host.emit);

struct CapturedUniformRangeInput { u64 mask; u64 zero; u32 nonzero; };
extern "C" void capture_uniform_range(CapturedUniformRangeInput input, RangeInput observed, address output,
    cfn<void,address,BitRange> append) on cpu requires nonzero(observed.get) requires nonzero(append);

struct KnownIndexUpper { u64 value; u32 present; };
enum KnownIndexLength:u32 { Exhausted=0; Miss=1; Match=2; };
struct KnownIndexHost {
    cfn<u32,address,usize,usize> same_length;
    cfn<KnownIndexUpper,address> upper;
    cfn<KnownIndexLength,address> next_length;
};
extern "C" u32 known_index(address domains, address target, u32 minimum, address context, KnownIndexHost host)
    on cpu requires nonzero(host.same_length) requires nonzero(host.upper) requires nonzero(host.next_length);

struct ScopedIndexInput {
    address path;
    address identity;
    address domain;
    u32 limit;
    usize lengths;
};
struct ScopedIndexCases { address no; address yes; };
struct ScopedIndexOrigins { address identities; usize count; };
struct ScopedIndexHost {
    cfn<ScopedIndexCases,address,usize> condition;
    cfn<ScopedIndexOrigins,address,usize,address> length;
    cfn<u32,address,address> overlaps;
};
extern "C" u32 scoped_index(ScopedIndexInput input, address environment, address context, ScopedIndexHost host)
    on cpu requires nonzero(host.condition) requires nonzero(host.length) requires nonzero(host.overlaps);

enum ResourceLengthMode:u32 { LowerAndProofs=0; Lower=1; Upper=2; };
struct ResourceLengthSource { address proof; address layout; usize width; };
struct ResourceLengthField { u32 scalar; address domains; };
struct ResourceLengthHost {
    cfn<ResourceLengthSource,address> next;
    cfn<ResourceLengthField,ResourceLengthSource,usize> field;
    cfn<u32,address,address,usize> measure;
    cfn<void,address,address,usize> emit;
};
extern "C" u32 resource_length_query(address target, ResourceLengthMode mode, u32 initial, address selected,
    address context, ResourceLengthHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.field) requires nonzero(host.measure) requires nonzero(host.emit);

struct PreparedFactProjection { address context; ProofFactsInput input; };
struct FactProjectionSource {
    cfn<usize,address> next;
    cfn<PreparedFactProjection,address,usize> component;
};
extern "C" void project_fact_sources(address context, FactProjectionSource source, ProofFactsHost facts) on cpu
    requires nonzero(source.next) requires nonzero(source.component)
    requires nonzero(facts.origin) requires nonzero(facts.range) requires nonzero(facts.rewind)
    requires nonzero(facts.next) requires nonzero(facts.boolean_cases)
    requires nonzero(facts.emit) requires nonzero(facts.compare);

struct ScopeProofComponent { address context; address domains; u32 scalar; };
extern "C" void apply_scope_proof(address context, usize width, address origins, usize origin_count,
    address facts, cfn<ScopeProofComponent,address,usize> prepare, ProofRefinementHost host) on cpu
    requires nonzero(prepare) requires nonzero(host.domains.describe) requires nonzero(host.domains.nonzero)
    requires nonzero(host.domains.bounded) requires nonzero(host.domains.retain)
    requires nonzero(host.deny) requires nonzero(host.range);
