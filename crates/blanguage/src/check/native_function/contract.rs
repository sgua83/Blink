//! The sole public contract projection. Checking retains its shared facts;
//! only normalized fields need temporary copies for the original encoder.
use super::*;

#[derive(Default)]
#[repr(C)]
struct PublicParameter {
    ty: Borrowed,
    name: *const u8,
    name_len: usize,
    components: usize,
    dataset: u32,
}

#[repr(C)]
struct PublicValueRegisters {
    ty: Borrowed,
    data: *const Reg,
    count: usize,
    components: usize,
}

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
    descriptions: Slot,
    root: unsafe extern "C" fn(Slot, usize) -> Slot,
    model: unsafe extern "C" fn(Slot) -> PublicModel,
    elements: unsafe extern "C" fn(Slot) -> PublicElements,
    payload: unsafe extern "C" fn(Slot, usize) -> Slot,
    parameter: unsafe extern "C" fn(Borrowed, usize) -> PublicParameter,
    registers: unsafe extern "C" fn(Borrowed) -> PublicValueRegisters,
    component: unsafe extern "C" fn(Borrowed, usize) -> Borrowed,
    scalar: unsafe extern "C" fn(Slot, Reg, Borrowed),
    input_dataset: unsafe extern "C" fn(Slot, Reg, Reg),
    value: unsafe extern "C" fn(Slot, Slot),
    dataset: unsafe extern "C" fn(Slot, Borrowed, Borrowed),
    residency: unsafe extern "C" fn(Slot, Slot),
    prefixes: unsafe extern "C" fn(Slot, Slot),
    condition: unsafe extern "C" fn(Slot, Slot),
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_model::project_public_models"]
    fn project_public_models(roots: Slot, parameters: usize, count: usize, normal: Slot, host: PublicProjectionHost);
    #[link_name = "bootstrap.contract_codec::describe_contract_scalar"]
    fn describe_scalar(descriptions: Slot, register: Reg, scalar: Borrowed);
    #[link_name = "bootstrap.contract_codec::describe_contract_input"]
    fn describe_input(descriptions: Slot, root: Reg, length: Reg);
    #[link_name = "bootstrap.contract_codec::describe_contract_length"]
    fn describe_length(descriptions: Slot, root: &ValueIdentity, length: &ValueIdentity);
}

type Payloads = Vec<Option<Box<Returned>>>;

struct PublicRoots<'a> {
    parameters: &'a [CallParameter],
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

unsafe extern "C" fn public_parameter(roots: Borrowed, index: usize) -> PublicParameter {
    let roots = unsafe { &*roots.cast::<PublicRoots<'_>>() };
    match &roots.parameters[index].kind {
        CallParameterKind::Value(ty) => PublicParameter {
            ty: std::ptr::from_ref(ty).cast(), name: ty.name.as_ptr(), name_len: ty.name.len(),
            components: ty.components.len(), dataset: u32::from(ty.dataset.is_some()),
        },
        CallParameterKind::Reference { .. } => PublicParameter::default(),
    }
}

unsafe extern "C" fn public_registers(value: Borrowed) -> PublicValueRegisters {
    let value = unsafe { &*value.cast::<Value>() };
    PublicValueRegisters {
        ty: std::ptr::from_ref(&value.ty).cast(), data: value.regs.as_ptr(),
        count: value.regs.len(), components: value.ty.components.len(),
    }
}

unsafe extern "C" fn public_component(ty: Borrowed, index: usize) -> Borrowed {
    let ty = unsafe { &*ty.cast::<Ty>() };
    std::ptr::from_ref(&ty.components[index].0).cast()
}

unsafe extern "C" fn public_value(context: Slot, value: Slot) {
    let normal = unsafe { &mut *context.cast::<bounds::Normalizer>() };
    let value = unsafe { &mut *value.cast::<Value>() };
    normal.proof(&mut value.proof);
}

unsafe extern "C" fn public_dataset(context: Slot, root: Borrowed, length: Borrowed) {
    let root = unsafe { &*root.cast::<Value>() };
    let length = unsafe { &*length.cast::<Value>() };
    unsafe { describe_length(context, &root.identity(), &length.identity()) };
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
    let mut normal = bounds::Normalizer::new();
    let mut returned=original.returned.clone();
    let mut written=original.written.clone();
    let mut residency=original.residency.clone();
    let mut view_access=original.view_access.clone();
    let mut initialized=original.initialization.clone();
    let mut domain=original.domain.clone();
    let count = written.len() + 1;
    let mut roots = PublicRoots { parameters: &original.parameters, returned: &mut returned, written: &mut written };
    let normal_slot = slot(&mut normal);
    let host = PublicProjectionHost {
        descriptions: unsafe { bounds::Normalizer::descriptions(normal_slot.cast()) },
        root: public_root, model: public_model, elements: public_elements, payload: public_payload,
        parameter: public_parameter, registers: public_registers, component: public_component,
        scalar: describe_scalar, input_dataset: describe_input, value: public_value,
        dataset: public_dataset, residency: public_residency,
        prefixes: public_prefixes, condition: public_condition,
    };
    // Both passes borrow the same projected fields until the original encoder consumes them.
    unsafe { project_public_models(slot(&mut roots), original.parameters.len(), count, normal_slot, host) };
    residency.normalize_contract(&mut normal);
    if let Some(access)=&mut view_access{accesses(access,&mut normal);}
    if let Some(values)=&mut initialized{initialization(values,&mut normal);}
    if let Some(domain)=&mut domain{for proof in domain.elements.values_mut(){normal.proof(proof);}}
    drop(normal);
    unsafe{Contract::write_public(writer,&original.parameters,&original.result,&original.inputs,&original.element_inputs,&returned,&written,&original.requires,&original.target,&original.frame,&original.fallible,&domain,&residency,view_access.as_ref().unwrap(),initialized.as_ref().unwrap());}
}
