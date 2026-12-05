module bootstrap.device_condition_symbols;
import bootstrap.condition_relation_expression;
import bootstrap.fact_key;
import bootstrap.names;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import codec.builtin_type;

extern "C" bool valid_graph_scalar(u32 tag) on cpu {
 return tag==1||tag==2||tag==4||tag==5||(tag>=7&&tag<=10);
}
address graph_entry<T>(address base,u64 index) on cpu {
 return unsafe_address(address_bits(base)+index*size_of<T>());
}
T graph_row<T>(address base,u64 index) on cpu {
 return unsafe_position<T>(graph_entry<T>(base,index));
}
// A round retains its original fact records through packing and device completion.
struct DeviceFactSource {
 FactView fact;
 array<u32,8> code;
 RelationExpression expression;
 u64 mask;
 u64 value;
 u32 inline_code;
 bool admitted;
};

u32 device_integer_scalar(address source) on cpu {
 BuiltinScalar scalar=fact_scalar_tag(source);
 u32 tag=u32(scalar);
 return valid_graph_scalar(tag)?tag:4294967295;
}

DeviceFactSource device_fact_source(address source) on cpu {
 FactView fact=read_fact_fields(source);
 u32 absent=4294967295;
 let empty_operand=InternalOperand(address(),0u64,address(),0);
 let empty_expression=RelationExpression(0,0,address(),empty_operand,empty_operand,address());
 DeviceFactSource atom=DeviceFactSource(fact,array<u32,8>(u32(fact.kind),0,0,0,0,absent,absent,absent),
  empty_expression,0u64,0u64,0,true);
 if(fact.kind==FactKind::Outside || fact.kind==FactKind::Predicate){
  atom.admitted=false;
 }else if(fact.kind==FactKind::Index){
  DomainCastView domain=inspect_domain_cast(fact.payload);
  if(domain.kind==DomainKind::KnownBits){
   u32 scalar=device_integer_scalar(domain.low);
   atom.admitted=scalar!=absent;
   atom.inline_code=scalar==absent ? 0 : 2147483648+scalar;
   atom.mask=domain.mask;
   atom.value=domain.value;
  }else if(domain.kind==DomainKind::Computed){
   atom.expression=binary_relation_expression(fact.payload);
  }else{
   atom.admitted=domain.kind==DomainKind::Upper || domain.kind==DomainKind::CommonRange;
  }
 }else if(fact.kind==FactKind::Minimum || fact.kind==FactKind::Maximum || fact.kind==FactKind::Below){
  u32 scalar=device_integer_scalar(fact.scalar);
  atom.admitted=scalar!=absent;
  atom.code[1]=scalar;
  atom.code[2]=fact.flag;
  atom.code[3]=u32(fact.value&4294967295u64);
  atom.code[4]=u32(fact.value>>32);
 }else if(fact.kind==FactKind::Boolean){
  atom.code[2]=fact.flag;
 }
 return atom;
}


struct CodeKey { address source; array<u32,8> row; u32 index; };
struct ExpressionKey { u32 operation; u32 scalar; u32 index; };
struct ConstantKey { u32 scalar; u64 bits; u32 index; };
struct GraphCodeCell { OrderedNode links; CodeKey key; };
struct GraphExpressionCell { OrderedNode links; ExpressionKey key; };
struct GraphConstantCell { OrderedNode links; ConstantKey key; };

i32 graph_compare(u64 a,u64 b) on cpu {
 if(a<b){return i32(-1);}
 if(a>b){return i32(1);}
 return i32(0);
}
extern "C" bool graph_name_before(address a,address b,address context) on cpu {
 return order_identity(unsafe_position<address>(a),unsafe_position<address>(b))<i32(0);
}
extern "C" bool graph_atom_before(address left,address right,address context) on cpu {
 let a=unsafe_position<array<u32,7>>(left);
 let b=unsafe_position<array<u32,7>>(right);
 for(index in 0..7){
  if(a[index]!=b[index]){return a[index]<b[index];}
 }
 return false;
}
extern "C" i32 graph_code_order(address a,address b) on cpu {
 let left=unsafe_position<CodeKey>(a);
 let right=unsafe_position<CodeKey>(b);
 for(index in 0..8){
  let order=graph_compare(u64(left.row[index]),u64(right.row[index]));
  if(order!=i32(0)){return order;}
 }
 if(left.row[0]!=1){return i32(0);}
 return order_domain(left.source,right.source);
}
extern "C" i32 graph_expression_order(address a,address b) on cpu {
 let left=unsafe_position<ExpressionKey>(a);
 let right=unsafe_position<ExpressionKey>(b);
 let operation=graph_compare(u64(left.operation),u64(right.operation));
 return operation!=i32(0)?operation:graph_compare(u64(left.scalar),u64(right.scalar));
}
extern "C" i32 graph_constant_order(address a,address b) on cpu {
 let left=unsafe_position<ConstantKey>(a);
 let right=unsafe_position<ConstantKey>(b);
 let scalar=graph_compare(u64(left.scalar),u64(right.scalar));
 return scalar!=i32(0)?scalar:graph_compare(left.bits,right.bits);
}
extern "C" u32 graph_name(address names,u64 count,address key) on cpu {
 if(key==address()){return ABSENT;}
 u64 low=0u64;
 u64 high=count;
 while(low<high){
  u64 mid=low+(high-low)/2u64;
  let other=graph_row<address>(names,mid);
  if(order_identity(other,key)<i32(0)){low=mid+1u64;}else{high=mid;}
 }
 return u32(low);
}
u32 graph_expression(address owner,RelationExpression expression) on cpu {
 ExpressionKey key=ExpressionKey(expression.operation,u32(fact_scalar_tag(expression.scalar)),
  u32(unsafe_position<OrderedTree>(owner).count));
 let at=ordered_tree_seek(owner,size_of<GraphExpressionCell>(),address_of(key),c_function(graph_expression_order));
 if(at.entry!=address()){return unsafe_position<ExpressionKey>(at.entry).index;}
 let target=ordered_tree_insert_slot(owner,size_of<GraphExpressionCell>(),at.parent,at.order);
 unsafe_position<ExpressionKey>(target)=key;
 return key.index;
}
u32 graph_operand(inout SourceBuild graph,InternalOperand operand) on cpu {
 if(operand.is_constant==0){return graph_name(graph.names,graph.names_count,operand.identity);}
 let owner=address_of(graph.constants);
 ConstantKey key=ConstantKey(u32(fact_scalar_tag(operand.scalar)),operand.bits,
  u32(graph.constants.count));
 let at=ordered_tree_seek(owner,size_of<GraphConstantCell>(),address_of(key),c_function(graph_constant_order));
 if(at.entry!=address()){return INLINE_CODE+unsafe_position<ConstantKey>(at.entry).index;}
 let target=ordered_tree_insert_slot(owner,size_of<GraphConstantCell>(),at.parent,at.order);
 unsafe_position<ConstantKey>(target)=key;
 return INLINE_CODE+key.index;
}
u32 graph_code(inout SourceBuild graph,DeviceFactSource atom,address source) on cpu {
 if(atom.fact.kind==FactKind::Equal){return 0;}
 if(atom.inline_code!=0){return atom.inline_code;}
 CodeKey key=CodeKey(atom.fact.payload,atom.code,u32(graph.codes_count));
 if(atom.expression.present!=0){
  key.row[5]=graph_expression(address_of(graph.expressions),atom.expression);
  key.row[6]=graph_operand(graph,atom.expression.left);
  key.row[7]=graph_operand(graph,atom.expression.right);
 }
 let owner=address_of(graph.keys);
 let at=ordered_tree_seek(owner,size_of<GraphCodeCell>(),address_of(key),c_function(graph_code_order));
 if(at.entry!=address()){return unsafe_position<CodeKey>(at.entry).index;}
 let target=ordered_tree_insert_slot(owner,size_of<GraphCodeCell>(),at.parent,at.order);
 unsafe_position<CodeKey>(target)=key;
 unsafe_position<address>(graph_entry<address>(graph.code_source,graph.codes_count))=source;
 unsafe_position<array<u32,8>>(graph_entry<array<u32,8>>(graph.codes,graph.codes_count))=key.row;
 graph.codes_count+=1u64;
 return key.index;
}
void push_graph_name(address names,inout u64 count,address name) on cpu {
 if(name!=address()){
  unsafe_position<address>(graph_entry<address>(names,count))=name;
  count+=1u64;
 }
}
extern "C" bool gather_graph_names(address facts,address names,address counter) on cpu {
 if(facts==address()){return true;}
 FactCursor cursor=fact_tree_cursor(facts);
 while(true){
  let key=fact_tree_next(facts,address_of(cursor),0);
  if(key==address()){break;}
  let atom=device_fact_source(key);
  if(!atom.admitted){return false;}
  push_graph_name(names,unsafe_position<u64>(counter),atom.fact.first);
  push_graph_name(names,unsafe_position<u64>(counter),atom.fact.second);
  if(atom.expression.present!=0){
   push_graph_name(names,unsafe_position<u64>(counter),atom.expression.left.identity);
   push_graph_name(names,unsafe_position<u64>(counter),atom.expression.right.identity);
  }
 }
 return true;
}
extern "C" u64 unique_graph_names(address names,u64 count) on cpu {
 sort_rows<address>(names,count,address(),c_function(graph_name_before));
 u64 previous=0u64;
 u64 next=0u64;
 while(previous<count){
  let key=graph_row<address>(names,previous);
  if(next==0u64||order_identity(graph_row<address>(names,next-1u64),key)!=i32(0)){
   unsafe_position<address>(graph_entry<address>(names,next))=key;
   next+=1u64;
  }
  previous+=1u64;
 }
 return next;
}
void append_atoms(inout SourceBuild graph,address facts) on cpu {
 if(facts==address()){return;}
 FactCursor cursor=fact_tree_cursor(facts);
 while(true){
  let source=fact_tree_next(facts,address_of(cursor),0);
  if(source==address()){break;}
  let atom=device_fact_source(source);
  u32 first=graph_name(graph.names,graph.names_count,atom.fact.first);
  u32 second=graph_name(graph.names,graph.names_count,atom.fact.second);
  u32 code=graph_code(graph,atom,source);
  unsafe_position<array<u32,7>>(graph_entry<array<u32,7>>(graph.atoms,graph.atoms_count))=
   array<u32,7>(first,second,code,u32(atom.mask&4294967295u64),u32(atom.mask>>32),
      u32(atom.value&4294967295u64),u32(atom.value>>32));
  graph.atoms_count+=1u64;
 }
}
extern "C" void clear_graph_tables(address owner) on cpu {
 fact_tree_clear(address_of(unsafe_position<SourceBuild>(owner).keys));
 fact_tree_clear(address_of(unsafe_position<SourceBuild>(owner).constants));
 fact_tree_clear(address_of(unsafe_position<SourceBuild>(owner).expressions));
}

extern "C" void sort_graph_atoms(address atoms,u64 count) on cpu {
 sort_rows<array<u32,7>>(atoms,count,address(),c_function(graph_atom_before));
}
extern "C" void append_graph_atoms(address owner,address facts) on cpu {
 append_atoms(unsafe_position<SourceBuild>(owner),facts);
}
