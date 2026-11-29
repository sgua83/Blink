module bootstrap.native_model;
enum Kind:u32 {Unit=0;Value=1;Owned=2;Data=3;};
struct Cursor {u32 phase;u64 index;};
struct Step<T> {Cursor cursor;T need;};
enum RebindNeed:u32 {Value=0;Owned=1;OwnedPlace=2;Root=3;Length=4;DataPlace=5;Inspect=6;Aggregate=7;Variant=8;Next=9;Complete=10;};
struct RebindFacts {Kind kind;u32 variant;u32 present;u64 payloads;};
enum ValueNeed:u32 {Proof=0;Constant=1;Known=2;Uniform=3;Complete=4;};
enum TranslateNeed:u32 {Scalar=0;Root=1;Length=2;RootProof=3;LengthProof=4;Residency=5;Prefixes=6;Count=7;Elements=8;Inspect=9;Payload=10;Clear=11;Next=12;Complete=13;};
struct TranslateFacts {Kind kind;Kind model;u32 present;u32 model_present;u64 payloads;u64 model_payloads;};
struct Component {u32 word;u32 size;};
struct ProjectionHost {
 cfn<u64,address> count;
 cfn<Component,address,u64> component;
 cfn<u64,address,u64> reg;
 cfn<void,address,u64> append;
};
extern "C" Cursor start() on cpu;
extern "C" Step<RebindNeed> rebind_step(Cursor state,RebindFacts facts) on cpu;
extern "C" Step<ValueNeed> value_step(Cursor state,u32 constant) on cpu;
extern "C" Step<TranslateNeed> translate_step(Cursor state,TranslateFacts facts) on cpu;
extern "C" void project(address parent,address child,address value,u32 offset,address output,ProjectionHost host) on cpu
 requires nonzero(host.count) requires nonzero(host.component) requires nonzero(host.reg) requires nonzero(host.append);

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
    cfn<PublicContractModel,address> model;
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
extern "C" void project_public_models(address roots,u64 parameters,u64 count,address normal,PublicProjectionHost host) on cpu
    requires nonzero(host.root) requires nonzero(host.model) requires nonzero(host.elements)
    requires nonzero(host.payload) requires nonzero(host.value) requires nonzero(host.dataset)
    requires nonzero(host.parameter) requires nonzero(host.input_dataset) requires nonzero(host.registers)
    requires nonzero(host.component) requires nonzero(host.scalar)
    requires nonzero(host.residency) requires nonzero(host.prefixes) requires nonzero(host.condition);
