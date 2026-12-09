module bootstrap.function_body;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.operator_types;
import bootstrap.operator_types_builtins;
import bootstrap.operator_types_core;
import bootstrap.function_body_types;
import bootstrap.function_body_loops;
import bootstrap.function_body_lifecycle;
import bootstrap.function_body_bindings;
import bootstrap.function_body_values;
import bootstrap.function_body_places;
import bootstrap.function_body_parallel;
import bootstrap.function_body_collectives;
import bootstrap.function_body_tiles;

extern "C" CheckedDispatch checked_dispatch(SignatureNode declaration) on cpu;
extern "C" CheckedProgramStep checked_program_step(u32 phase) on cpu;
extern "C" void checked_prefixes(SignatureNode declaration,address context,
    cfn<u32,address,PrefixPredicate,bootstrap.ast_storage::Span> bind) on cpu requires nonzero(bind);
extern "C" CheckedBodyStep checked_body_step(u32 phase,CheckedBodyFacts facts) on cpu;
extern "C" CheckedFinishStep checked_finish_step(u32 phase,usize index,u32 returned,
    usize written,u32 present) on cpu;
extern "C" Cursor start() on cpu;
extern "C" BeginStep begin_step(Cursor state,BeginFacts facts) on cpu;
extern "C" SequenceStep sequence_step(Cursor state,u64 count,u32 possible,u32 continuing) on cpu;
extern "C" FinishStep finish_step(Cursor state,FinishFacts facts) on cpu;
extern "C" u32 allocate_written(address context,WrittenHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.allocate) requires nonzero(host.finish);
extern "C" u64 parameter(u64 count,address context,cfn<u32,address,u64> equal) on cpu requires nonzero(equal);
extern "C" BranchStep branch_step(BranchCursor cursor,BranchFacts facts) on cpu;
extern "C" void selection_merge(SelectionMergeInput input,SelectionMergeHost host) on cpu
 requires nonzero(host.next_region) requires nonzero(host.next_write) requires nonzero(host.owner_possible) requires nonzero(host.next_owner) requires nonzero(host.action);
extern "C" SelectionStep selection_step(SelectionCursor cursor,SelectionFacts facts) on cpu;
extern "C" void next_owner_candidate(OwnerScanHost host) on cpu
 requires nonzero(host.next_binding) requires nonzero(host.original) requires nonzero(host.describe);
extern "C" u32 retain_owner(OwnerEvidenceHost host) on cpu
 requires nonzero(host.append_resource) requires nonzero(host.restrict) requires nonzero(host.next_source);
extern "C" void move_owners(u64 count,OwnerNamesHost host) on cpu
 requires nonzero(host.name) requires nonzero(host.exchange) requires nonzero(host.take);
extern "C" WhileStep while_step(WhileCursor cursor,WhileFacts facts) on cpu;
extern "C" ForStep for_step(ForCursor cursor,ForFacts facts) on cpu;
extern "C" ForInputStep for_input_step(ForInputCursor cursor,ForInputFacts facts) on cpu;
extern "C" u32 for_written(u32 unknown,u64 count,ForWrittenHost host) on cpu
 requires nonzero(host.storage) requires nonzero(host.locals) requires nonzero(host.local);
extern "C" u32 local_publish(address bytes,u64 length) on cpu;
extern "C" LetStep let_step(LocalCursor cursor,LetFacts facts) on cpu;
extern "C" DeclareStep declare_step(LocalCursor cursor,DeclareFacts facts) on cpu;
extern "C" ValueStep value_step(ValueCursor cursor,ValueFacts facts) on cpu;
extern "C" OwnedStep owned_step(LocalCursor cursor,OwnedFacts facts) on cpu;
extern "C" ReturnedStep returned_step(LocalCursor cursor,ReturnedFacts facts) on cpu;
extern "C" u32 binding_rebound(address nodes,address source,address stored,Slice body,address name,u64 length) on cpu;
extern "C" void application_captures(SignatureNode statement, address context,
    cfn<void,address,Text> emit) on cpu requires nonzero(emit);
extern "C" AssignmentStep assignment_step(AssignmentCursor cursor,AssignmentFacts facts) on cpu;
extern "C" void reverse_projection(u64 count,address context,cfn<void,address,u64,u64> exchange) on cpu requires nonzero(exchange);
extern "C" StatementBuiltin statement_builtin(address bytes,u64 length) on cpu;
extern "C" ExpressionStep expression_step(LocalCursor cursor,ExpressionFacts facts) on cpu;
extern "C" JumpStep jump_step(LocalCursor cursor,JumpFacts facts) on cpu;
extern "C" SeekStep seek_step(LocalCursor cursor,SeekFacts facts) on cpu;
extern "C" MatchStep match_step(LocalCursor cursor,MatchFacts facts) on cpu;
extern "C" MatchBranch match_branch(u64 index,u64 count,u32 kind) on cpu;
extern "C" u32 match_binding(u32 present,address data,u64 length) on cpu;
extern "C" MatchArmStep match_arm_step(LocalCursor cursor,MatchArmFacts facts) on cpu;
extern "C" PatternLabel pattern_label(SeekName spelling) on cpu;
extern "C" u64 pattern_find(SeekName name,u64 count,address context,cfn<SeekName,address,u64> variant) on cpu requires nonzero(variant);
extern "C" PatternStep pattern_step(ValueCursor cursor,PatternFacts facts) on cpu;
extern "C" TryStep try_step(LocalCursor cursor,TryFacts facts) on cpu;
extern "C" TryErrorStep try_error_step(LocalCursor cursor,TryErrorFacts facts) on cpu;
extern "C" ReadStep read_step(ReadCursor cursor,ReadFacts facts) on cpu;
extern "C" ReadMemberStep read_member_step(LocalCursor cursor,ReadMemberFacts facts) on cpu;
extern "C" u64 read_field(SeekName name,u64 count,address context,cfn<SeekName,address,u64> field) on cpu requires nonzero(field);
extern "C" ReadIndexStep read_index_step(ReadIndexCursor cursor,ReadIndexFacts facts) on cpu;
extern "C" VariantBuildStep variant_build_step(LocalCursor cursor,VariantBuildFacts facts) on cpu;
extern "C" ReturnExprStep return_expr_step(LocalCursor cursor,SignatureNode source,ReturnExprFacts facts) on cpu;
extern "C" MemberStep member_step(LocalCursor cursor,MemberFacts facts) on cpu;
extern "C" OwnedIndexStep owned_index_step(LocalCursor cursor,OwnedIndexFacts facts) on cpu;
extern "C" SourceValueStep source_value_step(LocalCursor cursor,SignatureNode source,u32 present) on cpu;
extern "C" ReturnedValueStep returned_value_step(LocalCursor cursor,u32 continuing,u32 boolean) on cpu;
extern "C" ShortCircuitPlan short_circuit_plan(SeekName operation) on cpu;
extern "C" SourcePlaceStep source_place_step(LocalCursor cursor,SignatureNode source,u32 present) on cpu;
extern "C" MemberPositionNeed member_position(u32 view) on cpu;
extern "C" NamePositionStep name_position_step(LocalCursor cursor,NamePositionFacts facts) on cpu;
extern "C" IndexPositionStep index_position_step(LocalCursor cursor,SignatureNode source,IndexPositionFacts facts) on cpu;
extern "C" u32 position_append(u64 binding,address context,cfn<PositionAppend,address> next) on cpu requires nonzero(next);
extern "C" ViewPositionStep view_position_step(LocalCursor cursor,ViewPositionFacts facts) on cpu;
extern "C" LexicalStep lexical_block_step(Cursor cursor,u64 count,u32 continuing) on cpu;
extern "C" SourceStatementStep source_statement_step(LocalCursor cursor,SignatureNode source,SourceStatementFacts facts) on cpu;
extern "C" ReadPlaceStep read_place_step(Cursor cursor,ReadPlaceFacts facts) on cpu;
extern "C" NameValueStep name_value_step(LocalCursor cursor,NameValueFacts facts) on cpu;
extern "C" u32 source_is_place(SignatureNode source,SourcePlaceQueryHost host) on cpu requires nonzero(host.binding);
extern "C" WritePlaceStep write_place_step(Cursor cursor,WritePlaceFacts facts) on cpu;
extern "C" WritableStorage writable_storage(u32 kind,u32 access,u32 current) on cpu;
extern "C" MutablePlaceStep mutable_place_step(MutablePlaceCursor cursor,MutablePlaceFacts facts) on cpu;
extern "C" UnsafeReadStep unsafe_read_step(LocalCursor cursor,StorageView source,Slice arguments,UnsafeReadFacts facts) on cpu;
extern "C" UnsafeViewStep unsafe_view_step(LocalCursor cursor,UnsafeViewFacts facts) on cpu;
extern "C" MemberValueNeed member_value_need(u32 array,u32 view,address bytes,usize length) on cpu;
extern "C" RayQueryStep ray_query_step(LocalCursor cursor,StorageView source,Slice arguments,RayQueryFacts facts) on cpu;
extern "C" TextureArgumentStep texture_argument_step(Cursor cursor,SignatureNode source,TextureArgumentFacts facts) on cpu;
extern "C" TextureUseStep texture_use_step(inout u32 phase,TextureUse use_kind,u32 gpu,u32 in_function,
    usize count,TextureUseFacts facts) on cpu;
extern "C" u32 texture_store_row(u32 first,usize binding,address context,
    cfn<u32,address,usize> ensures memory(read) storage) on cpu requires nonzero(storage);
extern "C" PrefixOutput prefix_output(StorageView source,Slice arguments,usize count) on cpu;
extern "C" bool append_targets(usize target,usize count,u32 target_access,u32 count_access,bool initialized,bool single_u32) on cpu;
extern "C" AppendAdmission append_admission(bool views,bool overlaps,usize target,usize count,u32 word,
    address context,cfn<PositionAppend,address> next) on cpu requires nonzero(next);
extern "C" void append_fields(usize count,address context,cfn<void,address,usize> field) on cpu requires nonzero(field);
extern "C" ClearPrefixPlan clear_prefix_plan(usize target,usize count,u32 target_access,u32 count_access,bool single,u32 word) on cpu;
extern "C" AtomicOrder atomic_argument_order(StorageView source,Slice arguments,usize index) on cpu;
extern "C" OrdinalStep ordinal_step(LocalCursor cursor,StorageView source,Slice arguments,OrdinalFacts facts) on cpu;
extern "C" RecordConstructStep record_construct_step(Cursor cursor,RecordConstructFacts facts) on cpu;
extern "C" AggregateResult pack_aggregate(AggregateInput input,address context,AggregateHost host)
    on cpu requires nonzero(host.field) requires nonzero(host.append);
extern "C" u32 dataset_layout(u64 count,address context,cfn<u32,address,u64> part) on cpu requires nonzero(part);
extern "C" DatasetProjection dataset_projection(SignatureNode source,DatasetProjectionUse usage,DatasetProjectionHost host) on cpu requires nonzero(host.root) requires nonzero(host.declared) requires nonzero(host.field) requires nonzero(host.select);
extern "C" u32 dataset_element_words(u32 base,u64 count,u32 access,u32 requested,address context,cfn<u32,address,u64> ensures memory(read) component,cfn<void,address,u32> append) on cpu requires nonzero(component) requires nonzero(append);
extern "C" StageRootRequest route_stage_root(SignatureNode source, address context, cfn<u32,address,StageRootQuery,Text> query)
    on cpu requires nonzero(query);
extern "C" StageDispatch advance_stage_sequence(inout u32 started, u32 returned, address context, StageSequenceHost host)
    on cpu requires nonzero(host.next) requires nonzero(host.begin) requires nonzero(host.outputs);
extern "C" StageControlRequest advance_stage_control(inout StageControlCursor cursor, StageSyntax syntax,
    inout StageControlFacts facts, address context, cfn<u32,address,StageControlAction,u32,u64,inout<StageControlFacts>> apply)
    on cpu requires nonzero(apply);
extern "C" void materialize_stage_roots(inout RootEnvironmentFacts facts, address context, cfn<void,address,RootEnvironmentNeed,u64,inout<RootEnvironmentFacts>> apply) on cpu requires nonzero(apply);
extern "C" ParallelPrepareStep advance_parallel_prepare(u32 resumed, SignatureNode source, inout ParallelPrepareFacts facts, address context, cfn<u32,address,ParallelPrepareStep,inout<ParallelPrepareFacts>> apply) on cpu requires nonzero(apply);
extern "C" void initialize_parallel_environment(inout ParallelInitializeFacts facts, address context, cfn<void,address,ParallelInitializeNeed,u64,u32,inout<ParallelInitializeFacts>> apply) on cpu requires nonzero(apply);
extern "C" void produce_parallel_output(inout ParallelOutputFacts facts, address context, cfn<void,address,ParallelOutputNeed,u64,inout<ParallelOutputFacts>> apply) on cpu requires nonzero(apply);
extern "C" void publish_parallel_effects(inout ParallelEffectsFacts facts, address context, cfn<void,address,ParallelEffectsNeed,u64,inout<ParallelEffectsFacts>> apply) on cpu requires nonzero(apply);
extern "C" u32 stage_initialized(u32 known, u32 count, usize binding, u32 word,
    DomainOutputs outputs, address context, cfn<u32,address,usize,usize> length) on cpu
    requires nonzero(outputs.read) requires nonzero(length);
extern "C" void initialize_application_outputs(DomainOutputs outputs, ApplicationInitializationHost host) on cpu
    requires nonzero(outputs.read) requires nonzero(host.target)
    requires nonzero(host.length) requires nonzero(host.insert);
extern "C" void promote_stage_roots(inout PromoteStageFacts facts, address context, cfn<void,address,PromoteStageNeed,u64,inout<PromoteStageFacts>> apply) on cpu requires nonzero(apply);
extern "C" void publish_parallel_initialization(inout StageWriteInitFacts facts, address context, cfn<void,address,StageWriteInitNeed,u64,inout<StageWriteInitFacts>> apply) on cpu requires nonzero(apply);
extern "C" void publish_collective_initialization(inout CollectiveInitFacts facts, address context, cfn<void,address,CollectiveInitStep,u64,inout<CollectiveInitFacts>> apply) on cpu requires nonzero(apply);
extern "C" ParallelBuildNeed advance_parallel_build(inout u32 phase, inout ParallelBuildFacts facts, address context, cfn<u32,address,ParallelBuildNeed,u32,inout<ParallelBuildFacts>> apply) on cpu requires nonzero(apply);
extern "C" void publish_parallel_stage(read ParallelBuildFacts facts, address context, cfn<void,address,ParallelBuildNeed> apply) on cpu requires nonzero(apply);
extern "C" ParallelAccessResult parallel_access(address context,ParallelAccessHost host) on cpu
 requires nonzero(host.next_append) requires nonzero(host.has_reads) requires nonzero(host.next_binding)
 requires nonzero(host.next_region_read) requires nonzero(host.next_region_write);
extern "C" u32 produce_parallel_relations(u64 count, address context, cfn<u32,address> apply) on cpu requires nonzero(apply);
extern "C" StageExpressionNeed advance_stage_expression(inout StageExpressionState state, SignatureNode source,
    address context, cfn<u32,address,StageExpressionAction,StageExpressionSyntax,CollectiveOperator> apply)
    on cpu requires nonzero(apply);
extern "C" ValueKernelSource value_kernel_source(SignatureNode source) on cpu;
extern "C" u32 value_kernel_signature(SignatureNode declaration,u32 invocation,u64 parameters,u64 captures) on cpu;
extern "C" ValueKernelStep advance_value_kernel(inout ValueCursor cursor, inout ValueKernelFacts facts,
    address context, cfn<u32,address,ValueKernelStep,inout<ValueKernelFacts>> apply) on cpu requires nonzero(apply);
extern "C" CollectiveFieldSyntax collective_field_syntax(SignatureNode source) on cpu;
extern "C" u32 collective_project(SignatureNode source,address context,CollectiveProjectionHost host) on cpu requires nonzero(host.root) requires nonzero(host.field);
extern "C" CollectivePrefixInput collective_prefix_input(SignatureNode source) on cpu;
extern "C" u32 collective_read_access(u32 access,u64 components,address context,cfn<u32,address,u64> initialized) on cpu requires nonzero(initialized);
extern "C" NumericStep advance_numeric(ValueKind kind, CollectiveOperator operation, inout LocalCursor cursor, inout NumericFacts facts,
    address context, cfn<u32,address,NumericStep,inout<NumericFacts>> apply) on cpu requires nonzero(apply);
extern "C" void collective_write_fields(address type,address context,u32 base,u64 count,cfn<CollectiveComponent,address,u64> component,cfn<void,address,u32,u32> write) on cpu requires nonzero(component) requires nonzero(write);
extern "C" void collective_write_count(address context,u32 word,cfn<void,address,u32,u32> write) on cpu requires nonzero(write);
extern "C" CollectiveReads collective_reads(u64 source,u32 second_present,u64 second,u32 third_present,u64 third) on cpu;
extern "C" RecordStep advance_record(RecordKind kind, StorageView source, Slice arguments, inout RecordCursor cursor, inout RecordFacts facts,
    address context, cfn<u32,address,RecordStep,inout<RecordFacts>> apply) on cpu requires nonzero(apply);
extern "C" void record_sort_components(address type,address keys,u32 word,u32 order,u64 count,cfn<RecordComponent,address,u64> component,cfn<void,address,u32,u32,u32> push) on cpu requires nonzero(component) requires nonzero(push);
extern "C" CustomStep advance_custom_collection(ValueKind kind, u32 map, inout LocalCursor cursor, inout CustomFacts facts,
    address context, cfn<u32,address,CustomStep,inout<CustomFacts>> apply) on cpu requires nonzero(apply);
extern "C" TileInputStep tile_input_step(TileCursor cursor,StorageView source,Slice body,TileInputFacts facts) on cpu;
extern "C" u64 tile_find_input(u64 count,u64 binding,u32 word,address context,cfn<TileCandidate,address,u64> candidate,cfn<u32,address,u64> same_type) on cpu requires nonzero(candidate) requires nonzero(same_type);
extern "C" TileWidthStep tile_width_step(LocalCursor cursor,TileWidthFacts facts) on cpu;
extern "C" TilePublishStep tile_publish_step(LocalCursor cursor,TilePublishFacts facts) on cpu;
extern "C" TileCollectiveStep tile_collective_step(CollectiveOperator operation,LocalCursor cursor,TileCollectiveFacts facts) on cpu;
extern "C" u32 tile_project(SignatureNode source,address context,TileProjectionHost host) on cpu requires nonzero(host.root) requires nonzero(host.member) requires nonzero(host.invalid);
extern "C" u32 tile_root(u32 function,u32 cooperative,u64 root,u64 depth) on cpu;
extern "C" u32 tile_barrier_allowed(u64 arguments,u32 root,u64 tiles) on cpu;
extern "C" TileLowerStep tile_lower_step(LocalCursor cursor,TileLowerFacts facts) on cpu;
extern "C" u32 tile_width_bound(TileRange range) on cpu;
extern "C" TileLanePlan tile_lane_plan(TileRange range) on cpu;
extern "C" u32 tile_index_minimum(u32 width,u32 count) on cpu requires nonzero(width);
extern "C" TilePlaceStep tile_place_step(LocalCursor cursor,TilePlaceFacts facts) on cpu;
extern "C" void recursive_ranges(address context,SeekName function,usize models,usize exits,RecursiveHost host) on cpu
 requires nonzero(host.model) requires nonzero(host.calls)
 requires nonzero(host.exit) requires nonzero(host.reg)
 requires nonzero(host.domains) requires nonzero(host.contains_domain)
 requires nonzero(host.origin) requires nonzero(host.same_origin)
 requires nonzero(host.apply) requires nonzero(host.mark_domain);
extern "C" void recursive_call(address state,RecursiveNativeCall call) on cpu;
extern "C" void recursive_domain(address state,usize component,RecursiveDomain domain) on cpu;
extern "C" void recursive_apply(address state,RecursiveValue value) on cpu;
extern "C" InitialLoopStart initial_loop_start(address nodes, Slice body, u32 resources, u32 repeated) on cpu;
extern "C" InitialLoopChoice initial_loop_writes(InitialLoopStart start, u32 repeated, usize count,
    address context, cfn<u32,address,usize,u32> classify) on cpu requires nonzero(classify);
extern "C" u32 initial_loop_progress(address context, LoopProgressHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.boolean_at) requires nonzero(host.payload);
extern "C" u32 loop_terminal_paths(address context,usize edges,LoopTerminalHost host) on cpu
    requires nonzero(host.bounded) requires nonzero(host.project);
extern "C" LoopElementExit loop_elements(address context,usize repeated,usize broken,u32 complete,u32 direct,LoopElementHost host) on cpu
    requires nonzero(host.seed_partial) requires nonzero(host.join_partial) requires nonzero(host.finish_partial)
    requires nonzero(host.add_natural) requires nonzero(host.finish_natural);
extern "C" void loop_natural_dataset(address context,usize edges,u32 written,u32 terminal,NaturalDatasetHost host) on cpu
    requires nonzero(host.terminal) requires nonzero(host.repeated)
    requires nonzero(host.publish_terminal) requires nonzero(host.publish_repeated);
extern "C" void loop_natural_scalar(address context,usize components,usize edges,NaturalScalarHost host) on cpu
    requires nonzero(host.header_identity) requires nonzero(host.header_write)
    requires nonzero(host.repeated) requires nonzero(host.publish);
extern "C" u32 loop_exit_join(address context,LoopExitInput input,LoopExitHost host) on cpu
    requires nonzero(host.terminal) requires nonzero(host.history) requires nonzero(host.reconcile)
    requires nonzero(host.close) requires nonzero(host.guards) requires nonzero(host.initialize)
    requires nonzero(host.adopt) requires nonzero(host.merge) requires nonzero(host.publish);
extern "C" void loop_entry_dataset(address context,usize index,u32 independent,u32 zero_valid,LoopEntryDatasetHost host) on cpu
    requires nonzero(host.independent) requires nonzero(host.root) requires nonzero(host.elements);
extern "C" LoopBackedgeNeed loop_backedge_next(address context,cfn<LoopBackedgeFacts,address> next) on cpu
    requires nonzero(next);
extern "C" void close_loop_sources(address context,usize inputs,usize edges,usize exits,LoopSourceHost host) on cpu
    requires nonzero(host.seed) requires nonzero(host.add_edge) requires nonzero(host.classify)
    requires nonzero(host.seal) requires nonzero(host.publish)
    requires nonzero(host.write_value) requires nonzero(host.write_resources);
extern "C" StageWrites write_numeric_stage(ValueOperation operation,u32 operator,StageReductionFields fields,StageCollectiveEnd end,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value) requires nonzero(end.move_head);
extern "C" StageWrites write_custom_stage(ValueOperation operation,usize target,StageCollectiveEnd end,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value) requires nonzero(end.move_head);
extern "C" StageWrites write_record_stage(RecordKind operation,usize source,usize target,StageCountField predicate,StageCountField count,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value);
extern "C" u8 tile_source_operation(address bytes,usize length) on cpu;
