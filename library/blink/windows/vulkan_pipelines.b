module blink.windows.vulkan_pipelines;
import blink.windows.native_rows;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 size) on cpu from "KERNEL32.dll";

struct VkDescriptorSetLayoutBinding {
    u32 binding;
    u32 descriptor;
    u32 count;
    u32 stages;
    address immutable_samplers;
};
struct VkDescriptorSetLayoutCreateInfo { u32 kind; address next; u32 flags; u32 count; address bindings; };
struct VkPushConstantRange { u32 stages; u32 offset; u32 bytes; };
struct VkPipelineLayoutCreateInfo {
    u32 kind;
    address next;
    u32 flags;
    u32 set_count;
    address sets;
    u32 range_count;
    address ranges;
};
struct VkShaderModuleCreateInfo { u32 kind; address next; u32 flags; u64 bytes; address words; };
struct VkPipelineShaderStageRequiredSubgroupSizeCreateInfo { u32 kind; address next; u32 size; };
struct VkSpecializationMapEntry { u32 id; u32 offset; u64 bytes; };
struct VkSpecializationInfo { u32 count; address entries; u64 bytes; address data; };
struct VkPipelineShaderStageCreateInfo {
    u32 kind;
    address next;
    u32 flags;
    u32 stage;
    u64 shader;
    address entry;
    address specialization;
};
struct VkComputePipelineCreateInfo {
    u32 kind;
    address next;
    u32 flags;
    VkPipelineShaderStageCreateInfo stage;
    u64 layout;
    u64 base_pipeline;
    i32 base_index;
};
struct Pipelines { address device; u64 set_layout; u64 layout; Rows handles; };
struct PipelineShader {
    ShaderWords source;
    address entry;
    u64 continuation;
    u32 has_continuation;
    u32 continuation_id;
    u32 subgroup_size;
};
struct PipelineResult { u64 pipeline; PipelineFailure failure; i32 status; };

StagePipelineResult failed_stage(PipelineResult failure) on cpu {
    return StagePipelineResult(array<u64,6>(0u64), 0u64,
        array<TerminalPipeline,2>(TerminalPipeline(0u64, 0)), failure.failure, failure.status);
}

address offset(address base, u64 bytes) on cpu { return unsafe_address(address_bits(base) + bytes); }

void emit_binding(address records, u64 index, u32 descriptor, u32 count) on cpu {
    let output = offset(records, index * size_of<VkDescriptorSetLayoutBinding>());
    unsafe_position<VkDescriptorSetLayoutBinding>(output) =
        VkDescriptorSetLayoutBinding(u32(index), descriptor, count, 0x20, address());
}

void emit_bindings(address records, PipelineLayoutInput input) on cpu requires nonzero(input.textures.binding) {
    let resource_start = input.buffers;
    let texture_start = resource_start + input.accelerations;
    let auxiliary_start = texture_start + input.textures.count;
    let end = auxiliary_start + input.auxiliary;
    u64 index = 0u64;
    while (index < resource_start) {
        emit_binding(records, index, 7, 1);
        index += 1u64;
    }
    while (index < texture_start) {
        emit_binding(records, index, 1000150000, 1);
        index += 1u64;
    }
    while (index < auxiliary_start) {
        let descriptor = input.textures.binding(input.textures.entries, index - texture_start);
        emit_binding(records, index, descriptor.descriptor, descriptor.count);
        index += 1u64;
    }
    while (index < end) {
        emit_binding(records, index, 7, 1);
        index += 1u64;
    }
}

extern "C" PipelineLayoutResult create_pipeline_layout(address device, PipelineLayoutInput input, LayoutDriver driver)
    on cpu requires nonzero(driver.create_set_layout) requires nonzero(driver.create_pipeline_layout)
    requires nonzero(driver.destroy_set_layout) requires nonzero(input.textures.binding) {
    let owner = HeapAlloc(GetProcessHeap(), 0, size_of<Pipelines>());
    if (owner == address()) {
        return PipelineLayoutResult(address(), 0u64, 0u64, PipelineFailure::HostMemory, i32(0));
    }
    let count = input.buffers + input.accelerations + input.textures.count + input.auxiliary;
    let records = count == 0u64 ? address() :
        HeapAlloc(GetProcessHeap(), 0, count * size_of<VkDescriptorSetLayoutBinding>());
    if (count != 0u64 && records == address()) {
        free_bytes(owner);
        return PipelineLayoutResult(address(), 0u64, 0u64, PipelineFailure::HostMemory, i32(0));
    }
    emit_bindings(records, input);
    let set_info = VkDescriptorSetLayoutCreateInfo(32, address(), 0, u32(count), records);
    u64 set_layout = 0u64;
    i32 status = driver.create_set_layout(device, address_of(set_info), address(), address_of(set_layout));
    free_bytes(records);
    if (status != 0) {
        free_bytes(owner);
        return PipelineLayoutResult(address(), 0u64, 0u64, PipelineFailure::SetLayout, status);
    }
    let push = VkPushConstantRange(0x20, 0, input.push_bytes);
    let has_push = input.push_bytes != 0;
    let layout_info = VkPipelineLayoutCreateInfo(30, address(), 0, 1, address_of(set_layout),
        u32(has_push), has_push ? address_of(push) : address());
    u64 layout = 0u64;
    status = driver.create_pipeline_layout(device, address_of(layout_info), address(), address_of(layout));
    if (status != 0) {
        driver.destroy_set_layout(device, set_layout, address());
        free_bytes(owner);
        return PipelineLayoutResult(address(), 0u64, 0u64, PipelineFailure::Layout, status);
    }

    unsafe_position<Pipelines>(owner) = Pipelines(device, set_layout, layout, empty_rows());
    return PipelineLayoutResult(owner, set_layout, layout, PipelineFailure::None, i32(0));
}

PipelineResult create_pipeline(address owner, PipelineShader shader, ShaderDriver driver)
    on cpu requires nonzero(driver.create_shader) requires nonzero(driver.destroy_shader)
    requires nonzero(driver.create_pipeline) {
    if (!reserve_one(unsafe_position<Pipelines>(owner).handles, size_of<u64>())) {
        return PipelineResult(0u64, PipelineFailure::HostMemory, i32(0));
    }
    let current = unsafe_position<Pipelines>(owner);
    let module_info = VkShaderModuleCreateInfo(16, address(), 0, shader.source.count * size_of<u32>(), shader.source.words);
    u64 module_handle = 0u64;
    let device = current.device;
    i32 status = driver.create_shader(device, address_of(module_info), address(), address_of(module_handle));
    if (status != 0) { return PipelineResult(0u64, PipelineFailure::Shader, status); }

    let subgroup = VkPipelineShaderStageRequiredSubgroupSizeCreateInfo(1000225001, address(), shader.subgroup_size);
    let specialized = VkSpecializationMapEntry(shader.continuation_id, 0, size_of<u64>());
    // The Windows Vulkan ABI is little endian. Borrow this copy for the driver call only.
    let continuation = shader.continuation;
    let specialization = VkSpecializationInfo(1, address_of(specialized), size_of<u64>(), address_of(continuation));
    let stage = VkPipelineShaderStageCreateInfo(18, shader.subgroup_size != 0 ? address_of(subgroup) : address(),
        shader.subgroup_size != 0 ? 2 : 0, 0x20, module_handle, shader.entry,
        shader.has_continuation != 0 ? address_of(specialization) : address());
    let pipeline_info = VkComputePipelineCreateInfo(29, address(), 0, stage, current.layout, 0u64, i32(-1));
    u64 pipeline = 0u64;
    status = driver.create_pipeline(device, 0u64, 1, address_of(pipeline_info), address(), address_of(pipeline));
    driver.destroy_shader(device, module_handle, address());
    if (status != 0) { return PipelineResult(0u64, PipelineFailure::Pipeline, status); }

    unsafe_position<u64>(offset(current.handles.data, current.handles.count * size_of<u64>())) = pipeline;
    unsafe_position<Pipelines>(owner).handles.count += 1u64;
    return PipelineResult(pipeline, PipelineFailure::None, i32(0));
}

extern "C" StagePipelineResult create_stage_pipelines(address owner, StageShaders stage, address sort_output,
    ShaderDriver driver) on cpu requires nonzero(stage.sort_shader)
    requires nonzero(driver.create_shader) requires nonzero(driver.destroy_shader) requires nonzero(driver.create_pipeline)
{
    let main_name = "main\0";
    let prepare_name = "prepare\0";
    let main = address_of(main_name[0]);
    let packed = stage.packed_dispatch != 0;
    let dispatch = packed ? address_of(prepare_name[0]) : main;
    let sources = array<ShaderWords,6>(stage.main, stage.tail, stage.scan_add, stage.finish, stage.dispatch, stage.selector);
    array<u64,6> fixed = array<u64,6>(0u64);
    for (index in 0..6) {
        let source = sources[index];
        if (source.words != address()) {
            let specialized = packed && ((index == 3 && stage.selection != 0) || (index == 4 && stage.stable_sort != 0));
            let shader = PipelineShader(source, index == 4 ? dispatch : main, stage.continuation_bytes,
                u32(specialized), stage.continuation_id, 0);
            let built = create_pipeline(owner, shader, driver);
            if (built.failure != PipelineFailure::None) { return failed_stage(built); }
            fixed[index] = built.pipeline;
        }
    }
    u64 sort_index = 0u64;
    while (sort_index < stage.sort_count) {
        let source = stage.sort_shader(stage.sort_sources, sort_index);
        let built = create_pipeline(owner, PipelineShader(source.source, main, 0u64, 0,
            stage.continuation_id, source.ranks != 0 ? 32 : 0), driver);
        if (built.failure != PipelineFailure::None) { return failed_stage(built); }
        unsafe_position<u64>(offset(sort_output, sort_index * size_of<u64>())) = built.pipeline;
        sort_index += 1u64;
    }
    let segmented = stage.segmented_single_group;
    u64 single_group = 0u64;
    if (segmented.words != address()) {
        let built = create_pipeline(owner, PipelineShader(segmented, main, 0u64, 0, stage.continuation_id, 0), driver);
        if (built.failure != PipelineFailure::None) { return failed_stage(built); }
        single_group = built.pipeline;
    }
    array<TerminalPipeline,2> terminal = array<TerminalPipeline,2>(TerminalPipeline(0u64, 0));
    for (index in 0..2) {
        let source = stage.terminals[index];
        if (source.canonical != 0) {
            terminal[index] = TerminalPipeline(0u64, source.canonical);
        } else if (source.source.words != address()) {
            let built = create_pipeline(owner, PipelineShader(source.source, main, 0u64, 0, stage.continuation_id, 0), driver);
            if (built.failure != PipelineFailure::None) { return failed_stage(built); }
            terminal[index] = TerminalPipeline(built.pipeline, 0);
        }
    }
    return StagePipelineResult(fixed, single_group, terminal, PipelineFailure::None, i32(0));
}

extern "C" void release_pipelines(address owner, PipelineRelease release) on cpu
    requires nonzero(release.destroy_pipeline) requires nonzero(release.destroy_pipeline_layout)
    requires nonzero(release.destroy_set_layout) {
    let current = unsafe_position<Pipelines>(owner);
    u64 index = 0u64;
    while (index < current.handles.count) {
        let pipeline = unsafe_position<u64>(offset(current.handles.data, index * size_of<u64>()));
        release.destroy_pipeline(current.device, pipeline, address());
        index += 1u64;
    }
    release.destroy_pipeline_layout(current.device, current.layout, address());
    release.destroy_set_layout(current.device, current.set_layout, address());
    free_bytes(current.handles.data);
    free_bytes(owner);
}

