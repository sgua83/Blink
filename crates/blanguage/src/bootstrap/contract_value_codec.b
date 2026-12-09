module bootstrap.contract_value_codec;

extern "C" void contract_write_value(address output,ContractValueFields fields,ContractValueWriter host) on cpu requires nonzero(host.proof) requires nonzero(host.literal) requires nonzero(host.ty) requires nonzero(host.regs) requires nonzero(host.uniform) requires nonzero(host.constant){host.proof(fields.proof,output);host.literal(fields.literal,output);host.ty(fields.ty,output);host.regs(fields.regs,output);host.uniform(fields.uniform,output);host.constant(fields.constant,output);}
extern "C" ReadStatus contract_read_value(address context,ContractValueFields fields,ContractValueReader host) on cpu requires nonzero(host.proof) requires nonzero(host.literal) requires nonzero(host.ty) requires nonzero(host.regs) requires nonzero(host.uniform) requires nonzero(host.constant){ReadStatus s0=host.proof(context,fields.proof);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.literal(context,fields.literal);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.ty(context,fields.ty);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.regs(context,fields.regs);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.uniform(context,fields.uniform);if(s4!=ReadStatus::Success){return s4;}ReadStatus s5=host.constant(context,fields.constant);if(s5!=ReadStatus::Success){return s5;}return ReadStatus::Success;}
struct ContractInlineHeader { u32 tag; u32 pad; };
struct ContractElementKnown { u32 tag; address result; };
struct ContractElementCommon { u32 tag; address first; address second; };
struct ContractElementSelected { u32 tag; address when; address first; address second; };
struct ContractDataLayoutHeader { u32 tag; u64 parameter; };
struct ContractTaskReturned { u32 tag; u64 component; };

extern "C" void contract_write_initialization_source(address source,address output,
        cfn<void,address,address> write_origin,cfn<void,address,address> write_borrow,
        cfn<void,address,address,u64> append) on cpu
        requires nonzero(write_origin) requires nonzero(write_borrow) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let payload = unsafe_address(address_bits(source) + size_of<ContractInlineHeader>());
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
    if (tag == 1) {
        write_result(unsafe_position<ContractElementKnown>(source).result,output);
    } else if (tag == 2 || tag == 5) {
        write_when(unsafe_address(address_bits(source) + size_of<ContractInlineHeader>()),output);
    } else if (tag == 3) {
        let pair = unsafe_position<ContractElementCommon>(source);
        write_child(pair.first,output);
        write_child(pair.second,output);
    } else if (tag == 4) {
        let sel = unsafe_position<ContractElementSelected>(source);
        write_when(sel.when,output);
        write_child(sel.first,output);
        write_child(sel.second,output);
    }
}
extern "C" void contract_write_data_layout(address source,u64 value_size,address output,
    cfn<void,address,address> value,cfn<void,address,address,u64> append) on cpu
    requires nonzero(value) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    word(tag,output,append);
    if (tag == 1) {
        let header = unsafe_position<ContractDataLayoutHeader>(source);
        let stride_base = address_bits(source) + size_of<ContractDataLayoutHeader>();
        wide(header.parameter,output,append);
        value(unsafe_address(stride_base),output);
        value(unsafe_address(stride_base + value_size),output);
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
        wide(unsafe_position<ContractTaskReturned>(source).component,output,append);
        write_source(unsafe_address(base + size_of<ContractTaskReturned>()),output);
    } else if (tag == 3) {
        write_initialized(unsafe_address(base + size_of<ContractInlineHeader>()),output);
    }
}

extern "C" ReadStatus contract_read_task_projection(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_source,cfn<ReadStatus,address,address> read_initialized) on cpu
    requires nonzero(read_source) requires nonzero(read_initialized) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 3u64) { return ReadStatus::ContractTaskProjection; }
    let base = address_bits(output);
    if (raw_tag.value == 0u64) {
        let comp = fixed_value(input,position,8);
        if (comp.status != ReadStatus::Success) { return comp.status; }
        let s = read_source(context,unsafe_address(base + size_of<ContractTaskReturned>()));
        if (s != ReadStatus::Success) { return s; }
        unsafe_position<ContractTaskReturned>(output) = ContractTaskReturned(0,comp.value);
        return ReadStatus::Success;
    }
    if (raw_tag.value == 3u64) {
        let s = read_initialized(context,unsafe_address(base + size_of<ContractInlineHeader>()));
        if (s != ReadStatus::Success) { return s; }
    }
    unsafe_position<u32>(output) = u32(raw_tag.value);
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
extern "C" void contract_write_view_access(address source,u64 payload_offset,u64 borrow_size,u64 when_size,
    u64 vec_size,u64 index_size,u64 atomic_offset,address output,
    cfn<void,address,address> write_borrow,cfn<void,address,address> write_kind,
    cfn<void,address,address> write_when,cfn<void,address,address> write_position,
    cfn<void,address,address> write_access,cfn<void,address,address> write_index,
    cfn<void,address,address> write_initialized,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_borrow) requires nonzero(write_kind) requires nonzero(write_when)
    requires nonzero(write_position) requires nonzero(write_access) requires nonzero(write_index)
    requires nonzero(write_initialized) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let p = address_bits(source) + payload_offset;
    let excl_size = size_of<ContractExclusion>();
    if (tag == 1) {
        let pos = p + borrow_size + when_size;
        let atomic = unsafe_position<u8>(unsafe_address(pos + atomic_offset));
        word(atomic != u8(0) ? 6 : 1,output,append);
        write_borrow(unsafe_address(p),output);
        write_when(unsafe_address(p + borrow_size),output);
        write_position(unsafe_address(pos),output);
        return;
    }
    word(tag,output,append);
    write_borrow(unsafe_address(p),output);
    if (tag == 0) {
        write_borrow(unsafe_address(p + borrow_size),output);
        write_kind(unsafe_address(p + borrow_size + borrow_size),output);
        write_when(unsafe_address(p + borrow_size + borrow_size + excl_size),output);
    } else if (tag == 2) {
        write_when(unsafe_address(p + borrow_size),output);
        write_access(unsafe_address(p + borrow_size + when_size),output);
    } else if (tag == 3) {
        write_when(unsafe_address(p + borrow_size),output);
        let idx = p + borrow_size + when_size;
        write_index(unsafe_address(idx),output);
        write_access(unsafe_address(idx + index_size),output);
        byte(unsafe_position<u8>(unsafe_address(idx + index_size + 4u64)) != u8(0) ? u8(1) : u8(0),output,append);
    } else if (tag == 4) {
        write_initialized(unsafe_address(p + borrow_size),output);
        write_when(unsafe_address(p + borrow_size + vec_size),output);
    } else {
        word(unsafe_position<u32>(unsafe_address(p + borrow_size)),output,append);
        let val = p + borrow_size + size_of<ContractInlineHeader>();
        write_borrow(unsafe_address(val),output);
        write_when(unsafe_address(val + borrow_size),output);
    }
}

extern "C" ReadStatus contract_read_view_access(Bytes input,inout u64 position,address context,address output,
    u64 payload_offset,u64 borrow_size,u64 when_size,u64 vec_size,u64 index_size,u64 atomic_offset,
    cfn<ReadStatus,address,address> read_borrow,cfn<ReadStatus,address,address> read_kind,
    cfn<ReadStatus,address,address> read_when,cfn<ReadStatus,address,address> read_position,
    cfn<ReadStatus,address,address> read_access,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_initialized,
    cfn<void,address> drop_borrow,cfn<void,address> drop_when,cfn<void,address> drop_initialized) on cpu
    requires nonzero(read_borrow) requires nonzero(read_kind) requires nonzero(read_when)
    requires nonzero(read_position) requires nonzero(read_access) requires nonzero(read_index)
    requires nonzero(read_initialized) requires nonzero(drop_borrow) requires nonzero(drop_when)
    requires nonzero(drop_initialized) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 6u64) { return ReadStatus::ContractViewAccess; }
    let p = address_bits(output) + payload_offset;
    let first = unsafe_address(p);
    let s0 = read_borrow(context,first);
    if (s0 != ReadStatus::Success) { return s0; }
    if (raw_tag.value == 0u64) {
        let second = unsafe_address(p + borrow_size);
        let s1 = read_borrow(context,second);
        if (s1 != ReadStatus::Success) { drop_borrow(first); return s1; }
        let s2 = read_kind(context,unsafe_address(p + borrow_size + borrow_size));
        if (s2 != ReadStatus::Success) { drop_borrow(second); drop_borrow(first); return s2; }
        let s3 = read_when(context,unsafe_address(p + borrow_size + borrow_size + size_of<ContractExclusion>()));
        if (s3 != ReadStatus::Success) { drop_borrow(second); drop_borrow(first); return s3; }
        unsafe_position<u32>(output) = 0;
        return ReadStatus::Success;
    } else if (raw_tag.value == 1u64 || raw_tag.value == 6u64) {
        let wslot = unsafe_address(p + borrow_size);
        let s1 = read_when(context,wslot);
        if (s1 != ReadStatus::Success) { drop_borrow(first); return s1; }
        let pos = p + borrow_size + when_size;
        let s2 = read_position(context,unsafe_address(pos));
        if (s2 != ReadStatus::Success) { drop_when(wslot); drop_borrow(first); return s2; }
        unsafe_position<u8>(unsafe_address(pos + atomic_offset)) = raw_tag.value == 6u64 ? u8(1) : u8(0);
        unsafe_position<u32>(output) = 1;
        return ReadStatus::Success;
    } else if (raw_tag.value == 2u64) {
        let wslot = unsafe_address(p + borrow_size);
        let s1 = read_when(context,wslot);
        if (s1 != ReadStatus::Success) { drop_borrow(first); return s1; }
        let s2 = read_access(context,unsafe_address(p + borrow_size + when_size));
        if (s2 != ReadStatus::Success) { drop_when(wslot); drop_borrow(first); return s2; }
        unsafe_position<u32>(output) = 2;
        return ReadStatus::Success;
    } else if (raw_tag.value == 3u64) {
        let wslot = unsafe_address(p + borrow_size);
        let s1 = read_when(context,wslot);
        if (s1 != ReadStatus::Success) { drop_borrow(first); return s1; }
        let idx = p + borrow_size + when_size;
        let s2 = read_index(context,unsafe_address(idx));
        if (s2 != ReadStatus::Success) { drop_when(wslot); drop_borrow(first); return s2; }
        let s3 = read_access(context,unsafe_address(idx + index_size));
        if (s3 != ReadStatus::Success) { drop_when(wslot); drop_borrow(first); return s3; }
        let b = read_boolean(input,position);
        if (b.status != ReadStatus::Success) { drop_when(wslot); drop_borrow(first); return b.status; }
        unsafe_position<u8>(unsafe_address(idx + index_size + 4u64)) = u8(b.value);
        unsafe_position<u32>(output) = 3;
        return ReadStatus::Success;
    } else if (raw_tag.value == 4u64) {
        let islot = unsafe_address(p + borrow_size);
        let s1 = read_initialized(context,islot);
        if (s1 != ReadStatus::Success) { drop_borrow(first); return s1; }
        let s2 = read_when(context,unsafe_address(p + borrow_size + vec_size));
        if (s2 != ReadStatus::Success) { drop_initialized(islot); drop_borrow(first); return s2; }
        unsafe_position<u32>(output) = 4;
        return ReadStatus::Success;
    }
    let w = fixed_value(input,position,4);
    if (w.status != ReadStatus::Success) { drop_borrow(first); return w.status; }
    unsafe_position<u32>(unsafe_address(p + borrow_size)) = u32(w.value);
    let val = p + borrow_size + size_of<ContractInlineHeader>();
    let vslot = unsafe_address(val);
    let s1 = read_borrow(context,vslot);
    if (s1 != ReadStatus::Success) { drop_borrow(first); return s1; }
    let s2 = read_when(context,unsafe_address(val + borrow_size));
    if (s2 != ReadStatus::Success) { drop_borrow(vslot); drop_borrow(first); return s2; }
    unsafe_position<u32>(output) = 5;
    return ReadStatus::Success;
}
extern "C" ReadStatus contract_read_initialization_source(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_origin,cfn<ReadStatus,address,address> read_borrow) on cpu
    requires nonzero(read_origin) requires nonzero(read_borrow) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 1u64) { return ReadStatus::ContractInitializationSource; }
    let payload = unsafe_address(address_bits(output) + size_of<ContractInlineHeader>());
    let status = raw_tag.value == 0u64 ? read_origin(context,payload) : read_borrow(context,payload);
    if (status == ReadStatus::Success) { unsafe_position<u32>(output) = u32(raw_tag.value); }
    return status;
}
extern "C" ReadStatus contract_read_element_facts(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_result,cfn<ReadStatus,address,address> read_when,
    cfn<ReadStatus,address,address> read_boxed_when,cfn<ReadStatus,address,address> read_child,
    cfn<void,address> drop_when,cfn<void,address> drop_child) on cpu
    requires nonzero(read_result) requires nonzero(read_when) requires nonzero(read_boxed_when)
    requires nonzero(read_child) requires nonzero(drop_when) requires nonzero(drop_child) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 5u64) { return ReadStatus::ContractElementFacts; }
    let selected = u32(raw_tag.value);
    let base = address_bits(output);
    let payload = unsafe_address(base + size_of<ContractInlineHeader>());
    if (selected == 1) {
        let s = read_result(context,payload);
        if (s != ReadStatus::Success) { return s; }
    } else if (selected == 2 || selected == 5) {
        let s = read_when(context,payload);
        if (s != ReadStatus::Success) { return s; }
    } else if (selected == 3) {
        let second = unsafe_address(base + size_of<ContractElementKnown>());
        let s0 = read_child(context,payload);
        if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_child(context,second);
        if (s1 != ReadStatus::Success) { drop_child(payload); return s1; }
    } else if (selected == 4) {
        let first = unsafe_address(base + size_of<ContractElementKnown>());
        let second = unsafe_address(base + size_of<ContractElementCommon>());
        let s0 = read_boxed_when(context,payload);
        if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_child(context,first);
        if (s1 != ReadStatus::Success) { drop_when(payload); return s1; }
        let s2 = read_child(context,second);
        if (s2 != ReadStatus::Success) { drop_child(first); drop_when(payload); return s2; }
    }
    unsafe_position<u32>(output) = selected;
    return ReadStatus::Success;
}
extern "C" ReadStatus contract_read_data_layout(Bytes input,inout u64 position,address context,address output,
    u64 value_size,cfn<ReadStatus,address,address> read_value,cfn<void,address> drop_value) on cpu
    requires nonzero(read_value) requires nonzero(drop_value) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value == 0u64) {
        unsafe_position<u32>(output) = 0;
        return ReadStatus::Success;
    }
    if (raw_tag.value != 1u64) { return ReadStatus::ContractDataLayout; }
    let raw_param = fixed_value(input,position,8);
    if (raw_param.status != ReadStatus::Success) { return raw_param.status; }
    let stride_base = address_bits(output) + size_of<ContractDataLayoutHeader>();
    let stride = unsafe_address(stride_base);
    let s0 = read_value(context,stride);
    if (s0 != ReadStatus::Success) { return s0; }
    let s1 = read_value(context,unsafe_address(stride_base + value_size));
    if (s1 != ReadStatus::Success) { drop_value(stride); return s1; }
    unsafe_position<ContractDataLayoutHeader>(output) = ContractDataLayoutHeader(1,raw_param.value);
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
