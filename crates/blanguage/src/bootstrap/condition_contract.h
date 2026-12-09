module bootstrap.condition_contract;

extern "C" address contract_normalize_clause(address normal,address clause) on cpu;
extern "C" address contract_normalize_pair(address normal,address left,address right,u32 either) on cpu;
