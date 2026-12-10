module bootstrap.prefix_facts;

extern "C" BoundPrefix bind_prefix(Text data, Text count, Text counter_path, u32 requires_access,
    address context, BindHost host) on cpu
    requires nonzero(host.buffer) requires nonzero(host.counter_type)
    requires nonzero(host.paths.fields.types.inspect) requires nonzero(host.paths.fields.part)
    requires nonzero(host.paths.entry) { return impl_bind_prefix(data, count, counter_path, requires_access, context, host); }
extern "C" CallPrefix bind_call_prefix(Text domain, Text count, Text field, address context, CallPrefixHost host) on cpu
    requires nonzero(host.layout) requires nonzero(host.component_offset)
    requires nonzero(host.materialize) requires nonzero(host.counter_type)
    requires nonzero(host.members.inspect) requires nonzero(host.members.entry) { return impl_bind_call_prefix(domain, count, field, context, host); }
extern "C" address push_scope(address parent, u64 outputs, address rows, u64 count,
    cfn<PrefixRow,address,u64> read_row) on cpu requires nonzero(read_row) { return impl_push_scope(parent, outputs, rows, count, read_row); }
extern "C" address pop_scope(address scope) on cpu { return impl_pop_scope(scope); }
extern "C" void release_scopes(address scope) on cpu { impl_release_scopes(scope); }
extern "C" void grant(address scope, PrefixRow row) on cpu { impl_grant(scope, row); }
extern "C" void invalidate(address scope, u64 binding, u32 start, u32 end) on cpu { impl_invalidate(scope, binding, start, end); }
extern "C" u64 outputs_start(address scope) on cpu { return impl_outputs_start(scope); }
extern "C" u32 holds(address scope, PrefixRow required, u32 domain_bytes) on cpu { return impl_holds(scope, required, domain_bytes); }
extern "C" void collect_relations(address scope, address output, cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(emit) { impl_collect_relations(scope, output, emit); }
extern "C" u32 covers_application(address known, address required, address path, CoverageHost host) on cpu
    requires nonzero(host.borrow_edges) requires nonzero(host.source) requires nonzero(host.same_source)
    requires nonzero(host.input_order) requires nonzero(host.call_order)
    requires nonzero(host.implied) { return impl_covers_application(known, required, path, host); }
extern "C" u32 proves_domain(address scope, address rows, u64 count, cfn<PrefixRow,address,u64> read_row,
    PrefixRow required, u32 domain_bytes, address writes, usize write_count) on cpu
    requires nonzero(read_row) { return impl_proves_domain(scope, rows, count, read_row, required, domain_bytes, writes, write_count); }
extern "C" void join_prefix_fields(PrefixFieldTree left, PrefixFieldTree right, address output, address choice,
    cfn<void,address,u32,address,address,address> emit) on cpu requires nonzero(emit) { impl_join_prefix_fields(left, right, output, choice, emit); }
extern "C" void common_prefix_borrow(BorrowOutputShape output, BorrowOutputShape left, BorrowOutputShape right,
    BorrowOutputKey sources, BorrowOutputKey inputs, BorrowOutputKey calls, cfn<u32,address> possible) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride) requires nonzero(output.calls.stride)
    requires nonzero(sources.compare) requires nonzero(inputs.compare) requires nonzero(calls.compare)
    requires nonzero(sources.key) requires nonzero(inputs.key) requires nonzero(calls.key)
    requires nonzero(possible) { impl_common_prefix_borrow(output, left, right, sources, inputs, calls, possible); }
extern "C" void collect_captured_prefixes(address context, usize count, address output,
    cfn<void,address,PrefixRow> emit, CapturedHost host) on cpu
    requires nonzero(emit) requires nonzero(host.capture) requires nonzero(host.type_layout)
    requires nonzero(host.field) requires nonzero(host.counter_type)
    requires nonzero(host.project) { impl_collect_captured_prefixes(context, count, output, emit, host); }
extern "C" void collect_captured_region(address context, address resource, address path, CapturedVisit visit,
    CapturedHost host, CoverageHost coverage) on cpu
    requires nonzero(host.type_layout) requires nonzero(host.field) requires nonzero(host.project)
    requires nonzero(coverage.borrow_edges) requires nonzero(coverage.source) requires nonzero(coverage.same_source)
    requires nonzero(coverage.input_order) requires nonzero(coverage.call_order)
    requires nonzero(coverage.implied) { impl_collect_captured_region(context, resource, path, visit, host, coverage); }
extern "C" void group_prefix_publications(address rows, usize count, usize bindings,
    cfn<PrefixRow,address,u64> read_row, address context,
    cfn<PrefixPublicationBatch,address,u64> begin, cfn<void,address,u64,u32> emit) on cpu
    requires nonzero(read_row) requires nonzero(begin) requires nonzero(emit) { impl_group_prefix_publications(rows, count, bindings, read_row, context, begin, emit); }
extern "C" PrefixDeclarationProblem select_prefix_declarations(address rows, u64 count, PrefixDeclarationMode mode,
    address binding, address layouts, address scope, address relations, address bound, PrefixDeclarationHost host) on cpu
    requires nonzero(host.bind.buffer) requires nonzero(host.bind.counter_type)
    requires nonzero(host.bind.paths.fields.types.inspect) requires nonzero(host.bind.paths.fields.part)
    requires nonzero(host.bind.paths.entry)
    requires nonzero(host.read) requires nonzero(host.bytes) requires nonzero(host.emit) requires nonzero(host.emit_bound) { return impl_select_prefix_declarations(rows, count, mode, binding, layouts, scope, relations, bound, host); }
extern "C" PrefixDeclarationProblem prove_bound_prefixes(address rows, u64 count, address layouts, address scope,
    address output, cfn<PrefixRow,address,u64> read_row, cfn<u32,address,u64> bytes,
    cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(read_row) requires nonzero(bytes) requires nonzero(emit) { return impl_prove_bound_prefixes(rows, count, layouts, scope, output, read_row, bytes, emit); }
extern "C" ElementDeclaration bind_element_declaration(address rows, u64 count, u64 first,
    address context, ElementDeclarationHost host) on cpu
    requires nonzero(host.read) requires nonzero(host.dataset) requires nonzero(host.member)
    requires nonzero(host.selected) requires nonzero(host.component_u32) { return impl_bind_element_declaration(rows, count, first, context, host); }
extern "C" u64 order_element_requirements(address facts,u64 count,
    cfn<bool,address,address,address> before,cfn<void,address,u64,u64> swap) on cpu
    requires nonzero(before) requires nonzero(swap) { return impl_order_element_requirements(facts, count, before, swap); }
extern "C" void assume_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range) { impl_assume_element_contracts(proofs, required, count, input); }
extern "C" u32 prove_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input,cfn<u32,address,usize,usize> same_length) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range) requires nonzero(same_length) { return impl_prove_element_contracts(proofs, required, count, input, same_length); }
extern "C" void emit_element_contracts(address proof,usize binding,ElementContractBuffer layout,u32 indices,
    cfn<ElementContractField,address,usize> field,u32 filtered,address writes,usize write_count,
    address output,cfn<void,address,ElementContractFact> emit) on cpu
    requires nonzero(field) requires nonzero(emit) { impl_emit_element_contracts(proof, binding, layout, indices, field, filtered, writes, write_count, output, emit); }
extern "C" u32 proof_element_covers(address proof,usize component,address scalar,BitPattern known,RangeInput required) on cpu
    requires nonzero(required.get) { return impl_proof_element_covers(proof, component, scalar, known, required); }
extern "C" ElementProofView proof_record_element(address proof,usize component,address full) on cpu { return impl_proof_record_element(proof, component, full); }
extern "C" void proof_record_mark_nonzero(address proof,usize component) on cpu { impl_proof_record_mark_nonzero(proof, component); }
extern "C" void restrict_element_proof(address proof,usize component,RangeInput requirement) on cpu
    requires nonzero(requirement.get) { impl_restrict_element_proof(proof, component, requirement); }
extern "C" ApplicationElementStep next_application_element_requirement(address requirements,usize count,usize start,
    address data,cfn<ApplicationElementSource,address,usize> source,
    cfn<ElementContractField,address,usize> field,cfn<ElementContractFact,address,usize> requirement) on cpu
    requires nonzero(source) requires nonzero(field) requires nonzero(requirement) { return impl_next_application_element_requirement(requirements, count, start, data, source, field, requirement); }
extern "C" u32 prove_application_element(address requirements,usize at,address proof,
    cfn<ElementContractFact,address,usize> requirement,cfn<BitRange,address,usize> range,
    address context,cfn<u32,address,usize> index) on cpu
    requires nonzero(requirement) requires nonzero(range) requires nonzero(index) { return impl_prove_application_element(requirements, at, proof, requirement, range, context, index); }
extern "C" void proof_element_ranges(address proof,usize component,address scalar,address output) on cpu { impl_proof_element_ranges(proof, component, scalar, output); }
extern "C" BitRange proof_element_hull(address proof,usize component,address scalar) on cpu { return impl_proof_element_hull(proof, component, scalar); }
extern "C" void project_element_domains(address proof,usize component,address original,
    ElementProjectionHost host) on cpu requires nonzero(host.target) { impl_project_element_domains(proof, component, original, host); }
extern "C" void project_element_facts(address output,address source_proof,address components,
    usize count,usize width,ElementProjectionHost host) on cpu requires nonzero(host.target) { impl_project_element_facts(output, source_proof, components, count, width, host); }
extern "C" void assign_proof_fields(address proof,address fresh,address components,usize count,usize width) on cpu { impl_assign_proof_fields(proof, fresh, components, count, width); }
extern "C" void forget_proof_fields(address proof,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) { impl_forget_proof_fields(proof, components, count, width, host); }
extern "C" void select_proof_fields(address output,address source,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy) { impl_select_proof_fields(output, source, components, count, width, host); }
extern "C" void write_element_proof(PrefixFieldTree proofs,usize binding,ElementWriteSpan write,
    address layout,usize width,address fresh,cfn<ElementComponentSpan,address,usize> field,
    ProofStorageRows host) on cpu requires nonzero(proofs.stride) requires nonzero(field)
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) { impl_write_element_proof(proofs, binding, write, layout, width, fresh, field, host); }
extern "C" void copy_selected_proof_fields(address proof,address source,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy) { impl_copy_selected_proof_fields(proof, source, components, count, width, host); }
extern "C" void move_proof_fields(address proof,address fresh,address components,usize count,usize width,
    u32 same_indices,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) { impl_move_proof_fields(proof, fresh, components, count, width, same_indices, host); }
extern "C" void conjoin_proof_fields(address proof,address source,usize width) on cpu { impl_conjoin_proof_fields(proof, source, width); }
extern "C" void share_proof_length(address proof,address source) on cpu { impl_share_proof_length(proof, source); }
extern "C" void collect_captured_lengths(address context, usize count, CapturedLengthHost host) on cpu
    requires nonzero(host.same) requires nonzero(host.emit) { impl_collect_captured_lengths(context, count, host); }
extern "C" u32 capture_elements_from(CallAccess access) on cpu { return impl_capture_elements_from(access); }
extern "C" void collect_captured_elements(CapturedElementLayout layout, address model, address context,
    address output, cfn<ElementContractField,address,usize> field,
    cfn<address,address,usize,address> observe, cfn<u32,address,usize,usize,u64,u32> index_known,
    cfn<void,address,ElementContractFact> emit) on cpu
    requires nonzero(field) requires nonzero(observe)
    requires nonzero(index_known) requires nonzero(emit) { impl_collect_captured_elements(layout, model, context, output, field, observe, index_known, emit); }
extern "C" void capture_uniform_range(CapturedUniformRangeInput input, RangeInput observed, address output,
    cfn<void,address,BitRange> append) on cpu requires nonzero(observed.get) requires nonzero(append) { impl_capture_uniform_range(input, observed, output, append); }
extern "C" u32 known_index(address domains, address target, u32 minimum, address context, KnownIndexHost host)
    on cpu requires nonzero(host.same_length) requires nonzero(host.upper) requires nonzero(host.next_length) { return impl_known_index(domains, target, minimum, context, host); }
extern "C" u32 scoped_index(ScopedIndexInput input, address environment, cfn<u32,address,address> overlaps)
    on cpu requires nonzero(overlaps) { return impl_scoped_index(input, environment, overlaps); }
extern "C" u32 resource_length_lower(address target, ResourceLengthMode mode, u32 initial, address selected,
    address sources, usize source_count, address context, cfn<void,address,address,usize> emit) on cpu
    requires nonzero(emit) { return impl_resource_length_lower(target, mode, initial, selected, sources, source_count, context, emit); }
extern "C" u32 resource_length_upper(address target, u32 initial, address sources, usize source_count,
    address context, cfn<u32,address,address,usize> measure) on cpu
    requires nonzero(measure) { return impl_resource_length_upper(target, initial, sources, source_count, context, measure); }
extern "C" void apply_scope_proof(ProofScalarRows scalars,usize width,address facts,address proof) on cpu { impl_apply_scope_proof(scalars, width, facts, proof); }
