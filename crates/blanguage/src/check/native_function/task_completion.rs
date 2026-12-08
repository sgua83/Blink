//! B resumes task completion on the original World stack.
use super::*;
use super::task_parameters::TaskOutput;
use std::{ffi::c_void, ptr};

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
    builder: *mut c_void,
    output: *mut InstKind,
    completed: *mut Vec<Inst>,
    owner: *mut Vec<Inst>,
    empty: *mut Vec<Inst>,
    bytes: usize,
    take: unsafe extern "C" fn(*mut c_void, *mut c_void),
    swap: unsafe extern "C" fn(*mut c_void, *mut Vec<Inst>) -> usize,
    register: unsafe extern "C" fn(*mut c_void, Scalar) -> Reg,
    emit: unsafe extern "C" fn(*mut c_void, *mut InstKind),
}

#[repr(u32)]
enum Need { Value, Dataset, Complete }

#[repr(C)]
struct Release { ty: *const Ty, offset: u32, need: Need }

unsafe extern "C" {
    #[link_name = "bootstrap.task_completion::resume_release"]
    fn resume_release(cursor: &mut Cursor, completion: Completion, context: *mut c_void, host: Host, code: Code) -> Release;
}

struct CompletionCode<'b, 'w> {
    builder: &'b mut Builder<'w>,
    packets: [[Reg; 2]; 2],
    zero: Reg,
    guards: Vec<owned_presence::Presence>,
}

unsafe extern "C" fn swap_group(builder: *mut c_void, block: *mut Vec<Inst>) -> usize {
    unsafe { application::swap_drop_code(builder, block) };
    unsafe { (*block).len() }
}

unsafe extern "C" fn emit(builder: *mut c_void, output: *mut InstKind) {
    unsafe { (&mut *builder.cast::<Builder<'_>>()).emit(output.read()) };
}

unsafe extern "C" fn load_word(context: *mut c_void, packet: u32, scalar: Scalar, word: u32) -> Reg {
    let code = unsafe { &mut *context.cast::<CompletionCode<'_, '_>>() };
    let dst = code.builder.reg(scalar);
    let source = IndexedSource::Pointer {
        address: code.packets[packet as usize], index: code.zero, stride: 1, aliases: Vec::new(),
    };
    code.builder.emit(InstKind::LoadIndexed { dst, source, offset: code.zero, word });
    dst
}

unsafe extern "C" fn initialize_guards(context: *mut c_void, count: usize) {
    let code = unsafe { &mut *context.cast::<CompletionCode<'_, '_>>() };
    code.guards = vec![owned_presence::Presence::All; count];
}

unsafe extern "C" fn guard(context: *mut c_void, component: usize, reg: Reg) {
    let code = unsafe { &mut *context.cast::<CompletionCode<'_, '_>>() };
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
                    builder: ptr::from_mut(&mut *code.builder).cast(),
                    output: output.as_mut_ptr(), completed: &raw mut groups[0], owner: &raw mut groups[1],
                    empty: &raw mut empty, bytes: std::mem::size_of::<Vec<Inst>>(),
                    take: ir::dataflow::take_block, swap: swap_group,
                    register: application::drop_register, emit,
                };
                let next = unsafe { resume_release(&mut cursor, completion, (&raw mut code).cast(), HOST, ir) };
                let world = code.builder.world;
                match next.need {
                    Need::Value => unsafe {
                        let [low, high, ..] = cursor.words;
                        world.call(code.builder.drop_task_completion_value(
                            &*next.ty, [low, high], next.offset, span,
                        )).await
                    }?,
                    Need::Dataset => unsafe {
                        world.call(code.builder.drop_task_completion_dataset(
                            &*next.ty, &cursor.words, &code.guards, span,
                        )).await
                    }?,
                    Need::Complete => return Ok(()),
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
struct ReturnHost {
    ranges: unsafe extern "C" fn(*const c_void, usize) -> SourceRanges,
    active: unsafe extern "C" fn(*const c_void, usize) -> u32,
    compare: unsafe extern "C" fn(*mut c_void, Comparison, u64) -> Reg,
    combine: unsafe extern "C" fn(*mut c_void, u32, Reg, Reg) -> Reg,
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
    struct Selection<'a, 'b> {
        builder: &'a mut Builder<'b>,
        origin: Reg,
        alternatives: &'a [(view::Borrow, bounds::ScalarRanges)],
        candidate: view::Borrow,
        selected: view::Borrow,
    }
    unsafe extern "C" fn ranges(context: *const c_void, index: usize) -> SourceRanges {
        let state = unsafe { &*context.cast::<Selection<'_, '_>>() };
        let values = state.alternatives[index].1.records();
        SourceRanges { records: values.as_ptr(), count: values.len() }
    }
    unsafe extern "C" fn active(context: *const c_void, index: usize) -> u32 {
        let state = unsafe { &*context.cast::<Selection<'_, '_>>() };
        u32::from(state.alternatives[index].0.active())
    }
    unsafe extern "C" fn compare(context: *mut c_void, op: Comparison, value: u64) -> Reg {
        let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
        let b = state.builder.constant(Scalar::U32, value).regs[0];
        let dst = state.builder.reg(Scalar::Bool);
        state.builder.emit(InstKind::Binary { dst, op: BinaryOp::Compare(op), a: state.origin, b });
        dst
    }
    unsafe extern "C" fn combine(context: *mut c_void, either: u32, a: Reg, b: Reg) -> Reg {
        let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
        let dst = state.builder.reg(Scalar::Bool);
        let op = if either != 0 { BinaryOp::Or } else { BinaryOp::And };
        state.builder.emit(InstKind::Binary { dst, op, a, b });
        dst
    }
    unsafe extern "C" fn begin(context: *mut c_void, index: usize) {
        let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
        state.candidate = state.alternatives[index].0.clone();
    }
    unsafe extern "C" fn restrict(context: *mut c_void, control: Reg, present: u32) {
        let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
        state.candidate = std::mem::take(&mut state.candidate).restricted_by(&bounds::Clause::task_control(control, present != 0));
    }
    unsafe extern "C" fn publish(context: *mut c_void) {
        let state = unsafe { &mut *context.cast::<Selection<'_, '_>>() };
        let candidate = std::mem::take(&mut state.candidate);
        state.selected.merge_paths(std::borrow::Cow::Owned(candidate), None, None, &mut None);
    }
    let mut state = Selection { builder, origin, alternatives: &alternatives,
        candidate: view::Borrow::default(), selected: view::Borrow::default() };
    let host = ReturnHost { ranges, active, compare, combine, begin, restrict, publish };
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
