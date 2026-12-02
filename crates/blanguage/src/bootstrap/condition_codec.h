module bootstrap.condition_codec;
import codec.value_format;
import bootstrap.contract_codec;

struct ConditionView { address records; u64 width; u32 slots; };
struct ConditionRead { ReadStatus wire; u32 invalid_reference; };

extern "C" void encode_conditions(ConditionView source, address output, cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" ConditionRead decode_conditions(Bytes input, inout u64 position, address output) on cpu;
extern "C" bool same_relation(ConditionOrderRoots left, ConditionOrderRoots right) on cpu;
extern "C" i32 order_relation(ConditionOrderRoots left, ConditionOrderRoots right) on cpu;
