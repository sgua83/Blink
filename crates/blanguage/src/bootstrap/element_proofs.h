module bootstrap.element_proofs;
import bootstrap.ordered_tree;
import codec.value_wire;

struct PrefixFieldTree { address owner; usize stride; usize value; };
struct PrefixFieldSpot { address row; u32 inserted; };

address prefix_field_row(PrefixFieldTree fields,OrderedTree tree,usize position) on cpu;
address prefix_field_value(PrefixFieldTree tree,address row) on cpu;

extern "C" PrefixFieldSpot element_proof_slot(PrefixFieldTree tree,u64 binding,u32 create) on cpu requires nonzero(tree.stride);
extern "C" void drop_element_proofs(PrefixFieldTree fields,cfn<void,address> drop) on cpu requires nonzero(drop);
extern "C" void visit_element_proofs(PrefixFieldTree fields,address context,cfn<void,address,u64,address> visit) on cpu
    requires nonzero(visit);

extern "C" void write_element_proofs(PrefixFieldTree fields, address output,
    cfn<void,address,address> write_proof, cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_proof) requires nonzero(append);

extern "C" ReadStatus read_element_proofs(PrefixFieldTree fields, Bytes input, address position,
    address context, address scratch, u64 proof_size, cfn<ReadStatus,address,address> read_proof,
    cfn<void,address> drop_proof) on cpu
    requires nonzero(fields.stride) requires nonzero(read_proof) requires nonzero(drop_proof);
