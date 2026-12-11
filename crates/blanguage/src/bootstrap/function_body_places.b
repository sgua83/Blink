module bootstrap.function_body_places;
import codec.ir_dataflow;

bool local_spelling<const N:u32>(address bytes,u64 length,read array<u8,N> expected) on cpu {
 if(length!=u64(N)){return false;}for(i in 0..N){if(unsafe_position<u8>(unsafe_address(address_bits(bytes)+u64(i)))!=expected[i]){return false;}}return true;
}
T binding_node<T>(address nodes,u64 offset) on cpu {return unsafe_position<T>(binding_at(nodes,offset));}
extern "C" SourceValueStep impl_source_value_step(LocalCursor cursor,SignatureNode source,u32 present) on cpu {
 SourceValueStep result=SourceValueStep(cursor,SourceValueNeed::Empty,Text(0,bootstrap.ast_storage::Span(0u64,0u64)),0u64,0u64,0u64,Slice(0u64,0u64),0,0);
 if(cursor.phase==7){result.need=SourceValueNeed::FinishReturned;return result;}
 ExprNode expression=binding_node<ExprNode>(source.storage.nodes,source.offset);
 match(expression.kind){
  ExprKind::FunctionRef(unused){result.need=SourceValueNeed::BadFunction;}
  ExprKind::Cooperate(unused){result.need=SourceValueNeed::BadCooperate;}
  ExprKind::StaticU32(value){result.need=SourceValueNeed::StaticU32;result.bits=value;}
  ExprKind::Bool(value){result.need=SourceValueNeed::Bool;result.bits=value!=0 ? 1 : 0;}
  ExprKind::Number(value){result.need=SourceValueNeed::Number;result.spelling=value;}
  ExprKind::Name(value){result.need=SourceValueNeed::Name;result.spelling=value;}
  ExprKind::Specialize(unused){result.need=SourceValueNeed::Specialized;}
  ExprKind::Member(value){result.cursor.phase=7;result.need=SourceValueNeed::Member;result.first=value.base.offset;result.spelling=value.field;}
  ExprKind::Index(value){result.need=SourceValueNeed::Index;result.first=value.base.offset;result.second=value.index.offset;}
  ExprKind::Select(value){result.need=SourceValueNeed::Select;result.first=value.condition.offset;result.second=value.yes.offset;result.third=value.no.offset;}
  ExprKind::Target(value){result.cursor.phase=7;result.need=SourceValueNeed::Target;result.target=value.target;result.first=value.value.offset;}
  ExprKind::Construct(value){
   result.first=value.ty.offset;result.arguments=value.arguments;
   if(cursor.phase==0){result.cursor.phase=6;result.need=SourceValueNeed::ConstructType;}
   else{result.need=SourceValueNeed::Construct;}
  }
  ExprKind::Call(unused){result.cursor.phase=7;result.need=SourceValueNeed::Returned;}
  ExprKind::Invoke(unused){result.cursor.phase=7;result.need=SourceValueNeed::Returned;}
  ExprKind::Unary(value){
   result.spelling=value.operation;result.first=value.value.offset;
   if(cursor.phase==0){
    address bytes=binding_at(value.operation.kind==0 ? source.storage.source : source.storage.text,value.operation.range.start);
    if(local_spelling(bytes,value.operation.range.end-value.operation.range.start,"-")){
     ExprNode operand=binding_node<ExprNode>(source.storage.nodes,value.value.offset);
     match(operand.kind){
      ExprKind::Number(number){result.need=SourceValueNeed::Negative;result.spelling=number;return result;}
      ExprKind::StaticU32(unused){} ExprKind::Bool(unused){} ExprKind::Name(unused){} ExprKind::Member(unused){} ExprKind::Index(unused){} ExprKind::Call(unused){} ExprKind::Invoke(unused){} ExprKind::Construct(unused){} ExprKind::Specialize(unused){} ExprKind::FunctionRef(unused){} ExprKind::Cooperate(unused){} ExprKind::Target(unused){} ExprKind::Unary(unused){} ExprKind::Binary(unused){} ExprKind::Select(unused){}
     }
    }
    result.cursor.phase=1;result.need=SourceValueNeed::Operand;
   }else{result.need=present!=0 ? SourceValueNeed::Unary : SourceValueNeed::Empty;}
  }
  ExprKind::Binary(value){
   result.spelling=value.operation;result.first=value.left.offset;result.second=value.right.offset;
   if(cursor.phase==0){
    address bytes=binding_at(value.operation.kind==0 ? source.storage.source : source.storage.text,value.operation.range.start);
    u64 length=value.operation.range.end-value.operation.range.start;
    bool shorted=local_spelling(bytes,length,"&&")||local_spelling(bytes,length,"||");
    result.cursor.phase=shorted ? 4 : 2;result.need=shorted ? SourceValueNeed::Condition : SourceValueNeed::Left;
   }else if(present==0){result.need=SourceValueNeed::Empty;}
   else if(cursor.phase==2){result.cursor.phase=3;result.need=SourceValueNeed::Right;}
   else if(cursor.phase==3){result.need=SourceValueNeed::Binary;}
   else if(cursor.phase==4){result.cursor.phase=5;result.need=SourceValueNeed::RequireCondition;}
   else{result.need=SourceValueNeed::ShortCircuit;}
  }
 }
 return result;
}
extern "C" ReturnedValueStep impl_returned_value_step(LocalCursor cursor,u32 continuing,u32 boolean) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){if(continuing==0){return ReturnedValueStep(c,ReturnedValueNeed::Empty);}c.phase=1;return ReturnedValueStep(c,ReturnedValueNeed::Ordinary);}
 if(c.phase==1){c.phase=2;return ReturnedValueStep(c,ReturnedValueNeed::Value);}
 if(c.phase==2){c.phase=3;if(boolean!=0){return ReturnedValueStep(c,ReturnedValueNeed::Bool);}}
 return ReturnedValueStep(c,ReturnedValueNeed::Complete);
}
extern "C" ShortCircuitPlan impl_short_circuit_plan(SeekName operation) on cpu {
 return ShortCircuitPlan(local_spelling(operation.data,operation.length,"&&") ? ShortCircuitOrder::RightYes : ShortCircuitOrder::RightNo,
  local_spelling(operation.data,operation.length,"||") ? 1 : 0);
}
extern "C" SourcePlaceStep impl_source_place_step(LocalCursor cursor,SignatureNode source,u32 present) on cpu {
 SourcePlaceStep result=SourcePlaceStep(cursor,SourcePlaceNeed::Bad,Text(0,bootstrap.ast_storage::Span(0u64,0u64)),0u64,0u64,Slice(0u64,0u64),Slice(0u64,0u64));
 if(cursor.phase==2&&present==0){result.need=SourcePlaceNeed::Empty;return result;}
 ExprNode expression=binding_node<ExprNode>(source.storage.nodes,source.offset);
 match(expression.kind){
  ExprKind::Name(name){result.need=SourcePlaceNeed::Name;result.spelling=name;}
  ExprKind::Specialize(value){
   address bytes=binding_at(value.name.kind==0 ? source.storage.source : source.storage.text,value.name.range.start);
   if(local_spelling(bytes,value.name.range.end-value.name.range.start,"unsafe_position")){
    result.types=value.types;result.arguments=value.arguments;
    if(cursor.phase==0){result.cursor.phase=1;result.need=SourcePlaceNeed::Bind;}else{result.need=SourcePlaceNeed::External;}
   }
  }
  ExprKind::Member(value){result.first=value.base.offset;result.spelling=value.field;if(cursor.phase==0){result.cursor.phase=2;result.need=SourcePlaceNeed::Parent;}else{result.need=SourcePlaceNeed::Project;}}
  ExprKind::Index(value){result.need=SourcePlaceNeed::Index;result.first=value.base.offset;result.second=value.index.offset;}
  ExprKind::Number(unused){} ExprKind::StaticU32(unused){} ExprKind::Bool(unused){} ExprKind::Call(unused){} ExprKind::Invoke(unused){} ExprKind::Construct(unused){} ExprKind::FunctionRef(unused){} ExprKind::Cooperate(unused){} ExprKind::Target(unused){} ExprKind::Unary(unused){} ExprKind::Binary(unused){} ExprKind::Select(unused){}
 }
 return result;
}
extern "C" MemberPositionNeed impl_member_position(u32 view) on cpu {return view!=0 ? MemberPositionNeed::BadView : MemberPositionNeed::Project;}
extern "C" NamePositionStep impl_name_position_step(LocalCursor cursor,NamePositionFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){
  if(facts.kind==1){return NamePositionStep(c,NamePositionNeed::Atomic);}
  if(facts.kind==2){return NamePositionStep(c,NamePositionNeed::Owned);}
  if(facts.kind==5){return NamePositionStep(c,NamePositionNeed::ViewElement);}
  if(facts.kind==3){c.phase=1;return NamePositionStep(c,NamePositionNeed::InspectOwned);}
  if(facts.kind==4){c.phase=2;return NamePositionStep(c,NamePositionNeed::ArrayType);}
  return NamePositionStep(c,NamePositionNeed::Bad);
 }
 if(c.phase==1){return NamePositionStep(c,facts.present!=0 ? NamePositionNeed::ExistingOwned : NamePositionNeed::MaterializeOwned);}
 return NamePositionStep(c,facts.arrays!=0 ? NamePositionNeed::MaterializeArray : NamePositionNeed::Bad);
}
extern "C" IndexPositionStep impl_index_position_step(LocalCursor cursor,SignatureNode source,IndexPositionFacts facts) on cpu {
 IndexPositionStep r=IndexPositionStep(cursor,IndexPositionNeed::Empty,Text(0,bootstrap.ast_storage::Span(0u64,0u64)),0);
 if(cursor.phase==0){r.cursor.phase=1;r.need=IndexPositionNeed::Application;return r;}
 if(cursor.phase==1){
  if(facts.present!=0){r.need=IndexPositionNeed::ApplicationIndex;return r;}
  ExprNode expression=binding_node<ExprNode>(source.storage.nodes,source.offset);
  match(expression.kind){
   ExprKind::Name(name){r.cursor.phase=2;r.need=IndexPositionNeed::TileBinding;r.name=name;return r;}
   ExprKind::Number(unused){} ExprKind::StaticU32(unused){} ExprKind::Bool(unused){} ExprKind::Member(unused){} ExprKind::Index(unused){} ExprKind::Call(unused){} ExprKind::Invoke(unused){} ExprKind::Construct(unused){} ExprKind::Specialize(unused){} ExprKind::FunctionRef(unused){} ExprKind::Cooperate(unused){} ExprKind::Target(unused){} ExprKind::Unary(unused){} ExprKind::Binary(unused){} ExprKind::Select(unused){}
  }
  r.cursor.phase=3;r.need=IndexPositionNeed::Dataset;return r;
 }
 if(cursor.phase==2){if(facts.present!=0){r.need=IndexPositionNeed::TileIndex;return r;}r.cursor.phase=3;r.need=IndexPositionNeed::Dataset;return r;}
 if(cursor.phase==3){if(facts.present==0){r.need=IndexPositionNeed::View;return r;}r.cursor.phase=4;r.need=IndexPositionNeed::Index;return r;}
 if(cursor.phase==4){if(facts.present==0){return r;}r.cursor.phase=5;r.need=IndexPositionNeed::Type;return r;}
 if(cursor.phase==5){r.cursor.phase=6;r.need=IndexPositionNeed::Bounds;return r;}
 if(cursor.phase==6){
  if(facts.bounded==0&&!(facts.current!=0&&(facts.same_domain!=0||facts.same_shape!=0))){r.need=IndexPositionNeed::BadBounds;return r;}
  if(facts.access==2||facts.access==3){r.cursor.phase=7;r.need=IndexPositionNeed::Append;return r;}
 }
 if(cursor.phase==7){if(facts.appending!=0){r.need=IndexPositionNeed::BadAppend;return r;}r.cursor.phase=8;r.need=IndexPositionNeed::Domain;return r;}
 r.need=IndexPositionNeed::Element;r.writable=(facts.access==2||facts.access==3||facts.access==4)&&(facts.whole!=0||facts.current!=0) ? 1 : 0;return r;
}
extern "C" u32 impl_position_append(u64 binding,address context,cfn<PositionAppend,address> next) on cpu requires nonzero(next) {
 while(true){PositionAppend item=next(context);if(item.present==0){return 0;}if(item.output==binding||item.count==binding){return 1;}}
}
extern "C" ViewPositionStep impl_view_position_step(LocalCursor cursor,ViewPositionFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){c.phase=facts.placed!=0 ? 1 : 5;return ViewPositionStep(c,facts.placed!=0 ? ViewPositionNeed::Parent : ViewPositionNeed::Returned);}
 if(c.phase==1){if(facts.present==0){return ViewPositionStep(c,ViewPositionNeed::Empty);}c.phase=2;return ViewPositionStep(c,ViewPositionNeed::DatasetType);}
 if(c.phase==2){if(facts.dataset!=0){c.phase=4;return ViewPositionStep(c,ViewPositionNeed::Reference);}c.phase=3;return ViewPositionStep(c,ViewPositionNeed::IndexedType);}
 if(c.phase==3){if(facts.indexed!=0){return ViewPositionStep(c,ViewPositionNeed::ArrayPlace);}c.phase=8;return ViewPositionStep(c,ViewPositionNeed::Read);}
 if(c.phase==4){return ViewPositionStep(c,ViewPositionNeed::ApplicationIndex);}
 if(c.phase==5){if(facts.continuing==0){return ViewPositionStep(c,ViewPositionNeed::Empty);}c.phase=6;return ViewPositionStep(c,ViewPositionNeed::Kind);}
 if(c.phase==6){
  if(facts.kind==1){c.phase=4;return ViewPositionStep(c,ViewPositionNeed::HoldDataset);}
  if(facts.kind==2){c.phase=7;return ViewPositionStep(c,ViewPositionNeed::OwnedArray);}
  c.phase=8;return ViewPositionStep(c,ViewPositionNeed::Ordinary);
 }
 if(c.phase==7){if(facts.array!=0){c.phase=9;return ViewPositionStep(c,ViewPositionNeed::HoldOwned);}c.phase=8;return ViewPositionStep(c,ViewPositionNeed::Ordinary);}
 if(c.phase==8){if(facts.present==0){return ViewPositionStep(c,ViewPositionNeed::Empty);}c.phase=10;return ViewPositionStep(c,ViewPositionNeed::ArrayType);}
 if(c.phase==9){return ViewPositionStep(c,ViewPositionNeed::ArrayPlace);}
 if(facts.array!=0){c.phase=9;return ViewPositionStep(c,ViewPositionNeed::Materialize);}
 return ViewPositionStep(c,ViewPositionNeed::View);
}
bool exclusive_access(u32 access) on cpu {
 return access==2||access==3;
}
extern "C" ReadPlaceStep impl_read_place_step(Cursor cursor,ReadPlaceFacts facts) on cpu {
 Cursor c=cursor;
 if(c.phase==0){c.phase=1;return ReadPlaceStep(c,ReadPlaceNeed::Access,0);}
 if(c.phase==1){c.phase=2;return ReadPlaceStep(c,ReadPlaceNeed::Owns,0);}
 if(c.phase==2){if(facts.owns!=0){return ReadPlaceStep(c,ReadPlaceNeed::OwnedError,0);}c.phase=3;return ReadPlaceStep(c,ReadPlaceNeed::Kind,0);}
 if(c.phase==3){
  if(facts.kind==8||((facts.kind==0||facts.kind==1)&&facts.access==4)){return ReadPlaceStep(c,ReadPlaceNeed::AtomicError,0);}
  if(facts.kind==2){
   if(facts.access==4){return ReadPlaceStep(c,ReadPlaceNeed::IndexedAtomicError,0);}
   c.index=0u64;
   c.phase=44;
   if(facts.indexed_base==7){c.phase=43;return ReadPlaceStep(c,ReadPlaceNeed::IndexedRead,0);}
   if(facts.indexed_base==4&&facts.input!=0){return ReadPlaceStep(c,ReadPlaceNeed::TileInput,0);}
   if(facts.indexed_base==0||facts.indexed_base==1||facts.indexed_base==5){return ReadPlaceStep(c,ReadPlaceNeed::Initialize,0);}
  }else{
   if(facts.kind==0){c.phase=4;return ReadPlaceStep(c,ReadPlaceNeed::ReferenceMemory,0);}
   if(facts.kind==1){c.phase=21;return ReadPlaceStep(c,ReadPlaceNeed::Initialize,0);}
   c.index=0u64;
   c.phase=30;
   if(facts.kind==4){if(facts.access==4){return ReadPlaceStep(c,ReadPlaceNeed::AtomicTileError,0);}if(facts.input!=0){return ReadPlaceStep(c,ReadPlaceNeed::TileInput,0);}}
   if(facts.kind==5){return ReadPlaceStep(c,ReadPlaceNeed::Initialize,0);}
   if(facts.kind==7){if(facts.access==4){return ReadPlaceStep(c,ReadPlaceNeed::AtomicDataError,0);}if(exclusive_access(facts.access)){c.phase=41;return ReadPlaceStep(c,ReadPlaceNeed::Initialize,0);}c.phase=42;return ReadPlaceStep(c,ReadPlaceNeed::DataAccess,0);}
  }
 }
 if(c.phase==4){if(facts.memory!=0){c.phase=5;return ReadPlaceStep(c,ReadPlaceNeed::Address,0);}c.phase=8;return ReadPlaceStep(c,ReadPlaceNeed::Initialize,0);}
 if(c.phase==5){if(facts.reference==1){c.phase=6;return ReadPlaceStep(c,ReadPlaceNeed::RememberRead,0);}c.phase=7;return ReadPlaceStep(c,ReadPlaceNeed::Memory,0);}
 if(c.phase==6){c.phase=7;return ReadPlaceStep(c,ReadPlaceNeed::Memory,0);}
 if(c.phase==7||c.phase==8){c.phase=9;return ReadPlaceStep(c,ReadPlaceNeed::Zero,0);}
 if(c.phase==9){c.index=0u64;c.phase=30;}
 if(c.phase==21){c.phase=22;return ReadPlaceStep(c,ReadPlaceNeed::DatasetEffect,0);}
 if(c.phase==22){c.phase=23;return ReadPlaceStep(c,ReadPlaceNeed::ApplicationRead,0);}
 if(c.phase==23){c.phase=24;return ReadPlaceStep(c,ReadPlaceNeed::ApplicationProof,0);}
 if(c.phase==24){return ReadPlaceStep(c,ReadPlaceNeed::FinishApplication,0);}
 if(c.phase==41){c.phase=42;return ReadPlaceStep(c,ReadPlaceNeed::DataAccess,0);}
 if(c.phase==42){c.phase=30;if(facts.current==0){return ReadPlaceStep(c,ReadPlaceNeed::DataCross,0);}}
 if(c.phase==43){c.phase=46;if(facts.current==0){return ReadPlaceStep(c,ReadPlaceNeed::DataCross,0);}}
 if(c.phase==46){c.phase=44;if(exclusive_access(facts.access)){return ReadPlaceStep(c,ReadPlaceNeed::Initialize,0);}}
 if(c.phase==44){c.phase=45;return ReadPlaceStep(c,ReadPlaceNeed::IndexedAccess,0);}
 if(c.phase==45){c.phase=30;return ReadPlaceStep(c,ReadPlaceNeed::DatasetEffect,0);}
 if(c.phase==31){c.index+=1u64;c.phase=30;}
 if(c.phase==30){
  if(c.index<facts.components&&c.index<facts.words){
   c.phase=31;
   if(facts.kind==2){return ReadPlaceStep(c,facts.indexed_base==5||facts.indexed_base==6 ? ReadPlaceNeed::LoadIndexedLocal : ReadPlaceNeed::LoadIndexed,0);}
   ReadPlaceNeed load=facts.kind==0 ? ReadPlaceNeed::LoadReference : facts.kind==3 ? ReadPlaceNeed::LoadView : facts.kind==4 ? ReadPlaceNeed::LoadTile : facts.kind==7 ? ReadPlaceNeed::LoadData : ReadPlaceNeed::LoadLocal;
   return ReadPlaceStep(c,load,0);
  }
  c.phase=32;return ReadPlaceStep(c,ReadPlaceNeed::Proof,0);
 }
 if(c.phase==32&&facts.kind==0&&facts.reference==1&&facts.memory!=0&&facts.known==0){c.phase=33;return ReadPlaceStep(c,ReadPlaceNeed::Snapshot,0);}
 if(c.phase==33){c.part=0u64;c.phase=34;return ReadPlaceStep(c,ReadPlaceNeed::BorrowFields,0);}
 if(c.phase==35&&facts.field_address!=0){if(c.flags==0){c.flags=1;c.phase=37;return ReadPlaceStep(c,ReadPlaceNeed::ShareBorrow,0);}c.phase=36;return ReadPlaceStep(c,ReadPlaceNeed::SetBorrow,0);}
 if(c.phase==37){c.phase=36;return ReadPlaceStep(c,ReadPlaceNeed::SetBorrow,0);}
 if(c.phase==35||c.phase==36){c.part+=1u64;c.phase=34;}
 if(c.phase==34&&c.part<facts.fields){c.phase=35;return ReadPlaceStep(c,ReadPlaceNeed::BorrowField,0);}
 if(c.phase!=50&&facts.kind==0&&facts.reference==2){c.phase=50;return ReadPlaceStep(c,ReadPlaceNeed::ExternalProof,0);}
 u32 flags=facts.kind==5||facts.kind==6 ? 3 : facts.kind==7 ? 0 : 2;
 return ReadPlaceStep(c,ReadPlaceNeed::Finish,flags);
}
extern "C" NameValueStep impl_name_value_step(LocalCursor cursor,NameValueFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){c.phase=1;return NameValueStep(c,NameValueNeed::Scope);}
 if(c.phase==1){if(facts.present!=0){return NameValueStep(c,NameValueNeed::ScopeValue);}c.phase=2;return NameValueStep(c,NameValueNeed::Binding);}
 if(c.phase==2){
  if(facts.kind==4){return NameValueStep(c,NameValueNeed::Value);}
  if(facts.kind==2){c.phase=3;return NameValueStep(c,NameValueNeed::OwnedPlace);}
  if(facts.kind==1||facts.kind==5){c.phase=3;return NameValueStep(c,NameValueNeed::NamedPlace);}
  if(facts.kind==0){c.phase=4;return NameValueStep(c,NameValueNeed::Resolve);}
  return NameValueStep(c,NameValueNeed::Unknown);
 }
 if(c.phase==3){return NameValueStep(c,NameValueNeed::Read);}
 if(c.phase==4){if(facts.present==0){return NameValueStep(c,NameValueNeed::Unknown);}c.phase=5;return NameValueStep(c,NameValueNeed::FunctionKind);}
 return NameValueStep(c,facts.constant!=0 ? NameValueNeed::ModuleConstant : NameValueNeed::Unknown);
}
extern "C" u32 impl_source_is_place(SignatureNode source,address context,cfn<u32,address,Text> ensures memory(read) binding) on cpu requires nonzero(binding) {
 u64 offset=source.offset;
 while(true){ExprNode expression=binding_node<ExprNode>(source.storage.nodes,offset);
  match(expression.kind){
   ExprKind::Name(name){u32 kind=binding(context,name);return kind==1||kind==2||kind==3||kind==5 ? 1 : 0;}
   ExprKind::Member(value){offset=value.base.offset;}
   ExprKind::Index(unused){return 1;}
   ExprKind::Specialize(value){address bytes=binding_at(value.name.kind==0 ? source.storage.source : source.storage.text,value.name.range.start);return local_spelling(bytes,value.name.range.end-value.name.range.start,"unsafe_position") ? 1 : 0;}
   ExprKind::Number(unused){return 0;} ExprKind::StaticU32(unused){return 0;} ExprKind::Bool(unused){return 0;} ExprKind::Call(unused){return 0;} ExprKind::Invoke(unused){return 0;} ExprKind::Construct(unused){return 0;} ExprKind::FunctionRef(unused){return 0;} ExprKind::Cooperate(unused){return 0;} ExprKind::Target(unused){return 0;} ExprKind::Unary(unused){return 0;} ExprKind::Binary(unused){return 0;} ExprKind::Select(unused){return 0;}
  }
 }
}
extern "C" WritePlaceStep impl_write_place_step(Cursor cursor,WritePlaceFacts facts) on cpu {
 Cursor c=cursor;
 if(c.phase==0){c.phase=1;return WritePlaceStep(c,WritePlaceNeed::Access);}
 if(c.phase==1){c.phase=2;return WritePlaceStep(c,WritePlaceNeed::ViewType);}
 if(c.phase==2){if(facts.views!=0&&facts.persistent!=0){return WritePlaceStep(c,WritePlaceNeed::ViewPayloadError);}c.phase=3;return WritePlaceStep(c,WritePlaceNeed::Owned);}
 if(c.phase==3){c.phase=4;return WritePlaceStep(c,WritePlaceNeed::ViewAvailable);}
 if(c.phase==4){c.phase=5;return WritePlaceStep(c,WritePlaceNeed::Same);}
 if(c.phase==5){c.phase=6;return WritePlaceStep(c,WritePlaceNeed::Kind);}
 if(c.phase==6){c.phase=7;if(facts.kind==0){return WritePlaceStep(c,WritePlaceNeed::NumericProof);}}
 if(c.phase==7){c.phase=8;return WritePlaceStep(c,WritePlaceNeed::ReferenceMemory);}
 if(c.phase==8){if(facts.memory!=0){c.phase=9;return WritePlaceStep(c,WritePlaceNeed::Pending);}c.phase=20;}
 if(c.phase==9){c.phase=10;if(facts.pending!=0){return WritePlaceStep(c,WritePlaceNeed::Resolved);}}
 if(c.phase==10){if(facts.pending!=0&&facts.resolved==0){c.phase=11;return WritePlaceStep(c,WritePlaceNeed::Snapshot);}if(facts.kind==2){c.phase=18;return WritePlaceStep(c,WritePlaceNeed::NumericProof);}c.phase=11;return WritePlaceStep(c,WritePlaceNeed::AddressWrite);}
 if(c.phase==18){c.phase=11;return WritePlaceStep(c,WritePlaceNeed::AddressWrite);}
 if(c.phase==11){c.part=0u64;c.phase=12;return WritePlaceStep(c,WritePlaceNeed::BorrowFields);}
 if(c.phase==13){if(facts.field_address!=0){c.phase=14;return WritePlaceStep(c,WritePlaceNeed::AddField);}c.part+=1u64;c.phase=12;}
 if(c.phase==14){c.part+=1u64;c.phase=12;}
 if(c.phase==12){if(c.part<facts.fields){c.phase=13;return WritePlaceStep(c,WritePlaceNeed::BorrowField);}c.phase=20;return WritePlaceStep(c,WritePlaceNeed::Memory);}
 if(c.phase==20){
  if(facts.kind==8||((facts.kind==0||facts.kind==1)&&facts.access==4)){return WritePlaceStep(c,WritePlaceNeed::AtomicError);}
  if(facts.kind==0){c.phase=21;return WritePlaceStep(c,WritePlaceNeed::Writable);}
  if(facts.kind==1){c.phase=40;return WritePlaceStep(c,WritePlaceNeed::Writable);}
  if(facts.kind==2){
   if(facts.access==4){return WritePlaceStep(c,WritePlaceNeed::IndexedAtomicError);}
   c.phase=62;
   return WritePlaceStep(c,WritePlaceNeed::IndexedWritable);
  }
  if(facts.kind==6){return WritePlaceStep(c,WritePlaceNeed::ReadOnlyError);}
  if(facts.kind==3){return WritePlaceStep(c,WritePlaceNeed::ViewError);}
  if(facts.kind==4){return WritePlaceStep(c,facts.access==4 ? WritePlaceNeed::AtomicTileError : WritePlaceNeed::TileError);}
  if(facts.kind==7){if(facts.access==4){return WritePlaceStep(c,WritePlaceNeed::AtomicDataError);}if(facts.writable==0||!exclusive_access(facts.access)){return WritePlaceStep(c,WritePlaceNeed::WriteError);}}
  c.part=0u64;c.phase=60;
 }
 if(c.phase==21){c.phase=22;return WritePlaceStep(c,WritePlaceNeed::AssignProof);}
 if(c.phase==22){c.phase=23;return WritePlaceStep(c,WritePlaceNeed::Initialize);}
 if(c.phase==23){c.phase=24;return WritePlaceStep(c,WritePlaceNeed::Zero);}
 if(c.phase==24){c.index=0u64;c.phase=70;}
 if(c.phase==40){c.phase=41;return WritePlaceStep(c,WritePlaceNeed::DatasetEffect);}
 if(c.phase==41){c.phase=42;return WritePlaceStep(c,WritePlaceNeed::CaptureProof);}
 if(c.phase==42){c.phase=43;if(facts.iterator!=0){return WritePlaceStep(c,WritePlaceNeed::Alias);}}
 if(c.phase==43){c.phase=44;return WritePlaceStep(c,WritePlaceNeed::ApplicationWrite);}
 if(c.phase==44){c.phase=45;return WritePlaceStep(c,WritePlaceNeed::Initialize);}
 if(c.phase==45){c.phase=46;return WritePlaceStep(c,WritePlaceNeed::AssignApplicationProof);}
 if(c.phase==46){c.phase=47;if(facts.loops_empty!=0){return WritePlaceStep(c,WritePlaceNeed::CompleteWrites);}}
 if(c.phase==47){return WritePlaceStep(c,WritePlaceNeed::Complete);}
 if(c.phase==62){c.part=0u64;c.phase=60;}
 if(c.phase==61){if(facts.unique==0){return WritePlaceStep(c,WritePlaceNeed::DuplicateError);}c.part+=1u64;c.phase=60;}
 if(c.phase==60){
  if(c.part<facts.words){c.phase=61;return WritePlaceStep(c,WritePlaceNeed::Unique);}
  c.phase=63;
  if(facts.kind==2){c.phase=66;return WritePlaceStep(c,WritePlaceNeed::IndexedAccess);}
  if(facts.kind==7){return WritePlaceStep(c,WritePlaceNeed::DataAccess);}
 }
 if(c.phase==66){c.phase=63;return WritePlaceStep(c,WritePlaceNeed::DatasetEffect);}
 if(c.phase==63){c.phase=64;return WritePlaceStep(c,WritePlaceNeed::AssignProof);}
 if(c.phase==64){c.phase=65;if(facts.kind==5||facts.kind==2){return WritePlaceStep(c,WritePlaceNeed::Initialize);}}
 if(c.phase==65){
  c.index=0u64;c.phase=70;
  if(facts.kind==2&&facts.indexed_base==7&&facts.words!=0u64&&facts.values!=0u64){return WritePlaceStep(c,WritePlaceNeed::IndexedWrite);}
 }
 if(c.phase==71){c.index+=1u64;c.phase=70;}
 if(c.phase==70){
  if(c.index<facts.words&&c.index<facts.values){
   c.phase=71;
   if(facts.kind==2){return WritePlaceStep(c,facts.indexed_base==5 ? WritePlaceNeed::StoreIndexedLocal : WritePlaceNeed::StoreIndexed);}
   return WritePlaceStep(c,facts.kind==0 ? WritePlaceNeed::StoreReference : facts.kind==5 ? WritePlaceNeed::StoreLocal : WritePlaceNeed::StoreData);
  }
  c.phase=72;if(facts.kind==7){return WritePlaceStep(c,WritePlaceNeed::Initialize);}
 }
 return WritePlaceStep(c,WritePlaceNeed::Complete);
}
extern "C" WritableStorage impl_writable_storage(u32 kind,u32 access,u32 current) on cpu {
 bool reference=kind==0;
 bool permitted=kind==5||(exclusive_access(access)&&(reference||kind==1||(kind==7&&current!=0)));
 return WritableStorage(reference ? 1 : 0,permitted ? 1 : 0);
}
extern "C" MutablePlaceStep impl_mutable_place_step(MutablePlaceCursor cursor,MutablePlaceFacts facts) on cpu {
 MutablePlaceCursor c=cursor;
 if(c.phase==0){
  if(facts.views!=0&&facts.persistent!=0){return MutablePlaceStep(c,MutablePlaceNeed::ViewError);}
  c.phase=1;return MutablePlaceStep(c,MutablePlaceNeed::Owned);
 }
 if(c.phase==1){c.phase=2;return MutablePlaceStep(c,MutablePlaceNeed::Writable);}
 if(c.phase==3){
  if(facts.unique==0){return MutablePlaceStep(c,MutablePlaceNeed::Duplicate);}
  c.component+=1u64;c.phase=2;
 }
 if(c.phase==2){
  if(c.component<facts.components){c.phase=3;return MutablePlaceStep(c,MutablePlaceNeed::Unique);}
  c.phase=4;
  if(facts.access==3){return MutablePlaceStep(c,MutablePlaceNeed::Initialize);}
 }
 return MutablePlaceStep(c,MutablePlaceNeed::Complete);
}
extern "C" UnsafeReadStep impl_unsafe_read_step(LocalCursor cursor,StorageView source,Slice arguments,UnsafeReadFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){
  if(arguments.count!=2u64){return UnsafeReadStep(c,UnsafeReadNeed::BadArguments);}
  ExprNode first=binding_node<ExprNode>(source.nodes,binding_member(source.nodes,arguments,0u64));
  match(first.kind){
   ExprKind::Name(unused){c.phase=1;return UnsafeReadStep(c,UnsafeReadNeed::Application);}
   ExprKind::Member(unused){c.phase=1;return UnsafeReadStep(c,UnsafeReadNeed::Application);}
   ExprKind::Number(unused){}ExprKind::StaticU32(unused){}ExprKind::Bool(unused){}
   ExprKind::Index(unused){}ExprKind::Call(unused){}ExprKind::Invoke(unused){}ExprKind::Construct(unused){}
   ExprKind::Specialize(unused){}ExprKind::FunctionRef(unused){}ExprKind::Cooperate(unused){}ExprKind::Target(unused){}
   ExprKind::Unary(unused){}ExprKind::Binary(unused){}ExprKind::Select(unused){}
  }
  c.phase=3;return UnsafeReadStep(c,UnsafeReadNeed::Dataset);
 }
 if(c.phase==1){
  if(facts.present!=0){c.phase=2;return UnsafeReadStep(c,UnsafeReadNeed::ApplicationCpu);}
  c.phase=3;return UnsafeReadStep(c,UnsafeReadNeed::Dataset);
 }
 if(c.phase==2){c.phase=10;return UnsafeReadStep(c,UnsafeReadNeed::Index);}
 if(c.phase==3){
  if(facts.present!=0){
   if(facts.access!=1&&facts.access!=3){return UnsafeReadStep(c,UnsafeReadNeed::BadAccess);}
   c.phase=11;return UnsafeReadStep(c,UnsafeReadNeed::Index);
  }
  c.phase=4;return UnsafeReadStep(c,UnsafeReadNeed::Value);
 }
 if(c.phase==4){return UnsafeReadStep(c,facts.present!=0 ? UnsafeReadNeed::ViewRead : UnsafeReadNeed::Empty);}
 if(c.phase==10||c.phase==11){
  if(facts.present==0){return UnsafeReadStep(c,UnsafeReadNeed::Empty);}
  c.phase=c.phase==10 ? 12 : 13;return UnsafeReadStep(c,UnsafeReadNeed::IndexType);
 }
 return UnsafeReadStep(c,c.phase==12 ? UnsafeReadNeed::ApplicationRead : UnsafeReadNeed::DatasetRead);
}
extern "C" UnsafeViewStep impl_unsafe_view_step(LocalCursor cursor,UnsafeViewFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){if(facts.view==0){return UnsafeViewStep(c,UnsafeViewNeed::BadView);}c.phase=1;return UnsafeViewStep(c,UnsafeViewNeed::Hold);}
 if(c.phase==1){c.phase=2;return UnsafeViewStep(c,UnsafeViewNeed::Index);}
 if(c.phase==2){c.phase=3;return UnsafeViewStep(c,UnsafeViewNeed::Release);}
 if(c.phase==3){c.phase=4;return UnsafeViewStep(c,UnsafeViewNeed::Result);}
 if(c.phase==4){if(facts.present==0){return UnsafeViewStep(c,UnsafeViewNeed::Empty);}c.phase=5;return UnsafeViewStep(c,UnsafeViewNeed::IndexType);}
 return UnsafeViewStep(c,UnsafeViewNeed::Read);
}
extern "C" MemberValueNeed impl_member_value_need(u32 array,u32 view,address bytes,usize length) on cpu {
 if(local_spelling(bytes,length,"length")){
  if(array!=0){return MemberValueNeed::ArrayLength;}
  if(view!=0){return MemberValueNeed::ViewLength;}
 }
 return MemberValueNeed::Project;
}
bool ray_cull_name<const N:u32 in {9,10}>(StorageView source,Text name,read array<u8,N> expected) on cpu {
 return binding_name(source.source,source.text,name,address_of(expected[0]),u64(N));
}
u32 ray_cull_mode(StorageView source,Text name) on cpu {
 if(ray_cull_name(source,name,"cull_none")){return 1;}
 if(ray_cull_name(source,name,"cull_back")){return 2;}
 if(ray_cull_name(source,name,"cull_front")){return 3;}
 return 0;
}
extern "C" RayQueryStep impl_ray_query_step(LocalCursor cursor,StorageView source,Slice arguments,RayQueryFacts facts) on cpu {
 LocalCursor c=cursor;Text empty=Text(0,bootstrap.ast_storage::Span(0u64,0u64));
 if(c.phase==0){
  if(arguments.count!=5u64&&arguments.count!=6u64){return RayQueryStep(c,RayQueryNeed::BadArguments,empty,0);}
  let name=source_argument_name(source,arguments,0u64);
  if(name.present==0){return RayQueryStep(c,RayQueryNeed::MissingName,empty,0);}
  c.phase=2;return RayQueryStep(c,RayQueryNeed::Binding,name.value,0);
 }
 if(c.phase==2){if(facts.present==0){return RayQueryStep(c,RayQueryNeed::BadSource,empty,0);}c.phase=3;return RayQueryStep(c,RayQueryNeed::Origin,empty,0);}
 if(c.phase==3){if(facts.present==0){return RayQueryStep(c,RayQueryNeed::Empty,empty,0);}c.phase=4;return RayQueryStep(c,RayQueryNeed::Minimum,empty,0);}
 if(c.phase==4){if(facts.present==0){return RayQueryStep(c,RayQueryNeed::Empty,empty,0);}c.phase=5;return RayQueryStep(c,RayQueryNeed::Direction,empty,0);}
 if(c.phase==5){if(facts.present==0){return RayQueryStep(c,RayQueryNeed::Empty,empty,0);}c.phase=6;return RayQueryStep(c,RayQueryNeed::Maximum,empty,0);}
 if(c.phase==6){if(facts.present==0){return RayQueryStep(c,RayQueryNeed::Empty,empty,0);}c.phase=7;return RayQueryStep(c,RayQueryNeed::OriginType,empty,0);}
 if(c.phase==7){c.phase=8;return RayQueryStep(c,RayQueryNeed::MinimumType,empty,0);}
 if(c.phase==8){c.phase=9;return RayQueryStep(c,RayQueryNeed::DirectionType,empty,0);}
 if(c.phase==9){c.phase=10;return RayQueryStep(c,RayQueryNeed::MaximumType,empty,0);}
 if(c.phase==10){
  if(arguments.count==6u64){
   let arg5=source_argument_name(source,arguments,5u64);
   u32 mode=arg5.present!=0 ? ray_cull_mode(source,arg5.value) : 0;
   if(mode!=0){c.phase=11;return RayQueryStep(c,RayQueryNeed::CullBinding,arg5.value,mode-1);}
   c.phase=12;return RayQueryStep(c,RayQueryNeed::Cull,empty,0);
  }
  c.phase=14;
 }
 if(c.phase==11){
  if(facts.present!=0){c.phase=12;return RayQueryStep(c,RayQueryNeed::Cull,empty,0);}
  c.phase=14;
 }
 if(c.phase==12){if(facts.present==0){return RayQueryStep(c,RayQueryNeed::Empty,empty,0);}c.phase=13;return RayQueryStep(c,RayQueryNeed::CullType,empty,0);}
 if(c.phase==13){c.phase=14;}
 if(c.phase==14){c.phase=15;return RayQueryStep(c,facts.any!=0 ? RayQueryNeed::AnyType : RayQueryNeed::ClosestType,empty,0);}
 if(c.phase==15){c.phase=16;return RayQueryStep(c,RayQueryNeed::Registers,empty,0);}
 if(c.phase==16){c.phase=17;return RayQueryStep(c,facts.any!=0 ? RayQueryNeed::AnyResult : RayQueryNeed::ClosestResult,empty,0);}
 if(c.phase==17){c.phase=18;return RayQueryStep(c,RayQueryNeed::Emit,empty,0);}
 return RayQueryStep(c,RayQueryNeed::Value,empty,0);
}
extern "C" TextureArgumentStep impl_texture_argument_step(Cursor cursor,SignatureNode source,TextureArgumentFacts facts) on cpu {
 Cursor c=cursor;TextureArgumentStep result=TextureArgumentStep(c,TextureArgumentNeed::BadSource,Text(0,bootstrap.ast_storage::Span(0u64,0u64)));
 if(c.phase==0){
  ExprNode expression=binding_node<ExprNode>(source.storage.nodes,source.offset);
  match(expression.kind){
   ExprKind::Name(value){result.cursor.phase=1;result.need=TextureArgumentNeed::Binding;result.name=value;return result;}
   ExprKind::Index(value){c.flags=1;c.part=value.base.offset;c.index=value.index.offset;c.phase=2;result.cursor=c;result.need=TextureArgumentNeed::Base;return result;}
   ExprKind::Call(value){
    address spelling=binding_at(value.name.kind==0 ? source.storage.source : source.storage.text,value.name.range.start);
    if(local_spelling(spelling,value.name.range.end-value.name.range.start,"unsafe_read")){
     if(value.arguments.count!=2u64){result.need=TextureArgumentNeed::BadArguments;return result;}
     c.flags=0;c.part=binding_member(source.storage.nodes,value.arguments,0u64);c.index=binding_member(source.storage.nodes,value.arguments,1u64);c.phase=2;result.cursor=c;result.need=TextureArgumentNeed::Base;return result;
    }
   }
   ExprKind::Number(unused){}ExprKind::StaticU32(unused){}ExprKind::Bool(unused){}ExprKind::Member(unused){}
   ExprKind::Invoke(unused){}ExprKind::Construct(unused){}ExprKind::Specialize(unused){}ExprKind::FunctionRef(unused){}
   ExprKind::Cooperate(unused){}ExprKind::Target(unused){}ExprKind::Unary(unused){}ExprKind::Binary(unused){}ExprKind::Select(unused){}
  }
  return result;
 }
 if(c.phase==1){result.need=facts.present!=0 ? TextureArgumentNeed::Resource : TextureArgumentNeed::BadSource;return result;}
 if(c.phase==2){if(facts.present==0){result.need=TextureArgumentNeed::Empty;return result;}c.phase=3;result.cursor=c;result.need=TextureArgumentNeed::Shape;return result;}
 if(c.phase==3){if(facts.array==0){result.need=TextureArgumentNeed::BadShape;return result;}c.phase=4;result.cursor=c;result.need=TextureArgumentNeed::Index;return result;}
 if(c.phase==4){if(facts.present==0){result.need=TextureArgumentNeed::Empty;return result;}c.phase=5;result.cursor=c;result.need=TextureArgumentNeed::IndexType;return result;}
 if(c.phase==5&&c.flags!=0){c.phase=6;result.cursor=c;result.need=TextureArgumentNeed::Bounds;return result;}
 if(c.phase==6&&facts.bounded==0){result.need=TextureArgumentNeed::BadBounds;return result;}
 result.need=TextureArgumentNeed::Select;return result;
}
extern "C" TextureUseStep impl_texture_use_step(inout u32 phase,TextureUse use_kind,u32 gpu,u32 in_function,
    usize count,TextureUseFacts facts) on cpu {
    let store = use_kind == TextureUse::Store;
    if (phase == 0) {
        if (store && (gpu == 0 || in_function != 0)) {
            return TextureUseStep(TextureUseNeed::Context,0,0);
        }
        if (count != (store ? 2u64 : 3u64)) {
            return TextureUseStep(TextureUseNeed::Count,0,0);
        }
        phase = 1;
        return TextureUseStep(TextureUseNeed::Resource,0,0);
    }
    if (facts.present == 0) { return TextureUseStep(TextureUseNeed::Empty,0,0); }
    if (phase == 1) {
        phase = 2;
        if (store) {
            return TextureUseStep(facts.kind == 4 ? TextureUseNeed::StoreValue : TextureUseNeed::BadStore,0,0);
        }
        return TextureUseStep(facts.array == 0 ? TextureUseNeed::Coordinate : TextureUseNeed::Array,0,0);
    }
    if (phase == 2) {
        if (store) { return TextureUseStep(TextureUseNeed::Store,0,0); }
        phase = 3;
        return TextureUseStep(TextureUseNeed::Lod,0,0);
    }
    if (facts.kind == 4) { return TextureUseStep(TextureUseNeed::BadSample,0,0); }
    let uniform = u32(facts.uniform_resource != 0 && facts.uniform_coordinate != 0 && facts.uniform_lod != 0);
    return TextureUseStep(TextureUseNeed::Sample,facts.kind,uniform);
}
extern "C" u32 impl_texture_store_row(u32 first,usize binding,address context,
    cfn<u32,address,usize> ensures memory(read) storage) on cpu requires nonzero(storage) {
    u32 offset=first;
    usize index=0u64;
    while (index<binding) {
        offset+=4*storage(context,index);
        index+=1u64;
    }
    return offset;
}
Optional<Text> source_argument_name(StorageView source,Slice arguments,usize index) on cpu {
    let expression=binding_node<ExprNode>(source.nodes,binding_member(source.nodes,arguments,index));
    match(expression.kind) {
        ExprKind::Name(value) { return Optional<Text>(1,value); }
        ExprKind::Number(unused) {}
        ExprKind::StaticU32(unused) {}
        ExprKind::Bool(unused) {}
        ExprKind::Member(unused) {}
        ExprKind::Index(unused) {}
        ExprKind::Call(unused) {}
        ExprKind::Invoke(unused) {}
        ExprKind::Construct(unused) {}
        ExprKind::Specialize(unused) {}
        ExprKind::FunctionRef(unused) {}
        ExprKind::Cooperate(unused) {}
        ExprKind::Target(unused) {}
        ExprKind::Unary(unused) {}
        ExprKind::Binary(unused) {}
        ExprKind::Select(unused) {}
    }
    return Optional<Text>(0,Text(0,bootstrap.ast_storage::Span(0u64,0u64)));
}
extern "C" PrefixOutput impl_prefix_output(StorageView source,Slice arguments,usize count) on cpu {
    if (arguments.count!=count) { return PrefixOutput(PrefixOutputKind::BadArguments,Text(0,bootstrap.ast_storage::Span(0u64,0u64))); }
    let name=source_argument_name(source,arguments,0u64);
    return PrefixOutput(name.present!=0 ? PrefixOutputKind::Name : PrefixOutputKind::BadOutput,name.value);
}
bool prefix_writable(u32 access) on cpu {
    return access==2 || access==3;
}
extern "C" bool impl_append_targets(usize target,usize count,u32 target_access,u32 count_access,bool initialized,bool single_u32) on cpu {
    return prefix_writable(target_access) && prefix_writable(count_access)
        && (count_access==3 || initialized) && target!=count && single_u32;
}
extern "C" AppendAdmission impl_append_admission(bool views,bool overlaps,usize target,usize count,u32 word,
    address context,cfn<PositionAppend,address> next) on cpu requires nonzero(next) {
    if (views) { return AppendAdmission::Views; }
    if (overlaps) { return AppendAdmission::Domain; }
    while (true) {
        let item=next(context);
        if (item.present==0) { return AppendAdmission::Accepted; }
        if ((item.output==target || item.count==count)
            && (item.output!=target || item.count!=count || item.word!=word)) {
            return AppendAdmission::Pair;
        }
    }
}
extern "C" void impl_append_fields(usize count,address context,cfn<void,address,usize> field) on cpu requires nonzero(field) {
    usize index=0u64;
    while (index<count) {
        field(context,index);
        index+=1u64;
    }
}
extern "C" ClearPrefixPlan impl_clear_prefix_plan(usize target,usize count,u32 target_access,u32 count_access,bool single,u32 word) on cpu {
    if (!prefix_writable(target_access) || !prefix_writable(count_access) || target==count || !single) {
        return ClearPrefixPlan(0,0,0u64,0);
    }
    return ClearPrefixPlan(1,word+4,0u64,1);
}
extern "C" AtomicOrder impl_atomic_argument_order(StorageView source,Slice arguments,usize index) on cpu {
    let name=source_argument_name(source,arguments,index);
    if(name.present==0){return AtomicOrder::Unknown;}
    let text=name.value;
    let bytes=binding_at(text.kind==0 ? source.source : source.text,text.range.start);
    return AtomicOrder(codec.ir_dataflow::atomic_order_from_name(bytes,text.range.end-text.range.start));
}
extern "C" OrdinalStep impl_ordinal_step(LocalCursor cursor,StorageView source,Slice arguments,OrdinalFacts facts) on cpu {
 OrdinalStep result=OrdinalStep(cursor,OrdinalNeed::BadCursor,Text(0,bootstrap.ast_storage::Span(0u64,0u64)),0,0);
 if(cursor.phase==0){
  if(arguments.count!=1u64){result.need=OrdinalNeed::BadArguments;return result;}
  ExprNode argument=binding_node<ExprNode>(source.nodes,binding_member(source.nodes,arguments,0u64));
  result.need=OrdinalNeed::BadName;
  match(argument.kind){
   ExprKind::Name(value){result.cursor.phase=1;result.need=OrdinalNeed::Binding;result.name=value;}
   ExprKind::Number(unused){}ExprKind::StaticU32(unused){}ExprKind::Bool(unused){}ExprKind::Member(unused){}ExprKind::Index(unused){}
   ExprKind::Call(unused){}ExprKind::Invoke(unused){}ExprKind::Construct(unused){}ExprKind::Specialize(unused){}ExprKind::FunctionRef(unused){}
   ExprKind::Cooperate(unused){}ExprKind::Target(unused){}ExprKind::Unary(unused){}ExprKind::Binary(unused){}ExprKind::Select(unused){}
  }
  return result;
 }
 if(facts.binding==2){
  if(facts.place==1){result.need=OrdinalNeed::Application;result.minimum=facts.minimum;result.maximum=facts.maximum;}
  if(facts.place==7){result.need=OrdinalNeed::Dataset;}
  if(facts.place==4){result.need=OrdinalNeed::Tile;}
 }
 if(facts.binding==5&&facts.place==3){result.need=OrdinalNeed::View;result.maximum=facts.maximum==0?0:facts.maximum-1;}
 return result;
}
