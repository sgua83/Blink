module bootstrap.contract_ordinary_codec;
import codec.value_wire;
import bootstrap.contract_codec;

struct ContractResidencyOutputKind { u32 tag; u64 parameter; };
struct ContractResidencyOutputFields {address function;address kind;address fields;address arguments;address bindings;};
struct ContractResidencyOutputWriter {cfn<void,address,address> function;cfn<void,address,address> kind;cfn<void,address,address> fields;cfn<void,address,address> arguments;cfn<void,address,address> bindings;};
struct ContractResidencyOutputReader {cfn<ReadStatus,address,address> function;cfn<ReadStatus,address,address> kind;cfn<ReadStatus,address,address> fields;cfn<ReadStatus,address,address> arguments;cfn<ReadStatus,address,address> bindings;};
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
struct ContractOrdinaryRegisters { address values; u64 count; };
struct ContractOrdinaryRegisterInput { address owner; u64 count; };
struct ContractOrdinaryEntry { u32 target; u8 frame; u8 fallible; };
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
extern "C" void contract_write_requirement(address key,address guards,address output,
    cfn<address,address> next,cfn<void,address,address> key_write,
    cfn<void,address,address> condition_write,cfn<void,address,address,u64> append) on cpu
    requires nonzero(next) requires nonzero(key_write) requires nonzero(condition_write) requires nonzero(append);
extern "C" void contract_write_residency_part(address output,u32 tag,u64 field,address selected,
    cfn<void,address,address> write_selected,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" ReadStatus contract_read_residency_part(Bytes input,inout u64 position,address context,
    inout u32 tag,inout u64 field,address selected,cfn<ReadStatus,address,address> read_selected) on cpu
    requires nonzero(read_selected);
extern "C" void contract_write_residency_output_kind(address source,address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus contract_read_residency_output_kind(Bytes input,inout u64 position,address output) on cpu;
extern "C" void contract_write_residency_origin(address output,u32 tag,address payload,
    cfn<void,address,address> write_payload,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" void contract_write_residency(address output,u32 tag,address p0,address p1,address p2,
    cfn<void,address,address> w0,cfn<void,address,address> w1,cfn<void,address,address> w2,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" void contract_write_residency_output(address output,ContractResidencyOutputFields fields,ContractResidencyOutputWriter host) on cpu requires nonzero(host.function) requires nonzero(host.kind) requires nonzero(host.fields) requires nonzero(host.arguments) requires nonzero(host.bindings);
extern "C" ReadStatus contract_read_residency_output(address context,ContractResidencyOutputFields fields,ContractResidencyOutputReader host) on cpu requires nonzero(host.function) requires nonzero(host.kind) requires nonzero(host.fields) requires nonzero(host.arguments) requires nonzero(host.bindings);
extern "C" void contract_write_domain_interface(address output,ContractDomainInterfaceFields fields,ContractDomainInterfaceWriter host) on cpu requires nonzero(host.instance) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.textures) requires nonzero(host.write_regions) requires nonzero(host.uniforms) requires nonzero(host.length_requirements) requires nonzero(host.element_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.outputs) requires nonzero(host.elements);
extern "C" ReadStatus contract_read_domain_interface(address context,ContractDomainInterfaceFields fields,ContractDomainInterfaceReader host) on cpu requires nonzero(host.instance) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.textures) requires nonzero(host.write_regions) requires nonzero(host.uniforms) requires nonzero(host.length_requirements) requires nonzero(host.element_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.outputs) requires nonzero(host.elements);
extern "C" void contract_write_ordinary_contract(address output, ContractOrdinaryContractFields fields,
    Bytes parameters_bytes, Bytes result_bytes, Bytes requires_bytes,
    ContractOrdinaryRegisters inputs, ContractOrdinaryEntry entry,
    u64 written_count, u64 written_stride, ContractOrdinaryContractWriter host,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.element_inputs) requires nonzero(host.returned)
    requires nonzero(host.domain) requires nonzero(host.residency)
    requires nonzero(host.view_access) requires nonzero(host.initialization)
    requires nonzero(append);
extern "C" ReadStatus contract_read_ordinary_contract(address context, Bytes input, address position,
    ContractOrdinaryContractFields fields, inout ContractOrdinaryRegisterInput inputs, inout ContractOrdinaryEntry entry,
    ContractOrdinaryContractReader host) on cpu
    requires nonzero(host.parameters) requires nonzero(host.result) requires nonzero(host.element_inputs)
    requires nonzero(host.returned) requires nonzero(host.written) requires nonzero(host.requires)
    requires nonzero(host.domain) requires nonzero(host.residency) requires nonzero(host.view_access)
    requires nonzero(host.initialization) requires nonzero(host.reserve_inputs);
extern "C" ReadStatus contract_read_residency_origin(Bytes input,inout u64 position,address context,
    inout u32 tag,address input_slot,address output_slot,
    cfn<ReadStatus,address,address> read_input,cfn<ReadStatus,address,address> read_output) on cpu
    requires nonzero(read_input) requires nonzero(read_output);
extern "C" ReadStatus contract_read_residency(Bytes input,inout u64 position,address context,
    inout u32 tag,address origins,address when_slot,address yes_slot,address no_slot,
    cfn<ReadStatus,address,address> read_origins,cfn<ReadStatus,address,address> read_when,
    cfn<ReadStatus,address,address> read_branch) on cpu
    requires nonzero(read_origins) requires nonzero(read_when) requires nonzero(read_branch);
struct PublicAccessFields {
    address resources; address borrow; address proof; address stored;
    PublicInitializationSpan initialized;
};
struct PublicAccessGroupHost {
    address context;
    address normal;
    PublicInitializationHost initialization;
    cfn<address,address> next;
    cfn<PublicAccessFields,address> project;
    cfn<void,address,address> proof;
    cfn<i32,address,address> compare;
    cfn<void,address,address,address> seed;
    cfn<void,address,address,address> merge;
    cfn<void,address,address> emit;
};
extern "C" void group_public_access_conditions(usize stride,PublicAccessGroupHost host) on cpu
    requires nonzero(stride) requires nonzero(host.next) requires nonzero(host.compare)
    requires nonzero(host.project) requires nonzero(host.proof)
    requires nonzero(host.initialization.project) requires nonzero(host.initialization.origin)
    requires nonzero(host.initialization.borrow) requires nonzero(host.initialization.condition)
    requires nonzero(host.seed) requires nonzero(host.merge) requires nonzero(host.emit);
