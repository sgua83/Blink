use super::{
    Acceleration, Commands, Compiled, Result, TextureInput, VkDescriptorBufferInfo, VkDescriptorSet,
    VkDescriptorSetLayout, VkDevice, check, error, texture::DescriptorImageInfo,
};
use blanguage::ir::{TextureBinding, TextureBindingKind};
use std::{
    ffi::c_void,
    marker::PhantomData,
    ptr::{NonNull, from_ref, null},
};

pub(super) type AllocateDescriptorSet =
    unsafe extern "system" fn(VkDevice, *const c_void, *mut VkDescriptorSet) -> i32;
pub(super) type UpdateDescriptors =
    unsafe extern "system" fn(VkDevice, u32, *const c_void, u32, *const c_void);

#[repr(C)]
pub(super) struct TextureBindings<'a> {
    entries: *const c_void,
    count: usize,
    binding: unsafe extern "C" fn(*const c_void, usize) -> TextureDescriptor,
    borrowed: PhantomData<&'a [TextureBinding]>,
}

impl<'a> TextureBindings<'a> {
    pub(super) fn new(bindings: &'a [TextureBinding]) -> Self {
        Self {
            entries: bindings.as_ptr().cast(),
            count: bindings.len(),
            binding: texture_descriptor,
            borrowed: PhantomData,
        }
    }
}

#[repr(C)]
struct TextureDescriptor {
    count: u32,
    descriptor: u32,
}

unsafe extern "C" fn texture_descriptor(entries: *const c_void, index: usize) -> TextureDescriptor {
    let binding = unsafe { &*entries.cast::<TextureBinding>().add(index) };
    let descriptor = match binding.kind {
        TextureBindingKind::Sampled2D | TextureBindingKind::Sampled3D => 1,
        TextureBindingKind::Storage2D => 3,
    };
    TextureDescriptor { count: binding.elements(), descriptor }
}

#[repr(C)]
struct DescriptorInputs<'a> {
    buffers: *const VkDescriptorBufferInfo,
    buffer_count: usize,
    accelerations: *const u64,
    acceleration_count: usize,
    images: *const DescriptorImageInfo,
    textures: TextureBindings<'a>,
}

#[repr(C)]
struct DescriptorSlots {
    indirect: usize,
    selection: usize,
    scan_source: usize,
}

#[repr(C)]
struct DescriptorScratch {
    auxiliary: *const VkDescriptorBufferInfo,
    indirect: *const VkDescriptorBufferInfo,
    selection: *const VkDescriptorBufferInfo,
    scan_source: *const VkDescriptorBufferInfo,
}

#[repr(C)]
struct DescriptorReplacement {
    binding: usize,
    buffer: VkDescriptorBufferInfo,
}

#[repr(C)]
struct DescriptorDriver {
    allocate: AllocateDescriptorSet,
    update: UpdateDescriptors,
}

#[repr(u32)]
pub(super) enum DescriptorStep {
    Single,
    Capture,
    Reuse,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_descriptors::create_descriptor_writer"]
    fn create_writer(
        device: VkDevice,
        pool: u64,
        layout: VkDescriptorSetLayout,
        inputs: DescriptorInputs<'_>,
        slots: DescriptorSlots,
    ) -> *mut c_void;
    #[link_name = "blink.windows.vulkan_descriptors::descriptor_step"]
    fn descriptor_step(owner: NonNull<c_void>, step: DescriptorStep);
    #[link_name = "blink.windows.vulkan_descriptors::write_descriptor_set"]
    fn write_set(
        owner: NonNull<c_void>,
        replacements: *const DescriptorReplacement,
        replacement_count: usize,
        scratch: DescriptorScratch,
        driver: DescriptorDriver,
        output: *mut VkDescriptorSet,
    ) -> i32;
    #[link_name = "blink.windows.vulkan_descriptors::release_descriptor_writer"]
    fn release_writer(owner: NonNull<c_void>);
}

pub(super) struct DescriptorWriter<'a> {
    owner: NonNull<c_void>,
    pub(super) compiled: &'a Compiled,
    infos: &'a [VkDescriptorBufferInfo],
    _images: Vec<DescriptorImageInfo>,
}

impl<'a> DescriptorWriter<'a> {
    pub(super) fn new(
        commands: &Commands,
        compiled: &'a Compiled,
        infos: &'a [VkDescriptorBufferInfo],
        accelerations: &[Acceleration],
        textures: &[TextureInput],
    ) -> Result<Self> {
        let structures: Vec<_> = accelerations.iter().map(|structure| *structure.handle()).collect();
        let images: Vec<_> = textures.iter().map(TextureInput::descriptor).collect();
        let inputs = DescriptorInputs {
            buffers: infos.as_ptr(),
            buffer_count: infos.len(),
            accelerations: structures.as_ptr(),
            acceleration_count: structures.len(),
            images: images.as_ptr(),
            textures: TextureBindings::new(compiled.program.textures()),
        };
        let slots = DescriptorSlots {
            indirect: compiled.program.indirect_buffer(),
            selection: compiled.program.selection_buffer(),
            scan_source: compiled.program.scan_source_buffer(),
        };
        let owner = unsafe {
            create_writer(compiled.inner.owner.device, commands.descriptor_pool(), compiled.set_layout, inputs, slots)
        };
        let owner = NonNull::new(owner).ok_or_else(|| error("无法分配 Vulkan 描述符记录"))?;
        Ok(Self { owner, compiled, infos, _images: images })
    }

    pub(super) fn binding(&self, binding: usize) -> VkDescriptorBufferInfo {
        self.infos[binding]
    }

    pub(super) fn step(&mut self, step: DescriptorStep) {
        unsafe { descriptor_step(self.owner, step) };
    }

    pub(super) fn set<const N: usize>(
        &mut self,
        replacements: &[Option<(usize, VkDescriptorBufferInfo)>; N],
        auxiliary: Option<VkDescriptorBufferInfo>,
        indirect: Option<VkDescriptorBufferInfo>,
        selection: Option<VkDescriptorBufferInfo>,
        scan_source: Option<VkDescriptorBufferInfo>,
    ) -> Result<VkDescriptorSet> {
        let replacements: [DescriptorReplacement; N] = std::array::from_fn(|index| {
            let (binding, buffer) = replacements[index].unwrap_or((
                usize::MAX, VkDescriptorBufferInfo { buffer: 0, offset: 0, range: 0 },
            ));
            DescriptorReplacement { binding, buffer }
        });
        let scratch = DescriptorScratch {
            auxiliary: auxiliary.as_ref().map_or(null(), from_ref),
            indirect: indirect.as_ref().map_or(null(), from_ref),
            selection: selection.as_ref().map_or(null(), from_ref),
            scan_source: scan_source.as_ref().map_or(null(), from_ref),
        };
        let functions = &self.compiled.inner.functions;
        let driver = DescriptorDriver {
            allocate: functions.vkAllocateDescriptorSets,
            update: functions.vkUpdateDescriptorSets,
        };
        let mut set = 0;
        check(
            unsafe { write_set(self.owner, replacements.as_ptr(), N, scratch, driver, &mut set) },
            "vkAllocateDescriptorSets",
        )?;
        Ok(set)
    }
}

impl Drop for DescriptorWriter<'_> {
    fn drop(&mut self) {
        unsafe { release_writer(self.owner) };
    }
}

