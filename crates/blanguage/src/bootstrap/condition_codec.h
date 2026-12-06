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

struct BorrowSourceWriter {
    cfn<u32,address,address> source;
    cfn<void,address,address> condition;
    cfn<void,address,address,u64> append;
};
extern "C" void encode_borrow_sources(address tree,u64 stride,u64 path,address output,BorrowSourceWriter host) on cpu
    requires nonzero(stride) requires nonzero(host.source) requires nonzero(host.condition) requires nonzero(host.append);

struct BorrowSourceReader {
    cfn<ReadStatus,address,address> source;
    cfn<ReadStatus,address,address> condition;
    cfn<void,address,address,address> publish;
};
struct BorrowSourceFields { address source; address condition; address output; };
extern "C" ReadStatus decode_borrow_sources(Bytes input,inout u64 position,address context,BorrowSourceFields fields,BorrowSourceReader host) on cpu
    requires nonzero(host.source) requires nonzero(host.condition) requires nonzero(host.publish);
