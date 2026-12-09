module bootstrap.sparse_proof_columns;
import bootstrap.fact_key;

struct ProofColumnSpan { address records; usize width; };
struct ProofScalarRows { address records; usize stride; };
enum SparseProofColumn:u32 { Nonzero=0; Domains=1; };
struct SparseProofColumns {
    address owner;
    address ranges;
    ProofColumnSpan nonzero;
    ProofColumnSpan domains;
    address conditions;
};
address sparse_proof_domain(address columns,usize component) on cpu;
u32 sparse_proof_scalar(ProofScalarRows rows,usize component) on cpu;
extern "C" void bind_sparse_proof_domain(address columns,usize component,address domain,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow);
extern "C" void refine_sparse_proof_fact(address columns,usize component,u32 scalar,FactView fact,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow);

struct ProofDomainColumns { address range; address nonzero; address domains; };
void bind_proof_domain_columns(ProofDomainColumns columns,address domain) on cpu;
extern "C" void restrict_proof_range(address range,u64 lower,u64 upper) on cpu;
extern "C" void bound_proof_range(address range,u64 limit) on cpu;
extern "C" void extend_numeric_proof_domains(address destination,address source) on cpu;
