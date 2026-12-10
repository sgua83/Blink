module bootstrap.call_arguments_borrow_project;
import bootstrap.borrow_storage;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;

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

void project_task_borrow_edge(
    BorrowOutputShape output, BorrowEdgeGroup sources, address origin, TaskBorrowProjection projection,
    BorrowOutputMerge move_host, BorrowOutputDrop drop,
    address context,
    cfn<TaskBorrowEdge,address> classify,
    cfn<void,address,address,TaskBorrowAction,inout<ProjectedBorrowTrees>> emit) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(move_host.sources.compare) requires nonzero(move_host.sources.key)
    requires nonzero(move_host.inputs.compare) requires nonzero(move_host.inputs.key)
    requires nonzero(move_host.calls.compare) requires nonzero(move_host.calls.key)
    requires nonzero(move_host.reads.compare) requires nonzero(move_host.reads.key)
    requires nonzero(move_host.clauses.both) requires nonzero(move_host.clauses.either)
    requires nonzero(move_host.clauses.canonical) requires nonzero(move_host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
    requires nonzero(classify) requires nonzero(emit)
{
    TaskBorrowEdge edge = classify(origin);
    TaskBorrowAction action = task_borrow_action(edge, projection);
    if (action == TaskBorrowAction::Omit) { return; }
    let empty_tree = OrderedTree(address(), 0u64, 0u64, 0u64);
    ProjectedBorrowTrees value = ProjectedBorrowTrees(empty_tree, empty_tree, empty_tree, empty_tree);
    let value_shape = BorrowOutputShape(
        BorrowEdgeGroup(address_of(value.inputs), output.inputs.stride, output.inputs.condition),
        BorrowEdgeGroup(address_of(value.calls), output.calls.stride, output.calls.condition),
        BorrowEdgeGroup(address_of(value.reads), output.reads.stride, output.reads.condition),
        BorrowEdgeGroup(address_of(value.sources), output.sources.stride, output.sources.condition));
    emit(context, origin, action, value);
    address when = unsafe_position<address>(borrow_edge_condition(sources, origin));
    address remaining = address();
    impl_move_borrow_write(remaining, ReadWritePaths(when, address()), output, value_shape, move_host, drop);
}

void impl_project_task_borrows(
    BorrowOutputShape output, BorrowOutputShape input, TaskBorrowProjection projection,
    BorrowOutputMerge move_host, BorrowOutputDrop drop,
    address context,
    cfn<TaskBorrowEdge,address> classify,
    cfn<void,address,address,TaskBorrowAction,inout<ProjectedBorrowTrees>> emit,
    cfn<void,address,address,address> emit_pending) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(input.sources.stride)
    requires nonzero(move_host.sources.compare) requires nonzero(move_host.sources.key)
    requires nonzero(move_host.inputs.compare) requires nonzero(move_host.inputs.key)
    requires nonzero(move_host.calls.compare) requires nonzero(move_host.calls.key)
    requires nonzero(move_host.reads.compare) requires nonzero(move_host.reads.key)
    requires nonzero(move_host.clauses.both) requires nonzero(move_host.clauses.either)
    requires nonzero(move_host.clauses.canonical) requires nonzero(move_host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
    requires nonzero(classify) requires nonzero(emit) requires nonzero(emit_pending)
{
    FactCursor rows = ordered_tree_cursor(input.sources.tree, input.sources.stride);
    while (true) {
        address origin = ordered_tree_step(input.sources.tree, input.sources.stride, address_of(rows), 0);
        if (origin == address()) { break; }
        project_task_borrow_edge(output, input.sources, origin, projection, move_host, drop, context, classify, emit);
    }
    if (unsafe_position<OrderedTree>(input.inputs.tree).count != 0u64
        || unsafe_position<OrderedTree>(input.calls.tree).count != 0u64
        || unsafe_position<OrderedTree>(input.reads.tree).count != 0u64) {
        emit_pending(context, input.sources.tree, output.sources.tree);
    }
}

void copy_borrow_fields(address dst, BorrowFieldSpan fields) on cpu {
    usize field = 0u64;
    while (field < fields.count) {
        let offset = field * size_of<usize>();
        let from = unsafe_address(address_bits(fields.data) + offset);
        let to = unsafe_address(address_bits(dst) + offset);
        unsafe_position<usize>(to) = unsafe_position<usize>(from);
        field += 1u64;
    }
}

void project_borrow_field_edge(
    BorrowOutputShape output, BorrowEdgeGroup sources, address edge, BorrowFieldSpan fields, BorrowFieldKind kind,
    BorrowOutputMerge move_host, BorrowOutputDrop drop,
    address context,
    cfn<u32,address,address> take_source,
    cfn<address,address,usize> reserve,
    cfn<u32,address,BorrowFieldAction,usize,address,address,inout<ProjectedBorrowTrees>> emit) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(move_host.sources.compare) requires nonzero(move_host.sources.key)
    requires nonzero(move_host.inputs.compare) requires nonzero(move_host.inputs.key)
    requires nonzero(move_host.calls.compare) requires nonzero(move_host.calls.key)
    requires nonzero(move_host.reads.compare) requires nonzero(move_host.reads.key)
    requires nonzero(move_host.clauses.both) requires nonzero(move_host.clauses.either)
    requires nonzero(move_host.clauses.canonical) requires nonzero(move_host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
    requires nonzero(take_source) requires nonzero(reserve) requires nonzero(emit)
{
    address when = unsafe_position<address>(borrow_edge_condition(sources, edge));
    let projected = take_source(context, edge);
    if (fields.count != 0u64) {
        copy_borrow_fields(reserve(context, fields.count), fields);
    }
    BorrowFieldAction action = BorrowFieldAction::Field;
    if (kind == BorrowFieldKind::Element) {
        action = projected != 0 ? BorrowFieldAction::ExpandElement : BorrowFieldAction::Element;
    }
    let empty_tree = OrderedTree(address(), 0u64, 0u64, 0u64);
    ProjectedBorrowTrees value = ProjectedBorrowTrees(empty_tree, empty_tree, empty_tree, empty_tree);
    let value_shape = BorrowOutputShape(
        BorrowEdgeGroup(address_of(value.inputs), output.inputs.stride, output.inputs.condition),
        BorrowEdgeGroup(address_of(value.calls), output.calls.stride, output.calls.condition),
        BorrowEdgeGroup(address_of(value.reads), output.reads.stride, output.reads.condition),
        BorrowEdgeGroup(address_of(value.sources), output.sources.stride, output.sources.condition));
    if (emit(context, action, fields.count, address_of(when), output.sources.tree, value) != 0) {
        address remaining = address();
        impl_move_borrow_write(remaining, ReadWritePaths(when, address()), output, value_shape, move_host, drop);
    }
    clause_release(when);
}

void impl_project_borrow_fields(
    BorrowOutputShape output, BorrowOutputShape parent, BorrowFieldSpan fields, BorrowFieldKind kind,
    BorrowOutputMerge move_host, BorrowOutputDrop drop,
    address context,
    cfn<u32,address,address> take_source,
    cfn<address,address,usize> reserve,
    cfn<u32,address,BorrowFieldAction,usize,address,address,inout<ProjectedBorrowTrees>> emit,
    cfn<void,address,address,address> emit_pending) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(parent.sources.stride)
    requires nonzero(move_host.sources.compare) requires nonzero(move_host.sources.key)
    requires nonzero(move_host.inputs.compare) requires nonzero(move_host.inputs.key)
    requires nonzero(move_host.calls.compare) requires nonzero(move_host.calls.key)
    requires nonzero(move_host.reads.compare) requires nonzero(move_host.reads.key)
    requires nonzero(move_host.clauses.both) requires nonzero(move_host.clauses.either)
    requires nonzero(move_host.clauses.canonical) requires nonzero(move_host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
    requires nonzero(take_source) requires nonzero(reserve)
    requires nonzero(emit) requires nonzero(emit_pending)
{
    OrderedTree previous = unsafe_position<OrderedTree>(parent.sources.tree);
    unsafe_position<OrderedTree>(parent.sources.tree) = OrderedTree(address(), 0u64, 0u64, 0u64);
    address old_tree = address_of(previous);
    FactCursor rows = ordered_tree_cursor(old_tree, parent.sources.stride);
    while (true) {
        address edge = ordered_tree_step(old_tree, parent.sources.stride, address_of(rows), 0);
        if (edge == address()) { break; }
        project_borrow_field_edge(output, parent.sources, edge, fields, kind, move_host, drop, context,
            take_source, reserve, emit);
    }
    fact_tree_clear(old_tree);
    if (unsafe_position<OrderedTree>(parent.inputs.tree).count != 0u64
        || unsafe_position<OrderedTree>(parent.calls.tree).count != 0u64
        || unsafe_position<OrderedTree>(parent.reads.tree).count != 0u64) {
        emit_pending(context, parent.sources.tree, output.sources.tree);
    }
}
