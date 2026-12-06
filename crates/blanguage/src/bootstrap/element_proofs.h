module bootstrap.element_proofs;
import bootstrap.ordered_tree;

struct PrefixFieldTree { address owner; usize stride; usize value; };
struct PrefixFieldSpot { address row; u32 inserted; };

address prefix_field_row(PrefixFieldTree fields,OrderedTree tree,usize position) on cpu;
address prefix_field_value(PrefixFieldTree tree,address row) on cpu;

extern "C" PrefixFieldSpot element_proof_slot(PrefixFieldTree tree,u64 binding,u32 create) on cpu requires nonzero(tree.stride);
extern "C" void drop_element_proofs(PrefixFieldTree fields,cfn<void,address> drop) on cpu requires nonzero(drop);
extern "C" void visit_element_proofs(PrefixFieldTree fields,address context,cfn<void,address,u64,address> visit) on cpu
    requires nonzero(visit);
