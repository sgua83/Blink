//! 返回点检查自己的输出与值；退出后只合流真实可继续路径，函数域不结束并行实例。
use super::*;
mod body;
mod recursive;

#[derive(Clone)]
pub(super) enum Returned {
    Unit,
    // 跨阶段结果移动唯一载荷；普通表达式仍直接使用 Value。
    Value(Box<Value>),
    Dataset(application::Data),
    OwnedValue(owned_values::OwnedValue),
}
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
        if data.access!=Access::Write||self.scope.execution()!=crate::execution::Requirement::Invocation {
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
    #[link_name = "bootstrap.return_exit::write_exit_slots"]
    fn write_exit_slots(context: *mut c_void, slots: usize, registers: usize,
        store: unsafe extern "C" fn(*mut c_void, usize));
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
        if self.scope.execution() == crate::execution::Requirement::Invocation {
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
        let context = self.return_context.as_mut().unwrap();
        if context.scoped {
            struct Slots<'a> { code: &'a mut Vec<Inst>, slots: &'a [usize], value: &'a Option<Returned>,
                source: &'a Option<Arc<crate::ir::SourceSite>> }
            unsafe extern "C" fn store(context: *mut c_void, at: usize) {
                let slots = unsafe { &mut *context.cast::<Slots<'_>>() };
                let register = slots.value.as_ref().unwrap().register(at);
                slots.code.push(Inst { source_site: slots.source.clone(), ..Inst::new(InstKind::StoreLocal(slots.slots[at], register)) });
            }
            let mut slots = Slots { code: &mut self.code, slots: &context.slots, value: &value, source: &self.source_site };
            unsafe { write_exit_slots(ptr::from_mut(&mut slots).cast(), context.slots.len(),
                value.as_ref().map_or(0, Returned::register_count), store) };
            self.code.push(Inst { source_site: self.source_site.clone(), ..Inst::new(InstKind::Exit) });
        }
        context.exits.push(ReturnExit { path: self.path.clone(), value, borrowed, initialized });
        self.flow = Flow::RETURN;
        Ok(())
    }
}

// Physical construction for the original public contract wire.
crate::codec::contracts::codec!(Returned);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Reader {
        unit: ReadCallback,
        value: ReadCallback,
        dataset: ReadCallback,
        owned_value: ReadCallback,
    }
    unsafe extern "C" fn build_unit(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<Returned>() = Returned::Unit;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_value(context: Slot, destination: Slot) -> ReadStatus {
        let mut value = <Box<Value> as Native>::empty();
        #[repr(C)]
        struct Fields {
            value: Slot,
        }
        #[repr(C)]
        struct Host {
            value: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_returned_value"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    value: contracts::slot(&mut value),
                },
                Host {
                    value: contracts::read_value::<Box<Value>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<Returned>() = Returned::Value(value);
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_dataset(context: Slot, destination: Slot) -> ReadStatus {
        let mut data = <Box<application::DataPayload> as Native>::empty();
        #[repr(C)]
        struct Fields {
            data: Slot,
        }
        #[repr(C)]
        struct Host {
            data: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_returned_dataset"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    data: contracts::slot(&mut data),
                },
                Host {
                    data: contracts::read_value::<Box<application::DataPayload>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<Returned>() = Returned::Dataset(data);
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_owned_value(context: Slot, destination: Slot) -> ReadStatus {
        let mut value = <Box<owned_values::OwnedValuePayload> as Native>::empty();
        #[repr(C)]
        struct Fields {
            value: Slot,
        }
        #[repr(C)]
        struct Host {
            value: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_returned_owned_value"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    value: contracts::slot(&mut value),
                },
                Host {
                    value: contracts::read_value::<Box<owned_values::OwnedValuePayload>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<Returned>() = Returned::OwnedValue(value);
        }
        ReadStatus::Success
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_read_returned"]
        fn read(
            input: contracts::Bytes,
            position: *mut usize,
            context: Slot,
            output: Slot,
            host: Reader,
        ) -> ReadStatus;
    }
    impl Native for Returned {
        fn empty() -> Self {
            Self::Unit
        }
        unsafe fn write(&self, destination: Slot) {
            match self {
                Self::Unit => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_returned_unit"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Value(value) => {
                    #[repr(C)]
                    struct Fields {
                        value: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        value: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_returned_value"]
                        fn write(
                            output: Slot,
                            fields: Fields,
                            host: Host,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe {
                        write(
                            destination,
                            Fields {
                                value: contracts::address(value).cast_mut(),
                            },
                            Host {
                                value: contracts::write_value::<Box<Value>>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Dataset(data) => {
                    #[repr(C)]
                    struct Fields {
                        data: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        data: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_returned_dataset"]
                        fn write(
                            output: Slot,
                            fields: Fields,
                            host: Host,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe {
                        write(
                            destination,
                            Fields {
                                data: contracts::address(data).cast_mut(),
                            },
                            Host {
                                data: contracts::write_value::<Box<application::DataPayload>>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::OwnedValue(value) => {
                    #[repr(C)]
                    struct Fields {
                        value: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        value: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_returned_owned_value"]
                        fn write(
                            output: Slot,
                            fields: Fields,
                            host: Host,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe {
                        write(
                            destination,
                            Fields {
                                value: contracts::address(value).cast_mut(),
                            },
                            Host {
                                value: contracts::write_value::<Box<owned_values::OwnedValuePayload>>,
                            },
                            contracts::append,
                        )
                    }
                }
            }
        }
        unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe {
                read(
                    bytes,
                    position,
                    context,
                    contracts::slot(destination),
                    Reader {
                        unit: build_unit,
                        value: build_value,
                        dataset: build_dataset,
                        owned_value: build_owned_value,
                    },
                )
            }
        }
    }
};
