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
struct LoopStorageSite { root: Reg, descendants: u32, declared: u32, stride: u32 }

#[repr(C)]
struct LoopStoragePart { word: u32, width: u32 }

unsafe extern "C" fn loop_storage_site(locations: *const std::ffi::c_void, index: usize) -> LoopStorageSite {
    let (location, ty, layout) = unsafe { &*locations.cast::<(StorageWrite, Ty, application::DataLayout)>().add(index) };
    LoopStorageSite {
        root: location.root,
        descendants: (location.kind == StorageWriteKind::Descendants).into(),
        declared: matches!(layout, application::DataLayout::Declared).into(),
        stride: ir::align_up(ty.size, ty.align),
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
        unsafe { advance_loop_projection(cursor, storage, count, (self as *mut Self).cast(), Self::write, Self::contents) }
    }
}

#[repr(C)]
#[derive(Default)]
struct LoopMemoryCursor { next: usize, origin: *const std::ffi::c_void, located: u32 }

#[repr(C)]
struct LoopMemoryOrigin { source: *const std::ffi::c_void, resource: u32, active: u32 }

#[repr(C)]
struct LoopMemoryOwner {
    slots: *const usize,
    components: *const usize,
    count: usize,
    position: LoopPosition,
    present: u32,
}

#[repr(C)]
struct LoopMemoryRequest { origin: *const std::ffi::c_void, resource: *const std::ffi::c_void }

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
        LoopMemoryOrigin { source: std::ptr::from_ref(source).cast(), resource: resource.into(), active: (!resource && source.resources().active()).into() }
    }

    unsafe extern "C" fn resource(context: *mut std::ffi::c_void, restart: u32) -> *const std::ffi::c_void {
        let input = unsafe { &mut *context.cast::<Self>() };
        if restart != 0 {
            input.current_resources = Some(input.resources.clone());
        }
        input.current_resources.as_mut().and_then(Iterator::next).map_or(std::ptr::null(), |data| std::ptr::from_ref(data).cast())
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
        unsafe {
            advance_loop_memory(cursor, projection, locals, count, (self as *mut Self).cast(),
                Self::origin, Self::resource, Self::owner, resolved.into(), located.into())
        }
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
struct LoopWriteEntry {
    kind: LoopWriteKind,
    address_write: u32,
    memory: *const std::ffi::c_void,
    target: Bytes,
}

#[repr(C)]
struct LoopElementRequest {
    index: usize,
    action: LoopElementWrite,
    memory: *const std::ffi::c_void,
}

#[repr(u32)]
enum LoopResourceBorrow { Free, Held, Check }

#[repr(u32)]
#[allow(dead_code)]
enum LoopRebind { Keep, Borrow, Forget }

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
struct LoopProofField { word: u32, present: u32 }

#[repr(C)]
struct LoopProofPlan { deferred: u32, external: u32, forget: u32, loop_inputs: u32 }

#[repr(C)]
#[derive(Clone, Copy)]
struct LoopRowPair { row: usize, selected: usize }

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes_loop::impl_advance_loop_projection"]
    fn advance_loop_projection(cursor: &mut LoopProjectionCursor, storage: &mut LoopStorage, count: usize,
        context: *mut std::ffi::c_void,
        write: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> LoopWriteInfo,
        contents: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopContentsInfo) -> LoopProjectionRequest;
    #[link_name = "bootstrap.source_writes_loop::impl_project_loop_storage"]
    fn project_loop_storage(output: &mut LoopStorage, locations: *const std::ffi::c_void, count: usize,
        site: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopStorageSite,
        parts: *const LoopStoragePart, part_count: usize, constant_index: u32, index: u32);
    #[link_name = "bootstrap.source_writes_loop::impl_loop_field_rows"]
    fn loop_field_rows(indices: *const usize, count: usize) -> LoopStorage<LoopRowPair>;
    #[link_name = "bootstrap.source_writes_loop::impl_loop_array_rows"]
    fn loop_array_rows(length: u32, width: usize, exact: u32, index: u32) -> LoopStorage<LoopRowPair>;
    #[link_name = "bootstrap.source_writes_loop::loop_layout_rows"]
    fn loop_layout_rows(source: *const std::ffi::c_void, target: *const std::ffi::c_void, count: usize,
        stride: usize, scalar_offset: usize, word_offset: usize, offset: u32) -> LoopStorage<usize>;
    #[link_name = "bootstrap.source_writes_loop::loop_layout_covers"]
    fn loop_layout_covers(source: *const std::ffi::c_void, target: *const std::ffi::c_void, count: usize,
        stride: usize, scalar_offset: usize, word_offset: usize, offset: u32,
        rows: *const std::ffi::c_void, row_count: usize,
        read: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopRowInput) -> u32;
    #[link_name = "bootstrap.source_writes_loop::impl_advance_loop_memory"]
    fn advance_loop_memory(cursor: &mut LoopMemoryCursor, projection: &mut LoopProjectionCursor,
        locals: &mut LoopSlots, origins: usize, context: *mut std::ffi::c_void,
        origin: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LoopMemoryOrigin,
        resource: unsafe extern "C" fn(*mut std::ffi::c_void, u32) -> *const std::ffi::c_void,
        owner: unsafe extern "C" fn(*mut std::ffi::c_void) -> LoopMemoryOwner,
        resolved: u32, located: u32) -> LoopMemoryRequest;
    #[link_name = "bootstrap.source_writes_loop::impl_record_loop_resource"]
    fn record_loop_resource(cursor: &mut LoopProjectionCursor, located: u32);
    #[link_name = "bootstrap.source_writes_loop::impl_record_loop_position"]
    fn record_loop_position(cursor: &mut LoopProjectionCursor, position: LoopPosition, written: u32, has_binding: u32, direct: u32);
    #[link_name = "bootstrap.source_writes_loop::impl_advance_loop_elements"]
    fn advance_loop_elements(cursor: &mut LoopElementCursor, writes: *const LoopWriteEntry, count: usize) -> LoopElementRequest;
    #[link_name = "bootstrap.source_writes_loop::impl_write_index_range"]
    fn write_index_range(constant: u32, index: u32) -> address::WriteIndexRange;
    #[link_name = "bootstrap.source_writes_loop::impl_select_loop_rebind"]
    fn select_loop_rebind(borrowed: LoopResourceBorrow, name: Bytes, writes: *const LoopWriteEntry, count: usize) -> LoopRebind;
    #[link_name = "bootstrap.source_writes_loop::impl_advance_loop_components"]
    fn advance_loop_components(cursor: &mut LoopComponentCursor, owner: &LoopComponentOwner,
        writes: *const LoopWriteEntry, count: usize, same_element: u32) -> LoopComponentRequest;
    #[link_name = "bootstrap.source_writes_loop::impl_loop_proof_plan"]
    fn loop_proof_plan(raw: u32, deferred: u32, scoped: u32, entry: u32, count: usize) -> LoopProofPlan;
    #[link_name = "bootstrap.source_writes_loop::loop_deferred_components"]
    fn loop_deferred_components(components: *const std::ffi::c_void, word_count: usize, stride: usize, word_offset: usize,
        ranges: *const LoopBytes, range_count: usize) -> LoopStorage<usize>;
    #[link_name = "bootstrap.source_writes_loop::loop_external_components"]
    fn loop_external_components(selected: *const usize, count: usize, components: *const std::ffi::c_void,
        stride: usize, word_offset: usize, fields: *const LoopProofField, field_count: usize) -> LoopStorage<usize>;
    #[link_name = "bootstrap.source_writes_loop::impl_loop_local_inputs"]
    fn loop_local_inputs(selected: *const usize, count: usize, slots: *const usize, locals: &LoopSlots) -> LoopStorage<usize>;
}

impl Builder<'_> {
    async fn append_loop_storage(
        &self,
        effect: &mut LoopWrites,
        input: &application::Data,
        resource: &view::Borrow,
        index: Option<bounds::Operand>,
        parts: impl Iterator<Item = (Scalar, u32)>,
    ) -> Result<bool> {
        let Some(locations) = (unsafe { self.world.call(self.application_resource_storage(input, resource)).await })? else {
            return Ok(false);
        };
        let (constant, index) = match index {
            Some(bounds::Operand::Constant(Scalar::U32, value)) => (true, value as u32),
            _ => (false, 0),
        };
        let parts: Vec<LoopStoragePart> = parts.map(|(scalar, word)| LoopStoragePart { word, width: scalar.size() }).collect();
        unsafe {
            project_loop_storage(&mut effect.storage, locations.as_ptr().cast(), locations.len(),
                loop_storage_site, parts.as_ptr(), parts.len(), constant.into(), index);
        }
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
            let Some(resource) = (unsafe { request.resource.cast::<application::Data>().as_ref() }) else { return Ok(()); };
            let origin = unsafe { &*request.origin.cast::<address::Origin>() };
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
        let entries: Vec<LoopWriteEntry> = writes.iter().map(|source| {
            let (address_write, target) = match source {
                Write::Position { contents: false, place, .. } => (
                    u32::from(place_root(place).is_address()),
                    match place.kind() { ExprKind::Name(name) => Bytes::new(name), _ => Bytes::absent() },
                ),
                _ => (0, Bytes::absent()),
            };
            LoopWriteEntry {
                kind: source.loop_kind(),
                address_write,
                memory: source.memory_effect().map_or(std::ptr::null(), |effect| std::ptr::from_ref(effect).cast()),
                target,
            }
        }).collect();
        let mut elements = LoopElementCursor::default();
        loop {
            let request = unsafe { advance_loop_elements(&mut elements, entries.as_ptr(), entries.len()) };
            if let LoopElementWrite::Done = request.action { break; }
            let memory = unsafe { request.memory.cast::<address::MemoryEffect>().as_ref() };
            self.invalidate_loop_element(&writes[request.index], writes, request.action, memory).await?;
        }
        self.invalidate_loop_rebindings(&entries, borrowed_data).await?;
        let modified = self.loop_modified_components(writes, &entries, condition.is_some(), cursor).await?;
        self.invalidate_loop_proofs(&elements, borrowed_data, effect, &modified);
        Ok(())
    }

    async fn invalidate_loop_element(&mut self, write: &Write, writes: &[Write], action: LoopElementWrite,
        memory: Option<&address::MemoryEffect>) -> Result<()> {
        let changed = match (action, write, memory) {
            (LoopElementWrite::Bytes, Write::Memory { borrow, .. }, Some(memory)) => {
                return unsafe { self.world.call(self.update_address_elements(borrow, memory, &BTreeMap::new())).await };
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

    async fn invalidate_loop_rebindings(&mut self, entries: &[LoopWriteEntry], borrowed_data: Option<ValueIdentity>) -> Result<()> {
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
            let mut action = unsafe { select_loop_rebind(borrowed, Bytes::new(name), entries.as_ptr(), entries.len()) };
            if let (LoopRebind::Borrow, Some(identity)) = (&action, identity) {
                let borrowed = if unsafe { self.world.call(self.application_borrowed(identity)).await }? {
                    LoopResourceBorrow::Held
                } else {
                    LoopResourceBorrow::Free
                };
                action = unsafe { select_loop_rebind(borrowed, Bytes::new(name), entries.as_ptr(), entries.len()) };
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
        entries: &[LoopWriteEntry],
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
                    advance_loop_components(&mut scan, &input, entries.as_ptr(), entries.len(), same_element)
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
            let plan = unsafe { loop_proof_plan(memory.raw, memory.deferred, scoped, entry.is_some().into(), parts.len()) };
            if plan.deferred != 0 && let Some(entry) = entry {
                view::for_each_data_path(entry, |path, data, _| {
                    let Some(value) = data.elements.known().and_then(returns::Returned::view_value) else { return; };
                    let Some(target) = view::data_at_mut(binding, path).and_then(|data| data.elements.known_mut())
                        .and_then(returns::Returned::view_value_mut) else { return; };
                    let metadata = address::resource_metadata(&value.ty, view::resource_paths(&value.ty).into_iter()
                        .filter(|fields| application::model_data(data.elements.known(), fields).is_some()).collect());
                    let ranges: Vec<LoopBytes> = metadata.iter()
                        .map(|r| LoopBytes { begin: r.start.into(), end: r.end.into() }).collect();
                    let selected = unsafe {
                        loop_deferred_components(value.ty.components.as_ptr().cast(), value.ty.components.len(),
                            std::mem::size_of::<(Scalar, u32)>(), std::mem::offset_of!((Scalar, u32), 1),
                            ranges.as_ptr(), ranges.len())
                    };
                    for &component in &*selected {
                        let scalar = value.ty.components[component].0;
                        target.proof.forget_value(&[component], target.ty.components.len());
                        let id = flow::LoopContext::write_value_input(&mut context.view_inputs, scope, name,
                            Some(path.to_vec()), component, scalar);
                        target.proof = std::mem::take(&mut target.proof).with_component_identity(component, id);
                    }
                    target.constant = None;
                    target.uniform = false;
                });
            }
            if plan.external != 0 && let Some((proof, _, storage)) = binding.proof_storage() {
                let ty = storage.ty();
                let fields: Vec<LoopProofField> = ty.borrow_fields().into_iter()
                    .map(|(word, field)| LoopProofField { word, present: field.is_address().into() }).collect();
                let selected = unsafe {
                    loop_external_components(parts.as_ptr(), parts.len(), ty.components.as_ptr().cast(),
                        std::mem::size_of::<(Scalar, u32)>(), std::mem::offset_of!((Scalar, u32), 1),
                        fields.as_ptr(), fields.len())
                };
                for &component in &*selected { proof.mark_external_borrow(component); }
            }
            if plan.forget != 0 {
                match binding {
                    Binding::Owned(owner) => {
                        let ty = owner.place.ty();
                        owner.uniform = false;
                        owner.proof.forget_value(&parts, ty.components.len());
                        if plan.loop_inputs != 0 && let Place::Local(_, slots, ..) = owner.place.storage() {
                            let selected = unsafe { loop_local_inputs(parts.as_ptr(), parts.len(), slots.as_ptr(), &effect.locals) };
                            for &component in &*selected {
                                let scalar = ty.components[component].0;
                                let id = flow::LoopContext::write_value_input(&mut context.view_inputs, scope, name,
                                    None, component, scalar);
                                owner.proof = std::mem::take(&mut owner.proof).with_component_identity(component, id);
                            }
                        }
                    }
                    Binding::OwnedValue(owner) => owner.invalidate_components(&parts, borrowed_data),
                    _ => {}
                }
            }
        }
    }
}

fn element_index_range(index: bounds::Operand) -> (bounds::Operand, (u32, u32)) {
    let constant = match index {
        bounds::Operand::Constant(_, value) => Some(value as u32),
        _ => None,
    };
    let range = unsafe { write_index_range(constant.is_some().into(), constant.unwrap_or_default()) };
    (index, (range.low, range.high))
}

#[repr(C)]
struct LoopRowInput { values: *const usize, count: usize }

unsafe extern "C" fn read_row(context: *const std::ffi::c_void, index: usize) -> LoopRowInput {
    let rows = unsafe { &*context.cast::<&[Vec<usize>]>() };
    let row = &rows[index];
    LoopRowInput { values: row.as_ptr(), count: row.len() }
}

fn collect_rows(source: &[Vec<usize>], count: usize, pairs: LoopStorage<LoopRowPair>) -> Vec<Vec<usize>> {
    let mut target = vec![Vec::new(); count];
    for pair in &*pairs {
        target[pair.row].extend_from_slice(&source[pair.selected]);
    }
    target
}

pub(super) fn field_rows(source: &[Vec<usize>], selected: &[usize]) -> Vec<Vec<usize>> {
    collect_rows(source, selected.len(), unsafe { loop_field_rows(selected.as_ptr(), selected.len()) })
}

pub(super) fn array_rows(source: &[Vec<usize>], length: u32, width: usize, index: Option<u32>) -> Vec<Vec<usize>> {
    collect_rows(source, width, unsafe {
        loop_array_rows(length, width, index.is_some().into(), index.unwrap_or_default())
    })
}

pub(super) fn layout_rows(source: &Ty, target: &Ty, offset: u32) -> Vec<Vec<usize>> {
    let selected = unsafe {
        loop_layout_rows(source.components.as_ptr().cast(), target.components.as_ptr().cast(),
            target.components.len(), std::mem::size_of::<(Scalar, u32)>(),
            std::mem::offset_of!((Scalar, u32), 0), std::mem::offset_of!((Scalar, u32), 1), offset)
    };
    selected.iter().map(|&part| vec![part]).collect()
}

pub(super) fn layout_covers(source: &Ty, target: &Ty, offset: u32, rows: &[Vec<usize>]) -> bool {
    unsafe {
        loop_layout_covers(source.components.as_ptr().cast(), target.components.as_ptr().cast(),
            target.components.len(), std::mem::size_of::<(Scalar, u32)>(),
            std::mem::offset_of!((Scalar, u32), 0), std::mem::offset_of!((Scalar, u32), 1),
            offset, std::ptr::from_ref(&rows).cast(), rows.len(), read_row) != 0
    }
}
