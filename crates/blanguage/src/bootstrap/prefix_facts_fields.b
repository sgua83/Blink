module bootstrap.prefix_facts_fields;
import bootstrap.proof_origins;
import bootstrap.condition_slot_fields;
import bootstrap.fact_key;
import bootstrap.proof_range_storage;
import bootstrap.proof_ranges;
import codec.scalar_ranges;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.clause_storage;
import bootstrap.prefix_facts_proof;

struct ProofFieldInput {
    address origins;
    address conditions;
    address ranges;
    usize range_count;
    address domains;
    usize domain_count;
    address nonzero;
    usize nonzero_count;
};
struct ProofFieldOutput { address origins; address conditions; address ranges; address domains; address nonzero; };
ProofFieldInput proof_field_input(ProofRecordColumns fields) on cpu {
    let ranges=unsafe_position<ProofColumn>(fields.ranges);
    let domains=unsafe_position<ProofColumn>(fields.domains);
    let nonzero=unsafe_position<ProofColumn>(fields.nonzero);
    return ProofFieldInput(fields.origins,fields.conditions,ranges.rows,ranges.count,
        domains.rows,domains.count,nonzero.rows,nonzero.count);
}
ProofFieldOutput resize_proof_numeric(ProofRecordColumns fields,usize ranges,usize domains,usize nonzero,bool full) on cpu {
    return ProofFieldOutput(fields.origins,fields.conditions,
        proof_range_column_resize(fields.ranges,ranges,full),
        proof_column_resize(fields.domains,ProofColumnKind::Domains,domains),
        proof_column_resize(fields.nonzero,ProofColumnKind::Nonzero,nonzero));
}
void project_element_domain_row(address nonzero,usize component,address original,address ranges,address domains,
    ElementProjectionHost host) on cpu requires nonzero(host.target) {
    let full=BitRange(0u64,18446744073709551615u64);
    FactCursor cursor=domain_tree_cursor(original);
    while(true){
        let key=domain_tree_next(original,address_of(cursor),0);
        if(key==address()){break;}
        let kind=unsafe_position<DomainKind>(key);
        if(kind==DomainKind::KnownBits){
            if(inspect_domain_cast(key).value!=0u64){set_element_nonzero(nonzero,component);}
            domain_tree_insert(domains,key);
        }else if(kind==DomainKind::Data){
            let binding=unsafe_position<u64>(unsafe_address(address_bits(key)+8u64));
            let bound=borrowed_element_proof(proof_record_columns(host.target(host.context,binding)),0u64,address_of(full));
            if(bound.domains!=address()){domain_tree_append(domains,bound.domains);}
            intersect_element_proof(ranges,RangeInput(bound.ranges,bound.count,c_function(proof_range_record)));
        }
    }
}
void impl_project_element_domains(address proof,usize component,address original,
    ElementProjectionHost host) on cpu requires nonzero(host.target) {
    let fields=proof_record_columns(proof);
    let ranges=proof_range_column_row(fields.ranges,component);
    let domains=unsafe_position<ProofColumn>(fields.domains).rows;
    project_element_domain_row(fields.nonzero,component,original,ranges,
        proof_field_address(domains,component,size_of<OrderedTree>()),host);
}
usize proof_field_index(address components,usize ordinal) on cpu {
    return unsafe_position<usize>(proof_field_address(components,ordinal,size_of<usize>()));
}
bool complete_proof_selection(address components,usize count,usize width) on cpu {
    if(count!=width){return false;}
    usize component=0u64;
    while(component<count){
        if(proof_field_index(components,component)!=component){return false;}
        component+=1u64;
    }
    return true;
}
extern "C" void impl_project_element_facts(address output,address source_proof,address components,
    usize count,usize width,ElementProjectionHost host) on cpu requires nonzero(host.target) {
    let original=proof_field_input(proof_record_columns(source_proof));
    let full=components==address() || complete_proof_selection(components,count,width);
    let domains=full ? original.domain_count : count;
    let ranges=full ? max(original.range_count,domains) : count;
    let fields=proof_record_columns(output);
    let range_rows=proof_range_column_resize(fields.ranges,ranges,false);
    let domain_rows=proof_column_resize(fields.domains,ProofColumnKind::Domains,domains);
    usize component=0u64;
    while(component<ranges){
        let source=full ? component : proof_field_index(components,component);
        let range=proof_field_address(range_rows,component,size_of<ProofRangeStorage>());
        if(source<original.range_count){
            proof_range_clone(proof_field_address(original.ranges,source,size_of<ProofRangeStorage>()),range);
        }else{
            proof_range_push(range,BitRange(0u64,18446744073709551615u64));
        }
        if(component<domains && source<original.domain_count){
            let domain=proof_field_address(domain_rows,component,size_of<OrderedTree>());
            let original_domain=proof_field_address(original.domains,source,size_of<OrderedTree>());
            project_element_domain_row(fields.nonzero,component,original_domain,range,domain,host);
        }
        component+=1u64;
    }
}
ProofFieldInput empty_proof_fields() on cpu {
    return ProofFieldInput(address(),address(),address(),0u64,address(),0u64,address(),0u64);
}
void replace_proof_field(ProofFieldOutput output,usize component,ProofFieldInput original,usize source) on cpu {
    origin_rows_replace_field(output.origins,component,original.origins,source);
    condition_slots_replace_field(output.conditions,component,original.conditions,source);

    let ranges=proof_field_address(output.ranges,component,size_of<ProofRangeStorage>());
    proof_range_drop(ranges);
    if(source<original.range_count){
        proof_range_clone(proof_field_address(original.ranges,source,size_of<ProofRangeStorage>()),ranges);
    }else{
        proof_range_push(ranges,BitRange(0u64,18446744073709551615u64));
    }

    let domains=proof_field_address(output.domains,component,size_of<OrderedTree>());
    fact_tree_clear(domains);
    if(source<original.domain_count){
        domain_tree_copy(proof_field_address(original.domains,source,size_of<OrderedTree>()),domains);
    }

    let nonzero=proof_field_address(output.nonzero,component,1u64);
    unsafe_position<u8>(nonzero)=source<original.nonzero_count
        ? unsafe_position<u8>(proof_field_address(original.nonzero,source,1u64)) : u8(0);
}
ProofFieldOutput prepare_proof_write(ProofRecordColumns fields,usize width) on cpu {
    let output=resize_proof_numeric(fields,width,width,width,true);
    origin_rows_resize(output.origins,width);
    condition_slots_resize(output.conditions,width);
    return output;
}
void reset_proof_fields(ProofRecordColumns fields,usize width,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    proof_owned_column_resize(fields.views,width,host.views);
    clear_proof_numeric(fields);
    proof_owned_column_clear(fields.addresses,host.addresses);
}
void resize_proof_storage(ProofRecordColumns output,usize width,bool addresses,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    proof_owned_column_resize(output.views,width,host.views);
    if(addresses){proof_owned_column_resize(output.addresses,width,host.addresses);}
}
void copy_proof_storage_row(ProofRecordColumns output,usize at,ProofRecordColumns source,usize component,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy) {
    let views=unsafe_position<ProofColumn>(output.views);
    proof_owned_column_replace_row(source.views,component,proof_field_address(views.rows,at,host.views.stride),host.views);
    let addresses=unsafe_position<ProofColumn>(output.addresses);
    if(addresses.count!=0u64){
        proof_owned_column_replace_row(source.addresses,component,
            proof_field_address(addresses.rows,at,host.addresses.stride),host.addresses);
    }
}
void move_proof_storage_row(ProofRecordColumns output,usize at,ProofRecordColumns source,usize component,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    let views=unsafe_position<ProofColumn>(output.views);
    proof_owned_column_move_row(source.views,component,proof_field_address(views.rows,at,host.views.stride),host.views);
    let addresses=unsafe_position<ProofColumn>(output.addresses);
    if(addresses.count!=0u64){
        proof_owned_column_move_row(source.addresses,component,
            proof_field_address(addresses.rows,at,host.addresses.stride),host.addresses);
    }
}
extern "C" void impl_assign_proof_fields(address proof,address fresh,address components,usize count,usize width) on cpu {
    let output=prepare_proof_write(proof_record_columns(proof),width);
    let original=proof_field_input(proof_record_columns(fresh));
    usize source=0u64;
    while(source<count){
        replace_proof_field(output,proof_field_index(components,source),original,source);
        source+=1u64;
    }
}
extern "C" void impl_forget_proof_fields(address proof,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    let fields=proof_record_columns(proof);
    if(complete_proof_selection(components,count,width)){
        reset_proof_fields(fields,width,host);
        return;
    }
    resize_proof_storage(fields,width,unsafe_position<ProofColumn>(fields.addresses).count!=0u64,host);
    let output=prepare_proof_write(fields,width);
    let original=empty_proof_fields();
    usize at=0u64;
    while(at<count){
        let component=proof_field_index(components,at);
        replace_proof_field(output,component,original,0u64);
        proof_owned_column_reset_row(fields.addresses,component,host.addresses);
        at+=1u64;
    }
}
extern "C" void impl_select_proof_fields(address output,address source,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy) {
    if(complete_proof_selection(components,count,width)){
        copy_proof_fields(output,source,host);
        return;
    }
    let fields=proof_record_columns(output);
    let source_fields=proof_record_columns(source);
    resize_proof_storage(fields,count,unsafe_position<ProofColumn>(source_fields.addresses).count!=0u64,host);
    let selected=prepare_proof_write(fields,count);
    let original=proof_field_input(source_fields);
    usize at=0u64;
    while(at<count){
        let component=proof_field_index(components,at);
        replace_proof_field(selected,at,original,component);
        copy_proof_storage_row(fields,at,source_fields,component,host);
        at+=1u64;
    }
}
extern "C" void impl_write_element_proof(PrefixFieldTree proofs,usize binding,ElementWriteSpan write,
    address layout,usize width,address fresh,cfn<ElementComponentSpan,address,usize> field,
    ProofStorageRows host) on cpu requires nonzero(proofs.stride) requires nonzero(field)
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    let present=fresh!=address();
    let place=element_proof_slot(proofs,binding,u32(present));
    if(place.row==address()){return;}
    let proof=prefix_field_value(proofs,place.row);
    if(place.inserted!=0){initialize_proof_record(proof);}
    let fields=proof_record_columns(proof);
    // Whole dataset fields are in physical byte order.
    let complete=width==0u64 || (element_write_overlaps(write,field(layout,0u64)) &&
        element_write_overlaps(write,field(layout,width-1u64)));
    if(complete){
        reset_proof_fields(fields,width,host);
        if(!present){return;}
    }else{
        resize_proof_storage(fields,width,unsafe_position<ProofColumn>(fields.addresses).count!=0u64,host);
    }
    let output=prepare_proof_write(fields,width);
    let original=present ? proof_field_input(proof_record_columns(fresh)) : empty_proof_fields();
    usize component=0u64;
    while(component<width){
        if(complete || element_write_overlaps(write,field(layout,component))){
            replace_proof_field(output,component,original,component);
            if(!complete){proof_owned_column_reset_row(fields.addresses,component,host.addresses);}
        }
        component+=1u64;
    }
}
extern "C" void impl_copy_selected_proof_fields(address proof,address source,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy) {
    if(complete_proof_selection(components,count,width)){
        copy_proof_fields(proof,source,host);
        return;
    }
    let fields=proof_record_columns(proof);
    let source_fields=proof_record_columns(source);
    let addresses=unsafe_position<ProofColumn>(fields.addresses).count!=0u64
        || unsafe_position<ProofColumn>(source_fields.addresses).count!=0u64;
    resize_proof_storage(fields,width,addresses,host);
    let output=prepare_proof_write(fields,width);
    let original=proof_field_input(source_fields);
    usize at=0u64;
    while(at<count){
        let component=proof_field_index(components,at);
        replace_proof_field(output,component,original,component);
        copy_proof_storage_row(fields,component,source_fields,component,host);
        at+=1u64;
    }
}
extern "C" void impl_move_proof_fields(address proof,address fresh,address components,usize count,usize width,
    u32 same_indices,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    let fields=proof_record_columns(proof);
    if(complete_proof_selection(components,count,width)){
        clear_proof_numeric(fields);
        proof_owned_column_clear(fields.views,host.views);
        proof_owned_column_clear(fields.addresses,host.addresses);
        unsafe_position<ProofRecord>(proof)=unsafe_position<ProofRecord>(fresh);
        initialize_proof_record(fresh);
        return;
    }
    let source_fields=proof_record_columns(fresh);
    let addresses=unsafe_position<ProofColumn>(fields.addresses).count!=0u64
        || unsafe_position<ProofColumn>(source_fields.addresses).count!=0u64;
    resize_proof_storage(fields,width,addresses,host);
    let output=prepare_proof_write(fields,width);
    let original=proof_field_input(source_fields);
    usize at=0u64;
    while(at<count){
        let component=proof_field_index(components,at);
        let source=same_indices!=0 ? component : at;
        origin_rows_move_field(output.origins,component,original.origins,source);
        condition_slots_move_field(output.conditions,component,original.conditions,source);

        let ranges=proof_field_address(output.ranges,component,size_of<ProofRangeStorage>());
        proof_range_drop(ranges);
        if(source<original.range_count){
            let row=proof_field_address(original.ranges,source,size_of<ProofRangeStorage>());
            unsafe_position<ProofRangeStorage>(ranges)=unsafe_position<ProofRangeStorage>(row);
            unsafe_position<ProofRangeStorage>(row)=ProofRangeStorage(0u64,BitRange(0u64,0u64));
        }else{
            proof_range_push(ranges,BitRange(0u64,18446744073709551615u64));
        }

        let domains=proof_field_address(output.domains,component,size_of<OrderedTree>());
        fact_tree_clear(domains);
        if(source<original.domain_count){
            let row=proof_field_address(original.domains,source,size_of<OrderedTree>());
            unsafe_position<OrderedTree>(domains)=unsafe_position<OrderedTree>(row);
            unsafe_position<OrderedTree>(row)=OrderedTree(address(),0u64,0u64,0u64);
        }
        unsafe_position<u8>(proof_field_address(output.nonzero,component,1u64))=source<original.nonzero_count
            ? unsafe_position<u8>(proof_field_address(original.nonzero,source,1u64)) : u8(0);
        move_proof_storage_row(fields,component,source_fields,source,host);
        at+=1u64;
    }
}
void conjoin_proof_range(address storage,ProofFieldInput original,usize component,u64 limit) on cpu {
    if(component<original.range_count){
        let row=proof_field_address(original.ranges,component,size_of<ProofRangeStorage>());
        intersect_element_proof(storage,RangeInput(proof_range_records(row),
            unsafe_position<ProofRangeStorage>(row).count,c_function(proof_range_record)));
    }
    if(limit!=18446744073709551615u64){constrain_proof_range(storage,limit);}
}
u64 conjoin_proof_domains(address output,address original,address nonzero,u32 apply_bounds) on cpu {
    FactCursor cursor=domain_tree_cursor(original);
    u64 limit=18446744073709551615u64;
    while(true){
        let key=domain_tree_next(original,address_of(cursor),0);
        if(key==address()){return limit;}
        if(apply_bounds!=0){
            let kind=unsafe_position<DomainKind>(key);
            if(kind==DomainKind::Fixed){
                let payload=unsafe_address(address_bits(key)+4u64);
                limit=min(limit,u64(unsafe_position<u32>(payload)));
            }else if(kind==DomainKind::Data || kind==DomainKind::Tile ||
                     kind==DomainKind::View || kind==DomainKind::ApplicationData){
                limit=min(limit,4294967295u64);
            }else if(kind==DomainKind::KnownBits && inspect_domain_cast(key).value!=0u64){
                unsafe_position<u8>(nonzero)=u8(1);
            }
        }
        domain_tree_insert(output,key);
    }
}
void conjoin_proof_numeric(ProofFieldOutput output,ProofFieldInput original,usize component,u32 apply_bounds) on cpu {
    let nonzero=proof_field_address(output.nonzero,component,1u64);
    if(component<original.nonzero_count &&
        unsafe_position<u8>(proof_field_address(original.nonzero,component,1u64))!=u8(0)){
        unsafe_position<u8>(nonzero)=u8(1);
    }
    u64 limit=18446744073709551615u64;
    if(component<original.domain_count){
        let target=proof_field_address(output.domains,component,size_of<OrderedTree>());
        let domains=proof_field_address(original.domains,component,size_of<OrderedTree>());
        limit=conjoin_proof_domains(target,domains,nonzero,apply_bounds);
    }
    conjoin_proof_range(proof_field_address(output.ranges,component,size_of<ProofRangeStorage>()),original,component,limit);
}
extern "C" void impl_conjoin_proof_fields(address proof,address source,usize width) on cpu {
    let output=resize_proof_numeric(proof_record_columns(proof),width,width,width,true);
    let original=proof_field_input(proof_record_columns(source));
    condition_slots_resize(output.conditions,width);
    usize component=0u64;
    while(component<width){
        conjoin_proof_numeric(output,original,component,1);
        condition_slots_conjoin_field(output.conditions,component,original.conditions);
        component+=1u64;
    }
}
extern "C" void impl_share_proof_length(address proof,address source) on cpu {
    let fields=proof_record_columns(proof);
    let ranges=max(unsafe_position<ProofColumn>(fields.ranges).count,1u64);
    let domains=max(unsafe_position<ProofColumn>(fields.domains).count,1u64);
    let nonzero=max(unsafe_position<ProofColumn>(fields.nonzero).count,1u64);
    let output=resize_proof_numeric(fields,ranges,domains,nonzero,true);
    let original=proof_field_input(proof_record_columns(source));
    origin_rows_merge_first(output.origins,original.origins);
    conjoin_proof_numeric(output,original,0u64,0);
}
