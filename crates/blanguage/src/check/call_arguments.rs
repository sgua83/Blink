//! Typed storage and World requests for the shared B argument preparation.
use super::*;
use returns::Returned;
use std::{borrow::Cow, collections::btree_map, ffi::c_void};

#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct Parameter {
    pub(super) access: Access,
    pub(super) form: DeclaredArgumentForm,
}
impl Parameter {
    fn read(parameters: CallParameters<'_>, index: usize) -> Self {
        Self { access: parameters.access(index), form: parameters.form(index) }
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
#[repr(u32)]
enum SourceAction { Acceleration, Tile, DatasetReference, ReturnDataset, ReturnValue, ReturnRead, MissingDataset, MissingValue }
#[derive(Clone, Copy, Default)]
#[repr(C)]
struct SourceFacts { present: u32, continuing: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.call_arguments::lower_source"]
    fn lower_source(phase: &mut SourcePhase, parameter: Parameter, facts: SourceFacts, context: *mut c_void,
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
        SourceAction::Acceleration => {
            match arg.kind() {
                ExprKind::Name(name) if let Some(Binding::Acceleration(index)) = builder.env.get(name) => {
                    Ok(Some(Argument::Acceleration(*index)))
                }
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
            unsafe { lower_source(&mut phase, parameter, facts, (&mut context as *mut SourceArgument<'_, '_>).cast(), source_action) }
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
                let expected = unsafe { world.call(parameters.expected(world, &builder.scope, index)).await }?;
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
        parameter: Parameter { access: Access::Value, form: DeclaredArgumentForm::Ordinary },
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
                builder.check_argument_aliases(|i| (self.parameters.access(i), self.parameters.form(i) == DeclaredArgumentForm::Dataset),
                    self.arguments, self.argument_span)?;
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
    #[link_name="bootstrap.signatures::concrete_call_parameter"]
    fn concrete_call_parameter(declaration:crate::syntax::wire::SignatureNode,index:u64)
        ->crate::syntax::wire::Optional<crate::syntax::wire::ParamRef>;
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
    match call_execution::parameter_error(param,&ty,kind,target){
        call_execution::ParameterError::None=>{},
        call_execution::ParameterError::Owned=>return source.fail(param.span,"B224","拥有聚合通过普通CPU函数按值交接或read／write／inout借用；其他访问与执行目标尚未实现"),
        call_execution::ParameterError::Tile=>return source.fail(param.span,"B207","tile 借用只能包含普通值，不能包含资源 view"),
        call_execution::ParameterError::Atomic=>return source.fail(param.span,"B223","原子借用参数不能包含资源 view"),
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
    pub(super) fn form(self,index:usize)->DeclaredArgumentForm{match self{
        Self::Declaration(definition)=>declared_argument_form(&definition.function.params().at(index).ty()),
        // The cfn producer has already checked its ordinary C ABI layout.
        Self::CFunction(..)=>DeclaredArgumentForm::Ordinary,
    }}
    pub(super) async fn expected(self,world:&World,caller:&LexicalScope,index:usize)->Result<Option<Cow<'a,Ty>>>{
        match self{
            Self::Declaration(definition)=>{
                let formal=unsafe{concrete_call_parameter(definition.function.signature_node(),index as u64)};
                if formal.present==0{return Ok(None);}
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
