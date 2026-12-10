module bootstrap.generic_match;
import blink.windows.native_rows;

address at(address data,u64 offset) on cpu { return unsafe_address(address_bits(data)+offset); }
T row<T>(StorageView storage,u64 offset) on cpu { return unsafe_position<T>(at(storage.nodes,offset)); }
u64 item(StorageView storage,Slice values,u64 index) on cpu { return row<u64>(storage,values.offset+index*8u64); }
SignatureNode child(SignatureNode parent,u64 offset) on cpu { return SignatureNode(parent.storage,offset); }
NameBytes text(StorageView storage,Text value) on cpu {
    return NameBytes(at(value.kind==0 ? storage.source : storage.text,value.range.start),value.range.end-value.range.start);
}
bool same(NameBytes left,NameBytes right) on cpu {
    if(left.length!=right.length){return false;}
    u64 index=0u64;
    while(index<left.length){
        if(unsafe_position<u8>(at(left.bytes,index))!=unsafe_position<u8>(at(right.bytes,index))){return false;}
        index+=1u64;
    }
    return true;
}
bool word<const N:u32 in {3,4,5,6}>(NameBytes name,read array<u8,N> expected) on cpu {
    if(name.length!=u64(N)){return false;}
    for(index in 0..N){if(unsafe_position<u8>(at(name.bytes,u64(index)))!=expected[index]){return false;}}
    return true;
}
bool plain_void(SemanticInfo value) on cpu {return value.arguments==0u64&&value.flags==0&&word(value.name,"void");}
u64 smaller(u64 left,u64 right) on cpu {return left<right ? left : right;}
TypeInfo absent_type() on cpu {return TypeInfo(address(),NameBytes(address(),0u64),0u64,address(),0u64,0u64,0);}
SemanticInfo absent_semantic() on cpu {return SemanticInfo(address(),NameBytes(address(),0u64),0u64,0,0);}
CursorBuffer empty_buffer() on cpu {return CursorBuffer(address(),0u64,0u64);}
Failure no_failure() on cpu {return Failure(Problem::GenericArguments,NameBytes(address(),0u64),address(),0,0);}
Need child_need(MatchMode mode) on cpu {return mode==MatchMode::Type ? Need::TypeChild : Need::ValueChild;}

extern "C" Need record_failure(address state,Problem problem,NameBytes name,address actual,u32 first,u32 second) on cpu {
    unsafe_position<WalkState>(state).failure=Failure(problem,name,actual,first,second);
    return Need::Failed;
}

extern "C" void push_match(address state,MatchCursor cursor) on cpu {
    CursorBuffer buffer=unsafe_position<WalkState>(state).matches;
    Rows rows=Rows(buffer.data,buffer.count,buffer.capacity);
    if(!reserve_one(rows,size_of<MatchCursor>())){abort_memory();}
    unsafe_position<MatchCursor>(at(rows.data,rows.count*size_of<MatchCursor>()))=cursor;
    rows.count+=1u64;
    unsafe_position<WalkState>(state).matches=CursorBuffer(rows.data,rows.count,rows.capacity);
}

extern "C" void push_value(address state,u32 value) on cpu {
    CursorBuffer buffer=unsafe_position<WalkState>(state).values;
    Rows rows=Rows(buffer.data,buffer.count,buffer.capacity);
    if(!reserve_one(rows,size_of<u32>())){abort_memory();}
    unsafe_position<u32>(at(rows.data,rows.count*size_of<u32>()))=value;
    rows.count+=1u64;
    unsafe_position<WalkState>(state).values=CursorBuffer(rows.data,rows.count,rows.capacity);
}

struct ChildNameSource { address ty; cfn<TypeInfo,address,u64> child; };
extern "C" NameBytes child_type_name(address context,u64 index) on cpu {
    ChildNameSource source=unsafe_position<ChildNameSource>(context);
    cfn<TypeInfo,address,u64> read_child=source.child;
    if(read_child==cfn<TypeInfo,address,u64>()){return NameBytes(address(),0u64);}
    return read_child(source.ty,index).name;
}

extern "C" WalkState walk_state_start() on cpu {
    return WalkState(empty_buffer(),empty_buffer(),no_failure(),0);
}
extern "C" void walk_state_drop(address state) on cpu {
    free_bytes(unsafe_position<WalkState>(state).matches.data);
    free_bytes(unsafe_position<WalkState>(state).values.data);
    unsafe_position<WalkState>(state).matches=empty_buffer();
    unsafe_position<WalkState>(state).values=empty_buffer();
}

extern "C" MatchCursor match_start(MatchMode mode,u64 offset,TypeInfo actual,
    u64 index,NameBytes name,Optional<u32> inferred,u32 known) on cpu {
    return MatchCursor(mode,0,offset,actual,name,index,0u64,
        inferred,0,0,known,0u64,absent_type(),absent_semantic(),0);
}

Need match_array_head(inout MatchCursor cursor,SignatureNode syntax,TypeNode source,address state,Host host) on cpu
    requires nonzero(host.element) {
    if((cursor.actual.flags&4)==0){
        return record_failure(state,cursor.mode==MatchMode::Type ? Problem::ArrayType : Problem::ArrayValue,cursor.name,address(),0,0);
    }
    if(cursor.mode==MatchMode::Type&&source.arguments.count==0u64){
        return record_failure(state,Problem::ArrayElement,cursor.name,address(),0,0);
    }
    if(cursor.mode==MatchMode::Value&&source.arguments.count!=2u64){
        return record_failure(state,Problem::ArrayArity,cursor.name,address(),0,0);
    }
    ArgumentNode argument=row<ArgumentNode>(syntax.storage,item(syntax.storage,source.arguments,0u64));
    bool descend=false;
    match(argument){
        ArgumentNode::Type(value){cursor.next=value.offset;descend=true;}
        ArgumentNode::Value(value){
            if(cursor.mode==MatchMode::Type){return record_failure(state,Problem::ArrayElement,cursor.name,address(),0,0);}
        }
    }
    if(cursor.mode==MatchMode::Type&&source.arguments.count!=2u64){
        return record_failure(state,Problem::ArrayArity,cursor.name,address(),0,0);
    }
    cursor.phase=cursor.mode==MatchMode::Type ? 9 : 6;
    if(descend){
        cursor.next_actual=host.element(cursor.actual.value);cursor.next_known=0;
        return child_need(cursor.mode);
    }
    return Need::Done;
}

Need match_record_head(inout MatchCursor cursor,TypeNode source,NameBytes source_name,address state,Host host,address context,RecordNames names) on cpu
    requires nonzero(host.child) requires nonzero(host.track_record_name) requires nonzero(names.directory.visible) {
    if(names.tracking!=0){host.track_record_name(context,source_name);}
    let resolved=bootstrap.declarations::resolve_imports(names.directory.catalog,source_name,names.module_name,
        names.imports,names.directory.visible);
    if(resolved.count!=1u64){
        return record_failure(state,cursor.mode==MatchMode::Type ? Problem::UnknownRecordType : Problem::UnknownRecordValue,
            source_name,address(),0,0);
    }
    ChildNameSource child_names=ChildNameSource(cursor.actual.value,host.child);
    InstanceName name=InstanceName(resolved.name,address_of(child_names),c_function(child_type_name),
        cursor.actual.arguments,cursor.actual.values,cursor.actual.value_count);
    if(source.arguments.count!=cursor.actual.arguments+cursor.actual.value_count||!matches_key(name,cursor.actual.name)){
        if(cursor.mode==MatchMode::Type){
            return record_failure(state,Problem::RecordType,source_name,cursor.actual.value,0,0);
        }
        return record_failure(state,Problem::RecordValue,cursor.name,address(),0,0);
    }
    cursor.position=0u64;cursor.phase=8;
    return Need::Done;
}

Need match_head_phase(inout MatchCursor cursor,SignatureNode function,SignatureNode syntax,TypeNode source,
    address state,Host host,address context,RecordNames names) on cpu
    requires nonzero(host.child) requires nonzero(host.element) requires nonzero(host.view)
    requires nonzero(host.track_record_name) requires nonzero(names.directory.visible) {
    if(source.view!=0){
        if((cursor.actual.flags&2)==0){
            if(cursor.mode==MatchMode::Value){cursor.phase=9;return Need::Done;}
            return record_failure(state,Problem::ViewExpected,cursor.name,address(),0,0);
        }
        cursor.actual=host.view(cursor.actual.value);
    }
    if(cursor.mode==MatchMode::Value&&source.arguments.count==0u64){cursor.phase=9;return Need::Done;}
    NameBytes source_name=text(syntax.storage,source.name);
    if(cursor.mode==MatchMode::Type&&same(source_name,cursor.name)){
        if(source.arguments.count!=0u64){return record_failure(state,Problem::TypeParameterArguments,cursor.name,address(),0,0);}
        FunctionNode declaration=row<FunctionNode>(syntax.storage,function.offset);
        TypeParameterNode parameter=row<TypeParameterNode>(syntax.storage,item(syntax.storage,declaration.types,cursor.index));
        cursor.phase=2;cursor.scalar=1;
        if(parameter.family.present!=0){return Need::FamilyActual;}
        return Need::Done;
    }
    if(word(source_name,"cfn")){
        if((cursor.actual.flags&16)==0){
            return record_failure(state,cursor.mode==MatchMode::Type ? Problem::CfnType : Problem::CfnValue,cursor.name,address(),0,0);
        }
        if(source.arguments.count!=cursor.actual.parameters+1u64){
            return record_failure(state,cursor.mode==MatchMode::Type ? Problem::CfnArity : Problem::CfnValueArity,cursor.name,address(),0,0);
        }
        cursor.position=0u64;cursor.phase=3;return Need::Done;
    }
    if(word(source_name,"result")){
        if((cursor.actual.flags&8)==0||source.arguments.count!=2u64){
            return record_failure(state,cursor.mode==MatchMode::Type ? Problem::ResultType : Problem::ResultValue,cursor.name,address(),0,0);
        }
        cursor.position=0u64;cursor.phase=5;return Need::Done;
    }
    if(word(source_name,"array")){
        return match_array_head(cursor,syntax,source,state,host);
    }
    return match_record_head(cursor,source,source_name,state,host,context,names);
}

Need match_cfn_phase(inout MatchCursor cursor,SignatureNode syntax,TypeNode source,address state,Host host) on cpu
    requires nonzero(host.cfn_slot) {
    while(cursor.position<source.arguments.count){
        ArgumentNode argument=row<ArgumentNode>(syntax.storage,item(syntax.storage,source.arguments,cursor.position));
        TypeRef reference;
        match(argument){
            ArgumentNode::Type(value){reference=value;}
            ArgumentNode::Value(value){return record_failure(state,Problem::CfnTypeArgument,cursor.name,address(),0,0);}
        }
        SignatureNode next=child(syntax,reference.offset);
        CfnSlot slot=host.cfn_slot(cursor.actual.value,cursor.position);
        if(cursor.position!=0u64){
            CfnParameter projected=cfn_parameter(next);
            if(projected.access!=slot.access){return record_failure(state,Problem::CfnAccess,cursor.name,address(),0,0);}
            if(projected.type.present==0){return record_failure(state,Problem::CfnPosition,cursor.name,address(),0,0);}
            next=child(syntax,projected.type.value.offset);
        }
        if(cursor.mode==MatchMode::Type&&!type_mentions(next,cursor.name.bytes,cursor.name.length)){
            cursor.position+=1u64;continue;
        }
        if(cursor.mode==MatchMode::Value&&(plain_void(slot.ty)||slot.ty.never!=0)){
            cursor.position+=1u64;continue;
        }
        cursor.next=next.offset;cursor.semantic=slot.ty;
        cursor.unit=cursor.mode==MatchMode::Type&&plain_void(slot.ty) ? 1 : 0;
        cursor.next_known=cursor.mode==MatchMode::Type ? 1 : 0;cursor.phase=4;
        return Need::ChildType;
    }
    return Need::Done;
}

Need match_result_phase(inout MatchCursor cursor,SignatureNode syntax,TypeNode source,address state,Host host) on cpu
    requires nonzero(host.child) {
    if(cursor.position==smaller(source.arguments.count,cursor.actual.arguments)){return Need::Done;}
    ArgumentNode argument=row<ArgumentNode>(syntax.storage,item(syntax.storage,source.arguments,cursor.position));
    TypeRef reference;
    match(argument){
        ArgumentNode::Type(value){reference=value;}
        ArgumentNode::Value(value){return record_failure(state,Problem::ResultTypeArgument,cursor.name,address(),0,0);}
    }
    cursor.next=reference.offset;
    cursor.next_actual=host.child(cursor.actual.value,cursor.position);cursor.next_known=0;cursor.position+=1u64;
    return child_need(cursor.mode);
}

Need match_record_phase(inout MatchCursor cursor,SignatureNode syntax,TypeNode source,address state,Host host) on cpu
    requires nonzero(host.child) {
    while(cursor.position<smaller(source.arguments.count,cursor.actual.arguments)){
        ArgumentNode argument=row<ArgumentNode>(syntax.storage,item(syntax.storage,source.arguments,cursor.position));
        bool descend=false;
        match(argument){
            ArgumentNode::Type(value){cursor.next=value.offset;descend=true;}
            ArgumentNode::Value(value){
                if(cursor.mode==MatchMode::Type){return record_failure(state,Problem::RecordTypeArgument,cursor.name,address(),0,0);}
            }
        }
        u64 position=cursor.position;cursor.position+=1u64;
        if(descend){
            cursor.next_actual=host.child(cursor.actual.value,position);cursor.next_known=0;
            return child_need(cursor.mode);
        }
    }
    if(cursor.mode==MatchMode::Value){
        Optional<u32> conflict=infer_const_arguments(syntax,cursor.name.bytes,cursor.name.length,
            cursor.actual.arguments,cursor.actual.values,cursor.actual.value_count,cursor.inferred);
        if(conflict.present!=0){return record_failure(state,Problem::RecordConstConflict,cursor.name,address(),cursor.inferred.value,conflict.value);}
    }
    return Need::Done;
}

Need match_step(inout MatchCursor cursor,SignatureNode function,address state,Host host,address context,RecordNames names) on cpu
    requires nonzero(host.same_type) requires nonzero(host.keep_type) requires nonzero(host.child)
    requires nonzero(host.element) requires nonzero(host.view) requires nonzero(host.dataset_syntax)
    requires nonzero(host.cfn_slot) requires nonzero(host.track_record_name)
    requires nonzero(names.directory.visible) {
    SignatureNode syntax=child(function,cursor.offset);
    TypeNode source=row<TypeNode>(syntax.storage,syntax.offset);
    while(true){
        if(cursor.phase==0){
            if(cursor.mode==MatchMode::Type&&cursor.known==0&&!type_mentions(syntax,cursor.name.bytes,cursor.name.length)){
                return Need::Done;
            }
            cursor.phase=1;
            if(source.dataset!=0&&(cursor.actual.flags&1)!=0){
                if(cursor.mode==MatchMode::Value&&cursor.actual.value_count!=0u64){
                    u32 count=unsafe_position<u32>(cursor.actual.values);
                    if(!infer_const_count(syntax,cursor.name.bytes,cursor.name.length,count,cursor.inferred)){
                        return record_failure(state,Problem::DatasetCount,cursor.name,address(),0,0);
                    }
                }
                cursor.semantic=host.dataset_syntax(cursor.actual.value);cursor.unit=0;
                return Need::ActualType;
            }
            continue;
        }
        if(cursor.phase==1){
            Need head=match_head_phase(cursor,function,syntax,source,state,host,context,names);
            if(head!=Need::Done){return head;}
            continue;
        }
        if(cursor.phase==2){
            if(cursor.scalar==0){return record_failure(state,Problem::InferredFamily,cursor.name,cursor.actual.value,0,0);}
            if(unsafe_position<WalkState>(state).has_type!=0){
                if(!host.same_type(context,cursor.actual.value)){return record_failure(state,Problem::TypeMismatch,cursor.name,cursor.actual.value,0,0);}
            }else{
                host.keep_type(context,cursor.actual.value);
                unsafe_position<WalkState>(state).has_type=1;
            }
            return Need::Done;
        }
        if(cursor.phase==3){return match_cfn_phase(cursor,syntax,source,state,host);}
        if(cursor.phase==4){cursor.position+=1u64;cursor.phase=3;return child_need(cursor.mode);}
        if(cursor.phase==5){return match_result_phase(cursor,syntax,source,state,host);}
        if(cursor.phase==6){
            Optional<u32> conflict=infer_const_arguments(syntax,cursor.name.bytes,cursor.name.length,1u64,
                cursor.actual.values,cursor.actual.value_count,cursor.inferred);
            if(conflict.present!=0){return record_failure(state,Problem::ArrayCount,cursor.name,address(),0,0);}
            return Need::Done;
        }
        if(cursor.phase==8){return match_record_phase(cursor,syntax,source,state,host);}
        return Need::Done;
    }
}

extern "C" Need step_active_match(address root,address state,Host host,address context,RecordNames names) on cpu
    requires nonzero(host.same_type) requires nonzero(host.keep_type) requires nonzero(host.child)
    requires nonzero(host.element) requires nonzero(host.view) requires nonzero(host.dataset_syntax)
    requires nonzero(host.cfn_slot) requires nonzero(host.track_record_name)
    requires nonzero(names.directory.visible) {
    SignatureNode function=unsafe_position<SpecializeCursor>(root).function;
    CursorBuffer matches=unsafe_position<WalkState>(state).matches;
    address active=at(matches.data,(matches.count-1u64)*size_of<MatchCursor>());
    Need need=match_step(unsafe_position<MatchCursor>(active),function,state,host,context,names);
    if(need==Need::Done){
        let mode=unsafe_position<MatchCursor>(active).mode;
        let inferred=unsafe_position<MatchCursor>(active).inferred;
        u64 remaining=matches.count-1u64;
        unsafe_position<WalkState>(state).matches.count=remaining;
        if(mode==MatchMode::Value){
            if(remaining==0u64){
                unsafe_position<SpecializeCursor>(root).inferred=inferred;
            }else{
                address parent=at(matches.data,(remaining-1u64)*size_of<MatchCursor>());
                unsafe_position<MatchCursor>(parent).inferred=inferred;
            }
        }
        return Need::Done;
    }
    if(need==Need::TypeChild||need==Need::ValueChild){
        let cursor=unsafe_position<MatchCursor>(active);
        push_match(state,match_start(cursor.mode,cursor.next,cursor.next_actual,cursor.index,cursor.name,
            cursor.inferred,cursor.next_known));
        return Need::Done;
    }
    return need;
}
