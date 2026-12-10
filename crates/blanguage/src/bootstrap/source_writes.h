module bootstrap.source_writes;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.c_function;
import bootstrap.integer_ranges;
import bootstrap.names;
import bootstrap.ordered_tree;
import bootstrap.ownership_projection;
import bootstrap.condition_evaluation;
import bootstrap.source_call;
import bootstrap.generic_bindings;
import bootstrap.numeric_literal;
import bootstrap.source_writes_core;
import bootstrap.source_writes_loop;
import bootstrap.source_writes_walk;
import bootstrap.source_writes_calls;
import bootstrap.source_writes_numeric;

extern "C" SnapshotSource snapshot_source(SignatureNode source,EffectBindingTable locals,BindingView bindings,
    NameBytes ordinal,ExpressionBindings uses) on cpu requires nonzero(uses.mutable_name);
extern "C" SnapshotRoot snapshot_root(bootstrap.ownership_projection::Source source,EffectBindingTable locals) on cpu;
extern "C" EvaluatedCondition write_boolean(address left,address right,u32 any) on cpu;
extern "C" ExpressionStep expression_step(SignatureNode source,inout ExpressionCursor cursor,
    Access access,ExpressionBindings bindings,u32 loop_scope,EvaluatedCondition previous,u32 fact)
    on cpu requires nonzero(bindings.mutable_name);
extern "C" void release_write_condition(read EvaluatedCondition value) on cpu;
extern "C" void restrict_write_position(inout EvaluatedCondition previous,EvaluatedCondition condition) on cpu;
extern "C" void restrict_write_path(WritePath path,inout EvaluatedCondition previous,address predicate) on cpu;
extern "C" address append_deferred_write(inout DeferredWrites writes,usize width) on cpu requires nonzero(width);
extern "C" address take_deferred_write(inout DeferredWrites writes,usize width) on cpu;
extern "C" void drop_deferred_writes(inout DeferredWrites writes,usize width,cfn<void,address> release) on cpu
    requires nonzero(release);
extern "C" void parallel_effect_binding(inout LoopStorage rows,SignatureNode domain,bootstrap.ast_storage::Text name) on cpu;
extern "C" LoopStorage copy_effect_bindings(EffectBindingTable table) on cpu;
extern "C" StatementStep statement_step(StorageView storage,Slice body,inout StatementCursor cursor,
    u32 current,EvaluatedCondition previous,u32 present,inout LoopStorage locals,usize outer) on cpu;
extern "C" u32 can_close_factory_effect(SignatureNode declaration) on cpu;
extern "C" CallCursor start_call(SignatureNode source) on cpu;
extern "C" CallStep call_step(SignatureNode source,inout CallCursor cursor,u32 previous,
    IndirectSignature signature, EffectCallHost host) on cpu
    requires nonzero(host.names.declared_type) requires nonzero(host.names.function)
    requires nonzero(host.parameter) requires nonzero(host.uses.mutable_name) requires nonzero(host.empty_extent);
extern "C" NumericPreparationNeed prepare_numeric_write(inout NumericPreparation cursor,inout NumericWriteSet writes,
    read NumericPreparationResult result,u32 ambient_live,NumericCandidateHost host) on cpu
    requires nonzero(host.ambient);
extern "C" NumericTransfer numeric_shift(u32 amount, u32 subtract) on cpu;
extern "C" bool numeric_identity(NumericTransfer effect) on cpu;
extern "C" bool numeric_zero_delta(NumericTransfer effect) on cpu;
extern "C" NumericCombination numeric_then(NumericTransfer left, NumericTransfer right) on cpu;
extern "C" NumericCombination numeric_join(NumericTransfer left, NumericTransfer right) on cpu;
extern "C" NumericTransfer numeric_nested_order(NumericTransfer effect, NumericRange guard, NumericRange assigned) on cpu;
extern "C" NumericIterations numeric_loop_limit(NumericIterations limit, NumericTransfer effect,
    NumericRange input, NumericRange guard, NumericLimitUse consumer) on cpu;
extern "C" NumericBounds numeric_loop_bounds(NumericTransfer effect, NumericRange input,
    NumericRange guard, NumericIterations limit) on cpu;
extern "C" NumericWriteSelection numeric_write_selection(read NumericWriteSet writes,
    bootstrap.c_function::Text name, address guard) on cpu;
extern "C" EvaluatedCondition numeric_write_condition(NumericWriteSelection selection, address guard,
    NumericTransfer observed) on cpu;
extern "C" u32 has_loop_slot(address slots, usize slot) on cpu;
extern "C" void insert_loop_slot(inout OrderedTree slots, usize slot) on cpu;
extern "C" void drop_loop_storage(inout LoopStorage storage) on cpu;
extern "C" void forget_application_writes(ApplicationWriteSpan sources, ApplicationWriteSpan changed,
    ApplicationWriteHost host) on cpu requires nonzero(host.next) requires nonzero(host.forget);
extern "C" void project_loop_storage(inout LoopStorage output, address locations, usize count,
    cfn<LoopStorageSite,address,usize> ensures memory(read) site,
    cfn<u32,address,usize> ensures memory(read) stride,
    address parts, usize part_count, u32 constant_index, u32 index) on cpu
    requires nonzero(site) requires nonzero(stride);
extern "C" void loop_field_rows(address indices, usize count, address context,
    cfn<void,address,usize,usize> append) on cpu requires nonzero(append);
extern "C" void loop_array_rows(u32 length, usize width, u32 exact, u32 index, address context,
    cfn<void,address,usize,usize> append) on cpu requires nonzero(append);
extern "C" void loop_layout_rows(address source, address target, usize count, u32 offset, address context,
    cfn<void,address,usize,usize> append) on cpu requires nonzero(append);
extern "C" u32 loop_layout_covers(address source, address target, usize count, u32 offset,
    address rows, usize row_count, cfn<LoopRowInput,address,usize> read) on cpu requires nonzero(read);
extern "C" LoopProjectionRequest advance_loop_projection(inout LoopProjectionCursor cursor,
    inout LoopStorage storage, usize count, address context,
    cfn<LoopWriteInfo,address,usize> write,
    cfn<LoopContentsInfo,address,usize> ensures memory(read) contents) on cpu
    requires nonzero(write) requires nonzero(contents);
extern "C" LoopMemoryRequest advance_loop_memory(inout LoopMemoryCursor cursor, inout LoopProjectionCursor projection,
    inout OrderedTree locals, usize origins, address context,
    cfn<LoopMemoryOrigin,address,usize> ensures memory(read) origin,
    cfn<address,address,u32> resource, cfn<LoopMemoryOwner,address> owner,
    u32 resolved, u32 located) on cpu
    requires nonzero(origin) requires nonzero(resource) requires nonzero(owner);
extern "C" void record_loop_resource(inout LoopProjectionCursor cursor, u32 located) on cpu;
extern "C" void record_loop_position(inout LoopProjectionCursor cursor, LoopPosition position,
    u32 written, u32 has_binding, u32 direct) on cpu;
extern "C" LoopElementRequest advance_loop_elements(inout LoopElementCursor cursor, usize count,
    address context, cfn<LoopElementInfo,address,usize> write) on cpu requires nonzero(write);
extern "C" WriteIndexRange write_index_range(u32 constant, u32 index) on cpu;
extern "C" AddressElementStep advance_address_element(AddressElementHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible);
extern "C" void select_write_components(usize count, address words, usize word_count, u32 memory,
    WriteComponentHost host) on cpu
    requires nonzero(host.word) requires nonzero(host.written) requires nonzero(host.emit);
extern "C" LoopRebind select_loop_rebind(LoopResourceBorrow borrowed, bootstrap.c_function::Text name,
    usize count, address context, cfn<bootstrap.c_function::Text,address,usize> ensures memory(read) read_target) on cpu
    requires nonzero(read_target);
extern "C" LoopComponentRequest advance_loop_components(inout LoopComponentCursor cursor,
    read LoopComponentOwner owner, usize count, address context,
    cfn<LoopWriteKind,address,usize> kind, u32 same_element) on cpu requires nonzero(kind);
extern "C" void bind_element_origins(address registers, usize width, address writes, usize count,
    ElementOriginHost host) on cpu
    requires nonzero(host.row) requires nonzero(host.next) requires nonzero(host.keep) requires nonzero(host.discard);
extern "C" void apply_loop_proof(u32 raw, u32 deferred, u32 scoped, u32 entry, usize count, address context,
    cfn<void,address> on_deferred, cfn<void,address> on_external, cfn<void,address,u32> on_forget) on cpu
    requires nonzero(on_deferred) requires nonzero(on_external) requires nonzero(on_forget);
extern "C" void loop_deferred_components(address words, usize word_count, address ranges, usize range_count,
    address context, cfn<void,address,usize> apply) on cpu requires nonzero(apply);
extern "C" void loop_external_components(address selected, usize count, address words,
    address fields, usize field_count, address context, cfn<void,address,usize> apply) on cpu requires nonzero(apply);
extern "C" void loop_local_inputs(address selected, usize count, address slots, read OrderedTree locals,
    address context, cfn<void,address,usize> apply) on cpu requires nonzero(apply);
extern "C" bool numeric_contains_expression(SignatureNode root, SignatureNode selected) on cpu;
extern "C" bool numeric_contains_statement(SignatureNode root, SignatureNode selected) on cpu;
extern "C" bool numeric_loop_control(StorageView storage, Slice body, u32 seek) on cpu;
extern "C" NumericPathStep numeric_path_step(StorageView storage, Slice block, NumericPathCursor cursor,
    Truth truth, u32 reaches, Optional<SignatureNode> point,inout LoopStorage locals,usize outer) on cpu;
extern "C" NumericRhsStep numeric_rhs_step(SignatureNode source, u32 phase, u32 accepted, u32 length, u32 same_name) on cpu;
extern "C" ElementWriteCoverage begin_element_write(u32 unique, u32 exact, u32 whole, u32 singleton,
    address index, address when, address context, cfn<void,address,ElementWriteTerm,address> select) on cpu
    requires nonzero(select);
extern "C" u32 finish_element_write(ElementWriteCoverage coverage, address one, address when, address context,
    cfn<void,address,ElementCoverageTerm,address> include, cfn<u32,address> complete) on cpu
    requires nonzero(include) requires nonzero(complete);
extern "C" DatasetWriteCursor application_dataset_write_step(DatasetWriteCursor previous,
    DatasetWriteFacts facts) on cpu;
extern "C" void route_move(inout EvaluatedCondition when,address next) on cpu;
extern "C" RoutePosition route_position(inout address next,address condition,
    bootstrap.ownership_projection::Source source) on cpu;
extern "C" Optional<NameBytes> dataset_write_index(SignatureNode expression,u32 dataset,NameBytes selected) on cpu;
