module codec.ir_control_inspection;
import codec.ir_origin_store;

IrValue c_missing() on cpu { return IrValue(address(), 0u64, 0u64, ValueKind::Missing, 0); }
IrValue c_null() on cpu { return IrValue(address(), 0u64, 0u64, ValueKind::Null, 0); }
IrValue c_bool(u8 v) on cpu { return IrValue(address(), u64(v != u8(0) ? 1 : 0), 0u64, ValueKind::Boolean, 0); }
IrValue c_number(u64 n) on cpu { return IrValue(address(), n, 0u64, ValueKind::Number, 0); }
IrValue c_text(OriginRows rows) on cpu { return IrValue(rows.data, rows.count, 0u64, ValueKind::Text, 0); }
IrValue c_record(address ptr, u32 role) on cpu { return IrValue(ptr, 0u64, 0u64, ValueKind::Record, role); }
IrValue c_records(OriginRows rows, u64 stride, u32 role) on cpu {
    return IrValue(rows.data, rows.count, stride, ValueKind::RecordList, role);
}

IrFields c_row<const N: u32>(u32 shape, read array<IrValue, N> values) on cpu {
    array<IrValue, 18> slots;
    for (i in 0..18) { slots[i] = c_missing(); }
    for (i in 0..N) { slots[i] = values[i]; }
    return IrFields(slots, shape, N);
}

IrFields project_stage_for_bound(address data, cfn<IrFields, IrValue> project) on cpu
    requires nonzero(project) {
    NativeStageForBound b = unsafe_position<NativeStageForBound>(data);
    IrFields o = project(c_record(address_of(unsafe_position<NativeStageForBound>(data).origin), 52));
    return c_row(148, array<IrValue, 3>(o.values[0], c_number(u64(b.value)), o.values[1]));
}

IrFields project_stage_for_iteration(address data, cfn<IrFields, IrValue> project) on cpu
    requires nonzero(project) {
    NativeStageForIteration it = unsafe_position<NativeStageForIteration>(data);
    IrFields exp = project(c_record(address_of(unsafe_position<NativeStageForIteration>(data).expansion), 52));
    return c_row(149, array<IrValue, 5>(
        c_number(u64(it.index)), c_bool(it.returned),
        c_records(it.stages, size_of<NativeOperationOrigin>(), 52),
        c_records(it.calls, size_of<NativeOperationOrigin>(), 52),
        exp.values[1]));
}

IrFields project_control_anchor(u32 tag, address data, cfn<IrFields, IrValue> project) on cpu
    requires nonzero(project) {
    if (tag == 22) {
        NativeAnchorRetainedRows a = unsafe_position<NativeAnchorRetainedRows>(data);
        IrFields o = project(c_record(address_of(unsafe_position<NativeAnchorRetainedRows>(data).retained), 52));
        return c_row(181, array<IrValue, 2>(o.values[0], c_records(a.rows, size_of<NativeOperationOrigin>(), 52)));
    }
    if (tag == 23) {
        NativeAnchorStageIf a = unsafe_position<NativeAnchorStageIf>(data);
        IrFields cond = project(c_record(address_of(unsafe_position<NativeAnchorStageIf>(data).condition), 52));
        IrFields ret = project(c_record(address_of(unsafe_position<NativeAnchorStageIf>(data).retained), 52));
        return c_row(182, array<IrValue, 7>(
            cond.values[0], c_bool(a.value), cond.values[1], c_bool(a.returned),
            c_records(a.stages, size_of<NativeOperationOrigin>(), 52),
            c_records(a.calls, size_of<NativeOperationOrigin>(), 52),
            ret.values[1]));
    }
    if (tag == 24) {
        NativeAnchorStageFor a = unsafe_position<NativeAnchorStageFor>(data);
        IrFields o = project(c_record(address_of(unsafe_position<NativeAnchorStageFor>(data).origin), 52));
        address first = address_of(unsafe_position<NativeAnchorStageFor>(data).first);
        address last = address_of(unsafe_position<NativeAnchorStageFor>(data).last);
        return c_row(183, array<IrValue, 6>(
            o.values[0], c_text(a.counter), c_record(first, 53), c_record(last, 53),
            c_records(a.iterations, size_of<NativeStageForIteration>(), 54), o.values[1]));
    }
    if (tag == 25) {
        NativeAnchorDomainEntry a = unsafe_position<NativeAnchorDomainEntry>(data);
        IrFields exp = project(c_record(address_of(unsafe_position<NativeAnchorDomainEntry>(data).expansion), 52));
        IrValue ctx = a.context == address() ? c_null() : c_record(a.context, 63);
        return c_row(184, array<IrValue, 2>(ctx, exp.values[1]));
    }
    IrFields o = project(c_record(address_of(unsafe_position<NativeAnchorSample>(data).sample), 52));
    return c_row(tag == 26 ? 185 : 186, array<IrValue, 2>(o.values[0], o.values[1]));
}
