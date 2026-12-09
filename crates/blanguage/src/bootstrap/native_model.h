module bootstrap.native_model;
import bootstrap.contract_codec;
import bootstrap.element_proofs;

import codec.type_layout;

enum NativeModelKind:u32 { Unit=0; Value=1; Dataset=2; Owned=3; };
enum ModelRebind:u32 { Projected=0; Moved=1; Storage=2; };

struct ModelLayout {
    usize owner_value; usize owner_payloads; usize owner_place;
    usize data_root; usize data_length; usize data_place; usize data_initialization;
    usize data_residency; usize data_prefixes; usize data_count; usize data_elements;
    usize value_type; usize value_registers;
};

struct ModelPayloads {
    cfn<usize,address> count;
    cfn<address,address,usize> child;
    cfn<void,address,usize> clear;
};

struct ModelComponent { u32 word; u32 size; };

struct RebindHost {
    ModelLayout layout;
    ModelPayloads payloads;
    FieldHost fields;
    cfn<usize,address> component_count;
    cfn<ModelComponent,address,usize> component;
    cfn<usize,address,usize> register;
    cfn<void,address,address> take_registers;
    cfn<void,address> clear_registers;
    cfn<void,address,usize> push_register;
    cfn<void,address,usize> set_register;
    cfn<void,address> clear_place;
    cfn<void,address> clear_initialization;
    cfn<void,address,usize> move_root;
    cfn<void,address> capture_root;
    cfn<void,address,address> capture_length;
};

extern "C" void rebind_model(address value,address registers,ModelRebind mode,RebindHost host) on cpu
    requires nonzero(host.payloads.count) requires nonzero(host.payloads.child)
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child) requires nonzero(host.fields.part)
    requires nonzero(host.component_count) requires nonzero(host.component) requires nonzero(host.register)
    requires nonzero(host.take_registers) requires nonzero(host.clear_registers) requires nonzero(host.push_register)
    requires nonzero(host.set_register) requires nonzero(host.clear_place) requires nonzero(host.clear_initialization)
    requires nonzero(host.move_root) requires nonzero(host.capture_root) requires nonzero(host.capture_length);

struct Translation { address bindings; u32 stored; u32 element_residency; };
struct TranslateHost {
    ModelLayout layout;
    ModelPayloads payloads;
    cfn<u32,address,address,address> bind_value;
    cfn<void,address,u32> finish_value;
    cfn<void,address> capture_root;
    cfn<void,address,address> capture_length;
    cfn<void,address,address,address> residency;
    cfn<void,address,address,address> element_residency;
    cfn<void,address,address,address> prefixes;
    cfn<void,address,address> count;
    cfn<address,address,usize> source_child;
    cfn<void,address,address,Translation,address> elements;
};

extern "C" void translate_model(address value,address model,Translation context,TranslateHost host) on cpu
    requires nonzero(host.payloads.count) requires nonzero(host.payloads.child) requires nonzero(host.payloads.clear)
    requires nonzero(host.bind_value) requires nonzero(host.finish_value)
    requires nonzero(host.capture_root) requires nonzero(host.capture_length)
    requires nonzero(host.residency) requires nonzero(host.element_residency)
    requires nonzero(host.prefixes) requires nonzero(host.count)
    requires nonzero(host.source_child) requires nonzero(host.elements);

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
