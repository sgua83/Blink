module bootstrap.cpu_range;
import codec.ir_dataflow;
import bootstrap.private_slots;

extern "C" CpuRangePlan cpu_range_plan(CpuRangePass pass,u32 value_bytes,u32 has_head,u32 counted,usize buffers) on cpu {
 bool apply=pass==CpuRangePass::ScanAdd;
 bool finish=pass==CpuRangePass::SegmentFinish;
 bool prefix=pass==CpuRangePass::ScanPrefix || pass==CpuRangePass::SegmentPrefix;
 bool project=pass==CpuRangePass::Reduce || pass==CpuRangePass::Scan ||
  pass==CpuRangePass::SegmentReduce || finish;
 bool publish=pass==CpuRangePass::Reduce || pass==CpuRangePass::ReduceTail ||
  pass==CpuRangePass::Scan || pass==CpuRangePass::SegmentReduce;
 usize words=(usize(value_bytes)+3u64)/4u64;
 return CpuRangePlan(u32(project),u32(!apply),u32(apply),u32(finish),
  u32(prefix || pass==CpuRangePass::ReduceTail),u32(prefix),u32(publish),
  u32(words*4u64),words,usize(has_head)+usize(counted),buffers+usize(apply || finish));
}

u32 range_field_offset(Span values,usize component,Host ir) on cpu requires nonzero(ir.inspect) {
 return u32(ir.inspect(node_at(values,component,N_COMPONENT)).a);
}

usize range_local(inout usize end,CpuRangeType type,usize fields,address context,CpuRangeHost host) on cpu
 requires nonzero(host.local) {
 usize slot=end;
 end+=type==CpuRangeType::Value ? fields : 1u64;
 host.local(context,type,end);
 return slot;
}

void range_constant(CpuRangeHost host,address output,usize dst,u8 scalar,u64 bits) on cpu requires nonzero(host.emit) {
 write_constant(host.scratch,dst,scalar,bits);
 host.emit(output,host.scratch);
}

void range_local_word(CpuRangeHost host,address output,u32 operation,usize first,usize second) on cpu requires nonzero(host.emit) {
 write_local(host.scratch,operation,first,second);
 host.emit(output,host.scratch);
}

void range_binary(CpuRangeHost host,address output,usize dst,u32 operation,usize left,usize right) on cpu requires nonzero(host.emit) {
 write_binary(host.scratch,dst,operation,u8(0),left,right);
 host.emit(output,host.scratch);
}

void range_load(CpuRangeHost host,address output,usize dst,usize binding,usize index,u32 word) on cpu requires nonzero(host.emit) {
 write_bound_load(host.scratch,dst,binding,index,word);
 host.emit(output,host.scratch);
}

void range_store(CpuRangeHost host,address output,usize value,usize binding,usize index,u32 word) on cpu requires nonzero(host.emit) {
 write_bound_store(host.scratch,binding,index,word,value);
 host.emit(output,host.scratch);
}

void range_branch(CpuRangeHost host,address output,usize test,address yes,address no) on cpu
 requires nonzero(host.emit) requires nonzero(host.take) {
 write_branch(host.scratch,test,NativeBlocks(yes,no,host.block_bytes,host.take));
 host.emit(output,host.scratch);
}

void range_store_locals(Span values,usize carry,address part,address context,CpuRangeHost host) on cpu
 requires nonzero(host.emit) {
 usize slot=0u64;
 while(slot<values.count) {
  range_local_word(host,part,OP_STORE_LOCAL,carry+slot,word_at(values,slot));
  slot+=1u64;
 }
}

void range_add_count(usize slot,usize value,address part,address context,CpuRangeHost host) on cpu
 requires nonzero(host.reg) requires nonzero(host.emit) {
 usize before=host.reg(context,CpuRangeType::U32,0u64);
 usize after=host.reg(context,CpuRangeType::U32,0u64);
 range_local_word(host,part,OP_LOAD_LOCAL,before,slot);
 range_binary(host,part,after,NATIVE_ADD,before,value);
 range_local_word(host,part,OP_STORE_LOCAL,slot,after);
}

void range_segment_tail(CpuRangeInput input,usize carry,usize index,usize length_slot,
 inout usize local_end,address context,CpuRangeHost host) on cpu
 requires nonzero(host.reg) requires nonzero(host.local) requires nonzero(host.ir.inspect)
 requires nonzero(host.emit) requires nonzero(host.take) {
 address body=input.blocks.body;
 address yes=input.blocks.yes;
 address no=input.blocks.no;
 usize one=host.reg(context,CpuRangeType::U32,0u64);
 usize next=host.reg(context,CpuRangeType::U32,0u64);
 usize length=host.reg(context,CpuRangeType::U32,0u64);
 usize last=host.reg(context,CpuRangeType::Bool,0u64);
 range_constant(host,body,one,NATIVE_U32,1u64);
 range_binary(host,body,next,NATIVE_ADD,index,one);
 range_local_word(host,body,OP_LOAD_LOCAL,length,length_slot);
 range_binary(host,body,last,NATIVE_COMPARE,next,length);
 usize tail_slot=range_local(local_end,CpuRangeType::Bool,input.values.count,context,host);
 usize is_last=host.reg(context,CpuRangeType::Bool,0u64);
 usize next_head=host.reg(context,CpuRangeType::Bool,0u64);
 range_constant(host,yes,is_last,NATIVE_BOOL,1u64);
 range_local_word(host,yes,OP_STORE_LOCAL,tail_slot,is_last);
 range_load(host,no,next_head,input.source,next,input.head_word);
 range_local_word(host,no,OP_STORE_LOCAL,tail_slot,next_head);
 range_branch(host,body,last,yes,no);

 usize tail=host.reg(context,CpuRangeType::Bool,0u64);
 range_local_word(host,body,OP_LOAD_LOCAL,tail,tail_slot);
 usize segments=host.reg(context,CpuRangeType::U32,0u64);
 usize target=host.reg(context,CpuRangeType::U32,0u64);
 range_local_word(host,yes,OP_LOAD_LOCAL,segments,carry+input.values.count+1u64);
 range_binary(host,yes,target,NATIVE_SUBTRACT,segments,one);
 usize tail_field=0u64;
 while(tail_field<input.values.count) {
  usize value=host.reg(context,CpuRangeType::Value,tail_field);
  range_local_word(host,yes,OP_LOAD_LOCAL,value,carry+tail_field);
  range_store(host,yes,value,input.target,target,input.target_word+range_field_offset(input.values,tail_field,host.ir));
  tail_field+=1u64;
 }
 range_branch(host,body,tail,yes,no);
}

void keep_range_slot(address live,usize slot,bool local) on cpu {
 private_slots_insert(live,TilePrivateKey(local ? TilePrivateSpace::Local : TilePrivateSpace::Register,slot));
}

extern "C" CpuRangeBody cpu_range_body(CpuRangeInput input,CpuRangePlan plan,address context,CpuRangeHost host,address live) on cpu
 requires nonzero(host.ir.inspect)
 requires nonzero(host.reg) requires nonzero(host.local) requires nonzero(host.emit)
 requires nonzero(host.move_block) requires nonzero(host.take) requires nonzero(host.size) {
 address body=input.blocks.body;
 address yes=input.blocks.yes;
 address no=input.blocks.no;
 usize local_end=input.local_end;
 u32 payload=plan.payload_bytes;
 bool apply=plan.apply!=0;
 bool finish=plan.finish!=0;
 bool packed=plan.packed!=0;
 bool prefix=plan.prefix!=0;
 bool has_head=input.has_head!=0;
 bool counted=input.counted!=0;
 bool segment_prefix=input.pass==CpuRangePass::SegmentPrefix;
 bool scan=input.pass==CpuRangePass::Scan;
 bool history=has_head && !apply && !finish && !segment_prefix;
 bool reset_on_head=has_head && (scan || input.pass==CpuRangePass::SegmentReduce || finish);
 usize carry=range_local(local_end,CpuRangeType::Value,input.values.count,context,host);
 usize flag_slot=carry+input.values.count;
 if(has_head && !apply){range_local(local_end,CpuRangeType::Bool,input.values.count,context,host);}
 usize field=0u64;
 while(field<input.values.count){
  keep_range_slot(live,carry+field,true);
  field+=1u64;
 }
 if(history){keep_range_slot(live,flag_slot,true);}
 usize count_slot=0u64;
 if(counted){
  count_slot=range_local(local_end,CpuRangeType::U32,input.values.count,context,host);
  keep_range_slot(live,count_slot,true);
 }
 usize private_index=host.reg(context,CpuRangeType::U32,0u64);
 if(apply || finish){range_constant(host,body,private_index,NATIVE_U32,0u64);}
 usize length_slot=0u64;
 if(finish) {
  length_slot=range_local(local_end,CpuRangeType::U32,input.values.count,context,host);
  keep_range_slot(live,length_slot,true);
  usize length=host.reg(context,CpuRangeType::U32,0u64);
  range_load(host,body,length,input.temporary,private_index,payload);
  range_local_word(host,body,OP_STORE_LOCAL,length_slot,length);
 }
 if(apply || finish) {
  usize input_field=0u64;
  while(input_field<input.values.count) {
   usize value=host.reg(context,CpuRangeType::Value,input_field);
   range_load(host,body,value,input.temporary,private_index,range_field_offset(input.values,input_field,host.ir));
   range_local_word(host,body,OP_STORE_LOCAL,carry+input_field,value);
   input_field+=1u64;
  }
 }else{
  range_store_locals(input.initial,carry,body,context,host);
  if(history) {
   usize zero=host.reg(context,CpuRangeType::Bool,0u64);
   range_constant(host,body,zero,NATIVE_BOOL,0u64);
   range_local_word(host,body,OP_STORE_LOCAL,flag_slot,zero);
  }
 }
 if(counted) {
  usize value=host.reg(context,CpuRangeType::U32,0u64);
  if(finish) {
   range_load(host,body,value,input.temporary,private_index,payload+4);
  }else{
   range_constant(host,body,value,NATIVE_U32,0u64);
  }
  range_local_word(host,body,OP_STORE_LOCAL,count_slot,value);
 }
 usize initialization_end=host.size(body);
 usize index=host.reg(context,CpuRangeType::U32,0u64);
 write_register(host.scratch,OP_INDEX_VALUE,index);
 host.emit(body,host.scratch);
 usize head=0u64;
 if(has_head) {
  usize raw=host.reg(context,CpuRangeType::Bool,0u64);
  range_load(host,body,raw,input.source,index,packed ? payload : input.head_word);
  head=raw;
  if(counted && !packed) {
   usize zero=host.reg(context,CpuRangeType::U32,0u64);
   usize first=host.reg(context,CpuRangeType::Bool,0u64);
   head=host.reg(context,CpuRangeType::Bool,0u64);
   range_constant(host,body,zero,NATIVE_U32,0u64);
   range_binary(host,body,first,NATIVE_COMPARE,index,zero);
   range_binary(host,body,head,NATIVE_OR,raw,first);
  }
  if(apply) {
   unsafe_position<u32>(host.scratch)=OP_BREAK_VALUE;
   host.emit(yes,host.scratch);
   range_branch(host,body,head,yes,no);
  }else if(reset_on_head) {
   usize initial=0u64;
   while(initial<input.initial.count){
    keep_range_slot(live,word_at(input.initial,initial),false);
    initial+=1u64;
   }
   range_store_locals(input.initial,carry,yes,context,host);
   if(history) {
    usize flag=host.reg(context,CpuRangeType::Bool,0u64);
    range_constant(host,yes,flag,NATIVE_BOOL,1u64);
    range_local_word(host,yes,OP_STORE_LOCAL,flag_slot,flag);
   }
   if(counted) {
    usize before=host.reg(context,CpuRangeType::U32,0u64);
    usize one=host.reg(context,CpuRangeType::U32,0u64);
    usize after=host.reg(context,CpuRangeType::U32,0u64);
    range_local_word(host,yes,OP_LOAD_LOCAL,before,count_slot);
    range_constant(host,yes,one,NATIVE_U32,1u64);
    range_binary(host,yes,after,NATIVE_ADD,before,one);
    range_local_word(host,yes,OP_STORE_LOCAL,count_slot,after);
   }
   range_branch(host,body,head,yes,no);
  }
 }

 usize left_field=0u64;
 while(left_field<input.left.count) {
  range_local_word(host,body,OP_LOAD_LOCAL,word_at(input.left,left_field),carry+left_field);
  left_field+=1u64;
 }
 usize source_field=0u64;
 while(source_field<input.source_registers.count) {
  u32 offset=packed ? range_field_offset(input.values,source_field,host.ir)
   : apply ? input.target_word+range_field_offset(input.values,source_field,host.ir)
   : input.source_word+range_field_offset(input.source_values,source_field,host.ir);
  range_load(host,body,word_at(input.source_registers,source_field),apply ? input.target : input.source,index,offset);
  source_field+=1u64;
 }
 usize right_count=0u64;
 if(counted && packed) {
  right_count=host.reg(context,CpuRangeType::U32,0u64);
  range_load(host,body,right_count,input.source,index,payload+4);
 }
 host.move_block(body,input.blocks.project);
 if(scan || prefix) {
  usize scan_field=0u64;
  while(scan_field<input.left.count) {
   u32 offset=range_field_offset(input.values,scan_field,host.ir)+(packed ? 0 : input.target_word);
   range_store(host,body,word_at(input.left,scan_field),input.target,index,offset);
   scan_field+=1u64;
  }
  if(input.pass==CpuRangePass::ScanPrefix && has_head) {
   usize flag=host.reg(context,CpuRangeType::Bool,0u64);
   range_local_word(host,body,OP_LOAD_LOCAL,flag,flag_slot);
   range_store(host,body,flag,input.target,index,payload);
  }
  if(segment_prefix) {
   usize length=host.reg(context,CpuRangeType::U32,0u64);
   usize segments=host.reg(context,CpuRangeType::U32,0u64);
   write_uniform(host.scratch,length,0);
 host.emit(body,host.scratch);
   range_local_word(host,body,OP_LOAD_LOCAL,segments,count_slot);
   range_store(host,body,length,input.target,index,payload);
   range_store(host,body,segments,input.target,index,payload+4);
  }
 }
 address combine=input.blocks.combine;
 if(apply) {
  usize result_field=0u64;
  while(result_field<input.result.count) {
   range_store(host,combine,word_at(input.result,result_field),input.target,index,input.target_word+range_field_offset(input.values,result_field,host.ir));
   result_field+=1u64;
  }
 }else{
  range_store_locals(input.result,carry,combine,context,host);
 }
 if(has_head && prefix) {
  range_store_locals(input.projected,carry,yes,context,host);
  if(history) {
   usize flag=host.reg(context,CpuRangeType::Bool,0u64);
   range_constant(host,yes,flag,NATIVE_BOOL,1u64);
   range_local_word(host,yes,OP_STORE_LOCAL,flag_slot,flag);
  }
  range_branch(host,body,head,yes,combine);
 }else{
  host.move_block(body,combine);
 }
 if(counted && packed){range_add_count(count_slot,right_count,body,context,host);}
 if(finish){range_segment_tail(input,carry,index,length_slot,local_end,context,host);}
 usize loop_end=host.size(body);
 if(segment_prefix) {
  usize zero=host.reg(context,CpuRangeType::U32,0u64);
  usize total=host.reg(context,CpuRangeType::U32,0u64);
  range_constant(host,body,zero,NATIVE_U32,0u64);
  range_local_word(host,body,OP_LOAD_LOCAL,total,count_slot);
  range_store(host,body,total,input.count_binding,zero,input.count_word);
 }
 return CpuRangeBody(array<usize,2>(initialization_end,loop_end),carry,u32(apply && has_head));
}
