module bootstrap.relation_order;
import bootstrap.compiled_relation;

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
    cfn<u32,address,usize,address> possible;
};

extern "C" u32 has_carried_writes(address function, address scopes, CarriedWriteHost host) on cpu
    requires nonzero(host.next_scope) requires nonzero(host.history)
    requires nonzero(host.memory_facts) requires nonzero(host.possible);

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

struct ReadFrameResult {
    usize parent;
    u32 carried;
    u32 fresh;
    WalkSlice replayed;
};

struct ReadFrameHost {
    cfn<usize,address,usize,usize,usize,address,usize> emit_frame;
    cfn<usize,address,usize> frame_parent;
    cfn<void,address,usize,address> active_scopes;
    cfn<CarriedScope,address,usize> carried_scope;
    cfn<u32,address,usize> memory_facts;
    cfn<usize,address,usize,usize,usize,address> apply_frame;
};

extern "C" address create_relation_build(address write_cache, usize normalizer_bytes) on cpu;
extern "C" void drop_relation_build(address state, cfn<void,address,usize,address> expand,
    cfn<void,address> drop_condition, cfn<void,address> drop_borrow) on cpu
    requires nonzero(expand) requires nonzero(drop_condition) requires nonzero(drop_borrow);
extern "C" address relation_build_write_cache(address state) on cpu;
extern "C" address relation_build_normalizer(address state) on cpu;
extern "C" void push_relation_scope(address list, usize scope) on cpu;
extern "C" void enqueue_relation_key(address state, usize id, address key, address context,
    cfn<void,address,usize,address> expand) on cpu requires nonzero(expand);
extern "C" ReadFrameResult build_read_frame(address state, address builder, address function,
    usize memory, ReadFrameHost host) on cpu
    requires nonzero(host.emit_frame) requires nonzero(host.frame_parent)
    requires nonzero(host.active_scopes) requires nonzero(host.carried_scope)
    requires nonzero(host.memory_facts) requires nonzero(host.apply_frame);
extern "C" void finish_read_frame(address state, address context,
    cfn<void,address,usize,address> expand) on cpu requires nonzero(expand);

extern "C" void expand_component_ports(address context, cfn<usize,address> count,
    cfn<void,address,usize> visit) on cpu
    requires nonzero(count) requires nonzero(visit);

extern "C" void visit_relation_calls(address context, usize count, cfn<void,address,usize> visit) on cpu
    requires nonzero(visit);

extern "C" address select_read_path(address left, address right, u32 left_proven,
    cfn<u32,address,u32> required) on cpu
    requires nonzero(required);
