module bootstrap.contract_ordinary_codec;
import codec.value_wire;
import bootstrap.contract_codec;

struct ContractResidencyOutputKind { u32 tag; u64 parameter; };
struct ContractResidencyInputFields {address parameter;address fields;};
struct ContractResidencyInputWriter {cfn<void,address,address> parameter;cfn<void,address,address> fields;};
struct ContractResidencyInputReader {cfn<ReadStatus,address,address> parameter;cfn<ReadStatus,address,address> fields;};
enum ContractResidencyOriginKind : u32 { Cpu=0; Gpu=1; Input=2; Output=3; TaskTransfer=4; };
struct ContractResidencyOriginFields { address input; address output; };
struct ContractResidencyOriginWriter { cfn<void,address,address> input; cfn<void,address,address> output; };
struct ContractResidencyOriginReader { cfn<ReadStatus,address,address> input; cfn<ReadStatus,address,address> output; };
enum ContractResidencyKind : u32 { Absent=0; Origins=1; Selected=2; };
struct ContractResidencyFields { address origins; address when; address yes; address no; };
struct ContractResidencyWriter {
    cfn<void,address,address> origins;
    cfn<void,address,address> when;
    cfn<void,address,address> branch;
};
struct ContractResidencyReader {
    cfn<ReadStatus,address,address> origins;
    cfn<ReadStatus,address,address> when;
    cfn<ReadStatus,address,address> branch;
};
struct ContractResidencyOutputFields {address function;address kind;address fields;address arguments;address bindings;};
struct ContractResidencyOutputWriter {cfn<void,address,address> function;cfn<void,address,address> kind;cfn<void,address,address> fields;cfn<void,address,address> arguments;cfn<void,address,address> bindings;};
struct ContractResidencyOutputReader {cfn<ReadStatus,address,address> function;cfn<ReadStatus,address,address> kind;cfn<ReadStatus,address,address> fields;cfn<ReadStatus,address,address> arguments;cfn<ReadStatus,address,address> bindings;};
struct ContractDomainOutputFields {address binding;address domain;address words;};
struct ContractDomainOutputWriter {cfn<void,address,address> binding;cfn<void,address,address> domain;cfn<void,address,address> words;};
struct ContractDomainOutputReader {cfn<ReadStatus,address,address> binding;cfn<ReadStatus,address,address> domain;cfn<ReadStatus,address,address> words;};
struct ContractDomainInterfaceFields {address instance;address target;address buffers;address textures;address write_regions;address uniforms;address length_requirements;address element_requirements;address prefix_guarantees;address outputs;address elements;};
struct ContractDomainInterfaceWriter {cfn<void,address,address> instance;cfn<void,address,address> target;cfn<void,address,address> buffers;cfn<void,address,address> textures;cfn<void,address,address> write_regions;cfn<void,address,address> uniforms;cfn<void,address,address> length_requirements;cfn<void,address,address> element_requirements;cfn<void,address,address> prefix_guarantees;cfn<void,address,address> outputs;cfn<void,address,address> elements;};
struct ContractDomainInterfaceReader {cfn<ReadStatus,address,address> instance;cfn<ReadStatus,address,address> target;cfn<ReadStatus,address,address> buffers;cfn<ReadStatus,address,address> textures;cfn<ReadStatus,address,address> write_regions;cfn<ReadStatus,address,address> uniforms;cfn<ReadStatus,address,address> length_requirements;cfn<ReadStatus,address,address> element_requirements;cfn<ReadStatus,address,address> prefix_guarantees;cfn<ReadStatus,address,address> outputs;cfn<ReadStatus,address,address> elements;};
struct ContractResidencyContractFields {address required;address calls;};
struct ContractResidencyContractWriter {cfn<void,address,address> required;cfn<void,address,address> calls;};
struct ContractResidencyContractReader {cfn<ReadStatus,address,address> required;cfn<ReadStatus,address,address> calls;};
struct ContractResidencyCallFields {address function;address arguments;address bindings;address path;};
struct ContractResidencyCallWriter {cfn<void,address,address> function;cfn<void,address,address> arguments;cfn<void,address,address> bindings;cfn<void,address,address> path;};
struct ContractResidencyCallReader {cfn<ReadStatus,address,address> function;cfn<ReadStatus,address,address> arguments;cfn<ReadStatus,address,address> bindings;cfn<ReadStatus,address,address> path;};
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
    cfn<void,address,address> parameters;
    cfn<void,address,address> result;
    cfn<void,address,address> element_inputs;
    cfn<void,address,address> returned;
    cfn<void,address,address> written;
    cfn<void,address,address> requires;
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
extern "C" void contract_write_residency_input(address output,ContractResidencyInputFields fields,ContractResidencyInputWriter host) on cpu requires nonzero(host.parameter) requires nonzero(host.fields);
extern "C" ReadStatus contract_read_residency_input(address context,ContractResidencyInputFields fields,ContractResidencyInputReader host) on cpu requires nonzero(host.parameter) requires nonzero(host.fields);
extern "C" void contract_write_residency_origin(address output,ContractResidencyOriginKind kind,
    ContractResidencyOriginFields fields,ContractResidencyOriginWriter host,cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.input) requires nonzero(host.output) requires nonzero(append);
extern "C" void contract_write_residency(address output,ContractResidencyKind kind,
    ContractResidencyFields fields,ContractResidencyWriter host,cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.origins) requires nonzero(host.when) requires nonzero(host.branch) requires nonzero(append);
extern "C" void contract_write_residency_output(address output,ContractResidencyOutputFields fields,ContractResidencyOutputWriter host) on cpu requires nonzero(host.function) requires nonzero(host.kind) requires nonzero(host.fields) requires nonzero(host.arguments) requires nonzero(host.bindings);
extern "C" ReadStatus contract_read_residency_output(address context,ContractResidencyOutputFields fields,ContractResidencyOutputReader host) on cpu requires nonzero(host.function) requires nonzero(host.kind) requires nonzero(host.fields) requires nonzero(host.arguments) requires nonzero(host.bindings);
extern "C" void contract_write_domain_output(address output,ContractDomainOutputFields fields,ContractDomainOutputWriter host) on cpu requires nonzero(host.binding) requires nonzero(host.domain) requires nonzero(host.words);
extern "C" ReadStatus contract_read_domain_output(address context,ContractDomainOutputFields fields,ContractDomainOutputReader host) on cpu requires nonzero(host.binding) requires nonzero(host.domain) requires nonzero(host.words);
extern "C" void contract_write_domain_interface(address output,ContractDomainInterfaceFields fields,ContractDomainInterfaceWriter host) on cpu requires nonzero(host.instance) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.textures) requires nonzero(host.write_regions) requires nonzero(host.uniforms) requires nonzero(host.length_requirements) requires nonzero(host.element_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.outputs) requires nonzero(host.elements);
extern "C" ReadStatus contract_read_domain_interface(address context,ContractDomainInterfaceFields fields,ContractDomainInterfaceReader host) on cpu requires nonzero(host.instance) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.textures) requires nonzero(host.write_regions) requires nonzero(host.uniforms) requires nonzero(host.length_requirements) requires nonzero(host.element_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.outputs) requires nonzero(host.elements);
extern "C" void contract_write_residency_contract(address output,ContractResidencyContractFields fields,ContractResidencyContractWriter host) on cpu requires nonzero(host.required) requires nonzero(host.calls);
extern "C" ReadStatus contract_read_residency_contract(address context,ContractResidencyContractFields fields,ContractResidencyContractReader host) on cpu requires nonzero(host.required) requires nonzero(host.calls);
extern "C" void contract_write_residency_call(address output,ContractResidencyCallFields fields,ContractResidencyCallWriter host) on cpu requires nonzero(host.function) requires nonzero(host.arguments) requires nonzero(host.bindings) requires nonzero(host.path);
extern "C" ReadStatus contract_read_residency_call(address context,ContractResidencyCallFields fields,ContractResidencyCallReader host) on cpu requires nonzero(host.function) requires nonzero(host.arguments) requires nonzero(host.bindings) requires nonzero(host.path);
extern "C" void contract_write_ordinary_contract(address output, ContractOrdinaryContractFields fields,
    ContractOrdinaryRegisters inputs, ContractOrdinaryEntry entry, ContractOrdinaryContractWriter host,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.parameters) requires nonzero(host.result) requires nonzero(host.element_inputs)
    requires nonzero(host.returned) requires nonzero(host.written) requires nonzero(host.requires)
    requires nonzero(host.domain) requires nonzero(host.residency) requires nonzero(host.view_access)
    requires nonzero(host.initialization) requires nonzero(append);
extern "C" ReadStatus contract_read_ordinary_contract(address context, Bytes input, address position,
    ContractOrdinaryContractFields fields, inout ContractOrdinaryRegisterInput inputs, inout ContractOrdinaryEntry entry,
    ContractOrdinaryContractReader host) on cpu
    requires nonzero(host.parameters) requires nonzero(host.result) requires nonzero(host.element_inputs)
    requires nonzero(host.returned) requires nonzero(host.written) requires nonzero(host.requires)
    requires nonzero(host.domain) requires nonzero(host.residency) requires nonzero(host.view_access)
    requires nonzero(host.initialization) requires nonzero(host.reserve_inputs);
extern "C" ReadStatus contract_read_residency_origin(Bytes input,inout u64 position,address context,
    ContractResidencyOriginFields fields,ContractResidencyOriginReader host,inout ContractResidencyOriginKind kind) on cpu
    requires nonzero(host.input) requires nonzero(host.output);
extern "C" ReadStatus contract_read_residency(Bytes input,inout u64 position,address context,
    ContractResidencyFields fields,ContractResidencyReader host,inout ContractResidencyKind kind) on cpu
    requires nonzero(host.origins) requires nonzero(host.when) requires nonzero(host.branch);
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
