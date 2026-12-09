module bootstrap.contract_value_codec;

extern "C" void contract_write_value(address output,ContractValueFields fields,ContractValueWriter host) on cpu requires nonzero(host.proof) requires nonzero(host.literal) requires nonzero(host.ty) requires nonzero(host.regs) requires nonzero(host.uniform) requires nonzero(host.constant){host.proof(fields.proof,output);host.literal(fields.literal,output);host.ty(fields.ty,output);host.regs(fields.regs,output);host.uniform(fields.uniform,output);host.constant(fields.constant,output);}
extern "C" ReadStatus contract_read_value(address context,ContractValueFields fields,ContractValueReader host) on cpu requires nonzero(host.proof) requires nonzero(host.literal) requires nonzero(host.ty) requires nonzero(host.regs) requires nonzero(host.uniform) requires nonzero(host.constant){ReadStatus s0=host.proof(context,fields.proof);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.literal(context,fields.literal);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.ty(context,fields.ty);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.regs(context,fields.regs);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.uniform(context,fields.uniform);if(s4!=ReadStatus::Success){return s4;}ReadStatus s5=host.constant(context,fields.constant);if(s5!=ReadStatus::Success){return s5;}return ReadStatus::Success;}
extern "C" void contract_write_initialization_source(address source,address output,
        cfn<void,address,address> write_origin,cfn<void,address,address> write_borrow,
        cfn<void,address,address,u64> append) on cpu
        requires nonzero(write_origin) requires nonzero(write_borrow) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let payload = unsafe_address(address_bits(source) + 8u64);
    word(tag,output,append);
    if (tag == 0) { write_origin(payload,output); }
    else { write_borrow(payload,output); }
}
extern "C" void contract_write_data_payload(address output,ContractDataPayloadFields fields,ContractDataPayloadWriter host) on cpu requires nonzero(host.root) requires nonzero(host.ty) requires nonzero(host.length) requires nonzero(host.ownership) requires nonzero(host.access) requires nonzero(host.count) requires nonzero(host.residency) requires nonzero(host.layout) requires nonzero(host.elements) requires nonzero(host.prefixes){host.root(fields.root,output);host.ty(fields.ty,output);host.length(fields.length,output);host.ownership(fields.ownership,output);host.access(fields.access,output);host.count(fields.count,output);host.residency(fields.residency,output);host.layout(fields.layout,output);host.elements(fields.elements,output);host.prefixes(fields.prefixes,output);}
extern "C" ReadStatus contract_read_data_payload(address context,ContractDataPayloadFields fields,ContractDataPayloadReader host) on cpu requires nonzero(host.root) requires nonzero(host.ty) requires nonzero(host.length) requires nonzero(host.ownership) requires nonzero(host.access) requires nonzero(host.count) requires nonzero(host.residency) requires nonzero(host.layout) requires nonzero(host.elements) requires nonzero(host.prefixes){ReadStatus s0=host.root(context,fields.root);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.ty(context,fields.ty);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.length(context,fields.length);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.ownership(context,fields.ownership);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.access(context,fields.access);if(s4!=ReadStatus::Success){return s4;}ReadStatus s5=host.count(context,fields.count);if(s5!=ReadStatus::Success){return s5;}ReadStatus s6=host.residency(context,fields.residency);if(s6!=ReadStatus::Success){return s6;}ReadStatus s7=host.layout(context,fields.layout);if(s7!=ReadStatus::Success){return s7;}ReadStatus s8=host.elements(context,fields.elements);if(s8!=ReadStatus::Success){return s8;}ReadStatus s9=host.prefixes(context,fields.prefixes);if(s9!=ReadStatus::Success){return s9;}return ReadStatus::Success;}
extern "C" void contract_write_element_facts(address source,address output,
    cfn<void,address,address> write_result,cfn<void,address,address> write_when,
    cfn<void,address,address> write_child,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_result) requires nonzero(write_when) requires nonzero(write_child) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    word(tag,output,append);
    let base = address_bits(source);
    if (tag == 1) {
        write_result(unsafe_position<address>(unsafe_address(base + 8u64)),output);
    } else if (tag == 2 || tag == 5) {
        write_when(unsafe_address(base + 8u64),output);
    } else if (tag == 3) {
        write_child(unsafe_position<address>(unsafe_address(base + 8u64)),output);
        write_child(unsafe_position<address>(unsafe_address(base + 16u64)),output);
    } else if (tag == 4) {
        write_when(unsafe_position<address>(unsafe_address(base + 8u64)),output);
        write_child(unsafe_position<address>(unsafe_address(base + 16u64)),output);
        write_child(unsafe_position<address>(unsafe_address(base + 24u64)),output);
    }
}
extern "C" void contract_write_data_layout(address source,u64 value_size,address output,
    cfn<void,address,address> value,cfn<void,address,address,u64> append) on cpu
    requires nonzero(value) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let base = address_bits(source);
    word(tag,output,append);
    if (tag == 1) {
        wide(unsafe_position<u64>(unsafe_address(base + 8u64)),output,append);
        value(unsafe_address(base + 16u64),output);
        value(unsafe_address(base + 16u64 + value_size),output);
    }
}
extern "C" void contract_write_returned(address source,address output,
    cfn<void,address,address> write_value,cfn<void,address,address> write_dataset,
    cfn<void,address,address> write_owned_value,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_value) requires nonzero(write_dataset) requires nonzero(write_owned_value)
    requires nonzero(append) {
    let tag=unsafe_position<u32>(source);
    word(tag,output,append);
    if (tag == 0) { return; }
    let payload=unsafe_position<ContractReturned>(source).payload;
    if (tag == 1) { write_value(payload,output); }
    else if (tag == 2) { write_dataset(payload,output); }
    else { write_owned_value(payload,output); }
}
extern "C" void contract_write_task_guard(address output,ContractTaskGuardFields fields,ContractTaskGuardWriter host) on cpu requires nonzero(host.target) requires nonzero(host.ty) requires nonzero(host.clauses) requires nonzero(host.result) requires nonzero(host.model) requires nonzero(host.arguments) requires nonzero(host.returned) requires nonzero(host.inputs){host.target(fields.target,output);host.ty(fields.ty,output);host.clauses(fields.clauses,output);host.result(fields.result,output);host.model(fields.model,output);host.arguments(fields.arguments,output);host.returned(fields.returned,output);host.inputs(fields.inputs,output);}
extern "C" ReadStatus contract_read_task_guard(address context,ContractTaskGuardFields fields,ContractTaskGuardReader host) on cpu requires nonzero(host.target) requires nonzero(host.ty) requires nonzero(host.clauses) requires nonzero(host.result) requires nonzero(host.model) requires nonzero(host.arguments) requires nonzero(host.returned) requires nonzero(host.inputs){ReadStatus s0=host.target(context,fields.target);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.ty(context,fields.ty);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.clauses(context,fields.clauses);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.result(context,fields.result);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.model(context,fields.model);if(s4!=ReadStatus::Success){return s4;}ReadStatus s5=host.arguments(context,fields.arguments);if(s5!=ReadStatus::Success){return s5;}ReadStatus s6=host.returned(context,fields.returned);if(s6!=ReadStatus::Success){return s6;}ReadStatus s7=host.inputs(context,fields.inputs);if(s7!=ReadStatus::Success){return s7;}return ReadStatus::Success;}
extern "C" void contract_write_task_completion(address output,ContractTaskCompletionFields fields,ContractTaskCompletionWriter host) on cpu requires nonzero(host.offset) requires nonzero(host.result) requires nonzero(host.layout) requires nonzero(host.task) requires nonzero(host.parent){host.offset(fields.offset,output);host.result(fields.result,output);host.layout(fields.layout,output);host.task(fields.task,output);host.parent(fields.parent,output);}
extern "C" ReadStatus contract_read_task_completion(address context,ContractTaskCompletionFields fields,ContractTaskCompletionReader host) on cpu requires nonzero(host.offset) requires nonzero(host.result) requires nonzero(host.layout) requires nonzero(host.task) requires nonzero(host.parent){ReadStatus s0=host.offset(context,fields.offset);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.result(context,fields.result);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.layout(context,fields.layout);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.task(context,fields.task);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.parent(context,fields.parent);if(s4!=ReadStatus::Success){return s4;}return ReadStatus::Success;}
extern "C" void contract_write_task_projection(address source,address output,
    cfn<void,address,address> write_source,cfn<void,address,address> write_initialized,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_source) requires nonzero(write_initialized) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let base = address_bits(source);
    word(tag,output,append);
    if (tag == 0) {
        wide(unsafe_position<u64>(unsafe_address(base + 8u64)),output,append);
        write_source(unsafe_address(base + 16u64),output);
    } else if (tag == 3) {
        write_initialized(unsafe_address(base + 8u64),output);
    }
}

extern "C" ReadStatus contract_read_task_projection(Bytes input,inout u64 position,address context,
    inout u32 tag,inout u64 component,address source,address initialized,
    cfn<ReadStatus,address,address> read_source,cfn<ReadStatus,address,address> read_initialized) on cpu
    requires nonzero(read_source) requires nonzero(read_initialized) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 3u64) { return ReadStatus::ContractTaskProjection; }
    if (raw_tag.value == 0u64) {
        let comp = fixed_value(input,position,8);
        if (comp.status != ReadStatus::Success) { return comp.status; }
        let s = read_source(context,source);
        if (s != ReadStatus::Success) { return s; }
        component = comp.value;
    } else if (raw_tag.value == 3u64) {
        let s = read_initialized(context,initialized);
        if (s != ReadStatus::Success) { return s; }
    }
    tag = u32(raw_tag.value);
    return ReadStatus::Success;
}

extern "C" void contract_write_exclusion(address source,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let value = unsafe_position<ContractExclusion>(source);
    word(value.tag,output,append);
    if (value.tag == 2) { word(value.access,output,append); }
}

extern "C" ReadStatus contract_read_exclusion(Bytes input,inout u64 position,address output) on cpu {
    let tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 3u64) { return ReadStatus::ContractExclusion; }
    u32 access = 0;
    if (tag.value == 2u64) {
        let raw = fixed_value(input,position,4);
        if (raw.status != ReadStatus::Success) { return raw.status; }
        if (raw.value > 4u64) { return ReadStatus::Access; }
        access = u32(raw.value);
    }
    unsafe_position<ContractExclusion>(output) = ContractExclusion(u32(tag.value),access);
    return ReadStatus::Success;
}
extern "C" void contract_write_position_access(address output,ContractPositionAccessFields fields,ContractPositionAccessWriter host) on cpu requires nonzero(host.layout) requires nonzero(host.written) requires nonzero(host.writable) requires nonzero(host.initialized){host.layout(fields.layout,output);host.written(fields.written,output);host.writable(fields.writable,output);host.initialized(fields.initialized,output);}
extern "C" ReadStatus contract_read_position_access(address context,ContractPositionAccessFields fields,ContractPositionAccessReader host) on cpu requires nonzero(host.layout) requires nonzero(host.written) requires nonzero(host.writable) requires nonzero(host.initialized){ReadStatus s0=host.layout(context,fields.layout);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.written(context,fields.written);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.writable(context,fields.writable);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.initialized(context,fields.initialized);if(s3!=ReadStatus::Success){return s3;}return ReadStatus::Success;}
extern "C" void contract_write_view_access(address source,u64 borrow_size,u64 when_size,
    u64 vec_size,u64 index_size,u64 atomic_offset,address output,
    cfn<void,address,address> write_borrow,cfn<void,address,address> write_kind,
    cfn<void,address,address> write_when,cfn<void,address,address> write_position,
    cfn<void,address,address> write_access,cfn<void,address,address> write_index,
    cfn<void,address,address> write_initialized,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_borrow) requires nonzero(write_kind) requires nonzero(write_when)
    requires nonzero(write_position) requires nonzero(write_access) requires nonzero(write_index)
    requires nonzero(write_initialized) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let base = address_bits(source);
    if (tag == 1) {
        let pos = base + 8u64 + borrow_size + when_size;
        let atomic = unsafe_position<u8>(unsafe_address(pos + atomic_offset));
        word(atomic != u8(0) ? 6 : 1,output,append);
        write_borrow(unsafe_address(base + 8u64),output);
        write_when(unsafe_address(base + 8u64 + borrow_size),output);
        write_position(unsafe_address(pos),output);
        return;
    }
    word(tag,output,append);
    write_borrow(unsafe_address(base + 8u64),output);
    if (tag == 0) {
        write_borrow(unsafe_address(base + 8u64 + borrow_size),output);
        write_kind(unsafe_address(base + 8u64 + borrow_size + borrow_size),output);
        write_when(unsafe_address(base + 16u64 + borrow_size + borrow_size),output);
    } else if (tag == 2) {
        write_when(unsafe_address(base + 8u64 + borrow_size),output);
        write_access(unsafe_address(base + 8u64 + borrow_size + when_size),output);
    } else if (tag == 3) {
        write_when(unsafe_address(base + 8u64 + borrow_size),output);
        let idx = base + 8u64 + borrow_size + when_size;
        write_index(unsafe_address(idx),output);
        write_access(unsafe_address(idx + index_size),output);
        byte(unsafe_position<u8>(unsafe_address(idx + index_size + 4u64)) != u8(0) ? u8(1) : u8(0),output,append);
    } else if (tag == 4) {
        write_initialized(unsafe_address(base + 8u64 + borrow_size),output);
        write_when(unsafe_address(base + 8u64 + borrow_size + vec_size),output);
    } else {
        word(unsafe_position<u32>(unsafe_address(base + 8u64 + borrow_size)),output,append);
        write_borrow(unsafe_address(base + 16u64 + borrow_size),output);
        write_when(unsafe_address(base + 16u64 + borrow_size + borrow_size),output);
    }
}

extern "C" ReadStatus contract_read_view_access(Bytes input,inout u64 position,address context,
    inout u32 tag,inout u32 scalar,
    address first_borrow,address second_borrow,address kind,address when_slot,
    address position_slot,address access_slot,address index_slot,address initialized_slot,
    cfn<ReadStatus,address,address> read_borrow,cfn<ReadStatus,address,address> read_kind,
    cfn<ReadStatus,address,address> read_when,cfn<ReadStatus,address,address> read_position,
    cfn<ReadStatus,address,address> read_access,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_initialized) on cpu
    requires nonzero(read_borrow) requires nonzero(read_kind) requires nonzero(read_when)
    requires nonzero(read_position) requires nonzero(read_access) requires nonzero(read_index)
    requires nonzero(read_initialized) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 6u64) { return ReadStatus::ContractViewAccess; }
    if (raw_tag.value == 0u64) {
        let s0 = read_borrow(context,first_borrow); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_borrow(context,second_borrow); if (s1 != ReadStatus::Success) { return s1; }
        let s2 = read_kind(context,kind); if (s2 != ReadStatus::Success) { return s2; }
        let s3 = read_when(context,when_slot); if (s3 != ReadStatus::Success) { return s3; }
    } else if (raw_tag.value == 1u64 || raw_tag.value == 6u64) {
        let s0 = read_borrow(context,first_borrow); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_when(context,when_slot); if (s1 != ReadStatus::Success) { return s1; }
        let s2 = read_position(context,position_slot); if (s2 != ReadStatus::Success) { return s2; }
    } else if (raw_tag.value == 2u64) {
        let s0 = read_borrow(context,first_borrow); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_when(context,when_slot); if (s1 != ReadStatus::Success) { return s1; }
        let s2 = read_access(context,access_slot); if (s2 != ReadStatus::Success) { return s2; }
    } else if (raw_tag.value == 3u64) {
        let s0 = read_borrow(context,first_borrow); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_when(context,when_slot); if (s1 != ReadStatus::Success) { return s1; }
        let s2 = read_index(context,index_slot); if (s2 != ReadStatus::Success) { return s2; }
        let s3 = read_access(context,access_slot); if (s3 != ReadStatus::Success) { return s3; }
        let b = read_boolean(input,position); if (b.status != ReadStatus::Success) { return b.status; }
        scalar = u32(b.value);
    } else if (raw_tag.value == 4u64) {
        let s0 = read_borrow(context,first_borrow); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_initialized(context,initialized_slot); if (s1 != ReadStatus::Success) { return s1; }
        let s2 = read_when(context,when_slot); if (s2 != ReadStatus::Success) { return s2; }
    } else {
        let s0 = read_borrow(context,first_borrow); if (s0 != ReadStatus::Success) { return s0; }
        let w = fixed_value(input,position,4); if (w.status != ReadStatus::Success) { return w.status; }
        scalar = u32(w.value);
        let s1 = read_borrow(context,second_borrow); if (s1 != ReadStatus::Success) { return s1; }
        let s2 = read_when(context,when_slot); if (s2 != ReadStatus::Success) { return s2; }
    }
    tag = u32(raw_tag.value);
    return ReadStatus::Success;
}
extern "C" ReadStatus contract_read_initialization_source(Bytes input,inout u64 position,address context,
    inout u32 tag,address origin,address borrow,
    cfn<ReadStatus,address,address> read_origin,cfn<ReadStatus,address,address> read_borrow) on cpu
    requires nonzero(read_origin) requires nonzero(read_borrow) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 1u64) { return ReadStatus::ContractInitializationSource; }
    let status = raw_tag.value == 0u64 ? read_origin(context,origin) : read_borrow(context,borrow);
    if (status == ReadStatus::Success) { tag = u32(raw_tag.value); }
    return status;
}
extern "C" ReadStatus contract_read_element_facts(Bytes input,inout u64 position,address context,
    inout u32 tag,address result,address when_slot,address first,address second,
    cfn<ReadStatus,address,address> read_result,cfn<ReadStatus,address,address> read_when,
    cfn<ReadStatus,address,address> read_child) on cpu
    requires nonzero(read_result) requires nonzero(read_when) requires nonzero(read_child) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 5u64) { return ReadStatus::ContractElementFacts; }
    let selected = u32(raw_tag.value);
    if (selected == 1) {
        let s = read_result(context,result);
        if (s != ReadStatus::Success) { return s; }
    }
    if (selected == 2 || selected == 4 || selected == 5) {
        let s = read_when(context,when_slot);
        if (s != ReadStatus::Success) { return s; }
    }
    if (selected == 3 || selected == 4) {
        let s0 = read_child(context,first);
        if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_child(context,second);
        if (s1 != ReadStatus::Success) { return s1; }
    }
    tag = selected;
    return ReadStatus::Success;
}
extern "C" ReadStatus contract_read_data_layout(Bytes input,inout u64 position,address context,
    inout u32 tag,inout u64 parameter,address stride,address offset,cfn<ReadStatus,address,address> value) on cpu
    requires nonzero(value) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value == 0u64) {
        tag = 0;
        return ReadStatus::Success;
    }
    if (raw_tag.value != 1u64) { return ReadStatus::ContractDataLayout; }
    let raw_param = fixed_value(input,position,8);
    if (raw_param.status != ReadStatus::Success) { return raw_param.status; }
    let s0 = value(context,stride);
    if (s0 != ReadStatus::Success) { return s0; }
    let s1 = value(context,offset);
    if (s1 != ReadStatus::Success) { return s1; }
    tag = 1;
    parameter = raw_param.value;
    return ReadStatus::Success;
}
extern "C" ReadStatus contract_read_returned(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_value,cfn<ReadStatus,address,address> read_dataset,
    cfn<ReadStatus,address,address> read_owned_value) on cpu
    requires nonzero(read_value) requires nonzero(read_dataset) requires nonzero(read_owned_value) {
    let tag=fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 3u64) { return ReadStatus::ContractReturned; }

    address payload=address();
    ReadStatus status=ReadStatus::Success;
    if (tag.value == 1u64) { status=read_value(context,address_of(payload)); }
    else if (tag.value == 2u64) { status=read_dataset(context,address_of(payload)); }
    else if (tag.value == 3u64) { status=read_owned_value(context,address_of(payload)); }

    if (status == ReadStatus::Success) {
        unsafe_position<ContractReturned>(output)=ContractReturned(u32(tag.value),payload);
    }
    return status;
}
