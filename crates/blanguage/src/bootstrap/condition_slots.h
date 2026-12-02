module bootstrap.condition_slots;

extern "C" void condition_slots_push(address owner,address payload) on cpu;
extern "C" void condition_slots_resize(address owner,usize width) on cpu;
extern "C" void condition_slots_clear(address owner) on cpu;
extern "C" void condition_slots_copy(address original,address result) on cpu;
extern "C" void condition_slots_set(address owner,usize index,address payload) on cpu;
extern "C" void condition_slots_replace_field(address output,usize index,address original,usize source) on cpu;
extern "C" void condition_slots_move_field(address output,usize index,address original,usize source) on cpu;
extern "C" void condition_slots_conjoin_field(address output,usize index,address original) on cpu;
extern "C" void condition_slots_conjoin(address owner,usize index,address no,address yes) on cpu;
extern "C" address condition_slots_take(address owner,usize index) on cpu;
extern "C" void condition_slots_deny(address owner,usize index,u32 branch) on cpu;

enum PathConditionKind:u32 { Other=0; Boolean=1; Integer=2; };
struct PathConditionComponent { PathConditionKind kind; address identity; };
struct PathConditionSource {
    address context;
    address environment;
    cfn<PathConditionComponent,address,usize> component;
    cfn<address,address> capture;
};
extern "C" void condition_slots_bind_path(address owner,usize width,address path,PathConditionSource source) on cpu
    requires nonzero(source.component) requires nonzero(source.capture);

struct ProofBorrowSpan { address data; usize count; usize stride; };
struct ProofContractHost {
    cfn<address,address,address> clause;
    cfn<void,address,address> borrow;
    cfn<address,address> storage;
};
extern "C" void normalize_public_proof(address owner,ProofBorrowSpan views,ProofBorrowSpan addresses,
    address context,ProofContractHost host) on cpu
    requires nonzero(host.clause) requires nonzero(host.borrow) requires nonzero(host.storage);

struct ProofConditionCases { address no; address yes; };
struct ProofConditionOperand { address slots; address nonzero; usize nonzero_count; };
extern "C" ProofConditionCases select_condition_cases(ProofConditionCases branch,ProofConditionCases yes,ProofConditionCases no) on cpu;
extern "C" ProofConditionCases common_condition_terms(ProofConditionCases first,address terms,usize count) on cpu;
extern "C" ProofConditionCases read_condition_cases(ProofConditionOperand operand,usize component) on cpu;
extern "C" void join_condition_slots(address output,usize width,ProofConditionOperand left,
    ProofConditionOperand right,ProofConditionCases branch) on cpu;
