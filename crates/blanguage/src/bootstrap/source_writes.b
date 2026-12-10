module bootstrap.source_writes;

extern "C" SnapshotSource snapshot_source(SignatureNode source,EffectBindingTable locals,BindingView bindings,
    NameBytes ordinal,ExpressionBindings uses) on cpu requires nonzero(uses.mutable_name) { return impl_snapshot_source(source, locals, bindings, ordinal, uses); }
extern "C" SnapshotRoot snapshot_root(bootstrap.ownership_projection::Source source,EffectBindingTable locals) on cpu { return impl_snapshot_root(source, locals); }
extern "C" EvaluatedCondition write_boolean(address left,address right,u32 any) on cpu { return impl_write_boolean(left, right, any); }
extern "C" ExpressionStep expression_step(SignatureNode source,inout ExpressionCursor cursor,
    Access access,ExpressionBindings bindings,u32 loop_scope,EvaluatedCondition previous,u32 fact)
    on cpu requires nonzero(bindings.mutable_name) { return impl_expression_step(source, cursor, access, bindings, loop_scope, previous, fact); }
extern "C" void release_write_condition(read EvaluatedCondition value) on cpu { impl_release_write_condition(value); }
extern "C" void restrict_write_position(inout EvaluatedCondition previous,EvaluatedCondition condition) on cpu { impl_restrict_write_position(previous, condition); }
extern "C" void restrict_write_path(WritePath path,inout EvaluatedCondition previous,address predicate) on cpu { impl_restrict_write_path(path, previous, predicate); }
extern "C" address append_deferred_write(inout DeferredWrites writes,usize width) on cpu requires nonzero(width) { return impl_append_deferred_write(writes, width); }
extern "C" address take_deferred_write(inout DeferredWrites writes,usize width) on cpu { return impl_take_deferred_write(writes, width); }
extern "C" void drop_deferred_writes(inout DeferredWrites writes,usize width,cfn<void,address> release) on cpu
    requires nonzero(release) { impl_drop_deferred_writes(writes, width, release); }
extern "C" void parallel_effect_binding(inout LoopStorage rows,SignatureNode domain,bootstrap.ast_storage::Text name) on cpu { impl_parallel_effect_binding(rows, domain, name); }
extern "C" LoopStorage copy_effect_bindings(EffectBindingTable table) on cpu { return impl_copy_effect_bindings(table); }
extern "C" StatementStep statement_step(StorageView storage,Slice body,inout StatementCursor cursor,
    u32 current,EvaluatedCondition previous,u32 present,inout LoopStorage locals,usize outer) on cpu { return impl_statement_step(storage, body, cursor, current, previous, present, locals, outer); }
extern "C" u32 can_close_factory_effect(SignatureNode declaration) on cpu { return impl_can_close_factory_effect(declaration); }
extern "C" CallCursor start_call(SignatureNode source) on cpu { return impl_start_call(source); }
extern "C" CallStep call_step(SignatureNode source,inout CallCursor cursor,u32 previous,
    IndirectSignature signature, EffectCallHost host) on cpu
    requires nonzero(host.names.declared_type) requires nonzero(host.names.function)
    requires nonzero(host.parameter) requires nonzero(host.uses.mutable_name) requires nonzero(host.empty_extent) { return impl_call_step(source, cursor, previous, signature, host); }
extern "C" NumericPreparationNeed prepare_numeric_write(inout NumericPreparation cursor,inout NumericWriteSet writes,
    read NumericPreparationResult result,EffectBindingTable locals,address ambient,usize ambient_count) on cpu {
    return impl_prepare_numeric_write(cursor, writes, result, locals, ambient, ambient_count);
}
extern "C" NumericTransfer numeric_shift(u32 amount, u32 subtract) on cpu { return impl_numeric_shift(amount, subtract); }
extern "C" bool numeric_identity(NumericTransfer effect) on cpu { return impl_numeric_identity(effect); }
extern "C" bool numeric_zero_delta(NumericTransfer effect) on cpu { return impl_numeric_zero_delta(effect); }
extern "C" NumericCombination numeric_then(NumericTransfer left, NumericTransfer right) on cpu { return impl_numeric_then(left, right); }
extern "C" NumericCombination numeric_join(NumericTransfer left, NumericTransfer right) on cpu { return impl_numeric_join(left, right); }
extern "C" NumericTransfer numeric_nested_order(NumericTransfer effect, NumericRange guard, NumericRange assigned) on cpu { return impl_numeric_nested_order(effect, guard, assigned); }
extern "C" NumericIterations numeric_loop_limit(NumericIterations limit, NumericTransfer effect,
    NumericRange input, NumericRange guard, NumericLimitUse consumer) on cpu { return impl_numeric_loop_limit(limit, effect, input, guard, consumer); }
extern "C" NumericBounds numeric_loop_bounds(NumericTransfer effect, NumericRange input,
    NumericRange guard, NumericIterations limit) on cpu { return impl_numeric_loop_bounds(effect, input, guard, limit); }
extern "C" NumericWriteSelection numeric_write_selection(read NumericWriteSet writes,
    bootstrap.c_function::Text name, address guard) on cpu { return impl_numeric_write_selection(writes, name, guard); }
extern "C" EvaluatedCondition numeric_write_condition(NumericWriteSelection selection, address guard,
    NumericTransfer observed) on cpu { return impl_numeric_write_condition(selection, guard, observed); }
extern "C" u32 has_loop_slot(address slots, usize slot) on cpu { return impl_has_loop_slot(slots, slot); }
extern "C" void insert_loop_slot(inout OrderedTree slots, usize slot) on cpu { impl_insert_loop_slot(slots, slot); }
extern "C" void drop_loop_storage(inout LoopStorage storage) on cpu { impl_drop_loop_storage(storage); }
extern "C" void forget_application_writes(ApplicationWriteSpan sources, ApplicationWriteSpan changed,
    ApplicationWriteHost host) on cpu requires nonzero(host.next) requires nonzero(host.forget) { impl_forget_application_writes(sources, changed, host); }
extern "C" void project_loop_storage(inout LoopStorage output, address locations, usize count,
    cfn<LoopStorageSite,address,usize> ensures memory(read) site,
    cfn<u32,address,usize> ensures memory(read) stride,
    address parts, usize part_count, u32 constant_index, u32 index) on cpu
    requires nonzero(site) requires nonzero(stride) { impl_project_loop_storage(output, locations, count, site, stride, parts, part_count, constant_index, index); }
extern "C" void loop_field_rows(address indices, usize count, address context,
    cfn<void,address,usize,usize> append) on cpu requires nonzero(append) { impl_loop_field_rows(indices, count, context, append); }
extern "C" void loop_array_rows(u32 length, usize width, u32 exact, u32 index, address context,
    cfn<void,address,usize,usize> append) on cpu requires nonzero(append) { impl_loop_array_rows(length, width, exact, index, context, append); }
extern "C" void loop_layout_rows(address source, address target, usize count, u32 offset, address context,
    cfn<void,address,usize,usize> append) on cpu requires nonzero(append) { impl_loop_layout_rows(source, target, count, offset, context, append); }
extern "C" u32 loop_layout_covers(address source, address target, usize count, u32 offset,
    address rows, usize row_count, cfn<LoopRowInput,address,usize> read) on cpu requires nonzero(read) { return impl_loop_layout_covers(source, target, count, offset, rows, row_count, read); }
extern "C" LoopProjectionRequest advance_loop_projection(inout LoopProjectionCursor cursor,
    inout LoopStorage storage, usize count, address context,
    cfn<LoopWriteInfo,address,usize> write,
    cfn<LoopContentsInfo,address,usize> ensures memory(read) contents) on cpu
    requires nonzero(write) requires nonzero(contents) { return impl_advance_loop_projection(cursor, storage, count, context, write, contents); }
extern "C" LoopMemoryRequest advance_loop_memory(inout LoopMemoryCursor cursor, inout LoopProjectionCursor projection,
    inout OrderedTree locals, usize origins, address context,
    cfn<LoopMemoryOrigin,address,usize> ensures memory(read) origin,
    cfn<address,address,u32> resource, cfn<LoopMemoryOwner,address> owner,
    u32 resolved, u32 located) on cpu
    requires nonzero(origin) requires nonzero(resource) requires nonzero(owner) { return impl_advance_loop_memory(cursor, projection, locals, origins, context, origin, resource, owner, resolved, located); }
extern "C" void record_loop_resource(inout LoopProjectionCursor cursor, u32 located) on cpu { impl_record_loop_resource(cursor, located); }
extern "C" void record_loop_position(inout LoopProjectionCursor cursor, LoopPosition position,
    u32 written, u32 has_binding, u32 direct) on cpu { impl_record_loop_position(cursor, position, written, has_binding, direct); }
extern "C" LoopElementRequest advance_loop_elements(inout LoopElementCursor cursor, usize count,
    address context, cfn<LoopElementInfo,address,usize> write) on cpu requires nonzero(write) { return impl_advance_loop_elements(cursor, count, context, write); }
extern "C" WriteIndexRange write_index_range(u32 constant, u32 index) on cpu { return impl_write_index_range(constant, index); }
extern "C" AddressElementStep advance_address_element(AddressElementHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible) { return impl_advance_address_element(host); }
extern "C" void select_write_components(usize count, address words, usize word_count, u32 memory,
    WriteComponentHost host) on cpu
    requires nonzero(host.word) requires nonzero(host.written) requires nonzero(host.emit) { impl_select_write_components(count, words, word_count, memory, host); }
extern "C" LoopRebind select_loop_rebind(LoopResourceBorrow borrowed, bootstrap.c_function::Text name,
    usize count, address context, cfn<bootstrap.c_function::Text,address,usize> ensures memory(read) read_target) on cpu
    requires nonzero(read_target) { return impl_select_loop_rebind(borrowed, name, count, context, read_target); }
extern "C" LoopComponentRequest advance_loop_components(inout LoopComponentCursor cursor,
    read LoopComponentOwner owner, usize count, address context,
    cfn<LoopWriteKind,address,usize> kind, u32 same_element) on cpu requires nonzero(kind) { return impl_advance_loop_components(cursor, owner, count, context, kind, same_element); }
extern "C" void bind_element_origins(address registers, usize width, address writes, usize count,
    ElementOriginHost host) on cpu
    requires nonzero(host.row) requires nonzero(host.next) requires nonzero(host.keep) requires nonzero(host.discard) { impl_bind_element_origins(registers, width, writes, count, host); }
extern "C" void apply_loop_proof(u32 raw, u32 deferred, u32 scoped, u32 entry, usize count, address context,
    cfn<void,address> on_deferred, cfn<void,address> on_external, cfn<void,address,u32> on_forget) on cpu
    requires nonzero(on_deferred) requires nonzero(on_external) requires nonzero(on_forget) { impl_apply_loop_proof(raw, deferred, scoped, entry, count, context, on_deferred, on_external, on_forget); }
extern "C" void loop_deferred_components(address words, usize word_count, address ranges, usize range_count,
    address context, cfn<void,address,usize> apply) on cpu requires nonzero(apply) { impl_loop_deferred_components(words, word_count, ranges, range_count, context, apply); }
extern "C" void loop_external_components(address selected, usize count, address words,
    address fields, usize field_count, address context, cfn<void,address,usize> apply) on cpu requires nonzero(apply) { impl_loop_external_components(selected, count, words, fields, field_count, context, apply); }
extern "C" void loop_local_inputs(address selected, usize count, address slots, read OrderedTree locals,
    address context, cfn<void,address,usize> apply) on cpu requires nonzero(apply) { impl_loop_local_inputs(selected, count, slots, locals, context, apply); }
extern "C" bool numeric_contains_expression(SignatureNode root, SignatureNode selected) on cpu { return impl_numeric_contains_expression(root, selected); }
extern "C" bool numeric_contains_statement(SignatureNode root, SignatureNode selected) on cpu { return impl_numeric_contains_statement(root, selected); }
extern "C" bool numeric_loop_control(StorageView storage, Slice body, u32 seek) on cpu { return impl_numeric_loop_control(storage, body, seek); }
extern "C" NumericPathStep numeric_path_step(StorageView storage, Slice block, NumericPathCursor cursor,
    Truth truth, u32 reaches, Optional<SignatureNode> point,inout LoopStorage locals,usize outer) on cpu { return impl_numeric_path_step(storage, block, cursor, truth, reaches, point, locals, outer); }
extern "C" NumericRhsStep numeric_rhs_step(SignatureNode source, u32 phase, u32 accepted, u32 length, u32 same_name) on cpu { return impl_numeric_rhs_step(source, phase, accepted, length, same_name); }
extern "C" ElementWriteCoverage begin_element_write(u32 unique, u32 exact, u32 whole, u32 singleton,
    address index, address when, address context, cfn<void,address,ElementWriteTerm,address> select) on cpu
    requires nonzero(select) { return impl_begin_element_write(unique, exact, whole, singleton, index, when, context, select); }
extern "C" u32 finish_element_write(ElementWriteCoverage coverage, address one, address when, address context,
    cfn<void,address,ElementCoverageTerm,address> include, cfn<u32,address> complete) on cpu
    requires nonzero(include) requires nonzero(complete) { return impl_finish_element_write(coverage, one, when, context, include, complete); }
extern "C" DatasetWriteCursor application_dataset_write_step(DatasetWriteCursor previous,
    DatasetWriteFacts facts) on cpu { return impl_application_dataset_write_step(previous, facts); }
extern "C" void route_move(inout EvaluatedCondition when,address next) on cpu { impl_route_move(when, next); }
extern "C" RoutePosition route_position(inout address next,address condition,
    bootstrap.ownership_projection::Source source) on cpu { return impl_route_position(next, condition, source); }
extern "C" Optional<NameBytes> dataset_write_index(SignatureNode expression,u32 dataset,NameBytes selected) on cpu { return impl_dataset_write_index(expression, dataset, selected); }
