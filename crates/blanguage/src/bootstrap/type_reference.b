module bootstrap.type_reference;
import blink.windows.native_rows;
import bootstrap.signatures;
import bootstrap.clause_storage;

struct MessageWriter { address data; u64 length; u64 capacity; };

void write_bytes(inout MessageWriter out, address bytes, u64 count) on cpu {
    if (count == 0u64) { return; }
    u64 needed = out.length + count;
    if (needed > out.capacity) {
        u64 capacity = out.capacity == 0u64 ? 128u64 : out.capacity * 2u64;
        while (capacity < needed) { capacity *= 2u64; }
        out.data = realloc_bytes(out.data, capacity);
        out.capacity = capacity;
    }
    copy_bytes(unsafe_address(address_bits(out.data) + out.length), bytes, count);
    out.length = needed;
}

void write_text<const N:u32>(inout MessageWriter out, read array<u8, N> value) on cpu {
    write_bytes(out, address_of(value[0]), u64(N));
}

void write_name(inout MessageWriter out, NameBytes value) on cpu {
    write_bytes(out, value.bytes, value.length);
}

void write_u64(inout MessageWriter out, u64 value) on cpu {
    array<u8, 20> digits;
    address base = address_of(digits[0]);
    u64 at = 20u64;
    u64 remaining = value;
    while (at == 20u64 || remaining != 0u64) {
        at -= 1u64;
        unsafe_position<u8>(unsafe_address(address_bits(base) + at)) = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
    }
    write_bytes(out, unsafe_address(address_bits(base) + at), 20u64 - at);
}

void fail_static<const N:u32>(address context, cfn<void,address,u32,NameBytes> fail, u32 code, read array<u8, N> message) on cpu
    requires nonzero(fail) {
    fail(context, code, NameBytes(address_of(message[0]), u64(N)));
}

void fail_buffer(address context, cfn<void,address,u32,NameBytes> fail, u32 code, inout MessageWriter out) on cpu
    requires nonzero(fail) {
    fail(context, code, NameBytes(out.data, out.length));
    free_bytes(out.data);
}

void fail_arity(address context, cfn<void,address,u32,NameBytes> fail, u32 code, NameBytes name, u64 expected, u64 actual) on cpu
    requires nonzero(fail) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, "类型 ");
    write_name(out, name);
    write_text(out, " 需要 ");
    write_u64(out, expected);
    write_text(out, " 个类型及const实参，实际为 ");
    write_u64(out, actual);
    fail_buffer(context, fail, code, out);
}

void fail_missing_type(address context, cfn<void,address,u32,NameBytes> fail, NameBytes name) on cpu
    requires nonzero(fail) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, "未知类型 ");
    write_name(out, name);
    fail_buffer(context, fail, 31, out);
}

void fail_missing_field(address context, cfn<void,address,u32,NameBytes> fail, NameBytes name, NameBytes field) on cpu
    requires nonzero(fail) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, "类型 ");
    write_name(out, name);
    write_text(out, " 没有字段 ");
    write_name(out, field);
    fail_buffer(context, fail, 225, out);
}

enum Stage:u32 { Start=0; Arguments=1; Count=2; };
struct Cursor {
    Node node;
    Reference source;
    u64 types;
    u64 count;
    u64 index;
    u32 code;
    u32 canonical;
    Stage stage;
};

void push_reference(inout TraversalStack stack,Node node,Reference source) on cpu {
    let state=traversal_append(stack,size_of<Cursor>());
    unsafe_position<Cursor>(state)=Cursor(node,source,0u64,0u64,0u64,232,0,Stage::Start);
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
                cursor.types=1u64;cursor.count=2u64;cursor.code=238;
            }else if(cursor.source.kind==BuiltinKind::Result){
                cursor.types=2u64;cursor.count=2u64;cursor.code=269;
            }else if(cursor.source.kind==BuiltinKind::Owned){
                cursor.types=1u64;cursor.count=2u64;cursor.code=224;
            }else if(cursor.source.kind==BuiltinKind::Task||cursor.source.kind==BuiltinKind::TaskStartError){
                cursor.types=1u64;cursor.count=1u64;cursor.code=224;
            }else if(cursor.source.kind==BuiltinKind::Void||cursor.source.kind==BuiltinKind::Never){
                cursor.code=228;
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
                fail_arity(context,host.fail,cursor.code,cursor.source.name,cursor.count,cursor.source.arguments);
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
                    fail_static(context,host.fail,224,"owned<T,F>需要载荷类型与静态释放函数");
                    return Need::Failed();
                }
                if(argument.wrappers!=0||argument.arguments!=0u64){
                    fail_static(context,host.fail,224,"释放函数由载荷推导泛型，声明处使用函数名称");
                    return Need::Failed();
                }
                if(!host.append_release(context,cursor.node.output,argument.reference)){return Need::Failed();}
            }else if(index<cursor.types){
                if(address_bits(argument.reference)==0u64){
                    fail_static(context,host.fail,cursor.code,"此位置需要类型实参");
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

bool member_is<const N:u32 in {2,3,6}>(NameBytes name,read array<u8,N> expected) on cpu {
    if (name.length!=u64(N)) { return false; }
    for (index in 0..N) {
        u8 actual=unsafe_position<u8>(unsafe_address(address_bits(name.bytes)+u64(index)));
        if (actual!=expected[index]) { return false; }
    }
    return true;
}

extern "C" bool contract_path_start(BuiltinKind kind,u32 wrappers,u64 remaining,
    address error_context,cfn<void,address,u32,NameBytes> fail) on cpu requires nonzero(fail) {
    if (kind==BuiltinKind::CFunction && wrappers==0) {
        fail_static(error_context,fail,remaining==0u64 ? 148 : 225,
            "函数签名没有数值运算或字段；原生地址通过function_address显式取得");
        return false;
    }
    return true;
}

PathAction variant_path(bool tail,address error_context,cfn<void,address,u32,NameBytes> fail) on cpu
    requires nonzero(fail) {
    if (tail) {
        fail_static(error_context,fail,225,"变体条件没有后续字段");
        return PathAction::Failed;
    }
    return PathAction::Variant;
}

extern "C" PathAction contract_path_next(address path,PathInput input,address context,
    cfn<u32,address,address> record,address selected,address error_context,
    cfn<void,address,u32,NameBytes> fail) on cpu requires nonzero(record) requires nonzero(fail) {
    ContractPath cursor=unsafe_position<ContractPath>(path);
    SignatureNode declaration=SignatureNode(StorageView(address(),0u64,address(),0u64,address(),0u64),0u64);
    if (cursor.index==cursor.count) {
        if (record(context,address_of(declaration))!=0) {
            let node=unsafe_position<RecordNode>(unsafe_address(address_bits(declaration.storage.nodes)+declaration.offset));
            if (node.enumeration.present==0) {
                fail_static(error_context,fail,147,"结构体和资源视图不能作为数值进行运算");
                return PathAction::Failed;
            }
        }
        return PathAction::Layout;
    }

    bool tail=cursor.index+1u64<cursor.count;
    if (((input.wrappers&1)!=0 || input.kind==BuiltinKind::Array) && member_is(input.field,"length")) {
        if (tail) {
            fail_static(error_context,fail,225,"长度值没有后续字段");
            return PathAction::Failed;
        }
        return PathAction::Length;
    }
    if (input.kind==BuiltinKind::Result && (member_is(input.field,"Ok") || member_is(input.field,"Err"))) {
        return variant_path(tail,error_context,fail);
    }
    if (input.builtin!=0) { return PathAction::Builtin; }

    if (record(context,address_of(declaration))==0) {
        fail_missing_type(error_context,fail,input.type_name);
        return PathAction::Failed;
    }
    match (record_member(declaration,input.field.bytes,input.field.length)) {
        RecordMember::Missing() {
            fail_missing_field(error_context,fail,input.type_name,input.field);
            return PathAction::Failed;
        }
        RecordMember::Variant() { return variant_path(tail,error_context,fail); }
        RecordMember::Field(field) {
            unsafe_position<TypeRef>(selected)=field;
            unsafe_position<ContractPath>(path).index=cursor.index+1u64;
            return PathAction::Specialize;
        }
    }
}

extern "C" bool contract_path_bindings(usize types,usize values,address context,
    cfn<u32,address,usize> add_type,cfn<u32,address,usize> add_value,
    address error_context,cfn<void,address,u32,NameBytes> fail) on cpu
    requires nonzero(add_type) requires nonzero(add_value) requires nonzero(fail) {
    usize index=0u64;
    while(index<types){
        if(add_type(context,index)==0){
            fail_static(error_context,fail,232,"此记录参数需要类型实参");
            return false;
        }
        index+=1u64;
    }
    index=0u64;
    while(index<values){
        if(add_value(context,index)==0){
            fail_static(error_context,fail,235,"const实参需要u32编译期表达式");
            return false;
        }
        index+=1u64;
    }
    return true;
}
