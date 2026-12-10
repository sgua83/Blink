module bootstrap.prefix_facts;
import codec.scalar_ranges;
import codec.builtin_type;
import codec.type_layout;
import bootstrap.type_layout;
import bootstrap.call_arguments_types;
import bootstrap.borrow_storage;
import bootstrap.sparse_proof_columns;
import bootstrap.common_facts;
import bootstrap.proof_origins;
import bootstrap.proof_columns;
import bootstrap.element_proofs;
import bootstrap.prefix_facts_types;
import bootstrap.prefix_facts_scopes;
import bootstrap.prefix_facts_elements;
import bootstrap.prefix_facts_fields;
import bootstrap.prefix_facts_capture;

extern "C" BoundPrefix bind_prefix(Text data, Text count, Text counter_path, u32 requires_access,
    address context, BindHost host) on cpu
    requires nonzero(host.buffer) requires nonzero(host.counter_type)
    requires nonzero(host.paths.fields.types.inspect) requires nonzero(host.paths.fields.part)
    requires nonzero(host.paths.entry);
extern "C" CallPrefix bind_call_prefix(Text domain, Text count, Text field, address context, CallPrefixHost host) on cpu
    requires nonzero(host.layout) requires nonzero(host.component_offset)
    requires nonzero(host.materialize) requires nonzero(host.counter_type)
    requires nonzero(host.members.inspect) requires nonzero(host.members.entry);
extern "C" address push_scope(address parent, u64 outputs, address rows, u64 count,
    cfn<PrefixRow,address,u64> read_row) on cpu requires nonzero(read_row);
extern "C" address pop_scope(address scope) on cpu;
extern "C" void release_scopes(address scope) on cpu;
extern "C" void grant(address scope, PrefixRow row) on cpu;
extern "C" void invalidate(address scope, u64 binding, u32 start, u32 end) on cpu;
extern "C" u64 outputs_start(address scope) on cpu;
extern "C" u32 holds(address scope, PrefixRow required, u32 domain_bytes) on cpu;
extern "C" void collect_relations(address scope, address output, cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(emit);
extern "C" u32 covers_application(address known, address required, address path, CoverageHost host) on cpu
    requires nonzero(host.borrow_edges) requires nonzero(host.source) requires nonzero(host.same_source)
    requires nonzero(host.input_order) requires nonzero(host.call_order)
    requires nonzero(host.implied);
extern "C" u32 proves_domain(address scope, address rows, u64 count, cfn<PrefixRow,address,u64> read_row,
    PrefixRow required, u32 domain_bytes, address writes, usize write_count) on cpu
    requires nonzero(read_row);
extern "C" void join_prefix_fields(PrefixFieldTree left, PrefixFieldTree right, address output, address choice,
    cfn<void,address,u32,address,address,address> emit) on cpu requires nonzero(emit);
extern "C" void common_prefix_borrow(BorrowOutputShape output, BorrowOutputShape left, BorrowOutputShape right,
    BorrowOutputKey sources, BorrowOutputKey inputs, BorrowOutputKey calls, cfn<u32,address> possible) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride) requires nonzero(output.calls.stride)
    requires nonzero(sources.compare) requires nonzero(inputs.compare) requires nonzero(calls.compare)
    requires nonzero(sources.key) requires nonzero(inputs.key) requires nonzero(calls.key)
    requires nonzero(possible);
extern "C" void collect_captured_prefixes(address context, usize count, address output,
    cfn<void,address,PrefixRow> emit, CapturedHost host) on cpu
    requires nonzero(emit) requires nonzero(host.capture) requires nonzero(host.type_layout)
    requires nonzero(host.field) requires nonzero(host.counter_type) requires nonzero(host.project);
extern "C" void collect_captured_region(address context, address resource, address path, CapturedVisit visit,
    CapturedHost host, CoverageHost coverage) on cpu
    requires nonzero(host.type_layout) requires nonzero(host.field) requires nonzero(host.project)
    requires nonzero(coverage.borrow_edges) requires nonzero(coverage.source) requires nonzero(coverage.same_source)
    requires nonzero(coverage.input_order) requires nonzero(coverage.call_order)
    requires nonzero(coverage.implied);
extern "C" void group_prefix_publications(address rows, usize count, usize bindings,
    cfn<PrefixRow,address,u64> read_row, address context,
    cfn<PrefixPublicationBatch,address,u64> begin, cfn<void,address,u64,u32> emit) on cpu
    requires nonzero(read_row) requires nonzero(begin) requires nonzero(emit);
extern "C" PrefixDeclarationProblem select_prefix_declarations(address rows, u64 count, PrefixDeclarationMode mode,
    address binding, address layouts, address scope, address relations, address bound, PrefixDeclarationHost host) on cpu
    requires nonzero(host.bind.buffer) requires nonzero(host.bind.counter_type)
    requires nonzero(host.bind.paths.fields.types.inspect) requires nonzero(host.bind.paths.fields.part)
    requires nonzero(host.bind.paths.entry)
    requires nonzero(host.read) requires nonzero(host.bytes) requires nonzero(host.emit) requires nonzero(host.emit_bound);
extern "C" PrefixDeclarationProblem prove_bound_prefixes(address rows, u64 count, address layouts, address scope,
    address output, cfn<PrefixRow,address,u64> read_row, cfn<u32,address,u64> bytes,
    cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(read_row) requires nonzero(bytes) requires nonzero(emit);
extern "C" ElementDeclaration bind_element_declaration(address rows, u64 count, u64 first,
    address context, ElementDeclarationHost host) on cpu
    requires nonzero(host.read) requires nonzero(host.dataset) requires nonzero(host.member)
    requires nonzero(host.selected) requires nonzero(host.component_u32);
extern "C" u64 order_element_requirements(address facts,u64 count,
    cfn<bool,address,address,address> before,cfn<void,address,u64,u64> swap) on cpu
    requires nonzero(before) requires nonzero(swap);
extern "C" void assume_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range);
extern "C" u32 prove_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input,cfn<u32,address,usize,usize> same_length) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range) requires nonzero(same_length);
extern "C" void emit_element_contracts(address proof,usize binding,ElementContractBuffer layout,u32 indices,
    cfn<ElementContractField,address,usize> field,u32 filtered,address writes,usize write_count,
    address output,cfn<void,address,ElementContractFact> emit) on cpu
    requires nonzero(field) requires nonzero(emit);
extern "C" u32 proof_element_covers(address proof,usize component,address scalar,BitPattern known,RangeInput required) on cpu
    requires nonzero(required.get);
extern "C" ElementProofView proof_record_element(address proof,usize component,address full) on cpu;
extern "C" void proof_record_mark_nonzero(address proof,usize component) on cpu;
extern "C" void restrict_element_proof(address proof,usize component,RangeInput requirement) on cpu
    requires nonzero(requirement.get);
extern "C" ApplicationElementStep next_application_element_requirement(address requirements,usize count,usize start,
    address data,cfn<ApplicationElementSource,address,usize> source,
    cfn<ElementContractField,address,usize> field,cfn<ElementContractFact,address,usize> requirement) on cpu
    requires nonzero(source) requires nonzero(field) requires nonzero(requirement);
extern "C" u32 prove_application_element(address requirements,usize at,address proof,
    cfn<ElementContractFact,address,usize> requirement,cfn<BitRange,address,usize> range,
    address context,cfn<u32,address,usize> index) on cpu
    requires nonzero(requirement) requires nonzero(range) requires nonzero(index);
extern "C" void proof_element_ranges(address proof,usize component,address scalar,address output) on cpu;
extern "C" BitRange proof_element_hull(address proof,usize component,address scalar) on cpu;
extern "C" void project_element_domains(address proof,usize component,address original,
    ElementProjectionHost host) on cpu requires nonzero(host.target);
extern "C" void project_element_facts(address output,address source_proof,address components,
    usize count,usize width,ElementProjectionHost host) on cpu requires nonzero(host.target);
extern "C" void assign_proof_fields(address proof,address fresh,address components,usize count,usize width) on cpu;
extern "C" void forget_proof_fields(address proof,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop);
extern "C" void select_proof_fields(address output,address source,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy);
extern "C" void write_element_proof(PrefixFieldTree proofs,usize binding,ElementWriteSpan write,
    address layout,usize width,address fresh,cfn<ElementComponentSpan,address,usize> field,
    ProofStorageRows host) on cpu requires nonzero(proofs.stride) requires nonzero(field)
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop);
extern "C" void copy_selected_proof_fields(address proof,address source,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy);
extern "C" void move_proof_fields(address proof,address fresh,address components,usize count,usize width,
    u32 same_indices,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop);
extern "C" void conjoin_proof_fields(address proof,address source,usize width) on cpu;
extern "C" void share_proof_length(address proof,address source) on cpu;
extern "C" void collect_captured_lengths(address context, usize count, CapturedLengthHost host) on cpu
    requires nonzero(host.same) requires nonzero(host.emit);
extern "C" u32 capture_elements_from(CallAccess access) on cpu;
extern "C" void collect_captured_elements(CapturedElementLayout layout, address model, address context,
    address output, cfn<ElementContractField,address,usize> field,
    cfn<address,address,usize,address> observe, cfn<u32,address,usize,usize,u64,u32> index_known,
    cfn<void,address,ElementContractFact> emit) on cpu
    requires nonzero(field) requires nonzero(observe)
    requires nonzero(index_known) requires nonzero(emit);
extern "C" void capture_uniform_range(CapturedUniformRangeInput input, RangeInput observed, address output,
    cfn<void,address,BitRange> append) on cpu requires nonzero(observed.get) requires nonzero(append);
extern "C" u32 known_index(address domains, address target, u32 minimum, address context, KnownIndexHost host)
    on cpu requires nonzero(host.same_length) requires nonzero(host.upper) requires nonzero(host.next_length);
extern "C" u32 scoped_index(ScopedIndexInput input, address environment, address context, ScopedIndexHost host)
    on cpu requires nonzero(host.condition) requires nonzero(host.length) requires nonzero(host.overlaps);
extern "C" u32 resource_length_query(address target, ResourceLengthMode mode, u32 initial, address selected,
    address context, ResourceLengthHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.field) requires nonzero(host.measure) requires nonzero(host.emit);
extern "C" void apply_scope_proof(ProofScalarRows scalars,usize width,address origins,usize origin_count,
    address facts,address columns,cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu
    requires nonzero(grow);
