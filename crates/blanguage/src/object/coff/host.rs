//! Project a module's linked code groups into independently extractable native members.
use super::*;
use std::ptr::NonNull;

#[repr(C)]
#[derive(Clone, Copy)]
struct HostSection {
    owner: usize,
    member: usize,
    local: usize,
}

#[repr(C)]
struct HostGroupSpan { rows: *const c_void, count: usize }
impl HostGroupSpan {
    unsafe fn borrowed<'a, T>(self) -> &'a [T] {
        if self.count == 0 { &[] }
        else { unsafe { std::slice::from_raw_parts(self.rows.cast(), self.count) } }
    }
}

#[repr(C)]
struct HostGroupCreate { groups: *mut c_void, error: ObjectReadError }

#[repr(C)]
struct HostGroupView { positions: *const HostSection, section_count: usize, member_count: usize }

#[repr(C)]
struct HostGroupJoin { first: usize, error: ObjectReadError }

#[repr(C)]
#[derive(Clone, Copy)]
struct HostAnchorName {
    identity: BindingBytes,
    section: usize,
    value: u32,
}

struct HostAnchors {
    identity: BindingBytes,
    names: BTreeMap<(usize, u32), String>,
}

unsafe extern "C" fn host_anchor_name(
    context: *mut std::ffi::c_void, section: usize, value: u32,
) -> BindingBytes {
    let anchors = unsafe { &mut *context.cast::<HostAnchors>() };
    let name = anchors.names.entry((section, value)).or_insert_with(|| {
        let fields = HostAnchorName { identity: anchors.identity, section, value };
        let length = unsafe { host_anchor_name_size(fields) };
        let mut bytes = Box::<[u8]>::new_uninit_slice(length);
        unsafe { write_host_anchor_name(fields, bytes.as_mut_ptr().cast()) };
        // The writer fills this slice with the ASCII identity and decimal fields.
        unsafe { String::from_utf8_unchecked(bytes.assume_init().into_vec()) }
    });
    BindingBytes::new(name.as_bytes())
}

unsafe extern "C" {
    #[link_name = "bootstrap.bindings::host_anchor_name_size"]
    fn host_anchor_name_size(name: HostAnchorName) -> usize;
    #[link_name = "bootstrap.bindings::write_host_anchor_name"]
    fn write_host_anchor_name(name: HostAnchorName, output: *mut u8);
    #[link_name = "bootstrap.object_read::host_group_create"]
    fn host_group_create(rows: ObjectRows, definitions: *const SectionDefinition, needs_body: bool) -> HostGroupCreate;
    #[link_name = "bootstrap.object_read::host_group_destroy"]
    fn host_group_destroy(groups: *mut c_void);
    #[link_name = "bootstrap.object_read::host_group_view"]
    fn host_group_view(groups: *const c_void) -> HostGroupView;
    #[link_name = "bootstrap.object_read::host_group_members"]
    fn host_group_members(groups: *const c_void, member: usize) -> HostGroupSpan;
    #[link_name = "bootstrap.object_read::host_group_relocations"]
    fn host_group_relocations(groups: *const c_void, section: usize) -> HostGroupSpan;
    #[link_name = "bootstrap.object_read::host_group_append"]
    fn host_group_append(groups: *mut c_void, section: usize, offset: usize, kind: u32, target: ObjectTarget<'_>);
    #[link_name = "bootstrap.object_read::host_group_join"]
    fn host_group_join(groups: *mut c_void, runtime: BindingBytes) -> HostGroupJoin;
    #[link_name = "bootstrap.object_read::host_group_rebind"]
    fn host_group_rebind(groups: *mut c_void, context: *mut c_void,
        anchor: unsafe extern "C" fn(*mut c_void, usize, u32) -> BindingBytes);
}

pub(super) struct Groups<'rows> {
    storage: NonNull<c_void>,
    raw: &'rows [ObjectSection],
}

impl Drop for Groups<'_> {
    fn drop(&mut self) {
        unsafe { host_group_destroy(self.storage.as_ptr()); }
    }
}

impl<'rows> Groups<'rows> {
    pub(super) fn new(
        raw: &'rows [ObjectSection], definitions: &[SectionDefinition], needs_body: bool,
    ) -> Result<Option<Self>> {
        let plan = unsafe { host_group_create(ObjectRows::new(raw), definitions.as_ptr(), needs_body) };
        plan.error.check()?;
        Ok(NonNull::new(plan.groups).map(|storage| Self { storage, raw }))
    }

    pub(super) fn relocation(&mut self, section: usize, offset: usize, kind: u16, target: ObjectTarget<'_>) {
        unsafe { host_group_append(self.storage.as_ptr(), section, offset, u32::from(kind), target); }
    }

    fn members(&self, group: usize) -> &[usize] {
        unsafe { host_group_members(self.storage.as_ptr(), group).borrowed() }
    }

    fn relocations(&self, section: usize) -> &[BindingRelocation] {
        unsafe { host_group_relocations(self.storage.as_ptr(), section).borrowed() }
    }

    pub(super) fn encode_into<'a>(
        self, bytes: &[u8], symbols: &[ObjectSymbol<'a>],
        build: Option<&HostBuildSection>, name: &str, output: &mut Vec<HostMember<'a>>,
    ) -> Result<()> {
        let raw = self.raw;
        let build_index = build.map(|section| section.index);
        let joined = unsafe {
            host_group_join(self.storage.as_ptr(), BindingBytes::new(crate::resource::RUNTIME_LIBRARY.as_bytes()))
        };
        joined.error.check()?;
        let view = unsafe { host_group_view(self.storage.as_ptr()) };
        let positions = unsafe { std::slice::from_raw_parts(view.positions, view.section_count) };
        let identity = member_identity(bytes, raw, build);
        let mut anchors = HostAnchors { identity: BindingBytes::new(identity.as_bytes()), names: BTreeMap::new() };
        unsafe {
            host_group_rebind(self.storage.as_ptr(), std::ptr::from_mut(&mut anchors).cast(), host_anchor_name);
        }

        let mut definitions: Vec<Vec<BindingDefinition>> = (0..view.member_count).map(|_| Vec::new()).collect();
        let mut names: Vec<Vec<Cow<'a, str>>> = (0..view.member_count).map(|_| Vec::new()).collect();
        emit_host_exports(raw, symbols, positions.as_ptr().cast(), |export| {
            let name = unsafe { validated_text(export.name) };
            definitions[export.member].push(BindingDefinition {
                name: BindingBytes::new(name.as_bytes()), section: export.section,
                value: export.value, function: export.function,
            });
            names[export.member].push(Cow::Borrowed(name));
        })?;
        for ((index, value), name) in anchors.names {
            let HostSection { member, local: section, .. } = positions[index];
            definitions[member].push(BindingDefinition {
                name: BindingBytes::new(name.as_bytes()), section: section as u64, value: u64::from(value), function: 0,
            });
            // The same buffer stays live for the relocation and definition views.
            names[member].push(Cow::Owned(name));
        }

        let first = output.len();
        for member in 0..view.member_count {
            let physical = self.members(member);
            if physical.is_empty() {
                continue;
            }
            let sections = physical.iter().map(|&index| {
                let row = &raw[index];
                let section = row.mapped - 1;
                let mut view = CoffSectionView::extra(row_name(row), row_payload(row), row.flags as u32)
                    .with_relocations(self.relocations(section), &[]);
                view.owner = positions[section].owner.checked_sub(1)
                    .map_or(0, |owner| positions[owner].local as u64 + 1);
                view
            });
            let extra_rows = if member == 0 { raw } else { &[] };
            let extra = extra_rows.iter().enumerate()
                .filter(|(index, row)| row.mapped == 0 && Some(*index) != build_index)
                .map(|(_, row)| row);
            let extra_count = extra.clone().count();
            let sections = sections.chain(extra.map(|row|
                CoffSectionView::extra(row_name(row), row_payload(row), row.flags as u32)));
            // Retain the original COMDAT namespace of each independent member.
            let group_name = if joined.first == member {
                format!("{identity}$closed${member}")
            } else {
                format!("{identity}${member}")
            };
            let declarations = &definitions[member];
            let code = with_sections(
                &group_name, physical.len(), extra_count, sections, declarations.len(),
                declarations.iter().copied(), None, None, owned_output,
            )?;
            let number = output.len() - first + 1;
            // Later groups can still borrow the anchor names from these members.
            output.push(HostMember {
                name: Cow::Owned(format!("{name}.{number}.obj")),
                bytes: Cow::Owned(code),
                build: None,
                names: std::mem::take(&mut names[member]),
            });
        }
        Ok(())
    }
}

fn row_name(row: &ObjectSection) -> &str {
    unsafe { std::str::from_utf8_unchecked(row.name.borrowed()) }
}

fn row_payload(row: &ObjectSection) -> CoffPayload<'_> {
    if row.zero_fill == 0 {
        CoffPayload::Borrowed(unsafe { row.bytes.borrowed() })
    } else {
        CoffPayload::ZeroFill(row.zero_fill)
    }
}

fn member_identity(bytes: &[u8], raw: &[ObjectSection], build: Option<&HostBuildSection>) -> String {
    let mut identity = crate::build::hash::Digest::new();
    let data = 20 + raw.len() * 40;
    // The physical header contributed to the existing identity when its name used the string table.
    let short_build = build.map(|section| section.index).filter(|&index| {
        let start = 20 + index * 40;
        &bytes[start..start + 8] == BUILD.as_bytes()
    });
    for (index, header) in bytes[20..data].chunks_exact(40).enumerate() {
        if Some(index) == short_build {
            continue;
        }
        identity.field(&header[..20]);
        for pointer in header[20..32].chunks_exact(4) {
            let mut offset = u32::from_le_bytes(pointer.try_into().unwrap()) as usize;
            if let Some(build) = build && offset >= build.record.end {
                offset -= build.record.len();
            }
            identity.field(&offset.saturating_sub(data).to_le_bytes());
        }
        identity.field(&header[32..]);
    }
    if let Some(build) = build {
        identity.update(&bytes[data..build.record.start]);
        identity.update(&bytes[build.record.end..]);
    } else {
        identity.update(&bytes[data..]);
    }
    crate::build::hash::hex(&identity.finish())
}
