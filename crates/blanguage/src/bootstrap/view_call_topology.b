module bootstrap.view_call_topology;
import blink.windows.native_rows;

struct CallWork { address states; address visits; address active; };

address cell(address data, usize index, u64 stride) on cpu {
    return unsafe_address(address_bits(data) + u64(index) * stride);
}

struct CallNode {
    usize index;
    usize low;
};

struct CallVisit {
    usize node;
    usize next;
    u64 self_call;
};

CallRange call_row(CallGraph graph, usize node) on cpu {
    return unsafe_position<CallRange>(cell(graph.rows, node, size_of<CallRange>()));
}

address call_reader_range(address ranges, usize callee) on cpu {
    return cell(ranges, callee, size_of<CallRange>());
}

extern "C" void index_call_readers(CallGraph graph, address sites, address ranges, address readers) on cpu {
    usize edge=0u64;
    usize edges=graph.count==0u64 ? 0u64 : call_row(graph,graph.count-1u64).end;
    while (edge<edges) {
        let callee=unsafe_position<usize>(cell(graph.callees,edge,8u64));
        let slot=call_reader_range(ranges,callee);
        unsafe_position<CallRange>(slot).end+=1u64;
        edge+=1u64;
    }
    usize offset=0u64;
    usize destination=0u64;
    while (destination<graph.count) {
        let slot=call_reader_range(ranges,destination);
        let size=unsafe_position<CallRange>(slot).end;
        unsafe_position<CallRange>(slot)=CallRange(offset,offset);
        offset+=size;
        destination+=1u64;
    }
    usize caller=0u64;
    while (caller<graph.count) {
        let row=call_row(graph,caller);
        edge=row.first;
        while (edge<row.end) {
            let callee=unsafe_position<usize>(cell(graph.callees,edge,8u64));
            let site=unsafe_position<usize>(cell(sites,edge,8u64));
            let range=call_reader_range(ranges,callee);
            let end=unsafe_position<CallRange>(range).end;
            unsafe_position<CallReader>(cell(readers,end,size_of<CallReader>()))=CallReader(caller,site);
            unsafe_position<CallRange>(range).end=end+1u64;
            edge+=1u64;
        }
        caller+=1u64;
    }
}

CallNode call_state(CallWork work, usize node) on cpu {
    return unsafe_position<CallNode>(cell(work.states, node, size_of<CallNode>()));
}

void set_call_state(CallWork work, usize node, CallNode state) on cpu {
    unsafe_position<CallNode>(cell(work.states, node, size_of<CallNode>())) = state;
}

void enter_call(CallGraph graph, CallWork work, usize node, usize index,
                usize depth, usize active) on cpu {
    set_call_state(work, node, CallNode(index, index));
    unsafe_position<usize>(cell(work.active, active, 8u64)) = node;
    unsafe_position<CallVisit>(cell(work.visits, depth, size_of<CallVisit>())) =
        CallVisit(node, call_row(graph, node).first, 0u64);
}

usize call_components(CallGraph graph, CallWork work, address components) on cpu {
    // An index above the last possible discovery is a completed vertex.
    usize closed = graph.count + 1u64;
    usize discovered = 0u64;
    usize active = 0u64;
    usize root = 0u64;
    usize group = 0u64;
    while (root < graph.count) {
        usize first = root;
        root += 1u64;
        if (call_state(work, first).index != 0u64) { continue; }

        discovered += 1u64;
        enter_call(graph, work, first, discovered, 0u64, active);
        active += 1u64;
        usize depth = 1u64;
        while (depth != 0u64) {
            address frame = cell(work.visits, depth - 1u64, size_of<CallVisit>());
            CallVisit visit = unsafe_position<CallVisit>(frame);
            CallNode node = call_state(work, visit.node);
            if (visit.next != call_row(graph, visit.node).end) {
                usize callee = unsafe_position<usize>(cell(graph.callees, visit.next, 8u64));
                visit.next += 1u64;
                if (callee == visit.node) { visit.self_call = 1u64; }
                unsafe_position<CallVisit>(frame) = visit;

                usize index = call_state(work, callee).index;
                if (index == 0u64) {
                    discovered += 1u64;
                    enter_call(graph, work, callee, discovered, depth, active);
                    active += 1u64;
                    depth += 1u64;
                } else if (index < node.low) {
                    set_call_state(work, visit.node, CallNode(node.index, index));
                }
                continue;
            }

            depth -= 1u64;
            if (node.low == node.index) {
                usize member = unsafe_position<usize>(cell(work.active, active - 1u64, 8u64));
                u64 recursive = u64(member != visit.node || visit.self_call != 0u64);
                while (true) {
                    active -= 1u64;
                    member = unsafe_position<usize>(cell(work.active, active, 8u64));
                    unsafe_position<CallComponent>(cell(components, member, size_of<CallComponent>())) =
                        CallComponent(group, recursive);
                    set_call_state(work, member, CallNode(closed, closed));
                    if (member == visit.node) { break; }
                }
                group += 1u64;
            }
            if (depth != 0u64) {
                CallVisit parent = unsafe_position<CallVisit>(cell(work.visits, depth - 1u64, size_of<CallVisit>()));
                CallNode upper = call_state(work, parent.node);
                if (node.low < upper.low) {
                    set_call_state(work, parent.node, CallNode(upper.index, node.low));
                }
            }
        }
    }
    return group;
}

usize component_at(address components, usize node) on cpu {
    return unsafe_position<CallComponent>(cell(components, node, size_of<CallComponent>())).group;
}

usize write_component_edges(CallGraph graph, CallWork work, address components,
                            usize groups, address dependencies) on cpu {
    // The partition is finished. Its active list and states now index members
    // by component and mark the producers of each consumer.
    usize group = 0u64;
    while (group < groups) {
        unsafe_position<usize>(cell(work.active, group, size_of<usize>())) = 0u64;
        group += 1u64;
    }
    usize node = graph.count;
    while (node != 0u64) {
        node -= 1u64;
        let group_head = cell(work.active, component_at(components, node), size_of<usize>());
        set_call_state(work, node, CallNode(unsafe_position<usize>(group_head), 0u64));
        unsafe_position<usize>(group_head) = node + 1u64;
    }

    usize written = 0u64;
    usize consumer = 0u64;
    while (consumer < groups) {
        let marker = consumer + 1u64;
        usize member = unsafe_position<usize>(cell(work.active, consumer, size_of<usize>()));
        while (member != 0u64) {
            let caller = member - 1u64;
            let row = call_row(graph, caller);
            usize edge = row.first;
            while (edge < row.end) {
                let callee = unsafe_position<usize>(cell(graph.callees, edge, size_of<usize>()));
                let producer = component_at(components, callee);
                let state = call_state(work, producer);
                if (producer != consumer && state.low != marker) {
                    set_call_state(work, producer, CallNode(state.index, marker));
                    unsafe_position<ViewDependency>(cell(dependencies, written, size_of<ViewDependency>())) =
                        ViewDependency(producer, consumer);
                    written += 1u64;
                }
                edge += 1u64;
            }
            member = call_state(work, caller).index;
        }
        consumer += 1u64;
    }
    return written;
}

extern "C" CallPlan plan_call_components(CallGraph graph,
    address components, address dependencies) on cpu {
    if (graph.count == 0u64) { return CallPlan(0u64, 0u64); }
    let states = alloc_zeroed(u64(graph.count) * size_of<CallNode>());
    let visits = alloc_bytes(u64(graph.count) * size_of<CallVisit>());
    let active = alloc_bytes(u64(graph.count) * size_of<usize>());
    let work = CallWork(states, visits, active);
    let groups = call_components(graph, work, components);
    let edges = dependencies == address() ? 0u64 :
        write_component_edges(graph, work, components, groups, dependencies);
    free_bytes(active);
    free_bytes(visits);
    free_bytes(states);
    return CallPlan(groups, edges);
}
