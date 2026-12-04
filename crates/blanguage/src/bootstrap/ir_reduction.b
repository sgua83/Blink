module bootstrap.ir_reduction;
import codec.ir_dataflow;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;

address reduction_byte(address uniform,usize reg) on cpu {return unsafe_address(address_bits(uniform)+u64(reg));}
extern "C" u32 reduction_uniform_operand(address uniform,usize reg) on cpu {
 return unsafe_position<u8>(reduction_byte(uniform,reg))!=u8(0)?1:0;
}
struct ReductionExtract { u32 eligible; u32 operation; usize inputs; };
ReductionExtract reduction_extract(Node source,address uniform,Host ir) on cpu requires nonzero(ir.inspect) {
 View value=ir.inspect(source);u32 operation;usize inputs=0u64;
 if(value.tag==OP_CONSTANT){operation=0;}
 else if(value.tag==OP_UNIFORM){operation=1;}
 else if(value.tag==OP_BUFFER_STRIDE){operation=2;}
 else if(value.tag==OP_UNARY){operation=3;inputs=1u64;}
 else if(value.tag==OP_BINARY){operation=4;inputs=2u64;}
 else if(value.tag==OP_CAST){operation=5;inputs=1u64;}
 else if(value.tag==OP_MATH){operation=6;inputs=value.first.count;}
 else if(value.tag==OP_SELECT_VALUE){operation=7;inputs=3u64;}
 else if(value.tag==OP_INTEGER_DIVIDE&&ir.inspect(value.left).tag==0){operation=8;inputs=1u64;}
 else{return ReductionExtract(0,0,0u64);}
 if(operands(source,ir,uniform,c_function(reduction_uniform_operand))==0){return ReductionExtract(0,0,0u64);}
 Results output=results(source,ir);Word next=next_result(output);
 while(next.present!=0){unsafe_position<u8>(reduction_byte(uniform,next.value))=u8(1);next=next_result(output);}
 return ReductionExtract(1,operation,inputs);
}
void reduction_extract_part(usize partition,address uniform,ReductionHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.open_part) requires nonzero(host.hoist)
 requires nonzero(host.move_instruction) requires nonzero(host.close_part) {
 Span code=host.open_part(host.context,partition);
 usize read=0u64;
 usize kept=0u64;
 while(read<code.count){
  Node inst=node_at(code,read,N_INSTRUCTION);
  ReductionExtract decision=reduction_extract(inst,uniform,host.ir);
  if(decision.eligible!=0){
   host.hoist(host.context,partition,inst.data,decision.operation,decision.inputs);
  }else{
   if(kept!=read){host.move_instruction(node_at(code,kept,N_INSTRUCTION).data,inst.data);}
   kept+=1u64;
  }
  read+=1u64;
 }
 host.close_part(host.context,partition,kept);
}
void reduction_copy_roots(Span values,usize offset,usize root,ReductionHost host) on cpu
 requires nonzero(host.push_root) {
 usize index=0u64;
 while(index<values.count){host.push_root(host.context,root,word_at(values,index)+offset);index+=1u64;}
}
extern "C" void reduction_prefix_definitions(Span code,Host ir,address definitions) on cpu
 requires nonzero(ir.inspect) {
 usize index=0u64;
 while(index<code.count){
  Results result=results(node_at(code,index,N_INSTRUCTION),ir);Word next=next_result(result);
  while(next.present!=0){
   unsafe_position<u8>(reduction_byte(definitions,next.value))=u8(1);
   next=next_result(result);
  }
  index+=1u64;
 }
}

extern "C" void reduction_kernel(ReductionInput input,ReductionHost host) on cpu requires nonzero(host.ir.inspect) requires nonzero(host.header) requires nonzero(host.clone) requires nonzero(host.rewrite.inspect) requires nonzero(host.push_root) requires nonzero(host.open_part) requires nonzero(host.hoist) requires nonzero(host.move_instruction) requires nonzero(host.close_part) requires nonzero(host.value_flow) {
 View source=host.ir.inspect(input.source);
 if(input.identity!=0){
  host.clone(host.context,1u64,source.left,0u64);
  View identity=host.ir.inspect(source.left);
  reduction_copy_roots(host.ir.inspect(identity.right).first,0u64,2u64,host);
 }
 bool project=input.project!=0&&source.first.count!=0u64;
 if(project){
  Node value=node_at(source.first,0u64,22);ReductionHeader base=host.header(host.context);
  RewriteSpan part=host.clone(host.context,2u64,value,base.locals);
  rewrite_offsets(part,host.rewrite,RewriteOffsets(base.registers,base.locals));
  View code=host.ir.inspect(value);
  reduction_copy_roots(host.ir.inspect(code.left).first,base.registers,0u64,host);
  reduction_copy_roots(host.ir.inspect(code.right).first,base.registers,1u64,host);
 }
 ReductionHeader base=host.header(host.context);
 RewriteSpan part=host.clone(host.context,3u64,source.right,base.locals);
 rewrite_offsets(part,host.rewrite,RewriteOffsets(base.registers,base.locals));
 View combine=host.ir.inspect(source.right);Span inputs=host.ir.inspect(combine.left).first;
 usize index=0u64;
 while(index<inputs.count){
  usize reg=word_at(inputs,index)+base.registers;
  if(index<source.a){host.push_root(host.context,3u64,reg);}
  else{
   host.push_root(host.context,4u64,reg);
   if(!project){host.push_root(host.context,0u64,reg);host.push_root(host.context,1u64,reg);}
  }
  index+=1u64;
 }
 reduction_copy_roots(host.ir.inspect(combine.right).first,base.registers,5u64,host);
 ReadStorage uniform=ReadStorage(address(),0u64);
 reserve_reads(uniform,host.header(host.context).registers,size_of<u8>(),READ_HEAP_ZERO);
 usize partition=1u64;
 while(partition<4u64){reduction_extract_part(partition,uniform.data,host);partition+=1u64;}
 release_reads(uniform);
 host.value_flow(host.context);
}
