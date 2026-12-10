module bootstrap.relation_order;
import bootstrap.compiled_relation;

extern "C" u32 expand_initial_definition(WalkSlice edges, usize edge_stride, usize edge_op, address context,
    cfn<void,address,usize> begin, cfn<void,address,usize> edge) on cpu
    requires nonzero(begin) requires nonzero(edge);

extern "C" void collect_initial_bindings(WalkSlice edges, usize edge_stride, usize edge_op, address context,
    cfn<void,address,usize> visit) on cpu
    requires nonzero(visit);

extern "C" u32 replay_writes(address graph, address context, usize frame,
    cfn<WalkFrame,address,usize> frame_at, cfn<u32,address,address,usize> write) on cpu
    requires nonzero(frame_at) requires nonzero(write);

struct RelationTargets {
    address tree;
    usize stride;
    usize condition;
};

enum ReadReplayCoverage:u32 { Disjoint=0; Partial=1; Complete=2; Delayed=3; };
struct ReadReplayField { usize value; ReadReplayCoverage coverage; };

extern "C" u32 replay_initial_write(address context, address path, RelationTargets targets, WalkSlice fields,
    address when, u32 publish, cfn<u32,address,address,u32> match_target,
    cfn<ReadReplayField,address,address,usize,address> field_at, cfn<void,address,usize,address> emit,
    cfn<void,address,address,address,address> advance, cfn<u32,address> query) on cpu
    requires nonzero(match_target) requires nonzero(field_at) requires nonzero(emit) requires nonzero(advance)
    requires nonzero(query);

extern "C" u32 replay_content_write(address context, address path, address written, WalkSlice fields,
    cfn<u32,address> bound, cfn<RelationTargets,address> read_targets,
    cfn<u32,address,address,address,u32> match_target, cfn<ReadReplayField,address,address,usize,address> field_at,
    cfn<u32,address,usize,address> add, cfn<void,address,address,u32> publish,
    cfn<u32,address> query) on cpu
    requires nonzero(bound) requires nonzero(read_targets) requires nonzero(match_target) requires nonzero(field_at)
    requires nonzero(add) requires nonzero(publish) requires nonzero(query);

struct CarriedScope {
    usize first;
    usize end;
    address backedge;
};

extern "C" u32 has_carried_writes(address function, WalkSlice uses, usize use_stride, usize use_path,
    address scopes, cfn<usize,address> next_scope, cfn<CarriedScope,address,usize> history_at,
    cfn<u32,address,usize> memory_facts, cfn<u32,address> query) on cpu
    requires nonzero(next_scope) requires nonzero(history_at) requires nonzero(memory_facts) requires nonzero(query);

struct HistoryRegisters {
    usize first;
    usize end;
};

extern "C" void write_history_bindings(address function, address output, address source, address active,
    usize prior, cfn<usize,address> next_scope, cfn<HistoryRegisters,address,usize> registers) on cpu
    requires nonzero(next_scope) requires nonzero(registers);

extern "C" usize find_memory_call(WalkSlice calls, usize call_stride, usize call_memory, usize call_deferred,
    usize memory, u32 immediate) on cpu;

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

extern "C" u32 any_call_memory_write(
    WalkSlice uses, usize first, u32 related, address test,
    cfn<MemoryUseFacts,address,usize> usage, cfn<u32,address,usize> overlaps
) on cpu requires nonzero(usage) requires nonzero(overlaps);

extern "C" usize next_memory_event(WalkSlice uses, WalkSlice calls, usize call_stride, usize call_memory,
    usize call_deferred, address cursor, cfn<MemoryUseFacts,address,usize> usage) on cpu
    requires nonzero(usage);

struct StoredUse {
    address path;
    address direct;
    address fields;
};

extern "C" void visit_stored_locations(WalkSlice uses, WalkSlice calls, usize call_stride, usize call_memory,
    address context, cfn<StoredUse,address,usize> usage, cfn<void,address,StoredUse,usize> project) on cpu
    requires nonzero(usage) requires nonzero(project);

struct ContentWriteSite {
    usize memory;
    usize call;
};

extern "C" void prepare_content_history(WalkSlice uses, WalkSlice calls, usize call_stride, usize call_memory,
    usize call_deferred, address context, cfn<MemoryUseFacts,address,usize> usage,
    cfn<void,address,ContentWriteSite> append) on cpu
    requires nonzero(usage) requires nonzero(append);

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

extern "C" void collect_address_captures(WalkSlice snapshots, usize snapshot_stride, usize scalar_offset,
    address index, address path, address context, cfn<u32,address,usize,address> candidate,
    cfn<void,address,usize> accept, cfn<u32,address> query) on cpu
    requires nonzero(candidate) requires nonzero(accept) requires nonzero(query);

struct ReadFrameResult {
    usize parent;
    u32 carried;
    u32 pad;
    WalkSlice replayed;
};

extern "C" address create_relation_build(address write_cache) on cpu;
extern "C" void drop_relation_build(address state, cfn<void,address,usize,address> expand,
    cfn<void,address> drop_condition, cfn<void,address> drop_borrow) on cpu
    requires nonzero(expand) requires nonzero(drop_condition) requires nonzero(drop_borrow);
extern "C" address relation_build_write_cache(address state) on cpu;
extern "C" void push_relation_scope(address list, usize scope) on cpu;
extern "C" void enqueue_relation_key(address state, usize id, address key, address context,
    cfn<void,address,usize,address> expand) on cpu requires nonzero(expand);
extern "C" ReadFrameResult build_read_frame(address state, address builder, address function,
    WalkSlice uses, usize use_stride, usize use_path, usize memory,
    cfn<usize,address,usize,usize,usize,address,usize> emit_frame,
    cfn<void,address,usize,address> active_scopes,
    cfn<CarriedScope,address,usize> carried_scope,
    cfn<u32,address,usize> memory_facts,
    cfn<usize,address,usize,usize,usize,u32> apply_frame,
    cfn<u32,address> query) on cpu
    requires nonzero(emit_frame) requires nonzero(active_scopes) requires nonzero(carried_scope)
    requires nonzero(memory_facts) requires nonzero(apply_frame) requires nonzero(query);
extern "C" void finish_read_frame(address state, address context, usize target, u32 carried,
    cfn<void,address,usize,address> expand, cfn<void,address,usize> mark_variable) on cpu
    requires nonzero(expand) requires nonzero(mark_variable);

extern "C" void expand_component_ports(address context, cfn<usize,address> count,
    cfn<void,address,usize> visit) on cpu
    requires nonzero(count) requires nonzero(visit);

extern "C" void visit_relation_calls(address context, usize count, cfn<void,address,usize> visit) on cpu
    requires nonzero(visit);

extern "C" address select_read_path(address left, address right, u32 left_proven,
    cfn<u32,address,u32> required) on cpu
    requires nonzero(required);
