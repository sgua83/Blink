module bootstrap.condition_contract;

struct PublicInitializationSpan { address data; usize count; usize stride; usize payload; usize when; };
struct PublicInitializationHost {
    cfn<void,address,address> origin;
    cfn<void,address,address> borrow;
};

extern "C" address contract_normalize_clause(address normal,address clause) on cpu;
extern "C" address contract_normalize_pair(address normal,address left,address right,u32 either) on cpu;
extern "C" void normalize_clause_slot(address normal,address clause_slot) on cpu;
extern "C" void normalize_condition_slot(address normal,address cond_slot) on cpu;
extern "C" void normalize_condition_union(address normal,address dst_cond,address incoming_cond) on cpu;
extern "C" void normalize_public_initialization(PublicInitializationSpan values,address normal,
    PublicInitializationHost host) on cpu
    requires nonzero(host.origin) requires nonzero(host.borrow);
