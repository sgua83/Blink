use super::*;

#[repr(u32)]
#[derive(Clone, Copy)]
enum LoopWriteKind { Move, Position, Contents, Memory, External }

impl Write {
    fn loop_kind(&self) -> LoopWriteKind {
        match self {
            Self::Move { .. } => LoopWriteKind::Move,
            Self::Position { contents: false, .. } => LoopWriteKind::Position,
            Self::Position { contents: true, .. } => LoopWriteKind::Contents,
            Self::Memory { .. } => LoopWriteKind::Memory,
            Self::External { .. } | Self::Generator(_) => LoopWriteKind::External,
        }
    }
}

#[repr(C)]
struct LoopBytes { begin: u64, end: u64 }

#[repr(C)]
struct LoopStorageSite { root: Reg, descendants: u32, declared: u32 }

#[repr(C)]
struct LoopStoragePart { present: u32, word: u32, width: u32 }

#[repr(C)]
struct LoopStorageHost {
    context: *mut std::ffi::c_void,
    site: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> LoopStorageSite,
    start_parts: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> u32,
    next_part: unsafe extern "C" fn(*mut std::ffi::c_void) -> LoopStoragePart,
}

struct LoopStorageProjection<'a, I> {
    locations: &'a [(StorageWrite, Ty, application::DataLayout)],
    parts: I,
    current: Option<I>,
}

impl<I: Iterator<Item = (Scalar, u32)> + Clone> LoopStorageProjection<'_, I> {
    unsafe extern "C" fn site(context: *mut std::ffi::c_void, index: usize) -> LoopStorageSite {
        let projection = unsafe { &*context.cast::<Self>() };
        let (location, _, layout) = &projection.locations[index];
        LoopStorageSite {
            root: location.root,
            descendants: (location.kind == StorageWriteKind::Descendants).into(),
            declared: matches!(layout, application::DataLayout::Declared).into(),
        }
    }

    unsafe extern "C" fn start_parts(context: *mut std::ffi::c_void, index: usize) -> u32 {
        let projection = unsafe { &mut *context.cast::<Self>() };
        let (_, ty, _) = &projection.locations[index];
        projection.current = Some(projection.parts.clone());
        ir::align_up(ty.size, ty.align)
    }

    unsafe extern "C" fn next_part(context: *mut std::ffi::c_void) -> LoopStoragePart {
        let projection = unsafe { &mut *context.cast::<Self>() };
        match projection.current.as_mut().and_then(Iterator::next) {
            Some((scalar, word)) => LoopStoragePart { present: 1, word, width: scalar.size() },
            None => LoopStoragePart { present: 0, word: 0, width: 0 },
        }
    }

    fn project(&mut self, output: &mut LoopStorage, constant: bool, index: u32) {
        let count = self.locations.len();
        let host = LoopStorageHost {
            context: (self as *mut Self).cast(),
            site: Self::site,
            start_parts: Self::start_parts,
            next_part: Self::next_part,
        };
        unsafe { project_loop_storage(output, host, count, constant.into(), index) };
    }
}

#[repr(u32)]
enum LoopPosition { Missing, Local, Reference, Other }

fn position(place: Option<&Place>) -> LoopPosition {
    match place {
        None => LoopPosition::Missing,
        Some(Place::Local(..)) => LoopPosition::Local,
        Some(Place::Reference { .. }) => LoopPosition::Reference,
        Some(_) => LoopPosition::Other,
    }
}

#[repr(u32)]
#[allow(dead_code)]
enum LoopProjectionAction { Done, Memory, Position }

#[repr(C)]
#[derive(Default)]
struct LoopProjectionCursor {
    next: usize,
    unknown_storage: u32,
    external: u32,
}

#[repr(C)]
struct LoopProjectionRequest { index: usize, action: LoopProjectionAction }

#[repr(C)]
struct LoopWriteInfo { kind: LoopWriteKind, address_write: u32, iterator: u32 }

#[repr(C)]
struct LoopContentsInfo { root: Reg, found: u32, owns_resources: u32 }

#[repr(C)]
struct LoopProjectionHost {
    context: *mut std::ffi::c_void,
    write: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> LoopWriteInfo,
    contents: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopContentsInfo,
}

struct LoopProjectionInput<'a, 'w> {
    builder: &'a Builder<'w>,
    writes: &'a [Write],
    root: PlaceRoot<'a>,
}

impl LoopProjectionInput<'_, '_> {
    unsafe extern "C" fn write(context: *mut std::ffi::c_void, index: usize) -> LoopWriteInfo {
        let input = unsafe { &mut *context.cast::<Self>() };
        let write = &input.writes[index];
        let (root, iterator) = match write {
            Write::Position { place, iterator, .. } => (place_root(place), iterator.is_some()),
            _ => (PlaceRoot::Other, false),
        };
        input.root = root;
        LoopWriteInfo { kind: write.loop_kind(), address_write: input.root.is_address().into(), iterator: iterator.into() }
    }

    unsafe extern "C" fn contents(context: *const std::ffi::c_void, index: usize) -> LoopContentsInfo {
        let input = unsafe { &*context.cast::<Self>() };
        let Write::Position { place, .. } = &input.writes[index] else { unreachable!() };
        match input.builder.written_application_data(place) {
            Some((data, _, ty)) => LoopContentsInfo {
                root: data.root.regs[0], found: 1, owns_resources: ty.owns_resources().into(),
            },
            None => LoopContentsInfo { root: 0, found: 0, owns_resources: 0 },
        }
    }

    fn advance(&mut self, cursor: &mut LoopProjectionCursor, storage: &mut LoopStorage) -> LoopProjectionRequest {
        let count = self.writes.len();
        let host = LoopProjectionHost {
            context: (self as *mut Self).cast(),
            write: Self::write,
            contents: Self::contents,
        };
        unsafe { advance_loop_projection(cursor, storage, count, host) }
    }
}

#[repr(C)]
#[derive(Default)]
struct LoopMemoryCursor { next: usize, origin: *const address::Origin, located: u32 }

#[repr(C)]
struct LoopMemoryOrigin { source: *const address::Origin, resource: u32, active: u32 }

#[repr(C)]
struct LoopMemoryOwner {
    slots: *const usize,
    components: *const usize,
    count: usize,
    position: LoopPosition,
    present: u32,
}

#[repr(C)]
struct LoopMemoryRequest { origin: *const address::Origin, resource: *const application::Data }

#[repr(C)]
struct LoopMemoryHost {
    context: *mut std::ffi::c_void,
    origin: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopMemoryOrigin,
    resource: unsafe extern "C" fn(*mut std::ffi::c_void, u32) -> *const application::Data,
    owner: unsafe extern "C" fn(*mut std::ffi::c_void) -> LoopMemoryOwner,
}

struct LoopMemoryInputs<'a, 'w, R, O> {
    builder: &'a Builder<'w>,
    origins: &'a [&'a address::Origin],
    positions: &'a [Position],
    resources: R,
    current_resources: Option<R>,
    owners: O,
    current_owner: Option<Place>,
    components: Vec<usize>,
}

impl<'a, R, O> LoopMemoryInputs<'a, '_, R, O>
where
    R: Iterator<Item = &'a application::Data> + Clone,
    O: Iterator<Item = Place>,
{
    unsafe extern "C" fn origin(context: *const std::ffi::c_void, index: usize) -> LoopMemoryOrigin {
        let input = unsafe { &*context.cast::<Self>() };
        let source = input.origins[index];
        let resource = matches!(source.root, address::Root::Resource { .. } | address::Root::Dataset { .. });
        LoopMemoryOrigin { source, resource: resource.into(), active: (!resource && source.resources().active()).into() }
    }

    unsafe extern "C" fn resource(context: *mut std::ffi::c_void, restart: u32) -> *const application::Data {
        let input = unsafe { &mut *context.cast::<Self>() };
        if restart != 0 {
            input.current_resources = Some(input.resources.clone());
        }
        input.current_resources.as_mut().and_then(Iterator::next).map_or(std::ptr::null(), std::ptr::from_ref)
    }

    unsafe extern "C" fn owner(context: *mut std::ffi::c_void) -> LoopMemoryOwner {
        // B consumes the slot layout and selected components before requesting another owner.
        let input = unsafe { &mut *context.cast::<Self>() };
        input.current_owner = input.owners.next();
        let Some(owner) = &input.current_owner else {
            return LoopMemoryOwner { slots: std::ptr::null(), components: std::ptr::null(), count: 0,
                position: LoopPosition::Missing, present: 0 };
        };
        let storage = owner.storage();
        input.components = input.builder.address_write_components(input.positions, owner);
        let slots = match storage {
            Place::Local(_, slots, ..) => slots.as_ptr(),
            _ => std::ptr::null(),
        };
        LoopMemoryOwner { slots, components: input.components.as_ptr(), count: input.components.len(),
            position: position(Some(storage)), present: 1 }
    }

    fn advance(&mut self, cursor: &mut LoopMemoryCursor, projection: &mut LoopProjectionCursor,
        locals: &mut LoopSlots, resolved: bool, located: bool,
    ) -> LoopMemoryRequest {
        let count = self.origins.len();
        let host = LoopMemoryHost {
            context: (self as *mut Self).cast(),
            origin: Self::origin,
            resource: Self::resource,
            owner: Self::owner,
        };
        unsafe { advance_loop_memory(cursor, projection, locals, count, host, resolved.into(), located.into()) }
    }
}

#[repr(u32)]
#[allow(dead_code)]
enum LoopElementWrite { Done, Bytes, Unknown, Contents, Position }

#[repr(C)]
#[derive(Default)]
struct LoopElementCursor {
    next: usize,
    raw: u32,
    deferred: u32,
}

#[repr(C)]
struct LoopElementInfo {
    kind: LoopWriteKind,
    address_write: u32,
    memory: *const address::MemoryEffect,
}

#[repr(C)]
struct LoopElementRequest {
    index: usize,
    action: LoopElementWrite,
    memory: *const address::MemoryEffect,
}

#[repr(C)]
struct LoopElementInput {
    context: *const std::ffi::c_void,
    write: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopElementInfo,
}

impl LoopElementCursor {
    fn advance<'a>(&mut self, writes: &'a [Write]) -> (usize, LoopElementWrite, Option<&'a address::MemoryEffect>) {
        unsafe extern "C" fn write(context: *const std::ffi::c_void, index: usize) -> LoopElementInfo {
            let writes = unsafe { &*context.cast::<&[Write]>() };
            let source = &writes[index];
            LoopElementInfo {
                kind: source.loop_kind(),
                address_write: u32::from(matches!(source, Write::Position { contents: false, place, .. }
                    if place_root(place).is_address())),
                memory: source.memory_effect().map_or(std::ptr::null(), std::ptr::from_ref),
            }
        }

        let input = LoopElementInput { context: std::ptr::from_ref(&writes).cast(), write };
        let request = unsafe { advance_loop_elements(self, writes.len(), input) };
        (request.index, request.action, unsafe { request.memory.as_ref() })
    }
}

#[repr(C)]
struct LoopIndexRange { low: u32, high: u32 }

#[repr(u32)]
enum LoopResourceBorrow { Free, Held, Check }

#[repr(u32)]
#[allow(dead_code)]
enum LoopRebind { Keep, Borrow, Forget }

#[repr(C)]
struct LoopName {
    bytes: *const u8,
    length: usize,
}

impl From<&str> for LoopName {
    fn from(name: &str) -> Self {
        Self { bytes: name.as_ptr(), length: name.len() }
    }
}

#[repr(C)]
struct LoopRebindInput {
    context: *const std::ffi::c_void,
    target: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopName,
}

impl LoopRebindInput {
    fn select(writes: &[Write], name: &str, borrowed: LoopResourceBorrow) -> LoopRebind {
        unsafe extern "C" fn target(context: *const std::ffi::c_void, index: usize) -> LoopName {
            let writes = unsafe { &*context.cast::<&[Write]>() };
            if let Write::Position { contents: false, place, .. } = &writes[index]
                && let ExprKind::Name(name) = place.kind()
            {
                return name.into();
            }
            LoopName { bytes: std::ptr::null(), length: 0 }
        }

        let input = LoopRebindInput { context: std::ptr::from_ref(&writes).cast(), target };
        unsafe { select_loop_rebind(borrowed, name.into(), writes.len(), input) }
    }
}

#[repr(u32)]
#[allow(dead_code)]
enum LoopComponentWrite { Done, All, Memory, OutsideElement, Contents, Position, Inspect }

#[repr(C)]
#[derive(Default)]
struct LoopComponentCursor {
    next: usize,
    phase: u32,
}

#[repr(C)]
struct LoopComponentOwner {
    conditional: u32,
    owned: u32,
    unsigned_scalar: u32,
    position: LoopPosition,
    cursor: u32,
}

#[repr(C)]
struct LoopComponentRequest { index: usize, action: LoopComponentWrite }

#[repr(C)]
struct LoopComponentInput {
    context: *const std::ffi::c_void,
    kind: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopWriteKind,
}

unsafe extern "C" fn loop_component_kind(context: *const std::ffi::c_void, index: usize) -> LoopWriteKind {
    let writes = unsafe { &*context.cast::<&[Write]>() };
    writes[index].loop_kind()
}

fn record_components(
    modified: &mut BTreeMap<String, BTreeSet<usize>>,
    name: &str,
    mut components: impl Iterator<Item = usize>,
) {
    if let Some(first) = components.next() {
        let selected = modified.entry(name.to_owned()).or_default();
        selected.insert(first);
        selected.extend(components);
    }
}

#[repr(C)]
struct LoopProofHost {
    context: *mut std::ffi::c_void,
    deferred: unsafe extern "C" fn(*mut std::ffi::c_void),
    external: unsafe extern "C" fn(*mut std::ffi::c_void),
    forget: unsafe extern "C" fn(*mut std::ffi::c_void, u32),
}

#[repr(C)]
struct LoopProofWords {
    context: *const Ty,
    count: usize,
    word: unsafe extern "C" fn(*const Ty, usize) -> u32,
}

impl LoopProofWords {
    fn new(ty: &Ty) -> Self {
        unsafe extern "C" fn word(ty: *const Ty, component: usize) -> u32 {
            let ty = unsafe { &*ty };
            ty.components[component].1
        }
        Self { context: ty, count: ty.components.len(), word }
    }
}

#[repr(C)]
struct LoopProofMetadata {
    context: *const std::ffi::c_void,
    count: usize,
    range: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopBytes,
}

impl LoopProofMetadata {
    fn new(ranges: &&[std::ops::Range<u32>]) -> Self {
        unsafe extern "C" fn range(context: *const std::ffi::c_void, index: usize) -> LoopBytes {
            let ranges = unsafe { &*context.cast::<&[std::ops::Range<u32>]>() };
            LoopBytes { begin: ranges[index].start.into(), end: ranges[index].end.into() }
        }
        Self { context: std::ptr::from_ref(ranges).cast(), count: ranges.len(), range }
    }
}

#[repr(C)]
struct LoopProofField { word: u32, present: u32 }

#[repr(C)]
struct LoopProofFields {
    context: *const std::ffi::c_void,
    count: usize,
    field: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopProofField,
}

impl LoopProofFields {
    fn new(fields: &&[(u32, &Ty)]) -> Self {
        unsafe extern "C" fn field(context: *const std::ffi::c_void, index: usize) -> LoopProofField {
            let fields = unsafe { &*context.cast::<&[(u32, &Ty)]>() };
            let (word, field) = fields[index];
            LoopProofField { word, present: field.is_address().into() }
        }
        Self { context: std::ptr::from_ref(fields).cast(), count: fields.len(), field }
    }
}

#[repr(C)]
struct LoopProofOutput {
    context: *mut std::ffi::c_void,
    apply: unsafe extern "C" fn(*mut std::ffi::c_void, usize),
}

fn project_loop_proof<F: FnMut(usize)>(mut apply: F, project: impl FnOnce(LoopProofOutput)) {
    unsafe extern "C" fn write<F: FnMut(usize)>(context: *mut std::ffi::c_void, component: usize) {
        unsafe { (&mut *context.cast::<F>())(component) };
    }
    project(LoopProofOutput { context: std::ptr::from_mut(&mut apply).cast(), apply: write::<F> });
}

struct LoopProofApply<'a> {
    name: &'a str,
    binding: &'a mut Binding,
    entry: Option<&'a Binding>,
    scope: usize,
    inputs: &'a mut Vec<view::InputSlot>,
    borrowed: Option<ValueIdentity>,
    parts: &'a [usize],
    locals: &'a LoopSlots,
}

impl LoopProofApply<'_> {
    unsafe extern "C" fn deferred(context: *mut std::ffi::c_void) {
        let host = unsafe { &mut *context.cast::<Self>() };
        let Some(entry) = host.entry else { return; };
        view::for_each_data_path(entry, |path, data, _| {
            let Some(value) = data.elements.known().and_then(returns::Returned::view_value) else { return; };
            let Some(target) = view::data_at_mut(host.binding, path).and_then(|data| data.elements.known_mut())
                .and_then(returns::Returned::view_value_mut) else { return; };
            let metadata = address::resource_metadata(&value.ty, view::resource_paths(&value.ty).into_iter()
                .filter(|fields| application::model_data(data.elements.known(), fields).is_some()).collect());
            let ranges = metadata.as_slice();
            project_loop_proof(|component| {
                let scalar = value.ty.components[component].0;
                target.proof.forget_value(&[component], target.ty.components.len());
                let id = flow::LoopContext::write_value_input(host.inputs, host.scope, host.name,
                    Some(path.to_vec()), component, scalar);
                target.proof = std::mem::take(&mut target.proof).with_component_identity(component, id);
            }, |output| unsafe {
                loop_deferred_components(LoopProofWords::new(&value.ty), LoopProofMetadata::new(&ranges), output);
            });
            target.constant = None;
            target.uniform = false;
        });
    }

    unsafe extern "C" fn external(context: *mut std::ffi::c_void) {
        let host = unsafe { &mut *context.cast::<Self>() };
        let Some((proof, _, storage)) = host.binding.proof_storage() else { return; };
        let ty = storage.ty();
        let fields = ty.borrow_fields();
        let fields = fields.as_slice();
        project_loop_proof(|component| proof.mark_external_borrow(component), |output| unsafe {
            loop_external_components(host.parts.as_ptr(), host.parts.len(), LoopProofWords::new(ty),
                LoopProofFields::new(&fields), output);
        });
    }

    unsafe extern "C" fn forget(context: *mut std::ffi::c_void, loop_inputs: u32) {
        let host = unsafe { &mut *context.cast::<Self>() };
        match host.binding {
            Binding::Owned(owner) => {
                let ty = owner.place.ty();
                owner.uniform = false;
                owner.proof.forget_value(host.parts, ty.components.len());
                if loop_inputs != 0 && let Place::Local(_, slots, ..) = owner.place.storage() {
                    project_loop_proof(|component| {
                        let scalar = ty.components[component].0;
                        let id = flow::LoopContext::write_value_input(host.inputs, host.scope, host.name,
                            None, component, scalar);
                        owner.proof = std::mem::take(&mut owner.proof).with_component_identity(component, id);
                    }, |output| unsafe {
                        loop_local_inputs(host.parts.as_ptr(), host.parts.len(), slots.as_ptr(), host.locals, output);
                    });
                }
            }
            Binding::OwnedValue(owner) => owner.invalidate_components(host.parts, host.borrowed),
            _ => {}
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::advance_loop_projection"]
    fn advance_loop_projection(cursor: &mut LoopProjectionCursor, storage: &mut LoopStorage,
        count: usize, host: LoopProjectionHost) -> LoopProjectionRequest;
    #[link_name = "bootstrap.source_writes::project_loop_storage"]
    fn project_loop_storage(output: &mut LoopStorage, host: LoopStorageHost, count: usize, constant_index: u32, index: u32);
    #[link_name = "bootstrap.source_writes::loop_field_rows"]
    fn loop_field_rows(indices: *const usize, count: usize, output: LoopRowsOutput);
    #[link_name = "bootstrap.source_writes::loop_array_rows"]
    fn loop_array_rows(length: u32, width: usize, exact: u32, index: u32, output: LoopRowsOutput);
    #[link_name = "bootstrap.source_writes::loop_layout_rows"]
    fn loop_layout_rows(layout: LoopLayoutInput, offset: u32, output: LoopRowsOutput);
    #[link_name = "bootstrap.source_writes::loop_layout_covers"]
    fn loop_layout_covers(layout: LoopLayoutInput, offset: u32, rows: LoopRowsInput) -> u32;
    #[link_name = "bootstrap.source_writes::advance_loop_memory"]
    fn advance_loop_memory(cursor: &mut LoopMemoryCursor, projection: &mut LoopProjectionCursor,
        locals: &mut LoopSlots, origins: usize, host: LoopMemoryHost, resolved: u32, located: u32) -> LoopMemoryRequest;
    #[link_name = "bootstrap.source_writes::record_loop_resource"]
    fn record_loop_resource(cursor: &mut LoopProjectionCursor, located: u32);
    #[link_name = "bootstrap.source_writes::record_loop_position"]
    fn record_loop_position(cursor: &mut LoopProjectionCursor, position: LoopPosition, written: u32, has_binding: u32, direct: u32);
    #[link_name = "bootstrap.source_writes::advance_loop_elements"]
    fn advance_loop_elements(cursor: &mut LoopElementCursor, count: usize, input: LoopElementInput) -> LoopElementRequest;
    #[link_name = "bootstrap.source_writes::loop_index_range"]
    fn loop_index_range(constant: u32, index: u32) -> LoopIndexRange;
    #[link_name = "bootstrap.source_writes::select_loop_rebind"]
    fn select_loop_rebind(borrowed: LoopResourceBorrow, name: LoopName, count: usize, input: LoopRebindInput) -> LoopRebind;
    #[link_name = "bootstrap.source_writes::advance_loop_components"]
    fn advance_loop_components(cursor: &mut LoopComponentCursor, owner: &LoopComponentOwner,
        count: usize, writes: LoopComponentInput, same_element: u32) -> LoopComponentRequest;
    #[link_name = "bootstrap.source_writes::apply_loop_proof"]
    fn apply_loop_proof(raw: u32, deferred: u32, scoped: u32, entry: u32, count: usize, host: LoopProofHost);
    #[link_name = "bootstrap.source_writes::loop_deferred_components"]
    fn loop_deferred_components(layout: LoopProofWords, metadata: LoopProofMetadata, output: LoopProofOutput);
    #[link_name = "bootstrap.source_writes::loop_external_components"]
    fn loop_external_components(selected: *const usize, count: usize, layout: LoopProofWords,
        fields: LoopProofFields, output: LoopProofOutput);
    #[link_name = "bootstrap.source_writes::loop_local_inputs"]
    fn loop_local_inputs(selected: *const usize, count: usize, slots: *const usize, locals: &LoopSlots,
        output: LoopProofOutput);
}

impl Builder<'_> {
    async fn append_loop_storage(
        &self,
        effect: &mut LoopWrites,
        input: &application::Data,
        resource: &view::Borrow,
        index: Option<bounds::Operand>,
        parts: impl Iterator<Item = (Scalar, u32)> + Clone,
    ) -> Result<bool> {
        let Some(locations) = (unsafe { self.world.call(self.application_resource_storage(input, resource)).await })? else {
            return Ok(false);
        };
        let (constant, index) = match index {
            Some(bounds::Operand::Constant(Scalar::U32, value)) => (true, value as u32),
            _ => (false, 0),
        };
        LoopStorageProjection {
            locations: &locations,
            parts,
            current: None,
        }.project(&mut effect.storage, constant, index);
        Ok(true)
    }

    async fn project_loop_memory(&self, effect: &mut LoopWrites, projection: &mut LoopProjectionCursor,
        borrow: &view::Borrow,
    ) -> Result<()> {
        let mut positions = Vec::new();
        let mut origins = Vec::new();
        let resolved = Self::visit_address_writes(borrow, |origin, when| {
            if origin.writable {
                positions.extend(origin.memory_regions(&when)?.into_iter().map(|region| region.position));
                origins.push(origin.as_ref());
            }
            Some(())
        }).is_some();

        let mut cursor = LoopMemoryCursor::default();
        let mut input = LoopMemoryInputs {
            builder: self,
            origins: &origins,
            positions: &positions,
            resources: self.env.values().flat_map(Binding::application_resources),
            current_resources: None,
            owners: self.env.values().filter_map(Binding::stored_place),
            current_owner: None,
            components: Vec::new(),
        };
        let mut located = false;
        loop {
            let request = input.advance(&mut cursor, projection, &mut effect.locals, resolved, located);
            let Some(resource) = (unsafe { request.resource.as_ref() }) else { return Ok(()); };
            let origin = unsafe { &*request.origin };
            let (address::Root::Resource { borrow, index } | address::Root::Dataset { borrow, index }) = &origin.root
                else { unreachable!() };
            let parts = origin.layout.parts.iter().zip(origin.words.iter()).map(|((scalar, _), word)| (*scalar, *word));
            located = self.append_loop_storage(effect, resource, borrow, *index, parts).await?;
        }
    }

    async fn project_loop_position(
        &self, effect: &mut LoopWrites, cursor: &mut LoopProjectionCursor, place: &Expr,
        name: Option<&str>, writes: &[Write],
    ) -> Result<()> {
        if let Some((projection, input, _)) = unsafe { self.world.call(self.loop_write_projection(place,
            &async |index, _| self.loop_index_operand(index, writes).map(|index| (index, None)))).await }?
        {
            let parts = projection.value.1.iter().flatten().map(|component| projection.base.components[*component]);
            let located = self.append_loop_storage(effect, input, &projection.resource, projection.index, parts).await?;
            unsafe { record_loop_resource(cursor, located.into()) };
            return Ok(());
        }
        let binding = name.and_then(|name| self.env.get(name));
        let stored = binding.and_then(Binding::stored_place);
        let owner = match binding {
            Some(Binding::ApplicationData(data)) => data.place.as_ref(),
            _ => stored.as_ref(),
        };
        let mut projected = false;
        if let (Some(name), Some(owner @ Place::Local(_, slots, ..))) = (name, owner)
            && let Some((_, components)) = unsafe { self.world.call(self.written_projection(place, name, owner, None, writes)).await }?
        {
            effect.locals.extend(components.into_iter().flatten().map(|component| slots[component]));
            projected = true;
        }
        let storage = if matches!(stored, Some(Place::Reference { .. })) { stored.as_ref() } else { owner };
        unsafe { record_loop_position(cursor, position(storage), projected.into(), binding.is_some().into(),
            matches!(place.kind(), ExprKind::Name(_)).into()) };
        Ok(())
    }

    pub(super) async fn project_loop_writes(&self, writes: &[Write]) -> Result<LoopWrites> {
        let mut effect = LoopWrites::default();
        let mut cursor = LoopProjectionCursor::default();
        let mut input = LoopProjectionInput { builder: self, writes, root: PlaceRoot::Other };
        loop {
            let next = input.advance(&mut cursor, &mut effect.storage);
            match (next.action, writes.get(next.index)) {
                (LoopProjectionAction::Done, _) => {
                    effect.unknown_storage = cursor.unknown_storage != 0;
                    effect.external = cursor.external != 0;
                    return Ok(effect);
                }
                (LoopProjectionAction::Memory, Some(Write::Memory { borrow, .. })) => {
                    self.project_loop_memory(&mut effect, &mut cursor, borrow).await?;
                }
                (LoopProjectionAction::Position, Some(Write::Position { place, .. })) => {
                    self.project_loop_position(&mut effect, &mut cursor, place, input.root.name(), writes).await?;
                }
                _ => unreachable!(),
            }
        }
    }

    pub(super) async fn invalidate_writes(
        &mut self,
        writes: &[Write],
        borrowed_data: Option<ValueIdentity>,
        effect: &LoopWrites,
        condition: Option<&Expr>,
        cursor: Option<&str>,
    ) -> Result<()> {
        let mut elements = LoopElementCursor::default();
        loop {
            let (index, action, memory) = elements.advance(writes);
            if let LoopElementWrite::Done = action { break; }
            self.invalidate_loop_element(&writes[index], writes, action, memory).await?;
        }
        self.invalidate_loop_rebindings(writes, borrowed_data).await?;
        let modified = self.loop_modified_components(writes, condition.is_some(), cursor).await?;
        self.invalidate_loop_proofs(&elements, borrowed_data, effect, &modified);
        Ok(())
    }

    async fn invalidate_loop_element(&mut self, write: &Write, writes: &[Write], action: LoopElementWrite,
        memory: Option<&address::MemoryEffect>) -> Result<()> {
        let changed = match (action, write, memory) {
            (LoopElementWrite::Bytes, Write::Memory { borrow, .. }, Some(memory)) => {
                return unsafe { self.world.call(self.update_address_elements(borrow, memory)).await };
            }
            (LoopElementWrite::Unknown, _, _) => {
                // The update walks the original mutable env. Only its resource
                // operands and field words survive the shared env borrow.
                let contents = self.env.values().flat_map(Binding::application_resources)
                    .map(|data| (data.root.identity(), view::resource_borrow(data),
                        data.ty.components.iter().map(|(_, word)| *word).collect::<Vec<_>>()))
                    .collect::<Vec<_>>();
                for (source, resource, words) in contents {
                    unsafe { self.world.call(self.update_application_elements(
                        &[source], &resource, &words, application::ElementUpdate::Unknown)).await }?;
                }
                return Ok(());
            }
            (LoopElementWrite::Contents, Write::Position { place, when, .. }, _) => {
                self.written_application_data(place).map(|(data, offset, ty)| (
                    Some(data.root.identity()), view::resource_borrow(data),
                    ty.components.iter().map(|(_, word)| offset + word).collect::<Vec<_>>(), None, when.as_ref(),
                ))
            }
            (LoopElementWrite::Position, Write::Position { place, when, .. }, _) => {
                unsafe { self.world.call(self.loop_write_projection(place,
                    &async |index, _| self.loop_index_operand(index, writes).map(|index| (index, None)))).await }?
                    .map(|(projection, _, _)| (
                        projection.data.map(|data| data.root.identity()), projection.resource,
                        projection.value.1.into_iter().flatten().map(|i| projection.base.components[i].1).collect(),
                        projection.index.map(element_index_range), when.as_ref(),
                    ))
            }
            _ => None,
        };
        if let Some((source, resource, words, index, when)) = changed {
            unsafe { self.world.call(self.update_application_elements(source.as_slice(), &resource, &words,
                application::ElementUpdate::Element { proof: &bounds::Proof::default(), index, when })).await }?;
        }
        Ok(())
    }

    async fn invalidate_loop_rebindings(&mut self, writes: &[Write], borrowed_data: Option<ValueIdentity>) -> Result<()> {
        let mut resources = Vec::new();
        for (name, binding) in &self.env {
            let Binding::ApplicationData(data) = binding else { continue; };
            let held = borrowed_data == Some(data.root.identity());
            let identity = data.root.proof.known_identity(0);
            let borrowed = if held {
                LoopResourceBorrow::Held
            } else if identity.is_some() {
                LoopResourceBorrow::Check
            } else {
                LoopResourceBorrow::Free
            };
            let mut action = LoopRebindInput::select(writes, name, borrowed);
            if let (LoopRebind::Borrow, Some(identity)) = (&action, identity) {
                let borrowed = if unsafe { self.world.call(self.application_borrowed(identity)).await }? {
                    LoopResourceBorrow::Held
                } else {
                    LoopResourceBorrow::Free
                };
                action = LoopRebindInput::select(writes, name, borrowed);
            }
            if let LoopRebind::Forget = action {
                resources.push(name.clone());
            }
        }
        for name in resources {
            if let Some(Binding::ApplicationData(data)) = self.env.get_mut(&name) {
                data.root.proof.forget_value(&[0], data.root.ty.components.len());
                data.length.proof = data.count.map(|count| bounds::Proof::unsigned(count, count)).unwrap_or_default();
                data.length.constant = None;
                data.length.uniform = false;
            }
        }
        Ok(())
    }

    async fn loop_modified_components(
        &self,
        writes: &[Write],
        conditional: bool,
        cursor: Option<&str>,
    ) -> Result<BTreeMap<String, BTreeSet<usize>>> {
        let mut modified = BTreeMap::new();
        for (name, binding) in &self.env {
            let Some(owner) = binding.stored_place() else { continue; };
            if owner.immutable_local() {
                continue;
            }
            let storage = owner.storage();
            let input = LoopComponentOwner {
                conditional: conditional.into(),
                owned: matches!(binding, Binding::Owned(_)).into(),
                unsigned_scalar: (owner.ty() == &Ty::scalar(Scalar::U32)).into(),
                position: position(Some(storage)),
                cursor: (cursor == Some(name.as_str()) && matches!(storage, Place::ApplicationElement { .. })).into(),
            };
            let mut scan = LoopComponentCursor::default();
            let mut same_element = 0;
            loop {
                let request = unsafe {
                    advance_loop_components(&mut scan, &input, writes.len(), LoopComponentInput {
                        context: std::ptr::from_ref(&writes).cast(),
                        kind: loop_component_kind,
                    }, same_element)
                };
                match request.action {
                    LoopComponentWrite::Done => break,
                    LoopComponentWrite::Inspect => {
                        same_element = u32::from(if let Place::ApplicationElement { identity, index_value, element_layout, .. } = storage
                            && let Write::Position { place, .. } = &writes[request.index]
                            && let Some((written, _, _)) = unsafe { self.world.call(self.loop_write_projection(place,
                                &async |index, _| self.loop_index_operand(index, writes).map(|index| (index, None)))).await }?
                        {
                            written.data.is_some_and(|data| data.root.identity() == *identity)
                                && address::Layout::of(&written.base) == *element_layout
                                && written.index.is_some_and(|index| bounds::Condition::index_equal(index, *index_value)
                                    .truth_in(&self.path) == Some(true))
                        } else {
                            false
                        });
                    }
                    LoopComponentWrite::All => record_components(&mut modified, name, 0..owner.ty().components.len()),
                    LoopComponentWrite::Memory | LoopComponentWrite::OutsideElement => {
                        let write = &writes[request.index];
                        let outside = matches!(request.action, LoopComponentWrite::OutsideElement);
                        let components = self.memory_effect_components(write.memory_effect(), &owner, outside);
                        record_components(&mut modified, name, components.into_iter());
                    }
                    LoopComponentWrite::Contents => {
                        if let Write::Position { place, .. } = &writes[request.index]
                            && let Some((_, components)) = self.application_write_projection(place, &owner)
                        {
                            record_components(&mut modified, name, components.into_iter().flatten());
                        }
                    }
                    LoopComponentWrite::Position => {
                        if let Write::Position { place, iterator, .. } = &writes[request.index] {
                            let iterator = iterator.as_ref().map(|(name, index)| (name.as_str(), index));
                            if let Some((_, components)) = unsafe { self.world.call(
                                self.written_projection(place, name, &owner, iterator, writes),
                            ).await }? {
                                record_components(&mut modified, name, components.into_iter().flatten());
                            }
                        }
                    }
                }
            }
        }
        Ok(modified)
    }

    fn invalidate_loop_proofs(
        &mut self,
        memory: &LoopElementCursor,
        borrowed_data: Option<ValueIdentity>,
        effect: &LoopWrites,
        modified: &BTreeMap<String, BTreeSet<usize>>,
    ) {
        let context = self.loop_contexts.last_mut().unwrap();
        let scoped = u32::from(context.view_scope.is_some());
        let scope = context.view_scope.unwrap_or_default();
        for (name, binding) in &mut self.env {
            let entry = context.entry.env.get(name);
            let parts = modified.get(name).map(|parts| parts.iter().copied().collect::<Vec<_>>()).unwrap_or_default();
            let mut apply = LoopProofApply {
                name, binding, entry, scope, inputs: &mut context.view_inputs,
                borrowed: borrowed_data, parts: &parts, locals: &effect.locals,
            };
            let host = LoopProofHost {
                context: std::ptr::from_mut(&mut apply).cast(),
                deferred: LoopProofApply::deferred,
                external: LoopProofApply::external,
                forget: LoopProofApply::forget,
            };
            unsafe { apply_loop_proof(memory.raw, memory.deferred, scoped, entry.is_some().into(), parts.len(), host) };
        }
    }
}

fn element_index_range(index: bounds::Operand) -> (bounds::Operand, (u32, u32)) {
    let constant = match index {
        bounds::Operand::Constant(_, value) => Some(value as u32),
        _ => None,
    };
    let range = unsafe { loop_index_range(constant.is_some().into(), constant.unwrap_or_default()) };
    (index, (range.low, range.high))
}

#[repr(C)]
struct LoopRowsOutput {
    context: *mut std::ffi::c_void,
    append: unsafe extern "C" fn(*mut std::ffi::c_void, usize, usize),
}

#[repr(C)]
struct LoopLayoutPart { scalar: u32, word: u32 }

#[repr(C)]
struct LoopLayoutInput {
    context: *const std::ffi::c_void,
    count: usize,
    part: unsafe extern "C" fn(*const std::ffi::c_void, u32, usize) -> LoopLayoutPart,
}

#[repr(C)]
struct LoopRowInput { values: *const usize, count: usize }

#[repr(C)]
struct LoopRowsInput {
    context: *const std::ffi::c_void,
    count: usize,
    read: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopRowInput,
}

struct RowProjection<'a> {
    source: &'a [Vec<usize>],
    target: &'a mut [Vec<usize>],
}

unsafe extern "C" fn append_row(context: *mut std::ffi::c_void, row: usize, selected: usize) {
    let projection = unsafe { &mut *context.cast::<RowProjection<'_>>() };
    projection.target[row].extend_from_slice(&projection.source[selected]);
}

unsafe extern "C" fn push_part(context: *mut std::ffi::c_void, row: usize, selected: usize) {
    let target = unsafe { &mut *context.cast::<Vec<Vec<usize>>>() };
    target[row].push(selected);
}

type LayoutParts<'a> = [&'a [(Scalar, u32)]; 2];

unsafe extern "C" fn read_part(context: *const std::ffi::c_void, side: u32, index: usize) -> LoopLayoutPart {
    let layouts = unsafe { &*context.cast::<LayoutParts<'_>>() };
    let (scalar, word) = layouts[side as usize][index];
    LoopLayoutPart { scalar: scalar as u32, word }
}

unsafe extern "C" fn read_row(context: *const std::ffi::c_void, index: usize) -> LoopRowInput {
    let rows = unsafe { &*context.cast::<&[Vec<usize>]>() };
    let row = &rows[index];
    LoopRowInput { values: row.as_ptr(), count: row.len() }
}

fn project_rows(source: &[Vec<usize>], count: usize, emit: impl FnOnce(LoopRowsOutput)) -> Vec<Vec<usize>> {
    let mut target = vec![Vec::new(); count];
    let mut projection = RowProjection { source, target: &mut target };
    emit(LoopRowsOutput {
        context: std::ptr::from_mut(&mut projection).cast(),
        append: append_row,
    });
    target
}

pub(super) fn field_rows(source: &[Vec<usize>], selected: &[usize]) -> Vec<Vec<usize>> {
    project_rows(source, selected.len(), |output| unsafe {
        loop_field_rows(selected.as_ptr(), selected.len(), output)
    })
}

pub(super) fn array_rows(source: &[Vec<usize>], length: u32, width: usize, index: Option<u32>) -> Vec<Vec<usize>> {
    project_rows(source, width, |output| unsafe {
        loop_array_rows(length, width, index.is_some().into(), index.unwrap_or_default(), output)
    })
}

pub(super) fn layout_rows(source: &Ty, target: &Ty, offset: u32) -> Vec<Vec<usize>> {
    let layouts: LayoutParts<'_> = [&source.components, &target.components];
    let layout = LoopLayoutInput {
        context: std::ptr::from_ref(&layouts).cast(),
        count: target.components.len(),
        part: read_part,
    };
    let mut rows = vec![Vec::new(); layout.count];
    let output = LoopRowsOutput { context: std::ptr::from_mut(&mut rows).cast(), append: push_part };
    unsafe { loop_layout_rows(layout, offset, output) };
    rows
}

pub(super) fn layout_covers(source: &Ty, target: &Ty, offset: u32, rows: &[Vec<usize>]) -> bool {
    let layouts: LayoutParts<'_> = [&source.components, &target.components];
    let layout = LoopLayoutInput {
        context: std::ptr::from_ref(&layouts).cast(),
        count: target.components.len(),
        part: read_part,
    };
    let input = LoopRowsInput { context: std::ptr::from_ref(&rows).cast(), count: rows.len(), read: read_row };
    unsafe { loop_layout_covers(layout, offset, input) != 0 }
}
