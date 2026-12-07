module bootstrap.condition_slots;
import bootstrap.clause_storage;
import bootstrap.condition_index;

enum OutputClauseLayout:u32 { Contiguous=0; References=1; };
struct OutputClauseSpan { address data; usize count; OutputClauseLayout layout; };
extern "C" void rename_output_clauses(address output,OutputClauseSpan roots,address bindings) on cpu;

extern "C" void rename_condition_slots(address output,address original,address bindings) on cpu;
extern "C" void rename_captured_conditions(address output,usize width,address context,
    cfn<address,address,usize> capture,address bindings) on cpu requires nonzero(capture);
extern "C" void condition_slots_conjoin_field(address output,usize index,address original) on cpu;
extern "C" void condition_slots_conjoin(address owner,usize index,address no,address yes) on cpu;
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

struct OutputRenaming { ContractClauseMemo memo; TraversalStack stack; };
ProofConditionCases borrowed_condition_cases(address payload) on cpu;
OutputRenaming begin_output_renaming() on cpu;
void finish_output_renaming(inout OutputRenaming renaming) on cpu;
ProofConditionCases rename_output_cases(inout OutputRenaming renaming,ProofConditionCases cases,address bindings) on cpu;
address rename_output_pair(inout OutputRenaming renaming,address no,address yes,address bindings) on cpu;
