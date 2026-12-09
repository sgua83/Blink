module bootstrap.function_body_values;

bool local_spelling<const N:u32>(address bytes,u64 length,read array<u8,N> expected) on cpu {
 if(length!=u64(N)){return false;}for(i in 0..N){if(unsafe_position<u8>(unsafe_address(address_bits(bytes)+u64(i)))!=expected[i]){return false;}}return true;
}
T binding_node<T>(address nodes,u64 offset) on cpu {return unsafe_position<T>(binding_at(nodes,offset));}
extern "C" MatchStep impl_match_step(LocalCursor cursor,MatchFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){c.phase=1;return MatchStep(c,MatchNeed::Type);}
 if(c.phase==1){if(facts.owns!=0){c.phase=2;return MatchStep(c,MatchNeed::Root);}c.phase=5;return MatchStep(c,MatchNeed::Evaluate);}
 if(c.phase==2){c.phase=3;return MatchStep(c,MatchNeed::RootKind);}
 if(c.phase==3){if(facts.root==1||facts.root==2){c.phase=2;return MatchStep(c,MatchNeed::Parent);}if(facts.root==3){c.phase=4;return MatchStep(c,MatchNeed::Borrowed);}c.phase=5;return MatchStep(c,MatchNeed::Evaluate);}
 if(c.phase==4){c.phase=5;return MatchStep(c,facts.borrowed!=0 ? MatchNeed::Read : MatchNeed::Evaluate);}
 if(c.phase==5){if(facts.continuing==0){return MatchStep(c,MatchNeed::Complete);}if(facts.present==0){return MatchStep(c,MatchNeed::Missing);}if(facts.kind!=1&&facts.kind!=3){return MatchStep(c,MatchNeed::InvalidType);}c.phase=6;return MatchStep(c,MatchNeed::Patterns);}
 if(c.phase==6){c.phase=7;return MatchStep(c,MatchNeed::Arms);}
 return MatchStep(c,MatchNeed::Complete);
}
extern "C" MatchBranch impl_match_branch(u64 index,u64 count,u32 kind) on cpu {if(index+1u64==count){return MatchBranch::Last;}return kind==3 ? MatchBranch::Owned : MatchBranch::Value;}
extern "C" u32 impl_match_binding(u32 present,address data,u64 length) on cpu {if(present==0){return 0;}return length==1u64&&unsafe_position<u8>(data)==95 ? 0 : 1;}
extern "C" MatchArmStep impl_match_arm_step(LocalCursor cursor,MatchArmFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){c.phase=1;return MatchArmStep(c,facts.owned!=0 ? MatchArmNeed::Unpack : MatchArmNeed::Payload);}
 if(c.phase==1){c.phase=2;return MatchArmStep(c,MatchArmNeed::Name);}
 if(c.phase==2){if(facts.named!=0){c.phase=3;return MatchArmStep(c,facts.owned!=0 ? MatchArmNeed::BindReturned : MatchArmNeed::BindValue);}if(facts.owned!=0){c.phase=7;return MatchArmStep(c,MatchArmNeed::DropValue);}c.phase=4;return MatchArmStep(c,MatchArmNeed::Body);}
 if(c.phase==3||c.phase==7){c.phase=4;return MatchArmStep(c,MatchArmNeed::Body);}
 if(c.phase==4){if(facts.named==0){return MatchArmStep(c,MatchArmNeed::Complete);}if(facts.owned!=0&&facts.continuing!=0){c.phase=5;return MatchArmStep(c,MatchArmNeed::Lookup);}return MatchArmStep(c,MatchArmNeed::Remove);}
 if(c.phase==5){c.phase=6;if(facts.present!=0){return MatchArmStep(c,MatchArmNeed::DropBinding);}}
 return MatchArmStep(c,MatchArmNeed::Remove);
}
extern "C" PatternLabel impl_pattern_label(SeekName spelling) on cpu {
 u64 index=spelling.length;while(index>1u64){
  if(unsafe_position<u8>(unsafe_address(address_bits(spelling.data)+index-2u64))==58&&unsafe_position<u8>(unsafe_address(address_bits(spelling.data)+index-1u64))==58){return PatternLabel(1,index-2u64,index);}index-=1u64;
 }return PatternLabel(0,0u64,0u64);
}
extern "C" u64 impl_pattern_find(SeekName name,address variants,u64 count) on cpu {
 u64 index=0u64;while(index<count){
  SeekName item=unsafe_position<SeekName>(unsafe_address(address_bits(variants)+index*size_of<SeekName>()));
  if(seek_same_name(name,item)){return index;}index+=1u64;
 }return count;
}
extern "C" PatternStep impl_pattern_step(ValueCursor cursor,PatternFacts facts) on cpu {
 ValueCursor c=cursor;
 if(c.phase==0){if(facts.eligible==0){return PatternStep(c,PatternNeed::InvalidType);}c.phase=1;}
 while(true){
  if(c.phase==1){if(c.index>=facts.arms){c.index=0u64;c.phase=7;}else{c.phase=2;return PatternStep(c,PatternNeed::Arm);}}
  if(c.phase==2){if(facts.owner!=0){c.phase=3;return PatternStep(c,PatternNeed::Owner);}c.phase=4;return PatternStep(c,PatternNeed::Find);}
  if(c.phase==3){c.phase=4;return PatternStep(c,PatternNeed::Find);}
  if(c.phase==4){if(facts.found==0){return PatternStep(c,PatternNeed::Unknown);}c.phase=5;return PatternStep(c,PatternNeed::Select);}
  if(c.phase==5){if(facts.duplicate!=0){return PatternStep(c,PatternNeed::Duplicate);}c.phase=6;return PatternStep(c,PatternNeed::Inspect);}
  if(c.phase==6){if(facts.binding==0&&facts.unit==0){return PatternStep(c,PatternNeed::MissingBinding);}if(facts.unit!=0&&facts.named!=0){return PatternStep(c,PatternNeed::UnitBinding);}c.index+=1u64;c.phase=1;continue;}
  if(c.phase==7){if(c.index>=facts.variants){return PatternStep(c,PatternNeed::Complete);}c.phase=8;return PatternStep(c,PatternNeed::Coverage);}
  if(facts.present==0){return PatternStep(c,PatternNeed::Incomplete);}c.index+=1u64;c.phase=7;
 }
}
extern "C" TryStep impl_try_step(LocalCursor cursor,TryFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){if(facts.arguments!=1u64){return TryStep(c,TryNeed::Arity);}c.phase=1;return TryStep(c,TryNeed::Evaluate);}
 if(c.phase==1){if(facts.continuing==0){return TryStep(c,TryNeed::Complete);}if(facts.present==0){return TryStep(c,TryNeed::BadSource);}c.phase=2;return TryStep(c,TryNeed::Inspect);}
 if(c.phase==2){if((facts.kind!=1&&facts.kind!=3)||facts.result==0){return TryStep(c,TryNeed::BadSource);}c.phase=3;return TryStep(c,TryNeed::Expected);}
 if(c.phase==3){if(facts.expected==0){return TryStep(c,TryNeed::BadFunction);}c.phase=4;return TryStep(c,TryNeed::ErrorType);}
 if(c.phase==4){c.phase=5;return TryStep(c,facts.kind==3 ? TryNeed::OwnedCondition : TryNeed::ValueCondition);}
 if(c.phase==5){c.phase=6;return TryStep(c,TryNeed::Branches);}
 if(facts.continuing==0){return TryStep(c,TryNeed::Complete);}return TryStep(c,facts.kind==3 ? TryNeed::OwnedSuccess : TryNeed::ValueSuccess);
}
extern "C" TryErrorStep impl_try_error_step(LocalCursor cursor,TryErrorFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){c.phase=1;return TryErrorStep(c,facts.kind==3 ? TryErrorNeed::Owned : TryErrorNeed::Value);}
 if(c.phase==1){c.phase=2;return TryErrorStep(c,TryErrorNeed::Expected);}
 if(c.phase==2){c.phase=3;return TryErrorStep(c,facts.owns==0&&facts.item==1 ? TryErrorNeed::MoveValue : TryErrorNeed::Storage);}
 if(c.phase==3){c.phase=4;return TryErrorStep(c,TryErrorNeed::Build);}
 return TryErrorStep(c,facts.owns!=0 ? TryErrorNeed::OwnedReturn : TryErrorNeed::ValueReturn);
}
extern "C" ReadStep impl_read_step(ReadCursor cursor,ReadFacts facts) on cpu {
 ReadCursor c=cursor;
 if(c.phase==0){c.phase=1;return ReadStep(c,ReadNeed::Inspect);}
 if(c.phase==1){if(facts.source==1){c.phase=2;return ReadStep(c,ReadNeed::Name);}c.phase=5;return ReadStep(c,ReadNeed::ElementType);}
 if(c.phase==2){if(facts.binding!=0){c.phase=3;return ReadStep(c,ReadNeed::NameStorage);}c.phase=5;return ReadStep(c,ReadNeed::ElementType);}
 if(c.phase==3){if(facts.application!=0){c.phase=4;return ReadStep(c,ReadNeed::NameType);}c.phase=5;return ReadStep(c,ReadNeed::ElementType);}
 if(c.phase==4){if(facts.owns!=0&&facts.dataset==0){c.phase=6;c.path=1;return ReadStep(c,ReadNeed::Application);}c.phase=5;return ReadStep(c,ReadNeed::ElementType);}
 if(c.phase==5){if(facts.owns!=0){c.phase=7;return ReadStep(c,ReadNeed::Place);}c.phase=9;return ReadStep(c,ReadNeed::Projection);}
 if(c.phase==6||c.phase==8||c.phase==10){if(facts.kind!=3){return ReadStep(c,ReadNeed::BadOwned);}c.phase=12;return ReadStep(c,ReadNeed::Available);}
 if(c.phase==7){if(facts.present==0){return ReadStep(c,ReadNeed::Complete);}c.phase=8;c.path=2;return ReadStep(c,ReadNeed::Model);}
 if(c.phase==9){if(facts.present!=0){c.phase=10;c.path=3;return ReadStep(c,ReadNeed::Projected);}c.phase=11;}
 if(c.phase==11){if(facts.source==2){return ReadStep(c,ReadNeed::Member);}if(facts.source==3){return ReadStep(c,ReadNeed::Index);}c.phase=20;return ReadStep(c,ReadNeed::Evaluate);}
 if(c.phase==12){if(facts.available==0){return ReadStep(c,ReadNeed::BadAvailable);}if(c.path==4){c.phase=16;return ReadStep(c,ReadNeed::HoldOwned);}if(c.path==1||c.path==2){c.phase=13;return ReadStep(c,ReadNeed::Prepare);}c.phase=14;return ReadStep(c,ReadNeed::Variants);}
 if(c.phase==13){if(c.path==1){c.phase=17;return ReadStep(c,ReadNeed::Borrow);}c.phase=14;return ReadStep(c,ReadNeed::Variants);}
 if(c.phase==14){if(facts.variants!=0){c.phase=16;return ReadStep(c,ReadNeed::Load);}if(c.path==2){c.phase=15;return ReadStep(c,ReadNeed::Initialize);}c.phase=18;return ReadStep(c,ReadNeed::ProjectionPlace);}
 if(c.phase==18){if(facts.place!=0){c.phase=15;return ReadStep(c,ReadNeed::Initialize);}c.phase=16;return ReadStep(c,ReadNeed::Load);}
 if(c.phase==15){c.phase=16;return ReadStep(c,ReadNeed::Load);}
 if(c.phase==16){c.phase=17;return ReadStep(c,ReadNeed::Borrow);}
 if(c.phase==17||c.phase==21){return ReadStep(c,ReadNeed::Return);}
 if(c.phase==20){if(facts.continuing==0){return ReadStep(c,ReadNeed::Complete);}if(facts.present==0){return ReadStep(c,ReadNeed::BadRead);}if(facts.kind==3){c.path=4;c.phase=12;return ReadStep(c,ReadNeed::Available);}if(facts.kind==2){c.phase=21;return ReadStep(c,ReadNeed::HoldData);}if(facts.kind==1){return ReadStep(c,ReadNeed::Return);}}
 return ReadStep(c,ReadNeed::BadRead);
}
extern "C" ReadMemberStep impl_read_member_step(LocalCursor cursor,ReadMemberFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){c.phase=1;return ReadMemberStep(c,ReadMemberNeed::Parent);}
 if(c.phase==1){if(facts.present==0){return ReadMemberStep(c,ReadMemberNeed::Complete);}c.phase=3;if(facts.kind==3){c.phase=2;return ReadMemberStep(c,ReadMemberNeed::Find);}if(facts.kind==1){return ReadMemberStep(c,ReadMemberNeed::Value);}if(facts.kind==2&&local_spelling(facts.field.data,facts.field.length,"length")){return ReadMemberStep(c,ReadMemberNeed::Length);}return ReadMemberStep(c,ReadMemberNeed::BadField);}
 if(c.phase==2){if(facts.found==0){return ReadMemberStep(c,ReadMemberNeed::MissingField);}c.phase=3;return ReadMemberStep(c,ReadMemberNeed::Unpack);}
 if(c.phase==3){c.phase=4;return ReadMemberStep(c,ReadMemberNeed::Item);}
 if(c.phase==4){if(facts.kind!=1){return ReadMemberStep(c,ReadMemberNeed::Return);}c.phase=5;return ReadMemberStep(c,ReadMemberNeed::Retained);}
 if(c.phase==5){if(facts.empty!=0&&facts.owner!=0){c.phase=6;return ReadMemberStep(c,ReadMemberNeed::Release);}}
 return ReadMemberStep(c,ReadMemberNeed::Plain);
}
extern "C" u64 impl_read_field(SeekName name,u64 count,address context,cfn<SeekName,address,u64> field) on cpu requires nonzero(field) {
 u64 index=0u64;while(index<count){if(seek_same_name(name,field(context,index))){return index;}index+=1u64;}return count;
}
extern "C" ReadIndexStep impl_read_index_step(ReadIndexCursor cursor,ReadIndexFacts facts) on cpu {
 ReadIndexCursor c=cursor;
 if(c.phase==0){c.phase=1;return ReadIndexStep(c,ReadIndexNeed::Reference,0u64);}
 if(c.phase==1){if(facts.present!=0){c.phase=3;return ReadIndexStep(c,ReadIndexNeed::DataIndex,0u64);}c.phase=2;return ReadIndexStep(c,ReadIndexNeed::Parent,0u64);}
 if(c.phase==2){if(facts.present==0){return ReadIndexStep(c,ReadIndexNeed::Complete,0u64);}c.phase=4;return ReadIndexStep(c,ReadIndexNeed::Kind,0u64);}
 if(c.phase==4){if(facts.kind==1){if(facts.indexed!=0){c.phase=5;return ReadIndexStep(c,ReadIndexNeed::ArrayValue,0u64);}c.phase=6;return ReadIndexStep(c,ReadIndexNeed::ViewPlace,0u64);}if(facts.kind==2){c.phase=7;return ReadIndexStep(c,ReadIndexNeed::Data,0u64);}if(facts.kind==3){c.phase=10;return ReadIndexStep(c,ReadIndexNeed::ArrayType,0u64);}return ReadIndexStep(c,ReadIndexNeed::BadIndex,0u64);}
 if(c.phase==5){return ReadIndexStep(c,facts.present!=0 ? ReadIndexNeed::Return : ReadIndexNeed::Complete,0u64);}
 if(c.phase==6){if(facts.present==0){return ReadIndexStep(c,ReadIndexNeed::Complete,0u64);}c.phase=9;return ReadIndexStep(c,ReadIndexNeed::Plain,0u64);}
 if(c.phase==7){c.phase=3;return ReadIndexStep(c,ReadIndexNeed::DataIndex,0u64);}
 if(c.phase==3){if(facts.present==0){return ReadIndexStep(c,ReadIndexNeed::Complete,0u64);}c.phase=8;return ReadIndexStep(c,ReadIndexNeed::DataType,0u64);}
 if(c.phase==8){if(facts.owns!=0){c.phase=11;return ReadIndexStep(c,ReadIndexNeed::Storage,0u64);}c.phase=9;return ReadIndexStep(c,ReadIndexNeed::Plain,0u64);}
 if(c.phase==9||c.phase==13||c.phase==28){return ReadIndexStep(c,ReadIndexNeed::Return,0u64);}
 if(c.phase==11){c.phase=12;return ReadIndexStep(c,ReadIndexNeed::Materialize,0u64);}
 if(c.phase==12){c.phase=13;return ReadIndexStep(c,ReadIndexNeed::BorrowElement,0u64);}
 if(c.phase==10){if(facts.array==0){return ReadIndexStep(c,ReadIndexNeed::BadArray,0u64);}c.phase=14;return ReadIndexStep(c,ReadIndexNeed::Owner,0u64);}
 if(c.phase==14){if(facts.owner==0&&facts.place==0){c.phase=15;return ReadIndexStep(c,ReadIndexNeed::Hold,0u64);}c.phase=16;return ReadIndexStep(c,ReadIndexNeed::Expression,0u64);}
 if(c.phase==15){c.phase=16;return ReadIndexStep(c,ReadIndexNeed::Expression,0u64);}
 if(c.phase==16){if(facts.present==0){return ReadIndexStep(c,ReadIndexNeed::Complete,0u64);}c.phase=17;return ReadIndexStep(c,ReadIndexNeed::Type,0u64);}
 if(c.phase==17){c.phase=18;return ReadIndexStep(c,ReadIndexNeed::Bounds,0u64);}
 if(c.phase==18){if(facts.valid==0){return ReadIndexStep(c,ReadIndexNeed::BadBounds,0u64);}c.phase=19;return ReadIndexStep(c,ReadIndexNeed::Range,0u64);}
 if(c.phase==19){if(facts.minimum==facts.maximum){c.phase=26;return ReadIndexStep(c,ReadIndexNeed::Unpack,facts.minimum);}c.phase=20;c.index=0u64;c.model=0;}
 if(c.phase==20){while(c.index<facts.count){u64 at=c.index;c.index+=1u64;if(at>=facts.minimum&&at<=facts.maximum){u32 first=c.model;c.model=1;return ReadIndexStep(c,first==0 ? ReadIndexNeed::First : ReadIndexNeed::Join,at);}}c.phase=21;return ReadIndexStep(c,ReadIndexNeed::SourcePlace,0u64);}
 if(c.phase==21){if(facts.place==0){c.phase=22;return ReadIndexStep(c,ReadIndexNeed::MaterializeArray,0u64);}c.phase=23;return ReadIndexStep(c,ReadIndexNeed::ArrayPlace,0u64);}
 if(c.phase==22){c.phase=23;return ReadIndexStep(c,ReadIndexNeed::ArrayPlace,0u64);}
 if(c.phase==23){c.phase=24;c.index=0u64;}
 if(c.phase==24){if(c.index<facts.components){u64 at=c.index;c.index+=1u64;return ReadIndexStep(c,ReadIndexNeed::Component,at);}c.phase=26;return ReadIndexStep(c,ReadIndexNeed::Rebind,0u64);}
 if(c.phase==26){c.phase=27;return ReadIndexStep(c,ReadIndexNeed::ModelKind,0u64);}
 if(c.phase==29){c.phase=28;return ReadIndexStep(c,ReadIndexNeed::BorrowModel,0u64);}
 if(facts.kind==3&&c.phase==27){if(c.model!=0){c.phase=29;return ReadIndexStep(c,ReadIndexNeed::SetPlace,0u64);}c.phase=28;return ReadIndexStep(c,ReadIndexNeed::BorrowModel,0u64);}return ReadIndexStep(c,ReadIndexNeed::Return,0u64);
}
extern "C" VariantBuildStep impl_variant_build_step(LocalCursor cursor,VariantBuildFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){if(facts.owned!=0&&(facts.cpu==0||facts.application==0)){return VariantBuildStep(c,VariantBuildNeed::InvalidTarget);}c.phase=1;return VariantBuildStep(c,VariantBuildNeed::Payload);}
 if(c.phase==1){
  if(facts.unit!=0){if(facts.arguments!=0u64){return VariantBuildStep(c,VariantBuildNeed::VoidArguments);}c.phase=4;return VariantBuildStep(c,facts.owned!=0 ? VariantBuildNeed::Unit : VariantBuildNeed::Build);}
  if(facts.arguments!=1u64){return VariantBuildStep(c,VariantBuildNeed::PayloadArguments);}c.phase=2;return VariantBuildStep(c,VariantBuildNeed::Evaluate);
 }
 if(c.phase==2){if(facts.owned!=0&&facts.continuing==0){return VariantBuildStep(c,VariantBuildNeed::Complete);}if(facts.present==0){return VariantBuildStep(c,facts.owned!=0 ? VariantBuildNeed::Missing : VariantBuildNeed::Complete);}c.phase=3;return VariantBuildStep(c,VariantBuildNeed::Check);}
 if(c.phase==3||c.phase==4){c.phase=5;return VariantBuildStep(c,facts.owned!=0 ? VariantBuildNeed::Storage : VariantBuildNeed::Build);}
 return VariantBuildStep(c,VariantBuildNeed::Build);
}
extern "C" ReturnExprStep impl_return_expr_step(LocalCursor cursor,SignatureNode source,ReturnExprFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){
  ExprNode expression=unsafe_position<ExprNode>(unsafe_address(address_bits(source.storage.nodes)+source.offset));
  match(expression.kind){
   ExprKind::Target(unused){return ReturnExprStep(c,ReturnExprNeed::Target);}
   ExprKind::Member(unused){return ReturnExprStep(c,ReturnExprNeed::Member);}
   ExprKind::Index(unused){c.phase=2;return ReturnExprStep(c,ReturnExprNeed::IndexType);}
   ExprKind::Construct(unused){c.phase=5;return ReturnExprStep(c,ReturnExprNeed::BindType);}
   ExprKind::Name(unused){c.phase=1;return ReturnExprStep(c,ReturnExprNeed::Binding);}
   ExprKind::Select(unused){return ReturnExprStep(c,ReturnExprNeed::Selection);}
   ExprKind::Number(unused){} ExprKind::StaticU32(unused){} ExprKind::Bool(unused){} ExprKind::Call(unused){} ExprKind::Invoke(unused){} ExprKind::Specialize(unused){} ExprKind::FunctionRef(unused){} ExprKind::Cooperate(unused){} ExprKind::Unary(unused){} ExprKind::Binary(unused){}
  }return ReturnExprStep(c,ReturnExprNeed::Value);
 }
 if(c.phase==1){return ReturnExprStep(c,facts.binding==1 ? ReturnExprNeed::Dataset : facts.binding==2 ? ReturnExprNeed::Owned : ReturnExprNeed::Value);}
 if(c.phase==2){if(facts.owns!=0){return ReturnExprStep(c,ReturnExprNeed::OwnedIndex);}c.phase=3;return ReturnExprStep(c,ReturnExprNeed::Temporary);}
 if(c.phase==3){if(facts.temporary!=0){return ReturnExprStep(c,ReturnExprNeed::OwnedIndex);}c.phase=4;return ReturnExprStep(c,ReturnExprNeed::ExpressionType);}
 if(c.phase==4){if(facts.owns!=0){c.phase=8;return ReturnExprStep(c,ReturnExprNeed::Place);}return ReturnExprStep(c,ReturnExprNeed::Value);}
 if(c.phase==5){c.phase=6;return ReturnExprStep(c,ReturnExprNeed::Storage);}
 if(c.phase==6){if(facts.task!=0){return ReturnExprStep(c,ReturnExprNeed::BadTask);}return ReturnExprStep(c,facts.owns!=0 ? ReturnExprNeed::OwnedRecord : ReturnExprNeed::Record);}
 return ReturnExprStep(c,facts.present!=0 ? ReturnExprNeed::Take : ReturnExprNeed::Complete);
}
extern "C" MemberStep impl_member_step(LocalCursor cursor,MemberFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){c.phase=1;return MemberStep(c,MemberNeed::Type);}
 if(c.phase==1){if(facts.owns!=0){c.phase=2;return MemberStep(c,MemberNeed::Place);}c.phase=3;return MemberStep(c,MemberNeed::Projection);}
 if(c.phase==2){return MemberStep(c,facts.present!=0 ? MemberNeed::Take : MemberNeed::Complete);}
 if(c.phase==3){if(facts.present!=0){return MemberStep(c,MemberNeed::Projected);}c.phase=4;return MemberStep(c,MemberNeed::Reference);}
 if(c.phase==4){if(facts.present!=0){return MemberStep(c,local_spelling(facts.name.data,facts.name.length,"length") ? MemberNeed::ReferenceLength : MemberNeed::BadField);}c.phase=5;return MemberStep(c,MemberNeed::Variants);}
 if(c.phase==5){if(facts.variants!=0){return MemberStep(c,MemberNeed::BadVariant);}c.phase=6;return MemberStep(c,MemberNeed::Temporary);}
 if(c.phase==6){if(facts.temporary!=0){c.phase=10;return MemberStep(c,MemberNeed::Evaluate);}c.phase=7;return MemberStep(c,MemberNeed::IsPlace);}
 if(c.phase==7){if(facts.place!=0){c.phase=20;return MemberStep(c,MemberNeed::Binding);}c.phase=8;return MemberStep(c,MemberNeed::Resource);}
 if(c.phase==8){if(facts.resource!=0){c.phase=20;return MemberStep(c,MemberNeed::Binding);}c.phase=9;return MemberStep(c,MemberNeed::Binding);}
 if(c.phase==9){if(facts.binding!=0){c.phase=21;}else{c.phase=10;return MemberStep(c,MemberNeed::Evaluate);}}
 if(c.phase==20){c.phase=21;}
 if(c.phase==21){
  if(facts.binding==1){if(local_spelling(facts.name.data,facts.name.length,"length")){c.phase=22;return MemberStep(c,MemberNeed::TextureShape);}return MemberStep(c,MemberNeed::BadTexture);}
  if(facts.binding==2){if(local_spelling(facts.name.data,facts.name.length,"length")){return MemberStep(c,MemberNeed::TileLength);}if(local_spelling(facts.name.data,facts.name.length,"lane")){return MemberStep(c,MemberNeed::TileLane);}return MemberStep(c,MemberNeed::BadTile);}
  if(local_spelling(facts.name.data,facts.name.length,"length")){if(facts.resource!=0){return MemberStep(c,MemberNeed::DatasetLength);}c.phase=23;return MemberStep(c,MemberNeed::Resource);}
  c.phase=24;return MemberStep(c,MemberNeed::BasePlace);
 }
 if(c.phase==22){return MemberStep(c,facts.present!=0 ? MemberNeed::TextureLength : MemberNeed::BadTexture);}
 if(c.phase==23){if(facts.resource!=0){return MemberStep(c,MemberNeed::DatasetLength);}c.phase=24;return MemberStep(c,MemberNeed::BasePlace);}
 if(c.phase==24){if(facts.present!=0){c.phase=25;return MemberStep(c,MemberNeed::OrdinaryPlace);}c.phase=28;return MemberStep(c,MemberNeed::OrdinaryValue);}
 if(c.phase==25){if(facts.present==0){return MemberStep(c,MemberNeed::Complete);}c.phase=26;return MemberStep(c,MemberNeed::PlaceKind);}
 if(c.phase==26){
  if(facts.array!=0&&local_spelling(facts.name.data,facts.name.length,"length")){return MemberStep(c,MemberNeed::ArrayLength);}
  if(facts.view!=0){return MemberStep(c,local_spelling(facts.name.data,facts.name.length,"length") ? MemberNeed::ReadView : MemberNeed::BadView);}
  return MemberStep(c,MemberNeed::ReadField);
 }
 if(c.phase==28){return MemberStep(c,facts.present!=0 ? MemberNeed::OrdinaryMemberValue : MemberNeed::Complete);}
 if(c.phase==10){if(facts.continuing==0){return MemberStep(c,MemberNeed::Complete);}if(facts.kind==3){c.phase=11;return MemberStep(c,MemberNeed::Find);}if(facts.kind==2){if(!local_spelling(facts.name.data,facts.name.length,"length")){return MemberStep(c,MemberNeed::BadField);}c.phase=18;return MemberStep(c,MemberNeed::Length);}if(facts.kind==1){return MemberStep(c,MemberNeed::Value);}return MemberStep(c,MemberNeed::Missing);}
 if(c.phase==11){
  if(facts.found==0){return MemberStep(c,MemberNeed::MissingField);}
  if(facts.field_owns!=0&&facts.protected_field!=0){
   return MemberStep(c,facts.retain_owner!=0 ? MemberNeed::BorrowedField : MemberNeed::PartialMove);
  }
  c.phase=12;return MemberStep(c,MemberNeed::Unpack);
 }
 if(c.phase==12){
  if(facts.field_owns!=0){c.phase=15;return MemberStep(c,facts.item_kind==2 ? MemberNeed::MoveData : MemberNeed::MoveOwner);}
  c.phase=16;return MemberStep(c,MemberNeed::Retained);
 }
 if(c.phase==15){c.phase=16;return MemberStep(c,MemberNeed::Retained);}
 if(c.phase==16){c.phase=17;return MemberStep(c,facts.empty!=0 ? MemberNeed::DropOwner : MemberNeed::HoldOwner);}
 if(c.phase==18){c.phase=17;return MemberStep(c,MemberNeed::DropData);}
 return MemberStep(c,MemberNeed::Return);
}
extern "C" OwnedIndexStep impl_owned_index_step(LocalCursor cursor,OwnedIndexFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){c.phase=1;return OwnedIndexStep(c,OwnedIndexNeed::ExistingType);}
 if(c.phase==1){if(facts.defined!=0){c.phase=2;return OwnedIndexStep(c,OwnedIndexNeed::Place);}c.phase=3;return OwnedIndexStep(c,OwnedIndexNeed::Evaluate);}
 if(c.phase==2){return OwnedIndexStep(c,facts.present!=0 ? OwnedIndexNeed::TakePlace : OwnedIndexNeed::Complete);}
 if(c.phase==3){if(facts.continuing==0){return OwnedIndexStep(c,OwnedIndexNeed::Complete);}c.phase=4;return OwnedIndexStep(c,OwnedIndexNeed::Inspect);}
 if(c.phase==4){if(facts.kind==3&&facts.array!=0){c.phase=6;return OwnedIndexStep(c,OwnedIndexNeed::HoldOwner);}if(facts.kind==2){c.phase=11;return OwnedIndexStep(c,OwnedIndexNeed::HoldData);}if(facts.kind==1){if(facts.indexed!=0){return OwnedIndexStep(c,OwnedIndexNeed::ArrayValue);}c.phase=18;return OwnedIndexStep(c,OwnedIndexNeed::ViewPlace);}return OwnedIndexStep(c,OwnedIndexNeed::BadArray);}
 if(c.phase==6){c.phase=7;return OwnedIndexStep(c,OwnedIndexNeed::Index);}
 if(c.phase==7){if(facts.present==0){return OwnedIndexStep(c,OwnedIndexNeed::Complete);}c.phase=8;return OwnedIndexStep(c,OwnedIndexNeed::ArrayPlace);}
 if(c.phase==8){c.phase=9;return OwnedIndexStep(c,OwnedIndexNeed::TakeElement);}
 if(c.phase==9){c.phase=10;return OwnedIndexStep(c,OwnedIndexNeed::Release);}
 if(c.phase==11){c.phase=12;return OwnedIndexStep(c,OwnedIndexNeed::DataIndex);}
 if(c.phase==12){if(facts.present==0){return OwnedIndexStep(c,OwnedIndexNeed::Complete);}c.phase=13;return OwnedIndexStep(c,OwnedIndexNeed::DataType);}
 if(c.phase==13){c.phase=14;return OwnedIndexStep(c,facts.owns!=0 ? OwnedIndexNeed::TakeData : OwnedIndexNeed::ReadData);}
 if(c.phase==14){c.phase=15;return OwnedIndexStep(c,OwnedIndexNeed::Storage);}
 if(c.phase==15){if(facts.empty!=0){c.phase=10;return OwnedIndexStep(c,OwnedIndexNeed::Release);}return OwnedIndexStep(c,OwnedIndexNeed::Return);}
 if(c.phase==18){return OwnedIndexStep(c,facts.present!=0 ? OwnedIndexNeed::ReadView : OwnedIndexNeed::Complete);}
 return OwnedIndexStep(c,OwnedIndexNeed::Return);
}
u32 record_properties(u32 flags,u32 uniform,u32 constant) on cpu {u32 result=flags;if(uniform==0){result=result&2;}if(constant==0){result=result&1;}return result;}
extern "C" RecordConstructStep impl_record_construct_step(Cursor cursor,RecordConstructFacts facts) on cpu {
 Cursor c=cursor;
 while(true){
  if(c.phase==0){
   if(c.index<facts.arguments){c.phase=1;return RecordConstructStep(c,RecordConstructNeed::Argument,facts.array!=0?1:(c.index<facts.fields?2:0));}
   c.phase=4;return RecordConstructStep(c,RecordConstructNeed::ReleaseBegin,0);
  }
  if(c.phase==1){if(facts.present==0){return RecordConstructStep(c,RecordConstructNeed::Empty,0);}if(facts.borrows!=0){c.phase=2;return RecordConstructStep(c,RecordConstructNeed::Hold,0);}c.phase=3;return RecordConstructStep(c,RecordConstructNeed::Push,0);}
  if(c.phase==2){c.phase=3;return RecordConstructStep(c,RecordConstructNeed::Push,0);}
  if(c.phase==3){c.index+=1u64;c.phase=0;}
  if(c.phase==4){c.index=0u64;c.phase=5;}
  if(c.phase==5){if(c.index<facts.held){c.phase=6;return RecordConstructStep(c,RecordConstructNeed::Release,0);}c.phase=7;}
  if(c.phase==6){c.index+=1u64;c.phase=5;}
  if(c.phase==7){
   if(facts.owns!=0){return RecordConstructStep(c,RecordConstructNeed::Owned,0);}
   if(facts.variants!=0){return RecordConstructStep(c,RecordConstructNeed::Variant,0);}
   if(facts.enumeration!=0){if(facts.arguments!=1u64){return RecordConstructStep(c,RecordConstructNeed::BadEnum,0);}c.phase=8;return RecordConstructStep(c,RecordConstructNeed::EnumValue,0);}
   if(facts.matrix!=0){return RecordConstructStep(c,RecordConstructNeed::Matrix,0);}
   if(facts.c_function!=0||facts.numeric!=0){return RecordConstructStep(c,RecordConstructNeed::Numeric,0);}
   if(facts.array==0){return RecordConstructStep(c,RecordConstructNeed::Record,0);}
   if(facts.arguments==1u64){c.phase=10;return RecordConstructStep(c,RecordConstructNeed::SameArray,0);}
   return RecordConstructStep(c,RecordConstructNeed::Array,0);
  }
  if(c.phase==8){c.phase=9;return RecordConstructStep(c,facts.same!=0?RecordConstructNeed::EnumReturn:RecordConstructNeed::EnumType,0);}
  if(c.phase==9){return RecordConstructStep(c,RecordConstructNeed::EnumReturn,0);}
  if(c.phase==10){return RecordConstructStep(c,facts.same!=0?RecordConstructNeed::Single:RecordConstructNeed::Array,0);}
 }
}
extern "C" AggregateResult impl_pack_aggregate(AggregateInput input,address context,
    cfn<AggregateField,address,u32,usize,u32,u32> action) on cpu requires nonzero(action) {
    bool record=input.kind==AggregateKind::Record;
    if(record && input.arguments!=input.fields) {
        return AggregateResult(AggregateStatus::BadCount,0);
    }
    u32 flags=3;
    usize index=0u64;
    while(index<input.arguments) {
        AggregateField field=action(context,0,index,u32(input.kind),0);
        if(field.accepted==0) { return AggregateResult(AggregateStatus::BadType,0); }
        flags=record_properties(flags,field.uniform,field.constant);
        if(record) { action(context,1,index,1,flags&2); }
        index+=1u64;
    }
    if(record) { return AggregateResult(AggregateStatus::Value,flags); }
    if(input.arguments!=1u64 && input.arguments!=input.fields) {
        return AggregateResult(AggregateStatus::BadCount,0);
    }
    if(input.empty==0) {
        usize part=0u64;
        while(part<input.fields) {
            let fill=input.arguments==1u64;
            action(context,1,fill ? 0u64 : part,u32(!fill || part+1u64==input.fields),flags&2);
            part+=1u64;
        }
    }
    return AggregateResult(AggregateStatus::Value,input.fields==0u64 && input.empty!=0?3:flags);
}
extern "C" u32 impl_dataset_layout(u64 count,address context,cfn<u32,address,u64> part) on cpu requires nonzero(part) {
 u32 offset=0;u64 index=0u64;while(index<count){offset+=part(context,index);index+=1u64;}return offset;
}
extern "C" DatasetProjection impl_dataset_projection(SignatureNode source,DatasetProjectionUse usage,address context,
    cfn<DatasetStep,address,DatasetProjectionAction,Text,u64,u32> step) on cpu requires nonzero(step) {
 ExprNode expression=binding_node<ExprNode>(source.storage.nodes,source.offset);
 DatasetProjection result=DatasetProjection(usage==DatasetProjectionUse::Field?DatasetProjectionKind::BadRoot:DatasetProjectionKind::Missing,0,0u64,0u64,expression.span);
 Text empty=Text(0,bootstrap.ast_storage::Span(0u64,0u64));
 match(expression.kind){
  ExprKind::Name(name){
   DatasetStep root=step(context,DatasetProjectionAction::Root,name,0u64,usage==DatasetProjectionUse::Reference?1:0);
   result=DatasetProjection(root.kind,root.offset,root.binding,root.fields,expression.span);
   if(result.kind==DatasetProjectionKind::Missing&&usage==DatasetProjectionUse::Field){result.kind=DatasetProjectionKind::BadRoot;}
   return result;
  }
  ExprKind::Member(member){
   result=impl_dataset_projection(SignatureNode(source.storage,member.base.offset),usage,context,step);
   if(result.kind!=DatasetProjectionKind::Found){return result;}
   DatasetStep field=DatasetStep(DatasetProjectionKind::Missing,0,0u64,0u64,SeekName(unsafe_address(0u64),0u64));
   u64 index=0u64;
   if(usage==DatasetProjectionUse::Field){field=step(context,DatasetProjectionAction::Selected,member.field,0u64,0);}
   else{
    while(index<result.fields){
     field=step(context,DatasetProjectionAction::Declared,empty,index,0);
     if(binding_name(source.storage.source,source.storage.text,member.field,field.name.data,field.name.length)){break;}
     field.kind=DatasetProjectionKind::Missing;index+=1u64;
    }
   }
   if(field.kind!=DatasetProjectionKind::Found){result.kind=DatasetProjectionKind::BadField;result.span=expression.span;return result;}
   if(usage!=DatasetProjectionUse::Field){step(context,DatasetProjectionAction::Append,empty,index,usage==DatasetProjectionUse::Reference?1:0);}
   result.offset+=field.offset;result.fields=field.fields;return result;
  }
  ExprKind::Number(unused){}ExprKind::StaticU32(unused){}ExprKind::Bool(unused){}ExprKind::Index(unused){}ExprKind::Call(unused){}ExprKind::Invoke(unused){}ExprKind::Construct(unused){}ExprKind::Specialize(unused){}ExprKind::FunctionRef(unused){}ExprKind::Cooperate(unused){}ExprKind::Target(unused){}ExprKind::Unary(unused){}ExprKind::Binary(unused){}ExprKind::Select(unused){}
 }return result;
}
extern "C" u32 impl_dataset_element_words(u32 base,address components,u64 count,usize stride,usize byte_offset,address output,u32 access,u32 requested) on cpu {
 u64 index=0u64;
 while(index<count){
  u32 word=unsafe_position<u32>(unsafe_address(address_bits(components)+index*u64(stride)+u64(byte_offset)));
  unsafe_position<u32>(unsafe_address(address_bits(output)+index*4u64))=base+word;
  index+=1u64;
 }
 return requested!=0&&(access==2||access==3||access==4)?1:0;
}
