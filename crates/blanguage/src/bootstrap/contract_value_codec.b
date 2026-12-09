module bootstrap.contract_value_codec;

extern "C" void contract_write_value(address output,ContractValueFields fields,ContractValueWriter host) on cpu requires nonzero(host.proof) requires nonzero(host.literal) requires nonzero(host.ty) requires nonzero(host.regs) requires nonzero(host.uniform) requires nonzero(host.constant){host.proof(fields.proof,output);host.literal(fields.literal,output);host.ty(fields.ty,output);host.regs(fields.regs,output);host.uniform(fields.uniform,output);host.constant(fields.constant,output);}
extern "C" ReadStatus contract_read_value(address context,ContractValueFields fields,ContractValueReader host) on cpu requires nonzero(host.proof) requires nonzero(host.literal) requires nonzero(host.ty) requires nonzero(host.regs) requires nonzero(host.uniform) requires nonzero(host.constant){ReadStatus s0=host.proof(context,fields.proof);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.literal(context,fields.literal);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.ty(context,fields.ty);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.regs(context,fields.regs);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.uniform(context,fields.uniform);if(s4!=ReadStatus::Success){return s4;}ReadStatus s5=host.constant(context,fields.constant);if(s5!=ReadStatus::Success){return s5;}return ReadStatus::Success;}
extern "C" void contract_write_initialization_source(address output,InitializationSourceKind kind,address value,
        cfn<void,address,address> write,cfn<void,address,address,u64> append) on cpu
        requires nonzero(write) requires nonzero(append) {
    word(u32(kind),output,append);
    write(value,output);
}
extern "C" void contract_write_initialization(address output,ContractInitializationFields fields,ContractInitializationWriter host) on cpu requires nonzero(host.source) requires nonzero(host.when){host.source(fields.source,output);host.when(fields.when,output);}
extern "C" ReadStatus contract_read_initialization(address context,ContractInitializationFields fields,ContractInitializationReader host) on cpu requires nonzero(host.source) requires nonzero(host.when){ReadStatus s0=host.source(context,fields.source);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.when(context,fields.when);if(s1!=ReadStatus::Success){return s1;}return ReadStatus::Success;}
extern "C" void contract_write_data_payload(address output,ContractDataPayloadFields fields,ContractDataPayloadWriter host) on cpu requires nonzero(host.root) requires nonzero(host.ty) requires nonzero(host.length) requires nonzero(host.ownership) requires nonzero(host.access) requires nonzero(host.count) requires nonzero(host.residency) requires nonzero(host.layout) requires nonzero(host.elements) requires nonzero(host.prefixes){host.root(fields.root,output);host.ty(fields.ty,output);host.length(fields.length,output);host.ownership(fields.ownership,output);host.access(fields.access,output);host.count(fields.count,output);host.residency(fields.residency,output);host.layout(fields.layout,output);host.elements(fields.elements,output);host.prefixes(fields.prefixes,output);}
extern "C" ReadStatus contract_read_data_payload(address context,ContractDataPayloadFields fields,ContractDataPayloadReader host) on cpu requires nonzero(host.root) requires nonzero(host.ty) requires nonzero(host.length) requires nonzero(host.ownership) requires nonzero(host.access) requires nonzero(host.count) requires nonzero(host.residency) requires nonzero(host.layout) requires nonzero(host.elements) requires nonzero(host.prefixes){ReadStatus s0=host.root(context,fields.root);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.ty(context,fields.ty);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.length(context,fields.length);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.ownership(context,fields.ownership);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.access(context,fields.access);if(s4!=ReadStatus::Success){return s4;}ReadStatus s5=host.count(context,fields.count);if(s5!=ReadStatus::Success){return s5;}ReadStatus s6=host.residency(context,fields.residency);if(s6!=ReadStatus::Success){return s6;}ReadStatus s7=host.layout(context,fields.layout);if(s7!=ReadStatus::Success){return s7;}ReadStatus s8=host.elements(context,fields.elements);if(s8!=ReadStatus::Success){return s8;}ReadStatus s9=host.prefixes(context,fields.prefixes);if(s9!=ReadStatus::Success){return s9;}return ReadStatus::Success;}
extern "C" void contract_write_element_facts(address output,ContractElementFactsKind kind,
    ContractElementFactsFields fields,ContractElementFactsWriter host,cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.result) requires nonzero(host.when) requires nonzero(host.child) requires nonzero(append) {
    word(u32(kind),output,append);
    if (kind == ContractElementFactsKind::Known) {
        host.result(fields.result,output);
        return;
    }
    if (kind == ContractElementFactsKind::Cleanup || kind == ContractElementFactsKind::Input || kind == ContractElementFactsKind::Selected) {
        host.when(fields.when,output);
    }
    if (kind == ContractElementFactsKind::Common || kind == ContractElementFactsKind::Selected) {
        host.child(fields.first,output);
        host.child(fields.second,output);
    }
}
extern "C" void contract_write_data_layout(address output,ContractDataLayoutEntry entry,
    ContractDataLayoutFields fields,cfn<void,address,address> value,cfn<void,address,address,u64> append) on cpu
    requires nonzero(value) requires nonzero(append) {
    word(u32(entry.kind),output,append);
    if (entry.kind == ContractDataLayoutKind::Parameter) {
        wide(entry.parameter,output,append);
        value(fields.stride,output);
        value(fields.offset,output);
    }
}
extern "C" void contract_write_returned(address source,address output,ContractReturnedWriter host,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.value) requires nonzero(host.dataset) requires nonzero(host.owned_value)
    requires nonzero(append) {
    let tag=unsafe_position<u32>(source);
    word(tag,output,append);
    if (tag == 0) { return; }
    let payload=unsafe_position<ContractReturned>(source).payload;
    if (tag == 1) { host.value(payload,output); }
    else if (tag == 2) { host.dataset(payload,output); }
    else { host.owned_value(payload,output); }
}
extern "C" void contract_write_owned_value_payload(address output,ContractOwnedValuePayloadFields fields,ContractOwnedValuePayloadWriter host) on cpu requires nonzero(host.value) requires nonzero(host.payloads) requires nonzero(host.ownership){host.value(fields.value,output);host.payloads(fields.payloads,output);host.ownership(fields.ownership,output);}
extern "C" ReadStatus contract_read_owned_value_payload(address context,ContractOwnedValuePayloadFields fields,ContractOwnedValuePayloadReader host) on cpu requires nonzero(host.value) requires nonzero(host.payloads) requires nonzero(host.ownership){ReadStatus s0=host.value(context,fields.value);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.payloads(context,fields.payloads);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.ownership(context,fields.ownership);if(s2!=ReadStatus::Success){return s2;}return ReadStatus::Success;}
extern "C" void contract_write_task_guard(address output,ContractTaskGuardFields fields,ContractTaskGuardWriter host) on cpu requires nonzero(host.target) requires nonzero(host.ty) requires nonzero(host.clauses) requires nonzero(host.result) requires nonzero(host.model) requires nonzero(host.arguments) requires nonzero(host.returned) requires nonzero(host.inputs){host.target(fields.target,output);host.ty(fields.ty,output);host.clauses(fields.clauses,output);host.result(fields.result,output);host.model(fields.model,output);host.arguments(fields.arguments,output);host.returned(fields.returned,output);host.inputs(fields.inputs,output);}
extern "C" ReadStatus contract_read_task_guard(address context,ContractTaskGuardFields fields,ContractTaskGuardReader host) on cpu requires nonzero(host.target) requires nonzero(host.ty) requires nonzero(host.clauses) requires nonzero(host.result) requires nonzero(host.model) requires nonzero(host.arguments) requires nonzero(host.returned) requires nonzero(host.inputs){ReadStatus s0=host.target(context,fields.target);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.ty(context,fields.ty);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.clauses(context,fields.clauses);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.result(context,fields.result);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.model(context,fields.model);if(s4!=ReadStatus::Success){return s4;}ReadStatus s5=host.arguments(context,fields.arguments);if(s5!=ReadStatus::Success){return s5;}ReadStatus s6=host.returned(context,fields.returned);if(s6!=ReadStatus::Success){return s6;}ReadStatus s7=host.inputs(context,fields.inputs);if(s7!=ReadStatus::Success){return s7;}return ReadStatus::Success;}
extern "C" void contract_write_task_completion(address output,ContractTaskCompletionFields fields,ContractTaskCompletionWriter host) on cpu requires nonzero(host.offset) requires nonzero(host.result) requires nonzero(host.layout) requires nonzero(host.task) requires nonzero(host.parent){host.offset(fields.offset,output);host.result(fields.result,output);host.layout(fields.layout,output);host.task(fields.task,output);host.parent(fields.parent,output);}
extern "C" ReadStatus contract_read_task_completion(address context,ContractTaskCompletionFields fields,ContractTaskCompletionReader host) on cpu requires nonzero(host.offset) requires nonzero(host.result) requires nonzero(host.layout) requires nonzero(host.task) requires nonzero(host.parent){ReadStatus s0=host.offset(context,fields.offset);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.result(context,fields.result);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.layout(context,fields.layout);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.task(context,fields.task);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.parent(context,fields.parent);if(s4!=ReadStatus::Success){return s4;}return ReadStatus::Success;}
extern "C" void contract_write_task_projection(address output,u32 tag,u64 component,address payload,
    cfn<void,address,address> write_payload,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    word(tag,output,append);
    if (tag == 0) {
        wide(component,output,append);
        if (write_payload != cfn<void,address,address>()) { write_payload(payload,output); }
    } else if (tag == 3) {
        if (write_payload != cfn<void,address,address>()) { write_payload(payload,output); }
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
extern "C" void contract_write_view_access(address output,u32 tag,u32 scalar,
    address first,address second,address third,address fourth,
    cfn<void,address,address> write_first,cfn<void,address,address> write_second,
    cfn<void,address,address> write_third,cfn<void,address,address> write_fourth,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    word(tag,output,append);
    if (tag == 5) {
        if (write_first != cfn<void,address,address>()) { write_first(first,output); }
        word(scalar,output,append);
        if (write_second != cfn<void,address,address>()) { write_second(second,output); }
        if (write_third != cfn<void,address,address>()) { write_third(third,output); }
        return;
    }
    if (write_first != cfn<void,address,address>()) { write_first(first,output); }
    if (write_second != cfn<void,address,address>()) { write_second(second,output); }
    if (write_third != cfn<void,address,address>()) { write_third(third,output); }
    if (write_fourth != cfn<void,address,address>()) { write_fourth(fourth,output); }
    if (tag == 3) { byte(scalar != 0 ? u8(1) : u8(0),output,append); }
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
extern "C" ReadStatus contract_read_initialization_source(Bytes input,inout u64 position,address context,address output,ContractInitializationSourceVariants host) on cpu requires nonzero(host.position) requires nonzero(host.task){ReadValue tag=fixed_value(input,position,4);if(tag.status!=ReadStatus::Success){return tag.status;}if(tag.value==0u64){return host.position(context,output);}if(tag.value==1u64){return host.task(context,output);}return ReadStatus::ContractInitializationSource;}
extern "C" ReadStatus contract_read_element_facts(Bytes input,inout u64 position,address context,
    ContractElementFactsFields fields,ContractElementFactsReader host,inout ContractElementFactsKind kind) on cpu
    requires nonzero(host.result) requires nonzero(host.when) requires nonzero(host.child) {
    let tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 5u64) { return ReadStatus::ContractElementFacts; }
    let selected = ContractElementFactsKind(u32(tag.value));
    ReadStatus status = ReadStatus::Success;
    if (selected == ContractElementFactsKind::Known) {
        status = host.result(context,fields.result);
        if (status != ReadStatus::Success) { return status; }
    }
    if (selected == ContractElementFactsKind::Cleanup || selected == ContractElementFactsKind::Input || selected == ContractElementFactsKind::Selected) {
        status = host.when(context,fields.when);
        if (status != ReadStatus::Success) { return status; }
    }
    if (selected == ContractElementFactsKind::Common || selected == ContractElementFactsKind::Selected) {
        status = host.child(context,fields.first);
        if (status != ReadStatus::Success) { return status; }
        status = host.child(context,fields.second);
        if (status != ReadStatus::Success) { return status; }
    }
    kind = selected;
    return ReadStatus::Success;
}
extern "C" ReadStatus contract_read_data_layout(Bytes input,inout u64 position,address context,
    ContractDataLayoutFields fields,cfn<ReadStatus,address,address> value,inout ContractDataLayoutEntry entry) on cpu
    requires nonzero(value) {
    let tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value == 0u64) {
        entry = ContractDataLayoutEntry(ContractDataLayoutKind::Declared,0u64);
        return ReadStatus::Success;
    }
    if (tag.value != 1u64) { return ReadStatus::ContractDataLayout; }
    let parameter = fixed_value(input,position,8);
    if (parameter.status != ReadStatus::Success) { return parameter.status; }
    let stride = value(context,fields.stride);
    if (stride != ReadStatus::Success) { return stride; }
    let offset = value(context,fields.offset);
    if (offset != ReadStatus::Success) { return offset; }
    entry = ContractDataLayoutEntry(ContractDataLayoutKind::Parameter,parameter.value);
    return ReadStatus::Success;
}
extern "C" ReadStatus contract_read_returned(Bytes input,inout u64 position,address context,address output,
    ContractReturnedReader host) on cpu
    requires nonzero(host.value) requires nonzero(host.dataset) requires nonzero(host.owned_value) {
    let tag=fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 3u64) { return ReadStatus::ContractReturned; }

    address payload=address();
    ReadStatus status=ReadStatus::Success;
    if (tag.value == 1u64) { status=host.value(context,address_of(payload)); }
    else if (tag.value == 2u64) { status=host.dataset(context,address_of(payload)); }
    else if (tag.value == 3u64) { status=host.owned_value(context,address_of(payload)); }

    if (status == ReadStatus::Success) {
        unsafe_position<ContractReturned>(output)=ContractReturned(u32(tag.value),payload);
    }
    return status;
}
