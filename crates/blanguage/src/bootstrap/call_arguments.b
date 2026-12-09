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
extern "C" u32 walk_address_sources(u32 unavailable, AddressSourceWalk walk, AddressSourceHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.projection) { return impl_walk_address_sources(unavailable, walk, host); }
extern "C" void normalize_address_origin(u32 derived, u32 pending, OriginNormalizationHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.emit) { impl_normalize_address_origin(derived, pending, host); }
extern "C" OriginProjectionResult project_address_origin(usize selected, usize parent,
    u32 selected_writable, u32 parent_writable, OriginProjectionHost host) on cpu
    requires nonzero(host.selected) requires nonzero(host.parent_offset)
    requires nonzero(host.parent) requires nonzero(host.emit) { return impl_project_address_origin(selected, parent, selected_writable, parent_writable, host); }
extern "C" u32 address_position_at(u32 word, usize parts, u32 stored, AddressPositionRoot root,
    AddressPositionHost host) on cpu requires nonzero(host.offset) requires nonzero(host.initialized)
    requires nonzero(host.emit) requires nonzero(host.next) requires nonzero(host.resolve)
    requires nonzero(host.same) requires nonzero(host.accept) requires nonzero(host.pending) { return impl_address_position_at(word, parts, stored, root, host); }
extern "C" ContentWriteCoverage classify_content_write(ContentStorageKind storage, u32 has_position,
    ContentWriteHost host) on cpu requires nonzero(host.same_index) requires nonzero(host.same_word)
    requires nonzero(host.same_position) requires nonzero(host.may_write) { return impl_classify_content_write(storage, has_position, host); }
extern "C" void borrowed_address_positions(usize fields, BorrowedPositionHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.remember) requires nonzero(host.compare)
    requires nonzero(host.forget) requires nonzero(host.publish) { impl_borrowed_address_positions(fields, host); }
extern "C" u32 address_layout_valid(AddressLayoutHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.validate) { return impl_address_layout_valid(host); }
extern "C" u32 query_address_origin(AddressOriginRoot root, AddressOriginQuery query, AddressOriginHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.follow)
    requires nonzero(host.symbolic_relation) requires nonzero(host.possible) { return impl_query_address_origin(root, query, host); }
extern "C" void bind_address_origin(AddressOriginRoot root, AddressOriginBindingMode mode, AddressOriginBindingHost host) on cpu
    requires nonzero(host.parameter) requires nonzero(host.unresolved_parameter)
    requires nonzero(host.bind_borrow) requires nonzero(host.external)
    requires nonzero(host.clear_positions) requires nonzero(host.index) requires nonzero(host.unresolved_index) { impl_bind_address_origin(root, mode, host); }
extern "C" address bind_address_identity_values(address original,address output,
    AddressOriginBindingMode mode, AddressIdentityHost host) on cpu
    requires nonzero(host.bound_address) requires nonzero(host.sources) { return impl_bind_address_identity_values(original, output, mode, host); }
extern "C" void bind_external_address_storage(AddressStorageHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.local) requires nonzero(host.emit) { impl_bind_external_address_storage(host); }
extern "C" void join_address_identities(usize width, usize left, usize right, u32 conditional, AddressJoinHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.inspect) requires nonzero(host.emit) { impl_join_address_identities(width, left, right, conditional, host); }
extern "C" void join_borrow_components(usize width, u32 conditional, BorrowJoinHost host) on cpu
    requires nonzero(host.equal) requires nonzero(host.branch_paths) requires nonzero(host.restrict_left)
    requires nonzero(host.merge_right) requires nonzero(host.union_right) { impl_join_borrow_components(width, conditional, host); }
extern "C" void map_call_borrows(BorrowCallCounts counts, BorrowCallHost host) on cpu
    requires nonzero(host.collect) requires nonzero(host.project)
    requires nonzero(host.restore) requires nonzero(host.map_source) { impl_map_call_borrows(counts, host); }
extern "C" void project_task_borrows(usize count, TaskBorrowProjection projection, u32 pending, TaskBorrowHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.emit) requires nonzero(host.emit_pending) { impl_project_task_borrows(count, projection, pending, host); }
extern "C" void project_borrow_fields(BorrowFieldSpan fields, usize count, BorrowFieldKind kind, u32 pending, BorrowFieldHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.reserve) requires nonzero(host.emit) requires nonzero(host.emit_pending) { impl_project_borrow_fields(fields, count, kind, pending, host); }
extern "C" void bind_call_borrow_source(CallSourceShape source, CallSourceHost host) on cpu
    requires nonzero(host.lookup) requires nonzero(host.borrow) requires nonzero(host.identity)
    requires nonzero(host.index) requires nonzero(host.task) requires nonzero(host.finish) { impl_bind_call_borrow_source(source, host); }
extern "C" void bind_output_borrow_source(CallSourceShape source,address bindings,OutputSourceHost host) on cpu
    requires nonzero(host.identity) requires nonzero(host.rename) requires nonzero(host.child) requires nonzero(host.task) { impl_bind_output_borrow_source(source, bindings, host); }
extern "C" i32 compare_loop_borrow_key(address left,address right) on cpu { return impl_compare_loop_borrow_key(left, right); }
extern "C" void copy_loop_borrow_key(address source,address output) on cpu { impl_copy_loop_borrow_key(source, output); }
extern "C" void union_selected_borrow_sources(BorrowEdgeGroup source,BorrowEdgeMerge host,
    BorrowSourceSelection selection) on cpu
    requires nonzero(source.stride)
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(selection.accept) requires nonzero(selection.destination) { impl_union_selected_borrow_sources(source, host, selection); }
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
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf) { return impl_query_borrow_reachability(shape, inquiry, host); }
extern "C" u32 query_borrow_source(address source,BorrowInquiry inquiry,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf) { return impl_query_borrow_source(source, inquiry, host); }
extern "C" BorrowVisibility classify_borrow_source(address source,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf) { return impl_classify_borrow_source(source, host); }
extern "C" void bind_borrow_output(BorrowOutputShape shape,u32 rename_sources,BorrowOutputHost host) on cpu
    requires nonzero(host.collect) requires nonzero(host.project)
    requires nonzero(host.restore) requires nonzero(host.rename_source) { impl_bind_borrow_output(shape, rename_sources, host); }
extern "C" AddressViolation validate_address_requirements(AddressRequirements required, AddressRequirementHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.valid_layout) requires nonzero(host.blink_storage)
    requires nonzero(host.writable) requires nonzero(host.initialized) requires nonzero(host.possible)
    requires nonzero(host.applies) { return impl_validate_address_requirements(required, host); }
extern "C" u32 seed_memory_regions(RegionSeed seed, RegionSeedHost host) on cpu
    requires nonzero(host.part) requires nonzero(host.reserve) requires nonzero(host.emit) { return impl_seed_memory_regions(seed, host); }
extern "C" u32 project_memory_regions(address origin, usize parts, u32 parent_size, RegionSpan parent,
    RegionHost host) on cpu
    requires nonzero(host.part) requires nonzero(host.region) requires nonzero(host.emit) requires nonzero(host.finish) { return impl_project_memory_regions(origin, parts, parent_size, parent, host); }
extern "C" u8 region_written_bytes(RegionWriteFacts facts, u32 width) on cpu { return impl_region_written_bytes(facts, width); }
extern "C" u8 project_address_write_bytes(address position, u32 width, WriteProjectionHost host) on cpu
    requires nonzero(host.distinct_element) requires nonzero(host.position) requires nonzero(host.child)
    requires nonzero(host.regions) requires nonzero(host.region) { return impl_project_address_write_bytes(position, width, host); }
extern "C" u32 collect_memory_effect_sources(CallAccess request, EffectSourceHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible) requires nonzero(host.external)
    requires nonzero(host.record) { return impl_collect_memory_effect_sources(request, host); }
extern "C" OptionalMemoryAccess merge_external_memory_access(OptionalMemoryAccess left, OptionalMemoryAccess right) on cpu { return impl_merge_external_memory_access(left, right); }
extern "C" OptionalMemoryAccess collect_ir_memory_sources(address known, OptionalMemoryAccess external, CallAccess request,
    IrMemorySourceHost host) on cpu requires nonzero(host.next) requires nonzero(host.external) requires nonzero(host.origin) { return impl_collect_ir_memory_sources(known, external, request, host); }
extern "C" OptionalMemoryAccess collect_closed_ir_memory(address known, usize count, OptionalMemoryAccess external,
    OptionalMemoryAccess incoming, address context, cfn<void,address,address,usize> origin) on cpu requires nonzero(origin) { return impl_collect_closed_ir_memory(known, count, external, incoming, context, origin); }
extern "C" void append_ir_memory_aliases(address known, address aliases, usize count, CallAccess access,
    cfn<MemoryIrRow,address,usize,CallAccess> row) on cpu requires nonzero(row) { impl_append_ir_memory_aliases(known, aliases, count, access, row); }
extern "C" void collect_memory_origin_aliases(MemoryAliasOrigin origin, MemoryAliasCollector collector, MemoryAliasOriginHost host) on cpu
    requires nonzero(collector.needed) requires nonzero(host.possible) requires nonzero(host.borrow) { impl_collect_memory_origin_aliases(origin, collector, host); }
extern "C" void collect_memory_borrow_aliases(MemoryAliasCollector collector, MemoryAliasBorrowHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.position) { impl_collect_memory_borrow_aliases(collector, host); }
extern "C" void project_memory_aliases(MemoryAliasOrigin origin, MemoryAliasOriginHost host, address context,
    cfn<u32,address,MemoryIrRow> needed, address output, cfn<void,address,MemoryIrRow> emit) on cpu
    requires nonzero(host.possible) requires nonzero(host.borrow) requires nonzero(needed) requires nonzero(emit) { impl_project_memory_aliases(origin, host, context, needed, output, emit); }
extern "C" u32 contains_ir_memory_record(address known, usize count, MemoryIrRow sought) on cpu { return impl_contains_ir_memory_record(known, count, sought); }
extern "C" void materialize_ir_memory(MemoryIrRows rows, MemoryIrOutput format, address output, MemoryIrRowsHost host) on cpu
    requires nonzero(host.local) requires nonzero(host.emit) { impl_materialize_ir_memory(rows, format, output, host); }
extern "C" void publish_ir_memory(codec.ir_dataflow::Span code, address context, MemoryIrHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.call) requires nonzero(host.pointer) requires nonzero(host.child) { impl_publish_ir_memory(code, context, host); }
extern "C" u32 same_position_resource(address left, address right, ResourceIdentityHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.equal) { return impl_same_position_resource(left, right, host); }
extern "C" u32 memory_access_conflicts(CallAccess access, AccessConflictHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible) requires nonzero(host.held_count)
    requires nonzero(host.held) requires nonzero(host.descendant) requires nonzero(host.region_count)
    requires nonzero(host.region) { return impl_memory_access_conflicts(access, host); }
extern "C" void push_memory_effect_record(address records, usize width, address record) on cpu
    requires nonzero(width) { impl_push_memory_effect_record(records, width, record); }
extern "C" void append_memory_effect_records(address records, address source, usize width) on cpu
    requires nonzero(width) { impl_append_memory_effect_records(records, source, width); }
extern "C" void drop_memory_effect_records(address records, cfn<void,address,usize> release) on cpu
    requires nonzero(release) { impl_drop_memory_effect_records(records, release); }
extern "C" u8 memory_effect_bytes(MemoryEffectCoverage effect, MemoryEffectCoverageHost host) on cpu
    requires nonzero(host.access) requires nonzero(host.same_element) requires nonzero(host.project) { return impl_memory_effect_bytes(effect, host); }
extern "C" u32 written_memory_value(WrittenValueFacts facts, WrittenValueHost host) on cpu
    requires nonzero(host.access) requires nonzero(host.project) requires nonzero(host.regions)
    requires nonzero(host.region) requires nonzero(host.retain) requires nonzero(host.merge) { return impl_written_memory_value(facts, host); }
extern "C" u32 address_tail(address context,u64 count,u32 size,u32 first,AddressTailHost host) on cpu
 requires nonzero(host.offset) requires nonzero(host.append) { return impl_address_tail(context, count, size, first, host); }
extern "C" ExternalPositionStep external_position_step(Phase cursor,ExternalPositionFacts facts) on cpu { return impl_external_position_step(cursor, facts); }
extern "C" u32 data_external_sources(u32 pending,address context,cfn<u32,address> next) on cpu requires nonzero(next) { return impl_data_external_sources(pending, context, next); }
extern "C" void lower_call_dataset_writes(address context, usize arguments, DatasetWriteHost host) on cpu
    requires nonzero(host.select) requires nonzero(host.next) requires nonzero(host.field)
    requires nonzero(host.offset) requires nonzero(host.emit) { impl_lower_call_dataset_writes(context, arguments, host); }
