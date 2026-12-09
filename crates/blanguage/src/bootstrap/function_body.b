module bootstrap.function_body;

extern "C" CheckedDispatch checked_dispatch(SignatureNode declaration) on cpu { return impl_checked_dispatch(declaration); }
extern "C" CheckedProgramStep checked_program_step(u32 phase) on cpu { return impl_checked_program_step(phase); }
extern "C" void checked_prefixes(SignatureNode declaration,address context,
    cfn<u32,address,PrefixPredicate,bootstrap.ast_storage::Span> bind) on cpu requires nonzero(bind) { impl_checked_prefixes(declaration, context, bind); }
extern "C" CheckedBodyStep checked_body_step(u32 phase,CheckedBodyFacts facts) on cpu { return impl_checked_body_step(phase, facts); }
extern "C" CheckedFinishStep checked_finish_step(u32 phase,usize index,u32 returned,
    usize written,u32 present) on cpu { return impl_checked_finish_step(phase, index, returned, written, present); }
extern "C" Cursor start() on cpu { return impl_start(); }
extern "C" BeginStep begin_step(Cursor state,BeginFacts facts) on cpu { return impl_begin_step(state, facts); }
extern "C" SequenceStep sequence_step(Cursor state,u64 count,u32 possible,u32 continuing) on cpu { return impl_sequence_step(state, count, possible, continuing); }
extern "C" FinishStep finish_step(Cursor state,FinishFacts facts) on cpu { return impl_finish_step(state, facts); }
extern "C" u32 allocate_written(address context,WrittenHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.allocate) requires nonzero(host.finish) { return impl_allocate_written(context, host); }
extern "C" u64 parameter(u64 count,address context,cfn<u32,address,u64> equal) on cpu requires nonzero(equal) { return impl_parameter(count, context, equal); }
extern "C" BranchStep branch_step(BranchCursor cursor,BranchFacts facts) on cpu { return impl_branch_step(cursor, facts); }
extern "C" void selection_merge(SelectionMergeInput input,SelectionMergeHost host) on cpu
 requires nonzero(host.next_region) requires nonzero(host.next_write) requires nonzero(host.owner_possible) requires nonzero(host.next_owner) requires nonzero(host.action) { impl_selection_merge(input, host); }
extern "C" SelectionStep selection_step(SelectionCursor cursor,SelectionFacts facts) on cpu { return impl_selection_step(cursor, facts); }
extern "C" void next_owner_candidate(OwnerScanHost host) on cpu
 requires nonzero(host.next_binding) requires nonzero(host.original) requires nonzero(host.describe) { impl_next_owner_candidate(host); }
extern "C" u32 retain_owner(OwnerEvidenceHost host) on cpu
 requires nonzero(host.append_resource) requires nonzero(host.restrict) requires nonzero(host.next_source) { return impl_retain_owner(host); }
extern "C" void move_owners(u64 count,OwnerNamesHost host) on cpu
 requires nonzero(host.name) requires nonzero(host.exchange) requires nonzero(host.take) { impl_move_owners(count, host); }
extern "C" WhileStep while_step(WhileCursor cursor,WhileFacts facts) on cpu { return impl_while_step(cursor, facts); }
extern "C" ForStep for_step(ForCursor cursor,ForFacts facts) on cpu { return impl_for_step(cursor, facts); }
extern "C" ForInputStep for_input_step(ForInputCursor cursor,ForInputFacts facts) on cpu { return impl_for_input_step(cursor, facts); }
extern "C" u32 for_written(u32 unknown,u64 count,ForWrittenHost host) on cpu
 requires nonzero(host.storage) requires nonzero(host.locals) requires nonzero(host.local) { return impl_for_written(unknown, count, host); }
extern "C" u32 local_publish(address bytes,u64 length) on cpu { return impl_local_publish(bytes, length); }
extern "C" LetStep let_step(LocalCursor cursor,LetFacts facts) on cpu { return impl_let_step(cursor, facts); }
extern "C" DeclareStep declare_step(LocalCursor cursor,DeclareFacts facts) on cpu { return impl_declare_step(cursor, facts); }
extern "C" ValueStep value_step(ValueCursor cursor,ValueFacts facts) on cpu { return impl_value_step(cursor, facts); }
extern "C" OwnedStep owned_step(LocalCursor cursor,OwnedFacts facts) on cpu { return impl_owned_step(cursor, facts); }
extern "C" ReturnedStep returned_step(LocalCursor cursor,ReturnedFacts facts) on cpu { return impl_returned_step(cursor, facts); }
extern "C" u32 binding_rebound(address nodes,address source,address stored,Slice body,address name,u64 length) on cpu { return impl_binding_rebound(nodes, source, stored, body, name, length); }
extern "C" void application_captures(SignatureNode statement, address context,
    cfn<void,address,Text> emit) on cpu requires nonzero(emit) { impl_application_captures(statement, context, emit); }
extern "C" AssignmentStep assignment_step(AssignmentCursor cursor,AssignmentFacts facts) on cpu { return impl_assignment_step(cursor, facts); }
extern "C" void reverse_projection(u64 count,address context,cfn<void,address,u64,u64> exchange) on cpu requires nonzero(exchange) { impl_reverse_projection(count, context, exchange); }
extern "C" StatementBuiltin statement_builtin(address bytes,u64 length) on cpu { return impl_statement_builtin(bytes, length); }
extern "C" ExpressionStep expression_step(LocalCursor cursor,ExpressionFacts facts) on cpu { return impl_expression_step(cursor, facts); }
extern "C" JumpStep jump_step(LocalCursor cursor,JumpFacts facts) on cpu { return impl_jump_step(cursor, facts); }
extern "C" SeekStep seek_step(LocalCursor cursor,SeekFacts facts) on cpu { return impl_seek_step(cursor, facts); }
extern "C" MatchStep match_step(LocalCursor cursor,MatchFacts facts) on cpu { return impl_match_step(cursor, facts); }
extern "C" MatchBranch match_branch(u64 index,u64 count,u32 kind) on cpu { return impl_match_branch(index, count, kind); }
extern "C" u32 match_binding(u32 present,address data,u64 length) on cpu { return impl_match_binding(present, data, length); }
extern "C" MatchArmStep match_arm_step(LocalCursor cursor,MatchArmFacts facts) on cpu { return impl_match_arm_step(cursor, facts); }
extern "C" PatternLabel pattern_label(SeekName spelling) on cpu { return impl_pattern_label(spelling); }
extern "C" u64 pattern_find(SeekName name,u64 count,address context,cfn<SeekName,address,u64> variant) on cpu requires nonzero(variant) { return impl_pattern_find(name, count, context, variant); }
extern "C" PatternStep pattern_step(ValueCursor cursor,PatternFacts facts) on cpu { return impl_pattern_step(cursor, facts); }
extern "C" TryStep try_step(LocalCursor cursor,TryFacts facts) on cpu { return impl_try_step(cursor, facts); }
extern "C" TryErrorStep try_error_step(LocalCursor cursor,TryErrorFacts facts) on cpu { return impl_try_error_step(cursor, facts); }
extern "C" ReadStep read_step(ReadCursor cursor,ReadFacts facts) on cpu { return impl_read_step(cursor, facts); }
extern "C" ReadMemberStep read_member_step(LocalCursor cursor,ReadMemberFacts facts) on cpu { return impl_read_member_step(cursor, facts); }
extern "C" u64 read_field(SeekName name,u64 count,address context,cfn<SeekName,address,u64> field) on cpu requires nonzero(field) { return impl_read_field(name, count, context, field); }
extern "C" ReadIndexStep read_index_step(ReadIndexCursor cursor,ReadIndexFacts facts) on cpu { return impl_read_index_step(cursor, facts); }
extern "C" VariantBuildStep variant_build_step(LocalCursor cursor,VariantBuildFacts facts) on cpu { return impl_variant_build_step(cursor, facts); }
extern "C" ReturnExprStep return_expr_step(LocalCursor cursor,SignatureNode source,ReturnExprFacts facts) on cpu { return impl_return_expr_step(cursor, source, facts); }
extern "C" MemberStep member_step(LocalCursor cursor,MemberFacts facts) on cpu { return impl_member_step(cursor, facts); }
extern "C" OwnedIndexStep owned_index_step(LocalCursor cursor,OwnedIndexFacts facts) on cpu { return impl_owned_index_step(cursor, facts); }
extern "C" SourceValueStep source_value_step(LocalCursor cursor,SignatureNode source,u32 present) on cpu { return impl_source_value_step(cursor, source, present); }
extern "C" ReturnedValueStep returned_value_step(LocalCursor cursor,u32 continuing,u32 boolean) on cpu { return impl_returned_value_step(cursor, continuing, boolean); }
extern "C" ShortCircuitPlan short_circuit_plan(SeekName operation) on cpu { return impl_short_circuit_plan(operation); }
extern "C" SourcePlaceStep source_place_step(LocalCursor cursor,SignatureNode source,u32 present) on cpu { return impl_source_place_step(cursor, source, present); }
extern "C" MemberPositionNeed member_position(u32 view) on cpu { return impl_member_position(view); }
extern "C" NamePositionStep name_position_step(LocalCursor cursor,NamePositionFacts facts) on cpu { return impl_name_position_step(cursor, facts); }
extern "C" IndexPositionStep index_position_step(LocalCursor cursor,SignatureNode source,IndexPositionFacts facts) on cpu { return impl_index_position_step(cursor, source, facts); }
extern "C" u32 position_append(u64 binding,address context,cfn<PositionAppend,address> next) on cpu requires nonzero(next) { return impl_position_append(binding, context, next); }
extern "C" ViewPositionStep view_position_step(LocalCursor cursor,ViewPositionFacts facts) on cpu { return impl_view_position_step(cursor, facts); }
extern "C" LexicalStep lexical_block_step(Cursor cursor,u64 count,u32 continuing) on cpu { return impl_lexical_block_step(cursor, count, continuing); }
extern "C" SourceStatementStep source_statement_step(LocalCursor cursor,SignatureNode source,SourceStatementFacts facts) on cpu { return impl_source_statement_step(cursor, source, facts); }
extern "C" ReadPlaceStep read_place_step(Cursor cursor,ReadPlaceFacts facts) on cpu { return impl_read_place_step(cursor, facts); }
extern "C" NameValueStep name_value_step(LocalCursor cursor,NameValueFacts facts) on cpu { return impl_name_value_step(cursor, facts); }
extern "C" u32 source_is_place(SignatureNode source,SourcePlaceQueryHost host) on cpu requires nonzero(host.binding) { return impl_source_is_place(source, host); }
extern "C" WritePlaceStep write_place_step(Cursor cursor,WritePlaceFacts facts) on cpu { return impl_write_place_step(cursor, facts); }
extern "C" WritableStorage writable_storage(u32 kind,u32 access,u32 current) on cpu { return impl_writable_storage(kind, access, current); }
extern "C" MutablePlaceStep mutable_place_step(MutablePlaceCursor cursor,MutablePlaceFacts facts) on cpu { return impl_mutable_place_step(cursor, facts); }
extern "C" UnsafeReadStep unsafe_read_step(LocalCursor cursor,StorageView source,Slice arguments,UnsafeReadFacts facts) on cpu { return impl_unsafe_read_step(cursor, source, arguments, facts); }
extern "C" UnsafeViewStep unsafe_view_step(LocalCursor cursor,UnsafeViewFacts facts) on cpu { return impl_unsafe_view_step(cursor, facts); }
extern "C" MemberValueNeed member_value_need(u32 array,u32 view,address bytes,usize length) on cpu { return impl_member_value_need(array, view, bytes, length); }
extern "C" RayQueryStep ray_query_step(LocalCursor cursor,StorageView source,Slice arguments,RayQueryFacts facts) on cpu { return impl_ray_query_step(cursor, source, arguments, facts); }
extern "C" TextureArgumentStep texture_argument_step(Cursor cursor,SignatureNode source,TextureArgumentFacts facts) on cpu { return impl_texture_argument_step(cursor, source, facts); }
extern "C" TextureUseStep texture_use_step(inout u32 phase,TextureUse use_kind,u32 gpu,u32 in_function,
    usize count,TextureUseFacts facts) on cpu { return impl_texture_use_step(phase, use_kind, gpu, in_function, count, facts); }
extern "C" u32 texture_store_row(u32 first,usize binding,address context,
    cfn<u32,address,usize> ensures memory(read) storage) on cpu requires nonzero(storage) { return impl_texture_store_row(first, binding, context, storage); }
extern "C" PrefixOutput prefix_output(StorageView source,Slice arguments,usize count) on cpu { return impl_prefix_output(source, arguments, count); }
extern "C" bool append_targets(usize target,usize count,u32 target_access,u32 count_access,bool initialized,bool single_u32) on cpu { return impl_append_targets(target, count, target_access, count_access, initialized, single_u32); }
extern "C" AppendAdmission append_admission(bool views,bool overlaps,usize target,usize count,u32 word,
    address context,cfn<PositionAppend,address> next) on cpu requires nonzero(next) { return impl_append_admission(views, overlaps, target, count, word, context, next); }
extern "C" void append_fields(usize count,address context,cfn<void,address,usize> field) on cpu requires nonzero(field) { impl_append_fields(count, context, field); }
extern "C" ClearPrefixPlan clear_prefix_plan(usize target,usize count,u32 target_access,u32 count_access,bool single,u32 word) on cpu { return impl_clear_prefix_plan(target, count, target_access, count_access, single, word); }
extern "C" AtomicOrder atomic_argument_order(StorageView source,Slice arguments,usize index) on cpu { return impl_atomic_argument_order(source, arguments, index); }
extern "C" OrdinalStep ordinal_step(LocalCursor cursor,StorageView source,Slice arguments,OrdinalFacts facts) on cpu { return impl_ordinal_step(cursor, source, arguments, facts); }
extern "C" RecordConstructStep record_construct_step(Cursor cursor,RecordConstructFacts facts) on cpu { return impl_record_construct_step(cursor, facts); }
extern "C" AggregateResult pack_aggregate(AggregateInput input,address context,AggregateHost host)
    on cpu requires nonzero(host.field) requires nonzero(host.append) { return impl_pack_aggregate(input, context, host); }
extern "C" u32 dataset_layout(u64 count,address context,cfn<u32,address,u64> part) on cpu requires nonzero(part) { return impl_dataset_layout(count, context, part); }
extern "C" DatasetProjection dataset_projection(SignatureNode source,DatasetProjectionUse usage,DatasetProjectionHost host) on cpu requires nonzero(host.root) requires nonzero(host.declared) requires nonzero(host.field) requires nonzero(host.select) { return impl_dataset_projection(source, usage, host); }
extern "C" u32 dataset_element_words(u32 base,u64 count,u32 access,u32 requested,address context,cfn<u32,address,u64> ensures memory(read) component,cfn<void,address,u32> append) on cpu requires nonzero(component) requires nonzero(append) { return impl_dataset_element_words(base, count, access, requested, context, component, append); }
extern "C" StageRootRequest route_stage_root(SignatureNode source, address context, cfn<u32,address,StageRootQuery,Text> query)
    on cpu requires nonzero(query) { return impl_route_stage_root(source, context, query); }
extern "C" StageDispatch advance_stage_sequence(inout u32 started, u32 returned, address context, StageSequenceHost host)
    on cpu requires nonzero(host.next) requires nonzero(host.begin) requires nonzero(host.outputs) { return impl_advance_stage_sequence(started, returned, context, host); }
extern "C" StageControlRequest advance_stage_control(inout StageControlCursor cursor, StageSyntax syntax,
    inout StageControlFacts facts, address context, cfn<u32,address,StageControlAction,u32,u64,inout<StageControlFacts>> apply)
    on cpu requires nonzero(apply) { return impl_advance_stage_control(cursor, syntax, facts, context, apply); }
extern "C" void materialize_stage_roots(inout RootEnvironmentFacts facts, address context, cfn<void,address,RootEnvironmentNeed,u64,inout<RootEnvironmentFacts>> apply) on cpu requires nonzero(apply) { impl_materialize_stage_roots(facts, context, apply); }
extern "C" ParallelPrepareStep advance_parallel_prepare(u32 resumed, SignatureNode source, inout ParallelPrepareFacts facts, address context, cfn<u32,address,ParallelPrepareStep,inout<ParallelPrepareFacts>> apply) on cpu requires nonzero(apply) { return impl_advance_parallel_prepare(resumed, source, facts, context, apply); }
extern "C" void initialize_parallel_environment(inout ParallelInitializeFacts facts, address context, cfn<void,address,ParallelInitializeNeed,u64,u32,inout<ParallelInitializeFacts>> apply) on cpu requires nonzero(apply) { impl_initialize_parallel_environment(facts, context, apply); }
extern "C" void produce_parallel_output(inout ParallelOutputFacts facts, address context, cfn<void,address,ParallelOutputNeed,u64,inout<ParallelOutputFacts>> apply) on cpu requires nonzero(apply) { impl_produce_parallel_output(facts, context, apply); }
extern "C" void publish_parallel_effects(inout ParallelEffectsFacts facts, address context, cfn<void,address,ParallelEffectsNeed,u64,inout<ParallelEffectsFacts>> apply) on cpu requires nonzero(apply) { impl_publish_parallel_effects(facts, context, apply); }
extern "C" u32 stage_initialized(u32 known, u32 count, usize binding, u32 word,
    DomainOutputs outputs, address context, cfn<u32,address,usize,usize> length) on cpu
    requires nonzero(outputs.read) requires nonzero(length) { return impl_stage_initialized(known, count, binding, word, outputs, context, length); }
extern "C" void initialize_application_outputs(DomainOutputs outputs, ApplicationInitializationHost host) on cpu
    requires nonzero(outputs.read) requires nonzero(host.target)
    requires nonzero(host.length) requires nonzero(host.insert) { impl_initialize_application_outputs(outputs, host); }
extern "C" void promote_stage_roots(inout PromoteStageFacts facts, address context, cfn<void,address,PromoteStageNeed,u64,inout<PromoteStageFacts>> apply) on cpu requires nonzero(apply) { impl_promote_stage_roots(facts, context, apply); }
extern "C" void publish_parallel_initialization(inout StageWriteInitFacts facts, address context, cfn<void,address,StageWriteInitNeed,u64,inout<StageWriteInitFacts>> apply) on cpu requires nonzero(apply) { impl_publish_parallel_initialization(facts, context, apply); }
extern "C" void publish_collective_initialization(inout CollectiveInitFacts facts, address context, cfn<void,address,CollectiveInitStep,u64,inout<CollectiveInitFacts>> apply) on cpu requires nonzero(apply) { impl_publish_collective_initialization(facts, context, apply); }
extern "C" ParallelBuildNeed advance_parallel_build(inout u32 phase, inout ParallelBuildFacts facts, address context, cfn<u32,address,ParallelBuildNeed,u32,inout<ParallelBuildFacts>> apply) on cpu requires nonzero(apply) { return impl_advance_parallel_build(phase, facts, context, apply); }
extern "C" void publish_parallel_stage(read ParallelBuildFacts facts, address context, cfn<void,address,ParallelBuildNeed> apply) on cpu requires nonzero(apply) { impl_publish_parallel_stage(facts, context, apply); }
extern "C" ParallelAccessResult parallel_access(address context,ParallelAccessHost host) on cpu
 requires nonzero(host.next_append) requires nonzero(host.has_reads) requires nonzero(host.next_binding)
 requires nonzero(host.next_region_read) requires nonzero(host.next_region_write) { return impl_parallel_access(context, host); }
extern "C" u32 produce_parallel_relations(u64 count, address context, cfn<u32,address> apply) on cpu requires nonzero(apply) { return impl_produce_parallel_relations(count, context, apply); }
extern "C" StageExpressionNeed advance_stage_expression(inout StageExpressionState state, SignatureNode source,
    address context, cfn<u32,address,StageExpressionAction,StageExpressionSyntax,CollectiveOperator> apply)
    on cpu requires nonzero(apply) { return impl_advance_stage_expression(state, source, context, apply); }
extern "C" ValueKernelSource value_kernel_source(SignatureNode source) on cpu { return impl_value_kernel_source(source); }
extern "C" u32 value_kernel_signature(SignatureNode declaration,u32 invocation,u64 parameters,u64 captures) on cpu { return impl_value_kernel_signature(declaration, invocation, parameters, captures); }
extern "C" ValueKernelStep advance_value_kernel(inout ValueCursor cursor, inout ValueKernelFacts facts,
    address context, cfn<u32,address,ValueKernelStep,inout<ValueKernelFacts>> apply) on cpu requires nonzero(apply) { return impl_advance_value_kernel(cursor, facts, context, apply); }
extern "C" CollectiveFieldSyntax collective_field_syntax(SignatureNode source) on cpu { return impl_collective_field_syntax(source); }
extern "C" u32 collective_project(SignatureNode source,address context,CollectiveProjectionHost host) on cpu requires nonzero(host.root) requires nonzero(host.field) { return impl_collective_project(source, context, host); }
extern "C" CollectivePrefixInput collective_prefix_input(SignatureNode source) on cpu { return impl_collective_prefix_input(source); }
extern "C" u32 collective_read_access(u32 access,u64 components,address context,cfn<u32,address,u64> initialized) on cpu requires nonzero(initialized) { return impl_collective_read_access(access, components, context, initialized); }
extern "C" NumericStep advance_numeric(ValueKind kind, CollectiveOperator operation, inout LocalCursor cursor, inout NumericFacts facts,
    address context, cfn<u32,address,NumericStep,inout<NumericFacts>> apply) on cpu requires nonzero(apply) { return impl_advance_numeric(kind, operation, cursor, facts, context, apply); }
extern "C" void collective_write_fields(address type,address context,u32 base,u64 count,cfn<CollectiveComponent,address,u64> component,cfn<void,address,u32,u32> write) on cpu requires nonzero(component) requires nonzero(write) { impl_collective_write_fields(type, context, base, count, component, write); }
extern "C" void collective_write_count(address context,u32 word,cfn<void,address,u32,u32> write) on cpu requires nonzero(write) { impl_collective_write_count(context, word, write); }
extern "C" CollectiveReads collective_reads(u64 source,u32 second_present,u64 second,u32 third_present,u64 third) on cpu { return impl_collective_reads(source, second_present, second, third_present, third); }
extern "C" RecordStep advance_record(RecordKind kind, StorageView source, Slice arguments, inout RecordCursor cursor, inout RecordFacts facts,
    address context, cfn<u32,address,RecordStep,inout<RecordFacts>> apply) on cpu requires nonzero(apply) { return impl_advance_record(kind, source, arguments, cursor, facts, context, apply); }
extern "C" void record_sort_components(address type,address keys,u32 word,u32 order,u64 count,cfn<RecordComponent,address,u64> component,cfn<void,address,u32,u32,u32> push) on cpu requires nonzero(component) requires nonzero(push) { impl_record_sort_components(type, keys, word, order, count, component, push); }
extern "C" CustomStep advance_custom_collection(ValueKind kind, u32 map, inout LocalCursor cursor, inout CustomFacts facts,
    address context, cfn<u32,address,CustomStep,inout<CustomFacts>> apply) on cpu requires nonzero(apply) { return impl_advance_custom_collection(kind, map, cursor, facts, context, apply); }
extern "C" TileInputStep tile_input_step(TileCursor cursor,StorageView source,Slice body,TileInputFacts facts) on cpu { return impl_tile_input_step(cursor, source, body, facts); }
extern "C" u64 tile_find_input(u64 count,u64 binding,u32 word,address context,cfn<TileCandidate,address,u64> candidate,cfn<u32,address,u64> same_type) on cpu requires nonzero(candidate) requires nonzero(same_type) { return impl_tile_find_input(count, binding, word, context, candidate, same_type); }
extern "C" TileWidthStep tile_width_step(LocalCursor cursor,TileWidthFacts facts) on cpu { return impl_tile_width_step(cursor, facts); }
extern "C" TilePublishStep tile_publish_step(LocalCursor cursor,TilePublishFacts facts) on cpu { return impl_tile_publish_step(cursor, facts); }
extern "C" TileCollectiveStep tile_collective_step(CollectiveOperator operation,LocalCursor cursor,TileCollectiveFacts facts) on cpu { return impl_tile_collective_step(operation, cursor, facts); }
extern "C" u32 tile_project(SignatureNode source,address context,TileProjectionHost host) on cpu requires nonzero(host.root) requires nonzero(host.member) requires nonzero(host.invalid) { return impl_tile_project(source, context, host); }
extern "C" u32 tile_root(u32 function,u32 cooperative,u64 root,u64 depth) on cpu { return impl_tile_root(function, cooperative, root, depth); }
extern "C" u32 tile_barrier_allowed(u64 arguments,u32 root,u64 tiles) on cpu { return impl_tile_barrier_allowed(arguments, root, tiles); }
extern "C" TileLowerStep tile_lower_step(LocalCursor cursor,TileLowerFacts facts) on cpu { return impl_tile_lower_step(cursor, facts); }
extern "C" u32 tile_width_bound(TileRange range) on cpu { return impl_tile_width_bound(range); }
extern "C" TileLanePlan tile_lane_plan(TileRange range) on cpu { return impl_tile_lane_plan(range); }
extern "C" u32 tile_index_minimum(u32 width,u32 count) on cpu requires nonzero(width) { return impl_tile_index_minimum(width, count); }
extern "C" TilePlaceStep tile_place_step(LocalCursor cursor,TilePlaceFacts facts) on cpu { return impl_tile_place_step(cursor, facts); }
extern "C" void recursive_ranges(address context,SeekName function,usize models,usize exits,RecursiveHost host) on cpu
 requires nonzero(host.model) requires nonzero(host.calls)
 requires nonzero(host.exit) requires nonzero(host.reg)
 requires nonzero(host.domains) requires nonzero(host.contains_domain)
 requires nonzero(host.origin) requires nonzero(host.same_origin)
 requires nonzero(host.apply) requires nonzero(host.mark_domain) { impl_recursive_ranges(context, function, models, exits, host); }
extern "C" void recursive_call(address state,RecursiveNativeCall call) on cpu { impl_recursive_call(state, call); }
extern "C" void recursive_domain(address state,usize component,RecursiveDomain domain) on cpu { impl_recursive_domain(state, component, domain); }
extern "C" void recursive_apply(address state,RecursiveValue value) on cpu { impl_recursive_apply(state, value); }
extern "C" InitialLoopStart initial_loop_start(address nodes, Slice body, u32 resources, u32 repeated) on cpu { return impl_initial_loop_start(nodes, body, resources, repeated); }
extern "C" InitialLoopChoice initial_loop_writes(InitialLoopStart start, u32 repeated, usize count,
    address context, cfn<u32,address,usize,u32> classify) on cpu requires nonzero(classify) { return impl_initial_loop_writes(start, repeated, count, context, classify); }
extern "C" u32 initial_loop_progress(address context, LoopProgressHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.boolean_at) requires nonzero(host.payload) { return impl_initial_loop_progress(context, host); }
extern "C" u32 loop_terminal_paths(address context,usize edges,LoopTerminalHost host) on cpu
    requires nonzero(host.bounded) requires nonzero(host.project) { return impl_loop_terminal_paths(context, edges, host); }
extern "C" LoopElementExit loop_elements(address context,usize repeated,usize broken,u32 complete,u32 direct,LoopElementHost host) on cpu
    requires nonzero(host.seed_partial) requires nonzero(host.join_partial) requires nonzero(host.finish_partial)
    requires nonzero(host.add_natural) requires nonzero(host.finish_natural) { return impl_loop_elements(context, repeated, broken, complete, direct, host); }
extern "C" void loop_natural_dataset(address context,usize edges,u32 written,u32 terminal,NaturalDatasetHost host) on cpu
    requires nonzero(host.terminal) requires nonzero(host.repeated)
    requires nonzero(host.publish_terminal) requires nonzero(host.publish_repeated) { impl_loop_natural_dataset(context, edges, written, terminal, host); }
extern "C" void loop_natural_scalar(address context,usize components,usize edges,NaturalScalarHost host) on cpu
    requires nonzero(host.header_identity) requires nonzero(host.header_write)
    requires nonzero(host.repeated) requires nonzero(host.publish) { impl_loop_natural_scalar(context, components, edges, host); }
extern "C" u32 loop_exit_join(address context,LoopExitInput input,LoopExitHost host) on cpu
    requires nonzero(host.terminal) requires nonzero(host.history) requires nonzero(host.reconcile)
    requires nonzero(host.close) requires nonzero(host.guards) requires nonzero(host.initialize)
    requires nonzero(host.adopt) requires nonzero(host.merge) requires nonzero(host.publish) { return impl_loop_exit_join(context, input, host); }
extern "C" void loop_entry_dataset(address context,usize index,u32 independent,u32 zero_valid,LoopEntryDatasetHost host) on cpu
    requires nonzero(host.independent) requires nonzero(host.root) requires nonzero(host.elements) { impl_loop_entry_dataset(context, index, independent, zero_valid, host); }
extern "C" LoopBackedgeNeed loop_backedge_next(address context,cfn<LoopBackedgeFacts,address> next) on cpu
    requires nonzero(next) { return impl_loop_backedge_next(context, next); }
extern "C" void close_loop_sources(address context,usize inputs,usize edges,usize exits,LoopSourceHost host) on cpu
    requires nonzero(host.seed) requires nonzero(host.add_edge) requires nonzero(host.classify)
    requires nonzero(host.seal) requires nonzero(host.publish)
    requires nonzero(host.write_value) requires nonzero(host.write_resources) { impl_close_loop_sources(context, inputs, edges, exits, host); }
extern "C" StageWrites write_numeric_stage(ValueOperation operation,u32 operator,StageReductionFields fields,StageCollectiveEnd end,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value) requires nonzero(end.move_head) { return impl_write_numeric_stage(operation, operator, fields, end, storage); }
extern "C" StageWrites write_custom_stage(ValueOperation operation,usize target,StageCollectiveEnd end,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value) requires nonzero(end.move_head) { return impl_write_custom_stage(operation, target, end, storage); }
extern "C" StageWrites write_record_stage(RecordKind operation,usize source,usize target,StageCountField predicate,StageCountField count,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value) { return impl_write_record_stage(operation, source, target, predicate, count, storage); }
extern "C" u8 tile_source_operation(address bytes,usize length) on cpu { return impl_tile_source_operation(bytes, length); }
