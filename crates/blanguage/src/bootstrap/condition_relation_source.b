module bootstrap.condition_relation_source;
import codec.builtin_type;
import codec.scalar_ranges;
import bootstrap.integer_ranges;
import bootstrap.fact_key;
import bootstrap.numeric_bounds;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

void stack_push<T>(inout TraversalStack stack,T value) on cpu {
    unsafe_position<T>(traversal_append(stack,size_of<T>()))=value;
}

T stack_pop<T>(inout TraversalStack stack) on cpu {
    return unsafe_position<T>(traversal_pop(stack,size_of<T>()));
}

RelationExpression select_relation_source_expression(RelationSourceQuery input,address id) on cpu {
 address root=relation_root(input.bounds,id);
 let tag=fact_scalar_tag(input.scalar);
 FactCursor cursor=fact_tree_cursor(input.facts);
 while(true){
  address key=fact_tree_next(input.facts,address_of(cursor),0);
  if(key==address()){break;}
  FactView fact=inspect_fact(key);
  if(fact.kind!=FactKind::Index){continue;}
  RelationExpression expression=binary_relation_expression(fact.payload);
  if(expression.present!=0 && fact_scalar_tag(expression.scalar)==tag &&
      order_identity(relation_root(input.bounds,fact.first),root)==0){return expression;}
 }
 InternalOperand empty=InternalOperand(address(),0u64,address(),0);
 return RelationExpression(0,0,address(),empty,empty,address());
}

struct RelationSourceWork { address identity; u32 ready; };

RelationSourcePlan build_relation_source_plan(RelationSourceQuery input,address left,address right) on cpu {
 InternalScalar info=relation_scalar_info(input.scalar);
 RelationRange a=relation_bounds(input.bounds,left,input.scalar,info);
 RelationRange b=relation_bounds(input.bounds,right,input.scalar,info);
 IdentityKey zero=IdentityKey(IdentityKind::Register,0,0u64,0u64,0u64);
 RelationSourcePlan plan=RelationSourcePlan(RelationSourceState::Absent,zero,TraversalStack(address(),0u64,0u64));
 if(range_less(a.upper,b.lower)){plan.state=RelationSourceState::Proven;return plan;}
 TraversalStack work=TraversalStack(address(),0u64,0u64);
 OrderedTree seen=OrderedTree(address(),0u64,0u64,0u64);
 address seen_ref=unsafe_address(address_bits(address_of(seen)));
 let stride=size_of<OrderedNode>()+size_of<IdentityKey>();
 stack_push(work,RelationSourceWork(left,0));
 stack_push(work,RelationSourceWork(right,0));
 address source=address();
 bool resolved=true;
 while(work.length!=0u64){
  RelationSourceWork frame=stack_pop<RelationSourceWork>(work);
  address root=relation_root(input.bounds,frame.identity);
  RelationRange bounds=relation_root_bounds(input.bounds.limits,root,input.scalar,info);
  if(relation_wide_equal(bounds.lower,bounds.upper)){continue;}
  if(frame.ready!=0){stack_push(plan.order,make_key_identity(capture_key_identity(frame.identity)));continue;}
  OrderedPlace place=ordered_tree_seek(seen_ref,stride,root,c_function(order_identity));
  if(place.entry!=address()){continue;}
  address entry=ordered_tree_insert_slot(seen_ref,stride,place.parent,place.order);
  unsafe_position<IdentityKey>(entry)=make_key_identity(capture_key_identity(root));
  RelationExpression expression=select_relation_source_expression(input,frame.identity);
  if(expression.present!=0){
   stack_push(work,RelationSourceWork(frame.identity,1));
   if(expression.left.is_constant==0){stack_push(work,RelationSourceWork(expression.left.identity,0));}
   if(expression.right.is_constant==0){stack_push(work,RelationSourceWork(expression.right.identity,0));}
  }else{
   if(source!=address()&&order_identity(source,root)!=0){resolved=false;break;}
   source=root;
  }
 }
 fact_tree_clear(seen_ref);
 traversal_stack_drop(work);
 if(resolved&&source!=address()){
  plan.state=RelationSourceState::SingleSource;
  plan.source=make_key_identity(capture_key_identity(source));
 }
 return plan;
}

struct RelationPiece { IdentityKey key; BitRange ordered; };

void put_relation_piece(address pieces,address id,BitRange ordered) on cpu {
 let stride=size_of<OrderedNode>()+size_of<RelationPiece>();
 OrderedPlace place=ordered_tree_seek(pieces,stride,id,c_function(order_identity));
 address entry=place.entry;
 if(entry==address()){
  entry=ordered_tree_insert_slot(pieces,stride,place.parent,place.order);
  unsafe_position<RelationPiece>(entry).key=make_key_identity(capture_key_identity(id));
 }
 unsafe_position<RelationPiece>(entry).ordered=ordered;
}

RelationRange read_relation_piece(RelationSourceQuery input,address pieces,address id,InternalScalar info) on cpu {
 address root=relation_root(input.bounds,id);
 let stride=size_of<OrderedNode>()+size_of<RelationPiece>();
 address entry=ordered_tree_seek(pieces,stride,root,c_function(order_identity)).entry;
 if(entry==address()){return relation_root_bounds(input.bounds.limits,root,input.scalar,info);}
 BitRange ordered=unsafe_position<RelationPiece>(entry).ordered;
 return RelationRange(1,relation_number(info,ordered.lower^info.bias),relation_number(info,ordered.upper^info.bias));
}

RelationRange source_operand_range(RelationSourceQuery input,address pieces,InternalOperand operand,InternalScalar info) on cpu {
 if(operand.is_constant!=0){
  if(fact_scalar_tag(operand.scalar)!=fact_scalar_tag(input.scalar)){return RelationRange(0,relation_zero(),relation_zero());}
  IntegerWide at=IntegerWide(operand.bits^info.bias,0u64);return RelationRange(1,at,at);
 }
 RelationRange value=read_relation_piece(input,pieces,operand.identity,info);
 return RelationRange(1,IntegerWide((value.lower.low&info.mask)^info.bias,0u64),IntegerWide((value.upper.low&info.mask)^info.bias,0u64));
}

bool source_below_at(RelationSourceQuery input,address left,address right,TraversalStack order,address pieces,
    InternalScalar info,ComputedIntegerType encoding) on cpu {
 u64 index=0u64;
 while(index<order.length){
  address id=stack_slot(order.records,index,size_of<IdentityKey>());
  index+=1u64;
  RelationRange bounds=read_relation_piece(input,pieces,id,info);
  if(range_less(bounds.upper,bounds.lower)){return true;}
  if(relation_wide_equal(bounds.lower,bounds.upper)){continue;}
  RelationExpression expression=select_relation_source_expression(input,id);
  if(expression.present==0){return false;}
  RelationRange a=source_operand_range(input,pieces,expression.left,info);
  if(a.present==0){return false;}
  RelationRange b=source_operand_range(input,pieces,expression.right,info);
  if(b.present==0){return false;}
  if((expression.operation==3||expression.operation==4)&&b.lower.low<=info.bias&&info.bias<=b.upper.low){return false;}
  BitRange value=computed_range_hull(expression.operation,encoding,BitRange(a.lower.low,a.upper.low),
   BitRange(b.lower.low,b.upper.low),BitRange((bounds.lower.low&info.mask)^info.bias,(bounds.upper.low&info.mask)^info.bias));
  if(value.lower>value.upper){return true;}
  put_relation_piece(pieces,relation_root(input.bounds,id),value);
 }
 RelationRange a=read_relation_piece(input,pieces,left,info);
 RelationRange b=read_relation_piece(input,pieces,right,info);
 return range_less(a.upper,a.lower)||range_less(b.upper,b.lower)||range_less(a.upper,b.lower);
}

extern "C" u32 relation_source_plan(address facts,address roots,address scalar,address left,address right,address out_source) on cpu {
 OrderedTree limits=OrderedTree(address(),0u64,0u64,0u64);
 address limits_ref=unsafe_address(address_bits(address_of(limits)));
 numeric_bounds(facts,roots,limits_ref);
 RelationSourcePlan plan=build_relation_source_plan(RelationSourceQuery(facts,RelationBoundStore(limits_ref,roots),scalar),left,right);
 u32 state=u32(plan.state);
 if(plan.state==RelationSourceState::SingleSource){
  unsafe_position<IdentityKey>(out_source)=plan.source;
 }
 traversal_stack_drop(plan.order);
 fact_tree_clear(limits_ref);
 return state;
}

extern "C" u32 relation_source_below(address facts,address roots,address scalar,address left,address right,RangeInput intervals) on cpu
 requires nonzero(intervals.get) {
 OrderedTree limits=OrderedTree(address(),0u64,0u64,0u64);
 address limits_ref=unsafe_address(address_bits(address_of(limits)));
 numeric_bounds(facts,roots,limits_ref);
 RelationSourceQuery input=RelationSourceQuery(facts,RelationBoundStore(limits_ref,roots),scalar);
 RelationSourcePlan plan=build_relation_source_plan(input,left,right);
 u32 result=0;
 if(plan.state==RelationSourceState::Proven){
  result=1;
 }else if(plan.state==RelationSourceState::SingleSource){
  InternalScalar info=relation_scalar_info(input.scalar);
  ComputedIntegerType encoding=ComputedIntegerType(info.width,info.kind==1 ? 1 : 0,0,info.mask,info.bias);
  address source=unsafe_address(address_bits(address_of(plan.source)));
  BitRange base=numeric_limits(input.bounds.limits,source,input.scalar);
  result=1;
  u64 index=0u64;
  while(index<intervals.count){
   BitRange interval=intervals.get(intervals.values,index);
   OrderedTree pieces=OrderedTree(address(),0u64,0u64,0u64);
   address borrowed=unsafe_address(address_bits(address_of(pieces)));
   put_relation_piece(borrowed,source,BitRange(max(base.lower,interval.lower),min(base.upper,interval.upper)));
   bool below=source_below_at(input,left,right,plan.order,borrowed,info,encoding);
   fact_tree_clear(borrowed);
   if(!below){result=0;break;}
   index+=1u64;
  }
 }
 traversal_stack_drop(plan.order);
 fact_tree_clear(limits_ref);
 return result;
}

