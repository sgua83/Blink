module bootstrap.stage_fusion;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import blink.windows.native_rows;

struct NativePrefixCount { usize binding; u32 word; };
struct NativeElementFactHead { u32 tag; usize binding; u32 offset; u8 scalar; };
struct StageGuarantee { u64 binding; u64 start; u64 end; };

u64 binding_at(address data, u64 index) on cpu {
    return unsafe_position<u64>(unsafe_address(address_bits(data) + index * 8u64));
}

u64 guarantee_scalar_bytes(u8 scalar) on cpu {
    if (scalar == u8(7) || scalar == u8(8)) { return 1u64; }
    if (scalar == u8(9) || scalar == u8(10)) { return 2u64; }
    if (scalar == u8(4) || scalar == u8(5) || scalar == u8(6)) { return 8u64; }
    return 4u64;
}

extern "C" u64 merge_bindings(address output, u64 left_count, address right, u64 right_count) on cpu {
    u64 left_at = left_count;
    u64 right_at = right_count;
    u64 write_at = left_count + right_count;
    while (left_at != 0u64 && right_at != 0u64) {
        u64 left = binding_at(output, left_at - 1u64);
        u64 next = binding_at(right, right_at - 1u64);
        u64 binding = left;
        if (left >= next) { left_at -= 1u64; }
        if (left <= next) { right_at -= 1u64; binding = next; }
        write_at -= 1u64;
        unsafe_position<u64>(unsafe_address(address_bits(output) + write_at * 8u64)) = binding;
    }
    while (right_at != 0u64) {
        right_at -= 1u64;
        write_at -= 1u64;
        unsafe_position<u64>(unsafe_address(address_bits(output) + write_at * 8u64)) =
            binding_at(right, right_at);
    }
    while (left_at != 0u64 && write_at != left_at) {
        left_at -= 1u64;
        write_at -= 1u64;
        unsafe_position<u64>(unsafe_address(address_bits(output) + write_at * 8u64)) =
            binding_at(output, left_at);
    }
    u64 start = write_at - left_at;
    if (start != 0u64) {
        address first = unsafe_address(address_bits(output) + start * size_of<u64>());
        copy_bytes(output, first, (left_count + right_count - start) * size_of<u64>());
    }
    return start;
}

bool overwrites_stage_guarantee(address writes, StageGuarantee guarantee,
    cfn<WriteEnd,address,u64,u64> seek, cfn<WriteEnd,address> next) on cpu
    requires nonzero(seek) requires nonzero(next) {
    WriteEnd write = seek(writes, guarantee.binding, guarantee.end);
    while (write.present != 0) {
        if (u64(write.end) > guarantee.start) { return true; }
        write = next(writes);
    }
    return false;
}

u64 retain_prefix_guarantees(address writes, Span items, usize count_offset,
    cfn<WriteEnd,address,u64,u64> seek, cfn<WriteEnd,address> next) on cpu
    requires nonzero(seek) requires nonzero(next) {
    u64 retained = 0u64;
    u64 index = 0u64;
    while (index < items.count) {
        address row = unsafe_address(address_bits(items.data) + index * items.stride + count_offset);
        NativePrefixCount count = unsafe_position<NativePrefixCount>(row);
        u64 start = u64(count.word);
        if (!overwrites_stage_guarantee(writes, StageGuarantee(count.binding, start, start + 4u64), seek, next)) {
            if (index != retained) { swap_ir_rows(items, index, retained); }
            retained += 1u64;
        }
        index += 1u64;
    }
    return retained;
}

u64 retain_element_guarantees(address writes, Span items,
    cfn<WriteEnd,address,u64,u64> seek, cfn<WriteEnd,address> next) on cpu
    requires nonzero(seek) requires nonzero(next) {
    u64 retained = 0u64;
    u64 index = 0u64;
    while (index < items.count) {
        address row = unsafe_address(address_bits(items.data) + index * items.stride);
        NativeElementFactHead fact = unsafe_position<NativeElementFactHead>(row);
        u64 start = u64(fact.offset);
        u64 bytes = fact.tag == 0 ? guarantee_scalar_bytes(fact.scalar) : 4u64;
        if (!overwrites_stage_guarantee(writes, StageGuarantee(fact.binding, start, start + bytes), seek, next)) {
            if (index != retained) { swap_ir_rows(items, index, retained); }
            retained += 1u64;
        }
        index += 1u64;
    }
    return retained;
}

extern "C" GuaranteeCounts retain_stage_guarantees(address writes, Span prefix, usize prefix_count_offset,
    Span element, cfn<WriteEnd,address,u64,u64> seek, cfn<WriteEnd,address> next) on cpu
    requires nonzero(seek) requires nonzero(next) {
    let kept_prefix = retain_prefix_guarantees(writes, prefix, prefix_count_offset, seek, next);
    let kept_element = retain_element_guarantees(writes, element, seek, next);
    return GuaranteeCounts(kept_prefix, kept_element);
}
