module bootstrap.relation_order;
import bootstrap.clause_storage;
import bootstrap.ordered_tree;

i32 compare_graph_rows(address left, address right, usize left_count, usize right_count,
    GraphOrderPart part, cfn<i32,address,address,GraphOrderPart,usize> item) on cpu
    requires nonzero(item)
{
    let count = left_count < right_count ? left_count : right_count;
    usize index = 0u64;
    while (index < count) {
        let order = item(left,right,part,index);
        if (order != i32(0)) { return order; }
        index += 1u64;
    }
    return left_count < right_count ? i32(-1) : i32(left_count > right_count);
}

extern "C" i32 compare_graph(GraphOrderOperand left, GraphOrderOperand right, GraphOrderMode mode,
    cfn<i32,address,address,GraphOrderPart,usize> item) on cpu
    requires nonzero(item)
{
    if (left.graph == right.graph) { return i32(0); }
    let prefix = mode == GraphOrderMode::Prefix;
    if (prefix && left.nodes > right.nodes) { return i32(1); }

    let right_nodes = prefix ? left.nodes : right.nodes;
    i32 order = compare_graph_rows(left.graph,right.graph,left.nodes,right_nodes,GraphOrderPart::Node,item);
    if (order != i32(0)) { return order; }

    order = item(left.graph,right.graph,GraphOrderPart::Variables,0u64);
    if (order != i32(0)) { return order; }

    order = compare_graph_rows(left.graph,right.graph,left.frames,right.frames,GraphOrderPart::Frame,item);
    if (order != i32(0)) { return order; }

    return item(left.graph,right.graph,GraphOrderPart::Inputs,0u64);
}

extern "C" address calloc(usize count, usize bytes) on cpu from "ucrtbase.dll";
extern "C" address realloc(address data, usize bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address data) on cpu from "ucrtbase.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

const u8 VALUE_LIVE = u8(16);
const u64 REACHABLE = 1u64;
const u64 VARIABLE = 2u64;
const u64 READS = 4u64;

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
    usize feedback_pending;
    u64 changes;
};

address cell(address data, usize index, u64 stride) on cpu {
    return unsafe_address(address_bits(data) + u64(index) * stride);
}


const usize WALK_END = 18446744073709551615u64;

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
    address cells = calloc(count, bytes);
    if (cells == address()) { abort(); }
    return cells;
}

ReachWork reach_work(WalkLimits limits) on cpu {
    ReachMarks nodes = ReachMarks(plan_cells(limits.nodes,1u64),limits.nodes,0u64);
    ReachMarks frames = ReachMarks(plan_cells(limits.frames,1u64),limits.frames,0u64);
    return ReachWork(nodes,frames,address(),0u64,0u64);
}

bool mark_reachable(inout ReachMarks marks,WalkVisit visit) on cpu {
    address slot = cell(marks.data,visit.node,1u64);
    u8 flags = unsafe_position<u8>(slot);
    u8 bit = visit.read == 0 ? u8(1) : u8(2);
    if ((flags & bit) != u8(0)) { return false; }
    unsafe_position<u8>(slot) = flags | bit;
    marks.count += 1u64;
    return true;
}

extern "C" u32 mark_reachable_frame(address work,WalkVisit visit) on cpu {
    return u32(mark_reachable(unsafe_position<ReachWork>(work).frames,visit));
}

extern "C" void push_reachable(address context,WalkVisit visit) on cpu {
    usize length = unsafe_position<ReachWork>(context).length;
    usize capacity = unsafe_position<ReachWork>(context).capacity;
    address pending = unsafe_position<ReachWork>(context).pending;
    if (length == capacity) {
        capacity = capacity == 0u64 ? 8u64 : capacity * 2u64;
        pending = realloc(pending,capacity * size_of<WalkVisit>());
        if (pending == address()) { abort(); }
        unsafe_position<ReachWork>(context).pending = pending;
        unsafe_position<ReachWork>(context).capacity = capacity;
    }
    unsafe_position<WalkVisit>(cell(pending,length,size_of<WalkVisit>())) = visit;
    unsafe_position<ReachWork>(context).length = length + 1u64;
}

u32 traverse_reachable(address graph,address context,inout ReachWork work,usize root,u32 feedback,
    RelationSource source,cfn<u32,address,address,usize> accept) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field) requires nonzero(accept)
{
    WalkEdges host = WalkEdges(source,c_function(mark_reachable_frame),c_function(push_reachable));
    address state = address_of(work);
    push_reachable(state,WalkVisit(root,0));
    while (work.length != 0u64) {
        work.length -= 1u64;
        WalkVisit visit = unsafe_position<WalkVisit>(cell(work.pending,work.length,size_of<WalkVisit>()));
        if (visit.node == root && visit.read != 0) { return 1; }
        if (!mark_reachable(work.nodes,visit)) { continue; }
        if (accept(graph,context,visit.node) != 0) { return 1; }
        walk_inputs(graph,state,visit,feedback,host);
    }
    return 0;
}

void free_reach_work(ReachWork work) on cpu {
    free(work.pending);
    free(work.frames.data);
    free(work.nodes.data);
}

WalkSlice reachable_ids(ReachMarks marks, usize root, address indices) on cpu {
    address data = plan_cells(marks.count,size_of<usize>());
    usize id = 0u64;
    usize count = 0u64;
    while (id < marks.width) {
        if (unsafe_position<u8>(cell(marks.data,id,1u64)) != u8(0)) {
            unsafe_position<usize>(cell(data,count,size_of<usize>())) = id;
            if (indices != address()) {
                // Zero marks an absent ID. A selected root precedes the original order.
                let index = id == root ? 0u64 : count + usize(id < root && root != WALK_END);
                unsafe_position<usize>(cell(indices,id,size_of<usize>())) = index + 1u64;
            }
            count += 1u64;
        }
        id += 1u64;
    }
    return WalkSlice(data,count);
}

extern "C" u32 ignore_reachable(address graph,address context,usize node) on cpu { return 0; }

extern "C" u32 match_relation(address graph,address context,WalkLimits limits,usize root,u32 feedback,
    RelationSource source,cfn<u32,address,address,usize> accept) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field) requires nonzero(accept)
{
    ReachWork work = reach_work(limits);
    u32 found = traverse_reachable(graph,context,work,root,feedback,source,accept);
    free_reach_work(work);
    return found;
}

RelationSelection select_reachable(address graph,WalkLimits limits,usize root,RelationSource source,u32 with_frames,
    usize first_id) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
{
    ReachWork work = reach_work(limits);
    traverse_reachable(graph,address(),work,root,0,source,c_function(ignore_reachable));
    let node_indices = with_frames != 0 ? plan_cells(limits.nodes,size_of<usize>()) : address();
    let frame_indices = with_frames != 0 ? plan_cells(limits.frames,size_of<usize>()) : address();
    let nodes = reachable_ids(work.nodes,first_id,node_indices);
    let frames = with_frames != 0 ? reachable_ids(work.frames,WALK_END,frame_indices) : WalkSlice(address(),0u64);
    free_reach_work(work);
    return RelationSelection(nodes,frames,root,WalkSlice(node_indices,limits.nodes),frame_indices);
}

extern "C" RelationSelection reachable_relation(address graph,WalkLimits limits,usize root,RelationSource source,u32 with_frames) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge)
    requires nonzero(source.frame) requires nonzero(source.write) requires nonzero(source.field)
{
    return select_reachable(graph,limits,root,source,with_frames,root);
}

extern "C" void release_reachable(RelationSelection selection) on cpu {
    free(selection.frame_indices);
    free(selection.node_indices.data);
    free(selection.frames.data);
    free(selection.nodes.data);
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
    let marking = cell(plan.frames,visit.node,size_of<usize>());
    if (unsafe_position<usize>(marking) == plan.stamp) { return 0; }
    unsafe_position<usize>(marking) = plan.stamp;
    return 1;
}

extern "C" void publish_plan_dependency(address context,WalkVisit visit) on cpu {
    let plan = unsafe_position<PlanDependencies>(context);
    let marking = cell(plan.nodes,visit.node,size_of<usize>());
    if (unsafe_position<usize>(marking) == plan.stamp) { return; }
    unsafe_position<usize>(marking) = plan.stamp;

    if (plan.discovered != address()) {
        let row = cell(plan.rows,visit.node,size_of<Dependencies>());
        if ((unsafe_position<Dependencies>(row).flags & REACHABLE) == 0u64) {
            unsafe_position<Dependencies>(row).flags = REACHABLE;
            unsafe_position<usize>(cell(plan.discovered,plan.count,size_of<usize>())) = visit.node;
            unsafe_position<PlanDependencies>(context).count = plan.count + 1u64;
        }
    }

    if (plan.length == plan.capacity) {
        let capacity = plan.capacity == 0u64 ? 8u64 : plan.capacity * 2u64;
        let values = realloc(plan.values,capacity * size_of<usize>());
        if (values == address()) { abort(); }
        unsafe_position<PlanDependencies>(context).values = values;
        unsafe_position<PlanDependencies>(context).capacity = capacity;
    }
    let values = unsafe_position<PlanDependencies>(context).values;
    unsafe_position<usize>(cell(values,plan.length,size_of<usize>())) = visit.node;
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
        unsafe_position<Dependencies>(cell(rows,root,size_of<Dependencies>())).flags = REACHABLE;
        unsafe_position<usize>(ready) = root;
    }
    let pending = address_of(dependencies);
    let edges = WalkEdges(source,c_function(mark_plan_frame),c_function(publish_plan_dependency));
    usize ordinary_count = 0u64;
    usize index = 0u64;
    while (index < dependencies.count) {
        let id = evaluate ? unsafe_position<usize>(cell(ready,index,size_of<usize>())) : index;
        let bound = variable(graph,id);
        if (bound == 0) { ordinary_count += 1u64; }
        let first = dependencies.length;
        u64 flags = REACHABLE | (bound != 0 ? VARIABLE : 0u64);
        if (evaluate || bound == 0) {
            dependencies.stamp = id + 1u64;
            let reads = walk_inputs(graph,pending,WalkVisit(id,0),0,edges);
            if (evaluate && reads != 0) { flags |= READS; }
        }
        unsafe_position<Dependencies>(cell(rows,id,size_of<Dependencies>())) =
            Dependencies(first,dependencies.length,flags,index);
        index += 1u64;
    }
    free(dependencies.frames);
    free(dependencies.nodes);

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
            if ((unsafe_position<u8>(cell(plan.schedule_flags,id,1u64)) & VALUE_LIVE) != u8(0)) {
                let row = unsafe_position<Dependencies>(cell(plan.graph.rows,id,size_of<Dependencies>()));
                release(cell(plan.values,row.slot,plan.stride));
            }
            id += 1u64;
        }
    }
    free(plan.values);
    free(plan.inputs);
    free(plan.schedule_flags);
    free(plan.work.ready);
    free(plan.work.users);
    free(plan.work.states);
    free(plan.graph.dependencies);
    free(plan.graph.rows);
}

Dependencies input_row(Input input, usize index) on cpu {
    return unsafe_position<Dependencies>(cell(input.rows, index, size_of<Dependencies>()));
}

bool ordinary(Dependencies row) on cpu {
    return (row.flags & (REACHABLE | VARIABLE)) == REACHABLE;
}

usize dependency(Input input, usize index) on cpu {
    return unsafe_position<usize>(cell(input.dependencies, index, 8u64));
}

State state(Workspace work, usize index) on cpu {
    return unsafe_position<State>(cell(work.states, index, size_of<State>()));
}

void store_state(Workspace work, usize index, State row) on cpu {
    unsafe_position<State>(cell(work.states, index, size_of<State>())) = row;
}

void initialize(Input input, Workspace work) on cpu {
    usize index = 0u64;
    while (index < input.count) {
        usize id = index;
        index += 1u64;
        Dependencies source = input_row(input, id);
        if (!ordinary(source)) { continue; }
        usize pending = 0u64;
        u64 changes = (source.flags & READS) == 0u64 ? 0u64 : 1u64;
        usize edge = source.first;
        while (edge < source.end) {
            usize producer = dependency(input, edge);
            edge += 1u64;
            if ((input_row(input, producer).flags & VARIABLE) != 0u64) {
                changes = 1u64;
            } else {
                pending += 1u64;
                State upstream = state(work, producer);
                upstream.users_count += 1u64;
                store_state(work, producer, upstream);
            }
        }
        State row = state(work, id);
        row.pending = pending;
        row.changes = changes;
        store_state(work, id, row);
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
        if (!ordinary(source)) { continue; }
        if (state(work, id).pending == 0u64) {
            unsafe_position<usize>(cell(work.ready, ready, 8u64)) = id;
            ready += 1u64;
        }
        usize edge = source.first;
        while (edge < source.end) {
            usize producer = dependency(input, edge);
            edge += 1u64;
            if ((input_row(input, producer).flags & VARIABLE) == 0u64) {
                State upstream = state(work, producer);
                unsafe_position<usize>(cell(work.users, upstream.users_start + upstream.users_count, 8u64)) = id;
                upstream.users_count += 1u64;
                store_state(work, producer, upstream);
            }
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
    return cell(walk.marks,id,size_of<FeedbackMark>());
}

void enter_feedback_node(Input input,inout FeedbackWalk walk,usize id) on cpu {
    walk.order += 1u64;
    unsafe_position<FeedbackMark>(feedback_mark(walk,id)) = FeedbackMark(walk.order,walk.order);
    unsafe_position<FeedbackVisit>(cell(walk.visits,walk.depth,size_of<FeedbackVisit>())) = FeedbackVisit(id,input_row(input,id).first);
    unsafe_position<usize>(cell(walk.members,walk.length,size_of<usize>())) = id;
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
    let last = unsafe_position<usize>(cell(walk.members,walk.length - 1u64,size_of<usize>()));
    let cyclic = last != root || depends_on_self(input,root,input_row(input,root));
    usize id = WALK_END;
    while (id != root) {
        walk.length -= 1u64;
        id = unsafe_position<usize>(cell(walk.members,walk.length,size_of<usize>()));
        unsafe_position<FeedbackMark>(feedback_mark(walk,id)).low = WALK_END;
        if (cyclic) {
            let slot = cell(input.rows,id,size_of<Dependencies>());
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
            let slot = cell(walk.visits,walk.depth - 1u64,size_of<FeedbackVisit>());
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
                let parent = unsafe_position<FeedbackVisit>(cell(walk.visits,walk.depth - 1u64,size_of<FeedbackVisit>())).id;
                let previous = feedback_mark(walk,parent);
                if (current.low < unsafe_position<FeedbackMark>(previous).low) {
                    unsafe_position<FeedbackMark>(previous).low = current.low;
                }
            }
            if (current.low == current.order) { close_feedback_component(input,walk,visit.id); }
        }
    }
    free(walk.members);
    free(walk.visits);
    free(walk.marks);
}

const u8 FIXED_INPUT = u8(1);
const u8 DIRECT_READ = u8(2);
const u8 RESOLVED_NODE = u8(4);
const u8 BOUND_NODE = u8(8);

usize collect_inputs(Input input, address flags, address inputs) on cpu {
    usize count = 0u64;
    usize id = 0u64;
    while (id < input.count) {
        u64 kind = input_row(input,id).flags & (REACHABLE | VARIABLE | READS);
        if (kind == (REACHABLE | READS)) {
            unsafe_position<u8>(cell(flags,id,1u64)) = DIRECT_READ;
        }
        if ((kind & (REACHABLE | VARIABLE)) == (REACHABLE | VARIABLE)) {
            unsafe_position<u8>(cell(flags,id,1u64)) = BOUND_NODE;
            unsafe_position<usize>(cell(inputs,count,8u64)) = id;
            count += 1u64;
        }
        id += 1u64;
    }
    return count;
}

void fixed_inputs(Input input, Workspace work, address flags, WalkSlice inputs) on cpu {
    usize index = 0u64;
    while (index < inputs.count) {
        usize id = unsafe_position<usize>(cell(inputs.data,index,8u64));
        index += 1u64;
        Dependencies source = input_row(input,id);
        if ((source.flags & READS) != 0u64) { continue; }
        usize edge = source.first;
        while (edge < source.end) {
            usize producer = dependency(input,edge);
            State prerequisite = state(work,producer);
            if (!ordinary(input_row(input,producer)) || prerequisite.pending != 0u64 || prerequisite.changes != 0u64) {
                break;
            }
            edge += 1u64;
        }
        if (edge == source.end) { unsafe_position<u8>(cell(flags,id,1u64)) |= FIXED_INPUT; }
    }
}

// The same edge storage serves graph validation and execution. During feedback
// only ordinary producers that read the previous epoch can re-open an edge.
void publish(Workspace work, usize id, inout usize ready, address flags, bool first) on cpu {
    State row = state(work,id);
    usize edge = row.users_start;
    usize end = edge + row.users_count;
    while (edge < end) {
        usize user = unsafe_position<usize>(cell(work.users,edge,8u64));
        edge += 1u64;
        if (!first && flags != address() && (unsafe_position<u8>(cell(flags,user,1u64)) & RESOLVED_NODE) == u8(0)) {
            continue;
        }
        State next = state(work,user);
        if (first && row.changes != 0u64) {
            next.changes = 1u64;
            next.feedback_pending += 1u64;
        }
        next.pending -= 1u64;
        store_state(work,user,next);
        if (next.pending == 0u64) {
            unsafe_position<usize>(cell(work.ready,ready,8u64)) = user;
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
        publish(work,unsafe_position<usize>(cell(work.ready,ready,8u64)),ready,address(),false);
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

extern "C" usize prune_identity_feedback(address graph,address edges,usize count,usize variable,IdentityFeedbackHost host) on cpu
    requires nonzero(host.edge) requires nonzero(host.next) requires nonzero(host.exchange)
{
    usize index = 0u64;
    usize retained = 0u64;
    while (index < count) {
        usize from = host.edge(edges,index);
        if (from == WALK_END || follow_identity(graph,from,variable,host.next) != variable) {
            if (retained != index) { host.exchange(edges,retained,index); }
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
        paths.pairs = realloc(paths.pairs,paths.capacity * size_of<RoundPathPair>());
        if (paths.pairs == address()) { abort(); }
    }
    unsafe_position<RoundPathPair>(cell(paths.pairs,paths.count,size_of<RoundPathPair>())) = pair;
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
        let before_path = cell(left,edges.condition,1u64);
        let after_path = cell(right,edges.condition,1u64);
        if (unsafe_position<address>(before_path) != unsafe_position<address>(after_path)) {
            add_round_path(paths,RoundPathPair(before_path,after_path));
        }
        index += 1u64;
    }
    return true;
}

extern "C" PathEquivalence compare_relation_paths(address context,PathComparison comparison) on cpu
    requires nonzero(comparison.next) requires nonzero(comparison.same_source) requires nonzero(comparison.prove)
{
    RoundPaths paths = RoundPaths(address(),0u64,0u64);
    RoundEdges edges = comparison.next(context);
    while (edges.before != address()) {
        if (!collect_round_paths(edges,paths,comparison.same_source)) {
            free(paths.pairs);
            return PathEquivalence::Different;
        }
        edges = comparison.next(context);
    }
    let result = paths.count == 0u64 ? PathEquivalence::Equivalent
        : comparison.prove(context,WalkSlice(paths.pairs,paths.count));
    free(paths.pairs);
    return result;
}


address job_value(EvaluationPlan plan,usize id) on cpu {
    return cell(plan.values,input_row(plan.graph,id).slot,plan.stride);
}

bool round_unchanged(EvaluationPlan plan,WalkSlice inputs,address output,inout RoundPaths paths,RoundHost host) on cpu
    requires nonzero(host.edges) requires nonzero(host.same_source) requires nonzero(host.equivalent_path)
{
    paths.count = 0u64;
    usize index = 0u64;
    while (index < inputs.count) {
        let id = unsafe_position<usize>(cell(inputs.data,index,size_of<usize>()));
        let edges = host.edges(job_value(plan,id),cell(output,index,plan.stride));
        if (!collect_round_paths(edges,paths,host.same_source)) { return false; }
        index += 1u64;
    }

    index = 0u64;
    while (index < paths.count) {
        let pair = unsafe_position<RoundPathPair>(cell(paths.pairs,index,size_of<RoundPathPair>()));
        if (host.equivalent_path(pair.before,pair.after) == 0) { return false; }
        index += 1u64;
    }
    return true;
}

extern "C" void solve_relation(address context, EvaluationPlan plan, RoundHost host) on cpu
    requires nonzero(host.initialize) requires nonzero(host.evaluate) requires nonzero(host.observe)
    requires nonzero(host.edges) requires nonzero(host.same_source) requires nonzero(host.equivalent_path)
    requires nonzero(host.release) requires nonzero(host.replace) requires nonzero(host.advance)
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
    usize index = 0u64;
    while (index < inputs.count) {
        let id = unsafe_position<usize>(cell(inputs.data,index,size_of<usize>()));
        host.initialize(job_value(plan,id));
        unsafe_position<u8>(cell(flags,id,1u64)) |= VALUE_LIVE;
        index += 1u64;
    }

    RoundPaths paths = RoundPaths(address(),0u64,0u64);
    usize resolved = 0u64;
    bool initial = true;
    while (true) {
        while (ready != 0u64) {
            ready -= 1u64;
            let id = unsafe_position<usize>(cell(work.ready,ready,8u64));
            host.evaluate(context,id,0,job_value(plan,id));
            unsafe_position<u8>(cell(flags,id,1u64)) |= RESOLVED_NODE | VALUE_LIVE;
            resolved += 1u64;
            publish(work,id,ready,flags,initial);
        }
        if (initial) { fixed_inputs(input,work,flags,inputs); }

        usize active = 0u64;
        index = 0u64;
        while (index < inputs.count) {
            let variable = unsafe_position<usize>(cell(inputs.data,index,size_of<usize>()));
            index += 1u64;
            if (initial || (unsafe_position<u8>(cell(flags,variable,1u64)) & FIXED_INPUT) == u8(0)) {
                host.evaluate(context,variable,1,cell(next_values,active,plan.stride));
                unsafe_position<usize>(cell(next_ids,active,size_of<usize>())) = variable;
                active += 1u64;
            }
        }

        host.observe(context,resolved,inputs.count,active);
        if (round_unchanged(plan,WalkSlice(next_ids,active),next_values,paths,host)) {
            index = 0u64;
            while (index < active) {
                host.release(cell(next_values,index,plan.stride));
                index += 1u64;
            }
            free(next_values);
            free(next_ids);
            free(paths.pairs);
            return;
        }
        index = 0u64;
        while (index < input.count) {
            let id = index;
            index += 1u64;
            State row = state(work,id);
            let flag = cell(flags,id,1u64);
            if (row.changes == 0u64 || (unsafe_position<u8>(flag) & VALUE_LIVE) == u8(0)) { continue; }
            host.release(job_value(plan,id));
            unsafe_position<u8>(flag) &= ~VALUE_LIVE;
            resolved -= 1u64;
            row.pending = row.feedback_pending;
            store_state(work,id,row);
            if (row.pending == 0u64) {
                unsafe_position<usize>(cell(work.ready,ready,8u64)) = id;
                ready += 1u64;
            }
        }
        index = 0u64;
        while (index < active) {
            let id = unsafe_position<usize>(cell(next_ids,index,size_of<usize>()));
            host.replace(job_value(plan,id),cell(next_values,index,plan.stride));
            index += 1u64;
        }
        host.advance(context);
        initial = false;
    }
}

usize old_id(WalkSlice ids, usize index) on cpu {
    return unsafe_position<usize>(cell(ids.data,index,8u64));
}

usize selected_index(address indices, usize id) on cpu {
    return unsafe_position<usize>(cell(indices,id,size_of<usize>()));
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
        output.edge(node,edges.data,index,relation_node_index(map,edge.source),relation_frame_index(map,edge.frame),entry);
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

extern "C" void compact(address graph, address destination, RelationSelection selection, address bindings, RelationSource source, RelationOutput output) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge)
    requires nonzero(source.frame) requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.node) requires nonzero(output.edge)
    requires nonzero(output.frame) requires nonzero(output.write) requires nonzero(output.field)
{
    RelationIndices map = RelationIndices(selection.node_indices.data,selection.frame_indices,
        RelationOffsets(0u64,0u64,WALK_END));
    transfer_node(graph,destination,map,selection.root,bindings,source,output);
    usize index = 0u64;
    while (index < selection.nodes.count) {
        usize id = old_id(selection.nodes,index);
        if (id != selection.root) { transfer_node(graph,destination,map,id,bindings,source,output); }
        index += 1u64;
    }

    index = 0u64;
    while (index < selection.frames.count) {
        transfer_frame(graph,destination,map,old_id(selection.frames,index),bindings,source,output);
        index += 1u64;
    }
}

extern "C" usize import_relation(address graph, address destination, usize root, WalkLimits limits,
    RelationOffsets offsets, address entry, RelationSource source, RelationImportOutput output) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge)
    requires nonzero(source.frame) requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.relation.node) requires nonzero(output.relation.edge)
    requires nonzero(output.relation.frame) requires nonzero(output.relation.write) requires nonzero(output.relation.field)
    requires nonzero(output.reserve) requires nonzero(output.bind_inputs)
{
    let selection = select_reachable(graph,limits,root,source,1,WALK_END);
    let map = RelationIndices(selection.node_indices.data,selection.frame_indices,offsets);
    output.reserve(destination,selection.nodes.count);
    usize index = 0u64;
    while (index < selection.frames.count) {
        transfer_frame(graph,destination,map,old_id(selection.frames,index),address(),source,output.relation);
        index += 1u64;
    }
    if (entry == address()) { output.bind_inputs(destination,selection,offsets.nodes); }
    index = 0u64;
    while (index < selection.nodes.count) {
        transfer_node(graph,destination,map,old_id(selection.nodes,index),entry,source,output.relation);
        index += 1u64;
    }
    let imported = relation_node_index(map,root);
    release_reachable(selection);
    return imported;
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
            address mark = cell(marks,frame,1u64);
            if (unsafe_position<u8>(mark) != u8(0)) { break; }
            unsafe_position<u8>(mark) = u8(1);
            frame = source.frame(graph,frame).parent;
        }
    }
}

extern "C" void project_return(address graph, address context, WalkLimits limits,
    address schedule_flags, RelationSource source, ResidualOutput output) on cpu
    requires nonzero(source.edges) requires nonzero(source.edge) requires nonzero(source.frame)
    requires nonzero(source.write) requires nonzero(source.field)
    requires nonzero(output.node) requires nonzero(output.keep)
    requires nonzero(output.writes) requires nonzero(output.field)
{
    address frame_marks = plan_cells(limits.frames,1u64);
    usize id = 0u64;
    while (id < limits.nodes) {
        u8 flags = unsafe_position<u8>(cell(schedule_flags,id,1u64));
        bool resolved = (flags & RESOLVED_NODE) != u8(0);
        bool bound = (flags & BOUND_NODE) != u8(0);
        if (resolved || bound) { mark_project_frames(graph,id,frame_marks,source); }
        bool publishes = bound || (resolved && (flags & DIRECT_READ) != u8(0));
        output.node(context,id,resolved ? 1 : 0,publishes ? 1 : 0);
        id += 1u64;
    }

    usize index = 0u64;
    while (index < limits.frames) {
        usize frame_id = index;
        index += 1u64;
        if (unsafe_position<u8>(cell(frame_marks,frame_id,1u64)) == u8(0)) { continue; }
        WalkFrame frame = source.frame(graph,frame_id);
        usize first = 0u64;
        usize item = 0u64;
        bool changed = false;
        while (item < frame.writes.count) {
            WalkWrite write = source.write(frame.writes.data,item);
            if (output.keep(context,write.target) != 0) {
                usize field = 0u64;
                while (field < write.fields.count) {
                    output.field(context,source.field(write.fields.data,field));
                    field += 1u64;
                }
            } else {
                if (!changed || first < item) { output.writes(context,frame_id,first,item); }
                first = item + 1u64;
                changed = true;
            }
            item += 1u64;
        }
        if (changed && first < item) { output.writes(context,frame_id,first,item); }
    }
    free(frame_marks);
}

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
    return unsafe_position<ContentWriteSite>(cell(history.data,index,size_of<ContentWriteSite>()));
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
    return unsafe_position<ExitEvent>(cell(events.data,index,size_of<ExitEvent>()));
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
    return unsafe_position<PrefixBoundary>(cell(runs.data,index,16u64));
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
        address place = cell(frames,remaining - 1u64,16u64);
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
