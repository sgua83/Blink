module bootstrap.type_reference;
import bootstrap.signatures;
import bootstrap.clause_storage;

enum Stage:u32 { Start=0; Arguments=1; Count=2; };
struct Cursor {
    Node node;
    Reference source;
    u64 types;
    u64 count;
    u64 index;
    Code code;
    u32 canonical;
    Stage stage;
};

void push_reference(inout TraversalStack stack,Node node,Reference source) on cpu {
    let state=traversal_append(stack,size_of<Cursor>());
    unsafe_position<Cursor>(state)=Cursor(node,source,0u64,0u64,0u64,Code::Ordinary,0,Stage::Start);
}

extern "C" void reference_start(address stack,Node node,Reference source) on cpu {
    push_reference(unsafe_position<TraversalStack>(stack),node,source);
}

void reference_canonical(address output,BoundTypeLayout layout,u32 canonical) on cpu {
    unsafe_position<u8>(unsafe_address(address_bits(output)+layout.canonical))=u8(canonical!=0);
}

void complete_reference(read Cursor cursor,Optional<u32> count,Host host) on cpu
    requires nonzero(host.finish) requires nonzero(host.put_count) {
    host.finish(cursor.node,cursor.source.name);
    reference_canonical(cursor.node.output,host.layout,cursor.canonical);
    write_bound_shape(cursor.node.output,host.layout,cursor.source.wrappers,count,host.put_count);
}

extern "C" Need reference_advance(address stack,address context,address root_record,Optional<u32> resolved,Host host) on cpu
    requires nonzero(host.put_count) requires nonzero(host.describe) requires nonzero(host.resource) requires nonzero(host.record)
    requires nonzero(host.argument) requires nonzero(host.append_type) requires nonzero(host.append_value) requires nonzero(host.append_release)
    requires nonzero(host.fail) requires nonzero(host.finish) {
    let stride=size_of<Cursor>();
    while(unsafe_position<TraversalStack>(stack).length!=0u64){
        let length=unsafe_position<TraversalStack>(stack).length;
        let state=stack_slot(unsafe_position<TraversalStack>(stack).records,length-1u64,stride);
        Cursor cursor=unsafe_position<Cursor>(state);
        if(cursor.stage==Stage::Start){
            if(cursor.source.kind==BuiltinKind::CFunction&&cursor.source.wrappers==0){
                traversal_pop(unsafe_position<TraversalStack>(stack),stride);
                return Need::Function(cursor.node);
            }
            if(cursor.source.resource!=0){
                host.resource(cursor.node);
                reference_canonical(cursor.node.output,host.layout,0);
                traversal_pop(unsafe_position<TraversalStack>(stack),stride);
                continue;
            }
            if(cursor.source.kind==BuiltinKind::Array){
                cursor.types=1u64;cursor.count=2u64;cursor.code=Code::Array;
            }else if(cursor.source.kind==BuiltinKind::Result){
                cursor.types=2u64;cursor.count=2u64;cursor.code=Code::Result;
            }else if(cursor.source.kind==BuiltinKind::Owned){
                cursor.types=1u64;cursor.count=2u64;cursor.code=Code::Owned;
            }else if(cursor.source.kind==BuiltinKind::Task||cursor.source.kind==BuiltinKind::TaskStartError){
                cursor.types=1u64;cursor.count=1u64;cursor.code=Code::Owned;
            }else if(cursor.source.kind==BuiltinKind::Void||cursor.source.kind==BuiltinKind::Never){
                cursor.code=Code::Void;
            }else if(cursor.source.kind==BuiltinKind::Missing||cursor.source.kind==BuiltinKind::CFunction){
                match(host.record(context,cursor.node.input)){
                    RecordSelection::Missing() { return Need::Failed(); }
                    RecordSelection::Selected(selected) {
                        let declaration=selected.node;
                        let record=unsafe_position<RecordNode>(unsafe_address(address_bits(declaration.storage.nodes)+declaration.offset));
                        if(length==1u64){unsafe_position<address>(root_record)=selected.declaration;}
                        cursor.source.name=selected.name;
                        cursor.types=record.types.count;
                        cursor.count=cursor.types+record.values.count;
                        cursor.canonical=1;
                    }
                }
            }
            if(cursor.source.arguments!=cursor.count){
                host.fail(context,cursor.code,Problem::Arity,cursor.count,cursor.source.arguments,cursor.source.name);
                return Need::Failed();
            }
            cursor.stage=Stage::Arguments;
        }
        if(cursor.stage==Stage::Count){
            complete_reference(cursor,resolved,host);
            traversal_pop(unsafe_position<TraversalStack>(stack),stride);
            continue;
        }

        bool descend=false;
        while(cursor.index<cursor.count){
            let index=cursor.index;
            Argument argument=host.argument(cursor.node.input,index);
            cursor.index+=1u64;
            if(cursor.source.kind==BuiltinKind::Owned&&index==1u64){
                if(address_bits(argument.reference)==0u64){
                    host.fail(context,Code::Owned,Problem::ReleaseType,0u64,0u64,cursor.source.name);
                    return Need::Failed();
                }
                if(argument.wrappers!=0||argument.arguments!=0u64){
                    host.fail(context,Code::Owned,Problem::ReleaseForm,0u64,0u64,cursor.source.name);
                    return Need::Failed();
                }
                if(!host.append_release(context,cursor.node.output,argument.reference)){return Need::Failed();}
            }else if(index<cursor.types){
                if(address_bits(argument.reference)==0u64){
                    host.fail(context,cursor.code,Problem::Type,0u64,0u64,cursor.source.name);
                    return Need::Failed();
                }
                unsafe_position<Cursor>(state)=cursor;
                let output=host.append_type(cursor.node.output);
                push_reference(unsafe_position<TraversalStack>(stack),Node(argument.reference,output),host.describe(argument.reference));
                descend=true;
                break;
            }else if(argument.literal.present==0){
                unsafe_position<Cursor>(state)=cursor;
                return Need::Value(ValueRequest(cursor.node,index));
            }else{
                host.append_value(cursor.node.output,argument.literal.value);
            }
        }
        if(descend){continue;}
        if(cursor.source.pending_count!=0){
            cursor.stage=Stage::Count;
            unsafe_position<Cursor>(state)=cursor;
            return Need::Count(cursor.node.input);
        }
        complete_reference(cursor,cursor.source.known_count,host);
        traversal_pop(unsafe_position<TraversalStack>(stack),stride);
    }
    return Need::Done();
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
