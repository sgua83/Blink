//! The sole public contract projection. Checking retains its shared facts;
//! only normalized fields need temporary copies for the original encoder.
use super::*;

#[allow(dead_code)]
#[derive(Clone, Copy)]
#[repr(u32)]
enum ProjectionPhase { Describe, Normalize }

#[derive(Default)]
#[repr(C)]
struct PublicModel {
    value: Slot,
    length: Slot,
    residency: Slot,
    elements: Slot,
    prefixes: Slot,
    stride: Slot,
    offset: Slot,
    payloads: Slot,
    payload_count: usize,
}

#[derive(Default)]
#[repr(C)]
struct PublicElements { value: Slot, condition: Slot, left: Slot, right: Slot }

#[repr(C)]
struct PublicProjectionHost {
    root: unsafe extern "C" fn(Slot, usize) -> Slot,
    model: unsafe extern "C" fn(Slot) -> PublicModel,
    elements: unsafe extern "C" fn(Slot) -> PublicElements,
    payload: unsafe extern "C" fn(Slot, usize) -> Slot,
    value: unsafe extern "C" fn(Slot, Slot, ProjectionPhase),
    dataset: unsafe extern "C" fn(Slot, Borrowed, Borrowed),
    residency: unsafe extern "C" fn(Slot, Slot),
    prefixes: unsafe extern "C" fn(Slot, Slot),
    condition: unsafe extern "C" fn(Slot, Slot),
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_model::project_public_models"]
    fn project_public_models(roots: Slot, count: usize, normal: Slot, host: PublicProjectionHost);
}

type Payloads = Vec<Option<Box<Returned>>>;

struct PublicRoots<'a> {
    returned: &'a mut Option<Returned>,
    written: &'a mut [Option<Returned>],
}

fn slot<T>(value: &mut T) -> Slot { std::ptr::from_mut(value).cast() }

unsafe extern "C" fn public_root(roots: Slot, index: usize) -> Slot {
    let roots = unsafe { &mut *roots.cast::<PublicRoots<'_>>() };
    let root = if index == 0 { &mut *roots.returned } else { &mut roots.written[index - 1] };
    root.as_mut().map_or(std::ptr::null_mut(), slot)
}

unsafe extern "C" fn public_model(model: Slot) -> PublicModel {
    match unsafe { &mut *model.cast::<Returned>() } {
        Returned::Unit => PublicModel::default(),
        Returned::Value(value) => PublicModel { value: slot(value.as_mut()), ..Default::default() },
        Returned::OwnedValue(value) => PublicModel {
            value: slot(&mut value.value), payloads: slot(&mut value.payloads),
            payload_count: value.payloads.len(), ..Default::default()
        },
        Returned::Dataset(data) => {
            let (stride, offset) = match &mut data.layout {
                application::DataLayout::Parameter { stride, offset, .. } => (slot(stride), slot(offset)),
                _ => (std::ptr::null_mut(), std::ptr::null_mut()),
            };
            PublicModel {
                value: slot(&mut data.root), length: slot(&mut data.length),
                residency: slot(&mut data.residency), elements: slot(&mut data.elements),
                prefixes: slot(&mut data.prefixes), stride, offset, ..Default::default()
            }
        }
    }
}

unsafe extern "C" fn public_elements(elements: Slot) -> PublicElements {
    use application::ElementFacts;
    match unsafe { &mut *elements.cast::<ElementFacts>() } {
        ElementFacts::Unknown => PublicElements::default(),
        ElementFacts::Known(value) => PublicElements { value: slot(value.as_mut()), ..Default::default() },
        ElementFacts::Input(when) | ElementFacts::Cleanup(when) =>
            PublicElements { condition: slot(when), ..Default::default() },
        ElementFacts::Common(left, right) => PublicElements {
            left: slot(left.as_mut()), right: slot(right.as_mut()), ..Default::default()
        },
        ElementFacts::Selected(when, left, right) => PublicElements {
            condition: slot(when.as_mut()), left: slot(left.as_mut()), right: slot(right.as_mut()),
            ..Default::default()
        },
    }
}

unsafe extern "C" fn public_payload(payloads: Slot, index: usize) -> Slot {
    let payloads = unsafe { &mut *payloads.cast::<Payloads>() };
    payloads[index].as_deref_mut().map_or(std::ptr::null_mut(), slot)
}

unsafe extern "C" fn public_value(context: Slot, value: Slot, phase: ProjectionPhase) {
    let normal = unsafe { &mut *context.cast::<bounds::Normalizer>() };
    let value = unsafe { &mut *value.cast::<Value>() };
    match phase {
        ProjectionPhase::Describe => {
            for (&register, &(scalar, _)) in value.regs.iter().zip(&value.ty.components) {
                normal.scalar(ValueIdentity::Register(register), scalar);
            }
        }
        ProjectionPhase::Normalize => normal.proof(&mut value.proof),
    }
}

unsafe extern "C" fn public_dataset(context: Slot, root: Borrowed, length: Borrowed) {
    let normal = unsafe { &mut *context.cast::<bounds::Normalizer>() };
    let root = unsafe { &*root.cast::<Value>() };
    let length = unsafe { &*length.cast::<Value>() };
    normal.dataset(root.identity(), length.identity());
}

unsafe extern "C" fn public_residency(context: Slot, residency: Slot) {
    let normal = unsafe { &mut *context.cast::<bounds::Normalizer>() };
    unsafe { &mut *residency.cast::<residency::Residency>() }.normalize_contract(normal);
}

unsafe extern "C" fn public_prefixes(context: Slot, prefixes: Slot) {
    let normal = unsafe { &mut *context.cast::<bounds::Normalizer>() };
    for borrow in unsafe { &mut *prefixes.cast::<prefix::Fields>() }.values_mut() {
        borrow.normalize_contract(normal);
    }
}

unsafe extern "C" fn public_condition(context: Slot, condition: Slot) {
    let normal = unsafe { &mut *context.cast::<bounds::Normalizer>() };
    let condition = unsafe { &mut *condition.cast::<bounds::Condition>() };
    *condition = normal.condition(condition);
}

fn initialization(values:&mut [address::Initialization],normal:&mut bounds::Normalizer) {
    for value in values {
        match &mut value.source {
            address::InitializationSource::Position(origin)=>normal.origin(origin),
            address::InitializationSource::Task(borrow)=>borrow.normalize_contract(normal),
        }
        value.when=normal.condition(&value.when);
    }
}
type PublicAccess = view_contracts::Access;
type Slot = *mut std::ffi::c_void;
type Borrowed = *const std::ffi::c_void;

#[repr(C)]
struct AccessGroup {
    key: PublicAccess,
    condition: bounds::Condition,
}

#[repr(C)]
struct AccessGroupRow {
    links: [usize; 4],
    group: AccessGroup,
}

#[repr(C)]
struct AccessGroupHost {
    context: Slot,
    next: unsafe extern "C" fn(Slot) -> Borrowed,
    compare: unsafe extern "C" fn(Borrowed, Borrowed) -> i32,
    seed: unsafe extern "C" fn(Slot, Slot),
    merge: unsafe extern "C" fn(Slot, Slot),
    emit: unsafe extern "C" fn(Slot, Slot),
}

unsafe extern "C" {
    #[link_name = "bootstrap.contract_codec::group_public_access_conditions"]
    fn group_public_access_conditions(stride: usize, host: AccessGroupHost);
}

struct AccessGrouping<'a> {
    input: std::collections::btree_set::IntoIter<PublicAccess>,
    output: &'a mut BTreeSet<PublicAccess>,
    normal: &'a mut bounds::Normalizer,
    current: Option<AccessGroup>,
}

impl AccessGrouping<'_> {
    unsafe extern "C" fn next(context: Slot) -> Borrowed {
        let state = unsafe { &mut *context.cast::<Self>() };
        let Some(mut access) = state.input.next() else { return std::ptr::null(); };
        let normal = &mut *state.normal;
        match &mut access {
            PublicAccess::Resource { resources, borrows, .. } => {
                resources.normalize_contract(normal);
                borrows.normalize_contract(normal);
            }
            PublicAccess::Position { borrows, position, .. } => {
                borrows.normalize_contract(normal);
                if let Some(value) = &mut position.written { normal.proof(value); }
            }
            PublicAccess::Memory { borrows, .. } | PublicAccess::Dataset { borrows, .. } => {
                borrows.normalize_contract(normal);
            }
            PublicAccess::Initialized { borrows, initialized, .. } => {
                borrows.normalize_contract(normal);
                initialization(initialized, normal);
            }
            PublicAccess::Stored { borrows, value, .. } => {
                borrows.normalize_contract(normal);
                value.normalize_contract(normal);
            }
        }
        let condition = std::mem::replace(access.when_mut(), bounds::Condition::constant(true));
        let entry = state.current.insert(AccessGroup { key: access, condition });
        std::ptr::from_ref(&entry.key).cast()
    }

    unsafe extern "C" fn compare(access: Borrowed, entry: Borrowed) -> i32 {
        unsafe { (&*access.cast::<PublicAccess>()).cmp(&(*entry.cast::<AccessGroup>()).key) as i32 }
    }

    unsafe extern "C" fn seed(context: Slot, entry: Slot) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let mut group = state.current.take().unwrap();
        group.condition = state.normal.condition(&group.condition);
        unsafe { entry.cast::<AccessGroup>().write(group) };
    }

    unsafe extern "C" fn merge(context: Slot, entry: Slot) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let AccessGroup { condition, .. } = state.current.take().unwrap();
        let group = unsafe { &mut *entry.cast::<AccessGroup>() };
        group.condition = state.normal.union(&group.condition, &condition);
    }

    unsafe extern "C" fn emit(context: Slot, entry: Slot) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let AccessGroup { mut key, condition } = unsafe { entry.cast::<AccessGroup>().read() };
        *key.when_mut() = condition;
        state.output.insert(key);
    }
}

fn accesses(values: &mut BTreeSet<PublicAccess>, normal: &mut bounds::Normalizer) {
    const STRIDE: usize = {
        assert!(align_of::<AccessGroup>() <= 16);
        assert!(std::mem::offset_of!(AccessGroupRow, group) == 32);
        size_of::<AccessGroupRow>()
    };
    let mut grouping = AccessGrouping { input: std::mem::take(values).into_iter(), output: values, normal, current: None };
    let host = AccessGroupHost {
        context: std::ptr::from_mut(&mut grouping).cast(), next: AccessGrouping::next,
        compare: AccessGrouping::compare, seed: AccessGrouping::seed, merge: AccessGrouping::merge,
        emit: AccessGrouping::emit,
    };
    unsafe { group_public_access_conditions(STRIDE, host) };
}

pub(super) fn encode(original:&Contract,writer:&mut crate::module::codec::Writer) {
    let mut normal=bounds::Normalizer::new();let mut first=0;
    for parameter in &original.parameters {
        match &parameter.kind {
            CallParameterKind::Value(ty)=>{
                for(component,&(scalar,_))in ty.components.iter().enumerate(){normal.scalar(ValueIdentity::Register(first+component),scalar);}
                if ty.dataset.is_some()||matches!(ty.name.as_str(),"__blink_borrowed_dataset"|"__blink_address_dataset") {
                    normal.dataset(ValueIdentity::Register(first),ValueIdentity::Register(first+1));
                }
                first+=ty.components.len();
            },
            // ABI slots do not reconstruct source parameter numbers (Frame and
            // resource-only parameters need not occupy source argument slots).
            CallParameterKind::Reference{..}=>first+=2,
        }
    }
    let mut returned=original.returned.clone();
    let mut written=original.written.clone();
    let mut residency=original.residency.clone();
    let mut view_access=original.view_access.clone();
    let mut initialized=original.initialization.clone();
    let mut domain=original.domain.clone();
    let count = written.len() + 1;
    let mut roots = PublicRoots { returned: &mut returned, written: &mut written };
    let host = PublicProjectionHost {
        root: public_root, model: public_model, elements: public_elements, payload: public_payload,
        value: public_value, dataset: public_dataset, residency: public_residency,
        prefixes: public_prefixes, condition: public_condition,
    };
    // Both passes borrow the same projected fields until the original encoder consumes them.
    unsafe { project_public_models(slot(&mut roots), count, slot(&mut normal), host) };
    residency.normalize_contract(&mut normal);
    if let Some(access)=&mut view_access{accesses(access,&mut normal);}
    if let Some(values)=&mut initialized{initialization(values,&mut normal);}
    if let Some(domain)=&mut domain{for proof in domain.elements.values_mut(){normal.proof(proof);}}
    drop(normal);
    unsafe{Contract::write_public(writer,&original.parameters,&original.result,&original.inputs,&original.element_inputs,&returned,&written,&original.requires,&original.target,&original.frame,&original.fallible,&domain,&residency,view_access.as_ref().unwrap(),initialized.as_ref().unwrap());}
}
