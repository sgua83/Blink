module bootstrap.native_model;
import bootstrap.contract_codec;
import bootstrap.condition_contract;
import bootstrap.element_proofs;

import codec.type_layout;

enum NativeModelKind:u32 { Unit=0; Value=1; Dataset=2; Owned=3; };
enum ModelRebind:u32 { Projected=0; Moved=1; Storage=2; };

struct ComponentLayout { usize stride; usize scalar; usize word; };

struct ModelNode {
    NativeModelKind kind;
    u32 reserved;
    address ty;
    address regs;
    address payloads;
    usize payload_count;
};

enum RebindAction:u32 {
    SetValueRegs=0; ClearOwnerPlace=1; SetDatasetLength=2; MoveDatasetRoot=3;
    ClearDatasetPlace=4; ClearDatasetInit=5; SetDatasetRoot=6;
    CaptureDatasetRoot=7; CaptureDatasetLength=8;
};

extern "C" void rebind_model(address value, address registers, usize register_count, ModelRebind mode,
    ComponentLayout layout, FieldHost fields,
    cfn<ModelNode,address> inspect,
    cfn<address,address,address> components,
    cfn<void,RebindAction,address,usize,usize> apply) on cpu
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part)
    requires nonzero(inspect) requires nonzero(components) requires nonzero(apply);

struct Translation { address bindings; u32 stored; u32 element_residency; };

enum TranslateAction:u32 {
    BindValue=0; BindDataset=1; Residency=2; ElementResidency=3;
    Prefixes=4; CopyCount=5; Elements=6; ClearPayload=7;
};

extern "C" void translate_model(address value, address model, Translation context,
    cfn<ModelNode,address> inspect,
    cfn<void,TranslateAction,address,address,Translation> apply) on cpu
    requires nonzero(inspect) requires nonzero(apply);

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
struct PublicParameter {
    address components;
    address name;
    u64 name_len;
    u64 count;
    u32 kind;
};
struct PublicValueRegisters { address components; address data; u64 count; u64 component_count; };
struct PublicProjectionHost {
    address descriptions;
    usize component_stride;
    usize prefix_stride;
    usize prefix_value;
    cfn<address,address,u64> root;
    cfn<PublicContractModel,address> owned_model;
    cfn<PublicContractModel,address> dataset_model;
    cfn<PublicParameter,address,u64> parameter;
    cfn<PublicValueRegisters,address> registers;
    cfn<void,address,address> value;
    cfn<void,address,address,address> dataset;
    cfn<void,address,address> residency;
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
    cfn<void,address,address> element_proof;
};

extern "C" void project_public_contract(address roots,u64 parameters,u64 count,address normal,
    PublicContractFields fields,PublicContractHost host) on cpu
    requires nonzero(host.models.root) requires nonzero(host.models.owned_model) requires nonzero(host.models.dataset_model)
    requires nonzero(host.models.value) requires nonzero(host.models.dataset)
    requires nonzero(host.models.parameter) requires nonzero(host.models.registers)
    requires nonzero(host.models.residency)
    requires nonzero(host.initialization.origin) requires nonzero(host.initialization.borrow)
    requires nonzero(host.residency) requires nonzero(host.accesses) requires nonzero(host.element_proof);

struct ResidencyCallLayout { u64 stride; u64 arguments; u64 bindings; u64 path; };

struct ResidencyNormalizationHost {
    usize origin_arguments;
    usize origin_bindings;
    cfn<void,address,address> origins;
    cfn<void,address,address> arguments;
    cfn<void,address,address> bindings;
};

extern "C" void normalize_residency_value(address normal,address residency,ResidencyNormalizationHost host) on cpu
    requires nonzero(host.origins);
extern "C" void normalize_residency_arguments(address normal,address cursor,
    cfn<address,address> next,ResidencyNormalizationHost host) on cpu
    requires nonzero(next) requires nonzero(host.origins);
extern "C" void normalize_residency_origins(address normal,address cursor,
    cfn<address,address> next,cfn<void,address> publish,
    ResidencyNormalizationHost host) on cpu
    requires nonzero(next) requires nonzero(publish) requires nonzero(host.arguments) requires nonzero(host.bindings);
extern "C" void normalize_residency_calls(address normal,address calls,u64 count,ResidencyCallLayout layout,
    ResidencyNormalizationHost host) on cpu
    requires nonzero(host.arguments) requires nonzero(host.bindings);

enum CleanupInput:u32 {Dataset=0; Owned=1; Value=2;};
extern "C" CleanupInput prepare_cleanup_input(address context,u32 dataset,u32 owns,
    address components,usize stride,usize scalar_offset,usize count,address out_regs,
    cfn<usize,address,u8> emit_register) on cpu requires nonzero(emit_register);
