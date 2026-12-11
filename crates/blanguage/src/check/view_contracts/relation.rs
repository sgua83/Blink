use super::*;
use crate::codec::contracts::relation::{
    self as relation_wire, CompiledEpoch, EvaluationPlan, PlanNode, RelationLayout, RelationNode,
    RelationStore, WalkEdge, WalkSlice, Write, WriteField, release_relation_plan, walk_edge,
};
use bounds::RelationPath;
use view::{BorrowEdgeGroup, BorrowExpansion, BorrowVisibility, Edges};
use std::{borrow::Cow, ffi::c_void, mem::MaybeUninit, ptr};

type Borrowed = *const c_void;
type Slot = *mut c_void;

const VALUE_LIVE: u8 = 16;

struct EvaluationGraph(EvaluationPlan);

impl EvaluationGraph {
    fn flags(&self) -> &[u8] {
        // The evaluated plan owns these flags until the associated query finishes.
        unsafe { std::slice::from_raw_parts(self.0.schedule_flags, self.0.graph.count) }
    }

    fn values(&self) -> PlanValues<'_> {
        let plan = self.0;
        // These slices borrow the B plan only inside one read step.
        unsafe {
            PlanValues {
                nodes: std::slice::from_raw_parts(plan.graph.rows, plan.graph.count),
                flags: self.flags(),
                values: std::slice::from_raw_parts(plan.values.cast(), plan.value_count),
            }
        }
    }
}

#[derive(Clone, Copy)]
pub(super) struct PlanValues<'a> {
    nodes: &'a [PlanNode],
    flags: &'a [u8],
    values: &'a [MaybeUninit<Borrow>],
}

impl PlanValues<'_> {
    fn value(&self, id: usize) -> &Borrow {
        // A dependency has a Rust value only while its B slot is live.
        if self.flags[id] & VALUE_LIVE == 0 {
            panic!("relation dependency {id} has no live value");
        }
        unsafe { self.values[self.nodes[id].slot].assume_init_ref() }
    }

}

impl Drop for EvaluationGraph {
    fn drop(&mut self) {
        unsafe { release_relation_plan(self.0, relation_wire::release_value::<Borrow>) };
    }
}

#[derive(Clone)]
pub(in crate::check) enum Epoch {
    Input,
    Local {
        memory: usize,
        snapshots: Option<Arc<[ValueSnapshot]>>,
        captures: Arc<[ReadCapture]>,
    },
}
impl Epoch {
    fn local(memory: usize, snapshots: Option<Arc<[ValueSnapshot]>>) -> Self {
        Self::Local { memory, snapshots, captures: Arc::default() }
    }
    fn key(&self)->Option<usize>{match self{Self::Input=>None,Self::Local{memory,..}=>Some(*memory)}}
}
impl PartialEq for Epoch{fn eq(&self,b:&Self)->bool{self.key()==b.key()}}
impl Eq for Epoch{}
impl PartialOrd for Epoch{fn partial_cmp(&self,b:&Self)->Option<std::cmp::Ordering>{Some(self.cmp(b))}}
impl Ord for Epoch{fn cmp(&self,b:&Self)->std::cmp::Ordering{self.key().cmp(&b.key())}}


type Op = relation_wire::Op<address::Origin, Epoch>;
type Edge = relation_wire::Edge<address::Origin, Epoch>;
pub(crate) type Graph = relation_wire::Graph<Borrow, address::Origin, Epoch, BTreeMap<LoopInput, usize>>;

#[derive(Clone, Copy)]
#[repr(C)]
pub(in crate::check) struct ReadCapture { position: usize, value: usize }

impl ReadCapture {
    const ABSENT: Self = Self { position: usize::MAX, value: usize::MAX };
}

#[derive(Clone, Copy)]
#[repr(C)]
struct CaptureRemap { nodes: *const usize, offset: usize }

impl CaptureRemap {
    unsafe fn slot(self, id: usize) -> usize {
        if id == usize::MAX { id } else { self.offset + unsafe { *self.nodes.add(id) } - 1 }
    }
}

impl CompiledEpoch for Epoch {
    fn input() -> Self { Self::Input }
}

type WalkEdgeFn = unsafe extern "C" fn(Borrowed, usize) -> WalkEdge;

#[repr(C)]
struct ResidualWrites {
    frames: Slot,
    frame_count: usize,
}

impl Default for ResidualWrites {
    fn default() -> Self { Self { frames: ptr::null_mut(), frame_count: 0 } }
}

impl Drop for ResidualWrites {
    fn drop(&mut self) {
        unsafe { residual_writes_drop(self) };
    }
}

#[repr(C)]
struct RelationResidualHost {
    seeds: unsafe extern "C" fn(Borrowed, usize) -> Borrowed,
    edges: unsafe extern "C" fn(Borrowed, usize) -> WalkSlice,
}

#[repr(C)]
struct RelationStoreView {
    base: *const RelationStore,
    tail_seeds: Borrowed,
    tail_nodes: *const RelationNode,
    tail_count: usize,
    residual_nodes: Borrowed,
    residual_writes: *const ResidualWrites,
    host: RelationResidualHost,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct RelationSelection {
    nodes: WalkSlice,
    frames: WalkSlice,
    root: usize,
    node_indices: WalkSlice,
    frame_indices: Borrowed,
}

#[repr(C)]
struct RelationSelectOps {
    edge: WalkEdgeFn,
    copy_seed: unsafe extern "C" fn(Slot, Borrowed, Borrowed),
    copy_edge: unsafe extern "C" fn(Slot, Borrowed, usize, usize, Borrowed, CaptureRemap),
    map_when: unsafe extern "C" fn(Slot, Borrowed, Borrowed),
    remap_inputs: unsafe extern "C" fn(Slot, *const usize, usize, usize),
}

#[repr(C)]
struct RelationImportOps {
    edge: WalkEdgeFn,
    init_seed: unsafe extern "C" fn(Slot),
    fill_seed: unsafe extern "C" fn(Slot, usize, Borrowed),
    copy_edge: unsafe extern "C" fn(Slot, Borrowed, usize, usize, Borrowed, CaptureRemap),
    remap_inputs: unsafe extern "C" fn(Slot, *const usize, usize, usize),
}

#[repr(C)]
struct RelationMinimizeHost {
    edge: WalkEdgeFn,
    compare: unsafe extern "C" fn(Borrowed, u32, usize, usize, usize, usize) -> i32,
    copy_seed: unsafe extern "C" fn(Slot, Borrowed),
    copy_edge: unsafe extern "C" fn(Slot, Borrowed, usize, usize, CaptureRemap),
    remap_inputs: unsafe extern "C" fn(Slot, *const usize, usize, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.compiled_relation::relation_store_has_read_feedback"]
    fn store_has_read_feedback(store: *const RelationStore, root: usize, edge: WalkEdgeFn) -> u32;
    #[link_name = "bootstrap.compiled_relation::relation_store_reachable"]
    fn store_reachable(store: *const RelationStore, root: usize, edge: WalkEdgeFn, with_frames: u32) -> RelationSelection;
    #[link_name = "bootstrap.compiled_relation::release_reachable"]
    fn release_reachable(selection: RelationSelection);
    #[link_name = "bootstrap.compiled_relation::relation_store_prepare_plan"]
    fn store_prepare_plan(store: *const RelationStore, root: usize, seed_stride: usize, edge: WalkEdgeFn) -> EvaluationPlan;
    #[link_name = "bootstrap.compiled_relation::relation_store_select"]
    fn store_select(
        view: *const RelationStoreView, dst: *mut RelationStore, root: usize, layout: RelationLayout,
        bindings: Borrowed, inputs_ctx: Slot, transform_when: u32, copy_inputs: u32, ops: RelationSelectOps,
    ) -> usize;
    #[link_name = "bootstrap.compiled_relation::relation_store_import"]
    fn store_import(
        src: *const RelationStore, dst: *mut RelationStore, root: usize, prefix: usize,
        layout: RelationLayout, builder: Slot, entry: Borrowed, inputs_ctx: Slot, ops: RelationImportOps,
    ) -> usize;
    #[link_name = "bootstrap.compiled_relation::relation_store_prune_identity_feedback"]
    fn store_prune_identity_feedback(store: *mut RelationStore, layout: RelationLayout, drop_edge: unsafe extern "C" fn(Slot));
    #[link_name = "bootstrap.compiled_relation::relation_store_plan_project_return"]
    fn store_plan_project_return(
        store: *const RelationStore, context: Borrowed, schedule_flags: *const u8,
        edge: WalkEdgeFn, keep: unsafe extern "C" fn(Borrowed, usize) -> u32,
    ) -> ResidualPlan;
    #[link_name = "bootstrap.relation_graph::relation_store_replay_writes"]
    fn store_replay_writes(
        store: *const RelationStore, context: Slot, frame: usize,
        write: unsafe extern "C" fn(Slot, Borrowed, usize) -> u32,
    ) -> u32;
    #[link_name = "bootstrap.relation_graph::relation_residual_writes_build"]
    fn residual_writes_build(src: *const RelationStore, spans: WalkSlice) -> ResidualWrites;
    #[link_name = "bootstrap.relation_graph::relation_residual_writes_drop"]
    fn residual_writes_drop(rw: *mut ResidualWrites);
    #[link_name = "bootstrap.relation_minimize::minimize_relation"]
    fn minimize_relation(
        src: *const RelationStore, dst: *mut RelationStore, inputs_ctx: Slot,
        root: usize, layout: RelationLayout, host: RelationMinimizeHost,
    ) -> usize;
}

struct Reachable(RelationSelection);

impl Reachable {
    fn nodes(&self) -> &[usize] {
        unsafe { std::slice::from_raw_parts(self.0.nodes.data.cast(), self.0.nodes.count) }
    }
}

impl Drop for Reachable {
    fn drop(&mut self) {
        unsafe { release_reachable(self.0) };
    }
}

unsafe extern "C" fn walk_captured_edge(edges: Borrowed, index: usize) -> WalkEdge {
    let mut output = unsafe { walk_edge::<address::Origin, Epoch>(edges, index) };
    let edge = unsafe { &*edges.cast::<Edge>().add(index) };
    if let Op::Read { epoch: Epoch::Local { captures, .. }, .. } = &edge.op {
        output.captures = WalkSlice::of(captures);
    }
    output
}

unsafe extern "C" fn residual_seeds(ctx: Borrowed, id: usize) -> Borrowed {
    unsafe { &*ctx.cast::<BTreeMap<usize, ResidualNode>>() }.get(&id)
        .map_or(ptr::null(), |n| ptr::from_ref(&n.seeds).cast())
}

unsafe extern "C" fn residual_edges(ctx: Borrowed, id: usize) -> WalkSlice {
    unsafe { &*ctx.cast::<BTreeMap<usize, ResidualNode>>() }.get(&id)
        .and_then(|n| n.edges.as_deref())
        .map_or(WalkSlice { data: ptr::null(), count: usize::MAX }, WalkSlice::of)
}

const RESIDUAL_HOST: RelationResidualHost = RelationResidualHost {
    seeds: residual_seeds, edges: residual_edges,
};

fn build_relation_edge(
    old: &Edge, from: usize, frame: usize, local: Option<&Epoch>, values: RelationValues<'_>,
    capture: CaptureRemap,
) -> Edge {
    let mut op = values.operation(&old.op);
    let parent = (frame != usize::MAX).then_some(frame);
    match &mut op {
        Op::Read { frame, epoch, .. } => {
            *frame = parent;
            if let Some(local) = local {
                *epoch = local.clone();
            } else if let Epoch::Local { captures, .. } = epoch {
                *captures = captures.iter().map(|row| unsafe {
                    ReadCapture { position: capture.slot(row.position), value: capture.slot(row.value) }
                }).collect();
            }
        }
        Op::Initial { frame, .. } => *frame = parent,
        _ => {}
    }
    Edge { from, op, when: values.guard(&old.when) }
}

unsafe extern "C" fn select_copy_seed(dst: Slot, src: Borrowed, bindings: Borrowed) {
    let values = unsafe { *bindings.cast::<RelationValues<'_>>() };
    unsafe { dst.cast::<Borrow>().write(values.seed(&*src.cast::<Borrow>())) };
}

unsafe extern "C" fn select_copy_edge(
    dst: Slot, src: Borrowed, from: usize, frame: usize, bindings: Borrowed, capture: CaptureRemap,
) {
    let values = unsafe { *bindings.cast::<RelationValues<'_>>() };
    let edge = build_relation_edge(unsafe { &*src.cast::<Edge>() }, from, frame, None, values, capture);
    unsafe { dst.cast::<Edge>().write(edge) };
}

unsafe extern "C" fn select_map_when(dst: Slot, src: Borrowed, bindings: Borrowed) {
    let values = unsafe { *bindings.cast::<RelationValues<'_>>() };
    unsafe { dst.cast::<bounds::Condition>().write(values.condition(&*src.cast::<bounds::Condition>())) };
}

unsafe extern "C" fn remap_graph_inputs(ctx: Slot, indices: *const usize, count: usize, offset: usize) {
    let (src, dst) = unsafe { *ctx.cast::<(*const BTreeMap<LoopInput, usize>, *mut BTreeMap<LoopInput, usize>)>() };
    let (src, dst, indices) = unsafe { (&*src, &mut *dst, std::slice::from_raw_parts(indices, count)) };
    for (&input, &id) in src {
        if id < count && indices[id] != 0 {
            dst.entry(input).or_insert(offset + indices[id] - 1);
        }
    }
}

fn select_view(view: &RelationStoreView, base: &Graph, root: usize, values: RelationValues<'_>) -> (Graph, usize) {
    let mut result = Graph::default();
    let mut inputs_ctx = (ptr::from_ref(&base.inputs), ptr::from_mut(&mut result.inputs));
    let ops = RelationSelectOps {
        edge: values.edge_walk(),
        copy_seed: select_copy_seed,
        copy_edge: select_copy_edge,
        map_when: select_map_when,
        remap_inputs: remap_graph_inputs,
    };
    let root = unsafe {
        store_select(
            view, &mut result.store, root, Graph::layout(), ptr::from_ref(&values).cast(),
            ptr::from_mut(&mut inputs_ctx).cast(),
            u32::from(!matches!(values, RelationValues::Unchanged)),
            u32::from(!matches!(values, RelationValues::Public(_))),
            ops,
        )
    };
    (result, root)
}

fn compare_epoch_snapshots(left: &Epoch, right: &Epoch) -> std::cmp::Ordering {
    match (left, right) {
        (Epoch::Local { snapshots: Some(ls), .. }, Epoch::Local { snapshots: Some(rs), .. }) => {
            if Arc::ptr_eq(ls, rs) {
                return std::cmp::Ordering::Equal;
            }
            ls.len().cmp(&rs.len()).then_with(|| {
                for (a, b) in ls.iter().zip(rs.iter()) {
                    let ord = a.position.cmp(&b.position)
                        .then_with(|| a.index.cmp(&b.index))
                        .then_with(|| a.scalar.cmp(&b.scalar));
                    if ord != std::cmp::Ordering::Equal {
                        return ord;
                    }
                    if a.proof != b.proof {
                        let encode = |proof: &bounds::Proof| {
                            let mut writer = crate::codec::Writer::default();
                            crate::codec::Encode::encode(proof, &mut writer);
                            writer.0
                        };
                        let ord = encode(&a.proof).cmp(&encode(&b.proof));
                        if ord != std::cmp::Ordering::Equal {
                            return ord;
                        }
                    }
                }
                std::cmp::Ordering::Equal
            })
        }
        (Epoch::Local { snapshots: ls, .. }, Epoch::Local { snapshots: rs, .. }) => ls.is_some().cmp(&rs.is_some()),
        _ => std::cmp::Ordering::Equal,
    }
}

unsafe extern "C" fn minimize_compare(store: Borrowed, part: u32, a0: usize, a1: usize, b0: usize, b1: usize) -> i32 {
    let store = unsafe { &*store.cast::<RelationStore>() };
    let order = if part == 0 {
        unsafe { (&*store.seeds.cast::<Borrow>().add(a0)).cmp(&*store.seeds.cast::<Borrow>().add(b0)) }
    } else {
        let ea = unsafe { &*(*store.nodes.add(a0)).edges.cast::<Edge>().add(a1) };
        let eb = unsafe { &*(*store.nodes.add(b0)).edges.cast::<Edge>().add(b1) };
        let op = match (&ea.op, &eb.op) {
            (Op::Read { word: lw, epoch: le, frame: lf }, Op::Read { word: rw, epoch: re, frame: rf }) => {
                lw.cmp(rw)
                    .then_with(|| le.cmp(re))
                    .then_with(|| compare_epoch_snapshots(le, re))
                    .then_with(|| lf.is_some().cmp(&rf.is_some()))
            }
            (Op::Initial { origin: lo, frame: lf }, Op::Initial { origin: ro, frame: rf }) => {
                lo.cmp(ro).then_with(|| lf.is_some().cmp(&rf.is_some()))
            }
            _ => ea.op.cmp(&eb.op),
        };
        op.then_with(|| ea.when.cmp(&eb.when))
    };
    order as i32
}

unsafe extern "C" fn minimize_copy_edge(dst: Slot, src: Borrowed, from: usize, frame: usize, capture: CaptureRemap) {
    let edge = build_relation_edge(unsafe { &*src.cast::<Edge>() }, from, frame, None, RelationValues::Unchanged, capture);
    unsafe { dst.cast::<Edge>().write(edge) };
}

impl Graph {
    fn minimize(self, root: usize) -> (Self, usize) {
        if self.node_count() <= 1 && self.frame_count() == 0 {
            return (self, root);
        }
        let mut result = Self::default();
        let mut inputs_ctx = (ptr::from_ref(&self.inputs), ptr::from_mut(&mut result.inputs));
        let host = RelationMinimizeHost {
            edge: walk_captured_edge,
            compare: minimize_compare,
            copy_seed: relation_wire::clone_value::<Borrow>,
            copy_edge: minimize_copy_edge,
            remap_inputs: remap_graph_inputs,
        };
        let next = unsafe {
            minimize_relation(
                &self.store, &mut result.store, ptr::from_mut(&mut inputs_ctx).cast(),
                root, Self::layout(), host,
            )
        };
        if next == usize::MAX { (self, root) } else { (result, next) }
    }
}


struct PublicRelationValues<'a> {
    function: &'a Function,
    exposed: &'a BTreeMap<Origin, Borrow>,
    guards: &'a bounds::PublicGuards<'a>,
    relation: Option<&'a bounds::RelationGuards<'static>>,
    parameters: &'a BTreeMap<ValueIdentity, bounds::Proof>,
}

#[derive(Clone, Copy)]
enum RelationValues<'a> {
    Unchanged,
    Arguments(&'a bounds::RelationGuards<'a>),
    Substitution(&'a bounds::RelationGuards<'a>),
    Outputs(&'a bounds::OutputBindings),
    Public(&'a PublicRelationValues<'a>),
}

impl RelationValues<'_> {
    fn edge_walk(self) -> WalkEdgeFn {
        match self {
            Self::Public(_) => walk_edge::<address::Origin, Epoch>,
            _ => walk_captured_edge,
        }
    }

    fn seed(self, seed: &Borrow) -> Borrow {
        match self {
            Self::Unchanged => seed.clone(),
            Self::Arguments(guards) => seed.at_call(&guards.bindings),
            Self::Substitution(guards) => seed.substitute_values(&guards.bindings),
            Self::Outputs(values) => seed.output_bound(values),
            Self::Public(public) => canonical_with_guards(
                seed.clone(), public.function, None, public.exposed, public.guards, BorrowProjection::Input,
            ),
        }
    }

    fn guard(self, guard: &RelationPath) -> RelationPath {
        match self {
            Self::Unchanged => guard.clone(),
            Self::Arguments(guards) => RelationPath::Guard(guards.edge(guard)),
            Self::Substitution(guards) => RelationPath::Cases(guards.substitute_condition(&guard.condition())),
            Self::Outputs(values) => RelationPath::Guard(guard.path().output_bound(values)),
            Self::Public(public) => RelationPath::Guard(match public.relation {
                Some(scope) => scope.edge(guard),
                None => guard.project(public.parameters),
            }),
        }
    }

    fn condition(self, condition: &bounds::Condition) -> bounds::Condition {
        match self {
            Self::Unchanged => condition.clone(),
            Self::Arguments(guards) => guards.condition(condition),
            Self::Substitution(guards) => guards.substitute_condition(condition),
            Self::Outputs(values) => condition.output_bound(values),
            Self::Public(public) => match public.relation {
                Some(scope) => scope.condition(condition),
                None => condition.at_call(public.parameters),
            },
        }
    }

    fn operation(self, op: &Op) -> Op {
        match (self, op) {
            (Self::Arguments(guards), Op::Position(origin)) => Op::Position(origin.bound_at_call(&guards.bindings)),
            (Self::Substitution(guards), Op::Position(origin)) => Op::Position(origin.substitute_values(&guards.bindings)),
            (Self::Outputs(values), Op::Position(origin)) => Op::Position(origin.bind_outputs(values)),
            (Self::Public(public), Op::Position(origin)) => {
                Op::Position(canonical_address(origin, public.function, public.exposed, public.guards))
            }
            (Self::Public(_), Op::Read { word, frame, .. }) => {
                Op::Read { word: *word, epoch: Epoch::Input, frame: *frame }
            }
            (Self::Arguments(guards), _) => Self::selectors(op, |index| Origin::index_at_call(index, &guards.bindings)),
            (Self::Substitution(guards), _) => Self::selectors(op, |index| Origin::index_substitute(index, &guards.bindings)),
            _ => op.clone(),
        }
    }

    fn selectors(op: &Op, bind: impl Fn(Option<bounds::Selector>) -> Option<bounds::Selector>) -> Op {
        match op {
            Op::Element { fields, index } => Op::Element { fields: fields.clone(), index: bind(*index) },
            Op::Select(indices) => Op::Select(indices.iter().copied().map(bind).collect()),
            _ => op.clone(),
        }
    }
}

#[derive(Clone,PartialEq,Eq,PartialOrd,Ord)]
enum Key { Loop(LoopInput), Read(ContentRead), Call(CallResult) }
type IdentityNext = unsafe extern "C" fn(Borrowed, usize) -> usize;

unsafe extern "C" {
    #[link_name = "bootstrap.compiled_relation::resolve_identity_binding"]
    fn resolve_identity_binding(context: Borrowed, root: usize, next: IdentityNext) -> usize;
}

impl Graph {
    fn unseeded_edge(&self, id: usize) -> Option<&Edge> {
        match self.node_edges(id) {
            [edge] if self.node_seeds(id).empty() => Some(edge),
            _ => None,
        }
    }

    fn forwarding_edge(&self, id: usize) -> Option<&Edge> {
        let edge = self.unseeded_edge(id)?;
        (!self.is_variable(id)).then_some(edge)
    }
}

struct RelationBuild(Slot);

impl Drop for RelationBuild {
    fn drop(&mut self) {
        unsafe { drop_relation_build(self.0, Builder::expand_key, drop_cached::<bounds::Condition>, drop_cached::<Borrow>) };
    }
}

#[repr(C)]
struct ReadFrameResult {
    parent: usize,
    carried: u32,
    _pad: u32,
    replayed: WalkSlice,
}

type ExpandKey = unsafe extern "C" fn(Slot, usize, Slot);

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::create_relation_build"]
    fn create_relation_build(write_cache: Slot) -> Slot;
    #[link_name = "bootstrap.relation_order::drop_relation_build"]
    fn drop_relation_build(
        state: Slot, expand: ExpandKey,
        drop_condition: unsafe extern "C" fn(Slot), drop_borrow: unsafe extern "C" fn(Slot),
    );
    #[link_name = "bootstrap.relation_order::relation_build_write_cache"]
    fn relation_build_write_cache(state: Slot) -> Slot;
    #[link_name = "bootstrap.relation_order::push_relation_scope"]
    fn push_relation_scope(list: Slot, scope: usize);
    #[link_name = "bootstrap.relation_order::enqueue_relation_key"]
    fn enqueue_relation_key(state: Slot, id: usize, key: Slot, context: Slot, expand: ExpandKey);
    #[link_name = "bootstrap.relation_order::build_read_frame"]
    fn build_read_frame(
        state: Slot, builder: Slot, function: Borrowed, uses: WalkSlice, use_stride: usize,
        use_path: usize, memory: usize,
        emit_frame: unsafe extern "C" fn(Slot, usize, usize, usize, Borrowed, usize) -> usize,
        active_scopes: unsafe extern "C" fn(Borrowed, usize, Slot),
        carried_scope: unsafe extern "C" fn(Borrowed, usize) -> CarriedScope,
        memory_facts: unsafe extern "C" fn(Borrowed, usize) -> u32,
        apply_frame: unsafe extern "C" fn(Slot, usize, usize, usize, u32) -> usize,
        query: unsafe extern "C" fn(&bounds::Clause) -> u32,
    ) -> ReadFrameResult;
    #[link_name = "bootstrap.relation_order::finish_read_frame"]
    fn finish_read_frame(state: Slot, context: Slot, expand: ExpandKey);
}

#[repr(C)]
struct CarriedScope {
    first: usize,
    end: usize,
    backedge: Borrowed,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::drop_relation_slice"]
    fn drop_relation_slice(slice: WalkSlice);

    #[link_name = "bootstrap.relation_order::has_carried_writes"]
    fn has_carried_writes(
        function: Borrowed, uses: WalkSlice, use_stride: usize, use_path: usize, scopes: WalkSlice,
        history: unsafe extern "C" fn(Borrowed, usize) -> CarriedScope,
        memory_facts: unsafe extern "C" fn(Borrowed, usize) -> u32,
        query: unsafe extern "C" fn(&bounds::Clause) -> u32,
    ) -> u32;
}

#[repr(C)]
struct HistoryRegisters {
    first: usize,
    end: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::write_history_bindings"]
    fn write_history_bindings(
        function: Borrowed, output: Slot, source: WalkSlice, active: WalkSlice, prior: usize,
        registers: unsafe extern "C" fn(Borrowed, usize) -> HistoryRegisters,
    );
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::find_memory_call"]
    fn find_memory_call(
        calls: WalkSlice, call_stride: usize, call_memory: usize, call_deferred: usize,
        memory: usize, immediate: u32,
    ) -> usize;
}

impl Function {
    pub(super) fn has_carried_writes(&self, memory: usize) -> bool {
        let scopes: Vec<usize> = self.uses[memory].active_loops.iter().copied().collect();
        unsafe {
            has_carried_writes(
                ptr::from_ref(self).cast(), WalkSlice::of(&self.uses), size_of::<Use>(),
                std::mem::offset_of!(Use, path), WalkSlice::of(&scopes),
                Self::carried_scope, Self::carried_memory_facts, bounds::condition_query,
            ) != 0
        }
    }

    unsafe extern "C" fn carried_scope(function: Borrowed, scope: usize) -> CarriedScope {
        let function = unsafe { &*function.cast::<Self>() };
        function.history.get(&scope)
            .and_then(|history| history.backedge.as_ref().map(|backedge| CarriedScope {
                first: history.uses.start, end: history.uses.end, backedge: ptr::from_ref(backedge).cast(),
            }))
            .unwrap_or(CarriedScope { first: 0, end: 0, backedge: ptr::null() })
    }

    unsafe extern "C" fn carried_memory_facts(function: Borrowed, at: usize) -> u32 {
        let function = unsafe { &*function.cast::<Self>() };
        let Requirement::Memory { access, written, address_fields, .. } = &function.uses[at].requirement else {
            return 0;
        };
        u32::from(access.is_some_and(super::super::Access::writes))
            | (u32::from(written.is_some()) << 1)
            | (u32::from(!address_fields.is_empty()) << 2)
    }

    pub(super) fn history_names(&self, at: usize, memory: usize, prior: Option<usize>)
        -> bounds::OutputBindings
    {
        let source: Vec<usize> = self.uses[at].active_loops.iter().copied().collect();
        let active: Vec<usize> = self.uses[memory].active_loops.iter().copied().collect();
        let mut names = bounds::OutputBindings::new();
        unsafe {
            write_history_bindings(
                ptr::from_ref(self).cast(), ptr::from_mut(&mut names).cast(),
                WalkSlice::of(&source), WalkSlice::of(&active),
                prior.unwrap_or(usize::MAX), Self::history_registers,
            );
        }
        names
    }

    unsafe extern "C" fn history_registers(function: Borrowed, scope: usize) -> HistoryRegisters {
        let function = unsafe { &*function.cast::<Self>() };
        function.history.get(&scope).map_or(HistoryRegisters { first: 0, end: 0 }, |history| {
            HistoryRegisters { first: history.registers.start, end: history.registers.end }
        })
    }

    pub(in crate::check) fn call_at_memory(&self, memory: usize, immediate: bool) -> Option<(usize, &Call)> {
        let index = unsafe {
            find_memory_call(
                WalkSlice::of(&self.calls), size_of::<Call>(), std::mem::offset_of!(Call, memory),
                std::mem::offset_of!(Call, deferred), memory, u32::from(immediate),
            )
        };
        self.calls.get(index).map(|call| (index, call))
    }
}

#[repr(C)]
struct MemoryEventCursor {
    next_use: usize,
    next_call: usize,
    call_memory: usize,
}

#[repr(C)]
struct MemoryUseFacts {
    target: usize,
    kind: u32,
    writes_contents: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::next_memory_event"]
    fn next_memory_event(
        uses: WalkSlice, calls: WalkSlice, call_stride: usize, call_memory: usize,
        call_deferred: usize, cursor: Slot, usage: unsafe extern "C" fn(Borrowed, usize) -> MemoryUseFacts,
    ) -> usize;

    #[link_name = "bootstrap.relation_order::call_memory_write_end"]
    fn call_memory_write_end(
        uses: WalkSlice, first: usize, related: u32,
        usage: unsafe extern "C" fn(Borrowed, usize) -> MemoryUseFacts,
    ) -> usize;
}

impl Function {
    pub(in crate::check) fn call_memory_writes<F: FnMut(&Borrow) -> bool>(
        &self, first: usize, related: bool, mut overlaps: F,
    ) -> bool {
        let end = unsafe {
            call_memory_write_end(WalkSlice::of(&self.uses), first, u32::from(related), memory_use_facts)
        };
        self.uses[first..end].iter().any(|usage| matches!(&usage.requirement,
            Requirement::Memory { borrow, access: Some(access), .. } if access.writes() && overlaps(borrow)))
    }
}

pub(super) fn memory_events(function: &Function) -> impl Iterator<Item = (usize, Option<&Call>, &[Use])> {
    let mut cursor = MemoryEventCursor { next_use: 0, next_call: 0, call_memory: usize::MAX };
    std::iter::from_fn(move || {
        let first = cursor.next_use;
        if first == function.uses.len() {
            return None;
        }
        let call = unsafe {
            next_memory_event(
                WalkSlice::of(&function.uses), WalkSlice::of(&function.calls), size_of::<Call>(),
                std::mem::offset_of!(Call, memory), std::mem::offset_of!(Call, deferred),
                ptr::from_mut(&mut cursor).cast(), memory_use_facts,
            )
        };
        Some((first, function.calls.get(call), &function.uses[first..cursor.next_use]))
    })
}

unsafe extern "C" fn memory_use_facts(uses: Borrowed, index: usize) -> MemoryUseFacts {
    let usage = unsafe { &*uses.cast::<Use>().add(index) };
    let Requirement::Memory { target, access, written, address_fields, .. } = &usage.requirement else {
        return MemoryUseFacts { kind: 0, target: 0, writes_contents: 0 };
    };
    let (kind, target) = match target {
        address::MemoryTarget::Call(target) => (2, *target),
        _ => (1, 0),
    };
    let writes = access.is_some_and(super::super::Access::writes);
    let writes_contents = u32::from(writes && (written.is_none() || !address_fields.is_empty()));
    MemoryUseFacts { kind, target, writes_contents }
}

#[repr(C)]
struct StoredUse {
    path: Borrowed,
    direct: Borrowed,
    fields: Borrowed,
}

#[repr(C)]
struct StoredLocationSite {
    event: StoredUse,
    call: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::prepare_stored_locations"]
    fn prepare_stored_locations(
        uses: WalkSlice, calls: WalkSlice, call_stride: usize, call_memory: usize,
        usage: unsafe extern "C" fn(Borrowed, usize) -> StoredUse,
    ) -> WalkSlice;
}

pub(super) enum StoredLocation<'a> {
    Call(usize, &'a Call),
    Direct(&'a Borrow, &'a [(u32, usize)]),
}

impl Function {
    pub(super) fn visit_stored_locations<F: FnMut(&bounds::Clause, StoredLocation<'_>)>(&self, mut project: F) {
        let raw = unsafe {
            prepare_stored_locations(
                WalkSlice::of(&self.uses), WalkSlice::of(&self.calls), size_of::<Call>(),
                std::mem::offset_of!(Call, memory), stored_use,
            )
        };
        if raw.count == 0 { return; }
        for site in unsafe { std::slice::from_raw_parts(raw.data.cast::<StoredLocationSite>(), raw.count) } {
            let path = unsafe { &*site.event.path.cast::<bounds::Clause>() };
            let location = match self.calls.get(site.call) {
                Some(call) => StoredLocation::Call(site.call, call),
                None => StoredLocation::Direct(
                    unsafe { &*site.event.direct.cast::<Borrow>() },
                    unsafe { &*site.event.fields.cast::<Arc<[(u32, usize)]>>() },
                ),
            };
            project(path, location);
        }
        unsafe { drop_relation_slice(raw) };
    }
}

unsafe extern "C" fn stored_use(uses: Borrowed, index: usize) -> StoredUse {
    let usage = unsafe { &*uses.cast::<Use>().add(index) };
    let mut event = StoredUse { path: ptr::null(), direct: ptr::null(), fields: ptr::null() };
    if let Requirement::Memory { borrow, written, address_fields, .. } = &usage.requirement {
        event.path = ptr::from_ref(&usage.path).cast();
        if written.is_some() {
            event.direct = ptr::from_ref(borrow).cast();
            event.fields = ptr::from_ref(address_fields).cast();
        }
    }
    event
}

#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(C)]
struct ContentWriteSite {
    memory: usize,
    call: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::prepare_content_history"]
    fn prepare_content_history(
        uses: WalkSlice, calls: WalkSlice, call_stride: usize, call_memory: usize,
        call_deferred: usize, usage: unsafe extern "C" fn(Borrowed, usize) -> MemoryUseFacts,
    ) -> WalkSlice;

    #[link_name = "bootstrap.relation_order::content_history_prefix"]
    fn content_history_prefix(history: WalkSlice, limit: usize) -> usize;
}

#[derive(Clone, Default, PartialEq, Eq)]
pub(super) struct ContentHistory(Vec<ContentWriteSite>);

impl ContentHistory {
    pub(super) fn new(function: &Function) -> Self {
        let raw = unsafe {
            prepare_content_history(
                WalkSlice::of(&function.uses), WalkSlice::of(&function.calls), size_of::<Call>(),
                std::mem::offset_of!(Call, memory), std::mem::offset_of!(Call, deferred),
                memory_use_facts,
            )
        };
        let sites = if raw.count == 0 { Vec::new() }
            else { unsafe { std::slice::from_raw_parts(raw.data.cast::<ContentWriteSite>(), raw.count) }.to_vec() };
        unsafe { drop_relation_slice(raw) };
        Self(sites)
    }

    pub(super) fn visit<F: FnMut(usize, Option<(usize, &Call)>)>(&self, function: &Function, limit: usize, mut project: F) {
        let prefix = unsafe { content_history_prefix(WalkSlice::of(&self.0), limit) };
        for site in self.0[..prefix].iter().rev() {
            project(site.memory, function.calls.get(site.call).map(|call| (site.call, call)));
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::collect_stored_returns"]
    fn collect_stored_returns(uses: WalkSlice,
        marked: unsafe extern "C" fn(Borrowed, usize) -> u32) -> WalkSlice;
    #[link_name = "bootstrap.relation_order::latest_multiple_stored_return"]
    fn latest_multiple_stored_return(uses: WalkSlice,
        marked: unsafe extern "C" fn(Borrowed, usize) -> u32) -> usize;
}

unsafe extern "C" fn stored_return_marked(uses: Borrowed, at: usize) -> u32 {
    let usage = unsafe { &*uses.cast::<Use>().add(at) };
    match &usage.requirement {
        Requirement::Return { borrow, .. } => u32::from(borrow.reads_returned_at(at)),
        _ => 0,
    }
}

impl Function {
    pub(super) fn stored_return_sites(&self) -> Vec<usize> {
        let raw = unsafe { collect_stored_returns(WalkSlice::of(&self.uses), stored_return_marked) };
        let exits = if raw.count == 0 { Vec::new() }
            else { unsafe { std::slice::from_raw_parts(raw.data.cast::<usize>(), raw.count) }.to_vec() };
        unsafe { drop_relation_slice(raw) };
        exits
    }

    pub(super) fn latest_shared_stored_return(&self) -> Option<usize> {
        let latest = unsafe {
            latest_multiple_stored_return(WalkSlice::of(&self.uses), stored_return_marked)
        };
        (latest != usize::MAX).then_some(latest)
    }
}

#[repr(C)]
struct ExitWriteRange {
    first: usize,
    start: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::exit_write_range"]
    fn exit_write_range(events: WalkSlice, memory: usize) -> ExitWriteRange;
}

impl ExitContents {
    pub(super) fn replay<F: FnMut(usize, &[ExitWrite])>(&self, memory: usize, mut apply: F) {
        let mut range = unsafe { exit_write_range(WalkSlice::of(&self.events), memory) };
        for event in &self.events[range.first..] {
            apply(event.at, &self.writes[range.start..event.end]);
            range.start = event.end;
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::collect_address_captures"]
    fn collect_address_captures(
        snapshots: WalkSlice, snapshot_stride: usize, scalar_offset: usize, index: Borrowed,
        path: &bounds::Clause, context: Slot,
        candidate: unsafe extern "C" fn(Slot, usize, *mut Borrowed) -> u32,
        query: unsafe extern "C" fn(&bounds::Clause) -> u32,
    ) -> WalkSlice;
}

enum CaptureLookup<'a, 'env> {
    Direct(&'a mut BorrowEvaluation<'env>),
    Plan(&'a Query<'env>, &'a [ReadCapture]),
}

struct AddressCaptures<'a, 'env> {
    lookup: CaptureLookup<'a, 'env>,
    snapshots: &'a [ValueSnapshot],
    position: &'a Position,
}

impl AddressCaptures<'_, '_> {
    unsafe extern "C" fn candidate(context: Slot, at: usize, operand: *mut Borrowed) -> u32 {
        let read = unsafe { &mut *context.cast::<Self>() };
        let snapshot = &read.snapshots[at];
        let same = match (&snapshot.position, read.position) {
            (Position::Borrowed(borrow, base, word), Position::Borrowed(expected, layout, offset)) =>
                word == offset && base == layout && match &mut read.lookup {
                    CaptureLookup::Direct(evaluation) => evaluation.evaluate(borrow) == **expected,
                    CaptureLookup::Plan(query, slots) => query.node(slots[at].position) == expected.as_ref(),
                },
            (Position::Borrowed(..), _) => false,
            (position, expected) => position == expected,
        };
        if !same {
            return 0;
        }
        match &snapshot.index {
            None | Some(bounds::Operand::Value(ValueIdentity::ElementIndex(_))) => 1,
            Some(selected) => {
                unsafe { *operand = ptr::from_ref(selected).cast() };
                2
            }
        }
    }

    fn before_replay(snapshot: &ValueSnapshot, replayed: &[usize]) -> Borrow {
        let mut value = snapshot.proof.view_borrow(0);
        if replayed.is_empty() {
            return value;
        }
        // Replay owns these writes. Recover the value saved before each write.
        let mut pending: Vec<_> = std::mem::take(&mut value.reads).into_entries().collect();
        while let Some((read, path)) = pending.pop() {
            if let ContentRead::Snapshot { memory, position, index, initial, .. } = &read
                && replayed.contains(memory) && *position == snapshot.position && *index == snapshot.index
            {
                let mut prior = initial.view_borrow(0).restricted_by(&path);
                pending.extend(std::mem::take(&mut prior.reads).into_entries());
                value.union(&prior);
            } else {
                value.reads.union_when(read, &path);
            }
        }
        value
    }

}

impl<'a,'env> AddressCaptures<'a,'env> {
    fn collect(
        lookup: CaptureLookup<'a,'env>, origin: &address::Origin, word: u32, position: Option<&Position>,
        path: &'a bounds::Clause, snapshots: &'a [ValueSnapshot],
    ) -> Option<Borrow> {
        if snapshots.is_empty() { return None; }
        let (position, index) = match &origin.root {
            address::Root::Resource { borrow, index } | address::Root::Dataset { borrow, index } => {
                let offset = content_word(origin, word)?;
                (Cow::Owned(Position::Borrowed(Arc::new(borrow.clone()), origin.base.clone(), offset)), *index)
            }
            _ => (Cow::Borrowed(position?), None),
        };
        let mut read = AddressCaptures { lookup, snapshots, position: &position };
        let index_operand = index.as_ref().map_or(ptr::null(), ptr::from_ref).cast();
        let matched = unsafe {
            collect_address_captures(
                WalkSlice::of(snapshots), size_of::<ValueSnapshot>(),
                std::mem::offset_of!(ValueSnapshot, scalar), index_operand, path,
                ptr::from_mut(&mut read).cast(), Self::candidate, bounds::condition_query,
            )
        };
        if matched.count == 0 { return None; }
        let mut result: Option<Borrow> = None;
        for &at in unsafe { std::slice::from_raw_parts(matched.data.cast::<usize>(), matched.count) } {
            let snapshot = &snapshots[at];
            let value = match &mut read.lookup {
                CaptureLookup::Direct(evaluation) => evaluation.evaluate(&snapshot.proof.view_borrow(0)),
                CaptureLookup::Plan(query, slots) => query.node(slots[at].value).clone(),
            };
            let value = if let Some(bounds::Operand::Value(id @ ValueIdentity::ElementIndex(_))) = snapshot.index {
                let proof = index.map_or_else(bounds::Proof::default,
                    |index| bounds::Proof::element_operand(index, (0, u32::MAX)));
                value.substitute_values(&BTreeMap::from([(id, proof)]))
            } else {
                value
            };
            if let Some(captured) = &mut result { captured.union(&value); } else { result = Some(value); }
        }
        unsafe { drop_relation_slice(matched) };
        result
    }
}

impl BorrowEvaluation<'_> {
    pub(super) fn captured_address(&mut self, origin: &address::Origin, word: u32,
        position: Option<&Position>, memory: usize, snapshots: &[ValueSnapshot],
    ) -> Option<Borrow> {
        let function = self.function;
        AddressCaptures::collect(CaptureLookup::Direct(self), origin, word, position, &function.uses[memory].path, snapshots)
    }
}

struct Builder<'a> { function:&'a Function,state:LoopScope<'a>,known:&'a States,keys:BTreeMap<Key,usize>,build:RelationBuild,graph:Graph,parameters:BTreeMap<ValueIdentity,usize> }
impl Builder<'_> {
    fn empty(&mut self) -> usize { self.graph.alloc_node() }
    fn edge(&mut self, to: usize, from: usize, op: Op, when: bounds::Clause) {
        self.graph.push_edge(to, Edge { from, op, when: RelationPath::Guard(when) });
    }
    fn borrow(&mut self, value: &Borrow, epoch: &Epoch) -> usize { let id = self.empty(); self.fill(id, value, epoch); id }
    fn read(&mut self, to: usize, from: usize, word: u32, mut epoch: Epoch, when: RelationPath) {
        let frame = self.read_frame(to, &mut epoch);
        self.graph.push_edge(to, Edge { from, op: Op::Read { word, epoch, frame }, when });
    }
    fn fill(&mut self,id:usize,value:&Borrow,epoch:&Epoch){
        self.fill_with_seeds(id, value, epoch, |seeds, source, when| {
            seeds.sources.insert_when(source.clone(), when);
        });
    }
    fn fill_with_seeds(
        &mut self, id: usize, value: &Borrow, epoch: &Epoch,
        mut add_seed: impl FnMut(&mut Borrow, &Origin, bounds::Clause),
    ) {
        for(source,when)in value.sources.entries(){
            let target=match source {
                Origin::Parameter(input,indices)if self.parameters.contains_key(input)=>{let from=self.parameters[input];let n=self.empty();self.edge(n,from,Op::Select(indices.clone()),bounds::Clause::default());Some(n)},
                Origin::Position(origin)=>Some(self.position(origin,epoch)),
                Origin::Contents{origin,word}=>{let from=self.position(origin,epoch);let n=self.empty();self.read(n,from,*word,epoch.clone(),RelationPath::Guard(bounds::Clause::default()));Some(n)},
                Origin::Element{parent,fields,index}=>{let from=self.borrow(parent,epoch);let n=self.empty();self.edge(n,from,Op::Element{fields:fields.clone(),index:*index},bounds::Clause::default());Some(n)},
                Origin::Projection{parent,fields}=>{let from=self.borrow(parent,epoch);let n=self.empty();self.edge(n,from,Op::Projection(fields.clone()),bounds::Clause::default());Some(n)},
                Origin::Relation(graph,root)=>Some(self.import(graph,*root,None,&Epoch::Input)),
                _=>None,
            };
            if let Some(from) = target {
                self.edge(id, from, Op::Identity, when);
            } else {
                add_seed(self.graph.node_seeds_mut(id), source, when);
            }
        }
        for(input,when)in value.inputs.entries(){let from=self.key(Key::Loop(*input));self.edge(id,from,Op::Identity,when);}
        for(read,when)in value.reads.entries(){let from=self.key(Key::Read(read.clone()));self.edge(id,from,Op::Identity,when);}
        for(call,when)in value.calls.entries(){let from=self.key(Key::Call(call.clone()));self.edge(id,from,Op::Identity,when);}
    }
    fn position(&mut self,value:&address::Origin,epoch:&Epoch)->usize{
        if let address::Root::Parameter(parameter)=&value.root && let Some(&from)=self.parameters.get(&ValueIdentity::ParameterStorage(*parameter)){
            let id=self.empty();let mut template=value.clone();template.root=address::Root::Derived(Borrow::default());template.positions=Default::default();self.edge(id,from,Op::Position(template),bounds::Clause::default());return id;
        }
        let parent=match &value.root{address::Root::Derived(b)|address::Root::Resource{borrow:b,..}|address::Root::Dataset{borrow:b,..}|address::Root::External(address::Identity::Storage(b))=>Some(b),_=>None};
        let id=self.empty();
        if let Some(parent)=parent{let from=self.borrow(parent,epoch);let mut template=value.map_borrows(|_|Borrow::default());template.positions=Default::default();self.edge(id,from,Op::Position(template),bounds::Clause::default());}
        else{self.graph.node_seeds_mut(id).sources.insert(Origin::Position(Arc::new(value.clone())));}
        id
    }
    fn emit_writes(&mut self, frame: usize, memory: usize, names: &bounds::OutputBindings) {
        let usage = &self.function.uses[memory];
        let Requirement::Memory { borrow, access, written, address_fields, .. } = &usage.requirement else {
            return;
        };
        let bind = |value: Borrow| {
            if names.is_empty() { value } else { value.output_bound(names) }
        };
        if let Some((call_index, call)) = self.function.call_at_memory(memory, false) {
            let cache = unsafe { relation_build_write_cache(self.build.0) };
            for (index, access) in self.known[&call.function].interface.access.iter().enumerate() {
                if let Access::Stored { borrows, word, value, when } = access {
                    let target = self.borrow(&bind(CallWritePaths::borrow_raw(cache, call_index, index, 1, borrows, call)), &Epoch::Input);
                    let value = self.borrow(&bind(CallWritePaths::borrow_raw(cache, call_index, index, 2, value, call)), &Epoch::Input);
                    let field = [WriteField { word: *word, value }];
                    let when = CallWritePaths::write_when_raw(cache, call_index, index, when, call).output_bound(names);
                    self.graph.push_write(frame, target, Some(&field), when);
                }
            }
        } else if access.is_some_and(super::super::Access::writes) {
            let target = if names.is_empty() {
                self.borrow(borrow, &Epoch::Input)
            } else {
                self.borrow(&borrow.output_bound(names), &Epoch::Input)
            };
            let fields: Option<Vec<WriteField>> = written.as_ref().map(|value| {
                address_fields.iter().map(|&(word, component)| WriteField {
                    word,
                    value: self.borrow(&bind(value.view_borrow(component)), &Epoch::Input),
                }).collect()
            });
            self.graph.push_write(frame, target, fields.as_deref(), bounds::Condition::constant(true));
        }
    }

    unsafe extern "C" fn emit_frame(
        context: Slot, at: usize, memory: usize, scope: usize, backedge: Borrowed, parent: usize,
    ) -> usize {
        let builder = unsafe { &mut *context.cast::<Self>() };
        let function = builder.function;
        let names = if memory == usize::MAX {
            bounds::OutputBindings::new()
        } else {
            function.history_names(at, memory, (scope != usize::MAX).then_some(scope))
        };
        let frame = builder.graph.begin_frame((parent != usize::MAX).then_some(parent));
        builder.emit_writes(frame, at, &names);
        let Some(frame) = builder.graph.finish_frame(frame) else { return usize::MAX; };
        if let Some(prior) = unsafe { backedge.cast::<bounds::Clause>().as_ref() } {
            let prior = prior.output_bound(&names);
            for write in builder.graph.frame_writes_mut(frame) {
                write.when = bounds::Condition::paths(write.when.assume(&prior, true), bounds::Clause::default());
            }
            return frame;
        }
        let execution = bounds::Condition::execution(&function.uses[at].path).output_bound(&names);
        for write in builder.graph.frame_writes_mut(frame) {
            write.when = write.when.clone().logical(execution.clone(), false);
        }
        frame
    }

    unsafe extern "C" fn active_scopes(function: Borrowed, at: usize, list: Slot) {
        for &scope in &unsafe { &*function.cast::<Function>() }.uses[at].active_loops {
            unsafe { push_relation_scope(list, scope) };
        }
    }

    unsafe extern "C" fn apply_frame(
        context: Slot, memory: usize, parent: usize, source_frame: usize, restrict: u32,
    ) -> usize {
        let builder = unsafe { &mut *context.cast::<Self>() };
        let frame = builder.graph.clone_frame((parent != usize::MAX).then_some(parent), source_frame);
        if restrict != 0 {
            let path = &builder.function.uses[memory].path;
            for write in builder.graph.frame_writes_mut(frame) {
                write.when = bounds::Condition::paths(
                    write.when.assume(path, true), write.when.assume(path, false),
                );
            }
        }
        frame
    }

    fn read_frame(&mut self, target: usize, epoch: &mut Epoch) -> Option<usize> {
        let Epoch::Local { memory, snapshots, captures } = epoch else { return None; };
        let memory = *memory;
        let state = self.build.0;
        let function = self.function;
        let result = unsafe {
            build_read_frame(
                state, ptr::from_mut(self).cast(), ptr::from_ref(function).cast(),
                WalkSlice::of(&function.uses), size_of::<Use>(), std::mem::offset_of!(Use, path),
                memory, Self::emit_frame, Self::active_scopes, Function::carried_scope,
                Function::carried_memory_facts, Self::apply_frame, bounds::condition_query,
            )
        };
        let replayed_events = if result.replayed.count == 0 {
            &[]
        } else {
            unsafe { std::slice::from_raw_parts(result.replayed.data.cast::<usize>(), result.replayed.count) }
        };
        let inputs = snapshots.as_deref().unwrap_or_default();
        *captures = inputs.iter().map(|snapshot| {
            if snapshot.scalar != Scalar::U64 { return ReadCapture::ABSENT; }
            let position = match &snapshot.position {
                Position::Borrowed(borrow, ..) => self.borrow(borrow, &Epoch::Input),
                _ => usize::MAX,
            };
            let value = AddressCaptures::before_replay(snapshot, replayed_events);
            ReadCapture { position, value: self.borrow(&value, &Epoch::Input) }
        }).collect();
        if result.carried != 0 && target != usize::MAX { self.graph.set_variable(target); }
        unsafe { finish_read_frame(state, ptr::from_mut(self).cast(), Self::expand_key) };
        (result.parent != usize::MAX).then_some(result.parent)
    }

    unsafe extern "C" fn expand_key(context: Slot, id: usize, key: Slot) {
        let key = unsafe { *Box::from_raw(key.cast::<Key>()) };
        if context.is_null() { return; }
        let builder = unsafe { &mut *context.cast::<Self>() };
        match key {
            Key::Loop(input)=>{builder.graph.inputs.insert(input,id);builder.graph.set_variable(id);builder.fill(id,&builder.function.loops[&input].borrow.clone(),&Epoch::Input)},
            Key::Read(ContentRead::Relation { memory, graph, root, snapshots }) => {
                let mut epoch = Epoch::local(memory, snapshots);
                let prefix = builder.read_frame(id, &mut epoch);
                let from = builder.import(&graph, root, prefix, &epoch);
                builder.edge(id, from, Op::Identity, bounds::Clause::default());
            },
            Key::Read(ContentRead::Value { memory, word, borrow, snapshots }) => {
                let from = builder.borrow(&borrow, &Epoch::Input);
                let when = RelationPath::Cases(bounds::Condition::execution(&builder.function.uses[memory].path));
                builder.read(id, from, word, Epoch::local(memory, Some(snapshots)), when);
            },
            Key::Read(ContentRead::Call { memory, origin, word, snapshots }) => {
                let from = builder.position(&origin, &Epoch::Input);
                let when = RelationPath::Cases(bounds::Condition::execution(&builder.function.uses[memory].path));
                builder.read(id, from, word, Epoch::local(memory, snapshots), when);
            },
            Key::Read(ContentRead::Snapshot{memory,position:Position::Local(slot),initial,..})=>{
                let from=builder.borrow(&initial.view_borrow(0),&Epoch::Input);
                let frame = builder.graph.begin_frame(None);
                builder.emit_writes(frame, memory, &bounds::OutputBindings::new());
                let frame = builder.graph.finish_frame(frame);
                let layout=address::Layout::of(&Ty::scalar(Scalar::U64));
                let origin=address::Origin{root:address::Root::Local{base:slot,len:1},layout:layout.clone(),base:layout,words:Arc::from([0]),positions:vec![Position::Local(slot)].into(),writable:true,initialized:Arc::from([true])};
                let path = builder.function.uses[memory].path.clone();
                builder.graph.push_edge(id, Edge {
                    from,
                    op: Op::Initial { origin, frame },
                    when: RelationPath::Cases(bounds::Condition::paths(path, bounds::Clause::impossible())),
                });
            },
            Key::Read(read)=>{
                let epoch=match &read{ContentRead::Snapshot{memory,..}|ContentRead::Returned{memory}=>Epoch::local(*memory,None),_=>Epoch::Input};
                let stored_paths=CallWritePaths::from_retained(unsafe{relation_build_write_cache(builder.build.0)});
                let mut evaluation=BorrowEvaluation{function:builder.function,state:builder.state,known:builder.known,expand_loops:false,deferred_reads:true,values:BTreeMap::new(),stored: None, exit_writes: None,stored_paths};let value=evaluation.content_read(&read,LoopSources::Deferred);builder.fill(id,&value,&epoch);
            },
            Key::Call(result)=>{let call=&builder.function.calls[result.call];let cache=unsafe{relation_build_write_cache(builder.build.0)};let value=builder.known[&call.function].interface.outputs.iter().enumerate().find(|(_, (k, _))| **k == result.output).map(|(oi,(_,output))|CallWritePaths::borrow_raw(cache,result.call,oi,4,output,call)).unwrap_or_else(||Borrow::source(Origin::Unresolved));builder.fill(id,&value,&Epoch::local(call.memory,call.snapshots.clone()));},
        }
    }

    fn key(&mut self, key: Key) -> usize {
        if let Some(&id) = self.keys.get(&key) {
            return id;
        }
        let id = self.empty();
        self.keys.insert(key.clone(), id);
        let state = self.build.0;
        let boxed = Box::into_raw(Box::new(key)).cast();
        unsafe { enqueue_relation_key(state, id, boxed, ptr::from_mut(self).cast(), Self::expand_key) };
        id
    }
    unsafe extern "C" fn import_fill_seed(builder: Slot, node: usize, seed: Borrowed) {
        unsafe { (&mut *builder.cast::<Self>()).fill(node, &*seed.cast::<Borrow>(), &Epoch::Input) };
    }
    unsafe extern "C" fn import_copy_edge(
        dst: Slot, src: Borrowed, from: usize, frame: usize, entry: Borrowed, capture: CaptureRemap,
    ) {
        let local = unsafe { entry.cast::<Epoch>().as_ref() };
        let edge = build_relation_edge(unsafe { &*src.cast::<Edge>() }, from, frame, local, RelationValues::Unchanged, capture);
        unsafe { dst.cast::<Edge>().write(edge) };
    }
    fn import(&mut self, graph: &Graph, root: usize, prefix: Option<usize>, entry: &Epoch) -> usize {
        let entry: Borrowed = match entry {
            Epoch::Input => ptr::null(),
            Epoch::Local { .. } => ptr::from_ref(entry).cast(),
        };
        let builder = ptr::from_mut(self);
        let dst_store = unsafe { ptr::addr_of_mut!((*builder).graph.store) };
        let mut inputs_ctx = (ptr::from_ref(&graph.inputs), unsafe { ptr::addr_of_mut!((*builder).graph.inputs) });
        let ops = RelationImportOps {
            edge: if entry.is_null() { walk_captured_edge } else { walk_edge::<address::Origin, Epoch> },
            init_seed: relation_wire::init_default::<Borrow>,
            fill_seed: Self::import_fill_seed,
            copy_edge: Self::import_copy_edge,
            remap_inputs: remap_graph_inputs,
        };
        unsafe {
            store_import(
                &graph.store, dst_store, root, prefix.unwrap_or(usize::MAX), Graph::layout(),
                builder.cast(), entry, ptr::from_mut(&mut inputs_ctx).cast(), ops,
            )
        }
    }
    fn finish(self, root: usize) -> (Arc<Graph>, usize) {
        let (graph, root) = self.graph.minimize(root);
        (Arc::new(graph), root)
    }
}
struct ComponentPort<'name> {
    name: &'name str,
    scalars: BTreeMap<ValueIdentity, bounds::Proof>,
    roots: BTreeMap<ValueIdentity, usize>,
}

impl<'name> ComponentPort<'name> {
    fn new(
        name: &'name str, scalars: BTreeMap<ValueIdentity, bounds::Proof>,
        builder: &mut Builder<'_>, initial: bool,
    ) -> Self {
        let roots = scalars.keys().map(|&input| {
            let root = builder.empty();
            builder.graph.set_variable(root);
            if initial {
                *builder.graph.node_seeds_mut(root) = Borrow::source(Origin::Parameter(input, Vec::new()));
            }
            (input, root)
        }).collect();
        Self { name, scalars, roots }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::expand_component_ports"]
    fn expand_component_ports(
        context: Slot, count: unsafe extern "C" fn(Borrowed) -> usize,
        visit: unsafe extern "C" fn(Slot, usize),
    );
    #[link_name = "bootstrap.relation_order::visit_relation_calls"]
    fn visit_relation_calls(
        context: Slot, count: usize, visit: unsafe extern "C" fn(Slot, usize),
    );
}

pub(super) struct ComponentCall<'name, 'state> {
    pub(super) callee: &'name str,
    pub(super) call: &'state Call,
    pub(super) public: bounds::Clause,
}

struct ComponentInputGraph<'name, 'state, 'calls, F> {
    calls: &'calls BTreeMap<&'name str, Vec<ComponentCall<'name, 'state>>>,
    functions: &'state BTreeMap<String, &'state Function>,
    public_parameters: F,
    formals: BTreeMap<&'name str, BTreeSet<ValueIdentity>>,
    builder: Builder<'state>,
    ports: Vec<ComponentPort<'name>>,
}

impl<'name, 'state, 'bindings, 'calls, F> ComponentInputGraph<'name, 'state, 'calls, F>
where
    F: Fn(&'name str) -> &'bindings BTreeMap<ValueIdentity, bounds::Proof>,
{
    fn expand(&mut self) {
        unsafe { expand_component_ports(ptr::from_mut(self).cast(), Self::count, Self::port) };
    }

    unsafe extern "C" fn count(context: Borrowed) -> usize {
        let inputs = unsafe { &*context.cast::<Self>() };
        inputs.ports.len()
    }

    unsafe extern "C" fn port(context: Slot, port: usize) {
        let inputs = unsafe { &mut *context.cast::<Self>() };
        let caller = inputs.ports[port].name;
        let function = inputs.functions[caller];
        let known = inputs.builder.known;
        let state = known[caller].loop_scope();
        let public = (inputs.public_parameters)(caller);
        let calls = inputs.calls[caller].as_slice();
        let mut local = ComponentCallInputs {
            inputs, calls, port, public, builder: Graph::builder(function, state, known), operands: Vec::new(),
        };
        local.expand();
        local.publish();
    }
}

struct ComponentCallInputs<'work, 'name, 'state, 'bindings, 'calls, F> {
    inputs: &'work mut ComponentInputGraph<'name, 'state, 'calls, F>,
    calls: &'calls [ComponentCall<'name, 'state>],
    port: usize,
    public: &'bindings BTreeMap<ValueIdentity, bounds::Proof>,
    builder: Builder<'state>,
    operands: Vec<(usize, usize, bounds::Clause)>,
}

impl<F> ComponentCallInputs<'_, '_, '_, '_, '_, F> {
    fn expand(&mut self) {
        unsafe { visit_relation_calls(ptr::from_mut(self).cast(), self.calls.len(), Self::call) };
    }

    unsafe extern "C" fn call(context: Slot, index: usize) {
        let local = unsafe { &mut *context.cast::<Self>() };
        let inputs = &mut *local.inputs;
        let function = local.builder.function;
        let site = &local.calls[index];
        let call = site.call;
        let callee = site.callee;
        let formals = &inputs.formals[callee];
        let scalars = &inputs.ports[local.port].scalars;
        let when = site.public.project_guard(scalars);
        if !when.possible() { return; }

        let empty = BTreeMap::new();
        let incoming = formals.iter().map(|&input| {
            let scalar = call.arguments.get(&input).map_or_else(bounds::Proof::default, |proof| {
                let local = proof.numeric_at_call(&empty);
                if local.known_boolean_value(1).is_some() {
                    return local;
                }
                proof.known_identity(0).and_then(|id| function.parameters.get(&id))
                    .and_then(|id| scalars.get(id)).cloned().unwrap_or(local)
            });
            (input, scalar)
        }).collect::<BTreeMap<_,_>>();
        let target = match inputs.ports.iter().position(|port| port.name == callee && port.scalars == incoming) {
            Some(index) => index,
            None => {
                let index = inputs.ports.len();
                inputs.ports.push(ComponentPort::new(callee, incoming, &mut inputs.builder, false));
                index
            }
        };
        let epoch = Epoch::local(call.memory, call.snapshots.clone());
        for (input, proof) in &call.arguments {
            let Some(&node) = inputs.ports[target].roots.get(input) else { continue; };
            let actual = proof.view_borrow(0).restricted(&call.path);
            if actual.active() {
                let source = local.builder.borrow(&actual, &epoch);
                local.operands.push((node, source, when.clone()));
            }
        }
    }

    fn publish(self) {
        let Self { inputs, calls: _, port, public, builder, operands } = self;
        let Builder { function, state, known, graph, .. } = builder;
        let local = Arc::new(graph);
        let mut evaluation = BorrowEvaluation {
            function, state, known, expand_loops: true, deferred_reads: false,
             values: BTreeMap::new(), stored: None, exit_writes: None,
            stored_paths: Default::default(),
        };
        let port = &inputs.ports[port];
        let identities = port.scalars.iter().map(|(&input, proof)| {
            let mut proof = proof.clone();
            proof.set_view_borrow(0, Borrow::source(Origin::Parameter(input, Vec::new())));
            (input, proof)
        }).collect::<BTreeMap<_,_>>();
        inputs.builder.parameters.clone_from(&port.roots);
        for (target, source, when) in operands {
            let value = local.solve(source, &mut evaluation);
            if let Some(actual) = function.public_borrows(public, value, PublicBorrowKind::Argument) {
                let source = inputs.builder.borrow(&actual.at_call(&identities), &Epoch::Input);
                inputs.builder.edge(target, source, Op::Identity, when);
            }
        }
    }
}

pub(super) struct SelfRecursiveInputs {
    pub(super) entries: BTreeMap<ValueIdentity, Borrow>,
    pub(super) forwarding: Option<BTreeMap<ValueIdentity, bounds::Proof>>,
}

struct SelfCallRoots {
    nodes: BTreeMap<ValueIdentity, usize>,
    forwarding_calls: Option<Vec<usize>>,
}

struct SelfCallInputs<'name, 'state> {
    name: &'name str,
    builder: Builder<'state>,
    roots: Option<SelfCallRoots>,
    seeds: Vec<(usize, Origin, bounds::Clause)>,
}

impl SelfCallInputs<'_, '_> {
    unsafe extern "C" fn call(context: Slot, index: usize) {
        let inputs = unsafe { &mut *context.cast::<Self>() };
        let Self { name, builder, roots, seeds } = inputs;
        let function = builder.function;
        let call = &function.calls[index];
        if call.function != *name { return; }

        let roots = roots.get_or_insert_with(|| {
            let mut nodes = BTreeMap::new();
            for (&local, &formal) in function.parameters.iter() {
                if function.input(formal) {
                    let id = *nodes.entry(formal).or_insert_with(|| {
                        let id = builder.empty();
                        builder.graph.set_variable(id);
                        *builder.graph.node_seeds_mut(id) = Borrow::source(Origin::Parameter(local, Vec::new()));
                        id
                    });
                    builder.parameters.insert(local, id);
                }
            }
            let forwarding_calls = function.outputs.iter().any(|(output, definition)| {
                function.forwards_recursive_output(name, output, definition)
            }).then(Vec::new);
            SelfCallRoots { nodes, forwarding_calls }
        });
        if let Some(calls) = &mut roots.forwarding_calls {
            calls.push(index);
        }
        let epoch = std::cell::LazyCell::new(|| Epoch::local(call.memory, call.snapshots.clone()));
        for (input, value) in &call.arguments {
            if let Some(&id) = roots.nodes.get(input) {
                let value = value.view_borrow(0).restricted(&call.path);
                builder.fill_with_seeds(id, &value, &epoch, |_, source, when| {
                    seeds.push((id, source.clone(), when));
                });
            }
        }
    }
}

impl Graph {
    fn builder<'a>(function:&'a Function,state:LoopScope<'a>,known:&'a States)->Builder<'a>{Self::builder_with_cache(function,state,known,ptr::null_mut())}
    fn builder_with_cache<'a>(function:&'a Function,state:LoopScope<'a>,known:&'a States,write_cache:Slot)->Builder<'a>{Builder{function,state,known,keys:BTreeMap::new(),build:RelationBuild(unsafe{create_relation_build(write_cache)}),graph:Self::default(),parameters:BTreeMap::new()}}
    pub(super) fn recursive_inputs(
        name: &str, function: &Function, state: LoopScope<'_>, known: &States,
    ) -> Option<SelfRecursiveInputs> {
        let mut inputs = SelfCallInputs {
            name, builder: Self::builder(function, state, known), roots: None, seeds: Vec::new(),
        };
        unsafe {
            visit_relation_calls(ptr::from_mut(&mut inputs).cast(), function.calls.len(), SelfCallInputs::call);
        }
        let SelfCallInputs { mut builder, roots, seeds, .. } = inputs;
        let SelfCallRoots { nodes, forwarding_calls } = roots?;
        if !nodes.values().any(|root| builder.graph.read_feedback(*root)) {
            return None;
        }
        // Read feedback depends on graph edges and writes. Merge the seeds in argument order.
        for (id, source, when) in seeds {
            builder.graph.node_seeds_mut(id).sources.insert_when(source, when);
        }
        let graph = Arc::new(builder.graph);
        let mut evaluation = BorrowEvaluation {
            function, state, known, expand_loops: true, deferred_reads: false,
             values: BTreeMap::new(), stored: None, exit_writes: None,
            stored_paths: Default::default(),
        };
        let parameters = residency::input_parameters(&function.parameters, function.input_width);
        let entries = nodes.into_iter().map(|(input, root)| {
            let value = graph.solve(root, &mut evaluation);
            (input, function.public_borrows(&parameters, value, PublicBorrowKind::Memory).unwrap_or_default())
        }).collect::<BTreeMap<_,_>>();
        let forwarding = forwarding_calls.map(|calls| {
            let unchanged = entries.keys().copied().filter(|formal| calls.iter().all(|&index| {
                function.calls[index].arguments.get(formal).is_some_and(|value| {
                    value.numeric_at_call(&parameters).known_identity(0) == Some(*formal)
                })
            })).collect::<BTreeSet<_>>();
            let mut inverse = BTreeMap::new();
            for (&local, &formal) in function.parameters.iter() {
                inverse.entry(formal).or_insert_with(|| {
                    let mut proof = bounds::Proof::default().with_identity(local);
                    proof.set_view_borrow(0, Borrow::source(Origin::Parameter(local, Vec::new())));
                    proof
                });
            }
            function.parameters.iter().filter_map(|(&local, &formal)| {
                let entry = entries.get(&formal)?.substitute_values(&inverse);
                let mut proof = if unchanged.contains(&formal) {
                    bounds::Proof::default().with_identity(local)
                } else {
                    bounds::Proof::default()
                };
                proof.set_view_borrow(0, entry);
                Some((local, proof))
            }).collect()
        });
        Some(SelfRecursiveInputs { entries, forwarding })
    }

    pub(super) fn component_inputs<'name, 'state, 'bindings>(
        entry: &'name str,
        members: &[&'name str],
        functions: &'state BTreeMap<String, &'state Function>,
        known: &'state States,
        calls: &BTreeMap<&'name str, Vec<ComponentCall<'name, 'state>>>,
        public_parameters: impl Fn(&'name str) -> &'bindings BTreeMap<ValueIdentity, bounds::Proof>,
    ) -> Vec<(&'name str, BTreeMap<ValueIdentity, bounds::Proof>)> {
        let function = functions[entry];
        let state = known[entry].loop_scope();
        let mut builder = Self::builder(function, state, known);
        let formals = members.iter().map(|&name| {
            let function = functions[name];
            (name, function.parameters.values().copied().filter(|&formal| function.input(formal)).collect::<BTreeSet<_>>())
        }).collect::<BTreeMap<_,_>>();
        let scalars = formals[entry].iter().map(|&input| {
            (input, bounds::Proof::default().with_identity(input))
        }).collect::<BTreeMap<_,_>>();
        let first = ComponentPort::new(entry, scalars, &mut builder, true);
        let mut inputs = ComponentInputGraph {
            calls, functions, public_parameters, formals, builder, ports: vec![first],
        };
        inputs.expand();

        let graph = Arc::new(inputs.builder.graph);
        let mut evaluation = BorrowEvaluation {
            function, state, known, expand_loops: true, deferred_reads: false,
             values: BTreeMap::new(), stored: None, exit_writes: None,
            stored_paths: Default::default(),
        };
        inputs.ports.into_iter().map(|ComponentPort { name, mut scalars, roots }| {
            // The roots and proofs have the same ordered keys from port creation.
            for (proof, root) in scalars.values_mut().zip(roots.into_values()) {
                proof.set_view_borrow(0, graph.solve(root, &mut evaluation));
            }
            (name, scalars)
        }).collect()
    }

    pub(super) fn loops(
        inputs: &BTreeSet<LoopInput>, function: &Function, scope: LoopScope<'_>, known: &States,
    ) -> Option<Arc<Self>> {
        if inputs.is_empty() {
            return None;
        }
        let mut builder = Self::builder(function, LoopScope { loops: None, ..scope }, known);
        for &input in inputs {
            builder.key(Key::Loop(input));
        }
        builder.graph.remove_identity_feedback();
        Some(Arc::new(builder.graph))
    }

    pub(super) fn input_root(&self, input: LoopInput) -> usize {
        self.inputs[&input]
    }
    pub(super) fn bind(&self,root:usize,function:&Function,state:LoopScope<'_>,known:&States,write_cache:Slot)->(Arc<Self>,usize){let mut b=Self::builder_with_cache(function,state,known,write_cache);let root=b.import(self,root,None,&Epoch::Input);b.finish(root)}
    pub(super) fn loop_content(read: &ContentRead, function: &Function, state: LoopScope<'_>, known: &States, write_cache: Slot)
        -> (Arc<Self>, usize)
    {
        let mut builder = Self::builder_with_cache(function, state, known, write_cache);
        let root = builder.key(Key::Read(read.clone()));
        builder.finish(root)
    }

    pub(super) fn bind_incoming(
        &self, root: usize, memory: usize, snapshots: Option<Arc<[ValueSnapshot]>>,
        function: &Function, state: LoopScope<'_>, known: &States, write_cache: Slot,
    ) -> (Arc<Self>, usize) {
        let mut builder = Self::builder_with_cache(function, state, known, write_cache);
        let mut epoch = Epoch::local(memory, snapshots);
        let prefix = builder.read_frame(usize::MAX, &mut epoch);
        let root = builder.import(self, root, prefix, &epoch);
        builder.finish(root)
    }
    fn remove_identity_feedback(&mut self) {
        unsafe {
            store_prune_identity_feedback(&mut self.store, Self::layout(), relation_wire::release_value::<Edge>);
        }
    }

    fn read_feedback(&self, root: usize) -> bool {
        unsafe { store_has_read_feedback(&self.store, root, walk_captured_edge) != 0 }
    }

    fn reachable(&self, root: usize) -> Reachable {
        Reachable(unsafe { store_reachable(&self.store, root, walk_captured_edge, 0) })
    }

    fn any_reachable<'g>(&'g self, root: usize, mut accepts: impl FnMut(&'g Borrow, &'g [Edge]) -> bool) -> bool {
        self.reachable(root).nodes().iter().any(|&id| accepts(self.node_seeds(id), self.node_edges(id)))
    }

    fn evaluation_graph(&self, root: Option<usize>) -> EvaluationGraph {
        EvaluationGraph(unsafe {
            store_prepare_plan(&self.store, root.unwrap_or(usize::MAX), size_of::<Borrow>(), walk_captured_edge)
        })
    }
    pub(in crate::check) fn has_local(&self, root: usize) -> bool {
        self.any_reachable(root, |seeds, _| seeds.has_local())
    }
    pub(in crate::check) fn unresolved(&self, root: usize) -> bool {
        self.any_reachable(root, |seeds, _| seeds.unresolved())
    }
    pub(in crate::check) fn symbolic(&self, root: usize) -> bool {
        self.any_reachable(root, |seeds, _| {
            seeds.sources.iter().any(|source| {
                matches!(source, Origin::Parameter(..) | Origin::Contents { .. } | Origin::Relation(..))
            })
        })
    }
    pub(in crate::check) fn content_inputs(&self, root: usize) -> bool {
        self.any_reachable(root, |seeds, edges| {
            edges.iter().any(|edge| matches!(edge.op, Op::Read { .. }))
                || seeds.content_inputs()
        })
    }
    pub(in crate::check) fn pending(&self, root: usize) -> bool {
        self.any_reachable(root, |seeds, _| {
            seeds.pending() || seeds.sources.iter().any(|source| {
                matches!(source, Origin::Relation(..) | Origin::Element { .. } | Origin::Projection { .. })
                    || matches!(source, Origin::Position(position) if matches!(
                        position.root, address::Root::Derived(_) | address::Root::Resource { .. }
                            | address::Root::Dataset { .. } | address::Root::External(address::Identity::Storage(_))
                    ))
            })
        })
    }
    fn project(self: &Arc<Self>, root: usize, op: Op) -> Borrow {
        let edges = self.node_edges(root);
        if matches!(op, Op::Resources | Op::Owners)
            && self.node_seeds(root).empty()
            && edges.len() == 1
            && edges[0].op == op
            && edges[0].when.condition().boolean_constant() == Some(true)
        {
            return Borrow::source(Origin::Relation(Arc::clone(self), root));
        }

        let edge = Edge { from: root, op, when: RelationPath::Guard(bounds::Clause::default()) };
        if let Some(id) = (0..self.node_count()).find(|&id| {
            self.node_seeds(id).empty() && self.node_edges(id) == std::slice::from_ref(&edge)
        }) {
            return Borrow::source(Origin::Relation(Arc::clone(self), id));
        }

        let tail_seed = Borrow::default();
        let tail_node = RelationNode {
            edges: ptr::from_ref(&edge).cast_mut().cast(), edge_count: 1, edge_cap: 1, is_variable: 0, _pad: 0,
        };
        let view = RelationStoreView {
            base: &self.store, tail_seeds: ptr::from_ref(&tail_seed).cast(),
            tail_nodes: &tail_node, tail_count: 1, residual_nodes: ptr::null(),
            residual_writes: ptr::null(), host: RESIDUAL_HOST,
        };
        let (graph, root) = select_view(&view, self, self.node_count(), RelationValues::Unchanged);
        Borrow::source(Origin::Relation(Arc::new(graph), root))
    }
    pub(in crate::check) fn resources(self: &Arc<Self>, root: usize) -> Borrow {
        self.project(root, Op::Resources)
    }
    pub(in crate::check) fn owners(self: &Arc<Self>, root: usize) -> Borrow {
        self.project(root, Op::Owners)
    }
    pub(in crate::check) fn select(self: &Arc<Self>, root: usize, indices: &[Option<bounds::Selector>]) -> Borrow {
        self.project(root, Op::Select(indices.to_vec()))
    }
    pub(in crate::check) fn seed_borrows(&self, root: usize) -> Vec<&Borrow> {
        self.reachable(root).nodes().iter().map(|&id| self.node_seeds(id)).collect()
    }
    fn selected(&self, root: usize, values: RelationValues<'_>) -> (Self, usize) {
        let view = RelationStoreView {
            base: &self.store, tail_seeds: ptr::null(), tail_nodes: ptr::null(),
            tail_count: 0, residual_nodes: ptr::null(), residual_writes: ptr::null(), host: RESIDUAL_HOST,
        };
        select_view(&view, self, root, values)
    }
    pub(in crate::check) fn at_call(&self, root: usize, values: &BTreeMap<ValueIdentity, bounds::Proof>) -> (Self, usize) {
        let guards = bounds::RelationGuards::borrowed(values);
        self.selected(root, RelationValues::Arguments(&guards))
    }

    pub(in crate::check) fn substitute_values(&self, root: usize, values: &BTreeMap<ValueIdentity, bounds::Proof>) -> (Self, usize) {
        let guards = bounds::RelationGuards::borrowed(values);
        self.selected(root, RelationValues::Substitution(&guards))
    }

    pub(in crate::check) fn output_bound(&self, root: usize, values: &bounds::OutputBindings) -> (Self, usize) {
        self.selected(root, RelationValues::Outputs(values))
    }

    pub(super) fn canonical(
        &self, root: usize, function: &Function, exposed: &BTreeMap<Origin, Borrow>,
        guards: &bounds::PublicGuards<'_>,
    ) -> (Self, usize) {
        let input_parameters = || residency::input_parameters(&function.parameters, function.input_width);
        let relation = guards.relation(input_parameters);
        let local;
        let parameters = match relation {
            Some(scope) => &scope.bindings,
            None => {
                local = input_parameters();
                &local
            }
        };
        let public = PublicRelationValues { function, exposed, guards, relation, parameters };
        let (graph, root) = self.selected(root, RelationValues::Public(&public));
        graph.minimize(root)
    }
    fn private(&self, source: &Origin) -> bool {
        Borrow::source_visibility(source, self) == BorrowVisibility::Local
    }
    fn residual(&self, query: &Query<'_>, schedule_flags: &[u8]) -> ResidualRelation {
        let plan = unsafe {
            store_plan_project_return(
                &self.store, ptr::from_ref(query).cast(), schedule_flags.as_ptr(),
                walk_captured_edge, keep_residual_target,
            )
        };
        let mut result = ResidualRelation::default();
        if plan.node_actions.count != 0 {
            for (id, &action) in unsafe { std::slice::from_raw_parts(plan.node_actions.data.cast::<u8>(), plan.node_actions.count) }.iter().enumerate() {
                let mut patch = (action & 1 != 0).then(|| query.local_definition(id)).flatten();
                if patch.is_none() && self.node_seeds(id).sources.iter().any(|source| self.private(source)) {
                    patch = Some(ResidualNode { seeds: self.node_seeds(id).clone(), edges: None });
                }
                if let Some(node) = &mut patch { node.seeds.retain_sources(|source| !self.private(source)); }
                if let Some(node) = patch { result.nodes.insert(id, node); }
                if (action & 2) != 0 { publish_residual_sources(query, &mut result.nodes, id, false); }
            }
        }
        result.writes = unsafe { residual_writes_build(&self.store, plan.writes) };
        if plan.fields.count != 0 {
            for &id in unsafe { std::slice::from_raw_parts(plan.fields.data.cast::<usize>(), plan.fields.count) } {
                publish_residual_sources(query, &mut result.nodes, id, true);
            }
        }
        unsafe { drop_residual_plan(plan) };
        result
    }
    fn rebind<'r>(&self, value: &Borrow, residual: &impl Fn() -> &'r ResidualRelation) -> Borrow {
        value.map_sources(|source|match source{
            Origin::Relation(graph, root) if self.extension(&graph) => {
                let base_nodes = self.node_count();
                let tail_count = graph.node_count() - base_nodes;
                let residual = residual();
                let view = RelationStoreView {
                    base: &self.store,
                    tail_seeds: if tail_count == 0 { ptr::null() } else { unsafe { graph.store.seeds.cast::<Borrow>().add(base_nodes).cast() } },
                    tail_nodes: if tail_count == 0 { ptr::null() } else { unsafe { graph.store.nodes.add(base_nodes) } },
                    tail_count,
                    residual_nodes: ptr::from_ref(&residual.nodes).cast(),
                    residual_writes: &residual.writes,
                    host: RESIDUAL_HOST,
                };
                let (selected, root) = select_view(&view, self, root, RelationValues::Unchanged);
                let (selected, root) = selected.minimize(root);
                Borrow::source(Origin::Relation(Arc::new(selected), root))
            },
            Origin::Element{parent,fields,index}=>Borrow::selected_element(self.rebind(&parent,residual),fields,index),
            Origin::Projection{parent,fields}=>Borrow::projection(self.rebind(&parent,residual),fields),
            Origin::Position(p)=>p.map_borrows(|b|self.rebind(b,residual)).normalize(),
            Origin::Contents{origin,word}=>Borrow::source(Origin::Contents{origin:Arc::new(origin.map_borrows(|b|self.rebind(b,residual))),word}),
            other=>Borrow::source(other),
        })
    }
    pub(super) fn solve(self: &Arc<Self>, root: usize, evaluation: &mut BorrowEvaluation<'_>) -> Borrow {
        let loop_scopes = self.inputs.iter().filter_map(|(input, &node)| {
            evaluation.function.history.get(&input.level).map(|history| (node, (input.level, history)))
        }).collect::<BTreeMap<_, _>>();
        let plan = self.evaluation_graph(Some(root));
        let mut solve = RelationSolve {
            root, graph: self, evaluation, loop_scopes, plan: &plan,
        };
        solve.run();
        let query = Query { graph: self, values: plan.values() };
        let value = query.node(root);
        let residual = std::cell::OnceCell::new();
        self.rebind(value, &|| residual.get_or_init(|| self.residual(&query, plan.flags())))
    }
}
#[repr(C)]
struct RoundEdges {
    before: Borrowed,
    after: Borrowed,
    stride: usize,
    condition: usize,
}

impl RoundEdges {
    fn borrow(before: &Edges<Origin>, after: &Edges<Origin>) -> Self {
        let before = BorrowEdgeGroup::from(before);
        let after = BorrowEdgeGroup::from(after);
        let (tree, stride) = before.traversal();
        Self { before: tree, after: after.traversal().0, stride, condition: before.condition_offset() }
    }

    unsafe extern "C" fn same_source(left: Borrowed, right: Borrowed) -> u32 {
        u32::from(unsafe { *left.cast::<Origin>() == *right.cast::<Origin>() })
    }
}

#[repr(C)]
struct RoundPathPair<'a> {
    before: &'a bounds::Clause,
    after: &'a bounds::Clause,
}

#[repr(C)]
struct PathCollection {
    pairs: WalkSlice,
    matched: u32,
}

pub(super) fn equivalent_output_paths(
    worker: &crate::compiler::Worker, before: &Outputs, after: &Outputs,
) -> std::io::Result<bool> {
    let edges: Vec<_> = after.iter()
        .map(|(output, value)| RoundEdges::borrow(&before[output].sources, &value.sources)).collect();
    let collected = unsafe { collect_relation_paths(WalkSlice::of(&edges), RoundEdges::same_source) };
    if collected.matched == 0 { return Ok(false); }
    let work = if collected.pairs.count == 0 { &[] }
        else { unsafe { std::slice::from_raw_parts(collected.pairs.data.cast::<RoundPathPair>(), collected.pairs.count) } };
    let result = match crate::parallel::try_map(worker, work, |_| (), |_, pair| {
        pair.after.equivalent(pair.before).then_some(()).ok_or(())
    }) {
        Ok(_) => Ok(true),
        Err(crate::parallel::Error::Work(())) => Ok(false),
        Err(crate::parallel::Error::Resource(error)) => Err(error),
    };
    unsafe { drop_relation_paths(collected.pairs) };
    result
}

unsafe extern "C" {
    #[link_name = "bootstrap.compiled_relation::collect_relation_paths"]
    fn collect_relation_paths(
        edges: WalkSlice, same_source: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
    ) -> PathCollection;
    #[link_name = "bootstrap.compiled_relation::drop_relation_paths"]
    fn drop_relation_paths(pairs: WalkSlice);
    #[link_name = "bootstrap.condition_topology::equivalent"]
    fn equivalent_path(left: &bounds::Clause, right: &bounds::Clause) -> u32;
    #[link_name = "bootstrap.compiled_relation::solve_relation"]
    fn solve_relation(
        context: Slot, schedule: EvaluationPlan, source_stride: usize, source_condition: usize,
        evaluate: unsafe extern "C" fn(Slot, usize, u32, Slot),
        observe: unsafe extern "C" fn(Slot, usize, usize, usize),
        same_source: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
        equivalent_path: unsafe extern "C" fn(&bounds::Clause, &bounds::Clause) -> u32,
        release: unsafe extern "C" fn(Slot),
    );
}

struct RelationSolve<'graph, 'scope> {
    root: usize,
    graph: &'graph Arc<Graph>,
    evaluation: &'scope BorrowEvaluation<'scope>,
    loop_scopes: BTreeMap<usize, (usize, &'scope LoopHistory)>,
    plan: &'scope EvaluationGraph,
}

impl RelationSolve<'_, '_> {
    fn run(&mut self) {
        let sources = BorrowEdgeGroup::from(&Borrow::default().sources);
        let plan = self.plan.0;
        unsafe {
            solve_relation(
                ptr::from_mut(self).cast(), plan, sources.traversal().1, sources.condition_offset(),
                Self::evaluate, Self::observe, RoundEdges::same_source, equivalent_path,
                relation_wire::release_value::<Borrow>,
            );
        }
    }

    unsafe extern "C" fn evaluate(context: Slot, id: usize, input: u32, destination: Slot) {
        let solve = unsafe { &mut *context.cast::<Self>() };
        let value = solve.definition(id, input);
        unsafe { destination.cast::<Borrow>().write(value) };
    }

    fn definition(&mut self, id: usize, input: u32) -> Borrow {
        let evaluation = self.evaluation;
        let values = self.plan.values();
        let query = Query { graph: self.graph, values };
        let mut value = query.definition(id, evaluation.function);
        if input != 0 && let Some((level, history)) = self.loop_scopes.get(&id) {
            // A carried source can come from any earlier iteration.
            let bindings = bounds::Clause::scalar_identities(value.sources.paths()).into_iter()
                .filter(|identity| !match identity {
                    ValueIdentity::Register(reg) | ValueIdentity::TaskControl(reg)
                    | ValueIdentity::TaskCompletion(reg, _) => history.registers.contains(reg),
                    ValueIdentity::MemoryValue(memory, _) => history.uses.contains(memory),
                    ValueIdentity::LoopValue(scope, _) => scope == level || evaluation.function.history.get(scope)
                        .is_some_and(|inner| inner.registers.start >= history.registers.start
                            && inner.registers.end <= history.registers.end),
                    _ => false,
                })
                .map(|identity| (identity, bounds::Proof::default().with_identity(identity)))
                .collect();
            value = value.guards_at_call(&bindings);
        }
        value
    }

    unsafe extern "C" fn observe(context: Slot, resolved: usize, previous: usize, active: usize) {
        let solve = unsafe { &*context.cast::<Self>() };
        if let Some(observe) = &solve.evaluation.known.observe {
            use crate::compiler::{AnalysisStorage, BorrowSolveStorage};
            observe(solve.evaluation.state.name, BorrowSolveStorage::Relation {
                root: solve.root,
                nodes: AnalysisStorage::entries::<(), Borrow>(solve.graph.node_count(), Some(solve.graph.store.node_cap)),
                frames: AnalysisStorage::entries::<(), relation_wire::RelationFrame>(solve.graph.frame_count(), Some(solve.graph.store.frame_cap)),
                resolved: AnalysisStorage::entries::<(), Borrow>(resolved, Some(solve.plan.0.value_count)),
                previous_inputs: AnalysisStorage::entries::<(), Borrow>(previous, None),
                next_inputs: AnalysisStorage::entries::<usize, Borrow>(active, Some(previous)),
            });
        }
    }

}

#[derive(Default)]
struct ResidualRelation {
    nodes: BTreeMap<usize, ResidualNode>,
    writes: ResidualWrites,
}

struct ResidualNode {
    seeds: Borrow,
    edges: Option<Vec<Edge>>,
}

#[repr(C)]
struct ResidualPlan { node_actions: WalkSlice, writes: WalkSlice, fields: WalkSlice }

unsafe extern "C" {
    #[link_name = "bootstrap.compiled_relation::drop_residual_plan"]
    fn drop_residual_plan(plan: ResidualPlan);
}

unsafe extern "C" fn keep_residual_target(context: Borrowed, target: usize) -> u32 {
    let query = unsafe { &*context.cast::<Query<'_>>() };
    u32::from(query.node(target).sources.entries()
        .any(|(source, when)| when.possible() && !query.graph.private(source)))
}

fn publish_residual_sources(query: &Query<'_>, nodes: &mut BTreeMap<usize, ResidualNode>, id: usize, local: bool) {
    let mut selection = ResidualSources { graph: query.graph, nodes, id, local };
    query.node(id).sources.union_selected(&mut selection, ResidualSources::accept, ResidualSources::destination);
}

struct ResidualSources<'a> { graph: &'a Graph, nodes: &'a mut BTreeMap<usize, ResidualNode>, id: usize, local: bool }

impl ResidualSources<'_> {
    unsafe extern "C" fn accept(context: Slot, source: *const Origin) -> u32 {
        let selection = context.cast::<Self>();
        let (graph, local) = unsafe { ((*selection).graph, (*selection).local) };
        let expected = if local { BorrowVisibility::Local } else { BorrowVisibility::Public };
        u32::from(Borrow::source_visibility(unsafe { &*source }, graph) == expected)
    }

    unsafe extern "C" fn destination(context: Slot) -> Slot {
        let selection = unsafe { &mut *context.cast::<Self>() };
        let (graph, id) = (selection.graph, selection.id);
        selection.nodes.entry(id).or_insert_with(|| ResidualNode { seeds: graph.node_seeds(id).clone(), edges: None })
            .seeds.sources.tree_address()
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::first_initial_edge"]
    fn first_initial_edge(edges: WalkSlice, edge_stride: usize, edge_op: usize) -> usize;

    #[link_name = "bootstrap.relation_order::initial_edge_indices"]
    fn initial_edge_indices(edges: WalkSlice, edge_stride: usize, edge_op: usize) -> WalkSlice;
}

enum InitialEdges<'a> {
    Relation(&'a mut Vec<Edge>),
    Values(&'a mut Vec<(usize, bounds::Clause)>),
}

struct InitialOutput<'a> {
    sources: &'a mut view::Edges<Origin>,
    edges: InitialEdges<'a>,
}

#[repr(u32)]
enum ReadReplayCoverage { Disjoint, Partial, Complete, Delayed }

#[repr(C)]
struct ReadReplayField {
    value: usize,
    coverage: ReadReplayCoverage,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::replay_initial_write"]
    fn replay_initial_write(
        context: Slot, path: &bounds::Clause, targets: BorrowEdgeGroup, fields: WalkSlice,
        when: &bounds::Condition, earlier: *mut bounds::Condition, publish: u32,
        target: unsafe extern "C" fn(Slot, &Origin, u32) -> u32,
        field: unsafe extern "C" fn(Slot, Borrowed, usize, &bounds::Clause) -> ReadReplayField,
        emit: unsafe extern "C" fn(Slot, usize, &bounds::Clause),
        query: unsafe extern "C" fn(&bounds::Clause) -> u32,
    ) -> u32;
}

struct InitialReplay<'a, 'g, 'out> {
    edge: &'a Edge,
    query: &'a Query<'g>,
    origin: &'a address::Origin,
    position: Option<&'a Position>,
    output: Option<InitialOutput<'out>>,
    target: Option<ContentWrite<'a>>,
    earlier: bounds::Condition,
    execution: Option<Cow<'a, bounds::Condition>>,
}

impl InitialReplay<'_, '_, '_> {
    fn write(&mut self, write: &Write) -> u32 {
        let fields = WalkSlice::optional(write.fields());
        let targets = (&self.query.node(write.target).sources).into();
        let path = self.edge.when.path();
        let publish = u32::from(self.output.is_some());
        // The synchronous B visitor borrows both path handles and the original target tree.
        let earlier = ptr::from_mut(&mut self.earlier);
        let decision = unsafe {
            replay_initial_write(
                ptr::from_mut(self).cast(), path, targets, fields, &write.when, earlier, publish,
                Self::target, Self::field, Self::emit, bounds::condition_query,
            )
        };
        self.target = None;
        decision
    }

    unsafe extern "C" fn target(context: Slot, target: &Origin, opaque: u32) -> u32 {
        let replay = unsafe { &mut *context.cast::<Self>() };
        let Origin::Position(target) = target else { return 0; };
        if target.symbolic_input() && !target.has_local() { return 0; }
        if opaque != 0 {
            let effect = address::MemoryEffect::of(
                &Borrow::source(Origin::Position(target.clone())), super::super::Access::Write, None,
            );
            u32::from(effect.written_bytes(replay.position.unwrap(), Scalar::U64, None) != 0)
        } else {
            // The source row is borrowed from the graph until this write's visit returns.
            let target = unsafe { &*ptr::from_ref(target) };
            replay.target = Some(ContentWrite::new(Some((replay.origin, 0)), replay.position, target));
            1
        }
    }

    unsafe extern "C" fn field(context: Slot, fields: Borrowed, index: usize, selected: &bounds::Clause) -> ReadReplayField {
        let replay = unsafe { &*context.cast::<Self>() };
        let WriteField { word, value } = unsafe { *fields.cast::<WriteField>().add(index) };
        // B visits the fields only after the target callback provided a position.
        let target = unsafe { replay.target.as_ref().unwrap_unchecked() };
        let coverage = match target.overlap(word, selected) {
            Some(true) => ReadReplayCoverage::Complete,
            Some(false) => ReadReplayCoverage::Partial,
            None => ReadReplayCoverage::Disjoint,
        };
        ReadReplayField { value, coverage }
    }

    unsafe extern "C" fn emit(context: Slot, value: usize, selected: &bounds::Clause) {
        let replay = unsafe { &mut *context.cast::<Self>() };
        // The history writer publishes only when an output was supplied.
        let output = unsafe { replay.output.as_mut().unwrap_unchecked() };
        if value == usize::MAX {
            output.sources.union_when(Origin::External, &replay.earlier.assume(selected, true));
        } else {
            match &mut output.edges {
                InitialEdges::Relation(edges) => {
                    let visible = replay.earlier.clone().logical(bounds::Condition::guard(selected.clone()), false);
                    let execution = replay.execution.get_or_insert_with(|| replay.edge.when.condition());
                    let when = RelationPath::Cases(bounds::Condition::paths(
                        visible.assume(&bounds::Clause::default(), true),
                        bounds::Clause::either(
                            &visible.assume(&bounds::Clause::default(), false),
                            &execution.assume(&bounds::Clause::default(), false),
                        ),
                    ));
                    edges.push(Edge { from: value, op: Op::Identity, when });
                }
                InitialEdges::Values(values) => {
                    values.push((value, bounds::Clause::both(replay.earlier.path(true), selected)));
                }
            }
        }
    }

}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::replay_content_write"]
    fn replay_content_write(
        context: Slot, path: &bounds::Clause, when: &bounds::Condition, targets: BorrowEdgeGroup, fields: WalkSlice,
        bound: unsafe extern "C" fn(Slot) -> u32,
        target: unsafe extern "C" fn(Slot, &Origin, &bounds::Clause, u32) -> u32,
        field: unsafe extern "C" fn(Slot, Borrowed, usize, *const bounds::Clause) -> ReadReplayField,
        add: unsafe extern "C" fn(Slot, usize, *const bounds::Clause) -> u32,
        publish: unsafe extern "C" fn(Slot, *const bounds::Clause, u32),
        query: unsafe extern "C" fn(&bounds::Clause) -> u32,
    ) -> u32;
}

type HistoryLocation<'g> = (usize, &'g address::Origin, u32);

struct ReadHistory<'a, 'g> {
    query: &'a Query<'g>,
    location: &'a std::cell::OnceCell<Option<HistoryLocation<'g>>>,
    from: usize,
    origin: &'a address::Origin,
    word: u32,
    position: Option<&'a Position>,
    path: &'a bounds::Clause,
    sources: &'a mut Edges<Origin>,
    earlier: Option<bounds::Clause>,
    delayed: bool,
}

impl ReadHistory<'_, '_> {
    fn write(&mut self, write: &Write) -> u32 {
        let fields = WalkSlice::optional(write.fields());
        let targets = (&self.query.node(write.target).sources).into();
        let path = self.path;
        let mut replay = ReadHistoryWrite {
            read: self, write, bound: None, target: None, incoming: Edges::default(),
        };
        unsafe {
            replay_content_write(
                ptr::from_mut(&mut replay).cast(), path, &write.when, targets, fields,
                ReadHistoryWrite::bound, ReadHistoryWrite::target,
                ReadHistoryWrite::field, ReadHistoryWrite::add, ReadHistoryWrite::publish,
                bounds::condition_query,
            )
        }
    }
}

struct ReadHistoryWrite<'a, 'r, 'g> {
    read: &'a mut ReadHistory<'r, 'g>,
    write: &'a Write,
    bound: Option<(&'g address::Origin, u32)>,
    target: Option<ContentWrite<'r>>,
    incoming: Edges<Origin>,
}

impl ReadHistoryWrite<'_, '_, '_> {

    unsafe extern "C" fn bound(context: Slot) -> u32 {
        let replay = unsafe { &mut *context.cast::<Self>() };
        let read = &*replay.read;
        let query = read.query;
        let candidate = read.location.get_or_init(|| {
            let (binding, origin) = query.location(read.from)?;
            Some((binding, origin, content_word(origin, read.word)?))
        });
        let Some((read_binding, origin, word)) = *candidate else { return 0; };
        let Some((write_binding, target)) = query.location(replay.write.target) else { return 0; };
        let graph = query.graph;
        let same_binding = read_binding == write_binding
            || (!graph.is_variable(read_binding) && !graph.is_variable(write_binding)
                && graph.node_seeds(read_binding) == graph.node_seeds(write_binding)
                && graph.node_edges(read_binding) == graph.node_edges(write_binding));
        if same_binding && origin.root == target.root && origin.base == target.base {
            replay.bound = Some((target, word));
            1
        } else {
            0
        }
    }

    unsafe extern "C" fn target(context: Slot, source: &Origin, selected: &bounds::Clause, opaque: u32) -> u32 {
        let replay = unsafe { &mut *context.cast::<Self>() };
        let Origin::Position(target) = source else { return 0; };
        if opaque == 0 {
            // The source row is borrowed for the whole write's traversal.
            let target = unsafe { &*ptr::from_ref(target) };
            replay.target = Some(ContentWrite::new(Some((replay.read.origin, replay.read.word)), replay.read.position, target));
            1
        } else {
            u32::from(replay.read.position.is_some_and(|position| {
                let source = Borrow::source(Origin::Position(target.clone())).restricted(selected);
                address::MemoryEffect::of(&source, super::super::Access::Write, None)
                    .written_bytes(position, Scalar::U64, None) != 0
            }))
        }
    }

    unsafe extern "C" fn field(context: Slot, fields: Borrowed, index: usize, selected: *const bounds::Clause) -> ReadReplayField {
        let replay = unsafe { &*context.cast::<Self>() };
        let WriteField { word, value } = unsafe { *fields.cast::<WriteField>().add(index) };
        let coverage = if let Some(selected) = unsafe { selected.as_ref() } {
            let target = unsafe { replay.target.as_ref().unwrap_unchecked() };
            match target.overlap(word, selected) {
                Some(true) => ReadReplayCoverage::Complete,
                Some(false) => ReadReplayCoverage::Partial,
                None if replay.read.origin.symbolic_input() || target.target.symbolic_input()
                    || matches!(replay.read.origin.root, address::Root::Parameter(_))
                    || matches!(target.target.root, address::Root::Parameter(_)) => ReadReplayCoverage::Delayed,
                None => ReadReplayCoverage::Disjoint,
            }
        } else {
            let (target, read_word) = unsafe { replay.bound.unwrap_unchecked() };
            if content_word(target, word) == Some(read_word) {
                ReadReplayCoverage::Complete
            } else {
                ReadReplayCoverage::Disjoint
            }
        };
        ReadReplayField { value, coverage }
    }

    unsafe extern "C" fn add(context: Slot, value: usize, path: *const bounds::Clause) -> u32 {
        let replay = unsafe { &mut *context.cast::<Self>() };
        let path = unsafe { path.as_ref() };
        if value == usize::MAX {
            // Opaque writes always carry the selected target path.
            replay.incoming.union_when(Origin::External, unsafe { path.unwrap_unchecked() });
        } else {
            let value = replay.read.query.node(value);
            if value.empty() { return 0; }
            if let Some(path) = path {
                replay.incoming.union_restricted(&value.sources, path);
            } else {
                replay.incoming.union(&value.sources);
            }
        }
        1
    }

    unsafe extern "C" fn publish(context: Slot, miss_path: *const bounds::Clause, delayed: u32) {
        let replay = unsafe { &mut *context.cast::<Self>() };
        replay.read.delayed |= delayed != 0;
        let (written, unwritten) = if let Some(miss_path) = unsafe { miss_path.as_ref() } {
            // The incoming sources already have their selected write paths.
            (None, miss_path)
        } else {
            (Some(replay.write.when.path(true)), replay.write.when.path(false))
        };
        let read = &mut *replay.read;
        read.sources.record_read_write(&mut replay.incoming, written, unwritten, &mut read.earlier);
    }
}

struct Query<'g> {
    graph: &'g Arc<Graph>,
    values: PlanValues<'g>,
}
impl<'g> Query<'g> {
    fn node(&self, id: usize) -> &Borrow {
        self.values.value(id)
    }

    fn definition(&self, id: usize, function: &Function) -> Borrow {
        let mut sources = self.graph.node_seeds(id).sources.clone();
        let node_edges = self.graph.node_edges(id);
        let initial = unsafe {
            initial_edge_indices(WalkSlice::of(node_edges), size_of::<Edge>(), std::mem::offset_of!(Edge, op))
        };
        let (mut spans, mut values) = (Vec::new(), Vec::new());
        if initial.count != 0 {
            for &index in unsafe { std::slice::from_raw_parts(initial.data.cast::<usize>(), initial.count) } {
                let edge = &node_edges[index];
                if let Op::Initial { origin, frame } = &edge.op {
                    let output = InitialOutput { sources: &mut sources, edges: InitialEdges::Values(&mut values) };
                    self.replay_initial(edge, origin, *frame, Some(output));
                    spans.push(BorrowExpansion { edge: index, end: values.len() });
                }
            }
            unsafe { drop_relation_slice(initial) };
        }
        sources.merge_evaluated(node_edges.len(), &spans, |index, expanded| {
            if expanded {
                let (from, path) = &values[index];
                return (path, Cow::Borrowed(self.node(*from)));
            }
            let edge = &node_edges[index];
            let from = self.node(edge.from);
            (edge.when.path(), self.apply(id, edge.from, &edge.op, from, function))
        });
        Borrow { sources, ..Borrow::default() }
    }
    fn deferred(&self,id:usize)->Borrow{Borrow::source(Origin::Relation(Arc::clone(self.graph),id))}
    fn apply<'a>(
        &self, id: usize, from_id: usize, op: &Op, from: &'a Borrow, function: &Function,
    ) -> Cow<'a, Borrow> {
        let value = match op {
            Op::Identity => return Cow::Borrowed(from),
            Op::Read { word, epoch, frame } => self.read(id, from_id, from, *word, epoch, *frame, function),
            Op::Resources => from.resources(),
            Op::Owners => from.owners(),
            Op::Select(indices) => from.map_sources(|source| Borrow::source(source).select_elements(indices)),
            Op::Element { fields, index } => from.map_sources(|source| {
                Borrow::selected_element(Borrow::source(source), fields.clone(), *index)
            }),
            Op::Projection(fields) => from.map_sources(|source| {
                Borrow::projection(Borrow::source(source), fields.clone())
            }),
            Op::Position(position) => from.map_sources(|source| {
                position.map_borrows(|_| Borrow::source(source)).normalize()
            }),
            Op::Initial { .. } => from.map_sources(|_| Borrow::default()),
        };
        Cow::Owned(value)
    }

    fn replay_writes<F: FnMut(&Write) -> u32>(&self, frame: Option<usize>, mut write: F) -> bool {
        unsafe extern "C" fn visit<F: FnMut(&Write) -> u32>(context: Slot, writes: Borrowed, index: usize) -> u32 {
            let write = unsafe { &*writes.cast::<Write>().add(index) };
            (unsafe { &mut *context.cast::<F>() })(write)
        }
        unsafe {
            store_replay_writes(&self.graph.store, ptr::from_mut(&mut write).cast(),
                frame.unwrap_or(usize::MAX), visit::<F>) != 0
        }
    }

    fn local_definition(&self, id: usize) -> Option<ResidualNode> {
        let orig_edges = self.graph.node_edges(id);
        let first = unsafe {
            first_initial_edge(WalkSlice::of(orig_edges), size_of::<Edge>(), std::mem::offset_of!(Edge, op))
        };
        if first == usize::MAX { return None; }
        let mut seeds = self.graph.node_seeds(id).clone();
        let mut edges = Vec::with_capacity(orig_edges.len());
        edges.extend_from_slice(&orig_edges[..first]);
        for edge in &orig_edges[first..] {
            match &edge.op {
                Op::Initial { origin, frame } => {
                    let output = InitialOutput {
                        sources: &mut seeds.sources,
                        edges: InitialEdges::Relation(&mut edges),
                    };
                    self.replay_initial(edge, origin, *frame, Some(output));
                }
                _ => edges.push(edge.clone()),
            }
        }
        Some(ResidualNode { seeds, edges: Some(edges) })
    }

    fn replay_initial(
        &self, edge: &Edge, origin: &address::Origin, frame: Option<usize>, output: Option<InitialOutput<'_>>,
    ) -> bool {
        let position = content_position(origin, 0);
        let mut replay = InitialReplay {
            edge, query: self, origin, position: position.as_ref(), output,
            target: None, earlier: bounds::Condition::constant(true), execution: None,
        };
        let complete = self.replay_writes(frame, |write| replay.write(write));
        if let Some(output) = replay.output {
            match output.edges {
                InitialEdges::Relation(edges) => {
                    let execution = replay.execution.unwrap_or_else(|| edge.when.condition());
                    let when = RelationPath::Cases(replay.earlier.logical(execution.into_owned(), false));
                    edges.push(Edge { from: edge.from, op: Op::Identity, when });
                }
                InitialEdges::Values(values) => {
                    values.push((edge.from, bounds::Clause::both(replay.earlier.path(true), edge.when.path())));
                }
            }
        }
        complete
    }

    unsafe extern "C" fn binding_next(context: Borrowed, id: usize) -> usize {
        let query = unsafe { &*context.cast::<Self>() };
        let Some(edge) = query.graph.forwarding_edge(id) else {
            return usize::MAX;
        };
        match &edge.op {
            Op::Identity => edge.from,
            Op::Initial { origin, frame } if query.replay_initial(edge, origin, *frame, None) => edge.from,
            _ => usize::MAX,
        }
    }

    fn binding(&self, id: usize) -> usize {
        unsafe { resolve_identity_binding(ptr::from_ref(self).cast(), id, Self::binding_next) }
    }

    fn location(&self, id: usize) -> Option<(usize, &'g address::Origin)> {
        let edge = self.graph.unseeded_edge(self.binding(id))?;
        let Op::Position(origin) = &edge.op else {
            return None;
        };
        Some((self.binding(edge.from), origin))
    }

    fn read(
        &self, id: usize, from_id: usize, from: &Borrow, word: u32, epoch: &Epoch, frame: Option<usize>,
        function: &Function,
    ) -> Borrow {
        let location = std::cell::OnceCell::new();
        from.replay_reads(|source, path, sources| {
            let Origin::Position(origin) = source else { return; };
            let position = content_position(origin, word);
            let mut history = ReadHistory {
                query: self, location: &location, from: from_id, origin, word, position: position.as_ref(),
                path, sources, earlier: None, delayed: false,
            };
            if !self.replay_writes(frame, |write| history.write(write)) {
                *history.sources = Edges::default();
                return;
            }
            let ReadHistory { sources, earlier, delayed, .. } = history;
            if delayed {
                *sources = self.deferred(id).sources;
                return;
            }
            let initial = if earlier.as_ref().is_some_and(|path| !path.possible()) {
                Edges::default()
            } else {
                if origin.symbolic_input() {
                    *sources = self.deferred(id).sources;
                    return;
                }
                let initial = match epoch {
                    Epoch::Input => None,
                    Epoch::Local { memory, snapshots, captures, .. } => snapshots.as_ref().and_then(|snapshots| {
                        AddressCaptures::collect(CaptureLookup::Plan(self, captures), origin, word, position.as_ref(),
                            &function.uses[*memory].path, snapshots)
                    }),
                };
                let base = initial.unwrap_or_else(|| input_contents(origin, word));
                if base.sources.iter().any(|source| matches!(source, Origin::Contents { .. })) {
                    *sources = self.deferred(id).sources;
                    return;
                }
                base.sources
            };
            sources.finish_read_history(initial, earlier);
        })
    }
}

// Physical construction for the original public contract wire.
