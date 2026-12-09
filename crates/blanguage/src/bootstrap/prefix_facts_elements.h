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
struct ElementDeclarationHost {
    cfn<PrefixDeclaration,address,u64> read;
    cfn<ElementDataset,address,Text,u32> dataset;
    cfn<u32,address,Text,u64> member;
    cfn<ElementType,address> selected;
    cfn<u32,address,u64> component_u32;
};
ElementDeclaration impl_bind_element_declaration(address rows, u64 count, u64 first,
    address context, ElementDeclarationHost host) on cpu
    requires nonzero(host.read) requires nonzero(host.dataset) requires nonzero(host.member)
    requires nonzero(host.selected) requires nonzero(host.component_u32);
struct ElementOrderHost {
    cfn<bool,address,address,address> before;
    cfn<void,address,u64,u64> swap;
};
u64 impl_order_element_requirements(address facts,u64 count,ElementOrderHost host) on cpu
    requires nonzero(host.before) requires nonzero(host.swap);
struct ElementContractBuffer { address layout; usize width; u32 empty; u32 count; };
struct ElementContractInput {
    address environment;
    cfn<ElementContractFact,address,usize> requirement;
    cfn<ElementContractBuffer,address,usize> buffer;
    cfn<ElementContractField,address,usize> field;
    cfn<BitRange,address,usize> range;
};
struct ElementContractOutput {
    address context;
    address writes;
    cfn<PrefixWrite,address> next;
    cfn<void,address,ElementContractFact> emit;
};
void impl_assume_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range);
u32 impl_prove_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input,cfn<u32,address,usize,usize> same_length) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range) requires nonzero(same_length);
void impl_emit_element_contracts(address proof,usize binding,ElementContractBuffer layout,u32 indices,
    cfn<ElementContractField,address,usize> field,ElementContractOutput output) on cpu
    requires nonzero(field) requires nonzero(output.next)
    requires nonzero(output.emit);
u32 impl_proof_element_covers(address proof,usize component,address scalar,BitPattern known,RangeInput required) on cpu
    requires nonzero(required.get);
ElementProofView impl_proof_record_element(address proof,usize component,address full) on cpu;
void impl_proof_record_mark_nonzero(address proof,usize component) on cpu;
void impl_restrict_element_proof(address proof,usize component,RangeInput requirement) on cpu
    requires nonzero(requirement.get);
struct ApplicationElementSource { address layout; u32 root_offset; u32 empty; };
struct ApplicationElementStep { usize next; usize binding; usize component; u32 present; };
struct ApplicationElementInput {
    address data;
    cfn<ApplicationElementSource,address,usize> source;
    cfn<ElementContractField,address,usize> field;
    cfn<ElementContractFact,address,usize> requirement;
};
ApplicationElementStep impl_next_application_element_requirement(address requirements,usize count,usize start,
    ApplicationElementInput input) on cpu
    requires nonzero(input.source) requires nonzero(input.field) requires nonzero(input.requirement);
u32 impl_prove_application_element(address requirements,usize at,address proof,
    cfn<ElementContractFact,address,usize> requirement,cfn<BitRange,address,usize> range,
    address context,cfn<u32,address,usize> index) on cpu
    requires nonzero(requirement) requires nonzero(range) requires nonzero(index);
void impl_proof_element_ranges(address proof,usize component,address scalar,address output) on cpu;
BitRange impl_proof_element_hull(address proof,usize component,address scalar) on cpu;
