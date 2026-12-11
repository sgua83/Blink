module bootstrap.function_inputs;
import bootstrap.call_execution;
import blink.windows.native_rows;

extern "C" bool application_dataset_permits(CallAccess actual, CallAccess required) on cpu {
    if (actual == CallAccess::Atomic) { return required == CallAccess::Atomic; }
    if (actual == CallAccess::Read) { return required == CallAccess::Read; }
    return actual != CallAccess::Value && required != CallAccess::Value;
}

extern "C" ApplicationDatasetCheck check_application_dataset(CallAccess actual, CallAccess required,
    address context, cfn<u32,address> resident, cfn<u32,address> initialized) on cpu
    requires nonzero(resident) requires nonzero(initialized) {
    if (!application_dataset_permits(actual, required)) { return ApplicationDatasetCheck::Access; }
    if (resident(context) == 0) { return ApplicationDatasetCheck::Residency; }
    if (required == CallAccess::Read || required == CallAccess::InOut || required == CallAccess::Atomic) {
        if (initialized(context) == 0) { return ApplicationDatasetCheck::Initialization; }
    }
    return ApplicationDatasetCheck::Complete;
}

extern "C" ApplicationInputCheck check_application_inputs(ApplicationInputCounts counts,
    address context, cfn<u32,address,usize> same_length,
    cfn<ApplicationBufferInput,address,usize> buffer,
    cfn<address,address,usize> actual_uniform, cfn<address,address,usize> required_uniform,
    cfn<u32,address,address,address> same_type) on cpu requires nonzero(same_length) requires nonzero(buffer)
    requires nonzero(actual_uniform) requires nonzero(required_uniform) requires nonzero(same_type) {
    usize index = 0u64;
    while (index < counts.lengths) {
        if (same_length(context, index) == 0) { return ApplicationInputCheck::Length; }
        index += 1u64;
    }

    index = 0u64;
    while (index < counts.buffers) {
        let entry = buffer(context, index);
        if (same_type(context, entry.required_type, entry.actual_type) == 0) {
            return ApplicationInputCheck::Type;
        }
        if (entry.required_count != ~0u64 && entry.actual_count != entry.required_count) {
            return ApplicationInputCheck::Shape;
        }
        index += 1u64;
    }

    index = 0u64;
    usize uniform = 0u64;
    while (index < counts.arguments && uniform < counts.uniforms) {
        let actual = actual_uniform(context, index);
        index += 1u64;
        if (actual == address()) { continue; }
        let required = required_uniform(context, uniform);
        if (same_type(context, required, actual) == 0) { return ApplicationInputCheck::Type; }
        uniform += 1u64;
    }
    return ApplicationInputCheck::Complete;
}

extern "C" TextureBindingChoice texture_binding(CallAccess access,TextureParameterType parameter,bool gpu) on cpu {
    if (access==CallAccess::Read) {
        return parameter.dimensions==2 ? TextureBindingChoice::Sampled2D : TextureBindingChoice::Sampled3D;
    }
    if (access==CallAccess::Write && gpu && parameter.dimensions==2 && parameter.format!=0 && parameter.array==0) {
        return TextureBindingChoice::Storage2D;
    }
    return TextureBindingChoice::Invalid;
}

extern "C" TextureBorrow texture_borrow(CallAccess access, TextureParameterType parameter,
    TextureResourceType resource) on cpu {
    if (access != resource.access) { return TextureBorrow::Access; }
    if (parameter.dimensions != resource.dimensions ||
        (parameter.format != 0 && parameter.format != resource.format)) {
        return TextureBorrow::Mismatch;
    }
    if (parameter.array != 0) { return TextureBorrow::Length; }
    return resource.count == 0 ? TextureBorrow::Match : TextureBorrow::Mismatch;
}

extern "C" TextureLength texture_length(u32 declared, u32 actual, u32 compare) on cpu {
    if (declared == 0) { return TextureLength::Empty; }
    if (compare != 0 && declared != actual) { return TextureLength::Mismatch; }
    return TextureLength::Match;
}

// Stage length and partition start precede the logical dataset lengths.
extern "C" u32 uniform_bytes(u32 buffers) on cpu {
    return 8 + 4 * buffers;
}

u32 align_uniform(u32 bytes, u32 alignment) on cpu {
    return (bytes + alignment - 1) & ~(alignment - 1);
}

extern "C" DomainBytes layout_uniforms(u32 buffers, address uniforms, usize count, usize stride,
    usize size_offset, usize align_offset, u32 texture_row_widths, u32 limit, address context,
    cfn<void,address,usize,u32> place) on cpu
    requires nonzero(place) {
    u32 bytes = uniform_bytes(buffers);
    usize index = 0u64;
    while (index < count) {
        usize base = address_bits(uniforms) + index * stride;
        u32 size = unsafe_position<u32>(unsafe_address(base + size_offset));
        u32 alignment = unsafe_position<u32>(unsafe_address(base + align_offset));
        u32 offset = align_uniform(bytes, alignment);
        place(context, index, offset);
        bytes = offset + size;
        index += 1u64;
    }
    bytes = align_uniform(bytes, 4) + 4 * texture_row_widths;
    return DomainBytes(bytes, bytes > limit);
}

extern "C" Parameter parameter_form_with_texture(address source,codec.value_format::Host types,u32 texture) on cpu
    requires nonzero(types.type_name) {
    if (codec.value_format::source_basic_kind(source,types) == codec.value_format::SourceBasicKind::Acceleration) {
        return Parameter::Acceleration;
    }
    if (texture != 0) { return Parameter::Texture; }
    let value = types.type_name(source);
    if (value.dataset != 0) { return Parameter::Dataset; }
    return value.tile != 0 ? Parameter::Tile : Parameter::Ordinary;
}

extern "C" Parameter parameter_form(address source,codec.value_format::Host types) on cpu
    requires nonzero(types.type_name) requires nonzero(types.argument) {
    let texture = codec.value_format::source_texture(source,1,types);
    return parameter_form_with_texture(source,types,u32(texture.kind != codec.value_format::SourceTextureKind::Missing));
}

extern "C" bool domain_result(u32 unit, usize arguments, u32 dataset, u32 tile, u32 view) on cpu {
    return unit != 0 && arguments == 0u64 && (dataset | tile | view) == 0;
}

extern "C" DomainParameter domain_parameter(address source,codec.value_format::Host types,CallAccess access) on cpu
    requires nonzero(types.type_name) requires nonzero(types.argument) {
    Parameter form = parameter_form(source,types);
    if (form == Parameter::Dataset) {
        return DomainParameter(form, access != CallAccess::Value ? DomainLayout::Accept : DomainLayout::Reject);
    }
    if (form == Parameter::Texture || form == Parameter::Acceleration) {
        return DomainParameter(form, DomainLayout::Accept);
    }
    return DomainParameter(form, access == CallAccess::Value ? DomainLayout::PlainLayout : DomainLayout::Reject);
}

DomainBinding domain_binding(Parameter form, CallAccess access, u32 gpu, u32 qualified) on cpu {
    if (form == Parameter::Texture) {
        return DomainBinding(DomainAccessError::None, 0);
    }
    if (form == Parameter::Acceleration) {
        return DomainBinding(access == CallAccess::Read && gpu != 0 ?
            DomainAccessError::None : DomainAccessError::Acceleration, 0);
    }
    DomainAccessError error = DomainAccessError::None;
    if (form == Parameter::Dataset) {
        if (qualified == 0 && access == CallAccess::Value) { error = DomainAccessError::Dataset; }
        u32 view_check = access != CallAccess::Read && access != CallAccess::InOut ? 1 : 0;
        return DomainBinding(error, view_check);
    }
    if (qualified == 0 && access != CallAccess::Value) { error = DomainAccessError::Uniform; }
    return DomainBinding(error, 1);
}

DomainWorkKind domain_access_error(DomainAccessError error) on cpu {
    if (error == DomainAccessError::Acceleration) { return DomainWorkKind::AccelerationAccess; }
    if (error == DomainAccessError::Dataset) { return DomainWorkKind::DatasetAccess; }
    return DomainWorkKind::UniformAccess;
}

DomainWorkKind domain_storage_error(DomainWork work, address context,
    cfn<u32,address,DomainQuery> ensures memory(read) query, u32 resolved) on cpu
    requires nonzero(query) {
    if (resolved != 0 && query(context, DomainQuery::Owns) != 0) { return DomainWorkKind::Owned; }
    if (work.binding.view_check != 0 && query(context, DomainQuery::Views) != 0) { return DomainWorkKind::Views; }
    if (work.binding.access_error != DomainAccessError::None) { return domain_access_error(work.binding.access_error); }
    return DomainWorkKind::Done;
}

extern "C" DomainWork domain_parameters(DomainWork previous,usize count,u32 gpu,address context,
    cfn<DomainInputFields,address,usize> inspect,
    cfn<u32,address,DomainQuery> ensures memory(read) query,
    cfn<void,address,usize,DomainPlace> place,
    codec.value_format::Host types) on cpu requires nonzero(inspect) requires nonzero(query) requires nonzero(place)
    requires nonzero(types.type_name) requires nonzero(types.argument) {
    DomainWork work = previous;
    usize index = work.index;
    u32 resolved = work.kind == DomainWorkKind::Resolve ? 1 : 0;
    if (work.kind == DomainWorkKind::Texture || work.kind == DomainWorkKind::Dataset) { index += 1u64; }
    while (index < count) {
        if (resolved == 0) {
            DomainInputFields input = inspect(context, index);
            Parameter form = input.bound != 0 ? input.form : parameter_form(input.source,types);
            DomainBinding binding = domain_binding(form, input.access, gpu, input.bound);
            work = DomainWork(index, DomainWorkKind::Resolve, binding, form, 0);
            if (form == Parameter::Texture || form == Parameter::Acceleration) {
                if (binding.access_error != DomainAccessError::None) {
                    work.kind = domain_access_error(binding.access_error);
                    return work;
                }
                if (form == Parameter::Texture) {
                    place(context, index, DomainPlace::Texture);
                    work.kind = DomainWorkKind::Texture;
                    return work;
                }
                place(context, index, DomainPlace::Acceleration);
                index += 1u64;
                continue;
            }
            if (input.layout == 0) { return work; }
        }
        DomainWorkKind error = domain_storage_error(work, context, query, resolved);
        if (error != DomainWorkKind::Done) {
            work.kind = error;
            return work;
        }
        if (work.form == Parameter::Dataset) {
            work.kind = DomainWorkKind::Dataset;
            u32 size = query(context, DomainQuery::Size);
            work.stride = align_uniform(size, query(context, DomainQuery::Alignment));
            return work;
        }
        place(context, index, DomainPlace::Uniform);
        resolved = 0;
        index += 1u64;
    }
    work.kind = DomainWorkKind::Done;
    return work;
}

extern "C" DomainStage domain_contracts(u32 parallel, address context,
    cfn<void,address> declaration, cfn<void,address> inherit) on cpu
    requires nonzero(declaration) requires nonzero(inherit) {
    if (parallel != 0) {
        inherit(context);
        return DomainStage::Parallel;
    }
    declaration(context);
    return DomainStage::Declaration;
}

extern "C" DomainFinish domain_finish(usize stages, address calls, usize call_count, usize call_stride,
    usize stage_offset, u32 standalone, address context,
    cfn<bool,address,usize> guarantees, cfn<void,address,usize> tail) on cpu
    requires nonzero(guarantees) requires nonzero(tail) {
    if (!guarantees(context, stages)) { return DomainFinish::Error; }
    usize start = call_count == 0u64 ? 0u64 : unsafe_position<usize>(
        unsafe_address(address_bits(calls) + (call_count - 1u64) * call_stride + stage_offset));
    tail(context, start);
    if (standalone != 0 && call_count != 0u64) { return DomainFinish::RequiresModule; }
    return DomainFinish::Complete;
}

Dataset dataset_form(u32 ordinary_cpu,u32 by_value) on cpu {
    if (ordinary_cpu == 0) { return Dataset::Device; }
    if (by_value != 0) { return Dataset::Owned; }
    return Dataset::Borrowed;
}

ValueForm value_form(Mode mode,u32 read,u32 atomic,u32 by_value,u32 owned) on cpu {
    if (read != 0 && owned != 0) { return ValueForm::OwnedRead; }
    if (atomic != 0 && mode.application == 0) { return ValueForm::AtomicParameter; }
    if (by_value == 0) { return ValueForm::Reference; }
    return ValueForm::Value;
}

PlaceForm place_form(Mode mode,u32 read) on cpu {
    if (mode.application != 0) {
        if (mode.c_abi != 0) { return PlaceForm::CAbi; }
        return PlaceForm::Native;
    }
    if (read != 0) { return PlaceForm::LocalRead; }
    return PlaceForm::LocalWrite;
}

Reference reference_body(Mode mode,u32 reads,u32 atomic,u32 inout,u32 owns) on cpu {
    if (atomic != 0) { return Reference(reads, RefBody::Atomic); }
    if (owns != 0) {
        if (inout != 0) { return Reference(reads, RefBody::OwnedInOut); }
        return Reference(reads, RefBody::OwnedOutput);
    }
    if (reads != 0 && mode.application != 0) { return Reference(reads, RefBody::ReadContent); }
    return Reference(reads, RefBody::Empty);
}

extern "C" ReferenceLayout reference_layout(ReferenceFacts facts,usize components,u32 c_abi) on cpu {
    if (c_abi != 0) { return ReferenceLayout(ReferenceForm::Whole,1u64); }
    if (components == 0u64) { return ReferenceLayout(ReferenceForm::Empty,0u64); }
    if (components > 1u64 && facts.array == 0 && facts.record == 0
        && facts.view == 0 && facts.dataset == 0 && facts.variant == 0 && facts.enumeration == 0) {
        return ReferenceLayout(ReferenceForm::Split,components);
    }
    return ReferenceLayout(ReferenceForm::Whole,1u64);
}

extern "C" ProgramNeed prepare_program_input(inout u32 phase,address source,codec.value_format::Host types,
    u32 texture) on cpu
    requires nonzero(types.type_name) {
    if(phase==0) {
        phase=1;
        if(types.type_name(source).dataset!=0) { return ProgramNeed::Buffer; }
    }
    if(phase==1) {
        phase=2;
        if (codec.value_format::source_basic_kind(source,types) == codec.value_format::SourceBasicKind::Acceleration) {
            return ProgramNeed::Acceleration;
        }
    }
    if(phase==2) {
        phase=3;
        if(texture!=0) { return ProgramNeed::Texture; }
    }
    return ProgramNeed::Done;
}

extern "C" BindingNeed prepare_bindings(inout BindingCursor cursor,Mode mode,u64 count,address context,
    cfn<address,address,u64> ensures memory(read) parameter,
    cfn<u32,address,BindingAction,BindingCursor> apply,
    codec.value_format::Host types) on cpu requires nonzero(parameter) requires nonzero(apply)
    requires nonzero(types.type_name) requires nonzero(types.argument) {
    if(cursor.phase==0) {
        if(mode.application!=0&&apply(context,BindingAction::Frame,cursor)==0) { return BindingNeed::Failed; }
        apply(context,BindingAction::Calls,cursor);
        if(mode.cooperative!=0) { apply(context,BindingAction::Cooperative,cursor); }
        cursor.phase=1;
    }
    if(cursor.phase==2) {
        apply(context,BindingAction::Bind,cursor);
        cursor.data+=1u64;
        cursor.index+=1u64;
        cursor.phase=1;
    }
    if(cursor.phase==3) {
        if(cursor.form==Parameter::Tile) {
            apply(context,BindingAction::Tile,cursor);
            cursor.index+=1u64;
            cursor.phase=1;
        } else {
            cursor.phase=4;
            return BindingNeed::Ordinary;
        }
    }
    if(cursor.phase==4) {
        cursor.index+=1u64;
        cursor.phase=1;
    }
    if(cursor.phase==1) {
        while(cursor.index<count) {
            cursor.form=parameter_form(parameter(context,cursor.index),types);
            if(cursor.form==Parameter::Acceleration) {
                apply(context,BindingAction::Acceleration,cursor);
                apply(context,BindingAction::Bind,cursor);
                cursor.acceleration+=1u64;
            } else if(cursor.form==Parameter::Texture) {
                apply(context,BindingAction::Texture,cursor);
                apply(context,BindingAction::Bind,cursor);
                cursor.texture+=1u64;
            } else if(cursor.form==Parameter::Dataset) {
                cursor.phase=2;
                return BindingNeed::Dataset;
            } else {
                cursor.phase=3;
                return BindingNeed::Type;
            }
            cursor.index+=1u64;
        }
        cursor.phase=5;
        return BindingNeed::Elements;
    }
    if(cursor.phase==5) {
        apply(context,BindingAction::BindElements,cursor);
        u64 index=0u64;
        while(index<count) {
            cursor.index=index;
            apply(context,BindingAction::Resources,cursor);
            index+=1u64;
        }
        cursor.phase=6;
        return BindingNeed::Resolve;
    }
    if(cursor.phase==6) {
        cursor.phase=7;
        return BindingNeed::Assume;
    }
    if(cursor.phase==7) {
        apply(context,BindingAction::Arrays,cursor);
        cursor.phase=8;
        return BindingNeed::Outputs;
    }
    if(mode.application!=0&&mode.c_abi==0&&apply(context,BindingAction::Completions,cursor)==0) {
        return BindingNeed::Failed;
    }
    return BindingNeed::Done;
}

extern "C" u32 prepare_dataset(DatasetFacts facts,u32 resumed,address context,cfn<u64,address,DatasetAction,u64> apply) on cpu
    requires nonzero(apply) {
    let role=dataset_form(facts.ordinary_cpu,facts.by_value);
    if(role==Dataset::Device) {
        apply(context,DatasetAction::Access,0u64);
        if(facts.inout!=0) {
            let count=apply(context,DatasetAction::Components,0u64);
            u64 index=0u64;
            while(index<count) {
                apply(context,DatasetAction::Initialize,index);
                index+=1u64;
            }
        }
        apply(context,DatasetAction::Device,0u64);
        return 1;
    }
    if(resumed==0) {
        if(role==Dataset::Borrowed) { apply(context,DatasetAction::Layout,0u64); }
        return 0;
    }
    if(role==Dataset::Owned) {
        apply(context,DatasetAction::OwnedAbi,0u64);
        apply(context,DatasetAction::Rebound,0u64);
        apply(context,DatasetAction::Owned,0u64);
    } else {
        apply(context,DatasetAction::BorrowedAbi,0u64);
        apply(context,DatasetAction::Borrowed,0u64);
    }
    return 1;
}

extern "C" OrdinaryNeed prepare_ordinary(u32 previous,Mode mode,CallAccess access,OrdinaryFacts facts,address context,
    cfn<void,address,OrdinaryAction,u64,ReferenceForm> apply) on cpu requires nonzero(apply) {
    let empty=ReferenceForm::Empty;
    let form=value_form(mode,access==CallAccess::Read ? 1 : 0,access==CallAccess::Atomic ? 1 : 0,access==CallAccess::Value ? 1 : 0,facts.owned);
    if(previous==1) {
        if(form==ValueForm::OwnedRead) { apply(context,OrdinaryAction::Borrow,0u64,empty); }
        apply(context,OrdinaryAction::Residency,0u64,empty);
        apply(context,OrdinaryAction::OwnedValue,0u64,empty);
        return OrdinaryNeed::Done;
    }
    if(previous==2) {
        if(access==CallAccess::InOut) { apply(context,OrdinaryAction::Residency,0u64,empty); }
        apply(context,OrdinaryAction::OwnedReference,0u64,empty);
        return OrdinaryNeed::Done;
    }
    if(form==ValueForm::AtomicParameter) {
        apply(context,OrdinaryAction::AtomicParameter,0u64,empty);
        return OrdinaryNeed::Done;
    }
    if(form!=ValueForm::Reference) {
        u64 index=0u64;
        while(index<facts.components) {
            apply(context,OrdinaryAction::Register,index,empty);
            index+=1u64;
        }
        if(form==ValueForm::OwnedRead||mode.application!=0) { apply(context,OrdinaryAction::ValueAbi,0u64,empty); }
        apply(context,OrdinaryAction::Value,0u64,empty);
        if(facts.owned!=0) { return OrdinaryNeed::Incoming; }
        apply(context,OrdinaryAction::PlainValue,0u64,empty);
        return OrdinaryNeed::Done;
    }

    let placement=place_form(mode,access==CallAccess::Read ? 1 : 0);
    if(placement==PlaceForm::LocalRead) {
        apply(context,OrdinaryAction::LocalRead,0u64,empty);
    } else if(placement==PlaceForm::LocalWrite) {
        apply(context,OrdinaryAction::LocalWrite,0u64,empty);
    } else {
        apply(context,OrdinaryAction::Origin,0u64,empty);
        let layout=reference_layout(facts.reference,facts.components,mode.c_abi);
        if(layout.form==ReferenceForm::Whole) {
            apply(context,OrdinaryAction::ReferenceWhole,0u64,layout.form);
        }
        if(layout.form!=ReferenceForm::Empty) {
            let each=layout.form==ReferenceForm::Whole ? OrdinaryAction::ReferenceWord : OrdinaryAction::ReferenceSplit;
            u64 index=0u64;
            while(index<facts.components) {
                apply(context,each,index,layout.form);
                index+=1u64;
            }
        }
        apply(context,OrdinaryAction::ReferencePlace,0u64,layout.form);
    }
    let decision=reference_body(mode,(access==CallAccess::Read||access==CallAccess::InOut||access==CallAccess::Atomic) ? 1 : 0,
        access==CallAccess::Atomic ? 1 : 0,access==CallAccess::InOut ? 1 : 0,facts.owned);
    if(decision.initialize!=0) { apply(context,OrdinaryAction::Initialize,0u64,empty); }
    if(decision.body==RefBody::Atomic) {
        apply(context,OrdinaryAction::AtomicReference,0u64,empty);
        return OrdinaryNeed::Done;
    }
    if(decision.body==RefBody::OwnedInOut||decision.body==RefBody::OwnedOutput) {
        apply(context,OrdinaryAction::ReferenceType,0u64,empty);
        u64 index=0u64;
        while(index<facts.components) {
            apply(context,OrdinaryAction::Register,index,empty);
            index+=1u64;
        }
        let proof=decision.body==RefBody::OwnedInOut ? OrdinaryAction::ContentProof : OrdinaryAction::EmptyProof;
        apply(context,proof,0u64,empty);
        apply(context,OrdinaryAction::TemplateValue,0u64,empty);
        return OrdinaryNeed::Template;
    }
    let proof=decision.body==RefBody::ReadContent ? OrdinaryAction::ContentProof : OrdinaryAction::EmptyProof;
    apply(context,proof,0u64,empty);
    apply(context,OrdinaryAction::Reference,0u64,empty);
    return OrdinaryNeed::Done;
}

extern "C" u32 prepare_completions(u64 first,address rows,usize count,address context,
    cfn<u32,address,usize,CompletionSource,u64,u64> publish) on cpu
    requires nonzero(publish) {
    usize index=0u64;
    while(index<count) {
        let row=unsafe_position<CompletionFacts>(unsafe_address(address_bits(rows)+index*size_of<CompletionFacts>()));
        if(row.nested!=0) {
            if(publish(context,index,CompletionSource::Returned,first+2u64*row.parent,row.component)==0) { return 0; }
        } else if(publish(context,index,CompletionSource::Input,row.input,0u64)==0) {
            return 0;
        }
        index+=1u64;
    }
    return 1;
}
extern "C" void prepare_return(u32 application,u32 c_abi,u32 has_result,address context,cfn<u32,address,ReturnAction> apply) on cpu
    requires nonzero(apply) {
    if(application!=0&&c_abi==0&&has_result!=0&&apply(context,ReturnAction::Inspect)!=0) {
        apply(context,ReturnAction::Publish);
    }
}

extern "C" ApplicationParameterInput prepare_application_dataset(CallAccess access, u8 root_scalar, address context,
    cfn<u32,address> frame,
    cfn<usize,address,u8> register,
    cfn<usize,address> scope) on cpu
    requires nonzero(frame) requires nonzero(register) requires nonzero(scope) {
    u32 owned = access == CallAccess::Value ? 1 : 0;
    if (owned != 0 && frame(context) == 0) {
        return ApplicationParameterInput(0u64, 0u64, 0u64, access, 0, 0);
    }
    usize root = register(context, root_scalar);
    usize length = register(context, u8(1));
    usize out_scope = 0u64;
    u32 output = 0;
    if (access == CallAccess::Write) {
        out_scope = scope(context);
        output = 1;
    }
    return ApplicationParameterInput(root, length, out_scope, owned != 0 ? CallAccess::InOut : access, owned, output);
}

extern "C" DatasetParameterRegisters dataset_parameter_registers(usize root, usize length, u32 borrowed,
    address components, usize stride, usize scalar_offset,
    address context, cfn<usize,address,u8> register) on cpu requires nonzero(register) {
    usize stride_word = 2u64;
    usize offset_word = 3u64;
    if (borrowed == 0) {
        return DatasetParameterRegisters(array<usize,4>(root,length,0u64,0u64), 2, stride_word, offset_word);
    }
    u8 stride_scalar = unsafe_position<u8>(unsafe_address(address_bits(components) + stride_word * stride + scalar_offset));
    u8 offset_scalar = unsafe_position<u8>(unsafe_address(address_bits(components) + offset_word * stride + scalar_offset));
    usize stride_reg = register(context, stride_scalar);
    usize offset_reg = register(context, offset_scalar);
    return DatasetParameterRegisters(array<usize,4>(root,length,stride_reg,offset_reg), 4, stride_word, offset_word);
}

extern "C" void select_input_storage(address context, cfn<InputValueKind,address> next,
    cfn<bool,address> ensures memory(read) needs_place,
    cfn<void,address,InputStorage> select) on cpu
    requires nonzero(next) requires nonzero(needs_place) requires nonzero(select) {
    InputValueKind kind = next(context);
    while (kind != InputValueKind::End) {
        if (kind == InputValueKind::Array) {
            select(context, InputStorage::ArrayParameter);
        } else if (kind == InputValueKind::Value && needs_place(context)) {
            select(context, InputStorage::Parameter);
        }
        kind = next(context);
    }
}

extern "C" void materialize_local_value(usize first_slot, usize slots, address registers,
    usize register_count, address context, cfn<void,address,usize,usize> store) on cpu
    requires nonzero(store) {
    usize count = min(slots, register_count);
    usize index = 0u64;
    while (index < count) {
        address register_at = unsafe_address(address_bits(registers) + index * size_of<usize>());
        store(context, first_slot + index, unsafe_position<usize>(register_at));
        index += 1u64;
    }
}

u32 contract_path_byte(address text,usize at) on cpu {
    return u32(unsafe_position<u8>(unsafe_address(address_bits(text)+at)));
}

usize contract_path_name_end(address text,usize length,usize start) on cpu {
    usize at=start;
    while(at<length) {
        let byte=contract_path_byte(text,at);
        if(byte==46 || byte==91){break;}
        at+=1u64;
    }
    return at;
}

void append_contract_path_part(inout Rows storage, ContractPathPart part) on cpu {
    if (!reserve_one(storage, size_of<ContractPathPart>())) { abort_memory(); }
    let position = unsafe_address(address_bits(storage.data) + storage.count * size_of<ContractPathPart>());
    unsafe_position<ContractPathPart>(position) = part;
    storage.count += 1u64;
}

ContractPathPart contract_path_part(address parts, usize index) on cpu {
    return unsafe_position<ContractPathPart>(unsafe_address(address_bits(parts)+index*size_of<ContractPathPart>()));
}

extern "C" ContractPathInfo read_contract_path(address text,usize length) on cpu {
    let root = contract_path_name_end(text,length,0u64);
    usize at = root;
    Rows storage = empty_rows();
    usize first_member=~0u64;
    while(at<length) {
        if(contract_path_byte(text,at)==46) {
            let begin=at+1u64;
            if (first_member == ~0u64) { first_member = begin; }
            at=contract_path_name_end(text,length,begin);
            append_contract_path_part(storage,ContractPathPart(begin,at,ContractPathKind::Field));
        } else if(length-at>=3u64 && contract_path_byte(text,at+1u64)==42 && contract_path_byte(text,at+2u64)==93) {
            append_contract_path_part(storage,ContractPathPart(at,at+3u64,ContractPathKind::Elements));
            at+=3u64;
        } else {
            append_contract_path_part(storage,ContractPathPart(at,length,ContractPathKind::Invalid));
            at=length;
        }
    }
    return ContractPathInfo(storage.data,storage.count,root,first_member);
}

extern "C" void release_contract_path(address parts) on cpu { free_bytes(parts); }

usize find_contract_path_kind(address parts, usize count, usize start, ContractPathKind kind) on cpu {
    usize index = start;
    while (index < count) {
        if (contract_path_part(parts,index).kind == kind) { return index; }
        index += 1u64;
    }
    return count;
}

extern "C" ContractPathRange next_contract_member(address parts, usize count, usize start, usize length) on cpu {
    let first = find_contract_path_kind(parts,count,start,ContractPathKind::Field);
    if (first == count) { return ContractPathRange(count,length,length,0); }
    let next = find_contract_path_kind(parts,count,first+1u64,ContractPathKind::Field);
    let begin = contract_path_part(parts,first).begin;
    let end = next == count ? length : contract_path_part(parts,next).begin-1u64;
    return ContractPathRange(next,begin,end,1);
}

extern "C" ContractPathRange next_contract_level(address parts, usize count, usize start) on cpu {
    if (start > count) { return ContractPathRange(start,count,count,0); }
    let end = find_contract_path_kind(parts,count,start,ContractPathKind::Elements);
    return ContractPathRange(end+1u64,start,end,1);
}

extern "C" u32 contract_path_is_length(address text, address parts, usize count) on cpu {
    if (count != 1u64) { return 0; }
    let part = contract_path_part(parts,0u64);
    if (part.kind != ContractPathKind::Field || part.end-part.begin != 6u64) { return 0; }
    array<u8,6> length = "length";
    for (index in 0..6) {
        if (contract_path_byte(text,part.begin+u64(index)) != u32(length[index])) { return 0; }
    }
    return 1;
}

extern "C" usize skip_initial_contract_elements(address parts, usize count) on cpu {
    return count != 0u64 && contract_path_part(parts,0u64).kind == ContractPathKind::Elements ? 1u64 : 0u64;
}

struct RootLengthPair { usize left; usize right; };

bool root_length_pair_less(RootLengthPair a, RootLengthPair b) on cpu {
    return a.left != b.left ? a.left < b.left : a.right < b.right;
}

address root_length_pair_at(address pairs, usize index) on cpu {
    return unsafe_address(address_bits(pairs) + index * size_of<RootLengthPair>());
}

void sift_down_root_length_pair(address pairs, usize start, usize end) on cpu {
    usize root = start;
    while (root * 2u64 + 1u64 < end) {
        usize child = root * 2u64 + 1u64;
        if (child + 1u64 < end && root_length_pair_less(
            unsafe_position<RootLengthPair>(root_length_pair_at(pairs, child)),
            unsafe_position<RootLengthPair>(root_length_pair_at(pairs, child + 1u64)))) {
            child += 1u64;
        }
        let parent_value = unsafe_position<RootLengthPair>(root_length_pair_at(pairs, root));
        let child_value = unsafe_position<RootLengthPair>(root_length_pair_at(pairs, child));
        if (!root_length_pair_less(parent_value, child_value)) { return; }
        unsafe_position<RootLengthPair>(root_length_pair_at(pairs, root)) = child_value;
        unsafe_position<RootLengthPair>(root_length_pair_at(pairs, child)) = parent_value;
        root = child;
    }
}

void sort_root_length_pairs(address pairs, usize count) on cpu {
    if (count < 2u64) { return; }
    usize start = count / 2u64;
    while (start > 0u64) {
        start -= 1u64;
        sift_down_root_length_pair(pairs, start, count);
    }
    usize end = count;
    while (end > 1u64) {
        end -= 1u64;
        let first = unsafe_position<RootLengthPair>(pairs);
        let last = unsafe_position<RootLengthPair>(root_length_pair_at(pairs, end));
        unsafe_position<RootLengthPair>(pairs) = last;
        unsafe_position<RootLengthPair>(root_length_pair_at(pairs, end)) = first;
        sift_down_root_length_pair(pairs, 0u64, end);
    }
}

extern "C" RootLengthFailure collect_root_lengths(usize count, address context,
    cfn<RootLengthInput,address,usize> read, cfn<void,address,usize,usize> publish) on cpu
    requires nonzero(read) requires nonzero(publish) {
    Rows pairs = empty_rows();
    usize index = 0u64;
    while (index < count) {
        let input = read(context,index);
        if (input.state != RootLengthState::Other) {
            if (input.state != RootLengthState::Pair) {
                free_bytes(pairs.data);
                return RootLengthFailure(index,input.state);
            }
            if (!reserve_one(pairs, size_of<RootLengthPair>())) { abort_memory(); }
            let pair = RootLengthPair(min(input.left,input.right),max(input.left,input.right));
            unsafe_position<RootLengthPair>(root_length_pair_at(pairs.data, pairs.count)) = pair;
            pairs.count += 1u64;
        }
        index += 1u64;
    }
    if (pairs.count != 0u64) {
        sort_root_length_pairs(pairs.data, pairs.count);
        RootLengthPair previous = unsafe_position<RootLengthPair>(pairs.data);
        publish(context,previous.left,previous.right);
        index = 1u64;
        while (index < pairs.count) {
            let pair = unsafe_position<RootLengthPair>(root_length_pair_at(pairs.data, index));
            if (pair.left != previous.left || pair.right != previous.right) {
                publish(context,pair.left,pair.right);
                previous = pair;
            }
            index += 1u64;
        }
        free_bytes(pairs.data);
    }
    return RootLengthFailure(0u64,RootLengthState::Other);
}
