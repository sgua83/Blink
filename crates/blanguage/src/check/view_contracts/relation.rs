use super::*;
use bounds::RelationPath;
use view::{BorrowEdgeGroup, BorrowExpansion, BorrowVisibility, EdgeCombine, Edges};
use std::{borrow::Cow, ffi::c_void, ptr};

type Borrowed = *const c_void;
type Slot = *mut c_void;

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct PlanNode {
    first: usize,
    end: usize,
    flags: u64,
}

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct PlanState {
    pending: usize,
    users_start: usize,
    users_count: usize,
    feedback_pending: usize,
    changes: u64,
}

#[repr(C)]
struct PlanInput {
    rows: *const PlanNode,
    dependencies: *const usize,
    count: usize,
}

#[repr(C)]
struct PlanWorkspace {
    states: *mut PlanState,
    users: *mut usize,
    ready: *mut usize,
}

struct EvaluationGraph {
    rows: Vec<PlanNode>,
    dependencies: Vec<usize>,
    states: Vec<PlanState>,
    users: Vec<usize>,
    ready: Vec<usize>,
    ordinary: usize,
    inputs: usize,
}

impl EvaluationGraph {
    fn storage(&mut self) -> (PlanInput, PlanWorkspace) {
        (
            PlanInput { rows: self.rows.as_ptr(), dependencies: self.dependencies.as_ptr(), count: self.rows.len() },
            PlanWorkspace { states: self.states.as_mut_ptr(), users: self.users.as_mut_ptr(), ready: self.ready.as_mut_ptr() },
        )
    }

    fn acyclic(&mut self) -> bool {
        let (input, work) = self.storage();
        unsafe { count_acyclic(input, work) == self.ordinary }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::count_acyclic"]
    fn count_acyclic(input: PlanInput, work: PlanWorkspace) -> usize;
}

#[derive(Clone)]
pub(in crate::check) enum Epoch {
    Input,
    Local {
        memory: usize,
        snapshots: Option<Arc<[ValueSnapshot]>>,
        replayed: Arc<[usize]>,
    },
}
impl Epoch {
    fn local(memory: usize, snapshots: Option<Arc<[ValueSnapshot]>>) -> Self {
        Self::Local { memory, snapshots, replayed: Arc::default() }
    }
    fn key(&self)->Option<usize>{match self{Self::Input=>None,Self::Local{memory,..}=>Some(*memory)}}
}
impl PartialEq for Epoch{fn eq(&self,b:&Self)->bool{self.key()==b.key()}}
impl Eq for Epoch{}
impl PartialOrd for Epoch{fn partial_cmp(&self,b:&Self)->Option<std::cmp::Ordering>{Some(self.cmp(b))}}
impl Ord for Epoch{fn cmp(&self,b:&Self)->std::cmp::Ordering{self.key().cmp(&b.key())}}


#[derive(Clone,PartialEq,Eq,PartialOrd,Ord)]
enum Op { Identity, Position(address::Origin), Initial{origin:address::Origin,frame:Option<usize>}, Read{word:u32,epoch:Epoch,frame:Option<usize>}, Element{fields:Vec<usize>,index:Option<bounds::Selector>}, Projection(Vec<usize>), Resources, Owners, Select(Vec<Option<bounds::Selector>>) }

#[derive(Clone,PartialEq,Eq,PartialOrd,Ord)]
struct Edge { from:usize, op:Op, when:RelationPath }

#[derive(Clone,Default,PartialEq,Eq,PartialOrd,Ord)]
struct Node { seeds:Borrow, edges:Vec<Edge> }

#[derive(Clone,PartialEq,Eq,PartialOrd,Ord)]
struct Write { target:usize, fields:Option<Vec<(u32,usize)>>, when:bounds::Condition }

#[derive(Clone,PartialEq,Eq,PartialOrd,Ord)]
struct Frame { parent:Option<usize>, writes:Vec<Write> }

#[derive(Clone, Default)]
pub(in crate::check) struct Graph {
    nodes: Vec<Node>,
    variables: BTreeSet<usize>,
    frames: Vec<Frame>,
    inputs: BTreeMap<LoopInput, usize>,
}

#[repr(C)]
struct GraphOrderOperand {
    graph: Borrowed,
    nodes: usize,
    frames: usize,
}

#[repr(u32)]
enum GraphOrderPart { Node, Variables, Frame, Inputs }

#[repr(u32)]
enum GraphOrderMode { Full, Prefix }

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::compare_graph"]
    fn compare_graph(
        left: GraphOrderOperand,
        right: GraphOrderOperand,
        mode: GraphOrderMode,
        item: unsafe extern "C" fn(Borrowed, Borrowed, GraphOrderPart, usize) -> i32,
    ) -> i32;
}

impl Graph {
    fn order_operand(&self) -> GraphOrderOperand {
        GraphOrderOperand { graph: ptr::from_ref(self).cast(), nodes: self.nodes.len(), frames: self.frames.len() }
    }

    unsafe extern "C" fn equal_item(left: Borrowed, right: Borrowed, part: GraphOrderPart, index: usize) -> i32 {
        let (left, right) = unsafe { (&*left.cast::<Self>(), &*right.cast::<Self>()) };
        let equal = match part {
            GraphOrderPart::Node => left.nodes[index] == right.nodes[index],
            GraphOrderPart::Variables => left.variables == right.variables,
            GraphOrderPart::Frame => left.frames[index] == right.frames[index],
            GraphOrderPart::Inputs => left.inputs == right.inputs,
        };
        i32::from(!equal)
    }

    unsafe extern "C" fn order_item(left: Borrowed, right: Borrowed, part: GraphOrderPart, index: usize) -> i32 {
        let (left, right) = unsafe { (&*left.cast::<Self>(), &*right.cast::<Self>()) };
        let order = match part {
            GraphOrderPart::Node => left.nodes[index].cmp(&right.nodes[index]),
            GraphOrderPart::Variables => left.variables.cmp(&right.variables),
            GraphOrderPart::Frame => left.frames[index].cmp(&right.frames[index]),
            GraphOrderPart::Inputs => left.inputs.cmp(&right.inputs),
        };
        order as i32
    }
}

impl PartialEq for Graph {
    fn eq(&self, other: &Self) -> bool {
        unsafe { compare_graph(self.order_operand(), other.order_operand(), GraphOrderMode::Full, Self::equal_item) == 0 }
    }
}

impl Eq for Graph {}

impl PartialOrd for Graph {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(other)) }
}

impl Ord for Graph {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        unsafe { compare_graph(self.order_operand(), other.order_operand(), GraphOrderMode::Full, Self::order_item) }.cmp(&0)
    }
}


#[derive(Clone, Copy)]
#[repr(C)]
struct WalkSlice { data: Borrowed, count: usize }
impl WalkSlice {
    fn of<T>(values: &[T]) -> Self { Self { data: values.as_ptr().cast(), count: values.len() } }

    fn optional<T>(values: Option<&[T]>) -> Self {
        values.map_or(Self { data: ptr::null(), count: 0 }, Self::of)
    }
}

#[repr(C)]
struct WalkVisit { node: usize, read: u32 }
#[repr(C)]
struct WalkEdge { source: usize, frame: usize, read: u32 }
#[repr(C)]
struct WalkFrame { parent: usize, writes: WalkSlice }
#[repr(C)]
struct WalkWrite { target: usize, fields: WalkSlice }

#[repr(C)]
struct RelationSource {
    edges: unsafe extern "C" fn(Borrowed, usize) -> WalkSlice,
    edge: unsafe extern "C" fn(Borrowed, usize) -> WalkEdge,
    frame: unsafe extern "C" fn(Borrowed, usize) -> WalkFrame,
    write: unsafe extern "C" fn(Borrowed, usize) -> WalkWrite,
    field: unsafe extern "C" fn(Borrowed, usize) -> usize,
}

impl RelationSource {
    const GRAPH: Self = Self {
        edges: walk_edges, edge: walk_edge, frame: walk_frame, write: walk_write, field: walk_field,
    };
}

#[repr(C)]
struct WalkEdges {
    source: RelationSource,
    mark_frame: unsafe extern "C" fn(Slot, WalkVisit) -> u32,
    publish: unsafe extern "C" fn(Slot, WalkVisit),
}

#[repr(C)]
struct WalkLimits { nodes: usize, frames: usize }

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::match_relation"]
    fn match_relation(
        graph: Borrowed, context: Slot, limits: WalkLimits, root: usize, feedback: u32,
        source: RelationSource, accept: unsafe extern "C" fn(Borrowed, Slot, usize) -> u32,
    ) -> u32;
    #[link_name = "bootstrap.relation_order::reachable_relation"]
    fn reachable_relation(
        graph: Borrowed, limits: WalkLimits, root: usize, source: RelationSource, with_frames: u32,
    ) -> RelationSelection;
    #[link_name = "bootstrap.relation_order::release_reachable"]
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

    fn selected(self, root: usize, values: RelationValues<'_>) -> Graph {
        let reachable = self.reachable(root, true);
        let selection = reachable.0;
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
                selection, ptr::from_ref(&values).cast(), RelationSource::GRAPH, SelectedRelation::OUTPUT,
            );
        }
        selected.result.inputs.extend(self.base.inputs.iter().filter_map(|(&input, &id)| {
            let id = unsafe { compact_relation_index(selection, id) };
            (id != usize::MAX).then_some((input, id))
        }));
        selected.result
    }
}

unsafe extern "C" fn walk_edges(graph: Borrowed, node: usize) -> WalkSlice {
    let graph = unsafe { *graph.cast::<RelationView<'_>>() };
    WalkSlice::of(graph.node(node).edges)
}

unsafe extern "C" fn walk_edge(edges: Borrowed, index: usize) -> WalkEdge {
    let edge = unsafe { &*edges.cast::<Edge>().add(index) };
    let (frame, read) = match edge.op {
        Op::Read { frame, .. } => (frame, 1),
        Op::Initial { frame, .. } => (frame, 0),
        _ => (None, 0),
    };
    WalkEdge { source: edge.from, frame: frame.unwrap_or(usize::MAX), read }
}

unsafe extern "C" fn walk_frame(graph: Borrowed, frame: usize) -> WalkFrame {
    let graph = unsafe { *graph.cast::<RelationView<'_>>() };
    let original = &graph.base.frames[frame];
    let writes = graph.residual.and_then(|residual| residual.writes.get(&frame))
        .map_or(original.writes.as_slice(), Vec::as_slice);
    WalkFrame { parent: original.parent.unwrap_or(usize::MAX), writes: WalkSlice::of(writes) }
}

unsafe extern "C" fn walk_write(writes: Borrowed, index: usize) -> WalkWrite {
    let write = unsafe { &*writes.cast::<Write>().add(index) };
    WalkWrite { target: write.target, fields: WalkSlice::of(write.fields.as_deref().unwrap_or_default()) }
}

unsafe extern "C" fn walk_field(fields: Borrowed, index: usize) -> usize {
    unsafe { (*fields.cast::<(u32, usize)>().add(index)).1 }
}

#[derive(Clone, Copy)]
#[repr(C)]
struct RelationSelection {
    nodes: WalkSlice,
    frames: WalkSlice,
    root: usize,
}

#[repr(C)]
struct RelationOutput {
    node: unsafe extern "C" fn(Slot, usize, usize, usize) -> Slot,
    edge: unsafe extern "C" fn(Slot, Borrowed, usize, usize, usize, Borrowed),
    frame: unsafe extern "C" fn(Slot, usize, usize) -> Slot,
    write: unsafe extern "C" fn(Slot, Borrowed, usize, usize, Borrowed) -> Slot,
    field: unsafe extern "C" fn(Slot, Borrowed, usize, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::compact"]
    fn compact_relation(
        source: Borrowed, destination: Slot, selection: RelationSelection, bindings: Borrowed,
        graph: RelationSource, output: RelationOutput,
    );
    #[link_name = "bootstrap.relation_order::compact_index"]
    fn compact_relation_index(selection: RelationSelection, original: usize) -> usize;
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
        destination: Slot, edges: Borrowed, index: usize, from: usize, frame: usize, bindings: Borrowed,
    ) {
        let node = unsafe { &mut *destination.cast::<Node>() };
        let old = unsafe { &*edges.cast::<Edge>().add(index) };
        let values = unsafe { *bindings.cast::<RelationValues<'_>>() };
        append_relation_edge(node, old, from, frame, None, values);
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
    destination: Slot, edges: Borrowed, index: usize, from: usize, frame: usize, entry: Borrowed,
) {
    let node = unsafe { &mut *destination.cast::<Node>() };
    let old = unsafe { &*edges.cast::<Edge>().add(index) };
    let local = unsafe { entry.cast::<Epoch>().as_ref() };
    append_relation_edge(node, old, from, frame, local, RelationValues::Unchanged);
}

fn append_relation_edge(
    node: &mut Node, old: &Edge, from: usize, frame: usize, local: Option<&Epoch>, values: RelationValues<'_>,
) {
    let mut op = values.operation(&old.op);
    let parent = (frame != usize::MAX).then_some(frame);
    match &mut op {
        Op::Read { frame, epoch, .. } => {
            *frame = parent;
            if let Some(local) = local {
                *epoch = local.clone();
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
    #[link_name = "bootstrap.relation_order::import_relation"]
    fn import_relation_graph(
        graph: Borrowed, destination: Slot, root: usize, nodes: usize, frames: usize,
        offsets: RelationOffsets, entry: Borrowed, source: RelationSource, output: RelationOutput,
        bind_inputs: unsafe extern "C" fn(Slot, usize),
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

    unsafe extern "C" fn bind_inputs(context: Slot, offset: usize) {
        let import = unsafe { &mut *context.cast::<Self>() };
        for (input, id) in &import.graph.inputs {
            import.builder.graph.inputs.entry(*input).or_insert(offset + id);
        }
    }
}


struct PublicRelationValues<'a> {
    function: &'a Function,
    exposed: &'a BTreeMap<Origin, Borrow>,
    guards: &'a bounds::PublicGuards<'a>,
    relation: Option<&'a bounds::RelationGuards>,
    parameters: &'a BTreeMap<ValueIdentity, bounds::Proof>,
}

#[derive(Clone, Copy)]
enum RelationValues<'a> {
    Unchanged,
    Arguments(&'a BTreeMap<ValueIdentity, bounds::Proof>),
    Substitution(&'a BTreeMap<ValueIdentity, bounds::Proof>),
    Outputs(&'a bounds::OutputBindings),
    Public(&'a PublicRelationValues<'a>),
}

impl RelationValues<'_> {
    fn seed(self, seed: &Borrow) -> Borrow {
        match self {
            Self::Unchanged => seed.clone(),
            Self::Arguments(values) => seed.at_call(values),
            Self::Substitution(values) => seed.substitute_values(values),
            Self::Outputs(values) => seed.output_bound(values),
            Self::Public(public) => canonical_with_guards(
                seed.clone(), public.function, None, public.exposed, public.guards, BorrowProjection::Input,
            ),
        }
    }

    fn guard(self, guard: &RelationPath) -> RelationPath {
        match self {
            Self::Unchanged => guard.clone(),
            Self::Arguments(values) => RelationPath::Guard(guard.project(values)),
            Self::Substitution(values) => RelationPath::Cases(guard.condition().substitute_values(values)),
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
            Self::Arguments(values) => condition.at_call(values),
            Self::Substitution(values) => condition.substitute_values(values),
            Self::Outputs(values) => condition.output_bound(values),
            Self::Public(public) => condition.at_call(public.parameters),
        }
    }

    fn operation(self, op: &Op) -> Op {
        match (self, op) {
            (Self::Arguments(values), Op::Position(origin)) => Op::Position(origin.bound_at_call(values)),
            (Self::Substitution(values), Op::Position(origin)) => Op::Position(origin.substitute_values(values)),
            (Self::Outputs(values), Op::Position(origin)) => Op::Position(origin.bind_outputs(values)),
            (Self::Public(public), Op::Position(origin)) => {
                Op::Position(canonical_address(origin, public.function, public.exposed, public.guards))
            }
            (Self::Public(_), Op::Read { word, frame, .. }) => {
                Op::Read { word: *word, epoch: Epoch::Input, frame: *frame }
            }
            (Self::Arguments(values), _) => Self::selectors(op, |index| Origin::index_at_call(index, values)),
            (Self::Substitution(values), _) => Self::selectors(op, |index| Origin::index_substitute(index, values)),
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

#[repr(C)]
struct RelationValueOps {
    node: unsafe extern "C" fn(Slot, usize) -> usize,
    edge: unsafe extern "C" fn(Slot, usize, usize),
    frame: unsafe extern "C" fn(Slot, usize) -> usize,
    write: unsafe extern "C" fn(Slot, usize, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::bind_relation_values"]
    fn bind_relation_values(context: Slot, nodes: usize, frames: usize, ops: RelationValueOps);
}

struct BindRelation<'a> {
    source: &'a Graph,
    values: RelationValues<'a>,
    result: Graph,
}

impl BindRelation<'_> {
    const OPS: RelationValueOps = RelationValueOps {
        node: Self::node, edge: Self::edge, frame: Self::frame, write: Self::write,
    };

    unsafe extern "C" fn node(context: Slot, index: usize) -> usize {
        let binding = unsafe { &mut *context.cast::<Self>() };
        let original = &binding.source.nodes[index];
        let count = original.edges.len();
        binding.result.nodes.push(Node {
            seeds: binding.values.seed(&original.seeds),
            edges: Vec::with_capacity(count),
        });
        count
    }

    unsafe extern "C" fn edge(context: Slot, node: usize, index: usize) {
        let binding = unsafe { &mut *context.cast::<Self>() };
        let edge = &binding.source.nodes[node].edges[index];
        let when = binding.values.guard(&edge.when);
        let op = binding.values.operation(&edge.op);
        binding.result.nodes[node].edges.push(Edge { from: edge.from, op, when });
    }

    unsafe extern "C" fn frame(context: Slot, index: usize) -> usize {
        let binding = unsafe { &mut *context.cast::<Self>() };
        let original = &binding.source.frames[index];
        let count = original.writes.len();
        binding.result.frames.push(Frame { parent: original.parent, writes: Vec::with_capacity(count) });
        count
    }

    unsafe extern "C" fn write(context: Slot, frame: usize, index: usize) {
        let binding = unsafe { &mut *context.cast::<Self>() };
        let write = &binding.source.frames[frame].writes[index];
        binding.result.frames[frame].writes.push(Write {
            target: write.target,
            fields: write.fields.clone(),
            when: binding.values.condition(&write.when),
        });
    }
}

struct NormalizeRelation<'a> {
    graph: &'a mut Graph,
    normal: &'a mut bounds::Normalizer,
}

impl NormalizeRelation<'_> {
    const OPS: RelationValueOps = RelationValueOps {
        node: Self::node, edge: Self::edge, frame: Self::frame, write: Self::write,
    };

    unsafe extern "C" fn node(context: Slot, index: usize) -> usize {
        let scope = unsafe { &mut *context.cast::<Self>() };
        let node = &mut scope.graph.nodes[index];
        node.seeds.normalize_contract(scope.normal);
        node.edges.len()
    }

    unsafe extern "C" fn edge(context: Slot, node: usize, index: usize) {
        let scope = unsafe { &mut *context.cast::<Self>() };
        let edge = &mut scope.graph.nodes[node].edges[index];
        edge.when.normalize(scope.normal);
        if let Op::Position(position) = &mut edge.op {
            scope.normal.origin(position);
        }
    }

    unsafe extern "C" fn frame(context: Slot, index: usize) -> usize {
        let scope = unsafe { &*context.cast::<Self>() };
        scope.graph.frames[index].writes.len()
    }

    unsafe extern "C" fn write(context: Slot, frame: usize, index: usize) {
        let scope = unsafe { &mut *context.cast::<Self>() };
        let write = &mut scope.graph.frames[frame].writes[index];
        write.when = scope.normal.condition(&write.when);
    }
}

#[repr(C)]
struct PlanInputsHost {
    edges: WalkEdges,
    next: unsafe extern "C" fn(Slot) -> usize,
    variable: unsafe extern "C" fn(Borrowed, usize) -> u32,
    begin: unsafe extern "C" fn(Slot, usize),
    finish: unsafe extern "C" fn(Slot, usize) -> usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::prepare_plan_inputs"]
    fn prepare_plan_inputs(
        graph: Borrowed, work: Slot, roots: Slot, rows: *mut PlanNode, materialize: u32,
        host: PlanInputsHost,
    ) -> usize;
}

unsafe extern "C" fn next_relation_root<I: Iterator<Item = usize>>(roots: Slot) -> usize {
    unsafe { &mut *roots.cast::<I>() }.next().unwrap_or(usize::MAX)
}

struct PlanDependencies {
    row: usize,
    nodes: Vec<usize>,
    frames: Vec<usize>,
    dependencies: Vec<usize>,
}

impl PlanDependencies {
    fn host<I: Iterator<Item = usize>>() -> PlanInputsHost {
        PlanInputsHost {
            edges: WalkEdges {
                source: RelationSource::GRAPH, mark_frame: Self::mark_frame, publish: Self::publish,
            },
            next: next_relation_root::<I>, variable: Self::variable,
            begin: Self::begin, finish: Self::finish,
        }
    }

    unsafe extern "C" fn variable(graph: Borrowed, id: usize) -> u32 {
        let graph = unsafe { &*graph.cast::<RelationView<'_>>() };
        u32::from(graph.base.variables.contains(&id))
    }

    unsafe extern "C" fn begin(work: Slot, row: usize) {
        unsafe { &mut *work.cast::<Self>() }.row = row;
    }

    unsafe extern "C" fn mark_frame(work: Slot, visit: WalkVisit) -> u32 {
        let work = unsafe { &mut *work.cast::<Self>() };
        let last = &mut work.frames[visit.node];
        if *last == work.row { return 0; }
        *last = work.row;
        1
    }

    unsafe extern "C" fn publish(work: Slot, visit: WalkVisit) {
        let work = unsafe { &mut *work.cast::<Self>() };
        let last = &mut work.nodes[visit.node];
        if *last != work.row {
            *last = work.row;
            work.dependencies.push(visit.node);
        }
    }

    unsafe extern "C" fn finish(work: Slot, first: usize) -> usize {
        let work = unsafe { &mut *work.cast::<Self>() };
        work.dependencies[first..].sort_unstable();
        work.dependencies.len()
    }
}

#[derive(Clone,PartialEq,Eq,PartialOrd,Ord)]
enum Key { Loop(LoopInput), Read(ContentRead), Call(CallResult) }
type IdentityNext = unsafe extern "C" fn(Borrowed, usize) -> usize;

#[repr(C)]
struct IdentityFeedbackHost {
    edge: unsafe extern "C" fn(Borrowed, usize) -> usize,
    next: IdentityNext,
    exchange: unsafe extern "C" fn(Slot, usize, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::prune_identity_feedback"]
    fn prune_identity_feedback(
        graph: Borrowed, edges: Slot, count: usize, variable: usize, host: IdentityFeedbackHost,
    ) -> usize;
    #[link_name = "bootstrap.relation_order::resolve_identity_binding"]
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

unsafe extern "C" fn identity_feedback_destination(edges: Borrowed, index: usize) -> usize {
    let edge = unsafe { &*edges.cast::<Edge>().add(index) };
    if edge.op == Op::Identity { edge.from } else { usize::MAX }
}

unsafe extern "C" fn identity_feedback_next(graph: Borrowed, id: usize) -> usize {
    let graph = unsafe { &*graph.cast::<Graph>() };
    match graph.forwarding_edge(id) {
        Some(edge) if edge.op == Op::Identity => edge.from,
        _ => usize::MAX,
    }
}

unsafe extern "C" fn exchange_feedback_edges(edges: Slot, retained: usize, next: usize) {
    let edges = edges.cast::<Edge>();
    unsafe { ptr::swap(edges.add(retained), edges.add(next)) };
}

#[derive(Default)]
struct FramePrefix {
    through: usize,
    runs: Vec<PrefixBoundary>,
}

#[repr(C)]
struct PrefixBoundary {
    memory: usize,
    frame: usize,
}

#[repr(C)]
struct PrefixState {
    through: usize,
    runs: WalkSlice,
}

#[repr(C)]
struct PrefixHost {
    state: unsafe extern "C" fn(Slot) -> PrefixState,
    emit: unsafe extern "C" fn(Slot, usize, usize) -> usize,
    publish: unsafe extern "C" fn(Slot, usize, PrefixBoundary, u32, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::lexical_frame"]
    fn lexical_frame(context: Slot, memory: usize, host: PrefixHost) -> usize;
    #[link_name = "bootstrap.relation_order::label_lexical_frames"]
    fn label_lexical_frames(runs: WalkSlice, frames: *mut PrefixBoundary, count: usize);
}

#[repr(C)]
struct CarriedScope {
    first: usize,
    end: usize,
    backedge: Borrowed,
}

#[repr(C)]
struct CarriedWriteHost {
    next_scope: unsafe extern "C" fn(Slot) -> usize,
    history: unsafe extern "C" fn(Borrowed, usize) -> CarriedScope,
    memory_facts: unsafe extern "C" fn(Borrowed, usize) -> u32,
    consider: unsafe extern "C" fn(Borrowed, Slot, usize, usize, Borrowed) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::visit_carried_writes"]
    fn visit_carried_writes(
        function: Borrowed, scopes: Slot, consumer: Slot, host: CarriedWriteHost,
    ) -> u32;
}

type ActiveScopes<'a> = std::iter::Copied<std::collections::btree_set::Iter<'a, usize>>;

#[repr(C)]
struct HistoryRegisters {
    first: usize,
    end: usize,
}

#[repr(C)]
struct HistoryBindingsHost {
    next_scope: unsafe extern "C" fn(Slot) -> usize,
    registers: unsafe extern "C" fn(Borrowed, usize) -> HistoryRegisters,
    insert: unsafe extern "C" fn(Slot, usize, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::write_history_bindings"]
    fn write_history_bindings(
        function: Borrowed, output: Slot, source: Slot, active: Slot, prior: usize,
        host: HistoryBindingsHost,
    );
}

#[repr(C)]
struct MemoryCallFacts {
    memory: usize,
    deferred: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::find_memory_call"]
    fn find_memory_call(
        calls: WalkSlice, memory: usize, immediate: u32,
        facts: unsafe extern "C" fn(Borrowed, usize) -> MemoryCallFacts,
    ) -> usize;
}

impl Function {
    pub(super) fn visit_carried_writes<F>(&self, memory: usize, mut consumer: F) -> bool
    where
        F: FnMut(usize, usize, bounds::Clause) -> bool,
    {
        let mut scopes = self.uses[memory].active_loops.iter().copied();
        let host = CarriedWriteHost {
            next_scope: next_relation_root::<ActiveScopes<'_>>,
            history: Self::carried_scope,
            memory_facts: Self::carried_memory_facts,
            consider: Self::consider_carried_write::<F>,
        };
        unsafe {
            visit_carried_writes(
                ptr::from_ref(self).cast(), ptr::from_mut(&mut scopes).cast(),
                ptr::from_mut(&mut consumer).cast(), host,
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

    unsafe extern "C" fn consider_carried_write<F>(
        function: Borrowed, consumer: Slot, scope: usize, at: usize, backedge: Borrowed,
    ) -> u32
    where
        F: FnMut(usize, usize, bounds::Clause) -> bool,
    {
        let function = unsafe { &*function.cast::<Self>() };
        let backedge = unsafe { &*backedge.cast::<bounds::Clause>() };
        let prior = bounds::Clause::both(&function.uses[at].path, backedge);
        if !prior.possible() {
            return 0;
        }
        let consumer = unsafe { &mut *consumer.cast::<F>() };
        1 + u32::from(consumer(scope, at, prior))
    }
    pub(super) fn history_names(&self, at: usize, memory: usize, prior: Option<usize>)
        -> bounds::OutputBindings
    {
        let mut source = self.uses[at].active_loops.iter().copied();
        let mut active = self.uses[memory].active_loops.iter().copied();
        let mut names = bounds::OutputBindings::new();
        let host = HistoryBindingsHost {
            next_scope: next_relation_root::<ActiveScopes<'_>>,
            registers: Self::history_registers,
            insert: Self::insert_history_name,
        };
        unsafe {
            write_history_bindings(
                ptr::from_ref(self).cast(), ptr::from_mut(&mut names).cast(),
                ptr::from_mut(&mut source).cast(), ptr::from_mut(&mut active).cast(),
                prior.unwrap_or(usize::MAX), host,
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

    unsafe extern "C" fn insert_history_name(output: Slot, source: usize, destination: usize) {
        let names = unsafe { &mut *output.cast::<bounds::OutputBindings>() };
        names.insert(ValueIdentity::Register(source), ValueIdentity::Register(destination));
    }
    pub(in crate::check) fn call_at_memory(&self, memory: usize, immediate: bool) -> Option<(usize, &Call)> {
        let index = unsafe {
            find_memory_call(WalkSlice::of(&self.calls), memory, u32::from(immediate), Self::memory_call_facts)
        };
        self.calls.get(index).map(|call| (index, call))
    }

    unsafe extern "C" fn memory_call_facts(calls: Borrowed, index: usize) -> MemoryCallFacts {
        let call = unsafe { &*calls.cast::<Call>().add(index) };
        MemoryCallFacts { memory: call.memory, deferred: u32::from(call.deferred) }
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
}

#[repr(C)]
struct MemoryEventHost {
    usage: unsafe extern "C" fn(Borrowed, usize) -> MemoryUseFacts,
    call: unsafe extern "C" fn(Borrowed, usize) -> MemoryCallFacts,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::next_memory_event"]
    fn next_memory_event(uses: WalkSlice, calls: WalkSlice, cursor: Slot, host: MemoryEventHost) -> usize;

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
            next_memory_event(WalkSlice::of(&function.uses), WalkSlice::of(&function.calls), ptr::from_mut(&mut cursor).cast(), MemoryEventHost {
                usage: memory_use_facts, call: Function::memory_call_facts,
            })
        };
        Some((first, function.calls.get(call), &function.uses[first..cursor.next_use]))
    })
}

unsafe extern "C" fn memory_use_facts(uses: Borrowed, index: usize) -> MemoryUseFacts {
    let usage = unsafe { &*uses.cast::<Use>().add(index) };
    match &usage.requirement {
        Requirement::Memory { target: address::MemoryTarget::Call(target), .. } =>
            MemoryUseFacts { kind: 2, target: *target },
        Requirement::Memory { .. } => MemoryUseFacts { kind: 1, target: 0 },
        _ => MemoryUseFacts { kind: 0, target: 0 },
    }
}

#[repr(C)]
struct StoredUse {
    path: Borrowed,
    direct: Borrowed,
    fields: Borrowed,
}

#[repr(C)]
struct StoredLocationHost {
    usage: unsafe extern "C" fn(Borrowed, usize) -> StoredUse,
    call: unsafe extern "C" fn(Borrowed, usize) -> MemoryCallFacts,
    project: unsafe extern "C" fn(Slot, StoredUse, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::visit_stored_locations"]
    fn visit_stored_locations(uses: WalkSlice, calls: WalkSlice, context: Slot, host: StoredLocationHost);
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
            visit_stored_locations(WalkSlice::of(&self.uses), WalkSlice::of(&self.calls),
                ptr::from_mut(&mut context).cast(), StoredLocationHost {
                    usage: stored_use, call: Function::memory_call_facts, project: project_at::<F>,
                });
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

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::visit_content_history"]
    fn visit_content_history(
        uses: WalkSlice, calls: WalkSlice, limit: usize, context: Slot, host: MemoryEventHost,
        project: unsafe extern "C" fn(Slot, usize, usize),
    );
}

impl Function {
    pub(super) fn visit_content_history<F>(&self, limit: usize, project: F)
    where
        F: FnMut(usize, Option<(usize, &Call)>),
    {
        struct Projection<'a, F> {
            calls: &'a [Call],
            apply: F,
        }
        unsafe extern "C" fn project_at<F: FnMut(usize, Option<(usize, &Call)>)>(
            context: Slot, memory: usize, index: usize,
        ) {
            let context = unsafe { &mut *context.cast::<Projection<'_, F>>() };
            let call = context.calls.get(index).map(|call| (index, call));
            (context.apply)(memory, call);
        }

        let mut context = Projection { calls: &self.calls, apply: project };
        unsafe {
            visit_content_history(WalkSlice::of(&self.uses), WalkSlice::of(&self.calls), limit,
                ptr::from_mut(&mut context).cast(), MemoryEventHost {
                    usage: memory_use_facts, call: Function::memory_call_facts,
                }, project_at::<F>);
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

#[repr(u32)]
enum CaptureIndex { Ineligible, Whole, Concrete, Element }

#[repr(C)]
struct CaptureHost {
    candidate: unsafe extern "C" fn(Slot, usize) -> CaptureIndex,
    same_index: unsafe extern "C" fn(Slot, usize) -> u32,
    accept: unsafe extern "C" fn(Slot, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::collect_address_captures"]
    fn collect_address_captures(count: usize, indexed: u32, context: Slot, host: CaptureHost);
}

struct AddressCaptures<'a, 'env> {
    evaluation: &'a mut BorrowEvaluation<'env>,
    snapshots: &'a [ValueSnapshot],
    position: &'a Position,
    path: &'a bounds::Clause,
    index: Option<bounds::Operand>,
    replayed: &'a [usize],
    value: Option<Borrow>,
}

impl AddressCaptures<'_, '_> {
    unsafe extern "C" fn candidate(context: Slot, at: usize) -> CaptureIndex {
        let read = unsafe { &mut *context.cast::<Self>() };
        let snapshot = &read.snapshots[at];
        if snapshot.scalar != Scalar::U64 {
            return CaptureIndex::Ineligible;
        }
        let same = match (&snapshot.position, read.position) {
            (Position::Borrowed(borrow, base, word), Position::Borrowed(expected, layout, offset)) =>
                word == offset && base == layout && read.evaluation.evaluate(borrow) == **expected,
            (Position::Borrowed(..), _) => false,
            (position, expected) => position == expected,
        };
        if !same {
            return CaptureIndex::Ineligible;
        }
        match snapshot.index {
            None => CaptureIndex::Whole,
            Some(bounds::Operand::Value(ValueIdentity::ElementIndex(_))) => CaptureIndex::Element,
            Some(_) => CaptureIndex::Concrete,
        }
    }

    unsafe extern "C" fn same_index(context: Slot, at: usize) -> u32 {
        let read = unsafe { &*context.cast::<Self>() };
        u32::from(read.snapshots[at].index.zip(read.index).is_some_and(|(selected, index)|
            bounds::Condition::index_equal(selected, index).truth_in(read.path) == Some(true)))
    }

    fn before_replay(&self, snapshot: &ValueSnapshot) -> Borrow {
        let mut value = snapshot.proof.view_borrow(0);
        if self.replayed.is_empty() {
            return value;
        }
        // Replay owns these writes. Recover the value saved before each write.
        let mut pending: Vec<_> = std::mem::take(&mut value.reads).into_entries().collect();
        while let Some((read, path)) = pending.pop() {
            if let ContentRead::Snapshot { memory, position, index, initial, .. } = &read
                && self.replayed.contains(memory) && *position == snapshot.position && *index == snapshot.index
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
        let initial = read.before_replay(snapshot);
        let value = read.evaluation.evaluate(&initial);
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

impl BorrowEvaluation<'_> {
    pub(super) fn captured_address(&mut self, origin: &address::Origin, word: u32,
        position: Option<&Position>, memory: usize, snapshots: &[ValueSnapshot], replayed: &[usize],
    ) -> Option<Borrow> {
        if snapshots.is_empty() {
            return None;
        }
        let (position, index) = match &origin.root {
            address::Root::Resource { borrow, index } | address::Root::Dataset { borrow, index } => {
                let offset = content_word(origin, word)?;
                (Cow::Owned(Position::Borrowed(Arc::new(borrow.clone()), origin.base.clone(), offset)), *index)
            }
            _ => (Cow::Borrowed(position?), None),
        };
        let path = &self.function.uses[memory].path;
        let mut read = AddressCaptures { evaluation: self, snapshots, position: &position, path, index, replayed, value: None };
        let host = CaptureHost {
            candidate: AddressCaptures::candidate,
            same_index: AddressCaptures::same_index,
            accept: AddressCaptures::accept,
        };
        unsafe {
            collect_address_captures(snapshots.len(), u32::from(index.is_some()), ptr::from_mut(&mut read).cast(), host);
        }
        read.value
    }
}

struct Builder<'a> { function:&'a Function,state:LoopScope<'a>,known:&'a States,keys:BTreeMap<Key,usize>,prefix:FramePrefix,graph:Graph,parameters:BTreeMap<ValueIdentity,usize> }
impl Builder<'_> {
    fn empty(&mut self)->usize{let id=self.graph.nodes.len();self.graph.nodes.push(Node::default());id}
    fn edge(&mut self,to:usize,from:usize,op:Op,when:bounds::Clause){self.graph.nodes[to].edges.push(Edge{from,op,when:RelationPath::Guard(when)})}
    fn borrow(&mut self,value:&Borrow,epoch:&Epoch)->usize{let id=self.empty();self.fill(id,value,epoch);id}
    fn read(&mut self, to: usize, from: usize, word: u32, mut epoch: Epoch, when: RelationPath) -> bool {
        let (frame, carried) = self.read_frame(&mut epoch);
        self.graph.nodes[to].edges.push(Edge { from, op: Op::Read { word, epoch, frame }, when });
        carried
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
        if let Some((_, call)) = self.function.call_at_memory(memory, false) {
            for access in &self.known[&call.function].interface.access {
                if let Access::Stored { borrows, word, value, when } = access {
                    let target = self.borrow(&bind(call_content_sources(borrows, call, &call.arguments)
                        .at_call(&call.arguments)), &Epoch::Input);
                    let value = self.borrow(&bind(call_content_sources(value, call, &call.arguments)
                        .at_call(&call.arguments)), &Epoch::Input);
                    writes.push(Write {
                        target,
                        fields: Some(vec![(*word, value)]),
                        when: when.at_call(&call.arguments).output_bound(names),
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

    fn frame(&mut self, memory: usize) -> Option<usize> {
        let host = PrefixHost {
            state: Self::prefix_state, emit: Self::emit_prefix_frame, publish: Self::publish_prefix_frame,
        };
        let frame = unsafe { lexical_frame(ptr::from_mut(self).cast(), memory, host) };
        (frame != usize::MAX).then_some(frame)
    }

    unsafe extern "C" fn prefix_state(context: Slot) -> PrefixState {
        let builder = unsafe { &*context.cast::<Self>() };
        let prefix = &builder.prefix;
        PrefixState { through: prefix.through, runs: WalkSlice::of(&prefix.runs) }
    }

    unsafe extern "C" fn emit_prefix_frame(context: Slot, at: usize, parent: usize) -> usize {
        let builder = unsafe { &mut *context.cast::<Self>() };
        builder.prefix.through = at + 1;
        let mut writes = builder.writes(at, &bounds::OutputBindings::new());
        if writes.is_empty() {
            return usize::MAX;
        }
        let execution = bounds::Condition::execution(&builder.function.uses[at].path);
        for write in &mut writes {
            write.when = write.when.clone().logical(execution.clone(), false);
        }
        let id = builder.graph.frames.len();
        builder.graph.frames.push(Frame { parent: (parent != usize::MAX).then_some(parent), writes });
        id
    }

    unsafe extern "C" fn publish_prefix_frame(
        context: Slot,
        position: usize,
        boundary: PrefixBoundary,
        restore: u32,
        previous: usize,
    ) {
        let builder = unsafe { &mut *context.cast::<Self>() };
        let runs = &mut builder.prefix.runs;
        let memory = boundary.memory;
        runs.insert(position, boundary);
        if restore != 0 {
            runs.insert(position + 1, PrefixBoundary { memory: memory + 1, frame: previous });
        }
    }

    fn read_frame(&mut self, epoch: &mut Epoch) -> (Option<usize>, bool) {
        let Epoch::Local { memory, snapshots, replayed } = epoch else { return (None, false); };
        let memory = *memory;
        let mut current = self.frame(memory);
        let mut frames = Vec::new();
        while let Some(frame) = current {
            frames.push(PrefixBoundary { memory: usize::MAX, frame });
            current = self.graph.frames[frame].parent;
        }
        unsafe {
            label_lexical_frames(WalkSlice::of(&self.prefix.runs), frames.as_mut_ptr(), frames.len());
        }
        let function = self.function;
        let path = &function.uses[memory].path;
        let mut parent = None;
        let mut normal = bounds::Normalizer::new();
        let mut replayed_events = Vec::new();
        let carried = function.visit_carried_writes(memory, |scope, at, prior| {
            let names = function.history_names(at, memory, Some(scope));
            let prior = prior.output_bound(&names);
            let mut writes = self.writes(at, &names);
            for write in &mut writes {
                // An earlier iteration may contribute this write. The current
                // read can still be reached without that iteration's write.
                write.when = bounds::Condition::paths(
                    write.when.assume(&prior, true), bounds::Clause::default(),
                );
            }
            if !writes.is_empty() {
                let id = self.graph.frames.len();
                self.graph.frames.push(Frame { parent, writes });
                parent = Some(id);
            }
            false
        });
        for PrefixBoundary { memory: at, frame: id } in frames.into_iter().rev() {
            let names = function.history_names(at, memory, None);
            let mut writes = if names.is_empty() {
                self.graph.frames[id].writes.clone()
            } else {
                let execution = bounds::Condition::execution(&function.uses[at].path).output_bound(&names);
                let mut writes = self.writes(at, &names);
                for write in &mut writes {
                    write.when = write.when.clone().logical(execution.clone(), false);
                }
                writes
            };
            for write in &mut writes {
                write.when = normal.condition(&bounds::Condition::paths(
                    write.when.assume(path, true), write.when.assume(path, false),
                ));
            }
            if snapshots.is_some() && !writes.is_empty() {
                replayed_events.push(at);
            }
            let frame=Frame{parent,writes};let id=match self.graph.frames.iter().position(|f|*f==frame){Some(id)=>id,None=>{let id=self.graph.frames.len();self.graph.frames.push(frame);id}};parent=Some(id);
        }
        if let Some(observe) = &self.known.observe {
            observe(self.state.name, crate::compiler::BorrowSolveStorage::ReadFrame {
                memory, tables: normal.storage(),
            });
        }
        *replayed = replayed_events.into();
        (parent, carried)
    }
    fn key(&mut self,key:Key)->usize{
        if let Some(&id)=self.keys.get(&key){return id;}
        let id=self.empty();self.keys.insert(key.clone(),id);
        match key{
            Key::Loop(input)=>{self.graph.inputs.insert(input,id);self.graph.variables.insert(id);self.fill(id,&self.function.loops[&input].borrow.clone(),&Epoch::Input)},
            Key::Read(ContentRead::Relation { memory, graph, root, snapshots }) => {
                let mut epoch = Epoch::local(memory, snapshots);
                let (prefix, _) = self.read_frame(&mut epoch);
                let from = self.import(&graph, root, prefix, &epoch);
                self.edge(id, from, Op::Identity, bounds::Clause::default());
            },
            Key::Read(ContentRead::Value { memory, word, borrow, snapshots }) => {
                let from = self.borrow(&borrow, &Epoch::Input);
                let when = RelationPath::Cases(bounds::Condition::execution(&self.function.uses[memory].path));
                if self.read(id, from, word, Epoch::local(memory, Some(snapshots)), when) {
                    self.graph.variables.insert(id);
                }
            },
            Key::Read(ContentRead::Call { memory, origin, word, snapshots }) => {
                let from = self.position(&origin, &Epoch::Input);
                let when = RelationPath::Cases(bounds::Condition::execution(&self.function.uses[memory].path));
                if self.read(id, from, word, Epoch::local(memory, snapshots), when) {
                    self.graph.variables.insert(id);
                }
            },
            Key::Read(ContentRead::Snapshot{memory,position:Position::Local(slot),initial,..})=>{
                let from=self.borrow(&initial.view_borrow(0),&Epoch::Input);
                let writes = self.writes(memory, &bounds::OutputBindings::new());
                let frame = if writes.is_empty() {
                    None
                } else {
                    let id = self.graph.frames.len();
                    self.graph.frames.push(Frame { parent: None, writes });
                    Some(id)
                };
                let layout=address::Layout::of(&Ty::scalar(Scalar::U64));
                let origin=address::Origin{root:address::Root::Local{base:slot,len:1},layout:layout.clone(),base:layout,words:Arc::from([0]),positions:vec![Position::Local(slot)].into(),writable:true,initialized:Arc::from([true])};
                let path = self.function.uses[memory].path.clone();
                self.graph.nodes[id].edges.push(Edge {
                    from,
                    op: Op::Initial { origin, frame },
                    when: RelationPath::Cases(bounds::Condition::paths(path, bounds::Clause::impossible())),
                });
            },
            Key::Read(read)=>{
                let epoch=match &read{ContentRead::Snapshot{memory,..}|ContentRead::Returned{memory}=>Epoch::local(*memory,None),_=>Epoch::Input};
                let mut evaluation=BorrowEvaluation{function:self.function,state:self.state,known:self.known,expand_loops:false,deferred_reads:true,loop_bindings:None,values:BTreeMap::new(),stored: None, exit_writes: None,stored_paths:Default::default()};let value=evaluation.content_read(&read,LoopSources::Deferred);self.fill(id,&value,&epoch);
            },
            Key::Call(result)=>{let call=&self.function.calls[result.call];let value=self.known[&call.function].interface.outputs.get(&result.output).map(|output|call_content_sources(output,call,&call.arguments).at_call(&call.arguments)).unwrap_or_else(||Borrow::source(Origin::Unresolved));self.fill(id,&value,&Epoch::local(call.memory,call.snapshots.clone()));},
        }id
    }
    fn import(&mut self, graph: &Graph, root: usize, prefix: Option<usize>, entry: &Epoch) -> usize {
        let offsets = RelationOffsets {
            nodes: self.graph.nodes.len(),
            frames: self.graph.frames.len(),
            prefix: prefix.unwrap_or(usize::MAX),
        };
        self.graph.nodes.resize_with(offsets.nodes + graph.nodes.len(), Node::default);
        let source = RelationView { base: graph, tail: &[], residual: None };
        let entry: Borrowed = match entry {
            Epoch::Input => ptr::null(),
            Epoch::Local { .. } => ptr::from_ref(entry).cast(),
        };
        let mut import = RelationImport { builder: self, graph };
        unsafe {
            import_relation_graph(ptr::from_ref(&source).cast(), ptr::from_mut(&mut import).cast(),
                root, graph.nodes.len(), graph.frames.len(), offsets, entry, RelationSource::GRAPH,
                RelationImport::OUTPUT, RelationImport::bind_inputs)
        }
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
            loop_bindings: None, values: BTreeMap::new(), stored: None, exit_writes: None,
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
    fn builder<'a>(function:&'a Function,state:LoopScope<'a>,known:&'a States)->Builder<'a>{Builder{function,state,known,keys:BTreeMap::new(),prefix:FramePrefix::default(),graph:Self::default(),parameters:BTreeMap::new()}}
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
            loop_bindings: None, values: BTreeMap::new(), stored: None, exit_writes: None,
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
            loop_bindings: None, values: BTreeMap::new(), stored: None, exit_writes: None,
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
        inputs: &BTreeSet<LoopInput>, function: &Function, name: &str, known: &States,
    ) -> Option<Arc<Self>> {
        if inputs.is_empty() {
            return None;
        }
        let mut builder = Self::builder(function, LoopScope { name, loops: None }, known);
        for &input in inputs {
            builder.key(Key::Loop(input));
        }
        builder.graph.remove_identity_feedback();
        Some(Arc::new(builder.graph))
    }

    pub(super) fn input_root(&self, input: LoopInput) -> usize {
        self.inputs[&input]
    }
    pub(super) fn bind(&self,root:usize,function:&Function,state:LoopScope<'_>,known:&States)->(Arc<Self>,usize){let mut b=Self::builder(function,state,known);let root=b.import(self,root,None,&Epoch::Input);(Arc::new(b.graph),root)}
    pub(super) fn loop_content(read: &ContentRead, function: &Function, state: LoopScope<'_>, known: &States)
        -> (Arc<Self>, usize)
    {
        let mut builder = Self::builder(function, state, known);
        let root = builder.key(Key::Read(read.clone()));
        (Arc::new(builder.graph), root)
    }

    pub(super) fn bind_incoming(
        &self, root: usize, memory: usize, snapshots: Option<Arc<[ValueSnapshot]>>,
        function: &Function, state: LoopScope<'_>, known: &States,
    ) -> (Arc<Self>, usize) {
        let mut builder = Self::builder(function, state, known);
        let mut epoch = Epoch::local(memory, snapshots);
        let (prefix, _) = builder.read_frame(&mut epoch);
        let root = builder.import(self, root, prefix, &epoch);
        (Arc::new(builder.graph), root)
    }
    fn remove_identity_feedback(&mut self) {
        for &variable in &self.variables {
            let mut edges = std::mem::take(&mut self.nodes[variable].edges);
            let retained = unsafe {
                prune_identity_feedback(
                    std::ptr::from_ref(self).cast(), edges.as_mut_ptr().cast(), edges.len(), variable,
                    IdentityFeedbackHost {
                        edge: identity_feedback_destination, next: identity_feedback_next, exchange: exchange_feedback_edges,
                    },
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

    fn evaluation_graph<I: ExactSizeIterator<Item = usize>>(
        &self, mut reachable: I, evaluate: bool,
    ) -> EvaluationGraph {
        let mut rows = vec![PlanNode::default(); self.nodes.len()];
        let reachable_nodes = reachable.len();
        let (ordinary_nodes, dependencies) = {
            let graph = RelationView { base: self, tail: &[], residual: None };
            let mut work = PlanDependencies {
                row: usize::MAX, nodes: vec![usize::MAX; self.nodes.len()],
                frames: vec![usize::MAX; self.frames.len()], dependencies: Vec::new(),
            };
            let ordinary_nodes = unsafe {
                prepare_plan_inputs(
                    ptr::from_ref(&graph).cast(), ptr::from_mut(&mut work).cast(),
                    ptr::from_mut(&mut reachable).cast(), rows.as_mut_ptr(), u32::from(evaluate),
                    PlanDependencies::host::<I>(),
                )
            };
            (ordinary_nodes, work.dependencies)
        };

        EvaluationGraph {
            states: vec![PlanState::default(); rows.len()],
            users: Vec::with_capacity(dependencies.len()),
            ready: Vec::with_capacity(ordinary_nodes),
            rows, dependencies, ordinary: ordinary_nodes, inputs: reachable_nodes - ordinary_nodes,
        }
    }
    pub(in crate::check) fn selected(&self, root: usize) -> Self {
        RelationView { base: self, tail: &[], residual: None }.selected(root, RelationValues::Unchanged)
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

        let mut graph = self.as_ref().clone();
        let id = graph.nodes.len();
        graph.nodes.push(selected);
        Borrow::source(Origin::Relation(Arc::new(graph), id))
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
    pub(in crate::check) fn at_call(&self, root: usize, values: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        RelationView { base: self, tail: &[], residual: None }.selected(root, RelationValues::Arguments(values))
    }

    pub(in crate::check) fn substitute_values(&self, values: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        self.bind_values(RelationValues::Substitution(values))
    }

    pub(in crate::check) fn output_bound(&self, values: &bounds::OutputBindings) -> Self {
        self.bind_values(RelationValues::Outputs(values))
    }

    fn bind_values(&self, values: RelationValues<'_>) -> Self {
        let mut binding = BindRelation {
            source: self,
            values,
            result: Self {
                nodes: Vec::with_capacity(self.nodes.len()),
                variables: self.variables.clone(),
                frames: Vec::with_capacity(self.frames.len()),
                inputs: match values {
                    RelationValues::Public(_) => BTreeMap::new(),
                    _ => self.inputs.clone(),
                },
            },
        };
        unsafe {
            bind_relation_values(
                ptr::from_mut(&mut binding).cast(), self.nodes.len(), self.frames.len(), BindRelation::OPS,
            );
        }
        binding.result
    }

    pub(in crate::check) fn normalize(&mut self, normal: &mut bounds::Normalizer) {
        let nodes = self.nodes.len();
        let frames = self.frames.len();
        let mut scope = NormalizeRelation { graph: self, normal };
        unsafe {
            bind_relation_values(ptr::from_mut(&mut scope).cast(), nodes, frames, NormalizeRelation::OPS);
        }
    }

    pub(super) fn canonical(
        &self, function: &Function, exposed: &BTreeMap<Origin, Borrow>,
        guards: &bounds::PublicGuards<'_>,
    ) -> Self {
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
        self.bind_values(RelationValues::Public(&public))
    }
    pub(in crate::check) fn extension(&self, other: &Graph) -> bool {
        unsafe { compare_graph(self.order_operand(), other.order_operand(), GraphOrderMode::Prefix, Self::equal_item) == 0 }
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
                graph.limits(), schedule_flags.as_ptr(),
                RelationSource::GRAPH, ResidualProjection::OUTPUT,
            );
        }
        projection.result
    }
    fn rebind<'r>(&self, value: &Borrow, residual: &impl Fn() -> &'r ResidualRelation) -> Borrow {
        value.map_sources(|source|match source{
            Origin::Relation(graph, root) if self.extension(&graph) => {
                let tail = &graph.nodes[self.nodes.len()..];
                let selected = RelationView { base: self, tail, residual: Some(residual()) }
                    .selected(root, RelationValues::Unchanged);
                Borrow::source(Origin::Relation(Arc::new(selected), 0))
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
        let mut graph = self.evaluation_graph(self.reachable(root).nodes().iter().copied(), true);
        let mut flags = vec![0; self.nodes.len()];
        let mut solve = RelationSolve {
            root, graph: self, evaluation, loop_scopes, variables: BTreeMap::new(),
            values: BTreeMap::new(), next: Vec::new(), memo: BTreeMap::new(), stored: None,
        };
        solve.run(&mut graph, &mut flags);
        let query = Query {
            graph: self, variables: &solve.variables, values: &solve.values,
        };
        let value = query.node(root);
        let residual = std::cell::OnceCell::new();
        self.rebind(value, &|| residual.get_or_init(|| self.residual(&query, &flags)))
    }
}
#[repr(C)]
struct RoundSchedule {
    graph: PlanInput,
    work: PlanWorkspace,
    schedule_flags: *mut u8,
    inputs: *mut usize,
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

#[repr(C)]
struct PathComparison {
    next: unsafe extern "C" fn(Slot) -> RoundEdges,
    same_source: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
    prove: unsafe extern "C" fn(Slot, WalkSlice) -> PathEquivalence,
}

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
    let comparison = PathComparison {
        next: OutputPathComparison::next, same_source: RoundEdges::same_source,
        prove: OutputPathComparison::prove,
    };
    match unsafe { compare_relation_paths(ptr::from_mut(&mut current).cast(), comparison) } {
        PathEquivalence::Different => Ok(false),
        PathEquivalence::Equivalent => Ok(true),
        PathEquivalence::ResourceError => Err(unsafe { current.error.assume_init() }),
    }
}

#[repr(C)]
struct RoundHost {
    bind_inputs: unsafe extern "C" fn(Slot, WalkSlice),
    evaluate: unsafe extern "C" fn(Slot, usize, u32),
    observe: unsafe extern "C" fn(Slot),
    edges: unsafe extern "C" fn(Slot, usize) -> RoundEdges,
    same_source: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
    equivalent_path: unsafe extern "C" fn(&bounds::Clause, &bounds::Clause) -> u32,
    forget: unsafe extern "C" fn(Slot, usize),
    advance: unsafe extern "C" fn(Slot),
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::compare_relation_paths"]
    fn compare_relation_paths(context: Slot, comparison: PathComparison) -> PathEquivalence;
    #[link_name = "bootstrap.relation_order::solve_relation"]
    fn solve_relation(context: Slot, schedule: RoundSchedule, host: RoundHost);
}

struct RelationSolve<'graph, 'scope> {
    root: usize,
    graph: &'graph Arc<Graph>,
    evaluation: &'scope BorrowEvaluation<'scope>,
    loop_scopes: BTreeMap<usize, (usize, &'scope LoopHistory)>,
    variables: BTreeMap<usize, Borrow>,
    values: BTreeMap<usize, Borrow>,
    next: Vec<(usize, Borrow)>,
    memo: BTreeMap<(LoopSources, super::EvaluationInput), Borrow>,
    stored: Option<Arc<super::StoredLocations>>,
}

impl RelationSolve<'_, '_> {
    fn run(&mut self, graph: &mut EvaluationGraph, flags: &mut [u8]) {
        let mut inputs = Vec::<usize>::with_capacity(graph.inputs);
        let (graph, work) = graph.storage();
        let schedule = RoundSchedule {
            graph, work, schedule_flags: flags.as_mut_ptr(), inputs: inputs.as_mut_ptr(),
        };
        let host = RoundHost {
            bind_inputs: Self::bind_inputs, evaluate: Self::evaluate, observe: Self::observe,
            edges: Self::edges, same_source: RoundEdges::same_source, equivalent_path: Self::equivalent_path,
            forget: Self::forget, advance: Self::advance,
        };
        unsafe { solve_relation(ptr::from_mut(self).cast(), schedule, host) };
    }

    unsafe extern "C" fn bind_inputs(context: Slot, inputs: WalkSlice) {
        let solve = unsafe { &mut *context.cast::<Self>() };
        // B has filled the input slots and borrows them through this invocation.
        let ids = unsafe { std::slice::from_raw_parts(inputs.data.cast::<usize>(), inputs.count) };
        solve.variables.extend(ids.iter().map(|&id| (id, Borrow::default())));
    }

    unsafe extern "C" fn evaluate(context: Slot, id: usize, input: u32) {
        let solve = unsafe { &mut *context.cast::<Self>() };
        let evaluation = solve.evaluation;
        let bindings = LoopBindings {
            outer: evaluation.loop_bindings, inputs: &solve.graph.inputs, values: &solve.variables,
        };
        let mut scope = BorrowEvaluation {
            function: evaluation.function,
            state: evaluation.state,
            known: evaluation.known,
            expand_loops: evaluation.expand_loops,
            deferred_reads: evaluation.deferred_reads,
            loop_bindings: Some(&bindings),
            values: std::mem::take(&mut solve.memo),
            stored: solve.stored.take(),
            exit_writes: None,
            stored_paths: super::StoredPaths::Borrowed(evaluation.stored_paths.paths()),
        };
        let query = Query {
            graph: solve.graph, variables: &solve.variables, values: &solve.values,
        };
        let mut value = query.definition(id, &mut scope);
        solve.memo = scope.values;
        solve.stored = scope.stored;
        if input == 0 {
            solve.values.insert(id, value);
            return;
        }
        if let Some((level, history)) = solve.loop_scopes.get(&id) {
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
        solve.next.push((id, value));
    }

    unsafe extern "C" fn observe(context: Slot) {
        let solve = unsafe { &*context.cast::<Self>() };
        if let Some(observe) = &solve.evaluation.known.observe {
            use crate::compiler::{AnalysisStorage, BorrowSolveStorage};
            observe(solve.evaluation.state.name, BorrowSolveStorage::Relation {
                root: solve.root,
                nodes: AnalysisStorage::vector(&solve.graph.nodes),
                frames: AnalysisStorage::vector(&solve.graph.frames),
                resolved: AnalysisStorage::entries::<usize, Borrow>(solve.values.len(), None),
                previous_inputs: AnalysisStorage::entries::<usize, Borrow>(solve.variables.len(), None),
                next_inputs: AnalysisStorage::vector(&solve.next),
            });
        }
    }

    unsafe extern "C" fn edges(context: Slot, index: usize) -> RoundEdges {
        let solve = unsafe { &*context.cast::<Self>() };
        let (id, value) = &solve.next[index];
        RoundEdges::borrow(&solve.variables[id].sources, &value.sources)
    }

    unsafe extern "C" fn equivalent_path(left: &bounds::Clause, right: &bounds::Clause) -> u32 {
        u32::from(right.equivalent(left))
    }

    unsafe extern "C" fn forget(context: Slot, id: usize) {
        let solve = unsafe { &mut *context.cast::<Self>() };
        solve.values.remove(&id);
    }

    unsafe extern "C" fn advance(context: Slot) {
        let solve = unsafe { &mut *context.cast::<Self>() };
        solve.variables.extend(std::mem::take(&mut solve.next));
        solve.memo.clear();
        solve.stored = None;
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

#[repr(C)]
struct ResidualOutput {
    node: unsafe extern "C" fn(Slot, usize, u32, u32),
    keep: unsafe extern "C" fn(Slot, usize) -> u32,
    writes: unsafe extern "C" fn(Slot, usize, usize, usize),
    field: unsafe extern "C" fn(Slot, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::project_return"]
    fn project_relation_return(
        graph: Borrowed, output: Slot, limits: WalkLimits, schedule_flags: *const u8,
        source: RelationSource, host: ResidualOutput,
    );
}

struct ResidualProjection<'q, 'g> {
    query: &'q Query<'g>,
    result: ResidualRelation,
}

impl ResidualProjection<'_, '_> {
    const OUTPUT: ResidualOutput = ResidualOutput {
        node: Self::node, keep: Self::keep, writes: Self::writes, field: Self::field,
    };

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

#[repr(C)]
struct InitialDefinitionHost {
    initial: unsafe extern "C" fn(Borrowed, usize) -> u32,
    begin: unsafe extern "C" fn(Slot, usize),
    edge: unsafe extern "C" fn(Slot, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::expand_initial_definition"]
    fn expand_initial_definition(context: Slot, count: usize, host: InitialDefinitionHost) -> u32;

    #[link_name = "bootstrap.relation_order::collect_initial_bindings"]
    fn collect_initial_bindings(context: Slot, count: usize, visit: unsafe extern "C" fn(Slot, usize));
}

struct InitialDefinition<'q, 'g> {
    query: &'q Query<'g>,
    original: &'g Node,
    result: Node,
}

impl InitialDefinition<'_, '_> {
    const HOST: InitialDefinitionHost = InitialDefinitionHost {
        initial: Self::initial, begin: Self::begin, edge: Self::edge,
    };

    unsafe extern "C" fn initial(context: Borrowed, index: usize) -> u32 {
        let definition = unsafe { &*context.cast::<Self>() };
        u32::from(matches!(definition.original.edges[index].op, Op::Initial { .. }))
    }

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

#[repr(C)]
struct InitialWrite {
    targets: BorrowEdgeGroup,
    fields: WalkSlice,
    yes: *const bounds::Clause,
    no: *const bounds::Clause,
}

#[repr(u32)]
enum InitialTarget { Impossible, Other, Fields, External }

#[repr(u32)]
enum InitialCoverage { Disjoint, Partial, Complete }

#[repr(C)]
struct InitialField {
    value: usize,
    coverage: InitialCoverage,
}

#[repr(C)]
struct InitialReplayHost {
    target: unsafe extern "C" fn(Slot, &Origin, &bounds::Clause, u32) -> InitialTarget,
    field: unsafe extern "C" fn(Slot, Borrowed, usize, &bounds::Clause) -> InitialField,
    emit: unsafe extern "C" fn(Slot, usize, &bounds::Clause),
    advance: unsafe extern "C" fn(Slot, &bounds::Clause, &bounds::Clause, &bounds::Clause),
    both: EdgeCombine,
    either: EdgeCombine,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::replay_initial_write"]
    fn replay_initial_write(context: Slot, path: *const bounds::Clause, write: InitialWrite,
        publish: u32, host: InitialReplayHost) -> WriteReplay;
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
    const HOST: InitialReplayHost = InitialReplayHost {
        target: Self::target, field: Self::field, emit: Self::emit, advance: Self::advance,
        both: view::intersect_edge_clauses, either: view::join_edge_clauses,
    };

    fn write(&mut self, write: &Write) -> WriteReplay {
        let fields = WalkSlice::optional(write.fields.as_deref());
        let write = InitialWrite {
            targets: (&self.query.node(write.target).sources).into(), fields,
            yes: write.when.path(true), no: write.when.path(false),
        };
        let path = self.edge.when.path();
        let publish = u32::from(self.output.is_some());
        // The synchronous B visitor borrows both path handles and the original target tree.
        let decision = unsafe { replay_initial_write(ptr::from_mut(self).cast(), path, write, publish, Self::HOST) };
        self.target = None;
        decision
    }

    unsafe extern "C" fn target(context: Slot, target: &Origin, selected: &bounds::Clause, opaque: u32) -> InitialTarget {
        let replay = unsafe { &mut *context.cast::<Self>() };
        if !selected.possible() { return InitialTarget::Impossible; }
        match target {
            Origin::External => InitialTarget::External,
            Origin::Position(target) if !target.symbolic_input() || target.has_local() => {
                if opaque != 0 {
                    let effect = address::MemoryEffect::of(
                        &Borrow::source(Origin::Position(target.clone())), super::super::Access::Write, None,
                    );
                    if effect.written_bytes(replay.position.unwrap(), Scalar::U64, None) != 0 {
                        InitialTarget::External
                    } else {
                        InitialTarget::Other
                    }
                } else {
                    // The source row is borrowed from the graph until this write's visit returns.
                    let target = unsafe { &*ptr::from_ref(target) };
                    replay.target = Some(ContentWrite::new(Some((replay.origin, 0)), replay.position, target));
                    InitialTarget::Fields
                }
            }
            _ => InitialTarget::Other,
        }
    }

    unsafe extern "C" fn field(context: Slot, fields: Borrowed, index: usize, selected: &bounds::Clause) -> InitialField {
        let replay = unsafe { &*context.cast::<Self>() };
        let (word, value) = unsafe { *fields.cast::<(u32, usize)>().add(index) };
        // B visits the fields only after the target callback provided a position.
        let target = unsafe { replay.target.as_ref().unwrap_unchecked() };
        let coverage = match target.overlap(word, selected) {
            Some(true) => InitialCoverage::Complete,
            Some(false) => InitialCoverage::Partial,
            None => InitialCoverage::Disjoint,
        };
        InitialField { value, coverage }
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

#[repr(C)]
struct ReadReplayTargets {
    sources: BorrowEdgeGroup,
    empty: u32,
}

#[repr(u32)]
enum ReadReplayCoverage { Disjoint, Partial, Complete, Delayed }

#[repr(C)]
struct ReadReplayField {
    value: usize,
    coverage: ReadReplayCoverage,
}

#[repr(C)]
struct ReadReplayHost {
    path: extern "C" fn(&bounds::Clause, &bounds::Clause, u32) -> Option<bounds::Clause>,
    bound: unsafe extern "C" fn(Slot) -> u32,
    targets: unsafe extern "C" fn(Slot) -> ReadReplayTargets,
    target: unsafe extern "C" fn(Slot, &Origin, &bounds::Clause, u32) -> InitialTarget,
    field: unsafe extern "C" fn(Slot, Borrowed, usize, *const bounds::Clause) -> ReadReplayField,
    add: unsafe extern "C" fn(Slot, usize, *const bounds::Clause) -> u32,
    publish: unsafe extern "C" fn(Slot, *const bounds::Clause, u32),
    either: EdgeCombine,
}

unsafe extern "C" {
    #[link_name = "bootstrap.relation_order::replay_content_write"]
    fn replay_content_write(context: Slot, path: &bounds::Clause, written: &bounds::Clause,
        fields: WalkSlice, host: ReadReplayHost) -> WriteReplay;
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
        unsafe { replay_content_write(ptr::from_mut(&mut replay).cast(), path, write.when.path(true),
            fields, ReadHistoryWrite::HOST) }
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
    const HOST: ReadReplayHost = ReadReplayHost {
        path: Self::path, bound: Self::bound, targets: Self::targets, target: Self::target,
        field: Self::field, add: Self::add, publish: Self::publish, either: view::join_edge_clauses,
    };

    fn unwritten(&mut self) -> &bounds::Clause {
        self.not_written.get_or_insert_with(|| self.write.when.assume(self.read.path, false))
    }

    extern "C" fn path(left: &bounds::Clause, right: &bounds::Clause, proven: u32) -> Option<bounds::Clause> {
        bounds::Clause::select_read_path(left, right, proven != 0)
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

    unsafe extern "C" fn targets(context: Slot) -> ReadReplayTargets {
        let replay = unsafe { &*context.cast::<Self>() };
        let targets = replay.read.query.node(replay.write.target);
        ReadReplayTargets { sources: (&targets.sources).into(), empty: u32::from(targets.empty()) }
    }

    unsafe extern "C" fn target(context: Slot, source: &Origin, selected: &bounds::Clause, opaque: u32) -> InitialTarget {
        let replay = unsafe { &mut *context.cast::<Self>() };
        match source {
            Origin::External => InitialTarget::External,
            Origin::Position(target) if opaque == 0 => {
                // The source row is borrowed for the whole write's traversal.
                let target = unsafe { &*ptr::from_ref(target) };
                replay.target = Some(ContentWrite::new(Some((replay.read.origin, replay.read.word)), replay.read.position, target));
                InitialTarget::Fields
            }
            Origin::Position(target) => {
                let affected = replay.read.position.is_some_and(|position| {
                    let source = Borrow::source(Origin::Position(target.clone())).restricted(selected);
                    address::MemoryEffect::of(&source, super::super::Access::Write, None)
                        .written_bytes(position, Scalar::U64, None) != 0
                });
                if affected { InitialTarget::External } else { InitialTarget::Other }
            }
            _ => InitialTarget::Other,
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
    variables: &'g BTreeMap<usize, Borrow>,
    values: &'g BTreeMap<usize, Borrow>,
}
impl<'g> Query<'g> {
    fn node(&self, id: usize) -> &Borrow {
        self.variables.get(&id).unwrap_or_else(|| &self.values[&id])
    }

    fn definition(&self, id: usize, evaluation: &mut BorrowEvaluation<'_>) -> Borrow {
        let node = &self.graph.nodes[id];
        let mut sources = node.seeds.sources.clone();
        let mut bindings = InitialBindings { query: self, node, sources: &mut sources, spans: Vec::new(), values: Vec::new() };
        unsafe { collect_initial_bindings(ptr::from_mut(&mut bindings).cast(), node.edges.len(), InitialBindings::collect) };
        let InitialBindings { spans, values, .. } = bindings;
        sources.merge_evaluated(node.edges.len(), &spans, |index, expanded| {
            if expanded {
                let (from, path) = &values[index];
                return (path, Cow::Borrowed(self.node(*from)));
            }
            let edge = &node.edges[index];
            let from = self.node(edge.from);
            (edge.when.path(), self.apply(id, edge.from, &edge.op, from, evaluation))
        });
        Borrow { sources, ..Borrow::default() }
    }
    fn deferred(&self,id:usize)->Borrow{Borrow::source(Origin::Relation(Arc::clone(self.graph),id))}
    fn apply<'a>(
        &self, id: usize, from_id: usize, op: &Op, from: &'a Borrow, evaluation: &mut BorrowEvaluation<'_>,
    ) -> Cow<'a, Borrow> {
        let value = match op {
            Op::Identity => return Cow::Borrowed(from),
            Op::Read { word, epoch, frame } => self.read(id, from_id, from, *word, epoch, *frame, evaluation),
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
                ptr::from_mut(&mut definition).cast(), original.edges.len(), InitialDefinition::HOST,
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
        evaluation: &mut BorrowEvaluation<'_>,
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
                    Epoch::Local { memory, snapshots, replayed } => snapshots.as_ref().and_then(|snapshots| {
                        evaluation.captured_address(origin, word, position.as_ref(), *memory, snapshots, replayed)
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
crate::codec::contracts::codec!(Op);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Reader {
        identity: ReadCallback,
        position: ReadCallback,
        read: ReadCallback,
        element: ReadCallback,
        projection: ReadCallback,
        resources: ReadCallback,
        owners: ReadCallback,
        select: ReadCallback,
        initial: ReadCallback,
    }
    unsafe extern "C" fn build_identity(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<Op>() = Op::Identity;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_position(context: Slot, destination: Slot) -> ReadStatus {
        let mut origin = <address::Origin as Native>::empty();
        #[repr(C)]
        struct Fields {
            origin: Slot,
        }
        #[repr(C)]
        struct Host {
            origin: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_relation_op_position"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    origin: contracts::slot(&mut origin),
                },
                Host {
                    origin: contracts::read_value::<address::Origin>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<Op>() = Op::Position(origin);
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_read(context: Slot, destination: Slot) -> ReadStatus {
        let mut word = <u32 as Native>::empty();
        let mut frame = <Option<usize> as Native>::empty();
        #[repr(C)]
        struct Fields {
            word: Slot,
            frame: Slot,
        }
        #[repr(C)]
        struct Host {
            word: ReadCallback,
            frame: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_relation_op_read"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    word: contracts::slot(&mut word),
                    frame: contracts::slot(&mut frame),
                },
                Host {
                    word: contracts::read_value::<u32>,
                    frame: contracts::read_value::<Option<usize>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<Op>() = Op::Read {
                word,
                epoch: Epoch::Input,
                frame,
            };
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_element(context: Slot, destination: Slot) -> ReadStatus {
        let mut fields = <Vec<usize> as Native>::empty();
        let mut index = <Option<bounds::Selector> as Native>::empty();
        #[repr(C)]
        struct Fields {
            fields: Slot,
            index: Slot,
        }
        #[repr(C)]
        struct Host {
            fields: ReadCallback,
            index: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_relation_op_element"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    fields: contracts::slot(&mut fields),
                    index: contracts::slot(&mut index),
                },
                Host {
                    fields: contracts::read_value::<Vec<usize>>,
                    index: contracts::read_value::<Option<bounds::Selector>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<Op>() = Op::Element { fields, index };
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_projection(context: Slot, destination: Slot) -> ReadStatus {
        let mut fields = <Vec<usize> as Native>::empty();
        #[repr(C)]
        struct Fields {
            fields: Slot,
        }
        #[repr(C)]
        struct Host {
            fields: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_relation_op_projection"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    fields: contracts::slot(&mut fields),
                },
                Host {
                    fields: contracts::read_value::<Vec<usize>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<Op>() = Op::Projection(fields);
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_resources(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<Op>() = Op::Resources;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_owners(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<Op>() = Op::Owners;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_select(context: Slot, destination: Slot) -> ReadStatus {
        let mut indices = <Vec<Option<bounds::Selector>> as Native>::empty();
        #[repr(C)]
        struct Fields {
            indices: Slot,
        }
        #[repr(C)]
        struct Host {
            indices: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_relation_op_select"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    indices: contracts::slot(&mut indices),
                },
                Host {
                    indices: contracts::read_value::<Vec<Option<bounds::Selector>>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<Op>() = Op::Select(indices);
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_initial(context: Slot, destination: Slot) -> ReadStatus {
        let mut origin = <address::Origin as Native>::empty();
        let mut frame = <Option<usize> as Native>::empty();
        #[repr(C)]
        struct Fields {
            origin: Slot,
            frame: Slot,
        }
        #[repr(C)]
        struct Host {
            origin: ReadCallback,
            frame: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_relation_op_initial"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    origin: contracts::slot(&mut origin),
                    frame: contracts::slot(&mut frame),
                },
                Host {
                    origin: contracts::read_value::<address::Origin>,
                    frame: contracts::read_value::<Option<usize>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<Op>() = Op::Initial { origin, frame };
        }
        ReadStatus::Success
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_read_relation_op"]
        fn read(
            input: contracts::Bytes,
            position: *mut usize,
            context: Slot,
            output: Slot,
            host: Reader,
        ) -> ReadStatus;
    }
    impl Native for Op {
        fn empty() -> Self {
            Self::Identity
        }
        unsafe fn write(&self, destination: Slot) {
            match self {
                Self::Identity => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_relation_op_identity"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Position(origin) => {
                    #[repr(C)]
                    struct Fields {
                        origin: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        origin: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_relation_op_position"]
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
                                origin: contracts::address(origin).cast_mut(),
                            },
                            Host {
                                origin: contracts::write_value::<address::Origin>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Read { word, frame, .. } => {
                    #[repr(C)]
                    struct Fields {
                        word: Slot,
                        frame: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        word: WriteCallback,
                        frame: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_relation_op_read"]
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
                                word: contracts::address(word).cast_mut(),
                                frame: contracts::address(frame).cast_mut(),
                            },
                            Host {
                                word: contracts::write_value::<u32>,
                                frame: contracts::write_value::<Option<usize>>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Element { fields, index } => {
                    #[repr(C)]
                    struct Fields {
                        fields: Slot,
                        index: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        fields: WriteCallback,
                        index: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_relation_op_element"]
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
                                fields: contracts::address(fields).cast_mut(),
                                index: contracts::address(index).cast_mut(),
                            },
                            Host {
                                fields: contracts::write_value::<Vec<usize>>,
                                index: contracts::write_value::<Option<bounds::Selector>>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Projection(fields) => {
                    #[repr(C)]
                    struct Fields {
                        fields: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        fields: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_relation_op_projection"]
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
                                fields: contracts::address(fields).cast_mut(),
                            },
                            Host {
                                fields: contracts::write_value::<Vec<usize>>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Resources => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_relation_op_resources"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Owners => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_relation_op_owners"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Select(indices) => {
                    #[repr(C)]
                    struct Fields {
                        indices: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        indices: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_relation_op_select"]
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
                                indices: contracts::address(indices).cast_mut(),
                            },
                            Host {
                                indices: contracts::write_value::<Vec<Option<bounds::Selector>>>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Initial { origin, frame } => {
                    #[repr(C)]
                    struct Fields {
                        origin: Slot,
                        frame: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        origin: WriteCallback,
                        frame: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_relation_op_initial"]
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
                                origin: contracts::address(origin).cast_mut(),
                                frame: contracts::address(frame).cast_mut(),
                            },
                            Host {
                                origin: contracts::write_value::<address::Origin>,
                                frame: contracts::write_value::<Option<usize>>,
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
                        identity: build_identity,
                        position: build_position,
                        read: build_read,
                        element: build_element,
                        projection: build_projection,
                        resources: build_resources,
                        owners: build_owners,
                        select: build_select,
                        initial: build_initial,
                    },
                )
            }
        }
    }
};

crate::codec::contracts::codec!(Edge);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        from: Slot,
        op: Slot,
        when: Slot,
    }
    #[repr(C)]
    struct Writer {
        from: WriteCallback,
        op: WriteCallback,
        when: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        from: ReadCallback,
        op: ReadCallback,
        when: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_relation_edge"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "bootstrap.contract_codec::contract_read_relation_edge"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for Edge {
        fn empty() -> Self {
            Self {
                from: <usize as Native>::empty(),
                op: <Op as Native>::empty(),
                when: RelationPath::Cases(<bounds::Condition as Native>::empty()),
            }
        }
        unsafe fn write(&self, output: Slot) {
            let when = self.when.condition();
            unsafe {
                write(
                    output,
                    Fields {
                        from: contracts::address(&self.from).cast_mut(),
                        op: contracts::address(&self.op).cast_mut(),
                        when: contracts::address(when.as_ref()).cast_mut(),
                    },
                    Writer {
                        from: contracts::write_value::<usize>,
                        op: contracts::write_value::<Op>,
                        when: contracts::write_value::<bounds::Condition>,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let mut when = <bounds::Condition as Native>::empty();
            let status = unsafe {
                read(
                    context,
                    Fields {
                        from: contracts::slot(&mut output.from),
                        op: contracts::slot(&mut output.op),
                        when: contracts::slot(&mut when),
                    },
                    Reader {
                        from: contracts::read_value::<usize>,
                        op: contracts::read_value::<Op>,
                        when: contracts::read_value::<bounds::Condition>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            output.when = RelationPath::Cases(when);
            ReadStatus::Success
        }
    }
};

crate::codec::contracts::codec!(Node);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        seeds: Slot,
        edges: Slot,
    }
    #[repr(C)]
    struct Writer {
        seeds: WriteCallback,
        edges: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        seeds: ReadCallback,
        edges: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_relation_node"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "bootstrap.contract_codec::contract_read_relation_node"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for Node {
        fn empty() -> Self {
            Self {
                seeds: <Borrow as Native>::empty(),
                edges: <Vec<Edge> as Native>::empty(),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        seeds: contracts::address(&self.seeds).cast_mut(),
                        edges: contracts::address(&self.edges).cast_mut(),
                    },
                    Writer {
                        seeds: contracts::write_value::<Borrow>,
                        edges: contracts::write_value::<Vec<Edge>>,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let status = unsafe {
                read(
                    context,
                    Fields {
                        seeds: contracts::slot(&mut output.seeds),
                        edges: contracts::slot(&mut output.edges),
                    },
                    Reader {
                        seeds: contracts::read_value::<Borrow>,
                        edges: contracts::read_value::<Vec<Edge>>,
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

crate::codec::contracts::codec!(Write);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        target: Slot,
        fields: Slot,
        when: Slot,
    }
    #[repr(C)]
    struct Writer {
        target: WriteCallback,
        fields: WriteCallback,
        when: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        target: ReadCallback,
        fields: ReadCallback,
        when: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_relation_write"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "bootstrap.contract_codec::contract_read_relation_write"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for Write {
        fn empty() -> Self {
            Self {
                target: <usize as Native>::empty(),
                fields: <Option<Vec<(u32, usize)>> as Native>::empty(),
                when: <bounds::Condition as Native>::empty(),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        target: contracts::address(&self.target).cast_mut(),
                        fields: contracts::address(&self.fields).cast_mut(),
                        when: contracts::address(&self.when).cast_mut(),
                    },
                    Writer {
                        target: contracts::write_value::<usize>,
                        fields: contracts::write_value::<Option<Vec<(u32, usize)>>>,
                        when: contracts::write_value::<bounds::Condition>,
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
                        fields: contracts::slot(&mut output.fields),
                        when: contracts::slot(&mut output.when),
                    },
                    Reader {
                        target: contracts::read_value::<usize>,
                        fields: contracts::read_value::<Option<Vec<(u32, usize)>>>,
                        when: contracts::read_value::<bounds::Condition>,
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

crate::codec::contracts::codec!(Frame);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        parent: Slot,
        writes: Slot,
    }
    #[repr(C)]
    struct Writer {
        parent: WriteCallback,
        writes: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        parent: ReadCallback,
        writes: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_relation_frame"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "bootstrap.contract_codec::contract_read_relation_frame"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for Frame {
        fn empty() -> Self {
            Self {
                parent: <Option<usize> as Native>::empty(),
                writes: <Vec<Write> as Native>::empty(),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        parent: contracts::address(&self.parent).cast_mut(),
                        writes: contracts::address(&self.writes).cast_mut(),
                    },
                    Writer {
                        parent: contracts::write_value::<Option<usize>>,
                        writes: contracts::write_value::<Vec<Write>>,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let status = unsafe {
                read(
                    context,
                    Fields {
                        parent: contracts::slot(&mut output.parent),
                        writes: contracts::slot(&mut output.writes),
                    },
                    Reader {
                        parent: contracts::read_value::<Option<usize>>,
                        writes: contracts::read_value::<Vec<Write>>,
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

crate::codec::contracts::codec!(Graph);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        nodes: Slot,
        variables: Slot,
        frames: Slot,
    }
    #[repr(C)]
    struct Writer {
        nodes: WriteCallback,
        variables: WriteCallback,
        frames: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        nodes: ReadCallback,
        variables: ReadCallback,
        frames: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_relation_graph"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "bootstrap.contract_codec::contract_read_relation_graph"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for Graph {
        fn empty() -> Self {
            Self {
                nodes: <Vec<Node> as Native>::empty(),
                variables: <BTreeSet<usize> as Native>::empty(),
                frames: <Vec<Frame> as Native>::empty(),
                inputs: BTreeMap::new(),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        nodes: contracts::address(&self.nodes).cast_mut(),
                        variables: contracts::address(&self.variables).cast_mut(),
                        frames: contracts::address(&self.frames).cast_mut(),
                    },
                    Writer {
                        nodes: contracts::write_value::<Vec<Node>>,
                        variables: contracts::write_value::<BTreeSet<usize>>,
                        frames: contracts::write_value::<Vec<Frame>>,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let status = unsafe {
                read(
                    context,
                    Fields {
                        nodes: contracts::slot(&mut output.nodes),
                        variables: contracts::slot(&mut output.variables),
                        frames: contracts::slot(&mut output.frames),
                    },
                    Reader {
                        nodes: contracts::read_value::<Vec<Node>>,
                        variables: contracts::read_value::<BTreeSet<usize>>,
                        frames: contracts::read_value::<Vec<Frame>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            if output.nodes.is_empty()||output.variables.iter().any(|id|*id>=output.nodes.len())||output.nodes.iter().any(|n|n.edges.iter().any(|e|e.from>=output.nodes.len()||matches!(&e.op,Op::Read{frame:Some(f),..}|Op::Initial{frame:Some(f),..}if *f>=output.frames.len())))||output.frames.iter().enumerate().any(|(i,f)|f.parent.is_some_and(|p|p>=i)||f.writes.iter().any(|w|w.target>=output.nodes.len()||w.fields.iter().flatten().any(|(_,v)|*v>=output.nodes.len()))){return unsafe{contracts::fail(context,"invalid bound read relation")};}
            if !output.evaluation_graph(0..output.nodes.len(), false).acyclic() {
                return unsafe {
                    contracts::fail(context, "cyclic read expression without an input binding")
                };
            }
            ReadStatus::Success
        }
    }
};
