use crate::{
    Definition, World, generics,
    ast::*,
    syntax::{Expr, ExprKind, Stmt, StmtKind, MatchArm, ParallelDomain, Block, Expressions, MatchArms},
    ir::{self, *},
};
mod address;
mod bounds;
pub(crate) use bounds::{Proof, RequiredCache, clear_ordered_tree, required_scope};
pub(crate) use view_contracts::PreparedViewEffects;
use external::callback;
pub(crate) use constant::evaluate as evaluate_constant;
pub(crate) use constant::{ActiveDependencies, borrowed_shape, variant_discriminant};
mod application;
mod contracts;
use call_arguments as cooperative;
mod effects;
pub(crate) mod external {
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
            let mut output = std::mem::MaybeUninit::uninit();
            loop {
                let request = unsafe {
                    invoke_c_call(&mut cursor, input, declared, call.host(output.as_mut_ptr()))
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
        code: NativeEmitter,
        payload_offset: usize,
        result_count: unsafe extern "C" fn(*mut c_void) -> usize,
        result_scalar: unsafe extern "C" fn(*mut c_void, usize) -> Scalar,
        result_register: unsafe extern "C" fn(*mut c_void, Reg),
        take_call: unsafe extern "C" fn(*mut c_void, *mut c_void),
        returned: unsafe extern "C" fn(*mut c_void) -> CCallCounts,
        take_output: unsafe extern "C" fn(*mut c_void),
        all_guards: unsafe extern "C" fn(*mut c_void),
        forget: unsafe extern "C" fn(*mut c_void) -> u32,
        initialize: unsafe extern "C" fn(*mut c_void),
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.call_arguments::invoke_c_call"]
        fn invoke_c_call(cursor: &mut CCallCursor, input: CCallInput, declared: u32, host: CCallHost) -> CCallRequest;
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
        fn host(&mut self, output: *mut InstKind) -> CCallHost {
            CCallHost {
                begin: Self::begin, inspect: Self::inspect, hold: Self::hold, materialize: Self::materialize,
                append_value: Self::append_value, append_reference: Self::append_reference,
                code: NativeEmitter {
                    context: ptr::from_mut(self).cast(),
                    output,
                    reg: Self::register,
                    emit: Self::publish,
                },
                payload_offset: std::mem::align_of::<Call>(),
                result_count: Self::result_count,
                result_scalar: Self::result_scalar,
                result_register: Self::result_register,
                take_call: Self::take_call,
                returned: Self::returned, take_output: Self::take_output,
                all_guards: Self::all_guards, forget: Self::forget, initialize: Self::initialize,
            }
        }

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

        unsafe extern "C" fn register(context: *mut c_void, scalar: Scalar) -> Reg {
            unsafe { Self::state(context) }.builder.reg(scalar)
        }

        unsafe extern "C" fn result_count(context: *mut c_void) -> usize {
            unsafe { Self::state(context) }.result.as_ref().map_or(0, |ty| ty.components.len())
        }

        unsafe extern "C" fn result_scalar(context: *mut c_void, index: usize) -> Scalar {
            unsafe { Self::state(context) }.result.as_ref().unwrap().components[index].0
        }

        unsafe extern "C" fn result_register(context: *mut c_void, register: Reg) {
            unsafe { Self::state(context) }.values.push(register);
        }

        unsafe extern "C" fn take_call(context: *mut c_void, output: *mut c_void) {
            let call = unsafe { Self::state(context) };
            unsafe { output.cast::<Call>().write(Call {
                failure: None,
                error: None,
                target: call.target.take().unwrap(),
                arguments: std::mem::take(&mut call.arguments),
                memory: Vec::new(),
                memory_use: call.memory_use.take(),
                result: call.result.clone(),
                values: call.values.clone(),
            }) };
        }

        unsafe extern "C" fn publish(context: *mut c_void, output: *mut InstKind) {
            let call = unsafe { Self::state(context) };
            let kind = unsafe { output.read() };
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
        #[repr(C)]#[derive(Clone,Copy)]struct NamedCursor{phase:u32}
        #[repr(C)]struct NamedFacts{present:u32,c_abi:u32}
        #[repr(u32)]enum NamedNeed{Resolve,Unknown,CAbi,InvalidAbi,Arguments,Instance,Bind,Complete}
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
        #[repr(u32)]enum AddressNeed{BadTarget,Application,Signature,ExternalKind,ExternalTarget,NativeTarget,Emit=7,Declaration,Reference,Complete}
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
         let mut cursor=NamedCursor{phase:0};let mut facts=NamedFacts{present:0,c_abi:0};
         let mut key=None;let mut arguments=Some(arguments);let mut explicit=None;let mut instance:Option<crate::generics::Instance>=None;
         let mut ty=None;
         loop{let step=unsafe{named_reference_step(cursor,NamedFacts{..facts})};cursor=step.cursor;match step.need{
          NamedNeed::Resolve=>{key=world.resolve(name,caller.module(),caller.imports(),true).unique();facts.present=u32::from(key.is_some());},
          NamedNeed::Unknown=>return caller.source().fail(span,"B158",format!("未知函数 {name}")),
          NamedNeed::CAbi=>facts.c_abi=u32::from(world.functions[key.as_ref().unwrap()].function.c_abi()),
          NamedNeed::InvalidAbi=>return caller.source().fail(span,"B263","c_function需要明确的extern C声明或定义，不自动改变普通B函数ABI"),
          NamedNeed::Arguments=>explicit=arguments.take().unwrap()().await?,
          NamedNeed::Instance=>{instance=Some(unsafe{world.call(generics::specialize(world,key.as_ref().unwrap(),&[],explicit.as_deref(),(caller.source(),caller.module(),caller.imports()),reference_span)).await}?);explicit.take();},
          NamedNeed::Bind=>{
              let value=instance.as_ref().unwrap();
              let contracts=reference_contracts(value.contracts(),value.definition.function.params());
              ty=Some(unsafe{world.call(crate::c_function::declaration(world,value,&contracts)).await}?.into_ty());
          }
          NamedNeed::Complete=>return Ok((instance.take().unwrap(),ty.take().unwrap())),
         }}
        }
        unsafe extern "C" {
            #[link_name = "codec.ir_dataflow::native_function_address"]
            fn native_function_address(
                code: NativeEmitter, target: *mut c_void,
                take: unsafe extern "C" fn(*mut c_void, *mut c_void),
            ) -> Reg;
        }

        unsafe extern "C" fn take_native_target(source: *mut c_void, output: *mut c_void) {
            unsafe { output.cast::<CallTarget>().write(source.cast::<CallTarget>().read()) };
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
                    AddressNeed::Emit=>{
                        first=self.code.len();
                        let mut output=std::mem::MaybeUninit::uninit();
                        let code=NativeEmitter::new(self,output.as_mut_ptr());
                        let mut target=std::mem::ManuallyDrop::new(target.take().unwrap());
                        reg=Some(unsafe { native_function_address(code,ptr::from_mut(&mut *target).cast(),take_native_target) });
                    },
                    AddressNeed::Declaration=>{declaration=instance.as_ref().unwrap().definition.declaration_origin().map(Arc::new);facts.declaration=u32::from(declaration.is_some());},
                    AddressNeed::Reference=>{for instruction in &mut self.code[first..]{instruction.reference_declaration(declaration.as_ref().unwrap().clone());}},
                    AddressNeed::Complete=>{let mut proof=bounds::Proof::default();proof.mark_nonzero(0);return Ok(Value{proof,literal:false,ty:ty.take().unwrap(),regs:vec![reg.unwrap()],uniform:true,constant:None});},
                }}
            }
        }
    }
}
mod compiled_contract {
    use super::{address, application, bounds, returns::Returned, view, view_contracts};
    use crate::{
        frontend::declarations::Directory,
        ir::{CallParameter, CallParameterKind, Ty},
        module::{ContractDefinitions, ContractSlot, ModuleContract, ModuleInterface},
        names::Bytes,
    };
    use std::{cell::UnsafeCell, collections::BTreeMap, sync::{Arc, OnceLock}};

    pub(super) mod domain {
        pub(crate) use crate::codec::contracts::domain::Output;
        pub(crate) type Interface = crate::codec::contracts::domain::Interface<super::bounds::Proof>;
    }

    pub(crate) type Contract = crate::codec::contracts::function::Contract<Returned, bounds::Proof, view_contracts::Access, address::Initialization>;

    struct SourceContractModel;

    impl crate::codec::contracts::function::Model for SourceContractModel {
        type Borrow = view::Borrow;
        type AddressPositions = super::ownership::SharedPositions;
        type Ownership = application::Ownership;
        type Place = super::Place;
        type Position = super::Position;
    }

    impl crate::codec::Encode for Contract {
        fn encode(&self, writer: &mut crate::codec::Writer) {
            crate::codec::contracts::function::encode_contract::<SourceContractModel>(self, writer);
        }
    }

    pub(crate) fn compiled_task_signature(bytes: &[u8]) -> std::result::Result<(Vec<CallParameter>, Option<Ty>, bool), &'static str> {
        use crate::codec::Decode;

        unsafe extern "C" {
            #[link_name = "bootstrap.compiled_task_inputs::worker_parameter_start"]
            fn worker_parameter_start(frame: u32, first: Bytes) -> usize;
        }

        let mut contract = Contract::from_bytes(bytes).map_err(|_| "invalid compiled ordinary worker contract")?;
        let first = match contract.parameters.first().map(|parameter| &parameter.kind) {
            Some(CallParameterKind::Value(ty)) => Bytes::new(&ty.name),
            _ => Bytes::absent(),
        };
        let start = unsafe { worker_parameter_start(u32::from(contract.frame), first) };
        contract.parameters.drain(..start);
        Ok((contract.parameters, contract.result, contract.fallible))
    }

    pub(crate) struct ContractBuild {
        pub(crate) contract: ModuleContract,
        encodings: Vec<ContractEncoding>,
    }

    struct ContractEncoding {
        value: UnsafeCell<Option<Contract>>,
        output: ContractSlot,
    }

    // The build graph hands each contract input to a single encoder.
    unsafe impl Sync for ContractEncoding {}

    #[repr(u32)]
    enum ContractDelivery { Ready, Encode, Superseded }

    unsafe extern "C" {
        #[link_name = "bootstrap.declarations::contract_delivery"]
        fn contract_delivery(table: &crate::frontend::declarations::Catalog, name: crate::names::Bytes,
            compiled: u32, has_model: u32, input: crate::codec::contracts::Bytes, output: crate::codec::contracts::Slot,
            append: unsafe extern "C" fn(crate::codec::contracts::Slot, *const u8, usize)) -> ContractDelivery;
    }

    impl ContractBuild {
        pub(in crate::check) fn new(
            name: String,
            interface: ModuleInterface,
            imported: BTreeMap<String, Vec<u8>>,
            exports: BTreeMap<String, Option<Contract>>,
        ) -> Self {
            let mut import_slots = Directory::default();
            let mut export_slots = Directory::default();
            let mut encodings = Vec::new();
            let mut publish = |table: &mut Directory<ContractSlot>, key: String,
                               model: Option<Contract>, bytes: Vec<u8>, compiled: bool| {
                let mut delivered = crate::codec::Writer::default();
                let delivery = unsafe { contract_delivery(table.catalog(), crate::names::Bytes::new(&key),
                    u32::from(compiled), u32::from(model.is_some()),
                    crate::codec::contracts::Bytes { data: bytes.as_ptr(), count: bytes.len() },
                    crate::codec::contracts::slot(&mut delivered), crate::codec::contracts::append) };
                let output = match delivery {
                    ContractDelivery::Ready => Arc::new(OnceLock::from(delivered.0)),
                    ContractDelivery::Encode => {
                        let output = Arc::new(OnceLock::new());
                        encodings.push(ContractEncoding { value: UnsafeCell::new(model), output: output.clone() });
                        output
                    }
                    ContractDelivery::Superseded => return,
                };
                table.insert(&key, output);
            };
            for (key, bytes) in imported { publish(&mut import_slots, key, None, bytes, true); }
            for (key, model) in exports { publish(&mut export_slots, key, model, Vec::new(), false); }
            Self {
                contract: ModuleContract {
                    name, header: interface.header, requirements: interface.requirements,
                    definitions: Arc::new(ContractDefinitions { imports: import_slots.publish(), exports: export_slots.publish() }),
                },
                encodings,
            }
        }

        pub(crate) fn len(&self) -> usize { self.encodings.len() }

        pub(crate) unsafe fn encode(&self, index: usize) {
            use crate::codec::Encode;
            let encoding = &self.encodings[index];
            let value = unsafe { (&mut *encoding.value.get()).take().unwrap() };
            encoding.output.get_or_init(|| value.bytes());
        }

        pub(crate) fn finish(&self, worker: &crate::compiler::Worker) -> std::io::Result<()> {
            // The direct build lends these same disjoint slots to its original worker batch.
            crate::parallel::try_map(worker, 0..self.len(), |_| (), |_, index| {
                unsafe { self.encode(index) };
                Ok::<_, std::convert::Infallible>(())
            }).map_err(|error| match error {
                crate::parallel::Error::Resource(error) => error,
                crate::parallel::Error::Work(error) => match error {},
            })?;
            Ok(())
        }
    }
}
use compiled_contract::Contract as NativeContract;
pub(crate) use compiled_contract::{ContractBuild, compiled_task_signature};
mod native_function;
mod residency;
pub(crate) use native_function::{
    BoundModuleInstances, ModuleBinding, ModuleInstanceArguments, ModulePlan, ModuleRange, ModuleViews, ViewDependency,
    bind_module_instance,
    bind_module_instances, check_domain, compile_module as compile_native_module, finish_module_views, prepare_module_views,
    module_bindings, module_instance_arguments,
};
mod flow;
mod operators;
use operators::{atomic, matrix, records, results};
use function_inputs::texture;
use owned_values::cleanup as user_owned;
use owned_values::places as owned_borrows;
mod owned_presence;
mod owned_values;
mod ownership;
pub(crate) mod outputs;
mod prefix;
pub(crate) use prefix::ElementProofs;
mod returns {
    //! 返回点检查自己的输出与值；退出后只合流真实可继续路径，函数域不结束并行实例。
    use super::*;
    use crate::ir::dataflow;
    use owned_values::StorageLayout;
    mod recursive;

    pub(super) type Returned =
        crate::codec::contracts::results::Returned<bounds::Proof, application::Ownership, Place, residency::Residency, prefix::Fields, Position>;
    #[derive(Clone)]
    enum Expected {
        Void,
        Never,
        Value(Ty),
        Dataset { ty: Ty, count: Option<u32> },
    }
    impl Expected{
     fn kind(&self)->u32{match self{Self::Void=>0,Self::Never=>1,Self::Value(_)=>2,Self::Dataset{..}=>3}}
    }
    impl Returned {
     pub(super) fn kind(&self)->u32{match self{Self::Unit=>0,Self::Value(_)=>1,Self::Dataset(_)=>2,Self::OwnedValue(_)=>3}}
     pub(super) fn register_count(&self)->usize{match self{Self::Unit=>0,Self::Value(value)=>value.regs.len(),Self::OwnedValue(value)=>value.value.regs.len(),Self::Dataset(_)=>2}}
     pub(super) fn register(&self,index:usize)->Reg{match self{Self::Value(value)=>value.regs[index],Self::OwnedValue(value)=>value.value.regs[index],Self::Dataset(data)=>if index==0{data.root.regs[0]}else{data.length.regs[0]},Self::Unit=>unsafe{std::hint::unreachable_unchecked()}}}

        pub(super) fn value(value: Value) -> Self { Self::Value(Box::new(value)) }
        pub(super) fn view_value(&self)->Option<&Value>{match self{Self::Value(value)=>Some(value),Self::OwnedValue(value)=>Some(&value.value),_=>None}}
        pub(super) fn view_value_mut(&mut self)->Option<&mut Value>{match self{Self::Value(value)=>Some(value),Self::OwnedValue(value)=>Some(&mut value.value),_=>None}}
        pub(super) fn bind_outputs(
            &mut self,
            registers: Option<&[Reg]>,
            bindings: &bounds::OutputBindings,
            aliases: &bounds::Clause,
        ) {
            fn value(
                value: &mut Value,
                registers: Option<&[Reg]>,
                bindings: &bounds::OutputBindings,
                aliases: &bounds::Clause,
            ) {
                value.proof = bounds::Proof::bound_return(value, registers, bindings, aliases);
            }
            match self {
                Self::Unit => {}
                Self::Value(v) => value(v, registers, bindings, aliases),
                Self::OwnedValue(v) => {
                    value(&mut v.value, registers, bindings, aliases);
                    for payload in v.payloads.iter_mut().flatten() {
                        payload.bind_outputs(None, bindings, aliases);
                    }
                }
                Self::Dataset(v) => {
                    v.residency=v.residency.output_bound(bindings).with_aliases(aliases);
                    for fact in v.prefixes.values_mut(){*fact=fact.output_bound(bindings);}
                    value(&mut v.root, registers.map(|r| &r[..1]), bindings, aliases);
                    value(&mut v.length, registers.map(|r| &r[1..]), bindings, aliases);
                    v.elements=std::mem::take(&mut v.elements).map(&mut |mut elements|{
                        if let Some(value)=elements.view_value_mut(){
                            value.proof.origins.resize(value.regs.len());
                            for(component,origins)in value.proof.origins.iter_mut().enumerate(){if origins.is_empty(){origins.push(ValueIdentity::ElementComponent(component));}}
                        }
                        elements.bind_outputs(None,bindings,aliases);elements
                    },&mut |when|when.output_bound(bindings).with_aliases(aliases));
                }
            }
        }
        pub(super) fn registers(&self) -> Vec<Reg> {
            match self {
                Self::Unit => Vec::new(),
                Self::OwnedValue(value) => value.value.regs.clone(),
                Self::Value(value) => value.regs.clone(),
                Self::Dataset(data) => vec![data.root.regs[0], data.length.regs[0]],
            }
        }
        // Data.elements contains logical model slots, not registers of the current function.
        pub(super) fn join(&mut self, other: Self, stored: bool, choice: Option<&bounds::Condition>) {
            self.join_with_presence(other, stored, choice, None);
        }

    }
    struct ReturnExit {
        path: bounds::Clause,
        value: Option<Returned>,
        borrowed: Result<BTreeMap<String, Returned>>,
        initialized: Vec<address::InitializationEffect>,
    }
    pub(super) struct ReturnContext {
        instance: crate::generics::Instance,
        expected: Arc<Expected>,
        scoped: bool,
        slots: Vec<usize>,
        exits: ReturnExits,
        inputs: BTreeMap<String, Value>,
    }
    // 外层函数体的原状态按值交接，不复制当前返回模型或资源树。
    struct BodyState {
        entry: usize,
        scoped: bool,
        initial: BTreeSet<Position>,
        caller: Option<ReturnContext>,
        flow: Flow,
        uniform: bool,
        code_start: usize,
    }
    impl ReturnContext {
        pub(super) fn exit_count(&self) -> usize {
            self.exits.count
        }
        pub(super) fn select_exits(&mut self, first: usize, yes_end: usize, truth: bool) {
            self.exits.select(first, yes_end, truth);
        }
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.return_scope::early_returns"]
        fn source_early_returns(
            nodes: *const std::ffi::c_void,
            source: *const std::ffi::c_void,
            stored: *const std::ffi::c_void,
            body: crate::syntax::wire::Slice,
        ) -> bool;
    }
    fn early_returns(body: &Block) -> bool {
        let storage = body.source_view().storage();
        // The original sealed source owner remains borrowed through this query.
        // Only the node and text regions actually consumed by B cross this ABI.
        unsafe {
            source_early_returns(storage.nodes.cast_const(), storage.source.cast_const(),
                storage.text.cast_const(), body.source_slice())
        }
    }
    impl Builder<'_> {
        fn inherit_recursive_element_ranges(&mut self, name: &str, code_start: usize, exits: &mut [ReturnExit]) {
            recursive::inherit(name, &self.view_model.calls, &mut self.code[code_start..], exits);
        }

        fn bind_return_exit(
            &mut self,
            value: &mut Option<Returned>,
            borrowed: &mut BTreeMap<String, Returned>,
            initialized: &mut [address::InitializationEffect],
            path: &mut bounds::Clause,
            registers: &[Reg],
            written: &BTreeMap<String, Vec<Reg>>,
            entry: usize,
        ) {
            let outputs = value.iter().map(|value| (value, registers)).chain(
                borrowed.iter().map(|(name, owner)| (owner, written[name].as_slice())),
            );
            let proofs = outputs.map(|(owner, registers)| {
                (bounds::Proof::capture(&self.returned_storage(owner)), registers)
            }).collect::<Vec<_>>();
            let mut bindings = bounds::OutputBindings::new();
            for (proof, registers) in &proofs {
                proof.output_bindings(registers, entry, &mut bindings);
            }
            let mut aliases = bounds::Clause::default();
            for (proof, registers) in proofs {
                aliases = bounds::Clause::both(
                    &aliases,
                    &proof.output_aliases(registers, &self.registers, &bindings),
                );
            }
            for effect in initialized {*effect=effect.output_bound(&bindings);}
            *path = bounds::Clause::both(&path.output_bound(&bindings), &aliases);
            if let Some(value) = value {
                value.bind_outputs(Some(registers), &bindings, &aliases);
            }
            for (name, owner) in borrowed.iter_mut() {
                owner.bind_outputs(Some(&written[name]),&bindings,&aliases);
            }
        }
        pub(super) fn ordinary_return(
            &self,
            result: Option<Returned>,
            span: Span,
        ) -> Result<Option<Value>> {
            match result {
                Some(Returned::Unit) => Ok(None),
                Some(Returned::OwnedValue(_)) => self.fail(
                    span,
                    "B224",
                    "拥有结果不能按普通值复制；使用绑定、match、try或拥有参数交接",
                ),
                Some(Returned::Value(value)) => Ok(Some(*value)),
                None => Ok(None),
                Some(Returned::Dataset(_)) => self.fail(
                    span,
                    "B224",
                    "拥有的 dataset 需要资源声明或资源返回位置，不能当作普通值",
                ),
            }
        }
        pub(super) fn result_return_type(&self) -> Option<&Ty> {
            match self.return_context.as_ref()?.expected.as_ref() {
                Expected::Value(ty) => Some(ty),
                _ => None,
            }
        }
        pub(super) fn defer_dataset_output(&mut self,data:&application::Data,positions:Vec<Position>,span:Span)->Result<bool> {
            if data.access!=Access::Write||self.scope.execution()!=crate::frontend::Requirement::Invocation {
                return self.defer_position_initialization(positions,"B229",span);
            }
            let read = address::InitializationRead {
                positions: positions.into_iter().collect(),
                initialized: self.initialized.clone(),
                dataset_output: address::DatasetOutput::new(data),
            };
            self.check_view_requirement(view::Requirement::Initialized{borrow:read.borrow(),read,code:"B229",span})?;
            Ok(true)
        }
        fn publish_task_return_sources(&mut self, value: &mut Value, address: [Reg; 2]) {
            let mut scratch = MaybeUninit::uninit();
            let builder = ptr::from_mut(&mut *self);
            let code = NativeEmitter::new(builder, scratch.as_mut_ptr());
            let index = unsafe { task_origin_index(code) };
            for (slot, component) in value.ty.task_components().into_iter().enumerate() {
                let mut borrow = value.proof.view_borrow(component);
                let sources = std::mem::take(&mut borrow.sources);
                let active = sources.entries().filter(|(_,when)| self.path.overlaps(when)).collect::<Vec<_>>();
                let open = borrow.inputs.paths().any(|when| self.path.overlaps(when))
                    || borrow.calls.paths().any(|when| self.path.overlaps(when))
                    || borrow.reads.paths().any(|when| self.path.overlaps(when));
                let input = TaskOriginInput { register:value.regs[component], index, slot, active:active.len(), open:open.into() };
                let mut entries = sources.borrowed_entries();
                let mut rows = TaskOriginRows {
                    builder,
                    address,
                    component,
                    entries:&mut entries,
                    active:&active,
                    annotated:&mut borrow.sources,
                };
                let host = TaskOriginHost {
                    context:ptr::from_mut(&mut rows).cast(),
                    input:task_source_input,
                    next:task_source_next,
                    guard:task_source_guard,
                    bind:task_source_bind,
                    store:task_source_store,
                };
                unsafe { task_return_origin(code,input,host) };
                value.proof.set_view_borrow(component,borrow);
            }
        }

    }



    use std::{ffi::c_void, mem::{ManuallyDrop, MaybeUninit, size_of}, ptr};
    use crate::check::owned_presence::Presence;

    #[repr(C)]
    struct TaskOriginInput { register:Reg, index:Reg, slot:usize, active:usize, open:u32 }
    #[repr(C)]
    struct TaskOriginSource { source:*const c_void, path:*const c_void, active:u32, input:Reg }
    #[repr(C)]
    struct TaskOriginGuard { present:u32, register:Reg }
    #[repr(C)]
    struct TaskOriginHost {
        context:*mut c_void,
        input:unsafe extern "C" fn(*mut c_void,usize)->u32,
        next:unsafe extern "C" fn(*mut c_void,u32)->TaskOriginSource,
        guard:unsafe extern "C" fn(*mut c_void,*const c_void)->TaskOriginGuard,
        bind:unsafe extern "C" fn(*mut c_void,*const c_void,*const c_void,Reg),
        store:unsafe extern "C" fn(*mut c_void,Reg,u32,Reg),
    }
    unsafe extern "C" {
        #[link_name="bootstrap.return_exit::task_origin_index"]
        fn task_origin_index(code:NativeEmitter)->Reg;
        #[link_name="bootstrap.return_exit::task_return_origin"]
        fn task_return_origin(code:NativeEmitter,input:TaskOriginInput,host:TaskOriginHost);
    }
    type OriginEntry<'a> = (&'a view::Source, &'a bounds::Clause);

    struct TaskOriginRows<'scope,'source,'w> {
        builder:*mut Builder<'w>,
        address:[Reg;2],
        component:usize,
        entries:&'scope mut dyn Iterator<Item=OriginEntry<'source>>,
        active:&'scope [(&'source view::Source,bounds::Clause)],
        annotated:&'scope mut view::Edges<view::Source>,
    }
    unsafe extern "C" fn task_source_input(context:*mut c_void,index:usize)->u32 {
        let rows=unsafe { &*context.cast::<TaskOriginRows<'_,'_,'_>>() };
        matches!(rows.active[index].0,view::Source::Parameter(ValueIdentity::Register(_),_)).into()
    }
    unsafe extern "C" fn task_source_next(context:*mut c_void,select:u32)->TaskOriginSource {
        let rows=unsafe { &mut *context.cast::<TaskOriginRows<'_,'_,'_>>() };
        let Some((source,path))=rows.entries.next() else {
            return TaskOriginSource { source:ptr::null(), path:ptr::null(), active:0, input:0 };
        };
        let input=match source {
            view::Source::Parameter(ValueIdentity::Register(index),_)=>*index,
            _=>0,
        };
        let active=select != 0 && unsafe { (*rows.builder).path.overlaps(path) };
        TaskOriginSource {
            source:ptr::from_ref(source).cast(),
            path:ptr::from_ref(path).cast(),
            active:active.into(),
            input,
        }
    }
    unsafe extern "C" fn task_source_guard(context:*mut c_void,source:*const c_void)->TaskOriginGuard {
        let rows=unsafe { &mut *context.cast::<TaskOriginRows<'_,'_,'_>>() };
        let builder=unsafe { &mut *rows.builder };
        let source=unsafe { &*source.cast::<view::Source>() };
        match builder.task_source_presence(source,rows.active) {
            Some(presence)=>TaskOriginGuard { present:1, register:builder.presence_register(&presence,None) },
            None=>TaskOriginGuard { present:0, register:0 },
        }
    }
    unsafe extern "C" fn task_source_bind(context:*mut c_void,source:*const c_void,path:*const c_void,origin:Reg) {
        let rows=unsafe { &mut *context.cast::<TaskOriginRows<'_,'_,'_>>() };
        let source=unsafe { &*source.cast::<view::Source>() };
        let path=unsafe { &*path.cast::<bounds::Clause>() };
        let path=bounds::Clause::both(path,&bounds::Clause::task_return_source(rows.component,origin as u32));
        rows.annotated.insert_when(source.clone(),path);
    }
    unsafe extern "C" fn task_source_store(context:*mut c_void,index:Reg,word:u32,value:Reg) {
        let rows=unsafe { &mut *context.cast::<TaskOriginRows<'_,'_,'_>>() };
        let builder=unsafe { &mut *rows.builder };
        builder.emit(InstKind::StoreIndexed {
            source:IndexedSource::View { address:rows.address, index, stride:ElementStride::Constant(0) },
            offset:index,
            word,
            value,
        });
    }


    #[derive(Default)]
    #[repr(C)]
    struct ReturnExits {
        data: *mut c_void,
        first: usize,
        count: usize,
        capacity: usize,
    }

    #[repr(u32)]
    enum Statement { NoContext, VoidValue, EmptyValue, BadNever, Finish, Value, Dataset, Never }
    #[repr(u32)]
    enum Evaluation { Complete, Check, MissingValue, MissingDataset, BadNever }
    #[repr(u32)]
    enum OutputKind { End, Dataset, GuardedDataset, Element, GuardedValue, Value }
    #[repr(C)]
    struct ParameterFacts { dataset: u32, tile: u32, writable: u32, write: u32, binding: u32, declared: u32 }
    #[repr(C)]
    struct OutputSelection { index: usize, kind: OutputKind, guarded: u32 }
    #[repr(C)]
    struct GuardHost {
        advance: unsafe extern "C" fn(*mut c_void) -> u32,
        initialized: unsafe extern "C" fn(*mut c_void) -> u32,
        defer: unsafe extern "C" fn(*mut c_void) -> u32,
    }
    #[repr(u32)]
    enum CheckPass { Own, View }

    unsafe extern "C" {
        #[link_name = "bootstrap.return_exit::statement_form"]
        fn statement_form(context: u32, expected: u32, expression: u32) -> Statement;
        #[link_name = "bootstrap.return_exit::statement_evaluation"]
        fn statement_evaluation(form: Statement, continuing: u32, present: u32, kind: u32) -> Evaluation;
        #[link_name = "bootstrap.return_exit::select_output"]
        fn select_output(context: *mut c_void, index: usize, count: usize,
            describe: unsafe extern "C" fn(*mut c_void, usize) -> ParameterFacts) -> OutputSelection;
        #[link_name = "bootstrap.return_exit::check_element_guards"]
        fn check_element_guards(context: *mut c_void, count: usize, host: GuardHost) -> u32;
        #[link_name = "bootstrap.return_exit::check_outputs"]
        fn check_outputs(context: *mut c_void, pass: CheckPass, next: unsafe extern "C" fn(*mut c_void) -> u32,
            visit: unsafe extern "C" fn(*mut c_void, u32) -> u32) -> u32;
        #[link_name = "bootstrap.return_exit::project_initialization"]
        fn project_initialization(dataset: u32, write: u32, application: u32) -> u32;
        #[link_name = "bootstrap.return_exit::keep_temporary"]
        fn keep_temporary(temporary: u32, owner: u32, may_own: u32) -> u32;
        #[link_name = "bootstrap.return_exit::hold_return"]
        fn hold_return(kind: u32) -> u32;
        #[link_name = "bootstrap.return_exit::write_function_exit"]
        fn write_function_exit(context: *mut c_void, scratch: *mut InstKind, slots: dataflow::Span, registers: usize,
            value: *const Returned, emit: unsafe extern "C" fn(*mut c_void, *mut InstKind), reg: unsafe extern "C" fn(*const Returned, usize) -> Reg);
        #[link_name = "bootstrap.return_exit::exit_push"]
        fn exit_push(exits: &mut ReturnExits, source: *const c_void, stride: usize);
        #[link_name = "bootstrap.return_exit::exit_select"]
        fn exit_select(exits: &mut ReturnExits, first: usize, end: usize, truth: u32, stride: usize,
            drop_row: unsafe extern "C" fn(*mut c_void));
        #[link_name = "bootstrap.return_exit::exit_take"]
        fn exit_take(exits: &mut ReturnExits, target: *mut c_void, stride: usize) -> u32;
        #[link_name = "bootstrap.return_exit::exit_release"]
        fn exit_release(exits: &mut ReturnExits, stride: usize, drop_row: unsafe extern "C" fn(*mut c_void));
    }

    // Win64 heap storage is 16-byte aligned. B moves or releases each live slot exactly once.
    const _: () = assert!(std::mem::align_of::<ReturnExit>() <= 16);

    unsafe extern "C" fn drop_exit(row: *mut c_void) {
        unsafe { ptr::drop_in_place(row.cast::<ReturnExit>()) };
    }

    impl ReturnExits {
        fn push(&mut self, exit: ReturnExit) {
            let exit = ManuallyDrop::new(exit);
            unsafe { exit_push(self, ptr::from_ref(&*exit).cast(), size_of::<ReturnExit>()) };
        }

        fn select(&mut self, first: usize, end: usize, truth: bool) {
            unsafe { exit_select(self, first, end, truth.into(), size_of::<ReturnExit>(), drop_exit) };
        }

        fn values_mut(&mut self) -> &mut [ReturnExit] {
            if self.count == 0 { return &mut []; }
            unsafe { std::slice::from_raw_parts_mut(self.data.cast::<ReturnExit>().add(self.first), self.count) }
        }

        fn next(&mut self) -> Option<ReturnExit> {
            let mut output = MaybeUninit::<ReturnExit>::uninit();
            let present = unsafe { exit_take(self, output.as_mut_ptr().cast(), size_of::<ReturnExit>()) };
            (present != 0).then(|| unsafe { output.assume_init() })
        }
    }

    impl Drop for ReturnExits {
        fn drop(&mut self) { unsafe { exit_release(self, size_of::<ReturnExit>(), drop_exit) }; }
    }

    const NO_RETURN: u32 = 4;

    fn scan_outputs<'a, I, F>(outputs: I, pass: CheckPass, action: F) -> Result<()>
    where I: Iterator<Item = &'a Returned>, F: FnMut(&'a Returned) -> Result<()> {
        struct Scan<'a, I, F> { remaining: I, current: Option<&'a Returned>, visit: F, result: Result<()> }
        unsafe extern "C" fn next<'a, I: Iterator<Item = &'a Returned>, F>(context: *mut c_void) -> u32 {
            let scan = unsafe { &mut *context.cast::<Scan<'a, I, F>>() };
            scan.current = scan.remaining.next();
            scan.current.map_or(NO_RETURN, Returned::kind)
        }
        unsafe extern "C" fn visit<'a, I, F: FnMut(&'a Returned) -> Result<()>>(context: *mut c_void, _: u32) -> u32 {
            let scan = unsafe { &mut *context.cast::<Scan<'a, I, F>>() };
            scan.result = (scan.visit)(scan.current.unwrap());
            scan.result.is_ok().into()
        }
        let mut scan = Scan { remaining: outputs, current: None, visit: action, result: Ok(()) };
        unsafe { check_outputs(ptr::from_mut(&mut scan).cast(), pass, next::<I, F>, visit::<I, F>) };
        scan.result
    }

    struct GuardInputs { inputs: BTreeMap<String, Value>, returned: Option<Value> }

    impl Builder<'_> {
        pub(in crate::check) async fn return_statement(&mut self, expr: Option<&Expr>, span: Span) -> Result<()> {
            let expected = self.return_context.as_ref().map(|context| context.expected.clone());
            let form = unsafe { statement_form(expected.is_some().into(), expected.as_ref().map_or(0, |value| value.kind()), expr.is_some().into()) };
            let ty = match form {
                Statement::NoContext => return self.fail(span, "B130", "return 只能结束当前普通函数，不能退出 parallel 实例"),
                Statement::VoidValue => return self.fail(span, "B228", "void 函数不能返回普通值"),
                Statement::EmptyValue => return self.fail(span, "B228", "有返回值函数不能使用 return;"),
                Statement::BadNever => return self.fail(span, "B228", "never 函数不能正常返回"),
                Statement::Finish => return unsafe { self.world.call(self.finish_return(None, span)).await },
                Statement::Value => {
                    let Expected::Value(ty) = expected.as_deref().unwrap() else { unreachable!() };
                    Some(std::borrow::Cow::Borrowed(ty))
                }
                Statement::Dataset => {
                    let Expected::Dataset { ty, count } = expected.as_deref().unwrap() else { unreachable!() };
                    Some(std::borrow::Cow::Owned(Ty::owned_dataset(ty.clone().syntax(), *count)))
                }
                Statement::Never => None,
            };
            let expr = expr.unwrap();
            let mut value = unsafe { self.world.call(self.evaluate_returned(expr, ty.as_deref())).await }?;
            match unsafe { statement_evaluation(form, self.flow.continues().into(), value.is_some().into(),
                value.as_ref().map_or(NO_RETURN, Returned::kind)) } {
                Evaluation::Complete => return Ok(()),
                Evaluation::MissingValue => return self.fail(span, "B228", "返回需要值或拥有资源"),
                Evaluation::MissingDataset => return self.fail(span, "B224", "返回需要实际拥有的dataset"),
                Evaluation::BadNever => return self.fail(span, "B228", "never 函数不能正常返回"),
                Evaluation::Check => match expected.as_deref().unwrap() {
                    Expected::Value(ty) => unsafe { self.world.call(self.check_returned_type(value.as_mut().unwrap(), ty, expr.span())).await }?,
                    Expected::Dataset { ty, count } => {
                        let Returned::Dataset(data) = value.as_mut().unwrap() else { unreachable!() };
                        self.application_data_type(data, ty, *count, span)?;
                        data.count = *count;
                    }
                    _ => unreachable!(),
                },
            }
            unsafe { self.world.call(self.finish_return(value, span)).await }
        }

        fn check_element_output(&mut self, place: &Place, guards: Vec<Presence>, span: Span) -> Result<()> {
            struct Walk<'a, 'world> {
                builder: &'a mut Builder<'world>, saved: bounds::Clause, span: Span,
                positions: std::iter::Zip<std::vec::IntoIter<Position>, std::vec::IntoIter<Presence>>,
                current: Option<Position>, result: Result<bool>,
            }
            unsafe extern "C" fn advance(context: *mut c_void) -> u32 {
                let walk = unsafe { &mut *context.cast::<Walk<'_, '_>>() };
                let (position, guard) = walk.positions.next().unwrap();
                walk.current = Some(position);
                walk.builder.path = guard.condition().assume(&walk.saved, true);
                walk.builder.path.possible().into()
            }
            unsafe extern "C" fn initialized(context: *mut c_void) -> u32 {
                let walk = unsafe { &*context.cast::<Walk<'_, '_>>() };
                walk.builder.positions_initialized(std::slice::from_ref(walk.current.as_ref().unwrap())).into()
            }
            unsafe extern "C" fn defer(context: *mut c_void) -> u32 {
                let walk = unsafe { &mut *context.cast::<Walk<'_, '_>>() };
                walk.result = walk.builder.defer_position_initialization(vec![walk.current.take().unwrap()], "B229", walk.span);
                matches!(walk.result, Ok(true)).into()
            }
            let positions = self.positions(place).into_iter().zip(guards);
            let count = positions.len();
            let mut walk = Walk { saved: self.path.clone(), builder: self, positions, current: None, span, result: Ok(true) };
            let passed = unsafe { check_element_guards(ptr::from_mut(&mut walk).cast(), count, GuardHost { advance, initialized, defer }) };
            walk.result?;
            if passed == 0 { return walk.builder.fail(span, "B229", "返回前没有初始化本次dataset借用的输出分量"); }
            walk.builder.path = walk.saved;
            Ok(())
        }

        async fn return_borrowed(&mut self, value: &Option<Returned>, span: Span) -> Result<BTreeMap<String, Returned>> {
            struct Parameters<'a, 'world> { builder: &'a Builder<'world>, instance: &'a crate::generics::Instance }
            unsafe extern "C" fn describe(context: *mut c_void, index: usize) -> ParameterFacts {
                let state = unsafe { &*context.cast::<Parameters<'_, '_>>() };
                let param = state.instance.definition.function.params().at(index);
                let binding = match state.builder.env.get(param.name()) {
                    Some(Binding::ApplicationData(_)) => 1, Some(Binding::Data(_)) => 2, _ => 0,
                };
                let access = param.access();
                ParameterFacts {
                    dataset: param.ty().dataset().into(), tile: param.ty().tile().into(),
                    writable: matches!(access, Access::Write | Access::InOut).into(), write: (access == Access::Write).into(),
                    binding, declared: outputs::declared(state.instance, index).into(),
                }
            }
            let world = self.world;
            let instance = self.return_context.as_ref().unwrap().instance.clone();
            let params = instance.definition.function.params();
            let mut index = 0;
            let mut borrowed = BTreeMap::new();
            let mut snapshot = None;
            loop {
                let mut context = Parameters { builder: self, instance: &instance };
                let selection = unsafe { select_output(ptr::from_mut(&mut context).cast(), index, params.len(), describe) };
                if matches!(selection.kind, OutputKind::End) { return Ok(borrowed); }
                index = selection.index + 1;
                let param = params.at(selection.index);
                let name = param.name();
                if selection.guarded != 0 && snapshot.is_none() {
                    snapshot = Some(GuardInputs { inputs: self.return_context.as_ref().unwrap().inputs.clone(),
                        returned: value.as_ref().map(|value| self.returned_storage(value)) });
                }
                let mut model = match selection.kind {
                    OutputKind::Dataset | OutputKind::GuardedDataset => {
                        let Binding::ApplicationData(data) = &self.env[name] else { unreachable!() };
                        let data = data.clone();
                        if matches!(selection.kind, OutputKind::GuardedDataset) {
                            let input = snapshot.as_ref().unwrap();
                            let guards = unsafe { world.call(outputs::guards(self, &instance, selection.index, &data.ty,
                                &input.inputs, input.returned.as_ref())).await }?;
                            unsafe { world.call(self.check_data_output(&data, &guards, span)).await }?;
                        } else if !self.application_initialized(&data) {
                            let positions = data.ty.components.iter().map(|(_, word)| data.initialization.as_ref().unwrap().application_word(None, *word)).collect();
                            if !self.defer_dataset_output(&data, positions, span)? {
                                return self.fail(span, "B229", format!("返回前没有完整初始化独占 dataset 参数 {name}"));
                            }
                        }
                        borrowed.insert(name.to_owned(), Returned::Dataset(data));
                        continue;
                    }
                    OutputKind::Element => {
                        let Binding::Data(view) = &self.env[name] else { unreachable!() };
                        let place = self.dataset_element(&view.clone(), self.global_index, false);
                        let input = snapshot.as_ref().unwrap();
                        let guards = unsafe { world.call(outputs::guards(self, &instance, selection.index, place.ty(),
                            &input.inputs, input.returned.as_ref())).await }?;
                        self.check_element_output(&place, guards, span)?;
                        continue;
                    }
                    OutputKind::GuardedValue => {
                        let place = self.env[name].stored_place().unwrap();
                        let input = snapshot.as_ref().unwrap();
                        let guards = unsafe { world.call(outputs::guards(self, &instance, selection.index, place.ty(),
                            &input.inputs, input.returned.as_ref())).await }?;
                        drop(place);
                        unsafe { world.call(self.conditional_written_model(&name, &guards, span)).await }?
                    }
                    OutputKind::Value => unsafe { world.call(self.written_model(&name, span)).await }?,
                    OutputKind::End => unreachable!(),
                };
                if let Some(value) = model.view_value_mut() {
                    value.uniform &= self.control_uniform;
                    value.proof.under_path(&value.ty, &self.path);
                }
                borrowed.insert(name.to_owned(), model);
            }
        }

        async fn return_outputs(&mut self, value: &Option<Returned>, borrowed: &Result<BTreeMap<String, Returned>>,
            span: Span) -> Result<(view::Borrow, view::Borrow)> {
            let outputs = || value.iter().chain(borrowed.as_ref().ok().into_iter().flat_map(|written| written.values()));
            let mut owned = view::Borrow::default();
            scan_outputs(outputs(), CheckPass::Own, |output| {
                match output {
                    Returned::Dataset(data) => owned.union(&self.owned_resource_borrow(data)),
                    Returned::OwnedValue(value) => value.visit_resources(&mut |data| owned.union(&self.owned_resource_borrow(data))),
                    _ => unreachable!(),
                }
                Ok(())
            })?;
            for output in outputs() {
                unsafe { self.world.call(self.require_element_return_borrows(output, &owned, span)).await }?;
            }
            let mut retained = view::Borrow::default();
            scan_outputs(outputs(), CheckPass::View, |output| {
                let value = output.view_value().unwrap();
                let mut proof = value.proof.borrow_state();
                proof.retain_view_borrows(&value.ty);
                self.require_view_return_proof(&proof, owned.clone(), span)?;
                retained.union(&proof.borrowed_view());
                Ok(())
            })?;
            Ok((owned, retained))
        }

        async fn return_initialization(&self) -> Result<Vec<address::InitializationEffect>> {
            let mut initialized = std::borrow::Cow::Borrowed(&self.initialized);
            if self.scope.execution() == crate::frontend::Requirement::Invocation {
                for param in self.scope.parameters() {
                    let dataset = unsafe { self.world.call(param.bound(self.world)).await }?.ty.dataset;
                    let binding = self.env.get(param.name());
                    let application = matches!(binding, Some(Binding::ApplicationData(_)));
                    if unsafe { project_initialization(dataset.into(), (param.access() == Access::Write).into(), application.into()) } != 0 {
                        let Some(Binding::ApplicationData(data)) = binding else { unreachable!() };
                        if let Some(output) = address::DatasetOutput::new(data) {
                            initialized = std::borrow::Cow::Owned(initialized.iter().cloned().map(|position| output.project(position)).collect());
                        }
                    }
                }
            }
            Ok(address::initialization_effects(&initialized, &self.path))
        }

        pub(in crate::check) async fn finish_return(&mut self, mut value: Option<Returned>, span: Span) -> Result<()> {
            let world = self.world;
            if let Some(output) = value.as_mut() {
                unsafe { world.call(self.require_returned_initialized(output, span)).await }?;
                match output {
                    Returned::Value(value) => {
                        value.uniform &= self.control_uniform;
                        value.proof = bounds::Proof::returning(value, &self.env, &self.path);
                    }
                    Returned::OwnedValue(value) => value.value.proof = bounds::Proof::returning(&value.value, &self.env, &self.path),
                    _ => {}
                }
            }
            // The branch consumer decides whether the output error belongs to a surviving exit.
            let borrowed = unsafe { world.call(self.return_borrowed(&value, span)).await };
            let (owned, retained) = unsafe { world.call(self.return_outputs(&value, &borrowed, span)).await }?;
            self.env.retain(|name, binding| {
                let (owner, may_own) = match binding {
                    Binding::ApplicationData(data) => (1, data.ownership.may_own().into()),
                    Binding::OwnedValue(value) => (1, value.ownership.may_own().into()),
                    _ => (0, 0),
                };
                unsafe { keep_temporary(name.starts_with('\0').into(), owner, may_own) != 0 }
            });
            self.view_uses.returning();
            let pending = if unsafe { hold_return(value.as_ref().map_or(NO_RETURN, Returned::kind)) } != 0 {
                let binding = match value.as_ref().unwrap() {
                    Returned::OwnedValue(value) => Binding::OwnedValue(value.clone()),
                    Returned::Dataset(data) => Binding::ApplicationData(data.clone()),
                    _ => unreachable!(),
                };
                Some(self.hold_binding(binding))
            } else { None };
            let keep = pending.iter().cloned().collect();
            unsafe { world.call(self.release_application_data(Some(&keep), retained)).await }?;
            if let Some(pending) = pending { self.env.remove(&pending); }
            let initialized = unsafe { world.call(self.return_initialization()).await }?;
            let memory = self.view_model.uses.len();
            self.require_return_borrow(view::Borrow { reads: view::Edges::from([view_contracts::ContentRead::Returned { memory }]),
                ..view::Borrow::default() }, owned, span)?;
            if let (Some(source), Some(value)) = (self.task_return_source, value.as_mut().and_then(Returned::view_value_mut)) {
                self.publish_task_return_sources(value, source);
            }
            let context = self.return_context.as_ref().unwrap();
            if context.scoped {
                unsafe extern "C" fn register(value: *const Returned, at: usize) -> Reg {
                    unsafe { (*value).register(at) }
                }
                struct Output<'a> {
                    code: &'a mut Vec<Inst>,
                    source: &'a Option<Arc<crate::ir::SourceSite>>,
                }
                unsafe extern "C" fn emit(context: *mut c_void, kind: *mut InstKind) {
                    let output = unsafe { &mut *context.cast::<Output<'_>>() };
                    output.code.push(Inst { source_site: output.source.clone(), ..Inst::new(unsafe { kind.read() }) });
                }
                let mut scratch = MaybeUninit::uninit();
                let mut output = Output { code: &mut self.code, source: &self.source_site };
                let slots = dataflow::Span::slice(&context.slots);
                let registers = value.as_ref().map_or(0, Returned::register_count);
                let source = value.as_ref().map_or(ptr::null(), ptr::from_ref);
                unsafe {
                    write_function_exit(ptr::from_mut(&mut output).cast(), scratch.as_mut_ptr(),
                        slots, registers, source, emit, register);
                }
            }
            let context = self.return_context.as_mut().unwrap();
            context.exits.push(ReturnExit { path: self.path.clone(), value, borrowed, initialized });
            self.flow = Flow::RETURN;
            Ok(())
        }
    }

    // Function bodies use B control with the original typed Builder and World owners.
    #[derive(Clone,Copy)]
    #[repr(C)] struct Cursor{phase:u32,flags:u32,index:u64,part:u64}
    #[derive(Clone,Copy,Default)]
    #[repr(C)] struct BeginFacts{void_name:u32,dataset:u32,tile:u32,view:u32,never:u32,owns:u32,value_function:u32,cpu:u32,cooperative:u32,early:u32,layout_ready:u32,scalars:u64}
    #[repr(u32)] enum BeginNeed{Void,Never,Type,InvalidOwned,Shape,Dataset,Value,Early,InvalidCooperative,Slot,Initial,Inputs,Context,Complete}
    #[repr(C)] struct BeginStep{cursor:Cursor,need:BeginNeed}
    #[repr(u32)] enum SequenceNeed{StartNext,StartStop,Statement,After,Complete}
    #[repr(C)] struct SequenceStep{cursor:Cursor,need:SequenceNeed}
    #[repr(u32)] enum FinishNeed{InvalidNever,MissingEmpty,MissingReturn,ImplicitReturn,Context,Code,Initial=10,First,NoExit,FirstModel,Slot,Registers,EmptyRegisters,Written,BindFirst,NextExit,BindOther,MergePath,JoinResult,MergeBorrowed,RebindWritten,Snapshot,OutputStorage,NextModel,Dataset,Parameter,Place,Guards,DirectGuards,Ownership,Guard,Initialization,Value,Owned,InvalidModel,Insert,RebindResult,Publish,Complete}
    #[repr(C)] struct FinishStep{cursor:Cursor,need:FinishNeed}
    #[derive(Clone,Copy,Default)]
    #[repr(C)] struct FinishFacts{expected:u32,continuing:u32,empty:u32,scoped:u32,present:u32,result:u32,other_result:u32,return_consumer:u32,model:u32,declared:u32,owns:u32,top:u32,cpu:u32,active:u32,slots:u64,scalars:u64,guards:u64}
    #[repr(C)]
    struct BodyCode {
        code: NativeEmitter,
        body: dataflow::Span,
        storage: *mut Vec<Inst>,
        ir: dataflow::Host,
        take: unsafe extern "C" fn(*mut c_void, *mut c_void),
        append: unsafe extern "C" fn(*mut c_void, *mut Vec<Inst>, u32),
    }

    unsafe extern "C" fn append_body(context: *mut c_void, storage: *mut Vec<Inst>, trim: u32) {
        let body = unsafe { &mut *storage };
        if trim != 0 {
            body.pop();
        }
        unsafe { (&mut *context.cast::<Builder<'_>>()).code.append(body) };
    }

    #[repr(C)] struct WrittenItem{present:u32,kind:u32,fields:u64}
    #[repr(C)] struct WrittenHost{next:unsafe extern "C" fn(*mut c_void)->WrittenItem,allocate:unsafe extern "C" fn(*mut c_void,u64),finish:unsafe extern "C" fn(*mut c_void)}
    unsafe extern "C"{
     #[link_name="bootstrap.function_body::start"]fn b_start()->Cursor;
     #[link_name="bootstrap.function_body::begin_step"]fn b_begin_step(state:Cursor,facts:BeginFacts)->BeginStep;
     #[link_name="bootstrap.function_body::sequence_step"]fn b_sequence_step(state:Cursor,count:u64,possible:u32,continuing:u32)->SequenceStep;
     #[link_name="bootstrap.function_body::finish_step"]fn b_finish_step(state:Cursor,facts:FinishFacts)->FinishStep;
     #[link_name = "bootstrap.return_exit::publish_body_code"]
     fn publish_body_code(body: BodyCode, scoped: u32);
     #[link_name = "bootstrap.return_exit::load_exit_slot"]
     fn load_exit_slot(code: NativeEmitter, scalar: Scalar, slot: usize) -> Reg;
     #[link_name="bootstrap.function_body::allocate_written"]fn b_allocate_written(context:*mut c_void,host:WrittenHost)->u32;
     #[link_name="bootstrap.function_body::parameter"]fn b_parameter(count:u64,context:*mut c_void,equal:unsafe extern "C" fn(*mut c_void,u64)->u32)->u64;
    }
    impl Expected{
     fn scalar_count(&self)->usize{match self{Self::Void|Self::Never=>0,Self::Value(ty)=>ty.components.len(),Self::Dataset{..}=>2}}
     fn scalar(&self,index:usize)->Scalar{match self{Self::Value(ty)=>ty.components[index].0,Self::Dataset{..}=>Scalar::U32,_=>unsafe{std::hint::unreachable_unchecked()}}}
    }
    fn model_fields(value:&Returned)->usize{match value{Returned::Unit=>0,Returned::Value(value)=>value.ty.components.len(),Returned::OwnedValue(value)=>value.value.ty.components.len(),Returned::Dataset(_)=>2}}
    fn model_scalar(value:&Returned,index:usize)->Scalar{match value{Returned::Value(value)=>value.ty.components[index].0,Returned::OwnedValue(value)=>value.value.ty.components[index].0,Returned::Dataset(data)=>if index==0{data.root.ty.components[0].0}else{Scalar::U32},Returned::Unit=>unsafe{std::hint::unreachable_unchecked()}}}
    struct Written<'a,'b,'world>{builder:&'b mut Builder<'world>,entries:std::collections::btree_map::Iter<'a,String,Returned>,current:Option<(&'a String,&'a Returned)>,registers:Vec<Reg>,output:BTreeMap<String,Vec<Reg>>}
    unsafe extern "C" fn next_written(context:*mut c_void)->WrittenItem{
     let c=unsafe{&mut *context.cast::<Written<'_,'_,'_>>()};c.current=c.entries.next();
     c.current.map_or(WrittenItem{present:0,kind:0,fields:0},|(_,value)|WrittenItem{present:1,kind:value.kind(),fields:model_fields(value)as u64})
    }
    unsafe extern "C" fn allocate_written(context:*mut c_void,index:u64){
     let c=unsafe{&mut *context.cast::<Written<'_,'_,'_>>()};let scalar=model_scalar(unsafe{c.current.unwrap_unchecked()}.1,index as usize);c.registers.push(c.builder.reg(scalar));
    }
    unsafe extern "C" fn finish_written(context:*mut c_void){
     let c=unsafe{&mut *context.cast::<Written<'_,'_,'_>>()};let(name,_)=unsafe{c.current.take().unwrap_unchecked()};c.output.insert(name.clone(),std::mem::take(&mut c.registers));
    }
    fn written(builder:&mut Builder<'_>,models:&BTreeMap<String,Returned>)->(BTreeMap<String,Vec<Reg>>,u32){
     let mut c=Written{builder,entries:models.iter(),current:None,registers:Vec::new(),output:BTreeMap::new()};
     let consumer=unsafe{b_allocate_written(std::ptr::from_mut(&mut c).cast(),WrittenHost{next:next_written,allocate:allocate_written,finish:finish_written})};(c.output,consumer)
    }
    struct Parameter<'a>{definition:&'a Definition,name:&'a str}
    unsafe extern "C" fn equal_parameter(context:*mut c_void,index:u64)->u32{
     let c=unsafe{&*context.cast::<Parameter<'_>>()};u32::from(c.definition.function.params().at(index as usize).name()==c.name)
    }
    fn parameter(definition:&Definition,name:&str)->usize{
     let mut c=Parameter{definition,name};unsafe{b_parameter(definition.function.params().len()as u64,std::ptr::from_mut(&mut c).cast(),equal_parameter)as usize}
    }

    impl Builder<'_>{
     pub(in crate::check) async fn function_body(&mut self,instance:&crate::generics::Instance,result_name:&TypeName,layout:Option<StorageLayout>,body:&Block)->Result<(Option<Returned>,Vec<Option<Returned>>)>{
      let world=self.world;let state=unsafe{world.call(self.begin_function_body(instance,result_name,layout,body)).await}?;
      let possible=u32::from(self.residency_path().possible());let mut sequence=Flow::STOP;let mut cursor=unsafe{b_start()};let mut statements=body.into_iter();let mut statement=None;
      loop{
       let step=unsafe{b_sequence_step(cursor,body.len()as u64,possible,u32::from(sequence.continues()))};cursor=step.cursor;
       match step.need{
        SequenceNeed::StartNext=>{sequence=Flow::NEXT;}
        SequenceNeed::StartStop=>{sequence=Flow::STOP;}
        SequenceNeed::Statement=>{
         let value=unsafe{statements.next().unwrap_unchecked()};self.flow=Flow::NEXT;unsafe{world.call(self.statement(&value)).await}?;statement=Some(value);
        }
        SequenceNeed::After=>{let value=unsafe{statement.take().unwrap_unchecked()};self.view_uses.after(value.span());sequence=sequence.then(self.flow);}
        SequenceNeed::Complete=>{self.flow=sequence;return unsafe{world.call(self.finish_function_body(body,state)).await};}
       }
      }
     }
     #[inline(never)]
     async fn begin_function_body(&mut self,instance:&crate::generics::Instance,result_name:&TypeName,layout:Option<StorageLayout>,body:&Block)->Result<Box<BodyState>>{
      let world=self.world;let entry=self.registers.len();let definition=&instance.definition;let mut cursor=unsafe{b_start()};
      let (mut ty, mut count) = match layout {
       Some(StorageLayout::Value(ty)) => (Some(ty), None),
       Some(StorageLayout::Dataset { element, count }) => (Some(element), count),
       None => (None, None),
      };
      let mut facts=BeginFacts{
       layout_ready:u32::from(ty.is_some()),owns:u32::from(ty.as_ref().is_some_and(Ty::owns_resources)),
       void_name:u32::from(result_name.name=="void"),dataset:u32::from(result_name.dataset),
       tile:u32::from(result_name.tile),view:u32::from(result_name.view),never:u32::from(result_name.is_never()),
       value_function:u32::from(definition.function.kind()==FunctionKind::Value),cpu:u32::from(self.program.target==Target::Cpu),
       cooperative:u32::from(definition.function.kind()==FunctionKind::Cooperative),..BeginFacts::default()
      };
      let mut expected=None;let mut slots=Vec::new();let mut initial=None;let mut inputs=None;let mut state=None;
      loop{
       let step=unsafe{b_begin_step(cursor,facts)};cursor=step.cursor;
       match step.need{
        BeginNeed::Void=>{expected=Some(Expected::Void);facts.scalars=0;}
        BeginNeed::Never=>{expected=Some(Expected::Never);facts.scalars=0;}
        BeginNeed::Type=>{
         let value=unsafe{world.call(world.ty(result_name,&definition.source,definition.function.span(),&definition.module,&definition.imports)).await}?;
         facts.owns=u32::from(value.owns_resources());ty=Some(value);
        }
        BeginNeed::InvalidOwned=>return self.fail(definition.function.span(),"B224","拥有结果由普通CPU函数返回；并行元素与通用拥有聚合尚未实现"),
        BeginNeed::Shape=>{
         count=unsafe{world.call(world.shape(&result_name.count,&definition.source,definition.function.span(),&definition.module,&definition.imports)).await}?;
        }
        BeginNeed::Dataset=>{expected=Some(Expected::Dataset{ty:unsafe{ty.take().unwrap_unchecked()},count});facts.scalars=2;}
        BeginNeed::Value=>{let value=unsafe{ty.take().unwrap_unchecked()};facts.scalars=value.components.len()as u64;expected=Some(Expected::Value(value));}
        BeginNeed::Early=>{facts.early=u32::from(early_returns(body));}
        BeginNeed::InvalidCooperative=>return self.fail(definition.function.span(),"B208","cooperative 提前返回的整块收敛语义尚未实现；协作函数保持末尾返回"),
        BeginNeed::Slot=>{let scalar=unsafe{expected.as_ref().unwrap_unchecked()}.scalar(cursor.index as usize);slots.push(self.local_slots(&Ty::scalar(scalar)).0[0]);}
        BeginNeed::Initial=>{initial=Some(self.application_initialization_state());}
        BeginNeed::Inputs=>{inputs=Some(unsafe{world.call(outputs::entry_inputs(self,instance)).await}?);}
        BeginNeed::Context=>{
         let caller=self.return_context.replace(ReturnContext{instance:instance.clone(),expected:Arc::new(unsafe{expected.take().unwrap_unchecked()}),scoped:facts.early!=0,slots:std::mem::take(&mut slots),exits:ReturnExits::default(),inputs:unsafe{inputs.take().unwrap_unchecked()}});
         let flow=std::mem::replace(&mut self.flow,Flow::NEXT);let uniform=self.control_uniform;let code_start=self.code.len();
         state=Some(Box::new(BodyState{entry,scoped:facts.early!=0,initial:unsafe{initial.take().unwrap_unchecked()},caller,flow,uniform,code_start}));
        }
        BeginNeed::Complete=>return Ok(unsafe{state.take().unwrap_unchecked()}),
       }
      }
     }

     #[inline(never)]
     async fn finish_function_body(&mut self,body:&Block,state:Box<BodyState>)->Result<(Option<Returned>,Vec<Option<Returned>>)>{
      let world=self.world;let BodyState{entry,scoped,initial,mut caller,flow,uniform,code_start}=*state;
      let instance=self.return_context.as_ref().unwrap().instance.clone();let definition=&instance.definition;
      let mut facts=FinishFacts{expected:self.return_context.as_ref().unwrap().expected.kind(),continuing:u32::from(self.flow.continues()),empty:u32::from(body.is_empty()),scoped:u32::from(scoped),cpu:u32::from(self.program.target==Target::Cpu),..FinishFacts::default()};
      let mut cursor=unsafe{b_start()};let mut initial=Some(initial);let mut context=None;let mut exits=None;let mut exit=None;
      let mut path=None;let mut result=None;let mut borrowed=BTreeMap::new();let mut initialized=Vec::new();let mut registers=Vec::new();let mut register_map=BTreeMap::new();
      let mut other_path=None;let mut other_value=None;let mut other_borrowed=BTreeMap::new();let mut other_initialized=Vec::new();let mut choice=None;
      let mut output_models=Vec::new();let mut returned=None;let mut published=None;let mut name=None;let mut model=None;let mut binding=None;let mut parameter_index=0;let mut place=None;let mut guards=Vec::new();let mut when=None;
      loop{
       let step=unsafe{b_finish_step(cursor,facts)};cursor=step.cursor;
       match step.need{
        FinishNeed::InvalidNever=>return self.fail(definition.function.span(),"B133","never 函数存在可以正常结束的路径"),
        need@(FinishNeed::MissingEmpty|FinishNeed::MissingReturn)=>return self.fail(definition.function.span(),if matches!(need,FinishNeed::MissingEmpty){"B132"}else{"B133"},"函数存在未返回普通值的继续路径"),
        FinishNeed::ImplicitReturn=>{unsafe{world.call(self.return_statement(None,definition.function.span())).await}?;}
        FinishNeed::Context=>{
         context=self.return_context.take();self.return_context=caller.take();self.flow=flow;self.control_uniform=uniform;facts.top=u32::from(self.return_context.is_none());
        }
        FinishNeed::Code=>{
         let mut body = self.code.split_off(code_start);
         let mut scratch = MaybeUninit::uninit();
         let code = NativeEmitter::new(self, scratch.as_mut_ptr());
         let storage = ptr::from_mut(&mut body);
         unsafe {
          publish_body_code(BodyCode {
           code, body:dataflow::Span::slice(&*storage), storage, ir:dataflow::HOST,
           take:dataflow::take_block, append:append_body,
          }, facts.scoped);
         }
        }
        FinishNeed::Initial=>{self.initialized=unsafe{initial.take().unwrap_unchecked()};}
        FinishNeed::First=>{
         let value=unsafe{context.as_mut().unwrap_unchecked()};facts.slots=value.slots.len()as u64;facts.scalars=value.expected.scalar_count()as u64;
         self.inherit_recursive_element_ranges(&instance.name, code_start, value.exits.values_mut());
         exits=Some(std::mem::take(&mut value.exits));exit=unsafe{exits.as_mut().unwrap_unchecked()}.next();facts.present=u32::from(exit.is_some());
        }
        FinishNeed::NoExit=>{self.flow=Flow::STOP;self.path=bounds::Clause::impossible();return Ok((None,vec![None;definition.function.params().len()]));}
        FinishNeed::FirstModel=>{
         let ReturnExit{path:p,value,borrowed:b,initialized:i}=unsafe{exit.take().unwrap_unchecked()};path=Some(p);result=value;borrowed=b?;initialized=i;facts.result=u32::from(result.is_some());
        }
        FinishNeed::Slot=>{
         let value=unsafe{context.as_ref().unwrap_unchecked()};let scalar=value.expected.scalar(cursor.index as usize);let slot = value.slots[cursor.index as usize];
         let mut scratch = MaybeUninit::uninit();
         registers.push(unsafe { load_exit_slot(NativeEmitter::new(self, scratch.as_mut_ptr()), scalar, slot) });
        }
        FinishNeed::Registers=>{registers=unsafe{result.as_ref().unwrap_unchecked()}.registers();}
        FinishNeed::EmptyRegisters=>{registers=Vec::new();}
        FinishNeed::Written=>{(register_map,facts.return_consumer)=written(self,&borrowed);}
        FinishNeed::BindFirst=>{
         self.bind_return_exit(&mut result,&mut borrowed,&mut initialized,unsafe{path.as_mut().unwrap_unchecked()},&registers,&register_map,entry);self.path=unsafe{path.take().unwrap_unchecked()};
        }
        FinishNeed::NextExit=>{exit=unsafe{exits.as_mut().unwrap_unchecked()}.next();facts.present=u32::from(exit.is_some());}
        FinishNeed::BindOther=>{
         let ReturnExit{path,value,borrowed,initialized}=unsafe{exit.take().unwrap_unchecked()};other_path=Some(path);other_value=value;other_borrowed=borrowed?;other_initialized=initialized;
         self.bind_return_exit(&mut other_value,&mut other_borrowed,&mut other_initialized,unsafe{other_path.as_mut().unwrap_unchecked()},&registers,&register_map,entry);facts.other_result=u32::from(other_value.is_some());
        }
        FinishNeed::MergePath=>{
         initialized.extend(std::mem::take(&mut other_initialized));choice=Some(bounds::Condition::paths(self.path.clone(),unsafe{other_path.as_ref().unwrap_unchecked()}.clone()));self.path=bounds::Clause::either(&self.path,unsafe{other_path.as_ref().unwrap_unchecked()});
        }
        FinishNeed::JoinResult=>{unsafe{result.as_mut().unwrap_unchecked()}.join(unsafe{other_value.take().unwrap_unchecked()},false,choice.as_ref());}
        FinishNeed::MergeBorrowed=>{
         for (name, owner) in &mut borrowed {
          owner.join(other_borrowed.remove(name).unwrap(), false, choice.as_ref());
         }
         other_path.take();other_value.take();choice.take();
        }
        FinishNeed::RebindWritten=>{
         for (name, model) in &mut borrowed {
          native_function::rebind_model(model, register_map.remove(name).unwrap());
         }
        }
        FinishNeed::Snapshot=>{
         let params = definition.function.params();
         output_models = (0..params.len()).map(|index| borrowed.get(params.at(index).name()).cloned()).collect();
         published = Some(std::mem::take(&mut borrowed).into_iter());
        }
        FinishNeed::OutputStorage=>{returned=result.as_ref().map(|value|self.returned_storage(value));}
        FinishNeed::NextModel=>{
         let value=unsafe{published.as_mut().unwrap_unchecked()}.next();facts.present=u32::from(value.is_some());
         if let Some((key,value))=value{facts.model=value.kind();name=Some(key);model=Some(value);}
        }
        FinishNeed::Dataset=>{
         let Returned::Dataset(value)=(unsafe{model.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};binding=Some(Binding::ApplicationData(value));
        }
        FinishNeed::Parameter=>{parameter_index=parameter(definition,unsafe{name.as_deref().unwrap_unchecked()});}
        FinishNeed::Place=>{
         let value=self.env[unsafe{name.as_ref().unwrap_unchecked()}].stored_place().unwrap();facts.declared=u32::from(outputs::declared(&instance,parameter_index));facts.owns=u32::from(value.ty().owns_resources());place=Some(value);
        }
        FinishNeed::Guards=>{
         guards=unsafe{world.call(outputs::guards(self,&instance,parameter_index,place.as_ref().unwrap_unchecked().ty(),&context.as_ref().unwrap_unchecked().inputs,returned.as_ref())).await}?;facts.guards=guards.len()as u64;
        }
        FinishNeed::DirectGuards=>{
         let direct=returned.as_ref().map(|value:&Value|Value{ty:value.ty.clone(),regs:value.regs.clone(),proof:bounds::Proof::default(),uniform:value.uniform,literal:value.literal,constant:value.constant.clone()});
         guards=unsafe{world.call(outputs::guards(self,&instance,parameter_index,place.as_ref().unwrap_unchecked().ty(),&context.as_ref().unwrap_unchecked().inputs,direct.as_ref())).await}?;facts.guards=guards.len()as u64;
        }
        FinishNeed::Ownership=>{outputs::apply_ownership(unsafe{model.as_mut().unwrap_unchecked()},unsafe{place.as_ref().unwrap_unchecked()}.ty(),0,&guards);}
        FinishNeed::Guard=>{let value=guards[cursor.part as usize].condition();facts.active=u32::from(value.active());when=Some(value);}
        FinishNeed::Initialization=>{
         let place=unsafe{place.as_ref().unwrap_unchecked()};let part=place.clone().project(Ty::scalar(place.ty().components[cursor.part as usize].0),&[cursor.part as usize]);let source=address::InitializationSource::Position(unsafe{world.call(self.position_origin(&part,definition.function.span())).await}?);
         initialized.push(address::InitializationEffect::Position(address::Initialization{source,when:unsafe{when.take().unwrap_unchecked()}}));
        }
        FinishNeed::Value=>{
         let Returned::Value(value)=(unsafe{model.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         let Binding::Owned(owner)=&self.env[unsafe{name.as_ref().unwrap_unchecked()}]else{unsafe{std::hint::unreachable_unchecked()}};
         let owner=OwnedBinding{place:owner.place.clone(),initialization:owner.initialization.clone(),proof:value.proof,uniform:value.uniform};self.initialize_output(&owner.place,&guards);binding=Some(Binding::Owned(owner));
        }
        FinishNeed::Owned=>{
         let Returned::OwnedValue(mut value)=(unsafe{model.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};let place=unsafe{place.take().unwrap_unchecked()};self.initialize_output(&place,&guards);value.place=Some(place);binding=Some(Binding::OwnedValue(value));
        }
        FinishNeed::InvalidModel=>unsafe{std::hint::unreachable_unchecked()},
        FinishNeed::Insert=>{self.env.insert(unsafe{name.take().unwrap_unchecked()},unsafe{binding.take().unwrap_unchecked()});place.take();guards.clear();when.take();}
        FinishNeed::RebindResult=>{self.rebind_returned(unsafe{result.as_mut().unwrap_unchecked()},std::mem::take(&mut registers));}
        FinishNeed::Publish=>{self.view_model.initialization=std::mem::take(&mut initialized);self.view_model.normal_returns=Some(bounds::Condition::execution(&self.path));}
        FinishNeed::Complete=>return Ok((result,output_models)),
       }
      }
     }
    }
}
mod selection {
    //! 选择式先检查两侧，在运行时只求值一侧；结果仍是普通值。
    use super::*;
    use std::{ffi::c_void, ptr};
    impl Builder<'_> {
        #[inline(never)]
        pub(super) async fn selection(
            &mut self,
            condition: &Expr,
            yes: &Expr,
            no: &Expr,
            span: Span,
        ) -> Result<Option<Value>> {
            unsafe { self.world.call(self.selection_expected(condition, yes, no, span, None)).await }
        }
        pub(super) async fn selection_expected(
            &mut self,
            condition: &Expr,
            yes: &Expr,
            no: &Expr,
            span: Span,
            expected: Option<&Ty>,
        ) -> Result<Option<Value>> {
            let result = unsafe { self.world.call(self.selection_returned(condition, yes, no, span, expected)).await }?;
            self.returned_expression(result, span, false)
        }
        #[inline(never)]
        pub(super) async fn selection_returned(
            &mut self,
            condition: &Expr,
            yes: &Expr,
            no: &Expr,
            span: Span,
            expected: Option<&Ty>,
        ) -> Result<Option<returns::Returned>> {
            let Some(c) = unsafe { self.world.call(self.temporary_scope(condition.span(), async |builder| Ok((unsafe { builder.world.call(builder.expr(condition)).await }?, view::Borrow::default())))).await }? else {
                return Ok(None);
            };
            self.require_bool(&c, condition.span())?;
            // 条件求值完成后才进入两臂合并，条件递归不保留合并阶段的局部状态。
            unsafe { self.world.call(self.selection_after_condition(c,
                (yes.span(), async |builder| unsafe { builder.world.call(builder.evaluate_returned(yes, expected)).await }),
                (no.span(), async |builder| unsafe { builder.world.call(builder.evaluate_returned(no, expected)).await }),
                async |builder, names| unsafe { builder.world.call(expression_assignments(builder, yes, names)).await }, span)).await }
        }
        pub(super) async fn selection_after_condition(
            &mut self,
            c: Value,
            yes: (Span, impl std::ops::AsyncFnOnce(&mut Self) -> Result<Option<returns::Returned>>),
            no: (Span, impl std::ops::AsyncFnOnce(&mut Self) -> Result<Option<returns::Returned>>),
            modified: impl std::ops::AsyncFnOnce(&Self, &mut BTreeSet<String>) -> Result<()>,
            span: Span,
        ) -> Result<Option<returns::Returned>> {
            let (yes_span,yes_body)=yes;let (no_span,no_body)=no;
            let mut yes_body=Some(yes_body);let mut no_body=Some(no_body);let mut modified=Some(modified);
            let mut cursor=SelectionCursor {phase:0};let mut facts=SelectionFacts {continuing:0,present:0,other:0,outer:0,condition:u32::from(c.uniform)};
            let mut entry:Option<SelectionEntry>=None;let mut first:Option<SelectionFirst>=None;let mut partition=None;
            let mut yes_modified=BTreeSet::new();let mut control=false;let mut first_exit=0;let mut yes_exit=0;
            let mut a_result=None;let mut yes_owners=Vec::new();let mut b_result=None;let mut no_owners=Vec::new();
            loop {
                let step=unsafe {selection_step(cursor,facts)};cursor=step.cursor;
                match step.need {
                    SelectionNeed::Prepare=>{
                        self.remember_loop_control(&c);partition=Some(bounds::Condition::of(&c).shared());
                        let prefix=self.code.len();let outer_regions=std::mem::take(&mut self.memory_regions);let environment=self.env.clone();
                        let original=environment.keys().cloned().collect::<BTreeSet<_>>();let path=self.path.clone();let initialized=self.application_initialization_state();
                        let effects=(self.reads.clone(),self.writes.clone(),self.cross_access.clone());
                        entry=Some(SelectionEntry {prefix,outer_regions,environment,original,path,initialized,effects});
                    },
                    SelectionNeed::Modified=>{modified.take().unwrap()(self,&mut yes_modified).await?;control=self.control_uniform;facts.outer=u32::from(control);},
                    SelectionNeed::EnterYes=>{self.control_uniform=step.uniform!=0;self.refine_bounds(partition.as_ref().unwrap(),true);self.flow=Flow::NEXT;},
                    SelectionNeed::Yes=>{
                        first_exit=self.return_context.as_ref().map_or(0,|context|context.exit_count());
                        (a_result,yes_owners)=unsafe {self.world.call(self.selection_arm(yes_span,&entry.as_ref().unwrap().original,yes_body.take().unwrap())).await}?;
                        yes_exit=self.return_context.as_ref().map_or(0,|context|context.exit_count());facts.present=u32::from(a_result.is_some());facts.continuing=u32::from(self.flow.continues());
                    },
                    SelectionNeed::Missing=>return self.fail(span,"B228","选择式需要值"),
                    SelectionNeed::EnterNo=>{
                        let SelectionEntry {prefix,outer_regions,environment,original,path,initialized,effects}=entry.take().unwrap();
                        let yes_flow=self.flow;let yes_env=self.env.clone();let yes_path=self.path.clone();
                        let yes_effects=(std::mem::replace(&mut self.reads,effects.0),std::mem::replace(&mut self.writes,effects.1),std::mem::replace(&mut self.cross_access,effects.2));
                        let yes_init=std::mem::replace(&mut self.initialized,initialized);let yes_init=self.application_empty_initialization(yes_init);
                        let yes=self.code.split_off(prefix);let yes_regions=std::mem::take(&mut self.memory_regions);
                        self.restore_expression_environment(environment,&yes_modified);self.path=path;self.refine_bounds(partition.as_ref().unwrap(),false);self.flow=Flow::NEXT;
                        first=Some(SelectionFirst {prefix,outer_regions,original,yes_flow,yes_env,yes_path,yes_init,yes_effects,yes,yes_regions,first_exit,yes_exit,a_result:a_result.take(),yes_owners:std::mem::take(&mut yes_owners)});
                    },
                    SelectionNeed::No=>{
                        (b_result,no_owners)=unsafe {self.world.call(self.selection_arm(no_span,&first.as_ref().unwrap().original,no_body.take().unwrap())).await}?;
                        facts.present=u32::from(b_result.is_some());facts.other=u32::from(first.as_ref().unwrap().a_result.is_some());facts.continuing=u32::from(self.flow.continues());
                    },
                    SelectionNeed::Same=>{
                        let a=self.returned_storage(first.as_ref().unwrap().a_result.as_ref().unwrap());let b=self.returned_storage(b_result.as_ref().unwrap());self.require_same(&a.ty,&b.ty,span)?;
                    },
                    SelectionNeed::Finish=>{
                        let SelectionFirst {prefix,outer_regions,original:_,yes_flow,yes_env,yes_path,yes_init,yes_effects,yes,yes_regions,first_exit,yes_exit,a_result,yes_owners}=first.take().unwrap();
                        let partition=partition.take().unwrap();
                        let no_flow = self.flow;
                        let no_path = self.path.clone();
                        let no_init = self.take_application_initialization_state();
                        let input=SelectionMergeInput {truth:c.constant.as_ref().map_or(0,|bits|if bits[0]!=0{2}else{1}),yes_live:u32::from(yes_flow.continues()),no_live:u32::from(no_flow.continues()),
                            returns:u32::from(self.return_context.is_some()),uniform:u32::from(control)};
                        let mut merge=SelectionMerge {builder:self,condition:&c,prefix,first_exit,yes_exit,yes_flow,no_flow,
                            yes_env:Some(yes_env),no_env:None,yes_path:Some(yes_path),no_path:Some(no_path),yes_init:Some(yes_init),no_init:Some(no_init),selected_init:None,yes_effects:Some(yes_effects),
                            outer_regions:Some(outer_regions),regions:[Some(yes_regions),None],no:None,region_entries:None,region:None,binding:0,write_entries:None,write:None,
                            owners:[Some(yes_owners),Some(no_owners)],presences:[None,None],owner_entries:None,present:None,owner:None};
                        unsafe {selection_merge(input,SelectionMergeHost {context:&mut merge,next_region:merge_region,next_write:merge_write,owner_possible:merge_owner_possible,next_owner:merge_owner,action:merge_action})};
                        let no=merge.no.take().unwrap();drop(merge);
                        let input=SelectionResultInput {
                            truth:c.constant.as_ref().map_or(0,|bits|if bits[0]!=0{2}else{1}),
                            uniform:u32::from(c.uniform),
                            condition:c.regs[0],
                        };
                        let mut scratch=std::mem::MaybeUninit::uninit();
                        let code=NativeEmitter::new(self,scratch.as_mut_ptr());
                        let mut values=SelectionValues {builder:self,partition,yes,no,yes_result:a_result,no_result:b_result,
                            a:None,b:None,slots:Vec::new(),regs:Vec::new(),selected:None,proof:None,output:None};
                        let blocks=ir::dataflow::NativeBlocks {
                            first:(&raw mut values.yes).cast(),
                            second:(&raw mut values.no).cast(),
                            bytes:std::mem::size_of::<Vec<Inst>>(),
                            take:ir::dataflow::take_block,
                        };
                        let host=SelectionHost {
                            context:ptr::from_mut(&mut values).cast(),
                            code,
                            blocks,
                            storage:selection_storage,
                            layout:selection_layout,
                            operand:selection_operand,
                            scalar:selection_scalar,
                            append:selection_append,
                            result:selection_register,
                            action:selection_action,
                        };
                        unsafe { selection_result(input,host) };
                        return Ok(values.output);
                    },
                }
            }

        }
    }

    impl Builder<'_> {
        async fn selection_arm(&mut self,span:Span,original:&BTreeSet<String>,lower:impl std::ops::AsyncFnOnce(&mut Self)->Result<Option<returns::Returned>>)->Result<(Option<returns::Returned>,Vec<Binding>)> {
            unsafe { self.world.call(self.temporary_scope(span,async |builder|{
                let value=lower(builder).await?;
                let retained=value.as_ref().and_then(returns::Returned::view_value).map(|value|value.proof.typed_view_borrow(&value.ty)).unwrap_or_default();
                let borrow=retained.owners().restricted(&builder.path);
                let names = {
                    let mut scan = OwnerScan { bindings: builder.env.iter(), original, current: None };
                    let mut names = Vec::new();
                    while let Some((name, binding)) = scan.next_candidate() {
                        let references = unsafe { builder.world.call(binding.view_borrow(builder)).await }?.owners();
                        let mut evidence = OwnerEvidence {
                            builder,
                            borrow: &borrow,
                            references,
                            resources: binding.application_resources().into_iter(),
                            sources: borrow.sources.entries(),
                        };
                        if evidence.retains_owner() {
                            names.push(name.clone());
                        }
                    }
                    names
                };
                let count = names.len();
                let mut moves = OwnerMoves { builder, names, owners: Vec::new() };
                unsafe {
                    move_owners(count, OwnerNamesHost {
                        context: &mut moves,
                        name: owner_name,
                        exchange: exchange_owner_names,
                        take: take_owner_move,
                    });
                }
                let owners = moves.owners;
                Ok(((value,owners),retained))
            })).await }
        }
    }


    #[repr(C)]
    #[derive(Clone,Copy)]
    struct BranchCursor {phase:u32}
    #[repr(C)]
    #[derive(Clone,Copy)]
    struct BranchFacts {truth:u32,outer_control:u32,condition_uniform:u32,yes_live:u32,no_live:u32}
    #[repr(u32)]
    enum BranchNeed {KnownYes,KnownNo,DynamicYes,DynamicNo,OnlyYes,OnlyNo,Both,Neither,Complete}
    #[repr(C)]
    struct BranchStep {cursor:BranchCursor,need:BranchNeed,uniform:u32}
    unsafe extern "C" {
        #[link_name="bootstrap.function_body::branch_step"]
        fn branch_step(cursor:BranchCursor,facts:BranchFacts)->BranchStep;
    }
    struct BranchEntry {environment:BTreeMap<String,Binding>,path:bounds::Clause,initialized:BTreeSet<Position>}
    struct BranchExit {code:Vec<Inst>,initialized:BTreeSet<Position>,environment:BTreeMap<String,Binding>,path:bounds::Clause,flow:Flow}
    impl Builder<'_> {
        pub(super) async fn conditional_blocks(&mut self,c:Value,
            yes_body:impl std::ops::AsyncFnOnce(&mut Self)->Result<()>,no_body:impl std::ops::AsyncFnOnce(&mut Self)->Result<()>,span:Span)->Result<()> {
            let partition=bounds::Condition::of(&c).shared();
            let mut facts=BranchFacts {truth:match partition.boolean_constant(){None=>0,Some(false)=>1,Some(true)=>2},
                outer_control:u32::from(self.control_uniform),condition_uniform:u32::from(c.uniform),yes_live:0,no_live:0};
            let mut cursor=BranchCursor {phase:0};let mut yes_body=Some(yes_body);let mut no_body=Some(no_body);
            let mut entry=None;let mut original=None;let mut yes_exit=None;let mut no_exit=None;let mut prefix=0;
            loop {
                let step=unsafe {branch_step(cursor,facts)};cursor=step.cursor;
                match step.need {
                    BranchNeed::KnownYes=>{self.refine_bounds(&partition,true);yes_body.take().unwrap()(self).await?;},
                    BranchNeed::KnownNo=>{self.refine_bounds(&partition,false);no_body.take().unwrap()(self).await?;},
                    BranchNeed::DynamicYes=>{
                        self.remember_loop_control(&c);
                        let environment=self.env.clone();let path=self.path.clone();prefix=self.code.len();let initialized=self.application_initialization_state();
                        entry=Some(BranchEntry {environment,path,initialized});
                        self.control_uniform=step.uniform!=0;self.refine_bounds(&partition,true);yes_body.take().unwrap()(self).await?;
                    },
                    BranchNeed::DynamicNo=>{
                        let code=self.code.split_off(prefix);let initialized=self.take_application_initialization_state();let environment=self.env.clone();let path=self.path.clone();let flow=self.flow;
                        facts.yes_live=u32::from(flow.continues());yes_exit=Some(BranchExit {code,initialized,environment,path,flow});
                        let outer=entry.take().unwrap();self.flow=Flow::NEXT;self.initialized=outer.initialized;self.env=outer.environment.clone();self.path=outer.path;
                        original=Some(outer.environment);self.refine_bounds(&partition,false);no_body.take().unwrap()(self).await?;
                        let code=self.code.split_off(prefix);let initialized=self.take_application_initialization_state();let flow=self.flow;facts.no_live=u32::from(flow.continues());
                        let environment=self.env.clone();let path=self.path.clone();no_exit=Some(BranchExit {code,initialized,environment,path,flow});
                    },
                    need @ (BranchNeed::OnlyYes|BranchNeed::OnlyNo|BranchNeed::Both|BranchNeed::Neither)=>{
                        let yes=yes_exit.take().unwrap();let no=no_exit.take().unwrap();
                        match need {
                            BranchNeed::OnlyYes=>{self.path=yes.path;self.env=yes.environment;self.initialized=yes.initialized;},
                            BranchNeed::OnlyNo=>{self.path=no.path;self.env=no.environment;self.initialized=no.initialized;},
                            BranchNeed::Both=>{
                                self.path=bounds::Clause::either(&yes.path,&no.path);self.view_uses.after(span);self.env=yes.environment;
                                let when=owned_presence::Presence::input(&c);self.join_initialization(&when,yes.initialized,no.initialized);
                                self.join_environment_selected(no.environment,&when,&when.condition());
                            },
                            _=>{self.path=bounds::Clause::impossible();self.env=original.take().unwrap();self.join_initialization(&owned_presence::Presence::input(&c),yes.initialized,no.initialized);},
                        }
                        self.flow=yes.flow.union(no.flow);self.control_uniform=step.uniform!=0;
                        self.emit(ir::dataflow::native_branch(c.regs[0],yes.code,no.code));
                    },
                    BranchNeed::Complete=>return Ok(()),
                }
            }
        }
    }

    #[repr(C)]
    struct SelectionResultInput { truth:u32, uniform:u32, condition:Reg }
    #[repr(C)]
    struct SelectionStorage {yes:u32,no:u32,yes_regs:usize,no_regs:usize,yes_uniform:u32,no_uniform:u32}
    #[repr(C)]
    struct SelectionLayout { slots:ir::dataflow::Span, components:usize }
    #[repr(u32)]
    enum SelectionAction {Known,BeginPaths,Aliases,Path,CommonProof,CaptureProof,Join,Take,Finish}
    #[repr(C)]
    struct SelectionHost {
        context:*mut c_void,
        code:NativeEmitter,
        blocks:ir::dataflow::NativeBlocks,
        storage:unsafe extern "C" fn(*mut c_void)->SelectionStorage,
        layout:unsafe extern "C" fn(*mut c_void)->SelectionLayout,
        operand:unsafe extern "C" fn(*mut c_void,u32,usize)->Reg,
        scalar:unsafe extern "C" fn(*mut c_void,usize)->Scalar,
        append:unsafe extern "C" fn(*mut c_void,u32,*mut InstKind),
        result:unsafe extern "C" fn(*mut c_void,Reg),
        action:unsafe extern "C" fn(*mut c_void,SelectionAction,u32),
    }
    unsafe extern "C" {
        #[link_name="bootstrap.return_exit::selection_result"]
        fn selection_result(input:SelectionResultInput,host:SelectionHost);
    }
    struct SelectionValues<'a,'w> {
        builder:&'a mut Builder<'w>,partition:bounds::SharedCondition,
        yes:Vec<Inst>,no:Vec<Inst>,yes_result:Option<returns::Returned>,no_result:Option<returns::Returned>,
        a:Option<Value>,b:Option<Value>,slots:Vec<usize>,regs:Vec<Reg>,selected:Option<bounds::Clause>,proof:Option<bounds::Proof>,output:Option<returns::Returned>,
    }
    impl SelectionValues<'_,'_> {
        fn storage(&self)->&Value {self.a.as_ref().or(self.b.as_ref()).unwrap()}
    }
    unsafe extern "C" fn selection_storage(context:*mut c_void)->SelectionStorage {
        let values=unsafe { &mut *context.cast::<SelectionValues<'_,'_>>() };
        values.a=values.yes_result.as_ref().map(|value|values.builder.returned_storage(value));
        values.b=values.no_result.as_ref().map(|value|values.builder.returned_storage(value));
        SelectionStorage {
            yes:u32::from(values.a.is_some()), no:u32::from(values.b.is_some()),
            yes_regs:values.a.as_ref().map_or(0,|v|v.regs.len()), no_regs:values.b.as_ref().map_or(0,|v|v.regs.len()),
            yes_uniform:u32::from(values.a.as_ref().is_none_or(|v|v.uniform)),
            no_uniform:u32::from(values.b.as_ref().is_none_or(|v|v.uniform)),
        }
    }
    unsafe extern "C" fn selection_layout(context:*mut c_void)->SelectionLayout {
        let values=unsafe { &mut *context.cast::<SelectionValues<'_,'_>>() };
        let ty=&values.a.as_ref().or(values.b.as_ref()).unwrap().ty;
        values.slots=values.builder.local_slots(ty).0;
        SelectionLayout { slots:ir::dataflow::Span::slice(&values.slots), components:ty.components.len() }
    }
    unsafe extern "C" fn selection_operand(context:*mut c_void,side:u32,index:usize)->Reg {
        let values=unsafe { &*context.cast::<SelectionValues<'_,'_>>() };
        let arm=if side==0 { &values.a } else { &values.b };
        arm.as_ref().unwrap().regs[index]
    }
    unsafe extern "C" fn selection_scalar(context:*mut c_void,index:usize)->Scalar {
        unsafe { &*context.cast::<SelectionValues<'_,'_>>() }.storage().ty.components[index].0
    }
    unsafe extern "C" fn selection_append(context:*mut c_void,side:u32,kind:*mut InstKind) {
        let values=unsafe { &mut *context.cast::<SelectionValues<'_,'_>>() };
        let arm=if side==0 { &mut values.yes } else { &mut values.no };
        arm.push(Inst::new(unsafe { kind.read() }));
    }
    unsafe extern "C" fn selection_register(context:*mut c_void,register:Reg) {
        unsafe { &mut *context.cast::<SelectionValues<'_,'_>>() }.regs.push(register);
    }
    unsafe extern "C" fn selection_action(context:*mut c_void,action:SelectionAction,side:u32) {
     let v=unsafe { &mut *context.cast::<SelectionValues<'_,'_>>() };
     match action {
      SelectionAction::Known=>{
       let(code,result)=if side==0{(&mut v.yes,&mut v.yes_result)}else{(&mut v.no,&mut v.no_result)};
       v.builder.code.extend(std::mem::take(code));v.output=result.take();
      },
      SelectionAction::BeginPaths=>v.selected=Some(bounds::Clause::impossible()),
      SelectionAction::Aliases=>{
       let value=if side==0{v.a.as_ref().unwrap()}else{v.b.as_ref().unwrap()};
       let aliases=bounds::Proof::capture(value).output_aliases(&v.regs,&v.builder.registers,&bounds::OutputBindings::new());
       v.selected=Some(bounds::Clause::either(v.selected.as_ref().unwrap(),&v.partition.assume(&aliases,side==0)));
      },
      SelectionAction::Path=>v.builder.path=bounds::Clause::both(&v.builder.path,v.selected.as_ref().unwrap()),
      SelectionAction::CommonProof=>v.proof=Some(bounds::Proof::common(v.a.as_ref().unwrap(),v.b.as_ref().unwrap(),Some(&v.partition),Some(&v.regs))),
      SelectionAction::CaptureProof=>v.proof=Some(bounds::Proof::capture(v.storage())),
      SelectionAction::Join=>{
       let mut a=v.yes_result.take().unwrap();a.join(v.no_result.take().unwrap(),false,Some(&v.partition));v.output=Some(a);
      },
      SelectionAction::Take=>v.output=if side==0{v.yes_result.take()}else{v.no_result.take()},
      SelectionAction::Finish=>{
       let result=v.output.as_mut().unwrap();v.builder.rebind_returned(result,std::mem::take(&mut v.regs));
       if let returns::Returned::Value(value)=result {value.proof=v.proof.take().unwrap();value.uniform=side!=0;value.literal=false;value.constant=None;}
      },
     }
    }

    #[repr(C)]
    struct SelectionMergeInput {truth:u32,yes_live:u32,no_live:u32,returns:u32,uniform:u32}
    #[repr(C)]
    struct SelectionWriteFacts {present:u32,occupied:u32,stored:u32,value:u32}
    #[repr(u32)]
    enum SelectionMergeAction {
     RememberYes,RememberNo,Initialize,Split,BeginRegions,Region,InsertWrite,JoinWrite,ClearWrite,EndRegions,
     Environment,YesEffects,MergeEffects,YesPath,NoPath,EitherPath,ImpossiblePath,SelectExits,
     YesFlow,NoFlow,UnionFlow,RestoreInit,NoEnvironment,JoinEnvironment,Control,PrepareOwners,BeginOwners,HoldOwner,EndOwners,
    }
    #[repr(C)]
    struct SelectionMergeHost<'a,'w> {
     context:*mut SelectionMerge<'a,'w>,next_region:unsafe extern "C" fn(*mut SelectionMerge<'a,'w>)->u32,
     next_write:unsafe extern "C" fn(*mut SelectionMerge<'a,'w>)->SelectionWriteFacts,
     owner_possible:unsafe extern "C" fn(*mut SelectionMerge<'a,'w>,u32)->u32,next_owner:unsafe extern "C" fn(*mut SelectionMerge<'a,'w>)->u32,
     action:unsafe extern "C" fn(*mut SelectionMerge<'a,'w>,SelectionMergeAction,u32),
    }
    unsafe extern "C" {
     #[link_name="bootstrap.function_body::selection_merge"] fn selection_merge(input:SelectionMergeInput,host:SelectionMergeHost<'_,'_>);
    }
    type SelectionWrites=BTreeMap<(u32,u32),Option<Box<bounds::Proof>>>;
    type SelectionRegion=(BTreeSet<(bool,u32,u32)>,SelectionWrites);
    type SelectionRegions=BTreeMap<usize,SelectionRegion>;
    type SelectionEffects=(BTreeSet<usize>,BTreeSet<usize>,BTreeSet<usize>);
    struct SelectionMerge<'a,'w> {
     builder:&'a mut Builder<'w>,condition:&'a Value,prefix:usize,first_exit:usize,yes_exit:usize,yes_flow:Flow,no_flow:Flow,
     yes_env:Option<BTreeMap<String,Binding>>,no_env:Option<BTreeMap<String,Binding>>,yes_path:Option<bounds::Clause>,no_path:Option<bounds::Clause>,
     yes_init:Option<BTreeSet<Position>>,no_init:Option<BTreeSet<Position>>,selected_init:Option<BTreeSet<Position>>,yes_effects:Option<SelectionEffects>,
     outer_regions:Option<SelectionRegions>,regions:[Option<SelectionRegions>;2],no:Option<Vec<Inst>>,
     region_entries:Option<std::collections::btree_map::IntoIter<usize,SelectionRegion>>,region:Option<(usize,SelectionRegion)>,binding:usize,
     write_entries:Option<std::collections::btree_map::IntoIter<(u32,u32),Option<Box<bounds::Proof>>>>,write:Option<((u32,u32),Option<Box<bounds::Proof>>)>,
     owners:[Option<Vec<Binding>>;2],presences:[Option<owned_presence::Presence>;2],owner_entries:Option<std::vec::IntoIter<Binding>>,present:Option<owned_presence::Presence>,owner:Option<Binding>,
    }
    unsafe extern "C" fn merge_region(context:*mut SelectionMerge<'_,'_>)->u32 {
     let v=unsafe {&mut *context};v.region=v.region_entries.as_mut().unwrap().next();u32::from(v.region.is_some())
    }
    unsafe extern "C" fn merge_write(context:*mut SelectionMerge<'_,'_>)->SelectionWriteFacts {
     let v=unsafe {&mut *context};v.write=v.write_entries.as_mut().unwrap().next();
     let Some((range,value))=&v.write else{return SelectionWriteFacts {present:0,occupied:0,stored:0,value:0}};
     let stored=v.builder.memory_regions[&v.binding].1.get(range);
     SelectionWriteFacts {present:1,occupied:u32::from(stored.is_some()),stored:u32::from(stored.is_some_and(|v|v.is_some())),value:u32::from(value.is_some())}
    }
    unsafe extern "C" fn merge_owner_possible(context:*mut SelectionMerge<'_,'_>,side:u32)->u32 {
     let v=unsafe {&mut *context};u32::from(v.builder.owned_possible(v.presences[side as usize].as_ref().unwrap()))
    }
    unsafe extern "C" fn merge_owner(context:*mut SelectionMerge<'_,'_>)->u32 {
     let v=unsafe {&mut *context};v.owner=v.owner_entries.as_mut().unwrap().next();u32::from(v.owner.is_some())
    }
    unsafe extern "C" fn merge_action(context:*mut SelectionMerge<'_,'_>,action:SelectionMergeAction,side:u32) {
     let v=unsafe {&mut *context};
     match action {
      SelectionMergeAction::RememberYes=>v.selected_init=Some(v.yes_init.as_ref().unwrap().clone()),
      SelectionMergeAction::RememberNo=>v.selected_init=Some(v.no_init.as_ref().unwrap().clone()),
      SelectionMergeAction::Initialize=>v.builder.join_initialization(&owned_presence::Presence::input(v.condition),v.yes_init.take().unwrap(),v.no_init.take().unwrap()),
      SelectionMergeAction::Split=>{v.no=Some(v.builder.code.split_off(v.prefix));v.regions[1]=Some(std::mem::replace(&mut v.builder.memory_regions,v.outer_regions.take().unwrap()));},
      SelectionMergeAction::BeginRegions=>v.region_entries=Some(v.regions[side as usize].take().unwrap().into_iter()),
      SelectionMergeAction::Region=>{
       let(binding,(reads,writes))=v.region.take().unwrap();v.binding=binding;v.builder.memory_regions.entry(binding).or_default().0.extend(reads);v.write_entries=Some(writes.into_iter());
      },
      SelectionMergeAction::InsertWrite=>{let(range,value)=v.write.take().unwrap();v.builder.memory_regions.get_mut(&v.binding).unwrap().1.insert(range,value);},
      SelectionMergeAction::JoinWrite=>{
       let(range,value)=v.write.take().unwrap();v.builder.memory_regions.get_mut(&v.binding).unwrap().1.get_mut(&range).unwrap().as_deref_mut().unwrap().join(value.as_deref().unwrap(),1,None);
      },
      SelectionMergeAction::ClearWrite=>{let(range,_value)=v.write.take().unwrap();*v.builder.memory_regions.get_mut(&v.binding).unwrap().1.get_mut(&range).unwrap()=None;},
      SelectionMergeAction::EndRegions=>{v.regions[side as usize].take();v.region_entries=None;v.write_entries=None;},
      SelectionMergeAction::Environment=>v.no_env=Some(std::mem::replace(&mut v.builder.env,v.yes_env.take().unwrap())),
      SelectionMergeAction::YesEffects=>{(v.builder.reads,v.builder.writes,v.builder.cross_access)=v.yes_effects.take().unwrap();},
      SelectionMergeAction::MergeEffects=>{let(reads,writes,cross)=v.yes_effects.take().unwrap();v.builder.reads.extend(reads);v.builder.writes.extend(writes);v.builder.cross_access.extend(cross);},
      SelectionMergeAction::YesPath=>v.builder.path=v.yes_path.take().unwrap(),
      SelectionMergeAction::NoPath=>v.builder.path=v.no_path.take().unwrap(),
      SelectionMergeAction::EitherPath=>v.builder.path=bounds::Clause::either(v.yes_path.as_ref().unwrap(),v.no_path.as_ref().unwrap()),
      SelectionMergeAction::ImpossiblePath=>v.builder.path=bounds::Clause::impossible(),
      SelectionMergeAction::SelectExits=>v.builder.return_context.as_mut().unwrap().select_exits(v.first_exit,v.yes_exit,side!=0),
      SelectionMergeAction::YesFlow=>v.builder.flow=v.yes_flow,
      SelectionMergeAction::NoFlow=>v.builder.flow=v.no_flow,
      SelectionMergeAction::UnionFlow=>v.builder.flow=v.yes_flow.union(v.no_flow),
      SelectionMergeAction::RestoreInit=>v.builder.initialized=v.selected_init.take().unwrap(),
      SelectionMergeAction::NoEnvironment=>v.builder.env=v.no_env.take().unwrap(),
      SelectionMergeAction::JoinEnvironment=>{let when=owned_presence::Presence::input(v.condition);v.builder.join_environment_selected(v.no_env.take().unwrap(),&when,&when.condition());},
      SelectionMergeAction::Control=>v.builder.control_uniform=side!=0,
      SelectionMergeAction::PrepareOwners=>v.presences=[Some(owned_presence::Presence::input(v.condition)),Some(owned_presence::Presence::input(v.condition).not())],
      SelectionMergeAction::BeginOwners=>{v.owner_entries=Some(v.owners[side as usize].take().unwrap().into_iter());v.present=v.presences[side as usize].take();},
      SelectionMergeAction::HoldOwner=>{
       let mut binding=v.owner.take().unwrap();let present=v.present.as_ref().unwrap();
       match &mut binding {Binding::OwnedValue(value)=>value.restrict_owned(present),Binding::ApplicationData(data)=>data.ownership=data.ownership.restricted(present),_=>{},}
       v.builder.hold_binding(binding);
      },
      SelectionMergeAction::EndOwners=>{v.owners[side as usize].take();v.presences[side as usize].take();v.owner_entries=None;v.present=None;},
     }
    }

    #[repr(C)]
    #[derive(Clone,Copy)]
    struct SelectionCursor {phase:u32}
    #[repr(C)]
    #[derive(Clone,Copy)]
    struct SelectionFacts {continuing:u32,present:u32,other:u32,outer:u32,condition:u32}
    #[repr(u32)]
    enum SelectionNeed {Prepare,Modified,EnterYes,Yes,Missing,EnterNo,No,Same,Finish}
    #[repr(C)]
    struct SelectionStep {cursor:SelectionCursor,need:SelectionNeed,uniform:u32}
    unsafe extern "C" {
     #[link_name="bootstrap.function_body::selection_step"] fn selection_step(cursor:SelectionCursor,facts:SelectionFacts)->SelectionStep;
    }
    struct SelectionEntry {
     prefix:usize,outer_regions:SelectionRegions,environment:BTreeMap<String,Binding>,original:BTreeSet<String>,
     path:bounds::Clause,initialized:BTreeSet<Position>,effects:SelectionEffects,
    }
    struct SelectionFirst {
     prefix:usize,outer_regions:SelectionRegions,original:BTreeSet<String>,yes_flow:Flow,yes_env:BTreeMap<String,Binding>,yes_path:bounds::Clause,
     yes_init:BTreeSet<Position>,yes_effects:SelectionEffects,yes:Vec<Inst>,yes_regions:SelectionRegions,first_exit:usize,yes_exit:usize,
     a_result:Option<returns::Returned>,yes_owners:Vec<Binding>,
    }

    #[repr(C)]
    #[derive(Clone,Copy)]
    struct OwnerName {data:*const u8,length:usize}
    #[repr(C)]
    struct OwnerBinding {
        may_own: u32,
        reference: u32,
    }

    #[repr(C)]
    struct OwnerScanHost {
        context: *mut c_void,
        next_binding: unsafe extern "C" fn(*mut c_void) -> OwnerName,
        original: unsafe extern "C" fn(*mut c_void) -> u32,
        describe: unsafe extern "C" fn(*mut c_void) -> OwnerBinding,
    }

    #[repr(u32)]
    enum OwnerSource {
        End,
        Different,
        Overlap,
    }

    #[repr(C)]
    struct OwnerEvidenceHost {
        context: *mut c_void,
        append_resource: unsafe extern "C" fn(*mut c_void) -> u32,
        restrict: unsafe extern "C" fn(*mut c_void) -> u32,
        next_source: unsafe extern "C" fn(*mut c_void) -> OwnerSource,
    }

    #[repr(C)]
    struct OwnerNamesHost<'a, 'w> {
        context: *mut OwnerMoves<'a, 'w>,
        name: unsafe extern "C" fn(*const OwnerMoves<'a, 'w>, usize) -> OwnerName,
        exchange: unsafe extern "C" fn(*mut OwnerMoves<'a, 'w>, usize, usize),
        take: unsafe extern "C" fn(*mut OwnerMoves<'a, 'w>, usize),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.function_body::next_owner_candidate"]
        fn next_owner_candidate(host: OwnerScanHost);
        #[link_name = "bootstrap.function_body::retain_owner"]
        fn retain_owner(host: OwnerEvidenceHost) -> u32;
        #[link_name = "bootstrap.function_body::move_owners"]
        fn move_owners(count: usize, host: OwnerNamesHost<'_, '_>);
    }

    struct OwnerScan<'a> {
        bindings: std::collections::btree_map::Iter<'a, String, Binding>,
        original: &'a BTreeSet<String>,
        current: Option<(&'a String, &'a Binding)>,
    }

    impl<'a> OwnerScan<'a> {
        fn next_candidate(&mut self) -> Option<(&'a String, &'a Binding)> {
            unsafe {
                next_owner_candidate(OwnerScanHost {
                    context: ptr::from_mut(self).cast(),
                    next_binding: next_owner_binding,
                    original: original_owner_binding,
                    describe: describe_owner_binding,
                });
            }
            self.current
        }
    }

    unsafe extern "C" fn next_owner_binding(context: *mut c_void) -> OwnerName {
        let scan = unsafe { &mut *context.cast::<OwnerScan<'_>>() };
        scan.current = scan.bindings.next();
        match scan.current {
            Some((name, _)) => OwnerName { data: name.as_ptr(), length: name.len() },
            None => OwnerName { data: ptr::null(), length: 0 },
        }
    }

    unsafe extern "C" fn original_owner_binding(context: *mut c_void) -> u32 {
        let scan = unsafe { &*context.cast::<OwnerScan<'_>>() };
        let (name, _) = scan.current.unwrap();
        u32::from(scan.original.contains(name))
    }

    unsafe extern "C" fn describe_owner_binding(context: *mut c_void) -> OwnerBinding {
        let scan = unsafe { &*context.cast::<OwnerScan<'_>>() };
        let (_, binding) = scan.current.unwrap();
        match binding {
            Binding::OwnedValue(value) => {
                let may_own = value.ownership.may_own();
                OwnerBinding {
                    may_own: u32::from(may_own),
                    reference: u32::from(may_own && matches!(value.place(), Some(Place::Reference { .. }))),
                }
            }
            Binding::ApplicationData(data) => OwnerBinding {
                may_own: u32::from(data.ownership.may_own()),
                reference: 0,
            },
            _ => OwnerBinding { may_own: 0, reference: 0 },
        }
    }

    struct OwnerEvidence<'a, 'w, I> {
        builder: &'a Builder<'w>,
        borrow: &'a view::Borrow,
        references: view::Borrow,
        resources: std::vec::IntoIter<&'a application::Data>,
        sources: I,
    }

    impl<'source, I: Iterator<Item = (&'source view::Source, bounds::Clause)>> OwnerEvidence<'_, '_, I> {
        fn retains_owner(&mut self) -> bool {
            unsafe {
                retain_owner(OwnerEvidenceHost {
                    context: ptr::from_mut(self).cast(),
                    append_resource: append_owner_resource::<I>,
                    restrict: restrict_owner_references::<I>,
                    next_source: next_owner_source::<I>,
                }) != 0
            }
        }
    }

    unsafe extern "C" fn append_owner_resource<I>(context: *mut c_void) -> u32 {
        let evidence = unsafe { &mut *context.cast::<OwnerEvidence<'_, '_, I>>() };
        let Some(resource) = evidence.resources.next() else { return 0 };
        evidence.references.union(&evidence.builder.owned_resource_borrow(resource).owners());
        1
    }

    unsafe extern "C" fn restrict_owner_references<I>(context: *mut c_void) -> u32 {
        let evidence = unsafe { &mut *context.cast::<OwnerEvidence<'_, '_, I>>() };
        evidence.references = evidence.references.restricted(&evidence.builder.path);
        u32::from(evidence.borrow.pending() || evidence.references.pending())
    }

    unsafe extern "C" fn next_owner_source<'source, I: Iterator<Item = (&'source view::Source, bounds::Clause)>>(
        context: *mut c_void,
    ) -> OwnerSource {
        let evidence = unsafe { &mut *context.cast::<OwnerEvidence<'_, '_, I>>() };
        match evidence.sources.next() {
            Some((source, when)) if evidence.references.overlaps_source(source, &when) => OwnerSource::Overlap,
            Some(_) => OwnerSource::Different,
            None => OwnerSource::End,
        }
    }

    struct OwnerMoves<'a, 'w> {
        builder: &'a mut Builder<'w>,
        names: Vec<String>,
        owners: Vec<Binding>,
    }

    unsafe extern "C" fn owner_name(context: *const OwnerMoves<'_, '_>, index: usize) -> OwnerName {
        let name = &unsafe { &*context }.names[index];
        OwnerName { data: name.as_ptr(), length: name.len() }
    }

    unsafe extern "C" fn exchange_owner_names(context: *mut OwnerMoves<'_, '_>, a: usize, b: usize) {
        unsafe { &mut *context }.names.swap(a, b);
    }

    unsafe extern "C" fn take_owner_move(context: *mut OwnerMoves<'_, '_>, index: usize) {
        let moves = unsafe { &mut *context };
        let name = std::mem::take(&mut moves.names[index]);
        moves.owners.push(moves.builder.env.remove(&name).unwrap());
    }
}
pub(crate) use application::compile_application;
mod tile {
    //! B controls tile syntax and progression; the original owners retain types, proofs and IR.
    use super::*;
    use std::{ffi::c_void, mem::{MaybeUninit, offset_of}};
    use crate::ir::dataflow::Span as IrSpan;
    use crate::syntax::wire::{SignatureNode,StorageView,Slice,Text,ExprNode};
    type Address = *mut c_void;
    #[derive(Clone,Copy,Default)]#[repr(C)]struct TileCursor {index:u64,phase:u32}
    #[derive(Clone,Copy,Default)]#[repr(C)]struct TileInputFacts {name_exists:u32,access:u32,views:u32,nonempty:u32,source_known:u32,source_size:u32,domain_known:u32,domain_size:u32,found:u32}
    #[allow(dead_code)]#[repr(u32)]enum TileInputNeed {Name,Width,Field,Capacity,ElementDomain,Find,Push,Bind,Complete,BadSyntax,Duplicate,BadType,BadCapacity}
    #[repr(C)]struct TileInputStep {cursor:TileCursor,need:TileInputNeed,name:Text,field:u64,width:u64}
    #[repr(C)]struct TileCandidate {binding:u64,word:u32,input:u32}
    #[derive(Clone,Copy,Default)]#[repr(C)]struct TileRange {present:u32,fixed:u32,width:u32}
    #[derive(Clone,Copy)]#[repr(C)]struct TileWidthFacts {first:TileRange,constant:u32,scalar:u32,width:u32}
    #[allow(dead_code)]#[repr(u32)]enum TileWidthNeed {Read,Complete,ConstantError,WidthError}
    #[repr(C)]struct TileWidthStep {cursor:SourceValueCursor,need:TileWidthNeed}
    #[derive(Clone,Copy,Default)]#[repr(C)]struct TilePublishFacts {arguments:u64,annotated:u32,root:u32,cooperative:u32,has_tile:u32,present:u32,views:u32,nonempty:u32,atomic:u32}
    #[allow(dead_code)]#[repr(u32)]enum TilePublishNeed {FixedWidth,InheritedWidth,Value,Publish,Bind,Complete,BadRoot,BadFixed,MissingWidth,BadValue}
    #[repr(C)]struct TilePublishStep {cursor:SourceValueCursor,need:TilePublishNeed,access:Access}
    #[derive(Clone,Copy,Default)]#[repr(C)]struct TileCollectiveFacts {arguments:u64,root:u32,atomic:u32,input:u32,numeric:u32,integer:u32,sum:u32,proof:u32}
    #[allow(dead_code)]#[repr(u32)]enum TileCollectiveNeed {View,Read,Type,CommonProof,SumProof,Publish,BadRoot,BadAtomic,BadType}
    #[repr(C)]struct TileCollectiveStep {cursor:SourceValueCursor,need:TileCollectiveNeed}
    #[repr(C)]struct TileProjectionHost {root:unsafe extern "C" fn(Address,u64,Text)->u32,member:unsafe extern "C" fn(Address,u64,Text)->u32,invalid:unsafe extern "C" fn(Address,u64)->u32}
    #[derive(Clone,Copy,Default)]#[repr(C)]struct TileLowerFacts {present:u32,actual:u32,fixed:u32}
    #[allow(dead_code)]#[repr(u32)]enum TileLowerNeed {Next,Publish,Complete,Invalid}
    #[repr(C)]struct TileLowerStep {cursor:SourceValueCursor,need:TileLowerNeed}
    #[repr(C)]struct TileLanePlan {maximum:u32,mark:u32,width:u32}
    #[derive(Clone,Copy,Default)]#[repr(C)]struct TilePlaceFacts {present:u32,bounded:u32,fixed:u32,prefix:u32,known:u32}
    #[allow(dead_code)]#[repr(u32)]enum TilePlaceNeed {Type,Range,Count,Minimum,Bound,Publish,Complete,Invalid}
    #[repr(C)]struct TilePlaceStep {cursor:SourceValueCursor,need:TilePlaceNeed}
    unsafe extern "C" {
     #[link_name="bootstrap.function_body::tile_input_step"]fn tile_input_step(cursor:TileCursor,source:StorageView,body:Slice,facts:TileInputFacts)->TileInputStep;
     #[link_name="bootstrap.function_body::tile_find_input"]fn tile_find_input(count:u64,binding:u64,word:u32,context:Address,candidate:unsafe extern "C" fn(Address,u64)->TileCandidate,same:unsafe extern "C" fn(Address,u64)->u32)->u64;
     #[link_name="bootstrap.function_body::tile_width_step"]fn tile_width_step(cursor:SourceValueCursor,facts:TileWidthFacts)->TileWidthStep;
     #[link_name="bootstrap.function_body::tile_publish_step"]fn tile_publish_step(cursor:SourceValueCursor,facts:TilePublishFacts)->TilePublishStep;
     #[link_name="bootstrap.function_body::tile_collective_step"]fn tile_collective_step(operation:CollectiveOperator,cursor:SourceValueCursor,facts:TileCollectiveFacts)->TileCollectiveStep;
     #[link_name="bootstrap.function_body::tile_project"]fn tile_project(source:SignatureNode,context:Address,host:TileProjectionHost)->u32;
     #[link_name="bootstrap.function_body::tile_root"]fn tile_root(function:u32,cooperative:u32,root:u64,depth:u64)->u32;
     #[link_name="bootstrap.function_body::tile_barrier_allowed"]fn tile_barrier_allowed(arguments:u64,root:u32,tiles:u64)->u32;
     #[link_name="bootstrap.function_body::tile_lower_step"]fn tile_lower_step(cursor:SourceValueCursor,facts:TileLowerFacts)->TileLowerStep;
     #[link_name="bootstrap.function_body::tile_width_bound"]fn tile_width_bound(range:TileRange)->u32;
     #[link_name="bootstrap.function_body::tile_lane_plan"]fn tile_lane_plan(range:TileRange)->TileLanePlan;
     #[link_name="bootstrap.function_body::tile_index_minimum"]fn tile_index_minimum(width:u32,count:u32)->u32;
     #[link_name="bootstrap.function_body::tile_place_step"]fn tile_place_step(cursor:SourceValueCursor,facts:TilePlaceFacts)->TilePlaceStep;
    }
    fn width_range(width:Option<TileWidth>)->TileRange {
     match width {Some(TileWidth::Fixed(width))=>TileRange{present:1,fixed:1,width},Some(TileWidth::Parameter)=>TileRange{present:1,..Default::default()},None=>TileRange::default()}
    }
    struct TileSearch<'a> {tiles:&'a [CheckedTile],ty:&'a Ty}
    unsafe extern "C" fn tile_candidate(context:Address,index:u64)->TileCandidate {
     let context=unsafe{&*context.cast::<TileSearch<'_>>()};
     match &context.tiles[index as usize].source {TileOrigin::Input{binding,word,..}=>TileCandidate{binding:*binding as u64,word:*word,input:1},_=>TileCandidate{binding:0,word:0,input:0}}
    }
    unsafe extern "C" fn tile_same_type(context:Address,index:u64)->u32 {let context=unsafe{&*context.cast::<TileSearch<'_>>()};u32::from(context.tiles[index as usize].ty()==context.ty)}
    #[repr(C)]
    struct TileInstruction {
        emitter: NativeEmitter,
        pairs: IrSpan,
        word_offset: usize,
        register_offset: usize,
        owner: *mut Vec<(u32, Reg)>,
        take_pairs: unsafe extern "C" fn(*mut Vec<(u32, Reg)>, *mut Vec<(u32, Reg)>, usize),
    }

    impl TileInstruction {
        fn new(emitter: NativeEmitter, pairs: &mut Vec<(u32, Reg)>) -> Self {
            Self {
                emitter,
                pairs: IrSpan::mutable(pairs.spare_capacity_mut()),
                word_offset: offset_of!((u32, Reg), 0),
                register_offset: offset_of!((u32, Reg), 1),
                owner: pairs,
                take_pairs: take_tile_pairs,
            }
        }
    }

    unsafe extern "C" fn take_tile_pairs(source: *mut Vec<(u32, Reg)>, output: *mut Vec<(u32, Reg)>, count: usize) {
        let source = unsafe { &mut *source };
        unsafe {
            source.set_len(count);
            output.write(std::mem::take(source));
        }
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ir_tiles::write_tile_words"]
        fn write_tile_words(fields: IrSpan, projection: IrSpan, output: *mut u32);
        #[link_name = "bootstrap.ir_tiles::emit_tile_publication"]
        fn emit_tile_publication(tile: usize, fields: IrSpan, registers: IrSpan, host: TileInstruction);
        #[link_name = "bootstrap.ir_tiles::emit_tile_collective"]
        fn emit_tile_collective(tile: usize, operation: TileOp, scalars: IrSpan, fields: IrSpan,
            registers: *mut Reg, host: TileInstruction);
        #[link_name = "bootstrap.ir_tiles::emit_tile_length"]
        fn emit_tile_length(emitter: NativeEmitter) -> Reg;
        #[link_name = "bootstrap.ir_tiles::emit_tile_lane"]
        fn emit_tile_lane(emitter: NativeEmitter) -> Reg;
        #[link_name = "bootstrap.ir_tiles::emit_tile_barrier"]
        fn emit_tile_barrier(emitter: NativeEmitter);
    }

    fn tile_words(fields: IrSpan, projection: IrSpan, count: usize) -> Vec<u32> {
        let mut words = Vec::with_capacity(count);
        unsafe {
            write_tile_words(fields, projection, words.as_mut_ptr());
            words.set_len(count);
        }
        words
    }

    struct TileProjection<'a,'w> {builder:&'a Builder<'w>,expression:&'a Expr,value:Option<Result<TileView>>}
    unsafe extern "C" fn tile_projection_invalid(context:Address,offset:u64)->u32 {
     let context=unsafe{&mut *context.cast::<TileProjection<'_, '_>>()};let expression=context.expression.child::<ExprNode>(offset);
     context.value=Some(context.builder.fail(expression.span(),"B206","需要输入／发布的 tile 或其字段借用"));0
    }
    unsafe extern "C" fn tile_projection_root(context:Address,offset:u64,name:Text)->u32 {
     let projection=unsafe{&mut *context.cast::<TileProjection<'_, '_>>()};
     match projection.builder.env.get(projection.expression.source_view().text(name)) {
      Some(Binding::Tile(view))=>{projection.value=Some(Ok(view.clone()));1},
      _=>unsafe{tile_projection_invalid(context,offset)},
     }
    }
    unsafe extern "C" fn tile_projection_member(context:Address,offset:u64,field:Text)->u32 {
     let context=unsafe{&mut *context.cast::<TileProjection<'_, '_>>()};
     let view=context.value.take().unwrap().unwrap();let expression=context.expression.child::<ExprNode>(offset);
     let result=member_type(&view.ty,context.expression.source_view().text(field),context.builder.scope.source(),expression.span()).map(|(ty,indices)| {
      let words = tile_words(IrSpan::slice(&view.words), IrSpan::slice(&indices), indices.len());
      TileView{tile:view.tile,ty,words,length:view.length}
     });
     let present=u32::from(result.is_ok());context.value=Some(result);present
    }
    impl Builder<'_> {
     pub(super) async fn tile_inputs(&mut self,body:&Block)->Result<usize> {
      let source=body.source_view();let mut cursor=TileCursor::default();let mut facts=TileInputFacts::default();
      let mut syntax:Option<TileInputStep>=None;let mut field=None;let mut width=0;let mut tile=0;
      loop {
       let step=unsafe{tile_input_step(cursor,source.storage(),body.source_slice(),facts)};cursor=step.cursor;
       match step.need {
        TileInputNeed::Name=>{facts.name_exists=u32::from(self.env.contains_key(source.text(step.name)));syntax=Some(step);},
        TileInputNeed::Width=>{let expr=source.node::<ExprNode>(syntax.as_ref().unwrap().width);width=unsafe{self.world.call(self.tile_width(&expr)).await}?;},
        TileInputNeed::Field=>{let expr=source.node::<ExprNode>(syntax.as_ref().unwrap().field);let value=self.dataset_field(&expr)?;facts.access=self.view_access[&value.0] as u32;facts.views=u32::from(value.2.contains_views());facts.nonempty=u32::from(!value.2.components.is_empty());field=Some(value);},
        TileInputNeed::Capacity=>{let size=self.program.buffers[field.as_ref().unwrap().0].count;let domain=self.program.buffers[self.domain].count;facts.source_known=u32::from(size.is_some());facts.source_size=size.unwrap_or(0);facts.domain_known=u32::from(domain.is_some());facts.domain_size=domain.unwrap_or(0);},
        TileInputNeed::ElementDomain=>{self.element_domains.insert(field.as_ref().unwrap().0);},
        TileInputNeed::Find=>{let (binding,word,ty)=field.as_ref().unwrap();let mut context=TileSearch{tiles:&self.tiles,ty};tile=unsafe{tile_find_input(self.tiles.len() as u64,*binding as u64,*word,(&mut context as *mut TileSearch<'_>).cast(),tile_candidate,tile_same_type)} as usize;facts.found=u32::from(tile!=self.tiles.len());},
        TileInputNeed::Push=>{let (binding,word,ty)=field.take().unwrap();self.tiles.push(CheckedTile{source:TileOrigin::Input{binding,word,ty},width:TileWidth::Fixed(width),access:Access::Value});},
        TileInputNeed::Bind=>{self.bind_tile(source.text(syntax.as_ref().unwrap().name),tile);},
        TileInputNeed::Complete=>return Ok(cursor.index as usize),
        TileInputNeed::BadSyntax=>return self.fail(body.at(cursor.index as usize).span(),"B198","使用 let name = tile_input(dataset 或字段, 正整数宽度)"),
        TileInputNeed::Duplicate=>return self.fail(body.at(cursor.index as usize).span(),"B125","tile 输入名称不能覆盖现有绑定"),
        TileInputNeed::BadType=>return self.fail(source.node::<ExprNode>(syntax.as_ref().unwrap().field).span(),"B200","tile 输入需要普通可读值，不能捕获 write／atomic 数据或资源 view"),
        TileInputNeed::BadCapacity=>return self.fail(source.node::<ExprNode>(syntax.as_ref().unwrap().field).span(),"B200","tile 源容量不能小于阶段域容量"),
       }
      }
     }
     pub(super) async fn tile_publish(&mut self,annotated:bool,name:&str,args:&Expressions,span:Span,atomic:bool)->Result<()> {
      let mut cursor=SourceValueCursor{phase:0};let mut facts=TilePublishFacts{arguments:args.len() as u64,annotated:u32::from(annotated),root:u32::from(self.is_cooperative_root()),cooperative:u32::from(self.cooperative_root.is_some()),has_tile:u32::from(!self.tiles.is_empty()),atomic:u32::from(atomic),..Default::default()};
      let mut width=None;let mut value=None;let mut tile=0;
      loop {
       let step=unsafe{tile_publish_step(cursor,facts)};cursor=step.cursor;
       match step.need {
        TilePublishNeed::FixedWidth=>{width=Some(TileWidth::Fixed(unsafe{self.world.call(self.tile_width(&args.at(1))).await}?));},
        TilePublishNeed::InheritedWidth=>{width=Some(self.tiles.first().unwrap().width);},
        TilePublishNeed::Value=>{value=unsafe{self.world.call(self.expr(&args.at(0))).await}?;facts.present=u32::from(value.is_some());if let Some(value)=&value{facts.views=u32::from(value.ty.contains_views());facts.nonempty=u32::from(!value.ty.components.is_empty());}},
        TilePublishNeed::Publish=>{
         let mut value=value.take().unwrap();value.proof.under_path(&value.ty,&self.path);tile=self.tiles.len();
         let mut raw = MaybeUninit::uninit();
         let mut pairs = Vec::with_capacity(value.ty.components.len());
         let host = TileInstruction::new(NativeEmitter::new(self, raw.as_mut_ptr()), &mut pairs);
         unsafe { emit_tile_publication(tile, IrSpan::field(&value.ty.components, |part| &part.1),
            IrSpan::slice(&value.regs), host) };
         self.tiles.push(CheckedTile{source:TileOrigin::Published(value),width:width.take().unwrap(),access:step.access});
        },
        TilePublishNeed::Bind=>self.bind_tile(name,tile),
        TilePublishNeed::Complete=>return Ok(()),
        TilePublishNeed::BadRoot=>return self.fail(span,"B203","使用协作根块的 let name = tile_publish／tile_atomic(值[, 正整数宽度])"),
        TilePublishNeed::BadFixed=>return self.fail(span,"B209","cooperative 函数继承借用块范围，发布不能指定固定宽度"),
        TilePublishNeed::MissingWidth=>return self.fail(span,"B209","省略发布宽度需要既有 tile 范围"),
        TilePublishNeed::BadValue=>return self.fail(args.at(0).span(),"B204","tile 发布需要普通值，不能发布资源 view 或能力句柄"),
       }
      }
     }
     async fn tile_width(&mut self,expr:&Expr)->Result<u32> {
      let result=unsafe{self.world.call(self.expr(expr)).await}?;let value=self.value_result(result,expr.span())?;
      let mut cursor=SourceValueCursor{phase:0};let mut facts=TileWidthFacts{first:width_range(self.tiles.first().map(|tile|tile.width)),constant:u32::from(value.constant.is_some()),scalar:u32::from(value.ty==Ty::scalar(Scalar::U32)),width:0};
      loop {let step=unsafe{tile_width_step(cursor,facts)};cursor=step.cursor;match step.need {
       TileWidthNeed::Read=>{facts.width=value.constant.as_ref().unwrap()[0] as u32;},
       TileWidthNeed::Complete=>return Ok(facts.width),
       TileWidthNeed::ConstantError=>return self.fail(expr.span(),"B199","tile 宽度需要编译期正 u32 值"),
       TileWidthNeed::WidthError=>return self.fail(expr.span(),"B199","一个阶段的 tile 必须使用相同的非零 u32 宽度"),
      }}
     }
     pub(super) fn tile_collective(&mut self,op:TileOp,args:&Expressions,span:Span)->Result<Value> {
      let mut cursor=SourceValueCursor{phase:0};let mut facts=TileCollectiveFacts{arguments:args.len() as u64,root:u32::from(self.is_cooperative_root()),sum:u32::from(op==TileOp::ReduceSum),..Default::default()};
      let mut view:Option<TileView>=None;let mut binding=None;let mut input=None;let mut proof=bounds::Proof::default();
      loop {let step=unsafe{tile_collective_step(op.operator(),cursor,facts)};cursor=step.cursor;match step.need {
       TileCollectiveNeed::View=>{let value=self.tile_view(&args.at(0))?;facts.atomic=u32::from(self.tiles[value.tile].access==Access::Atomic);binding=match &self.tiles[value.tile].source{TileOrigin::Input{binding,..}=>Some(*binding),_=>None};facts.input=u32::from(binding.is_some());view=Some(value);},
       TileCollectiveNeed::Read=>{self.reads.insert(binding.unwrap());self.cross_access.insert(binding.unwrap());},
       TileCollectiveNeed::Type=>{let ty=&view.as_ref().unwrap().ty;let numeric=ty.is_numeric();facts.numeric=u32::from(numeric);facts.integer=u32::from(numeric&&ty.components[0].0.is_integer());},
       TileCollectiveNeed::CommonProof=>{let view=view.as_ref().unwrap();input=self.common_tile_proof(view.tile,&view.words);facts.proof=u32::from(input.is_some());},
       TileCollectiveNeed::SumProof=>{let view=view.as_ref().unwrap();proof=self.tile_sum(view.tile,&view.words,&input.take().unwrap(),&view.ty,&view.length);},
       TileCollectiveNeed::Publish=>{
        let view = view.take().unwrap();
        let count = view.words.len();
        let mut raw = MaybeUninit::uninit();
        let mut pairs = Vec::with_capacity(count);
        let mut regs = Vec::with_capacity(count);
        let host = TileInstruction::new(NativeEmitter::new(self, raw.as_mut_ptr()), &mut pairs);
        unsafe {
            emit_tile_collective(view.tile, op, IrSpan::field(&view.ty.components, |part| &part.0),
                IrSpan::slice(&view.words), regs.as_mut_ptr(), host);
            regs.set_len(count);
        }
        return Ok(Value{proof,literal:false,ty:view.ty,regs,uniform:false,constant:None});
       },
       TileCollectiveNeed::BadRoot=>return self.fail(span,"B205","tile 集合运算需要协作根块的 let／值类型声明及一个 tile 参数"),
       TileCollectiveNeed::BadAtomic=>return self.fail(args.at(0).span(),"B214","atomic tile 需要先显式原子读取并发布不可变值，再参与集合运算"),
       TileCollectiveNeed::BadType=>return self.fail(args.at(0).span(),"B206","tile 集合运算需要数值标量／向量或其字段，按位操作只接受整数；不接受 bool、记录或资源"),
      }}
     }
     pub(super) fn tile_view(&self,expr:&Expr)->Result<TileView> {
      let mut context=TileProjection{builder:self,expression:expr,value:None};
      unsafe{tile_project(expr.signature_node(),(&mut context as *mut TileProjection<'_, '_>).cast(),TileProjectionHost{root:tile_projection_root,member:tile_projection_member,invalid:tile_projection_invalid})};
      context.value.unwrap()
     }
     pub(super) fn bind_tile(&mut self,name:&str,tile:usize) {
      let ty=self.tiles[tile].ty().clone();
      let words = tile_words(IrSpan::field(&ty.components, |part| &part.1), IrSpan::EMPTY, ty.components.len());
      let length=bounds::Proof::unsigned(1,self.tile_width_bound()).with_domains(Domains::from([IndexDomain::TileLength])).with_identity(ValueIdentity::TileLength);
      self.env.insert(name.into(),Binding::Tile(TileView{tile,ty,words,length}));
     }
     pub(super) fn is_cooperative_root(&self)->bool {unsafe{tile_root(u32::from(self.in_function),u32::from(self.cooperative_root.is_some()),self.cooperative_root.unwrap_or(0) as u64,self.block_depth as u64)!=0}}
     pub(super) fn tile_barrier(&mut self,args:&Expressions,span:Span)->Result<()> {
      if unsafe{tile_barrier_allowed(args.len() as u64,u32::from(self.is_cooperative_root()),self.tiles.len() as u64)}==0{return self.fail(span,"B219","tile_barrier() 需要既有 tile 范围，只能位于 parallel／cooperative 根块");}
      let mut raw = MaybeUninit::uninit();
      unsafe { emit_tile_barrier(NativeEmitter::new(self, raw.as_mut_ptr())) };
      Ok(())
     }
     pub(super) fn lower_tiles(&mut self,span:Span)->Result<Vec<Tile>> {
      let mut source=std::mem::take(&mut self.tiles).into_iter();let mut cursor=SourceValueCursor{phase:0};let mut facts=TileLowerFacts::default();let mut value=None;let mut width=None;let mut output=Vec::new();
      loop {let step=unsafe{tile_lower_step(cursor,facts)};cursor=step.cursor;match step.need {
       TileLowerNeed::Next=>{
        let next=source.next();facts.present=u32::from(next.is_some());
        if let Some(tile)=next {
         value=match tile.source{TileOrigin::Input{binding,word,ty}=>Some((TileSource::Input{binding,word},ty)),TileOrigin::Published(value)=>Some((TileSource::Published,value.ty)),TileOrigin::Parameter(_)=>None};
         width=match tile.width{TileWidth::Fixed(width)=>Some(width),TileWidth::Parameter=>None};facts.actual=u32::from(value.is_some());facts.fixed=u32::from(width.is_some());
        }
       },
       TileLowerNeed::Publish=>{let (source,ty)=value.take().unwrap();output.push(Tile{source,ty,width:width.take().unwrap()});},
       TileLowerNeed::Complete=>return Ok(output),
       TileLowerNeed::Invalid=>return self.fail(span,"B207","program 的 tile 必须具有实际来源与具体逻辑块宽度"),
      }}
     }
     pub(super) fn tile_length(&mut self,length:bounds::Proof)->Value {
      let mut raw = MaybeUninit::uninit();
      let r = unsafe { emit_tile_length(NativeEmitter::new(self, raw.as_mut_ptr())) };
      Value{proof:length,literal:false,ty:Ty::scalar(Scalar::U32),regs:vec![r],uniform:false,constant:None}
     }
     pub(super) fn tile_lane(&mut self)->Value {
      let mut raw = MaybeUninit::uninit();
      let r = unsafe { emit_tile_lane(NativeEmitter::new(self, raw.as_mut_ptr())) };
      let plan=unsafe{tile_lane_plan(width_range(self.tiles.first().map(|tile|tile.width)))};
      let mut proof=bounds::Proof::unsigned(0,plan.maximum).with_domains(Domains::from([IndexDomain::Tile]));
      if plan.mark!=0{proof.mark_domain(0,IndexDomain::Computed(bounds::IntegerExpression::Binary(bounds::IntegerOperation::Remainder,Scalar::U32,bounds::Operand::Value(ValueIdentity::Register(self.global_index)),bounds::Operand::Constant(Scalar::U32,Bits::from(plan.width)))));}
      let value=Value{proof,literal:false,ty:Ty::scalar(Scalar::U32),regs:vec![r],uniform:false,constant:None};self.observe_bounds(&value);value
     }
     fn tile_width_bound(&self)->u32 {unsafe{tile_width_bound(width_range(self.tiles.first().map(|tile|tile.width)))}}
     pub(super) fn tile_index_proof(&self)->bounds::Proof {let plan=unsafe{tile_lane_plan(width_range(self.tiles.first().map(|tile|tile.width)))};bounds::Proof::unsigned(0,plan.maximum)}
     pub(super) async fn tile_place(&mut self,view:TileView,index:&Expr)->Result<Option<Place>> {
      let value=unsafe{self.world.call(self.expr(index)).await}?;let mut cursor=SourceValueCursor{phase:0};let mut range=TileRange::default();let mut count=None;let mut minimum=1;let mut facts=TilePlaceFacts{present:u32::from(value.is_some()),..Default::default()};
      loop {let step=unsafe{tile_place_step(cursor,facts)};cursor=step.cursor;match step.need {
       TilePlaceNeed::Type=>self.require_same(&Ty::scalar(Scalar::U32),&value.as_ref().unwrap().ty,index.span())?,
       TilePlaceNeed::Range=>{range=width_range(Some(self.tiles[view.tile].width));facts.fixed=range.fixed;facts.prefix=u32::from(self.prefix.is_some());},
       TilePlaceNeed::Count=>{count=self.program.buffers[self.domain].count;facts.known=u32::from(count.is_some());},
       TilePlaceNeed::Minimum=>{minimum=unsafe{tile_index_minimum(range.width,count.unwrap())};},
       TilePlaceNeed::Bound=>{facts.bounded=u32::from(self.index_in(value.as_ref().unwrap(),IndexDomain::Tile,minimum,None));},
       TilePlaceNeed::Publish=>return Ok(Some(Place::TileElement{ty:view.ty,tile:view.tile,index:value.unwrap().regs[0],words:view.words})),
       TilePlaceNeed::Complete=>return Ok(None),
       TilePlaceNeed::Invalid=>return self.fail(index.span(),"B201","tile 索引需要本块有界游标、lane、有效长度条件或在所有尾块内有效的常量"),
      }}
     }
    }
}
mod view;
mod view_liveness;
mod view_contracts;
use flow::{Flow, LoopContext};
use ownership::Position;
use std::{
    borrow::Cow,
    collections::{BTreeMap, BTreeSet},
    sync::Arc,
};

pub(crate) fn member_type(ty: &Ty, field: &str, source: &Source, span: Span) -> Result<(Ty, Vec<usize>)> {
    let mut indices = Vec::new();
    let selected = select_member(ty, field, source, span, Some(&mut indices))?;
    Ok((selected.into_owned(), indices))
}

pub(crate) fn member_type_only<'a>(
    ty: Cow<'a, Ty>, field: &str, source: &Source, span: Span,
) -> Result<Cow<'a, Ty>> {
    match ty {
        Cow::Borrowed(ty) => select_member(ty, field, source, span, None),
        Cow::Owned(ty) => select_member(&ty, field, source, span, None)
            .map(|selected| Cow::Owned(selected.into_owned())),
    }
}

fn select_member<'a>(
    ty: &'a Ty, field: &str, source: &Source, span: Span, indices: Option<&mut Vec<usize>>,
) -> Result<Cow<'a, Ty>> {
    use crate::ir::SourceMember;
    match crate::ir::source_member(ty, field) {
        SourceMember::Length => {
            if let Some(indices) = indices {
                indices.push(2);
            }
            Ok(Cow::Owned(Ty::scalar(Scalar::U32)))
        }
        SourceMember::Declared { ty: selected, offset } => {
            if let Some(indices) = indices {
                indices.extend(selected.components.iter().map(|(_, component)| {
                    ty.components.iter().position(|(_, position)| *position == offset + component).unwrap()
                }));
            }
            Ok(Cow::Borrowed(selected))
        }
        SourceMember::Swizzle { lanes, count } => {
            if let Some(indices) = indices {
                indices.extend(lanes[..count as usize].iter().map(|&lane| lane as usize));
            }
            Ok(Cow::Owned(Ty::vector(ty.components[0].0, count as usize)))
        }
        SourceMember::Issue(issue) => member_issue(issue, ty, field, source, span),
    }
}

fn member_issue<T>(issue: crate::ir::MemberIssue, ty: &Ty, field: &str, source: &Source, span: Span) -> Result<T> {
    use crate::ir::MemberIssue;
    match issue {
        MemberIssue::Variant => source.fail(span, "B269",
            "结果载荷通过 match 或 try 使用，不公开原始判别字／载荷字段"),
        MemberIssue::HiddenView => source.fail(span, "B185", "view 只公开只读 length，不公开设备地址分量"),
        MemberIssue::UnknownComponent => source.fail(span, "B139", format!("未知字段 {field}")),
        MemberIssue::ComponentBounds => source.fail(span, "B140", "向量分量越界"),
        MemberIssue::Missing => source.fail(span, "B141", format!("{} 没有字段 {field}", ty.name)),
    }
}

#[derive(Clone)]
enum Root {
    Data(usize, Access),
    Acceleration(usize),
    Texture(usize),
    Uniform(usize),
    Literal(Ty, Vec<Bits>, Option<Arc<GeneratedOrigin>>),
}
impl Root {
    fn reference_literal(self, reference: impl FnOnce() -> Option<Arc<SourceSite>>) -> Self {
        match self {
            Self::Literal(ty, bits, retained) => Self::Literal(ty, bits, Some(Arc::new(GeneratedOrigin {
                reason: GenerationReason::StageConstantReference,
                trigger: Some(GenerationAnchor::StageConstantReference { reference: reference(), retained }),
            }))),
            root => root,
        }
    }
}
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum TaskCompletionSource {
    Input(Reg),
    Returned(Reg,usize),
}

use crate::compiled_facts::{IndexDomain, ValueIdentity};
use bounds::domain_store::Domains;
type Value = crate::codec::contracts::results::Value<bounds::Proof>;
#[derive(Clone)]
enum Binding {
    DataReference(application::DataReference),
    ApplicationData(application::Data),
    OwnedValue(owned_values::OwnedValue),
    AtomicBorrow(Place),
    Owned(OwnedBinding),
    Value(Value),
    Data(DatasetView),
    Tile(TileView),
    ViewElement {
        view: Value,
        element: OwnedBinding,
    },
    Acceleration(usize),
    Texture(texture::TextureReference),
}
#[derive(Clone)]
struct OwnedBinding {
    place: Place,
    proof: bounds::Proof,
    uniform: bool,
    initialization: Option<Vec<Position>>,
}
#[derive(Clone)]
struct DatasetView {
    binding: usize,
    access: Access,
    whole: bool,
    projection: Vec<usize>,
    length: bounds::Proof,
}
#[derive(Clone)]
struct TileView {
    tile: usize,
    ty: Ty,
    words: Vec<u32>,
    length: bounds::Proof,
}
#[derive(Clone)]
enum CursorSource {
    ApplicationData(application::DataReference),
    Data(DatasetView),
    Tile(TileView),
    View(Value),
}
#[derive(Clone, Copy, PartialEq, Eq)]
enum TileWidth {
    Fixed(u32),
    Parameter,
}
#[derive(Clone)]
struct ForLoop {
    name: String,
    begin: Value,
    limit: Value,
    data: Option<CursorSource>,
    borrowed: Option<ValueIdentity>,
    slot: usize,
    initialization: Vec<(application::Data, Vec<u32>)>,
}
enum TileOrigin {
    Input { binding: usize, word: u32, ty: Ty },
    Published(Value),
    Parameter(Ty),
}
struct CheckedTile {
    source: TileOrigin,
    width: TileWidth,
    access: Access,
}
impl CheckedTile {
    fn ty(&self) -> &Ty {
        match &self.source {
            TileOrigin::Input { ty, .. } | TileOrigin::Parameter(ty) => ty,
            TileOrigin::Published(value) => &value.ty,
        }
    }
}
#[derive(Clone, Eq)]
enum ReferenceAddress {
    Contiguous([Reg; 2]),
    Components(BTreeMap<u32, [Reg; 2]>),
    External { address: [Reg; 2], identity: address::Identity },
    Borrowed { address: [Reg;2], identity: address::Identity, borrow:view::Borrow, layout:address::Layout },
}
impl ReferenceAddress {
    fn component(&self, word: u32) -> ([Reg; 2], u32) {
        match self {
            Self::Contiguous(address) | Self::External { address, .. } | Self::Borrowed { address, .. } => (*address, word),
            Self::Components(addresses) => (addresses[&word], 0),
        }
    }
}
#[derive(Clone, Copy, PartialEq, Eq)]
enum LocalRead { Value, Borrow }

#[derive(Clone, PartialEq, Eq)]
enum Place {
    Reference {
        ty: Ty,
        address: ReferenceAddress,
        scope: Option<usize>,
        words: Vec<u32>,
        access: Access,
    },
    ApplicationElement {
        ty: Ty,
        handle: Reg,
        identity: ValueIdentity,
        sources: Vec<ValueIdentity>,
        resource: view::Borrow,
        initialization: Option<(Position, ownership::ApplicationIndex)>,
        index: Reg,
        index_value: bounds::Operand,
        index_expression: Option<bounds::IntegerExpression>,
        parent: Option<Box<Place>>,
        element_layout: address::Layout,
        index_range: (u32, u32),
        stride: application::DataStride,
        words: Vec<u32>,
        access: Access,
    },
    // 独立函数检查的符号位置；program 内联直接借用调用方的实际 Place。
    AtomicParameter(Ty),
    ViewElement {
        ty: Ty,
        source: [ValueIdentity; 3],
        resource: view::Borrow,
        element_layout: address::Layout,
        address: [Reg; 2],
        index: Reg,
        stride: ElementStride,
        words: Vec<u32>,
    },
    TileElement {
        ty: Ty,
        tile: usize,
        index: Reg,
        words: Vec<u32>,
    },
    Local(Ty, Vec<usize>, std::ops::Range<usize>),
    ReadOnlyLocal(Ty, Vec<usize>, std::ops::Range<usize>, LocalRead),
    Indexed {
        ty: Ty,
        initialization: Vec<Position>,
        locations: Vec<Position>,
        base: Box<Place>,
        offset: Reg,
        words: Vec<u32>,
    },
    Element {
        ty: Ty,
        binding: usize,
        index: Reg,
        words: Vec<u32>,
        writable: bool,
    },
}

struct DomainCall {
    stage: usize,
    instance: crate::generics::Instance,
    arguments: Vec<Root>,
    write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
    prefix_guarantees: Vec<PrefixRelation>,
    prefix_requirements: Vec<PrefixRelation>,
    element_guarantees: Vec<ElementFact>,
    element_requirements: Vec<ElementFact>,
    source: Option<Arc<SourceSite>>,
}
struct RangeContext {
    output_scopes: usize,
    view_model: view_contracts::Function,
    residency: residency::Inputs,
}

struct ExpandedDomain {
    program: Program,
    tail_writes: BTreeMap<usize, BTreeSet<(u32, u32)>>,
    scopes: BTreeMap<usize, RangeContext>,
    calls: Vec<DomainCall>,
    outputs: Vec<crate::check::compiled_contract::domain::Output>,
    elements: prefix::ElementProofs,
}
pub(crate) async fn compile_program(
    world: &World,
    instance: &crate::generics::Instance,
    signature: Option<KernelSignature>,
) -> Result<Program> {
    let input = DomainInput::Declaration { instance, signature: None };
    let KernelSignature { parameters, bindings } = match signature {
        Some(signature) => signature,
        None => unsafe { world.call(kernel_signature(world, instance)).await }?
            .ok_or_else(|| invalid_kernel_interface(input))?,
    };
    let mut functions = native_function::Module::default();
    let (expanded, _) = unsafe {
        world.call(expand_domain(world, input, &parameters, DomainBindings::Owned(bindings.into_iter()), &mut functions, None)).await
    }?;
    unsafe { world.call(native_function::finish_program(world, functions, expanded.program, expanded.scopes)).await }
}
#[derive(Clone, Copy)]
enum DomainInput<'a> {
    Declaration {
        instance: &'a crate::generics::Instance,
        signature: Option<&'a KernelSignature>,
    },
    Parallel {
        owner: &'a crate::generics::Instance,
        name: &'a str,
        parameters: &'a Arc<[Param]>,
        length_requirements: &'a [(usize, usize)],
        prefix_requirements: &'a [PrefixRelation],
        element_requirements: &'a [ElementFact],
        uniform_ranges: &'a [(usize, Vec<(usize, Vec<(Bits, Bits)>)>)],
        statement: &'a Stmt,
        domain: &'a ParallelDomain,
        body: &'a Block,
        site: &'a Option<Arc<SourceSite>>,
    },
}
impl<'a> DomainInput<'a> {
    fn owner(self)->&'a crate::generics::Instance {
        match self {Self::Declaration { instance, .. }|Self::Parallel{owner:instance,..}=>instance}
    }
    fn name(self)->&'a str {
        match self {Self::Declaration { instance, .. }=>&instance.name,Self::Parallel{name,..}=>name}
    }
    fn span(self)->Span {
        match self {Self::Declaration { instance, .. }=>instance.definition.function.span(),Self::Parallel{statement,..}=>statement.span()}
    }
    fn target(self)->Target {
        match self {Self::Declaration { instance, .. }=>instance.definition.function.target(),Self::Parallel{..}=>Target::Cpu}
    }
    async fn parameters(self, world: &World) -> Result<Cow<'a, [Param]>> {
        match self {
            Self::Declaration { signature: Some(signature), .. } => Ok(Cow::Borrowed(&signature.parameters)),
            Self::Declaration { instance, signature: None } => {
                let mut parameters = Vec::new();
                for parameter in instance.parameters(world) {
                    parameters.push(unsafe { world.call(parameter).await }?);
                }
                Ok(Cow::Owned(parameters))
            }
            Self::Parallel { parameters, .. } => Ok(Cow::Borrowed(parameters)),
        }
    }
    fn source_origin(self)->Option<SourceOrigin> {
        match self {Self::Declaration { instance, .. }=>instance.definition.source_origin(),Self::Parallel{..}=>None}
    }
    fn syntax_context(self)->(Option<Arc<SourceOrigin>>,Arc<SourceContext>) {
        match self {
            Self::Declaration { instance, .. }=>instance.definition.syntax_context(Some(&instance.name)),
            Self::Parallel{site:Some(site),..}=>(Some(site.origin.clone()),site.context.clone()),
            Self::Parallel{site:None,..}=>(None,Arc::new(SourceContext{instance:None,inlined_at:Box::default(),domain_path:Arc::from([])})),
        }
    }
    fn operation_source(self,span:Span,syntax:SourceSyntax,path:&Arc<[DomainSite]>)->Option<Arc<SourceSite>> {
        let(origin,context)=self.syntax_context();
        origin.map(|origin|Arc::new(SourceSite{origin,context:Arc::new(SourceContext{domain_path:path.clone(),..(*context).clone()}),span,syntax}))
    }
}
fn invalid_kernel_interface(input: DomainInput<'_>) -> Diagnostic {
    Diagnostic {
        source: input.owner().definition.source.clone(),
        span: input.span(),
        code: "B266",
        message: "算法对象接口以借用数据与普通统一值交付结果；普通函数的独立调用／资源 ABI 产物尚未实现".into(),
    }
}

#[allow(dead_code)]
#[repr(u32)]
enum DomainStage { Declaration, Parallel }

#[allow(dead_code)]
#[repr(u32)]
enum DomainFinish { Complete, Error, RequiresModule }

unsafe extern "C" {
    #[link_name = "bootstrap.function_inputs::domain_contracts"]
    fn native_domain_contracts(
        parallel: u32,
        context: *mut std::ffi::c_void,
        declaration: unsafe extern "C" fn(*mut std::ffi::c_void),
        inherit: unsafe extern "C" fn(*mut std::ffi::c_void),
    ) -> DomainStage;
    #[link_name = "bootstrap.function_inputs::domain_finish"]
    fn native_domain_finish(
        stages: usize,
        calls: usize,
        standalone: u32,
        context: *mut std::ffi::c_void,
        guarantees: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> bool,
        call_stage: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> usize,
        tail: unsafe extern "C" fn(*mut std::ffi::c_void, usize),
    ) -> DomainFinish;
}

struct DomainContracts<'a, 'b> {
    input: DomainInput<'a>,
    program: &'b mut Program,
    roots: &'b BTreeMap<String, Root>,
    bound: Vec<FunctionContract>,
    guarantees: Result<Vec<(PrefixRelation, Span)>>,
}

unsafe extern "C" fn declare_domain_contracts(context: *mut std::ffi::c_void) {
    let c = unsafe { &mut *context.cast::<DomainContracts<'_, '_>>() };
    let instance = c.input.owner();
    let d = &instance.definition;
    c.bound = instance.contracts().collect();
    c.guarantees = (|| {
        c.program.length_requirements = contracts::root_lengths(c.roots, d, &c.bound)?;
        c.program.prefix_requirements = prefix::requirements(c.program, c.roots, d, &c.bound)?;
        prefix::declared_guarantees(c.program, c.roots, d, &c.bound)
    })();
}

unsafe extern "C" fn inherit_domain_contracts(context: *mut std::ffi::c_void) {
    let c = unsafe { &mut *context.cast::<DomainContracts<'_, '_>>() };
    let DomainInput::Parallel { parameters, length_requirements, prefix_requirements, element_requirements, uniform_ranges, .. } = c.input else {
        unsafe { std::hint::unreachable_unchecked() };
    };
    c.program.length_requirements.extend_from_slice(length_requirements);
    c.program.prefix_requirements.extend_from_slice(prefix_requirements);
    c.program.element_requirements.extend_from_slice(element_requirements);
    for (parameter, ranges) in uniform_ranges {
        if let Some(Root::Uniform(index)) = c.roots.get(&parameters[*parameter].name) {
            c.program.uniforms[*index].ranges.clone_from(ranges);
        }
    }
}

struct DomainCompletion<'a> {
    definition: &'a Definition,
    program: &'a mut Program,
    facts: &'a prefix::Facts,
    guarantees: Vec<(PrefixRelation, Span)>,
    calls: &'a [DomainCall],
    tail_writes: BTreeMap<usize, BTreeSet<(u32, u32)>>,
    error: Option<Diagnostic>,
}

unsafe extern "C" fn publish_domain_guarantees(context: *mut std::ffi::c_void, stages: usize) -> bool {
    let c = unsafe { &mut *context.cast::<DomainCompletion<'_>>() };
    c.program.source_stages = stages;
    match prefix::proved_guarantees(
        c.program, c.definition, c.facts, &std::mem::take(&mut c.guarantees),
    ) {
        Ok(guarantees) => {
            c.program.prefix_guarantees = guarantees;
            true
        }
        Err(error) => {
            c.error = Some(error);
            false
        }
    }
}

unsafe extern "C" fn domain_call_stage(context: *const std::ffi::c_void, index: usize) -> usize {
    let c = unsafe { &*context.cast::<DomainCompletion<'_>>() };
    c.calls[index].stage
}

unsafe extern "C" fn complete_domain_tail(context: *mut std::ffi::c_void, start: usize) {
    let c = unsafe { &mut *context.cast::<DomainCompletion<'_>>() };
    c.tail_writes = Program::stage_write_regions(&c.program.stages[start..]);
    c.program.element_guarantees = c.facts.element_facts(c.program, Some(&c.tail_writes));
}

async fn expand_domain(
    world: &World,
    input: DomainInput<'_>,
    parameters: &[Param],
    bindings: DomainBindings<'_>,
    functions: &mut native_function::Module,
    entry: Option<&mut native_function::DomainEntry>,
) -> Result<(ExpandedDomain, Vec<FunctionContract>)> {
    let d = &input.owner().definition;
    let standalone = u32::from(entry.is_none());
    let mut env = BTreeMap::new();
    let mut program = Program {
        name: input.name().to_owned(),
        source_origin: input.source_origin(),
        generated_origin: None,
        target: input.target(),
        buffers: Vec::new(),
        accelerations: Vec::new(),
        textures: Vec::new(),
        uniforms: Vec::new(),
        uniform_bytes: 0,
        native_frame: None,
        resources: None,
        source_stages: 0,
        stages: Vec::new(),
        functions: Arc::from([]),
        prefix_requirements: Vec::new(),
        prefix_guarantees: Vec::new(),
        element_requirements: Vec::new(),
        element_guarantees: Vec::new(),
        length_requirements: Vec::new(),
        imports: BTreeMap::new(),
    };
    unsafe {
        world.call(function_inputs::domain_parameters(world, d, parameters, bindings, &mut program, &mut env, entry)).await
    }?;
    let limit = world.worker.compiler().max_parameter_bytes();
    let bytes = function_inputs::layout_uniforms(
        program.buffers.len() as u32, program.writable_texture_count(),
        &mut program.uniforms, &mut env, limit,
    );
    if bytes.exceeded {
        return d.source.fail(input.span(), "B103", format!(
            "程序参数占 {} 字节，超过本次编译配置的 {} 字节参数上限；此处未查询实际设备能力", bytes.bytes, limit,
        ));
    }
    program.uniform_bytes = bytes.bytes;

    let mut contract = DomainContracts { input, program: &mut program, roots: &env, bound: Vec::new(), guarantees: Ok(Vec::new()) };
    let stage = unsafe {
        native_domain_contracts(
            u32::from(matches!(input, DomainInput::Parallel { .. })), std::ptr::from_mut(&mut contract).cast(),
            declare_domain_contracts, inherit_domain_contracts,
        )
    };
    let DomainContracts { bound: bound_contracts, guarantees, .. } = contract;
    let guarantees = guarantees?;
    if let DomainStage::Declaration = stage {
        program.element_requirements = unsafe {
            world.call(prefix::element_requirements(world, &program.buffers, &env, input.owner(), &bound_contracts)).await
        }?;
    }
    let mut facts = prefix::Facts::new(&program.prefix_requirements);
    facts.assume_elements(&program);
    let mut calls = Vec::new();
    let path = input.syntax_context().1.domain_path.clone();
    let mut scopes = BTreeMap::new();
    match stage {
        DomainStage::Declaration => unsafe {
            world.call(expand_program(world, input.owner(), &mut env, &mut program, &mut Vec::new(), &mut false,
                &mut facts, &mut calls, path, functions, &mut scopes)).await?;
        },
        DomainStage::Parallel => {
            let DomainInput::Parallel { statement, .. } = input else { unsafe { std::hint::unreachable_unchecked() } };
            unsafe {
                world.call(expand_stages(world, input, std::iter::once(statement.clone()), &mut env, &mut program,
                    &mut Vec::new(), &mut false, &mut facts, &mut calls, &path, functions, &mut scopes)).await?;
            }
        }
    }
    let stages = program.stages.len();
    let mut completion = DomainCompletion {
        definition: d, program: &mut program, facts: &facts, guarantees, calls: &calls,
        tail_writes: BTreeMap::new(), error: None,
    };
    let finish = unsafe {
        native_domain_finish(stages, calls.len(), standalone, std::ptr::from_mut(&mut completion).cast(),
            publish_domain_guarantees, domain_call_stage, complete_domain_tail)
    };
    match finish {
        DomainFinish::Complete => (),
        DomainFinish::Error => return Err(completion.error.unwrap()),
        DomainFinish::RequiresModule => return d.source.fail(
            input.span(), "B270", "跨对象域使用原生模块或应用入口编译；单个内核映像不包含其他模块的实现",
        ),
    }
    let DomainCompletion { tail_writes, .. } = completion;
    Ok((ExpandedDomain {
        program, tail_writes, scopes, calls, outputs: facts.outputs, elements: facts.elements,
    }, bound_contracts))
}

async fn expand_program(
    world: &World,
    instance: &crate::generics::Instance,
    env: &mut BTreeMap<String, Root>,
    program: &mut Program,
    stack: &mut Vec<String>,
    boundary: &mut bool,
    facts: &mut prefix::Facts,
    calls: &mut Vec<DomainCall>,
    domain_path: Arc<[DomainSite]>,
    functions: &mut native_function::Module,
    scopes: &mut BTreeMap<usize, RangeContext>,
) -> Result<()> {
    let d = &instance.definition;
    let key = format!("{}::{}", d.module, d.function.name());
    if stack.contains(&key) {
        return d
            .source
            .fail(d.function.span(), "B105", "计算程序递归调用没有静态阶段边界");
    }
    stack.push(key);
    unsafe { world.call(expand_stages(
        world,
        DomainInput::Declaration { instance, signature: None },
        d.function.body().as_ref().ok_or_else(|| Diagnostic {
            source: d.source.clone(), span: d.function.span(), code: "B270",
            message: "已编译整域入口没有可展开的实现体；CPU应用或CPU包装函数沿原生入口调用，域内部的已编译域组合尚未实现".into(),
        })?.iter(),
        env,
        program,
        stack,
        boundary,
        facts,
        calls,
        &domain_path,
        functions,
        scopes,
    )).await }?;
    stack.pop();
    Ok(())
}
fn operation_source(instance: &crate::generics::Instance, span: Span, syntax: SourceSyntax, domain_path: &Arc<[DomainSite]>) -> Option<Arc<SourceSite>> {
    let (origin, context) = instance.definition.syntax_context(Some(&instance.name));
    let context = Arc::new(SourceContext { domain_path: domain_path.clone(), ..(*context).clone() });
    origin.map(|origin| Arc::new(SourceSite { origin, context, span, syntax }))
}
fn begin_segment(program: &Program, facts: &prefix::Facts, calls: &mut [DomainCall]) {
    if let Some(call) = calls.last_mut() && call.stage == program.stages.len() {
        call.prefix_requirements = facts.relations();
        call.element_requirements = facts.element_facts(program, None);
    }
}

unsafe extern "C" fn apply_publish_parallel_initialization<F>(context: *mut std::ffi::c_void, need: StageWriteInitNeed, part: u64, facts: &mut StageWriteInitFacts)
where F: FnMut(StageWriteInitNeed, usize, &mut StageWriteInitFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(need, part as usize, facts);
}
fn run_publish_parallel_initialization<F>(facts: &mut StageWriteInitFacts, mut apply: F)
where F: FnMut(StageWriteInitNeed, usize, &mut StageWriteInitFacts) {
    unsafe { publish_parallel_initialization(facts, std::ptr::from_mut(&mut apply).cast(), apply_publish_parallel_initialization::<F>) }
}

unsafe extern "C" fn apply_produce_parallel_output<F>(context: *mut std::ffi::c_void, need: ParallelOutputNeed, part: u64, facts: &mut ParallelOutputFacts)
where F: FnMut(ParallelOutputNeed, usize, &mut ParallelOutputFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(need, part as usize, facts);
}
fn run_produce_parallel_output<F>(facts: &mut ParallelOutputFacts, mut apply: F)
where F: FnMut(ParallelOutputNeed, usize, &mut ParallelOutputFacts) {
    unsafe { produce_parallel_output(facts, std::ptr::from_mut(&mut apply).cast(), apply_produce_parallel_output::<F>) }
}

unsafe extern "C" fn apply_publish_parallel_effects<F>(context: *mut std::ffi::c_void, need: ParallelEffectsNeed, part: u64, facts: &mut ParallelEffectsFacts)
where F: FnMut(ParallelEffectsNeed, usize, &mut ParallelEffectsFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(need, part as usize, facts);
}
fn run_publish_parallel_effects<F>(facts: &mut ParallelEffectsFacts, mut apply: F)
where F: FnMut(ParallelEffectsNeed, usize, &mut ParallelEffectsFacts) {
    unsafe { publish_parallel_effects(facts, std::ptr::from_mut(&mut apply).cast(), apply_publish_parallel_effects::<F>) }
}

unsafe extern "C" fn apply_initialize_parallel_environment<F>(context: *mut std::ffi::c_void, need: ParallelInitializeNeed, part: u64, flags: u32, facts: &mut ParallelInitializeFacts)
where F: FnMut(ParallelInitializeNeed, usize, u32, &mut ParallelInitializeFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(need, part as usize, flags, facts);
}
fn run_initialize_parallel_environment<F>(facts: &mut ParallelInitializeFacts, mut apply: F)
where F: FnMut(ParallelInitializeNeed, usize, u32, &mut ParallelInitializeFacts) {
    unsafe { initialize_parallel_environment(facts, std::ptr::from_mut(&mut apply).cast(), apply_initialize_parallel_environment::<F>) }
}

unsafe extern "C" fn apply_parallel_relation<F: FnMut() -> Result<()>>(context: *mut std::ffi::c_void) -> u32 {
    let (apply, error) = unsafe { &mut *context.cast::<(F, Option<Diagnostic>)>() };
    match apply() {
        Ok(()) => 1,
        Err(diagnostic) => { *error = Some(diagnostic); 0 }
    }
}
fn run_parallel_relations<F: FnMut() -> Result<()>>(count: u64, apply: F) -> Result<()> {
    let mut context = (apply, None);
    let complete = unsafe { produce_parallel_relations(count, std::ptr::from_mut(&mut context).cast(), apply_parallel_relation::<F>) };
    if complete == 0 { Err(context.1.unwrap()) } else { Ok(()) }
}

unsafe extern "C" fn apply_parallel_prepare<F>(context: *mut std::ffi::c_void, step: ParallelPrepareStep, facts: &mut ParallelPrepareFacts) -> u32
where F: FnMut(ParallelPrepareStep, &mut ParallelPrepareFacts) -> Result<()> {
    let (apply, error) = unsafe { &mut *context.cast::<(F, Option<Diagnostic>)>() };
    match apply(step, facts) {
        Ok(()) => 1,
        Err(diagnostic) => { *error = Some(diagnostic); 0 }
    }
}
fn run_parallel_prepare<F>(resumed: u32, syntax: &ParallelDomain, facts: &mut ParallelPrepareFacts, apply: F) -> Result<ParallelPrepareStep>
where F: FnMut(ParallelPrepareStep, &mut ParallelPrepareFacts) -> Result<()> {
    let mut context = (apply, None);
    let step = unsafe { advance_parallel_prepare(resumed, syntax.signature_node(), facts,
        std::ptr::from_mut(&mut context).cast(), apply_parallel_prepare::<F>) };
    if matches!(step.need, ParallelPrepareNeed::Failed) { Err(context.1.unwrap()) } else { Ok(step) }
}

unsafe extern "C" fn apply_parallel_build<F>(context: *mut std::ffi::c_void, need: ParallelBuildNeed, offset: u32, facts: &mut ParallelBuildFacts) -> u32
where F: FnMut(ParallelBuildNeed, u32, &mut ParallelBuildFacts) -> Result<()> {
    let (apply, error) = unsafe { &mut *context.cast::<(F, Option<Diagnostic>)>() };
    match apply(need, offset, facts) {
        Ok(()) => 1,
        Err(diagnostic) => { *error = Some(diagnostic); 0 }
    }
}
fn run_parallel_build<F>(phase: &mut u32, facts: &mut ParallelBuildFacts, apply: F) -> Result<ParallelBuildNeed>
where F: FnMut(ParallelBuildNeed, u32, &mut ParallelBuildFacts) -> Result<()> {
    let mut context = (apply, None);
    let need = unsafe { advance_parallel_build(phase, facts, std::ptr::from_mut(&mut context).cast(), apply_parallel_build::<F>) };
    if matches!(need, ParallelBuildNeed::Failed) { Err(context.1.unwrap()) } else { Ok(need) }
}
unsafe extern "C" fn commit_parallel_stage<F: FnMut(ParallelBuildNeed)>(context: *mut std::ffi::c_void, action: ParallelBuildNeed) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(action);
}
fn finish_parallel_stage<F: FnMut(ParallelBuildNeed)>(facts: &ParallelBuildFacts, mut apply: F) {
    unsafe { publish_parallel_stage(facts, std::ptr::from_mut(&mut apply).cast(), commit_parallel_stage::<F>) }
}

mod collective {
    //! Typed source and proof operations used by the B collective frontend.
    use super::*;

    #[allow(dead_code)]
    #[derive(Clone, Copy)]
    #[repr(u32)]
    pub(super) enum Form { Unknown, TileReduce, TileScan, Reduce, SegmentedReduce, Scan, SegmentedScan }

    unsafe extern "C" {
        #[link_name = "bootstrap.function_body::tile_source_operation"]
        fn tile_source_operation(bytes: *const u8, length: usize) -> u8;
    }

    pub(super) fn tile_operator(name: &str) -> Option<TileOp> {
        match unsafe { tile_source_operation(name.as_ptr(), name.len()) } {
            u8::MAX => None,
            operation => Some(unsafe { std::mem::transmute::<u8, TileOp>(operation) }),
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

    fn run_collective<S, T, F>(
        apply: F,
        advance: impl FnOnce(*mut std::ffi::c_void, unsafe extern "C" fn(*mut std::ffi::c_void, S, &mut T) -> u32) -> S,
    ) -> Result<S>
    where
        F: FnMut(S, &mut T) -> Result<()>,
    {
        let mut context = (apply, None);
        let step = advance(std::ptr::from_mut(&mut context).cast(), apply_collective::<S, T, F>);
        match context.1 {
            Some(error) => Err(error),
            None => Ok(step),
        }
    }

    #[repr(C)]
    struct StageValueStorage {
        output: *mut std::ffi::c_void,
        payload_offset: usize,
        source: *mut std::ffi::c_void,
        bytes: usize,
        move_value: unsafe extern "C" fn(*mut std::ffi::c_void, *mut std::ffi::c_void),
    }

    #[repr(C)]
    struct StageCollectiveEnd {
        count: PrefixCount,
        head: *const std::ffi::c_void,
        head_word: u32,
        move_head: unsafe extern "C" fn(*const std::ffi::c_void, *mut std::ffi::c_void),
    }

    #[repr(C)]
    struct StageWrites {
        bindings: [usize; 2],
        count: usize,
    }

    const NO_COUNT: PrefixCount = PrefixCount { binding: 0, word: 0 };

    impl StageCollectiveEnd {
        fn new(head: &Option<u32>, count: Option<PrefixCount>) -> Self {
            Self { count: count.unwrap_or(NO_COUNT), head: std::ptr::from_ref(head).cast(), head_word: head.unwrap_or_default(), move_head: publish_stage_head }
        }
    }

    unsafe extern "C" fn publish_stage_head(source: *const std::ffi::c_void, dest: *mut std::ffi::c_void) {
        unsafe { dest.cast::<Option<u32>>().write(*source.cast::<Option<u32>>()) };
    }

    unsafe extern "C" fn move_stage_value<T>(source: *mut std::ffi::c_void, dest: *mut std::ffi::c_void) {
        let value = unsafe { (&mut *source.cast::<Option<T>>()).take().unwrap_unchecked() };
        unsafe { dest.cast::<T>().write(value) };
    }

    fn stage_operation<T>(value: T, publish: impl FnOnce(StageValueStorage) -> StageWrites) -> (Operation, Vec<usize>) {
        let mut value = Some(value);
        let mut output = std::mem::MaybeUninit::<Operation>::uninit();
        let writes = publish(StageValueStorage {
            output: output.as_mut_ptr().cast(), payload_offset: std::mem::align_of::<Operation>(),
            source: std::ptr::from_mut(&mut value).cast(), bytes: std::mem::size_of::<T>(),
            move_value: move_stage_value::<T>,
        });
        (unsafe { output.assume_init() }, writes.bindings[..writes.count].to_vec())
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.function_body::write_numeric_stage"]
        fn write_numeric_stage(operation: ValueOperation, operator: CollectiveOperator, fields: Reduction,
            end: StageCollectiveEnd, storage: StageValueStorage) -> StageWrites;
        #[link_name = "bootstrap.function_body::write_custom_stage"]
        fn write_custom_stage(operation: ValueOperation, target: usize, end: StageCollectiveEnd,
            storage: StageValueStorage) -> StageWrites;
        #[link_name = "bootstrap.function_body::write_record_stage"]
        fn write_record_stage(operation: RecordKind, source: usize, target: usize, predicate: PrefixCount,
            count: PrefixCount, storage: StageValueStorage) -> StageWrites;
    }

    fn publish_stage(
        program: &mut Program,
        operation_source: Option<Arc<SourceSite>>,
        source: usize,
        prefix: Option<PrefixCount>,
        operation: Operation,
        reads: Vec<usize>,
        writes: Vec<usize>,
        write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
        prefix_guarantees: Vec<PrefixRelation>,
        element_guarantees: Vec<ElementFact>,
    ) {
        program.stages.push(Stage {
            operation_source, generated_origin: None, domain: source, prefix,
            selection: None, operation, boundary_before: true, registers: Vec::new(),
            locals: Default::default(), code: Vec::new(), reads: reads.clone(), writes,
            write_regions, prefix_guarantees, element_guarantees, cross_access: reads,
            tiles: Vec::new(),
        });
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
            let step = run_collective(|step: NumericStep, control: &mut NumericFacts| {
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
            }, |context, apply| unsafe { advance_numeric(kind, operator, &mut cursor, &mut control, context, apply) })?;
            match step.need {
                NumericNeed::Publish=>{
                    let (source,source_word,_,prefix,ty)=source.unwrap();let (target,target_word,_,_)=target.unwrap();
                    let fields = Reduction { source, source_word, target, target_word };
                    let head = head.map(|(_, word, _, _)| word);
                    let count = count.map(|(binding, word, _)| PrefixCount { binding, word });
                    let end = StageCollectiveEnd::new(&head, count);
                    let (operation, writes) = stage_operation(ty, |storage| unsafe {
                        write_numeric_stage(step.operation, operator, fields, end, storage)
                    });
                    publish_stage(program, operation_source, source, prefix, operation,
                        reads, writes, write_regions, prefix_guarantees, Vec::new());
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
            let step = run_collective(|step: RecordStep, control: &mut RecordFacts| {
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
            }, |context, apply| unsafe { advance_record(kind, storage.storage(), arguments, &mut cursor, &mut control, context, apply) })?;
            match step.need {
                RecordNeed::Publish=>{
                    let source = source.unwrap();
                    let target = target.unwrap();
                    let predicate = predicate.map(|(binding, word, _)| PrefixCount { binding, word }).unwrap_or(NO_COUNT);
                    let (operation, writes) = stage_operation(keys, |storage| unsafe {
                        write_record_stage(kind, source, target, predicate, count.unwrap_or(NO_COUNT), storage)
                    });
                    publish_stage(program, operation_source, source, prefix, operation,
                        reads, writes, write_regions, prefix_guarantees, element_guarantees);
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
            let step = run_collective(|step: ValueKernelStep, facts: &mut ValueKernelFacts| {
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
            }, |context, apply| unsafe { advance_value_kernel(&mut cursor, &mut facts, context, apply) })?;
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
            let step = run_collective(|step: CustomStep, control: &mut CustomFacts| {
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
            }, |context, apply| unsafe { advance_custom_collection(kind, u32::from(map), &mut cursor, &mut control, context, apply) })?;
            match step.need {
                CustomNeed::Project=>project=Some(unsafe{world.call(value_kernel(world,program,env,owner,&domain_path,&args.at(step.argument as usize),&target.as_ref().unwrap().3,&[&source.as_ref().unwrap().4],native_functions)).await}?),
                CustomNeed::Identity=>identity=Some(unsafe{world.call(value_kernel(world,program,env,owner,&domain_path,&args.at(step.argument as usize),&target.as_ref().unwrap().3,&[],native_functions)).await}?),
                CustomNeed::Combine=>combine=Some(unsafe{world.call(value_kernel(world,program,env,owner,&domain_path,&args.at(step.argument as usize),&target.as_ref().unwrap().3,&[&target.as_ref().unwrap().3,&target.as_ref().unwrap().3],native_functions)).await}?),
                CustomNeed::Publish=>{
                    let (source, source_word, _, prefix, source_ty) = source.unwrap();
                    let (target, target_word, _, ty) = target.unwrap();
                    let values = CustomReduction {
                        fields: Reduction { source, source_word, target, target_word }, source_ty, ty,
                        project, identity: identity.unwrap(), combine: combine.unwrap(),
                    };
                    let head = head.map(|(_, word, _, _)| word);
                    let end = StageCollectiveEnd::new(&head, count);
                    let (operation, writes) = stage_operation(values, |storage| unsafe {
                        write_custom_stage(step.operation, target, end, storage)
                    });
                    publish_stage(program, operation_source, source, prefix, operation,
                        reads, writes, write_regions, prefix_guarantees, Vec::new());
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
}


struct StageSequence<'a, I> {
    body: &'a mut I,
    statement: &'a mut Option<Stmt>,
    env: &'a mut BTreeMap<String, Root>,
    program: &'a Program,
    facts: &'a mut prefix::Facts,
    first_stage: &'a mut usize,
}

impl<I: Iterator<Item = Stmt>> StageSequence<'_, I> {
    fn advance(&mut self, started: &mut u32, returned: u32) -> StageDispatch {
        let host = StageSequenceHost { next: Self::next, begin: Self::begin, outputs: Self::outputs };
        unsafe { advance_stage_sequence(started, returned, std::ptr::from_mut(self).cast(), host) }
    }

    unsafe extern "C" fn next(context: *mut std::ffi::c_void) -> StageSequenceSource {
        let sequence = unsafe { &mut *context.cast::<Self>() };
        *sequence.statement = sequence.body.next();
        match sequence.statement.as_ref() {
            Some(statement) => StageSequenceSource { present: 1, source: statement.signature_node() },
            None => StageSequenceSource {
                present: 0,
                source: crate::syntax::wire::SignatureNode {
                    storage: crate::syntax::wire::StorageView {
                        nodes: std::ptr::null_mut(), node_bytes: 0, text: std::ptr::null_mut(), text_bytes: 0,
                        source: std::ptr::null_mut(), source_bytes: 0,
                    },
                    offset: 0,
                },
            },
        }
    }

    unsafe extern "C" fn begin(context: *mut std::ffi::c_void) {
        let sequence = unsafe { &mut *context.cast::<Self>() };
        promote_stage_access(sequence.env, sequence.program, sequence.facts);
        *sequence.first_stage = sequence.program.stages.len();
    }

    unsafe extern "C" fn outputs(context: *mut std::ffi::c_void) {
        let sequence = unsafe { &mut *context.cast::<Self>() };
        let stages = &sequence.program.stages[*sequence.first_stage..];
        collective_initialized_outputs(sequence.program, stages, &mut sequence.facts.outputs);
    }
}

async fn expand_stages(
    world: &World,
    input: DomainInput<'_>,
    body: impl Iterator<Item=Stmt>,
    env: &mut BTreeMap<String, Root>,
    program: &mut Program,
    stack: &mut Vec<String>,
    boundary: &mut bool,
    facts: &mut prefix::Facts,
    calls: &mut Vec<DomainCall>,
    domain_path: &Arc<[DomainSite]>,
    functions: &mut native_function::Module,
    scopes: &mut BTreeMap<usize, RangeContext>,
) -> Result<bool> {
    let instance=input.owner();
    let d = &instance.definition;
    let mut body = body;
    let mut statement = None;
    let mut started = 0;
    let mut stage_returned = 0;
    let mut first_stage = 0;
    loop {
        let step = StageSequence { body: &mut body, statement: &mut statement, env, program, facts, first_stage: &mut first_stage }
            .advance(&mut started, stage_returned);
        if step.present == 0 { return Ok(stage_returned != 0); }
        let statement = statement.as_ref().unwrap();
        let start = step.syntax;
        match start.form {
            StageForm::Parallel => {
                    let source=statement.source_view();let name=source.text(start.name);let syntax:ParallelDomain=statement.child(start.expression);let body:Block=statement.list(start.body);
                begin_segment(program, facts, calls);
                let (mut b, domain, prefix, selection, operation_source, index) = unsafe { world.call(parallel_environment(
                    world, input, &statement, name, &syntax, env, program, facts,
                    &facts.elements, &facts.scopes, domain_path, functions,
                )).await }?;
                let mut phase=0;let mut control=ParallelBuildFacts{prefix:u32::from(prefix.is_some()),selection:u32::from(selection.is_some()),tiles:0,frame:0,used:0,scope:0,has_native:u32::from(program.native_frame.is_some()),native_frame:program.native_frame.unwrap_or(0),uniform_bytes:program.uniform_bytes};
                let mut inputs=0;let mut appended=Vec::new();let mut tiles=Vec::new();let mut range_frame=None;
                loop {
                    let need = run_parallel_build(&mut phase, &mut control, |need, offset, control| {
                        match need {
                    ParallelBuildNeed::Prefix=>{let limit=prefix.unwrap();b.reads.insert(limit.binding);b.cross_access.insert(limit.binding);},
                    ParallelBuildNeed::SetPrefix=>b.prefix=prefix,
                    ParallelBuildNeed::Access=>b.parallel_access(statement.span())?,
                    ParallelBuildNeed::Appends=>appended=parallel_relations(&b.appends,&facts.scopes,program,d,statement.span())?,
                    ParallelBuildNeed::Initialize=>parallel_initialized_outputs(&b,&mut facts.outputs,facts.scopes.outputs_start(),domain,prefix.is_some(),selection.is_some()),
                    ParallelBuildNeed::Tiles=>{tiles=b.lower_tiles(statement.span())?;control.tiles=u32::from(!tiles.is_empty());},
                    ParallelBuildNeed::Selection=>{let selection=selection.unwrap();b.reads.insert(selection.binding);b.cross_access.insert(selection.binding);},
                    ParallelBuildNeed::Frame => {
                        control.frame = u32::from(b.application.as_ref().and_then(|context| context.frame.as_ref()).is_some());
                        control.scope = u32::from(!b.view_model.uses.is_empty() || !b.view_model.calls.is_empty());
                    },
                    ParallelBuildNeed::FrameUse=>control.used=u32::from(ir::dataflow::parallel_frame_used(&b.code,b.application.as_ref().unwrap().frame.as_ref().unwrap())),
                    ParallelBuildNeed::BindFrame=>{let frame=b.application.as_ref().unwrap().frame.as_ref().unwrap();b.code.splice(0..0,[Inst::new(InstKind::Uniform(frame[0],offset)),Inst::new(InstKind::Uniform(frame[1],offset+4))]);range_frame=Some(offset);},
                    ParallelBuildNeed::Scope=>control.scope=u32::from(ir::dataflow::parallel_scope_required(&b.code)),
                            _ => unsafe { std::hint::unreachable_unchecked() },
                        }
                        Ok(())
                    })?;
                    match need {
                    ParallelBuildNeed::TileInputs=>inputs=unsafe{world.call(b.tile_inputs(&body)).await}?,
                    ParallelBuildNeed::Body=>unsafe{world.call(b.block(&body.slice(inputs..))).await}?,
                    ParallelBuildNeed::BadSparseTile=>return d.source.fail(statement.span(),"B250","where 稀疏域尚未定义 tile 邻接与发布语义"),
                    ParallelBuildNeed::Seal=>break,
                        _ => unsafe { std::hint::unreachable_unchecked() },
                    }
                }
                let memory_regions=std::mem::take(&mut b.memory_regions);let write_regions=parallel_write_regions(&memory_regions);
                *functions=std::mem::take(&mut b.functions);let(elements,access,appends)=(b.env,b.view_access,b.appends);
                let output_scopes=b.output_scopes;let mut view_model=Some(b.view_model);let mut residency=Some(b.residency);
                let mut stage=Some(Stage{domain,prefix,selection,operation:Operation::Map,operation_source,generated_origin:None,tiles,boundary_before:std::mem::take(boundary),registers:b.registers,locals:b.locals,code:b.code,reads:b.reads.into_iter().collect(),writes:b.writes.into_iter().collect(),write_regions,prefix_guarantees:appended,element_guarantees:Vec::new(),cross_access:b.cross_access.into_iter().collect()});
                finish_parallel_stage(&control, |need| match need {
                    ParallelBuildNeed::BindScope=>{scopes.insert(program.stages.len(),RangeContext{output_scopes,view_model:view_model.take().unwrap(),residency:residency.take().unwrap()});},
                    ParallelBuildNeed::CommitFrame=>{let offset=range_frame.unwrap();program.native_frame=Some(offset);program.uniform_bytes=offset+8;},
                    ParallelBuildNeed::Facts=>parallel_stage_facts(program,facts,stage.as_mut().unwrap(),&access,&appends,&elements,&memory_regions,index),
                    ParallelBuildNeed::Publish=>program.stages.push(stage.take().unwrap()),
                    _=>unsafe{std::hint::unreachable_unchecked()},
                });
                },
                StageForm::Expression=>{let expression:Expr=statement.child(start.expression);unsafe{world.call(expand_stage_expression(world,input,statement,&expression,env,program,stack,boundary,facts,calls,domain_path,functions,scopes,&mut first_stage)).await}?;},
                _=>{let(returned,after)=unsafe{world.call(expand_stage_control(world,input,statement,env,program,stack,boundary,facts,calls,domain_path,functions,scopes,start,first_stage)).await}?;first_stage=after;
                    stage_returned=u32::from(returned);},
            }
    }
}

unsafe extern "C" fn apply_stage_expression<F>(
    context: *mut std::ffi::c_void, action: StageExpressionAction, syntax: StageExpressionSyntax, operation: crate::ir::CollectiveOperator,
) -> u32
where F: FnMut(StageExpressionAction, StageExpressionSyntax, crate::ir::CollectiveOperator) -> Result<u32> {
    let (apply, error) = unsafe { &mut *context.cast::<(F, Option<Diagnostic>)>() };
    match apply(action, syntax, operation) {
        Ok(value) => value,
        Err(diagnostic) => { *error = Some(diagnostic); 0 }
    }
}

fn run_stage_expression<F>(
    state: &mut StageExpressionState, expression: &Expr, apply: F,
) -> Result<StageExpressionNeed>
where F: FnMut(StageExpressionAction, StageExpressionSyntax, crate::ir::CollectiveOperator) -> Result<u32> {
    let mut context = (apply, None);
    let need = unsafe {
        advance_stage_expression(state, expression.signature_node(), std::ptr::from_mut(&mut context).cast(), apply_stage_expression::<F>)
    };
    if matches!(need, StageExpressionNeed::Failed) { Err(context.1.unwrap()) } else { Ok(need) }
}

async fn expand_stage_expression(
    world: &World, input: DomainInput<'_>, statement: &Stmt, expression: &Expr, env: &mut BTreeMap<String, Root>, program: &mut Program,
    stack: &mut Vec<String>, boundary: &mut bool, facts: &mut prefix::Facts, calls: &mut Vec<DomainCall>,
    path: &Arc<[DomainSite]>, functions: &mut native_function::Module, scopes: &mut BTreeMap<usize, RangeContext>, first_stage: &mut usize,
) -> Result<()> {
    let instance = input.owner();
    let d = &instance.definition;
    let source = expression.source_view();
    let mut state = StageExpressionState { phase: StageExpressionPhase::Start, custom_map: 0 };
    let mut name = "";
    let mut args = None;
    let mut types = None;
    let mut key = None;
    let mut callee = None;
    let mut child = None;

    loop {
        let need = run_stage_expression(&mut state, expression, |action, syntax, operation| {
            match action {
                StageExpressionAction::Resolve => {
                    name = source.text(syntax.name);
                    args = Some(expression.list::<crate::syntax::wire::ExprNode>(syntax.arguments));
                    types = (syntax.types.present != 0).then(|| expression.list::<crate::syntax::wire::ArgumentNode>(syntax.types.value));
                    let resolved = world.resolve(name, &d.module, &d.imports, true);
                    let missing = u32::from(resolved.is_missing());
                    key = resolved.unique();
                    return Ok(missing | (u32::from(key.is_some()) << 1));
                }
                StageExpressionAction::BeginSegment => begin_segment(program, facts, calls),
                StageExpressionAction::Clear => {
                    let site = input.operation_source(expression.span(), SourceSyntax::Expression, path);
                    let output = prefix::clear_prefix(program, env, args.as_ref().unwrap(), d, statement.span(), facts, site)?;
                    facts.outputs.push(output);
                }
                StageExpressionAction::Sort | StageExpressionAction::Compact => {
                    let kind = if matches!(action, StageExpressionAction::Sort) { collective::RecordKind::Sort } else { collective::RecordKind::Compact };
                    let site = input.operation_source(expression.span(), SourceSyntax::Expression, path);
                    collective::compile_record(program, env, kind, args.as_ref().unwrap(), d, statement.span(), facts, site)?;
                }
                StageExpressionAction::Reduce | StageExpressionAction::SegmentedReduce | StageExpressionAction::Scan | StageExpressionAction::SegmentedScan => {
                    let kind = match action {
                        StageExpressionAction::Reduce => collective::ValueKind::Reduce,
                        StageExpressionAction::SegmentedReduce => collective::ValueKind::SegmentedReduce,
                        StageExpressionAction::Scan => collective::ValueKind::Scan,
                        StageExpressionAction::SegmentedScan => collective::ValueKind::SegmentedScan,
                        _ => unsafe { std::hint::unreachable_unchecked() },
                    };
                    let site = input.operation_source(expression.span(), SourceSyntax::Expression, path);
                    collective::compile(program, env, operation, kind, args.as_ref().unwrap(), d, statement.span(), facts, site)?;
                }
                StageExpressionAction::ResetBoundary => *boundary = false,
                StageExpressionAction::ResetFirst => *first_stage = program.stages.len(),
            }
            Ok(1)
        })?;
        match need {
            StageExpressionNeed::CustomReduce | StageExpressionNeed::CustomScan | StageExpressionNeed::CustomSegmentedScan | StageExpressionNeed::CustomSegmentedReduce => {
                let kind = match need {
                    StageExpressionNeed::CustomReduce => collective::ValueKind::Reduce,
                    StageExpressionNeed::CustomScan => collective::ValueKind::Scan,
                    StageExpressionNeed::CustomSegmentedScan => collective::ValueKind::SegmentedScan,
                    StageExpressionNeed::CustomSegmentedReduce => collective::ValueKind::SegmentedReduce,
                    _ => unsafe { std::hint::unreachable_unchecked() },
                };
                let site = input.operation_source(expression.span(), SourceSyntax::Expression, path);
                unsafe { world.call(collective::compile_custom(world, program, env, args.as_ref().unwrap(), instance,
                    statement.span(), facts, state.custom_map != 0, kind, path.clone(), functions, site)).await }?;
            }
            StageExpressionNeed::CallPrepare => {
                let (bound, environment) = unsafe { world.call(invocation::domain_call(world, instance, env, program,
                    key.as_ref().unwrap(), args.take().unwrap(), types.as_ref(), statement.span(), path)).await }?;
                callee = Some(bound);
                child = Some(environment);
                key.take();
                types.take();
            }
            StageExpressionNeed::CallExecute => {
                unsafe { world.call(invocation::execute_domain_call(world, instance, callee.as_ref().unwrap(), child.take().unwrap(),
                    program, stack, boundary, facts, calls, path, functions, scopes, statement.span(), expression.span())).await }?;
                callee.take();
            }
            StageExpressionNeed::Invalid => return d.source.fail(statement.span(), "B119", "program 顶层表达阶段；局部控制流放在 parallel 内"),
            StageExpressionNeed::Unknown => return d.source.fail(statement.span(), "B109", format!("未知计算程序 {name}")),
            StageExpressionNeed::Complete => return Ok(()),
            StageExpressionNeed::Failed => unsafe { std::hint::unreachable_unchecked() },
        }
    }
}

unsafe extern "C" fn apply_stage_control<F>(
    context: *mut std::ffi::c_void, action: StageControlAction, index: u32, expression: u64, facts: &mut StageControlFacts,
) -> u32
where F: FnMut(StageControlAction, u32, u64, &mut StageControlFacts) -> u32 {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(action, index, expression, facts)
}

fn run_stage_control<F>(
    cursor: &mut StageControlCursor, syntax: StageSyntax, facts: &mut StageControlFacts, mut apply: F,
) -> StageControlRequest
where F: FnMut(StageControlAction, u32, u64, &mut StageControlFacts) -> u32 {
    unsafe { advance_stage_control(cursor, syntax, facts, std::ptr::from_mut(&mut apply).cast(), apply_stage_control::<F>) }
}

async fn expand_stage_control(
    world: &World, input: DomainInput<'_>, statement: &Stmt, env: &mut BTreeMap<String, Root>, program: &mut Program,
    stack: &mut Vec<String>, boundary: &mut bool, facts: &mut prefix::Facts, calls: &mut Vec<DomainCall>,
    path: &Arc<[DomainSite]>, functions: &mut native_function::Module, scopes: &mut BTreeMap<usize, RangeContext>,
    syntax: StageSyntax, mut first_stage: usize,
) -> Result<(bool, usize)> {
    let instance = input.owner();
    let d = &instance.definition;
    let source = statement.source_view();
    let mut cursor = StageControlCursor { phase: StageControlPhase::Start, index: 0, last: 0 };
    let mut control = StageControlFacts::default();
    let mut annotation = None;
    let mut value = None;
    let mut literal: Option<(Vec<Bits>, Option<Arc<GeneratedOrigin>>)> = None;
    let mut evaluation = None;
    let mut first = None;
    let mut last = None;
    let mut retained = None;
    let mut iterations = Vec::new();
    let mut first_call = 0;

    loop {
        let request = run_stage_control(&mut cursor, syntax, &mut control, |action, index, expression, control| {
            match action {
                StageControlAction::HasName => return u32::from(env.contains_key(source.text(syntax.name))),
                StageControlAction::Bind => { env.insert(source.text(syntax.name).to_string(), value.take().unwrap()); }
                StageControlAction::ConditionValue => {
                    let (words, origin) = literal.take().unwrap();
                    control.bits = words[0] as u32;
                    evaluation = origin;
                }
                StageControlAction::IfOrigin => {
                    let expression: Expr = statement.child(expression);
                    program.generated_origin = Some(Arc::new(GeneratedOrigin {
                        reason: GenerationReason::StageIfSelection,
                        trigger: Some(GenerationAnchor::StageIfSelection {
                            condition: input.operation_source(expression.span(), SourceSyntax::Expression, path),
                            value: control.bits != 0, evaluation: evaluation.take(), returned: control.returned != 0,
                            stages: program.stages[first_stage..].iter().map(|stage| OperationOrigin { source_site: stage.operation_source.clone(), generated_origin: stage.generated_origin.clone() }).collect(),
                            calls: calls[first_call..].iter().map(|call| OperationOrigin { source_site: call.source.clone(), generated_origin: None }).collect(),
                            retained: program.generated_origin.clone(),
                        }),
                    }));
                    first_stage = program.stages.len();
                }
                StageControlAction::FirstValue | StageControlAction::LastValue => {
                    let expression: Expr = statement.child(expression);
                    let (words, evaluation) = literal.take().unwrap();
                    control.bits = words[0] as u32;
                    let bound = StageForBound {
                        expression: input.operation_source(expression.span(), SourceSyntax::Expression, path),
                        value: control.bits, evaluation,
                    };
                    if matches!(action, StageControlAction::FirstValue) { first = Some(bound); }
                    else { last = Some(bound); }
                }
                StageControlAction::BeginFor => retained = program.generated_origin.take(),
                StageControlAction::IterationOrigin => iterations.push(StageForIteration {
                    index, returned: control.returned != 0,
                    stages: program.stages[first_stage..].iter().map(|stage| OperationOrigin { source_site: stage.operation_source.clone(), generated_origin: stage.generated_origin.clone() }).collect(),
                    calls: calls[first_call..].iter().map(|call| OperationOrigin { source_site: call.source.clone(), generated_origin: None }).collect(),
                    expansion: program.generated_origin.take(),
                }),
                StageControlAction::ForOrigin => {
                    program.generated_origin = Some(Arc::new(GeneratedOrigin {
                        reason: GenerationReason::StageForExpansion,
                        trigger: Some(GenerationAnchor::StageForExpansion {
                            statement: input.operation_source(statement.span(), SourceSyntax::Statement, path),
                            counter: source.text(syntax.name).into(),
                            first: first.take().unwrap(), last: last.take().unwrap(),
                            iterations: std::mem::take(&mut iterations), retained: retained.take(),
                        }),
                    }));
                    first_stage = program.stages.len();
                }
                StageControlAction::Boundary => *boundary = true,
            }
            0
        });

        match request.need {
            StageControlNeed::Invalid => return d.source.fail(statement.span(), "B119", "program 顶层表达阶段；局部控制流放在 parallel 内"),
            StageControlNeed::BadLetName => return d.source.fail(statement.span(), "B125", format!("重复局部变量或覆盖参数 {}", source.text(syntax.name))),
            StageControlNeed::BadCounterName => return d.source.fail(statement.span(), "B125", format!("重复阶段 for 计数器或覆盖参数 {}", source.text(syntax.name))),
            StageControlNeed::Annotation => {
                let ty = statement.child::<crate::syntax::wire::TypeNode>(request.expression);
                annotation = Some(unsafe {
                    world.call(instance.bindings.type_name(world, &ty, (&d.source, &d.module, &d.imports), statement.span())).await
                }?);
            }
            StageControlNeed::LetValue => {
                let expression = statement.child(request.expression);
                value = Some(unsafe {
                    world.call(constant::stage_expression(world, instance, env, program, &expression, annotation.as_ref(), path)).await
                }?);
                annotation.take();
            }
            StageControlNeed::Condition | StageControlNeed::First | StageControlNeed::Last => {
                let expression = statement.child(request.expression);
                let root = unsafe { world.call(stage_root(world, instance, env, program, &expression, path)).await }?;
                let expected = if matches!(request.need, StageControlNeed::Condition) { Scalar::Bool } else { Scalar::U32 };
                match root {
                    Root::Literal(ty, words, origin) => {
                        control.literal = 1;
                        control.same_type = u32::from(ty == Ty::scalar(expected));
                        literal = Some((words, origin));
                    }
                    _ => { control.literal = 0; control.same_type = 0; }
                }
            }
            StageControlNeed::BadCondition => {
                let expression: Expr = statement.child(request.expression);
                return d.source.fail(expression.span(), "B251", "阶段 if 条件必须是编译期 bool；动态条件放在 parallel 或CPU主流程中");
            }
            StageControlNeed::BadBoolean => {
                let expression: Expr = statement.child(request.expression);
                return d.source.fail(expression.span(), "B251", "阶段 if 条件必须是编译期 bool");
            }
            StageControlNeed::BadBound => {
                let expression: Expr = statement.child(request.expression);
                return d.source.fail(expression.span(), "B251", "program 阶段 for 的范围必须是编译期 u32；动态循环放在 parallel 中");
            }
            StageControlNeed::IfBody => {
                let body = statement.list::<crate::syntax::wire::StmtNode>(request.body);
                let mut child = env.clone();
                first_call = calls.len();
                control.returned = u32::from(unsafe {
                    world.call(expand_stages(world, input, body.iter(), &mut child, program, stack, boundary, facts, calls, path, functions, scopes)).await
                }?);
            }
            StageControlNeed::Iteration => {
                let body = statement.list::<crate::syntax::wire::StmtNode>(request.body);
                let mut child = env.clone();
                first_stage = program.stages.len();
                first_call = calls.len();
                child.insert(source.text(syntax.name).to_string(), Root::Literal(Ty::scalar(Scalar::U32), vec![Bits::from(cursor.index)], None));
                control.returned = u32::from(unsafe {
                    world.call(expand_stages(world, input, body.iter(), &mut child, program, stack, boundary, facts, calls, path, functions, scopes)).await
                }?);
            }
            StageControlNeed::Return => return Ok((true, first_stage)),
            StageControlNeed::Complete => return Ok((false, first_stage)),
        }
    }
}


unsafe extern "C" fn apply_materialize_stage_roots<F>(context: *mut std::ffi::c_void, action: RootEnvironmentNeed, part: u64, facts: &mut RootEnvironmentFacts)
where F: FnMut(RootEnvironmentNeed, usize, &mut RootEnvironmentFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(action, part as usize, facts);
}
fn run_materialize_stage_roots<F>(facts: &mut RootEnvironmentFacts, mut apply: F)
where F: FnMut(RootEnvironmentNeed, usize, &mut RootEnvironmentFacts) {
    unsafe { materialize_stage_roots(facts, std::ptr::from_mut(&mut apply).cast(), apply_materialize_stage_roots::<F>) }
}

unsafe extern "C" fn apply_promote_stage_roots<F>(context: *mut std::ffi::c_void, action: PromoteStageNeed, part: u64, facts: &mut PromoteStageFacts)
where F: FnMut(PromoteStageNeed, usize, &mut PromoteStageFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(action, part as usize, facts);
}
fn run_promote_stage_roots<F>(facts: &mut PromoteStageFacts, mut apply: F)
where F: FnMut(PromoteStageNeed, usize, &mut PromoteStageFacts) {
    unsafe { promote_stage_roots(facts, std::ptr::from_mut(&mut apply).cast(), apply_promote_stage_roots::<F>) }
}

unsafe extern "C" fn apply_publish_collective_initialization<F>(context: *mut std::ffi::c_void, action: CollectiveInitStep, part: u64, facts: &mut CollectiveInitFacts)
where F: FnMut(CollectiveInitStep, usize, &mut CollectiveInitFacts) {
    let apply = unsafe { &mut *context.cast::<F>() };
    apply(action, part as usize, facts);
}
fn run_publish_collective_initialization<F>(facts: &mut CollectiveInitFacts, mut apply: F)
where F: FnMut(CollectiveInitStep, usize, &mut CollectiveInitFacts) {
    unsafe { publish_collective_initialization(facts, std::ptr::from_mut(&mut apply).cast(), apply_publish_collective_initialization::<F>) }
}

fn promote_stage_access(env:&mut BTreeMap<String,Root>,program:&Program,facts:&prefix::Facts) {
    let mut control=PromoteStageFacts{roots:env.len()as u64,components:0,access:0,initialized:0};
    let mut roots=env.values_mut();let mut access=None;let mut binding=0;
    run_promote_stage_roots(&mut control, |need, part, control| match need {
        PromoteStageNeed::Root=>{access=match roots.next().unwrap(){Root::Data(current,permission)=>{binding=*current;control.access=*permission as u32;control.components=program.buffers[binding].ty.components.len()as u64;Some(permission)},_=>{control.access=0;None}};},
        PromoteStageNeed::Component=>control.initialized=u32::from(facts.initialized(program,binding,program.buffers[binding].ty.components[part].1)),
        PromoteStageNeed::Promote=>*access.take().unwrap()=Access::InOut,

    });
}
fn parallel_initialized_outputs(b:&Builder<'_>,outputs:&mut Vec<crate::check::compiled_contract::domain::Output>,first:usize,domain:usize,prefix:bool,selection:bool) {
    let mut control=StageWriteInitFacts{writes:b.writes.len()as u64,appends:b.appends.len()as u64,components:0,binding:0,append_output:0,append_count:0,selected:0,access:0,prefix:u32::from(prefix),selection:u32::from(selection),local:0,known:0};
    let mut writes=b.writes.iter();let mut appends=None;let mut words=Vec::new();let mut binding=0;let mut offset=0;
    run_publish_parallel_initialization(&mut control, |need, part, control| match need {
        StageWriteInitNeed::Binding=>{binding=*writes.next().unwrap();control.binding=binding as u64;control.access=b.view_access[&binding]as u32;control.components=b.program.buffers[binding].ty.components.len()as u64;control.selected=words.len()as u64;appends=Some(b.appends.iter());},
        StageWriteInitNeed::Append=>{let(&output,count)=appends.as_mut().unwrap().next().unwrap();control.append_output=output as u64;control.append_count=count.binding as u64;},
        StageWriteInitNeed::Component=>{offset=b.program.buffers[binding].ty.components[part].1;control.local=u32::from(b.initialized.contains(&Position::Element(binding,offset)));},
        StageWriteInitNeed::Known=>control.known=u32::from(prefix::initialized(b.program,&outputs[first..],binding,offset)),
        StageWriteInitNeed::Word=>{words.push(offset);control.selected=words.len()as u64;},
        StageWriteInitNeed::Emit=>outputs.push(crate::check::compiled_contract::domain::Output{binding,domain:Some(domain),words:std::mem::take(&mut words)}),
    });
}
fn collective_initialized_outputs(program:&Program,stages:&[Stage],outputs:&mut Vec<crate::check::compiled_contract::domain::Output>) {
    let mut control=CollectiveInitFacts{stages:stages.len()as u64,components:0,target:0,source:0,count:0,kind:0,prefix:0,target_word:0,count_word:0,offset:0};
    let mut entries=stages.iter();let mut stage=None;let mut ty=None;let mut words=Vec::new();
    run_publish_collective_initialization(&mut control, |step, part, control| match step.need {
        CollectiveInitNeed::Stage=>{let current=entries.next().unwrap();control.prefix=u32::from(current.prefix.is_some());control.kind=match &current.operation{Operation::Map=>0,Operation::Reduce(_)=>1,Operation::CustomReduce(_)=>2,Operation::ScanExclusive(_)=>3,Operation::CustomScan(_)=>4,Operation::StableSort(_)=>5,Operation::Compact(_)=>6,Operation::SegmentedReduce(_)=>7,Operation::CustomSegmentedReduce(_)=>8};stage=Some(current);},
        CollectiveInitNeed::Descriptor=>{
            ty=match &stage.unwrap().operation{
                Operation::Reduce(v)=>{control.target=v.fields.target as u64;control.target_word=v.fields.target_word;Some(&v.ty)},
                Operation::CustomReduce(v)=>{control.target=v.fields.target as u64;control.target_word=v.fields.target_word;Some(&v.ty)},
                Operation::ScanExclusive(v)=>{control.target=v.values.target as u64;control.source=v.values.source as u64;control.target_word=v.values.target_word;Some(&v.ty)},
                Operation::CustomScan(v)=>{control.target=v.values.fields.target as u64;control.source=v.values.fields.source as u64;control.target_word=v.values.fields.target_word;Some(&v.values.ty)},
                Operation::StableSort(v)=>{control.target=v.target as u64;control.source=v.source as u64;control.target_word=0;Some(&program.buffers[v.target].ty)},
                Operation::Compact(v)=>{control.count=v.count as u64;control.count_word=v.count_word;None},
                Operation::SegmentedReduce(v)=>{control.count=v.count.binding as u64;control.count_word=v.count.word;None},
                Operation::CustomSegmentedReduce(v)=>{control.count=v.count.binding as u64;control.count_word=v.count.word;None},
                Operation::Map=>unsafe{std::hint::unreachable_unchecked()},
            };control.components=ty.map_or(0,|ty|ty.components.len())as u64;
        },
        CollectiveInitNeed::Component=>control.offset=ty.unwrap().components[part].1,
        CollectiveInitNeed::Word=>words.push(step.word),
        CollectiveInitNeed::Emit=>{outputs.push(crate::check::compiled_contract::domain::Output{binding:step.binding as usize,domain:match step.flags{1=>Some(step.domain as usize),_=>None},words:std::mem::take(&mut words)});ty.take();stage.take();},

    });
}

type StageReads = BTreeSet<(bool, u32, u32)>;
type StageWrites = BTreeMap<(u32, u32), Option<Box<bounds::Proof>>>;
type StageMemoryRegions = BTreeMap<usize, (StageReads, StageWrites)>;

struct StageAccessCursor<'a> {
    regions: &'a StageMemoryRegions,
    bindings: std::collections::btree_map::Iter<'a, usize, (StageReads, StageWrites)>,
    appends: std::collections::btree_map::Iter<'a, usize, PrefixCount>,
    reads: Option<std::collections::btree_set::Iter<'a, (bool, u32, u32)>>,
    writes: Option<std::collections::btree_map::Keys<'a, (u32, u32), Option<Box<bounds::Proof>>>>,
}

#[allow(dead_code)] // Results produced by bootstrap.function_body.
#[repr(u32)]
enum ParallelAccessIssue { Clear, AppendRead, CrossWrite }

#[repr(C)]
struct ParallelAccessResult { issue: ParallelAccessIssue, binding: usize }

#[repr(C)]
#[derive(Default)]
struct ParallelAccessBinding { binding: usize, present: u32 }

#[repr(C)]
#[derive(Default)]
struct ParallelAccessAppend { output: usize, counter: usize, present: u32 }

#[repr(C)]
#[derive(Default)]
struct ParallelAccessRange { start: u32, end: u32, cross: u32, present: u32 }

#[repr(C)]
struct ParallelAccessHost {
    next_append: unsafe extern "C" fn(*mut std::ffi::c_void) -> ParallelAccessAppend,
    has_reads: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> u32,
    next_binding: unsafe extern "C" fn(*mut std::ffi::c_void) -> ParallelAccessBinding,
    next_region_read: unsafe extern "C" fn(*mut std::ffi::c_void) -> ParallelAccessRange,
    next_region_write: unsafe extern "C" fn(*mut std::ffi::c_void) -> ParallelAccessRange,
}

unsafe extern "C" {
    #[link_name = "bootstrap.function_body::parallel_access"]
    fn parallel_access(context: *mut std::ffi::c_void, host: ParallelAccessHost) -> ParallelAccessResult;
}

unsafe extern "C" fn next_access_append(context: *mut std::ffi::c_void) -> ParallelAccessAppend {
    let cursor = unsafe { &mut *context.cast::<StageAccessCursor<'_>>() };
    match cursor.appends.next() {
        Some((&output, count)) => ParallelAccessAppend { output, counter: count.binding, present: 1 },
        None => ParallelAccessAppend::default(),
    }
}

unsafe extern "C" fn access_has_reads(context: *const std::ffi::c_void, binding: usize) -> u32 {
    let cursor = unsafe { &*context.cast::<StageAccessCursor<'_>>() };
    u32::from(cursor.regions.get(&binding).is_some_and(|(reads, _)| !reads.is_empty()))
}

unsafe extern "C" fn next_access_binding(context: *mut std::ffi::c_void) -> ParallelAccessBinding {
    let cursor = unsafe { &mut *context.cast::<StageAccessCursor<'_>>() };
    let Some((&binding, (reads, writes))) = cursor.bindings.next() else {
        return ParallelAccessBinding::default();
    };
    cursor.reads = Some(reads.iter());
    cursor.writes = Some(writes.keys());
    ParallelAccessBinding { binding, present: 1 }
}

unsafe extern "C" fn next_access_read(context: *mut std::ffi::c_void) -> ParallelAccessRange {
    let cursor = unsafe { &mut *context.cast::<StageAccessCursor<'_>>() };
    match cursor.reads.as_mut().and_then(Iterator::next) {
        Some(&(cross, start, end)) => ParallelAccessRange { start, end, cross: u32::from(cross), present: 1 },
        None => ParallelAccessRange::default(),
    }
}

unsafe extern "C" fn next_access_write(context: *mut std::ffi::c_void) -> ParallelAccessRange {
    let cursor = unsafe { &mut *context.cast::<StageAccessCursor<'_>>() };
    match cursor.writes.as_mut().and_then(Iterator::next) {
        Some(&(start, end)) => ParallelAccessRange { start, end, cross: 0, present: 1 },
        None => ParallelAccessRange::default(),
    }
}

fn parallel_relations(appends: &BTreeMap<usize, PrefixCount>, scopes: &prefix::Scopes, program: &Program,
    d: &Definition, span: Span) -> Result<Vec<PrefixRelation>> {
    let mut entries = appends.iter();
    let mut relations = Vec::new();
    run_parallel_relations(appends.len() as u64, || {
        let (&domain, &count) = entries.next().unwrap();
        prefix::prove(scopes, program, domain, count, &d.source, span)?;
        relations.push(PrefixRelation { domain_region: None, domain, count });
        Ok(())
    })?;
    Ok(relations)
}
fn parallel_write_regions(memory: &StageMemoryRegions) -> BTreeMap<usize, BTreeSet<(u32, u32)>> {
    memory
        .iter()
        .filter(|(_, (_, writes))| !writes.is_empty())
        .map(|(&binding, (_, writes))| (binding, writes.keys().copied().collect()))
        .collect()
}

fn parallel_output(
    program:&Program,facts:&prefix::Facts,binding:usize,access:Access,index:Reg,prefix:bool,selection:bool,
    appends:&BTreeMap<usize,PrefixCount>,elements:&BTreeMap<String,Binding>,memory_regions:&StageMemoryRegions,
)->Option<bounds::Proof> {
    let ty=&program.buffers[binding].ty;
    let mut control=ParallelOutputFacts{items:0,components:0,regions:0,binding:binding as u64,expected_index:index as u64,source_binding:0,source_index:0,append_output:0,append_count:0,access:access as u32,prefix:u32::from(prefix),selection:u32::from(selection),present:0,same_type:0,offset:0,bytes:0,start:0,end:0,stored:0};
    let mut old=None;let mut output=None;let mut value=None;let mut regions=None;let mut stored=None;let mut appending=None;let mut entries=None;let mut element:Option<&OwnedBinding>=None;
    run_produce_parallel_output(&mut control, |need, part, control| match need  {
        ParallelOutputNeed::Old=>{old=facts.elements.get(&binding);control.present=u32::from(old.is_some());},
        ParallelOutputNeed::Atomic=>{output=Some(old.unwrap().clone());control.components=ty.components.len()as u64;control.regions=memory_regions[&binding].1.len()as u64;},
        ParallelOutputNeed::Component=>{
            let(scalar,offset)=ty.components[part];control.offset=offset;control.bytes=scalar.size();
            value=Some(old.unwrap().project(&[part],ty.components.len()));regions=Some(memory_regions[&binding].1.iter());
        },
        ParallelOutputNeed::Region=>{let(&(start,end),proof)=regions.as_mut().unwrap().next().unwrap();control.start=start;control.end=end;control.stored=u32::from(proof.is_some());stored=proof.as_deref();},
        ParallelOutputNeed::Join=>{value.as_mut().unwrap().join(stored.unwrap(),1,None);},
        ParallelOutputNeed::Forget=>{value.as_mut().unwrap().forget_value(&[0],1);},
        ParallelOutputNeed::Assign=>{output.as_mut().unwrap().assign_elements(&[part],ty.components.len(),value.as_ref().unwrap());value.take();regions.take();stored.take();},
        ParallelOutputNeed::Appends=>{control.items=appends.len()as u64;appending=Some(appends.iter());},
        ParallelOutputNeed::Append=>{let(&target,count)=appending.as_mut().unwrap().next().unwrap();control.append_output=target as u64;control.append_count=count.binding as u64;},
        ParallelOutputNeed::Elements=>{appending.take();control.items=elements.len()as u64;entries=Some(elements.values());},
        ParallelOutputNeed::Element=>{
            let candidate=entries.as_mut().unwrap().next().unwrap();element=match candidate {
                Binding::Owned(owner)=>match &owner.place{Place::Element{binding,index,..}=>{control.source_binding=*binding as u64;control.source_index=*index as u64;Some(owner)},_=>None},
                _=>None,
            };control.present=u32::from(element.is_some());
        },
        ParallelOutputNeed::Type=>control.same_type=u32::from(element.unwrap().place.ty()==ty),
        ParallelOutputNeed::Proof=>output=Some(element.unwrap().proof.element_facts(|target|bounds::Proof::default().with_domains(Domains::from([IndexDomain::Data(target)])))),
    });
    output
}

fn parallel_stage_facts(
    program:&Program,facts:&mut prefix::Facts,stage:&mut Stage,access:&BTreeMap<usize,Access>,appends:&BTreeMap<usize,PrefixCount>,
    elements:&BTreeMap<String,Binding>,memory_regions:&StageMemoryRegions,index:Reg,
) {
    let mut control=ParallelEffectsFacts{writes:stage.write_regions.len()as u64,regions:0,guarantees:stage.prefix_guarantees.len()as u64,output:0};
    let mut bindings=stage.write_regions.iter();let mut binding=0;let mut written=None;let mut regions=None;let mut output=None;
    run_publish_parallel_effects(&mut control, |need, part, control| match need  {
        ParallelEffectsNeed::Binding=>{let(&current,words)=bindings.next().unwrap();binding=current;control.regions=words.len()as u64;written=Some(words);regions=Some(words.iter());},
        ParallelEffectsNeed::Output=>{output=parallel_output(program,facts,binding,access[&binding],index,stage.prefix.is_some(),stage.selection.is_some(),appends,elements,memory_regions);control.output=u32::from(output.is_some());},
        ParallelEffectsNeed::Written=>{let &(start,end)=regions.as_mut().unwrap().next().unwrap();facts.written(program,binding,start,end,output.as_ref());},
        ParallelEffectsNeed::Elements=>{
            prefix::append_element_contracts(output.as_ref().unwrap(), binding, &program.buffers[binding].ty,
                true, Some(written.unwrap()), &mut stage.element_guarantees);
        },
        ParallelEffectsNeed::Grant=>facts.grant(stage.prefix_guarantees[part]),
    });
}

fn initialize_parallel(b:&mut Builder<'_>,name:&str,domain:usize,access:Access,index:Reg,facts:&prefix::Facts) {
    
    let mut control=ParallelInitializeFacts{views:b.view_access.len()as u64,components:0,binding:0,domain:domain as u64,access:0,present:0,domain_access:access as u32};
    let mut entries=b.view_access.iter();let mut element=None;let mut binding=0;let mut word=0;
    run_initialize_parallel_environment(&mut control, |need, part, flags, control| match need  {
        ParallelInitializeNeed::Element=>{
            let ty=&b.program.buffers[domain].ty;
            element=Some(Binding::Owned(OwnedBinding{place:records::element_at(ty,domain,index,0,access,flags&1!=0),proof:if flags&2!=0{facts.elements.get(&domain).cloned().unwrap_or_default()}else{bounds::Proof::default()},uniform:false,initialization:None}));
        },
        ParallelInitializeNeed::View|ParallelInitializeNeed::AliasView=>{
            let(&current,&access)=entries.next().unwrap();binding=current;control.binding=current as u64;control.access=access as u32;control.components=b.program.buffers[current].ty.components.len()as u64;
        },
        ParallelInitializeNeed::Component=>{word=b.program.buffers[binding].ty.components[part].1;},
        ParallelInitializeNeed::Initialized=>control.present=u32::from(facts.initialized(b.program,binding,word)),
        ParallelInitializeNeed::Mark=>{b.initialized.insert(Position::Element(binding,word));},
        ParallelInitializeNeed::BindElement=>{b.env.insert(name.to_string(),element.take().unwrap());},
        ParallelInitializeNeed::Reset=>{entries=b.view_access.iter();},
        ParallelInitializeNeed::SameLength=>control.present=u32::from(b.program.same_length(binding,domain)),
        ParallelInitializeNeed::Alias=>{
            let ty=&b.program.buffers[binding].ty;
            b.env.insert(format!("\0{binding}"),Binding::Owned(OwnedBinding{place:records::element_at(ty,binding,index,0,b.view_access[&binding],flags&1!=0),proof:facts.elements.get(&binding).cloned().unwrap_or_default(),uniform:false,initialization:None}));
        },
    });
}

async fn parallel_environment<'a>(
    world:&'a World,input:DomainInput<'_>,statement:&Stmt,name:&str,syntax:&ParallelDomain,
    env:&BTreeMap<String,Root>,program:&'a Program,facts:&prefix::Facts,
    elements:&'a prefix::ElementProofs,scoped:&'a prefix::Scopes,path:&Arc<[DomainSite]>,functions:&mut native_function::Module,
)->Result<(Builder<'a>,usize,Option<PrefixCount>,Option<Selection>,Option<Arc<SourceSite>>,Reg)> {
    let d=&input.owner().definition;let source=syntax.source_view();let mut resumed=0;
    let mut control=ParallelPrepareFacts{present:0,access:0,initialized:0,cpu:u32::from(program.target==Target::Cpu),known_domain:0,domain_count:0,known_selection:0,selection_count:0};
    let mut domain=0;let mut access=Access::Value;let mut prefix=None;let mut selection:Option<Selection>=None;let mut builder:Option<Builder<'a>>=None;let mut operation_source=None;let mut index=0;
    loop {
        let step = run_parallel_prepare(resumed, syntax, &mut control, |step, control| {
            match step.need {
        ParallelPrepareNeed::Root=>match env.get(source.text(step.spelling)) {
            Some(Root::Data(binding,permission))=>{domain=*binding;access=*permission;control.present=1;},
            _=>{control.present=0;},
        },
        ParallelPrepareNeed::Prefix=>{let expression=syntax.child(step.expression);prefix=Some(prefix::resolve(program,env,domain,&expression,d,facts)?);},
        ParallelPrepareNeed::Selection=>{
            let expression=syntax.child(step.expression);let(binding,word,access)=collective_field(program,env,&expression,d,Scalar::Bool)?;selection=Some(Selection{binding,word});control.access=access as u32;
        },
        ParallelPrepareNeed::Initialized=>{let selected=selection.unwrap();control.initialized=u32::from(facts.initialized(program,selected.binding,selected.word));},
        ParallelPrepareNeed::Counts=>{
            let selected=selection.unwrap();let domain=program.buffers[domain].count;let count=program.buffers[selected.binding].count;control.known_domain=u32::from(domain.is_some());control.known_selection=u32::from(count.is_some());if let Some(domain)=domain{control.domain_count=domain;}if let Some(count)=count{control.selection_count=count;}
        },
        ParallelPrepareNeed::Frame=>{let b=builder.as_mut().unwrap();let frame=vec![b.reg(Scalar::U32),b.reg(Scalar::U32)];b.application=Some(application::Context{frame:Some(frame),range:true});},
        ParallelPrepareNeed::Context=>{
            let b=builder.as_mut().unwrap();b.element_facts=Some(elements);b.prefix_facts=Some(scoped);b.source_context=Arc::new(SourceContext{domain_path:path.clone(),..(*b.source_context).clone()});b.functions=std::mem::take(functions);
        },
        ParallelPrepareNeed::Roots=>{builder.as_mut().unwrap().roots(env);},
        ParallelPrepareNeed::Index=>{
            operation_source=input.operation_source(statement.span(),SourceSyntax::Statement,path);let b=builder.as_mut().unwrap();index=b.reg(Scalar::U32);b.code.push(Inst::generated(InstKind::Index(index),Arc::new(GeneratedOrigin{reason:GenerationReason::ParallelIndex,trigger:operation_source.clone().map(GenerationAnchor::Syntax)})));b.global_index=index;
        },
        ParallelPrepareNeed::Refine=>{builder.as_mut().unwrap().refine_parallel_domain();},
        ParallelPrepareNeed::Name=>control.present=u32::from(builder.as_ref().unwrap().env.contains_key(name)),
        ParallelPrepareNeed::Initialize=>initialize_parallel(builder.as_mut().unwrap(),name,domain,access,index,facts),
                _ => unsafe { std::hint::unreachable_unchecked() },
            }
            Ok(())
        })?;
        match step.need {
        ParallelPrepareNeed::BadRoot=>return d.source.fail(statement.span(),"B106",format!("{} 不是数据集参数",source.text(step.spelling))),
        ParallelPrepareNeed::BadSelection=>{
            let expression:Expr=syntax.child(step.expression);return d.source.fail(expression.span(),"B170","where 谓词必须是只读 bool 字段，或当前 inout 独占域的 bool 字段");
        },
        ParallelPrepareNeed::BadCapacity=>{let expression:Expr=syntax.child(step.expression);return d.source.fail(expression.span(),"B187","where 谓词容量不能小于原始域");},
        ParallelPrepareNeed::Builder=>{builder=Some(unsafe{world.call(Builder::domain(world,input,program,domain)).await}?);resumed=1;},
        ParallelPrepareNeed::BadName=>return d.source.fail(statement.span(),"B107","迭代变量不能覆盖参数"),
        ParallelPrepareNeed::Complete=>return Ok((builder.take().unwrap(),domain,prefix,selection,operation_source,index)),
            _ => unsafe { std::hint::unreachable_unchecked() },
        }
    }
}

unsafe extern "C" fn apply_stage_root<F>(
    context: *mut std::ffi::c_void, query: StageRootQuery, spelling: crate::syntax::wire::Text,
) -> u32
where F: FnMut(StageRootQuery, crate::syntax::wire::Text) -> u32 {
    let query_root = unsafe { &mut *context.cast::<F>() };
    query_root(query, spelling)
}

fn inspect_stage_root<F>(arg: &Expr, mut query: F) -> StageRootRequest
where F: FnMut(StageRootQuery, crate::syntax::wire::Text) -> u32 {
    unsafe { route_stage_root(arg.signature_node(), std::ptr::from_mut(&mut query).cast(), apply_stage_root::<F>) }
}

async fn stage_root(
    world: &World,
    instance: &crate::generics::Instance,
    env: &BTreeMap<String, Root>,
    program: &Program,
    arg: &Expr,
    domain_path: &Arc<[DomainSite]>,
) -> Result<Root> {
    let d = &instance.definition;
    let source = arg.source_view();
    let mut name = "";
    let mut bound = None;
    let mut value = None;
    let mut key = None;
    let root = inspect_stage_root(arg, |query, spelling| {
        match query {
            StageRootQuery::Binding => {
                name = source.text(spelling);
                bound = env.get(name);
                u32::from(bound.is_some())
            }
            StageRootQuery::Scope => {
                value = instance.bindings.value(name);
                u32::from(value.is_some())
            }
            StageRootQuery::Constant => {
                key = world.resolve(name, &d.module, &d.imports, true).unique();
                u32::from(key.as_ref().is_some_and(|key| world.functions[key].function.kind() == FunctionKind::Constant))
            }
        }
    });
    let reference = || operation_source(instance, arg.span(), SourceSyntax::Expression, domain_path);
    match root.need {
        StageRootNeed::Bound => Ok(bound.unwrap().clone().reference_literal(reference)),
        StageRootNeed::ScopeValue => Ok(Root::Literal(Ty::scalar(Scalar::U32), vec![Bits::from(value.unwrap())], None).reference_literal(reference)),
        StageRootNeed::Constant => {
            let key = key.unwrap();
            let constant = unsafe { world.call(constant::evaluate(world, &key, &[])).await }?;
            let (ty, words, origin) = constant.value.clone();
            Ok(Root::Literal(ty, words, origin).reference_literal(reference))
        }
        StageRootNeed::Unknown => d.source.fail(arg.span(), "B113", format!("未知参数或 const {name}")),
        StageRootNeed::StaticU32 => Ok(Root::Literal(Ty::scalar(Scalar::U32), vec![Bits::from(root.bits)], None)),
        StageRootNeed::Number => {
            let (ty, bits) = number(&d.source, arg.span(), source.text(root.spelling))?;
            Ok(Root::Literal(ty, vec![bits], None))
        }
        StageRootNeed::Expression => unsafe {
            world.call(constant::stage_expression(world, instance, env, program, arg, None, domain_path)).await
        },
    }
}


fn collective_field(
    program: &Program,
    env: &BTreeMap<String, Root>,
    expr: &Expr,
    d: &Definition,
    scalar: Scalar,
) -> Result<(usize, u32, Access)> {
    let (binding, word, access, ty) = collective_value_field(program, env, expr, d)?;
    if ty != Ty::scalar(scalar) {
        return d
            .source
            .fail(expr.span(), "B175", format!("集合运算字段需要 {scalar:?}"));
    }
    Ok((binding, word, access))
}
fn collective_root<'a>(
    program: &'a Program, env: &BTreeMap<String, Root>, name: &str, d: &Definition, span: Span,
) -> Result<(usize, Access, &'a Ty)> {
    let Some(Root::Data(binding, access)) = env.get(name) else {
        return d.source.fail(span, "B173", "未知集合运算数据集");
    };
    Ok((*binding, *access, &program.buffers[*binding].ty))
}
#[repr(C)]struct CollectiveFieldSyntax {member:u32,named:u32,name:crate::syntax::wire::Text}
#[repr(C)]struct CollectiveProjectionHost {
 root:unsafe extern "C" fn(*mut std::ffi::c_void,u64)->u32,
 field:unsafe extern "C" fn(*mut std::ffi::c_void,crate::syntax::wire::Text)->u32,
}
#[repr(u32)]enum CollectivePrefixKind {Plain,Arity,Prefix,WrongName}
#[repr(C)]struct CollectivePrefixInput {kind:CollectivePrefixKind,root:u64,count:u64,name:crate::syntax::wire::Text}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::collective_field_syntax"]fn collective_field_syntax(source:crate::syntax::wire::SignatureNode)->CollectiveFieldSyntax;
 #[link_name="bootstrap.function_body::collective_project"]fn collective_project(source:crate::syntax::wire::SignatureNode,context:*mut std::ffi::c_void,host:CollectiveProjectionHost)->u32;
 #[link_name="bootstrap.function_body::collective_prefix_input"]fn collective_prefix_input(source:crate::syntax::wire::SignatureNode)->CollectivePrefixInput;
 #[link_name="bootstrap.function_body::collective_read_access"]fn collective_read_access(access:Access,components:u64,context:*const std::ffi::c_void,initialized:unsafe extern "C" fn(*const std::ffi::c_void,u64)->u32)->Access;
}
struct CollectiveProjection<'a,'s,R,F> {
 source:crate::syntax::SourceView<'s>,definition:&'s Definition,span:Span,
 root:Option<F>,value:Option<Result<(usize,u32,Access,&'a Ty,R)>>,
}
unsafe extern "C" fn collective_projection_root<'a,R,F>(context:*mut std::ffi::c_void,offset:u64)->u32
where F:FnOnce(&Expr)->Result<(usize,u32,Access,&'a Ty,R)> {
 let context=unsafe {&mut *context.cast::<CollectiveProjection<'a,'_,R,F>>()};
 context.value=Some(context.root.take().unwrap()(&context.source.node(offset)));
 u32::from(context.value.as_ref().unwrap().is_ok())
}
unsafe extern "C" fn collective_projection_field<'a,R,F>(context:*mut std::ffi::c_void,field:crate::syntax::wire::Text)->u32 {
 let context=unsafe {&mut *context.cast::<CollectiveProjection<'a,'_,R,F>>()};
 context.value=Some(context.value.take().unwrap().and_then(|(binding,word,access,ty,result)| {
  let Some((offset,ty))=ty.field(context.source.text(field))else{return context.definition.source.fail(context.span,"B174","未知集合运算字段");};
  Ok((binding,word+offset,access,ty,result))
 }));
 u32::from(context.value.as_ref().unwrap().is_ok())
}
fn collective_projection<'a,R,F>(expr:&Expr,d:&Definition,span:Span,root:F)->Result<(usize,u32,Access,&'a Ty,R)>
where F:FnOnce(&Expr)->Result<(usize,u32,Access,&'a Ty,R)> {
 let mut context:CollectiveProjection<'a,'_,R,F>=CollectiveProjection {source:expr.source_view(),definition:d,span,root:Some(root),value:None};
 unsafe {collective_project(expr.signature_node(),(&mut context as *mut CollectiveProjection<'a,'_,R,F>).cast(),CollectiveProjectionHost {root:collective_projection_root::<R,F>,field:collective_projection_field::<R,F>})};
 context.value.take().unwrap()
}
fn collective_value_field(program:&Program,env:&BTreeMap<String,Root>,expr:&Expr,d:&Definition)->Result<(usize,u32,Access,Ty)> {
 if unsafe {collective_field_syntax(expr.signature_node())}.member==0 {
  return d.source.fail(expr.span(),"B172","集合运算参数必须是 dataset.field");
 }
 let (binding,word,access,ty,())=collective_projection(expr,d,expr.span(),|base| {
  let source=unsafe {collective_field_syntax(base.signature_node())};
  if source.named==0 {return d.source.fail(expr.span(),"B172","集合运算参数必须是命名数据集字段");}
  let (binding,access,ty)=collective_root(program,env,base.source_view().text(source.name),d,expr.span())?;
  Ok((binding,0,access,ty,()))
 })?;
 Ok((binding,word,access,ty.clone()))
}

use crate::syntax::wire::DeclaredArgumentForm;

fn declared_argument_form(ty: &crate::syntax::Type) -> DeclaredArgumentForm {
    unsafe { crate::syntax::wire::declared_argument_form(ty.signature_node()) }
}

pub(crate) fn validate_signature(d: &Definition) -> Result<()> {
    use crate::syntax::wire::{SignatureErrorKind as Kind, signature_error};

    let domain = u32::from(d.execution == crate::frontend::Requirement::Domain);
    let error = unsafe { signature_error(d.function.signature_node(), domain) };
    let (code, message) = match error.kind {
        Kind::Valid => return Ok(()),
        Kind::CAbi => ("B263", "extern C 需要 on cpu 普通C签名，只接收普通值及 read／write／inout／atomic 位置；from导入是无正文的固定符号，B定义可实例化，输入可声明 requires nonzero，输出可声明 ensures initialized，不透明内存效果可声明 ensures memory"),
        Kind::OwnedResult => ("B224", "拥有的 dataset 返回属于普通 CPU 应用函数，借用与并行实例不转移资源所有权"),
        Kind::MissingTile => ("B207", "cooperative 接口需要至少一个 tile<T> 借用来声明块范围"),
        Kind::OwnedParameter => ("B224", "拥有聚合参数只支持普通CPU函数"),
        Kind::Acceleration => ("B182", "acceleration 必须是 GPU 函数的 read 资源"),
        Kind::DatasetAccess => ("B120", "普通函数dataset参数支持read／write／inout／atomic；仅CPU应用函数可按值取得所有权"),
        Kind::TextureAccess => ("B239", "texture2d／texture3d 必须是 read 借用参数"),
        Kind::TileAccess => ("B207", "tile<T> 只能是 cooperative 的只读或 atomic 借用参数"),
    };
    let span = Span { start: error.span.start as usize, end: error.span.end as usize };
    d.source.fail(span, code, message)
}

pub(crate) async fn check_function(world: &World, instance: &crate::generics::Instance) -> Result<()> {
    let function = &instance.definition.function;
    match unsafe { checked_dispatch(function.signature_node()) } {
        CheckedDispatch::Constant => {
            unsafe { world.call(evaluate_constant(world, &instance.name, &[])).await }.map(|_| ())
        }
        CheckedDispatch::Native => unsafe { world.call(native_function::check(world, instance)).await },
        CheckedDispatch::Body => unsafe {
            world.call(checked_function(world, instance, function.target(), None, native_function::Module::default())).await
        }.map(|_| ()),
    }
}
struct CheckedContext {
    program: Arc<Program>,
    output_scopes: usize,
    task_completions: BTreeMap<TaskCompletionSource, Vec<(Ty, [Reg; 2])>>,
}
struct CheckedFunction {
    context: CheckedContext,
    body: FunctionBody,
    returned: Option<returns::Returned>,
    inputs: Vec<Reg>,
    written: Vec<Option<returns::Returned>>,
    contracts: BTreeSet<(ContractKind, ContractPredicate)>,
    residency: residency::Inputs,
    view_model: view_contracts::Function,
    initialization:Option<Vec<address::Initialization>>,
    functions: native_function::Module,
}
use function_inputs::{function_parameters, function_program};

#[allow(dead_code)]
#[repr(u32)]
enum CheckedDispatch { Constant, Native, Body }
#[allow(dead_code)]
#[repr(u32)]
enum CheckedProgramNeed { Program, Prefixes, Builder }
#[repr(C)]
struct CheckedProgramStep { phase: u32, need: CheckedProgramNeed }
#[allow(dead_code)]
#[repr(u32)]
enum CheckedBodyNeed { Context, Views, Parameters, Result, Layout, ReturnInputs, Body, Finish }
#[repr(C)]
struct CheckedBodyStep { phase: u32, need: CheckedBodyNeed }
#[repr(C)]
struct CheckedBodyFacts { application: u32, never: u32, result_name: *const u8, result_length: u64 }
#[allow(dead_code)]
#[repr(u32)]
enum CheckedFinishNeed { NormalizeReturn, InspectWritten, NormalizeWritten, Outputs, Canonical, Publish }
#[repr(C)]
struct CheckedFinishStep { phase: u32, need: CheckedFinishNeed, index: usize }

unsafe extern "C" {
    #[link_name = "bootstrap.function_body::checked_dispatch"]
    fn checked_dispatch(declaration: crate::syntax::wire::SignatureNode) -> CheckedDispatch;
    #[link_name = "bootstrap.function_body::checked_program_step"]
    fn checked_program_step(phase: u32) -> CheckedProgramStep;
    #[link_name = "bootstrap.function_body::checked_prefixes"]
    fn checked_prefixes(declaration: crate::syntax::wire::SignatureNode, context: *mut std::ffi::c_void,
        bind: unsafe extern "C" fn(*mut std::ffi::c_void, crate::syntax::wire::PrefixPredicate, crate::syntax::wire::Span) -> u32);
    #[link_name = "bootstrap.function_body::checked_body_step"]
    fn checked_body_step(phase: u32, facts: CheckedBodyFacts) -> CheckedBodyStep;
    #[link_name = "bootstrap.function_body::checked_finish_step"]
    fn checked_finish_step(phase: u32, index: usize, returned: u32, written: usize, present: u32) -> CheckedFinishStep;
}

struct CheckedPrefixes<'a> {
    definition: &'a Definition,
    program: &'a Program,
    relations: Vec<PrefixRelation>,
    result: Result<()>,
}

unsafe extern "C" fn bind_checked_prefix(
    context: *mut std::ffi::c_void,
    predicate: crate::syntax::wire::PrefixPredicate,
    span: crate::syntax::wire::Span,
) -> u32 {
    let context = unsafe { &mut *context.cast::<CheckedPrefixes<'_>>() };
    let source = context.definition.function.source_view();
    let span = Span { start: span.start as usize, end: span.end as usize };
    match prefix::required_relation(context.program, context.definition,
        source.text(predicate.data), source.text(predicate.count), source.text(predicate.field), span)
    {
        Ok(relation) => {
            context.relations.push(relation);
            1
        }
        Err(error) => {
            context.result = Err(error);
            0
        }
    }
}

async fn checked_function(
    world: &World,
    instance: &crate::generics::Instance,
    target: Target,
    mut application: Option<application::Context>,
    mut functions: native_function::Module,
) -> Result<Box<CheckedFunction>> {
    let _required_scope = bounds::required_scope();
    let name = &instance.name;
    let d = &instance.definition;
    let span = d.function.span();
    let source: (&Source, &str, &crate::names::Imports) = (&d.source, &d.module, &d.imports);
    let mut bound_parameters = Vec::new();
    let mut program = None;
    let mut phase = 0;
    let program = loop {
        let step = unsafe { checked_program_step(phase) };
        phase = step.phase;
        match step.need {
            CheckedProgramNeed::Program => {
                program = Some(unsafe { world.call(function_program(
                    world, name, instance.parameters(world), (source.0, source.1, source.2, d.function.kind()),
                    target, d.source_origin(), |parameter| bound_parameters.push(parameter),
                )).await }?);
            }
            CheckedProgramNeed::Prefixes => {
                let program = program.as_mut().unwrap();
                let mut context = CheckedPrefixes { definition: d, program, relations: Vec::new(), result: Ok(()) };
                unsafe { checked_prefixes(d.function.signature_node(), std::ptr::from_mut(&mut context).cast(), bind_checked_prefix) };
                context.result?;
                program.prefix_requirements = context.relations;
            }
            CheckedProgramNeed::Builder => break Arc::new(program.unwrap()),
        }
    };

    let signature = Arc::new(native_function::InstanceSignature::new(bound_parameters));
    if application.is_some() {
        functions.publish_signature(name, &signature);
    }
    let mut b = Box::new(unsafe { world.call(Builder::new(world, instance, &program, 0, Some(name))).await }?);
    let has_application = u32::from(application.is_some());
    let mut functions = Some(functions);
    let mut abi = None;
    let mut result_name: Option<&TypeName> = None;
    let mut never = 0;
    let mut layout = None;
    let mut result = None;
    let mut body_models = None;
    let mut phase = 0;
    loop {
        let bytes = result_name.as_ref().map_or(&[][..], |name| name.name.as_bytes());
        let control = CheckedBodyFacts {
            application: has_application, never, result_name: bytes.as_ptr(), result_length: bytes.len() as u64,
        };
        let step = unsafe { checked_body_step(phase, control) };
        phase = step.phase;
        match step.need {
            CheckedBodyNeed::Context => {
                b.in_function = true;
                b.application = application.take();
                b.functions = functions.take().unwrap();
            }
            CheckedBodyNeed::Views => b.view_uses = view_liveness::State::new(world, instance),
            CheckedBodyNeed::Parameters => {
                abi = Some(unsafe { world.call(function_parameters(
                    &mut b, instance, name, &signature.parameters,
                )).await }?);
            }
            CheckedBodyNeed::Result => {
                let ty = unsafe { world.call(signature.result(world, instance)).await }?;
                never = u32::from(ty.is_never());
                result_name = Some(ty);
            }
            CheckedBodyNeed::Layout => {
                layout = Some(unsafe { world.call(b.storage_layout(result_name.unwrap(), span)).await }?);
            }
            CheckedBodyNeed::ReturnInputs => {
                result = layout.as_ref().map(|layout| layout.storage().into_owned());
                let (parameters, inputs, _) = abi.as_mut().unwrap();
                function_inputs::return_inputs(&mut b, d.function.c_abi(), result.as_ref(), parameters, inputs);
            }
            CheckedBodyNeed::Body => {
                body_models = Some(unsafe { world.call(b.function_body(
                    instance, result_name.unwrap(), layout.take(), d.function.body().as_ref().unwrap(),
                )).await }?);
            }
            CheckedBodyNeed::Finish => {
                let (parameters, inputs, output_contracts) = abi.unwrap();
                let (returned, written) = body_models.unwrap();
                return unsafe { world.call(finish_checked_function(
                    b, program.clone(), name, span, d.source_origin(), result, parameters, inputs,
                    output_contracts, returned, written,
                )).await };
            }
        }
    }
}

#[inline(never)]
async fn finish_checked_function(
    mut b: Box<Builder<'_>>,
    program: Arc<Program>,
    name: &str,
    span: Span,
    source_origin:Option<SourceOrigin>,
    result:Option<Ty>,
    parameters: Vec<CallParameter>,
    inputs: Vec<Reg>,
    output_contracts: BTreeSet<(ContractKind, ContractPredicate)>,
    mut returned: Option<returns::Returned>,
    mut written: Vec<Option<returns::Returned>>,
) -> Result<Box<CheckedFunction>> {
    let mut outputs = Vec::new();
    let mut canonical = None;
    let mut phase = 0;
    let mut index = 0;
    let mut present = 0;
    let (returned, semantic_inputs, written, initialization) = loop {
        let step = unsafe { checked_finish_step(phase, index, u32::from(returned.is_some()), written.len(), present) };
        phase = step.phase;
        index = step.index;
        match step.need {
            CheckedFinishNeed::NormalizeReturn => {
                unsafe { b.world.call(b.normalize_element_facts(returned.as_mut().unwrap(), span)).await }?;
            }
            CheckedFinishNeed::InspectWritten => present = u32::from(written[index].is_some()),
            CheckedFinishNeed::NormalizeWritten => {
                unsafe { b.world.call(b.normalize_element_facts(written[index].as_mut().unwrap(), span)).await }?;
            }
            CheckedFinishNeed::Outputs => outputs = returned.as_ref().unwrap().registers(),
            CheckedFinishNeed::Canonical => {
                canonical = Some(unsafe { b.world.call(native_function::canonical(
                    &mut b, returned.take(), &inputs, &parameters, std::mem::take(&mut written),
                )).await }?);
            }
            CheckedFinishNeed::Publish => break canonical.unwrap(),
        }
    };
    let body = FunctionBody {
        fallible: false,
        name: name.to_string(),
        source_origin,
        parameters,
        result,
        body: ValueCode {
            entry_origin: None,
            generated_origin: None,
            registers: b.registers,
            locals: b.locals,
            code: b.code,
            inputs,
            outputs,
        },
    };
    Ok(Box::new(CheckedFunction {
        context: CheckedContext { program, output_scopes: b.output_scopes, task_completions: b.task_completions },
        body,
        returned,
        inputs: semantic_inputs,
        written,
        contracts: output_contracts,
        residency: b.residency,
        view_model: b.view_model,
        initialization,
        functions: b.functions,
    }))
}
#[repr(u32)]
enum LiteralError { None, Integer, Float, NonFinite, NegativeRange }
#[repr(C)]
struct SourceLiteral { bits: Bits, scalar: u32, error: LiteralError }
unsafe extern "C" {
    #[link_name = "bootstrap.numeric_literal::decode"]
    fn decode_literal(bytes: *const u8, length: u64, negative: u32) -> SourceLiteral;
}
fn read_literal(source: &Source, span: Span, text: &str, negative: bool) -> Result<(Ty, Bits)> {
    let value = unsafe { decode_literal(text.as_ptr(), text.len() as u64, u32::from(negative)) };
    finish_literal(source, span, text, value)
}

fn finish_literal(source: &Source, span: Span, text: &str, value: SourceLiteral) -> Result<(Ty, Bits)> {
    let scalar = operators::SCALARS[value.scalar as usize];
    match value.error {
        LiteralError::None => Ok((Ty::scalar(scalar), value.bits)),
        LiteralError::Integer => source.fail(span, "B123", format!("非法 {} 常量 {text}", scalar.name())),
        LiteralError::Float => source.fail(span, "B121", format!("非法 {} 常量 {text}", scalar.name())),
        LiteralError::NonFinite => source.fail(span, "B122", format!("浮点常量超出有限 {} 范围", scalar.name())),
        LiteralError::NegativeRange => source.fail(span, "B180", "负整数字面量超出其有符号类型范围"),
    }
}

fn number(source: &Source, span: Span, n: &str) -> Result<(Ty, Bits)> {
    read_literal(source, span, n, false)
}
// 原检查事实只保持到该Call的真实失败出口，不进入资源ABI或执行映像。
#[derive(Clone)]
pub(crate) enum FailureContinuation {
    Return,
    Scope(Box<FailureScope>),
    Cleanup(usize),
}
#[derive(Clone)]
pub struct FailureScope {
    env: BTreeMap<String, Binding>,
    path: bounds::Clause,
    initialized: BTreeSet<Position>,
    scope: LexicalScope,
    source_definition: Option<Arc<SourceOrigin>>,
    source_context: Arc<SourceContext>,
    source_site: Option<Arc<SourceSite>>,
    binding_uses: BindingUses,
    frame: Option<Vec<Reg>>,
    domain: usize,
    control_uniform: bool,
    calls: Vec<String>,
    consumed: Vec<Place>,
    task_outputs: Vec<native_function::TaskCompletionOutput>,
}
impl std::fmt::Debug for FailureScope {
    fn fmt(&self,f:&mut std::fmt::Formatter<'_>)->std::fmt::Result{f.write_str("FailureScope")}
}
impl std::fmt::Debug for FailureContinuation {
    fn fmt(&self,f:&mut std::fmt::Formatter<'_>)->std::fmt::Result {
        match self {
            Self::Return=>f.write_str("Return"),
            Self::Scope(_)=>f.write_str("Scope"),
            Self::Cleanup(slot)=>f.debug_tuple("Cleanup").field(slot).finish(),
        }
    }
}
#[derive(Clone,Copy)]
enum PendingError { Group(usize), Exit(usize) }
impl PendingError {
    fn slot(self)->usize {match self {Self::Group(slot)|Self::Exit(slot)=>slot}}
}
// A generated domain reads its real captured signature and original statement.
// It is not another source declaration or an AST owned by the checker.
#[derive(Clone)]
enum LexicalScope {
    Function(crate::generics::Instance),
    Parallel {
        owner: crate::generics::Instance,
        parameters: Arc<[Param]>,
        statement: Stmt,
        site: Option<Arc<SourceSite>>,
    },
    Values {
        source: Source, module: String, imports: crate::names::Imports,
        bindings: Arc<crate::generics::Bindings>, span: Span,
        parameters:Arc<[Param]>,source_definition:Option<Arc<SourceOrigin>>,source_context:Arc<SourceContext>,
    },
}
enum ScopeParameter<'a> {
    Declaration(&'a crate::generics::Instance, crate::syntax::Param),
    Bound(&'a Param),
}
impl ScopeParameter<'_> {
    fn name(&self)->&str {match self {Self::Declaration(_,p)=>p.name(),Self::Bound(p)=>&p.name}}
    fn access(&self)->Access {match self {Self::Declaration(_,p)=>p.access(),Self::Bound(p)=>p.access}}
    fn span(&self)->Span {match self {Self::Declaration(_,p)=>p.span(),Self::Bound(p)=>p.span}}
    async fn bound(&self,world:&World)->Result<Param> {
        match self {Self::Declaration(instance,p)=>unsafe { world.call(instance.parameter(world,p.clone())).await },Self::Bound(p)=>Ok((*p).clone())}
    }
}
impl LexicalScope {
    fn function(&self) -> Option<&crate::generics::Instance> {
        match self {Self::Function(instance)=>Some(instance),Self::Parallel{..}|Self::Values{..}=>None}
    }
    fn source(&self)->&Source {
        match self {Self::Function(instance)|Self::Parallel{owner:instance,..}=>&instance.definition.source,Self::Values{source,..}=>source}
    }
    fn module(&self)->&str {
        match self {Self::Function(instance)|Self::Parallel{owner:instance,..}=>&instance.definition.module,Self::Values{module,..}=>module}
    }
    fn imports(&self)->&crate::names::Imports {
        match self {Self::Function(instance)|Self::Parallel{owner:instance,..}=>&instance.definition.imports,Self::Values{imports,..}=>imports}
    }
    fn bindings(&self)->&Arc<crate::generics::Bindings> {
        match self {Self::Function(instance)|Self::Parallel{owner:instance,..}=>&instance.bindings,Self::Values{bindings,..}=>bindings}
    }
    fn span(&self)->Span {
        match self {Self::Function(instance)=>instance.definition.function.span(),Self::Parallel{statement,..}=>statement.span(),Self::Values{span,..}=>*span}
    }
    fn parameters(&self)->impl Iterator<Item=ScopeParameter<'_>> {
        let declaration=self.function().map(|instance|(instance,instance.definition.function.params()));
        let bound=match self {Self::Parallel{parameters,..}|Self::Values{parameters,..}=>Some(parameters.as_ref()),_=>None};
        declaration.into_iter().flat_map(|(instance,parameters)|parameters.into_iter().map(move|p|ScopeParameter::Declaration(instance,p)))
            .chain(bound.into_iter().flat_map(|parameters|parameters.iter().map(ScopeParameter::Bound)))
    }
    fn body(&self)->Option<Block> {
        self.function().and_then(|instance|instance.definition.function.body())
    }
    fn execution(&self)->crate::frontend::Requirement {
        match self {Self::Function(instance)=>instance.definition.execution,Self::Parallel{..}=>crate::frontend::Requirement::Domain,
            Self::Values{..}=>crate::frontend::Requirement::Invocation}
    }
    fn syntax_context(&self,instance:Option<&str>)->(Option<Arc<SourceOrigin>>,Arc<SourceContext>) {
        match self {
            Self::Function(function)=>function.definition.syntax_context(instance),
            Self::Parallel{site:Some(site),..}=>(Some(site.origin.clone()),site.context.clone()),
            Self::Values{source_definition,source_context,..}=>(source_definition.clone(),source_context.clone()),
            Self::Parallel{site:None,..}=>(None,Arc::new(SourceContext{
                instance:None,inlined_at:Box::default(),domain_path:Arc::from([])})),
        }
    }
}

struct Builder<'a> {
    residency: residency::Inputs,
    view_model: view_contracts::Function,
    application: Option<application::Context>,
    pending_error: Option<PendingError>,
    task_completions: BTreeMap<TaskCompletionSource, Vec<(Ty, [Reg; 2])>>,
    task_return_source: Option<[Reg;2]>,
    functions: native_function::Module,
    world: &'a World,
    scope: LexicalScope,
    program: &'a Program,
    element_facts: Option<&'a ElementProofs>,
    prefix_facts: Option<&'a prefix::Scopes>,
    domain: usize,
    element_domains: BTreeSet<usize>,
    env: BTreeMap<String, Binding>,
    path: bounds::Clause,
    registers: Vec<Scalar>,
    locals: BTreeMap<usize, Ty>,
    code: Vec<Inst>,
    source_definition: Option<Arc<SourceOrigin>>,
    source_context: Arc<SourceContext>,
    source_site: Option<Arc<SourceSite>>,
    global_index: Reg,
    reads: BTreeSet<usize>,
    writes: BTreeSet<usize>,
    cross_access: BTreeSet<usize>,
    memory_regions: BTreeMap<usize, (BTreeSet<(bool, u32, u32)>, BTreeMap<(u32, u32), Option<Box<bounds::Proof>>>)>,
    view_access: BTreeMap<usize, Access>,
    initialized: BTreeSet<Position>,
    output_scopes: usize,
    control_uniform: bool,
    loop_depth: usize,
    block_depth: usize,
    in_function: bool,
    flow: Flow,
    loop_contexts: Vec<LoopContext>,
    return_context: Option<returns::ReturnContext>,
    cooperative_root: Option<usize>,
    calls: Vec<String>,
    iterators: Vec<Option<(String, usize, Value)>>,
    binding_uses: BindingUses,
    view_uses: view_liveness::State,
    tiles: Vec<CheckedTile>,
    appends: BTreeMap<usize, PrefixCount>,
    prefix: Option<PrefixCount>,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct NativeEmitter {
    context: *mut std::ffi::c_void,
    output: *mut InstKind,
    reg: unsafe extern "C" fn(*mut std::ffi::c_void, Scalar) -> Reg,
    emit: unsafe extern "C" fn(*mut std::ffi::c_void, *mut InstKind),
}

impl NativeEmitter {
    fn new(builder: *mut Builder<'_>, output: *mut InstKind) -> Self {
        Self { context: builder.cast(), output, reg: Builder::native_register, emit: Builder::native_emit }
    }
}

impl<'a> Builder<'a> {
    fn task_completion(&self, source:TaskCompletionSource, result:&Ty) -> Option<[Reg;2]> {
        self.task_completions.get(&source)?.iter().find(|(ty,_)|ty==result).map(|(_,address)|*address)
    }
    fn task_completion_layout(&self,result:&Ty,span:Span)->Result<Ty> {
        result.task_completion().ok_or_else(||Diagnostic{
            source:self.scope.source().clone(),span,code:"B224",message:"任务完成布局过大".into(),
        })
    }
    #[inline(never)]
    async fn new(
        world: &'a World,
        instance: &crate::generics::Instance,
        program: &'a Program,
        domain: usize,
        source_instance: Option<&str>,
    ) -> Result<Self> {
        let scope = LexicalScope::Function(instance.clone());
        let definition = &instance.definition;
        let binding_uses = unsafe { world.call(collect_binding_uses(
            world, &scope, definition.function.body().as_ref().unwrap(),
        )).await }?;
        let (source_definition, source_context) = definition.syntax_context(source_instance);
        Ok(Self::from_checked(world,&scope,program,domain,source_definition,source_context,binding_uses))
    }
    async fn domain(world:&'a World,input:DomainInput<'_>,program:&'a Program,domain_index:usize)->Result<Self> {
        match input {
            DomainInput::Declaration { instance, .. }=>unsafe { world.call(Self::new(world,instance,program,domain_index,Some(&instance.name))).await },
            DomainInput::Parallel{owner,parameters,statement,domain,body,site,..}=>{
                let scope=LexicalScope::Parallel{owner:owner.clone(),parameters:(*parameters).clone(),statement:statement.clone(),site:(*site).clone()};
                let binding_uses = unsafe { world.call(effects::collect_parallel_binding_uses(
                    world, &scope, statement, domain, body,
                )).await }?;
                let(origin,context)=input.syntax_context();
                Ok(Self::from_checked(world,&scope,program,domain_index,origin,context,binding_uses))
            }
        }
    }
    fn expression(
        world: &'a World, program: &'a Program, source: &Source, module: &str, imports: &crate::names::Imports,
        bindings: Arc<crate::generics::Bindings>, span: Span,
    ) -> Self {
        let scope = LexicalScope::Values {
            source: source.clone(), module: module.into(), imports: imports.clone(), bindings, span,
            parameters:Arc::from([]),source_definition:None,
            source_context:Arc::new(SourceContext{instance:None,inlined_at:Box::default(),domain_path:Arc::from([])}),
        };
        let (source_definition, source_context) = scope.syntax_context(None);
        Self::from_checked(world, &scope, program, 0, source_definition, source_context, BindingUses::default())
    }
    fn from_checked(
        world: &'a World,
        scope: &LexicalScope,
        program: &'a Program,
        domain: usize,
        source_definition: Option<Arc<SourceOrigin>>,
        source_context: Arc<SourceContext>,
        binding_uses: BindingUses,
    )->Self {
        Self {
            residency: residency::Inputs::default(),
            view_model: view_contracts::Function::default(),
            application: None,
            pending_error: None,
            task_completions: BTreeMap::new(),
            task_return_source: None,
            functions: native_function::Module::default(),
            world,
            scope: scope.clone(),
            program,
            element_facts: None,
            prefix_facts: None,
            domain,
            element_domains: BTreeSet::from([domain]),
            env: BTreeMap::new(),
            path: bounds::Clause::default(),
            registers: Vec::new(),
            locals: BTreeMap::new(),
            code: Vec::new(),
            source_definition,
            source_context,
            source_site: None,
            global_index: usize::MAX,
            reads: BTreeSet::new(),
            writes: BTreeSet::new(),
            cross_access: BTreeSet::new(),
            memory_regions: BTreeMap::new(),
            view_access: BTreeMap::new(),
            initialized: BTreeSet::new(),
            // Reference parameters already own 0..params.len(); dataset and
            // inline output origins share this allocator after that range.
            output_scopes: scope.parameters().count(),
            control_uniform: true,
            loop_depth: 0,
            block_depth: 0,
            in_function: false,
            flow: Flow::NEXT,
            loop_contexts: Vec::new(),
            return_context: None,
            cooperative_root: None,
            calls: Vec::new(),
            iterators: Vec::new(),
            binding_uses,
            view_uses: view_liveness::State::default(),
            tiles: Vec::new(),
            appends: BTreeMap::new(),
            prefix: None,
        }
    }
    fn application_entry(&self) -> bool {
        self.application.as_ref().is_some_and(|context| !context.range)
    }
    fn failure_scope(&self,consumed:Vec<Place>)->Option<Box<FailureScope>> {
        let owns=self.env.values().any(|binding|match binding {
            Binding::ApplicationData(data)=>data.ownership.may_own() || data.owns_write_elements()
                || data.returns_loan_on_error(),
            Binding::OwnedValue(value)=>value.ownership.may_own(),
            _=>false,
        });
        if !owns && !consumed.iter().any(|place| self.borrowed_element_storage(place)) {
            return None;
        }
        Some(Box::new(FailureScope {
            env:self.env.clone(),path:self.path.clone(),initialized:self.initialized.clone(),
            scope:self.scope.clone(),source_definition:self.source_definition.clone(),
            source_context:self.source_context.clone(),source_site:self.source_site.clone(),
            binding_uses:self.binding_uses.clone(),frame:self.application.as_ref().unwrap().frame.clone(),
            domain:self.domain,control_uniform:self.control_uniform,calls:self.calls.clone(),consumed,
            task_outputs:Vec::new(),
        }))
    }
    fn failure_continuation(&self,consumed:Vec<Place>)->Option<FailureContinuation> {
        Some(if let Some(error)=self.pending_error {FailureContinuation::Cleanup(error.slot())}
        else {match self.failure_scope(consumed) {
            Some(scope)=>FailureContinuation::Scope(scope),None=>FailureContinuation::Return,
        }})
    }
    async fn cleanup_group(&mut self,consumed:Vec<Place>,work:impl std::ops::AsyncFnOnce(&mut Self)->Result<()>)->Result<()> {
        if self.pending_error.is_some()||self.application.is_none(){return work(self).await;}
        let slot=self.local_slots(&Ty::scalar(Scalar::U64)).0[0];
        let outer=std::mem::take(&mut self.code);
        self.pending_error=Some(PendingError::Group(slot));
        let result=work(self).await;
        let body=std::mem::replace(&mut self.code,outer);
        self.pending_error=None;
        result?;
        let failure=self.failure_scope(consumed);
        // On the normal edge the original group status stayed zero throughout.
        self.path=bounds::Clause::both(&self.path,&bounds::Clause::cleanup_success(&body,slot));
        self.emit(InstKind::Cleanup{slot,body,failure});
        Ok(())
    }
    fn emit(&mut self, kind: InstKind) {
        self.code.push(Inst { source_site: self.source_site.clone(), ..Inst::new(kind) });
    }
    fn source_at(&self, span: Span, syntax: SourceSyntax) -> Option<Arc<SourceSite>> {
        self.source_definition.as_ref().map(|origin| Arc::new(SourceSite {
            origin: origin.clone(), context: self.source_context.clone(), span, syntax,
        }))
    }
    async fn at_source<T>(&mut self, span: Span, syntax: SourceSyntax, work: impl std::ops::AsyncFnOnce(&mut Self) -> Result<T>) -> Result<T> {
        let site = self.source_at(span, syntax);
        let previous = std::mem::replace(&mut self.source_site, site);
        let result = work(self).await;
        self.source_site = previous;
        result
    }
    fn data_access(&mut self, place: &Place, access: Access, output: Option<&bounds::Proof>) {
        let Place::Element { index, .. } = place.storage() else { return; };
        let cross = *index != self.global_index;
        for (component, ((scalar, _), position)) in place.ty().components.iter().zip(place.data_positions()).enumerate() {
            let mut pending = vec![&position];
            while let Some(position) = pending.pop() {
                match position {
                    Position::Element(binding, word) => {
                        let (reads, writes) = self.memory_regions.entry(*binding).or_default();
                        if access.reads() { reads.insert((cross, *word, *word + scalar.size())); }
                        if access.writes() {
                            let stored = output.map(|proof| Box::new(proof.project(&[component], place.ty().components.len())));
                            writes.entry((*word, *word + scalar.size()))
                                .and_modify(|value| match (value.as_deref_mut(), stored.as_deref()) {
                                    (Some(value), Some(stored)) => value.join(stored, 1, None),
                                    _ => *value = None,
                                }).or_insert(stored);
                        }
                    }
                    Position::Indexed(choices, _) => pending.extend(choices.iter()),
                    _ => {}
                }
            }
        }
    }
    fn parallel_access(&self, span: Span) -> Result<()> {
        let mut cursor = StageAccessCursor {
            regions: &self.memory_regions, bindings: self.memory_regions.iter(),
            appends: self.appends.iter(), reads: None, writes: None,
        };
        let host = ParallelAccessHost {
            next_append: next_access_append, has_reads: access_has_reads, next_binding: next_access_binding,
            next_region_read: next_access_read, next_region_write: next_access_write,
        };
        let result = unsafe { parallel_access(std::ptr::from_mut(&mut cursor).cast(), host) };
        match result.issue {
            ParallelAccessIssue::Clear => Ok(()),
            ParallelAccessIssue::AppendRead => self.fail(
                span, "B221", "append 的共享输出／计数不能在同一阶段作为普通共享输入读取",
            ),
            ParallelAccessIssue::CrossWrite => self.fail(span, "B166", format!(
                "同一 parallel 阶段不能共享读取并写入 {} 的其他元素中的重叠位置",
                self.program.buffers[result.binding].name,
            )),
        }
    }
    fn roots(&mut self, env: &BTreeMap<String, Root>) {
        let mut entries=env.iter();let mut current=None;let mut regs=Vec::new();
        let mut facts=RootEnvironmentFacts{roots:env.len()as u64,components:0,kind:0};
        run_materialize_stage_roots(&mut facts, |need, part, facts| match need  {
            RootEnvironmentNeed::Entry=>{
                let entry=entries.next().unwrap();facts.kind=match entry.1{Root::Texture(_)=>0,Root::Acceleration(_)=>1,Root::Data(..)=>2,Root::Uniform(i)=>{facts.components=self.program.uniforms[*i].ty.components.len()as u64;3},Root::Literal(..)=>4};current=Some(entry);
            },
            RootEnvironmentNeed::Texture=>{let(name,Root::Texture(i))=current.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};self.env.insert(name.clone(),Binding::Texture(texture::TextureReference::binding(*i)));},
            RootEnvironmentNeed::Acceleration=>{let(name,Root::Acceleration(i))=current.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};self.env.insert(name.clone(),Binding::Acceleration(*i));},
            RootEnvironmentNeed::Data=>{
                let(name,Root::Data(i,access))=current.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let view=self.dataset_view(*i,*access,false);self.env.insert(name.clone(),Binding::Data(view));self.view_access.insert(*i,*access);
            },
            RootEnvironmentNeed::Literal=>{let(name,Root::Literal(ty,bits,origin))=current.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let value=self.evaluated_constant(ty.clone(),bits.clone(),origin.clone());self.env.insert(name.clone(),Binding::Value(value));},
            RootEnvironmentNeed::BeginUniform=>{regs=Vec::new();},
            RootEnvironmentNeed::UniformComponent=>{
                let(_,Root::Uniform(i))=current.unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let uniform=&self.program.uniforms[*i];let(scalar,offset)=uniform.ty.components[part];let offset=uniform.offset+offset;let reg=self.reg(scalar);self.emit(InstKind::Uniform(reg,offset));regs.push(reg);
            },
            RootEnvironmentNeed::BindUniform=>{
                let (name, Root::Uniform(index)) = current.take().unwrap() else { unsafe { std::hint::unreachable_unchecked() } };
                let uniform = &self.program.uniforms[*index];
                let mut proof = bounds::Proof::default();
                for (component, intervals) in &uniform.ranges {
                    proof.constrain_range(*component, intervals);
                }
                self.env.insert(name.clone(), Binding::Value(Value {
                    proof, literal: false, ty: uniform.ty.clone(),
                    regs: std::mem::take(&mut regs), uniform: true, constant: None,
                }));
            },

        });
    }
    fn fail<T>(&self, span: Span, code: &'static str, message: impl Into<String>) -> Result<T> {
        self.scope.source().fail(span, code, message)
    }
    unsafe extern "C" fn native_register(context: *mut std::ffi::c_void, scalar: Scalar) -> Reg {
        unsafe { &mut *context.cast::<Self>() }.reg(scalar)
    }
    unsafe extern "C" fn native_emit(context: *mut std::ffi::c_void, output: *mut InstKind) {
        unsafe { (&mut *context.cast::<Self>()).emit(output.read()) };
    }
    fn reg(&mut self, ty: Scalar) -> Reg {
        let r = self.registers.len();
        self.registers.push(ty);
        r
    }
    fn constant(&mut self, s: Scalar, bits: Bits) -> Value {
        self.constant_with_origin(s, bits, None)
    }
    fn constant_with_origin(&mut self, s: Scalar, bits: Bits, generated_origin: Option<Arc<GeneratedOrigin>>) -> Value {
        let bits = s.truncate(bits);
        let r = self.reg(s);
        let kind = InstKind::Constant(r, s, bits);
        if let Some(origin) = generated_origin { self.code.push(Inst::generated(kind, origin)); }
        else { self.emit(kind); }
        Value {
            proof: bounds::Proof::default(),
            literal: false,
            ty: Ty::scalar(s),
            regs: vec![r],
            uniform: true,
            constant: Some(vec![bits]),
        }
    }
    fn require_same(&self, a: &Ty, b: &Ty, span: Span) -> Result<()> {
        operators::same(a, b, self.scope.source(), span)
    }
    fn require_bool(&self, v: &Value, span: Span) -> Result<()> {
        self.require_same(&Ty::scalar(Scalar::Bool), &v.ty, span)
    }
    async fn block(&mut self,body:&Block)->Result<()> {
        let mut cursor=unsafe {lexical_start()};let mut flow=Flow::NEXT;let mut original=None;let mut current=None;
        loop {let step=unsafe {lexical_block_step(cursor,body.len()as u64,u32::from(flow.continues()))};cursor=step.cursor;match step.need {
            LexicalNeed::Enter=>{original=Some(self.env.keys().cloned().collect::<BTreeSet<_>>());self.block_depth+=1;},
            LexicalNeed::Statement=>{let statement=body.at(cursor.index as usize);self.flow=Flow::NEXT;unsafe {self.world.call(self.statement(&statement)).await}?;current=Some(statement);},
            LexicalNeed::After=>{let statement=current.take().unwrap();self.view_uses.after(statement.span());flow=flow.then(self.flow);},
            LexicalNeed::Finish=>{self.flow=flow;self.block_depth-=1;},
            LexicalNeed::Release=>{unsafe {self.world.call(self.release_application_data(original.as_ref(),view::Borrow::default())).await}?;},
            LexicalNeed::Retain=>self.env.retain(|name,_|original.as_ref().unwrap().contains(name)),
            LexicalNeed::Complete=>return Ok(()),
        }}
    }
    async fn statement(&mut self, s: &Stmt) -> Result<()> {
        let world = self.world;
        unsafe { world.call(self.at_source(s.span(), SourceSyntax::Statement,
            async |b| unsafe { world.call(b.temporary_scope(s.span(), async |b| {
                unsafe { world.call(b.statement_syntax(s)) .await }?;
                Ok(((),view::Borrow::default()))
            })) .await })) .await }
    }
    async fn statement_syntax(&mut self,s:&Stmt)->Result<()> {
        self.view_uses.before(s.span());let source=s.source_view();let mut cursor=SourceValueCursor {phase:0};
        let mut facts=SourceStatementFacts {present:0,entry:0};let mut annotation=None;let mut condition=None;let mut initial=None;
        loop {let step=unsafe {source_statement_step(cursor,s.signature_node(),SourceStatementFacts {..facts})};cursor=step.cursor;match step.need {
            SourceStatementNeed::Bind=>{let ty=s.child::<crate::syntax::wire::TypeNode>(step.first);annotation=Some(unsafe {self.world.call(self.scope.bindings().type_name(self.world,&ty,(self.scope.source(),self.scope.module(),self.scope.imports()),s.span())).await}?);},
            SourceStatementNeed::Declare=>return unsafe {self.world.call(self.declare_statement(annotation.as_ref().unwrap(),source.text(step.name),s.span())).await},
            SourceStatementNeed::Let=>{let value=s.child(step.second);return unsafe {self.world.call(self.let_statement(&annotation,source.text(step.name),&value,s.span())).await};},
            SourceStatementNeed::Assign=>{let left=s.child(step.first);let right=s.child(step.second);return unsafe {self.world.call(self.assign_statement(&left,source.text(step.operation),&right,s.span())).await};},
            SourceStatementNeed::Expression=>{let value=s.child(step.first);return unsafe {self.world.call(self.expression_statement(&value)).await};},
            SourceStatementNeed::Condition=>{let expr:Expr=s.child(step.first);condition=unsafe {self.world.call(self.temporary_scope(expr.span(),async |builder|Ok((unsafe {builder.world.call(builder.expr(&expr)).await}?,view::Borrow::default())))).await}?;facts.present=u32::from(condition.is_some());},
            SourceStatementNeed::RequireBool=>{let expr:Expr=s.child(step.first);self.require_bool(condition.as_ref().unwrap(),expr.span())?;},
            SourceStatementNeed::Conditional=>{let yes=s.list::<crate::syntax::wire::StmtNode>(step.body);let no=s.list::<crate::syntax::wire::StmtNode>(step.other);return unsafe {self.world.call(self.conditional_blocks(condition.take().unwrap(),async |builder|unsafe {builder.world.call(builder.block(&yes)).await},async |builder|unsafe {builder.world.call(builder.block(&no)).await},s.span())).await};},
            SourceStatementNeed::InitialLoop=>{let body=s.list::<crate::syntax::wire::StmtNode>(step.body);initial=Some(unsafe {self.world.call(self.initial_loop_requirement(&body,false)).await}?);},
            SourceStatementNeed::While=>{let expr=s.child(step.first);let body=s.list::<crate::syntax::wire::StmtNode>(step.body);return unsafe {self.world.call(self.while_loop(&expr,&body,initial.take().unwrap(),s.span())).await};},
            SourceStatementNeed::For=>{let start=s.child(step.first);let end=(step.present!=0).then(||s.child::<crate::syntax::wire::ExprNode>(step.second));let body=s.list::<crate::syntax::wire::StmtNode>(step.body);return unsafe {self.world.call(self.for_statement(source.text(step.name),&start,&end,&body,s.span())).await};},
            SourceStatementNeed::LoopControl=>return unsafe {self.world.call(self.loop_control_statement(s)).await},
            SourceStatementNeed::Match=>{let value=s.child(step.first);let arms=s.list::<crate::syntax::wire::ArmNode>(step.body);return unsafe {self.world.call(self.match_returned(&value,&arms,s.span())).await};},
            SourceStatementNeed::Return=>{let value=(step.present!=0).then(||s.child::<crate::syntax::wire::ExprNode>(step.first));return unsafe {self.world.call(self.return_statement(value.as_ref(),s.span())).await};},
            SourceStatementNeed::Parallel=>{let domain=s.child::<crate::syntax::wire::ParallelNode>(step.first);let body=s.list::<crate::syntax::wire::StmtNode>(step.body);return unsafe {self.world.call(self.application_parallel(s,source.text(step.name),&domain,&body)).await};},
            SourceStatementNeed::Entry=>facts.entry=u32::from(self.application_entry()),
            SourceStatementNeed::BadPhase=>return self.fail(s.span(),"B163","phase 需要整域同步位置，不能位于元素实例中"),
            SourceStatementNeed::Seek=>{let position=s.child(step.first);return unsafe {self.world.call(self.seek_statement(source.text(step.name),&position,s.span())).await};},
            SourceStatementNeed::Complete=>return Ok(()),
        }}
    }
    fn value_result(&self, result: Option<Value>, span: Span) -> Result<Value> {
        match result {
            Some(value) => Ok(value),
            None => self.fail(span, "B228", "此处需要普通值，void 调用没有返回值"),
        }
    }
    async fn place(&mut self, e: &Expr) -> Result<Option<Place>> {
        unsafe { self.world.call(self.at_source(e.span(), SourceSyntax::Place, async |b| unsafe { b.world.call(b.place_syntax(e)).await })).await }
    }
    async fn place_syntax(&mut self, e: &Expr) -> Result<Option<Place>> {
        self.require_user_projection(e)?;self.view_uses.before(e.span());
        let mut cursor=SourceValueCursor {phase:0};let mut present=0;let mut explicit=None;let mut place=None;
        loop {let step=unsafe {source_place_step(cursor,e.signature_node(),present)};cursor=step.cursor;match step.need {
            SourcePlaceNeed::Name=>return self.name_place(e.source_view().text(step.spelling),e.span()).map(Some),
            SourcePlaceNeed::Bind=>{let types=e.list(step.types);explicit=Some(unsafe {self.world.call(self.scope.bindings().arguments(self.world,&types,(self.scope.source(),self.scope.module(),self.scope.imports()),e.span())).await}?);},
            SourcePlaceNeed::External=>{let args=e.list(step.arguments);return unsafe {self.world.call(self.external_position(explicit.as_ref().unwrap(),&args,e.span())).await};},
            SourcePlaceNeed::Parent=>{let base=e.child(step.first);place=unsafe {self.world.call(self.place(&base)).await}?;present=u32::from(place.is_some());},
            SourcePlaceNeed::Project=>return self.member_position(place.take().unwrap(),e.source_view().text(step.spelling),e.span()),
            SourcePlaceNeed::Index=>{let base=e.child(step.first);let index=e.child(step.second);return unsafe {self.world.call(self.index_place(&base,&index)).await};},
            SourcePlaceNeed::Bad=>return self.fail(e.span(),"B138","表达式不是可赋值位置"),
            SourcePlaceNeed::Empty=>return Ok(None),
        }}
    }
    async fn read_place(&mut self,p:&Place,span:Span,mut element_read_origin:Option<Arc<GeneratedOrigin>>)->Result<Value> {
        let mut cursor=unsafe {lexical_start()};let mut facts=ReadPlaceFacts {owns:0,kind:0,access:0,reference:0,memory:0,known:0,input:0,current:0,field_address:0,indexed_base:0,components:0,words:0,fields:0};
        let mut memory=None;let mut content_read=None;let mut snapshots=None;let mut shared=None;let mut fields=Vec::new();let mut zero=None;let mut regs=Vec::new();let mut reads=Vec::new();let mut proof=None;let mut uniform=false;let mut value=None;
        loop {let step=unsafe {read_place_step(cursor,ReadPlaceFacts {..facts})};cursor=step.cursor;match step.need {
            ReadPlaceNeed::Access=>{unsafe {self.world.call(self.require_place_access(p,Access::Read,span)).await}?;},
            ReadPlaceNeed::Owns=>facts.owns=u32::from(p.ty().owns_resources()),
            ReadPlaceNeed::Kind=>{
                let base=p.storage();
                let storage=self.storage_access(base);
                facts.kind=if matches!(p,Place::Indexed {..}) {2} else {storage.kind};
                facts.indexed_base=storage.kind;
                facts.access=storage.access as u32;
                facts.components=p.ty().components.len() as u64;
                facts.words=p.storage_components().len() as u64;
                if let Place::Reference {address,..}=p {
                    facts.reference=match address {
                        ReferenceAddress::Borrowed {..}=>1,
                        ReferenceAddress::External {..}=>2,
                        _=>0,
                    };
                }
                match base {
                    Place::Element {index,..}=>facts.current=u32::from(*index==self.global_index),
                    Place::TileElement {tile,..}=>facts.input=u32::from(matches!(self.tiles[*tile].source,TileOrigin::Input {..})),
                    _=>{}
                }
            },
            ReadPlaceNeed::OwnedError=>return self.fail(span,"B224","拥有资源需要移动、字段借用或match交接，不能按普通值复制"),
            ReadPlaceNeed::AtomicError=>return self.fail(span,"B214","原子借用只能通过显式原子操作读取"),
            ReadPlaceNeed::AtomicTileError=>return self.fail(span,"B214","atomic tile 元素只能通过显式原子操作读取"),
            ReadPlaceNeed::AtomicDataError=>return self.fail(span,"B214","atomic 数据集元素只能通过显式原子操作读取"),
            ReadPlaceNeed::IndexedAtomicError=>return self.fail(span,"B214","atomic 数组元素只能通过显式原子操作读取"),
            ReadPlaceNeed::ReferenceMemory=>{memory=unsafe {self.world.call(self.reference_memory(p,span)).await}?;facts.memory=u32::from(memory.is_some());},
            ReadPlaceNeed::Address=>{let(_,borrow)=memory.as_ref().unwrap();self.check_view_requirement(view::Requirement::Address {borrow:borrow.clone(),layout:address::Layout::of(p.ty()),written:None,writable:false,initialized:true,external_atomic:false,span})?;},
            ReadPlaceNeed::RememberRead=>content_read=Some((self.view_model.uses.len(),memory.as_ref().unwrap().1.clone())),
            ReadPlaceNeed::Memory=>{let(target,borrow)=memory.take().unwrap();self.check_view_requirement(view::Requirement::Memory {target,borrow,access:Some(Access::Read),written:None,snapshots:None,span,address_fields:Arc::from([])})?;},
            ReadPlaceNeed::Initialize=>{unsafe {self.world.call(self.require_initialized(p,span)).await}?;},
            ReadPlaceNeed::Zero=>zero=Some(self.constant(Scalar::U32,0).regs[0]),
            ReadPlaceNeed::LoadReference=>{let Place::Reference {ty,address,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let(source,word)=address.source_at(words[i],zero.unwrap());let dst=self.reg(ty.components[i].0);self.emit(InstKind::LoadIndexed {dst,source,offset:zero.unwrap(),word});regs.push(dst);},
            ReadPlaceNeed::LoadView=>{let Place::ViewElement {ty,address,index,stride,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let dst=self.reg(ty.components[i].0);self.emit(InstKind::ViewLoad {dst,address:*address,index:*index,stride:*stride,word:words[i]});regs.push(dst);},
            ReadPlaceNeed::LoadTile=>{let Place::TileElement {ty,tile,index,words}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let dst=self.reg(ty.components[i].0);self.emit(InstKind::TileLoad {dst,tile:*tile,index:*index,word:words[i]});regs.push(dst);},
            ReadPlaceNeed::LoadLocal=>{let(Place::Local(ty,slots,_)|Place::ReadOnlyLocal(ty,slots,..))=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let dst=self.reg(ty.components[i].0);self.emit(InstKind::LoadLocal(dst,slots[i]));regs.push(dst);},
            ReadPlaceNeed::LoadData=>{let Place::Element {ty,binding,index,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let dst=self.reg(ty.components[i].0);self.emit(InstKind::Load {dst,binding:*binding,index:*index,word:words[i]});regs.push(dst);},
            ReadPlaceNeed::LoadIndexedLocal=>{
                let (base,index,words)=p.indexed_parts();
                let i=cursor.index as usize;
                let dst=self.reg(p.ty().components[i].0);
                let (storage,word)=self.indexed_local_word(base,words[i]);
                self.emit(InstKind::LoadLocalIndexed {dst,base:storage.start,len:storage.len(),index,word});
                regs.push(dst);
            },
            ReadPlaceNeed::LoadIndexed=>{
                let (base,index,words)=p.indexed_parts();
                let i=cursor.index as usize;
                let scalar=p.ty().components[i].0;
                let dst=self.reg(scalar);
                let (source,offset,word)=self.array_memory(base,index,words[i],scalar,false,span)?;
                self.emit(InstKind::LoadIndexed {dst,source,offset,word});
                regs.push(dst);
            },
            ReadPlaceNeed::Proof=>{let(actual,is_uniform,known)=unsafe {self.world.call(self.read_owned_proof(p,&regs,&reads)).await}?;proof=Some(actual);uniform=is_uniform;facts.known=u32::from(known);},
            ReadPlaceNeed::Snapshot=>{let(memory,borrow)=content_read.take().unwrap();let captured:Arc<[view_contracts::ValueSnapshot]>=self.capture_address_values(memory,address::Capture::Read).into();if let view::Requirement::Memory {snapshots,..}=&mut self.view_model.uses[memory].requirement{*snapshots=Some(captured.clone());}snapshots=Some((memory,borrow,captured));},
            ReadPlaceNeed::ShareBorrow=>{let(memory,borrow,captured)=snapshots.take().unwrap();shared=Some((memory,Arc::new(borrow),captured));},
            ReadPlaceNeed::BorrowFields=>{fields=p.ty().borrow_fields();facts.fields=fields.len()as u64;},
            ReadPlaceNeed::BorrowField=>facts.field_address=u32::from(fields[cursor.part as usize].1.is_address()),
            ReadPlaceNeed::SetBorrow=>{let word=fields[cursor.part as usize].0;let component=p.ty().components.iter().position(|(_,at)|*at==word).unwrap();let(memory,borrow,captured)=shared.as_ref().unwrap();proof.as_mut().unwrap().set_view_borrow(component,view::Borrow {reads:view::Edges::from([view_contracts::ContentRead::Value {memory:*memory,word,borrow:borrow.clone(),snapshots:captured.clone()}]),..view::Borrow::default()});},
            ReadPlaceNeed::ExternalProof=>proof=Some(proof.take().unwrap().with_external_borrows(p.ty())),
            ReadPlaceNeed::DatasetEffect=>reads=self.dataset_effect(p,Access::Read,false,span)?,
            ReadPlaceNeed::ApplicationRead=>{let Place::ApplicationElement {ty,handle,identity,index,stride,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};value=Some(self.read_application_place(ty,*handle,*identity,*index,*stride,words,span,element_read_origin.take())?);},
            ReadPlaceNeed::ApplicationProof=>{let(actual,is_uniform,_)=unsafe {self.world.call(self.read_owned_proof(p,&value.as_ref().unwrap().regs,&reads)).await}?;proof=Some(actual);uniform=is_uniform;},
            ReadPlaceNeed::TileInput=>{let Place::TileElement {tile,..}=p.storage() else{unsafe {std::hint::unreachable_unchecked()}};let TileOrigin::Input {binding,..}=&self.tiles[*tile].source else{unsafe {std::hint::unreachable_unchecked()}};self.reads.insert(*binding);self.cross_access.insert(*binding);},
            ReadPlaceNeed::DataAccess=>{let Place::Element {binding,..}=p else{unsafe {std::hint::unreachable_unchecked()}};self.data_access(p,Access::Read,None);self.reads.insert(*binding);},
            ReadPlaceNeed::DataCross=>{let Place::Element {binding,..}=p.storage() else{unsafe {std::hint::unreachable_unchecked()}};self.cross_access.insert(*binding);},
            ReadPlaceNeed::IndexedRead=>{let Place::Element {binding,..}=p.storage() else{unsafe {std::hint::unreachable_unchecked()}};self.reads.insert(*binding);},
            ReadPlaceNeed::IndexedAccess=>self.data_access(p,Access::Read,None),
            ReadPlaceNeed::FinishApplication=>{let mut value=value.take().unwrap();let proof=proof.take().unwrap();value.constant=proof.known_value(p.ty());value.proof=proof;value.uniform=uniform;return Ok(value);},
            ReadPlaceNeed::Finish=>{let proof=proof.take().unwrap();let constant=if step.flags&1!=0{proof.known_value(p.ty())}else{None};return Ok(Value {proof,literal:false,ty:p.ty().clone(),regs,uniform:step.flags&2!=0&&uniform,constant});},
        }}
    }
    async fn write_place(&mut self,p:&Place,value:Value,span:Span,local_origin:Option<Arc<GeneratedOrigin>>)->Result<()> {
        let mut cursor=unsafe {lexical_start()};let mut facts=WritePlaceFacts {views:0,persistent:0,kind:0,access:0,writable:0,memory:0,pending:0,resolved:0,field_address:0,unique:0,iterator:0,loops_empty:0,indexed_base:0,words:0,values:0,fields:0};
        let mut value=Some(value);let mut written=None;let mut memory=None;let mut snapshots=None;let mut fields=Vec::new();let mut address_fields=Vec::new();let mut unique=BTreeSet::new();let mut proof=None;let mut zero=None;
        loop {let step=unsafe {write_place_step(cursor,WritePlaceFacts {..facts})};cursor=step.cursor;match step.need {
            WritePlaceNeed::Access=>{unsafe {self.world.call(self.require_place_access(p,Access::Write,span)).await}?;},
            WritePlaceNeed::ViewType=>{facts.views=u32::from(p.ty().contains_views());facts.persistent=u32::from(matches!(p.storage(),Place::Element {..}|Place::ApplicationElement {..}));},
            WritePlaceNeed::ViewPayloadError=>return self.fail(span,"B185","持久dataset的view载荷不可写或独占借出；数值字段按原权限修改"),
            WritePlaceNeed::Owned=>self.require_owned_writable(p,span)?,
            WritePlaceNeed::ViewAvailable=>self.require_view_available(value.as_ref().unwrap(),&[],span)?,
            WritePlaceNeed::Same=>self.require_same(p.ty(),&value.as_ref().unwrap().ty,span)?,
            WritePlaceNeed::Kind=>{
                let storage=self.storage_access(p.storage());
                let indexed=matches!(p,Place::Indexed {..});
                let value=value.as_ref().unwrap();
                facts.kind=if indexed {2} else {storage.kind};
                facts.indexed_base=storage.kind;
                facts.access=storage.access as u32;
                facts.writable=u32::from(storage.writable);
                facts.words=p.storage_components().len() as u64;
                facts.values=value.regs.len() as u64;
                if indexed {facts.values=facts.values.min(value.ty.components.len() as u64);}
            },
            WritePlaceNeed::NumericProof=>written=Some(self.path_proof(p.ty(),bounds::Proof::capture(value.as_ref().unwrap())).numeric_facts()),
            WritePlaceNeed::ReferenceMemory=>{memory=unsafe {self.world.call(self.reference_memory(p,span)).await}?;facts.memory=u32::from(memory.is_some());},
            WritePlaceNeed::Pending=>facts.pending=u32::from(memory.as_ref().unwrap().1.pending()),
            WritePlaceNeed::Resolved=>facts.resolved=u32::from(self.resolved_address_write(&memory.as_ref().unwrap().1)),
            WritePlaceNeed::Snapshot=>snapshots=Some(self.capture_address_values(self.view_model.uses.len(),address::Capture::Write).into()),
            WritePlaceNeed::AddressWrite => {
                let (_, borrow) = memory.as_ref().unwrap();
                let writes = [(borrow.clone(), Access::Write, written.clone())];
                unsafe { self.world.call(self.write_address_values(borrow, &writes, &BTreeMap::new())).await }?;
            },
            WritePlaceNeed::BorrowFields=>{fields=p.ty().borrow_fields();facts.fields=fields.len()as u64;},
            WritePlaceNeed::BorrowField=>facts.field_address=u32::from(fields[cursor.part as usize].1.is_address()),
            WritePlaceNeed::AddField=>{let word=fields[cursor.part as usize].0;address_fields.push((word,p.ty().components.iter().position(|(_,at)|*at==word).unwrap()));},
            WritePlaceNeed::Memory=>{let(target,borrow)=memory.take().unwrap();self.check_view_requirement(view::Requirement::Memory {target,borrow,access:Some(Access::Write),written:Some(bounds::Proof::capture(value.as_ref().unwrap())),snapshots:snapshots.take(),span,address_fields:std::mem::take(&mut address_fields).into()})?;},
            WritePlaceNeed::AtomicError=>return self.fail(span,"B214","原子借用只能通过显式原子操作修改"),
            WritePlaceNeed::AtomicTileError=>return self.fail(span,"B214","atomic tile 元素只能通过显式原子操作修改"),
            WritePlaceNeed::AtomicDataError=>return self.fail(span,"B214","atomic 数据集元素只能通过显式原子操作修改"),
            WritePlaceNeed::IndexedAtomicError=>return self.fail(span,"B214","atomic 数组元素只能通过显式原子操作修改"),
            WritePlaceNeed::ReadOnlyError=>return self.fail(span,"B144","按值参数或不可变局部值不可写"),
            WritePlaceNeed::ViewError=>return self.fail(span,"B185","view 的元素不可写"),
            WritePlaceNeed::TileError=>return self.fail(span,"B202","tile 值不可写；只修改当前独占的全局元素"),
            WritePlaceNeed::WriteError=>{let Place::Element {binding,..}=p else{unsafe {std::hint::unreachable_unchecked()}};return self.fail(span,"B144",format!("没有 {} 当前元素的独占修改权",self.program.buffers[*binding].name));},
            WritePlaceNeed::Unique=>facts.unique=u32::from(unique.insert(p.storage_components().at(cursor.part as usize))),
            WritePlaceNeed::DuplicateError=>return self.fail(span,"B143","赋值位置包含重复分量"),
            WritePlaceNeed::Writable=>{unsafe {self.world.call(self.writable_storage(p,span,written.take())).await}?;},
            WritePlaceNeed::IndexedWritable=>{unsafe {self.world.call(self.writable_storage(p,span,Some(bounds::Proof::default()))).await}?;},
            WritePlaceNeed::AssignProof=>{unsafe {self.world.call(self.assign_owned_proof(p,bounds::Proof::capture(value.as_ref().unwrap()),false)).await}?;},
            WritePlaceNeed::Initialize=>self.initialize(p),
            WritePlaceNeed::Zero=>zero=Some(self.constant(Scalar::U32,0).regs[0]),
            WritePlaceNeed::DatasetEffect=>{self.dataset_effect(p,Access::Write,false,span)?;},
            WritePlaceNeed::CaptureProof=>{proof=Some(bounds::Proof::capture(value.as_ref().unwrap()));facts.iterator=u32::from(self.iterators.last().is_some_and(Option::is_some));},
            WritePlaceNeed::Alias=>self.path=bounds::Clause::both(&self.path,&proof.as_ref().unwrap().output_aliases(&value.as_ref().unwrap().regs,&self.registers,&bounds::OutputBindings::new())),
            WritePlaceNeed::ApplicationWrite=>{let Place::ApplicationElement {handle,identity,index,stride,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};self.write_application_place(*handle,*identity,*index,*stride,words,value.take().unwrap(),span,None)?;},
            WritePlaceNeed::AssignApplicationProof=>{unsafe {self.world.call(self.assign_owned_proof(p,proof.take().unwrap(),false)).await}?;facts.loops_empty=u32::from(self.loop_contexts.is_empty());},
            WritePlaceNeed::CompleteWrites=>{let Place::ApplicationElement {sources,..}=p else{unsafe {std::hint::unreachable_unchecked()}};unsafe {self.world.call(self.complete_application_writes(|_,data|sources.contains(&data.root.identity()),span)).await}?;},
            WritePlaceNeed::DataAccess=>{let Place::Element {binding,..}=p else{unsafe {std::hint::unreachable_unchecked()}};self.data_access(p,Access::Write,None);self.writes.insert(*binding);},
            WritePlaceNeed::IndexedAccess=>self.data_access(p,Access::Write,None),
            WritePlaceNeed::IndexedWrite=>{let Place::Element {binding,..}=p.storage() else{unsafe {std::hint::unreachable_unchecked()}};self.writes.insert(*binding);},
            WritePlaceNeed::StoreReference=>{let Place::Reference {address,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let(source,word)=address.source_at(words[i],zero.unwrap());self.emit(InstKind::StoreIndexed {source,offset:zero.unwrap(),word,value:value.as_ref().unwrap().regs[i]});},
            WritePlaceNeed::StoreLocal=>{let Place::Local(_,slots,_)=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;let kind=InstKind::StoreLocal(slots[i],value.as_ref().unwrap().regs[i]);if let Some(origin)=&local_origin{self.code.push(Inst::generated(kind,origin.clone()));}else{self.emit(kind);}},
            WritePlaceNeed::StoreData=>{let Place::Element {binding,index,words,..}=p else{unsafe {std::hint::unreachable_unchecked()}};let i=cursor.index as usize;self.emit(InstKind::Store {binding:*binding,index:*index,word:words[i],value:value.as_ref().unwrap().regs[i]});},
            WritePlaceNeed::StoreIndexedLocal=>{
                let (base,index,words)=p.indexed_parts();
                let i=cursor.index as usize;
                let (storage,word)=self.indexed_local_word(base,words[i]);
                self.emit(InstKind::StoreLocalIndexed {base:storage.start,len:storage.len(),index,word,value:value.as_ref().unwrap().regs[i]});
            },
            WritePlaceNeed::StoreIndexed=>{
                let (base,index,words)=p.indexed_parts();
                let i=cursor.index as usize;
                let value=value.as_ref().unwrap();
                let (source,offset,word)=self.array_memory(base,index,words[i],value.ty.components[i].0,true,span)?;
                self.emit(InstKind::StoreIndexed {source,offset,word,value:value.regs[i]});
            },
            WritePlaceNeed::Complete=>return Ok(()),
        }}
    }
    async fn expr(&mut self, e: &Expr) -> Result<Option<Value>> {
        let world = self.world;
        let mut value = unsafe { world.call(self.at_source(e.span(), SourceSyntax::Expression,
            async |b| unsafe { world.call(b.expr_syntax(e)) .await })) .await }?;
        if let Some(value) = &mut value { self.bound_value(value); }
        Ok(value)
    }
    async fn expr_syntax(&mut self, e: &Expr) -> Result<Option<Value>> {
        let world=self.world;let source=e.source_view();self.view_uses.before(e.span());
        let mut cursor=SourceValueCursor {phase:0};let mut present=0;
        let mut first:Option<Box<Value>>=None;let mut second=None;let mut ty=None;let mut returned=None;
        loop {let step=unsafe {source_value_step(cursor,e.signature_node(),present)};cursor=step.cursor;match step.need {
            SourceValueNeed::BadFunction=>return self.fail(e.span(),"B236","静态函数引用只能作为集合算法参数或 bind 的首参数，不能作为普通值"),
            SourceValueNeed::BadCooperate=>return self.fail(e.span(),"B208","cooperate 调用只能作为协作根块的局部声明"),
            SourceValueNeed::StaticU32=>return self.constant_expression(Scalar::U32,Bits::from(step.bits)),
            SourceValueNeed::Bool=>return self.constant_expression(Scalar::Bool,Bits::from(step.bits)),
            SourceValueNeed::Number=>return self.number_expression(source.text(step.spelling),e.span()),
            SourceValueNeed::Name=>return unsafe {world.call(self.name_expr(source.text(step.spelling),e.span())).await}.map(Some),
            SourceValueNeed::Specialized=>return unsafe {world.call(invocation::specialized(self,e)).await},
            SourceValueNeed::Member=>{let base=e.child(step.first);returned=unsafe {world.call(self.member_returned(e,&base,source.text(step.spelling),None)).await}?;},
            SourceValueNeed::Index=>{let base=e.child(step.first);let index=e.child(step.second);return unsafe {world.call(self.index_expr(&base,&index,e)).await};},
            SourceValueNeed::Select=>{let condition=e.child(step.first);let yes=e.child(step.second);let no=e.child(step.third);return unsafe {world.call(self.selection(&condition,&yes,&no,e.span())).await};},
            SourceValueNeed::Target=>{let call=e.child(step.first);returned=unsafe {world.call(self.target_call(step.target,&call,e.span())).await}?;},
            SourceValueNeed::ConstructType=>{let name=e.child(step.first);ty=Some(unsafe {world.call(self.scope.bindings().type_name(world,&name,(self.scope.source(),self.scope.module(),self.scope.imports()),e.span())).await}?);},
            SourceValueNeed::Construct=>{let args=e.list(step.arguments);return unsafe {world.call(self.record_expression(ty.as_ref().unwrap(),&args,e.span())).await};},
            SourceValueNeed::Returned=>returned=unsafe {world.call(self.evaluate_returned(e,None)).await}?,
            SourceValueNeed::FinishReturned=>return self.returned_expression(returned.take(),e.span(),false),
            SourceValueNeed::Negative=>return self.negative_number(source.text(step.spelling),e.span()).map(Some),
            SourceValueNeed::Operand|SourceValueNeed::Left=>{let operand=e.child(step.first);first=unsafe {world.call(self.expr(&operand)).await}?.map(Box::new);present=u32::from(first.is_some());},
            SourceValueNeed::Unary=>return self.unary_value(source.text(step.spelling),*first.take().unwrap(),e.span()).map(Some),
            SourceValueNeed::Right=>{let operand=e.child(step.second);second=unsafe {world.call(self.expr(&operand)).await}?;present=u32::from(second.is_some());},
            SourceValueNeed::Binary=>return self.binary(source.text(step.spelling),*first.take().unwrap(),second.take().unwrap(),e.span(),None).map(Some),
            SourceValueNeed::Condition=>{let condition:Expr=e.child(step.first);first=unsafe {world.call(self.temporary_scope(condition.span(),async |builder|Ok((unsafe {builder.world.call(builder.expr(&condition)).await}?,view::Borrow::default())))).await}?.map(Box::new);present=u32::from(first.is_some());},
            SourceValueNeed::RequireCondition=>{let condition=e.child::<crate::syntax::wire::ExprNode>(step.first);self.require_bool(first.as_ref().unwrap(),condition.span())?;},
            SourceValueNeed::ShortCircuit=>{let right:Expr=e.child(step.second);return unsafe {world.call(self.short_circuit_value(source.text(step.spelling),*first.take().unwrap(),right.span(),
                async |builder|unsafe {builder.world.call(builder.evaluate_returned(&right,None)).await},
                async |builder,names|unsafe {builder.world.call(expression_assignments(builder,&right,names)).await},e.span())).await};},
            SourceValueNeed::Empty=>return Ok(None),
        }}
    }
    #[inline(never)]
    fn constant_expression(&mut self, scalar: Scalar, bits: Bits) -> Result<Option<Value>> {
        Ok(Some(self.constant(scalar, bits)))
    }
    #[inline(never)]
    fn returned_expression(&mut self, mut result: Option<returns::Returned>, span: Span, boolean: bool) -> Result<Option<Value>> {
        let mut cursor=SourceValueCursor {phase:0};let mut ordinary=None;let mut value=None;
        loop {let step=unsafe {returned_value_step(cursor,u32::from(self.flow.continues()),u32::from(boolean))};cursor=step.cursor;match step.need {
            ReturnedValueNeed::Empty=>return Ok(None),
            ReturnedValueNeed::Ordinary=>ordinary=Some(self.ordinary_return(result.take(),span)?),
            ReturnedValueNeed::Value=>value=Some(self.value_result(ordinary.take().unwrap(),span)?),
            ReturnedValueNeed::Bool=>self.require_bool(value.as_ref().unwrap(),span)?,
            ReturnedValueNeed::Complete=>return Ok(value.take()),
        }}
    }
    async fn function_from_address(&mut self,explicit:&[GenericArgument],count:usize,span:Span,argument_span:Span,
        argument:impl std::ops::AsyncFnOnce(&mut Self)->Result<Option<Value>>)->Result<Option<Value>>{
        let mut cursor=FunctionFromAddressCursor{phase:0};let mut facts=FunctionFromAddressFacts{cpu:u32::from(self.program.target==Target::Cpu),explicit_type:u32::from(matches!(explicit,[GenericArgument::Type(_)])),count:count as u64,function:0,present:0};
        let mut argument=Some(argument);let mut ty=None;let mut value=None;
        loop{let step=unsafe{function_from_address_step(cursor,FunctionFromAddressFacts{..facts})};cursor=step.cursor;match step.need{
            FunctionFromAddressNeed::BadTarget=>return self.fail(span,"B265","unsafe_function只解释本进程CPU函数地址"),
            FunctionFromAddressNeed::BadArguments=>return self.fail(span,"B153","unsafe_function<cfn<...>>需要明确签名和一个address实参"),
            FunctionFromAddressNeed::Type=>{let[GenericArgument::Type(signature)]=explicit else{unsafe{std::hint::unreachable_unchecked()}};let actual=unsafe{self.world.call(self.world.ty(signature,self.scope.source(),span,self.scope.module(),self.scope.imports())).await}?;facts.function=u32::from(actual.is_c_function());ty=Some(actual);},
            FunctionFromAddressNeed::BadSignature=>return self.fail(span,"B263","unsafe_function需要cfn原生C签名"),
            FunctionFromAddressNeed::Argument=>{value=argument.take().unwrap()(self).await?;facts.present=u32::from(value.is_some());},
            FunctionFromAddressNeed::Empty=>return Ok(None),
            FunctionFromAddressNeed::RequireAddress=>self.require_same(&Ty::builtin("address").unwrap(),&value.as_ref().unwrap().ty,argument_span)?,
            FunctionFromAddressNeed::Retype=>{let value=value.as_mut().unwrap();value.ty=ty.take().unwrap();value.proof.retain_view_borrows(&value.ty);value.literal=false;},
            FunctionFromAddressNeed::Complete=>return Ok(value.take()),
        }}
    }
    #[inline(never)]
    fn number_expression(&mut self, n: &str, span: Span) -> Result<Option<Value>> {
        let (t, b) = number(self.scope.source(), span, n)?;
        let scalar = t.components[0].0;
        let mut value = self.literal(scalar, b);
        value.literal = scalar.size() == 4;
        Ok(Some(value))
    }
    fn cast(&mut self,value:Value,target:Scalar)->Value { self.cast_value(value,target) }
    fn numeric_operands(&mut self, a: Value, b: Value, span: Span) -> Result<(Value, Value)> {
        let types = operators::numeric(&a.ty, a.literal, &b.ty, b.literal,
            self.scope.source(), span)?;
        let a = if types.cast_left { self.cast(a, types.scalar) } else { a };
        let b = if types.cast_right { self.cast(b, types.scalar) } else { b };
        Ok((a, b))
    }
    #[inline(never)]
    fn binary(&mut self, op: &str, a: Value, b: Value, span: Span, generated_origin: Option<Arc<GeneratedOrigin>>) -> Result<Value> {
        self.source_binary_value(op,a,b,span,generated_origin)
    }

    fn lower_numeric_binary(
        &mut self, op: &str, ty: Ty, a: &Value, b: &Value, scalar: Scalar,
        comparison: bool, operation: Option<BinaryOp>, literal: bool,
        divisors: Option<Vec<IntegerDivisor>>, generated_origin: Option<Arc<GeneratedOrigin>>,
    ) -> Value {
        self.numeric_binary_value(op,ty,a,b,scalar,comparison,operation,literal,divisors,generated_origin)
    }
    fn math(&mut self,name:&str,signature:operators::MathSignature,args:Vec<Value>,span:Span)->Result<Value> {
        self.math_value(name,signature,args,span)
    }
    fn lower_math(&mut self,operation:MathOp,args:Vec<Value>,scalar:Scalar,width:usize)->Value {
        self.floating_math_value(operation,args,scalar,width)
    }
    async fn builtin_call(&mut self, name: &str, args: &Expressions, span: Span, mut record:Option<Option<Ty>>) -> Result<Option<Value>> {
        let mut cursor=BuiltinCallCursor{phase:0,collective:collective::Form::Unknown,index:0};
        let mut facts=BuiltinCallFacts{present:0,record:match &record{None=>0,Some(None)=>1,Some(Some(_))=>2},in_function:u32::from(self.in_function),count:args.len()};
        let mut subgroup=None;
        loop{let step=unsafe{builtin_call_step(cursor,BuiltinCallFacts{..facts},name.as_ptr(),name.len())};cursor=step.cursor;match step.need{
            BuiltinCallNeed::CFunction=>return unsafe{self.world.call(self.c_function_value(args,span)).await}.map(Some),
            BuiltinCallNeed::ResultContext=>return self.fail(span,"B269","Ok／Err 需要 result<T,E> 上下文或两个显式类型实参"),
            BuiltinCallNeed::Transfer=>return unsafe{self.world.call(self.application_transfer(name,args,span)).await},
            BuiltinCallNeed::Println=>return unsafe{self.world.call(self.println(args,span)).await},
            BuiltinCallNeed::TextureSample=>return unsafe{self.world.call(self.texture_sample(args,span)).await},
            BuiltinCallNeed::Append=>return unsafe{self.world.call(self.append(args,span)).await},
            BuiltinCallNeed::TileCollective=>return self.fail(span,"B205","tile 集合运算只能作为 parallel 根块的局部变量声明"),
            BuiltinCallNeed::TilePublish=>return self.fail(span,"B203","tile_publish 只能作为 parallel 根块的 let 发布声明"),
            BuiltinCallNeed::TileInput=>return self.fail(span,"B198","tile_input 只能作为 parallel 开头的 let 输入声明，不能创建普通值或在控制流中构造"),
            BuiltinCallNeed::Subgroup=>{subgroup=unsafe{self.world.call(self.subgroup(name,args.len(),span,async |builder,index|unsafe{builder.world.call(builder.expr(&args.at(index))).await},|index|args.at(index).span())).await};facts.present=u32::from(subgroup.is_some());},
            BuiltinCallNeed::SubgroupResult=>return subgroup.take().unwrap(),
            BuiltinCallNeed::RayQueryAny|BuiltinCallNeed::RayQueryClosest=>return unsafe{self.world.call(self.ray_query_call(args,span,matches!(step.need,BuiltinCallNeed::RayQueryAny))).await},
            BuiltinCallNeed::UnsafeRead=>return unsafe{self.world.call(self.unsafe_read_call(args,span)).await},
            BuiltinCallNeed::Ordinal=>return self.ordinal_call(args,span),
            BuiltinCallNeed::IndexScope=>return self.fail(span,"B155","index() 只能在当前 program 的 parallel 域中使用"),
            BuiltinCallNeed::Index=>return Ok(Some(Value{
                proof:self.path_proof(&Ty::scalar(Scalar::U32),self.data_index_proof(self.domain)
                    .with_domains(Domains::from([IndexDomain::Data(self.domain)])).with_identity(ValueIdentity::Register(self.global_index))),
                literal:false,ty:Ty::scalar(Scalar::U32),regs:vec![self.global_index],uniform:false,constant:None,
            })),
            BuiltinCallNeed::Unsupported=>return self.fail(span,"B156",format!("{name} 的作用域／能力语义尚未实现，当前编译器明确拒绝")),
            BuiltinCallNeed::AtomicStore=>return self.fail(span,"B218","atomic_store 是语句，没有可绑定的返回值"),
            BuiltinCallNeed::Atomic=>return unsafe{self.world.call(self.atomic_operation(step.atomic,name,args,span)).await},
            BuiltinCallNeed::TileBarrier=>return self.fail(span,"B218","tile_barrier 是语句，没有可绑定的返回值"),
            BuiltinCallNeed::RecordValues=>return unsafe{self.world.call(self.record_values(record.take().unwrap().unwrap(),args.len(),span,
                async |builder,index,expected|unsafe{builder.world.call(builder.expr_expected(&args.at(index),expected)).await})).await},
            BuiltinCallNeed::RecordLookup=>facts.present=u32::from(!self.world.resolve(name,self.scope.module(),self.scope.imports(),false).is_missing()),
            BuiltinCallNeed::RecordExpression=>return unsafe{self.world.call(self.record_expression(&TypeName::named(name),args,span)).await},
            BuiltinCallNeed::AddressOf=>return unsafe{self.world.call(self.position_address(args,span)).await},
            BuiltinCallNeed::Values=>return unsafe{self.world.call(self.builtin_values(name,span,async |builder|{
                let mut cursor=step.cursor;let mut facts=BuiltinCallFacts{present:0,record:0,in_function:0,count:args.len()};
                let mut values=Vec::new();let mut value=None;
                loop{let step=unsafe{builtin_call_step(cursor,BuiltinCallFacts{..facts},name.as_ptr(),name.len())};cursor=step.cursor;match step.need{
                    BuiltinCallNeed::Argument=>{value=unsafe{builder.world.call(builder.expr(&args.at(step.cursor.index))).await}?;facts.present=u32::from(value.is_some());},
                    BuiltinCallNeed::ArgumentValue=>values.push(value.take().unwrap()),
                    BuiltinCallNeed::ArgumentsComplete=>return Ok(Some(values)),
                    BuiltinCallNeed::Empty=>return Ok(None),
                    _=>unsafe{std::hint::unreachable_unchecked()},
                }}
            })).await},
            _=>unsafe{std::hint::unreachable_unchecked()},
        }}
    }
    // The original value/IR owner consumes values from either actual input reader.
    // Argument evaluation stays lazy until this owner has selected a known operation.
    async fn builtin_values(&mut self,name:&str,span:Span,
        values:impl std::ops::AsyncFnOnce(&mut Self)->Result<Option<Vec<Value>>>)->Result<Option<Value>>{
        let mut cursor=unsafe{builtin_value_start(name.as_ptr(),name.len()as u64)};let mut facts=BuiltinValueFacts{present:0,cpu:u32::from(self.program.target==Target::Cpu),count:0,function:0,low_known:0,high_known:0,low_uniform:0,high_uniform:0};
        let mut values=Some(values);let mut arguments=None;let mut value:Option<Value>=None;let mut ty=None;let mut bitcast=None;let mut math=None;let mut matrix=None;let mut geometry=None;let mut low=None;let mut high=None;let mut last=None;
        loop{let step=unsafe{builtin_value_step(cursor,BuiltinValueFacts{..facts},name.as_ptr(),name.len()as u64)};cursor=step.cursor;match step.need{
            BuiltinValueNeed::Type=>{ty=Ty::builtin(name);facts.present=u32::from(ty.is_some());},
            BuiltinValueNeed::Bitcast=>{let actual=operators::BitcastSignature::recognize(name);facts.present=u32::from(actual.is_present());bitcast=Some(actual);},
            BuiltinValueNeed::Math=>{let actual=operators::MathSignature::recognize(name);facts.present=u32::from(actual.is_present());math=Some(actual);},
            BuiltinValueNeed::Matrix=>{let actual=matrix::MatrixBuiltin::recognize(name);facts.present=u32::from(actual!=matrix::MatrixBuiltin::Unknown);matrix=Some(actual);},
            BuiltinValueNeed::Geometry=>{let actual=operators::GeometryBuiltin::recognize(name);facts.present=u32::from(actual!=operators::GeometryBuiltin::Unknown);geometry=Some(actual);},
            BuiltinValueNeed::Values=>{arguments=values.take().unwrap()(self).await?;facts.present=u32::from(arguments.is_some());facts.count=arguments.as_ref().map_or(0,|v|v.len()as u64);},
            BuiltinValueNeed::Empty=>return Ok(None),
            BuiltinValueNeed::Unknown=>return self.fail(span,"B158",format!("未知或未导出的函数或能力 {name}")),
            BuiltinValueNeed::Constructor=>return self.construct_value(ty.take().unwrap(),arguments.take().unwrap(),span).map(Some),
            BuiltinValueNeed::InvokeBitcast=>return self.bitcast_value(name,bitcast.take().unwrap(),arguments.take().unwrap(),span).map(Some),
            BuiltinValueNeed::InvokeMath=>return self.math(name,math.take().unwrap(),arguments.take().unwrap(),span).map(Some),
            BuiltinValueNeed::InvokeMatrix=>return self.matrix_intrinsic(matrix.take().unwrap(),arguments.take().unwrap(),span).map(Some),
            BuiltinValueNeed::InvokeGeometry=>return self.geometry_value(geometry.take().unwrap(),arguments.take().unwrap(),span).map(Some),
            BuiltinValueNeed::BadFunctionTarget=>return self.fail(span,"B265","function_address只取得本进程CPU函数地址"),
            BuiltinValueNeed::BadAddressTarget=>return self.fail(span,"B265","CPU本地地址只能在on cpu位置解释或取得位模式"),
            BuiltinValueNeed::BadFunctionCount=>return self.fail(span,"B153","function_address需要一个cfn实参"),
            BuiltinValueNeed::BadHandleCount=>return self.fail(span,"B153","unsafe_handle需要一个usize实参"),
            BuiltinValueNeed::BadAddressCount=>return self.fail(span,"B153",format!("{name}需要一个实参")),
            BuiltinValueNeed::BadClampCount=>return self.fail(span,"B153","clamp 需要三个参数"),
            BuiltinValueNeed::Pop=>value=arguments.as_mut().unwrap().pop(),
            BuiltinValueNeed::FunctionKind=>facts.function=u32::from(value.as_ref().unwrap().ty.is_c_function()),
            BuiltinValueNeed::BadFunctionKind=>return self.fail(span,"B263","function_address需要cfn原生C签名值"),
            BuiltinValueNeed::FunctionToAddress|BuiltinValueNeed::RawToAddress=>{let mut actual=value.take().unwrap();actual.ty=Ty::builtin("address").unwrap();actual.proof=actual.proof.with_external_borrows(&actual.ty);actual.literal=false;value=Some(actual);},
            BuiltinValueNeed::RequireU64=>self.require_same(&Ty::scalar(Scalar::U64),&value.as_ref().unwrap().ty,span)?,
            BuiltinValueNeed::RequireAddress=>self.require_same(&Ty::builtin("address").unwrap(),&value.as_ref().unwrap().ty,span)?,
            BuiltinValueNeed::HandleLow=>{let actual=self.cast(value.as_ref().unwrap().clone(),Scalar::U32);facts.low_known=u32::from(actual.constant.is_some());facts.low_uniform=u32::from(actual.uniform);low=Some(actual);},
            BuiltinValueNeed::HandleHigh=>{let shift=self.constant(Scalar::U64,32);let shifted=self.binary(">>",value.take().unwrap(),shift,span,None)?;let actual=self.cast(shifted,Scalar::U32);facts.high_known=u32::from(actual.constant.is_some());facts.high_uniform=u32::from(actual.uniform);high=Some(actual);},
            BuiltinValueNeed::HandlePackage=>{let low=low.take().unwrap();let high=high.take().unwrap();let constant=(step.flags&1!=0).then(||vec![low.constant.as_ref().unwrap()[0],high.constant.as_ref().unwrap()[0]]);value=Some(Value{ty:Ty::builtin("handle").unwrap(),regs:vec![low.regs[0],high.regs[0]],proof:bounds::Proof::default(),literal:false,uniform:step.flags&2!=0,constant});},
            BuiltinValueNeed::AddressToBits=>{let value=value.as_mut().unwrap();value.ty=Ty::scalar(Scalar::U64);value.proof.retain_view_borrows(&value.ty);value.literal=false;},
            BuiltinValueNeed::ClampMax=>{let mut source=arguments.take().unwrap().into_iter();let a=source.next().unwrap();let b=source.next().unwrap();last=source.next();value=Some(self.math("max",operators::MathSignature::recognize("max"),vec![a,b],span)?);},
            BuiltinValueNeed::ClampMin=>value=Some(self.math("min",operators::MathSignature::recognize("min"),vec![value.take().unwrap(),last.take().unwrap()],span)?),
            BuiltinValueNeed::Complete=>return Ok(value.take()),
        }}
    }
    fn negative_number(&mut self, literal: &str, span: Span) -> Result<Value> {
        let (ty, bits) = read_literal(self.scope.source(), span, literal, true)?;
        let scalar = ty.components[0].0;
        let mut value = self.constant_value(ty, vec![bits], None);
        value.literal = scalar.size() == 4;
        Ok(value)
    }
    fn unary_value(&mut self,name:&str,value:Value,span:Span)->Result<Value> {
        self.lower_unary_value(name,value,span)
    }
    async fn short_circuit_value(
        &mut self, op: &str, condition: Value, right_span: Span,
        right: impl std::ops::AsyncFnOnce(&mut Self) -> Result<Option<returns::Returned>>,
        modified: impl std::ops::AsyncFnOnce(&Self, &mut BTreeSet<String>) -> Result<()>, span: Span,
    ) -> Result<Option<Value>> {
        let plan=unsafe {short_circuit_plan(SourceOperation {data:op.as_ptr(),length:op.len()as u64})};
        let skip=async |builder:&mut Self|Ok(Some(returns::Returned::Value(Box::new(builder.constant(Scalar::Bool,Bits::from(plan.skipped))))));
        let result=match plan.order {
            ShortCircuitOrder::RightYes=>unsafe {self.world.call(self.selection_after_condition(condition,(right_span,right),(span,skip),modified,span)).await}?,
            ShortCircuitOrder::RightNo=>unsafe {self.world.call(self.selection_after_condition(condition,(span,skip),(right_span,right),async |_,_|Ok(()),span)).await}?,
        };
        self.returned_expression(result,span,true)
    }
    fn member_position(&mut self,p:Place,field:&str,span:Span)->Result<Option<Place>> {
        match unsafe {member_position(u32::from(p.ty().view.is_some()))} {
            MemberPositionNeed::BadView=>self.fail(span,"B185","view 元数据不可修改或按分量访问"),
            MemberPositionNeed::Project=>{let(sub,components)=member_type(p.ty(),field,self.scope.source(),span)?;Ok(Some(p.project(sub,&components)))},
        }
    }
    async fn index_place(&mut self,base:&Expr,index:&Expr)->Result<Option<Place>> {
        let mut cursor=SourceValueCursor {phase:0};let mut facts=IndexPositionFacts {present:0,bounded:0,current:0,same_domain:0,same_shape:0,access:0,whole:0,appending:0};
        let mut data=None;let mut tile=None;let mut view=None;let mut value=None;
        loop {let step=unsafe {index_position_step(cursor,base.signature_node(),IndexPositionFacts {..facts})};cursor=step.cursor;match step.need {
            IndexPositionNeed::Application=>{data=unsafe {self.world.call(self.application_reference(base)).await}?;facts.present=u32::from(data.is_some());},
            IndexPositionNeed::ApplicationIndex=>return unsafe {self.world.call(self.application_index(data.take().unwrap(),index)).await},
            IndexPositionNeed::TileBinding=>{tile=match self.env.get(base.source_view().text(step.name)){Some(Binding::Tile(tile))=>Some(tile.clone()),_=>None};facts.present=u32::from(tile.is_some());},
            IndexPositionNeed::TileIndex=>return unsafe {self.world.call(self.tile_place(tile.take().unwrap(),index)).await},
            IndexPositionNeed::Dataset=>{view=self.dataset_reference(base)?;facts.present=u32::from(view.is_some());if let Some(view)=&view{facts.access=view.access as u32;facts.whole=u32::from(view.whole);}},
            IndexPositionNeed::View=>return unsafe {self.world.call(self.view_place(base,index)).await},
            IndexPositionNeed::Index=>{value=unsafe {self.world.call(self.expr(index)).await}?;facts.present=u32::from(value.is_some());},
            IndexPositionNeed::Type=>self.require_same(&Ty::scalar(Scalar::U32),&value.as_ref().unwrap().ty,index.span())?,
            IndexPositionNeed::Bounds=>{let view=view.as_ref().unwrap();let value=value.as_ref().unwrap();facts.current=u32::from(value.regs[0]==self.global_index);facts.same_domain=u32::from(view.binding==self.domain);facts.same_shape=u32::from(self.program.same_length(view.binding,self.domain));facts.bounded=u32::from(self.index_in(value,IndexDomain::Data(view.binding),self.program.buffers[view.binding].count.unwrap_or(0),None));},
            IndexPositionNeed::BadBounds=>return self.fail(index.span(),"B137","索引有效性无法静态证明；使用有界游标、同域 index()、有效长度条件或形状约束"),
            IndexPositionNeed::Append=>{let mut entries=self.appends.iter();facts.appending=unsafe {position_append(view.as_ref().unwrap().binding as u64,&mut entries,next_position_append)};},
            IndexPositionNeed::BadAppend=>return self.fail(index.span(),"B221","append 的共享输出／计数不能在同一阶段借为普通独占元素"),
            IndexPositionNeed::Domain=>{self.element_domains.insert(view.as_ref().unwrap().binding);},
            IndexPositionNeed::Element=>return Ok(Some(self.dataset_element(view.as_ref().unwrap(),value.as_ref().unwrap().regs[0],step.writable!=0))),
            IndexPositionNeed::Empty=>return Ok(None),
        }}
    }
    fn name_place(&mut self,name:&str,span:Span)->Result<Place> {
        let kind=named_binding_kind(self.env.get(name));
        let mut cursor=SourceValueCursor {phase:0};let mut facts=NamePositionFacts {kind,present:0,arrays:0};let mut place=None;
        loop {let step=unsafe {name_position_step(cursor,NamePositionFacts {..facts})};cursor=step.cursor;match step.need {
            NamePositionNeed::Atomic=>{let Some(Binding::AtomicBorrow(place))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};return Ok(place.clone());},
            NamePositionNeed::Owned=>{let Some(Binding::Owned(owner))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};return Ok(owner.place.clone());},
            NamePositionNeed::ViewElement=>{let Some(Binding::ViewElement {element,..})=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};return Ok(element.place.clone());},
            NamePositionNeed::InspectOwned=>{let Some(Binding::OwnedValue(owner))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};place=owner.place();facts.present=u32::from(place.is_some());},
            NamePositionNeed::ExistingOwned=>return Ok(place.take().unwrap()),
            NamePositionNeed::MaterializeOwned=>{let(key,Binding::OwnedValue(owner))=self.env.remove_entry(name).unwrap()else{unsafe {std::hint::unreachable_unchecked()}};let owner=self.owned_value_binding(owner,true);let place=owner.place().unwrap();self.env.insert(key,Binding::OwnedValue(owner));return Ok(place);},
            NamePositionNeed::ArrayType=>{let Some(Binding::Value(value))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};facts.arrays=u32::from(value.ty.contains_arrays());},
            NamePositionNeed::MaterializeArray=>{let(key,Binding::Value(value))=self.env.remove_entry(name).unwrap()else{unsafe {std::hint::unreachable_unchecked()}};let mut owner=self.materialize_array(value,None);owner.place=owner.place.read_only(LocalRead::Value);let place=owner.place.clone();self.env.insert(key,Binding::Owned(owner));return Ok(place);},
            NamePositionNeed::Bad=>return self.fail(span,"B134",format!("{name} 不是可赋值的元素或局部变量")),
        }}
    }
    fn advance_iterator(&mut self, slot: usize) -> Result<Value> {
        let source=self.loop_cursor().unwrap();
        let one=self.constant(Scalar::U32,1);
        let mut value=self.binary("+",source,one,self.scope.span(),None)?;
        let (_, _, limit) = self.iterators.last().unwrap().as_ref().unwrap();
        value.proof.mark_domain(0, IndexDomain::Upper(limit.identity(), 0));
        self.emit(InstKind::StoreLocal(slot,value.regs[0]));
        Ok(value)
    }
    async fn ray_query_call(&mut self,args:&Expressions,span:Span,any:bool)->Result<Option<Value>>{
        let source=args.source_view();let mut cursor=SourceValueCursor{phase:0};let mut facts=RayQueryFacts{any:u32::from(any),present:0};
        let mut scene=None;let mut origin=None;let mut minimum=None;let mut direction=None;let mut maximum=None;let mut cull=None;let mut cull_back_faces=None;let mut ty=None;let mut regs:Option<Vec<Reg>>=None;let mut result=None;
        loop{let step=unsafe{ray_query_step(cursor,source.storage(),args.source_slice(),RayQueryFacts{..facts})};cursor=step.cursor;match step.need{
            RayQueryNeed::BadArguments=>return self.fail(span,"B183","光线查询需要 acceleration、origin、minimum、direction、maximum，以及可选的 bool 或 cull_none／cull_back／cull_front"),
            RayQueryNeed::MissingName=>return self.fail(span,"B183","光线查询需要命名 acceleration 资源"),
            RayQueryNeed::Binding=>{scene=match self.env.get(source.text(step.name)){Some(Binding::Acceleration(scene))=>Some(*scene),_=>None};facts.present=u32::from(scene.is_some());},
            RayQueryNeed::BadSource=>return self.fail(span,"B183","光线查询需要 read acceleration 资源"),
            RayQueryNeed::Origin=>{origin=unsafe{self.world.call(self.expr(&args.at(1))).await}?;facts.present=u32::from(origin.is_some());},
            RayQueryNeed::Minimum=>{minimum=unsafe{self.world.call(self.expr(&args.at(2))).await}?;facts.present=u32::from(minimum.is_some());},
            RayQueryNeed::Direction=>{direction=unsafe{self.world.call(self.expr(&args.at(3))).await}?;facts.present=u32::from(direction.is_some());},
            RayQueryNeed::Maximum=>{maximum=unsafe{self.world.call(self.expr(&args.at(4))).await}?;facts.present=u32::from(maximum.is_some());},
            RayQueryNeed::Empty=>return Ok(None),
            RayQueryNeed::OriginType=>self.require_same(&Ty::vector(Scalar::F32,3),&origin.as_ref().unwrap().ty,args.at(1).span())?,
            RayQueryNeed::MinimumType=>self.require_same(&Ty::scalar(Scalar::F32),&minimum.as_ref().unwrap().ty,args.at(2).span())?,
            RayQueryNeed::DirectionType=>self.require_same(&origin.as_ref().unwrap().ty,&direction.as_ref().unwrap().ty,args.at(3).span())?,
            RayQueryNeed::MaximumType=>self.require_same(&minimum.as_ref().unwrap().ty,&maximum.as_ref().unwrap().ty,args.at(4).span())?,
            RayQueryNeed::CullBinding=>{facts.present=u32::from(self.env.contains_key(source.text(step.name)));if facts.present==0&&step.mode!=0{cull_back_faces=Some(self.constant(Scalar::U32,u64::from(step.mode)).regs[0]);}},
            RayQueryNeed::Cull=>{cull=unsafe{self.world.call(self.expr(&args.at(5))).await}?;facts.present=u32::from(cull.is_some());},
            RayQueryNeed::CullType=>{let value=cull.take().unwrap();self.require_same(&Ty::scalar(Scalar::Bool),&value.ty,args.at(5).span())?;cull_back_faces=Some(value.regs[0]);},
            RayQueryNeed::AnyType=>ty=Some(Ty::scalar(Scalar::Bool)),
            RayQueryNeed::ClosestType=>ty=Some(Ty::builtin("RayHit").unwrap()),
            RayQueryNeed::Registers=>regs=Some(ty.as_ref().unwrap().components.iter().map(|(scalar,_)|self.reg(*scalar)).collect()),
            RayQueryNeed::AnyResult=>result=Some(RayResult::Any(regs.as_ref().unwrap()[0])),
            RayQueryNeed::ClosestResult=>result=Some(RayResult::Closest(regs.as_ref().unwrap().as_slice().try_into().unwrap())),
            RayQueryNeed::Emit=>self.emit(InstKind::RayQuery{scene:scene.unwrap(),origin:origin.as_ref().unwrap().regs.as_slice().try_into().unwrap(),direction:direction.as_ref().unwrap().regs.as_slice().try_into().unwrap(),minimum:minimum.as_ref().unwrap().regs[0],maximum:maximum.as_ref().unwrap().regs[0],cull_back_faces,result:result.take().unwrap()}),
            RayQueryNeed::Value=>return Ok(Some(Value{proof:bounds::Proof::default(),literal:false,ty:ty.take().unwrap(),regs:regs.take().unwrap(),uniform:false,constant:None})),
        }}
    }
    async fn unsafe_read_call(&mut self, args: &Expressions, span: Span) -> Result<Option<Value>> {
        let storage=args.source_view().storage();let arguments=args.source_slice();let mut cursor=SourceValueCursor {phase:0};
        let mut facts=UnsafeReadFacts {present:0,access:0};let mut data=None;let mut dataset=None;let mut value=None;let mut index=None;
        loop {let step=unsafe {unsafe_read_step(cursor,storage,arguments,UnsafeReadFacts {..facts})};cursor=step.cursor;match step.need {
            UnsafeReadNeed::BadArguments=>return self.fail(span,"B181","unsafe_read 需要 read 数据集与 u32 索引；调用者负责外部索引有效性"),
            UnsafeReadNeed::Application=>{data=unsafe {self.world.call(self.application_reference(&args.at(0))).await}?;facts.present=u32::from(data.is_some());},
            UnsafeReadNeed::ApplicationCpu=>self.application_cpu(data.as_ref().unwrap(),span)?,
            UnsafeReadNeed::Dataset=>{dataset=self.dataset_reference(&args.at(0))?;facts.present=u32::from(dataset.is_some());facts.access=dataset.as_ref().map_or(0,|view|view.access as u32);},
            UnsafeReadNeed::BadAccess=>return self.fail(span,"B181","unsafe_read 需要 read 或本阶段共享只读的 inout 数据集"),
            UnsafeReadNeed::Value=>{value=unsafe {self.world.call(self.expr(&args.at(0))).await}?;facts.present=u32::from(value.is_some());},
            UnsafeReadNeed::Index=>{index=unsafe {self.world.call(self.expr(&args.at(1))).await}?;facts.present=u32::from(index.is_some());},
            UnsafeReadNeed::IndexType=>self.require_same(&Ty::scalar(Scalar::U32),&index.as_ref().unwrap().ty,args.at(1).span())?,
            UnsafeReadNeed::ApplicationRead=>{let index=index.as_ref().unwrap();return unsafe {self.world.call(self.read_place(&data.as_ref().unwrap().element(index,(index.minimum(),index.maximum())),span,None)).await}.map(Some);},
            UnsafeReadNeed::DatasetRead=>return unsafe {self.world.call(self.read_place(&self.dataset_element(dataset.as_ref().unwrap(),index.as_ref().unwrap().regs[0],false),span,None)).await}.map(Some),
            UnsafeReadNeed::ViewRead=>return unsafe {self.world.call(self.unsafe_read_view(value.take().unwrap(),span,args.at(1).span(),async |builder|unsafe {builder.world.call(builder.expr(&args.at(1))).await})).await},
            UnsafeReadNeed::Empty=>return Ok(None),
        }}
    }
    async fn unsafe_read_view(&mut self,view:Value,span:Span,index_span:Span,
        read_index:impl std::ops::AsyncFnOnce(&mut Self)->Result<Option<Value>>)->Result<Option<Value>> {
        let mut cursor=SourceValueCursor {phase:0};let mut facts=UnsafeViewFacts {view:u32::from(view.ty.view.is_some()),present:0};
        let mut read_index=Some(read_index);let mut held=None;let mut evaluated=None;let mut index=None;
        loop {let step=unsafe {unsafe_view_step(cursor,UnsafeViewFacts {..facts})};cursor=step.cursor;match step.need {
            UnsafeViewNeed::BadView=>return self.fail(span,"B181","unsafe_read 需要 read dataset 或不可变 view"),
            UnsafeViewNeed::Hold=>held=Some(self.hold_binding(Binding::Value(view.clone()))),
            UnsafeViewNeed::Index=>evaluated=Some(read_index.take().unwrap()(self).await),
            UnsafeViewNeed::Release=>{self.env.remove(held.as_ref().unwrap());},
            UnsafeViewNeed::Result=>{index=evaluated.take().unwrap()?;facts.present=u32::from(index.is_some());},
            UnsafeViewNeed::IndexType=>self.require_same(&Ty::scalar(Scalar::U32),&index.as_ref().unwrap().ty,index_span)?,
            UnsafeViewNeed::Read=>return unsafe {self.world.call(self.read_place(&Self::view_element(&view,index.as_ref().unwrap().regs[0]),span,None)).await}.map(Some),
            UnsafeViewNeed::Empty=>return Ok(None),
        }}
    }
    fn ordinal_call(&mut self, args: &Expressions, span: Span) -> Result<Option<Value>> {
        let source=args.source_view();let mut cursor=SourceValueCursor {phase:0};
        let mut facts=OrdinalFacts {binding:0,place:0,minimum:0,maximum:0};let mut binding:Option<&Binding>=None;
        let (domain,index,proof)=loop {
            let step=unsafe {ordinal_step(cursor,source.storage(),args.source_slice(),OrdinalFacts {..facts})};cursor=step.cursor;
            match (step.need,binding) {
                (OrdinalNeed::BadArguments,_)=>return self.fail(span,"B168","ordinal 需要一个有界游标"),
                (OrdinalNeed::BadName,_)=>return self.fail(span,"B168","ordinal 需要命名游标"),
                (OrdinalNeed::BadCursor,_)=>return self.fail(span,"B168","ordinal 只能用于元素游标"),
                (OrdinalNeed::Binding,_)=>{
                    binding=self.env.get(source.text(step.name));facts.binding=named_binding_kind(binding);
                    let place=match binding {Some(Binding::Owned(value))=>Some(&value.place),Some(Binding::ViewElement {element,..})=>Some(&element.place),_=>None};
                    facts.place=match place {Some(Place::ApplicationElement {index_range,..})=>{facts.minimum=index_range.0;facts.maximum=index_range.1;1},Some(Place::ViewElement {..})=>3,Some(Place::TileElement {..})=>4,Some(Place::Element {..})=>7,_=>0};
                    if let Some(Binding::ViewElement {view,..})=binding {facts.maximum=Self::view_length(view).maximum();}
                },
                (OrdinalNeed::Application,Some(Binding::Owned(OwnedBinding {place:Place::ApplicationElement {identity,index,..},..})))=>break (IndexDomain::ApplicationData(*identity),*index,bounds::Proof::unsigned(step.minimum,step.maximum)),
                (OrdinalNeed::Dataset,Some(Binding::Owned(OwnedBinding {place:Place::Element {binding,index,..},..})))=>break (IndexDomain::Data(*binding),*index,self.data_index_proof(*binding)),
                (OrdinalNeed::Tile,Some(Binding::Owned(OwnedBinding {place:Place::TileElement {index,..},..})))=>break (IndexDomain::Tile,*index,self.tile_index_proof()),
                (OrdinalNeed::View,Some(Binding::ViewElement {view,element:OwnedBinding {place:Place::ViewElement {index,..},..}}))=>break (IndexDomain::View(view.view_identity()),*index,bounds::Proof::unsigned(step.minimum,step.maximum)),
                _=>unsafe {std::hint::unreachable_unchecked()},
            }
        };
        return Ok(Some(Value {
            proof: self.path_proof(&Ty::scalar(Scalar::U32), proof.with_domains(Domains::from([domain])).with_identity(ValueIdentity::Register(index))),
            literal: false,
            ty: Ty::scalar(Scalar::U32),
            regs: vec![index],
            uniform: false,
            constant: None,
        }));
    }
    pub(super) fn member_value(&mut self, v: Value, field: &str, span: Span) -> Result<Value> {
        match unsafe{member_value_need(u32::from(v.ty.array.is_some()),u32::from(v.ty.view.is_some()),field.as_ptr(),field.len())}{
            MemberValueNeed::ArrayLength=>return Ok(self.constant(Scalar::U32,Bits::from(v.ty.values[0]))),
            MemberValueNeed::ViewLength=>return Ok(Self::view_length(&v)),
            MemberValueNeed::Project=>{},
        }
        let (ty, indices) = member_type(&v.ty, field, self.scope.source(), span)?;
        Ok(Value {
            proof: v.projected_proof(&indices),
            literal: false,
            ty,
            regs: indices.iter().map(|i| v.regs[*i]).collect(),
            uniform: v.uniform,
            constant: v.constant.map(|b| indices.iter().map(|i| b[*i]).collect()),
        })
    }
    #[inline(never)]
    async fn index_expr(&mut self, base: &Expr, index: &Expr, e: &Expr) -> Result<Option<Value>> {
        let resource = self.is_dataset_reference(base)? || matches!(base.kind(), ExprKind::Name(name) if matches!(self.env.get(name), Some(Binding::Tile(_) | Binding::ApplicationData(_))));
        if !resource && !self.is_place(base) {
            let returned = unsafe { self.world.call(self.owned_array_index(e, base, index)).await }?;
            return self.ordinary_return(returned, e.span());
        }
        let Some(p) = unsafe { self.world.call(self.place(e)).await }? else {
            return Ok(None);
        };
        unsafe { self.world.call(self.read_place(&p, e.span(), None)).await }.map(Some)
    }
    #[inline(never)]
    async fn name_expr(&mut self,name:&str,span:Span)->Result<Value> {
        let mut cursor=SourceValueCursor {phase:0};let mut facts=NameValueFacts {present:0,kind:0,constant:0};let mut scope_value=None;let mut place=None;let mut key=None;
        loop {let step=unsafe {name_value_step(cursor,NameValueFacts {..facts})};cursor=step.cursor;match step.need {
            NameValueNeed::Scope=>{scope_value=self.scope.bindings().value(name);facts.present=u32::from(scope_value.is_some());},
            NameValueNeed::ScopeValue=>return Ok(self.constant(Scalar::U32,Bits::from(scope_value.unwrap()))),
            NameValueNeed::Binding=>facts.kind=named_binding_kind(self.env.get(name)),
            NameValueNeed::Value=>{let Some(Binding::Value(value))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};return Ok(value.clone());},
            NameValueNeed::OwnedPlace=>{let Some(Binding::Owned(owner))=self.env.get(name)else{unsafe {std::hint::unreachable_unchecked()}};place=Some(owner.place.clone());},
            NameValueNeed::NamedPlace=>place=Some(self.name_place(name,span)?),
            NameValueNeed::Read=>return unsafe {self.world.call(self.read_place(place.as_ref().unwrap(),span,None)).await},
            NameValueNeed::Resolve=>{key=self.world.resolve(name,self.scope.module(),self.scope.imports(),true).unique();facts.present=u32::from(key.is_some());},
            NameValueNeed::FunctionKind=>facts.constant=u32::from(self.world.functions[key.as_ref().unwrap()].function.kind()==FunctionKind::Constant),
            NameValueNeed::ModuleConstant=>return unsafe {self.world.call(self.module_constant(key.take().unwrap())).await},
            NameValueNeed::Unknown=>return self.fail(span,"B145",format!("未知值 {name}")),
        }}
    }
    fn is_place(&self,e:&Expr)->bool {
        let context=SourcePlaceQuery {builder:self,source:e.source_view()};
        unsafe {source_is_place(e.signature_node(),SourcePlaceQueryHost {context:&context,binding:query_named_binding})!=0}
    }

}
use effects::{BindingUses, collect_binding_uses, expression_assignments};

pub(crate) struct KernelSignature {
    parameters: Vec<Param>,
    bindings: Vec<KernelBinding>,
}

#[derive(Clone)]
struct KernelBinding {
    form: function_inputs::Parameter,
    layout: Option<Ty>,
}

enum DomainBindings<'a> {
    Owned(std::vec::IntoIter<KernelBinding>),
    Shared(std::slice::Iter<'a, KernelBinding>),
    Unqualified,
}

impl Iterator for DomainBindings<'_> {
    type Item = Option<KernelBinding>;

    fn next(&mut self) -> Option<Self::Item> {
        match self {
            Self::Owned(bindings) => bindings.next().map(Some),
            Self::Shared(bindings) => bindings.next().cloned().map(Some),
            Self::Unqualified => Some(None),
        }
    }
}

pub(crate) fn kernel_interface<'a>(
    world: &'a World,
    instance: &'a crate::generics::Instance,
) -> impl std::future::Future<Output = Result<bool>> + 'a {
    kernel_parameters(world, instance, declared_kernel_parameters(instance), |_, _| {})
}

pub(crate) async fn kernel_signature(
    world: &World,
    instance: &crate::generics::Instance,
) -> Result<Option<KernelSignature>> {
    let mut signature = KernelSignature { parameters: Vec::new(), bindings: Vec::new() };
    let eligible = unsafe {
        world.call(kernel_parameters(world, instance, declared_kernel_parameters(instance), |param, binding| {
            signature.parameters.push(param.into_owned());
            signature.bindings.push(binding);
        })).await
    }?;
    Ok(eligible.then_some(signature))
}

fn declared_kernel_parameters(instance: &crate::generics::Instance) -> impl Iterator<Item = ScopeParameter<'_>> {
    instance.definition.function.params().into_iter().map(|parameter| ScopeParameter::Declaration(instance, parameter))
}

async fn kernel_parameters<'a>(
    world: &World,
    instance: &crate::generics::Instance,
    parameters: impl Iterator<Item = ScopeParameter<'a>>,
    mut retain: impl FnMut(Cow<'a, Param>, KernelBinding),
) -> Result<bool> {
    let d=&instance.definition;
    let result=unsafe { world.call(instance.bindings.type_name(world,&d.function.result(),
        (&d.source,&d.module,&d.imports),d.function.span())).await }?;
    if !function_inputs::domain_result(&result) {
        return Ok(false);
    }
    for parameter in parameters {
        let param = match parameter {
            ScopeParameter::Declaration(instance, parameter) =>
                Cow::Owned(unsafe { world.call(instance.parameter(world, parameter)).await }?),
            ScopeParameter::Bound(parameter) => Cow::Borrowed(parameter),
        };
        let parameter = function_inputs::domain_parameter(&param);
        let layout = match parameter.layout {
            function_inputs::DomainLayout::Accept => None,
            function_inputs::DomainLayout::Reject => return Ok(false),
            function_inputs::DomainLayout::PlainLayout => {
                let ty = unsafe { world.call(world
                    .ty(&param.ty, &d.source, param.span, &d.module, &d.imports)).await }?;
                if ty.owns_resources() {
                    return Ok(false);
                }
                Some(ty)
            }
        };
        retain(param, KernelBinding { form: parameter.form, layout });
    }
    Ok(true)
}





#[repr(C)]#[derive(Clone,Copy)]struct BuiltinCallCursor{phase:u32,collective:collective::Form,index:usize}
#[repr(C)]struct BuiltinCallFacts{present:u32,record:u32,in_function:u32,count:usize}
#[repr(u32)]enum BuiltinCallNeed{CFunction,ResultContext,Transfer,Println,TextureSample,Append,TileCollective,TilePublish,TileInput,Subgroup,SubgroupResult,RayQueryAny,UnsafeRead,Ordinal,IndexScope,Index,Unsupported,AtomicStore,Atomic,TileBarrier,RecordValues,RecordLookup,RecordExpression,AddressOf,Values,Argument,ArgumentValue,Empty,ArgumentsComplete,RayQueryClosest}
#[repr(C)]struct BuiltinCallStep{cursor:BuiltinCallCursor,need:BuiltinCallNeed,atomic:atomic::AtomicBuiltin}
unsafe extern "C"{#[link_name="bootstrap.operator_types::builtin_call_step"]fn builtin_call_step(cursor:BuiltinCallCursor,facts:BuiltinCallFacts,bytes:*const u8,length:usize)->BuiltinCallStep;}

#[repr(u32)]#[derive(Clone,Copy)]enum BuiltinValueKind{Other,FunctionAddress,UnsafeHandle,UnsafeAddress,AddressBits,Type,Bitcast,Math,Matrix,Geometry,Clamp}
#[repr(C)]#[derive(Clone,Copy)]struct BuiltinValueCursor{phase:u32,kind:BuiltinValueKind}
#[repr(C)]struct BuiltinValueFacts{present:u32,cpu:u32,count:u64,function:u32,low_known:u32,high_known:u32,low_uniform:u32,high_uniform:u32}
#[repr(u32)]enum BuiltinValueNeed{Type,Bitcast,Math,Matrix,Geometry,Values,Empty,Unknown,Constructor,InvokeBitcast,InvokeMath,InvokeMatrix,InvokeGeometry,BadFunctionTarget,BadAddressTarget,BadFunctionCount,BadHandleCount,BadAddressCount,BadClampCount,Pop,FunctionKind,BadFunctionKind,FunctionToAddress,RequireU64,HandleLow,HandleHigh,HandlePackage,RequireAddress,RawToAddress,AddressToBits,ClampMax,ClampMin,Complete}
#[repr(C)]struct BuiltinValueStep{cursor:BuiltinValueCursor,need:BuiltinValueNeed,flags:u32}
#[repr(C)]#[derive(Clone,Copy)]struct FunctionFromAddressCursor{phase:u32}
#[repr(C)]struct FunctionFromAddressFacts{cpu:u32,explicit_type:u32,count:u64,function:u32,present:u32}
#[repr(u32)]enum FunctionFromAddressNeed{BadTarget,BadArguments,Type,BadSignature,Argument,Empty,RequireAddress,Retype,Complete}
#[repr(C)]struct FunctionFromAddressStep{cursor:FunctionFromAddressCursor,need:FunctionFromAddressNeed}
unsafe extern "C"{
 #[link_name="bootstrap.operator_types::builtin_value_start"]fn builtin_value_start(bytes:*const u8,length:u64)->BuiltinValueCursor;
 #[link_name="bootstrap.operator_types::builtin_value_step"]fn builtin_value_step(cursor:BuiltinValueCursor,facts:BuiltinValueFacts,bytes:*const u8,length:u64)->BuiltinValueStep;
 #[link_name="bootstrap.operator_types::function_from_address_step"]fn function_from_address_step(cursor:FunctionFromAddressCursor,facts:FunctionFromAddressFacts)->FunctionFromAddressStep;
}


#[repr(C)]#[derive(Clone,Copy)]struct SourceValueCursor {phase:u32}
#[repr(C)]#[derive(Clone,Copy)]struct EnvironmentCursor {index:u64,part:u64,phase:u32}
#[repr(C)]struct PromoteStageFacts{roots:u64,components:u64,access:u32,initialized:u32}
#[repr(C)]struct ParallelBuildFacts{prefix:u32,selection:u32,tiles:u32,frame:u32,used:u32,scope:u32,has_native:u32,native_frame:u32,uniform_bytes:u32}
#[allow(dead_code)]
#[repr(u32)]enum ParallelBuildNeed{Prefix,SetPrefix,TileInputs,Body,Access,Appends,Initialize,Tiles,BadSparseTile,Selection,Frame,FrameUse,BindFrame,Scope,Seal,BindScope,CommitFrame,Facts,Publish,Failed}
unsafe extern "C"{

    #[link_name = "bootstrap.function_body::advance_parallel_build"]
    fn advance_parallel_build(phase: &mut u32, facts: &mut ParallelBuildFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelBuildNeed, u32, &mut ParallelBuildFacts) -> u32) -> ParallelBuildNeed;
    #[link_name = "bootstrap.function_body::publish_parallel_stage"]
    fn publish_parallel_stage(facts: &ParallelBuildFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelBuildNeed));

    #[link_name = "bootstrap.function_body::produce_parallel_relations"]
    fn produce_parallel_relations(count: u64, context: *mut std::ffi::c_void, apply: unsafe extern "C" fn(*mut std::ffi::c_void) -> u32) -> u32;
}
#[allow(dead_code)]
#[repr(u32)]enum PromoteStageNeed{Root,Component,Promote}
#[repr(C)]struct StageWriteInitFacts{writes:u64,appends:u64,components:u64,binding:u64,append_output:u64,append_count:u64,selected:u64,access:u32,prefix:u32,selection:u32,local:u32,known:u32}
#[allow(dead_code)]
#[repr(u32)]enum StageWriteInitNeed{Binding,Append,Component,Known,Word,Emit}
#[repr(C)]struct CollectiveInitFacts{stages:u64,components:u64,target:u64,source:u64,count:u64,kind:u32,prefix:u32,target_word:u32,count_word:u32,offset:u32}
#[allow(dead_code)]
#[repr(u32)]enum CollectiveInitNeed{Stage,Descriptor,Component,Word,Emit}
#[repr(C)]struct CollectiveInitStep{need:CollectiveInitNeed,flags:u32,binding:u64,domain:u64,word:u32}
unsafe extern "C"{

    #[link_name = "bootstrap.function_body::promote_stage_roots"]
    fn promote_stage_roots(facts: &mut PromoteStageFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, PromoteStageNeed, u64, &mut PromoteStageFacts));

    #[link_name = "bootstrap.function_body::publish_parallel_initialization"]
    fn publish_parallel_initialization(facts: &mut StageWriteInitFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, StageWriteInitNeed, u64, &mut StageWriteInitFacts));

    #[link_name = "bootstrap.function_body::publish_collective_initialization"]
    fn publish_collective_initialization(facts: &mut CollectiveInitFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, CollectiveInitStep, u64, &mut CollectiveInitFacts));
}
#[repr(C)]struct ParallelOutputFacts {items:u64,components:u64,regions:u64,binding:u64,expected_index:u64,source_binding:u64,source_index:u64,append_output:u64,append_count:u64,access:u32,prefix:u32,selection:u32,present:u32,same_type:u32,offset:u32,bytes:u32,start:u32,end:u32,stored:u32}
#[allow(dead_code)]
#[repr(u32)]enum ParallelOutputNeed {Old,Atomic,Component,Region,Join,Forget,Assign,Appends,Append,Elements,Element,Type,Proof}
#[repr(C)]struct ParallelEffectsFacts {writes:u64,regions:u64,guarantees:u64,output:u32}
#[allow(dead_code)]
#[repr(u32)]enum ParallelEffectsNeed {Binding,Output,Written,Elements,Grant}
unsafe extern "C" {

    #[link_name = "bootstrap.function_body::produce_parallel_output"]
    fn produce_parallel_output(facts: &mut ParallelOutputFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelOutputNeed, u64, &mut ParallelOutputFacts));

    #[link_name = "bootstrap.function_body::publish_parallel_effects"]
    fn publish_parallel_effects(facts: &mut ParallelEffectsFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelEffectsNeed, u64, &mut ParallelEffectsFacts));
}
#[repr(C)]struct RootEnvironmentFacts {roots:u64,components:u64,kind:u32}
#[allow(dead_code)]
#[repr(u32)]enum RootEnvironmentNeed {Entry,Texture,Acceleration,Data,Literal,BeginUniform,UniformComponent,BindUniform}
#[repr(C)]struct ParallelPrepareFacts {present:u32,access:u32,initialized:u32,cpu:u32,known_domain:u32,domain_count:u32,known_selection:u32,selection_count:u32}
#[allow(dead_code)]
#[repr(u32)]enum ParallelPrepareNeed {Root,BadRoot,Prefix,Selection,Initialized,BadSelection,Counts,BadCapacity,Builder,Frame,Context,Roots,Index,Refine,Name,BadName,Initialize,Complete,Failed}
#[repr(C)]struct ParallelPrepareStep {need:ParallelPrepareNeed,spelling:crate::syntax::wire::Text,expression:u64}
#[repr(C)]struct ParallelInitializeFacts {views:u64,components:u64,binding:u64,domain:u64,access:u32,present:u32,domain_access:u32}
#[allow(dead_code)]
#[repr(u32)]enum ParallelInitializeNeed {Element,View,Component,Initialized,Mark,BindElement,Reset,AliasView,SameLength,Alias}
unsafe extern "C" {

    #[link_name = "bootstrap.function_body::materialize_stage_roots"]
    fn materialize_stage_roots(facts: &mut RootEnvironmentFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, RootEnvironmentNeed, u64, &mut RootEnvironmentFacts));

    #[link_name = "bootstrap.function_body::advance_parallel_prepare"]
    fn advance_parallel_prepare(resumed: u32, source: crate::syntax::wire::SignatureNode, facts: &mut ParallelPrepareFacts,
        context: *mut std::ffi::c_void, apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelPrepareStep, &mut ParallelPrepareFacts) -> u32) -> ParallelPrepareStep;

    #[link_name = "bootstrap.function_body::initialize_parallel_environment"]
    fn initialize_parallel_environment(facts: &mut ParallelInitializeFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, ParallelInitializeNeed, u64, u32, &mut ParallelInitializeFacts));
}
#[allow(dead_code)]
#[derive(Clone, Copy)]
#[repr(u32)]
enum StageForm { Invalid, Parallel, Expression, Let, If, For, Return, Boundary }

#[derive(Clone, Copy)]
#[repr(C)]
struct StageSyntax {
    form: StageForm,
    name: crate::syntax::wire::Text,
    expression: u64,
    extra: crate::syntax::wire::Optional<u64>,
    body: crate::syntax::wire::Slice,
    alternate: crate::syntax::wire::Slice,
}

#[repr(C)]
struct StageSequenceSource { present: u32, source: crate::syntax::wire::SignatureNode }

#[repr(C)]
struct StageDispatch { present: u32, syntax: StageSyntax }

#[repr(C)]
struct StageSequenceHost {
    next: unsafe extern "C" fn(*mut std::ffi::c_void) -> StageSequenceSource,
    begin: unsafe extern "C" fn(*mut std::ffi::c_void),
    outputs: unsafe extern "C" fn(*mut std::ffi::c_void),
}

#[allow(dead_code)]
#[repr(u32)]
enum StageControlPhase { Start, Annotation, LetValue, Condition, IfBody, First, Last, Iteration }

#[repr(C)]
struct StageControlCursor { phase: StageControlPhase, index: u32, last: u32 }

#[derive(Default)]
#[repr(C)]
struct StageControlFacts { literal: u32, same_type: u32, bits: u32, returned: u32 }

#[allow(dead_code)]
#[repr(u32)]
enum StageControlNeed {
    Invalid, BadLetName, BadCounterName, Annotation, LetValue, Condition, BadCondition, BadBoolean,
    IfBody, First, Last, BadBound, Iteration, Return, Complete,
}

#[allow(dead_code)]
#[repr(u32)]
enum StageControlAction { HasName, Bind, ConditionValue, IfOrigin, FirstValue, LastValue, BeginFor, IterationOrigin, ForOrigin, Boundary }

#[repr(C)]
struct StageControlRequest { need: StageControlNeed, expression: u64, body: crate::syntax::wire::Slice }

#[allow(dead_code)]
#[repr(u32)]
enum StageExpressionPhase { Start, Custom, Prepared, Executed }

#[repr(C)]
struct StageExpressionState { phase: StageExpressionPhase, custom_map: u32 }

#[allow(dead_code)]
#[repr(u32)]
enum StageExpressionAction { Resolve, BeginSegment, Clear, Sort, Compact, Reduce, SegmentedReduce, Scan, SegmentedScan, ResetBoundary, ResetFirst }

#[allow(dead_code)]
#[repr(u32)]
enum StageExpressionNeed {
    CustomReduce, CustomScan, CustomSegmentedScan, CustomSegmentedReduce,
    CallPrepare, CallExecute, Invalid, Unknown, Failed, Complete,
}

#[repr(C)]
struct StageExpressionSyntax {
    name: crate::syntax::wire::Text,
    arguments: crate::syntax::wire::Slice,
    types: crate::syntax::wire::Optional<crate::syntax::wire::Slice>,
}

#[allow(dead_code)]
#[repr(u32)]
enum StageRootQuery { Binding, Scope, Constant }

#[allow(dead_code)]
#[repr(u32)]
enum StageRootNeed { Bound, ScopeValue, Constant, Unknown, StaticU32, Number, Expression }

#[repr(C)]
struct StageRootRequest { need: StageRootNeed, spelling: crate::syntax::wire::Text, bits: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.function_body::advance_stage_sequence"]
    fn advance_stage_sequence(started: &mut u32, returned: u32, context: *mut std::ffi::c_void, host: StageSequenceHost) -> StageDispatch;
    #[link_name = "bootstrap.function_body::advance_stage_control"]
    fn advance_stage_control(
        cursor: &mut StageControlCursor, syntax: StageSyntax, facts: &mut StageControlFacts, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, StageControlAction, u32, u64, &mut StageControlFacts) -> u32,
    ) -> StageControlRequest;
    #[link_name = "bootstrap.function_body::advance_stage_expression"]
    fn advance_stage_expression(
        state: &mut StageExpressionState, source: crate::syntax::wire::SignatureNode, context: *mut std::ffi::c_void,
        apply: unsafe extern "C" fn(*mut std::ffi::c_void, StageExpressionAction, StageExpressionSyntax, crate::ir::CollectiveOperator) -> u32,
    ) -> StageExpressionNeed;
    #[link_name = "bootstrap.function_body::route_stage_root"]
    fn route_stage_root(
        source: crate::syntax::wire::SignatureNode, context: *mut std::ffi::c_void,
        query: unsafe extern "C" fn(*mut std::ffi::c_void, StageRootQuery, crate::syntax::wire::Text) -> u32,
    ) -> StageRootRequest;
}

#[repr(u32)]enum SourceValueNeed {BadFunction,BadCooperate,StaticU32,Bool,Number,Name,Specialized,Member,Index,Select,Target,ConstructType,Construct,Returned,FinishReturned,Negative,Operand,Unary,Left,Right,Binary,Condition,RequireCondition,ShortCircuit,Empty}
#[repr(C)]struct SourceValueStep {cursor:SourceValueCursor,need:SourceValueNeed,spelling:crate::syntax::wire::Text,first:u64,second:u64,third:u64,arguments:crate::syntax::wire::Slice,bits:u32,target:Target}
#[repr(u32)]enum ReturnedValueNeed {Empty,Ordinary,Value,Bool,Complete}
#[repr(C)]struct ReturnedValueStep {cursor:SourceValueCursor,need:ReturnedValueNeed}
#[repr(C)]struct SourceOperation {data:*const u8,length:u64}
#[repr(u32)]enum ShortCircuitOrder {RightYes,RightNo}
#[repr(C)]struct ShortCircuitPlan {order:ShortCircuitOrder,skipped:u32}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::source_value_step"]fn source_value_step(cursor:SourceValueCursor,source:crate::syntax::wire::SignatureNode,present:u32)->SourceValueStep;
 #[link_name="bootstrap.function_body::returned_value_step"]fn returned_value_step(cursor:SourceValueCursor,continuing:u32,boolean:u32)->ReturnedValueStep;
 #[link_name="bootstrap.function_body::short_circuit_plan"]fn short_circuit_plan(operation:SourceOperation)->ShortCircuitPlan;
}


#[repr(u32)]enum SourcePlaceNeed {Name,Bind,External,Parent,Project,Index,Bad,Empty}
#[repr(C)]struct SourcePlaceStep {cursor:SourceValueCursor,need:SourcePlaceNeed,spelling:crate::syntax::wire::Text,first:u64,second:u64,types:crate::syntax::wire::Slice,arguments:crate::syntax::wire::Slice}
#[repr(u32)]enum MemberPositionNeed {Project,BadView}
#[repr(u32)]enum MemberValueNeed {ArrayLength,ViewLength,Project}
#[repr(C)]struct NamePositionFacts {kind:u32,present:u32,arrays:u32}
#[repr(u32)]enum NamePositionNeed {Atomic,Owned,ViewElement,InspectOwned,ExistingOwned,MaterializeOwned,ArrayType,MaterializeArray,Bad}
#[repr(C)]struct NamePositionStep {cursor:SourceValueCursor,need:NamePositionNeed}
#[repr(C)]struct IndexPositionFacts {present:u32,bounded:u32,current:u32,same_domain:u32,same_shape:u32,access:u32,whole:u32,appending:u32}
#[repr(u32)]enum IndexPositionNeed {Application,ApplicationIndex,TileBinding,TileIndex,Dataset,View,Index,Type,Bounds,BadBounds,Append,BadAppend,Domain,Element,Empty}
#[repr(C)]struct IndexPositionStep {cursor:SourceValueCursor,need:IndexPositionNeed,name:crate::syntax::wire::Text,writable:u32}
#[repr(C)]struct PositionAppend {present:u32,output:u64,count:u64,word:u32}
#[repr(C)]struct ViewPositionFacts {placed:u32,present:u32,dataset:u32,indexed:u32,continuing:u32,kind:u32,array:u32}
#[repr(u32)]enum ViewPositionNeed {Parent,DatasetType,IndexedType,Reference,ApplicationIndex,Read,Returned,Kind,OwnedArray,HoldDataset,HoldOwned,Ordinary,ArrayType,Materialize,ArrayPlace,View,Empty}
#[repr(C)]struct ViewPositionStep {cursor:SourceValueCursor,need:ViewPositionNeed}
type PositionAppendIter<'a>=std::collections::btree_map::Iter<'a,usize,PrefixCount>;
unsafe extern "C" fn next_position_append(entries:*mut PositionAppendIter<'_>)->PositionAppend {
 match unsafe {&mut *entries}.next(){Some((output,count))=>PositionAppend {present:1,output:*output as u64,count:count.binding as u64,word:count.word},None=>PositionAppend {present:0,output:0,count:0,word:0}}
}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::source_place_step"]fn source_place_step(cursor:SourceValueCursor,source:crate::syntax::wire::SignatureNode,present:u32)->SourcePlaceStep;
 #[link_name="bootstrap.function_body::member_position"]fn member_position(view:u32)->MemberPositionNeed;
 #[link_name="bootstrap.function_body::member_value_need"]fn member_value_need(array:u32,view:u32,bytes:*const u8,length:usize)->MemberValueNeed;
 #[link_name="bootstrap.function_body::name_position_step"]fn name_position_step(cursor:SourceValueCursor,facts:NamePositionFacts)->NamePositionStep;
 #[link_name="bootstrap.function_body::index_position_step"]fn index_position_step(cursor:SourceValueCursor,source:crate::syntax::wire::SignatureNode,facts:IndexPositionFacts)->IndexPositionStep;
 #[link_name="bootstrap.function_body::position_append"]fn position_append(binding:u64,context:*mut PositionAppendIter<'_>,next:unsafe extern "C" fn(*mut PositionAppendIter<'_>)->PositionAppend)->u32;
 #[link_name="bootstrap.function_body::view_position_step"]fn view_position_step(cursor:SourceValueCursor,facts:ViewPositionFacts)->ViewPositionStep;
}


#[repr(C)]struct LexicalCursor {phase:u32,flags:u32,index:u64,part:u64}
#[repr(u32)]enum LexicalNeed {Enter,Statement,After,Finish,Release,Retain,Complete}
#[repr(C)]struct LexicalStep {cursor:LexicalCursor,need:LexicalNeed}
#[repr(C)]struct SourceStatementFacts {present:u32,entry:u32}
#[repr(u32)]enum SourceStatementNeed {Bind,Declare,Let,Assign,Expression,Condition,RequireBool,Conditional,InitialLoop,While,For,LoopControl,Match,Return,Parallel,Entry,BadPhase,Seek,Complete}
#[repr(C)]struct SourceStatementStep {cursor:SourceValueCursor,need:SourceStatementNeed,name:crate::syntax::wire::Text,operation:crate::syntax::wire::Text,first:u64,second:u64,body:crate::syntax::wire::Slice,other:crate::syntax::wire::Slice,present:u32}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::start"]fn lexical_start()->LexicalCursor;
 #[link_name="bootstrap.function_body::lexical_block_step"]fn lexical_block_step(cursor:LexicalCursor,count:u64,continuing:u32)->LexicalStep;
 #[link_name="bootstrap.function_body::source_statement_step"]fn source_statement_step(cursor:SourceValueCursor,source:crate::syntax::wire::SignatureNode,facts:SourceStatementFacts)->SourceStatementStep;
}


fn named_binding_kind(binding:Option<&Binding>)->u32 {
    match binding {None=>0,Some(Binding::AtomicBorrow(_))=>1,Some(Binding::Owned(_))=>2,Some(Binding::OwnedValue(_))=>3,Some(Binding::Value(_))=>4,Some(Binding::ViewElement {..})=>5,Some(_)=>6}
}
#[repr(C)]struct ReadPlaceFacts {owns:u32,kind:u32,access:u32,reference:u32,memory:u32,known:u32,input:u32,current:u32,field_address:u32,indexed_base:u32,components:u64,words:u64,fields:u64}
#[repr(u32)]enum ReadPlaceNeed {Access,Owns,Kind,OwnedError,AtomicError,AtomicTileError,AtomicDataError,IndexedAtomicError,ReferenceMemory,Address,RememberRead,Memory,Initialize,Zero,LoadReference,LoadView,LoadTile,LoadLocal,LoadData,Proof,Snapshot,BorrowFields,BorrowField,SetBorrow,ExternalProof,DatasetEffect,ApplicationRead,ApplicationProof,TileInput,DataAccess,DataCross,FinishApplication,Finish,ShareBorrow,IndexedRead,IndexedAccess,LoadIndexedLocal,LoadIndexed}
#[repr(C)]struct ReadPlaceStep {cursor:LexicalCursor,need:ReadPlaceNeed,flags:u32}
#[repr(C)]struct NameValueFacts {present:u32,kind:u32,constant:u32}
#[repr(u32)]enum NameValueNeed {Scope,ScopeValue,Binding,Value,OwnedPlace,NamedPlace,Read,Resolve,FunctionKind,ModuleConstant,Unknown}
#[repr(C)]struct NameValueStep {cursor:SourceValueCursor,need:NameValueNeed}
struct SourcePlaceQuery<'a,'b,'c> {builder:&'a Builder<'b>,source:crate::syntax::SourceView<'c>}
#[repr(C)]struct SourcePlaceQueryHost<'a,'b,'c> {context:*const SourcePlaceQuery<'a,'b,'c>,binding:unsafe extern "C" fn(*const SourcePlaceQuery<'a,'b,'c>,crate::syntax::wire::Text)->u32}
unsafe extern "C" fn query_named_binding(context:*const SourcePlaceQuery<'_,'_,'_>,name:crate::syntax::wire::Text)->u32 {
    let context=unsafe {&*context};named_binding_kind(context.builder.env.get(context.source.text(name)))
}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::read_place_step"]fn read_place_step(cursor:LexicalCursor,facts:ReadPlaceFacts)->ReadPlaceStep;
 #[link_name="bootstrap.function_body::name_value_step"]fn name_value_step(cursor:SourceValueCursor,facts:NameValueFacts)->NameValueStep;
 #[link_name="bootstrap.function_body::source_is_place"]fn source_is_place(source:crate::syntax::wire::SignatureNode,host:SourcePlaceQueryHost<'_,'_,'_>)->u32;
}

#[repr(C)]struct WritePlaceFacts {views:u32,persistent:u32,kind:u32,access:u32,writable:u32,memory:u32,pending:u32,resolved:u32,field_address:u32,unique:u32,iterator:u32,loops_empty:u32,indexed_base:u32,words:u64,values:u64,fields:u64}
#[repr(u32)]enum WritePlaceNeed {Access,ViewType,ViewPayloadError,Owned,ViewAvailable,Same,Kind,NumericProof,ReferenceMemory,Pending,Resolved,Snapshot,AddressWrite,BorrowFields,BorrowField,AddField,Memory,AtomicError,AtomicTileError,AtomicDataError,IndexedAtomicError,ReadOnlyError,ViewError,TileError,WriteError,Unique,DuplicateError,Writable,AssignProof,Initialize,Zero,DatasetEffect,CaptureProof,Alias,ApplicationWrite,AssignApplicationProof,CompleteWrites,DataAccess,StoreReference,StoreLocal,StoreData,Complete,IndexedWritable,IndexedAccess,IndexedWrite,StoreIndexedLocal,StoreIndexed}
#[repr(C)]struct WritePlaceStep {cursor:LexicalCursor,need:WritePlaceNeed}
unsafe extern "C" {#[link_name="bootstrap.function_body::write_place_step"]fn write_place_step(cursor:LexicalCursor,facts:WritePlaceFacts)->WritePlaceStep;}

#[repr(C)]struct UnsafeReadFacts {present:u32,access:u32}
#[repr(u32)]enum UnsafeReadNeed {BadArguments,Application,ApplicationCpu,Dataset,BadAccess,Value,Index,IndexType,ApplicationRead,DatasetRead,ViewRead,Empty}
#[repr(C)]struct UnsafeReadStep {cursor:SourceValueCursor,need:UnsafeReadNeed}
#[repr(C)]struct UnsafeViewFacts {view:u32,present:u32}
#[repr(u32)]enum UnsafeViewNeed {BadView,Hold,Index,Release,Result,IndexType,Read,Empty}
#[repr(C)]struct UnsafeViewStep {cursor:SourceValueCursor,need:UnsafeViewNeed}
unsafe extern "C" {
 #[link_name="bootstrap.function_body::unsafe_read_step"]fn unsafe_read_step(cursor:SourceValueCursor,source:crate::syntax::wire::StorageView,arguments:crate::syntax::wire::Slice,facts:UnsafeReadFacts)->UnsafeReadStep;
 #[link_name="bootstrap.function_body::unsafe_view_step"]fn unsafe_view_step(cursor:SourceValueCursor,facts:UnsafeViewFacts)->UnsafeViewStep;
}

#[repr(C)]struct OrdinalFacts {binding:u32,place:u32,minimum:u32,maximum:u32}
#[repr(u32)]enum OrdinalNeed {BadArguments,BadName,Binding,BadCursor,Application,Dataset,Tile,View}
#[repr(C)]struct OrdinalStep {cursor:SourceValueCursor,need:OrdinalNeed,name:crate::syntax::wire::Text,minimum:u32,maximum:u32}
unsafe extern "C" {#[link_name="bootstrap.function_body::ordinal_step"]fn ordinal_step(cursor:SourceValueCursor,source:crate::syntax::wire::StorageView,arguments:crate::syntax::wire::Slice,facts:OrdinalFacts)->OrdinalStep;}

#[repr(C)]struct RayQueryFacts{any:u32,present:u32}
#[repr(u32)]enum RayQueryNeed{BadArguments,MissingName,Binding,BadSource,Origin,Minimum,Direction,Maximum,Empty,OriginType,MinimumType,DirectionType,MaximumType,CullBinding,Cull,CullType,AnyType,ClosestType,Registers,AnyResult,ClosestResult,Emit,Value}
#[repr(C)]struct RayQueryStep{cursor:SourceValueCursor,need:RayQueryNeed,name:crate::syntax::wire::Text,mode:u32}
unsafe extern "C"{#[link_name="bootstrap.function_body::ray_query_step"]fn ray_query_step(cursor:SourceValueCursor,source:crate::syntax::wire::StorageView,arguments:crate::syntax::wire::Slice,facts:RayQueryFacts)->RayQueryStep;}

// Call selection is in B. The World and Builder lend their original typed products.
mod invocation {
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
    enum SpecializedNeed{Bind,UnsafeFunction,UnsafePosition,ReadPosition,View,VariantType,VariantValue,Result,RecordName,Record,FunctionName,Call,LayoutType=14,LayoutSize,LayoutAlign,InvalidLayout,Unknown,Flow,Value,Empty,VariantOwned}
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
     let mut key:Option<String>=None;let mut ty:Option<Ty>=None;let mut value:Option<Value>=None;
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
       SpecializedNeed::Call=>{
        let input = unsafe { explicit.as_ref().unwrap_unchecked() }.arguments.as_slice();
        let bound = builder.bind_invocation(unsafe { key.take().unwrap_unchecked() }, &args, expression.span(), Some(input), None).await?;
        explicit.take();
        if let Some((instance, arguments)) = bound {
         value = unsafe { world.call(builder.invoke_instance(instance, arguments, expression.span(), Some(&args))).await }?;
        }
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
    enum ReturnedNeed{Other,Task,TypeCall,AliasBuiltin,AliasType,Environment,Indirect,LocalFunction,Bind,VariantType,VariantValue,Dataset,ExpectedOwns,ExpectedOwnedResult,ResultType,OwnedResult,RecordName,RecordType,OwnedRecord,FunctionName,Call,Ambiguous=23,Specialized=25,ExpectedResult,MissingResult,Resize,TakeLast,Own,IntoInner,Builtin,Propagate,VariantOwned,TaskType,RecordValue}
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
     let mut key=None;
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
       ReturnedNeed::Call=>{
        let input = if matches!(call.syntax.form,CallForm::Explicit) {
         Some(unsafe { explicit.as_ref().unwrap_unchecked() }.arguments.as_slice())
        } else { None };
        let bound = builder.bind_invocation(unsafe { key.take().unwrap_unchecked() }, &args, expression.span(), input, None).await?;
        drop((explicit.take(),result_ty.take(),record_ty.take()));
        let Some((instance, arguments)) = bound else { return Ok(None); };
        return unsafe { world.call(builder.invoke_returned(instance, arguments, expression.span(), None, Some(&args))).await };
       }
       ReturnedNeed::Ambiguous=>return builder.fail(expression.span(),"B158",format!("函数名称 {name} 有多个可见声明，须使用模块限定名")),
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
      builder.require_returned_projection(expression)?;
      let mut returned=returned_with(builder,expression,None,call).await?;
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
    enum TargetNeed { Unknown, InvalidDomain, Call }

    unsafe extern "C" {
        #[link_name = "bootstrap.source_call::target_start"]
        fn b_target_start(source: wire::SignatureNode, entry: u32, target: Target) -> TargetStart;
        #[link_name = "bootstrap.source_call::target_declaration"]
        fn target_declaration(declaration: TargetDeclaration) -> TargetNeed;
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
            let key = world.resolve(name, self.scope.module(), self.scope.imports(), true).unique();
            let declaration = match key.as_ref().map(|key| world.functions[key].execution) {
                None => TargetDeclaration::Missing,
                Some(crate::frontend::Requirement::Domain) => TargetDeclaration::Domain,
                Some(_) => TargetDeclaration::Ordinary,
            };
            match unsafe { target_declaration(declaration) } {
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
                TargetNeed::Call => {}
            }

            let args = call.list::<wire::ExprNode>(syntax.arguments);
            let types = (syntax.types.present != 0).then(|| call.list::<wire::ArgumentNode>(syntax.types.value));
            let explicit = types.as_ref().map(|types| (types, call.span()));
            let bound = self.bind_invocation(unsafe { key.unwrap_unchecked() }, &args, span, None, explicit).await?;
            let Some((instance, arguments)) = bound else { return Ok(None); };
            let input = DomainInput::Declaration { instance: &instance, signature: None };
            unsafe { world.call(self.application_execute(input, arguments, target, span)).await }
        }
    }

    use cooperative::{Argument,parameter_type};
    use returns::Returned;
    use std::ffi::c_void;
    #[derive(Default)]
    #[repr(C)] struct Phase{phase:u32}
    #[derive(Clone,Copy)]
    #[repr(C)] struct InvokeFacts{external:u32,compiled:u32,domain:u32,application:u32,entry:u32,target:u32,callee_target:u32,kind:u32,kernel:u32}
    #[repr(u32)] enum InvokeNeed{External,InvalidCompiledTarget,Native,Kernel,Domain,InvalidDomain,InvalidCooperative,InvalidConstant,Inline}
    #[repr(C)] struct CooperateDeclaration{present:u32,kind:u32,parameters:u64}
    #[repr(u32)] enum CooperateNeed{InvalidRoot,Unknown,InvalidKind,CountMismatch,Call}
    #[repr(u32)] enum CallBinding{Empty,Bound,Explicit}
    #[repr(C)] pub(super) struct ParameterFacts{access:Access,tile:u32,kind:u32,target:u32,owns:u32,views:u32}
    #[repr(u32)] pub(super) enum ParameterError{None,Owned,Tile,Atomic}
    #[derive(Clone,Copy,Default)]
    #[repr(C)] struct InlineCursor{index:u64,part:u64,phase:u32,initialization:u32,bounds:u32}
    #[derive(Clone,Copy,Default)]
    #[repr(C)] struct Count{present:u32,value:u32}
    impl From<Option<u32>> for Count{fn from(value:Option<u32>)->Self{match value{None=>Self{present:0,value:0},Some(value)=>Self{present:1,value}}}}

    impl Builder<'_> {
        async fn bind_invocation(
            &mut self,
            key: String,
            args: &Expressions,
            span: Span,
            bound: Option<&[GenericArgument]>,
            explicit: Option<(&crate::syntax::List<wire::ArgumentNode>, Span)>,
        ) -> Result<Option<(generics::Instance, Vec<Argument>)>> {
            let world = self.world;
            let arguments = unsafe { world.call(self.function_arguments(&key, args, span)).await }?;
            let types = match unsafe { bind_invocation(arguments.is_some().into(), explicit.is_some().into()) } {
                CallBinding::Empty => return Ok(None),
                CallBinding::Bound => bound.map(Cow::Borrowed),
                CallBinding::Explicit => {
                    let (source, span) = unsafe { explicit.unwrap_unchecked() };
                    let context = (self.scope.source(), self.scope.module(), self.scope.imports());
                    let types = unsafe { world.call(self.scope.bindings().arguments(world, source, context, span)).await }?;
                    Some(Cow::Owned(types))
                }
            };
            let arguments = unsafe { arguments.unwrap_unchecked() };
            let instance = unsafe { world.call(self.specialized_arguments(key, &arguments, types.as_deref(), span)).await }?;
            Ok(Some((instance, arguments)))
        }

        pub(super) async fn specialized_arguments(
            &self, key: String, arguments: &[Argument], explicit: Option<&[GenericArgument]>, span: Span,
        ) -> Result<generics::Instance> {
            use generics::Actual;
            let project = |index: usize| match &arguments[index] {
                Argument::Acceleration(_) => Actual { ty: None, count: None },
                Argument::Texture(texture) => Actual { ty: None, count: texture.shape(self.program) },
                Argument::OwnedValue(value) | Argument::OwnedReference { value, .. } =>
                    Actual::value(&value.value.ty),
                Argument::Value(value) => Actual::value(&value.ty),
                Argument::Dataset(view) => Actual {
                    ty: Some(std::borrow::Cow::Borrowed(self.dataset_layout(view).1)),
                    count: self.program.buffers[view.binding].count,
                },
                Argument::BorrowedData(reference) =>
                    Actual::dataset(reference.element_layout().1, reference.count),
                Argument::ApplicationData(data) => Actual::dataset(&data.ty, data.count),
                Argument::Scoped { value, .. } => match value {
                    Returned::Dataset(data) => Actual::dataset(&data.ty, data.count),
                    Returned::OwnedValue(value) => Actual::value(&value.value.ty),
                    Returned::Value(value) => Actual::value(&value.ty),
                    Returned::Unit => unreachable!(),
                },
                Argument::Tile(view) => Actual::value(&view.ty),
                Argument::Atomic(place) => Actual::value(place.ty()),
                Argument::Reference(binding) => Actual::value(binding.place.ty()),
            };
            let context = (self.scope.source(), self.scope.module(), self.scope.imports());
            unsafe {
                self.world.call(generics::specialize_projected(
                    self.world, &key, arguments.len(), &project, explicit, context, span,
                )).await
            }
        }
    }
    #[derive(Clone,Copy,Default)]
    #[repr(C)] struct InlineFacts{
     target:u32,callee_target:u32,kind:u32,recursive:u32,
     parameters:u64,arguments:u64,access:u32,dataset:u32,tile:u32,acceleration:u32,texture:u32,counted:u32,argument:u32,actual_access:u32,
     expected_count:Count,actual_count:Count,unit:u32,never:u32,result_ready:u32,result_borrows:u32,result_owns:u32,result_facts:u32,
     input_plain:u32,continuing:u32,items:u64,held:u64,positions:u64,parameter_position:u32,declared:u32,
    }
    #[allow(dead_code)]
    #[repr(u32)] enum InlineNeed{
     Recursion, UnwrapScoped, MaterializeRead, Acceleration, DatasetType, DatasetWrite, DatasetAccess,
     Dataset, Atomic, ReferenceType, ReferenceRead, ReferenceWrite, ReferenceInOut, TileType,
     Tile, Value, EnterEnvironment, EnterContext, EnterCooperativeContext, InitializationInputs, ResultFacts,
     IsolateInitialization, Materialize, BoundsInputs, EnterPath, RestoreInitialization, MarkResult, PopCall,
     RestorePath, JoinPath, ReturnedStorage, RestoreEnvironment, InspectUpdate, InspectPosition, InsertScope,
     FilterInitialization, OutputDeclared, ForgetOutput, InitializeOutput, BeginProofs, RestoreContext, InvalidTarget,
     Native, InvalidRecursion, ResultName, Parameter, InvalidAcceleration, Texture, InvalidTexture,
     ParameterType, InvalidDatasetAccess, DatasetShape, InvalidShape, InvalidTileAccess, InvalidArgument, Resolve,
     Prove, Assume, AssignedNames, ResultProperties, OutputInputs, Body, Update,
     AssignProof, FinishScoped, Complete, Next, Failed,
    }
    #[repr(C)] struct BindingItem{present:u32,value:*const Value}
    #[repr(C)] struct EnvironmentHost{next:unsafe extern "C" fn(*mut c_void)->BindingItem,borrows:unsafe extern "C" fn(*const Value)->u32,owns:unsafe extern "C" fn(*const Value)->u32,facts:unsafe extern "C" fn(*const Value)->u32}
    #[repr(C)] struct PositionHost{next:unsafe extern "C" fn(*mut c_void,*const Position)->u32}
    unsafe extern "C"{
     #[link_name="bootstrap.call_execution::advance_invoke"]fn b_advance_invoke(cursor:*mut Phase,facts:InvokeFacts)->InvokeNeed;
     #[link_name="bootstrap.call_execution::cooperate_declaration"]
     fn cooperate_declaration(root:u32, arguments:u64, context:*mut c_void,
      resolve:unsafe extern "C" fn(*mut c_void)->CooperateDeclaration)->CooperateNeed;
     #[link_name="bootstrap.call_execution::bind_invocation"]
     fn bind_invocation(present:u32, explicit_source:u32)->CallBinding;
     #[link_name="bootstrap.call_execution::parameter_error"]fn b_parameter_error(facts:ParameterFacts)->ParameterError;
     #[link_name="bootstrap.call_execution::advance_inline"]
     fn b_advance_inline(cursor:&mut InlineCursor,facts:&mut InlineFacts,context:*mut c_void,
      apply:unsafe extern "C" fn(*mut c_void,InlineNeed,u64,u64,&mut InlineFacts)->u32)->InlineNeed;
     #[link_name="bootstrap.call_execution::environment_plain"]fn b_environment_plain(iterator:*mut c_void,facts:u32,host:EnvironmentHost)->u32;
     #[link_name="bootstrap.call_execution::keep_position"]fn b_keep_position(iterator:*mut c_void,position:*const Position,host:PositionHost)->u32;
    }
    unsafe extern "C" fn resolve_cooperation<F: FnMut() -> CooperateDeclaration>(context: *mut c_void) -> CooperateDeclaration {
        let resolve = unsafe { &mut *context.cast::<F>() };
        resolve()
    }

    fn cooperate_callee<F: FnMut() -> CooperateDeclaration>(root: bool, count: usize, mut resolve: F) -> CooperateNeed {
        unsafe { cooperate_declaration(root.into(), count as u64, ptr::from_mut(&mut resolve).cast(), resolve_cooperation::<F>) }
    }

    unsafe extern "C" fn apply_inline<F>(context:*mut c_void,need:InlineNeed,index:u64,part:u64,facts:&mut InlineFacts)->u32
    where F:FnMut(InlineNeed,usize,usize,&mut InlineFacts)->Result<()> {
     let (apply,error)=unsafe{&mut *context.cast::<(F,Option<Diagnostic>)>()};
     match apply(need,index as usize,part as usize,facts) {
      Ok(())=>1,
      Err(diagnostic)=>{*error=Some(diagnostic);0}
     }
    }
    fn advance_inline<F>(cursor:&mut InlineCursor,facts:&mut InlineFacts,apply:F)->Result<InlineNeed>
    where F:FnMut(InlineNeed,usize,usize,&mut InlineFacts)->Result<()> {
     let mut context=(apply,None);
     let need=unsafe{b_advance_inline(cursor,facts,std::ptr::from_mut(&mut context).cast(),apply_inline::<F>)};
     if matches!(need,InlineNeed::Failed){Err(context.1.unwrap())}else{Ok(need)}
    }
    fn target(target:Target)->u32{match target{Target::Cpu=>0,Target::Gpu=>1,Target::Compute=>2}}
    fn kind(kind:FunctionKind)->u32{match kind{FunctionKind::Value=>0,FunctionKind::Cooperative=>1,FunctionKind::Constant=>2}}
    fn argument_kind(argument:&Argument)->u32{match argument{
     Argument::Acceleration(_)=>1,Argument::Texture(_)=>2,Argument::Value(_)=>3,Argument::Dataset(_)=>4,Argument::Scoped{..}=>5,Argument::Tile(_)=>6,Argument::Atomic(_)=>7,Argument::Reference(_)=>8,_=>0,
    }}
    pub(super) fn parameter_error(param:&Param,ty:&Ty,function:FunctionKind,execution:Target)->ParameterError{
     unsafe{b_parameter_error(ParameterFacts{access:param.access,tile:u32::from(param.ty.tile),kind:kind(function),target:target(execution),owns:u32::from(ty.owns_resources()),views:u32::from(ty.contains_views())})}
    }
    unsafe extern "C" fn next_binding(context:*mut c_void)->BindingItem{
     let iterator=unsafe{&mut *context.cast::<std::collections::btree_map::Values<'_,String,Binding>>()};
     match iterator.next(){None=>BindingItem{present:0,value:std::ptr::null()},Some(Binding::Value(value))=>BindingItem{present:1,value},Some(_)=>BindingItem{present:1,value:std::ptr::null()}}
    }
    unsafe extern "C" fn value_borrows(value:*const Value)->u32{u32::from(unsafe{&*value}.ty.contains_borrows())}
    unsafe extern "C" fn value_owns(value:*const Value)->u32{u32::from(unsafe{&*value}.ty.owns_resources())}
    unsafe extern "C" fn value_facts(value:*const Value)->u32{u32::from(bounds::Proof::fact_components(&unsafe{&*value}.ty).next().is_some())}
    fn plain_environment(env:&BTreeMap<String,Binding>,facts:bool)->u32{
     let mut iterator=env.values();unsafe{b_environment_plain(std::ptr::from_mut(&mut iterator).cast(),u32::from(facts),EnvironmentHost{next:next_binding,borrows:value_borrows,owns:value_owns,facts:value_facts})}
    }
    unsafe extern "C" fn next_scope(context:*mut c_void,position:*const Position)->u32{
     let iterator=unsafe{&mut *context.cast::<std::collections::btree_set::Iter<'_,usize>>()};
     match iterator.next(){None=>0,Some(scope)=>if unsafe{&*position}.uses_scope(*scope){2}else{1}}
    }
    fn keep_position(position:&Position,scopes:&BTreeSet<usize>)->bool{
     let mut iterator=scopes.iter();unsafe{b_keep_position(std::ptr::from_mut(&mut iterator).cast(),position,PositionHost{next:next_scope})!=0}
    }
    impl<'a> Builder<'a>{
     pub(super) async fn invoke_returned(&mut self,instance:crate::generics::Instance,args:Vec<Argument>,span:Span,generated_origin:Option<Arc<GeneratedOrigin>>,syntax:Option<&Expressions>)->Result<Option<Returned>>{
      let mut cursor=Phase::default();
      let mut signature = None;
      let mut facts=InvokeFacts{external:u32::from(instance.definition.function.external().is_some()),compiled:u32::from(instance.definition.compiled.is_some()),domain:u32::from(instance.definition.execution==crate::frontend::Requirement::Domain),
       application:u32::from(self.application.is_some()),entry:u32::from(self.application_entry()),target:target(self.program.target),callee_target:target(instance.definition.function.target()),kind:kind(instance.definition.function.kind()),kernel:0};
      loop{match unsafe{b_advance_invoke(&mut cursor,facts)}{
       InvokeNeed::External=>return unsafe{self.world.call(self.external_call(&instance,args,span,generated_origin)).await}.map(|v|v.map(Returned::value)),
       InvokeNeed::InvalidCompiledTarget=>return self.fail(span,"B161","已编译普通CPU模块调用需要CPU执行目标"),
       InvokeNeed::Native=>return unsafe{self.world.call(self.native_function(instance,args,span,generated_origin,syntax,None)).await},
       InvokeNeed::Kernel => {
        signature = unsafe { self.world.call(super::kernel_signature(self.world, &instance)).await }?;
        facts.kernel = u32::from(signature.is_some());
       }
       InvokeNeed::Domain => {
        let input = DomainInput::Declaration { instance: &instance, signature: signature.as_ref() };
        return unsafe { self.world.call(self.application_execute(input, args, Target::Cpu, span)).await };
       }
       InvokeNeed::InvalidDomain=>return self.fail(span,"B159","整域执行需要发起位置，不能由元素实例或协作成员发起"),
       InvokeNeed::InvalidCooperative=>return self.fail(span,"B208","cooperative 函数需要显式 cooperate 根块调用"),
       InvokeNeed::InvalidConstant=>return self.fail(span,"B234","const 通过名称读取，不能作为函数调用"),
       InvokeNeed::Inline=>return unsafe{self.world.call(self.inline_instance(instance,args,span,syntax)).await},
      }}
     }
        pub(super) async fn cooperate(&mut self, name: &str, explicit: Option<&crate::syntax::List<wire::ArgumentNode>>,
            args: &Expressions, span: Span) -> Result<Option<Value>> {
            let world = self.world;
            let mut key = None;
            let need = cooperate_callee(self.is_cooperative_root(), args.len(), || {
                key = world.resolve(name, self.scope.module(), self.scope.imports(), true).unique();
                key.as_ref().map_or(CooperateDeclaration { present: 0, kind: 0, parameters: 0 }, |key| {
                    let callee = &world.functions[key];
                    CooperateDeclaration { present: 1, kind: kind(callee.function.kind()), parameters: callee.function.params().len() as u64 }
                })
            });
            match need {
                CooperateNeed::InvalidRoot => return self.fail(span, "B208", "cooperate 需要 parallel 或 cooperative 函数的根块声明，不能位于分支／循环或普通值函数中"),
                CooperateNeed::Unknown => return Err(Diagnostic { source: self.scope.source().clone(), span, code: "B158", message: format!("未知协作函数 {name}") }),
                CooperateNeed::InvalidKind => return self.fail(span, "B208", "cooperate 只能调用声明为 cooperative 的函数"),
                CooperateNeed::CountMismatch => return self.fail(span, "B162", "cooperate 参数数量不匹配"),
                CooperateNeed::Call => {}
            }
            let bound = self.bind_invocation(unsafe { key.unwrap_unchecked() }, args, span, None, explicit.map(|source| (source, span))).await?;
            let Some((instance, arguments)) = bound else { return Ok(None); };
            let result = unsafe { world.call(self.inline_instance(instance, arguments, span, Some(args))).await }?;
            self.ordinary_return(result, span)
        }

     pub(super) async fn inline_instance(&mut self,instance:crate::generics::Instance,args:Vec<Argument>,span:Span,syntax:Option<&Expressions>)->Result<Option<Returned>>{
      let world=self.world;let mut cursor=InlineCursor::default();
      let mut facts=InlineFacts{target:target(self.program.target),callee_target:target(instance.definition.function.target()),kind:kind(instance.definition.function.kind()),parameters:instance.definition.function.params().len()as u64,arguments:args.len()as u64,..InlineFacts::default()};
      match advance_inline(&mut cursor,&mut facts,|_,_,_,facts|{
       facts.recursive=u32::from(self.calls.contains(&instance.name));
       Ok(())
      })?{
       InlineNeed::InvalidTarget=>return self.fail(span,"B161","函数设备能力与当前程序不相容"),
       InlineNeed::Native=>return unsafe{world.call(self.native_function(instance,args,span,None,syntax,None)).await},
       InlineNeed::InvalidRecursion=>return self.fail(span,"B160","当前设备函数不允许递归调用"),
       InlineNeed::ResultName=>{},
       _=>unsafe{std::hint::unreachable_unchecked()},
      }
      let mut key=instance.name.clone();let callee=&instance.definition;
      let result_name=unsafe{world.call(instance.bindings.type_name(world,&callee.function.result(),(&callee.source,&callee.module,&callee.imports),callee.function.span())).await}?;
      facts.unit=u32::from(result_name.name=="void");facts.never=u32::from(result_name.is_never());
      let mut parameters=Some(instance.parameters(world).zip(args));let mut param:Option<Param>=None;let mut argument=None;let mut ty=None;
      let mut env=BTreeMap::new();let mut borrowed=Vec::new();let mut held=Vec::new();let mut requirements=None;
      let mut old_env=None;let mut old_binding_uses=None;let mut callee_scope=None;let mut old_context=None;
      let mut caller_initialization=None;let mut result_layout:Option<owned_values::StorageLayout>=None;let mut output_inputs=None;let mut caller_path=None;
      let mut result:Option<Returned>=None;let mut returned=None;let mut updates:Vec<(OwnedBinding,Vec<owned_presence::Presence>)>=Vec::new();let mut proofs=None;let mut fresh_scopes=BTreeSet::new();
      loop{
       let need=advance_inline(&mut cursor,&mut facts,|need,index,part,facts|{
        match need{
        InlineNeed::UnwrapScoped=>{
         let Argument::Scoped{value,owner}=(unsafe{argument.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         held.push(owner);let value=Argument::resource(value);facts.argument=argument_kind(&value);argument=Some(value);
        }
        InlineNeed::MaterializeRead=>{
         let Argument::Value(value)=(unsafe{argument.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         argument=Some(Argument::Reference(self.materialize_array(value,None)));facts.argument=8;
        }
        InlineNeed::Acceleration=>{
         let Argument::Acceleration(value)=(unsafe{argument.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         env.insert(unsafe{param.as_ref().unwrap_unchecked()}.name.clone(),Binding::Acceleration(value));
        }
        InlineNeed::DatasetType=>{
         let Argument::Dataset(view)=(unsafe{argument.as_ref().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         self.require_same(unsafe{ty.as_ref().unwrap_unchecked()},self.dataset_layout(view).1,span)?;facts.actual_access=view.access as u32;
        }
        InlineNeed::DatasetWrite=>{
         let Argument::Dataset(view)=(unsafe{argument.as_ref().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         let place=self.dataset_element(view,self.global_index,false);self.forget_output_initialization(&place,span)?;
         borrowed.push((index,unsafe{param.as_ref().unwrap_unchecked()}.access,place));
        }
        InlineNeed::DatasetAccess=>{
         let Argument::Dataset(view)=(unsafe{argument.as_mut().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         view.access=unsafe{param.as_ref().unwrap_unchecked()}.access;
        }
        InlineNeed::Dataset=>{
         let Argument::Dataset(view)=(unsafe{argument.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         env.insert(unsafe{param.as_ref().unwrap_unchecked()}.name.clone(),Binding::Data(view));
        }
        InlineNeed::Atomic=>{
         let Argument::Atomic(place)=(unsafe{argument.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         self.require_same(unsafe{ty.as_ref().unwrap_unchecked()},place.ty(),span)?;env.insert(unsafe{param.as_ref().unwrap_unchecked()}.name.clone(),Binding::AtomicBorrow(place));
        }
        InlineNeed::ReferenceType=>{
         let Argument::Reference(owner)=(unsafe{argument.as_ref().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         self.require_same(unsafe{ty.as_ref().unwrap_unchecked()},owner.place.ty(),span)?;
        }
        need@(InlineNeed::ReferenceRead|InlineNeed::ReferenceWrite|InlineNeed::ReferenceInOut)=>{
         let Argument::Reference(mut owner)=(unsafe{argument.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         let param=unsafe{param.as_ref().unwrap_unchecked()};
         match need{
          InlineNeed::ReferenceRead=>{owner.place=owner.place.read_only(LocalRead::Borrow);}
          InlineNeed::ReferenceWrite=>{
           borrowed.push((index,param.access,owner.place.clone()));self.output_scopes+=1;
           owner=OwnedBinding{initialization:Some((0..owner.place.ty().components.len()).map(|i|Position::Parameter(self.output_scopes,i)).collect()),place:owner.place,proof:bounds::Proof::default(),uniform:false};
          }
          InlineNeed::ReferenceInOut=>{borrowed.push((index,param.access,owner.place.clone()));}
          _=>unsafe{std::hint::unreachable_unchecked()},
         }
         env.insert(param.name.clone(),Binding::Owned(owner));
        }
        InlineNeed::TileType=>{
         let Argument::Tile(view)=(unsafe{argument.as_ref().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         self.require_same(unsafe{ty.as_ref().unwrap_unchecked()},&view.ty,span)?;facts.actual_access=self.tiles[view.tile].access as u32;
        }
        InlineNeed::Tile=>{
         let Argument::Tile(view)=(unsafe{argument.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         env.insert(unsafe{param.as_ref().unwrap_unchecked()}.name.clone(),Binding::Tile(view));
        }
        InlineNeed::Value=>{
         let Argument::Value(mut value)=(unsafe{argument.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         self.require_same(unsafe{ty.as_ref().unwrap_unchecked()},&value.ty,span)?;value.literal=false;
         env.insert(unsafe{param.as_ref().unwrap_unchecked()}.name.clone(),Binding::Value(value));
        }
        InlineNeed::EnterEnvironment=>{
         old_env=Some(std::mem::replace(&mut self.env,std::mem::take(&mut env)));old_binding_uses=Some(std::mem::take(&mut self.binding_uses));
         callee_scope=Some(LexicalScope::Function(instance.clone()));
        }
        need@(InlineNeed::EnterContext|InlineNeed::EnterCooperativeContext)=>{
         let old_scope=self.scope.clone();let old_in_function=self.in_function;let old_cooperative=self.cooperative_root;let old_block=self.block_depth;let old_loop=self.loop_depth;let old_iterators=std::mem::take(&mut self.iterators);
         let mut inlined_at=self.source_context.inlined_at.to_vec();inlined_at.push(InlineSite{origin:self.source_definition.clone(),instance:self.source_context.instance.clone(),span});
         let source_context=Arc::new(SourceContext{instance:Some(Arc::from(key.as_str())),inlined_at:inlined_at.into_boxed_slice(),domain_path:self.source_context.domain_path.clone()});
         let old_source_context=std::mem::replace(&mut self.source_context,source_context);
         let old_source_definition=std::mem::replace(&mut self.source_definition,callee.source_origin().map(Arc::new));let old_source_site=self.source_site.take();
         old_context=Some((old_scope,old_in_function,old_cooperative,old_block,old_loop,old_iterators,old_source_context,old_source_definition,old_source_site));
         self.scope=unsafe{callee_scope.take().unwrap_unchecked()};self.in_function=true;self.block_depth=0;self.loop_depth=0;
         self.cooperative_root=matches!(need,InlineNeed::EnterCooperativeContext).then_some(0);self.calls.push(std::mem::take(&mut key));
        }
        InlineNeed::InitializationInputs=>{facts.input_plain=plain_environment(&self.env,false);}
        InlineNeed::ResultFacts=>{
         let storage=unsafe{result_layout.as_ref().unwrap_unchecked()}.storage();
         facts.result_facts=u32::from(bounds::Proof::fact_components(&storage).next().is_some());
        }
        InlineNeed::IsolateInitialization=>{caller_initialization=Some(std::mem::take(&mut self.initialized));}
        InlineNeed::Materialize=>{self.materialize_input_bindings();}
        InlineNeed::BoundsInputs=>{facts.input_plain=plain_environment(&self.env,true);}
        InlineNeed::EnterPath=>{caller_path=Some(std::mem::take(&mut self.path));}
        InlineNeed::RestoreInitialization=>{self.initialized=unsafe{caller_initialization.take().unwrap_unchecked()};}
        InlineNeed::MarkResult=>{if let Some(Returned::Value(value))=&mut result{value.literal=false;}}
        InlineNeed::PopCall=>{self.calls.pop();}
        InlineNeed::RestorePath=>{self.path=unsafe{caller_path.take().unwrap_unchecked()};}
        InlineNeed::JoinPath=>{self.path=bounds::Clause::both(unsafe{caller_path.as_ref().unwrap_unchecked()},&self.path);caller_path.take();}
        InlineNeed::ReturnedStorage=>{returned=result.as_ref().map(|value|self.returned_storage(value));}
        InlineNeed::RestoreEnvironment=>{self.env=unsafe{old_env.take().unwrap_unchecked()};}
        InlineNeed::InspectUpdate=>{
         facts.access=borrowed[index].1 as u32;facts.positions=updates[index].0.initialization.as_ref().map_or(0,|positions|positions.len())as u64;
        }
        InlineNeed::InspectPosition=>{
         let position=&unsafe{updates[index].0.initialization.as_ref().unwrap_unchecked()}[part];facts.parameter_position=u32::from(matches!(position,Position::Parameter(..)));
        }
        InlineNeed::InsertScope=>{
         let Position::Parameter(scope,_)=&unsafe{updates[index].0.initialization.as_ref().unwrap_unchecked()}[part]else{unsafe{std::hint::unreachable_unchecked()}};
         fresh_scopes.insert(*scope);
        }
        InlineNeed::FilterInitialization=>{self.initialized.retain(|position|keep_position(position,&fresh_scopes));}
        InlineNeed::OutputDeclared=>{facts.declared=u32::from(outputs::declared(&instance,borrowed[index].0));}
        InlineNeed::ForgetOutput=>{self.forget_output_initialization(&borrowed[index].2,span)?;}
        InlineNeed::InitializeOutput=>{self.initialize_output(&borrowed[index].2,&updates[index].1);}
        InlineNeed::BeginProofs=>{proofs=Some(std::mem::take(&mut updates).into_iter());}
        InlineNeed::RestoreContext=>{
         self.binding_uses=unsafe{old_binding_uses.take().unwrap_unchecked()};
         let(scope,in_function,cooperative,block,loop_depth,iterators,source_context,source_definition,source_site)=unsafe{old_context.take().unwrap_unchecked()};
         self.scope=scope;self.source_definition=source_definition;self.source_context=source_context;self.source_site=source_site;self.in_function=in_function;self.cooperative_root=cooperative;self.block_depth=block;self.loop_depth=loop_depth;self.iterators=iterators;
        }
        _=>unsafe{std::hint::unreachable_unchecked()},
        }
        Ok(())
       })?;
       let index=cursor.index as usize;
       match need{
        InlineNeed::Parameter=>{
         let(next,value)=unsafe{parameters.as_mut().unwrap_unchecked().next().unwrap_unchecked()};let bound=unsafe{world.call(next).await}?;
         facts.access=bound.access as u32;facts.dataset=u32::from(bound.ty.dataset);facts.tile=u32::from(bound.ty.tile);facts.acceleration=u32::from(bound.ty.is_acceleration());facts.texture=u32::from(bound.ty.is_texture_resource());facts.counted=u32::from(bound.ty.count.is_some());
         facts.argument=argument_kind(&value);param=Some(bound);argument=Some(value);
        }
        InlineNeed::InvalidAcceleration=>return self.fail(span,"B183","read acceleration 参数需要加速结构资源"),
        InlineNeed::Texture=>{
         let Argument::Texture(value)=(unsafe{argument.take().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         let param=unsafe{param.as_ref().unwrap_unchecked()};unsafe{world.call(self.texture_parameter(param,&value,(&callee.source,&callee.module,&callee.imports),span)).await}?;
         env.insert(param.name.clone(),Binding::Texture(value));
        }
        InlineNeed::InvalidTexture=>return self.fail(span,"B239","只读纹理参数需要相同维度的纹理资源"),
        InlineNeed::ParameterType=>{
         ty=Some(unsafe{world.call(parameter_type(world,param.as_ref().unwrap_unchecked(),(&callee.source,&callee.module,&callee.imports,callee.function.kind()),self.program.target)).await}?);
        }
        InlineNeed::InvalidDatasetAccess=>return self.fail(span,"B224","并行实例的dataset借用需要对应的实际来源权限"),
        InlineNeed::DatasetShape=>{
         let param=unsafe{param.as_ref().unwrap_unchecked()};let Argument::Dataset(view)=(unsafe{argument.as_ref().unwrap_unchecked()})else{unsafe{std::hint::unreachable_unchecked()}};
         facts.expected_count=unsafe{world.call(world.shape(&param.ty.count,&callee.source,param.span,&callee.module,&callee.imports)).await}?.into();
         facts.actual_count=self.program.buffers[view.binding].count.into();
        }
        InlineNeed::InvalidShape=>return self.fail(span,"B167","调用方没有声明函数需要的数据形状"),
        InlineNeed::InvalidTileAccess=>return self.fail(span,"B214","tile 实参与参数必须具有相同的只读／atomic 访问权限"),
        InlineNeed::InvalidArgument=>return self.fail(span,"B207","函数参数需要匹配的值、数据集、独占／原子位置或 tile 借用"),

        InlineNeed::Resolve=>{
         parameters.take();param.take();argument.take();ty.take();
         requirements=Some(unsafe{world.call(contracts::resolve(self,(&instance).into(),&LexicalScope::Function(instance.clone()),&env,&BTreeMap::new())).await}?);
        }
        InlineNeed::Prove=>{unsafe{world.call(contracts::prove(self,requirements.as_ref().unwrap_unchecked(),span)).await}?;}
        InlineNeed::Assume=>{unsafe{world.call(contracts::assume(self,(&instance).into(),&mut env,requirements.as_ref().unwrap_unchecked())).await}?;requirements.take();}
        InlineNeed::AssignedNames=>{
         self.binding_uses=unsafe{world.call(collect_binding_uses(world,callee_scope.as_ref().unwrap_unchecked(),callee.function.body().as_ref().unwrap_unchecked())).await}?;
        }
        InlineNeed::ResultProperties=>{
         let layout=unsafe{world.call(self.storage_layout(&result_name,callee.function.span())).await}?;
         let storage=layout.storage();
         facts.result_borrows=u32::from(storage.contains_borrows());
         facts.result_owns=u32::from(storage.owns_resources());
         facts.result_ready=1;
         result_layout=Some(layout);
        }
        InlineNeed::OutputInputs=>{output_inputs=Some(unsafe{world.call(outputs::current_inputs(self,&instance)).await}?);}
        InlineNeed::Body=>{
         (result,_)=unsafe{world.call(self.function_body(&instance,&result_name,result_layout.take(),callee.function.body().as_ref().unwrap_unchecked())).await}?;
         facts.continuing=u32::from(self.flow.continues());facts.items=borrowed.len()as u64;facts.held=held.len()as u64;
        }
        InlineNeed::Update=>{
         let(parameter,_,place)=&borrowed[index];let owner=self.borrow_owned(place.clone());
         let guards=unsafe{world.call(outputs::guards(self,&instance,*parameter,place.ty(),output_inputs.as_ref().unwrap_unchecked(),returned.as_ref())).await}?;
         updates.push((owner,guards));
        }
        InlineNeed::AssignProof=>{
         let(owner,_)=unsafe{proofs.as_mut().unwrap_unchecked().next().unwrap_unchecked()};
         unsafe{world.call(self.assign_owned_proof(&owner.place,owner.proof,owner.uniform)).await}?;
        }
        InlineNeed::FinishScoped=>{unsafe{world.call(self.finish_scoped_argument(&held[index],span)).await}?;}
        InlineNeed::Complete=>return Ok(result),
        _=>unsafe{std::hint::unreachable_unchecked()},
       }
      }
     }
    }

    #[allow(dead_code)]
    #[derive(Clone, Copy)]
    #[repr(u32)]
    enum DomainParameterPhase { Start, Inspect, Texture, Dataset, Shape, Value }

    #[repr(C)]
    struct DomainParameterCursor {
        index: u64,
        phase: DomainParameterPhase,
        alias_conflict: u32,
    }

    #[repr(C)]
    struct DomainParameterFacts {
        argument: u32,
        access: Access,
        actual_access: Access,
        dataset: u32,
        acceleration: u32,
        counted: u32,
        same: u32,
        present: u32,
        expected_count: Count,
        actual_count: Count,
        previous: Access,
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum DomainParameterNeed {
        Parameter, Texture, DatasetType, ValueType, Shape, InvalidTexture, InvalidAcceleration,
        InvalidDataset, InvalidShape, InvalidAccess, InvalidValue, InvalidAlias, Complete,
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum DomainBinding { Root, Dataset }

    unsafe extern "C" {
        #[link_name = "bootstrap.call_execution::bind_domain_parameters"]
        fn bind_domain_parameters(
            cursor: &mut DomainParameterCursor, count: u64, facts: &mut DomainParameterFacts, context: *mut c_void,
            bind: unsafe extern "C" fn(*mut c_void, DomainBinding, &mut DomainParameterFacts),
        ) -> DomainParameterNeed;
    }

    unsafe extern "C" fn bind_domain_parameter<F>(context: *mut c_void, kind: DomainBinding, facts: &mut DomainParameterFacts)
    where F: FnMut(DomainBinding, &mut DomainParameterFacts) {
        let bind = unsafe { &mut *context.cast::<F>() };
        bind(kind, facts);
    }

    fn advance_domain_binding<F>(
        cursor: &mut DomainParameterCursor, count: u64, facts: &mut DomainParameterFacts, mut bind: F,
    ) -> DomainParameterNeed
    where F: FnMut(DomainBinding, &mut DomainParameterFacts) {
        unsafe { bind_domain_parameters(cursor, count, facts, std::ptr::from_mut(&mut bind).cast(), bind_domain_parameter::<F>) }
    }

    pub(super) async fn domain_parameters(
        world: &World, program: &Program, instance: &crate::generics::Instance, args: Expressions,
        roots: Vec<Root>, caller: &Source, span: Span,
    ) -> Result<BTreeMap<String, Root>> {
        let callee = &instance.definition;
        let count = callee.function.params().len() as u64;
        let mut parameters = instance.parameters(world).zip(args).zip(roots);
        let mut cursor = DomainParameterCursor { index: 0, phase: DomainParameterPhase::Start, alias_conflict: 0 };
        let mut facts = DomainParameterFacts {
            argument: 0, access: Access::Value, actual_access: Access::Value, dataset: 0, acceleration: 0,
            counted: 0, same: 0, present: 0, expected_count: Count::default(), actual_count: Count::default(), previous: Access::Value,
        };
        let mut parameter: Option<Param> = None;
        let mut argument_span = span;
        let mut root: Option<Root> = None;
        let mut child = BTreeMap::new();
        let mut used = BTreeMap::new();

        loop {
            let need = advance_domain_binding(&mut cursor, count, &mut facts, |kind, facts| {
                let p = parameter.take().unwrap();
                let root = root.take().unwrap();
                let result = match kind {
                    DomainBinding::Root => root,
                    DomainBinding::Dataset => {
                        let Root::Data(index, _) = root else { unsafe { std::hint::unreachable_unchecked() } };
                        let previous = used.insert(index, p.access);
                        facts.present = u32::from(previous.is_some());
                        facts.previous = previous.unwrap_or(Access::Value);
                        Root::Data(index, p.access)
                    }
                };
                child.insert(p.name, result);
            });
            match need {
                DomainParameterNeed::Parameter => {
                    let ((pending, source), value) = parameters.next().unwrap();
                    let p = unsafe { world.call(pending).await }?;
                    facts.access = p.access;
                    facts.dataset = u32::from(p.ty.dataset);
                    facts.acceleration = u32::from(p.ty.name == "acceleration");
                    facts.counted = u32::from(p.ty.count.is_some());
                    facts.argument = match &value {
                        Root::Data(index, access) => {
                            facts.actual_access = *access;
                            facts.actual_count = program.buffers[*index].count.into();
                            4
                        }
                        Root::Acceleration(_) => 1,
                        Root::Texture(_) => 2,
                        Root::Uniform(_) | Root::Literal(..) => 3,
                    };
                    parameter = Some(p);
                    argument_span = source.span();
                    root = Some(value);
                }
                DomainParameterNeed::Texture => {
                    let p = parameter.as_ref().unwrap();
                    let Some(Root::Texture(index)) = root.as_ref() else { unsafe { std::hint::unreachable_unchecked() } };
                    let resource = &program.textures[*index];
                    facts.present = u32::from(unsafe {
                        world.call(texture::compatible(world, p, resource, resource.count,
                            (&callee.source, &callee.module, &callee.imports))).await
                    }?);
                }
                DomainParameterNeed::DatasetType | DomainParameterNeed::ValueType => {
                    let p = parameter.as_ref().unwrap();
                    let ty = unsafe { world.call(world.ty(&p.ty, &callee.source, p.span, &callee.module, &callee.imports)).await }?;
                    facts.same = u32::from(match root.as_ref().unwrap() {
                        Root::Data(index, _) => ty == program.buffers[*index].ty,
                        Root::Uniform(index) => ty == program.uniforms[*index].ty,
                        Root::Literal(actual, ..) => ty == *actual,
                        _ => unsafe { std::hint::unreachable_unchecked() },
                    });
                }
                DomainParameterNeed::Shape => {
                    let p = parameter.as_ref().unwrap();
                    facts.expected_count =
                        unsafe { world.call(world.shape(&p.ty.count, &callee.source, p.span, &callee.module, &callee.imports)).await }?.into();
                }
                DomainParameterNeed::InvalidTexture => return caller.fail(argument_span, "B239", "纹理资源与只读纹理参数的维度／形状／格式不匹配"),
                DomainParameterNeed::InvalidAcceleration => return caller.fail(argument_span, "B182", "加速资源的类型或访问权限不匹配"),
                DomainParameterNeed::InvalidDataset => return caller.fail(argument_span, "B115", "数据集类型不匹配"),
                DomainParameterNeed::InvalidShape => return caller.fail(argument_span, "B167", "调用方没有声明子程序需要的数据形状"),
                DomainParameterNeed::InvalidAccess => return caller.fail(argument_span, "B116", "子程序请求了调用方没有的数据访问权限"),
                DomainParameterNeed::InvalidValue => return caller.fail(argument_span, "B117", "标量参数类型不匹配"),
                DomainParameterNeed::InvalidAlias => return caller.fail(span, "B118", "同一数据集通过多个参数别名进入可写子程序"),
                DomainParameterNeed::Complete => return Ok(child),
            }
        }
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum DomainCallPhase { Start, Root, Specialize, Bind }

    #[repr(C)]
    struct DomainCallCursor { index: u64, phase: DomainCallPhase }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct DomainCallFacts { arguments: u64, parameters: u64, domain: u32, target: u32, callee_target: u32, explicit: u32 }

    #[allow(dead_code)]
    #[repr(u32)]
    enum DomainCallNeed { InvalidDomain, InvalidCount, InvalidTarget, Argument, Explicit, Specialize, Bind }

    unsafe extern "C" {
        #[link_name = "bootstrap.call_execution::prepare_domain_call"]
        fn prepare_domain_call(cursor: &mut DomainCallCursor, facts: DomainCallFacts) -> DomainCallNeed;
    }

    pub(super) async fn domain_call(
        world: &World, caller: &crate::generics::Instance, env: &BTreeMap<String, Root>, program: &Program,
        key: &str, args: Expressions, explicit: Option<&crate::syntax::List<crate::syntax::wire::ArgumentNode>>,
        span: Span, path: &Arc<[DomainSite]>,
    ) -> Result<(crate::generics::Instance, BTreeMap<String, Root>)> {
        let d = &caller.definition;
        let callee = &world.functions[key];
        let mut cursor = DomainCallCursor { index: 0, phase: DomainCallPhase::Start };
        let facts = DomainCallFacts {
            arguments: args.len() as u64,
            parameters: callee.function.params().len() as u64,
            domain: u32::from(callee.execution == crate::frontend::Requirement::Domain),
            target: target(program.target), callee_target: target(callee.function.target()),
            explicit: u32::from(explicit.is_some()),
        };
        let mut roots = Vec::new();
        let mut arguments = None;
        let mut instance = None;
        loop {
            match unsafe { prepare_domain_call(&mut cursor, facts) } {
                DomainCallNeed::InvalidDomain => return d.source.fail(span, "B110", "program 顶层只能调用计算程序或声明 parallel 阶段"),
                DomainCallNeed::InvalidCount => return d.source.fail(span, "B111", "计算程序参数数量不匹配"),
                DomainCallNeed::InvalidTarget => return d.source.fail(span, "B112", "程序与子程序的设备目标不兼容"),
                DomainCallNeed::Argument => {
                    let arg = args.at(cursor.index as usize);
                    roots.push(unsafe { world.call(stage_root(world, caller, env, program, &arg, path)).await }?);
                }
                DomainCallNeed::Explicit => {
                    arguments = Some(unsafe {
                        world.call(caller.bindings.arguments(world, explicit.unwrap(), (&d.source, &d.module, &d.imports), span)).await
                    }?);
                }
                DomainCallNeed::Specialize => {
                    let actual = |index: usize| match &roots[index] {
                        Root::Data(index, _) => generics::Actual {
                            ty: Some(Cow::Borrowed(&program.buffers[*index].ty)),
                            count: program.buffers[*index].count,
                        },
                        Root::Uniform(index) => generics::Actual::value(&program.uniforms[*index].ty),
                        Root::Literal(ty, ..) => generics::Actual::value(ty),
                        Root::Acceleration(_) => generics::Actual { ty: None, count: None },
                        Root::Texture(index) => generics::Actual { ty: None, count: program.textures[*index].count },
                    };
                    instance = Some(unsafe {
                        world.call(generics::specialize_projected(world, key, roots.len(), &actual, arguments.as_deref(),
                            (&d.source, &d.module, &d.imports), span)).await
                    }?);
                    arguments.take();
                }
                DomainCallNeed::Bind => {
                    let instance = instance.take().unwrap();
                    let child = unsafe { world.call(domain_parameters(world, program, &instance, args, roots, &d.source, span)).await }?;
                    return Ok((instance, child));
                }
            }
        }
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum DomainExecutionPhase { Start, Elements, Expanded }

    #[allow(dead_code)]
    #[repr(u32)]
    enum DomainExecutionNeed { Elements, Expand, InvalidLength, InvalidPrefix, Failed, Complete }

    #[allow(dead_code)]
    #[repr(u32)]
    enum DomainAction {
        Contracts, Lengths, LengthPair, Requirements, ProveElements, Prefix, Source,
        Compiled, Argument, Segment, SegmentFacts, Writes, BeginWrite, WriteRegion,
        Outputs, Output, Publish, Guarantees, Guarantee, Enter, Proved, Leave, Grants, Grant,
    }

    #[derive(Default)]
    #[repr(C)]
    struct DomainExecutionFacts { items: u64, regions: u64, stage: u64, segment_start: u64, domain: u64, count: u64 }

    unsafe extern "C" {
        #[link_name = "bootstrap.call_execution::advance_domain_execution"]
        fn advance_domain_execution(
            phase: &mut DomainExecutionPhase, compiled: u32, facts: &mut DomainExecutionFacts, context: *mut c_void,
            apply: unsafe extern "C" fn(*mut c_void, DomainAction, u64, &mut DomainExecutionFacts) -> u32,
        ) -> DomainExecutionNeed;
    }

    unsafe extern "C" fn apply_domain_execution<F>(
        context: *mut c_void, action: DomainAction, index: u64, facts: &mut DomainExecutionFacts,
    ) -> u32
    where F: FnMut(DomainAction, usize, &mut DomainExecutionFacts) -> Result<u32> {
        let (apply, error) = unsafe { &mut *context.cast::<(F, Option<Diagnostic>)>() };
        match apply(action, index as usize, facts) {
            Ok(value) => value,
            Err(diagnostic) => { *error = Some(diagnostic); 0 }
        }
    }

    fn run_domain_execution<F>(
        phase: &mut DomainExecutionPhase, compiled: u32, facts: &mut DomainExecutionFacts, apply: F,
    ) -> Result<DomainExecutionNeed>
    where F: FnMut(DomainAction, usize, &mut DomainExecutionFacts) -> Result<u32> {
        let mut context = (apply, None);
        let need = unsafe { advance_domain_execution(phase, compiled, facts,
            std::ptr::from_mut(&mut context).cast(), apply_domain_execution::<F>) };
        if matches!(need, DomainExecutionNeed::Failed) { Err(context.1.unwrap()) } else { Ok(need) }
    }

    pub(super) async fn execute_domain_call(
        world: &World, caller: &crate::generics::Instance, instance: &crate::generics::Instance, mut child: BTreeMap<String, Root>,
        program: &mut Program, stack: &mut Vec<String>, boundary: &mut bool, facts: &mut prefix::Facts, calls: &mut Vec<DomainCall>,
        path: &Arc<[DomainSite]>, functions: &mut native_function::Module, scopes: &mut BTreeMap<usize, RangeContext>, span: Span, call_span: Span,
    ) -> Result<()> {
        let d = &caller.definition;
        let callee = &instance.definition;
        let compiled = u32::from(callee.compiled.is_some());
        let mut phase = DomainExecutionPhase::Start;
        let mut control = DomainExecutionFacts::default();
        let mut contracts: Option<Vec<FunctionContract>> = None;
        let mut lengths = None;
        let mut required: Option<Vec<PrefixRelation>> = None;
        let mut elements: Option<Vec<crate::ir::ElementFact>> = None;
        let mut context = None;
        let mut child_path = None;
        let mut contract: Option<crate::check::compiled_contract::domain::Interface> = None;
        let mut parameters = None;
        let mut bindings: Vec<usize> = Vec::new();
        let mut prefix_guarantees = Vec::new();
        let mut element_guarantees = Vec::new();
        let mut writes = None;
        let mut write_regions = BTreeMap::new();
        let mut regions = None;
        let mut write_binding = 0;
        let mut write_output: Option<bounds::Proof> = None;
        let mut outputs = None;
        let mut arguments = Vec::new();
        let mut guarantees: Option<Vec<PrefixRelation>> = None;
        let mut grants = None;

        loop {
            let need = run_domain_execution(&mut phase, compiled, &mut control, |action, index, control| {
                match action {
                    DomainAction::Contracts => contracts = Some(instance.contracts().collect()),
                    DomainAction::Lengths => {
                        let values = contracts::root_lengths(&child, callee, contracts.as_ref().unwrap())?;
                        control.items = values.len() as u64;
                        lengths = Some(values.into_iter());
                    }
                    DomainAction::LengthPair => {
                        let (left, right) = lengths.as_mut().unwrap().next().unwrap();
                        return Ok(u32::from(program.same_length(left, right)));
                    }
                    DomainAction::Requirements => {
                        lengths.take();
                        let values = prefix::requirements(program, &child, callee, contracts.as_ref().unwrap())?;
                        control.items = values.len() as u64;
                        required = Some(values);
                    }
                    DomainAction::ProveElements => {
                        facts.prove_elements(program, elements.as_ref().unwrap(), &d.source, span)?;
                        elements.take();
                    }
                    DomainAction::Prefix => {
                        let relation = &required.as_ref().unwrap()[index];
                        prefix::prove(&facts.scopes, program, relation.domain, relation.count, &d.source, span)?;
                    }
                    DomainAction::Source => {
                        let (origin, source_context) = d.syntax_context(Some(&caller.name));
                        let mut next = path.to_vec();
                        next.push(DomainSite {
                            origin: origin.clone(), instance: source_context.instance.clone(), span: call_span,
                            target: Arc::from(instance.name.as_str()),
                            transition: if compiled != 0 { DomainTransition::Compiled } else { DomainTransition::Expanded },
                        });
                        child_path = Some(Arc::<[DomainSite]>::from(next));
                        context = Some((origin, source_context));
                    }
                    DomainAction::Compiled => {
                        contracts.take();
                        required.take();
                        use crate::module::codec::Decode;
                        let target = if callee.function.target() == Target::Gpu { Target::Gpu } else { Target::Cpu };
                        let symbol = crate::module::domain_symbol(&instance.name, target);
                        let bytes = callee.compiled.as_ref().unwrap().get(&symbol)
                            .ok_or_else(|| Diagnostic { source: d.source.clone(), span, code: "B270", message: format!("缺少已编译整域入口合同 {symbol}") })?;
                        let decoded = NativeContract::from_bytes(bytes)
                            .map_err(|error| Diagnostic { source: d.source.clone(), span, code: "B270", message: error.to_string() })?;
                        contract = Some(decoded.domain.ok_or_else(|| Diagnostic {
                            source: d.source.clone(), span, code: "B270", message: format!("入口 {symbol} 不是整域合同"),
                        })?);
                        let declared = callee.function.params();
                        control.items = declared.len() as u64;
                        arguments = Vec::with_capacity(declared.len());
                        parameters = Some(declared.into_iter());
                    }
                    DomainAction::Argument => {
                        let parameter = parameters.as_mut().unwrap().next().unwrap();
                        let argument = child.remove(parameter.name()).unwrap();
                        if let Root::Data(index, _) = &argument { bindings.push(*index); }
                        arguments.push(argument);
                    }
                    DomainAction::Segment => {
                        parameters.take();
                        control.stage = program.stages.len() as u64;
                        control.segment_start = calls.last().map_or(0, |call| call.stage) as u64;
                    }
                    DomainAction::SegmentFacts => {
                        write_regions = Program::stage_write_regions(&program.stages[control.segment_start as usize..control.stage as usize]);
                        prefix_guarantees = facts.relations();
                        element_guarantees = facts.element_facts(program, Some(&write_regions));
                    }
                    DomainAction::Writes => {
                        let values = std::mem::take(&mut contract.as_mut().unwrap().write_regions);
                        control.items = values.len() as u64;
                        writes = Some(values.into_iter());
                    }
                    DomainAction::BeginWrite => {
                        let (logical, written) = writes.as_mut().unwrap().next().unwrap();
                        let contract = contract.as_ref().unwrap();
                        write_binding = bindings[logical];
                        write_regions.entry(write_binding).or_default();
                        write_output = contract.elements.get(&logical).map(|proof| {
                            proof.element_facts(|target| bounds::Proof::default().with_domains(Domains::from([IndexDomain::Data(bindings[target])])))
                        });
                        control.regions = written.len() as u64;
                        regions = Some(written.into_iter());
                    }
                    DomainAction::WriteRegion => {
                        let (start, end) = regions.as_mut().unwrap().next().unwrap();
                        facts.written(program, write_binding, start, end, write_output.as_ref());
                        write_regions.entry(write_binding).or_default().insert((start, end));
                    }
                    DomainAction::Outputs => {
                        writes.take();
                        regions.take();
                        write_output.take();
                        let values = std::mem::take(&mut contract.as_mut().unwrap().outputs);
                        control.items = values.len() as u64;
                        outputs = Some(values.into_iter());
                    }
                    DomainAction::Output => {
                        let mut value = outputs.as_mut().unwrap().next().unwrap();
                        value.binding = bindings[value.binding];
                        value.domain = value.domain.map(|domain| bindings[domain]);
                        facts.outputs.push(value);
                    }
                    DomainAction::Publish => {
                        outputs.take();
                        let (origin, source_context) = context.take().unwrap();
                        let child_path = child_path.take().unwrap();
                        calls.push(DomainCall {
                            stage: control.stage as usize, instance: instance.clone(), arguments: std::mem::take(&mut arguments),
                            write_regions: std::mem::take(&mut write_regions), element_guarantees: std::mem::take(&mut element_guarantees),
                            element_requirements: Vec::new(), prefix_guarantees: std::mem::take(&mut prefix_guarantees),
                            prefix_requirements: Vec::new(),
                            source: origin.map(|origin| Arc::new(SourceSite {
                                origin, context: Arc::new(SourceContext { domain_path: child_path, ..(*source_context).clone() }),
                                span: call_span, syntax: SourceSyntax::Expression,
                            })),
                        });
                        *boundary = true;
                    }
                    DomainAction::Guarantees => {
                        let values = contract.take().unwrap().prefix_guarantees;
                        control.items = values.len() as u64;
                        guarantees = Some(values);
                    }
                    DomainAction::Guarantee => {
                        let relation = &mut guarantees.as_mut().unwrap()[index];
                        relation.domain = bindings[relation.domain];
                        relation.count.binding = bindings[relation.count.binding];
                        control.domain = relation.domain as u64;
                        control.count = relation.count.binding as u64;
                    }
                    DomainAction::Enter => {
                        let requirements = required.take().unwrap();
                        facts.enter(&requirements);
                        context.take();
                    }
                    DomainAction::Proved => {
                        guarantees = Some(prefix::proved_inline_guarantees(program, &child, callee, contracts.as_ref().unwrap(), facts)?);
                        contracts.take();
                    }
                    DomainAction::Leave => facts.leave(),
                    DomainAction::Grants => {
                        let values = guarantees.take().unwrap();
                        control.items = values.len() as u64;
                        grants = Some(values.into_iter());
                    }
                    DomainAction::Grant => facts.grant(grants.as_mut().unwrap().next().unwrap()),
                }
                Ok(1)
            })?;
            match need {
                DomainExecutionNeed::Elements => {
                    elements = Some(unsafe {
                        world.call(prefix::element_requirements(world, &program.buffers, &child, instance, contracts.as_ref().unwrap())).await
                    }?);
                }
                DomainExecutionNeed::Expand => {
                    unsafe {
                        world.call(expand_program(world, instance, &mut child, program, stack, boundary, facts, calls,
                            child_path.take().unwrap(), functions, scopes)).await
                    }?;
                }
                DomainExecutionNeed::InvalidLength => return d.source.fail(span, "B226", "整域调用前未证明same_length数据集长度关系"),
                DomainExecutionNeed::InvalidPrefix => return d.source.fail(call_span, "B192", "前缀域约束需要独立形状 1 资源中的 u32 计数字段"),
                DomainExecutionNeed::Complete => return Ok(()),
                DomainExecutionNeed::Failed => unsafe { std::hint::unreachable_unchecked() },
            }
        }
    }
}

mod call_arguments {
    //! Typed storage and World requests for the shared B argument preparation.
    use super::*;
    use crate::syntax::wire::{Optional, ParamRef, SignatureNode, Text};
    use returns::Returned;
    use std::{borrow::Cow, collections::btree_map, ffi::c_void};

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(super) struct Parameter {
        pub(super) access: Access,
        pub(super) form: DeclaredArgumentForm,
        concrete: Optional<ParamRef>,
    }
    impl Parameter {
        const ORDINARY: Self = Self {
            access: Access::Value,
            form: DeclaredArgumentForm::Ordinary,
            concrete: Optional { present: 0, value: ParamRef { offset: 0 } },
        };

        fn read(parameters: CallParameters<'_>, index: usize) -> Self {
            match parameters {
                CallParameters::Declaration(definition) => unsafe {
                    call_parameter_source(definition.function.signature_node(), index as u64)
                },
                CallParameters::CFunction(..) => Self { access: parameters.access(index), ..Self::ORDINARY },
            }
        }
    }

    #[derive(Clone, Copy)]
    #[repr(u32)]
    enum Kind {
        BorrowedData, Acceleration, Texture, Value, Dataset, Data, Scoped,
        OwnedValue, OwnedReference, Tile, Atomic, Reference,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct ArgumentFacts {
        kind: Kind,
        owner: u32,
        scoped_dataset: u32,
        application_element: u32,
        sources: u64,
    }
    impl ArgumentFacts {
        fn of(argument: &Argument) -> Self {
            let kind = match argument {
                Argument::BorrowedData(_) => Kind::BorrowedData,
                Argument::Acceleration(_) => Kind::Acceleration,
                Argument::Texture(_) => Kind::Texture,
                Argument::Value(_) => Kind::Value,
                Argument::Dataset(_) => Kind::Dataset,
                Argument::ApplicationData(_) => Kind::Data,
                Argument::Scoped { .. } => Kind::Scoped,
                Argument::OwnedValue(_) => Kind::OwnedValue,
                Argument::OwnedReference { .. } => Kind::OwnedReference,
                Argument::Tile(_) => Kind::Tile,
                Argument::Atomic(_) => Kind::Atomic,
                Argument::Reference(_) => Kind::Reference,
            };
            let (application_element, sources) = match argument {
                Argument::BorrowedData(reference) => (0, reference.sources.len() as u64),
                Argument::Reference(OwnedBinding { place, .. }) | Argument::Atomic(place) => match place.storage() {
                    Place::ApplicationElement { sources, .. } => (1, sources.len() as u64),
                    _ => (0, 0),
                },
                _ => (0, 0),
            };
            Self {
                kind, application_element, sources,
                owner: u32::from(matches!(argument, Argument::OwnedReference { owner: Some(_), .. })),
                scoped_dataset: u32::from(matches!(argument, Argument::Scoped { value: Returned::Dataset(_), .. })),
            }
        }
        const EMPTY: Self = Self { kind: Kind::Value, owner: 0, scoped_dataset: 0, application_element: 0, sources: 0 };
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum SourcePhase { Start, Dataset, Reference, Read, Value }
    #[allow(dead_code)]
    #[repr(u32)]
    enum SourceNeed { Texture, Dataset, ApplicationReference, Scoped, Atomic, Mutable, Read, Value, Done }
    #[allow(dead_code)]
    #[repr(C, u32)]
    enum SourceAction { Acceleration(Optional<Text>), Tile, DatasetReference, ReturnDataset, ReturnValue, ReturnRead, MissingDataset, MissingValue }
    #[derive(Clone, Copy, Default)]
    #[repr(C)]
    struct SourceFacts { present: u32, continuing: u32 }

    unsafe extern "C" {
        #[link_name = "bootstrap.call_arguments::lower_source"]
        fn lower_source(phase: &mut SourcePhase, parameter: Parameter, source: SignatureNode, facts: SourceFacts, context: *mut c_void,
            apply: unsafe extern "C" fn(*mut c_void, SourceAction) -> u32) -> SourceNeed;
    }
    struct SourceArgument<'a, 'w> {
        builder: &'a mut Builder<'w>,
        arg: &'a Expr,
        read: &'a mut Option<Argument>,
        returned: &'a mut Option<Returned>,
        result: &'a mut Result<Option<Argument>>,
    }
    unsafe extern "C" fn source_action(context: *mut c_void, action: SourceAction) -> u32 {
        let SourceArgument { builder, arg, read, returned, result } = unsafe { &mut *context.cast::<SourceArgument<'_, '_>>() };
        **result = match action {
            SourceAction::Acceleration(name) => {
                let binding = (name.present != 0).then(|| arg.source_view().text(name.value))
                    .and_then(|name| builder.env.get(name));
                match binding {
                    Some(Binding::Acceleration(index)) => Ok(Some(Argument::Acceleration(*index))),
                    _ => builder.fail(arg.span(), "B183", "acceleration 借用需要已有资源名称"),
                }
            }
            SourceAction::Tile => builder.tile_view(arg).map(|value| Some(Argument::Tile(value))),
            SourceAction::DatasetReference => builder.dataset_reference(arg).map(|value| value.map(Argument::Dataset)),
            SourceAction::ReturnDataset => {
                let Some(Returned::Dataset(data)) = returned.take() else { unsafe { std::hint::unreachable_unchecked() } };
                Ok(Some(Argument::ApplicationData(data)))
            }
            SourceAction::ReturnValue => Ok(returned.take().map(Argument::resource)),
            SourceAction::ReturnRead => Ok(read.take()),
            SourceAction::MissingDataset => builder.fail(arg.span(), "B224", "dataset 值参数需要拥有的数据集"),
            SourceAction::MissingValue => builder.fail(arg.span(), "B228", "函数实参需要值或拥有资源"),
        };
        u32::from(!matches!(result, Ok(None)))
    }

    pub(super) async fn source(builder: &mut Builder<'_>, parameters: CallParameters<'_>, index: usize,
        parameter: Parameter, arg: &Expr) -> Result<Option<Argument>> {
        let world = builder.world;
        let mut phase = SourcePhase::Start;
        let mut facts = SourceFacts::default();
        let mut read = None;
        let mut returned = None;
        let mut result = Ok(None);
        loop {
            let need = {
                let mut context = SourceArgument { builder, arg, read: &mut read, returned: &mut returned, result: &mut result };
                unsafe { lower_source(&mut phase, parameter, arg.signature_node(), facts, (&mut context as *mut SourceArgument<'_, '_>).cast(), source_action) }
            };
            match need {
                SourceNeed::Done => return result,
                SourceNeed::Texture => return unsafe { world.call(builder.texture_argument(arg)).await }.map(|v| v.map(Argument::Texture)),
                SourceNeed::Atomic => return unsafe { world.call(builder.atomic_place(arg)).await }.map(|v| v.map(Argument::Atomic)),
                SourceNeed::Mutable => return unsafe { world.call(builder.mutable_argument(arg, parameter.access)).await },
                SourceNeed::Scoped => return unsafe { world.call(builder.scoped_argument(arg)).await },
                SourceNeed::Dataset => {
                    returned = unsafe { world.call(builder.evaluate_returned(arg, None)).await }?;
                    facts = SourceFacts { present: u32::from(matches!(returned, Some(Returned::Dataset(_)))),
                        continuing: u32::from(builder.flow.continues()) };
                }
                SourceNeed::ApplicationReference => {
                    let data = unsafe { world.call(builder.application_reference(arg)).await }?;
                    facts.present = u32::from(data.is_some());
                    result = Ok(data.map(Argument::BorrowedData));
                }
                SourceNeed::Read | SourceNeed::Value => {
                    let expected = unsafe { world.call(parameters.expected(world, &builder.scope, index, parameter)).await }?;
                    let present = if matches!(need, SourceNeed::Read) {
                        read = unsafe { world.call(builder.read_argument(arg, expected.as_deref())).await }?;
                        read.is_some()
                    } else {
                        returned = unsafe { world.call(builder.evaluate_returned(arg, expected.as_deref())).await }?;
                        returned.as_ref().is_some_and(|value| !matches!(value, Returned::Unit))
                    };
                    facts = SourceFacts { present: u32::from(present), continuing: u32::from(builder.flow.continues()) };
                }
            }
        }
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct HeldArgument { argument: ArgumentFacts, value_borrows: u32 }
    #[allow(dead_code)]
    #[repr(u32)]
    enum BuildPhase { Start, Lowered, Output, Reference }
    #[repr(C)]
    struct BuildCursor { index: u64, phase: BuildPhase, retains: u32, parameter: Parameter, argument: HeldArgument }
    #[allow(dead_code)]
    #[repr(u32)]
    enum BuildNeed { CountMismatch, Lower, PrepareOutput, ReadReference, Empty, Ready, Retained }
    #[allow(dead_code)]
    #[repr(u32)]
    enum BuildAction {
        Abandon, HoldDataReference, HoldReference, HoldAtomic, HoldValue, HoldOwnedValue, HoldOwnedReference,
        HoldOwnedBorrow, HoldData, Existing, ClearReference, Discard, Restore, After,
    }
    #[repr(C)]
    struct BuildHost {
        before: unsafe extern "C" fn(*mut c_void, u64) -> Parameter,
        append: unsafe extern "C" fn(*mut c_void) -> HeldArgument,
        declares_output: unsafe extern "C" fn(*mut c_void, u64) -> u32,
        apply: unsafe extern "C" fn(*mut c_void, BuildAction, u64),
        held_count: unsafe extern "C" fn(*mut c_void) -> u64,
        held: unsafe extern "C" fn(*mut c_void, u64) -> ArgumentFacts,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.call_arguments::build_arguments"]
        fn build_arguments(cursor: &mut BuildCursor, count: u64, parameters: u64, lowered: u32,
            context: *mut c_void, host: BuildHost) -> BuildNeed;
    }

    struct Arguments {
        values: Vec<Argument>,
        held: Vec<(usize, String)>,
        lowered: Option<Argument>,
        argument_span: Span,
    }
    struct BuildArguments<'a, 'w, 'p, F> {
        builder: &'a mut Builder<'w>,
        parameters: CallParameters<'p>,
        arguments: &'a mut Arguments,
        argument_span: &'a F,
        span: Span,
    }
    impl<F: Fn(usize) -> Span> BuildArguments<'_, '_, '_, F> {
        const HOST: BuildHost = BuildHost {
            before: Self::before, append: Self::append, declares_output: Self::declares_output,
            apply: Self::apply, held_count: Self::held_count, held: Self::held,
        };
        unsafe extern "C" fn before(context: *mut c_void, index: u64) -> Parameter {
            let host = unsafe { &mut *context.cast::<Self>() };
            let index = index as usize;
            let parameter = Parameter::read(host.parameters, index);
            host.arguments.argument_span = (host.argument_span)(index);
            host.builder.view_uses.before(host.arguments.argument_span);
            parameter
        }
        unsafe extern "C" fn append(context: *mut c_void) -> HeldArgument {
            let host = unsafe { &mut *context.cast::<Self>() };
            let argument = host.arguments.lowered.take().unwrap();
            let facts = HeldArgument {
                argument: ArgumentFacts::of(&argument),
                value_borrows: u32::from(matches!(&argument, Argument::Value(value) if value.ty.contains_borrows())),
            };
            host.arguments.values.push(argument);
            facts
        }
        unsafe extern "C" fn declares_output(context: *mut c_void, index: u64) -> u32 {
            let host = unsafe { &*context.cast::<Self>() };
            u32::from(host.parameters.declares_output(index as usize))
        }
        unsafe extern "C" fn held_count(context: *mut c_void) -> u64 {
            let host = unsafe { &*context.cast::<Self>() };
            host.arguments.held.len() as u64
        }
        unsafe extern "C" fn held(context: *mut c_void, slot: u64) -> ArgumentFacts {
            let host = unsafe { &*context.cast::<Self>() };
            ArgumentFacts::of(&host.arguments.values[host.arguments.held[slot as usize].0])
        }
        unsafe extern "C" fn apply(context: *mut c_void, action: BuildAction, index: u64) {
            let host = unsafe { &mut *context.cast::<Self>() };
            let builder = &mut *host.builder;
            let index = index as usize;
            let arguments = &mut *host.arguments;
            let binding = match action {
                BuildAction::Abandon => return builder.abandon_arguments(&arguments.held),
                BuildAction::After => return builder.view_uses.after(host.span),
                BuildAction::Discard | BuildAction::Restore => {
                    let (argument, name) = &arguments.held[index];
                    let binding = builder.env.remove(name).unwrap();
                    if matches!(action, BuildAction::Restore) {
                        arguments.values[*argument] = match binding {
                            Binding::Owned(value) => Argument::Reference(value),
                            Binding::ApplicationData(value) => Argument::ApplicationData(value),
                            Binding::OwnedValue(value) => Argument::OwnedValue(value),
                            Binding::Value(value) => Argument::Value(value),
                            Binding::DataReference(_) | Binding::AtomicBorrow(_) => return,
                            _ => unsafe { std::hint::unreachable_unchecked() },
                        };
                    }
                    return;
                }
                BuildAction::ClearReference => {
                    let Argument::Reference(owner) = &mut arguments.values[index] else { unsafe { std::hint::unreachable_unchecked() } };
                    owner.proof = bounds::Proof::default();
                    return;
                }
                BuildAction::Existing => {
                    let name = match &arguments.values[index] {
                        Argument::Scoped { owner, .. } | Argument::OwnedReference { owner: Some(owner), .. } => owner,
                        _ => unsafe { std::hint::unreachable_unchecked() },
                    };
                    arguments.held.push((index, name.clone()));
                    return;
                }
                BuildAction::HoldDataReference => {
                    let Argument::BorrowedData(value) = &arguments.values[index] else { unsafe { std::hint::unreachable_unchecked() } };
                    Binding::DataReference(value.clone())
                }
                BuildAction::HoldReference => {
                    let Argument::Reference(value) = &arguments.values[index] else { unsafe { std::hint::unreachable_unchecked() } };
                    Binding::Owned(value.clone())
                }
                BuildAction::HoldAtomic => {
                    let Argument::Atomic(value) = &arguments.values[index] else { unsafe { std::hint::unreachable_unchecked() } };
                    Binding::AtomicBorrow(value.clone())
                }
                BuildAction::HoldValue => {
                    let Argument::Value(value) = &arguments.values[index] else { unsafe { std::hint::unreachable_unchecked() } };
                    Binding::Value(value.clone())
                }
                BuildAction::HoldOwnedValue => {
                    let Argument::OwnedValue(value) = &arguments.values[index] else { unsafe { std::hint::unreachable_unchecked() } };
                    Binding::OwnedValue(value.clone())
                }
                BuildAction::HoldOwnedReference => {
                    let Argument::OwnedReference { place, .. } = &arguments.values[index] else { unsafe { std::hint::unreachable_unchecked() } };
                    Binding::Owned(builder.borrow_owned(place.clone()))
                }
                BuildAction::HoldOwnedBorrow => {
                    let Argument::OwnedReference { value, .. } = &arguments.values[index] else { unsafe { std::hint::unreachable_unchecked() } };
                    let mut value = value.clone();
                    value.borrow();
                    Binding::OwnedValue(value)
                }
                BuildAction::HoldData => {
                    let Argument::ApplicationData(value) = &arguments.values[index] else { unsafe { std::hint::unreachable_unchecked() } };
                    Binding::ApplicationData(value.clone())
                }
            };
            arguments.held.push((index, builder.hold_binding(binding)));
        }
    }

    pub(super) async fn build<'w, F: Fn(usize) -> Span>(
        builder: &mut Builder<'w>, parameters: CallParameters<'_>, count: usize, span: Span, argument_span: F,
        mut lower: impl std::ops::AsyncFnMut(&mut Builder<'w>, usize, Parameter) -> Result<Option<Argument>>,
    ) -> Result<Option<Vec<Argument>>> {
        let world = builder.world;
        let mut cursor = BuildCursor {
            index: 0, phase: BuildPhase::Start, retains: 0,
            parameter: Parameter::ORDINARY,
            argument: HeldArgument { argument: ArgumentFacts::EMPTY, value_borrows: 0 },
        };
        let mut arguments = Arguments { values: Vec::new(), held: Vec::new(), lowered: None, argument_span: span };
        let retain = loop {
            let lowered = u32::from(arguments.lowered.is_some() && builder.flow.continues());
            let next = {
                let mut host = BuildArguments { builder, parameters, arguments: &mut arguments, argument_span: &argument_span, span };
                unsafe {
                    build_arguments(&mut cursor, count as u64, parameters.len() as u64, lowered,
                        (&mut host as *mut BuildArguments<'_, '_, '_, F>).cast(), BuildArguments::<F>::HOST)
                }
            };
            let index = cursor.index as usize;
            match next {
                BuildNeed::CountMismatch => return builder.fail(span, "B162", "函数参数数量不匹配"),
                BuildNeed::Empty => return Ok(None),
                BuildNeed::Lower => arguments.lowered = lower(builder, index, cursor.parameter).await?,
                BuildNeed::PrepareOutput => {
                    let Argument::BorrowedData(data) = &mut arguments.values[index] else { unsafe { std::hint::unreachable_unchecked() } };
                    unsafe { world.call(builder.prepare_data_output(&mut data.data, arguments.argument_span)).await }?;
                }
                BuildNeed::ReadReference => {
                    let Argument::Reference(owner) = &mut arguments.values[index] else { unsafe { std::hint::unreachable_unchecked() } };
                    let regs = owner.place.ty().components.iter().map(|(scalar, _)| builder.reg(*scalar)).collect::<Vec<_>>();
                    let (proof, uniform, _) = unsafe { world.call(builder.read_owned_proof(&owner.place, &regs, &[])).await }?;
                    owner.proof = proof;
                    owner.uniform = uniform;
                }
                BuildNeed::Ready => break false,
                BuildNeed::Retained => break true,
            }
        };
        let values = arguments.values;
        let retained = if retain { Some(unsafe { world.call(retained(builder, parameters, &values)).await }?) } else { None };
        unsafe { world.call(checks(builder, parameters, &values, retained.as_ref(), span, &argument_span)).await }?;
        Ok(Some(values))
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum RetainAction { Scoped, TransferOwned, TransferData, Reference }
    #[repr(u32)]
    enum RetainEnvironment { End, Scoped, Read }
    #[repr(C)]
    struct RetainHost {
        inspect: unsafe extern "C" fn(*mut c_void, u64) -> ArgumentFacts,
        access: unsafe extern "C" fn(*mut c_void, u64) -> Access,
        apply: unsafe extern "C" fn(*mut c_void, RetainAction, u64),
        next: unsafe extern "C" fn(*mut c_void) -> RetainEnvironment,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.call_arguments::retain_arguments"]
        fn retain_arguments(collected: &mut u32, count: u64, context: *mut c_void, host: RetainHost) -> u32;
    }
    struct Retained<'a, 'p> {
        parameters: CallParameters<'p>,
        arguments: &'a [Argument],
        scoped: BTreeSet<&'a str>,
        transferred: Vec<view_liveness::Transfer<'a>>,
        environment: btree_map::Iter<'a, String, Binding>,
        current: Option<(&'a String, &'a Binding)>,
        borrow: view::Borrow,
    }
    impl Retained<'_, '_> {
        const HOST: RetainHost = RetainHost { inspect: Self::inspect, access: Self::access, apply: Self::apply, next: Self::next };
        unsafe extern "C" fn inspect(context: *mut c_void, index: u64) -> ArgumentFacts {
            let host = unsafe { &*context.cast::<Self>() };
            ArgumentFacts::of(&host.arguments[index as usize])
        }
        unsafe extern "C" fn access(context: *mut c_void, index: u64) -> Access {
            let host = unsafe { &*context.cast::<Self>() };
            host.parameters.access(index as usize)
        }
        unsafe extern "C" fn apply(context: *mut c_void, action: RetainAction, index: u64) {
            let host = unsafe { &mut *context.cast::<Self>() };
            let argument = &host.arguments[index as usize];
            match action {
                RetainAction::Scoped => {
                    let name = match argument {
                        Argument::Scoped { owner, .. } | Argument::OwnedReference { owner: Some(owner), .. } => owner,
                        _ => unsafe { std::hint::unreachable_unchecked() },
                    };
                    host.scoped.insert(name.as_str());
                }
                RetainAction::TransferOwned => {
                    let Argument::OwnedReference { value, place, .. } = argument else { unsafe { std::hint::unreachable_unchecked() } };
                    host.transferred.push(view_liveness::Transfer::Owned { value, place: Some(place) });
                }
                RetainAction::TransferData => {
                    let Argument::BorrowedData(reference) = argument else { unsafe { std::hint::unreachable_unchecked() } };
                    host.transferred.push(view_liveness::Transfer::BorrowedData(reference));
                }
                RetainAction::Reference => {
                    let Argument::Reference(owner) = argument else { unsafe { std::hint::unreachable_unchecked() } };
                    host.borrow.union(&owner.proof.typed_view_borrow(owner.place.ty()));
                }
            }
        }
        unsafe extern "C" fn next(context: *mut c_void) -> RetainEnvironment {
            let host = unsafe { &mut *context.cast::<Self>() };
            host.current = host.environment.next();
            match host.current {
                None => RetainEnvironment::End,
                Some((name, _)) if host.scoped.contains(name.as_str()) => RetainEnvironment::Scoped,
                Some(_) => RetainEnvironment::Read,
            }
        }
    }
    async fn retained(builder: &Builder<'_>, parameters: CallParameters<'_>, arguments: &[Argument]) -> Result<view::Borrow> {
        let mut host = Retained {
            parameters, arguments, scoped: BTreeSet::new(), transferred: Vec::new(),
            environment: builder.env.iter(), current: None, borrow: view::Borrow::default(),
        };
        let mut collected = 0;
        while unsafe {
            retain_arguments(&mut collected, arguments.len() as u64, (&mut host as *mut Retained<'_, '_>).cast(), Retained::HOST)
        } != 0 {
            let (name, binding) = unsafe { host.current.unwrap_unchecked() };
            host.borrow.union(&unsafe {
                builder.world.call(builder.view_uses.borrow(builder, name, binding, &host.transferred)).await
            }?);
        }
        Ok(host.borrow)
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum CheckPhase { Start, Arguments, Place }
    #[repr(C)]
    struct CheckCursor { index: u64, phase: CheckPhase, input: CheckInput }
    #[allow(dead_code)]
    #[repr(u32)]
    enum CheckNeed { Done, Failed, Place }
    #[allow(dead_code)]
    #[repr(u32)]
    enum CheckAction {
        OwnedData, OwnedResources, OwnedResource, Invocation, MutableResources, MutableResource,
        Tasks, TaskPosition, DataSources, ResourcePaths, FieldResource, ReferenceSource, PlaceIdentity,
        PlaceSource, HandleExclusion, HandleAvailable, Aliases,
    }
    #[repr(C)]
    struct CheckInput { argument: ArgumentFacts, access: Access }
    #[repr(C)]
    struct CheckResult { count: u64, ok: u32 }
    #[repr(C)]
    struct CheckHost {
        inspect: unsafe extern "C" fn(*mut c_void, u64) -> CheckInput,
        apply: unsafe extern "C" fn(*mut c_void, CheckAction, u64, u64, Access) -> CheckResult,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.call_arguments::check_arguments"]
        fn check_arguments(cursor: &mut CheckCursor, count: u64, context: *mut c_void, host: CheckHost) -> CheckNeed;
    }

    fn place(argument: &Argument) -> &Place {
        match argument {
            Argument::Reference(owner) => &owner.place,
            Argument::Atomic(place) => place,
            _ => unsafe { std::hint::unreachable_unchecked() },
        }
    }
    fn data_handle(argument: &Argument) -> ValueIdentity {
        match argument {
            Argument::ApplicationData(data) | Argument::Scoped { value: Returned::Dataset(data), .. } => data.root.identity(),
            _ => unsafe { std::hint::unreachable_unchecked() },
        }
    }
    fn borrowed_data(argument: &Argument) -> &application::DataReference {
        let Argument::BorrowedData(reference) = argument else { unsafe { std::hint::unreachable_unchecked() } };
        reference
    }
    struct Checks<'a, 'w, 'p, F> {
        builder: &'a mut Builder<'w>,
        parameters: CallParameters<'p>,
        arguments: &'a [Argument],
        retained: Option<&'a view::Borrow>,
        span: Span,
        argument_span: &'a F,
        resources: Vec<&'a application::Data>,
        paths: Vec<Vec<usize>>,
        tasks: view::Borrow,
        error: Option<Diagnostic>,
    }
    impl<F: Fn(usize) -> Span> Checks<'_, '_, '_, F> {
        const HOST: CheckHost = CheckHost { inspect: Self::inspect, apply: Self::apply };
        unsafe extern "C" fn inspect(context: *mut c_void, index: u64) -> CheckInput {
            let host = unsafe { &*context.cast::<Self>() };
            let index = index as usize;
            CheckInput { argument: ArgumentFacts::of(&host.arguments[index]), access: host.parameters.access(index) }
        }
        unsafe extern "C" fn apply(context: *mut c_void, action: CheckAction, index: u64, part: u64, access: Access) -> CheckResult {
            let host = unsafe { &mut *context.cast::<Self>() };
            match host.action(action, index as usize, part as usize, access) {
                Ok(count) => CheckResult { count, ok: 1 },
                Err(error) => {
                    host.error = Some(error);
                    CheckResult { count: 0, ok: 0 }
                }
            }
        }
        fn action(&mut self, action: CheckAction, index: usize, part: usize, access: Access) -> Result<u64> {
            let builder = &mut *self.builder;
            let span = self.span;
            match action {
                CheckAction::Invocation => {
                    builder.view_uses.invocation(span);
                    return Ok(0);
                }
                CheckAction::Aliases => {
                    builder.check_argument_aliases(|i| {
                        let parameter = Parameter::read(self.parameters, i);
                        (parameter.access, parameter.form == DeclaredArgumentForm::Dataset)
                    }, self.arguments, self.argument_span)?;
                    return Ok(0);
                }
                _ => {}
            }

            let argument = &self.arguments[index];
            let retained = || unsafe { self.retained.unwrap_unchecked() }.clone();
            match action {
                CheckAction::OwnedData => {
                    let Argument::ApplicationData(data) = argument else { unsafe { std::hint::unreachable_unchecked() } };
                    builder.check_view_requirement(view::Requirement::Unborrowed {
                        resource: builder.owned_resource_borrow(data), borrow: retained(), kind: view::Exclusion::Ownership, span,
                    })?;
                }
                CheckAction::OwnedResources | CheckAction::MutableResources => {
                    let value = match argument {
                        Argument::OwnedValue(value) | Argument::OwnedReference { value, .. } => value,
                        _ => unsafe { std::hint::unreachable_unchecked() },
                    };
                    self.resources = value.resources();
                    return Ok(self.resources.len() as u64);
                }
                CheckAction::OwnedResource | CheckAction::MutableResource => {
                    let data = self.resources[part];
                    let resource = if matches!(action, CheckAction::OwnedResource) { builder.owned_resource_borrow(data) }
                        else { builder.data_value_borrow(data) };
                    builder.check_view_requirement(view::Requirement::Unborrowed {
                        resource, borrow: retained(), kind: view::Exclusion::Ownership, span,
                    })?;
                }
                CheckAction::Tasks => {
                    self.tasks = builder.task_places();
                    return Ok(u64::from(!self.tasks.empty()));
                }
                CheckAction::TaskPosition => {
                    let reference = borrowed_data(argument);
                    let (offset, ty) = reference.element_layout();
                    let resource = application::dataset_origin(&reference.data, offset, ty, access.reads()).normalize();
                    builder.check_view_requirement(view::Requirement::Unborrowed {
                        resource, borrow: std::mem::take(&mut self.tasks), kind: view::Exclusion::Position(access), span,
                    })?;
                }
                CheckAction::DataSources => {
                    let reference = borrowed_data(argument);
                    builder.check_view_requirement(view::Requirement::Unborrowed {
                        resource: builder.data_borrow(&reference.sources), borrow: retained(), kind: view::Exclusion::View, span,
                    })?;
                }
                CheckAction::ResourcePaths => {
                    self.paths = view::resource_paths(borrowed_data(argument).element_layout().1);
                    return Ok(self.paths.len() as u64);
                }
                CheckAction::FieldResource => {
                    let reference = borrowed_data(argument);
                    let mut fields = std::mem::take(&mut self.paths[part]);
                    drop(fields.splice(0..0, reference.projection.iter().copied()));
                    let resource = view::Borrow::element(builder.data_value_borrow(&reference.data), fields, None);
                    builder.check_view_requirement(view::Requirement::Unborrowed {
                        resource, borrow: retained(), kind: view::Exclusion::Ownership, span,
                    })?;
                }
                CheckAction::ReferenceSource => {
                    builder.application_handle_available(borrowed_data(argument).sources[part], span, &[], &builder.path)?;
                }
                CheckAction::PlaceIdentity | CheckAction::PlaceSource => {
                    let Place::ApplicationElement { identity, sources, .. } = place(argument).storage() else {
                        unsafe { std::hint::unreachable_unchecked() }
                    };
                    let handle = if matches!(action, CheckAction::PlaceIdentity) { *identity } else { sources[part] };
                    builder.application_handle_available(handle, span, &[], &builder.path)?;
                }
                CheckAction::HandleExclusion => {
                    builder.check_view_requirement(view::Requirement::Unborrowed {
                        resource: builder.data_borrow(&[data_handle(argument)]), borrow: retained(), kind: view::Exclusion::Resource, span,
                    })?;
                }
                CheckAction::HandleAvailable => builder.application_handle_available(data_handle(argument), span, &[], &builder.path)?,
                CheckAction::Aliases | CheckAction::Invocation => unsafe { std::hint::unreachable_unchecked() },
            }
            Ok(0)
        }
    }
    async fn checks<F: Fn(usize) -> Span>(builder: &mut Builder<'_>, parameters: CallParameters<'_>, arguments: &[Argument],
        retained: Option<&view::Borrow>, span: Span, argument_span: &F) -> Result<()> {
        let world = builder.world;
        let mut cursor = CheckCursor {
            index: 0, phase: CheckPhase::Start,
            input: CheckInput { argument: ArgumentFacts::EMPTY, access: Access::Value },
        };
        loop {
            let mut context = Checks { builder, parameters, arguments, retained, span, argument_span,
                resources: Vec::new(), paths: Vec::new(), tasks: view::Borrow::default(), error: None };
            let need = unsafe {
                check_arguments(&mut cursor, arguments.len() as u64, (&mut context as *mut Checks<'_, '_, '_, F>).cast(), Checks::<F>::HOST)
            };
            match need {
                CheckNeed::Done => return Ok(()),
                CheckNeed::Failed => return Err(context.error.unwrap()),
                CheckNeed::Place => {
                    let index = cursor.index as usize;
                    unsafe { world.call(builder.require_place_access(place(&arguments[index]), cursor.input.access, span)).await }?;
                }
            }
        }
    }


    unsafe extern "C" {
        #[link_name = "bootstrap.signatures::call_parameter_source"]
        fn call_parameter_source(declaration: SignatureNode, index: u64) -> Parameter;
        #[link_name="bootstrap.signatures::declares_initialized_parameter"]
        fn declares_initialized_parameter(declaration:crate::syntax::wire::SignatureNode,index:u64)->bool;
    }

    pub(super) enum Argument {
        BorrowedData(application::DataReference),
        Acceleration(usize),
        Texture(texture::TextureReference),
        Value(Value),
        Dataset(DatasetView),
        ApplicationData(application::Data),
        Scoped { value: returns::Returned, owner: String },
        OwnedValue(owned_values::OwnedValue),
        OwnedReference{value:owned_values::OwnedValue,place:Place,owner:Option<String>},
        Tile(TileView),
        Atomic(Place),
        Reference(OwnedBinding),
    }
    impl Argument {
        pub(super) fn resource(value:returns::Returned)->Self {
            match value {returns::Returned::Dataset(data)=>Self::ApplicationData(data),returns::Returned::OwnedValue(value)=>Self::OwnedValue(value),returns::Returned::Value(value)=>Self::Value(*value),returns::Returned::Unit=>unreachable!()}
        }

    }
    pub(super) async fn parameter_type(world: &World, param: &Param, context: (&Source,&str,&crate::names::Imports,FunctionKind), target: Target) -> Result<Ty> {
        let(source,module,imports,kind)=context;
        let declared=&param.ty;
        let mut name = declared.clone();
        name.tile = false;
        let ty = unsafe { world.call(world.ty(
            &name,
            source,
            param.span,
            module,
            imports,
        )).await }?;
        match invocation::parameter_error(param,&ty,kind,target){
            invocation::ParameterError::None=>{},
            invocation::ParameterError::Owned=>return source.fail(param.span,"B224","拥有聚合通过普通CPU函数按值交接或read／write／inout借用；其他访问与执行目标尚未实现"),
            invocation::ParameterError::Tile=>return source.fail(param.span,"B207","tile 借用只能包含普通值，不能包含资源 view"),
            invocation::ParameterError::Atomic=>return source.fail(param.span,"B223","原子借用参数不能包含资源 view"),
        }
        Ok(ty)
    }
    #[derive(Clone,Copy)]
    pub(super) enum CallParameters<'a>{
        Declaration(&'a Definition),
        CFunction(&'a [CallParameter], Span),
    }
    impl<'a> CallParameters<'a>{
        pub(super) fn len(self)->usize{match self{
            Self::Declaration(definition)=>definition.function.params().len(),
            Self::CFunction(parameters,..)=>parameters.len(),
        }}
        pub(super) fn access(self,index:usize)->Access{match self{
            Self::Declaration(definition)=>definition.function.params().at(index).access(),
            Self::CFunction(parameters,..)=>match &parameters[index].kind {
                CallParameterKind::Value(_) => Access::Value,
                CallParameterKind::Reference {access,..} => *access,
            },
        }}
        pub(super) async fn expected(self, world: &World, caller: &LexicalScope, index: usize,
            parameter: Parameter) -> Result<Option<Cow<'a, Ty>>> {
            match self{
                Self::Declaration(definition)=>{
                    let formal = parameter.concrete;
                    if formal.present == 0 { return Ok(None); }
                    let parameter:crate::syntax::Param=definition.function.child(formal.value.offset);
                    // This declaration has no generic formals; its lexical names
                    // resolve in its own module, never through the caller's bindings.
                    let bindings=Arc::new(crate::generics::Bindings::default());
                    let syntax=unsafe { world.call(bindings.type_name(world,&parameter.ty(),
                        (&definition.source,&definition.module,&definition.imports),parameter.span())).await }?;
                    unsafe { world.call(world.ty(&syntax,&definition.source,parameter.span(),&definition.module,&definition.imports)).await }
                        .map(|ty|Some(Cow::Owned(ty)))
                }
                Self::CFunction(parameters,span)=>{
                    let ty=match &parameters[index].kind {
                        CallParameterKind::Value(ty) | CallParameterKind::Reference {ty,..} => ty,
                    };
                    unsafe { world.call(world.validate_type_references(ty,caller.source(),span,
                        caller.module(),caller.imports(),&mut crate::frontend::ActiveTypes::default())).await }?;
                    Ok(Some(Cow::Borrowed(ty)))
                }
            }
        }
        pub(super) fn declares_output(self,index:usize)->bool{
            match self{
                Self::Declaration(definition)=>unsafe{
                    declares_initialized_parameter(definition.function.signature_node(),index as u64)
                }
                Self::CFunction(..)=>false,
            }
        }
    }

    impl<'a> Builder<'a> {
        #[inline(never)]
        pub(super) async fn function_arguments(&mut self, key: &str, args: &Expressions, span: Span) -> Result<Option<Vec<Argument>>> {
            let callee = self.world.functions[key].clone();
            unsafe { self.world.call(self.call_arguments(CallParameters::Declaration(&callee), args, span)).await }
        }
        pub(super) async fn call_arguments(&mut self,parameters:CallParameters<'_>,args:&Expressions,span:Span)->Result<Option<Vec<Argument>>> {
            unsafe{self.world.call(build(self,parameters,args.len(),span,|index|args.at(index).span(),
                async |builder,index,parameter|unsafe{builder.world.call(source(builder,parameters,index,parameter,&args.at(index))).await})).await}
        }
        pub(super) fn check_argument_aliases(&self, parameter: impl Fn(usize)->(Access,bool), arguments: &[Argument], span: impl Fn(usize) -> Span) -> Result<()> {
            if let Some(index)=aliases::conflict(self,parameter,arguments){
                return self.fail(span(index),"B227","同一次调用的独占借用不能重叠，也不能与同一存储的只读或原子借用重叠");
            }
            Ok(())
        }
        pub(super) async fn invoke_instance(
            &mut self,
            instance: crate::generics::Instance,
            args: Vec<Argument>,
            span: Span,
            syntax: Option<&Expressions>,
        ) -> Result<Option<Value>> {
            let result = unsafe { self.world.call(self.invoke_returned(instance, args, span, None, syntax)).await }?;
            self.ordinary_return(result, span)
        }
    }
     
    mod aliases {
        use super::*;
        type Address=*const c_void;
        #[repr(C)]
        struct ArgumentInfo {
            access: Access,
            declared_dataset: u32,
            stage_dataset: u32,
            reference: u32,
            owned_value: u32,
        }

        #[derive(Default)]
        #[repr(C)]
        struct FieldSpan {
            layout: *const Ty,
            stored: *const u32,
            count: u64,
            offset: u32,
        }

        impl FieldSpan {
            fn from_layout(offset: u32, ty: &Ty) -> Self {
                Self { layout: ty, count: ty.components.len() as u64, offset, ..Self::default() }
            }

            fn stored(words: &[u32], ty: Option<&Ty>) -> Self {
                let count = ty.map_or(words.len(), |layout| words.len().min(layout.components.len()));
                Self {
                    layout: ty.map_or(std::ptr::null(), std::ptr::from_ref),
                    stored: words.as_ptr(),
                    count: count as u64,
                    offset: 0,
                }
            }
        }

        #[derive(Default)]
        #[repr(C)]
        struct StageInfo {
            present: u32,
            binding: u64,
            fields: FieldSpan,
        }

        #[repr(C)]
        struct FieldWord {
            offset: u32,
            bytes: u32,
        }
        #[repr(C)]
        struct IdentitySpan { values: *const ValueIdentity, count: u64 }
        impl IdentitySpan {
         fn borrowed(values: &[ValueIdentity]) -> Self {
          Self { values: values.as_ptr(), count: values.len() as u64 }
         }
        }
        #[repr(C)]
        struct RegionInfo {
            present: u32,
            sources: IdentitySpan,
            fields: FieldSpan,
        }
        type HandleQuery=unsafe extern "C" fn(IdentitySpan,IdentitySpan)->u32;
        #[repr(C)]
        struct AliasHost{
         argument:unsafe extern "C" fn(Address,u64)->ArgumentInfo,
         stage:unsafe extern "C" fn(Address,u64)->StageInfo,
         component:unsafe extern "C" fn(*const Ty,u64)->FieldWord,
         place_overlap:unsafe extern "C" fn(Address,u64,u64)->u32,
         region:unsafe extern "C" fn(Address,u64)->RegionInfo,
         with_handles:unsafe extern "C" fn(Address,u64,u64,HandleQuery)->u32,
        }
        unsafe extern "C"{
         #[link_name="bootstrap.call_aliases::first_conflict"]
         fn first_conflict(context:Address,count:u64,host:AliasHost)->u64;
        }
        struct Context<'a,'b,P>{
         builder:&'a Builder<'b>,
         arguments:&'a[Argument],
         parameter:P,
        }
        pub(super) fn conflict<P:Fn(usize)->(Access,bool)>(builder:&Builder<'_>,parameter:P,arguments:&[Argument])->Option<usize>{
         let context=Context{builder,arguments,parameter};
         let index=unsafe{first_conflict((&context as *const Context<'_,'_,P>).cast(),arguments.len()as u64,AliasHost{
          argument:argument::<P>,stage:stage_info::<P>,component,place_overlap:place_overlap::<P>,
          region:region_info::<P>,with_handles:with_handles::<P>,
         })}as usize;
         (index<arguments.len()).then_some(index)
        }
        unsafe fn context<'a,'b,P>(value:Address)->&'a Context<'a,'b,P>{unsafe{&*value.cast::<Context<'a,'b,P>>()}}
        unsafe extern "C" fn argument<P:Fn(usize)->(Access,bool)>(value:Address,index:u64)->ArgumentInfo{
         let cx=unsafe{context::<P>(value)};let argument=&cx.arguments[index as usize];let(access,dataset)=(cx.parameter)(index as usize);
         ArgumentInfo{access,declared_dataset:u32::from(dataset),stage_dataset:u32::from(matches!(argument,Argument::Dataset(_))),
          reference:u32::from(matches!(argument,Argument::Reference(_)|Argument::Atomic(_)|Argument::OwnedReference{..})),
          owned_value:u32::from(matches!(argument,Argument::OwnedValue(_)))}
        }
        unsafe extern "C" fn stage_info<P>(value: Address, index: u64) -> StageInfo {
            let context = unsafe { context::<P>(value) };
            let (binding, fields) = match &context.arguments[index as usize] {
                Argument::Dataset(view) => {
                    let (offset, ty) = context.builder.dataset_layout(view);
                    (view.binding, FieldSpan::from_layout(offset, ty))
                }
                Argument::Reference(OwnedBinding { place, .. })
                | Argument::Atomic(place)
                | Argument::OwnedReference { place, .. } => {
                    let Place::Element { binding, ty, words, .. } = place.storage() else {
                        return StageInfo::default();
                    };
                    (*binding, FieldSpan::stored(words, Some(ty)))
                }
                _ => return StageInfo::default(),
            };
            StageInfo { present: 1, binding: binding as u64, fields }
        }

        unsafe extern "C" fn component(layout: *const Ty, index: u64) -> FieldWord {
            let (scalar, offset) = unsafe { &*layout }.components[index as usize];
            FieldWord { offset, bytes: scalar.size() }
        }

        fn place<'a>(builder:&'a Builder<'_>,argument:&'a Argument)->Option<&'a Place>{
         match argument{
          Argument::Reference(owner)=>Some(&owner.place),Argument::Atomic(place)=>Some(place),
          Argument::OwnedReference{place,..}=>Some(place),Argument::OwnedValue(value)=>value.place.as_ref(),
          Argument::Scoped{owner,..}=>match builder.env.get(owner){
           Some(Binding::OwnedValue(value))=>value.place.as_ref(),Some(Binding::Owned(value))=>Some(&value.place),_=>None,
          },
          _=>None,
         }
        }
        unsafe extern "C" fn place_overlap<P>(value:Address,first:u64,second:u64)->u32{
         let cx=unsafe{context::<P>(value)};
         u32::from(place(cx.builder,&cx.arguments[first as usize]).zip(place(cx.builder,&cx.arguments[second as usize]))
          .is_some_and(|(a,b)|a.overlaps(b)))
        }
        unsafe extern "C" fn region_info<P>(value: Address, index: u64) -> RegionInfo {
            let context = unsafe { context::<P>(value) };
            let (sources, fields) = match &context.arguments[index as usize] {
                Argument::BorrowedData(data) => {
                    let (offset, ty) = data.element_layout();
                    (data.sources.as_slice(), FieldSpan::from_layout(offset, ty))
                }
                Argument::Reference(OwnedBinding { place, .. })
                | Argument::Atomic(place)
                | Argument::OwnedReference { place, .. } => {
                    let Place::ApplicationElement { sources, words, .. } = place.storage() else {
                        return RegionInfo { present: 0, sources: IdentitySpan::borrowed(&[]), fields: FieldSpan::default() };
                    };
                    (sources.as_slice(), FieldSpan::stored(words, None))
                }
                _ => return RegionInfo { present: 0, sources: IdentitySpan::borrowed(&[]), fields: FieldSpan::default() },
            };
            RegionInfo { present: 1, sources: IdentitySpan::borrowed(sources), fields }
        }
        // These are the original semantic owner-query products, not a second argument
        // or resource state. B only borrows their identities during the final comparison.
        fn owners(borrow:view::Borrow)->Vec<ValueIdentity>{
         borrow.owners().sources.into_iter().filter_map(|source|if let view::Source::Data(id)=source{Some(id)}else{None}).collect()
        }
        fn handles(argument:&Argument)->Vec<ValueIdentity>{
         match argument{
          Argument::BorrowedData(reference)=>{
           let mut handles=reference.sources.clone();handles.extend(owners(view::resource_borrow(&reference.data)));handles
          },
          Argument::ApplicationData(data)=>vec![data.root.identity()],
          Argument::Scoped{value,..}=>match value{
           returns::Returned::Dataset(data)=>vec![data.root.identity()],returns::Returned::OwnedValue(value)=>value.handles(),
           returns::Returned::Value(value)=>owners(value.proof.typed_view_borrow(&value.ty)),_=>Vec::new(),
          },
          Argument::OwnedValue(value)=>value.handles(),
          Argument::OwnedReference{value,place,..}=>{
           let mut handles=value.handles();if let Place::ApplicationElement{sources,resource,..}=place.storage(){
            handles.extend(sources);handles.extend(owners(resource.clone()));
           }handles
          },
          Argument::Value(value)=>owners(value.proof.typed_view_borrow(&value.ty)),
          Argument::Reference(owner)=>{
           let mut handles=owners(owner.proof.typed_view_borrow(owner.place.ty()));
           if let Place::ApplicationElement{sources,resource,..}=owner.place.storage(){handles.extend(sources);handles.extend(owners(resource.clone()));}
           handles
          },
          Argument::Atomic(place)=>match place.storage(){
           Place::ApplicationElement{sources,resource,..}=>{let mut handles=sources.clone();handles.extend(owners(resource.clone()));handles},
           _=>Vec::new(),
          },
          _=>Vec::new(),
         }
        }
        unsafe extern "C" fn with_handles<P>(value:Address,a:u64,b:u64,query:HandleQuery)->u32{
         let cx=unsafe{context::<P>(value)};
         let first=handles(&cx.arguments[a as usize]);let second=handles(&cx.arguments[b as usize]);
         unsafe{query(IdentitySpan::borrowed(&first),IdentitySpan::borrowed(&second))}
        }
    }
}

mod function_inputs {
    use super::*;
    use crate::codec::types::{Host as SourceTypeHost, HOST as SOURCE_TYPES};
    use std::{ffi::c_void, ptr};

    #[allow(dead_code)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    #[repr(u32)]
    pub(super) enum Parameter { Acceleration, Texture, Dataset, Tile, Ordinary }

    #[allow(dead_code)]
    #[repr(u32)]
    pub(super) enum DomainLayout {
        Accept,
        Reject,
        PlainLayout,
    }

    #[repr(C)]
    pub(super) struct DomainParameter {
        pub form: Parameter,
        pub layout: DomainLayout,
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum DomainAccessError {
        None,
        Acceleration,
        Dataset,
        Uniform,
    }

    #[repr(C)]
    pub(super) struct DomainBinding {
        access_error: DomainAccessError,
        pub view_check: u32,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct Mode { application: u32, c_abi: u32, cooperative: u32 }

    #[allow(dead_code)]
    #[repr(u32)]
    enum ProgramNeed { Done, Buffer, Texture }
    #[repr(C)]
    #[derive(Clone, Copy)]
    struct BindingCursor { index: u64, data: u64, texture: u64, acceleration: u64, phase: u32, form: Parameter }
    #[allow(dead_code)]
    #[repr(u32)]
    enum BindingAction { Frame, Calls, Cooperative, Acceleration, Texture, Bind, Tile, BindElements, Resources, Arrays, Completions }
    #[allow(dead_code)]
    #[repr(u32)]
    enum BindingNeed { Failed, Dataset, Type, Ordinary, Elements, Resolve, Assume, Outputs, Done }
    #[repr(C)]
    struct BindingHost {
        parameter: unsafe extern "C" fn(*const c_void, u64) -> *const TypeName,
        apply: unsafe extern "C" fn(*mut c_void, BindingAction, BindingCursor) -> u32,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct DatasetFacts { ordinary_cpu: u32, by_value: u32, inout: u32 }
    #[allow(dead_code)]
    #[repr(u32)]
    enum DatasetAction { Access, Components, Initialize, Device, OwnedAbi, Rebound, Owned, Layout, BorrowedAbi, Borrowed }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct OrdinaryFacts { owned: u32, components: u64, reference: ReferenceFacts }
    #[allow(dead_code)]
    #[repr(u32)]
    enum OrdinaryAction {
        Register, ValueAbi, Value, Borrow, Residency, OwnedValue, PlainValue, AtomicParameter,
        Origin, LocalRead, LocalWrite, ReferenceWhole, ReferenceSplit, ReferenceWord, ReferencePlace,
        Initialize, AtomicReference, ReferenceType, ContentProof, EmptyProof, TemplateValue, OwnedReference, Reference,
    }
    #[allow(dead_code)]
    #[repr(u32)]
    enum OrdinaryNeed { Incoming = 1, Template, Done }

    #[repr(C)]
    #[derive(Default)]
    struct CompletionFacts { present: u32, nested: u32, parent: u64, component: u64, input: u64 }
    #[allow(dead_code)]
    #[repr(u32)]
    enum CompletionSource { Input, Returned }
    #[repr(C)]
    struct CompletionHost {
        next: unsafe extern "C" fn(*mut c_void) -> CompletionFacts,
        publish: unsafe extern "C" fn(*mut c_void, CompletionSource, u64, u64) -> u32,
    }
    #[allow(dead_code)]
    #[repr(u32)]
    enum ReturnAction { Inspect, Publish }

    unsafe extern "C" {
        #[link_name = "bootstrap.function_inputs::prepare_program_input"]
        fn prepare_program_input(phase: &mut u32, source: &TypeName, types: SourceTypeHost,
            texture: u32, context: *mut c_void, acceleration: unsafe extern "C" fn(*mut c_void)) -> ProgramNeed;
        #[link_name = "bootstrap.function_inputs::uniform_bytes"]
        fn program_uniform_bytes(buffers: u32) -> u32;
        #[link_name = "bootstrap.function_inputs::prepare_bindings"]
        fn prepare_bindings(cursor: &mut BindingCursor, mode: Mode, count: u64, context: *mut c_void,
            host: BindingHost, types: SourceTypeHost) -> BindingNeed;
        #[link_name = "bootstrap.function_inputs::prepare_dataset"]
        fn prepare_dataset(facts: DatasetFacts, resumed: u32, context: *mut c_void,
            apply: unsafe extern "C" fn(*mut c_void, DatasetAction, u64) -> u64) -> u32;
        #[link_name = "bootstrap.function_inputs::prepare_ordinary"]
        fn prepare_ordinary(previous: u32, mode: Mode, access: Access, facts: OrdinaryFacts, context: *mut c_void,
            apply: unsafe extern "C" fn(*mut c_void, OrdinaryAction, u64, ReferenceForm)) -> OrdinaryNeed;
        #[link_name = "bootstrap.function_inputs::prepare_completions"]
        fn prepare_completions(first: u64, context: *mut c_void, host: CompletionHost) -> u32;
        #[link_name = "bootstrap.function_inputs::prepare_return"]
        fn prepare_return(application: u32, c_abi: u32, result: u32, context: *mut c_void,
            apply: unsafe extern "C" fn(*mut c_void, ReturnAction) -> u32);
    }

    #[repr(C)]
    struct UniformField {
        size: u32,
        alignment: u32,
    }

    #[repr(C)]
    pub(super) struct DomainBytes {
        pub bytes: u32,
        pub exceeded: bool,
    }

    #[repr(C)]
    struct DomainInputFields {
        source: *const TypeName,
        form: Parameter,
        access: Access,
        bound: u32,
        layout: u32,
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum DomainPlace { Texture, Acceleration, Uniform }

    #[allow(dead_code)]
    #[repr(u32)]
    enum DomainQuery { Owns, Views, Size, Alignment }

    #[allow(dead_code)]
    #[derive(PartialEq, Eq)]
    #[repr(u32)]
    enum DomainWorkKind {
        Start, Resolve, Texture, Dataset, Done, Owned, Views,
        AccelerationAccess, DatasetAccess, UniformAccess,
    }

    #[repr(C)]
    struct DomainWork {
        index: usize,
        kind: DomainWorkKind,
        binding: DomainBinding,
        form: Parameter,
        stride: u32,
    }

    #[repr(C)]
    struct DomainParameterHost {
        context: *mut std::ffi::c_void,
        inspect: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> DomainInputFields,
        query: unsafe extern "C" fn(*const std::ffi::c_void, DomainQuery) -> u32,
        place: unsafe extern "C" fn(*mut std::ffi::c_void, usize, DomainPlace),
    }

    struct DomainParameters<'a, 'b> {
        parameters: &'a [Param],
        bindings: DomainBindings<'a>,
        layout: Option<Ty>,
        program: &'b mut Program,
        roots: &'b mut BTreeMap<String, Root>,
        entry: Option<&'b mut native_function::DomainEntry>,
    }

    struct UniformLayout<'a> {
        uniforms: &'a mut [Uniform],
        roots: &'a mut BTreeMap<String, Root>,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.function_inputs::layout_uniforms"]
        fn native_layout_uniforms(
            buffers: u32,
            count: usize,
            texture_row_widths: u32,
            limit: u32,
            context: *mut std::ffi::c_void,
            field: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> UniformField,
            place: unsafe extern "C" fn(*mut std::ffi::c_void, usize, u32),
        ) -> DomainBytes;
        #[link_name = "bootstrap.function_inputs::domain_parameters"]
        fn native_domain_parameters(work: DomainWork, count: usize, gpu: u32, host: DomainParameterHost,
            types: SourceTypeHost) -> DomainWork;
        #[link_name = "bootstrap.function_inputs::parameter_form"]
        fn native_parameter_form(source: &TypeName, types: SourceTypeHost) -> Parameter;
        #[link_name = "bootstrap.function_inputs::parameter_form_with_texture"]
        fn native_parameter_form_with_texture(source: &TypeName, types: SourceTypeHost, texture: u32) -> Parameter;
        #[link_name = "bootstrap.function_inputs::domain_result"]
        fn native_domain_result(unit: u32, arguments: usize, dataset: u32, tile: u32, view: u32) -> bool;
        #[link_name = "bootstrap.function_inputs::domain_parameter"]
        fn native_domain_parameter(source: &TypeName, types: SourceTypeHost, access: Access) -> DomainParameter;
        #[link_name = "bootstrap.function_inputs::resource_parameters"]
        fn resource_parameters(count: u64, context: *mut c_void,
            inspect: unsafe extern "C" fn(*const c_void, u64) -> *const application::Data,
            publish: unsafe extern "C" fn(*mut c_void, u64, *const application::Data));
    }

    unsafe extern "C" fn uniform_field(context: *const std::ffi::c_void, index: usize) -> UniformField {
        let layout = unsafe { &*context.cast::<UniformLayout<'_>>() };
        let ty = &layout.uniforms[index].ty;
        UniformField { size: ty.size, alignment: ty.align }
    }

    unsafe extern "C" fn place_uniform(context: *mut std::ffi::c_void, index: usize, offset: u32) {
        let layout = unsafe { &mut *context.cast::<UniformLayout<'_>>() };
        let uniform = &mut layout.uniforms[index];
        uniform.offset = offset;
        layout.roots.insert(uniform.name.clone(), Root::Uniform(index));
    }

    pub(super) fn layout_uniforms(
        buffers: u32,
        texture_row_widths: u32,
        uniforms: &mut [Uniform],
        roots: &mut BTreeMap<String, Root>,
        limit: u32,
    ) -> DomainBytes {
        let count = uniforms.len();
        let mut layout = UniformLayout { uniforms, roots };
        unsafe {
            native_layout_uniforms(buffers, count, texture_row_widths, limit, std::ptr::from_mut(&mut layout).cast(), uniform_field, place_uniform)
        }
    }

    pub(super) fn domain_result(ty: &TypeName) -> bool {
        unsafe {
            native_domain_result(
                u32::from(ty.name == "void"), ty.arguments.len(), u32::from(ty.dataset),
                u32::from(ty.tile), u32::from(ty.view),
            )
        }
    }

    pub(super) fn parameter_form(param: &Param) -> Parameter {
        unsafe { native_parameter_form(&param.ty, SOURCE_TYPES) }
    }

    pub(super) fn parameter_form_with_texture(param: &Param, texture: bool) -> Parameter {
        unsafe { native_parameter_form_with_texture(&param.ty, SOURCE_TYPES, u32::from(texture)) }
    }

    pub(super) fn domain_parameter(param: &Param) -> DomainParameter {
        unsafe { native_domain_parameter(&param.ty, SOURCE_TYPES, param.access) }
    }

    unsafe extern "C" fn inspect_domain_parameter(context: *mut std::ffi::c_void, index: usize) -> DomainInputFields {
        let inputs = unsafe { &mut *context.cast::<DomainParameters<'_, '_>>() };
        let parameter = &inputs.parameters[index];
        match inputs.bindings.next().flatten() {
            Some(binding) => {
                inputs.layout = binding.layout;
                DomainInputFields {
                    source: ptr::null(), form: binding.form, access: parameter.access,
                    bound: 1, layout: u32::from(inputs.layout.is_some()),
                }
            }
            None => DomainInputFields {
                source: ptr::from_ref(&parameter.ty), form: Parameter::Ordinary, access: parameter.access,
                bound: 0, layout: 0,
            },
        }
    }

    unsafe extern "C" fn query_domain_layout(context: *const std::ffi::c_void, query: DomainQuery) -> u32 {
        let inputs = unsafe { &*context.cast::<DomainParameters<'_, '_>>() };
        let ty = inputs.layout.as_ref().unwrap();
        match query {
            DomainQuery::Owns => u32::from(ty.owns_resources()),
            DomainQuery::Views => u32::from(ty.contains_views()),
            DomainQuery::Size => ty.size,
            DomainQuery::Alignment => ty.align,
        }
    }

    unsafe extern "C" fn place_domain_parameter(context: *mut std::ffi::c_void, index: usize, place: DomainPlace) {
        let inputs = unsafe { &mut *context.cast::<DomainParameters<'_, '_>>() };
        let parameter = &inputs.parameters[index];
        match place {
            DomainPlace::Texture => {
                inputs.roots.insert(parameter.name.clone(), Root::Texture(inputs.program.textures.len()));
            }
            DomainPlace::Acceleration => {
                inputs.roots.insert(parameter.name.clone(), Root::Acceleration(inputs.program.accelerations.len()));
                inputs.program.accelerations.push(parameter.name.clone());
            }
            DomainPlace::Uniform => {
                let ty = inputs.layout.take().unwrap();
                if let Some(entry) = inputs.entry.as_deref_mut() { entry.uniform(&ty); }
                inputs.program.uniforms.push(Uniform { name: parameter.name.clone(), ty, offset: 0, ranges: Vec::new() });
            }
        }
    }

    #[inline(never)]
    pub(super) async fn domain_parameters(
        world: &World,
        definition: &Definition,
        parameters: &[Param],
        bindings: DomainBindings<'_>,
        program: &mut Program,
        roots: &mut BTreeMap<String, Root>,
        entry: Option<&mut native_function::DomainEntry>,
    ) -> Result<()> {
        let count = match &bindings {
            DomainBindings::Owned(bindings) => parameters.len().min(bindings.len()),
            DomainBindings::Shared(bindings) => parameters.len().min(bindings.len()),
            DomainBindings::Unqualified => parameters.len(),
        };
        let target = program.target;
        let gpu = u32::from(target == Target::Gpu);
        let mut inputs = DomainParameters { parameters, bindings, layout: None, program, roots, entry };
        let mut work = DomainWork {
            index: 0, kind: DomainWorkKind::Start, form: Parameter::Ordinary, stride: 0,
            binding: DomainBinding { access_error: DomainAccessError::None, view_check: 0 },
        };
        let (source, module, imports) = (&definition.source, &definition.module, &definition.imports);
        loop {
            let host = DomainParameterHost {
                context: std::ptr::from_mut(&mut inputs).cast(),
                inspect: inspect_domain_parameter, query: query_domain_layout, place: place_domain_parameter,
            };
            work = unsafe { native_domain_parameters(work, count, gpu, host, SOURCE_TYPES) };
            let (code, message) = match work.kind {
                DomainWorkKind::Resolve => {
                    let parameter = &parameters[work.index];
                    inputs.layout = Some(unsafe {
                        world.call(world.ty(&parameter.ty, source, parameter.span, module, imports)).await
                    }?);
                    continue;
                }
                DomainWorkKind::Texture => {
                    let parameter = &parameters[work.index];
                    inputs.program.textures.push(unsafe {
                        world.call(texture::binding(world, parameter, parameter.ty.texture_type().unwrap(), target, (source, module, imports))).await
                    }?);
                    if let Some(entry) = inputs.entry.as_deref_mut() { entry.texture(); }
                    continue;
                }
                DomainWorkKind::Dataset => {
                    let parameter = &parameters[work.index];
                    let binding = inputs.program.buffers.len();
                    let ty = inputs.layout.take().unwrap();
                    let count = unsafe { world.call(world.shape(&parameter.ty.count, source, parameter.span, module, imports)).await }?;
                    inputs.program.buffers.push(Buffer {
                        name: parameter.name.clone(), access: parameter.access, ty, stride: work.stride, count,
                    });
                    inputs.roots.insert(parameter.name.clone(), Root::Data(binding, parameter.access));
                    if let Some(entry) = inputs.entry.as_deref_mut() { entry.dataset(); }
                    continue;
                }
                DomainWorkKind::Owned => ("B224", "拥有结果属于CPU资源组织，不能成为program的普通存储或uniform"),
                DomainWorkKind::Views => ("B185", "含view的整域根需要read／inout dataset；write／atomic或uniform不能构造引用图"),
                DomainWorkKind::AccelerationAccess => ("B182", "acceleration 必须是 GPU program 的 read 资源"),
                DomainWorkKind::DatasetAccess => ("B101", "dataset 必须声明 read、write、inout 或 atomic"),
                DomainWorkKind::UniformAccess => ("B102", "标量参数按值传递；访问权限只用于 dataset"),
                DomainWorkKind::Done => return Ok(()),
                DomainWorkKind::Start => unsafe { std::hint::unreachable_unchecked() },
            };
            return source.fail(parameters[work.index].span, code, message);
        }
    }

    #[inline(never)]
    pub(super) async fn function_program<P: std::borrow::Borrow<Param>>(
        world: &World,
        name: &str,
        parameters: impl Iterator<Item = impl std::future::Future<Output = Result<P>>>,
        context: (&Source, &str, &crate::names::Imports, FunctionKind),
        target: Target,
        source_origin: Option<SourceOrigin>,
        mut retain: impl FnMut(P),
    ) -> Result<Program> {
        let (source, module, imports, _) = context;
        let mut buffers = Vec::new();
        let mut accelerations = Vec::new();
        let mut textures = Vec::new();
        struct AccelerationInput<'a> { name: &'a str, output: &'a mut Vec<String> }
        unsafe extern "C" fn add_acceleration(context: *mut c_void) {
            let input = unsafe { &mut *context.cast::<AccelerationInput<'_>>() };
            input.output.push(input.name.to_owned());
        }

        for next in parameters {
            let value = unsafe { world.call(next).await }?;
            let p = value.borrow();
            let mut texture = p.ty.texture_type();
            let mut acceleration = AccelerationInput { name: &p.name, output: &mut accelerations };
            let mut phase = 0;
            loop {
                let need = unsafe { prepare_program_input(&mut phase, &p.ty, SOURCE_TYPES,
                    u32::from(texture.is_some()), ptr::from_mut(&mut acceleration).cast(), add_acceleration) };
                match need {
                    ProgramNeed::Buffer => {
                        let ty = unsafe { world.call(cooperative::parameter_type(world, p, context, target)).await }?;
                        let count = unsafe { world.call(world.shape(&p.ty.count, source, p.span, module, imports)).await }?;
                        buffers.push(Buffer { name: p.name.clone(), access: p.access, stride: ir::align_up(ty.size, ty.align), ty, count });
                    }
                    ProgramNeed::Texture => {
                        textures.push(unsafe { world.call(texture::binding(world, p, texture.take().unwrap(), target, (source, module, imports))).await }?);
                    }
                    ProgramNeed::Done => break,
                }
            }
            retain(value);
        }
        let uniform_bytes = unsafe { program_uniform_bytes(buffers.len() as u32) };
        Ok(Program {
            name: name.to_owned(),
            source_origin,
            generated_origin: None,
            target,
            uniform_bytes,
            buffers,
            accelerations,
            textures,
            uniforms: Vec::new(),
            native_frame: None,
            resources: None,
            source_stages: 0,
            stages: Vec::new(),
            functions: Arc::from([]),
            prefix_requirements: Vec::new(),
            prefix_guarantees: Vec::new(),
            element_requirements: Vec::new(),
            element_guarantees: Vec::new(),
            length_requirements: Vec::new(),
            imports: BTreeMap::new(),
        })
    }

    fn origin(
        b: &Builder<'_>,
        definition: &Definition,
        name: &str,
        index: usize,
        p: &Param,
    ) -> Option<Arc<ParameterOrigin>> {
        match definition.syntax_origin {
            crate::frontend::DefinitionSyntax::Source => Some(Arc::new(ParameterOrigin::Parameter {
                index,
                name: p.name.clone(),
                instance: Arc::from(name),
                generated: false,
                site: b.source_at(p.span, SourceSyntax::Parameter),
            })),
            crate::frontend::DefinitionSyntax::CompiledInterface => None,
        }
    }

    fn parameter_value(ty: Ty, regs: Vec<Reg>) -> Value {
        let proof = bounds::Proof::default().view_parameters(&ty, &[], |i| ValueIdentity::Register(regs[i]));
        Value { ty, regs, proof, uniform: false, literal: false, constant: None }
    }

    fn content_proof(ty: &Ty, index: usize) -> bounds::Proof {
        bounds::Proof::parameter_content(index, ty.components.len())
            .view_parameters(ty, &[], |i| ValueIdentity::ParameterContent(index, i))
    }

    #[allow(dead_code)] // Values are returned by bootstrap.function_inputs.
    #[derive(Clone, Copy)]
    #[repr(u32)]
    pub(super) enum ReferenceForm { Empty, Whole, Split }

    #[repr(C)]
    pub(super) struct ReferenceLayout {
        pub(super) form: ReferenceForm,
        pub(super) count: usize,
    }

    #[derive(Clone,Copy,Default)]
    #[repr(C)]
    struct ReferenceFacts {
        array: u32,
        record: u32,
        view: u32,
        dataset: u32,
        variant: u32,
        enumeration: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.function_inputs::reference_layout"]
        fn b_reference_layout(facts: ReferenceFacts, components: usize, c_abi: u32) -> ReferenceLayout;
    }

    fn reference_facts(ty: &Ty) -> ReferenceFacts {
        ReferenceFacts {
            array: u32::from(ty.array.is_some()),
            record: u32::from(!ty.fields.is_empty()),
            view: u32::from(ty.view.is_some()),
            dataset: u32::from(ty.dataset.is_some()),
            variant: u32::from(ty.has_variants()),
            enumeration: u32::from(ty.enumeration),
        }
    }

    pub(super) fn reference_layout(ty: &Ty, c_abi: bool) -> ReferenceLayout {
        unsafe { b_reference_layout(reference_facts(ty), ty.components.len(), u32::from(c_abi)) }
    }

    fn ordinary_actions<F: FnMut(OrdinaryAction, usize, ReferenceForm)>(
        previous: u32, mode: Mode, access: Access, facts: OrdinaryFacts, mut apply: F,
    ) -> OrdinaryNeed {
        unsafe extern "C" fn apply_action<F: FnMut(OrdinaryAction, usize, ReferenceForm)>(
            context: *mut c_void, action: OrdinaryAction, component: u64, form: ReferenceForm,
        ) {
            unsafe { (&mut *context.cast::<F>())(action, component as usize, form) };
        }
        unsafe { prepare_ordinary(previous, mode, access, facts, ptr::from_mut(&mut apply).cast(), apply_action::<F>) }
    }

    async fn ordinary_parameter(
        b: &mut Builder<'_>, definition: &Definition, name: &str, mode: Mode, index: usize, p: &Param, ty: Ty,
        parameters: &mut Vec<CallParameter>, inputs: &mut Vec<Reg>,
    ) -> Result<()> {
        let facts = OrdinaryFacts { owned: u32::from(ty.owns_resources()), components: ty.components.len() as u64, reference: reference_facts(&ty) };
        let access = p.access;
        let mut ty = Some(ty);
        let mut regs = Vec::new();
        let mut value = None;
        let mut owned: Option<owned_values::OwnedValue> = None;
        let mut place: Option<Place> = None;
        let mut proof = None;
        let mut parameter_origin = None;
        let mut address = None;
        let mut component_addresses = BTreeMap::new();
        let mut words = Vec::new();
        let mut error = None;
        let mut previous = 0;
        loop {
            let need = ordinary_actions(previous, mode, access, facts, |action, component, form| match action {
                OrdinaryAction::Register => regs.push(b.reg(ty.as_ref().unwrap().components[component].0)),
                OrdinaryAction::ValueAbi => {
                    inputs.extend(&regs);
                    parameters.push(CallParameter::value(ty.as_ref().unwrap().clone()).with_origin(origin(b, definition, name, index, p)));
                }
                OrdinaryAction::Value => value = Some(parameter_value(ty.take().unwrap(), std::mem::take(&mut regs))),
                OrdinaryAction::Borrow => owned.as_mut().unwrap().borrow(),
                OrdinaryAction::Residency => residency::parameter(owned.as_mut().unwrap(), index),
                OrdinaryAction::OwnedValue => {
                    error = b.bind_owned_value(&p.name, owned.take().unwrap(), p.span).err();
                }
                OrdinaryAction::PlainValue => { b.env.insert(p.name.clone(), Binding::Value(value.take().unwrap())); }
                OrdinaryAction::AtomicParameter => {
                    b.env.insert(p.name.clone(), Binding::AtomicBorrow(Place::AtomicParameter(ty.take().unwrap())));
                }
                OrdinaryAction::Origin => parameter_origin = origin(b, definition, name, index, p),
                OrdinaryAction::LocalRead => {
                    let ty = ty.take().unwrap();
                    let (slots, storage) = b.local_slots(&ty);
                    place = Some(Place::ReadOnlyLocal(ty, slots, storage, LocalRead::Borrow));
                }
                OrdinaryAction::LocalWrite => {
                    let ty = ty.take().unwrap();
                    let (slots, storage) = b.local_slots(&ty);
                    place = Some(Place::Local(ty, slots, storage));
                }
                OrdinaryAction::ReferenceWhole => {
                    let at = [b.reg(Scalar::U32), b.reg(Scalar::U32)];
                    inputs.extend(at);
                    parameters.push(CallParameter::reference(ty.as_ref().unwrap().clone(), access).with_origin(parameter_origin.take()));
                    address = Some(at);
                }
                OrdinaryAction::ReferenceSplit => {
                    let (scalar, word) = ty.as_ref().unwrap().components[component];
                    let at = [b.reg(Scalar::U32), b.reg(Scalar::U32)];
                    inputs.extend(at);
                    parameters.push(CallParameter::reference(Ty::scalar(scalar), access).with_origin(parameter_origin.clone()));
                    component_addresses.insert(word, at);
                    words.push(word);
                }
                OrdinaryAction::ReferenceWord => words.push(ty.as_ref().unwrap().components[component].1),
                OrdinaryAction::ReferencePlace => {
                    let address = match form {
                        ReferenceForm::Whole => ReferenceAddress::Contiguous(address.take().unwrap()),
                        ReferenceForm::Empty | ReferenceForm::Split => ReferenceAddress::Components(std::mem::take(&mut component_addresses)),
                    };
                    place = Some(Place::Reference {
                        words: std::mem::take(&mut words), ty: ty.take().unwrap(), address, scope: Some(index), access,
                    });
                }
                OrdinaryAction::Initialize => b.initialize(place.as_ref().unwrap()),
                OrdinaryAction::AtomicReference => { b.env.insert(p.name.clone(), Binding::AtomicBorrow(place.take().unwrap())); }
                OrdinaryAction::ReferenceType => ty = Some(place.as_ref().unwrap().ty().clone()),
                OrdinaryAction::ContentProof => proof = Some(content_proof(place.as_ref().unwrap().ty(), index)),
                OrdinaryAction::EmptyProof => proof = Some(bounds::Proof::default()),
                OrdinaryAction::TemplateValue => {
                    value = Some(Value {
                        ty: ty.take().unwrap(), regs: std::mem::take(&mut regs), proof: proof.take().unwrap(),
                        uniform: false, literal: false, constant: None,
                    });
                }
                OrdinaryAction::OwnedReference => {
                    let mut value = owned.take().unwrap();
                    value.place = Some(place.take().unwrap());
                    b.env.insert(p.name.clone(), Binding::OwnedValue(value));
                }
                OrdinaryAction::Reference => {
                    b.env.insert(p.name.clone(), Binding::Owned(OwnedBinding {
                        proof: proof.take().unwrap(), place: place.take().unwrap(), uniform: false, initialization: None,
                    }));
                }
            });
            previous = match need {
                OrdinaryNeed::Incoming => {
                    owned = Some(unsafe { b.world.call(b.incoming_owned_value(value.take().unwrap())).await }?);
                    1
                }
                OrdinaryNeed::Template => {
                    let returned = unsafe { b.world.call(b.template_returned(value.take().unwrap(), access == Access::InOut)).await }?;
                    let returns::Returned::OwnedValue(result) = returned else { unsafe { std::hint::unreachable_unchecked() } };
                    owned = Some(result);
                    2
                }
                OrdinaryNeed::Done => return error.map_or(Ok(()), Err),
            };
        }
    }

    #[allow(dead_code)]
    #[derive(Clone, Copy)]
    #[repr(u32)]
    enum DatasetParameterWord { Root, Length, Stride, Offset }

    #[repr(C)]
    pub(super) struct ApplicationParameterInput {
        pub(super) root: Reg,
        pub(super) length: Reg,
        pub(super) scope: usize,
        pub(super) access: Access,
        pub(super) owned: u32,
        pub(super) output: u32,
    }

    #[repr(C)]
    struct ApplicationParameterHost {
        context: *mut std::ffi::c_void,
        frame: unsafe extern "C" fn(*mut std::ffi::c_void) -> u32,
        register: unsafe extern "C" fn(*mut std::ffi::c_void, DatasetParameterWord) -> Reg,
        scope: unsafe extern "C" fn(*mut std::ffi::c_void) -> usize,
    }

    #[repr(C)]
    struct DatasetParameterRegisters {
        registers: [Reg; 4],
        count: u32,
        stride: DatasetParameterWord,
        offset: DatasetParameterWord,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.function_inputs::prepare_application_dataset"]
        fn prepare_application_dataset(access: Access, host: ApplicationParameterHost) -> ApplicationParameterInput;

        #[link_name = "bootstrap.function_inputs::dataset_parameter_registers"]
        fn dataset_parameter_registers(root: Reg, length: Reg, borrowed: u32, context: *mut std::ffi::c_void,
            register: unsafe extern "C" fn(*mut std::ffi::c_void, DatasetParameterWord) -> Reg) -> DatasetParameterRegisters;
    }

    struct ApplicationParameterEmission<'a, 'w> {
        builder: &'a mut Builder<'w>,
        root: Scalar,
        status: Result<()>,
    }

    impl ApplicationParameterEmission<'_, '_> {
        unsafe extern "C" fn frame(context: *mut std::ffi::c_void) -> u32 {
            let state = unsafe { &mut *context.cast::<Self>() };
            state.status = state.builder.application_frame(state.builder.scope.span()).map(drop);
            u32::from(state.status.is_ok())
        }

        unsafe extern "C" fn register(context: *mut std::ffi::c_void, word: DatasetParameterWord) -> Reg {
            let state = unsafe { &mut *context.cast::<Self>() };
            let scalar = if matches!(word, DatasetParameterWord::Root) { state.root } else { Scalar::U32 };
            state.builder.reg(scalar)
        }

        unsafe extern "C" fn scope(context: *mut std::ffi::c_void) -> usize {
            unsafe { &mut *context.cast::<Self>() }.builder.application_output_scope()
        }
    }

    pub(super) fn application_parameter_input(builder: &mut Builder<'_>, scalar: Scalar, access: Access) -> Result<ApplicationParameterInput> {
        let mut state = ApplicationParameterEmission { builder, root: scalar, status: Ok(()) };
        let host = ApplicationParameterHost {
            context: std::ptr::from_mut(&mut state).cast(),
            frame: ApplicationParameterEmission::frame,
            register: ApplicationParameterEmission::register,
            scope: ApplicationParameterEmission::scope,
        };
        let input = unsafe { prepare_application_dataset(access, host) };
        state.status?;
        Ok(input)
    }

    struct DatasetRegisterEmission<'a, 'w> {
        builder: &'a mut Builder<'w>,
        descriptor: &'a Ty,
    }

    impl DatasetRegisterEmission<'_, '_> {
        unsafe extern "C" fn register(context: *mut std::ffi::c_void, word: DatasetParameterWord) -> Reg {
            let state = unsafe { &mut *context.cast::<Self>() };
            state.builder.reg(state.descriptor.components[word as usize].0)
        }
    }

    fn dataset_registers(builder: &mut Builder<'_>, data: &application::Data, ty: &Ty, borrowed: bool) -> DatasetParameterRegisters {
        let mut state = DatasetRegisterEmission { builder, descriptor: ty };
        unsafe { dataset_parameter_registers(data.root.regs[0], data.length.regs[0], u32::from(borrowed),
            std::ptr::from_mut(&mut state).cast(), DatasetRegisterEmission::register) }
    }

    pub(in crate::check) fn publish_owned_dataset_parameter(builder: &mut Builder<'_>, data: &application::Data,
        origin: Option<Arc<ParameterOrigin>>, parameters: &mut Vec<CallParameter>, inputs: &mut Vec<Reg>) {
        let ty = Ty::owned_dataset(data.ty.syntax(), data.count);
        let words = dataset_registers(builder, data, &ty, false);
        parameters.push(CallParameter::value(ty).with_origin(origin));
        inputs.extend(&words.registers[..words.count as usize]);
    }

    impl DatasetParameterRegisters {
        fn input_value(&self, ty: &Ty, word: DatasetParameterWord) -> Value {
            let word = word as usize;
            Value { ty: Ty::scalar(ty.components[word].0), regs: vec![self.registers[word]],
                proof: bounds::Proof::default(), literal: false, uniform: false, constant: None }
        }
    }

    fn dataset_actions<F: FnMut(DatasetAction, usize) -> u64>(facts: DatasetFacts, resumed: u32, mut apply: F) -> bool {
        unsafe extern "C" fn apply_action<F: FnMut(DatasetAction, usize) -> u64>(
            context: *mut c_void, action: DatasetAction, component: u64,
        ) -> u64 {
            unsafe { (&mut *context.cast::<F>())(action, component as usize) }
        }
        unsafe { prepare_dataset(facts, resumed, ptr::from_mut(&mut apply).cast(), apply_action::<F>) != 0 }
    }

    async fn dataset_parameter(
        b: &mut Builder<'_>, definition: &Definition, name: &str, index: usize, data_index: usize, p: &Param,
        parameters: &mut Vec<CallParameter>, inputs: &mut Vec<Reg>,
    ) -> Result<Binding> {
        let facts = DatasetFacts {
            ordinary_cpu: u32::from(definition.function.kind() == FunctionKind::Value && b.program.target == Target::Cpu),
            by_value: u32::from(p.access == Access::Value),
            inout: u32::from(p.access == Access::InOut),
        };
        let mut data: Option<application::Data> = None;
        let mut ty = None;
        let mut root_scalar = Scalar::U32;
        let mut rebound = false;
        let mut binding = None;
        let mut resumed = 0;
        loop {
            let ready = dataset_actions(facts, resumed, |action, component| {
                match action {
                    DatasetAction::Access => { b.view_access.insert(data_index, p.access); }
                    DatasetAction::Components => return b.program.buffers[data_index].ty.components.len() as u64,
                    DatasetAction::Initialize => {
                        let word = b.program.buffers[data_index].ty.components[component].1;
                        b.initialized.insert(Position::Element(data_index, word));
                    }
                    DatasetAction::Device => binding = Some(Binding::Data(b.dataset_view(data_index, p.access, true))),
                    DatasetAction::OwnedAbi => {
                        let source = origin(b, definition, name, index, p);
                        publish_owned_dataset_parameter(b, data.as_ref().unwrap(), source, parameters, inputs);
                    }
                    DatasetAction::Rebound => rebound = application::rebound(definition.function.body().as_ref().unwrap(), &p.name),
                    DatasetAction::Owned => binding = Some(Binding::ApplicationData(b.application_bind(data.take().unwrap(), rebound))),
                    DatasetAction::Layout => {
                        let layout = Builder::borrowed_dataset_parameter_type(p.access, definition.execution);
                        root_scalar = layout.components[0].0;
                        ty = Some(layout);
                    }
                    DatasetAction::BorrowedAbi => {
                        let data = data.as_mut().unwrap();
                        let ty = ty.take().unwrap();
                        let words = dataset_registers(b, data, &ty, true);
                        data.layout = application::DataLayout::Parameter {
                            parameter: index, stride: words.input_value(&ty, words.stride), offset: words.input_value(&ty, words.offset),
                        };
                        parameters.push(CallParameter::value(ty).with_origin(origin(b, definition, name, index, p)));
                        inputs.extend(&words.registers[..words.count as usize]);
                    }
                    DatasetAction::Borrowed => binding = Some(Binding::ApplicationData(data.take().unwrap())),
                }
                0
            });
            if ready { return Ok(binding.take().unwrap()); }
            data = Some(unsafe { b.world.call(b.application_parameter(data_index, index, p.access, root_scalar)).await }?);
            resumed = 1;
        }
    }

    struct CompletionRows<'a, 'w, I> {
        builder: &'a mut Builder<'w>,
        parameters: &'a mut Vec<CallParameter>,
        inputs: &'a mut Vec<Reg>,
        span: Span,
        producer: I,
        result: Option<Ty>,
        error: Option<Diagnostic>,
    }
    impl<I: Iterator<Item = (CompletionFacts, Ty)>> CompletionRows<'_, '_, I> {
        unsafe extern "C" fn next(context: *mut c_void) -> CompletionFacts {
            let rows = unsafe { &mut *context.cast::<Self>() };
            let Some((facts, result)) = rows.producer.next() else { return CompletionFacts::default(); };
            rows.result = Some(result);
            facts
        }

        unsafe extern "C" fn publish(context: *mut c_void, source: CompletionSource, input: u64, component: u64) -> u32 {
            let rows = unsafe { &mut *context.cast::<Self>() };
            let b = &mut *rows.builder;
            let result = rows.result.take().unwrap();
            let source = match source {
                CompletionSource::Input => TaskCompletionSource::Input(rows.inputs[input as usize]),
                CompletionSource::Returned => TaskCompletionSource::Returned(rows.inputs[input as usize], component as usize),
            };
            let address = [b.reg(Scalar::U32), b.reg(Scalar::U32)];
            match b.task_completion_layout(&result, rows.span) {
                Ok(layout) => {
                    b.task_completions.entry(source).or_default().push((result, address));
                    rows.parameters.push(CallParameter::reference(layout, Access::InOut));
                    rows.inputs.extend(address);
                    1
                }
                Err(error) => { rows.error = Some(error); 0 }
            }
        }

        fn prepare(mut self, first: u64) -> Result<()> {
            let host = CompletionHost { next: Self::next, publish: Self::publish };
            unsafe { prepare_completions(first, ptr::from_mut(&mut self).cast(), host); }
            self.error.map_or(Ok(()), Err)
        }
    }

    fn completion_inputs(
        b: &mut Builder<'_>, span: Span, parameters: &mut Vec<CallParameter>, inputs: &mut Vec<Reg>,
    ) -> Result<()> {
        let first = inputs.len() as u64;
        let (_, completions) = application::task_completion_parameters(parameters.iter().map(|parameter| match &parameter.kind {
            CallParameterKind::Value(ty) => (ty.components.len(), Some(ty)),
            CallParameterKind::Reference { .. } => (2, None),
        }), 0);
        let producer = completions.into_iter().map(|value| {
            let facts = match value.parent() {
                Some((parent, component)) => CompletionFacts {
                    present: 1, nested: 1, parent: parent as u64, component: component as u64, input: 0,
                },
                None => CompletionFacts { present: 1, input: value.input() as u64, ..CompletionFacts::default() },
            };
            (facts, value.result)
        });
        CompletionRows { builder: b, parameters, inputs, span, producer, result: None, error: None }.prepare(first)
    }

    pub(super) fn return_inputs(
        b: &mut Builder<'_>, c_abi: bool, result: Option<&Ty>, parameters: &mut Vec<CallParameter>, inputs: &mut Vec<Reg>,
    ) {
        fn prepare<F: FnMut(ReturnAction) -> u32>(application: u32, c_abi: u32, result: u32, mut apply: F) {
            unsafe extern "C" fn apply_action<F: FnMut(ReturnAction) -> u32>(context: *mut c_void, action: ReturnAction) -> u32 {
                unsafe { (&mut *context.cast::<F>())(action) }
            }
            unsafe { prepare_return(application, c_abi, result, ptr::from_mut(&mut apply).cast(), apply_action::<F>); }
        }

        let mut task_results = None;
        prepare(u32::from(b.application_entry()), u32::from(c_abi), u32::from(result.is_some()), |action| {
            match action {
                ReturnAction::Inspect => {
                    let values = result.unwrap().task_components();
                    let present = !values.is_empty();
                    task_results = Some(values);
                    u32::from(present)
                }
                ReturnAction::Publish => {
                    let address = [b.reg(Scalar::U32), b.reg(Scalar::U32)];
                    b.task_return_source = Some(address);
                    parameters.push(CallParameter::reference(Ty::task_return_layout(&task_results.take().unwrap()), Access::Write));
                    inputs.extend(address);
                    0
                }
            }
        });
    }

    struct ResourceInputs<'a> {
        bound: &'a [Param],
        env: &'a BTreeMap<String, Binding>,
        resources: BTreeMap<ValueIdentity, bounds::Proof>,
    }
    unsafe extern "C" fn inspect_resource(context: *const c_void, index: u64) -> *const application::Data {
        let context = unsafe { &*context.cast::<ResourceInputs<'_>>() };
        match context.env.get(&context.bound[index as usize].name) {
            Some(Binding::ApplicationData(data)) => ptr::from_ref(data),
            _ => ptr::null(),
        }
    }
    unsafe extern "C" fn publish_resource(context: *mut c_void, index: u64, resource: *const application::Data) {
        let context = unsafe { &mut *context.cast::<ResourceInputs<'_>>() };
        let mut proof = bounds::Proof::default();
        proof.set_view_borrow(0, view::resource_borrow(unsafe { &*resource }));
        context.resources.insert(ValueIdentity::ResourceParameter(index as usize, 0), proof);
    }
    struct BindingSetup<'a, 'w, 's> {
        b: &'a mut Builder<'w>,
        instance: &'s crate::generics::Instance,
        name: &'s str,
        bound: &'s [Param],
        binding: Option<Binding>,
        ty: Option<Ty>,
        paths: BTreeSet<residency::Input>,
        resources: BTreeMap<ValueIdentity, bounds::Proof>,
        requirements: Vec<contracts::Requirement>,
        parameters: Vec<CallParameter>,
        inputs: Vec<Reg>,
        error: Option<Diagnostic>,
    }

    impl BindingSetup<'_, '_, '_> {
        const HOST: BindingHost = BindingHost { parameter: Self::parameter, apply: Self::apply };

        unsafe extern "C" fn parameter(context: *const c_void, index: u64) -> *const TypeName {
            let setup = unsafe { &*context.cast::<Self>() };
            ptr::from_ref(&setup.bound[index as usize].ty)
        }

        unsafe extern "C" fn apply(context: *mut c_void, action: BindingAction, cursor: BindingCursor) -> u32 {
            let setup = unsafe { &mut *context.cast::<Self>() };
            let b = &mut *setup.b;
            let d = &setup.instance.definition;
            match action {
                BindingAction::Frame => match b.application_frame(d.function.span()) {
                    Ok(frame) => {
                        setup.parameters.push(CallParameter::value(frame.ty).with_origin(Some(Arc::new(ParameterOrigin::Frame))));
                        setup.inputs.extend(frame.regs);
                    }
                    Err(error) => { setup.error = Some(error); return 0; }
                }
                BindingAction::Calls => b.calls.push(setup.name.into()),
                BindingAction::Cooperative => b.cooperative_root = Some(0),
                BindingAction::Acceleration => setup.binding = Some(Binding::Acceleration(cursor.acceleration as usize)),
                BindingAction::Texture => {
                    let p = &setup.bound[cursor.index as usize];
                    let address = b.reg(Scalar::U64);
                    let source = origin(b, d, setup.name, cursor.index as usize, p);
                    setup.parameters.push(CallParameter::value(Ty::scalar(Scalar::U64)).with_origin(source));
                    setup.inputs.push(address);
                    let mut resource = texture::TextureReference::binding(cursor.texture as usize);
                    resource.source.parameter = Some(address);
                    setup.binding = Some(Binding::Texture(resource));
                }
                BindingAction::Bind => {
                    b.env.insert(setup.bound[cursor.index as usize].name.clone(), setup.binding.take().unwrap());
                }
                BindingAction::Tile => {
                    let p = &setup.bound[cursor.index as usize];
                    let tile = b.tiles.len();
                    b.tiles.push(CheckedTile { source: TileOrigin::Parameter(setup.ty.take().unwrap()), width: TileWidth::Parameter, access: p.access });
                    b.bind_tile(&p.name, tile);
                }
                BindingAction::BindElements => application::bind_parameter_elements(b, setup.instance.into(), &std::mem::take(&mut setup.paths)),
                BindingAction::Resources => {
                    let mut context = ResourceInputs { bound: setup.bound, env: &b.env, resources: BTreeMap::new() };
                    unsafe { resource_parameters(setup.bound.len() as u64, ptr::from_mut(&mut context).cast(), inspect_resource, publish_resource) };
                    setup.resources = context.resources;
                }
                BindingAction::Arrays => b.materialize_input_bindings(),
                BindingAction::Completions => {
                    if let Err(error) = completion_inputs(b, d.function.span(), &mut setup.parameters, &mut setup.inputs) {
                        setup.error = Some(error);
                        return 0;
                    }
                }
            }
            1
        }
    }

    #[inline(never)]
    pub(super) async fn function_parameters(
        b: &mut Builder<'_>, instance: &crate::generics::Instance, name: &str, bound_parameters: &[Param],
    ) -> Result<(Vec<CallParameter>, Vec<Reg>, BTreeSet<(ContractKind, ContractPredicate)>)> {
        let world = b.world;
        let d = &instance.definition;
        let mode = Mode {
            application: u32::from(b.application.is_some()),
            c_abi: u32::from(d.function.c_abi()),
            cooperative: u32::from(d.function.kind() == FunctionKind::Cooperative),
        };
        let context: (&Source, &str, &crate::names::Imports, FunctionKind) = (&d.source, &d.module, &d.imports, d.function.kind());
        let mut cursor = BindingCursor { index: 0, data: 0, texture: 0, acceleration: 0, phase: 0, form: Parameter::Ordinary };
        let mut setup = BindingSetup {
            b, instance, name, bound: bound_parameters, binding: None, ty: None,
            paths: BTreeSet::new(), resources: BTreeMap::new(), requirements: Vec::new(), parameters: Vec::new(),
            inputs: Vec::new(), error: None,
        };
        let mut output_contracts = BTreeSet::new();
        loop {
            let need = unsafe { prepare_bindings(&mut cursor, mode, bound_parameters.len() as u64,
                ptr::from_mut(&mut setup).cast(), BindingSetup::HOST, SOURCE_TYPES) };
            let index = cursor.index as usize;
            let b = &mut *setup.b;
            match need {
                BindingNeed::Failed => return Err(setup.error.take().unwrap()),
                BindingNeed::Dataset => {
                    setup.binding = Some(unsafe { world.call(dataset_parameter(b, d, name, index,
                        cursor.data as usize, &bound_parameters[index], &mut setup.parameters, &mut setup.inputs)).await }?);
                }
                BindingNeed::Type => setup.ty = Some(unsafe {
                    world.call(cooperative::parameter_type(world, &bound_parameters[index], context, b.program.target)).await
                }?),
                BindingNeed::Ordinary => unsafe { world.call(ordinary_parameter(b, d, name, mode, index,
                    &bound_parameters[index], setup.ty.take().unwrap(), &mut setup.parameters, &mut setup.inputs)).await }?,
                BindingNeed::Elements => {
                    let mut env = std::mem::take(&mut b.env);
                    setup.paths = unsafe { world.call(contracts::element_input_paths(b, instance.into(), &mut env, None)).await }?;
                    b.env = env;
                }
                BindingNeed::Resolve => {
                    let env = std::mem::take(&mut b.env);
                    let resolved = unsafe { world.call(contracts::resolve(b, instance.into(),
                        &LexicalScope::Function(instance.clone()), &env, &setup.resources)).await };
                    b.env = env;
                    setup.requirements = resolved?;
                }
                BindingNeed::Assume => {
                    let mut env = std::mem::take(&mut b.env);
                    unsafe { world.call(contracts::assume(b, instance.into(), &mut env, &std::mem::take(&mut setup.requirements))).await }?;
                    b.env = env;
                }
                BindingNeed::Outputs => output_contracts = unsafe { world.call(outputs::contract_predicates(b, instance)).await }?,
                BindingNeed::Done => return Ok((setup.parameters, setup.inputs, output_contracts)),
            }
        }
    }

    pub(super) mod texture {
        use super::*;
        use crate::ast::TextureType;
        #[derive(Clone)]
        pub(in crate::check) struct TextureReference {
            pub source: TextureSource,
            pub uniform: bool,
        }
        impl TextureReference {
            pub fn binding(binding: usize) -> Self {
                Self {
                    source: TextureSource {
                        binding,
                        element: None,
                        parameter: None,
                    },
                    uniform: true,
                }
            }
            pub fn shape(&self, program: &Program) -> Option<u32> {
                if self.source.element.is_some() {
                    None
                } else {
                    program.textures[self.source.binding].count
                }
            }
        }
        #[derive(Default)]
        #[repr(C)]
        struct TextureParameterType { dimensions: u32, format: u32, array: u32 }

        impl From<TextureType<'_>> for TextureParameterType {
            fn from(texture: TextureType<'_>) -> Self {
                Self {
                    dimensions: texture.dimension.components() as u32,
                    format: wire_format(texture.format),
                    array: u32::from(texture.length.is_some()),
                }
            }
        }

        #[repr(C)]
        struct TextureResourceType { dimensions: u32, format: u32, count: u32, access: Access }

        #[allow(dead_code)] // Produced by B.
        #[derive(Clone, Copy, PartialEq, Eq)]
        #[repr(u32)]
        enum TextureBorrow { Access, Mismatch, Match, Length }

        #[allow(dead_code)] // Produced by B.
        #[repr(u32)]
        enum TextureLength { Empty, Match, Mismatch }

        unsafe extern "C" {
            #[link_name = "bootstrap.function_inputs::texture_borrow"]
            fn texture_borrow(access: Access, parameter: TextureParameterType, resource: TextureResourceType) -> TextureBorrow;

            #[link_name = "bootstrap.function_inputs::texture_length"]
            fn texture_length(declared: u32, actual: u32, compare: u32) -> TextureLength;
        }

        // Zero means an unspecified format. Actual encoded formats start at zero.
        fn wire_format(format: Option<TextureFormat>) -> u32 {
            format.map_or(0, |format| format as u32 + 1)
        }

        async fn array_length(
            world: &World,
            length: crate::ast::BorrowedShape<'_>,
            context: (&Source, &str, &crate::names::Imports),
            span: Span,
            actual: Option<u32>,
        ) -> Result<Option<u32>> {
            let (source, module, imports) = context;
            let count = unsafe {
                world.call(constant::borrowed_shape(world, Some(length), source, span, module, imports)).await
            }?.unwrap();
            match unsafe { texture_length(count, actual.unwrap_or(0), u32::from(actual.is_some())) } {
                TextureLength::Empty => source.fail(span, "B239", "纹理资源数组长度必须为正"),
                TextureLength::Match => Ok(Some(count)),
                TextureLength::Mismatch => Ok(None),
            }
        }

        pub(in crate::check) async fn shape(
            world: &World,
            texture: TextureType<'_>,
            context: (&Source,&str,&crate::names::Imports),
            span: Span,
        ) -> Result<Option<u32>> {
            let Some(length) = texture.length else { return Ok(None); };
            unsafe { world.call(array_length(world, length, context, span, None)).await }
        }

        pub(in crate::check) async fn binding(
            world: &World,
            param: &Param,
            texture: TextureType<'_>,
            target: Target,
            context: (&Source, &str, &crate::names::Imports),
        ) -> Result<TextureBinding> {
            let kind = match unsafe { texture_binding(param.access, texture.into(), u32::from(target == Target::Gpu)) } {
                TextureBindingChoice::Sampled2D => TextureBindingKind::Sampled2D,
                TextureBindingChoice::Sampled3D => TextureBindingKind::Sampled3D,
                TextureBindingChoice::Storage2D => TextureBindingKind::Storage2D,
                TextureBindingChoice::Invalid => return context.0.fail(param.span, "B239",
                    "纹理需要 read 权限，GPU 的 write 纹理需要明确格式的单张 texture2d"),
            };
            Ok(TextureBinding {
                name: param.name.clone(),
                count: unsafe { world.call(shape(world, texture, context, param.span)).await }?,
                kind,
                format: texture.format,
            })
        }

        async fn borrow_match(
            world: &World,
            param: &Param,
            binding: &TextureBinding,
            count: Option<u32>,
            context: (&Source, &str, &crate::names::Imports),
        ) -> Result<TextureBorrow> {
            let texture = param.ty.texture_type();
            let parameter = texture.map(TextureParameterType::from).unwrap_or_default();
            let resource = TextureResourceType {
                dimensions: binding.dimension().components() as u32,
                format: wire_format(binding.format),
                count: count.unwrap_or(0),
                access: match binding.kind {
                    TextureBindingKind::Sampled2D | TextureBindingKind::Sampled3D => Access::Read,
                    TextureBindingKind::Storage2D => Access::Write,
                },
            };
            match unsafe { texture_borrow(param.access, parameter, resource) } {
                TextureBorrow::Length => {
                    let length = texture.unwrap().length.unwrap();
                    let matched = unsafe { world.call(array_length(world, length, context, param.span, Some(count.unwrap_or(0)))).await }?;
                    Ok(if matched.is_some() { TextureBorrow::Match } else { TextureBorrow::Mismatch })
                }
                result => Ok(result),
            }
        }

        pub(in crate::check) async fn compatible(
            world: &World,
            param: &Param,
            binding: &TextureBinding,
            count: Option<u32>,
            context: (&Source, &str, &crate::names::Imports),
        ) -> Result<bool> {
            Ok(unsafe { world.call(borrow_match(world, param, binding, count, context)).await }? == TextureBorrow::Match)
        }

        impl Builder<'_> {
            pub(in crate::check) async fn texture_parameter(&self, param: &Param, resource: &TextureReference, context:(&Source,&str,&crate::names::Imports), span: Span) -> Result<()> {
                let binding = &self.program.textures[resource.source.binding];
                match unsafe { self.world.call(borrow_match(self.world, param, binding, resource.shape(self.program), context)).await }? {
                    TextureBorrow::Match => Ok(()),
                    TextureBorrow::Access => self.fail(span, "B239", "纹理借用必须使用实际资源的访问权限"),
                    TextureBorrow::Mismatch => self.fail(span, "B239", "纹理维度、格式或资源数组形状与借用参数不一致"),
                    TextureBorrow::Length => unreachable!(),
                }
            }
            pub(in crate::check) async fn texture_argument(&mut self, expr: &Expr) -> Result<Option<TextureReference>> {
                let source=expr.source_view();let signature=expr.signature_node();
                let mut cursor=LexicalCursor{phase:0,flags:0,index:0,part:0};let mut facts=TextureArgumentFacts{present:0,array:0,bounded:0};
                let mut resource=None;let mut count=None;let mut value=None;
                loop{let step=unsafe{texture_argument_step(cursor,signature,TextureArgumentFacts{..facts})};cursor=step.cursor;match step.need{
                    TextureArgumentNeed::Binding=>{resource=match self.env.get(source.text(step.name)){Some(Binding::Texture(resource))=>Some(resource.clone()),_=>None};facts.present=u32::from(resource.is_some());},
                    TextureArgumentNeed::Resource=>return Ok(resource.take()),
                    TextureArgumentNeed::Base=>{let base=expr.child(cursor.part);resource=unsafe{self.world.call(self.texture_argument(&base)).await}?;facts.present=u32::from(resource.is_some());},
                    TextureArgumentNeed::Shape=>{count=resource.as_ref().unwrap().shape(self.program);facts.array=u32::from(count.is_some());},
                    TextureArgumentNeed::BadShape=>return self.fail(expr.child::<crate::syntax::wire::ExprNode>(cursor.part).span(),"B239","纹理下标需要资源数组"),
                    TextureArgumentNeed::Index=>{let index=expr.child(cursor.index);value=unsafe{self.world.call(self.expr(&index)).await}?;facts.present=u32::from(value.is_some());},
                    TextureArgumentNeed::IndexType=>self.require_same(&Ty::scalar(Scalar::U32),&value.as_ref().unwrap().ty,expr.child::<crate::syntax::wire::ExprNode>(cursor.index).span())?,
                    TextureArgumentNeed::Bounds=>facts.bounded=u32::from(self.index_in(value.as_ref().unwrap(),IndexDomain::Fixed(count.unwrap()),count.unwrap(),None)),
                    TextureArgumentNeed::BadBounds=>return self.fail(expr.child::<crate::syntax::wire::ExprNode>(cursor.index).span(),"B137","纹理下标有效性无法静态证明；使用数组 length 或有界条件"),
                    TextureArgumentNeed::Select=>{let mut resource=resource.take().unwrap();let value=value.take().unwrap();resource.source.element=Some(value.regs[0]);resource.uniform=value.uniform;return Ok(Some(resource));},
                    TextureArgumentNeed::Empty=>return Ok(None),
                    TextureArgumentNeed::BadArguments=>return self.fail(expr.span(),"B239","unsafe_read(纹理数组, u32 下标) 需要两个参数"),
                    TextureArgumentNeed::BadSource=>return self.fail(expr.span(),"B239","需要已有的 texture2d／texture3d 资源名称"),
                }}
            }
            pub(in crate::check) async fn texture_store(&mut self, args: &Expressions, span: Span) -> Result<()> {
                self.texture_use(args, span, TextureUse::Store).await.map(|_| ())
            }

            pub(in crate::check) async fn texture_sample(&mut self, args: &Expressions, span: Span) -> Result<Option<Value>> {
                self.texture_use(args, span, TextureUse::Sample).await
            }

            async fn texture_use(&mut self, args: &Expressions, span: Span, use_kind: TextureUse) -> Result<Option<Value>> {
                let mut phase = 0;
                let mut facts = TextureUseFacts::default();
                let mut resource = None;
                let mut operand = None;
                let mut level = None;
                loop {
                    let step = unsafe { texture_use_step(&mut phase, use_kind, u32::from(self.program.target == Target::Gpu),
                        u32::from(self.in_function), args.len(), facts) };
                    match step.need {
                        TextureUseNeed::Context => {
                            return self.fail(span, "B239", "texture_store 只能在 GPU program 的 parallel 内使用");
                        }
                        TextureUseNeed::Count => {
                            let message = match use_kind {
                                TextureUse::Store => "texture_store(write texture2d, float4) 需要两个参数",
                                TextureUse::Sample => "texture_sample(texture, float2／float3 坐标, f32 lod) 需要三个参数",
                            };
                            return self.fail(span, "B239", message);
                        }
                        TextureUseNeed::Resource => {
                            let expr = args.at(0);
                            resource = unsafe { self.world.call(self.texture_argument(&expr)).await }?;
                            if let Some(resource) = &resource {
                                facts.present = 1;
                                facts.kind = self.program.textures[resource.source.binding].kind as u32;
                                facts.array = u32::from(resource.shape(self.program).is_some());
                                facts.uniform_resource = u32::from(resource.uniform);
                            }
                        }
                        TextureUseNeed::BadStore => {
                            return self.fail(args.at(0).span(), "B239", "texture_store 需要 write texture2d");
                        }
                        TextureUseNeed::Array => {
                            return self.fail(args.at(0).span(), "B239", "采样需要单张纹理；用下标选择资源数组元素");
                        }
                        TextureUseNeed::BadSample => {
                            return self.fail(args.at(0).span(), "B239", "texture_sample 需要 read 纹理");
                        }
                        TextureUseNeed::StoreValue => {
                            let expr = args.at(1);
                            operand = unsafe { self.world.call(self.expr_expected(&expr, Some(&Ty::vector(Scalar::F32, 4)))).await }?;
                            facts.present = u32::from(operand.is_some());
                        }
                        TextureUseNeed::Coordinate => {
                            let expr = args.at(1);
                            operand = unsafe { self.world.call(self.expr(&expr)).await }?;
                            facts.present = u32::from(operand.is_some());
                            facts.uniform_coordinate = u32::from(operand.as_ref().is_some_and(|value| value.uniform));
                        }
                        TextureUseNeed::Lod => {
                            let expr = args.at(2);
                            level = unsafe { self.world.call(self.expr(&expr)).await }?;
                            facts.present = u32::from(level.is_some());
                            facts.uniform_lod = u32::from(level.as_ref().is_some_and(|value| value.uniform));
                        }
                        TextureUseNeed::Store => {
                            let texture = unsafe { resource.unwrap_unchecked() };
                            let value = unsafe { operand.unwrap_unchecked() };
                            self.require_same(&Ty::vector(Scalar::F32, 4), &value.ty, args.at(1).span())?;
                            let offset = unsafe {
                                texture_store_row(self.program.texture_row_width_start(), texture.source.binding,
                                    self.program, storage_binding)
                            };
                            let row_width = self.reg(Scalar::U32);
                            self.emit(InstKind::Uniform(row_width, offset));
                            let x = self.reg(Scalar::U32);
                            let y = self.reg(Scalar::U32);
                            self.emit(InstKind::IntegerDivide {
                                result: IntegerDivisionResult::Both { quotient: y, remainder: x },
                                src: self.global_index,
                                divisor: IntegerDivisor::Value(row_width),
                            });
                            self.emit(InstKind::TextureStore {
                                texture: texture.source,
                                coordinate: [x, y],
                                value: std::array::from_fn(|component| value.regs[component]),
                            });
                            return Ok(None);
                        }
                        TextureUseNeed::Sample => {
                            let texture = unsafe { resource.unwrap_unchecked() };
                            let coordinate = unsafe { operand.unwrap_unchecked() };
                            let lod = unsafe { level.unwrap_unchecked() };
                            self.require_same(&Ty::vector(Scalar::F32, step.dimensions as usize), &coordinate.ty, args.at(1).span())?;
                            self.require_same(&Ty::scalar(Scalar::F32), &lod.ty, args.at(2).span())?;
                            let format = self.program.textures[texture.source.binding].format;
                            let proof = bounds::Proof::texture_sample(format, &coordinate, &lod);
                            let result = std::array::from_fn(|_| self.reg(Scalar::F32));
                            self.emit(InstKind::TextureSample {
                                result, texture: texture.source, coordinate: coordinate.regs, lod: lod.regs[0],
                            });
                            return Ok(Some(Value {
                                proof, literal: false, ty: Ty::vector(Scalar::F32, 4), regs: result.to_vec(),
                                uniform: step.uniform != 0, constant: None,
                            }));
                        }
                        TextureUseNeed::Empty => return Ok(None),
                    }
                }
            }
        }

        #[repr(C)]struct TextureArgumentFacts{present:u32,array:u32,bounded:u32}
        #[repr(u32)]enum TextureArgumentNeed{Binding,Resource,Base,Shape,BadShape,Index,IndexType,Bounds,BadBounds,Select,Empty,BadArguments,BadSource}
        #[repr(C)]struct TextureArgumentStep{cursor:LexicalCursor,need:TextureArgumentNeed,name:crate::syntax::wire::Text}
        unsafe extern "C" {
            #[link_name = "bootstrap.function_body::texture_argument_step"]
            fn texture_argument_step(cursor: LexicalCursor, source: crate::syntax::wire::SignatureNode,
                facts: TextureArgumentFacts) -> TextureArgumentStep;
        }

        #[allow(dead_code)] // Produced by bootstrap.function_inputs.
        #[repr(u32)]
        enum TextureBindingChoice { Invalid = 0, Sampled2D = 2, Sampled3D = 3, Storage2D = 4 }

        #[derive(Clone, Copy)]
        #[repr(u32)]
        enum TextureUse { Sample, Store }

        #[allow(dead_code)]
        #[repr(u32)]
        enum TextureUseNeed { Context, Count, Resource, StoreValue, Coordinate, Lod, BadStore, Array, BadSample, Store, Sample, Empty }

        #[derive(Clone, Copy, Default)]
        #[repr(C)]
        struct TextureUseFacts {
            present: u32,
            kind: u32,
            array: u32,
            uniform_resource: u32,
            uniform_coordinate: u32,
            uniform_lod: u32,
        }

        #[repr(C)]
        struct TextureUseStep { need: TextureUseNeed, dimensions: u32, uniform: u32 }

        unsafe extern "C" {
            #[link_name = "bootstrap.function_inputs::texture_binding"]
            fn texture_binding(access: Access, parameter: TextureParameterType, gpu: u32) -> TextureBindingChoice;
            #[link_name = "bootstrap.function_body::texture_use_step"]
            fn texture_use_step(phase: &mut u32, use_kind: TextureUse, gpu: u32, in_function: u32,
                count: usize, facts: TextureUseFacts) -> TextureUseStep;
            #[link_name = "bootstrap.function_body::texture_store_row"]
            fn texture_store_row(first: u32, binding: usize, program: *const Program,
                storage: unsafe extern "C" fn(*const Program, usize) -> u32) -> u32;
        }

        unsafe extern "C" fn storage_binding(program: *const Program, index: usize) -> u32 {
            u32::from(unsafe { &*program }.textures[index].writable())
        }
    }
}

mod constant {
    //! 常量及引用求值借用原 World、语法和作用域，续接 B 所选的类型化操作。
    use super::*;
    use crate::{
        generics::{BindingView, Bindings},
        names::Bytes,
    };
    use std::{cell::UnsafeCell, ffi::c_void, ptr};

    #[repr(C)]
    struct ShapeDependency<'a> {
        path: Bytes,
        offset: u64,
        bindings: BindingView<'a>,
    }

    impl<'a> ShapeDependency<'a> {
        fn new(source: &'a Source, expression: &Expr, bindings: &'a Bindings) -> Self {
            Self {
                path: Bytes::slice(source.path.as_os_str().as_encoded_bytes()),
                offset: expression.signature_node().offset,
                bindings: bindings.view(),
            }
        }
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct DependencyKey<'a> {
        name: Bytes,
        shape: Option<&'a ShapeDependency<'a>>,
    }

    impl<'a> DependencyKey<'a> {
        fn named(name: &'a str) -> Self { Self { name: Bytes::new(name), shape: None } }
        fn shape(module: &'a str, shape: &'a ShapeDependency<'a>) -> Self {
            Self { name: Bytes::new(module), shape: Some(shape) }
        }
        fn name(self) -> &'a str { unsafe { self.name.text() } }
    }

    impl std::fmt::Display for DependencyKey<'_> {
        fn fmt(&self, out: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            if self.shape.is_some() { out.write_str("<shape>:")?; }
            out.write_str(self.name())
        }
    }

    unsafe extern "C" fn equal_dependency_type(left: *const c_void, right: *const c_void) -> u32 {
        u32::from(unsafe { *left.cast::<TypeName>() == *right.cast::<TypeName>() })
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.constant_evaluation::enter_dependency"]
        fn enter_dependency(path: *mut DependencyPath, key: DependencyKey<'_>,
            equal_type: unsafe extern "C" fn(*const c_void, *const c_void) -> u32) -> DependencyEntry;
        #[link_name = "bootstrap.constant_evaluation::leave_dependency"]
        fn leave_dependency(path: *mut DependencyPath);
        #[link_name = "bootstrap.constant_evaluation::release_dependencies"]
        fn release_dependencies(path: *mut DependencyPath);
    }

    #[repr(C)]
    struct DependencyPath {
        rows: *mut c_void,
        count: u64,
        capacity: u64,
    }

    #[allow(dead_code)] // Produced by the B stack.
    #[repr(u32)]
    enum DependencyStatus { Entered, Recursive, Allocation, Overflow }

    #[repr(C)]
    struct DependencyEntry { status: DependencyStatus, bytes: u64 }

    pub(crate) struct ActiveDependencies {
        path: UnsafeCell<DependencyPath>,
    }

    impl Default for ActiveDependencies {
        fn default() -> Self {
            Self { path: UnsafeCell::new(DependencyPath { rows: std::ptr::null_mut(), count: 0, capacity: 0 }) }
        }
    }

    impl Drop for ActiveDependencies {
        fn drop(&mut self) {
            unsafe { release_dependencies(self.path.get_mut()); }
        }
    }

    struct DependencyScope<'a>(&'a ActiveDependencies);

    impl Drop for DependencyScope<'_> {
        fn drop(&mut self) {
            unsafe { leave_dependency(self.0.path.get()); }
        }
    }

    impl ActiveDependencies {
        async fn evaluate<T>(&self, key: DependencyKey<'_>, evaluate: impl std::ops::AsyncFnOnce() -> T) -> Option<T> {
            let entered = unsafe { enter_dependency(self.path.get(), key, equal_dependency_type) };
            match entered.status {
                DependencyStatus::Entered => {}
                DependencyStatus::Recursive => return None,
                DependencyStatus::Allocation => std::alloc::handle_alloc_error(
                    std::alloc::Layout::from_size_align(entered.bytes as usize, std::mem::align_of::<DependencyKey<'_>>()).unwrap(),
                ),
                DependencyStatus::Overflow => panic!("capacity overflow"),
            }
            // The source and bindings remain borrowed through the active B frame.
            let _scope = DependencyScope(self);
            Some(evaluate().await)
        }
    }

    impl Builder<'_> {
        pub(super) async fn module_constant(&mut self, key: String) -> Result<Value> {
            let world = self.world;
            let constant = unsafe { world.call(evaluate(world, &key, &self.calls)) .await }?;
            let (ty, words, origin) = constant.value.clone();
            Ok(self.evaluated_constant(ty, words, origin))
        }
        pub(super) fn evaluated_constant(&mut self, ty: Ty, bits: Vec<Bits>, origin: Option<Arc<GeneratedOrigin>>) -> Value {
            self.emit_constant_value(ty, bits, origin, self.source_site.clone())
        }

        pub(super) fn literal(&mut self, scalar: Scalar, bits: Bits) -> Value {
            let mut value = self.constant(scalar, bits);
            value.literal = true;
            value
        }

        pub(crate) fn constant_value(&mut self, ty: Ty, bits: Vec<Bits>, origin: Option<Arc<GeneratedOrigin>>) -> Value {
            let source = if origin.is_some() { None } else { self.source_site.clone() };
            self.emit_constant_value(ty, bits, origin, source)
        }

        fn emit_constant_value(
            &mut self, ty: Ty, bits: Vec<Bits>, origin: Option<Arc<GeneratedOrigin>>,
            source: Option<Arc<SourceSite>>,
        ) -> Value {
            use crate::ir::dataflow::{self, Node, Span};
            let mut output = ConstantEmission {
                builder: self, origin, source, registers: Vec::with_capacity(ty.components.len().min(bits.len())),
            };
            unsafe {
                emit_constant_components(Node::ty(&ty), Span::slice(&bits), ptr::from_mut(&mut output).cast(),
                    emit_constant_component, dataflow::HOST);
            }
            Value {
                proof: bounds::Proof::default().with_constant_address_borrows(&ty, &bits),
                literal: false,
                ty,
                regs: output.registers,
                uniform: true,
                constant: Some(bits),
            }
        }
    }

    struct ConstantEmission<'a, 'world> {
        builder: &'a mut Builder<'world>,
        origin: Option<Arc<GeneratedOrigin>>,
        source: Option<Arc<SourceSite>>,
        registers: Vec<Reg>,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.constant_evaluation::emit_constant_components"]
        fn emit_constant_components(
            ty: crate::ir::dataflow::Node, bits: crate::ir::dataflow::Span,
            output: *mut c_void, emit: unsafe extern "C" fn(*mut c_void, u32, Bits),
            ir: crate::ir::dataflow::Host,
        );
    }

    unsafe extern "C" fn emit_constant_component(output: *mut c_void, scalar: u32, bits: Bits) {
        let output = unsafe { &mut *output.cast::<ConstantEmission<'_, '_>>() };
        let scalar = operators::SCALARS[scalar as usize];
        let reg = output.builder.reg(scalar);
        output.builder.code.push(Inst {
            source_site: output.source.clone(),
            generated_origin: output.origin.clone(),
            ..Inst::new(InstKind::Constant(reg, scalar, scalar.truncate(bits)))
        });
        output.registers.push(reg);
    }

    /// 阶段派生参数复用已有表达式及常量语义；没有宿主求值器或新增运行阶段。
    pub(super) async fn stage_expression(
        world: &World,
        instance: &crate::generics::Instance,
        roots: &BTreeMap<String, Root>,
        program: &Program,
        expression: &Expr,
        annotation: Option<&TypeName>,
        domain_path: &Arc<[DomainSite]>,
    ) -> Result<Root> {
        let definition = &instance.definition;
        let mut builder = unsafe { world.call(Builder::new(world, instance, program, 0, Some(&instance.name))).await }?;
        builder.source_context = Arc::new(SourceContext { domain_path: domain_path.clone(), ..(*builder.source_context).clone() });
        builder.in_function = true;
        builder.roots(roots);
        // roots中的无关uniform装载不是当前表达式的计算，不要求它们为常量。
        let first = builder.code.len();
        let mut cursor=ValueCursor::start(annotation.is_some(),true,matches!(expression.kind(),ExprKind::Name(_)));
        let mut expected:Option<Ty>=None;
        let mut value:Option<Value>=None;
        let mut operations=Vec::new();
        let mut facts=0;
        loop {
            match cursor.step(facts,&builder.code[first..]) {
                ValueNeed::Expected=>{
                    expected=Some(unsafe{world.call(builder.expected_storage(annotation.unwrap_unchecked(),expression.span())).await}?);
                }
                ValueNeed::Read=>{
                    let result=unsafe{world.call(builder.expr_expected(expression,expected.as_ref())).await}?;
                    value=Some(builder.value_result(result,expression.span())?);
                }
                ValueNeed::Validate=>{
                    let value=unsafe{value.as_ref().unwrap_unchecked()};
                    if let Some(expected)=&expected {
                        builder.require_same(expected,&value.ty,expression.span())?;
                    }
                    facts=u32::from(value.ty.contains_views())|(u32::from(value.constant.is_some())<<1);
                }
                ValueNeed::Reject=>return definition.source.fail(expression.span(),"B114",
                    "阶段派生参数必须可完全编译期求值；运行期或逐元素表达式放在 parallel 中"),
                ValueNeed::Sources=>{
                    let value=unsafe{value.as_mut().unwrap_unchecked()};
                    value.regs.sort_unstable();
                    operations=source_operations(&builder.code,first,&value.regs);
                }
                need @ (ValueNeed::Literal|ValueNeed::Reference)=>{
                    let value=unsafe{value.take().unwrap_unchecked()};
                    let origin=(!operations.is_empty()).then(||Arc::new(GeneratedOrigin {
                        reason:GenerationReason::StageConstantEvaluation,
                        trigger:Some(GenerationAnchor::StageConstantEvaluation {
                            expression:builder.source_at(expression.span(),SourceSyntax::Expression),operations,
                        }),
                    }));
                    let root=Root::Literal(value.ty,value.constant.unwrap(),origin);
                    return Ok(if matches!(need,ValueNeed::Reference){
                        root.reference_literal(||builder.source_at(expression.span(),SourceSyntax::Expression))
                    }else{root});
                }
            }
        }
    }

    pub(super) fn constant_context(name:&str)->Program {
    Program {
                name: name.into(),
                source_origin: None,
                generated_origin: None,
                target: Target::Compute,
                buffers: Vec::new(),
                accelerations: Vec::new(),
                textures: Vec::new(),
                uniforms: Vec::new(),
                uniform_bytes: 0,
                native_frame: None,
                resources: None,
                source_stages: 0,
                stages: Vec::new(),
            functions: std::sync::Arc::from([]),
                prefix_requirements: Vec::new(),
                prefix_guarantees: Vec::new(), element_requirements: Vec::new(), element_guarantees: Vec::new(), length_requirements: Vec::new(), imports: BTreeMap::new(),
            }
    }
    pub(crate) use self::shape as borrowed_shape;

    impl World {
        pub(crate) async fn source_shape(
            &self,shape:&crate::syntax::Shape,bindings:&Arc<crate::generics::Bindings>,
            source:&Source,span:Span,module:&str,imports:&crate::names::Imports,
        )->Result<u32>{
            source_shape(self,shape,bindings,source,span,module,imports).await
        }
        pub(crate) async fn shape(
            &self,shape:&Option<Shape>,source:&Source,span:Span,module:&str,imports:&crate::names::Imports,
        )->Result<Option<u32>>{
            borrowed_shape(self,shape.as_ref().map(Shape::borrowed),source,span,module,imports).await
        }
    }

    // 编号与形状共享原整数表达式、类型及常量求值所有者。
    pub(crate) async fn variant_discriminant(world:&World,identity:&str,source:&Source,module:&str,imports:&crate::names::Imports,representation:&Ty,expression:&Expr,bindings:&Arc<crate::generics::Bindings>)->Result<u32> {
        unsafe { world.call(integer_expression(world,DependencyKey::named(&format!("<variant-tag>:{identity}")),source,module,imports,representation,expression,bindings,
            ("B268","变体编号必须是可完全编译期求值的底层整数"))).await }
    }
    async fn integer_expression(world:&World,key:DependencyKey<'_>,source:&Source,module:&str,imports:&crate::names::Imports,representation:&Ty,expression:&Expr,bindings:&Arc<crate::generics::Bindings>,diagnostic:(&'static str,&'static str))->Result<u32> {
        bindings.check_expression(expression,source)?;
        unsafe { world.call(integer_value(world,key,source,module,imports,representation,expression.span(),bindings,diagnostic,
            async |builder| unsafe { world.call(builder.expr(expression)) .await })) .await }
    }
    async fn integer_value(world:&World,key:DependencyKey<'_>,source:&Source,module:&str,imports:&crate::names::Imports,representation:&Ty,
        span:Span,bindings:&Arc<crate::generics::Bindings>,diagnostic:(&'static str,&'static str),
        read:impl std::ops::AsyncFnOnce(&mut Builder<'_>)->Result<Option<Value>>)->Result<u32> {
        unsafe { world.call(world.evaluating_constants.evaluate(key, async || {
            let context = constant_context(key.name());
            let mut builder = Builder::expression(world, &context, source, module, imports, bindings.clone(), span);
            builder.in_function = true;
            let returned = read(&mut builder).await?;
            let value = builder.value_result(returned, span)?;
            builder.require_same(representation, &value.ty, span)?;
            let words = value.constant.as_deref().map_or(crate::ir::dataflow::Span::EMPTY, crate::ir::dataflow::Span::slice);
            let result = unsafe { integer_result(words, crate::ir::dataflow::Span::slice(&builder.code), crate::ir::dataflow::HOST) };
            if result.present != 0 { Ok(result.value) } else { source.fail(span, diagnostic.0, diagnostic.1) }
        })).await }.unwrap_or_else(|| source.fail(span, "B160", format!("编译期表达式与类型递归依赖 {key}")))
    }

    // The runtime/SDK schema is kept as data. This reader borrows its actual nodes;
    // all typing, numeric operations, construction and emitted code stay in Builder.
    impl Builder<'_> {
        async fn reference_expr(&mut self,expression:&crate::ast::Expr,expected:Option<&Ty>)->Result<Option<Value>> {
            let mut value=unsafe { self.world.call(self.at_source(expression.span,SourceSyntax::Expression,async |builder|
                unsafe { builder.world.call(builder.reference_syntax(expression,expected)).await })).await }?;
            if let Some(value)=&mut value{self.bound_value(value);}
            Ok(value)
        }
        async fn reference_call_arguments(&mut self,parameters:cooperative::CallParameters<'_>,args:&[crate::ast::Expr],span:Span)->Result<Option<Vec<cooperative::Argument>>> {
            unsafe{self.world.call(call_arguments::build(self,parameters,args.len(),span,|index|args[index].span,
                async |builder,index,parameter|builder.reference_argument(parameters,&args[index],index,parameter).await)).await}
        }
    }

    #[derive(Clone,Copy)]
    #[repr(C)]
    struct Name {data:*const u8,count:usize}
    #[derive(Clone,Copy)]
    #[repr(C)]
    struct Origin {present:u32,source:*const c_void,generated:*const c_void}
    #[repr(C)]
    struct OriginHost {
        inspect:unsafe extern "C" fn(*const Inst)->Origin,
        append:unsafe extern "C" fn(*mut c_void,*const Inst),
    }
    unsafe extern "C" {
        #[link_name="bootstrap.constant_evaluation::constant_result"]
        fn b_constant_result(facts:u32,code:crate::ir::dataflow::Span,ir:crate::ir::dataflow::Host)->u32;
        #[link_name="bootstrap.constant_evaluation::source_operations"]
        fn b_source_operations(code:crate::ir::dataflow::Span,first:usize,used:crate::ir::dataflow::Span,
            output:*mut c_void,origin:OriginHost,ir:crate::ir::dataflow::Host);
    }
    pub(super) fn constant_result(views:bool,constant:bool,code:&[Inst])->bool {
        unsafe{b_constant_result(u32::from(views)|(u32::from(constant)<<1),
            crate::ir::dataflow::Span::slice(code),crate::ir::dataflow::HOST)!=0}
    }
    unsafe extern "C" fn inspect_origin(value:*const Inst)->Origin {
        let value=unsafe{&*value};
        Origin{present:u32::from(value.generated_origin.is_some()),
            source:value.source_site.as_ref().map_or(ptr::null(),|value|Arc::as_ptr(value).cast()),
            generated:value.generated_origin.as_ref().map_or(ptr::null(),|value|Arc::as_ptr(value).cast())}
    }
    unsafe extern "C" fn append_operation(output:*mut c_void,value:*const Inst) {
        unsafe{&mut *output.cast::<Vec<OperationOrigin>>()}.push(OperationOrigin::from_instruction(unsafe{&*value}));
    }
    pub(super) fn source_operations(code:&[Inst],first:usize,used:&[Reg])->Vec<OperationOrigin> {
        let mut output=Vec::new();
        unsafe{b_source_operations(crate::ir::dataflow::Span::slice(code),first,
            crate::ir::dataflow::Span::slice(used),ptr::from_mut(&mut output).cast(),
            OriginHost{inspect:inspect_origin,append:append_operation},crate::ir::dataflow::HOST);}
        output
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.constant_evaluation::module_initializer"]
        fn module_initializer(source: crate::syntax::wire::SignatureNode, name: Name, wrappers: u32)
            -> crate::syntax::wire::Optional<u64>;
    }

    type ConstantValue = (Ty, Vec<Bits>, Option<Arc<GeneratedOrigin>>);

    async fn module_value(
        world: &World, key: &str, calls: &[String], definition: &Arc<crate::frontend::Definition>,
    ) -> Result<ConstantValue> {
        let instance = unsafe {
            world.call(crate::generics::instantiate(world, key, definition, Vec::new(), &[])).await
        }?;
        let result = unsafe { world.call(instance.bindings.type_name(
            world, &definition.function.result(), (&definition.source, &definition.module, &definition.imports),
            definition.function.span())).await }?;
        let wrappers = u32::from(result.dataset) | (u32::from(result.view) << 1) | (u32::from(result.tile) << 2);
        let initializer = unsafe {
            module_initializer(definition.function.signature_node(), Name::of(&result.name), wrappers)
        };
        if initializer.present == 0 {
            return definition.source.fail(definition.function.span(), "B234", "const 需要普通值类型，不能持有资源或 void");
        }
        let expression = definition.function.source_view().node(initializer.value);
        module_expression(world, key, calls, definition, instance, &result, &expression).await
    }

    async fn module_expression(
        world:&World,key:&str,calls:&[String],definition:&Arc<crate::frontend::Definition>,
        instance:crate::generics::Instance,result_name:&TypeName,expression:&Expr,
    )->Result<ConstantValue> {
        let context=constant_context(key);
        let mut builder = unsafe { world.call(Builder::new(world, &instance, &context, 0, Some(key))).await }?;
        builder.in_function=true;
        builder.calls.extend_from_slice(calls);
        builder.calls.push(key.into());
        let span = definition.function.span();
        let expected = unsafe { world.call(world.ty(result_name, &definition.source, span,
            &definition.module, &definition.imports)).await }?;
        if expected.owns_resources() {
            return definition.source.fail(span, "B224",
                "拥有结果由普通CPU函数返回；并行元素与通用拥有聚合尚未实现");
        }
        let returned = unsafe { world.call(builder.evaluate_returned(expression, Some(&expected))).await }?;
        let mut returned = returned.ok_or_else(|| Diagnostic {
            source: definition.source.clone(), span: expression.span(), code: "B228",
            message: "返回需要值或拥有资源".into(),
        })?;
        unsafe { world.call(builder.check_returned_type(&mut returned, &expected, expression.span())).await }?;
        let value = builder.ordinary_return(Some(returned), span)?.unwrap();
        if !constant_result(value.ty.contains_views(),value.constant.is_some(),&builder.code) {
            return definition.source.fail(span,"B234",
                "const 初始化尚不能完全在编译期求值；不允许资源、运行期运算或控制流");
        }
        let operations=source_operations(&builder.code,0,&[]);
        let origin=(!operations.is_empty()).then(||Arc::new(GeneratedOrigin {
            reason:GenerationReason::ModuleConstantEvaluation,
            trigger:Some(GenerationAnchor::ModuleConstantEvaluation {
                definition:definition.source_origin().map(Arc::new),constant:Arc::from(key),operations,
            }),
        }));
        Ok((value.ty,value.constant.unwrap(),origin))
    }

    pub(crate) fn evaluate<'w>(world: &'w World, key: &str, calls: &[String])
        -> impl Future<Output = Result<&'w crate::frontend::EvaluatedConstant>>
    {
        evaluate_value(world, key, calls, true)
    }

    impl World {
        pub(crate) fn prepare_constant(&self, key: &str)
            -> impl Future<Output = Result<&crate::frontend::EvaluatedConstant>>
        {
            evaluate_value(self, key, &[], false)
        }
    }

    async fn evaluate_value<'w>(world: &'w World, key: &str, calls: &[String], record_use: bool)
        -> Result<&'w crate::frontend::EvaluatedConstant>
    {
        let definition = &world.functions[key];
        let constant = match definition.constant.get() {
            Some(cached) => cached.as_ref(),
            None => unsafe { world.call(world.evaluating_constants.evaluate(DependencyKey::named(key), async || {
                let parent_inputs = world.build_declarations.as_ref().map(|inputs| inputs.take());
                let result = module_value(world, key, calls, definition).await;
                let mut used = Default::default();
                if let (Some(inputs), Some(parent)) = (&world.build_declarations, parent_inputs) {
                    used = inputs.replace(parent);
                }
                let value = result?;
                let constant = definition.constant.get_or_init(|| Arc::new(crate::frontend::EvaluatedConstant {
                    value, inputs: used,
                }));
                Ok(constant.as_ref())
            })).await }.unwrap_or_else(|| definition.source.fail(
                definition.function.span(), "B160", format!("编译期值与类型递归依赖 {key}"),
            ))?,
        };
        if record_use && let Some(inputs) = &world.build_declarations {
            inputs.borrow_mut().insert(crate::build::Declaration::Constant(key.into()));
        }
        Ok(constant)
    }

    #[derive(Clone,Copy,PartialEq,Eq)]
    #[repr(u32)]
    enum ExpressionKind {Number,StaticU32,Bool,Name,Member,Index,Call,Invoke,Construct,Specialize,FunctionRef,Cooperate,Target,Unary,Binary,Select}
    #[derive(Clone,Copy)]
    #[repr(C)]
    struct ExpressionView {
     kind:ExpressionKind,text:Name,first:*const crate::ast::Expr,second:*const crate::ast::Expr,
     third:*const crate::ast::Expr,ty:*const TypeName,types:*const GenericArgument,type_count:usize,
     args:*const crate::ast::Expr,arg_count:usize,bits:u64,
    }
    #[repr(C)]
    struct ExpressionHost {inspect:unsafe extern "C" fn(*const crate::ast::Expr)->ExpressionView}
    impl Name {
     fn of(value:&str)->Self{Self{data:value.as_ptr(),count:value.len()}}
     unsafe fn text<'a>(self)->&'a str{
      unsafe{std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.data,self.count))}
     }
    }
    // This is one synchronous field projection of the actual SDK expression. The
    // owning schema and all child storage outlive this reader; nothing is retained.
    fn expression_view(expression:&crate::ast::Expr)->ExpressionView {
     use crate::ast::ExprKind as K;
     let mut view=ExpressionView{kind:ExpressionKind::Number,text:Name::of(""),
      first:ptr::null(),second:ptr::null(),third:ptr::null(),ty:ptr::null(),
      types:[].as_ptr(),type_count:0,args:[].as_ptr(),arg_count:0,bits:0};
     match &expression.kind{
      K::Number(text)=>{view.kind=ExpressionKind::Number;view.text=Name::of(text);}
      K::StaticU32(value)=>{view.kind=ExpressionKind::StaticU32;view.bits=(*value).into();}
      K::Bool(value)=>{view.kind=ExpressionKind::Bool;view.bits=u64::from(*value);}
      K::Name(name)=>{view.kind=ExpressionKind::Name;view.text=Name::of(name);}
      K::Member(base,name)=>{view.kind=ExpressionKind::Member;view.first=&**base;view.text=Name::of(name);}
      K::Index(base,index)=>{view.kind=ExpressionKind::Index;view.first=&**base;view.second=&**index;}
      K::Call(name,args)=>{view.kind=ExpressionKind::Call;view.text=Name::of(name);view.args=args.as_ptr();view.arg_count=args.len();}
      K::Invoke(callee,args)=>{view.kind=ExpressionKind::Invoke;view.first=&**callee;view.args=args.as_ptr();view.arg_count=args.len();}
      K::Construct(ty,args)=>{view.kind=ExpressionKind::Construct;view.ty=ty;view.args=args.as_ptr();view.arg_count=args.len();}
      K::Specialize(name,types,args)=>{view.kind=ExpressionKind::Specialize;view.text=Name::of(name);view.types=types.as_ptr();view.type_count=types.len();view.args=args.as_ptr();view.arg_count=args.len();}
      K::FunctionRef(name,types)=>{view.kind=ExpressionKind::FunctionRef;view.text=Name::of(name);view.types=types.as_ptr();view.type_count=types.len();}
      K::Cooperate(name,types,args)=>{view.kind=ExpressionKind::Cooperate;view.text=Name::of(name);view.args=args.as_ptr();view.arg_count=args.len();if let Some(types)=types{view.types=types.as_ptr();view.type_count=types.len();}}
      K::Target(_,expression)=>{view.kind=ExpressionKind::Target;view.first=&**expression;}
      K::Unary(op,value)=>{view.kind=ExpressionKind::Unary;view.text=Name::of(op);view.first=&**value;}
      K::Binary(op,left,right)=>{view.kind=ExpressionKind::Binary;view.text=Name::of(op);view.first=&**left;view.second=&**right;}
      K::Select(condition,yes,no)=>{view.kind=ExpressionKind::Select;view.first=&**condition;view.second=&**yes;view.third=&**no;}
     }
     view
    }
    unsafe extern "C" fn inspect_expression(expression:*const crate::ast::Expr)->ExpressionView {
     expression_view(unsafe{&*expression})
    }
    #[repr(u32)]
    enum SyntaxNeed {Number,StaticU32,Bool,Name,First,Second,Member,Index=8,InvalidIndex,Negative,Unary,Binary,ShortCircuit,Select,Type,Construct,Call,FunctionRef,Cooperate,Target,Invoke,Empty}
    #[repr(C)]
    struct SyntaxCursor {phase:u32}
    #[repr(u32)]
    pub(super) enum ValueNeed {Expected,Read,Validate,Reject,Sources,Literal,Reference}
    #[repr(C)]
    pub(super) struct ValueCursor {phase:u32,flags:u32}
    unsafe extern "C" {
     #[link_name="bootstrap.constant_evaluation::syntax_start"]
     fn b_syntax_start()->SyntaxCursor;
     #[link_name="bootstrap.constant_evaluation::syntax_step"]
     fn b_syntax_step(cursor:*mut SyntaxCursor,expression:ExpressionView,present:u32,first_type:*const Ty,
      host:ExpressionHost,types:ir::properties::NumericHost)->SyntaxNeed;
     #[link_name="bootstrap.constant_evaluation::value_start"]
     fn b_value_start(flags:u32)->ValueCursor;
     #[link_name="bootstrap.constant_evaluation::value_step"]
     fn b_value_step(cursor:*mut ValueCursor,facts:u32,code:crate::ir::dataflow::Span,ir:crate::ir::dataflow::Host)->ValueNeed;
    }
    impl ValueCursor {
     pub(super) fn start(annotation:bool,sources:bool,name:bool)->Self{
      unsafe{b_value_start(u32::from(annotation)|(u32::from(sources)<<1)|(u32::from(name)<<2))}
     }
     pub(super) fn step(&mut self,facts:u32,code:&[Inst])->ValueNeed{
      unsafe{b_value_step(self,facts,crate::ir::dataflow::Span::slice(code),crate::ir::dataflow::HOST)}
     }
    }

    impl Builder<'_> {
     pub(super) async fn reference_syntax(&mut self,expression:&crate::ast::Expr,expected:Option<&Ty>)->Result<Option<Value>> {
      let view=expression_view(expression);let span=expression.span;
      let mut cursor=unsafe{b_syntax_start()};let mut facts=0;
      let mut first:Option<Value>=None;let mut second:Option<Value>=None;let mut ty:Option<Ty>=None;
      loop {
       let first_type=first.as_ref().map_or(ptr::null(),|value| &raw const value.ty);
       match unsafe{b_syntax_step(&mut cursor,view,facts,first_type,
        ExpressionHost{inspect:inspect_expression},ir::properties::NUMERIC_HOST)} {
        SyntaxNeed::Number=>return self.number_expression(unsafe{view.text.text()},span),
        SyntaxNeed::StaticU32=>return self.constant_expression(Scalar::U32,view.bits),
        SyntaxNeed::Bool=>return self.constant_expression(Scalar::Bool,view.bits),
        SyntaxNeed::Name=>return unsafe{self.world.call(self.name_expr(view.text.text(),span)).await}.map(Some),
        SyntaxNeed::First=>{
         first=unsafe{self.world.call(self.reference_expr(&*view.first,None)).await}?;
         facts=u32::from(first.is_some());
        }
        SyntaxNeed::Second=>{
         second=unsafe{self.world.call(self.reference_expr(&*view.second,None)).await}?;
         facts=u32::from(second.is_some());
        }
        SyntaxNeed::Member=>return self.member_value(unsafe{first.take().unwrap_unchecked()},unsafe{view.text.text()},span).map(Some),
        SyntaxNeed::InvalidIndex=>return self.fail(span,"B136","此类型不能按固定值下标读取"),
        SyntaxNeed::Index=>{
         let value=unsafe{first.take().unwrap_unchecked()};let index=unsafe{&*view.second};
         return unsafe{self.world.call(self.array_value_at(value,index.span,async |builder|
          unsafe{builder.world.call(builder.reference_expr(index,None)).await})).await};
        }
        SyntaxNeed::Negative=>return self.negative_number(unsafe{expression_view(&*view.first).text.text()},span).map(Some),
        SyntaxNeed::Unary=>return self.unary_value(unsafe{view.text.text()},unsafe{first.take().unwrap_unchecked()},span).map(Some),
        SyntaxNeed::Binary=>return self.binary(unsafe{view.text.text()},unsafe{first.take().unwrap_unchecked()},
         unsafe{second.take().unwrap_unchecked()},span,None).map(Some),
        SyntaxNeed::ShortCircuit=>{
         let left=unsafe{first.take().unwrap_unchecked()};let right=unsafe{&*view.second};
         return unsafe{self.world.call(self.short_circuit_value(view.text.text(),left,right.span,async |builder|
          Ok(unsafe{builder.world.call(builder.reference_expr(right,None)).await}?.map(returns::Returned::value)),
          async |_,_|Ok(()),span)).await};
        }
        SyntaxNeed::Select=>{
         let condition=unsafe{first.take().unwrap_unchecked()};
         self.require_bool(&condition,span)?;
         let yes=unsafe{&*view.second};let no=unsafe{&*view.third};
         let returned=unsafe{self.world.call(self.selection_after_condition(condition,
          (yes.span,async |builder|Ok(unsafe{builder.world.call(builder.reference_expr(yes,expected)).await}?.map(returns::Returned::value))),
          (no.span,async |builder|Ok(unsafe{builder.world.call(builder.reference_expr(no,expected)).await}?.map(returns::Returned::value))),
          async |_,_|Ok(()),span)).await}?;
         return self.ordinary_return(returned,span);
        }
        SyntaxNeed::Type=>{
         ty=Some(unsafe{self.world.call(self.world.ty(&*view.ty,self.scope.source(),span,self.scope.module(),self.scope.imports())).await}?);
        }
        SyntaxNeed::Construct=>{
         let args=unsafe{std::slice::from_raw_parts(view.args,view.arg_count)};
         return unsafe{self.world.call(self.record_values(ty.take().unwrap_unchecked(),args.len(),span,
          async |builder,index,expected|unsafe{builder.world.call(builder.reference_expr(&args[index],expected)).await})).await};
        }
        SyntaxNeed::Call=>{
         let args=unsafe{std::slice::from_raw_parts(view.args,view.arg_count)};
         let explicit=(view.kind==ExpressionKind::Specialize).then(||unsafe{std::slice::from_raw_parts(view.types,view.type_count)});
         return unsafe{self.world.call(self.reference_call(view.text.text(),explicit,args,expected,span)).await};
        }
        SyntaxNeed::FunctionRef=>return self.fail(span,"B236","静态函数引用只能作为集合算法参数或 bind 的首参数，不能作为普通值"),
        SyntaxNeed::Cooperate=>return self.fail(span,"B208","cooperate 调用只能作为协作根块的局部声明"),
        SyntaxNeed::Target=>return self.fail(span,"B266","target 调用由 CPU 主流程发起，元素实例与协作成员不能选择发起位置"),
        SyntaxNeed::Invoke=>{
         let callee=unsafe{&*view.first};let args=unsafe{std::slice::from_raw_parts(view.args,view.arg_count)};
         let result=unsafe{self.world.call(self.function_value_arguments(callee.span,span,
          async |builder|unsafe{builder.world.call(builder.reference_expr(callee,None)).await},
          async |builder,parameters|unsafe{builder.world.call(builder.reference_call_arguments(cooperative::CallParameters::CFunction(parameters,span),args,span)).await})).await}?;
         return self.ordinary_return(result,span);
        }
        SyntaxNeed::Empty=>return Ok(None),
       }
      }
     }
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct PlaceHost {
     inspect:unsafe extern "C" fn(*const crate::ast::Expr)->ExpressionView,
     binding:unsafe extern "C" fn(*const Builder<'_>,Name)->u32,
    }
    unsafe extern "C" fn place_binding(builder:*const Builder<'_>,name:Name)->u32{
     let builder=unsafe{&*builder};
     u32::from(matches!(builder.env.get(unsafe{name.text()}),
      Some(Binding::AtomicBorrow(_)|Binding::ViewElement{..}|Binding::Owned(_)|Binding::OwnedValue(_))))
    }
    #[repr(u32)]
    enum PlaceNeed {Name,External,Parent,Member,BaseValue=5,Materialize=8,ArrayIndex=10,ReadPlace,ViewAt,Empty,Invalid}
    #[repr(C)]
    struct PlaceCursor {phase:u32}
    #[repr(u32)]
    enum ArgumentNeed {Place=1,AtomicPlace,MutablePlace,Expected,Read,MutableReturned=7,AtomicError,Resource,Empty}
    #[repr(C)]
    struct ArgumentCursor {phase:u32,access:Access}
    unsafe extern "C" {
     #[link_name="bootstrap.constant_evaluation::is_place"]
     fn b_is_place(expression:*const crate::ast::Expr,context:*const Builder<'_>,host:PlaceHost)->u32;
     #[link_name="bootstrap.constant_evaluation::place_start"]
     fn b_place_start()->PlaceCursor;
     #[link_name="bootstrap.constant_evaluation::place_step"]
     fn b_place_step(cursor:*mut PlaceCursor,expression:ExpressionView,base_type:*const Ty,
      context:*const Builder<'_>,host:PlaceHost,types:ir::properties::NumericHost)->PlaceNeed;
     #[link_name="bootstrap.constant_evaluation::argument_step"]
     fn b_argument_step(cursor:*mut ArgumentCursor,expression:*const crate::ast::Expr,context:*const Builder<'_>,
      host:PlaceHost,present:u32)->ArgumentNeed;
     #[link_name="bootstrap.constant_evaluation::next_argument"]
     fn b_next_argument(index:&mut usize,count:usize)->crate::syntax::wire::Optional<usize>;
    }
    impl Builder<'_> {
     pub(super) fn reference_is_place(&self,expression:&crate::ast::Expr)->bool{
      unsafe{b_is_place(expression,self,PlaceHost{inspect:inspect_expression,binding:place_binding})!=0}
     }
     pub(super) async fn reference_place(&mut self,expression:&crate::ast::Expr)->Result<Option<Place>>{
      unsafe{self.world.call(self.at_source(expression.span,SourceSyntax::Place,
       async |builder|builder.reference_place_body(expression).await)).await}
     }
     async fn reference_place_body(&mut self,expression:&crate::ast::Expr)->Result<Option<Place>>{
      let span=expression.span;self.view_uses.before(span);
      let view=expression_view(expression);let mut cursor=unsafe{b_place_start()};
      let mut place:Option<Place>=None;let mut value:Option<Value>=None;
      let host=PlaceHost{inspect:inspect_expression,binding:place_binding};
      loop {
       let base_type=place.as_ref().map(Place::ty).or_else(||value.as_ref().map(|value|&value.ty));
       match unsafe{b_place_step(&mut cursor,view,base_type.map_or(ptr::null(),ptr::from_ref),
        self,host,ir::properties::NUMERIC_HOST)}{
        PlaceNeed::Name=>return self.name_place(unsafe{view.text.text()},span).map(Some),
        PlaceNeed::External=>{
         let args=unsafe{std::slice::from_raw_parts(view.args,view.arg_count)};
         let types=unsafe{std::slice::from_raw_parts(view.types,view.type_count)};
         return unsafe{self.world.call(self.external_position_value(types,args.len(),span,args.first().map(|a|a.span).unwrap_or(span),
          async |builder|unsafe{builder.world.call(builder.reference_expr(&args[0],None)).await})).await};
        }
        PlaceNeed::Parent=>{
         place=unsafe{self.world.call(self.reference_place(&*view.first)).await}?;
        }
        PlaceNeed::Member=>return self.member_position(unsafe{place.take().unwrap_unchecked()},unsafe{view.text.text()},span),
        PlaceNeed::BaseValue=>{
         value=unsafe{self.world.call(self.reference_expr(&*view.first,None)).await}?;
        }
        PlaceNeed::Materialize=>{place=Some(self.materialize_array(unsafe{value.take().unwrap_unchecked()},None).place);}
        PlaceNeed::ArrayIndex=>{
         let base=unsafe{place.take().unwrap_unchecked()};let index=unsafe{&*view.second};
         return unsafe{self.world.call(self.array_place_at(base,index.span,
          async |builder|unsafe{builder.world.call(builder.reference_expr(index,None)).await})).await};
        }
        PlaceNeed::ReadPlace=>{
         value=Some(unsafe{self.world.call(self.read_place(place.as_ref().unwrap_unchecked(),(&*view.first).span,None)).await}?);
        }
        PlaceNeed::ViewAt=>{
         let index=unsafe{&*view.second};
         return unsafe{self.world.call(self.view_value_at(value.take().unwrap_unchecked(),index.span,
          async |builder|unsafe{builder.world.call(builder.reference_expr(index,None)).await})).await};
        }
        PlaceNeed::Empty=>return Ok(None),
        PlaceNeed::Invalid=>return self.fail(span,"B138","表达式不是可赋值位置"),
       }
      }
     }
     async fn reference_argument(&mut self,parameters:cooperative::CallParameters<'_>,
      expression:&crate::ast::Expr,index:usize,parameter:cooperative::Parameter)->Result<Option<cooperative::Argument>>{
      let access=parameter.access;
      let mut cursor=ArgumentCursor{phase:0,access};let mut present=0;
      let mut place:Option<Place>=None;let mut expected=None;let mut value:Option<Value>=None;
      let host=PlaceHost{inspect:inspect_expression,binding:place_binding};
      loop{
       match unsafe{b_argument_step(&mut cursor,expression,self,host,present)}{
        ArgumentNeed::Place=>{
         place=unsafe{self.world.call(self.reference_place(expression)).await}?;
         present=u32::from(place.is_some());
        }
        ArgumentNeed::AtomicPlace=>return self.atomic_place_value(unsafe{place.take().unwrap_unchecked()},expression.span)
         .map(|place|place.map(cooperative::Argument::Atomic)),
        ArgumentNeed::MutablePlace=>{
         let place=unsafe{self.world.call(self.mutable_place_value(place.take().unwrap_unchecked(),access,expression.span)).await}?;
         return Ok(Some(cooperative::Argument::Reference(self.borrow_owned(place))));
        }
        ArgumentNeed::Expected=>{expected=unsafe{self.world.call(parameters.expected(self.world,&self.scope,index,parameter)).await}?;}
        ArgumentNeed::Read=>{
         value=unsafe{self.world.call(self.reference_expr(expression,expected.as_deref())).await}?;
         present=u32::from(self.flow.continues());
        }
        ArgumentNeed::MutableReturned=>return unsafe{self.world.call(self.mutable_returned_argument(
         value.take().map(returns::Returned::value),access,expression.span)).await},
        ArgumentNeed::AtomicError=>return self.fail(expression.span,"B138","表达式不是可赋值位置"),
        ArgumentNeed::Resource=>return Ok(value.take().map(returns::Returned::value).map(cooperative::Argument::resource)),
        ArgumentNeed::Empty=>return Ok(None),
       }
      }
     }
     pub(super) async fn reference_arguments(&mut self,args:&[crate::ast::Expr])->Result<Option<Vec<Value>>>{
      let mut cursor=0;
      let mut values=Vec::new();
      loop{
       let next=unsafe{b_next_argument(&mut cursor,args.len())};
       if next.present==0{return Ok(Some(values));}
       let value=unsafe{self.world.call(self.reference_expr(&args[next.value],None)).await}?;
       let Some(value)=value else{return Ok(None);};
       values.push(value);
      }
     }
    }

    #[repr(u32)]
    enum ShapeNeed { Value, Name, Expression }

    #[repr(C)]
    struct ShapeRequest {
        need: ShapeNeed,
        value: u32,
        name: Bytes,
        expression: u64,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.constant_evaluation::source_shape"]
        fn b_source_shape(source: crate::syntax::wire::SignatureNode, bindings: BindingView<'_>) -> ShapeRequest;
        #[link_name = "bootstrap.constant_evaluation::integer_result"]
        fn integer_result(words: crate::ir::dataflow::Span, code: crate::ir::dataflow::Span, ir: crate::ir::dataflow::Host)
            -> crate::syntax::wire::Optional<u32>;
    }

    const SHAPE_EXPRESSION_ERROR: (&str, &str) = (
        "B234", "形状或const实参必须完全在编译期求值，不能包含运行期运算或副作用",
    );

    async fn shape_constant(world: &World, name: &str, source: &Source, span: Span, module: &str,
        imports: &crate::names::Imports) -> Result<u32> {
        let key = world.resolve(name, module, imports, true).unique();
        let Some(key) = key.filter(|key| world.functions[key].function.kind() == FunctionKind::Constant) else {
            return source.fail(span, "B015", format!("未知或不明确的编译期 const {name}"));
        };
        let constant = unsafe { world.call(evaluate(world, &key, &[])).await }?;
        if constant.value.0 != Ty::scalar(Scalar::U32) {
            return source.fail(span, "B015", "形状或 const 实参必须为 u32 标量");
        }
        Ok(constant.value.1[0] as u32)
    }

    pub(super) async fn source_shape(
        world: &World, shape: &crate::syntax::Shape, bindings: &Arc<crate::generics::Bindings>,
        source: &Source, span: Span, module: &str, imports: &crate::names::Imports,
    ) -> Result<u32> {
        let request = unsafe { b_source_shape(shape.signature_node(), bindings.view()) };
        match request.need {
            ShapeNeed::Value => Ok(request.value),
            ShapeNeed::Name => unsafe { world.call(shape_constant(world, request.name.text(), source, span, module, imports)).await },
            ShapeNeed::Expression => {
                let expression = shape.child(request.expression);
                let dependency = ShapeDependency::new(source, &expression, bindings);
                unsafe { world.call(integer_expression(world, DependencyKey::shape(module, &dependency), source,
                    module, imports, &Ty::scalar(Scalar::U32), &expression, bindings, SHAPE_EXPRESSION_ERROR)).await }
            }
        }
    }

    pub(crate) async fn shape(world: &World, shape: Option<crate::ast::BorrowedShape<'_>>, source: &Source,
        span: Span, module: &str, imports: &crate::names::Imports) -> Result<Option<u32>> {
        use crate::ast::BorrowedShape;
        match shape {
            None => Ok(None),
            Some(BorrowedShape::Literal(value)) => Ok(Some(value)),
            Some(BorrowedShape::Constant(name)) => {
                unsafe { world.call(shape_constant(world, name, source, span, module, imports)).await }.map(Some)
            }
            Some(BorrowedShape::Expression(expression)) => {
                let key = format!("<shape>:{}:{module}:{}", source.path.display(), crate::ast::expression_name(expression));
                let bindings = Arc::new(crate::generics::Bindings::default());
                unsafe { world.call(integer_value(world, DependencyKey::named(&key), source, module, imports,
                    &Ty::scalar(Scalar::U32), expression.span, &bindings, SHAPE_EXPRESSION_ERROR,
                    async |builder| unsafe { builder.world.call(builder.reference_expr(expression, None)).await })).await }.map(Some)
            }
        }
    }

    #[repr(C)]
    struct CallInput {name:Name,explicit:u32,types:*const GenericArgument,type_count:usize,arg_count:usize,expected_result:u32}
    #[repr(C)]
    struct CallFacts {present:u32,owns:u32}
    #[repr(C, u32)]
    enum CallResolution { Missing, Unique(crate::syntax::wire::SignatureNode), Ambiguous }

    #[repr(C)]
    struct CallHost {
     context:*mut c_void,
     type_argument:unsafe extern "C" fn(*const GenericArgument,usize)->u32,
     declared_type:unsafe extern "C" fn(*const c_void,Name)->u32,
     function:unsafe extern "C" fn(*mut c_void,Name)->CallResolution,
    }

    struct ReferenceLookup<'a> {
     world:&'a World,
     scope:&'a LexicalScope,
     resolved:&'a mut Option<(String,Arc<Definition>)>,
    }
    impl ReferenceLookup<'_> {
     unsafe extern "C" fn declared_type(context:*const c_void,name:Name)->u32 {
      let lookup=unsafe{&*context.cast::<Self>()};
      u32::from(!lookup.world.resolve(unsafe{name.text()},lookup.scope.module(),lookup.scope.imports(),false).is_missing())
     }

     unsafe extern "C" fn function(context:*mut c_void,name:Name)->CallResolution {
      let lookup=unsafe{&mut *context.cast::<Self>()};
      match lookup.world.resolve(unsafe{name.text()},lookup.scope.module(),lookup.scope.imports(),true) {
       crate::frontend::NameResolution::Missing=>CallResolution::Missing,
       crate::frontend::NameResolution::Ambiguous=>CallResolution::Ambiguous,
       crate::frontend::NameResolution::Unique(key)=>{
        let definition=lookup.world.functions[&key].clone();
        let source=definition.function.signature_node();
        *lookup.resolved=Some((key,definition));
        CallResolution::Unique(source)
       }
      }
     }
    }
    #[repr(u32)]
    enum CallNeed {VariantLookup,Owns,Variant,ResourceError,ResultType,ExpectedResult,InvalidResultTypes,MissingResultContext,FunctionFrom,PositionFrom,ReadPosition,Empty,InvalidConst,ExplicitType=14,CheckType,Arguments=18,Instance,Invoke,Ambiguous,InvalidArgumentCount,LayoutType,LayoutSize,LayoutAlign,InvalidLayoutArguments,UnknownGeneric,CFunction,Println,Subgroup,SubgroupValue,ReadView,UnsafeRead,InvalidReadArguments,FinalType,Construct,IndexContext,OrdinalContext,Builtin,CheckOwns}
    #[repr(C)]
    struct CallCursor {phase:u32,type_known:u32,type_visible:u32,variant:usize}
    #[repr(u32)]
    enum CReferenceNeed {Count,Name,FunctionRef,Invalid}
    unsafe extern "C"{
     #[link_name="bootstrap.constant_evaluation::call_start"]
     fn b_call_start()->CallCursor;
     #[link_name="bootstrap.constant_evaluation::call_step"]
     fn b_call_step(cursor:*mut CallCursor,input:CallInput,facts:CallFacts,host:CallHost)->CallNeed;
     #[link_name="bootstrap.constant_evaluation::c_reference"]
     fn b_c_reference(args:crate::ir::dataflow::Span,host:ExpressionHost)->CReferenceNeed;
    }
    unsafe extern "C" fn generic_type_argument(arguments:*const GenericArgument,index:usize)->u32{
     u32::from(matches!(unsafe{&*arguments.add(index)},GenericArgument::Type(_)))
    }
    unsafe fn generic_type(argument:&GenericArgument)->&TypeName{
     match argument{GenericArgument::Type(ty)=>ty,_=>unsafe{std::hint::unreachable_unchecked()}}
    }
    impl Builder<'_>{
     pub(super) async fn reference_call(&mut self,name:&str,explicit:Option<&[GenericArgument]>,args:&[crate::ast::Expr],expected:Option<&Ty>,span:Span)->Result<Option<Value>>{
      let input=CallInput{name:Name::of(name),explicit:u32::from(explicit.is_some()),
       types:explicit.map_or([].as_ptr(),|types|types.as_ptr()),type_count:explicit.map_or(0,|types|types.len()),
       arg_count:args.len(),expected_result:u32::from(expected.is_some_and(|ty|ty.result))};
      let mut cursor=unsafe{b_call_start()};
      let mut facts=CallFacts{present:0,owns:0};
      let mut ty:Option<Ty>=None;let mut variant=0;
      let mut resolved=None;
      let mut arguments:Option<Vec<cooperative::Argument>>=None;let mut instance=None;
      let mut place:Option<Place>=None;let mut view:Option<Value>=None;let mut subgroup=None;
      loop{
       let need={
        let mut lookup=ReferenceLookup{world:self.world,scope:&self.scope,resolved:&mut resolved};
        let host=CallHost{context:ptr::from_mut(&mut lookup).cast(),type_argument:generic_type_argument,
         declared_type:ReferenceLookup::declared_type,function:ReferenceLookup::function};
        unsafe{b_call_step(&mut cursor,CallInput{..input},CallFacts{..facts},host)}
       };
       match need{
        CallNeed::VariantLookup=>{
         let result=unsafe{self.world.call(self.variant_constructor_type(name,explicit,expected,span)).await}?;
         facts.present=u32::from(result.is_some());
         if let Some((value,index))=result{ty=Some(value);variant=index;}
        }
        CallNeed::Owns=>{facts.owns=u32::from(unsafe{ty.as_ref().unwrap_unchecked()}.owns_resources());}
        CallNeed::CheckOwns=>{facts.owns=u32::from(unsafe{ty.take().unwrap_unchecked()}.owns_resources());}
        CallNeed::Variant=>return unsafe{self.world.call(self.variant_values(ty.take().unwrap_unchecked(),variant,args.len(),span,
         async |builder,payload|unsafe{builder.world.call(builder.reference_expr(&args[0],Some(payload))).await})).await},
        CallNeed::ResourceError=>return self.fail(span,"B224","拥有资源的记录由普通CPU应用函数组织"),
        CallNeed::ResultType=>{
         let mut name=TypeName::named("result");name.arguments=unsafe{explicit.unwrap_unchecked()}.to_vec();
         ty=Some(unsafe{self.world.call(self.expected_storage(&name,span)).await}?);variant=cursor.variant;
        }
        CallNeed::ExpectedResult=>{ty=Some(unsafe{expected.unwrap_unchecked()}.clone());variant=cursor.variant;}
        CallNeed::InvalidResultTypes=>return self.fail(span,"B269","Ok／Err需要两个明确类型实参"),
        CallNeed::MissingResultContext=>return self.fail(span,"B269","Ok／Err需要已声明的result上下文或两个明确类型实参"),
        CallNeed::FunctionFrom=>{
         let types=unsafe{explicit.unwrap_unchecked()};
         return unsafe{self.world.call(self.function_from_address(types,args.len(),span,args.first().map(|arg|arg.span).unwrap_or(span),
          async |builder|unsafe{builder.world.call(builder.reference_expr(&args[0],None)).await})).await};
        }
        CallNeed::PositionFrom=>{
         let types=unsafe{explicit.unwrap_unchecked()};
         place=unsafe{self.world.call(self.external_position_value(types,args.len(),span,args.first().map(|arg|arg.span).unwrap_or(span),
          async |builder|unsafe{builder.world.call(builder.reference_expr(&args[0],None)).await})).await}?;
         facts.present=u32::from(place.is_some());
        }
        CallNeed::ReadPosition=>return unsafe{self.world.call(self.read_place(place.as_ref().unwrap_unchecked(),span,None)).await}.map(Some),
        CallNeed::Empty=>return Ok(None),
        CallNeed::InvalidConst=>return self.fail(span,"B234","形状或const实参必须完全在编译期求值，不能包含运行期运算或副作用"),
        CallNeed::ExplicitType=>{
         let mut name=TypeName::named(name);name.arguments=unsafe{explicit.unwrap_unchecked()}.to_vec();
         ty=Some(unsafe{self.world.call(self.world.ty(&name,self.scope.source(),span,self.scope.module(),self.scope.imports())).await}?);
        }
        CallNeed::CheckType=>{ty=Some(unsafe{self.world.call(self.expected_storage(&TypeName::named(name),span)).await}?);}
        CallNeed::Arguments=>{
         let (_,declaration)=unsafe{resolved.as_ref().unwrap_unchecked()};
         arguments=unsafe{self.world.call(self.reference_call_arguments(
          cooperative::CallParameters::Declaration(declaration),args,span)).await}?;
         facts.present=u32::from(arguments.is_some());
        }
        CallNeed::Instance=>{
         let (key,_)=unsafe{resolved.take().unwrap_unchecked()};
         instance=Some(unsafe{self.world.call(self.specialized_arguments(
          key,arguments.as_ref().unwrap_unchecked(),explicit,span)).await}?);
        }
        CallNeed::Invoke=>{
         let returned=unsafe{self.world.call(self.invoke_returned(instance.take().unwrap_unchecked(),
          arguments.take().unwrap_unchecked(),span,None,None)).await}?;
         return self.ordinary_return(returned,span);
        }
        CallNeed::Ambiguous=>return self.fail(span,"B158",format!("函数名称{name}有多个可见声明，须使用模块限定名")),
        CallNeed::InvalidArgumentCount=>return self.fail(span,"B111","函数实参数量与声明不匹配"),
        CallNeed::LayoutType=>{
         let name=unsafe{generic_type(explicit.unwrap_unchecked().first().unwrap_unchecked())};
         ty=Some(unsafe{self.world.call(self.expected_storage(name,span)).await}?);
        }
        CallNeed::LayoutSize=>return self.constant_expression(Scalar::U64,Bits::from(unsafe{ty.as_ref().unwrap_unchecked()}.size)),
        CallNeed::LayoutAlign=>return self.constant_expression(Scalar::U64,Bits::from(unsafe{ty.as_ref().unwrap_unchecked()}.align)),
        CallNeed::InvalidLayoutArguments=>return self.fail(span,"B153",format!("{name}<T>()需要一个明确类型且不接收值实参")),
        CallNeed::UnknownGeneric=>return self.fail(span,"B158",format!("未知或未导出的泛型函数{name}")),
        CallNeed::CFunction=>return unsafe{self.world.call(self.c_function_from(span,async |builder|{
         let need=unsafe{b_c_reference(crate::ir::dataflow::Span::slice(args),ExpressionHost{inspect:inspect_expression})};
         match need{
          CReferenceNeed::Count=>builder.fail(span,"B153","c_function需要一个明确的C ABI函数引用"),
          CReferenceNeed::Invalid=>builder.fail(args[0].span,"B153","c_function需要C ABI函数名及具体类型／const实参"),
          need @ (CReferenceNeed::Name|CReferenceNeed::FunctionRef)=>{
           let view=expression_view(&args[0]);
           let types=matches!(need,CReferenceNeed::FunctionRef).then(||unsafe{std::slice::from_raw_parts(view.types,view.type_count)});
           unsafe{builder.world.call(callback::signature_named(builder.world,&builder.scope,view.text.text(),span,args[0].span,
            async ||Ok(types.map(std::borrow::Cow::Borrowed)))).await}
          }
         }
        })).await}.map(Some),
        CallNeed::Println=>return unsafe{self.world.call(self.println_value(args.len(),span,args.first().map(|a|a.span).unwrap_or(span),
         async |builder|unsafe{builder.world.call(builder.reference_expr(&args[0],None)).await})).await},
        CallNeed::Subgroup=>{
         subgroup=unsafe{self.world.call(self.subgroup(name,args.len(),span,
          async |builder,index|unsafe{builder.world.call(builder.reference_expr(&args[index],None)).await},|index|args[index].span)).await};
         facts.present=u32::from(subgroup.is_some());
        }
        CallNeed::SubgroupValue=>return unsafe{subgroup.take().unwrap_unchecked()},
        CallNeed::ReadView=>{
         view=unsafe{self.world.call(self.reference_expr(&args[0],None)).await}?;
         facts.present=u32::from(view.is_some());
        }
        CallNeed::UnsafeRead=>return unsafe{self.world.call(self.unsafe_read_view(view.take().unwrap_unchecked(),span,args[1].span,
         async |builder|unsafe{builder.world.call(builder.reference_expr(&args[1],None)).await})).await},
        CallNeed::InvalidReadArguments=>return self.fail(span,"B181","unsafe_read 需要 read 数据集与 u32 索引；调用者负责外部索引有效性"),
        CallNeed::FinalType=>{ty=Some(unsafe{self.world.call(self.world.ty(&TypeName::named(name),self.scope.source(),span,self.scope.module(),self.scope.imports())).await}?);}
        CallNeed::Construct=>return unsafe{self.world.call(self.record_values(ty.take().unwrap_unchecked(),args.len(),span,
         async |builder,index,expected|unsafe{builder.world.call(builder.reference_expr(&args[index],expected)).await})).await},
        CallNeed::IndexContext=>return self.fail(span,"B155","index() 只能在当前 program 的 parallel 域中使用"),
        CallNeed::OrdinalContext=>return self.fail(span,"B168","ordinal只能用于元素游标"),
        CallNeed::Builtin=>return unsafe{self.world.call(self.builtin_values(name,span,
         async |builder|unsafe{builder.world.call(builder.reference_arguments(args)).await})).await},
       }
      }
     }
    }
}

mod array {
    //! 固定投影的类型化位置、值、证明和 IR 由原类型检查器持有。
    use super::*;
    use std::{borrow::Cow, ffi::c_void};

    #[repr(C)]
    struct PlaceComponents { indices: *const usize, count: usize }

    impl PlaceComponents {
        fn new(indices: &[usize]) -> Self { Self { indices: indices.as_ptr(), count: indices.len() } }
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.operator_types::project_component_selection"]
        fn project_component_selection(components: PlaceComponents, context: *mut c_void,
            emit: unsafe extern "C" fn(*mut c_void, usize));
    }

    fn project_words<T: Copy>(words: &[T], components: &[usize]) -> Vec<T> {
        struct Projection<'a, T> { words: &'a [T], output: Vec<T> }
        unsafe extern "C" fn append<T: Copy>(context: *mut c_void, component: usize) {
            let projection = unsafe { &mut *context.cast::<Projection<'_, T>>() };
            projection.output.push(projection.words[component]);
        }
        let mut projection = Projection { words, output: Vec::with_capacity(components.len()) };
        unsafe {
            project_component_selection(PlaceComponents::new(components), std::ptr::from_mut(&mut projection).cast(), append::<T>);
        }
        projection.output
    }

    pub(super) fn project_slots(slots: &[usize], components: &[usize]) -> Vec<usize> {
        project_words(slots, components)
    }

    fn project_indexed(
        words: &[u32], locations: &[Position], initialization: &[Position], components: &[usize],
    ) -> (Vec<u32>, Vec<Position>, Vec<Position>) {
        struct Projection<'a> {
            words: &'a [u32],
            locations: &'a [Position],
            initialization: &'a [Position],
            output: (Vec<u32>, Vec<Position>, Vec<Position>),
        }
        unsafe extern "C" fn append(context: *mut c_void, component: usize) {
            let projection = unsafe { &mut *context.cast::<Projection<'_>>() };
            projection.output.0.push(projection.words[component]);
            if !projection.locations.is_empty() {
                projection.output.1.push(projection.locations[component].clone());
            }
            if !projection.initialization.is_empty() {
                projection.output.2.push(projection.initialization[component].clone());
            }
        }
        let count = components.len();
        let mut projection = Projection {
            words,
            locations,
            initialization,
            output: (
                Vec::with_capacity(count),
                Vec::with_capacity(if locations.is_empty() { 0 } else { count }),
                Vec::with_capacity(if initialization.is_empty() { 0 } else { count }),
            ),
        };
        unsafe {
            project_component_selection(PlaceComponents::new(components), std::ptr::from_mut(&mut projection).cast(), append);
        }
        projection.output
    }

    impl Value {
        pub(super) fn project_components(
            &self, ty: Ty, components: &[usize], root: Option<&[usize]>,
        ) -> (Value, Option<Vec<usize>>) {
            struct Projection<'a> {
                value: &'a Value,
                source_root: Option<&'a [usize]>,
                regs: Vec<Reg>,
                constant: Option<Vec<u64>>,
                root: Option<Vec<usize>>,
            }
            unsafe extern "C" fn append(context: *mut c_void, component: usize) {
                let projection = unsafe { &mut *context.cast::<Projection<'_>>() };
                projection.regs.push(projection.value.regs[component]);
                if let Some((source, output)) = projection.value.constant.as_ref().zip(projection.constant.as_mut()) {
                    output.push(source[component]);
                }
                if let Some((source, output)) = projection.source_root.zip(projection.root.as_mut()) {
                    output.push(source[component]);
                }
            }
            let count = components.len();
            let mut projection = Projection {
                value: self,
                source_root: root,
                regs: Vec::with_capacity(count),
                constant: self.constant.as_ref().map(|_| Vec::with_capacity(count)),
                root: root.map(|_| Vec::with_capacity(count)),
            };
            unsafe {
                project_component_selection(PlaceComponents::new(components), std::ptr::from_mut(&mut projection).cast(), append);
            }
            let value = Value { ty, regs: projection.regs, proof: self.projected_proof(components),
                uniform: self.uniform, literal: false, constant: projection.constant };
            (value, projection.root)
        }
    }

    impl Place {
        pub(super) fn read_only(self, local: LocalRead) -> Self {
            match self {
                Self::Local(ty, slots, storage) => Self::ReadOnlyLocal(ty, slots, storage, local),
                Self::Indexed { ty, initialization, locations, base, offset, words } => Self::Indexed {
                    ty, initialization, locations, base: Box::new((*base).read_only(local)), offset, words,
                },
                mut place => {
                    match &mut place {
                        Self::Reference { access, .. } | Self::ApplicationElement { access, .. } => {
                            if *access != Access::Atomic { *access = Access::Read; }
                        }
                        Self::Element { writable, .. } => *writable = false,
                        _ => {}
                    }
                    place
                }
            }
        }
        pub(super) fn immutable_local(&self) -> bool {
            matches!(self.storage(), Self::ReadOnlyLocal(.., LocalRead::Value))
        }

        pub(super) fn project(self, ty: Ty, components: &[usize]) -> Self {
            match self {
                Self::Reference {
                    address,
                    scope,
                    words,
                    access,
                    ..
                } => Self::Reference {
                    ty,
                    address,
                    scope,
                    access,
                    words: project_words(&words,components),
                },
                Self::ApplicationElement {
                    handle,
                    identity,
                    sources,
                    resource,
                    initialization,
                    index,
                    index_value,
                    index_expression,
                    parent,
                    element_layout,
                    index_range,
                    stride,
                    words,
                    access,
                    ..
                } => Self::ApplicationElement {
                    ty,
                    handle,
                    identity,
                    sources,
                    resource,
                    initialization,
                    index,
                    index_value,
                    index_expression,
                    parent,
                    element_layout,
                    index_range,
                    stride,
                    access,
                    words: project_words(&words,components),
                },
                Self::AtomicParameter(_) => Self::AtomicParameter(ty),
                Self::Local(_, slots, storage) => {
                    Self::Local(ty,project_slots(&slots,components),storage)
                }
                Self::ReadOnlyLocal(_, slots, storage, local) => {
                    Self::ReadOnlyLocal(ty,project_slots(&slots,components),storage,local)
                }
                Self::Indexed {
                    base,
                    offset,
                    words,
                    initialization,
                    locations,
                    ..
                } => {
                    let (words,locations,initialization) = project_indexed(&words,&locations,&initialization,components);
                    Self::Indexed { ty,base,offset,words,locations,initialization }
                }
                Self::Element {
                    binding,
                    index,
                    words,
                    writable,
                    ..
                } => Self::Element {
                    ty,
                    binding,
                    index,
                    words: project_words(&words,components),
                    writable,
                },
                Self::ViewElement {
                    source,
                    resource,
                    element_layout,
                    address,
                    index,
                    stride,
                    words,
                    ..
                } => Self::ViewElement {
                    ty,
                    source,
                    resource,
                    element_layout,
                    address,
                    index,
                    stride,
                    words: project_words(&words,components),
                },
                Self::TileElement {
                    tile, index, words, ..
                } => Self::TileElement {
                    ty,
                    tile,
                    index,
                    words: project_words(&words,components),
                },
            }
        }
        pub(super) fn storage(&self) -> &Place {
            if let Self::Indexed { base, .. } = self {
                base
            } else {
                self
            }
        }

        pub(super) fn indexed_parts(&self) -> (&Place, Reg, &[u32]) {
            let Self::Indexed { base, offset, words, .. } = self else { unreachable!() };
            (base, *offset, words)
        }
    }
    #[allow(dead_code)]
    enum FixedIndexBase<'a> {
        Value(&'a Value),
        Place(&'a Place),
    }

    impl FixedIndexBase<'_> {
        fn facts(&self) -> (bool, bool) {
            match self {
                Self::Value(value) => (value.ty.contains_borrows(), false),
                Self::Place(place) => (false, matches!(place.storage(), Place::ApplicationElement { .. })),
            }
        }

        fn binding(&self) -> Binding {
            match self {
                Self::Value(value) => Binding::Value((*value).clone()),
                Self::Place(place) => Binding::AtomicBorrow((*place).clone()),
            }
        }
    }

    #[repr(u32)]
    enum FixedProjectionKind { Components, Vector, Array }

    #[repr(C)]
    struct FixedIndexShape {
        width: usize,
        place: u32,
        array: u32,
        value_uniform: u32,
        index_uniform: u32,
    }

    #[repr(C)]
    struct FixedProjection {
        first: usize,
        end: usize,
        kind: FixedProjectionKind,
        valid: u32,
        uniform: u32,
    }

    #[repr(C)]
    struct FixedIndexValue { present: u32, value: u32 }

    #[repr(C)]
    struct FixedIndexHost {
        context: *mut c_void,
        in_bounds: unsafe extern "C" fn(*const c_void) -> u32,
        observe: unsafe extern "C" fn(*mut c_void),
        constant: unsafe extern "C" fn(*const c_void) -> FixedIndexValue,
    }

    struct FixedIndexCheck<'a, 'w> {
        builder: &'a mut Builder<'w>,
        index: &'a Value,
        count: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.operator_types::fixed_index_holds_base"]
        fn fixed_index_holds_base(value_borrows: u32, application_element: u32) -> u32;

        #[link_name = "bootstrap.operator_types::plan_fixed_index"]
        fn plan_fixed_index(shape: FixedIndexShape, host: FixedIndexHost) -> FixedProjection;
    }

    unsafe extern "C" fn fixed_index_bounds(context: *const c_void) -> u32 {
        let state = unsafe { &*context.cast::<FixedIndexCheck<'_, '_>>() };
        u32::from(state.builder.index_in(state.index, IndexDomain::Fixed(state.count), state.count, None))
    }

    unsafe extern "C" fn fixed_index_observe(context: *mut c_void) {
        let state = unsafe { &mut *context.cast::<FixedIndexCheck<'_, '_>>() };
        state.builder.observe_bounds(state.index);
    }

    unsafe extern "C" fn fixed_index_constant(context: *const c_void) -> FixedIndexValue {
        let state = unsafe { &*context.cast::<FixedIndexCheck<'_, '_>>() };
        match &state.index.constant {
            Some(bits) => FixedIndexValue { present: 1, value: bits[0] as u32 },
            None => FixedIndexValue { present: 0, value: 0 },
        }
    }

    #[repr(C)]
    struct FixedArrayAddress {
        element_size: u32,
        alignment: u32,
        first_word: u32,
        nested: u32,
        parent_offset: Reg,
        component_count: usize,
    }

    #[repr(C)]
    struct FixedArrayEmitter {
        context: *mut c_void,
        scale_index: unsafe extern "C" fn(*mut c_void, u32) -> Reg,
        add_offset: unsafe extern "C" fn(*mut c_void, Reg, Reg) -> Reg,
        component_offset: unsafe extern "C" fn(*mut c_void, usize) -> u32,
        append_word: unsafe extern "C" fn(*mut c_void, u32),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.operator_types::fixed_array_address"]
        fn fixed_array_address(layout: FixedArrayAddress, emitter: FixedArrayEmitter) -> Reg;
    }

    struct FixedArrayEmission<'a, 'w> {
        builder: &'a mut Builder<'w>,
        index: &'a Value,
        components: &'a [(Scalar, u32)],
        words: Vec<u32>,
    }

    unsafe extern "C" fn array_scale_index(context: *mut c_void, stride: u32) -> Reg {
        let state = unsafe { &mut *context.cast::<FixedArrayEmission<'_, '_>>() };
        let factor = state.builder.constant(Scalar::U32, Bits::from(stride));
        state.builder.lower_numeric_binary(
            "*", Ty::scalar(Scalar::U32), state.index, &factor, Scalar::U32,
            false, Some(BinaryOp::IMul), false, None, None,
        ).regs[0]
    }

    unsafe extern "C" fn array_add_offset(context: *mut c_void, parent: Reg, relative: Reg) -> Reg {
        let state = unsafe { &mut *context.cast::<FixedArrayEmission<'_, '_>>() };
        emit_index_add(state.builder, parent, relative)
    }

    unsafe extern "C" fn array_component_offset(context: *mut c_void, component: usize) -> u32 {
        let state = unsafe { &*context.cast::<FixedArrayEmission<'_, '_>>() };
        state.components[component].1
    }

    unsafe extern "C" fn array_append_word(context: *mut c_void, word: u32) {
        let state = unsafe { &mut *context.cast::<FixedArrayEmission<'_, '_>>() };
        state.words.push(word);
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.operator_types::local_vector_words"]
        fn local_vector_words(slots: *mut usize, count: usize, start: usize, words: *mut u32,
            context: *const c_void, component_word: unsafe extern "C" fn(*const c_void, usize) -> u32);

        #[link_name = "bootstrap.operator_types::join_vector_offset"]
        fn join_vector_offset(nested: u32, parent: Reg, relative: Reg, context: *mut c_void,
            add: unsafe extern "C" fn(*mut c_void, Reg, Reg) -> Reg) -> Reg;
    }

    unsafe extern "C" fn local_component_word(context: *const c_void, component: usize) -> u32 {
        unsafe { (&*context.cast::<Ty>()).components[component].1 }
    }

    fn emit_index_add(builder: &mut Builder<'_>, base: Reg, relative: Reg) -> Reg {
        let dst = builder.reg(Scalar::U32);
        builder.emit(InstKind::Binary { dst, op: BinaryOp::IAdd, a: base, b: relative });
        dst
    }

    unsafe extern "C" fn indexed_add(context: *mut c_void, base: Reg, relative: Reg) -> Reg {
        emit_index_add(unsafe { &mut *context.cast::<Builder<'_>>() }, base, relative)
    }

    #[repr(C)]
    struct ComponentChoice { key: u32, registers: [Reg; 2] }

    #[repr(C)]
    struct SelectedComponents { registers: [Reg; 2] }

    #[repr(C)]
    struct ComponentEmitter {
        context: *mut c_void,
        choice: unsafe extern "C" fn(*mut c_void, usize) -> ComponentChoice,
        equal: unsafe extern "C" fn(*mut c_void, Reg, u32) -> Reg,
        select: unsafe extern "C" fn(*mut c_void, Reg, Reg, Reg) -> Reg,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.operator_types::select_indexed_components"]
        fn select_indexed_components(index: Reg, count: usize, paired: u32, emitter: ComponentEmitter) -> SelectedComponents;
    }

    enum ComponentChoices<'a> {
        Values(Scalar, &'a [Reg]),
        Offsets(&'a [u32]),
        Addresses(&'a [u32], &'a BTreeMap<u32, [Reg; 2]>),
    }

    struct ComponentSelection<'a, 'w> {
        builder: &'a mut Builder<'w>,
        choices: ComponentChoices<'a>,
        scalar: Scalar,
    }

    impl ComponentChoices<'_> {
        fn select(self, builder: &mut Builder<'_>, index: Reg) -> [Reg; 2] {
            let (scalar, count, paired) = match self {
                Self::Values(scalar, values) => (scalar, values.len(), 0),
                Self::Offsets(words) => (Scalar::U32, words.len(), 0),
                Self::Addresses(words, _) => (Scalar::U32, words.len(), 1),
            };
            let mut state = ComponentSelection { builder, choices: self, scalar };
            unsafe { select_indexed_components(index, count, paired, state.emitter()) }.registers
        }
    }

    impl ComponentSelection<'_, '_> {
        fn emitter(&mut self) -> ComponentEmitter {
            ComponentEmitter {
                context: std::ptr::from_mut(self).cast(),
                choice: component_choice, equal: component_equal, select: component_select,
            }
        }
    }

    unsafe extern "C" fn component_choice(context: *mut c_void, ordinal: usize) -> ComponentChoice {
        let state = unsafe { &mut *context.cast::<ComponentSelection<'_, '_>>() };
        match state.choices {
            ComponentChoices::Values(_, values) => ComponentChoice { key: ordinal as u32, registers: [values[ordinal], 0] },
            ComponentChoices::Offsets(words) => {
                let word = state.builder.constant(Scalar::U32, Bits::from(words[ordinal])).regs[0];
                ComponentChoice { key: ordinal as u32, registers: [word, 0] }
            }
            ComponentChoices::Addresses(words, addresses) => {
                let key = words[ordinal];
                ComponentChoice { key, registers: addresses[&key] }
            }
        }
    }

    unsafe extern "C" fn component_equal(context: *mut c_void, index: Reg, key: u32) -> Reg {
        let state = unsafe { &mut *context.cast::<ComponentSelection<'_, '_>>() };
        let b = &mut *state.builder;
        let number = b.constant(Scalar::U32, Bits::from(key)).regs[0];
        let dst = b.reg(Scalar::Bool);
        b.emit(InstKind::Binary {
            dst, op: BinaryOp::Compare(ir::Comparison::Equal), a: index, b: number,
        });
        dst
    }

    unsafe extern "C" fn component_select(context: *mut c_void, condition: Reg, a: Reg, b: Reg) -> Reg {
        let state = unsafe { &mut *context.cast::<ComponentSelection<'_, '_>>() };
        let dst = state.builder.reg(state.scalar);
        state.builder.emit(InstKind::Select { dst, condition, a, b });
        dst
    }


    #[allow(dead_code)]
    #[repr(u32)]
    enum InputValueKind { End, Other, Value, Array }

    #[allow(dead_code)]
    #[repr(u32)]
    enum InputStorage { Parameter, ArrayParameter }

    struct InputStorageSelection<'a> {
        bindings: std::collections::btree_map::Iter<'a, String, Binding>,
        uses: &'a BindingUses,
        name: &'a str,
        selected: Vec<(String, InputStorage)>,
    }

    struct LocalValueStorage<'a, 'w> {
        builder: &'a mut Builder<'w>,
        place: &'a Place,
        source_site: Option<Arc<SourceSite>>,
        generated_origin: Option<Arc<GeneratedOrigin>>,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.function_inputs::select_input_storage"]
        fn select_input_storage(context: *mut c_void,
            next: unsafe extern "C" fn(*mut c_void) -> InputValueKind,
            needs_place: unsafe extern "C" fn(*const c_void) -> bool,
            select: unsafe extern "C" fn(*mut c_void, InputStorage));

        #[link_name = "bootstrap.function_inputs::materialize_local_value"]
        fn emit_local_value(first_slot: usize, slots: usize, registers: *const Reg, register_count: usize,
            context: *mut c_void, store: unsafe extern "C" fn(*mut c_void, usize, Reg),
            initialize: unsafe extern "C" fn(*mut c_void));
    }

    unsafe extern "C" fn input_value_kind(context: *mut c_void) -> InputValueKind {
        let selection = unsafe { &mut *context.cast::<InputStorageSelection<'_>>() };
        let Some((name, binding)) = selection.bindings.next() else {
            return InputValueKind::End;
        };
        selection.name = name;
        match binding {
            Binding::Value(value) if value.ty.contains_arrays() => InputValueKind::Array,
            Binding::Value(_) => InputValueKind::Value,
            _ => InputValueKind::Other,
        }
    }

    unsafe extern "C" fn input_value_needs_place(context: *const c_void) -> bool {
        let selection = unsafe { &*context.cast::<InputStorageSelection<'_>>() };
        selection.uses.needs_place(selection.name)
    }

    unsafe extern "C" fn select_input_value(context: *mut c_void, kind: InputStorage) {
        let selection = unsafe { &mut *context.cast::<InputStorageSelection<'_>>() };
        selection.selected.push((selection.name.to_owned(), kind));
    }

    unsafe extern "C" fn store_local_value(context: *mut c_void, slot: usize, register: Reg) {
        let state = unsafe { &mut *context.cast::<LocalValueStorage<'_, '_>>() };
        state.builder.code.push(Inst {
            source_site: state.source_site.clone(),
            generated_origin: state.generated_origin.clone(),
            ..Inst::new(InstKind::StoreLocal(slot, register))
        });
    }

    unsafe extern "C" fn initialize_local_value(context: *mut c_void) {
        let state = unsafe { &mut *context.cast::<LocalValueStorage<'_, '_>>() };
        state.builder.initialize(state.place);
    }


    #[repr(C)]
    struct IndexedReference { registers: [Reg; 2], zero: Reg }

    #[repr(C)]
    struct IndexedReferenceEmitter {
        components: ComponentEmitter,
        constant_word: unsafe extern "C" fn(*mut c_void, u32) -> Reg,
        add: unsafe extern "C" fn(*mut c_void, Reg, Reg) -> Reg,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.operator_types::select_indexed_reference"]
        fn select_indexed_reference(index: Reg, byte: u32, count: usize,
            emitter: IndexedReferenceEmitter) -> IndexedReference;

        #[link_name = "bootstrap.operator_types::indexed_local_byte"]
        fn local_byte(first_slot: usize, storage_start: usize, byte: u32,
            layout: *const c_void, component_word: unsafe extern "C" fn(*const c_void, usize) -> u32) -> u32;
    }

    unsafe extern "C" fn indexed_reference_add(context: *mut c_void, base: Reg, relative: Reg) -> Reg {
        let state = unsafe { &mut *context.cast::<ComponentSelection<'_, '_>>() };
        emit_index_add(state.builder, base, relative)
    }

    unsafe extern "C" fn indexed_reference_constant(context: *mut c_void, word: u32) -> Reg {
        let state = unsafe { &mut *context.cast::<ComponentSelection<'_, '_>>() };
        state.builder.constant(Scalar::U32, Bits::from(word)).regs[0]
    }

    pub(super) fn indexed_local_byte(base: &Place, locals: &BTreeMap<usize, Ty>, byte: u32) -> u32 {
        let (Place::Local(_, slots, storage) | Place::ReadOnlyLocal(_, slots, storage, _)) = base else { unreachable!() };
        unsafe { local_byte(slots[0], storage.start, byte, std::ptr::from_ref(&locals[&storage.end]).cast(), local_component_word) }
    }

    impl Builder<'_> {
        pub(super) fn local_slots(&mut self, ty: &Ty) -> (Vec<usize>, std::ops::Range<usize>) {
            let base = self.locals.last_key_value().map_or(0, |(end, _)| *end);
            let end = base + ty.components.len();
            if end != base { self.locals.insert(end, ty.clone()); }
            ((base..end).collect(), base..end)
        }
        pub(super) fn materialize_input_bindings(&mut self) {
            let mut selection = InputStorageSelection {
                bindings: self.env.iter(),
                uses: &self.binding_uses,
                name: "",
                selected: Vec::new(),
            };
            unsafe {
                select_input_storage(std::ptr::from_mut(&mut selection).cast(),
                    input_value_kind, input_value_needs_place, select_input_value);
            }
            for (name, kind) in selection.selected {
                let Some(Binding::Value(value)) = self.env.remove(&name) else { unreachable!() };
                let site = match &self.scope {
                    LexicalScope::Parallel { site, .. } => site.clone(),
                    _ => match self.scope.function().map(|instance| &instance.definition.syntax_origin) {
                        Some(crate::frontend::DefinitionSyntax::Source) => self.scope.parameters()
                            .find(|parameter| parameter.name() == name)
                            .and_then(|parameter| self.source_at(parameter.span(), SourceSyntax::Parameter)),
                        Some(crate::frontend::DefinitionSyntax::CompiledInterface) | None => None,
                    },
                };
                let (site, origin) = match kind {
                    InputStorage::Parameter => (site, None),
                    InputStorage::ArrayParameter => (None, Some(Arc::new(GeneratedOrigin {
                        reason: GenerationReason::ArrayParameterStore,
                        trigger: site.map(GenerationAnchor::Syntax),
                    }))),
                };
                let mut owner = self.materialize_local_value(value, site, origin);
                owner.place = owner.place.read_only(LocalRead::Value);
                self.env.insert(name, Binding::Owned(owner));
            }
        }

        pub(super) fn materialize_array(&mut self, value: Value, generated_origin: Option<Arc<GeneratedOrigin>>) -> OwnedBinding {
            let source_site = if generated_origin.is_none() { self.source_site.clone() } else { None };
            self.materialize_local_value(value, source_site, generated_origin)
        }

        fn materialize_local_value(&mut self, value: Value, source_site: Option<Arc<SourceSite>>,
            generated_origin: Option<Arc<GeneratedOrigin>>) -> OwnedBinding {
            let proof = bounds::Proof::capture(&value);
            let uniform = value.uniform;
            let (slots, storage) = self.local_slots(&value.ty);
            let (first_slot, count) = (storage.start, slots.len());
            let place = Place::Local(value.ty, slots, storage);
            let mut state = LocalValueStorage { builder: self, place: &place, source_site, generated_origin };
            unsafe {
                emit_local_value(first_slot, count, value.regs.as_ptr(), value.regs.len(),
                    std::ptr::from_mut(&mut state).cast(), store_local_value, initialize_local_value);
            }
            OwnedBinding { place, proof, uniform, initialization: None }
        }
        async fn evaluate_fixed_index(&mut self, base: FixedIndexBase<'_>,
            evaluate: impl std::ops::AsyncFnOnce(&mut Self) -> Result<Option<Value>>) -> Result<Option<Value>> {
            let (value_borrows, application_element) = base.facts();
            let hold = unsafe { fixed_index_holds_base(u32::from(value_borrows), u32::from(application_element)) };
            let held = (hold != 0).then(|| self.hold_binding(base.binding()));
            let result = evaluate(self).await;
            if let Some(held) = held { self.env.remove(&held); }
            result
        }

        pub(super) async fn array_place(&mut self, place: Place, expr: &Expr) -> Result<Option<Place>> {
            unsafe { self.world.call(self.array_place_at(place, expr.span(),
                async |builder| unsafe { builder.world.call(builder.expr(expr)).await })).await }
        }

        pub(super) async fn array_place_at(&mut self, place: Place, span: Span,
            evaluate: impl std::ops::AsyncFnOnce(&mut Self) -> Result<Option<Value>>) -> Result<Option<Place>> {
            let index = unsafe { self.world.call(self.evaluate_fixed_index(FixedIndexBase::Place(&place), evaluate)).await }?;
            index.map(|index| self.array_index(place, index, span)).transpose()
        }

        pub(super) async fn array_value_index(&mut self,value:Value,expr:&Expr)->Result<Option<Value>> {
            unsafe { self.world.call(self.array_value_at(value,expr.span(),async |builder|unsafe { builder.world.call(builder.expr(expr)).await })).await }
        }
        pub(super) async fn array_value_at(&mut self,value:Value,span:Span,index:impl std::ops::AsyncFnOnce(&mut Self)->Result<Option<Value>>)->Result<Option<Value>> {
            let selected = unsafe { self.world.call(self.evaluate_fixed_index(FixedIndexBase::Value(&value), index)).await }?;
            let Some(index) = selected else { return Ok(None); };
            let (ty, count, projection) = self.prepare_fixed_index(FixedIndexBase::Value(&value), &index, span)?;
            match projection.kind {
                FixedProjectionKind::Components => {
                    let components: Vec<_> = (projection.first..projection.end).collect();
                    let (mut projected,_) = value.project_components(ty,&components,None);
                    projected.uniform = projection.uniform != 0;
                    Ok(Some(projected))
                }
                FixedProjectionKind::Vector => {
                    let proof = bounds::Proof::capture(&value);
                    let [reg, _] = ComponentChoices::Values(ty.components[0].0, &value.regs)
                        .select(self, index.regs[0]);
                    let selected = ownership::ApplicationIndex::of(&index);
                    let proof = self.array_value_proof(&proof, &value.ty, &ty, count, selected, &[reg]);
                    let constant = proof.known_value(&ty);
                    let uniform = projection.uniform != 0;
                    Ok(Some(Value { ty, regs: vec![reg], proof, uniform, constant, literal: false }))
                }
                FixedProjectionKind::Array => {
                    let array = value.ty.clone();
                    let selected = ownership::ApplicationIndex::of(&index);
                    let OwnedBinding { place, proof, .. } = self.materialize_array(value, None);
                    self.observe_bounds(&index);
                    let place = self.lower_array_storage(place, &index, ty);
                    let mut result = unsafe { self.world.call(self.read_place(&place, span, None)).await }?;
                    result.proof = self.array_value_proof(&proof, &array, &result.ty, count, selected, &result.regs);
                    result.uniform = projection.uniform != 0;
                    result.constant = result.proof.known_value(&result.ty);
                    Ok(Some(result))
                }
            }
        }

        fn prepare_fixed_index(&mut self, base: FixedIndexBase<'_>, index: &Value, span: Span) -> Result<(Ty, u32, FixedProjection)> {
            let (ty, place, uniform) = match base {
                FixedIndexBase::Value(value) => (&value.ty, false, value.uniform),
                FixedIndexBase::Place(place) => (place.ty(), true, false),
            };
            let (element, count) = ty.indexed_element().unwrap();
            let shape = FixedIndexShape {
                width: element.components.len(), place: u32::from(place), array: u32::from(ty.array.is_some()),
                value_uniform: u32::from(uniform), index_uniform: u32::from(index.uniform),
            };
            self.require_same(&Ty::scalar(Scalar::U32), &index.ty, span)?;
            let mut state = FixedIndexCheck { builder: self, index, count };
            let host = FixedIndexHost {
                context: std::ptr::from_mut(&mut state).cast(),
                in_bounds: fixed_index_bounds, observe: fixed_index_observe, constant: fixed_index_constant,
            };
            let diagnostic = if place {
                "固定值下标有效性无法静态证明；使用常量下标、有界循环或实际长度条件"
            } else {
                "固定值下标有效性无法静态证明"
            };
            let projection = unsafe { plan_fixed_index(shape, host) };
            if projection.valid != 0 { Ok((element, count, projection)) } else { self.fail(span, "B137", diagnostic) }
        }

        pub(super) fn array_index(&mut self, place: Place, index: Value, span: Span) -> Result<Place> {
            let (element, _, projection) = self.prepare_fixed_index(FixedIndexBase::Place(&place), &index, span)?;
            match projection.kind {
                FixedProjectionKind::Components => {
                    let components: Vec<_> = (projection.first..projection.end).collect();
                    Ok(place.project(element, &components))
                }
                FixedProjectionKind::Vector => Ok(self.vector_index(place, index, element)),
                FixedProjectionKind::Array => Ok(self.lower_array_storage(place, &index, element)),
            }
        }

        fn lower_array_storage(&mut self, place: Place, index: &Value, element: Ty) -> Place {
            if element.components.is_empty() {
                return place.project(element, &[]);
            }
            let component_count = element.components.len();
            let initialization = self.indexed_positions(&place, index, component_count);
            let locations = Position::index(place.data_positions(), ownership::ApplicationIndex::of(index), component_count);
            let (base, parent, first_word) = match place {
                Place::Indexed { base, offset, words, .. } => (base, Some(offset), words[0]),
                base => {
                    let first = match &base {
                        Place::Reference { words, .. }
                        | Place::Element { words, .. }
                        | Place::ApplicationElement { words, .. }
                        | Place::ViewElement { words, .. }
                        | Place::TileElement { words, .. } => words[0],
                        _ => 0,
                    };
                    (Box::new(base), None, first)
                }
            };
            let layout = FixedArrayAddress {
                element_size: element.size,
                alignment: element.align,
                first_word,
                nested: u32::from(parent.is_some()),
                parent_offset: parent.unwrap_or(0),
                component_count,
            };
            let mut state = FixedArrayEmission {
                builder: self, index, components: &element.components,
                words: Vec::with_capacity(component_count),
            };
            let emitter = FixedArrayEmitter {
                context: std::ptr::from_mut(&mut state).cast(),
                scale_index: array_scale_index,
                add_offset: array_add_offset,
                component_offset: array_component_offset,
                append_word: array_append_word,
            };
            let offset = unsafe { fixed_array_address(layout, emitter) };
            let words = state.words;
            Place::Indexed {
                ty: element,
                initialization,
                locations,
                base,
                offset,
                words,
            }
        }
        fn vector_index(&mut self, mut place: Place, index: Value, ty: Ty) -> Place {
            let initialization = self.indexed_positions(&place, &index, 1);
            let locations = Position::index(place.data_positions(), ownership::ApplicationIndex::of(&index), 1);
            let [relative, _] = {
                let offsets: Cow<'_, [u32]> = match &mut place {
                    Place::Local(_, slots, storage) | Place::ReadOnlyLocal(_, slots, storage, _) => {
                        let layout = &self.locals[&storage.end];
                        let count = slots.len();
                        let mut offsets = Vec::with_capacity(count);
                        // The B pass fills each logical word and reorders the original physical slots.
                        unsafe {
                            local_vector_words(slots.as_mut_ptr(), count, storage.start, offsets.as_mut_ptr(),
                                std::ptr::from_ref(layout).cast(), local_component_word);
                            offsets.set_len(count);
                        }
                        Cow::Owned(offsets)
                    }
                    Place::Reference { words, .. } | Place::ApplicationElement { words, .. }
                    | Place::Element { words, .. } | Place::ViewElement { words, .. }
                    | Place::TileElement { words, .. } | Place::Indexed { words, .. } => Cow::Borrowed(words),
                    Place::AtomicParameter(ty) => Cow::Owned(ty.components.iter().map(|(_, offset)| *offset).collect()),
                };
                ComponentChoices::Offsets(&offsets).select(self, index.regs[0])
            };
            let (base, parent) = match place {
                Place::Indexed { base, offset, .. } => (base, Some(offset)),
                base => (Box::new(base), None),
            };
            let offset = unsafe {
                join_vector_offset(u32::from(parent.is_some()), parent.unwrap_or(0), relative,
                    std::ptr::from_mut(self).cast(), indexed_add)
            };
            Place::Indexed { ty, initialization, locations, base, offset, words: vec![0] }
        }
        pub(super) fn array_memory(&mut self, base: &Place, offset: Reg, word: u32, scalar: Scalar, write: bool, span: Span) -> Result<(IndexedSource, Reg, u32)> {
            let source = match base {
                Place::Element { binding, index, .. } => IndexedSource::Data { binding: *binding, index: *index },
                Place::TileElement { tile, index, .. } => IndexedSource::Tile { tile: *tile, index: *index },
                Place::ViewElement { address, index, stride, .. } => {
                    IndexedSource::View { address: *address, index: *index, stride: *stride }
                }
                Place::ApplicationElement { handle, identity, index, stride, .. } => {
                    let (address, index, stride) = self.application_memory(
                        *handle, *identity, *index, *stride, write, Some(offset), [(scalar, word)], span,
                    )?;
                    IndexedSource::View { address, index, stride: ElementStride::Constant(u64::from(stride)) }
                }
                Place::Reference { address, words, .. } => match address {
                    ReferenceAddress::Contiguous(address) => IndexedSource::View {
                        address: *address, index: self.constant(Scalar::U32, 0).regs[0],
                        stride: ElementStride::Constant(0),
                    },
                    ReferenceAddress::External { address, .. } => IndexedSource::Pointer {
                        address: *address, index: self.constant(Scalar::U32, 0).regs[0], stride: 0, aliases: Vec::new(),
                    },
                    ReferenceAddress::Borrowed { address, borrow, .. } => IndexedSource::Pointer {
                        address: *address, index: self.constant(Scalar::U32, 0).regs[0], stride: 0, aliases: borrow.aliases(&|_| true),
                    },
                    ReferenceAddress::Components(addresses) => {
                        let mut state = ComponentSelection { builder: self,
                            choices: ComponentChoices::Addresses(words, addresses), scalar: Scalar::U32 };
                        let emitter = IndexedReferenceEmitter { components: state.emitter(),
                            constant_word: indexed_reference_constant, add: indexed_reference_add };
                        let selected = unsafe { select_indexed_reference(offset, word, words.len(), emitter) };
                        return Ok((IndexedSource::View { address: selected.registers,
                            index: selected.zero, stride: ElementStride::Constant(0) }, selected.zero, 0));
                    }
                },
                _ => unreachable!(),
            };
            Ok((source, offset, word))
        }

        pub(super) fn indexed_local_word(&self, base: &Place, word: u32) -> (std::ops::Range<usize>, u32) {
            let (Place::Local(_, _, storage) | Place::ReadOnlyLocal(_, _, storage, _)) = base else { unreachable!() };
            (storage.clone(), indexed_local_byte(base, &self.locals, word))
        }
    }
}

mod owned_records {
    //! 记录的字段投影保持原局部槽、Frame 数据和每个资源叶的唯一拥有关系。
    use super::*;
    use application::Ownership;
    use owned_values::{OwnedValue,OwnedValuePayload,ReadName as MemberName,read_field as member_field,read_field_name as member_field_name};
    use returns::Returned;
    mod projection {
        use super::*;
        use crate::check::owned_values::{self, InitialWrite, LoopTarget};
        use std::{ffi::c_void,ptr};
        type Address=*const c_void;
        #[derive(Clone,Copy)]
        #[repr(C)]pub(in crate::check) struct SyntaxSource{nodes:Address,source:Address,stored:Address,expression:crate::syntax::wire::ExprRef}
        #[derive(Clone,Copy)]
        #[repr(C)]pub(in crate::check) struct Bytes{data:*const u8,count:u64}
        impl Bytes{pub(in crate::check) unsafe fn text<'a>(self)->&'a str{unsafe{std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.data,self.count as usize))}}}

        #[repr(u32)]
        #[allow(dead_code)] // Produced by the B syntax query.
        enum PlaceRootKind { Other, Named, Address, Temporary }

        #[repr(C)]
        struct RawPlaceRoot { name: Bytes, kind: PlaceRootKind }

        #[derive(Clone, Copy)]
        pub(in crate::check) enum PlaceRoot<'a> {
            Other,
            Name(&'a str),
            Address,
            Temporary,
        }

        impl<'a> PlaceRoot<'a> {
            pub(in crate::check) fn name(self) -> Option<&'a str> {
                match self { Self::Name(name) => Some(name), _ => None }
            }

            pub(in crate::check) fn is_address(self) -> bool { matches!(self, Self::Address) }
        }

        #[derive(Clone,Copy)]
        #[repr(C)]struct TypeInfo{array:Address,length:u64,fields:u64,components:u64,cleanup:bool}
        #[derive(Clone,Copy)]
        #[repr(C)]struct Field{name:Bytes,offset:u32,ty:Address}
        #[derive(Clone,Copy)]
        #[repr(C)]struct Part{offset:u32,ty:Address}
        #[derive(Clone,Copy,Default)]
        #[repr(C)]struct KnownIndex{present:u32,value:u32}
        #[derive(Clone,Copy)]
        #[repr(C)]struct Projection{ty:Address,root:crate::syntax::wire::Text,offset:u32}
        #[derive(Clone,Copy)]
        #[repr(C)]struct Host{
         root:unsafe extern "C" fn(Address,Bytes)->Address,
         index:unsafe extern "C" fn(Address,Bytes)->KnownIndex,
         ty:unsafe extern "C" fn(Address)->TypeInfo,
         owns:unsafe extern "C" fn(Address)->bool,
         field:unsafe extern "C" fn(Address,u64)->Field,
         element:unsafe extern "C" fn(Address,u64)->Part,
         selected_field:unsafe extern "C" fn(Address,Bytes)->Address,
         word:unsafe extern "C" fn(Address,u64)->u32,
         push:unsafe extern "C" fn(*mut c_void,u64),
        }
        unsafe extern "C"{
         #[link_name="bootstrap.ownership_projection::owned"]
         fn b_owned(source:SyntaxSource,env:Address,path:*mut c_void,host:Host)->Projection;
         #[link_name="bootstrap.ownership_projection::owned_type"]
         fn b_type(source:SyntaxSource,env:Address,extraction:bool,host:Host)->OwnedType;
         #[link_name="bootstrap.ownership_projection::initial_loop_projection"]
         fn b_loop_projection(source: SyntaxSource, context: *mut c_void, shape: bool, host: Host) -> InitialPlace;
         #[link_name="bootstrap.ownership_projection::place_root"]
         fn b_place_root(source: SyntaxSource) -> RawPlaceRoot;
         #[link_name="bootstrap.ownership_projection::field_layout"]
         fn b_field_layout(root: Address, fields: *const usize, count: u64, host: Host) -> Part;
         #[link_name="bootstrap.ownership_projection::components"]
         fn b_components(root:Address,selected:Address,offset:u32,output:*mut c_void,host:Host);
         #[link_name="bootstrap.ownership_projection::path_components"]
         fn b_path_components(root:Address,fields:*const usize,count:u64,output:*mut c_void,host:Host);
         #[link_name="bootstrap.ownership_projection::static_function"]
         fn b_static_function(source:SyntaxSource)->Bytes;
        }
        fn address<T>(value:&T)->Address{ptr::from_ref(value).cast()}
        pub(in crate::check) fn source(expr:&Expr)->SyntaxSource{
         let node=expr.signature_node();
         SyntaxSource{nodes:node.storage.nodes.cast_const(),source:node.storage.source.cast_const(),
          stored:node.storage.text.cast_const(),expression:crate::syntax::wire::ExprRef{offset:node.offset}}
        }
        unsafe extern "C" fn root(env:Address,name:Bytes)->Address{
         match unsafe{&*env.cast::<BTreeMap<String,Binding>>()}.get(unsafe{name.text()}){
          Some(Binding::OwnedValue(value))=>address(&value.value.ty),_=>ptr::null(),
         }
        }
        unsafe extern "C" fn known_index(env:Address,name:Bytes)->KnownIndex{
         let known=match unsafe{&*env.cast::<BTreeMap<String,Binding>>()}.get(unsafe{name.text()}){
          Some(Binding::Value(value))if value.ty==Ty::scalar(Scalar::U32)=>value.constant.as_ref().and_then(|v|v.first().copied()).map(|v|v as u32),
          Some(Binding::Owned(value))if value.place.ty()==&Ty::scalar(Scalar::U32)=>value.proof.known_value(value.place.ty()).and_then(|v|v.first().copied()).map(|v|v as u32),
          _=>None,
         };
         known.map_or_else(KnownIndex::default,|value|KnownIndex{present:1,value})
        }
        unsafe extern "C" fn type_info(value:Address)->TypeInfo{
         let ty=unsafe{&*value.cast::<Ty>()};
         TypeInfo{array:ty.array.as_deref().map_or(ptr::null(),address),length:if ty.array.is_some(){ty.aggregate_len()as u64}else{0},
          fields:ty.fields.len()as u64,components:ty.components.len()as u64,cleanup:ty.cleanup.is_some()}
        }
        unsafe extern "C" fn owns(value:Address)->bool{
            unsafe{&*value.cast::<Ty>()}.owns_resources()
        }
        unsafe extern "C" fn field(value:Address,index:u64)->Field{
         let(name,offset,ty)=&unsafe{&*value.cast::<Ty>()}.fields[index as usize];
         Field{name:Bytes{data:name.as_ptr(),count:name.len()as u64},offset:*offset,ty:address(ty.as_ref())}
        }
        unsafe extern "C" fn element(value:Address,index:u64)->Part{
         let(offset,ty)=unsafe{&*value.cast::<Ty>()}.aggregate_part(index as usize);
         Part{offset,ty:address(ty)}
        }
        unsafe extern "C" fn selected_field(value:Address,name:Bytes)->Address{
         unsafe{&*value.cast::<Ty>()}.field(unsafe{name.text()}).map_or(ptr::null(),|(_,ty)|address(ty))
        }
        unsafe extern "C" fn word(value:Address,index:u64)->u32{unsafe{&*value.cast::<Ty>()}.components[index as usize].1}
        unsafe extern "C" fn push(output:*mut c_void,value:u64){unsafe{&mut *output.cast::<Vec<usize>>()}.push(value as usize);}
        const HOST:Host=Host{root,index:known_index,ty:type_info,owns,field,element,selected_field,word,push};
        pub(super) fn owned<'a>(builder:&'a Builder<'_>,expr:&Expr)->Option<(OwnedProjection,&'a Ty)>{
         let mut path=Vec::new();
         let result=unsafe{b_owned(source(expr),address(&builder.env),ptr::from_mut(&mut path).cast(),HOST)};
         // Every returned Ty is a borrow from this unchanged env and its actual fields.
         let ty=unsafe{result.ty.cast::<Ty>().as_ref()}?;
         let root=expr.source_view().text(result.root).to_owned();
         Some((OwnedProjection{root,path,offset:result.offset},ty))
        }
        #[repr(C)]
        struct OwnedType { ty: Address, requires_extraction: bool }

        pub(super) fn ty<'a>(builder:&'a Builder<'_>,expr:&Expr)->Option<&'a Ty>{
            let selection=unsafe{b_type(source(expr),address(&builder.env),false,HOST)};
            unsafe{selection.ty.cast::<Ty>().as_ref()}
        }

        pub(in crate::check) fn requires_extraction(builder:&Builder<'_>,expr:&Expr)->bool{
            unsafe{b_type(source(expr),address(&builder.env),true,HOST)}.requires_extraction
        }

        pub(super) fn static_function(expr:&Expr)->Option<&str>{
            let name=unsafe{b_static_function(source(expr))};
            (!name.data.is_null()).then(||unsafe{name.text()})
        }

        #[repr(u32)]
        #[allow(dead_code)] // Produced by bootstrap.ownership_projection.
        enum InitialPlace { Ready, Root, Child, RootShape }

        struct LoopProjection<'a> {
            bindings: &'a BTreeMap<String, Binding>,
            root: Option<&'a Binding>,
            selected: Option<LoopTarget<'a>>,
        }

        unsafe extern "C" fn loop_root(context: Address, name: Bytes) -> Address {
            let probe = unsafe { &mut *context.cast_mut().cast::<LoopProjection<'_>>() };
            probe.root = probe.bindings.get(unsafe { name.text() });
            match probe.root {
                Some(Binding::OwnedValue(owner)) => {
                    probe.selected = Some(LoopTarget::Aggregate(owner));
                    address(&owner.value.ty)
                }
                _ => ptr::null(),
            }
        }

        unsafe extern "C" fn loop_index(context: Address, name: Bytes) -> KnownIndex {
            let probe = unsafe { &*context.cast::<LoopProjection<'_>>() };
            unsafe { known_index(address(probe.bindings), name) }
        }

        unsafe extern "C" fn loop_payload(context: *mut c_void, index: u64) {
            let probe = unsafe { &mut *context.cast::<LoopProjection<'_>>() };
            let owner = match probe.selected.take() {
                Some(LoopTarget::Aggregate(owner)) => Some(owner),
                Some(LoopTarget::Projected(Returned::OwnedValue(owner))) => Some(owner.as_ref()),
                _ => None,
            };
            // A known prefix may still select an ordinary field or precede a dynamic index.
            probe.selected = owner.and_then(|owner| owner.payloads.get(index as usize))
                .and_then(Option::as_deref).map(LoopTarget::Projected);
        }

        const LOOP_HOST: Host = Host { root: loop_root, index: loop_index, push: loop_payload, ..HOST };

        pub(in crate::check) fn initial_loop_write(builder: &Builder<'_>, expr: &Expr, shape: bool) -> InitialWrite {
            let mut probe = LoopProjection { bindings: &builder.env, root: None, selected: None };
            let selection = unsafe { b_loop_projection(source(expr), ptr::from_mut(&mut probe).cast(), shape, LOOP_HOST) };
            match selection {
                InitialPlace::Ready => InitialWrite::Ready,
                InitialPlace::Child => owned_values::initial_write(builder, probe.selected.unwrap(), shape),
                InitialPlace::Root | InitialPlace::RootShape => {
                    let root = match probe.root {
                        Some(Binding::OwnedValue(owner)) => LoopTarget::Aggregate(owner),
                        Some(Binding::ApplicationData(data)) => LoopTarget::Dataset(data),
                        _ => return InitialWrite::Ready,
                    };
                    if matches!(selection, InitialPlace::Root) {
                        owned_values::initial_write(builder, root, shape)
                    } else if owned_values::initial_root_incomplete(root) {
                        InitialWrite::IncompleteShape
                    } else {
                        InitialWrite::Ready
                    }
                }
            }
        }

        pub(in crate::check) fn place_root(expr: &Expr) -> PlaceRoot<'_> {
            let root = unsafe { b_place_root(source(expr)) };
            match root.kind {
                PlaceRootKind::Other => PlaceRoot::Other,
                // The name borrows the sealed syntax held by expr.
                PlaceRootKind::Named => PlaceRoot::Name(unsafe { root.name.text() }),
                PlaceRootKind::Address => PlaceRoot::Address,
                PlaceRootKind::Temporary => PlaceRoot::Temporary,
            }
        }

        pub(in crate::check) fn root_name(expr: &Expr) -> Option<&str> { place_root(expr).name() }
        pub(in crate::check) fn field_layout<'a>(root: &'a Ty, fields: &[usize]) -> (u32, &'a Ty) {
            let selected = unsafe { b_field_layout(address(root), fields.as_ptr(), fields.len() as u64, HOST) };
            // The checked field path selects a Ty borrowed from the original layout.
            (selected.offset, unsafe { &*selected.ty.cast::<Ty>() })
        }
        pub(in crate::check) fn components(root:&Ty,selected:&Ty,offset:u32)->Vec<usize>{
         let mut output=Vec::new();unsafe{b_components(address(root),address(selected),offset,ptr::from_mut(&mut output).cast(),HOST)};output
        }
        pub(in crate::check) fn path_components(root:&Ty,fields:&[usize])->Vec<usize>{
            let mut result=Vec::new();
            unsafe{b_path_components(address(root),fields.as_ptr(),fields.len()as u64,ptr::from_mut(&mut result).cast(),HOST);}
            result
        }
    }
    pub(super) use projection::{Bytes as ProjectionBytes, SyntaxSource as ProjectionSource, source as projection_source};
    pub(super) use projection::{requires_extraction, PlaceRoot, components as field_components, field_layout, initial_loop_write, path_components, place_root, root_name};

    #[derive(Clone)]
    pub(super) struct OwnedProjection {
        pub root: String,
        pub path: Vec<usize>,
        pub offset: u32,
    }
    pub(super) fn owned_field_place(ty: &Ty, place: &Place, field: &Ty, offset: u32) -> Place {
        place.clone().project(field.clone(), &projection::components(ty, field, offset))
    }

    impl Builder<'_> {
        pub(super) fn record_component(&self, value:&Value,index:usize)->Value {
            let(offset,ty)=value.ty.aggregate_part(index);
            let components=projection::components(&value.ty,ty,offset);
            self.component_value(value,ty,&components)
        }
        pub(super) fn component_value(&self,value:&Value,ty:&Ty,components:&[usize])->Value {
            value.project_components(ty.clone(),components,None).0
        }
        pub(super) fn unpack_record(&self, owner: &OwnedValue, index: usize) -> Returned {
            let (offset, ty) = owner.value.ty.aggregate_part(index);
            let components = projection::components(&owner.value.ty, ty, offset);
            let value = self.component_value(&owner.value, ty, &components);
            let place = owner.place.as_ref().map(|place| move || place.clone().project(ty.clone(), &components));
            owned_values::storage::unpack(self, value, || unsafe { owner.payloads[index].as_deref().unwrap_unchecked() }, place)
        }
        pub(super) fn owned_projection(&self, expr: &Expr) -> Option<OwnedProjection> {
            projection::owned(self,expr).map(|(value,_)|value)
        }
        fn projection_place(&self, p: &OwnedProjection, ty:&Ty) -> Option<Place> {
            let Binding::OwnedValue(owner) = self.env.get(&p.root)? else { return None; };
            let place=owner.place()?;
            let components=projection::components(&owner.value.ty,ty,p.offset);
            Some(place.project(ty.clone(),&components))
        }
        pub(super) async fn projected_owned(&mut self, p: &OwnedProjection, span: Span) -> Result<Returned> {
            let mut item = self.project_payload(p,span)?;
            self.resolve_owned_model(&mut item,None);
            match item {
                Returned::Value(value) => {
                    if let Some(place) = self.projection_place(p,&value.ty) {
                        unsafe { self.world.call(self.read_place(&place, span, None)).await }.map(Returned::value)
                    } else {
                        Ok(Returned::Value(value))
                    }
                }
                Returned::Dataset(data) => {
                    let mut data=data;data.residency=self.resolve_owned_residency(&data.residency,None);self.application_available(&data,span)?;self.prepare_owned_data(&data);
                    Ok(Returned::Dataset(unsafe { self.world.call(self.refresh_application_data(data,span)).await }?))
                }
                other => Ok(other),
            }
        }
        pub(super) async fn application_named_reference(
            &mut self, name: &str, span: Span,
        ) -> Result<Option<application::DataReference>> {
            if let Some(Binding::DataReference(data)) = self.env.get(name).cloned() {
                self.application_available(&data.data, span)?;
                return Ok(Some(data));
            }
            unsafe { self.world.call(self.application_value(name, span)).await }.map(|data| data.map(application::DataReference::direct))
        }
        pub(super) async fn application_reference(
            &mut self,
            expr: &Expr,
        ) -> Result<Option<application::DataReference>> {
            if let ExprKind::Name(name) = expr.kind() {
                return unsafe { self.world.call(self.application_named_reference(name, expr.span())).await };
            }
            if let ExprKind::Member(base,field)=expr.kind() {
                if let Some(mut data)=unsafe { self.world.call(self.application_reference(&base)).await }? {
                    let(_,ty)=data.element_layout();
                    let Some(index)=ty.fields.iter().position(|(name,..)|name==field)else{
                        return if field=="length"{Ok(None)}else{self.fail(expr.span(),"B141","dataset字段不存在")};
                    };
                    data.projection.push(index);return Ok(Some(data));
                }
            }
            let Some(p) = projection::owned(self,expr)
                .filter(|(_,ty)|ty.dataset.is_some()).map(|(value,_)|value)
            else {
                if !self.owned_element_type(expr).is_some_and(|ty|ty.dataset.is_some())
                    && !unsafe { self.world.call(self.read_expression_type(expr)).await }?.is_some_and(|ty|ty.dataset.is_some()) {
                    return Ok(None);
                }
                let Some(place) = unsafe { self.world.call(self.place(expr)).await }? else {
                    return Ok(None);
                };
                return unsafe { self.world.call(self.application_place_reference(place,expr.span())).await }.map(Some);
            };
            let Returned::Dataset(data) = unsafe { self.world.call(self.projected_owned(&p, expr.span())).await }? else {
                unreachable!()
            };
            self.application_available(&data, expr.span())?;
            let Binding::OwnedValue(root) = self.env.get_mut(&p.root).unwrap() else {
                unreachable!()
            };
            let meta = owned_values::owned_data_at_mut(root, &p.path).unwrap();
            meta.root.proof = data.root.proof.clone();
            meta.length.proof = data.length.proof.clone();
            Ok(Some(application::DataReference::direct(data)))
        }
        #[inline(never)]
        pub(super) async fn member_returned(
            &mut self, expr: &Expr, base: &Expr, name: &str, projected_owner: Option<&mut Option<String>>,
        ) -> Result<Option<Returned>> {
            let mut cursor=super::flow::LocalCursor {phase:0};
            let mut facts=MemberFacts {name:MemberName::of(name),owns:0,present:0,variants:0,temporary:0,place:0,resource:0,binding:0,continuing:0,kind:0,found:0,field_owns:0,item_kind:0,empty:0,array:0,view:0,protected_field:0,retain_owner:u32::from(projected_owner.is_some())};
            let mut place=None;let mut projection=None;let mut reference=None;let mut parent=None;let mut item=None;let mut field=0usize;let mut borrowed_owner=None;let mut dataset=None;let mut ordinary=None;let mut count=None;
            loop {let step=unsafe {member_step(cursor,facts)};cursor=step.cursor;match step.need {
                MemberNeed::Type=>facts.owns=u32::from(self.owned_element_type(expr).is_some_and(|ty|ty.owns_resources())),
                MemberNeed::Place=>{place=unsafe{self.world.call(self.place(expr)).await}?;facts.present=u32::from(place.is_some());},
                MemberNeed::Take=>return unsafe{self.world.call(self.take_owned_place(place.take().unwrap(),expr.span())).await}.map(Some),
                MemberNeed::Projection=>{projection=self.owned_projection(expr);facts.present=u32::from(projection.is_some());},
                MemberNeed::Projected=>return unsafe{self.world.call(self.projected_owned(projection.as_ref().unwrap(),expr.span())).await}.map(Some),
                MemberNeed::Reference=>{reference=unsafe{self.world.call(self.application_reference(base)).await}?;facts.present=u32::from(reference.is_some());},
                MemberNeed::ReferenceLength=>return Ok(Some(Returned::value(reference.take().unwrap().data.length))),
                MemberNeed::BadField=>return self.fail(expr.span(),"B141","dataset只公开只读length"),
                MemberNeed::Variants=>facts.variants=u32::from(self.owned_element_type(base).is_some_and(|ty|ty.has_variants())),
                MemberNeed::BadVariant=>return self.fail(expr.span(),"B269","变体载荷通过match使用"),
                MemberNeed::Temporary=>facts.temporary=u32::from(self.temporary_projection(base)),
                MemberNeed::IsPlace=>facts.place=u32::from(self.is_place(expr)),
                MemberNeed::Resource=>{dataset=self.dataset_reference(base)?;facts.resource=u32::from(dataset.is_some());},
                MemberNeed::Binding=>facts.binding=match base.kind(){ExprKind::Name(n)=>match self.env.get(n){Some(Binding::Texture(_))=>1,Some(Binding::Tile(_))=>2,_=>0},_=>0},
                MemberNeed::TextureShape=>{let ExprKind::Name(n)=base.kind()else{unsafe{std::hint::unreachable_unchecked()}};let Some(Binding::Texture(reference))=self.env.get(n)else{unsafe{std::hint::unreachable_unchecked()}};count=reference.shape(self.program);facts.present=u32::from(count.is_some());},
                MemberNeed::TextureLength=>return Ok(Some(Returned::value(self.constant(Scalar::U32,Bits::from(count.unwrap()))))),
                MemberNeed::BadTexture=>return self.fail(expr.span(),"B239","纹理资源数组只公开只读 length"),
                MemberNeed::TileLength=>{let ExprKind::Name(n)=base.kind()else{unsafe{std::hint::unreachable_unchecked()}};let Some(Binding::Tile(view))=self.env.get(n)else{unsafe{std::hint::unreachable_unchecked()}};let length=view.length.clone();return Ok(Some(Returned::value(self.tile_length(length))));},
                MemberNeed::TileLane=>return Ok(Some(Returned::value(self.tile_lane()))),
                MemberNeed::BadTile=>return self.fail(expr.span(),"B141","tile 只公开只读 length 与 lane"),
                MemberNeed::DatasetLength=>return Ok(Some(Returned::value(self.data_length(dataset.as_ref().unwrap())))),
                MemberNeed::BasePlace=>facts.present=u32::from(self.is_place(base)),
                MemberNeed::OrdinaryPlace=>{place=unsafe{self.world.call(self.place(base)).await}?;facts.present=u32::from(place.is_some());},
                MemberNeed::PlaceKind=>{let ty=place.as_ref().unwrap().ty();facts.array=u32::from(ty.array.is_some());facts.view=u32::from(ty.view.is_some());},
                MemberNeed::ArrayLength=>{let length=place.as_ref().unwrap().ty().values[0];return Ok(Some(Returned::value(self.constant(Scalar::U32,Bits::from(length)))));},
                MemberNeed::ReadView=>{let view=unsafe{self.world.call(self.read_place(place.as_ref().unwrap(),expr.span(),None)).await}?;return Ok(Some(Returned::value(Self::view_length(&view))));},
                MemberNeed::BadView=>return self.fail(expr.span(),"B185","view 只公开只读 length，不公开设备地址分量"),
                MemberNeed::ReadField=>{let p=place.take().unwrap();let(sub,components)=member_type(p.ty(),name,self.scope.source(),expr.span())?;return unsafe{self.world.call(self.read_place(&p.project(sub,&components),expr.span(),None)).await}.map(|value|Some(Returned::value(value)));},
                MemberNeed::OrdinaryValue=>{ordinary=unsafe{self.world.call(self.expr(base)).await}?;facts.present=u32::from(ordinary.is_some());},
                MemberNeed::OrdinaryMemberValue=>return self.member_value(ordinary.take().unwrap(),name,expr.span()).map(|value|Some(Returned::value(value))),
                MemberNeed::Evaluate => {
                    let world = self.world;
                    parent = if facts.temporary != 0 && let ExprKind::Member(root, field) = base.kind() {
                        let mut value = unsafe { world.call(self.at_source(base.span(), SourceSyntax::Expression, async |builder| {
                            builder.view_uses.before(base.span());
                            unsafe { world.call(builder.member_returned(base, &root, field, Some(&mut borrowed_owner))).await }
                        })).await }?;
                        if let Some(value) = value.as_mut().and_then(Returned::view_value_mut) {
                            self.bound_value(value);
                        }
                        value
                    } else {
                        unsafe { world.call(self.evaluate_returned(base, None)).await }?
                    };
                    facts.continuing = u32::from(self.flow.continues());
                    facts.kind = parent.as_ref().map_or(0, Returned::kind);
                },
                MemberNeed::Find=>{
                    let Returned::OwnedValue(owner)=parent.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};
                    field=unsafe{member_field(MemberName::of(name),owner.value.ty.fields.len(),&owner.value.ty,member_field_name)};
                    facts.found=u32::from(field<owner.value.ty.fields.len());
                    if facts.found!=0 {
                        facts.field_owns=u32::from(owner.value.ty.aggregate_part(field).1.owns_resources());
                        facts.protected_field=u32::from(borrowed_owner.is_some()||owner.value.ty.cleanup.is_some());
                    }
                },
                MemberNeed::MissingField=>return self.fail(expr.span(),"B141","拥有值字段不存在"),
                MemberNeed::PartialMove=>return self.fail(expr.span(),"B224","拥有包装的资源载荷须用into_inner移出，不能部分移动其字段"),
                MemberNeed::Unpack=>{
                    let Returned::OwnedValue(owner)=parent.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};
                    let unpacked=self.unpack_record(owner,field);
                    facts.item_kind=unpacked.kind();
                    item=Some(unpacked);
                },
                MemberNeed::BorrowedField=>{
                    let Some(Returned::OwnedValue(owner))=parent.take()else{unsafe{std::hint::unreachable_unchecked()}};
                    let value=self.unpack_record(&owner,field);
                    *unsafe{projected_owner.unwrap_unchecked()}=borrowed_owner.or_else(||Some(self.hold_binding(Binding::OwnedValue(owner))));
                    return Ok(Some(value));
                },
                MemberNeed::MoveData=>{let Returned::OwnedValue(owner)=parent.as_mut().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let Returned::Dataset(data)=owner.payloads[field].as_deref_mut().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};data.ownership=Ownership::Moved;},
                MemberNeed::MoveOwner=>{let Returned::OwnedValue(owner)=parent.as_mut().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let Returned::OwnedValue(value)=owner.payloads[field].as_deref_mut().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};value.mark_moved();},
                MemberNeed::Retained => {
                    facts.empty = u32::from(item.as_ref().unwrap().view_value()
                        .is_none_or(|value| value.proof.typed_view_borrow(&value.ty).empty()));
                }
                MemberNeed::DropOwner | MemberNeed::DropData => {
                    if let Some(owner) = borrowed_owner.take() {
                        unsafe { self.world.call(self.finish_scoped_argument(&owner, expr.span())).await }?;
                    } else {
                        unsafe { self.world.call(self.drop_returned(parent.take().unwrap(), &view::Borrow::default(), expr.span())).await }?;
                    }
                }
                MemberNeed::HoldOwner => {
                    if borrowed_owner.is_none() {
                        let Returned::OwnedValue(owner) = parent.take().unwrap() else { unsafe { std::hint::unreachable_unchecked() } };
                        self.hold_binding(Binding::OwnedValue(owner));
                    }
                }
                MemberNeed::Length=>{let Returned::Dataset(data)=parent.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};item=Some(Returned::value(data.length.clone()));},
                MemberNeed::Value=>{let Returned::Value(value)=parent.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};return self.member_value(*value,name,expr.span()).map(|value|Some(Returned::value(value)));},
                MemberNeed::Missing=>return self.fail(expr.span(),"B228","字段访问需要值"),
                MemberNeed::Return=>return Ok(item),
                MemberNeed::Complete=>return Ok(None),
            }}
        }

    }

    impl Binding {
        pub(super) fn proof_storage(&mut self) -> Option<(&mut bounds::Proof, &mut bool, Place)> {
            self.proof_storage_ref().map(|(proof, uniform, place)| (proof, uniform, place.clone()))
        }

        pub(super) fn proof_storage_ref(&mut self) -> Option<(&mut bounds::Proof, &mut bool, &Place)> {
            match self {
                Binding::Owned(owner) | Binding::ViewElement { element: owner, .. } => {
                    Some((&mut owner.proof, &mut owner.uniform, &owner.place))
                }
                Binding::OwnedValue(owner) => {
                    Some((&mut owner.value.proof, &mut owner.value.uniform, owner.place.as_ref()?))
                }
                _ => None,
            }
        }
        pub(super) fn stored_place(&self) -> Option<Place> {
            match self {
                Binding::Owned(owner) | Binding::ViewElement { element: owner, .. } => Some(owner.place.clone()),
                Binding::OwnedValue(owner) => owner.place(),
                _ => None,
            }
        }
    }

    impl Builder<'_> {
        fn owned_expression_type(&self, expr: &Expr) -> Option<&Ty> {
            projection::ty(self,expr)
        }
        pub(super) async fn read_expression_type(&self,expr:&Expr)->Result<Option<Ty>> {
            Ok(match expr.kind() {
                ExprKind::Name(name)=>match self.env.get(name) {
                    Some(Binding::OwnedValue(value))=>Some(value.value.ty.clone()),
                    Some(Binding::Owned(owner))if matches!(owner.place.storage(),Place::ApplicationElement{..})=>Some(owner.place.ty().clone()),
                    Some(Binding::ApplicationData(data))=>Some(Ty::owned_dataset(data.ty.syntax(),data.count)),
                    Some(Binding::DataReference(data))=>Some(Ty::owned_dataset(data.element_layout().1.syntax(),data.count)),
                    _=>None,
                },
                ExprKind::Member(base,field)=>{
                    let Some(ty)=unsafe { self.world.call(self.read_expression_type(&base)).await }? else{return Ok(None);};
                    if let Some(reference)=&ty.dataset {
                        let element=unsafe { self.world.call(self.expected_storage(reference,expr.span())).await }?;
                        element.field(field).map(|(_,field)|Ty::owned_dataset(field.syntax(),ty.values.first().copied()))
                    }else{ty.field(field).map(|(_,ty)|ty.clone())}
                },
                ExprKind::Index(base,_)=>{
                    let Some(ty)=unsafe { self.world.call(self.read_expression_type(&base)).await }? else{return Ok(None);};
                    if let Some(reference)=ty.dataset {Some(unsafe { self.world.call(self.expected_storage(&reference,expr.span())).await }?)}
                    else{ty.array.map(|element|*element)}
                },
                _=>None,
            })
        }
        pub(super) fn owned_element_type(&self, expr: &Expr) -> Option<&Ty> {
            self.owned_expression_type(expr)
        }
        #[inline(never)]
        pub(super) async fn owned_array_index(&mut self,expr:&Expr,base:&Expr,index:&Expr)->Result<Option<Returned>> {
            let mut cursor=super::flow::LocalCursor {phase:0};let mut facts=OwnedIndexFacts::default();
            let mut parent=None;let mut place=None;let mut held=None;let mut data=None;let mut offset=None;let mut item=None;
            loop {let step=unsafe{owned_index_step(cursor,facts)};cursor=step.cursor;match step.need {
                OwnedIndexNeed::ExistingType=>facts.defined=u32::from(self.owned_expression_type(base).is_some()),
                OwnedIndexNeed::Place=>{place=unsafe{self.world.call(self.place(expr)).await}?;facts.present=u32::from(place.is_some());},
                OwnedIndexNeed::TakePlace=>return unsafe{self.world.call(self.take_owned_place(place.take().unwrap(),expr.span())).await}.map(Some),
                OwnedIndexNeed::Evaluate=>{parent=unsafe{self.world.call(self.evaluate_returned(base,None)).await}?;facts.continuing=u32::from(self.flow.continues());},
                OwnedIndexNeed::Inspect=>{facts.kind=parent.as_ref().map_or(0,Returned::kind);facts.array=u32::from(matches!(parent.as_ref(),Some(Returned::OwnedValue(value))if value.value.ty.array.is_some()));facts.indexed=u32::from(matches!(parent.as_ref(),Some(Returned::Value(value))if value.ty.indexed_count().is_some()));},
                OwnedIndexNeed::BadArray=>return self.fail(expr.span(),"B224","拥有数组元素需要实际拥有数组值"),
                OwnedIndexNeed::HoldData=>{let Returned::Dataset(value)=parent.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};held=Some(self.hold_binding(Binding::ApplicationData(value.clone())));data=Some(application::DataReference::direct(value));},
                OwnedIndexNeed::DataIndex=>{place=unsafe{self.world.call(self.application_index(data.take().unwrap(),index)).await}?;facts.present=u32::from(place.is_some());},
                OwnedIndexNeed::DataType=>facts.owns=u32::from(place.as_ref().unwrap().ty().owns_resources()),
                OwnedIndexNeed::TakeData=>item=Some(unsafe{self.world.call(self.take_owned_place(place.take().unwrap(),expr.span())).await}?),
                OwnedIndexNeed::ReadData=>item=Some(Returned::value(unsafe{self.world.call(self.read_place(place.as_ref().unwrap(),expr.span(),None)).await}?)),
                OwnedIndexNeed::Storage=>{let value=self.returned_storage(item.as_ref().unwrap());facts.empty=u32::from(value.proof.typed_view_borrow(&value.ty).empty());},
                OwnedIndexNeed::Release=>unsafe{self.world.call(self.finish_scoped_argument(held.as_ref().unwrap(),expr.span())).await}?,
                OwnedIndexNeed::Return=>return Ok(item),
                OwnedIndexNeed::HoldOwner=>{let Returned::OwnedValue(owner)=parent.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};let owner=self.owned_value_binding(owner,true);place=Some(owner.place().unwrap());held=Some(self.hold_binding(Binding::OwnedValue(owner)));},
                OwnedIndexNeed::Index=>{offset=unsafe{self.world.call(self.expr(index)).await}?;facts.present=u32::from(offset.is_some());},
                OwnedIndexNeed::ArrayPlace=>place=Some(self.array_index(place.take().unwrap(),offset.take().unwrap(),index.span())?),
                OwnedIndexNeed::TakeElement=>item=Some(unsafe{self.world.call(self.take_owned_place(place.take().unwrap(),expr.span())).await}?),
                OwnedIndexNeed::ArrayValue=>{let Returned::Value(value)=parent.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};return unsafe{self.world.call(self.array_value_index(*value,index)).await}.map(|value|value.map(Returned::value));},
                OwnedIndexNeed::ViewPlace=>{let Returned::Value(value)=parent.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};place=unsafe{self.world.call(self.view_value_place(*value,index)).await}?;facts.present=u32::from(place.is_some());},
                OwnedIndexNeed::ReadView=>return unsafe{self.world.call(self.read_place(place.as_ref().unwrap(),expr.span(),None)).await}.map(|value|Some(Returned::value(value))),
                OwnedIndexNeed::Complete=>return Ok(None),
            }}
        }

    }

    impl Builder<'_> {
        pub(super) async fn application_place_reference(
            &mut self,
            place: Place,
            span: Span,
        ) -> Result<application::DataReference> {
            let (mut data,sources)=if let Place::ApplicationElement{access,..}=place.storage() {
                let Returned::Dataset(mut data)=unsafe { self.world.call(self.application_owned_argument(&place,true,span)).await }?else{unreachable!()};
                data.access=*access;
                (data,Vec::new())
            }else{
                let candidates=self.owned_place_candidates(&place);
                let model=self.join_owned_place_candidates(&place, &candidates);self.prepare_owned_read(&model);unsafe { self.world.call(self.require_initialized(&place,span)).await }?;
                let Returned::Dataset(mut data)=model else{unreachable!()};
                let sources:Vec<_>=candidates.iter().map(|(_,_,model)|{let Returned::Dataset(data)=model else{unreachable!()};data.root.identity()}).collect();
                data.root.proof.set_view_borrow(0,self.data_borrow(&sources));
                (data,sources)
            };
            self.application_available(&data,span)?;
            data=unsafe { self.world.call(self.refresh_application_data(data,span)).await }?;data.ownership=Ownership::Borrowed;data.place=Some(place);
            Ok(application::DataReference { data, sources, projection:Vec::new() })
        }
    }

    impl Builder<'_> {
        pub(super) fn temporary_projection(&self, expr: &Expr) -> bool {
            matches!(projection::place_root(expr), PlaceRoot::Temporary)
        }
    }

    #[repr(C)]#[derive(Clone,Copy)]struct MemberFacts {name:MemberName,owns:u32,present:u32,variants:u32,temporary:u32,place:u32,resource:u32,binding:u32,continuing:u32,kind:u32,found:u32,field_owns:u32,item_kind:u32,empty:u32,array:u32,view:u32,protected_field:u32,retain_owner:u32}
    #[repr(u32)]enum MemberNeed {Type,Place,Take,Projection,Projected,Reference,ReferenceLength,BadField,Variants,BadVariant,Temporary,IsPlace,Resource,Binding,TextureShape,Evaluate,Find,MissingField,Unpack,MoveData=21,MoveOwner,Retained,DropOwner,HoldOwner,Length,DropData,Value,Missing,Return,Complete,TextureLength,BadTexture,TileLength,TileLane,BadTile,DatasetLength,BasePlace,OrdinaryPlace,PlaceKind,ArrayLength,ReadView,BadView,ReadField,OrdinaryValue,OrdinaryMemberValue,BorrowedField,PartialMove}
    #[repr(C)]struct MemberStep {cursor:super::flow::LocalCursor,need:MemberNeed}
    #[repr(C)]#[derive(Clone,Copy,Default)]struct OwnedIndexFacts {defined:u32,present:u32,continuing:u32,kind:u32,array:u32,indexed:u32,owns:u32,empty:u32}
    #[repr(u32)]enum OwnedIndexNeed {ExistingType,Place,TakePlace,Evaluate,Inspect,BadArray,HoldData,DataIndex,DataType,TakeData,ReadData,Storage,Release,Return,HoldOwner,Index,ArrayPlace,TakeElement,ArrayValue,ViewPlace,ReadView,Complete}
    #[repr(C)]struct OwnedIndexStep {cursor:super::flow::LocalCursor,need:OwnedIndexNeed}
    unsafe extern "C" {
     #[link_name="bootstrap.function_body::member_step"]fn member_step(cursor:super::flow::LocalCursor,facts:MemberFacts)->MemberStep;
     #[link_name="bootstrap.function_body::owned_index_step"]fn owned_index_step(cursor:super::flow::LocalCursor,facts:OwnedIndexFacts)->OwnedIndexStep;
    }

    #[derive(Clone,Copy)]
    #[allow(dead_code)] // Produced by bootstrap.ownership_cleanup.
    #[repr(u32)]
    enum UserInput { Ready, Arity, Target }

    #[allow(dead_code)] // Produced by bootstrap.ownership_cleanup.
    #[repr(u32)]
    enum UserPayload { Scalar, Resource, Extract, NeedOwner, NeedWrapper }

    unsafe extern "C" {
        #[link_name="bootstrap.ownership_cleanup::user_input"]
        fn user_input(wrapping:bool,count:u64,cpu_application:bool)->UserInput;
        #[link_name="bootstrap.ownership_cleanup::user_payload"]
        fn user_payload(wrapping:bool,owner:bool,wrapper:bool,resource:bool)->UserPayload;
    }

    impl Builder<'_> {
        fn with_owned_payload<T>(&mut self, projection: &OwnedProjection, span: Span,
            consume: impl FnOnce(&Self, &OwnedValue, owned_values::PayloadLeaf<'_>) -> T) -> Result<T>
        {
            let Binding::OwnedValue(root) = &self.env[&projection.root] else { unreachable!() };
            let mut initialized = Vec::new();
            let selected = owned_values::payload_leaf(root, &projection.path, |owner, ty, offset, depth| {
                if !self.resolve_ownership(&owner.ownership, None).available() { return false; }
                if let Some(place) = root.place.as_ref() {
                    let positions = if depth == 0 {
                        self.positions(place)
                    } else {
                        self.positions(&owned_field_place(&root.value.ty, place, ty, offset))
                    };
                    initialized.extend(positions);
                }
                true
            }).map(|leaf| consume(self, root, leaf));
            self.initialized.extend(initialized);
            match selected {
                Some(result) => Ok(result),
                None => self.fail(span, "B227", "用户拥有值已经移动或尚未初始化，不能访问其载荷"),
            }
        }

        fn project_payload(&mut self, projection: &OwnedProjection, span: Span) -> Result<Returned> {
            self.with_owned_payload(projection, span, |builder, root, selected| {
                if selected.depth == 0 { return Returned::OwnedValue(root.clone()); }
                let components = projection::components(&root.value.ty, selected.ty, selected.offset);
                let value = builder.component_value(&root.value, selected.ty, &components);
                let place = root.place.as_ref().map(|place| || place.clone().project(selected.ty.clone(), &components));
                let result = owned_values::storage::unpack(builder, value, || unsafe { selected.payload.unwrap_unchecked() }, place);
                let remaining = &projection.path[selected.depth..];
                if let Returned::Value(value) = &result && !remaining.is_empty() {
                    let (offset, ty) = projection::field_layout(&value.ty, remaining);
                    let components = projection::components(&value.ty, ty, offset);
                    return Returned::value(builder.component_value(value, ty, &components));
                }
                result
            })
        }

        pub(super) fn require_user_projection(&mut self, expr: &Expr) -> Result<()> {
            if let Some(projection) = self.owned_projection(expr) {
                self.with_owned_payload(&projection, expr.span(), |_, _, _| ())?;
            }
            Ok(())
        }

        pub(super) fn user_owned_function<'a>(source:&Source,function:&'a Expr)->Result<&'a str> {
            match projection::static_function(function){
                Some(name)=>Ok(name),
                None=>source.fail(function.span(),"B224","释放函数使用静态函数名称，其类型从载荷推导"),
            }
        }

        pub(super) async fn user_owned_type(world:&World,scope:&LexicalScope,payload:&Ty,function:&str,span:Span)->Result<Ty>{
            let mut syntax=TypeName::named("owned");
            syntax.arguments=vec![GenericArgument::Type(payload.syntax()),GenericArgument::Type(TypeName::named(function))];
            unsafe{world.call(world.ty(&syntax,scope.source(),span,scope.module(),scope.imports())).await}
        }

        #[inline(never)]
        pub(super) async fn make_user_owned(&mut self,args:&Expressions,span:Span)->Result<Option<Returned>> {
            let cpu_application=self.application.is_some() && self.program.target==Target::Cpu;
            match unsafe{user_input(true,args.len()as u64,cpu_application)}{
                UserInput::Ready=>{},
                UserInput::Arity=>return self.fail(span,"B157","own(value,F)需要实际载荷和静态释放函数"),
                UserInput::Target=>return self.fail(span,"B224","用户拥有值由普通CPU应用组织"),
            }
            let function_reference=args.at(1);
            let function=Self::user_owned_function(self.scope.source(),&function_reference)?;
            let Some(payload)=unsafe{self.world.call(self.evaluate_returned(&args.at(0),None)).await}? else{return Ok(None)};
            let value=self.returned_storage(&payload);
            let ty=unsafe{self.world.call(Self::user_owned_type(self.world,&self.scope,&value.ty,function,span)).await}?;
            let value=self.pack_record(ty,vec![value],span)?;
            let action=unsafe{user_payload(true,false,false,value.ty.arguments[0].owns_resources())};
            let payloads=vec![matches!(action,UserPayload::Resource).then(||Box::new(payload))];
            Ok(Some(Returned::OwnedValue(Box::new(OwnedValuePayload{value,payloads,ownership:Ownership::Owned,place:None,declaration:0}))))
        }

        #[inline(never)]
        pub(super) async fn into_user_inner(&mut self,args:&Expressions,span:Span)->Result<Option<Returned>> {
            if matches!(unsafe{user_input(false,args.len()as u64,false)},UserInput::Arity){
                return self.fail(span,"B157","into_inner需要一个实际拥有包装");
            }
            let Some(value)=unsafe{self.world.call(self.evaluate_returned(&args.at(0),None)).await}? else{return Ok(None)};
            let owner=match &value{
                Returned::OwnedValue(owner)=>Some(owner),
                _=>None,
            };
            let wrapped=owner.is_some_and(|owner|owner.value.ty.cleanup.is_some());
            match unsafe{user_payload(false,owner.is_some(),wrapped,false)}{
                UserPayload::NeedOwner=>self.fail(span,"B224","into_inner需要实际用户拥有包装"),
                UserPayload::NeedWrapper=>self.fail(span,"B224","into_inner只解除用户拥有包装"),
                UserPayload::Extract=>Ok(Some(self.unpack_record(owner.unwrap(),0))),
                _=>unreachable!(),
            }
        }
    }
}
