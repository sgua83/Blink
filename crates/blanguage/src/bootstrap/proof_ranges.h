module bootstrap.proof_ranges;
import bootstrap.proof_range_storage;

struct ProofRangeColumn { address rows; usize count; usize capacity; };

address proof_range_column_row(address owner, usize component) on cpu;
address proof_range_column_tail(address owner, usize additional) on cpu;
void proof_range_column_commit(address owner, usize additional) on cpu;
extern "C" void proof_range_column_reserve(address owner, usize width) on cpu;
extern "C" address proof_range_column_resize(address owner, usize width, bool full) on cpu;
extern "C" void proof_range_column_push(address owner, address source) on cpu;
extern "C" void proof_range_column_copy(address source, address output) on cpu;
extern "C" void proof_range_column_repeat(address output, address source, usize width) on cpu;
extern "C" void proof_range_column_clear(address owner) on cpu;

extern "C" ProofRangeSpan proof_range_column_span(address owner) on cpu;
