module bootstrap.c_function;
import blink.windows.native_rows;
import codec.condition_tree;
import codec.value_wire;

bool word<const N:u32 in {4,5,6}>(Text text,read array<u8,N> name) on cpu {
    if(text.length!=u64(N)){return false;}
    for(index in 0..N){
        if(unsafe_position<u8>(unsafe_address(address_bits(text.bytes)+u64(index)))!=name[index]){return false;}
    }
    return true;
}
FunctionSource function_source(SignatureNode source) on cpu {
    return FunctionSource(source.storage.nodes,unsafe_address(address_bits(source.storage.nodes)+source.offset));
}

SelectedType declared_result(FunctionSource source) on cpu {
    return SelectedType(unsafe_position<FunctionNode>(source.declaration).result,
        unsafe_position<FunctionNode>(source.declaration).span);
}

address declared_parameter(FunctionSource source,u64 index) on cpu {
    let rows=unsafe_position<FunctionNode>(source.declaration).params;
    let nodes=address_bits(source.nodes);
    let offset=unsafe_position<u64>(unsafe_address(nodes+rows.offset+index*size_of<u64>()));
    return unsafe_address(nodes+offset);
}

BindingCursor binding_start(address source,u64 count,u32 mode,FunctionSource declaration) on cpu {
    BindingCursor cursor;
    cursor.source=source;cursor.current=source;cursor.count=count;cursor.index=0u64;
    cursor.access=0;cursor.mode=mode;cursor.stage=0;
    cursor.declaration=declaration;
    cursor.selected=SelectedType(TypeRef(0u64),bootstrap.ast_storage::Span(0u64,0u64));
    return cursor;
}
extern "C" BindingCursor reference_start(address source,u64 count) on cpu {
    return binding_start(source,count,0,FunctionSource(address(),address()));
}
extern "C" BindingCursor declaration_start(SignatureNode source) on cpu {
    let declaration=function_source(source);
    return binding_start(address(),unsafe_position<FunctionNode>(declaration.declaration).params.count,1,declaration);
}
extern "C" BindingNeed binding_step(inout BindingCursor cursor,cfn<Type,address,u64> argument) on cpu
    requires nonzero(argument) {
    if(cursor.stage==0){
        if(cursor.mode==0){
            if(cursor.count==0u64){return BindingNeed::Failed(Problem::MissingResult);}
            Type result=argument(cursor.source,0u64);
            cursor.current=result.reference;
            if(address_bits(cursor.current)==0u64){return BindingNeed::Failed(Problem::TypeArgument);}
        }else{
            cursor.selected=declared_result(cursor.declaration);
        }
        cursor.stage=1;
        return BindingNeed::Result();
    }
    if(cursor.stage==1){
        if(cursor.mode==0){cursor.index=1u64;}
        cursor.stage=2;
    }
    if(cursor.stage==3){cursor.index+=1u64;cursor.stage=2;}
    if(cursor.index<cursor.count){
        if(cursor.mode==0){
            Type value=argument(cursor.source,cursor.index);
            Access access=Access::Value;
            if(address_bits(value.reference)==0u64){return BindingNeed::Failed(Problem::TypeArgument);}
            if(value.wrappers==0){
                if(word(value.name,"read")){access=Access::Read;}
                else if(word(value.name,"write")){access=Access::Write;}
                else if(word(value.name,"inout")){access=Access::InOut;}
                else if(word(value.name,"atomic")){access=Access::Atomic;}
            }
            if(access!=Access::Value){
                if(value.arguments!=1u64){return BindingNeed::Failed(Problem::Position);}
                value=argument(value.reference,0u64);
                if(address_bits(value.reference)==0u64){return BindingNeed::Failed(Problem::Position);}
            }
            cursor.current=value.reference;
            cursor.access=u32(access);
        }else{
            let parameter=declared_parameter(cursor.declaration,cursor.index);
            cursor.selected=SelectedType(unsafe_position<ParamNode>(parameter).ty,unsafe_position<ParamNode>(parameter).span);
            cursor.access=unsafe_position<ParamNode>(parameter).access;
        }
        cursor.stage=3;
        return BindingNeed::Parameter();
    }
    return BindingNeed::Done();
}
extern "C" bool ordinary_declaration_source(Type source,codec.value_format::Host types) on cpu
    requires nonzero(types.type_name) requires nonzero(types.argument) {
    return (source.wrappers&5)==0
        && source_basic_kind(source.reference,types)!=SourceBasicKind::Acceleration
        && source_texture(source.reference,1,types).kind==SourceTextureKind::Missing;
}

extern "C" SignatureCursor signature_start(u64 count,address source) on cpu {
    SignatureCursor cursor;
    cursor.declaration=FunctionSource(address(),address());
    cursor.count=count;
    if(source!=address()){
        cursor.declaration=function_source(unsafe_position<SignatureNode>(source));
        cursor.count=unsafe_position<FunctionNode>(cursor.declaration.declaration).params.count;
    }
    cursor.index=0u64;
    cursor.layout.dataset=0;cursor.layout.owned=0;cursor.layout.views=0;cursor.layout.empty=0;
    cursor.access=0;cursor.stage=0;cursor.never=0;
    cursor.selected=SelectedType(TypeRef(0u64),bootstrap.ast_storage::Span(0u64,0u64));
    return cursor;
}
extern "C" SignatureNeed signature_step(inout SignatureCursor cursor,ResultShape result,address context,SignatureHost host) on cpu
    requires nonzero(host.append_value) requires nonzero(host.append_reference)
    requires nonzero(host.use_result) {
    if(cursor.stage==1||cursor.stage==3){
        let value=cursor.layout;
        if(value.dataset!=0||value.owned!=0){return SignatureNeed::Failed(Problem::Resource);}
        if(value.views!=0||value.empty!=0){return SignatureNeed::Failed(Problem::EmptyOrView);}
        if(cursor.stage==3){
            host.use_result(context);
            return SignatureNeed::Done();
        }
        if(cursor.access==0){host.append_value(context);}
        else{host.append_reference(context,cursor.access);}
        cursor.index+=1u64;cursor.stage=0;
    }
    if(cursor.stage==0){
        if(cursor.index<cursor.count){
            if(cursor.declaration.nodes!=address()){
            let parameter=declared_parameter(cursor.declaration,cursor.index);
            cursor.selected=SelectedType(unsafe_position<ParamNode>(parameter).ty,unsafe_position<ParamNode>(parameter).span);
            cursor.access=unsafe_position<ParamNode>(parameter).access;
        }
        cursor.stage=1;return SignatureNeed::Parameter();
        }
        if(cursor.declaration.nodes!=address()){cursor.selected=declared_result(cursor.declaration);}
        cursor.stage=2;return SignatureNeed::ResultName();
    }
    bool plain=result.arguments==0u64&&result.wrappers==0;
    bool never=plain&&(result.decorations&3)==0&&word(result.name,"never");
    bool empty=(result.declaration!=0||(plain&&result.decorations==0))&&word(result.name,"void");
    cursor.never=never?1:0;
    if(!never&&!empty){cursor.stage=3;return SignatureNeed::Result();}
    return SignatureNeed::Done();
}

extern "C" NamedStep named_reference_step(NamedCursor cursor,NamedFacts facts) on cpu {
 NamedCursor c=cursor;
 if(c.phase==0){c.phase=1;return NamedStep(c,NamedNeed::Resolve);}
 if(c.phase==1){if(facts.present==0){return NamedStep(c,NamedNeed::Unknown);}c.phase=2;return NamedStep(c,NamedNeed::CAbi);}
 if(c.phase==2){if(facts.c_abi==0){return NamedStep(c,NamedNeed::InvalidAbi);}c.phase=3;return NamedStep(c,NamedNeed::Arguments);}
 if(c.phase==3){c.phase=4;return NamedStep(c,NamedNeed::Instance);}
 if(c.phase==4){c.phase=5;return NamedStep(c,NamedNeed::Bind);}
 return NamedStep(c,NamedNeed::Complete);
}
bool reference_same_text(Text left,Text right) on cpu {
 if(left.length!=right.length){return false;}u64 i=0u64;
 while(i<left.length){if(unsafe_position<u8>(unsafe_address(address_bits(left.bytes)+i))!=unsafe_position<u8>(unsafe_address(address_bits(right.bytes)+i))){return false;}i+=1u64;}
 return true;
}
void rename_argument(address value,u64 index,u64 end,cfn<void,address,Text,u64> rename) on cpu
 requires nonzero(rename) {
    array<u8,28> bytes;
    u64 storage=address_bits(address_of(bytes[0]));
    u64 begin=28u64;
    u64 remaining=index;
    while(begin==28u64 || remaining!=0u64){
        begin-=1u64;
        unsafe_position<u8>(unsafe_address(storage+begin))=u8(48u64+remaining%10u64);
        remaining/=10u64;
    }
    array<u8,8> prefix="argument";
    begin-=8u64;
    for(i in 0..8){
        unsafe_position<u8>(unsafe_address(storage+begin+u64(i)))=prefix[i];
    }
    rename(value,Text(unsafe_address(storage+begin),28u64-begin),end);
}
void reference_name(address value,address parameters,u64 parameter_count,
 cfn<Text,address> read_name,cfn<void,address,Text,u64> rename) on cpu
 requires nonzero(read_name) requires nonzero(rename) {
 Text name=read_name(value);u64 base=0u64;
 while(base<name.length){if(unsafe_position<u8>(unsafe_address(address_bits(name.bytes)+base))==u8(46)){break;}base+=1u64;}
 Text root=Text(name.bytes,base);u64 index=0u64;
 while(index<parameter_count){
  Text param=unsafe_position<Text>(unsafe_address(address_bits(parameters)+index*size_of<Text>()));
  if(reference_same_text(root,param)){u64 end=base;if(base<name.length&&base+1u64==name.length){end=name.length;}rename_argument(value,index,end,rename);return;}
  index+=1u64;
 }
}
void rename_condition_name(address node, Bytes name, address parameters, u64 parameter_count) on cpu {
 u64 base = 0u64;
 while (base < name.count) {
  if (unsafe_position<u8>(unsafe_address(address_bits(name.data) + base)) == u8(46)) { break; }
  base += 1u64;
 }
 Text root = Text(name.data, base);
 u64 index = 0u64;
 while (index < parameter_count) {
  Text param = unsafe_position<Text>(unsafe_address(address_bits(parameters) + index * size_of<Text>()));
  if (reference_same_text(root, param)) {
   u64 end = base;
   if (base < name.count && base + 1u64 == name.count) { end = name.count; }
   array<u8,28> bytes;
   u64 storage = address_bits(address_of(bytes[0]));
   u64 begin = 28u64;
   u64 remaining = index;
   while (begin == 28u64 || remaining != 0u64) {
    begin -= 1u64;
    unsafe_position<u8>(unsafe_address(storage + begin)) = u8(48u64 + remaining % 10u64);
    remaining /= 10u64;
   }
   array<u8,8> prefix = "argument";
   begin -= 8u64;
   for (i in 0..8) {
    unsafe_position<u8>(unsafe_address(storage + begin + u64(i))) = prefix[i];
   }
   rename_condition_prefix(node, Bytes(unsafe_address(storage + begin), 28u64 - begin), end);
   return;
  }
  index += 1u64;
 }
}
void push_cond_node(inout Rows stack, address node) on cpu {
 if (!reserve_one(stack, size_of<address>())) { abort_memory(); }
 unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>())) = node;
 stack.count += 1u64;
}
void reference_condition(address root, address parameters, u64 parameter_count) on cpu {
 Rows stack = empty_rows();
 push_cond_node(stack, root);
 while (stack.count > 0u64) {
  stack.count -= 1u64;
  address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
  Condition node = inspect_condition(cur);
  if (node.kind == 0) { rename_condition_name(cur, node.name, parameters, parameter_count); }
  else if (node.kind == 3 || node.kind == 4) { push_cond_node(stack, node.a); }
  else if (node.kind == 5) { push_cond_node(stack, node.b); push_cond_node(stack, node.a); }
 }
 free_bytes(stack.data);
}
extern "C" void reference_contracts(address context,address parameters,u64 parameter_count,
 cfn<ReferenceContract,address> next,
 cfn<void,address> append,
 cfn<Text,address> name,
 cfn<void,address,Text,u64> rename) on cpu
 requires nonzero(next) requires nonzero(append)
 requires nonzero(name) requires nonzero(rename) {
 ReferenceContract value=next(context);
 while(value.present!=0){
  if(value.predicate==1&&value.kind==0){reference_name(value.name,parameters,parameter_count,name,rename);append(context);}
  else if(value.predicate==2&&value.kind==1){append(context);}
  else if(value.predicate==3){reference_name(value.name,parameters,parameter_count,name,rename);reference_condition(value.condition,parameters,parameter_count);append(context);}
  value=next(context);
 }
}
extern "C" AddressStep address_value_step(AddressCursor cursor,AddressFacts facts) on cpu {
 AddressCursor c=cursor;
 if(c.phase==0){if(facts.cpu==0){return AddressStep(c,AddressNeed::BadTarget);}c.phase=1;return AddressStep(c,AddressNeed::Application);}
 if(c.phase==1){if(facts.application==0){return AddressStep(c,AddressNeed::BadTarget);}c.phase=2;return AddressStep(c,AddressNeed::Signature);}
 if(c.phase==2){c.phase=3;return AddressStep(c,AddressNeed::ExternalKind);}
 if(c.phase==3){c.phase=4;return AddressStep(c,facts.external!=0?AddressNeed::ExternalTarget:AddressNeed::NativeTarget);}
 if(c.phase==4){c.phase=6;return AddressStep(c,AddressNeed::Emit);}
 if(c.phase==6){c.phase=7;return AddressStep(c,AddressNeed::Declaration);}
 if(c.phase==7){c.phase=8;if(facts.declaration!=0){return AddressStep(c,AddressNeed::Reference);}}
 return AddressStep(c,AddressNeed::Complete);
}
