module bootstrap.native_model;
import blink.windows.native_rows;
import codec.builtin_type;

u32 component_word(address list, usize index, ComponentLayout layout) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(list) + index * layout.stride + layout.word));
}

u32 component_size(address list, usize index, ComponentLayout layout) on cpu {
    u8 scalar = unsafe_position<u8>(unsafe_address(address_bits(list) + index * layout.stride + layout.scalar));
    return scalar_storage_bits(u32(scalar)) / 8;
}

usize read_register(address regs, usize index) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(regs) + index * size_of<usize>()));
}

void write_register(address regs, usize index, usize value) on cpu {
    unsafe_position<usize>(unsafe_address(address_bits(regs) + index * size_of<usize>())) = value;
}

void push_address(inout Rows work, address value) on cpu {
    if (!reserve_one(work, size_of<address>())) { abort_memory(); }
    unsafe_position<address>(unsafe_address(address_bits(work.data) + work.count * size_of<address>())) = value;
    work.count += 1u64;
}

void ensure_register_rows(inout Rows rows, usize needed) on cpu {
    if (needed <= rows.capacity) { return; }
    if (needed > 0xffffffffffffffffu64 / size_of<usize>()) { abort_memory(); }
    address next = alloc_bytes(needed * size_of<usize>());
    if (rows.data != address()) { free_bytes(rows.data); }
    rows.data = next;
    rows.capacity = needed;
}

void rebind_dataset(address value, usize root_reg, usize length_reg, ModelRebind mode,
    cfn<void,RebindAction,address,usize,usize> apply) on cpu requires nonzero(apply)
{
    apply(RebindAction::SetDatasetLength, value, length_reg, 0u64);
    if (mode == ModelRebind::Moved) {
        apply(RebindAction::MoveDatasetRoot, value, root_reg, 0u64);
        apply(RebindAction::ClearDatasetPlace, value, 0u64, 0u64);
        apply(RebindAction::CaptureDatasetLength, value, 0u64, 0u64);
        return;
    }
    apply(RebindAction::SetDatasetRoot, value, root_reg, 0u64);
    if (mode == ModelRebind::Projected) {
        apply(RebindAction::ClearDatasetPlace, value, 0u64, 0u64);
        apply(RebindAction::ClearDatasetInit, value, 0u64, 0u64);
    } else {
        apply(RebindAction::CaptureDatasetRoot, value, 0u64, 0u64);
        apply(RebindAction::CaptureDatasetLength, value, 0u64, 0u64);
    }
}

usize projected_register(TypePart part, address part_components, address parent_components,
    usize parent_count, address parent_regs, usize index, ComponentLayout layout) on cpu
{
    u32 word = part.offset + component_word(part_components, index, layout);
    usize selected = 0u64;
    while (selected < parent_count) {
        u32 base = component_word(parent_components, selected, layout);
        u32 size = component_size(parent_components, selected, layout);
        if (base <= word && word < base + size) { break; }
        selected += 1u64;
    }
    return read_register(parent_regs, selected);
}

extern "C" void rebind_model(address value, address registers, usize register_count, ModelRebind mode,
    ComponentLayout layout, FieldHost fields,
    cfn<ModelNode,address> inspect,
    cfn<address,address,address> components,
    cfn<void,RebindAction,address,usize,usize> apply) on cpu
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part)
    requires nonzero(inspect) requires nonzero(components) requires nonzero(apply)
{
    ModelNode root_node = inspect(value);
    if (root_node.kind == NativeModelKind::Unit) { return; }
    if (root_node.kind == NativeModelKind::Dataset) {
        rebind_dataset(value, read_register(registers, 0u64), read_register(registers, 1u64), mode, apply);
        return;
    }
    apply(RebindAction::SetValueRegs, value, address_bits(registers), register_count);
    if (root_node.kind != NativeModelKind::Owned) { return; }
    apply(RebindAction::ClearOwnerPlace, value, 0u64, 0u64);
    if (mode == ModelRebind::Storage) { return; }

    Rows work = empty_rows();
    Rows scratch = empty_rows();
    usize empty_reg = 0u64;
    push_address(work, value);
    while (work.count != 0u64) {
        work.count -= 1u64;
        address owner = unsafe_position<address>(unsafe_address(address_bits(work.data) + work.count * size_of<address>()));
        ModelNode parent_node = inspect(owner);
        let shape = fields.types.inspect(parent_node.ty);
        usize parent_count = 0u64;
        address parent_components = components(parent_node.ty, address_of(parent_count));
        usize push_start = work.count;
        usize index = 0u64;
        while (index < parent_node.payload_count) {
            address child = unsafe_position<address>(unsafe_address(address_bits(parent_node.payloads) + index * size_of<address>()));
            if (child != address()) {
                NativeModelKind kind = inspect(child).kind;
                if (kind != NativeModelKind::Unit) {
                    TypePart part = shape.variants != 0u64
                        ? TypePart(fields.types.child(parent_node.ty, Child::Variant, index), shape.alignment)
                        : fields.part(parent_node.ty, index);
                    usize part_count = 0u64;
                    address part_components = components(part.value, address_of(part_count));
                    if (kind == NativeModelKind::Dataset) {
                        usize r0 = projected_register(part, part_components, parent_components, parent_count, parent_node.regs, 0u64, layout);
                        usize r1 = projected_register(part, part_components, parent_components, parent_count, parent_node.regs, 1u64, layout);
                        rebind_dataset(child, r0, r1, mode, apply);
                    } else {
                        if (kind == NativeModelKind::Owned) { apply(RebindAction::ClearOwnerPlace, child, 0u64, 0u64); }
                        ensure_register_rows(scratch, part_count);
                        usize field = 0u64;
                        while (field < part_count) {
                            usize reg = projected_register(part, part_components, parent_components, parent_count, parent_node.regs, field, layout);
                            write_register(scratch.data, field, reg);
                            field += 1u64;
                        }
                        address reg_ptr = scratch.data == address() ? address_of(empty_reg) : scratch.data;
                        apply(RebindAction::SetValueRegs, child, address_bits(reg_ptr), part_count);
                        if (kind == NativeModelKind::Owned) { push_address(work, child); }
                    }
                }
            }
            index += 1u64;
        }
        usize left = push_start;
        usize right = work.count;
        while (left + 1u64 < right) {
            right -= 1u64;
            address a = unsafe_address(address_bits(work.data) + left * size_of<address>());
            address b = unsafe_address(address_bits(work.data) + right * size_of<address>());
            address tmp = unsafe_position<address>(a);
            unsafe_position<address>(a) = unsafe_position<address>(b);
            unsafe_position<address>(b) = tmp;
            left += 1u64;
        }
    }
    if (scratch.data != address()) { free_bytes(scratch.data); }
    if (work.data != address()) { free_bytes(work.data); }
}

struct TranslatePair { address value; address model; };

void push_translate(inout Rows work, TranslatePair item) on cpu {
    if (!reserve_one(work, size_of<TranslatePair>())) { abort_memory(); }
    unsafe_position<TranslatePair>(unsafe_address(address_bits(work.data) + work.count * size_of<TranslatePair>())) = item;
    work.count += 1u64;
}

extern "C" void translate_model(address value, address model, Translation context,
    cfn<ModelNode,address> inspect,
    cfn<void,TranslateAction,address,address,Translation> apply) on cpu
    requires nonzero(inspect) requires nonzero(apply)
{
    Rows work = empty_rows();
    push_translate(work, TranslatePair(value, model));
    while (work.count != 0u64) {
        work.count -= 1u64;
        TranslatePair cur = unsafe_position<TranslatePair>(unsafe_address(address_bits(work.data) + work.count * size_of<TranslatePair>()));
        ModelNode val = inspect(cur.value);
        bool has_model = cur.model != address();
        if (val.kind == NativeModelKind::Unit) { continue; }
        ModelNode src = val;
        if (has_model) {
            src = inspect(cur.model);
            if (src.kind != val.kind) { continue; }
        }
        if (val.kind == NativeModelKind::Dataset) {
            apply(TranslateAction::BindDataset, cur.value, cur.model, context);
            apply(context.element_residency != 0 ? TranslateAction::ElementResidency : TranslateAction::Residency, cur.value, cur.model, context);
            apply(TranslateAction::Prefixes, cur.value, cur.model, context);
            if (has_model) { apply(TranslateAction::CopyCount, cur.value, cur.model, context); }
            apply(TranslateAction::Elements, cur.value, cur.model, context);
            continue;
        }
        apply(TranslateAction::BindValue, cur.value, cur.model, context);
        if (val.kind != NativeModelKind::Owned) { continue; }
        usize count = min(val.payload_count, src.payload_count);
        usize index = count;
        while (index > 0u64) {
            index -= 1u64;
            address child = unsafe_position<address>(unsafe_address(address_bits(val.payloads) + index * size_of<address>()));
            if (child != address()) {
                address original = has_model
                    ? unsafe_position<address>(unsafe_address(address_bits(src.payloads) + index * size_of<address>()))
                    : address();
                if (!has_model || original != address()) {
                    push_translate(work, TranslatePair(child, original));
                } else {
                    apply(TranslateAction::ClearPayload, cur.value, unsafe_address(index), context);
                }
            }
        }
    }
    if (work.data != address()) { free_bytes(work.data); }
}

bool public_type_name<const N:u32>(PublicParameter parameter,array<u8,N> pattern) on cpu {
    if(parameter.name_len!=u64(N)){return false;}
    u32 index=0;
    while(index<N){
        u8 byte=unsafe_position<u8>(unsafe_address(address_bits(parameter.name)+u64(index)));
        if(byte!=pattern[index]){return false;}
        index+=1;
    }
    return true;
}

void describe_public_inputs(address roots,u64 count,PublicProjectionHost host) on cpu
    requires nonzero(host.parameter) {
    u64 first=0u64;
    u64 index=0u64;
    while(index<count){
        PublicParameter parameter=host.parameter(roots,index);
        if(parameter.kind==0){
            first+=2u64;
        }else{
            u64 component=0u64;
            while(component<parameter.count){
                address scalar=unsafe_address(address_bits(parameter.components)+component*host.component_stride);
                describe_contract_scalar(host.descriptions,first+component,scalar);
                component+=1u64;
            }
            if(parameter.kind==2
                || public_type_name(parameter,"__blink_borrowed_dataset")
                || public_type_name(parameter,"__blink_address_dataset")){
                describe_contract_input(host.descriptions,first,first+1u64);
            }
            first+=parameter.count;
        }
        index+=1u64;
    }
}

void project_public_value(address value,address normal,PublicProjectionPhase phase,PublicProjectionHost host) on cpu
    requires nonzero(host.registers) requires nonzero(host.value) {
    if(phase==PublicProjectionPhase::Normalize){
        host.value(normal,value);
        return;
    }
    PublicValueRegisters registers=host.registers(value);
    u64 index=0u64;
    while(index<registers.count && index<registers.component_count){
        u64 reg=unsafe_position<u64>(unsafe_address(address_bits(registers.data)+index*8u64));
        address scalar=unsafe_address(address_bits(registers.components)+index*host.component_stride);
        describe_contract_scalar(host.descriptions,reg,scalar);
        index+=1u64;
    }
}

enum PublicWorkKind:u32 { Model=0; Elements=1; PostDataset=2; };
struct PublicWorkItem { PublicWorkKind kind; address a; address b; address c; };

void push_public_work(inout Rows work, PublicWorkItem item) on cpu {
    if (!reserve_one(work, size_of<PublicWorkItem>())) { abort_memory(); }
    let slot = unsafe_address(address_bits(work.data) + work.count * size_of<PublicWorkItem>());
    unsafe_position<PublicWorkItem>(slot) = item;
    work.count += 1u64;
}

void run_public_model(address root_model,address normal,PublicProjectionPhase phase,PublicProjectionHost host,
    cfn<void,address,address> borrow) on cpu
    requires nonzero(host.owned_model) requires nonzero(host.dataset_model)
    requires nonzero(host.value) requires nonzero(host.dataset)
    requires nonzero(host.registers) requires nonzero(host.residency)
    requires nonzero(borrow) {
    Rows work = empty_rows();
    push_public_work(work, PublicWorkItem(PublicWorkKind::Model, root_model, address(), address()));
    while (work.count != 0u64) {
        work.count -= 1u64;
        let slot = unsafe_address(address_bits(work.data) + work.count * size_of<PublicWorkItem>());
        let item = unsafe_position<PublicWorkItem>(slot);
        if (item.kind == PublicWorkKind::PostDataset) {
            if (phase == PublicProjectionPhase::Normalize) {
                visit_prefix_values(PrefixFieldTree(item.a, host.prefix_stride, host.prefix_value), normal, borrow);
            }
            if (address_bits(item.b) != 0u64) {
                project_public_value(item.b, normal, phase, host);
                project_public_value(item.c, normal, phase, host);
            }
            continue;
        }
        if (item.kind == PublicWorkKind::Elements) {
            let tag = unsafe_position<u32>(item.a);
            let base = address_bits(item.a);
            if (tag == 1) {
                push_public_work(work, PublicWorkItem(PublicWorkKind::Model, unsafe_position<address>(unsafe_address(base+8u64)), address(), address()));
            } else if (tag == 2 || tag == 5) {
                if (phase == PublicProjectionPhase::Normalize) { normalize_condition_slot(normal, unsafe_address(base+8u64)); }
            } else if (tag == 3) {
                push_public_work(work, PublicWorkItem(PublicWorkKind::Elements, unsafe_position<address>(unsafe_address(base+16u64)), address(), address()));
                push_public_work(work, PublicWorkItem(PublicWorkKind::Elements, unsafe_position<address>(unsafe_address(base+8u64)), address(), address()));
            } else if (tag == 4) {
                if (phase == PublicProjectionPhase::Normalize) { normalize_condition_slot(normal, unsafe_position<address>(unsafe_address(base+8u64))); }
                push_public_work(work, PublicWorkItem(PublicWorkKind::Elements, unsafe_position<address>(unsafe_address(base+24u64)), address(), address()));
                push_public_work(work, PublicWorkItem(PublicWorkKind::Elements, unsafe_position<address>(unsafe_address(base+16u64)), address(), address()));
            }
            continue;
        }
        let tag = unsafe_position<u32>(item.a);
        if (tag == 0) { continue; }
        let payload = unsafe_position<ContractReturned>(item.a).payload;
        if (tag == 1) {
            project_public_value(payload, normal, phase, host);
            continue;
        }
        let row = tag == 2 ? host.dataset_model(payload) : host.owned_model(payload);
        project_public_value(row.value, normal, phase, host);
        u64 index = row.payload_count;
        while (index > 0u64) {
            index -= 1u64;
            address child = unsafe_position<address>(unsafe_address(address_bits(row.payloads) + index * size_of<address>()));
            if (address_bits(child) != 0u64) {
                push_public_work(work, PublicWorkItem(PublicWorkKind::Model, child, address(), address()));
            }
        }
        if (tag == 2) {
            project_public_value(row.length, normal, phase, host);
            if (phase == PublicProjectionPhase::Describe) {
                host.dataset(host.descriptions, row.value, row.length);
            } else {
                host.residency(normal, row.residency);
            }
            push_public_work(work, PublicWorkItem(PublicWorkKind::PostDataset, row.prefixes, row.stride, row.offset));
            push_public_work(work, PublicWorkItem(PublicWorkKind::Elements, row.elements, address(), address()));
        }
    }
    free_bytes(work.data);
}

void project_public_models(address roots,u64 parameters,u64 count,address normal,PublicProjectionHost host,
    cfn<void,address,address> borrow) on cpu
    requires nonzero(host.root) requires nonzero(host.owned_model) requires nonzero(host.dataset_model)
    requires nonzero(host.parameter) requires nonzero(host.value) requires nonzero(host.dataset)
    requires nonzero(host.registers) requires nonzero(host.residency)
    requires nonzero(borrow) {
    describe_public_inputs(roots,parameters,host);
    for(pass in 0..2){
        PublicProjectionPhase phase=pass==0 ? PublicProjectionPhase::Describe : PublicProjectionPhase::Normalize;
        u64 index=0u64;
        while(index<count){
            address model=host.root(roots,index);
            if(address_bits(model)!=0u64){run_public_model(model,normal,phase,host,borrow);}
            index+=1u64;
        }
    }
}

extern "C" void project_public_contract(address roots,u64 parameters,u64 count,address normal,
    PublicContractFields fields,PublicContractHost host) on cpu
    requires nonzero(host.models.root) requires nonzero(host.models.owned_model) requires nonzero(host.models.dataset_model)
    requires nonzero(host.models.value) requires nonzero(host.models.dataset)
    requires nonzero(host.models.parameter) requires nonzero(host.models.registers)
    requires nonzero(host.models.residency)
    requires nonzero(host.initialization.origin) requires nonzero(host.initialization.borrow)
    requires nonzero(host.residency) requires nonzero(host.accesses) requires nonzero(host.element_proof) {
    project_public_models(roots,parameters,count,normal,host.models,host.initialization.borrow);
    host.residency(normal,fields.residency);
    if(address_bits(fields.accesses)!=0u64){host.accesses(normal,fields.accesses);}
    normalize_public_initialization(fields.initialization,normal,host.initialization);
    if(address_bits(fields.elements.owner)!=0u64){visit_prefix_values(fields.elements,normal,host.element_proof);}
}

extern "C" void normalize_residency_value(address normal,address residency,ResidencyNormalizationHost host) on cpu
    requires nonzero(host.origins) {
    let first_tag = unsafe_position<u32>(residency);
    if (first_tag != 2) {
        if (first_tag == 1) { host.origins(normal, unsafe_address(address_bits(residency) + 8u64)); }
        return;
    }
    Rows work = empty_rows();
    push_address(work, residency);
    while (work.count != 0u64) {
        work.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(work.data) + work.count * size_of<address>()));
        let tag = unsafe_position<u32>(cur);
        let base = address_bits(cur);
        if (tag == 1) {
            host.origins(normal, unsafe_address(base + 8u64));
        } else if (tag == 2) {
            normalize_condition_slot(normal, unsafe_position<address>(unsafe_address(base + 8u64)));
            push_address(work, unsafe_position<address>(unsafe_address(base + 24u64)));
            push_address(work, unsafe_position<address>(unsafe_address(base + 16u64)));
        }
    }
    if (work.data != address()) { free_bytes(work.data); }
}

extern "C" void normalize_residency_arguments(address normal,address cursor,
    cfn<address,address> next,ResidencyNormalizationHost host) on cpu
    requires nonzero(next) requires nonzero(host.origins) {
    address value = next(cursor);
    while (value != address()) {
        normalize_residency_value(normal,value,host);
        value = next(cursor);
    }
}

extern "C" void normalize_residency_origins(address normal,address cursor,
    cfn<address,address> next,cfn<void,address> publish,
    ResidencyNormalizationHost host) on cpu
    requires nonzero(next) requires nonzero(publish) requires nonzero(host.arguments) requires nonzero(host.bindings) {
    address origin = next(cursor);
    while (origin != address()) {
        if (unsafe_position<u32>(origin) == 3) {
            host.arguments(normal,unsafe_address(address_bits(origin)+host.origin_arguments));
            host.bindings(normal,unsafe_address(address_bits(origin)+host.origin_bindings));
        }
        publish(cursor);
        origin = next(cursor);
    }
}

extern "C" void normalize_residency_calls(address normal,address calls,u64 count,ResidencyCallLayout layout,
    ResidencyNormalizationHost host) on cpu
    requires nonzero(host.arguments) requires nonzero(host.bindings) {
    u64 index = 0u64;
    while (index < count) {
        let call = address_bits(calls)+index*layout.stride;
        host.arguments(normal,unsafe_address(call+layout.arguments));
        host.bindings(normal,unsafe_address(call+layout.bindings));
        normalize_clause_slot(normal,unsafe_address(call+layout.path));
        index += 1u64;
    }
}

extern "C" CleanupInput prepare_cleanup_input(address context,u32 dataset,u32 owns,
    address components,usize stride,usize scalar_offset,usize count,address out_regs,
    cfn<usize,address,u8> emit_register) on cpu requires nonzero(emit_register)
{
    if (dataset != 0) { return CleanupInput::Dataset; }
    usize component = 0u64;
    while (component < count) {
        u8 scalar = unsafe_position<u8>(unsafe_address(address_bits(components) + component * stride + scalar_offset));
        write_register(out_regs, component, emit_register(context, scalar));
        component += 1u64;
    }
    return owns != 0 ? CleanupInput::Owned : CleanupInput::Value;
}
