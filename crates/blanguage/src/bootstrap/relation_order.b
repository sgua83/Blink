module bootstrap.relation_order;
import blink.windows.native_rows;
import bootstrap.clause_storage;
import bootstrap.relation_graph;
import bootstrap.compiled_relation;
import bootstrap.ordered_tree;
import bootstrap.call_projection;
import bootstrap.fact_key;
import bootstrap.output_bindings;
import bootstrap.predicate_cases;
import bootstrap.predicate_cases_types;

const u8 SCALAR_U64_TAG = u8(4);

u8 read_byte(address base, usize offset) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(base) + offset));
}

usize read_usize(address base, usize offset) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(base) + offset));
}

address read_addr(address base, usize offset) on cpu {
    return unsafe_position<address>(unsafe_address(address_bits(base) + offset));
}

usize call_memory_at(WalkSlice calls, usize index, usize stride, usize memory_offset) on cpu {
    return read_usize(relation_cell(calls.data, index, stride), memory_offset);
}

u8 call_deferred_at(WalkSlice calls, usize index, usize stride, usize deferred_offset) on cpu {
    return read_byte(relation_cell(calls.data, index, stride), deferred_offset);
}

address use_path_ptr_at(WalkSlice uses, usize index, usize stride, usize path_offset) on cpu {
    return unsafe_address(address_bits(relation_cell(uses.data, index, stride)) + path_offset);
}

address use_path_at(WalkSlice uses, usize index, usize stride, usize path_offset) on cpu {
    return read_addr(relation_cell(uses.data, index, stride), path_offset);
}

WalkSlice use_scopes_at(WalkSlice uses, usize index, usize stride, usize scopes_offset) on cpu {
    return unsafe_position<WalkSlice>(unsafe_address(address_bits(relation_cell(uses.data, index, stride)) + scopes_offset));
}

void push_usize_row(inout Rows rows, usize value) on cpu {
    if (reserve_one(rows, size_of<usize>())) {
        unsafe_position<usize>(relation_cell(rows.data, usize(rows.count), size_of<usize>())) = value;
        rows.count += 1u64;
    }
}

extern "C" address select_read_path(address left, address right, u32 left_proven,
    cfn<u32,address,u32> required) on cpu
    requires nonzero(required)
{
    address selected = combine_clause_both(left,right);
    StoredClause condition = unsafe_position<StoredClause>(selected);
    // A target may contribute no facts beyond the write path already queried.
    if (condition.kind == StoredClauseKind::Facts || (left_proven != 0 && selected == left)) { return selected; }
    if (condition.kind != StoredClauseKind::Impossible
        && required(address_of(selected),1) != 0) {
        return selected;
    }
    clause_release(selected);
    return address();
}

const u32 WRITES_MEMORY = 1;
const u32 HAS_WRITTEN_VALUE = 2;
const u32 HAS_ADDRESS_FIELDS = 4;

extern "C" u32 has_carried_writes(address function, WalkSlice uses, usize use_stride, usize use_path,
    WalkSlice scopes, cfn<CarriedScope,address,usize> history_at,
    cfn<u32,address,usize> memory_facts, cfn<u32,address> query) on cpu
    requires nonzero(history_at) requires nonzero(memory_facts) requires nonzero(query)
{
    usize si = 0u64;
    while (si < scopes.count) {
        usize scope = unsafe_position<usize>(relation_cell(scopes.data, si, size_of<usize>()));
        CarriedScope history = history_at(function, scope);
        usize at = history.first;
        while (at < history.end) {
            u32 facts = memory_facts(function, at);
            if ((facts & WRITES_MEMORY) != 0 && (facts & (HAS_WRITTEN_VALUE | HAS_ADDRESS_FIELDS)) != HAS_WRITTEN_VALUE) {
                address joined = combine_clause_both(use_path_at(uses, at, use_stride, use_path),
                    read_addr(history.backedge, 0u64));
                u32 possible = clause_possible(address_of(joined), query);
                clause_release(joined);
                if (possible != 0) { return 1; }
            }
            at += 1u64;
        }
        si += 1u64;
    }
    return 0;
}

// History registers describe earlier iterations, outside the physical register index range.
const usize HISTORY_REGISTER = 9223372036854775808u64;

void write_history_scope(address function, address output, usize scope,
    cfn<HistoryRegisters,address,usize> registers) on cpu
    requires nonzero(registers)
{
    HistoryRegisters range = registers(function, scope);
    usize index = range.first;
    while (index < range.end) {
        IdentityKey source = make_key_identity(NumericIdentity(IdentityKind::Register, index, 0u64, 0u64));
        IdentityKey destination = make_key_identity(NumericIdentity(IdentityKind::Register, index | HISTORY_REGISTER, 0u64, 0u64));
        write_output_binding(output, unsafe_address(address_bits(address_of(source))),
            unsafe_address(address_bits(address_of(destination))));
        index += 1u64;
    }
}

extern "C" void write_history_bindings(address function, address output, WalkSlice source, WalkSlice active,
    usize prior, cfn<HistoryRegisters,address,usize> registers) on cpu
    requires nonzero(registers)
{
    usize ai = 0u64;
    usize si = 0u64;
    while (si < source.count) {
        usize scope = unsafe_position<usize>(relation_cell(source.data, si, size_of<usize>()));
        while (ai < active.count && unsafe_position<usize>(relation_cell(active.data, ai, size_of<usize>())) < scope) {
            ai += 1u64;
        }
        if (ai == active.count || unsafe_position<usize>(relation_cell(active.data, ai, size_of<usize>())) != scope) {
            write_history_scope(function, output, scope, registers);
        }
        si += 1u64;
    }
    if (prior != WALK_END) {
        write_history_scope(function, output, prior, registers);
    }
}

usize first_memory_call(WalkSlice calls, usize stride, usize memory_offset, usize memory) on cpu {
    usize first = 0u64;
    usize end = calls.count;
    while (first < end) {
        usize middle = first + (end - first) / 2u64;
        if (call_memory_at(calls, middle, stride, memory_offset) < memory) {
            first = middle + 1u64;
        } else {
            end = middle;
        }
    }
    return first;
}

extern "C" usize find_memory_call(WalkSlice calls, usize call_stride, usize call_memory, usize call_deferred,
    usize memory, u32 immediate) on cpu
{
    usize first = first_memory_call(calls, call_stride, call_memory, memory);

    while (first < calls.count) {
        if (call_memory_at(calls, first, call_stride, call_memory) != memory) { break; }
        if (immediate == 0 || call_deferred_at(calls, first, call_stride, call_deferred) == u8(0)) { return first; }
        first += 1u64;
    }
    return WALK_END;
}

const u32 NON_MEMORY_USE = 0;
const u32 CALL_MEMORY_USE = 2;

bool belongs_to_memory_call(MemoryUseFacts use, usize target) on cpu {
    return use.kind == CALL_MEMORY_USE && use.target == target;
}

extern "C" usize call_memory_write_end(
    WalkSlice uses, usize first, u32 related, cfn<MemoryUseFacts,address,usize> usage
) on cpu requires nonzero(usage)
{
    usize index = first + 1u64;
    if (related == 0) { return index; }
    while (index < uses.count && belongs_to_memory_call(usage(uses.data, index), first)) {
        index += 1u64;
    }
    return index;
}

extern "C" usize next_memory_event(WalkSlice uses, WalkSlice calls, usize call_stride, usize call_memory,
    usize call_deferred, address cursor, cfn<MemoryUseFacts,address,usize> usage) on cpu
    requires nonzero(usage)
{
    MemoryEventCursor state = unsafe_position<MemoryEventCursor>(cursor);
    usize first = state.next_use;
    state.next_use += 1u64;
    MemoryUseFacts event = usage(uses.data, first);
    usize call = WALK_END;

    if (event.kind != NON_MEMORY_USE) {
        while (state.next_call < calls.count && state.call_memory == WALK_END) {
            if (call_deferred_at(calls, state.next_call, call_stride, call_deferred) != u8(0)) {
                state.next_call += 1u64;
            } else {
                state.call_memory = call_memory_at(calls, state.next_call, call_stride, call_memory);
            }
        }
        if (state.call_memory == first) {
            call = state.next_call;
            state.next_call += 1u64;
            state.call_memory = WALK_END;
        } else if (event.kind == CALL_MEMORY_USE) {
            while (state.next_use < uses.count) {
                MemoryUseFacts next = usage(uses.data, state.next_use);
                if (!belongs_to_memory_call(next, event.target)) { break; }
                state.next_use += 1u64;
            }
        }
    }

    unsafe_position<MemoryEventCursor>(cursor) = state;
    return call;
}

extern "C" Rows prepare_stored_locations(WalkSlice uses, WalkSlice calls, usize call_stride, usize call_memory,
    cfn<StoredUse,address,usize> usage) on cpu requires nonzero(usage)
{
    Rows sites = empty_rows();
    usize call = 0u64;
    usize call_mem = WALK_END;
    usize memory = 0u64;
    while (memory < uses.count) {
        StoredUse event = usage(uses.data, memory);
        if (address_bits(event.path) != 0u64) {
            while (call < calls.count) {
                if (call_mem == WALK_END) {
                    call_mem = call_memory_at(calls, call, call_stride, call_memory);
                }
                if (call_mem >= memory) { break; }
                call += 1u64;
                call_mem = WALK_END;
            }
            usize matched_call = WALK_END;
            bool emit = false;
            if (call_mem == memory) {
                matched_call = call;
                emit = true;
            } else if (address_bits(event.direct) != 0u64) {
                emit = true;
            }
            if (emit && reserve_one(sites, size_of<StoredLocationSite>())) {
                unsafe_position<StoredLocationSite>(relation_cell(sites.data, usize(sites.count), size_of<StoredLocationSite>())) =
                    StoredLocationSite(event, matched_call);
                sites.count += 1u64;
            }
        }
        memory += 1u64;
    }
    return sites;
}

extern "C" Rows prepare_content_history(WalkSlice uses, WalkSlice calls, usize call_stride, usize call_memory,
    usize call_deferred, cfn<MemoryUseFacts,address,usize> usage) on cpu
    requires nonzero(usage)
{
    Rows sites = empty_rows();
    usize next_call = 0u64;
    usize current_mem = calls.count == 0u64 ? WALK_END : call_memory_at(calls, 0u64, call_stride, call_memory);
    u8 current_def = calls.count == 0u64 ? u8(0) : call_deferred_at(calls, 0u64, call_stride, call_deferred);
    usize memory = 0u64;
    while (memory < uses.count) {
        let use = usage(uses.data, memory);
        usize first = WALK_END;
        while (current_mem <= memory) {
            if (current_mem == memory && current_def == u8(0) && first == WALK_END) {
                first = next_call;
            }
            next_call += 1u64;
            if (next_call == calls.count) {
                current_mem = WALK_END;
                current_def = u8(0);
            } else {
                current_mem = call_memory_at(calls, next_call, call_stride, call_memory);
                current_def = call_deferred_at(calls, next_call, call_stride, call_deferred);
            }
        }
        if (use.kind != NON_MEMORY_USE && (first != WALK_END || use.writes_contents != 0)
            && reserve_one(sites, size_of<ContentWriteSite>()))
        {
            unsafe_position<ContentWriteSite>(relation_cell(sites.data, usize(sites.count), size_of<ContentWriteSite>())) =
                ContentWriteSite(memory, first);
            sites.count += 1u64;
        }
        memory += 1u64;
    }
    return sites;
}

ContentWriteSite write_site(WalkSlice history,usize index) on cpu {
    return unsafe_position<ContentWriteSite>(relation_cell(history.data,index,size_of<ContentWriteSite>()));
}

extern "C" usize content_history_prefix(WalkSlice history, usize limit) on cpu {
    usize first = 0u64;
    usize end = history.count;
    while (first < end) {
        let middle = first + (end - first) / 2u64;
        if (write_site(history,middle).memory < limit) {
            first = middle + 1u64;
        } else {
            end = middle;
        }
    }
    return first;
}

extern "C" Rows collect_stored_returns(WalkSlice uses,
    cfn<u32,address,usize> marked) on cpu requires nonzero(marked)
{
    Rows items = empty_rows();
    usize at = 0u64;
    while (at < uses.count) {
        if (marked(uses.data,at) != 0) {
            push_usize_row(items, at);
        }
        at += 1u64;
    }
    return items;
}

extern "C" usize latest_multiple_stored_return(WalkSlice uses,
    cfn<u32,address,usize> marked) on cpu requires nonzero(marked)
{
    usize at = uses.count;
    usize latest = WALK_END;
    while (at != 0u64) {
        at -= 1u64;
        if (marked(uses.data,at) != 0) {
            if (latest != WALK_END) { return latest; }
            latest = at;
        }
    }
    return WALK_END;
}

ExitEvent exit_event_at(WalkSlice events, usize index) on cpu {
    return unsafe_position<ExitEvent>(relation_cell(events.data,index,size_of<ExitEvent>()));
}

extern "C" ExitWriteRange exit_write_range(WalkSlice events, usize memory) on cpu {
    usize first = 0u64;
    usize end = events.count;
    while (first < end) {
        usize middle = first + (end - first) / 2u64;
        if (exit_event_at(events,middle).at >= memory) {
            first = middle + 1u64;
        } else {
            end = middle;
        }
    }
    if (first == events.count) { return ExitWriteRange(events.count, 0u64); }
    usize start = first == 0u64 ? 0u64 : exit_event_at(events,first - 1u64).end;
    return ExitWriteRange(first, start);
}

extern "C" Rows collect_address_captures(WalkSlice snapshots, usize snapshot_stride, usize scalar_offset,
    address index, address path, address context, cfn<u32,address,usize,address> candidate,
    cfn<u32,address> query) on cpu
    requires nonzero(candidate) requires nonzero(query)
{
    Rows items = empty_rows();
    usize at = 0u64;
    while (at < snapshots.count) {
        if (read_byte(relation_cell(snapshots.data, at, snapshot_stride), scalar_offset) == SCALAR_U64_TAG) {
            address selected = address();
            u32 kind = candidate(context, at, address_of(selected));
            if (kind == 1) {
                push_usize_row(items, at);
            } else if (kind == 2 && index != address()) {
                ComparisonCases equal = compare_index_equal(selected, index);
                PathTruth truth = condition_truth_in(address_of(equal), path, query);
                clause_release(equal.no);
                clause_release(equal.yes);
                if (truth == PathTruth::True) {
                    push_usize_row(items, at);
                }
            }
        }
        at += 1u64;
    }
    return items;
}

const usize BOUND_IMPOSSIBLE = 18446744073709551614u64;

struct PrefixBoundary {
    usize memory;
    usize frame;
};

struct PendingKey {
    usize id;
    address key;
};

struct ReadFrameEntry {
    usize parent;
    u32 carried;
    u32 pad;
    usize replayed_start;
    usize replayed_count;
};

struct BoundWriteEntry {
    usize at;
    usize prior;
    usize scope_start;
    usize scope_count;
    usize frame;
};

struct CarriedLinkEntry {
    usize parent;
    usize source;
    usize linked;
};

struct ParamCell {
    OrderedNode links;
    IdentityKey id;
    usize node;
};

struct RelationBuild {
    usize through;
    TraversalStack runs;
    TraversalStack pending_keys;
    usize pending_head;
    u32 expanding;
    u32 pad;
    HashTable read_frames;
    TraversalStack read_rows;
    TraversalStack replayed;
    HashTable bound_writes;
    TraversalStack bound_rows;
    TraversalStack bound_scopes;
    HashTable carried_links;
    TraversalStack carried_rows;
    TraversalStack renamed_scopes;
    OrderedTree parameters;
    address write_cache;
};

u64 mix_u64(u64 x) on cpu {
    u64 v = (x ^ (x >> 30u64)) * 0xbf58476d1ce4e5b9u64;
    v = (v ^ (v >> 27u64)) * 0x94d049bb133111ebu64;
    return v ^ (v >> 31u64);
}

PrefixBoundary prefix_boundary(WalkSlice runs, usize index) on cpu {
    return unsafe_position<PrefixBoundary>(relation_cell(runs.data,index,16u64));
}

usize prefix_after(WalkSlice runs, usize memory) on cpu {
    usize first = 0u64;
    usize end = runs.count;
    while (first < end) {
        usize middle = first + (end - first) / 2u64;
        if (prefix_boundary(runs,middle).memory <= memory) {
            first = middle + 1u64;
        } else {
            end = middle;
        }
    }
    return first;
}

usize emit_frame_direct(address store, address builder, address function, WalkSlice uses,
    usize use_stride, usize use_path, usize use_active_loops,
    usize at, usize memory, usize scope, address backedge, usize parent,
    cfn<usize,address,address,address,usize,address,address,usize,cfn<void,address,usize,usize,address>> emit_frame,
    cfn<void,address,usize,usize,address> emit_writes,
    cfn<HistoryRegisters,address,usize> history_registers) on cpu
    requires nonzero(emit_frame) requires nonzero(emit_writes) requires nonzero(history_registers)
{
    OrderedTree names = OrderedTree(address(), 0u64, 0u64, 0u64);
    if (memory != WALK_END) {
        WalkSlice src_scopes = use_scopes_at(uses, at, use_stride, use_active_loops);
        WalkSlice act_scopes = use_scopes_at(uses, memory, use_stride, use_active_loops);
        write_history_bindings(function, address_of(names), src_scopes, act_scopes, scope, history_registers);
    }
    usize frame = emit_frame(store, builder, address_of(names), at,
        use_path_ptr_at(uses, at, use_stride, use_path), backedge, parent, emit_writes);
    fact_tree_clear(address_of(names));
    return frame;
}

usize advance_lexical_frames(address state, address store, address builder, address function,
    WalkSlice uses, usize use_stride, usize use_path, usize use_active_loops, usize memory,
    cfn<usize,address,address,address,usize,address,address,usize,cfn<void,address,usize,usize,address>> emit_frame,
    cfn<void,address,usize,usize,address> emit_writes,
    cfn<HistoryRegisters,address,usize> history_registers) on cpu
    requires nonzero(emit_frame) requires nonzero(emit_writes) requires nonzero(history_registers)
{
    while (unsafe_position<RelationBuild>(state).through < memory) {
        usize at = unsafe_position<RelationBuild>(state).through;
        unsafe_position<RelationBuild>(state).through = at + 1u64;
        TraversalStack runs = unsafe_position<RelationBuild>(state).runs;
        usize parent = runs.length == 0u64 ? WALK_END
            : unsafe_position<PrefixBoundary>(stack_slot(runs.records, runs.length - 1u64, size_of<PrefixBoundary>())).frame;
        usize frame = emit_frame_direct(store, builder, function, uses, use_stride, use_path,
            use_active_loops, at, WALK_END, WALK_END, address(), parent, emit_frame, emit_writes, history_registers);
        if (frame != WALK_END) {
            address slot = traversal_append(unsafe_position<RelationBuild>(state).runs, size_of<PrefixBoundary>());
            unsafe_position<PrefixBoundary>(slot) = PrefixBoundary(at + 1u64, frame);
        }
    }
    TraversalStack runs = unsafe_position<RelationBuild>(state).runs;
    return prefix_after(WalkSlice(runs.records, runs.length), memory);
}

void compute_renamed_scopes(address state, WalkSlice source, WalkSlice active) on cpu {
    unsafe_position<RelationBuild>(state).renamed_scopes.length = 0u64;
    usize si = 0u64;
    usize ai = 0u64;
    while (si < source.count) {
        usize scope = unsafe_position<usize>(relation_cell(source.data, si, size_of<usize>()));
        while (ai < active.count
            && unsafe_position<usize>(relation_cell(active.data, ai, size_of<usize>())) < scope)
        {
            ai += 1u64;
        }
        if (ai == active.count
            || unsafe_position<usize>(relation_cell(active.data, ai, size_of<usize>())) != scope)
        {
            address out = traversal_append(unsafe_position<RelationBuild>(state).renamed_scopes, size_of<usize>());
            unsafe_position<usize>(out) = scope;
        }
        si += 1u64;
    }
}

u64 hash_bound_write(usize at, usize prior, WalkSlice renamed) on cpu {
    u64 h = mix_u64(at ^ mix_u64(prior ^ renamed.count));
    usize i = 0u64;
    while (i < renamed.count) {
        usize scope = unsafe_position<usize>(relation_cell(renamed.data, i, size_of<usize>()));
        h = mix_u64(h ^ scope);
        i += 1u64;
    }
    return h;
}

bool bound_write_matches(address state, usize row_index, usize at, usize prior, WalkSlice renamed) on cpu {
    BoundWriteEntry row = unsafe_position<BoundWriteEntry>(stack_slot(
        unsafe_position<RelationBuild>(state).bound_rows.records, row_index, size_of<BoundWriteEntry>()));
    if (row.at != at || row.prior != prior || row.scope_count != renamed.count) { return false; }
    address saved = unsafe_position<RelationBuild>(state).bound_scopes.records;
    usize i = 0u64;
    while (i < renamed.count) {
        usize a = unsafe_position<usize>(stack_slot(saved, row.scope_start + i, size_of<usize>()));
        usize b = unsafe_position<usize>(relation_cell(renamed.data, i, size_of<usize>()));
        if (a != b) { return false; }
        i += 1u64;
    }
    return true;
}

u64 find_bound_write(address state, usize at, usize prior, WalkSlice renamed) on cpu {
    HashTable table = unsafe_position<RelationBuild>(state).bound_writes;
    if (table.capacity == 0u64) { return 0u64; }
    u64 h = hash_bound_write(at, prior, renamed);
    u64 mask = table.capacity - 1u64;
    u64 slot = h & mask;
    while (true) {
        HashSlot entry = unsafe_position<HashSlot>(relation_cell(table.entries, slot, size_of<HashSlot>()));
        if (entry.value == 0u64) { return 0u64; }
        if (entry.key == h && bound_write_matches(state, entry.value - 1u64, at, prior, renamed)) {
            return entry.value;
        }
        slot = (slot + 1u64) & mask;
    }
}

void store_bound_write(address state, usize at, usize prior, WalkSlice renamed, usize frame) on cpu {
    usize scope_start = unsafe_position<RelationBuild>(state).bound_scopes.length;
    usize i = 0u64;
    while (i < renamed.count) {
        address out = traversal_append(unsafe_position<RelationBuild>(state).bound_scopes, size_of<usize>());
        unsafe_position<usize>(out) = unsafe_position<usize>(relation_cell(renamed.data, i, size_of<usize>()));
        i += 1u64;
    }
    usize row_one = unsafe_position<RelationBuild>(state).bound_rows.length + 1u64;
    address row = traversal_append(unsafe_position<RelationBuild>(state).bound_rows, size_of<BoundWriteEntry>());
    unsafe_position<BoundWriteEntry>(row) = BoundWriteEntry(at, prior, scope_start, renamed.count, frame);

    address table_addr = address_of(unsafe_position<RelationBuild>(state).bound_writes);
    HashTable table = unsafe_position<HashTable>(table_addr);
    if ((table.count + 1u64) * 2u64 >= table.capacity) {
        hash_table_grow(table_addr, true);
        table = unsafe_position<HashTable>(table_addr);
    }
    u64 h = hash_bound_write(at, prior, renamed);
    u64 mask = table.capacity - 1u64;
    u64 slot = h & mask;
    while (true) {
        address cell = relation_cell(table.entries, slot, size_of<HashSlot>());
        if (unsafe_position<HashSlot>(cell).value == 0u64) {
            unsafe_position<HashSlot>(cell) = HashSlot(h, row_one);
            unsafe_position<HashTable>(table_addr).count = table.count + 1u64;
            return;
        }
        slot = (slot + 1u64) & mask;
    }
}

usize find_carried_link(address state, usize parent, usize source) on cpu {
    HashTable table = unsafe_position<RelationBuild>(state).carried_links;
    if (table.capacity == 0u64) { return WALK_END; }
    u64 h = mix_u64(parent ^ mix_u64(source));
    u64 mask = table.capacity - 1u64;
    u64 slot = h & mask;
    address rows = unsafe_position<RelationBuild>(state).carried_rows.records;
    while (true) {
        HashSlot entry = unsafe_position<HashSlot>(relation_cell(table.entries, slot, size_of<HashSlot>()));
        if (entry.value == 0u64) { return WALK_END; }
        if (entry.key == h) {
            CarriedLinkEntry row = unsafe_position<CarriedLinkEntry>(stack_slot(rows, entry.value - 1u64, size_of<CarriedLinkEntry>()));
            if (row.parent == parent && row.source == source) { return row.linked; }
        }
        slot = (slot + 1u64) & mask;
    }
}

void store_carried_link(address state, usize parent, usize source, usize linked) on cpu {
    if (find_carried_link(state, parent, source) != WALK_END) { return; }
    usize row_one = unsafe_position<RelationBuild>(state).carried_rows.length + 1u64;
    address row = traversal_append(unsafe_position<RelationBuild>(state).carried_rows, size_of<CarriedLinkEntry>());
    unsafe_position<CarriedLinkEntry>(row) = CarriedLinkEntry(parent, source, linked);

    address table_addr = address_of(unsafe_position<RelationBuild>(state).carried_links);
    HashTable table = unsafe_position<HashTable>(table_addr);
    if ((table.count + 1u64) * 2u64 >= table.capacity) {
        hash_table_grow(table_addr, true);
        table = unsafe_position<HashTable>(table_addr);
    }
    u64 h = mix_u64(parent ^ mix_u64(source));
    u64 mask = table.capacity - 1u64;
    u64 slot = h & mask;
    while (true) {
        address cell = relation_cell(table.entries, slot, size_of<HashSlot>());
        if (unsafe_position<HashSlot>(cell).value == 0u64) {
            unsafe_position<HashSlot>(cell) = HashSlot(h, row_one);
            unsafe_position<HashTable>(table_addr).count = table.count + 1u64;
            return;
        }
        slot = (slot + 1u64) & mask;
    }
}

void drain_relation_keys(address state, address context, cfn<void,address,usize,address> expand) on cpu
    requires nonzero(expand)
{
    if (unsafe_position<RelationBuild>(state).expanding != 0) { return; }
    unsafe_position<RelationBuild>(state).expanding = 1;
    while (unsafe_position<RelationBuild>(state).pending_head < unsafe_position<RelationBuild>(state).pending_keys.length) {
        usize head = unsafe_position<RelationBuild>(state).pending_head;
        PendingKey item = unsafe_position<PendingKey>(stack_slot(
            unsafe_position<RelationBuild>(state).pending_keys.records, head, size_of<PendingKey>()));
        unsafe_position<RelationBuild>(state).pending_head = head + 1u64;
        expand(context, item.id, item.key);
    }
    unsafe_position<RelationBuild>(state).pending_head = 0u64;
    unsafe_position<RelationBuild>(state).pending_keys.length = 0u64;
    unsafe_position<RelationBuild>(state).expanding = 0;
}

extern "C" address create_relation_build(address write_cache) on cpu {
    address state = alloc_zeroed(size_of<RelationBuild>());
    unsafe_position<RelationBuild>(state).write_cache = retain_call_write_cache(write_cache);
    return state;
}

extern "C" address relation_build_write_cache(address state) on cpu {
    return unsafe_position<RelationBuild>(state).write_cache;
}

OrderedPlace seek_param_cell(OrderedTree tree, address id_ptr) on cpu {
    u64 parent = 0u64;
    i32 order = i32(0);
    u64 index = tree.root;
    u64 base = address_bits(tree.records);
    u64 stride = size_of<ParamCell>();
    u64 hdr = size_of<OrderedNode>();
    while (index != 0u64) {
        u64 cell_addr = base + (index - 1u64) * stride;
        address key = unsafe_address(cell_addr + hdr);
        order = order_identity(id_ptr, key);
        if (order == i32(0)) { return OrderedPlace(key, parent, order); }
        parent = index;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell_addr));
        index = order < i32(0) ? links.left : links.right;
    }
    return OrderedPlace(address(), parent, order);
}

extern "C" void relation_build_set_param(address state, address id_ptr, usize node) on cpu {
    address owner = address_of(unsafe_position<RelationBuild>(state).parameters);
    OrderedPlace place = seek_param_cell(unsafe_position<OrderedTree>(owner), id_ptr);
    address slot = place.entry;
    if (slot == address()) {
        slot = ordered_tree_insert_slot(owner, size_of<ParamCell>(), place.parent, place.order);
        unsafe_position<IdentityKey>(slot) = unsafe_position<IdentityKey>(id_ptr);
    }
    unsafe_position<usize>(unsafe_address(address_bits(slot) + size_of<IdentityKey>())) = node;
}

extern "C" usize relation_build_find_param(address state, address id_ptr) on cpu {
    OrderedTree tree = unsafe_position<RelationBuild>(state).parameters;
    if (tree.count == 0u64) { return WALK_END; }
    OrderedPlace place = seek_param_cell(tree, id_ptr);
    if (place.entry == address()) { return WALK_END; }
    return unsafe_position<usize>(unsafe_address(address_bits(place.entry) + size_of<IdentityKey>()));
}

extern "C" void relation_build_clear_params(address state) on cpu {
    fact_tree_clear(address_of(unsafe_position<RelationBuild>(state).parameters));
}

extern "C" void enqueue_relation_key(address state, usize id, address key, address context,
    cfn<void,address,usize,address> expand) on cpu requires nonzero(expand)
{
    address slot = traversal_append(unsafe_position<RelationBuild>(state).pending_keys, size_of<PendingKey>());
    unsafe_position<PendingKey>(slot) = PendingKey(id, key);
    drain_relation_keys(state, context, expand);
}

extern "C" void drop_relation_build(address state, cfn<void,address,usize,address> expand,
    cfn<void,address> drop_condition, cfn<void,address> drop_borrow) on cpu
    requires nonzero(expand) requires nonzero(drop_condition) requires nonzero(drop_borrow)
{
    if (state == address()) { return; }
    usize head = unsafe_position<RelationBuild>(state).pending_head;
    TraversalStack pending = unsafe_position<RelationBuild>(state).pending_keys;
    while (head < pending.length) {
        PendingKey item = unsafe_position<PendingKey>(stack_slot(pending.records, head, size_of<PendingKey>()));
        expand(address(), 0u64, item.key);
        head += 1u64;
    }
    fact_tree_clear(address_of(unsafe_position<RelationBuild>(state).parameters));
    release_call_write_cache(unsafe_position<RelationBuild>(state).write_cache, drop_condition, drop_borrow);
    traversal_stack_drop(unsafe_position<RelationBuild>(state).runs);
    traversal_stack_drop(unsafe_position<RelationBuild>(state).pending_keys);
    hash_table_drop(address_of(unsafe_position<RelationBuild>(state).read_frames));
    traversal_stack_drop(unsafe_position<RelationBuild>(state).read_rows);
    traversal_stack_drop(unsafe_position<RelationBuild>(state).replayed);
    hash_table_drop(address_of(unsafe_position<RelationBuild>(state).bound_writes));
    traversal_stack_drop(unsafe_position<RelationBuild>(state).bound_rows);
    traversal_stack_drop(unsafe_position<RelationBuild>(state).bound_scopes);
    hash_table_drop(address_of(unsafe_position<RelationBuild>(state).carried_links));
    traversal_stack_drop(unsafe_position<RelationBuild>(state).carried_rows);
    traversal_stack_drop(unsafe_position<RelationBuild>(state).renamed_scopes);
    free_bytes(state);
}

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
    requires nonzero(memory_facts) requires nonzero(query)
{
    unsafe_position<RelationBuild>(state).expanding += 1;
    u64 cached = hash_table_find(address_of(unsafe_position<RelationBuild>(state).read_frames), memory);
    if (cached != 0u64) {
        ReadFrameEntry entry = unsafe_position<ReadFrameEntry>(stack_slot(
            unsafe_position<RelationBuild>(state).read_rows.records, cached - 1u64, size_of<ReadFrameEntry>()));
        address replayed = entry.replayed_count == 0u64 ? address()
            : stack_slot(unsafe_position<RelationBuild>(state).replayed.records, entry.replayed_start, size_of<usize>());
        return ReadFrameResult(entry.parent, entry.carried, 0, WalkSlice(replayed, entry.replayed_count));
    }

    usize lexical_count = advance_lexical_frames(state, store, builder, function, uses, use_stride,
        use_path, use_active_loops, memory, emit_frame, emit_writes, history_registers);

    WalkSlice active = use_scopes_at(uses, memory, use_stride, use_active_loops);
    address mem_path_ptr = use_path_ptr_at(uses, memory, use_stride, use_path);

    usize parent = WALK_END;
    bool carried = false;
    usize si = 0u64;
    while (si < active.count) {
        usize scope = unsafe_position<usize>(relation_cell(active.data, si, size_of<usize>()));
        CarriedScope history = carried_scope(function, scope);
        usize at = history.first;
        while (at < history.end) {
            u32 facts = memory_facts(function, at);
            if ((facts & WRITES_MEMORY) != 0 && (facts & (HAS_WRITTEN_VALUE | HAS_ADDRESS_FIELDS)) != HAS_WRITTEN_VALUE) {
                WalkSlice source_scopes = use_scopes_at(uses, at, use_stride, use_active_loops);
                compute_renamed_scopes(state, source_scopes, active);
                TraversalStack ren = unsafe_position<RelationBuild>(state).renamed_scopes;
                WalkSlice renamed = WalkSlice(ren.records, ren.length);
                u64 found = find_bound_write(state, at, scope, renamed);
                usize source_frame = WALK_END;
                if (found != 0u64) {
                    source_frame = unsafe_position<BoundWriteEntry>(stack_slot(
                        unsafe_position<RelationBuild>(state).bound_rows.records, found - 1u64, size_of<BoundWriteEntry>())).frame;
                    if (source_frame != BOUND_IMPOSSIBLE) {
                        carried = true;
                        if (source_frame != WALK_END) {
                            usize linked = find_carried_link(state, parent, source_frame);
                            if (linked == WALK_END) {
                                linked = apply_frame(store, mem_path_ptr, parent, source_frame, 0);
                                store_carried_link(state, parent, source_frame, linked);
                            }
                            parent = linked;
                        }
                    }
                } else {
                    address prior = combine_clause_both(use_path_at(uses, at, use_stride, use_path),
                        read_addr(history.backedge, 0u64));
                    if (clause_possible(address_of(prior), query) == 0) {
                        source_frame = BOUND_IMPOSSIBLE;
                    } else {
                        source_frame = emit_frame_direct(store, builder, function, uses, use_stride,
                            use_path, use_active_loops, at, memory, scope, address_of(prior), parent,
                            emit_frame, emit_writes, history_registers);
                    }
                    clause_release(prior);
                    store_bound_write(state, at, scope, renamed, source_frame);
                    if (source_frame != BOUND_IMPOSSIBLE) {
                        carried = true;
                        if (source_frame != WALK_END) {
                            store_carried_link(state, parent, source_frame, source_frame);
                            parent = source_frame;
                        }
                    }
                }
            }
            at += 1u64;
        }
        si += 1u64;
    }

    usize replayed_start = unsafe_position<RelationBuild>(state).replayed.length;
    usize lexical = 0u64;
    while (lexical < lexical_count) {
        TraversalStack runs = unsafe_position<RelationBuild>(state).runs;
        PrefixBoundary run = prefix_boundary(WalkSlice(runs.records, runs.length), lexical);
        usize pf_memory = run.memory - 1u64;
        WalkSlice source_scopes = use_scopes_at(uses, pf_memory, use_stride, use_active_loops);
        compute_renamed_scopes(state, source_scopes, active);
        TraversalStack ren = unsafe_position<RelationBuild>(state).renamed_scopes;
        usize source_frame = run.frame;
        if (ren.length != 0u64) {
            WalkSlice renamed = WalkSlice(ren.records, ren.length);
            u64 found = find_bound_write(state, pf_memory, WALK_END, renamed);
            if (found != 0u64) {
                source_frame = unsafe_position<BoundWriteEntry>(stack_slot(
                    unsafe_position<RelationBuild>(state).bound_rows.records, found - 1u64, size_of<BoundWriteEntry>())).frame;
            } else {
                source_frame = emit_frame_direct(store, builder, function, uses, use_stride,
                    use_path, use_active_loops, pf_memory, memory, WALK_END, address(), WALK_END,
                    emit_frame, emit_writes, history_registers);
                store_bound_write(state, pf_memory, WALK_END, renamed, source_frame);
            }
        }
        if (source_frame != WALK_END) {
            parent = apply_frame(store, mem_path_ptr, parent, source_frame, 1);
            address slot = traversal_append(unsafe_position<RelationBuild>(state).replayed, size_of<usize>());
            unsafe_position<usize>(slot) = pf_memory;
        }
        lexical += 1u64;
    }

    usize replayed_count = unsafe_position<RelationBuild>(state).replayed.length - replayed_start;
    usize row_index = unsafe_position<RelationBuild>(state).read_rows.length;
    address row_slot = traversal_append(unsafe_position<RelationBuild>(state).read_rows, size_of<ReadFrameEntry>());
    unsafe_position<ReadFrameEntry>(row_slot) = ReadFrameEntry(parent, u32(carried), 0, replayed_start, replayed_count);
    hash_table_bind(address_of(unsafe_position<RelationBuild>(state).read_frames), memory, row_index + 1u64);
    address replayed = replayed_count == 0u64 ? address()
        : stack_slot(unsafe_position<RelationBuild>(state).replayed.records, replayed_start, size_of<usize>());
    return ReadFrameResult(parent, u32(carried), 0, WalkSlice(replayed, replayed_count));
}

extern "C" void finish_read_frame(address state, address context,
    cfn<void,address,usize,address> expand) on cpu requires nonzero(expand)
{
    unsafe_position<RelationBuild>(state).expanding -= 1;
    drain_relation_keys(state, context, expand);
}

extern "C" void expand_component_ports(address context, cfn<usize,address> count,
    cfn<void,address,usize> visit) on cpu
    requires nonzero(count) requires nonzero(visit)
{
    usize port = 0u64;
    while (port < count(context)) {
        visit(context,port);
        port += 1u64;
    }
}

extern "C" void visit_relation_calls(address context, usize count, cfn<void,address,usize> visit) on cpu
    requires nonzero(visit)
{
    usize index = 0u64;
    while (index < count) {
        visit(context,index);
        index += 1u64;
    }
}
