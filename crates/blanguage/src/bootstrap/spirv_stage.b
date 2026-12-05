module bootstrap.spirv_stage;

const u32 N_EXECUTION_BUFFER = 20;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";

void release_stage_memory(address data) on cpu {
    if (data != address()) { HeapFree(GetProcessHeap(), 0, data); }
}

owned<address,release_stage_memory> stage_memory(usize size) on cpu {
    // Vulkan stage products use zeroed storage and the same native allocation failure semantics as shader emission.
    address data = size == 0u64 ? address() : HeapAlloc(GetProcessHeap(), 12, size);
    return own(data,release_stage_memory);
}

usize texture_count(TextureDeclaration texture) on cpu {
    return texture.arrayed == 0 ? 1u64 : usize(texture.length);
}

usize texture_slots(StageTextureBindings source) on cpu requires nonzero(source.declaration) {
    usize total = 0u64;
    bool storage = false;
    usize index = 0u64;
    while (index < source.count) {
        TextureDeclaration texture = source.declaration(source.bindings, index);
        storage = storage || texture.image_format != TextureImageFormat::Sampled;
        total += texture_count(texture);
        index += 1u64;
    }
    return storage ? total : 0u64;
}

void texture_offsets(StageTextureBindings source, address offsets) on cpu requires nonzero(source.declaration) {
    usize first = 0u64;
    usize index = 0u64;
    while (index < source.count) {
        unsafe_position<usize>(unsafe_address(address_bits(offsets) + index * size_of<usize>())) = first;
        first += texture_count(source.declaration(source.bindings, index));
        index += 1u64;
    }
}

struct StageEntries {
    u32 tail; u32 finish; u32 dispatch; u32 scan_add;
    u32 finish_kernel; u32 original_main; usize sort_passes;
};

StageEntries stage_entries(EntryOperation operation,u32 selected,u32 prefix,u32 root_add,usize keys) on cpu {
 u32 original_main=u32(operation!=EntryOperation::CustomReduce &&
     operation!=EntryOperation::CustomScan && operation!=EntryOperation::CustomSegmented);
 StageEntries entries=StageEntries(0,0,selected!=0 ? 2 : prefix,selected,0,original_main,0u64);
 if(operation==EntryOperation::Map) {
  if(selected!=0) {
   entries.tail=2;
   entries.finish=1;
  }
 }else if(operation==EntryOperation::Reduce || operation==EntryOperation::CustomReduce) {
  entries.tail=1;
 }else if(operation==EntryOperation::Sort) {
  entries.sort_passes=19u64+keys;
 }else {
  entries.tail=2;
  entries.scan_add=1;
  if(operation==EntryOperation::Compact) {
   entries.finish=2;
  }else if(operation==EntryOperation::Segmented || operation==EntryOperation::CustomSegmented) {
   entries.finish=3;
   if(operation==EntryOperation::CustomSegmented){entries.finish_kernel=1;}
  }else if(root_add!=0) {
   entries.finish=4;
   if(operation==EntryOperation::CustomScan){entries.finish_kernel=2;}
  }
 }
 return entries;
}

const u32 ENTRY_SUMMARY = 1;
const u32 ENTRY_RANKS = 2;
const u32 ENTRY_SHARED_FACTS = 4;

struct EntryKernel { StageKernelSlot slot; bool prepare; };

enum EntryOutput:u32 {
    Main=0; Tail=1; ScanAdd=2; Scatter=3; SegmentedFinish=4; RootAdd=5;
    Dispatch=6; Selector=7; Additional=8;
};

bool record_stage_shader(inout ShaderStageProduct product, StageEntrySink sink,
    StageEntryRequest request, EntryOutput output, StageKernelSlot kernel, TextureSampling textures) on cpu
    requires nonzero(sink.emit) {
    StageShaderResult shader = sink.emit(sink.context, request, kernel, textures);
    if (shader.emitted == 0) { return false; }

    product.shared_bytes = max(product.shared_bytes, shader.shared_bytes);
    if (output == EntryOutput::Main) { product.main = shader.words; }
    else if (output == EntryOutput::Tail) { product.tail = shader.words; }
    else if (output == EntryOutput::ScanAdd) { product.scan_add = shader.words; }
    else if (output == EntryOutput::Dispatch) { product.dispatch = shader.words; }
    else if (output == EntryOutput::Selector) { product.selector = shader.words; }
    else if (output == EntryOutput::Additional) {
        let row = unsafe_address(address_bits(product.additional) +
            product.additional_count * size_of<AdditionalStageShader>());
        unsafe_position<AdditionalStageShader>(row) = AdditionalStageShader(
            shader.words, u32((request.flags & ENTRY_RANKS) != 0));
        product.additional_count += 1u64;
    } else {
        product.finish = shader.words;
        product.finish_role = output == EntryOutput::Scatter ? StageFinish::Scatter :
            (output == EntryOutput::SegmentedFinish ? StageFinish::Segmented : StageFinish::RootAdd);
    }
    return true;
}

bool emit_stage_entry(inout ShaderStageProduct product, StageEntrySink sink, EntryPass pass,
    EntryOutput output, EntryKernel kernel, TextureSampling textures,
    u32 flags, usize parameter, u32 word) on cpu
    requires nonzero(sink.pass) requires nonzero(sink.emit) requires nonzero(sink.prepare) {
    ShaderPass pass_shape = sink.pass(pass, parameter, word);
    if (kernel.prepare) { sink.prepare(sink.context, pass_shape, kernel.slot); }
    return record_stage_shader(product, sink, StageEntryRequest(pass_shape, flags), output, kernel.slot, textures);
}

StageEntryRequest sort_stage_entry(usize index, ScanRoles roles, u32 shared, cfn<ShaderPass,EntryPass,usize,u32> shader_pass) on cpu
    requires nonzero(shader_pass) {
    EntryPass pass = EntryPass::SortGather;
    u32 flags = shared | ENTRY_SUMMARY;
    usize parameter = 0u64;
    if (index < 8u64) {
        pass = EntryPass::SortHistogram;
        parameter = index * 4u64;
    } else if (index < 16u64) {
        pass = EntryPass::SortScatter;
        parameter = (index - 8u64) * 4u64;
    } else if (index == 16u64) {
        pass = EntryPass::SortScan;
        if (roles.root == ScanShader::Terminal) { flags = shared; }
    } else if (index == 17u64) {
        pass = EntryPass::ScanTail;
        if (roles.tail == ScanShader::Terminal) { flags = shared; }
    } else if (index == 18u64) {
        pass = EntryPass::ScanAdd;
    } else if (index >= 20u64) {
        pass = EntryPass::SortKey;
        parameter = index - 20u64;
    }
    if (index < 16u64) { flags |= ENTRY_RANKS; }
    return StageEntryRequest(shader_pass(pass, parameter, 0), flags);
}

bool emit_planned_stage(inout ShaderStageProduct product, StageEntryInput input, StageEntries entries,
    ScanRoles roles, bool single_group, StageEntrySink sink, TextureSampling textures) on cpu
    requires nonzero(sink.pass) requires nonzero(sink.emit) requires nonzero(sink.prepare) {
    bool custom = entries.original_main == 0;
    u32 shared = custom ? 0 : ENTRY_SHARED_FACTS;
    u32 summary = shared | ENTRY_SUMMARY;
    bool sorting = entries.sort_passes != 0u64;
    bool selected = entries.dispatch == 2;
    usize index = 0u64;
    while (index < entries.sort_passes) {
        StageEntryRequest request = sort_stage_entry(index, roles, shared, sink.pass);
        if (!record_stage_shader(product, sink, request, EntryOutput::Additional, StageKernelSlot::Original, textures)) { return false; }
        index += 1u64;
    }

    u32 main_flags = selected || sorting || roles.root != ScanShader::Terminal ? summary : shared;
    if (!emit_stage_entry(product, sink, EntryPass::Main, EntryOutput::Main,
        custom ? EntryKernel(StageKernelSlot::Main, true) : EntryKernel(StageKernelSlot::Original, false), textures, main_flags, 0u64, 0)) { return false; }

    if (entries.tail != 0) {
        EntryPass pass = entries.tail == 1 ? EntryPass::ReductionTail : EntryPass::ScanTail;
        u32 flags = roles.tail != ScanShader::Terminal ? summary : shared;
        if (!emit_stage_entry(product, sink, pass, EntryOutput::Tail,
            custom ? EntryKernel(StageKernelSlot::Tail, true) : EntryKernel(StageKernelSlot::Original, false), textures, flags, 0u64, 0)) { return false; }
    }

    if (entries.scan_add != 0) {
        EntryKernel kernel = EntryKernel(StageKernelSlot::Original, false);
        if (custom) { kernel = entries.finish_kernel == 2 ? EntryKernel(StageKernelSlot::Add, true) : EntryKernel(StageKernelSlot::Temporary, true); }
        if (!emit_stage_entry(product, sink, EntryPass::ScanAdd, EntryOutput::ScanAdd, kernel, textures, summary, 0u64, 0)) { return false; }
    }

    if (entries.finish != 0) {
        EntryKernel kernel = EntryKernel(StageKernelSlot::Original, false);
        EntryPass pass = EntryPass::ScanRootAdd;
        EntryOutput output = EntryOutput::RootAdd;
        if (entries.finish_kernel == 1) { kernel = EntryKernel(StageKernelSlot::Main, false); }
        if (entries.finish_kernel == 2) { kernel = EntryKernel(StageKernelSlot::Add, false); }
        if (entries.finish == 1) {
            pass = EntryPass::SelectionScatter;
            output = EntryOutput::Scatter;
        } else if (entries.finish == 2) {
            pass = EntryPass::CompactScatter;
            output = EntryOutput::Scatter;
        } else if (entries.finish == 3) {
            output = EntryOutput::SegmentedFinish;
            if (single_group && !emit_stage_entry(product, sink, EntryPass::SegmentedSingleGroup,
                EntryOutput::Additional, kernel, textures, summary, 0u64, 0)) { return false; }
        }
        if (!emit_stage_entry(product, sink, pass, output, kernel, textures, summary, 0u64, 0)) { return false; }
    }

    if (roles.root == ScanShader::Both) {
        EntryPass pass = sorting ? EntryPass::SortScan : (selected ? EntryPass::SelectionScan : EntryPass::Main);
        if (!emit_stage_entry(product, sink, pass, EntryOutput::Additional,
            custom ? EntryKernel(StageKernelSlot::Main, false) : EntryKernel(StageKernelSlot::Original, false), textures, shared, 0u64, 0)) { return false; }
    }
    if (roles.tail == ScanShader::Both && !emit_stage_entry(product, sink, EntryPass::ScanTail, EntryOutput::Additional,
        custom ? EntryKernel(StageKernelSlot::Tail, false) : EntryKernel(StageKernelSlot::Original, false), textures, shared, 0u64, 0)) { return false; }

    if (selected) {
        if (!emit_stage_entry(product, sink, EntryPass::SelectionArguments, EntryOutput::Dispatch,
            EntryKernel(StageKernelSlot::Original, false), textures, summary, 0u64, 0)) { return false; }
        u32 flags = roles.root != ScanShader::Terminal ? summary : shared;
        return emit_stage_entry(product, sink, EntryPass::SelectionScan, EntryOutput::Selector, EntryKernel(StageKernelSlot::Original, false), textures, flags, 0u64, 0);
    } else if (entries.dispatch == 1) {
        return emit_stage_entry(product, sink, EntryPass::DispatchArguments, EntryOutput::Dispatch,
            EntryKernel(StageKernelSlot::Original, false), textures, summary, input.prefix_binding, input.prefix_word);
    }
    return true;
}

extern "C" void emit_stage_product(StageDescriptor stage, StageEntrySink sink) on cpu
    requires nonzero(sink.pass) requires nonzero(sink.prepare) requires nonzero(sink.emit)
    requires nonzero(sink.texture) requires nonzero(sink.complete)
    requires nonzero(stage.textures.declaration) {
    ScanShape shape = ScanShape(stage.route.operation, stage.selection.present, stage.capacity.word, stage.capacity.present, SHADER_SCAN_WIDTH);
    StageEntryInput input = StageEntryInput(shape, stage.prefix.present, stage.route.root_add, stage.route.sort_keys,
        stage.prefix.binding, stage.prefix.word, stage.workgroup_width, stage.textures);
    StageEntries entries = stage_entries(input.shape.operation, input.shape.selected,
        input.prefix, input.root_add, input.keys);
    ScanRoles roles = scan_roles(input.shape);
    bool single_group = entries.finish == 3 &&
        (input.shape.fixed == 0 || input.shape.count <= input.workgroup_width);
    usize additional_count = entries.sort_passes + usize(single_group) +
        usize(roles.root == ScanShader::Both) + usize(roles.tail == ScanShader::Both);
    let additional = stage_memory(additional_count * size_of<AdditionalStageShader>());
    StageWordBuffer absent = StageWordBuffer(address(), 0u64, 0u64);
    ShaderStageProduct product = ShaderStageProduct(absent, absent, absent, absent, absent, absent,
        additional.value, 0u64, 0u64, StageFinish::Absent);
    let source = input.textures;
    usize slots = texture_slots(source);
    usize offset_bytes = slots == 0u64 ? 0u64 : source.count * size_of<usize>();
    let tracking = stage_memory(offset_bytes + slots);
    address used = unsafe_address(address_bits(tracking.value) + offset_bytes);
    if (slots != 0u64) { texture_offsets(source, tracking.value); }
    TextureSampling textures = TextureSampling(source.bindings, tracking.value, used, source.declaration);
    bool complete = emit_planned_stage(product, input, entries, roles, single_group, sink, textures);
    if (complete) {
        usize index = 0u64;
        while (index < slots) {
            if (unsafe_position<u8>(unsafe_address(address_bits(used) + index)) != u8(0)) {
                sink.texture(sink.context, index);
            }
            index += 1u64;
        }
    }
    array<u8,7> scatter = "scatter";
    array<u8,6> segmented = "finish";
    array<u8,8> root_add = "root-add";
    StageFinishName name = StageFinishName(address_of(scatter[0]), 0u64);
    if (product.finish_role == StageFinish::Scatter) {
        name = StageFinishName(address_of(scatter[0]), 7u64);
    } else if (product.finish_role == StageFinish::Segmented) {
        name = StageFinishName(address_of(segmented[0]), 6u64);
    } else if (product.finish_role == StageFinish::RootAdd) {
        name = StageFinishName(address_of(root_add[0]), 8u64);
    }
    sink.complete(sink.context, address_of(product), u32(complete), name);
}


View buffer_length(Span buffers, usize index, Host host) on cpu requires nonzero(host.inspect) {
    SpanIndex source = SpanIndex(buffers, index);
    return host.inspect(Node(address_of(source), N_LENGTH_BUFFER));
}

extern "C" StageRoute stage_route(Node operation, Span buffers, Host host) on cpu
    requires nonzero(host.inspect) {
    View value = host.inspect(operation);
    ScanOperation scan = scan_operation(value);
    EntryOperation kind = scan.kind;
    u32 words = 1;
    u32 root = 0;
    if (kind == EntryOperation::Reduce || kind == EntryOperation::Scan || kind == EntryOperation::Segmented) {
        words = u32((host.inspect(value.left).a + 3u64) / 4u64);
        if (kind == EntryOperation::Scan) {
            View target = host.inspect(node_at(buffers, value.b, N_EXECUTION_BUFFER));
            bool segmented = value.second.count != 0u64;
            root = u32(segmented || value.d != 0u64 || target.a != u64(words) * 4u64);
            words += u32(segmented);
        } else if (kind == EntryOperation::Segmented) { words += 2; }
    } else if (kind == EntryOperation::CustomReduce || kind == EntryOperation::CustomScan
        || kind == EntryOperation::CustomSegmented) {
        words = u32((host.inspect(value.left).b + 3u64) / 4u64);
        if (kind == EntryOperation::CustomScan) {
            View length = buffer_length(buffers, value.a, host);
            root = u32(length.tag == 0 || length.a > u64(SHADER_SCAN_WIDTH));
            words += u32(value.second.count != 0u64);
        } else if (kind == EntryOperation::CustomSegmented) { words += 2; }
    }
    return StageRoute(kind, words, root, scan.sort_keys);
}

extern "C" GpuStageStatus gpu_stage_status(Span buffers, usize stages, u32 page_bytes, u32 cpu, Host host) on cpu
    requires nonzero(host.inspect) {
    if (cpu != 0) { return GpuStageStatus::CpuProgram; }
    if (stages != 0u64 && shader_pages_fit(buffers, page_bytes, host) == 0) { return GpuStageStatus::PageWidth; }
    return GpuStageStatus::Ready;
}

extern "C" ShaderAssemblyResult assemble_entry_shader(ShaderStageInput input, read ShaderCodeRequirements facts,
    ShaderAssemblySource source, ShaderOutput output,
    cfn<ShaderAssemblyResult,ShaderAssemblyInput,address,ShaderAssemblySource,ShaderOutput> assemble) on cpu
    requires nonzero(assemble) requires nonzero(source.locals.ir.inspect) requires nonzero(source.locals.local_type)
    requires nonzero(source.locals.next_local) requires nonzero(source.phases.load) requires nonzero(source.phases.phase)
    requires nonzero(source.textures.declaration) requires nonzero(source.scalar) requires nonzero(source.binary)
    requires nonzero(source.component) requires nonzero(output.reserve) {
    StageFeatures features = input.features;
    ShaderModuleRequest request = ShaderModuleRequest(u32(input.route.operation), input.pass.kind, input.selection.present,
        input.route.summary_words, SHADER_SCAN_WIDTH, input.pass.numeric, features.float64, features.integer8, features.integer16,
        features.acceleration, input.position_fetch, features.descriptor_indexing);
    ShaderCount capacity = input.capacity;
    if (input.pass.arguments == 0) { capacity = ShaderCount(0u64, 0, 0); }
    ShaderDomainSource domain = ShaderDomainSource(input.domain, input.prefix, input.selection,
        capacity.word, capacity.present, features.buffers.indirect, features.buffers.auxiliary,
        features.buffers.indirect + 1u64, features.buffers.indirect + 2u64, input.segment_count.binding, input.segment_count.word);
    ShaderTileLayout tile = input.tile;
    if (tile.present != 0 && input.pass.kind == EntryPass::Main) {
        tile.scratch_words = tile_scratch_bytes(tile.width, input.storage.code.parts[0],
            input.storage.register_types, source.locals.ir) / 4u64;
    }
    ShaderAssemblyInput shader = ShaderAssemblyInput(request, input.pass, domain, tile, input.paging,
        input.storage, input.operation, input.custom_kernel, input.buffers, input.textures, input.accelerations,
        input.uniform_bytes, input.publishes_summary);
    return assemble(shader, address_of(facts), source, output);
}
