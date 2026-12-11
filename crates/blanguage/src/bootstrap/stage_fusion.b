module bootstrap.stage_fusion;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import blink.windows.native_rows;

u64 binding_at(address data, u64 index) on cpu {
    return unsafe_position<u64>(unsafe_address(address_bits(data) + index * 8u64));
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

u64 retain_guarantee_kind(address writes, GuaranteeKind kind, Span items,
    cfn<StageGuarantee,address,GuaranteeKind> field, cfn<WriteEnd,address,u64,u64> seek,
    cfn<WriteEnd,address> next) on cpu
    requires nonzero(field) requires nonzero(seek) requires nonzero(next) {
    u64 retained = 0u64;
    u64 index = 0u64;
    while (index < items.count) {
        let guarantee = field(unsafe_address(address_bits(items.data) + index * items.stride), kind);
        if (!overwrites_stage_guarantee(writes, guarantee, seek, next)) {
            if (index != retained) { swap_ir_rows(items, index, retained); }
            retained += 1u64;
        }
        index += 1u64;
    }
    return retained;
}

extern "C" GuaranteeCounts retain_stage_guarantees(address writes, Span prefix, Span element,
    cfn<StageGuarantee,address,GuaranteeKind> field, cfn<WriteEnd,address,u64,u64> seek,
    cfn<WriteEnd,address> next) on cpu
    requires nonzero(field) requires nonzero(seek) requires nonzero(next) {
    let kept_prefix = retain_guarantee_kind(writes, GuaranteeKind::Prefix, prefix, field, seek, next);
    let kept_element = retain_guarantee_kind(writes, GuaranteeKind::Element, element, field, seek, next);
    return GuaranteeCounts(kept_prefix, kept_element);
}
