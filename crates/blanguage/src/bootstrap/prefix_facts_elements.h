module bootstrap.prefix_facts_elements;
import codec.scalar_ranges;
import codec.builtin_type;
import codec.type_layout;
import bootstrap.type_layout;
import bootstrap.proof_columns;
import bootstrap.element_proofs;
import bootstrap.prefix_facts_types;

enum ElementDeclarationState:u32 {
    End=0; Ready=1; Output=2; Path=3; Resource=4; Access=5;
    Member=6; IndexType=7; IndexTarget=8;
};
struct ElementDeclaration {
    u64 index;
    u64 binding;
    u64 target;
    ElementDeclarationState state;
};
struct ElementDataset { u64 binding; u32 found; u32 readable; };
struct ElementType { u64 components; u32 numeric; };
extern "C" ElementDeclaration impl_bind_element_declaration(address rows, u64 count, u64 first,
    address context, cfn<PrefixDeclaration,address,u64> read,
    cfn<ElementDataset,address,Text,u32> dataset_of, cfn<u32,address,Text,u64> member,
    cfn<ElementType,address> selected, cfn<u32,address,u64> component_u32) on cpu
    requires nonzero(read) requires nonzero(dataset_of) requires nonzero(member)
    requires nonzero(selected) requires nonzero(component_u32);
u64 impl_order_element_requirements(address facts,u64 count,
    cfn<bool,address,address,address> before,cfn<void,address,u64,u64> swap) on cpu
    requires nonzero(before) requires nonzero(swap);
struct ElementContractBuffer { address layout; usize width; u32 empty; u32 count; };
extern "C" void impl_assume_element_contracts(PrefixFieldTree proofs,address required,usize count,
    address environment,cfn<ElementContractFact,address,usize> requirement,
    cfn<ElementContractBuffer,address,usize> buffer_of,cfn<ElementContractField,address,usize> field,
    cfn<BitRange,address,usize> range_of) on cpu
    requires nonzero(proofs.stride) requires nonzero(requirement) requires nonzero(buffer_of)
    requires nonzero(field) requires nonzero(range_of);
extern "C" u32 impl_prove_element_contracts(PrefixFieldTree proofs,address required,usize count,
    address environment,cfn<ElementContractFact,address,usize> requirement,
    cfn<ElementContractBuffer,address,usize> buffer_of,cfn<ElementContractField,address,usize> field,
    cfn<BitRange,address,usize> range_of,cfn<u32,address,usize,usize> same_length) on cpu
    requires nonzero(proofs.stride) requires nonzero(requirement) requires nonzero(buffer_of)
    requires nonzero(field) requires nonzero(range_of) requires nonzero(same_length);
void impl_emit_element_contracts(address proof,usize binding,ElementContractBuffer layout,u32 indices,
    cfn<ElementContractField,address,usize> field,u32 filtered,address writes,usize write_count,
    address output,cfn<void,address,ElementContractFact> emit) on cpu
    requires nonzero(field) requires nonzero(emit);
u32 impl_proof_element_covers(address proof,usize component,address scalar,BitPattern known,RangeInput required) on cpu
    requires nonzero(required.get);
ElementProofView impl_proof_record_element(address proof,usize component,address full) on cpu;
void impl_proof_record_mark_nonzero(address proof,usize component) on cpu;
void impl_restrict_element_proof(address proof,usize component,RangeInput requirement) on cpu
    requires nonzero(requirement.get);
struct ApplicationElementSource { address layout; u32 root_offset; u32 empty; };
struct ApplicationElementStep { usize next; usize binding; usize component; u32 present; };
ApplicationElementStep impl_next_application_element_requirement(address requirements,usize count,usize start,
    address data,cfn<ApplicationElementSource,address,usize> source,
    cfn<ElementContractField,address,usize> field,cfn<ElementContractFact,address,usize> requirement) on cpu
    requires nonzero(source) requires nonzero(field) requires nonzero(requirement);
u32 impl_prove_application_element(address requirements,usize at,address proof,
    cfn<ElementContractFact,address,usize> requirement,cfn<BitRange,address,usize> range,
    address context,cfn<u32,address,usize> index) on cpu
    requires nonzero(requirement) requires nonzero(range) requires nonzero(index);
void impl_proof_element_ranges(address proof,usize component,address scalar,address output) on cpu;
BitRange impl_proof_element_hull(address proof,usize component,address scalar) on cpu;
