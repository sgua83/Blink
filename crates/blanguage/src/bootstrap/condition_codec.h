module bootstrap.condition_codec;
import codec.value_wire;

struct ConditionView { address records; u64 width; u32 slots; };
struct ConditionRead { ReadStatus wire; u32 invalid_reference; };

extern "C" void encode_conditions(ConditionView source, address output, cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" void write_proof_condition(address cases, address output, cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" ConditionRead decode_conditions(Bytes input, inout u64 position, address output) on cpu;
extern "C" ConditionRead read_proof_condition(Bytes input, inout u64 position, address output) on cpu;

extern "C" void encode_borrow_sources(address tree,u64 stride,u64 path,address output,
    cfn<void,address,address> write_source,cfn<void,address,address,u64> append) on cpu
    requires nonzero(stride) requires nonzero(write_source) requires nonzero(append);

extern "C" ReadStatus decode_borrow_sources(Bytes input,inout u64 position,address context,
    address output,usize stride,usize condition_offset,usize key_size,address scratch,
    inout u32 invalid_reference,cfn<ReadStatus,address,address> read_source,
    cfn<i32,address,address> compare,cfn<void,address> drop_source) on cpu
    requires nonzero(stride) requires nonzero(key_size)
    requires nonzero(read_source) requires nonzero(compare) requires nonzero(drop_source);
