module bootstrap.build_dependencies;
import blink.windows.memory;
import blink.windows.native_rows;
import bootstrap.build_digest;
import bootstrap.ordered_tree;
import bootstrap.declarations;
import bootstrap.names;
import bootstrap.metadata_read;
import blink.windows.coff;

address at(address base,u64 offset) on cpu {
    return unsafe_address(address_bits(base)+offset);
}

DigestField missing_reference() on cpu { return DigestField(unsafe_address(0u64), 0u64); }

void digest_symbol(inout DigestState state, DigestField name, u32 imported, ReferenceHost host) on cpu
    requires nonzero(host.symbol) {
    digest_field(state, name);
    CompiledSymbol symbol = CompiledSymbol(missing_reference(), missing_reference(), 0);
    if (imported != 0) { symbol = host.symbol(host.context, name); }
    u8 bound = u8(address_bits(symbol.contract.bytes) != 0u64);
    digest_field(state, DigestField(address_of(bound), 1u64));
    if (bound == u8(0)) { return; }

    digest_field(state, symbol.contract);
    digest_field(state, symbol.declaration);
    u32 selected = symbol.requirement;
    u16 requirement = u16(0);
    u64 length = 1u64;
    if (selected != 0) {
        requirement = u16(1) | u16((selected - 1) << 8);
        length = 2u64;
    }
    digest_field(state, DigestField(address_of(requirement), length));
}

void digest_length(inout DigestState state, u64 length) on cpu {
    sha256_update(state, address_of(length), 8u64);
}

void digest_reference_name(inout DigestState state, u64 key_length, u32 tag, DigestField name) on cpu {
    digest_length(state, key_length);
    sha256_update(state, address_of(tag), 4u64);
    digest_field(state, name);
}

void digest_name_resolution(inout DigestState state, u32 resolution, DigestField name) on cpu {
    u8 status = u8(resolution);
    if (status == u8(1)) {
        digest_length(state, 9u64 + name.length);
        sha256_update(state, address_of(status), 1u64);
        digest_field(state, name);
    } else {
        digest_field(state, DigestField(address_of(status), 1u64));
    }
}

// These tags are the serialized Declaration discriminants.
const u32 DECL_CONSTANT = 0;
const u32 DECL_RECORD = 1;
const u32 DECL_TYPE_SET = 2;
const u32 DECL_EXTERNAL = 3;
const u32 DECL_VALUE_NAME = 4;
const u32 DECL_RECORD_NAME = 5;
const u32 DECL_TYPE_SET_NAME = 6;
const u32 DECL_IMPLEMENTATION = 7;
const u32 DECL_COMPILED_CONTRACT = 8;

void digest_reference_encoding(inout DigestState state, ReferenceKey key,
    cfn<NameBytes,address,u64> name_at) on cpu requires nonzero(name_at) {
    u64 key_length = 12u64 + key.name.length;
    if (key.tag >= DECL_VALUE_NAME && key.tag <= DECL_TYPE_SET_NAME) {
        key_length += 16u64 + key.module_name.length;
        u64 index = 0u64;
        while (index < key.import_count) {
            key_length += 8u64 + name_at(key.imports, index).length;
            index += 1u64;
        }
        digest_reference_name(state, key_length, key.tag, key.name);
        digest_field(state, key.module_name);
        digest_length(state, key.import_count);
        index = 0u64;
        while (index < key.import_count) {
            NameBytes name = name_at(key.imports, index);
            digest_field(state, DigestField(name.bytes, name.length));
            index += 1u64;
        }
        return;
    }
    if (key.tag == DECL_COMPILED_CONTRACT) {
        digest_reference_name(state, key_length + 8u64 + key.module_name.length, key.tag, key.name);
        digest_field(state, key.module_name);
    } else {
        digest_reference_name(state, key_length, key.tag, key.name);
    }
}

void digest_reference_result(inout DigestState state, ReferenceKey key, u32 imported,
    ReferenceHost host, cfn<NameBytes,address,u64> name_at) on cpu
    requires nonzero(name_at) requires nonzero(host.function) requires nonzero(host.record)
    requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible) {
    if (key.tag >= DECL_VALUE_NAME && key.tag <= DECL_TYPE_SET_NAME) {
        ReferenceNamespace directory = key.tag == DECL_VALUE_NAME ? host.value_names
            : key.tag == DECL_RECORD_NAME ? host.record_names : host.type_set_names;
        Resolution result = resolve(directory.catalog, NameBytes(key.name.bytes, key.name.length),
            NameBytes(key.module_name.bytes, key.module_name.length), key.imports, key.import_count,
            name_at, directory.visible);
        u32 status = key.tag == DECL_TYPE_SET_NAME && result.count != 1u64 ? 0 : u32(result.count);
        digest_name_resolution(state, status, DigestField(result.name.bytes, result.name.length));
        return;
    }

    DigestField value = missing_reference();
    if (key.tag == DECL_COMPILED_CONTRACT) {
        if (imported != 0) { value = host.contract(host.context, key.module_name, key.name); }
    } else {
        if (key.tag == DECL_RECORD) {
            value = host.record(host.context, key.name);
        } else if (key.tag == DECL_TYPE_SET) {
            value = host.type_set(host.context, key.name);
        } else {
            FunctionReference function = host.function(host.context, key.name);
            if ((key.tag == DECL_CONSTANT && function.constant != 0)
                || (key.tag == DECL_EXTERNAL && function.external != 0)
                || (key.tag == DECL_IMPLEMENTATION && function.implementation != 0)) {
                value = function.declaration;
                if (key.tag == DECL_IMPLEMENTATION) {
                    u8 execution = u8(function.execution);
                    digest_field(state, DigestField(address_of(execution), 1u64));
                }
            }
        }
    }
    u8 present = u8(address_bits(value.bytes) != 0u64);
    digest_field(state, DigestField(address_of(present), 1u64));
    if (present != u8(0)) { digest_field(state, value); }
}

void digest_dependency_prefix(inout DigestState state, u64 declaration_count, u32 imported, ReferenceHost host) on cpu
    requires nonzero(host.symbol) {
    u64 index = 0u64;
    while (index < host.symbol_count) {
        DigestField symbol = unsafe_position<DigestField>(at(host.symbols, index * size_of<DigestField>()));
        digest_symbol(state, symbol, imported, host);
        index += 1u64;
    }
    digest_field(state, DigestField(address_of(declaration_count), 8u64));
}

struct DeclSpan { u64 off; u64 len; };

struct StoredDecl {
    u32 tag;
    u32 reserved;
    u64 name_off;
    u64 name_len;
    u64 mod_off;
    u64 mod_len;
    u64 imp_start;
    u64 imp_count;
};

struct DeclCell { OrderedNode node; StoredDecl decl; };

struct DeclSet {
    OrderedTree tree;
    Rows text;
    Rows imports;
};

void bd_ensure_rows(inout Rows rows, u64 needed, u64 stride) on cpu requires nonzero(stride) {
    if (needed <= rows.capacity) { return; }
    u64 cap = rows.capacity;
    if (cap == 0u64) { cap = 8u64; }
    while (cap < needed) {
        if (cap > 0x7fffffffffffffffu64) { abort_memory(); }
        cap = cap * 2u64;
    }
    if (cap > 0xffffffffffffffffu64 / stride) { abort_memory(); }
    u64 total = cap * stride;
    address next = address_bits(rows.data) == 0u64 ? alloc_bytes(total) : realloc_bytes(rows.data, total);
    if (address_bits(next) == 0u64) { abort_memory(); }
    rows.data = next;
    rows.capacity = cap;
}

u64 bd_append_blob(inout Rows buf, address src, u64 len) on cpu {
    u64 off = buf.count;
    if (len == 0u64) { return off; }
    if (len > 0xffffffffffffffffu64 - off) { abort_memory(); }
    bd_ensure_rows(buf, off + len, 1u64);
    copy_bytes(at(buf.data, off), src, len);
    buf.count = off + len;
    return off;
}

u64 bd_append_literal<const N:u32>(inout Rows buf, read array<u8,N> text) on cpu {
    return bd_append_blob(buf, address_of(text[0]), u64(N));
}

DigestField bd_slice_digest(Rows arena, u64 off, u64 len) on cpu {
    if (len == 0u64) { return DigestField(address(), 0u64); }
    return DigestField(at(arena.data, off), len);
}

ReadBytes bd_slice_read(Rows arena, u64 off, u64 len) on cpu {
    if (len == 0u64) { return ReadBytes(address(), 0u64); }
    return ReadBytes(at(arena.data, off), len);
}

NameBytes bd_slice_name(Rows arena, u64 off, u64 len) on cpu {
    if (len == 0u64) { return NameBytes(address(), 0u64); }
    return NameBytes(at(arena.data, off), len);
}

u32 decl_rank(u32 tag) on cpu {
    if (tag == DECL_IMPLEMENTATION) { return 4; }
    if (tag >= DECL_VALUE_NAME && tag <= DECL_TYPE_SET_NAME) { return tag + 1; }
    return tag;
}

bool decl_has_module(u32 tag) on cpu {
    return tag == DECL_COMPILED_CONTRACT || (tag >= DECL_VALUE_NAME && tag <= DECL_TYPE_SET_NAME);
}

bool decl_has_imports(u32 tag) on cpu {
    return tag >= DECL_VALUE_NAME && tag <= DECL_TYPE_SET_NAME;
}

i32 compare_decl_key(
    u32 tag, DigestField name, DigestField module_name, address imports, u64 import_count,
    address set, StoredDecl other
) on cpu {
    u32 r0 = decl_rank(tag);
    u32 r1 = decl_rank(other.tag);
    if (r0 != r1) { return r0 < r1 ? i32(-1) : i32(1); }
    Rows text = unsafe_position<DeclSet>(set).text;
    i32 c = compare_name(NameBytes(name.bytes, name.length), bd_slice_name(text, other.name_off, other.name_len));
    if (c != i32(0)) { return c; }
    if (decl_has_module(tag)) {
        c = compare_name(NameBytes(module_name.bytes, module_name.length), bd_slice_name(text, other.mod_off, other.mod_len));
        if (c != i32(0)) { return c; }
    }
    if (decl_has_imports(tag)) {
        Rows imps = unsafe_position<DeclSet>(set).imports;
        u64 limit = import_count < other.imp_count ? import_count : other.imp_count;
        u64 i = 0u64;
        while (i < limit) {
            DigestField lhs = unsafe_position<DigestField>(at(imports, i * size_of<DigestField>()));
            DeclSpan rhs = unsafe_position<DeclSpan>(at(imps.data, (other.imp_start + i) * size_of<DeclSpan>()));
            c = compare_name(NameBytes(lhs.bytes, lhs.length), bd_slice_name(text, rhs.off, rhs.len));
            if (c != i32(0)) { return c; }
            i += 1u64;
        }
        if (import_count != other.imp_count) { return import_count < other.imp_count ? i32(-1) : i32(1); }
    }
    return i32(0);
}

i32 compare_decl_stored(address left_set, StoredDecl left, address right_set, StoredDecl right) on cpu {
    u32 r0 = decl_rank(left.tag);
    u32 r1 = decl_rank(right.tag);
    if (r0 != r1) { return r0 < r1 ? i32(-1) : i32(1); }
    Rows lt = unsafe_position<DeclSet>(left_set).text;
    Rows rt = unsafe_position<DeclSet>(right_set).text;
    i32 c = compare_name(bd_slice_name(lt, left.name_off, left.name_len), bd_slice_name(rt, right.name_off, right.name_len));
    if (c != i32(0)) { return c; }
    if (decl_has_module(left.tag)) {
        c = compare_name(bd_slice_name(lt, left.mod_off, left.mod_len), bd_slice_name(rt, right.mod_off, right.mod_len));
        if (c != i32(0)) { return c; }
    }
    if (decl_has_imports(left.tag)) {
        Rows li = unsafe_position<DeclSet>(left_set).imports;
        Rows ri = unsafe_position<DeclSet>(right_set).imports;
        u64 limit = left.imp_count < right.imp_count ? left.imp_count : right.imp_count;
        u64 i = 0u64;
        while (i < limit) {
            DeclSpan ls = unsafe_position<DeclSpan>(at(li.data, (left.imp_start + i) * size_of<DeclSpan>()));
            DeclSpan rs = unsafe_position<DeclSpan>(at(ri.data, (right.imp_start + i) * size_of<DeclSpan>()));
            c = compare_name(bd_slice_name(lt, ls.off, ls.len), bd_slice_name(rt, rs.off, rs.len));
            if (c != i32(0)) { return c; }
            i += 1u64;
        }
        if (left.imp_count != right.imp_count) { return left.imp_count < right.imp_count ? i32(-1) : i32(1); }
    }
    return i32(0);
}

OrderedPlace decl_tree_seek_key(
    address set, u32 tag, DigestField name, DigestField module_name, address imports, u64 import_count
) on cpu {
    OrderedTree tree = unsafe_position<DeclSet>(set).tree;
    u64 stride = size_of<DeclCell>();
    u64 current = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (current != 0u64) {
        address node_addr = at(tree.records, (current - 1u64) * stride);
        address slot = at(node_addr, size_of<OrderedNode>());
        order = compare_decl_key(tag, name, module_name, imports, import_count, set, unsafe_position<StoredDecl>(slot));
        if (order == i32(0)) { return OrderedPlace(slot, parent, i32(0)); }
        parent = current;
        OrderedNode node = unsafe_position<OrderedNode>(node_addr);
        current = order < i32(0) ? node.left : node.right;
    }
    return OrderedPlace(address(), parent, order);
}

OrderedPlace decl_tree_seek_stored(address dst, address src, StoredDecl row) on cpu {
    OrderedTree tree = unsafe_position<DeclSet>(dst).tree;
    u64 stride = size_of<DeclCell>();
    u64 current = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (current != 0u64) {
        address node_addr = at(tree.records, (current - 1u64) * stride);
        address slot = at(node_addr, size_of<OrderedNode>());
        order = compare_decl_stored(src, row, dst, unsafe_position<StoredDecl>(slot));
        if (order == i32(0)) { return OrderedPlace(slot, parent, i32(0)); }
        parent = current;
        OrderedNode node = unsafe_position<OrderedNode>(node_addr);
        current = order < i32(0) ? node.left : node.right;
    }
    return OrderedPlace(address(), parent, order);
}

address ensure_decl_set(inout address handle) on cpu {
    if (handle == address()) {
        handle = alloc_zeroed(size_of<DeclSet>());
        if (handle == address()) { abort_memory(); }
    }
    return handle;
}

extern "C" void decl_set_insert(
    inout address set, u32 tag, DigestField name, DigestField module_name, address imports, u64 import_count
) on cpu {
    address dst = ensure_decl_set(set);
    OrderedPlace place = decl_tree_seek_key(dst, tag, name, module_name, imports, import_count);
    if (place.entry != address()) { return; }
    Rows text = unsafe_position<DeclSet>(dst).text;
    Rows imps = unsafe_position<DeclSet>(dst).imports;
    u64 name_off = bd_append_blob(text, name.bytes, name.length);
    u64 mod_off = bd_append_blob(text, module_name.bytes, module_name.length);
    u64 imp_start = imps.count;
    u64 i = 0u64;
    while (i < import_count) {
        DigestField imp = unsafe_position<DigestField>(at(imports, i * size_of<DigestField>()));
        u64 ioff = bd_append_blob(text, imp.bytes, imp.length);
        bd_ensure_rows(imps, imps.count + 1u64, size_of<DeclSpan>());
        unsafe_position<DeclSpan>(at(imps.data, imps.count * size_of<DeclSpan>())) = DeclSpan(ioff, imp.length);
        imps.count += 1u64;
        i += 1u64;
    }
    unsafe_position<DeclSet>(dst).text = text;
    unsafe_position<DeclSet>(dst).imports = imps;
    address slot = ordered_tree_insert_slot(
        address_of(unsafe_position<DeclSet>(dst).tree), size_of<DeclCell>(), place.parent, place.order
    );
    unsafe_position<StoredDecl>(slot) = StoredDecl(
        tag, 0, name_off, name.length, mod_off, module_name.length, imp_start, import_count
    );
}

void decl_set_insert_stored(address dst, address src, StoredDecl row) on cpu {
    OrderedPlace place = decl_tree_seek_stored(dst, src, row);
    if (place.entry != address()) { return; }
    Rows st = unsafe_position<DeclSet>(src).text;
    Rows si = unsafe_position<DeclSet>(src).imports;
    Rows dt = unsafe_position<DeclSet>(dst).text;
    Rows di = unsafe_position<DeclSet>(dst).imports;
    u64 name_off = row.name_len != 0u64 ? bd_append_blob(dt, at(st.data, row.name_off), row.name_len) : dt.count;
    u64 mod_off = row.mod_len != 0u64 ? bd_append_blob(dt, at(st.data, row.mod_off), row.mod_len) : dt.count;
    u64 imp_start = di.count;
    u64 i = 0u64;
    while (i < row.imp_count) {
        DeclSpan sp = unsafe_position<DeclSpan>(at(si.data, (row.imp_start + i) * size_of<DeclSpan>()));
        u64 ioff = sp.len != 0u64 ? bd_append_blob(dt, at(st.data, sp.off), sp.len) : dt.count;
        bd_ensure_rows(di, di.count + 1u64, size_of<DeclSpan>());
        unsafe_position<DeclSpan>(at(di.data, di.count * size_of<DeclSpan>())) = DeclSpan(ioff, sp.len);
        di.count += 1u64;
        i += 1u64;
    }
    unsafe_position<DeclSet>(dst).text = dt;
    unsafe_position<DeclSet>(dst).imports = di;
    address slot = ordered_tree_insert_slot(
        address_of(unsafe_position<DeclSet>(dst).tree), size_of<DeclCell>(), place.parent, place.order
    );
    unsafe_position<StoredDecl>(slot) = StoredDecl(
        row.tag, 0, name_off, row.name_len, mod_off, row.mod_len, imp_start, row.imp_count
    );
}

extern "C" void decl_set_release(address set) on cpu {
    if (set == address()) { return; }
    fact_tree_clear(address_of(unsafe_position<DeclSet>(set).tree));
    free_bytes(unsafe_position<DeclSet>(set).text.data);
    free_bytes(unsafe_position<DeclSet>(set).imports.data);
    free_bytes(set);
}

extern "C" void decl_set_merge(inout address dst, inout address src, u32 consume) on cpu {
    if (src == address() || dst == src) { return; }
    if (dst == address() && consume != 0) {
        dst = src;
        src = address();
        return;
    }
    address out = ensure_decl_set(dst);
    OrderedTree src_tree = unsafe_position<DeclSet>(src).tree;
    u64 stride = size_of<DeclCell>();
    u64 offset = 0u64;
    while (offset < src_tree.count) {
        StoredDecl row = unsafe_position<StoredDecl>(at(src_tree.records, offset * stride + size_of<OrderedNode>()));
        decl_set_insert_stored(out, src, row);
        offset += 1u64;
    }
    if (consume != 0) {
        decl_set_release(src);
        src = address();
    }
}

extern "C" address decl_set_complete(
    address direct, address world, cfn<address,address,DigestField> constant_inputs
) on cpu requires nonzero(constant_inputs) {
    address used = address();
    if (direct != address()) {
        address src = direct;
        decl_set_merge(used, src, 0);
    }
    if (used == address()) { return address(); }
    u64 stride = size_of<DeclCell>();
    u64 index = 0u64;
    while (index < unsafe_position<DeclSet>(used).tree.count) {
        OrderedTree tree = unsafe_position<DeclSet>(used).tree;
        StoredDecl row = unsafe_position<StoredDecl>(at(tree.records, index * stride + size_of<OrderedNode>()));
        if (row.tag == DECL_CONSTANT) {
            DigestField cname = bd_slice_digest(unsafe_position<DeclSet>(used).text, row.name_off, row.name_len);
            address more = constant_inputs(world, cname);
            if (more != address()) {
                decl_set_merge(used, more, 0);
            }
        }
        index += 1u64;
    }
    return used;
}

struct ImportIter {
    u32 mode;
    u32 reserved;
    MetaCursor cursor;
    address decl_set;
    u64 imp_start;
};

// Mode 0 reads cached manifest import strings via MetaCursor; Mode 1 reads DeclSet stored imports.
extern "C" NameBytes cached_import_name(address context, u64 index) on cpu {
    if (unsafe_position<ImportIter>(context).mode == 0) {
        MetaCursor cursor = unsafe_position<ImportIter>(context).cursor;
        if (index == 0u64) { cursor.position = 0u64; }
        let field = resource_text(cursor).value;
        unsafe_position<ImportIter>(context).cursor = cursor;
        return NameBytes(field.bytes, field.length);
    }
    address set = unsafe_position<ImportIter>(context).decl_set;
    u64 start = unsafe_position<ImportIter>(context).imp_start;
    Rows imps = unsafe_position<DeclSet>(set).imports;
    Rows text = unsafe_position<DeclSet>(set).text;
    DeclSpan sp = unsafe_position<DeclSpan>(at(imps.data, (start + index) * size_of<DeclSpan>()));
    return bd_slice_name(text, sp.off, sp.len);
}

cfn<NameBytes,address,u64> import_iter_fn() on cpu {
    return c_function(cached_import_name);
}

extern "C" void dependency_digest_set(address declarations, u32 imported, ReferenceHost host, address output) on cpu
    requires nonzero(host.symbol) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible) {
    u64 count = declarations == address() ? 0u64 : unsafe_position<DeclSet>(declarations).tree.count;
    DigestState state = sha256_start();
    digest_dependency_prefix(state, count, imported, host);
    if (count != 0u64) {
        OrderedTree tree = unsafe_position<DeclSet>(declarations).tree;
        Rows text = unsafe_position<DeclSet>(declarations).text;
        u64 stride = size_of<DeclCell>();
        cfn<NameBytes,address,u64> name_fn = import_iter_fn();
        u64 cur = ordered_tree_first(tree, stride);
        while (cur != 0u64) {
            StoredDecl row = unsafe_position<StoredDecl>(at(tree.records, (cur - 1u64) * stride + size_of<OrderedNode>()));
            ImportIter iter = ImportIter(1, 0, MetaCursor(ReadBytes(address(), 0u64), 0u64), declarations, row.imp_start);
            ReferenceKey key = ReferenceKey(
                bd_slice_digest(text, row.name_off, row.name_len),
                bd_slice_digest(text, row.mod_off, row.mod_len),
                address_of(iter), row.imp_count, row.tag
            );
            digest_reference_encoding(state, key, name_fn);
            digest_reference_result(state, key, imported, host, name_fn);
            cur = ordered_tree_next(tree, stride, cur);
        }
    }
    sha256_finish(state, output);
}

bool digest_matches(address left, address right) on cpu {
    u64 index = 0u64;
    while (index < 32u64) {
        u8 a = unsafe_position<u8>(at(left, index));
        u8 b = unsafe_position<u8>(at(right, index));
        if (a != b) { return false; }
        index += 1u64;
    }
    return true;
}

extern "C" bool matches_dependency_reuse(DigestField declarations, u64 count, u32 imported,
    ReferenceHost host, address expected) on cpu
    requires nonzero(host.symbol) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible) {
    DigestState state = sha256_start();
    digest_dependency_prefix(state, count, imported, host);
    MetaCursor rows = MetaCursor(ReadBytes(declarations.bytes, declarations.length), 0u64);
    cfn<NameBytes,address,u64> name_fn = import_iter_fn();
    u64 index = 0u64;
    while (index < count) {
        let row = next_cached_manifest_key(rows);
        digest_field(state, DigestField(row.encoding.bytes, row.encoding.length));
        ImportIter imports = ImportIter(0, 0, MetaCursor(row.imports, 0u64), address(), 0u64);
        let key = ReferenceKey(DigestField(row.name.bytes, row.name.length),
            DigestField(row.module_name.bytes, row.module_name.length), address_of(imports),
            row.import_count, row.tag);
        digest_reference_result(state, key, imported, host, name_fn);
        index += 1u64;
    }
    array<u8,32> digest = array<u8,32>(u8(0));
    address bytes = address_of(digest[0]);
    sha256_finish(state, bytes);
    return digest_matches(bytes, expected);
}

SourceScope interface_scope(NameBytes name, DigestField root) on cpu {
    return compare_name(name, NameBytes(root.bytes, root.length)) == 0 ? SourceScope::Full : SourceScope::Preamble;
}

bool separate_implementation(SourceModule files) on cpu {
    return compare_name(
        NameBytes(files.interface.path.bytes, files.interface.path.length),
        NameBytes(files.implementation.path.bytes, files.implementation.path.length)
    ) != i32(0);
}

DigestField trim_end_utf8(DigestField text, u64 start, u64 end) on cpu {
    u64 cur = end;
    while (cur > start) {
        u32 last = u32(unsafe_position<u8>(at(text.bytes, cur - 1u64)));
        if (last == 32 || (last >= 9 && last <= 13)) {
            cur -= 1u64;
        } else if (cur >= start + 2u64) {
            u32 prev = u32(unsafe_position<u8>(at(text.bytes, cur - 2u64)));
            if (prev == 194 && (last == 133 || last == 160)) {
                cur -= 2u64;
            } else if (cur >= start + 3u64) {
                u32 b0 = u32(unsafe_position<u8>(at(text.bytes, cur - 3u64)));
                bool ws3 = (b0 == 225 && prev == 154 && last == 128)
                    || (b0 == 226 && prev == 128 && ((last >= 128 && last <= 138) || last == 168 || last == 169 || last == 175))
                    || (b0 == 226 && prev == 129 && last == 159)
                    || (b0 == 227 && prev == 128 && last == 128);
                if (ws3) { cur -= 3u64; } else { break; }
            } else {
                break;
            }
        } else {
            break;
        }
    }
    return DigestField(cur == start ? text.bytes : at(text.bytes, start), cur - start);
}

struct SourceSignature { DigestField name; DigestField signature; };
struct SignatureSpan { address signatures; u64 count; };
struct SourceRegion {
    DigestField path;
    DigestField text;
    u64 preamble_end;
    u32 include_signatures;
    SignatureSpan rows;
    u64 capacity;
};
struct SourceRegionCell { OrderedNode node; SourceRegion region; };

OrderedPlace source_region(address regions, DigestField path) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(regions);
    u64 stride = size_of<SourceRegionCell>();
    NameBytes key = NameBytes(path.bytes, path.length);
    u64 current = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (current != 0u64) {
        address node_addr = at(tree.records, (current - 1u64) * stride);
        address slot = at(node_addr, size_of<OrderedNode>());
        DigestField stored = unsafe_position<SourceRegion>(slot).path;
        order = compare_name(key, NameBytes(stored.bytes, stored.length));
        if (order == i32(0)) { return OrderedPlace(slot, parent, i32(0)); }
        parent = current;
        OrderedNode node = unsafe_position<OrderedNode>(node_addr);
        current = order < i32(0) ? node.left : node.right;
    }
    return OrderedPlace(address(), parent, order);
}

void append_source_signature(address slot, SourceSignature signature) on cpu {
    SourceRegion region = unsafe_position<SourceRegion>(slot);
    if (region.rows.count == region.capacity) {
        let capacity = max(4u64, region.capacity * 2u64);
        let bytes = capacity * size_of<SourceSignature>();
        region.rows.signatures = region.capacity == 0u64
            ? alloc_bytes(bytes)
            : realloc_bytes(region.rows.signatures, bytes);
        region.capacity = capacity;
    }
    unsafe_position<SourceSignature>(at(region.rows.signatures, region.rows.count * size_of<SourceSignature>())) = signature;
    region.rows.count += 1u64;
    unsafe_position<SourceRegion>(slot) = region;
}

void release_source_regions(address regions) on cpu {
    let stride = size_of<SourceRegionCell>();
    FactCursor cursor = ordered_tree_cursor(regions, stride);
    address slot = ordered_tree_step(regions, stride, address_of(cursor), 0);
    while (slot != address()) {
        let rows = unsafe_position<SourceRegion>(slot).rows;
        if (rows.count != 0u64) { free_bytes(rows.signatures); }
        slot = ordered_tree_step(regions, stride, address_of(cursor), 0);
    }
    fact_tree_clear(regions);
}

void sha256_source(DigestField prefix, SignatureSpan input, address output) on cpu {
    DigestState state = sha256_start();
    digest_field(state, prefix);
    u64 index = 0u64;
    while (index < input.count) {
        SourceSignature row = unsafe_position<SourceSignature>(
            at(input.signatures, index * size_of<SourceSignature>()));
        digest_field(state, row.name);
        digest_field(state, row.signature);
        index += 1u64;
    }
    sha256_finish(state, output);
}

void plan_source_region(address regions, SourceContent source, SourceScope scope) on cpu {
    let place = source_region(regions, source.path);
    address slot = place.entry;
    if (slot == address()) {
        slot = ordered_tree_insert_slot(regions, size_of<SourceRegionCell>(), place.parent, place.order);
        unsafe_position<SourceRegion>(slot) = SourceRegion(source.path, source.text, 0xffffffffffffffffu64, 0,
            SignatureSpan(address(), 0u64), 0u64);
    }
    if (scope == SourceScope::Signatures) { unsafe_position<SourceRegion>(slot).include_signatures = 1; }
}

struct PendingSourceRow {
    u64 mod_off;
    u64 mod_len;
    u64 path_off;
    u64 path_len;
    u64 scope_off;
    u64 scope_len;
};

struct PendingReqRow {
    u64 name_off;
    u64 name_len;
    u64 kind_off;
    u64 kind_len;
};

struct SourceManifestStore {
    Rows arena;
    Rows fingerprints;
    Rows instances;
    Rows sources;
    Rows requirements;
    ManifestExpected expected;
};

void write_source_digest(
    address regions, SourceContent source, NameBytes name, SourceScope scope,
    inout Rows arena, inout Rows pending, inout Rows fingerprints
) on cpu {
    DigestField prefix = source.text;
    SignatureSpan signatures = SignatureSpan(address(), 0u64);
    if (scope != SourceScope::Full) {
        let slot = source_region(regions, source.path).entry;
        let region = unsafe_position<SourceRegion>(slot);
        let end = region.preamble_end == 0xffffffffffffffffu64 ? source.text.length : region.preamble_end;
        prefix = trim_end_utf8(source.text, 0u64, end);
        if (scope == SourceScope::Signatures) { signatures = region.rows; }
    }
    u64 mod_off = bd_append_blob(arena, name.bytes, name.length);
    u64 path_off = bd_append_blob(arena, source.path.bytes, source.path.length);
    u64 scope_off = 0u64;
    u64 scope_len = 0u64;
    if (scope == SourceScope::Full) {
        scope_off = bd_append_literal(arena, "full_source");
        scope_len = 11u64;
    } else if (scope == SourceScope::Preamble) {
        scope_off = bd_append_literal(arena, "preamble");
        scope_len = 8u64;
    } else {
        scope_off = bd_append_literal(arena, "preamble_and_function_signatures");
        scope_len = 32u64;
    }
    bd_ensure_rows(pending, pending.count + 1u64, size_of<PendingSourceRow>());
    unsafe_position<PendingSourceRow>(at(pending.data, pending.count * size_of<PendingSourceRow>())) =
        PendingSourceRow(mod_off, name.length, path_off, source.path.length, scope_off, scope_len);
    pending.count += 1u64;

    bd_ensure_rows(fingerprints, fingerprints.count + 32u64, 1u64);
    sha256_source(prefix, signatures, at(fingerprints.data, fingerprints.count));
    fingerprints.count += 32u64;
}

extern "C" address capture_source_manifest(
    SourceManifestRequest request,
    address modules, u64 module_count,
    address definitions, u64 definition_count,
    address requirements, u64 requirement_count,
    u32 exports
) on cpu {
    OrderedTree table = OrderedTree(address(), 0u64, 0u64, 0u64);
    let regions = address_of(table);
    u64 index = 0u64;
    while (index < module_count) {
        SourceModule files = unsafe_position<SourceModule>(at(modules, index * size_of<SourceModule>()));
        NameBytes mname = NameBytes(files.name.bytes, files.name.length);
        SourceScope scope = interface_scope(mname, request.module_name);
        if (scope != SourceScope::Full) {
            plan_source_region(regions, files.interface, scope);
        }
        if (separate_implementation(files)) {
            plan_source_region(regions, files.implementation, SourceScope::Signatures);
        }
        index += 1u64;
    }

    index = 0u64;
    while (index < definition_count) {
        SourceDefinition definition = unsafe_position<SourceDefinition>(
            at(definitions, index * size_of<SourceDefinition>()));
        let slot = source_region(regions, definition.path).entry;
        if (slot != address()) {
            let region = unsafe_position<SourceRegion>(slot);
            unsafe_position<SourceRegion>(slot).preamble_end = min(region.preamble_end, definition.start);
            if (region.include_signatures != 0 && definition.signature_end != 0xffffffffffffffffu64
                && definition.constant == 0 && definition.external == 0) {
                let signature = trim_end_utf8(region.text, definition.start, definition.signature_end);
                append_source_signature(slot, SourceSignature(definition.name, signature));
            }
        }
        index += 1u64;
    }

    Rows arena = empty_rows();
    u64 path_off = bd_append_blob(arena, request.path.bytes, request.path.length);
    u64 root_off = bd_append_blob(arena, request.root.bytes, request.root.length);
    u64 wd_off = bd_append_blob(arena, request.working_directory.bytes, request.working_directory.length);
    u64 mod_off = bd_append_blob(arena, request.module_name.bytes, request.module_name.length);
    u64 comp_off = bd_append_blob(arena, request.compiler.bytes, request.compiler.length);
    u64 sel1_off = bd_append_blob(arena, request.selection_first.bytes, request.selection_first.length);
    u64 sel2_off = bd_append_blob(arena, request.selection_second.bytes, request.selection_second.length);

    Rows inst_spans = empty_rows();
    index = 0u64;
    while (index < request.selection_instance_count) {
        DigestField inst = unsafe_position<DigestField>(at(request.selection_instances, index * size_of<DigestField>()));
        u64 ioff = bd_append_blob(arena, inst.bytes, inst.length);
        bd_ensure_rows(inst_spans, inst_spans.count + 1u64, size_of<DeclSpan>());
        unsafe_position<DeclSpan>(at(inst_spans.data, inst_spans.count * size_of<DeclSpan>())) = DeclSpan(ioff, inst.length);
        inst_spans.count += 1u64;
        index += 1u64;
    }

    Rows pending_sources = empty_rows();
    Rows fingerprints = empty_rows();
    for (implementation in 0..2) {
        index = 0u64;
        while (index < module_count) {
            SourceModule files = unsafe_position<SourceModule>(at(modules, index * size_of<SourceModule>()));
            NameBytes mname = NameBytes(files.name.bytes, files.name.length);
            if (implementation == 0) {
                write_source_digest(regions, files.interface, mname, interface_scope(mname, request.module_name),
                    arena, pending_sources, fingerprints);
            } else if (separate_implementation(files)) {
                write_source_digest(regions, files.implementation, mname, SourceScope::Signatures,
                    arena, pending_sources, fingerprints);
            }
            index += 1u64;
        }
    }
    release_source_regions(regions);

    Rows pending_reqs = empty_rows();
    if (exports != 0 && requirement_count != 0u64) {
        index = 0u64;
        while (index < requirement_count) {
            SourceRequirement row = unsafe_position<SourceRequirement>(
                at(requirements, index * size_of<SourceRequirement>()));
            if (row.root != 0 && row.public != 0) {
                u64 noff = bd_append_blob(arena, row.name.bytes, row.name.length);
                u64 koff = 0u64;
                u64 klen = 0u64;
                if (row.execution == 0) { koff = bd_append_literal(arena, "invocation"); klen = 10u64; }
                else if (row.execution == 1) { koff = bd_append_literal(arena, "domain"); klen = 6u64; }
                else { koff = bd_append_literal(arena, "host"); klen = 4u64; }
                bd_ensure_rows(pending_reqs, pending_reqs.count + 1u64, size_of<PendingReqRow>());
                unsafe_position<PendingReqRow>(at(pending_reqs.data, pending_reqs.count * size_of<PendingReqRow>())) =
                    PendingReqRow(noff, row.name.length, koff, klen);
                pending_reqs.count += 1u64;
            }
            index += 1u64;
        }
    }

    // Arena is now frozen; materialize ReadBytes views into ManifestExpected.
    Rows out_instances = empty_rows();
    if (inst_spans.count != 0u64) {
        bd_ensure_rows(out_instances, inst_spans.count, size_of<ReadBytes>());
        index = 0u64;
        while (index < inst_spans.count) {
            DeclSpan sp = unsafe_position<DeclSpan>(at(inst_spans.data, index * size_of<DeclSpan>()));
            unsafe_position<ReadBytes>(at(out_instances.data, index * size_of<ReadBytes>())) = bd_slice_read(arena, sp.off, sp.len);
            index += 1u64;
        }
        out_instances.count = inst_spans.count;
    }
    free_bytes(inst_spans.data);

    Rows out_sources = empty_rows();
    if (pending_sources.count != 0u64) {
        bd_ensure_rows(out_sources, pending_sources.count, size_of<ManifestReadSource>());
        index = 0u64;
        while (index < pending_sources.count) {
            PendingSourceRow ps = unsafe_position<PendingSourceRow>(at(pending_sources.data, index * size_of<PendingSourceRow>()));
            unsafe_position<ManifestReadSource>(at(out_sources.data, index * size_of<ManifestReadSource>())) = ManifestReadSource(
                bd_slice_read(arena, ps.mod_off, ps.mod_len),
                bd_slice_read(arena, ps.path_off, ps.path_len),
                bd_slice_read(arena, ps.scope_off, ps.scope_len),
                at(fingerprints.data, index * 32u64)
            );
            index += 1u64;
        }
        out_sources.count = pending_sources.count;
    }
    free_bytes(pending_sources.data);

    Rows out_reqs = empty_rows();
    if (pending_reqs.count != 0u64) {
        bd_ensure_rows(out_reqs, pending_reqs.count, size_of<ManifestReadRequirement>());
        index = 0u64;
        while (index < pending_reqs.count) {
            PendingReqRow pr = unsafe_position<PendingReqRow>(at(pending_reqs.data, index * size_of<PendingReqRow>()));
            unsafe_position<ManifestReadRequirement>(at(out_reqs.data, index * size_of<ManifestReadRequirement>())) = ManifestReadRequirement(
                bd_slice_read(arena, pr.name_off, pr.name_len),
                bd_slice_read(arena, pr.kind_off, pr.kind_len)
            );
            index += 1u64;
        }
        out_reqs.count = pending_reqs.count;
    }
    free_bytes(pending_reqs.data);

    ManifestExpected expected = ManifestExpected(
        ManifestIdentity(
            bd_slice_read(arena, path_off, request.path.length),
            bd_slice_read(arena, root_off, request.root.length),
            bd_slice_read(arena, wd_off, request.working_directory.length),
            bd_slice_read(arena, mod_off, request.module_name.length),
            bd_slice_read(arena, comp_off, request.compiler.length),
            request.max_parameter_bytes
        ),
        ManifestChoice(
            bd_slice_read(arena, sel1_off, request.selection_first.length),
            bd_slice_read(arena, sel2_off, request.selection_second.length),
            out_instances.data, out_instances.count, request.selection_tag
        ),
        out_sources.data, out_sources.count,
        out_reqs.data, out_reqs.count
    );
    address mem = alloc_bytes(size_of<SourceManifestStore>());
    if (mem == address()) { abort_memory(); }
    unsafe_position<SourceManifestStore>(mem) = SourceManifestStore(
        arena, fingerprints, out_instances, out_sources, out_reqs, expected
    );
    return mem;
}

extern "C" void release_source_manifest(address manifest) on cpu {
    if (manifest == address()) { return; }
    SourceManifestStore store = unsafe_position<SourceManifestStore>(manifest);
    free_bytes(store.arena.data);
    free_bytes(store.fingerprints.data);
    free_bytes(store.instances.data);
    free_bytes(store.sources.data);
    free_bytes(store.requirements.data);
    free_bytes(manifest);
}

extern "C" ReuseMatch match_source_manifest(DigestField input, address manifest) on cpu {
    address expected = address_of(unsafe_position<SourceManifestStore>(manifest).expected);
    ManifestReadResult r = read_manifest(ReadBytes(input.bytes, input.length), 0, expected);
    return ReuseMatch(
        r.imports_digest,
        r.native_digest,
        DigestField(r.declarations.bytes.bytes, r.declarations.bytes.length),
        r.declarations.count,
        DigestField(r.invalid_text.bytes, r.invalid_text.length),
        r.status
    );
}

struct DeclEncodeRow {
    ReadBytes name;
    ReadBytes module_name;
    address imports;
    u64 import_count;
    u32 tag;
};

extern "C" ManifestHostBytes encode_source_manifest(
    address manifest, address imports_digest, address native_digest, address declarations
) on cpu {
    Rows enc_decls = empty_rows();
    Rows enc_imps = empty_rows();
    if (declarations != address()) {
        OrderedTree tree = unsafe_position<DeclSet>(declarations).tree;
        Rows text = unsafe_position<DeclSet>(declarations).text;
        Rows imps = unsafe_position<DeclSet>(declarations).imports;
        if (imps.count != 0u64) {
            bd_ensure_rows(enc_imps, imps.count, size_of<ReadBytes>());
        }
        if (tree.count != 0u64) {
            bd_ensure_rows(enc_decls, tree.count, size_of<DeclEncodeRow>());
        }
        u64 stride = size_of<DeclCell>();
        u64 cur = ordered_tree_first(tree, stride);
        while (cur != 0u64) {
            StoredDecl row = unsafe_position<StoredDecl>(at(tree.records, (cur - 1u64) * stride + size_of<OrderedNode>()));
            u64 imp_base = enc_imps.count;
            u64 i = 0u64;
            while (i < row.imp_count) {
                DeclSpan sp = unsafe_position<DeclSpan>(at(imps.data, (row.imp_start + i) * size_of<DeclSpan>()));
                unsafe_position<ReadBytes>(at(enc_imps.data, enc_imps.count * size_of<ReadBytes>())) =
                    bd_slice_read(text, sp.off, sp.len);
                enc_imps.count += 1u64;
                i += 1u64;
            }
            address imp_ptr = row.imp_count == 0u64 ? address() : at(enc_imps.data, imp_base * size_of<ReadBytes>());
            unsafe_position<DeclEncodeRow>(at(enc_decls.data, enc_decls.count * size_of<DeclEncodeRow>())) = DeclEncodeRow(
                bd_slice_read(text, row.name_off, row.name_len),
                bd_slice_read(text, row.mod_off, row.mod_len),
                imp_ptr, row.imp_count, row.tag
            );
            enc_decls.count += 1u64;
            cur = ordered_tree_next(tree, stride, cur);
        }
    }
    let res = encode_manifest_bytes(
        unsafe_position<SourceManifestStore>(manifest).expected,
        imports_digest, native_digest, enc_decls.data, enc_decls.count
    );
    free_bytes(enc_decls.data);
    free_bytes(enc_imps.data);
    return ManifestHostBytes(res.data, res.length, res.error.kind, res.error.native_code);
}

void bd_write_u64_le(address dst, u64 off, u64 value) on cpu {
    u64 i = 0u64;
    while (i < 8u64) {
        unsafe_position<u8>(at(dst, off + i)) = u8(value >> (i * 8u64));
        i += 1u64;
    }
}

extern "C" ManifestHostBytes encode_entry_contracts(address entries, u64 count) on cpu {
    u64 total = 8u64;
    u64 i = 0u64;
    while (i < count) {
        EntryContract item = unsafe_position<EntryContract>(at(entries, i * size_of<EntryContract>()));
        if (item.name.length > 0xffffffffffffffffu64 - 16u64) { return ManifestHostBytes(address(), 0u64, 1, 8); }
        u64 entry_size = 16u64 + item.name.length;
        if (item.bytes.length > 0xffffffffffffffffu64 - entry_size) { return ManifestHostBytes(address(), 0u64, 1, 8); }
        entry_size += item.bytes.length;
        if (entry_size > 0xffffffffffffffffu64 - total) { return ManifestHostBytes(address(), 0u64, 1, 8); }
        total += entry_size;
        i += 1u64;
    }
    address data = HeapAlloc(GetProcessHeap(), 0, total);
    if (data == address()) { return ManifestHostBytes(address(), 0u64, 1, 8); }
    bd_write_u64_le(data, 0u64, count);
    u64 pos = 8u64;
    i = 0u64;
    while (i < count) {
        EntryContract item = unsafe_position<EntryContract>(at(entries, i * size_of<EntryContract>()));
        bd_write_u64_le(data, pos, item.name.length);
        pos += 8u64;
        if (item.name.length != 0u64) {
            copy_bytes(at(data, pos), item.name.bytes, item.name.length);
            pos += item.name.length;
        }
        bd_write_u64_le(data, pos, item.bytes.length);
        pos += 8u64;
        if (item.bytes.length != 0u64) {
            copy_bytes(at(data, pos), item.bytes.bytes, item.bytes.length);
            pos += item.bytes.length;
        }
        i += 1u64;
    }
    return ManifestHostBytes(data, total, 0, 0);
}
