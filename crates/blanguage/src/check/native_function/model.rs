//! Typed storage for the native model and return-contract walkers.
use super::*;
use std::{ffi::c_void, ptr};

#[derive(Clone, Copy)]
#[repr(u32)]
enum Kind {
    Unit,
    Value,
    Owned,
    Data,
}

#[repr(C)]
struct ModelView {
    children: usize,
    kind: Kind,
    variants: u32,
}

#[repr(C)]
struct RegisterPart {
    child: *mut c_void,
    parent_type: *const c_void,
    parent_value: *const c_void,
    child_type: *const c_void,
    offset: u32,
}

#[repr(C)]
struct Component {
    word: u32,
    size: u32,
}

#[repr(C)]
struct RebindHost {
    view: unsafe extern "C" fn(*const c_void) -> ModelView,
    child: unsafe extern "C" fn(*mut c_void, usize, u32) -> RegisterPart,
    component_count: unsafe extern "C" fn(*const c_void) -> usize,
    component: unsafe extern "C" fn(*const c_void, usize) -> Component,
    register: unsafe extern "C" fn(*const c_void, usize) -> Reg,
    root: unsafe extern "C" fn(*mut c_void, *mut c_void),
    reset: unsafe extern "C" fn(*mut c_void),
    append: unsafe extern "C" fn(*mut c_void, Reg),
    input: unsafe extern "C" fn(*const c_void, usize) -> Reg,
    dataset: unsafe extern "C" fn(*mut c_void, Reg, Reg),
}

type Bindings = BTreeMap<ValueIdentity, bounds::Proof>;

#[derive(Clone, Copy)]
#[repr(C)]
struct Translation {
    bindings: *const c_void,
    stored: u32,
    element_residency: u32,
}

#[repr(u32)]
#[allow(dead_code)]
enum ValuePart {
    Scalar,
    DatasetRoot,
    DatasetLength,
}

#[repr(u32)]
#[allow(dead_code)]
enum DatasetPart {
    OutputProofs,
    Residency,
    Prefixes,
    Count,
    Elements,
}

#[repr(C)]
struct Values {
    value: *mut c_void,
    model: *const c_void,
}

#[repr(C)]
struct Children {
    value: *mut c_void,
    model: *const c_void,
}

#[repr(C)]
struct TranslateHost {
    view: unsafe extern "C" fn(*const c_void) -> ModelView,
    values: unsafe extern "C" fn(*mut c_void, *const c_void, ValuePart) -> Values,
    bind_value: unsafe extern "C" fn(Values, Translation) -> u32,
    finish_value: unsafe extern "C" fn(*mut c_void, u32),
    dataset: unsafe extern "C" fn(*mut c_void, *const c_void, Translation, DatasetPart),
    children: unsafe extern "C" fn(*mut c_void, *const c_void, usize) -> Children,
    clear: unsafe extern "C" fn(*mut c_void, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_model::rebind_model"]
    fn rebind(value: *mut c_void, registers: *mut c_void, deep: u32, host: RebindHost);

    #[link_name = "bootstrap.native_model::translate_model"]
    fn translate(
        value: *mut c_void,
        model: *const c_void,
        context: Translation,
        host: TranslateHost,
    );
}

unsafe extern "C" fn view(value: *const c_void) -> ModelView {
    match unsafe { &*value.cast::<Returned>() } {
        Returned::Unit => ModelView {
            children: 0,
            kind: Kind::Unit,
            variants: 0,
        },
        Returned::Value(_) => ModelView {
            children: 0,
            kind: Kind::Value,
            variants: 0,
        },
        Returned::Dataset(_) => ModelView {
            children: 0,
            kind: Kind::Data,
            variants: 0,
        },
        Returned::OwnedValue(value) => ModelView {
            children: value.payloads.len(),
            kind: Kind::Owned,
            variants: u32::from(value.value.ty.has_variants()),
        },
    }
}

fn owned(value: &Returned) -> &owned_values::OwnedValuePayload {
    let Returned::OwnedValue(value) = value else {
        unsafe { std::hint::unreachable_unchecked() }
    };
    value
}

fn owned_mut(value: &mut Returned) -> &mut owned_values::OwnedValuePayload {
    let Returned::OwnedValue(value) = value else {
        unsafe { std::hint::unreachable_unchecked() }
    };
    value
}

fn data(value: &Returned) -> &application::DataPayload {
    let Returned::Dataset(value) = value else {
        unsafe { std::hint::unreachable_unchecked() }
    };
    value
}

fn data_mut(value: &mut Returned) -> &mut application::DataPayload {
    let Returned::Dataset(value) = value else {
        unsafe { std::hint::unreachable_unchecked() }
    };
    value
}

unsafe extern "C" fn register_child(
    value: *mut c_void,
    index: usize,
    variant: u32,
) -> RegisterPart {
    let owner = owned_mut(unsafe { &mut *value.cast::<Returned>() });
    let Some(child) = owner.payloads[index].as_deref_mut() else {
        return RegisterPart {
            child: ptr::null_mut(),
            parent_type: ptr::null(),
            parent_value: ptr::null(),
            child_type: ptr::null(),
            offset: 0,
        };
    };
    let parent = &owner.value.ty;
    let (offset, ty) = if variant != 0 {
        (
            parent.variant_payload_offset(),
            parent.variants[index].ty.as_ref(),
        )
    } else {
        parent.aggregate_part(index)
    };
    RegisterPart {
        child: ptr::from_mut(child).cast(),
        parent_type: ptr::from_ref(parent).cast(),
        parent_value: ptr::from_ref(&owner.value).cast(),
        child_type: ptr::from_ref(ty).cast(),
        offset,
    }
}

unsafe extern "C" fn component_count(ty: *const c_void) -> usize {
    unsafe { &*ty.cast::<Ty>() }.components.len()
}

unsafe extern "C" fn component(ty: *const c_void, index: usize) -> Component {
    let (scalar, word) = unsafe { &*ty.cast::<Ty>() }.components[index];
    Component {
        word,
        size: scalar.size(),
    }
}

unsafe extern "C" fn register(value: *const c_void, index: usize) -> Reg {
    unsafe { &*value.cast::<Value>() }.regs[index]
}

unsafe extern "C" fn rebind_root(value: *mut c_void, registers: *mut c_void) {
    let registers = unsafe { &mut *registers.cast::<Vec<Reg>>() };
    match unsafe { &mut *value.cast::<Returned>() } {
        Returned::Value(value) => value.regs = std::mem::take(registers),
        Returned::OwnedValue(owner) => {
            owner.value.regs = std::mem::take(registers);
            owner.place = None;
        }
        _ => {}
    }
}

unsafe extern "C" fn reset_registers(value: *mut c_void) {
    match unsafe { &mut *value.cast::<Returned>() } {
        Returned::Value(value) => value.regs.clear(),
        Returned::OwnedValue(owner) => {
            owner.value.regs.clear();
            owner.place = None;
        }
        _ => {}
    }
}

unsafe extern "C" fn append_register(value: *mut c_void, reg: Reg) {
    match unsafe { &mut *value.cast::<Returned>() } {
        Returned::Value(value) => value.regs.push(reg),
        Returned::OwnedValue(owner) => owner.value.regs.push(reg),
        _ => {}
    }
}

unsafe extern "C" fn input_register(value: *const c_void, index: usize) -> Reg {
    (unsafe { &*value.cast::<Vec<Reg>>() })[index]
}

fn bind_dataset_registers(data: &mut application::DataPayload, root: Reg, length: Reg) {
    data.root.regs.clear();
    data.root.regs.push(root);
    data.length.regs.clear();
    data.length.regs.push(length);
}

fn bind_dataset_length(data: &mut application::DataPayload, identity: ValueIdentity) {
    data.length.proof = bounds::Proof::capture(&data.length)
        .with_domains(Domains::from([IndexDomain::ApplicationLength(identity)]));
}

unsafe extern "C" fn projected_dataset(value: *mut c_void, root: Reg, length: Reg) {
    let data = data_mut(unsafe { &mut *value.cast::<Returned>() });
    bind_dataset_registers(data, root, length);
    data.place = None;
    data.initialization = None;
}

unsafe extern "C" fn shallow_dataset(value: *mut c_void, root: Reg, length: Reg) {
    let data = data_mut(unsafe { &mut *value.cast::<Returned>() });
    bind_dataset_registers(data, root, length);
    data.root.proof = bounds::Proof::capture(&data.root);
    let identity = data.root.identity();
    bind_dataset_length(data, identity);
}

unsafe extern "C" fn moved_dataset(value: *mut c_void, root: Reg, length: Reg) {
    let data = data_mut(unsafe { &mut *value.cast::<Returned>() });
    let mut borrow = data.root.proof.view_borrow(0);
    if borrow.empty() {
        borrow.sources.insert(view::Source::Data(data.root.identity()));
    }
    bind_dataset_registers(data, root, length);
    data.place = None;
    let identity = ValueIdentity::Register(root);
    data.root.proof = bounds::Proof::default().with_identity(identity);
    data.root.proof.set_view_borrow(0, borrow);
    bind_dataset_length(data, identity);
}

fn rebind_with(value: &mut Returned, mut registers: Vec<Reg>, deep: u32,
    dataset: unsafe extern "C" fn(*mut c_void, Reg, Reg)) {
    let host = RebindHost {
        view, child: register_child, component_count, component, register,
        root: rebind_root, reset: reset_registers, append: append_register,
        input: input_register, dataset,
    };
    unsafe { rebind(ptr::from_mut(value).cast(), ptr::from_mut(&mut registers).cast(), deep, host); }
}

// Interface numbers do not allocate real IR registers or emit conversions.
pub(in crate::check) fn rebind_model(value: &mut Returned, registers: Vec<Reg>) {
    rebind_with(value, registers, 1, projected_dataset);
}

pub(in crate::check) fn rebind_moved_model(value: &mut Returned, registers: Vec<Reg>) {
    rebind_with(value, registers, 1, moved_dataset);
}

pub(in crate::check) fn rebind_storage_value(value: &mut Returned, registers: Vec<Reg>) {
    rebind_with(value, registers, 0, shallow_dataset);
}

unsafe extern "C" fn values(value: *mut c_void, model: *const c_void, part: ValuePart) -> Values {
    let value = unsafe { &mut *value.cast::<Returned>() };
    let model = unsafe { model.cast::<Returned>().as_ref() };
    let (current, source) = match part {
        ValuePart::Scalar => (
            unsafe { value.view_value_mut().unwrap_unchecked() },
            model.map(|model| unsafe { model.view_value().unwrap_unchecked() }),
        ),
        ValuePart::DatasetRoot => (
            &mut data_mut(value).root,
            model.map(|model| &data(model).root),
        ),
        ValuePart::DatasetLength => (
            &mut data_mut(value).length,
            model.map(|model| &data(model).length),
        ),
    };
    Values {
        value: ptr::from_mut(current).cast(),
        model: source.map_or(ptr::null(), |value| ptr::from_ref(value).cast()),
    }
}

unsafe extern "C" fn bind_value(values: Values, context: Translation) -> u32 {
    let value = unsafe { &mut *values.value.cast::<Value>() };
    let model = unsafe { values.model.cast::<Value>().as_ref() };
    let bindings = unsafe { &*context.bindings.cast::<Bindings>() };
    let proof = model.map_or(&value.proof, |model| &model.proof);
    value.proof = proof.at_call(bindings);
    if let Some(model) = model {
        value.constant.clone_from(&model.constant);
    }
    u32::from(value.constant.is_some())
}

unsafe extern "C" fn finish_value(value: *mut c_void, known: u32) {
    let value = unsafe { &mut *value.cast::<Value>() };
    if known != 0 {
        value.constant = value.proof.known_value(&value.ty);
    }
    value.uniform = false;
}

unsafe extern "C" fn write_dataset(
    value: *mut c_void,
    model: *const c_void,
    context: Translation,
    part: DatasetPart,
) {
    let value = data_mut(unsafe { &mut *value.cast::<Returned>() });
    let model = unsafe { model.cast::<Returned>().as_ref() }.map(data);
    let bindings = unsafe { &*context.bindings.cast::<Bindings>() };
    match part {
        DatasetPart::OutputProofs => {
            value.root.proof = bounds::Proof::capture(&value.root);
            value.length.proof =
                bounds::Proof::capture(&value.length).with_domains(Domains::from([
                    IndexDomain::ApplicationLength(value.root.identity()),
                ]));
        }
        DatasetPart::Residency => {
            let residency = model.map_or(&value.residency, |model| &model.residency);
            value.residency = if context.element_residency != 0 {
                residency.element_indices(bindings)
            } else {
                residency.at_call(bindings)
            };
        }
        DatasetPart::Prefixes => {
            let prefixes = model.map_or(&value.prefixes, |model| &model.prefixes);
            value.prefixes = prefixes
                .iter()
                .map(|(&word, fact)| (word, fact.at_call(bindings)))
                .collect();
        }
        DatasetPart::Count => value.count = unsafe { model.unwrap_unchecked() }.count,
        DatasetPart::Elements => {
            let elements = match model {
                Some(model) => model.elements.clone(),
                None => std::mem::take(&mut value.elements),
            };
            value.elements = elements.map(
                &mut |mut element| {
                    let scope = application::element_scope_bindings(
                        bindings,
                        element.register_count(),
                        context.stored != 0,
                    );
                    let local = Translation {
                        bindings: ptr::from_ref(&scope).cast(),
                        stored: 1,
                        element_residency: context.element_residency,
                    };
                    unsafe {
                        translate(
                            ptr::from_mut(element.as_mut()).cast(),
                            ptr::null(),
                            local,
                            translate_host(),
                        );
                    }
                    element
                },
                &mut |condition| condition.at_call(bindings),
            );
        }
    }
}

unsafe extern "C" fn translated_children(
    value: *mut c_void,
    model: *const c_void,
    index: usize,
) -> Children {
    let child = owned_mut(unsafe { &mut *value.cast::<Returned>() }).payloads[index].as_deref_mut();
    let source = unsafe { model.cast::<Returned>().as_ref() }
        .and_then(|model| owned(model).payloads[index].as_deref());
    Children {
        value: child.map_or(ptr::null_mut(), |value| ptr::from_mut(value).cast()),
        model: source.map_or(ptr::null(), |value| ptr::from_ref(value).cast()),
    }
}

unsafe extern "C" fn clear_payload(value: *mut c_void, index: usize) {
    owned_mut(unsafe { &mut *value.cast::<Returned>() }).payloads[index] = None;
}

fn translate_host() -> TranslateHost {
    TranslateHost {
        view,
        values,
        bind_value,
        finish_value,
        dataset: write_dataset,
        children: translated_children,
        clear: clear_payload,
    }
}

pub(in crate::check) fn translate_returned(
    value: &mut Returned,
    model: &Returned,
    bindings: &Bindings,
    stored: bool,
) {
    let context = Translation {
        bindings: ptr::from_ref(bindings).cast(),
        stored: u32::from(stored),
        element_residency: u32::from(stored),
    };
    unsafe {
        translate(
            ptr::from_mut(value).cast(),
            ptr::from_ref(model).cast(),
            context,
            translate_host(),
        );
    }
}

pub(in crate::check) fn translate_in_place(
    value: &mut Returned,
    bindings: &Bindings,
    stored: bool,
) {
    let context = Translation {
        bindings: ptr::from_ref(bindings).cast(),
        stored: u32::from(stored),
        element_residency: 0,
    };
    unsafe {
        translate(
            ptr::from_mut(value).cast(),
            ptr::null(),
            context,
            translate_host(),
        );
    }
}
