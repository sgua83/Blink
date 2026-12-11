module bootstrap.relation_order;
import blink.windows.native_rows;
import bootstrap.relation_graph;
import bootstrap.compiled_relation;

struct CarriedScope {
    usize first;
    usize end;
    address backedge;
};

extern "C" u32 has_carried_writes(address function, WalkSlice uses, usize use_stride, usize use_path,
    WalkSlice scopes, cfn<CarriedScope,address,usize> history_at,
    cfn<u32,address,usize> memory_facts, cfn<u32,address> query) on cpu
    requires nonzero(history_at) requires nonzero(memory_facts) requires nonzero(query);

struct HistoryRegisters {
    usize first;
    usize end;
};

extern "C" void write_history_bindings(address function, address output, WalkSlice source, WalkSlice active,
    usize prior, cfn<HistoryRegisters,address,usize> registers) on cpu
    requires nonzero(registers);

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

extern "C" usize call_memory_write_end(
    WalkSlice uses, usize first, u32 related, cfn<MemoryUseFacts,address,usize> usage
) on cpu requires nonzero(usage);

extern "C" usize next_memory_event(WalkSlice uses, WalkSlice calls, usize call_stride, usize call_memory,
    usize call_deferred, address cursor, cfn<MemoryUseFacts,address,usize> usage) on cpu
    requires nonzero(usage);

struct StoredUse {
    address path;
    address direct;
    address fields;
};

struct StoredLocationSite {
    StoredUse event;
    usize call;
};

extern "C" Rows prepare_stored_locations(WalkSlice uses, WalkSlice calls, usize call_stride, usize call_memory,
    cfn<StoredUse,address,usize> usage) on cpu requires nonzero(usage);

struct ContentWriteSite {
    usize memory;
    usize call;
};

extern "C" Rows prepare_content_history(WalkSlice uses, WalkSlice calls, usize call_stride, usize call_memory,
    usize call_deferred, cfn<MemoryUseFacts,address,usize> usage) on cpu
    requires nonzero(usage);

extern "C" usize content_history_prefix(WalkSlice history, usize limit) on cpu;

extern "C" Rows collect_stored_returns(WalkSlice uses,
    cfn<u32,address,usize> marked) on cpu requires nonzero(marked);

extern "C" usize latest_multiple_stored_return(WalkSlice uses,
    cfn<u32,address,usize> marked) on cpu requires nonzero(marked);

struct ExitEvent {
    usize at;
    usize end;
};

struct ExitWriteRange {
    usize first;
    usize start;
};

extern "C" ExitWriteRange exit_write_range(WalkSlice events, usize memory) on cpu;

extern "C" Rows collect_address_captures(WalkSlice snapshots, usize snapshot_stride, usize scalar_offset,
    address index, address path, address context, cfn<u32,address,usize,address> candidate,
    cfn<u32,address> query) on cpu
    requires nonzero(candidate) requires nonzero(query);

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
extern "C" void relation_build_set_param(address state, address id_ptr, usize node) on cpu;
extern "C" usize relation_build_find_param(address state, address id_ptr) on cpu;
extern "C" void relation_build_clear_params(address state) on cpu;
extern "C" void enqueue_relation_key(address state, usize id, address key, address context,
    cfn<void,address,usize,address> expand) on cpu requires nonzero(expand);
extern "C" ReadFrameResult build_read_frame(address state, address store, address builder,
    address function, WalkSlice uses, usize use_stride, usize use_path, usize use_active_loops,
    usize memory,
    cfn<usize,address,address,address,usize,address,address,usize,cfn<void,address,usize,usize,address>> emit_frame,
    cfn<void,address,usize,usize,address> emit_writes,
    cfn<usize,address,address,usize,usize,u32> apply_frame,
    cfn<HistoryRegisters,address,usize> history_registers,
    cfn<CarriedScope,address,usize> carried_scope,
    cfn<u32,address,usize> memory_facts,
    cfn<u32,address> query) on cpu
    requires nonzero(emit_frame) requires nonzero(emit_writes) requires nonzero(apply_frame)
    requires nonzero(history_registers) requires nonzero(carried_scope)
    requires nonzero(memory_facts) requires nonzero(query);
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
