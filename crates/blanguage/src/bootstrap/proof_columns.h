module bootstrap.proof_columns;

struct ProofColumn { address rows; usize count; usize capacity; };
enum ProofColumnKind:u32 { Nonzero=0; Domains=1; };

extern "C" void proof_column_reserve(address owner, usize width, usize stride) on cpu requires nonzero(stride);
extern "C" address proof_column_tail(address owner, usize additional, usize stride) on cpu requires nonzero(stride);
extern "C" void proof_column_commit(address owner, usize additional) on cpu;
void proof_column_release_storage(address owner) on cpu;

extern "C" address proof_column_resize(address owner, ProofColumnKind kind, usize width) on cpu;
extern "C" void proof_column_push(address owner, ProofColumnKind kind, address source) on cpu;
extern "C" void proof_column_copy(address source, address output, ProofColumnKind kind) on cpu;
extern "C" void proof_column_repeat(address output, ProofColumnKind kind, address source, usize width) on cpu;
extern "C" void proof_column_clear(address owner, ProofColumnKind kind) on cpu;
