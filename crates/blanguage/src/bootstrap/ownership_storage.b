module bootstrap.ownership_storage;
import blink.windows.native_rows;

extern "C" Cursor start() on cpu {return Cursor(0,0u64);}
extern "C" Layout dataset_layout(u32 root_size,u32 root_align,u32 length_size,u32 length_align) on cpu {
    u32 alignment=root_align>length_align ? root_align : length_align;
    return Layout(root_size,alignment,(root_size+length_size+alignment-1)&(0-alignment));
}
extern "C" Step<UnpackNeed> unpack_step(Cursor state,UnpackFacts facts) on cpu {
    Cursor cursor=state;
    if(cursor.phase==0){
        if(facts.owns==0){return Step<UnpackNeed>(cursor,UnpackNeed::Value);}
        cursor.phase=1;return Step<UnpackNeed>(cursor,UnpackNeed::Clone);
    }
    if(cursor.phase==1){cursor.phase=2;return Step<UnpackNeed>(cursor,UnpackNeed::Inspect);}
    if(cursor.phase==2){
        if(facts.kind==Kind::Unit){return Step<UnpackNeed>(cursor,UnpackNeed::Complete);}
        if(facts.kind==Kind::Value){cursor.phase=9;return Step<UnpackNeed>(cursor,UnpackNeed::ValueRegs);}
        if(facts.kind==Kind::Owned){cursor.phase=8;return Step<UnpackNeed>(cursor,UnpackNeed::Owned);}
        cursor.phase=3;return Step<UnpackNeed>(cursor,UnpackNeed::Root);
    }
    if(cursor.phase==3){cursor.phase=4;return Step<UnpackNeed>(cursor,UnpackNeed::Length);}
    if(cursor.phase==4){
        cursor.phase=8;
        if(facts.count!=0){return Step<UnpackNeed>(cursor,UnpackNeed::Count);}
    }
    if(cursor.phase==8&&facts.place!=0){
        cursor.phase=9;return Step<UnpackNeed>(cursor,UnpackNeed::Place);
    }
    return Step<UnpackNeed>(cursor,UnpackNeed::Complete);
}

extern "C" Step<TemplateNeed> template_step(Cursor state,TemplateFacts facts) on cpu {
    Cursor cursor=state;
    if(cursor.phase==0){
        if(facts.dataset!=0){cursor.phase=2;return Step<TemplateNeed>(cursor,TemplateNeed::Element);}
        cursor.phase=1;return Step<TemplateNeed>(cursor,TemplateNeed::Retain);
    }
    if(cursor.phase==1){
        if(facts.owns==0){
            if(facts.void_type!=0){return Step<TemplateNeed>(cursor,TemplateNeed::Unit);}
            return Step<TemplateNeed>(cursor,TemplateNeed::Value);
        }
        if(facts.variant!=0){cursor.phase=10;return Step<TemplateNeed>(cursor,TemplateNeed::VariantSlots);}
        cursor.phase=20;
    }
    if(cursor.phase==2){cursor.phase=3;return Step<TemplateNeed>(cursor,TemplateNeed::Handle);}
    if(cursor.phase==3){cursor.phase=4;return Step<TemplateNeed>(cursor,TemplateNeed::Length);}
    if(cursor.phase==4){
        cursor.phase=5;
        return Step<TemplateNeed>(cursor,facts.count!=0 ? TemplateNeed::FixedLength : TemplateNeed::LengthProof);
    }
    if(cursor.phase==5){
        return Step<TemplateNeed>(cursor,facts.available!=0 ? TemplateNeed::DataOwned : TemplateNeed::DataMoved);
    }
    if(cursor.phase==10){
        if(facts.available==0){return Step<TemplateNeed>(cursor,TemplateNeed::VariantMoved);}
        cursor.index=0u64;
        cursor.phase=11;
    }
    if(cursor.phase==14){cursor.index+=1u64;cursor.phase=11;}
    if(cursor.phase==11){
        if(cursor.index>=facts.variants){return Step<TemplateNeed>(cursor,TemplateNeed::VariantOwned);}
        cursor.phase=12;return Step<TemplateNeed>(cursor,TemplateNeed::VariantField);
    }
    if(cursor.phase==12){cursor.phase=13;return Step<TemplateNeed>(cursor,TemplateNeed::Recurse);}
    if(cursor.phase==13){cursor.phase=14;return Step<TemplateNeed>(cursor,TemplateNeed::VariantStore);}
    if(cursor.phase==24){cursor.index+=1u64;cursor.phase=20;}
    if(cursor.phase==20){
        if(cursor.index>=facts.fields){
            bool moved=(facts.cleanup!=0||facts.task!=0)&&facts.available==0;
            return Step<TemplateNeed>(cursor,moved ? TemplateNeed::AggregateMoved : TemplateNeed::AggregateOwned);
        }
        cursor.phase=21;return Step<TemplateNeed>(cursor,TemplateNeed::InspectField);
    }
    if(cursor.phase==21){
        if(facts.child_owns!=0){cursor.phase=22;return Step<TemplateNeed>(cursor,TemplateNeed::Field);}
        cursor.phase=24;return Step<TemplateNeed>(cursor,TemplateNeed::AggregateEmpty);
    }
    if(cursor.phase==22){cursor.phase=23;return Step<TemplateNeed>(cursor,TemplateNeed::Recurse);}
    cursor.phase=24;
    return Step<TemplateNeed>(cursor,TemplateNeed::AggregateStore);
}

extern "C" Step<ConstructNeed> construct_step(Cursor state,ConstructFacts facts) on cpu {
    Cursor cursor=state;
    if(cursor.phase==0){
        if(facts.variant!=0){return Step<ConstructNeed>(cursor,ConstructNeed::Variant);}
        if(facts.cpu==0||facts.application==0){return Step<ConstructNeed>(cursor,ConstructNeed::Target);}
        if(facts.arguments!=facts.fields&&!(facts.array!=0&&facts.arguments==1u64)){
            return Step<ConstructNeed>(cursor,ConstructNeed::Count);
        }
        cursor.phase=1;
    }
    if(cursor.phase==7){cursor.index+=1u64;cursor.phase=1;}
    if(cursor.phase==1){
        if(cursor.index>=facts.arguments){cursor.phase=20;return Step<ConstructNeed>(cursor,ConstructNeed::Finish);}
        cursor.phase=2;return Step<ConstructNeed>(cursor,ConstructNeed::Evaluate);
    }
    if(cursor.phase==2){
        if(facts.continues==0){
            cursor.index=0u64;
            cursor.phase=90;
        }else{
            if(facts.present==0){return Step<ConstructNeed>(cursor,ConstructNeed::Missing);}
            if(facts.array!=0&&facts.arguments==1u64){
                cursor.phase=3;return Step<ConstructNeed>(cursor,ConstructNeed::InspectArray);
            }
            cursor.phase=4;
        }
    }
    if(cursor.phase==3){
        if(facts.same_array!=0){return Step<ConstructNeed>(cursor,ConstructNeed::ReturnItem);}
        if(facts.fields!=1u64){return Step<ConstructNeed>(cursor,ConstructNeed::Copy);}
        cursor.phase=4;
    }
    if(cursor.phase==4){cursor.phase=5;return Step<ConstructNeed>(cursor,ConstructNeed::Check);}
    if(cursor.phase==5){cursor.phase=6;return Step<ConstructNeed>(cursor,ConstructNeed::InspectHold);}
    if(cursor.phase==6){
        cursor.phase=7;
        bool hold=facts.kind==Kind::Data||facts.kind==Kind::Owned||(facts.kind==Kind::Value&&facts.borrows!=0);
        return Step<ConstructNeed>(cursor,hold ? ConstructNeed::Hold : ConstructNeed::Store);
    }
    if(cursor.phase==20){cursor.index=0u64;cursor.phase=21;}
    if(cursor.phase==26){cursor.index+=1u64;cursor.phase=21;}
    if(cursor.phase==21){
        if(cursor.index>=facts.arguments){return Step<ConstructNeed>(cursor,ConstructNeed::Pack);}
        cursor.phase=22;return Step<ConstructNeed>(cursor,ConstructNeed::Take);
    }
    if(cursor.phase==22){
        cursor.phase=23;
        if(facts.held!=0){return Step<ConstructNeed>(cursor,ConstructNeed::Unhold);}
    }
    if(cursor.phase==23){cursor.phase=24;return Step<ConstructNeed>(cursor,ConstructNeed::InspectItem);}
    if(cursor.phase==24){
        cursor.phase=25;
        bool plain_value=facts.kind==Kind::Value&&facts.field_owns==0;
        return Step<ConstructNeed>(cursor,plain_value ? ConstructNeed::MoveValue : ConstructNeed::Storage);
    }
    if(cursor.phase==25){
        cursor.phase=26;
        return Step<ConstructNeed>(cursor,facts.field_owns!=0 ? ConstructNeed::Payload : ConstructNeed::EmptyPayload);
    }
    if(cursor.phase==91&&facts.held!=0){
        cursor.phase=92;return Step<ConstructNeed>(cursor,ConstructNeed::AbandonRemove);
    }
    if(cursor.phase!=90){cursor.index+=1u64;}
    if(cursor.index>=facts.prepared){return Step<ConstructNeed>(cursor,ConstructNeed::Empty);}
    cursor.phase=91;
    return Step<ConstructNeed>(cursor,ConstructNeed::AbandonInspect);
}
u32 component_scalar_at(PackedValueLayout layout, usize index) on cpu {
    return u32(unsafe_position<u8>(unsafe_address(address_bits(layout.fields) + index * layout.stride + layout.scalar_offset)));
}
u32 component_word_at(PackedValueLayout layout, usize index) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(layout.fields) + index * layout.stride + layout.offset_offset));
}
u32 scalar_bytes(u32 scalar) on cpu {
    if(scalar<=3){return 4;}
    if(scalar<=6){return 8;}
    if(scalar<=8){return 1;}
    return 2;
}
extern "C" void variant_projection(address root,address child,u32 offset,address output,cfn<void,address,address,u64> proof,cfn<void,address,u64,u64> forget,TypeHost types) on cpu
    requires nonzero(proof) requires nonzero(forget) requires nonzero(types.inspect) {
    PackedValueLayout child_layout=types.inspect(child).components;
    u64 count=child_layout.count;
    if(count==0u64){u64 empty=0u64;proof(output,address_of(empty),0u64);return;}
    PackedValueLayout root_layout=types.inspect(root).components;
    address indices=alloc_bytes(count*size_of<u64>());
    u64 i=0u64;
    while(i<count){
        u32 word=offset+component_word_at(child_layout,i);u64 source=0u64;
        u32 actual_word=component_word_at(root_layout,source);
        u32 actual_size=scalar_bytes(component_scalar_at(root_layout,source));
        while(!(actual_word<=word&&word<actual_word+actual_size)){
            source+=1u64;
            actual_word=component_word_at(root_layout,source);
            actual_size=scalar_bytes(component_scalar_at(root_layout,source));
        }
        unsafe_position<u64>(unsafe_address(address_bits(indices)+i*size_of<u64>()))=source;
        i+=1u64;
    }
    proof(output,indices,count);i=0u64;
    while(i<count){
        u64 selected=unsafe_position<u64>(unsafe_address(address_bits(indices)+i*size_of<u64>()));
        u32 wanted_scalar=component_scalar_at(child_layout,i);
        u32 wanted_word=component_word_at(child_layout,i);
        u32 actual_scalar=component_scalar_at(root_layout,selected);
        u32 actual_word=component_word_at(root_layout,selected);
        if(wanted_scalar!=actual_scalar||wanted_word!=actual_word-offset){forget(output,i,count);}
        i+=1u64;
    }
    free_bytes(indices);
}
