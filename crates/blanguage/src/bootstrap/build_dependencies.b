module bootstrap.build_dependencies;
import bootstrap.build_digest;
import bootstrap.ordered_tree;
import bootstrap.declarations;
import bootstrap.names;
import bootstrap.metadata_read;
import blink.windows.coff;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

const u32 SOURCE_HEAP_EXCEPTIONS = 4;

address at(address base,u64 offset) on cpu {
    return unsafe_address(address_bits(base)+offset);
}

DigestField missing_reference() on cpu { return DigestField(unsafe_address(0u64), 0u64); }

void digest_symbol(inout DigestState state, DigestField name, u32 imported, ReferenceHost host) on cpu
    requires nonzero(host.symbol) requires nonzero(host.requirement) {
    digest_field(state, name);
    CompiledSymbol symbol = CompiledSymbol(missing_reference(), missing_reference(), missing_reference(), missing_reference());
    if (imported != 0) { symbol = host.symbol(host.context, name); }
    u8 bound = u8(address_bits(symbol.contract.bytes) != 0u64);
    digest_field(state, DigestField(address_of(bound), 1u64));
    if (bound == u8(0)) { return; }

    digest_field(state, symbol.contract);
    digest_field(state, symbol.declaration);
    u32 selected = host.requirement(host.context, symbol.provider, symbol.name);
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
    requires nonzero(host.next_symbol) requires nonzero(host.symbol)
    requires nonzero(host.requirement) {
    DigestField symbol = host.next_symbol(host.symbol_stream);
    while (address_bits(symbol.bytes) != 0u64) {
        digest_symbol(state, symbol, imported, host);
        symbol = host.next_symbol(host.symbol_stream);
    }
    digest_field(state, DigestField(address_of(declaration_count), 8u64));
}

extern "C" void dependency_digest(u64 declaration_count, u32 imported, ReferenceHost host,
    ReferenceEntries entries, address output) on cpu
    requires nonzero(host.next_symbol) requires nonzero(entries.next) requires nonzero(entries.name)
    requires nonzero(host.symbol) requires nonzero(host.requirement) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible) {
    DigestState state = sha256_start();
    digest_dependency_prefix(state, declaration_count, imported, host);
    ReferenceKey key = entries.next(entries.stream);
    while (address_bits(key.name.bytes) != 0u64) {
        digest_reference_encoding(state, key, entries.name);
        digest_reference_result(state, key, imported, host, entries.name);
        key = entries.next(entries.stream);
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

// A qualified-owner query and an unqualified search each begin at the first import.
extern "C" NameBytes cached_import_name(address context, u64 index) on cpu {
    MetaCursor cursor = unsafe_position<MetaCursor>(context);
    if (index == 0u64) { cursor.position = 0u64; }
    let field = resource_text(cursor).value;
    unsafe_position<MetaCursor>(context) = cursor;
    return NameBytes(field.bytes, field.length);
}

extern "C" bool matches_dependency_reuse(DigestField declarations, u64 count, u32 imported,
    ReferenceHost host, address expected) on cpu
    requires nonzero(host.next_symbol)
    requires nonzero(host.symbol) requires nonzero(host.requirement) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible) {
    DigestState state = sha256_start();
    digest_dependency_prefix(state, count, imported, host);
    MetaCursor rows = MetaCursor(ReadBytes(declarations.bytes, declarations.length), 0u64);
    u64 index = 0u64;
    while (index < count) {
        let row = next_cached_manifest_key(rows);
        digest_field(state, DigestField(row.encoding.bytes, row.encoding.length));
        MetaCursor imports = MetaCursor(row.imports, 0u64);
        let key = ReferenceKey(DigestField(row.name.bytes, row.name.length),
            DigestField(row.module_name.bytes, row.module_name.length), address_of(imports),
            row.import_count, row.tag);
        digest_reference_result(state, key, imported, host, c_function(cached_import_name));
        index += 1u64;
    }
    array<u8,32> digest = array<u8,32>(u8(0));
    address bytes = address_of(digest[0]);
    sha256_finish(state, bytes);
    return digest_matches(bytes, expected);
}

extern "C" u32 matches_object_reuse(DigestField declarations, u64 count, u32 imported, ReferenceHost host, ObjectReuse reuse) on cpu
    requires nonzero(host.next_symbol)
    requires nonzero(host.symbol) requires nonzero(host.requirement) requires nonzero(host.function)
    requires nonzero(host.record) requires nonzero(host.type_set) requires nonzero(host.contract)
    requires nonzero(host.value_names.visible) requires nonzero(host.record_names.visible)
    requires nonzero(host.type_set_names.visible) requires nonzero(reuse.load_runtime) {
    if (!matches_dependency_reuse(declarations, count, imported, host, reuse.imports)) { return 0; }
    if (address_bits(reuse.runtime) == 0u64) { return 1; }
    array<u8,32> digest = array<u8,32>(u8(0));
    address bytes = address_of(digest[0]);
    if (reuse.load_runtime(reuse.context, bytes) == 0) { return 0; }
    return digest_matches(bytes, reuse.runtime) ? 1 : 0;
}

SourceScope interface_scope(NameBytes name, DigestField root) on cpu {
    return compare_name(name, NameBytes(root.bytes, root.length)) == 0 ? SourceScope::Full : SourceScope::Preamble;
}

bool separate_implementation(ModuleSources files, cfn<i32,address,address> order) on cpu
    requires nonzero(order) {
    address interface = files.interface.source;
    address implementation = files.implementation.source;
    return order(address_of(interface), address_of(implementation)) != 0;
}

struct SourceSignature { DigestField name; DigestField signature; };
struct SignatureSpan { address signatures; u64 count; };
struct SourceRegion {
    address source;
    u64 preamble_end;
    u32 include_signatures;
    SignatureSpan rows;
    u64 capacity;
};
struct SourceRegionCell { OrderedNode node; SourceRegion region; };

OrderedPlace source_region(address regions, address source, cfn<i32,address,address> compare) on cpu
    requires nonzero(compare) {
    return ordered_tree_seek(regions, size_of<SourceRegionCell>(), address_of(source), compare);
}

void append_source_signature(address slot, SourceSignature signature) on cpu {
    SourceRegion region = unsafe_position<SourceRegion>(slot);
    if (region.rows.count == region.capacity) {
        let capacity = max(4u64, region.capacity * 2u64);
        let bytes = capacity * size_of<SourceSignature>();
        let heap = GetProcessHeap();
        region.rows.signatures = region.capacity == 0u64
            ? HeapAlloc(heap, SOURCE_HEAP_EXCEPTIONS, bytes)
            : HeapReAlloc(heap, SOURCE_HEAP_EXCEPTIONS, region.rows.signatures, bytes);
        region.capacity = capacity;
    }
    unsafe_position<SourceSignature>(at(region.rows.signatures, region.rows.count * size_of<SourceSignature>())) = signature;
    region.rows.count += 1u64;
    unsafe_position<SourceRegion>(slot) = region;
}

void release_source_regions(address regions) on cpu {
    let heap = GetProcessHeap();
    let stride = size_of<SourceRegionCell>();
    FactCursor cursor = ordered_tree_cursor(regions, stride);
    address slot = ordered_tree_step(regions, stride, address_of(cursor), 0);
    while (slot != address()) {
        let rows = unsafe_position<SourceRegion>(slot).rows;
        if (rows.count != 0u64) { HeapFree(heap, 0, rows.signatures); }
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

void plan_source_region(address regions, address source, SourceScope scope, cfn<i32,address,address> order) on cpu
    requires nonzero(order) {
    let place = source_region(regions, source, order);
    address slot = place.entry;
    if (slot == address()) {
        slot = ordered_tree_insert_slot(regions, size_of<SourceRegionCell>(), place.parent, place.order);
        unsafe_position<SourceRegion>(slot) = SourceRegion(source, 0xffffffffffffffffu64, 0,
            SignatureSpan(address(), 0u64), 0u64);
    }
    if (scope == SourceScope::Signatures) { unsafe_position<SourceRegion>(slot).include_signatures = 1; }
}

void emit_source_digest(address regions, SourceContent source, NameBytes name, SourceScope scope, SourceHost host) on cpu
    requires nonzero(host.path_order) requires nonzero(host.text_range) requires nonzero(host.emit_source) {
    DigestField prefix = source.text;
    SignatureSpan signatures = SignatureSpan(address(), 0u64);
    if (scope != SourceScope::Full) {
        let slot = source_region(regions, source.source, host.path_order).entry;
        let region = unsafe_position<SourceRegion>(slot);
        let end = region.preamble_end == 0xffffffffffffffffu64 ? source.text.length : region.preamble_end;
        prefix = host.text_range(source.source, 0u64, end);
        if (scope == SourceScope::Signatures) { signatures = region.rows; }
    }
    array<u64,4> fingerprint = array<u64,4>(0u64, 0u64, 0u64, 0u64);
    address output = address_of(fingerprint[0]);
    sha256_source(prefix, signatures, output);
    host.emit_source(host.output, SourceFile(source.source, DigestField(name.bytes, name.length)),
        scope, output);
}

extern "C" void capture_sources(read Catalog modules, DigestField root, SourceHost host, u32 exports) on cpu
    requires nonzero(host.module_sources)
    requires nonzero(host.next_definition) requires nonzero(host.next_requirement)
    requires nonzero(host.path_order) requires nonzero(host.text_range)
    requires nonzero(host.emit_source)
    requires nonzero(host.emit_requirement) {
    OrderedTree table = OrderedTree(address(), 0u64, 0u64, 0u64);
    let regions = address_of(table);
    u64 index = 0u64;
    while (index < modules.count) {
        Entry entry = ordered_entry(modules.ordered, index);
        ModuleSources files = host.module_sources(entry.value);
        SourceScope scope = interface_scope(entry.name, root);
        if (scope != SourceScope::Full) {
            plan_source_region(regions, files.interface.source, scope, host.path_order);
        }
        if (separate_implementation(files, host.path_order)) {
            plan_source_region(regions, files.implementation.source, SourceScope::Signatures, host.path_order);
        }
        index += 1u64;
    }

    SourceDefinition definition = host.next_definition(host.declarations);
    while (definition.source != address()) {
        let slot = source_region(regions, definition.source, host.path_order).entry;
        if (slot != address()) {
            let region = unsafe_position<SourceRegion>(slot);
            unsafe_position<SourceRegion>(slot).preamble_end = min(region.preamble_end, definition.start);
            if (region.include_signatures != 0 && definition.signature_end != 0xffffffffffffffffu64
                && definition.constant == 0 && definition.external == 0) {
                let signature = host.text_range(definition.source, definition.start, definition.signature_end);
                append_source_signature(slot, SourceSignature(definition.name, signature));
            }
        }
        definition = host.next_definition(host.declarations);
    }

    for (implementation in 0..2) {
        index = 0u64;
        while (index < modules.count) {
            Entry entry = ordered_entry(modules.ordered, index);
            ModuleSources files = host.module_sources(entry.value);
            if (implementation == 0) {
                emit_source_digest(regions, files.interface, entry.name, interface_scope(entry.name, root), host);
            } else if (separate_implementation(files, host.path_order)) {
                emit_source_digest(regions, files.implementation, entry.name, SourceScope::Signatures, host);
            }
            index += 1u64;
        }
    }

    release_source_regions(regions);

    if (exports != 0) {
        SourceRequirement row = host.next_requirement(host.requirements);
        while (address_bits(row.name.bytes) != 0u64) {
            if (row.root != 0 && row.public != 0) {
                host.emit_requirement(host.output, row.name, row.execution);
            }
            row = host.next_requirement(host.requirements);
        }
    }
}

address declaration_slot(OrderedTree tree, u64 stride, u64 offset) on cpu {
    return at(tree.records, offset * stride + size_of<OrderedNode>());
}

address next_declaration_slot(address owner, address cursor, u64 stride) on cpu {
    let tree = unsafe_position<OrderedTree>(owner);
    let previous = unsafe_position<u64>(cursor);
    let index = previous == 0u64 ? ordered_tree_first(tree, stride) : ordered_tree_next(tree, stride, previous);
    unsafe_position<u64>(cursor) = index;
    return declaration_slot(tree, stride, index - 1u64);
}

extern "C" void insert_input_declaration(address owner, u32 bytes, address row,
    cfn<i32,address,address> compare, cfn<void,address,address> store) on cpu
    requires nonzero(compare) requires nonzero(store) {
    let stride = size_of<OrderedNode>() + u64(bytes);
    let place = ordered_tree_seek(owner, stride, row, compare);
    let slot = place.entry == address() ? ordered_tree_insert_slot(owner, stride, place.parent, place.order) : address();
    store(slot, row);
}

extern "C" void merge_input_declarations(address owner, address source, u32 bytes, u32 consume,
    cfn<i32,address,address> compare, cfn<void,address,address> store) on cpu
    requires nonzero(compare) requires nonzero(store) {
    let tree = unsafe_position<OrderedTree>(source);
    if (consume != 0 && unsafe_position<OrderedTree>(owner).count == 0u64) {
        unsafe_position<OrderedTree>(owner) = tree;
        unsafe_position<OrderedTree>(source) = OrderedTree(address(), 0u64, 0u64, 0u64);
        return;
    }
    u64 offset = 0u64;
    while (offset < tree.count) {
        let row = declaration_slot(tree, size_of<OrderedNode>() + u64(bytes), offset);
        insert_input_declaration(owner, bytes, row, compare, store);
        offset += 1u64;
    }
    if (consume != 0) { fact_tree_clear(source); }
}

extern "C" address next_input_declaration(address owner, address cursor, u32 bytes) on cpu {
    return next_declaration_slot(owner, cursor, size_of<OrderedNode>() + u64(bytes));
}

extern "C" void release_input_declarations(address owner, u32 bytes, cfn<void,address> release) on cpu
    requires nonzero(release) {
    let tree = unsafe_position<OrderedTree>(owner);
    let stride = size_of<OrderedNode>() + u64(bytes);
    u64 offset = 0u64;
    while (offset < tree.count) {
        release(declaration_slot(tree, stride, offset));
        offset += 1u64;
    }
    fact_tree_clear(owner);
}

struct UsedDeclarationCell { OrderedNode node; UsedDeclaration row; };

UsedDeclaration used_declaration(OrderedTree tree, u64 offset) on cpu {
    return unsafe_position<UsedDeclarationCell>(at(tree.records, offset * size_of<UsedDeclarationCell>())).row;
}

extern "C" void insert_used_declaration(address owner, UsedDeclaration row, cfn<i32,address,address> compare) on cpu
    requires nonzero(compare) {
    let stride = size_of<UsedDeclarationCell>();
    let place = ordered_tree_seek(owner, stride, address_of(row), compare);
    if (place.entry != address()) { return; }
    let slot = ordered_tree_insert_slot(owner, stride, place.parent, place.order);
    unsafe_position<UsedDeclaration>(slot) = row;
}

extern "C" void complete_declarations(address owner, address world, cfn<void,address,address,DigestField> inputs) on cpu
    requires nonzero(inputs) {
    u64 index = 0u64;
    // Insertion appends one packed cell. The next cell is read after the callback,
    // which can grow the table while contributing the original constant inputs.
    while (index < unsafe_position<OrderedTree>(owner).count) {
        let row = used_declaration(unsafe_position<OrderedTree>(owner), index);
        if (row.constant.bytes != address()) { inputs(world, owner, row.constant); }
        index += 1u64;
    }
}

extern "C" address next_used_declaration(address owner, address cursor) on cpu {
    let slot = next_declaration_slot(owner, cursor, size_of<UsedDeclarationCell>());
    return unsafe_position<UsedDeclaration>(slot).declaration;
}
