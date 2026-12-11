module bootstrap.contract_ordinary_codec;
import codec.value_wire;
import bootstrap.contract_codec;
import bootstrap.condition_contract;

struct ContractResidencyOutputKind { u32 tag; u64 parameter; };
struct ContractDomainInterfaceFields {address instance;address target;address buffers;address textures;address write_regions;address uniforms;address length_requirements;address element_requirements;address prefix_guarantees;address outputs;address elements;};
struct ContractDomainInterfaceWriter {cfn<void,address,address> instance;cfn<void,address,address> target;cfn<void,address,address> buffers;cfn<void,address,address> textures;cfn<void,address,address> write_regions;cfn<void,address,address> uniforms;cfn<void,address,address> length_requirements;cfn<void,address,address> element_requirements;cfn<void,address,address> prefix_guarantees;cfn<void,address,address> outputs;cfn<void,address,address> elements;};
struct ContractDomainInterfaceReader {cfn<ReadStatus,address,address> instance;cfn<ReadStatus,address,address> target;cfn<ReadStatus,address,address> buffers;cfn<ReadStatus,address,address> textures;cfn<ReadStatus,address,address> write_regions;cfn<ReadStatus,address,address> uniforms;cfn<ReadStatus,address,address> length_requirements;cfn<ReadStatus,address,address> element_requirements;cfn<ReadStatus,address,address> prefix_guarantees;cfn<ReadStatus,address,address> outputs;cfn<ReadStatus,address,address> elements;};
struct ContractOrdinaryContractFields {
    address parameters;
    address result;
    address element_inputs;
    address returned;
    address written;
    address requires;
    address domain;
    address residency;
    address view_access;
    address initialization;
};
struct ContractOrdinaryContractWriter {
    cfn<void,address,address> element_inputs;
    cfn<void,address,address> returned;
    cfn<void,address,address> domain;
    cfn<void,address,address> residency;
    cfn<void,address,address> view_access;
    cfn<void,address,address> initialization;
};
struct ContractOrdinaryContractReader {
    cfn<ReadStatus,address,address> parameters;
    cfn<ReadStatus,address,address> result;
    cfn<ReadStatus,address,address> element_inputs;
    cfn<ReadStatus,address,address> returned;
    cfn<ReadStatus,address,address> written;
    cfn<ReadStatus,address,address> requires;
    cfn<ReadStatus,address,address> domain;
    cfn<ReadStatus,address,address> residency;
    cfn<ReadStatus,address,address> view_access;
    cfn<ReadStatus,address,address> initialization;
    cfn<address,address,u64> reserve_inputs;
};
extern "C" void contract_write_requirement(address input,address target,address guards,address output,
    cfn<address,address> next,cfn<void,address,address> write_input,
    cfn<void,address,address> write_target,cfn<void,address,address,u64> append) on cpu
    requires nonzero(next) requires nonzero(write_input) requires nonzero(write_target) requires nonzero(append);
extern "C" void contract_write_residency_part(address source,u64 payload_offset,address output,
    cfn<void,address,address> write_selected,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_selected) requires nonzero(append);
extern "C" ReadStatus contract_read_residency_part(Bytes input,inout u64 position,address context,address output,
    u64 payload_offset,cfn<ReadStatus,address,address> read_selected) on cpu
    requires nonzero(read_selected);
extern "C" void contract_write_residency_output_kind(address source,address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus contract_read_residency_output_kind(Bytes input,inout u64 position,address output) on cpu;
extern "C" void contract_write_residency_origin(address source,address output,
    cfn<void,address,address> write_input,cfn<void,address,address> write_output,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_input) requires nonzero(write_output) requires nonzero(append);
extern "C" void contract_write_residency(address source,address output,
    cfn<void,address,address> write_origins,
    cfn<void,address,address> write_branch,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_origins) requires nonzero(write_branch) requires nonzero(append);
extern "C" void contract_write_domain_interface(address output,ContractDomainInterfaceFields fields,ContractDomainInterfaceWriter host) on cpu requires nonzero(host.instance) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.textures) requires nonzero(host.write_regions) requires nonzero(host.uniforms) requires nonzero(host.length_requirements) requires nonzero(host.element_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.outputs) requires nonzero(host.elements);
extern "C" ReadStatus contract_read_domain_interface(address context,ContractDomainInterfaceFields fields,ContractDomainInterfaceReader host) on cpu requires nonzero(host.instance) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.textures) requires nonzero(host.write_regions) requires nonzero(host.uniforms) requires nonzero(host.length_requirements) requires nonzero(host.element_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.outputs) requires nonzero(host.elements);
extern "C" void contract_write_ordinary_contract(address output, ContractOrdinaryContractFields fields,
    Bytes parameters_bytes, Bytes result_bytes, Bytes requires_bytes,
    address input_values, u64 input_count, u32 target, u8 frame, u8 fallible,
    u64 written_count, u64 written_stride, ContractOrdinaryContractWriter host,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.element_inputs) requires nonzero(host.returned)
    requires nonzero(host.domain) requires nonzero(host.residency)
    requires nonzero(host.view_access) requires nonzero(host.initialization)
    requires nonzero(append);
extern "C" ReadStatus contract_read_ordinary_contract(address context, Bytes input, address position,
    ContractOrdinaryContractFields fields, address inputs_owner, inout u64 input_count,
    inout u32 target, inout u8 frame, inout u8 fallible,
    ContractOrdinaryContractReader host) on cpu
    requires nonzero(host.parameters) requires nonzero(host.result) requires nonzero(host.element_inputs)
    requires nonzero(host.returned) requires nonzero(host.written) requires nonzero(host.requires)
    requires nonzero(host.domain) requires nonzero(host.residency) requires nonzero(host.view_access)
    requires nonzero(host.initialization) requires nonzero(host.reserve_inputs);
extern "C" ReadStatus contract_read_residency_origin(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_input,cfn<ReadStatus,address,address> read_output) on cpu
    requires nonzero(read_input) requires nonzero(read_output);
extern "C" ReadStatus contract_read_residency(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_origins,cfn<ReadStatus,address,address> read_when,
    cfn<ReadStatus,address,address> read_branch,cfn<void,address> drop_when,cfn<void,address> drop_branch) on cpu
    requires nonzero(read_origins) requires nonzero(read_when) requires nonzero(read_branch)
    requires nonzero(drop_when) requires nonzero(drop_branch);
struct PublicAccessFields {
    address resources; address borrow; address proof; address stored;
    PublicInitializationSpan initialized;
};
struct PublicAccessGroupHost {
    address context;
    address normal;
    PublicInitializationHost initialization;
    usize group_size;
    usize cond_offset;
    usize borrow_size;
    cfn<u32,address,address> next;
    cfn<PublicAccessFields,address> project;
    cfn<void,address,address> proof;
    cfn<i32,address,address> compare;
    cfn<void,address,address> merge_borrow;
    cfn<void,address> drop_key;
    cfn<void,address,address> emit;
};
extern "C" void group_public_access_conditions(usize stride,PublicAccessGroupHost host) on cpu
    requires nonzero(stride) requires nonzero(host.group_size) requires nonzero(host.borrow_size)
    requires nonzero(host.next) requires nonzero(host.compare)
    requires nonzero(host.project) requires nonzero(host.proof)
    requires nonzero(host.merge_borrow)
    requires nonzero(host.initialization.origin) requires nonzero(host.initialization.borrow)
    requires nonzero(host.drop_key) requires nonzero(host.emit);

extern "C" void contract_write_residency_call(address output,address function,address arguments,
    address bindings,address path,cfn<void,address,address> write_function,
    cfn<void,address,address> write_arguments,cfn<void,address,address> write_bindings,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_function) requires nonzero(write_arguments)
    requires nonzero(write_bindings) requires nonzero(append);
extern "C" ReadStatus contract_read_residency_call(Bytes input,inout u64 position,address context,
    address function,address arguments,address bindings,address path,
    cfn<ReadStatus,address,address> read_function,cfn<ReadStatus,address,address> read_arguments,
    cfn<ReadStatus,address,address> read_bindings,inout u32 invalid_reference) on cpu
    requires nonzero(read_function) requires nonzero(read_arguments) requires nonzero(read_bindings);
