module bootstrap.call_arguments;
import bootstrap.borrow_storage;
import bootstrap.ast_storage;
import bootstrap.signatures;
import codec.ir_dataflow;
import bootstrap.ordered_tree;
import bootstrap.call_arguments_types;
import bootstrap.call_arguments_inputs;
import bootstrap.call_arguments_address;
import bootstrap.call_arguments_borrows;
import bootstrap.call_arguments_reach;
import bootstrap.call_arguments_memory;

extern "C" SourceNeed lower_source(inout SourcePhase phase, Parameter parameter,SignatureNode source,SourceFacts facts,address context,
    cfn<u32,address,SourceAction> apply) on cpu
    requires nonzero(apply);
extern "C" BuildNeed build_arguments(inout BuildCursor cursor, u64 count, u64 parameters, u32 lowered,
    address context, BuildHost host) on cpu
    requires nonzero(host.before) requires nonzero(host.append) requires nonzero(host.declares_output)
    requires nonzero(host.apply) requires nonzero(host.held_count) requires nonzero(host.held);
extern "C" u32 retain_arguments(inout u32 collected, u64 count, address context, RetainHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.access) requires nonzero(host.apply) requires nonzero(host.next);
extern "C" CheckNeed check_arguments(inout CheckCursor cursor, u64 count, address context, CheckHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.apply);
extern "C" Optional<Text> read_input_root(SignatureNode source) on cpu;
extern "C" ReadInputStep read_input_step(Phase cursor,ReadInputFacts facts) on cpu;
extern "C" MutableInputStep mutable_input_step(Phase cursor,MutableInputFacts facts) on cpu;
extern "C" MutableValueStep mutable_value_step(Phase cursor,u32 kind) on cpu;
extern "C" OwnedInputStep owned_input_step(Phase cursor,OwnedInputFacts facts) on cpu;
extern "C" CallReferencePlan plan_call_reference(ReferenceKind kind,ReferenceKind base,u32 atomic,CallAccess access) on cpu;
extern "C" CCallRequest invoke_c_call(inout CCallCursor cursor,CCallInput input,u32 declared,CCallHost host) on cpu
    requires nonzero(host.begin) requires nonzero(host.inspect) requires nonzero(host.hold)
    requires nonzero(host.materialize) requires nonzero(host.append_value) requires nonzero(host.append_reference)
    requires nonzero(host.code.reg) requires nonzero(host.code.emit) requires nonzero(host.take_call)
    requires nonzero(host.result_count) requires nonzero(host.result_scalar)
    requires nonzero(host.result_register) requires nonzero(host.returned)
    requires nonzero(host.take_output) requires nonzero(host.all_guards) requires nonzero(host.forget)
    requires nonzero(host.initialize);
extern "C" NativeReferenceForm plan_native_reference(u32 layout,u32 components) on cpu;
extern "C" ContiguousForm plan_contiguous(u32 symbolic,u64 components) on cpu;
extern "C" u32 physical_contiguous(u32 first,u32 alignment,u64 count,address context,cfn<ReferenceOffset,address> next) on cpu
 requires nonzero(alignment) requires nonzero(next);
extern "C" FunctionValueStep function_value_step(Phase cursor,FunctionValueFacts facts) on cpu;
extern "C" TakeAddressStep take_address_step(Phase cursor,TakeAddressFacts facts) on cpu;
extern "C" u32 walk_address_sources(u32 unavailable, AddressSourceWalk walk, AddressSourceHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.projection);
extern "C" void normalize_address_origin(u32 derived, u32 pending, OriginNormalizationHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.emit);
extern "C" OriginProjectionResult project_address_origin(usize selected, usize parent,
    u32 selected_writable, u32 parent_writable, OriginProjectionHost host) on cpu
    requires nonzero(host.selected) requires nonzero(host.parent_offset)
    requires nonzero(host.parent) requires nonzero(host.emit);
extern "C" u32 address_position_at(u32 word, usize parts, u32 stored, AddressPositionRoot root,
    AddressPositionHost host) on cpu requires nonzero(host.offset) requires nonzero(host.initialized)
    requires nonzero(host.emit) requires nonzero(host.next) requires nonzero(host.resolve)
    requires nonzero(host.same) requires nonzero(host.accept) requires nonzero(host.pending);
extern "C" ContentWriteCoverage classify_content_write(ContentStorageKind storage, u32 has_position,
    ContentWriteHost host) on cpu requires nonzero(host.same_index) requires nonzero(host.same_word)
    requires nonzero(host.same_position) requires nonzero(host.may_write);
extern "C" void borrowed_address_positions(usize fields, BorrowedPositionHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.remember) requires nonzero(host.compare)
    requires nonzero(host.forget) requires nonzero(host.publish);
extern "C" u32 address_layout_valid(AddressLayoutHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.validate);
extern "C" u32 query_address_origin(AddressOriginRoot root, AddressOriginQuery query, AddressOriginHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.follow)
    requires nonzero(host.symbolic_relation) requires nonzero(host.possible);
extern "C" void bind_address_origin(AddressOriginRoot root, AddressOriginBindingMode mode, AddressOriginBindingHost host) on cpu
    requires nonzero(host.parameter) requires nonzero(host.unresolved_parameter)
    requires nonzero(host.bind_borrow) requires nonzero(host.external)
    requires nonzero(host.clear_positions) requires nonzero(host.index) requires nonzero(host.unresolved_index);
extern "C" address bind_address_identity_values(address original,address output,
    AddressOriginBindingMode mode, AddressIdentityHost host) on cpu
    requires nonzero(host.bound_address) requires nonzero(host.sources);
extern "C" void bind_external_address_storage(AddressStorageHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.local) requires nonzero(host.emit);
extern "C" void join_address_identities(usize width, usize left, usize right, u32 conditional, AddressJoinHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.inspect) requires nonzero(host.emit);
extern "C" void join_borrow_components(usize width, u32 conditional, BorrowJoinHost host) on cpu
    requires nonzero(host.equal) requires nonzero(host.branch_paths) requires nonzero(host.restrict_left)
    requires nonzero(host.merge_right) requires nonzero(host.union_right);
extern "C" void map_call_borrows(BorrowCallCounts counts, BorrowCallHost host) on cpu
    requires nonzero(host.collect) requires nonzero(host.project)
    requires nonzero(host.restore) requires nonzero(host.map_source);
extern "C" void project_task_borrows(usize count, TaskBorrowProjection projection, u32 pending, TaskBorrowHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.emit) requires nonzero(host.emit_pending);
extern "C" void project_borrow_fields(BorrowFieldSpan fields, usize count, BorrowFieldKind kind, u32 pending, BorrowFieldHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.reserve) requires nonzero(host.emit) requires nonzero(host.emit_pending);
extern "C" void bind_call_borrow_source(CallSourceShape source, CallSourceHost host) on cpu
    requires nonzero(host.lookup) requires nonzero(host.borrow) requires nonzero(host.identity)
    requires nonzero(host.index) requires nonzero(host.task) requires nonzero(host.finish);
extern "C" void bind_output_borrow_source(CallSourceShape source,address bindings,OutputSourceHost host) on cpu
    requires nonzero(host.identity) requires nonzero(host.rename) requires nonzero(host.child) requires nonzero(host.task);
extern "C" i32 compare_loop_borrow_key(address left,address right) on cpu;
extern "C" void copy_loop_borrow_key(address source,address output) on cpu;
extern "C" void union_selected_borrow_sources(BorrowEdgeGroup source,BorrowEdgeMerge host,
    BorrowSourceSelection selection) on cpu
    requires nonzero(source.stride)
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(selection.accept) requires nonzero(selection.destination);
extern "C" void merge_borrow_output(inout address remaining, ReadWritePaths paths,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized);
extern "C" void merge_evaluated_borrow_edges(BorrowEdgeGroup output,usize count,address expansions,usize expanded_count,
    address context,BorrowEdgeMerge host,cfn<EvaluatedBorrowEdge,address,usize,u32> evaluate,cfn<void,address,address> move_key,
    cfn<void,address> release_key) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(evaluate) requires nonzero(move_key) requires nonzero(release_key);
extern "C" void restrict_borrow_output(BorrowOutputShape output,address path,cfn<address,address,address> both) on cpu
    requires nonzero(both);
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
    requires nonzero(drop.calls) requires nonzero(drop.reads);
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
    requires nonzero(drop.calls) requires nonzero(drop.reads) requires nonzero(map);
extern "C" void replay_borrow_sources(BorrowEdgeGroup output,BorrowEdgeGroup source,address context,
    BorrowEdgeMerge host,cfn<void,address> drop,cfn<void,address,address,address,inout<OrderedTree>> read) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop) requires nonzero(read);
extern "C" void move_replayed_source_write(inout address remaining,ReadWritePaths paths,
    BorrowEdgeGroup output,address incoming,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop);
extern "C" void finish_replayed_source_history(inout address earlier,
    BorrowEdgeGroup initial,address writes,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(initial.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop);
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
    requires nonzero(drop.calls) requires nonzero(drop.reads);
extern "C" u32 query_borrow_reachability(BorrowOutputShape shape,BorrowInquiry inquiry,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf);
extern "C" u32 query_borrow_source(address source,BorrowInquiry inquiry,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf);
extern "C" BorrowVisibility classify_borrow_source(address source,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf);
extern "C" void bind_borrow_output(BorrowOutputShape shape,u32 rename_sources,BorrowOutputHost host) on cpu
    requires nonzero(host.collect) requires nonzero(host.project)
    requires nonzero(host.restore) requires nonzero(host.rename_source);
extern "C" AddressViolation validate_address_requirements(AddressRequirements required, AddressRequirementHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.valid_layout) requires nonzero(host.blink_storage)
    requires nonzero(host.writable) requires nonzero(host.initialized) requires nonzero(host.possible)
    requires nonzero(host.applies);
extern "C" u32 seed_memory_regions(RegionSeed seed, RegionSeedHost host) on cpu
    requires nonzero(host.part) requires nonzero(host.reserve) requires nonzero(host.emit);
extern "C" u32 project_memory_regions(address origin, usize parts, u32 parent_size, RegionSpan parent,
    RegionHost host) on cpu
    requires nonzero(host.part) requires nonzero(host.region) requires nonzero(host.emit) requires nonzero(host.finish);
extern "C" u8 region_written_bytes(RegionWriteFacts facts, u32 width) on cpu;
extern "C" u8 project_address_write_bytes(address position, u32 width, WriteProjectionHost host) on cpu
    requires nonzero(host.distinct_element) requires nonzero(host.position) requires nonzero(host.child)
    requires nonzero(host.regions) requires nonzero(host.region);
extern "C" u32 collect_memory_effect_sources(CallAccess request, EffectSourceHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible) requires nonzero(host.external)
    requires nonzero(host.record);
extern "C" OptionalMemoryAccess merge_external_memory_access(OptionalMemoryAccess left, OptionalMemoryAccess right) on cpu;
extern "C" OptionalMemoryAccess collect_ir_memory_sources(address known, OptionalMemoryAccess external, CallAccess request,
    IrMemorySourceHost host) on cpu requires nonzero(host.next) requires nonzero(host.external) requires nonzero(host.origin);
extern "C" OptionalMemoryAccess collect_closed_ir_memory(address known, usize count, OptionalMemoryAccess external,
    OptionalMemoryAccess incoming, address context, cfn<void,address,address,usize> origin) on cpu requires nonzero(origin);
extern "C" void append_ir_memory_aliases(address known, address aliases, usize count, CallAccess access,
    cfn<MemoryIrRow,address,usize,CallAccess> row) on cpu requires nonzero(row);
extern "C" void collect_memory_origin_aliases(MemoryAliasOrigin origin, MemoryAliasCollector collector, MemoryAliasOriginHost host) on cpu
    requires nonzero(collector.needed) requires nonzero(host.possible) requires nonzero(host.borrow);
extern "C" void collect_memory_borrow_aliases(MemoryAliasCollector collector, MemoryAliasBorrowHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.position);
extern "C" void project_memory_aliases(MemoryAliasOrigin origin, MemoryAliasOriginHost host, address context,
    cfn<u32,address,MemoryIrRow> needed, address output, cfn<void,address,MemoryIrRow> emit) on cpu
    requires nonzero(host.possible) requires nonzero(host.borrow) requires nonzero(needed) requires nonzero(emit);
extern "C" u32 contains_ir_memory_record(address known, usize count, MemoryIrRow sought) on cpu;
extern "C" void materialize_ir_memory(MemoryIrRows rows, MemoryIrOutput format, address output, MemoryIrRowsHost host) on cpu
    requires nonzero(host.local) requires nonzero(host.emit);
extern "C" void publish_ir_memory(codec.ir_dataflow::Span code, address context, MemoryIrHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.call) requires nonzero(host.pointer) requires nonzero(host.child);
extern "C" u32 same_position_resource(address left, address right, ResourceIdentityHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.equal);
extern "C" u32 memory_access_conflicts(CallAccess access, AccessConflictHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible) requires nonzero(host.held_count)
    requires nonzero(host.held) requires nonzero(host.descendant) requires nonzero(host.region_count)
    requires nonzero(host.region);
extern "C" void push_memory_effect_record(address records, usize width, address record) on cpu
    requires nonzero(width);
extern "C" void append_memory_effect_records(address records, address source, usize width) on cpu
    requires nonzero(width);
extern "C" void drop_memory_effect_records(address records, cfn<void,address,usize> release) on cpu
    requires nonzero(release);
extern "C" u8 memory_effect_bytes(MemoryEffectCoverage effect, MemoryEffectCoverageHost host) on cpu
    requires nonzero(host.access) requires nonzero(host.same_element) requires nonzero(host.project);
extern "C" u32 written_memory_value(WrittenValueFacts facts, WrittenValueHost host) on cpu
    requires nonzero(host.access) requires nonzero(host.project) requires nonzero(host.regions)
    requires nonzero(host.region) requires nonzero(host.retain) requires nonzero(host.merge);
extern "C" u32 address_tail(address context,u64 count,u32 size,u32 first,AddressTailHost host) on cpu
 requires nonzero(host.offset) requires nonzero(host.append);
extern "C" ExternalPositionStep external_position_step(Phase cursor,ExternalPositionFacts facts) on cpu;
extern "C" u32 data_external_sources(u32 pending,address context,cfn<u32,address> next) on cpu requires nonzero(next);
extern "C" void lower_call_dataset_writes(address context, usize arguments, DatasetWriteHost host) on cpu
    requires nonzero(host.select) requires nonzero(host.next) requires nonzero(host.field)
    requires nonzero(host.offset) requires nonzero(host.emit);
