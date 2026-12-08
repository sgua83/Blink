module bootstrap.native_model;

u64 projected_register(RegisterPart part,u64 index,RebindHost host) on cpu
    requires nonzero(host.component_count) requires nonzero(host.component) requires nonzero(host.register) {
    let word=part.offset+host.component(part.child_type,index).word;
    let count=host.component_count(part.parent_type);
    u64 selected=0u64;
    while(selected<count){
        let parent=host.component(part.parent_type,selected);
        if(parent.word<=word&&word<parent.word+parent.size){break;}
        selected+=1u64;
    }
    return host.register(part.parent_value,selected);
}

void rebind_children(address value,ModelView view,RebindHost host) on cpu
    requires nonzero(host.view) requires nonzero(host.child) requires nonzero(host.component_count)
    requires nonzero(host.component) requires nonzero(host.register)
    requires nonzero(host.reset) requires nonzero(host.append) requires nonzero(host.dataset) {
    u64 index=0u64;
    while(index<view.children){
        let part=host.child(value,index,view.variants);
        if(address_bits(part.child)!=0u64){
            let child=host.view(part.child);
            if(child.kind==Kind::Data){
                host.dataset(part.child,projected_register(part,0u64,host),projected_register(part,1u64,host));
            }else if(child.kind!=Kind::Unit){
                host.reset(part.child);
                let count=host.component_count(part.child_type);
                u64 field=0u64;
                while(field<count){
                    host.append(part.child,projected_register(part,field,host));
                    field+=1u64;
                }
                if(child.kind==Kind::Owned){rebind_children(part.child,child,host);}
            }
        }
        index+=1u64;
    }
}

extern "C" void rebind_model(address value,address registers,u32 deep,RebindHost host) on cpu
    requires nonzero(host.view) requires nonzero(host.child) requires nonzero(host.component_count)
    requires nonzero(host.component) requires nonzero(host.register)
    requires nonzero(host.root) requires nonzero(host.reset) requires nonzero(host.append)
    requires nonzero(host.input) requires nonzero(host.dataset) {
    let view=host.view(value);
    if(view.kind==Kind::Data){
        host.dataset(value,host.input(registers,0u64),host.input(registers,1u64));
    }else if(view.kind!=Kind::Unit){
        host.root(value,registers);
        if(deep!=0&&view.kind==Kind::Owned){rebind_children(value,view,host);}
    }
}

void translate_value(Values values,Translation context,TranslateHost host) on cpu
    requires nonzero(host.bind_value) requires nonzero(host.finish_value) {
    let known=host.bind_value(values,context)==0 ? 1 : 0;
    host.finish_value(values.value,known);
}

extern "C" void translate_model(address value,address model,Translation context,TranslateHost host) on cpu
    requires nonzero(host.view) requires nonzero(host.values)
    requires nonzero(host.bind_value) requires nonzero(host.finish_value)
    requires nonzero(host.dataset) requires nonzero(host.children) requires nonzero(host.clear) {
    let current=host.view(value);
    let has_model=address_bits(model)!=0u64;
    let source=has_model ? host.view(model) : current;
    if(current.kind==Kind::Unit||current.kind!=source.kind){return;}
    if(current.kind==Kind::Data){
        translate_value(host.values(value,model,ValuePart::DatasetRoot),context,host);
        translate_value(host.values(value,model,ValuePart::DatasetLength),context,host);
        host.dataset(value,model,context,DatasetPart::OutputProofs);
        host.dataset(value,model,context,DatasetPart::Residency);
        host.dataset(value,model,context,DatasetPart::Prefixes);
        if(has_model){host.dataset(value,model,context,DatasetPart::Count);}
        host.dataset(value,model,context,DatasetPart::Elements);
        return;
    }

    translate_value(host.values(value,model,ValuePart::Scalar),context,host);
    if(current.kind!=Kind::Owned){return;}
    let count=min(current.children,source.children);
    u64 index=0u64;
    while(index<count){
        let pair=host.children(value,model,index);
        if(address_bits(pair.value)!=0u64){
            if(!has_model||address_bits(pair.model)!=0u64){
                translate_model(pair.value,pair.model,context,host);
            }else{host.clear(value,index);}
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
    requires nonzero(host.owned_model) requires nonzero(host.dataset_model) requires nonzero(host.elements)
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
    requires nonzero(host.owned_model) requires nonzero(host.dataset_model) requires nonzero(host.elements)
    requires nonzero(host.payload) requires nonzero(host.value) requires nonzero(host.dataset)
    requires nonzero(host.registers) requires nonzero(host.component) requires nonzero(host.scalar)
    requires nonzero(host.residency) requires nonzero(host.prefixes) requires nonzero(host.condition) {
    PublicContractElements row=host.elements(elements);
    if(address_bits(row.value)!=0u64){public_model(row.value,normal,phase,host);}
    if(phase==PublicProjectionPhase::Normalize && address_bits(row.condition)!=0u64){
        host.condition(normal,row.condition);
    }
    if(address_bits(row.left)!=0u64){
        public_elements(row.left,normal,phase,host);
        public_elements(row.right,normal,phase,host);
    }
}

void project_public_models(address roots,u64 parameters,u64 count,address normal,PublicProjectionHost host) on cpu
    requires nonzero(host.root) requires nonzero(host.owned_model) requires nonzero(host.dataset_model)
    requires nonzero(host.elements)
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
    requires nonzero(host.models.elements)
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
    requires nonzero(host.project) requires nonzero(host.condition) requires nonzero(host.origins) {
    let node = host.project(residency);
    if (node.condition != address()) {
        host.condition(normal,node.condition);
        normalize_residency_value(normal,node.yes,host);
        normalize_residency_value(normal,node.no,host);
    } else if (node.origins != address()) {
        host.origins(normal,node.origins);
    }
}

extern "C" void normalize_residency_arguments(address normal,address cursor,
    cfn<address,address> next,ResidencyNormalizationHost host) on cpu
    requires nonzero(next) requires nonzero(host.project) requires nonzero(host.condition) requires nonzero(host.origins) {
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
