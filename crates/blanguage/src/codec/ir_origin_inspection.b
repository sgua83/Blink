module codec.ir_origin_inspection;
import codec.ir_origin_store;
import codec.ir_fold_inspection;
import codec.ir_control_inspection;

IrValue o_missing() on cpu { return IrValue(address(), 0u64, 0u64, ValueKind::Missing, 0); }
IrValue o_null() on cpu { return IrValue(address(), 0u64, 0u64, ValueKind::Null, 0); }
IrValue o_number(u64 n) on cpu { return IrValue(address(), n, 0u64, ValueKind::Number, 0); }
IrValue o_hex(u64 n) on cpu { return IrValue(address(), n, 0u64, ValueKind::Hex, 0); }
IrValue o_label(u32 role, u64 n) on cpu { return IrValue(address(), n, 0u64, ValueKind::Label, role); }
IrValue o_record(address ptr, u32 role) on cpu { return IrValue(ptr, 0u64, 0u64, ValueKind::Record, role); }
IrValue o_records(OriginRows rows, u64 stride, u32 role) on cpu {
    return IrValue(rows.data, rows.count, stride, ValueKind::RecordList, role);
}
IrValue o_labels(OriginRows rows, u64 stride, u32 role) on cpu {
    return IrValue(rows.data, rows.count, stride, ValueKind::LabelList, role);
}
IrValue o_registers(OriginRows rows) on cpu {
    return IrValue(rows.data, rows.count, size_of<usize>(), ValueKind::RegisterList, 0);
}

IrFields o_empty(u32 shape) on cpu {
    array<IrValue, 18> values;
    for (i in 0..18) { values[i] = o_missing(); }
    return IrFields(values, shape, 0);
}

IrFields o_row<const N: u32>(u32 shape, read array<IrValue, N> values) on cpu {
    IrFields out = o_empty(shape);
    for (i in 0..N) { out.values[i] = values[i]; }
    out.used = N;
    return out;
}

IrFields project_origin_anchor(IrValue value, cfn<IrFields, IrValue> project) on cpu
    requires nonzero(project) {
    address data = value.data;
    u32 tag = unsafe_position<u32>(data);
    if (tag == 1) {
        address sample = address_of(unsafe_position<NativeAnchorSample>(data).sample);
        return o_row(160, array<IrValue, 1>(o_record(sample, 52)));
    }
    if (tag == 3) {
        address quotient = address_of(unsafe_position<NativeAnchorDivPair>(data).quotient);
        address remainder = address_of(unsafe_position<NativeAnchorDivPair>(data).remainder);
        return o_row(162, array<IrValue, 2>(o_record(quotient, 52), o_record(remainder, 52)));
    }
    if (tag >= 4 && tag <= 7) {
        NativeAnchorRetainedRows a = unsafe_position<NativeAnchorRetainedRows>(data);
        address retained = address_of(unsafe_position<NativeAnchorRetainedRows>(data).retained);
        u64 stride = tag == 4 ? size_of<NativeExpressionReuse>()
            : (tag == 5 ? size_of<NativeLocalReadForward>()
            : (tag == 6 ? size_of<NativeIndexedStoreReadForward>() : size_of<NativeOperationOrigin>()));
        u32 role = tag == 4 ? 55 : (tag == 5 ? 56 : (tag == 6 ? 57 : 52));
        return o_row(159 + tag, array<IrValue, 2>(o_record(retained, 52), o_records(a.rows, stride, role)));
    }
    if (tag >= 8 && tag <= 11) {
        NativeAnchorRetainedRows a = unsafe_position<NativeAnchorRetainedRows>(data);
        address retained = address_of(unsafe_position<NativeAnchorRetainedRows>(data).retained);
        IrFields o = project(o_record(retained, 52));
        u64 stride = tag == 8 ? size_of<NativeInputReadForward>()
            : (tag == 9 ? size_of<NativeReductionInputReadForward>()
            : (tag == 10 ? size_of<NativeEliminatedValue>() : size_of<NativeOperationOrigin>()));
        u32 role = tag == 8 ? 58 : (tag == 9 ? 59 : (tag == 10 ? 60 : 52));
        return o_row(159 + tag, array<IrValue, 2>(o.values[1], o_records(a.rows, stride, role)));
    }
    if (tag == 12) {
        NativeAnchorRows a = unsafe_position<NativeAnchorRows>(data);
        return o_row(171, array<IrValue, 1>(o_records(a.rows, size_of<NativeOperationOrigin>(), 52)));
    }
    if (tag == 13) {
        NativeAnchorDivPrune a = unsafe_position<NativeAnchorDivPrune>(data);
        address retained = address_of(unsafe_position<NativeAnchorDivPrune>(data).retained);
        return o_row(172, array<IrValue, 3>(o_record(retained, 52),
            o_labels(a.input_results, 4u64, 17), o_labels(a.output_results, 4u64, 17)));
    }
    if (tag == 14) {
        NativeAnchorUniformExtract a = unsafe_position<NativeAnchorUniformExtract>(data);
        address retained = address_of(unsafe_position<NativeAnchorUniformExtract>(data).retained);
        return o_row(173, array<IrValue, 4>(o_record(retained, 52),
            o_label(19, u64(a.partition)), o_label(20, u64(a.operation)), o_number(a.uniform_operand_count)));
    }
    if (tag >= 15 && tag <= 20) {
        return project_fold_anchor(tag, data, project);
    }
    if (tag >= 22 && tag <= 27) {
        return project_control_anchor(tag, data, project);
    }
    return project(value);
}

extern "C" IrFields project_origin_record(IrValue value, cfn<IrFields, IrValue> project) on cpu
    requires nonzero(project) {
    address data = value.data;
    u32 role = value.role;
    if (role == 37) {
        NativeReductionKernelHead k = unsafe_position<NativeReductionKernelHead>(data);
        address stage = unsafe_address(address_bits(data) + size_of<NativeReductionKernelHead>());
        return o_row(132, array<IrValue, 11>(
            o_record(stage, 36), o_number(k.invariant_end), o_number(k.initialize_end), o_number(k.project_end),
            IrValue(data, 0u64, 0u64, ValueKind::List, 3),
            o_registers(k.source), o_registers(k.projected), o_registers(k.initial),
            o_registers(k.left), o_registers(k.right), o_registers(k.result)));
    }
    if (role == 53) {
        return project_stage_for_bound(data, project);
    }
    if (role == 54) {
        return project_stage_for_iteration(data, project);
    }
    if (role == 55) {
        NativeExpressionReuse er = unsafe_position<NativeExpressionReuse>(data);
        IrValue inputs = er.paired_input != u8(0)
            ? IrValue(address(), 2u64, 4u64, ValueKind::LabelList, 15)
            : IrValue(data, 1u64, 4u64, ValueKind::LabelList, 15);
        address origin = address_of(unsafe_position<NativeExpressionReuse>(data).origin);
        return o_row(150, array<IrValue, 3>(o_label(15, u64(er.result)), inputs, o_record(origin, 52)));
    }
    if (role == 56) {
        NativeLocalReadForward lr = unsafe_position<NativeLocalReadForward>(data);
        address origin = address_of(unsafe_position<NativeLocalReadForward>(data).origin);
        return o_row(151, array<IrValue, 4>(o_number(lr.result_index), o_number(lr.result_count),
            o_label(15, u64(lr.result)), o_record(origin, 52)));
    }
    if (role == 57) {
        NativeIndexedStoreReadForward ir = unsafe_position<NativeIndexedStoreReadForward>(data);
        address store = address_of(unsafe_position<NativeIndexedStoreReadForward>(data).store);
        address read_origin = address_of(unsafe_position<NativeIndexedStoreReadForward>(data).read);
        return o_row(152, array<IrValue, 5>(o_number(ir.result_index), o_number(ir.result_count),
            o_label(15, u64(ir.result)), o_record(store, 52), o_record(read_origin, 52)));
    }
    if (role == 58) {
        NativeInputReadForward v = unsafe_position<NativeInputReadForward>(data);
        return o_row(153, array<IrValue, 2>(o_number(v.input_index),
            o_records(v.reads, size_of<NativeOperationOrigin>(), 52)));
    }
    if (role == 59) {
        NativeReductionInputReadForward v = unsafe_position<NativeReductionInputReadForward>(data);
        return o_row(154, array<IrValue, 3>(o_label(16, u64(v.role)), o_number(v.component_index),
            o_records(v.reads, size_of<NativeOperationOrigin>(), 52)));
    }
    if (role == 60) {
        u32 tag = unsafe_position<u32>(data);
        if (tag == 0) {
            NativeEliminatedValue v = unsafe_position<NativeEliminatedValue>(data);
            address origin = address_of(unsafe_position<NativeEliminatedValue>(data).origin);
            IrValue divs = v.integer_division_results.count == 0u64
                ? o_null() : o_labels(v.integer_division_results, 4u64, 17);
            return o_row(155, array<IrValue, 3>(o_labels(v.result_types, 1u64, 0), divs, o_record(origin, 52)));
        }
        if (tag == 1) {
            NativeEliminatedDirect v = unsafe_position<NativeEliminatedDirect>(data);
            address origin = address_of(unsafe_position<NativeEliminatedDirect>(data).origin);
            return o_row(156, array<IrValue, 2>(o_label(0, u64(v.scalar)), o_record(origin, 52)));
        }
        NativeEliminatedIndexed v = unsafe_position<NativeEliminatedIndexed>(data);
        address origin = address_of(unsafe_position<NativeEliminatedIndexed>(data).origin);
        return o_row(157, array<IrValue, 5>(o_number(v.component_count), o_label(0, u64(v.index_type)),
            o_number(u64(v.byte_offset)), o_label(0, u64(v.scalar)), o_record(origin, 52)));
    }
    if (role == 61) {
        NativeBitRange r = unsafe_position<NativeBitRange>(data);
        return o_row(158, array<IrValue, 2>(o_hex(r.lower), o_hex(r.upper)));
    }
    if (role == 63) {
        return project_origin_anchor(value, project);
    }
    return project(value);
}
