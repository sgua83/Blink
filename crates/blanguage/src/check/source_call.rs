//! Source call control borrows the same sealed syntax and actual bound results.
//! B runs synchronous selection; original World children run only after native
//! selection returns, with the original typed products held by this future.
use super::*;
use crate::syntax::wire;
use std::ptr;
#[derive(Clone,Copy)]
#[repr(u32)]
enum CallForm{Other,Named,Explicit,Indirect}
#[allow(dead_code)]
#[derive(Clone,Copy)]
#[repr(u32)]
enum CallName{Ordinary,UnsafeFunction,UnsafePosition,View,Ok,Err,Array,Owned,SizeOf,AlignOf,Dataset,StartTask,WaitTask,Try,Resize,TakeLast,Own,IntoInner}
#[derive(Clone, Copy)]
#[repr(C)]
struct CallSyntax{form:CallForm,name:wire::Text,types:wire::Optional<wire::Slice>,arguments:wire::Slice,callee:wire::ExprRef,name_class:CallName,selection:u32}
#[derive(Default)]
#[repr(C)]
struct SourceCallCursor{phase:u32}
struct Call{syntax:CallSyntax,cursor:SourceCallCursor}
#[repr(C)]
struct BoundArguments{data:*const GenericArgument,count:u64}
#[repr(C)]
struct CallFacts{present:u32,continuing:u32,owned:u32}
#[repr(C)]
struct CallHost{is_type:unsafe extern "C" fn(*const GenericArgument,u64)->u32}
#[repr(u32)]
enum SpecializedNeed{Bind,UnsafeFunction,UnsafePosition,ReadPosition,View,VariantType,VariantValue,Result,RecordName,Record,FunctionName,Arguments,Instance,Invoke,LayoutType,LayoutSize,LayoutAlign,InvalidLayout,Unknown,Flow,Value,Empty,VariantOwned}
unsafe extern "C"{
 #[link_name="bootstrap.source_call::inspect"]
 fn b_inspect(source:wire::SignatureNode)->CallSyntax;
 #[link_name="bootstrap.source_call::advance_specialized"]
 fn b_advance_specialized(cursor:&mut SourceCallCursor,syntax:CallSyntax,arguments:BoundArguments,facts:&mut CallFacts,
  host:CallHost,context:*mut std::ffi::c_void,apply:unsafe extern "C" fn(*mut std::ffi::c_void,SpecializedNeed,&mut CallFacts))->SpecializedNeed;
}
unsafe extern "C" fn is_type(arguments:*const GenericArgument,index:u64)->u32{
 u32::from(matches!(unsafe{&*arguments.add(index as usize)},GenericArgument::Type(_)))
}
unsafe fn type_argument(argument:&GenericArgument)->&TypeName{
 match argument{GenericArgument::Type(ty)=>ty,_=>unsafe{std::hint::unreachable_unchecked()}}
}
unsafe extern "C" fn specialized_action<F>(context:*mut std::ffi::c_void,need:SpecializedNeed,facts:&mut CallFacts)
where F:FnMut(SpecializedNeed,&mut CallFacts){
 let apply=unsafe{&mut *context.cast::<F>()};
 apply(need,facts);
}
fn advance_specialized<F>(cursor:&mut Call,bound:BoundArguments,facts:&mut CallFacts,mut apply:F)->SpecializedNeed
where F:FnMut(SpecializedNeed,&mut CallFacts){
 unsafe{b_advance_specialized(&mut cursor.cursor,cursor.syntax,bound,facts,CallHost{is_type},std::ptr::from_mut(&mut apply).cast(),specialized_action::<F>)}
}
pub(super) async fn specialized(builder:&mut Builder<'_>,expression:&Expr)->Result<Option<Value>>{
 let source=expression.signature_node();
 let cursor=Call{syntax:unsafe{b_inspect(source)},cursor:SourceCallCursor::default()};
 specialized_with(builder,expression,cursor,None,None).await
}
async fn specialized_with(builder:&mut Builder<'_>,expression:&Expr,mut cursor:Call,
 mut explicit:Option<TypeName>,mut prepared:Option<Ty>)->Result<Option<Value>>{
 let world=builder.world;
 let name=expression.source_view().text(cursor.syntax.name);
 let args=expression.list::<wire::ExprNode>(cursor.syntax.arguments);
 let mut variant:Option<(Ty,usize)>=None;let mut place:Option<Place>=None;
 let mut key:Option<String>=None;let mut arguments:Option<Vec<cooperative::Argument>>=None;
 let mut instance=None;let mut ty:Option<Ty>=None;let mut value:Option<Value>=None;
 let mut facts=CallFacts{present:u32::from(prepared.is_some()),continuing:0,owned:0};
 loop{
  let bound=explicit.as_ref().map_or(BoundArguments{data:ptr::null(),count:0},|value|
   BoundArguments{data:value.arguments.as_ptr(),count:value.arguments.len()as u64});
  let need=advance_specialized(&mut cursor,bound,&mut facts,|need,facts|match need{
   SpecializedNeed::RecordName=>{facts.present=u32::from(!world.resolve(name,builder.scope.module(),builder.scope.imports(),false).is_missing());}
   SpecializedNeed::FunctionName=>{
    key=world.resolve(name,builder.scope.module(),builder.scope.imports(),true).unique();
    facts.present=u32::from(key.is_some());
   }
   SpecializedNeed::LayoutSize=>{value=Some(builder.constant(Scalar::U64,Bits::from(unsafe{ty.as_ref().unwrap_unchecked()}.size)));}
   SpecializedNeed::LayoutAlign=>{value=Some(builder.constant(Scalar::U64,Bits::from(unsafe{ty.as_ref().unwrap_unchecked()}.align)));}
   SpecializedNeed::Flow=>{facts.continuing=u32::from(builder.flow.continues());}
   _=>unsafe{std::hint::unreachable_unchecked()},
  });
  match need{
   SpecializedNeed::Bind=>{
    let source=expression.list::<wire::ArgumentNode>(cursor.syntax.types.value);
    let mut bound=TypeName::named(name);
    bound.arguments=unsafe{world.call(builder.scope.bindings().arguments(world,&source,
     (builder.scope.source(),builder.scope.module(),builder.scope.imports()),expression.span())).await}?;
    explicit=Some(bound);
   }
   SpecializedNeed::UnsafeFunction=>return unsafe{world.call(builder.function_from_address(
    explicit.as_ref().unwrap_unchecked().arguments.as_slice(),args.len(),expression.span(),args.first().map(|arg|arg.span()).unwrap_or(expression.span()),
    async |builder|unsafe{builder.world.call(builder.expr(&args.at(0))).await})).await},
   SpecializedNeed::UnsafePosition=>{
    place=unsafe{world.call(builder.external_position(explicit.as_ref().unwrap_unchecked().arguments.as_slice(),&args,expression.span())).await}?;
    facts.present=u32::from(place.is_some());
   }
   SpecializedNeed::ReadPosition=>return unsafe{world.call(builder.read_place(place.as_ref().unwrap_unchecked(),expression.span(),None)).await}.map(Some),
   SpecializedNeed::View=>return unsafe{world.call(builder.create_application_view(explicit.as_ref().unwrap_unchecked().arguments.as_slice(),&args,expression.span())).await},
   SpecializedNeed::VariantType=>{
    variant=unsafe{world.call(builder.variant_constructor_type_with(name,None,expression.span(),|parent|explicit.take().map(|mut syntax|{syntax.name=parent.into();syntax}))).await}?;
    facts.present=u32::from(variant.is_some());facts.owned=u32::from(variant.as_ref().is_some_and(|(ty,_)|ty.owns_resources()));
   }
   need @ (SpecializedNeed::VariantValue|SpecializedNeed::VariantOwned)=>{
    let(ty,index)=unsafe{variant.take().unwrap_unchecked()};
    let returned=unsafe{world.call(builder.prepared_variant_returned(expression,ty,index,&args,matches!(need,SpecializedNeed::VariantOwned))).await}?;
    return builder.ordinary_return(returned,expression.span());
   }
   SpecializedNeed::Result=>{
    let actual=if let Some(ty)=prepared.take(){ty}else{
     let mut syntax=unsafe{explicit.take().unwrap_unchecked()};syntax.name="result".into();
     unsafe{world.call(world.ty(&syntax,builder.scope.source(),expression.span(),builder.scope.module(),builder.scope.imports())).await}?
    };
    value=unsafe{world.call(builder.value_variant_constructor(actual,usize::from(matches!(cursor.syntax.name_class,CallName::Err)),&args,expression.span())).await}?;
   }
   SpecializedNeed::Record=>{
    let actual=if let Some(ty)=prepared.take(){ty}else{
     let syntax=unsafe{explicit.take().unwrap_unchecked()};
     unsafe{world.call(world.ty(&syntax,builder.scope.source(),expression.span(),builder.scope.module(),builder.scope.imports())).await}?
    };
    value=unsafe{world.call(builder.record_values(actual,args.len(),expression.span(),async |builder,index,expected|
     unsafe{builder.world.call(builder.expr_expected(&args.at(index),expected)).await})).await}?;
   }
   SpecializedNeed::Arguments=>{
    arguments=unsafe{world.call(builder.function_arguments(key.as_ref().unwrap_unchecked(),&args,expression.span())).await}?;
    facts.present=u32::from(arguments.is_some());
   }
   SpecializedNeed::Instance=>{
    instance=Some(unsafe{world.call(builder.specialized_arguments(key.take().unwrap_unchecked(),
     arguments.as_ref().unwrap_unchecked(),Some(explicit.as_ref().unwrap_unchecked().arguments.as_slice()),expression.span())).await}?);
    // Instance owns its final bindings; the original borrowed explicit input
    // has no consumer after this same specialization completes.
    explicit.take();
   }
   SpecializedNeed::Invoke=>{
    value=unsafe{world.call(builder.invoke_instance(instance.take().unwrap_unchecked(),
     arguments.take().unwrap_unchecked(),expression.span(),Some(&args))).await}?;
   }
   SpecializedNeed::LayoutType=>{
    let syntax=unsafe{type_argument(explicit.as_ref().unwrap_unchecked().arguments.first().unwrap_unchecked())};
    ty=Some(unsafe{world.call(builder.expected_storage(syntax,expression.span())).await}?);
   }
   SpecializedNeed::InvalidLayout=>return builder.fail(expression.span(),"B153",format!("{name}<T>()需要一个明确类型且不接收值实参")),
   SpecializedNeed::Unknown=>return Err(Diagnostic{source:builder.scope.source().clone(),span:expression.span(),code:"B158",message:format!("未知或未导出的泛型函数 {name}")}),
   SpecializedNeed::Value=>return builder.value_result(value.take(),expression.span()).map(Some),
   SpecializedNeed::Empty=>return Ok(None),
   SpecializedNeed::RecordName|SpecializedNeed::FunctionName|SpecializedNeed::LayoutSize|SpecializedNeed::LayoutAlign|SpecializedNeed::Flow=>unsafe{std::hint::unreachable_unchecked()},
  }
 }
}

#[repr(C)]
struct ExpectedFacts{present:u32,result:u32,owned:u32}
#[repr(u32)]
enum ExpectedNeed{Bind,VariantType,VariantValue,ResultOk,ResultErr,MissingResult,Specialized,Expression,Selection,VariantOwned,Named}
unsafe extern "C"{
 #[link_name="bootstrap.source_call::advance_expected"]
 fn b_advance_expected(cursor:&mut SourceCallCursor,syntax:CallSyntax,facts:ExpectedFacts)->ExpectedNeed;
}
pub(super) async fn expected(builder:&mut Builder<'_>,expression:&Expr,expected:Option<&Ty>)->Result<Option<Value>>{
 let world=builder.world;let source=expression.signature_node();let syntax=unsafe{b_inspect(source)};
 let mut cursor=Call{syntax,cursor:SourceCallCursor::default()};
 let mut explicit:Option<TypeName>=None;
 let mut constructor:Option<(Ty,usize)>=None;
 let mut facts=ExpectedFacts{present:0,result:u32::from(expected.is_some_and(|ty|ty.result)),owned:0};
 loop{
  match unsafe{b_advance_expected(&mut cursor.cursor,cursor.syntax,ExpectedFacts{..facts})}{
   ExpectedNeed::Bind=>{
    let source=expression.list::<wire::ArgumentNode>(cursor.syntax.types.value);
    let mut bound=TypeName::named(expression.source_view().text(cursor.syntax.name));
    bound.arguments=unsafe{world.call(builder.scope.bindings().arguments(world,&source,
     (builder.scope.source(),builder.scope.module(),builder.scope.imports()),expression.span())).await}?;
    explicit=Some(bound);
   }
   ExpectedNeed::VariantType=>{
    let name=expression.source_view().text(cursor.syntax.name);
    constructor=unsafe{world.call(builder.variant_constructor_type_with(name,expected,expression.span(),|parent|explicit.take().map(|mut syntax|{syntax.name=parent.into();syntax}))).await}?;
    facts.present=u32::from(constructor.is_some());facts.owned=u32::from(constructor.as_ref().is_some_and(|(ty,_)|ty.owns_resources()));
   }
   need @ (ExpectedNeed::VariantValue|ExpectedNeed::VariantOwned)=>{
    let args=expression.list::<wire::ExprNode>(cursor.syntax.arguments);
    let(ty,index)=unsafe{constructor.take().unwrap_unchecked()};
    let value=unsafe{world.call(builder.prepared_variant_returned(expression,ty,index,&args,matches!(need,ExpectedNeed::VariantOwned))).await}?;
    return builder.ordinary_return(value,expression.span());
   }
   need @ (ExpectedNeed::ResultOk|ExpectedNeed::ResultErr)=>{
    let args=expression.list::<wire::ExprNode>(cursor.syntax.arguments);
    return unsafe{world.call(builder.value_variant_constructor(expected.unwrap_unchecked().clone(),
     usize::from(!matches!(need,ExpectedNeed::ResultOk)),&args,expression.span())).await};
   }
   ExpectedNeed::MissingResult=>return builder.fail(expression.span(),"B269",
    "Ok／Err 需要已声明的 result<T,E> 上下文，或显式给出两个类型实参"),
   ExpectedNeed::Specialized=>{
    // This same B cursor already owns the completed binding and absent
    // constructor decision. Enter the original value SourceSite exactly once.
    let mut value=unsafe{world.call(builder.at_source(expression.span(),SourceSyntax::Expression,async |builder|{
     builder.view_uses.before(expression.span());
     specialized_with(builder,expression,cursor,explicit,None).await
    })).await}?;
    if let Some(value)=&mut value{builder.bound_value(value);}
    return Ok(value);
   }
   ExpectedNeed::Named=>return named_value_scoped(builder,expression,cursor).await,
   ExpectedNeed::Expression=>return unsafe{world.call(builder.expr(expression)).await},
   ExpectedNeed::Selection=>{
    let ExprKind::Select(condition,yes,no)=expression.kind()else{unsafe{std::hint::unreachable_unchecked()}};
    return unsafe{world.call(builder.selection_expected(&condition,&yes,&no,expression.span(),expected)).await};
   }
  }
 }
}


#[repr(C)]
struct ReturnedFacts{present:u32,kind:u32,expected:u32}
#[repr(u32)]
enum ReturnedNeed{Other,Task,TypeCall,AliasBuiltin,AliasType,Environment,Indirect,LocalFunction,Bind,VariantType,VariantValue,Dataset,ExpectedOwns,ExpectedOwnedResult,ResultType,OwnedResult,RecordName,RecordType,OwnedRecord,FunctionName,Arguments,Instance,Invoke,Ambiguous,Empty,Specialized,ExpectedResult,MissingResult,Resize,TakeLast,Own,IntoInner,Builtin,Propagate,VariantOwned,TaskType,RecordValue}
unsafe extern "C"{
 #[link_name="bootstrap.source_call::advance_returned"]
 fn b_advance_returned(cursor:&mut SourceCallCursor,syntax:CallSyntax,facts:&mut ReturnedFacts,context:*mut std::ffi::c_void,
  apply:unsafe extern "C" fn(*mut std::ffi::c_void,ReturnedNeed,&mut ReturnedFacts))->ReturnedNeed;
}
unsafe extern "C" fn returned_action<F>(context:*mut std::ffi::c_void,need:ReturnedNeed,facts:&mut ReturnedFacts)
where F:FnMut(ReturnedNeed,&mut ReturnedFacts){
 let apply=unsafe{&mut *context.cast::<F>()};
 apply(need,facts);
}
fn advance_returned<F>(cursor:&mut Call,facts:&mut ReturnedFacts,mut apply:F)->ReturnedNeed
where F:FnMut(ReturnedNeed,&mut ReturnedFacts){
 unsafe{b_advance_returned(&mut cursor.cursor,cursor.syntax,facts,std::ptr::from_mut(&mut apply).cast(),returned_action::<F>)}
}
pub(super) async fn returned(builder:&mut Builder<'_>,expression:&Expr,expected:Option<&Ty>)->Result<Option<returns::Returned>>{
 let source=expression.signature_node();
 let call=Call{syntax:unsafe{b_inspect(source)},cursor:SourceCallCursor::default()};
 returned_with(builder,expression,expected,call).await
}
async fn returned_with(builder:&mut Builder<'_>,expression:&Expr,expected:Option<&Ty>,mut call:Call)->Result<Option<returns::Returned>>{
 use returns::Returned;
 let world=builder.world;
 // The original instance owns a possible alias throughout this synchronous call.
 let bindings=builder.scope.bindings().clone();
 let mut alias=None;
 let mut explicit:Option<TypeName>=None;
 let mut constructor=None;let mut result_ty:Option<Ty>=None;let mut record_ty:Option<Ty>=None;
 let mut key=None;let mut arguments=None;let mut instance=None;
 let name=if matches!(call.syntax.form,CallForm::Named|CallForm::Explicit){expression.source_view().text(call.syntax.name)}else{""};
 let mut facts=ReturnedFacts{present:0,kind:0,expected:expected.map_or(0,|ty|if ty.result{2}else{1})};
 loop{
  let need=advance_returned(&mut call,&mut facts,|need,facts|match need{
   ReturnedNeed::TypeCall=>{
    alias=bindings.type_call(name);
    facts.kind=match alias{None=>0,Some(crate::generics::TypeCall::Builtin(_))=>1,Some(crate::generics::TypeCall::Construct(_))=>2};
   }
   ReturnedNeed::Environment=>facts.present=u32::from(builder.env.contains_key(name)),
   ReturnedNeed::ExpectedOwns=>facts.present=u32::from(unsafe{expected.unwrap_unchecked()}.owns_resources()),
   ReturnedNeed::RecordName=>facts.present=u32::from(!world.resolve(name,builder.scope.module(),builder.scope.imports(),false).is_missing()),
   ReturnedNeed::FunctionName=>{
    use crate::frontend::NameResolution;
    facts.kind=match world.resolve(name,builder.scope.module(),builder.scope.imports(),true){
     NameResolution::Unique(value)=>{key=Some(value);1},NameResolution::Ambiguous=>2,NameResolution::Missing=>0};
   }
   _=>unsafe{std::hint::unreachable_unchecked()},
  });
  if matches!(need,ReturnedNeed::Other){
   return unsafe{world.call(builder.evaluate_returned_other(expression,expected)).await};
  }
  // Only call forms expose these offsets; no name/argument view is made for Other.
  let args=expression.list::<wire::ExprNode>(call.syntax.arguments);
  match need{
   ReturnedNeed::Other|ReturnedNeed::TypeCall|ReturnedNeed::Environment|ReturnedNeed::ExpectedOwns|ReturnedNeed::RecordName|ReturnedNeed::FunctionName=>unsafe{std::hint::unreachable_unchecked()},
   ReturnedNeed::Task=>return unsafe{world.call(builder.task_call(name,&args,expression.span())).await},
   ReturnedNeed::AliasBuiltin=>{
    let Some(crate::generics::TypeCall::Builtin(name))=alias else{unsafe{std::hint::unreachable_unchecked()}};
    return unsafe{world.call(builder.builtin_call(name,&args,expression.span(),None)).await}.map(|value|value.map(Returned::value));
   }
   ReturnedNeed::AliasType=>{
    let Some(crate::generics::TypeCall::Construct(syntax))=alias else{unsafe{std::hint::unreachable_unchecked()}};
    let ty=unsafe{world.call(builder.expected_storage(syntax,expression.span())).await}?;
    facts.kind=u32::from(ty.task_result().is_some());facts.present=u32::from(ty.owns_resources());record_ty=Some(ty);
   }
   ReturnedNeed::TaskType=>return builder.fail(expression.span(),"B224","任务只能从start_task取得"),
   ReturnedNeed::RecordValue=>return unsafe{world.call(builder.record_values(record_ty.take().unwrap_unchecked(),args.len(),expression.span(),
    async |builder,index,expected|unsafe{builder.world.call(builder.expr_expected(&args.at(index),expected)).await})).await}.map(|value|value.map(Returned::value)),
   ReturnedNeed::Indirect=>{
    let callee=expression.child::<wire::ExprNode>(call.syntax.callee.offset);
    return unsafe{world.call(builder.function_value_call(callee.span(),&args,expression.span(),async |builder|
     unsafe{builder.world.call(builder.expr(&callee)).await})).await};
   }
   ReturnedNeed::LocalFunction=>return unsafe{world.call(builder.function_value_call(expression.span(),&args,expression.span(),async |builder|{
    let mut value=unsafe{builder.world.call(builder.name_expr(name,expression.span())).await}?;
    builder.bound_value(&mut value);Ok(Some(value))
   })).await},
   ReturnedNeed::Bind=>{
    let mut bound=TypeName::named(name);
    let source=expression.list::<wire::ArgumentNode>(call.syntax.types.value);
    bound.arguments=unsafe{world.call(builder.scope.bindings().arguments(world,&source,
     (builder.scope.source(),builder.scope.module(),builder.scope.imports()),expression.span())).await}?;
    explicit=Some(bound);
   }
   ReturnedNeed::VariantType=>{
    constructor=unsafe{world.call(builder.variant_constructor_type_with(name,expected,expression.span(),|parent|explicit.take().map(|mut syntax|{syntax.name=parent.into();syntax}))).await}?;
    facts.present=u32::from(constructor.is_some());facts.kind=u32::from(constructor.as_ref().is_some_and(|(ty,_)|ty.owns_resources()));
   }
   need @ (ReturnedNeed::VariantValue|ReturnedNeed::VariantOwned)=>{
    let(ty,index)=unsafe{constructor.take().unwrap_unchecked()};
    return if matches!(need,ReturnedNeed::VariantOwned){
     unsafe{world.call(builder.make_owned_variant(ty,index,&args,expression.span())).await}.map(|value|value.map(Returned::OwnedValue))
    }else{unsafe{world.call(builder.value_variant_constructor(ty,index,&args,expression.span())).await}.map(|value|value.map(Returned::value))};
   }
   ReturnedNeed::Dataset=>return unsafe{world.call(builder.create_application_dataset(expression,
    explicit.as_ref().unwrap_unchecked().arguments.as_slice(),&args,expression.span())).await}.map(|value|value.map(Returned::Dataset)),
   ReturnedNeed::ExpectedOwnedResult=>return unsafe{world.call(builder.make_owned_variant(expected.unwrap_unchecked().clone(),usize::from(matches!(call.syntax.name_class,CallName::Err)),&args,expression.span())).await}.map(|value|value.map(Returned::OwnedValue)),
   ReturnedNeed::ResultType=>{
    let syntax=unsafe{explicit.as_mut().unwrap_unchecked()};syntax.name="result".into();
    let ty=unsafe{world.call(builder.expected_storage(syntax,expression.span())).await}?;
    facts.present=u32::from(ty.owns_resources());result_ty=Some(ty);
   }
   ReturnedNeed::OwnedResult=>return unsafe{world.call(builder.make_owned_variant(
    result_ty.take().unwrap_unchecked(),usize::from(matches!(call.syntax.name_class,CallName::Err)),&args,expression.span())).await}.map(|value|value.map(Returned::OwnedValue)),
   ReturnedNeed::RecordType=>{
    let syntax=explicit.get_or_insert_with(||TypeName::named(name));syntax.name=name.into();
    let ty=unsafe{world.call(builder.expected_storage(syntax,expression.span())).await}?;
    facts.present=u32::from(ty.owns_resources());record_ty=Some(ty);
   }
   ReturnedNeed::OwnedRecord=>return unsafe{world.call(builder.make_owned_record(record_ty.take().unwrap_unchecked(),&args,expression.span())).await},
   ReturnedNeed::Arguments=>{
    arguments=unsafe{world.call(builder.function_arguments(key.as_ref().unwrap_unchecked(),&args,expression.span())).await}?;
    facts.present=u32::from(arguments.is_some());
   }
   ReturnedNeed::Instance=>{
    instance=Some(unsafe{world.call(builder.specialized_arguments(key.take().unwrap_unchecked(),
     arguments.as_ref().unwrap_unchecked(),if matches!(call.syntax.form,CallForm::Explicit){
      Some(explicit.as_ref().unwrap_unchecked().arguments.as_slice())}else{None},expression.span())).await}?);
    explicit.take();result_ty.take();record_ty.take();
   }
   ReturnedNeed::Invoke=>return unsafe{world.call(builder.invoke_returned(instance.take().unwrap_unchecked(),
    arguments.take().unwrap_unchecked(),expression.span(),None,Some(&args))).await},
   ReturnedNeed::Ambiguous=>return builder.fail(expression.span(),"B158",format!("函数名称 {name} 有多个可见声明，须使用模块限定名")),
   ReturnedNeed::Empty=>return Ok(None),
   ReturnedNeed::Specialized=>{
    let actual=result_ty.take().or(record_ty.take());
    let mut value=unsafe{world.call(builder.at_source(expression.span(),SourceSyntax::Expression,async |builder|{
     builder.view_uses.before(expression.span());
     specialized_with(builder,expression,call,explicit,actual).await
    })).await}?;
    if let Some(value)=&mut value{builder.bound_value(value);}
    return Ok(value.map(Returned::value));
   }
   ReturnedNeed::ExpectedResult=>return unsafe{world.call(builder.value_variant_constructor(expected.unwrap_unchecked().clone(),
    usize::from(matches!(call.syntax.name_class,CallName::Err)),&args,expression.span())).await}.map(|value|value.map(Returned::value)),
   ReturnedNeed::MissingResult=>return builder.fail(expression.span(),"B269",
    "Ok／Err 需要已声明的 result<T,E> 上下文，或显式给出两个类型实参"),
   ReturnedNeed::Resize=>return unsafe{world.call(builder.resize_application_dataset(&args,expression.span())).await}.map(|value|value.map(Returned::Dataset)),
   ReturnedNeed::TakeLast=>return unsafe{world.call(builder.take_last_application_dataset(&args,expression.span())).await}.map(|value|value.map(Returned::Dataset)),
   ReturnedNeed::Own=>return unsafe{world.call(builder.make_user_owned(&args,expression.span())).await},
   ReturnedNeed::IntoInner=>return unsafe{world.call(builder.into_user_inner(&args,expression.span())).await},
   ReturnedNeed::Builtin=>return unsafe{world.call(builder.builtin_call(name,&args,expression.span(),Some(record_ty.take()))).await}.map(|value|value.map(Returned::value)),
   ReturnedNeed::Propagate=>return unsafe{world.call(builder.propagate_returned(&args,expression.span())).await},
  }
 }
}
async fn named_value_scoped(builder:&mut Builder<'_>,expression:&Expr,call:Call)->Result<Option<Value>>{
 let world=builder.world;
 let mut value=unsafe{world.call(builder.at_source(expression.span(),SourceSyntax::Expression,async |builder|{
  builder.view_uses.before(expression.span());
  let mut returned=unsafe{world.call(builder.at_source(expression.span(),SourceSyntax::Expression,async |builder|{
   builder.view_uses.before(expression.span());builder.require_returned_projection(expression)?;
   returned_with(builder,expression,None,call).await
  })).await}?;
  match &mut returned{
   Some(returns::Returned::Value(value))=>builder.bound_value(value),
   Some(returns::Returned::OwnedValue(value))=>builder.bound_value(&mut value.value),
   _=>{}
  }
  builder.returned_expression(returned,expression.span(),false)
 })).await}?;
 if let Some(value)=&mut value{builder.bound_value(value);}
 Ok(value)
}

#[allow(dead_code)]
#[repr(u32)]
enum TargetStartNeed { InvalidEntry, InvalidSyntax, Cpu, Resolve }

#[repr(C)]
struct TargetStart { need: TargetStartNeed, syntax: CallSyntax }

#[repr(u32)]
#[derive(Clone, Copy)]
enum TargetDeclaration { Missing, Ordinary, Domain }

#[allow(dead_code)]
#[repr(u32)]
enum TargetNeed { Unknown, InvalidDomain, Arguments, Empty, Explicit, Specialize, Execute }

unsafe extern "C" {
    #[link_name = "bootstrap.source_call::target_start"]
    fn b_target_start(source: wire::SignatureNode, entry: u32, target: Target) -> TargetStart;
    #[link_name = "bootstrap.source_call::advance_target"]
    fn b_advance_target(cursor: &mut SourceCallCursor, syntax: CallSyntax, present: u32, context: *mut std::ffi::c_void,
        resolve: unsafe extern "C" fn(*mut std::ffi::c_void) -> TargetDeclaration) -> TargetNeed;
}

unsafe extern "C" fn target_declaration<F: FnMut() -> TargetDeclaration>(context: *mut std::ffi::c_void) -> TargetDeclaration {
    let resolve = unsafe { &mut *context.cast::<F>() };
    resolve()
}
fn advance_target<F: FnMut() -> TargetDeclaration>(
    cursor: &mut SourceCallCursor, syntax: CallSyntax, present: u32, mut resolve: F,
) -> TargetNeed {
    unsafe { b_advance_target(cursor, syntax, present, std::ptr::from_mut(&mut resolve).cast(), target_declaration::<F>) }
}

impl Builder<'_> {
    #[inline(never)]
    pub(super) async fn target_call(
        &mut self,
        target: Target,
        call: &Expr,
        span: Span,
    ) -> Result<Option<returns::Returned>> {
        let start = unsafe { b_target_start(call.signature_node(), u32::from(self.application_entry()), target) };
        let syntax = start.syntax;
        let world = self.world;
        match start.need {
            TargetStartNeed::InvalidEntry => return self.fail(
                span, "B266",
                "target 调用由 CPU 主流程发起，元素实例与协作成员不能选择发起位置",
            ),
            TargetStartNeed::InvalidSyntax => return self.fail(
                span, "B266", "target 包围一次实际函数调用，例如 target(gpu, step(data))",
            ),
            TargetStartNeed::Cpu => return unsafe { world.call(self.evaluate_returned(call, None)).await },
            TargetStartNeed::Resolve => {}
        }

        let name = call.source_view().text(syntax.name);
        let mut key = None;
        let mut cursor = SourceCallCursor::default();
        let mut present = 0;
        let mut arguments = None;
        let mut explicit = None;
        let mut instance = None;
        loop {
            let need = advance_target(&mut cursor, syntax, present, || {
                key = world.resolve(name, self.scope.module(), self.scope.imports(), true).unique();
                match key.as_ref().map(|key| world.functions[key].execution) {
                    None => TargetDeclaration::Missing,
                    Some(crate::execution::Requirement::Domain) => TargetDeclaration::Domain,
                    Some(_) => TargetDeclaration::Ordinary,
                }
            });
            match need {
                TargetNeed::Unknown => return Err(Diagnostic {
                    source: self.scope.source().clone(),
                    span,
                    code: "B158",
                    message: format!("未知或未导出的函数 {name}"),
                }),
                TargetNeed::InvalidDomain => return self.fail(
                    span, "B266",
                    "当前 GPU target 消费整域函数；普通值调用的跨目标返回通道尚未实现",
                ),
                TargetNeed::Arguments => {
                    let syntax_arguments = call.list::<wire::ExprNode>(syntax.arguments);
                    arguments = unsafe {
                        world.call(self.function_arguments(key.as_ref().unwrap(), &syntax_arguments, span)).await
                    }?;
                    present = u32::from(arguments.is_some());
                }
                TargetNeed::Empty => return Ok(None),
                TargetNeed::Explicit => {
                    let syntax_types = call.list::<wire::ArgumentNode>(syntax.types.value);
                    explicit = Some(unsafe {
                        world.call(self.scope.bindings().arguments(
                            world, &syntax_types,
                            (self.scope.source(), self.scope.module(), self.scope.imports()),
                            call.span(),
                        )).await
                    }?);
                }
                TargetNeed::Specialize => {
                    instance = Some(unsafe {
                        world.call(self.specialized_arguments(
                            key.take().unwrap(), arguments.as_ref().unwrap(), explicit.as_deref(), span,
                        )).await
                    }?);
                }
                TargetNeed::Execute => {
                    let input = DomainInput::Declaration { instance: instance.as_ref().unwrap(), signature: None };
                    return unsafe { world.call(self.application_execute(input, arguments.take().unwrap(), target, span)).await };
                }
            }
        }
    }
}
