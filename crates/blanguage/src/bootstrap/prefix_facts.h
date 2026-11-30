module bootstrap.prefix_facts;

struct PrefixRow {
    u64 domain;
    u64 counter;
    u32 start;
    u32 bytes;
    u32 word;
    u32 projected;
};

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
