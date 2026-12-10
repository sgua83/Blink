module bootstrap.generic_specialize;

address at(address data,u64 offset) on cpu { return unsafe_address(address_bits(data)+offset); }
T row<T>(StorageView storage,u64 offset) on cpu { return unsafe_position<T>(at(storage.nodes,offset)); }
u64 item(StorageView storage,Slice values,u64 index) on cpu { return row<u64>(storage,values.offset+index*8u64); }
SignatureNode child(SignatureNode parent,u64 offset) on cpu { return SignatureNode(parent.storage,offset); }
NameBytes text(StorageView storage,Text value) on cpu {
    return NameBytes(at(value.kind==0 ? storage.source : storage.text,value.range.start),value.range.end-value.range.start);
}
bool word4(NameBytes name,read array<u8,4> expected) on cpu {
    if(name.length!=4u64){return false;}
    for(index in 0..4){if(unsafe_position<u8>(at(name.bytes,u64(index)))!=expected[index]){return false;}}
    return true;
}
bool plain_void(SemanticInfo value) on cpu {return value.arguments==0u64&&value.flags==0&&word4(value.name,"void");}
bool is_shape(SemanticInfo value) on cpu {return address_bits(value.value)==0u64||(value.arguments==0u64&&(value.flags&7)==0);}
u64 smaller(u64 left,u64 right) on cpu {return left<right ? left : right;}
TypeInfo absent_type() on cpu {return TypeInfo(address(),NameBytes(address(),0u64),0u64,address(),0u64,0u64,0);}
SemanticInfo absent_semantic() on cpu {return SemanticInfo(address(),NameBytes(address(),0u64),0u64,0,0);}

extern "C" SpecializeCursor specialize_start(SignatureNode function,u64 actual_count,Optional<u64> explicit_count) on cpu {
    return SpecializeCursor(function,0,actual_count,explicit_count,0,0u64,0u64,0u64,
        NameBytes(address(),0u64),Optional<u32>(0,0),0,0,absent_semantic(),0u64,absent_type());
}

Need specialize_start_phase(inout SpecializeCursor cursor,FunctionNode declaration,address state) on cpu {
    NameBytes function_name=text(cursor.function.storage,declaration.name);
    if(declaration.types.count==0u64&&declaration.values.count==0u64&&cursor.explicit_count.present==0){
        return Need::Instantiate;
    }
    if(cursor.explicit_count.present!=0){
        if(cursor.explicit_count.value==declaration.types.count+declaration.values.count&&cursor.explicit_count.value!=0u64){
            cursor.explicit_types=1;cursor.first_value=declaration.types.count;
        }else if(cursor.explicit_count.value!=declaration.values.count||declaration.values.count==0u64){
            return record_failure(state,Problem::GenericArguments,function_name,address(),0,0);
        }
    }
    cursor.index=0u64;cursor.phase=1;
    return Need::Done;
}

Need specialize_type_param(inout SpecializeCursor cursor,FunctionNode declaration,address state,Host host,address context) on cpu
    requires nonzero(host.actual) requires nonzero(host.explicit_argument) requires nonzero(host.push_type) {
    if(cursor.phase==1){
        if(cursor.index==declaration.types.count){cursor.index=0u64;cursor.phase=6;return Need::Done;}
        TypeParameterNode parameter=row<TypeParameterNode>(cursor.function.storage,item(cursor.function.storage,declaration.types,cursor.index));
        cursor.name=text(cursor.function.storage,parameter.name);
        unsafe_position<WalkState>(state).has_type=0;
        if(cursor.explicit_types!=0){
            cursor.semantic=host.explicit_argument(context,cursor.index);
            if(address_bits(cursor.semantic.value)==0u64){return record_failure(state,Problem::TypePosition,cursor.name,address(),0,0);}
            if((cursor.semantic.flags&6)!=0){return record_failure(state,Problem::TypeWrapped,cursor.name,address(),0,0);}
            cursor.unit=plain_void(cursor.semantic) ? 1 : 0;
            unsafe_position<WalkState>(state).has_type=1;
            cursor.phase=2;return Need::ExplicitType;
        }
        cursor.position=0u64;cursor.phase=5;
        return Need::Done;
    }
    if(cursor.phase==2){
        cursor.phase=3;
        if((cursor.semantic.flags&1)!=0){return Need::ExplicitDataset;}
        return Need::Done;
    }
    if(cursor.phase==3){
        TypeParameterNode parameter=row<TypeParameterNode>(cursor.function.storage,item(cursor.function.storage,declaration.types,cursor.index));
        cursor.phase=4;cursor.scalar=1;
        if(parameter.family.present!=0){return Need::FamilyCurrent;}
        return Need::Done;
    }
    if(cursor.phase==4){
        if(cursor.scalar==0){return record_failure(state,Problem::ExplicitFamily,cursor.name,address(),0,0);}
        host.push_type(context);unsafe_position<WalkState>(state).has_type=0;cursor.index+=1u64;cursor.phase=1;
        return Need::Done;
    }
    if(cursor.position==smaller(declaration.params.count,cursor.actual_count)){
        if(unsafe_position<WalkState>(state).has_type==0){return record_failure(state,Problem::MissingType,cursor.name,address(),0,0);}
        host.push_type(context);unsafe_position<WalkState>(state).has_type=0;cursor.index+=1u64;cursor.phase=1;
        return Need::Done;
    }
    ParamNode formal=row<ParamNode>(cursor.function.storage,item(cursor.function.storage,declaration.params,cursor.position));
    SignatureNode source=child(cursor.function,formal.ty.offset);
    if(!type_mentions(source,cursor.name.bytes,cursor.name.length)){
        cursor.position+=1u64;
        return Need::Done;
    }
    ActualArgument actual=host.actual(context,cursor.position);
    if(actual.ready==0){return Need::SourceArgument;}
    cursor.position+=1u64;
    if(address_bits(actual.ty.value)==0u64){return record_failure(state,Problem::Resource,cursor.name,address(),0,0);}
    cursor.next=source.offset;cursor.next_actual=actual.ty;
    return Need::TypeChild;
}

Need specialize_value_param(inout SpecializeCursor cursor,FunctionNode declaration,address state,Host host,address context) on cpu
    requires nonzero(host.actual) requires nonzero(host.explicit_argument) {
    if(cursor.phase==6){
        if(cursor.index==declaration.values.count){return Need::Instantiate;}
        ValueParameterNode parameter=row<ValueParameterNode>(cursor.function.storage,item(cursor.function.storage,declaration.values,cursor.index));
        cursor.name=text(cursor.function.storage,parameter.name);cursor.inferred=Optional<u32>(0,0);
        if(cursor.explicit_count.present!=0){
            cursor.semantic=host.explicit_argument(context,cursor.first_value+cursor.index);
            if(!is_shape(cursor.semantic)){return record_failure(state,Problem::ConstShape,cursor.name,address(),0,0);}
            cursor.phase=7;return Need::ExplicitValue;
        }
        cursor.position=0u64;cursor.phase=8;
        return Need::Done;
    }
    if(cursor.phase==7){
        cursor.phase=9;
        return Need::Done;
    }
    if(cursor.phase==8){
        if(cursor.position==smaller(declaration.params.count,cursor.actual_count)){
            if(cursor.inferred.present==0){return record_failure(state,Problem::MissingValue,cursor.name,address(),0,0);}
            cursor.scalar=cursor.inferred.value;cursor.phase=9;return Need::Done;
        }
        ParamNode formal=row<ParamNode>(cursor.function.storage,item(cursor.function.storage,declaration.params,cursor.position));
        SignatureNode source=child(cursor.function,formal.ty.offset);
        ActualArgument actual=host.actual(context,cursor.position);
        if(actual.ready==0){return Need::SourceArgument;}
        cursor.position+=1u64;
        if(actual.count.present!=0&&!infer_const_count(source,cursor.name.bytes,cursor.name.length,actual.count.value,cursor.inferred)){
            return record_failure(state,Problem::RepeatCount,cursor.name,address(),0,0);
        }
        if(address_bits(actual.ty.value)!=0u64){
            cursor.next=source.offset;cursor.next_actual=actual.ty;
            return Need::ValueChild;
        }
        return Need::Done;
    }
    ValueParameterNode parameter=row<ValueParameterNode>(cursor.function.storage,item(cursor.function.storage,declaration.values,cursor.index));
    if(!accepts_const(cursor.function.storage.nodes,parameter.choices,cursor.scalar)){
        return record_failure(state,Problem::ValueDomain,cursor.name,address(),cursor.scalar,0);
    }
    push_value(state,cursor.scalar);cursor.index+=1u64;cursor.phase=6;
    return Need::Done;
}

extern "C" Need specialize_step(address root,address state,Host host,address context) on cpu
    requires nonzero(host.actual) requires nonzero(host.explicit_argument) requires nonzero(host.push_type) {
    SpecializeCursor cursor=unsafe_position<SpecializeCursor>(root);
    FunctionNode declaration=row<FunctionNode>(cursor.function.storage,cursor.function.offset);
    while(true){
        Need step=Need::Done;
        if(cursor.phase==0){
            step=specialize_start_phase(cursor,declaration,state);
        }else if(cursor.phase<6){
            step=specialize_type_param(cursor,declaration,state,host,context);
        }else{
            step=specialize_value_param(cursor,declaration,state,host,context);
        }
        if(step==Need::TypeChild||step==Need::ValueChild){
            let mode=step==Need::TypeChild ? MatchMode::Type : MatchMode::Value;
            push_match(state,match_start(mode,cursor.next,cursor.next_actual,cursor.index,cursor.name,
                cursor.inferred,mode==MatchMode::Type ? 1 : 0));
            unsafe_position<SpecializeCursor>(root)=cursor;
            return Need::Done;
        }
        if(step!=Need::Done){
            unsafe_position<SpecializeCursor>(root)=cursor;
            return step;
        }
    }
}
