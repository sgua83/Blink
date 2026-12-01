//! B selects live value cases and facts; original Proof and Clause own their data.
use super::*;
use range_sets::ProofComponentInput;
use std::{ffi::c_void, mem::MaybeUninit, ptr};
type Slot = *mut c_void;
type Borrowed = *const c_void;
#[repr(C)]
struct Input {
    scalar: fact_fields::ScalarView,
    component: ProofComponentInput,
    base_cases: u32,
    nonzero: u32,
}
#[derive(Clone, Copy)]
#[repr(u32)]
enum Output {
    BooleanFalse,
    BooleanTrue,
    Zero,
    NonZero,
    Minimum,
    Maximum,
}
#[derive(Clone, Copy)]
#[repr(u32)]
enum Finish {
    Impossible,
    Base,
    Facts,
}
struct Component<'a> {
    scalar: Scalar,
    constant: Option<Bits>,
    base: Option<&'a Condition>,
    domains: Option<&'a Domains>,
    intervals: &'a [BitRange],
    nonzero: bool,
}

#[derive(Clone)]
pub(in crate::check) struct CapturedConditionInput {
    scalar: Scalar,
    constant: Option<Bits>,
    base: Option<SharedCondition>,
    domains: Domains,
    ranges: Option<ScalarRanges>,
    nonzero: bool,
}

impl CapturedConditionInput {
    pub(in crate::check) fn capture(value: &Value, component: usize) -> Self {
        let scalar = value.ty.components[component].0;
        let nonzero = value.proof.nonzero.get(component) == Some(&true);
        let ranges = if scalar.is_integer() { value.proof.ranges.get(component).cloned() } else { None };
        Self {
            scalar,
            constant: value.constant.as_ref().map(|bits| bits[component]),
            base: value.proof.conditions.get(component).cloned().flatten(),
            domains: value.proof.domains.get(component).cloned().unwrap_or_default(),
            ranges,
            nonzero,
        }
    }

    pub(in crate::check) fn project(&self, identity: ValueIdentity) -> Condition {
        project(identity, Component {
            scalar: self.scalar,
            constant: self.constant,
            base: self.base.as_deref(),
            domains: Some(&self.domains),
            intervals: self.ranges.as_ref().map_or(FULL_INTERVALS, |ranges| ranges.0.as_slice()),
            nonzero: self.nonzero,
        })
    }
}

struct Context<'a> {
    component: Component<'a>,
    identity: ValueIdentity,
    domains: super::domain_store::Iter<'a>,
    facts: [Facts; 2],
    cases: [MaybeUninit<Clause>; 2],
}
unsafe fn frame<'a>(slot: Slot) -> &'a mut Context<'a> {
    unsafe { &mut *slot.cast() }
}
unsafe extern "C" fn next(s: Slot) -> fact_fields::ConditionDomain {
    unsafe { frame(s) }
        .domains
        .next()
        .map(fact_fields::ConditionDomain::from)
        .unwrap_or_default()
}
fn insert(c: &mut Context<'_>, mask: u32, fact: Fact) {
    for truth in 0..2 {
        if mask & (1 << truth) != 0 {
            c.facts[truth].insert(fact);
        }
    }
}
unsafe extern "C" fn domain(s: Slot, mask: u32, original: Borrowed) {
    let c = unsafe { frame(s) };
    let fact = Fact::Index(c.identity, unsafe { *original.cast::<IndexDomain>() });
    insert(c, mask, fact);
}
unsafe extern "C" fn emit(s: Slot, mask: u32, output: Output, bits: u64) {
    let c = unsafe { frame(s) };
    let id = c.identity;
    let fact = match output {
        Output::BooleanFalse => Fact::Boolean(id, false),
        Output::BooleanTrue => Fact::Boolean(id, true),
        Output::Zero => Fact::Zero(id),
        Output::NonZero => Fact::NonZero(id),
        Output::Minimum => Fact::Minimum(id, c.component.scalar, bits),
        Output::Maximum => Fact::Maximum(id, c.component.scalar, bits),
    };
    insert(c, mask, fact);
}
unsafe extern "C" fn finish(s: Slot, truth: u32, mode: Finish) {
    let c = unsafe { frame(s) };
    let at = truth as usize;
    let clause = match mode {
        Finish::Impossible => Clause::impossible(),
        Finish::Base => c
            .component.base
            .map(|base| base.cases[at].clone())
            .unwrap_or_default(),
        Finish::Facts => {
            let facts = Clause::facts(std::mem::take(&mut c.facts[at]));
            match c.component.base {
                Some(base) => Clause::both(&base.cases[at], &facts),
                None => facts,
            }
        }
    };
    c.cases[at].write(clause);
}
#[repr(C)]
struct Host {
    next: unsafe extern "C" fn(Slot) -> fact_fields::ConditionDomain,
    domain: unsafe extern "C" fn(Slot, u32, Borrowed),
    emit: unsafe extern "C" fn(Slot, u32, Output, u64),
    finish: unsafe extern "C" fn(Slot, u32, Finish),
}
unsafe extern "C" {
    #[link_name = "bootstrap.condition_graph::value_condition"]
    fn b_value_condition(context: Slot, input: Input, host: Host);
}
pub(super) fn component(value: &Value, component: usize) -> Condition {
    let scalar = value.ty.components[component].0;
    project(value.component_identity(component), Component {
        scalar,
        constant: value.constant.as_ref().map(|bits| bits[component]),
        base: value.proof.component_condition(component),
        domains: value.proof.domains.get(component),
        intervals: value.proof.interval_source(component),
        nonzero: value.proof.nonzero.get(component) == Some(&true),
    })
}

fn project(identity: ValueIdentity, component: Component<'_>) -> Condition {
    let base_cases = component.base
        .map(|base| {
            base.cases
                .iter()
                .enumerate()
                .fold(0, |mask, (truth, case)| {
                    mask | if matches!(case.view(), ClauseNode::Impossible) {
                        0
                    } else {
                        1 << truth
                    }
                })
        })
        .unwrap_or(3);
    let input = Input {
        scalar: unsafe { fact_fields::scalar(ptr::from_ref(&component.scalar).cast()) },
        component: ProofComponentInput::new(component.intervals, component.constant),
        base_cases,
        nonzero: u32::from(component.nonzero),
    };
    let domains = component.domains.map(Domains::iter).unwrap_or_default();
    let mut context = Context {
        component,
        identity,
        domains,
        facts: std::array::from_fn(|_| Facts::new()),
        cases: std::array::from_fn(|_| MaybeUninit::uninit()),
    };
    unsafe {
        b_value_condition(
            (&mut context as *mut Context<'_>).cast(),
            input,
            Host {
                next,
                domain,
                emit,
                finish,
            },
        )
    };
    Condition {
        cases: context.cases.map(|case| unsafe { case.assume_init() }),
    }
}
