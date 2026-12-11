module codec.ir_origin_store;
import blink.windows.native_rows;

address origin_slot(address base, usize offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}

extern "C" void origin_rows_push(address rows, address item, usize stride) on cpu
    requires nonzero(stride) {
    OriginRows list = unsafe_position<OriginRows>(rows);
    Rows backing = Rows(list.data, list.count, list.capacity);
    if (!reserve_one(backing, stride)) { abort_memory(); }
    copy_bytes(origin_slot(backing.data, backing.count * stride), item, stride);
    backing.count += 1u64;
    unsafe_position<OriginRows>(rows) = OriginRows(backing.data, backing.count, backing.capacity);
}

extern "C" void origin_rows_clone(address rows, usize stride,
    cfn<void, address, address> clone_item, address out) on cpu
    requires nonzero(stride) requires nonzero(clone_item) {
    OriginRows source = unsafe_position<OriginRows>(rows);
    if (source.count == 0u64) {
        unsafe_position<OriginRows>(out) = OriginRows(address(), 0u64, 0u64);
        return;
    }
    address copy = alloc_bytes(source.count * stride);
    usize index = 0u64;
    while (index < source.count) {
        usize offset = index * stride;
        clone_item(origin_slot(source.data, offset), origin_slot(copy, offset));
        index += 1u64;
    }
    unsafe_position<OriginRows>(out) = OriginRows(copy, source.count, source.count);
}

extern "C" void origin_rows_release(address rows, usize stride,
    cfn<void, address> drop_item) on cpu
    requires nonzero(stride) requires nonzero(drop_item) {
    OriginRows list = unsafe_position<OriginRows>(rows);
    usize index = 0u64;
    while (index < list.count) {
        drop_item(origin_slot(list.data, index * stride));
        index += 1u64;
    }
    free_bytes(list.data);
    unsafe_position<OriginRows>(rows) = OriginRows(address(), 0u64, 0u64);
}

extern "C" void trim_origin_inputs(address origin, usize prefix,
    cfn<address, address, address> inspect,
    cfn<void, address> drop_input,
    cfn<void, address, address> replace) on cpu
    requires nonzero(inspect) requires nonzero(drop_input) requires nonzero(replace) {
    address slot = origin;
    while (slot != address()) {
        address retained = address();
        address rows = inspect(slot, address_of(retained));
        if (rows != address()) {
            OriginRows list = unsafe_position<OriginRows>(rows);
            usize stride = size_of<NativeInputReadForward>();
            usize kept = 0u64;
            usize read = 0u64;
            while (read < list.count) {
                address item = origin_slot(list.data, read * stride);
                NativeInputReadForward entry = unsafe_position<NativeInputReadForward>(item);
                if (entry.input_index >= prefix) {
                    entry.input_index -= prefix;
                    unsafe_position<NativeInputReadForward>(origin_slot(list.data, kept * stride)) = entry;
                    kept += 1u64;
                } else {
                    drop_input(item);
                }
                read += 1u64;
            }
            unsafe_position<OriginRows>(rows).count = kept;
            if (kept == 0u64) {
                replace(slot, retained);
                continue;
            }
        }
        slot = retained;
    }
}

extern "C" void origin_collect_reuse(address sink, address row, usize result_index, usize result_count, u32 result_role) on cpu {
    NativeOriginRow entry = unsafe_position<NativeOriginRow>(row);
    if (entry.kind == 0) {
        NativeExpressionReuse item = NativeExpressionReuse(entry.role, entry.paired != 0 ? u8(1) : u8(0), entry.read);
        origin_rows_push(address_of(unsafe_position<NativeReuseOrigins>(sink).expressions), address_of(item), size_of<NativeExpressionReuse>());
    } else if (entry.kind == 1) {
        NativeLocalReadForward item = NativeLocalReadForward(result_index, result_count, result_role, entry.read);
        origin_rows_push(address_of(unsafe_position<NativeReuseOrigins>(sink).local_reads), address_of(item), size_of<NativeLocalReadForward>());
    } else if (entry.kind == 2) {
        NativeIndexedStoreReadForward item = NativeIndexedStoreReadForward(result_index, result_count, result_role, entry.store, entry.read);
        origin_rows_push(address_of(unsafe_position<NativeReuseOrigins>(sink).indexed_stores), address_of(item), size_of<NativeIndexedStoreReadForward>());
    } else {
        NativeOperationOrigin item = entry.read;
        origin_rows_push(address_of(unsafe_position<NativeReuseOrigins>(sink).indexed_reads), address_of(item), size_of<NativeOperationOrigin>());
    }
}

extern "C" void origin_append_input_read(address reads, address row) on cpu {
    NativeOperationOrigin item = unsafe_position<NativeOriginRow>(row).read;
    origin_rows_push(reads, address_of(item), size_of<NativeOperationOrigin>());
}

extern "C" void origin_finish_value_input(address reads, address inputs, usize input_index) on cpu {
    NativeInputReadForward item = NativeInputReadForward(input_index, unsafe_position<OriginRows>(reads));
    unsafe_position<OriginRows>(reads) = OriginRows(address(), 0u64, 0u64);
    origin_rows_push(inputs, address_of(item), size_of<NativeInputReadForward>());
}

extern "C" void origin_finish_reduction_input(address reads, address inputs, u32 position, usize component_index) on cpu {
    u32 role = position == 0 ? 1 : (position == 1 ? 2 : 0);
    NativeReductionInputReadForward item = NativeReductionInputReadForward(role, component_index, unsafe_position<OriginRows>(reads));
    unsafe_position<OriginRows>(reads) = OriginRows(address(), 0u64, 0u64);
    origin_rows_push(inputs, address_of(item), size_of<NativeReductionInputReadForward>());
}

extern "C" OriginRows origin_rows_from_bytes(address data, usize count, usize stride) on cpu
    requires nonzero(stride) {
    if (count == 0u64) { return OriginRows(address(), 0u64, 0u64); }
    usize bytes = count * stride;
    address copy = alloc_bytes(bytes);
    copy_bytes(copy, data, bytes);
    return OriginRows(copy, count, count);
}

extern "C" OriginRows origin_rows_from_pairs(address data, usize count, usize stride, usize lower_offset, usize upper_offset) on cpu {
    if (count == 0u64) { return OriginRows(address(), 0u64, 0u64); }
    address copy = alloc_bytes(count * size_of<NativeBitRange>());
    usize index = 0u64;
    while (index < count) {
        address src = origin_slot(data, index * stride);
        u64 lower = unsafe_position<u64>(origin_slot(src, lower_offset));
        u64 upper = unsafe_position<u64>(origin_slot(src, upper_offset));
        unsafe_position<NativeBitRange>(origin_slot(copy, index * size_of<NativeBitRange>())) = NativeBitRange(lower, upper);
        index += 1u64;
    }
    return OriginRows(copy, count, count);
}

extern "C" OriginRows origin_division_roles(u32 mask) on cpu {
    OriginRows out = OriginRows(address(), 0u64, 0u64);
    u32 q = 0;
    u32 r = 1;
    if ((mask & 1) != 0) { origin_rows_push(address_of(out), address_of(q), size_of<u32>()); }
    if ((mask & 2) != 0) { origin_rows_push(address_of(out), address_of(r), size_of<u32>()); }
    return out;
}
