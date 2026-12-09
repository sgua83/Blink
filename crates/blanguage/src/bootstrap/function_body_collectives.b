module bootstrap.function_body_collectives;

bool local_spelling<const N:u32>(address bytes,u64 length,read array<u8,N> expected) on cpu {
 if(length!=u64(N)){return false;}for(i in 0..N){if(unsafe_position<u8>(unsafe_address(address_bits(bytes)+u64(i)))!=expected[i]){return false;}}return true;
}
T binding_node<T>(address nodes,u64 offset) on cpu {return unsafe_position<T>(binding_at(nodes,offset));}
extern "C" ValueKernelSource impl_value_kernel_source(SignatureNode source) on cpu {
 ValueKernelSource result=ValueKernelSource(ValueKernelError::Valid,0,source.offset,Text(0,bootstrap.ast_storage::Span(0u64,0u64)),Slice(0u64,0u64),Slice(0u64,0u64));
 ExprNode expression=binding_node<ExprNode>(source.storage.nodes,source.offset);
 match(expression.kind){
  ExprKind::Call(value){
   address bytes=binding_at(value.name.kind==0?source.storage.source:source.storage.text,value.name.range.start);
   if(local_spelling(bytes,value.name.range.end-value.name.range.start,"bind")){
    if(value.arguments.count==0u64){result.error=ValueKernelError::Missing;return result;}
    result.reference=binding_member(source.storage.nodes,value.arguments,0u64);
    result.captures=Slice(value.arguments.offset+8u64,value.arguments.count-1u64);
   }
  }
  ExprKind::Number(unused){}
  ExprKind::StaticU32(unused){}
  ExprKind::Bool(unused){}
  ExprKind::Name(unused){}
  ExprKind::Member(unused){}
  ExprKind::Index(unused){}
  ExprKind::Invoke(unused){}
  ExprKind::Construct(unused){}
  ExprKind::Specialize(unused){}
  ExprKind::FunctionRef(unused){}
  ExprKind::Cooperate(unused){}
  ExprKind::Target(unused){}
  ExprKind::Unary(unused){}
  ExprKind::Binary(unused){}
  ExprKind::Select(unused){}

 }
 ExprNode reference=binding_node<ExprNode>(source.storage.nodes,result.reference);
 match(reference.kind){
  ExprKind::Name(value){result.name=value;}
  ExprKind::FunctionRef(value){result.name=value.name;result.types=value.types;result.explicit=1;}
  ExprKind::Number(unused){result.error=ValueKernelError::Reference;}
  ExprKind::StaticU32(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Bool(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Member(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Index(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Call(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Invoke(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Construct(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Specialize(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Cooperate(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Target(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Unary(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Binary(unused){result.error=ValueKernelError::Reference;}
  ExprKind::Select(unused){result.error=ValueKernelError::Reference;}

 }
 return result;
}
extern "C" u32 impl_value_kernel_signature(SignatureNode declaration,u32 invocation,u64 parameters,u64 captures) on cpu {
 FunctionNode function=binding_node<FunctionNode>(declaration.storage.nodes,declaration.offset);
 if(invocation==0||function.kind!=0||function.target!=0||function.params.count!=parameters+captures){return 0;}
 u64 i=0u64;while(i<function.params.count){
  ParamNode parameter=binding_node<ParamNode>(declaration.storage.nodes,binding_member(declaration.storage.nodes,function.params,i));
  TypeNode type=binding_node<TypeNode>(declaration.storage.nodes,parameter.ty.offset);
  if(parameter.access!=0||type.dataset!=0||type.tile!=0||type.view!=0){return 0;}
  i+=1u64;
 }
 return 1;
}
ValueKernelStep value_kernel_operation(ValueCursor state,ValueKernelFacts facts) on cpu {
 ValueKernelStep result=ValueKernelStep(state,ValueKernelNeed::Publish,state.index);
 if(state.phase==0){result.cursor.phase=1;result.need=ValueKernelNeed::Resolve;return result;}
 if(state.phase==1){if(facts.unique==0){result.need=ValueKernelNeed::Unknown;return result;}result.cursor.phase=2;result.need=ValueKernelNeed::Signature;return result;}
 if(state.phase==2){if(facts.valid==0){result.need=ValueKernelNeed::InvalidSignature;return result;}result.cursor.phase=3;result.cursor.index=0u64;result.need=ValueKernelNeed::Begin;return result;}
 if(state.phase==3){if(state.index<facts.parameters){result.cursor.index+=1u64;result.need=ValueKernelNeed::Parameter;return result;}result.cursor.phase=4;result.cursor.index=0u64;result.need=ValueKernelNeed::BeginCaptures;return result;}
 if(state.phase==4){if(state.index<facts.captures){result.cursor.phase=5;result.need=ValueKernelNeed::Capture;return result;}result.cursor.phase=6;result.need=ValueKernelNeed::EndCaptures;return result;}
 if(state.phase==5){if(facts.uniform==0||facts.views!=0||facts.reads!=0||facts.writes!=0){result.need=ValueKernelNeed::InvalidCapture;return result;}result.cursor.phase=4;result.cursor.index+=1u64;result.need=ValueKernelNeed::PushCapture;return result;}
 if(state.phase==6){if(facts.explicit!=0){result.cursor.phase=7;result.need=ValueKernelNeed::Explicit;return result;}result.cursor.phase=8;result.need=ValueKernelNeed::Specialize;return result;}
 if(state.phase==7){result.cursor.phase=8;result.need=ValueKernelNeed::Specialize;return result;}
 if(state.phase==8){result.cursor.phase=9;result.need=ValueKernelNeed::Origin;return result;}
 if(state.phase==9){result.cursor.phase=10;result.need=ValueKernelNeed::Invoke;return result;}
 if(state.phase==10){result.cursor.phase=11;result.need=ValueKernelNeed::Ordinary;return result;}
 if(state.phase==11){result.cursor.phase=12;result.need=ValueKernelNeed::Value;return result;}
 if(state.phase==12){result.cursor.phase=13;result.need=ValueKernelNeed::Same;return result;}
 return result;
}
extern "C" ValueKernelStep impl_advance_value_kernel(inout ValueCursor cursor, inout ValueKernelFacts facts,
    address context, cfn<u32,address,ValueKernelStep,inout<ValueKernelFacts>> apply) on cpu requires nonzero(apply) {
    while (true) {
        ValueKernelStep step = value_kernel_operation(cursor,facts);
        cursor = step.cursor;
        if (step.need == ValueKernelNeed::Unknown || step.need == ValueKernelNeed::InvalidSignature || step.need == ValueKernelNeed::Begin || step.need == ValueKernelNeed::Capture || step.need == ValueKernelNeed::InvalidCapture || step.need == ValueKernelNeed::Explicit || step.need == ValueKernelNeed::Specialize || step.need == ValueKernelNeed::Invoke || step.need == ValueKernelNeed::Publish) { return step; }
        if (apply(context,step,facts) == 0) { return step; }
    }
}
extern "C" CollectiveFieldSyntax impl_collective_field_syntax(SignatureNode source) on cpu {
 CollectiveFieldSyntax result=CollectiveFieldSyntax(0,0,Text(0,bootstrap.ast_storage::Span(0u64,0u64)));
 ExprNode expression=binding_node<ExprNode>(source.storage.nodes,source.offset);
 match(expression.kind){
 ExprKind::Name(value){result.named=1;result.name=value;}
 ExprKind::Member(value){result.member=1;}
 ExprKind::Number(unused){}
 ExprKind::StaticU32(unused){}
 ExprKind::Bool(unused){}
 ExprKind::Index(unused){}
 ExprKind::Call(unused){}
 ExprKind::Invoke(unused){}
 ExprKind::Construct(unused){}
 ExprKind::Specialize(unused){}
 ExprKind::FunctionRef(unused){}
 ExprKind::Cooperate(unused){}
 ExprKind::Target(unused){}
 ExprKind::Unary(unused){}
 ExprKind::Binary(unused){}
 ExprKind::Select(unused){}

 }
 return result;
}
extern "C" u32 impl_collective_project(SignatureNode source,address context,CollectiveProjectionHost host) on cpu requires nonzero(host.root) requires nonzero(host.field) {
 ExprNode expression=binding_node<ExprNode>(source.storage.nodes,source.offset);
 match(expression.kind){
 ExprKind::Member(value){if(impl_collective_project(SignatureNode(source.storage,value.base.offset),context,host)==0){return 0;}return host.field(context,value.field);}
 ExprKind::Number(unused){return host.root(context,source.offset);}
 ExprKind::StaticU32(unused){return host.root(context,source.offset);}
 ExprKind::Bool(unused){return host.root(context,source.offset);}
 ExprKind::Name(unused){return host.root(context,source.offset);}
 ExprKind::Index(unused){return host.root(context,source.offset);}
 ExprKind::Call(unused){return host.root(context,source.offset);}
 ExprKind::Invoke(unused){return host.root(context,source.offset);}
 ExprKind::Construct(unused){return host.root(context,source.offset);}
 ExprKind::Specialize(unused){return host.root(context,source.offset);}
 ExprKind::FunctionRef(unused){return host.root(context,source.offset);}
 ExprKind::Cooperate(unused){return host.root(context,source.offset);}
 ExprKind::Target(unused){return host.root(context,source.offset);}
 ExprKind::Unary(unused){return host.root(context,source.offset);}
 ExprKind::Binary(unused){return host.root(context,source.offset);}
 ExprKind::Select(unused){return host.root(context,source.offset);}

 }
}
extern "C" CollectivePrefixInput impl_collective_prefix_input(SignatureNode source) on cpu {
 CollectivePrefixInput result=CollectivePrefixInput(CollectivePrefixKind::Plain,source.offset,0u64,Text(0,bootstrap.ast_storage::Span(0u64,0u64)));
 ExprNode expression=binding_node<ExprNode>(source.storage.nodes,source.offset);
 match(expression.kind){
 ExprKind::Call(value){
  address bytes=binding_at(value.name.kind==0?source.storage.source:source.storage.text,value.name.range.start);
  if(local_spelling(bytes,value.name.range.end-value.name.range.start,"prefix")){
   if(value.arguments.count!=2u64){result.kind=CollectivePrefixKind::Arity;return result;}
   result.root=binding_member(source.storage.nodes,value.arguments,0u64);result.count=binding_member(source.storage.nodes,value.arguments,1u64);
   CollectiveFieldSyntax root=impl_collective_field_syntax(SignatureNode(source.storage,result.root));
   result.kind=CollectivePrefixKind::WrongName;
   if(root.named!=0){result.kind=CollectivePrefixKind::Prefix;result.name=root.name;}
  }
 }
 ExprKind::Number(unused){}
 ExprKind::StaticU32(unused){}
 ExprKind::Bool(unused){}
 ExprKind::Name(unused){}
 ExprKind::Member(unused){}
 ExprKind::Index(unused){}
 ExprKind::Invoke(unused){}
 ExprKind::Construct(unused){}
 ExprKind::Specialize(unused){}
 ExprKind::FunctionRef(unused){}
 ExprKind::Cooperate(unused){}
 ExprKind::Target(unused){}
 ExprKind::Unary(unused){}
 ExprKind::Binary(unused){}
 ExprKind::Select(unused){}

 }
 return result;
}
extern "C" u32 impl_collective_read_access(u32 access,u64 components,address context,cfn<u32,address,u64> initialized) on cpu requires nonzero(initialized) {
 if(access!=2){return access;}
 u64 i=0u64;while(i<components){if(initialized(context,i)==0){return access;}i+=1u64;}
 return 3;
}
bool numeric_writable(u32 access) on cpu {return access==2||access==3||access==4;}
bool numeric_scan(ValueKind kind) on cpu {return kind==ValueKind::Scan||kind==ValueKind::SegmentedScan;}
bool numeric_head_mismatch(NumericFacts facts) on cpu {return facts.heads!=facts.source||!numeric_readable(facts.head_access)||(facts.has_head_prefix!=0&&(facts.has_prefix==0||facts.head_count!=facts.prefix_count||facts.head_count_word!=facts.prefix_word));}
NumericStep numeric_operation(ValueKind kind,CollectiveOperator operation,LocalCursor cursor,NumericFacts facts) on cpu {
 NumericStep result=NumericStep(cursor,NumericNeed::Error,NumericError::ReduceArity,ValueOperation::Reduce,0u64);
 if(cursor.phase==0){
  u64 expected=kind==ValueKind::SegmentedReduce?4u64:(kind==ValueKind::SegmentedScan?3u64:2u64);
  if(facts.arguments!=expected){if(numeric_scan(kind)){result.error=NumericError::ScanArity;}if(kind==ValueKind::SegmentedReduce){result.error=NumericError::SegmentedArity;}return result;}
  result.cursor.phase=1;result.need=NumericNeed::Source;return result;
 }
 if(cursor.phase==1){
  if(kind==ValueKind::SegmentedReduce){result.cursor.phase=2;result.need=NumericNeed::Head;result.argument=1u64;return result;}
  result.cursor.phase=4;result.need=NumericNeed::Target;result.argument=kind==ValueKind::SegmentedScan?2u64:1u64;return result;
 }
 if(cursor.phase==2){result.cursor.phase=3;result.need=NumericNeed::Target;result.argument=2u64;return result;}
 if(cursor.phase==3){result.cursor.phase=4;result.need=NumericNeed::Count;result.argument=3u64;return result;}
 if(cursor.phase==4){result.cursor.phase=5;result.need=NumericNeed::Types;return result;}
 if(cursor.phase==5){
  if(!collective_accepts(operation,facts.numeric!=0,facts.integer!=0)||facts.same==0){result.error=NumericError::ReduceType;if(numeric_scan(kind)){result.error=NumericError::ScanType;}if(kind==ValueKind::SegmentedReduce){result.error=NumericError::SegmentedType;}return result;}
  if(kind==ValueKind::SegmentedScan){result.cursor.phase=6;result.need=NumericNeed::Head;result.argument=1u64;return result;}
  result.cursor.phase=8;result.need=NumericNeed::Access;return result;
 }
 if(cursor.phase==6){if(numeric_head_mismatch(facts)){result.error=NumericError::HeadAccess;return result;}result.cursor.phase=8;result.need=NumericNeed::Access;return result;}
 if(cursor.phase==8){
  bool bad=facts.source_overlap!=0||facts.head_overlap!=0||!numeric_readable(facts.source_access)||!numeric_writable(facts.target_access)||(facts.has_prefix!=0&&facts.prefix_count==facts.target);
  if(kind==ValueKind::SegmentedReduce){bad=bad||numeric_head_mismatch(facts)||!numeric_writable(facts.count_access)||facts.source==facts.count||facts.target==facts.count||(facts.has_prefix!=0&&facts.prefix_count==facts.count);}
  if(bad){result.error=NumericError::ReduceAccess;if(numeric_scan(kind)){result.error=NumericError::ScanAccess;}if(kind==ValueKind::SegmentedReduce){result.error=NumericError::SegmentedAccess;}return result;}
  if(kind==ValueKind::Reduce){result.cursor.phase=9;result.need=NumericNeed::TargetShape;return result;}
  if(kind==ValueKind::SegmentedReduce){result.cursor.phase=10;result.need=NumericNeed::CountShape;return result;}
  result.cursor.phase=11;result.need=NumericNeed::Capacity;return result;
 }
 if(cursor.phase==9){if(facts.target_known==0||facts.target_size!=1){result.error=NumericError::ReduceShape;return result;}result.cursor.phase=12;result.need=NumericNeed::Fields;return result;}
 if(cursor.phase==10){if(facts.count_known==0||facts.count_size!=1){result.error=NumericError::CountShape;return result;}result.cursor.phase=11;result.need=NumericNeed::Capacity;return result;}
 if(cursor.phase==11){
  if(facts.source_known!=0&&facts.target_known!=0){
   if(kind==ValueKind::SegmentedReduce&&facts.target_size<facts.source_size){result.error=NumericError::SegmentedCapacity;return result;}
   if(numeric_scan(kind)&&((facts.has_prefix==0&&facts.source_size!=facts.target_size)||(facts.has_prefix!=0&&facts.target_size<facts.source_size))){result.error=NumericError::ScanCapacity;return result;}
  }
  result.cursor.phase=12;result.need=NumericNeed::Fields;return result;
 }
 if(cursor.phase==12){
  if(kind==ValueKind::SegmentedReduce){result.cursor.phase=13;result.need=NumericNeed::CountWrite;return result;}
  if(numeric_scan(kind)&&facts.has_prefix!=0){result.cursor.phase=14;result.need=NumericNeed::GrantInput;return result;}
  result.cursor.phase=15;result.need=NumericNeed::Reads;return result;
 }
 if(cursor.phase==13){result.cursor.phase=14;result.need=NumericNeed::GrantOutput;return result;}
 if(cursor.phase==14){result.cursor.phase=15;result.need=NumericNeed::Reads;return result;}
 result.cursor.phase=16;result.need=NumericNeed::Publish;
 if(numeric_scan(kind)){result.operation=ValueOperation::Scan;}
 if(kind==ValueKind::SegmentedReduce){result.operation=ValueOperation::SegmentedReduce;}
 return result;
}
extern "C" NumericStep impl_advance_numeric(ValueKind kind, CollectiveOperator operation, inout LocalCursor cursor, inout NumericFacts facts,
    address context, cfn<u32,address,NumericStep,inout<NumericFacts>> apply) on cpu requires nonzero(apply) {
    while (true) {
        NumericStep step = numeric_operation(kind,operation,cursor,facts);
        cursor = step.cursor;
        if (step.need == NumericNeed::Publish || step.need == NumericNeed::Error) { return step; }
        if (apply(context,step,facts) == 0) { return step; }
    }
}
extern "C" void impl_collective_write_fields(address type,address context,u32 base,u64 count,cfn<CollectiveComponent,address,u64> component,cfn<void,address,u32,u32> write) on cpu requires nonzero(component) requires nonzero(write) {
 u64 i=0u64;while(i<count){CollectiveComponent field=component(type,i);u32 start=base+field.offset;write(context,start,start+field.size);i+=1u64;}
}
extern "C" void impl_collective_write_count(address context,u32 word,cfn<void,address,u32,u32> write) on cpu requires nonzero(write) {write(context,word,word+4);}
extern "C" CollectiveReads impl_collective_reads(u64 source,u32 second_present,u64 second,u32 third_present,u64 third) on cpu {
 CollectiveReads result=CollectiveReads(source,0u64,0u64,1u64);
 if(second_present!=0&&second!=source){if(second<source){result.first=second;result.second=source;}else{result.second=second;}result.count=2u64;}
 if(third_present!=0&&third!=result.first&&(result.count==1u64||third!=result.second)){
  if(third<result.first){result.third=result.second;result.second=result.first;result.first=third;}
  else if(result.count==1u64||third<result.second){result.third=result.second;result.second=third;}
  else{result.third=third;}
  result.count+=1u64;
 }
 return result;
}
struct RecordKey {u64 expression;u32 order;u32 valid;};
RecordKey record_key(SignatureNode source) on cpu {
 RecordKey result=RecordKey(source.offset,0,1);
 ExprNode expression=binding_node<ExprNode>(source.storage.nodes,source.offset);
 match(expression.kind){
 ExprKind::Call(value){
  address bytes=binding_at(value.name.kind==0?source.storage.source:source.storage.text,value.name.range.start);
  if(local_spelling(bytes,value.name.range.end-value.name.range.start,"descending")){
   if(value.arguments.count!=1u64){result.valid=0;return result;}
   result.expression=binding_member(source.storage.nodes,value.arguments,0u64);result.order=1;
  }
 }
 ExprKind::Number(unused){} ExprKind::StaticU32(unused){} ExprKind::Bool(unused){} ExprKind::Name(unused){} ExprKind::Member(unused){} ExprKind::Index(unused){} ExprKind::Invoke(unused){} ExprKind::Construct(unused){} ExprKind::Specialize(unused){} ExprKind::FunctionRef(unused){} ExprKind::Cooperate(unused){} ExprKind::Target(unused){} ExprKind::Unary(unused){} ExprKind::Binary(unused){} ExprKind::Select(unused){}
 }
 return result;
}
RecordStep record_compact_step(RecordCursor cursor,Slice arguments,RecordFacts facts) on cpu {
 RecordCursor c=cursor;RecordStep result=RecordStep(c,RecordNeed::Error,RecordError::CompactArity,0u64,0u64,0,0);
 if(c.phase==0){if(arguments.count!=4u64){return result;}result.cursor.phase=1;result.need=RecordNeed::Source;return result;}
 if(c.phase==1){result.cursor.phase=2;result.need=RecordNeed::Predicate;result.argument=1u64;return result;}
 if(c.phase==2){result.cursor.phase=3;result.need=RecordNeed::Target;result.argument=2u64;return result;}
 if(c.phase==3){result.cursor.phase=4;result.need=RecordNeed::Views;return result;}
 if(c.phase==4){if(facts.views!=0){result.error=RecordError::CompactViews;return result;}result.cursor.phase=5;result.need=RecordNeed::Count;result.argument=3u64;return result;}
 if(c.phase==5){
  result.error=RecordError::CompactAccess;
  if(!numeric_readable(facts.source_access)){return result;}
  if(facts.predicate_access==2){result.cursor.phase=6;result.need=RecordNeed::FlagInitialized;return result;}
  if(!numeric_readable(facts.predicate_access)){return result;}
  c.phase=6;
 }
 if(c.phase==6){
  result.error=RecordError::CompactAccess;
  if((facts.predicate_access==2&&facts.initialized==0)||!numeric_writable(facts.target_access)||!numeric_writable(facts.count_access)||facts.target==facts.count||(facts.has_prefix!=0&&(facts.prefix_count==facts.target||facts.prefix_count==facts.count))||facts.source==facts.target||facts.source==facts.count||facts.predicate==facts.target||facts.predicate==facts.count){return result;}
  result.cursor.phase=7;result.need=RecordNeed::Types;return result;
 }
 if(c.phase==7){if(facts.same_type==0){result.error=RecordError::CompactType;return result;}result.cursor.phase=8;result.need=RecordNeed::CountShape;return result;}
 if(c.phase==8){if(facts.count_known==0||facts.count_size!=1){result.error=RecordError::CountShape;return result;}result.cursor.phase=9;result.need=RecordNeed::PredicateShape;return result;}
 if(c.phase==9){if(facts.source_known!=0&&facts.predicate_known!=0&&facts.source_size!=facts.predicate_size){result.error=RecordError::PredicateShape;return result;}result.cursor.phase=10;result.need=RecordNeed::Capacity;return result;}
 if(c.phase==10){if(facts.source_known!=0&&facts.target_known!=0&&facts.target_size<facts.source_size){result.error=RecordError::CompactCapacity;return result;}result.cursor.phase=11;result.need=RecordNeed::Fields;return result;}
 if(c.phase==11){result.cursor.phase=12;result.need=RecordNeed::CountWrite;return result;}
 if(c.phase==12){result.cursor.phase=13;result.need=RecordNeed::GrantOutput;return result;}
 if(c.phase==13){result.cursor.phase=14;result.need=RecordNeed::Reads;result.argument=1u64;return result;}
 result.cursor.phase=15;result.need=RecordNeed::Publish;return result;
}
RecordStep record_sort_step(RecordCursor cursor,StorageView source,Slice arguments,RecordFacts facts) on cpu {
 RecordCursor c=cursor;RecordStep result=RecordStep(c,RecordNeed::Error,RecordError::SortArity,c.index,0u64,0,0);
 if(c.phase==0){if(arguments.count<2u64){return result;}c.index=0u64;c.phase=1;}
 if(c.phase==4){c.index+=1u64;c.phase=1;}
 if(c.phase==1){
  if(c.index>=arguments.count-1u64){result.cursor=c;result.cursor.phase=5;result.need=RecordNeed::Target;result.argument=arguments.count-1u64;return result;}
  RecordKey key=record_key(SignatureNode(source,binding_member(source.nodes,arguments,c.index)));
  result.argument=c.index;
  if(key.valid==0){result.error=RecordError::Descending;return result;}
  result.cursor=c;result.cursor.phase=2;result.need=RecordNeed::Key;result.expression=key.expression;result.order=key.order;result.set_source=c.index==0u64?1:0;return result;
 }
 if(c.phase==2){
  if(facts.key_binding!=facts.source||facts.key_same_prefix==0||!numeric_readable(facts.key_access)){result.error=RecordError::KeyAccess;return result;}
  if(c.index==0u64){result.cursor.phase=3;result.need=RecordNeed::RootRead;return result;}
  c.phase=3;
 }
 if(c.phase==3){
  if(facts.root_read==0){result.error=RecordError::KeyAccess;return result;}
  if(facts.key_numeric==0){result.error=RecordError::KeyType;return result;}
  result.cursor.phase=4;result.need=RecordNeed::KeyComponents;return result;
 }
 if(c.phase==5){result.cursor.phase=6;result.need=RecordNeed::Views;return result;}
 if(c.phase==6){
  if(facts.views!=0){result.error=RecordError::SortViews;return result;}
  if(!numeric_writable(facts.target_access)||facts.source==facts.target||(facts.has_prefix!=0&&facts.prefix_count==facts.target)){result.error=RecordError::SortAccess;return result;}
  result.cursor.phase=7;result.need=RecordNeed::Types;return result;
 }
 if(c.phase==7){if(facts.same_type==0){result.error=RecordError::SortType;return result;}result.cursor.phase=8;result.need=RecordNeed::Capacity;return result;}
 if(c.phase==8){if(facts.source_known!=0&&facts.target_known!=0&&facts.target_size<facts.source_size){result.error=RecordError::SortCapacity;return result;}result.cursor.phase=9;result.need=RecordNeed::SourceFacts;return result;}
 if(c.phase==9){if(facts.source_proof==0){result.cursor.phase=13;result.need=RecordNeed::Fields;return result;}result.cursor.phase=10;result.need=RecordNeed::Elements;return result;}
 if(c.phase==10){if(facts.has_prefix!=0){result.cursor.phase=11;result.need=RecordNeed::JoinElements;return result;}result.cursor.phase=17;result.need=RecordNeed::SameLength;return result;}
 if(c.phase==17){if(facts.same_length==0){result.cursor.phase=11;result.need=RecordNeed::JoinElements;return result;}result.cursor.phase=12;result.need=RecordNeed::Guarantees;return result;}
 if(c.phase==11){result.cursor.phase=12;result.need=RecordNeed::Guarantees;return result;}
 if(c.phase==12){result.cursor.phase=13;result.need=RecordNeed::Fields;return result;}
 if(c.phase==13){if(facts.has_prefix!=0){result.cursor.phase=14;result.need=RecordNeed::GrantInput;return result;}result.cursor.phase=15;result.need=RecordNeed::Reads;result.argument=0u64;return result;}
 if(c.phase==14){result.cursor.phase=15;result.need=RecordNeed::Reads;result.argument=0u64;return result;}
 result.cursor.phase=16;result.need=RecordNeed::Publish;return result;
}
RecordStep record_operation(RecordKind kind,RecordCursor cursor,StorageView source,Slice arguments,RecordFacts facts) on cpu {
 if(kind==RecordKind::Compact){return record_compact_step(cursor,arguments,facts);}
 return record_sort_step(cursor,source,arguments,facts);
}
extern "C" RecordStep impl_advance_record(RecordKind kind, StorageView source, Slice arguments, inout RecordCursor cursor, inout RecordFacts facts,
    address context, cfn<u32,address,RecordStep,inout<RecordFacts>> apply) on cpu requires nonzero(apply) {
    while (true) {
        RecordStep step = record_operation(kind,cursor,source,arguments,facts);
        cursor = step.cursor;
        if (step.need == RecordNeed::Publish || step.need == RecordNeed::Error) { return step; }
        if (apply(context,step,facts) == 0) { return step; }
    }
}
extern "C" void impl_record_sort_components(address type,address keys,u32 word,u32 order,u64 count,cfn<RecordComponent,address,u64> component,cfn<void,address,u32,u32,u32> push) on cpu requires nonzero(component) requires nonzero(push) {
 u64 i=0u64;while(i<count){RecordComponent value=component(type,i);u32 offset=word+value.offset;
  if(value.size==8){u32 high=value.scalar==6?0:(value.scalar==5?2:1);push(keys,offset+4,high,order);}
  push(keys,offset,value.scalar,order);i+=1u64;
 }
}
CustomStep custom_collection_operation(ValueKind kind,u32 map,LocalCursor cursor,CustomFacts facts) on cpu {
 bool scan=numeric_scan(kind);bool counted=kind==ValueKind::SegmentedReduce;bool segmented=kind==ValueKind::SegmentedScan||counted;
 u64 offset=segmented?1u64:0u64;u64 functions=2u64+offset+(counted?1u64:0u64);u64 mapping=map!=0?1u64:0u64;
 CustomStep result=CustomStep(cursor,CustomNeed::Error,CustomError::Arity,ValueOperation::Reduce,0u64);
 if(cursor.phase==0){if(facts.arguments!=functions+2u64+mapping){return result;}result.cursor.phase=1;result.need=CustomNeed::Source;return result;}
 if(cursor.phase==1){if(segmented){result.cursor.phase=2;result.need=CustomNeed::Head;result.argument=1u64;return result;}result.cursor.phase=3;result.need=CustomNeed::Target;result.argument=1u64;return result;}
 if(cursor.phase==2){
  if(facts.heads!=facts.source||!numeric_readable(facts.head_access)||(facts.has_head_prefix!=0&&(facts.has_prefix==0||facts.head_count!=facts.prefix_count||facts.head_count_word!=facts.prefix_word))){result.error=CustomError::Head;return result;}
  result.cursor.phase=3;result.need=CustomNeed::Target;result.argument=2u64;return result;
 }
 if(cursor.phase==3){result.cursor.phase=4;result.need=CustomNeed::Types;return result;}
 if(cursor.phase==4){if((map==0&&facts.same==0)||facts.source_views!=0||facts.target_views!=0){result.error=CustomError::Type;return result;}result.cursor.phase=5;result.need=CustomNeed::Access;return result;}
 if(cursor.phase==5){
  if(facts.source_overlap!=0||facts.head_overlap!=0||!numeric_readable(facts.source_access)||!numeric_writable(facts.target_access)||(facts.has_prefix!=0&&facts.prefix_count==facts.target)){result.error=CustomError::Access;return result;}
  if(counted){result.cursor.phase=6;result.need=CustomNeed::Count;result.argument=3u64;return result;}
  result.cursor.phase=9;result.need=scan?CustomNeed::Capacity:CustomNeed::TargetShape;return result;
 }
 if(cursor.phase==6){if(!numeric_writable(facts.count_access)||facts.count==facts.source||facts.count==facts.target||(facts.has_prefix!=0&&facts.prefix_count==facts.count)){result.error=CustomError::CountAccess;return result;}result.cursor.phase=7;result.need=CustomNeed::CountShape;return result;}
 if(cursor.phase==7){if(facts.count_known==0||facts.count_size!=1){result.error=CustomError::CountShape;return result;}result.cursor.phase=9;result.need=CustomNeed::Capacity;return result;}
 if(cursor.phase==9){
  if(scan||counted){if(facts.source_known!=0&&facts.target_known!=0&&facts.target_size<facts.source_size){result.error=CustomError::Capacity;return result;}}
  else if(facts.target_known==0||facts.target_size!=1){result.error=CustomError::TargetShape;return result;}
  if(map!=0){result.cursor.phase=10;result.need=CustomNeed::Project;result.argument=functions;return result;}
  result.cursor.phase=11;result.need=CustomNeed::Identity;result.argument=functions;return result;
 }
 if(cursor.phase==10){result.cursor.phase=11;result.need=CustomNeed::Identity;result.argument=functions+1u64;return result;}
 if(cursor.phase==11){result.cursor.phase=12;result.need=CustomNeed::Combine;result.argument=functions+1u64+mapping;return result;}
 if(cursor.phase==12){result.cursor.phase=13;result.need=CustomNeed::Fields;return result;}
 if(cursor.phase==13){
  if(counted){result.cursor.phase=14;result.need=CustomNeed::CountWrite;return result;}
  if(scan&&facts.has_prefix!=0){result.cursor.phase=15;result.need=CustomNeed::GrantInput;return result;}
  result.cursor.phase=16;result.need=CustomNeed::Reads;return result;
 }
 if(cursor.phase==14){result.cursor.phase=15;result.need=CustomNeed::GrantOutput;return result;}
 if(cursor.phase==15){result.cursor.phase=16;result.need=CustomNeed::Reads;return result;}
 result.cursor.phase=17;result.need=CustomNeed::Publish;
 if(scan){result.operation=ValueOperation::Scan;}if(counted){result.operation=ValueOperation::SegmentedReduce;}
 return result;
}
extern "C" CustomStep impl_advance_custom_collection(ValueKind kind, u32 map, inout LocalCursor cursor, inout CustomFacts facts,
    address context, cfn<u32,address,CustomStep,inout<CustomFacts>> apply) on cpu requires nonzero(apply) {
    while (true) {
        CustomStep step = custom_collection_operation(kind,map,cursor,facts);
        cursor = step.cursor;
        if (step.need == CustomNeed::Project || step.need == CustomNeed::Identity || step.need == CustomNeed::Combine || step.need == CustomNeed::Publish || step.need == CustomNeed::Error) { return step; }
        if (apply(context,step,facts) == 0) { return step; }
    }
}
enum StageOperationTag:u32 {
    Reduce=1; CustomReduce=2; CustomScan=3; CustomSegmented=4;
    Segmented=5; Scan=6; Compact=7; Sort=8;
};
struct StageCompactFields {
    usize source; usize flags; u32 flag_word; usize target; usize count; u32 count_word;
};
address stage_payload(StageValueStorage storage,StageOperationTag tag) on cpu {
    unsafe_position<u32>(storage.output)=u32(tag);
    return unsafe_address(address_bits(storage.output)+storage.payload_offset);
}
StageWrites stage_writes(usize target) on cpu {
    return StageWrites(array<usize,2>(target,0u64),1u64);
}
StageWrites stage_counted_writes(usize target,usize count) on cpu {
    return StageWrites(array<usize,2>(target,count),2u64);
}
void stage_segmented_end(u64 payload,StageCollectiveEnd end) on cpu {
    unsafe_position<u32>(unsafe_address(payload))=end.head_word;
    unsafe_position<StageCountField>(unsafe_address(payload+8u64))=end.count;
}
extern "C" StageWrites impl_write_numeric_stage(ValueOperation operation,u32 operator,StageReductionFields fields,StageCollectiveEnd end,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value) requires nonzero(end.move_head) {
    StageOperationTag tag=operation==ValueOperation::Reduce ? StageOperationTag::Reduce :
        (operation==ValueOperation::Scan ? StageOperationTag::Scan : StageOperationTag::Segmented);
    address payload=stage_payload(storage,tag);
    unsafe_position<StageReductionFields>(payload)=fields;
    u64 value=address_bits(payload)+size_of<StageReductionFields>();
    storage.move_value(storage.source,unsafe_address(value));
    u64 policy=value+storage.bytes;
    unsafe_position<u32>(unsafe_address(policy))=operator;
    if(operation==ValueOperation::Scan){
        end.move_head(end.head,unsafe_address(policy+4u64));
    }
    if(operation==ValueOperation::SegmentedReduce){
        stage_segmented_end(policy+8u64,end);
        return stage_counted_writes(fields.target,end.count.binding);
    }
    return stage_writes(fields.target);
}
extern "C" StageWrites impl_write_custom_stage(ValueOperation operation,usize target,StageCollectiveEnd end,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value) requires nonzero(end.move_head) {
    StageOperationTag tag=operation==ValueOperation::Reduce ? StageOperationTag::CustomReduce :
        (operation==ValueOperation::Scan ? StageOperationTag::CustomScan : StageOperationTag::CustomSegmented);
    address payload=stage_payload(storage,tag);
    storage.move_value(storage.source,payload);
    u64 tail=address_bits(payload)+storage.bytes;
    if(operation==ValueOperation::Scan){
        end.move_head(end.head,unsafe_address(tail));
    }
    if(operation==ValueOperation::SegmentedReduce){
        stage_segmented_end(tail,end);
        return stage_counted_writes(target,end.count.binding);
    }
    return stage_writes(target);
}
extern "C" StageWrites impl_write_record_stage(RecordKind operation,usize source,usize target,StageCountField predicate,StageCountField count,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value) {
    if(operation==RecordKind::Compact){
        address payload=stage_payload(storage,StageOperationTag::Compact);
        unsafe_position<StageCompactFields>(payload)=StageCompactFields(source,predicate.binding,predicate.word,target,count.binding,count.word);
        return stage_counted_writes(target,count.binding);
    }
    address payload=stage_payload(storage,StageOperationTag::Sort);
    unsafe_position<usize>(payload)=source;
    u64 keys=address_bits(payload)+8u64;
    storage.move_value(storage.source,unsafe_address(keys));
    unsafe_position<usize>(unsafe_address(keys+storage.bytes))=target;
    return stage_writes(target);
}
