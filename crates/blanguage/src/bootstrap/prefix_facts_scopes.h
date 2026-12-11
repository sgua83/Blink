module bootstrap.prefix_facts_scopes;
import codec.type_layout;
import bootstrap.type_layout;
import bootstrap.call_arguments_types;
import bootstrap.borrow_storage;
import bootstrap.element_proofs;
import bootstrap.prefix_facts_types;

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
extern "C" BoundPrefix impl_bind_prefix(Text data, Text count, Text counter_path, u32 requires_access,
    address context, PathHost paths, cfn<ContractBuffer,address,Text> ensures memory(read) buffer,
    cfn<u32,address> ensures memory(read) counter_type) on cpu
    requires nonzero(buffer) requires nonzero(counter_type)
    requires nonzero(paths.fields.types.inspect) requires nonzero(paths.fields.part)
    requires nonzero(paths.entry);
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
CallPrefix impl_bind_call_prefix(Text domain, Text count, Text field, address context, CallPrefixHost host) on cpu
    requires nonzero(host.layout) requires nonzero(host.component_offset)
    requires nonzero(host.materialize) requires nonzero(host.counter_type)
    requires nonzero(host.members.inspect) requires nonzero(host.members.entry);
address impl_push_scope(address parent, u64 outputs, address rows, u64 count,
    cfn<PrefixRow,address,u64> read_row) on cpu requires nonzero(read_row);
address impl_pop_scope(address scope) on cpu;
void impl_release_scopes(address scope) on cpu;
void impl_grant(address scope, PrefixRow row) on cpu;
void impl_invalidate(address scope, u64 binding, u32 start, u32 end) on cpu;
u64 impl_outputs_start(address scope) on cpu;
u32 impl_holds(address scope, PrefixRow required, u32 domain_bytes) on cpu;
void impl_collect_relations(address scope, address output, cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(emit);
struct CoverageBorrow {
    BorrowEdgeGroup sources;
    BorrowEdgeGroup inputs;
    BorrowEdgeGroup calls;
    u32 empty;
};
enum CoverageKind:u32 { Excluded=0; Root=1; Projection=2; };
struct CoverageSource { address parent; address fields; usize count; CoverageKind kind; };
extern "C" u32 impl_covers_application(address known, address required, address path,
    cfn<CoverageBorrow,address> borrow_edges, cfn<CoverageSource,address> source,
    cfn<u32,address,address> same_source, cfn<i32,address,address> input_order,
    cfn<i32,address,address> call_order, cfn<u32,address,address,address> implied) on cpu
    requires nonzero(borrow_edges) requires nonzero(source) requires nonzero(same_source)
    requires nonzero(input_order) requires nonzero(call_order)
    requires nonzero(implied);
u32 impl_proves_domain(address scope, address rows, u64 count, cfn<PrefixRow,address,u64> read_row,
    PrefixRow required, u32 domain_bytes, address writes, usize write_count) on cpu
    requires nonzero(read_row);
void impl_join_prefix_fields(PrefixFieldTree left, PrefixFieldTree right, address output, address choice,
    cfn<void,address,u32,address,address,address> emit) on cpu requires nonzero(emit);
void impl_common_prefix_borrow(BorrowOutputShape output, BorrowOutputShape left, BorrowOutputShape right,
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
extern "C" void impl_collect_captured_prefixes(address context, usize count, address output,
    cfn<void,address,PrefixRow> emit, cfn<CapturedLayout,address,usize> capture,
    cfn<CapturedType,address> type_layout, cfn<CapturedField,address,usize> field_of,
    cfn<u32,address> counter_type, cfn<void,address,address,usize,CapturedVisit> project) on cpu
    requires nonzero(emit) requires nonzero(capture) requires nonzero(type_layout)
    requires nonzero(field_of) requires nonzero(counter_type) requires nonzero(project);
extern "C" void impl_collect_captured_region(address context, address resource, address path, CapturedVisit visit,
    cfn<CapturedType,address> type_layout, cfn<CapturedField,address,usize> field_of,
    cfn<void,address,address,usize,CapturedVisit> project,
    cfn<CoverageBorrow,address> borrow_edges, cfn<CoverageSource,address> source,
    cfn<u32,address,address> same_source, cfn<i32,address,address> input_order,
    cfn<i32,address,address> call_order, cfn<u32,address,address,address> implied) on cpu
    requires nonzero(type_layout) requires nonzero(field_of) requires nonzero(project)
    requires nonzero(borrow_edges) requires nonzero(source) requires nonzero(same_source)
    requires nonzero(input_order) requires nonzero(call_order)
    requires nonzero(implied);
struct PrefixPublicationBatch { address output; u32 base; };
void impl_group_prefix_publications(address rows, usize count, usize bindings,
    cfn<PrefixRow,address,u64> read_row, address context,
    cfn<PrefixPublicationBatch,address,u64> begin, cfn<void,address,u64,u32> emit) on cpu
    requires nonzero(read_row) requires nonzero(begin) requires nonzero(emit);
enum PrefixDeclarationMode:u32 { Require=0; BindEnsure=1; ProveInline=2; };
struct PrefixDeclarationProblem { u64 index; BindProblem problem; };
extern "C" PrefixDeclarationProblem impl_select_prefix_declarations(address rows, u64 count, PrefixDeclarationMode mode,
    address binding, address layouts, address scope, address relations, address bound,
    PathHost paths, cfn<ContractBuffer,address,Text> ensures memory(read) buffer,
    cfn<u32,address> ensures memory(read) counter_type,
    cfn<PrefixDeclaration,address,u64> read, cfn<u32,address,u64> bytes,
    cfn<void,address,PrefixRow> emit, cfn<void,address,address,PrefixRow,u64> emit_bound) on cpu
    requires nonzero(buffer) requires nonzero(counter_type)
    requires nonzero(paths.fields.types.inspect) requires nonzero(paths.fields.part)
    requires nonzero(paths.entry)
    requires nonzero(read) requires nonzero(bytes) requires nonzero(emit) requires nonzero(emit_bound);
PrefixDeclarationProblem impl_prove_bound_prefixes(address rows, u64 count, address layouts, address scope,
    address output, cfn<PrefixRow,address,u64> read_row, cfn<u32,address,u64> bytes,
    cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(read_row) requires nonzero(bytes) requires nonzero(emit);
