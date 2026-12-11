module bootstrap.relation_order;
import blink.windows.native_rows;
import bootstrap.clause_storage;
import bootstrap.compiled_relation;
import bootstrap.ordered_tree;
import bootstrap.call_projection;
import bootstrap.fact_key;
import bootstrap.output_bindings;
import bootstrap.predicate_cases;
import bootstrap.predicate_cases_types;

const u32 OP_INITIAL_TAG = 8;
const u32 ORIGIN_EXTERNAL_TAG = 4;
const u32 ORIGIN_POSITION_TAG = 5;
const u8 SCALAR_U64_TAG = u8(4);

u8 read_byte(address base, usize offset) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(base) + offset));
}

u32 read_u32(address base, usize offset) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(base) + offset));
}

usize read_usize(address base, usize offset) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(base) + offset));
}

address read_addr(address base, usize offset) on cpu {
    return unsafe_position<address>(unsafe_address(address_bits(base) + offset));
}

struct BorrowTrees {
    OrderedTree sources;
    OrderedTree inputs;
    OrderedTree calls;
    OrderedTree reads;
};

bool borrow_trees_empty(address borrow) on cpu {
    BorrowTrees trees = unsafe_position<BorrowTrees>(borrow);
    return trees.sources.count == 0u64 && trees.inputs.count == 0u64
        && trees.calls.count == 0u64 && trees.reads.count == 0u64;
}

usize call_memory_at(WalkSlice calls, usize index, usize stride, usize memory_offset) on cpu {
    return read_usize(relation_cell(calls.data, index, stride), memory_offset);
}

u8 call_deferred_at(WalkSlice calls, usize index, usize stride, usize deferred_offset) on cpu {
    return read_byte(relation_cell(calls.data, index, stride), deferred_offset);
}

address use_path_at(WalkSlice uses, usize index, usize stride, usize path_offset) on cpu {
    return read_addr(relation_cell(uses.data, index, stride), path_offset);
}

bool edge_is_initial(WalkSlice edges, usize index, usize stride, usize op_offset) on cpu {
    return read_u32(relation_cell(edges.data, index, stride), op_offset) == OP_INITIAL_TAG;
}

extern "C" void drop_relation_slice(WalkSlice slice) on cpu {
    if (slice.data != address()) { free_bytes(slice.data); }
}

void push_usize_slice(inout address data, inout usize count, inout usize capacity, usize value) on cpu {
    if (count == capacity) {
        usize next_cap = capacity == 0u64 ? 16u64 : capacity * 2u64;
        u64 bytes = u64(next_cap) * size_of<usize>();
        data = data == address() ? alloc_bytes(bytes) : realloc_bytes(data, bytes);
        capacity = next_cap;
    }
    unsafe_position<usize>(relation_cell(data, count, size_of<usize>())) = value;
    count += 1u64;
}

extern "C" usize first_initial_edge(WalkSlice edges, usize edge_stride, usize edge_op) on cpu {
    usize index = 0u64;
    while (index < edges.count) {
        if (edge_is_initial(edges, index, edge_stride, edge_op)) { return index; }
        index += 1u64;
    }
    return WALK_END;
}

extern "C" WalkSlice initial_edge_indices(WalkSlice edges, usize edge_stride, usize edge_op) on cpu {
    address items = address();
    usize count = 0u64;
    usize capacity = 0u64;
    usize index = 0u64;
    while (index < edges.count) {
        if (edge_is_initial(edges, index, edge_stride, edge_op)) {
            push_usize_slice(items, count, capacity, index);
        }
        index += 1u64;
    }
    return WalkSlice(items, count);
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

address select_read_path_query(address left, address right, u32 left_proven,
    cfn<u32,address> query) on cpu
    requires nonzero(query)
{
    address selected = combine_clause_both(left, right);
    StoredClause condition = unsafe_position<StoredClause>(selected);
    if (condition.kind == StoredClauseKind::Facts || (left_proven != 0 && selected == left)) { return selected; }
    if (condition.kind != StoredClauseKind::Impossible && query(address_of(selected)) != 0) {
        return selected;
    }
    clause_release(selected);
    return address();
}

const u32 REPLAY_FINISH_FRAME = 1;
const u32 REPLAY_STOP = 2;

extern "C" u32 replay_writes(address graph, address context, usize frame,
    cfn<WalkFrame,address,usize> frame_at, cfn<u32,address,address,usize> write) on cpu
    requires nonzero(frame_at) requires nonzero(write)
{
    usize at = frame;
    while (at != WALK_END) {
        WalkFrame current = frame_at(graph,at);
        usize remaining = current.writes.count;
        bool next_frame = true;
        while (remaining != 0u64) {
            remaining -= 1u64;
            u32 step = write(context,current.writes.data,remaining);
            if (step == REPLAY_STOP) { return 0; }
            if (step == REPLAY_FINISH_FRAME) { next_frame = false; }
        }
        if (!next_frame) { return 0; }
        at = current.parent;
    }
    return 1;
}

bool clause_is_always(address clause) on cpu {
    if (unsafe_position<StoredClause>(clause).kind != StoredClauseKind::Facts) { return false; }
    return unsafe_position<OrderedTree>(query_facts_read(clause)).count == 0u64;
}

bool clause_is_impossible(address clause) on cpu {
    return unsafe_position<StoredClause>(clause).kind == StoredClauseKind::Impossible;
}

void merge_replay_clause(inout address total, address selected) on cpu {
    if (total == selected || clause_is_always(total)) { return; }
    if (clause_is_impossible(total) || clause_is_always(selected)) {
        clause_retain(selected);
        clause_release(total);
        total = selected;
        return;
    }
    let combined = combine_clause_either(total, selected);
    clause_release(total);
    total = combined;
}

extern "C" u32 replay_initial_write(address context, address path, RelationTargets targets, WalkSlice fields,
    address when, address earlier, u32 publish, cfn<u32,address,address,u32> match_target,
    cfn<ReadReplayField,address,address,usize,address> field_at, cfn<void,address,usize,address> emit,
    cfn<u32,address> query) on cpu
    requires nonzero(match_target) requires nonzero(field_at) requires nonzero(emit)
    requires nonzero(query)
{
    let opaque = fields.data == address();
    let publishes = publish != 0;
    let path_clause = read_addr(path, 0u64);
    let yes_clause = read_addr(when, size_of<address>());
    address hit = clause_impossible();
    address miss = clause_impossible();
    bool stopped = false;

    if (unsafe_position<OrderedTree>(targets.tree).count != 0u64) {
        let base = combine_clause_both(path_clause, yes_clause);
        if (clause_possible(address_of(base), query) != 0) {
            FactCursor rows = ordered_tree_cursor(targets.tree, targets.stride);
            while (true) {
                let entry = ordered_tree_step(targets.tree, targets.stride, address_of(rows), 0);
                if (entry == address()) { break; }
                u32 tag = read_u32(entry, 0u64);
                if ((!publishes || opaque) && tag != ORIGIN_EXTERNAL_TAG && tag != ORIGIN_POSITION_TAG) {
                    continue;
                }
                let entry_when = read_addr(entry, targets.condition);
                let selected = combine_clause_both(base, entry_when);
                if (selected != base && clause_possible(address_of(selected), query) == 0) {
                    clause_release(selected);
                    continue;
                }

                bool covered = false;
                if (tag == ORIGIN_EXTERNAL_TAG) {
                    if (publishes) { emit(context, WALK_END, address_of(selected)); }
                    else { stopped = true; }
                } else if (tag == ORIGIN_POSITION_TAG && match_target(context, entry, u32(opaque)) != 0) {
                    if (opaque) {
                        if (publishes) { emit(context, WALK_END, address_of(selected)); }
                        else { stopped = true; }
                    } else {
                        usize field = 0u64;
                        while (field < fields.count) {
                            let current = field_at(context, fields.data, field, address_of(selected));
                            if (current.coverage != ReadReplayCoverage::Disjoint) {
                                if (!publishes) { stopped = true; break; }
                                let value = current.coverage == ReadReplayCoverage::Complete ? current.value : WALK_END;
                                emit(context, value, address_of(selected));
                                merge_replay_clause(hit, selected);
                                covered = covered || current.coverage == ReadReplayCoverage::Complete;
                            }
                            field += 1u64;
                        }
                    }
                }
                if (publishes && !opaque && !covered) {
                    merge_replay_clause(miss, selected);
                }
                clause_release(selected);
                if (stopped) { break; }
            }
        }
        clause_release(base);
    }

    if (publishes && !opaque) {
        let no_clause = read_addr(when, 0u64);
        let pw = combine_clause_both(path_clause, no_clause);
        let no = combine_clause_either(pw, miss);
        clause_release(pw);
        let old_no = read_addr(earlier, 0u64);
        let old_yes = read_addr(earlier, size_of<address>());
        let new_no = combine_clause_either(old_no, hit);
        let new_yes = combine_clause_both(old_yes, no);
        clause_release(no);
        clause_release(old_no);
        clause_release(old_yes);
        unsafe_position<address>(earlier) = new_no;
        unsafe_position<address>(unsafe_address(address_bits(earlier) + size_of<address>())) = new_yes;
    }
    clause_release(hit);
    clause_release(miss);
    return stopped ? REPLAY_STOP : 0;
}

address ensure_unwritten_clause(address path_clause, address no_clause, inout address unwritten) on cpu {
    if (unwritten == address()) {
        unwritten = combine_clause_both(path_clause, no_clause);
    }
    return unwritten;
}

bool check_unwritten_possible(address path_clause, address no_clause, inout address unwritten,
    inout i32 possible, cfn<u32,address> query) on cpu requires nonzero(query)
{
    if (possible < i32(0)) {
        address u = ensure_unwritten_clause(path_clause, no_clause, unwritten);
        possible = clause_possible(address_of(u), query) != 0 ? i32(1) : i32(0);
    }
    return possible != i32(0);
}

u32 replay_selected_content_write(address context, address path_clause, address no_clause, address yes,
    RelationTargets targets, WalkSlice fields, cfn<u32,address> bound,
    cfn<u32,address,address,address,u32> match_target, cfn<ReadReplayField,address,address,usize,address> field_at,
    cfn<u32,address,usize,address> add, cfn<void,address,address,u32> publish,
    cfn<u32,address> query) on cpu
    requires nonzero(bound) requires nonzero(match_target) requires nonzero(field_at)
    requires nonzero(add) requires nonzero(publish) requires nonzero(query)
{
    address unwritten = address();
    i32 unwritten_possible = i32(-1);
    if (fields.count != 0u64 && bound(context) != 0) {
        bool matched = false;
        usize field = 0u64;
        while (field < fields.count) {
            let candidate = field_at(context, fields.data, field, address());
            if (candidate.coverage == ReadReplayCoverage::Complete) {
                matched = true;
                if (add(context, candidate.value, address()) == 0
                    && !check_unwritten_possible(path_clause, no_clause, unwritten, unwritten_possible, query))
                {
                    if (unwritten != address()) { clause_release(unwritten); }
                    publish(context, address(), 0);
                    return REPLAY_FINISH_FRAME;
                }
            }
            field += 1u64;
        }
        if (matched) {
            if (unwritten != address()) { clause_release(unwritten); }
            publish(context, address(), 0);
            return 0;
        }
    }

    if (borrow_trees_empty(targets.tree)) {
        if (unwritten != address()) { clause_release(unwritten); }
        return REPLAY_STOP;
    }
    address miss = clause_impossible();
    u32 decision = 0;
    bool delayed = false;
    let opaque = fields.data == address();
    FactCursor rows = ordered_tree_cursor(targets.tree, targets.stride);
    while (true) {
        let entry = ordered_tree_step(targets.tree, targets.stride, address_of(rows), 0);
        if (entry == address()) { break; }
        let entry_when = read_addr(entry, targets.condition);
        let selected = select_read_path_query(yes, entry_when, 1, query);
        if (selected == address()) { continue; }

        u32 tag = read_u32(entry, 0u64);
        bool covered = false;
        if (tag == ORIGIN_EXTERNAL_TAG) {
            add(context, WALK_END, address_of(selected));
        } else if (tag == ORIGIN_POSITION_TAG && match_target(context, entry, address_of(selected), u32(opaque)) != 0) {
            if (opaque) {
                add(context, WALK_END, address_of(selected));
            } else {
                usize field = 0u64;
                while (field < fields.count) {
                    let candidate = field_at(context, fields.data, field, address_of(selected));
                    if (candidate.coverage == ReadReplayCoverage::Partial || candidate.coverage == ReadReplayCoverage::Complete) {
                        let value = candidate.coverage == ReadReplayCoverage::Complete ? candidate.value : WALK_END;
                        if (add(context, value, address_of(selected)) == 0
                            && !check_unwritten_possible(path_clause, no_clause, unwritten, unwritten_possible, query))
                        {
                            decision = REPLAY_FINISH_FRAME;
                            break;
                        }
                        covered = covered || candidate.coverage == ReadReplayCoverage::Complete;
                    } else if (candidate.coverage == ReadReplayCoverage::Delayed) {
                        delayed = true;
                    }
                    field += 1u64;
                }
            }
        }
        if (!covered) {
            merge_replay_clause(miss, selected);
        }
        clause_release(selected);
    }

    address u = ensure_unwritten_clause(path_clause, no_clause, unwritten);
    address miss_path = combine_clause_either(u, miss);
    publish(context, address_of(miss_path), u32(delayed));
    clause_release(miss_path);
    clause_release(unwritten);
    clause_release(miss);
    return decision;
}

extern "C" u32 replay_content_write(address context, address path, address when, RelationTargets targets,
    WalkSlice fields, cfn<u32,address> bound,
    cfn<u32,address,address,address,u32> match_target, cfn<ReadReplayField,address,address,usize,address> field_at,
    cfn<u32,address,usize,address> add, cfn<void,address,address,u32> publish,
    cfn<u32,address> query) on cpu
    requires nonzero(bound) requires nonzero(match_target) requires nonzero(field_at)
    requires nonzero(add) requires nonzero(publish) requires nonzero(query)
{
    let path_clause = read_addr(path, 0u64);
    let no_clause = read_addr(when, 0u64);
    let yes_clause = read_addr(when, size_of<address>());
    let selected = select_read_path_query(path_clause, yes_clause, 0, query);
    if (selected == address()) { return 0; }
    let decision = replay_selected_content_write(context, path_clause, no_clause, selected, targets, fields, bound,
        match_target, field_at, add, publish, query);
    clause_release(selected);
    return decision;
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

extern "C" WalkSlice prepare_stored_locations(WalkSlice uses, WalkSlice calls, usize call_stride, usize call_memory,
    cfn<StoredUse,address,usize> usage) on cpu requires nonzero(usage)
{
    address sites = address();
    usize count = 0u64;
    usize capacity = 0u64;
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
            if (emit) {
                if (count == capacity) {
                    usize next_cap = capacity == 0u64 ? 16u64 : capacity * 2u64;
                    u64 bytes = u64(next_cap) * size_of<StoredLocationSite>();
                    sites = sites == address() ? alloc_bytes(bytes) : realloc_bytes(sites, bytes);
                    capacity = next_cap;
                }
                unsafe_position<StoredLocationSite>(relation_cell(sites, count, size_of<StoredLocationSite>())) =
                    StoredLocationSite(event, matched_call);
                count += 1u64;
            }
        }
        memory += 1u64;
    }
    return WalkSlice(sites, count);
}

extern "C" WalkSlice prepare_content_history(WalkSlice uses, WalkSlice calls, usize call_stride, usize call_memory,
    usize call_deferred, cfn<MemoryUseFacts,address,usize> usage) on cpu
    requires nonzero(usage)
{
    address sites = address();
    usize count = 0u64;
    usize capacity = 0u64;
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
        if (use.kind != NON_MEMORY_USE && (first != WALK_END || use.writes_contents != 0)) {
            if (count == capacity) {
                usize next_cap = capacity == 0u64 ? 16u64 : capacity * 2u64;
                u64 bytes = u64(next_cap) * size_of<ContentWriteSite>();
                sites = sites == address() ? alloc_bytes(bytes) : realloc_bytes(sites, bytes);
                capacity = next_cap;
            }
            unsafe_position<ContentWriteSite>(relation_cell(sites, count, size_of<ContentWriteSite>())) =
                ContentWriteSite(memory, first);
            count += 1u64;
        }
        memory += 1u64;
    }
    return WalkSlice(sites, count);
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

extern "C" WalkSlice collect_stored_returns(WalkSlice uses,
    cfn<u32,address,usize> marked) on cpu requires nonzero(marked)
{
    address items = address();
    usize count = 0u64;
    usize capacity = 0u64;
    usize at = 0u64;
    while (at < uses.count) {
        if (marked(uses.data,at) != 0) {
            push_usize_slice(items, count, capacity, at);
        }
        at += 1u64;
    }
    return WalkSlice(items, count);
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

extern "C" WalkSlice collect_address_captures(WalkSlice snapshots, usize snapshot_stride, usize scalar_offset,
    address index, address path, address context, cfn<u32,address,usize,address> candidate,
    cfn<u32,address> query) on cpu
    requires nonzero(candidate) requires nonzero(query)
{
    address items = address();
    usize count = 0u64;
    usize capacity = 0u64;
    usize at = 0u64;
    while (at < snapshots.count) {
        if (read_byte(relation_cell(snapshots.data, at, snapshot_stride), scalar_offset) == SCALAR_U64_TAG) {
            address selected = address();
            u32 kind = candidate(context, at, address_of(selected));
            if (kind == 1) {
                push_usize_slice(items, count, capacity, at);
            } else if (kind == 2 && index != address()) {
                ComparisonCases equal = compare_index_equal(selected, index);
                PathTruth truth = condition_truth_in(address_of(equal), path, query);
                clause_release(equal.no);
                clause_release(equal.yes);
                if (truth == PathTruth::True) {
                    push_usize_slice(items, count, capacity, at);
                }
            }
        }
        at += 1u64;
    }
    return WalkSlice(items, count);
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
    TraversalStack active_scopes;
    TraversalStack source_scopes;
    TraversalStack renamed_scopes;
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

usize advance_lexical_frames(address state, address builder, usize memory,
    cfn<usize,address,usize,usize,usize,address,usize> emit_frame) on cpu
    requires nonzero(emit_frame)
{
    while (unsafe_position<RelationBuild>(state).through < memory) {
        usize at = unsafe_position<RelationBuild>(state).through;
        unsafe_position<RelationBuild>(state).through = at + 1u64;
        TraversalStack runs = unsafe_position<RelationBuild>(state).runs;
        usize parent = runs.length == 0u64 ? WALK_END
            : unsafe_position<PrefixBoundary>(stack_slot(runs.records, runs.length - 1u64, size_of<PrefixBoundary>())).frame;
        usize frame = emit_frame(builder, at, WALK_END, WALK_END, address(), parent);
        if (frame != WALK_END) {
            address slot = traversal_append(unsafe_position<RelationBuild>(state).runs, size_of<PrefixBoundary>());
            unsafe_position<PrefixBoundary>(slot) = PrefixBoundary(at + 1u64, frame);
        }
    }
    TraversalStack runs = unsafe_position<RelationBuild>(state).runs;
    return prefix_after(WalkSlice(runs.records, runs.length), memory);
}

void compute_renamed_scopes(address state) on cpu {
    unsafe_position<RelationBuild>(state).renamed_scopes.length = 0u64;
    TraversalStack source = unsafe_position<RelationBuild>(state).source_scopes;
    TraversalStack active = unsafe_position<RelationBuild>(state).active_scopes;
    usize si = 0u64;
    usize ai = 0u64;
    while (si < source.length) {
        usize scope = unsafe_position<usize>(stack_slot(source.records, si, size_of<usize>()));
        while (ai < active.length
            && unsafe_position<usize>(stack_slot(active.records, ai, size_of<usize>())) < scope)
        {
            ai += 1u64;
        }
        if (ai == active.length
            || unsafe_position<usize>(stack_slot(active.records, ai, size_of<usize>())) != scope)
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
    traversal_stack_drop(unsafe_position<RelationBuild>(state).active_scopes);
    traversal_stack_drop(unsafe_position<RelationBuild>(state).source_scopes);
    traversal_stack_drop(unsafe_position<RelationBuild>(state).renamed_scopes);
    free_bytes(state);
}

extern "C" void push_relation_scope(address list, usize scope) on cpu {
    address slot = traversal_append(unsafe_position<TraversalStack>(list), size_of<usize>());
    unsafe_position<usize>(slot) = scope;
}

extern "C" void enqueue_relation_key(address state, usize id, address key, address context,
    cfn<void,address,usize,address> expand) on cpu requires nonzero(expand)
{
    address slot = traversal_append(unsafe_position<RelationBuild>(state).pending_keys, size_of<PendingKey>());
    unsafe_position<PendingKey>(slot) = PendingKey(id, key);
    drain_relation_keys(state, context, expand);
}

extern "C" ReadFrameResult build_read_frame(address state, address builder, address function,
    WalkSlice uses, usize use_stride, usize use_path, usize memory,
    cfn<usize,address,usize,usize,usize,address,usize> emit_frame,
    cfn<void,address,usize,address> active_scopes,
    cfn<CarriedScope,address,usize> carried_scope,
    cfn<u32,address,usize> memory_facts,
    cfn<usize,address,usize,usize,usize,u32> apply_frame,
    cfn<u32,address> query) on cpu
    requires nonzero(emit_frame) requires nonzero(active_scopes) requires nonzero(carried_scope)
    requires nonzero(memory_facts) requires nonzero(apply_frame) requires nonzero(query)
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

    usize lexical_count = advance_lexical_frames(state, builder, memory, emit_frame);

    unsafe_position<RelationBuild>(state).active_scopes.length = 0u64;
    active_scopes(function, memory, address_of(unsafe_position<RelationBuild>(state).active_scopes));

    usize parent = WALK_END;
    bool carried = false;
    usize si = 0u64;
    while (si < unsafe_position<RelationBuild>(state).active_scopes.length) {
        usize scope = unsafe_position<usize>(stack_slot(
            unsafe_position<RelationBuild>(state).active_scopes.records, si, size_of<usize>()));
        CarriedScope history = carried_scope(function, scope);
        usize at = history.first;
        while (at < history.end) {
            u32 facts = memory_facts(function, at);
            if ((facts & WRITES_MEMORY) != 0 && (facts & (HAS_WRITTEN_VALUE | HAS_ADDRESS_FIELDS)) != HAS_WRITTEN_VALUE) {
                unsafe_position<RelationBuild>(state).source_scopes.length = 0u64;
                active_scopes(function, at, address_of(unsafe_position<RelationBuild>(state).source_scopes));
                compute_renamed_scopes(state);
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
                                linked = apply_frame(builder, memory, parent, source_frame, 0);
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
                        source_frame = emit_frame(builder, at, memory, scope, address_of(prior), parent);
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
        unsafe_position<RelationBuild>(state).source_scopes.length = 0u64;
        active_scopes(function, pf_memory, address_of(unsafe_position<RelationBuild>(state).source_scopes));
        compute_renamed_scopes(state);
        TraversalStack ren = unsafe_position<RelationBuild>(state).renamed_scopes;
        usize source_frame = run.frame;
        if (ren.length != 0u64) {
            WalkSlice renamed = WalkSlice(ren.records, ren.length);
            u64 found = find_bound_write(state, pf_memory, WALK_END, renamed);
            if (found != 0u64) {
                source_frame = unsafe_position<BoundWriteEntry>(stack_slot(
                    unsafe_position<RelationBuild>(state).bound_rows.records, found - 1u64, size_of<BoundWriteEntry>())).frame;
            } else {
                source_frame = emit_frame(builder, pf_memory, memory, WALK_END, address(), WALK_END);
                store_bound_write(state, pf_memory, WALK_END, renamed, source_frame);
            }
        }
        if (source_frame != WALK_END) {
            parent = apply_frame(builder, memory, parent, source_frame, 1);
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

extern "C" void finish_read_frame(address state, address context, usize target, u32 carried,
    cfn<void,address,usize,address> expand, cfn<void,address,usize> mark_variable) on cpu
    requires nonzero(expand) requires nonzero(mark_variable)
{
    if (carried != 0 && target != WALK_END) {
        mark_variable(context, target);
    }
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
