module bootstrap.call_arguments_types;

bool reads(CallAccess access) on cpu {return access==CallAccess::Read||access==CallAccess::InOut||access==CallAccess::Atomic;}
bool writes(CallAccess access) on cpu {return access==CallAccess::Write||access==CallAccess::InOut||access==CallAccess::Atomic;}
u32 part_word(PartSlice parts, usize slot) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(parts.data) + slot * parts.stride + parts.word_offset));
}
u32 part_scalar_size(PartSlice parts, usize slot) on cpu {
    u8 scalar = unsafe_position<u8>(unsafe_address(address_bits(parts.data) + slot * parts.stride + parts.scalar_offset));
    if (scalar == u8(7) || scalar == u8(8)) { return 1; }
    if (scalar == u8(9) || scalar == u8(10)) { return 2; }
    if (scalar >= u8(4) && scalar <= u8(6)) { return 8; }
    return 4;
}
