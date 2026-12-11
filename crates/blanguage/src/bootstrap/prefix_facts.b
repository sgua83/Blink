module bootstrap.prefix_facts;

extern "C" void common_prefix_borrow(BorrowOutputShape output, BorrowOutputShape left, BorrowOutputShape right,
    BorrowOutputKey sources, BorrowOutputKey inputs, BorrowOutputKey calls, cfn<u32,address> possible) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride) requires nonzero(output.calls.stride)
    requires nonzero(sources.compare) requires nonzero(inputs.compare) requires nonzero(calls.compare)
    requires nonzero(sources.key) requires nonzero(inputs.key) requires nonzero(calls.key)
    requires nonzero(possible) { impl_common_prefix_borrow(output, left, right, sources, inputs, calls, possible); }
extern "C" BitRange proof_element_hull(address proof,usize component,address scalar) on cpu { return impl_proof_element_hull(proof, component, scalar); }
extern "C" u32 capture_elements_from(CallAccess access) on cpu { return impl_capture_elements_from(access); }
extern "C" void capture_uniform_range(CapturedUniformRangeInput input, RangeInput observed, address output,
    cfn<void,address,BitRange> append) on cpu requires nonzero(observed.get) requires nonzero(append) { impl_capture_uniform_range(input, observed, output, append); }
extern "C" void apply_scope_proof(ProofScalarRows scalars,usize width,address facts,address proof) on cpu { impl_apply_scope_proof(scalars, width, facts, proof); }
