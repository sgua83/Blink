module bootstrap.element_proofs;
import blink.windows.native_rows;
import bootstrap.clause_storage;
import bootstrap.proof_origins;
import bootstrap.proof_ranges;
import bootstrap.proof_range_storage;
import bootstrap.proof_facts;
import bootstrap.contract_codec;
import bootstrap.condition_codec;
import codec.scalar_ranges;

address prefix_field_row(PrefixFieldTree fields, OrderedTree tree, usize position) on cpu {
    return unsafe_address(address_bits(tree.records) + (position - 1u64) * fields.stride + size_of<OrderedNode>());
}

address prefix_field_value(PrefixFieldTree tree, address row) on cpu {
    return row == address() ? address() : unsafe_address(address_bits(row) + tree.value);
}

extern "C" i32 compare_element_binding(address key,address row) on cpu {
    let left = unsafe_position<u64>(key);
    let right = unsafe_position<u64>(row);
    return left < right ? i32(-1) : left > right ? i32(1) : i32(0);
}

extern "C" PrefixFieldSpot element_proof_slot(PrefixFieldTree tree,u64 binding,u32 create) on cpu
    requires nonzero(tree.stride) {
    let at = ordered_tree_seek(tree.owner,tree.stride,address_of(binding),c_function(compare_element_binding));
    if (at.entry != address() || create == 0) { return PrefixFieldSpot(at.entry,0); }
    let row = ordered_tree_insert_slot(tree.owner,tree.stride,at.parent,at.order);
    unsafe_position<u64>(row) = binding;
    return PrefixFieldSpot(row,1);
}

extern "C" void drop_element_proofs(PrefixFieldTree fields,cfn<void,address> drop) on cpu requires nonzero(drop) {
    let tree = unsafe_position<OrderedTree>(fields.owner);
    usize index = 1u64;
    while (index <= tree.count) {
        drop(prefix_field_value(fields,prefix_field_row(fields,tree,index)));
        index += 1u64;
    }
    fact_tree_clear(fields.owner);
}

extern "C" void visit_element_proofs(PrefixFieldTree fields,address context,cfn<void,address,u64,address> visit) on cpu
    requires nonzero(visit) {
    FactCursor cursor = ordered_tree_cursor(fields.owner,fields.stride);
    address row = ordered_tree_step(fields.owner,fields.stride,address_of(cursor),0);
    while (row != address()) {
        visit(context,unsafe_position<u64>(row),prefix_field_value(fields,row));
        row = ordered_tree_step(fields.owner,fields.stride,address_of(cursor),0);
    }
}

void visit_prefix_values(PrefixFieldTree fields,address context,cfn<void,address,address> visit) on cpu
    requires nonzero(visit) {
    FactCursor cursor = ordered_tree_cursor(fields.owner,fields.stride);
    address row = ordered_tree_step(fields.owner,fields.stride,address_of(cursor),0);
    while (row != address()) {
        visit(context,prefix_field_value(fields,row));
        row = ordered_tree_step(fields.owner,fields.stride,address_of(cursor),0);
    }
}

extern "C" void write_element_proofs(PrefixFieldTree fields, address output,
    cfn<void,address,address> write_proof, cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_proof) requires nonzero(append) {
    let tree = unsafe_position<OrderedTree>(fields.owner);
    wide(tree.count, output, append);
    FactCursor cursor = ordered_tree_cursor(fields.owner, fields.stride);
    address row = ordered_tree_step(fields.owner, fields.stride, address_of(cursor), 0);
    while (row != address()) {
        wide(unsafe_position<u64>(row), output, append);
        write_proof(prefix_field_value(fields, row), output);
        row = ordered_tree_step(fields.owner, fields.stride, address_of(cursor), 0);
    }
}

extern "C" void write_prefix_fields(PrefixFieldTree fields, address output,
    cfn<void,address,address> write_value, cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_value) requires nonzero(append) {
    let tree = unsafe_position<OrderedTree>(fields.owner);
    wide(tree.count, output, append);
    FactCursor cursor = ordered_tree_cursor(fields.owner, fields.stride);
    address row = ordered_tree_step(fields.owner, fields.stride, address_of(cursor), 0);
    while (row != address()) {
        word(unsafe_position<u32>(row), output, append);
        write_value(prefix_field_value(fields, row), output);
        row = ordered_tree_step(fields.owner, fields.stride, address_of(cursor), 0);
    }
}

extern "C" ReadStatus read_element_proofs(PrefixFieldTree fields, Bytes input, address position,
    address context, address scratch, u64 proof_size, cfn<ReadStatus,address,address> read_proof,
    cfn<void,address> drop_proof) on cpu
    requires nonzero(fields.stride) requires nonzero(read_proof) requires nonzero(drop_proof) {
    let count = fixed_value(input, unsafe_position<u64>(position), 8);
    if (count.status != ReadStatus::Success) { return count.status; }
    u64 index = 0u64;
    while (index < count.value) {
        let binding = fixed_value(input, unsafe_position<u64>(position), 8);
        if (binding.status != ReadStatus::Success) { return binding.status; }
        let status = read_proof(context, scratch);
        if (status != ReadStatus::Success) { return status; }

        let slot = element_proof_slot(fields, binding.value, 1);
        let proof = prefix_field_value(fields, slot.row);
        if (slot.inserted == 0) { drop_proof(proof); }
        copy_bytes(proof, scratch, proof_size);
        index += 1u64;
    }
    return ReadStatus::Success;
}

extern "C" i32 compare_prefix_word(address key,address row) on cpu {
    let a = unsafe_position<u32>(key);
    let b = unsafe_position<u32>(row);
    return a < b ? i32(-1) : a > b ? i32(1) : i32(0);
}

OrderedPlace seek_prefix_field(PrefixFieldTree tree, u32 word) on cpu {
    return ordered_tree_seek(tree.owner, tree.stride, address_of(word), c_function(compare_prefix_word));
}

extern "C" PrefixFieldSpot prefix_field_at(PrefixFieldTree tree, u32 word, u32 create) on cpu
    requires nonzero(tree.stride) {
    let at = seek_prefix_field(tree, word);
    if (at.entry != address() || create == 0) { return PrefixFieldSpot(at.entry, 0); }
    return PrefixFieldSpot(ordered_tree_insert_slot(tree.owner, tree.stride, at.parent, at.order), 1);
}

extern "C" void invalidate_prefix_fields(PrefixFieldTree tree, address written, usize count,
    address layout, cfn<u32,address,usize> word, cfn<void,address> drop) on cpu
    requires nonzero(tree.stride) requires nonzero(word) requires nonzero(drop) {
    if (unsafe_position<OrderedTree>(tree.owner).count == 0u64) { return; }
    usize index = 0u64;
    while (index < count) {
        let component = unsafe_position<usize>(unsafe_address(address_bits(written) + index * size_of<usize>()));
        let at = prefix_field_at(tree, word(layout, component), 0);
        if (at.row != address()) {
            drop(at.row);
            ordered_tree_erase_slot(tree.owner, tree.stride, at.row);
        }
        index += 1u64;
    }
}

void clear_proof_numeric(ProofRecordColumns fields) on cpu {
    origin_rows_clear(fields.origins);
    condition_slots_clear(fields.conditions);
    proof_range_column_clear(fields.ranges);
    proof_column_clear(fields.nonzero,ProofColumnKind::Nonzero);
    proof_column_clear(fields.domains,ProofColumnKind::Domains);
}

void copy_proof_numeric(ProofRecordColumns output,ProofRecordColumns original) on cpu {
    origin_rows_copy(original.origins,output.origins);
    condition_slots_copy(original.conditions,output.conditions);
    proof_range_column_copy(original.ranges,output.ranges);
    proof_column_copy(original.nonzero,output.nonzero,ProofColumnKind::Nonzero);
    proof_column_copy(original.domains,output.domains,ProofColumnKind::Domains);
}

extern "C" void copy_proof_fields(address result,address source,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy) {
    let output=proof_record_columns(result);
    let original=proof_record_columns(source);
    clear_proof_numeric(output);
    proof_owned_column_clear(output.views,host.views);
    proof_owned_column_clear(output.addresses,host.addresses);
    copy_proof_numeric(output,original);
    proof_owned_column_copy(original.views,output.views,host.views);
    proof_owned_column_copy(original.addresses,output.addresses,host.addresses);
}

extern "C" void copy_numeric_proof_fields(address result,address source) on cpu {
    copy_proof_numeric(proof_record_columns(result),proof_record_columns(source));
}

extern "C" void contract_write_proof_range(address storage,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let span = proof_range_span(storage);
    numeric_write_ranges(span.rows,span.count,output,append);
}

void write_proof_ranges(address owner,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let ranges=unsafe_position<ProofColumn>(owner);
    wide(ranges.count,output,append);
    u64 row=0u64;
    while(row<ranges.count){
        let range=proof_range_column_row(owner,row);
        contract_write_proof_range(range,output,append);
        row+=1u64;
    }
}

void write_proof_domains(address owner,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let column=unsafe_position<ProofColumn>(owner);
    wide(column.count,output,append);
    u64 row=0u64;
    while(row<column.count){
        let domains=unsafe_address(address_bits(column.rows)+row*size_of<OrderedTree>());
        let count=unsafe_position<OrderedTree>(domains).count;
        wide(count,output,append);
        FactCursor cursor=domain_tree_cursor(domains);
        u64 index=0u64;
        while(index<count){
            numeric_write_domain(domain_tree_next(domains,address_of(cursor),0),output,append);
            index+=1u64;
        }
        row+=1u64;
    }
}

extern "C" void contract_write_proof(address output,address proof,ContractProofWriter host,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.views) requires nonzero(host.addresses) requires nonzero(append) {
    let columns=proof_record_columns(proof);
    write_origin_rows(columns.origins,output,append);
    let conditions=unsafe_position<OrderedTree>(columns.conditions);
    encode_conditions(ConditionView(conditions.records,conditions.count,1),output,append);
    write_proof_ranges(columns.ranges,output,append);
    let nonzero=unsafe_position<ProofColumn>(columns.nonzero);
    wide(nonzero.count,output,append);
    if(nonzero.count!=0u64){append(output,nonzero.rows,nonzero.count);}
    write_proof_domains(columns.domains,output,append);
    host.views(columns.views,output);
    host.addresses(columns.addresses,output);
}

ReadStatus read_proof_ranges(Bytes input,inout u64 position,address owner) on cpu {
    let count=fixed_value(input,position,8);
    if(count.status!=ReadStatus::Success){return count.status;}
    u64 row=0u64;
    while(row<count.value){
        let target=proof_range_column_tail(owner,1u64);
        unsafe_position<ProofRangeStorage>(target)=ProofRangeStorage(0u64,BitRange(0u64,0u64));
        let status=numeric_read_ranges(input,position,target);
        if(status!=ReadStatus::Success){proof_range_drop(target);return status;}
        proof_range_column_commit(owner,1u64);
        row+=1u64;
    }
    return ReadStatus::Success;
}

ReadStatus read_proof_nonzero(Bytes input,inout u64 position,address owner) on cpu {
    let count=fixed_value(input,position,8);
    if(count.status!=ReadStatus::Success){return count.status;}
    u64 row=0u64;
    while(row<count.value){
        let truth=read_boolean(input,position);
        if(truth.status!=ReadStatus::Success){return truth.status;}
        let value=u8(truth.value);
        proof_column_push(owner,address_of(value),1u64);
        row+=1u64;
    }
    return ReadStatus::Success;
}

ReadStatus read_domain_row(Bytes input,inout u64 position,address owner) on cpu {
    let count=fixed_value(input,position,8);
    if(count.status!=ReadStatus::Success){return count.status;}
    u64 index=0u64;
    while(index<count.value){
        let key=domain_tree_key_slot(owner);
        let status=numeric_read_domain(input,position,key);
        if(status!=ReadStatus::Success){return status;}
        domain_tree_insert(owner,key);
        index+=1u64;
    }
    return ReadStatus::Success;
}

ReadStatus read_proof_domains(Bytes input,inout u64 position,address owner) on cpu {
    let count=fixed_value(input,position,8);
    if(count.status!=ReadStatus::Success){return count.status;}
    u64 row=0u64;
    while(row<count.value){
        OrderedTree domains=OrderedTree(address(),0u64,0u64,0u64);
        let target=address_of(domains);
        let status=read_domain_row(input,position,target);
        if(status!=ReadStatus::Success){fact_tree_clear(target);return status;}
        proof_column_push(owner,target,size_of<OrderedTree>());
        row+=1u64;
    }
    return ReadStatus::Success;
}

extern "C" ReadStatus contract_read_proof(Bytes input,address position,address context,address proof,
    ContractProofReader host,cfn<ReadStatus,address> invalid_reference) on cpu
    requires nonzero(host.views) requires nonzero(host.addresses) requires nonzero(invalid_reference) {
    let columns=proof_record_columns(proof);
    let origins=read_origin_rows(input,unsafe_position<u64>(position),columns.origins);
    if(origins!=ReadStatus::Success){return origins;}
    let conditions=decode_conditions(input,unsafe_position<u64>(position),columns.conditions);
    if(conditions.wire!=ReadStatus::Success){return conditions.wire;}
    if(conditions.invalid_reference!=0){return invalid_reference(context);}
    let ranges=read_proof_ranges(input,unsafe_position<u64>(position),columns.ranges);
    if(ranges!=ReadStatus::Success){return ranges;}
    let nonzero=read_proof_nonzero(input,unsafe_position<u64>(position),columns.nonzero);
    if(nonzero!=ReadStatus::Success){return nonzero;}
    let domains=read_proof_domains(input,unsafe_position<u64>(position),columns.domains);
    if(domains!=ReadStatus::Success){return domains;}
    let views=host.views(context,columns.views);
    if(views!=ReadStatus::Success){return views;}
    return host.addresses(context,columns.addresses);
}
