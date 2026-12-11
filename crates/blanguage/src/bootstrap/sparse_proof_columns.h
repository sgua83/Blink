module bootstrap.sparse_proof_columns;
import bootstrap.fact_key;

struct ProofScalarRows { address records; usize stride; };
address sparse_proof_domain(address proof,usize component) on cpu;
u32 sparse_proof_scalar(ProofScalarRows rows,usize component) on cpu;
extern "C" void bind_sparse_proof_domain(address proof,usize component,address domain) on cpu;
extern "C" void refine_sparse_proof_fact(address proof,usize component,u32 scalar,FactView fact) on cpu;
extern "C" void refine_sparse_proof_fact_key(address proof,usize component,u32 scalar,address fact) on cpu;

struct ProofDomainColumns { address range; address nonzero; address domains; };
void bind_proof_domain_columns(ProofDomainColumns columns,address domain) on cpu;
extern "C" void restrict_proof_range(address range,u64 lower,u64 upper) on cpu;
extern "C" void bound_proof_range(address range,u64 limit) on cpu;
extern "C" void extend_numeric_proof_domains(address destination,address source) on cpu;
