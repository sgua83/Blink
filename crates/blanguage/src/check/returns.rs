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
    fn publish_task_return_sources(&mut self,value:&mut Value,address:[Reg;2]) {
        let index=self.constant(Scalar::U32,0).regs[0];
        for (slot,component) in value.ty.task_components().into_iter().enumerate() {
            let mut borrow=value.proof.view_borrow(component);
            let sources=std::mem::take(&mut borrow.sources);
            let active=sources.entries().filter(|(_,when)|self.path.overlaps(when)).collect::<Vec<_>>();
            let closed=!borrow.inputs.entries().any(|(_,when)|self.path.overlaps(&when))
                && !borrow.calls.entries().any(|(_,when)|self.path.overlaps(&when))
                && !borrow.reads.entries().any(|(_,when)|self.path.overlaps(&when));
            let from_inputs=active.iter().all(|(source,_)|
                matches!(source,view::Source::Parameter(ValueIdentity::Register(_),_)));
            let exit=self.reg(Scalar::U32);
            self.emit(InstKind::Constant(exit,Scalar::U32,exit as Bits));
            let mut result=exit;
            for (source,when) in sources.entries() {
                let mut origin=exit;
                if closed && active.len()>1 && self.path.overlaps(&when) {
                    let condition=if from_inputs
                        && let view::Source::Parameter(ValueIdentity::Register(input),_)=source {
                        let selected=self.reg(Scalar::Bool);
                        self.emit(InstKind::Binary {
                            dst:selected,op:BinaryOp::Compare(Comparison::Equal),a:value.regs[component],b:*input,
                        });
                        Some(selected)
                    }else{
                        self.task_source_presence(source, &active)
                            .map(|presence| self.presence_register(&presence, None))
                    };
                    if let Some(condition)=condition {
                        origin=self.reg(Scalar::U32);
                        self.emit(InstKind::Constant(origin,Scalar::U32,origin as Bits));
                        let previous=result;
                        result=self.reg(Scalar::U32);
                        self.emit(InstKind::Select{dst:result,condition,a:origin,b:previous});
                    }
                }
                let when=bounds::Clause::both(&when,&bounds::Clause::task_return_source(component,origin as u32));
                borrow.sources.insert_when(source.clone(),when);
            }
            self.emit(InstKind::StoreIndexed{
                source:IndexedSource::View{address,index,stride:ElementStride::Constant(0)},
                offset:index,word:slot as u32*Scalar::U32.size(),value:result,
            });
            value.proof.set_view_borrow(component,borrow);
        }
    }
}



use std::{ffi::c_void, mem::{ManuallyDrop, MaybeUninit, size_of}, ptr};
use crate::check::owned_presence::Presence;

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
