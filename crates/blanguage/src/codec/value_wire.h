module codec.value_wire;
import codec.builtin_type;

struct Bytes { address data; u64 count; };

enum ReadStatus:u32 { Success=0; Overflow=1; Truncated=2; Boolean=3; Scalar=4; Access=5; Target=6; Shape=7; Argument=8; Expression=9; Predicate=10; Condition=11; RustError=12; Identity=13; Operand=14; IntegerOperation=15; IntegerExpression=16; Comparison=17; FloatingForm=18; IndexDomain=19; Fact=20; ConditionVersion=21; ConditionNode=22; ContractAddressRoot=23; ContractInitializationSource=24; ContractElementFacts=25; ContractDataLayout=26; ContractReturned=27; ContractTaskProjection=28; ContractExclusion=29; ContractViewAccess=30; ContractResidencyPart=31; ContractResidencyOrigin=32; ContractResidency=33; ContractResidencyOutputKind=34; ContractTextureDimension=35; ContractTextureFormat=36; ContractElementFact=37; ContractCallParameterKind=38; ContractContractKind=39; ContractRelationOp=40; ContractOwnership=41; ContractAddressIdentity=42; ContractBorrowSource=43; ResourceSortOrder=44; ResourceCollectiveOperator=45; ResourceOperation=46; ResourceImage=47; ResourceLinkedImage=48; ResourceModuleTarget=49; ResourceNativeSymbol=50; ResourceRangeResult=51; ResourceContinuationCode=52; ResourceCpuStageCode=53;  };

struct ReadValue { u64 value;ReadStatus status; };

struct ReadScalar { BuiltinScalar value;ReadStatus status; };

struct ReadBytes { Bytes value;ReadStatus status; };

void byte(u8 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

void word(u32 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

void wide(u64 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

ReadValue fixed_value(Bytes input,inout u64 position,u32 bytes) on cpu requires range(bytes,1,8);

ReadValue read_boolean(Bytes input,inout u64 position) on cpu;

ReadBytes counted_bytes(Bytes input,inout u64 position) on cpu;

ReadScalar read_scalar(Bytes input,inout u64 position) on cpu;

// These are the named one-byte flags shared with the execution SDK.
// One byte per flag in the public C record.
struct SubgroupCapabilities { u8 basic; u8 vote; u8 arithmetic; u8 ballot; u8 shuffle; u8 shuffle_relative; u8 extended_types; };
struct DeviceRequirements { u8 ray_query; u8 float64; u8 integer8; u8 integer16; u8 atomic64; u8 shared_atomic64; u8 float32_preserve; u8 float64_preserve; u8 sorting; u8 maximal_reconvergence; u8 texture_indexing; u8 position_fetch; SubgroupCapabilities subgroup; };

extern "C" void contract_write_subgroup_capabilities(read SubgroupCapabilities value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" ReadStatus contract_read_subgroup_capabilities(Bytes input,inout u64 position,inout SubgroupCapabilities output) on cpu;

extern "C" void union_device_requirements(inout DeviceRequirements existing, read DeviceRequirements required) on cpu;
extern "C" void contract_write_device_requirements(read DeviceRequirements value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" ReadStatus contract_read_device_requirements(Bytes input,inout u64 position,inout DeviceRequirements output) on cpu;
