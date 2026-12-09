module bootstrap.native_model;

address model_field(address value,usize offset) on cpu {
    return unsafe_address(address_bits(value)+offset);
}

NativeModelKind model_kind(address model) on cpu {
    return unsafe_position<NativeModelKind>(model);
}

address model_payload(address model) on cpu {
    return unsafe_position<ContractReturned>(model).payload;
}

address model_scalar(address payload,NativeModelKind kind,ModelLayout layout) on cpu {
    return kind==NativeModelKind::Owned ? model_field(payload,layout.owner_value) : payload;
}

void rebind_dataset(address payload,usize root_reg,usize length_reg,ModelRebind mode,RebindHost host) on cpu
    requires nonzero(host.set_register) requires nonzero(host.clear_place)
    requires nonzero(host.clear_initialization) requires nonzero(host.move_root)
    requires nonzero(host.capture_root) requires nonzero(host.capture_length) {
    let root=model_field(payload,host.layout.data_root);
    let length=model_field(payload,host.layout.data_length);
    host.set_register(model_field(length,host.layout.value_registers),length_reg);
    if(mode==ModelRebind::Moved){
        host.move_root(root,root_reg);
        host.clear_place(model_field(payload,host.layout.data_place));
        host.capture_length(length,root);
        return;
    }
    host.set_register(model_field(root,host.layout.value_registers),root_reg);
    if(mode==ModelRebind::Projected){
        host.clear_place(model_field(payload,host.layout.data_place));
        host.clear_initialization(model_field(payload,host.layout.data_initialization));
    }else{
        host.capture_root(root);
        host.capture_length(length,root);
    }
}

usize projected_register(TypePart part,address parent,address registers,usize index,RebindHost host) on cpu
    requires nonzero(host.component_count) requires nonzero(host.component) requires nonzero(host.register) {
    let word=part.offset+host.component(part.value,index).word;
    let count=host.component_count(parent);
    usize selected=0u64;
    while(selected<count){
        let component=host.component(parent,selected);
        if(component.word<=word && word<component.word+component.size){break;}
        selected+=1u64;
    }
    return host.register(registers,selected);
}

void rebind_children(address owner,ModelRebind mode,RebindHost host) on cpu
    requires nonzero(host.payloads.count) requires nonzero(host.payloads.child)
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child) requires nonzero(host.fields.part)
    requires nonzero(host.component_count) requires nonzero(host.component) requires nonzero(host.register)
    requires nonzero(host.clear_registers) requires nonzero(host.push_register) requires nonzero(host.set_register)
    requires nonzero(host.clear_place) requires nonzero(host.clear_initialization) requires nonzero(host.move_root)
    requires nonzero(host.capture_root) requires nonzero(host.capture_length) {
    let value=model_field(owner,host.layout.owner_value);
    let parent=model_field(value,host.layout.value_type);
    let shape=host.fields.types.inspect(parent);
    let registers=model_field(value,host.layout.value_registers);
    let payloads=model_field(owner,host.layout.owner_payloads);
    let count=host.payloads.count(payloads);
    usize index=0u64;
    while(index<count){
        let child=host.payloads.child(payloads,index);
        if(child!=address()){
            let kind=model_kind(child);
            if(kind!=NativeModelKind::Unit){
                let payload=model_payload(child);
                let part=shape.variants!=0u64
                    ? TypePart(host.fields.types.child(parent,Child::Variant,index),shape.alignment)
                    : host.fields.part(parent,index);
                if(kind==NativeModelKind::Dataset){
                    rebind_dataset(payload,projected_register(part,parent,registers,0u64,host),
                        projected_register(part,parent,registers,1u64,host),mode,host);
                }else{
                    let slot=model_field(model_scalar(payload,kind,host.layout),host.layout.value_registers);
                    host.clear_registers(slot);
                    if(kind==NativeModelKind::Owned){host.clear_place(model_field(payload,host.layout.owner_place));}
                    let fields=host.component_count(part.value);
                    usize field=0u64;
                    while(field<fields){
                        host.push_register(slot,projected_register(part,parent,registers,field,host));
                        field+=1u64;
                    }
                    if(kind==NativeModelKind::Owned){rebind_children(payload,mode,host);}
                }
            }
        }
        index+=1u64;
    }
}

extern "C" void rebind_model(address value,address registers,ModelRebind mode,RebindHost host) on cpu
    requires nonzero(host.payloads.count) requires nonzero(host.payloads.child)
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child) requires nonzero(host.fields.part)
    requires nonzero(host.component_count) requires nonzero(host.component) requires nonzero(host.register)
    requires nonzero(host.take_registers) requires nonzero(host.clear_registers) requires nonzero(host.push_register)
    requires nonzero(host.set_register) requires nonzero(host.clear_place) requires nonzero(host.clear_initialization)
    requires nonzero(host.move_root) requires nonzero(host.capture_root) requires nonzero(host.capture_length) {
    let kind=model_kind(value);
    if(kind==NativeModelKind::Unit){return;}
    let payload=model_payload(value);
    if(kind==NativeModelKind::Dataset){
        rebind_dataset(payload,host.register(registers,0u64),host.register(registers,1u64),mode,host);
        return;
    }
    host.take_registers(model_field(model_scalar(payload,kind,host.layout),host.layout.value_registers),registers);
    if(kind==NativeModelKind::Owned){
        host.clear_place(model_field(payload,host.layout.owner_place));
        if(mode!=ModelRebind::Storage){rebind_children(payload,mode,host);}
    }
}

void translate_value(address value,address model,Translation context,TranslateHost host) on cpu
    requires nonzero(host.bind_value) requires nonzero(host.finish_value) {
    let constant=host.bind_value(value,model,context.bindings);
    host.finish_value(value,constant==0 ? 1 : 0);
}

void translate_dataset(address value,address model,Translation context,TranslateHost host) on cpu
    requires nonzero(host.bind_value) requires nonzero(host.finish_value)
    requires nonzero(host.capture_root) requires nonzero(host.capture_length)
    requires nonzero(host.residency) requires nonzero(host.element_residency)
    requires nonzero(host.prefixes) requires nonzero(host.count) requires nonzero(host.elements) {
    let has_model=model!=address();
    let source=has_model ? model : value;
    let root=model_field(value,host.layout.data_root);
    let length=model_field(value,host.layout.data_length);
    translate_value(root,has_model ? model_field(source,host.layout.data_root) : address(),context,host);
    translate_value(length,has_model ? model_field(source,host.layout.data_length) : address(),context,host);
    host.capture_root(root);
    host.capture_length(length,root);
    let residency=model_field(value,host.layout.data_residency);
    let old_residency=model_field(source,host.layout.data_residency);
    if(context.element_residency!=0){host.element_residency(residency,old_residency,context.bindings);}
    else{host.residency(residency,old_residency,context.bindings);}
    host.prefixes(model_field(value,host.layout.data_prefixes),model_field(source,host.layout.data_prefixes),context.bindings);
    if(has_model){host.count(model_field(value,host.layout.data_count),model_field(source,host.layout.data_count));}
    host.elements(model_field(value,host.layout.data_elements),
        has_model ? model_field(source,host.layout.data_elements) : address(),context,address_of(host));
}

extern "C" void translate_model(address value,address model,Translation context,TranslateHost host) on cpu
    requires nonzero(host.payloads.count) requires nonzero(host.payloads.child) requires nonzero(host.payloads.clear)
    requires nonzero(host.bind_value) requires nonzero(host.finish_value)
    requires nonzero(host.capture_root) requires nonzero(host.capture_length)
    requires nonzero(host.residency) requires nonzero(host.element_residency)
    requires nonzero(host.prefixes) requires nonzero(host.count)
    requires nonzero(host.source_child) requires nonzero(host.elements) {
    let kind=model_kind(value);
    let has_model=model!=address();
    if(kind==NativeModelKind::Unit || (has_model && model_kind(model)!=kind)){return;}
    let payload=model_payload(value);
    let source=has_model ? model_payload(model) : address();
    if(kind==NativeModelKind::Dataset){
        translate_dataset(payload,source,context,host);
        return;
    }
    translate_value(model_scalar(payload,kind,host.layout),
        has_model ? model_scalar(source,kind,host.layout) : address(),context,host);
    if(kind!=NativeModelKind::Owned){return;}
    let payloads=model_field(payload,host.layout.owner_payloads);
    let models=has_model ? model_field(source,host.layout.owner_payloads) : payloads;
    let count=min(host.payloads.count(payloads),host.payloads.count(models));
    usize index=0u64;
    while(index<count){
        let child=host.payloads.child(payloads,index);
        if(child!=address()){
            let original=has_model ? host.source_child(models,index) : address();
            if(!has_model || original!=address()){translate_model(child,original,context,host);}
            else{host.payloads.clear(payloads,index);}
        }
        index+=1u64;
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
