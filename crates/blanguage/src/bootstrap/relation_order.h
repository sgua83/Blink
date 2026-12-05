module bootstrap.relation_order;

struct GraphOrderOperand {
    address graph;
    usize nodes;
    usize frames;
};

enum GraphOrderPart : u32 { Node = 0; Variables = 1; Frame = 2; Inputs = 3; };
enum GraphOrderMode : u32 { Full = 0; Prefix = 1; };

extern "C" i32 compare_graph(GraphOrderOperand left, GraphOrderOperand right, GraphOrderMode mode,
    cfn<i32,address,address,GraphOrderPart,usize> item) on cpu requires nonzero(item);

struct Input {
    address rows;
    address dependencies;
    usize count;
};

struct Workspace {
    address states;
    address users;
    address ready;
};

struct WalkSlice { address data; usize count; };
struct WalkVisit { usize node; u32 read; };
struct WalkEdge { usize source; usize frame; u32 read; };
struct WalkFrame { usize parent; WalkSlice writes; };
struct WalkWrite { usize target; WalkSlice fields; };

struct RelationSource {
    cfn<WalkSlice,address,usize> edges;
    cfn<WalkEdge,address,usize> edge;
    cfn<WalkFrame,address,usize> frame;
    cfn<WalkWrite,address,usize> write;
    cfn<usize,address,usize> field;
};

struct WalkEdges {
    RelationSource source;
    cfn<u32,address,WalkVisit> mark_frame;
    cfn<void,address,WalkVisit> publish;
};

struct WalkLimits { usize nodes; usize frames; };

extern "C" u32 match_relation(address graph,address context,WalkLimits limits,usize root,u32 feedback,
    RelationSource source,cfn<u32,address,address,usize> accept) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field) requires nonzero(accept);

struct EvaluationPlan {
    Input graph;
    Workspace work;
    address schedule_flags;
    address inputs;
    usize ordinary;
    address values;
    usize stride;
    usize value_count;
};

extern "C" EvaluationPlan prepare_relation_plan(address graph,WalkLimits limits,usize root,usize stride,
    RelationSource source,cfn<u32,address,usize> variable) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field) requires nonzero(variable);

extern "C" void release_relation_plan(EvaluationPlan plan,cfn<void,address> release) on cpu
    requires nonzero(release);

extern "C" usize count_acyclic(Input input, Workspace work) on cpu;

struct IdentityFeedbackHost {
    cfn<usize,address,usize> edge;
    cfn<usize,address,usize> next;
    cfn<void,address,usize,usize> exchange;
};

extern "C" usize prune_identity_feedback(address graph,address edges,usize count,usize variable,IdentityFeedbackHost host) on cpu
    requires nonzero(host.edge) requires nonzero(host.next) requires nonzero(host.exchange);
extern "C" usize resolve_identity_binding(address context, usize root, cfn<usize,address,usize> next) on cpu
    requires nonzero(next);

struct RoundEdges { address before; address after; usize stride; usize condition; };
enum PathEquivalence : u32 { Different=0; Equivalent=1; ResourceError=2; };
struct PathComparison {
    cfn<RoundEdges,address> next;
    cfn<u32,address,address> same_source;
    cfn<PathEquivalence,address,WalkSlice> prove;
};
extern "C" PathEquivalence compare_relation_paths(address context,PathComparison comparison) on cpu
    requires nonzero(comparison.next) requires nonzero(comparison.same_source) requires nonzero(comparison.prove);


struct RoundHost {
    cfn<void,address> initialize;
    cfn<void,address,usize,u32,address> evaluate;
    cfn<void,address,usize,usize,usize> observe;
    cfn<RoundEdges,address,address> edges;
    cfn<u32,address,address> same_source;
    cfn<u32,address,address> equivalent_path;
    cfn<void,address> release;
    cfn<void,address,address> replace;
    cfn<void,address> advance;
};

extern "C" void solve_relation(address context, EvaluationPlan plan, RoundHost host) on cpu
    requires nonzero(host.initialize) requires nonzero(host.evaluate) requires nonzero(host.observe)
    requires nonzero(host.edges) requires nonzero(host.same_source) requires nonzero(host.equivalent_path)
    requires nonzero(host.release) requires nonzero(host.replace) requires nonzero(host.advance);

struct RelationSelection {
    WalkSlice nodes;
    WalkSlice frames;
    usize root;
    WalkSlice node_indices;
    address frame_indices;
};

struct RelationOutput {
    cfn<address,address,usize,usize,usize> node;
    cfn<void,address,address,usize,usize,usize,address> edge;
    cfn<address,address,usize,usize> frame;
    cfn<address,address,address,usize,usize,address> write;
    cfn<void,address,address,usize,usize> field;
};

extern "C" RelationSelection reachable_relation(address graph,WalkLimits limits,usize root,RelationSource source,u32 with_frames) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field);
extern "C" void release_reachable(RelationSelection selection) on cpu;

extern "C" usize compact_index(RelationSelection selection, usize id) on cpu;

extern "C" void compact(address graph, address destination, RelationSelection selection, address bindings, RelationSource source, RelationOutput output) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge)
    requires nonzero(source.frame) requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.node) requires nonzero(output.edge)
    requires nonzero(output.frame) requires nonzero(output.write) requires nonzero(output.field);

struct ResidualOutput {
    cfn<void,address,usize,u32,u32> node;
    cfn<u32,address,usize> keep;
    cfn<void,address,usize,usize,usize> writes;
    cfn<void,address,usize> field;
};

extern "C" void project_return(address graph, address context, WalkLimits limits,
    address schedule_flags, RelationSource source, ResidualOutput output) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.node) requires nonzero(output.keep)
    requires nonzero(output.writes) requires nonzero(output.field);

struct InitialDefinitionHost {
    cfn<u32,address,usize> initial;
    cfn<void,address,usize> begin;
    cfn<void,address,usize> edge;
};

extern "C" u32 expand_initial_definition(address context, usize count, InitialDefinitionHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.begin) requires nonzero(host.edge);

extern "C" void collect_initial_bindings(address context, usize count, cfn<void,address,usize> visit) on cpu
    requires nonzero(visit);

extern "C" u32 replay_writes(address graph, address context, usize frame,
    cfn<WalkFrame,address,usize> frame_at, cfn<u32,address,address,usize> write) on cpu
    requires nonzero(frame_at) requires nonzero(write);

struct InitialWrite {
    address targets;
    usize stride;
    usize condition;
    WalkSlice fields;
    address yes;
    address no;
};
enum InitialTarget:u32 { Impossible=0; Other=1; Fields=2; External=3; };
enum InitialCoverage:u32 { Disjoint=0; Partial=1; Complete=2; };
struct InitialField { usize value; InitialCoverage coverage; };
struct InitialReplayHost {
    cfn<InitialTarget,address,address,address,u32> target;
    cfn<InitialField,address,address,usize,address> field;
    cfn<void,address,usize,address> emit;
    cfn<void,address,address,address,address> advance;
    cfn<address,address,address> both;
    cfn<address,address,address> either;
};

extern "C" u32 replay_initial_write(address context, address path, InitialWrite write, u32 publish,
    InitialReplayHost host) on cpu requires nonzero(host.target) requires nonzero(host.field)
    requires nonzero(host.emit) requires nonzero(host.advance) requires nonzero(host.both) requires nonzero(host.either);

struct ReadReplayTargets {
    address tree;
    usize stride;
    usize condition;
    u32 empty;
};
enum ReadReplayCoverage:u32 { Disjoint=0; Partial=1; Complete=2; Delayed=3; };
struct ReadReplayField { usize value; ReadReplayCoverage coverage; };
struct ReadReplayHost {
    cfn<address,address,address,u32> path;
    cfn<u32,address> bound;
    cfn<ReadReplayTargets,address> targets;
    cfn<InitialTarget,address,address,address,u32> target;
    cfn<ReadReplayField,address,address,usize,address> field;
    cfn<u32,address,usize,address> add;
    cfn<void,address,address,u32> publish;
    cfn<address,address,address> either;
};

extern "C" u32 replay_content_write(address context,address path,address written,WalkSlice fields,ReadReplayHost host)
    on cpu requires nonzero(host.path) requires nonzero(host.bound) requires nonzero(host.targets)
    requires nonzero(host.target) requires nonzero(host.field) requires nonzero(host.add)
    requires nonzero(host.publish) requires nonzero(host.either);

struct CarriedScope {
    usize first;
    usize end;
    address backedge;
};

struct CarriedWriteHost {
    cfn<usize,address> next_scope;
    cfn<CarriedScope,address,usize> history;
    cfn<u32,address,usize> memory_facts;
    cfn<u32,address,address,usize,usize,address> consider;
};

extern "C" u32 visit_carried_writes(address function, address scopes, address consumer, CarriedWriteHost host) on cpu
    requires nonzero(host.next_scope) requires nonzero(host.history)
    requires nonzero(host.memory_facts) requires nonzero(host.consider);

struct HistoryRegisters {
    usize first;
    usize end;
};

struct HistoryBindingsHost {
    cfn<usize,address> next_scope;
    cfn<HistoryRegisters,address,usize> registers;
    cfn<void,address,usize,usize> insert;
};

extern "C" void write_history_bindings(address function, address output, address source, address active,
    usize prior, HistoryBindingsHost host) on cpu
    requires nonzero(host.next_scope) requires nonzero(host.registers) requires nonzero(host.insert);

struct MemoryCallFacts {
    usize memory;
    u32 deferred;
};

extern "C" usize find_memory_call(WalkSlice calls, usize memory, u32 immediate,
    cfn<MemoryCallFacts,address,usize> facts) on cpu
    requires nonzero(facts);

struct MemoryEventCursor {
    usize next_use;
    usize next_call;
    usize call_memory;
};

struct MemoryUseFacts {
    usize target;
    u32 kind;
    u32 writes_contents;
};

struct MemoryEventHost {
    cfn<MemoryUseFacts,address,usize> usage;
    cfn<MemoryCallFacts,address,usize> call;
};

extern "C" u32 any_call_memory_write(
    WalkSlice uses, usize first, u32 related, address test,
    cfn<MemoryUseFacts,address,usize> usage, cfn<u32,address,usize> overlaps
) on cpu requires nonzero(usage) requires nonzero(overlaps);

extern "C" usize next_memory_event(WalkSlice uses, WalkSlice calls, address cursor, MemoryEventHost host) on cpu
    requires nonzero(host.usage) requires nonzero(host.call);

struct StoredUse {
    address path;
    address direct;
    address fields;
};

struct StoredLocationHost {
    cfn<StoredUse,address,usize> usage;
    cfn<MemoryCallFacts,address,usize> call;
    cfn<void,address,StoredUse,usize> project;
};

extern "C" void visit_stored_locations(WalkSlice uses, WalkSlice calls, address context, StoredLocationHost host) on cpu
    requires nonzero(host.usage) requires nonzero(host.call) requires nonzero(host.project);

struct ContentWriteSite {
    usize memory;
    usize call;
};

extern "C" void prepare_content_history(WalkSlice uses, WalkSlice calls, address context,
    MemoryEventHost host, cfn<void,address,ContentWriteSite> append) on cpu
    requires nonzero(host.usage) requires nonzero(host.call) requires nonzero(append);

extern "C" void visit_content_history(WalkSlice history, usize limit, address context,
    cfn<void,address,ContentWriteSite> project) on cpu requires nonzero(project);

extern "C" void collect_stored_returns(WalkSlice uses, address context,
    cfn<u32,address,usize> marked, cfn<void,address,usize> accept) on cpu
    requires nonzero(marked) requires nonzero(accept);

extern "C" usize latest_multiple_stored_return(WalkSlice uses,
    cfn<u32,address,usize> marked) on cpu requires nonzero(marked);

struct ExitEvent {
    usize at;
    usize end;
};

extern "C" void visit_exit_writes(WalkSlice events, usize memory, address context,
    cfn<void,address,usize,usize,usize> visit) on cpu requires nonzero(visit);

enum CaptureIndex : u32 { Ineligible=0; Whole=1; Concrete=2; Element=3; };

struct CaptureHost {
    cfn<CaptureIndex,address,usize> candidate;
    cfn<u32,address,usize> same_index;
    cfn<void,address,usize> accept;
};

extern "C" void collect_address_captures(usize count, u32 indexed, address context, CaptureHost host) on cpu
    requires nonzero(host.candidate) requires nonzero(host.same_index) requires nonzero(host.accept);

struct PrefixBoundary {
    usize memory;
    usize frame;
};

struct PrefixState {
    usize through;
    WalkSlice runs;
};

struct PrefixHost {
    cfn<PrefixState,address> state;
    cfn<usize,address,usize,usize> emit;
    cfn<void,address,usize,PrefixBoundary,u32,usize> publish;
};

extern "C" usize lexical_frame(address context, usize memory, PrefixHost host) on cpu
    requires nonzero(host.state) requires nonzero(host.emit) requires nonzero(host.publish);

extern "C" void label_lexical_frames(WalkSlice runs, address frames, usize count) on cpu;

struct RelationOffsets {
    usize nodes;
    usize frames;
    usize prefix;
};

struct RelationImportOutput {
    RelationOutput relation;
    cfn<void,address,usize> reserve;
    cfn<void,address,RelationSelection,usize> bind_inputs;
};

extern "C" usize import_relation(address graph, address destination, usize root, WalkLimits limits,
    RelationOffsets offsets, address entry, RelationSource source, RelationImportOutput output) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge)
    requires nonzero(source.frame) requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.relation.node) requires nonzero(output.relation.edge)
    requires nonzero(output.relation.frame) requires nonzero(output.relation.write) requires nonzero(output.relation.field)
    requires nonzero(output.reserve) requires nonzero(output.bind_inputs);

struct RelationValueOps {
    cfn<usize,address,usize> node;
    cfn<void,address,usize,usize> edge;
    cfn<usize,address,usize> frame;
    cfn<void,address,usize,usize> write;
};

extern "C" void normalize_relation_values(address context, usize nodes, usize frames, RelationValueOps ops) on cpu
    requires nonzero(ops.node) requires nonzero(ops.edge)
    requires nonzero(ops.frame) requires nonzero(ops.write);

extern "C" void expand_component_ports(address context, cfn<usize,address> count,
    cfn<void,address,usize> visit) on cpu
    requires nonzero(count) requires nonzero(visit);

extern "C" void visit_relation_calls(address context, usize count, cfn<void,address,usize> visit) on cpu
    requires nonzero(visit);

extern "C" address select_read_path(address left, address right, u32 left_proven,
    cfn<u32,address,u32> required) on cpu
    requires nonzero(required);
