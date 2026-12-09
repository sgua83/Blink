module bootstrap.relation_order;
import bootstrap.clause_storage;
import bootstrap.compiled_relation;
import bootstrap.ordered_tree;
import bootstrap.contract_codec;
import bootstrap.call_projection;

extern "C" u32 expand_initial_definition(address context, usize count, InitialDefinitionHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.begin) requires nonzero(host.edge)
{
    usize index = 0u64;
    while (index < count && host.initial(context,index) == 0) {
        index += 1u64;
    }
    if (index == count) { return 0; }
    host.begin(context,index);
    while (index < count) {
        host.edge(context,index);
        index += 1u64;
    }
    return 1;
}

extern "C" void collect_initial_bindings(address context, usize count, cfn<void,address,usize> visit) on cpu
    requires nonzero(visit) {
    usize index = 0u64;
    while (index < count) {
        visit(context,index);
        index += 1u64;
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

extern "C" u32 replay_initial_write(address context, address path, InitialWrite write, u32 publish,
    InitialReplayHost host) on cpu requires nonzero(host.target) requires nonzero(host.field)
    requires nonzero(host.emit) requires nonzero(host.advance) requires nonzero(host.both) requires nonzero(host.either) {
    let opaque = write.fields.data == address();
    let publishes = publish != 0;
    address hit = clause_impossible();
    address miss = clause_impossible();
    bool stopped = false;

    FactCursor rows = ordered_tree_cursor(write.targets, write.stride);
    while (true) {
        let entry = ordered_tree_step(write.targets, write.stride, address_of(rows), 0);
        if (entry == address()) { break; }
        let when = unsafe_position<address>(unsafe_address(address_bits(entry) + write.condition));
        let active = host.both(unsafe_position<address>(path), when);
        let selected = host.both(active, unsafe_position<address>(write.yes));
        clause_release(active);

        let target = host.target(context, entry, address_of(selected), u32(opaque));
        bool covered = false;
        if (target == InitialTarget::External) {
            if (publishes) { host.emit(context, WALK_END, address_of(selected)); }
            else { stopped = true; }
        } else if (target == InitialTarget::Fields) {
            usize field = 0u64;
            while (field < write.fields.count) {
                let current = host.field(context, write.fields.data, field, address_of(selected));
                if (current.coverage != InitialCoverage::Disjoint) {
                    if (!publishes) { stopped = true; break; }
                    let value = current.coverage == InitialCoverage::Complete ? current.value : WALK_END;
                    host.emit(context, value, address_of(selected));
                    let combined = host.either(hit, selected);
                    clause_release(hit);
                    hit = combined;
                    covered = covered || current.coverage == InitialCoverage::Complete;
                }
                field += 1u64;
            }
        }
        if (publishes && !opaque && target != InitialTarget::Impossible && !covered) {
            let combined = host.either(miss, selected);
            clause_release(miss);
            miss = combined;
        }
        clause_release(selected);
        if (stopped) { break; }
    }

    if (publishes && !opaque) { host.advance(context, write.no, address_of(hit), address_of(miss)); }
    clause_release(hit);
    clause_release(miss);
    return stopped ? REPLAY_STOP : 0;
}

u32 replay_selected_content_write(address context,address yes,WalkSlice fields,ReadReplayHost host)
    on cpu requires nonzero(host.path) requires nonzero(host.bound) requires nonzero(host.targets)
    requires nonzero(host.target) requires nonzero(host.field) requires nonzero(host.add)
    requires nonzero(host.publish) requires nonzero(host.either) {
    if (fields.count != 0u64 && host.bound(context) != 0) {
        bool matched = false;
        usize field = 0u64;
        while (field < fields.count) {
            let candidate = host.field(context,fields.data,field,address());
            if (candidate.coverage == ReadReplayCoverage::Complete) {
                matched = true;
                if (host.add(context,candidate.value,address()) == 0) {
                    host.publish(context,address(),0);
                    return REPLAY_FINISH_FRAME;
                }
            }
            field += 1u64;
        }
        if (matched) {
            host.publish(context,address(),0);
            return 0;
        }
    }

    let targets = host.targets(context);
    if (targets.empty != 0) { return REPLAY_STOP; }
    address miss = clause_impossible();
    u32 decision = 0;
    bool delayed = false;
    let opaque = fields.data == address();
    FactCursor rows = ordered_tree_cursor(targets.tree,targets.stride);
    while (true) {
        let entry = ordered_tree_step(targets.tree,targets.stride,address_of(rows),0);
        if (entry == address()) { break; }
        let when = unsafe_address(address_bits(entry) + targets.condition);
        let selected = host.path(address_of(yes),when,1);
        if (selected == address()) { continue; }

        let target = host.target(context,entry,address_of(selected),u32(opaque));
        bool covered = false;
        if (target == InitialTarget::Fields) {
            usize field = 0u64;
            while (field < fields.count) {
                let candidate = host.field(context,fields.data,field,address_of(selected));
                if (candidate.coverage == ReadReplayCoverage::Partial || candidate.coverage == ReadReplayCoverage::Complete) {
                    let value = candidate.coverage == ReadReplayCoverage::Complete ? candidate.value : WALK_END;
                    if (host.add(context,value,address_of(selected)) == 0) {
                        decision = REPLAY_FINISH_FRAME;
                        break;
                    }
                    covered = covered || candidate.coverage == ReadReplayCoverage::Complete;
                } else if (candidate.coverage == ReadReplayCoverage::Delayed) {
                    delayed = true;
                }
                field += 1u64;
            }
        } else if (target == InitialTarget::External) {
            host.add(context,WALK_END,address_of(selected));
        }
        if (!covered) {
            let combined = host.either(miss,selected);
            clause_release(miss);
            miss = combined;
        }
        clause_release(selected);
    }

    host.publish(context,address_of(miss),u32(delayed));
    clause_release(miss);
    return decision;
}

extern "C" u32 replay_content_write(address context,address path,address written,WalkSlice fields,ReadReplayHost host)
    on cpu requires nonzero(host.path) requires nonzero(host.bound) requires nonzero(host.targets)
    requires nonzero(host.target) requires nonzero(host.field) requires nonzero(host.add)
    requires nonzero(host.publish) requires nonzero(host.either) {
    let selected = host.path(path,written,0);
    if (selected == address()) { return 0; }
    let decision = replay_selected_content_write(context,selected,fields,host);
    clause_release(selected);
    return decision;
}

const u32 WRITES_MEMORY = 1;
const u32 HAS_WRITTEN_VALUE = 2;
const u32 HAS_ADDRESS_FIELDS = 4;
extern "C" u32 has_carried_writes(address function, address scopes, CarriedWriteHost host) on cpu
    requires nonzero(host.next_scope) requires nonzero(host.history)
    requires nonzero(host.memory_facts) requires nonzero(host.possible)
{
    usize scope = host.next_scope(scopes);
    while (scope != WALK_END) {
        CarriedScope history = host.history(function,scope);
        usize at = history.first;
        while (at < history.end) {
            u32 facts = host.memory_facts(function,at);
            if ((facts & WRITES_MEMORY) != 0 && (facts & (HAS_WRITTEN_VALUE | HAS_ADDRESS_FIELDS)) != HAS_WRITTEN_VALUE) {
                if (host.possible(function,at,history.backedge) != 0) { return 1; }
            }
            at += 1u64;
        }
        scope = host.next_scope(scopes);
    }
    return 0;
}

// History registers describe earlier iterations, outside the physical register index range.
const usize HISTORY_REGISTER = 9223372036854775808u64;

void write_history_scope(address function, address output, usize scope, HistoryBindingsHost host) on cpu
    requires nonzero(host.registers) requires nonzero(host.insert)
{
    HistoryRegisters range = host.registers(function,scope);
    usize index = range.first;
    while (index < range.end) {
        host.insert(output,index,index | HISTORY_REGISTER);
        index += 1u64;
    }
}

extern "C" void write_history_bindings(address function, address output, address source, address active,
    usize prior, HistoryBindingsHost host) on cpu
    requires nonzero(host.next_scope) requires nonzero(host.registers) requires nonzero(host.insert)
{
    usize current = host.next_scope(active);
    usize scope = host.next_scope(source);
    while (scope != WALK_END) {
        while (current < scope) {
            current = host.next_scope(active);
        }
        if (scope != current) {
            write_history_scope(function,output,scope,host);
        }
        scope = host.next_scope(source);
    }
    if (prior != WALK_END) {
        write_history_scope(function,output,prior,host);
    }
}

usize first_memory_call(WalkSlice calls, usize memory,
    cfn<MemoryCallFacts,address,usize> facts) on cpu
    requires nonzero(facts)
{
    usize first = 0u64;
    usize end = calls.count;
    while (first < end) {
        usize middle = first + (end - first) / 2u64;
        if (facts(calls.data,middle).memory < memory) {
            first = middle + 1u64;
        } else {
            end = middle;
        }
    }
    return first;
}

extern "C" usize find_memory_call(WalkSlice calls, usize memory, u32 immediate,
    cfn<MemoryCallFacts,address,usize> facts) on cpu
    requires nonzero(facts)
{
    usize first = first_memory_call(calls,memory,facts);

    while (first < calls.count) {
        MemoryCallFacts call = facts(calls.data,first);
        if (call.memory != memory) { break; }
        if (immediate == 0 || call.deferred == 0) { return first; }
        first += 1u64;
    }
    return WALK_END;
}

const u32 NON_MEMORY_USE = 0;
const u32 CALL_MEMORY_USE = 2;

bool belongs_to_memory_call(MemoryUseFacts use, usize target) on cpu {
    return use.kind == CALL_MEMORY_USE && use.target == target;
}

extern "C" u32 any_call_memory_write(
    WalkSlice uses, usize first, u32 related, address test,
    cfn<MemoryUseFacts,address,usize> usage, cfn<u32,address,usize> overlaps
) on cpu requires nonzero(usage) requires nonzero(overlaps)
{
    if (overlaps(test,first) != 0) { return 1; }
    if (related == 0) { return 0; }
    usize index = first + 1u64;
    while (index < uses.count) {
        if (!belongs_to_memory_call(usage(uses.data,index),first)) { break; }
        if (overlaps(test,index) != 0) { return 1; }
        index += 1u64;
    }
    return 0;
}

extern "C" usize next_memory_event(WalkSlice uses, WalkSlice calls, address cursor, MemoryEventHost host) on cpu
    requires nonzero(host.usage) requires nonzero(host.call)
{
    MemoryEventCursor state = unsafe_position<MemoryEventCursor>(cursor);
    usize first = state.next_use;
    state.next_use += 1u64;
    MemoryUseFacts event = host.usage(uses.data,first);
    usize call = WALK_END;

    if (event.kind != NON_MEMORY_USE) {
        while (state.next_call < calls.count && state.call_memory == WALK_END) {
            MemoryCallFacts next = host.call(calls.data,state.next_call);
            if (next.deferred != 0) {
                state.next_call += 1u64;
            } else {
                state.call_memory = next.memory;
            }
        }
        if (state.call_memory == first) {
            call = state.next_call;
            state.next_call += 1u64;
            state.call_memory = WALK_END;
        } else if (event.kind == CALL_MEMORY_USE) {
            while (state.next_use < uses.count) {
                MemoryUseFacts next = host.usage(uses.data,state.next_use);
                if (!belongs_to_memory_call(next,event.target)) { break; }
                state.next_use += 1u64;
            }
        }
    }

    unsafe_position<MemoryEventCursor>(cursor) = state;
    return call;
}

extern "C" void visit_stored_locations(WalkSlice uses, WalkSlice calls, address context, StoredLocationHost host) on cpu
    requires nonzero(host.usage) requires nonzero(host.call) requires nonzero(host.project)
{
    usize call = 0u64;
    usize call_memory = WALK_END;
    usize memory = 0u64;
    while (memory < uses.count) {
        StoredUse event = host.usage(uses.data,memory);
        if (address_bits(event.path) != 0u64) {
            while (call < calls.count) {
                if (call_memory == WALK_END) {
                    call_memory = host.call(calls.data,call).memory;
                }
                if (call_memory >= memory) { break; }
                call += 1u64;
                call_memory = WALK_END;
            }
            if (call_memory == memory) {
                host.project(context,event,call);
            } else if (address_bits(event.direct) != 0u64) {
                host.project(context,event,WALK_END);
            }
        }
        memory += 1u64;
    }
}

extern "C" void prepare_content_history(WalkSlice uses, WalkSlice calls, address context,
    MemoryEventHost host, cfn<void,address,ContentWriteSite> append) on cpu
    requires nonzero(host.usage) requires nonzero(host.call) requires nonzero(append)
{
    usize next_call = 0u64;
    let no_call = MemoryCallFacts(WALK_END,0);
    MemoryCallFacts call = calls.count == 0u64 ? no_call : host.call(calls.data,next_call);
    usize memory = 0u64;
    while (memory < uses.count) {
        let use = host.usage(uses.data,memory);
        usize first = WALK_END;
        while (call.memory <= memory) {
            if (call.memory == memory && call.deferred == 0 && first == WALK_END) {
                first = next_call;
            }
            next_call += 1u64;
            call = next_call == calls.count ? no_call : host.call(calls.data,next_call);
        }
        if (use.kind != NON_MEMORY_USE && (first != WALK_END || use.writes_contents != 0)) {
            append(context,ContentWriteSite(memory,first));
        }
        memory += 1u64;
    }
}

ContentWriteSite write_site(WalkSlice history,usize index) on cpu {
    return unsafe_position<ContentWriteSite>(relation_cell(history.data,index,size_of<ContentWriteSite>()));
}

extern "C" void visit_content_history(WalkSlice history, usize limit, address context,
    cfn<void,address,ContentWriteSite> project) on cpu requires nonzero(project)
{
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
    while (first != 0u64) {
        first -= 1u64;
        project(context,write_site(history,first));
    }
}

extern "C" void collect_stored_returns(WalkSlice uses, address context,
    cfn<u32,address,usize> marked, cfn<void,address,usize> accept) on cpu
    requires nonzero(marked) requires nonzero(accept)
{
    usize at = 0u64;
    while (at < uses.count) {
        if (marked(uses.data,at) != 0) { accept(context,at); }
        at += 1u64;
    }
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

extern "C" void visit_exit_writes(WalkSlice events, usize memory, address context,
    cfn<void,address,usize,usize,usize> visit) on cpu requires nonzero(visit)
{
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
    if (first == events.count) { return; }

    usize start = first == 0u64 ? 0u64 : exit_event_at(events,first - 1u64).end;
    while (first < events.count) {
        ExitEvent event = exit_event_at(events,first);
        visit(context,event.at,start,event.end);
        start = event.end;
        first += 1u64;
    }
}

extern "C" void collect_address_captures(usize count, u32 indexed, address context, CaptureHost host) on cpu
    requires nonzero(host.candidate) requires nonzero(host.same_index) requires nonzero(host.accept)
{
    usize at = 0u64;
    while (at < count) {
        CaptureIndex candidate = host.candidate(context,at);
        if (candidate == CaptureIndex::Whole || candidate == CaptureIndex::Element
            || (candidate == CaptureIndex::Concrete && indexed != 0 && host.same_index(context,at) != 0))
        {
            host.accept(context,at);
        }
        at += 1u64;
    }
}

extern "C" address calloc(usize count, usize bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address data) on cpu from "ucrtbase.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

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
    TraversalStack prefix_frames;
    address write_cache;
    address normalizer;
    usize normalizer_bytes;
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

void label_lexical_frames_internal(WalkSlice runs, address frames, usize count) on cpu {
    usize remaining = count;
    usize index = 0u64;
    while (remaining != 0u64 && index < runs.count) {
        PrefixBoundary run = prefix_boundary(runs,index);
        address place = relation_cell(frames,remaining - 1u64,16u64);
        PrefixBoundary frame = unsafe_position<PrefixBoundary>(place);
        if (run.frame == frame.frame) {
            unsafe_position<PrefixBoundary>(place) = PrefixBoundary(run.memory - 1u64,frame.frame);
            remaining -= 1u64;
        }
        index += 1u64;
    }
}

usize advance_lexical_frame(address state, address builder, usize memory,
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
    usize end = prefix_after(WalkSlice(runs.records, runs.length), memory);
    return end == 0u64 ? WALK_END
        : unsafe_position<PrefixBoundary>(stack_slot(runs.records, end - 1u64, size_of<PrefixBoundary>())).frame;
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

extern "C" address create_relation_build(address write_cache, usize normalizer_bytes) on cpu {
    address state = calloc(1u64, size_of<RelationBuild>());
    if (state == address()) { abort(); }
    unsafe_position<RelationBuild>(state).write_cache = retain_call_write_cache(write_cache);
    unsafe_position<RelationBuild>(state).normalizer_bytes = normalizer_bytes;
    return state;
}

extern "C" address relation_build_write_cache(address state) on cpu {
    return unsafe_position<RelationBuild>(state).write_cache;
}

extern "C" address relation_build_normalizer(address state) on cpu {
    address norm = unsafe_position<RelationBuild>(state).normalizer;
    if (norm == address()) {
        usize bytes = unsafe_position<RelationBuild>(state).normalizer_bytes;
        norm = calloc(1u64, bytes);
        if (norm == address()) { abort(); }
        start_contract_normalizer(norm);
        unsafe_position<RelationBuild>(state).normalizer = norm;
    }
    return norm;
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
    address norm = unsafe_position<RelationBuild>(state).normalizer;
    if (norm != address()) {
        drop_contract_normalizer(norm);
        free(norm);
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
    traversal_stack_drop(unsafe_position<RelationBuild>(state).prefix_frames);
    free(state);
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
    usize memory, ReadFrameHost host) on cpu
    requires nonzero(host.emit_frame) requires nonzero(host.frame_parent)
    requires nonzero(host.active_scopes) requires nonzero(host.carried_scope)
    requires nonzero(host.memory_facts) requires nonzero(host.apply_frame)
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

    usize current = advance_lexical_frame(state, builder, memory, host.emit_frame);
    unsafe_position<RelationBuild>(state).prefix_frames.length = 0u64;
    while (current != WALK_END) {
        address slot = traversal_append(unsafe_position<RelationBuild>(state).prefix_frames, size_of<PrefixBoundary>());
        unsafe_position<PrefixBoundary>(slot) = PrefixBoundary(WALK_END, current);
        current = host.frame_parent(builder, current);
    }
    TraversalStack runs = unsafe_position<RelationBuild>(state).runs;
    TraversalStack pframes = unsafe_position<RelationBuild>(state).prefix_frames;
    label_lexical_frames_internal(WalkSlice(runs.records, runs.length), pframes.records, pframes.length);

    unsafe_position<RelationBuild>(state).active_scopes.length = 0u64;
    host.active_scopes(function, memory, address_of(unsafe_position<RelationBuild>(state).active_scopes));

    usize parent = WALK_END;
    bool carried = false;
    usize si = 0u64;
    while (si < unsafe_position<RelationBuild>(state).active_scopes.length) {
        usize scope = unsafe_position<usize>(stack_slot(
            unsafe_position<RelationBuild>(state).active_scopes.records, si, size_of<usize>()));
        CarriedScope history = host.carried_scope(function, scope);
        usize at = history.first;
        while (at < history.end) {
            u32 facts = host.memory_facts(function, at);
            if ((facts & WRITES_MEMORY) != 0 && (facts & (HAS_WRITTEN_VALUE | HAS_ADDRESS_FIELDS)) != HAS_WRITTEN_VALUE) {
                unsafe_position<RelationBuild>(state).source_scopes.length = 0u64;
                host.active_scopes(function, at, address_of(unsafe_position<RelationBuild>(state).source_scopes));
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
                                linked = host.apply_frame(builder, memory, parent, source_frame, address());
                                store_carried_link(state, parent, source_frame, linked);
                            }
                            parent = linked;
                        }
                    }
                } else {
                    source_frame = host.emit_frame(builder, at, memory, scope, history.backedge, parent);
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
    usize remaining = unsafe_position<RelationBuild>(state).prefix_frames.length;
    while (remaining != 0u64) {
        remaining -= 1u64;
        PrefixBoundary pf = unsafe_position<PrefixBoundary>(stack_slot(
            unsafe_position<RelationBuild>(state).prefix_frames.records, remaining, size_of<PrefixBoundary>()));
        unsafe_position<RelationBuild>(state).source_scopes.length = 0u64;
        host.active_scopes(function, pf.memory, address_of(unsafe_position<RelationBuild>(state).source_scopes));
        compute_renamed_scopes(state);
        TraversalStack ren = unsafe_position<RelationBuild>(state).renamed_scopes;
        usize source_frame = pf.frame;
        if (ren.length != 0u64) {
            WalkSlice renamed = WalkSlice(ren.records, ren.length);
            u64 found = find_bound_write(state, pf.memory, WALK_END, renamed);
            if (found != 0u64) {
                source_frame = unsafe_position<BoundWriteEntry>(stack_slot(
                    unsafe_position<RelationBuild>(state).bound_rows.records, found - 1u64, size_of<BoundWriteEntry>())).frame;
            } else {
                source_frame = host.emit_frame(builder, pf.memory, memory, WALK_END, address(), WALK_END);
                store_bound_write(state, pf.memory, WALK_END, renamed, source_frame);
            }
        }
        if (source_frame != WALK_END) {
            parent = host.apply_frame(builder, memory, parent, source_frame, relation_build_normalizer(state));
            address slot = traversal_append(unsafe_position<RelationBuild>(state).replayed, size_of<usize>());
            unsafe_position<usize>(slot) = pf.memory;
        }
    }

    usize replayed_count = unsafe_position<RelationBuild>(state).replayed.length - replayed_start;
    usize row_index = unsafe_position<RelationBuild>(state).read_rows.length;
    address row_slot = traversal_append(unsafe_position<RelationBuild>(state).read_rows, size_of<ReadFrameEntry>());
    unsafe_position<ReadFrameEntry>(row_slot) = ReadFrameEntry(parent, u32(carried), 0, replayed_start, replayed_count);
    hash_table_bind(address_of(unsafe_position<RelationBuild>(state).read_frames), memory, row_index + 1u64);
    address replayed = replayed_count == 0u64 ? address()
        : stack_slot(unsafe_position<RelationBuild>(state).replayed.records, replayed_start, size_of<usize>());
    return ReadFrameResult(parent, u32(carried), 1, WalkSlice(replayed, replayed_count));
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
