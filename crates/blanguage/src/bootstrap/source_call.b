module bootstrap.source_call;
import bootstrap.ast_storage;
import bootstrap.signatures;

address at(address base,u64 offset) on cpu {return unsafe_address(address_bits(base)+offset);}
CallName classify_name(SignatureNode source, Text name) on cpu {
    u64 length = name.range.end - name.range.start;
    if (length < 2u64 || length > 15u64) { return CallName::Ordinary; }
    address base = name.kind == 0 ? source.storage.source : source.storage.text;
    address bytes = at(base, name.range.start);
    u64 first = 0u64;
    u64 second = 0u64;
    u64 index = 0u64;
    while (index < length) {
        u64 byte = u64(unsafe_position<u8>(at(bytes, index)));
        if (index < 8u64) { first = first | (byte << (index * 8u64)); }
        else { second = second | (byte << ((index - 8u64) * 8u64)); }
        index += 1u64;
    }
    if (length == 2u64) {
        if (first == 27471u64) { return CallName::Ok; }
    }
    if (length == 3u64) {
        if (first == 7500357u64) { return CallName::Err; }
        if (first == 7959156u64) { return CallName::Try; }
        if (first == 7239535u64) { return CallName::Own; }
    }
    if (length == 4u64) {
        if (first == 2003134838u64) { return CallName::View; }
    }
    if (length == 5u64) {
        if (first == 521325933153u64) { return CallName::Array; }
        if (first == 431198467951u64) { return CallName::Owned; }
    }
    if (length == 6u64) {
        if (first == 111576429585778u64) { return CallName::Resize; }
    }
    if (length == 7u64) {
        if (first == 28832903139584371u64) { return CallName::SizeOf; }
        if (first == 32762643529097572u64) { return CallName::Dataset; }
    }
    if (length == 8u64) {
        if (first == 7381223242069535841u64) { return CallName::AlignOf; }
    }
    if (length == 9u64) {
        if (first == 8314054340426424695u64 && second == 107u64) { return CallName::WaitTask; }
        if (first == 8314045544081875316u64 && second == 116u64) { return CallName::TakeLast; }
    }
    if (length == 10u64) {
        if (first == 7022342672717280371u64 && second == 27507u64) { return CallName::StartTask; }
        if (first == 7957413450222956137u64 && second == 29285u64) { return CallName::IntoInner; }
    }
    if (length == 15u64) {
        if (first == 7376726205052186229u64 && second == 31084746153094773u64) { return CallName::UnsafeFunction; }
        if (first == 8097302145431465589u64 && second == 31084746153489263u64) { return CallName::UnsafePosition; }
    }
    return CallName::Ordinary;
}
CallSyntax empty_call_syntax() on cpu {
 return CallSyntax(CallForm::Other,Text(0,Span(0u64,0u64)),Optional<Slice>(0,Slice(0u64,0u64)),Slice(0u64,0u64),ExprRef(0u64),CallName::Ordinary,0);
}
extern "C" CallSyntax inspect(SignatureNode source) on cpu {
 ExprNode expression=unsafe_position<ExprNode>(at(source.storage.nodes,source.offset));
 CallSyntax result=empty_call_syntax();
 match(expression.kind){
  ExprKind::Call(value){result.form=CallForm::Named;result.name=value.name;result.arguments=value.arguments;}
  ExprKind::Specialize(value){result.form=CallForm::Explicit;result.name=value.name;result.types=Optional<Slice>(1,value.types);result.arguments=value.arguments;}
  ExprKind::Invoke(value){result.form=CallForm::Indirect;result.arguments=value.arguments;result.callee=value.callee;}
  ExprKind::Number(unused){}
  ExprKind::StaticU32(unused){}
  ExprKind::Bool(unused){}
  ExprKind::Name(unused){}
  ExprKind::Member(unused){}
  ExprKind::Index(unused){}
  ExprKind::Construct(unused){}
  ExprKind::FunctionRef(unused){}
  ExprKind::Cooperate(unused){}
  ExprKind::Target(unused){}
  ExprKind::Unary(unused){}
  ExprKind::Binary(unused){}
  ExprKind::Select(unused){result.selection=1;}
 }
 if(result.form==CallForm::Named||result.form==CallForm::Explicit){result.name_class=classify_name(source,result.name);}
 return result;
}


SpecializedNeed specialized_operation(inout SourceCallCursor cursor,CallSyntax syntax,BoundArguments arguments,CallFacts facts,CallHost host) on cpu
 requires nonzero(host.is_type) {
 if(cursor.phase==0){cursor.phase=1;return SpecializedNeed::Bind;}
 if(cursor.phase==1||cursor.phase==11||cursor.phase==12){
  bool prepared=cursor.phase!=1;bool resolved=cursor.phase==12;
  if(syntax.name_class==CallName::UnsafeFunction){return SpecializedNeed::UnsafeFunction;}
  if(syntax.name_class==CallName::UnsafePosition){cursor.phase=2;return SpecializedNeed::UnsafePosition;}
  if(syntax.name_class==CallName::View){return SpecializedNeed::View;}
  if(resolved){
   if(syntax.name_class==CallName::Ok||syntax.name_class==CallName::Err){cursor.phase=8;return SpecializedNeed::Result;}
   if(facts.present!=0){cursor.phase=8;return SpecializedNeed::Record;}
   cursor.phase=13;
  }else{cursor.phase=3;if(!prepared){return SpecializedNeed::VariantType;}}
 }
 if(cursor.phase==2){return facts.present!=0 ? SpecializedNeed::ReadPosition : SpecializedNeed::Empty;}
 if(cursor.phase==3){
  if(facts.present!=0){return facts.owned!=0 ? SpecializedNeed::VariantOwned : SpecializedNeed::VariantValue;}
  if(syntax.name_class==CallName::Ok||syntax.name_class==CallName::Err){cursor.phase=8;return SpecializedNeed::Result;}
  if(syntax.name_class==CallName::Array||syntax.name_class==CallName::Owned){cursor.phase=8;return SpecializedNeed::Record;}
  cursor.phase=4;return SpecializedNeed::RecordName;
 }
 if(cursor.phase==4){
  if(facts.present!=0){cursor.phase=8;return SpecializedNeed::Record;}
  cursor.phase=5;return SpecializedNeed::FunctionName;
 }
 if(cursor.phase==5||cursor.phase==13){
  if(cursor.phase==5&&facts.present!=0){cursor.phase=6;return SpecializedNeed::Arguments;}
  if(syntax.name_class==CallName::SizeOf||syntax.name_class==CallName::AlignOf){
   if(arguments.count!=1u64||syntax.arguments.count!=0u64||host.is_type(arguments.data,0u64)==0){return SpecializedNeed::InvalidLayout;}
   cursor.phase=10;return SpecializedNeed::LayoutType;
  }
  return SpecializedNeed::Unknown;
 }
 if(cursor.phase==6){
  if(facts.present==0){cursor.phase=9;return SpecializedNeed::Flow;}
  cursor.phase=7;return SpecializedNeed::Instance;
 }
 if(cursor.phase==7){cursor.phase=8;return SpecializedNeed::Invoke;}
 if(cursor.phase==8){cursor.phase=9;return SpecializedNeed::Flow;}
 if(cursor.phase==10){cursor.phase=8;return syntax.name_class==CallName::SizeOf ? SpecializedNeed::LayoutSize : SpecializedNeed::LayoutAlign;}
 return facts.continuing!=0 ? SpecializedNeed::Value : SpecializedNeed::Empty;
}

SourceCallCursor expected_start(CallSyntax syntax) on cpu {
 SourceCallCursor cursor=SourceCallCursor(4);
 if(syntax.form==CallForm::Explicit){cursor.phase=0;return cursor;}
 if(syntax.form==CallForm::Named){cursor.phase=1;return cursor;}
 if(syntax.selection!=0){cursor.phase=5;}
 return cursor;
}
extern "C" ExpectedNeed advance_expected(inout SourceCallCursor cursor,CallSyntax syntax,ExpectedFacts facts) on cpu {
 if(cursor.phase==0){cursor=expected_start(syntax);}
 if(cursor.phase==0){cursor.phase=1;return ExpectedNeed::Bind;}
 if(cursor.phase==1){cursor.phase=2;return ExpectedNeed::VariantType;}
 if(cursor.phase==2){
  if(facts.present!=0){return facts.owned!=0 ? ExpectedNeed::VariantOwned : ExpectedNeed::VariantValue;}
  if(syntax.form==CallForm::Named&&(syntax.name_class==CallName::Ok||syntax.name_class==CallName::Err)){
   if(facts.result==0){return ExpectedNeed::MissingResult;}
   return syntax.name_class==CallName::Ok ? ExpectedNeed::ResultOk : ExpectedNeed::ResultErr;
  }
  if(syntax.form==CallForm::Explicit){cursor.phase=11;return ExpectedNeed::Specialized;}
  cursor.phase=30;return ExpectedNeed::Named;
 }
 return cursor.phase==5 ? ExpectedNeed::Selection : ExpectedNeed::Expression;
}


ReturnedNeed returned_record(inout SourceCallCursor cursor,CallSyntax syntax) on cpu {
 if(syntax.name_class==CallName::Array||syntax.name_class==CallName::Owned){cursor.phase=14;return ReturnedNeed::RecordType;}
 cursor.phase=13;return ReturnedNeed::RecordName;
}
ReturnedNeed returned_operation(inout SourceCallCursor cursor,CallSyntax syntax,ReturnedFacts facts) on cpu {
 if(cursor.phase==0||cursor.phase==30){
  bool prepared=cursor.phase==30;
  if(syntax.form==CallForm::Other){return ReturnedNeed::Other;}
  if(syntax.form==CallForm::Indirect){return ReturnedNeed::Indirect;}
  if(syntax.form==CallForm::Explicit){cursor.phase=5;return ReturnedNeed::Bind;}
  if(syntax.name_class==CallName::StartTask||syntax.name_class==CallName::WaitTask){return ReturnedNeed::Task;}
  cursor.phase=prepared ? 31 : 1;return ReturnedNeed::TypeCall;
 }
 if(cursor.phase==1||cursor.phase==31){
  if(facts.kind==1){return ReturnedNeed::AliasBuiltin;}
  if(facts.kind==2){cursor.phase=40;return ReturnedNeed::AliasType;}
  cursor.phase=cursor.phase==31 ? 32 : 2;return ReturnedNeed::Environment;
 }
 if(cursor.phase==40){
  if(facts.kind!=0){return ReturnedNeed::TaskType;}
  return facts.present!=0 ? ReturnedNeed::OwnedRecord : ReturnedNeed::RecordValue;
 }
 if(cursor.phase==2||cursor.phase==32){
  if(facts.present!=0){return ReturnedNeed::LocalFunction;}
  bool prepared=cursor.phase==32;cursor.phase=6;
  if(!prepared){return ReturnedNeed::VariantType;}
 }
 if(cursor.phase==5){cursor.phase=6;return ReturnedNeed::VariantType;}
 if(cursor.phase==6){
  // A prepared named entry reaches here after an absent constructor decision.
  if(facts.present!=0){return facts.kind!=0 ? ReturnedNeed::VariantOwned : ReturnedNeed::VariantValue;}
  if(syntax.form==CallForm::Explicit){
   if(syntax.name_class==CallName::Dataset){return ReturnedNeed::Dataset;}
   if(syntax.name_class==CallName::Ok||syntax.name_class==CallName::Err){cursor.phase=10;return ReturnedNeed::ResultType;}
  }else{
   if((syntax.name_class==CallName::Ok||syntax.name_class==CallName::Err)&&facts.expected!=0){cursor.phase=7;return ReturnedNeed::ExpectedOwns;}
   if(syntax.name_class==CallName::Try){return ReturnedNeed::Propagate;}
  }
  return returned_record(cursor,syntax);
 }
 if(cursor.phase==7){
  if(facts.present!=0){return ReturnedNeed::ExpectedOwnedResult;}
  return returned_record(cursor,syntax);
 }
 if(cursor.phase==10){
  if(facts.present!=0){return ReturnedNeed::OwnedResult;}
  return returned_record(cursor,syntax);
 }
 if(cursor.phase==13){
  if(facts.present!=0){cursor.phase=14;return ReturnedNeed::RecordType;}
  cursor.phase=16;return ReturnedNeed::FunctionName;
 }
 if(cursor.phase==14){
  if(facts.present!=0){return ReturnedNeed::OwnedRecord;}
  cursor.phase=16;return ReturnedNeed::FunctionName;
 }
 if(cursor.phase==16){
  if(facts.kind==1){cursor.phase=17;return ReturnedNeed::Arguments;}
  if(facts.kind==2){return ReturnedNeed::Ambiguous;}
  cursor.phase=20;
 }
 if(cursor.phase==17){
  if(facts.present==0){return ReturnedNeed::Empty;}
  cursor.phase=18;return ReturnedNeed::Instance;
 }
 if(cursor.phase==18){return ReturnedNeed::Invoke;}
 if(syntax.form==CallForm::Explicit){cursor.phase=12;return ReturnedNeed::Specialized;}
 if(syntax.name_class==CallName::Ok||syntax.name_class==CallName::Err){return facts.expected==2 ? ReturnedNeed::ExpectedResult : ReturnedNeed::MissingResult;}
 if(syntax.name_class==CallName::Resize){return ReturnedNeed::Resize;}
 if(syntax.name_class==CallName::TakeLast){return ReturnedNeed::TakeLast;}
 if(syntax.name_class==CallName::Own){return ReturnedNeed::Own;}
 if(syntax.name_class==CallName::IntoInner){return ReturnedNeed::IntoInner;}
 return ReturnedNeed::Builtin;
}

extern "C" SpecializedNeed advance_specialized(
    inout SourceCallCursor cursor, CallSyntax syntax, BoundArguments arguments, inout CallFacts facts,
    CallHost host, address context, cfn<void,address,SpecializedNeed,inout<CallFacts>> apply)
    on cpu requires nonzero(host.is_type) requires nonzero(apply) {
    while (true) {
        SpecializedNeed operation = specialized_operation(cursor,syntax,arguments,facts,host);
        if (operation==SpecializedNeed::RecordName || operation==SpecializedNeed::FunctionName ||
            operation==SpecializedNeed::LayoutSize || operation==SpecializedNeed::LayoutAlign || operation==SpecializedNeed::Flow) {
            apply(context,operation,facts);
        } else { return operation; }
    }
}

extern "C" ReturnedNeed advance_returned(
    inout SourceCallCursor cursor, CallSyntax syntax, inout ReturnedFacts facts,
    address context, cfn<void,address,ReturnedNeed,inout<ReturnedFacts>> apply)
    on cpu requires nonzero(apply) {
    while (true) {
        ReturnedNeed operation = returned_operation(cursor,syntax,facts);
        if (operation==ReturnedNeed::TypeCall || operation==ReturnedNeed::Environment || operation==ReturnedNeed::ExpectedOwns ||
            operation==ReturnedNeed::RecordName || operation==ReturnedNeed::FunctionName) {
            apply(context,operation,facts);
        } else { return operation; }
    }
}

extern "C" TargetStart target_start(SignatureNode source,u32 entry,u32 target) on cpu {
    if(entry==0){return TargetStart(TargetStartNeed::InvalidEntry,empty_call_syntax());}
    CallSyntax syntax=inspect(source);
    if(syntax.form!=CallForm::Named&&syntax.form!=CallForm::Explicit){
        return TargetStart(TargetStartNeed::InvalidSyntax,syntax);
    }
    // The target discriminant comes from the sealed source ABI (Compute=0, Cpu=1, Gpu=2).
    return TargetStart(target==1 ? TargetStartNeed::Cpu : TargetStartNeed::Resolve,syntax);
}

extern "C" TargetNeed advance_target(inout SourceCallCursor cursor, CallSyntax syntax, u32 present,
    address context,cfn<TargetDeclaration,address> resolve) on cpu requires nonzero(resolve) {
    if(cursor.phase==0){
        TargetDeclaration declaration=resolve(context);
        if(declaration==TargetDeclaration::Missing){return TargetNeed::Unknown;}
        if(declaration!=TargetDeclaration::Domain){return TargetNeed::InvalidDomain;}
        cursor.phase=1;
        return TargetNeed::Arguments;
    }
    if(cursor.phase==1){
        if(present==0){return TargetNeed::Empty;}
        cursor.phase=2;
        if(syntax.types.present!=0){return TargetNeed::Explicit;}
    }
    if(cursor.phase==2){
        cursor.phase=3;
        return TargetNeed::Specialize;
    }
    return TargetNeed::Execute;
}
