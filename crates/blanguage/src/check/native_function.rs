//! 普通 CPU 函数拥有独立调用帧；编译中的符号声明截断递归展开。
use super::*;
use super::compiled_contract::Contract;
use cooperative::Argument;
use returns::Returned;
use std::{collections::{btree_map, btree_set}, ffi::c_void, ptr};
use crate::{ir::dataflow::{self, Host as IrHost, Span as IrSpan}, names::Bytes};
#[repr(u32)]
enum CleanupInput { Dataset, Owned, Value }

unsafe extern "C" {
    #[link_name = "bootstrap.native_model::prepare_cleanup_input"]
    fn prepare_cleanup_input(context: *mut c_void, dataset: u32, owns: u32, count: usize,
        emit_register: unsafe extern "C" fn(*mut c_void, usize)) -> CleanupInput;
}

struct CleanupSignature {
    parameters: Arc<[Param]>,
    lexical: LexicalScope,
    contracts: [FunctionContract; 1],
}

impl CleanupSignature {
    fn new(builder: &Builder<'_>, name: &str, ty: &Ty, span: Span) -> Self {
        let parameters: Arc<[Param]> = Arc::from([Param { name: "value".into(), ty: ty.syntax(), access: Access::Value, span }]);
        let contracts = [FunctionContract {
            kind: ContractKind::Requires,
            predicate: ContractPredicate::Cleanup { value: "value".into(), condition: OutputCondition::Bool(true) },
            span,
        }];
        let lexical = LexicalScope::Values {
            source: builder.scope.source().clone(), module: builder.scope.module().to_owned(),
            imports: builder.scope.imports().clone(), bindings: builder.scope.bindings().clone(),
            span, parameters: Arc::clone(&parameters), source_definition: None,
            source_context: Arc::new(SourceContext { instance: Some(Arc::from(name)), inlined_at: Box::default(), domain_path: Arc::from([]) }),
        };
        Self { parameters, lexical, contracts }
    }

    fn contract<'a>(&'a self, name: &'a str, span: Span) -> outputs::Contract<'a> {
        outputs::Contract::native(&self.lexical, &self.parameters, &self.contracts, name, span)
    }
}

impl Builder<'_> {
    pub(in crate::check) async fn native_element_drop(
        &mut self, value: Returned, retained: &view::Borrow, span: Span, origin: Arc<GeneratedOrigin>,
    ) -> Result<()> {
        use std::borrow::Cow;
        self.check_cleanup_movable(&value, retained, span)?;
        let ty = match &value {
            Returned::Unit => Cow::Owned(Ty::unit()),
            Returned::Value(value) => Cow::Borrowed(&value.ty),
            Returned::OwnedValue(value) => Cow::Borrowed(&value.value.ty),
            Returned::Dataset(data) => Cow::Owned(owned_values::storage::dataset_storage_type(data)),
        };
        let name = crate::generics::key(&format!("{}::@dataset_element_drop", self.scope.module()), std::iter::once(ty.name.as_str()), &[]);
        let signature = CleanupSignature::new(self, &name, &ty, span);
        let contract = signature.contract(&name, span);
        if self.functions.declare(&name) {
            self.functions = unsafe { self.world.call(element_drop_declaration(
                self.world, &name, &ty, &signature, std::mem::take(&mut self.functions), span,
            )).await }?;
        }
        drop(ty);
        let result = TypeName::named("void");
        let abi = CallSignature {
            parameters: &signature.parameters, result: &result, contract, lexical: &signature.lexical,
            kind: FunctionKind::Value, execution: crate::frontend::Requirement::Invocation, c_abi: false,
        };
        unsafe { self.world.call(self.native_call(
            &name, abi, vec![Argument::resource(value)], span, Some(origin), None, None,
        )).await }?;
        Ok(())
    }
}

async fn element_drop_declaration(
    world: &World, name: &str, ty: &Ty, signature: &CleanupSignature, functions: Module, span: Span,
) -> Result<Module> {
    let lexical = &signature.lexical;
    let contract = signature.contract(name, span);
    let program = Arc::new(unsafe { world.call(function_program(
        world, name, signature.parameters.iter().map(|parameter| std::future::ready(Ok(parameter))),
        (lexical.source(), lexical.module(), lexical.imports(), FunctionKind::Value), Target::Cpu, None, |_| {},
    )).await }?);
    let (source_definition, source_context) = lexical.syntax_context(Some(name));
    let mut builder = Box::new(Builder::from_checked(
        world, lexical, &program, 0, source_definition, source_context, BindingUses::default(),
    ));
    builder.in_function = true;
    builder.application = Some(application::Context::default());
    builder.functions = functions;
    let frame = builder.application_frame(span)?;
    let mut inputs = frame.regs;
    let mut abi = vec![CallParameter::value(frame.ty).with_origin(Some(Arc::new(ParameterOrigin::Frame)))];
    builder.calls.push(name.to_owned());
    let origin = Some(Arc::new(ParameterOrigin::Parameter {
        index: 0, name: "value".into(), instance: Arc::from(name), generated: true, site: None,
    }));
    struct Registers<'a, 'w> {
        builder: &'a mut Builder<'w>,
        ty: &'a Ty,
        values: Vec<Reg>,
    }
    unsafe extern "C" fn append_register(context: *mut c_void, at: usize) {
        let registers = unsafe { &mut *context.cast::<Registers<'_, '_>>() };
        registers.values.push(registers.builder.reg(registers.ty.components[at].0));
    }
    let mut registers = Registers { builder: &mut builder, ty, values: Vec::with_capacity(ty.components.len()) };
    let input = unsafe { prepare_cleanup_input(
        ptr::from_mut(&mut registers).cast(), u32::from(signature.parameters[0].ty.dataset),
        u32::from(ty.owns_resources()), ty.components.len(), append_register,
    ) };
    match input {
        CleanupInput::Dataset => {
            let data = unsafe { world.call(builder.application_parameter(0, 0, Access::Value, Scalar::U32)).await }?;
            function_inputs::publish_owned_dataset_parameter(&mut builder, &data, origin, &mut abi, &mut inputs);
            let data = builder.application_bind(data, false);
            builder.env.insert("value".into(), Binding::ApplicationData(data));
        }
        CleanupInput::Owned | CleanupInput::Value => {
            let regs = registers.values;
            inputs.extend(&regs);
            abi.push(CallParameter::value(ty.clone()).with_origin(origin));
            let proof = bounds::Proof::default().view_parameters(ty, &[], |index| ValueIdentity::Register(regs[index]));
            let value = Value { ty: ty.clone(), regs, proof, literal: false, uniform: false, constant: None };
            if matches!(input, CleanupInput::Owned) {
                let mut owner = unsafe { world.call(builder.incoming_owned_value(value)).await }?;
                residency::parameter(&mut owner, 0);
                builder.bind_owned_value("value", owner, span)?;
            } else {
                builder.env.insert("value".into(), Binding::Value(value));
            }
        }
    }
    let mut environment = std::mem::take(&mut builder.env);
    let paths = unsafe { world.call(contracts::element_input_paths(&mut builder, contract, &mut environment, None)).await }?;
    builder.env = environment;
    application::bind_parameter_elements(&mut builder, contract, &paths);
    let mut resources = BTreeMap::new();
    if let Some(Binding::ApplicationData(data)) = builder.env.get("value") {
        let mut proof = bounds::Proof::default();
        proof.set_view_borrow(0, view::resource_borrow(data));
        resources.insert(ValueIdentity::ResourceParameter(0, 0), proof);
    }
    let mut environment = std::mem::take(&mut builder.env);
    let requirements = unsafe { world.call(contracts::resolve(&mut builder, contract, lexical, &environment, &resources)).await }?;
    unsafe { world.call(contracts::assume(&mut builder, contract, &mut environment, &requirements)).await }?;
    builder.env = environment;
    builder.materialize_input_bindings();
    unsafe { world.call(builder.release_application_data(None, view::Borrow::default())).await }?;
    builder.view_model.initialization = address::initialization_effects(&builder.initialized, &builder.path);
    builder.view_model.normal_returns = Some(bounds::Condition::execution(&builder.path));
    let contracts = contract.contracts().map(|contract| (contract.kind, contract.predicate)).collect();
    let checked = unsafe { world.call(finish_checked_function(
        builder, program.clone(), name, span, None, None, abi, inputs, contracts, None, vec![None],
    )).await }?;
    finish_declaration(world, lexical, false, checked)
}

mod task_callbacks {
    //! B generates callback inputs and selection writes through the native Builder.
    use super::*;
    use application::{TaskOutput, WaitWord};
    use view::TaskInputCompletion;
    use std::{ffi::c_void, ptr};

    #[repr(C)]
    struct InputHost {
        frame: unsafe extern "C" fn(*mut c_void) -> u32,
        parameter: unsafe extern "C" fn(*mut c_void, usize),
    }

    #[repr(C)]
    struct SelectionInputs {
        components: crate::ir::dataflow::Span,
        registers: crate::ir::dataflow::Span,
        result: crate::ir::dataflow::Node,
        input_words: [Reg; 2],
        output_words: [Reg; 2],
    }

    #[repr(C)]
    struct SelectionLoad {
        source: [Reg; 2],
        original: Reg,
        word: u32,
        scalar: Scalar,
        returned: u32,
    }

    #[repr(C)]
    struct SelectionHost {
        ir: crate::ir::dataflow::Host,
        load: unsafe extern "C" fn(*mut c_void, SelectionLoad),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.task_callbacks::callback_inputs"]
        fn callback_inputs(frame: u32, count: usize, context: *mut c_void, host: InputHost) -> u32;
        #[link_name = "bootstrap.task_callbacks::selection_inputs"]
        fn selection_inputs(inputs: SelectionInputs, context: *mut c_void, host: SelectionHost);
        #[link_name = "bootstrap.task_callbacks::selection_ready"]
        fn selection_ready(
            owners: usize,
            base: u32,
            stride: u32,
            context: *mut c_void,
            emit: unsafe extern "C" fn(*mut c_void, usize, u32),
        );
    }

    struct CallbackInputs<'a, 'b> {
        builder: &'a mut Builder<'b>,
        arguments: &'a [(&'a str, Ty)],
        span: Span,
        inputs: Vec<Reg>,
        abi: Vec<CallParameter>,
        frame_inputs: usize,
        error: Option<crate::ast::Diagnostic>,
    }

    unsafe extern "C" fn frame_input(context: *mut c_void) -> u32 {
        let context = unsafe { &mut *context.cast::<CallbackInputs<'_, '_>>() };
        context.builder.application = Some(application::Context::default());
        match context.builder.application_frame(context.span) {
            Ok(frame) => {
                context.inputs.extend(frame.regs);
                context.frame_inputs = context.inputs.len();
                context.abi.push(CallParameter::value(frame.ty)
                    .with_origin(Some(Arc::new(ParameterOrigin::Frame))));
                0
            }
            Err(error) => {
                context.error = Some(error);
                1
            }
        }
    }

    unsafe extern "C" fn parameter_input(context: *mut c_void, index: usize) {
        let context = unsafe { &mut *context.cast::<CallbackInputs<'_, '_>>() };
        let ty = &context.arguments[index].1;
        context.inputs.extend(ty.components.iter().map(|&(scalar, _)| context.builder.reg(scalar)));
        context.abi.push(CallParameter::value(ty.clone()));
    }

    struct SelectionWriter<'a, 'b> {
        builder: &'a mut Builder<'b>,
        zero: Reg,
        snapshot: BTreeMap<Reg, Reg>,
        returned_regs: Vec<Reg>,
    }

    unsafe extern "C" fn selection_load(context: *mut c_void, input: SelectionLoad) {
        let context = unsafe { &mut *context.cast::<SelectionWriter<'_, '_>>() };
        let dst = context.builder.reg(input.scalar);
        context.builder.emit(InstKind::LoadIndexed {
            dst,
            source: IndexedSource::Pointer {
                address: input.source, index: context.zero, stride: 1, aliases: Vec::new(),
            },
            offset: context.zero,
            word: input.word,
        });
        if input.returned != 0 {
            context.returned_regs.push(dst);
        } else {
            context.snapshot.insert(input.original, dst);
        }
    }

    struct ReadyOutput<'a, 'b, 'c> {
        builder: &'a mut Builder<'b>,
        owners: &'a [(u32, &'c Ty)],
        guard: &'a outputs::TaskGuard,
        selected: &'a [owned_presence::Presence],
        output: [Reg; 2],
        zero: Reg,
    }

    unsafe extern "C" fn ready_output(context: *mut c_void, owner: usize, word: u32) {
        let context = unsafe { &mut *context.cast::<ReadyOutput<'_, '_, '_>>() };
        let offset = context.owners[owner].0;
        let ready = outputs::resource_guard(&context.guard.ty, offset, context.selected);
        let value = context.builder.presence_register(&ready, None);
        context.builder.emit(InstKind::StoreIndexed {
            source: IndexedSource::Pointer {
                address: context.output,
                index: context.zero,
                stride: 1,
                aliases: Vec::new(),
            },
            offset: context.zero,
            word,
            value,
        });
    }

    impl Builder<'_> {
        pub(in crate::check::native_function) async fn task_callback(
            &mut self,
            name: String,
            arguments: &[(&str, Ty)],
            frame: bool,
            span: Span,
            emit: impl std::ops::AsyncFnOnce(&mut Builder<'_>, &[Reg]) -> Result<()>,
        ) -> Result<String> {
            let parameters: Arc<[Param]> = arguments.iter().map(|(name, ty)| Param {
                name: (*name).into(),
                ty: ty.syntax(),
                access: Access::Value,
                span,
            }).collect::<Vec<_>>().into();
            let lexical = LexicalScope::Values {
                source: self.scope.source().clone(),
                module: self.scope.module().into(),
                imports: self.scope.imports().clone(),
                bindings: self.scope.bindings().clone(),
                span,
                parameters: parameters.clone(),
                source_definition: None,
                source_context: Arc::new(SourceContext {
                    instance: Some(Arc::from(name.as_str())),
                    inlined_at: Box::default(),
                    domain_path: Arc::from([]),
                }),
            };
            let program = Arc::new(unsafe {
                self.world.call(function_program(
                    self.world,
                    &name,
                    parameters.iter().map(|parameter| std::future::ready(Ok(parameter))),
                    (lexical.source(), lexical.module(), lexical.imports(), FunctionKind::Value),
                    Target::Cpu,
                    None,
                    |_| {},
                )).await
            }?);
            let (definition, context) = lexical.syntax_context(Some(&name));
            let mut builder = Box::new(Builder::from_checked(
                self.world, &lexical, &program, 0, definition, context, BindingUses::default(),
            ));
            builder.in_function = true;
            let mut context = CallbackInputs {
                builder: &mut builder,
                arguments,
                span,
                inputs: Vec::new(),
                abi: Vec::new(),
                frame_inputs: 0,
                error: None,
            };
            let host = InputHost { frame: frame_input, parameter: parameter_input };
            unsafe {
                callback_inputs(u32::from(frame), arguments.len(), ptr::from_mut(&mut context).cast(), host);
            }
            let CallbackInputs { inputs, abi, frame_inputs, error, .. } = context;
            if let Some(error) = error {
                return Err(error);
            }
            builder.functions = std::mem::take(&mut self.functions);
            emit(&mut builder, &inputs[frame_inputs..]).await?;
            let checked = unsafe {
                self.world.call(finish_checked_function(
                    builder, program.clone(), &name, span, None, None, abi, inputs, BTreeSet::new(),
                    None, vec![None; parameters.len()],
                )).await
            }?;
            self.functions = finish_declaration(self.world, &lexical, false, checked)?;
            if frame {
                let contract = &mut self.functions.units.get_mut(&name).unwrap().as_mut().unwrap().contract;
                contract.frame = true;
                contract.fallible = true;
            }
            Ok(name)
        }

        pub(in crate::check) async fn task_selection(
            &mut self,
            components: &[(Scalar, u32)],
            registers: &[Reg],
            result: &Ty,
            outputs: &[TaskOutput<'_>],
            span: Span,
        ) -> Result<String> {
            let name = format!("{}::@task_selection{}", self.scope.module(), self.functions.units.len());
            let pointer = Ty::vector(Scalar::U32, 2);
            unsafe {
                self.world.call(self.task_callback(
                    name, &[("input", pointer.clone()), ("output", pointer)], false, span,
                    async |builder, callback_registers| {
                        let [a, b, c, d] = *callback_registers else { unreachable!() };
                        let (input, output) = ([a, b], [c, d]);
                        let zero = builder.constant(Scalar::U32, 0).regs[0];
                        let inputs = SelectionInputs {
                            components: crate::ir::dataflow::Span::slice(components),
                            registers: crate::ir::dataflow::Span::slice(registers),
                            result: crate::ir::dataflow::Node::ty(result),
                            input_words: input,
                            output_words: output,
                        };
                        let mut context = SelectionWriter {
                            builder, zero, snapshot: BTreeMap::new(), returned_regs: Vec::new(),
                        };
                        let host = SelectionHost { ir: crate::ir::dataflow::HOST, load: selection_load };
                        selection_inputs(inputs, ptr::from_mut(&mut context).cast(), host);
                        let SelectionWriter { snapshot, returned_regs, .. } = context;
                        let returned = Value {
                            ty: result.clone(),
                            regs: returned_regs,
                            proof: bounds::Proof::default(),
                            uniform: false,
                            literal: false,
                            constant: None,
                        };
                        for item in outputs {
                            let Some(guard) = item.location.guard else { continue };
                            let selected = builder.world.call(guard.guards(
                                builder, Some(&returned), span, |operand| match operand {
                                    bounds::Operand::Value(ValueIdentity::Register(reg)) => snapshot.get(&reg)
                                        .map(|reg| bounds::Operand::Value(ValueIdentity::Register(*reg))),
                                    _ => Some(operand),
                                },
                            )).await?;
                            let mut context = ReadyOutput { builder, owners: &item.owners, guard,
                                selected: &selected, output, zero };
                            selection_ready(
                                item.owners.len(), item.location.base, Scalar::Bool.size(),
                                ptr::from_mut(&mut context).cast(), ready_output,
                            );
                        }
                        Ok(())
                    },
                )).await
            }
        }
    }

    #[repr(C)]
    struct CompletionHeader {
        size: u32,
        payload: u32,
    }

    #[repr(C)]
    struct CompletionReadHost {
        ir: dataflow::Host,
        indexed: unsafe extern "C" fn(*mut c_void, Scalar, u32) -> Reg,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.task_parameters::completion_word"]
        fn completion_word(layout: dataflow::Node, word: WaitWord, ir: dataflow::Host) -> usize;
        #[link_name = "bootstrap.task_parameters::project_completion_slots"]
        fn project_completion_slots(output: dataflow::Node, slots: *const usize, input: dataflow::Node,
            base: u32, projected: *mut usize, ir: dataflow::Host) -> usize;
        #[link_name = "bootstrap.task_parameters::completion_return_index"]
        fn completion_return_index(result_count: usize, components: *const usize,
            count: usize, component: usize) -> usize;
        #[link_name = "bootstrap.task_parameters::initialize_completion"]
        fn initialize_completion(slots: *const usize, status: u32, header: CompletionHeader,
            code: NativeEmitter);
        #[link_name = "bootstrap.task_parameters::read_completion"]
        fn read_completion(layout: dataflow::Node, count: usize, slots: *const usize, registers: *mut Reg,
            context: *mut c_void, host: CompletionReadHost, code: NativeEmitter);
    }

    pub(in crate::check) fn task_input_slots(layout: &Ty, slots: &[usize], input: &TaskInputCompletion,
        payload: u32) -> Vec<usize> {
        let count = input.layout.components.len();
        let mut projected = Vec::with_capacity(count);
        let mapped = unsafe {
            project_completion_slots(
                dataflow::Node::ty(layout), slots.as_ptr(),
                dataflow::Node::ty(&input.layout), payload + input.offset, projected.as_mut_ptr(), dataflow::HOST,
            )
        };
        assert_eq!(mapped, count, "completion input field is missing from its containing layout");
        unsafe { projected.set_len(mapped) };
        projected
    }

    pub(super) fn completion_payload_slot(layout: &Ty, slots: &[usize], word: u32) -> usize {
        let (payload, _) = layout.task_completion_payload();
        let word = WaitWord { offset: payload + word, scalar: Scalar::U32 };
        slots[unsafe { completion_word(dataflow::Node::ty(layout), word, dataflow::HOST) }]
    }

    pub(super) fn completion_return_slot(slots: &[usize], result: &Ty, components: &[usize],
        component: usize) -> usize {
        let index = unsafe { completion_return_index(result.components.len(), components.as_ptr(), components.len(), component) };
        slots[index]
    }

    pub(in crate::check) fn initialize_task_completion(builder: &mut Builder<'_>, layout: &Ty, slots: &[usize]) {
        let mut output = std::mem::MaybeUninit::uninit();
        let code = NativeEmitter::new(builder, output.as_mut_ptr());
        let (payload, work) = layout.task_completion_payload();
        let header = CompletionHeader { size: work.size, payload };
        unsafe { initialize_completion(slots.as_ptr(), Ty::TASK_COMPLETION_PENDING, header, code) };
    }

    pub(in crate::check) fn read_task_completion(builder: &mut Builder<'_>, layout: &Ty, count: usize,
        slots: &[usize], forwarded: Option<([Reg; 2], Reg)>) -> Vec<Reg> {
        struct Reader<'b> {
            builder: *mut Builder<'b>,
            indexed: Option<([Reg; 2], Reg)>,
        }
        unsafe extern "C" fn indexed(context: *mut c_void, scalar: Scalar, word: u32) -> Reg {
            let reader = unsafe { &mut *context.cast::<Reader<'_>>() };
            let (address, index) = reader.indexed.unwrap();
            let builder = unsafe { &mut *reader.builder };
            let dst = builder.reg(scalar);
            builder.emit(InstKind::ViewLoad { dst, address, index, stride: ElementStride::Constant(1), word });
            dst
        }
        let mut reader = Reader { builder, indexed: forwarded };
        let mut registers = Vec::with_capacity(count);
        let host = CompletionReadHost { ir: dataflow::HOST, indexed };
        let mut output = std::mem::MaybeUninit::uninit();
        let code = NativeEmitter::new(reader.builder, output.as_mut_ptr());
        let slots = forwarded.map_or(slots.as_ptr(), |_| ptr::null());
        unsafe {
            read_completion(dataflow::Node::ty(layout), count, slots, registers.as_mut_ptr(), ptr::from_mut(&mut reader).cast(), host, code);
            registers.set_len(count);
        }
        registers
    }

    #[derive(Clone, Copy, Default)]
    #[repr(C)]
    struct Cursor {
        phase: u32,
        index: usize,
        owner: usize,
        owner_test: Reg,
        words: [Reg; 4],
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct Completion {
        result: *const Ty,
        result_owns: u32,
        outputs: ir::dataflow::Span,
        output: [Reg; 2],
        completed: Reg,
        error_slot: usize,
    }

    #[repr(C)]
    struct Host {
        ir: ir::dataflow::Host,
        load: unsafe extern "C" fn(*mut c_void, u32, Scalar, u32) -> Reg,
        initialize_guards: unsafe extern "C" fn(*mut c_void, usize),
        guard: unsafe extern "C" fn(*mut c_void, usize, Reg),
    }

    #[repr(C)]
    struct Code {
        ir: NativeEmitter,
        completed: *mut Vec<Inst>,
        owner: *mut Vec<Inst>,
        empty: *mut Vec<Inst>,
        bytes: usize,
        take: unsafe extern "C" fn(*mut c_void, *mut c_void),
        swap: unsafe extern "C" fn(*mut c_void, *mut Vec<Inst>) -> usize,
    }

    #[repr(u32)]
    enum Need { Value, Dataset, Complete }

    #[repr(C)]
    struct Release { ty: *const Ty, offset: u32, need: Need }

    unsafe extern "C" {
        #[link_name = "bootstrap.task_completion::resume_release"]
        fn resume_release(cursor: &mut Cursor, completion: Completion, context: *mut c_void, host: Host, code: Code) -> Release;
    }

    struct CompletionCode<'w> {
        builder: *mut Builder<'w>,
        packets: [[Reg; 2]; 2],
        zero: Reg,
        guards: Vec<owned_presence::Presence>,
    }

    unsafe extern "C" fn swap_group(builder: *mut c_void, block: *mut Vec<Inst>) -> usize {
        unsafe { application::swap_drop_code(builder, block) };
        unsafe { (*block).len() }
    }

    unsafe extern "C" fn load_word(context: *mut c_void, packet: u32, scalar: Scalar, word: u32) -> Reg {
        let code = unsafe { &mut *context.cast::<CompletionCode<'_>>() };
        let builder = unsafe { &mut *code.builder };
        let dst = builder.reg(scalar);
        let source = IndexedSource::Pointer {
            address: code.packets[packet as usize], index: code.zero, stride: 1, aliases: Vec::new(),
        };
        builder.emit(InstKind::LoadIndexed { dst, source, offset: code.zero, word });
        dst
    }

    unsafe extern "C" fn initialize_guards(context: *mut c_void, count: usize) {
        let code = unsafe { &mut *context.cast::<CompletionCode<'_>>() };
        code.guards = vec![owned_presence::Presence::All; count];
    }

    unsafe extern "C" fn guard(context: *mut c_void, component: usize, reg: Reg) {
        let code = unsafe { &mut *context.cast::<CompletionCode<'_>>() };
        code.guards[component] = owned_presence::Presence::input(&Value {
            ty: Ty::scalar(Scalar::Bool), regs: vec![reg],
            proof: bounds::Proof::default().with_identity(ValueIdentity::Register(reg)),
            uniform: false, literal: false, constant: None,
        });
    }

    const HOST: Host = Host {
        ir: ir::dataflow::HOST, load: load_word, initialize_guards, guard,
    };

    impl Builder<'_> {
        pub(in crate::check) async fn task_completion_cleanup(
            &mut self, outputs: &[TaskOutput<'_>], result: &Ty, span: Span,
        ) -> Result<String> {
            let name = format!("{}::@task_completion_cleanup{}", self.scope.module(), self.functions.units.len());
            let pointer = Ty::vector(Scalar::U32, 2);
            let inputs = [
                ("output", pointer.clone()), ("input", pointer),
                ("status", Ty::scalar(Scalar::U64)), ("completed", Ty::scalar(Scalar::Bool)),
            ];
            unsafe { self.world.call(self.task_callback(name, &inputs, true, span, async |builder, registers| {
                let [out_low, out_high, in_low, in_high, status, completed] = *registers else { unreachable!() };
                let slot = builder.local_slots(&Ty::scalar(Scalar::U64)).0[0];
                builder.emit(InstKind::StoreLocal(slot, status));
                builder.pending_error = Some(PendingError::Exit(slot));
                let zero = builder.constant(Scalar::U32, 0).regs[0];
                let mut code = CompletionCode {
                    builder, packets: [[in_low, in_high], [out_low, out_high]],
                    zero, guards: Vec::new(),
                };
                let completion = Completion {
                    result, result_owns: u32::from(result.owns_resources()),
                    outputs: ir::dataflow::Span::field(outputs, |output| &output.location),
                    output: [out_low, out_high], completed, error_slot: slot,
                };
                let mut cursor = Cursor::default();
                let mut groups: [Vec<Inst>; 2] = Default::default();
                let mut empty = Vec::<Inst>::new();
                let mut output = std::mem::MaybeUninit::<InstKind>::uninit();
                loop {
                    let ir = Code {
                        ir: NativeEmitter::new(code.builder, output.as_mut_ptr()),
                        completed: &raw mut groups[0], owner: &raw mut groups[1],
                        empty: &raw mut empty, bytes: std::mem::size_of::<Vec<Inst>>(),
                        take: ir::dataflow::take_block, swap: swap_group,
                    };
                    let next = unsafe { resume_release(&mut cursor, completion, (&raw mut code).cast(), HOST, ir) };
                    let builder = unsafe { &mut *code.builder };
                    let world = builder.world;
                    match next.need {
                        Need::Value => unsafe {
                            let [low, high, ..] = cursor.words;
                            world.call(builder.drop_task_completion_value(
                                &*next.ty, [low, high], next.offset, span,
                            )).await
                        }?,
                        Need::Dataset => unsafe {
                            world.call(builder.drop_task_completion_dataset(
                                &*next.ty, &cursor.words, &code.guards, span,
                            )).await
                        }?,
                        Need::Complete => return Ok(()),
                    }
                }
            })).await }
        }
    }
}
mod model {
    use super::*;
    use crate::ir::properties::{FieldHost, FIELD_HOST};
    use std::{ffi::c_void, mem::{offset_of, take}, ptr};

    type Read = *const c_void;
    type Write = *mut c_void;
    type Payloads = Vec<Option<Box<Returned>>>;
    type Owner = owned_values::OwnedValuePayload;
    type Dataset = application::DataPayload;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Layout {
        owner_value: usize,
        owner_payloads: usize,
        owner_place: usize,
        data_root: usize,
        data_length: usize,
        data_place: usize,
        data_initialization: usize,
        data_residency: usize,
        data_prefixes: usize,
        data_count: usize,
        data_elements: usize,
        value_type: usize,
        value_registers: usize,
    }

    const LAYOUT: Layout = Layout {
        owner_value: offset_of!(Owner, value),
        owner_payloads: offset_of!(Owner, payloads),
        owner_place: offset_of!(Owner, place),
        data_root: offset_of!(Dataset, root),
        data_length: offset_of!(Dataset, length),
        data_place: offset_of!(Dataset, place),
        data_initialization: offset_of!(Dataset, initialization),
        data_residency: offset_of!(Dataset, residency),
        data_prefixes: offset_of!(Dataset, prefixes),
        data_count: offset_of!(Dataset, count),
        data_elements: offset_of!(Dataset, elements),
        value_type: offset_of!(Value, ty),
        value_registers: offset_of!(Value, regs),
    };

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct PayloadHost {
        count: unsafe extern "C" fn(Read) -> usize,
        child: unsafe extern "C" fn(Write, usize) -> Write,
        clear: unsafe extern "C" fn(Write, usize),
    }

    unsafe extern "C" fn child_count(payloads: Read) -> usize {
        unsafe { &*payloads.cast::<Payloads>() }.len()
    }
    unsafe extern "C" fn child(payloads: Write, index: usize) -> Write {
        let payloads = unsafe { &mut *payloads.cast::<Payloads>() };
        payloads[index].as_deref_mut().map_or(ptr::null_mut(), |value| ptr::from_mut(value).cast())
    }
    unsafe extern "C" fn source_child(payloads: Read, index: usize) -> Read {
        let payloads = unsafe { &*payloads.cast::<Payloads>() };
        payloads[index].as_deref().map_or(ptr::null(), |value| ptr::from_ref(value).cast())
    }
    unsafe extern "C" fn clear_child(payloads: Write, index: usize) {
        let payloads = unsafe { &mut *payloads.cast::<Payloads>() };
        payloads[index] = None;
    }
    const PAYLOADS: PayloadHost = PayloadHost { count: child_count, child, clear: clear_child };

    #[repr(C)]
    struct Component { word: u32, size: u32 }

    #[repr(u32)]
    enum Rebind { Projected, Moved, Storage }

    #[repr(C)]
    struct RebindHost {
        layout: Layout,
        payloads: PayloadHost,
        fields: FieldHost,
        component_count: unsafe extern "C" fn(Read) -> usize,
        component: unsafe extern "C" fn(Read, usize) -> Component,
        register: unsafe extern "C" fn(Read, usize) -> Reg,
        take_registers: unsafe extern "C" fn(Write, Write),
        clear_registers: unsafe extern "C" fn(Write),
        push_register: unsafe extern "C" fn(Write, Reg),
        set_register: unsafe extern "C" fn(Write, Reg),
        clear_place: unsafe extern "C" fn(Write),
        clear_initialization: unsafe extern "C" fn(Write),
        move_root: unsafe extern "C" fn(Write, Reg),
        capture_root: unsafe extern "C" fn(Write),
        capture_length: unsafe extern "C" fn(Write, Read),
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Translation { bindings: Read, stored: u32, element_residency: u32 }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct TranslateHost {
        layout: Layout,
        payloads: PayloadHost,
        bind_value: unsafe extern "C" fn(Write, Read, Read) -> u32,
        finish_value: unsafe extern "C" fn(Write, u32),
        capture_root: unsafe extern "C" fn(Write),
        capture_length: unsafe extern "C" fn(Write, Read),
        residency: unsafe extern "C" fn(Write, Read, Read),
        element_residency: unsafe extern "C" fn(Write, Read, Read),
        prefixes: unsafe extern "C" fn(Write, Read, Read),
        count: unsafe extern "C" fn(Write, Read),
        source_child: unsafe extern "C" fn(Read, usize) -> Read,
        elements: unsafe extern "C" fn(Write, Read, Translation, &TranslateHost),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.native_model::rebind_model"]
        fn rebind(value: Write, registers: Write, mode: Rebind, host: RebindHost);
        #[link_name = "bootstrap.native_model::translate_model"]
        fn translate(value: Write, model: Read, context: Translation, host: TranslateHost);
    }

    unsafe extern "C" fn component_count(ty: Read) -> usize {
        unsafe { &*ty.cast::<Ty>() }.components.len()
    }
    unsafe extern "C" fn component(ty: Read, index: usize) -> Component {
        let (scalar, word) = unsafe { &*ty.cast::<Ty>() }.components[index];
        Component { word, size: scalar.size() }
    }
    unsafe extern "C" fn register(registers: Read, index: usize) -> Reg {
        (unsafe { &*registers.cast::<Vec<Reg>>() })[index]
    }
    unsafe extern "C" fn take_registers(value: Write, input: Write) {
        unsafe { *value.cast::<Vec<Reg>>() = take(&mut *input.cast::<Vec<Reg>>()); }
    }
    unsafe extern "C" fn clear_registers(value: Write) {
        unsafe { &mut *value.cast::<Vec<Reg>>() }.clear();
    }
    unsafe extern "C" fn push_register(value: Write, reg: Reg) {
        unsafe { &mut *value.cast::<Vec<Reg>>() }.push(reg);
    }
    unsafe extern "C" fn set_register(value: Write, reg: Reg) {
        let registers = unsafe { &mut *value.cast::<Vec<Reg>>() };
        registers.clear();
        registers.push(reg);
    }
    unsafe extern "C" fn clear<T>(value: Write) {
        unsafe { *value.cast::<Option<T>>() = None; }
    }
    unsafe extern "C" fn move_root(value: Write, reg: Reg) {
        let value = unsafe { &mut *value.cast::<Value>() };
        let mut borrow = value.proof.view_borrow(0);
        if borrow.empty() {
            borrow.sources.insert(view::Source::Data(value.identity()));
        }
        unsafe { set_register(ptr::from_mut(&mut value.regs).cast(), reg); }
        value.proof = bounds::Proof::default().with_identity(ValueIdentity::Register(reg));
        value.proof.set_view_borrow(0, borrow);
    }
    unsafe extern "C" fn capture_root(value: Write) {
        let value = unsafe { &mut *value.cast::<Value>() };
        value.proof = bounds::Proof::capture(value);
    }
    unsafe extern "C" fn capture_length(length: Write, root: Read) {
        let root = unsafe { &*root.cast::<Value>() };
        let length = unsafe { &mut *length.cast::<Value>() };
        length.proof = bounds::Proof::capture(length)
            .with_domains(Domains::from([IndexDomain::ApplicationLength(root.identity())]));
    }
    const REBIND: RebindHost = RebindHost {
        layout: LAYOUT, payloads: PAYLOADS, fields: FIELD_HOST, component_count, component, register,
        take_registers, clear_registers, push_register, set_register, clear_place: clear::<Place>,
        clear_initialization: clear::<Position>, move_root, capture_root, capture_length,
    };

    fn rebind_with(value: &mut Returned, mut registers: Vec<Reg>, mode: Rebind) {
        unsafe { rebind(ptr::from_mut(value).cast(), ptr::from_mut(&mut registers).cast(), mode, REBIND); }
    }

    pub(in crate::check) fn rebind_model(value: &mut Returned, registers: Vec<Reg>) {
        rebind_with(value, registers, Rebind::Projected);
    }
    pub(in crate::check) fn rebind_moved_model(value: &mut Returned, registers: Vec<Reg>) {
        rebind_with(value, registers, Rebind::Moved);
    }
    pub(in crate::check) fn rebind_storage_value(value: &mut Returned, registers: Vec<Reg>) {
        rebind_with(value, registers, Rebind::Storage);
    }

    unsafe extern "C" fn bind_value(value: Write, model: Read, bindings: Read) -> u32 {
        let value = unsafe { &mut *value.cast::<Value>() };
        let model = unsafe { model.cast::<Value>().as_ref() };
        let proof = model.map_or(&value.proof, |original| &original.proof);
        value.proof = proof.at_call(unsafe { &*bindings.cast::<Bindings>() });
        if let Some(original) = model {
            value.constant.clone_from(&original.constant);
        }
        u32::from(value.constant.is_some())
    }
    unsafe extern "C" fn finish_value(value: Write, infer_constant: u32) {
        let value = unsafe { &mut *value.cast::<Value>() };
        if infer_constant != 0 {
            value.constant = value.proof.known_value(&value.ty);
        }
        value.uniform = false;
    }
    unsafe extern "C" fn at_call(value: Write, model: Read, bindings: Read) {
        let original = unsafe { &*model.cast::<residency::Residency>() };
        let next = original.at_call(unsafe { &*bindings.cast::<Bindings>() });
        unsafe { *value.cast::<residency::Residency>() = next; }
    }
    unsafe extern "C" fn element_indices(value: Write, model: Read, bindings: Read) {
        let original = unsafe { &*model.cast::<residency::Residency>() };
        let next = original.element_indices(unsafe { &*bindings.cast::<Bindings>() });
        unsafe { *value.cast::<residency::Residency>() = next; }
    }
    unsafe extern "C" fn translate_prefixes(value: Write, model: Read, bindings: Read) {
        let original = unsafe { &*model.cast::<prefix::Fields>() };
        let bindings = unsafe { &*bindings.cast::<Bindings>() };
        let next = original.iter().map(|(&word, fact)| (word, fact.at_call(bindings))).collect();
        unsafe { *value.cast::<prefix::Fields>() = next; }
    }
    unsafe extern "C" fn copy_count(value: Write, model: Read) {
        unsafe { *value.cast::<Option<u32>>() = *model.cast::<Option<u32>>(); }
    }
    unsafe extern "C" fn translate_elements(value: Write, model: Read, context: Translation, host: &TranslateHost) {
        let value = unsafe { &mut *value.cast::<application::ElementFacts>() };
        let model = unsafe { model.cast::<application::ElementFacts>().as_ref() };
        let bindings = unsafe { &*context.bindings.cast::<Bindings>() };
        let elements = match model { Some(model) => model.clone(), None => take(value) };
        *value = elements.map(
            &mut |mut element| {
                let scope = application::element_scope_bindings(bindings, element.register_count(), context.stored != 0);
                let local = Translation { bindings: ptr::from_ref(&scope).cast(), stored: 1, ..context };
                unsafe { translate(ptr::from_mut(element.as_mut()).cast(), ptr::null(), local, *host); }
                element
            },
            &mut |condition| condition.at_call(bindings),
        );
    }

    const TRANSLATE: TranslateHost = TranslateHost {
        layout: LAYOUT, payloads: PAYLOADS, bind_value, finish_value, capture_root, capture_length,
        residency: at_call, element_residency: element_indices, prefixes: translate_prefixes,
        count: copy_count, source_child, elements: translate_elements,
    };

    pub(in crate::check) fn translate_returned(value: &mut Returned, model: &Returned, bindings: &Bindings, stored: bool) {
        let context = Translation { bindings: ptr::from_ref(bindings).cast(), stored: u32::from(stored), element_residency: u32::from(stored) };
        unsafe { translate(ptr::from_mut(value).cast(), ptr::from_ref(model).cast(), context, TRANSLATE); }
    }
    pub(in crate::check) fn translate_in_place(value: &mut Returned, bindings: &Bindings, stored: bool) {
        let context = Translation { bindings: ptr::from_ref(bindings).cast(), stored: u32::from(stored), element_residency: 0 };
        unsafe { translate(ptr::from_mut(value).cast(), ptr::null(), context, TRANSLATE); }
    }
}
pub(super) use model::{rebind_model,rebind_moved_model,rebind_storage_value,translate_returned,translate_in_place};
use view_contracts::ModelOutput;
pub(crate) use view_contracts::ViewDependency;

type Units = BTreeMap<String, Option<Unit>>;
type InterruptedUnits = std::rc::Rc<std::cell::RefCell<Option<Units>>>;

#[derive(Default)]
pub(super) struct Module {
    pub(super) units: Units,
    signatures: crate::frontend::declarations::Directory<Arc<InstanceSignature>>,
    pub(super) resources: crate::application::Resources,
    programs: Vec<Option<PendingProgram>>,
    interrupted_units: Option<InterruptedUnits>,
}

impl Drop for Module {
    fn drop(&mut self) {
        if let Some(owner) = self.interrupted_units.take() {
            owner.replace(Some(std::mem::take(&mut self.units)));
        }
    }
}
struct PendingProgram {
    target: Target,
    program: Program,
    scopes: BTreeMap<usize, RangeContext>,
    deferred_source: Option<std::path::PathBuf>,
}

pub(crate) struct ModuleRange {
    target: Target,
    program: Program,
    scoped: BTreeSet<usize>,
    needs_frame: bool,
    deferred_source: Option<std::path::PathBuf>,
}

#[repr(u32)]
enum ContractQuery { ReadOnly, ReferenceWrites }

#[repr(u32)]
enum ContractEffectKind { End, Neutral, Ownership, Resource, Memory, Dataset, WrittenPosition }

#[repr(C)]
struct ContractEffect {
    kind: ContractEffectKind,
    access: Access,
    borrow: *const view::Borrow,
    when: *const bounds::Condition,
    written: *const bounds::Proof,
}

unsafe extern "C" fn next_contract_effect(context: *mut c_void) -> ContractEffect {
    use self::ContractEffectKind as Kind;
    use view_contracts::Access as Effect;

    let items = unsafe { &mut *context.cast::<std::collections::btree_set::Iter<'_, Effect>>() };
    let neutral = ContractEffect {
        kind: Kind::Neutral, access: Access::Value, borrow: std::ptr::null(),
        when: std::ptr::null(), written: std::ptr::null(),
    };
    match items.next() {
        None => ContractEffect { kind: Kind::End, ..neutral },
        Some(Effect::Resource { kind: view::Exclusion::Ownership, .. }) =>
            ContractEffect { kind: Kind::Ownership, ..neutral },
        Some(Effect::Resource { kind: view::Exclusion::Position(_), .. }) => neutral,
        Some(Effect::Resource { .. }) => ContractEffect { kind: Kind::Resource, ..neutral },
        Some(Effect::Memory { access, borrows, when }) =>
            ContractEffect { kind: Kind::Memory, access: *access, borrow: borrows, when, ..neutral },
        Some(Effect::Dataset { access, borrows, when, .. }) =>
            ContractEffect { kind: Kind::Dataset, access: *access, borrow: borrows, when, ..neutral },
        Some(Effect::Position { position, borrows, when }) => match &position.written {
            Some(written) => ContractEffect {
                kind: Kind::WrittenPosition, access: Access::Write, borrow: borrows, when, written,
            },
            None => neutral,
        },
        Some(Effect::Initialized { .. } | Effect::Stored { .. }) => neutral,
    }
}

#[repr(C)]
struct ContractReferenceBorrow {
    tree: *const c_void,
    stride: usize,
    has_input: u32,
    has_call: u32,
}

#[repr(u32)]
#[derive(Default)]
enum ContractReferenceKind {
    #[default]
    Other,
    ParameterStorage,
    ParameterPosition,
    DerivedPosition,
}

#[repr(C)]
#[derive(Default)]
struct ContractReferenceSource {
    kind: ContractReferenceKind,
    base_size: u32,
    words: usize,
    parts: usize,
    position: *const address::Origin,
    parent: *const view::Borrow,
}

#[repr(C)]
struct ContractReferenceWord {
    offset: u32,
    width: u32,
}

#[repr(C)]
struct ContractReferenceHost {
    borrow: unsafe extern "C" fn(*const view::Borrow) -> ContractReferenceBorrow,
    source: unsafe extern "C" fn(*const view::Source) -> ContractReferenceSource,
    word: unsafe extern "C" fn(*const address::Origin, usize) -> ContractReferenceWord,
}

unsafe extern "C" fn contract_reference_borrow(borrow: *const view::Borrow) -> ContractReferenceBorrow {
    let borrow = unsafe { &*borrow };
    let (tree, stride) = view::BorrowEdgeGroup::from(&borrow.sources).traversal();
    ContractReferenceBorrow {
        tree, stride,
        has_input: u32::from(!borrow.inputs.is_empty()),
        has_call: u32::from(!borrow.calls.is_empty()),
    }
}

unsafe extern "C" fn contract_reference_source(source: *const view::Source) -> ContractReferenceSource {
    use self::ContractReferenceKind as Kind;
    let source = unsafe { &*source };
    match source {
        view::Source::Parameter(ValueIdentity::ParameterStorage(_), _) =>
            ContractReferenceSource { kind: Kind::ParameterStorage, ..ContractReferenceSource::default() },
        view::Source::Position(origin) => {
            let (kind, parent) = match &origin.root {
                address::Root::Parameter(_) => (Kind::ParameterPosition, std::ptr::null()),
                address::Root::Derived(parent) => (Kind::DerivedPosition, std::ptr::from_ref(parent)),
                _ => (Kind::Other, std::ptr::null()),
            };
            ContractReferenceSource {
                kind, base_size: origin.base.size, words: origin.words.len(), parts: origin.layout.parts.len(),
                position: std::ptr::from_ref(origin.as_ref()), parent,
            }
        }
        _ => ContractReferenceSource::default(),
    }
}

unsafe extern "C" fn contract_reference_word(position: *const address::Origin, index: usize) -> ContractReferenceWord {
    let position = unsafe { &*position };
    ContractReferenceWord { offset: position.words[index], width: position.layout.parts[index].0.size() }
}

unsafe extern "C" {
    #[link_name = "bootstrap.call_execution::classify_contract_access"]
    fn classify_contract_access(
        context: *mut c_void,
        query: ContractQuery,
        next: unsafe extern "C" fn(*mut c_void) -> ContractEffect,
        reference: ContractReferenceHost,
    ) -> bool;

    #[link_name = "bootstrap.call_execution::project_contract_memory"]
    fn project_contract_memory(
        effects: *mut c_void,
        next: unsafe extern "C" fn(*mut c_void) -> ContractEffect,
        written_values: bool,
        output: *mut c_void,
        project: unsafe extern "C" fn(*mut c_void, ContractEffect) -> bool,
    ) -> bool;
}

fn project_contract_writes<F: FnMut(ContractEffect) -> bool>(
    access: &BTreeSet<view_contracts::Access>,
    written_values: bool,
    mut project: F,
) -> bool {
    unsafe extern "C" fn write<F: FnMut(ContractEffect) -> bool>(output: *mut c_void, effect: ContractEffect) -> bool {
        (unsafe { &mut *output.cast::<F>() })(effect)
    }

    let mut effects = access.iter();
    unsafe {
        project_contract_memory(
            std::ptr::from_mut(&mut effects).cast(), next_contract_effect, written_values,
            std::ptr::from_mut(&mut project).cast(), write::<F>,
        )
    }
}

fn contract_access(access: Option<&BTreeSet<view_contracts::Access>>, query: ContractQuery) -> bool {
    access.is_some_and(|access| {
        let mut items = access.iter();
        let reference = ContractReferenceHost {
            borrow: contract_reference_borrow, source: contract_reference_source, word: contract_reference_word,
        };
        unsafe {
            classify_contract_access(std::ptr::from_mut(&mut items).cast(), query, next_contract_effect, reference)
        }
    })
}

impl Module {
    fn access(&self, name: &str) -> Option<&BTreeSet<view_contracts::Access>> {
        self.units.get(name)?.as_ref()?.contract.view_access.as_ref()
    }

    pub(super) fn read_only(&self, name: &str) -> bool {
        contract_access(self.access(name), ContractQuery::ReadOnly)
    }

    fn effect_access(&self, world: &World, name: &str) -> Result<Option<&BTreeSet<view_contracts::Access>>> {
        let Some(unit) = self.units.get(name).and_then(Option::as_ref) else { return Ok(None); };
        if let Some(pending) = &unit.module_view {
            let outcome = pending.get_or_init(|| view_work(&self.units, Some(name)).unwrap().solve(&world.worker));
            return match outcome {
                Ok(outputs) => Ok(Some(&outputs[0].1.interface.access)),
                Err(error) => Err(error.clone()),
            };
        }
        Ok(unit.contract.view_access.as_ref())
    }

    pub(super) fn effect_read_only(&self, world: &World, name: &str) -> Result<bool> {
        Ok(contract_access(self.effect_access(world, name)?, ContractQuery::ReadOnly))
    }

    pub(super) fn effect_writes_only_references(&self, world: &World, name: &str) -> Result<bool> {
        Ok(contract_access(self.effect_access(world, name)?, ContractQuery::ReferenceWrites))
    }
    fn reference_read_only(&self,name:&str)->bool {
        fn read_only(borrow:&view::Borrow)->bool {
            !borrow.empty()&&borrow.inputs.is_empty()&&borrow.calls.is_empty()&&borrow.sources.iter().all(|source|match source {
                view::Source::Position(origin)=>!origin.writable,
                view::Source::Inactive=>true,
                _=>false,
            })
        }
        fn returned_read_only(model:&Returned)->bool {
            model.view_value().is_none_or(|value|value.proof.addresses.iter().flatten().all(|identity|match identity {
                address::Identity::Storage(borrow)=>read_only(borrow),
                _=>true,
            })&&value.ty.borrow_fields().into_iter().filter(|(_,ty)|ty.is_address()).all(|(word,_)| {
                let component=value.ty.components.iter().position(|(_,at)|*at==word).unwrap();
                read_only(&value.proof.view_borrow(component))
            }))&&match model {
                Returned::Dataset(data)=>data.elements.known().is_some_and(returned_read_only),
                Returned::OwnedValue(value)=>value.payloads.iter().flatten().all(|payload|returned_read_only(payload)),
                _=>true,
            }
        }
        self.read_only(name)&&self.units[name].as_ref().unwrap().contract.returned.as_ref().is_none_or(returned_read_only)
    }
    pub(super) fn writes_only_references(&self, name: &str) -> bool {
        contract_access(self.access(name), ContractQuery::ReferenceWrites)
    }

    #[inline(never)]
    fn declare(&mut self, name: &str) -> bool {
        if self.units.contains_key(name) {
            return false;
        }
        self.units.insert(name.to_owned(), None);
        true
    }
}
impl Contract {
    fn residency_dependencies(&self) -> BTreeSet<String> {
        residency::dependencies(&self.residency, self.returned.iter().chain(self.written.iter().flatten()))
    }

    fn module_output(mut self) -> Self {
        // The module header owns ordinary value guarantees. Resource and
        // borrowed results still carry the relations needed to use the value.
        if let Some(Returned::Value(value)) = &self.returned
            && !value.ty.contains_borrows()
            && !value.ty.owns_resources()
            && !value.ty.is_c_function()
            && !self.requires.iter().any(|(kind, predicate)| {
                *kind == ContractKind::Ensures && !matches!(predicate, ContractPredicate::Memory(_))
            })
        {
            self.returned = None;
        }
        self
    }
}


pub(super) struct Unit {
    context: Option<CheckedContext>,
    function: Option<FunctionBody>,
    pub(super) contract: Contract,
    source: Source,
    span: Span,
    module: String,
    input_access: Vec<Access>,
    c_abi: bool,
    residency: residency::Inputs,
    view_model: view_contracts::Function,
    module_view: Option<std::sync::OnceLock<Result<ViewOutputs>>>,
}
#[derive(Clone, Copy, PartialEq, Eq)]
enum ViewDemand {
    Caller,
    ModuleOutput,
}

async fn declaration(
    world: &World,
    instance: &crate::generics::Instance,
    mut functions: Module,
    demand: ViewDemand,
) -> Result<Module> {
    if !functions.declare(&instance.name) {
        if demand == ViewDemand::Caller && functions.units[&instance.name].as_ref()
            .is_some_and(|unit| unit.module_view.is_some())
        {
            resolve_views(world, &mut functions, Some(&instance.name))?;
        }
        return Ok(functions);
    }
    if let Some(definitions) = &instance.definition.compiled {
        return compiled_declaration(instance, definitions.get(&instance.name).map(Vec::as_slice), functions);
    }
    let target=match instance.definition.function.target(){Target::Compute=>Target::Cpu,target=>target};
    let checked=unsafe { world.call(checked_function(world,instance,target,Some(application::Context::default()),functions)).await }?;
    let lexical = LexicalScope::Function(instance.clone());
    let c_abi = instance.definition.function.c_abi();
    match demand {
        ViewDemand::Caller => finish_declaration(world, &lexical, c_abi, checked),
        ViewDemand::ModuleOutput => {
            let (name, mut module) = prepare_declaration(&lexical, c_abi, checked);
            module.units.get_mut(&name).unwrap().as_mut().unwrap().module_view = Some(Default::default());
            Ok(module)
        },
    }
}

#[inline(never)]
fn compiled_declaration(
    instance: &crate::generics::Instance,
    bytes: Option<&[u8]>,
    mut functions: Module,
) -> Result<Module> {
    use crate::module::codec::Decode;
    let bytes = bytes.ok_or_else(|| Diagnostic {
        source: instance.definition.source.clone(),
        span: instance.definition.function.span(),
        code: "B270",
        message: format!("已编译模块没有原生实例 {}", instance.name),
    })?;
    let contract = Contract::from_bytes(bytes).map_err(|error| Diagnostic {
        source: instance.definition.source.clone(),
        span: instance.definition.function.span(),
        code: "B270",
        message: format!("模块函数接口错误：{error}"),
    })?;
    functions.units.insert(
        instance.name.clone(),
        Some(Unit {
            source: instance.definition.source.clone(),
            span: instance.definition.function.span(),
            module: instance.definition.module.clone(),
            input_access: instance.definition.function.params().iter().map(|parameter|parameter.access()).collect(),
            context: None,
            function: None,
            contract,
            c_abi: instance.definition.function.c_abi(),
            residency: residency::Inputs::default(),
            view_model: view_contracts::Function::default(),
            module_view: None,
        }),
    );
    Ok(functions)
}

#[inline(never)]
fn finish_declaration(
    world: &World, lexical: &LexicalScope, c_abi: bool, checked: Box<CheckedFunction>,
) -> Result<Module> {
    let (name, mut functions) = prepare_declaration(lexical, c_abi, checked);
    resolve_views(world, &mut functions, Some(&name))?;
    Ok(functions)
}

fn prepare_declaration(
    lexical: &LexicalScope, c_abi: bool, mut checked: Box<CheckedFunction>,
) -> (String, Module) {
    let residency=checked.residency;
    let mut functions = checked.functions;
    let function = checked.body;
    let name=function.name.clone();
    let contract = Contract {
        fallible: false,
        parameters: function.parameters.clone(),
        result: function.result.clone(),
        inputs: checked.inputs,
        element_inputs:std::mem::take(&mut checked.view_model.element_inputs),
        returned: checked.returned,
        written: checked.written,
        requires: checked.contracts,
        target: checked.context.program.target,
        frame: false,
        domain: None,
        residency: residency::Contract::default(),
        view_access:None,
        initialization:checked.initialization,
    };
    functions.units.insert(
        name.clone(),
        Some(Unit {
            source: lexical.source().clone(),
            span: lexical.span(),
            module: lexical.module().to_owned(),
            input_access: lexical.parameters().map(|parameter|parameter.access()).collect(),
            context: Some(checked.context),
            function: Some(function),
            contract,
            c_abi,
            residency,
            view_model: checked.view_model,
            module_view: None,
        }),
    );
    (name, functions)
}
#[derive(Clone)]
pub(super) struct TaskCompletionOutput {
    pub result:Ty,
    pub layout:Ty,
    pub task_components:std::sync::OnceLock<Vec<usize>>,
    pub slots:Vec<usize>,
    pub task:view::Borrow,
    pub parent:Option<(Arc<TaskCompletionOutput>,usize)>,
    pub span:Span,
}
impl TaskCompletionOutput {
    pub(super) fn payload_source(&self,builder:&mut Builder<'_>,word:u32)->Reg {
        let slot=task_callbacks::completion_payload_slot(&self.layout,&self.slots,word);
        let reg=builder.reg(Scalar::U32);
        builder.emit(InstKind::LoadLocal(reg,slot));
        reg
    }

    fn return_source(&self,builder:&mut Builder<'_>,component:usize)->Reg {
        let components=self.task_components.get_or_init(||self.result.task_components());
        let slot=task_callbacks::completion_return_slot(&self.slots,&self.result,components,component);
        let reg=builder.reg(Scalar::U32);
        builder.emit(InstKind::LoadLocal(reg,slot));
        reg
    }

    fn selected_task(&self,builder:&mut Builder<'_>)->view::Borrow {
        completion_sources::select_nested_task(builder,self)
    }

    fn value(&self,builder:&mut Builder<'_>)->Value {
        let regs=read_task_completion(builder,&self.result,self.result.components.len(),&self.slots,None);
        Value{ty:self.result.clone(),regs,proof:bounds::Proof::default(),literal:false,uniform:false,constant:None}
    }
    pub(super) fn has_owned_outputs(&self)->bool {
        self.task.sources.iter().any(|source|matches!(source,view::Source::Task{guards,completions,..} if !guards.is_empty()||!completions.is_empty()))
    }
    pub(super) async fn complete_inputs(&self,builder:&mut Builder<'_>,inputs:&[view::TaskInputCompletion])->Result<()> {
        let (base,_)=self.layout.task_completion_payload();
        unsafe { builder.world.call(builder.complete_task_input_slots(inputs,&self.layout,&self.slots,base,self.span)).await }
    }
    pub(super) async fn complete_if_ready(&self,builder:&mut Builder<'_>)->Result<()> {
        let status=builder.reg(Scalar::U32);
        builder.emit(InstKind::LoadLocal(status,self.slots[0]));
        let test=|builder:&mut Builder<'_>,op,expected| {
            let value=builder.constant(Scalar::U32,Bits::from(expected)).regs[0];
            let reg=builder.reg(Scalar::Bool);
            builder.emit(InstKind::Binary{dst:reg,op:BinaryOp::Compare(op),a:status,b:value});
            Value{ty:Ty::scalar(Scalar::Bool),regs:vec![reg],proof:bounds::Proof::default(),literal:false,uniform:false,constant:None}
        };
        let ready=test(builder,Comparison::NotEqual,Ty::TASK_COMPLETION_PENDING);
        unsafe { builder.world.call(builder.conditional_blocks(ready,async |builder| {
            let task=self.selected_task(builder);
            let success=test(builder,Comparison::Equal,Ty::TASK_COMPLETION_SUCCESS);
            let result=self.value(builder);
            unsafe { builder.world.call(builder.complete_task_owned_places(&task,|_,_|Some(result.clone()),Some(&success),
                async |builder,inputs|unsafe { builder.world.call(self.complete_inputs(builder,inputs)).await },self.span)).await }
        },async |_|Ok(()),self.span)).await }
    }
}
use application::{task_argument_slots, task_completion_parameters};
pub(in crate::check) use task_callbacks::{initialize_task_completion, read_task_completion, task_input_slots};

mod completion_sources {
    use super::*;
    use crate::ir::scalar_ranges::BitRange;

    #[repr(C)]
    struct SourceRanges {
        records: *const BitRange,
        count: usize,
    }
    #[repr(C)]
    struct ReturnHost {
        ranges: unsafe extern "C" fn(*const c_void, usize) -> SourceRanges,
        active: unsafe extern "C" fn(*const c_void, usize) -> u32,
        begin: unsafe extern "C" fn(*mut c_void, usize),
        restrict: unsafe extern "C" fn(*mut c_void, Reg, u32),
        publish: unsafe extern "C" fn(*mut c_void),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.task_sources::select_task_return_groups"]
        fn b_select_task_return_groups(count: usize, context: *mut c_void, origin: Reg, host: ReturnHost, code: NativeEmitter) -> u32;
    }

    pub(super) fn select_task_return_groups(builder: &mut Builder<'_>, origin: Reg,
        alternatives: Vec<(view::Borrow, bounds::ScalarRanges)>) -> Option<view::Borrow> {
        struct Selection<'a> {
            alternatives: &'a [(view::Borrow, bounds::ScalarRanges)],
            candidate: view::Borrow,
            selected: view::Borrow,
        }
        unsafe extern "C" fn ranges(context: *const c_void, index: usize) -> SourceRanges {
            let state = unsafe { &*context.cast::<Selection<'_>>() };
            let values = state.alternatives[index].1.records();
            SourceRanges { records: values.as_ptr(), count: values.len() }
        }
        unsafe extern "C" fn active(context: *const c_void, index: usize) -> u32 {
            let state = unsafe { &*context.cast::<Selection<'_>>() };
            u32::from(state.alternatives[index].0.active())
        }
        unsafe extern "C" fn begin(context: *mut c_void, index: usize) {
            let state = unsafe { &mut *context.cast::<Selection<'_>>() };
            state.candidate = state.alternatives[index].0.clone();
        }
        unsafe extern "C" fn restrict(context: *mut c_void, control: Reg, present: u32) {
            let state = unsafe { &mut *context.cast::<Selection<'_>>() };
            state.candidate = std::mem::take(&mut state.candidate).restricted_by(&bounds::Clause::task_control(control, present != 0));
        }
        unsafe extern "C" fn publish(context: *mut c_void) {
            let state = unsafe { &mut *context.cast::<Selection<'_>>() };
            let candidate = std::mem::take(&mut state.candidate);
            state.selected.merge_paths(std::borrow::Cow::Owned(candidate), None, None, &mut None);
        }
        let mut state = Selection { alternatives: &alternatives,
            candidate: view::Borrow::default(), selected: view::Borrow::default() };
        let mut output = std::mem::MaybeUninit::uninit();
        let code = NativeEmitter::new(builder, output.as_mut_ptr());
        let host = ReturnHost { ranges, active, begin, restrict, publish };
        let selected = unsafe {
            b_select_task_return_groups(alternatives.len(), ptr::from_mut(&mut state).cast(), origin, host, code)
        };
        (selected != 0).then_some(state.selected)
    }

    #[repr(C)]
    struct CompletionParent {
        output: *const TaskCompletionOutput,
        component: usize,
    }

    #[repr(C)]
    struct NestedTaskHost {
        parent: unsafe extern "C" fn(*const TaskCompletionOutput) -> CompletionParent,
        root: unsafe extern "C" fn(*mut c_void, *const TaskCompletionOutput),
        project: unsafe extern "C" fn(*mut c_void, CompletionParent),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.task_sources::replay_nested_task"]
        fn replay_nested_task(output: *const TaskCompletionOutput, context: *mut c_void, host: NestedTaskHost);
    }

    pub(super) fn select_nested_task(builder: &mut Builder<'_>, output: &TaskCompletionOutput) -> view::Borrow {
        struct Selection<'a, 'b> {
            builder: &'a mut Builder<'b>,
            task: view::Borrow,
        }

        unsafe extern "C" fn parent(output: *const TaskCompletionOutput) -> CompletionParent {
            match &unsafe { &*output }.parent {
                Some((parent, component)) => CompletionParent { output: Arc::as_ptr(parent), component: *component },
                None => CompletionParent { output: ptr::null(), component: 0 },
            }
        }

        unsafe extern "C" fn root(context: *mut c_void, output: *const TaskCompletionOutput) {
            let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
            state.task = unsafe { &*output }.task.clone();
        }

        unsafe extern "C" fn project(context: *mut c_void, parent: CompletionParent) {
            let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
            let output = unsafe { &*parent.output };
            let part = parent.component;
            let task = state.task.task_projection(view::TaskProjection::Returned(part, None));
            let origin = output.return_source(state.builder, part);
            state.task = state.builder.bind_work_task_return_sources(&task, part, origin, 0,
                &|builder, word| output.payload_source(builder, word));
        }

        let mut state = Selection { builder, task: view::Borrow::default() };
        let host = NestedTaskHost { parent, root, project };
        unsafe { replay_nested_task(output, ptr::from_mut(&mut state).cast(), host) };
        state.task
    }

    pub(super) fn formal_completion_source(task: &view::Borrow) -> Option<TaskCompletionSource> {
        if !task.inputs.is_empty() || !task.calls.is_empty() || !task.reads.is_empty() { return None; }
        let mut sources = task.sources.iter();
        let source = sources.next()?;
        if sources.next().is_some() { return None; }
        completion_source(source)
    }

    fn completion_source(source: &view::Source) -> Option<TaskCompletionSource> {
        match source {
            view::Source::Parameter(ValueIdentity::Register(input), _) => Some(TaskCompletionSource::Input(*input)),
            view::Source::TaskOutput { projection: view::TaskProjection::Returned(component,
                Some(ValueIdentity::TaskCompletion(parent, _))), .. } => Some(TaskCompletionSource::Returned(*parent, *component)),
            _ => None,
        }
    }

    #[repr(u32)]
    enum ReplaySourceKind { Unknown, Input, Returned }

    #[repr(C)]
    struct ReplaySource { input: usize, component: usize, kind: ReplaySourceKind }

    impl From<Option<TaskCompletionSource>> for ReplaySource {
        fn from(source: Option<TaskCompletionSource>) -> Self {
            match source {
                Some(TaskCompletionSource::Input(input)) => Self { input, component: 0, kind: ReplaySourceKind::Input },
                Some(TaskCompletionSource::Returned(input, component)) => Self { input, component, kind: ReplaySourceKind::Returned },
                None => Self { input: 0, component: 0, kind: ReplaySourceKind::Unknown },
            }
        }
    }

    #[repr(C)]
    pub(super) struct ReplaySlot {
        source: ReplaySource,
        pub(super) input: usize,
        pub(super) read: u32,
        pub(super) covered: u32,
    }

    #[repr(C)]
    struct ReplayGuard { source: ReplaySource, words: *const c_void, count: usize }

    #[repr(C)]
    struct ReplayWord { input: usize, local: u32 }

    pub(super) struct CallReplays {
        pub(super) slots: Vec<ReplaySlot>,
        pub(super) guards: Vec<usize>,
    }

    #[repr(C)]
    struct ReplayHost {
        next: unsafe extern "C" fn(*mut c_void) -> ReplayGuard,
        word: unsafe extern "C" fn(*const c_void, usize) -> ReplayWord,
        select: unsafe extern "C" fn(*mut c_void, usize),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.task_parameters::plan_call_replays"]
        fn b_plan_call_replays(slots: *mut ReplaySlot, slot_count: usize, context: *mut c_void, host: ReplayHost);
    }

    pub(super) fn plan_call_replays<'a, I>(
        slots: &BTreeMap<usize,(Arc<TaskCompletionOutput>,TaskCompletionSource)>, guards: I,
    ) -> CallReplays
    where I: Iterator<Item=(&'a [Option<ValueIdentity>],Option<TaskCompletionSource>)> {
        struct Guards<I> { iter: I, selected: Vec<usize> }
        unsafe extern "C" fn next<'a, I>(context: *mut c_void) -> ReplayGuard
        where I: Iterator<Item=(&'a [Option<ValueIdentity>],Option<TaskCompletionSource>)> {
            let state = unsafe { &mut *context.cast::<Guards<I>>() };
            match state.iter.next() {
                Some((words, source)) => ReplayGuard { source: source.into(), words: words.as_ptr().cast(), count: words.len() },
                None => ReplayGuard { source: None.into(), words: ptr::null(), count: 0 },
            }
        }
        unsafe extern "C" fn word(words: *const c_void, index: usize) -> ReplayWord {
            match unsafe { *words.cast::<Option<ValueIdentity>>().add(index) } {
                Some(ValueIdentity::TaskCompletion(input, _)) => ReplayWord { input, local: 1 },
                _ => ReplayWord { input: 0, local: 0 },
            }
        }
        unsafe extern "C" fn select<I>(context: *mut c_void, slot: usize) {
            unsafe { &mut *context.cast::<Guards<I>>() }.selected.push(slot);
        }
        let mut slots: Vec<_> = slots.iter().map(|(&input, (_, source))| ReplaySlot {
            source: Some(*source).into(), input, read: 0, covered: 0,
        }).collect();
        let mut guards = Guards { iter: guards, selected: Vec::new() };
        unsafe {
            b_plan_call_replays(slots.as_mut_ptr(), slots.len(), ptr::from_mut(&mut guards).cast(),
                ReplayHost { next: next::<I>, word, select: select::<I> });
        }
        CallReplays { slots, guards: guards.selected }
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CompletionAddress { low: Reg, high: Reg }

    impl CompletionAddress {
        const EMPTY: Self = Self { low: 0, high: 0 };

        fn words(self) -> [Reg; 2] { [self.low, self.high] }
    }

    #[repr(u32)]
    enum DestinationCandidateKind { End, Ready, Unavailable }

    #[repr(u32)]
    enum DestinationKind { Missing, Single, Selected }

    #[repr(C)]
    struct DestinationCandidate { source: ReplaySource, location: CompletionAddress, kind: DestinationCandidateKind }

    #[repr(C)]
    struct CompletionDestination { location: CompletionAddress, kind: DestinationKind }



    unsafe extern "C" {
        #[link_name = "bootstrap.task_parameters::choose_task_completion"]
        fn choose_task_completion(context: *mut c_void, task: Reg, code: NativeEmitter,
            next: unsafe extern "C" fn(*mut c_void) -> DestinationCandidate) -> CompletionDestination;
    }

    impl Builder<'_> {
        pub(in crate::check) fn task_completion_destination(&mut self, task: Reg, result: &Ty,
            sources: &view::Borrow) -> Option<([Reg; 2], Option<Reg>)> {
            if sources.inputs.entries().any(|(_, when)| self.path.overlaps(&when))
                || sources.calls.entries().any(|(_, when)| self.path.overlaps(&when))
                || sources.reads.entries().any(|(_, when)| self.path.overlaps(&when)) {
                return None;
            }

            struct Selection<'a, 'b, I> { builder: *mut Builder<'b>, result: &'a Ty, sources: I }

            unsafe extern "C" fn next<'a, I>(context: *mut c_void) -> DestinationCandidate
            where I: Iterator<Item=(&'a view::Source, bounds::Clause)> {
                let state = unsafe { &mut *context.cast::<Selection<'_, '_, I>>() };
                let builder = unsafe { &mut *state.builder };
                let mut candidate = DestinationCandidate { source: None.into(), location: CompletionAddress::EMPTY,
                    kind: DestinationCandidateKind::End };
                let Some((source, _)) = state.sources.find(|(_, when)| builder.path.overlaps(when)) else {
                    return candidate;
                };
                candidate.kind = DestinationCandidateKind::Unavailable;
                if let Some(identity) = completion_source(source)
                    && let Some([low, high]) = builder.task_completion(identity, state.result) {
                    candidate.source = Some(identity).into();
                    candidate.location = CompletionAddress { low, high };
                    candidate.kind = DestinationCandidateKind::Ready;
                }
                candidate
            }

            fn select_destination<'a, I>(mut state: Selection<'_, '_, I>, task: Reg) -> CompletionDestination
            where I: Iterator<Item=(&'a view::Source, bounds::Clause)> {
                let mut instruction = std::mem::MaybeUninit::uninit();
                let code = NativeEmitter::new(state.builder, instruction.as_mut_ptr());
                unsafe { choose_task_completion(ptr::from_mut(&mut state).cast(), task, code, next::<I>) }
            }

            let output = select_destination(Selection { builder: self, result, sources: sources.sources.entries() }, task);
            match output.kind {
                DestinationKind::Missing => None,
                DestinationKind::Single => Some((output.location.words(), Some(output.location.low))),
                DestinationKind::Selected => Some((output.location.words(), None)),
            }
        }
    }
}

pub(super) async fn check(world: &World, instance: &crate::generics::Instance) -> Result<()> {
    let mut functions = unsafe { world.call(declaration(world, instance, Module::default(), ViewDemand::Caller)).await }?;
    unsafe { world.call(lower_module_failures(world,&mut functions,&mut [])).await }?;
    resolve_residencies(world, &mut functions, None)
}
pub(super) struct InstanceSignature {
    pub(super) parameters: Vec<Param>,
    result: std::sync::OnceLock<TypeName>,
}

impl InstanceSignature {
    pub(super) fn new(parameters: Vec<Param>) -> Self {
        Self { parameters, result: std::sync::OnceLock::new() }
    }

    pub(super) async fn result(&self, world: &World, instance: &crate::generics::Instance) -> Result<&TypeName> {
        if let Some(result) = self.result.get() { return Ok(result); }
        let declaration = &instance.definition;
        let result = unsafe { world.call(instance.bindings.type_name(
            world, &declaration.function.result(), (&declaration.source, &declaration.module, &declaration.imports),
            declaration.function.span(),
        )).await }?;
        Ok(self.result.get_or_init(|| result))
    }
}

impl Module {
    pub(super) fn publish_signature(&mut self, name: &str, signature: &Arc<InstanceSignature>) {
        self.signatures.insert(name, signature.clone());
    }
}

struct CallSignature<'a> {
    parameters:&'a [Param],
    result:&'a TypeName,
    contract:outputs::Contract<'a>,
    lexical:&'a LexicalScope,
    kind:FunctionKind,
    execution:crate::frontend::Requirement,
    c_abi:bool,
}
impl Builder<'_> {
    pub(super) async fn native_declaration(&mut self, instance: &crate::generics::Instance) -> Result<()> {
        if let Some(definitions) = &instance.definition.compiled {
            if self.functions.declare(&instance.name) {
                self.functions = compiled_declaration(instance,
                    definitions.get(&instance.name).map(Vec::as_slice), std::mem::take(&mut self.functions))?;
            }
            return Ok(());
        }
        self.functions = unsafe { self.world.call(declaration(self.world, instance, std::mem::take(&mut self.functions), ViewDemand::Caller)).await }?;
        Ok(())
    }
    pub(super) async fn native_function(
        &mut self,
        instance: crate::generics::Instance,
        args: Vec<Argument>,
        span: Span,
        generated_origin: Option<Arc<GeneratedOrigin>>,
        syntax: Option<&Expressions>,
        launch: Option<Value>,
    ) -> Result<Option<Returned>> {
        if instance.definition.function.target() == Target::Gpu {
            return self.fail(span, "B161", "普通 CPU 调用不能改变函数声明的实际目标");
        }
        unsafe { self.world.call(self.native_declaration(&instance)).await }?;
        let signature = match self.functions.signatures.get(&instance.name).cloned() {
            Some(signature) => signature,
            None => {
                let mut parameters = Vec::new();
                for parameter in instance.parameters(self.world) {
                    parameters.push(unsafe { self.world.call(parameter).await }?);
                }
                let signature = Arc::new(InstanceSignature::new(parameters));
                self.functions.publish_signature(&instance.name, &signature);
                signature
            }
        };
        let result = unsafe { self.world.call(signature.result(self.world, &instance)).await }?;
        let d = &instance.definition;
        let lexical = LexicalScope::Function(instance.clone());
        unsafe { self.world.call(self.native_call(&instance.name, CallSignature { parameters: &signature.parameters, result, contract: (&instance).into(),
            lexical:&lexical,kind:d.function.kind(),execution:d.execution,c_abi:d.function.c_abi()},args,span,generated_origin,syntax,launch)).await }
    }
    async fn drop_task_completion_value(&mut self, ty: &Ty, address: [Reg; 2], offset: u32, span: Span) -> Result<()> {
        let mut model = unsafe { self.world.call(self.template_returned(Value {
            ty: ty.clone(), regs: (0..ty.components.len()).collect(), proof: bounds::Proof::default(),
            uniform: false, literal: false, constant: None,
        }, true)).await }?;
        owned_borrows::each_data(&mut model, &mut Vec::new(), &mut |data, _| data.residency = residency::Residency::cpu());
        owned_borrows::set_storage(&mut model, Place::Reference {
            ty: ty.clone(), address: ReferenceAddress::Contiguous(address), scope: None,
            words: ty.components.iter().map(|&(_, word)| offset + word).collect(), access: Access::InOut,
        });
        unsafe { self.world.call(self.drop_owned_tree_with(model, &view::Borrow::default(), span, Self::drop_task_owned_dataset)).await }
    }

    pub(super) async fn drop_task_completion_element(&mut self, place: &Place, span: Span) -> Result<()> {
        let ty = place.ty();
        let name = crate::generics::key(&format!("{}::@task_element_cleanup", self.scope.module()), [ty.name.as_str()], &[]);
        let pointer = Ty::vector(Scalar::U32, 2);
        if self.functions.declare(&name) {
            let inputs = [("position", pointer.clone()), ("status", Ty::scalar(Scalar::U64))];
            unsafe { self.world.call(self.task_callback(name.clone(), &inputs, true, span, async |builder, registers| {
                let [low, high, status] = *registers else { unreachable!() };
                let slot = builder.local_slots(&Ty::scalar(Scalar::U64)).0[0];
                builder.emit(InstKind::StoreLocal(slot, status));
                builder.pending_error = Some(PendingError::Exit(slot));
                unsafe { builder.world.call(builder.drop_task_completion_value(ty, [low, high], 0, span)).await }?;
                let error = builder.reg(Scalar::U64);
                builder.emit(InstKind::LoadLocal(error, slot));
                builder.emit(InstKind::Raise(error));
                Ok(())
            })).await }?;
        }
        let address = self.call_reference(place, Access::Read, false, span)?;
        let position = self.reg(Scalar::U64);
        self.emit(InstKind::PositionAddress { dst: position, address });
        let shift = self.constant(Scalar::U64, 32).regs[0];
        let upper = self.reg(Scalar::U64);
        self.emit(InstKind::Binary { dst: upper, op: BinaryOp::ShiftRightLogical, a: position, b: shift });
        let low = self.reg(Scalar::U32);
        let high = self.reg(Scalar::U32);
        self.emit(InstKind::Cast { dst: low, src: position });
        self.emit(InstKind::Cast { dst: high, src: upper });
        let frame = self.application_frame(span)?;
        let slot = self.pending_error.unwrap().slot();
        let status = self.reg(Scalar::U64);
        self.emit(InstKind::LoadLocal(status, slot));
        let error = self.reg(Scalar::U64);
        let value = |ty, values| CallArgument::Value { ty, values, origin: None, dataset_borrow: None };
        self.emit(InstKind::Call(ir::Call {
            target: CallTarget::Defined(name), failure: None, error: Some(error),
            arguments: vec![application::argument(frame), value(pointer, vec![low, high]),
                value(Ty::scalar(Scalar::U64), vec![status])],
            memory: Vec::new(), memory_use: None, result: None, values: Vec::new(),
        }));
        self.emit(InstKind::StoreLocal(slot, error));
        Ok(())
    }

    async fn native_dataset_shape(&self,param:&Param,definition:outputs::Contract<'_>,count:Option<u32>,span:Span)->Result<()>{
        if param.ty.count.is_some()&&unsafe { self.world.call(self.world.shape(&param.ty.count,&definition.source,param.span,&definition.module,&definition.imports)).await }?!=count{
            return self.fail(span,"B167","调用方没有声明函数需要的数据形状");
        }
        Ok(())
    }
    #[inline(never)]
    pub(super) fn native_call_memory(
        &self, name: &str, arguments: &BTreeMap<ValueIdentity, bounds::Proof>,
        written_values: bool, local_parameter: impl Fn(usize) -> bool,
    ) -> Option<Vec<(view::Borrow, Access, Option<bounds::Proof>)>> {
        let access = self.functions.access(name)?;
        let mut memory = Vec::new();
        let complete = project_contract_writes(access, written_values, |effect| {
            let (borrows, when, written) = unsafe { (&*effect.borrow, &*effect.when, effect.written.as_ref()) };
            let path = when.projected_case(true, arguments);
            if !path.possible() { return true; }
            if borrows.content_inputs() { return false; }
            let borrow = borrows.map_sources_at_call(arguments, |source, _| match &source {
                view::Source::Position(origin) if matches!(&origin.root, address::Root::Parameter(parameter) if local_parameter(*parameter)) =>
                    view::Borrow::default(),
                _ => source.at_call(arguments),
            });
            let borrow = self.current_address_borrow(&borrow);
            memory.push((borrow.restricted(&path), effect.access, written.cloned()));
            true
        });
        complete.then_some(memory)
    }
    async fn native_call(
        &mut self,
        name: &str,
        signature: CallSignature<'_>,
        args: Vec<Argument>,
        span: Span,
        generated_origin: Option<Arc<GeneratedOrigin>>,
        syntax: Option<&Expressions>,
        launch: Option<Value>,
    ) -> Result<Option<Returned>> {
        let live_task_places=if self.application_entry() {self.task_places()} else {view::Borrow::default()};
        let d=signature.contract;
        let bound_parameters=signature.parameters;
        let result_name=signature.result;
        let reference_writes = !self.functions.reference_read_only(name);
        let implicit = self.functions.units[name].as_ref()
            .is_none_or(|unit| unit.function.is_some() || unit.contract.frame);
        let mut arguments = Vec::new();
        // The interface retains its canonical Frame input slots even when its actual ABI omits Frame.
        // These absent compile-time facts do not create registers or machine arguments.
        let mut actual = vec![None; application::pointer_type().components.len()];
        if implicit && self.application_entry() {
            let frame = self.application_frame(span)?;
            actual = frame.regs.iter()
                .map(|reg| Some(bounds::Proof::default().with_identity(ValueIdentity::Register(*reg))))
                .collect();
            arguments.push(CallArgument::Value { #[cfg(feature = "compiler")] origin: Some(Arc::new(ArgumentOrigin::Frame)), dataset_borrow:None, ty: frame.ty, values: frame.regs });
        }
        let mut preparing=Vec::new();
        for (parameter,argument) in bound_parameters.iter().zip(&args) {
            if parameter.access!=Access::Value {continue;}
            let binding=match argument {
                Argument::OwnedValue(value) if value.ownership.may_own()=>Some(Binding::OwnedValue(value.clone())),
                Argument::ApplicationData(data) if data.ownership.may_own()=>Some(Binding::ApplicationData(data.clone())),
                _=>None,
            };
            if let Some(binding)=binding {preparing.push(self.hold_binding(binding));}
        }
        let mut env = BTreeMap::new();
        let mut locations = residency::Arguments::new();
        let mut written = Vec::new();
        let mut written_data = Vec::new();
        let mut dataset_inputs = BTreeMap::new();
        let mut written_stage = Vec::new();
        let mut held = Vec::new();
        let mut contents = BTreeMap::new();
        let mut resource_inputs=BTreeMap::new();
        let mut storage_inputs=BTreeMap::new();
        let mut memory_borrow=view::Borrow::default();
        let mut borrowed_arguments = BTreeMap::new();
        let mut retired_outputs=Vec::new();
        for (index, (p, arg)) in bound_parameters.iter().zip(args).enumerate() {
            let argument_origin = Arc::new(ArgumentOrigin::Parameter {
                index, name: p.name.to_owned(),
                site: syntax.and_then(|args| self.source_at(args.at(index).span(), SourceSyntax::Expression)),
            });
            if p.ty.is_texture_resource() {
                let Argument::Texture(resource) = arg else {
                    return self.fail(span, "B239", "只读纹理参数需要相同维度的纹理资源");
                };
                unsafe { self.world.call(self.texture_parameter(p,&resource,(d.source,d.module,d.imports),span)).await }?;
                let address = self.reg(Scalar::U64);
                self.emit(InstKind::TextureBindingAddress { dst: address, texture: resource.source });
                arguments.push(CallArgument::Value {
                    origin: Some(argument_origin.clone()), dataset_borrow: None,
                    ty: Ty::scalar(Scalar::U64), values: vec![address],
                });
                actual.push(None);
                env.insert(p.name.to_owned(), Binding::Texture(resource));
                continue;
            }
            let ty = unsafe { self.world.call(cooperative::parameter_type(self.world,&p,(d.source,d.module,d.imports,signature.kind),Target::Cpu)).await }?;
            let arg=match arg {Argument::Scoped{value,owner}=>{held.push(owner);Argument::resource(value)},other=>other};
            let arg=match arg {
                Argument::OwnedReference{value,owner,..} if p.access==Access::Read=>{
                    if let Some(owner)=owner{held.push(owner);}Argument::OwnedValue(value)
                },other=>other,
            };
            let arg=match arg {
                Argument::ApplicationData(data) if p.ty.dataset&&p.access!=Access::Value=>Argument::BorrowedData(application::DataReference::direct(data)),
                other=>other,
            };
            let arg=match arg {
                Argument::BorrowedData(mut reference)=>{
                    let source=self.data_value_borrow(&reference.data);
                    resource_inputs.insert(ValueIdentity::ResourceParameter(index,0),{let mut component_proof=bounds::Proof::default();component_proof.set_view_borrow(0,prefix::domain(&reference));component_proof});
                    let borrow=if matches!(p.access,Access::Read|Access::Atomic) && signature.execution==crate::frontend::Requirement::Invocation {
                        let (_,ty)=reference.element_layout();
                        address::Origin{
                            root:address::Root::Derived(source),layout:address::Layout::of(ty),
                            base:address::Layout::of(&reference.data.ty),words:reference.words().into(),positions:Default::default(),
                            writable:p.access.writes(),initialized:vec![true;ty.components.len()].into(),
                        }.normalize()
                    }else{source};
                    reference.data.root.proof.set_view_borrow(0,borrow);
                    Argument::BorrowedData(reference)
                },
                other=>other,
            };
            let arg=match arg {Argument::Value(value) if p.access==Access::Read=>Argument::Reference(self.materialize_array(value,None)),other=>other};
            let position=match &arg {
                Argument::Reference(OwnedBinding { place, .. }) | Argument::OwnedReference { place, .. } | Argument::Atomic(place) =>
                    Some(place.clone()),
                Argument::OwnedValue(value) if launch.is_some() && p.access==Access::Read=>value.place(),
                _=>None,
            };
            if let Some(place)=position {
                if !matches!(&arg,Argument::Reference(_)) {
                    unsafe { self.world.call(self.require_place_access(&place,p.access,span)).await }?;
                }
                let borrow = if p.access == Access::Atomic {
                    unsafe { self.world.call(self.atomic_position_borrows(&place, span)).await }?
                } else {
                    unsafe { self.world.call(self.position_borrows(&place, span)).await }?
                };
                storage_inputs.insert(ValueIdentity::ParameterStorage(index),{let mut component_proof=bounds::Proof::default();component_proof.set_view_borrow(0,borrow);component_proof});
            }
            match arg {
                Argument::Value(mut value) if p.access == Access::Value && !p.ty.dataset => {
                    self.require_same(&ty, &value.ty, span)?;
                    value.literal = false;
                    value.proof=self.current_address_proof(&value.ty,&value.proof);
                    memory_borrow.union(&self.address_contents(&value.ty,&value.proof));
                    append_actual(&mut actual, &value);
                    arguments.push(CallArgument::Value { #[cfg(feature = "compiler")] origin: Some(argument_origin.clone()),
                        dataset_borrow:None, ty: value.ty.clone(),
                        values: value.regs.clone(),
                    });
                    env.insert(p.name.to_owned(), Binding::Value(value));
                }
                Argument::OwnedReference{mut value,place,owner} if matches!(p.access,Access::Write|Access::InOut)=>{
                    self.require_same(&ty,&value.value.ty,span)?;
                    if let Some(owner)=owner{held.push(owner);}
                    for(part,address)in unsafe { self.world.call(self.native_references(&place,p.access,reference_writes,span,signature.c_abi)).await }?{arguments.push(CallArgument::Reference{ #[cfg(feature = "compiler")] origin: Some(argument_origin.clone()),ty:part,access:p.access,address});actual.extend([None,None]);}
                    if p.access==Access::InOut {
                        for data in value.resources(){
                            unsafe { self.world.call(self.require_application_initialized(data,span)).await }?;
                            if launch.is_some() {
                                let resource=view::resource_borrow(data);
                                unsafe { self.world.call(self.require_view_unborrowed(&resource,span)).await }?;
                                if self.application_position_borrowed(data.root.identity()) {
                                    return self.fail(span,"B227","独占任务交接前须结束dataset元素的位置借用");
                                }
                                self.application_cpu(data,span)?;
                            }
                        }
                        unsafe { self.world.call(self.load_owned_value(&mut value,span)).await }?;
                        value.value.proof=self.current_address_proof(&value.value.ty,&value.value.proof);
                        memory_borrow.union(&self.address_contents(&value.value.ty,&value.value.proof));
                        let proof=bounds::Proof::capture(&value.value);
                        for component in 0..ty.components.len(){contents.insert(ValueIdentity::ParameterContent(index,component),proof.project(&[component],ty.components.len()));}
                        residency::owned_argument(&mut locations,index,&mut value);
                        for(resource,path)in view::resource_paths(&ty).into_iter().enumerate(){let borrow=match view::owned_data_at(&value,&path){Some(data)=>self.data_value_borrow(data),None=>view::Borrow::from_sources(BTreeSet::from([view::Source::Inactive]))};resource_inputs.insert(ValueIdentity::ResourceParameter(index,resource),{let mut component_proof=bounds::Proof::default();component_proof.set_view_borrow(0,borrow);component_proof});}
                    } else if launch.is_some() {
                        retired_outputs.push((place.clone(),Returned::OwnedValue(value.clone())));
                    } else {
                        unsafe { self.world.call(self.drop_returned(Returned::OwnedValue(value.clone()),&view::Borrow::default(),span)).await }?;
                    }
                    env.insert(p.name.to_owned(),Binding::OwnedValue(value));written.push((index,place));
                }
                Argument::Reference(mut owner) if matches!(p.access, Access::Read | Access::Write | Access::InOut) => {
                    let place=owner.place.clone();
                    self.require_same(&ty, place.ty(), span)?;
                    if p.access.reads(){owner.proof=self.current_address_proof(&ty,&owner.proof);memory_borrow.union(&self.address_contents(&ty,&owner.proof));}
                    for (part, address) in unsafe { self.world.call(self.native_references(&place, p.access, reference_writes, span, signature.c_abi)).await }? {
                        arguments.push(CallArgument::Reference { #[cfg(feature = "compiler")] origin: Some(argument_origin.clone()),
                            ty: part,
                            access: p.access,
                            address,
                        });
                        // Actual pointer inputs are private to the callee, never caller scalar facts.
                        actual.extend([None, None]);
                    }
                    if p.access.reads() {
                        let width = ty.components.len();
                        for component in 0..width {
                            contents.insert(
                                ValueIdentity::ParameterContent(index, component),
                                owner.proof.project(&[component], width),
                            );
                        }
                    }
                    env.insert(p.name.to_owned(), Binding::Owned(owner));
                    if p.access.writes() { written.push((index, place)); }
                }
                Argument::Atomic(place) if p.access == Access::Atomic => {
                    self.require_same(&ty, place.ty(), span)?;
                    for (part, address) in unsafe { self.world.call(self.native_references(&place, Access::Atomic, reference_writes, span, signature.c_abi)).await }? {
                        arguments.push(CallArgument::Reference { #[cfg(feature = "compiler")] origin: Some(argument_origin.clone()), ty: part, access: Access::Atomic, address });
                        actual.extend([None, None]);
                    }
                    env.insert(p.name.to_owned(), Binding::AtomicBorrow(place));
                }
                Argument::Dataset(view) if p.ty.dataset && matches!(p.access,Access::Read|Access::Write|Access::Atomic|Access::InOut) => {
                    let binding=view.binding;
                    let access=view.access;
                    if !matches!((p.access,access),(Access::Read,Access::Read|Access::InOut)|(Access::Write,Access::Write|Access::InOut)|(Access::Atomic,Access::Atomic)|(Access::InOut,Access::InOut)) {
                        return self.fail(span,"B224","CPU范围的dataset借用需要对应的实际来源权限");
                    }
                    let (field,element)=self.dataset_layout(&view);let element=element.clone();
                    self.require_same(&ty,&element,span)?;
                    unsafe { self.world.call(self.native_dataset_shape(p,d,self.program.buffers[binding].count,span)).await }?;
                    let origin = Arc::new(GeneratedOrigin {
                        reason: GenerationReason::DatasetCallArgument,
                        trigger: self.source_site.clone().map(GenerationAnchor::Syntax),
                    });
                    let zero=self.constant_with_origin(Scalar::U32,0,Some(origin.clone()));
                    let place=self.dataset_element(&view,zero.regs[0],false);
                    if p.access==Access::Write {
                        self.forget_output_initialization(&place,span)?;
                        written_stage.push((index,place.clone()));
                    }
                    let borrow=unsafe { self.world.call(self.position_origin(&place,span)).await }?.normalize();
                    memory_borrow.union(&borrow);
                    let pointer=if signature.execution==crate::frontend::Requirement::Invocation {
                        let address=self.reg(Scalar::U64);
                        self.code.push(Inst::generated(InstKind::PositionAddress{dst:address,address:CallReference{
                            storage:CallStorage::Indexed(IndexedSource::Data{binding,index:zero.regs[0]}),offset:None,word:0,
                        }},origin.clone()));
                        Value{ty:Ty::scalar(Scalar::U64),regs:vec![address],proof:{let mut component_proof=bounds::Proof::default();component_proof.set_view_borrow(0,borrow);component_proof},literal:false,uniform:true,constant:None}
                    }else{
                        let mut handle=self.constant_with_origin(Scalar::U32,binding as u64,Some(origin.clone()));
                        handle.proof.set_view_borrow(0,borrow);handle
                    };
                    let length=self.data_length(&view);
                    let step=self.reg(Scalar::U64);self.code.push(Inst::generated(InstKind::BufferStride(step,binding),origin.clone()));
                    let stride=Value{ty:Ty::scalar(Scalar::U64),regs:vec![step],proof:bounds::Proof::default(),literal:false,uniform:true,constant:None};
                    let offset=self.constant_with_origin(Scalar::U32,Bits::from(field),Some(origin.clone()));
                    let descriptor=Self::borrowed_dataset_parameter_type(p.access,signature.execution);
                    let stride=if signature.execution==crate::frontend::Requirement::Invocation{stride}else{
                        let reg=self.reg(Scalar::U32);self.emit(InstKind::Cast{dst:reg,src:stride.regs[0]});
                        Value{ty:Ty::scalar(Scalar::U32),regs:vec![reg],proof:bounds::Proof::default(),literal:false,uniform:true,constant:None}
                    };
                    let mut proof=bounds::Proof::default();
                    for value in [&pointer,&length,&stride,&offset]{proof.append(value);}
                    let value=Value{ty:descriptor,regs:vec![pointer.regs[0],length.regs[0],stride.regs[0],offset.regs[0]],proof,literal:false,uniform:true,constant:None};
                    append_actual(&mut actual,&value);
                    arguments.push(CallArgument::Value{ #[cfg(feature = "compiler")] origin: Some(argument_origin.clone()),dataset_borrow:None, ty:value.ty,values:value.regs});
                    locations.insert(residency::Input::new(index),residency::Residency::cpu());
                    env.insert(p.name.to_owned(),Binding::Data(view));
                }
                Argument::BorrowedData(mut reference) if p.ty.dataset=>{
                    residency::argument(&mut locations,index,&mut reference.data,&reference.projection);
                    self.require_same(&ty,reference.element_layout().1,span)?;
                    if !matches!(p.access,Access::Read|Access::Write|Access::InOut|Access::Atomic){
                        return self.fail(span,"B224","CPU dataset借用需要read／write／inout／atomic");
                    }
                    if !reference.permits(p.access){
                        return self.fail(span,"B227","dataset借用的访问模式不能转换为被调参数权限");
                    }
                    if p.access!=Access::Write{self.require_application_reference_initialized(&reference,span)?;}
                    unsafe { self.world.call(self.native_dataset_shape(p,d,reference.count,span)).await }?;
                    if p.access==Access::Write||p.access.writes()&&outputs::declared(d,index){
                        unsafe { self.world.call(self.prepare_data_output(&mut reference.data,span)).await }?;
                        if launch.is_none() {
                            if p.access == Access::Write && reference.element_layout().1.owns_resources() {
                                unsafe { self.world.call(self.retire_application_elements(&reference, span)).await }?;
                            }
                            self.forget_data_output(&reference,span)?;
                        }
                    }
                    if p.access == Access::Write || p.access == Access::InOut
                        && (outputs::declared(d, index) || launch.is_some() && reference.element_layout().1.owns_resources())
                    {
                        written_data.push((index,reference.clone()));
                    }
                    let descriptor=Self::borrowed_dataset_parameter_type(p.access,signature.execution);
                    if launch.is_some() {
                        self.application_cpu(&reference.data, span)?;
                        borrowed_arguments.insert(arguments.len(), Some((reference.element_layout().1.clone(),p.access)));
                    }
                    let dataset_borrow=if descriptor.components[0].0==Scalar::U64 && reference.root.ty.components[0].0==Scalar::U32 {
                        let frame=self.application_frame(span)?;
                        Some(Box::new(ir::DatasetBorrow{frame:[frame.regs[0],frame.regs[1]],handle:reference.root.regs[0],parameter:index,call:self.view_model.calls.len()}))
                    }else{None};
                    let mut value=self.application_reference_value(&reference,descriptor,span)?;
                    let(field,ty)=reference.element_layout();
                    value.proof.set_view_borrow(0,application::dataset_origin(&reference.data,field,ty,p.access.reads()).normalize());
                    if p.access==Access::Write&&signature.execution==crate::frontend::Requirement::Invocation {
                        let borrow=if reference.root.ty.components[0].0==Scalar::U64&&reference.projection.is_empty() {
                            view::Borrow::source(view::Source::Parameter(reference.root.identity(),Vec::new()))
                        }else{
                            let layout=address::Layout::of(reference.element_layout().1);
                            let base=address::Layout::of(&reference.data.ty);
                            let words=reference.words();
                            let raw=reference.root.ty.components[0].0==Scalar::U64;
                            let root=if raw {address::Root::Derived(view::Borrow::source(view::Source::Parameter(reference.root.identity(),Vec::new())))}
                                else{address::Root::Resource{borrow:view::resource_borrow(&reference.data),index:None}};
                            let positions=if raw{Default::default()}else{
                                let scope=reference.initialization.as_ref().unwrap();
                                words.iter().map(|word|match(reference.length.minimum(),reference.length.maximum()){
                                    (0,0)=>Position::Initialized,
                                    (1,1)=>scope.application_word(Some(ownership::ApplicationIndex::Constant(0)),*word),
                                    _=>scope.application_word(None,*word),
                                }).collect()
                            };
                            address::Origin{root,base,words:words.into(),positions,writable:true,
                                initialized:vec![false;layout.parts.len()].into(),layout}.normalize()
                        };
                        value.proof.set_view_borrow(0,borrow);
                    }
                    if matches!(p.access,Access::Write|Access::InOut) {
                        dataset_inputs.insert(index,actual.len());
                    }
                    append_actual(&mut actual,&value);
                    arguments.push(CallArgument::Value{ #[cfg(feature = "compiler")] origin: Some(argument_origin.clone()),dataset_borrow,ty:value.ty,values:value.regs});
                    env.insert(p.name.to_owned(),Binding::DataReference(reference));
                }
                Argument::ApplicationData(mut data) if p.ty.dataset&&p.access==Access::Value=>{
                    residency::argument(&mut locations,index,&mut data,&[]);
                    self.require_same(&ty,&data.ty,span)?;
                    unsafe { self.world.call(self.require_application_initialized(&data,span)).await }?;
                    unsafe { self.world.call(self.native_dataset_shape(p,d,data.count,span)).await }?;
                    resource_inputs.insert(ValueIdentity::ResourceParameter(index,0),{let mut component_proof=bounds::Proof::default();component_proof.set_view_borrow(0,view::resource_borrow(&data));component_proof});
                    let mut value=self.returned_storage(&Returned::Dataset(data.clone()));
                    value.proof.set_view_borrow(0,application::dataset_origin(&data,0,&data.ty,true).normalize());
                    append_actual(&mut actual,&value);
                    arguments.push(CallArgument::Value{ #[cfg(feature = "compiler")] origin: Some(argument_origin.clone()),dataset_borrow:None, ty:value.ty,values:value.regs});
                    env.insert(p.name.to_owned(),Binding::ApplicationData(data));
                }
                Argument::OwnedValue(mut value)
                    if matches!(p.access,Access::Value|Access::Read) && ty.owns_resources() =>
                {
                    self.require_same(&ty, &value.value.ty, span)?;
                    if p.access==Access::Read {
                        value.borrow();
                        if launch.is_some() && ty.contains_dataset() {
                            for data in value.resources() {
                                self.application_cpu(data,span)?;
                            }
                            borrowed_arguments.insert(arguments.len(), None);
                        }
                    }else if !value.all_available(){return self.fail(span,"B227","按值参数需要实际拥有全部活动资源");}
                    for data in value.resources(){unsafe { self.world.call(self.require_application_initialized(data,span)).await }?;}
                    value.resources_mut(&mut |data|data.initialization=None);
                    residency::owned_argument(&mut locations, index, &mut value);
                    for(resource,path)in view::resource_paths(&value.value.ty).into_iter().enumerate(){let borrow=match view::owned_data_at(&value,&path){Some(data)=>self.data_value_borrow(data),None=>view::Borrow::from_sources(BTreeSet::from([view::Source::Inactive]))};resource_inputs.insert(ValueIdentity::ResourceParameter(index,resource),{let mut component_proof=bounds::Proof::default();component_proof.set_view_borrow(0,borrow);component_proof});}
                    value.value.proof=self.current_address_proof(&value.value.ty,&value.value.proof);
                    memory_borrow.union(&self.address_contents(&value.value.ty,&value.value.proof));
                    append_actual(&mut actual, &value.value);
                    arguments.push(CallArgument::Value { #[cfg(feature = "compiler")] origin: Some(argument_origin.clone()),
                        dataset_borrow:None, ty: value.value.ty.clone(),
                        values: value.value.regs.clone(),
                    });
                    env.insert(p.name.to_owned(), Binding::OwnedValue(value));
                }
                _ => {
                    return self.fail(
                        span,
                        "B207",
                        "普通 CPU 调用需要匹配的实际值、拥有资源或独占位置",
                    );
                }
            }
        }
        let declared=self.functions.units[name].as_ref().map(|unit|unit.contract.element_inputs.clone());
        let element_paths=unsafe { self.world.call(contracts::element_input_paths(self,d,&mut env,declared.as_ref())).await }?;
        let (element_inputs,element_memory)=application::element_input_bindings(self,d,&env,&element_paths,declared.as_ref());
        memory_borrow.union(&element_memory);
        let requirements = unsafe { self.world.call(contracts::resolve(self,d,signature.lexical,&env,&resource_inputs)).await }?;
        unsafe { self.world.call(contracts::prove(self, &requirements, span)).await }?;
        let output_inputs=unsafe { self.world.call(outputs::inputs(self,d,&env)).await }?;
        let mut view_arguments=actual.iter().enumerate().filter_map(|(index,proof)|proof.clone().map(|proof|(ValueIdentity::Register(index),proof))).collect::<BTreeMap<_,_>>();
        view_arguments.extend(contents.clone());view_arguments.extend(resource_inputs.clone());view_arguments.extend(storage_inputs.clone());view_arguments.extend(element_inputs.clone());
        let mut locations = (!locations.is_empty()).then(|| Arc::new(locations));
        if let Some(arguments) = &locations {
            let call = residency::SourceCall {
                call: residency::Call {
                    function: name.to_owned(),
                    arguments: Arc::clone(arguments),
                    bindings: view_arguments.iter().map(|(id,proof)|(*id,proof.numeric_facts())).collect(),
                    path: self.residency_path(),
                },
                source: self.scope.source().clone(),
                span,
            };
            if !self.application_entry() {
                // This range has no application caller whose later closure could consume the call.
                // Consume the already closed imported contract with its actual CPU inputs now.
                let (decoded, outputs) = residency_contracts(self.world, &self.functions, Some(&call.call), None)?;
                let known = ResidencyContracts { units: &self.functions.units, decoded: &decoded };
                if residency::check_calls(std::iter::once(&call),&known,&outputs)? {
                    return self.fail(span,"B270","CPU范围尚不能交接该已编译函数所需的条件存储位置");
                }
            } else {
                self.residency.calls.push(call);
            }
        }
        let result = if result_name.name == "void" || result_name.is_never() {
            None
        } else {
            Some(unsafe { self.world.call(owned_values::storage_type(self.world,result_name,(d.source,d.module,d.imports),d.span())).await }?)
        };
        if let Some(packet)=launch {
            let result=result.unwrap_or_else(Ty::unit);
            let mut captured=packet.proof.typed_view_borrow(&packet.ty);
            let mut readable=captured.clone();
            let mut initialized=view::Borrow::default();
            let mut conditional_positions=Vec::new();
            let mut dataset_writes=Vec::new();
            for (index,param) in bound_parameters.iter().enumerate() {
                if let Some(Binding::DataReference(data)) = env.get(&param.name) {
                    let (offset, ty) = data.element_layout();
                    let mut origin = application::dataset_origin(&data.data, offset, ty, param.access.reads());
                    origin.writable = param.access.writes();
                    let mut borrow = origin.normalize();
                    let parent = view::resource_borrow(&data.data);
                    for path in view::resource_paths(ty) {
                        let field = path.iter().fold(ty, |ty, &index| {
                            if ty.has_variants() { &ty.variants[index].ty } else { ty.aggregate_part(index).1 }
                        });
                        let Some(element) = field.dataset.as_deref() else { continue; };
                        let element = unsafe { self.world.call(self.expected_storage(element, span)).await }?;
                        let layout = address::Layout::of(&element);
                        let fields = data.projection.iter().copied().chain(path).collect();
                        borrow.union(&address::Origin {
                            root: address::Root::Dataset {
                                borrow: view::Borrow::element(parent.clone(), fields, None),
                                index: None,
                            },
                            words: element.components.iter().map(|(_, word)| *word).collect(),
                            initialized: vec![true; layout.parts.len()].into(),
                            layout: layout.clone(),
                            base: layout,
                            positions: Default::default(),
                            writable: false,
                        }.normalize());
                    }
                    if param.access.reads(){readable.union(&borrow);}
                    if param.access.writes(){dataset_writes.push((param.access, data.clone()));}
                    captured.union(&borrow);
                    continue;
                }
                let Some(proof)=storage_inputs.get(&ValueIdentity::ParameterStorage(index)) else {continue;};
                let borrow=proof.view_borrow(0).map_sources(|source| match source {
                    view::Source::Position(mut origin) if param.access==Access::Read => {
                        Arc::make_mut(&mut origin).writable=false;
                        view::Borrow::source(view::Source::Position(origin))
                    },
                    source=>view::Borrow::source(source),
                });
                if param.access.reads(){readable.union(&borrow);}
                if matches!(param.access,Access::Read|Access::InOut) && let Some(Binding::OwnedValue(value))=env.get(&param.name) {
                    let mut contents=value.value.proof.typed_view_borrow(&value.value.ty);
                    for data in value.resources() {
                        let mut origin=application::dataset_origin(data,0,&data.ty,true);
                        origin.root=address::Root::Dataset{borrow:view::resource_borrow(data),index:None};
                        origin.writable=param.access.writes();
                        contents.union(&origin.normalize());
                    }
                    readable.union(&contents);
                    captured.union(&contents);
                }
                if param.access.writes() && outputs::declared(d,index) {
                    conditional_positions.extend(self.positions(&written.iter().find(|(parameter,_)|*parameter==index).unwrap().1));
                } else if param.access==Access::Write
                    || param.access==Access::InOut&&written.iter().any(|(parameter,place)|
                        *parameter==index&&place.ty().owns_resources()) {
                    initialized.union(&borrow);
                }
                captured.union(&borrow);
            }
            if let Some(unit)=self.functions.units[name].as_ref() {
                let mut bindings=view_arguments.clone();
                if let Some(returned)=&unit.contract.returned {
                    for (component,reg) in returned.registers().into_iter().enumerate() {
                        bindings.insert(ValueIdentity::Register(reg),bounds::Proof::default().with_identity(ValueIdentity::TaskResult(component)));
                    }
                }
                for fact in unit.contract.initialization.iter().flatten() {
                    if let address::InitializationSource::Position(origin)=&fact.source
                        && let address::Root::Parameter(index)=origin.root
                        && outputs::declared(d,index)
                    {
                        let fact=fact.at_call(&bindings);
                        initialized.union(&fact.source.borrow().restricted(&fact.when.assume(&bounds::Clause::default(),true)));
                    }
                }
            }
            let contract=self.functions.units[name].as_ref().map(|unit|&unit.contract);
            let returned=contract.and_then(|contract|contract.returned.as_ref()).map_or_else(Vec::new,Returned::registers);
            let mut guards=Vec::new();
            for (parameter,place) in written.iter().filter(|(_,place)|place.ty().owns_resources()) {
                let model=contract.and_then(|contract|contract.written.get(*parameter)?.clone());
                let target=unsafe { self.world.call(self.position_origin(place,span)).await }?.normalize();
                let guard=unsafe { self.world.call(outputs::TaskGuard::new(self,d,*parameter,place.ty(),target,
                    &output_inputs,&result,span,model,&view_arguments,&returned)).await }?;
                guards.push((*parameter,guard));
            }
            for (parameter,data) in written_data {
                let (offset,ty)=data.element_layout();
                let mut origin=application::dataset_origin(&data.data,offset,ty,false);
                if let Some(scope) = &data.initialization {
                    origin.positions=data.words().into_iter().map(|word|scope.application_word(None,word)).collect();
                    if bound_parameters[parameter].access == Access::Write || outputs::declared(d, parameter) {
                        conditional_positions.extend(origin.positions.iter().cloned());
                    }
                }
                let model = contract.and_then(|contract| match contract.written.get(parameter)?.as_ref()? {
                    Returned::Dataset(data) => data.elements.known().cloned(),
                    _ => None,
                });
                let guard=unsafe { self.world.call(outputs::TaskGuard::new(self,d,parameter,ty,origin.normalize(),&output_inputs,
                    &result,span,model,&view_arguments,&returned)).await }?;
                guards.push((parameter,guard));
            }
            let task_components=result.task_components();
            let mut outputs=vec![view::Borrow::default();result.components.len()];
            for &component in &task_components {
                let id=ValueIdentity::TaskReturnSource(component);
                view_arguments.insert(id,bounds::Proof::default().with_identity(id));
            }
            if let Some(value)=contract.and_then(|contract|contract.returned.as_ref()).and_then(Returned::view_value) {
                for component in task_components {
                    outputs[component]=value.proof.view_borrow(component);
                }
            }
            // These are the same actual output locations the task hands off or destroys.
            let mut transferred = Vec::new();
            if let Some(contract) = contract {
                if let Some(value) = &contract.returned {
                    transferred.push((residency::OutputKind::Returned, value.clone()));
                }
                transferred.extend(contract.written.iter().enumerate().filter_map(|(parameter, value)| {
                    value.clone().map(|value| (residency::OutputKind::Written(parameter), value))
                }));
            }
            let path = self.residency_path();
            for (kind, mut output) in transferred {
                residency::output(&mut output, name, kind, &mut locations, &view_arguments);
                residency::visit(&mut output, &mut residency::Input::new(0), &mut |data, _| {
                    if data.ownership.may_own() {
                        let active = data.ownership.presence().condition().assume(&path, true);
                        self.residency.uses.push(residency::Use::At {
                            value: data.residency.clone(), target: Target::Cpu, path: active,
                            source: self.scope.source().clone(), span,
                        });
                    }
                });
            }
            let memory=unsafe { self.world.call(self.call_address_memory([(readable,Some(Access::Read))],span)).await }?;
            let call=self.view_model.call(name,memory,view_arguments,None,
                address::initialization_effects(&self.initialized,&bounds::Clause::default()),
                self.path.clone(),self.scope.source().clone(),span,true,live_task_places);
            let started=unsafe { self.world.call(self.emit_task_start(name,packet,arguments,captured,result,outputs,initialized,guards,conditional_positions,borrowed_arguments,dataset_writes,retired_outputs,memory,call,span)).await }?;
            for owner in preparing { self.env.remove(&owner); }
            return Ok(started);
        }
        let values = result
            .iter()
            .flat_map(|ty| &ty.components)
            .map(|(scalar, _)| self.reg(*scalar))
            .collect::<Vec<_>>();
        let views_closed=self.functions.units[name].as_ref().is_some_and(|unit|unit.contract.view_access.is_some());
        let memory=if !self.application_entry(){
            let access=self.functions.units[name].as_ref().unwrap().contract.view_access.as_ref().unwrap().clone();
            self.native_dataset_access(&access,&view_arguments,span)?
        }else{Vec::new()};
        let content_context=self.functions.units[name].as_ref().is_some_and(|unit|{
            unit.contract.returned.iter().chain(unit.contract.written.iter().flatten())
                .filter_map(Returned::view_value).any(|value|value.proof.borrowed_view().content_inputs())
                ||unit.contract.view_access.as_ref().is_some_and(|access|access.iter().any(view_contracts::Access::content_context))
        });
        let memory_use=self.view_model.uses.len();
        let(borrow,snapshots)=if content_context {
            let kind=if self.functions.read_only(name){address::Capture::Read}else{address::Capture::Write};
            (memory_borrow,Some(self.capture_address_values(memory_use,kind).into()))
        }else{match self.native_call_memory(name, &view_arguments, true, |_| false) {
            Some(mut memory)=>{
                let borrow=memory.iter().fold(view::Borrow::default(),|mut result,(borrow,_,_)|{result.union(borrow);result}).restricted(&self.path);
                let snapshots=if borrow.pending()&&!self.resolved_address_write(&borrow){
                    Some(self.capture_address_values(memory_use,address::Capture::Write).into())
                }else{
                    for(source,_,_)in &mut memory{*source=source.restricted(&self.path);}
                    unsafe { self.world.call(self.write_address_values(&borrow, &memory, &view_arguments)).await }?;None
                };
                (borrow,snapshots)
            },
            None=>(memory_borrow,Some(self.capture_address_values(memory_use,address::Capture::Write).into())),
        }};
        self.check_view_requirement(view::Requirement::Memory{target:address::MemoryTarget::Call(memory_use),borrow,access:Some(Access::InOut),written:None,snapshots:snapshots.clone(),span,address_fields:Arc::from([])})?;
        let source_site = if generated_origin.is_none() { self.source_site.clone() } else { None };
        let has_task_abi = self.application_entry() && !signature.c_abi;
        let task_results = if has_task_abi {
            result.as_ref().map(Ty::task_components).unwrap_or_default()
        } else {
            Vec::new()
        };
        let mut completion_slots = BTreeMap::<usize,(Arc<TaskCompletionOutput>,TaskCompletionSource)>::new();
        let mut completion_inputs = BTreeMap::new();
        if has_task_abi {
            let (_, task_parameters) = task_completion_parameters(
                arguments.iter().map(task_argument_slots), if implicit { 0 } else { 2 },
            );
            let first_completion=actual.len();
            let mut completion_sources=Vec::<(view::Borrow,Option<Reg>)>::new();
            for completion in task_parameters {
                let output=actual.len();
                let parent_position = completion.parent();
                let (source,forwarded)=match parent_position {
                    Some((parent,component))=>{
                        let (parent_source,identity)=&completion_sources[parent];
                        let source=parent_source.task_projection(view::TaskProjection::Returned(component,None));
                        let forwarded=identity.and_then(|parent|
                            self.task_completion(TaskCompletionSource::Returned(parent,component),&completion.result))
                            .map(|address|(address,Some(address[0])));
                        (source,forwarded)
                    },
                    None=>{
                        let source=actual[completion.input()].as_ref().map_or_else(view::Borrow::default,|proof|proof.view_borrow(0));
                        let register=completion.argument_register(&arguments);
                        let forwarded=self.task_completion_destination(register,&completion.result,&source);
                        (source,forwarded)
                    },
                };
                let input=completion.input();
                let result = completion.result;
                completion_sources.push((source.clone(),forwarded.and_then(|(_,identity)|identity)));
                let (layout,task_components)=self.task_wait_output_layout(&result,&source,span)?;
                let layout=layout.task_completion_storage().ok_or_else(||Diagnostic{
                    source:self.scope.source().clone(),span,code:"B224",message:"任务完成布局过大".into(),
                })?;
                let storage=if let Some((address,identity))=forwarded {
                    if let Some(identity)=identity {
                        for component in 0..result.components.len()+task_components.len() {
                            completion_inputs.insert(ValueIdentity::TaskCompletion(output,component),
                                bounds::Proof::default().with_identity(ValueIdentity::TaskCompletion(identity,component)));
                        }
                    }
                    CallStorage::Indexed(IndexedSource::View{address,index:self.constant(Scalar::U32,0).regs[0],stride:ElementStride::Constant(0)})
                } else {
                    let (slots,range)=self.local_slots(&layout);
                    initialize_task_completion(self,&layout,&slots);
                    let parent=parent_position.and_then(|(parent,component)|completion_slots.get(&(first_completion+2*parent))
                        .map(|(output,_)|(output.clone(),component)));
                    let identity=parent_position.map_or(TaskCompletionSource::Input(input), |(parent,component)| {
                        TaskCompletionSource::Returned(first_completion+2*parent,component)
                    });
                    let output_value=Arc::new(TaskCompletionOutput{
                        result,layout:layout.clone(),task_components:task_components.into(),slots,task:source,parent,span,
                    });
                    completion_slots.insert(output,(output_value,identity));
                    CallStorage::Local{base:range.start,len:range.len()}
                };
                arguments.push(CallArgument::Reference{origin:None,ty:layout,access:Access::InOut,
                    address:CallReference{storage,offset:None,word:0}});
                actual.extend([None,None]);
            }
        }
        let task_return_slots=if !task_results.is_empty() {
            let layout=Ty::task_return_layout(&task_results);
            let (slots,range)=self.local_slots(&layout);
            arguments.push(CallArgument::Reference{origin:None,ty:layout,access:Access::Write,
                address:CallReference{storage:CallStorage::Local{base:range.start,len:range.len()},offset:None,word:0}});
            actual.extend([None,None]);
            slots
        }else{Vec::new()};
        for argument in &mut arguments {
            if let CallArgument::Value{dataset_borrow:Some(borrow),..}=argument {borrow.call=self.view_model.calls.len();}
        }
        for owner in preparing {self.env.remove(&owner);}
        let mut failure=self.failure_continuation(written.iter().filter(|(_,place)|place.ty().owns_resources()).map(|(_,place)|place.clone()).collect());
        if let Some(FailureContinuation::Scope(scope))=&mut failure {
            scope.task_outputs.extend(completion_slots.values().filter(|(output,_)|output.has_owned_outputs())
                .map(|(output,_)|(**output).clone()));
        }
        self.code.push(Inst { kind: InstKind::Call(Call {
            failure,
            error: None,
            target: CallTarget::Defined(name.to_owned()),
            arguments,
            memory,
            memory_use:Some(memory_use),
            result: result.clone(),
            values: values.clone(),
        }), float_preserve: true, source_site, generated_origin });
        // 已闭合合同按本次实参交接来源；未闭合函数才借原调用图等待结果。
        let prototype = self.functions.units[name]
            .as_ref()
            .map(|unit| {
                (
                    unit.contract.inputs.clone(),
                    unit.contract.returned.clone(),
                    unit.contract.written.clone(),
                )
            });
        let input_width=actual.len();
        let (mut bindings, model, writes) = if let Some((inputs, model, writes)) = prototype {
            (
                inputs
                    .into_iter()
                    .zip(actual)
                    .filter_map(|(reg, value)| {
                        value.map(|value| (ValueIdentity::Register(reg), value))
                    })
                    .collect::<BTreeMap<_, _>>(),
                model,
                writes,
            )
        } else {
            (BTreeMap::new(), None, Vec::new())
        };
        bindings.extend(contents);bindings.extend(resource_inputs);bindings.extend(storage_inputs);bindings.extend(element_inputs);
        if let Some(model) = &model {
            for (source, target) in model.registers().into_iter().zip(&values) {
                bindings.insert(
                    ValueIdentity::Register(source),
                    bounds::Proof::default().with_identity(ValueIdentity::Register(*target)),
                );
            }
        }
        let mut written_registers=BTreeMap::new();let mut semantic=input_width+values.len();
        // 所有输出位置沿原合同编号映射；这些编号不是机器参数或元数据副本。
        if model.is_none(){for(component,reg)in values.iter().enumerate(){bindings.insert(ValueIdentity::Register(semantic-values.len()+component),bounds::Proof::default().with_identity(ValueIdentity::Register(*reg)));}}
        let mut ordinary_outputs=written.iter().peekable();
        for index in 0..bound_parameters.len() {
            if let Some(&input)=dataset_inputs.get(&index) {
                let ids=writes.get(index).and_then(Option::as_ref).map(Returned::registers)
                    .unwrap_or_else(||(semantic..semantic+2).collect());
                for(source,part)in ids.into_iter().zip(0..2) {
                    bindings.insert(ValueIdentity::Register(source),view_arguments[&ValueIdentity::Register(input+part)].clone());
                }
                semantic+=2;
                continue;
            }
            let Some((_,place))=ordinary_outputs.peek().copied().filter(|output|output.0==index) else{continue;};
            let regs=place.ty().components.iter().map(|(scalar,_)|self.reg(*scalar)).collect::<Vec<_>>();
            let contract=writes.get(index).and_then(Option::as_ref);
            let ids=contract.map(Returned::registers).unwrap_or_else(||(semantic..semantic+regs.len()).collect());
            for(source,target)in ids.into_iter().zip(&regs){bindings.insert(ValueIdentity::Register(source),bounds::Proof::default().with_identity(ValueIdentity::Register(*target)));}
            if let Some(model)=contract {let proof=bounds::Proof::capture(&self.returned_storage(model));for(component,reg)in regs.iter().enumerate(){if let Some(id)=proof.known_identity(component){bindings.entry(id).or_insert_with(||bounds::Proof::default().with_identity(ValueIdentity::Register(*reg)));}}}
            semantic+=regs.len();written_registers.insert(index,regs);
            ordinary_outputs.next();
        }
        bindings.extend(completion_inputs);
        let task_return_sources=task_results.into_iter().zip(task_return_slots).map(|(component,slot)| {
            let reg=self.reg(Scalar::U32);
            self.emit(InstKind::LoadLocal(reg,slot));
            bindings.insert(ValueIdentity::TaskReturnSource(component),bounds::Proof::default().with_identity(ValueIdentity::Register(reg)));
            (component,reg)
        }).collect::<Vec<_>>();
        let initialized=self.functions.units[name].as_ref().and_then(|unit|unit.contract.initialization.clone());
        let mut guarded=BTreeMap::new();
        for fact in initialized.iter().flatten() {
            let address::InitializationSource::Task(borrow)=&fact.source else{continue;};
            if fact.when.guaranteed_at_call(&bindings).truth_in(&self.path)!=Some(true){continue;}
            for (source,when) in borrow.sources.entries() {
                if let view::Source::TaskOutput{task,projection:view::TaskProjection::Initialized(returned)}=source
                    && bounds::Condition::guard(when).guaranteed_at_call(&bindings).truth_in(&self.path)==Some(true) {
                    let identity=completion_sources::formal_completion_source(task);
                    guarded.entry((task.at_call(&bindings),returned.clone()))
                        .and_modify(|previous| { if *previous!=identity { *previous=None; } })
                        .or_insert(identity);
                }
            }
        }
        let replays=completion_sources::plan_call_replays(&completion_slots,
            guarded.iter().map(|((_,returned),source)| (returned.as_slice(),*source)));
        for slot in replays.slots.iter().filter(|slot|slot.read!=0) {
            let task=slot.input;
            let (output,_)=&completion_slots[&task];
            for (component,reg) in output.value(self).regs.into_iter().enumerate() {
                bindings.insert(ValueIdentity::TaskCompletion(task,component),bounds::Proof::default().with_identity(ValueIdentity::Register(reg)));
            }
        }
        view_arguments.extend(bindings.clone());
        let view_call=Some(self.view_model.call(name,memory_use,view_arguments.clone(),snapshots,address::initialization_effects(&self.initialized,&bounds::Clause::default()),self.path.clone(),self.scope.source().clone(),span,false,live_task_places));
        if result_name.is_never() {
            self.flow = Flow::STOP;
            return Ok(None);
        }
        let effects=match initialized {
            Some(facts)=>facts.iter().map(|fact|address::InitializationEffect::Position(fact.at_call(&bindings))).collect::<Vec<_>>(),
            None=>vec![address::InitializationEffect::Call{call:view_call.unwrap(),when:bounds::Condition::constant(true)}],
        };
        self.initialized.extend(effects.into_iter().flat_map(|effect|effect.into_positions(&self.path)));
        for (((task,returned),_),input) in guarded.into_iter().zip(replays.guards) {
            let completion=completion_slots.get(&input).map(|(output,_)|output);
            let task=completion.map_or(task,|output|output.selected_task(self));
            unsafe { self.world.call(self.complete_task_owned_places(&task,|builder,guard|guard.result_at_call(builder,&returned,&bindings),None,
                async |builder,inputs|match completion {
                    Some(output)=>unsafe { builder.world.call(output.complete_inputs(builder,inputs)).await },None=>Ok(()),
                },span)).await }?;
        }
        for slot in replays.slots.iter().filter(|slot|slot.covered==0) {
            let (output,_)=&completion_slots[&slot.input];
            if output.has_owned_outputs() {
                unsafe { self.world.call(output.complete_if_ready(self)).await }?;
            }
        }
        let output_value=result.as_ref().filter(|_|!written.is_empty()||!written_stage.is_empty()||!written_data.is_empty()).map(|ty|Value{ty:ty.clone(),regs:values.clone(),
            proof:model.as_ref().map(|model|bounds::Proof::capture(&self.returned_storage(model)).at_call(&bindings)).unwrap_or_default(),
            uniform:false,literal:false,constant:None});
        for(index,p)in bound_parameters.iter().enumerate(){
            if p.ty.dataset && matches!(p.access,Access::Write|Access::InOut) && let Some(Binding::DataReference(reference))=env.get(&p.name){
                let mut data=reference.data.clone();data.ty=reference.element_layout().1.clone();data.elements=application::ElementFacts::Unknown;data.prefixes.clear();
                let mut updated=Returned::Dataset(data);
                if let Some(Some(model))=writes.get(index){translate_returned(&mut updated,model,&bindings,false);}
                residency::output(&mut updated,name,residency::OutputKind::Written(index),&mut locations,&view_arguments);
                if !views_closed && let Some(call) = view_call {
                    view_contracts::defer_resource_outputs(&mut updated, false, |slot| {
                        self.view_model.result(call, view_contracts::Output::Written(index, slot))
                    });
                }
                let Returned::Dataset(mut updated)=updated else{unreachable!()};
                let ty = reference.element_layout().1;
                let conditional = outputs::declared(d, index);
                if p.access == Access::Write || conditional {
                    let guards = unsafe { self.world.call(outputs::guards(self, d, index, ty, &output_inputs, output_value.as_ref())).await }?;
                    if conditional && ty.owns_resources() {
                        let mut model = unsafe { self.world.call(self.element_model(ty, &updated.elements, (&updated.residency, &[]), span)).await }?;
                        outputs::apply_ownership(&mut model, ty, 0, &guards);
                        updated.elements = application::ElementFacts::Known(model);
                    }
                    self.initialize_data_output(reference, &guards);
                }
                if !self.functions.read_only(name) {
                    let origin=Arc::new(GeneratedOrigin {
                        reason:GenerationReason::DatasetCallComplete,
                        trigger:self.source_site.clone().map(GenerationAnchor::Syntax),
                    });
                    let snapshots=env.values().filter_map(|binding|match binding { Binding::Value(value)=>Some(value),Binding::OwnedValue(value)=>Some(&value.value),_=>None }).collect::<Vec<_>>();
                    self.complete_application_elements(reference,updated.elements.known(),&snapshots,span,origin)?;
                }
                unsafe { self.world.call(self.apply_application_dataset_model(reference,updated.elements)).await }?;
                if !updated.prefixes.is_empty() {
                    let offset = reference.element_layout().0;
                    let facts = updated.prefixes.iter().map(|(&word, fact)| (offset + word, fact));
                    unsafe { self.world.call(self.apply_application_prefixes(reference, facts)).await }?;
                }
            }
        }
        for (index, place) in written {
            let guards=unsafe { self.world.call(outputs::guards(self,d,index,place.ty(),&output_inputs,output_value.as_ref())).await }?;
            if outputs::declared(d,index) {self.forget_output_initialization(&place,span)?;}
            let model = writes
                .get(index)
                .and_then(Option::as_ref)
                .map(|model| bounds::Proof::capture(&self.returned_storage(model)))
                .unwrap_or_default();
            let mut proof=model.at_call(&bindings);
            if let Some(call)=view_call {for component in view_contracts::components(place.ty()) {
                let relation=model.view_borrow(component);
                if relation.empty()||relation.pending()||relation.unresolved(){
                    proof.set_view_borrow(component,self.view_model.result(call,view_contracts::Output::Written(index, ModelOutput::Value(component))));
                }
            }}
            let mut owned_output=None;
            if place.ty().owns_resources(){
                let regs=written_registers[&index].clone();
                let mut result=unsafe { self.world.call(self.template_returned(Value{ty:place.ty().clone(),regs,proof:proof.clone(),uniform:false,literal:false,constant:None},true)).await }?;
                if let Some(Some(model))=writes.get(index){translate_returned(&mut result,model,&bindings,false);residency::returned(&mut result,locations.as_deref());}
                residency::output(&mut result,name,residency::OutputKind::Written(index),&mut locations,&view_arguments);
                if !views_closed && let Some(call)=view_call{view_contracts::defer_resource_outputs(&mut result, true, |slot| self.view_model.result(call, view_contracts::Output::Written(index, slot)));}
                if outputs::declared(d,index){outputs::apply_ownership(&mut result,place.ty(),0,&guards);}
                let Returned::OwnedValue(mut value)=result else{unreachable!()};proof=bounds::Proof::capture(&value.value);value.value.proof=proof.clone();owned_output=Some(Returned::OwnedValue(value));
            }
            unsafe { self.world.call(self.assign_owned_proof(&place, proof, false)).await }?;
            if let Some(value)=owned_output{unsafe { self.world.call(self.assign_owned_place(&place,value)).await }?;}
            self.initialize_output(&place,&guards);
        }
        for (index,place) in written_stage {
            let guards=unsafe { self.world.call(outputs::guards(self,d,index,place.ty(),&output_inputs,output_value.as_ref())).await }?;
            self.initialize_output(&place,&guards);
        }
        if syntax.is_some(){self.view_uses.after(span);}
        let Some(ty) = result else {
            for name in held { unsafe { self.world.call(self.finish_scoped_argument(&name, span)).await }?; }
            return Ok(Some(Returned::Unit));
        };
        let value = Value {
            ty,
            regs: values,
            proof: bounds::Proof::default(),
            literal: false,
            uniform: false,
            constant: None,
        };
        let mut returned = unsafe { self.world.call(self.template_returned(value, true)).await }?;
        if let Some(model) = &model {
            translate_returned(&mut returned, model, &bindings,false);
            if !task_return_sources.is_empty() && let (Some(value),Some(model))=(returned.view_value_mut(),model.view_value()) {
                for &(component,source) in &task_return_sources {
                    let borrow=model.proof.view_borrow(component);
                    let mut projected=BTreeMap::new();
                    for original in &borrow.sources {
                        let view::Source::TaskOutput{task,projection:view::TaskProjection::Returned(part,
                            Some(ValueIdentity::TaskCompletion(input,slot)))}=original else{continue;};
                        let Some((output,_))=completion_slots.get(input) else{continue;};
                        let marker=self.reg(Scalar::U32);
                        self.emit(InstKind::LoadLocal(marker,output.slots[3+slot]));
                        let actual=task.at_call(&bindings).task_projection(view::TaskProjection::Returned(*part,None));
                        let selected=self.bind_work_task_return_sources(&actual,*part,marker,0,&|builder,word|
                            output.payload_source(builder,word));
                        projected.insert(original.clone(),selected);
                    }
                    let at_call=|source:&view::Source|projected.get(source).cloned()
                        .unwrap_or_else(||source.clone().at_call(&bindings));
                    let selected=self.select_task_return_sources(&borrow,component,source,|source,when| {
                        let when=bounds::Condition::guard(when.clone()).projected_case(true, &bindings);
                        at_call(source).restricted(&when)
                    });
                    if let Some(selected)=selected {
                        value.proof.set_view_borrow(component,selected);
                    }else if !projected.is_empty(){
                        let actual=borrow.map_sources_at_call(&bindings, |source, _| at_call(&source));
                        value.proof.set_view_borrow(component,actual);
                    }
                }
            }
            residency::returned(&mut returned, locations.as_deref());
        }
        residency::output(&mut returned, name,residency::OutputKind::Returned, &mut locations,&view_arguments);
        if !views_closed && let Some(call)=view_call{view_contracts::defer_resource_outputs(&mut returned, true, |slot| self.view_model.result(call, view_contracts::Output::Returned(slot)));}
        if let (Some(call),Some(value))=(view_call,returned.view_value_mut()) {
            for component in view_contracts::components(&value.ty){
                let actual=value.proof.view_borrow(component);
                let resolved=self.view_model.result(call,view_contracts::Output::Returned(ModelOutput::Value(component)));
                if actual.content_inputs()||actual.empty()||actual.pending()||actual.unresolved(){value.proof.set_view_borrow(component,resolved);}
            }
        }
        if let Some(model) = &model {
            fn input_elements(location:&residency::Residency,definition:outputs::Contract<'_>,env:&BTreeMap<String,Binding>)->application::ElementFacts {
                match location {
                    residency::Residency::Selected(when,a,b)=>input_elements(a,definition,env).selected(input_elements(b,definition,env),when),
                    residency::Residency::Absent=>application::ElementFacts::Unknown,
                    residency::Residency::Origins(origins)=>{
                        let mut result:Option<application::ElementFacts>=None;
                        for origin in origins {
                            let facts=if let residency::Origin::Input(input)=origin {
                                let binding=&env[&definition.parameter_name(input.parameter)];
                                let mut paths=input.fields.split(|part|!matches!(part,residency::Part::Field(_)))
                                    .map(|fields|fields.iter().filter_map(|part|match part{residency::Part::Field(field)=>Some(*field),_=>None}).collect::<Vec<_>>()).collect::<Vec<_>>();
                                if let Binding::DataReference(reference)=binding && let Some(path)=paths.get_mut(1){path.splice(0..0,reference.projection.iter().copied());}
                                contracts::selected_data(binding,&paths).map(|data|data.elements.clone()).unwrap_or_default()
                            }else{application::ElementFacts::Unknown};
                            result=Some(match result{Some(old)=>old.common(facts),None=>facts});
                        }
                        result.unwrap_or_default()
                    },
                }
            }
            view_contracts::visit_resource_outputs::<false>(model, |root, path, source| {
                if let Some((_, source)) = source
                    && matches!(source.elements, application::ElementFacts::Input(_))
                    && let Some(target) = view_contracts::resource_output_mut(&mut returned, &path.owned(root))
                {
                    let location = source.residency.at_call(&bindings);
                    target.elements = input_elements(&location, d, &env);
                }
            });
        }
        let pending=match &returned {
            Returned::OwnedValue(value)=>Some(self.hold_binding(Binding::OwnedValue(value.clone()))),
            Returned::Dataset(data)=>Some(self.hold_binding(Binding::ApplicationData(data.clone()))),
            _=>None,
        };
        let borrow=returned.view_value().map(|value|value.proof.typed_view_borrow(&value.ty)).unwrap_or_default();
        for name in held {
            let resources=self.env.get(&name).into_iter().flat_map(Binding::application_resources).filter(|data|data.ownership==application::Ownership::Owned).map(|data|data.root.identity()).collect::<Vec<_>>();
            for identity in resources {
                let resource=self.data_borrow(&[identity]);
                self.check_view_requirement(view::Requirement::Unborrowed{resource,borrow:borrow.clone(),kind:view::Exclusion::Ownership,span})?;
            }
            unsafe { self.world.call(self.finish_scoped_argument(&name, span)).await }?;
        }
        if let Some(value)=returned.view_value() {
            let resources=match &returned{Returned::OwnedValue(value)=>value.resources(),_=>Vec::new()};
            self.require_view_available(value,&resources,span)?;
        }
        if let Some(pending)=pending {self.env.remove(&pending);}
        Ok(Some(returned))
    }
    pub(super) fn bind_work_task_return_sources(
        &mut self,borrow:&view::Borrow,component:usize,origin:Reg,base:u32,
        load:&impl Fn(&mut Self,u32)->Reg,
    )->view::Borrow {
        let mut projected=BTreeMap::new();
        for source in &borrow.sources {
            let view::Source::TaskOutput{task,projection:view::TaskProjection::Returned(part,
                Some(ValueIdentity::TaskWorkCompletion(payload,word)))}=source else {continue;};
            let payload=base+payload;
            let marker=load(self,payload+word);
            let actual=task.task_projection(view::TaskProjection::Returned(*part,None));
            let selected=self.bind_work_task_return_sources(&actual,*part,marker,payload,load);
            projected.insert(source.clone(),selected);
        }
        self.bind_task_return_sources(borrow,component,origin,|source|
            projected.get(&source).cloned().unwrap_or_else(||view::Borrow::source(source)))
    }

    fn bind_task_return_sources(
        &mut self,borrow:&view::Borrow,component:usize,origin:Reg,
        translate:impl Fn(view::Source)->view::Borrow,
    )->view::Borrow {
        let bindings=bounds::OutputBindings::from([(ValueIdentity::TaskReturnSource(component),ValueIdentity::Register(origin))]);
        self.select_task_return_sources(borrow,component,origin,|source,when|
            translate(source.clone()).restricted(&when.output_bound(&bindings)))
            .unwrap_or_else(||borrow.bind_guards(&bindings).map_sources(translate))
    }
    fn select_task_return_sources(
        &mut self, borrow:&view::Borrow, component:usize, origin:Reg,
        translate:impl Fn(&view::Source,&bounds::Clause)->view::Borrow,
    )->Option<view::Borrow> {
        if !borrow.inputs.is_empty()||!borrow.calls.is_empty()||!borrow.reads.is_empty(){return None;}
        let alternatives=borrow.sources.entries().map(|(source,when)| {
            let origins=when.canonical().task_return_sources(component)?;
            Some((translate(source,&when),origins))
        }).collect::<Option<Vec<_>>>()?;
        completion_sources::select_task_return_groups(self,origin,alternatives)
    }
}
fn append_actual(actual: &mut Vec<Option<bounds::Proof>>, value: &Value) {
    let proof = bounds::Proof::capture(value);
    for i in 0..value.regs.len() {
        actual.push(Some(proof.project(&[i], value.regs.len())));
    }
}
fn view_outputs(contract:&Contract)->view_contracts::Interface {
    let mut outputs=BTreeMap::new();
    if let Some(value) = &contract.returned {
        view_contracts::model_outputs(value, |slot, borrow| {
            outputs.insert(view_contracts::Output::Returned(slot), borrow);
        });
    }
    for (parameter, value) in contract.written.iter().enumerate() {
        if let Some(value) = value {
            view_contracts::model_outputs(value, |slot, borrow| {
                outputs.insert(view_contracts::Output::Written(parameter, slot), borrow);
            });
        }
    }
    view_contracts::Interface{outputs,access:contract.view_access.as_ref().unwrap().clone(),initialization:contract.initialization.clone().unwrap()}
}
#[repr(C)]
struct ReturnAliasFunction {
    unit: *const c_void,
    body: crate::ir::dataflow::Node,
}

#[repr(C)]
struct ReturnAliasCall {
    function: ReturnAliasFunction,
    bindings: *const c_void,
    parameters: usize,
}

#[repr(C)]
struct ReturnAliasOrigin { present: u32, value: Reg }

#[repr(C)]
struct ReturnAliasHost {
    ir: crate::ir::dataflow::Host,
    module: *const c_void,
    call: unsafe extern "C" fn(*const c_void, *const c_void, *const c_void) -> ReturnAliasCall,
    arguments: unsafe extern "C" fn(*const c_void, usize) -> crate::ir::dataflow::Span,
    origin: unsafe extern "C" fn(*const c_void) -> ReturnAliasOrigin,
    compiled: unsafe extern "C" fn(*const c_void, usize, usize) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.ir_return_alias::returned_input_aliases"]
    fn b_returned_input_aliases(function: ReturnAliasFunction, host: ReturnAliasHost,
        result: *mut c_void, emit: unsafe extern "C" fn(*mut c_void, usize, usize));
}

unsafe extern "C" fn return_alias_call(
    module: *const c_void, caller: *const c_void, call: *const c_void,
) -> ReturnAliasCall {
    use crate::ir::dataflow::Node;
    let call = unsafe { &*call.cast::<Call>() };
    let caller = unsafe { &*caller.cast::<Unit>() };
    let module = unsafe { &*module.cast::<Module>() };
    let mut result = ReturnAliasCall {
        function: ReturnAliasFunction { unit: std::ptr::null(), body: Node::EMPTY },
        bindings: std::ptr::null(),
        parameters: 0,
    };
    if let CallTarget::Defined(name) = &call.target {
        let bindings = call.memory_use.and_then(|memory| caller.view_model.call_at_memory(memory, false))
            .map(|(_, entry)| entry);
        if let Some((bindings, unit)) = bindings.zip(module.units.get(name).and_then(Option::as_ref)) {
            result = ReturnAliasCall {
                function: ReturnAliasFunction {
                    unit: std::ptr::from_ref(unit).cast(),
                    body: unit.function.as_ref().map_or(Node::EMPTY,
                        |function| Node::value_code(&function.body)),
                },
                bindings: std::ptr::from_ref(bindings).cast(),
                parameters: unit.contract.inputs.len(),
            };
        }
    }
    result
}

unsafe extern "C" fn return_alias_arguments(
    call: *const c_void, parameter: usize,
) -> crate::ir::dataflow::Span {
    use crate::ir::dataflow::Span;
    let call = unsafe { &*call.cast::<view_contracts::Call>() };
    let origins = call.arguments.get(&ValueIdentity::Register(parameter))
        .and_then(|proof| proof.origins.first()).map_or(&[][..], |origins| origins.as_slice());
    Span::slice(origins)
}

unsafe extern "C" fn return_alias_origin(identity: *const c_void) -> ReturnAliasOrigin {
    match unsafe { *identity.cast::<ValueIdentity>() } {
        ValueIdentity::Register(value) => ReturnAliasOrigin { present: 1, value },
        _ => ReturnAliasOrigin { present: 0, value: 0 },
    }
}

unsafe extern "C" fn compiled_return_alias(unit: *const c_void, component: usize, input: usize) -> u32 {
    let unit = unsafe { &*unit.cast::<Unit>() };
    let part = match unit.contract.returned.as_ref() {
        Some(Returned::Value(value)) => Some((value.as_ref(), component)),
        Some(Returned::OwnedValue(value)) => Some((&value.value, component)),
        Some(Returned::Dataset(value)) if component == 0 => Some((&value.root, 0)),
        Some(Returned::Dataset(value)) if component == 1 => Some((&value.length, 0)),
        _ => None,
    };
    let identity = ValueIdentity::Register(input);
    u32::from(part.is_some_and(|(value, index)| {
        match value.proof.origins.get(index).filter(|origins| !origins.is_empty()) {
            Some(origins) => origins.contains(&identity),
            None => ValueIdentity::Register(value.regs[index]) == identity,
        }
    }))
}

fn returned_input_aliases(module: &Module, name: &str) -> Vec<(usize, usize)> {
    use crate::ir::dataflow::{HOST, Node};
    let unit = module.units[name].as_ref().unwrap();
    let mut aliases = Vec::new();
    if let Some(function) = unit.function.as_ref().filter(|_| unit.contract.returned.is_some()) {
        unsafe extern "C" fn emit(result: *mut c_void, component: usize, input: usize) {
            unsafe { &mut *result.cast::<Vec<(usize, usize)>>() }.push((component, input));
        }
        // The module and its IR outlive the synchronous B query. Only the resulting
        // component pairs survive so the original returned proof can be updated.
        unsafe {
            b_returned_input_aliases(
                ReturnAliasFunction { unit: std::ptr::from_ref(unit).cast(), body: Node::value_code(&function.body) },
                ReturnAliasHost {
                    ir: HOST, module: std::ptr::from_ref(module).cast(), call: return_alias_call,
                    arguments: return_alias_arguments, origin: return_alias_origin, compiled: compiled_return_alias,
                },
                std::ptr::from_mut(&mut aliases).cast(), emit,
            );
        }
    }
    aliases
}

type ViewOutputs = Vec<(String, view_contracts::SolvedFunction)>;

struct ViewSource<'a> {
    source: &'a Source,
    span: Span,
    input_access: &'a [Access],
}

#[derive(Default)]
struct ViewWork<'a> {
    functions: BTreeMap<String, &'a view_contracts::Function>,
    sources: BTreeMap<String, ViewSource<'a>>,
    closed: BTreeMap<String, view_contracts::Interface>,
}

struct ViewObservation {
    observer: Arc<crate::compiler::BorrowSolveObserver>,
    functions: Vec<(String, Source, Span)>,
}

impl ViewObservation {
    fn observe(&self, phase: crate::compiler::BorrowSolvePhase<'_>) {
        use crate::compiler::{BorrowSolveEvent, BorrowSolveFunction};
        let functions = self.functions.iter().map(|(name, source, span)| {
            BorrowSolveFunction { name, source, span: *span }
        }).collect::<Vec<_>>();
        (self.observer)(BorrowSolveEvent { phase, functions: &functions });
    }

    fn storage(self: &Arc<Self>) -> Arc<view_contracts::StorageObserver> {
        let observation = self.clone();
        Arc::new(move |function, storage| observation.observe(
            crate::compiler::BorrowSolvePhase::Storage { function, storage },
        ))
    }
}

impl ViewWork<'_> {
    fn observation(&self, worker: &crate::compiler::Worker) -> Option<Arc<ViewObservation>> {
        let observer = worker.compiler().borrow_solve_observer.clone()?;
        let functions = self.sources.iter().map(|(name, unit)| {
            (name.clone(), unit.source.clone(), unit.span)
        }).collect();
        let observation = Arc::new(ViewObservation { observer, functions });
        observation.observe(crate::compiler::BorrowSolvePhase::Started);
        Some(observation)
    }

    fn solve(self, worker: &crate::compiler::Worker) -> Result<ViewOutputs> {
        let observation = self.observation(worker);
        let Self { functions, sources, closed } = self;
        let owns_input = |function: &str, id| match id {
            ValueIdentity::ResourceParameter(parameter, _) => sources[function].input_access[parameter] == Access::Value,
            _ => false,
        };
        let result = view_contracts::solve_views(worker, &functions, closed, owns_input,
            observation.as_ref().map(ViewObservation::storage));
        if let Some(observation) = &observation {
            observation.observe(crate::compiler::BorrowSolvePhase::Finished { succeeded: result.is_ok() });
        }
        validate_view_outputs(&sources, result?)
    }

    fn prepare(self, worker: &crate::compiler::Worker) -> (Result<view_contracts::PreparedViews>, Option<Arc<ViewObservation>>) {
        let observation = self.observation(worker);
        let Self { functions, sources, closed } = self;
        let owns_input = |function: &str, id| match id {
            ValueIdentity::ResourceParameter(parameter, _) => sources[function].input_access[parameter] == Access::Value,
            _ => false,
        };
        let prepared = view_contracts::PreparedViews::new(worker, &functions, closed, owns_input,
            observation.as_ref().map(ViewObservation::storage));
        (prepared, observation)
    }
}

fn validate_view_outputs(
    sources: &BTreeMap<String, ViewSource<'_>>, outputs: ViewOutputs,
) -> Result<ViewOutputs> {
    for (name, solved) in &outputs {
        if solved.interface.outputs.values().any(view::Borrow::has_local) {
            let unit = &sources[name];
            return unit.source.fail(unit.span,"B227","地址不能返回或输出当前函数的局部存储");
        }
    }
    Ok(outputs)
}

fn view_work<'a>(units: &'a Units, root: Option<&str>) -> Option<ViewWork<'a>> {
    let mut work = ViewWork::default();
    let mut pending = root.map(|name| vec![name.to_owned()]).unwrap_or_else(|| {
        units.iter().filter_map(|(name, unit)| {
            unit.as_ref().unwrap().contract.view_access.is_none().then(|| name.clone())
        }).collect()
    });
    while let Some(name) = pending.pop() {
        if work.functions.contains_key(&name) || work.closed.contains_key(&name) { continue; }
        let unit = units[&name].as_ref()?;
        if unit.contract.view_access.is_some() {
            work.closed.insert(name, view_outputs(&unit.contract));
        } else {
            pending.extend(unit.view_model.calls.iter().map(|call| call.function.clone()));
            work.sources.insert(name.clone(), ViewSource {
                source: &unit.source, span: unit.span, input_access: &unit.input_access,
            });
            work.functions.insert(name, &unit.view_model);
        }
    }
    Some(work)
}

fn resolve_views(world: &World, module: &mut Module, root: Option<&str>) -> Result<()> {
    if let Some(name) = root
        && let Some(outcome) = module.units.get_mut(name).and_then(Option::as_mut)
            .and_then(|unit| unit.module_view.as_mut()).and_then(std::sync::OnceLock::take)
    {
        publish_views(module, outcome?);
        return Ok(());
    }
    if let Some(work) = view_work(&module.units, root) {
        let solved = work.solve(&world.worker)?;
        publish_views(module, solved);
    }
    Ok(())
}

pub(crate) struct ModuleViews {
    units: Units,
    signatures: crate::frontend::declarations::Directory<Arc<InstanceSignature>>,
    resources: crate::application::Resources,
    programs: Vec<Option<PendingProgram>>,
    roots: BTreeSet<String>,
    owners: BTreeMap<String, usize>,
    jobs: Vec<ModuleViewJob>,
    dependencies: Vec<ViewDependency>,
    diagnostics: Vec<usize>,
}

struct ModuleViewJob {
    members: Vec<String>,
    prepared: std::sync::Mutex<Option<(Arc<view_contracts::PreparedViews>, Option<Arc<ViewObservation>>)>>,
    functions: Box<[std::sync::Mutex<Option<Result<view_contracts::SolvedFunction>>>]>,
    result: std::sync::OnceLock<Result<ViewOutputs>>,
}

impl ModuleViews {
    pub(crate) fn len(&self) -> usize { self.jobs.len() }

    pub(crate) fn dependencies(&self) -> &[ViewDependency] { &self.dependencies }

    pub(crate) fn solve(&self, worker: &crate::compiler::Worker, index: usize) {
        self.jobs[index].result.get_or_init(|| self.solve_group(worker, index));
    }

    pub(crate) fn view_functions(&self, worker: &crate::compiler::Worker, index: usize) -> usize {
        let job = &self.jobs[index];
        let prepared = job.prepared.lock().unwrap().take();
        if let Some((_, observation)) = prepared {
            let mut outputs = Vec::with_capacity(job.members.len());
            let result = job.members.iter().zip(job.functions.iter()).try_for_each(|(name, function)| {
                let solved = function.lock().unwrap().take().unwrap()?;
                outputs.push((name.clone(), solved));
                Ok(())
            });
            if let Some(observation) = observation {
                observation.observe(crate::compiler::BorrowSolvePhase::Finished { succeeded: result.is_ok() });
            }
            job.result.get_or_init(|| result.and_then(|()| self.validate_group(outputs)));
            return 0;
        }
        let (prepared, observation) = match self.group(index) {
            Ok(work) => work.prepare(worker),
            Err(error) => (Err(error), None),
        };
        match prepared {
            Ok(prepared) => {
                *job.prepared.lock().unwrap() = Some((Arc::new(prepared), observation));
                job.members.len()
            }
            Err(error) => {
                if let Some(observation) = observation {
                    observation.observe(crate::compiler::BorrowSolvePhase::Finished { succeeded: false });
                }
                job.result.get_or_init(|| Err(error));
                0
            }
        }
    }

    pub(crate) fn solve_function(&self, worker: &crate::compiler::Worker, group: usize, index: usize) {
        let job = &self.jobs[group];
        let name = &job.members[index];
        let prepared = job.prepared.lock().unwrap().as_ref().unwrap().0.clone();
        let solved = prepared.finish(worker, name, &self.units[name].as_ref().unwrap().view_model);
        *job.functions[index].lock().unwrap() = Some(solved);
    }

    pub(crate) async fn prepare_device_function(
        &self, device: &crate::compiler::GraphDevice, group: usize, index: usize,
    ) -> view_contracts::PreparedViewEffects {
        let job = &self.jobs[group];
        let name = &job.members[index];
        let prepared = job.prepared.lock().unwrap().as_ref().unwrap().0.clone();
        prepared.prepare_on_device(device, name, &self.units[name].as_ref().unwrap().view_model).await
    }

    pub(crate) fn finish_device_function(
        &self, worker: &crate::compiler::Worker, group: usize, index: usize, effects: view_contracts::PreparedViewEffects,
    ) {
        let job = &self.jobs[group];
        let name = &job.members[index];
        let prepared = job.prepared.lock().unwrap().as_ref().unwrap().0.clone();
        let solved = prepared.finish_prepared(worker, name, &self.units[name].as_ref().unwrap().view_model, effects);
        *job.functions[index].lock().unwrap() = Some(solved);
    }

    fn validate_group(&self, outputs: ViewOutputs) -> Result<ViewOutputs> {
        for (name, solved) in &outputs {
            if solved.interface.outputs.values().any(view::Borrow::has_local) {
                let unit = self.units[name].as_ref().unwrap();
                return unit.source.fail(unit.span,"B227","地址不能返回或输出当前函数的局部存储");
            }
        }
        Ok(outputs)
    }

    fn solve_group(&self, worker: &crate::compiler::Worker, index: usize) -> Result<ViewOutputs> {
        self.group(index)?.solve(worker)
    }

    fn group(&self, index: usize) -> Result<ViewWork<'_>> {
        let mut work = ViewWork::default();
        for name in &self.jobs[index].members {
            let unit = self.units[name].as_ref().unwrap();
            work.functions.insert(name.clone(), &unit.view_model);
            work.sources.insert(name.clone(), ViewSource {
                source: &unit.source, span: unit.span, input_access: &unit.input_access,
            });
            for call in &unit.view_model.calls {
                let callee = &call.function;
                let producer = self.owners.get(callee).copied();
                if producer == Some(index) || work.closed.contains_key(callee) { continue; }
                let interface = if let Some(producer) = producer {
                    let outputs = self.jobs[producer].result.get().unwrap().as_ref().map_err(Clone::clone)?;
                    outputs.iter().find(|(name, _)| name == callee).unwrap().1.interface.clone()
                } else {
                    view_outputs(&self.units[callee].as_ref().unwrap().contract)
                };
                work.closed.insert(callee.clone(), interface);
            }
        }
        Ok(work)
    }

    fn solve_inline(&self, world: &World, entry: &str) -> Result<()> {
        let mut levels = vec![0; self.len()];
        for edge in &self.dependencies {
            levels[edge.consumer] = levels[edge.consumer].max(levels[edge.producer] + 1);
        }
        let mut batches = vec![Vec::new(); levels.iter().max().map_or(0, |level| level + 1)];
        for (index, level) in levels.into_iter().enumerate() {
            batches[level].push(index);
        }
        for jobs in batches {
            crate::parallel::try_map(&world.worker, jobs, Clone::clone, |worker, index| {
                self.solve(worker, index);
                Ok::<_, std::convert::Infallible>(())
            }).map_err(|error| match error {
                crate::parallel::Error::Work(error) => match error {},
                crate::parallel::Error::Resource(error) => crate::compiler::diagnostic(&world.modules[entry].source().path, error),
            })?;
        }
        Ok(())
    }
}

fn publish_views(module: &mut Module, outputs: ViewOutputs) {
    fn scalar_values(value:&mut Value,bindings:&BTreeMap<ValueIdentity,bounds::Proof>){
        value.proof=value.proof.substitute_values(bindings);
        value.constant=value.constant.take().or_else(||value.proof.known_value(&value.ty));
    }
    fn returned_values(value:&mut Returned,bindings:&BTreeMap<ValueIdentity,bounds::Proof>){
        match value {
            Returned::Unit=>{},
            Returned::Value(value)=>scalar_values(value,bindings),
            Returned::Dataset(value)=>{
                scalar_values(&mut value.root,bindings);scalar_values(&mut value.length,bindings);
                for fact in value.prefixes.values_mut(){*fact=fact.substitute_values(bindings);}
                if let Some(elements)=value.elements.known_mut(){returned_values(elements,bindings);}
            },
            Returned::OwnedValue(value)=>{
                scalar_values(&mut value.value,bindings);
                for payload in value.payloads.iter_mut().flatten(){returned_values(payload,bindings);}
            },
        }
    }

    for (name, view_contracts::SolvedFunction { interface, memory, values }) in outputs {
        let aliases=returned_input_aliases(module,&name);
        let unit=module.units.get_mut(&name).unwrap().as_mut().unwrap();
        unit.module_view = None;
        let contract=&mut unit.contract;
        contract.view_access=Some(interface.access);
        contract.initialization=Some(interface.initialization);
        if let Some(values)=values {
            for model in contract.returned.iter_mut().chain(contract.written.iter_mut().flatten()){returned_values(model,&values);}
        }

        if let Some(model)=&mut contract.returned{for(component,input)in aliases{
            let(value,component)=match model{
                Returned::Value(value)=>(value.as_mut(),component),
                Returned::OwnedValue(value)=>(&mut value.value,component),
                Returned::Dataset(value)=>if component==0{(&mut value.root,0)}else{(&mut value.length,0)},
                Returned::Unit=>unreachable!(),
            };
            value.proof.origins.resize(value.regs.len());
            let origins=&mut value.proof.origins[component];let id=ValueIdentity::Register(input);
            if !origins.contains(&id){origins.push(id);}
        }}
        for (output, borrow) in interface.outputs {
            let (model, slot) = match output {
                view_contracts::Output::Returned(slot) => (contract.returned.as_mut(), slot),
                view_contracts::Output::Written(parameter, slot) => (contract.written[parameter].as_mut(), slot),
            };
            if let Some(model) = model {
                view_contracts::write_model_output(model, &slot, borrow);
            }
        }
        if let Some(function)=&mut unit.function {
            address::apply_memory(&mut function.body.code,&memory,&function.body.locals);
        }
    }
}
// Borrow current contracts; own decoded dependencies from compiled definitions,
// including private callees without reconstructing their source declarations.
pub(super) struct ResidencyContracts<'a> {
    units: &'a Units,
    decoded: &'a BTreeMap<String, residency::Contract>,
}

impl<'a> ResidencyContracts<'a> {
    pub(super) fn get(&self, name: &str) -> &'a residency::Contract {
        self.units.get(name).and_then(Option::as_ref)
            .map_or_else(|| &self.decoded[name], |unit| &unit.contract.residency)
    }
}


enum ResidencyRoots<'a> {
    Module(std::iter::Rev<std::collections::btree_map::Iter<'a, String, Option<Unit>>>),
    Range {
        callee: Option<&'a str>,
        origins: std::collections::btree_set::IntoIter<String>,
    },
}

impl<'a> ResidencyRoots<'a> {
    fn next(&mut self) -> Option<std::borrow::Cow<'a, str>> {
        use std::borrow::Cow;
        match self {
            Self::Module(roots) => roots.find_map(|(name, unit)|
                unit.as_ref().map(|_| Cow::Borrowed(name.as_str()))),
            Self::Range { callee, origins } => callee.take().map(Cow::Borrowed)
                .or_else(|| origins.next().map(Cow::Owned)),
        }
    }
}

#[derive(Clone, Copy)]
#[repr(C)]
struct ResidencyContractWork {
    name: crate::names::Bytes,
    provider: *const std::ffi::c_void,
}

impl ResidencyContractWork {
    fn end() -> Self {
        Self { name: crate::names::Bytes::absent(), provider: std::ptr::null() }
    }

    fn new(name: &str, provider: Option<&crate::Definition>) -> Self {
        Self { name: crate::names::Bytes::new(name), provider: provider.map_or(std::ptr::null(), |value| std::ptr::from_ref(value).cast()) }
    }
}

#[repr(u32)]
enum ResidencyContractState { End, Known, Loaded, Failed }

#[repr(C)]
struct ResidencyContractStep {
    state: ResidencyContractState,
    work: ResidencyContractWork,
}

type ResidencyContext = *mut std::ffi::c_void;

#[repr(C)]
struct ResidencyContractHost {
    root: unsafe extern "C" fn(ResidencyContext) -> ResidencyContractWork,
    begin: unsafe extern "C" fn(ResidencyContext, ResidencyContractWork),
    next: unsafe extern "C" fn(ResidencyContext, *const std::ffi::c_void) -> ResidencyContractStep,
}

unsafe extern "C" {
    #[link_name = "bootstrap.ownership_path::walk_residency_contracts"]
    fn walk_residency_contracts(context: ResidencyContext, host: ResidencyContractHost);
}

struct ResidencyImports<'a> {
    world: &'a World,
    module: &'a Module,
    imports: Option<&'a mut BTreeMap<String, Vec<u8>>>,
    roots: ResidencyRoots<'a>,
    outputs: residency::Outputs,
    decoded: BTreeMap<String, Contract>,
    dependencies: std::collections::btree_set::IntoIter<String>,
    error: Option<Diagnostic>,
}

impl ResidencyImports<'_> {

    fn enqueue(&mut self, name: &str, provider: Option<&crate::Definition>) -> Result<Option<ResidencyContractWork>> {
        if self.outputs.contains_key(name) {
            return Ok(None);
        }
        if let Some((symbol, unit)) = self.module.units.get_key_value(name)
            .and_then(|(name, unit)| unit.as_ref().map(|unit| (name, unit)))
        {
            let contract = &unit.contract;
            self.outputs.insert(symbol.clone(), residency::output_paths(contract.returned.as_ref(), &contract.written));
            let owner = self.world.declarations.compiled_function(symbol).map(|(_, declaration, _)| declaration);
            return Ok(Some(ResidencyContractWork::new(symbol, owner)));
        }
        self.load(name.to_owned(), provider).map(Some)
    }
    fn load(&mut self, name: String, owner: Option<&crate::Definition>) -> Result<ResidencyContractWork> {
        use crate::module::codec::Decode;
        // A compiled call owns the table from which its private dependencies are read.
        let supplied = match owner {
            Some(definition) => definition.compiled.as_ref()
                .and_then(|contracts| contracts.get(&name))
                .map(|bytes| (definition, bytes.as_slice())),
            None => self.world.declarations.compiled_function(&name)
                .map(|(_, definition, bytes)| (definition, bytes)),
        };
        let (definition, bytes) = supplied
            .ok_or_else(|| Diagnostic {
                source: self.module.units.values().find_map(Option::as_ref).unwrap().source.clone(),
                span: Span::default(),
                code: "B270",
                message: format!("已编译模块没有位置合同定义 {name}"),
            })?;
        let contract = Contract::from_bytes(bytes).map_err(|error| Diagnostic {
            source: definition.source.clone(),
            span: definition.function.span(),
            code: "B270",
            message: format!("模块函数接口错误：{error}"),
        })?;
        if let Some(inputs) = &self.world.build_declarations {
            inputs.borrow_mut().insert(crate::build::Declaration::CompiledContract {
                name: name.clone(),
                provider: definition.module.clone(),
            });
        }
        if let Some(imports) = &mut self.imports {
            imports.insert(name.clone(), bytes.to_vec());
        }
        self.outputs.insert(name.clone(), residency::output_paths(contract.returned.as_ref(), &contract.written));
        let inserted = self.decoded.entry(name).insert_entry(contract);
        // B owns work order. The decoded table retains the name's bytes until that work ends.
        Ok(ResidencyContractWork::new(inserted.key(), Some(definition)))
    }
}

unsafe extern "C" fn residency_import_root(context: ResidencyContext) -> ResidencyContractWork {
    let query = unsafe { &mut *context.cast::<ResidencyImports<'_>>() };
    while let Some(name) = query.roots.next() {
        match query.enqueue(&name, None) {
            Ok(Some(work)) => return work,
            Ok(None) => {},
            Err(error) => {
                query.error = Some(error);
                break;
            }
        }
    }
    ResidencyContractWork::end()
}

unsafe extern "C" fn residency_import_begin(context: ResidencyContext, work: ResidencyContractWork) {
    let query = unsafe { &mut *context.cast::<ResidencyImports<'_>>() };
    let name = unsafe { work.name.text() };
    let contract = query.module.units.get(name).and_then(Option::as_ref)
        .map_or_else(|| &query.decoded[name], |unit| &unit.contract);
    query.dependencies = contract.residency_dependencies().into_iter();
}

unsafe extern "C" fn residency_import_next(
    context: ResidencyContext, owner: *const std::ffi::c_void,
) -> ResidencyContractStep {
    let query = unsafe { &mut *context.cast::<ResidencyImports<'_>>() };
    let mut step = ResidencyContractStep { state: ResidencyContractState::End, work: ResidencyContractWork::end() };
    if let Some(name) = query.dependencies.next() {
        // Each local instance is already an ordered root at the module's own close.
        if matches!(query.roots, ResidencyRoots::Module(_))
            && query.module.units.get(&name).is_some_and(Option::is_some)
        {
            step.state = ResidencyContractState::Known;
        } else {
            match query.enqueue(&name, unsafe { owner.cast::<crate::Definition>().as_ref() }) {
                Ok(Some(work)) => {
                    step.state = ResidencyContractState::Loaded;
                    step.work = work;
                }
                Ok(None) => step.state = ResidencyContractState::Known,
                Err(error) => {
                    step.state = ResidencyContractState::Failed;
                    query.error = Some(error);
                }
            }
        }
    }
    step
}

fn residency_contracts(
    world: &World,
    module: &Module,
    call: Option<&residency::Call>,
    imports: Option<&mut BTreeMap<String, Vec<u8>>>,
) -> Result<(BTreeMap<String, residency::Contract>, residency::Outputs)> {
    let roots = match call {
        Some(call) => ResidencyRoots::Range {
            callee: Some(&call.function),
            origins: residency::argument_dependencies(&call.arguments).into_iter(),
        },
        None => ResidencyRoots::Module(module.units.iter().rev()),
    };
    let mut query = ResidencyImports {
        world, module, imports, roots, outputs: BTreeMap::new(), decoded: BTreeMap::new(),
        dependencies: BTreeSet::new().into_iter(), error: None,
    };
    let host = ResidencyContractHost {
        root: residency_import_root, begin: residency_import_begin, next: residency_import_next,
    };
    unsafe { walk_residency_contracts(std::ptr::from_mut(&mut query).cast(), host) };
    if let Some(error) = query.error {
        return Err(error);
    }
    Ok((query.decoded.into_iter().map(|(name, contract)| (name, contract.residency)).collect(), query.outputs))
}

struct ResidencyExports<'a> {
    owner: &'a str,
    units: &'a BTreeMap<String, Unit>,
    entries: BTreeSet<String>,
    dependencies: std::collections::btree_set::IntoIter<String>,
    reachable: &'a BTreeSet<String>,
    output: BTreeSet<String>,
}

unsafe extern "C" fn residency_export_root(context: ResidencyContext) -> ResidencyContractWork {
    let query = unsafe { &mut *context.cast::<ResidencyExports<'_>>() };
    let Some(name) = query.entries.pop_last() else {
        return ResidencyContractWork::end();
    };
    let (symbol, unit) = query.units.get_key_value(&name).unwrap();
    if unit.function.is_some() && unit.module == query.owner {
        query.output.insert(name);
    }
    ResidencyContractWork::new(symbol, None)
}

unsafe extern "C" fn residency_export_begin(context: ResidencyContext, work: ResidencyContractWork) {
    let query = unsafe { &mut *context.cast::<ResidencyExports<'_>>() };
    let name = unsafe { work.name.text() };
    query.dependencies = query.units[name].contract.residency_dependencies().into_iter();
}

unsafe extern "C" fn residency_export_next(
    context: ResidencyContext, _owner: *const std::ffi::c_void,
) -> ResidencyContractStep {
    let query = unsafe { &mut *context.cast::<ResidencyExports<'_>>() };
    let mut step = ResidencyContractStep { state: ResidencyContractState::End, work: ResidencyContractWork::end() };
    if let Some(name) = query.dependencies.next() {
        step.state = ResidencyContractState::Known;
        if let Some((symbol, unit)) = query.units.get_key_value(&name)
            && unit.function.is_some() && unit.module == query.owner
            && query.reachable.contains(symbol)
            && !query.entries.contains(symbol)
            && query.output.insert(name)
        {
            step.state = ResidencyContractState::Loaded;
            step.work = ResidencyContractWork::new(symbol, None);
        }
    }
    step
}

fn export_residency_contracts(
    owner: &str, units: &BTreeMap<String, Unit>, entries: BTreeSet<String>, reachable: &BTreeSet<String>,
) -> BTreeSet<String> {
    let mut query = ResidencyExports {
        owner, units, entries, reachable, dependencies: BTreeSet::new().into_iter(),
        output: BTreeSet::new(),
    };
    let host = ResidencyContractHost {
        root: residency_export_root, begin: residency_export_begin, next: residency_export_next,
    };
    unsafe { walk_residency_contracts(std::ptr::from_mut(&mut query).cast(), host) };
    query.output
}

// 每个原函数持有自身Uses／Calls；调用者消费实际实参，不穷举递归后代。
fn resolve_residencies(
    world: &World,
    module: &mut Module,
    imports: Option<&mut BTreeMap<String, Vec<u8>>>,
) -> Result<()> {
    // Definition inputs retain their requirements in the existing call contract.
    fn unbound(value:&residency::Residency)->bool{match value{
        residency::Residency::Absent=>true,
        residency::Residency::Origins(origins)=>!origins.is_empty()&&origins.iter().all(|origin|matches!(origin,residency::Origin::Input(_))),
        residency::Residency::Selected(_,a,b)=>unbound(a)&&unbound(b),
    }}
    resolve_views(world,module,None)?;
    let (decoded, outputs) = residency_contracts(world, module, None, imports)?;
    let instances = module.units.values_mut()
        .map(|unit| unit.as_mut().unwrap())
        .filter(|unit| unit.function.is_some())
        .map(|unit| (&mut unit.contract.residency, &unit.residency, &unit.view_model.parameters,
            unit.contract.inputs.len(), &unit.source, unit.span))
        .collect::<Vec<_>>();
    crate::parallel::try_map(&world.worker, instances, |_| (),
        |_, (contract, usage, parameters, width, source, span)| {
            let parameters = residency::input_parameters(parameters, width);
            *contract = residency::infer(usage, &parameters, &outputs, source, span)?;
            Ok(())
        },
    ).map_err(|error| match error {
        crate::parallel::Error::Work(diagnostic) => diagnostic,
        crate::parallel::Error::Resource(error) => crate::compiler::diagnostic(std::path::Path::new("<residency>"), error),
    })?;
    let known = ResidencyContracts { units: &module.units, decoded: &decoded };
    for (name, unit) in &module.units {
        let unit = unit.as_ref().unwrap();
        if unit.function.is_none() { continue; }
        let parameters=residency::input_parameters(&unit.view_model.parameters,unit.contract.inputs.len());
        let frame_width=application::pointer_type().components.len();
        let pending=|id:&ValueIdentity|parameters.get(id).and_then(|proof|proof.known_identity(0)).is_some_and(|id|match id{
            ValueIdentity::Register(index)=>index>=frame_width,
            _=>true,
        });
        residency::check_calls(unit.residency.calls.iter().filter(|source| {
            let call = &source.call;
            !call.arguments.values().all(unbound)
            && !call.bindings.values().any(|proof|proof.any_scalar_identity(&pending))
            && !bounds::Clause::any_scalar_identity([&call.path],&pending)
        }),&known,&outputs)?;
        residency::check_loops(name,&unit.residency,&unit.contract.residency,&parameters,&outputs,&known,unit.input_access.len())?;
    }
    for unit in module.units.values_mut() {
        let unit = unit.as_mut().unwrap();
        if unit.function.is_none() { continue; }
        let contract = &mut unit.contract;
        for model in contract.written.iter_mut().chain(std::iter::once(&mut contract.returned)) {
            residency::resolve_returned(model, &outputs);
        }
    }
    Ok(())
}
fn walk_calls<F: FnMut(&mut Inst, bool)>(code: &mut [Inst], visit: &mut F) {
    use crate::ir::dataflow::Span;

    #[repr(C)]
    struct Fields { first: Span, second: Span, call: u32, cleanup: u32 }

    unsafe extern "C-unwind" {
        #[link_name = "codec.ir_dataflow::visit_mutable_calls"]
        fn visit_mutable_calls(code: Span, fields: unsafe extern "C" fn(*mut Inst) -> Fields,
            context: *mut c_void, visit: unsafe extern "C-unwind" fn(*mut c_void, *mut Inst, u32));
    }

    unsafe extern "C" fn fields(position: *mut Inst) -> Fields {
        let mut output = Fields { first: Span::EMPTY, second: Span::EMPTY, call: 0, cleanup: 0 };
        // Nested spans must retain the exclusive loan of the original IR.
        match unsafe { &mut (*position).kind } {
            InstKind::Call(_) => output.call = 1,
            InstKind::Scope(body) => output.first = Span::mutable(body),
            InstKind::Cleanup { body, .. } => {
                output.first = Span::mutable(body);
                output.cleanup = 1;
            }
            InstKind::If { yes, no, .. } => {
                output.first = Span::mutable(yes);
                output.second = Span::mutable(no);
            }
            InstKind::Loop { condition, body, .. } => {
                output.first = Span::mutable(condition);
                output.second = Span::mutable(body);
            }
            _ => {}
        }
        output
    }

    unsafe extern "C-unwind" fn visit_call<F: FnMut(&mut Inst, bool)>(
        context: *mut c_void, call: *mut Inst, cleanup: u32,
    ) {
        unsafe { (&mut *context.cast::<F>())(&mut *call, cleanup != 0) };
    }

    unsafe { visit_mutable_calls(Span::mutable(code), fields, ptr::from_mut(visit).cast(), visit_call::<F>); }
}

pub(super) fn calls<F: FnMut(&mut Call)>(code: &mut [Inst], visit: &mut F) {
    walk_calls(code, &mut |instruction, _| {
        let InstKind::Call(call) = &mut instruction.kind else { unreachable!() };
        visit(call);
    });
}
pub(super) struct Finalized {
    pub functions: Vec<FunctionBody>,
    pub imports: BTreeMap<String, Vec<u8>>,
    module_imports: BTreeMap<String, Contract>,
    module_exports: BTreeMap<String, Option<Contract>>,
    pub resources: crate::application::Resources,
    unframed: BTreeSet<String>,
    framed: BTreeSet<String>,
    fallible: BTreeSet<String>,
    ranges: Vec<ModuleRange>,
}
// The original call keeps its actual Frame binding only until the same module's
// Dataset contract closes. No function body or resource graph is reconstructed.
fn dataset_write_regions(borrow:&DatasetBorrow,context:&view_contracts::Call,contract:&Contract)->BTreeSet<(u32,u32)> {
let mut regions=BTreeSet::new();
for effect in contract.view_access.as_ref().unwrap() {
    let view_contracts::Access::Dataset{borrows,when,access,..}=effect else{continue};
    if !access.writes(){continue;}
    let path=bounds::Clause::both(&context.path, &when.projected_case(true, &context.arguments));
    if !path.possible(){continue;}
    for(source,when)in borrows.sources.entries() {
        let path=bounds::Clause::both(&path, &bounds::Condition::guard(when).projected_case(true, &context.arguments));
        if !path.possible(){continue;}
        let view::Source::Position(origin)=source else{continue};
        for(source,when)in origin.resources().sources.entries() {
            if !matches!(source,view::Source::Data(input)|view::Source::Parameter(input,_)if *input==ValueIdentity::ResourceParameter(borrow.parameter,0)){continue;}
            if !bounds::Clause::both(&path, &bounds::Condition::guard(when).projected_case(true, &context.arguments)).possible(){continue;}
            regions.extend(origin.layout.parts.iter().zip(origin.words.iter()).map(|((scalar,_),word)|(*word,scalar.size())));
        }
    }
}
    regions
}
#[repr(C)]
struct DatasetWriteRegion {
    word: u32,
    bytes: u32,
}

#[repr(C)]
struct DatasetWriteHost {
    select: unsafe extern "C-unwind" fn(*mut c_void, usize) -> usize,
    next: unsafe extern "C-unwind" fn(*mut c_void) -> DatasetWriteRegion,
    field: unsafe extern "C-unwind" fn(*mut c_void) -> Reg,
    offset: unsafe extern "C-unwind" fn(*mut c_void, Reg, u32) -> Reg,
    emit: unsafe extern "C-unwind" fn(*mut c_void, Reg, u32),
}

unsafe extern "C-unwind" {
    #[link_name = "bootstrap.call_arguments::lower_call_dataset_writes"]
    fn lower_call_dataset_writes(context: *mut c_void, count: usize, host: DatasetWriteHost);
}

struct DatasetWriteOutput<'a, 'b> {
    code: Vec<InstKind>,
    registers: &'a mut Vec<Scalar>,
    arguments: &'a mut [CallArgument],
    model: &'a view_contracts::Function,
    contract: &'a dyn Fn(&str) -> &'b Contract,
    regions: std::collections::btree_set::IntoIter<(u32, u32)>,
    borrow: Option<(Box<DatasetBorrow>, usize)>,
}

impl DatasetWriteOutput<'_, '_> {
    fn register(&mut self, scalar: Scalar) -> Reg {
        let reg = self.registers.len();
        self.registers.push(scalar);
        reg
    }

    fn constant(&mut self, scalar: Scalar, bits: Bits) -> Reg {
        let reg = self.register(scalar);
        self.code.push(InstKind::Constant(reg, scalar, bits));
        reg
    }

    fn values(&self, argument: usize) -> &[Reg] {
        let CallArgument::Value { values, .. } = &self.arguments[argument] else { unreachable!() };
        values
    }
}

unsafe extern "C-unwind" fn select_dataset_write(context: *mut c_void, argument: usize) -> usize {
    let output = unsafe { &mut *context.cast::<DatasetWriteOutput<'_, '_>>() };
    let CallArgument::Value { dataset_borrow, .. } = &mut output.arguments[argument] else { return 0 };
    let Some(borrow) = dataset_borrow.take() else { return 0 };
    let call = &output.model.calls[borrow.call];
    output.regions = dataset_write_regions(&borrow, call, (output.contract)(&call.function)).into_iter();
    output.borrow = Some((borrow, argument));
    output.regions.len()
}

unsafe extern "C-unwind" fn next_dataset_write(context: *mut c_void) -> DatasetWriteRegion {
    let output = unsafe { &mut *context.cast::<DatasetWriteOutput<'_, '_>>() };
    let (word, bytes) = output.regions.next().unwrap();
    DatasetWriteRegion { word, bytes }
}

unsafe extern "C-unwind" fn dataset_write_field(context: *mut c_void) -> Reg {
    let output = unsafe { &mut *context.cast::<DatasetWriteOutput<'_, '_>>() };
    let (_, argument) = output.borrow.as_ref().unwrap();
    let source = output.values(*argument)[3];
    let field = output.register(Scalar::U64);
    output.code.push(InstKind::Cast { dst: field, src: source });
    field
}

unsafe extern "C-unwind" fn dataset_write_offset(context: *mut c_void, field: Reg, word: u32) -> Reg {
    let output = unsafe { &mut *context.cast::<DatasetWriteOutput<'_, '_>>() };
    let word = output.constant(Scalar::U64, Bits::from(word));
    let offset = output.register(Scalar::U64);
    output.code.push(InstKind::Binary { dst: offset, op: BinaryOp::IAdd, a: field, b: word });
    offset
}

unsafe extern "C-unwind" fn emit_dataset_write(context: *mut c_void, offset: Reg, bytes: u32) {
    let output = unsafe { &mut *context.cast::<DatasetWriteOutput<'_, '_>>() };
    let bytes = output.constant(Scalar::U32, Bits::from(bytes));
    let result = application::pointer_type();
    let outputs = result.components.iter().map(|(scalar, _)| output.register(*scalar)).collect();
    let value = |ty, values| CallArgument::Value {
        #[cfg(feature = "compiler")]
        origin: None,
        ty,
        values,
        dataset_borrow: None,
    };
    let (borrow, argument) = output.borrow.as_ref().unwrap();
    let inputs = output.values(*argument);
    let address = application::runtime_call(
        "address",
        vec![
            value(application::pointer_type(), borrow.frame.to_vec()),
            value(Ty::scalar(Scalar::U32), vec![borrow.handle]),
            value(Ty::scalar(Scalar::U64), vec![offset]),
            value(Ty::scalar(Scalar::U32), vec![bytes]),
            value(Ty::scalar(Scalar::U64), vec![inputs[2]]),
            value(Ty::scalar(Scalar::U32), vec![inputs[1]]),
        ],
        Some(result), outputs, None, None,
    );
    output.code.push(address.kind);
}

const DATASET_WRITE_HOST: DatasetWriteHost = DatasetWriteHost {
    select: select_dataset_write,
    next: next_dataset_write,
    field: dataset_write_field,
    offset: dataset_write_offset,
    emit: emit_dataset_write,
};

fn lower_dataset_borrows<'a>(
    body: &mut ValueCode,
    model: &view_contracts::Function,
    contract: &impl Fn(&str) -> &'a Contract,
    sealed: bool,
) {
    let registers = &mut body.registers;
    walk_calls(&mut body.code, &mut |instruction, cleanup| {
        let InstKind::Call(call) = &mut instruction.kind else { unreachable!() };
        if sealed {
            call.failure = None;
            call.memory_use = None;
        }
        // Call fields are also transient in cleanup bodies. Their address
        // preparation belongs to the original cleanup producer.
        if cleanup {
            return;
        }
        let count = call.arguments.len();
        let mut output = DatasetWriteOutput {
            code: Vec::new(), registers, arguments: &mut call.arguments, model, contract,
            regions: BTreeSet::new().into_iter(), borrow: None,
        };
        unsafe { lower_call_dataset_writes(ptr::from_mut(&mut output).cast(), count, DATASET_WRITE_HOST) };
        if !output.code.is_empty() {
            let mut before = output.code;
            before.push(std::mem::replace(&mut instruction.kind, InstKind::Scope(Vec::new())));
            instruction.kind = InstKind::Scope(before.into_iter().map(|kind| Inst {
                source_site: instruction.source_site.clone(),
                generated_origin: instruction.generated_origin.clone(),
                ..Inst::new(kind)
            }).collect());
        }
    });
}

fn seal_module_calls(world: &World, units: &mut Units) -> Result<()> {
    let mut contracts = BTreeMap::new();
    let mut bodies = Vec::new();
    for (name, unit) in units {
        let unit = unit.as_mut().unwrap();
        contracts.insert(name.as_str(), &unit.contract);
        if let Some(function) = &mut unit.function {
            bodies.push((&mut function.body, &unit.view_model));
        }
        unit.context = None;
    }
    crate::parallel::try_map(&world.worker, bodies, |_| (), |_, (body, model)| {
        lower_dataset_borrows(body, model, &|callee| contracts[callee], true);
        Ok::<_, std::convert::Infallible>(())
    }).map_err(|error| match error {
        crate::parallel::Error::Resource(error) => crate::compiler::diagnostic(std::path::Path::new("<call-ir>"), error),
        crate::parallel::Error::Work(error) => match error {},
    })?;
    Ok(())
}

// The B effect graph borrows the original flag through the final propagation.
#[repr(C)]
struct EffectUnit {
    name: Bytes,
    code: IrSpan,
    roots: IrSpan,
    outputs: IrSpan,
    flag: *mut bool,
}

unsafe extern "C-unwind" {
    #[link_name = "bootstrap.ir_call_effects::infer_call_effects"]
    fn infer_call_effects(
        count: usize, cursor: *mut c_void,
        next: unsafe extern "C-unwind" fn(*mut c_void) -> EffectUnit,
        ir: IrHost, failures: u32,
    );
}

fn effect_unit(name: &str, unit: &mut Unit, failures: bool) -> EffectUnit {
    let Unit { contract, function, .. } = unit;
    let mut row = EffectUnit {
        name: Bytes::new(name),
        code: IrSpan::EMPTY,
        roots: IrSpan::EMPTY,
        outputs: IrSpan::EMPTY,
        flag: if failures { &mut contract.fallible } else { &mut contract.frame },
    };
    if let Some(function) = function {
        let body = &function.body;
        row.code = IrSpan::slice(&body.code);
        if !failures {
            row.roots = IrSpan::slice(&body.inputs[..2]);
            row.outputs = IrSpan::slice(&body.outputs);
        }
    }
    row
}

unsafe extern "C-unwind" fn next_failure(cursor: *mut c_void) -> EffectUnit {
    let units = unsafe { &mut *cursor.cast::<btree_map::IterMut<'_, String, Option<Unit>>>() };
    let (name, unit) = units.next().unwrap();
    effect_unit(name, unit.as_mut().unwrap(), true)
}

unsafe extern "C-unwind" fn next_frame(cursor: *mut c_void) -> EffectUnit {
    let units = unsafe { &mut *cursor.cast::<btree_map::IterMut<'_, String, Unit>>() };
    let (name, unit) = units.next().unwrap();
    effect_unit(name, unit, false)
}

fn failure_effects(module: &mut Module) {
    let mut units = module.units.iter_mut();
    unsafe { infer_call_effects(units.len(), ptr::from_mut(&mut units).cast(), next_failure, dataflow::HOST, 1) };
}

fn frame_effects(units: &mut BTreeMap<String, Unit>) {
    let mut units = units.iter_mut();
    unsafe { infer_call_effects(units.len(), ptr::from_mut(&mut units).cast(), next_frame, dataflow::HOST, 0) };
}

struct FailureContext<'a> {
    program: &'a Program,
    output_scopes: &'a mut usize,
    view_model: &'a mut view_contracts::Function,
    residency: &'a mut residency::Inputs,
    task_completions: Option<&'a BTreeMap<TaskCompletionSource, Vec<(Ty, [Reg; 2])>>>,
    range: bool,
}

async fn failure_scope(
    world:&World,scope:FailureScope,error:Reg,registers:&mut Vec<Scalar>,
    locals:&mut BTreeMap<usize,Ty>,context:&mut FailureContext<'_>,module:&mut Module,existing:Option<usize>,
)->Result<Vec<Inst>> {
    let mut b=Builder::from_checked(world,&scope.scope,context.program,scope.domain,
        scope.source_definition,scope.source_context,scope.binding_uses);
    b.application=Some(application::Context { frame: scope.frame, range: context.range });
    if let Some(completions)=context.task_completions {b.task_completions=completions.clone();}
    b.env=scope.env;b.path=scope.path;b.initialized=scope.initialized;
    b.control_uniform=scope.control_uniform;b.calls=scope.calls;
    b.source_site=scope.source_site;b.in_function=true;
    b.registers=std::mem::take(registers);b.locals=std::mem::take(locals);
    b.output_scopes=*context.output_scopes;
    b.functions=std::mem::take(module);
    b.view_model=std::mem::take(context.view_model);
    b.residency=std::mem::take(context.residency);
    let initialization=b.view_model.initialization.len();
    let slot=match existing{Some(slot)=>slot,None=>{let slot=b.local_slots(&Ty::scalar(Scalar::U64)).0[0];b.emit(InstKind::StoreLocal(slot,error));slot}};
    b.pending_error=Some(PendingError::Exit(slot));
    // Failure cancels ordinary future uses; the original F consumers remain live.
    b.env.retain(|name,binding|!name.starts_with('\0')||match binding {
        Binding::ApplicationData(data)=>data.ownership.may_own(),
        Binding::OwnedValue(value)=>value.ownership.may_own(),
        _=>false,
    });
    for place in scope.consumed {
        if b.borrowed_element_storage(&place) {
            let arguments = b.error_position_arguments(&place, error, b.scope.span())?;
            b.emit(application::runtime_call("error_consume", arguments, None, Vec::new(), None, None).kind);
        }
        unsafe { world.call(b.move_owned_place(&place)).await }?;
    }
    for output in scope.task_outputs {unsafe { world.call(output.complete_if_ready(&mut b)).await }?;}
    unsafe { world.call(b.release_application_data(None,view::Borrow::default())).await }?;
    // A failed call keeps the caller's original location facts for surviving loans.
    let loans = b.env.values().filter_map(|binding| {
        let Binding::ApplicationData(data) = binding else { return None; };
        let application::DataLayout::Parameter { parameter, .. } = data.layout else { return None; };
        data.returns_loan_on_error()
            .then(|| (parameter, Returned::Dataset(data.clone())))
    }).collect::<Vec<_>>();
    let path = b.residency_path();
    for (parameter, mut loan) in loans {
        unsafe { world.call(b.normalize_element_facts(&mut loan, b.scope.span())).await }?;
        residency::visit(&mut loan, &mut residency::Input::new(parameter), &mut |data, input| {
            if data.ownership.may_own() {
                let entry = residency::Residency::input(input.model());
                if entry != data.residency {
                    let active = data.ownership.presence().condition().assume(&path, true);
                    b.residency.same(&entry, &data.residency, b.scope.source(), b.scope.span(), &active);
                }
            }
        });
    }
    let result=b.reg(Scalar::U64);
    b.emit(InstKind::LoadLocal(result,slot));
    b.emit(InstKind::Raise(result));
    // These writes happen on a failed execution, never promise normal outputs.
    b.view_model.initialization.truncate(initialization);
    for(memory,usage)in b.view_model.uses.iter().enumerate(){
        let count=match &usage.requirement{view::Requirement::Memory{snapshots:Some(snapshots),..}=>snapshots.len(),view::Requirement::Dataset{values:Some(_),..}=>1,_=>0};
        for component in 0..count{
            let id=ValueIdentity::MemoryValue(memory,component);b.view_model.parameters.insert(id,id);
        }
    }
    *context.output_scopes=b.output_scopes;
    *context.view_model=b.view_model;
    *context.residency=b.residency;
    *registers=b.registers;*locals=b.locals;*module=b.functions;
    Ok(b.code)
}
// Physical instruction and World owners for the B failure walk.
mod failure_ir {
    use super::{FailureContext, FailureContinuation, FailureScope, Module, World, Result};
    use crate::names::Bytes;
    use crate::check::application;
    use crate::ir::{CallArgument, GeneratedOrigin, Inst, InstKind, Reg, Scalar, SourceSite, Ty, ValueCode};
    use crate::ir::dataflow::{self, Host, Span};
    use std::{collections::{BTreeMap, BTreeSet}, ffi::c_void, mem::MaybeUninit, ptr, sync::Arc};

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct Word { present: u32, value: usize }
    #[derive(Clone, Copy)]
    #[repr(C)]
    struct EffectRead {
        known: *const BTreeSet<String>,
        ir: Host,
        contains: unsafe extern "C-unwind" fn(*const BTreeSet<String>, Bytes) -> u32,
    }

    unsafe extern "C-unwind" fn contains_effect(known: *const BTreeSet<String>, name: Bytes) -> u32 {
        // A defined target lends the bytes of its original String.
        let name = unsafe { name.text() };
        u32::from(unsafe { &*known }.contains(name))
    }

    #[repr(C)]
    struct LowerNode {
        present: u32, source: *mut Inst, operation: *const InstKind,
        first: *mut Vec<Inst>, second: *mut Vec<Inst>, body: Span, slot: usize,
        error: Word, error_slot: *mut Option<Reg>,
        continuation: u32, payload: *mut c_void,
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    struct LowerHost {
        effects: EffectRead,
        next: unsafe extern "C-unwind" fn(*mut c_void) -> LowerNode,
        reg: unsafe extern "C-unwind" fn(*mut c_void, Scalar) -> Reg,
        capture: unsafe extern "C-unwind" fn(*mut c_void, *const Inst, *mut c_void, u32),
        set_error: unsafe extern "C-unwind" fn(*mut Option<Reg>, Reg),
        original: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>),
        preserve: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, *mut InstKind),
        emit: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, *mut InstKind),
        take: unsafe extern "C" fn(*mut c_void, *mut c_void),
        blocks_bytes: usize,
        runtime: Bytes,
        registers: unsafe extern "C-unwind" fn(*const c_void) -> usize,
        replace: unsafe extern "C-unwind" fn(*mut Inst, *mut InstKind),
        join: unsafe extern "C-unwind" fn(*mut c_void, *mut Vec<Inst>, Reg, Reg, Reg),
    }
    #[repr(C)]
    struct FailureBlock {
        owner: *mut c_void,
        output: *mut Vec<Inst>,
        yes: *mut Vec<Inst>,
        no: *mut Vec<Inst>,
        joined: *mut Vec<Inst>,
        unjoined: *mut Vec<Inst>,
        scratch: *mut InstKind,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct WalkHost {
        lower: LowerHost,
        state: *mut c_void,
        bytes: usize,
        alignment: usize,
        open: unsafe extern "C-unwind" fn(*mut c_void, *mut c_void, *mut Vec<Inst>) -> FailureBlock,
        close: unsafe extern "C-unwind" fn(*mut c_void, u32),
    }

    #[repr(C)]
    struct FailureAction {
        block: *mut c_void,
        output: *mut Vec<Inst>,
        flags: u32,
        existing: u32,
        error: Reg,
        slot: usize,
    }

    unsafe extern "C-unwind" {
        #[link_name = "bootstrap.ir_failure::start_failure_walk"]
        fn start_failure_walk(input: *mut Vec<Inst>, host: WalkHost) -> *mut c_void;
        #[link_name = "bootstrap.ir_failure::run_failure_walk"]
        fn run_failure_walk(current: &mut *mut c_void, host: WalkHost) -> FailureAction;
        #[link_name = "bootstrap.ir_failure::release_failure_walk"]
        fn release_failure_walk(current: *mut c_void, host: WalkHost);
    }

    struct Walk { current: *mut c_void, host: WalkHost }
    impl Drop for Walk {
        fn drop(&mut self) { unsafe { release_failure_walk(self.current, self.host) }; }
    }

    struct State<'b, 'c, 'm> {
        registers: &'b mut Vec<Scalar>,
        locals: &'b mut BTreeMap<usize, Ty>,
        context: Option<FailureContext<'c>>,
        module: Option<&'m mut Module>,
    }

    struct Origin { site: Option<Arc<SourceSite>>, generated: Option<Arc<GeneratedOrigin>> }
    struct Block<'b, 'c, 'm> {
        state: *mut State<'b, 'c, 'm>,
        input: std::vec::IntoIter<Inst>,
        destination: *mut Vec<Inst>,
        current: Option<Inst>,
        origin: Option<Origin>,
        scope: Option<Box<FailureScope>>,
        output: Vec<Inst>,
        arms: [Vec<Inst>; 4],
        scratch: MaybeUninit<InstKind>,
    }

    unsafe extern "C-unwind" fn open(slot: *mut c_void, state: *mut c_void, code: *mut Vec<Inst>) -> FailureBlock {
        let block = slot.cast::<Block<'_, '_, '_>>();
        unsafe {
            block.write(Block {
                state: state.cast(), input: std::mem::take(&mut *code).into_iter(), destination: code,
                current: None, origin: None, scope: None, output: Vec::new(), arms: Default::default(),
                scratch: MaybeUninit::uninit(),
            });
            let arms = (&raw mut (*block).arms).cast::<Vec<Inst>>();
            FailureBlock {
                owner: slot, output: &raw mut (*block).output,
                yes: arms, no: arms.add(1), joined: arms.add(2), unjoined: arms.add(3),
                scratch: (*block).scratch.as_mut_ptr(),
            }
        }
    }

    unsafe extern "C-unwind" fn close(block: *mut c_void, publish: u32) {
        let block = block.cast::<Block<'_, '_, '_>>();
        unsafe {
            if publish != 0 {
                *(*block).destination = std::mem::take(&mut (*block).output);
            }
            ptr::drop_in_place(block);
        }
    }

    fn host(known: &BTreeSet<String>) -> LowerHost {
        LowerHost {
            effects: EffectRead { known, ir: dataflow::HOST, contains: contains_effect },
            next, reg, capture, set_error, original, preserve, emit,
            take: dataflow::take_block, blocks_bytes: size_of::<Vec<Inst>>(),
            runtime: Bytes::new(crate::application::RUNTIME_LIBRARY), registers, replace: replace_read, join,
        }
    }
    pub(super) async fn run(world: &World, body: &mut ValueCode, context: Option<FailureContext<'_>>, known: &BTreeSet<String>, module: Option<&mut Module>) -> Result<(bool,bool)> {
        let mut state = State { registers: &mut body.registers, locals: &mut body.locals, context, module };
        let host = WalkHost {
            lower: host(known), state: ptr::from_mut(&mut state).cast(),
            bytes: size_of::<Block<'_, '_, '_>>(), alignment: align_of::<Block<'_, '_, '_>>(), open, close,
        };
        let mut walk = Walk { current: unsafe { start_failure_walk(&mut body.code, host) }, host };
        loop {
            let action = unsafe { run_failure_walk(&mut walk.current, walk.host) };
            if action.block.is_null() {
                return Ok((action.flags & 1 != 0, action.flags & 2 != 0));
            }
            let scope = unsafe { (*action.block.cast::<Block<'_, '_, '_>>()).scope.take().unwrap() };
            let state = unsafe { &mut *host.state.cast::<State<'_, '_, '_>>() };
            let code = unsafe { world.call(super::failure_scope(world, *scope, action.error,
                state.registers, state.locals, state.context.as_mut().unwrap(),
                state.module.as_deref_mut().unwrap(), (action.existing != 0).then_some(action.slot))).await }?;
            unsafe { *action.output = code; }
        }
    }

    unsafe extern "C-unwind" fn next(context: *mut c_void) -> LowerNode {
        let owner=unsafe { &mut *context.cast::<Block<'_, '_, '_>>() };
        owner.origin=None; owner.scope=None; owner.current=owner.input.next();
        let mut node=LowerNode {
            present: 0, source: ptr::null_mut(), operation: ptr::null(), first: ptr::null_mut(), second: ptr::null_mut(),
            body: Span::EMPTY, slot: 0, error: Word { present: 0, value: 0 },
            error_slot: ptr::null_mut(), continuation: 0, payload: ptr::null_mut(),
        };
        if let Some(instruction)=owner.current.as_mut() {
            node.present=1; node.source=ptr::from_mut(instruction); node.operation=&raw const instruction.kind;
            match &mut instruction.kind {
                InstKind::Cleanup { slot, body, failure } => {
                    node.slot=*slot; node.body=Span::mutable(body); node.first=ptr::from_mut(body);
                    node.continuation=if failure.is_some() {2} else {0}; node.payload=ptr::from_mut(failure).cast();
                }
                InstKind::Call(call) => {
                    node.error=Word { present: u32::from(call.error.is_some()), value: call.error.unwrap_or(0) };
                    node.error_slot=ptr::from_mut(&mut call.error); node.payload=ptr::from_mut(&mut call.failure).cast();
                    node.continuation=match &call.failure {
                        None => 0, Some(FailureContinuation::Return) => 1,
                        Some(FailureContinuation::Scope(_)) => 2,
                        Some(FailureContinuation::Cleanup(slot)) => { node.slot=*slot; 3 }
                    };
                }
                InstKind::Scope(body) => { node.first=ptr::from_mut(body); }
                InstKind::If { yes, no, .. } => { node.first=ptr::from_mut(yes); node.second=ptr::from_mut(no); }
                InstKind::Loop { condition, body, .. } => { node.first=ptr::from_mut(condition); node.second=ptr::from_mut(body); }
                _ => {}
            }
        }
        node
    }
    unsafe extern "C-unwind" fn reg(context: *mut c_void, scalar: Scalar) -> Reg {
        let state=unsafe { &mut *(*context.cast::<Block<'_, '_, '_>>()).state };
        let result=state.registers.len();state.registers.push(scalar);result
    }
    unsafe extern "C-unwind" fn capture(context: *mut c_void, source: *const Inst, payload: *mut c_void, cleanup: u32) {
        let source=unsafe { &*source };
        let origin=Origin { site: source.source_site.clone(), generated: source.generated_origin.clone() };
        let scope=if cleanup!=0 {
            unsafe { (&mut *payload.cast::<Option<Box<FailureScope>>>()).take() }
        } else {
            match unsafe { (&mut *payload.cast::<Option<FailureContinuation>>()).take() } {
                Some(FailureContinuation::Scope(scope)) => Some(scope), _ => None,
            }
        };
        unsafe { (*context.cast::<Block<'_, '_, '_>>()).origin=Some(origin);(*context.cast::<Block<'_, '_, '_>>()).scope=scope; }
    }
    unsafe extern "C-unwind" fn set_error(slot: *mut Option<Reg>, value: Reg) { unsafe { *slot=Some(value); } }
    unsafe extern "C-unwind" fn original(context: *mut c_void, output: *mut Vec<Inst>) {
        let instruction=unsafe { (*context.cast::<Block<'_, '_, '_>>()).current.take().unwrap() };
        unsafe { (&mut *output).push(instruction); }
    }
    fn generated(context: *mut c_void, kind: InstKind) -> Inst {
        let origin=unsafe { (&*context.cast::<Block<'_, '_, '_>>()).origin.as_ref().unwrap() };
        Inst { source_site: origin.site.clone(), generated_origin: origin.generated.clone(), ..Inst::new(kind) }
    }
    unsafe extern "C-unwind" fn emit(context: *mut c_void, output: *mut Vec<Inst>, kind: *mut InstKind) {
        let instruction = generated(context, unsafe { kind.read() });
        unsafe { (&mut *output).push(instruction) };
    }

    unsafe extern "C-unwind" fn preserve(context: *mut c_void, output: *mut Vec<Inst>, kind: *mut InstKind) {
        let mut instruction = unsafe { (*context.cast::<Block<'_, '_, '_>>()).current.take().unwrap() };
        instruction.kind = unsafe { kind.read() };
        unsafe { (&mut *output).push(instruction) };
    }

    unsafe extern "C-unwind" fn join(context: *mut c_void, output: *mut Vec<Inst>, dst: Reg, previous: Reg, error: Reg) {
        let ty=Ty::scalar(Scalar::U64);
        let argument=|value|CallArgument::Value { origin: None, dataset_borrow: None, ty: ty.clone(), values: vec![value] };
        let call=application::runtime_call("error_join",vec![argument(previous),argument(error)],Some(ty),vec![dst],None,None);
        let instruction=generated(context,call.kind);unsafe { (&mut *output).push(instruction); }
    }
    unsafe extern "C-unwind" fn registers(context: *const c_void) -> usize {
        let block = unsafe { &*context.cast::<Block<'_, '_, '_>>() };
        unsafe { (&*block.state).registers.len() }
    }
    unsafe extern "C-unwind" fn replace_read(source: *mut Inst, kind: *mut InstKind) {
        unsafe { (*source).kind = kind.read() };
    }
}
use failure_ir::run as lower_failure_calls;
async fn lower_range_failures(
    world: &World, program: &mut Program, scopes: &mut BTreeMap<usize, RangeContext>,
    known: &BTreeSet<String>, module: &mut Module,
) -> Result<(bool, bool)> {
    let mut changed = false;
    let mut scoped = false;
    let mut stages = std::mem::take(&mut program.stages);
    for (&index, scope) in scopes {
        let stage = &mut stages[index];
        let mut body = ValueCode {
            entry_origin: None, generated_origin: None,
            registers: std::mem::take(&mut stage.registers),
            locals: std::mem::take(&mut stage.locals),
            code: std::mem::take(&mut stage.code),
            inputs: Vec::new(), outputs: Vec::new(),
        };
        let owner = FailureContext {
            program,
            output_scopes: &mut scope.output_scopes,
            view_model: &mut scope.view_model,
            residency: &mut scope.residency,
            task_completions: None,
            range: true,
        };
        let result = unsafe { world.call(lower_failure_calls(world, &mut body, Some(owner), known, Some(module))).await }?;
        changed |= result.0;
        scoped |= result.1;
        stage.registers = body.registers;
        stage.locals = body.locals;
        stage.code = body.code;
    }
    program.stages = stages;
    Ok((changed, scoped))
}

async fn lower_module_failures(
    world: &World, module: &mut Module,
    programs: &mut [(&mut Program, &mut BTreeMap<usize, RangeContext>)],
) -> Result<()> {
    loop {
        resolve_views(world,module,None)?;
        failure_effects(module);
        let known=module.units.iter().filter_map(|(name,unit)|unit.as_ref().unwrap().contract.fallible.then(||name.clone())).collect::<BTreeSet<_>>();
        let names=module.units.keys().cloned().collect::<Vec<_>>();
        let mut changed=false;let mut scoped=false;
        for name in names {
            let mut unit=module.units.get_mut(&name).unwrap().take().unwrap();
            if let Some(mut function)=unit.function.take() {
                let owner = unit.context.as_mut().map(|context| FailureContext {
                    program: &context.program,
                    output_scopes: &mut context.output_scopes,
                    view_model: &mut unit.view_model,
                    residency: &mut unit.residency,
                    task_completions: Some(&context.task_completions),
                    range: false,
                });
                let result=unsafe { world.call(lower_failure_calls(world,&mut function.body,owner,&known,Some(&mut *module))).await }?;
                changed|=result.0;scoped|=result.1;unit.function=Some(function);
            }
            *module.units.get_mut(&name).unwrap()=Some(unit);
        }
        for (program, scopes) in programs.iter_mut() {
            let result = unsafe { world.call(lower_range_failures(world, program, scopes, &known, module)).await }?;
            changed |= result.0;
            scoped |= result.1;
        }
        for index in 0..module.programs.len() {
            let mut pending = module.programs[index].take().unwrap();
            let result = unsafe { world.call(lower_range_failures(world, &mut pending.program, &mut pending.scopes, &known, module)).await }?;
            changed |= result.0;
            scoped |= result.1;
            module.programs[index] = Some(pending);
        }
        if scoped {
            for unit in module.units.values_mut() {
                let unit=unit.as_mut().unwrap();
                if unit.function.is_some(){unit.contract.view_access=None;}
            }
        }
        if !changed{break;}
    }
    seal_module_calls(world, &mut module.units)?;
    for (program, scopes) in programs.iter_mut() {
        resolve_range_views(&world.worker, module, program, scopes)?;
    }
    for index in 0..module.programs.len() {
        let mut pending = module.programs[index].take().unwrap();
        resolve_range_views(&world.worker, module, &mut pending.program, &pending.scopes)?;
        module.programs[index] = Some(pending);
    }
    Ok(())
}

async fn bind_range_body(
    world: &World, body: &mut ValueCode, framed: &impl Fn(&str) -> bool, fallible: &BTreeSet<String>,
    offset: Option<u32>, scoped: bool,
) -> Result<()> {
    let mut uses=false;
    calls(&mut body.code,&mut |call|uses|=matches!(&call.target,CallTarget::Defined(name)if framed(name)));
    if uses {
        let offset = offset.unwrap();
        let frame = match body.code.as_slice() {
            [Inst { kind: InstKind::Uniform(low, first), .. },
             Inst { kind: InstKind::Uniform(high, second), .. }, ..]
                if *first == offset && *second == offset + 4 => vec![*low, *high],
            _ => {
                let first = body.registers.len();
                body.registers.extend([Scalar::U32, Scalar::U32]);
                body.code.splice(0..0, [
                    Inst::new(InstKind::Uniform(first, offset)),
                    Inst::new(InstKind::Uniform(first + 1, offset + 4)),
                ]);
                vec![first, first + 1]
            }
        };
        calls(&mut body.code,&mut |call|{
            if matches!(&call.target,CallTarget::Defined(name)if framed(name)) {
                call.arguments.insert(0,CallArgument::Value{origin:Some(Arc::new(ArgumentOrigin::Frame)),dataset_borrow:None,ty:application::pointer_type(),values:frame.clone()});
            }
        });
    }
    if !scoped {
        unsafe { world.call(lower_failure_calls(world, body, None, fallible, None)).await }?;
    }
    calls(&mut body.code,&mut |call|call.failure=None);
    Ok(())
}
async fn bind_range_program(
    world: &World, program: &mut Program, framed: &impl Fn(&str) -> bool, fallible: &BTreeSet<String>,
    needs_frame: bool, scoped: impl Fn(usize) -> bool,
) -> Result<()> {
    if needs_frame && program.native_frame.is_none() {
        let offset=ir::align_up(program.uniform_bytes,8);
        program.native_frame=Some(offset);program.uniform_bytes=offset+8;
    }
    for (index, stage) in program.stages.iter_mut().enumerate() {
        let mut body=ValueCode{
            entry_origin:None,generated_origin:None,
            registers:std::mem::take(&mut stage.registers),locals:std::mem::take(&mut stage.locals),
            code:std::mem::take(&mut stage.code),inputs:Vec::new(),outputs:Vec::new(),
        };
        unsafe { world.call(bind_range_body(world, &mut body, framed, fallible, program.native_frame, scoped(index))).await }?;
        stage.registers=body.registers;stage.locals=body.locals;stage.code=body.code;
        let values=match &mut stage.operation{
            Operation::CustomReduce(value)=>Some(value),
            Operation::CustomScan(value)=>Some(&mut value.values),
            Operation::CustomSegmentedReduce(value)=>Some(&mut value.values),
            _=>None,
        };
        if let Some(values)=values {
            for body in values.project.iter_mut().chain([&mut values.identity,&mut values.combine]){
                unsafe { world.call(bind_range_body(world, body, framed, fallible, program.native_frame, false)).await }?;
            }
        }
    }
    Ok(())
}
fn resolve_range_views(
    worker: &crate::compiler::Worker,
    module: &Module, program: &mut Program, scopes: &BTreeMap<usize, RangeContext>,
) -> Result<()> {
    if scopes.is_empty() { return Ok(()); }
    let mut closed = BTreeMap::new();
    for call in scopes.values().flat_map(|scope| &scope.view_model.calls) {
        let callee = &call.function;
        if !closed.contains_key(callee) {
            let contract = &module.units[callee].as_ref().unwrap().contract;
            closed.insert(callee.clone(), view_outputs(contract));
        }
    }
    let ranges = scopes.iter().map(|(&index, scope)| (index, &scope.view_model));
    for (index, memory) in view_contracts::solve_range_memory(worker, ranges, closed)? {
        let stage = &mut program.stages[index];
        address::apply_memory(&mut stage.code, &memory, &stage.locals);
    }
    Ok(())
}

fn prune_frames(body: &mut ValueCode, unframed: &BTreeSet<String>) {
    calls(&mut body.code, &mut |call| {
        if matches!(&call.target, CallTarget::Defined(name) if unframed.contains(name)) {
            call.arguments.remove(0);
        }
    });
}

fn prepare_function(function: &mut FunctionBody, unframed: &BTreeSet<String>) {
    prune_frames(&mut function.body, unframed);
    if unframed.contains(&function.name) {
        function.parameters.remove(0);
        function.body.inputs.drain(..2);
        GeneratedOrigin::remove_input_prefix(&mut function.body.generated_origin, 2);
    }
    crate::optimize::value_code(&mut function.body);
}

impl crate::module::ModuleCodeBuild {
    pub(crate) unsafe fn lower(&self, worker: &crate::compiler::Worker, index: usize) -> Result<()> {
        if index < self.functions.len() {
            let function = unsafe { &mut *self.functions[index].get() };
            prepare_function(function, &self.unframed);
        } else {
            let range = unsafe { &mut *self.ranges[index - self.functions.len()].get() };
            let world = World::new(self.declarations.clone(), worker.clone());
            unsafe { world.run(bind_range_program(&world, &mut range.program, &|name| self.framed.contains(name), &self.fallible,
                range.needs_frame, |index| range.scoped.contains(&index))) }?;
            if let Some(source) = &range.deferred_source {
                crate::optimize::optimize(&mut range.program, worker)
                    .map_err(|error| crate::compiler::diagnostic(source, error))?;
            }
        }
        Ok(())
    }

    pub(crate) fn assemble(self) -> crate::module::ModuleCode {
        let mut functions: Vec<_> = self.functions.into_iter().map(std::cell::UnsafeCell::into_inner).collect();
        let mut resources = self.resources;
        resources.programs = self.ranges.into_iter().map(|slot| {
            let range = slot.into_inner();
            (range.target, range.program)
        }).collect();
        let resources = application::module_resources(&mut functions, resources);
        crate::module::ModuleCode { functions, resources }
    }
}

#[repr(C)]
struct DependencyOwner {
    present: u32,
    name: Bytes,
}

#[repr(C)]
struct DependencyUnit {
    body: IrSpan,
    module: Bytes,
}

type NativeUnits = BTreeMap<String, Unit>;
type Dependencies = BTreeSet<String>;

#[repr(C)]
struct DependencyVisit {
    output: *mut Dependencies,
    ir: IrHost,
    add: unsafe extern "C-unwind" fn(*mut Dependencies, Bytes),
}

#[repr(C)]
struct DependencySeed<'a> {
    roots: *mut btree_set::Iter<'a, String>,
    units: *const NativeUnits,
    owner: DependencyOwner,
    next: unsafe extern "C-unwind" fn(*mut btree_set::Iter<'_, String>) -> Bytes,
    lookup: unsafe extern "C-unwind" fn(*const NativeUnits, Bytes) -> DependencyUnit,
}

#[repr(C)]
struct DependencyClosure {
    units: *const NativeUnits,
    required: *mut Dependencies,
    owner: DependencyOwner,
    ir: IrHost,
    lookup: unsafe extern "C-unwind" fn(*const NativeUnits, Bytes) -> DependencyUnit,
    insert: unsafe extern "C-unwind" fn(*mut Dependencies, Bytes) -> u32,
}

#[repr(C)]
struct DependencyWork {
    data: *mut c_void,
    capacity: usize,
    count: usize,
}

impl Drop for DependencyWork {
    fn drop(&mut self) {
        // The B list owns this allocation and the original code owns the spans.
        unsafe { release_dependencies(self.data, self.capacity) };
    }
}

unsafe extern "C-unwind" {
    #[link_name = "bootstrap.ir_call_effects::collect_dependencies"]
    fn collect_dependencies(code: IrSpan, visit: DependencyVisit);
    #[link_name = "bootstrap.ir_call_effects::collect_program_dependencies"]
    fn collect_program_dependencies(stages: IrSpan, visit: DependencyVisit);
    #[link_name = "bootstrap.ir_call_effects::seed_dependencies"]
    fn seed_dependencies(seed: DependencySeed<'_>) -> DependencyWork;
    #[link_name = "bootstrap.ir_call_effects::expand_dependencies"]
    fn expand_dependencies(work: &mut DependencyWork, closure: DependencyClosure);
    #[link_name = "bootstrap.ir_call_effects::release_dependencies"]
    fn release_dependencies(data: *mut c_void, capacity: usize);
}

unsafe extern "C-unwind" fn insert_dependency(output: *mut Dependencies, name: Bytes) -> u32 {
    let name = unsafe { name.text() };
    let output = unsafe { &mut *output };
    u32::from(!output.contains(name) && output.insert(name.into()))
}

unsafe extern "C-unwind" fn add_dependency(output: *mut Dependencies, name: Bytes) {
    unsafe { insert_dependency(output, name) };
}

unsafe extern "C-unwind" fn next_dependency(roots: *mut btree_set::Iter<'_, String>) -> Bytes {
    unsafe { &mut *roots }.next().map_or_else(Bytes::absent, |name| Bytes::new(name))
}

unsafe extern "C-unwind" fn dependency_unit(units: *const NativeUnits, name: Bytes) -> DependencyUnit {
    let unit = &unsafe { &*units }[unsafe { name.text() }];
    let body = unit.function.as_ref().map_or(IrSpan::EMPTY, |function| IrSpan::slice(&function.body.code));
    DependencyUnit { body, module: Bytes::new(&unit.module) }
}

fn direct_dependencies(source: IrSpan, collect: unsafe extern "C-unwind" fn(IrSpan, DependencyVisit)) -> Dependencies {
    let mut output = Dependencies::new();
    unsafe { collect(source, DependencyVisit { output: &mut output, ir: dataflow::HOST, add: add_dependency }) };
    output
}

fn close_dependencies(units: &NativeUnits, required: &mut Dependencies, owner: Option<&str>) {
    let module = || DependencyOwner { present: u32::from(owner.is_some()), name: Bytes::new(owner.unwrap_or("")) };
    let mut pending = {
        let mut roots = required.iter();
        unsafe { seed_dependencies(DependencySeed { roots: &mut roots, units, owner: module(),
            next: next_dependency, lookup: dependency_unit }) }
    };
    // The set's root iterator ends before B publishes additional names into it.
    unsafe { expand_dependencies(&mut pending, DependencyClosure { units, required, owner: module(),
        ir: dataflow::HOST, lookup: dependency_unit, insert: insert_dependency }) };
}

async fn finalize(
    world:&World,
    mut module: Module,
    entries: BTreeSet<String>,
    mut root: Option<(&mut ValueCode,&view_contracts::Function)>,
    owner: Option<&str>,
    programs: &mut [(&mut Program, &mut BTreeMap<usize, RangeContext>)],
) -> Result<Finalized> {
    use crate::module::codec::Encode;
    unsafe { world.call(lower_module_failures(world,&mut module,programs)).await }?;
    let mut imports = BTreeMap::new();
    resolve_residencies(world, &mut module, Some(&mut imports))?;
    let mut resources = std::mem::take(&mut module.resources);
    let mut pending_programs = std::mem::take(&mut module.programs)
        .into_iter().map(Option::unwrap).collect::<Vec<_>>();
    let standalone = !programs.is_empty();
    let mut programs = programs.iter_mut().map(|(program, scopes)| (&mut **program, &**scopes, None))
        .chain(pending_programs.iter_mut().map(|pending|
            (&mut pending.program, &pending.scopes, pending.deferred_source.as_deref())))
        .map(|(program, scopes, source)| {
            let names=direct_dependencies(IrSpan::slice(&program.stages), collect_program_dependencies);
            (program, scopes, source, names)
        }).collect::<Vec<_>>();
    let mut reachable = entries.clone();
    for (_, _, _, names) in &programs { reachable.extend(names.iter().cloned()); }
    let mut units = std::mem::take(&mut module.units).into_iter()
        .map(|(name, unit)| (name, unit.unwrap()))
        .collect::<BTreeMap<_, _>>();
    close_dependencies(&units, &mut reachable, owner);
    if standalone {
        // Carry the external contracts of the whole emitted code closure.
        imports.retain(|name, _| reachable.contains(name));
    }
    let fallible=units.iter().filter_map(|(name,unit)|unit.contract.fallible.then(||name.clone())).collect::<BTreeSet<_>>();
    if let Some((body,model))=&mut root {
        lower_dataset_borrows(body,model,&|callee|&units[callee].contract,false);
    }
    frame_effects(&mut units);
    for (name, unit) in &mut units {
        if unit.c_abi && unit.contract.frame {
            return unit.source.fail(unit.span, "B263", "C入口的实际调用闭包需要Frame；C ABI不能隐式取得执行上下文");
        }
        if owner.is_none() && unit.function.is_none() && (!standalone || reachable.contains(name))
        {
            imports.insert(name.clone(), unit.contract.bytes());
        }
    }
    let mut range_frames = Vec::new();
    let mut deferred_frames = BTreeSet::new();
    for (program, scopes, source, names) in &mut programs {
        let mut needs_frame = false;
        for name in names.iter() {
            let unit = &units[name];
            if unit.contract.frame {
                if program.target() != Target::Cpu {
                    return unit.source.fail(unit.span, "B263", "该范围产物尚未交接真实Frame及同源资源定义");
                }
                needs_frame = true;
                if owner.is_some() {
                    deferred_frames.insert(name.clone());
                }
            }
        }
        if owner.is_some() {
            range_frames.push(needs_frame);
            continue;
        }
        unsafe { world.call(bind_range_program(world, program, &|name| units[name].contract.frame,
            &fallible, needs_frame, |index| scopes.contains_key(&index))).await }?;
        if let Some(source) = source {
            crate::optimize::optimize(program, &world.worker)
                .map_err(|error| crate::compiler::diagnostic(source, error))?;
        }
    }
    drop(programs);
    let ranges = if owner.is_some() {
        pending_programs.into_iter().zip(range_frames).map(|(pending, needs_frame)| ModuleRange {
            target: pending.target, program: pending.program, scoped: pending.scopes.into_keys().collect(),
            needs_frame, deferred_source: pending.deferred_source,
        }).collect()
    } else {
        resources.programs = pending_programs.into_iter().map(|pending| (pending.target, pending.program)).collect();
        Vec::new()
    };
    let exports = owner.map_or_else(BTreeSet::new, |owner| export_residency_contracts(owner, &units, entries, &reachable));
    let unframed = units.iter()
        .filter(|(name, unit)| reachable.contains(*name) && unit.function.is_some() && !unit.contract.frame)
        .map(|(name, _)| name.clone()).collect::<BTreeSet<_>>();
    if let Some((body,_)) = &mut root {
        prune_frames(body, &unframed);
        unsafe { world.call(lower_failure_calls(world,body,None,&fallible,None)).await }?;
    }
    let mut result = Finalized {
        functions: Vec::new(),
        imports,
        module_imports: BTreeMap::new(),
        module_exports: BTreeMap::new(),
        resources,
        unframed,
        framed: deferred_frames,
        fallible,
        ranges,
    };
    for (name, unit) in units {
        if let Some(owner) = owner
            && (unit.function.is_none() || unit.module != owner)
        {
            let contract = if unit.function.is_some() {
                unit.contract.module_output()
            } else {
                unit.contract
            };
            result.module_imports.insert(name, contract);
            continue;
        }
        if reachable.contains(&name) && let Some(mut function) = unit.function {
            function.fallible = unit.contract.fallible;
            if owner.is_some() {
                result.module_exports.insert(name.clone(), exports.contains(&name).then(|| unit.contract.module_output()));
            }
            result.functions.push(function);
        }
    }
    if owner.is_none() {
        for function in &mut result.functions {
            prepare_function(function, &result.unframed);
        }
    }
    Ok(result)
}
pub(super) async fn finish(world:&World, module: Module, root: &mut ValueCode, model:&view_contracts::Function) -> Result<Finalized> {
    let roots = direct_dependencies(IrSpan::slice(&root.code), collect_dependencies);
    unsafe { world.call(finalize(world, module, roots, Some((root,model)), None, &mut [])).await }
}
pub(super) async fn finish_program(
    world: &World, module: Module, mut program: Program,
    mut scopes: BTreeMap<usize, RangeContext>,
) -> Result<Program> {
    let mut finalized = unsafe { world.call(finalize(world, module, BTreeSet::new(), None, None, &mut [(&mut program, &mut scopes)])).await }?;
    application::lower_sdk_resources(&mut program, &mut finalized.functions, &mut finalized.resources);
    program.functions = finalized.functions.into();
    program.imports = finalized.imports;
    if program.native_frame.is_some() || !finalized.resources.types.is_empty() || !finalized.resources.programs.is_empty(){
        program.resources=Some(Box::new(finalized.resources));
    }
    Ok(program)
}

#[allow(dead_code)] // Returned by bootstrap.module_load.
#[derive(Clone, Copy)]
#[repr(u32)]
enum ModuleEntry {
    Native,
    DomainProgram,
    Check,
    Reject,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct ModulePlan {
    entry: ModuleEntry,
    query_domain: u32,
    publish: u32,
    schedule: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.module_load::native_module_plan"]
    fn native_module_plan(
        source: crate::syntax::wire::SignatureNode,
        compiled: u32,
        local: u32,
        domain: u32,
        public: u32,
        explicit: u32,
    ) -> ModulePlan;
}

#[repr(C)]
struct ModuleBindingSource {
    source: crate::syntax::wire::SignatureNode,
    compiled: u32,
    local: u32,
    domain: u32,
    exported: u32,
}

impl ModuleBindingSource {
    fn new(definition: &crate::Definition, entry: &str) -> Self {
        Self {
            source: definition.function.signature_node(),
            compiled: u32::from(definition.compiled.is_some()),
            local: u32::from(definition.module == entry),
            domain: u32::from(definition.execution == crate::frontend::Requirement::Domain),
            exported: u32::from(definition.public),
        }
    }

    fn requested(self) -> ModulePlan {
        unsafe { native_module_plan(self.source, self.compiled, self.local, self.domain, self.exported, 1) }
    }
}

#[derive(Clone, Copy)]
pub(crate) enum ModuleBinding {
    Declaration { index: u64, plan: ModulePlan },
    Requested(usize),
}

#[repr(C)]
struct ModuleBindingHost {
    context: *mut c_void,
    declaration: unsafe extern "C" fn(*const c_void, u64) -> ModuleBindingSource,
    schedule: unsafe extern "C" fn(*mut c_void, u64, ModulePlan),
}

unsafe extern "C" {
    #[link_name = "bootstrap.module_load::plan_module_bindings"]
    fn plan_module_bindings(declarations: usize, host: ModuleBindingHost);
}

struct ModuleBindingPlan<'a> {
    declarations: &'a crate::Declarations,
    entry: &'a str,
    bindings: Vec<ModuleBinding>,
}

unsafe extern "C" fn module_binding_source(context: *const c_void, index: u64) -> ModuleBindingSource {
    let planner = unsafe { &*context.cast::<ModuleBindingPlan<'_>>() };
    let (_, definition) = unsafe { planner.declarations.functions.ordered(index) };
    ModuleBindingSource::new(definition, planner.entry)
}

unsafe extern "C" fn add_module_binding(context: *mut c_void, index: u64, plan: ModulePlan) {
    let planner = unsafe { &mut *context.cast::<ModuleBindingPlan<'_>>() };
    planner.bindings.push(ModuleBinding::Declaration { index, plan });
}

pub(crate) fn module_bindings(declarations: &crate::Declarations, entry: &str, requested: usize) -> Vec<ModuleBinding> {
    let mut plan = ModuleBindingPlan { declarations, entry, bindings: Vec::new() };
    unsafe { plan_module_bindings(declarations.functions.len(), ModuleBindingHost {
        context: ptr::from_mut(&mut plan).cast(),
        declaration: module_binding_source,
        schedule: add_module_binding,
    }) };
    plan.bindings.extend((0..requested).map(ModuleBinding::Requested));
    plan.bindings
}

pub(crate) struct BoundModuleInstances {
    instances: Vec<crate::generics::Instance>,
    plan: ModulePlan,
}

pub(crate) struct ModuleInstanceArguments {
    types: Vec<crate::generics::TypeArgument>,
    values: Vec<u32>,
}

pub(crate) async fn module_instance_arguments(world: &World, index: u64) -> Result<Vec<ModuleInstanceArguments>> {
    let (_, definition) = unsafe { world.functions.ordered(index) };
    let function = &definition.function;
    let mut rows = Vec::new();
    unsafe { world.call(crate::generics::for_each_combination(world, &function.types(), &function.values(),
        (&definition.source, function.span(), &definition.module, &definition.imports),
        async |types, values| {
            rows.push(ModuleInstanceArguments { types, values: values.to_vec() });
            Ok(())
        },
    )).await }?;
    Ok(rows)
}

pub(crate) async fn bind_module_instance(
    world: &World, index: u64, input: ModuleInstanceArguments,
) -> Result<crate::generics::Instance> {
    let (key, definition) = unsafe { world.functions.ordered(index) };
    unsafe { world.call(crate::generics::instantiate(world, key, definition, input.types, &input.values)).await }
}

impl BoundModuleInstances {
    pub(crate) fn new(instances: Vec<crate::generics::Instance>, plan: ModulePlan) -> Self {
        Self { instances, plan }
    }
}

pub(crate) async fn bind_module_instances(
    world: &World,
    entry: &str,
    imported: Option<&crate::module::Imports>,
    requested: &[Result<crate::frontend::ExportRequest>],
    binding: ModuleBinding,
) -> Result<BoundModuleInstances> {
    match binding {
        ModuleBinding::Declaration { index, plan } => {
            let (key, definition) = unsafe { world.functions.ordered(index) };
            let mut instances = Vec::new();
            unsafe { world.call(crate::generics::for_each_instance(world, key, definition,
                |instance| instances.push(instance))).await }?;
            Ok(BoundModuleInstances { instances, plan })
        }
        ModuleBinding::Requested(index) => {
            let crate::ExportRequest { source, name, arguments } = requested[index].as_ref().map_err(Clone::clone)?;
            let span = Span { start: 0, end: source.text.len() };
            let (key, plan) = world.resolve(name, entry, &crate::names::Imports::EMPTY, true).unique()
                .and_then(|key| {
                    let plan = ModuleBindingSource::new(&world.functions[&key], entry).requested();
                    (plan.schedule != 0).then_some((key, plan))
                })
                .ok_or_else(|| Diagnostic {
                    source: source.clone(),
                    span: Span::default(),
                    code: "B270",
                    message: format!("没有本模块公开导出 {name}"),
                })?;
            let definition = &world.functions[&key];
            let imports = crate::names::Imports::owned(definition.imports.iter()
                .chain(imported.into_iter().flat_map(|input| input.modules.keys()).map(String::as_str)));
            let bindings = Arc::new(crate::generics::Bindings::default());
            let arguments = match arguments.as_ref() {
                Some(arguments) => Some(unsafe { world.call(bindings.arguments(world, arguments,
                    (source, &definition.module, &imports), span)).await }?),
                None => None,
            };
            let instance = unsafe { world.call(super::generics::specialize(
                world, &key, &[], arguments.as_deref(), (source, &definition.module, &imports), span,
            )).await }?;
            Ok(BoundModuleInstances { instances: vec![instance], plan })
        }
    }
}

async fn module_instance(
    world: &World,
    instance: &crate::generics::Instance,
    functions: &mut Module,
    roots: &mut BTreeSet<String>,
    plan: ModulePlan,
) -> Result<()> {
    let definition = &instance.definition;

    if plan.query_domain != 0
        && let Some(signature) = unsafe { world.call(kernel_signature(world, instance)).await }?
    {
        let targets = unsafe { world.call(domain_declaration(world, instance, &signature, functions)).await }?;
        if plan.publish != 0 {
            roots.extend(targets.iter().map(|&target| crate::module::domain_symbol(&instance.name, target)));
        }
        return Ok(());
    }

    match plan.entry {
        ModuleEntry::Native => {
            if plan.publish != 0 {
                roots.insert(instance.name.clone());
            }
            *functions = unsafe { world.call(declaration(world, instance, std::mem::take(functions), ViewDemand::ModuleOutput)).await }?;
        }
        ModuleEntry::DomainProgram => {
            // The interface query already rejected this instance's program signature.
            return Err(invalid_kernel_interface(DomainInput::Declaration { instance, signature: None }));
        }
        ModuleEntry::Check => {
            unsafe { world.call(check_function(world, instance)).await }?;
        }
        ModuleEntry::Reject => {
            return definition.source.fail(
                definition.function.span(),
                "B270",
                "此普通原生模块入口需要CPU适用的普通函数",
            );
        }
    }
    Ok(())
}

pub(crate) async fn compile_module(
    world: &World,
    entry: &str,
    requests: crate::ExportRequests<'_>,
    imported: Option<&crate::module::Imports>,
    interface: crate::module::ModuleInterface,
) -> Result<(crate::module::ContractBuild, crate::module::ModuleBody)> {
    let requested = requests.map(|request| request.map(std::borrow::Cow::into_owned)).collect::<Vec<_>>();
    let mut bindings = module_bindings(&world.declarations, entry, requested.len()).into_iter();
    let views = unsafe { world.call(prepare_module_views(world, async || {
        let binding = bindings.next()?;
        Some(unsafe { world.call(bind_module_instances(world, entry, imported, &requested, binding)).await })
    })).await }?;
    views.solve_inline(world, entry)?;
    unsafe { world.call(finish_module_views(world, entry, interface, views)).await }
}

pub(crate) async fn prepare_module_views(
    world: &World,
    mut next: impl AsyncFnMut() -> Option<Result<BoundModuleInstances>>,
) -> Result<ModuleViews> {
    let interrupted = InterruptedUnits::default();
    let mut functions = Module::default();
    functions.interrupted_units = Some(interrupted.clone());
    let mut roots = BTreeSet::new();
    let mut prepared = Vec::new();
    let preparation = async {
        while let Some(bound) = next().await {
            let BoundModuleInstances { instances, plan } = bound?;
            for instance in instances {
                unsafe { world.call(module_instance(world, &instance, &mut functions, &mut roots, plan)).await }?;
                prepared.push(instance.name.clone());
            }
        }

        Ok::<(), Diagnostic>(())
    }.await;
    functions.interrupted_units = None;
    if let Err(error) = preparation {
        // The moved builder may have ended while preparing a later declaration.
        // Earlier view models still determine the original diagnostic order.
        if let Some(units) = interrupted.borrow_mut().take() {
            functions.units = units;
        }
        for name in prepared {
            if functions.units.get(&name).and_then(Option::as_ref)
                .is_some_and(|unit| unit.contract.view_access.is_none())
            {
                resolve_views(world, &mut functions, Some(&name))?;
            }
        }
        return Err(error);
    }
    for name in &prepared {
        if functions.units.get(name).and_then(Option::as_ref).and_then(|unit| unit.module_view.as_ref())
            .is_some_and(|pending| pending.get().is_some()) {
            resolve_views(world, &mut functions, Some(name))?;
        }
    }
    let models = functions.units.iter().filter_map(|(name, unit)| {
        let unit = unit.as_ref().unwrap();
        unit.contract.view_access.is_none().then(|| (name.clone(), &unit.view_model))
    }).collect();
    let (components, dependencies) = view_contracts::view_components(models);
    let jobs: Vec<_> = components.into_iter()
        .map(|members| {
            let functions = members.iter().map(|_| std::sync::Mutex::new(None)).collect();
            ModuleViewJob {
                members, prepared: std::sync::Mutex::new(None), functions, result: std::sync::OnceLock::new(),
            }
        }).collect();
    let owners: BTreeMap<_, _> = jobs.iter().enumerate().flat_map(|(index, job)|
        job.members.iter().map(move |name| (name.clone(), index))).collect();
    let mut seen = BTreeSet::new();
    let diagnostics = prepared.iter().filter_map(|name| owners.get(name).copied())
        .chain(0..jobs.len()).filter(|&index| seen.insert(index)).collect();
    Ok(ModuleViews {
        units: std::mem::take(&mut functions.units), signatures: std::mem::take(&mut functions.signatures),
        resources: std::mem::take(&mut functions.resources), programs: std::mem::take(&mut functions.programs),
        roots, owners, jobs, dependencies, diagnostics,
    })
}

pub(crate) async fn finish_module_views(
    world: &World,
    entry: &str,
    interface: crate::module::ModuleInterface,
    views: ModuleViews,
) -> Result<(crate::module::ContractBuild, crate::module::ModuleBody)> {
    let ModuleViews { units, signatures, resources, programs, roots, jobs, diagnostics, .. } = views;
    let mut module = Module { units, signatures, resources, programs, interrupted_units: None };
    for index in diagnostics {
        jobs[index].result.get().unwrap().as_ref().map_err(Clone::clone)?;
    }
    for job in jobs {
        publish_views(&mut module, job.result.into_inner().unwrap()?);
    }
    let finalized = unsafe { world.call(finalize(world, module, roots, None, Some(entry), &mut [])).await }?;
    let contract = crate::module::ContractBuild::new(
        entry.into(), interface, finalized.imports, finalized.module_imports, finalized.module_exports,
    );
    let body = crate::module::ModuleBody {
        functions: finalized.functions,
        resources: finalized.resources,
        unframed: finalized.unframed,
        framed: finalized.framed,
        fallible: finalized.fallible,
        ranges: finalized.ranges,
        declarations: world.declarations.clone(),
    };
    Ok((contract, body))
}

async fn ensure_domain<'a>(
    world: &World,
    input: DomainInput<'_>,
    functions: &'a mut Module,
    target: Target,
    parameters: Option<&[Param]>,
) -> Result<&'a crate::check::compiled_contract::domain::Interface> {
    let name = crate::module::domain_symbol(input.name(), target);
    if !functions.units.contains_key(&name) {
        if let DomainInput::Declaration { instance, .. } = input
            && instance.definition.compiled.is_some() {
            let mut reference = instance.clone();
            reference.name = name.clone();
            *functions = unsafe { world.call(declaration(world, &reference, std::mem::take(functions), ViewDemand::Caller)).await }?;
        } else {
            unsafe { world.call(build_domain(world, input, functions, target, parameters)).await }?;
        }
    }
    functions.units[&name]
        .as_ref()
        .unwrap()
        .contract
        .domain
        .as_ref()
        .ok_or_else(|| Diagnostic {
            source: input.owner().definition.source.clone(),
            span: input.span(),
            code: "B270",
            message: "模块入口缺少整域合同".into(),
        })
}
impl Builder<'_> {
    pub(super) async fn prepare_domain(
        &mut self,
        input: DomainInput<'_>,
        target: Target,
        parameters: &[Param],
    ) -> Result<crate::check::compiled_contract::domain::Interface> {
        let interface = unsafe {
            self.world.call(ensure_domain(self.world, input, &mut self.functions, target, Some(parameters))).await
        }?;
        Ok(interface.clone())
    }
    pub(super) fn call_domain(
        &mut self,
        name: &str,
        target: Target,
        arguments: Vec<CallArgument>,
        memory_use: Option<usize>,
    ) {
        let origin = Arc::new(GeneratedOrigin {
            reason: GenerationReason::ApplicationDomainCall,
            trigger: self.source_site.clone().map(GenerationAnchor::Syntax),
        });
        let failure=self.failure_continuation(Vec::new());
        self.code.push(Inst::generated(InstKind::Call(Call {
            failure,
            error: None,
            target: CallTarget::Defined(crate::module::domain_symbol(name, target)),
            arguments,
            memory: Vec::new(),
            memory_use,
            result: None,
            values: Vec::new(),
        }), origin));
    }
}
pub(crate) async fn check_domain(
    world: &World,
    instance: &crate::generics::Instance,
    signature: Option<&KernelSignature>,
) -> Result<()> {
    let checked;
    let signature = match signature {
        Some(signature) => signature,
        None => {
            let input = DomainInput::Declaration { instance, signature: None };
            let parameters = unsafe { world.call(input.parameters(world)).await }?.into_owned();
            let bindings = unsafe { world.call(check_bound_kernel(world, instance, &parameters)).await }?;
            checked = KernelSignature { parameters, bindings };
            &checked
        }
    };
    unsafe { world.call(domain_declaration(world, instance, signature, &mut Module::default())).await }?;
    Ok(())
}

async fn check_bound_kernel(world: &World, instance: &crate::generics::Instance, parameters: &[Param]) -> Result<Vec<KernelBinding>> {
    let mut bindings = Vec::new();
    let eligible = unsafe {
        world.call(kernel_parameters(world, instance, parameters.iter().map(ScopeParameter::Bound), |_, binding| {
            bindings.push(binding);
        })).await
    }?;
    if !eligible {
        return Err(invalid_kernel_interface(DomainInput::Declaration { instance, signature: None }));
    }
    Ok(bindings)
}

async fn domain_declaration(
    world: &World,
    instance: &crate::generics::Instance,
    signature: &KernelSignature,
    functions: &mut Module,
) -> Result<&'static [Target]> {
    let targets: &'static [Target] = match instance.definition.function.target() {
        Target::Cpu => &[Target::Cpu],
        Target::Gpu => &[Target::Gpu],
        Target::Compute => &[Target::Cpu, Target::Gpu],
    };
    let input = DomainInput::Declaration { instance, signature: Some(signature) };
    for &target in targets {
        unsafe { world.call(ensure_domain(world, input, functions, target, Some(&signature.parameters))).await }?;
    }
    Ok(targets)
}

pub(super) struct DomainEntry {
    frame: CallArgument,
    registers: Vec<Scalar>,
    parameters: Vec<CallParameter>,
    data: Vec<[Reg; 2]>,
    textures: Vec<CallArgument>,
    uniforms: Vec<std::ops::Range<Reg>>,
}

impl DomainEntry {
    fn new() -> Self {
        let mut ty = Ty::vector(Scalar::U32, 2);
        ty.name = "__blink_frame".into();
        let parameters = vec![CallParameter::value(ty.clone())];
        let frame = CallArgument::Value {
            origin: None, dataset_borrow: None, ty, values: vec![0, 1],
        };
        Self { frame, parameters, registers: vec![Scalar::U32, Scalar::U32],
            data: Vec::new(), textures: Vec::new(), uniforms: Vec::new() }
    }

    pub(super) fn dataset(&mut self) {
        let first = self.registers.len();
        self.registers.extend([Scalar::U32; 2]);
        self.parameters.push(CallParameter::value(Builder::domain_dataset_parameter_type()));
        self.data.push([first, first + 1]);
    }

    pub(super) fn texture(&mut self) {
        let register = self.registers.len();
        self.registers.push(Scalar::U64);
        let ty = Ty::scalar(Scalar::U64);
        self.parameters.push(CallParameter::value(ty.clone()));
        self.textures.push(CallArgument::Value {
            origin: None, dataset_borrow: None, ty, values: vec![register],
        });
    }

    pub(super) fn uniform(&mut self, ty: &Ty) {
        let first = self.registers.len();
        self.registers.extend(ty.components.iter().map(|(scalar, _)| *scalar));
        self.parameters.push(CallParameter::value(ty.clone()));
        self.uniforms.push(first..self.registers.len());
    }
}

async fn build_domain(
    world: &World,
    input: DomainInput<'_>,
    functions: &mut Module,
    target: Target,
    parameters: Option<&[Param]>,
) -> Result<()> {
    let d = &input.owner().definition;
    let bound_parameters = match parameters {
        Some(parameters) => Cow::Borrowed(parameters),
        None => unsafe { world.call(input.parameters(world)).await }?,
    };
    let bindings = match input {
        DomainInput::Declaration { signature: Some(signature), .. } => {
            DomainBindings::Shared(signature.bindings.iter())
        }
        DomainInput::Declaration { instance, signature: None } => {
            let bindings = unsafe { world.call(check_bound_kernel(world, instance, &bound_parameters)).await }?;
            DomainBindings::Owned(bindings.into_iter())
        }
        DomainInput::Parallel { .. } => DomainBindings::Unqualified,
    };
    let mut entry = DomainEntry::new();
    let (expanded, bound_contracts) = unsafe {
        world.call(expand_domain(world, input, &bound_parameters, bindings, functions, Some(&mut entry))).await
    }?;
    let mut signature = expanded.program;
    let mut scopes = expanded.scopes;
    if !signature.accelerations.is_empty() || target == Target::Gpu && !signature.textures.is_empty() {
        return d.source.fail(
            input.span(),
            "B270",
            "B应用的独立整域入口尚未交接纹理或加速结构；原生宿主算法接口继续使用已有产物",
        );
    }
    let mut stages = std::mem::take(&mut signature.stages).into_iter();
    let expansion = signature.generated_origin.take();
    let mut required = std::mem::take(&mut signature.prefix_requirements);
    let guaranteed = std::mem::take(&mut signature.prefix_guarantees);
    let element_requirements = std::mem::take(&mut signature.element_requirements);
    let element_guarantees = std::mem::take(&mut signature.element_guarantees);
    let mut element_required = Cow::Borrowed(element_requirements.as_slice());
    let DomainEntry { frame, mut registers, parameters, data, textures: texture_values, uniforms: uniform_inputs } = entry;
    let inputs: Vec<_> = (0..registers.len()).collect();
    let mut code = Vec::new();
    let entry_context=match input {
        DomainInput::Declaration { instance, .. }=>match &d.syntax_origin {
            crate::frontend::DefinitionSyntax::Source=>Some(GenerationAnchor::Definition{
                origin:d.source_origin().map(Arc::new),instance:instance.name.clone().into()}),
            crate::frontend::DefinitionSyntax::CompiledInterface=>None,
        },
        DomainInput::Parallel{site,..}=>site.clone().map(GenerationAnchor::Syntax),
    };
    let mut interface = crate::check::compiled_contract::domain::Interface {
        instance: signature.name.clone(), target,
        buffers: signature.buffers.clone(), textures: signature.textures.clone(), uniforms: signature.uniforms.clone(),
        write_regions: expanded.tail_writes,
        length_requirements: signature.length_requirements.clone(),
        element_requirements: element_requirements.clone(),
        prefix_guarantees: guaranteed.clone(),
        outputs: expanded.outputs,
        elements: expanded.elements,
    };
    let mut start = 0;
    let split = !expanded.calls.is_empty();
    let mut part = 0;
    for call in expanded.calls {
        for (binding, written) in call.write_regions {
            interface.write_regions.entry(binding).or_default().extend(written);
        }
        emit_domain_part(
            &world.worker,
            &d.source.path,
            entry_context.as_ref(),
            Cow::Borrowed(&signature),
            stages.by_ref().take(call.stage - start).collect(),
            &mut scopes,
            start,
            required,
            call.prefix_guarantees,
            element_required,
            call.element_guarantees,
            split,
            &mut part,
            functions,
            target,
            &frame,
            &data,
            &uniform_inputs,
            &texture_values,
            &mut registers,
            &mut code,
        )?;
        unsafe { world.call(ensure_domain(world, DomainInput::Declaration { instance: &call.instance, signature: None }, functions, target, None)).await }?;
        let mut arguments = vec![frame.clone()];
        for root in &call.arguments {
            arguments.push(match root {
                Root::Data(i, _) => CallArgument::Value { #[cfg(feature = "compiler")] origin: None,
                    dataset_borrow:None, ty: Builder::domain_dataset_parameter_type(),
                    values: data[*i].to_vec(),
                },
                Root::Texture(i) => texture_values[*i].clone(),
                Root::Uniform(i) => CallArgument::Value { #[cfg(feature = "compiler")] origin: None,
                    dataset_borrow:None, ty: signature.uniforms[*i].ty.clone(),
                    values: uniform_inputs[*i].clone().collect(),
                },
                Root::Literal(ty, words, evaluation) => {
                    let origin = Arc::new(GeneratedOrigin {
                        reason: GenerationReason::DomainCallLiteral,
                        trigger: Some(GenerationAnchor::DomainCallLiteral {
                            call: call.source.clone(), evaluation: evaluation.clone(),
                        }),
                    });
                    let values = ty
                        .components
                        .iter()
                        .zip(words)
                        .map(|((scalar, _), word)| {
                            let reg = registers.len();
                            registers.push(*scalar);
                            code.push(Inst::generated(InstKind::Constant(reg, *scalar, *word), origin.clone()));
                            reg
                        })
                        .collect();
                    CallArgument::Value { #[cfg(feature = "compiler")] origin: None,
                        dataset_borrow:None, ty: ty.clone(),
                        values,
                    }
                }
                _ => {
                    return d
                        .source
                        .fail(input.span(), "B270", "该Frame入口尚未交接此资源种类");
                }
            });
        }
        code.push(Inst { source_site: call.source, ..Inst::new(InstKind::Call(Call {
            failure: Some(FailureContinuation::Return),
            error: None,
            target: CallTarget::Defined(crate::module::domain_symbol(&call.instance.name, target)),
            arguments,
            memory: Vec::new(),
            memory_use: None,
            result: None,
            values: Vec::new(),
        })) });
        start = call.stage;
        required = call.prefix_requirements;
        element_required = Cow::Owned(call.element_requirements);
    }
    emit_domain_part(
        &world.worker,
        &d.source.path,
        entry_context.as_ref(),
        Cow::Owned(signature),
        stages.collect(),
        &mut scopes,
        start,
        required,
        guaranteed,
        element_required,
        element_guarantees,
        split,
        &mut part,
        functions,
        target,
        &frame,
        &data,
        &uniform_inputs,
        &texture_values,
        &mut registers,
        &mut code,
    )?;
    interface.outputs.sort();
    interface.outputs.dedup();
    let name = crate::module::domain_symbol(input.name(), target);
    let body = ValueCode {
        entry_origin: None,
        generated_origin: Some(Arc::new(GeneratedOrigin {
            reason: GenerationReason::DomainEntry,
            trigger: Some(GenerationAnchor::DomainEntry {
                context: entry_context.map(Box::new), expansion,
            }),
        })),
        registers,
        locals: Default::default(),
        inputs: inputs.clone(),
        outputs: Vec::new(),
        code,
    };
    let function = FunctionBody {
        fallible: false,
        name: name.clone(),
        source_origin: input.source_origin(),
        parameters: parameters.clone(),
        result: None,
        body,
    };
    let contract = Contract {
        fallible: false,
        parameters,
        result: None,
        inputs,
        element_inputs:BTreeMap::new(),
        returned: None,
        written: vec![None; bound_parameters.len()],
        requires: bound_contracts.into_iter().map(|contract| (contract.kind, contract.predicate)).collect(),
        target: Target::Cpu,
        frame: false,
        domain: Some(interface),
        residency: residency::Contract::default(),
        view_access:Some(BTreeSet::new()),
        initialization:Some(Vec::new()),
    };
    functions.units.insert(
        name,
        Some(Unit {
            source: d.source.clone(),
            span: input.span(),
            module: d.module.clone(),
            input_access: bound_parameters.iter().map(|parameter|parameter.access).collect(),
            context: None,
            function: Some(function),
            contract,
            c_abi: false,
            residency: residency::Inputs::default(),
            view_model: view_contracts::Function::default(),
            module_view: None,
        }),
    );
    Ok(())
}
fn emit_domain_part(
    worker: &crate::compiler::Worker,
    source: &std::path::Path,
    generation: Option<&GenerationAnchor>,
    signature: Cow<'_, Program>,
    stages: Vec<Stage>,
    scopes: &mut BTreeMap<usize, RangeContext>,
    start: usize,
    required: Vec<PrefixRelation>,
    guaranteed: Vec<PrefixRelation>,
    element_required: Cow<'_, [ElementFact]>,
    element_guaranteed: Vec<ElementFact>,
    split: bool,
    part: &mut usize,
    functions: &mut Module,
    target: Target,
    frame: &CallArgument,
    data: &[[Reg; 2]],
    uniform_inputs: &[std::ops::Range<Reg>],
    textures: &[CallArgument],
    registers: &mut Vec<Scalar>,
    code: &mut Vec<Inst>,
) -> Result<()> {
    if stages.is_empty() {
        return Ok(());
    }
    let mut program = signature.into_owned();
    if split {
        program.name = format!("{}@part{}", program.name, *part);
    }
    *part += 1;
    let stage_count = stages.len();
    program.source_stages = stage_count;
    program.stages = stages;
    program.prefix_requirements = required;
    program.prefix_guarantees = guaranteed;
    program.element_requirements = element_required.into_owned();
    program.element_guarantees = element_guaranteed;
    let scopes = scopes
        .extract_if(start..start + stage_count, |_, _| true)
        .map(|(index, scope)| (index - start, scope))
        .collect::<BTreeMap<_, _>>();
    let deferred_source = if !scopes.is_empty() {
        Some(source.to_path_buf())
    } else {
        crate::optimize::optimize(&mut program, worker)
            .map_err(|error| crate::compiler::diagnostic(source, error))?;
        None
    };
    let index = functions.programs.len();
    functions.programs.push(Some(PendingProgram { target, program, scopes, deferred_source }));
    let mut arguments = vec![frame.clone()];
    arguments.extend(data.iter().flat_map(|regs| *regs).map(|reg| CallArgument::Value { #[cfg(feature = "compiler")] origin: None,
        dataset_borrow:None, ty: Ty::scalar(Scalar::U32),
        values: vec![reg],
    }));
    arguments.extend(uniform_inputs.iter().cloned().flatten().map(|reg| CallArgument::Value {
        #[cfg(feature = "compiler")]
        origin: None,
        dataset_borrow: None,
        ty: Ty::scalar(registers[reg]),
        values: vec![reg],
    }));
    arguments.extend_from_slice(textures);
    let error=registers.len();registers.push(Scalar::U64);
    code.push(Inst {
        generated_origin: Some(Arc::new(GeneratedOrigin {
            reason: GenerationReason::DomainPartCall,
            trigger: generation.cloned(),
        })),
        ..application::runtime_call(
            &format!("run_{index}"),
            arguments,
            None,
            Vec::new(),
            Some(error),
            Some(FailureContinuation::Return),
        )
    });
    Ok(())
}

// Typed owner callbacks for the native canonicalization entry points.

#[repr(C)]struct Index{present:u32,value:u64}
#[repr(C)]struct Completion{present:u32,address:u64,components:u64,tasks:u64}
#[repr(C)]struct Known{present:u32,known:u32}
#[repr(C)]struct SeedHost{
 count:unsafe extern "C" fn(*const c_void)->u64,input:unsafe extern "C" fn(*const c_void,u64)->u64,
 prepare_returns:unsafe extern "C" fn(*mut c_void),next_return:unsafe extern "C" fn(*mut c_void)->Index,next_completion:unsafe extern "C" fn(*mut c_void)->Completion,
 input_binding:unsafe extern "C" fn(*mut c_void,u64,u64),return_binding:unsafe extern "C" fn(*mut c_void,u64),completion_binding:unsafe extern "C" fn(*mut c_void,u64,u64,u64),
}
#[repr(C)]struct BindingHost{next:unsafe extern "C" fn(*mut c_void)->Known,apply:unsafe extern "C" fn(*mut c_void)}

unsafe extern "C" {
    #[link_name="bootstrap.native_canonical::seed"]fn seed(context:*mut c_void,task_source:u32,returned_view:u32,host:SeedHost);
    #[link_name="bootstrap.native_canonical::apply_known"]fn apply_known(context:*mut c_void,host:BindingHost);
}

fn identity(id:ValueIdentity)->bounds::Proof{bounds::Proof::default().with_identity(id)}
fn with_borrow(mut proof:bounds::Proof,borrow:view::Borrow)->bounds::Proof{proof.set_view_borrow(0,borrow);proof}
struct Seed<'a>{
 inputs:&'a [Reg],returned:Option<&'a Returned>,returns:Option<std::vec::IntoIter<usize>>,
 completions:std::iter::Flatten<std::collections::btree_map::Values<'a,TaskCompletionSource,Vec<(Ty,[Reg;2])>>>,bindings:&'a mut Bindings,
}
unsafe extern "C" fn input_count(context:*const c_void)->u64{unsafe{&*context.cast::<Seed<'_>>()}.inputs.len()as u64}
unsafe extern "C" fn input(context:*const c_void,index:u64)->u64{unsafe{&*context.cast::<Seed<'_>>()}.inputs[index as usize]as u64}
unsafe extern "C" fn prepare_returns(context:*mut c_void){let c=unsafe{&mut *context.cast::<Seed<'_>>()};c.returns=Some(unsafe{c.returned.and_then(Returned::view_value).unwrap_unchecked()}.ty.task_components().into_iter());}
unsafe extern "C" fn next_return(context:*mut c_void)->Index{let c=unsafe{&mut *context.cast::<Seed<'_>>()};match unsafe{c.returns.as_mut().unwrap_unchecked()}.next(){Some(index)=>Index{present:1,value:index as u64},None=>Index{present:0,value:0}}}
unsafe extern "C" fn next_completion(context:*mut c_void)->Completion{let c=unsafe{&mut *context.cast::<Seed<'_>>()};match c.completions.next(){Some((result,address))=>Completion{present:1,address:address[0]as u64,components:result.components.len()as u64,tasks:result.task_components().len()as u64},None=>Completion{present:0,address:0,components:0,tasks:0}}}
unsafe extern "C" fn input_binding(context:*mut c_void,source:u64,target:u64){unsafe{&mut *context.cast::<Seed<'_>>()}.bindings.insert(ValueIdentity::Register(source as usize),identity(ValueIdentity::Register(target as usize)));}
unsafe extern "C" fn return_binding(context:*mut c_void,component:u64){let id=ValueIdentity::TaskReturnSource(component as usize);unsafe{&mut *context.cast::<Seed<'_>>()}.bindings.insert(id,identity(id));}
unsafe extern "C" fn completion_binding(context:*mut c_void,address:u64,component:u64,input:u64){unsafe{&mut *context.cast::<Seed<'_>>()}.bindings.insert(ValueIdentity::TaskCompletion(address as usize,component as usize),identity(ValueIdentity::TaskCompletion(input as usize,component as usize)));}
fn seed_bindings(builder:&Builder<'_>,returned:Option<&Returned>,inputs:&[Reg],bindings:&mut Bindings){
 let view=u32::from(returned.and_then(Returned::view_value).is_some());let mut context=Seed{inputs,returned,returns:None,completions:builder.task_completions.values().flatten(),bindings};
 unsafe{seed(ptr::from_mut(&mut context).cast(),u32::from(builder.task_return_source.is_some()),view,SeedHost{count:input_count,input,prepare_returns,next_return,next_completion,input_binding,return_binding,completion_binding})};
}

struct ElementSources<'a>{iter:std::collections::btree_set::IntoIter<ValueIdentity>,current:Option<(ValueIdentity,ValueIdentity)>,bindings:&'a mut Bindings}
unsafe extern "C" fn element_source_next(context:*mut c_void)->Known{
 let c=unsafe{&mut *context.cast::<ElementSources<'_>>()};let source=c.iter.next();c.current=source.and_then(|id|c.bindings.get(&id).and_then(|proof|proof.known_identity(0)).map(|target|(id,target)));Known{present:u32::from(source.is_some()),known:u32::from(c.current.is_some())}
}
unsafe extern "C" fn element_source_apply(context:*mut c_void){
 let c=unsafe{&mut *context.cast::<ElementSources<'_>>()};let(source,target)=unsafe{c.current.unwrap_unchecked()};let proof=unsafe{c.bindings.get_mut(&source).unwrap_unchecked()};proof.set_view_borrow(0,view::Borrow::source(view::Source::Parameter(target,Vec::new())));
}
fn bind_element_sources(sources:BTreeSet<ValueIdentity>,bindings:&mut Bindings){
 let mut context=ElementSources{iter:sources.into_iter(),current:None,bindings};unsafe{apply_known(ptr::from_mut(&mut context).cast(),BindingHost{next:element_source_next,apply:element_source_apply})};
}
struct Names<'a>{iter:std::collections::btree_map::Iter<'a,ValueIdentity,bounds::Proof>,current:Option<(ValueIdentity,ValueIdentity)>,output:bounds::OutputBindings}
unsafe extern "C" fn name_next(context:*mut c_void)->Known{
 let c=unsafe{&mut *context.cast::<Names<'_>>()};let source=c.iter.next();c.current=source.and_then(|(id,proof)|proof.known_identity(0).map(|target|(*id,target)));Known{present:u32::from(source.is_some()),known:u32::from(c.current.is_some())}
}
unsafe extern "C" fn name_apply(context:*mut c_void){let c=unsafe{&mut *context.cast::<Names<'_>>()};let(source,target)=unsafe{c.current.unwrap_unchecked()};c.output.insert(source,target);}
fn names(bindings:&Bindings)->bounds::OutputBindings{
 let mut context=Names{iter:bindings.iter(),current:None,output:bounds::OutputBindings::new()};unsafe{apply_known(ptr::from_mut(&mut context).cast(),BindingHost{next:name_next,apply:name_apply})};context.output
}
struct Nested<'a,I>{iter:I,current:Option<Reg>,name:&'a view::Borrow,bindings:&'a mut Bindings}
unsafe extern "C" fn nested_next<'s,I:Iterator<Item=&'s view::Source>>(context:*mut c_void)->Known{
 let c=unsafe{&mut *context.cast::<Nested<'_,I>>()};let source=c.iter.next();c.current=match source{Some(view::Source::Data(ValueIdentity::Register(reg)))=>Some(*reg),_=>None};Known{present:u32::from(source.is_some()),known:u32::from(c.current.is_some())}
}
unsafe extern "C" fn nested_apply<I>(context:*mut c_void){
 let c=unsafe{&mut *context.cast::<Nested<'_,I>>()};let id=ValueIdentity::Register(unsafe{c.current.unwrap_unchecked()});c.bindings.entry(id).or_insert_with(||with_borrow(bounds::Proof::default(),c.name.clone()));
}
fn nested_bindings<'s,I:Iterator<Item=&'s view::Source>>(iter:I,name:&view::Borrow,bindings:&mut Bindings){
 let mut context=Nested{iter,current:None,name,bindings};unsafe{apply_known(ptr::from_mut(&mut context).cast(),BindingHost{next:nested_next::<I>,apply:nested_apply::<I>})};
}
#[derive(Clone, Copy)]
struct Roots {
    identity: ValueIdentity,
    source: Reg,
    target: Reg,
}

#[repr(C)]
struct ReturnModelHost {
    capture: unsafe extern "C" fn(*mut c_void) -> usize,
    rebind: unsafe extern "C" fn(*mut c_void, usize, usize),
    register_binding: unsafe extern "C" fn(*mut c_void, usize, usize) -> u32,
    identity: unsafe extern "C" fn(*mut c_void, usize),
    resources: unsafe extern "C" fn(*mut c_void),
}

#[repr(C)]
struct ReturnResourceHost {
    borrowed: unsafe extern "C" fn(*mut c_void),
    owned: unsafe extern "C" fn(*mut c_void),
    element: unsafe extern "C" fn(*mut c_void, usize, usize),
    nested: unsafe extern "C" fn(*mut c_void),
    root: unsafe extern "C" fn(*mut c_void),
    returned: unsafe extern "C" fn(*mut c_void),
    written: unsafe extern "C" fn(*mut c_void, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_canonical::bind_return_model"]
    fn bind_return_model(context: *mut c_void, base: usize, host: ReturnModelHost) -> usize;
    #[link_name = "bootstrap.native_canonical::bind_return_resource"]
    fn bind_return_resource(context: *mut c_void, depth: usize, model: usize, borrowed: u32,
        host: ReturnResourceHost);
}

struct ReturnModel<'a, 'world> {
    builder: &'a mut Builder<'world>,
    source: &'a Returned,
    value: Option<Returned>,
    index: usize,
    proof: Option<bounds::Proof>,
    registers: Vec<Reg>,
    known: Option<ValueIdentity>,
    bindings: &'a mut Bindings,
}

unsafe extern "C" fn capture_model(context: *mut c_void) -> usize {
    let model = unsafe { &mut *context.cast::<ReturnModel<'_, '_>>() };
    let storage = model.builder.returned_storage(model.source);
    model.proof = Some(bounds::Proof::capture(&storage));
    model.registers = storage.regs;
    model.registers.len()
}

unsafe extern "C" fn rebind_return_model(context: *mut c_void, base: usize, width: usize) {
    let model = unsafe { &mut *context.cast::<ReturnModel<'_, '_>>() };
    let mut value = model.source.clone();
    rebind_model(&mut value, (base..base + width).collect());
    model.value = Some(value);
}

unsafe extern "C" fn bind_model_register(context: *mut c_void, component: usize, target: usize) -> u32 {
    let model = unsafe { &mut *context.cast::<ReturnModel<'_, '_>>() };
    let source = ValueIdentity::Register(model.registers[component]);
    model.bindings.entry(source).or_insert_with(|| identity(ValueIdentity::Register(target)));
    model.known = unsafe { model.proof.as_ref().unwrap_unchecked() }.known_identity(component);
    u32::from(model.known.is_some())
}

unsafe extern "C" fn bind_model_identity(context: *mut c_void, target: usize) {
    let model = unsafe { &mut *context.cast::<ReturnModel<'_, '_>>() };
    let source = unsafe { model.known.unwrap_unchecked() };
    model.bindings.entry(source).or_insert_with(|| identity(ValueIdentity::Register(target)));
}

struct ReturnResource<'a> {
    roots: Roots,
    data: &'a application::Data,
    path: view_contracts::ResourcePath,
    name: Option<view::Borrow>,
    bindings: &'a mut Bindings,
    names: &'a mut BTreeMap<view_contracts::Output, view::Borrow>,
}

unsafe extern "C" fn borrowed_resource_name(context: *mut c_void) {
    let resource = unsafe { &mut *context.cast::<ReturnResource<'_>>() };
    let root = resource.roots;
    let bound = resource.bindings[&root.identity].clone();
    resource.bindings.insert(ValueIdentity::Register(root.source), bound);
    resource.name = Some(view::Borrow::source(view::Source::Data(root.identity)).at_call(resource.bindings));
}

unsafe extern "C" fn owned_resource_name(context: *mut c_void) {
    let resource = unsafe { &mut *context.cast::<ReturnResource<'_>>() };
    resource.name = Some(view::Borrow::source(view::Source::Data(ValueIdentity::Register(resource.roots.target))));
}

unsafe extern "C" fn resource_element_name(context: *mut c_void, field: usize, index: usize) {
    let resource = unsafe { &mut *context.cast::<ReturnResource<'_>>() };
    let parent = unsafe { resource.name.take().unwrap_unchecked() };
    let index = bounds::Operand::Value(ValueIdentity::ElementIndex(index));
    resource.name = Some(view::Borrow::element(parent, resource.path.fields(field).to_vec(), Some(index)));
}

unsafe extern "C" fn bind_nested_resource(context: *mut c_void) {
    let resource = unsafe { &mut *context.cast::<ReturnResource<'_>>() };
    let borrow = resource.data.root.proof.view_borrow(0);
    nested_bindings((&borrow.sources).into_iter(), unsafe { resource.name.as_ref().unwrap_unchecked() }, resource.bindings);
}

unsafe extern "C" fn bind_resource_root(context: *mut c_void) {
    let resource = unsafe { &mut *context.cast::<ReturnResource<'_>>() };
    let root = resource.roots;
    let target = ValueIdentity::Register(root.target);
    resource.bindings.entry(root.identity).or_insert_with(|| identity(target));
    resource.bindings.entry(ValueIdentity::Register(root.source)).or_insert_with(|| identity(target));
}

unsafe extern "C" fn publish_returned_resource(context: *mut c_void) {
    let resource = unsafe { &mut *context.cast::<ReturnResource<'_>>() };
    let model = ModelOutput::Resource(std::mem::take(&mut resource.path));
    resource.names.insert(view_contracts::Output::Returned(model), unsafe { resource.name.take().unwrap_unchecked() });
}

unsafe extern "C" fn publish_written_resource(context: *mut c_void, written: usize) {
    let resource = unsafe { &mut *context.cast::<ReturnResource<'_>>() };
    let model = ModelOutput::Resource(std::mem::take(&mut resource.path));
    resource.names.insert(view_contracts::Output::Written(written, model), unsafe { resource.name.take().unwrap_unchecked() });
}

unsafe extern "C" fn bind_model_resources(context: *mut c_void) {
    let model = unsafe { &mut *context.cast::<ReturnModel<'_, '_>>() };
    model.proof = None;
    model.registers = Vec::new();
    let target = unsafe { model.value.as_ref().unwrap_unchecked() };
    view_contracts::visit_resource_outputs::<false>(model.source, |ordinal, path, data| {
        let Some((root, data)) = data else { return; };
        let Some(target) = view_contracts::root_resource(target, ordinal) else { return; };
        let roots = Roots { identity: root.root.identity(), source: root.root.regs[0], target: target.root.regs[0] };
        let borrowed = u32::from(root.ownership == application::Ownership::Borrowed);
        let path = path.owned(ordinal);
        let depth = path.depth();
        let mut resource = ReturnResource {
            roots, data, path, name: None,
            bindings: model.bindings, names: &mut model.builder.view_model.resource_names,
        };
        unsafe {
            bind_return_resource(ptr::from_mut(&mut resource).cast(), depth, model.index, borrowed, ReturnResourceHost {
                borrowed: borrowed_resource_name, owned: owned_resource_name,
                element: resource_element_name, nested: bind_nested_resource, root: bind_resource_root,
                returned: publish_returned_resource, written: publish_written_resource,
            });
        }
    });
}

fn canonical_model(builder: &mut Builder<'_>, source: Option<Returned>, index: usize, base: usize,
    bindings: &mut Bindings) -> (Option<Returned>, usize)
{
    let Some(source) = source.as_ref() else { return (None, base); };
    let mut model = ReturnModel {
        builder, source, value: None, index, bindings,
        proof: None, registers: Vec::new(), known: None,
    };
    let next = unsafe {
        bind_return_model(ptr::from_mut(&mut model).cast(), base, ReturnModelHost {
            capture: capture_model, rebind: rebind_return_model, register_binding: bind_model_register,
            identity: bind_model_identity, resources: bind_model_resources,
        })
    };
    (model.value, next)
}

struct ElementInputs<'a>{iter:bounds::OutputBindingEntries<'a>,current:Option<(ValueIdentity,ValueIdentity)>,bindings:&'a mut Bindings}
unsafe extern "C" fn element_input_next(context:*mut c_void)->Known{
 let c=unsafe{&mut *context.cast::<ElementInputs<'_>>()};c.current=c.iter.next().map(|(source,target)|(*source,*target));Known{present:u32::from(c.current.is_some()),known:u32::from(matches!(c.current,Some((ValueIdentity::DatasetContent(..),_))))}
}
unsafe extern "C" fn element_input_apply(context:*mut c_void){
 let c=unsafe{&mut *context.cast::<ElementInputs<'_>>()};let(source,target)=unsafe{c.current.unwrap_unchecked()};c.bindings.insert(source,with_borrow(identity(target),view::Borrow::source(view::Source::Parameter(target,Vec::new()))));
}
pub(in crate::check) fn element_inputs(builder:&Builder<'_>,bindings:&mut Bindings){
 let mut context=ElementInputs{iter:builder.view_model.parameters.iter(),current:None,bindings};unsafe{apply_known(ptr::from_mut(&mut context).cast(),BindingHost{next:element_input_next,apply:element_input_apply})};
}
struct ParameterSources<'a,I>{iter:I,current:Option<ValueIdentity>,output:&'a mut BTreeSet<ValueIdentity>}
unsafe extern "C" fn parameter_source_next<I:Iterator<Item=view::Source>>(context:*mut c_void)->Known{
 let c=unsafe{&mut *context.cast::<ParameterSources<'_,I>>()};let source=c.iter.next();c.current=match &source{Some(view::Source::Parameter(id,_))=>Some(*id),_=>None};Known{present:u32::from(source.is_some()),known:u32::from(c.current.is_some())}
}
unsafe extern "C" fn parameter_source_apply<I>(context:*mut c_void){let c=unsafe{&mut *context.cast::<ParameterSources<'_,I>>()};c.output.insert(unsafe{c.current.unwrap_unchecked()});}
fn collect_parameter_sources<I:Iterator<Item=view::Source>>(iter:I,output:&mut BTreeSet<ValueIdentity>){
 let mut context=ParameterSources{iter,current:None,output};unsafe{apply_known(ptr::from_mut(&mut context).cast(),BindingHost{next:parameter_source_next::<I>,apply:parameter_source_apply::<I>})};
}

type Bindings = BTreeMap<ValueIdentity, bounds::Proof>;

#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
enum OutputMode { Sources, Capture, Models, Translate }
#[repr(u32)]
enum SourceAccess { Value, Read, InOut, Other }
#[repr(u32)]
enum ResourceKind { None, Application, Owned }
#[repr(u32)]
enum MemoryKind { None, Snapshot, Dataset }
#[repr(u32)]
enum CanonicalModelKind { Unit, Value, Owned, Data }
#[derive(Clone, Copy)]
#[repr(u32)]
enum ModelWalkMode { Collect, Prefix }

#[repr(C)]
struct CanonicalBodyHost {
    elements: unsafe extern "C" fn(*mut c_void),
    sources: unsafe extern "C" fn(*mut c_void),
    bind_sources: unsafe extern "C" fn(*mut c_void),
    capture: unsafe extern "C" fn(*mut c_void),
    memory: unsafe extern "C" fn(*mut c_void),
    models: unsafe extern "C" fn(*mut c_void),
    names: unsafe extern "C" fn(*mut c_void),
    initialization: unsafe extern "C" fn(*mut c_void),
    publish_names: unsafe extern "C" fn(*mut c_void),
}

#[repr(C)]
struct CanonicalOutputsHost {
    present: unsafe extern "C" fn(*mut c_void, usize, OutputMode) -> u32,
    sources: unsafe extern "C" fn(*mut c_void, usize),
    capture: unsafe extern "C" fn(*mut c_void, usize),
    model: unsafe extern "C" fn(*mut c_void, usize),
    empty: unsafe extern "C" fn(*mut c_void),
    translate: unsafe extern "C" fn(*mut c_void, usize),
    prefix: unsafe extern "C" fn(*mut c_void, usize),
}

#[repr(C)]
struct BoundSourceFacts { access: SourceAccess, dataset: u32, tile: u32 }
#[repr(C)]
struct SourceResources { kind: ResourceKind, count: usize }
#[repr(C)]
struct BoundSourceHost {
    storage: unsafe extern "C" fn(*mut c_void, usize),
    content_width: unsafe extern "C" fn(*mut c_void) -> usize,
    content: unsafe extern "C" fn(*mut c_void, usize, usize),
    resources: unsafe extern "C" fn(*mut c_void) -> SourceResources,
    resource: unsafe extern "C" fn(*mut c_void, usize, usize),
}

#[repr(C)]
struct MemoryInfo { kind: MemoryKind, width: usize }
#[repr(C)]
struct InitialPositionFacts { position: u32, pending: u32 }
#[repr(C)]
struct PrefixParameterLayout { dataset: u32, reference: u32, width: usize, source: usize }
#[repr(C)]
struct CanonicalModelFacts { kind: CanonicalModelKind, payloads: usize }
#[repr(C)]
struct CanonicalModelHost {
    inspect: unsafe extern "C" fn(*const Returned) -> CanonicalModelFacts,
    payload: unsafe extern "C" fn(*mut Returned, usize, ModelWalkMode) -> *mut Returned,
    element: unsafe extern "C" fn(*const Returned) -> *mut Returned,
    sources: unsafe extern "C" fn(*mut c_void, *const Returned),
    prefixes: unsafe extern "C" fn(*mut c_void, *mut Returned),
    elements: unsafe extern "C" fn(*mut c_void, *mut Returned),
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_canonical::canonical_body"]
    fn canonical_body(context: *mut c_void, host: CanonicalBodyHost);
    #[link_name = "bootstrap.native_canonical::visit_canonical_outputs"]
    fn visit_canonical_outputs(context: *mut c_void, count: usize, mode: OutputMode, host: CanonicalOutputsHost);
    #[link_name = "bootstrap.native_canonical::bind_canonical_source"]
    fn bind_canonical_source(context: *mut c_void, index: usize, facts: BoundSourceFacts, host: BoundSourceHost);
    #[link_name = "bootstrap.native_canonical::bind_canonical_memory"]
    fn bind_canonical_memory(context: *mut c_void, count: usize, inspect: unsafe extern "C" fn(*mut c_void, usize) -> MemoryInfo,
        bind: unsafe extern "C" fn(*mut c_void, usize, usize));
    #[link_name = "bootstrap.native_canonical::collect_canonical_initializations"]
    fn collect_canonical_initializations(context: *mut c_void, count: usize,
        inspect: unsafe extern "C" fn(*mut c_void, usize) -> InitialPositionFacts,
        keep: unsafe extern "C" fn(*mut c_void, usize)) -> u32;
    #[link_name = "bootstrap.native_canonical::bind_canonical_initializations"]
    fn bind_canonical_initializations(context: *mut c_void, count: usize,
        local: unsafe extern "C" fn(*mut c_void, usize) -> u32,
        bind: unsafe extern "C" fn(*mut c_void, usize));
    #[link_name = "bootstrap.native_canonical::bind_canonical_prefix"]
    fn bind_canonical_prefix(context: *mut c_void, slot: usize, layout: PrefixParameterLayout,
        bind: unsafe extern "C" fn(*mut c_void, usize, usize)) -> usize;
    #[link_name = "bootstrap.native_canonical::visit_canonical_model"]
    fn visit_canonical_model(model: *mut c_void, context: *mut c_void, mode: ModelWalkMode, host: CanonicalModelHost);
}

struct CanonicalParameter<'a, 'world> {
    builder: &'a Builder<'world>,
    parameter: &'a Param,
    bindings: &'a mut Bindings,
}

impl CanonicalParameter<'_, '_> {
    fn entry(&self) -> Option<&Binding> {
        self.builder.env.get(self.parameter.name.as_str())
    }

    unsafe extern "C" fn storage(context: *mut c_void, index: usize) {
        let input = unsafe { &mut *context.cast::<Self>() };
        let id = ValueIdentity::ParameterStorage(index);
        input.bindings.insert(id, with_borrow(identity(id), view::Borrow::source(view::Source::Parameter(id, Vec::new()))));
    }

    unsafe extern "C" fn content_width(context: *mut c_void) -> usize {
        let input = unsafe { &*context.cast::<Self>() };
        input.entry().and_then(Binding::stored_place).map_or(0, |place| place.ty().components.len())
    }

    unsafe extern "C" fn content(context: *mut c_void, index: usize, part: usize) {
        let input = unsafe { &mut *context.cast::<Self>() };
        let id = ValueIdentity::ParameterContent(index, part);
        input.bindings.insert(id, identity(id));
    }

    unsafe extern "C" fn resources(context: *mut c_void) -> SourceResources {
        let input = unsafe { &*context.cast::<Self>() };
        match input.entry() {
            Some(Binding::ApplicationData(_)) => SourceResources { kind: ResourceKind::Application, count: 0 },
            Some(Binding::OwnedValue(value)) => SourceResources {
                kind: ResourceKind::Owned, count: view::resource_count(&value.value.ty),
            },
            _ => SourceResources { kind: ResourceKind::None, count: 0 },
        }
    }

    unsafe extern "C" fn resource(context: *mut c_void, index: usize, part: usize) {
        let input = unsafe { &mut *context.cast::<Self>() };
        let id = ValueIdentity::ResourceParameter(index, part);
        input.bindings.insert(id, with_borrow(identity(id), view::Borrow::source(view::Source::Data(id))));
    }

    const HOST: BoundSourceHost = BoundSourceHost {
        storage: Self::storage, content_width: Self::content_width, content: Self::content,
        resources: Self::resources, resource: Self::resource,
    };
}

async fn source_bindings(builder: &Builder<'_>, bindings: &mut Bindings) -> Result<()> {
    for (index, query) in builder.scope.parameters().enumerate() {
        let parameter = unsafe { builder.world.call(query.bound(builder.world)).await }?;
        let access = match parameter.access {
            Access::Value => SourceAccess::Value,
            Access::Read => SourceAccess::Read,
            Access::InOut => SourceAccess::InOut,
            _ => SourceAccess::Other,
        };
        let facts = BoundSourceFacts { access, dataset: parameter.ty.dataset.into(), tile: parameter.ty.tile.into() };
        let mut input = CanonicalParameter { builder, parameter: &parameter, bindings };
        unsafe { bind_canonical_source(std::ptr::from_mut(&mut input).cast(), index, facts, CanonicalParameter::HOST) };
    }
    Ok(())
}

fn memory_bindings(uses: &[view_contracts::Use], bindings: &mut Bindings) {
    struct Memory<'a> { uses: &'a [view_contracts::Use], bindings: &'a mut Bindings }
    unsafe extern "C" fn inspect(context: *mut c_void, index: usize) -> MemoryInfo {
        let input = unsafe { &*context.cast::<Memory<'_>>() };
        match &input.uses[index].requirement {
            view::Requirement::Memory { snapshots: Some(snapshots), .. } => MemoryInfo { kind: MemoryKind::Snapshot, width: snapshots.len() },
            view::Requirement::Dataset { values: Some(_), .. } => MemoryInfo { kind: MemoryKind::Dataset, width: 0 },
            _ => MemoryInfo { kind: MemoryKind::None, width: 0 },
        }
    }
    unsafe extern "C" fn bind(context: *mut c_void, index: usize, part: usize) {
        let input = unsafe { &mut *context.cast::<Memory<'_>>() };
        let id = ValueIdentity::MemoryValue(index, part);
        input.bindings.insert(id, identity(id));
    }
    let mut input = Memory { uses, bindings };
    unsafe { bind_canonical_memory(std::ptr::from_mut(&mut input).cast(), uses.len(), inspect, bind) };
}

fn canonical_initialization(builder: &Builder<'_>, names: &bounds::OutputBindings) -> Option<Vec<address::Initialization>> {
    struct Collect<'a> { input: &'a [address::InitializationEffect], output: Vec<address::Initialization> }
    unsafe extern "C" fn inspect(context: *mut c_void, index: usize) -> InitialPositionFacts {
        let input = unsafe { &*context.cast::<Collect<'_>>() };
        match &input.input[index] {
            address::InitializationEffect::Position(fact) => InitialPositionFacts { position: 1, pending: fact.source.pending().into() },
            _ => InitialPositionFacts { position: 0, pending: 0 },
        }
    }
    unsafe extern "C" fn keep(context: *mut c_void, index: usize) {
        let input = unsafe { &mut *context.cast::<Collect<'_>>() };
        let address::InitializationEffect::Position(fact) = &input.input[index] else { unreachable!() };
        input.output.push(fact.clone());
    }
    let mut original = Collect { input: &builder.view_model.initialization, output: Vec::new() };
    let count = original.input.len();
    let complete = unsafe { collect_canonical_initializations(std::ptr::from_mut(&mut original).cast(), count, inspect, keep) };
    if complete == 0 { return None; }

    struct Bound<'a, 'world> {
        builder: &'a Builder<'world>,
        names: &'a bounds::OutputBindings,
        input: std::vec::IntoIter<address::Initialization>,
        current: Option<address::Initialization>,
        output: Vec<address::Initialization>,
    }
    unsafe extern "C" fn local(context: *mut c_void, _: usize) -> u32 {
        let state = unsafe { &mut *context.cast::<Bound<'_, '_>>() };
        state.current = state.input.next();
        state.current.as_ref().unwrap().source.borrow().has_local().into()
    }
    unsafe extern "C" fn bind(context: *mut c_void, _: usize) {
        let state = unsafe { &mut *context.cast::<Bound<'_, '_>>() };
        let mut fact = state.current.take().unwrap();
        fact.when = state.builder.view_model.initialization_when(&fact);
        state.output.push(fact.output_bound(state.names));
    }
    let input = address::merge_initializations(original.output).into_iter();
    let count = input.len();
    let mut state = Bound { builder, names, input, current: None, output: Vec::new() };
    unsafe { bind_canonical_initializations(std::ptr::from_mut(&mut state).cast(), count, local, bind) };
    Some(address::merge_initializations(state.output))
}

async fn prefix_bindings(builder: &Builder<'_>, parameters: &[CallParameter]) -> Result<Bindings> {
    unsafe extern "C" fn bind(context: *mut c_void, slot: usize, source: usize) {
        let result = unsafe { &mut *context.cast::<Bindings>() };
        let id = ValueIdentity::Register(slot);
        let resource = ValueIdentity::ResourceParameter(source, 0);
        result.insert(id, with_borrow(identity(id), view::Borrow::source(view::Source::Parameter(resource, Vec::new()))));
    }
    let mut result = Bindings::new();
    let mut slot = 0;
    for parameter in parameters {
        let (reference, width) = match &parameter.kind {
            CallParameterKind::Value(ty) => (0, ty.components.len()),
            CallParameterKind::Reference { .. } => (1, 0),
        };
        let (source, dataset) = match parameter.origin.as_deref() {
            Some(ParameterOrigin::Parameter { index, .. }) => {
                let query = builder.scope.parameters().nth(*index).unwrap();
                let bound = unsafe { builder.world.call(query.bound(builder.world)).await }?;
                (*index, u32::from(bound.ty.dataset))
            }
            _ => (0, 0),
        };
        let layout = PrefixParameterLayout { dataset, reference, width, source };
        slot = unsafe { bind_canonical_prefix(std::ptr::from_mut(&mut result).cast(), slot, layout, bind) };
    }
    Ok(result)
}

impl CanonicalModelHost {
    const OPERATIONS: Self = Self {
        inspect: Self::inspect, payload: Self::payload, element: Self::element,
        sources: Self::sources, prefixes: Self::prefixes, elements: Self::elements,
    };

    unsafe extern "C" fn inspect(model: *const Returned) -> CanonicalModelFacts {
        let model = unsafe { &*model };
        let (kind, payloads) = match model {
            Returned::Unit => (CanonicalModelKind::Unit, 0),
            Returned::Value(_) => (CanonicalModelKind::Value, 0),
            Returned::OwnedValue(value) => (CanonicalModelKind::Owned, value.payloads.len()),
            Returned::Dataset(_) => (CanonicalModelKind::Data, 0),
        };
        CanonicalModelFacts { kind, payloads }
    }

    unsafe extern "C" fn payload(model: *mut Returned, index: usize, mode: ModelWalkMode) -> *mut Returned {
        match mode {
            ModelWalkMode::Collect => {
                let Returned::OwnedValue(value) = (unsafe { &*model }) else { unreachable!() };
                value.payloads[index].as_deref().map_or(std::ptr::null_mut(), |payload| std::ptr::from_ref(payload).cast_mut())
            }
            ModelWalkMode::Prefix => {
                let Returned::OwnedValue(value) = (unsafe { &mut *model }) else { unreachable!() };
                value.payloads[index].as_deref_mut().map_or(std::ptr::null_mut(), std::ptr::from_mut)
            }
        }
    }

    unsafe extern "C" fn element(model: *const Returned) -> *mut Returned {
        let Returned::Dataset(data) = (unsafe { &*model }) else { unreachable!() };
        data.elements.known().map_or(std::ptr::null_mut(), |value| std::ptr::from_ref(value).cast_mut())
    }

    unsafe extern "C" fn sources(context: *mut c_void, model: *const Returned) {
        let output = unsafe { &mut *context.cast::<BTreeSet<ValueIdentity>>() };
        let value = unsafe { &*model }.view_value().unwrap();
        let sources = value.proof.typed_view_borrow(&value.ty).owners().sources;
        collect_parameter_sources(sources.into_iter(), output);
    }

    unsafe extern "C" fn prefixes(context: *mut c_void, model: *mut Returned) {
        let resources = unsafe { &*context.cast::<Bindings>() };
        let Returned::Dataset(data) = (unsafe { &mut *model }) else { unreachable!() };
        data.prefixes.values_mut().for_each(|fact| *fact = fact.substitute_values(resources));
    }

    unsafe extern "C" fn elements(context: *mut c_void, model: *mut Returned) {
        let Returned::Dataset(data) = (unsafe { &mut *model }) else { unreachable!() };
        data.elements = std::mem::take(&mut data.elements).map(&mut |mut value| {
            unsafe { visit_canonical_model(std::ptr::from_mut(value.as_mut()).cast(),
                context, ModelWalkMode::Prefix, Self::OPERATIONS) };
            value
        }, &mut |condition| condition);
    }
}

struct CanonicalOutput<'a, 'world> {
    builder: &'a mut Builder<'world>,
    returned: Option<Returned>,
    written: Vec<Option<Returned>>,
    models: Vec<Option<Returned>>,
    next: usize,
    bindings: Bindings,
    sources: BTreeSet<ValueIdentity>,
    resources: Bindings,
    names: Option<bounds::OutputBindings>,
    initialization: Option<Vec<address::Initialization>>,
}

impl CanonicalOutput<'_, '_> {
    fn source(&self, index: usize) -> Option<&Returned> {
        if index == 0 { self.returned.as_ref() } else { self.written[index-1].as_ref() }
    }

    unsafe extern "C" fn present(context: *mut c_void, index: usize, mode: OutputMode) -> u32 {
        let state = unsafe { &*context.cast::<Self>() };
        if mode == OutputMode::Translate { state.models[index].is_some().into() }
        else { state.source(index).is_some().into() }
    }

    unsafe extern "C" fn collect(context: *mut c_void, index: usize) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let model = if index == 0 { state.returned.as_ref() } else { state.written[index-1].as_ref() }.unwrap();
        unsafe { visit_canonical_model(std::ptr::from_ref(model).cast_mut().cast(),
            std::ptr::from_mut(&mut state.sources).cast(), ModelWalkMode::Collect, CanonicalModelHost::OPERATIONS) };
    }

    unsafe extern "C" fn capture(context: *mut c_void, index: usize) {
        let state = unsafe { &mut *context.cast::<Self>() };
        if index == 0 {
            state.builder.view_model.capture(state.returned.as_ref().unwrap(), view_contracts::Output::Returned);
        } else {
            state.builder.view_model.capture(state.written[index-1].as_ref().unwrap(),
                |slot| view_contracts::Output::Written(index-1, slot));
        }
    }

    unsafe extern "C" fn model(context: *mut c_void, index: usize) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let source = if index == 0 { state.returned.take() } else { state.written[index-1].take() };
        let (model, next) = canonical_model(state.builder, source, index, state.next, &mut state.bindings);
        state.models.push(model);
        state.next = next;
    }

    unsafe extern "C" fn empty(context: *mut c_void) {
        unsafe { &mut *context.cast::<Self>() }.models.push(None);
    }

    unsafe extern "C" fn translate(context: *mut c_void, index: usize) {
        let state = unsafe { &mut *context.cast::<Self>() };
        translate_in_place(state.models[index].as_mut().unwrap(), &state.bindings, false);
    }

    unsafe extern "C" fn prefix(context: *mut c_void, index: usize) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let model = state.models[index].as_mut().unwrap();
        unsafe { visit_canonical_model(std::ptr::from_mut(model).cast(), std::ptr::from_ref(&state.resources).cast_mut().cast(),
            ModelWalkMode::Prefix, CanonicalModelHost::OPERATIONS) };
    }

    fn visit(&mut self, mode: OutputMode) {
        let count = if mode == OutputMode::Translate { self.models.len() } else { 1+self.written.len() };
        let host = CanonicalOutputsHost {
            present: Self::present, sources: Self::collect, capture: Self::capture, model: Self::model,
            empty: Self::empty, translate: Self::translate, prefix: Self::prefix,
        };
        unsafe { visit_canonical_outputs(std::ptr::from_mut(self).cast(), count, mode, host) };
    }

    unsafe extern "C" fn body_elements(context: *mut c_void) {
        let state = unsafe { &mut *context.cast::<Self>() };
        element_inputs(state.builder, &mut state.bindings);
    }
    unsafe extern "C" fn body_sources(context: *mut c_void) {
        unsafe { &mut *context.cast::<Self>() }.visit(OutputMode::Sources);
    }
    unsafe extern "C" fn body_bind_sources(context: *mut c_void) {
        let state = unsafe { &mut *context.cast::<Self>() };
        bind_element_sources(std::mem::take(&mut state.sources), &mut state.bindings);
    }
    unsafe extern "C" fn body_capture(context: *mut c_void) {
        unsafe { &mut *context.cast::<Self>() }.visit(OutputMode::Capture);
    }
    unsafe extern "C" fn body_memory(context: *mut c_void) {
        let state = unsafe { &mut *context.cast::<Self>() };
        memory_bindings(&state.builder.view_model.uses, &mut state.bindings);
    }
    unsafe extern "C" fn body_models(context: *mut c_void) {
        unsafe { &mut *context.cast::<Self>() }.visit(OutputMode::Models);
    }
    unsafe extern "C" fn body_names(context: *mut c_void) {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.names = Some(names(&state.bindings));
    }
    unsafe extern "C" fn body_initialization(context: *mut c_void) {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.initialization = canonical_initialization(state.builder, state.names.as_ref().unwrap());
    }
    unsafe extern "C" fn body_publish_names(context: *mut c_void) {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.builder.view_model.parameters = state.names.take().unwrap();
    }
    const BODY: CanonicalBodyHost = CanonicalBodyHost {
        elements: Self::body_elements, sources: Self::body_sources, bind_sources: Self::body_bind_sources,
        capture: Self::body_capture, memory: Self::body_memory, models: Self::body_models, names: Self::body_names,
        initialization: Self::body_initialization, publish_names: Self::body_publish_names,
    };
}

pub(in crate::check) async fn canonical(
    builder: &mut Builder<'_>, returned: Option<Returned>, inputs: &[Reg],
    parameters: &[CallParameter], written: Vec<Option<Returned>>,
) -> Result<(Option<Returned>, Vec<Reg>, Vec<Option<Returned>>, Option<Vec<address::Initialization>>)> {
    let mut bindings = Bindings::new();
    builder.view_model.input_width = inputs.len();
    seed_bindings(builder, returned.as_ref(), inputs, &mut bindings);
    unsafe { builder.world.call(source_bindings(builder, &mut bindings)).await }?;
    let mut output = CanonicalOutput { builder, returned, written, models: Vec::new(), next: inputs.len(),
        bindings, sources: BTreeSet::new(), resources: Bindings::new(), names: None, initialization: None };
    unsafe { canonical_body(std::ptr::from_mut(&mut output).cast(), CanonicalOutput::BODY) };
    let builder = &*output.builder;
    output.resources = unsafe { builder.world.call(prefix_bindings(builder, parameters)).await }?;
    output.visit(OutputMode::Translate);
    let mut models = output.models.into_iter();
    Ok((models.next().unwrap(), (0..inputs.len()).collect(), models.collect(), output.initialization))
}
