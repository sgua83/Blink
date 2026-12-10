module bootstrap.call_arguments_borrow_ops;
import blink.windows.native_rows;
import bootstrap.borrow_storage;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;

struct BorrowConditionPair { address no; address yes; };

BorrowOutputShape borrow_trees_shape(address trees, BorrowOutputShape layout) on cpu {
    let base = address_bits(trees);
    let tree_size = size_of<OrderedTree>();
    return BorrowOutputShape(
        BorrowEdgeGroup(unsafe_address(base + tree_size), layout.inputs.stride, layout.inputs.condition),
        BorrowEdgeGroup(unsafe_address(base + tree_size * 2u64), layout.calls.stride, layout.calls.condition),
        BorrowEdgeGroup(unsafe_address(base + tree_size * 3u64), layout.reads.stride, layout.reads.condition),
        BorrowEdgeGroup(trees, layout.sources.stride, layout.sources.condition));
}

address borrow_slot(address base, usize index) on cpu {
    return unsafe_address(address_bits(base) + index * size_of<ProjectedBorrowTrees>());
}

void impl_join_borrow_components(address left, usize width, address right, usize right_count,
    address condition, BorrowOutputShape layout, BorrowOutputMerge host,
    cfn<u32,address,address> equal) on cpu
    requires nonzero(layout.sources.stride) requires nonzero(layout.inputs.stride)
    requires nonzero(layout.calls.stride) requires nonzero(layout.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(equal)
{
    usize component = 0u64;
    if (condition == address()) {
        while (component < width && component < right_count) {
            address remaining = address();
            let left_shape = borrow_trees_shape(borrow_slot(left, component), layout);
            let right_shape = borrow_trees_shape(borrow_slot(right, component), layout);
            impl_merge_borrow_output(remaining, ReadWritePaths(address(), address()), left_shape, right_shape, host);
            component += 1u64;
        }
        return;
    }
    let cases = unsafe_position<BorrowConditionPair>(condition);
    address yes_clause = cases.yes;
    address no_clause = cases.no;
    let empty_tree = OrderedTree(address(), 0u64, 0u64, 0u64);
    ProjectedBorrowTrees empty = ProjectedBorrowTrees(empty_tree, empty_tree, empty_tree, empty_tree);
    while (component < width) {
        address left_ptr = borrow_slot(left, component);
        address right_ptr = component < right_count ? borrow_slot(right, component) : address_of(empty);
        if (equal(left_ptr, right_ptr) == 0) {
            let left_shape = borrow_trees_shape(left_ptr, layout);
            impl_restrict_borrow_output(left_shape, address_of(yes_clause), host.clauses.both);
            if (component < right_count) {
                address remaining = address();
                impl_merge_borrow_output(remaining, ReadWritePaths(no_clause, address()),
                    left_shape, borrow_trees_shape(borrow_slot(right, component), layout), host);
            }
        }
        component += 1u64;
    }
}

void impl_project_loop_borrow(BorrowOutputShape output, usize scope, BorrowOutputMerge host,
    address context, cfn<address,address,usize> source) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(source)
{
    if (unsafe_position<OrderedTree>(output.inputs.tree).count == 0u64) { return; }
    OrderedTree previous = unsafe_position<OrderedTree>(output.inputs.tree);
    unsafe_position<OrderedTree>(output.inputs.tree) = OrderedTree(address(), 0u64, 0u64, 0u64);
    address old_tree = address_of(previous);
    FactCursor cursor = ordered_tree_cursor(old_tree, output.inputs.stride);
    BorrowEdgeMerge input_merge = BorrowEdgeMerge(host.clauses, host.inputs.compare, host.inputs.key, address());
    while (true) {
        address edge = ordered_tree_step(old_tree, output.inputs.stride, address_of(cursor), 0);
        if (edge == address()) { break; }
        let key = unsafe_position<BorrowLoopInput>(edge);
        address when = unsafe_position<address>(borrow_edge_condition(output.inputs, edge));
        if (key.level == scope) {
            address replacement = source(context, key.index);
            if (replacement != address()) {
                address remaining = address();
                impl_merge_borrow_output(remaining, ReadWritePaths(when, address()),
                    output, borrow_trees_shape(replacement, output), host);
                clause_release(when);
                continue;
            }
        }
        OrderedPlace place = ordered_tree_seek(output.inputs.tree, output.inputs.stride, edge, host.inputs.compare);
        write_borrow_edge(output.inputs, place, edge, when, BorrowEdgeMode::Canonical, input_merge);
    }
    fact_tree_clear(old_tree);
}

void collect_borrow_group_clauses(BorrowEdgeGroup group, address roots, inout usize cursor) on cpu
    requires nonzero(group.stride) {
    FactCursor rows = ordered_tree_cursor(group.tree, group.stride);
    while (true) {
        address edge = ordered_tree_step(group.tree, group.stride, address_of(rows), 0);
        if (edge == address()) { return; }
        unsafe_position<address>(unsafe_address(address_bits(roots) + cursor * 8u64)) =
            borrow_edge_condition(group, edge);
        cursor += 1u64;
    }
}

address project_borrow_clauses(BorrowOutputShape input, usize total, address context,
    cfn<void,address,address,usize,address> project) on cpu
    requires nonzero(input.sources.stride) requires nonzero(input.inputs.stride)
    requires nonzero(input.calls.stride) requires nonzero(input.reads.stride)
    requires nonzero(project)
{
    address roots = alloc_bytes(total * 8u64);
    address projected = alloc_bytes(total * 8u64);
    if (roots == address() || projected == address()) { abort_memory(); }
    usize cursor = 0u64;
    collect_borrow_group_clauses(input.inputs, roots, cursor);
    collect_borrow_group_clauses(input.calls, roots, cursor);
    collect_borrow_group_clauses(input.reads, roots, cursor);
    collect_borrow_group_clauses(input.sources, roots, cursor);
    project(context, roots, total, projected);
    free_bytes(roots);
    return projected;
}

void restore_borrow_group_clauses(BorrowEdgeGroup output, BorrowEdgeGroup input, address projected,
    inout usize cursor, BorrowEdgeMerge host) on cpu
    requires nonzero(output.stride) requires nonzero(input.stride)
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
{
    FactCursor rows = ordered_tree_cursor(input.tree, input.stride);
    u64 position = 0u64;
    while (true) {
        address edge = ordered_tree_step(input.tree, input.stride, address_of(rows), 0);
        if (edge == address()) { return; }
        address when = unsafe_position<address>(unsafe_address(address_bits(projected) + cursor * 8u64));
        cursor += 1u64;
        OrderedPlace place = ordered_tree_seek_next(output.tree, output.stride, edge, position, host.compare);
        write_borrow_edge(output, place, edge, when, BorrowEdgeMode::Canonical, host);
    }
}

void impl_bind_borrow_output(BorrowOutputShape output, BorrowOutputShape input, u32 rename_sources,
    BorrowOutputMerge host, address context,
    cfn<void,address,address,usize,address> project,
    cfn<void,address,address,address,address> rename_source) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(input.sources.stride) requires nonzero(input.inputs.stride)
    requires nonzero(input.calls.stride) requires nonzero(input.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(project) requires nonzero(rename_source)
{
    usize total = unsafe_position<OrderedTree>(input.inputs.tree).count
        + unsafe_position<OrderedTree>(input.calls.tree).count
        + unsafe_position<OrderedTree>(input.reads.tree).count
        + unsafe_position<OrderedTree>(input.sources.tree).count;
    if (total == 0u64) { return; }
    address projected = project_borrow_clauses(input, total, context, project);
    usize cursor = 0u64;
    restore_borrow_group_clauses(output.inputs, input.inputs, projected, cursor,
        BorrowEdgeMerge(host.clauses, host.inputs.compare, host.inputs.key, address()));
    restore_borrow_group_clauses(output.calls, input.calls, projected, cursor,
        BorrowEdgeMerge(host.clauses, host.calls.compare, host.calls.key, address()));
    restore_borrow_group_clauses(output.reads, input.reads, projected, cursor,
        BorrowEdgeMerge(host.clauses, host.reads.compare, host.reads.key, address()));
    if (rename_sources == 0) {
        restore_borrow_group_clauses(output.sources, input.sources, projected, cursor,
            BorrowEdgeMerge(host.clauses, host.sources.compare, host.sources.key, address()));
    } else {
        FactCursor rows = ordered_tree_cursor(input.sources.tree, input.sources.stride);
        while (true) {
            address edge = ordered_tree_step(input.sources.tree, input.sources.stride, address_of(rows), 0);
            if (edge == address()) { break; }
            address when = unsafe_position<address>(unsafe_address(address_bits(projected) + cursor * 8u64));
            cursor += 1u64;
            rename_source(context, edge, when, output.sources.tree);
        }
    }
    free_bytes(projected);
}

void impl_map_call_borrows(BorrowOutputShape output, BorrowOutputShape input,
    BorrowOutputMerge copy, BorrowOutputMerge move_host, BorrowOutputDrop drop,
    address bindings, cfn<void,address,address,usize,address> project,
    address map_context, cfn<void,address,address,address,inout<ProjectedBorrowTrees>> map_source) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(input.sources.stride) requires nonzero(input.inputs.stride)
    requires nonzero(input.calls.stride) requires nonzero(input.reads.stride)
    requires nonzero(copy.inputs.compare) requires nonzero(copy.inputs.key)
    requires nonzero(copy.calls.compare) requires nonzero(copy.calls.key)
    requires nonzero(copy.reads.compare) requires nonzero(copy.reads.key)
    requires nonzero(copy.clauses.either) requires nonzero(copy.clauses.canonical)
    requires nonzero(copy.clauses.normalized)
    requires nonzero(move_host.sources.compare) requires nonzero(move_host.sources.key)
    requires nonzero(move_host.inputs.compare) requires nonzero(move_host.inputs.key)
    requires nonzero(move_host.calls.compare) requires nonzero(move_host.calls.key)
    requires nonzero(move_host.reads.compare) requires nonzero(move_host.reads.key)
    requires nonzero(move_host.clauses.both) requires nonzero(move_host.clauses.either)
    requires nonzero(move_host.clauses.canonical) requires nonzero(move_host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
    requires nonzero(project) requires nonzero(map_source)
{
    usize total = unsafe_position<OrderedTree>(input.inputs.tree).count
        + unsafe_position<OrderedTree>(input.calls.tree).count
        + unsafe_position<OrderedTree>(input.reads.tree).count
        + unsafe_position<OrderedTree>(input.sources.tree).count;
    if (total == 0u64) { return; }
    address projected = project_borrow_clauses(input, total, bindings, project);
    usize cursor = 0u64;
    restore_borrow_group_clauses(output.inputs, input.inputs, projected, cursor,
        BorrowEdgeMerge(copy.clauses, copy.inputs.compare, copy.inputs.key, address()));
    restore_borrow_group_clauses(output.calls, input.calls, projected, cursor,
        BorrowEdgeMerge(copy.clauses, copy.calls.compare, copy.calls.key, address()));
    restore_borrow_group_clauses(output.reads, input.reads, projected, cursor,
        BorrowEdgeMerge(copy.clauses, copy.reads.compare, copy.reads.key, address()));
    FactCursor rows = ordered_tree_cursor(input.sources.tree, input.sources.stride);
    let empty_tree = OrderedTree(address(), 0u64, 0u64, 0u64);
    ProjectedBorrowTrees mapped = ProjectedBorrowTrees(empty_tree, empty_tree, empty_tree, empty_tree);
    let mapped_shape = BorrowOutputShape(
        BorrowEdgeGroup(address_of(mapped.inputs), output.inputs.stride, output.inputs.condition),
        BorrowEdgeGroup(address_of(mapped.calls), output.calls.stride, output.calls.condition),
        BorrowEdgeGroup(address_of(mapped.reads), output.reads.stride, output.reads.condition),
        BorrowEdgeGroup(address_of(mapped.sources), output.sources.stride, output.sources.condition));
    while (true) {
        address edge = ordered_tree_step(input.sources.tree, input.sources.stride, address_of(rows), 0);
        if (edge == address()) { break; }
        address original = borrow_edge_condition(input.sources, edge);
        address path = unsafe_position<address>(unsafe_address(address_bits(projected) + cursor * 8u64));
        cursor += 1u64;
        map_source(map_context, edge, original, mapped);
        address remaining = address();
        impl_move_borrow_write(remaining, ReadWritePaths(path, address()), output, mapped_shape, move_host, drop);
        clause_release(path);
    }
    free_bytes(projected);
}
