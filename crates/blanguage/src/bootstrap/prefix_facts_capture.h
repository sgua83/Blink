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
struct CapturedElementHost {
    cfn<ElementContractField,address,usize> field;
    cfn<address,address,usize,address> observe;
    cfn<u32,address,usize,usize,u64,u32> index_known;
    cfn<void,address,ElementContractFact> emit;
};
void impl_collect_captured_elements(CapturedElementLayout layout, address model, address context,
    address output, CapturedElementHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.observe)
    requires nonzero(host.index_known) requires nonzero(host.emit);
struct CapturedUniformRangeInput { u64 mask; u64 zero; u32 nonzero; };
void impl_capture_uniform_range(CapturedUniformRangeInput input, RangeInput observed, address output,
    cfn<void,address,BitRange> append) on cpu requires nonzero(observed.get) requires nonzero(append);
struct KnownIndexUpper { u64 value; u32 present; };
enum KnownIndexLength:u32 { Exhausted=0; Miss=1; Match=2; };
struct KnownIndexHost {
    cfn<u32,address,usize,usize> same_length;
    cfn<KnownIndexUpper,address> upper;
    cfn<KnownIndexLength,address> next_length;
};
u32 impl_known_index(address domains, address target, u32 minimum, address context, KnownIndexHost host)
    on cpu requires nonzero(host.same_length) requires nonzero(host.upper) requires nonzero(host.next_length);
struct ScopedIndexInput {
    address path;
    address identity;
    address domain;
    u32 limit;
    usize lengths;
};
struct ScopedIndexCases { address no; address yes; };
struct ScopedIndexOrigins { address identities; usize count; };
struct ScopedIndexHost {
    cfn<ScopedIndexCases,address,usize> condition;
    cfn<ScopedIndexOrigins,address,usize,address> length;
    cfn<u32,address,address> overlaps;
};
u32 impl_scoped_index(ScopedIndexInput input, address environment, address context, ScopedIndexHost host)
    on cpu requires nonzero(host.condition) requires nonzero(host.length) requires nonzero(host.overlaps);
enum ResourceLengthMode:u32 { LowerAndProofs=0; Lower=1; Upper=2; };
struct ResourceLengthSource { address proof; address layout; usize width; };
struct ResourceLengthField { u32 scalar; address domains; };
struct ResourceLengthHost {
    cfn<ResourceLengthSource,address> next;
    cfn<ResourceLengthField,ResourceLengthSource,usize> field;
    cfn<u32,address,address,usize> measure;
    cfn<void,address,address,usize> emit;
};
u32 impl_resource_length_query(address target, ResourceLengthMode mode, u32 initial, address selected,
    address context, ResourceLengthHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.field) requires nonzero(host.measure) requires nonzero(host.emit);
void impl_apply_scope_proof(ProofScalarRows scalars,usize width,address origins,usize origin_count,
    address facts,address columns,cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu
    requires nonzero(grow);
