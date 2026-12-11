module bootstrap.ir_rewrite;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_dataflow;

void number_used_slots(address slots,u64 count) on cpu {
 u64 used=0u64;u64 index=0u64;
 while(index<count){
  address at=unsafe_address(address_bits(slots)+index*size_of<u64>());
  if(unsafe_position<u64>(at)!=0u64){used+=1u64;unsafe_position<u64>(at)=used;}
  index+=1u64;
 }
}
address compact_at(address slots,usize index) on cpu {
 return unsafe_address(address_bits(slots)+u64(index)*size_of<usize>());
}
usize compact_index(address slots,usize index) on cpu {
 return unsafe_position<usize>(compact_at(slots,index));
}
extern "C" u32 compact_mark_register(address marks,usize reg) on cpu {
 unsafe_position<usize>(compact_at(marks,reg))=1u64;return 1;
}
extern "C" void compact_range(address marks,usize begin,usize end) on cpu {
 usize position=begin;
 while(position<end){unsafe_position<usize>(compact_at(marks,position))=1u64;position+=1u64;}
}
void visit_addressable_aliases(Node source,Host host,address context,
                               cfn<void,address,usize,usize> emit) on cpu
 requires nonzero(host.inspect) requires nonzero(emit) {
 usize index=0u64;
 while(true){
  RangePart part=alias_range(source,index,host);
  if(part.more==0){return;}
  if(part.local!=0 && part.begin!=part.end){emit(context,part.begin,part.end);}
  index+=1u64;
 }
}
void visit_addressable_locals(View value,Host host,address context,
                               cfn<void,address,usize,usize> emit) on cpu
 requires nonzero(host.inspect) requires nonzero(emit) {
 if(value.tag==OP_LOAD_LOCAL_INDEXED){emit(context,value.b,value.b+value.c);}
 else if(value.tag==OP_STORE_LOCAL_INDEXED){emit(context,value.a,value.a+value.b);}
 else if(value.tag==OP_INVOKE){
  View call=host.inspect(value.left);
  usize index=0u64;
  // Passing an address preserves the entire local range, including when
  // the call itself has no read or write effect on that range.
  while(index<call.first.count){
   View argument=host.inspect(node_at(call.first,index,N_ARGUMENT));
   if(argument.tag==1){visit_addressable_aliases(argument.left,host,context,emit);}
   index+=1u64;
  }
  index=0u64;
  while(index<call.second.count){
   View effect=host.inspect(node_at(call.second,index,N_MEMORY_EFFECT));
   View alias=host.inspect(effect.left);
   if(alias.tag==0 && alias.b!=0u64){emit(context,alias.a,alias.a+alias.b);}
   index+=1u64;
  }
 }else if(value.tag==OP_POSITION_ADDRESS||value.tag==OP_LOAD_INDEXED
     ||value.tag==OP_STORE_INDEXED||value.tag==OP_ATOMIC){
  visit_addressable_aliases(value.left,host,context,emit);
 }
}
void compact_locals(View value,address marks,Host host) on cpu requires nonzero(host.inspect) {
 if(value.tag==OP_LOAD_LOCAL){compact_range(marks,value.b,value.b+1u64);}
 else if(value.tag==OP_STORE_LOCAL){compact_range(marks,value.a,value.a+1u64);}
 else{visit_addressable_locals(value,host,marks,c_function(compact_range));}
}
void compact_marks(Span code,address regs,address locals,Host host) on cpu requires nonzero(host.inspect) {
 usize index=0u64;
 while(index<code.count){
  Node node=node_at(code,index,N_INSTRUCTION);Results output=results(node,host);
  while(true){Word reg=next_result(output);if(reg.present==0){break;}compact_mark_register(regs,reg.value);}
  operands(node,host,regs,c_function(compact_mark_register));
  View value=host.inspect(node);compact_locals(value,locals,host);
  if(value.tag==OP_SCOPE||value.tag==OP_BRANCH||value.tag==OP_LOOP_VALUE){
   compact_marks(value.first,regs,locals,host);compact_marks(value.second,regs,locals,host);
  }
  index+=1u64;
 }
}
void compact_roots(Span roots,address marks,u32 rewriting) on cpu {
 usize index=0u64;
 while(index<roots.count){
  address at=unsafe_address(address_bits(roots.data)+u64(index)*u64(roots.stride));
  usize original=unsafe_position<usize>(at);
  if(rewriting!=0){unsafe_position<usize>(at)=compact_index(marks,original)-1u64;}
  else{compact_mark_register(marks,original);}
  index+=1u64;
 }
}
usize compact_registers(Span values,address marks) on cpu {
 usize input=0u64;usize output=0u64;
 while(input<values.count){
  if(compact_index(marks,input)!=0u64){
   usize byte=0u64;
   while(byte<values.stride){
    address from=unsafe_address(address_bits(values.data)+u64(input)*u64(values.stride)+u64(byte));
    address to=unsafe_address(address_bits(values.data)+u64(output)*u64(values.stride)+u64(byte));
    unsafe_position<u8>(to)=unsafe_position<u8>(from);byte+=1u64;
   }
   output+=1u64;
  }
  input+=1u64;
 }
 return output;
}
extern "C" usize compact_slots(Span code,Span registers,Span inputs,Span outputs,usize local_count,
 Host ir,address context,address declaration,
 cfn<u32,address,address,address,address> next,
 cfn<void,address,address,usize> whole,
 cfn<void,address,address,usize,usize> scalar,
 cfn<void,address> release,
 RewriteHost rewrite) on cpu
 requires nonzero(ir.inspect) requires nonzero(next)
 requires nonzero(whole) requires nonzero(scalar) requires nonzero(release) requires nonzero(rewrite.inspect) {
 ReadStorage maps=ReadStorage(address(),0u64);
 reserve_reads(maps,registers.count+local_count,size_of<usize>(),READ_HEAP_ZERO);
 address register_map=maps.data;
 address local_map=read_row(maps,registers.count,size_of<usize>());
 compact_roots(inputs,register_map,0);compact_roots(outputs,register_map,0);
 compact_marks(code,register_map,local_map,ir);
 number_used_slots(register_map,u64(registers.count));
 number_used_slots(local_map,u64(local_count));
 usize kept=compact_registers(registers,register_map);
 while(true){
  usize item_end=0u64;
  usize item_count=0u64;
  if(next(context,declaration,address_of(item_end),address_of(item_count))==0){break;}
  if(item_count!=0u64){
   usize begin=item_end-item_count;
   usize first=compact_index(local_map,begin);
   usize last=compact_index(local_map,item_end-1u64);
   if(first!=0u64&&last==first+item_count-1u64){
    whole(context,declaration,last);
    continue;
   }
   usize index=0u64;
   while(index<item_count){
    usize position=compact_index(local_map,begin+index);
    if(position!=0u64){scalar(context,declaration,index,position);}
    index+=1u64;
   }
  }
  release(declaration);
 }
 // No read-only instruction view or original local declaration remains live.
 rewrite_compact(RewriteSpan(code.data,code.count,code.stride),rewrite,
  register_map,local_map);
 compact_roots(inputs,register_map,1);compact_roots(outputs,register_map,1);
 release_reads(maps);
 return kept;
}
// Field rewriting uses exclusive physical projections, not the read-only query
// views above. Mapping policies remain with their actual producers. No view is
// retained after this call and no container changes shape during the rewrite.
const u32 N_RAY_RESULT=16;
RewriteNode rewrite_node_at(RewriteSpan span,usize index,u32 kind) on cpu {
 return RewriteNode(unsafe_address(address_bits(span.data)+u64(index)*u64(span.stride)),kind);
}
address rewrite_word_at(RewriteSpan span,usize index) on cpu {
 return unsafe_address(address_bits(span.data)+u64(index)*u64(span.stride));
}
void rewrite_word(address field,address context,cfn<usize,address,usize> map) on cpu requires nonzero(map) {
 unsafe_position<usize>(field)=map(context,unsafe_position<usize>(field));
}
void rewrite_optional(address field,address context,cfn<usize,address,usize> map) on cpu requires nonzero(map) {
 if(address_bits(field)!=0u64){rewrite_word(field,context,map);}
}
void rewrite_words(RewriteSpan words,address context,cfn<usize,address,usize> map) on cpu requires nonzero(map) {
 usize index=0u64;
 while(index<words.count){rewrite_word(rewrite_word_at(words,index),context,map);index+=1u64;}
}
void rewrite_stride(RewriteNode source,RewriteHost host,RewriteInputMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.reg) {
 RewriteView value=inspect_c_mut(source,0u64,0u64);
 if(value.tag==1){rewrite_words(value.first,mapping.context,mapping.reg);}
}
void rewrite_indexed_operands(RewriteView value,RewriteHost host,RewriteInputMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.reg) {
 if(value.tag==1||value.tag==2){
  rewrite_words(value.first,mapping.context,mapping.reg);
  if(value.tag==1){rewrite_stride(value.left,host,mapping);}
 }
 rewrite_word(value.a,mapping.context,mapping.reg);
}
struct RewriteMap {
 address context;
 cfn<usize,address,usize> reg;
 cfn<usize,address,usize> slot;
};

void rewrite_alias(RewriteNode source,RewriteHost host,RewriteMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.slot) {
 RewriteView value=host.inspect(source);
 if(value.tag==0&&value.length!=0u64){rewrite_word(value.a,mapping.context,mapping.slot);}
}
void rewrite_indexed_locals(RewriteView value,RewriteHost host,RewriteMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.slot) {
 if(value.tag==2){
  usize index=0u64;
  while(index<value.second.count){rewrite_alias(rewrite_node_at(value.second,index,N_MEMORY_ALIAS),host,mapping);index+=1u64;}
 }
}
void rewrite_reference_operands(RewriteView value,RewriteHost host,RewriteInputMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.reg) {
 rewrite_optional(value.a,mapping.context,mapping.reg);
 RewriteView storage=inspect_c_mut(value.left,0u64,0u64);
 if(storage.tag==1){rewrite_indexed_operands(host.inspect(storage.left),host,mapping);}
}
void rewrite_reference_locals(RewriteView value,RewriteHost host,RewriteMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.slot) {
 RewriteView storage=inspect_c_mut(value.left,0u64,0u64);
 if(storage.tag==0){
  if(storage.length!=0u64){rewrite_word(storage.a,mapping.context,mapping.slot);}
 }else{rewrite_indexed_locals(host.inspect(storage.left),host,mapping);}
}
void rewrite_call_inputs(RewriteNode source,RewriteHost host,RewriteInputMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.reg) {
 RewriteView value=host.inspect(source);RewriteView target=host.inspect(value.left);
 if(target.tag==2){rewrite_word(target.a,mapping.context,mapping.reg);}
 usize index=0u64;
 while(index<value.first.count){
  RewriteView argument=host.inspect(rewrite_node_at(value.first,index,N_ARGUMENT));
  if(argument.tag==0){
   if(address_bits(argument.left.data)!=0u64){
    RewriteView borrow=inspect_c_mut(argument.left,0u64,0u64);
    rewrite_words(borrow.first,mapping.context,mapping.reg);rewrite_word(borrow.a,mapping.context,mapping.reg);
   }
   rewrite_words(argument.first,mapping.context,mapping.reg);
  }else{rewrite_reference_operands(host.inspect(argument.left),host,mapping);}
  index+=1u64;
 }
}
void rewrite_call_outputs(RewriteNode source,RewriteHost host,RewriteMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.reg) requires nonzero(mapping.slot) {
 RewriteView value=host.inspect(source);
 rewrite_words(value.third,mapping.context,mapping.reg);rewrite_optional(value.a,mapping.context,mapping.reg);
 usize index=0u64;
 while(index<value.first.count){
  RewriteView argument=host.inspect(rewrite_node_at(value.first,index,N_ARGUMENT));
  if(argument.tag==1){rewrite_reference_locals(host.inspect(argument.left),host,mapping);}
  index+=1u64;
 }
 index=0u64;
 while(index<value.second.count){
  RewriteView effect=host.inspect(rewrite_node_at(value.second,index,N_MEMORY_EFFECT));
  rewrite_alias(effect.left,host,mapping);index+=1u64;
 }
}
void rewrite_result(RewriteNode source,RewriteHost host,address context,cfn<usize,address,usize> map) on cpu
 requires nonzero(host.inspect) requires nonzero(map) {
 RewriteView value=host.inspect(source);
 if(source.kind==N_RAY_RESULT){rewrite_words(value.first,context,map);}
 else{rewrite_word(value.a,context,map);rewrite_optional(value.b,context,map);}
}
address native_field(address instruction,usize offset) on cpu {
 return unsafe_address(address_bits(instruction)+offset);
}
struct MutSubgroup { u32 tag; usize dst; u32 op; NativeOptionalReg value; NativeOptionalReg argument; };
struct MutMath { u32 tag; usize dst; u8 op; NativeList args; };
struct MutTextureSource { usize binding; NativeOptionalReg element; NativeOptionalReg parameter; };
struct MutTextureSample { u32 tag; array<usize, 4> result; MutTextureSource texture; NativeList coordinate; usize lod; };
struct MutTextureSize { u32 tag; NativeList result; MutTextureSource texture; usize level; };
struct MutTextureRead { u32 tag; usize dst; MutTextureSource texture; NativeList coordinate; usize level; u8 width; };
struct MutAtomicOpFull { u32 tag; usize expected; usize desired; u32 failure; };
struct MutAtomicInst { u32 tag; NativeOptionalReg result; NativeOptionalReg offset; u32 word; u8 scalar; u32 order; MutAtomicOpFull op; };
struct MutAppendInst { u32 tag; usize accepted; usize target; NativeAppendCount count; NativeList values; };
struct MutPublicationInst { u32 tag; NativePublication payload; };
struct MutTileCollectiveInst { u32 tag; NativeTileCollective payload; };
struct MutRayQuery { u32 tag; usize scene; array<usize, 3> origin; array<usize, 3> direction; usize minimum; usize maximum; NativeOptionalReg cull; };
struct MutCallReference { NativeOptionalReg offset; u32 word; };
struct MutIndexedData { u32 tag; usize owner; usize index; };
struct MutIndexedView { u32 tag; array<usize, 2> addr; usize index; MutElementStride stride; };
struct MutIndexedPointer { u32 tag; array<usize, 2> addr; usize index; u32 stride; NativeList aliases; };
struct MutBranchInst { u32 tag; usize condition; NativeList yes; NativeList no; };
struct MutLoopInst { u32 tag; NativeList condition; usize test; NativeList body; };
struct MutScopeInst { u32 tag; NativeList body; };

RewriteSpan mut_word_reg_regs(NativeList list) on cpu {
 if(list.count==0u64){return RewriteSpan(address(),0u64,size_of<NativeWordReg>());}
 return RewriteSpan(unsafe_address(address_bits(list.data)+8u64),list.count,size_of<NativeWordReg>());
}
RewriteSpan mut_word_reg_words(NativeList list) on cpu {
 if(list.count==0u64){return RewriteSpan(address(),0u64,size_of<NativeWordReg>());}
 return RewriteSpan(list.data,list.count,size_of<NativeWordReg>());
}

// Directly projects every C-layout InstKind variant into a RewriteView.
RewriteView inspect_c_instruction_mut(address instruction,usize inst_stride) on cpu {
 u32 tag=unsafe_position<u32>(instruction);
 RewriteView value=empty_rewrite_view(tag);
 if(tag==OP_TILE_BARRIER||tag==OP_BREAK_VALUE||tag==OP_CONTINUE_VALUE
    ||tag==OP_EXIT_VALUE||tag==OP_CLEANUP){
  return value;
 }
 if(tag==OP_BRANCH){
  let s=unsafe_position<MutBranchInst>(instruction);
  value.a=address_of(unsafe_position<MutBranchInst>(instruction).condition);
  value.first=RewriteSpan(s.yes.data,s.yes.count,inst_stride);
  value.second=RewriteSpan(s.no.data,s.no.count,inst_stride);
  return value;
 }
 if(tag==OP_LOOP_VALUE){
  let s=unsafe_position<MutLoopInst>(instruction);
  value.a=address_of(unsafe_position<MutLoopInst>(instruction).test);
  value.first=RewriteSpan(s.condition.data,s.condition.count,inst_stride);
  value.second=RewriteSpan(s.body.data,s.body.count,inst_stride);
  return value;
 }
 if(tag==OP_SCOPE){
  let s=unsafe_position<MutScopeInst>(instruction);
  value.first=RewriteSpan(s.body.data,s.body.count,inst_stride);
  return value;
 }
 if(tag==OP_INVOKE){
  value.left=RewriteNode(native_field(instruction,8u64),N_CALL);
  return value;
 }
 if(tag==OP_TEXTURE_SAMPLE||tag==OP_TEXTURE_FETCH){
  let s=unsafe_position<MutTextureSample>(instruction);
  value.first=RewriteSpan(address_of(unsafe_position<MutTextureSample>(instruction).result[0]),4u64,size_of<usize>());
  value.second=RewriteSpan(s.coordinate.data,s.coordinate.count,size_of<usize>());
  value.a=address_of(unsafe_position<MutTextureSample>(instruction).lod);
  value.left=RewriteNode(address_of(unsafe_position<MutTextureSample>(instruction).texture),N_TEXTURE);
  return value;
 }
 if(tag==OP_TEXTURE_SIZE){
  let s=unsafe_position<MutTextureSize>(instruction);
  value.first=RewriteSpan(s.result.data,s.result.count,size_of<usize>());
  value.a=address_of(unsafe_position<MutTextureSize>(instruction).level);
  value.left=RewriteNode(address_of(unsafe_position<MutTextureSize>(instruction).texture),N_TEXTURE);
  return value;
 }
 if(tag==OP_TEXTURE_READ){
  let s=unsafe_position<MutTextureRead>(instruction);
  value.a=address_of(unsafe_position<MutTextureRead>(instruction).dst);
  value.b=address_of(unsafe_position<MutTextureRead>(instruction).level);
  value.first=RewriteSpan(s.coordinate.data,s.coordinate.count,size_of<usize>());
  value.left=RewriteNode(address_of(unsafe_position<MutTextureRead>(instruction).texture),N_TEXTURE);
  return value;
 }
 if(tag==OP_ATOMIC){
  let s=unsafe_position<MutAtomicInst>(instruction);
  if(s.result.present!=0){value.a=address_of(unsafe_position<MutAtomicInst>(instruction).result.value);}
  if(s.offset.present!=0){value.b=address_of(unsafe_position<MutAtomicInst>(instruction).offset.value);}
  value.left=RewriteNode(native_field(instruction,size_of<MutAtomicInst>()),N_INDEXED);
  value.right=RewriteNode(address_of(unsafe_position<MutAtomicInst>(instruction).op),N_ATOMIC_OP);
  return value;
 }
 if(tag==OP_APPEND){
  let s=unsafe_position<MutAppendInst>(instruction);
  value.a=address_of(unsafe_position<MutAppendInst>(instruction).accepted);
  value.first=mut_word_reg_regs(s.values);
  return value;
 }
 if(tag==OP_TILE_PUBLISH){
  let s=unsafe_position<MutPublicationInst>(instruction);
  value.a=address_of(unsafe_position<MutPublicationInst>(instruction).payload.tile);
  value.first=mut_word_reg_regs(s.payload.values);
  value.second=mut_word_reg_words(s.payload.values);
  return value;
 }
 if(tag==OP_TILE_COLLECTIVE){
  let s=unsafe_position<MutTileCollectiveInst>(instruction);
  value.first=mut_word_reg_regs(s.payload.results);
  return value;
 }
 if(tag==OP_RAY_QUERY){
  let s=unsafe_position<MutRayQuery>(instruction);
  value.first=RewriteSpan(address_of(unsafe_position<MutRayQuery>(instruction).origin[0]),3u64,size_of<usize>());
  value.second=RewriteSpan(address_of(unsafe_position<MutRayQuery>(instruction).direction[0]),3u64,size_of<usize>());
  value.a=address_of(unsafe_position<MutRayQuery>(instruction).minimum);
  value.b=address_of(unsafe_position<MutRayQuery>(instruction).maximum);
  if(s.cull.present!=0){value.c=address_of(unsafe_position<MutRayQuery>(instruction).cull.value);}
  value.left=RewriteNode(native_field(instruction,size_of<MutRayQuery>()),N_RAY_RESULT);
  return value;
 }
 if(tag==OP_TEXTURE_STORE){
  value.first=RewriteSpan(native_field(instruction,8u64),2u64,size_of<usize>());
  value.second=RewriteSpan(native_field(instruction,24u64),4u64,size_of<usize>());
  value.left=RewriteNode(native_field(instruction,56u64),N_TEXTURE);
  return value;
 }
 if(tag==OP_STORE){
  value.b=native_field(instruction,16u64);
  value.d=native_field(instruction,32u64);
  return value;
 }
 if(tag==OP_INTEGER_DIVIDE){
  value.a=native_field(instruction,32u64);
  value.left=RewriteNode(native_field(instruction,40u64),N_DIVISOR);
  value.right=RewriteNode(native_field(instruction,8u64),N_DIVISION);
  return value;
 }
 value.a=native_field(instruction,8u64);
 if(tag==OP_LOAD_INDEXED||tag==OP_STORE_INDEXED){
  value.b=native_field(instruction,16u64);
  value.left=RewriteNode(native_field(instruction,32u64),N_INDEXED);
 }else if(tag==OP_VIEW_LOAD){
  value.first=RewriteSpan(native_field(instruction,16u64),2u64,size_of<usize>());
  value.b=native_field(instruction,32u64);
  value.left=RewriteNode(native_field(instruction,48u64),N_STRIDE);
 }else if(tag==OP_TEXTURE_BINDING_ADDRESS||tag==OP_TEXTURE_LEVELS
    ||tag==OP_TEXTURE_ADDRESS||tag==OP_TEXTURE_FORMAT){
  value.left=RewriteNode(native_field(instruction,16u64),N_TEXTURE);
 }else if(tag==OP_FUNCTION_ADDRESS||tag==OP_POSITION_ADDRESS){
  value.left=RewriteNode(native_field(instruction,16u64),
   tag==OP_FUNCTION_ADDRESS ? N_TARGET : N_REFERENCE);
 }else if(tag==OP_PRINT||tag==OP_CAST||tag==OP_LOAD_LOCAL||tag==OP_STORE_LOCAL){
  value.b=native_field(instruction,16u64);
 }else if(tag==OP_LOAD_LOCAL_INDEXED){
  value.b=native_field(instruction,16u64);
  value.d=native_field(instruction,32u64);
 }else if(tag==OP_STORE_LOCAL_INDEXED){
  value.c=native_field(instruction,24u64);
  value.d=native_field(instruction,40u64);
 }else if(tag==OP_LOAD||tag==OP_TILE_LOAD){
  value.c=native_field(instruction,24u64);
 }else if(tag==OP_UNARY){
  value.b=native_field(instruction,24u64);
 }else if(tag==OP_BINARY){
  value.b=native_field(instruction,24u64);
  value.c=native_field(instruction,32u64);
 }else if(tag==OP_SUBGROUP){
  let s=unsafe_position<MutSubgroup>(instruction);
  if(s.value.present!=0){value.first=RewriteSpan(address_of(unsafe_position<MutSubgroup>(instruction).value.value),1u64,size_of<usize>());}
  if(s.argument.present!=0){value.second=RewriteSpan(address_of(unsafe_position<MutSubgroup>(instruction).argument.value),1u64,size_of<usize>());}
 }else if(tag==OP_MATH){
  let m=unsafe_position<MutMath>(instruction);
  value.first=RewriteSpan(m.args.data,m.args.count,size_of<usize>());
 }else if(tag==OP_SELECT_VALUE){
  value.b=native_field(instruction,16u64);
  value.c=native_field(instruction,24u64);
  value.d=native_field(instruction,32u64);
 }
 return value;
}

void rewrite_inputs(RewriteView value,RewriteHost host,RewriteInputMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.reg) {
 u32 kind=value.tag;
 if(kind==OP_TEXTURE_BINDING_ADDRESS||kind==OP_TEXTURE_SAMPLE||kind==OP_TEXTURE_FETCH
    ||kind==OP_TEXTURE_SIZE||kind==OP_TEXTURE_LEVELS||kind==OP_TEXTURE_ADDRESS
    ||kind==OP_TEXTURE_FORMAT||kind==OP_TEXTURE_READ||kind==OP_TEXTURE_STORE){
  RewriteView texture=host.inspect(value.left);
  rewrite_optional(texture.a,mapping.context,mapping.reg);rewrite_optional(texture.b,mapping.context,mapping.reg);
 }
 if(kind==OP_INVOKE){rewrite_call_inputs(value.left,host,mapping);}
 else if(kind==OP_POSITION_ADDRESS){rewrite_reference_operands(host.inspect(value.left),host,mapping);}
 else if(kind==OP_LOAD_INDEXED||kind==OP_STORE_INDEXED){
  rewrite_indexed_operands(host.inspect(value.left),host,mapping);
  rewrite_word(kind==OP_LOAD_INDEXED ? value.b : value.a,mapping.context,mapping.reg);
  if(kind==OP_STORE_INDEXED){rewrite_word(value.b,mapping.context,mapping.reg);}
 }else if(kind==OP_ATOMIC){
  rewrite_indexed_operands(host.inspect(value.left),host,mapping);rewrite_optional(value.b,mapping.context,mapping.reg);
  RewriteView op=host.inspect(value.right);
  if(op.tag!=0){rewrite_word(op.a,mapping.context,mapping.reg);}
  if(op.tag==2){rewrite_word(op.b,mapping.context,mapping.reg);}
 }else if(kind==OP_RAY_QUERY){
  rewrite_words(value.first,mapping.context,mapping.reg);rewrite_words(value.second,mapping.context,mapping.reg);
  rewrite_word(value.a,mapping.context,mapping.reg);rewrite_word(value.b,mapping.context,mapping.reg);rewrite_optional(value.c,mapping.context,mapping.reg);
 }else if(kind==OP_INTEGER_DIVIDE){
  rewrite_word(value.a,mapping.context,mapping.reg);RewriteView divisor=host.inspect(value.left);
  if(divisor.tag==1){rewrite_word(divisor.a,mapping.context,mapping.reg);}
 }else if(kind==OP_TEXTURE_SAMPLE||kind==OP_TEXTURE_FETCH){
  rewrite_words(value.second,mapping.context,mapping.reg);rewrite_word(value.a,mapping.context,mapping.reg);
 }else if(kind==OP_TEXTURE_STORE){
  rewrite_words(value.first,mapping.context,mapping.reg);
  rewrite_words(value.second,mapping.context,mapping.reg);
 }else if(kind==OP_TEXTURE_READ){
  rewrite_words(value.first,mapping.context,mapping.reg);rewrite_word(value.b,mapping.context,mapping.reg);
 }else if(kind==OP_TEXTURE_SIZE){rewrite_word(value.a,mapping.context,mapping.reg);}
 else if(kind==OP_APPEND||kind==OP_TILE_PUBLISH){rewrite_words(value.first,mapping.context,mapping.reg);}
 else if(kind==OP_RAISE){rewrite_word(value.a,mapping.context,mapping.reg);}
 else if(kind==OP_FUNCTION_ADDRESS){RewriteView target=host.inspect(value.left);if(target.tag==2){rewrite_word(target.a,mapping.context,mapping.reg);}}
 else if(kind==OP_STORE_LOCAL||kind==OP_PRINT){rewrite_word(value.b,mapping.context,mapping.reg);}
 else if(kind==OP_LOAD_LOCAL_INDEXED){rewrite_word(value.d,mapping.context,mapping.reg);}
 else if(kind==OP_STORE_LOCAL_INDEXED||kind==OP_STORE){
  rewrite_word(kind==OP_STORE_LOCAL_INDEXED ? value.c : value.b,mapping.context,mapping.reg);rewrite_word(value.d,mapping.context,mapping.reg);
 }else if(kind==OP_SUBGROUP){rewrite_words(value.first,mapping.context,mapping.reg);rewrite_words(value.second,mapping.context,mapping.reg);}
 else if(kind==OP_VIEW_LOAD){
  rewrite_words(value.first,mapping.context,mapping.reg);rewrite_stride(value.left,host,mapping);rewrite_word(value.b,mapping.context,mapping.reg);
 }else if(kind==OP_LOAD||kind==OP_TILE_LOAD){rewrite_word(value.c,mapping.context,mapping.reg);}
 else if(kind==OP_UNARY||kind==OP_CAST){rewrite_word(value.b,mapping.context,mapping.reg);}
 else if(kind==OP_BINARY){rewrite_word(value.b,mapping.context,mapping.reg);rewrite_word(value.c,mapping.context,mapping.reg);}
 else if(kind==OP_MATH){rewrite_words(value.first,mapping.context,mapping.reg);}
 else if(kind==OP_SELECT_VALUE){rewrite_word(value.b,mapping.context,mapping.reg);rewrite_word(value.c,mapping.context,mapping.reg);rewrite_word(value.d,mapping.context,mapping.reg);}
 else if(kind==OP_BRANCH||kind==OP_LOOP_VALUE){rewrite_word(value.a,mapping.context,mapping.reg);}
}
void rewrite_outputs(RewriteView value,RewriteHost host,RewriteMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.reg) requires nonzero(mapping.slot) {
 u32 kind=value.tag;
 if(kind==OP_INVOKE){rewrite_call_outputs(value.left,host,mapping);}
 else if(kind==OP_POSITION_ADDRESS){rewrite_word(value.a,mapping.context,mapping.reg);rewrite_reference_locals(host.inspect(value.left),host,mapping);}
 else if(kind==OP_LOAD_INDEXED||kind==OP_STORE_INDEXED){
  if(kind==OP_LOAD_INDEXED){rewrite_word(value.a,mapping.context,mapping.reg);}
  rewrite_indexed_locals(host.inspect(value.left),host,mapping);
 }else if(kind==OP_ATOMIC){rewrite_optional(value.a,mapping.context,mapping.reg);rewrite_indexed_locals(host.inspect(value.left),host,mapping);}
 else if(kind==OP_RAY_QUERY){rewrite_result(value.left,host,mapping.context,mapping.reg);}
 else if(kind==OP_INTEGER_DIVIDE){rewrite_result(value.right,host,mapping.context,mapping.reg);}
 else if(kind==OP_TEXTURE_SAMPLE||kind==OP_TEXTURE_FETCH||kind==OP_TEXTURE_SIZE||kind==OP_TILE_COLLECTIVE){rewrite_words(value.first,mapping.context,mapping.reg);}
 else if(kind==OP_LOAD_LOCAL||kind==OP_LOAD_LOCAL_INDEXED){rewrite_word(value.a,mapping.context,mapping.reg);rewrite_word(value.b,mapping.context,mapping.slot);}
 else if(kind==OP_STORE_LOCAL||kind==OP_STORE_LOCAL_INDEXED){rewrite_word(value.a,mapping.context,mapping.slot);}
 else if(kind==OP_TEXTURE_BINDING_ADDRESS||kind==OP_TEXTURE_LEVELS||kind==OP_TEXTURE_ADDRESS
    ||kind==OP_TEXTURE_FORMAT||kind==OP_TEXTURE_READ||kind==OP_APPEND||kind==OP_CONSTANT
    ||kind==OP_FUNCTION_ADDRESS||kind==OP_INDEX_VALUE||kind==OP_UNIFORM||kind==OP_BUFFER_STRIDE
    ||kind==OP_TILE_LENGTH||kind==OP_TILE_LANE||kind==OP_LOAD||kind==OP_SUBGROUP||kind==OP_PRINT
    ||kind==OP_TILE_LOAD||kind==OP_VIEW_LOAD||kind==OP_UNARY||kind==OP_BINARY||kind==OP_CAST
    ||kind==OP_MATH||kind==OP_SELECT_VALUE){rewrite_word(value.a,mapping.context,mapping.reg);}
}
void rewrite_block(RewriteSpan code,RewriteHost host,RewriteMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.reg) requires nonzero(mapping.slot) {
 usize entry=0u64;RewriteInputMap inputs=RewriteInputMap(mapping.context,mapping.reg);
 while(entry<code.count){
  RewriteView value=host.inspect(rewrite_node_at(code,entry,N_INSTRUCTION));
  rewrite_inputs(value,host,inputs);rewrite_outputs(value,host,mapping);
  if(value.tag==OP_SCOPE){rewrite_block(value.first,host,mapping);}
  else if(value.tag==OP_BRANCH||value.tag==OP_LOOP_VALUE){rewrite_block(value.first,host,mapping);rewrite_block(value.second,host,mapping);}
  entry+=1u64;
 }
}
extern "C" usize offset_register(address context,usize value) on cpu {
 return value+unsafe_position<RewriteOffsets>(context).registers;
}
extern "C" usize offset_local(address context,usize value) on cpu {
 return value+unsafe_position<RewriteOffsets>(context).locals;
}
void rewrite_offsets(RewriteSpan code,RewriteHost host,RewriteOffsets offsets) on cpu requires nonzero(host.inspect) {
 rewrite_block(code,host,RewriteMap(address_of(offsets),c_function(offset_register),c_function(offset_local)));
}

struct CompactNumbers { address registers; address locals; };
extern "C" usize compact_register_number(address context,usize value) on cpu {
 return compact_index(unsafe_position<CompactNumbers>(context).registers,value)-1u64;
}
extern "C" usize compact_local_number(address context,usize value) on cpu {
 return compact_index(unsafe_position<CompactNumbers>(context).locals,value)-1u64;
}
void rewrite_compact(RewriteSpan code,RewriteHost host,address registers,address locals) on cpu requires nonzero(host.inspect) {
 CompactNumbers numbers=CompactNumbers(registers,locals);
 rewrite_block(code,host,RewriteMap(address_of(numbers),c_function(compact_register_number),c_function(compact_local_number)));
}

extern "C" usize bound_register(address registers,usize value) on cpu {
 usize bound=compact_index(registers,value);
 return bound==0u64 ? value : bound-1u64;
}
extern "C" usize binding_local(address context,usize value) on cpu { return value; }
extern "C" void bind_reduction_arguments(RewriteSpan code,RewriteSpan result,Span right,Span projected,
 usize register_count,RewriteHost host) on cpu requires nonzero(host.inspect) {
 ReadStorage bindings=ReadStorage(address(),0u64);
 reserve_reads(bindings,register_count,size_of<usize>(),READ_HEAP_ZERO);
 let registers=bindings.data;
 usize count=right.count<projected.count ? right.count : projected.count;
 usize index=0u64;
 while(index<count){
  // The last pair for a right-hand input owns that binding. Zero is unbound.
  address slot=unsafe_address(address_bits(registers)+word_at(right,index)*size_of<usize>());
  unsafe_position<usize>(slot)=word_at(projected,index)+1u64;
  index+=1u64;
 }
 rewrite_block(code,host,RewriteMap(registers,c_function(bound_register),c_function(binding_local)));
 rewrite_words(result,registers,c_function(bound_register));
 release_reads(bindings);
}

extern "C" void rewrite_operands(RewriteNode source,RewriteHost host,RewriteInputMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.reg) {rewrite_inputs(host.inspect(source),host,mapping);}

struct MutDatasetBorrow { array<usize, 2> frame; usize handle; usize parameter; usize call; };
struct MutCallStorage { u32 tag; usize base; usize len; };
struct MutElementStride { u32 tag; array<usize, 2> words; };
struct MutAtomicOp { u32 tag; usize first; usize second; };
struct MutMemoryAlias { u32 tag; usize first; usize second; };
struct MutMemoryAccess { MutMemoryAlias alias; u32 access; };
struct MutCallHead {
    NativeList arguments;
    NativeList memory;
    NativeList values;
    NativeOptionalReg error;
    address result_ty;
};
struct MutCallArgValueHead { u32 tag; NativeList values; address dataset_borrow; };
struct MutCallTargetIndirect { u32 tag; usize reg; };
struct MutDivision { u32 tag; usize first; usize second; };
struct MutDivisor { u32 tag; u64 value; };
struct MutRayResult { u32 tag; array<usize, 39> regs; };

RewriteView empty_rewrite_view(u32 tag) on cpu {
    let sp = RewriteSpan(address(), 0u64, 0u64);
    let nd = RewriteNode(address(), 0);
    return RewriteView(tag, address(), address(), address(), address(), sp, sp, sp, nd, nd, 0u64);
}

extern "C" RewriteView inspect_c_mut(RewriteNode node, usize inst_stride, usize arg_stride) on cpu {
    if (node.kind == N_INSTRUCTION) {
        return inspect_c_instruction_mut(node.data, inst_stride);
    }
    if (node.kind == N_CALL) {
        let call = unsafe_position<MutCallHead>(node.data);
        RewriteView v = empty_rewrite_view(0);
        v.first = RewriteSpan(call.arguments.data, call.arguments.count, arg_stride);
        v.second = RewriteSpan(call.memory.data, call.memory.count, size_of<MutMemoryAccess>());
        v.third = RewriteSpan(call.values.data, call.values.count, size_of<usize>());
        if (call.error.present != 0) {
            v.a = address_of(unsafe_position<MutCallHead>(node.data).error.value);
        }
        v.left = RewriteNode(native_field(node.data, 96u64), N_TARGET);
        return v;
    }
    if (node.kind == N_TARGET) {
        u32 tag = unsafe_position<u32>(node.data);
        RewriteView v = empty_rewrite_view(tag);
        if (tag == 2) { v.a = address_of(unsafe_position<MutCallTargetIndirect>(node.data).reg); }
        return v;
    }
    if (node.kind == N_ARGUMENT) {
        u32 tag = unsafe_position<u32>(node.data);
        if (tag == 0) {
            let arg = unsafe_position<MutCallArgValueHead>(node.data);
            RewriteView v = empty_rewrite_view(0);
            v.first = RewriteSpan(arg.values.data, arg.values.count, size_of<usize>());
            if (arg.dataset_borrow != address()) { v.left = RewriteNode(arg.dataset_borrow, N_DATASET_BORROW); }
            return v;
        }
        RewriteView v = empty_rewrite_view(1);
        v.left = RewriteNode(native_field(node.data, 16u64), N_REFERENCE);
        return v;
    }
    if (node.kind == N_DATASET_BORROW) {
        RewriteView v = empty_rewrite_view(0);
        v.first = RewriteSpan(address_of(unsafe_position<MutDatasetBorrow>(node.data).frame[0]), 2u64, size_of<usize>());
        v.a = address_of(unsafe_position<MutDatasetBorrow>(node.data).handle);
        return v;
    }
    if (node.kind == N_REFERENCE) {
        let r = unsafe_position<MutCallReference>(node.data);
        RewriteView v = empty_rewrite_view(0);
        if (r.offset.present != 0) {
            v.a = address_of(unsafe_position<MutCallReference>(node.data).offset.value);
        }
        v.left = RewriteNode(native_field(node.data, size_of<MutCallReference>()), N_STORAGE);
        return v;
    }
    if (node.kind == N_STORAGE) {
        let storage = unsafe_position<MutCallStorage>(node.data);
        RewriteView v = empty_rewrite_view(storage.tag);
        if (storage.tag == 0) {
            v.a = address_of(unsafe_position<MutCallStorage>(node.data).base);
            v.length = storage.len;
        } else {
            v.left = RewriteNode(address_of(unsafe_position<MutCallStorage>(node.data).base), N_INDEXED);
        }
        return v;
    }
    if (node.kind == N_INDEXED) {
        u32 tag = unsafe_position<u32>(node.data);
        RewriteView v = empty_rewrite_view(tag);
        if (tag == 0 || tag == 3) {
            v.a = address_of(unsafe_position<MutIndexedData>(node.data).index);
        } else if (tag == 1) {
            v.first = RewriteSpan(address_of(unsafe_position<MutIndexedView>(node.data).addr[0]), 2u64, size_of<usize>());
            v.a = address_of(unsafe_position<MutIndexedView>(node.data).index);
            v.left = RewriteNode(address_of(unsafe_position<MutIndexedView>(node.data).stride), N_STRIDE);
        } else {
            let p = unsafe_position<MutIndexedPointer>(node.data);
            v.first = RewriteSpan(address_of(unsafe_position<MutIndexedPointer>(node.data).addr[0]), 2u64, size_of<usize>());
            v.a = address_of(unsafe_position<MutIndexedPointer>(node.data).index);
            v.second = RewriteSpan(p.aliases.data, p.aliases.count, size_of<MutMemoryAlias>());
        }
        return v;
    }
    if (node.kind == N_TEXTURE) {
        let t = unsafe_position<MutTextureSource>(node.data);
        RewriteView v = empty_rewrite_view(0);
        if (t.element.present != 0) {
            v.a = address_of(unsafe_position<MutTextureSource>(node.data).element.value);
        }
        if (t.parameter.present != 0) {
            v.b = address_of(unsafe_position<MutTextureSource>(node.data).parameter.value);
        }
        return v;
    }
    if (node.kind == N_STRIDE) {
        let stride = unsafe_position<MutElementStride>(node.data);
        RewriteView v = empty_rewrite_view(stride.tag);
        if (stride.tag == 1) {
            v.first = RewriteSpan(address_of(unsafe_position<MutElementStride>(node.data).words[0]), 2u64, size_of<usize>());
        }
        return v;
    }
    if (node.kind == N_ATOMIC_OP) {
        let op = unsafe_position<MutAtomicOp>(node.data);
        if (op.tag == u32(AtomicOperation::Load)) { return empty_rewrite_view(0); }
        if (op.tag == u32(AtomicOperation::CompareExchange)) {
            RewriteView v = empty_rewrite_view(2);
            v.a = address_of(unsafe_position<MutAtomicOp>(node.data).first);
            v.b = address_of(unsafe_position<MutAtomicOp>(node.data).second);
            return v;
        }
        RewriteView v = empty_rewrite_view(1);
        v.a = address_of(unsafe_position<MutAtomicOp>(node.data).first);
        return v;
    }
    if (node.kind == N_MEMORY_ALIAS) {
        let alias = unsafe_position<MutMemoryAlias>(node.data);
        if (alias.tag == 0) {
            RewriteView v = empty_rewrite_view(0);
            v.a = address_of(unsafe_position<MutMemoryAlias>(node.data).first);
            v.length = alias.second;
            return v;
        }
        return empty_rewrite_view(1);
    }
    if (node.kind == N_MEMORY_EFFECT) {
        RewriteView v = empty_rewrite_view(0);
        v.left = RewriteNode(node.data, N_MEMORY_ALIAS);
        return v;
    }
    if (node.kind == N_DIVISION) {
        let div = unsafe_position<MutDivision>(node.data);
        RewriteView v = empty_rewrite_view(0);
        v.a = address_of(unsafe_position<MutDivision>(node.data).first);
        if (div.tag == 2) { v.b = address_of(unsafe_position<MutDivision>(node.data).second); }
        return v;
    }
    if (node.kind == N_DIVISOR) {
        let div = unsafe_position<MutDivisor>(node.data);
        if (div.tag == 0) { return empty_rewrite_view(0); }
        RewriteView v = empty_rewrite_view(1);
        v.a = address_of(unsafe_position<MutDivisor>(node.data).value);
        return v;
    }
    if (node.kind == 16) {
        let ray = unsafe_position<MutRayResult>(node.data);
        RewriteView v = empty_rewrite_view(0);
        v.first = RewriteSpan(address_of(unsafe_position<MutRayResult>(node.data).regs[0]),
            ray.tag == 0 ? 1u64 : 39u64, size_of<usize>());
        return v;
    }
    return empty_rewrite_view(0);
}

