//! B emits synchronous completion control up to each actual asynchronous release.
use super::*;
use crate::check::application::TaskOutputSelection;
use std::{ffi::c_void, ptr};

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct Cursor {
    phase: u32,
    index: usize,
    owner: usize,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct Completion {
    result_owns: u32,
    positions: usize,
    datasets: usize,
}

#[repr(C)]
struct Ready { present: u32, owners: usize }

#[repr(C)]
struct Dataset { writes: u32, owners: usize }

#[allow(dead_code)] // Produced by bootstrap.task_completion.
#[repr(u32)]
enum Need { Result, Position, Owner, Dataset, Complete }

#[repr(C)]
struct Release { cursor: Cursor, need: Need }

#[repr(C)]
struct Host {
    begin_scope: unsafe extern "C" fn(*mut c_void),
    end_scope: unsafe extern "C" fn(*mut c_void, u32),
    position: unsafe extern "C" fn(*mut c_void, usize) -> Ready,
    begin_owner: unsafe extern "C" fn(*mut c_void, usize),
    end_owner: unsafe extern "C" fn(*mut c_void),
    dataset: unsafe extern "C" fn(*mut c_void, usize) -> Dataset,
    descriptor: unsafe extern "C" fn(*mut c_void, usize),
    guard: unsafe extern "C" fn(*mut c_void, usize, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_completion::next_release"]
    fn next_release(cursor: Cursor, completion: Completion, context: *mut c_void, host: Host) -> Release;
}

type Position<'a> = (u32, &'a Ty, Option<usize>);
type DatasetLoan<'a> = (u32, &'a Ty, &'a Ty, Access, Option<usize>);

struct CompletionCode<'b, 'w, 'a> {
    builder: &'b mut Builder<'w>,
    positions: &'a [Position<'a>],
    datasets: &'a [DatasetLoan<'a>],
    selection: &'a [TaskOutputSelection<'a>],
    output: [Reg; 2],
    input: [Reg; 2],
    zero: Reg,
    completed: Reg,

    address: [Reg; 2],
    ready: Option<&'a TaskOutputSelection<'a>>,
    outer: Vec<Inst>,
    owner_parent: Vec<Inst>,
    owner_condition: Reg,
    descriptor: Vec<Reg>,
    guards: Vec<owned_presence::Presence>,
}

impl CompletionCode<'_, '_, '_> {
    fn load(&mut self, address: [Reg; 2], scalar: Scalar, word: u32) -> Reg {
        let zero = self.zero;
        let dst = self.builder.reg(scalar);
        let source = IndexedSource::Pointer { address, index: zero, stride: 1, aliases: Vec::new() };
        self.builder.emit(InstKind::LoadIndexed { dst, source, offset: zero, word });
        dst
    }
}

unsafe extern "C" fn begin_scope(context: *mut c_void) {
    let code = unsafe { &mut *context.cast::<CompletionCode<'_, '_, '_>>() };
    code.outer = std::mem::take(&mut code.builder.code);
}

unsafe extern "C" fn end_scope(context: *mut c_void, skip_empty: u32) {
    let code = unsafe { &mut *context.cast::<CompletionCode<'_, '_, '_>>() };
    let yes = std::mem::replace(&mut code.builder.code, std::mem::take(&mut code.outer));
    if skip_empty == 0 || !yes.is_empty() {
        code.builder.emit(InstKind::If { condition: code.completed, yes, no: Vec::new() });
    }
}

unsafe extern "C" fn position(context: *mut c_void, index: usize) -> Ready {
    let code = unsafe { &mut *context.cast::<CompletionCode<'_, '_, '_>>() };
    let (packet, _, selected) = code.positions[index];
    code.ready = selected.map(|index| &code.selection[index]);
    code.address = std::array::from_fn(|part| code.load(code.input, Scalar::U32, packet + part as u32 * 4));
    Ready { present: u32::from(code.ready.is_some()), owners: code.ready.map_or(0, |item| item.owners.len()) }
}

unsafe extern "C" fn begin_owner(context: *mut c_void, owner: usize) {
    let code = unsafe { &mut *context.cast::<CompletionCode<'_, '_, '_>>() };
    let base = unsafe { code.ready.unwrap_unchecked() }.base;
    code.owner_condition = code.load(code.output, Scalar::Bool, base + owner as u32 * Scalar::Bool.size());
    code.owner_parent = std::mem::take(&mut code.builder.code);
}

unsafe extern "C" fn end_owner(context: *mut c_void) {
    let code = unsafe { &mut *context.cast::<CompletionCode<'_, '_, '_>>() };
    let yes = std::mem::replace(&mut code.builder.code, std::mem::take(&mut code.owner_parent));
    code.builder.emit(InstKind::If { condition: code.owner_condition, yes, no: Vec::new() });
}

unsafe extern "C" fn dataset(context: *mut c_void, index: usize) -> Dataset {
    let code = unsafe { &mut *context.cast::<CompletionCode<'_, '_, '_>>() };
    let (_, _, _, access, selected) = code.datasets[index];
    code.ready = selected.map(|index| &code.selection[index]);
    Dataset { writes: u32::from(access == Access::Write), owners: code.ready.map_or(0, |item| item.owners.len()) }
}

unsafe extern "C" fn descriptor(context: *mut c_void, index: usize) {
    let code = unsafe { &mut *context.cast::<CompletionCode<'_, '_, '_>>() };
    let (packet, layout, element, ..) = code.datasets[index];
    code.descriptor = layout.components.iter().map(|&(scalar, offset)| code.load(code.input, scalar, packet + offset)).collect();
    code.guards = vec![owned_presence::Presence::All; element.components.len()];
}

unsafe extern "C" fn guard(context: *mut c_void, index: usize, owner: usize) {
    let code = unsafe { &mut *context.cast::<CompletionCode<'_, '_, '_>>() };
    let element = code.datasets[index].2;
    let item = unsafe { code.ready.unwrap_unchecked() };
    let offset = item.owners[owner].0;
    let reg = code.load(code.output, Scalar::Bool, item.base + owner as u32 * Scalar::Bool.size());
    let component = element.components.iter().position(|&(_, at)| at == offset).unwrap();
    code.guards[component] = owned_presence::Presence::input(&Value {
        ty: Ty::scalar(Scalar::Bool), regs: vec![reg],
        proof: bounds::Proof::default().with_identity(ValueIdentity::Register(reg)),
        uniform: false, literal: false, constant: None,
    });
}

const HOST: Host = Host { begin_scope, end_scope, position, begin_owner, end_owner, dataset, descriptor, guard };

impl Builder<'_> {
    pub(in crate::check) async fn task_completion_cleanup(
        &mut self, positions: &[Position<'_>], datasets: &[DatasetLoan<'_>],
        selection: &[TaskOutputSelection<'_>], result: &Ty, span: Span,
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
                builder, positions, datasets, selection, output: [out_low, out_high], input: [in_low, in_high],
                zero, completed, address: [0; 2], ready: None, outer: Vec::new(), owner_parent: Vec::new(),
                owner_condition: 0, descriptor: Vec::new(), guards: Vec::new(),
            };
            let completion = Completion {
                result_owns: u32::from(result.owns_resources()), positions: positions.len(), datasets: datasets.len(),
            };
            let mut cursor = Cursor::default();
            loop {
                let release = unsafe { next_release(cursor, completion, ptr::from_mut(&mut code).cast(), HOST) };
                cursor = release.cursor;
                let builder = &mut *code.builder;
                match release.need {
                    Need::Result => unsafe {
                        builder.world.call(builder.drop_task_completion_value(result, code.output, 0, span)).await?;
                    }
                    Need::Position => unsafe {
                        builder.world.call(builder.drop_task_completion_value(positions[cursor.index].1, code.address, 0, span)).await?;
                    }
                    Need::Owner => {
                        let (offset, ty) = unsafe { code.ready.unwrap_unchecked() }.owners[cursor.owner];
                        unsafe { builder.world.call(builder.drop_task_completion_value(ty, code.address, offset, span)).await?; }
                    }
                    Need::Dataset => unsafe {
                        builder.world.call(builder.drop_task_completion_dataset(datasets[cursor.index].2, &code.descriptor, &code.guards, span)).await?;
                    }
                    Need::Complete => {
                        let error = builder.reg(Scalar::U64);
                        builder.emit(InstKind::LoadLocal(error, slot));
                        builder.emit(InstKind::Raise(error));
                        return Ok(());
                    }
                }
            }
        })).await }
    }
}

use crate::ir::scalar_ranges::BitRange;

#[repr(C)]
struct SourceRanges {
    records: *const BitRange,
    count: usize,
}
#[repr(C)]
struct ReturnOrigin {
    ranges: SourceRanges,
    active: u32,
}
#[repr(C)]
struct ReturnHost {
    alternative: unsafe extern "C" fn(*const c_void, usize) -> ReturnOrigin,
    compare: unsafe extern "C" fn(*mut c_void, BitRange) -> Reg,
    either: unsafe extern "C" fn(*mut c_void, Reg, Reg) -> Reg,
    begin: unsafe extern "C" fn(*mut c_void, usize),
    restrict: unsafe extern "C" fn(*mut c_void, Reg, u32),
    publish: unsafe extern "C" fn(*mut c_void),
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_sources::select_task_return_groups"]
    fn b_select_task_return_groups(count: usize, context: *mut c_void, host: ReturnHost) -> u32;
}

pub(super) fn select_task_return_groups(builder: &mut Builder<'_>, origin: Reg,
    alternatives: Vec<(view::Borrow, bounds::ScalarRanges)>) -> Option<view::Borrow> {
    struct Alternative { borrow: view::Borrow, ranges: bounds::ScalarRanges, active: bool }
    struct Selection<'a, 'b> {
        builder: &'a mut Builder<'b>,
        origin: Reg,
        alternatives: Vec<Alternative>,
        candidate: view::Borrow,
        selected: view::Borrow,
    }
    impl Selection<'_, '_> {
        fn compare(&mut self, op: Comparison, value: u64) -> Reg {
            let b = self.builder.constant(Scalar::U32, value).regs[0];
            let dst = self.builder.reg(Scalar::Bool);
            self.builder.emit(InstKind::Binary { dst, op: BinaryOp::Compare(op), a: self.origin, b });
            dst
        }
    }
    unsafe extern "C" fn alternative(context: *const c_void, index: usize) -> ReturnOrigin {
        let state = unsafe { &*context.cast::<Selection<'_, '_>>() };
        let alt = &state.alternatives[index];
        let values = alt.ranges.records();
        ReturnOrigin { ranges: SourceRanges { records: values.as_ptr(), count: values.len() },
            active: u32::from(alt.active) }
    }
    unsafe extern "C" fn compare(context: *mut c_void, range: BitRange) -> Reg {
        let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
        if range.lower == range.upper { return state.compare(Comparison::Equal, range.lower); }
        if range.lower == 0 { return state.compare(Comparison::LessEqual, range.upper); }
        if range.upper == u64::from(u32::MAX) { return state.compare(Comparison::GreaterEqual, range.lower); }
        let left = state.compare(Comparison::GreaterEqual, range.lower);
        let right = state.compare(Comparison::LessEqual, range.upper);
        let dst = state.builder.reg(Scalar::Bool);
        state.builder.emit(InstKind::Binary { dst, op: BinaryOp::And, a: left, b: right });
        dst
    }
    unsafe extern "C" fn either(context: *mut c_void, a: Reg, b: Reg) -> Reg {
        let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
        let dst = state.builder.reg(Scalar::Bool);
        state.builder.emit(InstKind::Binary { dst, op: BinaryOp::Or, a, b });
        dst
    }
    unsafe extern "C" fn begin(context: *mut c_void, index: usize) {
        let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
        state.candidate = state.alternatives[index].borrow.clone();
    }
    unsafe extern "C" fn restrict(context: *mut c_void, control: Reg, present: u32) {
        let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
        state.candidate = state.candidate.restricted(&bounds::Clause::task_control(control, present != 0));
    }
    unsafe extern "C" fn publish(context: *mut c_void) {
        let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
        state.selected.union(&state.candidate);
    }
    let alternatives = alternatives.into_iter().map(|(borrow, ranges)| {
        let active = !ranges.records().is_empty() && borrow.active();
        Alternative { borrow, ranges, active }
    }).collect::<Vec<_>>();
    let mut state = Selection { builder, origin, alternatives,
        candidate: view::Borrow::default(), selected: view::Borrow::default() };
    let host = ReturnHost { alternative, compare, either, begin, restrict, publish };
    let selected = unsafe { b_select_task_return_groups(state.alternatives.len(), ptr::from_mut(&mut state).cast(), host) };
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

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::plan_call_replays"]
    fn b_plan_call_replays(slots: *mut ReplaySlot, slot_count: usize, guards: *const ReplayGuard,
        guard_count: usize, selected: *mut usize, word: unsafe extern "C" fn(*const c_void, usize) -> ReplayWord);
}

pub(super) fn plan_call_replays<'a>(
    slots: &BTreeMap<usize,(Arc<TaskCompletionOutput>,TaskCompletionSource)>,
    guards: impl Iterator<Item=(&'a [Option<ValueIdentity>],Option<TaskCompletionSource>)>,
) -> CallReplays {
    unsafe extern "C" fn word(words: *const c_void, index: usize) -> ReplayWord {
        match unsafe { *words.cast::<Option<ValueIdentity>>().add(index) } {
            Some(ValueIdentity::TaskCompletion(input, _)) => ReplayWord { input, local: 1 },
            _ => ReplayWord { input: 0, local: 0 },
        }
    }
    let mut slots: Vec<_> = slots.iter().map(|(&input, (_, source))| ReplaySlot {
        source: Some(*source).into(), input, read: 0, covered: 0,
    }).collect();
    let guards: Vec<_> = guards.map(|(words, source)| ReplayGuard {
        source: source.into(), words: words.as_ptr().cast(), count: words.len(),
    }).collect();
    let mut selected = vec![usize::MAX; guards.len()];
    unsafe {
        b_plan_call_replays(slots.as_mut_ptr(), slots.len(), guards.as_ptr(), guards.len(), selected.as_mut_ptr(), word);
    }
    CallReplays { slots, guards: selected }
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

#[repr(C)]
struct CompletionDestinationHost {
    next: unsafe extern "C" fn(*mut c_void) -> DestinationCandidate,
    select: unsafe extern "C" fn(*mut c_void, Reg, CompletionAddress, CompletionAddress) -> CompletionAddress,
}

unsafe extern "C" {
    #[link_name = "bootstrap.task_parameters::choose_task_completion"]
    fn choose_task_completion(context: *mut c_void, host: CompletionDestinationHost) -> CompletionDestination;
}

impl Builder<'_> {
    pub(in crate::check) fn task_completion_destination(&mut self, task: Reg, result: &Ty,
        sources: &view::Borrow) -> Option<([Reg; 2], Option<Reg>)> {
        if sources.inputs.entries().any(|(_, when)| self.path.overlaps(&when))
            || sources.calls.entries().any(|(_, when)| self.path.overlaps(&when))
            || sources.reads.entries().any(|(_, when)| self.path.overlaps(&when)) {
            return None;
        }

        struct Selection<'a, 'b, I> { builder: &'a mut Builder<'b>, task: Reg, result: &'a Ty, sources: I }

        unsafe extern "C" fn next<'a, I>(context: *mut c_void) -> DestinationCandidate
        where I: Iterator<Item=(&'a view::Source, bounds::Clause)> {
            let state = unsafe { &mut *context.cast::<Selection<'_, '_, I>>() };
            let mut candidate = DestinationCandidate { source: None.into(), location: CompletionAddress::EMPTY,
                kind: DestinationCandidateKind::End };
            let Some((source, _)) = state.sources.find(|(_, when)| state.builder.path.overlaps(when)) else {
                return candidate;
            };
            candidate.kind = DestinationCandidateKind::Unavailable;
            if let Some(identity) = completion_source(source)
                && let Some([low, high]) = state.builder.task_completion(identity, state.result) {
                candidate.source = Some(identity).into();
                candidate.location = CompletionAddress { low, high };
                candidate.kind = DestinationCandidateKind::Ready;
            }
            candidate
        }

        unsafe extern "C" fn select<I>(context: *mut c_void, candidate: Reg,
            choice: CompletionAddress, default: CompletionAddress) -> CompletionAddress {
            let state = unsafe { &mut *context.cast::<Selection<'_, '_, I>>() };
            let selected = state.builder.reg(Scalar::Bool);
            state.builder.emit(InstKind::Binary { dst: selected, op: BinaryOp::Compare(Comparison::Equal),
                a: state.task, b: candidate });
            let yes = choice.words();
            let no = default.words();
            let [low, high] = std::array::from_fn(|part| {
                let dst = state.builder.reg(Scalar::U32);
                state.builder.emit(InstKind::Select { dst, condition: selected, a: yes[part], b: no[part] });
                dst
            });
            CompletionAddress { low, high }
        }

        fn select_destination<'a, I>(mut state: Selection<'_, '_, I>) -> CompletionDestination
        where I: Iterator<Item=(&'a view::Source, bounds::Clause)> {
            let host = CompletionDestinationHost { next: next::<I>, select: select::<I> };
            unsafe { choose_task_completion(ptr::from_mut(&mut state).cast(), host) }
        }

        let output = select_destination(Selection { builder: self, task, result, sources: sources.sources.entries() });
        match output.kind {
            DestinationKind::Missing => None,
            DestinationKind::Single => Some((output.location.words(), Some(output.location.low))),
            DestinationKind::Selected => Some((output.location.words(), None)),
        }
    }
}
