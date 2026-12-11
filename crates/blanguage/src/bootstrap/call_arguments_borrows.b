module bootstrap.call_arguments_borrows;
import bootstrap.proof_origins;
import bootstrap.clause_storage;
import bootstrap.output_bindings;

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
extern "C" void impl_bind_call_borrow_source(
    CallSourceShape source, address context,
    cfn<u32,address> lookup, cfn<u32,address> borrow, cfn<u32,address> identity,
    cfn<void,address,usize> at_index, cfn<void,address,CallSourceTaskPart,usize> task,
    cfn<void,address,CallSourceKind> finish) on cpu
    requires nonzero(lookup) requires nonzero(borrow) requires nonzero(identity)
    requires nonzero(at_index) requires nonzero(task) requires nonzero(finish) {
    if (source.kind == CallSourceKind::Data || source.kind == CallSourceKind::Parameter) {
        if (lookup(context) == 0) {
            finish(context, CallSourceKind::Missing);
            return;
        }
        if (source.kind == CallSourceKind::Parameter) {
            usize i = 0u64;
            while (i < source.indices) {
                at_index(context, i);
                i += 1u64;
            }
            borrow(context);
            finish(context, CallSourceKind::Parameter);
        } else if (borrow(context) == 0 && identity(context) == 0) {
            finish(context, CallSourceKind::Missing);
        }
        return;
    }
    if (source.kind == CallSourceKind::Task) {
        visit_call_source_task(source, context, task);
    }
    finish(context, source.kind);
}
void rename_output_source(
    address bindings, address context,
    cfn<address,address,OutputSourcePart,usize> identity,
    cfn<void,address,OutputSourcePart,usize,address> rename,
    OutputSourcePart part, usize index) on cpu
    requires nonzero(identity) requires nonzero(rename) {
    let original = identity(context, part, index);
    if (original == address()) { return; }
    let replacement = find_output_binding(bindings, original);
    if (replacement != address()) { rename(context, part, index, replacement); }
}
extern "C" void impl_bind_output_borrow_source(
    CallSourceShape source, address bindings, address context,
    cfn<address,address,OutputSourcePart,usize> identity,
    cfn<void,address,OutputSourcePart,usize,address> rename,
    cfn<void,address,CallSourceKind> child,
    cfn<void,address,CallSourceTaskPart,usize> task) on cpu
    requires nonzero(identity) requires nonzero(rename) requires nonzero(child) requires nonzero(task) {
    if (source.kind == CallSourceKind::Keep) { return; }
    if (source.kind == CallSourceKind::Task) {
        visit_call_source_task(source, context, task);
        return;
    }
    if (source.kind == CallSourceKind::Data || source.kind == CallSourceKind::Parameter) {
        rename_output_source(bindings, context, identity, rename, OutputSourcePart::Root, 0u64);
        usize i = 0u64;
        while (i < source.indices) {
            rename_output_source(bindings, context, identity, rename, OutputSourcePart::Index, i);
            i += 1u64;
        }
        return;
    }
    child(context, source.kind);
    if (source.kind == CallSourceKind::Element) {
        rename_output_source(bindings, context, identity, rename, OutputSourcePart::Index, 0u64);
    } else if (source.kind == CallSourceKind::TaskOutput) {
        usize result = 0u64;
        while (result < source.indices) {
            rename_output_source(bindings, context, identity, rename, OutputSourcePart::TaskResult, result);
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
    address context,cfn<u32,address,address> accept,cfn<address,address> destination) on cpu
    requires nonzero(source.stride)
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(accept) requires nonzero(destination)
{
    FactCursor cursor = ordered_tree_cursor(source.tree,source.stride);
    address target = address();
    u64 position = 0u64;
    while (true) {
        address edge = ordered_tree_step(source.tree,source.stride,address_of(cursor),0);
        if (edge == address()) { return; }
        if (accept(context,edge) == 0) { continue; }
        if (target == address()) { target = destination(context); }
        address incoming = unsafe_position<address>(borrow_edge_condition(source,edge));
        if (borrow_clause_is_impossible(incoming)) { continue; }
        clause_retain(incoming);
        OrderedPlace place = ordered_tree_seek_next(target,source.stride,edge,position,host.compare);
        let output = BorrowEdgeGroup(target,source.stride,source.condition);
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
{
    address visible = read_write_visibility(remaining,paths);
    if (visible == address() || !borrow_clause_is_impossible(visible)) {
        address path = visible == address() ? address() : address_of(visible);
        union_borrow_edges(output.sources,input.sources,path,
            BorrowEdgeMerge(host.sources.compare,host.sources.key,address()));
        union_borrow_edges(output.inputs,input.inputs,path,
            BorrowEdgeMerge(host.inputs.compare,host.inputs.key,address()));
        union_borrow_edges(output.calls,input.calls,path,
            BorrowEdgeMerge(host.calls.compare,host.calls.key,address()));
        union_borrow_edges(output.reads,input.reads,path,
            BorrowEdgeMerge(host.reads.compare,host.reads.key,address()));
    }
    finish_read_write(remaining,paths,visible);
}
bool borrow_clause_is_always(address clause) on cpu {
    if (unsafe_position<StoredClause>(clause).kind != StoredClauseKind::Facts) { return false; }
    return unsafe_position<OrderedTree>(query_facts_read(clause)).count == 0u64;
}
bool borrow_clause_is_impossible(address clause) on cpu {
    return unsafe_position<StoredClause>(clause).kind == StoredClauseKind::Impossible;
}
void release_borrow_output(BorrowOutputShape layout, BorrowOutputShape target, BorrowOutputDrop drop) on cpu
    requires nonzero(layout.sources.stride) requires nonzero(layout.inputs.stride)
    requires nonzero(layout.calls.stride) requires nonzero(layout.reads.stride)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
{
    release_borrow_edge_tree(BorrowEdgeGroup(target.sources.tree,layout.sources.stride,layout.sources.condition),drop.sources);
    release_borrow_edge_tree(BorrowEdgeGroup(target.inputs.tree,layout.inputs.stride,layout.inputs.condition),drop.inputs);
    release_borrow_edge_tree(BorrowEdgeGroup(target.calls.tree,layout.calls.stride,layout.calls.condition),drop.calls);
    release_borrow_edge_tree(BorrowEdgeGroup(target.reads.tree,layout.reads.stride,layout.reads.condition),drop.reads);
}
void merge_owned_borrow_edges(BorrowEdgeGroup output,address owner,address path,
    BorrowEdgeMerge host,cfn<void,address> release_key) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(release_key)
{
    if (unsafe_position<OrderedTree>(owner).count == 0u64) {
        fact_tree_clear(owner);
        return;
    }
    address condition = address();
    if (path != address()) {
        address candidate = unsafe_position<address>(path);
        if (borrow_clause_is_impossible(candidate)) {
            release_borrow_edge_tree(BorrowEdgeGroup(owner,output.stride,output.condition),release_key);
            return;
        }
        if (!borrow_clause_is_always(candidate)) { condition = candidate; }
    }
    if (unsafe_position<OrderedTree>(output.tree).count == 0u64) {
        if (condition != address()) {
            let group = BorrowEdgeGroup(owner,output.stride,output.condition);
            restrict_borrow_edges(group,condition);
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
        if (borrow_clause_is_impossible(incoming)) {
            clause_release(incoming);
            release_key(edge);
            continue;
        }
        if (condition != address() && incoming != condition) {
            address matched = combine_clause_both(incoming,condition);
            clause_release(incoming);
            incoming = matched;
            if (borrow_clause_is_impossible(incoming)) {
                clause_release(incoming);
                release_key(edge);
                continue;
            }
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
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(evaluate) requires nonzero(move_key) requires nonzero(release_key)
{
    BorrowEdgeMerge move_sources = BorrowEdgeMerge(host.compare,move_key,host.normal);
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
void restrict_borrow_edges(BorrowEdgeGroup group,address condition) on cpu {
    if (unsafe_position<OrderedTree>(group.tree).count == 0u64 || borrow_clause_is_always(condition)) { return; }
    FactCursor cursor = ordered_tree_cursor(group.tree,group.stride);
    while (true) {
        address edge = ordered_tree_step(group.tree,group.stride,address_of(cursor),0);
        if (edge == address()) { return; }
        address current = borrow_edge_condition(group,edge);
        address previous = unsafe_position<address>(current);
        if (previous != condition) {
            unsafe_position<address>(current) = combine_clause_both(previous,condition);
            clause_release(previous);
        }
    }
}
void impl_restrict_borrow_output(BorrowOutputShape output,address path) on cpu {
    address condition = unsafe_position<address>(path);
    if (borrow_clause_is_always(condition)) { return; }
    restrict_borrow_edges(output.sources,condition);
    restrict_borrow_edges(output.inputs,condition);
    restrict_borrow_edges(output.calls,condition);
    restrict_borrow_edges(output.reads,condition);
}
void move_borrow_output(BorrowOutputShape output,BorrowOutputShape input,address path,
    BorrowOutputMerge host,BorrowOutputDrop drop) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
{
    merge_owned_borrow_edges(output.sources,input.sources.tree,path,
        BorrowEdgeMerge(host.sources.compare,host.sources.key,address()),drop.sources);
    merge_owned_borrow_edges(output.inputs,input.inputs.tree,path,
        BorrowEdgeMerge(host.inputs.compare,host.inputs.key,address()),drop.inputs);
    merge_owned_borrow_edges(output.calls,input.calls.tree,path,
        BorrowEdgeMerge(host.calls.compare,host.calls.key,address()),drop.calls);
    merge_owned_borrow_edges(output.reads,input.reads.tree,path,
        BorrowEdgeMerge(host.reads.compare,host.reads.key,address()),drop.reads);
}
void impl_move_borrow_write(inout address remaining, ReadWritePaths paths,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host, BorrowOutputDrop drop) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
{
    address visible = read_write_visibility(remaining,paths);
    if (visible != address() && borrow_clause_is_impossible(visible)) {
        release_borrow_output(output,input,drop);
    } else {
        address path = visible == address() ? address() : address_of(visible);
        move_borrow_output(output,input,path,host,drop);
    }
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
        if (borrow_clause_is_impossible(unsafe_position<address>(path))) { continue; }
        map(context,origin,path,value);
        move_borrow_output(output,trees,path,host,drop);
    }
}
void impl_replay_borrow_sources(BorrowEdgeGroup output,BorrowEdgeGroup source,address context,
    BorrowEdgeMerge host,cfn<void,address> drop,cfn<void,address,address,address,inout<OrderedTree>> read) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(drop) requires nonzero(read)
{
    FactCursor input = ordered_tree_cursor(source.tree,source.stride);
    OrderedTree value = OrderedTree(address(),0u64,0u64,0u64);
    while (true) {
        let origin = ordered_tree_step(source.tree,source.stride,address_of(input),0);
        if (origin == address()) { return; }
        let path = borrow_edge_condition(source,origin);
        if (borrow_clause_is_impossible(unsafe_position<address>(path))) { continue; }
        read(context,origin,path,value);
        merge_owned_borrow_edges(output,address_of(value),path,host,drop);
    }
}
void impl_move_replayed_source_write(inout address remaining,ReadWritePaths paths,
    BorrowEdgeGroup output,address incoming,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(drop)
{
    address visible = read_write_visibility(remaining,paths);
    if (visible != address() && borrow_clause_is_impossible(visible)) {
        release_borrow_edge_tree(BorrowEdgeGroup(incoming,output.stride,output.condition),drop);
    } else {
        address path = visible == address() ? address() : address_of(visible);
        merge_owned_borrow_edges(output,incoming,path,host,drop);
    }
    finish_read_write(remaining,paths,visible);
}
void impl_finish_replayed_source_history(inout address earlier,
    BorrowEdgeGroup initial,address writes,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(initial.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(drop)
{
    if (earlier != address()) {
        if (borrow_clause_is_impossible(earlier)) {
            release_borrow_edge_tree(initial,drop);
        } else {
            restrict_borrow_edges(initial,earlier);
        }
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
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
{
    if (earlier != address()) {
        if (borrow_clause_is_impossible(earlier)) {
            release_borrow_output(output,output,drop);
        } else {
            impl_restrict_borrow_output(output,address_of(earlier));
        }
        clause_release(earlier);
        earlier = address();
    }
    move_borrow_output(output,input,address(),host,drop);
}
