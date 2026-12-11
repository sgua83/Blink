module bootstrap.compiled_relation;
import blink.windows.native_rows;
import bootstrap.ordered_tree;

i32 compare_graph_rows_reverse(address left, address right, usize count,
    GraphOrderPart part, cfn<i32,address,address,GraphOrderPart,usize> item) on cpu
    requires nonzero(item)
{
    usize index = count;
    while (index != 0u64) {
        index -= 1u64;
        let order = item(left,right,part,index);
        if (order != i32(0)) { return order; }
    }
    return i32(0);
}

extern "C" i32 compare_graph(GraphOrderOperand left, GraphOrderOperand right, GraphOrderMode mode,
    cfn<i32,address,address,GraphOrderPart,usize> item) on cpu
    requires nonzero(item)
{
    if (left.graph == right.graph) { return i32(0); }
    let prefix = mode == GraphOrderMode::Prefix;
    if (prefix) {
        if (left.nodes > right.nodes || left.frames != right.frames) { return i32(1); }
    } else {
        if (left.nodes != right.nodes) { return left.nodes < right.nodes ? i32(-1) : i32(1); }
        if (left.frames != right.frames) { return left.frames < right.frames ? i32(-1) : i32(1); }
    }

    i32 order = item(left.graph,right.graph,GraphOrderPart::Variables,0u64);
    if (order != i32(0)) { return order; }

    order = item(left.graph,right.graph,GraphOrderPart::Inputs,0u64);
    if (order != i32(0)) { return order; }

    order = compare_graph_rows_reverse(left.graph,right.graph,left.frames,GraphOrderPart::Frame,item);
    if (order != i32(0)) { return order; }

    return compare_graph_rows_reverse(left.graph,right.graph,left.nodes,GraphOrderPart::Node,item);
}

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

address relation_cell(address data, usize index, u64 stride) on cpu {
    return unsafe_address(address_bits(data) + u64(index) * stride);
}


void walk_frames(address graph,address work,WalkSlice edges,u32 frame_read,WalkEdges host) on cpu
    requires nonzero(host.source.edge) requires nonzero(host.source.frame) requires nonzero(host.source.write)
    requires nonzero(host.source.field) requires nonzero(host.mark_frame) requires nonzero(host.publish)
{
    usize index = 0u64;
    while (index < edges.count) {
        usize frame = host.source.edge(edges.data,index).frame;
        index += 1u64;
        while (frame != WALK_END && host.mark_frame(work,WalkVisit(frame,frame_read)) != 0) {
            WalkFrame current = host.source.frame(graph,frame);
            frame = current.parent;
            usize item = 0u64;
            while (item < current.writes.count) {
                WalkWrite write = host.source.write(current.writes.data,item);
                item += 1u64;
                host.publish(work,WalkVisit(write.target,frame_read));
                usize field = 0u64;
                while (field < write.fields.count) {
                    host.publish(work,WalkVisit(host.source.field(write.fields.data,field),frame_read));
                    field += 1u64;
                }
            }
        }
    }
}

u32 walk_inputs(address graph,address work,WalkVisit visit,u32 feedback,WalkEdges host) on cpu
    requires nonzero(host.source.edges) requires nonzero(host.source.edge)
    requires nonzero(host.source.frame) requires nonzero(host.source.write)
    requires nonzero(host.source.field) requires nonzero(host.mark_frame) requires nonzero(host.publish)
{
    WalkSlice edges = host.source.edges(graph,visit.node);
    u32 reads = 0;
    usize index = 0u64;
    while (index < edges.count) {
        WalkEdge edge = host.source.edge(edges.data,index);
        u32 read = visit.read | (feedback & edge.read);
        reads |= edge.read;
        host.publish(work,WalkVisit(edge.source,read));
        usize capture = 0u64;
        while (capture < edge.captures.count) {
            let binding = unsafe_position<ReadCapture>(relation_cell(edge.captures.data,capture,size_of<ReadCapture>()));
            if (binding.position != WALK_END) { host.publish(work,WalkVisit(binding.position,read)); }
            if (binding.value != WALK_END) { host.publish(work,WalkVisit(binding.value,read)); }
            capture += 1u64;
        }
        index += 1u64;
    }

    walk_frames(graph,work,edges,visit.read | (feedback & reads),host);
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

u32 run_traverse_reachable(address graph,inout ReachWork work,address local_buf,usize root,u32 feedback,
    RelationSource source) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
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

        WalkSlice edges = source.edges(graph, visit.node);
        u32 reads = 0;
        usize index = 0u64;
        while (index < edges.count) {
            WalkEdge edge = source.edge(edges.data, index);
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
            usize frame = source.edge(edges.data, eidx).frame;
            eidx += 1u64;
            while (frame != WALK_END) {
                address fslot = unsafe_address(frames_base + frame);
                u8 fflags = unsafe_position<u8>(fslot);
                if ((fflags & fbit) != u8(0)) { break; }
                unsafe_position<u8>(fslot) = fflags | fbit;
                work.frames.count += 1u64;
                WalkFrame current = source.frame(graph, frame);
                frame = current.parent;
                usize item = 0u64;
                while (item < current.writes.count) {
                    WalkWrite write = source.write(current.writes.data, item);
                    item += 1u64;
                    push_visit_fast(work, local_buf, local_len, WalkVisit(write.target, frame_read));
                    usize field = 0u64;
                    while (field < write.fields.count) {
                        push_visit_fast(work, local_buf, local_len, WalkVisit(source.field(write.fields.data, field), frame_read));
                        field += 1u64;
                    }
                }
            }
        }
    }
}

u32 traverse_reachable(address graph,inout ReachWork work,usize root,u32 feedback,
    RelationSource source) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
{
    array<WalkVisit, 128> local_buf = array<WalkVisit, 128>(WalkVisit(0u64, 0));
    return run_traverse_reachable(graph, work, address_of(local_buf[0]), root, feedback, source);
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

extern "C" u32 has_read_feedback(address graph,WalkLimits limits,usize root,RelationSource source) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
{
    if (source.edges(graph,root).count == 0u64) { return 0; }
    if (limits.nodes <= 1024u64 && limits.frames <= 1024u64) {
        array<u8,1024> node_buf = array<u8,1024>(u8(0));
        array<u8,1024> frame_buf = array<u8,1024>(u8(0));
        ReachWork work = ReachWork(ReachMarks(address_of(node_buf[0]),limits.nodes,0u64),
            ReachMarks(address_of(frame_buf[0]),limits.frames,0u64),address(),0u64,0u64);
        u32 found = traverse_reachable(graph,work,root,1,source);
        free_bytes(work.pending);
        return found;
    }
    ReachWork work = reach_work(limits);
    u32 found = traverse_reachable(graph,work,root,1,source);
    free_reach_work(work);
    return found;
}

RelationSelection select_reachable(address graph,WalkLimits limits,usize root,RelationSource source,u32 with_frames) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
{
    if (limits.nodes <= 1024u64 && limits.frames <= 1024u64) {
        array<u8,1024> node_buf = array<u8,1024>(u8(0));
        array<u8,1024> frame_buf = array<u8,1024>(u8(0));
        ReachWork work = ReachWork(ReachMarks(address_of(node_buf[0]),limits.nodes,0u64),
            ReachMarks(address_of(frame_buf[0]),limits.frames,0u64),address(),0u64,0u64);
        traverse_reachable(graph,work,root,0,source);
        let node_indices = with_frames != 0 ? plan_cells(limits.nodes,size_of<usize>()) : address();
        let frame_indices = with_frames != 0 ? plan_cells(limits.frames,size_of<usize>()) : address();
        let nodes = reachable_ids(work.nodes,node_indices);
        let frames = with_frames != 0 ? reachable_ids(work.frames,frame_indices) : WalkSlice(address(),0u64);
        free_bytes(work.pending);
        return RelationSelection(nodes,frames,root,WalkSlice(node_indices,limits.nodes),frame_indices);
    }
    ReachWork work = reach_work(limits);
    traverse_reachable(graph,work,root,0,source);
    let node_indices = with_frames != 0 ? plan_cells(limits.nodes,size_of<usize>()) : address();
    let frame_indices = with_frames != 0 ? plan_cells(limits.frames,size_of<usize>()) : address();
    let nodes = reachable_ids(work.nodes,node_indices);
    let frames = with_frames != 0 ? reachable_ids(work.frames,frame_indices) : WalkSlice(address(),0u64);
    free_reach_work(work);
    return RelationSelection(nodes,frames,root,WalkSlice(node_indices,limits.nodes),frame_indices);
}

extern "C" RelationSelection reachable_relation(address graph,WalkLimits limits,usize root,RelationSource source,u32 with_frames) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge)
    requires nonzero(source.frame) requires nonzero(source.write) requires nonzero(source.field)
{
    return select_reachable(graph,limits,root,source,with_frames);
}

extern "C" void release_reachable(RelationSelection selection) on cpu {
    free_bytes(selection.frame_indices);
    free_bytes(selection.node_indices.data);
    free_bytes(selection.frames.data);
    free_bytes(selection.nodes.data);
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

extern "C" EvaluationPlan prepare_relation_plan(address graph,WalkLimits limits,usize root,usize stride,
    RelationSource source,cfn<u32,address,usize> variable) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field) requires nonzero(variable)
{
    let rows = plan_cells(limits.nodes,size_of<Dependencies>());
    let ready = plan_cells(limits.nodes,size_of<usize>());
    let evaluate = root != WALK_END;
    let discovered = evaluate ? ready : address();
    PlanDependencies dependencies = PlanDependencies(plan_cells(limits.nodes,size_of<usize>()),
        plan_cells(limits.frames,size_of<usize>()),address(),0u64,0u64,0u64,rows,discovered,
        evaluate ? 1u64 : limits.nodes);
    if (evaluate) {
        unsafe_position<Dependencies>(relation_cell(rows,root,size_of<Dependencies>())).flags = REACHABLE;
        unsafe_position<usize>(ready) = root;
    }
    let pending = address_of(dependencies);
    let edges = WalkEdges(source,c_function(mark_plan_frame),c_function(publish_plan_dependency));
    usize ordinary_count = 0u64;
    usize index = 0u64;
    while (index < dependencies.count) {
        let id = evaluate ? unsafe_position<usize>(relation_cell(ready,index,size_of<usize>())) : index;
        let bound = variable(graph,id);
        if (bound == 0) { ordinary_count += 1u64; }
        let first = dependencies.length;
        u64 flags = REACHABLE | (bound != 0 ? VARIABLE : 0u64);
        if (evaluate || bound == 0) {
            dependencies.stamp = id + 1u64;
            let reads = walk_inputs(graph,pending,WalkVisit(id,0),0,edges);
            if (evaluate && reads != 0) { flags |= READS; }
        }
        unsafe_position<Dependencies>(relation_cell(rows,id,size_of<Dependencies>())) =
            Dependencies(first,dependencies.length,flags,index);
        index += 1u64;
    }
    free_bytes(dependencies.frames);
    free_bytes(dependencies.nodes);

    let input = Input(rows,dependencies.values,limits.nodes);
    let work = Workspace(plan_cells(limits.nodes,size_of<State>()),
        plan_cells(dependencies.length,size_of<usize>()),ready);
    let flags = evaluate ? plan_cells(limits.nodes,1u64) : address();
    let inputs = evaluate ? plan_cells(dependencies.count,size_of<usize>()) : address();
    let values = evaluate ? plan_cells(dependencies.count,stride) : address();
    return EvaluationPlan(input,work,flags,inputs,ordinary_count,values,stride,dependencies.count);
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

usize follow_identity(address context, usize root, usize stop, cfn<usize,address,usize> next) on cpu
    requires nonzero(next)
{
    usize node = root;
    while (node != stop) {
        usize destination = next(context,node);
        if (destination == WALK_END) { break; }
        node = destination;
    }
    return node;
}

extern "C" usize resolve_identity_binding(address context, usize root, cfn<usize,address,usize> next) on cpu
    requires nonzero(next)
{
    return follow_identity(context,root,WALK_END,next);
}

extern "C" usize prune_identity_feedback(address graph, address edges, usize count, usize edge_stride,
    usize from_offset, usize op_offset, usize variable, cfn<usize,address,usize> next) on cpu
    requires nonzero(next)
{
    usize index = 0u64;
    usize retained = 0u64;
    while (index < count) {
        address slot = relation_cell(edges, index, edge_stride);
        usize from = read_tag_u32(slot, op_offset) == OP_IDENTITY_TAG
            ? read_usize_at(slot, from_offset)
            : WALK_END;
        if (from == WALK_END || follow_identity(graph, from, variable, next) != variable) {
            if (retained != index) {
                swap_raw_bytes(relation_cell(edges, retained, edge_stride), slot, edge_stride);
            }
            retained += 1u64;
        }
        index += 1u64;
    }
    return retained;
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

extern "C" usize compact_index(RelationSelection selection, usize id) on cpu {
    if (id >= selection.node_indices.count) { return WALK_END; }
    let index = selected_index(selection.node_indices.data,id);
    return index == 0u64 ? WALK_END : index - 1u64;
}

struct RelationIndices {
    address nodes;
    address frames;
    RelationOffsets offsets;
};

usize relation_node_index(RelationIndices map, usize id) on cpu {
    return map.offsets.nodes + selected_index(map.nodes,id) - 1u64;
}

usize relation_frame_index(RelationIndices map, usize id) on cpu {
    if (id == WALK_END) { return map.offsets.prefix; }
    return map.offsets.frames + selected_index(map.frames,id) - 1u64;
}

void transfer_node(address graph, address destination, RelationIndices map, usize id,
    address entry, RelationSource source, RelationOutput output) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge)
    requires nonzero(output.node) requires nonzero(output.edge)
{
    WalkSlice edges = source.edges(graph,id);
    address node = output.node(destination,id,relation_node_index(map,id),edges.count);
    usize index = 0u64;
    while (index < edges.count) {
        WalkEdge edge = source.edge(edges.data,index);
        output.edge(node,edges.data,index,relation_node_index(map,edge.source),relation_frame_index(map,edge.frame),
            entry,CaptureRemap(map.nodes,map.offsets.nodes));
        index += 1u64;
    }
}

void transfer_frame(address graph, address destination, RelationIndices map, usize id, address bindings,
    RelationSource source, RelationOutput output) on cpu
    requires nonzero(source.frame) requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.frame) requires nonzero(output.write) requires nonzero(output.field)
{
    WalkFrame frame = source.frame(graph,id);
    address next_frame = output.frame(destination,relation_frame_index(map,frame.parent),frame.writes.count);
    usize item = 0u64;
    while (item < frame.writes.count) {
        WalkWrite write = source.write(frame.writes.data,item);
        address fields = output.write(next_frame,frame.writes.data,item,relation_node_index(map,write.target),bindings);
        usize field = 0u64;
        while (field < write.fields.count) {
            usize target = source.field(write.fields.data,field);
            output.field(fields,write.fields.data,field,relation_node_index(map,target));
            field += 1u64;
        }
        item += 1u64;
    }
}

extern "C" void compact(address graph, address destination, RelationSelection selection,
    RelationOffsets offsets, address bindings, u32 frames_first, RelationSource source, RelationOutput output) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge)
    requires nonzero(source.frame) requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.node) requires nonzero(output.edge)
    requires nonzero(output.frame) requires nonzero(output.write) requires nonzero(output.field)
{
    RelationIndices map = RelationIndices(selection.node_indices.data,selection.frame_indices,offsets);
    if (frames_first != 0) {
        usize index = 0u64;
        while (index < selection.frames.count) {
            transfer_frame(graph,destination,map,old_id(selection.frames,index),address(),source,output);
            index += 1u64;
        }
        index = 0u64;
        while (index < selection.nodes.count) {
            transfer_node(graph,destination,map,old_id(selection.nodes,index),bindings,source,output);
            index += 1u64;
        }
        return;
    }

    usize index = 0u64;
    while (index < selection.nodes.count) {
        transfer_node(graph,destination,map,old_id(selection.nodes,index),bindings,source,output);
        index += 1u64;
    }

    index = 0u64;
    while (index < selection.frames.count) {
        transfer_frame(graph,destination,map,old_id(selection.frames,index),bindings,source,output);
        index += 1u64;
    }
}

void mark_project_frames(address graph, usize id, address marks, RelationSource source) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
{
    WalkSlice edges = source.edges(graph,id);
    usize index = 0u64;
    while (index < edges.count) {
        usize frame = source.edge(edges.data,index).frame;
        index += 1u64;
        while (frame != WALK_END) {
            address mark = relation_cell(marks,frame,1u64);
            if (unsafe_position<u8>(mark) != u8(0)) { break; }
            unsafe_position<u8>(mark) = u8(1);
            frame = source.frame(graph,frame).parent;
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

extern "C" ResidualPlan plan_project_return(address graph, address context, WalkLimits limits,
    address schedule_flags, RelationSource source, cfn<u32,address,usize> keep) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field) requires nonzero(keep)
{
    address node_actions = limits.nodes == 0u64 ? address() : alloc_bytes(u64(limits.nodes));
    address frame_marks = plan_cells(limits.frames,1u64);
    usize id = 0u64;
    while (id < limits.nodes) {
        u8 flags = unsafe_position<u8>(relation_cell(schedule_flags,id,1u64));
        bool resolved = (flags & RESOLVED_NODE) != u8(0);
        bool bound = (flags & BOUND_NODE) != u8(0);
        if (resolved || bound) { mark_project_frames(graph,id,frame_marks,source); }
        bool publishes = bound || (resolved && (flags & DIRECT_READ) != u8(0));
        u8 action = u8(resolved ? 1 : 0) | u8(publishes ? 2 : 0);
        unsafe_position<u8>(relation_cell(node_actions,id,1u64)) = action;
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
        if (unsafe_position<u8>(relation_cell(frame_marks,frame_id,1u64)) == u8(0)) { continue; }
        WalkFrame frame = source.frame(graph,frame_id);
        usize first = 0u64;
        usize item = 0u64;
        bool changed = false;
        while (item < frame.writes.count) {
            WalkWrite write = source.write(frame.writes.data,item);
            if (keep(context,write.target) != 0) {
                usize field_index = 0u64;
                while (field_index < write.fields.count) {
                    push_residual_field(field_data, field_count, field_cap,
                        source.field(write.fields.data,field_index));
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

extern "C" void drop_residual_plan(ResidualPlan plan) on cpu {
    if (plan.node_actions.data != address()) { free_bytes(plan.node_actions.data); }
    if (plan.writes.data != address()) { free_bytes(plan.writes.data); }
    if (plan.fields.data != address()) { free_bytes(plan.fields.data); }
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

bool valid_relation_indices(address graph, WalkLimits limits, u32 invalid_variable, RelationSource source) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
{
    if (limits.nodes == 0u64 || invalid_variable != 0) { return false; }
    usize node = 0u64;
    while (node < limits.nodes) {
        WalkSlice edges = source.edges(graph,node);
        usize edge_index = 0u64;
        while (edge_index < edges.count) {
            WalkEdge edge = source.edge(edges.data,edge_index);
            if (edge.source >= limits.nodes) { return false; }
            if (edge.frame != WALK_END && edge.frame >= limits.frames) { return false; }
            edge_index += 1u64;
        }
        node += 1u64;
    }
    usize frame_index = 0u64;
    while (frame_index < limits.frames) {
        WalkFrame frame = source.frame(graph,frame_index);
        if (frame.parent != WALK_END && frame.parent >= frame_index) { return false; }
        usize write_index = 0u64;
        while (write_index < frame.writes.count) {
            WalkWrite write = source.write(frame.writes.data,write_index);
            if (write.target >= limits.nodes) { return false; }
            usize field_index = 0u64;
            while (field_index < write.fields.count) {
                if (source.field(write.fields.data,field_index) >= limits.nodes) { return false; }
                field_index += 1u64;
            }
            write_index += 1u64;
        }
        frame_index += 1u64;
    }
    return true;
}

extern "C" u32 validate_relation_graph(address graph, WalkLimits limits, usize stride, u32 invalid_variable,
    RelationSource source, cfn<u32,address,usize> variable, cfn<void,address> release) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(variable) requires nonzero(release)
{
    if (!valid_relation_indices(graph,limits,invalid_variable,source)) { return 1; }
    EvaluationPlan plan = prepare_relation_plan(graph,limits,WALK_END,stride,source,variable);
    u32 status = count_acyclic(plan.graph,plan.work) == plan.ordinary ? 0 : 2;
    release_relation_plan(plan,release);
    return status;
}
