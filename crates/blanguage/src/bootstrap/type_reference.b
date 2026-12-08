module bootstrap.type_reference;
import bootstrap.signatures;

extern "C" Cursor start(Reference source) on cpu {
    Cursor cursor;
    cursor.source=source;cursor.types=0u64;cursor.count=0u64;cursor.index=0u64;
    cursor.code=Code::Ordinary;cursor.canonical=0;cursor.stage=0;
    cursor.reference=unsafe_address(0u64);
    return cursor;
}
void reference_canonical(address output,BoundTypeLayout layout,u32 canonical) on cpu {
    unsafe_position<u8>(unsafe_address(address_bits(output)+layout.canonical))=u8(canonical!=0);
}

void complete_reference(read Cursor cursor,address context,Optional<u32> count,Host host) on cpu
    requires nonzero(host.finish) requires nonzero(host.put_count) {
    let output=host.finish(context,cursor.source.name);
    reference_canonical(output,host.layout,cursor.canonical);
    write_bound_shape(output,host.layout,cursor.source.wrappers,count,host.put_count);
}

extern "C" Need step(address state,address context,Optional<u32> resolved,Host host) on cpu
    requires nonzero(host.put_count) requires nonzero(host.resource) requires nonzero(host.record) requires nonzero(host.reserve)
    requires nonzero(host.argument) requires nonzero(host.append_value) requires nonzero(host.append_release)
    requires nonzero(host.fail) requires nonzero(host.finish) {
    if(unsafe_position<Cursor>(state).stage==0){
        Reference source=unsafe_position<Cursor>(state).source;
        if(source.kind==BuiltinKind::CFunction&&source.wrappers==0){return Need::Function;}
        if(source.resource!=0){reference_canonical(host.resource(context),host.layout,0);return Need::Done;}
        if(source.kind==BuiltinKind::Array){unsafe_position<Cursor>(state).types=1u64;unsafe_position<Cursor>(state).count=2u64;unsafe_position<Cursor>(state).code=Code::Array;}
        else if(source.kind==BuiltinKind::Result){unsafe_position<Cursor>(state).types=2u64;unsafe_position<Cursor>(state).count=2u64;unsafe_position<Cursor>(state).code=Code::Result;}
        else if(source.kind==BuiltinKind::Owned){unsafe_position<Cursor>(state).types=1u64;unsafe_position<Cursor>(state).count=2u64;unsafe_position<Cursor>(state).code=Code::Owned;}
        else if(source.kind==BuiltinKind::Task||source.kind==BuiltinKind::TaskStartError){unsafe_position<Cursor>(state).types=1u64;unsafe_position<Cursor>(state).count=1u64;unsafe_position<Cursor>(state).code=Code::Owned;}
        else if(source.kind==BuiltinKind::Void||source.kind==BuiltinKind::Never){unsafe_position<Cursor>(state).code=Code::Void;}
        else if(source.kind==BuiltinKind::Missing||source.kind==BuiltinKind::CFunction){
            match(host.record(context)) {
                RecordSelection::Missing() { return Need::Done; }
                RecordSelection::Selected(selected) {
                    let declaration=selected.node;
                    let record=unsafe_position<RecordNode>(unsafe_address(address_bits(declaration.storage.nodes)+declaration.offset));
                    unsafe_position<Cursor>(state).source.name=selected.name;
                    unsafe_position<Cursor>(state).types=record.types.count;unsafe_position<Cursor>(state).count=unsafe_position<Cursor>(state).types+record.values.count;unsafe_position<Cursor>(state).canonical=1;
                }
            }
        }
        if(source.arguments!=unsafe_position<Cursor>(state).count){
            host.fail(context,unsafe_position<Cursor>(state).code,Problem::Arity,unsafe_position<Cursor>(state).count,unsafe_position<Cursor>(state).source.name);
            return Need::Done;
        }
        host.reserve(context,unsafe_position<Cursor>(state).count);
        unsafe_position<Cursor>(state).stage=1;
    }
    if(unsafe_position<Cursor>(state).stage==3){unsafe_position<Cursor>(state).index+=1u64;unsafe_position<Cursor>(state).stage=1;}
    if(unsafe_position<Cursor>(state).stage==2){
        complete_reference(unsafe_position<Cursor>(state),context,resolved,host);
        return Need::Done;
    }
    while(unsafe_position<Cursor>(state).index<unsafe_position<Cursor>(state).count){
        if(unsafe_position<Cursor>(state).source.kind==BuiltinKind::Owned&&unsafe_position<Cursor>(state).index==1u64){
            Argument release=host.argument(context,unsafe_position<Cursor>(state).index);
            if(address_bits(release.reference)==0u64){host.fail(context,Code::Owned,Problem::ReleaseType,0u64,unsafe_position<Cursor>(state).source.name);return Need::Done;}
            if(release.wrappers!=0||release.arguments!=0u64){host.fail(context,Code::Owned,Problem::ReleaseForm,0u64,unsafe_position<Cursor>(state).source.name);return Need::Done;}
            if(!host.append_release(context,release.reference)){return Need::Done;}
            unsafe_position<Cursor>(state).index+=1u64;
        }else if(unsafe_position<Cursor>(state).index<unsafe_position<Cursor>(state).types){
            Argument value=host.argument(context,unsafe_position<Cursor>(state).index);
            if(address_bits(value.reference)==0u64){host.fail(context,unsafe_position<Cursor>(state).code,Problem::Type,0u64,unsafe_position<Cursor>(state).source.name);return Need::Done;}
            unsafe_position<Cursor>(state).reference=value.reference;unsafe_position<Cursor>(state).stage=3;
            return Need::Type;
        }else{
            Argument value=host.argument(context,unsafe_position<Cursor>(state).index);
            if(value.literal.present==0){
                unsafe_position<Cursor>(state).stage=3;
                return Need::Value;
            }
            host.append_value(context,value.literal.value);
            unsafe_position<Cursor>(state).index+=1u64;
        }
    }
    unsafe_position<Cursor>(state).stage=2;
    // An unresolved count is evaluated after the actual type and const arguments.
    // An already known count is held by the same result owner.
    if(unsafe_position<Cursor>(state).source.pending_count!=0){return Need::Count;}
    complete_reference(unsafe_position<Cursor>(state),context,unsafe_position<Cursor>(state).source.known_count,host);
    return Need::Done;
}

bool member_is<const N:u32 in {2,3,6}>(Name name,read array<u8,N> expected) on cpu {
    if (name.length!=u64(N)) { return false; }
    for (index in 0..N) {
        u8 actual=unsafe_position<u8>(unsafe_address(address_bits(name.bytes)+u64(index)));
        if (actual!=expected[index]) { return false; }
    }
    return true;
}
extern "C" PathStart contract_path_start(BuiltinKind kind,u32 wrappers,u64 remaining) on cpu {
    if (kind==BuiltinKind::CFunction && wrappers==0) {
        return remaining==0u64 ? PathStart::FunctionNumeric : PathStart::FunctionField;
    }
    return PathStart::Bind;
}

PathAction variant_path(bool tail) on cpu {
    return tail ? PathAction::VariantTail : PathAction::Variant;
}

extern "C" PathAction contract_path_next(address path,PathInput input,address context,
    cfn<u32,address,address> record,address selected) on cpu requires nonzero(record) {
    ContractPath cursor=unsafe_position<ContractPath>(path);
    SignatureNode declaration=SignatureNode(StorageView(address(),0u64,address(),0u64,address(),0u64),0u64);
    if (cursor.index==cursor.count) {
        if (record(context,address_of(declaration))!=0) {
            let node=unsafe_position<RecordNode>(unsafe_address(address_bits(declaration.storage.nodes)+declaration.offset));
            if (node.enumeration.present==0) { return PathAction::RecordNumeric; }
        }
        return PathAction::Layout;
    }

    bool tail=cursor.index+1u64<cursor.count;
    if (((input.wrappers&1)!=0 || input.kind==BuiltinKind::Array) && member_is(input.field,"length")) {
        return tail ? PathAction::LengthTail : PathAction::Length;
    }
    if (input.kind==BuiltinKind::Result && (member_is(input.field,"Ok") || member_is(input.field,"Err"))) {
        return variant_path(tail);
    }
    if (input.builtin!=0) { return PathAction::Builtin; }

    if (record(context,address_of(declaration))==0) { return PathAction::MissingType; }
    match (record_member(declaration,input.field.bytes,input.field.length)) {
        RecordMember::Missing() { return PathAction::MissingField; }
        RecordMember::Variant() { return variant_path(tail); }
        RecordMember::Field(field) {
            unsafe_position<TypeRef>(selected)=field;
            unsafe_position<ContractPath>(path).index=cursor.index+1u64;
            return PathAction::Specialize;
        }
    }
}

extern "C" BindingResult contract_path_bindings(usize types,usize values,BindingHost host) on cpu
    requires nonzero(host.add_type) requires nonzero(host.add_value) {
    usize index=0u64;
    while(index<types){
        if(host.add_type(host.context,index)==0){return BindingResult::Type;}
        index+=1u64;
    }
    index=0u64;
    while(index<values){
        if(host.add_value(host.context,index)==0){return BindingResult::Value;}
        index+=1u64;
    }
    return BindingResult::Complete;
}
