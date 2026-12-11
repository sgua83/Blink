module codec.layout;
import blink.windows.native_rows;

u32 up(u32 n, u32 a) on cpu {
    return (n + a - 1) & ~(a - 1);
}

u32 words(u32 size) on cpu {
    return size / 4 + u32(size % 4 != 0);
}

u8 layout_hex_digit(u32 nibble) on cpu {
    return u8(nibble < 10 ? 48 + nibble : 87 + nibble);
}

LayoutSlot layout_slot(LayoutComponents components, u64 index) on cpu {
    u64 base = address_bits(components.data) + index * components.stride;
    u32 scalar = u32(unsafe_position<u8>(unsafe_address(base + components.scalar_offset)));
    u32 offset = unsafe_position<u32>(unsafe_address(base + components.offset_offset));
    return LayoutSlot(scalar, offset);
}

u32 layout_value(LayoutNode node, u64 index) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(node.values_data) + index * 4u64));
}

address layout_argument(LayoutNode node, u64 index) on cpu {
    return unsafe_address(address_bits(node.arguments_data) + index * node.argument_stride);
}

u32 layout_scalar_size(u32 scalar) on cpu {
    if (scalar == 7 || scalar == 8) { return 1; }
    if (scalar == 9 || scalar == 10) { return 2; }
    if (scalar == 4 || scalar == 5 || scalar == 6) { return 8; }
    return 4;
}

void put_scalar_name(LayoutOutput output, u32 scalar) on cpu requires nonzero(output.append) {
    if (scalar == 0) { put(output, "\"f32\""); }
    else if (scalar == 1) { put(output, "\"u32\""); }
    else if (scalar == 2) { put(output, "\"i32\""); }
    else if (scalar == 3) { put(output, "\"bool\""); }
    else if (scalar == 4) { put(output, "\"u64\""); }
    else if (scalar == 5) { put(output, "\"i64\""); }
    else if (scalar == 6) { put(output, "\"f64\""); }
    else if (scalar == 7) { put(output, "\"u8\""); }
    else if (scalar == 8) { put(output, "\"i8\""); }
    else if (scalar == 9) { put(output, "\"u16\""); }
    else { put(output, "\"i16\""); }
}

void put<const N:u32>(LayoutOutput output, array<u8,N> value) on cpu
    requires nonzero(output.append) {
    output.append(output.context, address_of(value[0]), u64(N));
}

void put_number(LayoutOutput output, u64 value) on cpu requires nonzero(output.append) {
    array<u8,20> digits = array<u8,20>(u8(48));
    address data = address_of(digits[0]);
    u64 cursor = 20u64;
    u64 remaining = value;
    while (cursor > 0u64) {
        cursor -= 1u64;
        unsafe_position<u8>(unsafe_address(address_bits(data) + cursor)) = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
        if (remaining == 0u64) { break; }
    }
    output.append(output.context, unsafe_address(address_bits(data) + cursor), 20u64 - cursor);
}

void put_string(LayoutOutput output, LayoutText text) on cpu requires nonzero(output.append) {
    array<u8,6> escape = array<u8,6>(u8(34), u8(0), u8(48), u8(48), u8(0), u8(0));
    address encoded = address_of(escape[0]);
    output.append(output.context, encoded, 1u64);
    u64 start = 0u64;
    u64 index = 0u64;
    while (index < text.length) {
        u8 byte = unsafe_position<u8>(unsafe_address(address_bits(text.bytes) + index));
        if (byte < u8(32) || byte == u8(34) || byte == u8(92)) {
            if (start < index) {
                output.append(output.context, unsafe_address(address_bits(text.bytes) + start), index - start);
            }
            escape[0] = u8(92);
            u64 length = 2u64;
            if (byte == u8(34) || byte == u8(92)) { escape[1] = byte; }
            else if (byte == u8(10)) { escape[1] = u8(110); }
            else if (byte == u8(13)) { escape[1] = u8(114); }
            else if (byte == u8(9)) { escape[1] = u8(116); }
            else {
                escape[1] = u8(117);
                escape[4] = layout_hex_digit(u32(byte) >> 4);
                escape[5] = layout_hex_digit(u32(byte) & 15);
                length = 6u64;
            }
            output.append(output.context, encoded, length);
            start = index + 1u64;
        }
        index += 1u64;
    }
    if (start < text.length) {
        output.append(output.context, unsafe_address(address_bits(text.bytes) + start), text.length - start);
    }
    escape[0] = u8(34);
    output.append(output.context, encoded, 1u64);
}

enum LayoutPartKind : u32 {
    Done=0; Value=1; Fields=2; Variants=3; Array=4; View=5; Dataset=6; End=7; Close=8; Release=9;
};
struct LayoutPart { LayoutPartKind kind; address value; usize index; };

void push_part(inout LayoutStack stack, LayoutPart part) on cpu {
    Rows rows = Rows(stack.parts_data, stack.parts_count, stack.parts_capacity);
    if (!reserve_one(rows, size_of<LayoutPart>())) { abort_memory(); }
    address slot = unsafe_address(address_bits(rows.data) + rows.count * size_of<LayoutPart>());
    unsafe_position<LayoutPart>(slot) = part;
    rows.count += 1u64;
    stack.parts_data = rows.data;
    stack.parts_count = rows.count;
    stack.parts_capacity = rows.capacity;
}

LayoutPart pop_part(inout LayoutStack stack) on cpu {
    if (stack.parts_count == 0u64) { return LayoutPart(LayoutPartKind::Done, address(), 0u64); }
    stack.parts_count -= 1u64;
    address slot = unsafe_address(address_bits(stack.parts_data) + stack.parts_count * size_of<LayoutPart>());
    return unsafe_position<LayoutPart>(slot);
}

bool layout_text_equal(LayoutText left, LayoutText right) on cpu {
    if (left.length != right.length) { return false; }
    u64 index = 0u64;
    while (index < left.length) {
        u8 a = unsafe_position<u8>(unsafe_address(address_bits(left.bytes) + index));
        u8 b = unsafe_position<u8>(unsafe_address(address_bits(right.bytes) + index));
        if (a != b) { return false; }
        index += 1u64;
    }
    return true;
}

bool layout_name_active(read LayoutStack stack, LayoutText name) on cpu {
    u64 index = 0u64;
    while (index < stack.active_count) {
        address slot = unsafe_address(address_bits(stack.active_data) + index * size_of<LayoutText>());
        if (layout_text_equal(unsafe_position<LayoutText>(slot), name)) { return true; }
        index += 1u64;
    }
    return false;
}

void push_active_name(inout LayoutStack stack, LayoutText name) on cpu {
    Rows rows = Rows(stack.active_data, stack.active_count, stack.active_capacity);
    if (!reserve_one(rows, size_of<LayoutText>())) { abort_memory(); }
    address slot = unsafe_address(address_bits(rows.data) + rows.count * size_of<LayoutText>());
    unsafe_position<LayoutText>(slot) = name;
    rows.count += 1u64;
    stack.active_data = rows.data;
    stack.active_count = rows.count;
    stack.active_capacity = rows.capacity;
}

extern "C" LayoutStack start_expanded_layout(address root, LayoutText root_name) on cpu {
    LayoutStack stack = LayoutStack(address(), 0u64, 0u64, address(), 0u64, 0u64);
    push_active_name(stack, root_name);
    push_part(stack, LayoutPart(LayoutPartKind::Value, root, 0u64));
    return stack;
}

extern "C" void release_layout_stack(inout LayoutStack stack) on cpu {
    free_bytes(stack.parts_data);
    free_bytes(stack.active_data);
    stack = LayoutStack(address(), 0u64, 0u64, address(), 0u64, 0u64);
}

struct LayoutSource {
    cfn<LayoutNode,address> node;
    cfn<LayoutField,address,u64> field;
    cfn<LayoutVariant,address,u64> variant;
    cfn<void,address,address> dataset_name;
};

void emit_header(LayoutOutput output, address value, LayoutSource source) on cpu
    requires nonzero(output.append)
    requires nonzero(source.node) {
    LayoutNode node = source.node(value);
    put(output, "{\"name\":");
    put_string(output, node.name);
    put(output, ",\"kind\":");
    if ((node.flags & LAYOUT_DATASET) != 0) { put(output, "\"dataset_reference\""); }
    else if ((node.flags & LAYOUT_VIEW) != 0) { put(output, "\"view_reference\""); }
    else if ((node.flags & LAYOUT_ARRAY) != 0) { put(output, "\"array\""); }
    else if ((node.flags & LAYOUT_RESULT) != 0) { put(output, "\"result\""); }
    else if ((node.flags & LAYOUT_VARIANT) != 0) { put(output, "\"variant\""); }
    else if ((node.flags & LAYOUT_ENUMERATION) != 0) { put(output, "\"enumeration\""); }
    else if ((node.flags & LAYOUT_CLEANUP) != 0) { put(output, "\"owned\""); }
    else if ((node.flags & LAYOUT_FUNCTION) != 0) { put(output, "\"c_function\""); }
    else if ((node.flags & LAYOUT_VOID) != 0) { put(output, "\"unit\""); }
    else if ((node.flags & LAYOUT_RECORD) != 0) { put(output, "\"record\""); }
    else { put(output, "\"value\""); }

    put(output, ",\"size_bytes\":");
    put_number(output, u64(node.size));
    put(output, ",\"align_bytes\":");
    put_number(output, u64(node.align));
    put(output, ",\"stride_bytes\":");
    put_number(output, u64(up(node.size, node.align)));
    put(output, ",\"resource_word_bytes\":4,\"resource_word_count\":");
    put_number(output, u64(words(node.size)));
    put(output, ",\"type_arguments\":[");
    u64 i = 0u64;
    while (i < node.arguments) {
        if (i != 0u64) { put(output, ","); }
        put_string(output, source.node(layout_argument(node, i)).name);
        i += 1u64;
    }
    put(output, "],\"const_arguments\":[");
    i = 0u64;
    while (i < node.values) {
        if (i != 0u64) { put(output, ","); }
        put_number(output, u64(layout_value(node, i)));
        i += 1u64;
    }
    put(output, "],\"components\":[");
    i = 0u64;
    while (i < node.components.count) {
        if (i != 0u64) { put(output, ","); }
        LayoutSlot c = layout_slot(node.components, i);
        u32 bytes = layout_scalar_size(c.scalar);
        put(output, "{\"scalar\":");
        put_scalar_name(output, c.scalar);
        put(output, ",\"offset_bytes\":");
        put_number(output, u64(c.offset));
        put(output, ",\"size_bytes\":");
        put_number(output, u64(bytes));
        put(output, ",\"bit_width\":");
        put_number(output, u64(bytes * 8));
        put(output, ",\"first_resource_word\":");
        put_number(output, u64(c.offset / 4));
        put(output, ",\"byte_in_word\":");
        put_number(output, u64(c.offset % 4));
        put(output, ",\"resource_word_count\":");
        put_number(output, u64((c.offset % 4 + bytes + 3) / 4));
        put(output, "}");
        i += 1u64;
    }
    put(output, "]");
    if ((node.components.count == 0u64 && ((node.flags & LAYOUT_ARRAY) != 0 || (node.flags & LAYOUT_RECORD) != 0))
        || ((node.flags & LAYOUT_VARIANT) != 0 && node.components.count == 1u64 && node.size > node.align)) {
        put(output, ",\"component_layout\":\"structural\"");
    }
    put(output, ",\"fields\":[");
}

LayoutRequest walk(LayoutOutput output, inout LayoutStack stack, u32 expand, LayoutSource source) on cpu
    requires nonzero(output.append)
    requires nonzero(source.node)
    requires nonzero(source.field) requires nonzero(source.variant)
    requires nonzero(source.dataset_name) {
    while (true) {
        LayoutPart part = pop_part(stack);
        address value = part.value;
        usize i = part.index;
        if (part.kind == LayoutPartKind::Done) {
            return LayoutRequest(LayoutNeed::Done, value);
        }
        if (part.kind == LayoutPartKind::Value) {
            emit_header(output, value, source);
            push_part(stack, LayoutPart(LayoutPartKind::Fields, value, 0u64));
        } else if (part.kind == LayoutPartKind::Fields) {
            LayoutField f = source.field(value, i);
            if (address_bits(f.value) != 0u64) {
                if (i != 0u64) { put(output, ","); }
                put(output, "{\"name\":");
                put_string(output, f.name);
                put(output, ",\"offset_bytes\":");
                put_number(output, u64(f.offset));
                put(output, ",\"layout\":");
                push_part(stack, LayoutPart(LayoutPartKind::Fields, value, i+1u64));
                push_part(stack, LayoutPart(LayoutPartKind::Close, value, 0u64));
                push_part(stack, LayoutPart(LayoutPartKind::Value, f.value, 0u64));
            } else {
                put(output, "],\"variants\":[");
                push_part(stack, LayoutPart(LayoutPartKind::Variants, value, 0u64));
            }
        } else if (part.kind == LayoutPartKind::Variants) {
            LayoutVariant v = source.variant(value, i);
            if (address_bits(v.value) != 0u64) {
                if (i != 0u64) { put(output, ","); }
                put(output, "{\"name\":");
                put_string(output, v.name);
                put(output, ",\"discriminant\":");
                put_number(output, u64(v.discriminant));
                put(output, ",\"payload_offset_bytes\":");
                put_number(output, u64(v.offset));
                put(output, ",\"layout\":");
                push_part(stack, LayoutPart(LayoutPartKind::Variants, value, i+1u64));
                push_part(stack, LayoutPart(LayoutPartKind::Close, value, 0u64));
                push_part(stack, LayoutPart(LayoutPartKind::Value, v.value, 0u64));
            } else {
                put(output, "],\"array\":");
                push_part(stack, LayoutPart(LayoutPartKind::Array, value, 0u64));
            }
        } else if (part.kind == LayoutPartKind::Array) {
            push_part(stack, LayoutPart(LayoutPartKind::View, value, 0u64));
            LayoutNode node = source.node(value);
            address element = node.array;
            if (address_bits(element) != 0u64) {
                LayoutNode child = source.node(element);
                put(output, "{\"count\":");
                put_number(output, u64(layout_value(node, 0u64)));
                put(output, ",\"element_stride_bytes\":");
                put_number(output, u64(up(child.size, child.align)));
                put(output, ",\"element\":");
                push_part(stack, LayoutPart(LayoutPartKind::Close, value, 0u64));
                push_part(stack, LayoutPart(LayoutPartKind::Value, element, 0u64));
            } else { put(output, "null"); }
        } else if (part.kind == LayoutPartKind::View) {
            push_part(stack, LayoutPart(LayoutPartKind::Dataset, value, 0u64));
            put(output, ",\"view\":");
            address element = source.node(value).view;
            if (address_bits(element) != 0u64) {
                LayoutNode child = source.node(element);
                put(output, "{\"element_stride_bytes\":");
                put_number(output, u64(up(child.size, child.align)));
                put(output, ",\"element\":");
                push_part(stack, LayoutPart(LayoutPartKind::Close, value, 0u64));
                push_part(stack, LayoutPart(LayoutPartKind::Value, element, 0u64));
            } else { put(output, "null"); }
        } else if (part.kind == LayoutPartKind::Dataset) {
            push_part(stack, LayoutPart(LayoutPartKind::End, value, 0u64));
            put(output, ",\"dataset\":");
            LayoutNode node = source.node(value);
            if ((node.flags & LAYOUT_DATASET) != 0) {
                put(output, "{\"fixed_count\":");
                if (node.values != 0u64) { put_number(output, u64(layout_value(node, 0u64))); }
                else { put(output, "null"); }
                put(output, ",\"element_reference\":");
                source.dataset_name(address_of(output), value);
                push_part(stack, LayoutPart(LayoutPartKind::Close, value, 0u64));
                if (expand != 0) { return LayoutRequest(LayoutNeed::Resolve, value); }
            } else { put(output, "null"); }
        } else if (part.kind == LayoutPartKind::End) {
            put(output, ",\"cleanup\":");
            LayoutNode node = source.node(value);
            if ((node.flags & LAYOUT_CLEANUP) != 0) { put_string(output, node.cleanup); }
            else { put(output, "null"); }
            put(output, "}");
        } else if (part.kind == LayoutPartKind::Close) {
            put(output, "}");
        } else {
            if (stack.active_count != 0u64) { stack.active_count -= 1u64; }
            return LayoutRequest(LayoutNeed::Release, value);
        }
    }
}

void write_node(LayoutOutput output, address value, LayoutSource source) on cpu
    requires nonzero(output.append)
    requires nonzero(source.node) requires nonzero(source.field)
    requires nonzero(source.variant) requires nonzero(source.dataset_name) {
    emit_header(output, value, source);
    u64 i = 0u64;
    while (true) {
        LayoutField f = source.field(value, i);
        if (address_bits(f.value) == 0u64) { break; }
        if (i != 0u64) { put(output, ","); }
        put(output, "{\"name\":");
        put_string(output, f.name);
        put(output, ",\"offset_bytes\":");
        put_number(output, u64(f.offset));
        put(output, ",\"layout\":");
        write_node(output, f.value, source);
        put(output, "}");
        i += 1u64;
    }
    put(output, "],\"variants\":[");
    i = 0u64;
    while (true) {
        LayoutVariant v = source.variant(value, i);
        if (address_bits(v.value) == 0u64) { break; }
        if (i != 0u64) { put(output, ","); }
        put(output, "{\"name\":");
        put_string(output, v.name);
        put(output, ",\"discriminant\":");
        put_number(output, u64(v.discriminant));
        put(output, ",\"payload_offset_bytes\":");
        put_number(output, u64(v.offset));
        put(output, ",\"layout\":");
        write_node(output, v.value, source);
        put(output, "}");
        i += 1u64;
    }
    put(output, "],\"array\":");
    LayoutNode node = source.node(value);
    if (address_bits(node.array) != 0u64) {
        LayoutNode child = source.node(node.array);
        put(output, "{\"count\":");
        put_number(output, u64(layout_value(node, 0u64)));
        put(output, ",\"element_stride_bytes\":");
        put_number(output, u64(up(child.size, child.align)));
        put(output, ",\"element\":");
        write_node(output, node.array, source);
        put(output, "}");
    } else { put(output, "null"); }
    put(output, ",\"view\":");
    if (address_bits(node.view) != 0u64) {
        LayoutNode child = source.node(node.view);
        put(output, "{\"element_stride_bytes\":");
        put_number(output, u64(up(child.size, child.align)));
        put(output, ",\"element\":");
        write_node(output, node.view, source);
        put(output, "}");
    } else { put(output, "null"); }
    put(output, ",\"dataset\":");
    if ((node.flags & LAYOUT_DATASET) != 0) {
        put(output, "{\"fixed_count\":");
        if (node.values != 0u64) { put_number(output, u64(layout_value(node, 0u64))); }
        else { put(output, "null"); }
        put(output, ",\"element_reference\":");
        source.dataset_name(address_of(output), value);
        put(output, "}");
    } else { put(output, "null"); }
    put(output, ",\"cleanup\":");
    if ((node.flags & LAYOUT_CLEANUP) != 0) { put_string(output, node.cleanup); }
    else { put(output, "null"); }
    put(output, "}");
}

extern "C" void write_value(LayoutOutput output, address value,
    cfn<LayoutNode,address> node, cfn<LayoutField,address,u64> field,
    cfn<LayoutVariant,address,u64> variant, cfn<void,address,address> dataset_name) on cpu
    requires nonzero(output.append)
    requires nonzero(node) requires nonzero(field) requires nonzero(variant) requires nonzero(dataset_name) {
    write_node(output, value, LayoutSource(node, field, variant, dataset_name));
}

extern "C" LayoutRequest next_reference(LayoutOutput output, inout LayoutStack stack,
    cfn<LayoutNode,address> node, cfn<LayoutField,address,u64> field,
    cfn<LayoutVariant,address,u64> variant, cfn<void,address,address> dataset_name) on cpu
    requires nonzero(output.append)
    requires nonzero(node) requires nonzero(field) requires nonzero(variant) requires nonzero(dataset_name) {
    return walk(output, stack, 1, LayoutSource(node, field, variant, dataset_name));
}

extern "C" u32 resolved_element(LayoutOutput output, inout LayoutStack stack, address value,
    cfn<LayoutNode,address> node_fn) on cpu
    requires nonzero(output.append) requires nonzero(node_fn) {
    LayoutNode node = node_fn(value);
    put(output, ",\"element_stride_bytes\":");
    put_number(output, u64(up(node.size, node.align)));
    put(output, ",\"element\":");
    if (layout_name_active(stack, node.name)) {
        put(output, "{\"kind\":\"type_reference\",\"name\":");
        put_string(output, node.name);
        put(output, "}");
        return 0;
    }
    push_active_name(stack, node.name);
    push_part(stack, LayoutPart(LayoutPartKind::Release, value, 0u64));
    push_part(stack, LayoutPart(LayoutPartKind::Value, value, 0u64));
    return 1;
}

extern "C" void write_interface(LayoutOutput output, address owner,
    cfn<LayoutNode,address> node, cfn<LayoutField,address,u64> field,
    cfn<LayoutVariant,address,u64> variant, cfn<void,address,address> dataset_name,
    LayoutInterface declaration) on cpu
    requires nonzero(output.append)
    requires nonzero(node) requires nonzero(field) requires nonzero(variant) requires nonzero(dataset_name)
    requires nonzero(declaration.owner) requires nonzero(declaration.buffer) requires nonzero(declaration.uniform) {
    LayoutSource source = LayoutSource(node, field, variant, dataset_name);
    LayoutProgram header = declaration.owner(owner);
    put(output, "{\"kind\":\"interface_layout\",\"program\":");
    put_string(output, header.name);
    put(output, ",\"target\":");
    if (header.target == 1) { put(output, "\"cpu\""); }
    else if (header.target == 2) { put(output, "\"gpu\""); }
    else { put(output, "\"compute\""); }
    put(output, ",\"uniform_bytes\":");
    put_number(output, u64(header.uniform_bytes));
    put(output, ",\"buffers\":[");
    u64 i = 0u64;
    while (i < header.buffers) {
        if (i != 0u64) { put(output, ","); }
        LayoutBuffer buffer = declaration.buffer(owner, i);
        put(output, "{\"binding\":");
        put_number(output, i);
        put(output, ",\"name\":");
        put_string(output, buffer.name);
        put(output, ",\"access\":");
        if (buffer.access == 1) { put(output, "\"read\""); }
        else if (buffer.access == 2) { put(output, "\"write\""); }
        else if (buffer.access == 3) { put(output, "\"inout\""); }
        else if (buffer.access == 4) { put(output, "\"atomic\""); }
        else { put(output, "\"value\""); }
        put(output, ",\"stride_bytes\":");
        put_number(output, u64(buffer.stride));
        put(output, ",\"fixed_count\":");
        if (buffer.count_present != 0) { put_number(output, u64(buffer.count)); }
        else { put(output, "null"); }
        put(output, ",\"element\":");
        write_node(output, buffer.element, source);
        put(output, "}");
        i += 1u64;
    }
    put(output, "],\"uniforms\":[");
    i = 0u64;
    while (i < header.uniforms) {
        if (i != 0u64) { put(output, ","); }
        LayoutUniform uniform = declaration.uniform(owner, i);
        put(output, "{\"name\":");
        put_string(output, uniform.name);
        put(output, ",\"offset_bytes\":");
        put_number(output, u64(uniform.offset));
        put(output, ",\"layout\":");
        write_node(output, uniform.value, source);
        put(output, "}");
        i += 1u64;
    }
    put(output, "]}");
}

struct SlotHost {
    cfn<LayoutNode,address> shape;
    cfn<LayoutField,address,u64> field;
    cfn<LayoutVariant,address,u64> variant;
    SlotLayout layout;
};

void push_component_slot(address ty_addr, SlotLayout layout, u8 scalar, u32 offset) on cpu
    requires nonzero(layout.slot_stride) {
    address rows_addr = unsafe_address(address_bits(ty_addr) + layout.components_offset);
    Rows rows = unsafe_position<Rows>(rows_addr);
    if (!reserve_one(rows, layout.slot_stride)) { abort_memory(); }
    address slot = unsafe_address(address_bits(rows.data) + rows.count * layout.slot_stride);
    zero_bytes(slot, layout.slot_stride);
    unsafe_position<u8>(unsafe_address(address_bits(slot) + layout.scalar_offset)) = scalar;
    unsafe_position<u32>(unsafe_address(address_bits(slot) + layout.offset_offset)) = offset;
    rows.count += 1u64;
    unsafe_position<Rows>(rows_addr) = rows;
}

void truncate_component_slots(address ty_addr, SlotLayout layout, usize keep) on cpu {
    address rows_addr = unsafe_address(address_bits(ty_addr) + layout.components_offset);
    Rows rows = unsafe_position<Rows>(rows_addr);
    if (keep < rows.count) {
        rows.count = keep;
        unsafe_position<Rows>(rows_addr) = rows;
    }
}

void copy_component_slots(address dst_ty, address src_ty, u32 base, SlotLayout layout) on cpu
    requires nonzero(layout.slot_stride) {
    Rows src = unsafe_position<Rows>(unsafe_address(address_bits(src_ty) + layout.components_offset));
    usize i = 0u64;
    while (i < src.count) {
        u64 sbase = address_bits(src.data) + i * layout.slot_stride;
        u8 scalar = unsafe_position<u8>(unsafe_address(sbase + layout.scalar_offset));
        u32 off = unsafe_position<u32>(unsafe_address(sbase + layout.offset_offset));
        push_component_slot(dst_ty, layout, scalar, base + off);
        i += 1u64;
    }
}

void fill_value_slots_inner(address value, u32 complete, SlotHost host) on cpu
    requires nonzero(host.shape) requires nonzero(host.field) requires nonzero(host.variant)
    requires nonzero(host.layout.slot_stride) {
    LayoutNode ty = host.shape(value);
    if (complete != 0) {
        usize i = 0u64;
        while (i < ty.arguments) {
            fill_value_slots_inner(layout_argument(ty, i), complete, host);
            i += 1u64;
        }
        i = 0u64;
        while (i < ty.fields) {
            fill_value_slots_inner(host.field(value, i).value, complete, host);
            i += 1u64;
        }
        i = 0u64;
        while (i < ty.variants) {
            fill_value_slots_inner(host.variant(value, i).value, complete, host);
            i += 1u64;
        }
    }

    if ((ty.flags & LAYOUT_ARRAY) != 0) {
        u32 count = layout_value(ty, 0u64);
        address item = ty.array;
        if (complete != 0) { fill_value_slots_inner(item, complete, host); }
        LayoutNode element = host.shape(item);
        truncate_component_slots(value, host.layout, 0u64);
        if (element.components.count != 0u64) {
            u32 mask = element.align - 1;
            u32 stride = (element.size + mask) & ~mask;
            u32 i = 0;
            while (i < count) {
                copy_component_slots(value, item, i * stride, host.layout);
                i += 1;
            }
        }
    } else if (ty.variants != 0u64) {
        truncate_component_slots(value, host.layout, 1u64);
        usize offset = usize(ty.align);
        while (offset < usize(ty.size)) {
            push_component_slot(value, host.layout, u8(1), u32(offset));
            offset += 4u64;
        }
    } else if (ty.fields != 0u64) {
        truncate_component_slots(value, host.layout, 0u64);
        usize i = 0u64;
        while (i < ty.fields) {
            LayoutField field = host.field(value, i);
            copy_component_slots(value, field.value, field.offset, host.layout);
            i += 1u64;
        }
    }
}

extern "C" void fill_value_slots(address value, u32 complete,
    cfn<LayoutNode,address> shape, cfn<LayoutField,address,u64> field,
    cfn<LayoutVariant,address,u64> variant, SlotLayout layout) on cpu
    requires nonzero(shape) requires nonzero(field) requires nonzero(variant)
    requires nonzero(layout.slot_stride) {
    fill_value_slots_inner(value, complete, SlotHost(shape, field, variant, layout));
}

bool same_layout_name(LayoutText left, LayoutText right) on cpu {
    if (left.length != right.length) { return false; }
    u64 index = 0u64;
    while (index < left.length) {
        u8 a = unsafe_position<u8>(unsafe_address(address_bits(left.bytes) + index));
        u8 b = unsafe_position<u8>(unsafe_address(address_bits(right.bytes) + index));
        if (a != b) { return false; }
        index += 1u64;
    }
    return true;
}

struct LayoutMatchSource {
    cfn<LayoutNode,address> shape;
    cfn<LayoutField,address,usize> field;
    cfn<LayoutVariant,address,usize> variant;
    cfn<u32,address,address> contracts_match;
};

u32 same_layout_inner(address left, address right, LayoutMatchSource source) on cpu
    requires nonzero(source.shape)
    requires nonzero(source.field) requires nonzero(source.variant)
    requires nonzero(source.contracts_match) {
    LayoutNode a = source.shape(left);
    LayoutNode b = source.shape(right);
    if (a.flags != b.flags || a.size != b.size
        || a.align != b.align || a.values != b.values
        || a.arguments != b.arguments || a.fields != b.fields
        || a.variants != b.variants || !same_layout_name(a.name, b.name)
        || source.contracts_match(left, right) == 0) {
        return 0;
    }

    usize index = 0u64;
    while (index < a.values) {
        if (layout_value(a, index) != layout_value(b, index)) { return 0; }
        index += 1u64;
    }
    index = 0u64;
    while (index < a.arguments) {
        if (same_layout_inner(layout_argument(a, index), layout_argument(b, index), source) == 0) {
            return 0;
        }
        index += 1u64;
    }
    index = 0u64;
    while (index < a.fields) {
        LayoutField x = source.field(left, index);
        LayoutField y = source.field(right, index);
        if (x.offset != y.offset || !same_layout_name(x.name, y.name)
            || same_layout_inner(x.value, y.value, source) == 0) {
            return 0;
        }
        index += 1u64;
    }
    index = 0u64;
    while (index < a.variants) {
        LayoutVariant x = source.variant(left, index);
        LayoutVariant y = source.variant(right, index);
        if (x.discriminant != y.discriminant || !same_layout_name(x.name, y.name)
            || same_layout_inner(x.value, y.value, source) == 0) {
            return 0;
        }
        index += 1u64;
    }
    if ((a.flags & LAYOUT_ARRAY) != 0
        && same_layout_inner(a.array, b.array, source) == 0) {
        return 0;
    }
    if ((a.flags & LAYOUT_VIEW) != 0
        && same_layout_inner(a.view, b.view, source) == 0) {
        return 0;
    }

    usize x = a.components.count;
    usize y = b.components.count;
    if (x == y) {
        index = 0u64;
        while (index < x) {
            LayoutSlot l = layout_slot(a.components, index);
            LayoutSlot r = layout_slot(b.components, index);
            if (l.scalar != r.scalar || l.offset != r.offset) { return 0; }
            index += 1u64;
        }
        return 1;
    }
    if (a.variants != 0u64) {
        if (min(x, y) != 1u64) { return 0; }
        LayoutSlot l = layout_slot(a.components, 0u64);
        LayoutSlot r = layout_slot(b.components, 0u64);
        return u32(l.scalar == r.scalar && l.offset == r.offset);
    }
    return u32(((a.flags & LAYOUT_ARRAY) != 0 || a.fields != 0u64) && (x == 0u64 || y == 0u64));
}

extern "C" u32 same_layout(address left, address right,
    cfn<LayoutNode,address> shape, cfn<LayoutField,address,usize> field,
    cfn<LayoutVariant,address,usize> variant, cfn<u32,address,address> contracts_match) on cpu
    requires nonzero(shape) requires nonzero(field) requires nonzero(variant) requires nonzero(contracts_match) {
    return same_layout_inner(left, right, LayoutMatchSource(shape, field, variant, contracts_match));
}

void put_raw(LayoutOutput output, LayoutText text) on cpu requires nonzero(output.append) {
    if (text.length != 0u64) { output.append(output.context, text.bytes, text.length); }
}

extern "C" void format_execution_argument_error(LayoutOutput output, u32 status,
    LayoutText program_name, LayoutText left_name, LayoutText right_name,
    u64 actual_a, u64 actual_b, u32 has_fixed, u32 fixed_count) on cpu
    requires nonzero(output.append) {
    if (status == 1) { put(output, "设备调用的数据集数量不匹配"); }
    else if (status == 2) {
        put(output, "绑定 ");
        put_raw(output, left_name);
        put(output, " 的数据布局与程序不一致");
    } else if (status == 3) {
        put(output, "绑定 ");
        put_raw(output, left_name);
        put(output, " 的元素数不满足程序形状 ");
        if (has_fixed != 0) {
            put(output, "Some(");
            put_number(output, u64(fixed_count));
            put(output, ")");
        } else { put(output, "None"); }
    } else if (status == 4) {
        put(output, "程序 ");
        put_raw(output, program_name);
        put(output, " 的 same_length(");
        put_raw(output, left_name);
        put(output, ", ");
        put_raw(output, right_name);
        put(output, ") 不满足：实际元素数 ");
        put_number(output, actual_a);
        put(output, " 与 ");
        put_number(output, actual_b);
    } else if (status == 5) { put(output, "where 实际谓词容量不能小于原始域容量"); }
    else if (status == 6) { put(output, "tile 实际源容量不能小于阶段域容量"); }
    else if (status == 7) { put(output, "compact 实际输入／谓词长度或输出容量不满足并行写入要求"); }
    else if (status == 8) { put(output, "排序的实际输出容量不足以容纳输入域"); }
    else if (status == 9) { put(output, "扫描的实际输出容量不满足输入域"); }
    else if (status == 10) { put(output, "自定义扫描的实际输出容量不足以容纳输入域"); }
    else if (status == 11) { put(output, "自定义分段归约的实际输出容量不足以容纳输入段"); }
    else if (status == 12) { put(output, "分段归约的实际输出容量不足以容纳输入段"); }
    else if (status == 13) {
        put(output, "需要 ");
        put_number(output, actual_a);
        put(output, " 个标量参数，实际 ");
        put_number(output, actual_b);
    } else if (status == 14) {
        put(output, "参数 ");
        put_raw(output, left_name);
        put(output, " 的分量类型不匹配");
    } else if (status == 15) {
        put(output, "参数 ");
        put_raw(output, left_name);
        put(output, " 的数值不满足统一值入口条件");
    }
}
