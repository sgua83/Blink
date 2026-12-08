module bootstrap.source_bind;
import bootstrap.names;

address at(address data, u64 offset) on cpu {
    return unsafe_address(address_bits(data) + offset);
}
u64 element(read StorageView storage, Slice values, u64 index) on cpu {
    return unsafe_position<u64>(at(storage.nodes, values.offset + index * 8u64));
}
bool word(address bytes, read array<u8,8> expected) on cpu {
    for (index in 0..8) {
        if (unsafe_position<u8>(at(bytes,u64(index))) != expected[index]) { return false; }
    }
    return true;
}
extern "C" u64 positional_index(address bytes,u64 length) on cpu {
    u64 missing=18446744073709551615u64;
    if (length<=8u64 || !word(bytes,"argument")) { return missing; }
    address suffix=at(bytes,8u64);
    u8 first=unsafe_position<u8>(suffix);
    if (first<48 || first>57 || (first==48 && length>9u64)) { return missing; }
    ParsedNumber ordinal=decimal_number(suffix,length-8u64,missing);
    return ordinal.error==NumberError::None ? ordinal.value : missing;
}

Optional<u32> literal_shape(read StorageView storage, ShapeRef reference) on cpu {
    ShapeNode shape=unsafe_position<ShapeNode>(at(storage.nodes,reference.offset));
    match(shape) {
        ShapeNode::Literal(value) { return Optional<u32>(1,value); }
        ShapeNode::Constant(name) {}
        ShapeNode::Expression(expression) {}
    }
    return Optional<u32>(0,0);
}

extern "C" BindingCursor type_start(StorageView storage,u64 offset) on cpu {
    TypeNode ty=unsafe_position<TypeNode>(at(storage.nodes,offset));
    return BindingCursor(offset,ty.arguments,0u64,0,0);
}
extern "C" BindingCursor arguments_start(Slice arguments) on cpu {
    return BindingCursor(0u64,arguments,0u64,1,1);
}

void append_literal(address context,u32 value,BindingHost host) on cpu
    requires nonzero(host.append_argument) {
    address shape=at(host.argument,host.layout.argument_payload);
    unsafe_position<u32>(host.argument)=1;
    unsafe_position<u32>(shape)=0;
    unsafe_position<u32>(at(shape,host.layout.shape_payload))=value;
    host.append_argument(context,host.argument);
}

void append_bound_type(address context,BindingHost host) on cpu
    requires nonzero(host.take_child) requires nonzero(host.append_argument) {
    unsafe_position<u32>(host.argument)=0;
    host.take_child(context,at(host.argument,host.layout.argument_payload));
    host.append_argument(context,host.argument);
}

extern "C" void write_bound_shape(address result,BoundTypeLayout layout,u32 wrappers,
    Optional<u32> shape,cfn<void,address,Optional<u32>> put_count) on cpu requires nonzero(put_count) {
    unsafe_position<u8>(at(result,layout.dataset))=u8(wrappers&1);
    unsafe_position<u8>(at(result,layout.view))=u8((wrappers>>1)&1);
    unsafe_position<u8>(at(result,layout.tile))=u8((wrappers>>2)&1);
    put_count(at(result,layout.count),shape);
}

extern "C" BindingRequest bind_source(address context,StorageView storage,BindingView bindings,u32 resolved,BindingHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.check) requires nonzero(host.append_argument)
    requires nonzero(host.begin_contracts) requires nonzero(host.append_predicate) requires nonzero(host.construct_fields)
    requires nonzero(host.clone_actual) requires nonzero(host.put_count)
    requires nonzero(host.current) requires nonzero(host.descend) requires nonzero(host.take_child) {
    while(true) {
        BindingSlot frame=host.current(context);
        BindingCursor cursor=unsafe_position<BindingCursor>(frame.cursor);
        if(cursor.stage==0) {
            host.reserve(context,cursor.arguments.count);
            cursor.stage=1;
        }
        if(cursor.stage==2) {
            append_literal(context,resolved,host);
            cursor.index+=1u64;
            cursor.stage=1;
        }

        bool descended=false;
        while(cursor.index<cursor.arguments.count) {
            ArgumentNode node=unsafe_position<ArgumentNode>(at(storage.nodes,element(storage,cursor.arguments,cursor.index)));
            match(node) {
                ArgumentNode::Type(reference) {
                    TypeNode ty=unsafe_position<TypeNode>(at(storage.nodes,reference.offset));
                    if(ty.arguments.count==0u64&&ty.dataset==0&&ty.view==0&&ty.tile==0) {
                        Optional<u32> bound=bound_value(bindings,binding_text(storage,ty.name));
                        if(bound.present!=0) {
                            append_literal(context,bound.value,host);
                            cursor.index+=1u64;
                            continue;
                        }
                    }
                    if(cursor.mode!=0&&host.check(context,reference)==0) {
                        return BindingRequest(2,0u64);
                    }
                    cursor.index+=1u64;
                    unsafe_position<BindingCursor>(frame.cursor)=cursor;
                    let child=host.descend(context);
                    unsafe_position<BindingCursor>(child)=type_start(storage,reference.offset);
                    descended=true;
                }
                ArgumentNode::Value(reference) {
                    Optional<u32> literal=literal_shape(storage,reference);
                    if(literal.present==0) {
                        cursor.stage=2;
                        unsafe_position<BindingCursor>(frame.cursor)=cursor;
                        return BindingRequest(1,reference.offset);
                    }
                    append_literal(context,literal.value,host);
                    cursor.index+=1u64;
                }
            }
            if(descended) { break; }
        }
        if(descended) { continue; }
        if(cursor.mode!=0) { return BindingRequest(0,0u64); }

        TypeNode ty=unsafe_position<TypeNode>(at(storage.nodes,cursor.offset));
        Optional<u32> shape=Optional<u32>(0,0);
        if(cursor.stage==3) {
            shape=Optional<u32>(1,resolved);
        } else if(ty.count.present!=0) {
            shape=literal_shape(storage,ty.count.value);
            if(shape.present==0) {
                cursor.stage=3;
                unsafe_position<BindingCursor>(frame.cursor)=cursor;
                return BindingRequest(1,ty.count.value.offset);
            }
        }

        let wrappers=(ty.dataset!=0?1:0)|(ty.view!=0?2:0)|(ty.tile!=0?4:0);
        address bound=bound_type(bindings,binding_text(storage,ty.name));
        if(bound!=address()) {
            host.clone_actual(frame.result,bound);
            if(wrappers!=0) {
                write_bound_shape(frame.result,host.layout,wrappers,shape,host.put_count);
            }
        } else {
            if(ty.contracts.present!=0) {
                host.begin_contracts(context,ty.contracts.value.count);
                u64 parameters=ty.arguments.count==0u64 ? 0u64 : ty.arguments.count-1u64;
                u64 index=0u64;
                while(index<ty.contracts.value.count) {
                    PredicateRef reference=PredicateRef(element(storage,ty.contracts.value,index));
                    host.append_predicate(context,reference,parameters);
                    index+=1u64;
                }
            }
            host.construct_fields(context,frame.result,ty.name,ty.contracts.present);
            unsafe_position<u8>(at(frame.result,host.layout.canonical))=u8(ty.canonical!=0);
            write_bound_shape(frame.result,host.layout,wrappers,shape,host.put_count);
        }
        if(frame.depth==1u64) { return BindingRequest(0,0u64); }
        append_bound_type(context,host);
    }
}


void contract_text(StorageView source,Text text,address target,cfn<void,address,address,u64> copy) on cpu requires nonzero(copy) {
    NameBytes value=binding_text(source,text);
    copy(target,value.bytes,value.length);
}

void materialize_condition(StorageView source,u64 offset,BindingView bindings,Optional<u64> parameters,u32 output,
    address target,SourceContractHost host) on cpu requires nonzero(host.condition) requires nonzero(host.text) {
    ConditionNode node=unsafe_position<ConditionNode>(at(source.nodes,offset));
    match(node){
        ConditionNode::Name(name){
            NameBytes text=binding_text(source,name);
            bool local=(output!=0 && text.length==8u64 && word(text.bytes,"returned"))
                || (parameters.present!=0 && positional_index(text.bytes,text.length)<parameters.value);
            if(!local){
                Optional<u32> bound=bound_value(bindings,text);
                if(bound.present!=0){
                    ConditionFields fields=host.condition(target,ConditionTag::StaticU32);
                    unsafe_position<u32>(fields.literal)=bound.value;
                    return;
                }
            }
            ConditionFields fields=host.condition(target,ConditionTag::Name);
            host.text(fields.text,text.bytes,text.length);
        }
        ConditionNode::Number(number){
            ConditionFields fields=host.condition(target,ConditionTag::Number);
            contract_text(source,number,fields.text,host.text);
        }
        ConditionNode::Bool(value){
            ConditionFields fields=host.condition(target,ConditionTag::Bool);
            unsafe_position<u8>(fields.literal)=u8(value!=0);
        }
        ConditionNode::StaticU32(value){
            ConditionFields fields=host.condition(target,ConditionTag::StaticU32);
            unsafe_position<u32>(fields.literal)=value;
        }
        ConditionNode::Member(member){
            ConditionFields fields=host.condition(target,ConditionTag::Member);
            materialize_condition(source,member.base.offset,bindings,parameters,output,fields.a,host);
            contract_text(source,member.field,fields.text,host.text);
        }
        ConditionNode::Unary(unary){
            ConditionFields fields=host.condition(target,ConditionTag::Unary);
            contract_text(source,unary.operation,fields.text,host.text);
            materialize_condition(source,unary.value.offset,bindings,parameters,output,fields.a,host);
        }
        ConditionNode::Binary(binary){
            ConditionFields fields=host.condition(target,ConditionTag::Binary);
            contract_text(source,binary.operation,fields.text,host.text);
            materialize_condition(source,binary.left.offset,bindings,parameters,output,fields.a,host);
            materialize_condition(source,binary.right.offset,bindings,parameters,output,fields.b,host);
        }
    }
}

extern "C" void predicate(SignatureNode source,BindingView bindings,Optional<u64> parameters,address target,SourceContractHost host) on cpu
    requires nonzero(host.condition) requires nonzero(host.predicate) requires nonzero(host.text)
    requires nonzero(host.interval) requires nonzero(host.reserve) requires nonzero(host.access)
{
    PredicateNode node=unsafe_position<PredicateNode>(at(source.storage.nodes,source.offset));
    match(node){
        PredicateNode::Prefix(value){
            PredicateFields fields=host.predicate(target,PredicateTag::Prefix);
            contract_text(source.storage,value.data,fields.first,host.text);
            contract_text(source.storage,value.count,fields.second,host.text);
            contract_text(source.storage,value.field,fields.third,host.text);
        }
        PredicateNode::Nonzero(value){
            PredicateFields fields=host.predicate(target,PredicateTag::Nonzero);
            contract_text(source.storage,value,fields.first,host.text);
        }
        PredicateNode::Nonempty(value){
            PredicateFields fields=host.predicate(target,PredicateTag::Nonempty);
            contract_text(source.storage,value,fields.first,host.text);
        }
        PredicateNode::Contiguous(value){
            PredicateFields fields=host.predicate(target,PredicateTag::Contiguous);
            contract_text(source.storage,value,fields.first,host.text);
        }
        PredicateNode::Memory(value){
            PredicateFields fields=host.predicate(target,PredicateTag::Memory);
            host.access(fields.access,value.present,value.value);
        }
        PredicateNode::Index(value){
            PredicateFields fields=host.predicate(target,PredicateTag::Index);
            contract_text(source.storage,value.value,fields.first,host.text);
            contract_text(source.storage,value.resource,fields.second,host.text);
        }
        PredicateNode::Range(value){
            PredicateFields fields=host.predicate(target,PredicateTag::Range);
            contract_text(source.storage,value.value,fields.first,host.text);
            host.reserve(fields.intervals,value.intervals.count);
            u64 index=0u64;
            while(index<value.intervals.count){
                IntervalNode interval=unsafe_position<IntervalNode>(at(source.storage.nodes,element(source.storage,value.intervals,index)));
                Interval row=host.interval(fields.intervals);
                materialize_condition(source.storage,interval.lower.offset,bindings,parameters,0,row.lower,host);
                materialize_condition(source.storage,interval.upper.offset,bindings,parameters,0,row.upper,host);
                index+=1u64;
            }
        }
        PredicateNode::SameLength(value){
            PredicateFields fields=host.predicate(target,PredicateTag::SameLength);
            contract_text(source.storage,value.left,fields.first,host.text);
            contract_text(source.storage,value.right,fields.second,host.text);
        }
        PredicateNode::Initialized(value){
            PredicateFields fields=host.predicate(target,PredicateTag::Initialized);
            contract_text(source.storage,value.value,fields.first,host.text);
            materialize_condition(source.storage,value.condition.offset,bindings,parameters,1,fields.condition,host);
        }
        PredicateNode::Cleanup(value){
            PredicateFields fields=host.predicate(target,PredicateTag::Cleanup);
            contract_text(source.storage,value.value,fields.first,host.text);
            materialize_condition(source.storage,value.condition.offset,bindings,parameters,1,fields.condition,host);
        }
    }
}

extern "C" bool runtime_contract(SignatureNode source, BindingView bindings) on cpu {
    ContractNode contract = unsafe_position<ContractNode>(at(source.storage.nodes, source.offset));
    if (contract.kind == 0) {
        PredicateNode predicate = unsafe_position<PredicateNode>(at(source.storage.nodes, contract.predicate.offset));
        match (predicate) {
            PredicateNode::Nonzero(name) {
                return bound_value(bindings, binding_text(source.storage, name)).present == 0;
            }
            PredicateNode::Prefix(prefix) {}
            PredicateNode::Nonempty(name) {}
            PredicateNode::Index(index) {}
            PredicateNode::Contiguous(name) {}
            PredicateNode::Initialized(conditional) {}
            PredicateNode::SameLength(pair) {}
            PredicateNode::Cleanup(conditional) {}
            PredicateNode::Memory(access) {}
            PredicateNode::Range(range) {}
        }
    }
    return true;
}
