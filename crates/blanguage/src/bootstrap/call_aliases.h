module bootstrap.call_aliases;
enum AliasAccess:u32 { Value=0; Read=1; Write=2; InOut=3; Atomic=4; };
struct ArgumentInfo {
 AliasAccess access;u32 declared_dataset;u32 stage_dataset;u32 reference;u32 owned_value;
};
struct FieldSpan {address layout;address stored;u64 count;u32 offset;};
struct FieldWord {u32 offset;u32 bytes;};
struct StageInfo {u32 present;u64 binding;FieldSpan fields;};
struct IdentitySpan {address values;u64 count;};
struct RegionInfo {u32 present;IdentitySpan sources;FieldSpan fields;};
struct AliasHost {
 cfn<ArgumentInfo,address,u64> argument;
 cfn<StageInfo,address,u64> stage;
 cfn<FieldWord,address,u64> component;
 cfn<u32,address,u64,u64> place_overlap;
 cfn<RegionInfo,address,u64> region;
 cfn<u32,address,u64,u64,cfn<u32,IdentitySpan,IdentitySpan>>
  requires nonzero(argument3) with_handles;
};
extern "C" u64 first_conflict(address context,u64 count,AliasHost host) on cpu
 requires nonzero(host.argument)
 requires nonzero(host.stage)
 requires nonzero(host.component)
 requires nonzero(host.place_overlap)
 requires nonzero(host.region)
 requires nonzero(host.with_handles);
