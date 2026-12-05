module bootstrap.condition_required_facts;
import bootstrap.proof_facts;
import bootstrap.ordered_tree;
import bootstrap.output_bindings;
import bootstrap.numeric_bounds;

struct RequiredValue { address facts; address record; };
struct RequiredEvaluation { RequiredValue value; address records; };
struct RequiredRecord { OrderedTree facts; usize uses; address next; };
struct RequiredRecords {
    address first;
    address next;
    address free;
    RequiredValue shared;
    PreparedConflicts conflicts;
};
struct RequiredInput {
 address environment;
 address roots;
 EqualityMembers members;
};
RequiredValue create_required_value(address records) on cpu;
extern "C" void clear_required_records(address owner) on cpu;
extern "C" bool required_facts_consistent(address records,address environment,address facts) on cpu;
extern "C" void retain_required(RequiredValue value) on cpu;
extern "C" void release_required(address records,RequiredValue value) on cpu;
extern "C" void release_required_shared(address records) on cpu;
extern "C" RequiredValue required_leaf_value(address records,address environment,address facts) on cpu;
extern "C" RequiredValue required_union_values(address records,RequiredValue left,RequiredValue right) on cpu;
extern "C" RequiredValue required_common_values(address records,RequiredInput input,
    RequiredValue left,RequiredValue right) on cpu;
