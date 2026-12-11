module bootstrap.stage_fusion;
import codec.ir_dataflow;

// output contains left_count original bindings, with space for right_count more.
// The returned index starts the sorted union in that same output buffer.
extern "C" u64 merge_bindings(address output, u64 left_count, address right, u64 right_count) on cpu;

struct WriteEnd { u32 end; u32 present; };
struct StageGuarantee {
    u64 binding;
    u64 start;
    u64 end;
};
enum GuaranteeKind:u32 { Prefix=0; Element=1; };
struct GuaranteeCounts { u64 prefix; u64 element; };

// Seek to the original writes of one binding whose starts precede the field end.
// Retain original guarantee order when compacting both lists.
extern "C" GuaranteeCounts retain_stage_guarantees(address writes, Span prefix, Span element,
    cfn<StageGuarantee,address,GuaranteeKind> field, cfn<WriteEnd,address,u64,u64> seek,
    cfn<WriteEnd,address> next) on cpu
    requires nonzero(field) requires nonzero(seek) requires nonzero(next);
