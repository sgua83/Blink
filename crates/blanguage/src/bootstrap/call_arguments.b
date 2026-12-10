module bootstrap.call_arguments;

extern "C" SourceNeed lower_source(inout SourcePhase phase, Parameter parameter,SignatureNode source,SourceFacts facts,address context,
    cfn<u32,address,SourceAction> apply) on cpu
    requires nonzero(apply) { return impl_lower_source(phase, parameter, source, facts, context, apply); }
extern "C" BuildNeed build_arguments(inout BuildCursor cursor, u64 count, u64 parameters, u32 lowered,
    address context, BuildHost host) on cpu
    requires nonzero(host.before) requires nonzero(host.append) requires nonzero(host.declares_output)
    requires nonzero(host.apply) requires nonzero(host.held_count) requires nonzero(host.held) { return impl_build_arguments(cursor, count, parameters, lowered, context, host); }
extern "C" u32 retain_arguments(inout u32 collected, u64 count, address context, RetainHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.access) requires nonzero(host.apply) requires nonzero(host.next) { return impl_retain_arguments(collected, count, context, host); }
extern "C" CheckNeed check_arguments(inout CheckCursor cursor, u64 count, address context, CheckHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.apply) { return impl_check_arguments(cursor, count, context, host); }
extern "C" Optional<Text> read_input_root(SignatureNode source) on cpu { return impl_read_input_root(source); }
extern "C" ReadInputStep read_input_step(Phase cursor,ReadInputFacts facts) on cpu { return impl_read_input_step(cursor, facts); }
extern "C" MutableInputStep mutable_input_step(Phase cursor,MutableInputFacts facts) on cpu { return impl_mutable_input_step(cursor, facts); }
extern "C" MutableValueStep mutable_value_step(Phase cursor,u32 kind) on cpu { return impl_mutable_value_step(cursor, kind); }
extern "C" OwnedInputStep owned_input_step(Phase cursor,OwnedInputFacts facts) on cpu { return impl_owned_input_step(cursor, facts); }
extern "C" CallReferencePlan plan_call_reference(ReferenceKind kind,ReferenceKind base,u32 atomic,CallAccess access) on cpu { return impl_plan_call_reference(kind, base, atomic, access); }
extern "C" CCallRequest invoke_c_call(inout CCallCursor cursor,CCallInput input,u32 declared,CCallHost host) on cpu
    requires nonzero(host.begin) requires nonzero(host.inspect) requires nonzero(host.hold)
    requires nonzero(host.materialize) requires nonzero(host.append_value) requires nonzero(host.append_reference)
    requires nonzero(host.code.reg) requires nonzero(host.code.emit) requires nonzero(host.take_call)
    requires nonzero(host.result_count) requires nonzero(host.result_scalar)
    requires nonzero(host.result_register) requires nonzero(host.returned)
    requires nonzero(host.take_output) requires nonzero(host.all_guards) requires nonzero(host.forget)
    requires nonzero(host.initialize) { return impl_invoke_c_call(cursor, input, declared, host); }
extern "C" NativeReferenceForm plan_native_reference(u32 layout,u32 components) on cpu { return impl_plan_native_reference(layout, components); }
extern "C" ContiguousForm plan_contiguous(u32 symbolic,u64 components) on cpu { return impl_plan_contiguous(symbolic, components); }
extern "C" u32 physical_contiguous(u32 first,u32 alignment,u64 count,address context,cfn<ReferenceOffset,address> next) on cpu
 requires nonzero(alignment) requires nonzero(next) { return impl_physical_contiguous(first, alignment, count, context, next); }
extern "C" FunctionValueStep function_value_step(Phase cursor,FunctionValueFacts facts) on cpu { return impl_function_value_step(cursor, facts); }
extern "C" TakeAddressStep take_address_step(Phase cursor,TakeAddressFacts facts) on cpu { return impl_take_address_step(cursor, facts); }
extern "C" u32 walk_address_sources(BorrowEdgeGroup sources, u32 unavailable, AddressSourceWalk walk,
    address path, address context,
    cfn<AddressSourceKind,address> classify, cfn<u32,address> possible,
    cfn<u32,address,address,address> visit) on cpu
    requires nonzero(sources.stride) requires nonzero(classify)
    requires nonzero(possible) requires nonzero(visit) {
    return impl_walk_address_sources(sources, unavailable, walk, path, context, classify, possible, visit);
}
extern "C" void normalize_address_origin(address sources, u32 pending, address base, address context,
    cfn<OriginSourceKind,address,address> classify,
    cfn<void,address,OriginSourceAction,address,address> emit) on cpu
    requires nonzero(classify) requires nonzero(emit) {
    impl_normalize_address_origin(sources, pending, base, context, classify, emit);
}
extern "C" OriginProjectionResult project_address_origin(OriginProjectionInput input) on cpu { return impl_project_address_origin(input); }
extern "C" AddressPositionResult address_position_at(u32 word, PartSlice parts, address initialized,
    u32 stored, u32 pending, AddressPositionRoot root, address sources,
    cfn<u32,address> possible, address context, cfn<u32,address,address,usize,u32> resolve) on cpu
    requires nonzero(possible) requires nonzero(resolve) {
    return impl_address_position_at(word, parts, initialized, stored, pending, root, sources, possible, context, resolve);
}
extern "C" ContentWriteCoverage classify_content_write(ContentStorageKind storage, u32 has_position,
    ContentWriteHost host) on cpu requires nonzero(host.same_index) requires nonzero(host.same_word)
    requires nonzero(host.same_position) requires nonzero(host.may_write) { return impl_classify_content_write(storage, has_position, host); }
extern "C" u32 borrowed_address_positions(usize fields, BorrowEdgeGroup sources,
    cfn<AddressSourceKind,address> classify, cfn<u32,address> possible,
    address context, cfn<u32,address,address,usize,u32> field) on cpu
    requires nonzero(sources.stride) requires nonzero(classify)
    requires nonzero(possible) requires nonzero(field) {
    return impl_borrowed_address_positions(fields, sources, classify, possible, context, field);
}
extern "C" u32 address_layout_valid(BorrowEdgeGroup sources, address base,
    cfn<AddressLayoutKind,address,address> classify,
    cfn<u32,address> validate) on cpu
    requires nonzero(sources.stride) requires nonzero(classify) requires nonzero(validate) {
    return impl_address_layout_valid(sources, base, classify, validate);
}
extern "C" AddressOriginResult query_address_origin(AddressOriginRoot root, AddressOriginQuery query,
    address sources, address path,
    cfn<AddressOriginSource,address> classify, cfn<u32,address,address> check) on cpu
    requires nonzero(classify) requires nonzero(check) {
    return impl_query_address_origin(root, query, sources, path, classify, check);
}
extern "C" void collect_address_elements(BorrowEdgeGroup sources, address context,
    cfn<AddressElementOrigin,address> inspect, cfn<u32,address> possible,
    cfn<void,address,AddressElementKind,address,address,address,u32,u32> emit) on cpu
    requires nonzero(sources.stride) requires nonzero(inspect)
    requires nonzero(possible) requires nonzero(emit) {
    impl_collect_address_elements(sources, context, inspect, possible, emit);
}
extern "C" OriginBindPlan bind_address_origin(AddressOriginRoot root, AddressOriginBindingMode mode) on cpu { return impl_bind_address_origin(root, mode); }
extern "C" address bind_address_identity_values(address original, address output,
    AddressOriginBindingMode mode, address context,
    cfn<address,address,address> bound_address,
    cfn<AddressIdentitySources,address,address> sources) on cpu
    requires nonzero(bound_address) requires nonzero(sources) {
    return impl_bind_address_identity_values(original, output, mode, context, bound_address, sources);
}
extern "C" void join_address_identities(usize width, u32 conditional, address context,
    cfn<u32,address,usize> classify,
    cfn<void,address,usize,AddressJoinAction> emit) on cpu
    requires nonzero(classify) requires nonzero(emit) {
    impl_join_address_identities(width, conditional, context, classify, emit);
}
extern "C" void join_borrow_components(address left, usize width, address right, usize right_count,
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
    requires nonzero(equal) { impl_join_borrow_components(left, width, right, right_count, condition, layout, host, equal); }
extern "C" void project_loop_borrow(BorrowOutputShape output, usize scope, BorrowOutputMerge host,
    address context, cfn<address,address,usize> source) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(source) { impl_project_loop_borrow(output, scope, host, context, source); }
extern "C" void map_call_borrows(BorrowOutputShape output, BorrowOutputShape input,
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
    requires nonzero(project) requires nonzero(map_source) { impl_map_call_borrows(output, input, copy, move_host, drop, bindings, project, map_context, map_source); }
extern "C" void project_task_borrows(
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
    requires nonzero(classify) requires nonzero(emit) requires nonzero(emit_pending) {
    impl_project_task_borrows(output, input, projection, move_host, drop, context, classify, emit, emit_pending);
}
extern "C" void project_borrow_fields(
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
    requires nonzero(emit) requires nonzero(emit_pending) {
    impl_project_borrow_fields(output, parent, fields, kind, move_host, drop, context, take_source, reserve, emit, emit_pending);
}
extern "C" void bind_call_borrow_source(CallSourceShape source, CallSourceHost host) on cpu
    requires nonzero(host.lookup) requires nonzero(host.borrow) requires nonzero(host.identity)
    requires nonzero(host.index) requires nonzero(host.task) requires nonzero(host.finish) { impl_bind_call_borrow_source(source, host); }
extern "C" void bind_output_borrow_source(CallSourceShape source,address bindings,OutputSourceHost host) on cpu
    requires nonzero(host.identity) requires nonzero(host.rename) requires nonzero(host.child) requires nonzero(host.task) { impl_bind_output_borrow_source(source, bindings, host); }
extern "C" i32 compare_loop_borrow_key(address left,address right) on cpu { return impl_compare_loop_borrow_key(left, right); }
extern "C" void copy_loop_borrow_key(address source,address output) on cpu { impl_copy_loop_borrow_key(source, output); }
extern "C" void union_selected_borrow_sources(BorrowEdgeGroup source,BorrowEdgeMerge host,
    address context,cfn<u32,address,address> accept,cfn<address,address> destination) on cpu
    requires nonzero(source.stride)
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(accept) requires nonzero(destination) { impl_union_selected_borrow_sources(source, host, context, accept, destination); }
extern "C" void merge_borrow_output(inout address remaining, ReadWritePaths paths,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized) { impl_merge_borrow_output(remaining, paths, output, input, host); }
extern "C" void merge_evaluated_borrow_edges(BorrowEdgeGroup output,usize count,address expansions,usize expanded_count,
    address context,BorrowEdgeMerge host,cfn<EvaluatedBorrowEdge,address,usize,u32> evaluate,cfn<void,address,address> move_key,
    cfn<void,address> release_key) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(evaluate) requires nonzero(move_key) requires nonzero(release_key) { impl_merge_evaluated_borrow_edges(output, count, expansions, expanded_count, context, host, evaluate, move_key, release_key); }
extern "C" void restrict_borrow_output(BorrowOutputShape output,address path,cfn<address,address,address> both) on cpu
    requires nonzero(both) { impl_restrict_borrow_output(output, path, both); }
extern "C" void move_borrow_write(inout address remaining, ReadWritePaths paths,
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
    requires nonzero(drop.calls) requires nonzero(drop.reads) { impl_move_borrow_write(remaining, paths, output, input, host, drop); }
extern "C" void project_borrow_sources(BorrowOutputShape output,BorrowEdgeGroup source,address context,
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
    requires nonzero(drop.calls) requires nonzero(drop.reads) requires nonzero(map) { impl_project_borrow_sources(output, source, context, host, drop, map); }
extern "C" void replay_borrow_sources(BorrowEdgeGroup output,BorrowEdgeGroup source,address context,
    BorrowEdgeMerge host,cfn<void,address> drop,cfn<void,address,address,address,inout<OrderedTree>> read) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop) requires nonzero(read) { impl_replay_borrow_sources(output, source, context, host, drop, read); }
extern "C" void move_replayed_source_write(inout address remaining,ReadWritePaths paths,
    BorrowEdgeGroup output,address incoming,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop) { impl_move_replayed_source_write(remaining, paths, output, incoming, host, drop); }
extern "C" void finish_replayed_source_history(inout address earlier,
    BorrowEdgeGroup initial,address writes,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(initial.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop) { impl_finish_replayed_source_history(earlier, initial, writes, host, drop); }
extern "C" void finish_borrow_history(inout address earlier,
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
    requires nonzero(drop.calls) requires nonzero(drop.reads) { impl_finish_borrow_history(earlier, output, input, host, drop); }
extern "C" u32 query_borrow_reachability(BorrowOutputShape shape,BorrowInquiry inquiry,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf) { return impl_query_borrow_reachability(shape, inquiry, host); }
extern "C" u32 query_borrow_source(address source,BorrowInquiry inquiry,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf) { return impl_query_borrow_source(source, inquiry, host); }
extern "C" BorrowVisibility classify_borrow_source(address source,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf) { return impl_classify_borrow_source(source, host); }
extern "C" void bind_borrow_output(BorrowOutputShape output, BorrowOutputShape input, u32 rename_sources,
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
    requires nonzero(project) requires nonzero(rename_source) { impl_bind_borrow_output(output, input, rename_sources, host, context, project, rename_source); }
extern "C" AddressViolation validate_address_requirements(
    BorrowEdgeGroup sources, AddressRequirements required, address layout, address call_path,
    cfn<address,address> position_origin,
    cfn<u32,address,address> valid_layout,
    cfn<u32,address,address> blink_storage,
    cfn<u32,address> writable,
    cfn<u32,address> initialized,
    cfn<u32,address> possible) on cpu
    requires nonzero(sources.stride)
    requires nonzero(position_origin) requires nonzero(valid_layout)
    requires nonzero(blink_storage) requires nonzero(writable)
    requires nonzero(initialized) requires nonzero(possible) {
    return impl_validate_address_requirements(sources, required, layout, call_path, position_origin, valid_layout, blink_storage, writable, initialized, possible);
}
extern "C" u32 seed_memory_regions(PartSlice parts, usize limit, RegionSeedKind kind, u32 materialize, address out_bytes) on cpu { return impl_seed_memory_regions(parts, limit, kind, materialize, out_bytes); }
extern "C" u32 project_memory_regions(RegionProjectInput input, address output,
    cfn<void,address,usize,RegionBytes> emit) on cpu requires nonzero(emit) { return impl_project_memory_regions(input, output, emit); }
extern "C" u8 region_written_bytes(RegionWriteFacts facts, u32 width) on cpu { return impl_region_written_bytes(facts, width); }
extern "C" u8 project_address_write_bytes(address position, u32 width, usize position_stride, address context,
    cfn<WritePositionView,address,address> inspect,
    cfn<RegionWriteFacts,address,address,usize> region) on cpu
    requires nonzero(inspect) requires nonzero(region) { return impl_project_address_write_bytes(position, width, position_stride, context, inspect, region); }
extern "C" u32 collect_memory_effect_sources(CallAccess request, address context,
    cfn<EffectSourceView,address> next,
    cfn<u32,address,u32,u32,CallAccess,u32> step) on cpu
    requires nonzero(next) requires nonzero(step) { return impl_collect_memory_effect_sources(request, context, next, step); }
extern "C" OptionalMemoryAccess merge_external_memory_access(OptionalMemoryAccess left, OptionalMemoryAccess right) on cpu { return impl_merge_external_memory_access(left, right); }
extern "C" OptionalMemoryAccess collect_ir_memory_sources(address known, OptionalMemoryAccess external, CallAccess request,
    address context, cfn<IrMemorySourceView,address> next, cfn<u32,address> external_check,
    cfn<u32,address> active, cfn<void,address,MemoryAliasCollector> borrow) on cpu
    requires nonzero(next) requires nonzero(external_check) requires nonzero(active) requires nonzero(borrow) { return impl_collect_ir_memory_sources(known, external, request, context, next, external_check, active, borrow); }
extern "C" OptionalMemoryAccess collect_closed_ir_memory(address known, address origins, usize count,
    OptionalMemoryAccess external, OptionalMemoryAccess incoming,
    cfn<void,address,MemoryAliasCollector> borrow) on cpu requires nonzero(borrow) { return impl_collect_closed_ir_memory(known, origins, count, external, incoming, borrow); }
extern "C" void collect_memory_borrow_aliases(MemoryAliasCollector collector, address context,
    cfn<BorrowAliasSource,address> next, cfn<u32,address> possible,
    cfn<void,address,MemoryAliasCollector> borrow) on cpu
    requires nonzero(collector.needed) requires nonzero(next) requires nonzero(possible) requires nonzero(borrow) { impl_collect_memory_borrow_aliases(collector, context, next, possible, borrow); }
extern "C" void project_memory_aliases(MemoryAliasOrigin origin, cfn<void,address,MemoryAliasCollector> borrow,
    address context, cfn<u32,address,MemoryIrRow> needed, address output_records) on cpu
    requires nonzero(borrow) requires nonzero(needed) { impl_project_memory_aliases(origin, borrow, context, needed, output_records); }
extern "C" usize materialize_ir_memory(MemoryIrRows rows, MemoryIrOutput format, address out_rows) on cpu { return impl_materialize_ir_memory(rows, format, out_rows); }
extern "C" void publish_ir_memory(codec.ir_dataflow::Span code, address context,
    codec.ir_dataflow::Host ir,
    cfn<codec.ir_dataflow::Span,address,address> call,
    cfn<void,address,address,MemoryIrOwner,usize> pointer,
    cfn<codec.ir_dataflow::Span,address,u32> child) on cpu
    requires nonzero(ir.inspect) requires nonzero(call) requires nonzero(pointer) requires nonzero(child) {
    impl_publish_ir_memory(code, context, ir, call, pointer, child);
}
extern "C" u32 same_position_resource(address left, address right, usize sources_stride, usize inputs_stride,
    cfn<ResourceIdentityView,address> ensures memory(read) inspect,
    cfn<u32,ResourceIdentityKind,address,address> ensures memory(read) equal) on cpu
    requires nonzero(sources_stride) requires nonzero(inputs_stride)
    requires nonzero(inspect) requires nonzero(equal) {
    return impl_same_position_resource(left, right, sources_stride, inputs_stride, inspect, equal);
}
extern "C" u32 memory_access_conflicts(BorrowEdgeGroup accessed, address path, CallAccess access, RegionLayout region_layout,
    address context, cfn<u32,address> possible,
    cfn<ConflictStep,address,address,address> select, cfn<u32,address,usize> descendant,
    cfn<RegionSlice,address> regions, cfn<u8,address,usize> region_bytes) on cpu
    requires nonzero(accessed.stride) requires nonzero(possible) requires nonzero(select)
    requires nonzero(descendant) requires nonzero(regions) requires nonzero(region_bytes) {
    return impl_memory_access_conflicts(accessed, path, access, region_layout, context, possible, select, descendant, regions, region_bytes);
}
extern "C" void push_memory_effect_record(address records, usize width, address record) on cpu
    requires nonzero(width) { impl_push_memory_effect_record(records, width, record); }
extern "C" void append_memory_effect_records(address records, address source, usize width) on cpu
    requires nonzero(width) { impl_append_memory_effect_records(records, source, width); }
extern "C" void drop_memory_effect_records(address records, cfn<void,address,usize> release) on cpu
    requires nonzero(release) { impl_drop_memory_effect_records(records, release); }
extern "C" u8 memory_effect_bytes(MemoryEffectCoverage effect, address context,
    cfn<u8,address,usize,u32> project) on cpu requires nonzero(project) { return impl_memory_effect_bytes(effect, context, project); }
extern "C" u32 written_memory_value(WrittenValueFacts facts, address context,
    cfn<WrittenValueSource,address,usize> project,
    cfn<u32,address,usize,u8,u32> region_check,
    cfn<void,address,WrittenValueBits> merge) on cpu
    requires nonzero(project) requires nonzero(region_check) requires nonzero(merge) { return impl_written_memory_value(facts, context, project, region_check, merge); }
extern "C" AddressTailResult address_tail(PartSlice parts, u32 size, u32 first, address out_indices, address out_offsets) on cpu { return impl_address_tail(parts, size, first, out_indices, out_offsets); }
extern "C" ExternalPositionStep external_position_step(Phase cursor,ExternalPositionFacts facts) on cpu { return impl_external_position_step(cursor, facts); }
extern "C" u32 data_external_sources(u32 pending, BorrowEdgeGroup sources,
    cfn<u32,address> is_external) on cpu
    requires nonzero(sources.stride) requires nonzero(is_external) {
    return impl_data_external_sources(pending, sources, is_external);
}
extern "C" void lower_call_dataset_writes(address context, usize arguments, DatasetWriteHost host) on cpu
    requires nonzero(host.select) requires nonzero(host.next) requires nonzero(host.field)
    requires nonzero(host.offset) requires nonzero(host.emit) { impl_lower_call_dataset_writes(context, arguments, host); }
