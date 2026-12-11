module codec.ir_fold_inspection;
import codec.ir_origin_store;

IrValue f_missing() on cpu { return IrValue(address(), 0u64, 0u64, ValueKind::Missing, 0); }
IrValue f_null() on cpu { return IrValue(address(), 0u64, 0u64, ValueKind::Null, 0); }
IrValue f_bool(u8 v) on cpu { return IrValue(address(), u64(v != u8(0) ? 1 : 0), 0u64, ValueKind::Boolean, 0); }
IrValue f_number(u64 n) on cpu { return IrValue(address(), n, 0u64, ValueKind::Number, 0); }
IrValue f_hex(u64 n) on cpu { return IrValue(address(), n, 0u64, ValueKind::Hex, 0); }
IrValue f_text(OriginRows rows) on cpu { return IrValue(rows.data, rows.count, 0u64, ValueKind::Text, 0); }
IrValue f_label(u32 role, u64 n) on cpu { return IrValue(address(), n, 0u64, ValueKind::Label, role); }
IrValue f_records(OriginRows rows, u64 stride, u32 role) on cpu {
    return IrValue(rows.data, rows.count, stride, ValueKind::RecordList, role);
}

IrFields f_origin(address origin, cfn<IrFields, IrValue> project) on cpu
    requires nonzero(project) {
    return project(IrValue(origin, 0u64, 0u64, ValueKind::Record, 52));
}

IrFields f_empty(u32 shape) on cpu {
    array<IrValue, 18> values;
    for (i in 0..18) { values[i] = f_missing(); }
    return IrFields(values, shape, 0);
}

IrFields f_row<const N: u32>(u32 shape, read array<IrValue, N> values) on cpu {
    IrFields out = f_empty(shape);
    for (i in 0..N) { out.values[i] = values[i]; }
    out.used = N;
    return out;
}

IrFields project_fold_anchor(u32 tag, address data, cfn<IrFields, IrValue> project) on cpu
    requires nonzero(project) {
    if (tag == 15) {
        NativeAnchorUnaryFold v = unsafe_position<NativeAnchorUnaryFold>(data);
        IrFields o = f_origin(address_of(unsafe_position<NativeAnchorUnaryFold>(data).origin), project);
        return f_row(174, array<IrValue, 7>(
            o.values[0], f_label(6, u64(v.operation)), f_label(0, u64(v.scalar)),
            f_hex(v.input_bits), f_hex(v.result_bits),
            f_number(v.component_index), f_number(v.component_count)));
    }
    if (tag == 16) {
        NativeAnchorBinaryFold v = unsafe_position<NativeAnchorBinaryFold>(data);
        IrFields o = f_origin(address_of(unsafe_position<NativeAnchorBinaryFold>(data).origin), project);
        return f_row(175, array<IrValue, 14>(
            o.values[0], f_text(v.operation), f_label(0, u64(v.scalar)), f_label(0, u64(v.result_scalar)),
            f_hex(v.left_bits), f_hex(v.right_bits), f_hex(v.result_bits),
            f_number(v.left_component_index), f_number(v.left_component_count),
            f_number(v.right_component_index), f_number(v.right_component_count),
            f_number(v.component_index), f_number(v.component_count), o.values[1]));
    }
    if (tag == 17) {
        NativeAnchorCastFold v = unsafe_position<NativeAnchorCastFold>(data);
        IrFields o = f_origin(address_of(unsafe_position<NativeAnchorCastFold>(data).origin), project);
        return f_row(176, array<IrValue, 7>(
            o.values[0], f_label(0, u64(v.source_scalar)), f_label(0, u64(v.target_scalar)),
            f_hex(v.input_bits), f_hex(v.result_bits),
            f_number(v.component_index), f_number(v.component_count)));
    }
    if (tag == 18) {
        NativeAnchorBitcastFold v = unsafe_position<NativeAnchorBitcastFold>(data);
        IrFields o = f_origin(address_of(unsafe_position<NativeAnchorBitcastFold>(data).origin), project);
        return f_row(177, array<IrValue, 6>(
            o.values[0], f_label(0, u64(v.source_scalar)), f_label(0, u64(v.target_scalar)),
            f_hex(v.bits), f_number(v.component_index), f_number(v.component_count)));
    }
    if (tag == 19) {
        NativeAnchorMinmax v = unsafe_position<NativeAnchorMinmax>(data);
        IrFields o = f_origin(address_of(unsafe_position<NativeAnchorMinmax>(data).origin), project);
        return f_row(178, array<IrValue, 16>(
            o.values[0], f_text(v.operation), f_label(0, u64(v.scalar)),
            f_records(v.left_ranges, size_of<NativeBitRange>(), 61),
            f_records(v.right_ranges, size_of<NativeBitRange>(), 61),
            f_bool(v.left_constant_present), f_bool(v.right_constant_present), f_bool(v.same_value),
            f_hex(v.result_bits), f_label(21, u64(v.basis)),
            f_number(v.left_component_index), f_number(v.left_component_count),
            f_number(v.right_component_index), f_number(v.right_component_count),
            f_number(v.component_index), f_number(v.component_count)));
    }
    NativeAnchorComparison v = unsafe_position<NativeAnchorComparison>(data);
    IrFields o = f_origin(address_of(unsafe_position<NativeAnchorComparison>(data).origin), project);
    IrValue left = v.left_ranges_present != u8(0)
        ? f_records(v.left_ranges, size_of<NativeBitRange>(), 61) : f_null();
    IrValue right = v.right_ranges_present != u8(0)
        ? f_records(v.right_ranges, size_of<NativeBitRange>(), 61) : f_null();
    return f_row(179, array<IrValue, 18>(
        o.values[0], f_text(v.operation), f_label(0, u64(v.scalar)),
        left, right,
        f_bool(v.left_constant_present), f_bool(v.right_constant_present), f_bool(v.same_value),
        f_hex(v.result_bits), f_bool(v.false_possible), f_bool(v.true_possible),
        f_number(v.left_component_index), f_number(v.left_component_count),
        f_number(v.right_component_index), f_number(v.right_component_count),
        f_number(v.component_index), f_number(v.component_count), o.values[1]));
}
