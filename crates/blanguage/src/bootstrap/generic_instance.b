module bootstrap.generic_instance;
import blink.windows.native_rows;
import bootstrap.generic_bindings;

address at(address data,u64 offset) on cpu { return unsafe_address(address_bits(data)+offset); }
T row<T>(StorageView storage,u64 offset) on cpu { return unsafe_position<T>(at(storage.nodes,offset)); }
u64 item(StorageView storage,Slice values,u64 index) on cpu { return row<u64>(storage,values.offset+index*8u64); }
NameBytes text(StorageView storage,Text value) on cpu {
    return NameBytes(at(value.kind==0 ? storage.source : storage.text,value.range.start),value.range.end-value.range.start);
}
u64 smaller(u64 left,u64 right) on cpu {return left<right ? left : right;}

extern "C" Need walk_specialization(address root,address state,Host host,address context,RecordNames names) on cpu
    requires nonzero(host.actual) requires nonzero(host.explicit_argument)
    requires nonzero(host.same_type) requires nonzero(host.keep_type) requires nonzero(host.push_type)
    requires nonzero(host.child) requires nonzero(host.element) requires nonzero(host.view)
    requires nonzero(host.dataset_syntax) requires nonzero(host.cfn_slot) requires nonzero(host.track_record_name)
    requires nonzero(names.directory.visible) {
    while(true) {
        if(unsafe_position<WalkState>(state).matches.count==0u64) {
            let need=specialize_step(root,state,host,context);
            if(need!=Need::Done) { return need; }
        } else {
            let need=step_active_match(root,state,host,context,names);
            if(need!=Need::Done) { return need; }
        }
    }
}

u32 tracked_declarations(FunctionNode declaration,u32 tracking) on cpu {
    if(tracking==0){return 0;}
    return (declaration.kind!=2&&declaration.body.present!=0 ? 1 : 0)|(declaration.external.present!=0 ? 2 : 0);
}

void bind_type_parameters(SignatureNode function,Slice types,InstanceProduct product,
    cfn<BoundArgument,address> take_type,cfn<void,address> release_type) on cpu
    requires nonzero(take_type) requires nonzero(release_type) {
    u64 limit=smaller(types.count,product.key.type_count);
    u64 index=0u64;
    while(index<limit){
        TypeParameterNode parameter=row<TypeParameterNode>(function.storage,item(function.storage,types,index));
        BoundArgument actual=take_type(product.key.type_context);
        if(!bind_type(product.bindings,text(function.storage,parameter.name),actual.value,actual.wrapped,release_type)){abort_memory();}
        index+=1u64;
    }
}

void bind_value_parameters(SignatureNode function,Slice values,InstanceProduct product) on cpu {
    u64 limit=smaller(values.count,product.key.value_count);
    u64 index=0u64;
    while(index<limit){
        ValueParameterNode parameter=row<ValueParameterNode>(function.storage,item(function.storage,values,index));
        u32 value=unsafe_position<u32>(at(product.key.values,index*4u64));
        if(!bind_value(product.bindings,text(function.storage,parameter.name),value)){abort_memory();}
        index+=1u64;
    }
}

BindResult check_nonzero_contracts(SignatureNode function,Slice contracts,address bindings,u32 declarations,InstanceChecks ok) on cpu {
    u64 index=0u64;
    while(index<contracts.count){
        ContractNode contract=row<ContractNode>(function.storage,item(function.storage,contracts,index));
        if(contract.kind==0){
            PredicateNode predicate=row<PredicateNode>(function.storage,contract.predicate.offset);
            match(predicate){
                PredicateNode::Nonzero(value){
                    NameBytes name=text(function.storage,value);
                    Optional<u32> bound=bound_value(unsafe_position<BindingView>(bindings),name);
                    if(bound.present!=0&&bound.value==0){
                        return BindResult(InstanceChecks::None,declarations,Optional<u64>(1,index),name);
                    }
                }
                PredicateNode::Prefix(value){}
                PredicateNode::Nonempty(value){}
                PredicateNode::Index(value){}
                PredicateNode::Contiguous(value){}
                PredicateNode::Initialized(value){}
                PredicateNode::SameLength(value){}
                PredicateNode::Cleanup(value){}
                PredicateNode::Memory(value){}
                PredicateNode::Range(value){}
            }
        }
        index+=1u64;
    }
    return BindResult(ok,declarations,Optional<u64>(0,0u64),NameBytes(address(),0u64));
}

extern "C" BindResult bind_instance(SignatureNode function,u32 tracking,InstanceProduct product,
    cfn<BoundArgument,address> take_type,cfn<void,address> release_type,cfn<bool,address,NameBytes> append) on cpu
    requires nonzero(product.key.type_name) requires nonzero(take_type)
    requires nonzero(release_type) requires nonzero(append) {
    FunctionNode declaration=row<FunctionNode>(function.storage,function.offset);
    u32 declarations=tracked_declarations(declaration,tracking);
    if(declaration.types.count==0u64&&declaration.values.count==0u64){
        append(product.name,product.key.base);
        return BindResult(InstanceChecks::None,declarations,Optional<u64>(0,0u64),NameBytes(address(),0u64));
    }
    emit_key(product.key,product.name,append);
    bind_type_parameters(function,declaration.types,product,take_type,release_type);
    bind_value_parameters(function,declaration.values,product);
    InstanceChecks checks=declaration.c_abi!=0 ? InstanceChecks::CAbiAndInterface : InstanceChecks::Interface;
    return check_nonzero_contracts(function,declaration.contracts,product.bindings,declarations,checks);
}

extern "C" bool is_open(StorageView type_storage,Slice types,StorageView value_storage,Slice values) on cpu {
    u64 index=0u64;
    while(index<types.count){
        TypeParameterNode parameter=row<TypeParameterNode>(type_storage,item(type_storage,types,index));
        if(parameter.family.present==0){return true;}
        index+=1u64;
    }
    index=0u64;
    while(index<values.count){
        ValueParameterNode parameter=row<ValueParameterNode>(value_storage,item(value_storage,values,index));
        if(parameter.choices.present==0){return true;}
        index+=1u64;
    }
    return false;
}
