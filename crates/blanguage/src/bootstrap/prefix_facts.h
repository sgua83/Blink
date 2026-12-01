module bootstrap.prefix_facts;
import codec.type_layout;

struct PrefixRow {
    u64 domain;
    u64 counter;
    u32 start;
    u32 bytes;
    u32 word;
    u32 projected;
};

struct ContractBuffer { address value; u64 binding; u32 single; u32 readable; };
enum BindProblem:u32 { None=0; Domain=1; Counter=2; CounterField=3; CounterType=4; CounterShape=5; CounterAccess=6; };
struct BoundPrefix { PrefixRow row; BindProblem problem; };
struct BindHost {
    PathHost paths;
    cfn<ContractBuffer,address,Text> ensures memory(read) buffer;
    cfn<u32,address> ensures memory(read) counter_type;
};
extern "C" BoundPrefix bind_prefix(Text data, Text count, Text counter_path, u32 requires_access,
    address context, BindHost host) on cpu
    requires nonzero(host.buffer) requires nonzero(host.counter_type)
    requires nonzero(host.paths.fields.types.inspect) requires nonzero(host.paths.fields.part)
    requires nonzero(host.paths.entry) requires nonzero(host.paths.tag);

extern "C" address push_scope(address parent, u64 outputs, address rows, u64 count,
    cfn<PrefixRow,address,u64> read_row) on cpu requires nonzero(read_row);
extern "C" address pop_scope(address scope) on cpu;
extern "C" void release_scopes(address scope) on cpu;
extern "C" void grant(address scope, PrefixRow row) on cpu;
extern "C" void invalidate(address scope, u64 binding, u32 start, u32 end) on cpu;
extern "C" u64 outputs_start(address scope) on cpu;
extern "C" u32 holds(address scope, PrefixRow required, u32 domain_bytes) on cpu;
extern "C" u32 covers_input(address rows, u64 count, cfn<PrefixRow,address,u64> read_row,
    PrefixRow required, u32 domain_bytes) on cpu requires nonzero(read_row);
extern "C" void collect_relations(address scope, address output, cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(emit);
