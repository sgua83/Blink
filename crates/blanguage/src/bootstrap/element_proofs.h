module bootstrap.element_proofs;
import bootstrap.ordered_tree;
import bootstrap.proof_columns;
import codec.value_wire;

struct PrefixFieldTree { address owner; usize stride; usize value; };
struct PrefixFieldSpot { address row; u32 inserted; };

address prefix_field_row(PrefixFieldTree fields,OrderedTree tree,usize position) on cpu;
address prefix_field_value(PrefixFieldTree tree,address row) on cpu;

extern "C" PrefixFieldSpot element_proof_slot(PrefixFieldTree tree,u64 binding,u32 create) on cpu requires nonzero(tree.stride);
extern "C" void drop_element_proofs(PrefixFieldTree fields,cfn<void,address> drop) on cpu requires nonzero(drop);
extern "C" void visit_element_proofs(PrefixFieldTree fields,address context,cfn<void,address,u64,address> visit) on cpu
    requires nonzero(visit);
void visit_prefix_values(PrefixFieldTree fields,address context,cfn<void,address,address> visit) on cpu
    requires nonzero(visit);

extern "C" void write_element_proofs(PrefixFieldTree fields, address output,
    cfn<void,address,address> write_proof, cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_proof) requires nonzero(append);
extern "C" void write_prefix_fields(PrefixFieldTree fields, address output,
    cfn<void,address,address> write_value, cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_value) requires nonzero(append);

extern "C" ReadStatus read_element_proofs(PrefixFieldTree fields, Bytes input, address position,
    address context, address scratch, u64 proof_size, cfn<ReadStatus,address,address> read_proof,
    cfn<void,address> drop_proof) on cpu
    requires nonzero(fields.stride) requires nonzero(read_proof) requires nonzero(drop_proof);

OrderedPlace seek_prefix_field(PrefixFieldTree tree, u32 word) on cpu;
extern "C" PrefixFieldSpot prefix_field_at(PrefixFieldTree tree, u32 word, u32 create) on cpu
    requires nonzero(tree.stride);
extern "C" void invalidate_prefix_fields(PrefixFieldTree tree, address written, usize count,
    address layout, cfn<u32,address,usize> word, cfn<void,address> drop) on cpu
    requires nonzero(tree.stride) requires nonzero(word) requires nonzero(drop);

void clear_proof_numeric(ProofRecordColumns fields) on cpu;
extern "C" void copy_proof_fields(address result,address source,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy);
extern "C" void copy_numeric_proof_fields(address result,address source) on cpu;

struct ContractProofWriter {cfn<void,address,address> views;cfn<void,address,address> addresses;};

struct ContractProofReader {cfn<ReadStatus,address,address> views;cfn<ReadStatus,address,address> addresses;};

extern "C" void contract_write_proof(address output,address proof,ContractProofWriter host,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.views) requires nonzero(host.addresses) requires nonzero(append);

extern "C" ReadStatus contract_read_proof(Bytes input,address position,address context,address proof,
    ContractProofReader host,cfn<ReadStatus,address> invalid_reference) on cpu
    requires nonzero(host.views) requires nonzero(host.addresses) requires nonzero(invalid_reference);

extern "C" void contract_write_proof_range(address storage,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
