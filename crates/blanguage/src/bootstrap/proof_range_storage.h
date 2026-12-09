module bootstrap.proof_range_storage;
import codec.scalar_ranges;

// A count of zero or one uses an inline BitRange. A larger count owns the
// heap view at the same payload offset. The compiler borrows the records.
struct ProofRangeStorage { u64 count; BitRange payload; };
extern "C" address proof_range_records(address storage) on cpu;
extern "C" BitRange proof_range_record(address records, u64 index) on cpu;
extern "C" BitRange proof_range_side(address sides, u32 side, u64 index) on cpu;

extern "C" BitRange proof_range_get(address storage, u64 index) on cpu;
extern "C" void proof_range_set(address storage, u64 index, BitRange value) on cpu;
extern "C" void proof_range_push(address storage, BitRange value) on cpu;
extern "C" void proof_range_push_ends(address storage, u64 lower, u64 upper) on cpu;

extern "C" void proof_range_clone(address storage, address output) on cpu;
extern "C" void proof_range_truncate(address storage, u64 count) on cpu;
extern "C" void proof_range_finish(address storage, u64 count) on cpu;
extern "C" void proof_range_drop(address storage) on cpu;
extern "C" u64 proof_range_append(address storage, address source) on cpu;
extern "C" void proof_range_collect(address input, cfn<RangeSetNext,address> pull, address storage) on cpu
    requires nonzero(pull);

extern "C" void range_set_sorted(address input,cfn<RangeSetNext,address> pull,address output) on cpu requires nonzero(pull);
extern "C" void range_set_full(address output) on cpu;
extern "C" void range_set_interval(address output,u64 lower,u64 upper) on cpu;
u64 range_set_normalize(address output,u64 count) on cpu;

struct ProofRangeSpan { address rows; usize count; };
extern "C" ProofRangeSpan proof_range_span(address storage) on cpu;
