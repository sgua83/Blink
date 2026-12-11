module bootstrap.stage_fusion;
import bootstrap.ir_reduction;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.proof_facts;
import bootstrap.stage_fusion_tiles;
import bootstrap.stage_fusion_state;
import bootstrap.stage_fusion_value;
import blink.windows.native_rows;

u64 binding_at(address data, u64 index) on cpu {
    return unsafe_position<u64>(unsafe_address(address_bits(data) + index * 8u64));
}

extern "C" u64 merge_bindings(address output, u64 left_count, BindingSpan right) on cpu {
    u64 left_at = left_count;
    u64 right_at = right.count;
    u64 write_at = left_count + right.count;
    while (left_at != 0u64 && right_at != 0u64) {
        u64 left = binding_at(output, left_at - 1u64);
        u64 next = binding_at(right.data, right_at - 1u64);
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
            binding_at(right.data, right_at);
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
        copy_bytes(output, first, (left_count + right.count - start) * size_of<u64>());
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
        let guarantee = field(span_item_at(items, index), kind);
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

extern "C" TileUsageResult collect_tile_usage(TileUsageInput input) on cpu
    requires nonzero(input.source.fields.inspect) {
    return impl_collect_tile_usage(input);
}

extern "C" void release_tile_uses(address uses) on cpu {
    impl_release_tile_uses(uses);
}

extern "C" StageTileLayoutResult place_stage_tile_layout(Span code, StorageHost source, u32 wide, u32 publish) on cpu
    requires nonzero(source.fields.inspect) {
    return impl_place_stage_tile_layout(code, source, wide, publish);
}

extern "C" void release_placed_words(address words) on cpu {
    impl_release_placed_words(words);
}

extern "C" u64 value_root(address values, u64 reg) on cpu {
    return vf_value_root(values, reg);
}

extern "C" void value_block(VfBlockInput input, VfHost host, VfOriginWriter writer, VfInputOrigins origins) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.pair_origin)
    requires nonzero(host.capture_origin) requires nonzero(host.discard_origin)
    requires nonzero(host.instruction_span) requires nonzero(host.truncate)
    requires nonzero(writer.collect) requires nonzero(writer.attach)
    requires nonzero(origins.accept) requires nonzero(origins.finish_input) {
    impl_value_block(input, host, writer, origins);
}

extern "C" ReductionEnds prepare_reduction(ReductionInput input, ReductionHost kernel, ReductionConsumer consumer,
    cfn<VfReductionRows,address> ensures memory(read) flow_rows, cfn<void,address,address> move_part,
    VfHost host, VfOriginWriter writer, VfInputOrigins origins) on cpu
    requires nonzero(move_part) requires nonzero(kernel.clone)
    requires nonzero(kernel.push_root) requires nonzero(kernel.open_part)
    requires nonzero(kernel.hoist) requires nonzero(kernel.close_part) requires nonzero(flow_rows)
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.pair_origin)
    requires nonzero(host.capture_origin) requires nonzero(host.discard_origin)
    requires nonzero(host.instruction_span) requires nonzero(host.truncate)
    requires nonzero(writer.collect) requires nonzero(writer.attach)
    requires nonzero(origins.accept) requires nonzero(origins.finish_input) {
    return impl_prepare_reduction(input, kernel, consumer, flow_rows, move_part, host, writer, origins);
}
