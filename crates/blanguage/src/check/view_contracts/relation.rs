use super::*;
use crate::codec::contracts::relation::WalkEdge;
use bounds::RelationPath;
use crate::codec::contracts::relation::{
    self as relation_wire, CompiledEpoch, EvaluationPlan, Frame, PlanNode, RelationSource, WalkFrame,
    WalkLimits, WalkSlice, Write, prepare_relation_plan, release_relation_plan, walk_edge, walk_field, walk_write,
};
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
type Node = relation_wire::Node<Borrow, address::Origin, Epoch>;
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

impl RelationSource {
    const GRAPH: Self = Self {
        edges: walk_edges, edge: walk_captured_edge, frame: walk_frame, write: walk_write, field: walk_field,
    };
    const WITHOUT_LOCAL_CAPTURES: Self = Self { edge: walk_edge::<address::Origin, Epoch>, ..Self::GRAPH };
}

unsafe extern "C" {
    #[link_name = "bootstrap.compiled_relation::match_relation"]
    fn match_relation(
        graph: Borrowed, context: Slot, limits: WalkLimits, root: usize, feedback: u32,
        source: RelationSource, accept: unsafe extern "C" fn(Borrowed, Slot, usize) -> u32,
    ) -> u32;
    #[link_name = "bootstrap.compiled_relation::reachable_relation"]
    fn reachable_relation(
        graph: Borrowed, limits: WalkLimits, root: usize, source: RelationSource, with_frames: u32,
    ) -> RelationSelection;
    #[link_name = "bootstrap.compiled_relation::release_reachable"]
    fn release_reachable(selection: RelationSelection);
}

struct Reachable(RelationSelection);

impl Reachable {
    fn nodes(&self) -> &[usize] {
        // A reachable selection contains its root and owns this storage.
        unsafe { std::slice::from_raw_parts(self.0.nodes.data.cast(), self.0.nodes.count) }
    }
}

impl Drop for Reachable {
    fn drop(&mut self) {
        unsafe { release_reachable(self.0) };
    }
}

#[derive(Clone, Copy)]
struct RelationView<'g> {
    base: &'g Graph,
    tail: &'g [Node],
    residual: Option<&'g ResidualRelation>,
}

struct RelationNode<'g> {
    seeds: &'g Borrow,
    edges: &'g [Edge],
}

impl<'g> RelationView<'g> {
    fn node(self, id: usize) -> RelationNode<'g> {
        if id >= self.base.nodes.len() {
            let node = &self.tail[id - self.base.nodes.len()];
            return RelationNode { seeds: &node.seeds, edges: &node.edges };
        }
        let original = &self.base.nodes[id];
        match self.residual.and_then(|residual| residual.nodes.get(&id)) {
            Some(node) => RelationNode {
                seeds: &node.seeds,
                edges: node.edges.as_deref().unwrap_or(&original.edges),
            },
            None => RelationNode { seeds: &original.seeds, edges: &original.edges },
        }
    }

    fn limits(self) -> WalkLimits {
        WalkLimits { nodes: self.base.nodes.len() + self.tail.len(), frames: self.base.frames.len() }
    }

    fn reachable(self, root: usize, with_frames: bool) -> Reachable {
        Reachable(unsafe {
            reachable_relation(ptr::from_ref(&self).cast(), self.limits(), root, RelationSource::GRAPH, u32::from(with_frames))
        })
    }

    fn matches<F: FnMut(RelationNode<'g>) -> bool>(self, root: usize, feedback: bool, mut accepts: F) -> bool {
        unsafe extern "C" fn accept<'g, F: FnMut(RelationNode<'g>) -> bool>(
            graph: Borrowed, context: Slot, id: usize,
        ) -> u32 {
            let graph = unsafe { *graph.cast::<RelationView<'g>>() };
            let accepts = unsafe { &mut *context.cast::<F>() };
            u32::from(accepts(graph.node(id)))
        }
        unsafe {
            match_relation(ptr::from_ref(&self).cast(), ptr::from_mut(&mut accepts).cast(),
                self.limits(), root, u32::from(feedback), RelationSource::GRAPH, accept::<F>) != 0
        }
    }

    fn selected(self, root: usize, values: RelationValues<'_>) -> (Graph, usize) {
        let reachable = Reachable(unsafe {
            reachable_relation(ptr::from_ref(&self).cast(), self.limits(), root, values.source(), 1)
        });
        let selection = reachable.0;
        let source = values.source();
        let mut selected = SelectedRelation {
            source: self,
            values,
            result: Graph {
                nodes: Vec::with_capacity(selection.nodes.count),
                frames: Vec::with_capacity(selection.frames.count),
                ..Graph::default()
            },
        };
        unsafe {
            compact_relation(
                ptr::from_ref(&self).cast(), ptr::from_mut(&mut selected).cast(),
                selection, ptr::from_ref(&values).cast(), source, SelectedRelation::OUTPUT,
            );
        }
        if !matches!(values, RelationValues::Public(_)) {
            selected.result.inputs.extend(self.base.inputs.iter().filter_map(|(&input, &id)| {
                let id = unsafe { compact_relation_index(selection, id) };
                (id != usize::MAX).then_some((input, id))
            }));
        }
        (selected.result, unsafe { compact_relation_index(selection, selection.root) })
    }
}

unsafe extern "C" fn walk_edges(graph: Borrowed, node: usize) -> WalkSlice {
    let graph = unsafe { *graph.cast::<RelationView<'_>>() };
    WalkSlice::of(graph.node(node).edges)
}

unsafe extern "C" fn walk_captured_edge(edges: Borrowed, index: usize) -> WalkEdge {
    let mut output = unsafe { walk_edge::<address::Origin, Epoch>(edges,index) };
    let edge = unsafe { &*edges.cast::<Edge>().add(index) };
    if let Op::Read { epoch: Epoch::Local { captures, .. }, .. } = &edge.op {
        output.captures = WalkSlice::of(captures);
    }
    output
}

unsafe extern "C" fn walk_frame(graph: Borrowed, frame: usize) -> WalkFrame {
    let graph = unsafe { *graph.cast::<RelationView<'_>>() };
    let original = &graph.base.frames[frame];
    let writes = graph.residual.and_then(|residual| residual.writes.get(&frame))
        .map_or(original.writes.as_slice(), Vec::as_slice);
    WalkFrame { parent: original.parent.unwrap_or(usize::MAX), writes: WalkSlice::of(writes) }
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
struct RelationOutput {
    node: unsafe extern "C" fn(Slot, usize, usize, usize) -> Slot,
    edge: unsafe extern "C" fn(Slot, Borrowed, usize, usize, usize, Borrowed, CaptureRemap),
    frame: unsafe extern "C" fn(Slot, usize, usize) -> Slot,
    write: unsafe extern "C" fn(Slot, Borrowed, usize, usize, Borrowed) -> Slot,
    field: unsafe extern "C" fn(Slot, Borrowed, usize, usize),
}

#[repr(C)]
struct MinPartKey {
    tag: u64,
    first_clause: Borrowed,
    second_clause: Borrowed,
}

#[repr(C)]
struct RelationMinimizeHost {
    variable: unsafe extern "C" fn(Borrowed, usize) -> u32,
    part_key: unsafe extern "C" fn(Borrowed, u32, usize, usize) -> MinPartKey,
    compare: unsafe extern "C" fn(Borrowed, u32, usize, usize, usize, usize) -> i32,
    remap_inputs: unsafe extern "C" fn(Slot, *const usize, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.compiled_relation::compact"]
    fn compact_relation(
        source: Borrowed, destination: Slot, selection: RelationSelection, bindings: Borrowed,
        graph: RelationSource, output: RelationOutput,
    );
    #[link_name = "bootstrap.compiled_relation::compact_index"]
    fn compact_relation_index(selection: RelationSelection, original: usize) -> usize;
    #[link_name = "bootstrap.relation_minimize::minimize_relation"]
    fn minimize_relation(
        graph: Borrowed, destination: Slot, limits: WalkLimits, root: usize, bindings: Borrowed,
        source: RelationSource, output: RelationOutput, host: RelationMinimizeHost,
    ) -> usize;
}

unsafe extern "C" fn minimize_part_key(graph: Borrowed, part: u32, a0: usize, a1: usize) -> MinPartKey {
    let graph = unsafe { &*graph.cast::<RelationView<'_>>() }.base;
    match part {
        0 => MinPartKey {
            tag: u64::from(!graph.nodes[a0].seeds.empty()),
            first_clause: ptr::null(),
            second_clause: ptr::null(),
        },
        1 => {
            let edge = &graph.nodes[a0].edges[a1];
            let mut tag = match &edge.op {
                Op::Identity => 0u64,
                Op::Position(o) => 1u64 | ((o.words.len() as u64) << 8),
                Op::Read { word, epoch, frame } => {
                    2u64 | ((*word as u64) << 8)
                        | (((epoch.key().unwrap_or(usize::MAX) as u64) & 0xffff) << 32)
                        | (u64::from(frame.is_some()) << 48)
                }
                Op::Element { fields, index } => 3u64 | ((fields.len() as u64) << 8) | (u64::from(index.is_some()) << 48),
                Op::Projection(fields) => 4u64 | ((fields.len() as u64) << 8),
                Op::Resources => 5u64,
                Op::Owners => 6u64,
                Op::Select(indices) => 7u64 | ((indices.len() as u64) << 8),
                Op::Initial { frame, .. } => 8u64 | (u64::from(frame.is_some()) << 48),
            };
            let (first_clause, second_clause) = match &edge.when {
                RelationPath::Guard(c) => (ptr::from_ref(c).cast(), ptr::null()),
                RelationPath::Cases(c) => {
                    tag |= 1u64 << 63;
                    (ptr::from_ref(&c.cases[0]).cast(), ptr::from_ref(&c.cases[1]).cast())
                }
            };
            MinPartKey { tag, first_clause, second_clause }
        }
        _ => {
            let write = &graph.frames[a0].writes[a1];
            let tag = match &write.fields {
                None => 0u64,
                Some(fs) => 1u64 | ((fs.len() as u64) << 8) | ((fs.first().map_or(0, |&(w, _)| w) as u64) << 32),
            };
            MinPartKey {
                tag,
                first_clause: ptr::from_ref(&write.when.cases[0]).cast(),
                second_clause: ptr::from_ref(&write.when.cases[1]).cast(),
            }
        }
    }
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

unsafe extern "C" fn minimize_compare(graph: Borrowed, part: u32, a0: usize, a1: usize, b0: usize, b1: usize) -> i32 {
    let graph = unsafe { &*graph.cast::<RelationView<'_>>() }.base;
    let order = match part {
        0 => graph.nodes[a0].seeds.cmp(&graph.nodes[b0].seeds),
        1 => {
            let (left, right) = (&graph.nodes[a0].edges[a1], &graph.nodes[b0].edges[b1]);
            let op = match (&left.op, &right.op) {
                (Op::Read { word: lw, epoch: le, frame: lf }, Op::Read { word: rw, epoch: re, frame: rf }) => {
                    lw.cmp(rw)
                        .then_with(|| le.cmp(re))
                        .then_with(|| compare_epoch_snapshots(le, re))
                        .then_with(|| lf.is_some().cmp(&rf.is_some()))
                }
                (Op::Initial { origin: lo, frame: lf }, Op::Initial { origin: ro, frame: rf }) => {
                    lo.cmp(ro).then_with(|| lf.is_some().cmp(&rf.is_some()))
                }
                _ => left.op.cmp(&right.op),
            };
            op.then_with(|| left.when.cmp(&right.when))
        }
        _ => {
            let (left, right) = (&graph.frames[a0].writes[a1], &graph.frames[b0].writes[b1]);
            let fields = match (&left.fields, &right.fields) {
                (Some(lf), Some(rf)) => lf.len().cmp(&rf.len()).then_with(|| lf.iter().map(|&(w, _)| w).cmp(rf.iter().map(|&(w, _)| w))),
                (lf, rf) => lf.is_some().cmp(&rf.is_some()),
            };
            fields.then_with(|| left.when.cmp(&right.when))
        }
    };
    order as i32
}

unsafe extern "C" fn minimize_inputs(destination: Slot, indices: *const usize, count: usize) {
    let selected = unsafe { &mut *destination.cast::<SelectedRelation<'_, '_>>() };
    let indices = unsafe { std::slice::from_raw_parts(indices, count) };
    selected.result.inputs.extend(selected.source.base.inputs.iter().filter_map(|(&input, &id)| {
        let mapped = indices[id];
        (mapped != 0).then_some((input, mapped - 1))
    }));
}

impl Graph {
    fn minimize(self, root: usize) -> (Self, usize) {
        if self.nodes.len() <= 1 && self.frames.is_empty() {
            return (self, root);
        }
        let view = RelationView { base: &self, tail: &[], residual: None };
        let values = RelationValues::Unchanged;
        let mut selected = SelectedRelation { source: view, values, result: Self::default() };
        let host = RelationMinimizeHost {
            variable: plan_variable,
            part_key: minimize_part_key,
            compare: minimize_compare,
            remap_inputs: minimize_inputs,
        };
        let next = unsafe {
            minimize_relation(
                ptr::from_ref(&view).cast(), ptr::from_mut(&mut selected).cast(),
                view.limits(), root, ptr::from_ref(&values).cast(),
                RelationSource::GRAPH, SelectedRelation::OUTPUT, host,
            )
        };
        if next == usize::MAX { (self, root) } else { (selected.result, next) }
    }
}
struct SelectedRelation<'g, 'b> {
    source: RelationView<'g>,
    values: RelationValues<'b>,
    result: Graph,
}

impl SelectedRelation<'_, '_> {
    const OUTPUT: RelationOutput = RelationOutput {
        node: Self::node, edge: Self::edge, frame: Self::frame,
        write: Self::write, field: emit_relation_field,
    };

    unsafe extern "C" fn node(destination: Slot, id: usize, index: usize, count: usize) -> Slot {
        let selected = unsafe { &mut *destination.cast::<Self>() };
        let graph = &mut selected.result;
        if selected.source.base.variables.contains(&id) {
            graph.variables.insert(index);
        }
        graph.nodes.push(Node {
            seeds: selected.values.seed(selected.source.node(id).seeds),
            edges: Vec::with_capacity(count),
        });
        ptr::from_mut(&mut graph.nodes[index]).cast()
    }

    unsafe extern "C" fn edge(
        destination: Slot, edges: Borrowed, index: usize, from: usize, frame: usize, bindings: Borrowed, capture: CaptureRemap,
    ) {
        let node = unsafe { &mut *destination.cast::<Node>() };
        let old = unsafe { &*edges.cast::<Edge>().add(index) };
        let values = unsafe { *bindings.cast::<RelationValues<'_>>() };
        append_relation_edge(node, old, from, frame, None, values, capture);
    }

    unsafe extern "C" fn frame(destination: Slot, parent: usize, count: usize) -> Slot {
        let selected = unsafe { &mut *destination.cast::<Self>() };
        append_relation_frame(&mut selected.result.frames, parent, count)
    }

    unsafe extern "C" fn write(destination: Slot, writes: Borrowed, index: usize, target: usize, bindings: Borrowed) -> Slot {
        let frame = unsafe { &mut *destination.cast::<Frame>() };
        let old = unsafe { &*writes.cast::<Write>().add(index) };
        let values = unsafe { *bindings.cast::<RelationValues<'_>>() };
        append_relation_write(frame, old, target, values.condition(&old.when))
    }
}

fn append_relation_frame(frames: &mut Vec<Frame>, parent: usize, count: usize) -> Slot {
    let index = frames.len();
    frames.push(Frame {
        parent: (parent != usize::MAX).then_some(parent),
        writes: Vec::with_capacity(count),
    });
    ptr::from_mut(&mut frames[index]).cast()
}

unsafe extern "C" fn emit_relation_edge(
    destination: Slot, edges: Borrowed, index: usize, from: usize, frame: usize, entry: Borrowed, capture: CaptureRemap,
) {
    let node = unsafe { &mut *destination.cast::<Node>() };
    let old = unsafe { &*edges.cast::<Edge>().add(index) };
    let local = unsafe { entry.cast::<Epoch>().as_ref() };
    append_relation_edge(node, old, from, frame, local, RelationValues::Unchanged, capture);
}

fn append_relation_edge(
    node: &mut Node, old: &Edge, from: usize, frame: usize, local: Option<&Epoch>, values: RelationValues<'_>,
    capture: CaptureRemap,
) {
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
    node.edges.push(Edge { from, op, when: values.guard(&old.when) });
}

unsafe extern "C" fn emit_relation_write(destination: Slot, writes: Borrowed, index: usize, target: usize, _: Borrowed) -> Slot {
    let frame = unsafe { &mut *destination.cast::<Frame>() };
    let old = unsafe { &*writes.cast::<Write>().add(index) };
    append_relation_write(frame, old, target, old.when.clone())
}

fn append_relation_write(frame: &mut Frame, old: &Write, target: usize, when: bounds::Condition) -> Slot {
    let index = frame.writes.len();
    frame.writes.push(Write {
        target,
        fields: old.fields.as_ref().map(|fields| Vec::with_capacity(fields.len())),
        when,
    });
    frame.writes[index].fields.as_mut()
        .map_or(ptr::null_mut(), |fields| ptr::from_mut(fields).cast())
}

unsafe extern "C" fn emit_relation_field(destination: Slot, fields: Borrowed, index: usize, target: usize) {
    let output = unsafe { &mut *destination.cast::<Vec<(u32, usize)>>() };
    let (word, _) = unsafe { *fields.cast::<(u32, usize)>().add(index) };
    output.push((word, target));
}

#[repr(C)]
struct RelationOffsets {
    nodes: usize,
    frames: usize,
    prefix: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.compiled_relation::import_relation"]
    fn import_relation_graph(
        graph: Borrowed, destination: Slot, root: usize, limits: WalkLimits,
        offsets: RelationOffsets, entry: Borrowed, source: RelationSource, output: RelationOutput,
        reserve: unsafe extern "C" fn(Slot, usize),
        bind_inputs: unsafe extern "C" fn(Slot, RelationSelection, usize),
    ) -> usize;
}

struct RelationImport<'work, 'source> {
    builder: &'work mut Builder<'source>,
    graph: &'work Graph,
}

impl RelationImport<'_, '_> {
    const OUTPUT: RelationOutput = RelationOutput {
        node: Self::node, edge: emit_relation_edge, frame: Self::frame,
        write: emit_relation_write, field: emit_relation_field,
    };

    unsafe extern "C" fn reserve(context: Slot, count: usize) {
        let import = unsafe { &mut *context.cast::<Self>() };
        let nodes = &mut import.builder.graph.nodes;
        nodes.resize_with(nodes.len() + count, Node::default);
    }

    unsafe extern "C" fn node(context: Slot, id: usize, node: usize, count: usize) -> Slot {
        let import = unsafe { &mut *context.cast::<Self>() };
        if import.graph.variables.contains(&id) {
            import.builder.graph.variables.insert(node);
        }
        import.builder.fill(node, &import.graph.nodes[id].seeds, &Epoch::Input);
        let output = &mut import.builder.graph.nodes[node];
        output.edges.reserve(count);
        ptr::from_mut(output).cast()
    }

    unsafe extern "C" fn frame(context: Slot, parent: usize, count: usize) -> Slot {
        let import = unsafe { &mut *context.cast::<Self>() };
        append_relation_frame(&mut import.builder.graph.frames, parent, count)
    }

    unsafe extern "C" fn bind_inputs(context: Slot, selection: RelationSelection, offset: usize) {
        let import = unsafe { &mut *context.cast::<Self>() };
        for (&input, &id) in &import.graph.inputs {
            let index = unsafe { compact_relation_index(selection, id) };
            if index != usize::MAX {
                import.builder.graph.inputs.entry(input).or_insert(offset + index);
            }
        }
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
    fn source(self) -> RelationSource {
        match self {
            Self::Public(_) => RelationSource::WITHOUT_LOCAL_CAPTURES,
            _ => RelationSource::GRAPH,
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

unsafe extern "C" fn next_relation_root<I: Iterator<Item = usize>>(roots: Slot) -> usize {
    unsafe { &mut *roots.cast::<I>() }.next().unwrap_or(usize::MAX)
}


unsafe extern "C" fn plan_variable(graph: Borrowed, id: usize) -> u32 {
    let graph = unsafe { &*graph.cast::<RelationView<'_>>() };
    u32::from(graph.base.variables.contains(&id))
}

#[derive(Clone,PartialEq,Eq,PartialOrd,Ord)]
enum Key { Loop(LoopInput), Read(ContentRead), Call(CallResult) }
type IdentityNext = unsafe extern "C" fn(Borrowed, usize) -> usize;

unsafe extern "C" {
    #[link_name = "bootstrap.compiled_relation::prune_identity_feedback"]
    fn prune_identity_feedback(
        graph: Borrowed, edges: Slot, count: usize, edge_stride: usize,
        from_offset: usize, op_offset: usize, variable: usize, next: IdentityNext,
    ) -> usize;
    #[link_name = "bootstrap.compiled_relation::resolve_identity_binding"]
    fn resolve_identity_binding(context: Borrowed, root: usize, next: IdentityNext) -> usize;
}

impl Node {
    fn unseeded_edge(&self) -> Option<&Edge> {
        match self.edges.as_slice() {
            [edge] if self.seeds.empty() => Some(edge),
            _ => None,
        }
    }
}

impl Graph {
    fn forwarding_edge(&self, id: usize) -> Option<&Edge> {
        let edge = self.nodes[id].unseeded_edge()?;
        (!self.variables.contains(&id)).then_some(edge)
    }
}

unsafe extern "C" fn identity_feedback_next(graph: Borrowed, id: usize) -> usize {
    let graph = unsafe { &*graph.cast::<Graph>() };
    match graph.forwarding_edge(id) {
        Some(edge) if edge.op == Op::Identity => edge.from,
        _ => usize::MAX,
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
    fn finish_read_frame(
        state: Slot, context: Slot, target: usize, carried: u32,
        expand: ExpandKey, mark_variable: unsafe extern "C" fn(Slot, usize),
    );
}

#[repr(C)]
struct CarriedScope {
    first: usize,
    end: usize,
    backedge: Borrowed,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::has_carried_writes"]
    fn has_carried_writes(
        function: Borrowed, uses: WalkSlice, use_stride: usize, use_path: usize, scopes: Slot,
        next_scope: unsafe extern "C" fn(Slot) -> usize,
        history: unsafe extern "C" fn(Borrowed, usize) -> CarriedScope,
        memory_facts: unsafe extern "C" fn(Borrowed, usize) -> u32,
        query: unsafe extern "C" fn(&bounds::Clause) -> u32,
    ) -> u32;
}

type ActiveScopes<'a> = std::iter::Copied<std::collections::btree_set::Iter<'a, usize>>;

#[repr(C)]
struct HistoryRegisters {
    first: usize,
    end: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::write_history_bindings"]
    fn write_history_bindings(
        function: Borrowed, output: Slot, source: Slot, active: Slot, prior: usize,
        next_scope: unsafe extern "C" fn(Slot) -> usize,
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
        let mut scopes = self.uses[memory].active_loops.iter().copied();
        unsafe {
            has_carried_writes(
                ptr::from_ref(self).cast(), WalkSlice::of(&self.uses), size_of::<Use>(),
                std::mem::offset_of!(Use, path), ptr::from_mut(&mut scopes).cast(),
                next_relation_root::<ActiveScopes<'_>>, Self::carried_scope,
                Self::carried_memory_facts, bounds::condition_query,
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
        let mut source = self.uses[at].active_loops.iter().copied();
        let mut active = self.uses[memory].active_loops.iter().copied();
        let mut names = bounds::OutputBindings::new();
        unsafe {
            write_history_bindings(
                ptr::from_ref(self).cast(), ptr::from_mut(&mut names).cast(),
                ptr::from_mut(&mut source).cast(), ptr::from_mut(&mut active).cast(),
                prior.unwrap_or(usize::MAX), next_relation_root::<ActiveScopes<'_>>,
                Self::history_registers,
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

    #[link_name = "bootstrap.relation_order::any_call_memory_write"]
    fn any_call_memory_write(
        uses: WalkSlice, first: usize, related: u32, test: Slot,
        usage: unsafe extern "C" fn(Borrowed, usize) -> MemoryUseFacts,
        overlaps: unsafe extern "C" fn(Slot, usize) -> u32,
    ) -> u32;
}

impl Function {
    pub(in crate::check) fn call_memory_writes<F>(&self, first: usize, related: bool, overlaps: F) -> bool
    where
        F: FnMut(&Borrow) -> bool,
    {
        struct Query<'a, F> {
            uses: &'a [Use],
            overlaps: F,
        }

        unsafe extern "C" fn overlaps_at<F: FnMut(&Borrow) -> bool>(query: Slot, index: usize) -> u32 {
            let query = unsafe { &mut *query.cast::<Query<'_, F>>() };
            let writes = match &query.uses[index].requirement {
                Requirement::Memory { borrow, access: Some(access), .. } if access.writes() =>
                    (query.overlaps)(borrow),
                _ => false,
            };
            u32::from(writes)
        }

        let mut query = Query { uses: &self.uses, overlaps };
        unsafe {
            any_call_memory_write(WalkSlice::of(&self.uses), first, u32::from(related),
                ptr::from_mut(&mut query).cast(), memory_use_facts, overlaps_at::<F>) != 0
        }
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

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::visit_stored_locations"]
    fn visit_stored_locations(
        uses: WalkSlice, calls: WalkSlice, call_stride: usize, call_memory: usize, context: Slot,
        usage: unsafe extern "C" fn(Borrowed, usize) -> StoredUse,
        project: unsafe extern "C" fn(Slot, StoredUse, usize),
    );
}

pub(super) enum StoredLocation<'a> {
    Call(usize, &'a Call),
    Direct(&'a Borrow, &'a [(u32, usize)]),
}

impl Function {
    pub(super) fn visit_stored_locations<F>(&self, project: F)
    where
        F: FnMut(&bounds::Clause, StoredLocation<'_>),
    {
        struct Projection<'a, F> {
            calls: &'a [Call],
            apply: F,
        }
        unsafe extern "C" fn project_at<F: FnMut(&bounds::Clause, StoredLocation<'_>)>(
            context: Slot, event: StoredUse, index: usize,
        ) {
            let context = unsafe { &mut *context.cast::<Projection<'_, F>>() };
            let path = unsafe { &*event.path.cast::<bounds::Clause>() };
            let site = match context.calls.get(index) {
                Some(call) => StoredLocation::Call(index, call),
                None => {
                    // B reports an unassociated event only with an actual direct write.
                    let borrow = unsafe { &*event.direct.cast::<Borrow>() };
                    let fields = unsafe { &*event.fields.cast::<Arc<[(u32, usize)]>>() };
                    StoredLocation::Direct(borrow, fields)
                }
            };
            (context.apply)(path, site);
        }

        let mut context = Projection { calls: &self.calls, apply: project };
        unsafe {
            visit_stored_locations(
                WalkSlice::of(&self.uses), WalkSlice::of(&self.calls), size_of::<Call>(),
                std::mem::offset_of!(Call, memory), ptr::from_mut(&mut context).cast(),
                stored_use, project_at::<F>,
            );
        }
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
        call_deferred: usize, context: Slot,
        usage: unsafe extern "C" fn(Borrowed, usize) -> MemoryUseFacts,
        append: unsafe extern "C" fn(Slot, ContentWriteSite),
    );

    #[link_name = "bootstrap.relation_order::visit_content_history"]
    fn visit_content_history(
        history: WalkSlice, limit: usize, context: Slot,
        project: unsafe extern "C" fn(Slot, ContentWriteSite),
    );
}

#[derive(Clone, Default, PartialEq, Eq)]
pub(super) struct ContentHistory(Vec<ContentWriteSite>);

impl ContentHistory {
    pub(super) fn new(function: &Function) -> Self {
        unsafe extern "C" fn append(context: Slot, site: ContentWriteSite) {
            unsafe { &mut *context.cast::<Vec<ContentWriteSite>>() }.push(site);
        }
        let mut sites = Vec::new();
        unsafe {
            prepare_content_history(
                WalkSlice::of(&function.uses), WalkSlice::of(&function.calls), size_of::<Call>(),
                std::mem::offset_of!(Call, memory), std::mem::offset_of!(Call, deferred),
                ptr::from_mut(&mut sites).cast(), memory_use_facts, append,
            );
        }
        Self(sites)
    }

    pub(super) fn visit<F>(&self, function: &Function, limit: usize, project: F)
    where
        F: FnMut(usize, Option<(usize, &Call)>),
    {
        struct Projection<'a, F> {
            calls: &'a [Call],
            apply: F,
        }
        unsafe extern "C" fn project_at<F: FnMut(usize, Option<(usize, &Call)>)>(
            context: Slot, site: ContentWriteSite,
        ) {
            let context = unsafe { &mut *context.cast::<Projection<'_, F>>() };
            let call = context.calls.get(site.call).map(|call| (site.call, call));
            (context.apply)(site.memory, call);
        }

        let mut context = Projection { calls: &function.calls, apply: project };
        unsafe {
            visit_content_history(WalkSlice::of(&self.0), limit,
                ptr::from_mut(&mut context).cast(), project_at::<F>);
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::collect_stored_returns"]
    fn collect_stored_returns(uses: WalkSlice, context: Slot,
        marked: unsafe extern "C" fn(Borrowed, usize) -> u32,
        accept: unsafe extern "C" fn(Slot, usize));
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
        unsafe extern "C" fn accept(context: Slot, at: usize) {
            let exits = unsafe { &mut *context.cast::<Vec<usize>>() };
            exits.push(at);
        }
        let mut exits = Vec::new();
        unsafe {
            collect_stored_returns(WalkSlice::of(&self.uses), ptr::from_mut(&mut exits).cast(),
                stored_return_marked, accept);
        }
        exits
    }

    pub(super) fn latest_shared_stored_return(&self) -> Option<usize> {
        let latest = unsafe {
            latest_multiple_stored_return(WalkSlice::of(&self.uses), stored_return_marked)
        };
        (latest != usize::MAX).then_some(latest)
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::visit_exit_writes"]
    fn visit_exit_writes(events: WalkSlice, memory: usize, context: Slot,
        visit: unsafe extern "C" fn(Slot, usize, usize, usize));
}

impl ExitContents {
    pub(super) fn replay<F>(&self, memory: usize, apply: F)
    where
        F: FnMut(usize, &[ExitWrite]),
    {
        struct Replay<'a, F> {
            writes: &'a [ExitWrite],
            apply: F,
        }

        unsafe extern "C" fn visit<F: FnMut(usize, &[ExitWrite])>(
            context: Slot, at: usize, first: usize, end: usize,
        ) {
            let replay = unsafe { &mut *context.cast::<Replay<'_, F>>() };
            (replay.apply)(at, &replay.writes[first..end]);
        }

        let mut replay = Replay { writes: &self.writes, apply };
        unsafe {
            visit_exit_writes(WalkSlice::of(&self.events), memory,
                ptr::from_mut(&mut replay).cast(), visit::<F>);
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::collect_address_captures"]
    fn collect_address_captures(
        snapshots: WalkSlice, snapshot_stride: usize, scalar_offset: usize, index: Borrowed,
        path: &bounds::Clause, context: Slot,
        candidate: unsafe extern "C" fn(Slot, usize, *mut Borrowed) -> u32,
        accept: unsafe extern "C" fn(Slot, usize),
        query: unsafe extern "C" fn(&bounds::Clause) -> u32,
    );
}

enum CaptureLookup<'a, 'env> {
    Direct(&'a mut BorrowEvaluation<'env>),
    Plan(&'a Query<'env>, &'a [ReadCapture]),
}

struct AddressCaptures<'a, 'env> {
    lookup: CaptureLookup<'a, 'env>,
    snapshots: &'a [ValueSnapshot],
    position: &'a Position,
    index: Option<bounds::Operand>,
    value: Option<Borrow>,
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

    unsafe extern "C" fn accept(context: Slot, at: usize) {
        let read = unsafe { &mut *context.cast::<Self>() };
        let snapshot = &read.snapshots[at];
        let value = match &mut read.lookup {
            CaptureLookup::Direct(evaluation) => evaluation.evaluate(&snapshot.proof.view_borrow(0)),
            CaptureLookup::Plan(query, slots) => query.node(slots[at].value).clone(),
        };
        let value = if let Some(bounds::Operand::Value(id @ ValueIdentity::ElementIndex(_))) = snapshot.index {
            let proof = read.index.map_or_else(bounds::Proof::default,
                |index| bounds::Proof::element_operand(index, (0, u32::MAX)));
            value.substitute_values(&BTreeMap::from([(id, proof)]))
        } else {
            value
        };
        if let Some(captured) = &mut read.value {
            captured.union(&value);
        } else {
            read.value = Some(value);
        }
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
        let mut read = AddressCaptures { lookup, snapshots, position: &position, index, value: None };
        let index_operand = index.as_ref().map_or(ptr::null(), ptr::from_ref).cast();
        unsafe {
            collect_address_captures(
                WalkSlice::of(snapshots), size_of::<ValueSnapshot>(),
                std::mem::offset_of!(ValueSnapshot, scalar), index_operand, path,
                ptr::from_mut(&mut read).cast(), Self::candidate, Self::accept, bounds::condition_query,
            );
        }
        read.value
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
    fn empty(&mut self)->usize{let id=self.graph.nodes.len();self.graph.nodes.push(Node::default());id}
    fn edge(&mut self,to:usize,from:usize,op:Op,when:bounds::Clause){self.graph.nodes[to].edges.push(Edge{from,op,when:RelationPath::Guard(when)})}
    fn borrow(&mut self,value:&Borrow,epoch:&Epoch)->usize{let id=self.empty();self.fill(id,value,epoch);id}
    fn read(&mut self, to: usize, from: usize, word: u32, mut epoch: Epoch, when: RelationPath) {
        let frame = self.read_frame(to, &mut epoch);
        self.graph.nodes[to].edges.push(Edge { from, op: Op::Read { word, epoch, frame }, when });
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
                add_seed(&mut self.graph.nodes[id].seeds, source, when);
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
        else{self.graph.nodes[id].seeds.sources.insert(Origin::Position(Arc::new(value.clone())));}
        id
    }
    fn writes(&mut self, memory: usize, names: &bounds::OutputBindings) -> Vec<Write> {
        let usage = &self.function.uses[memory];
        let Requirement::Memory { borrow, access, written, address_fields, .. } = &usage.requirement else {
            return Vec::new();
        };
        let mut writes = Vec::new();
        let bind = |value: Borrow| {
            if names.is_empty() { value } else { value.output_bound(names) }
        };
        if let Some((call_index, call)) = self.function.call_at_memory(memory, false) {
            let cache = unsafe { relation_build_write_cache(self.build.0) };
            for (index, access) in self.known[&call.function].interface.access.iter().enumerate() {
                if let Access::Stored { borrows, word, value, when } = access {
                    let target = self.borrow(&bind(CallWritePaths::borrow_raw(cache, call_index, index, 1, borrows, call)), &Epoch::Input);
                    let value = self.borrow(&bind(CallWritePaths::borrow_raw(cache, call_index, index, 2, value, call)), &Epoch::Input);
                    writes.push(Write {
                        target,
                        fields: Some(vec![(*word, value)]),
                        when: CallWritePaths::write_when_raw(cache, call_index, index, when, call).output_bound(names),
                    });
                }
            }
        } else if access.is_some_and(super::super::Access::writes) {
            let target = if names.is_empty() {
                self.borrow(borrow, &Epoch::Input)
            } else {
                self.borrow(&borrow.output_bound(names), &Epoch::Input)
            };
            let fields = written.as_ref().map(|value| {
                address_fields.iter().map(|&(word, component)| {
                    (word, self.borrow(&bind(value.view_borrow(component)), &Epoch::Input))
                }).collect()
            });
            writes.push(Write { target, fields, when: bounds::Condition::constant(true) });
        }
        writes
    }

    fn push_frame(&mut self, parent: Option<usize>, writes: Vec<Write>) -> usize {
        let id = self.graph.frames.len();
        self.graph.frames.push(Frame { parent, writes });
        id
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
        let mut writes = builder.writes(at, &names);
        if writes.is_empty() { return usize::MAX; }
        let parent = (parent != usize::MAX).then_some(parent);
        if let Some(prior) = unsafe { backedge.cast::<bounds::Clause>().as_ref() } {
            let prior = prior.output_bound(&names);
            for write in &mut writes {
                write.when = bounds::Condition::paths(write.when.assume(&prior, true), bounds::Clause::default());
            }
            return builder.push_frame(parent, writes);
        }
        let execution = bounds::Condition::execution(&function.uses[at].path).output_bound(&names);
        for write in &mut writes {
            write.when = write.when.clone().logical(execution.clone(), false);
        }
        builder.push_frame(parent, writes)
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
        let mut writes = builder.graph.frames[source_frame].writes.clone();
        if restrict != 0 {
            let path = &builder.function.uses[memory].path;
            for write in &mut writes {
                write.when = bounds::Condition::paths(
                    write.when.assume(path, true), write.when.assume(path, false),
                );
            }
        }
        builder.push_frame((parent != usize::MAX).then_some(parent), writes)
    }

    unsafe extern "C" fn mark_variable(context: Slot, node: usize) {
        unsafe { &mut *context.cast::<Self>() }.graph.variables.insert(node);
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
        unsafe { finish_read_frame(state, ptr::from_mut(self).cast(), target, result.carried, Self::expand_key, Self::mark_variable) };
        (result.parent != usize::MAX).then_some(result.parent)
    }

    unsafe extern "C" fn expand_key(context: Slot, id: usize, key: Slot) {
        let key = unsafe { *Box::from_raw(key.cast::<Key>()) };
        if context.is_null() { return; }
        let builder = unsafe { &mut *context.cast::<Self>() };
        match key {
            Key::Loop(input)=>{builder.graph.inputs.insert(input,id);builder.graph.variables.insert(id);builder.fill(id,&builder.function.loops[&input].borrow.clone(),&Epoch::Input)},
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
                let writes = builder.writes(memory, &bounds::OutputBindings::new());
                let frame = (!writes.is_empty()).then(|| builder.push_frame(None, writes));
                let layout=address::Layout::of(&Ty::scalar(Scalar::U64));
                let origin=address::Origin{root:address::Root::Local{base:slot,len:1},layout:layout.clone(),base:layout,words:Arc::from([0]),positions:vec![Position::Local(slot)].into(),writable:true,initialized:Arc::from([true])};
                let path = builder.function.uses[memory].path.clone();
                builder.graph.nodes[id].edges.push(Edge {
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
    fn import(&mut self, graph: &Graph, root: usize, prefix: Option<usize>, entry: &Epoch) -> usize {
        let offsets = RelationOffsets {
            nodes: self.graph.nodes.len(),
            frames: self.graph.frames.len(),
            prefix: prefix.unwrap_or(usize::MAX),
        };
        let source = RelationView { base: graph, tail: &[], residual: None };
        let entry: Borrowed = match entry {
            Epoch::Input => ptr::null(),
            Epoch::Local { .. } => ptr::from_ref(entry).cast(),
        };
        let input = if entry.is_null() { RelationSource::GRAPH } else { RelationSource::WITHOUT_LOCAL_CAPTURES };
        let mut import = RelationImport { builder: self, graph };
        unsafe {
            import_relation_graph(ptr::from_ref(&source).cast(), ptr::from_mut(&mut import).cast(),
                root, source.limits(), offsets, entry, input, RelationImport::OUTPUT,
                RelationImport::reserve, RelationImport::bind_inputs)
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
            builder.graph.variables.insert(root);
            if initial {
                builder.graph.nodes[root].seeds = Borrow::source(Origin::Parameter(input, Vec::new()));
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
                        builder.graph.variables.insert(id);
                        builder.graph.nodes[id].seeds = Borrow::source(Origin::Parameter(local, Vec::new()));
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
            builder.graph.nodes[id].seeds.sources.insert_when(source, when);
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
        for &variable in &self.variables {
            let mut edges = std::mem::take(&mut self.nodes[variable].edges);
            let retained = unsafe {
                prune_identity_feedback(
                    std::ptr::from_ref(self).cast(), edges.as_mut_ptr().cast(), edges.len(),
                    size_of::<Edge>(), std::mem::offset_of!(Edge, from), std::mem::offset_of!(Edge, op),
                    variable, identity_feedback_next,
                )
            };
            edges.truncate(retained);
            self.nodes[variable].edges = edges;
        }
    }

    fn read_feedback(&self, root: usize) -> bool {
        RelationView { base: self, tail: &[], residual: None }.matches(root, true, |_| false)
    }

    fn reachable(&self, root: usize) -> Reachable {
        RelationView { base: self, tail: &[], residual: None }.reachable(root, false)
    }

    fn any_reachable<'g>(&'g self, root: usize, accepts: impl FnMut(RelationNode<'g>) -> bool) -> bool {
        RelationView { base: self, tail: &[], residual: None }.matches(root, false, accepts)
    }


    fn evaluation_graph(&self, root: Option<usize>) -> EvaluationGraph {
        let graph = RelationView { base: self, tail: &[], residual: None };
        EvaluationGraph(unsafe {
            prepare_relation_plan(ptr::from_ref(&graph).cast(), graph.limits(), root.unwrap_or(usize::MAX),
                size_of::<Borrow>(), RelationSource::GRAPH, plan_variable)
        })
    }
    pub(in crate::check) fn has_local(&self, root: usize) -> bool {
        self.any_reachable(root, |node| node.seeds.has_local())
    }
    pub(in crate::check) fn unresolved(&self, root: usize) -> bool {
        self.any_reachable(root, |node| node.seeds.unresolved())
    }
    pub(in crate::check) fn symbolic(&self, root: usize) -> bool {
        self.any_reachable(root, |node| {
            node.seeds.sources.iter().any(|source| {
                matches!(source, Origin::Parameter(..) | Origin::Contents { .. } | Origin::Relation(..))
            })
        })
    }
    pub(in crate::check) fn content_inputs(&self, root: usize) -> bool {
        self.any_reachable(root, |node| {
            node.edges.iter().any(|edge| matches!(edge.op, Op::Read { .. }))
                || node.seeds.content_inputs()
        })
    }
    pub(in crate::check) fn pending(&self, root: usize) -> bool {
        self.any_reachable(root, |node| {
            node.seeds.pending() || node.seeds.sources.iter().any(|source| {
                matches!(source, Origin::Relation(..) | Origin::Element { .. } | Origin::Projection { .. })
                    || matches!(source, Origin::Position(position) if matches!(
                        position.root, address::Root::Derived(_) | address::Root::Resource { .. }
                            | address::Root::Dataset { .. } | address::Root::External(address::Identity::Storage(_))
                    ))
            })
        })
    }
    fn project(self: &Arc<Self>, root: usize, op: Op) -> Borrow {
        let node = &self.nodes[root];
        if matches!(op, Op::Resources | Op::Owners)
            && node.seeds.empty()
            && node.edges.len() == 1
            && node.edges[0].op == op
            && node.edges[0].when.condition().boolean_constant() == Some(true)
        {
            return Borrow::source(Origin::Relation(Arc::clone(self), root));
        }

        let selected = Node {
            seeds: Borrow::default(),
            edges: vec![Edge { from: root, op, when: RelationPath::Guard(bounds::Clause::default()) }],
        };
        if let Some(id) = self.nodes.iter().position(|node| *node == selected) {
            return Borrow::source(Origin::Relation(Arc::clone(self), id));
        }

        let (graph, root) = RelationView { base: self, tail: std::slice::from_ref(&selected), residual: None }
            .selected(self.nodes.len(), RelationValues::Unchanged);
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
        self.reachable(root).nodes().iter().map(|&id| &self.nodes[id].seeds).collect()
    }
    pub(in crate::check) fn at_call(&self, root: usize, values: &BTreeMap<ValueIdentity, bounds::Proof>) -> (Self, usize) {
        let guards = bounds::RelationGuards::borrowed(values);
        RelationView { base: self, tail: &[], residual: None }.selected(root, RelationValues::Arguments(&guards))
    }

    pub(in crate::check) fn substitute_values(&self, root: usize, values: &BTreeMap<ValueIdentity, bounds::Proof>) -> (Self, usize) {
        let guards = bounds::RelationGuards::borrowed(values);
        RelationView { base: self, tail: &[], residual: None }.selected(root, RelationValues::Substitution(&guards))
    }

    pub(in crate::check) fn output_bound(&self, root: usize, values: &bounds::OutputBindings) -> (Self, usize) {
        RelationView { base: self, tail: &[], residual: None }.selected(root, RelationValues::Outputs(values))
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
        let (graph, root) = RelationView { base: self, tail: &[], residual: None }.selected(root, RelationValues::Public(&public));
        graph.minimize(root)
    }
    fn private(&self, source: &Origin) -> bool {
        Borrow::source_visibility(source, self) == BorrowVisibility::Local
    }
    fn residual(&self, query: &Query<'_>, schedule_flags: &[u8]) -> ResidualRelation {
        let graph = RelationView { base: self, tail: &[], residual: None };
        let mut projection = ResidualProjection { query, result: ResidualRelation::default() };
        unsafe {
            project_relation_return(
                ptr::from_ref(&graph).cast(), ptr::from_mut(&mut projection).cast(),
                graph.limits(), schedule_flags.as_ptr(), RelationSource::GRAPH,
                ResidualProjection::node, ResidualProjection::keep,
                ResidualProjection::writes, ResidualProjection::field,
            );
        }
        projection.result
    }
    fn rebind<'r>(&self, value: &Borrow, residual: &impl Fn() -> &'r ResidualRelation) -> Borrow {
        value.map_sources(|source|match source{
            Origin::Relation(graph, root) if self.extension(&graph) => {
                let tail = &graph.nodes[self.nodes.len()..];
                let (selected, root) = RelationView { base: self, tail, residual: Some(residual()) }
                    .selected(root, RelationValues::Unchanged);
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
    const END: Self = Self { before: ptr::null(), after: ptr::null(), stride: 0, condition: 0 };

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

#[repr(u32)]
enum PathEquivalence { Different, Equivalent, ResourceError }

struct OutputPathComparison<'worker, 'outputs> {
    worker: &'worker crate::compiler::Worker,
    before: &'outputs Outputs,
    after: std::collections::btree_map::Iter<'outputs, Output, Borrow>,
    error: std::mem::MaybeUninit<std::io::Error>,
}

impl OutputPathComparison<'_, '_> {
    unsafe extern "C" fn next(context: Slot) -> RoundEdges {
        let current = unsafe { &mut *context.cast::<Self>() };
        match current.after.next() {
            Some((output, value)) => RoundEdges::borrow(&current.before[output].sources, &value.sources),
            None => RoundEdges::END,
        }
    }

    unsafe extern "C" fn prove(context: Slot, work: WalkSlice) -> PathEquivalence {
        let current = unsafe { &mut *context.cast::<Self>() };
        // The B scan lends the pairs through the join, and both output maps are immutable.
        let work = unsafe { std::slice::from_raw_parts(work.data.cast::<RoundPathPair>(), work.count) };
        match crate::parallel::try_map(current.worker, work, |_| (), |_, pair| {
            pair.after.equivalent(pair.before).then_some(()).ok_or(())
        }) {
            Ok(_) => PathEquivalence::Equivalent,
            Err(crate::parallel::Error::Work(())) => PathEquivalence::Different,
            Err(crate::parallel::Error::Resource(error)) => {
                current.error.write(error);
                PathEquivalence::ResourceError
            }
        }
    }
}

pub(super) fn equivalent_output_paths(
    worker: &crate::compiler::Worker, before: &Outputs, after: &Outputs,
) -> std::io::Result<bool> {
    let mut current = OutputPathComparison {
        worker, before, after: after.iter(), error: std::mem::MaybeUninit::uninit(),
    };
    match unsafe {
        compare_relation_paths(ptr::from_mut(&mut current).cast(),
            OutputPathComparison::next, RoundEdges::same_source, OutputPathComparison::prove)
    } {
        PathEquivalence::Different => Ok(false),
        PathEquivalence::Equivalent => Ok(true),
        PathEquivalence::ResourceError => Err(unsafe { current.error.assume_init() }),
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.compiled_relation::compare_relation_paths"]
    fn compare_relation_paths(
        context: Slot,
        next: unsafe extern "C" fn(Slot) -> RoundEdges,
        same_source: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
        prove: unsafe extern "C" fn(Slot, WalkSlice) -> PathEquivalence,
    ) -> PathEquivalence;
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
                Self::evaluate, Self::observe, RoundEdges::same_source, Self::equivalent_path,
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
                nodes: AnalysisStorage::vector(&solve.graph.nodes),
                frames: AnalysisStorage::vector(&solve.graph.frames),
                resolved: AnalysisStorage::entries::<(), Borrow>(resolved, Some(solve.plan.0.value_count)),
                previous_inputs: AnalysisStorage::entries::<(), Borrow>(previous, None),
                next_inputs: AnalysisStorage::entries::<usize, Borrow>(active, Some(previous)),
            });
        }
    }

    unsafe extern "C" fn equivalent_path(left: &bounds::Clause, right: &bounds::Clause) -> u32 {
        u32::from(right.equivalent(left))
    }
}

#[derive(Default)]
struct ResidualRelation {
    nodes: BTreeMap<usize, ResidualNode>,
    writes: BTreeMap<usize, Vec<Write>>,
}

struct ResidualNode {
    seeds: Borrow,
    edges: Option<Vec<Edge>>,
}

impl ResidualNode {
    fn seeds_of(node: &Node) -> Self {
        Self { seeds: node.seeds.clone(), edges: None }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.compiled_relation::project_return"]
    fn project_relation_return(
        graph: Borrowed, output: Slot, limits: WalkLimits, schedule_flags: *const u8,
        source: RelationSource,
        node: unsafe extern "C" fn(Slot, usize, u32, u32),
        keep: unsafe extern "C" fn(Slot, usize) -> u32,
        writes: unsafe extern "C" fn(Slot, usize, usize, usize),
        field: unsafe extern "C" fn(Slot, usize),
    );
}

struct ResidualProjection<'q, 'g> {
    query: &'q Query<'g>,
    result: ResidualRelation,
}

impl ResidualProjection<'_, '_> {
    unsafe extern "C" fn node(context: Slot, id: usize, expand: u32, publish: u32) {
        let projection = unsafe { &mut *context.cast::<Self>() };
        let query = projection.query;
        let graph = query.graph;
        let original = &graph.nodes[id];
        let mut patch = if expand != 0 {
            match query.local_definition(id) {
                Cow::Owned(node) => Some(ResidualNode { seeds: node.seeds, edges: Some(node.edges) }),
                Cow::Borrowed(_) => None,
            }
        } else {
            None
        };
        if patch.is_none() && original.seeds.sources.iter().any(|source| graph.private(source)) {
            patch = Some(ResidualNode::seeds_of(original));
        }
        if let Some(node) = &mut patch {
            node.seeds.retain_sources(|source| !graph.private(source));
        }
        if let Some(node) = patch {
            projection.result.nodes.insert(id, node);
        }
        if publish != 0 {
            projection.publish_sources(id, false);
        }
    }

    unsafe extern "C" fn keep(context: Slot, target: usize) -> u32 {
        let query = unsafe { &*context.cast::<Self>() }.query;
        u32::from(query.node(target).sources.entries()
            .any(|(source, when)| when.possible() && !query.graph.private(source)))
    }

    unsafe extern "C" fn writes(context: Slot, frame: usize, first: usize, end: usize) {
        let projection = unsafe { &mut *context.cast::<Self>() };
        let original = &projection.query.graph.frames[frame].writes;
        projection.result.writes.entry(frame).or_default().extend_from_slice(&original[first..end]);
    }

    unsafe extern "C" fn field(context: Slot, id: usize) {
        let projection = unsafe { &mut *context.cast::<Self>() };
        projection.publish_sources(id, true);
    }

    fn publish_sources(&mut self, id: usize, local: bool) {
        let query = self.query;
        let mut selection = ResidualSources { graph: query.graph, nodes: &mut self.result.nodes, id, local };
        query.node(id).sources.union_selected(&mut selection, ResidualSources::accept, ResidualSources::destination);
    }
}

struct ResidualSources<'a> {
    graph: &'a Graph,
    nodes: &'a mut BTreeMap<usize, ResidualNode>,
    id: usize,
    local: bool,
}

impl ResidualSources<'_> {
    unsafe extern "C" fn accept(context: Slot, source: *const Origin) -> u32 {
        let selection = context.cast::<Self>();
        let (graph, local) = unsafe { ((*selection).graph, (*selection).local) };
        let source = unsafe { &*source };
        let expected = if local { BorrowVisibility::Local } else { BorrowVisibility::Public };
        u32::from(Borrow::source_visibility(source, graph) == expected)
    }

    unsafe extern "C" fn destination(context: Slot) -> Slot {
        let selection = unsafe { &mut *context.cast::<Self>() };
        let graph = selection.graph;
        let id = selection.id;
        selection.nodes.entry(id).or_insert_with(|| ResidualNode::seeds_of(&graph.nodes[id]))
            .seeds.sources.tree_address()
    }
}

#[repr(u32)]
enum WriteReplay {
    Continue = 0,
    FinishFrame = 1,
    Stop = 2,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::replay_writes"]
    fn replay_relation_writes(
        graph: Borrowed,
        context: Slot,
        frame: usize,
        frame_at: unsafe extern "C" fn(Borrowed, usize) -> WalkFrame,
        write: unsafe extern "C" fn(Slot, Borrowed, usize) -> WriteReplay,
    ) -> u32;
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::expand_initial_definition"]
    fn expand_initial_definition(
        edges: WalkSlice, edge_stride: usize, edge_op: usize, context: Slot,
        begin: unsafe extern "C" fn(Slot, usize), edge: unsafe extern "C" fn(Slot, usize),
    ) -> u32;

    #[link_name = "bootstrap.relation_order::collect_initial_bindings"]
    fn collect_initial_bindings(
        edges: WalkSlice, edge_stride: usize, edge_op: usize, context: Slot,
        visit: unsafe extern "C" fn(Slot, usize),
    );
}

struct InitialDefinition<'q, 'g> {
    query: &'q Query<'g>,
    original: &'g Node,
    result: Node,
}

impl InitialDefinition<'_, '_> {
    unsafe extern "C" fn begin(context: Slot, first: usize) {
        let definition = unsafe { &mut *context.cast::<Self>() };
        let original = definition.original;
        definition.result.seeds = original.seeds.clone();
        definition.result.edges.reserve(original.edges.len());
        definition.result.edges.extend_from_slice(&original.edges[..first]);
    }

    unsafe extern "C" fn edge(context: Slot, index: usize) {
        let definition = unsafe { &mut *context.cast::<Self>() };
        let edge = &definition.original.edges[index];
        match &edge.op {
            Op::Initial { origin, frame } => {
                let output = InitialOutput {
                    sources: &mut definition.result.seeds.sources,
                    edges: InitialEdges::Relation(&mut definition.result.edges),
                };
                definition.query.replay_initial(edge, origin, *frame, Some(output));
            }
            _ => definition.result.edges.push(edge.clone()),
        }
    }
}

struct InitialBindings<'a, 'g> {
    query: &'a Query<'g>,
    node: &'g Node,
    sources: &'a mut view::Edges<Origin>,
    spans: Vec<BorrowExpansion>,
    values: Vec<(usize, bounds::Clause)>,
}

impl InitialBindings<'_, '_> {
    unsafe extern "C" fn collect(context: Slot, index: usize) {
        let bindings = unsafe { &mut *context.cast::<Self>() };
        let edge = &bindings.node.edges[index];
        if let Op::Initial { origin, frame } = &edge.op {
            let output = InitialOutput { sources: bindings.sources, edges: InitialEdges::Values(&mut bindings.values) };
            bindings.query.replay_initial(edge, origin, *frame, Some(output));
            bindings.spans.push(BorrowExpansion { edge: index, end: bindings.values.len() });
        }
    }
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
        when: &bounds::Condition, publish: u32,
        target: unsafe extern "C" fn(Slot, &Origin, u32) -> u32,
        field: unsafe extern "C" fn(Slot, Borrowed, usize, &bounds::Clause) -> ReadReplayField,
        emit: unsafe extern "C" fn(Slot, usize, &bounds::Clause),
        advance: unsafe extern "C" fn(Slot, &bounds::Clause, &bounds::Clause, &bounds::Clause),
        query: unsafe extern "C" fn(&bounds::Clause) -> u32,
    ) -> WriteReplay;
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
    fn write(&mut self, write: &Write) -> WriteReplay {
        let fields = WalkSlice::optional(write.fields.as_deref());
        let targets = (&self.query.node(write.target).sources).into();
        let path = self.edge.when.path();
        let publish = u32::from(self.output.is_some());
        // The synchronous B visitor borrows both path handles and the original target tree.
        let decision = unsafe {
            replay_initial_write(
                ptr::from_mut(self).cast(), path, targets, fields, &write.when, publish,
                Self::target, Self::field, Self::emit, Self::advance, bounds::condition_query,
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
        let (word, value) = unsafe { *fields.cast::<(u32, usize)>().add(index) };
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

    unsafe extern "C" fn advance(context: Slot, unwritten: &bounds::Clause, hit: &bounds::Clause, miss: &bounds::Clause) {
        let replay = unsafe { &mut *context.cast::<Self>() };
        let no = bounds::Clause::either(&bounds::Clause::both(replay.edge.when.path(), unwritten), miss);
        let earlier = std::mem::take(&mut replay.earlier);
        replay.earlier = earlier.logical(bounds::Condition::paths(hit.clone(), no).negate(), false);
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::replay_content_write"]
    fn replay_content_write(
        context: Slot, path: &bounds::Clause, written: &bounds::Clause, fields: WalkSlice,
        bound: unsafe extern "C" fn(Slot) -> u32,
        targets: unsafe extern "C" fn(Slot) -> BorrowEdgeGroup,
        target: unsafe extern "C" fn(Slot, &Origin, &bounds::Clause, u32) -> u32,
        field: unsafe extern "C" fn(Slot, Borrowed, usize, *const bounds::Clause) -> ReadReplayField,
        add: unsafe extern "C" fn(Slot, usize, *const bounds::Clause) -> u32,
        publish: unsafe extern "C" fn(Slot, *const bounds::Clause, u32),
        query: unsafe extern "C" fn(&bounds::Clause) -> u32,
    ) -> WriteReplay;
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
    fn write(&mut self, write: &Write) -> WriteReplay {
        let fields = WalkSlice::optional(write.fields.as_deref());
        let path = self.path;
        let mut replay = ReadHistoryWrite {
            read: self, write, bound: None, target: None, not_written: None, incoming: Edges::default(),
        };
        unsafe {
            replay_content_write(
                ptr::from_mut(&mut replay).cast(), path, write.when.path(true), fields,
                ReadHistoryWrite::bound, ReadHistoryWrite::targets, ReadHistoryWrite::target,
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
    not_written: Option<bounds::Clause>,
    incoming: Edges<Origin>,
}

impl ReadHistoryWrite<'_, '_, '_> {
    fn unwritten(&mut self) -> &bounds::Clause {
        self.not_written.get_or_insert_with(|| self.write.when.assume(self.read.path, false))
    }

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
            || (!graph.variables.contains(&read_binding) && !graph.variables.contains(&write_binding)
                && graph.nodes[read_binding] == graph.nodes[write_binding]);
        if same_binding && origin.root == target.root && origin.base == target.base {
            replay.bound = Some((target, word));
            1
        } else {
            0
        }
    }

    unsafe extern "C" fn targets(context: Slot) -> BorrowEdgeGroup {
        let replay = unsafe { &*context.cast::<Self>() };
        (&replay.read.query.node(replay.write.target).sources).into()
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
        let (word, value) = unsafe { *fields.cast::<(u32, usize)>().add(index) };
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
            let query = replay.read.query;
            let value = query.node(value);
            if value.empty() && !replay.unwritten().possible() { return 0; }
            if let Some(path) = path {
                replay.incoming.union_restricted(&value.sources, path);
            } else {
                replay.incoming.union(&value.sources);
            }
        }
        1
    }

    unsafe extern "C" fn publish(context: Slot, miss: *const bounds::Clause, delayed: u32) {
        let replay = unsafe { &mut *context.cast::<Self>() };
        replay.read.delayed |= delayed != 0;
        let miss_path;
        let (written, unwritten) = if let Some(miss) = unsafe { miss.as_ref() } {
            miss_path = bounds::Clause::either(replay.unwritten(), miss);
            // The incoming sources already have their selected write paths.
            (None, &miss_path)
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
        let node = &self.graph.nodes[id];
        let mut sources = node.seeds.sources.clone();
        let mut bindings = InitialBindings { query: self, node, sources: &mut sources, spans: Vec::new(), values: Vec::new() };
        unsafe {
            collect_initial_bindings(
                WalkSlice::of(&node.edges), size_of::<Edge>(), std::mem::offset_of!(Edge, op),
                ptr::from_mut(&mut bindings).cast(), InitialBindings::collect,
            );
        }
        let InitialBindings { spans, values, .. } = bindings;
        sources.merge_evaluated(node.edges.len(), &spans, |index, expanded| {
            if expanded {
                let (from, path) = &values[index];
                return (path, Cow::Borrowed(self.node(*from)));
            }
            let edge = &node.edges[index];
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

    fn replay_writes<F: FnMut(&Write) -> WriteReplay>(&self, frame: Option<usize>, mut write: F) -> bool {
        unsafe extern "C" fn visit<F: FnMut(&Write) -> WriteReplay>(
            context: Slot,
            writes: Borrowed,
            index: usize,
        ) -> WriteReplay {
            let write = unsafe { &*writes.cast::<Write>().add(index) };
            let apply = unsafe { &mut *context.cast::<F>() };
            apply(write)
        }

        let graph = RelationView { base: self.graph, tail: &[], residual: None };
        unsafe {
            replay_relation_writes(ptr::from_ref(&graph).cast(), ptr::from_mut(&mut write).cast(),
                frame.unwrap_or(usize::MAX), walk_frame, visit::<F>) != 0
        }
    }

    fn local_definition(&self, id: usize) -> Cow<'g, Node> {
        let original = &self.graph.nodes[id];
        let mut definition = InitialDefinition { query: self, original, result: Node::default() };
        let expanded = unsafe {
            expand_initial_definition(
                WalkSlice::of(&original.edges), size_of::<Edge>(), std::mem::offset_of!(Edge, op),
                ptr::from_mut(&mut definition).cast(), InitialDefinition::begin, InitialDefinition::edge,
            )
        };
        if expanded != 0 { Cow::Owned(definition.result) } else { Cow::Borrowed(original) }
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
        let edge = self.graph.nodes[self.binding(id)].unseeded_edge()?;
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
