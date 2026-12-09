module bootstrap.condition_slot_fields;

struct ProofConditionCases { address no; address yes; };
address condition_field(address slots,usize component) on cpu;
ProofConditionCases borrowed_condition_cases(address payload) on cpu;
ProofConditionCases constrain_condition_cases(address original,address no,address yes,address environment) on cpu;
address condition_payload(ProofConditionCases cases) on cpu;
extern "C" void condition_slots_conjoin_field(address output,usize index,address original) on cpu;
extern "C" void condition_slots_conjoin(address owner,usize index,address no,address yes) on cpu;
extern "C" void condition_slots_deny(address owner,usize index,u32 branch) on cpu;

extern "C" address condition_slots_rows(address owner,address count) on cpu;
