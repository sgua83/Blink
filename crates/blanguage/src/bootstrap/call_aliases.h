module bootstrap.call_aliases;
enum AliasAccess:u32 { Value=0; Read=1; Write=2; InOut=3; Atomic=4; };
struct FieldSpan { address layout; address stored; u64 count; u32 offset; };
struct FieldWord { u32 offset; u32 bytes; };
struct IdentitySpan { address values; u64 count; };
struct AliasArgument {
 AliasAccess access; u32 declared_dataset; u32 stage_dataset; u32 reference;
 u32 owned_value; u32 stage_present; u32 region_present; u32 reserved;
 u64 stage_binding; address place;
 FieldSpan stage_fields; IdentitySpan region_sources; FieldSpan region_fields;
};
extern "C" u32 identities_overlap(IdentitySpan a, IdentitySpan b) on cpu;
extern "C" u64 first_conflict(address entries, u64 count, address arguments,
 cfn<FieldWord,address,u64> component,
 cfn<u32,address,address> place_overlap,
 cfn<u32,address,u64,u64> handles_overlap) on cpu
 requires nonzero(component)
 requires nonzero(place_overlap)
 requires nonzero(handles_overlap);
