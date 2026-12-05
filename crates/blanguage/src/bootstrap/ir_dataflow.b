module bootstrap.ir_dataflow;
import codec.ir_dataflow;

// These tags describe the existing borrowed Rust IR fields at this one
// private native handoff. They do not name a public IR format or registry.


Span empty_span() on cpu {return Span(unsafe_address(0u64),0u64,0u64);}
Node empty_node() on cpu {return Node(unsafe_address(0u64),0);}
Word absent() on cpu {return Word(0,0u64);}
Word found(usize value) on cpu {return Word(1,value);}

bool block_transfers(Span code,TransferSearch search,Host host) on cpu
 requires nonzero(host.inspect) {
 usize i=0u64;
 while(i<code.count){
  View instruction=host.inspect(node_at(code,i,N_INSTRUCTION));
  i+=1u64;
  u32 kind=instruction.tag;
  if(kind==OP_EXIT_VALUE && search!=TransferSearch::LoopLocal){return true;}
  if((kind==OP_BREAK_VALUE||kind==OP_CONTINUE_VALUE) && search!=TransferSearch::FunctionExit){return true;}
  if(kind==OP_BRANCH || (kind==OP_LOOP_VALUE && search==TransferSearch::FunctionExit)){
   if(block_transfers(instruction.first,search,host)||block_transfers(instruction.second,search,host)){return true;}
  }
  if(kind==OP_SCOPE && search!=TransferSearch::FunctionExit
     && block_transfers(instruction.first,TransferSearch::LoopLocal,host)){return true;}
 }
 return false;
}

extern "C" u32 has_function_exit(Span code,Host host) on cpu requires nonzero(host.inspect) {
 return u32(block_transfers(code,TransferSearch::FunctionExit,host));
}
Results ordinary_results(read View value) on cpu {
 Results output=Results(empty_span(),empty_span(),0u64,0u64,0u64,0u64);
 u32 kind=value.tag;
 if(kind==OP_INVOKE||kind==OP_TEXTURE_SAMPLE||kind==OP_TEXTURE_FETCH||kind==OP_TEXTURE_SIZE
     ||kind==OP_RAY_QUERY||kind==OP_TILE_COLLECTIVE){
  output.first=value.first;
  if(kind==OP_INVOKE){output.second=value.second;}
 }else if(kind==OP_ATOMIC){
  output.first=value.first;
 }else if(kind==OP_TEXTURE_BINDING_ADDRESS||kind==OP_TEXTURE_LEVELS||kind==OP_TEXTURE_ADDRESS
     ||kind==OP_TEXTURE_FORMAT||kind==OP_TEXTURE_READ||kind==OP_APPEND||kind==OP_CONSTANT
     ||kind==OP_FUNCTION_ADDRESS||kind==OP_INDEX_VALUE||kind==OP_UNIFORM||kind==OP_BUFFER_STRIDE
     ||kind==OP_LOAD_LOCAL||kind==OP_TILE_LENGTH||kind==OP_TILE_LANE||kind==OP_POSITION_ADDRESS
     ||kind==OP_LOAD_INDEXED||kind==OP_LOAD||kind==OP_LOAD_LOCAL_INDEXED||kind==OP_SUBGROUP
     ||kind==OP_PRINT||kind==OP_TILE_LOAD||kind==OP_VIEW_LOAD||kind==OP_UNARY||kind==OP_BINARY
     ||kind==OP_CAST||kind==OP_MATH||kind==OP_SELECT_VALUE){
  output.a=value.a;
  output.inline_count=1u64;
 }
 return output;
}
Results division_results(usize a,usize b,u32 kind) on cpu {
 return Results(empty_span(),empty_span(),a,b,kind==2 ? 2u64 : 1u64,0u64);
}
Results view_results(View value,Host host) on cpu requires nonzero(host.inspect) {
 if(value.tag==OP_INTEGER_DIVIDE){
  View division=host.inspect(value.right);
  return division_results(division.a,division.b,division.tag);
 }
 return ordinary_results(value);
}
extern "C" Results results(Node source,Host host) on cpu requires nonzero(host.inspect) {
 return view_results(host.inspect(source),host);
}
extern "C" Word next_result(inout Results state) on cpu {
 usize index=state.index;
 if(index<state.first.count){state.index+=1u64;return found(word_at(state.first,index));}
 index-=state.first.count;
 if(index<state.second.count){state.index+=1u64;return found(word_at(state.second,index));}
 index-=state.second.count;
 if(index<state.inline_count){state.index+=1u64;return found(index==0u64 ? state.a : state.b);}
 return absent();
}

RegisterDefinition find_register_definition(Span code,usize reg,bool newest,Host host) on cpu
 requires nonzero(host.inspect) {
 address missing=unsafe_address(0u64);
 usize cursor=0u64;
 while(cursor<code.count){
  usize index=newest ? code.count-cursor-1u64 : cursor;
  Node node=node_at(code,index,N_INSTRUCTION);
  View instruction=host.inspect(node);
  u32 kind=instruction.tag;
  if(kind==OP_BRANCH||kind==OP_LOOP_VALUE||kind==OP_SCOPE){
   address found=find_register_definition(instruction.first,reg,false,host).instruction;
   if(found==missing&&kind!=OP_SCOPE){
    found=find_register_definition(instruction.second,reg,false,host).instruction;
   }
   if(found!=missing){return RegisterDefinition(found,index);}
  }else{
   Results outputs=view_results(instruction,host);
   Word result=next_result(outputs);
   while(result.present!=0){
    if(result.value==reg){return RegisterDefinition(node.data,index);}
    result=next_result(outputs);
   }
  }
  cursor+=1u64;
 }
 return RegisterDefinition(missing,0u64);
}
extern "C" RegisterDefinition register_definition(Span code,usize reg,Host host) on cpu
 requires nonzero(host.inspect) {
 return find_register_definition(code,reg,true,host);
}

OriginResults origin_results(read View value,Host host) on cpu requires nonzero(host.inspect) {
 Results output;
 ResultRole role=ResultRole::Value;
 if(value.tag==OP_INTEGER_DIVIDE){
  View division=host.inspect(value.right);
  output=division_results(division.a,division.b,division.tag);
  role=division.tag==1 ? ResultRole::Remainder : ResultRole::Quotient;
 }else{output=ordinary_results(value);}
 return OriginResults(output,output.first.count+output.second.count+output.inline_count,role);
}
OriginResult next_origin_result(inout OriginResults state) on cpu {
 Word entry=next_result(state.outputs);
 ResultRole role=state.role;
 if(role==ResultRole::Quotient){state.role=ResultRole::Remainder;}
 return OriginResult(entry.value,role);
}
extern "C" void result_origins(Node source,Host host,address context,
 cfn<u32,address,usize,usize,usize,ResultRole> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit) {
 View value=host.inspect(source);
 OriginResults output=origin_results(value,host);
 usize index=0u64;
 while(index<output.count){
  OriginResult entry=next_origin_result(output);
  visit(context,entry.reg,index,output.count,entry.role);
  index+=1u64;
 }
}

extern "C" u32 parallel_frame_operand(address context,usize reg) on cpu {
 Span frame=unsafe_position<Span>(context);usize index=0u64;
 while(index<frame.count){if(word_at(frame,index)==reg){return 0;}index+=1u64;}
 return 1;
}
extern "C" u32 parallel_frame_used(Span code,Span frame,Host host) on cpu requires nonzero(host.inspect) {
 usize index=0u64;
 while(index<code.count){
  View value=host.inspect(node_at(code,index,N_INSTRUCTION));
  if(visit_instruction(value,host,address_of(frame),c_function(parallel_frame_operand))==0){return 1;}
  if(value.tag==OP_SCOPE||value.tag==OP_CLEANUP||value.tag==OP_BRANCH||value.tag==OP_LOOP_VALUE){
   if(parallel_frame_used(value.first,frame,host)!=0){return 1;}
   if(parallel_frame_used(value.second,frame,host)!=0){return 1;}
  }
  index+=1u64;
 }
 return 0;
}
extern "C" u32 parallel_scope_required(Span code,Host host) on cpu requires nonzero(host.inspect) {
 usize index=0u64;
 while(index<code.count){
  View value=host.inspect(node_at(code,index,N_INSTRUCTION));
  if((value.tag==OP_INVOKE||value.tag==OP_CLEANUP)&&value.a!=0u64){return 1;}
  if(value.tag==OP_SCOPE||value.tag==OP_CLEANUP||value.tag==OP_BRANCH||value.tag==OP_LOOP_VALUE){
   if(parallel_scope_required(value.first,host)!=0){return 1;}
   if(parallel_scope_required(value.second,host)!=0){return 1;}
  }
  index+=1u64;
 }
 return 0;
}

extern "C" bool accessed(usize access,u32 writing) on cpu {
 return writing!=0 ? access==2u64||access==3u64||access==4u64 : access==1u64||access==3u64||access==4u64;
}
RangePart no_range() on cpu {return RangePart(0,0,0u64,0u64);}
RangePart indexed_alias_range(Node source,usize index,Host host) on cpu requires nonzero(host.inspect) {
 View value=host.inspect(source);
 if(value.tag!=INDEXED_POINTER||index>=value.second.count){return no_range();}
 View alias=host.inspect(node_at(value.second,index,N_MEMORY_ALIAS));
 return RangePart(1,alias.tag==ALIAS_LOCAL ? 1 : 0,alias.a,alias.a+alias.b);
}
RangePart alias_range(Node source,usize index,Host host) on cpu requires nonzero(host.inspect) {
 if(source.kind==N_REFERENCE){
  View reference=host.inspect(source);View storage=host.inspect(reference.left);
  if(storage.tag==0){return index==0u64 ? RangePart(1,1,storage.a,storage.a+storage.b) : no_range();}
  return indexed_alias_range(storage.left,index,host);
 }
 return indexed_alias_range(source,index,host);
}
Locals view_locals(View value,u32 writing,Host host) on cpu requires nonzero(host.inspect) {
 Locals state=Locals(empty_node(),0,writing,0u64,0u64,0u64,0u64,0u64,0);
 u32 kind=value.tag;
 if((kind==OP_LOAD_LOCAL&&writing==0)||(kind==OP_STORE_LOCAL&&writing!=0)){
  state.mode=1;state.position=kind==OP_LOAD_LOCAL ? value.b : value.a;
 }else if((kind==OP_LOAD_LOCAL_INDEXED&&writing==0)||(kind==OP_STORE_LOCAL_INDEXED&&writing!=0)){
  state.mode=2;state.position=kind==OP_LOAD_LOCAL_INDEXED ? value.b : value.a;
  state.end=state.position+(kind==OP_LOAD_LOCAL_INDEXED ? value.c : value.b);
 }else if(kind==OP_INVOKE){state.mode=4;state.source=value.left;}
 else if((kind==OP_LOAD_INDEXED&&writing==0)||(kind==OP_STORE_INDEXED&&writing!=0)){
  state.mode=3;state.source=value.left;
 }else if(kind==OP_ATOMIC){
  View op=host.inspect(value.right);
  if(writing!=0 ? op.tag!=0 : op.tag!=1){state.mode=3;state.source=value.left;}
 }
 return state;
}
extern "C" Locals locals(Node source,u32 writing,Host host) on cpu requires nonzero(host.inspect) {
 return view_locals(host.inspect(source),writing,host);
}
extern "C" Word next_local(inout Locals state,Host host) on cpu requires nonzero(host.inspect) {
 if(state.mode==0){return absent();}
 if(state.mode==1){state.mode=0;return found(state.position);}
 if(state.mode==2){
  if(state.position>=state.end){state.mode=0;return absent();}
  usize value=state.position;state.position+=1u64;return found(value);
 }
 while(true){
  if(state.active!=0&&state.position<state.end){
   usize value=state.position;state.position+=1u64;return found(value);
  }
  state.active=0;
  if(state.mode==3){
   RangePart part=alias_range(state.source,state.alias,host);
   if(part.more==0){state.mode=0;return absent();}
   state.alias+=1u64;
   if(part.local!=0){state.position=part.begin;state.end=part.end;state.active=1;}
   continue;
  }
  View call_value=host.inspect(state.source);
  if(state.phase==0u64){
   if(state.entry>=call_value.first.count){state.phase=1u64;state.entry=0u64;state.alias=0u64;continue;}
   View parameter=host.inspect(node_at(call_value.first,state.entry,N_ARGUMENT));
   if(parameter.tag!=1||!accessed(parameter.a,state.writing)){
    state.entry+=1u64;state.alias=0u64;continue;
   }
   RangePart part=alias_range(parameter.left,state.alias,host);
   if(part.more==0){state.entry+=1u64;state.alias=0u64;continue;}
   state.alias+=1u64;
   if(part.local!=0){state.position=part.begin;state.end=part.end;state.active=1;}
   continue;
  }
  if(state.entry>=call_value.second.count){state.mode=0;return absent();}
  View effect=host.inspect(node_at(call_value.second,state.entry,N_MEMORY_EFFECT));state.entry+=1u64;
  if(accessed(effect.a,state.writing)){
   View alias=host.inspect(effect.left);
   if(alias.tag==0){state.position=alias.a;state.end=alias.a+alias.b;state.active=1;}
  }
 }
}
extern "C" void visit_local_writes(Span code,Host host,address context,cfn<void,address,usize> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit) {
 usize index=0u64;
 while(index<code.count){
  View value=host.inspect(node_at(code,index,N_INSTRUCTION));
  Locals writes=view_locals(value,1,host);
  Word slot=next_local(writes,host);
  while(slot.present!=0){
   visit(context,slot.value);
   slot=next_local(writes,host);
  }
  if(value.tag==OP_SCOPE||value.tag==OP_CLEANUP){
   visit_local_writes(value.first,host,context,visit);
  }else if(value.tag==OP_BRANCH||value.tag==OP_LOOP_VALUE){
   visit_local_writes(value.first,host,context,visit);
   visit_local_writes(value.second,host,context,visit);
  }
  index+=1u64;
 }
}
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

const u32 READ_HEAP_EXCEPTIONS=4;
extern "C" void RtlMoveMemory(address target,address source,u64 bytes) on cpu from "KERNEL32.dll";

void move_ir_row(Span code,usize target,usize source) on cpu {
 RtlMoveMemory(node_at(code,target,N_INSTRUCTION).data,node_at(code,source,N_INSTRUCTION).data,code.stride);
}

void swap_ir_rows(Span code,usize left,usize right) on cpu {
 array<u8,128> scratch;
 address temporary=address_of(scratch[0]);
 address first=node_at(code,left,N_INSTRUCTION).data;
 address second=node_at(code,right,N_INSTRUCTION).data;
 u64 offset=0u64;
 while(offset<code.stride){
  u64 bytes=code.stride-offset;
  if(bytes>size_of<array<u8,128>>()){bytes=size_of<array<u8,128>>();}
  address a=unsafe_address(address_bits(first)+offset);
  address b=unsafe_address(address_bits(second)+offset);
  RtlMoveMemory(temporary,a,bytes);
  RtlMoveMemory(a,b,bytes);
  RtlMoveMemory(b,temporary,bytes);
  offset+=bytes;
 }
}

void reserve_reads(inout ReadStorage storage,usize needed,usize stride,u32 flags) on cpu {
 if(needed<=storage.capacity){return;}
 usize grown=storage.capacity==0u64 ? 4u64 : storage.capacity*2u64;
 usize capacity=grown<needed ? needed : grown;
 handle heap=GetProcessHeap();
 if(storage.capacity==0u64){
  storage.data=HeapAlloc(heap,flags|READ_HEAP_EXCEPTIONS,capacity*stride);
 }else{
  storage.data=HeapReAlloc(heap,flags|READ_HEAP_EXCEPTIONS,storage.data,capacity*stride);
 }
 storage.capacity=capacity;
}

address read_row(ReadStorage storage,usize index,usize stride) on cpu {
 return unsafe_address(address_bits(storage.data)+index*stride);
}
address append_read(inout ReadList rows,usize stride) on cpu {
 reserve_reads(rows.storage,rows.count+1u64,stride,0);
 let result=read_row(rows.storage,rows.count,stride);
 rows.count+=1u64;
 return result;
}

void release_reads(ReadStorage storage) on cpu {
 if(storage.capacity!=0u64){HeapFree(GetProcessHeap(),0,storage.data);}
}
