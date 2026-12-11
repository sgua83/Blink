module bootstrap.compiled_relation;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.relation_graph;

const u8 VALUE_LIVE = u8(16);
const u64 REACHABLE = 1u64;
const u64 VARIABLE = 2u64;
const u64 READS = 4u64;
const u32 OP_IDENTITY_TAG = 0;

u32 read_tag_u32(address base, usize offset) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(base) + offset));
}

usize read_usize_at(address base, usize offset) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(base) + offset));
}

void swap_words(address left, address right, usize word_bytes) on cpu {
    usize offset = 0u64;
    while (offset < word_bytes) {
        address l = unsafe_address(address_bits(left) + offset);
        address r = unsafe_address(address_bits(right) + offset);
        u64 tmp = unsafe_position<u64>(l);
        unsafe_position<u64>(l) = unsafe_position<u64>(r);
        unsafe_position<u64>(r) = tmp;
        offset += 8u64;
    }
}

void swap_tail_bytes(address left, address right, usize start, usize total) on cpu {
    usize offset = start;
    while (offset < total) {
        address l = unsafe_address(address_bits(left) + offset);
        address r = unsafe_address(address_bits(right) + offset);
        u8 tmp = unsafe_position<u8>(l);
        unsafe_position<u8>(l) = unsafe_position<u8>(r);
        unsafe_position<u8>(r) = tmp;
        offset += 1u64;
    }
}

void swap_raw_bytes(address left, address right, usize bytes) on cpu {
    usize word_bytes = bytes & ~7u64;
    swap_words(left, right, word_bytes);
    if (word_bytes < bytes) {
        swap_tail_bytes(left, right, word_bytes, bytes);
    }
}

struct Dependencies {
    usize first;
    usize end;
    u64 flags;
    usize slot;
};

struct State {
    usize pending;
    usize users_start;
    usize users_count;
};

struct WalkEdges {
    cfn<WalkEdge,address,usize> edge;
    cfn<u32,address,WalkVisit> mark_frame;
    cfn<void,address,WalkVisit> publish;
};

void walk_frames(address store, address work, WalkSlice edges, u32 frame_read, WalkEdges host) on cpu
    requires nonzero(host.edge) requires nonzero(host.mark_frame) requires nonzero(host.publish)
{
    usize index = 0u64;
    while (index < edges.count) {
        usize frame = host.edge(edges.data, index).frame;
        index += 1u64;
        while (frame != WALK_END && host.mark_frame(work, WalkVisit(frame, frame_read)) != 0) {
            WalkFrame current = relation_store_frame_walk(store, frame);
            frame = current.parent;
            usize item = 0u64;
            while (item < current.writes.count) {
                WalkWrite write = relation_store_write_walk(current.writes.data, item);
                item += 1u64;
                host.publish(work, WalkVisit(write.target, frame_read));
                usize field = 0u64;
                while (field < write.fields.count) {
                    host.publish(work, WalkVisit(relation_store_field_walk(write.fields.data, field), frame_read));
                    field += 1u64;
                }
            }
        }
    }
}

u32 walk_inputs(address store, address work, WalkVisit visit, u32 feedback, WalkEdges host) on cpu
    requires nonzero(host.edge) requires nonzero(host.mark_frame) requires nonzero(host.publish)
{
    WalkSlice edges = relation_store_edges_slice(store, visit.node);
    u32 reads = 0;
    usize index = 0u64;
    while (index < edges.count) {
        WalkEdge edge = host.edge(edges.data, index);
        u32 read = visit.read | (feedback & edge.read);
        reads |= edge.read;
        host.publish(work, WalkVisit(edge.source, read));
        usize capture = 0u64;
        while (capture < edge.captures.count) {
            let binding = unsafe_position<ReadCapture>(relation_cell(edge.captures.data, capture, size_of<ReadCapture>()));
            if (binding.position != WALK_END) { host.publish(work, WalkVisit(binding.position, read)); }
            if (binding.value != WALK_END) { host.publish(work, WalkVisit(binding.value, read)); }
            capture += 1u64;
        }
        index += 1u64;
    }

    walk_frames(store, work, edges, visit.read | (feedback & reads), host);
    return reads;
}

struct ReachMarks {
    address data;
    usize width;
    usize count;
};

struct ReachWork {
    ReachMarks nodes;
    ReachMarks frames;
    address pending;
    usize length;
    usize capacity;
};

address plan_cells(usize count, usize bytes) on cpu {
    if (count == 0u64) { return address(); }
    return alloc_zeroed(count * bytes);
}

ReachWork reach_work(WalkLimits limits) on cpu {
    ReachMarks nodes = ReachMarks(plan_cells(limits.nodes,1u64),limits.nodes,0u64);
    ReachMarks frames = ReachMarks(plan_cells(limits.frames,1u64),limits.frames,0u64);
    return ReachWork(nodes,frames,address(),0u64,0u64);
}

void push_spill_visit(inout ReachWork work, WalkVisit visit) on cpu {
    if (work.length == work.capacity) {
        usize capacity = work.capacity == 0u64 ? 32u64 : work.capacity * 2u64;
        work.pending = realloc_bytes(work.pending, capacity * size_of<WalkVisit>());
        work.capacity = capacity;
    }
    unsafe_position<WalkVisit>(unsafe_address(address_bits(work.pending) + work.length * size_of<WalkVisit>())) = visit;
    work.length += 1u64;
}

void push_visit_fast(inout ReachWork work, address local_buf, inout usize local_len, WalkVisit visit) on cpu {
    u8 bit = visit.read == 0 ? u8(1) : u8(2);
    if ((unsafe_position<u8>(unsafe_address(address_bits(work.nodes.data) + visit.node)) & bit) != u8(0)) { return; }
    if (work.length == 0u64 && local_len < 128u64) {
        unsafe_position<WalkVisit>(unsafe_address(address_bits(local_buf) + local_len * size_of<WalkVisit>())) = visit;
        local_len += 1u64;
    } else {
        push_spill_visit(work, visit);
    }
}

u32 run_traverse_reachable(address graph, inout ReachWork work, address local_buf, usize root, u32 feedback,
    u32 is_view, cfn<WalkEdge,address,usize> edge_fn) on cpu requires nonzero(edge_fn)
{
    unsafe_position<WalkVisit>(local_buf) = WalkVisit(root, 0);
    usize local_len = 1u64;
    u64 local_base = address_bits(local_buf);
    u64 nodes_base = address_bits(work.nodes.data);
    u64 frames_base = address_bits(work.frames.data);

    while (true) {
        WalkVisit visit = WalkVisit(0u64, 0);
        if (work.length != 0u64) {
            work.length -= 1u64;
            visit = unsafe_position<WalkVisit>(unsafe_address(address_bits(work.pending) + work.length * size_of<WalkVisit>()));
        } else if (local_len != 0u64) {
            local_len -= 1u64;
            visit = unsafe_position<WalkVisit>(unsafe_address(local_base + local_len * size_of<WalkVisit>()));
        } else {
            return 0;
        }
        if (visit.node == root && visit.read != 0) { return 1; }
        address nslot = unsafe_address(nodes_base + visit.node);
        u8 nflags = unsafe_position<u8>(nslot);
        u8 nbit = visit.read == 0 ? u8(1) : u8(2);
        if ((nflags & nbit) != u8(0)) { continue; }
        unsafe_position<u8>(nslot) = nflags | nbit;
        work.nodes.count += 1u64;

        WalkSlice edges = is_view != 0 ? relation_view_edges_slice(graph, visit.node)
            : relation_store_edges_slice(graph, visit.node);
        u32 reads = 0;
        usize index = 0u64;
        while (index < edges.count) {
            WalkEdge edge = edge_fn(edges.data, index);
            u32 read = visit.read | (feedback & edge.read);
            reads |= edge.read;
            push_visit_fast(work, local_buf, local_len, WalkVisit(edge.source, read));
            usize capture = 0u64;
            u64 cap_base = address_bits(edge.captures.data);
            while (capture < edge.captures.count) {
                let binding = unsafe_position<ReadCapture>(unsafe_address(cap_base + capture * size_of<ReadCapture>()));
                if (binding.position != WALK_END) { push_visit_fast(work, local_buf, local_len, WalkVisit(binding.position, read)); }
                if (binding.value != WALK_END) { push_visit_fast(work, local_buf, local_len, WalkVisit(binding.value, read)); }
                capture += 1u64;
            }
            index += 1u64;
        }

        u32 frame_read = visit.read | (feedback & reads);
        u8 fbit = frame_read == 0 ? u8(1) : u8(2);
        usize eidx = 0u64;
        while (eidx < edges.count) {
            usize frame = edge_fn(edges.data, eidx).frame;
            eidx += 1u64;
            while (frame != WALK_END) {
                address fslot = unsafe_address(frames_base + frame);
                u8 fflags = unsafe_position<u8>(fslot);
                if ((fflags & fbit) != u8(0)) { break; }
                unsafe_position<u8>(fslot) = fflags | fbit;
                work.frames.count += 1u64;
                WalkFrame current = is_view != 0 ? relation_view_frame_walk(graph, frame)
                    : relation_store_frame_walk(graph, frame);
                frame = current.parent;
                usize item = 0u64;
                while (item < current.writes.count) {
                    WalkWrite write = relation_store_write_walk(current.writes.data, item);
                    item += 1u64;
                    push_visit_fast(work, local_buf, local_len, WalkVisit(write.target, frame_read));
                    usize field = 0u64;
                    while (field < write.fields.count) {
                        push_visit_fast(work, local_buf, local_len, WalkVisit(relation_store_field_walk(write.fields.data, field), frame_read));
                        field += 1u64;
                    }
                }
            }
        }
    }
}

u32 traverse_reachable(address graph, inout ReachWork work, usize root, u32 feedback,
    u32 is_view, cfn<WalkEdge,address,usize> edge_fn) on cpu requires nonzero(edge_fn)
{
    array<WalkVisit, 128> local_buf = array<WalkVisit, 128>(WalkVisit(0u64, 0));
    return run_traverse_reachable(graph, work, address_of(local_buf[0]), root, feedback, is_view, edge_fn);
}

void free_reach_work(ReachWork work) on cpu {
    free_bytes(work.pending);
    free_bytes(work.frames.data);
    free_bytes(work.nodes.data);
}

WalkSlice reachable_ids(ReachMarks marks, address indices) on cpu {
    address data = plan_cells(marks.count,size_of<usize>());
    usize id = 0u64;
    usize count = 0u64;
    while (id < marks.width) {
        if (unsafe_position<u8>(relation_cell(marks.data,id,1u64)) != u8(0)) {
            unsafe_position<usize>(relation_cell(data,count,size_of<usize>())) = id;
            if (indices != address()) {
                // Zero marks an absent ID; reachable IDs keep original order.
                unsafe_position<usize>(relation_cell(indices,id,size_of<usize>())) = count + 1u64;
            }
            count += 1u64;
        }
        id += 1u64;
    }
    return WalkSlice(data,count);
}

extern "C" u32 relation_store_has_read_feedback(address store, usize root,
    cfn<WalkEdge,address,usize> edge_fn) on cpu requires nonzero(edge_fn)
{
    if (relation_store_edges_slice(store, root).count == 0u64) { return 0; }
    WalkLimits limits = relation_store_limits(store);
    if (limits.nodes <= 1024u64 && limits.frames <= 1024u64) {
        array<u8,1024> node_buf = array<u8,1024>(u8(0));
        array<u8,1024> frame_buf = array<u8,1024>(u8(0));
        ReachWork work = ReachWork(ReachMarks(address_of(node_buf[0]), limits.nodes, 0u64),
            ReachMarks(address_of(frame_buf[0]), limits.frames, 0u64), address(), 0u64, 0u64);
        u32 found = traverse_reachable(store, work, root, 1, 0, edge_fn);
        free_bytes(work.pending);
        return found;
    }
    ReachWork work = reach_work(limits);
    u32 found = traverse_reachable(store, work, root, 1, 0, edge_fn);
    free_reach_work(work);
    return found;
}

RelationSelection select_reachable(address graph, WalkLimits limits, usize root, u32 is_view,
    cfn<WalkEdge,address,usize> edge_fn, u32 with_frames) on cpu requires nonzero(edge_fn)
{
    if (limits.nodes <= 1024u64 && limits.frames <= 1024u64) {
        array<u8,1024> node_buf = array<u8,1024>(u8(0));
        array<u8,1024> frame_buf = array<u8,1024>(u8(0));
        ReachWork work = ReachWork(ReachMarks(address_of(node_buf[0]), limits.nodes, 0u64),
            ReachMarks(address_of(frame_buf[0]), limits.frames, 0u64), address(), 0u64, 0u64);
        traverse_reachable(graph, work, root, 0, is_view, edge_fn);
        let node_indices = with_frames != 0 ? plan_cells(limits.nodes, size_of<usize>()) : address();
        let frame_indices = with_frames != 0 ? plan_cells(limits.frames, size_of<usize>()) : address();
        let nodes = reachable_ids(work.nodes, node_indices);
        let frames = with_frames != 0 ? reachable_ids(work.frames, frame_indices) : WalkSlice(address(), 0u64);
        free_bytes(work.pending);
        return RelationSelection(nodes, frames, root, WalkSlice(node_indices, limits.nodes), frame_indices);
    }
    ReachWork work = reach_work(limits);
    traverse_reachable(graph, work, root, 0, is_view, edge_fn);
    let node_indices = with_frames != 0 ? plan_cells(limits.nodes, size_of<usize>()) : address();
    let frame_indices = with_frames != 0 ? plan_cells(limits.frames, size_of<usize>()) : address();
    let nodes = reachable_ids(work.nodes, node_indices);
    let frames = with_frames != 0 ? reachable_ids(work.frames, frame_indices) : WalkSlice(address(), 0u64);
    free_reach_work(work);
    return RelationSelection(nodes, frames, root, WalkSlice(node_indices, limits.nodes), frame_indices);
}

RelationSelection relation_store_reachable(address store, usize root,
    cfn<WalkEdge,address,usize> edge_fn, u32 with_frames) on cpu requires nonzero(edge_fn)
{
    return select_reachable(store, relation_store_limits(store), root, 0, edge_fn, with_frames);
}

void release_reachable(RelationSelection selection) on cpu {
    free_bytes(selection.frame_indices);
    free_bytes(selection.node_indices.data);
    free_bytes(selection.frames.data);
    free_bytes(selection.nodes.data);
}

u32 visit_marked_nodes(ReachMarks marks, address context, cfn<u32,address,usize> visit) on cpu
    requires nonzero(visit)
{
    usize id = 0u64;
    while (id < marks.width) {
        if (unsafe_position<u8>(relation_cell(marks.data, id, 1u64)) != u8(0)) {
            if (visit(context, id) != 0) { return 1; }
        }
        id += 1u64;
    }
    return 0;
}

extern "C" u32 relation_store_visit_reachable(address store, usize root,
    cfn<WalkEdge,address,usize> edge_fn, address context,
    cfn<u32,address,usize> visit) on cpu requires nonzero(edge_fn) requires nonzero(visit)
{
    ReachWork work = reach_work(relation_store_limits(store));
    traverse_reachable(store, work, root, 0, 0, edge_fn);
    u32 hit = visit_marked_nodes(work.nodes, context, visit);
    free_reach_work(work);
    return hit;
}


struct PlanDependencies {
    address nodes;
    address frames;
    address values;
    usize length;
    usize capacity;
    usize stamp;
    address rows;
    address discovered;
    usize count;
};

extern "C" u32 mark_plan_frame(address context,WalkVisit visit) on cpu {
    let plan = unsafe_position<PlanDependencies>(context);
    let marking = relation_cell(plan.frames,visit.node,size_of<usize>());
    if (unsafe_position<usize>(marking) == plan.stamp) { return 0; }
    unsafe_position<usize>(marking) = plan.stamp;
    return 1;
}

extern "C" void publish_plan_dependency(address context,WalkVisit visit) on cpu {
    let plan = unsafe_position<PlanDependencies>(context);
    let marking = relation_cell(plan.nodes,visit.node,size_of<usize>());
    if (unsafe_position<usize>(marking) == plan.stamp) { return; }
    unsafe_position<usize>(marking) = plan.stamp;

    if (plan.discovered != address()) {
        let row = relation_cell(plan.rows,visit.node,size_of<Dependencies>());
        if ((unsafe_position<Dependencies>(row).flags & REACHABLE) == 0u64) {
            unsafe_position<Dependencies>(row).flags = REACHABLE;
            unsafe_position<usize>(relation_cell(plan.discovered,plan.count,size_of<usize>())) = visit.node;
            unsafe_position<PlanDependencies>(context).count = plan.count + 1u64;
        }
    }

    if (plan.length == plan.capacity) {
        let capacity = plan.capacity == 0u64 ? 8u64 : plan.capacity * 2u64;
        let values = realloc_bytes(plan.values,capacity * size_of<usize>());
        unsafe_position<PlanDependencies>(context).values = values;
        unsafe_position<PlanDependencies>(context).capacity = capacity;
    }
    let values = unsafe_position<PlanDependencies>(context).values;
    unsafe_position<usize>(relation_cell(values,plan.length,size_of<usize>())) = visit.node;
    unsafe_position<PlanDependencies>(context).length = plan.length + 1u64;
}

extern "C" EvaluationPlan relation_store_prepare_plan(address store, usize root, usize stride,
    cfn<WalkEdge,address,usize> edge_fn) on cpu requires nonzero(edge_fn)
{
    WalkLimits limits = relation_store_limits(store);
    let rows = plan_cells(limits.nodes, size_of<Dependencies>());
    let ready = plan_cells(limits.nodes, size_of<usize>());
    let evaluate = root != WALK_END;
    let discovered = evaluate ? ready : address();
    PlanDependencies dependencies = PlanDependencies(plan_cells(limits.nodes, size_of<usize>()),
        plan_cells(limits.frames, size_of<usize>()), address(), 0u64, 0u64, 0u64, rows, discovered,
        evaluate ? 1u64 : limits.nodes);
    if (evaluate) {
        unsafe_position<Dependencies>(relation_cell(rows, root, size_of<Dependencies>())).flags = REACHABLE;
        unsafe_position<usize>(ready) = root;
    }
    let pending = address_of(dependencies);
    let edges = WalkEdges(edge_fn, c_function(mark_plan_frame), c_function(publish_plan_dependency));
    usize ordinary_count = 0u64;
    usize index = 0u64;
    while (index < dependencies.count) {
        let id = evaluate ? unsafe_position<usize>(relation_cell(ready, index, size_of<usize>())) : index;
        let bound = relation_store_is_var(store, id);
        if (bound == 0) { ordinary_count += 1u64; }
        let first = dependencies.length;
        u64 flags = REACHABLE | (bound != 0 ? VARIABLE : 0u64);
        if (evaluate || bound == 0) {
            dependencies.stamp = id + 1u64;
            let reads = walk_inputs(store, pending, WalkVisit(id, 0), 0, edges);
            if (evaluate && reads != 0) { flags |= READS; }
        }
        unsafe_position<Dependencies>(relation_cell(rows, id, size_of<Dependencies>())) =
            Dependencies(first, dependencies.length, flags, index);
        index += 1u64;
    }
    free_bytes(dependencies.frames);
    free_bytes(dependencies.nodes);

    let input = Input(rows, dependencies.values, limits.nodes);
    let work = Workspace(plan_cells(limits.nodes, size_of<State>()),
        plan_cells(dependencies.length, size_of<usize>()), ready);
    let flags = evaluate ? plan_cells(limits.nodes, 1u64) : address();
    let inputs = evaluate ? plan_cells(dependencies.count, size_of<usize>()) : address();
    let values = evaluate ? plan_cells(dependencies.count, stride) : address();
    return EvaluationPlan(input, work, flags, inputs, ordinary_count, values, stride, dependencies.count);
}


extern "C" void release_relation_plan(EvaluationPlan plan,cfn<void,address> release) on cpu
    requires nonzero(release)
{
    if (plan.values != address()) {
        usize id = 0u64;
        while (id < plan.graph.count) {
            if ((unsafe_position<u8>(relation_cell(plan.schedule_flags,id,1u64)) & VALUE_LIVE) != u8(0)) {
                let row = unsafe_position<Dependencies>(relation_cell(plan.graph.rows,id,size_of<Dependencies>()));
                release(relation_cell(plan.values,row.slot,plan.stride));
            }
            id += 1u64;
        }
    }
    free_bytes(plan.values);
    free_bytes(plan.inputs);
    free_bytes(plan.schedule_flags);
    free_bytes(plan.work.ready);
    free_bytes(plan.work.users);
    free_bytes(plan.work.states);
    free_bytes(plan.graph.dependencies);
    free_bytes(plan.graph.rows);
}

Dependencies input_row(Input input, usize index) on cpu {
    return unsafe_position<Dependencies>(relation_cell(input.rows, index, size_of<Dependencies>()));
}

bool ordinary(Dependencies row) on cpu {
    return (row.flags & (REACHABLE | VARIABLE)) == REACHABLE;
}

usize dependency(Input input, usize index) on cpu {
    return unsafe_position<usize>(relation_cell(input.dependencies, index, 8u64));
}

State state(Workspace work, usize index) on cpu {
    return unsafe_position<State>(relation_cell(work.states, index, size_of<State>()));
}

void store_state(Workspace work, usize index, State row) on cpu {
    unsafe_position<State>(relation_cell(work.states, index, size_of<State>())) = row;
}

void initialize(Input input, Workspace work) on cpu {
    usize index = 0u64;
    while (index < input.count) {
        usize id = index;
        index += 1u64;
        Dependencies source = input_row(input, id);
        if ((source.flags & REACHABLE) == 0u64) { continue; }
        bool is_ordinary = ordinary(source);
        usize pending = 0u64;
        usize edge = source.first;
        while (edge < source.end) {
            usize producer = dependency(input, edge);
            edge += 1u64;
            State upstream = state(work, producer);
            upstream.users_count += 1u64;
            store_state(work, producer, upstream);
            if (is_ordinary && (input_row(input, producer).flags & VARIABLE) == 0u64) {
                pending += 1u64;
            }
        }
        if (is_ordinary) {
            State row = state(work, id);
            row.pending = pending;
            store_state(work, id, row);
        }
    }

    usize start = 0u64;
    index = 0u64;
    while (index < input.count) {
        State row = state(work, index);
        row.users_start = start;
        start += row.users_count;
        row.users_count = 0u64;
        store_state(work, index, row);
        index += 1u64;
    }
}

usize connect(Input input, Workspace work) on cpu {
    usize ready = 0u64;
    usize index = 0u64;
    while (index < input.count) {
        usize id = index;
        index += 1u64;
        Dependencies source = input_row(input, id);
        if ((source.flags & REACHABLE) == 0u64) { continue; }
        if (ordinary(source) && state(work, id).pending == 0u64) {
            unsafe_position<usize>(relation_cell(work.ready, ready, 8u64)) = id;
            ready += 1u64;
        }
        usize edge = source.first;
        while (edge < source.end) {
            usize producer = dependency(input, edge);
            edge += 1u64;
            State upstream = state(work, producer);
            unsafe_position<usize>(relation_cell(work.users, upstream.users_start + upstream.users_count, 8u64)) = id;
            upstream.users_count += 1u64;
            store_state(work, producer, upstream);
        }
    }
    return ready;
}


struct FeedbackMark {
    usize order;
    usize low;
};

struct FeedbackVisit {
    usize id;
    usize next;
};

struct FeedbackWalk {
    address marks;
    address visits;
    address members;
    usize order;
    usize depth;
    usize length;
};

address feedback_mark(FeedbackWalk walk,usize id) on cpu {
    return relation_cell(walk.marks,id,size_of<FeedbackMark>());
}

void enter_feedback_node(Input input,inout FeedbackWalk walk,usize id) on cpu {
    walk.order += 1u64;
    unsafe_position<FeedbackMark>(feedback_mark(walk,id)) = FeedbackMark(walk.order,walk.order);
    unsafe_position<FeedbackVisit>(relation_cell(walk.visits,walk.depth,size_of<FeedbackVisit>())) = FeedbackVisit(id,input_row(input,id).first);
    unsafe_position<usize>(relation_cell(walk.members,walk.length,size_of<usize>())) = id;
    walk.depth += 1u64;
    walk.length += 1u64;
}

bool depends_on_self(Input input,usize id,Dependencies row) on cpu {
    usize edge = row.first;
    while (edge < row.end) {
        if (dependency(input,edge) == id) { return true; }
        edge += 1u64;
    }
    return false;
}

void close_feedback_component(Input input,inout FeedbackWalk walk,usize root) on cpu {
    let last = unsafe_position<usize>(relation_cell(walk.members,walk.length - 1u64,size_of<usize>()));
    let cyclic = last != root || depends_on_self(input,root,input_row(input,root));
    usize id = WALK_END;
    while (id != root) {
        walk.length -= 1u64;
        id = unsafe_position<usize>(relation_cell(walk.members,walk.length,size_of<usize>()));
        unsafe_position<FeedbackMark>(feedback_mark(walk,id)).low = WALK_END;
        if (cyclic) {
            let slot = relation_cell(input.rows,id,size_of<Dependencies>());
            if ((unsafe_position<Dependencies>(slot).flags & READS) != 0u64) {
                unsafe_position<Dependencies>(slot).flags |= VARIABLE;
            }
        }
    }
}

void mark_read_feedback(Input input) on cpu {
    usize source = 0u64;
    while (source < input.count && (input_row(input,source).flags & (VARIABLE | READS)) != READS) {
        source += 1u64;
    }
    if (source == input.count) { return; }

    // Within the existing relation, only reads on an ordinary cycle use a previous result.
    FeedbackWalk walk = FeedbackWalk(plan_cells(input.count,size_of<FeedbackMark>()),
        plan_cells(input.count,size_of<FeedbackVisit>()),plan_cells(input.count,size_of<usize>()),0u64,0u64,0u64);
    source = 0u64;
    while (source < input.count) {
        let root = source;
        source += 1u64;
        if (!ordinary(input_row(input,root)) || unsafe_position<FeedbackMark>(feedback_mark(walk,root)).order != 0u64) {
            continue;
        }
        enter_feedback_node(input,walk,root);
        while (walk.depth != 0u64) {
            let slot = relation_cell(walk.visits,walk.depth - 1u64,size_of<FeedbackVisit>());
            let visit = unsafe_position<FeedbackVisit>(slot);
            let mark = feedback_mark(walk,visit.id);
            if (visit.next < input_row(input,visit.id).end) {
                unsafe_position<FeedbackVisit>(slot).next = visit.next + 1u64;
                let next = dependency(input,visit.next);
                if (!ordinary(input_row(input,next))) { continue; }
                let successor = unsafe_position<FeedbackMark>(feedback_mark(walk,next));
                if (successor.order == 0u64) {
                    enter_feedback_node(input,walk,next);
                } else if (successor.low != WALK_END && successor.order < unsafe_position<FeedbackMark>(mark).low) {
                    unsafe_position<FeedbackMark>(mark).low = successor.order;
                }
                continue;
            }

            let current = unsafe_position<FeedbackMark>(mark);
            walk.depth -= 1u64;
            if (walk.depth != 0u64) {
                let parent = unsafe_position<FeedbackVisit>(relation_cell(walk.visits,walk.depth - 1u64,size_of<FeedbackVisit>())).id;
                let previous = feedback_mark(walk,parent);
                if (current.low < unsafe_position<FeedbackMark>(previous).low) {
                    unsafe_position<FeedbackMark>(previous).low = current.low;
                }
            }
            if (current.low == current.order) { close_feedback_component(input,walk,visit.id); }
        }
    }
    free_bytes(walk.members);
    free_bytes(walk.visits);
    free_bytes(walk.marks);
}

const u8 DIRECT_READ = u8(2);
const u8 RESOLVED_NODE = u8(4);
const u8 BOUND_NODE = u8(8);
const u8 DIRTY_NODE = u8(32);

usize collect_inputs(Input input, address flags, address inputs) on cpu {
    usize count = 0u64;
    usize id = 0u64;
    while (id < input.count) {
        u64 kind = input_row(input,id).flags & (REACHABLE | VARIABLE | READS);
        if (kind == (REACHABLE | READS)) {
            unsafe_position<u8>(relation_cell(flags,id,1u64)) = DIRECT_READ;
        }
        if ((kind & (REACHABLE | VARIABLE)) == (REACHABLE | VARIABLE)) {
            unsafe_position<u8>(relation_cell(flags,id,1u64)) = BOUND_NODE;
            unsafe_position<usize>(relation_cell(inputs,count,8u64)) = id;
            count += 1u64;
        }
        id += 1u64;
    }
    return count;
}

// The same reverse user table serves acyclic validation and incremental feedback rounds.
void publish(Input input, Workspace work, usize id, inout usize ready, address flags, bool dirty_only) on cpu {
    State row = state(work,id);
    usize edge = row.users_start;
    usize end = edge + row.users_count;
    while (edge < end) {
        usize user = unsafe_position<usize>(relation_cell(work.users,edge,8u64));
        edge += 1u64;
        if (!ordinary(input_row(input,user))) { continue; }
        if (dirty_only && (unsafe_position<u8>(relation_cell(flags,user,1u64)) & DIRTY_NODE) == u8(0)) {
            continue;
        }
        State next = state(work,user);
        next.pending -= 1u64;
        store_state(work,user,next);
        if (next.pending == 0u64) {
            unsafe_position<usize>(relation_cell(work.ready,ready,8u64)) = user;
            ready += 1u64;
        }
    }
}

extern "C" usize count_acyclic(Input input, Workspace work) on cpu {
    initialize(input,work);
    usize ready = connect(input,work);
    usize completed = 0u64;
    while (ready != 0u64) {
        ready -= 1u64;
        publish(input,work,unsafe_position<usize>(relation_cell(work.ready,ready,8u64)),ready,address(),false);
        completed += 1u64;
    }
    return completed;
}

address plan_value_slot(address plan_ptr, usize id) on cpu {
    EvaluationPlan plan = unsafe_position<EvaluationPlan>(plan_ptr);
    if ((unsafe_position<u8>(relation_cell(plan.schedule_flags, id, 1u64)) & VALUE_LIVE) == u8(0)) {
        abort_memory();
    }
    return job_value(plan, id);
}

usize store_identity_next(address store, RelationLayout layout, usize id) on cpu {
    RelationNode n = unsafe_position<RelationNode>(relation_store_node_slot(store, id));
    if (n.is_variable != 0 || n.edge_count != 1u64) { return WALK_END; }
    if (!relation_store_borrow_empty(relation_store_seed_slot(store, id, layout.seed_stride))) {
        return WALK_END;
    }
    if (read_tag_u32(n.edges, layout.edge_op) != OP_IDENTITY_TAG) { return WALK_END; }
    return read_usize_at(n.edges, layout.edge_from);
}

usize follow_store_identity(address store, RelationLayout layout, usize root, usize stop) on cpu {
    usize node = root;
    while (node != stop) {
        usize destination = store_identity_next(store, layout, node);
        if (destination == WALK_END) { break; }
        node = destination;
    }
    return node;
}

extern "C" void relation_store_prune_identity_feedback(address store, RelationLayout layout,
    cfn<void,address> drop_edge) on cpu requires nonzero(drop_edge)
{
    RelationStore s = unsafe_position<RelationStore>(store);
    if (s.var_count == 0u64) { return; }
    usize id = 0u64;
    while (id < s.node_count) {
        address node_slot = relation_cell(s.nodes, id, size_of<RelationNode>());
        RelationNode n = unsafe_position<RelationNode>(node_slot);
        if (n.is_variable != 0 && n.edge_count > 0u64) {
            usize index = 0u64;
            usize retained = 0u64;
            while (index < n.edge_count) {
                address slot = relation_cell(n.edges, index, u64(layout.edge_stride));
                usize from = read_tag_u32(slot, layout.edge_op) == OP_IDENTITY_TAG
                    ? read_usize_at(slot, layout.edge_from)
                    : WALK_END;
                if (from == WALK_END || follow_store_identity(store, layout, from, id) != id) {
                    if (retained != index) {
                        swap_raw_bytes(relation_cell(n.edges, retained, u64(layout.edge_stride)),
                            slot, layout.edge_stride);
                    }
                    retained += 1u64;
                }
                index += 1u64;
            }
            usize drop_i = retained;
            while (drop_i < n.edge_count) {
                drop_edge(relation_cell(n.edges, drop_i, u64(layout.edge_stride)));
                drop_i += 1u64;
            }
            unsafe_position<RelationNode>(node_slot).edge_count = retained;
        }
        id += 1u64;
    }
}

struct RoundPathPair { address before; address after; };
struct RoundPaths { address pairs; usize count; usize capacity; };

void add_round_path(inout RoundPaths paths, RoundPathPair pair) on cpu {
    if (paths.count == paths.capacity) {
        paths.capacity = paths.capacity == 0u64 ? 8u64 : paths.capacity * 2u64;
        paths.pairs = realloc_bytes(paths.pairs, paths.capacity * size_of<RoundPathPair>());
    }
    unsafe_position<RoundPathPair>(relation_cell(paths.pairs,paths.count,size_of<RoundPathPair>())) = pair;
    paths.count += 1u64;
}

bool collect_round_paths(RoundEdges edges,inout RoundPaths paths,cfn<u32,address,address> same_source) on cpu
    requires nonzero(same_source)
{
    if (edges.before == edges.after) { return true; }
    let count = unsafe_position<OrderedTree>(edges.before).count;
    if (count != unsafe_position<OrderedTree>(edges.after).count) { return false; }
    FactCursor before = ordered_tree_cursor(edges.before,edges.stride);
    FactCursor after = ordered_tree_cursor(edges.after,edges.stride);
    usize index = 0u64;
    while (index < count) {
        let left = ordered_tree_step(edges.before,edges.stride,address_of(before),0);
        let right = ordered_tree_step(edges.after,edges.stride,address_of(after),0);
        if (same_source(left,right) == 0) { return false; }
        let before_path = relation_cell(left,edges.condition,1u64);
        let after_path = relation_cell(right,edges.condition,1u64);
        if (unsafe_position<address>(before_path) != unsafe_position<address>(after_path)) {
            add_round_path(paths,RoundPathPair(before_path,after_path));
        }
        index += 1u64;
    }
    return true;
}

extern "C" PathCollection collect_relation_paths(WalkSlice edges,
    cfn<u32,address,address> same_source) on cpu requires nonzero(same_source)
{
    RoundPaths paths = RoundPaths(address(),0u64,0u64);
    usize index = 0u64;
    while (index < edges.count) {
        RoundEdges item = unsafe_position<RoundEdges>(relation_cell(edges.data, index, size_of<RoundEdges>()));
        if (!collect_round_paths(item, paths, same_source)) {
            free_bytes(paths.pairs);
            return PathCollection(WalkSlice(address(), 0u64), 0);
        }
        index += 1u64;
    }
    return PathCollection(WalkSlice(paths.pairs, paths.count), 1);
}

extern "C" void drop_relation_paths(WalkSlice pairs) on cpu {
    if (pairs.data != address()) { free_bytes(pairs.data); }
}


address job_value(EvaluationPlan plan,usize id) on cpu {
    return relation_cell(plan.values,input_row(plan.graph,id).slot,plan.stride);
}

bool variable_unchanged(address previous, address replacement, usize source_stride, usize source_condition,
    inout RoundPaths paths, cfn<u32,address,address> same_source, cfn<u32,address,address> equivalent_path) on cpu
    requires nonzero(same_source) requires nonzero(equivalent_path)
{
    paths.count = 0u64;
    let edges = RoundEdges(previous, replacement, source_stride, source_condition);
    if (!collect_round_paths(edges, paths, same_source)) { return false; }
    usize index = 0u64;
    while (index < paths.count) {
        let pair = unsafe_position<RoundPathPair>(relation_cell(paths.pairs, index, size_of<RoundPathPair>()));
        if (equivalent_path(pair.before, pair.after) == 0) { return false; }
        index += 1u64;
    }
    return true;
}

usize enqueue_dirty_cone(Input input, Workspace work, address flags, address dirty_queue, usize dirty_tail,
    address dirty_ordinary, address next_active_vars, inout usize next_active_count,
    EvaluationPlan plan, inout usize resolved, cfn<void,address> release) on cpu
    requires nonzero(release)
{
    usize dirty_head = 0u64;
    usize queue_tail = dirty_tail;
    usize dirty_ord_count = 0u64;
    while (dirty_head < queue_tail) {
        usize producer = unsafe_position<usize>(relation_cell(dirty_queue, dirty_head, size_of<usize>()));
        dirty_head += 1u64;
        State row = state(work, producer);
        usize edge = row.users_start;
        usize end = edge + row.users_count;
        while (edge < end) {
            usize user = unsafe_position<usize>(relation_cell(work.users, edge, 8u64));
            edge += 1u64;
            address user_flag = relation_cell(flags, user, 1u64);
            u8 current_flag = unsafe_position<u8>(user_flag);
            if ((current_flag & DIRTY_NODE) != u8(0)) { continue; }
            if (ordinary(input_row(input, user))) {
                if ((current_flag & RESOLVED_NODE) == u8(0)) { continue; }
                unsafe_position<u8>(user_flag) = current_flag | DIRTY_NODE;
                unsafe_position<usize>(relation_cell(dirty_ordinary, dirty_ord_count, size_of<usize>())) = user;
                dirty_ord_count += 1u64;
                unsafe_position<usize>(relation_cell(dirty_queue, queue_tail, size_of<usize>())) = user;
                queue_tail += 1u64;
            } else {
                unsafe_position<u8>(user_flag) = current_flag | DIRTY_NODE;
                unsafe_position<usize>(relation_cell(next_active_vars, next_active_count, size_of<usize>())) = user;
                next_active_count += 1u64;
            }
        }
    }

    usize ready = 0u64;
    usize index = 0u64;
    while (index < dirty_ord_count) {
        usize id = unsafe_position<usize>(relation_cell(dirty_ordinary, index, size_of<usize>()));
        index += 1u64;
        address flag = relation_cell(flags, id, 1u64);
        if ((unsafe_position<u8>(flag) & VALUE_LIVE) != u8(0)) {
            release(job_value(plan, id));
            unsafe_position<u8>(flag) &= ~VALUE_LIVE;
            resolved -= 1u64;
        }
        Dependencies source = input_row(input, id);
        usize pending = 0u64;
        usize edge = source.first;
        while (edge < source.end) {
            usize producer = dependency(input, edge);
            edge += 1u64;
            if (ordinary(input_row(input, producer))
                && (unsafe_position<u8>(relation_cell(flags, producer, 1u64)) & DIRTY_NODE) != u8(0))
            {
                pending += 1u64;
            }
        }
        State row = state(work, id);
        row.pending = pending;
        store_state(work, id, row);
        if (pending == 0u64) {
            unsafe_position<usize>(relation_cell(work.ready, ready, 8u64)) = id;
            ready += 1u64;
        }
    }
    return ready;
}

extern "C" void solve_relation(address context, EvaluationPlan plan, usize source_stride, usize source_condition,
    cfn<void,address,usize,u32,address> evaluate, cfn<void,address,usize,usize,usize> observe,
    cfn<u32,address,address> same_source, cfn<u32,address,address> equivalent_path,
    cfn<void,address> release) on cpu
    requires nonzero(evaluate) requires nonzero(observe) requires nonzero(same_source)
    requires nonzero(equivalent_path) requires nonzero(release)
{
    let input = plan.graph;
    let work = plan.work;
    let flags = plan.schedule_flags;
    mark_read_feedback(input);
    initialize(input,work);
    usize ready = connect(input,work);
    let inputs = WalkSlice(plan.inputs,collect_inputs(input,flags,plan.inputs));
    let next_ids = plan_cells(inputs.count,size_of<usize>());
    let next_values = plan_cells(inputs.count,plan.stride);
    let dirty_queue = inputs.count == 0u64 ? address() : plan_cells(plan.value_count,size_of<usize>());
    let dirty_ordinary = inputs.count == 0u64 ? address() : plan_cells(plan.ordinary,size_of<usize>());
    let next_active_vars = plan_cells(inputs.count,size_of<usize>());
    usize index = 0u64;
    while (index < inputs.count) {
        let id = unsafe_position<usize>(relation_cell(inputs.data,index,size_of<usize>()));
        zero_bytes(job_value(plan,id), plan.stride);
        unsafe_position<u8>(relation_cell(flags,id,1u64)) |= VALUE_LIVE;
        index += 1u64;
    }

    RoundPaths paths = RoundPaths(address(),0u64,0u64);
    usize resolved = 0u64;
    usize next_active_count = 0u64;
    bool initial = true;
    while (true) {
        while (ready != 0u64) {
            ready -= 1u64;
            let id = unsafe_position<usize>(relation_cell(work.ready,ready,8u64));
            evaluate(context,id,0,job_value(plan,id));
            address flag = relation_cell(flags,id,1u64);
            unsafe_position<u8>(flag) = (unsafe_position<u8>(flag) & ~DIRTY_NODE) | RESOLVED_NODE | VALUE_LIVE;
            resolved += 1u64;
            publish(input,work,id,ready,flags,!initial);
        }

        usize active = 0u64;
        if (initial) {
            index = 0u64;
            while (index < inputs.count) {
                let variable = unsafe_position<usize>(relation_cell(inputs.data,index,size_of<usize>()));
                index += 1u64;
                evaluate(context,variable,1,relation_cell(next_values,active,plan.stride));
                unsafe_position<usize>(relation_cell(next_ids,active,size_of<usize>())) = variable;
                active += 1u64;
            }
        } else {
            index = 0u64;
            while (index < next_active_count) {
                let variable = unsafe_position<usize>(relation_cell(next_active_vars,index,size_of<usize>()));
                index += 1u64;
                unsafe_position<u8>(relation_cell(flags,variable,1u64)) &= ~DIRTY_NODE;
                evaluate(context,variable,1,relation_cell(next_values,active,plan.stride));
                unsafe_position<usize>(relation_cell(next_ids,active,size_of<usize>())) = variable;
                active += 1u64;
            }
            next_active_count = 0u64;
        }

        observe(context,resolved,inputs.count,active);
        usize dirty_tail = 0u64;
        index = 0u64;
        while (index < active) {
            let id = unsafe_position<usize>(relation_cell(next_ids,index,size_of<usize>()));
            address previous = job_value(plan,id);
            address replacement = relation_cell(next_values,index,plan.stride);
            if (variable_unchanged(previous,replacement,source_stride,source_condition,
                paths,same_source,equivalent_path))
            {
                release(replacement);
            } else {
                release(previous);
                copy_bytes(previous,replacement,plan.stride);
                unsafe_position<usize>(relation_cell(dirty_queue,dirty_tail,size_of<usize>())) = id;
                dirty_tail += 1u64;
            }
            index += 1u64;
        }
        if (dirty_tail == 0u64) {
            free_bytes(next_active_vars);
            free_bytes(dirty_ordinary);
            free_bytes(dirty_queue);
            free_bytes(next_values);
            free_bytes(next_ids);
            free_bytes(paths.pairs);
            return;
        }
        ready = enqueue_dirty_cone(input,work,flags,dirty_queue,dirty_tail,dirty_ordinary,
            next_active_vars,next_active_count,plan,resolved,release);
        initial = false;
    }
}

usize old_id(WalkSlice ids, usize index) on cpu {
    return unsafe_position<usize>(relation_cell(ids.data,index,8u64));
}

usize selected_index(address indices, usize id) on cpu {
    return unsafe_position<usize>(relation_cell(indices,id,size_of<usize>()));
}

usize compact_index(RelationSelection selection, usize id) on cpu {
    if (id >= selection.node_indices.count) { return WALK_END; }
    let index = selected_index(selection.node_indices.data,id);
    return index == 0u64 ? WALK_END : index - 1u64;
}

void mark_project_frames(address store, usize id, address marks, cfn<WalkEdge,address,usize> edge_fn) on cpu
    requires nonzero(edge_fn)
{
    WalkSlice edges = relation_store_edges_slice(store, id);
    usize index = 0u64;
    while (index < edges.count) {
        usize frame = edge_fn(edges.data, index).frame;
        index += 1u64;
        while (frame != WALK_END) {
            address mark = relation_cell(marks, frame, 1u64);
            if (unsafe_position<u8>(mark) != u8(0)) { break; }
            unsafe_position<u8>(mark) = u8(1);
            frame = relation_store_frame_walk(store, frame).parent;
        }
    }
}

void push_residual_write(inout address data, inout usize count, inout usize capacity,
    usize frame_id, usize first, usize end) on cpu
{
    if (count == capacity) {
        usize next_cap = capacity == 0u64 ? 16u64 : capacity * 2u64;
        u64 bytes = u64(next_cap) * size_of<ResidualWriteSpan>();
        data = data == address() ? alloc_bytes(bytes) : realloc_bytes(data, bytes);
        capacity = next_cap;
    }
    unsafe_position<ResidualWriteSpan>(relation_cell(data, count, size_of<ResidualWriteSpan>())) =
        ResidualWriteSpan(frame_id, first, end);
    count += 1u64;
}

void push_residual_field(inout address data, inout usize count, inout usize capacity, usize id) on cpu {
    if (count == capacity) {
        usize next_cap = capacity == 0u64 ? 16u64 : capacity * 2u64;
        u64 bytes = u64(next_cap) * size_of<usize>();
        data = data == address() ? alloc_bytes(bytes) : realloc_bytes(data, bytes);
        capacity = next_cap;
    }
    unsafe_position<usize>(relation_cell(data, count, size_of<usize>())) = id;
    count += 1u64;
}

ResidualPlan relation_store_plan_project_return(address store, address context,
    address schedule_flags, cfn<WalkEdge,address,usize> edge_fn, cfn<u32,address,usize> keep) on cpu
    requires nonzero(edge_fn) requires nonzero(keep)
{
    WalkLimits limits = relation_store_limits(store);
    address node_actions = limits.nodes == 0u64 ? address() : alloc_bytes(u64(limits.nodes));
    address frame_marks = plan_cells(limits.frames, 1u64);
    usize id = 0u64;
    while (id < limits.nodes) {
        u8 flags = unsafe_position<u8>(relation_cell(schedule_flags, id, 1u64));
        bool resolved = (flags & RESOLVED_NODE) != u8(0);
        bool bound = (flags & BOUND_NODE) != u8(0);
        if (resolved || bound) { mark_project_frames(store, id, frame_marks, edge_fn); }
        bool publishes = bound || (resolved && (flags & DIRECT_READ) != u8(0));
        u8 action = u8(resolved ? 1 : 0) | u8(publishes ? 2 : 0);
        unsafe_position<u8>(relation_cell(node_actions, id, 1u64)) = action;
        id += 1u64;
    }

    address write_data = address();
    usize write_count = 0u64;
    usize write_cap = 0u64;
    address field_data = address();
    usize field_count = 0u64;
    usize field_cap = 0u64;

    usize index = 0u64;
    while (index < limits.frames) {
        usize frame_id = index;
        index += 1u64;
        if (unsafe_position<u8>(relation_cell(frame_marks, frame_id, 1u64)) == u8(0)) { continue; }
        WalkFrame frame = relation_store_frame_walk(store, frame_id);
        usize first = 0u64;
        usize item = 0u64;
        bool changed = false;
        while (item < frame.writes.count) {
            WalkWrite write = relation_store_write_walk(frame.writes.data, item);
            if (keep(context, write.target) != 0) {
                usize field_index = 0u64;
                while (field_index < write.fields.count) {
                    push_residual_field(field_data, field_count, field_cap,
                        relation_store_field_walk(write.fields.data, field_index));
                    field_index += 1u64;
                }
            } else {
                if (!changed || first < item) {
                    push_residual_write(write_data, write_count, write_cap, frame_id, first, item);
                }
                first = item + 1u64;
                changed = true;
            }
            item += 1u64;
        }
        if (changed && first < item) {
            push_residual_write(write_data, write_count, write_cap, frame_id, first, item);
        }
    }
    free_bytes(frame_marks);
    return ResidualPlan(WalkSlice(node_actions, limits.nodes),
        WalkSlice(write_data, write_count), WalkSlice(field_data, field_count));
}

void drop_residual_plan(ResidualPlan plan) on cpu {
    if (plan.node_actions.data != address()) { free_bytes(plan.node_actions.data); }
    if (plan.writes.data != address()) { free_bytes(plan.writes.data); }
    if (plan.fields.data != address()) { free_bytes(plan.fields.data); }
}

bool valid_relation_indices(address store, WalkLimits limits, u32 invalid_variable,
    cfn<WalkEdge,address,usize> edge_fn) on cpu requires nonzero(edge_fn)
{
    if (limits.nodes == 0u64 || invalid_variable != 0) { return false; }
    usize node = 0u64;
    while (node < limits.nodes) {
        WalkSlice edges = relation_store_edges_slice(store, node);
        usize edge_index = 0u64;
        while (edge_index < edges.count) {
            WalkEdge edge = edge_fn(edges.data, edge_index);
            if (edge.source >= limits.nodes) { return false; }
            if (edge.frame != WALK_END && edge.frame >= limits.frames) { return false; }
            edge_index += 1u64;
        }
        node += 1u64;
    }
    usize frame_index = 0u64;
    while (frame_index < limits.frames) {
        WalkFrame frame = relation_store_frame_walk(store, frame_index);
        if (frame.parent != WALK_END && frame.parent >= frame_index) { return false; }
        usize write_index = 0u64;
        while (write_index < frame.writes.count) {
            WalkWrite write = relation_store_write_walk(frame.writes.data, write_index);
            if (write.target >= limits.nodes) { return false; }
            usize field_index = 0u64;
            while (field_index < write.fields.count) {
                if (relation_store_field_walk(write.fields.data, field_index) >= limits.nodes) { return false; }
                field_index += 1u64;
            }
            write_index += 1u64;
        }
        frame_index += 1u64;
    }
    return true;
}

extern "C" u32 relation_store_validate(address store, usize stride, u32 invalid_variable,
    cfn<WalkEdge,address,usize> edge_fn, cfn<void,address> release) on cpu
    requires nonzero(edge_fn) requires nonzero(release)
{
    WalkLimits limits = relation_store_limits(store);
    if (!valid_relation_indices(store, limits, invalid_variable, edge_fn)) { return 1; }
    EvaluationPlan plan = relation_store_prepare_plan(store, WALK_END, stride, edge_fn);
    u32 status = count_acyclic(plan.graph, plan.work) == plan.ordinary ? 0 : 2;
    release_relation_plan(plan, release);
    return status;
}

usize map_sel_node(address node_indices, usize offset, usize id) on cpu {
    return offset + unsafe_position<usize>(relation_cell(node_indices, id, size_of<usize>())) - 1u64;
}

usize map_sel_frame(address frame_indices, usize offset, usize prefix, usize id) on cpu {
    if (id == WALK_END) { return prefix; }
    return offset + unsafe_position<usize>(relation_cell(frame_indices, id, size_of<usize>())) - 1u64;
}

extern "C" usize relation_store_select(address view, address dst_store, usize root,
    RelationLayout layout, address bindings, u32 transform_when,
    u32 copy_inputs, RelationSelectOps ops) on cpu
    requires nonzero(ops.edge) requires nonzero(ops.copy_seed) requires nonzero(ops.copy_edge)
    requires nonzero(ops.map_when)
{
    RelationStoreView v = unsafe_position<RelationStoreView>(view);
    RelationStore base = unsafe_position<RelationStore>(v.base);
    WalkLimits limits = WalkLimits(base.node_count + v.tail_count, base.frame_count);
    RelationSelection sel = select_reachable(view, limits, root, 1, ops.edge, 1);

    unsafe_position<RelationStore>(dst_store) = relation_store_empty();
    if (sel.nodes.count > 0u64) {
        relation_store_reserve_nodes(dst_store, sel.nodes.count, layout.seed_stride);
        unsafe_position<RelationStore>(dst_store).node_count = sel.nodes.count;
        usize i = 0u64;
        while (i < sel.nodes.count) {
            usize old_id = unsafe_position<usize>(relation_cell(sel.nodes.data, i, size_of<usize>()));
            usize new_id = map_sel_node(sel.node_indices.data, 0u64, old_id);
            u32 is_var = relation_store_is_var(v.base, old_id);
            ops.copy_seed(relation_store_seed_slot(dst_store, new_id, layout.seed_stride),
                relation_view_seed_slot(view, old_id, layout.seed_stride), bindings);
            WalkSlice edges = relation_view_edges_slice(view, old_id);
            address dst_edges = address();
            if (edges.count > 0u64) {
                dst_edges = alloc_bytes(u64(edges.count) * u64(layout.edge_stride));
                usize e = 0u64;
                while (e < edges.count) {
                    WalkEdge we = ops.edge(edges.data, e);
                    usize nf = map_sel_node(sel.node_indices.data, 0u64, we.source);
                    usize nfr = map_sel_frame(sel.frame_indices, 0u64, WALK_END, we.frame);
                    ops.copy_edge(relation_cell(dst_edges, e, u64(layout.edge_stride)),
                        relation_cell(edges.data, e, u64(layout.edge_stride)), nf, nfr, bindings,
                        CaptureRemap(sel.node_indices.data, 0u64));
                    e += 1u64;
                }
            }
            unsafe_position<RelationNode>(relation_store_node_slot(dst_store, new_id)) =
                RelationNode(dst_edges, edges.count, edges.count, is_var, 0);
            if (is_var != 0) {
                unsafe_position<RelationStore>(dst_store).var_count += 1u64;
            }
            i += 1u64;
        }
    }

    if (sel.frames.count > 0u64) {
        relation_store_reserve_frames(dst_store, sel.frames.count);
        usize fi = 0u64;
        while (fi < sel.frames.count) {
            usize old_fid = unsafe_position<usize>(relation_cell(sel.frames.data, fi, size_of<usize>()));
            WalkFrame fr = relation_view_frame_walk(view, old_fid);
            usize np = map_sel_frame(sel.frame_indices, 0u64, WALK_END, fr.parent);
            usize dst_fid = relation_store_push_frame(dst_store, np, fr.writes.count);
            usize wi = 0u64;
            while (wi < fr.writes.count) {
                address sw_ptr = relation_cell(fr.writes.data, wi, size_of<RelationWrite>());
                RelationWrite sw = unsafe_position<RelationWrite>(sw_ptr);
                usize nt = map_sel_node(sel.node_indices.data, 0u64, sw.target);
                address dw_ptr = relation_store_alloc_write_copy(dst_store, dst_fid, sw_ptr, nt,
                    sel.node_indices.data, 0u64, 0);
                if (transform_when != 0) {
                    ops.map_when(unsafe_address(address_bits(dw_ptr) + 40u64),
                        unsafe_address(address_bits(sw_ptr) + 40u64), bindings);
                } else {
                    clause_retain(sw.when_false);
                    clause_retain(sw.when_true);
                }
                wi += 1u64;
            }
            fi += 1u64;
        }
    }

    if (copy_inputs != 0) {
        relation_store_remap_inputs(v.base, dst_store, sel.node_indices.data, sel.node_indices.count, 0u64);
    }
    usize new_root = compact_index(sel, sel.root);
    release_reachable(sel);
    return new_root;
}

extern "C" usize relation_store_project(address src_store, address dst_store, usize root,
    u32 op_tag, address edge_ptr, RelationLayout layout, address bindings,
    cfn<u32,address,address> same_edge, RelationSelectOps ops, inout u32 reused) on cpu
    requires nonzero(same_edge) requires nonzero(ops.edge) requires nonzero(ops.copy_seed)
    requires nonzero(ops.copy_edge) requires nonzero(ops.map_when)
{
    if (op_tag == 5 || op_tag == 6) {
        WalkSlice root_edges = relation_store_edges_slice(src_store, root);
        if (root_edges.count == 1u64
            && relation_store_borrow_empty(relation_store_seed_slot(src_store, root, layout.seed_stride))
            && unsafe_position<u32>(unsafe_address(address_bits(root_edges.data) + u64(layout.edge_op))) == op_tag
            && relation_path_is_constant_true(root_edges.data, layout.edge_when))
        {
            reused = 1;
            return root;
        }
    }

    usize count = unsafe_position<RelationStore>(src_store).node_count;
    usize id = 0u64;
    while (id < count) {
        WalkSlice edges = relation_store_edges_slice(src_store, id);
        if (edges.count == 1u64
            && relation_store_borrow_empty(relation_store_seed_slot(src_store, id, layout.seed_stride))
            && same_edge(edges.data, edge_ptr) != 0)
        {
            reused = 1;
            return id;
        }
        id += 1u64;
    }

    address tail_seed = alloc_zeroed(u64(layout.seed_stride));
    RelationNode tail_node = RelationNode(edge_ptr, 1u64, 1u64, 0, 0);
    RelationStoreView view = RelationStoreView(src_store, tail_seed, address_of(tail_node), 1u64, address());
    usize new_root = relation_store_select(address_of(view), dst_store, count, layout, bindings, 0, 1, ops);
    free_bytes(tail_seed);
    reused = 0;
    return new_root;
}

extern "C" usize relation_store_import(address src_store, address dst_store, usize root,
    usize prefix, RelationLayout layout, address builder, address entry,
    RelationImportOps ops) on cpu
    requires nonzero(ops.edge) requires nonzero(ops.init_seed) requires nonzero(ops.fill_seed)
    requires nonzero(ops.copy_edge)
{
    usize node_offset = unsafe_position<RelationStore>(dst_store).node_count;
    usize frame_offset = unsafe_position<RelationStore>(dst_store).frame_count;
    RelationSelection sel = select_reachable(src_store, relation_store_limits(src_store), root, 0, ops.edge, 1);

    relation_store_alloc_nodes(dst_store, sel.nodes.count, layout.seed_stride, ops.init_seed);
    if (entry == address()) {
        relation_store_remap_inputs(src_store, dst_store, sel.node_indices.data, sel.node_indices.count, node_offset);
    }

    if (sel.frames.count > 0u64) {
        relation_store_reserve_frames(dst_store, frame_offset + sel.frames.count);
        usize fi = 0u64;
        while (fi < sel.frames.count) {
            usize old_fid = unsafe_position<usize>(relation_cell(sel.frames.data, fi, size_of<usize>()));
            WalkFrame fr = relation_store_frame_walk(src_store, old_fid);
            usize np = map_sel_frame(sel.frame_indices, frame_offset, prefix, fr.parent);
            usize dst_fid = relation_store_push_frame(dst_store, np, fr.writes.count);
            usize wi = 0u64;
            while (wi < fr.writes.count) {
                address sw_ptr = relation_cell(fr.writes.data, wi, size_of<RelationWrite>());
                RelationWrite sw = unsafe_position<RelationWrite>(sw_ptr);
                usize nt = map_sel_node(sel.node_indices.data, node_offset, sw.target);
                relation_store_alloc_write_copy(dst_store, dst_fid, sw_ptr, nt,
                    sel.node_indices.data, node_offset, 0);
                clause_retain(sw.when_false);
                clause_retain(sw.when_true);
                wi += 1u64;
            }
            fi += 1u64;
        }
    }

    usize i = 0u64;
    while (i < sel.nodes.count) {
        usize old_id = unsafe_position<usize>(relation_cell(sel.nodes.data, i, size_of<usize>()));
        usize new_id = map_sel_node(sel.node_indices.data, node_offset, old_id);
        if (relation_store_is_var(src_store, old_id) != 0) {
            relation_store_set_variable(dst_store, new_id);
        }
        ops.fill_seed(builder, new_id, relation_store_seed_slot(src_store, old_id, layout.seed_stride));
        WalkSlice edges = relation_store_edges_slice(src_store, old_id);
        if (edges.count > 0u64) {
            address node_slot = relation_store_node_slot(dst_store, new_id);
            RelationNode dn = unsafe_position<RelationNode>(node_slot);
            relation_store_reserve_edges(node_slot, dn.edge_count + edges.count, layout.edge_stride);
            usize e = 0u64;
            while (e < edges.count) {
                WalkEdge we = ops.edge(edges.data, e);
                usize nf = map_sel_node(sel.node_indices.data, node_offset, we.source);
                usize nfr = map_sel_frame(sel.frame_indices, frame_offset, prefix, we.frame);
                address dst_edge = relation_store_push_edge(dst_store, new_id, layout.edge_stride);
                ops.copy_edge(dst_edge, relation_cell(edges.data, e, u64(layout.edge_stride)),
                    nf, nfr, entry, CaptureRemap(sel.node_indices.data, node_offset));
                e += 1u64;
            }
        }
        i += 1u64;
    }

    usize new_root = node_offset + compact_index(sel, sel.root);
    release_reachable(sel);
    return new_root;
}
