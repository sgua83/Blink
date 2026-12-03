use crate::{
    Declarations, Definition, build::{Declaration, InputDeclarations}, compiler::Worker,
    frontend::declarations::ResolutionCatalog, names::{Bytes, NameRows}, syntax::wire,
};
use std::{cell::RefCell, ffi::c_void, path::Path};

/// Participation inferred from definitions, not a source function kind or runtime permit.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub(crate) enum Requirement {
    #[default]
    Invocation,
    Domain,
    Host,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct BodyState { domain: u32, local: u32, host: u32, target: u32, requirement: Requirement }

#[repr(C)]
struct BodyPlan { state: BodyState, body: wire::Slice }

#[repr(C)]
struct CallEdge { caller: u64, callee: u64, next: u64, statement: u32 }

#[repr(C)]
struct CallScope { module_name: Bytes, imports: NameRows }

#[allow(dead_code)] // Set by the B declaration resolver.
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
enum CallKind { Function, Record, Missing, Ambiguous, Stage }

#[repr(C)]
struct ResolvedCall { callee: u64, kind: CallKind }

struct Lookup<'a> {
    world: &'a Declarations,
    caller: u64,
    definition: &'a Definition,
    inputs: Option<InputDeclarations>,
    calls: Vec<CallEdge>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.participation::plan_body"]
    fn plan_body(source: wire::SignatureNode, compiled: u32, requirement: Requirement) -> BodyPlan;
    #[link_name = "bootstrap.participation::resolve_call"]
    fn resolve_call(name: Bytes, scope: CallScope, records: ResolutionCatalog<'_>,
        functions: ResolutionCatalog<'_>) -> ResolvedCall;
    #[link_name = "bootstrap.participation::scan_body"]
    fn scan_body(source: wire::SignatureNode, plan: BodyPlan, context: *mut c_void,
        lookup: unsafe extern "C" fn(*mut c_void, Bytes, u32) -> CallKind) -> BodyState;
    #[link_name = "bootstrap.participation::solve"]
    fn solve(states: *mut BodyState, count: usize, calls: *mut CallEdge, call_count: usize) -> bool;
}

unsafe extern "C" fn lookup(context: *mut c_void, name: Bytes, statement: u32) -> CallKind {
    let lookup = unsafe { &mut *context.cast::<Lookup<'_>>() };
    let d = lookup.definition;
    let call = unsafe { resolve_call(name, CallScope {
        module_name: Bytes::new(&d.module), imports: d.imports.view(),
    }, lookup.world.records.resolution_catalog(), lookup.world.functions.resolution_catalog()) };
    if let Some(inputs) = &mut lookup.inputs {
        let name = unsafe { name.text() };
        inputs.insert(Declaration::RecordName {
            name: name.into(), module: d.module.clone(), imports: d.imports.iter().map(str::to_owned).collect(),
        });
        if call.kind != CallKind::Record {
            inputs.insert(Declaration::ValueName {
                name: name.into(), module: d.module.clone(), imports: d.imports.iter().map(str::to_owned).collect(),
            });
        }
    }
    if call.kind == CallKind::Function {
        lookup.calls.push(CallEdge { caller: lookup.caller, callee: call.callee, next: 0, statement });
    }
    if call.kind == CallKind::Missing && crate::check::stage_intrinsic(unsafe { name.text() }) {
        return CallKind::Stage;
    }
    call.kind
}

pub(crate) fn infer(world: &mut Declarations, inputs: Option<&RefCell<InputDeclarations>>,
    worker: &Worker, path: &Path,
) -> crate::Result<()> {
    let mut states = Vec::with_capacity(world.functions.len());
    let mut jobs = Vec::new();
    for (index, (_, definition)) in world.functions.iter().enumerate() {
        let plan = unsafe { plan_body(definition.function.signature_node(),
            u32::from(definition.compiled.is_some()), definition.execution) };
        states.push(plan.state);
        if plan.body.count != 0 { jobs.push((index, definition.as_ref(), plan)); }
    }
    let track = inputs.is_some();
    let world_view = &*world;
    let results = crate::parallel::try_map(worker, jobs, |_| (), |_, (index, definition, plan)| {
        let mut call = Lookup { world: world_view, caller: index as u64, definition,
            inputs: track.then(InputDeclarations::default), calls: Vec::new() };
        let state = unsafe { scan_body(definition.function.signature_node(), plan,
            std::ptr::from_mut(&mut call).cast(), lookup) };
        Ok::<_, crate::ast::Diagnostic>((index, state, call.calls, call.inputs))
    }).map_err(|error| match error {
        crate::parallel::Error::Work(error) => error,
        crate::parallel::Error::Resource(error) => crate::compiler::diagnostic(path, error),
    })?;
    let mut calls = Vec::new();
    let mut observed = inputs.map(RefCell::borrow_mut);
    for (index, state, mut edges, dependencies) in results {
        states[index] = state;
        calls.append(&mut edges);
        if let Some((target, dependencies)) = observed.as_deref_mut().zip(dependencies) {
            target.merge(dependencies);
        }
    }
    if !unsafe { solve(states.as_mut_ptr(), states.len(), calls.as_mut_ptr(), calls.len()) } {
        return Err(crate::compiler::diagnostic(path, std::io::Error::from(std::io::ErrorKind::OutOfMemory)));
    }
    for (definition, state) in world.functions.values_mut().zip(states) {
        std::sync::Arc::make_mut(definition).execution = state.requirement;
    }
    Ok(())
}
