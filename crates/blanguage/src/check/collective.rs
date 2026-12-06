use super::*;

#[allow(dead_code)]
#[derive(Clone, Copy)]
#[repr(u32)]
pub(super) enum Form { Unknown, TileReduce, TileScan, Reduce, SegmentedReduce, Scan, SegmentedScan }

#[repr(C)]
pub(super) struct Builtin {
    pub(super) form: Form,
    pub(super) operation: CollectiveOperator,
}

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::source_collective"]
    fn source_collective(bytes: *const u8, length: usize) -> Builtin;
}

pub(super) fn from_source(name: &str) -> Builtin {
    unsafe { source_collective(name.as_ptr(), name.len()) }
}

impl Builtin {
    pub(super) fn is_tile(&self) -> bool {
        matches!(self.form, Form::TileReduce | Form::TileScan)
    }

    pub(super) fn tile(self) -> Option<TileOp> {
        use CollectiveOperator::*;
        use Form::*;
        Some(match (self.form, self.operation) {
            (TileReduce, Sum) => TileOp::ReduceSum,
            (TileReduce, Min) => TileOp::ReduceMin,
            (TileReduce, Max) => TileOp::ReduceMax,
            (TileReduce, BitAnd) => TileOp::ReduceBitAnd,
            (TileReduce, BitOr) => TileOp::ReduceBitOr,
            (TileReduce, BitXor) => TileOp::ReduceBitXor,
            (TileScan, Sum) => TileOp::ScanExclusiveSum,
            (TileScan, Min) => TileOp::ScanExclusiveMin,
            (TileScan, Max) => TileOp::ScanExclusiveMax,
            (TileScan, BitAnd) => TileOp::ScanExclusiveBitAnd,
            (TileScan, BitOr) => TileOp::ScanExclusiveBitOr,
            (TileScan, BitXor) => TileOp::ScanExclusiveBitXor,
            _ => return None,
        })
    }
}

#[derive(Clone, Copy)]
#[repr(u32)]
pub(super) enum ValueKind { Reduce, Scan, SegmentedScan, SegmentedReduce }
#[allow(dead_code)]
#[repr(u32)]
enum NumericNeed { Source, Target, Head, Count, Types, Access, TargetShape, CountShape, Capacity, Fields, CountWrite, GrantInput, GrantOutput, Reads, Publish, Error }
#[allow(dead_code)]
#[repr(u32)]
enum NumericError { ReduceArity, ScanArity, SegmentedArity, ReduceType, ScanType, SegmentedType, HeadAccess, ReduceAccess, ScanAccess, SegmentedAccess, ReduceShape, CountShape, ScanCapacity, SegmentedCapacity }
#[allow(dead_code)]
#[repr(u32)]
enum ValueOperation { Reduce, Scan, SegmentedReduce }
#[derive(Clone, Copy, Default)]
#[repr(C)]
struct NumericFacts {
    arguments:u64,source:u64,target:u64,count:u64,prefix_count:u64,heads:u64,head_count:u64,
    has_prefix:u32,has_head_prefix:u32,prefix_word:u32,head_count_word:u32,
    source_access:u32,target_access:u32,head_access:u32,count_access:u32,
    numeric:u32,integer:u32,same:u32,source_overlap:u32,head_overlap:u32,
    source_known:u32,source_size:u32,target_known:u32,target_size:u32,count_known:u32,count_size:u32,
}
#[repr(C)]
struct NumericStep { cursor:SourceValueCursor,need:NumericNeed,error:NumericError,operation:ValueOperation,argument:u64 }
#[repr(C)]
struct CollectiveComponent { offset:u32,size:u32 }
#[repr(C)]
struct CollectiveReads { first:u64,second:u64,third:u64,count:u64 }
unsafe extern "C" {

    #[link_name = "bootstrap.function_body::advance_numeric"]
    fn advance_numeric(kind: ValueKind, operation: CollectiveOperator, cursor: &mut SourceValueCursor, facts: &mut NumericFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, NumericStep, &mut NumericFacts) -> u32) -> NumericStep;
    #[link_name="bootstrap.function_body::collective_write_fields"]
    fn collective_write_fields(ty:*const std::ffi::c_void,context:*mut std::ffi::c_void,base:u32,count:u64,
        component:unsafe extern "C" fn(*const std::ffi::c_void,u64)->CollectiveComponent,
        write:unsafe extern "C" fn(*mut std::ffi::c_void,u32,u32));
    #[link_name="bootstrap.function_body::collective_write_count"]
    fn collective_write_count(context:*mut std::ffi::c_void,word:u32,write:unsafe extern "C" fn(*mut std::ffi::c_void,u32,u32));
    #[link_name="bootstrap.function_body::collective_reads"]
    fn collective_reads(source:u64,second_present:u32,second:u64,third_present:u32,third:u64)->CollectiveReads;
}

unsafe extern "C" fn apply_collective<S, T, F>(context: *mut std::ffi::c_void, step: S, facts: &mut T) -> u32
where F: FnMut(S, &mut T) -> Result<()> {
    let (apply, error) = unsafe { &mut *context.cast::<(F, Option<Diagnostic>)>() };
    match apply(step, facts) {
        Ok(()) => 1,
        Err(diagnostic) => { *error = Some(diagnostic); 0 }
    }
}

fn run_numeric<F>(kind: ValueKind, operation: CollectiveOperator, cursor: &mut SourceValueCursor, facts: &mut NumericFacts, apply: F) -> Result<NumericStep>
where F: FnMut(NumericStep, &mut NumericFacts) -> Result<()> {
    let mut context = (apply, None);
    let step = unsafe { advance_numeric(kind, operation, cursor, facts, std::ptr::from_mut(&mut context).cast(), apply_collective::<NumericStep, NumericFacts, F>) };
    if let Some(error) = context.1 { return Err(error); }
    Ok(step)
}

fn run_record<F>(kind: RecordKind, source: crate::syntax::wire::StorageView, arguments: crate::syntax::wire::Slice, cursor: &mut RecordCursor, facts: &mut RecordFacts, apply: F) -> Result<RecordStep>
where F: FnMut(RecordStep, &mut RecordFacts) -> Result<()> {
    let mut context = (apply, None);
    let step = unsafe { advance_record(kind, source, arguments, cursor, facts, std::ptr::from_mut(&mut context).cast(), apply_collective::<RecordStep, RecordFacts, F>) };
    if let Some(error) = context.1 { return Err(error); }
    Ok(step)
}

fn run_custom_collection<F>(kind: ValueKind, map: u32, cursor: &mut SourceValueCursor, facts: &mut CustomFacts, apply: F) -> Result<CustomStep>
where F: FnMut(CustomStep, &mut CustomFacts) -> Result<()> {
    let mut context = (apply, None);
    let step = unsafe { advance_custom_collection(kind, map, cursor, facts, std::ptr::from_mut(&mut context).cast(), apply_collective::<CustomStep, CustomFacts, F>) };
    if let Some(error) = context.1 { return Err(error); }
    Ok(step)
}

fn run_value_kernel<F>(cursor: &mut ValueKernelCursor, facts: &mut ValueKernelFacts, apply: F) -> Result<ValueKernelStep>
where F: FnMut(ValueKernelStep, &mut ValueKernelFacts) -> Result<()> {
    let mut context = (apply, None);
    let step = unsafe { advance_value_kernel(cursor, facts, std::ptr::from_mut(&mut context).cast(), apply_collective::<ValueKernelStep, ValueKernelFacts, F>) };
    if let Some(error) = context.1 { return Err(error); }
    Ok(step)
}

struct CollectiveWrite<'a> {
    program:&'a Program,facts:&'a mut prefix::Facts,binding:usize,
    regions:&'a mut BTreeMap<usize,BTreeSet<(u32,u32)>>,proof:Option<&'a bounds::Proof>,
}
unsafe extern "C" fn collective_component(ty:*const std::ffi::c_void,index:u64)->CollectiveComponent {
    let ty=unsafe{&*ty.cast::<Ty>()};let (scalar,offset)=ty.components[index as usize];
    CollectiveComponent{offset,size:scalar.size()}
}
unsafe extern "C" fn collective_written(context:*mut std::ffi::c_void,start:u32,end:u32) {
    let context=unsafe{&mut *context.cast::<CollectiveWrite<'_>>()};
    context.regions.entry(context.binding).or_default().insert((start,end));
    context.facts.written(context.program,context.binding,start,end,context.proof);
}

pub(super) fn compile(
    program:&mut Program,env:&BTreeMap<String,Root>,operator:CollectiveOperator,kind:ValueKind,
    args:&Expressions,d:&Definition,span:Span,facts:&mut prefix::Facts,
    operation_source:Option<Arc<SourceSite>>,
)->Result<()> {
    let mut cursor=SourceValueCursor{phase:0};
    let mut control=NumericFacts{arguments:args.len() as u64,..Default::default()};
    let mut source=None;let mut target=None;let mut head=None;let mut count=None;
    let mut write_regions=BTreeMap::new();let mut prefix_guarantees=Vec::new();let mut reads=Vec::new();
        let step = run_numeric(kind, operator, &mut cursor, &mut control, |step, control| {
            match step.need {
            NumericNeed::Source=>{
                let value=prefix::typed_field(program,env,&args.at(step.argument as usize),d,facts)?;
                control.source=value.0 as u64;control.source_access=value.2 as u32;
                if let Some(prefix)=value.3 {control.has_prefix=1;control.prefix_count=prefix.binding as u64;control.prefix_word=prefix.word;}
                source=Some(value);
            },
            NumericNeed::Target=>{
                let value=collective_value_field(program,env,&args.at(step.argument as usize),d)?;
                control.target=value.0 as u64;control.target_access=value.2 as u32;target=Some(value);
            },
            NumericNeed::Head=>{
                let value=prefix::field(program,env,&args.at(step.argument as usize),d,facts,Scalar::Bool)?;
                control.heads=value.0 as u64;control.head_access=value.2 as u32;
                if let Some(prefix)=value.3 {control.has_head_prefix=1;control.head_count=prefix.binding as u64;control.head_count_word=prefix.word;}
                head=Some(value);
            },
            NumericNeed::Count=>{
                let value=collective_field(program,env,&args.at(step.argument as usize),d,Scalar::U32)?;
                control.count=value.0 as u64;control.count_access=value.2 as u32;count=Some(value);
            },
            NumericNeed::Types=>{
                let ty=&source.as_ref().unwrap().4;control.numeric=u32::from(ty.is_numeric());
                control.integer=u32::from(ty.is_numeric()&&ty.components[0].0.is_integer());
                control.same=u32::from(*ty==target.as_ref().unwrap().3);
            },
            NumericNeed::Access=>{
                let (source,word,_,_,ty)=source.as_ref().unwrap();let (target,target_word,_,target_ty)=target.as_ref().unwrap();
                control.source_overlap=u32::from(prefix::fields_overlap(*source,*word,ty,*target,*target_word,target_ty));
                if let Some((heads,word,_,_))=head {control.head_overlap=u32::from(prefix::fields_overlap(heads,word,&Ty::scalar(Scalar::Bool),*target,*target_word,target_ty));}
            },
            NumericNeed::TargetShape=>{
                let size=program.buffers[target.as_ref().unwrap().0].count;
                control.target_known=u32::from(size.is_some());control.target_size=size.unwrap_or(0);
            },
            NumericNeed::CountShape=>{
                let size=program.buffers[count.unwrap().0].count;
                control.count_known=u32::from(size.is_some());control.count_size=size.unwrap_or(0);
            },
            NumericNeed::Capacity=>{
                let source_size=program.buffers[source.as_ref().unwrap().0].count;
                let target_size=program.buffers[target.as_ref().unwrap().0].count;
                control.source_known=u32::from(source_size.is_some());control.source_size=source_size.unwrap_or(0);
                control.target_known=u32::from(target_size.is_some());control.target_size=target_size.unwrap_or(0);
            },
            NumericNeed::Fields=>{
                let ty=&source.as_ref().unwrap().4;let (binding,base,_,_)=target.as_ref().unwrap();
                let mut context=CollectiveWrite{program,facts,binding:*binding,regions:&mut write_regions,proof:None};
                unsafe{collective_write_fields((ty as *const Ty).cast(),(&mut context as *mut CollectiveWrite<'_>).cast(),*base,ty.components.len() as u64,collective_component,collective_written)};
            },
            NumericNeed::CountWrite=>{
                let (binding,word,_)=count.unwrap();let mut context=CollectiveWrite{program,facts,binding,regions:&mut write_regions,proof:None};
                unsafe{collective_write_count((&mut context as *mut CollectiveWrite<'_>).cast(),word,collective_written)};
            },
            NumericNeed::GrantInput=>{
                let relation=PrefixRelation{domain_region:None,domain:target.as_ref().unwrap().0,count:source.as_ref().unwrap().3.unwrap()};
                facts.grant(relation);prefix_guarantees.push(relation);
            },
            NumericNeed::GrantOutput=>{
                let (binding,word,_)=count.unwrap();
                let relation=PrefixRelation{domain_region:None,domain:target.as_ref().unwrap().0,count:PrefixCount{binding,word}};
                facts.grant(relation);prefix_guarantees.push(relation);
            },
            NumericNeed::Reads=>{
                let value=unsafe{collective_reads(control.source,control.has_prefix,control.prefix_count,0,0)};
                reads.extend_from_slice(&[value.first as usize,value.second as usize,value.third as usize][..value.count as usize]);
            },
                _ => unsafe { std::hint::unreachable_unchecked() },
            }
            Ok(())
        })?;
        match step.need {
            NumericNeed::Publish=>{
                let (source,source_word,_,prefix,ty)=source.unwrap();let (target,target_word,_,_)=target.unwrap();
                let fields=Reduction{source,source_word,target,target_word};let mut writes=vec![target];
                let operation=match step.operation {
                    ValueOperation::Reduce=>Operation::Reduce(ReductionSpec{fields,ty,operator}),
                    ValueOperation::Scan=>Operation::ScanExclusive(Scan{values:fields,ty,operator,head_word:head.map(|(_,word,_,_)|word)}),
                    ValueOperation::SegmentedReduce=>{
                        let (binding,word,_)=count.unwrap();writes.push(binding);
                        Operation::SegmentedReduce(SegmentedReduction{values:ReductionSpec{fields,ty,operator},head_word:head.unwrap().1,count:PrefixCount{binding,word}})
                    },
                };
                program.stages.push(Stage{operation_source,generated_origin:None,domain:source,prefix,selection:None,operation,boundary_before:true,
                    registers:Vec::new(),locals:Default::default(),code:Vec::new(),reads:reads.clone(),writes,write_regions,prefix_guarantees,
                    element_guarantees:Vec::new(),cross_access:reads,tiles:Vec::new()});
                return Ok(());
            },
            NumericNeed::Error=>{
                let (code,message)=match step.error {
                    NumericError::ReduceArity=>("B169","归约需要源数值字段和输出字段"),
                    NumericError::ScanArity=>("B169","扫描需要源字段和输出字段；分段扫描还需要源记录的 bool 段起点字段"),
                    NumericError::SegmentedArity=>("B169","分段归约需要源数值、同源 bool 段头、目标数值和 u32 计数字段"),
                    NumericError::ReduceType=>("B175","归约需要相同类型的数值标量／向量字段；按位归约只接受整数"),
                    NumericError::ScanType=>("B175","扫描需要同类型数值标量／向量字段；按位算子只接受整数"),
                    NumericError::SegmentedType=>("B175","分段归约需要同类型数值标量／向量；按位算子只接受整数"),
                    NumericError::HeadAccess=>("B170","分段起点必须来自同一可读输入记录，和源值共享元素域"),
                    NumericError::ReduceAccess=>("B170","归约需要可读输入和可写输出，实际字段不能重叠或改写输入域计数"),
                    NumericError::ScanAccess=>("B170","扫描需要可读输入和可写输出，目标不能覆盖源值、段头或输入域计数"),
                    NumericError::SegmentedAccess=>("B170","分段归约需要同域可读数值与段头、非重叠可写目标及独立输出计数"),
                    NumericError::ReduceShape=>("B171","归约输出形状必须为 1"),
                    NumericError::CountShape=>("B171","分段归约计数必须为形状 1 的 u32 计数字段"),
                    NumericError::ScanCapacity=>("B186","扫描输出形状必须满足输入域容量"),
                    NumericError::SegmentedCapacity=>("B188","分段归约目标容量必须容纳最坏情况下的全部输入段"),
                };
                let span=match step.error{NumericError::CountShape=>args.at(3).span(),_=>span};
                return d.source.fail(span,code,message);
            },
            _ => unsafe { std::hint::unreachable_unchecked() },
        }
}

#[derive(Clone, Copy)]
#[repr(u32)]
pub(super) enum RecordKind {Compact,Sort}
#[allow(dead_code)]
#[repr(u32)]
enum RecordNeed {Source,Predicate,Target,Count,Views,FlagInitialized,Types,CountShape,PredicateShape,Capacity,Key,RootRead,SourceFacts,Elements,JoinElements,Guarantees,Fields,CountWrite,GrantInput,GrantOutput,Reads,Publish,Error,KeyComponents,SameLength}
#[allow(dead_code)]
#[repr(u32)]
enum RecordError {CompactArity,SortArity,Descending,CompactViews,SortViews,CompactAccess,KeyAccess,KeyType,SortAccess,CompactType,SortType,CountShape,PredicateShape,CompactCapacity,SortCapacity}
#[derive(Clone,Copy)]
#[repr(C)]
struct RecordCursor {index:u64,phase:u32}
#[derive(Clone,Copy,Default)]
#[repr(C)]
struct RecordFacts {
    source:u64,predicate:u64,target:u64,count:u64,prefix_count:u64,key_binding:u64,
    has_prefix:u32,source_access:u32,predicate_access:u32,target_access:u32,count_access:u32,
    views:u32,initialized:u32,same_type:u32,count_known:u32,count_size:u32,
    source_known:u32,source_size:u32,predicate_known:u32,predicate_size:u32,target_known:u32,target_size:u32,
    key_access:u32,key_same_prefix:u32,key_numeric:u32,root_read:u32,source_proof:u32,same_length:u32,
}
#[repr(C)]
struct RecordStep {cursor:RecordCursor,need:RecordNeed,error:RecordError,argument:u64,expression:u64,order:u32,set_source:u32}
#[repr(C)]
struct RecordComponent {scalar:u32,offset:u32,size:u32}
unsafe extern "C" {

    #[link_name = "bootstrap.function_body::advance_record"]
    fn advance_record(kind: RecordKind, source: crate::syntax::wire::StorageView, arguments: crate::syntax::wire::Slice, cursor: &mut RecordCursor, facts: &mut RecordFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, RecordStep, &mut RecordFacts) -> u32) -> RecordStep;
    #[link_name="bootstrap.function_body::record_sort_components"]
    fn record_sort_components(ty:*const std::ffi::c_void,keys:*mut std::ffi::c_void,word:u32,order:u32,count:u64,
        component:unsafe extern "C" fn(*const std::ffi::c_void,u64)->RecordComponent,
        push:unsafe extern "C" fn(*mut std::ffi::c_void,u32,u32,u32));
}
unsafe extern "C" fn record_component(ty:*const std::ffi::c_void,index:u64)->RecordComponent {
    let ty=unsafe{&*ty.cast::<Ty>()};let (scalar,offset)=ty.components[index as usize];
    RecordComponent{scalar:scalar as u32,offset,size:scalar.size()}
}
unsafe extern "C" fn record_key_push(keys:*mut std::ffi::c_void,word:u32,scalar:u32,order:u32) {
    let keys=unsafe{&mut *keys.cast::<Vec<(u32,Scalar,SortOrder)>>()};
    keys.push((word,operators::SCALARS[scalar as usize],match order{0=>SortOrder::Ascending,_=>SortOrder::Descending}));
}
fn record_data(env:&BTreeMap<String,Root>,expr:&Expr,d:&Definition)->Result<(usize,Access)> {
    let source=unsafe{collective_field_syntax(expr.signature_node())};
    if source.named!=0 {
        if let Some(Root::Data(binding,access))=env.get(expr.source_view().text(source.name)) {return Ok((*binding,*access));}
    }
    d.source.fail(expr.span(),"B190","集合输入／输出需要命名 dataset")
}
pub(super) fn compile_record(
    program:&mut Program,env:&BTreeMap<String,Root>,kind:RecordKind,args:&Expressions,d:&Definition,
    span:Span,facts:&mut prefix::Facts,operation_source:Option<Arc<SourceSite>>,
)->Result<()> {
    let storage=args.source_view();let arguments=args.source_slice();let mut cursor=RecordCursor{index:0,phase:0};
    let mut control=RecordFacts::default();let mut source=None;let mut prefix=None;let mut predicate=None;let mut target=None;let mut count=None;
    let mut key=None;let mut order=0;let mut keys=Vec::new();let mut output:Option<bounds::Proof>=None;
    let mut element_guarantees=Vec::new();let mut prefix_guarantees=Vec::new();let mut write_regions=BTreeMap::new();let mut reads=Vec::new();
        let step = run_record(kind, storage.storage(), arguments, &mut cursor, &mut control, |step, control| {
            match step.need {
            RecordNeed::Source=>{
                let (input,domain)=prefix::input(program,env,&args.at(step.argument as usize),d,facts)?;
                let (binding,access)=record_data(env,&input,d)?;source=Some(binding);prefix=domain;
                control.source=binding as u64;control.source_access=access as u32;control.has_prefix=u32::from(prefix.is_some());
                control.prefix_count=prefix.map_or(0,|p|p.binding as u64);
            },
            RecordNeed::Predicate=>{
                let value=collective_field(program,env,&args.at(step.argument as usize),d,Scalar::Bool)?;
                control.predicate=value.0 as u64;control.predicate_access=value.2 as u32;predicate=Some(value);
            },
            RecordNeed::Target=>{
                let value=record_data(env,&args.at(step.argument as usize),d)?;
                control.target=value.0 as u64;control.target_access=value.1 as u32;target=Some(value.0);
            },
            RecordNeed::Views=>control.views=u32::from(program.buffers[target.unwrap()].ty.contains_views()),
            RecordNeed::Count=>{
                let value=collective_field(program,env,&args.at(step.argument as usize),d,Scalar::U32)?;
                control.count=value.0 as u64;control.count_access=value.2 as u32;count=Some(PrefixCount{binding:value.0,word:value.1});
            },
            RecordNeed::FlagInitialized=>{let (binding,word,_)=predicate.unwrap();control.initialized=u32::from(facts.initialized(program,binding,word));},
            RecordNeed::Types=>control.same_type=u32::from(program.buffers[source.unwrap()].ty==program.buffers[target.unwrap()].ty),
            RecordNeed::CountShape=>{let size=program.buffers[count.unwrap().binding].count;control.count_known=u32::from(size.is_some());control.count_size=size.unwrap_or(0);},
            RecordNeed::PredicateShape=>{
                let source_size=program.buffers[source.unwrap()].count;let predicate_size=program.buffers[predicate.unwrap().0].count;
                control.source_known=u32::from(source_size.is_some());control.source_size=source_size.unwrap_or(0);
                control.predicate_known=u32::from(predicate_size.is_some());control.predicate_size=predicate_size.unwrap_or(0);
            },
            RecordNeed::Capacity=>{
                let source_size=program.buffers[source.unwrap()].count;let target_size=program.buffers[target.unwrap()].count;
                control.source_known=u32::from(source_size.is_some());control.source_size=source_size.unwrap_or(0);
                control.target_known=u32::from(target_size.is_some());control.target_size=target_size.unwrap_or(0);
            },
            RecordNeed::Key=>{
                let value=prefix::typed_field(program,env,&storage.node(step.expression),d,facts)?;
                if step.set_source!=0 {source=Some(value.0);prefix=value.3;control.source=value.0 as u64;control.has_prefix=u32::from(prefix.is_some());control.prefix_count=prefix.map_or(0,|p|p.binding as u64);}
                control.key_binding=value.0 as u64;control.key_access=value.2 as u32;control.key_same_prefix=u32::from(value.3==prefix);control.key_numeric=u32::from(value.4.is_numeric());
                order=step.order;key=Some(value);
            },
            RecordNeed::RootRead=>control.root_read=u32::from(env.values().any(|root|matches!(root,Root::Data(binding,Access::Read|Access::InOut) if *binding==source.unwrap()))),
            RecordNeed::KeyComponents=>{
                let (_,word,_,_,ty)=key.take().unwrap();
                unsafe{record_sort_components((&ty as *const Ty).cast(),(&mut keys as *mut Vec<(u32,Scalar,SortOrder)>).cast(),word,order,ty.components.len() as u64,record_component,record_key_push)};
            },
            RecordNeed::SourceFacts=>control.source_proof=u32::from(facts.elements.get(&source.unwrap()).is_some()),
            RecordNeed::Elements=>output=Some(facts.elements.get(&source.unwrap()).unwrap().element_facts(|binding|bounds::Proof::default().with_domains(Domains::from([IndexDomain::Data(binding)])))),
            RecordNeed::SameLength=>control.same_length=u32::from(program.same_length(source.unwrap(),target.unwrap())),
            RecordNeed::JoinElements=>{
                let unknown=bounds::Proof::default();
                output.as_mut().unwrap().join(facts.elements.get(&target.unwrap()).unwrap_or(&unknown),program.buffers[target.unwrap()].ty.components.len(),None);
            },
            RecordNeed::Guarantees=>element_guarantees=output.as_ref().unwrap().element_guarantees(target.unwrap(),&program.buffers[target.unwrap()].ty),
            RecordNeed::Fields=>{
                let binding=target.unwrap();let ty=&program.buffers[binding].ty;
                let mut context=CollectiveWrite{program,facts,binding,regions:&mut write_regions,proof:output.as_ref()};
                unsafe{collective_write_fields((ty as *const Ty).cast(),(&mut context as *mut CollectiveWrite<'_>).cast(),0,ty.components.len() as u64,collective_component,collective_written)};
            },
            RecordNeed::CountWrite=>{
                let count=count.unwrap();let mut context=CollectiveWrite{program,facts,binding:count.binding,regions:&mut write_regions,proof:None};
                unsafe{collective_write_count((&mut context as *mut CollectiveWrite<'_>).cast(),count.word,collective_written)};
            },
            RecordNeed::GrantInput=>{
                let relation=PrefixRelation{domain_region:None,domain:target.unwrap(),count:prefix.unwrap()};facts.grant(relation);prefix_guarantees.push(relation);
            },
            RecordNeed::GrantOutput=>{
                let relation=PrefixRelation{domain_region:None,domain:target.unwrap(),count:count.unwrap()};facts.grant(relation);prefix_guarantees.push(relation);
            },
            RecordNeed::Reads=>{
                let value=unsafe{collective_reads(control.source,step.argument as u32,control.predicate,control.has_prefix,control.prefix_count)};
                reads.extend_from_slice(&[value.first as usize,value.second as usize,value.third as usize][..value.count as usize]);
            },
                _ => unsafe { std::hint::unreachable_unchecked() },
            }
            Ok(())
        })?;
        match step.need {
            RecordNeed::Publish=>{
                let source=source.unwrap();let target=target.unwrap();let mut writes=vec![target];
                let operation=match kind {
                    RecordKind::Compact=>{let (flags,flag_word,_)=predicate.unwrap();let count=count.unwrap();writes.push(count.binding);Operation::Compact(Compaction{source,flags,flag_word,target,count:count.binding,count_word:count.word})},
                    RecordKind::Sort=>Operation::StableSort(Sorting{source,keys,target}),
                };
                program.stages.push(Stage{operation_source,generated_origin:None,tiles:Vec::new(),domain:source,prefix,selection:None,operation,boundary_before:true,
                    registers:Vec::new(),locals:Default::default(),code:Vec::new(),reads:reads.clone(),writes,write_regions,prefix_guarantees,element_guarantees,cross_access:reads});
                return Ok(());
            },
            RecordNeed::Error=>{
                let (code,message)=match step.error {
                    RecordError::CompactArity=>("B169","compact 需要输入、bool 谓词字段、输出和 u32 单值计数字段"),
                    RecordError::SortArity=>("B169","stable_sort_by_key 需要按优先级排列的数值源键字段和输出 dataset"),
                    RecordError::Descending=>("B169","descending 需要一个排序键字段"),
                    RecordError::CompactViews=>("B185","compact不能复制持久view载荷；原引用图须保持"),
                    RecordError::SortViews=>("B185","排序不能复制持久view载荷；原引用图须保持"),
                    RecordError::CompactAccess=>("B170","compact 需要不可变输入／谓词，输出与计数不得与读资源或彼此别名"),
                    RecordError::KeyAccess=>("B170","排序键必须来自同一 read 输入和同一有效域"),
                    RecordError::KeyType=>("B175","排序键需要数值字段；bool、记录、数组和资源不能作为键"),
                    RecordError::SortAccess=>("B170","排序需要独立 read 输入和可写输出，输出不得改写输入域计数"),
                    RecordError::CompactType=>("B189","compact 输入／输出的记录类型必须相同"),
                    RecordError::SortType=>("B189","排序输入／输出的完整记录类型必须相同"),
                    RecordError::CountShape=>("B171","compact 计数输出必须为形状 1 的 u32 计数字段"),
                    RecordError::PredicateShape=>("B187","compact 的输入与谓词形状必须相同"),
                    RecordError::CompactCapacity=>("B188","compact 输出容量必须容纳全部输入"),
                    RecordError::SortCapacity=>("B188","排序输出容量必须容纳完整输入域"),
                };
                let span=match step.error {
                    RecordError::Descending|RecordError::KeyAccess|RecordError::KeyType=>args.at(step.argument as usize).span(),
                    RecordError::CompactViews|RecordError::CompactType=>args.at(2).span(),
                    RecordError::SortViews|RecordError::SortType=>args.last().unwrap().span(),
                    RecordError::CountShape=>args.at(3).span(),_=>span,
                };
                return d.source.fail(span,code,message);
            },
            _ => unsafe { std::hint::unreachable_unchecked() },
        }
}

#[repr(u32)]enum ValueKernelError {Valid,Missing,Reference}
#[repr(C)]struct ValueKernelSource {error:ValueKernelError,explicit:u32,reference:u64,name:crate::syntax::wire::Text,captures:crate::syntax::wire::Slice,types:crate::syntax::wire::Slice}
#[repr(C)]#[derive(Clone,Copy)]struct ValueKernelCursor {phase:u32,index:u64}
#[repr(C)]#[derive(Clone,Copy)]struct ValueKernelFacts {unique:u32,valid:u32,parameters:u64,captures:u64,explicit:u32,uniform:u32,views:u32,reads:u32,writes:u32}
#[repr(u32)]enum ValueKernelNeed {Resolve,Unknown,Signature,InvalidSignature,Begin,Parameter,BeginCaptures,Capture,InvalidCapture,PushCapture,EndCaptures,Explicit,Specialize,Origin,Invoke,Ordinary,Value,Same,Publish}
#[repr(C)]struct ValueKernelStep {cursor:ValueKernelCursor,need:ValueKernelNeed,index:u64}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::value_kernel_source"]fn value_kernel_source(source:crate::syntax::wire::SignatureNode)->ValueKernelSource;
 #[link_name="bootstrap.function_body::value_kernel_signature"]fn value_kernel_signature(declaration:crate::syntax::wire::SignatureNode,invocation:u32,parameters:u64,captures:u64)->u32;

    #[link_name = "bootstrap.function_body::advance_value_kernel"]
    fn advance_value_kernel(cursor: &mut ValueKernelCursor, facts: &mut ValueKernelFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, ValueKernelStep, &mut ValueKernelFacts) -> u32) -> ValueKernelStep;
}
async fn value_kernel(
    world: &World,
    program: &mut Program,
    env: &BTreeMap<String, Root>,
    owner: &crate::generics::Instance,
    domain_path: &Arc<[DomainSite]>,
    expr: &Expr,
    ty: &Ty,
    parameters: &[&Ty],
    functions: &mut native_function::Module,
) -> Result<ValueCode> {
    let d=&owner.definition;
    let source=unsafe {value_kernel_source(expr.signature_node())};
    let reference=expr.child::<crate::syntax::wire::ExprNode>(source.reference);
    match source.error {
        ValueKernelError::Valid=>{},
        ValueKernelError::Missing=>return d.source.fail(expr.span(),"B212","bind 需要静态值函数引用"),
        ValueKernelError::Reference=>return d.source.fail(reference.span(),"B212","集合需要静态函数引用，或 bind(静态函数引用, 统一值…)"),
    }
    let captures=expr.list::<crate::syntax::wire::ExprNode>(source.captures);
    let mut cursor=ValueKernelCursor {phase:0,index:0};
    let mut facts=ValueKernelFacts {unique:0,valid:0,parameters:parameters.len() as u64,captures:source.captures.count,explicit:source.explicit,uniform:0,views:0,reads:0,writes:0};
    let mut key=None;let mut builder:Option<Builder<'_>>=None;let mut inputs=Vec::new();let mut args=Vec::new();
    let mut explicit=None;let mut instance:Option<crate::generics::Instance>=None;let mut entry_origin=None;
    let mut returned=None;let mut ordinary=None;let mut value=None;
    loop {
        let step = run_value_kernel(&mut cursor, &mut facts, |step, facts| {
            match step.need {
            ValueKernelNeed::Resolve=>{
                key=world.resolve(expr.source_view().text(source.name),&d.module,&d.imports,true).unique();
                facts.unique=u32::from(key.is_some());
            }
            ValueKernelNeed::Signature=>{
                let callee=&world.functions[key.as_ref().unwrap()];
                facts.valid=unsafe {value_kernel_signature(callee.function.signature_node(),u32::from(callee.execution==crate::frontend::Requirement::Invocation),parameters.len() as u64,captures.len() as u64)};
            }
            ValueKernelNeed::Parameter=>{
                let b=builder.as_mut().unwrap();let ty=parameters[step.index as usize];
                let regs:Vec<_>=ty.components.iter().map(|(s,_)|b.reg(*s)).collect();inputs.extend(&regs);
                args.push(cooperative::Argument::Value(Value {proof:bounds::Proof::default(),literal:false,ty:ty.clone(),regs,uniform:false,constant:None}));
            }
            ValueKernelNeed::BeginCaptures=>builder.as_mut().unwrap().in_function=true,
            ValueKernelNeed::PushCapture=>args.push(cooperative::Argument::Value(value.take().unwrap())),
            ValueKernelNeed::EndCaptures=>builder.as_mut().unwrap().in_function=false,
            ValueKernelNeed::Origin=>{
                let b=builder.as_ref().unwrap();let instance=instance.as_ref().unwrap();
                let source_site=|span|b.source_definition.as_ref().map(|origin|Arc::new(SourceSite {origin:origin.clone(),context:b.source_context.clone(),span,syntax:SourceSyntax::Expression}));
                entry_origin=Some(Arc::new(ValueCodeEntry {definition:instance.definition.source_origin().map(Arc::new),instance:Arc::from(instance.name.as_str()),reference:source_site(reference.span()),capture_parameter_start:parameters.len(),captures:captures.iter().map(|capture|source_site(capture.span())).collect()}));
            }
            ValueKernelNeed::Ordinary=>ordinary=builder.as_ref().unwrap().ordinary_return(returned.take(),expr.span())?,
            ValueKernelNeed::Value=>value=Some(builder.as_ref().unwrap().value_result(ordinary.take(),expr.span())?),
            ValueKernelNeed::Same=>builder.as_ref().unwrap().require_same(ty,&value.as_ref().unwrap().ty,expr.span())?,
                _ => unsafe { std::hint::unreachable_unchecked() },
            }
            Ok(())
        })?;
        match step.need {
            ValueKernelNeed::Unknown=>return d.source.fail(expr.span(),"B158","未知或未导出的集合值函数"),
            ValueKernelNeed::InvalidSignature=>return d.source.fail(expr.span(),"B212","集合需要 compute 值函数：投影接收一个源值，单位元无元素参数，合并器接收两个结果值；bind 参数追加在元素参数之后"),
            ValueKernelNeed::Begin=>{
                let mut b=unsafe {world.call(Builder::new(world,owner,program,0,Some(&owner.name))).await}?;
                b.source_context=Arc::new(SourceContext {domain_path:domain_path.clone(),..(*b.source_context).clone()});
                b.functions=std::mem::take(functions);b.roots(env);builder=Some(b);
            }
            ValueKernelNeed::Capture=>{
                let capture=captures.at(step.index as usize);let b=builder.as_mut().unwrap();
                let result=unsafe {world.call(b.expr(&capture)).await}?;let captured=b.value_result(result,capture.span())?;
                facts.uniform=u32::from(captured.uniform);facts.views=u32::from(captured.ty.contains_views());
                facts.reads=u32::from(!b.reads.is_empty());facts.writes=u32::from(!b.writes.is_empty());value=Some(captured);
            }
            ValueKernelNeed::InvalidCapture=>return d.source.fail(captures.at(step.index as usize).span(),"B213","bind 只能捕获执行统一的普通值，不能捕获资源或读取数据集元素"),
            ValueKernelNeed::Explicit=>{
                let arguments=expr.list(source.types);
                explicit=Some(unsafe {world.call(owner.bindings.arguments(world,&arguments,(&d.source,&d.module,&d.imports),reference.span())).await}?);
            }
            ValueKernelNeed::Specialize=>{
                instance=Some(unsafe {world.call(builder.as_ref().unwrap().specialized_arguments(key.take().unwrap(),&args,explicit.as_deref(),reference.span())).await}?);explicit=None;
            }
            ValueKernelNeed::Invoke=>returned=unsafe {world.call(builder.as_mut().unwrap().invoke_returned(instance.take().unwrap(),std::mem::take(&mut args),reference.span(),None,None)).await}?,
            ValueKernelNeed::Publish=>{
                let mut b=builder.take().unwrap();*functions=std::mem::take(&mut b.functions);
                return Ok(ValueCode {entry_origin,generated_origin:None,registers:b.registers,locals:b.locals,code:b.code,inputs,outputs:value.take().unwrap().regs});
            }
            _ => unsafe { std::hint::unreachable_unchecked() },
        }
    }
}

unsafe extern "C" {
    #[link_name="bootstrap.operator_types::source_custom_reduce"]
    fn source_custom_reduce(bytes:*const u8,length:usize)->u32;
}
impl ValueKind {
    pub(super) fn from_custom_source(name:&str)->Option<Self> {
        match unsafe{source_custom_reduce(name.as_ptr(),name.len())}{
            1=>Some(Self::Reduce),2=>Some(Self::Scan),3=>Some(Self::SegmentedScan),4=>Some(Self::SegmentedReduce),_=>None,
        }
    }
}
#[allow(dead_code)]
#[repr(u32)]
enum CustomNeed {Source,Head,Target,Types,Access,Count,CountShape,TargetShape,Capacity,Project,Identity,Combine,Fields,CountWrite,GrantInput,GrantOutput,Reads,Publish,Error}
#[allow(dead_code)]
#[repr(u32)]
enum CustomError {Arity,Head,Type,Access,CountAccess,CountShape,Capacity,TargetShape}
#[derive(Clone,Copy,Default)]
#[repr(C)]
struct CustomFacts {
    arguments:u64,source:u64,target:u64,heads:u64,count:u64,prefix_count:u64,head_count:u64,
    has_prefix:u32,has_head_prefix:u32,prefix_word:u32,head_count_word:u32,
    source_access:u32,target_access:u32,head_access:u32,count_access:u32,
    same:u32,source_views:u32,target_views:u32,source_overlap:u32,head_overlap:u32,
    source_known:u32,source_size:u32,target_known:u32,target_size:u32,count_known:u32,count_size:u32,
}
#[repr(C)]
struct CustomStep {cursor:SourceValueCursor,need:CustomNeed,error:CustomError,operation:ValueOperation,argument:u64}
unsafe extern "C" {

    #[link_name = "bootstrap.function_body::advance_custom_collection"]
    fn advance_custom_collection(kind: ValueKind, map: u32, cursor: &mut SourceValueCursor, facts: &mut CustomFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, CustomStep, &mut CustomFacts) -> u32) -> CustomStep;
}
pub(super) async fn compile_custom(
    world:&World,program:&mut Program,env:&BTreeMap<String,Root>,args:&Expressions,
    owner:&crate::generics::Instance,span:Span,facts:&mut prefix::Facts,map:bool,kind:ValueKind,
    domain_path:Arc<[DomainSite]>,native_functions:&mut native_function::Module,
    operation_source:Option<Arc<SourceSite>>,
)->Result<()> {
    let d=&owner.definition;let mut cursor=SourceValueCursor{phase:0};let mut control=CustomFacts{arguments:args.len() as u64,..Default::default()};
    let mut source=None;let mut target=None;let mut head=None;let mut count=None;
    let mut project=None;let mut identity=None;let mut combine=None;
    let mut write_regions=BTreeMap::new();let mut prefix_guarantees=Vec::new();let mut reads=Vec::new();
    loop {
        let step = run_custom_collection(kind, u32::from(map), &mut cursor, &mut control, |step, control| {
            match step.need {
            CustomNeed::Source=>{
                let value=prefix::typed_field(program,env,&args.at(step.argument as usize),d,facts)?;
                control.source=value.0 as u64;control.source_access=value.2 as u32;
                if let Some(prefix)=value.3{control.has_prefix=1;control.prefix_count=prefix.binding as u64;control.prefix_word=prefix.word;}
                source=Some(value);
            },
            CustomNeed::Head=>{
                let value=prefix::field(program,env,&args.at(step.argument as usize),d,facts,Scalar::Bool)?;
                control.heads=value.0 as u64;control.head_access=value.2 as u32;
                if let Some(prefix)=value.3{control.has_head_prefix=1;control.head_count=prefix.binding as u64;control.head_count_word=prefix.word;}
                head=Some(value);
            },
            CustomNeed::Target=>{
                let value=collective_value_field(program,env,&args.at(step.argument as usize),d)?;
                control.target=value.0 as u64;control.target_access=value.2 as u32;target=Some(value);
            },
            CustomNeed::Types=>{
                let source_ty=&source.as_ref().unwrap().4;let ty=&target.as_ref().unwrap().3;
                control.same=u32::from(source_ty==ty);control.source_views=u32::from(source_ty.contains_views());control.target_views=u32::from(ty.contains_views());
            },
            CustomNeed::Access=>{
                let (source,word,_,_,source_ty)=source.as_ref().unwrap();let (target,target_word,_,ty)=target.as_ref().unwrap();
                control.source_overlap=u32::from(prefix::fields_overlap(*source,*word,source_ty,*target,*target_word,ty));
                if let Some((heads,word,_,_))=head{control.head_overlap=u32::from(prefix::fields_overlap(heads,word,&Ty::scalar(Scalar::Bool),*target,*target_word,ty));}
            },
            CustomNeed::Count=>{
                let (binding,word,access)=collective_field(program,env,&args.at(step.argument as usize),d,Scalar::U32)?;
                control.count=binding as u64;control.count_access=access as u32;count=Some(PrefixCount{binding,word});
            },
            CustomNeed::CountShape=>{let size=program.buffers[count.unwrap().binding].count;control.count_known=u32::from(size.is_some());control.count_size=size.unwrap_or(0);},
            CustomNeed::TargetShape=>{let size=program.buffers[target.as_ref().unwrap().0].count;control.target_known=u32::from(size.is_some());control.target_size=size.unwrap_or(0);},
            CustomNeed::Capacity=>{
                let source_size=program.buffers[source.as_ref().unwrap().0].count;let target_size=program.buffers[target.as_ref().unwrap().0].count;
                control.source_known=u32::from(source_size.is_some());control.source_size=source_size.unwrap_or(0);
                control.target_known=u32::from(target_size.is_some());control.target_size=target_size.unwrap_or(0);
            },
            CustomNeed::Fields=>{
                let (binding,base,_,ty)=target.as_ref().unwrap();let mut context=CollectiveWrite{program,facts,binding:*binding,regions:&mut write_regions,proof:None};
                unsafe{collective_write_fields((ty as *const Ty).cast(),(&mut context as *mut CollectiveWrite<'_>).cast(),*base,ty.components.len() as u64,collective_component,collective_written)};
            },
            CustomNeed::CountWrite=>{
                let count=count.unwrap();let mut context=CollectiveWrite{program,facts,binding:count.binding,regions:&mut write_regions,proof:None};
                unsafe{collective_write_count((&mut context as *mut CollectiveWrite<'_>).cast(),count.word,collective_written)};
            },
            CustomNeed::GrantInput=>{
                let relation=PrefixRelation{domain_region:None,domain:target.as_ref().unwrap().0,count:source.as_ref().unwrap().3.unwrap()};facts.grant(relation);prefix_guarantees.push(relation);
            },
            CustomNeed::GrantOutput=>{
                let relation=PrefixRelation{domain_region:None,domain:target.as_ref().unwrap().0,count:count.unwrap()};facts.grant(relation);prefix_guarantees.push(relation);
            },
            CustomNeed::Reads=>{
                let value=unsafe{collective_reads(control.source,control.has_prefix,control.prefix_count,0,0)};
                reads.extend_from_slice(&[value.first as usize,value.second as usize,value.third as usize][..value.count as usize]);
            },
                _ => unsafe { std::hint::unreachable_unchecked() },
            }
            Ok(())
        })?;
        match step.need {
            CustomNeed::Project=>project=Some(unsafe{world.call(value_kernel(world,program,env,owner,&domain_path,&args.at(step.argument as usize),&target.as_ref().unwrap().3,&[&source.as_ref().unwrap().4],native_functions)).await}?),
            CustomNeed::Identity=>identity=Some(unsafe{world.call(value_kernel(world,program,env,owner,&domain_path,&args.at(step.argument as usize),&target.as_ref().unwrap().3,&[],native_functions)).await}?),
            CustomNeed::Combine=>combine=Some(unsafe{world.call(value_kernel(world,program,env,owner,&domain_path,&args.at(step.argument as usize),&target.as_ref().unwrap().3,&[&target.as_ref().unwrap().3,&target.as_ref().unwrap().3],native_functions)).await}?),
            CustomNeed::Publish=>{
                let (source,source_word,_,prefix,source_ty)=source.unwrap();let (target,target_word,_,ty)=target.unwrap();let mut writes=vec![target];
                let values=CustomReduction{fields:Reduction{source,source_word,target,target_word},source_ty,ty,project,identity:identity.unwrap(),combine:combine.unwrap()};
                let operation=match step.operation{
                    ValueOperation::Reduce=>Operation::CustomReduce(values),
                    ValueOperation::Scan=>Operation::CustomScan(CustomScan{values,head_word:head.map(|(_,word,_,_)|word)}),
                    ValueOperation::SegmentedReduce=>{let count=count.unwrap();writes.push(count.binding);Operation::CustomSegmentedReduce(CustomSegmentedReduction{values,head_word:head.unwrap().1,count})},
                };
                program.stages.push(Stage{operation_source,generated_origin:None,domain:source,prefix,selection:None,operation,boundary_before:true,
                    registers:Vec::new(),locals:Default::default(),code:Vec::new(),reads:reads.clone(),writes,write_regions,prefix_guarantees,element_guarantees:Vec::new(),cross_access:reads,tiles:Vec::new()});
                return Ok(());
            },
            CustomNeed::Error=>{
                let (code,message)=match step.error{
                    CustomError::Arity=>("B169","自定义集合需要源字段、目标字段、单位元和合并函数；分段形式在源值后提供同源 bool 段头，分段归约在目标后提供输出计数，映射形式在单位元前提供投影函数"),
                    CustomError::Head=>("B170","分段起点必须来自同一可读输入记录，和源值共享元素域"),
                    CustomError::Type=>("B175","无投影的集合需要相同普通值类型，聚合值不能持有资源引用"),
                    CustomError::Access=>("B170","集合需要可读输入和可写输出，目标不能覆盖源值、段头或输入域计数"),
                    CustomError::CountAccess=>("B170","分段归约需要独立的可写目标与输出计数，不能改写输入域计数"),
                    CustomError::CountShape=>("B171","分段归约计数必须为形状 1 的 u32 计数字段"),
                    CustomError::Capacity=>("B188","扫描／分段归约输出容量必须容纳全部源元素"),
                    CustomError::TargetShape=>("B171","归约输出形状必须为 1"),
                };return d.source.fail(span,code,message);
            },
            _ => unsafe { std::hint::unreachable_unchecked() },
        }
    }
}

mod prefix_append {
    use super::*;
    use std::ffi::c_void;

    #[allow(dead_code)] // Produced by bootstrap.function_body.
    #[repr(u32)]
    enum PrefixOutputKind { BadArguments, BadOutput, Name }

    #[repr(C)]
    struct PrefixOutput {
        kind: PrefixOutputKind,
        name: crate::syntax::wire::Text,
    }

    #[allow(dead_code)] // Produced by bootstrap.function_body.
    #[repr(u32)]
    enum Admission { Accepted, Views, Domain, Pair }

    #[repr(C)]
    struct ClearPlan {
        allowed: u32,
        end: u32,
        bits: Bits,
        boundary: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.function_body::prefix_output"]
        fn prefix_output(source: crate::syntax::wire::StorageView, args: crate::syntax::wire::Slice, count: usize) -> PrefixOutput;
        #[link_name = "bootstrap.function_body::append_targets"]
        fn append_targets(output: usize, counter: usize, target: Access, count: Access, initialized: u32, single_u32: u32) -> u32;
        #[link_name = "bootstrap.function_body::append_admission"]
        fn append_admission(views: u32, overlaps: u32, target: usize, count: usize, word: u32,
            context: *mut PositionAppendIter<'_>, next: unsafe extern "C" fn(*mut PositionAppendIter<'_>) -> PositionAppend) -> Admission;
        #[link_name = "bootstrap.function_body::append_fields"]
        fn append_fields(count: usize, context: *mut c_void, field: unsafe extern "C" fn(*mut c_void, usize));
        #[link_name = "bootstrap.function_body::clear_prefix_plan"]
        fn clear_prefix_plan(output: usize, counter: usize, target: Access, count: Access, single: u32, word: u32) -> ClearPlan;
    }

    pub(in crate::check) fn clear_prefix(
        program: &mut Program, env: &BTreeMap<String, Root>, args: &Expressions, d: &Definition,
        span: Span, facts: &mut prefix::Facts, trigger: Option<Arc<SourceSite>>,
    ) -> Result<crate::check::compiled_contract::domain::Output> {
        let source = args.source_view();
        let output = unsafe { prefix_output(source.storage(), args.source_slice(), 2) };
        let (target, target_access) = match output.kind {
            PrefixOutputKind::BadArguments =>
                return d.source.fail(span, "B220", "clear_prefix(输出, 计数字段) 需要两个参数"),
            PrefixOutputKind::BadOutput =>
                return d.source.fail(args.at(0).span(), "B190", "集合输入／输出需要命名 dataset"),
            PrefixOutputKind::Name => match env.get(source.text(output.name)) {
                Some(Root::Data(binding, access)) => (*binding, *access),
                _ => return d.source.fail(args.at(0).span(), "B190", "集合输入／输出需要命名 dataset"),
            },
        };
        let (binding, word, count_access) = collective_field(program, env, &args.at(1), d, Scalar::U32)?;
        let plan = unsafe { clear_prefix_plan(target, binding, target_access, count_access,
            u32::from(program.buffers[binding].count == Some(1)), word) };
        if plan.allowed == 0 {
            return d.source.fail(span, "B221", "clear_prefix 需要独立的普通可写输出和形状 1 的 u32 计数字段");
        }
        let relation = PrefixRelation {
            domain_region: None, domain: target, count: PrefixCount { binding, word },
        };
        facts.written(program, binding, word, plan.end, None);
        facts.grant(relation);
        let origin = Arc::new(GeneratedOrigin { reason: GenerationReason::ClearPrefix,
            trigger: trigger.map(GenerationAnchor::Syntax) });
        let code = vec![
            Inst::generated(InstKind::Constant(0, Scalar::U32, plan.bits), origin.clone()),
            Inst::generated(InstKind::Store { binding, index: 0, word, value: 0 }, origin.clone()),
        ];
        program.stages.push(Stage {
            operation_source: None, generated_origin: Some(origin), domain: binding,
            prefix: None, selection: None, operation: Operation::Map, boundary_before: plan.boundary != 0,
            registers: vec![Scalar::U32], locals: Default::default(), code, reads: Vec::new(),
            writes: vec![binding], write_regions: BTreeMap::from([(binding, BTreeSet::from([(word, plan.end)]))]),
            prefix_guarantees: vec![relation], element_guarantees: Vec::new(),
            cross_access: Vec::new(), tiles: Vec::new(),
        });
        Ok(crate::check::compiled_contract::domain::Output { binding, domain: None, words: vec![word] })
    }

    struct AppendFields<'a, 'w> {
        builder: &'a mut Builder<'w>,
        target: usize,
        value: &'a Value,
        fields: Vec<(u32, Reg)>,
    }

    unsafe extern "C" fn append_field(context: *mut c_void, index: usize) {
        let append = unsafe { &mut *context.cast::<AppendFields<'_, '_>>() };
        let (scalar, word) = append.value.ty.components[index];
        append.builder.memory_regions.entry(append.target).or_default().1
            .insert((word, word + scalar.size()), None);
        append.fields.push((word, append.value.regs[index]));
    }

    impl Builder<'_> {
        pub(in crate::check) async fn append(&mut self, args: &Expressions, span: Span) -> Result<Option<Value>> {
            let source = args.source_view();
            let output = unsafe { prefix_output(source.storage(), args.source_slice(), 3) };
            let target = match output.kind {
                PrefixOutputKind::BadArguments =>
                    return self.fail(span, "B220", "append(输出, 计数字段, 完整记录值) 需要三个参数"),
                PrefixOutputKind::BadOutput =>
                    return self.fail(args.at(0).span(), "B221", "append 输出需要命名 dataset"),
                PrefixOutputKind::Name => match self.env.get(source.text(output.name)) {
                    Some(Binding::Data(view)) => view.binding,
                    _ => return self.fail(args.at(0).span(), "B221", "append 输出需要命名 dataset"),
                },
            };
            let (binding, word, ty) = self.dataset_field(&args.at(1))?;
            let count = PrefixCount { binding, word };
            let allowed = unsafe { append_targets(target, binding, self.view_access[&target], self.view_access[&binding],
                u32::from(self.initialized.contains(&Position::Element(binding, word))),
                u32::from(self.program.buffers[binding].count == Some(1) && ty == Ty::scalar(Scalar::U32))) };
            if allowed == 0 {
                return self.fail(span, "B221", "append 需要普通独占元素／tile 输入域之外的可写输出及独立 inout 形状 1 资源中的 u32 计数字段；两者不能别名");
            }
            let argument = args.at(2);
            let Some(value) = (unsafe { self.world.call(self.expr(&argument)).await })? else { return Ok(None); };
            self.require_same(&self.program.buffers[target].ty, &value.ty, argument.span())?;
            let overlaps = self.element_domains.contains(&target) || self.element_domains.contains(&binding);
            let admission = unsafe { append_admission(u32::from(value.ty.contains_views()), u32::from(overlaps),
                target, binding, word, &mut self.appends.iter(), next_position_append) };
            match admission {
                Admission::Accepted => {}
                Admission::Views =>
                    return self.fail(argument.span(), "B185", "append不能写出持久view载荷；原引用图须保持"),
                Admission::Domain =>
                    return self.fail(span, "B221", "append 输出／计数不能与本阶段普通独占元素或 tile 输入域重叠"),
                Admission::Pair =>
                    return self.fail(span, "B222", "同一并行阶段的 append 输出与计数必须一对一配对"),
            }
            self.appends.insert(target, count);
            self.reads.insert(binding);
            self.writes.extend([target, binding]);
            self.memory_regions.entry(binding).or_default().1.insert((word, word + 4), None);
            self.cross_access.extend([target, binding]);
            let accepted = self.reg(Scalar::Bool);
            let width = value.ty.components.len();
            let mut append = AppendFields { builder: self, target, value: &value, fields: Vec::with_capacity(width) };
            unsafe { append_fields(width, std::ptr::from_mut(&mut append).cast(), append_field) };
            let fields = append.fields;
            self.emit(InstKind::Append(Append { accepted, target, count, values: fields }));
            Ok(Some(Value {
                proof: bounds::Proof::default(), literal: false, ty: Ty::scalar(Scalar::Bool),
                regs: vec![accepted], uniform: false, constant: None,
            }))
        }
    }
}

pub(super) use prefix_append::clear_prefix;
