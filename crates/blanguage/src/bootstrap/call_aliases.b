module bootstrap.call_aliases;
import bootstrap.fact_key;

bool incompatible(AliasArgument a, AliasArgument b) on cpu {
 bool value_a = a.access == AliasAccess::Value;
 bool value_b = b.access == AliasAccess::Value;
 bool atomic_a = a.access == AliasAccess::Atomic;
 bool atomic_b = b.access == AliasAccess::Atomic;
 return a.access == AliasAccess::Write || a.access == AliasAccess::InOut
  || b.access == AliasAccess::Write || b.access == AliasAccess::InOut
  || (value_a && (a.declared_dataset != 0 || a.owned_value != 0))
  || (value_b && (b.declared_dataset != 0 || b.owned_value != 0))
  || (a.declared_dataset != 0 && b.declared_dataset != 0 && atomic_a != atomic_b);
}
extern "C" u32 identities_overlap(IdentitySpan a, IdentitySpan b) on cpu {
 u64 i = 0u64;
 while (i < a.count) {
  address left = unsafe_address(address_bits(a.values) + i * size_of<NumericIdentity>());
  u64 j = 0u64;
  while (j < b.count) {
   address right = unsafe_address(address_bits(b.values) + j * size_of<NumericIdentity>());
   if (order_identity(left, right) == 0) { return 1; }
   j += 1u64;
  }
  i += 1u64;
 }
 return 0;
}
u32 stored_word(FieldSpan fields, u64 index) on cpu {
 return unsafe_position<u32>(unsafe_address(address_bits(fields.stored) + index * size_of<u32>()));
}
struct StageWord { u32 start; u32 end; };
StageWord stage_word(FieldSpan fields, u64 index, cfn<FieldWord,address,u64> component) on cpu
 requires nonzero(component) {
 FieldWord word = component(fields.layout, index);
 u32 start = address_bits(fields.stored) == 0u64 ? fields.offset + word.offset : stored_word(fields, index);
 return StageWord(start, start + word.bytes);
}
u32 region_word(FieldSpan fields, u64 index, cfn<FieldWord,address,u64> component) on cpu
 requires nonzero(component) {
 if (address_bits(fields.stored) != 0u64) { return stored_word(fields, index); }
 return fields.offset + component(fields.layout, index).offset;
}
u32 overlaps(AliasArgument first, AliasArgument second, address arguments, u64 a, u64 b,
 cfn<FieldWord,address,u64> component,
 cfn<u32,address,address> place_overlap,
 cfn<u32,address,u64,u64> handles_overlap) on cpu
 requires nonzero(component)
 requires nonzero(place_overlap)
 requires nonzero(handles_overlap) {
 if (first.stage_dataset != 0 || second.stage_dataset != 0) {
  if (first.stage_present != 0 && second.stage_present != 0) {
   if (first.stage_binding != second.stage_binding) { return 0; }
   u64 i = 0u64;
   while (i < first.stage_fields.count) {
    StageWord word = stage_word(first.stage_fields, i, component);
    u64 j = 0u64;
    while (j < second.stage_fields.count) {
     StageWord other = stage_word(second.stage_fields, j, component);
     if (word.start < other.end && other.start < word.end) { return 1; }
     j += 1u64;
    }
    i += 1u64;
   }
   return 0;
  }
 }
 if ((first.reference != 0 || second.reference != 0)
  && address_bits(first.place) != 0u64 && address_bits(second.place) != 0u64
  && place_overlap(first.place, second.place) != 0) { return 1; }
 if (first.region_present != 0 && second.region_present != 0) {
  if (identities_overlap(first.region_sources, second.region_sources) == 0) { return 0; }
  u64 i = 0u64;
  while (i < first.region_fields.count) {
   u32 word = region_word(first.region_fields, i, component);
   u64 j = 0u64;
   while (j < second.region_fields.count) {
    if (word == region_word(second.region_fields, j, component)) { return 1; }
    j += 1u64;
   }
   i += 1u64;
  }
  return 0;
 }
 return handles_overlap(arguments, a, b);
}
extern "C" u64 first_conflict(address entries, u64 count, address arguments,
 cfn<FieldWord,address,u64> component,
 cfn<u32,address,address> place_overlap,
 cfn<u32,address,u64,u64> handles_overlap) on cpu
 requires nonzero(component)
 requires nonzero(place_overlap)
 requires nonzero(handles_overlap) {
 u64 index = 0u64;
 while (index < count) {
  AliasArgument first = unsafe_position<AliasArgument>(unsafe_address(address_bits(entries) + index * size_of<AliasArgument>()));
  u64 other = 0u64;
  while (other < index) {
   AliasArgument before = unsafe_position<AliasArgument>(unsafe_address(address_bits(entries) + other * size_of<AliasArgument>()));
   if (incompatible(first, before) && overlaps(first, before, arguments, index, other, component, place_overlap, handles_overlap) != 0) {
    return index;
   }
   other += 1u64;
  }
  index += 1u64;
 }
 return count;
}
