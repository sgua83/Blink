module codec.ir_dataflow;

struct AtomicRegisterOperand { AtomicOperation kind; usize source; };
struct AtomicCompareOperands { AtomicOperation kind; usize expected; usize desired; u32 failure; };

View inspect_atomic_operation(address operation) on cpu {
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
struct NativeBranchInst { u32 tag; usize condition; NativeList yes; NativeList no; };
struct NativeLoopInst { u32 tag; NativeList condition; usize test; NativeList body; };
struct NativeScopeInst { u32 tag; NativeList body; };
struct NativeCleanupInst { u32 tag; usize slot; NativeList body; address failure; };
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

NativeList take_native_list(address source) on cpu {
    NativeList value = unsafe_position<NativeList>(source);
    unsafe_position<NativeList>(source) = NativeList(address(), 0u64, 0u64);
    return value;
}

void write_scope(address output,address body) on cpu {
    unsafe_position<NativeScopeInst>(output)=NativeScopeInst(OP_SCOPE,take_native_list(body));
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
void write_branch(address output,usize test,address yes,address no) on cpu {
    unsafe_position<NativeBranchInst>(output)=NativeBranchInst(OP_BRANCH,test,take_native_list(yes),take_native_list(no));
}
void write_loop(address output,usize test,address condition,address body) on cpu {
    unsafe_position<NativeLoopInst>(output)=NativeLoopInst(OP_LOOP_VALUE,take_native_list(condition),test,take_native_list(body));
}

struct NativeAppend { u32 tag; usize accepted; usize target; NativeAppendCount count; NativeList values; };
extern "C" usize emit_append_ir(NativeEmitter emitter,usize target,NativeAppendCount count,NativeList fields) on cpu
 requires nonzero(emitter.reg) requires nonzero(emitter.emit) {
    usize accepted=emitter.reg(emitter.context,NATIVE_BOOL);
    unsafe_position<NativeAppend>(emitter.output)=NativeAppend(OP_APPEND,accepted,target,count,fields);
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


struct NativeCompaction { usize source; usize flags; u32 flag_word; usize target; usize count; u32 count_word; };

extern "C" u32 tile_op_operator(u8 op) on cpu {
    u32 v = u32(op);
    if (v <= 1) { return 0; }
    if (v == 2 || v == 4) { return 1; }
    if (v == 3 || v == 5) { return 2; }
    if (v == 6 || v == 9) { return 3; }
    if (v == 7 || v == 10) { return 4; }
    return 5;
}

extern "C" u32 tile_op_exclusive(u8 op) on cpu {
    u32 v = u32(op);
    return (v == 1 || v == 4 || v == 5 || v >= 9) ? 1 : 0;
}
struct NativeBinaryOp { u32 tag; u8 comparison; };
struct NativeMemoryAlias { u32 tag; usize first; usize second; };
struct NativeMemoryAccess { NativeMemoryAlias alias; u32 access; };
struct NativeDivision { u32 tag; usize first; usize second; };
struct NativeDivisor { u32 tag; u64 value; };

u8 source_byte(address bytes, usize index) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(bytes) + index));
}

extern "C" u32 binary_op_from_source(address bytes, usize length, u8 floating, u8 signed_int, address output) on cpu {
    u32 tag = 255;
    u8 cmp = u8(0);
    if (length == 1u64) {
        u8 a = source_byte(bytes, 0u64);
        if (a == u8(43)) { tag = floating != u8(0) ? 0 : 4; }
        else if (a == u8(45)) { tag = floating != u8(0) ? 1 : 5; }
        else if (a == u8(42)) { tag = floating != u8(0) ? 2 : 6; }
        else if (a == u8(47) && floating != u8(0)) { tag = 3; }
        else if (a == u8(60)) { tag = 7; cmp = u8(2); }
        else if (a == u8(62)) { tag = 7; cmp = u8(3); }
        else if (a == u8(38)) { tag = 8; }
        else if (a == u8(124)) { tag = 9; }
        else if (a == u8(94)) { tag = 10; }
    } else if (length == 2u64) {
        u8 a = source_byte(bytes, 0u64);
        u8 b = source_byte(bytes, 1u64);
        if (a == u8(61) && b == u8(61)) { tag = 7; cmp = u8(0); }
        else if (a == u8(33) && b == u8(61)) { tag = 7; cmp = u8(1); }
        else if (a == u8(60) && b == u8(61)) { tag = 7; cmp = u8(4); }
        else if (a == u8(62) && b == u8(61)) { tag = 7; cmp = u8(5); }
        else if (a == u8(60) && b == u8(60)) { tag = 11; }
        else if (a == u8(62) && b == u8(62)) { tag = signed_int != u8(0) ? 13 : 12; }
    }
    if (tag == 255) { return 0; }
    unsafe_position<NativeBinaryOp>(output) = NativeBinaryOp(tag, cmp);
    return 1;
}

View empty_view(u32 tag) on cpu {
    let empty_span = Span(address(), 0u64, 0u64);
    let empty_node = Node(address(), 0);
    return View(tag, 0u64, 0u64, 0u64, 0u64, empty_span, empty_span, empty_node, empty_node);
}

struct NativeLocalIndexedLoad { u32 tag; usize dst; usize base; usize len; usize index; u32 word; };
struct NativeIntegerDivide { u32 tag; NativeDivision result; usize src; NativeDivisor divisor; };
struct NativeDatasetBorrow { array<usize, 2> frame; usize handle; usize parameter; usize call; };
struct NativeCallStorage { u32 tag; usize base; usize len; };
struct NativeElementStride { u32 tag; array<usize, 2> words; };
struct NativeLoadIndexed { u32 tag; usize dst; usize offset; u32 word; };
struct NativeStoreIndexed { u32 tag; usize offset; usize value; u32 word; };
struct NativeViewLoad { u32 tag; usize dst; array<usize, 2> addr; usize index; u32 word; };
struct NativeTextureStore { u32 tag; array<usize, 2> coord; array<usize, 4> val; };
struct NativeSubgroup { u32 tag; usize dst; u32 op; NativeOptionalReg value; NativeOptionalReg argument; };
struct NativeMath { u32 tag; usize dst; u8 op; NativeList args; };
struct NativeTextureSource { usize binding; NativeOptionalReg element; NativeOptionalReg parameter; };
struct NativeTextureSample { u32 tag; array<usize, 4> result; NativeTextureSource texture; NativeList coordinate; usize lod; };
struct NativeTextureSize { u32 tag; NativeList result; NativeTextureSource texture; usize level; };
struct NativeTextureRead { u32 tag; usize dst; NativeTextureSource texture; NativeList coordinate; usize level; u8 width; };
struct NativeAtomicOpFull { u32 tag; usize expected; usize desired; u32 failure; };
struct NativeAtomicInst { u32 tag; NativeOptionalReg result; NativeOptionalReg offset; u32 word; u8 scalar; u32 order; NativeAtomicOpFull op; };
struct NativePublicationInst { u32 tag; NativePublication payload; };
struct NativeTileCollectiveInst { u32 tag; NativeTileCollective payload; };
struct NativeRayQuery { u32 tag; usize scene; array<usize, 3> origin; array<usize, 3> direction; usize minimum; usize maximum; NativeOptionalReg cull; };
struct NativeCallReference { NativeOptionalReg offset; u32 word; };
struct NativeIndexedData { u32 tag; usize owner; usize index; };
struct NativeIndexedView { u32 tag; array<usize, 2> addr; usize index; NativeElementStride stride; };
struct NativeIndexedPointer { u32 tag; array<usize, 2> addr; usize index; u32 stride; NativeList aliases; };

usize scalar_byte_size(u8 scalar) on cpu {
    if (scalar <= u8(3)) { return 4u64; }
    if (scalar <= u8(6)) { return 8u64; }
    if (scalar <= u8(8)) { return 1u64; }
    return 2u64;
}

usize scalar_is_signed(u8 scalar) on cpu {
    return (scalar == u8(2) || scalar == u8(5) || scalar == u8(8) || scalar == u8(10)) ? 1u64 : 0u64;
}

Span word_reg_regs(NativeList list) on cpu {
    if (list.count == 0u64) { return Span(address(), 0u64, size_of<NativeWordReg>()); }
    return Span(unsafe_address(address_bits(list.data) + 8u64), list.count, size_of<NativeWordReg>());
}

Span word_reg_words(NativeList list) on cpu {
    if (list.count == 0u64) { return Span(address(), 0u64, size_of<NativeWordReg>()); }
    return Span(list.data, list.count, size_of<NativeWordReg>());
}

View inspect_tile_publication(address payload) on cpu {
    let value = unsafe_position<NativePublication>(payload);
    View view = empty_view(OP_TILE_PUBLISH);
    view.a = value.tile;
    view.first = word_reg_regs(value.values);
    view.second = word_reg_words(value.values);
    view.left = Node(payload, 34);
    return view;
}

View inspect_tile_collective(address payload) on cpu {
    let value = unsafe_position<NativeTileCollective>(payload);
    View view = empty_view(OP_TILE_COLLECTIVE);
    view.a = value.tile;
    view.b = usize(tile_op_operator(value.op));
    view.c = usize(tile_op_exclusive(value.op));
    view.first = word_reg_regs(value.results);
    view.second = word_reg_words(value.results);
    view.left = Node(payload, 35);
    return view;
}

extern "C" View inspect_c_storage_node(Node node) on cpu {
    if (node.kind == N_DATASET_BORROW) {
        View view = empty_view(0);
        view.first = Span(address_of(unsafe_position<NativeDatasetBorrow>(node.data).frame[0]), 2u64, size_of<usize>());
        view.second = Span(address_of(unsafe_position<NativeDatasetBorrow>(node.data).handle), 1u64, size_of<usize>());
        return view;
    }
    if (node.kind == N_REFERENCE) {
        let value = unsafe_position<NativeCallReference>(node.data);
        View view = empty_view(0);
        view.a = usize(value.word);
        if (value.offset.present != 0) {
            view.first = Span(address_of(unsafe_position<NativeCallReference>(node.data).offset.value), 1u64, size_of<usize>());
        }
        view.left = Node(unsafe_address(address_bits(node.data) + size_of<NativeCallReference>()), N_STORAGE);
        return view;
    }
    if (node.kind == N_STORAGE) {
        let storage = unsafe_position<NativeCallStorage>(node.data);
        View view = empty_view(storage.tag);
        if (storage.tag == 0) { view.a = storage.base; view.b = storage.len; }
        else { view.left = Node(address_of(unsafe_position<NativeCallStorage>(node.data).base), N_INDEXED); }
        return view;
    }
    if (node.kind == N_INDEXED) {
        u32 tag = unsafe_position<u32>(node.data);
        View view = empty_view(tag);
        if (tag == 0 || tag == 3) {
            let value = unsafe_position<NativeIndexedData>(node.data);
            view.a = value.owner;
            view.b = value.index;
        } else if (tag == 1) {
            let value = unsafe_position<NativeIndexedView>(node.data);
            view.first = Span(address_of(unsafe_position<NativeIndexedView>(node.data).addr[0]), 2u64, size_of<usize>());
            view.a = value.index;
            view.left = Node(address_of(unsafe_position<NativeIndexedView>(node.data).stride), N_STRIDE);
        } else {
            let value = unsafe_position<NativeIndexedPointer>(node.data);
            view.first = Span(address_of(unsafe_position<NativeIndexedPointer>(node.data).addr[0]), 2u64, size_of<usize>());
            view.a = value.index;
            view.b = usize(value.stride);
            view.second = Span(value.aliases.data, value.aliases.count, size_of<NativeMemoryAlias>());
        }
        return view;
    }
    if (node.kind == N_TEXTURE) {
        let value = unsafe_position<NativeTextureSource>(node.data);
        View view = empty_view(0);
        view.a = value.binding;
        if (value.parameter.present != 0) {
            view.first = Span(address_of(unsafe_position<NativeTextureSource>(node.data).parameter.value), 1u64, size_of<usize>());
        }
        if (value.element.present != 0) {
            view.second = Span(address_of(unsafe_position<NativeTextureSource>(node.data).element.value), 1u64, size_of<usize>());
        }
        return view;
    }
    if (node.kind == N_STRIDE) {
        let stride = unsafe_position<NativeElementStride>(node.data);
        View view = empty_view(stride.tag);
        if (stride.tag == 0) { view.a = stride.words[0]; }
        else { view.first = Span(address_of(unsafe_position<NativeElementStride>(node.data).words[0]), 2u64, size_of<usize>()); }
        return view;
    }
    return empty_view(0);
}

struct NativeTyHead {
    u32 size;
    u32 align;
    NativeList components;
    NativeList values;
    NativeList fields;
    NativeList variants;
    address view_ty;
    address array_ty;
};
struct NativeBufferHead { u32 stride; NativeTyHead ty; };
struct NativeTileSource { u32 tag; usize binding; u32 word; };
struct NativeReduction { usize source; u32 source_word; usize target; u32 target_word; };
struct NativePrefixCount { usize binding; u32 word; };
struct NativeCallHead {
    NativeList arguments;
    NativeList memory;
    NativeList values;
    NativeOptionalReg error;
    address result_ty;
};
struct NativeCallArgValueHead { u32 tag; NativeList values; address dataset_borrow; };
struct NativeCallArgRefHead { u32 tag; u32 pad; u32 access; };
struct NativeValueCodeHead { NativeList code; NativeList registers; NativeList inputs; NativeList outputs; };
struct NativeOptionalU32 { u32 value; u32 present; };
struct NativeSorting { usize source; NativeList keys; usize target; };

View inspect_compaction(address data) on cpu {
    let value = unsafe_position<NativeCompaction>(data);
    View view = empty_view(7);
    view.a = value.source;
    view.b = value.target;
    view.c = value.flags;
    view.d = usize(value.flag_word);
    view.first = Span(address_of(unsafe_position<NativeCompaction>(data).count), 1u64, size_of<usize>());
    view.second = Span(address_of(unsafe_position<NativeCompaction>(data).count_word), 1u64, size_of<u32>());
    return view;
}

View inspect_tile(address data, DataflowLayout layout) on cpu {
    let source = unsafe_position<NativeTileSource>(data);
    View view = empty_view(source.tag);
    if (source.tag == 0) {
        view.a = source.binding;
        view.b = usize(source.word);
    }
    let ty = unsafe_position<NativeTyHead>(unsafe_address(address_bits(data) + layout.tile_ty_offset));
    view.first = Span(ty.components.data, ty.components.count, layout.component_size);
    view.c = usize(ty.size);
    return view;
}

View inspect_numeric_range(u32 tag, address fields_ptr, address ty_ptr, address op_ptr,
    Span head, DataflowLayout layout) on cpu {
    let fields = unsafe_position<NativeReduction>(fields_ptr);
    let ty = unsafe_position<NativeTyHead>(ty_ptr);
    View view = empty_view(tag);
    view.a = fields.source;
    view.b = fields.target;
    view.c = usize(fields.source_word);
    view.d = usize(fields.target_word);
    view.first = Span(ty.components.data, ty.components.count, layout.component_size);
    view.second = head;
    view.left = Node(ty_ptr, 27);
    view.right = Node(op_ptr, 37);
    return view;
}

View inspect_segmented(address data, DataflowLayout layout) on cpu {
    address ty_ptr = unsafe_address(address_bits(data) + layout.reduce_ty_offset);
    address op_ptr = unsafe_address(address_bits(data) + layout.reduce_op_offset);
    address head_ptr = unsafe_address(address_bits(data) + layout.seg_reduce_head);
    return inspect_numeric_range(5, data, ty_ptr, op_ptr, Span(head_ptr, 1u64, size_of<u32>()), layout);
}

View inspect_scan(address data, DataflowLayout layout) on cpu {
    address ty_ptr = unsafe_address(address_bits(data) + layout.scan_ty_offset);
    address op_ptr = unsafe_address(address_bits(data) + layout.scan_op_offset);
    address head_ptr = unsafe_address(address_bits(data) + layout.scan_head_offset);
    let head = unsafe_position<NativeOptionalU32>(head_ptr);
    Span head_span = head.present != 0 ? Span(head_ptr, 1u64, size_of<u32>()) : Span(address(), 0u64, 0u64);
    return inspect_numeric_range(6, data, ty_ptr, op_ptr, head_span, layout);
}

View inspect_sorting(address data, DataflowLayout layout) on cpu {
    let s = unsafe_position<NativeSorting>(data);
    View view = empty_view(8);
    view.a = s.source;
    view.b = s.target;
    view.second = Span(s.keys.data, s.keys.count, layout.sort_key_size);
    return view;
}

View inspect_operation(address data, u32 is_runtime, DataflowLayout layout) on cpu {
    u32 tag = unsafe_position<u32>(data);
    if (tag == 0) { return empty_view(0); }
    address payload = unsafe_address(address_bits(data) + layout.op_payload);
    if (tag == 1) {
        address ty_ptr = unsafe_address(address_bits(payload) + layout.reduce_ty_offset);
        address op_ptr = unsafe_address(address_bits(payload) + layout.reduce_op_offset);
        return inspect_numeric_range(1, payload, ty_ptr, op_ptr, Span(address(), 0u64, 0u64), layout);
    }
    if (tag == 2) {
        let fields = unsafe_position<NativeReduction>(payload);
        View view = empty_view(2);
        view.a = fields.source;
        view.b = fields.target;
        if (is_runtime == 0) { view.left = Node(payload, 23); }
        return view;
    }
    if (tag == 3) {
        let fields = unsafe_position<NativeReduction>(payload);
        View view = empty_view(3);
        view.a = fields.source;
        view.b = fields.target;
        if (is_runtime == 0) {
            view.left = Node(payload, 23);
            address head_ptr = unsafe_address(address_bits(payload) + layout.custom_scan_head);
            let head = unsafe_position<NativeOptionalU32>(head_ptr);
            if (head.present != 0) { view.second = Span(head_ptr, 1u64, size_of<u32>()); }
        }
        return view;
    }
    if (tag == 4) {
        let fields = unsafe_position<NativeReduction>(payload);
        View view = empty_view(4);
        view.a = fields.source;
        view.b = fields.target;
        usize head_off = is_runtime != 0 ? layout.rt_seg_head : layout.custom_seg_head;
        usize count_off = is_runtime != 0 ? layout.rt_seg_count : layout.custom_seg_count;
        let count = unsafe_position<NativePrefixCount>(unsafe_address(address_bits(payload) + count_off));
        view.c = count.binding;
        view.d = usize(count.word);
        if (is_runtime == 0) {
            view.left = Node(payload, 23);
            view.second = Span(unsafe_address(address_bits(payload) + head_off), 1u64, size_of<u32>());
        }
        return view;
    }
    if (tag == 5) { return inspect_segmented(payload, layout); }
    if (tag == 6) { return inspect_scan(payload, layout); }
    if (tag == 7) { return inspect_compaction(payload); }
    if (tag == 8) { return inspect_sorting(payload, layout); }
    return empty_view(0);
}

extern "C" View inspect_c_node(Node node) on cpu {
    if (node.kind == N_ATOMIC_OP) { return inspect_atomic_operation(node.data); }
    if (node.kind == N_MEMORY_ALIAS) {
        let alias = unsafe_position<NativeMemoryAlias>(node.data);
        View view = empty_view(alias.tag);
        view.a = alias.first;
        if (alias.tag == 0) { view.b = alias.second; }
        return view;
    }
    if (node.kind == N_MEMORY_EFFECT) {
        let effect = unsafe_position<NativeMemoryAccess>(node.data);
        View view = empty_view(0);
        view.a = usize(effect.access);
        view.left = Node(node.data, N_MEMORY_ALIAS);
        return view;
    }
    if (node.kind == N_DIVISION) {
        let div = unsafe_position<NativeDivision>(node.data);
        View view = empty_view(div.tag);
        view.a = div.first;
        if (div.tag == 2) { view.b = div.second; }
        return view;
    }
    if (node.kind == N_DIVISOR) {
        let div = unsafe_position<NativeDivisor>(node.data);
        View view = empty_view(div.tag);
        view.a = usize(div.value);
        return view;
    }
    if (node.kind == N_WORDS3) {
        View view = empty_view(0);
        view.first = Span(node.data, 3u64, size_of<usize>());
        return view;
    }
    if (node.kind == 18) {
        View view = empty_view(0);
        view.a = unsafe_position<usize>(node.data);
        return view;
    }
    if (node.kind == N_SCALAR) {
        return empty_view(u32(unsafe_position<u8>(node.data)));
    }
    if (node.kind == N_COMPARISON) {
        return empty_view(u32(unsafe_position<u8>(node.data)));
    }
    if (node.kind == 33) {
        let op = unsafe_position<NativeBinaryOp>(node.data);
        u32 code = op.tag < 7 ? op.tag : (op.tag == 7 ? 7 + u32(op.comparison) : op.tag + 5);
        return empty_view(code);
    }
    if (node.kind == 34) {
        return inspect_tile_publication(node.data);
    }
    if (node.kind == 35) {
        return inspect_tile_collective(node.data);
    }
    if (node.kind == 37) {
        return empty_view(unsafe_position<u32>(node.data));
    }
    if (node.kind == N_SCALAR_AT) {
        let selected = unsafe_position<SpanIndex>(node.data);
        let item = unsafe_address(address_bits(selected.values.data) + selected.index * selected.values.stride);
        return empty_view(u32(unsafe_position<u8>(item)));
    }
    if (node.kind == 40) {
        return inspect_compaction(node.data);
    }
    return empty_view(0);
}

extern "C" View inspect_c_layout_node(Node node, address layout_ptr) on cpu {
    let layout = unsafe_position<DataflowLayout>(layout_ptr);
    if (node.kind == N_INSTRUCTION) {
        u8 preserve = unsafe_position<u8>(unsafe_address(address_bits(node.data) + layout.inst_float_preserve));
        return inspect_c_instruction(node.data, preserve, layout);
    }
    if (node.kind == N_CALL) {
        let call = unsafe_position<NativeCallHead>(node.data);
        View view = empty_view(0);
        view.first = Span(call.arguments.data, call.arguments.count, layout.call_arg_stride);
        view.second = Span(call.memory.data, call.memory.count, size_of<NativeMemoryAccess>());
        view.left = Node(unsafe_address(address_bits(node.data) + 96u64), N_TARGET);
        if (call.result_ty != address()) { view.right = Node(call.result_ty, 36); }
        if (call.error.present != 0) { view.a = call.error.value; view.b = 1u64; }
        return view;
    }
    if (node.kind == N_ARGUMENT) {
        u32 tag = unsafe_position<u32>(node.data);
        if (tag == 0) {
            let arg = unsafe_position<NativeCallArgValueHead>(node.data);
            View view = empty_view(0);
            view.first = Span(arg.values.data, arg.values.count, size_of<usize>());
            if (arg.dataset_borrow != address()) { view.left = Node(arg.dataset_borrow, N_DATASET_BORROW); }
            view.right = Node(unsafe_address(address_bits(node.data) + 40u64), 36);
            return view;
        }
        let arg = unsafe_position<NativeCallArgRefHead>(node.data);
        address ty_ptr = unsafe_address(address_bits(node.data) + layout.arg_ref_ty_offset);
        let ty = unsafe_position<NativeTyHead>(ty_ptr);
        View view = empty_view(1);
        view.a = usize(arg.access);
        view.first = Span(ty_ptr, 1u64, layout.ty_size);
        view.second = Span(ty.components.data, ty.components.count, layout.component_size);
        view.left = Node(unsafe_address(address_bits(node.data) + 16u64), N_REFERENCE);
        return view;
    }
    if (node.kind == N_VALUE_CODE) {
        let vc = unsafe_position<NativeValueCodeHead>(node.data);
        View view = empty_view(0);
        view.first = Span(vc.code.data, vc.code.count, layout.inst_stride);
        view.second = Span(vc.registers.data, vc.registers.count, size_of<u8>());
        view.c = address_bits(unsafe_address(address_bits(node.data) + 96u64));
        view.left = Node(unsafe_address(address_bits(node.data) + 48u64), 26);
        view.right = Node(unsafe_address(address_bits(node.data) + 72u64), 26);
        return view;
    }
    if (node.kind == 26) {
        let rows = unsafe_position<NativeList>(node.data);
        View view = empty_view(0);
        view.first = Span(rows.data, rows.count, size_of<usize>());
        return view;
    }
    if (node.kind == N_COMPONENT) {
        u8 scalar = unsafe_position<u8>(unsafe_address(address_bits(node.data) + layout.component_scalar));
        u32 byte = unsafe_position<u32>(unsafe_address(address_bits(node.data) + layout.component_byte));
        View view = empty_view(0);
        view.a = usize(byte);
        view.b = scalar_byte_size(scalar);
        view.c = usize(scalar);
        return view;
    }
    if (node.kind == 27) {
        let ty = unsafe_position<NativeTyHead>(node.data);
        u8 scalar = unsafe_position<u8>(unsafe_address(address_bits(ty.components.data) + layout.component_scalar));
        View view = empty_view(u32(scalar));
        view.a = usize(ty.size);
        view.b = scalar_byte_size(scalar) * 8u64;
        view.c = scalar_is_signed(scalar);
        return view;
    }
    if (node.kind == 20) {
        let buf = unsafe_position<NativeBufferHead>(node.data);
        View view = empty_view(0);
        view.first = Span(buf.ty.components.data, buf.ty.components.count, layout.component_size);
        view.a = usize(buf.stride);
        view.b = usize(buf.ty.align);
        return view;
    }
    if (node.kind == 28) {
        let buf = unsafe_position<NativeBufferHead>(node.data);
        View view = empty_view(0);
        view.a = usize(buf.stride);
        view.left = Node(address_of(unsafe_position<NativeBufferHead>(node.data).ty), 29);
        return view;
    }
    if (node.kind == 29) {
        let ty = unsafe_position<NativeTyHead>(node.data);
        View view = empty_view(0);
        view.first = Span(ty.variants.data, ty.variants.count, layout.variant_size);
        view.second = Span(ty.fields.data, ty.fields.count, layout.field_size);
        if (ty.view_ty != address()) {
            view.tag = 1;
            view.a = usize(unsafe_position<NativeTyHead>(ty.view_ty).size);
        } else if (ty.array_ty != address()) {
            view.tag = 2;
            view.b = usize(unsafe_position<u32>(ty.values.data));
            view.left = Node(ty.array_ty, 29);
        }
        return view;
    }
    if (node.kind == 30) {
        View view = empty_view(0);
        view.left = Node(unsafe_position<address>(node.data), 29);
        return view;
    }
    if (node.kind == 31) {
        View view = empty_view(0);
        view.left = Node(unsafe_position<address>(unsafe_address(address_bits(node.data) + layout.field_ty_offset)), 29);
        return view;
    }
    if (node.kind == N_TILE) {
        return inspect_tile(node.data, layout);
    }
    if (node.kind == N_TILE_AT) {
        let selected = unsafe_position<SpanIndex>(node.data);
        let item = unsafe_address(address_bits(selected.values.data) + selected.index * selected.values.stride);
        return inspect_tile(item, layout);
    }
    if (node.kind == N_LENGTH_RELATION) {
        View view = empty_view(0);
        view.a = unsafe_position<usize>(unsafe_address(address_bits(node.data) + layout.pair_first));
        view.b = unsafe_position<usize>(unsafe_address(address_bits(node.data) + layout.pair_second));
        return view;
    }
    if (node.kind == 42) {
        u32 word = unsafe_position<u32>(unsafe_address(address_bits(node.data) + layout.sort_word));
        u8 scalar = unsafe_position<u8>(unsafe_address(address_bits(node.data) + layout.sort_scalar));
        u32 order = unsafe_position<u32>(unsafe_address(address_bits(node.data) + layout.sort_order));
        View view = empty_view(u32(scalar));
        view.a = usize(word);
        view.b = scalar_byte_size(scalar) * 8u64;
        view.c = scalar_is_signed(scalar);
        view.d = order == 1 ? 1u64 : 0u64;
        return view;
    }
    if (node.kind == 39) {
        return inspect_segmented(node.data, layout);
    }
    if (node.kind == 38) {
        return inspect_scan(node.data, layout);
    }
    if (node.kind == 41) {
        return inspect_sorting(node.data, layout);
    }
    if (node.kind == 23) {
        address ty_ptr = unsafe_address(address_bits(node.data) + layout.custom_reduce_ty);
        let ty = unsafe_position<NativeTyHead>(ty_ptr);
        address project = unsafe_position<address>(unsafe_address(address_bits(node.data) + layout.custom_reduce_project));
        View view = empty_view(0);
        view.left = Node(unsafe_address(address_bits(node.data) + layout.custom_reduce_identity), N_VALUE_CODE);
        view.right = Node(unsafe_address(address_bits(node.data) + layout.custom_reduce_combine), N_VALUE_CODE);
        if (project != address()) { view.first = Span(project, 1u64, layout.value_code_size); }
        view.a = ty.components.count;
        view.b = usize(ty.size);
        return view;
    }
    if (node.kind == N_UNIFORM) {
        u32 off = unsafe_position<u32>(node.data);
        let ty = unsafe_position<NativeTyHead>(unsafe_address(address_bits(node.data) + layout.uniform_ty));
        let ranges = unsafe_position<NativeList>(unsafe_address(address_bits(node.data) + layout.uniform_ranges));
        View view = empty_view(0);
        view.a = usize(off);
        view.first = Span(ty.components.data, ty.components.count, layout.component_size);
        view.second = Span(ranges.data, ranges.count, layout.uniform_range_size);
        return view;
    }
    if (node.kind == N_TEXTURE_BINDING) {
        let count = unsafe_position<NativeOptionalU32>(node.data);
        View view = empty_view(count.present != 0 ? 1 : 0);
        view.a = count.present != 0 ? usize(count.value) : 0u64;
        return view;
    }
    if (node.kind == N_STAGE) {
        let code = unsafe_position<NativeList>(node.data);
        let regs = unsafe_position<NativeList>(unsafe_address(address_bits(node.data) + 24u64));
        u32 has_prefix = unsafe_position<u32>(unsafe_address(address_bits(node.data) + layout.stage_prefix_present));
        u32 has_sel = unsafe_position<u32>(unsafe_address(address_bits(node.data) + layout.stage_selection_present));
        View view = empty_view(0);
        view.first = Span(code.data, code.count, layout.inst_stride);
        view.second = Span(regs.data, regs.count, size_of<u8>());
        view.a = has_prefix != 0 ? 1u64 : 0u64;
        view.b = has_sel != 0 ? 1u64 : 0u64;
        view.left = Node(unsafe_address(address_bits(node.data) + layout.stage_operation), 19);
        view.c = address_bits(unsafe_address(address_bits(node.data) + layout.stage_locals));
        return view;
    }
    if (node.kind == N_LENGTH_BUFFER) {
        let selected = unsafe_position<SpanIndex>(node.data);
        let item = unsafe_address(address_bits(selected.values.data) + selected.index * selected.values.stride);
        let count = unsafe_position<NativeOptionalU32>(unsafe_address(address_bits(item) + layout.buffer_count));
        View view = empty_view(count.present != 0 ? 1 : 0);
        view.a = count.present != 0 ? usize(count.value) : 0u64;
        view.left = Node(unsafe_address(address_bits(item) + 8u64), 36);
        return view;
    }
    if (node.kind == 19) {
        return inspect_operation(node.data, 0, layout);
    }
    if (node.kind == 48) {
        return inspect_operation(node.data, 1, layout);
    }
    if (node.kind >= N_DATASET_BORROW && node.kind <= N_TEXTURE) {
        return inspect_c_storage_node(node);
    }
    return inspect_c_node(node);
}

extern "C" Span native_list_span(address list, usize stride) on cpu {
    NativeList rows = unsafe_position<NativeList>(list);
    return Span(rows.data, rows.count, stride);
}

extern "C" InstructionStorage instruction_storage(address instruction) on cpu {
    u32 tag = unsafe_position<u32>(instruction);
    if (tag == OP_SCOPE) {
        return InstructionStorage(address_of(unsafe_position<NativeScopeInst>(instruction).body), address());
    }
    if (tag == OP_BRANCH) {
        return InstructionStorage(
            address_of(unsafe_position<NativeBranchInst>(instruction).yes),
            address_of(unsafe_position<NativeBranchInst>(instruction).no)
        );
    }
    if (tag == OP_LOOP_VALUE) {
        return InstructionStorage(
            address_of(unsafe_position<NativeLoopInst>(instruction).condition),
            address_of(unsafe_position<NativeLoopInst>(instruction).body)
        );
    }
    return InstructionStorage(address(), address());
}

void write_division_result(address instruction, u32 retained, usize quotient, usize remainder) on cpu {
    let first = retained == 2 ? remainder : quotient;
    unsafe_position<NativeIntegerDivide>(instruction).result = NativeDivision(retained - 1, first, remainder);
}

address collective_payload(address instruction) on cpu {
    return address_of(unsafe_position<NativeTileCollectiveInst>(instruction).payload);
}

address loop_test_slot(address instruction) on cpu {
    return address_of(unsafe_position<NativeLoopInst>(instruction).test);
}

View inspect_c_instruction(address kind, u8 float_preserve, DataflowLayout layout) on cpu {
    usize inst_stride = layout.inst_stride;
    u32 tag = unsafe_position<u32>(kind);
    View view = empty_view(tag);
    if (tag == OP_INVOKE) {
        address call_ptr = unsafe_address(address_bits(kind) + 8u64);
        let call = unsafe_position<NativeCallHead>(call_ptr);
        view.first = Span(call.values.data, call.values.count, size_of<usize>());
        if (call.error.present != 0) {
            view.second = Span(address_of(unsafe_position<NativeCallHead>(call_ptr).error.value), 1u64, size_of<usize>());
        }
        view.left = Node(call_ptr, N_CALL);
        if (layout.call_failure_offset != 0xffffffffffffffffu64) {
            u32 cont = unsafe_position<u32>(unsafe_address(address_bits(call_ptr) + layout.call_failure_offset));
            if (cont == 2) { view.a = 1u64; }
        }
        return view;
    }
    if (tag == OP_TEXTURE_BINDING_ADDRESS || tag == OP_TEXTURE_LEVELS
        || tag == OP_TEXTURE_ADDRESS || tag == OP_TEXTURE_FORMAT) {
        view.a = unsafe_position<NativeRegister>(kind).register;
        view.left = Node(unsafe_address(address_bits(kind) + size_of<NativeRegister>()), N_TEXTURE);
    } else if (tag == OP_TILE_LENGTH || tag == OP_TILE_LANE || tag == OP_INDEX_VALUE || tag == OP_RAISE) {
        view.a = unsafe_position<NativeRegister>(kind).register;
    } else if (tag == OP_TILE_LOAD || tag == OP_LOAD) {
        let value = unsafe_position<NativeBoundLoad>(kind);
        view.a = value.dst;
        view.b = value.binding;
        view.c = value.index;
        view.d = usize(value.word);
    } else if (tag == OP_PRINT || tag == OP_BUFFER_STRIDE || tag == OP_LOAD_LOCAL
        || tag == OP_STORE_LOCAL || tag == OP_CAST) {
        let value = unsafe_position<NativeLocal>(kind);
        view.a = value.first;
        view.b = value.second;
    } else if (tag == OP_CONSTANT) {
        let value = unsafe_position<NativeConstant>(kind);
        view.a = value.dst;
        view.b = usize(value.bits);
        view.c = usize(value.scalar);
    } else if (tag == OP_FUNCTION_ADDRESS || tag == OP_POSITION_ADDRESS) {
        view.a = unsafe_position<NativeRegister>(kind).register;
        view.left = Node(
            unsafe_address(address_bits(kind) + size_of<NativeRegister>()),
            tag == OP_FUNCTION_ADDRESS ? N_TARGET : N_REFERENCE
        );
    } else if (tag == OP_UNIFORM) {
        let value = unsafe_position<NativeUniform>(kind);
        view.a = value.dst;
        view.b = usize(value.slot);
    } else if (tag == OP_LOAD_LOCAL_INDEXED) {
        let value = unsafe_position<NativeLocalIndexedLoad>(kind);
        view.a = value.dst;
        view.b = value.base;
        view.c = value.len;
        view.d = value.index;
        view.first = Span(address_of(unsafe_position<NativeLocalIndexedLoad>(kind).word), 1u64, size_of<u32>());
    } else if (tag == OP_STORE_LOCAL_INDEXED) {
        let value = unsafe_position<NativeLocalIndexedStore>(kind);
        view.a = value.base;
        view.b = value.length;
        view.c = value.index;
        view.d = value.value;
        view.first = Span(address_of(unsafe_position<NativeLocalIndexedStore>(kind).word), 1u64, size_of<u32>());
    } else if (tag == OP_STORE) {
        let value = unsafe_position<NativeBoundStore>(kind);
        view.a = value.binding;
        view.b = value.index;
        view.c = usize(value.word);
        view.d = value.value;
    } else if (tag == OP_UNARY) {
        let value = unsafe_position<NativeUnary>(kind);
        view.a = value.dst;
        view.b = value.source;
        view.c = usize(value.operation);
    } else if (tag == OP_BINARY) {
        let value = unsafe_position<NativeBinary>(kind);
        view.a = value.dst;
        view.b = value.left;
        view.c = value.right;
        view.d = usize(float_preserve);
        view.right = Node(address_of(unsafe_position<NativeBinary>(kind).operation), 33);
        if (value.operation == NATIVE_COMPARE) {
            view.left = Node(address_of(unsafe_position<NativeBinary>(kind).comparison), N_COMPARISON);
        }
    } else if (tag == OP_INTEGER_DIVIDE) {
        let value = unsafe_position<NativeIntegerDivide>(kind);
        view.a = value.src;
        view.left = Node(address_of(unsafe_position<NativeIntegerDivide>(kind).divisor), N_DIVISOR);
        view.right = Node(address_of(unsafe_position<NativeIntegerDivide>(kind).result), N_DIVISION);
    } else if (tag == OP_LOAD_INDEXED) {
        let value = unsafe_position<NativeLoadIndexed>(kind);
        view.a = value.dst;
        view.b = value.offset;
        view.c = usize(value.word);
        view.left = Node(unsafe_address(address_bits(kind) + size_of<NativeLoadIndexed>()), N_INDEXED);
    } else if (tag == OP_STORE_INDEXED) {
        let value = unsafe_position<NativeStoreIndexed>(kind);
        view.a = value.offset;
        view.b = value.value;
        view.c = usize(value.word);
        view.left = Node(unsafe_address(address_bits(kind) + size_of<NativeStoreIndexed>()), N_INDEXED);
    } else if (tag == OP_VIEW_LOAD) {
        let value = unsafe_position<NativeViewLoad>(kind);
        view.a = value.dst;
        view.b = value.index;
        view.c = usize(value.word);
        view.first = Span(address_of(unsafe_position<NativeViewLoad>(kind).addr[0]), 2u64, size_of<usize>());
        view.left = Node(unsafe_address(address_bits(kind) + size_of<NativeViewLoad>()), N_STRIDE);
    } else if (tag == OP_TEXTURE_SAMPLE || tag == OP_TEXTURE_FETCH) {
        let value = unsafe_position<NativeTextureSample>(kind);
        view.first = Span(address_of(unsafe_position<NativeTextureSample>(kind).result[0]), 4u64, size_of<usize>());
        view.second = Span(value.coordinate.data, value.coordinate.count, size_of<usize>());
        view.a = value.lod;
        view.left = Node(address_of(unsafe_position<NativeTextureSample>(kind).texture), N_TEXTURE);
    } else if (tag == OP_TEXTURE_SIZE) {
        let value = unsafe_position<NativeTextureSize>(kind);
        view.first = Span(value.result.data, value.result.count, size_of<usize>());
        view.a = value.level;
        view.left = Node(address_of(unsafe_position<NativeTextureSize>(kind).texture), N_TEXTURE);
    } else if (tag == OP_TEXTURE_READ) {
        let value = unsafe_position<NativeTextureRead>(kind);
        view.a = value.dst;
        view.b = value.level;
        view.c = usize(value.width);
        view.first = Span(value.coordinate.data, value.coordinate.count, size_of<usize>());
        view.left = Node(address_of(unsafe_position<NativeTextureRead>(kind).texture), N_TEXTURE);
    } else if (tag == OP_ATOMIC) {
        let value = unsafe_position<NativeAtomicInst>(kind);
        view.a = usize(value.word);
        view.b = scalar_byte_size(value.scalar);
        view.c = scalar_is_signed(value.scalar);
        view.d = usize(value.order);
        if (value.result.present != 0) {
            view.first = Span(address_of(unsafe_position<NativeAtomicInst>(kind).result.value), 1u64, size_of<usize>());
        }
        if (value.offset.present != 0) {
            view.second = Span(address_of(unsafe_position<NativeAtomicInst>(kind).offset.value), 1u64, size_of<usize>());
        }
        view.left = Node(unsafe_address(address_bits(kind) + size_of<NativeAtomicInst>()), N_INDEXED);
        view.right = Node(address_of(unsafe_position<NativeAtomicInst>(kind).op), N_ATOMIC_OP);
    } else if (tag == OP_APPEND) {
        let value = unsafe_position<NativeAppend>(kind);
        view.a = value.accepted;
        view.b = value.count.binding;
        view.c = value.target;
        view.d = usize(value.count.word);
        view.first = word_reg_regs(value.values);
        view.second = word_reg_words(value.values);
    } else if (tag == OP_TILE_PUBLISH) {
        return inspect_tile_publication(address_of(unsafe_position<NativePublicationInst>(kind).payload));
    } else if (tag == OP_TILE_COLLECTIVE) {
        return inspect_tile_collective(address_of(unsafe_position<NativeTileCollectiveInst>(kind).payload));
    } else if (tag == OP_RAY_QUERY) {
        let value = unsafe_position<NativeRayQuery>(kind);
        address result_ptr = unsafe_address(address_bits(kind) + size_of<NativeRayQuery>());
        u32 result_tag = unsafe_position<u32>(result_ptr);
        view.first = Span(unsafe_address(address_bits(result_ptr) + 8u64), result_tag == 0 ? 1u64 : 39u64, size_of<usize>());
        view.second = Span(address_of(unsafe_position<NativeRayQuery>(kind).origin[0]), 3u64, size_of<usize>());
        view.left = Node(address_of(unsafe_position<NativeRayQuery>(kind).direction[0]), N_WORDS3);
        view.a = value.minimum;
        view.b = value.maximum;
        view.c = value.scene;
        if (value.cull.present != 0) {
            view.right = Node(address_of(unsafe_position<NativeRayQuery>(kind).cull.value), 18);
        }
    } else if (tag == OP_TEXTURE_STORE) {
        view.first = Span(address_of(unsafe_position<NativeTextureStore>(kind).coord[0]), 2u64, size_of<usize>());
        view.second = Span(address_of(unsafe_position<NativeTextureStore>(kind).val[0]), 4u64, size_of<usize>());
        view.left = Node(unsafe_address(address_bits(kind) + size_of<NativeTextureStore>()), N_TEXTURE);
    } else if (tag == OP_SUBGROUP) {
        let value = unsafe_position<NativeSubgroup>(kind);
        view.a = value.dst;
        view.c = usize(value.op);
        if (value.value.present != 0) {
            view.first = Span(address_of(unsafe_position<NativeSubgroup>(kind).value.value), 1u64, size_of<usize>());
        }
        if (value.argument.present != 0) {
            view.second = Span(address_of(unsafe_position<NativeSubgroup>(kind).argument.value), 1u64, size_of<usize>());
        }
    } else if (tag == OP_MATH) {
        let value = unsafe_position<NativeMath>(kind);
        view.a = value.dst;
        view.b = usize(value.op);
        view.d = usize(float_preserve);
        view.first = Span(value.args.data, value.args.count, size_of<usize>());
    } else if (tag == OP_SELECT_VALUE) {
        let value = unsafe_position<NativeSelect>(kind);
        view.a = value.dst;
        view.b = value.condition;
        view.c = value.yes;
        view.d = value.no;
    } else if (tag == OP_BRANCH) {
        let value = unsafe_position<NativeBranchInst>(kind);
        view.a = value.condition;
        view.first = Span(value.yes.data, value.yes.count, inst_stride);
        view.second = Span(value.no.data, value.no.count, inst_stride);
    } else if (tag == OP_LOOP_VALUE) {
        let value = unsafe_position<NativeLoopInst>(kind);
        view.a = value.test;
        view.first = Span(value.condition.data, value.condition.count, inst_stride);
        view.second = Span(value.body.data, value.body.count, inst_stride);
    } else if (tag == OP_SCOPE) {
        let value = unsafe_position<NativeScopeInst>(kind);
        view.first = Span(value.body.data, value.body.count, inst_stride);
    } else if (tag == OP_CLEANUP) {
        let value = unsafe_position<NativeCleanupInst>(kind);
        view.first = Span(value.body.data, value.body.count, inst_stride);
        view.a = value.failure != address() ? 1u64 : 0u64;
    }
    return view;
}
extern "C" CallInputSpan call_input_span(inout usize offset, usize components, u32 reference) on cpu {
    usize count = reference != 0 ? 2u64 : components;
    usize first = offset;
    offset += count;
    return CallInputSpan(first, count);
}
