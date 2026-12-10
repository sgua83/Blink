module bootstrap.prefix_facts_capture;
import codec.scalar_ranges;
import codec.builtin_type;
import codec.type_layout;
import bootstrap.type_layout;
import bootstrap.call_arguments_types;
import bootstrap.sparse_proof_columns;
import bootstrap.common_facts;
import bootstrap.proof_origins;
import bootstrap.proof_columns;
import bootstrap.element_proofs;
import bootstrap.prefix_facts_types;

struct CapturedLengthPair { usize first; usize second; };
struct CapturedLengthHost {
    cfn<u32,address,usize,usize> same;
    cfn<void,address,CapturedLengthPair> emit;
};
void impl_collect_captured_lengths(address context, usize count, CapturedLengthHost host) on cpu
    requires nonzero(host.same) requires nonzero(host.emit);
u32 impl_capture_elements_from(CallAccess access) on cpu;
struct CapturedElementLayout {
    address root;
    address projected;
    usize width;
    usize binding;
    usize targets;
    u32 base;
};
void impl_collect_captured_elements(CapturedElementLayout layout, address model, address context,
    address output, cfn<ElementContractField,address,usize> field,
    cfn<address,address,usize,address> observe, cfn<u32,address,usize,usize,u64,u32> index_known,
    cfn<void,address,ElementContractFact> emit) on cpu
    requires nonzero(field) requires nonzero(observe)
    requires nonzero(index_known) requires nonzero(emit);
struct CapturedUniformRangeInput { u64 mask; u64 zero; u32 nonzero; };
void impl_capture_uniform_range(CapturedUniformRangeInput input, RangeInput observed, address output,
    cfn<void,address,BitRange> append) on cpu requires nonzero(observed.get) requires nonzero(append);
void impl_apply_scope_proof(ProofScalarRows scalars,usize width,address facts,address proof) on cpu;
