module bootstrap.native_model;
import bootstrap.contract_codec;
import bootstrap.element_proofs;

enum Kind:u32 { Unit=0; Value=1; Owned=2; Data=3; };
struct ModelView { u64 children; Kind kind; u32 variants; };
struct RegisterPart {
    address child;
    address parent_type;
    address parent_value;
    address child_type;
    u32 offset;
};
struct Component { u32 word; u32 size; };

struct RebindHost {
    cfn<ModelView,address> view;
    cfn<RegisterPart,address,u64,u32> child;
    cfn<u64,address> component_count;
    cfn<Component,address,u64> component;
    cfn<u64,address,u64> register;
    cfn<void,address,address> root;
    cfn<void,address> reset;
    cfn<void,address,u64> append;
    cfn<u64,address,u64> input;
    cfn<void,address,u64,u64> dataset;
};

// The original register vector is moved at the root. Descendants receive
// their mapped registers directly in the model that will consume them.
extern "C" void rebind_model(address value,address registers,u32 deep,RebindHost host) on cpu
    requires nonzero(host.view) requires nonzero(host.child) requires nonzero(host.component_count)
    requires nonzero(host.component) requires nonzero(host.register)
    requires nonzero(host.root) requires nonzero(host.reset) requires nonzero(host.append)
    requires nonzero(host.input) requires nonzero(host.dataset);

struct Translation { address bindings; u32 stored; u32 element_residency; };
enum ValuePart:u32 { Scalar=0; DatasetRoot=1; DatasetLength=2; };
enum DatasetPart:u32 { OutputProofs=0; Residency=1; Prefixes=2; Count=3; Elements=4; };
struct Values { address value; address model; };
struct Children { address value; address model; };

struct TranslateHost {
    cfn<ModelView,address> view;
    cfn<Values,address,address,ValuePart> values;
    cfn<u32,Values,Translation> bind_value;
    cfn<void,address,u32> finish_value;
    cfn<void,address,address,Translation,DatasetPart> dataset;
    cfn<Children,address,address,u64> children;
    cfn<void,address,u64> clear;
};

extern "C" void translate_model(address value,address model,Translation context,TranslateHost host) on cpu
    requires nonzero(host.view) requires nonzero(host.values)
    requires nonzero(host.bind_value) requires nonzero(host.finish_value)
    requires nonzero(host.dataset) requires nonzero(host.children) requires nonzero(host.clear);
enum PublicProjectionPhase:u32 { Describe=0; Normalize=1; };
struct PublicContractModel {
    address value;
    address length;
    address residency;
    address elements;
    address prefixes;
    address stride;
    address offset;
    address payloads;
    u64 payload_count;
};
struct PublicContractElements { address value; address condition; address left; address right; };

struct PublicParameter {
    address ty;
    address name;
    u64 name_len;
    u64 components;
    u32 dataset;
};
struct PublicValueRegisters { address ty; address data; u64 count; u64 components; };
struct PublicProjectionHost {
    address descriptions;
    cfn<address,address,u64> root;
    cfn<PublicContractModel,address> owned_model;
    cfn<PublicContractModel,address> dataset_model;
    cfn<PublicContractElements,address> elements;
    cfn<address,address,u64> payload;
    cfn<PublicParameter,address,u64> parameter;
    cfn<PublicValueRegisters,address> registers;
    cfn<address,address,u64> component;
    cfn<void,address,u64,address> scalar;
    cfn<void,address,u64,u64> input_dataset;
    cfn<void,address,address> value;
    cfn<void,address,address,address> dataset;
    cfn<void,address,address> residency;
    cfn<void,address,address> prefixes;
    cfn<void,address,address> condition;
};
struct PublicContractFields {
    address residency;
    address accesses;
    PublicInitializationSpan initialization;
    PrefixFieldTree elements;
};

struct PublicContractHost {
    PublicProjectionHost models;
    PublicInitializationHost initialization;
    cfn<void,address,address> residency;
    cfn<void,address,address> accesses;
    cfn<void,address,u64,address> element_proof;
};

extern "C" void project_public_contract(address roots,u64 parameters,u64 count,address normal,
    PublicContractFields fields,PublicContractHost host) on cpu
    requires nonzero(host.models.root) requires nonzero(host.models.owned_model) requires nonzero(host.models.dataset_model)
    requires nonzero(host.models.elements)
    requires nonzero(host.models.payload) requires nonzero(host.models.value) requires nonzero(host.models.dataset)
    requires nonzero(host.models.parameter) requires nonzero(host.models.input_dataset) requires nonzero(host.models.registers)
    requires nonzero(host.models.component) requires nonzero(host.models.scalar)
    requires nonzero(host.models.residency) requires nonzero(host.models.prefixes) requires nonzero(host.models.condition)
    requires nonzero(host.initialization.project) requires nonzero(host.initialization.origin)
    requires nonzero(host.initialization.borrow) requires nonzero(host.initialization.condition)
    requires nonzero(host.residency) requires nonzero(host.accesses) requires nonzero(host.element_proof);

struct ResidencyNormalization {
    address condition;
    address yes;
    address no;
    address origins;
};
struct ResidencyNormalizationModel { address arguments; address bindings; };
struct ResidencyNormalizationOrigin { ResidencyNormalizationModel model; u32 present; };
struct ResidencyCallLayout { u64 stride; u64 arguments; u64 bindings; u64 path; };

struct ResidencyNormalizationHost {
    cfn<ResidencyNormalization,address> project;
    cfn<void,address,address> condition;
    cfn<void,address,address> origins;
    cfn<void,address,address> arguments;
    cfn<void,address,address> bindings;
};

extern "C" void normalize_residency_value(address normal,address residency,ResidencyNormalizationHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.condition) requires nonzero(host.origins);
extern "C" void normalize_residency_arguments(address normal,address cursor,
    cfn<address,address> next,ResidencyNormalizationHost host) on cpu
    requires nonzero(next) requires nonzero(host.project) requires nonzero(host.condition) requires nonzero(host.origins);
extern "C" void normalize_residency_origins(address normal,address cursor,
    cfn<ResidencyNormalizationOrigin,address> next,cfn<void,address> publish,
    ResidencyNormalizationHost host) on cpu
    requires nonzero(next) requires nonzero(publish) requires nonzero(host.arguments) requires nonzero(host.bindings);
extern "C" void normalize_residency_calls(address normal,address calls,u64 count,ResidencyCallLayout layout,
    cfn<void,address,address> clause,ResidencyNormalizationHost host) on cpu
    requires nonzero(clause) requires nonzero(host.arguments) requires nonzero(host.bindings);

enum CleanupInput:u32 {Dataset=0; Owned=1; Value=2;};
extern "C" CleanupInput prepare_cleanup_input(address context,u32 dataset,u32 owns,usize count,
    cfn<void,address,usize> emit_register) on cpu requires nonzero(emit_register);
