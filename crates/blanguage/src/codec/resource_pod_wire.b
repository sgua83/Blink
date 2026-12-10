module codec.resource_pod_wire;

extern "C" void pod_write_u32_word(
    u32 value,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append) {
    word(value, output, append);
}

extern "C" ReadStatus pod_read_access(Bytes input, inout u64 position, inout u32 output) on cpu {
    ReadValue tag = fixed_value(input, position, 4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 4u64) { return ReadStatus::Access; }
    output = u32(tag.value);
    return ReadStatus::Success;
}

extern "C" ReadStatus pod_read_target(Bytes input, inout u64 position, inout u32 output) on cpu {
    ReadValue tag = fixed_value(input, position, 4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 2u64) { return ReadStatus::Target; }
    output = u32(tag.value);
    return ReadStatus::Success;
}

extern "C" ReadStatus pod_read_contract_kind(Bytes input, inout u64 position, inout u32 output) on cpu {
    ReadValue tag = fixed_value(input, position, 4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 1u64) { return ReadStatus::ContractContractKind; }
    output = u32(tag.value);
    return ReadStatus::Success;
}

extern "C" ReadStatus pod_read_texture_dimension(Bytes input, inout u64 position, inout u32 output) on cpu {
    ReadValue tag = fixed_value(input, position, 4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value != 2u64 && tag.value != 3u64) { return ReadStatus::ContractTextureDimension; }
    output = u32(tag.value);
    return ReadStatus::Success;
}

extern "C" ReadStatus pod_read_texture_format(Bytes input, inout u64 position, inout u32 output) on cpu {
    ReadValue tag = fixed_value(input, position, 4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 7u64) { return ReadStatus::ContractTextureFormat; }
    output = u32(tag.value);
    return ReadStatus::Success;
}

extern "C" ReadStatus pod_read_texture_binding_kind(Bytes input, inout u64 position, inout u32 output) on cpu {
    ReadValue tag = fixed_value(input, position, 4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value < 2u64 || tag.value > 4u64) { return ReadStatus::ContractTextureDimension; }
    output = u32(tag.value);
    return ReadStatus::Success;
}

extern "C" ReadStatus pod_read_call_parameter_kind_tag(Bytes input, inout u64 position, inout u32 output) on cpu {
    ReadValue tag = fixed_value(input, position, 4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 1u64) { return ReadStatus::ContractCallParameterKind; }
    output = u32(tag.value);
    return ReadStatus::Success;
}

extern "C" void pod_write_scalar(
    u8 value,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append) {
    word(u32(value), output, append);
}

extern "C" ReadStatus pod_read_scalar(Bytes input, inout u64 position, inout u8 output) on cpu {
    ReadScalar value = read_scalar(input, position);
    if (value.status != ReadStatus::Success) { return value.status; }
    output = u8(u32(value.value));
    return ReadStatus::Success;
}

extern "C" void pod_write_range_result(
    address value,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append) {
    u32 tag = unsafe_position<u32>(value);
    if (tag == 0) {
        word(0, output, append);
        return;
    }
    PodRangeResult entry = unsafe_position<PodRangeResult>(value);
    word(1, output, append);
    wide(entry.words, output, append);
}

extern "C" ReadStatus pod_read_range_result(
    Bytes input,
    inout u64 position,
    inout PodRangeResult output
) on cpu {
    ReadValue tag = fixed_value(input, position, 4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value == 0u64) {
        output = PodRangeResult(0, 0, 0u64);
        return ReadStatus::Success;
    }
    if (tag.value == 1u64) {
        ReadValue words = fixed_value(input, position, 8);
        if (words.status != ReadStatus::Success) { return words.status; }
        output = PodRangeResult(1, 0, words.value);
        return ReadStatus::Success;
    }
    return ReadStatus::ResourceRangeResult;
}

extern "C" void pod_write_prefix_count(
    read PodPrefixCount value,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append) {
    wide(value.binding, output, append);
    word(value.word, output, append);
}

extern "C" ReadStatus pod_read_prefix_count(
    Bytes input,
    inout u64 position,
    inout PodPrefixCount output
) on cpu {
    ReadValue binding = fixed_value(input, position, 8);
    if (binding.status != ReadStatus::Success) { return binding.status; }
    ReadValue word_val = fixed_value(input, position, 4);
    if (word_val.status != ReadStatus::Success) { return word_val.status; }
    output = PodPrefixCount(binding.value, u32(word_val.value));
    return ReadStatus::Success;
}

extern "C" void pod_write_element_fact_index(
    u64 binding,
    u32 offset,
    u64 target,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append) {
    word(1, output, append);
    wide(binding, output, append);
    word(offset, output, append);
    wide(target, output, append);
}

extern "C" ReadStatus pod_read_element_fact(
    Bytes input,
    inout u64 position,
    inout u32 is_index,
    inout u64 binding,
    inout u32 offset,
    inout u64 target
) on cpu {
    ReadValue tag = fixed_value(input, position, 4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value == 0u64) {
        is_index = 0;
        return ReadStatus::Success;
    }
    if (tag.value == 1u64) {
        ReadValue b = fixed_value(input, position, 8);
        if (b.status != ReadStatus::Success) { return b.status; }
        ReadValue o = fixed_value(input, position, 4);
        if (o.status != ReadStatus::Success) { return o.status; }
        ReadValue t = fixed_value(input, position, 8);
        if (t.status != ReadStatus::Success) { return t.status; }
        is_index = 1;
        binding = b.value;
        offset = u32(o.value);
        target = t.value;
        return ReadStatus::Success;
    }
    return ReadStatus::ContractElementFact;
}
