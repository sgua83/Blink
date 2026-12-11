module bootstrap.operator_types_dataset;
import codec.builtin_type;
import codec.type_layout;

extern "C" u32 fixed_index_holds_base(u32 value_borrows,u32 application_element) on cpu {
    return u32(value_borrows != 0 || application_element != 0);
}
u32 span_u32(Span values, usize index) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(values.data) + index * values.stride));
}
usize emit_add_u32(NativeEmitter code, usize left, usize right) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    usize dst = code.reg(code.context, NATIVE_U32);
    write_binary(code.output, dst, NATIVE_ADD, u8(0), left, right);
    code.emit(code.context, code.output);
    return dst;
}
usize emit_select_scalar(NativeEmitter code, u8 scalar, usize condition, usize yes, usize no) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    usize dst = code.reg(code.context, scalar);
    write_select(code.output, dst, condition, yes, no);
    code.emit(code.context, code.output);
    return dst;
}
extern "C" FixedProjection plan_fixed_index(FixedIndexShape shape, address context,
    cfn<u32,address> ensures memory(read) in_bounds, cfn<void,address> observe) on cpu
    requires nonzero(in_bounds) requires nonzero(observe) {
    if (in_bounds(context) == 0) {
        return FixedProjection(0u64, 0u64, FixedProjectionKind::Components, 0, 0);
    }
    if (shape.place != 0) { observe(context); }
    if (shape.constant_present != 0) {
        usize first = u64(shape.constant_value) * shape.width;
        return FixedProjection(first, first + shape.width, FixedProjectionKind::Components, 1, shape.value_uniform);
    }
    FixedProjectionKind kind = shape.array != 0 ? FixedProjectionKind::Array : FixedProjectionKind::Vector;
    return FixedProjection(0u64, 0u64, kind, 1, shape.value_uniform & shape.index_uniform);
}
extern "C" usize fixed_array_address(FixedArrayAddress layout, NativeEmitter code, Span components, address words,
    address index, cfn<usize,address,address,u32> scale_index) on cpu
    requires nonzero(layout.alignment) requires nonzero(code.reg) requires nonzero(code.emit)
    requires nonzero(scale_index) {
    let stride = fixed_array(layout.element_size, layout.alignment, 1).stride;
    usize offset = scale_index(code.context, index, u32(stride));
    if (layout.nested != 0) {
        offset = emit_add_u32(code, layout.parent_offset, offset);
    }
    usize component = 0u64;
    while (component < components.count) {
        unsafe_position<u32>(unsafe_address(address_bits(words) + component * size_of<u32>())) =
            layout.first_word + span_u32(components, component);
        component += 1u64;
    }
    return offset;
}
address local_vector_slot(address base, usize index) on cpu {
    return unsafe_address(address_bits(base) + index * size_of<usize>());
}
address local_vector_word(address base, usize index) on cpu {
    return unsafe_address(address_bits(base) + index * size_of<u32>());
}
extern "C" void local_vector_words(address slots, usize count, usize start, address words, Span component_words) on cpu {
    u32 first = 0xffffffff;
    usize i = 0u64;
    while (i < count) {
        usize slot = unsafe_position<usize>(local_vector_slot(slots, i));
        u32 word = span_u32(component_words, slot - start);
        unsafe_position<u32>(local_vector_word(words, i)) = word;
        first = min(first, word);
        i += 1u64;
    }

    // Keep word choices in original lane order while canonicalizing physical slots.
    i = 0u64;
    while (i < count) {
        address word = local_vector_word(words, i);
        unsafe_position<u32>(word) = unsafe_position<u32>(word) - first;
        usize slot = unsafe_position<usize>(local_vector_slot(slots, i));
        usize position = i;
        while (position != 0u64) {
            usize previous = unsafe_position<usize>(local_vector_slot(slots, position - 1u64));
            if (previous <= slot) { break; }
            unsafe_position<usize>(local_vector_slot(slots, position)) = previous;
            position -= 1u64;
        }
        unsafe_position<usize>(local_vector_slot(slots, position)) = slot;
        i += 1u64;
    }
}
extern "C" usize join_vector_offset(u32 nested, usize parent, usize relative, NativeEmitter code) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    return nested == 0 ? relative : emit_add_u32(code, parent, relative);
}
ComponentChoice read_component_choice(NativeEmitter code, ComponentChoiceKind kind, address data, usize ordinal) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    if (kind == ComponentChoiceKind::Values) {
        usize reg = unsafe_position<usize>(unsafe_address(address_bits(data) + ordinal * size_of<usize>()));
        return ComponentChoice(u32(ordinal), array<usize,2>(reg, 0u64));
    }
    if (kind == ComponentChoiceKind::Offsets) {
        u32 word = unsafe_position<u32>(unsafe_address(address_bits(data) + ordinal * size_of<u32>()));
        return ComponentChoice(u32(ordinal), array<usize,2>(emit_constant(code, NATIVE_U32, u64(word)), 0u64));
    }
    return unsafe_position<ComponentChoice>(unsafe_address(address_bits(data) + ordinal * size_of<ComponentChoice>()));
}
extern "C" SelectedComponents select_indexed_components(NativeEmitter code, u8 scalar, usize index,
    ComponentChoiceKind kind, address data, usize count) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    ComponentChoice first = read_component_choice(code, kind, data, 0u64);
    SelectedComponents selected = SelectedComponents(first.registers);
    bool paired = kind == ComponentChoiceKind::Addresses;
    usize ordinal = 1u64;
    while (ordinal < count) {
        ComponentChoice item = read_component_choice(code, kind, data, ordinal);
        usize number = emit_constant(code, NATIVE_U32, u64(item.key));
        usize test = emit_comparison(code, u8(0), index, number);
        selected.registers[0] = emit_select_scalar(code, scalar, test, item.registers[0], selected.registers[0]);
        if (paired) {
            selected.registers[1] = emit_select_scalar(code, scalar, test, item.registers[1], selected.registers[1]);
        }
        ordinal += 1u64;
    }
    return selected;
}
extern "C" IndexedReference select_indexed_reference(NativeEmitter code, usize index, u32 byte,
    address choices, usize count) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    usize key = index;
    if (byte != 0) {
        usize offset = emit_constant(code, NATIVE_U32, u64(byte));
        key = emit_add_u32(code, index, offset);
    }
    SelectedComponents selected = select_indexed_components(code, NATIVE_U32, key,
        ComponentChoiceKind::Addresses, choices, count);
    return IndexedReference(selected.registers, emit_constant(code, NATIVE_U32, 0u64));
}
extern "C" u32 indexed_local_byte(usize first_slot, usize storage_start, u32 byte, Span component_words) on cpu {
    return span_u32(component_words, first_slot - storage_start) + byte;
}
usize dataset_const(DatasetAddressIr ir, DatasetAddressOrigin origin, u8 scalar, u64 bits) on cpu
    requires nonzero(ir.reg) requires nonzero(ir.emit) {
    usize dst = ir.reg(ir.builder, scalar);
    write_constant(ir.output, dst, scalar, bits);
    ir.emit(ir.state, origin, ir.output);
    return dst;
}
usize dataset_cast(DatasetAddressIr ir, DatasetAddressOrigin origin, u8 scalar, usize source) on cpu
    requires nonzero(ir.reg) requires nonzero(ir.emit) {
    usize dst = ir.reg(ir.builder, scalar);
    write_cast(ir.output, dst, source);
    ir.emit(ir.state, origin, ir.output);
    return dst;
}
usize dataset_bin(DatasetAddressIr ir, DatasetAddressOrigin origin, u8 scalar, u32 op, usize left, usize right) on cpu
    requires nonzero(ir.reg) requires nonzero(ir.emit) {
    usize dst = ir.reg(ir.builder, scalar);
    write_binary(ir.output, dst, op, u8(0), left, right);
    ir.emit(ir.state, origin, ir.output);
    return dst;
}
SelectedComponents split_dataset_pointer(DatasetAddressIr ir, DatasetAddressOrigin origin,
    usize pointer, usize width) on cpu requires nonzero(ir.reg) requires nonzero(ir.emit) {
    usize high = dataset_bin(ir, origin, NATIVE_U64, NATIVE_SHIFT_RIGHT_LOGICAL, pointer, width);
    usize low_word = dataset_cast(ir, origin, NATIVE_U32, pointer);
    usize high_word = dataset_cast(ir, origin, NATIVE_U32, high);
    return SelectedComponents(array<usize,2>(low_word, high_word));
}
DatasetAddressPair dataset_read_address(DatasetAddressHost host, DatasetAddressOrigin origin) on cpu
    requires nonzero(host.ir.reg) requires nonzero(host.ir.emit) requires nonzero(host.acquire) {
    usize start = dataset_const(host.ir, origin, NATIVE_U64, 0u64);
    usize stride = dataset_const(host.ir, origin, NATIVE_U64, 0u64);
    usize count = dataset_const(host.ir, origin, NATIVE_U32, 1u64);
    return host.acquire(host.access, start, 0, stride, count);
}
extern "C" DatasetAddressPair generate_dataset_root(usize root, u32 direct, DatasetAddressHost host) on cpu
    requires nonzero(host.ir.reg) requires nonzero(host.ir.emit)
    requires nonzero(host.cpu_source) requires nonzero(host.acquire) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::Root;
    if (direct == 0) { return dataset_read_address(host, origin); }
    if (host.cpu_source(host.access) == 0) {
        return DatasetAddressPair(array<usize,2>(0u64, 0u64), 0);
    }
    usize width = dataset_const(host.ir, origin, NATIVE_U64, 32u64);
    return DatasetAddressPair(split_dataset_pointer(host.ir, origin, root, width).registers, 1);
}
extern "C" SelectedComponents generate_dataset_offset(SelectedComponents base, usize index, usize stride,
    usize field, DatasetAddressIr ir) on cpu requires nonzero(ir.reg) requires nonzero(ir.emit) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::Offset;
    usize low = dataset_cast(ir, origin, NATIVE_U64, base.registers[0]);
    usize high = dataset_cast(ir, origin, NATIVE_U64, base.registers[1]);
    usize width = dataset_const(ir, origin, NATIVE_U64, 32u64);
    usize shifted = dataset_bin(ir, origin, NATIVE_U64, NATIVE_SHIFT_LEFT, high, width);
    usize pointer = dataset_bin(ir, origin, NATIVE_U64, NATIVE_OR, low, shifted);
    usize row = dataset_cast(ir, origin, NATIVE_U64, index);
    usize step = dataset_cast(ir, origin, NATIVE_U64, stride);
    usize column = dataset_cast(ir, origin, NATIVE_U64, field);
    usize scaled = dataset_bin(ir, origin, NATIVE_U64, NATIVE_MULTIPLY, row, step);
    usize at = dataset_bin(ir, origin, NATIVE_U64, NATIVE_ADD, scaled, column);
    pointer = dataset_bin(ir, origin, NATIVE_U64, NATIVE_ADD, pointer, at);
    return split_dataset_pointer(ir, origin, pointer, width);
}
SelectedComponents dataset_memory_layout(DatasetMemoryInput input, DatasetAddressIr ir,
    DatasetAddressOrigin origin, u8 stride_scalar) on cpu requires nonzero(ir.reg) requires nonzero(ir.emit) {
    if (input.projected != 0) {
        return SelectedComponents(array<usize,2>(input.stride, input.field));
    }
    usize stride = dataset_const(ir, origin, stride_scalar, u64(input.declared_stride));
    usize field = dataset_const(ir, origin, NATIVE_U32, 0u64);
    return SelectedComponents(array<usize,2>(stride, field));
}
usize dataset_write_start(DatasetMemoryInput input, DatasetAddressIr ir) on cpu
    requires nonzero(ir.reg) requires nonzero(ir.emit) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::Write;
    SelectedComponents layout = dataset_memory_layout(input, ir, origin, NATIVE_U32);
    usize row = dataset_cast(ir, origin, NATIVE_U64, input.row);
    usize step = dataset_cast(ir, origin, NATIVE_U64, layout.registers[0]);
    usize field = dataset_cast(ir, origin, NATIVE_U64, layout.registers[1]);
    usize scaled = dataset_bin(ir, origin, NATIVE_U64, NATIVE_MULTIPLY, row, step);
    usize start = dataset_bin(ir, origin, NATIVE_U64, NATIVE_ADD, scaled, field);
    if (input.indexed != 0) {
        usize relative = dataset_cast(ir, origin, NATIVE_U64, input.relative);
        start = dataset_bin(ir, origin, NATIVE_U64, NATIVE_ADD, start, relative);
    }
    return start;
}
DatasetAddressPair dataset_component_address(usize start, DatasetWriteComponent part, DatasetAddressHost host) on cpu
    requires nonzero(host.ir.reg) requires nonzero(host.ir.emit) requires nonzero(host.acquire) {
    DatasetAddressIr ir = host.ir;
    DatasetAddressOrigin origin = DatasetAddressOrigin::Write;
    usize word = dataset_const(ir, origin, NATIVE_U64, u64(part.word));
    usize at = dataset_bin(ir, origin, NATIVE_U64, NATIVE_ADD, start, word);
    usize stride = dataset_const(ir, origin, NATIVE_U64, 0u64);
    usize count = dataset_const(ir, origin, NATIVE_U32, 1u64);
    return host.acquire(host.access, at, part.bytes, stride, count);
}
DatasetAddressPair dataset_write_address(DatasetMemoryInput input, DatasetAddressHost host,
    address component_context, cfn<DatasetWriteComponent,address> component) on cpu
    requires nonzero(host.ir.reg) requires nonzero(host.ir.emit)
    requires nonzero(host.acquire) requires nonzero(component) {
    usize start = dataset_write_start(input, host.ir);
    DatasetAddressPair address_value = DatasetAddressPair(array<usize,2>(0u64, 0u64), 0);
    DatasetWriteComponent part = component(component_context);
    while (part.bytes != 0) {
        address_value = dataset_component_address(start, part, host);
        if (address_value.valid == 0) { return address_value; }
        part = component(component_context);
    }
    return address_value;
}
DatasetMemoryAddress dataset_direct_memory(DatasetMemoryInput input, DatasetAddressHost host) on cpu
    requires nonzero(host.ir.reg) requires nonzero(host.ir.emit)
    requires nonzero(host.cpu_source) requires nonzero(host.acquire) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::Layout;
    DatasetAddressPair root = generate_dataset_root(input.handle, input.direct, host);
    if (root.valid == 0) { return DatasetMemoryAddress(root.registers, 0u64, 0, 0); }
    SelectedComponents layout = dataset_memory_layout(input, host.ir, origin, NATIVE_U64);
    SelectedComponents target = generate_dataset_offset(SelectedComponents(root.registers), input.row,
        layout.registers[0], layout.registers[1], host.ir);
    usize zero = dataset_const(host.ir, origin, NATIVE_U32, 0u64);
    return DatasetMemoryAddress(target.registers, zero, 0, 1);
}
DatasetMemoryAddress dataset_indirect_memory(DatasetMemoryInput input, DatasetAddressIr ir, DatasetAddressPair root) on cpu
    requires nonzero(ir.reg) requires nonzero(ir.emit) {
    if (root.valid == 0) { return DatasetMemoryAddress(root.registers, 0u64, 0, 0); }
    if (input.projected == 0) {
        return DatasetMemoryAddress(root.registers, input.row, input.declared_stride, 1);
    }
    SelectedComponents target = generate_dataset_offset(SelectedComponents(root.registers), input.row, input.stride, input.field, ir);
    usize zero = dataset_const(ir, DatasetAddressOrigin::Layout, NATIVE_U32, 0u64);
    return DatasetMemoryAddress(target.registers, zero, 0, 1);
}
extern "C" DatasetMemoryAddress generate_dataset_memory(DatasetMemoryInput input, DatasetAddressHost host,
    address component_context, cfn<DatasetWriteComponent,address> component) on cpu
    requires nonzero(host.ir.reg) requires nonzero(host.ir.emit) requires nonzero(host.cpu_source)
    requires nonzero(host.acquire) requires nonzero(component) {
    if (input.direct != 0) { return dataset_direct_memory(input, host); }
    DatasetAddressPair root = input.write != 0 ? dataset_write_address(input, host, component_context, component) :
        dataset_read_address(host, DatasetAddressOrigin::Layout);
    return dataset_indirect_memory(input, host.ir, root);
}
extern "C" void project_domain_write(Span fields, Host dataflow, address regions, usize region_count,
    u32 root_offset, address context, cfn<void,address,usize,u32> selected) on cpu
    requires nonzero(dataflow.inspect) requires nonzero(selected) {
    usize component = 0u64;
    while (component < fields.count) {
        View field = dataflow.inspect(node_at(fields, component, N_COMPONENT));
        u32 word = u32(field.a);
        u64 field_end = u64(word) + u64(field.b);
        usize index = 0u64;
        while (index < region_count) {
            let written = unsafe_position<DomainWriteRegion>(unsafe_address(address_bits(regions) + index * size_of<DomainWriteRegion>()));
            if (u64(written.start) >= field_end) { break; }
            if (word < written.end) {
                selected(context, component, root_offset + word);
                break;
            }
            index += 1u64;
        }
        component += 1u64;
    }
}
u32 application_io_word(address words, usize ordinal) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(words) + ordinal * size_of<u32>()));
}
bool has_duplicate_io_word(address words, usize count) on cpu {
    usize ordinal = 0u64;
    while (ordinal < count) {
        u32 word = application_io_word(words, ordinal);
        usize previous = 0u64;
        while (previous < ordinal) {
            if (application_io_word(words, previous) == word) { return true; }
            previous += 1u64;
        }
        ordinal += 1u64;
    }
    return false;
}
extern "C" void generate_application_loads(DatasetMemoryInput input, address words, DatasetIoExtent extent,
    DatasetAddressHost memory, address load_context,
    cfn<void,address,DatasetMemoryAddress,usize,u32> load) on cpu
    requires nonzero(memory.ir.reg) requires nonzero(memory.ir.emit) requires nonzero(memory.cpu_source)
    requires nonzero(memory.acquire) requires nonzero(load) {
    DatasetMemoryAddress source = input.direct != 0 ? dataset_direct_memory(input, memory) :
        dataset_indirect_memory(input, memory.ir, dataset_read_address(memory, DatasetAddressOrigin::Layout));
    if (source.valid == 0) { return; }
    usize count = min(extent.fields, extent.words);
    usize ordinal = 0u64;
    while (ordinal < count) {
        load(load_context, source, ordinal, application_io_word(words, ordinal));
        ordinal += 1u64;
    }
}
extern "C" DatasetStoreResult generate_application_stores(DatasetMemoryInput input, address words,
    Span components, Host dataflow, DatasetIoExtent extent, DatasetAddressHost memory,
    address store_context, cfn<void,address,DatasetMemoryAddress,usize,usize,u32> store) on cpu
    requires nonzero(dataflow.inspect) requires nonzero(memory.ir.reg) requires nonzero(memory.ir.emit)
    requires nonzero(memory.cpu_source) requires nonzero(memory.acquire) requires nonzero(store) {
    if (has_duplicate_io_word(words, extent.words)) { return DatasetStoreResult::Duplicate; }
    usize zero_reg = dataset_const(memory.ir, DatasetAddressOrigin::Element, NATIVE_U32, 0u64);
    usize count = min(extent.fields, min(extent.words, extent.values));
    usize ordinal = 0u64;
    while (ordinal < count) {
        u32 word = application_io_word(words, ordinal);
        DatasetMemoryAddress target;
        if (input.direct != 0) {
            target = dataset_direct_memory(input, memory);
        } else {
            u32 bytes = u32(dataflow.inspect(node_at(components, ordinal, N_COMPONENT)).b);
            usize start = dataset_write_start(input, memory.ir);
            DatasetAddressPair root = dataset_component_address(start, DatasetWriteComponent(word, bytes), memory);
            target = dataset_indirect_memory(input, memory.ir, root);
        }
        if (target.valid == 0) { return DatasetStoreResult::Access; }
        store(store_context, target, ordinal, zero_reg, word);
        ordinal += 1u64;
    }
    return DatasetStoreResult::Complete;
}
extern "C" DatasetDescriptorAbi dataset_descriptor_abi(u32 access, u32 invocation, u32 domain_argument) on cpu {
    if (domain_argument != 0) {
        VectorLayout layout = vector(4, 4, 2u64);
        return DatasetDescriptorAbi(array<u32,4>(0,4,0,0),
            u32(layout.size), layout.alignment, 2, DatasetDescriptorKind::Domain,
            array<u8,4>(NATIVE_U32,NATIVE_U32,NATIVE_U32,NATIVE_U32));
    }
    if (invocation != 0 && access >= 1 && access <= 4) {
        return DatasetDescriptorAbi(array<u32,4>(0,8,16,24), 32, 8, 4, DatasetDescriptorKind::Address,
            array<u8,4>(NATIVE_U64,NATIVE_U32,NATIVE_U64,NATIVE_U32));
    }
    VectorLayout layout = vector(4, 4, 4u64);
    return DatasetDescriptorAbi(array<u32,4>(0,4,8,12),
        u32(layout.size), layout.alignment, 4, DatasetDescriptorKind::Handle,
        array<u8,4>(NATIVE_U32,NATIVE_U32,NATIVE_U32,NATIVE_U32));
}
extern "C" DatasetFields generate_dataset_fields(DatasetFieldInput input, DatasetAddressIr ir) on cpu
    requires nonzero(input.alignment) requires nonzero(ir.reg) requires nonzero(ir.emit) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::Field;
    DatasetLayoutValue step = DatasetLayoutValue(input.stride, 0, DatasetLayoutValueKind::Existing);
    if (input.with_stride != 0 && input.projected == 0) {
        u32 size = u32(natural_size(input.size, input.alignment));
        usize index = dataset_const(ir, origin, NATIVE_U32, u64(size));
        step = DatasetLayoutValue(index, size, DatasetLayoutValueKind::Constant);
    }
    DatasetLayoutValue column = DatasetLayoutValue(input.offset, 0, DatasetLayoutValueKind::Existing);
    if (input.projected == 0) {
        usize index = dataset_const(ir, origin, NATIVE_U32, 0u64);
        column = DatasetLayoutValue(index, 0, DatasetLayoutValueKind::Constant);
    }
    if (input.field != 0) {
        usize field = dataset_const(ir, origin, NATIVE_U32, u64(input.field));
        usize index = dataset_bin(ir, origin, NATIVE_U32, NATIVE_ADD, column.reg, field);
        column = DatasetLayoutValue(index, 0, DatasetLayoutValueKind::Field);
    }
    return DatasetFields(step, column);
}
extern "C" DatasetDescriptor generate_dataset_descriptor(DatasetDescriptorInput input, DatasetAddressIr ir,
    address storage_context, cfn<DatasetStorageRoot,address> storage_root) on cpu
    requires nonzero(ir.reg) requires nonzero(ir.emit) requires nonzero(storage_root) {
    usize root = input.root;
    if (input.needs_root_wide != 0 && input.root_wide == 0) {
        DatasetStorageRoot fetched = storage_root(storage_context);
        if (fetched.valid == 0) { return DatasetDescriptor(array<usize,4>(0u64,0u64,0u64,0u64), 0); }
        root = fetched.reg;
    }
    usize step = input.stride;
    if (input.needs_stride_wide != 0 && input.stride_wide == 0) {
        step = dataset_cast(ir, DatasetAddressOrigin::BorrowStride, NATIVE_U64, step);
    }
    return DatasetDescriptor(array<usize,4>(root,input.length,step,input.offset), 1);
}
extern "C" SelectedComponents generate_dataset_stride_words(usize stride, DatasetAddressIr ir) on cpu
    requires nonzero(ir.reg) requires nonzero(ir.emit) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::BorrowStride;
    usize wide = dataset_cast(ir, origin, NATIVE_U64, stride);
    usize width = dataset_const(ir, origin, NATIVE_U64, 32u64);
    return split_dataset_pointer(ir, origin, wide, width);
}
extern "C" ApplicationIndexStep application_index_step(ApplicationIndexStep previous, ApplicationIndexFacts facts) on cpu {
    if (previous == ApplicationIndexStep::Start) { return ApplicationIndexStep::Cpu; }
    if (previous == ApplicationIndexStep::Cpu) { return ApplicationIndexStep::Hold; }
    if (previous == ApplicationIndexStep::Hold) { return ApplicationIndexStep::Evaluate; }
    if (previous == ApplicationIndexStep::Evaluate) { return ApplicationIndexStep::Release; }
    if (previous == ApplicationIndexStep::Release) {
        return facts.present != 0 ? ApplicationIndexStep::Validate : ApplicationIndexStep::End;
    }
    if (previous == ApplicationIndexStep::Validate) { return ApplicationIndexStep::Bounds; }
    if (previous == ApplicationIndexStep::Bounds) { return ApplicationIndexStep::ElementKind; }
    if (previous == ApplicationIndexStep::ElementKind) {
        return facts.owns != 0 ? ApplicationIndexStep::Observe : ApplicationIndexStep::Place;
    }
    if (previous == ApplicationIndexStep::Observe) { return ApplicationIndexStep::Expression; }
    if (previous == ApplicationIndexStep::Expression && facts.expression != 0) {
        return ApplicationIndexStep::Normalize;
    }
    return ApplicationIndexStep::Place;
}
extern "C" ApplicationElementStride application_element_stride(u32 root_size, u32 alignment, u32 parameter,
    usize stride, usize offset) on cpu requires nonzero(alignment) {
    if (parameter != 0) { return ApplicationElementStride(stride, offset, 0, 1); }
    return ApplicationElementStride(0u64, 0u64, u32(natural_size(root_size, alignment)), 0);
}
extern "C" void application_field_words(u32 field, Span components, Host dataflow, address output) on cpu
    requires nonzero(dataflow.inspect) {
    usize index = 0u64;
    while (index < components.count) {
        u32 word = u32(dataflow.inspect(node_at(components, index, N_COMPONENT)).a);
        address destination = unsafe_address(address_bits(output) + index * size_of<u32>());
        unsafe_position<u32>(destination) = field + word;
        index += 1u64;
    }
}
usize place_component(PlaceComponents components, usize ordinal) on cpu {
    let data = unsafe_address(address_bits(components.indices)+ordinal*size_of<usize>());
    return unsafe_position<usize>(data);
}
extern "C" void project_component_selection(PlaceComponents components,address context,cfn<void,address,usize> emit) on cpu
    requires nonzero(emit) {
    usize ordinal = 0u64;
    while (ordinal < components.count) {
        emit(context,place_component(components,ordinal));
        ordinal += 1u64;
    }
}
extern "C" void project_component_bytes(address source, usize stride, PlaceComponents components, address output) on cpu {
    usize ordinal = 0u64;
    while (ordinal < components.count) {
        usize src = address_bits(source) + place_component(components, ordinal) * stride;
        usize dst = address_bits(output) + ordinal * stride;
        usize at = 0u64;
        while (at < stride) {
            unsafe_position<u8>(unsafe_address(dst + at)) = unsafe_position<u8>(unsafe_address(src + at));
            at += 1u64;
        }
        ordinal += 1u64;
    }
}
