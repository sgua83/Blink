module bootstrap.prefix_facts;
import codec.scalar_ranges;
import bootstrap.call_arguments_types;
import bootstrap.borrow_storage;
import bootstrap.sparse_proof_columns;
import bootstrap.prefix_facts_scopes;
import bootstrap.prefix_facts_elements;
import bootstrap.prefix_facts_capture;

extern "C" void common_prefix_borrow(BorrowOutputShape output, BorrowOutputShape left, BorrowOutputShape right,
    BorrowOutputKey sources, BorrowOutputKey inputs, BorrowOutputKey calls, cfn<u32,address> possible) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride) requires nonzero(output.calls.stride)
    requires nonzero(sources.compare) requires nonzero(inputs.compare) requires nonzero(calls.compare)
    requires nonzero(sources.key) requires nonzero(inputs.key) requires nonzero(calls.key)
    requires nonzero(possible);
extern "C" BitRange proof_element_hull(address proof,usize component,address scalar) on cpu;
extern "C" u32 capture_elements_from(CallAccess access) on cpu;
extern "C" void capture_uniform_range(CapturedUniformRangeInput input, RangeInput observed, address output,
    cfn<void,address,BitRange> append) on cpu requires nonzero(observed.get) requires nonzero(append);
extern "C" void apply_scope_proof(ProofScalarRows scalars,usize width,address facts,address proof) on cpu;
