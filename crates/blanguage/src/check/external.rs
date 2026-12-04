//! 外部调用的 ABI 声明是信任边界；实参借用统一判定别名，ABI 只投影实际位置。
use super::*;
use cooperative::Argument;
use std::{collections::VecDeque, ffi::c_void, ptr};

pub(crate) async fn check_declaration(world: &World, instance: &crate::generics::Instance) -> Result<()> {
    let signature = unsafe { world.call(crate::c_function::named_signature(world, instance)).await }?;
    unsafe { world.call(outputs::validate_named(
        world, instance, |index| signature.parameter_type(index), &signature.result_name, signature.result.as_ref(),
    )).await }
}

impl Builder<'_> {
    pub(super) async fn read_argument(&mut self,expr:&Expr,expected:Option<&Ty>)->Result<Option<Argument>> {
        let mut cursor=ReadInputCursor {phase:0};let mut facts=ReadInputFacts::default();
        let mut reference=None;let mut place=None;let mut item=None;let mut owner=None;
        loop {let step=unsafe{read_input_step(cursor,facts)};cursor=step.cursor;match step.need {
            ReadInputNeed::Reference=>{reference=unsafe{self.world.call(self.application_reference(expr)).await}?;facts.present=u32::from(reference.is_some());},
            ReadInputNeed::BorrowedData=>return Ok(Some(Argument::BorrowedData(reference.take().unwrap()))),
            ReadInputNeed::Root=>{let name=unsafe{read_input_root(expr.signature_node())};facts.bound=u32::from(name.present!=0&&self.env.contains_key(expr.source_view().text(name.value)));},
            ReadInputNeed::IsPlace=>facts.place=u32::from(self.is_place(expr)),
            ReadInputNeed::Temporary=>facts.temporary=u32::from(self.temporary_projection(expr)),
            ReadInputNeed::Type=>facts.owns=u32::from(unsafe{self.world.call(self.read_expression_type(expr)).await}?.is_some_and(|ty|ty.owns_resources())),
            ReadInputNeed::Place=>{place=unsafe{self.world.call(self.place(expr)).await}?;facts.present=u32::from(place.is_some());},
            ReadInputNeed::Storage=>facts.storage=match place.as_ref().unwrap().storage(){Place::Local(..)|Place::Reference{..}|Place::ApplicationElement{..}=>1,Place::Element{..}=>2,_=>0},
            ReadInputNeed::Writable=>{let Place::Element{binding,..}=place.as_ref().unwrap().storage()else{unsafe{std::hint::unreachable_unchecked()}};facts.writable=u32::from(self.view_access[binding].writes());},
            ReadInputNeed::Initialize=>unsafe{self.world.call(self.require_initialized(place.as_ref().unwrap(),expr.span())).await}?,
            ReadInputNeed::Borrow=>return Ok(Some(Argument::Reference(self.borrow_owned(place.take().unwrap())))),
            ReadInputNeed::Aggregate=>{if let Some((value,name))=unsafe{self.world.call(self.read_aggregate(expr,expected)).await}?{item=Some(value);owner=name;}facts.present=u32::from(item.is_some());facts.kind=item.as_ref().map_or(0,returns::Returned::kind);facts.owner=u32::from(owner.is_some());},
            ReadInputNeed::Application=>{let returns::Returned::OwnedValue(value)=item.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};facts.application=u32::from(value.place.as_ref().is_some_and(|place|matches!(place.storage(),Place::ApplicationElement{..})));},
            ReadInputNeed::OwnedReference=>{let returns::Returned::OwnedValue(value)=item.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};return Ok(Some(Argument::OwnedReference{place:value.place().unwrap(),value,owner:None}));},
            ReadInputNeed::Scoped=>return Ok(Some(Argument::Scoped{value:item.take().unwrap(),owner:owner.take().unwrap()})),
            ReadInputNeed::Resource=>return Ok(Some(Argument::resource(item.take().unwrap()))),
            ReadInputNeed::Empty=>return Ok(None),
        }}
    }
    pub(super) fn call_reference(&mut self, place: &Place, access: Access, expose_writes: bool, span: Span) -> Result<CallReference> {
        let base = match place {
            Place::Indexed { base, .. } => ReferenceKind::of(base),
            _ => ReferenceKind::Other,
        };
        let plan = unsafe { plan_call_reference(ReferenceKind::of(place), base, u32::from(self.atomic_storage(place)), access) };
        let result = match plan.form {
            CallReferenceForm::BadAtomic => return self.fail(span, "B214", "原子位置只能转借给atomic参数"),
            CallReferenceForm::BadStorage => return self.fail(span, "B264", "外部引用需要 CPU 普通值的实际存储"),
            CallReferenceForm::Reference => {
                let Place::Reference { address, words, .. } = place else { unsafe { std::hint::unreachable_unchecked() } };
                let zero = self.constant(Scalar::U32, 0).regs[0];
                let (source, word) = address.source_at(words[0], zero);
                CallReference { storage: CallStorage::Indexed(source), offset: None, word }
            }
            CallReferenceForm::Local => {
                let (Place::Local(_, _, storage) | Place::ReadOnlyLocal(_, _, storage, _)) = place
                    else { unsafe { std::hint::unreachable_unchecked() } };
                CallReference {
                    storage: CallStorage::Local { base: storage.start, len: storage.len() },
                    offset: None, word: first_reference_word(place, &self.locals),
                }
            }
            CallReferenceForm::Element | CallReferenceForm::IndexedElement => {
                let (source, offset) = match place {
                    Place::Indexed { base, offset, .. } => (&**base, Some(*offset)),
                    _ => (place, None),
                };
                let Place::Element { binding, index, words, .. } = source
                    else { unsafe { std::hint::unreachable_unchecked() } };
                if plan.reading != 0 { self.reads.insert(*binding); }
                if plan.writing != 0 { self.writes.insert(*binding); }
                if *index != self.global_index { self.cross_access.insert(*binding); }
                let word = if offset.is_some() { first_reference_word(place, &self.locals) } else { words[0] };
                CallReference { storage: CallStorage::Indexed(IndexedSource::Data { binding: *binding, index: *index }), offset, word }
            }
            CallReferenceForm::Application | CallReferenceForm::IndexedApplication => {
                let (base, offset, words) = match place {
                    Place::Indexed { base, offset, words, .. } => (&**base, Some(*offset), words),
                    Place::ApplicationElement { words, .. } => (place, None, words),
                    _ => unsafe { std::hint::unreachable_unchecked() },
                };
                let Place::ApplicationElement { handle, identity, index, stride, .. } = base
                    else { unsafe { std::hint::unreachable_unchecked() } };
                let components = place.ty().components.iter().zip(words).map(|(&(scalar, _), &word)| (scalar, word));
                let (address, index, stride) =
                    self.application_memory(*handle, *identity, *index, *stride, expose_writes, offset, components, span)?;
                CallReference {
                    storage: CallStorage::Indexed(IndexedSource::View { address, index, stride: ElementStride::Constant(u64::from(stride)) }),
                    offset, word: first_reference_word(place, &self.locals),
                }
            }
            CallReferenceForm::View | CallReferenceForm::IndexedView => {
                let (base, offset) = match place {
                    Place::Indexed { base, offset, .. } => (&**base, Some(*offset)),
                    _ => (place, None),
                };
                let Place::ViewElement { address, index, stride, .. } = base else { unsafe { std::hint::unreachable_unchecked() } };
                let storage = CallStorage::Indexed(IndexedSource::View { address: *address, index: *index, stride: *stride });
                CallReference { storage, offset, word: first_reference_word(place, &self.locals) }
            }
            CallReferenceForm::IndexedReference => {
                let (base, offset, words) = place.indexed_parts();
                let scalar = place.ty().components[0].0;
                let (source, offset, word) = self.array_memory(base, offset, words[0], scalar, expose_writes, span)?;
                CallReference { storage: CallStorage::Indexed(source), offset: Some(offset), word }
            }
            CallReferenceForm::IndexedLocal => {
                let (base, offset, words) = place.indexed_parts();
                let (storage, word) = self.indexed_local_word(base, words[0]);
                CallReference { storage: CallStorage::Local { base: storage.start, len: storage.len() }, offset: Some(offset), word }
            }
        };
        self.data_access(place, access, None);
        Ok(result)
    }
    pub(super) async fn external_reference(
        &mut self,
        place: &Place,
        access: Access,
        expose_writes: bool,
        span: Span,
    ) -> Result<CallReference> {
        if !unsafe { self.world.call(self.reference_is_contiguous(place, span)).await }? {
            return self.fail(span,"B264","C ABI 借用需要按参数布局连续、顺序匹配且对齐的真实存储；符号位置需由 requires contiguous 指明这一前提");
        }
        self.call_reference(place, access, expose_writes, span)
    }
    #[inline(never)]
    pub(super) async fn external_call(&mut self, instance: &crate::generics::Instance, args: Vec<Argument>, span: Span, generated_origin: Option<Arc<GeneratedOrigin>>) -> Result<Option<Value>> {
        let d = &instance.definition;
        let signature = unsafe { self.world.call(crate::c_function::named_signature(self.world, instance)).await }?;
        let name = d.function.external().unwrap();
        let target = CallTarget::External(ExternalName {library: name.library().into(), symbol: name.symbol().into()});
        unsafe { self.world.call(self.c_call(
            target, &signature.parameters, args, signature.result, signature.never,
            Some(instance.into()), span, generated_origin,
        )).await }
    }

    pub(super) async fn function_value_call(&mut self, callee_span: Span, args: &Expressions, span: Span,
        lower: impl std::ops::AsyncFnOnce(&mut Self) -> Result<Option<Value>>) -> Result<Option<returns::Returned>> {
        unsafe { self.world.call(self.function_value_arguments(callee_span,span,lower,async |builder,parameters|
            unsafe { builder.world.call(builder.call_arguments(cooperative::CallParameters::CFunction(parameters,span),args,span)).await })).await }
    }
    pub(super) async fn function_value_arguments(&mut self,callee_span:Span,span:Span,
        lower:impl std::ops::AsyncFnOnce(&mut Self)->Result<Option<Value>>,
        prepare:impl std::ops::AsyncFnOnce(&mut Self,&[CallParameter])->Result<Option<Vec<Argument>>>)->Result<Option<returns::Returned>> {
        let mut cursor=ReadInputCursor{phase:0};let mut facts=FunctionValueFacts{cpu:u32::from(self.program.target==Target::Cpu),present:0,signature:0,nonzero:0,contracts:0};
        let mut lower=Some(lower);let mut prepare=Some(prepare);let mut value=None;let mut signature=None;let mut arguments=None;
        let with_contract=loop{let step=unsafe{function_value_step(cursor,facts)};cursor=step.cursor;match step.need{
            FunctionValueNeed::BadTarget=>return self.fail(span,"B265","原生C函数地址只能在CPU位置调用"),
            FunctionValueNeed::Lower=>{value=lower.take().unwrap()(self).await?;facts.present=u32::from(value.is_some());},
            FunctionValueNeed::Empty=>return Ok(None),
            FunctionValueNeed::Kind=>facts.signature=u32::from(value.as_ref().unwrap().ty.function.is_some()),
            FunctionValueNeed::BadKind=>return self.fail(callee_span,"B263","间接调用目标需要cfn原生C签名值"),
            FunctionValueNeed::Nonzero=>facts.nonzero=u32::from(value.as_ref().unwrap().is_nonzero()),
            FunctionValueNeed::Zero=>return self.fail(callee_span,"B137","调用cfn需要已证明的非零目标；使用同签名空值比较或requires nonzero"),
            FunctionValueNeed::Signature=>{let function=value.as_ref().unwrap().ty.function.as_deref().unwrap();signature=Some(unsafe{self.world.call(crate::c_function::signature(self.world,function,self.scope.source(),span,self.scope.module(),self.scope.imports())).await}?);},
            FunctionValueNeed::Arguments=>{arguments=prepare.take().unwrap()(self,&signature.as_ref().unwrap().0).await?;facts.present=u32::from(arguments.is_some());},
            FunctionValueNeed::Contracts=>facts.contracts=u32::from(!value.as_ref().unwrap().ty.function.as_deref().unwrap().contracts.is_empty()),
            FunctionValueNeed::ReadyPlain=>break false,
            FunctionValueNeed::ReadyContract=>break true,
        }};
        let value=value.unwrap();let(parameters,result,never)=signature.unwrap();
        let scope=with_contract.then(||self.scope.clone());
        let contract=scope.as_ref().map(|scope|outputs::Contract::signature(scope.source(),scope.module(),scope.imports(),parameters.len(),&value.ty.function.as_deref().unwrap().contracts,span));
        unsafe{self.world.call(self.c_call(CallTarget::Indirect(value.regs[0]),&parameters,arguments.unwrap(),result,never,contract,span,None)).await}
            .map(|value|value.map(returns::Returned::value))
    }
    #[inline(never)]
    async fn c_call(&mut self, target: CallTarget, parameters: &[CallParameter], args: Vec<Argument>, result: Option<Ty>,
        never: bool, definition: Option<outputs::Contract<'_>>, span: Span, generated_origin: Option<Arc<GeneratedOrigin>>) -> Result<Option<Value>> {
        let input = CCallInput {
            count: parameters.len().min(args.len()) as u64,
            cpu: u32::from(self.program.target == Target::Cpu),
            never_returns: u32::from(never),
            contract: u32::from(definition.is_some()),
        };
        let mut call = CInvocation {
            builder: self, parameters, definition, span, never, source: args.into_iter(),
            result, target: Some(target), generated_origin,
            argument: None, reference: None, arguments: Vec::new(),
            written: VecDeque::new(), held: VecDeque::new(), capture_names: BTreeSet::new(),
            output_inputs: BTreeMap::new(), memory: Vec::new(), memory_use: None,
            values: Vec::new(), returned: None, output: None, guards: Vec::new(), error: None,
        };
        let mut cursor = CCallCursor { next: 0, written: 0, held: 0, phase: 0, access: Access::Value };
        let mut declared = 0;
        loop {
            let request = unsafe {
                invoke_c_call(&mut cursor, input, declared, ptr::from_mut(&mut call).cast(), CInvocation::HOST)
            };
            let world = call.builder.world;
            match request.need {
                CCallNeed::BadTarget => return call.builder.fail(span, "B265", "C ABI调用只能在CPU位置执行"),
                CCallNeed::Invalid => return call.builder.fail(span, "B263", "C ABI实参只接收普通值及实际位置"),
                CCallNeed::Failed => return Err(call.error.take().unwrap()),
                CCallNeed::Reference => {
                    let CallParameterKind::Reference { ty, .. } = &call.parameters[request.index as usize].kind else {
                        unsafe { std::hint::unreachable_unchecked() }
                    };
                    let place = match call.argument.take().unwrap() {
                        Argument::Reference(owner) => {
                            if request.reading != 0 {
                                call.memory[0].0.union(&call.builder.address_contents(ty, &owner.proof));
                            }
                            owner.place
                        }
                        Argument::Atomic(place) => place,
                        _ => unsafe { std::hint::unreachable_unchecked() },
                    };
                    call.builder.require_same(ty, place.ty(), span)?;
                    let access = request.access;
                    let borrow = if access == Access::Atomic {
                        unsafe { world.call(call.builder.atomic_position_borrows(&place, span)).await }?
                    } else {
                        let origin = unsafe { world.call(call.builder.position_origin(&place, span)).await }?;
                        view::Borrow::source(view::Source::Position(Arc::new(origin)))
                    };
                    call.memory.push((borrow, Some(access)));
                    let address = unsafe {
                        world.call(call.builder.external_reference(&place, access, access.writes(), span)).await
                    }?;
                    call.reference = Some((place, address));
                }
                CCallNeed::Prove => unsafe {
                    world.call(contracts::prove_c_inputs(call.builder, call.definition.unwrap(), &call.output_inputs, span)).await
                }?,
                CCallNeed::Memory => {
                    let memory = std::mem::take(&mut call.memory);
                    call.memory_use = Some(unsafe { world.call(call.builder.call_address_memory(memory, span)).await }?);
                }
                CCallNeed::Guards => {
                    let (index, place) = call.output.as_ref().unwrap();
                    let definition = call.definition.unwrap();
                    call.guards = unsafe {
                        world.call(outputs::guards(call.builder, definition, *index, place.ty(), &call.output_inputs, call.returned.as_ref())).await
                    }?;
                    declared = u32::from(outputs::declared(definition, *index));
                }
                CCallNeed::Assign => {
                    let place = &call.output.as_ref().unwrap().1;
                    let proof = bounds::Proof::default().with_external_borrows(place.ty());
                    unsafe { world.call(call.builder.assign_owned_proof(place, proof, false)).await }?;
                }
                CCallNeed::Finish => {
                    let name = call.held.pop_front().unwrap();
                    unsafe { world.call(call.builder.finish_scoped_argument(&name, span)).await }?;
                }
                CCallNeed::Stop => { call.builder.flow = Flow::STOP; return Ok(None); }
                CCallNeed::Complete => return Ok(call.returned),
            }
        }
    }
}

#[derive(Clone, Copy)]
#[repr(u32)]
enum CArgumentKind { Other, Value, Reference, Scoped, Atomic }
impl CArgumentKind {
    fn of(argument: &Argument) -> Self {
        match argument {
            Argument::Value(_) => Self::Value,
            Argument::Reference(_) => Self::Reference,
            Argument::Scoped { .. } => Self::Scoped,
            Argument::Atomic(_) => Self::Atomic,
            _ => Self::Other,
        }
    }
}
#[repr(C)]
struct CCallParameter { kind: CArgumentKind, access: Access, reference: u32 }
#[derive(Clone, Copy)]
#[repr(C)]
struct CCallInput { count: u64, cpu: u32, never_returns: u32, contract: u32 }
#[repr(C)]
struct CCallCounts { written: u64, held: u64 }
#[repr(C)]
struct CCallCursor { next: u64, written: u64, held: u64, phase: u32, access: Access }

#[repr(u32)]
enum CCallNeed { BadTarget, Invalid, Failed, Reference, Prove, Memory, Guards, Assign, Finish, Stop, Complete }
#[repr(C)]
struct CCallRequest { need: CCallNeed, index: u64, access: Access, reading: u32 }
#[repr(C)]
struct CCallHost {
    begin: unsafe extern "C" fn(*mut c_void),
    inspect: unsafe extern "C" fn(*mut c_void, u64) -> CCallParameter,
    hold: unsafe extern "C" fn(*mut c_void) -> CArgumentKind,
    materialize: unsafe extern "C" fn(*mut c_void),
    append_value: unsafe extern "C" fn(*mut c_void, u64) -> u32,
    append_reference: unsafe extern "C" fn(*mut c_void, u64, u32),
    registers: unsafe extern "C" fn(*mut c_void),
    emit: unsafe extern "C" fn(*mut c_void),
    returned: unsafe extern "C" fn(*mut c_void) -> CCallCounts,
    take_output: unsafe extern "C" fn(*mut c_void),
    all_guards: unsafe extern "C" fn(*mut c_void),
    forget: unsafe extern "C" fn(*mut c_void) -> u32,
    initialize: unsafe extern "C" fn(*mut c_void),
}
unsafe extern "C" {
    #[link_name = "bootstrap.call_arguments::invoke_c_call"]
    fn invoke_c_call(cursor: &mut CCallCursor, input: CCallInput, declared: u32, context: *mut c_void, host: CCallHost) -> CCallRequest;
}

struct CInvocation<'builder, 'world, 'call> {
    builder: &'builder mut Builder<'world>,
    parameters: &'call [CallParameter],
    definition: Option<outputs::Contract<'call>>,
    span: Span,
    never: bool,
    source: std::vec::IntoIter<Argument>,
    result: Option<Ty>,
    target: Option<CallTarget>,
    generated_origin: Option<Arc<GeneratedOrigin>>,
    argument: Option<Argument>,
    reference: Option<(Place, CallReference)>,
    arguments: Vec<CallArgument>,
    written: VecDeque<(usize, Place)>,
    held: VecDeque<String>,
    capture_names: BTreeSet<String>,
    output_inputs: BTreeMap<String, Value>,
    memory: Vec<(view::Borrow, Option<Access>)>,
    memory_use: Option<usize>,
    values: Vec<Reg>,
    returned: Option<Value>,
    output: Option<(usize, Place)>,
    guards: Vec<owned_presence::Presence>,
    error: Option<Diagnostic>,
}

impl CInvocation<'_, '_, '_> {
    const HOST: CCallHost = CCallHost {
        begin: Self::begin, inspect: Self::inspect, hold: Self::hold, materialize: Self::materialize,
        append_value: Self::append_value, append_reference: Self::append_reference,
        registers: Self::registers, emit: Self::emit, returned: Self::returned, take_output: Self::take_output,
        all_guards: Self::all_guards, forget: Self::forget, initialize: Self::initialize,
    };

    unsafe fn state<'a>(context: *mut c_void) -> &'a mut Self { unsafe { &mut *context.cast::<Self>() } }

    unsafe extern "C" fn begin(context: *mut c_void) {
        let call = unsafe { Self::state(context) };
        let (opaque, names) = call.definition.map_or_else(
            || (Some(Access::InOut), BTreeSet::new()), |contract| contract.c_call_inputs(!call.never),
        );
        call.capture_names = names;
        call.memory.push((view::Borrow::source(view::Source::External), opaque));
    }

    unsafe extern "C" fn inspect(context: *mut c_void, index: u64) -> CCallParameter {
        let call = unsafe { Self::state(context) };
        let argument = call.source.next().unwrap();
        let kind = CArgumentKind::of(&argument);
        call.argument = Some(argument);
        let (access, reference) = match call.parameters[index as usize].kind {
            CallParameterKind::Value(_) => (Access::Value, 0),
            CallParameterKind::Reference { access, .. } => (access, 1),
        };
        CCallParameter { kind, access, reference }
    }

    unsafe extern "C" fn hold(context: *mut c_void) -> CArgumentKind {
        let call = unsafe { Self::state(context) };
        let Argument::Scoped { value, owner } = call.argument.take().unwrap() else {
            unsafe { std::hint::unreachable_unchecked() }
        };
        call.held.push_back(owner);
        let argument = Argument::resource(value);
        let kind = CArgumentKind::of(&argument);
        call.argument = Some(argument);
        kind
    }

    unsafe extern "C" fn materialize(context: *mut c_void) {
        let call = unsafe { Self::state(context) };
        let Argument::Value(value) = call.argument.take().unwrap() else { unsafe { std::hint::unreachable_unchecked() } };
        call.argument = Some(Argument::Reference(call.builder.materialize_array(value, None)));
    }

    unsafe extern "C" fn append_value(context: *mut c_void, index: u64) -> u32 {
        let call = unsafe { Self::state(context) };
        let index = index as usize;
        let (CallParameterKind::Value(ty), Argument::Value(value)) =
            (&call.parameters[index].kind, call.argument.take().unwrap())
        else { unsafe { std::hint::unreachable_unchecked() } };
        if let Err(error) = call.builder.require_same(ty, &value.ty, call.span) {
            call.error = Some(error);
            return 0;
        }
        call.memory[0].0.union(&call.builder.address_contents(&value.ty, &value.proof));
        let name = (!call.capture_names.is_empty()).then(|| call.definition.unwrap().parameter_name(index))
            .filter(|name| call.capture_names.contains(name));
        let values = if let Some(name) = name {
            let registers = value.regs.clone();
            call.output_inputs.insert(name, value);
            registers
        } else {
            value.regs
        };
        call.arguments.push(CallArgument::Value {
            #[cfg(feature = "compiler")]
            origin: None,
            dataset_borrow: None,
            ty: ty.clone(),
            values,
        });
        1
    }

    unsafe extern "C" fn append_reference(context: *mut c_void, index: u64, retained: u32) {
        let call = unsafe { Self::state(context) };
        let index = index as usize;
        let CallParameterKind::Reference { ty, access } = &call.parameters[index].kind else {
            unsafe { std::hint::unreachable_unchecked() }
        };
        let (place, address) = call.reference.take().unwrap();
        if retained != 0 { call.written.push_back((index, place)); }
        call.arguments.push(CallArgument::Reference {
            #[cfg(feature = "compiler")]
            origin: None,
            ty: ty.clone(),
            access: *access,
            address,
        });
    }

    unsafe extern "C" fn registers(context: *mut c_void) {
        let call = unsafe { Self::state(context) };
        call.values = call.result.iter().flat_map(|ty| ty.components.iter().map(|(scalar, _)| *scalar))
            .map(|scalar| call.builder.reg(scalar)).collect();
    }

    unsafe extern "C" fn emit(context: *mut c_void) {
        let call = unsafe { Self::state(context) };
        let kind = InstKind::Call(Call {
            failure: None, error: None, target: call.target.take().unwrap(),
            arguments: std::mem::take(&mut call.arguments), memory: Vec::new(), memory_use: call.memory_use.take(),
            result: call.result.clone(), values: call.values.clone(),
        });
        let first = call.builder.code.len();
        if let Some(origin) = call.generated_origin.take() {
            call.builder.code.push(Inst::generated(kind, origin));
        } else {
            call.builder.emit(kind);
        }
        if let Some(declaration) = call.definition.and_then(outputs::Contract::declaration_origin) {
            let declaration = Arc::new(declaration);
            for instruction in &mut call.builder.code[first..] {
                instruction.reference_declaration(declaration.clone());
            }
        }
    }

    unsafe extern "C" fn returned(context: *mut c_void) -> CCallCounts {
        let call = unsafe { Self::state(context) };
        call.returned = call.result.take().map(|ty| Value {
            proof: bounds::Proof::default().with_external_borrows(&ty),
            ty, regs: std::mem::take(&mut call.values), literal: false, uniform: false, constant: None,
        });
        CCallCounts { written: call.written.len() as u64, held: call.held.len() as u64 }
    }

    unsafe extern "C" fn take_output(context: *mut c_void) {
        let call = unsafe { Self::state(context) };
        call.output = call.written.pop_front();
    }

    unsafe extern "C" fn all_guards(context: *mut c_void) {
        let call = unsafe { Self::state(context) };
        let ty = call.output.as_ref().unwrap().1.ty();
        call.guards = vec![owned_presence::Presence::All; ty.components.len()];
    }

    unsafe extern "C" fn forget(context: *mut c_void) -> u32 {
        let call = unsafe { Self::state(context) };
        let place = &call.output.as_ref().unwrap().1;
        match call.builder.forget_output_initialization(place, call.span) {
            Ok(()) => 1,
            Err(error) => { call.error = Some(error); 0 }
        }
    }

    unsafe extern "C" fn initialize(context: *mut c_void) {
        let call = unsafe { Self::state(context) };
        let (_, place) = call.output.take().unwrap();
        call.builder.initialize_output(&place, &call.guards);
    }
}

// Read the real Place mapping. Only its owning consumers collect these words.
enum ReferenceWords<'a> {
    Physical(&'a [u32], u32),
    Local(&'a [usize], &'a std::ops::Range<usize>, &'a BTreeMap<usize, Ty>),
}

impl<'a> ReferenceWords<'a> {
    fn iter(self) -> impl ExactSizeIterator<Item = u32> + 'a {
        let count = match &self {
            Self::Physical(words, _) => words.len(),
            Self::Local(slots, _, _) => slots.len(),
        };
        (0..count).map(move |index| match &self {
            Self::Physical(words, first) => *first + words[index],
            Self::Local(slots, storage, locals) => locals[&storage.end].components[slots[index] - storage.start].1,
        })
    }
}

fn reference_word_source<'a>(place: &'a Place, locals: &'a BTreeMap<usize, Ty>) -> Option<ReferenceWords<'a>> {
    Some(match place {
        Place::Reference { words, .. }
        | Place::Element { words, .. }
        | Place::ApplicationElement { words, .. }
        | Place::ViewElement { words, .. } => ReferenceWords::Physical(words, 0),
        Place::Local(_, slots, storage) | Place::ReadOnlyLocal(_, slots, storage, _) => {
            ReferenceWords::Local(slots, storage, locals)
        }
        Place::Indexed { base, words, .. } => {
            let first = match &**base {
                Place::Local(..) | Place::ReadOnlyLocal(..) => array::indexed_local_byte(base, locals, 0),
                _ => 0,
            };
            ReferenceWords::Physical(words, first)
        }
        _ => return None,
    })
}

fn first_reference_word(place: &Place, locals: &BTreeMap<usize, Ty>) -> u32 {
    reference_word_source(place, locals).unwrap().iter().next().unwrap()
}

pub(super) fn reference_words(place: &Place, locals: &BTreeMap<usize, Ty>) -> Option<Vec<u32>> {
    Some(reference_word_source(place, locals)?.iter().collect())
}
impl Builder<'_> {
    pub(super) async fn native_references(
        &mut self, place: &Place, access: Access, expose_writes: bool, span: Span, c_abi: bool,
    ) -> Result<Vec<(Ty, CallReference)>> {
        let ty = place.ty();
        let expose = expose_writes && access.writes();
        if c_abi {
            let address = unsafe { self.world.call(self.external_reference(place, access, expose, span)).await }?;
            return Ok(vec![(ty.clone(), address)]);
        }
        let layout = function_inputs::reference_layout(ty, false).form as u32;
        let components = matches!(place, Place::Reference { address: ReferenceAddress::Components(_), .. });
        match unsafe { plan_native_reference(layout, u32::from(components)) } {
            NativeReferenceForm::Empty => Ok(Vec::new()),
            NativeReferenceForm::Whole => Ok(vec![(ty.clone(), self.call_reference(place, access, expose, span)?)]),
            NativeReferenceForm::Parts => ty.components.iter().enumerate().map(|(index, &(scalar, _))| {
                let ty = Ty::scalar(scalar);
                let part = place.clone().project(ty.clone(), &[index]);
                Ok((ty, self.call_reference(&part, access, expose, span)?))
            }).collect(),
            NativeReferenceForm::Words => {
                if reference_word_source(place, &self.locals).is_none() {
                    return self.fail(span, "B264", "原生借用需要CPU普通值的实际位置");
                }
                let base = self.call_reference(place, access, expose, span)?;
                let words = reference_word_source(place, &self.locals).unwrap().iter();
                Ok(ty.components.iter().zip(words).map(|(&(scalar, _), word)| {
                    let mut address = base.clone();
                    address.word = word;
                    (Ty::scalar(scalar), address)
                }).collect())
            }
        }
    }

    pub(super) async fn reference_is_contiguous(&self, place: &Place, span: Span) -> Result<bool> {
        unsafe extern "C" fn next<I: Iterator<Item = ReferenceOffset>>(context: *mut c_void) -> ReferenceOffset {
            unsafe { &mut *context.cast::<I>() }.next().unwrap()
        }
        let ty = place.ty();
        let symbolic = matches!(place, Place::Reference { address: ReferenceAddress::Components(_), scope: Some(_), .. });
        match unsafe { plan_contiguous(u32::from(symbolic), ty.components.len() as u64) } {
            ContiguousForm::True => Ok(true),
            ContiguousForm::Assumed => {
                let Place::Reference { scope: Some(scope), words, .. } = place
                    else { unsafe { std::hint::unreachable_unchecked() } };
                unsafe { self.world.call(contracts::contiguous_assumed(self, *scope, words, ty, span)).await }
            }
            ContiguousForm::Physical => {
                let Some(source) = reference_word_source(place, &self.locals) else {
                    return self.fail(span, "B264", "C ABI借用需要CPU普通值的实际位置");
                };
                let mut words = source.iter();
                let first = words.next().unwrap();
                let count = (words.len() + 1).min(ty.components.len());
                let mut offsets = std::iter::once(first).chain(words).zip(&ty.components)
                    .map(|(word, (_, offset))| ReferenceOffset { word, offset: *offset });
                fn check<I: Iterator<Item = ReferenceOffset>>(first: u32, alignment: u32, count: usize, offsets: &mut I) -> bool {
                    unsafe { physical_contiguous(first, alignment, count as u64, ptr::from_mut(offsets).cast(), next::<I>) != 0 }
                }
                Ok(check(first, ty.align, count, &mut offsets))
            }
        }
    }
}

#[repr(C)]#[derive(Clone,Copy)]struct ReadInputCursor {phase:u32}
#[repr(C)]#[derive(Clone,Copy,Default)]struct ReadInputFacts {present:u32,bound:u32,place:u32,temporary:u32,owns:u32,storage:u32,writable:u32,kind:u32,owner:u32,application:u32}
#[repr(u32)]enum ReadInputNeed {Reference,BorrowedData,Root,IsPlace,Temporary,Type,Place,Storage,Writable,Initialize,Borrow,Aggregate,Application,OwnedReference,Scoped,Resource,Empty}
#[repr(C)]struct ReadInputStep {cursor:ReadInputCursor,need:ReadInputNeed}
unsafe extern "C" {
 #[link_name="bootstrap.call_arguments::read_input_root"]fn read_input_root(source:crate::syntax::wire::SignatureNode)->crate::syntax::wire::Optional<crate::syntax::wire::Text>;
 #[link_name="bootstrap.call_arguments::read_input_step"]fn read_input_step(cursor:ReadInputCursor,facts:ReadInputFacts)->ReadInputStep;
}

#[derive(Clone, Copy)]
#[repr(u32)]
enum ReferenceKind { Other, Reference, Local, Element, Application, View, Indexed }
impl ReferenceKind {
    fn of(place: &Place) -> Self {
        match place {
            Place::Reference { .. } => Self::Reference,
            Place::Local(..) | Place::ReadOnlyLocal(..) => Self::Local,
            Place::Element { .. } => Self::Element,
            Place::ApplicationElement { .. } => Self::Application,
            Place::ViewElement { .. } => Self::View,
            Place::Indexed { .. } => Self::Indexed,
            _ => Self::Other,
        }
    }
}

#[repr(u32)]
enum CallReferenceForm {
    BadAtomic, BadStorage, Reference, Local, Element, Application, View,
    IndexedReference, IndexedLocal, IndexedElement, IndexedApplication, IndexedView,
}
#[repr(C)]
struct CallReferencePlan { form: CallReferenceForm, reading: u32, writing: u32 }

#[repr(u32)]
enum NativeReferenceForm { Empty, Whole, Parts, Words }
#[repr(u32)]
enum ContiguousForm { Physical, Assumed, True }
#[repr(C)]
struct ReferenceOffset { word: u32, offset: u32 }
unsafe extern "C" {
    #[link_name = "bootstrap.call_arguments::plan_call_reference"]
    fn plan_call_reference(kind: ReferenceKind, base: ReferenceKind, atomic: u32, access: Access) -> CallReferencePlan;
    #[link_name = "bootstrap.call_arguments::plan_native_reference"]
    fn plan_native_reference(layout: u32, components: u32) -> NativeReferenceForm;
    #[link_name = "bootstrap.call_arguments::plan_contiguous"]
    fn plan_contiguous(symbolic: u32, components: u64) -> ContiguousForm;
    #[link_name = "bootstrap.call_arguments::physical_contiguous"]
    fn physical_contiguous(first: u32, alignment: u32, count: u64, context: *mut c_void,
        next: unsafe extern "C" fn(*mut c_void) -> ReferenceOffset) -> u32;
}

#[repr(C)]#[derive(Clone,Copy)]struct FunctionValueFacts{cpu:u32,present:u32,signature:u32,nonzero:u32,contracts:u32}
#[repr(u32)]enum FunctionValueNeed{BadTarget,Lower,Empty,Kind,BadKind,Nonzero,Zero,Signature,Arguments,Contracts,ReadyPlain,ReadyContract}
#[repr(C)]struct FunctionValueStep{cursor:ReadInputCursor,need:FunctionValueNeed}
unsafe extern "C"{#[link_name="bootstrap.call_arguments::function_value_step"]fn function_value_step(cursor:ReadInputCursor,facts:FunctionValueFacts)->FunctionValueStep;}

pub(super) mod callback {
    use super::super::*;

    use std::{ffi::c_void,ptr};
    #[repr(C)]#[derive(Clone,Copy)]struct NamedCursor{index:u64,phase:u32}
    #[repr(C)]struct NamedFacts{present:u32,c_abi:u32,parameters:u64}
    #[repr(u32)]enum NamedNeed{Resolve,Unknown,CAbi,InvalidAbi,Arguments,Instance,Contracts,Result,Parameter,Bind,Complete}
    #[repr(C)]struct NamedStep{cursor:NamedCursor,need:NamedNeed}
    #[repr(C)]#[derive(Clone,Copy)]struct Text{bytes:*const u8,length:u64}
    impl Text{fn of(value:&str)->Self{Self{bytes:value.as_ptr(),length:value.len()as u64}}}
    #[repr(C)]struct ReferenceContract{present:u32,kind:u32,predicate:u32,name:*mut c_void,condition:*mut c_void}
    #[repr(C)]struct ReferenceCondition{kind:u32,name:*mut c_void,left:*mut c_void,right:*mut c_void}
    #[repr(C)]struct ReferenceHost{
     next:unsafe extern "C" fn(*mut c_void)->ReferenceContract,
     append:unsafe extern "C" fn(*mut c_void),
     parameter:unsafe extern "C" fn(*mut c_void,u64)->Text,
     name:unsafe extern "C" fn(*mut c_void)->Text,
     rename:unsafe extern "C" fn(*mut c_void,Text,u64),
     condition:unsafe extern "C" fn(*mut c_void)->ReferenceCondition,
    }
    #[repr(C)]#[derive(Clone,Copy)]struct AddressCursor{phase:u32}
    #[repr(C)]struct AddressFacts{cpu:u32,application:u32,external:u32,declaration:u32}
    #[repr(u32)]enum AddressNeed{BadTarget,Application,Signature,ExternalKind,ExternalTarget,NativeTarget,Register,Emit,Declaration,Reference,Complete}
    #[repr(C)]struct AddressStep{cursor:AddressCursor,need:AddressNeed}
    #[repr(u32)]
    #[allow(dead_code)] // Produced by bootstrap.signatures.
    enum CallbackSyntaxKind { Name, Explicit, Count, Invalid }

    #[repr(C)]
    struct CallbackSyntax {
        kind: CallbackSyntaxKind,
        name: crate::syntax::wire::Text,
        types: crate::syntax::wire::Slice,
    }
    unsafe extern "C"{
     #[link_name="bootstrap.signatures::callback_syntax"]
     fn callback_syntax(store:crate::syntax::wire::StorageView,args:crate::syntax::wire::Slice)->CallbackSyntax;
     #[link_name="bootstrap.c_function::named_reference_step"]fn named_reference_step(cursor:NamedCursor,facts:NamedFacts)->NamedStep;
     #[link_name="bootstrap.c_function::reference_contracts"]fn project_contracts(context:*mut c_void,parameters:u64,host:ReferenceHost);
     #[link_name="bootstrap.c_function::address_value_step"]fn address_value_step(cursor:AddressCursor,facts:AddressFacts)->AddressStep;
    }
    struct Contracts<I>{parameters:crate::syntax::List<crate::syntax::wire::ParamNode>,source:I,current:Option<FunctionContract>,output:Vec<ContractPredicate>}
    unsafe extern "C" fn next_contract<I:Iterator<Item=FunctionContract>>(context:*mut c_void)->ReferenceContract{
     let state=unsafe{&mut *context.cast::<Contracts<I>>()};state.current=state.source.next();
     let mut view=ReferenceContract{present:0,kind:0,predicate:0,name:ptr::null_mut(),condition:ptr::null_mut()};
     if let Some(contract)=&mut state.current{view.present=1;view.kind=contract.kind as u32;match &mut contract.predicate{
      ContractPredicate::Nonzero(name)=>{view.predicate=1;view.name=ptr::from_mut(name).cast();},
      ContractPredicate::Memory(_)=>view.predicate=2,
      ContractPredicate::Initialized{value,condition}=>{view.predicate=3;view.name=ptr::from_mut(value).cast();view.condition=ptr::from_mut(condition).cast();},
      _=>{},
     }}view
    }
    unsafe extern "C" fn append_contract<I>(context:*mut c_void){let state=unsafe{&mut *context.cast::<Contracts<I>>()};state.output.push(state.current.take().unwrap().predicate);}
    unsafe extern "C" fn parameter<I>(context:*mut c_void,index:u64)->Text{let state=unsafe{&*context.cast::<Contracts<I>>()};Text::of(state.parameters.at(index as usize).name())}
    unsafe extern "C" fn name(value:*mut c_void)->Text{Text::of(unsafe{&*value.cast::<String>()})}
    unsafe extern "C" fn rename(value: *mut c_void, prefix: Text, end: u64) {
        let prefix = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(prefix.bytes, prefix.length as usize)) };
        unsafe { &mut *value.cast::<String>() }.replace_range(..end as usize, prefix);
    }
    unsafe extern "C" fn condition(value:*mut c_void)->ReferenceCondition{
     let mut view=ReferenceCondition{kind:2,name:ptr::null_mut(),left:ptr::null_mut(),right:ptr::null_mut()};match unsafe{&mut *value.cast::<OutputCondition>()}{
      OutputCondition::Name(name)=>{view.kind=0;view.name=ptr::from_mut(name).cast();},
      OutputCondition::Member(base,_)=>{view.kind=3;view.left=ptr::from_mut(base.as_mut()).cast();},
      OutputCondition::Unary(_,base)=>{view.kind=4;view.left=ptr::from_mut(base.as_mut()).cast();},
      OutputCondition::Binary(_,left,right)=>{view.kind=5;view.left=ptr::from_mut(&mut **left).cast();view.right=ptr::from_mut(&mut **right).cast();},
      _=>{},
     }view
    }
    fn reference_contracts<I:Iterator<Item=FunctionContract>>(source:I,parameters:crate::syntax::List<crate::syntax::wire::ParamNode>)->Vec<ContractPredicate>{
     let count=parameters.len()as u64;let mut state=Contracts{parameters,source,current:None,output:Vec::new()};
     unsafe{project_contracts(ptr::from_mut(&mut state).cast(),count,ReferenceHost{next:next_contract::<I>,append:append_contract::<I>,parameter:parameter::<I>,name,rename,condition})};state.output
    }

    pub(in crate::check) async fn signature(world: &World, caller: &LexicalScope, args: &Expressions, span: Span) -> Result<(crate::generics::Instance, Ty)> {
        let source = args.source_view();
        let syntax = unsafe { callback_syntax(source.storage(), args.source_slice()) };
        let explicit = match syntax.kind {
            CallbackSyntaxKind::Name => None,
            CallbackSyntaxKind::Explicit => Some(source.list(syntax.types)),
            CallbackSyntaxKind::Count => return caller.source().fail(span, "B153", "c_function需要一个明确的C ABI函数引用"),
            CallbackSyntaxKind::Invalid => return caller.source().fail(args.at(0).span(), "B153", "c_function需要C ABI函数名及具体类型／const实参"),
        };
        let reference = args.at(0);
        let name = source.text(syntax.name);
        unsafe { world.call(signature_named(world,caller,name,span,reference.span(),async ||{
            match explicit.as_ref() {
                Some(arguments)=>unsafe { world.call(caller.bindings().arguments(world,arguments,
                    (caller.source(),caller.module(),caller.imports()),reference.span())).await }.map(|v|Some(std::borrow::Cow::Owned(v))),
                None=>Ok(None),
            }
        })).await }
    }
    pub(in crate::check) async fn signature_named<'a>(world:&World,caller:&LexicalScope,name:&str,span:Span,reference_span:Span,
     arguments:impl std::ops::AsyncFnOnce()->Result<Option<std::borrow::Cow<'a,[GenericArgument]>>>)->Result<(crate::generics::Instance,Ty)>{
     let mut cursor=NamedCursor{index:0,phase:0};let mut facts=NamedFacts{present:0,c_abi:0,parameters:0};
     let mut key=None;let mut arguments=Some(arguments);let mut explicit=None;let mut instance:Option<crate::generics::Instance>=None;
     let mut contracts=None;let mut result=None;let mut parameters=Vec::new();let mut ty=None;
     loop{let step=unsafe{named_reference_step(cursor,NamedFacts{..facts})};cursor=step.cursor;match step.need{
      NamedNeed::Resolve=>{key=world.resolve(name,caller.module(),caller.imports(),true).unique();facts.present=u32::from(key.is_some());},
      NamedNeed::Unknown=>return caller.source().fail(span,"B158",format!("未知函数 {name}")),
      NamedNeed::CAbi=>facts.c_abi=u32::from(world.functions[key.as_ref().unwrap()].function.c_abi()),
      NamedNeed::InvalidAbi=>return caller.source().fail(span,"B263","c_function需要明确的extern C声明或定义，不自动改变普通B函数ABI"),
      NamedNeed::Arguments=>explicit=arguments.take().unwrap()().await?,
      NamedNeed::Instance=>{instance=Some(unsafe{world.call(generics::specialize(world,key.as_ref().unwrap(),&[],explicit.as_deref(),(caller.source(),caller.module(),caller.imports()),reference_span)).await}?);explicit.take();facts.parameters=instance.as_ref().unwrap().definition.function.params().len()as u64;},
      NamedNeed::Contracts=>{let value=instance.as_ref().unwrap();contracts=Some(reference_contracts(value.contracts(),value.definition.function.params()));},
      NamedNeed::Result=>{let value=instance.as_ref().unwrap();let d=&value.definition;result=Some(unsafe{world.call(value.bindings.type_name(world,&d.function.result(),(&d.source,&d.module,&d.imports),d.function.span())).await}?);},
      NamedNeed::Parameter=>{let value=instance.as_ref().unwrap();let d=&value.definition;let parameter=d.function.params().at(cursor.index as usize);let ty=unsafe{world.call(value.bindings.type_name(world,&parameter.ty(),(&d.source,&d.module,&d.imports),parameter.span())).await}?;parameters.push((parameter.access(),ty));},
      NamedNeed::Bind=>{let d=&instance.as_ref().unwrap().definition;ty=Some(unsafe{world.call(crate::c_function::declaration(world,result.take().unwrap(),std::mem::take(&mut parameters),contracts.as_ref().unwrap(),(&d.source,d.function.span(),&d.module,&d.imports))).await}?.into_ty());},
      NamedNeed::Complete=>return Ok((instance.take().unwrap(),ty.take().unwrap())),
     }}
    }
    impl Builder<'_> {
        pub(in crate::check) async fn c_function_value(&mut self, args: &Expressions, span: Span) -> Result<Value> {
            unsafe { self.world.call(self.c_function_from(span,async |builder|unsafe { builder.world.call(signature(builder.world,&builder.scope,args,span)).await })).await }
        }
        pub(in crate::check) async fn c_function_from(&mut self,span:Span,
            signature:impl std::ops::AsyncFnOnce(&mut Self)->Result<(crate::generics::Instance,Ty)>)->Result<Value>{
            let mut cursor=AddressCursor{phase:0};let mut facts=AddressFacts{cpu:u32::from(self.program.target==Target::Cpu),application:0,external:0,declaration:0};
            let mut signature=Some(signature);let mut instance:Option<crate::generics::Instance>=None;let mut ty=None;let mut target=None;let mut reg=None;let mut first=0;let mut declaration=None;
            loop{let step=unsafe{address_value_step(cursor,AddressFacts{..facts})};cursor=step.cursor;match step.need{
                AddressNeed::BadTarget=>return self.fail(span,"B265","c_function在普通CPU应用或模块中取得C函数符号地址"),
                AddressNeed::Application=>facts.application=u32::from(self.application_entry()),
                AddressNeed::Signature=>{let(value,signature_ty)=signature.take().unwrap()(self).await?;instance=Some(value);ty=Some(signature_ty);},
                AddressNeed::ExternalKind=>facts.external=u32::from(instance.as_ref().unwrap().definition.function.external().is_some()),
                AddressNeed::ExternalTarget=>{let name=instance.as_ref().unwrap().definition.function.external().unwrap();target=Some(CallTarget::External(ExternalName{library:name.library().into(),symbol:name.symbol().into()}));},
                AddressNeed::NativeTarget=>{unsafe{self.world.call(self.native_declaration(instance.as_ref().unwrap())).await}?;target=Some(CallTarget::Defined(std::mem::take(&mut instance.as_mut().unwrap().name)));},
                AddressNeed::Register=>{reg=Some(self.reg(Scalar::U64));first=self.code.len();},
                AddressNeed::Emit=>self.emit(InstKind::FunctionAddress(reg.unwrap(),target.take().unwrap())),
                AddressNeed::Declaration=>{declaration=instance.as_ref().unwrap().definition.declaration_origin().map(Arc::new);facts.declaration=u32::from(declaration.is_some());},
                AddressNeed::Reference=>{for instruction in &mut self.code[first..]{instruction.reference_declaration(declaration.as_ref().unwrap().clone());}},
                AddressNeed::Complete=>{let mut proof=bounds::Proof::default();proof.mark_nonzero(0);return Ok(Value{proof,literal:false,ty:ty.take().unwrap(),regs:vec![reg.unwrap()],uniform:true,constant:None});},
            }}
        }
    }
}
