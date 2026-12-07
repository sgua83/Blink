module bootstrap.relation_order;
import bootstrap.clause_storage;
import bootstrap.compiled_relation;
import bootstrap.ordered_tree;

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
        && required(address_of(selected),u32(selected == left || selected == right)) != 0) {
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
                    host.emit(context, current.value, address_of(selected));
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
                    if (host.add(context,candidate.value,address_of(selected)) == 0) {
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
const u32 CARRIED_STOP = 2;

extern "C" u32 visit_carried_writes(address function, address scopes, address consumer, CarriedWriteHost host) on cpu
    requires nonzero(host.next_scope) requires nonzero(host.history)
    requires nonzero(host.memory_facts) requires nonzero(host.consider)
{
    bool carried = false;
    usize scope = host.next_scope(scopes);
    while (scope != WALK_END) {
        CarriedScope history = host.history(function,scope);
        usize at = history.first;
        while (at < history.end) {
            u32 facts = host.memory_facts(function,at);
            if ((facts & WRITES_MEMORY) != 0 && (facts & (HAS_WRITTEN_VALUE | HAS_ADDRESS_FIELDS)) != HAS_WRITTEN_VALUE) {
                u32 found = host.consider(function,consumer,scope,at,history.backedge);
                if (found == CARRIED_STOP) { return 1; }
                carried = carried || found != 0;
            }
            at += 1u64;
        }
        scope = host.next_scope(scopes);
    }
    return carried ? 1 : 0;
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

extern "C" usize lexical_frame(address context, usize memory, PrefixHost host) on cpu
    requires nonzero(host.state) requires nonzero(host.emit) requires nonzero(host.publish)
{
    PrefixState prefix = host.state(context);
    while (prefix.through < memory) {
        usize at = prefix.through;
        usize parent = prefix.runs.count == 0u64 ? WALK_END : prefix_boundary(prefix.runs,prefix.runs.count - 1u64).frame;
        usize frame = host.emit(context,at,parent);
        prefix = host.state(context);
        if (frame != WALK_END) {
            // An inner read can advance past the inherited slot before it is published.
            usize slot = at + 1u64;
            usize position = prefix_after(prefix.runs,slot);
            bool restore = slot < prefix.through
                && (position == prefix.runs.count || prefix_boundary(prefix.runs,position).memory != slot + 1u64);
            host.publish(context,position,PrefixBoundary(slot,frame),restore ? 1 : 0,parent);
            prefix = host.state(context);
        }
    }

    usize end = prefix_after(prefix.runs,memory);
    return end == 0u64 ? WALK_END : prefix_boundary(prefix.runs,end - 1u64).frame;
}

extern "C" void label_lexical_frames(WalkSlice runs, address frames, usize count) on cpu {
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

void normalize_relation_items(address context, usize parent, usize count, cfn<void,address,usize,usize> apply) on cpu
    requires nonzero(apply)
{
    usize index = 0u64;
    while (index < count) {
        apply(context,parent,index);
        index += 1u64;
    }
}

extern "C" void normalize_relation_values(address context, usize nodes, usize frames, RelationValueOps ops) on cpu
    requires nonzero(ops.node) requires nonzero(ops.edge)
    requires nonzero(ops.frame) requires nonzero(ops.write)
{
    usize index = 0u64;
    while (index < nodes) {
        usize count = ops.node(context,index);
        normalize_relation_items(context,index,count,ops.edge);
        index += 1u64;
    }

    index = 0u64;
    while (index < frames) {
        usize count = ops.frame(context,index);
        normalize_relation_items(context,index,count,ops.write);
        index += 1u64;
    }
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
