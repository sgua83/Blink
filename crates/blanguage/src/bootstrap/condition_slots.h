module bootstrap.condition_slots;

extern "C" void condition_slots_push(address owner,address payload) on cpu;
extern "C" void condition_slots_resize(address owner,usize width) on cpu;
extern "C" void condition_slots_clear(address owner) on cpu;
extern "C" void condition_slots_copy(address original,address result) on cpu;
extern "C" void rename_condition_slots(address output,address original,address bindings) on cpu;
extern "C" void rename_captured_conditions(address output,usize width,address context,
    cfn<address,address,usize> capture,address bindings) on cpu requires nonzero(capture);
extern "C" void condition_slots_set(address owner,usize index,address payload) on cpu;
extern "C" void condition_slots_replace_field(address output,usize index,address original,usize source) on cpu;
extern "C" void condition_slots_move_field(address output,usize index,address original,usize source) on cpu;
extern "C" void condition_slots_conjoin_field(address output,usize index,address original) on cpu;
extern "C" void condition_slots_conjoin(address owner,usize index,address no,address yes) on cpu;
extern "C" address condition_slots_take(address owner,usize index) on cpu;
extern "C" void condition_slots_deny(address owner,usize index,u32 branch) on cpu;

struct ProofConditionType {
    address model;
    usize width;
    cfn<u32,address,usize> scalar;
};
struct PathConditionSource { ProofConditionType shape; address origins; };
extern "C" void condition_slots_bind_path(address owner,address path,PathConditionSource source,
    address backing,cfn<address,address> capture) on cpu
    requires nonzero(source.shape.scalar) requires nonzero(capture);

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
struct ModeledConditionOperand { ProofConditionOperand proof; PathConditionSource source; address path; };
struct CommonConditionOperand { address slots; address origins; address aliases; };
extern "C" void bind_common_value_conditions(ProofConditionType shape,CommonConditionOperand left,
    CommonConditionOperand right,address outputs) on cpu requires nonzero(shape.scalar);
extern "C" ProofConditionCases select_condition_cases(ProofConditionCases branch,ProofConditionCases yes,ProofConditionCases no) on cpu;
extern "C" ProofConditionCases common_condition_terms(ProofConditionCases first,address terms,usize count) on cpu;
address condition_field(address slots,usize component) on cpu;
extern "C" ProofConditionCases read_condition_cases(ProofConditionOperand operand,usize component) on cpu;
extern "C" void join_condition_slots(address output,usize width,ModeledConditionOperand left,
    ModeledConditionOperand right,ProofConditionCases branch) on cpu
    requires nonzero(left.source.shape.scalar) requires nonzero(right.source.shape.scalar);
