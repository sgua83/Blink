module bootstrap.native_select;
import blink.windows.memory;
import blink.windows.native_rows;
import bootstrap.bindings;
import bootstrap.build_digest;
import bootstrap.native_resources;
import bootstrap.native_select_types;
import bootstrap.object_select;

struct SelectBuffer { address data; u64 capacity; };
struct SelectCapacity {
    u64 objects; u64 sections; u64 relocations; u64 symbols;
    u64 imports; u64 exports; u64 code; u64 frames; u64 runtime;
};
struct SelectState {
    SelectView view;
    SelectCapacity capacity;
    BindingForest forest;
    SelectBuffer nodes;
    SelectBuffer pending;
    SelectBuffer locals;
    SelectBuffer sources;
    u64 head;
    u64 tail;
    u64 local_count;
    u64 entry;
    u64 rust_count;
    BindingBytes abi;
    u32 stack_output;
    u32 discard_body;
    address resource_object;
    u64 resource_index;
    bool runtime_import;
    bool has_active_resources;
    u64 cur_obj;
    u64 cur_r;
    u64 cur_r_end;
    bool cur_retain;
};
struct SelectTarget { u64 object; u64 section; SelectResult result; };

BindingBytes empty() on cpu { return BindingBytes(unsafe_address(0u64), 0u64); }
SelectResult result(u64 error, BindingBytes name, BindingBytes owner, u64 entry) on cpu {
    return SelectResult(error, name, owner, entry, EntryPlan(EntryProduct::None, 0, 0u64), SelectSlots(address(), 0u64), 0u64);
}
SelectResult result_resource(ResourceIssue issue, u64 entry) on cpu {
    return SelectResult(10u64, issue.prefix, empty(), entry, EntryPlan(EntryProduct::None, 0, 0u64), SelectSlots(address(), 0u64), issue.error);
}
SelectResult success(u64 entry) on cpu { return result(0u64, empty(), empty(), entry); }

address object_ptr(address objects, u64 i) on cpu { return unsafe_address(address_bits(objects) + i * OBJECT_BYTES); }
SelectObject object_at(address objects, u64 i) on cpu { return unsafe_position<SelectObject>(object_ptr(objects, i)); }
address section_ptr(address sections, u64 i) on cpu { return unsafe_address(address_bits(sections) + i * SECTION_BYTES); }
SelectSection section_at(address sections, u64 i) on cpu { return unsafe_position<SelectSection>(section_ptr(sections, i)); }
address relocation_ptr(address relocs, u64 i) on cpu { return unsafe_address(address_bits(relocs) + i * RELOCATION_BYTES); }
SelectRelocation relocation_at(address relocs, u64 i) on cpu { return unsafe_position<SelectRelocation>(relocation_ptr(relocs, i)); }
address symbol_ptr(address symbols, u64 i) on cpu { return unsafe_address(address_bits(symbols) + i * SYMBOL_BYTES); }
SelectSymbol symbol_at(address symbols, u64 i) on cpu { return unsafe_position<SelectSymbol>(symbol_ptr(symbols, i)); }
SelectImport import_row(address imports, u64 i) on cpu { return unsafe_position<SelectImport>(unsafe_address(address_bits(imports) + i * IMPORT_BYTES)); }
address export_ptr(address exports, u64 i) on cpu { return unsafe_address(address_bits(exports) + i * EXPORT_BYTES); }
address frame_ptr(address frames, u64 i) on cpu { return unsafe_address(address_bits(frames) + i * FRAME_BYTES); }
SelectLocal local_at(address rows, u64 i) on cpu { return unsafe_position<SelectLocal>(unsafe_address(address_bits(rows) + i * LOCAL_BYTES)); }
void local_put(address rows, u64 i, SelectLocal row) on cpu { unsafe_position<SelectLocal>(unsafe_address(address_bits(rows) + i * LOCAL_BYTES)) = row; }
SelectSourceEntry source_at(address rows, u64 i) on cpu { return unsafe_position<SelectSourceEntry>(unsafe_address(address_bits(rows) + i * size_of<SelectSourceEntry>())); }
void source_put(address rows, u64 i, SelectSourceEntry row) on cpu { unsafe_position<SelectSourceEntry>(unsafe_address(address_bits(rows) + i * size_of<SelectSourceEntry>())) = row; }
u64 index_at(address data, u64 i) on cpu { return unsafe_position<u64>(unsafe_address(address_bits(data) + i * 8u64)); }
void index_put(address data, u64 i, u64 value) on cpu { unsafe_position<u64>(unsafe_address(address_bits(data) + i * 8u64)) = value; }
BindingBytes name_at(address data, u64 i) on cpu { return unsafe_position<BindingBytes>(unsafe_address(address_bits(data) + i * 16u64)); }
address root_address(address roots, u64 i) on cpu { return unsafe_address(address_bits(roots) + i * size_of<SelectRoot>()); }
SelectRoot root_at(SelectParams params, u64 i) on cpu { return unsafe_position<SelectRoot>(root_address(params.roots, i)); }

bool reserve(inout address data, inout u64 current, u64 count, u64 stride) on cpu requires nonzero(stride) {
    if (count <= current) { return true; }
    u64 capacity = count;
    if (current <= 9223372036854775807u64 && current * 2u64 > count) { capacity = current * 2u64; }
    if (capacity > 18446744073709551615u64 / stride) { return false; }
    handle heap = GetProcessHeap();
    address grown = address();
    if (current == 0u64) { grown = HeapAlloc(heap, 0, capacity * stride); }
    else { grown = HeapReAlloc(heap, 0, data, capacity * stride); }
    if (address_bits(grown) == 0u64) { return false; }
    data = grown;
    current = capacity;
    return true;
}

bool reserve_buf(address buf_ptr, u64 count, u64 stride) on cpu requires nonzero(stride) {
    address data = unsafe_position<SelectBuffer>(buf_ptr).data;
    u64 cap = unsafe_position<SelectBuffer>(buf_ptr).capacity;
    if (!reserve(data, cap, count, stride)) { return false; }
    unsafe_position<SelectBuffer>(buf_ptr).data = data;
    unsafe_position<SelectBuffer>(buf_ptr).capacity = cap;
    return true;
}

void release(address data) on cpu {
    if (address_bits(data) != 0u64) { HeapFree(GetProcessHeap(), 0, data); }
}

void release_slots(SelectSlots slots) on cpu {
    u64 index = 0u64;
    while (index < slots.count) { release(local_at(slots.rows, index).slot.bytes); index += 1u64; }
    release(slots.rows);
}

void release_product_contents(read SelectProduct product) on cpu {
    let view = product.view;
    release(view.objects);
    release(view.sections);
    release(view.relocations);
    release(view.symbols);
    release(view.imports);
    release(view.exports);
    release(view.code);
    release(view.frames);
    release(view.runtime);
    release_slots(product.result.slots);
}

extern "C" void release_selection(address product) on cpu {
    if (address_bits(product) == 0u64) { return; }
    SelectProduct stored = unsafe_position<SelectProduct>(product);
    release_product_contents(stored);
    release(product);
}

extern "C" RootBinding bind_root_contracts(address names, u64 count, address context,
    cfn<BindingBytes, address, BindingBytes> lookup) on cpu requires nonzero(lookup) {
    address rows = address();
    u64 cap = 0u64;
    if (!reserve(rows, cap, count, size_of<SelectRoot>())) { abort_memory(); }
    u64 index = 0u64;
    while (index < count) {
        let name = name_at(names, index);
        let contract = lookup(context, name);
        if (contract.bytes == address()) {
            release(rows);
            return RootBinding(SelectRoots(address(), 0u64), name);
        }
        unsafe_position<SelectRoot>(root_address(rows, index)) = SelectRoot(name, contract);
        index += 1u64;
    }
    return RootBinding(SelectRoots(rows, count), empty());
}

extern "C" void release_root_contracts(address rows) on cpu { release(rows); }

bool append_object(address st, SelectSourceEntry entry) on cpu {
    u64 index = unsafe_position<SelectState>(st).view.object_count;
    if (!reserve_buf(address_of(unsafe_position<SelectState>(st).sources), index + 1u64, size_of<SelectSourceEntry>())) { return false; }
    source_put(unsafe_position<SelectState>(st).sources.data, index, entry);
    SelectObject row = object_store_describe_select(entry.handle, index, entry.borrowed, unsafe_position<SelectState>(st).stack_output);
    row.section_start = unsafe_position<SelectState>(st).view.section_count;
    row.symbol_start = unsafe_position<SelectState>(st).view.symbol_count;
    if (index != 0u64) {
        SelectObject last = object_at(unsafe_position<SelectState>(st).view.objects, index - 1u64);
        row.relocation_start = last.relocation_start + last.relocation_count;
        row.import_start = last.import_start + last.import_count;
        row.export_start = last.export_start + last.export_count;
        row.code_start = last.code_start + last.code_count;
        row.frame_start = last.frame_start + last.frame_count;
    }
    u64 sections = row.section_start + row.section_count;
    u64 symbols = row.symbol_start + row.symbol_count;
    if (!reserve(unsafe_position<SelectState>(st).view.objects, unsafe_position<SelectState>(st).capacity.objects, index + 1u64, OBJECT_BYTES)
        || !reserve(unsafe_position<SelectState>(st).view.sections, unsafe_position<SelectState>(st).capacity.sections, sections, SECTION_BYTES)
        || !reserve(unsafe_position<SelectState>(st).view.relocations, unsafe_position<SelectState>(st).capacity.relocations, row.relocation_start + row.relocation_count, RELOCATION_BYTES)
        || !reserve(unsafe_position<SelectState>(st).view.symbols, unsafe_position<SelectState>(st).capacity.symbols, symbols, SYMBOL_BYTES)
        || !reserve(unsafe_position<SelectState>(st).view.imports, unsafe_position<SelectState>(st).capacity.imports, row.import_start + row.import_count, IMPORT_BYTES)
        || !reserve(unsafe_position<SelectState>(st).view.exports, unsafe_position<SelectState>(st).capacity.exports, row.export_start + row.export_count, EXPORT_BYTES)
        || !reserve(unsafe_position<SelectState>(st).view.code, unsafe_position<SelectState>(st).capacity.code, row.code_start + row.code_count, size_of<BindingBytes>())
        || !reserve(unsafe_position<SelectState>(st).view.frames, unsafe_position<SelectState>(st).capacity.frames, row.frame_start + row.frame_count, FRAME_BYTES)) { return false; }
    unsafe_position<SelectObject>(object_ptr(unsafe_position<SelectState>(st).view.objects, index)) = row;
    object_store_write_select_rows(entry.handle, index, row, unsafe_position<SelectState>(st).view, unsafe_position<SelectState>(st).discard_body);
    unsafe_position<SelectState>(st).view.object_count = index + 1u64;
    unsafe_position<SelectState>(st).view.section_count = sections;
    unsafe_position<SelectState>(st).view.symbol_count = symbols;
    return true;
}

bool populate(address st, SelectInput input) on cpu {
    address rt = unsafe_position<SelectState>(st).view.runtime;
    u64 rt_cap = unsafe_position<SelectState>(st).capacity.runtime;
    if (!reserve(rt, rt_cap, input.runtime_count, size_of<SelectRuntime>())) { return false; }
    unsafe_position<SelectState>(st).view.runtime = rt;
    unsafe_position<SelectState>(st).capacity.runtime = rt_cap;
    u64 index = 0u64;
    while (index < input.runtime_count) {
        unsafe_position<SelectRuntime>(unsafe_address(address_bits(rt) + index * size_of<SelectRuntime>())) =
            SelectRuntime(name_at(input.runtime_symbols, index), 0u64);
        index += 1u64;
    }
    unsafe_position<SelectState>(st).view.runtime_count = input.runtime_count;
    u64 s = 0u64;
    while (s < input.source_count) {
        SelectSourceEntry src = source_at(input.sources, s);
        if (!append_object(st, SelectSourceEntry(src.handle, src.borrowed, 0, s))) { return false; }
        s += 1u64;
    }
    unsafe_position<SelectState>(st).rust_count = input.source_count;
    return true;
}

bool reserve_nodes(address st, u64 count) on cpu {
    if (!reserve_buf(address_of(unsafe_position<SelectState>(st).nodes), count, NODE_BYTES)) { return false; }
    unsafe_position<SelectState>(st).forest.nodes = unsafe_position<SelectState>(st).nodes.data;
    return true;
}

bool grow(address st) on cpu {
    u64 sym_count = unsafe_position<SelectState>(st).view.symbol_count;
    u64 loc_count = unsafe_position<SelectState>(st).local_count;
    u64 sec_count = unsafe_position<SelectState>(st).view.section_count;
    return reserve_nodes(st, sym_count + loc_count)
        && reserve_buf(address_of(unsafe_position<SelectState>(st).pending), sec_count, 8u64);
}

bool register_slot(address st, BindingBytes dll, BindingBytes name) on cpu {
    u64 index = unsafe_position<SelectState>(st).local_count;
    u64 sym_count = unsafe_position<SelectState>(st).view.symbol_count;
    if (!reserve_buf(address_of(unsafe_position<SelectState>(st).locals), index + 1u64, LOCAL_BYTES)
        || !reserve_nodes(st, sym_count + index + 1u64)) { return false; }
    u64 length = import_name_size(dll, name);
    address bytes = HeapAlloc(GetProcessHeap(), 0, length);
    if (address_bits(bytes) == 0u64) { return false; }
    import_name(dll, name, bytes);
    BindingBytes symbol = BindingBytes(bytes, length);
    local_put(unsafe_position<SelectState>(st).locals.data, index, SelectLocal(symbol, name));
    unsafe_position<SelectState>(st).local_count = index + 1u64;
    BindingForest forest = unsafe_position<SelectState>(st).forest;
    BindingInsert item = insert_binding(forest, forest.imports, BindingKey(symbol, empty()), index + 1u64, false);
    forest.imports = item.root;
    unsafe_position<SelectState>(st).forest = forest;
    return true;
}

u8 byte_at(BindingBytes name, u64 i) on cpu { return unsafe_position<u8>(unsafe_address(address_bits(name.bytes) + i)); }
bool equal(BindingBytes a, BindingBytes b) on cpu { return bytes_compare(a, b) == 0; }
u64 ordered(u64 i, u64 entry) on cpu { if (i == 0u64) { return entry; } if (i == entry) { return 0u64; } return i; }

bool suffixed(BindingBytes name, BindingBytes prefix, u64 low, u64 high, u64 length) on cpu {
    if (name.length != prefix.length + length) { return false; }
    u64 i = 0u64; while (i < prefix.length) { if (byte_at(name, i) != byte_at(prefix, i)) { return false; } i += 1u64; }
    i = 0u64; while (i < length) {
        u64 value = low; u64 shift = i * 8u64; if (i >= 8u64) { value = high; shift = (i - 8u64) * 8u64; }
        if (byte_at(name, prefix.length + i) != u8(value >> shift)) { return false; } i += 1u64;
    }
    return true;
}

bool select_runtime(address st, BindingBytes name, bool collect) on cpu {
    address rt = unsafe_position<SelectState>(st).view.runtime;
    u64 count = unsafe_position<SelectState>(st).view.runtime_count;
    u64 i = 0u64;
    while (i < count) {
        address at = unsafe_address(address_bits(rt) + i * size_of<SelectRuntime>());
        SelectRuntime symbol = unsafe_position<SelectRuntime>(at);
        if (equal(name, symbol.name)) {
            if (collect && symbol.used == 0u64) { unsafe_position<SelectRuntime>(at).used = 1u64; }
            return true;
        }
        i += 1u64;
    }
    return false;
}

bool match_export(address exports, SelectObject object, BindingBytes name, bool retain) on cpu {
    u64 index = object.export_start;
    while (index < object.export_start + object.export_count) {
        address at = export_ptr(exports, index);
        SelectExport row = unsafe_position<SelectExport>(at);
        if (equal(row.name, name)) {
            if (retain && row.keep == 0u64) { unsafe_position<SelectExport>(at).keep = 1u64; }
            return true;
        }
        index += 1u64;
    }
    return false;
}

SelectResult define_object(address st, u64 object_index) on cpu {
    SelectObject object = object_at(unsafe_position<SelectState>(st).view.objects, object_index);
    address symbols = unsafe_position<SelectState>(st).view.symbols;
    BindingForest forest = unsafe_position<SelectState>(st).forest;
    u64 i = object.symbol_start;
    while (i < object.symbol_start + object.symbol_count) {
        SelectSymbol symbol = symbol_at(symbols, i);
        BindingInsert insertion = insert_binding(forest, forest.names, BindingKey(symbol.name, empty()), i + 1u64, false);
        if (!insertion.inserted) {
            unsafe_position<SelectState>(st).forest = forest;
            return result(2u64, symbol.name, empty(), unsafe_position<SelectState>(st).entry);
        }
        forest.names = insertion.root;
        i += 1u64;
    }
    unsafe_position<SelectState>(st).forest = forest;
    return success(unsafe_position<SelectState>(st).entry);
}

void enqueue(address st, u64 section_index) on cpu {
    address at = section_ptr(unsafe_position<SelectState>(st).view.sections, section_index);
    if (unsafe_position<SelectSection>(at).live == 0u64) {
        unsafe_position<SelectSection>(at).live = 1u64;
        u64 tail = unsafe_position<SelectState>(st).tail;
        index_put(unsafe_position<SelectState>(st).pending.data, tail, section_index);
        unsafe_position<SelectState>(st).tail = tail + 1u64;
    }
}

void include(address st, u64 object_index, u64 section) on cpu {
    address obj_p = object_ptr(unsafe_position<SelectState>(st).view.objects, object_index);
    SelectObject object = unsafe_position<SelectObject>(obj_p);
    if (object.selected == 0u64) {
        unsafe_position<SelectObject>(obj_p).selected = 1u64;
        address secs = unsafe_position<SelectState>(st).view.sections;
        u64 i = object.section_start;
        while (i < object.section_start + object.section_count) {
            if ((section_at(secs, i).flags & 4096u64) == 0u64) { enqueue(st, i); }
            i += 1u64;
        }
    }
    enqueue(st, object.section_start + section);
}

bool is_digest_reference(BindingBytes value) on cpu {
    if (value.length != 40u64) { return false; }
    u64 i = 0u64; while (i < 8u64) { if (byte_at(value, i) != u8(255)) { return false; } i += 1u64; }
    return true;
}

bool digest_matches(BindingBytes contract, BindingBytes reference) on cpu {
    array<u8, 32> digest = array<u8, 32>(u8(0));
    sha256(contract.bytes, contract.length, address_of(digest[0]));
    return equal(BindingBytes(address_of(digest[0]), 32u64), BindingBytes(unsafe_address(address_bits(reference.bytes) + 8u64), 32u64));
}

bool contract_matches(BindingBytes actual, BindingBytes expected) on cpu {
    bool a = is_digest_reference(actual); bool e = is_digest_reference(expected);
    if (a == e) { return equal(actual, expected); }
    if (e) { return actual.length != 0u64 && digest_matches(actual, expected); }
    return expected.length != 0u64 && digest_matches(expected, actual);
}

SelectTarget resolve(address st, u64 definition, BindingBytes name, BindingBytes contract, address context, SelectHost host) on cpu
    requires nonzero(host.extract) {
    u64 at = definition;
    u64 entry = unsafe_position<SelectState>(st).entry;
    if (at == 0u64) {
        u64 lib_count = unsafe_position<SelectState>(st).view.library_count;
        u64 library = 0u64; u64 object_index = 0u64; bool found = false;
        while (library < lib_count) {
            SelectExtracted extracted = host.extract(context, library, name);
            if (extracted.status == SelectAppend::Failed) { return SelectTarget(0u64, 0u64, result(7u64, name, empty(), entry)); }
            if (extracted.status == SelectAppend::Appended) {
                u64 rust_idx = unsafe_position<SelectState>(st).rust_count;
                unsafe_position<SelectState>(st).rust_count = rust_idx + 1u64;
                if (!append_object(st, SelectSourceEntry(extracted.handle, 0, 0, rust_idx)) || !grow(st)) {
                    return SelectTarget(0u64, 0u64, result(9u64, empty(), empty(), entry));
                }
                object_index = unsafe_position<SelectState>(st).view.object_count - 1u64;
                found = true;
                break;
            }
            library += 1u64;
        }
        if (!found) { return SelectTarget(0u64, 0u64, result(3u64, name, empty(), entry)); }
        SelectResult defined = define_object(st, object_index);
        if (defined.error != 0u64) { return SelectTarget(0u64, 0u64, defined); }
        BindingForest forest = unsafe_position<SelectState>(st).forest;
        at = find(forest, forest.names, BindingKey(name, empty()));
        if (at == 0u64) {
            BindingBytes owner = object_at(unsafe_position<SelectState>(st).view.objects, object_index).name;
            return SelectTarget(0u64, 0u64, result(5u64, name, owner, entry));
        }
    }
    BindingForest f2 = unsafe_position<SelectState>(st).forest;
    SelectSymbol symbol = symbol_at(unsafe_position<SelectState>(st).view.symbols, node_at(f2, at).value - 1u64);
    if (!contract_matches(symbol.contract, contract)) { return SelectTarget(0u64, 0u64, result(4u64, name, empty(), entry)); }
    return SelectTarget(symbol.owner, symbol.section, success(entry));
}

bool defer_unbound(address st, BindingBytes name, bool runtime) on cpu {
    BindingForest forest = unsafe_position<SelectState>(st).forest;
    if (find(forest, forest.imports, BindingKey(name, empty())) != 0u64 || runtime) { return true; }
    address objs = unsafe_position<SelectState>(st).view.objects;
    u64 count = unsafe_position<SelectState>(st).view.object_count;
    u64 i = 0u64;
    while (i < count) {
        SelectObject object = object_at(objs, i);
        if (object.has_resources != 0u64 && (suffixed(name, object.prefix, 7017276058679997535u64, 25971u64, 10u64)
            || suffixed(name, object.prefix, 7881706611452047455u64, 435727458911u64, 13u64))) { return true; }
        i += 1u64;
    }
    return false;
}

SelectImport required_import(address imports, SelectObject object, BindingBytes name) on cpu {
    u64 begin = object.import_start; u64 end = begin + object.import_count;
    while (begin < end) {
        u64 middle = begin + (end - begin) / 2u64;
        SelectImport row = import_row(imports, middle);
        i32 order = bytes_compare(row.name, name);
        if (order == 0) { return row; }
        if (order < 0) { begin = middle + 1u64; } else { end = middle; }
    }
    return SelectImport(empty(), empty());
}

EntryPlan finish(SelectView view, bool native_mode, u64 entry, bool runtime_import) on cpu {
    bool keep_native_modules = !native_mode && object_at(view.objects, entry).kind == 2u64;
    bool retained_archive = false;
    bool uses_runtime = runtime_import;
    u64 stack_bytes = 0u64;
    u64 o = 0u64;
    while (o < view.object_count) {
        SelectObject object = object_at(view.objects, o);
        if (object.selected != 0u64) {
            u64 mapping = 0u64; u64 i = object.section_start;
            while (i < object.section_start + object.section_count) {
                address at = section_ptr(view.sections, i);
                if (keep_native_modules && object.kind == 0u64 && object.archive == 0u64 && object.borrowed == 0u64) {
                    unsafe_position<SelectSection>(at).live = 1u64;
                }
                if (unsafe_position<SelectSection>(at).live != 0u64) {
                    unsafe_position<SelectSection>(at).mapping = mapping;
                    mapping += 1u64;
                }
                i += 1u64;
            }
            object.keep_archive = object.archive;
            if (native_mode || object.borrowed != 0u64) { object.keep_archive = 0u64; }
            if (object.kind == 0u64 && object.keep_archive != 0u64) {
                bool used = false;
                i = object.export_start;
                while (i < object.export_start + object.export_count) {
                    address at = export_ptr(view.exports, i);
                    SelectExport row = unsafe_position<SelectExport>(at);
                    if (row.keep != 0u64) { used = true; }
                    else if (object.has_resources != 0u64 && suffixed(row.name, object.prefix, 7165919078637728351u64, 29541u64, 10u64)) {
                        unsafe_position<SelectExport>(at).keep = 1u64;
                    }
                    i += 1u64;
                }
                if (!used) { object.keep_archive = 0u64; }
            }
            retained_archive = retained_archive || object.keep_archive != 0u64;
            uses_runtime = uses_runtime || (object.keep_archive != 0u64 && object.has_resources != 0u64);
            if (object.kind != 2u64 && object.stack_bytes > stack_bytes) { stack_bytes = object.stack_bytes; }
            i = object.section_start;
            while (i < object.section_start + object.section_count) {
                SelectSection section = section_at(view.sections, i);
                if (section.live != 0u64) {
                    u64 r = section.relocation_start;
                    while (r < section.relocation_start + section.relocation_count) {
                        address rp = relocation_ptr(view.relocations, r);
                        SelectRelocation row = unsafe_position<SelectRelocation>(rp);
                        if (row.kind == 0u64) {
                            unsafe_position<SelectRelocation>(rp).section = section_at(view.sections, object.section_start + row.section).mapping;
                        }
                        r += 1u64;
                    }
                }
                i += 1u64;
            }
            i = object.symbol_start;
            while (i < object.symbol_start + object.symbol_count) {
                address at = symbol_ptr(view.symbols, i);
                u64 input_section = unsafe_position<SelectSymbol>(at).section;
                SelectSection section = section_at(view.sections, object.section_start + input_section);
                if (section.live != 0u64) {
                    unsafe_position<SelectSymbol>(at).section = section.mapping;
                    unsafe_position<SelectSymbol>(at).keep = 1u64;
                }
                i += 1u64;
            }
            if (object.borrowed == 0u64) {
                i = object.frame_start;
                while (i < object.frame_start + object.frame_count) {
                    address at = frame_ptr(view.frames, i);
                    SelectFrame frame = unsafe_position<SelectFrame>(at);
                    if (frame.present == 0u64) {
                        if (object.keep_archive != 0u64) { unsafe_position<SelectFrame>(at).keep = 1u64; }
                    } else {
                        SelectSection section = section_at(view.sections, object.section_start + frame.section);
                        if (section.live != 0u64) {
                            unsafe_position<SelectFrame>(at).mapping = section.mapping;
                            unsafe_position<SelectFrame>(at).keep = 1u64;
                        }
                    }
                    i += 1u64;
                }
            }
            unsafe_position<SelectObject>(object_ptr(view.objects, o)).keep_archive = object.keep_archive;
        }
        o += 1u64;
    }
    if (native_mode) { return EntryPlan(EntryProduct::None, 0, 0u64); }
    if (object_at(view.objects, entry).kind == 2u64) {
        if (retained_archive) { return EntryPlan(EntryProduct::Dll, 1, 0u64); }
        return EntryPlan(EntryProduct::DllWithoutArchive, 1, 0u64);
    }
    u64 stack = u64(u32(stack_bytes)) + 1048576u64;
    u64 reserve_sz = ((stack + 65535u64) / 65536u64) * 65536u64;
    u32 runtime = uses_runtime ? 1 : 0;
    if (retained_archive) { return EntryPlan(EntryProduct::HostApplication, runtime, reserve_sz); }
    return EntryPlan(EntryProduct::Pe, runtime, reserve_sz);
}

SelectResult bind_resources(address st, SelectParams params) on cpu {
    u64 count = unsafe_position<SelectState>(st).view.object_count;
    u64 entry = unsafe_position<SelectState>(st).entry;
    address handles = address();
    if (count != 0u64) {
        handles = HeapAlloc(GetProcessHeap(), 0, count * 8u64);
        if (address_bits(handles) == 0u64) { return result(9u64, empty(), empty(), entry); }
        address sources = unsafe_position<SelectState>(st).sources.data;
        u64 i = 0u64;
        while (i < count) {
            unsafe_position<address>(unsafe_address(address_bits(handles) + i * 8u64)) = source_at(sources, i).handle;
            i += 1u64;
        }
    }
    SelectView view = unsafe_position<SelectState>(st).view;
    SelectResource request = SelectResource(view.runtime, view.runtime_count,
        unsafe_position<SelectState>(st).locals.data, unsafe_position<SelectState>(st).local_count,
        params.types, params.programs);
    ResourceObjectOut out = object_store_bind_active_resources(handles, count, view, request,
        unsafe_position<SelectState>(st).abi, params.runtime_library);
    release(handles);
    if (out.issue.error != 0u64) { return result_resource(out.issue, entry); }
    if (out.object != address()) {
        u64 index = unsafe_position<SelectState>(st).view.object_count;
        unsafe_position<SelectState>(st).resource_object = out.object;
        unsafe_position<SelectState>(st).resource_index = index;
        if (!append_object(st, SelectSourceEntry(out.object, 0, 0, 0u64)) || !grow(st)) {
            return result(9u64, empty(), empty(), entry);
        }
        SelectResult defined = define_object(st, index);
        if (defined.error != 0u64) { return defined; }
        address obj_p = object_ptr(unsafe_position<SelectState>(st).view.objects, index);
        unsafe_position<SelectObject>(obj_p).selected = 1u64;
        u64 s = unsafe_position<SelectObject>(obj_p).section_start;
        u64 s_end = s + unsafe_position<SelectObject>(obj_p).section_count;
        while (s < s_end) { enqueue(st, s); s += 1u64; }
    }
    return success(entry);
}

SelectResult seed_selection(address st, SelectParams params, address context, SelectHost host) on cpu
    requires nonzero(host.extract) {
    u64 obj_count = unsafe_position<SelectState>(st).view.object_count;
    if (params.native_mode == 0u64) {
        u64 count = 0u64; u64 i = 0u64;
        address objs = unsafe_position<SelectState>(st).view.objects;
        while (i < obj_count) {
            if (object_at(objs, i).kind != 0u64) { unsafe_position<SelectState>(st).entry = i; count += 1u64; }
            i += 1u64;
        }
        if (count != 1u64) { return result(1u64, empty(), empty(), 0u64); }
    }
    u64 entry = unsafe_position<SelectState>(st).entry;
    u64 o = 0u64;
    while (o < obj_count) {
        SelectResult defined = define_object(st, ordered(o, entry));
        if (defined.error != 0u64) { return defined; }
        o += 1u64;
    }
    if (params.native_mode == 0u64) {
        address ep = object_ptr(unsafe_position<SelectState>(st).view.objects, entry);
        SelectObject eobj = unsafe_position<SelectObject>(ep);
        if (eobj.kind == 2u64) {
            unsafe_position<SelectObject>(ep).selected = 1u64;
            u64 i = eobj.section_start;
            while (i < eobj.section_start + eobj.section_count) { enqueue(st, i); i += 1u64; }
        } else { include(st, entry, 0u64); }
    } else {
        u64 i = 0u64;
        while (i < params.root_count) {
            SelectRoot root = root_at(params, i);
            BindingForest f = unsafe_position<SelectState>(st).forest;
            u64 definition = find(f, f.names, BindingKey(root.name, empty()));
            SelectTarget target = resolve(st, definition, root.name, root.contract, context, host);
            if (target.result.error != 0u64) { return target.result; }
            include(st, target.object, target.section);
            i += 1u64;
        }
    }
    return success(entry);
}

SelectResult process_runtime_reloc(address st, SelectParams params, address context, SelectHost host,
    u64 object_index, u64 r, SelectObject object, SelectRelocation relocation, bool retain_exports) on cpu
    requires nonzero(host.extract) requires nonzero(host.archive) {
    u64 entry = unsafe_position<SelectState>(st).entry;
    if (!equal(relocation.dll, params.runtime_library)) { return success(entry); }
    unsafe_position<SelectState>(st).runtime_import = true;
    if (object.archive == 0u64 || !match_export(unsafe_position<SelectState>(st).view.exports, object, relocation.name, retain_exports)) {
        return success(entry);
    }
    u64 c = object.code_start;
    while (c < object.code_start + object.code_count) {
        BindingBytes name = name_at(unsafe_position<SelectState>(st).view.code, c);
        BindingForest f = unsafe_position<SelectState>(st).forest;
        u64 at = find(f, f.names, BindingKey(name, empty()));
        if (at == 0u64) { return result(6u64, name, empty(), entry); }
        SelectSymbol symbol = symbol_at(unsafe_position<SelectState>(st).view.symbols, node_at(f, at).value - 1u64);
        if (symbol.owner != object_index) { return result(6u64, name, empty(), entry); }
        include(st, object_index, symbol.section);
        c += 1u64;
    }
    if (params.native_mode != 0u64) {
        address obj_p = object_ptr(unsafe_position<SelectState>(st).view.objects, object_index);
        if (unsafe_position<SelectObject>(obj_p).active_archive == 0u64) {
            u64 rust_idx = source_at(unsafe_position<SelectState>(st).sources.data, object_index).rust_index;
            u64 library_count = host.archive(context, rust_idx);
            if (library_count == 0u64) { return result(7u64, empty(), empty(), entry); }
            unsafe_position<SelectState>(st).view.library_count = library_count;
            unsafe_position<SelectObject>(obj_p).active_archive = 1u64;
            if (object.has_resources != 0u64) { unsafe_position<SelectState>(st).has_active_resources = true; }
        }
        BindingForest f = unsafe_position<SelectState>(st).forest;
        u64 definition = find(f, f.names, BindingKey(relocation.name, empty()));
        SelectTarget target = resolve(st, definition, relocation.name, empty(), context, host);
        if (target.result.error != 0u64) { return target.result; }
        include(st, target.object, target.section);
        BindingForest fi = unsafe_position<SelectState>(st).forest;
        address locs = unsafe_position<SelectState>(st).locals.data;
        u64 local = fi.imports; u64 found = 0u64;
        while (local != 0u64) {
            BindingNode node = node_at(fi, local);
            SelectLocal row = local_at(locs, node.value - 1u64);
            i32 order = bytes_compare(relocation.name, row.name);
            if (order == 0) { found = local; break; }
            if (order < 0) { local = node.left; } else { local = node.right; }
        }
        u64 index = unsafe_position<SelectState>(st).local_count;
        if (found == 0u64) {
            if (!register_slot(st, params.runtime_library, relocation.name)) { return result(9u64, empty(), empty(), entry); }
        } else { index = node_at(fi, found).value - 1u64; }
        unsafe_position<SelectRelocation>(relocation_ptr(unsafe_position<SelectState>(st).view.relocations, r)).rewrite = index + 1u64;
    }
    return success(entry);
}

SelectResult process_symbol_reloc(address st, SelectParams params, address context, SelectHost host,
    SelectObject object, SelectRelocation relocation, bool bind) on cpu
    requires nonzero(host.extract) {
    u64 entry = unsafe_position<SelectState>(st).entry;
    bool runtime = params.native_mode != 0u64 && select_runtime(st, relocation.name, bind);
    BindingForest f = unsafe_position<SelectState>(st).forest;
    u64 definition = find(f, f.names, BindingKey(relocation.name, empty()));
    if (definition != 0u64 || params.native_mode == 0u64 || !defer_unbound(st, relocation.name, runtime)) {
        SelectImport imported = required_import(unsafe_position<SelectState>(st).view.imports, object, relocation.name);
        if (imported.name.length == 0u64) { return result(8u64, relocation.name, object.name, entry); }
        SelectTarget target = resolve(st, definition, relocation.name, imported.contract, context, host);
        if (target.result.error != 0u64) { return target.result; }
        include(st, target.object, target.section);
    }
    return success(entry);
}

void prepare_next_section(address st, u64 native_mode) on cpu {
    u64 head = unsafe_position<SelectState>(st).head;
    u64 section_index = index_at(unsafe_position<SelectState>(st).pending.data, head);
    unsafe_position<SelectState>(st).head = head + 1u64;
    SelectSection section = section_at(unsafe_position<SelectState>(st).view.sections, section_index);
    u64 object_index = section.owner;
    SelectObject object = object_at(unsafe_position<SelectState>(st).view.objects, object_index);
    u64 a = 0u64;
    while (a < section.associated_count) { include(st, object_index, index_at(section.associated, a)); a += 1u64; }
    u64 r = section.relocation_start;
    u64 r_end = r + section.relocation_count;
    while (r < r_end) {
        SelectRelocation rel = relocation_at(unsafe_position<SelectState>(st).view.relocations, r);
        if (rel.kind == 0u64) { include(st, object_index, rel.section); }
        r += 1u64;
    }
    unsafe_position<SelectState>(st).cur_obj = object_index;
    unsafe_position<SelectState>(st).cur_r = section.relocation_start;
    unsafe_position<SelectState>(st).cur_r_end = r_end;
    unsafe_position<SelectState>(st).cur_retain = native_mode == 0u64 && object.kind == 0u64 && object.borrowed == 0u64;
}

SelectResult run_selection(address st, SelectParams params, address context, SelectHost host) on cpu
    requires nonzero(host.extract) requires nonzero(host.archive) {
    bool bind = params.native_mode != 0u64;
    while (true) {
        u64 r = unsafe_position<SelectState>(st).cur_r;
        if (r < unsafe_position<SelectState>(st).cur_r_end) {
            unsafe_position<SelectState>(st).cur_r = r + 1u64;
            u64 obj_idx = unsafe_position<SelectState>(st).cur_obj;
            SelectRelocation relocation = relocation_at(unsafe_position<SelectState>(st).view.relocations, r);
            if (relocation.kind == 1u64) {
                SelectObject obj = object_at(unsafe_position<SelectState>(st).view.objects, obj_idx);
                SelectResult step = process_symbol_reloc(st, params, context, host, obj, relocation, bind);
                if (step.error != 0u64) { return step; }
            } else if (relocation.kind == 2u64) {
                SelectObject obj = object_at(unsafe_position<SelectState>(st).view.objects, obj_idx);
                bool retain = unsafe_position<SelectState>(st).cur_retain;
                SelectResult step = process_runtime_reloc(st, params, context, host, obj_idx, r, obj, relocation, retain);
                if (step.error != 0u64) { return step; }
            }
        } else if (unsafe_position<SelectState>(st).head < unsafe_position<SelectState>(st).tail) {
            prepare_next_section(st, params.native_mode);
        } else if (bind && unsafe_position<SelectState>(st).has_active_resources) {
            bind = false;
            SelectResult step = bind_resources(st, params);
            if (step.error != 0u64) { return step; }
        } else {
            break;
        }
    }
    return success(unsafe_position<SelectState>(st).entry);
}

extern "C" SelectionHandle choose(SelectInput input, SelectParams params, address context, SelectHost host) on cpu
    requires nonzero(host.extract) requires nonzero(host.archive) {
    SelectBuffer available = SelectBuffer(address(), 0u64);
    SelectCapacity capacity = SelectCapacity(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64);
    SelectView view = SelectView(address(), 0u64, address(), 0u64, address(), address(), 0u64,
        address(), address(), address(), address(), address(), 0u64, input.libraries);
    address st = HeapAlloc(GetProcessHeap(), 0, size_of<SelectState>());
    if (address_bits(st) == 0u64) {
        return SelectionHandle(address(), 9u64, empty(), empty(), empty(), EntryPlan(EntryProduct::None, 0, 0u64), 0u64, address(), 0u64);
    }
    unsafe_position<SelectState>(st) = SelectState(view, capacity, BindingForest(address(), 0u64, 0u64, 0u64),
        available, available, available, available, 0u64, 0u64, 0u64, 0u64, 0u64,
        input.abi, input.stack_output, input.discard_body, address(), 0u64, false, false,
        0u64, 0u64, 0u64, false);
    SelectResult output = result(9u64, empty(), empty(), 0u64);
    if (populate(st, input) && grow(st)) {
        output = seed_selection(st, params, context, host);
        if (output.error == 0u64) {
            output = run_selection(st, params, context, host);
        }
        if (output.error == 0u64) {
            u64 entry = unsafe_position<SelectState>(st).entry;
            EntryPlan plan = finish(unsafe_position<SelectState>(st).view, params.native_mode != 0u64, entry, unsafe_position<SelectState>(st).runtime_import);
            output = SelectResult(0u64, empty(), empty(), entry, plan, SelectSlots(unsafe_position<SelectState>(st).locals.data, unsafe_position<SelectState>(st).local_count), 0u64);
        }
    }
    release(unsafe_position<SelectState>(st).nodes.data);
    release(unsafe_position<SelectState>(st).pending.data);
    release(unsafe_position<SelectState>(st).sources.data);
    SelectView final_view = unsafe_position<SelectState>(st).view;
    address res_obj = address();
    u64 res_idx = 0u64;
    if (output.error != 0u64) {
        release_slots(SelectSlots(unsafe_position<SelectState>(st).locals.data, unsafe_position<SelectState>(st).local_count));
        object_select_destroy_resource(unsafe_position<SelectState>(st).resource_object);
    } else {
        res_obj = unsafe_position<SelectState>(st).resource_object;
        res_idx = unsafe_position<SelectState>(st).resource_index;
        if (params.native_mode == 0u64) {
            let first = object_at(final_view.objects, 0u64);
            let entry_row = object_at(final_view.objects, output.entry);
            unsafe_position<SelectObject>(object_ptr(final_view.objects, 0u64)) = entry_row;
            unsafe_position<SelectObject>(object_ptr(final_view.objects, output.entry)) = first;
        }
    }
    release(st);
    SelectProduct stored = SelectProduct(output, final_view, res_obj, res_idx);
    address prod = HeapAlloc(GetProcessHeap(), 0, size_of<SelectProduct>());
    if (address_bits(prod) == 0u64) {
        release_product_contents(stored);
        if (address_bits(res_obj) != 0u64) { object_select_destroy_resource(res_obj); }
        return SelectionHandle(address(), 9u64, empty(), empty(), empty(), EntryPlan(EntryProduct::None, 0, 0u64), 0u64, address(), 0u64);
    }
    unsafe_position<SelectProduct>(prod) = stored;
    BindingBytes entry_name = (output.error == 0u64 && final_view.object_count != 0u64)
        ? object_at(final_view.objects, 0u64).name : empty();
    return SelectionHandle(prod, output.error, output.name, output.owner, entry_name, output.plan,
        output.resource_error, res_obj, res_idx);
}