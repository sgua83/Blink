module codec.layout;

u32 up(u32 n, u32 a) on cpu {
    return (n + a - 1) & ~(a - 1);
}

u32 words(u32 size) on cpu {
    return size / 4 + u32(size % 4 != 0);
}

u8 layout_hex_digit(u32 nibble) on cpu {
    return u8(nibble < 10 ? 48 + nibble : 87 + nibble);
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

void emit_header(LayoutOutput output, address value, LayoutSource source) on cpu
    requires nonzero(output.append)
    requires nonzero(source.node) requires nonzero(source.argument) requires nonzero(source.value)
    requires nonzero(source.component) {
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
        put_string(output, source.argument(value, i));
        i += 1u64;
    }
    put(output, "],\"const_arguments\":[");
    i = 0u64;
    while (i < node.values) {
        if (i != 0u64) { put(output, ","); }
        put_number(output, u64(source.value(value, i)));
        i += 1u64;
    }
    put(output, "],\"components\":[");
    i = 0u64;
    while (i < node.components) {
        if (i != 0u64) { put(output, ","); }
        LayoutComponent c = source.component(value, i);
        put(output, "{\"scalar\":");
        put_string(output, c.scalar);
        put(output, ",\"offset_bytes\":");
        put_number(output, u64(c.offset));
        put(output, ",\"size_bytes\":");
        put_number(output, u64(c.size));
        put(output, ",\"bit_width\":");
        put_number(output, u64(c.bit_width));
        put(output, ",\"first_resource_word\":");
        put_number(output, u64(c.offset / 4));
        put(output, ",\"byte_in_word\":");
        put_number(output, u64(c.offset % 4));
        put(output, ",\"resource_word_count\":");
        put_number(output, u64((c.offset % 4 + c.size + 3) / 4));
        put(output, "}");
        i += 1u64;
    }
    put(output, "]");
    if ((node.components == 0u64 && ((node.flags & LAYOUT_ARRAY) != 0 || (node.flags & LAYOUT_RECORD) != 0))
        || ((node.flags & LAYOUT_VARIANT) != 0 && node.components == 1u64 && node.size > node.align)) {
        put(output, ",\"component_layout\":\"structural\"");
    }
    put(output, ",\"fields\":[");
}

LayoutRequest walk(LayoutOutput output, address out, u32 expand, LayoutSink sink, LayoutSource source) on cpu
    requires nonzero(output.append)
    requires nonzero(sink.push) requires nonzero(sink.pop)
    requires nonzero(source.node) requires nonzero(source.argument) requires nonzero(source.value)
    requires nonzero(source.component) requires nonzero(source.field) requires nonzero(source.variant)
    requires nonzero(source.array) requires nonzero(source.view) requires nonzero(source.dataset_name)
    requires nonzero(source.cleanup) {
    while (true) {
        LayoutPart part = sink.pop(out);
        address value = part.value;
        usize i = part.index;
        if (part.kind == LayoutPartKind::Done) {
            return LayoutRequest(LayoutNeed::Done, value);
        }
        if (part.kind == LayoutPartKind::Value) {
            emit_header(output, value, source);
            sink.push(out, LayoutPart(LayoutPartKind::Fields, value, 0u64));
        } else if (part.kind == LayoutPartKind::Fields) {
            LayoutField f = source.field(value, i);
            if (address_bits(f.value) != 0u64) {
                if (i != 0u64) { put(output, ","); }
                put(output, "{\"name\":");
                put_string(output, f.name);
                put(output, ",\"offset_bytes\":");
                put_number(output, u64(f.offset));
                put(output, ",\"layout\":");
                sink.push(out, LayoutPart(LayoutPartKind::Fields, value, i+1u64));
                sink.push(out, LayoutPart(LayoutPartKind::Close, value, 0u64));
                sink.push(out, LayoutPart(LayoutPartKind::Value, f.value, 0u64));
            } else {
                put(output, "],\"variants\":[");
                sink.push(out, LayoutPart(LayoutPartKind::Variants, value, 0u64));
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
                sink.push(out, LayoutPart(LayoutPartKind::Variants, value, i+1u64));
                sink.push(out, LayoutPart(LayoutPartKind::Close, value, 0u64));
                sink.push(out, LayoutPart(LayoutPartKind::Value, v.value, 0u64));
            } else {
                put(output, "],\"array\":");
                sink.push(out, LayoutPart(LayoutPartKind::Array, value, 0u64));
            }
        } else if (part.kind == LayoutPartKind::Array) {
            sink.push(out, LayoutPart(LayoutPartKind::View, value, 0u64));
            address element = source.array(value);
            if (address_bits(element) != 0u64) {
                LayoutNode child = source.node(element);
                put(output, "{\"count\":");
                put_number(output, u64(source.value(value, 0u64)));
                put(output, ",\"element_stride_bytes\":");
                put_number(output, u64(up(child.size, child.align)));
                put(output, ",\"element\":");
                sink.push(out, LayoutPart(LayoutPartKind::Close, value, 0u64));
                sink.push(out, LayoutPart(LayoutPartKind::Value, element, 0u64));
            } else { put(output, "null"); }
        } else if (part.kind == LayoutPartKind::View) {
            sink.push(out, LayoutPart(LayoutPartKind::Dataset, value, 0u64));
            put(output, ",\"view\":");
            address element = source.view(value);
            if (address_bits(element) != 0u64) {
                LayoutNode child = source.node(element);
                put(output, "{\"element_stride_bytes\":");
                put_number(output, u64(up(child.size, child.align)));
                put(output, ",\"element\":");
                sink.push(out, LayoutPart(LayoutPartKind::Close, value, 0u64));
                sink.push(out, LayoutPart(LayoutPartKind::Value, element, 0u64));
            } else { put(output, "null"); }
        } else if (part.kind == LayoutPartKind::Dataset) {
            sink.push(out, LayoutPart(LayoutPartKind::End, value, 0u64));
            put(output, ",\"dataset\":");
            LayoutNode node = source.node(value);
            if ((node.flags & LAYOUT_DATASET) != 0) {
                put(output, "{\"fixed_count\":");
                if (node.values != 0u64) { put_number(output, u64(source.value(value, 0u64))); }
                else { put(output, "null"); }
                put(output, ",\"element_reference\":");
                source.dataset_name(address_of(output), value);
                sink.push(out, LayoutPart(LayoutPartKind::Close, value, 0u64));
                if (expand != 0) { return LayoutRequest(LayoutNeed::Resolve, value); }
            } else { put(output, "null"); }
        } else if (part.kind == LayoutPartKind::End) {
            put(output, ",\"cleanup\":");
            LayoutNode node = source.node(value);
            if ((node.flags & LAYOUT_CLEANUP) != 0) { put_string(output, source.cleanup(value)); }
            else { put(output, "null"); }
            put(output, "}");
        } else if (part.kind == LayoutPartKind::Close) {
            put(output, "}");
        } else {
            return LayoutRequest(LayoutNeed::Release, value);
        }
    }
}

extern "C" void write_value(LayoutOutput output, address out, address value, LayoutSink sink, LayoutSource source) on cpu
    requires nonzero(output.append)
    requires nonzero(sink.push) requires nonzero(sink.pop)
    requires nonzero(source.node) requires nonzero(source.argument) requires nonzero(source.value)
    requires nonzero(source.component) requires nonzero(source.field) requires nonzero(source.variant)
    requires nonzero(source.array) requires nonzero(source.view) requires nonzero(source.dataset_name)
    requires nonzero(source.cleanup) {
    sink.push(out, LayoutPart(LayoutPartKind::Value, value, 0u64));
    walk(output, out, 0, sink, source);
}

extern "C" LayoutRequest next_reference(LayoutOutput output, address out, LayoutSink sink, LayoutSource source) on cpu
    requires nonzero(output.append)
    requires nonzero(sink.push) requires nonzero(sink.pop)
    requires nonzero(source.node) requires nonzero(source.argument) requires nonzero(source.value)
    requires nonzero(source.component) requires nonzero(source.field) requires nonzero(source.variant)
    requires nonzero(source.array) requires nonzero(source.view) requires nonzero(source.dataset_name)
    requires nonzero(source.cleanup) {
    return walk(output, out, 1, sink, source);
}

extern "C" void resolved_element(LayoutOutput output, address out, address value, u32 repeated, LayoutSink sink, LayoutSource source) on cpu
    requires nonzero(output.append)
    requires nonzero(sink.push) requires nonzero(source.node) {
    LayoutNode node = source.node(value);
    put(output, ",\"element_stride_bytes\":");
    put_number(output, u64(up(node.size, node.align)));
    put(output, ",\"element\":");
    if (repeated != 0) {
        put(output, "{\"kind\":\"type_reference\",\"name\":");
        put_string(output, node.name);
        put(output, "}");
    } else {
        sink.push(out, LayoutPart(LayoutPartKind::Release, value, 0u64));
        sink.push(out, LayoutPart(LayoutPartKind::Value, value, 0u64));
    }
}

extern "C" void write_interface(LayoutOutput output, address out, address owner, LayoutSink sink, LayoutSource source,
    LayoutInterface declaration) on cpu
    requires nonzero(output.append)
    requires nonzero(sink.push) requires nonzero(sink.pop)
    requires nonzero(source.node) requires nonzero(source.argument) requires nonzero(source.value)
    requires nonzero(source.component) requires nonzero(source.field) requires nonzero(source.variant)
    requires nonzero(source.array) requires nonzero(source.view) requires nonzero(source.dataset_name)
    requires nonzero(source.cleanup) requires nonzero(declaration.owner)
    requires nonzero(declaration.buffer) requires nonzero(declaration.uniform) {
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
        write_value(output, out, buffer.element, sink, source);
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
        write_value(output, out, uniform.value, sink, source);
        put(output, "}");
        i += 1u64;
    }
    put(output, "]}");
}

extern "C" void fill_value_slots(address value, u32 complete, SlotHost host) on cpu
    requires nonzero(host.shape) requires nonzero(host.child) requires nonzero(host.prepare)
    requires nonzero(host.copy) requires nonzero(host.payload_word) {
    SlotType ty = host.shape(value);
    if (complete != 0) {
        usize i = 0u64;
        while (i < ty.arguments) {
            fill_value_slots(host.child(value, SlotChildKind::Argument, i).value, complete, host);
            i += 1u64;
        }
        i = 0u64;
        while (i < ty.fields) {
            fill_value_slots(host.child(value, SlotChildKind::Field, i).value, complete, host);
            i += 1u64;
        }
        i = 0u64;
        while (i < ty.variants) {
            fill_value_slots(host.child(value, SlotChildKind::Variant, i).value, complete, host);
            i += 1u64;
        }
    }

    if (ty.array != 0) {
        address item = host.child(value, SlotChildKind::Element, 0u64).value;
        if (complete != 0) { fill_value_slots(item, complete, host); }
        SlotType element = host.shape(item);
        host.prepare(value, 0u64, usize(ty.count) * element.components);
        if (element.components != 0u64) {
            u32 mask = element.alignment - 1;
            u32 stride = (element.size + mask) & ~mask;
            u32 i = 0;
            while (i < ty.count) {
                host.copy(value, item, i * stride);
                i += 1;
            }
        }
    } else if (ty.variants != 0u64) {
        host.prepare(value, 1u64, 0u64);
        usize offset = usize(ty.alignment);
        while (offset < usize(ty.size)) {
            host.payload_word(value, u32(offset));
            offset += 4u64;
        }
    } else if (ty.fields != 0u64) {
        host.prepare(value, 0u64, 0u64);
        usize i = 0u64;
        while (i < ty.fields) {
            SlotChild field = host.child(value, SlotChildKind::Field, i);
            host.copy(value, field.value, field.offset);
            i += 1u64;
        }
    }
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

extern "C" u32 same_layout(address left, address right, LayoutMatchSource source) on cpu
    requires nonzero(source.shape) requires nonzero(source.argument) requires nonzero(source.value)
    requires nonzero(source.field) requires nonzero(source.variant)
    requires nonzero(source.array_element) requires nonzero(source.view_element)
    requires nonzero(source.contracts_match) requires nonzero(source.slot) {
    LayoutMatchNode a = source.shape(left);
    LayoutMatchNode b = source.shape(right);
    if (a.layout.flags != b.layout.flags || a.layout.size != b.layout.size
        || a.layout.align != b.layout.align || a.layout.values != b.layout.values
        || a.layout.arguments != b.layout.arguments || a.fields != b.fields
        || a.variants != b.variants || !same_layout_name(a.layout.name, b.layout.name)
        || source.contracts_match(left, right) == 0) {
        return 0;
    }

    usize index = 0u64;
    while (index < a.layout.values) {
        if (source.value(left, index) != source.value(right, index)) { return 0; }
        index += 1u64;
    }
    index = 0u64;
    while (index < a.layout.arguments) {
        if (same_layout(source.argument(left, index), source.argument(right, index), source) == 0) {
            return 0;
        }
        index += 1u64;
    }
    index = 0u64;
    while (index < a.fields) {
        LayoutField x = source.field(left, index);
        LayoutField y = source.field(right, index);
        if (x.offset != y.offset || !same_layout_name(x.name, y.name)
            || same_layout(x.value, y.value, source) == 0) {
            return 0;
        }
        index += 1u64;
    }
    index = 0u64;
    while (index < a.variants) {
        LayoutVariant x = source.variant(left, index);
        LayoutVariant y = source.variant(right, index);
        if (x.discriminant != y.discriminant || !same_layout_name(x.name, y.name)
            || same_layout(x.value, y.value, source) == 0) {
            return 0;
        }
        index += 1u64;
    }
    if ((a.layout.flags & LAYOUT_ARRAY) != 0
        && same_layout(source.array_element(left), source.array_element(right), source) == 0) {
        return 0;
    }
    if ((a.layout.flags & LAYOUT_VIEW) != 0
        && same_layout(source.view_element(left), source.view_element(right), source) == 0) {
        return 0;
    }

    usize x = a.layout.components;
    usize y = b.layout.components;
    if (x == y) {
        index = 0u64;
        while (index < x) {
            LayoutSlot l = source.slot(left, index);
            LayoutSlot r = source.slot(right, index);
            if (l.scalar != r.scalar || l.offset != r.offset) { return 0; }
            index += 1u64;
        }
        return 1;
    }
    if (a.variants != 0u64) {
        if (min(x, y) != 1u64) { return 0; }
        LayoutSlot l = source.slot(left, 0u64);
        LayoutSlot r = source.slot(right, 0u64);
        return u32(l.scalar == r.scalar && l.offset == r.offset);
    }
    return u32(((a.layout.flags & LAYOUT_ARRAY) != 0 || a.fields != 0u64) && (x == 0u64 || y == 0u64));
}
