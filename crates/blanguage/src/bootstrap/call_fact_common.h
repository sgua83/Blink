module bootstrap.call_fact_common;

import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.call_domain;
import codec.scalar_ranges;

struct CallProjected { address clause; u32 private_numeric; };

struct CallOperandOut {
    u32 present;
    OperandKey key;
    address identity;
};

void insert_fact_view(address facts, FactView view) on cpu;
address checked_facts_from_tree(inout OrderedTree tree) on cpu;
void combine_into(inout address current, address addition) on cpu;
void include_condition_cases(inout address current, address proof) on cpu;
void emit_bound_domains(address facts, BoundInput input, address target, u32 mode, CommonRangeView cr) on cpu;
void extend_fact_tree(address dest, address src) on cpu;
CallOperandOut call_predicate_operand(NumericOperand orig, address orig_key, BoundInput input, u8 scalar) on cpu;
bool fact_is_private_numeric(address fact_key, CallLookupState state) on cpu requires nonzero(state.lookup);
bool fact_is_negated_private_computed(address fact_key, CallLookupState state) on cpu requires nonzero(state.lookup);
