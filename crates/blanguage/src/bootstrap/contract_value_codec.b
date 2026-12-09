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
extern "C" void contract_write_view_access_resource(address output,ContractViewAccessResourceFields fields,ContractViewAccessResourceWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(host.resources) requires nonzero(host.borrows) requires nonzero(host.kind) requires nonzero(host.when) requires nonzero(append){word(0,output,append);host.resources(fields.resources,output);host.borrows(fields.borrows,output);host.kind(fields.kind,output);host.when(fields.when,output);}
extern "C" ReadStatus contract_read_view_access_resource(address context,ContractViewAccessResourceFields fields,ContractViewAccessResourceReader host) on cpu requires nonzero(host.resources) requires nonzero(host.borrows) requires nonzero(host.kind) requires nonzero(host.when){ReadStatus s0=host.resources(context,fields.resources);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.borrows(context,fields.borrows);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.kind(context,fields.kind);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.when(context,fields.when);if(s3!=ReadStatus::Success){return s3;}return ReadStatus::Success;}
extern "C" void contract_write_view_access_position(address output,ContractViewAccessPositionFields fields,ContractViewAccessPositionWriter host,cfn<void,address,address,u64> append,u32 external_atomic) on cpu requires nonzero(host.borrows) requires nonzero(host.when) requires nonzero(host.position) requires nonzero(append){word(external_atomic!=0?6:1,output,append);host.borrows(fields.borrows,output);host.when(fields.when,output);host.position(fields.position,output);}
extern "C" ReadStatus contract_read_view_access_position(address context,ContractViewAccessPositionFields fields,ContractViewAccessPositionReader host) on cpu requires nonzero(host.borrows) requires nonzero(host.when) requires nonzero(host.position){ReadStatus s0=host.borrows(context,fields.borrows);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.when(context,fields.when);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.position(context,fields.position);if(s2!=ReadStatus::Success){return s2;}return ReadStatus::Success;}
extern "C" void contract_write_view_access_memory(address output,ContractViewAccessMemoryFields fields,ContractViewAccessMemoryWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(host.borrows) requires nonzero(host.when) requires nonzero(host.access) requires nonzero(append){word(2,output,append);host.borrows(fields.borrows,output);host.when(fields.when,output);host.access(fields.access,output);}
extern "C" ReadStatus contract_read_view_access_memory(address context,ContractViewAccessMemoryFields fields,ContractViewAccessMemoryReader host) on cpu requires nonzero(host.borrows) requires nonzero(host.when) requires nonzero(host.access){ReadStatus s0=host.borrows(context,fields.borrows);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.when(context,fields.when);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.access(context,fields.access);if(s2!=ReadStatus::Success){return s2;}return ReadStatus::Success;}
extern "C" void contract_write_view_access_dataset(address output,ContractViewAccessDatasetFields fields,ContractViewAccessDatasetWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(host.borrows) requires nonzero(host.when) requires nonzero(host.index) requires nonzero(host.access) requires nonzero(host.atomic) requires nonzero(append){word(3,output,append);host.borrows(fields.borrows,output);host.when(fields.when,output);host.index(fields.index,output);host.access(fields.access,output);host.atomic(fields.atomic,output);}
extern "C" ReadStatus contract_read_view_access_dataset(address context,ContractViewAccessDatasetFields fields,ContractViewAccessDatasetReader host) on cpu requires nonzero(host.borrows) requires nonzero(host.when) requires nonzero(host.index) requires nonzero(host.access) requires nonzero(host.atomic){ReadStatus s0=host.borrows(context,fields.borrows);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.when(context,fields.when);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.index(context,fields.index);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.access(context,fields.access);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.atomic(context,fields.atomic);if(s4!=ReadStatus::Success){return s4;}return ReadStatus::Success;}
extern "C" void contract_write_view_access_initialized(address output,ContractViewAccessInitializedFields fields,ContractViewAccessInitializedWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(host.borrows) requires nonzero(host.initialized) requires nonzero(host.when) requires nonzero(append){word(4,output,append);host.borrows(fields.borrows,output);host.initialized(fields.initialized,output);host.when(fields.when,output);}
extern "C" ReadStatus contract_read_view_access_initialized(address context,ContractViewAccessInitializedFields fields,ContractViewAccessInitializedReader host) on cpu requires nonzero(host.borrows) requires nonzero(host.initialized) requires nonzero(host.when){ReadStatus s0=host.borrows(context,fields.borrows);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.initialized(context,fields.initialized);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.when(context,fields.when);if(s2!=ReadStatus::Success){return s2;}return ReadStatus::Success;}
extern "C" void contract_write_view_access_stored(address output,ContractViewAccessStoredFields fields,ContractViewAccessStoredWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(host.borrows) requires nonzero(host.word) requires nonzero(host.value) requires nonzero(host.when) requires nonzero(append){word(5,output,append);host.borrows(fields.borrows,output);host.word(fields.word,output);host.value(fields.value,output);host.when(fields.when,output);}
extern "C" ReadStatus contract_read_view_access_stored(address context,ContractViewAccessStoredFields fields,ContractViewAccessStoredReader host) on cpu requires nonzero(host.borrows) requires nonzero(host.word) requires nonzero(host.value) requires nonzero(host.when){ReadStatus s0=host.borrows(context,fields.borrows);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.word(context,fields.word);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.value(context,fields.value);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.when(context,fields.when);if(s3!=ReadStatus::Success){return s3;}return ReadStatus::Success;}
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
extern "C" ReadStatus contract_read_view_access(Bytes input,inout u64 position,address context,address output,ContractViewAccessVariants host) on cpu requires nonzero(host.resource) requires nonzero(host.position) requires nonzero(host.memory) requires nonzero(host.dataset) requires nonzero(host.initialized) requires nonzero(host.stored) requires nonzero(host.external_atomic){ReadValue tag=fixed_value(input,position,4);if(tag.status!=ReadStatus::Success){return tag.status;}if(tag.value==0u64){return host.resource(context,output);}if(tag.value==1u64){return host.position(context,output);}if(tag.value==2u64){return host.memory(context,output);}if(tag.value==3u64){return host.dataset(context,output);}if(tag.value==4u64){return host.initialized(context,output);}if(tag.value==5u64){return host.stored(context,output);}if(tag.value==6u64){return host.external_atomic(context,output);}return ReadStatus::ContractViewAccess;}
