module codec.ir_dataflow;

struct AtomicRegisterOperand { AtomicOperation kind; usize source; };
struct AtomicCompareOperands { AtomicOperation kind; usize expected; usize desired; u32 failure; };

extern "C" View inspect_atomic_operation(address operation) on cpu {
    AtomicOperation kind=unsafe_position<AtomicOperation>(operation);
    Span empty_span=Span(address(),0u64,0u64);
    Node empty_node=Node(address(),0);
    View output=View(u32(kind),0u64,0u64,0u64,0u64,empty_span,empty_span,empty_node,empty_node);
    if(kind==AtomicOperation::CompareExchange){
        address expected=address_of(unsafe_position<AtomicCompareOperands>(operation).expected);
        address desired=address_of(unsafe_position<AtomicCompareOperands>(operation).desired);
        address failure=address_of(unsafe_position<AtomicCompareOperands>(operation).failure);
        output.a=unsafe_position<usize>(expected);
        output.b=unsafe_position<usize>(desired);
        output.c=usize(unsafe_position<u32>(failure));
    }else if(kind!=AtomicOperation::Load){
        address source=address_of(unsafe_position<AtomicRegisterOperand>(operation).source);
        output.a=unsafe_position<usize>(source);
    }
    return output;
}

extern "C" u32 atomic_effect(address operation) on cpu {
    AtomicOperation kind=unsafe_position<AtomicOperation>(operation);
    if(kind==AtomicOperation::Load){return 1;}
    if(kind==AtomicOperation::Store){return 2;}
    return 3;
}

bool atomic_order_matches(address bytes,read array<u8,7> name) on cpu {
    for(index in 0..7){
        if(unsafe_position<u8>(unsafe_address(address_bits(bytes)+u64(index)))!=name[index]){return false;}
    }
    return true;
}

extern "C" u32 atomic_order_from_name(address bytes,usize length) on cpu {
    if(length!=7u64){return 0;}
    if(atomic_order_matches(bytes,"relaxed")){return 1;}
    if(atomic_order_matches(bytes,"acquire")){return 2;}
    if(atomic_order_matches(bytes,"release")){return 3;}
    if(atomic_order_matches(bytes,"acq_rel")){return 4;}
    return 0;
}

usize word_at(Span span,usize index) on cpu {
 return unsafe_position<usize>(unsafe_address(address_bits(span.data)+u64(index)*u64(span.stride)));
}
Node node_at(Span span,usize index,u32 kind) on cpu {
 return Node(unsafe_address(address_bits(span.data)+u64(index)*u64(span.stride)),kind);
}

u32 register_scalar(Span registers, usize index, Host host) on cpu requires nonzero(host.inspect) {
    let position = SpanIndex(registers,index);
    return host.inspect(Node(address_of(position),N_SCALAR_AT)).tag;
}

u32 texture_elements(View texture) on cpu {
    return texture.tag == 0 ? 1 : u32(texture.a);
}

extern "C" u32 texture_binding_elements(Node texture, Host host) on cpu requires nonzero(host.inspect) {
    return texture_elements(host.inspect(texture));
}

extern "C" usize texture_slot_count(Span textures, usize prefix, Host host) on cpu requires nonzero(host.inspect) {
    usize slot = 0u64;
    usize index = 0u64;
    while (index < prefix) {
        slot += u64(texture_elements(host.inspect(node_at(textures, index, N_TEXTURE_BINDING))));
        index += 1u64;
    }
    return slot;
}

extern "C" u32 texture_indexing(Span textures, Host host) on cpu requires nonzero(host.inspect) {
    usize index = 0u64;
    while (index < textures.count) {
        if (host.inspect(node_at(textures, index, N_TEXTURE_BINDING)).tag != 0) { return 1; }
        index += 1u64;
    }
    return 0;
}

extern "C" u32 visit_span(Span values,address context,cfn<u32,address,usize> visit) on cpu requires nonzero(visit) {
 usize index=0u64;
 while(index<values.count){if(visit(context,word_at(values,index))==0){return 0;}index+=1u64;}
 return 1;
}
u32 visit_stride(Node source,Host host,address context,cfn<u32,address,usize> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit) {
 View value=host.inspect(source);
 return value.tag==1 ? visit_span(value.first,context,visit) : 1;
}
u32 visit_indexed(Node source,Host host,address context,cfn<u32,address,usize> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit) {
 View value=host.inspect(source);
 if(value.tag==0||value.tag==3){return visit(context,value.b);}
 if(visit_span(value.first,context,visit)==0){return 0;}
 if(value.tag==1&&visit_stride(value.left,host,context,visit)==0){return 0;}
 return visit(context,value.a);
}
extern "C" u32 visit_reference(Node source,Host host,address context,cfn<u32,address,usize> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit) {
 View value=host.inspect(source);
 if(visit_span(value.first,context,visit)==0){return 0;}
 View storage=host.inspect(value.left);
 return storage.tag==1 ? visit_indexed(storage.left,host,context,visit) : 1;
}
u32 visit_call(Node source,Host host,address context,cfn<u32,address,usize> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit) {
 View value=host.inspect(source);View target=host.inspect(value.left);
 if(target.tag==2&&visit(context,target.a)==0){return 0;}
 usize index=0u64;
 while(index<value.first.count){
  View argument=host.inspect(node_at(value.first,index,N_ARGUMENT));
  if(argument.tag==0){
   if(visit_span(argument.first,context,visit)==0){return 0;}
   if(address_bits(argument.left.data)!=0u64){
    View borrow=host.inspect(argument.left);
    if(visit_span(borrow.first,context,visit)==0){return 0;}
    if(visit_span(borrow.second,context,visit)==0){return 0;}
   }
  }else if(visit_reference(argument.left,host,context,visit)==0){return 0;}
  index+=1u64;
 }
 return 1;
}
extern "C" u32 visit_instruction(View value,Host host,address context,cfn<u32,address,usize> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit) {
 u32 kind=value.tag;u32 continued=1;
 if(kind==OP_INVOKE){continued=visit_call(value.left,host,context,visit);}
 else if(kind==OP_RAISE){continued=visit(context,value.a);}
 else if(kind==OP_FUNCTION_ADDRESS){
  View target=host.inspect(value.left);continued=target.tag==2 ? visit(context,target.a) : 1;
 }else if(kind==OP_POSITION_ADDRESS){continued=visit_reference(value.left,host,context,visit);}
 else if(kind==OP_TEXTURE_SAMPLE||kind==OP_TEXTURE_FETCH){
  continued=visit_span(value.second,context,visit);
  if(continued!=0){continued=visit(context,value.a);}
 }else if(kind==OP_TEXTURE_STORE){
  continued=visit_span(value.first,context,visit);
  if(continued!=0){continued=visit_span(value.second,context,visit);}
 }else if(kind==OP_TEXTURE_READ){
  continued=visit_span(value.first,context,visit);
  if(continued!=0){continued=visit(context,value.b);}
 }else if(kind==OP_TEXTURE_SIZE){continued=visit(context,value.a);}
 else if(kind==OP_APPEND||kind==OP_TILE_PUBLISH){continued=visit_span(value.first,context,visit);}
 else if(kind==OP_ATOMIC){
  View op=host.inspect(value.right);
  let operation=AtomicOperation(op.tag);
  if(operation!=AtomicOperation::Load){
   continued=visit(context,op.a);
   if(continued!=0&&operation==AtomicOperation::CompareExchange){continued=visit(context,op.b);}
  }
  if(continued!=0){continued=visit_indexed(value.left,host,context,visit);}
  if(continued!=0){continued=visit_span(value.second,context,visit);}
 }else if(kind==OP_RAY_QUERY){
  continued=visit_span(value.second,context,visit);
  if(continued!=0){View direction=host.inspect(value.left);continued=visit_span(direction.first,context,visit);}
  if(continued!=0){continued=visit(context,value.a);}
  if(continued!=0){continued=visit(context,value.b);}
  if(continued!=0&&value.right.data!=address()){
   continued=visit(context,unsafe_position<usize>(value.right.data));
  }
 }else if(kind==OP_LOAD_INDEXED||kind==OP_STORE_INDEXED){
  continued=visit_indexed(value.left,host,context,visit);
  if(continued!=0){continued=visit(context,kind==OP_LOAD_INDEXED ? value.b : value.a);}
  if(continued!=0&&kind==OP_STORE_INDEXED){continued=visit(context,value.b);}
 }else if(kind==OP_STORE_LOCAL||kind==OP_PRINT){continued=visit(context,value.b);}
 else if(kind==OP_LOAD_LOCAL_INDEXED){continued=visit(context,value.d);}
 else if(kind==OP_LOAD||kind==OP_TILE_LOAD){continued=visit(context,value.c);}
 else if(kind==OP_STORE_LOCAL_INDEXED||kind==OP_STORE){
  continued=visit(context,kind==OP_STORE_LOCAL_INDEXED ? value.c : value.b);
  if(continued!=0){continued=visit(context,value.d);}
 }else if(kind==OP_SUBGROUP){
  continued=visit_span(value.first,context,visit);
  if(continued!=0){continued=visit_span(value.second,context,visit);}
 }else if(kind==OP_VIEW_LOAD){
  continued=visit_span(value.first,context,visit);
  if(continued!=0){continued=visit_stride(value.left,host,context,visit);}
  if(continued!=0){continued=visit(context,value.b);}
 }else if(kind==OP_UNARY||kind==OP_CAST){continued=visit(context,value.b);}
 else if(kind==OP_INTEGER_DIVIDE){
  continued=visit(context,value.a);
  if(continued!=0){View divisor=host.inspect(value.left);if(divisor.tag==1){continued=visit(context,divisor.a);}}
 }else if(kind==OP_BINARY){
  continued=visit(context,value.b);
  if(continued!=0){continued=visit(context,value.c);}
 }else if(kind==OP_MATH){continued=visit_span(value.first,context,visit);}
 else if(kind==OP_SELECT_VALUE){
  continued=visit(context,value.b);
  if(continued!=0){continued=visit(context,value.c);}
  if(continued!=0){continued=visit(context,value.d);}
 }else if(kind==OP_BRANCH||kind==OP_LOOP_VALUE){continued=visit(context,value.a);}
 if(continued!=0&&(kind==OP_TEXTURE_BINDING_ADDRESS||kind==OP_TEXTURE_SAMPLE||kind==OP_TEXTURE_FETCH
    ||kind==OP_TEXTURE_SIZE||kind==OP_TEXTURE_LEVELS||kind==OP_TEXTURE_ADDRESS
    ||kind==OP_TEXTURE_FORMAT||kind==OP_TEXTURE_READ||kind==OP_TEXTURE_STORE)){
  View texture=host.inspect(value.left);continued=visit_span(texture.first,context,visit);
  if(continued!=0){continued=visit_span(texture.second,context,visit);}
 }
 return continued;
}
extern "C" u32 operands(Node source,Host host,address context,cfn<u32,address,usize> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit) {
 if(source.kind==N_CALL){return visit_call(source,host,context,visit);}
 if(source.kind==N_REFERENCE){return visit_reference(source,host,context,visit);}
 if(source.kind==N_INDEXED){return visit_indexed(source,host,context,visit);}
 if(source.kind==N_STRIDE){return visit_stride(source,host,context,visit);}
 return visit_instruction(host.inspect(source),host,context,visit);
}

void visit_calls(Span code, cfn<MutableCallFields,address> fields, address context,
    cfn<void,address,address,u32> visit, u32 cleanup) on cpu
    requires nonzero(fields) requires nonzero(visit) {
    usize index=0u64;
    while (index<code.count) {
        let position=unsafe_address(address_bits(code.data)+index*code.stride);
        let item=fields(position);
        if (item.call!=0) { visit(context,position,cleanup); }
        if (item.first.count!=0u64) { visit_calls(item.first,fields,context,visit,cleanup|item.cleanup); }
        if (item.second.count!=0u64) { visit_calls(item.second,fields,context,visit,cleanup); }
        index+=1u64;
    }
}

extern "C" void visit_mutable_calls(Span code, cfn<MutableCallFields,address> fields, address context,
    cfn<void,address,address,u32> visit) on cpu requires nonzero(fields) requires nonzero(visit) {
    visit_calls(code,fields,context,visit,0);
}

struct NativeRegister { u32 tag; usize register; };
struct NativeLocal { u32 tag; usize first; usize second; };
struct NativeLocalIndexedStore { u32 tag; usize base; usize length; usize index; u32 word; usize value; };
struct NativeConstant { u32 tag; usize dst; u8 scalar; u64 bits; };
struct NativeBinary { u32 tag; usize dst; u32 operation; u8 comparison; usize left; usize right; };
struct NativeUnary { u32 tag; usize dst; u8 operation; usize source; };
struct NativeUniform { u32 tag; usize dst; u32 slot; };
struct NativeBoundLoad { u32 tag; usize dst; usize binding; usize index; u32 word; };
struct NativeBoundStore { u32 tag; usize binding; usize index; u32 word; usize value; };
struct NativeBranch { u32 tag; usize test; };
struct NativeSelect { u32 tag; usize dst; usize condition; usize yes; usize no; };

usize emit_constant(NativeEmitter code,u8 scalar,u64 bits) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    let dst=code.reg(code.context,scalar);
    write_constant(code.output,dst,scalar,bits);
    code.emit(code.context,code.output);
    return dst;
}
usize emit_comparison(NativeEmitter code,u8 comparison,usize left,usize right) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    let dst=code.reg(code.context,NATIVE_BOOL);
    write_binary(code.output,dst,NATIVE_COMPARE,comparison,left,right);
    code.emit(code.context,code.output);
    return dst;
}
usize emit_select_word(NativeEmitter code,usize condition,usize yes,usize no) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    let dst=code.reg(code.context,NATIVE_U32);
    write_select(code.output,dst,condition,yes,no);
    code.emit(code.context,code.output);
    return dst;
}

void write_raise(address output,usize error) on cpu {
    write_register(output,OP_RAISE,error);
}
void write_exit(address output) on cpu {
    unsafe_position<u32>(output)=OP_EXIT_VALUE;
}

void write_scope(address output,address body,cfn<void,address,address> take) on cpu requires nonzero(take) {
    unsafe_position<u32>(output)=OP_SCOPE;
    take(body,unsafe_address(address_bits(output)+8u64));
}

void write_local(address output,u32 operation,usize first,usize second) on cpu {
    unsafe_position<NativeLocal>(output)=NativeLocal(operation,first,second);
}
void write_cast(address output,usize dst,usize source) on cpu {
    unsafe_position<NativeLocal>(output)=NativeLocal(OP_CAST,dst,source);
}

void write_local_indexed_store(address output,usize base,usize length,usize index,u32 word,usize value) on cpu {
    unsafe_position<NativeLocalIndexedStore>(output)=NativeLocalIndexedStore(OP_STORE_LOCAL_INDEXED,base,length,index,word,value);
}

void write_constant(address output,usize dst,u8 scalar,u64 bits) on cpu {
    unsafe_position<NativeConstant>(output)=NativeConstant(OP_CONSTANT,dst,scalar,bits);
}
void write_binary(address output,usize dst,u32 operation,u8 comparison,usize left,usize right) on cpu {
    unsafe_position<NativeBinary>(output)=NativeBinary(OP_BINARY,dst,operation,comparison,left,right);
}
void write_unary(address output,usize dst,u8 operation,usize source) on cpu {
    unsafe_position<NativeUnary>(output)=NativeUnary(OP_UNARY,dst,operation,source);
}
void write_select(address output,usize dst,usize condition,usize yes,usize no) on cpu {
    unsafe_position<NativeSelect>(output)=NativeSelect(OP_SELECT_VALUE,dst,condition,yes,no);
}
void write_register(address output,u32 tag,usize reg) on cpu {
    unsafe_position<NativeRegister>(output)=NativeRegister(tag,reg);
}
void write_uniform(address output,usize dst,u32 slot) on cpu {
    unsafe_position<NativeUniform>(output)=NativeUniform(OP_UNIFORM,dst,slot);
}
void write_bound_load(address output,usize dst,usize binding,usize index,u32 word) on cpu {
    unsafe_position<NativeBoundLoad>(output)=NativeBoundLoad(OP_LOAD,dst,binding,index,word);
}
void write_bound_store(address output,usize binding,usize index,u32 word,usize value) on cpu {
    unsafe_position<NativeBoundStore>(output)=NativeBoundStore(OP_STORE,binding,index,word,value);
}
extern "C" void write_branch(address output,usize test,NativeBlocks blocks) on cpu requires nonzero(blocks.take) {
    unsafe_position<NativeBranch>(output)=NativeBranch(OP_BRANCH,test);
    u64 first=address_bits(output)+16u64;
    blocks.take(blocks.first,unsafe_address(first));
    blocks.take(blocks.second,unsafe_address(first+blocks.bytes));
}
void write_loop(address output,usize test,NativeBlocks blocks) on cpu requires nonzero(blocks.take) {
    unsafe_position<u32>(output)=OP_LOOP_VALUE;
    u64 first=address_bits(output)+8u64;
    u64 test_at=first+blocks.bytes;
    blocks.take(blocks.first,unsafe_address(first));
    unsafe_position<usize>(unsafe_address(test_at))=test;
    blocks.take(blocks.second,unsafe_address(test_at+8u64));
}

struct NativeAppend { u32 tag; usize accepted; usize target; NativeAppendCount count; };
extern "C" usize emit_append_ir(NativeEmitter emitter,usize target,NativeAppendCount count,address fields,cfn<void,address,address> take_fields) on cpu
 requires nonzero(emitter.reg) requires nonzero(emitter.emit) requires nonzero(take_fields) {
    usize accepted=emitter.reg(emitter.context,NATIVE_BOOL);
    unsafe_position<NativeAppend>(emitter.output)=NativeAppend(OP_APPEND,accepted,target,count);
    take_fields(fields,unsafe_address(address_bits(emitter.output)+size_of<NativeAppend>()));
    emitter.emit(emitter.context,emitter.output);
    return accepted;
}
extern "C" void emit_clear_prefix_ir(address context,address output,cfn<void,address,address> emit,usize binding,u32 word,u64 bits) on cpu
 requires nonzero(emit) {
    write_constant(output,0u64,NATIVE_U32,bits);
    emit(context,output);
    write_bound_store(output,binding,0u64,word,0u64);
    emit(context,output);
}

void write_call(address output, usize payload_offset, address context, cfn<void,address,address> take) on cpu
    requires nonzero(take) {
    unsafe_position<u32>(output) = OP_INVOKE;
    take(context, unsafe_address(address_bits(output) + payload_offset));
}

extern "C" usize native_function_address(NativeEmitter code, address target, cfn<void,address,address> take) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(take) {
    usize register = code.reg(code.context, NATIVE_U64);
    write_register(code.output, OP_FUNCTION_ADDRESS, register);
    take(target, unsafe_address(address_bits(code.output) + size_of<NativeRegister>()));
    code.emit(code.context, code.output);
    return register;
}

extern "C" CallInputSpan call_input_span(inout usize offset, usize components, u32 reference) on cpu {
    usize count = reference != 0 ? 2u64 : components;
    usize first = offset;
    offset += count;
    return CallInputSpan(first, count);
}
