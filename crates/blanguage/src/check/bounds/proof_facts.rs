//! B projects facts directly from original proof/value fields into the result.
use super::*;
use std::{ffi::c_void,ptr};
type Slot=*mut c_void;
type Borrowed=*const c_void;
#[repr(C)]
struct Input {
    scalar:fact_fields::ScalarView,scalar_ref:Borrowed,primary:Borrowed,
    origins:usize,ranges:usize,mode:u32,nonzero:u32,constant:u32,bits:u64,numeric_only:u32,
}
#[repr(C)]
struct Bounds {lower:u64,upper:u64}
#[repr(C)]
struct Domain {fields:index_domains::Fields,known_bits:u32}
struct Context<'a,'b> {
    proof:&'a Proof,value:Option<&'a Value>,component:usize,
    domains:super::domain_store::Iter<'a>,facts:&'b mut Facts,
    output: Option<Output<'a>>,
    mapped_domain: IndexDomain,
}
unsafe fn frame<'a,'b,'c>(slot:Slot)->&'a mut Context<'b,'c>{unsafe{&mut *slot.cast()}}
unsafe extern "C" fn origin(slot:Slot,index:usize)->Borrowed {
    let c = unsafe { frame(slot) };
    let identity = &c.proof.origins[c.component][index];
    let mapped = c.output.as_ref().and_then(|output| output.bindings.get(identity));
    ptr::from_ref(mapped.unwrap_or(identity)).cast()
}
unsafe extern "C" fn range(slot:Slot,index:usize)->Bounds {
    let c=unsafe{frame(slot)};let value=c.proof.interval_source(c.component)[index];Bounds{lower:value.lower,upper:value.upper}
}
unsafe extern "C" fn rewind(slot:Slot) {
    let c=unsafe{frame(slot)};c.domains=c.proof.domains.get(c.component).map(|d|d.iter()).unwrap_or_default();
}
unsafe extern "C" fn next(slot:Slot)->Domain {
    let c = unsafe { frame(slot) };
    let Some(domain) = c.domains.next() else {
        return Domain { fields: index_domains::Fields::default(), known_bits: 0 };
    };
    let domain = match c.output.as_ref().filter(|output| !output.bindings.is_empty()) {
        Some(output) => {
            c.mapped_domain = map_domain(*domain, &|id| output_identity(id, output.bindings));
            &c.mapped_domain
        }
        None => domain,
    };
    Domain {
        fields: index_domains::fields(domain),
        known_bits: u32::from(matches!(domain, IndexDomain::KnownBits(..))),
    }
}
unsafe extern "C" fn boolean_cases(slot:Slot)->u32 {
    let c=unsafe{frame(slot)};
    let produced;
    let cases = if let Some(output) = &c.output {
        output.conditions.binary_search_by_key(&c.component, |(index, _)| *index)
            .ok().map(|index| &output.roots[2 * index..2 * index + 2])
    } else if let Some(value) = c.value {
        produced = Condition::component(value, c.component);
        Some(produced.cases.as_slice())
    } else {
        c.proof.component_condition(c.component).map(|condition| condition.cases.as_slice())
    };
    cases.map_or(0, |cases| {
        cases.iter().enumerate().fold(0, |mask, (truth, case)| {
            mask | if matches!(case.view(), ClauseNode::Impossible) { 1 << truth } else { 0 }
        })
    })
}
unsafe extern "C" fn emit(slot:Slot,fields:fact_fields::Fields) {
    // The B projection can still be borrowing the current mapped domain.
    unsafe { (*slot.cast::<Context<'_, '_>>()).facts.insert(fact_fields::key(fields)) };
}
#[repr(C)]
struct Host {
    origin:unsafe extern "C" fn(Slot,usize)->Borrowed,
    range:unsafe extern "C" fn(Slot,usize)->Bounds,
    rewind:unsafe extern "C" fn(Slot),next:unsafe extern "C" fn(Slot)->Domain,
    boolean_cases:unsafe extern "C" fn(Slot)->u32,
    emit:unsafe extern "C" fn(Slot,fact_fields::Fields),
    compare:unsafe extern "C" fn(Borrowed,Borrowed)->i32,
}
unsafe extern "C" {
    #[link_name="bootstrap.condition_graph::proof_facts"]
    fn project(context:Slot,input:Input,host:Host);
}
const HOST: Host = Host {
    origin, range, rewind, next, boolean_cases, emit, compare: fact_fields::compare,
};

fn fields(proof:&Proof,value:Option<&Value>,component:usize,scalar:&Scalar,primary:Option<&ValueIdentity>,mode:u32,numeric_only:bool) -> Input {
    let scalar_ref=ptr::from_ref(scalar).cast();
    let constant=value.and_then(|v|v.constant.as_ref()).map(|v|v[component]);
    Input{scalar:unsafe{fact_fields::scalar(scalar_ref)},scalar_ref,
        primary:primary.map(|id|ptr::from_ref(id).cast()).unwrap_or(ptr::null()),
        origins:proof.origins.get(component).map_or(0,|row|row.len()),ranges:proof.ranges.get(component).map_or(1,|r|r.0.len()),
        mode,nonzero:u32::from(proof.nonzero.get(component)==Some(&true)),constant:u32::from(constant.is_some()),bits:constant.unwrap_or(0),numeric_only:u32::from(numeric_only)}
}
enum Source<'a> {
    Proof(&'a Proof, &'a Ty),
    Value(&'a Value, bool),
    Identity(&'a Proof, Scalar, ValueIdentity),
    Component(&'a Proof, usize, Scalar),
}

impl Source<'_> {
    fn width(&self) -> usize {
        match self {
            Self::Proof(_, ty) => ty.components.len(),
            Self::Value(value, _) => value.regs.len(),
            Self::Identity(..) | Self::Component(..) => 1,
        }
    }
}

#[repr(C)]
struct PreparedProjection {
    context: Slot,
    input: Input,
}

#[repr(C)]
struct FactProjectionSource {
    next: unsafe extern "C" fn(Slot) -> usize,
    component: unsafe extern "C" fn(Slot, usize) -> PreparedProjection,
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::project_fact_sources"]
    fn project_sources(context: Slot, source: FactProjectionSource, facts: Host);
}

struct Batch<'a, 'f, I> {
    sources: I,
    current: Option<Source<'a>>,
    prepared: Option<Context<'a, 'f>>,
    facts: *mut Facts,
    primary: Option<ValueIdentity>,
    scalar: Scalar,
}

impl<'a, 'f, I: Iterator<Item = Source<'a>>> Batch<'a, 'f, I> {
    unsafe extern "C" fn next(context: Slot) -> usize {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.prepared = None;
        state.current = state.sources.find(|source| source.width() != 0);
        state.current.as_ref().map_or(0, Source::width)
    }

    unsafe extern "C" fn component(context: Slot, index: usize) -> PreparedProjection {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.prepared = None;
        let (proof, value, component, scalar, primary, mode, numeric_only) = match *state.current.as_ref().unwrap() {
            Source::Proof(proof, ty) => (proof, None, index, ty.components[index].0, None, 0, false),
            Source::Value(value, numeric_only) => (
                &value.proof, Some(value), index, value.ty.components[index].0,
                Some(ValueIdentity::Register(value.regs[index])), 1, numeric_only,
            ),
            Source::Identity(proof, scalar, primary) => (proof, None, 0, scalar, Some(primary), 2, false),
            Source::Component(proof, component, scalar) => (proof, None, component, scalar, None, 0, false),
        };
        state.primary = primary;
        state.scalar = scalar;
        let input = fields(proof, value, component, &state.scalar, state.primary.as_ref(), mode, numeric_only);
        let prepared = state.prepared.insert(Context {
            proof, value, component, domains: Default::default(), facts: unsafe { &mut *state.facts },
            output: None, mapped_domain: IndexDomain::Tile,
        });
        PreparedProjection { context: ptr::from_mut(prepared).cast(), input }
    }

    fn run(&mut self) {
        let source = FactProjectionSource { next: Self::next, component: Self::component };
        unsafe { project_sources(ptr::from_mut(self).cast(), source, HOST); }
    }
}

fn append_sources<'a, 'f, I: Iterator<Item = Source<'a>>>(facts: &'f mut Facts, sources: I) {
    let mut batch: Batch<'a, 'f, I> = Batch {
        sources, current: None, prepared: None, facts: ptr::from_mut(facts), primary: None, scalar: Scalar::U32,
    };
    batch.run();
}

pub(super) fn environment(environment: &std::collections::BTreeMap<String, Binding>) -> Facts {
    let sources = environment.values().filter_map(|binding| Some(match binding {
        Binding::ApplicationData(data) => Source::Proof(&data.length.proof, &data.length.ty),
        Binding::Value(value) => Source::Value(value, false),
        Binding::Owned(owner) | Binding::ViewElement { element: owner, .. } => Source::Proof(&owner.proof, owner.place.ty()),
        Binding::OwnedValue(owner) => Source::Proof(&owner.value.proof, &owner.value.ty),
        Binding::Data(view) => Source::Identity(&view.length, Scalar::U32, ValueIdentity::DataLength(view.binding)),
        Binding::Tile(view) => Source::Identity(&view.length, Scalar::U32, ValueIdentity::TileLength),
        _ => return None,
    }));
    let mut facts = Facts::new();
    append_sources(&mut facts, sources);
    facts
}

pub(super) fn collect(proof: &Proof, ty: &Ty) -> Facts {
    let mut facts = Facts::new();
    append_sources(&mut facts, std::iter::once(Source::Proof(proof, ty)));
    facts
}

pub(super) fn append_value(facts: &mut Facts, value: &Value, numeric_only: bool) {
    append_sources(facts, std::iter::once(Source::Value(value, numeric_only)));
}

pub(super) fn value(value: &Value) -> Facts {
    let mut facts = Facts::new();
    append_value(&mut facts, value, false);
    facts
}

pub(super) fn append_identity(facts: &mut Facts, proof: &Proof, scalar: Scalar, identity: ValueIdentity) {
    append_sources(facts, std::iter::once(Source::Identity(proof, scalar, identity)));
}

pub(super) fn append_component(facts: &mut Facts, proof: &Proof, component: usize, scalar: Scalar) {
    append_sources(facts, std::iter::once(Source::Component(proof, component, scalar)));
}

struct Output<'a> {
    registers: &'a [Reg],
    types: &'a [Scalar],
    bindings: &'a OutputBindings,
    conditions: Vec<(usize, ValueIdentity)>,
    roots: Vec<Clause>,
    aliases: Clause,
}

unsafe extern "C" fn output_input(slot: Slot, component: usize, primary: *mut ValueIdentity) -> Input {
    let context = unsafe { frame(slot) };
    context.component = component;
    let output = unsafe { context.output.as_ref().unwrap_unchecked() };
    let reg = output.registers[component];
    // B borrows this Rust value only for the current component.
    let primary = unsafe {
        primary.write(ValueIdentity::Register(reg));
        &*primary
    };
    fields(context.proof, None, component, &output.types[reg], Some(primary), 3, false)
}

unsafe extern "C" fn finish_values(slot: Slot) {
    let context = unsafe { frame(slot) };
    let output = unsafe { context.output.as_mut().unwrap_unchecked() };
    output.aliases = Clause::facts(std::mem::take(context.facts));
}

unsafe extern "C" fn case_identity(slot: Slot, index: usize) -> Borrowed {
    let output = unsafe { (&*slot.cast::<Context<'_, '_>>()).output.as_ref().unwrap_unchecked() };
    ptr::from_ref(&output.conditions[index].1).cast()
}

unsafe extern "C" fn join_cases(slot: Slot, index: usize, no: fact_fields::Fields, yes: fact_fields::Fields) {
    let (no, yes) = unsafe { (fact_fields::key(no), fact_fields::key(yes)) };
    let output = unsafe { frame(slot).output.as_mut().unwrap_unchecked() };
    let no = Clause::both(&output.roots[2 * index], &Clause::facts([no].into()));
    let yes = Clause::both(&output.roots[2 * index + 1], &Clause::facts([yes].into()));
    output.aliases = Clause::both(&output.aliases, &Clause::either(&no, &yes));
}

#[repr(C)]
struct OutputHost {
    input: unsafe extern "C" fn(Slot, usize, *mut ValueIdentity) -> Input,
    finish_values: unsafe extern "C" fn(Slot),
    case_identity: unsafe extern "C" fn(Slot, usize) -> Borrowed,
    join_cases: unsafe extern "C" fn(Slot, usize, fact_fields::Fields, fact_fields::Fields),
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_graph::output_aliases"]
    fn project_output(context: Slot, components: usize, conditions: usize, primary: *mut ValueIdentity, host: OutputHost, facts: Host);
}

pub(super) fn output_aliases(proof: &Proof, registers: &[Reg], types: &[Scalar], bindings: &OutputBindings) -> Clause {
    let mut conditions = Vec::new();
    let mut roots = Vec::new();
    for (component, &reg) in registers.iter().enumerate() {
        if types[reg] == Scalar::Bool && let Some(condition) = proof.component_condition(component) {
            conditions.push((component, ValueIdentity::Register(reg)));
            roots.extend_from_slice(&condition.cases);
        }
    }
    let roots = Clause::output_bounds(&roots, bindings);
    let count = conditions.len();
    let output = Output {
        registers, types, bindings, conditions, roots,
        aliases: Clause::default(),
    };
    let mut values = Facts::new();
    let mut primary = std::mem::MaybeUninit::uninit();
    let mut context = Context {
        proof, value: None, component: 0, domains: Default::default(),
        facts: &mut values, output: Some(output), mapped_domain: IndexDomain::Tile,
    };
    unsafe {
        project_output(
            (&mut context as *mut Context<'_, '_>).cast(), registers.len(), count, primary.as_mut_ptr(),
            OutputHost { input: output_input, finish_values, case_identity, join_cases }, HOST,
        );
    }
    context.output.unwrap().aliases
}
