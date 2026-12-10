module bootstrap.call_domain;
import codec.scalar_ranges;
import bootstrap.fact_key;
import bootstrap.scalar_values;
import bootstrap.scalar_fold;

struct OriginSpan { address records; usize count; };

enum CallInputKind : u32 { Missing = 0; Proof = 1; Original = 2; };

struct CallInputBinding {
    address proof;
    CallInputKind kind;
};

struct CallLookupState {
    address context;
    cfn<CallInputBinding,address,address> lookup;
};

struct BoundInput {
    CallInputBinding binding;
    address original;
    address identity;
    u32 nonzero;
};

struct DomainProjectionOut {
    u32 has_domain;
    u32 has_ranges;
};

address proof_primary_identity(address proof) on cpu;
u32 proof_first_nonzero(address proof) on cpu;
address proof_first_domains(address proof) on cpu;
address proof_first_condition(address proof) on cpu;
RangeRecords proof_first_intervals(address proof, address full_slot) on cpu;
OriginSpan bound_origins(BoundInput input) on cpu;
BoundInput lookup_bound(CallLookupState state, address identity) on cpu requires nonzero(state.lookup);
bool has_bound(BoundInput input) on cpu;
address bound_proof(BoundInput input) on cpu;
u32 proof_boolean_constant(address proof) on cpu;
BitRange bound_range_hull(address proof, u64 mask, bool restricted) on cpu;
BitPattern call_common_bits(address proof, u8 from, u8 low, u8 extended, u8 to) on cpu;
extern "C" address map_identity_cb(address context, address identity) on cpu;
DomainProjectionOut project_computed_domain(address domain, CallLookupState state,
    address out_domain, address out_ranges, bool with_ranges) on cpu requires nonzero(state.lookup);
DomainProjectionOut project_call_domain(address domain, CallLookupState state,
    address out_domain, address out_ranges, bool with_ranges) on cpu requires nonzero(state.lookup);
extern "C" u32 bind_call_operand(address operand, address out_operand, CallLookupState state) on cpu requires nonzero(state.lookup);
extern "C" u32 bind_call_selector(address selector, address out_selector, CallLookupState state) on cpu requires nonzero(state.lookup);
