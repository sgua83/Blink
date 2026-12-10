module bootstrap.call_arguments_borrows;
import bootstrap.proof_origins;
import bootstrap.clause_storage;
import bootstrap.output_bindings;

TaskBorrowAction task_borrow_action(TaskBorrowEdge edge, TaskBorrowProjection projection) on cpu {
    if (edge.kind == TaskBorrowSource::Task) {
        if (projection == TaskBorrowProjection::Returned) { return TaskBorrowAction::TakeReturned; }
        if (projection == TaskBorrowProjection::Initialized) { return TaskBorrowAction::TakeInitialized; }
    }
    if (edge.kind == TaskBorrowSource::Inactive && projection == TaskBorrowProjection::Initialized) {
        return TaskBorrowAction::Omit;
    }
    if (projection == TaskBorrowProjection::Writes || projection == TaskBorrowProjection::Places) {
        if (edge.kind == TaskBorrowSource::Task) { return TaskBorrowAction::ProjectCaptures; }
        if (edge.kind == TaskBorrowSource::Position) {
            return projection == TaskBorrowProjection::Places || edge.writable != 0
                ? TaskBorrowAction::Keep : TaskBorrowAction::Omit;
        }
        if (edge.kind == TaskBorrowSource::TaskOutput) {
            // Until completion is received, a memory effect covers all returned owners.
            if (edge.held == TaskBorrowProjection::ReturnedWithCompletion) { return TaskBorrowAction::ProjectReturnedOwners; }
            if (edge.held == TaskBorrowProjection::Writes) { return TaskBorrowAction::ProjectWrites; }
            if (edge.held == TaskBorrowProjection::Places) { return TaskBorrowAction::ProjectRequested; }
        }
        if (edge.kind == TaskBorrowSource::Inactive || edge.kind == TaskBorrowSource::Storage) {
            return TaskBorrowAction::Omit;
        }
    }
    if (edge.kind == TaskBorrowSource::Inactive || edge.kind == TaskBorrowSource::Unresolved) {
        return TaskBorrowAction::Keep;
    }
    return TaskBorrowAction::Defer;
}
void impl_project_task_borrows(usize count, TaskBorrowProjection projection, u32 pending, TaskBorrowHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.emit) requires nonzero(host.emit_pending) {
    usize source = 0u64;
    while (source < count) {
        TaskBorrowEdge edge = host.next(host.context);
        TaskBorrowAction action = task_borrow_action(edge, projection);
        if (action != TaskBorrowAction::Omit) { host.emit(host.context, edge, action); }
        source += 1u64;
    }
    if (pending != 0) { host.emit_pending(host.context); }
}
void impl_project_borrow_fields(BorrowFieldSpan fields, usize count, BorrowFieldKind kind, u32 pending, BorrowFieldHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.reserve) requires nonzero(host.emit) requires nonzero(host.emit_pending) {
    usize source = 0u64;
    while (source < count) {
        let projected = host.next(host.context);
        if (fields.count != 0u64) {
            let tail = host.reserve(host.context, fields.count);
            usize field = 0u64;
            while (field < fields.count) {
                let offset = field * size_of<usize>();
                let from = unsafe_address(address_bits(fields.data) + offset);
                let to = unsafe_address(address_bits(tail) + offset);
                unsafe_position<usize>(to) = unsafe_position<usize>(from);
                field += 1u64;
            }
        }
        BorrowFieldAction action = BorrowFieldAction::Field;
        if (kind == BorrowFieldKind::Element) {
            action = projected != 0 ? BorrowFieldAction::ExpandElement : BorrowFieldAction::Element;
        }
        host.emit(host.context, action, fields.count);
        source += 1u64;
    }
    if (pending != 0) { host.emit_pending(host.context); }
}
void visit_call_source_task(CallSourceShape source,address context,cfn<void,address,CallSourceTaskPart,usize> visit) on cpu
    requires nonzero(visit) {
    visit(context, CallSourceTaskPart::Captures, 0u64);
    visit(context, CallSourceTaskPart::Initialized, 0u64);
    usize output = 0u64;
    while (output < source.outputs) {
        visit(context, CallSourceTaskPart::Output, output);
        output += 1u64;
    }
    usize completion = 0u64;
    while (completion < source.completions) {
        visit(context, CallSourceTaskPart::Completion, completion);
        completion += 1u64;
    }
    usize guard = 0u64;
    while (guard < source.guards) {
        visit(context, CallSourceTaskPart::Guard, guard);
        guard += 1u64;
    }
}
void impl_bind_call_borrow_source(CallSourceShape source, CallSourceHost host) on cpu
    requires nonzero(host.lookup) requires nonzero(host.borrow) requires nonzero(host.identity)
    requires nonzero(host.index) requires nonzero(host.task) requires nonzero(host.finish) {
    if (source.kind == CallSourceKind::Data || source.kind == CallSourceKind::Parameter) {
        if (host.lookup(host.context) == 0) {
            host.finish(host.context, CallSourceKind::Missing);
            return;
        }
        if (source.kind == CallSourceKind::Parameter) {
            usize index = 0u64;
            while (index < source.indices) {
                host.index(host.context, index);
                index += 1u64;
            }
            host.borrow(host.context);
            host.finish(host.context, CallSourceKind::Parameter);
        } else if (host.borrow(host.context) == 0 && host.identity(host.context) == 0) {
            host.finish(host.context, CallSourceKind::Missing);
        }
        return;
    }
    if (source.kind == CallSourceKind::Task) {
        visit_call_source_task(source,host.context,host.task);
    }
    host.finish(host.context, source.kind);
}
void rename_output_source(address bindings,OutputSourceHost host,OutputSourcePart part,usize index) on cpu
    requires nonzero(host.identity) requires nonzero(host.rename) {
    let original = host.identity(host.context,part,index);
    if (original == address()) { return; }
    let replacement = find_output_binding(bindings,original);
    if (replacement != address()) { host.rename(host.context,part,index,replacement); }
}
void impl_bind_output_borrow_source(CallSourceShape source,address bindings,OutputSourceHost host) on cpu
    requires nonzero(host.identity) requires nonzero(host.rename) requires nonzero(host.child) requires nonzero(host.task) {
    if (source.kind == CallSourceKind::Keep) { return; }
    if (source.kind == CallSourceKind::Task) {
        visit_call_source_task(source,host.context,host.task);
        return;
    }
    if (source.kind == CallSourceKind::Data || source.kind == CallSourceKind::Parameter) {
        rename_output_source(bindings,host,OutputSourcePart::Root,0u64);
        usize index = 0u64;
        while (index < source.indices) {
            rename_output_source(bindings,host,OutputSourcePart::Index,index);
            index += 1u64;
        }
        return;
    }
    host.child(host.context,source.kind);
    if (source.kind == CallSourceKind::Element) {
        rename_output_source(bindings,host,OutputSourcePart::Index,0u64);
    } else if (source.kind == CallSourceKind::TaskOutput) {
        usize result = 0u64;
        while (result < source.indices) {
            rename_output_source(bindings,host,OutputSourcePart::TaskResult,result);
            result += 1u64;
        }
    }
}
i32 impl_compare_loop_borrow_key(address left,address right) on cpu {
    let a=unsafe_position<BorrowLoopInput>(left);
    let b=unsafe_position<BorrowLoopInput>(right);
    if(a.level!=b.level){return a.level<b.level ? i32(-1) : i32(1);}
    return a.index==b.index ? i32(0) : a.index<b.index ? i32(-1) : i32(1);
}
void impl_copy_loop_borrow_key(address source,address output) on cpu {
    unsafe_position<BorrowLoopInput>(output)=unsafe_position<BorrowLoopInput>(source);
}
void impl_union_selected_borrow_sources(BorrowEdgeGroup source,BorrowEdgeMerge host,
    BorrowSourceSelection selection) on cpu
    requires nonzero(source.stride)
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(selection.accept) requires nonzero(selection.destination)
{
    FactCursor cursor = ordered_tree_cursor(source.tree,source.stride);
    address destination = address();
    u64 position = 0u64;
    while (true) {
        address edge = ordered_tree_step(source.tree,source.stride,address_of(cursor),0);
        if (edge == address()) { return; }
        if (selection.accept(selection.context,edge) == 0) { continue; }
        if (destination == address()) { destination = selection.destination(selection.context); }
        address incoming = unsafe_position<address>(borrow_edge_condition(source,edge));
        clause_retain(incoming);
        OrderedPlace place = ordered_tree_seek_next(destination,source.stride,edge,position,host.compare);
        let output = BorrowEdgeGroup(destination,source.stride,source.condition);
        write_borrow_edge(output,place,edge,incoming,BorrowEdgeMode::Union,host);
    }
}
address read_write_visibility(address remaining,ReadWritePaths paths) on cpu {
    address visible = paths.written;
    if (remaining != address()) {
        visible = paths.written == address() ? remaining
            : combine_clause_both(remaining,paths.written);
    }
    return visible;
}
void finish_read_write(inout address remaining,ReadWritePaths paths,address visible) on cpu {
    if (remaining != address() && paths.written != address()) {
        clause_release(visible);
    }
    if (paths.unwritten == address()) { return; }
    if (remaining == address()) {
        clause_retain(paths.unwritten);
        remaining = paths.unwritten;
    } else {
        address earlier = combine_clause_both(remaining,paths.unwritten);
        clause_release(remaining);
        remaining = earlier;
    }
}
void impl_merge_borrow_output(inout address remaining, ReadWritePaths paths,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
{
    address visible = read_write_visibility(remaining,paths);
    address path = visible == address() ? address() : address_of(visible);
    union_borrow_edges(output.sources,input.sources,path,
        BorrowEdgeMerge(host.clauses,host.sources.compare,host.sources.key,address()));
    union_borrow_edges(output.inputs,input.inputs,path,
        BorrowEdgeMerge(host.clauses,host.inputs.compare,host.inputs.key,address()));
    union_borrow_edges(output.calls,input.calls,path,
        BorrowEdgeMerge(host.clauses,host.calls.compare,host.calls.key,address()));
    union_borrow_edges(output.reads,input.reads,path,
        BorrowEdgeMerge(host.clauses,host.reads.compare,host.reads.key,address()));
    finish_read_write(remaining,paths,visible);
}
bool borrow_clause_is_always(address clause) on cpu {
    if (unsafe_position<StoredClause>(clause).kind != StoredClauseKind::Facts) { return false; }
    return unsafe_position<OrderedTree>(query_facts_read(clause)).count == 0u64;
}
void merge_owned_borrow_edges(BorrowEdgeGroup output,address owner,address path,
    BorrowEdgeMerge host,cfn<void,address> release_key) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(release_key)
{
    if (unsafe_position<OrderedTree>(owner).count == 0u64) {
        fact_tree_clear(owner);
        return;
    }
    address condition = address();
    if (path != address()) {
        address candidate = unsafe_position<address>(path);
        if (!borrow_clause_is_always(candidate)) { condition = candidate; }
    }
    if (unsafe_position<OrderedTree>(output.tree).count == 0u64) {
        if (condition != address()) {
            let group = BorrowEdgeGroup(owner,output.stride,output.condition);
            restrict_borrow_edges(group,condition,host.clauses.both);
        }
        fact_tree_clear(output.tree);
        unsafe_position<OrderedTree>(output.tree) = unsafe_position<OrderedTree>(owner);
        unsafe_position<OrderedTree>(owner) = OrderedTree(address(),0u64,0u64,0u64);
        return;
    }

    FactCursor rows = ordered_tree_cursor(owner,output.stride);
    u64 position = 0u64;
    while (true) {
        address edge = ordered_tree_step(owner,output.stride,address_of(rows),0);
        if (edge == address()) { break; }
        address incoming = unsafe_position<address>(borrow_edge_condition(output,edge));
        if (condition != address() && incoming != condition) {
            address matched = host.clauses.both(incoming,condition);
            clause_release(incoming);
            incoming = matched;
        }
        OrderedPlace place = ordered_tree_seek_next(output.tree,output.stride,edge,position,host.compare);
        if (write_borrow_edge(output,place,edge,incoming,BorrowEdgeMode::Union,host) == 0) {
            release_key(edge);
        }
    }
    fact_tree_clear(owner);
}
void impl_merge_evaluated_borrow_edges(BorrowEdgeGroup output,usize count,address expansions,usize expanded_count,
    address context,BorrowEdgeMerge host,cfn<EvaluatedBorrowEdge,address,usize,u32> evaluate,cfn<void,address,address> move_key,
    cfn<void,address> release_key) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(evaluate) requires nonzero(move_key) requires nonzero(release_key)
{
    BorrowEdgeMerge move_sources = BorrowEdgeMerge(host.clauses,host.compare,move_key,host.normal);
    usize index = 0u64;
    usize expansion = 0u64;
    usize binding = 0u64;
    BorrowExpansion next = expanded_count == 0u64 ? BorrowExpansion(count,0u64) : unsafe_position<BorrowExpansion>(expansions);
    while (index < count) {
        let expanded = index == next.edge;
        usize selected = index;
        if (expanded) {
            if (binding == next.end) {
                expansion += 1u64;
                next = expansion == expanded_count ? BorrowExpansion(count,0u64)
                    : unsafe_position<BorrowExpansion>(unsafe_address(address_bits(expansions) + expansion * size_of<BorrowExpansion>()));
                index += 1u64;
                continue;
            }
            selected = binding;
            binding += 1u64;
        } else {
            index += 1u64;
        }

        EvaluatedBorrowEdge edge = evaluate(context,selected,u32(expanded));
        if (edge.borrowed == address()) {
            merge_owned_borrow_edges(output,address_of(edge.owned),edge.path,move_sources,release_key);
        } else {
            BorrowEdgeGroup source = BorrowEdgeGroup(edge.borrowed,output.stride,output.condition);
            union_borrow_edges(output,source,edge.path,host);
        }
    }
}
void restrict_borrow_edges(BorrowEdgeGroup group,address condition,cfn<address,address,address> both) on cpu
    requires nonzero(both) {
    if (unsafe_position<OrderedTree>(group.tree).count == 0u64 || borrow_clause_is_always(condition)) { return; }
    FactCursor cursor = ordered_tree_cursor(group.tree,group.stride);
    while (true) {
        address edge = ordered_tree_step(group.tree,group.stride,address_of(cursor),0);
        if (edge == address()) { return; }
        address current = borrow_edge_condition(group,edge);
        address previous = unsafe_position<address>(current);
        if (previous != condition) {
            unsafe_position<address>(current) = both(previous,condition);
            clause_release(previous);
        }
    }
}
void impl_restrict_borrow_output(BorrowOutputShape output,address path,cfn<address,address,address> both) on cpu
    requires nonzero(both) {
    address condition = unsafe_position<address>(path);
    if (borrow_clause_is_always(condition)) { return; }
    restrict_borrow_edges(output.sources,condition,both);
    restrict_borrow_edges(output.inputs,condition,both);
    restrict_borrow_edges(output.calls,condition,both);
    restrict_borrow_edges(output.reads,condition,both);
}
void move_borrow_output(BorrowOutputShape output,BorrowOutputShape input,address path,
    BorrowOutputMerge host,BorrowOutputDrop drop) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
{
    merge_owned_borrow_edges(output.sources,input.sources.tree,path,
        BorrowEdgeMerge(host.clauses,host.sources.compare,host.sources.key,address()),drop.sources);
    merge_owned_borrow_edges(output.inputs,input.inputs.tree,path,
        BorrowEdgeMerge(host.clauses,host.inputs.compare,host.inputs.key,address()),drop.inputs);
    merge_owned_borrow_edges(output.calls,input.calls.tree,path,
        BorrowEdgeMerge(host.clauses,host.calls.compare,host.calls.key,address()),drop.calls);
    merge_owned_borrow_edges(output.reads,input.reads.tree,path,
        BorrowEdgeMerge(host.clauses,host.reads.compare,host.reads.key,address()),drop.reads);
}
void impl_move_borrow_write(inout address remaining, ReadWritePaths paths,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host, BorrowOutputDrop drop) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
{
    address visible = read_write_visibility(remaining,paths);
    address path = visible == address() ? address() : address_of(visible);
    move_borrow_output(output,input,path,host,drop);
    finish_read_write(remaining,paths,visible);
}
void impl_project_borrow_sources(BorrowOutputShape output,BorrowEdgeGroup source,address context,
    BorrowOutputMerge host,BorrowOutputDrop drop,cfn<void,address,address,address,inout<ProjectedBorrowTrees>> map) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads) requires nonzero(map)
{
    FactCursor input = ordered_tree_cursor(source.tree,source.stride);
    let empty = OrderedTree(address(),0u64,0u64,0u64);
    ProjectedBorrowTrees value = ProjectedBorrowTrees(empty,empty,empty,empty);
    let trees = BorrowOutputShape(
        BorrowEdgeGroup(address_of(value.inputs),output.inputs.stride,output.inputs.condition),
        BorrowEdgeGroup(address_of(value.calls),output.calls.stride,output.calls.condition),
        BorrowEdgeGroup(address_of(value.reads),output.reads.stride,output.reads.condition),
        BorrowEdgeGroup(address_of(value.sources),output.sources.stride,output.sources.condition));
    while (true) {
        let origin = ordered_tree_step(source.tree,source.stride,address_of(input),0);
        if (origin == address()) { return; }
        let path = borrow_edge_condition(source,origin);
        map(context,origin,path,value);
        move_borrow_output(output,trees,path,host,drop);
    }
}
void impl_replay_borrow_sources(BorrowEdgeGroup output,BorrowEdgeGroup source,address context,
    BorrowEdgeMerge host,cfn<void,address> drop,cfn<void,address,address,address,inout<OrderedTree>> read) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop) requires nonzero(read)
{
    FactCursor input = ordered_tree_cursor(source.tree,source.stride);
    OrderedTree value = OrderedTree(address(),0u64,0u64,0u64);
    while (true) {
        let origin = ordered_tree_step(source.tree,source.stride,address_of(input),0);
        if (origin == address()) { return; }
        let path = borrow_edge_condition(source,origin);
        read(context,origin,path,value);
        merge_owned_borrow_edges(output,address_of(value),path,host,drop);
    }
}
void impl_move_replayed_source_write(inout address remaining,ReadWritePaths paths,
    BorrowEdgeGroup output,address incoming,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop)
{
    address visible = read_write_visibility(remaining,paths);
    address path = visible == address() ? address() : address_of(visible);
    merge_owned_borrow_edges(output,incoming,path,host,drop);
    finish_read_write(remaining,paths,visible);
}
void impl_finish_replayed_source_history(inout address earlier,
    BorrowEdgeGroup initial,address writes,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(initial.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop)
{
    if (earlier != address()) {
        restrict_borrow_edges(initial,earlier,host.clauses.both);
        clause_release(earlier);
        earlier = address();
    }
    merge_owned_borrow_edges(initial,writes,address(),host,drop);
    unsafe_position<OrderedTree>(writes) = unsafe_position<OrderedTree>(initial.tree);
    unsafe_position<OrderedTree>(initial.tree) = OrderedTree(address(),0u64,0u64,0u64);
}
void impl_finish_borrow_history(inout address earlier,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host, BorrowOutputDrop drop) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
{
    if (earlier != address()) {
        impl_restrict_borrow_output(output,address_of(earlier),host.clauses.both);
        clause_release(earlier);
        earlier = address();
    }
    move_borrow_output(output,input,address(),host,drop);
}
void visit_borrow_output_group(BorrowEdgeGroup group,BorrowCallPart part,usize offset,address context,
    cfn<void,address,BorrowCallPart,address> visit) on cpu requires nonzero(visit) {
    FactCursor cursor = ordered_tree_cursor(group.tree,group.stride);
    while (true) {
        address edge = ordered_tree_step(group.tree,group.stride,address_of(cursor),0);
        if (edge == address()) { return; }
        visit(context,part,unsafe_address(address_bits(edge)+offset));
    }
}
void impl_bind_borrow_output(BorrowOutputShape shape,u32 rename_sources,BorrowOutputHost host) on cpu
    requires nonzero(host.collect) requires nonzero(host.project)
    requires nonzero(host.restore) requires nonzero(host.rename_source) {
    visit_borrow_output_group(shape.inputs,BorrowCallPart::Inputs,shape.inputs.condition,host.context,host.collect);
    visit_borrow_output_group(shape.calls,BorrowCallPart::Calls,shape.calls.condition,host.context,host.collect);
    visit_borrow_output_group(shape.reads,BorrowCallPart::Reads,shape.reads.condition,host.context,host.collect);
    visit_borrow_output_group(shape.sources,BorrowCallPart::Sources,shape.sources.condition,host.context,host.collect);
    host.project(host.context);
    visit_borrow_output_group(shape.inputs,BorrowCallPart::Inputs,0u64,host.context,host.restore);
    visit_borrow_output_group(shape.calls,BorrowCallPart::Calls,0u64,host.context,host.restore);
    visit_borrow_output_group(shape.reads,BorrowCallPart::Reads,0u64,host.context,host.restore);
    if (rename_sources == 0) {
        visit_borrow_output_group(shape.sources,BorrowCallPart::Sources,0u64,host.context,host.restore);
    } else {
        visit_borrow_output_group(shape.sources,BorrowCallPart::Sources,0u64,host.context,host.rename_source);
    }
}
void impl_map_call_borrows(BorrowCallCounts counts, BorrowCallHost host) on cpu
    requires nonzero(host.collect) requires nonzero(host.project)
    requires nonzero(host.restore) requires nonzero(host.map_source) {
    if (counts.inputs != 0u64) { host.collect(host.context, BorrowCallPart::Inputs); }
    if (counts.calls != 0u64) { host.collect(host.context, BorrowCallPart::Calls); }
    if (counts.reads != 0u64) { host.collect(host.context, BorrowCallPart::Reads); }
    if (counts.sources != 0u64) { host.collect(host.context, BorrowCallPart::Sources); }
    host.project(host.context);
    if (counts.inputs != 0u64) { host.restore(host.context, BorrowCallPart::Inputs); }
    if (counts.calls != 0u64) { host.restore(host.context, BorrowCallPart::Calls); }
    if (counts.reads != 0u64) { host.restore(host.context, BorrowCallPart::Reads); }
    usize source = 0u64;
    while (source < counts.sources) {
        host.map_source(host.context);
        source += 1u64;
    }
}
