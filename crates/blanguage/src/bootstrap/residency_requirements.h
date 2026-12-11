module bootstrap.residency_requirements;
import bootstrap.ordered_tree;
import bootstrap.condition_evaluation;
import bootstrap.residency_input_store;
import codec.value_wire;

struct RequirementGuardPayload {
    EvaluatedCondition condition;
};

struct RequirementPayload {
    ResidencyInput input;
    u32 target;
    u32 pad;
    OrderedTree guards;
};

u64 guard_row_stride() on cpu;
u64 requirement_row_stride() on cpu;

extern "C" address residency_requirements_find(address tree_ptr, address input, ResidencyTarget target) on cpu;
extern "C" void residency_requirements_drop(address tree_ptr) on cpu;
extern "C" void residency_requirements_clone(address source_ptr, address output_ptr) on cpu;
extern "C" void residency_requirements_insert_guard(address tree_ptr, address input, ResidencyTarget target, address condition) on cpu;
extern "C" void residency_requirements_insert_clause(address tree_ptr, address input, ResidencyTarget target, address clause) on cpu;
extern "C" u32 residency_requirements_admit(address required_tree, address input, ResidencyTarget target,
    address path, cfn<u32,address> possible, cfn<u32,address> overlaps) on cpu
    requires nonzero(possible) requires nonzero(overlaps);
extern "C" void residency_requirements_normalize(address normal, address tree_ptr) on cpu;
extern "C" void residency_requirements_write(address tree_ptr, address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus residency_requirements_read(Bytes input, inout u64 position, address tree_ptr,
    inout u32 invalid_reference) on cpu;
