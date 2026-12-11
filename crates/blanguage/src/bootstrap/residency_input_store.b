module bootstrap.residency_input_store;
import blink.windows.native_rows;
import bootstrap.fact_key;
import bootstrap.contract_codec;
import codec.builtin_type;
import codec.value_wire;

struct OperandSelectorLayout {
    u32 tag;
    OperandKey operand;
};

i32 cmp_u32(u32 a, u32 b) on cpu {
    if (a < b) { return i32(-1); }
    if (a > b) { return i32(1); }
    return i32(0);
}

i32 cmp_u64(u64 a, u64 b) on cpu {
    if (a < b) { return i32(-1); }
    if (a > b) { return i32(1); }
    return i32(0);
}

address part_at(address data, u64 index) on cpu {
    return unsafe_address(address_bits(data) + index * size_of<ResidencyPart>());
}

address part_selector_slot(address part) on cpu {
    return unsafe_address(address_bits(part) + 32u64);
}

extern "C" i32 residency_part_compare(address left, address right) on cpu {
    let a = unsafe_position<ResidencyPart>(left);
    let b = unsafe_position<ResidencyPart>(right);
    if (a.tag != b.tag) { return cmp_u32(a.tag, b.tag); }
    if (a.tag == 0) { return cmp_u64(a.first, b.first); }
    if (a.tag == 1) { return i32(0); }
    u32 ap = u32(a.first);
    u32 bp = u32(b.first);
    if (ap != bp) { return cmp_u32(ap, bp); }
    if (ap == 0) { return i32(0); }
    return order_selector(part_selector_slot(left), part_selector_slot(right));
}

extern "C" void residency_part_write(address source, address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    let part = unsafe_position<ResidencyPart>(source);
    word(part.tag, output, append);
    if (part.tag == 0) {
        wide(part.first, output, append);
    } else if (part.tag == 2) {
        u32 present = u32(part.first);
        byte(present != 0 ? u8(1) : u8(0), output, append);
        if (present != 0) {
            numeric_write_selection_key(part_selector_slot(source), output, append);
        }
    }
}

extern "C" ReadStatus residency_part_read(Bytes input, inout u64 position, address output) on cpu {
    let raw_tag = fixed_value(input, position, 4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 2u64) { return ReadStatus::ContractResidencyPart; }
    if (raw_tag.value == 0u64) {
        let value = fixed_value(input, position, 8);
        if (value.status != ReadStatus::Success) { return value.status; }
        ResidencyPart part = ResidencyPart(0, 0, 0u64, value.value, 0u64,
            array<u64, 10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
        unsafe_position<ResidencyPart>(output) = part;
        return ReadStatus::Success;
    }
    if (raw_tag.value == 1u64) {
        ResidencyPart part = ResidencyPart(1, 0, 0u64, 0u64, 0u64,
            array<u64, 10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
        unsafe_position<ResidencyPart>(output) = part;
        return ReadStatus::Success;
    }
    let present = read_boolean(input, position);
    if (present.status != ReadStatus::Success) { return present.status; }
    ResidencyPart part = ResidencyPart(2, 0, 0u64, present.value, 0u64,
        array<u64, 10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
    if (present.value != 0u64) {
        let s = numeric_read_selection_key(input, position, part_selector_slot(address_of(part)));
        if (s != ReadStatus::Success) { return s; }
    }
    unsafe_position<ResidencyPart>(output) = part;
    return ReadStatus::Success;
}

extern "C" void residency_part_element_index(u64 ordinal, address output) on cpu {
    let id = NumericIdentity(IdentityKind::ElementIndex, ordinal, 0u64, 0u64);
    let operand = NumericOperand(OperandKind::Value, id, BuiltinScalar::U32, 0u64);
    let sel = OperandSelectorLayout(0, make_key_operand(operand));
    ResidencyPart part = ResidencyPart(2, 0, 0u64, 1u64, 0u64,
        array<u64, 10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
    copy_bytes(part_selector_slot(address_of(part)), address_of(sel), size_of<OperandSelectorLayout>());
    unsafe_position<ResidencyPart>(output) = part;
}

void ensure_parts_capacity(inout Rows rows, u64 needed) on cpu {
    if (needed <= rows.capacity) { return; }
    u64 cap = rows.capacity == 0u64 ? 4u64 : rows.capacity;
    while (cap < needed) { cap = cap * 2u64; }
    u64 bytes = cap * size_of<ResidencyPart>();
    rows.data = rows.capacity == 0u64 ? alloc_bytes(bytes) : realloc_bytes(rows.data, bytes);
    rows.capacity = cap;
}

extern "C" void residency_parts_drop(address rows_ptr) on cpu {
    let rows = unsafe_position<Rows>(rows_ptr);
    if (rows.data != address()) { free_bytes(rows.data); }
    unsafe_position<Rows>(rows_ptr) = empty_rows();
}

extern "C" void residency_parts_clone(address source_ptr, address output_ptr) on cpu {
    let src = unsafe_position<Rows>(source_ptr);
    if (src.count == 0u64) {
        unsafe_position<Rows>(output_ptr) = empty_rows();
        return;
    }
    u64 bytes = src.count * size_of<ResidencyPart>();
    address buf = alloc_bytes(bytes);
    copy_bytes(buf, src.data, bytes);
    unsafe_position<Rows>(output_ptr) = Rows(buf, src.count, src.count);
}

extern "C" void residency_parts_push(address rows_ptr, address part) on cpu {
    Rows rows = unsafe_position<Rows>(rows_ptr);
    ensure_parts_capacity(rows, rows.count + 1u64);
    copy_bytes(part_at(rows.data, rows.count), part, size_of<ResidencyPart>());
    rows.count += 1u64;
    unsafe_position<Rows>(rows_ptr) = rows;
}

extern "C" void residency_parts_extend(address rows_ptr, address parts, u64 count) on cpu {
    if (count == 0u64) { return; }
    Rows rows = unsafe_position<Rows>(rows_ptr);
    ensure_parts_capacity(rows, rows.count + count);
    copy_bytes(part_at(rows.data, rows.count), parts, count * size_of<ResidencyPart>());
    rows.count += count;
    unsafe_position<Rows>(rows_ptr) = rows;
}

extern "C" void residency_parts_truncate(address rows_ptr, u64 count) on cpu {
    Rows rows = unsafe_position<Rows>(rows_ptr);
    if (count < rows.count) {
        rows.count = count;
        unsafe_position<Rows>(rows_ptr) = rows;
    }
}

extern "C" i32 residency_parts_compare(address left_data, u64 left_count, address right_data, u64 right_count) on cpu {
    u64 limit = left_count < right_count ? left_count : right_count;
    u64 index = 0u64;
    while (index < limit) {
        i32 c = residency_part_compare(part_at(left_data, index), part_at(right_data, index));
        if (c != i32(0)) { return c; }
        index += 1u64;
    }
    return cmp_u64(left_count, right_count);
}

extern "C" u64 residency_parts_project(address parts, u64 count, ResidencyInputMode mode, u64 base, address output_rows) on cpu {
    if (count == 0u64) { return 0u64; }
    Rows rows = unsafe_position<Rows>(output_rows);
    u64 start = rows.count;
    ensure_parts_capacity(rows, start + count);
    u64 index = count;
    u64 ordinal = base;
    while (index != 0u64) {
        index -= 1u64;
        address part = part_at(parts, index);
        ResidencyInputPart kind = unsafe_position<ResidencyInputPart>(part);
        u32 action = 0;
        if (kind != ResidencyInputPart::Field) {
            if (mode == ResidencyInputMode::Family) { action = 1; }
            if (mode == ResidencyInputMode::FamilyModel || kind == ResidencyInputPart::Family &&
                (mode == ResidencyInputMode::Model || mode == ResidencyInputMode::ScopedModel)) {
                action = 2;
            }
        }
        address dst = part_at(rows.data, start + index);
        if (action == 0) {
            copy_bytes(dst, part, size_of<ResidencyPart>());
        } else if (action == 1) {
            zero_bytes(dst, size_of<ResidencyPart>());
            unsafe_position<u32>(dst) = u32(ResidencyInputPart::Family);
        } else {
            residency_part_element_index(ordinal, dst);
        }
        if (kind != ResidencyInputPart::Field &&
            (mode != ResidencyInputMode::ScopedModel || kind == ResidencyInputPart::Family)) {
            ordinal += 1u64;
        }
    }
    rows.count = start + count;
    unsafe_position<Rows>(output_rows) = rows;
    return ordinal - base;
}

extern "C" void residency_input_drop(address input) on cpu {
    let value = unsafe_position<ResidencyInput>(input);
    Rows fields = value.fields;
    residency_parts_drop(address_of(fields));
    unsafe_position<ResidencyInput>(input) = ResidencyInput(value.parameter, fields);
}

extern "C" void residency_input_clone(address source, address output) on cpu {
    let src = unsafe_position<ResidencyInput>(source);
    Rows src_fields = src.fields;
    Rows dst_fields = empty_rows();
    residency_parts_clone(address_of(src_fields), address_of(dst_fields));
    unsafe_position<ResidencyInput>(output) = ResidencyInput(src.parameter, dst_fields);
}

extern "C" i32 residency_input_compare(address left, address right) on cpu {
    let a = unsafe_position<ResidencyInput>(left);
    let b = unsafe_position<ResidencyInput>(right);
    if (a.parameter != b.parameter) { return cmp_u64(a.parameter, b.parameter); }
    return residency_parts_compare(a.fields.data, a.fields.count, b.fields.data, b.fields.count);
}

extern "C" u64 residency_input_depth(address parts, u64 count) on cpu {
    u64 depth = 0u64;
    u64 index = 0u64;
    while (index < count) {
        if (unsafe_position<ResidencyInputPart>(part_at(parts, index)) != ResidencyInputPart::Field) {
            depth += 1u64;
        }
        index += 1u64;
    }
    return depth;
}

extern "C" u32 residency_input_starts_with(address value_ptr, address prefix_ptr) on cpu {
    let value = unsafe_position<ResidencyInput>(value_ptr);
    let prefix = unsafe_position<ResidencyInput>(prefix_ptr);
    if (value.parameter != prefix.parameter || value.fields.count < prefix.fields.count) { return 0; }
    u64 index = 0u64;
    while (index < prefix.fields.count) {
        if (residency_part_compare(part_at(value.fields.data, index), part_at(prefix.fields.data, index)) != i32(0)) {
            return 0;
        }
        index += 1u64;
    }
    return 1;
}

extern "C" void residency_input_write(address source, address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    let input = unsafe_position<ResidencyInput>(source);
    wide(input.parameter, output, append);
    wide(input.fields.count, output, append);
    u64 index = 0u64;
    while (index < input.fields.count) {
        residency_part_write(part_at(input.fields.data, index), output, append);
        index += 1u64;
    }
}

extern "C" ReadStatus residency_input_read(Bytes input, inout u64 position, address output) on cpu {
    let param = fixed_value(input, position, 8);
    if (param.status != ReadStatus::Success) { return param.status; }
    let count = fixed_value(input, position, 8);
    if (count.status != ReadStatus::Success) { return count.status; }
    if (count.value > (input.count - position) / 4u64) { return ReadStatus::Truncated; }
    Rows fields = empty_rows();
    if (count.value != 0u64) {
        ensure_parts_capacity(fields, count.value);
        u64 index = 0u64;
        while (index < count.value) {
            let s = residency_part_read(input, position, part_at(fields.data, index));
            if (s != ReadStatus::Success) {
                residency_parts_drop(address_of(fields));
                return s;
            }
            fields.count = index + 1u64;
            index += 1u64;
        }
    }
    residency_input_drop(output);
    unsafe_position<ResidencyInput>(output) = ResidencyInput(param.value, fields);
    return ReadStatus::Success;
}
