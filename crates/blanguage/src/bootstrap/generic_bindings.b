module bootstrap.generic_bindings;
import blink.windows.native_rows;

struct BindingRow { NameBytes name; u64 value; u32 kind; u32 wrapped; };

address at(address base, u64 offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}

address row_at(BindingView table, u64 index) on cpu {
    return at(table.rows, index * size_of<BindingRow>());
}

NameBytes binding_text(StorageView storage, Text text) on cpu {
    address bytes = text.kind == 0 ? storage.source : storage.text;
    return NameBytes(at(bytes, text.range.start), text.range.end - text.range.start);
}

u64 lower_bound(BindingView table, NameBytes name, u32 kind) on cpu {
    u64 begin = 0u64;
    u64 end = table.count;
    while (begin < end) {
        u64 middle = begin + (end - begin) / 2u64;
        BindingRow row = unsafe_position<BindingRow>(row_at(table, middle));
        if (row.kind < kind || (row.kind == kind && compare_name(row.name, name) < 0)) {
            begin = middle + 1u64;
        } else {
            end = middle;
        }
    }
    return begin;
}

bool matches(BindingView table, u64 index, NameBytes name, u32 kind) on cpu {
    if (index == table.count) { return false; }
    BindingRow row = unsafe_position<BindingRow>(row_at(table, index));
    return row.kind == kind && compare_name(row.name, name) == 0;
}

bool insert(address table, u64 index, BindingRow entry) on cpu {
    Rows storage = unsafe_position<Rows>(table);
    if (!reserve_one(storage, size_of<BindingRow>())) { return false; }
    address bytes = alloc_bytes(entry.name.length);
    copy_bytes(bytes, entry.name.bytes, entry.name.length);
    shift_rows(storage, index, size_of<BindingRow>());
    unsafe_position<BindingRow>(at(storage.data, index * size_of<BindingRow>())) =
        BindingRow(NameBytes(bytes, entry.name.length), entry.value, entry.kind, entry.wrapped);
    storage.count += 1u64;
    unsafe_position<Rows>(table) = storage;
    return true;
}

extern "C" bool bind_type(address table, NameBytes name, address type_value, u32 wrapped,
    cfn<void,address> release_type) on cpu requires nonzero(release_type) {
    BindingView view = unsafe_position<BindingView>(table);
    u64 index = lower_bound(view, name, 1);
    u64 value = address_bits(type_value);
    if (matches(view, index, name, 1)) {
        address row = row_at(view, index);
        release_type(unsafe_address(unsafe_position<BindingRow>(row).value));
        unsafe_position<BindingRow>(row).value = value;
        unsafe_position<BindingRow>(row).wrapped = wrapped;
        return true;
    }
    return insert(table, index, BindingRow(name, value, 1, wrapped));
}

extern "C" bool bind_value(address table, NameBytes name, u32 value) on cpu {
    BindingView view = unsafe_position<BindingView>(table);
    u64 index = lower_bound(view, name, 2);
    if (matches(view, index, name, 2)) {
        unsafe_position<BindingRow>(row_at(view, index)).value = u64(value);
        return true;
    }
    return insert(table, index, BindingRow(name, u64(value), 2, 0));
}

extern "C" address bound_type(BindingView table, NameBytes name) on cpu {
    u64 index = lower_bound(table, name, 1);
    if (matches(table, index, name, 1)) {
        return unsafe_address(unsafe_position<BindingRow>(row_at(table, index)).value);
    }
    return unsafe_address(0u64);
}

extern "C" Optional<u32> bound_value(BindingView table, NameBytes name) on cpu {
    u64 index = lower_bound(table, name, 2);
    if (matches(table, index, name, 2)) {
        return Optional<u32>(1, u32(unsafe_position<BindingRow>(row_at(table, index)).value));
    }
    return Optional<u32>(0, 0);
}

bool same_bindings(BindingView left, BindingView right,
        cfn<u32,address,address> equal_type) on cpu requires nonzero(equal_type) {
    if (left.count != right.count) { return false; }
    u64 index = 0u64;
    while (index < left.count) {
        BindingRow a = unsafe_position<BindingRow>(row_at(left, index));
        BindingRow b = unsafe_position<BindingRow>(row_at(right, index));
        if (a.kind != b.kind || compare_name(a.name, b.name) != 0) { return false; }
        if (a.value != b.value && (a.kind != 1 || equal_type(unsafe_address(a.value), unsafe_address(b.value)) == 0)) {
            return false;
        }
        index += 1u64;
    }
    return true;
}

u32 use_kind(BindingView table, NameBytes name, u32 kind) on cpu {
    u64 index = lower_bound(table, name, kind);
    if (matches(table, index, name, kind)) {
        return 1 + unsafe_position<BindingRow>(row_at(table, index)).wrapped;
    }
    return 0;
}

extern "C" void release(BindingView table, cfn<void,address> release_type) on cpu requires nonzero(release_type) {
    u64 index = 0u64;
    while (index < table.count) {
        BindingRow row = unsafe_position<BindingRow>(row_at(table, index));
        if (row.kind == 1) { release_type(unsafe_address(row.value)); }
        free_bytes(row.name.bytes);
        index += 1u64;
    }
    free_bytes(table.rows);
}
