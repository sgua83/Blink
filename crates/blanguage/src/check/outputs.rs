//! Declared output initialization is part of the original function contract.
//! Its predicates use input snapshots and the real returned value, never a
//! runtime initialization flag or a second resource owner.
use super::*;
use application::Ownership;
use owned_presence::Presence;
use returns::Returned;
#[path="outputs/contract_condition.rs"]
mod contract_condition;
mod task_snapshots {
    //! Blink owns named task input snapshots. Types and Builder operations retain their native owners.
    use super::*;
    use super::contract_condition::{Bytes, SnapshotRoot, TaskWord, visit_input_names};
    use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};
    use std::ffi::c_void;
    use std::ptr;

    type Address = *mut c_void;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct SnapshotOperand {
        value: bounds::Operand,
        present: u32,
    }

    impl From<Option<bounds::Operand>> for SnapshotOperand {
        fn from(value: Option<bounds::Operand>) -> Self {
            Self {
                value: value.unwrap_or(bounds::Operand::Constant(Scalar::U32, 0)),
                present: u32::from(value.is_some()),
            }
        }
    }

    impl SnapshotOperand {
        fn operand(self) -> Option<bounds::Operand> { (self.present != 0).then_some(self.value) }
    }

    impl Native for SnapshotOperand {
        fn empty() -> Self { None.into() }

        unsafe fn write(&self, output: Slot) {
            unsafe { self.operand().write(output) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let mut value = None::<bounds::Operand>;
            let status = unsafe { Native::read(context, &mut value) };
            if status == ReadStatus::Success { *output = value.into(); }
            status
        }
    }

    #[repr(u32)]
    enum SnapshotNames { Output, Parameter }

    #[repr(C)]
    struct SnapshotArgument {
        identity: ValueIdentity,
        ranges: *const crate::ir::scalar_ranges::BitRange,
        count: usize,
        exists: u32,
        symbolic: u32,
    }

    #[repr(C)]
    struct SnapshotRow {
        name: Bytes,
        ty: *const Ty,
        words: *const SnapshotOperand,
        count: usize,
    }

    #[repr(C)]
    struct SnapshotInput {
        key: Bytes,
        value: *const Value,
        ty: *const Ty,
        components: usize,
        literal: u32,
    }

    #[repr(C)]
    struct CaptureHost {
        roots: unsafe extern "C" fn(Address, usize, Address, SnapshotRoot),
        next: unsafe extern "C" fn(Address) -> SnapshotInput,
        word: unsafe extern "C" fn(*const Value, usize, u32) -> SnapshotOperand,
        keep_type: unsafe extern "C" fn(*const Ty) -> *const Ty,
        drop_type: unsafe extern "C" fn(*const Ty),
    }

    #[repr(C)]
    struct MaterializeHost {
        word: unsafe extern "C" fn(Address, SnapshotOperand) -> TaskWord,
        constant: unsafe extern "C" fn(Address, Scalar, u64) -> Reg,
        append: unsafe extern "C" fn(Address, Reg),
        finish: unsafe extern "C" fn(Address, Bytes, *const Ty),
    }

    #[repr(C)]
    struct Cursor { front: usize, back: usize }

    #[derive(Default)]
    #[repr(C)]
    pub(super) struct TaskSnapshots {
        records: Address,
        root: usize,
        count: usize,
        capacity: usize,
    }

    // The native store mutates only through an exclusive borrow. Each retained Ty
    // has its own shared lifetime. Read cursors borrow storage without retaining it.
    unsafe impl Send for TaskSnapshots where Ty: Send + Sync {}
    unsafe impl Sync for TaskSnapshots where Ty: Send + Sync {}

    unsafe extern "C" {
        #[link_name = "bootstrap.task_parameters::capture_task_snapshots"]
        fn capture_snapshots(output: &mut TaskSnapshots, clauses: usize, context: Address, host: CaptureHost);
        #[link_name = "bootstrap.task_parameters::insert_task_snapshot"]
        fn insert_snapshot(output: &mut TaskSnapshots, row: SnapshotRow, drop_type: unsafe extern "C" fn(*const Ty));
        #[link_name = "bootstrap.task_parameters::clone_task_snapshots"]
        fn clone_snapshots(source: &TaskSnapshots, output: &mut TaskSnapshots,
            retain_type: unsafe extern "C" fn(*const Ty) -> *const Ty);
        #[link_name = "bootstrap.task_parameters::clear_task_snapshots"]
        fn clear_snapshots(output: &mut TaskSnapshots, drop_type: unsafe extern "C" fn(*const Ty));
        #[link_name = "bootstrap.task_parameters::task_snapshot_cursor"]
        fn snapshot_cursor(source: &TaskSnapshots) -> Cursor;
        #[link_name = "bootstrap.task_parameters::next_task_snapshot"]
        fn next_snapshot(source: &TaskSnapshots, cursor: &mut Cursor) -> *const SnapshotRow;
        #[link_name = "bootstrap.task_parameters::bind_task_snapshot_names"]
        fn bind_snapshot_names(output: &mut TaskSnapshots, bindings: &bounds::OutputBindings, role: SnapshotNames);
        #[link_name = "bootstrap.task_parameters::bind_task_snapshot_arguments"]
        fn bind_snapshot_arguments(output: &mut TaskSnapshots, context: *const c_void, preserve_unbound: u32,
            find: unsafe extern "C" fn(*const c_void, &ValueIdentity) -> SnapshotArgument);
        #[link_name = "bootstrap.task_parameters::materialize_task_conditions"]
        fn materialize_snapshots(source: &TaskSnapshots, context: Address, host: MaterializeHost) -> u32;
        #[link_name = "codec.value_format::contract_write_text"]
        fn write_text(value: Bytes, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
    }

    unsafe extern "C" fn keep_type(ty: *const Ty) -> *const Ty {
        Arc::into_raw(Arc::new(unsafe { &*ty }.clone()))
    }

    unsafe extern "C" fn retain_type(ty: *const Ty) -> *const Ty {
        unsafe { Arc::increment_strong_count(ty) };
        ty
    }

    unsafe extern "C" fn drop_type(ty: *const Ty) {
        drop(unsafe { Arc::from_raw(ty) });
    }

    impl Clone for TaskSnapshots {
        fn clone(&self) -> Self {
            let mut output = Self::default();
            unsafe { clone_snapshots(self, &mut output, retain_type) };
            output
        }
    }

    impl Drop for TaskSnapshots {
        fn drop(&mut self) {
            unsafe { clear_snapshots(self, drop_type) };
        }
    }

    impl TaskSnapshots {
        pub(super) fn capture(clauses: &[(Vec<usize>, OutputCondition)], inputs: &BTreeMap<String, Value>) -> Self {
            struct Capture<'a> {
                clauses: &'a [(Vec<usize>, OutputCondition)],
                input: std::collections::btree_map::Iter<'a, String, Value>,
            }

            unsafe extern "C" fn roots(context: Address, index: usize, output: Address, emit: SnapshotRoot) {
                let state = unsafe { &*context.cast::<Capture<'_>>() };
                visit_input_names(&state.clauses[index].1, output, emit);
            }

            unsafe extern "C" fn next(context: Address) -> SnapshotInput {
                let state = unsafe { &mut *context.cast::<Capture<'_>>() };
                match state.input.next() {
                    Some((key, value)) => SnapshotInput { key: Bytes::of(key), value, ty: &value.ty,
                        components: value.regs.len(), literal: u32::from(value.constant.is_some()) },
                    None => SnapshotInput { key: Bytes { data: ptr::null(), count: 0 }, value: ptr::null(),
                        ty: ptr::null(), components: 0, literal: 0 },
                }
            }

            unsafe extern "C" fn word(value: *const Value, index: usize, literal: u32) -> SnapshotOperand {
                let value = unsafe { &*value };
                let scalar = value.ty.components[index].0;
                let bits = if literal != 0 {
                    Some(value.constant.as_ref().unwrap()[index])
                } else {
                    value.proof.known_component_bits(scalar, index)
                };
                Some(match bits {
                    Some(bits) => bounds::Operand::Constant(scalar, bits),
                    None => bounds::Operand::Value(ValueIdentity::Register(value.regs[index])),
                }).into()
            }

            let mut output = Self::default();
            let mut state = Capture { clauses, input: inputs.iter() };
            let host = CaptureHost { roots, next, word, keep_type, drop_type };
            unsafe { capture_snapshots(&mut output, clauses.len(), ptr::from_mut(&mut state).cast(), host) };
            output
        }

        pub(super) fn bind_arguments(&mut self, bindings: &BTreeMap<ValueIdentity, bounds::Proof>, preserve_unbound: bool) {
            unsafe extern "C" fn find(context: *const c_void, identity: &ValueIdentity) -> SnapshotArgument {
                let bindings = unsafe { &*context.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() };
                let Some(proof) = bindings.get(identity) else {
                    return SnapshotArgument { identity: *identity, ranges: ptr::null(), count: 0, exists: 0, symbolic: 0 };
                };
                let actual = proof.known_identity(0);
                let view = proof.element_view(0);
                SnapshotArgument { identity: actual.unwrap_or(*identity), ranges: view.ranges, count: view.count,
                    exists: 1, symbolic: u32::from(actual.is_some()) }
            }
            unsafe { bind_snapshot_arguments(self, ptr::from_ref(bindings).cast(), u32::from(preserve_unbound), find) };
        }

        pub(super) fn bind_outputs(&mut self, bindings: &bounds::OutputBindings) {
            unsafe { bind_snapshot_names(self, bindings, SnapshotNames::Output) };
        }

        pub(super) fn bind_parameters(&mut self, bindings: &bounds::OutputBindings) {
            unsafe { bind_snapshot_names(self, bindings, SnapshotNames::Parameter) };
        }

        pub(super) fn materialize<'a, F>(&'a self, builder: &mut Builder<'_>, map: F) -> Option<Vec<(&'a str, Value)>>
        where F: Fn(bounds::Operand) -> Option<bounds::Operand> {
            struct Output<'values, 'a, 'b, F> {
                builder: &'a mut Builder<'b>,
                registers: Vec<Reg>,
                proof: bounds::Proof,
                values: Vec<(&'values str, Value)>,
                map: F,
            }

            unsafe extern "C" fn word<F>(context: Address, word: SnapshotOperand) -> TaskWord
            where F: Fn(bounds::Operand) -> Option<bounds::Operand> {
                let state = unsafe { &*context.cast::<Output<'_, '_, '_, F>>() };
                word.operand().and_then(&state.map).into()
            }

            unsafe extern "C" fn constant<F>(context: Address, scalar: Scalar, bits: u64) -> Reg {
                let state = unsafe { &mut *context.cast::<Output<'_, '_, '_, F>>() };
                let value = state.builder.constant(scalar, bits);
                let component = state.registers.len();
                state.proof.assign(&[component], component + 1, bounds::Proof::capture(&value));
                value.regs[0]
            }

            unsafe extern "C" fn append<F>(context: Address, register: Reg) {
                unsafe { &mut *context.cast::<Output<'_, '_, '_, F>>() }.registers.push(register);
            }

            unsafe extern "C" fn finish<F>(context: Address, name: Bytes, ty: *const Ty) {
                let state = unsafe { &mut *context.cast::<Output<'_, '_, '_, F>>() };
                let proof = std::mem::take(&mut state.proof);
                let ty = unsafe { &*ty }.clone();
                let constant = proof.known_value(&ty);
                state.values.push((unsafe { name.text() }, Value {
                    ty, regs: std::mem::take(&mut state.registers),
                    proof, uniform: false, literal: false, constant,
                }));
            }

            let mut state = Output { builder, registers: Vec::new(), proof: bounds::Proof::default(), values: Vec::with_capacity(self.count), map };
            let host = MaterializeHost { word: word::<F>, constant: constant::<F>, append: append::<F>, finish: finish::<F> };
            let complete = unsafe { materialize_snapshots(self, ptr::from_mut(&mut state).cast(), host) };
            (complete != 0).then_some(state.values)
        }
    }

    impl Native for TaskSnapshots {
        fn empty() -> Self { Self::default() }

        unsafe fn write(&self, output: Slot) {
            unsafe extern "C" fn name(name: contracts::Address, output: Slot) {
                unsafe { write_text(*name.cast::<Bytes>(), output, contracts::append) };
            }

            unsafe extern "C" fn fields(source: contracts::Address, output: Slot) {
                let row = unsafe { &*source.cast::<SnapshotRow>() };
                let words = unsafe { std::slice::from_raw_parts(row.words, row.count) };
                unsafe {
                    contracts::write_pair_with(row.ty.cast(), contracts::address(&words), output,
                        contracts::write_value::<Ty>, contracts::write_slice_value::<SnapshotOperand>);
                }
            }

            unsafe extern "C" fn row(source: contracts::Address, output: Slot) {
                let row = unsafe { *source.cast::<&SnapshotRow>() };
                unsafe { contracts::write_pair_with(contracts::address(&row.name), contracts::address(row), output, name, fields) };
            }

            let mut cursor = unsafe { snapshot_cursor(self) };
            let rows = std::iter::from_fn(|| unsafe { next_snapshot(self, &mut cursor).as_ref() });
            unsafe { contracts::write_entries(self.count, rows, output, row) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            unsafe extern "C" fn row(context: Slot, destination: Slot) -> ReadStatus {
                let mut row = <(String, (Ty, Vec<SnapshotOperand>))>::empty();
                let status = unsafe { Native::read(context, &mut row) };
                if status == ReadStatus::Success {
                    let (name, (ty, words)) = row;
                    let row = SnapshotRow { name: Bytes::of(&name), ty: Arc::into_raw(Arc::new(ty)),
                        words: words.as_ptr(), count: words.len() };
                    let destination = unsafe { &mut *destination.cast::<TaskSnapshots>() };
                    unsafe { insert_snapshot(destination, row, drop_type) };
                }
                status
            }

            unsafe { contracts::read_entries(context, contracts::slot(output), row) }
        }
    }
}
use task_snapshots::TaskSnapshots;
use contract_condition::{ConditionPath,PathField,PathMode,add_input_names,bind_constants,condition_type,output_root,positional_index};
use std::borrow::Cow;

#[derive(Clone, Copy)]
enum Clauses<'a> {
    Declaration(&'a crate::generics::Instance),
    Signature(usize, &'a [ContractPredicate], Span),
    Native(&'a [Param], &'a [FunctionContract], &'a str, Span),
}
/// Read source clauses with their real instance bindings, or a concrete cfn signature.
#[derive(Clone, Copy)]
pub(super) struct Contract<'a> {
    pub(super) source: &'a crate::Source,
    pub(super) module: &'a str,
    pub(super) imports: &'a crate::names::Imports,
    public: bool,
    clauses: Clauses<'a>,
}
impl<'a> From<&'a crate::generics::Instance> for Contract<'a> {
    fn from(instance: &'a crate::generics::Instance) -> Self {
        let definition=&instance.definition;
        Self { source:&definition.source, module:&definition.module,
            imports:&definition.imports, public:definition.public,
            clauses:Clauses::Declaration(instance) }
    }
}
impl<'a> Contract<'a> {
    pub(super) fn signature(source:&'a crate::Source,module:&'a str,imports:&'a crate::names::Imports,
        argument_count:usize,outputs:&'a [ContractPredicate],span:Span)->Self {
        Self { source,module,imports,public:false,clauses:Clauses::Signature(argument_count,outputs,span) }
    }
    pub(super) fn declaration_origin(self)->Option<SourceDeclaration>{
        match self.clauses {
            Clauses::Declaration(instance)=>instance.definition.declaration_origin(),
            Clauses::Signature(..)|Clauses::Native(..)=>None,
        }
    }
    pub(super) fn native(scope:&'a LexicalScope,parameters:&'a [Param],contracts:&'a [FunctionContract],name:&'a str,span:Span)->Self {
        Self{source:scope.source(),module:scope.module(),imports:scope.imports(),public:false,
            clauses:Clauses::Native(parameters,contracts,name,span)}
    }
    pub(super) fn parameters(self)->impl Iterator<Item=ScopeParameter<'a>> {
        let(declaration,bound)=match self.clauses {
            Clauses::Declaration(instance)=>(Some(instance),None),
            Clauses::Native(parameters,..)=>(None,Some(parameters)),
            // An indirect call supplies its actual captured values separately.
            Clauses::Signature(..)=>(None,None),
        };
        declaration.into_iter().flat_map(|instance|instance.definition.function.params().into_iter()
            .map(move|parameter|ScopeParameter::Declaration(instance,parameter)))
            .chain(bound.into_iter().flat_map(|parameters|parameters.iter().map(ScopeParameter::Bound)))
    }
    pub(super) fn span(self)->Span {
        match self.clauses {Clauses::Declaration(instance)=>instance.definition.function.span(),
            Clauses::Signature(_,_,span)|Clauses::Native(_,_,_,span)=>span}
    }
    pub(super) fn name(self)->Option<&'a str> {
        match self.clauses {Clauses::Declaration(instance)=>Some(instance.definition.function.name()),
            Clauses::Native(_,_,name,_)=>Some(name),Clauses::Signature(..)=>None}
    }
    pub(super) async fn validate_source(self,world:&World)->Result<()> {
        if let Clauses::Declaration(instance)=self.clauses
            && !instance.definition.function.c_abi(){unsafe { world.call(validate(world,instance)).await }?;}
        Ok(())
    }
    pub(super) fn contracts(self)->impl Iterator<Item=FunctionContract>+'a {
        let(declaration,signature,native)=match self.clauses {
            Clauses::Declaration(instance)=>(Some(instance),None,None),
            Clauses::Signature(_,clauses,span)=>(None,Some((clauses,span)),None),
            Clauses::Native(_,clauses,..)=>(None,None,Some(clauses)),
        };
        declaration.into_iter().flat_map(|instance|instance.contracts())
            .chain(signature.into_iter().flat_map(|(clauses,span)|clauses.iter().map(move|predicate|{
                let kind=if matches!(predicate,ContractPredicate::Nonzero(_)){ContractKind::Requires}else{ContractKind::Ensures};
                FunctionContract{kind,predicate:predicate.clone(),span}
            }))).chain(native.into_iter().flat_map(|clauses|clauses.iter().cloned()))
    }
    pub(super) fn c_call_inputs(self, returns: bool) -> (Option<Access>, BTreeSet<String>) {
        let mut names = BTreeSet::new();
        let memory = external_memory(self.contracts().filter_map(|contract| {
            match (contract.kind, &contract.predicate) {
                (ContractKind::Requires, ContractPredicate::Nonzero(path)) => {
                    names.insert(path.split('.').next().unwrap().to_owned());
                }
                (ContractKind::Ensures, ContractPredicate::Initialized {condition,..}) if returns => {
                    add_input_names(condition, &mut names);
                }
                _ => {}
            }
            (contract.kind==ContractKind::Ensures).then_some(contract.predicate)
        }));
        (memory, names)
    }
    pub(super) fn nonzero_inputs(self)->impl Iterator<Item=(String,Span)>+'a {
        self.contracts().filter_map(|contract|match (contract.kind,contract.predicate) {
            (ContractKind::Requires,ContractPredicate::Nonzero(path))=>Some((path,contract.span)),
            _=>None,
        })
    }
    pub(super) fn parameter_name(self,index:usize)->String {
        match self.clauses {
            Clauses::Declaration(instance)=>instance.definition.function.params().at(index).name().into(),
            Clauses::Signature(..)=>format!("argument{index}"),
            Clauses::Native(parameters,..)=>parameters[index].name.clone(),
        }
    }
    fn condition_scope(self) -> ConditionScope<'a> {
        let parameters = match self.clauses {
            Clauses::Declaration(instance) => ConditionParameters::Declaration(instance),
            Clauses::Native(parameters,..) => ConditionParameters::Native(parameters),
            Clauses::Signature(count,..) => ConditionParameters::Captured(count),
        };
        ConditionScope { source: self.source, module: self.module, imports: self.imports,
            public: self.public, parameters }
    }
}

#[derive(Clone, Copy)]
enum ConditionParameters<'a> {
    Declaration(&'a crate::generics::Instance),
    Native(&'a [Param]),
    Positional(&'a [(Access, TypeName)]),
    Captured(usize),
}

#[derive(Clone, Copy)]
struct ConditionScope<'a> {
    source: &'a Source,
    module: &'a str,
    imports: &'a crate::names::Imports,
    public: bool,
    parameters: ConditionParameters<'a>,
}
impl<'a> ConditionScope<'a> {
    fn has_parameter(self, name: &str) -> bool {
        match self.parameters {
            ConditionParameters::Declaration(instance) => {
                instance.definition.function.params().iter().any(|parameter| parameter.name()==name)
            }
            ConditionParameters::Native(parameters) => parameters.iter().any(|parameter| parameter.name==name),
            ConditionParameters::Positional(parameters) => positional_index(name) < parameters.len(),
            ConditionParameters::Captured(count) => positional_index(name) < count,
        }
    }

    async fn parameter_type(self, world: &World, name: &str, span: Span) -> Result<Option<Cow<'a, TypeName>>> {
        match self.parameters {
            ConditionParameters::Declaration(instance) => {
                let Some(parameter) = instance.definition.function.params().iter().find(|parameter| parameter.name()==name)
                    else { return Ok(None); };
                let ty = unsafe {
                    world.call(instance.bindings.type_name(world, &parameter.ty(), (self.source,self.module,self.imports), span)).await
                }?;
                Ok(Some(Cow::Owned(ty)))
            }
            ConditionParameters::Native(parameters) => {
                Ok(parameters.iter().find(|parameter| parameter.name==name).map(|parameter| Cow::Borrowed(&parameter.ty)))
            }
            ConditionParameters::Positional(parameters) => {
                Ok(parameters.get(positional_index(name)).map(|(_, ty)| Cow::Borrowed(ty)))
            }
            ConditionParameters::Captured(_) => Ok(None),
        }
    }
}

pub(super) fn external_memory<P:std::borrow::Borrow<ContractPredicate>>(predicates:impl IntoIterator<Item=P>)->Option<Access> {
    let(mut reads,mut writes)=(true,true);
    for predicate in predicates {if let ContractPredicate::Memory(access)=predicate.borrow() {
        reads&=access.is_some_and(|access|access.reads());
        writes&=access.is_some_and(|access|access.writes());
    }}
    match(reads,writes){(true,true)=>Some(Access::InOut),(true,false)=>Some(Access::Read),(false,true)=>Some(Access::Write),(false,false)=>None}
}

pub(super) async fn validate(world: &World, instance: &crate::generics::Instance) -> Result<()> {
    let definition=&instance.definition;
    if !instance.contracts()
        .any(|contract| matches!(contract.predicate, ContractPredicate::Initialized { .. })) {
        return Ok(());
    }
    let mut parameters=Vec::new();
    for param in instance.parameters(world) {
        let param=unsafe { world.call(param).await }?;
        let ty=unsafe { world.call(cooperative::parameter_type(world,&param,
            (&definition.source,&definition.module,&definition.imports,definition.function.kind()),Target::Cpu)).await }?;
        parameters.push(if param.ty.dataset {
            Ty::owned_dataset(ty.syntax(),unsafe { world.call(world.shape(&param.ty.count,&definition.source,
                param.span,&definition.module,&definition.imports)).await }?)
        } else { ty });
    }
    let result_name = unsafe { world.call(instance.bindings.type_name(world,&definition.function.result(),
        (&definition.source,&definition.module,&definition.imports),definition.function.span())).await }?;
    let result = if result_name.name == "void" || result_name.is_never() { None } else {
        let ty = unsafe { world.call(world.ty(&result_name, &definition.source, definition.function.span(),
            &definition.module, &definition.imports)).await }?;
        Some(if result_name.dataset {
            Ty::owned_dataset(ty.syntax(), unsafe { world.call(world.shape(&result_name.count, &definition.source,
                definition.function.span(), &definition.module, &definition.imports)).await }?)
        } else { ty })
    };
    unsafe { world.call(validate_named(world, instance, |index| &parameters[index], &result_name, result.as_ref())).await }
}
pub(super) async fn validate_named<'a>(world: &World, instance: &crate::generics::Instance,
    parameter_type: impl Fn(usize) -> &'a Ty, result_name: &TypeName, returned: Option<&Ty>,
) -> Result<()> {
    let definition=&instance.definition;
    let input = |name: &str| definition.function.params().iter().enumerate()
        .find(|(_, param)| param.name() == name)
        .map(|(index, param)| (param.access(), parameter_type(index)));
    for contract in instance.contracts() {
        if definition.function.c_abi() && contract.kind == ContractKind::Requires
            && let ContractPredicate::Nonzero(path) = &contract.predicate {
            contracts::validate_nonzero_input(path, &input, &definition.source, contract.span)?;
            continue;
        }
        let ContractPredicate::Initialized { value, condition } = &contract.predicate else { continue; };
        if contract.kind != ContractKind::Ensures || definition.function.kind() != FunctionKind::Value {
            return definition.source.fail(contract.span, "B225", "initialized 是普通函数的 ensures 输出合同");
        }
        let condition = unsafe { world.call(normalize(world, Contract::from(instance).condition_scope(), result_name, condition, contract.span)).await }?;
        unsafe { world.call(validate_output(world,value, &condition, &input, returned, &definition.source, contract.span)).await }?;
    }
    Ok(())
}

pub(super) fn declared<'a>(definition: impl Into<Contract<'a>>, parameter: usize) -> bool {
    let definition = definition.into();
    let name = definition.parameter_name(parameter);
    definition.contracts().any(|contract| matches!(contract.predicate,
        ContractPredicate::Initialized { value, .. } if output_root(&value, &name)))
}

fn output_input_names(definition:Contract<'_>) -> BTreeSet<String> {
    let mut names = BTreeSet::new();
    for contract in definition.contracts() {
        if let ContractPredicate::Initialized { condition, .. } = &contract.predicate {
            add_input_names(condition, &mut names);
        }
    }
    names
}

enum SnapshotInput {
    Value(Value),
    DatasetLength(usize,bounds::Proof),
    Place(Place,Span),
}

async fn collect_inputs(
    builder:&mut Builder<'_>, definition:Contract<'_>, env:&BTreeMap<String,Binding>,
    names:&BTreeSet<String>,
)->Result<BTreeMap<String,Value>> {
    let snapshot=freeze_inputs(definition,env,names);
    unsafe{builder.world.call(materialize_inputs(builder,snapshot)).await}
}

fn freeze_inputs(definition:Contract<'_>,env:&BTreeMap<String,Binding>,names:&BTreeSet<String>)
    ->Vec<(String,SnapshotInput)>
{
    definition.parameters().filter_map(|parameter|{
        let name=parameter.name();
        if !names.contains(name){return None;}
        let value=match env.get(name)? {
            Binding::Value(value) if parameter.access()==Access::Value=>SnapshotInput::Value(value.clone()),
            Binding::OwnedValue(value) if parameter.access()==Access::Value=>SnapshotInput::Value(value.value.clone()),
            Binding::Owned(owner) if parameter.access()==Access::Value=>SnapshotInput::Place(owner.place.clone(),parameter.span()),
            Binding::Data(data)=>return Some((format!("{name}.length"),SnapshotInput::DatasetLength(data.binding,data.length.clone()))),
            Binding::ApplicationData(data)=>SnapshotInput::Value(Builder::dataset_storage_value(data)),
            Binding::DataReference(data)=>SnapshotInput::Value(Builder::dataset_storage_value(&data.data)),
            _=>return None,
        };
        Some((name.to_owned(),value))
    }).collect()
}

async fn materialize_inputs(builder:&mut Builder<'_>,snapshot:Vec<(String,SnapshotInput)>)
    ->Result<BTreeMap<String,Value>>
{
    let mut result=BTreeMap::new();
    for (name,input) in snapshot {
        let value=match input {
            SnapshotInput::Value(value)=>value,
            SnapshotInput::DatasetLength(binding,proof)=>builder.data_length_value(binding,proof),
            SnapshotInput::Place(place,span)=>unsafe{builder.world.call(builder.read_place(&place,span,None)).await}?,
        };
        result.insert(name,value);
    }
    Ok(result)
}

pub(super) async fn inputs<'a>(
    builder: &mut Builder<'_>,
    definition: impl Into<Contract<'a>>,
    env: &BTreeMap<String, Binding>,
) -> Result<BTreeMap<String, Value>> {
    let definition=definition.into();
    unsafe { builder.world.call(collect_inputs(builder,definition,env,&output_input_names(definition))).await }
}
pub(super) async fn condition_inputs(
    builder: &mut Builder<'_>,
    definition: Contract<'_>,
    env: &BTreeMap<String, Binding>,
    condition: &OutputCondition,
) -> Result<BTreeMap<String, Value>> {
    let mut names = BTreeSet::new();
    add_input_names(condition, &mut names);
    unsafe { builder.world.call(collect_inputs(builder, definition, env, &names)).await }
}


async fn capture_current_inputs(
    builder:&mut Builder<'_>, definition:Contract<'_>, names:&BTreeSet<String>,
)->Result<BTreeMap<String,Value>> {
    let snapshot=freeze_inputs(definition,&builder.env,names);
    unsafe{builder.world.call(materialize_inputs(builder,snapshot)).await}
}

pub(super) async fn current_inputs<'a>(
    builder: &mut Builder<'_>,
    definition: impl Into<Contract<'a>>,
) -> Result<BTreeMap<String, Value>> {
    let definition = definition.into();
    unsafe { builder.world.call(capture_current_inputs(builder, definition, &output_input_names(definition))).await }
}
pub(super) async fn entry_inputs(
    builder: &mut Builder<'_>,
    instance: &crate::generics::Instance,
) -> Result<BTreeMap<String, Value>> {
    let names = output_input_names(instance.into());
    // A mutable owned aggregate must retain the actual ABI input identities
    // before a field's first load or replacement. The original Proof owns them.
    for parameter in &instance.definition.function.params() {
        if parameter.access() == Access::Value
            && names.contains(parameter.name())
            && let Some(Binding::OwnedValue(value)) = builder.env.get_mut(parameter.name())
        {
            value.value.proof = bounds::Proof::capture(&value.value);
        }
    }
    unsafe { builder.world.call(capture_current_inputs(builder, instance.into(), &names)).await }
}


#[derive(Clone, Copy)]
pub(super) enum ConditionInputs<'a> {
    Named(&'a BTreeMap<String, Value>),
    Task(&'a [(&'a str, Value)]),
}

impl<'a> From<&'a BTreeMap<String, Value>> for ConditionInputs<'a> {
    fn from(values: &'a BTreeMap<String, Value>) -> Self { Self::Named(values) }
}

impl<'a> ConditionInputs<'a> {
    fn get(self, name: &str) -> Option<&'a Value> {
        match self {
            Self::Named(values) => values.get(name),
            Self::Task(values) => {
                let index = values.binary_search_by(|(key, _)| key.cmp(&name)).ok()?;
                Some(&values[index].1)
            }
        }
    }
}

pub(super) async fn expression<'input>(
    builder: &mut Builder<'_>,
    definition: Contract<'_>,
    condition: &OutputCondition,
    inputs: impl Into<ConditionInputs<'input>>,
    returned: Option<&Value>,
    span: Span,
    expected: Option<&Ty>,
) -> Result<Value> {
    let declaration = definition.declaration_origin().map(Arc::new);
    let first = builder.code.len();
    let previous_definition = builder.source_definition.take();
    let previous_context = builder.source_context.clone();
    let previous_site = builder.source_site.take();
    match definition.clauses {
        Clauses::Declaration(declaration) if !builder.scope.function().is_some_and(|instance| std::ptr::eq(declaration, instance)) => {
            (builder.source_definition, builder.source_context) = declaration.definition.syntax_context(Some(&declaration.name));
        }
        Clauses::Declaration(_) | Clauses::Signature(..) | Clauses::Native(..) => {
            builder.source_definition = previous_definition.clone();
        }
    }
    builder.source_site = builder.source_at(span, SourceSyntax::Expression);
    let result = async {
        let result = unsafe { builder.world.call(contract_condition::lower(builder, definition, condition, inputs.into(), returned, span)).await };
        let value = result?.ok_or_else(|| Diagnostic {
            source: builder.scope.source().clone(),
            span,
            code: "B225",
            message: "输出条件必须产生bool值".into(),
        })?;
        if let Some(expected) = expected { builder.require_same(expected, &value.ty, span)?; }
        Ok(value)
    }.await;
    if let Some(declaration) = declaration {
        for instruction in &mut builder.code[first..] {
            let retained = OperationOrigin::from_instruction(instruction);
            instruction.generated_origin = Some(Arc::new(GeneratedOrigin {
                reason: GenerationReason::ContractCondition,
                trigger: Some(GenerationAnchor::ContractCondition { declaration: declaration.clone(), span, retained }),
            }));
        }
    }
    builder.source_definition = previous_definition;
    builder.source_context = previous_context;
    builder.source_site = previous_site;
    result
}

pub(super) async fn guards<'a>(
    builder: &mut Builder<'_>,
    definition: impl Into<Contract<'a>>,
    parameter: usize,
    ty: &Ty,
    inputs: &BTreeMap<String, Value>,
    returned: Option<&Value>,
) -> Result<Vec<Presence>> {
    let definition = definition.into();
    let clauses=output_clauses(definition,parameter,ty)?;
    unsafe { builder.world.call(evaluate_guards(builder,definition,ty,clauses.iter().map(|(parts,condition,span)|(parts.as_slice(),condition,*span)),inputs.into(),returned)).await }
}

type GuardClause = (Vec<usize>, OutputCondition, Span);

fn output_clauses(
    definition:Contract<'_>, parameter:usize, ty:&Ty,
)->Result<Vec<GuardClause>> {
    contract_condition::select_guard_clauses(
        definition.source, &definition.parameter_name(parameter), ty, definition.contracts(),
    )
}

async fn evaluate_guards<'a>(
    builder:&mut Builder<'_>, definition:Contract<'_>, ty:&Ty,
    clauses:impl IntoIterator<Item=(&'a [usize],&'a OutputCondition,Span)>, inputs:ConditionInputs<'_>, returned:Option<&Value>,
)->Result<Vec<Presence>> {
    let mut guards = owned_presence::OutputGuards::new(ty.components.len());
    for (components,condition,span) in clauses {
        let when = Presence::input(&unsafe { builder.world.call(expression(
            builder,
            definition,
            condition,
            inputs,
            returned,
            span,
            Some(&Ty::scalar(Scalar::Bool)),
        )).await }?);
        guards.merge(components, &when);
    }
    Ok(guards.finish())
}


// The task keeps the original output predicate and the actual input words it names.
#[derive(Clone)]
pub(super) struct TaskGuard {
    pub target:view::Borrow,
    pub ty:Ty,
    clauses:Vec<(Vec<usize>,OutputCondition)>,
    result:Ty,
    model:Option<Returned>,
    arguments:BTreeMap<ValueIdentity,bounds::Proof>,
    returned:Vec<Reg>,
    inputs:TaskSnapshots,
}

impl Ord for TaskGuard {
    fn cmp(&self,other:&Self)->std::cmp::Ordering {
        use crate::module::codec::Encode;
        self.bytes().cmp(&other.bytes())
    }
}
impl PartialOrd for TaskGuard {
    fn partial_cmp(&self,other:&Self)->Option<std::cmp::Ordering> {Some(self.cmp(other))}
}
impl PartialEq for TaskGuard {
    fn eq(&self,other:&Self)->bool {self.cmp(other).is_eq()}
}
impl Eq for TaskGuard {}

impl TaskGuard {
    pub(super) async fn new(
        builder:&Builder<'_>, definition:Contract<'_>, parameter:usize,
        ty:&Ty, target:view::Borrow, inputs:&BTreeMap<String,Value>, result:&Ty, span:Span,
        model:Option<Returned>, arguments:&BTreeMap<ValueIdentity,bounds::Proof>, returned:&[Reg],
    )->Result<Self> {
        let mut clauses=Vec::new();
        for (components,condition,span) in output_clauses(definition,parameter,ty)? {
            let condition=unsafe { builder.world.call(bind_constants(builder.world,definition.condition_scope(),&condition,span)).await }?;
            clauses.push((components,condition));
        }
        let inputs=TaskSnapshots::capture(&clauses,inputs);
        Ok(Self{target,ty:ty.clone(),clauses,result:result.clone(),model,
            arguments:arguments.clone(),returned:returned.to_vec(),inputs})
    }

    pub(super) fn frame_output_type(&self) -> Option<&Ty> {
        (!self.clauses.is_empty() && self.ty.contains_dataset()).then_some(&self.ty)
    }

    pub(super) fn bind_call_inputs(&mut self, bindings: &BTreeMap<ValueIdentity, bounds::Proof>) {
        self.inputs.bind_arguments(bindings, false);
    }

    pub(super) fn substitute_inputs(&mut self, bindings: &BTreeMap<ValueIdentity, bounds::Proof>) {
        self.inputs.bind_arguments(bindings, true);
    }

    pub(super) fn bind_input_parameters(&mut self, bindings: &bounds::OutputBindings) {
        self.inputs.bind_parameters(bindings);
    }

    pub(super) fn bind_input_outputs(&mut self, bindings: &bounds::OutputBindings) {
        self.inputs.bind_outputs(bindings);
    }

    pub(super) fn map_arguments(&mut self,map:impl Fn(&bounds::Proof)->bounds::Proof) {
        for argument in self.arguments.values_mut(){*argument=map(argument);}
    }

    pub(super) async fn written_value(
        &self,builder:&mut Builder<'_>,returned:Option<&Value>,
    )->Result<Returned> {
        // The ordinary written model names the output. Its consumers load the actual place.
        let regs=self.ty.components.iter().map(|(scalar,_)|builder.reg(*scalar)).collect();
        let value=Value{ty:self.ty.clone(),regs,proof:bounds::Proof::default(),
            uniform:false,literal:false,constant:None};
        let mut output=unsafe { builder.world.call(builder.template_returned(value,true)).await }?;
        if let Some(model)=&self.model {
            let bindings=contract_condition::written_task_bindings(&self.arguments,&self.returned,returned,&output,model);
            native_function::translate_returned(&mut output,model,&bindings,false);
        }
        residency::visit(&mut output,&mut residency::Input::new(0),
            &mut |data,_|data.residency=residency::Residency::cpu());
        Ok(output)
    }

    pub(super) fn result_at_call(
        &self,builder:&mut Builder<'_>,returned:&[Option<ValueIdentity>],
        bindings:&BTreeMap<ValueIdentity,bounds::Proof>,
    )->Option<Value> {
        let regs=contract_condition::materialize_task_result(builder,&self.result,returned,bindings)?;
        Some(Value{ty:self.result.clone(),regs,proof:bounds::Proof::default(),
            uniform:false,literal:false,constant:None})
    }

    pub(super) async fn guards(
        &self, builder:&mut Builder<'_>, returned:Option<&Value>, span:Span,
        map:impl Fn(bounds::Operand)->Option<bounds::Operand>,
    )->Result<Vec<Presence>> {
        let source=builder.scope.source().clone();
        let definition=Contract::signature(&source,"",&crate::names::Imports::EMPTY,0,&[],span);
        let Some(inputs)=self.inputs.materialize(builder,map) else {
            return builder.fail(span,"B224","任务条件输出所引用的实际输入快照未交接");
        };
        let clauses=self.clauses.iter().map(|(parts,condition)|(parts.as_slice(),condition,span));
        unsafe { builder.world.call(evaluate_guards(builder,definition,&self.ty,clauses,ConditionInputs::Task(&inputs),returned)).await }
    }
}

pub(super) async fn contract_predicates(
    builder: &mut Builder<'_>,
    instance: &crate::generics::Instance,
) -> Result<BTreeSet<(ContractKind, ContractPredicate)>> {
    let definition = &instance.definition;
    let mut predicates = BTreeSet::new();
    for contract in instance.contracts() {
        let mut predicate = contract.predicate;
        if let ContractPredicate::Initialized { condition, .. }|ContractPredicate::Cleanup { condition, .. } = &mut predicate {
            *condition = unsafe { builder.world.call(normalize(builder.world, Contract::from(instance).condition_scope(), &unsafe { builder.world.call(instance.bindings.type_name(builder.world,&definition.function.result(),
                (&definition.source,&definition.module,&definition.imports),definition.function.span())).await }?, condition, contract.span)).await }?;
        }
        if let ContractPredicate::Range { intervals, .. } = &mut predicate {
            *intervals = unsafe { builder.world.call(range_constants(builder.world,instance.into(),&LexicalScope::Function(instance.clone()),None,intervals,contract.span)).await }?
                .into_iter().map(|(lower, upper)| (OutputCondition::Constant(lower), OutputCondition::Constant(upper))).collect();
        }
        predicates.insert((contract.kind, predicate));
    }
    Ok(predicates)
}

pub(super) async fn range_constants(
    world: &World, definition: Contract<'_>, lexical:&LexicalScope, scalar: Option<Scalar>,
    intervals: &[(OutputCondition, OutputCondition)], span: Span,
) -> Result<Vec<(OutputConstant, OutputConstant)>> {
    let context=constant::constant_context(lexical.module());
    let(source_definition,source_context)=lexical.syntax_context(None);
    let mut builder=Builder::from_checked(world,lexical,&context,0,source_definition,source_context,BindingUses::default());
    builder.in_function = true;
    let mut endpoint = async |value: &OutputCondition| -> Result<OutputConstant> {
        let value = unsafe { world.call(bind_constants(world, definition.condition_scope(), value, span)).await }?;
        let first = builder.code.len();
        let value = unsafe { world.call(expression(&mut builder, definition, &value, &BTreeMap::new(), None, span, None)).await }?;
        if !value.ty.is_numeric() || value.ty.components.len() != 1
            || value.ty.components[0].0 == Scalar::Bool
            || scalar.is_some_and(|scalar| value.ty != Ty::scalar(scalar))
            || value.constant.is_none()
            || builder.code[first..].iter().any(|inst| !matches!(&inst.kind, InstKind::Constant(..)))
        {
            return definition.source.fail(span, "B225", "range端点必须完全编译期求值，且为选中分量同类型的数值标量");
        }
        Ok(OutputConstant { ty: value.ty, bits: value.constant.unwrap(),
            generated_origin: builder.code.last().and_then(|inst| inst.generated_origin.clone()) })
    };
    let mut endpoints=Vec::new();
    for (lower,upper) in intervals {
        let lower=endpoint(lower).await?;
        let upper=endpoint(upper).await?;
        endpoints.push((lower,upper));
    }
    Ok(endpoints)
}

async fn normalize(world: &World, definition: ConditionScope<'_>, returned: &TypeName,
    value: &OutputCondition, span: Span,
) -> Result<OutputCondition> {
    let value = unsafe { world.call(bind_constants(world, definition, value, span)).await }?;
    let path = async |value: &OutputCondition| {
        let path = ConditionPath::new(value).ok_or_else(|| Diagnostic {
            source: definition.source.clone(), span, code: "B225", message: "输出条件的字段来自输入或returned".into(),
        })?;
        let name = path.name();
        if path.returned() && (returned.name == "void" || returned.is_never()) {
            return definition.source.fail(span, "B225", "无返回值的函数没有returned输入");
        }
        let syntax = if path.returned() { Some(Cow::Borrowed(returned)) }
            else { unsafe { world.call(definition.parameter_type(world,name,span)).await }? };
        let syntax = syntax.ok_or_else(|| Diagnostic { source: definition.source.clone(), span, code: "B225",
            message: format!("输出条件没有输入{name}") })?;
        let mut fields = Vec::new();
        path.fields(PathMode::Declaration, false, &mut fields, |_| None, |fields, _, field| {
            fields.push(field);
            Ok(())
        })?;
        unsafe { world.call(world.output_path_type(&syntax, &fields, definition.source, span, definition.module, definition.imports)).await }
            .map(Cow::Owned)
    };
    unsafe { world.call(contract_condition::identity(world,&value,&path, definition.source, span)).await }
}

pub(crate) async fn bind_function_contracts(
    world: &World, result: &TypeName, parameters: &[(Access, TypeName)], outputs: &[ContractPredicate],
    source: &crate::Source, span: Span, module: &str, imports: &crate::names::Imports,
) -> Result<Vec<ContractPredicate>> {
    if outputs.is_empty() { return Ok(Vec::new()); }
    let contract = ConditionScope { source, module, imports, public: false,
        parameters: ConditionParameters::Positional(parameters) };
    let mut bound = BTreeSet::new();
    for predicate in outputs {
        match predicate {
            ContractPredicate::Nonzero(path) => { bound.insert(ContractPredicate::Nonzero(path.clone())); }
            ContractPredicate::Memory(access) => { bound.insert(ContractPredicate::Memory(*access)); }
            ContractPredicate::Initialized { value, condition } => {
                bound.insert(ContractPredicate::Initialized { value: value.clone(),
                    condition: unsafe { world.call(normalize(world, contract, result, condition, span)).await }? });
            }
            _ => return source.fail(span, "B225", "cfn合同使用requires nonzero、ensures initialized及ensures memory"),
        }
    }
    Ok(bound.into_iter().collect())
}
fn typed_path<'a>(value: &OutputCondition, input: &impl Fn(&str) -> Option<(Access, &'a Ty)>,
    returned: Option<&'a Ty>, source: &Source, span: Span) -> Result<Cow<'a, Ty>> {
    let Some(path) = ConditionPath::new(value) else {
        return source.fail(span, "B225", "输出条件的字段来自输入或returned");
    };
    let name = path.name();
    let ty = if path.returned() {
        returned.ok_or_else(|| Diagnostic { source: source.clone(), span, code: "B225",
            message: "无返回值的函数没有returned输入".into() })?
    } else {
        let Some((access, ty)) = input(name) else {
            return source.fail(span, "B225", format!("输出条件没有输入{name}"));
        };
        if access != Access::Value && ty.dataset.is_none() {
            return source.fail(span, "B225", "输出条件只引用按值输入快照、资源长度和实际returned");
        }
        ty
    };
    let mut selected = Some(Cow::Borrowed(ty));
    path.fields(PathMode::Type, false, &mut selected, |ty| ty.as_deref(), |selected, action, field| {
        let ty = selected.take().unwrap();
        *selected = Some(match action {
            PathField::Length => Cow::Owned(Ty::scalar(Scalar::U32)),
            PathField::Variant => {
                if ty.declared_variant(field).is_none() {
                    return source.fail(span, "B225", "输出条件使用声明的返回变体名称");
                }
                Cow::Owned(Ty::scalar(Scalar::Bool))
            }
            PathField::Member => member_type_only(ty, field, source, span)?,
        });
        Ok(())
    })?;
    Ok(selected.unwrap())
}

async fn validate_output<'a>(world:&World,value: &str, condition: &OutputCondition,
    input: &impl Fn(&str) -> Option<(Access, &'a Ty)>, returned: Option<&'a Ty>,
    source: &Source, span: Span,
) -> Result<()> {
    let mut fields = value.split('.');
    let root = fields.next().unwrap();
    let Some((Access::Write | Access::InOut, ty)) = input(root) else {
        return source.fail(span, "B225", "initialized需要实际write／inout参数或字段");
    };
    // Dataset output positions describe initialized elements; input/return
    // conditions consume the original handle/length storage type.
    let element;
    let ty = if let Some(reference) = &ty.dataset {
        element = unsafe { world.call(world.ty(reference, source, span, "", &crate::names::Imports::EMPTY)).await }?;
        &element
    } else { ty };

    fields.try_fold(Cow::Borrowed(ty), |ty, field| member_type_only(ty, field, source, span))?;
    let path = async |value: &OutputCondition| typed_path(value, input, returned, source, span);
    let condition = unsafe { world.call(condition_type(world,condition,&path, source, span)).await }?;
    operators::same(&Ty::scalar(Scalar::Bool), condition.ty(), source, span)
}

pub(crate) async fn validate_function_contracts(
    world:&World,parameters: &[CallParameter], result: Option<&Ty>, outputs: &[ContractPredicate],
    source: &crate::Source, span: Span,
) -> Result<()> {
    let input = |name: &str| parameters.get(positional_index(name))
        .map(|parameter| match &parameter.kind {
            CallParameterKind::Value(ty) => (Access::Value, ty),
            CallParameterKind::Reference { ty, access } => (*access, ty),
        });
    for output in outputs {
        match output {
            ContractPredicate::Nonzero(path) => contracts::validate_nonzero_input(path, &input, source, span)?,
            ContractPredicate::Initialized { value, condition } => unsafe { world.call(validate_output(world,value, condition, &input, result, source, span)).await }?,
            ContractPredicate::Memory(_) => {},
            _ => return source.fail(span, "B225", "cfn合同使用requires nonzero、ensures initialized及ensures memory"),
        }
    }
    Ok(())
}

pub(super) fn resource_guard(ty: &Ty, offset: u32, guards: &[Presence]) -> Presence {
    guards[ty
        .components
        .iter()
        .position(|(_, at)| *at == offset)
        .unwrap()]
    .clone()
}

#[repr(C)]
struct OwnershipNode { kind: u32, resource: u32, variant: u32, children: u64 }

#[repr(C)]
struct OwnershipChild { model: *mut std::ffi::c_void, offset: u32 }

#[repr(C)]
struct OwnershipHost {
    inspect: unsafe extern "C" fn(*const std::ffi::c_void) -> OwnershipNode,
    restrict_resource: unsafe extern "C" fn(*const std::ffi::c_void, *mut std::ffi::c_void, u32),
    child: unsafe extern "C" fn(*mut std::ffi::c_void, u64, u32) -> OwnershipChild,
}

unsafe extern "C" {
    #[link_name = "bootstrap.written_output::restrict_ownership"]
    fn restrict_ownership(model: *mut std::ffi::c_void, offset: u32, context: *const std::ffi::c_void,
        host: OwnershipHost);
}

pub(super) fn apply_ownership(model: &mut Returned, ty: &Ty, offset: u32, guards: &[Presence]) {
    struct Context<'a> { ty: &'a Ty, guards: &'a [Presence] }
    unsafe extern "C" fn inspect(model: *const std::ffi::c_void) -> OwnershipNode {
        let model = unsafe { &*model.cast::<Returned>() };
        let (resource, variant, children) = match model {
            Returned::OwnedValue(value) => (value.value.ty.has_owned_presence(), value.value.ty.has_variants(), value.payloads.len()),
            _ => (false, false, 0),
        };
        OwnershipNode { kind: model.kind(), resource: u32::from(resource), variant: u32::from(variant), children: children as u64 }
    }
    unsafe extern "C" fn restrict_resource(context: *const std::ffi::c_void, model: *mut std::ffi::c_void, offset: u32) {
        let context = unsafe { &*context.cast::<Context<'_>>() };
        let ownership = Ownership::Owned.restricted(&resource_guard(context.ty, offset, context.guards));
        match unsafe { &mut *model.cast::<Returned>() } {
            Returned::Dataset(data) => data.ownership = ownership,
            Returned::OwnedValue(value) => value.ownership = ownership,
            _ => unsafe { std::hint::unreachable_unchecked() },
        }
    }
    unsafe extern "C" fn child(model: *mut std::ffi::c_void, index: u64, variant: u32) -> OwnershipChild {
        let Returned::OwnedValue(value) = (unsafe { &mut *model.cast::<Returned>() }) else { unsafe { std::hint::unreachable_unchecked() } };
        let index = index as usize;
        if let Some(child) = value.payloads[index].as_deref_mut() {
            let offset = if variant != 0 { value.value.ty.variant_payload_offset() }
                else { value.value.ty.aggregate_part(index).0 };
            OwnershipChild { model: std::ptr::from_mut(child).cast(), offset }
        } else {
            OwnershipChild { model: std::ptr::null_mut(), offset: 0 }
        }
    }
    let context = Context { ty, guards };
    unsafe { restrict_ownership(std::ptr::from_mut(model).cast(), offset, std::ptr::from_ref(&context).cast(),
        OwnershipHost { inspect, restrict_resource, child }) };
}

impl Builder<'_> {
    pub(super) fn forget_output_initialization(&mut self, place: &Place, span: Span) -> Result<()> {
        let changed=self.positions(place);self.forget_output_positions(&changed,span)
    }
    pub(super) fn forget_output_positions(&mut self, changed: &[Position], span: Span) -> Result<()> {
        ownership::forget_output_positions(self, changed, span)
    }
    pub(super) async fn prepare_data_output(
        &mut self,
        data: &mut application::Data,
        span: Span,
    ) -> Result<()> {
        fn materialize(value:&Position,scope:&mut impl FnMut()->Position)->Option<Position>{
            match value {
                Position::Initialized=>Some(scope()),
                Position::Conditional(_,a,b)|Position::Both(a,b)=>{
                    let left=materialize(a,scope);let right=materialize(b,scope);
                    if left.is_none()&&right.is_none(){return None;}
                    let left=left.unwrap_or_else(||a.as_ref().clone());let right=right.unwrap_or_else(||b.as_ref().clone());
                    Some(match value{Position::Conditional(when,..)=>Position::selected(when.as_ref().clone(),left,right),_=>Position::both(left,right)})
                },
                Position::Indexed(choices,index)=>{
                    let changed=choices.iter().map(|value|materialize(value,scope)).collect::<Vec<_>>();
                    if changed.iter().all(Option::is_none){return None;}
                    Some(Position::Indexed(choices.iter().zip(changed).map(|(old,new)|new.unwrap_or_else(||old.clone())).collect(),*index))
                },
                _=>None,
            }
        }
        let old=data.initialization.clone().unwrap_or(Position::Initialized);
        let mut created=None;
        let initialization=materialize(&old,&mut||created.get_or_insert_with(||Position::Parameter(self.application_output_scope(),0)).clone());
        let Some(initialization)=initialization else{return Ok(());};
        let scope=created.unwrap();
        let mut found = false;
        if let Some(place) = &data.place {
            let root = place.owned_positions().unwrap()[0].clone();
            for (_, _, model) in self.owned_place_candidates(place) {
                if let Returned::Dataset(mut candidate) = model {
                    let actual = candidate.place.as_ref().unwrap().clone();
                    let selected = Presence::selected(&root, &actual.owned_positions().unwrap()[0]);
                    let old = candidate
                        .initialization
                        .clone()
                        .unwrap_or(Position::Initialized);
                    let scoped=materialize(&old,&mut||scope.clone()).unwrap_or_else(||old.clone());
                    candidate.initialization =
                        Some(Position::selected(selected, scoped, old));
                    unsafe { self.world.call(self.assign_owned_place(&actual, Returned::Dataset(candidate))).await }?;
                    found = true;
                }
            }
        } else {
            for binding in self.env.values_mut() {
                view::visit_data_mut(binding, |owner| {
                    if owner.root.identity() == data.root.identity() {
                        let old = owner.initialization.clone().unwrap_or(Position::Initialized);
                        owner.initialization = Some(materialize(&old, &mut || scope.clone()).unwrap_or(old));
                        found = true;
                    }
                });
            }
        }
        if !found {
            return self.fail(span, "B229", "条件dataset输出没有可交接的原初始化所有者");
        }
        self.initialized.extend(data.ty.components.iter().map(|(_,word)|scope.application_word(None,*word)));
        data.initialization = Some(initialization);
        Ok(())
    }
    pub(super) fn forget_data_output(&mut self,data:&application::DataReference,span:Span)->Result<()> {
        let scope=data.initialization.as_ref().unwrap();
        let changed=data.words().into_iter().map(|word|scope.application_word(None,word)).collect::<Vec<_>>();
        self.forget_output_positions(&changed,span)
    }
    pub(super) fn initialize_data_output(&mut self, data: &application::DataReference, guards: &[Presence]) {
        if let Some(scope) = &data.initialization {
            for (offset, when) in data.words().into_iter().zip(guards) {
                self.initialized.insert(Position::selected(
                    when.clone(),
                    scope.application_word(None, offset),
                    Position::Initialized,
                ));
            }
        }
    }
    pub(super) fn initialize_output(&mut self, place: &Place, guards: &[Presence]) {
        self.initialize_output_positions(self.positions(place),guards);
    }

    pub(super) fn initialize_output_positions(&mut self, positions:Vec<Position>, guards:&[Presence]) {
        for (position, when) in positions.into_iter().zip(guards) {
            if self.owned_possible(when) {
                self.initialized.insert(Position::selected(
                    when.clone(),
                    position,
                    Position::Initialized,
                ));
            }
        }
    }


}

// Physical construction for the original public contract wire.
crate::codec::contracts::codec!(TaskGuard);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        target: Slot,
        ty: Slot,
        clauses: Slot,
        result: Slot,
        model: Slot,
        arguments: Slot,
        returned: Slot,
        inputs: Slot,
    }
    #[repr(C)]
    struct Writer {
        target: WriteCallback,
        ty: WriteCallback,
        clauses: WriteCallback,
        result: WriteCallback,
        model: WriteCallback,
        arguments: WriteCallback,
        returned: WriteCallback,
        inputs: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        target: ReadCallback,
        ty: ReadCallback,
        clauses: ReadCallback,
        result: ReadCallback,
        model: ReadCallback,
        arguments: ReadCallback,
        returned: ReadCallback,
        inputs: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_task_guard"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "bootstrap.contract_codec::contract_read_task_guard"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for TaskGuard {
        fn empty() -> Self {
            Self {
                target: <view::Borrow as Native>::empty(),
                ty: <Ty as Native>::empty(),
                clauses: <Vec<(Vec<usize>, crate::ast::OutputCondition)> as Native>::empty(),
                result: <Ty as Native>::empty(),
                model: <Option<Returned> as Native>::empty(),
                arguments: <BTreeMap<ValueIdentity, bounds::Proof> as Native>::empty(),
                returned: <Vec<Reg> as Native>::empty(),
                inputs: <TaskSnapshots as Native>::empty(),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        target: contracts::address(&self.target).cast_mut(),
                        ty: contracts::address(&self.ty).cast_mut(),
                        clauses: contracts::address(&self.clauses).cast_mut(),
                        result: contracts::address(&self.result).cast_mut(),
                        model: contracts::address(&self.model).cast_mut(),
                        arguments: contracts::address(&self.arguments).cast_mut(),
                        returned: contracts::address(&self.returned).cast_mut(),
                        inputs: contracts::address(&self.inputs).cast_mut(),
                    },
                    Writer {
                        target: contracts::write_value::<view::Borrow>,
                        ty: contracts::write_value::<Ty>,
                        clauses: contracts::write_value::<
                            Vec<(Vec<usize>, crate::ast::OutputCondition)>,
                        >,
                        result: contracts::write_value::<Ty>,
                        model: contracts::write_value::<Option<Returned>>,
                        arguments: contracts::write_value::<BTreeMap<ValueIdentity, bounds::Proof>>,
                        returned: contracts::write_value::<Vec<Reg>>,
                        inputs: contracts::write_value::<
                            TaskSnapshots,
                        >,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let status = unsafe {
                read(
                    context,
                    Fields {
                        target: contracts::slot(&mut output.target),
                        ty: contracts::slot(&mut output.ty),
                        clauses: contracts::slot(&mut output.clauses),
                        result: contracts::slot(&mut output.result),
                        model: contracts::slot(&mut output.model),
                        arguments: contracts::slot(&mut output.arguments),
                        returned: contracts::slot(&mut output.returned),
                        inputs: contracts::slot(&mut output.inputs),
                    },
                    Reader {
                        target: contracts::read_value::<view::Borrow>,
                        ty: contracts::read_value::<Ty>,
                        clauses: contracts::read_value::<
                            Vec<(Vec<usize>, crate::ast::OutputCondition)>,
                        >,
                        result: contracts::read_value::<Ty>,
                        model: contracts::read_value::<Option<Returned>>,
                        arguments: contracts::read_value::<BTreeMap<ValueIdentity, bounds::Proof>>,
                        returned: contracts::read_value::<Vec<Reg>>,
                        inputs: contracts::read_value::<
                            TaskSnapshots,
                        >,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            ReadStatus::Success
        }
    }
};

#[repr(C)]
#[derive(Default)]
struct OutputCursor { phase:u32, index:u64 }

type OutputApply<K,F> = unsafe extern "C" fn(*mut std::ffi::c_void,K,u64,*mut F)->u32;

fn advance_output<K,N,F,A>(
    advance: unsafe extern "C" fn(*mut OutputCursor,*mut F,*mut std::ffi::c_void,OutputApply<K,F>)->N,
    cursor:&mut OutputCursor,
    facts:&mut F,
    action:A,
)->Result<N>
where A:FnMut(K,usize,&mut F)->Result<()> {
    unsafe extern "C" fn apply<K,F,A:FnMut(K,usize,&mut F)->Result<()>>(
        context:*mut std::ffi::c_void,op:K,index:u64,facts:*mut F,
    )->u32 {
        let (action,result)=unsafe{&mut *context.cast::<(A,Result<()>)>()};
        *result=action(op,index as usize,unsafe{&mut *facts});
        u32::from(result.is_ok())
    }
    let mut context=(action,Ok(()));
    let need=unsafe{advance(cursor,facts,std::ptr::from_mut(&mut context).cast(),apply::<K,F,A>)};
    context.1.map(|()|need)
}

#[repr(C)]
#[derive(Default)]
struct WrittenFacts {kind:u32,initialized:u32,deferred:u32,available:u32,variants:u32,fields:u64}
#[repr(u32)]
enum WrittenOp {Binding,Resolve,Prepare,Available,Place,Initialized,Defer,Register,Plain}
#[repr(u32)]
enum WrittenNeed {BadInit,BadAvailable,Load,ReturnedInitialized,Complete}

#[repr(C)]
#[derive(Default)]
struct ConditionalFacts {kind:u32,possible:u32,initialized:u32,deferred:u32,guards:u64,fields:u64}
#[repr(u32)]
enum ConditionalOp {Binding,Place,Path,Guard,Snapshot,Prepare,Selected,Initialized,Defer,RestoreInitialization,RestorePath,Model,Register,Plain,Rebind}
#[repr(u32)]
enum ConditionalNeed {BadInit,Resources,Complete}

#[repr(C)]
#[derive(Default)]
struct DataFacts {resources:u32,nonzero:u32,possible:u32,initialized:u32,deferred:u32,fields:u64,guards:u64}
#[repr(u32)]
enum DataOp {Path,FieldPath,Initialized,Defer,Restore}
#[repr(u32)]
enum DataNeed {BadInit,Elements,Resources,Complete}

#[repr(C)]
#[derive(Default)]
struct ResourceFacts {kind:u32,cleanup:u32,possible:u32,available:u32,may_own:u32,present:u32,moved:u32,children:u64}
#[repr(u32)]
enum ResourceOp {Inspect,Guard,TruePath,ResolveData,AvailableData,FalsePath,MayOwnData,AvailableValue,MayOwnValue,Child,MarkAbsent}
#[repr(u32)]
enum ResourceNeed {RequireData,BadData,BadDataAbsent,BadValue,BadValueAbsent,Recurse,Complete}

unsafe extern "C" {
    #[link_name="bootstrap.written_output::written_advance"]
    fn written_advance(cursor:*mut OutputCursor,facts:*mut WrittenFacts,context:*mut std::ffi::c_void,apply:OutputApply<WrittenOp,WrittenFacts>)->WrittenNeed;
    #[link_name="bootstrap.written_output::conditional_advance"]
    fn conditional_advance(cursor:*mut OutputCursor,facts:*mut ConditionalFacts,context:*mut std::ffi::c_void,apply:OutputApply<ConditionalOp,ConditionalFacts>)->ConditionalNeed;
    #[link_name="bootstrap.written_output::data_advance"]
    fn data_advance(cursor:*mut OutputCursor,facts:*mut DataFacts,context:*mut std::ffi::c_void,apply:OutputApply<DataOp,DataFacts>)->DataNeed;
    #[link_name="bootstrap.written_output::resource_advance"]
    fn resource_advance(cursor:*mut OutputCursor,facts:*mut ResourceFacts,context:*mut std::ffi::c_void,apply:OutputApply<ResourceOp,ResourceFacts>)->ResourceNeed;
}

fn written_place<'a>(binding:&'a Option<Binding>,place:&'a Option<Place>)->&'a Place{
 match binding{Some(Binding::Owned(owner))=>&owner.place,_=>place.as_ref().unwrap()}
}
fn binding_kind(binding:&Binding)->u32{match binding{Binding::Owned(_)=>1,Binding::OwnedValue(_)=>2,_=>unsafe{std::hint::unreachable_unchecked()}}}

impl Builder<'_> {
 pub(in crate::check) async fn written_model(&mut self,name:&str,span:Span)->Result<Returned>{
  let world=self.world;let mut cursor=OutputCursor::default();let mut facts=WrittenFacts::default();
  let mut binding=None;let mut model=None;let mut place=None;let mut registers=Vec::new();
  loop {
   let request=advance_output(written_advance,&mut cursor,&mut facts,|operation,index,facts| {
     match operation {
      WrittenOp::Binding=>{let value=self.env.get(name).cloned().unwrap();facts.kind=binding_kind(&value);binding=Some(value);}
      WrittenOp::Resolve=>{
     let Binding::OwnedValue(value)=binding.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};
     model=Some(Returned::OwnedValue(value));self.resolve_owned_model(model.as_mut().unwrap(),None);
    }
      WrittenOp::Prepare=>self.prepare_owned_read(model.as_ref().unwrap()),
      WrittenOp::Available=>{let Returned::OwnedValue(value)=model.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};facts.available=u32::from(value.all_available());}
      WrittenOp::Place=>{
     if let Some(Returned::OwnedValue(value))=&model{place=Some(value.place().unwrap());facts.variants=u32::from(value.value.ty.has_variants());}
     facts.fields=written_place(&binding,&place).ty().components.len()as u64;
    }
      WrittenOp::Initialized=>facts.initialized=u32::from(self.is_initialized(written_place(&binding,&place))),
      WrittenOp::Defer=>facts.deferred=u32::from(self.defer_initialization(written_place(&binding,&place),"B229",span)?),
      WrittenOp::Register=>registers.push(self.reg(written_place(&binding,&place).ty().components[index].0)),
      WrittenOp::Plain=>{
     let Binding::Owned(owner)=binding.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};
     model=Some(Returned::value(Value{ty:owner.place.ty().clone(),regs:std::mem::take(&mut registers),proof:owner.proof,uniform:owner.uniform,literal:false,constant:None}));
    }
     }
     Ok(())
   })?;
   match request {
    WrittenNeed::BadInit=>return self.fail(span,"B229",format!("返回前没有完整初始化独占参数 {name}")),
    WrittenNeed::BadAvailable=>return self.fail(span,"B229",format!("返回前没有归还独占参数 {name} 的全部活动拥有资源")),
    WrittenNeed::Load=>{let Returned::OwnedValue(value)=model.as_mut().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};unsafe{world.call(self.load_owned_value(value,span)).await}?;}
    WrittenNeed::ReturnedInitialized=>unsafe{world.call(self.require_returned_initialized(model.as_mut().unwrap(),span)).await}?,
    WrittenNeed::Complete=>return Ok(model.take().unwrap()),
   }
  }
 }
 pub(in crate::check) async fn conditional_written_model(&mut self,name:&str,guards:&[Presence],span:Span)->Result<Returned>{
  let world=self.world;let mut cursor=OutputCursor::default();let mut facts=ConditionalFacts{guards:guards.len()as u64,..ConditionalFacts::default()};
  let mut binding=None;let mut place:Option<Place>=None;let mut path=None;let mut initialized=None;let mut selected=None;let mut model=None;let mut registers=Vec::new();
  loop {
   let request=advance_output(conditional_advance,&mut cursor,&mut facts,|operation,index,facts| {
     match operation {
      ConditionalOp::Binding=>{let value=self.env[name].clone();facts.kind=binding_kind(&value);binding=Some(value);}
      ConditionalOp::Place=>{place=binding.as_ref().unwrap().stored_place();facts.fields=place.as_ref().unwrap().ty().components.len()as u64;}
      ConditionalOp::Path=>{path=Some(self.path.clone());}
      ConditionalOp::Guard=>{self.path=guards[index].condition().assume(path.as_ref().unwrap(),true);facts.possible=u32::from(self.path.possible());}
      ConditionalOp::Snapshot=>{initialized=Some(self.initialized.clone());}
      ConditionalOp::Prepare=>{
     let Binding::OwnedValue(value)=binding.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};
     self.prepare_selected_owned_read(value);
    }
      ConditionalOp::Selected=>{let place=place.as_ref().unwrap();selected=Some(place.clone().project(Ty::scalar(place.ty().components[index].0),&[index]));}
      ConditionalOp::Initialized=>facts.initialized=u32::from(self.is_initialized(selected.as_ref().unwrap())),
      ConditionalOp::Defer=>facts.deferred=u32::from(self.defer_initialization(selected.as_ref().unwrap(),"B229",span)?),
      ConditionalOp::RestoreInitialization=>{self.initialized=initialized.take().unwrap();}
      ConditionalOp::RestorePath=>{self.path=path.as_ref().unwrap().clone();}
      ConditionalOp::Model=>{
     let Binding::OwnedValue(value)=binding.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};
     model=Some(Returned::OwnedValue(value));
    }
      ConditionalOp::Register=>registers.push(self.reg(place.as_ref().unwrap().ty().components[index].0)),
      ConditionalOp::Plain=>{
     let Binding::Owned(owner)=binding.take().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};
     model=Some(Returned::value(Value{ty:place.as_ref().unwrap().ty().clone(),regs:std::mem::take(&mut registers),proof:owner.proof,uniform:owner.uniform,literal:false,constant:None}));
    }
      ConditionalOp::Rebind=>native_function::rebind_model(model.as_mut().unwrap(),std::mem::take(&mut registers)),
     }
     Ok(())
   })?;
   match request {
    ConditionalNeed::BadInit=>return self.fail(span,"B229",format!("返回分支没有满足 {name} 的条件输出初始化合同")),
    ConditionalNeed::Resources=>unsafe{world.call(Self::check_output_resources(self,model.as_mut().unwrap(),place.as_ref().unwrap().ty(),0,guards,path.as_ref().unwrap(),span)).await}?,
    ConditionalNeed::Complete=>return Ok(model.take().unwrap()),
   }
  }
 }
 pub(in crate::check) async fn check_data_output(&mut self,data:&application::Data,guards:&[Presence],span:Span)->Result<()>{
  let world=self.world;let mut cursor=OutputCursor::default();
  let mut facts=DataFacts{resources:u32::from(data.ty.owns_resources()),nonzero:u32::from(data.length.maximum()!=0),fields:data.ty.components.len()as u64,guards:guards.len()as u64,..DataFacts::default()};
  let mut path=None;let mut model=None;
  loop {
   let request=advance_output(data_advance,&mut cursor,&mut facts,|operation,index,facts| {
     match operation {
      DataOp::Path=>{path=Some(self.path.clone());}
      DataOp::FieldPath=>{self.path=guards[index].condition().assume(path.as_ref().unwrap(),true);facts.possible=u32::from(self.path.possible());}
      DataOp::Initialized=>facts.initialized=u32::from(self.application_field_initialized(data,data.ty.components[index].1)),
      DataOp::Defer=>facts.deferred=u32::from(self.defer_dataset_output(data,vec![data.initialization.as_ref().unwrap().application_word(None,data.ty.components[index].1)],span)?),
      DataOp::Restore=>{self.path=path.take().unwrap();}
     }
     Ok(())
   })?;
   match request {
    DataNeed::BadInit=>return self.fail(span,"B229","返回分支没有满足dataset字段的条件初始化合同"),
    DataNeed::Elements=>{
     self.path=path.as_ref().unwrap().clone();model=Some(unsafe{world.call(self.element_model(&data.ty,&data.elements,(&data.residency,&[]),span)).await}?);
    }
    DataNeed::Resources=>unsafe{world.call(Self::check_output_resources(self,model.as_deref_mut().unwrap(),&data.ty,0,guards,path.as_ref().unwrap(),span)).await}?,
    DataNeed::Complete=>return Ok(()),
   }
  }
 }
 async fn check_output_resources(builder:&mut Builder<'_>,model:&mut Returned,root:&Ty,offset:u32,guards:&[Presence],path:&bounds::Clause,span:Span)->Result<()>{
  let world=builder.world;let mut cursor=OutputCursor::default();let mut facts=ResourceFacts::default();
  let mut when:Option<Presence>=None;let mut selected=None;
  loop {
   let request=advance_output(resource_advance,&mut cursor,&mut facts,|operation,index,facts| {
     match operation {
      ResourceOp::Inspect=>{
     facts.kind=model.kind();
     if let Returned::Dataset(data)=model{facts.moved=u32::from(data.ownership==Ownership::Moved);}
     if let Returned::OwnedValue(value)=model{facts.cleanup=u32::from(value.value.ty.cleanup.is_some());facts.children=value.payloads.len()as u64;}
    }
      ResourceOp::Guard=>{when=Some(resource_guard(root,offset,guards));}
      ResourceOp::TruePath=>{builder.path=when.as_ref().unwrap().condition().assume(path,true);facts.possible=u32::from(builder.path.possible());}
      ResourceOp::ResolveData=>{selected=Some(model.clone());builder.resolve_owned_model(selected.as_mut().unwrap(),None);}
      ResourceOp::AvailableData=>{let Returned::Dataset(data)=selected.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};facts.available=u32::from(data.ownership.available());}
      ResourceOp::FalsePath=>{builder.path=when.as_ref().unwrap().condition().assume(path,false);facts.possible=u32::from(builder.path.possible());}
      ResourceOp::MayOwnData=>{let Returned::Dataset(data)=model else{unsafe{std::hint::unreachable_unchecked()}};facts.may_own=u32::from(builder.resolve_ownership(&data.ownership,None).may_own());}
      ResourceOp::AvailableValue=>{let Returned::OwnedValue(value)=model else{unsafe{std::hint::unreachable_unchecked()}};facts.available=u32::from(builder.resolve_ownership(&value.ownership,None).available());}
      ResourceOp::MayOwnValue=>{let Returned::OwnedValue(value)=model else{unsafe{std::hint::unreachable_unchecked()}};facts.may_own=u32::from(builder.resolve_ownership(&value.ownership,None).may_own());}
      ResourceOp::Child=>{
     let Returned::OwnedValue(value)=model else{unsafe{std::hint::unreachable_unchecked()}};
     facts.present=u32::from(value.payloads[index].is_some());
    }
      ResourceOp::MarkAbsent=>{let Returned::Dataset(data)=model else{unsafe{std::hint::unreachable_unchecked()}};data.residency=residency::Residency::Absent;}
     }
     Ok(())
   })?;
   match request {
    ResourceNeed::RequireData=>{
     let Returned::Dataset(data)=selected.as_ref().unwrap()else{unsafe{std::hint::unreachable_unchecked()}};
     unsafe{world.call(builder.require_application_initialized(data,span)).await}?;selected=None;
    }
    ResourceNeed::BadData=>return builder.fail(span,"B229","条件输出分支没有实际拥有所声明的资源"),
    ResourceNeed::BadDataAbsent=>return builder.fail(span,"B229","未交付分支仍拥有输出资源；按实际返回关系交付，或由原所有者释放"),
    ResourceNeed::BadValue=>return builder.fail(span,"B229","条件输出分支没有实际构造用户拥有值"),
    ResourceNeed::BadValueAbsent=>return builder.fail(span,"B229","未交付分支仍拥有用户资源；按实际返回关系交付或由原所有者释放"),
    ResourceNeed::Recurse=>{
     let Returned::OwnedValue(value)=model else{unsafe{std::hint::unreachable_unchecked()}};
     let at=if value.value.ty.has_variants(){value.value.ty.variant_payload_offset()}else{value.value.ty.aggregate_part(cursor.index as usize).0};
     unsafe{world.call(Self::check_output_resources(builder,value.payloads[cursor.index as usize].as_deref_mut().unwrap(),root,offset+at,guards,path,span)).await}?;
    }
    ResourceNeed::Complete=>return Ok(()),
   }
  }
 }
}

