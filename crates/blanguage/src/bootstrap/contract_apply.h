module bootstrap.contract_apply;
import bootstrap.condition_index;

struct ContractOperationMemo { address entries; usize count; usize capacity; };

extern "C" usize apply_contract_decisions(
    address decisions,address memo,usize left,usize right,u32 either
) on cpu;
extern "C" usize normalize_contract_decision(
    address decisions,ContractDecision value
) on cpu;
extern "C" void drop_contract_operations(address memo) on cpu;

extern "C" usize negate_contract_decision(
    address decisions,address memo,usize root
) on cpu;
