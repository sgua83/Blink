module bootstrap.prefix_facts_fields;
import codec.type_layout;
import bootstrap.type_layout;
import bootstrap.proof_columns;
import bootstrap.element_proofs;
import bootstrap.prefix_facts_types;

struct ElementProjectionHost {
    address context;
    cfn<address,address,usize> target;
};
void impl_project_element_domains(address proof,usize component,address original,
    ElementProjectionHost host) on cpu requires nonzero(host.target);
extern "C" void impl_project_element_facts(address output,address source_proof,address components,
    usize count,usize width,ElementProjectionHost host) on cpu requires nonzero(host.target);
extern "C" void impl_assign_proof_fields(address proof,address fresh,address components,usize count,usize width) on cpu;
extern "C" void impl_forget_proof_fields(address proof,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop);
extern "C" void impl_select_proof_fields(address output,address source,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy);
extern "C" void impl_write_element_proof(PrefixFieldTree proofs,usize binding,ElementWriteSpan write,
    address layout,usize width,address fresh,cfn<ElementComponentSpan,address,usize> field,
    ProofStorageRows host) on cpu requires nonzero(proofs.stride) requires nonzero(field)
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop);
extern "C" void impl_copy_selected_proof_fields(address proof,address source,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy);
extern "C" void impl_move_proof_fields(address proof,address fresh,address components,usize count,usize width,
    u32 same_indices,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop);
extern "C" void impl_conjoin_proof_fields(address proof,address source,usize width) on cpu;
extern "C" void impl_share_proof_length(address proof,address source) on cpu;
