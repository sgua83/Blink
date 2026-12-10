module bootstrap.call_arguments_borrow_ops;
import bootstrap.call_arguments_types;
import bootstrap.call_arguments_borrows;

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
    requires nonzero(equal);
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
    requires nonzero(source);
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
    requires nonzero(project) requires nonzero(rename_source);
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
    requires nonzero(project) requires nonzero(map_source);
