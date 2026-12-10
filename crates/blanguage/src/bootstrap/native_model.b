module bootstrap.native_model;
import blink.windows.native_rows;
import codec.builtin_type;

address model_field(address value, usize offset) on cpu {
    return unsafe_address(address_bits(value) + offset);
}

NativeModelKind model_kind(address model) on cpu {
    return unsafe_position<NativeModelKind>(model);
}

address model_payload(address model) on cpu {
    return unsafe_position<ContractReturned>(model).payload;
}

address model_scalar(address payload, NativeModelKind kind, ModelLayout layout) on cpu {
    return kind == NativeModelKind::Owned ? model_field(payload, layout.owner_value) : payload;
}

u32 component_word(address list, usize index, ModelLayout layout) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(list) + index * layout.component_stride + layout.component_word));
}

u32 component_size(address list, usize index, ModelLayout layout) on cpu {
    u8 scalar = unsafe_position<u8>(unsafe_address(address_bits(list) + index * layout.component_stride + layout.component_scalar));
    return scalar_storage_bits(u32(scalar)) / 8;
}

usize read_register(address regs, usize index) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(regs) + index * size_of<usize>()));
}

void write_register(address regs, usize index, usize value) on cpu {
    unsafe_position<usize>(unsafe_address(address_bits(regs) + index * size_of<usize>())) = value;
}

void ensure_register_rows(inout Rows rows, usize needed) on cpu {
    if (needed <= rows.capacity) { return; }
    if (needed > 0xffffffffffffffffu64 / size_of<usize>()) { abort_memory(); }
    address next = alloc_bytes(needed * size_of<usize>());
    if (rows.data != address()) { free_bytes(rows.data); }
    rows.data = next;
    rows.capacity = needed;
}

void rebind_dataset(address payload, usize root_reg, usize length_reg, ModelRebind mode, RebindHost host) on cpu
    requires nonzero(host.set_registers) requires nonzero(host.clear_place)
    requires nonzero(host.clear_initialization) requires nonzero(host.move_root)
    requires nonzero(host.capture_root) requires nonzero(host.capture_length)
{
    address root = model_field(payload, host.layout.data_root);
    address length = model_field(payload, host.layout.data_length);
    usize lreg = length_reg;
    host.set_registers(model_field(length, host.layout.value_registers), address_of(lreg), 1u64);
    if (mode == ModelRebind::Moved) {
        host.move_root(root, root_reg);
        host.clear_place(model_field(payload, host.layout.data_place));
        host.capture_length(length, root);
        return;
    }
    usize rreg = root_reg;
    host.set_registers(model_field(root, host.layout.value_registers), address_of(rreg), 1u64);
    if (mode == ModelRebind::Projected) {
        host.clear_place(model_field(payload, host.layout.data_place));
        host.clear_initialization(model_field(payload, host.layout.data_initialization));
    } else {
        host.capture_root(root);
        host.capture_length(length, root);
    }
}

usize projected_register(TypePart part, address part_components, address parent_components,
    usize parent_count, address parent_regs, usize index, ModelLayout layout) on cpu
{
    u32 word = part.offset + component_word(part_components, index, layout);
    usize selected = 0u64;
    while (selected < parent_count) {
        u32 base = component_word(parent_components, selected, layout);
        u32 size = component_size(parent_components, selected, layout);
        if (base <= word && word < base + size) { break; }
        selected += 1u64;
    }
    return read_register(parent_regs, selected);
}

void rebind_children(address owner, ModelRebind mode, RebindHost host) on cpu
    requires nonzero(host.payloads)
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child) requires nonzero(host.fields.part)
    requires nonzero(host.components) requires nonzero(host.registers) requires nonzero(host.set_registers)
    requires nonzero(host.clear_place) requires nonzero(host.clear_initialization) requires nonzero(host.move_root)
    requires nonzero(host.capture_root) requires nonzero(host.capture_length)
{
    address value = model_field(owner, host.layout.owner_value);
    address parent = model_field(value, host.layout.value_type);
    let shape = host.fields.types.inspect(parent);
    usize parent_count = 0u64;
    address parent_components = host.components(parent, address_of(parent_count));
    address parent_regs = host.registers(model_field(value, host.layout.value_registers));
    usize count = 0u64;
    address list = host.payloads(model_field(owner, host.layout.owner_payloads), address_of(count));
    Rows scratch = empty_rows();
    usize empty_reg = 0u64;
    usize index = 0u64;
    while (index < count) {
        address child = unsafe_position<address>(unsafe_address(address_bits(list) + index * size_of<address>()));
        if (child != address()) {
            NativeModelKind kind = model_kind(child);
            if (kind != NativeModelKind::Unit) {
                address payload = model_payload(child);
                TypePart part = shape.variants != 0u64
                    ? TypePart(host.fields.types.child(parent, Child::Variant, index), shape.alignment)
                    : host.fields.part(parent, index);
                usize fields = 0u64;
                address part_components = host.components(part.value, address_of(fields));
                if (kind == NativeModelKind::Dataset) {
                    usize r0 = projected_register(part, part_components, parent_components, parent_count, parent_regs, 0u64, host.layout);
                    usize r1 = projected_register(part, part_components, parent_components, parent_count, parent_regs, 1u64, host.layout);
                    rebind_dataset(payload, r0, r1, mode, host);
                } else {
                    address slot = model_field(model_scalar(payload, kind, host.layout), host.layout.value_registers);
                    if (kind == NativeModelKind::Owned) {
                        host.clear_place(model_field(payload, host.layout.owner_place));
                    }
                    ensure_register_rows(scratch, fields);
                    usize field = 0u64;
                    while (field < fields) {
                        usize reg = projected_register(part, part_components, parent_components, parent_count, parent_regs, field, host.layout);
                        write_register(scratch.data, field, reg);
                        field += 1u64;
                    }
                    host.set_registers(slot, scratch.data == address() ? address_of(empty_reg) : scratch.data, fields);
                    if (kind == NativeModelKind::Owned) { rebind_children(payload, mode, host); }
                }
            }
        }
        index += 1u64;
    }
    if (scratch.data != address()) { free_bytes(scratch.data); }
}

extern "C" void rebind_model(address value, address registers, ModelRebind mode, RebindHost host) on cpu
    requires nonzero(host.payloads)
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child) requires nonzero(host.fields.part)
    requires nonzero(host.components) requires nonzero(host.registers)
    requires nonzero(host.take_registers) requires nonzero(host.set_registers)
    requires nonzero(host.clear_place) requires nonzero(host.clear_initialization)
    requires nonzero(host.move_root) requires nonzero(host.capture_root) requires nonzero(host.capture_length)
{
    NativeModelKind kind = model_kind(value);
    if (kind == NativeModelKind::Unit) { return; }
    address payload = model_payload(value);
    if (kind == NativeModelKind::Dataset) {
        address regs = host.registers(registers);
        rebind_dataset(payload, read_register(regs, 0u64), read_register(regs, 1u64), mode, host);
        return;
    }
    host.take_registers(model_field(model_scalar(payload, kind, host.layout), host.layout.value_registers), registers);
    if (kind == NativeModelKind::Owned) {
        host.clear_place(model_field(payload, host.layout.owner_place));
        if (mode != ModelRebind::Storage) { rebind_children(payload, mode, host); }
    }
}

void translate_dataset(address value, address model, Translation context, TranslateHost host) on cpu
    requires nonzero(host.bind_value)
    requires nonzero(host.capture_root) requires nonzero(host.capture_length)
    requires nonzero(host.residency) requires nonzero(host.element_residency)
    requires nonzero(host.prefixes) requires nonzero(host.elements)
{
    bool has_model = model != address();
    address source = has_model ? model : value;
    address root = model_field(value, host.layout.data_root);
    address length = model_field(value, host.layout.data_length);
    host.bind_value(root, has_model ? model_field(source, host.layout.data_root) : address(), context.bindings);
    host.bind_value(length, has_model ? model_field(source, host.layout.data_length) : address(), context.bindings);
    host.capture_root(root);
    host.capture_length(length, root);
    address residency = model_field(value, host.layout.data_residency);
    address old_residency = model_field(source, host.layout.data_residency);
    if (context.element_residency != 0) { host.element_residency(residency, old_residency, context.bindings); }
    else { host.residency(residency, old_residency, context.bindings); }
    host.prefixes(model_field(value, host.layout.data_prefixes), model_field(source, host.layout.data_prefixes), context.bindings);
    if (has_model) {
        copy_bytes(model_field(value, host.layout.data_count), model_field(source, host.layout.data_count), host.layout.count_bytes);
    }
    host.elements(model_field(value, host.layout.data_elements),
        has_model ? model_field(source, host.layout.data_elements) : address(), context, address_of(host));
}

extern "C" void translate_model(address value, address model, Translation context, TranslateHost host) on cpu
    requires nonzero(host.payloads) requires nonzero(host.clear_payload)
    requires nonzero(host.bind_value)
    requires nonzero(host.capture_root) requires nonzero(host.capture_length)
    requires nonzero(host.residency) requires nonzero(host.element_residency)
    requires nonzero(host.prefixes) requires nonzero(host.elements)
{
    NativeModelKind kind = model_kind(value);
    bool has_model = model != address();
    if (kind == NativeModelKind::Unit || (has_model && model_kind(model) != kind)) { return; }
    address payload = model_payload(value);
    address source = has_model ? model_payload(model) : address();
    if (kind == NativeModelKind::Dataset) {
        translate_dataset(payload, source, context, host);
        return;
    }
    host.bind_value(model_scalar(payload, kind, host.layout),
        has_model ? model_scalar(source, kind, host.layout) : address(), context.bindings);
    if (kind != NativeModelKind::Owned) { return; }
    address payloads = model_field(payload, host.layout.owner_payloads);
    usize value_count = 0u64;
    address value_list = host.payloads(payloads, address_of(value_count));
    usize source_count = value_count;
    address source_list = value_list;
    if (has_model) {
        source_list = host.payloads(model_field(source, host.layout.owner_payloads), address_of(source_count));
    }
    usize count = min(value_count, source_count);
    usize index = 0u64;
    while (index < count) {
        address child = unsafe_position<address>(unsafe_address(address_bits(value_list) + index * size_of<address>()));
        if (child != address()) {
            address original = has_model
                ? unsafe_position<address>(unsafe_address(address_bits(source_list) + index * size_of<address>()))
                : address();
            if (!has_model || original != address()) { translate_model(child, original, context, host); }
            else { host.clear_payload(payloads, index); }
        }
        index += 1u64;
    }
}

bool public_type_name<const N:u32>(PublicParameter parameter,array<u8,N> pattern) on cpu {
    if(parameter.name_len!=u64(N)){return false;}
    u32 index=0;
    while(index<N){
        u8 byte=unsafe_position<u8>(unsafe_address(address_bits(parameter.name)+u64(index)));
        if(byte!=pattern[index]){return false;}
        index+=1;
    }
    return true;
}

void describe_public_inputs(address roots,u64 count,PublicProjectionHost host) on cpu
    requires nonzero(host.parameter) requires nonzero(host.component)
    requires nonzero(host.scalar) requires nonzero(host.input_dataset) {
    u64 first=0u64;
    u64 index=0u64;
    while(index<count){
        PublicParameter parameter=host.parameter(roots,index);
        if(address_bits(parameter.ty)==0u64){
            first+=2u64;
        }else{
            u64 component=0u64;
            while(component<parameter.components){
                host.scalar(host.descriptions,first+component,host.component(parameter.ty,component));
                component+=1u64;
            }
            if(parameter.dataset!=0
                || public_type_name(parameter,"__blink_borrowed_dataset")
                || public_type_name(parameter,"__blink_address_dataset")){
                host.input_dataset(host.descriptions,first,first+1u64);
            }
            first+=parameter.components;
        }
        index+=1u64;
    }
}

void project_public_value(address value,address normal,PublicProjectionPhase phase,PublicProjectionHost host) on cpu
    requires nonzero(host.registers) requires nonzero(host.component)
    requires nonzero(host.scalar) requires nonzero(host.value) {
    if(phase==PublicProjectionPhase::Normalize){
        host.value(normal,value);
        return;
    }
    PublicValueRegisters registers=host.registers(value);
    u64 index=0u64;
    while(index<registers.count && index<registers.components){
        u64 reg=unsafe_position<u64>(unsafe_address(address_bits(registers.data)+index*8u64));
        host.scalar(host.descriptions,reg,host.component(registers.ty,index));
        index+=1u64;
    }
}

void public_model(address model,address normal,PublicProjectionPhase phase,PublicProjectionHost host) on cpu
    requires nonzero(host.owned_model) requires nonzero(host.dataset_model)
    requires nonzero(host.payload) requires nonzero(host.value) requires nonzero(host.dataset)
    requires nonzero(host.registers) requires nonzero(host.component) requires nonzero(host.scalar)
    requires nonzero(host.residency) requires nonzero(host.prefixes) requires nonzero(host.condition) {
    let tag=unsafe_position<u32>(model);
    if (tag == 0) { return; }
    let payload=unsafe_position<ContractReturned>(model).payload;
    if (tag == 1) {
        project_public_value(payload,normal,phase,host);
        return;
    }
    let row=tag == 2 ? host.dataset_model(payload) : host.owned_model(payload);
    project_public_value(row.value,normal,phase,host);
    if (tag == 2) {
        project_public_value(row.length,normal,phase,host);
        if(phase==PublicProjectionPhase::Describe){
            host.dataset(host.descriptions,row.value,row.length);
        }else{
            host.residency(normal,row.residency);
        }
        public_elements(row.elements,normal,phase,host);
        if(phase==PublicProjectionPhase::Normalize){host.prefixes(normal,row.prefixes);}
        if(address_bits(row.stride)!=0u64){
            project_public_value(row.stride,normal,phase,host);
            project_public_value(row.offset,normal,phase,host);
        }
    }
    u64 index=0u64;
    while(index<row.payload_count){
        address child=host.payload(row.payloads,index);
        if(address_bits(child)!=0u64){public_model(child,normal,phase,host);}
        index+=1u64;
    }
}

void public_elements(address elements,address normal,PublicProjectionPhase phase,PublicProjectionHost host) on cpu
    requires nonzero(host.owned_model) requires nonzero(host.dataset_model)
    requires nonzero(host.payload) requires nonzero(host.value) requires nonzero(host.dataset)
    requires nonzero(host.registers) requires nonzero(host.component) requires nonzero(host.scalar)
    requires nonzero(host.residency) requires nonzero(host.prefixes) requires nonzero(host.condition) {
    let tag=unsafe_position<u32>(elements);
    let base=address_bits(elements);
    if (tag == 1) {
        public_model(unsafe_position<address>(unsafe_address(base+8u64)),normal,phase,host);
    } else if (tag == 2 || tag == 5) {
        if (phase==PublicProjectionPhase::Normalize) { host.condition(normal,unsafe_address(base+8u64)); }
    } else if (tag == 3) {
        public_elements(unsafe_position<address>(unsafe_address(base+8u64)),normal,phase,host);
        public_elements(unsafe_position<address>(unsafe_address(base+16u64)),normal,phase,host);
    } else if (tag == 4) {
        if (phase==PublicProjectionPhase::Normalize) { host.condition(normal,unsafe_position<address>(unsafe_address(base+8u64))); }
        public_elements(unsafe_position<address>(unsafe_address(base+16u64)),normal,phase,host);
        public_elements(unsafe_position<address>(unsafe_address(base+24u64)),normal,phase,host);
    }
}

void project_public_models(address roots,u64 parameters,u64 count,address normal,PublicProjectionHost host) on cpu
    requires nonzero(host.root) requires nonzero(host.owned_model) requires nonzero(host.dataset_model)
    requires nonzero(host.parameter) requires nonzero(host.input_dataset)
    requires nonzero(host.payload) requires nonzero(host.value) requires nonzero(host.dataset)
    requires nonzero(host.registers) requires nonzero(host.component) requires nonzero(host.scalar)
    requires nonzero(host.residency) requires nonzero(host.prefixes) requires nonzero(host.condition) {
    describe_public_inputs(roots,parameters,host);
    for(pass in 0..2){
        PublicProjectionPhase phase=pass==0 ? PublicProjectionPhase::Describe : PublicProjectionPhase::Normalize;
        u64 index=0u64;
        while(index<count){
            address model=host.root(roots,index);
            if(address_bits(model)!=0u64){public_model(model,normal,phase,host);}
            index+=1u64;
        }
    }
}

extern "C" void project_public_contract(address roots,u64 parameters,u64 count,address normal,
    PublicContractFields fields,PublicContractHost host) on cpu
    requires nonzero(host.models.root) requires nonzero(host.models.owned_model) requires nonzero(host.models.dataset_model)
    requires nonzero(host.models.payload) requires nonzero(host.models.value) requires nonzero(host.models.dataset)
    requires nonzero(host.models.parameter) requires nonzero(host.models.input_dataset) requires nonzero(host.models.registers)
    requires nonzero(host.models.component) requires nonzero(host.models.scalar)
    requires nonzero(host.models.residency) requires nonzero(host.models.prefixes) requires nonzero(host.models.condition)
    requires nonzero(host.initialization.project) requires nonzero(host.initialization.origin)
    requires nonzero(host.initialization.borrow) requires nonzero(host.initialization.condition)
    requires nonzero(host.residency) requires nonzero(host.accesses) requires nonzero(host.element_proof) {
    project_public_models(roots,parameters,count,normal,host.models);
    host.residency(normal,fields.residency);
    if(address_bits(fields.accesses)!=0u64){host.accesses(normal,fields.accesses);}
    normalize_public_initialization(fields.initialization,normal,host.initialization);
    if(address_bits(fields.elements.owner)!=0u64){visit_element_proofs(fields.elements,normal,host.element_proof);}
}

extern "C" void normalize_residency_value(address normal,address residency,ResidencyNormalizationHost host) on cpu
    requires nonzero(host.condition) requires nonzero(host.origins) {
    let tag = unsafe_position<u32>(residency);
    let base = address_bits(residency);
    if (tag == 1) {
        host.origins(normal,unsafe_address(base+8u64));
    } else if (tag == 2) {
        host.condition(normal,unsafe_position<address>(unsafe_address(base+8u64)));
        normalize_residency_value(normal,unsafe_position<address>(unsafe_address(base+16u64)),host);
        normalize_residency_value(normal,unsafe_position<address>(unsafe_address(base+24u64)),host);
    }
}

extern "C" void normalize_residency_arguments(address normal,address cursor,
    cfn<address,address> next,ResidencyNormalizationHost host) on cpu
    requires nonzero(next) requires nonzero(host.condition) requires nonzero(host.origins) {
    address value = next(cursor);
    while (value != address()) {
        normalize_residency_value(normal,value,host);
        value = next(cursor);
    }
}

void normalize_residency_model(address normal,ResidencyNormalizationModel model,ResidencyNormalizationHost host) on cpu
    requires nonzero(host.arguments) requires nonzero(host.bindings) {
    host.arguments(normal,model.arguments);
    host.bindings(normal,model.bindings);
}

extern "C" void normalize_residency_origins(address normal,address cursor,
    cfn<ResidencyNormalizationOrigin,address> next,cfn<void,address> publish,
    ResidencyNormalizationHost host) on cpu
    requires nonzero(next) requires nonzero(publish) requires nonzero(host.arguments) requires nonzero(host.bindings) {
    ResidencyNormalizationOrigin origin = next(cursor);
    while (origin.present != 0) {
        if (origin.model.arguments != address()) { normalize_residency_model(normal,origin.model,host); }
        publish(cursor);
        origin = next(cursor);
    }
}

extern "C" void normalize_residency_calls(address normal,address calls,u64 count,ResidencyCallLayout layout,
    cfn<void,address,address> clause,ResidencyNormalizationHost host) on cpu
    requires nonzero(clause) requires nonzero(host.arguments) requires nonzero(host.bindings) {
    u64 index = 0u64;
    while (index < count) {
        let call = address_bits(calls)+index*layout.stride;
        let arguments = unsafe_address(call+layout.arguments);
        let bindings = unsafe_address(call+layout.bindings);
        normalize_residency_model(normal,ResidencyNormalizationModel(arguments,bindings),host);
        clause(normal,unsafe_address(call+layout.path));
        index += 1u64;
    }
}

extern "C" CleanupInput prepare_cleanup_input(address context,u32 dataset,u32 owns,usize count,
    cfn<void,address,usize> emit_register) on cpu requires nonzero(emit_register)
{
    if (dataset != 0) { return CleanupInput::Dataset; }
    usize component = 0u64;
    while (component < count) {
        emit_register(context,component);
        component += 1u64;
    }
    return owns != 0 ? CleanupInput::Owned : CleanupInput::Value;
}
