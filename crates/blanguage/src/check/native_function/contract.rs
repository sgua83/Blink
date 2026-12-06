//! Normalization and serialization of compiled function contracts.
//! Source checking retains its facts. Restored object contracts transfer the
//! decoded fields directly into the same normalization.
use super::{Value, address, application, bounds, owned_values, prefix, residency, returns::Returned,
    view, view_contracts};
use crate::{
    ast::{ContractKind, ContractPredicate, Target},
    codec::contracts::resources::Input as ResourceInput,
    compiled_facts::ValueIdentity,
    ir::{CallParameter, CallParameterKind, Reg, Ty},
};
use std::collections::{BTreeMap, BTreeSet};

pub(super) mod domain {
    use crate::{ast::Target, ir::*};

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct Output {
        pub binding: usize,
        pub domain: Option<usize>,
        pub words: Vec<u32>,
    }
    #[derive(Clone)]
    pub(crate) struct Interface {
        pub instance: String,
        pub target: Target,
        pub buffers: Vec<Buffer>,
        pub textures: Vec<TextureBinding>,
        pub write_regions: std::collections::BTreeMap<usize, std::collections::BTreeSet<(u32, u32)>>,
        pub uniforms: Vec<Uniform>,
        pub length_requirements: Vec<(usize, usize)>,
        pub element_requirements: Vec<ElementFact>,
        pub prefix_guarantees: Vec<PrefixRelation>,
        pub outputs: Vec<Output>,
        pub elements: crate::check::ElementProofs,
    }

    crate::codec::contracts::projected_record!(Output,
        "bootstrap.contract_codec::contract_write_domain_output", "bootstrap.contract_codec::contract_read_domain_output", {
            binding: usize,
            domain: Option<usize>,
            words: Vec<u32>,
        });

    crate::codec::contracts::projected_record!(Interface,
        "bootstrap.contract_codec::contract_write_domain_interface", "bootstrap.contract_codec::contract_read_domain_interface", {
            instance: String,
            target: Target,
            buffers: Vec<Buffer>,
            textures: Vec<TextureBinding>,
            write_regions: std::collections::BTreeMap<usize, std::collections::BTreeSet<(u32, u32)>>,
            uniforms: Vec<Uniform>,
            length_requirements: Vec<(usize, usize)>,
            element_requirements: Vec<ElementFact>,
            prefix_guarantees: Vec<PrefixRelation>,
            outputs: Vec<Output>,
            elements: crate::check::ElementProofs,
        });
}

#[derive(Clone)]
pub(crate) struct Contract {
    pub(super) parameters: Vec<CallParameter>,
    pub(super) result: Option<Ty>,
    pub(super) inputs: Vec<Reg>,
    pub(super) element_inputs:BTreeMap<ResourceInput,(usize,usize)>,
    pub(super) returned: Option<Returned>,
    pub(super) written: Vec<Option<Returned>>,
    pub(super) requires: BTreeSet<(ContractKind, ContractPredicate)>,
    pub(super) target: Target,
    pub(super) frame: bool,
    pub(super) fallible: bool,
    pub(super) domain: Option<domain::Interface>,
    pub(super) residency: residency::Contract,
    pub(super) view_access:Option<BTreeSet<view_contracts::Access>>,
    pub(super) initialization:Option<Vec<address::Initialization>>,
}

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
    owned_model: unsafe extern "C" fn(Slot) -> PublicModel,
    dataset_model: unsafe extern "C" fn(Slot) -> PublicModel,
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

#[repr(C)]
struct PublicContractFields {
    residency: Slot,
    accesses: Slot,
    initialization: PublicInitializationSpan,
    elements: prefix::ElementProofTree,
}

#[repr(C)]
struct PublicContractHost {
    models: PublicProjectionHost,
    initialization: PublicInitializationHost,
    residency: unsafe extern "C" fn(Slot, Slot),
    accesses: unsafe extern "C" fn(Slot, Slot),
    element_proof: unsafe extern "C" fn(Slot, usize, Slot),
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_model::project_public_contract"]
    fn project_public_contract(
        roots: Slot, parameters: usize, count: usize, normal: Slot,
        fields: PublicContractFields, host: PublicContractHost,
    );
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

unsafe extern "C" fn public_owned_model(payload: Slot) -> PublicModel {
    let value = unsafe { &mut *payload.cast::<owned_values::OwnedValuePayload>() };
    PublicModel {
        value: slot(&mut value.value), payloads: slot(&mut value.payloads),
        payload_count: value.payloads.len(), ..Default::default()
    }
}

unsafe extern "C" fn public_dataset_model(payload: Slot) -> PublicModel {
    let data = unsafe { &mut *payload.cast::<application::DataPayload>() };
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

unsafe extern "C" fn public_contract_residency(context: Slot, residency: Slot) {
    let normal = unsafe { &mut *context.cast::<bounds::Normalizer>() };
    unsafe { &mut *residency.cast::<residency::Contract>() }.normalize_contract(normal);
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

type PublicAccess = view_contracts::Access;
type AccessKey = view_contracts::Access<()>;
type Slot = *mut std::ffi::c_void;
type Borrowed = *const std::ffi::c_void;

#[derive(Default)]
#[repr(C)]
struct PublicInitializationSpan {
    data: Slot,
    count: usize,
    stride: usize,
}

impl PublicInitializationSpan {
    fn of(values: &mut [address::Initialization]) -> Self {
        Self {
            data: values.as_mut_ptr().cast(), count: values.len(),
            stride: size_of::<address::Initialization>(),
        }
    }
}

#[repr(C)]
struct PublicInitializationFields { origin: Slot, borrow: Slot, condition: Slot }

#[repr(C)]
struct PublicInitializationHost {
    project: unsafe extern "C" fn(Slot) -> PublicInitializationFields,
    origin: unsafe extern "C" fn(Slot, Slot),
    borrow: unsafe extern "C" fn(Slot, Slot),
    condition: unsafe extern "C" fn(Slot, Slot),
}

impl PublicInitializationHost {
    const HOST: Self = Self {
        project: initialization_fields, origin: normalize_origin, borrow: normalize_borrow,
        condition: public_condition,
    };
}

unsafe extern "C" fn initialization_fields(value: Slot) -> PublicInitializationFields {
    let value = unsafe { &mut *value.cast::<address::Initialization>() };
    let (origin, borrow) = match &mut value.source {
        address::InitializationSource::Position(origin) => (slot(origin), std::ptr::null_mut()),
        address::InitializationSource::Task(borrow) => (std::ptr::null_mut(), slot(borrow)),
    };
    PublicInitializationFields { origin, borrow, condition: slot(&mut value.when) }
}

unsafe extern "C" fn normalize_origin(normal: Slot, origin: Slot) {
    unsafe { &mut *normal.cast::<bounds::Normalizer>() }.origin(unsafe { &mut *origin.cast::<address::Origin>() });
}

unsafe extern "C" fn normalize_borrow(normal: Slot, borrow: Slot) {
    unsafe { &mut *borrow.cast::<view::Borrow>() }.normalize_contract(unsafe { &mut *normal.cast::<bounds::Normalizer>() });
}

unsafe extern "C" fn normalize_proof(normal: Slot, proof: Slot) {
    unsafe { &mut *normal.cast::<bounds::Normalizer>() }.proof(unsafe { &mut *proof.cast::<bounds::Proof>() });
}

#[derive(Default)]
#[repr(C)]
struct PublicAccessFields {
    resources: Slot,
    borrow: Slot,
    proof: Slot,
    stored: Slot,
    initialized: PublicInitializationSpan,
}

unsafe extern "C" fn access_fields(access: Slot) -> PublicAccessFields {
    use view_contracts::Access;
    match unsafe { &mut *access.cast::<AccessKey>() } {
        Access::Resource { resources, borrows, .. } => PublicAccessFields {
            resources: slot(resources), borrow: slot(borrows), ..Default::default()
        },
        Access::Position { borrows, position, .. } => PublicAccessFields {
            borrow: slot(borrows), proof: position.written.as_mut().map_or(std::ptr::null_mut(), slot),
            ..Default::default()
        },
        Access::Memory { borrows, .. } | Access::Dataset { borrows, .. } =>
            PublicAccessFields { borrow: slot(borrows), ..Default::default() },
        Access::Initialized { borrows, initialized, .. } => PublicAccessFields {
            borrow: slot(borrows), initialized: PublicInitializationSpan::of(initialized), ..Default::default()
        },
        Access::Stored { borrows, value, .. } => PublicAccessFields {
            borrow: slot(borrows), stored: slot(value), ..Default::default()
        },
    }
}

#[repr(C)]
struct AccessGroup {
    key: AccessKey,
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
    normal: Slot,
    initialization: PublicInitializationHost,
    next: unsafe extern "C" fn(Slot) -> Slot,
    project: unsafe extern "C" fn(Slot) -> PublicAccessFields,
    proof: unsafe extern "C" fn(Slot, Slot),
    compare: unsafe extern "C" fn(Borrowed, Borrowed) -> i32,
    seed: unsafe extern "C" fn(Slot, Slot, Slot),
    merge: unsafe extern "C" fn(Slot, Slot, Slot),
    emit: unsafe extern "C" fn(Slot, Slot),
}

unsafe extern "C" {
    #[link_name = "bootstrap.contract_codec::group_public_access_conditions"]
    fn group_public_access_conditions(stride: usize, host: AccessGroupHost);
}

struct AccessGrouping<'a> {
    input: std::collections::btree_set::IntoIter<PublicAccess>,
    output: &'a mut BTreeSet<PublicAccess>,
    current: Option<AccessGroup>,
}

impl AccessGrouping<'_> {
    unsafe extern "C" fn next(context: Slot) -> Slot {
        let state = unsafe { &mut *context.cast::<Self>() };
        let Some(access) = state.input.next() else { return std::ptr::null_mut(); };
        let (key, condition) = access.replace_when(());
        slot(&mut state.current.insert(AccessGroup { key, condition }).key)
    }

    unsafe extern "C" fn compare(access: Borrowed, entry: Borrowed) -> i32 {
        unsafe { (&*access.cast::<AccessKey>()).cmp(&(*entry.cast::<AccessGroup>()).key) as i32 }
    }

    unsafe extern "C" fn seed(context: Slot, normal: Slot, entry: Slot) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let normal = unsafe { &mut *normal.cast::<bounds::Normalizer>() };
        let mut group = state.current.take().unwrap();
        group.condition = normal.condition(&group.condition);
        unsafe { entry.cast::<AccessGroup>().write(group) };
    }

    unsafe extern "C" fn merge(context: Slot, normal: Slot, entry: Slot) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let normal = unsafe { &mut *normal.cast::<bounds::Normalizer>() };
        let AccessGroup { condition, .. } = state.current.take().unwrap();
        let group = unsafe { &mut *entry.cast::<AccessGroup>() };
        group.condition = normal.union(&group.condition, &condition);
    }

    unsafe extern "C" fn emit(context: Slot, entry: Slot) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let AccessGroup { key, condition } = unsafe { entry.cast::<AccessGroup>().read() };
        state.output.insert(key.replace_when(condition).0);
    }
}

fn accesses(values: &mut BTreeSet<PublicAccess>, normal: &mut bounds::Normalizer) {
    const STRIDE: usize = {
        assert!(align_of::<AccessGroup>() <= 16);
        assert!(std::mem::offset_of!(AccessGroupRow, group) == 32);
        size_of::<AccessGroupRow>()
    };
    let mut grouping = AccessGrouping { input: std::mem::take(values).into_iter(), output: values, current: None };
    let host = AccessGroupHost {
        context: slot(&mut grouping), normal: slot(normal), initialization: PublicInitializationHost::HOST,
        next: AccessGrouping::next, project: access_fields, proof: normalize_proof,
        compare: AccessGrouping::compare, seed: AccessGrouping::seed,
        merge: AccessGrouping::merge, emit: AccessGrouping::emit,
    };
    unsafe { group_public_access_conditions(STRIDE, host) };
}

unsafe extern "C" fn public_accesses(normal: Slot, access: Slot) {
    accesses(unsafe { &mut *access.cast::<BTreeSet<PublicAccess>>() },
        unsafe { &mut *normal.cast::<bounds::Normalizer>() });
}

unsafe extern "C" fn public_domain_proof(normal: Slot, _: usize, proof: Slot) {
    unsafe { normalize_proof(normal, proof) };
}

struct Projection {
    returned: Option<Returned>,
    written: Vec<Option<Returned>>,
    residency: residency::Contract,
    view_access: Option<BTreeSet<PublicAccess>>,
    initialized: Option<Vec<address::Initialization>>,
    domain: Option<domain::Interface>,
}

fn encode(original: &Contract, writer: &mut crate::codec::Writer) {
    let projection = Projection {
        returned: original.returned.clone(),
        written: original.written.clone(),
        residency: original.residency.clone(),
        view_access: original.view_access.clone(),
        initialized: original.initialization.clone(),
        domain: original.domain.clone(),
    };
    encode_projection(original, projection, writer);
}

impl Contract {
    fn into_canonical_bytes(mut self) -> Vec<u8> {
        let projection = Projection {
            returned: self.returned.take(),
            written: std::mem::take(&mut self.written),
            residency: std::mem::take(&mut self.residency),
            view_access: self.view_access.take(),
            initialized: self.initialization.take(),
            domain: self.domain.take(),
        };
        let mut writer = crate::codec::Writer::default();
        encode_projection(&self, projection, &mut writer);
        writer.0
    }
}

fn encode_projection(original: &Contract, projection: Projection, writer: &mut crate::codec::Writer) {
    let Projection {
        mut returned, mut written, mut residency, mut view_access, mut initialized, mut domain,
    } = projection;
    let mut normal = bounds::Normalizer::new();
    let count = written.len() + 1;
    let mut roots = PublicRoots { parameters: &original.parameters, returned: &mut returned, written: &mut written };
    let normal_slot = slot(&mut normal);
    let models = PublicProjectionHost {
        descriptions: unsafe { bounds::Normalizer::descriptions(normal_slot.cast()) },
        root: public_root, owned_model: public_owned_model, dataset_model: public_dataset_model,
        elements: public_elements, payload: public_payload,
        parameter: public_parameter, registers: public_registers, component: public_component,
        scalar: describe_scalar, input_dataset: describe_input, value: public_value,
        dataset: public_dataset, residency: public_residency,
        prefixes: public_prefixes, condition: public_condition,
    };
    let fields = PublicContractFields {
        residency: slot(&mut residency),
        accesses: view_access.as_mut().map_or(std::ptr::null_mut(), slot),
        initialization: initialized.as_deref_mut().map_or_else(Default::default, PublicInitializationSpan::of),
        elements: domain.as_mut().map_or_else(Default::default,
            |domain| prefix::ElementProofTree::borrowed_mut(&mut domain.elements)),
    };
    let host = PublicContractHost {
        models, initialization: PublicInitializationHost::HOST,
        residency: public_contract_residency, accesses: public_accesses,
        element_proof: public_domain_proof,
    };
    unsafe { project_public_contract(slot(&mut roots), original.parameters.len(), count, normal_slot, fields, host) };
    drop(normal);
    unsafe{Contract::write_public(writer,&original.parameters,&original.result,&original.inputs,&original.element_inputs,&returned,&written,&original.requires,&original.target,&original.frame,&original.fallible,&domain,&residency,view_access.as_ref().unwrap(),initialized.as_ref().unwrap());}
}

// 已编译符号的空合同表示没有B函数合同；非空合同由原所有者交接规范身份。
pub(crate) fn read_function_contract(bytes: &[u8], same_producer: bool) -> crate::codec::Result<Vec<u8>> {
    use crate::codec::Decode;
    if bytes.is_empty() {
        return Ok(Vec::new());
    }
    let contract = Contract::from_bytes(bytes)?;
    if same_producer {
        drop(contract);
        Ok(bytes.to_vec())
    } else {
        Ok(contract.into_canonical_bytes())
    }
}

pub(crate) fn compiled_task_signature(bytes:&[u8]) -> std::result::Result<(Vec<CallParameter>,Option<Ty>,bool),&'static str> {
    use crate::codec::Decode;
    let mut contract=Contract::from_bytes(bytes).map_err(|_|"invalid compiled ordinary worker contract")?;
    if !contract.frame
        && matches!(contract.parameters.first().map(|parameter|&parameter.kind),Some(CallParameterKind::Value(ty)) if ty.name=="__blink_frame")
    {
        contract.parameters.remove(0);
    }
    Ok((contract.parameters,contract.result,contract.fallible))
}

// Physical construction for the original public contract wire.
crate::codec::contracts::codec!(Contract);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Bytes, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };

    #[repr(C)]
    struct Fields {
        parameters: Slot,
        result: Slot,
        element_inputs: Slot,
        returned: Slot,
        written: Slot,
        requires: Slot,
        domain: Slot,
        residency: Slot,
        view_access: Slot,
        initialization: Slot,
    }

    #[repr(C)]
    struct Registers {
        values: *const Reg,
        count: usize,
    }

    #[repr(C)]
    struct InputRegisters {
        owner: Slot,
        count: usize,
    }

    #[repr(C)]
    struct Entry {
        target: Target,
        frame: u8,
        fallible: u8,
    }

    #[repr(C)]
    struct Writer {
        parameters: WriteCallback,
        result: WriteCallback,
        element_inputs: WriteCallback,
        returned: WriteCallback,
        written: WriteCallback,
        requires: WriteCallback,
        domain: WriteCallback,
        residency: WriteCallback,
        view_access: WriteCallback,
        initialization: WriteCallback,
    }

    #[repr(C)]
    struct Reader {
        parameters: ReadCallback,
        result: ReadCallback,
        element_inputs: ReadCallback,
        returned: ReadCallback,
        written: ReadCallback,
        requires: ReadCallback,
        domain: ReadCallback,
        residency: ReadCallback,
        view_access: ReadCallback,
        initialization: ReadCallback,
        reserve_inputs: unsafe extern "C" fn(Slot, usize) -> *mut Reg,
    }

    type Append = unsafe extern "C" fn(Slot, *const u8, usize);

    unsafe extern "C" fn reserve_inputs(output: Slot, count: usize) -> *mut Reg {
        let registers = unsafe { &mut *output.cast::<Vec<Reg>>() };
        registers.reserve_exact(count);
        registers.as_mut_ptr()
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_ordinary_contract"]
        fn write(output: Slot, fields: Fields, inputs: Registers, entry: Entry, host: Writer, append: Append);

        #[link_name = "bootstrap.contract_codec::contract_read_ordinary_contract"]
        fn read(
            context: Slot, input: Bytes, position: *mut usize, fields: Fields,
            registrations: &mut InputRegisters, entry: &mut Entry, host: Reader,
        ) -> ReadStatus;
    }

    impl Contract {
        pub(super) unsafe fn write_public(
            output: *mut crate::codec::Writer,
            parameters: &Vec<CallParameter>,
            result: &Option<Ty>,
            inputs: &[Reg],
            element_inputs: &BTreeMap<ResourceInput, (usize, usize)>,
            returned: &Option<Returned>,
            written: &Vec<Option<Returned>>,
            requires: &BTreeSet<(ContractKind, ContractPredicate)>,
            target: &Target,
            frame: &bool,
            fallible: &bool,
            domain: &Option<domain::Interface>,
            residency: &residency::Contract,
            view_access: &BTreeSet<view_contracts::Access>,
            initialization: &Vec<address::Initialization>,
        ) {
            unsafe {
                write(
                    output.cast(),
                    Fields {
                        parameters: contracts::address(parameters).cast_mut(),
                        result: contracts::address(result).cast_mut(),
                        element_inputs: contracts::address(element_inputs).cast_mut(),
                        returned: contracts::address(returned).cast_mut(),
                        written: contracts::address(written).cast_mut(),
                        requires: contracts::address(requires).cast_mut(),
                        domain: contracts::address(domain).cast_mut(),
                        residency: contracts::address(residency).cast_mut(),
                        view_access: contracts::address(view_access).cast_mut(),
                        initialization: contracts::address(initialization).cast_mut(),
                    },
                    Registers { values: inputs.as_ptr(), count: inputs.len() },
                    Entry { target: *target, frame: u8::from(*frame), fallible: u8::from(*fallible) },
                    Writer {
                        parameters: contracts::write_value::<Vec<CallParameter>>,
                        result: contracts::write_value::<Option<Ty>>,
                        element_inputs: contracts::write_value::<BTreeMap<ResourceInput, (usize, usize)>>,
                        returned: contracts::write_value::<Option<Returned>>,
                        written: contracts::write_value::<Vec<Option<Returned>>>,
                        requires: contracts::write_value::<BTreeSet<(ContractKind, ContractPredicate)>>,
                        domain: contracts::write_value::<Option<domain::Interface>>,
                        residency: contracts::write_value::<residency::Contract>,
                        view_access: contracts::write_value::<BTreeSet<view_contracts::Access>>,
                        initialization: contracts::write_value::<Vec<address::Initialization>>,
                    },
                    contracts::append,
                )
            }
        }
    }

    impl Native for Contract {
        fn empty() -> Self {
            Self {
                parameters: <Vec<CallParameter> as Native>::empty(),
                result: <Option<Ty> as Native>::empty(),
                inputs: <Vec<Reg> as Native>::empty(),
                element_inputs: <BTreeMap<ResourceInput, (usize, usize)> as Native>::empty(),
                returned: <Option<Returned> as Native>::empty(),
                written: <Vec<Option<Returned>> as Native>::empty(),
                requires: <BTreeSet<(ContractKind, ContractPredicate)> as Native>::empty(),
                target: <Target as Native>::empty(),
                frame: <bool as Native>::empty(),
                fallible: <bool as Native>::empty(),
                domain: <Option<domain::Interface> as Native>::empty(),
                residency: <residency::Contract as Native>::empty(),
                view_access: Some(<BTreeSet<view_contracts::Access> as Native>::empty()),
                initialization: Some(<Vec<address::Initialization> as Native>::empty()),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe { encode(self, &mut *output.cast::<crate::codec::Writer>()) }
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let mut decoded = Self::empty();
            let mut inputs = InputRegisters { owner: contracts::slot(&mut decoded.inputs), count: 0 };
            let mut entry = Entry { target: Target::Compute, frame: 0, fallible: 0 };
            let (input, position) = unsafe { contracts::input(context) };
            let status = unsafe {
                read(
                    context, input, position,
                    Fields {
                        parameters: contracts::slot(&mut decoded.parameters),
                        result: contracts::slot(&mut decoded.result),
                        element_inputs: contracts::slot(&mut decoded.element_inputs),
                        returned: contracts::slot(&mut decoded.returned),
                        written: contracts::slot(&mut decoded.written),
                        requires: contracts::slot(&mut decoded.requires),
                        domain: contracts::slot(&mut decoded.domain),
                        residency: contracts::slot(&mut decoded.residency),
                        view_access: contracts::slot(decoded.view_access.as_mut().unwrap()),
                        initialization: contracts::slot(decoded.initialization.as_mut().unwrap()),
                    },
                    &mut inputs,
                    &mut entry,
                    Reader {
                        parameters: contracts::read_value::<Vec<CallParameter>>,
                        result: contracts::read_value::<Option<Ty>>,
                        element_inputs: contracts::read_value::<BTreeMap<ResourceInput, (usize, usize)>>,
                        returned: contracts::read_value::<Option<Returned>>,
                        written: contracts::read_value::<Vec<Option<Returned>>>,
                        requires: contracts::read_value::<BTreeSet<(ContractKind, ContractPredicate)>>,
                        domain: contracts::read_value::<Option<domain::Interface>>,
                        residency: contracts::read_value::<residency::Contract>,
                        view_access: contracts::read_value::<BTreeSet<view_contracts::Access>>,
                        initialization: contracts::read_value::<Vec<address::Initialization>>,
                        reserve_inputs,
                    },
                )
            };
            if status == ReadStatus::Success {
                // The B reader fills exactly these registers before publishing the count.
                unsafe { decoded.inputs.set_len(inputs.count) };
                decoded.target = entry.target;
                decoded.frame = entry.frame != 0;
                decoded.fallible = entry.fallible != 0;
                *output = decoded;
            }
            status
        }
    }
};
