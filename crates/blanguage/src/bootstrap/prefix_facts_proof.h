module bootstrap.prefix_facts_proof;
import codec.scalar_ranges;
import codec.builtin_type;
import bootstrap.proof_columns;
import bootstrap.element_proofs;
import bootstrap.proof_facts;
import bootstrap.fact_key;
import bootstrap.prefix_facts_types;

bool element_write_overlaps(ElementWriteSpan write,ElementComponentSpan field) on cpu;
void intersect_element_proof(address slot,RangeInput other) on cpu requires nonzero(other.get);
void set_element_nonzero(address column,usize component) on cpu;
ElementProofView borrowed_element_proof(ProofRecordColumns fields,usize component,address full) on cpu;
bool visible_element_range(FactScalarView scalar,RangeInput range,BitPattern known) on cpu
    requires nonzero(range.get);
address proof_field_address(address records,usize component,usize stride) on cpu;
void constrain_proof_range(address storage,u64 limit) on cpu;
