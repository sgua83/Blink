module bootstrap.native_model;
extern "C" Cursor start() on cpu {return Cursor(0,0u64);}
extern "C" Step<RebindNeed> rebind_step(Cursor state,RebindFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){
  if(facts.kind==Kind::Unit){return Step<RebindNeed>(c,RebindNeed::Complete);}
  if(facts.kind==Kind::Data){c.phase=1;return Step<RebindNeed>(c,RebindNeed::Root);}
  if(facts.kind==Kind::Value){c.phase=9;return Step<RebindNeed>(c,RebindNeed::Value);}
  c.phase=3;return Step<RebindNeed>(c,RebindNeed::Owned);
 }
 if(c.phase==1){c.phase=2;return Step<RebindNeed>(c,RebindNeed::Length);}
 if(c.phase==2){c.phase=9;return Step<RebindNeed>(c,RebindNeed::DataPlace);}
 if(c.phase==3){c.phase=4;return Step<RebindNeed>(c,RebindNeed::OwnedPlace);}
 if(c.phase==4){if(c.index<facts.payloads){c.phase=5;return Step<RebindNeed>(c,RebindNeed::Inspect);}return Step<RebindNeed>(c,RebindNeed::Complete);}
 if(c.phase==5){
  c.phase=6;
  if(facts.present==0){return Step<RebindNeed>(c,RebindNeed::Next);}
  if(facts.variant!=0){return Step<RebindNeed>(c,RebindNeed::Variant);}
  return Step<RebindNeed>(c,RebindNeed::Aggregate);
 }
 if(c.phase==6){c.index+=1u64;c.phase=4;return Step<RebindNeed>(c,RebindNeed::Next);}
 return Step<RebindNeed>(c,RebindNeed::Complete);
}
extern "C" Step<ValueNeed> value_step(Cursor state,u32 constant) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;return Step<ValueNeed>(c,ValueNeed::Proof);}
 if(c.phase==1){c.phase=2;return Step<ValueNeed>(c,ValueNeed::Constant);}
 if(c.phase==2){if(constant==0){c.phase=3;return Step<ValueNeed>(c,ValueNeed::Known);}c.phase=4;return Step<ValueNeed>(c,ValueNeed::Uniform);}
 if(c.phase==3){c.phase=4;return Step<ValueNeed>(c,ValueNeed::Uniform);}
 return Step<ValueNeed>(c,ValueNeed::Complete);
}
extern "C" Step<TranslateNeed> translate_step(Cursor state,TranslateFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){
  if(facts.kind!=facts.model||facts.kind==Kind::Unit){return Step<TranslateNeed>(c,TranslateNeed::Complete);}
  if(facts.kind==Kind::Data){c.phase=10;return Step<TranslateNeed>(c,TranslateNeed::Root);}
  if(facts.kind==Kind::Value){c.phase=99;return Step<TranslateNeed>(c,TranslateNeed::Scalar);}
  c.phase=1;return Step<TranslateNeed>(c,TranslateNeed::Scalar);
 }
 if(c.phase==1){if(c.index<facts.payloads&&c.index<facts.model_payloads){c.phase=2;return Step<TranslateNeed>(c,TranslateNeed::Inspect);}return Step<TranslateNeed>(c,TranslateNeed::Complete);}
 if(c.phase==2){c.phase=3;if(facts.present!=0&&facts.model_present!=0){return Step<TranslateNeed>(c,TranslateNeed::Payload);}return Step<TranslateNeed>(c,TranslateNeed::Clear);}
 if(c.phase==3){c.index+=1u64;c.phase=1;return Step<TranslateNeed>(c,TranslateNeed::Next);}
 if(c.phase==10){c.phase=11;return Step<TranslateNeed>(c,TranslateNeed::Length);}
 if(c.phase==11){c.phase=12;return Step<TranslateNeed>(c,TranslateNeed::RootProof);}
 if(c.phase==12){c.phase=13;return Step<TranslateNeed>(c,TranslateNeed::LengthProof);}
 if(c.phase==13){c.phase=14;return Step<TranslateNeed>(c,TranslateNeed::Residency);}
 if(c.phase==14){c.phase=15;return Step<TranslateNeed>(c,TranslateNeed::Prefixes);}
 if(c.phase==15){c.phase=16;return Step<TranslateNeed>(c,TranslateNeed::Count);}
 if(c.phase==16){c.phase=99;return Step<TranslateNeed>(c,TranslateNeed::Elements);}
 return Step<TranslateNeed>(c,TranslateNeed::Complete);
}
extern "C" void project(address parent,address child,address value,u32 offset,address output,ProjectionHost host) on cpu
 requires nonzero(host.count) requires nonzero(host.component) requires nonzero(host.reg) requires nonzero(host.append) {
 u64 count=host.count(child);u64 parents=host.count(parent);
 u64 index=0u64;
 while(index<count){
  Component field=host.component(child,index);u32 word=offset+field.word;u64 selected=0u64;bool found=false;
  while(selected<parents&&!found){
   Component part=host.component(parent,selected);
   if(part.word<=word&&word<part.word+part.size){found=true;}
   else{selected+=1u64;}
  }
  host.append(output,host.reg(value,selected));index+=1u64;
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
    requires nonzero(host.model) requires nonzero(host.elements)
    requires nonzero(host.payload) requires nonzero(host.value) requires nonzero(host.dataset)
    requires nonzero(host.registers) requires nonzero(host.component) requires nonzero(host.scalar)
    requires nonzero(host.residency) requires nonzero(host.prefixes) requires nonzero(host.condition) {
    PublicContractModel row=host.model(model);
    if(address_bits(row.value)!=0u64){project_public_value(row.value,normal,phase,host);}
    if(address_bits(row.length)!=0u64){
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
    requires nonzero(host.model) requires nonzero(host.elements)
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

extern "C" void project_public_models(address roots,u64 parameters,u64 count,address normal,PublicProjectionHost host) on cpu
    requires nonzero(host.root) requires nonzero(host.model) requires nonzero(host.elements)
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
