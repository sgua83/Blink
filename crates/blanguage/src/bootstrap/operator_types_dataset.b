module bootstrap.operator_types_dataset;
import codec.builtin_type;
import codec.type_layout;

extern "C" u32 fixed_index_holds_base(u32 value_borrows,u32 application_element) on cpu {
    return u32(value_borrows != 0 || application_element != 0);
}
extern "C" FixedProjection plan_fixed_index(FixedIndexShape shape, address context,
    cfn<u32,address> ensures memory(read) in_bounds, cfn<void,address> observe,
    cfn<FixedIndexValue,address> ensures memory(read) constant) on cpu
    requires nonzero(in_bounds) requires nonzero(observe) requires nonzero(constant) {
    if (in_bounds(context) == 0) {
        return FixedProjection(0u64, 0u64, FixedProjectionKind::Components, 0, 0);
    }
    if (shape.place != 0) { observe(context); }
    let known = constant(context);
    if (known.present != 0) {
        usize first = u64(known.value) * shape.width;
        return FixedProjection(first, first + shape.width, FixedProjectionKind::Components, 1, shape.value_uniform);
    }
    FixedProjectionKind kind = shape.array != 0 ? FixedProjectionKind::Array : FixedProjectionKind::Vector;
    return FixedProjection(0u64, 0u64, kind, 1, shape.value_uniform & shape.index_uniform);
}
extern "C" usize fixed_array_address(FixedArrayAddress layout, address context,
    cfn<usize,address,u32> scale_index, cfn<usize,address,usize,usize> add_offset,
    cfn<u32,address,usize> component_offset, cfn<void,address,u32> append_word) on cpu
    requires nonzero(layout.alignment) requires nonzero(scale_index) requires nonzero(add_offset)
    requires nonzero(component_offset) requires nonzero(append_word) {
    let stride = fixed_array(layout.element_size, layout.alignment, 1).stride;
    usize offset = scale_index(context, u32(stride));
    if (layout.nested != 0) {
        offset = add_offset(context, layout.parent_offset, offset);
    }
    usize component = 0u64;
    while (component < layout.component_count) {
        let relative_word = component_offset(context, component);
        append_word(context, layout.first_word + relative_word);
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
extern "C" void local_vector_words(address slots, usize count, usize start, address words,
    address context, cfn<u32,address,usize> ensures memory(read) component_word) on cpu
    requires nonzero(component_word) {
    u32 first = 0xffffffff;
    usize i = 0u64;
    while (i < count) {
        usize slot = unsafe_position<usize>(local_vector_slot(slots, i));
        u32 word = component_word(context, slot - start);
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
extern "C" usize join_vector_offset(u32 nested, usize parent, usize relative,
    address context,cfn<usize,address,usize,usize> add) on cpu requires nonzero(add) {
    return nested == 0 ? relative : add(context, parent, relative);
}
extern "C" SelectedComponents select_indexed_components(
    usize index, usize count, u32 paired, ComponentEmitter emitter
) on cpu requires nonzero(emitter.choice) requires nonzero(emitter.equal) requires nonzero(emitter.select) {
    ComponentChoice first = emitter.choice(emitter.context, 0u64);
    SelectedComponents selected = SelectedComponents(first.registers);
    usize ordinal = 1u64;
    while (ordinal < count) {
        ComponentChoice item = emitter.choice(emitter.context, ordinal);
        let test = emitter.equal(emitter.context, index, item.key);
        selected.registers[0] = emitter.select(emitter.context, test, item.registers[0], selected.registers[0]);
        if (paired != 0) {
            selected.registers[1] = emitter.select(emitter.context, test, item.registers[1], selected.registers[1]);
        }
        ordinal += 1u64;
    }
    return selected;
}
extern "C" IndexedReference select_indexed_reference(usize index, u32 byte, usize count,
    ComponentEmitter components, cfn<usize,address,u32> constant_word, cfn<usize,address,usize,usize> add) on cpu
    requires nonzero(constant_word) requires nonzero(add)
    requires nonzero(components.choice) requires nonzero(components.equal)
    requires nonzero(components.select) {
    address context = components.context;
    usize key = index;
    if (byte != 0) {
        key = add(context, index, constant_word(context, byte));
    }
    SelectedComponents selected = select_indexed_components(key, count, 1, components);
    return IndexedReference(selected.registers, constant_word(context, 0));
}
extern "C" u32 indexed_local_byte(usize first_slot, usize storage_start, u32 byte, address layout,
    cfn<u32,address,usize> ensures memory(read) component_word) on cpu
    requires nonzero(component_word) {
    return component_word(layout, first_slot - storage_start) + byte;
}
usize dataset_ir(DatasetAddressIr ir, DatasetAddressOrigin origin, DatasetAddressOp operation,
    usize a, usize b) on cpu requires nonzero(ir.emit) {
    return ir.emit(ir.context, origin, operation, a, b);
}
SelectedComponents split_dataset_pointer(DatasetAddressIr ir, DatasetAddressOrigin origin,
    usize pointer, usize width) on cpu requires nonzero(ir.emit) {
    usize high = dataset_ir(ir, origin, DatasetAddressOp::ShiftRight, pointer, width);
    usize low_word = dataset_ir(ir, origin, DatasetAddressOp::Cast32, pointer, 0u64);
    usize high_word = dataset_ir(ir, origin, DatasetAddressOp::Cast32, high, 0u64);
    return SelectedComponents(array<usize,2>(low_word, high_word));
}
DatasetAddressPair dataset_read_address(DatasetAddressHost host, DatasetAddressOrigin origin) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.acquire) {
    usize start = dataset_ir(host.ir, origin, DatasetAddressOp::Constant64, 0u64, 0u64);
    usize stride = dataset_ir(host.ir, origin, DatasetAddressOp::Constant64, 0u64, 0u64);
    usize count = dataset_ir(host.ir, origin, DatasetAddressOp::Constant32, 1u64, 0u64);
    return host.acquire(host.ir.context, start, 0, stride, count);
}
extern "C" DatasetAddressPair generate_dataset_root(usize root, u32 direct, DatasetAddressHost host) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.cpu_source) requires nonzero(host.acquire) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::Root;
    if (direct == 0) { return dataset_read_address(host, origin); }
    if (host.cpu_source(host.ir.context) == 0) {
        return DatasetAddressPair(array<usize,2>(0u64, 0u64), 0);
    }
    usize width = dataset_ir(host.ir, origin, DatasetAddressOp::Constant64, 32u64, 0u64);
    return DatasetAddressPair(split_dataset_pointer(host.ir, origin, root, width).registers, 1);
}
extern "C" SelectedComponents generate_dataset_offset(SelectedComponents base, usize index, usize stride,
    usize field, DatasetAddressIr ir) on cpu requires nonzero(ir.emit) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::Offset;
    usize low = dataset_ir(ir, origin, DatasetAddressOp::Cast64, base.registers[0], 0u64);
    usize high = dataset_ir(ir, origin, DatasetAddressOp::Cast64, base.registers[1], 0u64);
    usize width = dataset_ir(ir, origin, DatasetAddressOp::Constant64, 32u64, 0u64);
    usize shifted = dataset_ir(ir, origin, DatasetAddressOp::ShiftLeft, high, width);
    usize pointer = dataset_ir(ir, origin, DatasetAddressOp::Or, low, shifted);
    usize row = dataset_ir(ir, origin, DatasetAddressOp::Cast64, index, 0u64);
    usize step = dataset_ir(ir, origin, DatasetAddressOp::Cast64, stride, 0u64);
    usize column = dataset_ir(ir, origin, DatasetAddressOp::Cast64, field, 0u64);
    usize scaled = dataset_ir(ir, origin, DatasetAddressOp::Multiply, row, step);
    usize at = dataset_ir(ir, origin, DatasetAddressOp::Add, scaled, column);
    pointer = dataset_ir(ir, origin, DatasetAddressOp::Add, pointer, at);
    return split_dataset_pointer(ir, origin, pointer, width);
}
SelectedComponents dataset_memory_layout(DatasetMemoryInput input, DatasetAddressIr ir,
    DatasetAddressOrigin origin, DatasetAddressOp stride_kind) on cpu requires nonzero(ir.emit) {
    if (input.projected != 0) {
        return SelectedComponents(array<usize,2>(input.stride, input.field));
    }
    usize stride = dataset_ir(ir, origin, stride_kind, u64(input.declared_stride), 0u64);
    usize field = dataset_ir(ir, origin, DatasetAddressOp::Constant32, 0u64, 0u64);
    return SelectedComponents(array<usize,2>(stride, field));
}
usize dataset_write_start(DatasetMemoryInput input, DatasetAddressIr ir) on cpu requires nonzero(ir.emit) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::Write;
    SelectedComponents layout = dataset_memory_layout(input, ir, origin, DatasetAddressOp::Constant32);
    usize row = dataset_ir(ir, origin, DatasetAddressOp::Cast64, input.row, 0u64);
    usize step = dataset_ir(ir, origin, DatasetAddressOp::Cast64, layout.registers[0], 0u64);
    usize field = dataset_ir(ir, origin, DatasetAddressOp::Cast64, layout.registers[1], 0u64);
    usize scaled = dataset_ir(ir, origin, DatasetAddressOp::Multiply, row, step);
    usize start = dataset_ir(ir, origin, DatasetAddressOp::Add, scaled, field);
    if (input.indexed != 0) {
        usize relative = dataset_ir(ir, origin, DatasetAddressOp::Cast64, input.relative, 0u64);
        start = dataset_ir(ir, origin, DatasetAddressOp::Add, start, relative);
    }
    return start;
}
DatasetAddressPair dataset_component_address(usize start, DatasetWriteComponent part, DatasetAddressHost host) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.acquire) {
    DatasetAddressIr ir = host.ir;
    DatasetAddressOrigin origin = DatasetAddressOrigin::Write;
    usize word = dataset_ir(ir, origin, DatasetAddressOp::Constant64, u64(part.word), 0u64);
    usize at = dataset_ir(ir, origin, DatasetAddressOp::Add, start, word);
    usize stride = dataset_ir(ir, origin, DatasetAddressOp::Constant64, 0u64, 0u64);
    usize count = dataset_ir(ir, origin, DatasetAddressOp::Constant32, 1u64, 0u64);
    return host.acquire(ir.context, at, part.bytes, stride, count);
}
DatasetAddressPair dataset_write_address(DatasetMemoryInput input, DatasetAddressHost host,
    cfn<DatasetWriteComponent,address> component) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.acquire) requires nonzero(component) {
    usize start = dataset_write_start(input, host.ir);
    DatasetAddressPair address_value = DatasetAddressPair(array<usize,2>(0u64, 0u64), 0);
    DatasetWriteComponent part = component(host.ir.context);
    while (part.bytes != 0) {
        address_value = dataset_component_address(start, part, host);
        if (address_value.valid == 0) { return address_value; }
        part = component(host.ir.context);
    }
    return address_value;
}
DatasetMemoryAddress dataset_direct_memory(DatasetMemoryInput input, DatasetAddressHost host) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.cpu_source) requires nonzero(host.acquire) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::Layout;
    DatasetAddressPair root = generate_dataset_root(input.handle, input.direct, host);
    if (root.valid == 0) { return DatasetMemoryAddress(root.registers, 0u64, 0, 0); }
    SelectedComponents layout = dataset_memory_layout(input, host.ir, origin, DatasetAddressOp::Constant64);
    SelectedComponents target = generate_dataset_offset(SelectedComponents(root.registers), input.row,
        layout.registers[0], layout.registers[1], host.ir);
    usize zero = dataset_ir(host.ir, origin, DatasetAddressOp::Constant32, 0u64, 0u64);
    return DatasetMemoryAddress(target.registers, zero, 0, 1);
}
DatasetMemoryAddress dataset_indirect_memory(DatasetMemoryInput input, DatasetAddressIr ir, DatasetAddressPair root) on cpu
    requires nonzero(ir.emit) {
    if (root.valid == 0) { return DatasetMemoryAddress(root.registers, 0u64, 0, 0); }
    if (input.projected == 0) {
        return DatasetMemoryAddress(root.registers, input.row, input.declared_stride, 1);
    }
    SelectedComponents target = generate_dataset_offset(SelectedComponents(root.registers), input.row, input.stride, input.field, ir);
    usize zero = dataset_ir(ir, DatasetAddressOrigin::Layout, DatasetAddressOp::Constant32, 0u64, 0u64);
    return DatasetMemoryAddress(target.registers, zero, 0, 1);
}
extern "C" DatasetMemoryAddress generate_dataset_memory(DatasetMemoryInput input, DatasetAddressHost host,
    cfn<DatasetWriteComponent,address> component) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.cpu_source)
    requires nonzero(host.acquire) requires nonzero(component) {
    if (input.direct != 0) { return dataset_direct_memory(input, host); }
    DatasetAddressPair root = input.write != 0 ? dataset_write_address(input, host, component) :
        dataset_read_address(host, DatasetAddressOrigin::Layout);
    return dataset_indirect_memory(input, host.ir, root);
}
extern "C" void project_domain_write(address fields, usize field_count, address regions, usize region_count,
    u32 root_offset, address context, cfn<void,address,usize,u32> selected) on cpu requires nonzero(selected) {
    usize component = 0u64;
    while (component < field_count) {
        let field = unsafe_position<DomainWriteField>(unsafe_address(address_bits(fields) + component * size_of<DomainWriteField>()));
        let field_end = u64(field.word) + u64(field.bytes);
        usize index = 0u64;
        while (index < region_count) {
            let written = unsafe_position<DomainWriteRegion>(unsafe_address(address_bits(regions) + index * size_of<DomainWriteRegion>()));
            if (u64(written.start) >= field_end) { break; }
            if (field.word < written.end) {
                selected(context, component, root_offset + field.word);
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
    DatasetAddressHost memory, cfn<void,address,DatasetMemoryAddress,usize,u32> load) on cpu
    requires nonzero(memory.ir.emit) requires nonzero(memory.cpu_source)
    requires nonzero(memory.acquire) requires nonzero(load) {
    DatasetMemoryAddress source = input.direct != 0 ? dataset_direct_memory(input, memory) :
        dataset_indirect_memory(input, memory.ir, dataset_read_address(memory, DatasetAddressOrigin::Layout));
    if (source.valid == 0) { return; }
    usize count = min(extent.fields, extent.words);
    usize ordinal = 0u64;
    while (ordinal < count) {
        load(memory.ir.context, source, ordinal, application_io_word(words, ordinal));
        ordinal += 1u64;
    }
}
extern "C" DatasetStoreResult generate_application_stores(DatasetMemoryInput input, address words,
    DatasetIoExtent extent, DatasetAddressHost memory, cfn<u32,address,usize> field_width,
    cfn<usize,address> zero, cfn<void,address,DatasetMemoryAddress,usize,usize,u32> store) on cpu
    requires nonzero(memory.ir.emit) requires nonzero(memory.cpu_source)
    requires nonzero(memory.acquire) requires nonzero(field_width)
    requires nonzero(zero) requires nonzero(store) {
    address context = memory.ir.context;
    if (has_duplicate_io_word(words, extent.words)) { return DatasetStoreResult::Duplicate; }
    usize zero_reg = zero(context);
    usize count = min(extent.fields, min(extent.words, extent.values));
    usize ordinal = 0u64;
    while (ordinal < count) {
        u32 word = application_io_word(words, ordinal);
        DatasetMemoryAddress target;
        if (input.direct != 0) {
            target = dataset_direct_memory(input, memory);
        } else {
            u32 bytes = field_width(context, ordinal);
            usize start = dataset_write_start(input, memory.ir);
            DatasetAddressPair root = dataset_component_address(start, DatasetWriteComponent(word, bytes), memory);
            target = dataset_indirect_memory(input, memory.ir, root);
        }
        if (target.valid == 0) { return DatasetStoreResult::Access; }
        store(context, target, ordinal, zero_reg, word);
        ordinal += 1u64;
    }
    return DatasetStoreResult::Complete;
}
extern "C" DatasetDescriptorAbi dataset_descriptor_abi(u32 access, u32 invocation, u32 domain_argument) on cpu {
    if (domain_argument != 0) {
        VectorLayout layout = vector(4, 4, 2u64);
        return DatasetDescriptorAbi(array<u32,4>(4,4,0,0), array<u32,4>(0,4,0,0),
            u32(layout.size), layout.alignment, 2, DatasetDescriptorKind::Domain);
    }
    if (invocation != 0 && access >= 1 && access <= 4) {
        return DatasetDescriptorAbi(array<u32,4>(8,4,8,4), array<u32,4>(0,8,16,24), 32, 8, 4, DatasetDescriptorKind::Address);
    }
    VectorLayout layout = vector(4, 4, 4u64);
    return DatasetDescriptorAbi(array<u32,4>(4,4,4,4), array<u32,4>(0,4,8,12),
        u32(layout.size), layout.alignment, 4, DatasetDescriptorKind::Handle);
}
extern "C" DatasetFields generate_dataset_fields(DatasetFieldInput input, DatasetAddressIr ir) on cpu
    requires nonzero(input.alignment) requires nonzero(ir.emit) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::Field;
    DatasetLayoutValue step = DatasetLayoutValue(input.stride, 0, DatasetLayoutValueKind::Existing);
    if (input.with_stride != 0 && input.projected == 0) {
        u32 size = u32(natural_size(input.size, input.alignment));
        usize index = dataset_ir(ir, origin, DatasetAddressOp::Constant32, u64(size), 0u64);
        step = DatasetLayoutValue(index, size, DatasetLayoutValueKind::Constant);
    }
    DatasetLayoutValue column = DatasetLayoutValue(input.offset, 0, DatasetLayoutValueKind::Existing);
    if (input.projected == 0) {
        usize index = dataset_ir(ir, origin, DatasetAddressOp::Constant32, 0u64, 0u64);
        column = DatasetLayoutValue(index, 0, DatasetLayoutValueKind::Constant);
    }
    if (input.field != 0) {
        usize field = dataset_ir(ir, origin, DatasetAddressOp::Constant32, u64(input.field), 0u64);
        usize index = dataset_ir(ir, origin, DatasetAddressOp::Add32, column.reg, field);
        column = DatasetLayoutValue(index, 0, DatasetLayoutValueKind::Field);
    }
    return DatasetFields(step, column);
}
extern "C" DatasetDescriptor generate_dataset_descriptor(DatasetDescriptorInput input, DatasetAddressIr ir,
    cfn<DatasetStorageRoot,address> storage_root) on cpu requires nonzero(ir.emit) requires nonzero(storage_root) {
    usize root = input.root;
    if (input.needs_root_wide != 0 && input.root_wide == 0) {
        DatasetStorageRoot fetched = storage_root(ir.context);
        if (fetched.valid == 0) { return DatasetDescriptor(array<usize,4>(0u64,0u64,0u64,0u64), 0); }
        root = fetched.reg;
    }
    usize step = input.stride;
    if (input.needs_stride_wide != 0 && input.stride_wide == 0) {
        step = dataset_ir(ir, DatasetAddressOrigin::BorrowStride, DatasetAddressOp::Cast64, step, 0u64);
    }
    return DatasetDescriptor(array<usize,4>(root,input.length,step,input.offset), 1);
}
extern "C" SelectedComponents generate_dataset_domain(usize root, usize field) on cpu {
    return SelectedComponents(array<usize,2>(root,field));
}
extern "C" SelectedComponents generate_dataset_stride_words(usize stride, DatasetAddressIr ir) on cpu
    requires nonzero(ir.emit) {
    DatasetAddressOrigin origin = DatasetAddressOrigin::BorrowStride;
    usize wide = dataset_ir(ir, origin, DatasetAddressOp::Cast64, stride, 0u64);
    usize width = dataset_ir(ir, origin, DatasetAddressOp::Constant64, 32u64, 0u64);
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
extern "C" void application_field_words(u32 field, usize count, address layout, address output,
    cfn<u32,address,usize> ensures memory(read) word) on cpu requires nonzero(word) {
    usize index = 0u64;
    while (index < count) {
        address destination = unsafe_address(address_bits(output) + index * size_of<u32>());
        unsafe_position<u32>(destination) = field + word(layout, index);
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
