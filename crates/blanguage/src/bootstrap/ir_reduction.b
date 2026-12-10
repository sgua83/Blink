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
void reduction_extract_part(usize partition,address part,address uniform,ReductionHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.open_part) requires nonzero(host.hoist)
 requires nonzero(host.close_part) {
 Span code=host.open_part(part);
 usize read=0u64;
 usize kept=0u64;
 while(read<code.count){
  Node inst=node_at(code,read,N_INSTRUCTION);
  ReductionExtract decision=reduction_extract(inst,uniform,host.ir);
  if(decision.eligible!=0){
   host.hoist(host.context,partition,inst.data,decision.operation,decision.inputs);
  }else{
   if(kept!=read){move_ir_row(code,kept,read);}
   kept+=1u64;
  }
  read+=1u64;
 }
 host.close_part(part,kept);
}
void reduction_copy_roots(Span values,usize offset,address root,ReductionHost host) on cpu
 requires nonzero(host.push_root) {
 usize index=0u64;
 while(index<values.count){host.push_root(root,word_at(values,index)+offset);index+=1u64;}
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

extern "C" void reduction_kernel(ReductionInput input,ReductionHost host) on cpu requires nonzero(host.ir.inspect) requires nonzero(host.clone) requires nonzero(host.rewrite.inspect) requires nonzero(host.push_root) requires nonzero(host.open_part) requires nonzero(host.hoist) requires nonzero(host.close_part) {
 View source=host.ir.inspect(input.source);
 usize base_registers=0u64;
 usize base_locals=0u64;
 if(input.identity!=0){
  ReductionClone cloned=host.clone(host.context,host.parts[0],source.left,0u64);
  base_registers=cloned.registers;
  base_locals=cloned.locals;
  View identity=host.ir.inspect(source.left);
  reduction_copy_roots(host.ir.inspect(identity.right).first,0u64,host.roots[2],host);
 }
 bool project=input.project!=0&&source.first.count!=0u64;
 if(project){
  Node value=node_at(source.first,0u64,N_VALUE_CODE);
  ReductionClone cloned=host.clone(host.context,host.parts[1],value,base_locals);
  rewrite_offsets(cloned.code,host.rewrite,RewriteOffsets(base_registers,base_locals));
  View code=host.ir.inspect(value);
  reduction_copy_roots(host.ir.inspect(code.left).first,base_registers,host.roots[0],host);
  reduction_copy_roots(host.ir.inspect(code.right).first,base_registers,host.roots[1],host);
  base_registers=cloned.registers;
  base_locals=cloned.locals;
 }
 ReductionClone combined=host.clone(host.context,host.parts[2],source.right,base_locals);
 rewrite_offsets(combined.code,host.rewrite,RewriteOffsets(base_registers,base_locals));
 View combine=host.ir.inspect(source.right);Span inputs=host.ir.inspect(combine.left).first;
 usize index=0u64;
 while(index<inputs.count){
  usize reg=word_at(inputs,index)+base_registers;
  if(index<source.a){host.push_root(host.roots[3],reg);}
  else{
   host.push_root(host.roots[4],reg);
   if(!project){host.push_root(host.roots[0],reg);host.push_root(host.roots[1],reg);}
  }
  index+=1u64;
 }
 reduction_copy_roots(host.ir.inspect(combine.right).first,base_registers,host.roots[5],host);
 ReadStorage uniform=ReadStorage(address(),0u64);
 reserve_reads(uniform,combined.registers,size_of<u8>(),READ_HEAP_ZERO);
 u32 partition=0;
 while(partition<3){reduction_extract_part(u64(partition)+1u64,host.parts[partition],uniform.data,host);partition+=1;}
 release_reads(uniform);
}
