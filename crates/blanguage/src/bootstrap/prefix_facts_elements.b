module bootstrap.prefix_facts_elements;
import bootstrap.proof_origins;
import bootstrap.fact_key;
import bootstrap.proof_range_storage;
import bootstrap.proof_ranges;
import bootstrap.known_bits;
import bootstrap.scalar_fold;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.names;
import bootstrap.prefix_facts_proof;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";
u8 element_path_byte(Text path,u64 at) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(path.bytes)+at));
}
Text element_path_slice(Text path,u64 at,u64 end) on cpu {
    return Text(unsafe_address(address_bits(path.bytes)+at),end-at);
}
ElementDeclaration impl_bind_element_declaration(address rows, u64 count, u64 first,
    address context, ElementDeclarationHost host) on cpu
    requires nonzero(host.read) requires nonzero(host.dataset) requires nonzero(host.member)
    requires nonzero(host.selected) requires nonzero(host.component_u32) {
    u64 index = first;
    while (index < count) {
        let declaration = host.read(rows,index);
        if (declaration.predicate != PrefixPredicate::Index
            && declaration.predicate != PrefixPredicate::Range
            && declaration.predicate != PrefixPredicate::Nonzero) {
            index += 1u64;
            continue;
        }
        if (declaration.kind != 0) {
            return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Output);
        }

        let path = declaration.data;
        u64 root_end = 0u64;
        while (root_end + 2u64 < path.length) {
            if (element_path_byte(path,root_end) == 91
                && element_path_byte(path,root_end+1u64) == 42
                && element_path_byte(path,root_end+2u64) == 93) { break; }
            root_end += 1u64;
        }
        if (root_end + 2u64 >= path.length) {
            return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Path);
        }

        let dataset = host.dataset(context,element_path_slice(path,0u64,root_end),1);
        if (dataset.found == 0) {
            return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Resource);
        }
        if (dataset.readable == 0) {
            return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Access);
        }

        u64 start = root_end + 3u64;
        u64 end = start;
        while (end < path.length) {
            if (element_path_byte(path,end) == 46) {
                if (end != start && host.member(context,element_path_slice(path,start,end),index) == 0) {
                    return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Member);
                }
                start = end + 1u64;
            }
            end += 1u64;
        }
        if (end != start && host.member(context,element_path_slice(path,start,end),index) == 0) {
            return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Member);
        }

        u64 target = 0u64;
        if (declaration.predicate == PrefixPredicate::Index) {
            let layout = host.selected(context);
            if (layout.numeric == 0) {
                return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::IndexType);
            }
            u64 component = 0u64;
            while (component < layout.components) {
                if (host.component_u32(context,component) == 0) {
                    return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::IndexType);
                }
                component += 1u64;
            }
            let resource = host.dataset(context,declaration.count,0);
            if (resource.found == 0) {
                return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::IndexTarget);
            }
            target = resource.binding;
        }
        return ElementDeclaration(index,dataset.binding,target,ElementDeclarationState::Ready);
    }
    return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::End);
}
u64 impl_order_element_requirements(address facts,u64 count,ElementOrderHost host) on cpu
    requires nonzero(host.before) requires nonzero(host.swap) {
    if (count < 2u64) { return count; }
    let heap = GetProcessHeap();
    let indices = HeapAlloc(heap,0,count*size_of<u64>());
    if (indices == address()) { abort(); }
    u64 at = 0u64;
    while (at < count) {
        unsafe_position<u64>(unsafe_address(address_bits(indices)+at*size_of<u64>())) = at;
        at += 1u64;
    }
    sort_rows<u64>(indices,count,facts,host.before);

    at = 0u64;
    while (at < count) {
        u64 slot = at;
        address entry = unsafe_address(address_bits(indices)+slot*size_of<u64>());
        u64 next = unsafe_position<u64>(entry);
        while (next != at) {
            host.swap(facts,slot,next);
            unsafe_position<u64>(entry) = slot;
            slot = next;
            entry = unsafe_address(address_bits(indices)+slot*size_of<u64>());
            next = unsafe_position<u64>(entry);
        }
        unsafe_position<u64>(entry) = slot;
        at += 1u64;
    }
    HeapFree(heap,0,indices);

    u64 unique = 1u64;
    u64 read = 1u64;
    while (read < count) {
        u64 prior = unique - 1u64;
        if (host.before(address_of(prior),address_of(read),facts)) {
            if (unique != read) { host.swap(facts,unique,read); }
            unique += 1u64;
        }
        read += 1u64;
    }
    return unique;
}
usize element_contract_component(cfn<ElementContractField,address,usize> field,address layout,u32 word) on cpu
    requires nonzero(field) {
    usize component=0u64;
    while(field(layout,component).span.word!=word){component+=1u64;}
    return component;
}
address element_range_slot(address column,usize component) on cpu {
    let width=max(unsafe_position<ProofColumn>(column).count,component+1u64);
    let rows=proof_range_column_resize(column,width,true);
    return proof_field_address(rows,component,size_of<ProofRangeStorage>());
}
address element_domain_slot(address column,usize component) on cpu {
    let width=max(unsafe_position<ProofColumn>(column).count,component+1u64);
    let rows=proof_column_resize(column,ProofColumnKind::Domains,width);
    return proof_field_address(rows,component,size_of<OrderedTree>());
}
void impl_proof_record_mark_nonzero(address proof,usize component) on cpu {
    set_element_nonzero(proof_record_columns(proof).nonzero,component);
}
ElementProofView impl_proof_record_element(address proof,usize component,address full) on cpu {
    return borrowed_element_proof(proof_record_columns(proof),component,full);
}
void restrict_element_range_slot(address slot,RangeInput requirement) on cpu requires nonzero(requirement.get) {
    ProofRangeStorage required=ProofRangeStorage(0u64,BitRange(0u64,0u64));
    let wanted=address_of(required);
    usize at=0u64;
    while(at<requirement.count){
        proof_range_push(wanted,requirement.get(requirement.values,at));
        at+=1u64;
    }
    proof_range_finish(wanted,requirement.count);
    intersect_element_proof(slot,RangeInput(proof_range_records(wanted),
        unsafe_position<ProofRangeStorage>(wanted).count,c_function(proof_range_record)));
    proof_range_drop(wanted);
}
void impl_restrict_element_proof(address proof,usize component,RangeInput requirement) on cpu
    requires nonzero(requirement.get) {
    restrict_element_range_slot(element_range_slot(proof_record_columns(proof).ranges,component),requirement);
}
void impl_assume_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range) {
    usize at=0u64;
    while(at<count){
        let fact=input.requirement(required,at);
        let buffer=input.buffer(input.environment,fact.binding);
        let component=element_contract_component(input.field,buffer.layout,fact.word);
        let place=element_proof_slot(proofs,fact.binding,1);
        let proof=prefix_field_value(proofs,place.row);
        if(place.inserted!=0){initialize_proof_record(proof);}
        let fields=proof_record_columns(proof);
        let range=element_range_slot(fields.ranges,component);
        if(fact.index!=0){
            IndexDomainKey key;
            let raw=unsafe_address(address_bits(address_of(key)));
            unsafe_position<DomainKind>(raw)=DomainKind::Data;
            unsafe_position<u64>(unsafe_address(address_bits(raw)+8u64))=fact.target;
            constrain_proof_range(range,4294967295u64);
            domain_tree_insert(element_domain_slot(fields.domains,component),raw);
        }else{
            restrict_element_range_slot(range,RangeInput(fact.ranges,fact.count,input.range));
            if(fact.known.mask!=0u64){
                IndexDomainKey key;
                let raw=unsafe_address(address_bits(address_of(key)));
                unsafe_position<DomainKind>(raw)=DomainKind::KnownBits;
                write_known_bits_cast(raw,unsafe_position<u8>(fact.scalar),fact.known.mask,fact.known.value);
                if(fact.known.value!=0u64){set_element_nonzero(fields.nonzero,component);}
                domain_tree_insert(element_domain_slot(fields.domains,component),raw);
            }
        }
        at+=1u64;
    }
}
RangeSetProjection element_numeric_projection(FactScalarView scalar,u32 nonzero) on cpu {
    return RangeSetProjection(0u64,scalar.mask,scalar.bias,u32(scalar.kind<=1 && nonzero!=0));
}
BitPattern element_numeric_bits(ElementProofView proof,FactScalarView scalar) on cpu {
    if(scalar.kind>1){return BitPattern(0u64,0u64);}
    return known_proof(scalar.mask,scalar.bias,proof.ranges,proof.count,c_function(proof_range_record),proof.domains);
}
u32 element_view_covers(ElementProofView proof,address scalar,BitPattern known,RangeInput required) on cpu
    requires nonzero(required.get) {
    let encoding=inspect_fact_scalar(scalar);
    let facts=RangeSetRequirement(encoding.bias,element_numeric_bits(proof,encoding),known,
        required.values,required.count,required.get);
    let records=proof.ranges;
    return u32(range_set_covers_projected(address_of(records),proof.count,c_function(proof_range_side),
        element_numeric_projection(encoding,proof.nonzero),facts));
}
u32 impl_proof_element_covers(address proof,usize component,address scalar,BitPattern known,RangeInput required) on cpu
    requires nonzero(required.get) {
    let full=BitRange(0u64,18446744073709551615u64);
    let value=impl_proof_record_element(proof,component,address_of(full));
    return element_view_covers(value,scalar,known,required);
}
bool element_index_accepted(ElementProofView proof,usize target,ElementContractInput input,cfn<u32,address,usize,usize> same_length) on cpu
    requires nonzero(input.buffer) requires nonzero(same_length) {
    if(proof.domains!=address()){
        FactCursor cursor=domain_tree_cursor(proof.domains);
        while(true){
            let key=domain_tree_next(proof.domains,address_of(cursor),0);
            if(key==address()){break;}
            if(unsafe_position<DomainKind>(key)==DomainKind::Data){
                let binding=unsafe_position<u64>(unsafe_address(address_bits(key)+8u64));
                if(same_length(input.environment,binding,target)!=0){return true;}
            }
        }
    }
    let records=proof.ranges;
    let bounds=range_set_projected_hull(address_of(records),proof.count,c_function(proof_range_side),
        RangeSetProjection(0u64,4294967295u64,0u64,proof.nonzero));
    return bounds.lower>bounds.upper || bounds.upper<u64(input.buffer(input.environment,target).count);
}
u32 impl_prove_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input,cfn<u32,address,usize,usize> same_length) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range) requires nonzero(same_length) {
    let full=BitRange(0u64,18446744073709551615u64);
    usize at=0u64;
    while(at<count){
        let fact=input.requirement(required,at);
        let buffer=input.buffer(input.environment,fact.binding);
        if(buffer.empty==0){
            let place=element_proof_slot(proofs,fact.binding,0);
            if(place.row==address()){return 0;}
            let component=element_contract_component(input.field,buffer.layout,fact.word);
            let proof=impl_proof_record_element(prefix_field_value(proofs,place.row),component,address_of(full));
            if(fact.index!=0){
                if(!element_index_accepted(proof,fact.target,input,same_length)){return 0;}
            }else if(element_view_covers(proof,fact.scalar,fact.known,RangeInput(fact.ranges,fact.count,input.range))==0){return 0;}
        }
        at+=1u64;
    }
    return 1;
}
ApplicationElementStep impl_next_application_element_requirement(address requirements,usize count,usize start,
    ApplicationElementInput input) on cpu
    requires nonzero(input.source) requires nonzero(input.field) requires nonzero(input.requirement) {
    usize at=start;
    while(at<count){
        let fact=input.requirement(requirements,at);
        let source=input.source(input.data,fact.binding);
        at+=1u64;
        if(source.empty==0){
            let component=element_contract_component(input.field,source.layout,source.root_offset+fact.word);
            return ApplicationElementStep(at,fact.binding,component,1);
        }
    }
    return ApplicationElementStep(at,0u64,0u64,0);
}
u32 impl_prove_application_element(address requirements,usize at,address proof,
    cfn<ElementContractFact,address,usize> requirement,cfn<BitRange,address,usize> range,
    address context,cfn<u32,address,usize> index) on cpu
    requires nonzero(requirement) requires nonzero(range) requires nonzero(index) {
    let fact=requirement(requirements,at);
    if(fact.index!=0){return index(context,fact.target);}
    return impl_proof_element_covers(proof,0u64,fact.scalar,fact.known,RangeInput(fact.ranges,fact.count,range));
}
void impl_proof_element_ranges(address proof,usize component,address scalar,address output) on cpu {
    let full=BitRange(0u64,18446744073709551615u64);
    let value=impl_proof_record_element(proof,component,address_of(full));
    project_element_view_ranges(value,scalar,output);
}
void project_element_view_ranges(ElementProofView value,address scalar,address output) on cpu {
    let records=value.ranges;
    range_set_project(address_of(records),value.count,c_function(proof_range_side),output,c_function(proof_range_push),
        element_numeric_projection(inspect_fact_scalar(scalar),value.nonzero));
}
void emit_element_range(usize binding,ElementContractField field,ElementProofView proof,ElementContractOutput output) on cpu
    requires nonzero(output.emit) {
    let scalar=inspect_fact_scalar(field.scalar);
    let known=element_numeric_bits(proof,scalar);
    ProofRangeStorage result=ProofRangeStorage(0u64,BitRange(0u64,0u64));
    let storage=unsafe_address(address_bits(address_of(result)));
    project_element_view_ranges(proof,field.scalar,storage);
    let ranges=proof_range_records(storage);
    let count=unsafe_position<ProofRangeStorage>(storage).count;
    if(visible_element_range(scalar,RangeInput(ranges,count,c_function(proof_range_record)),known)){
        output.emit(output.context,ElementContractFact(binding,field.span.word,0,0u64,field.scalar,known,ranges,count));
    }
    proof_range_drop(storage);
}
void impl_emit_element_contracts(address proof,usize binding,ElementContractBuffer layout,u32 indices,
    cfn<ElementContractField,address,usize> field,ElementContractOutput output) on cpu
    requires nonzero(field) requires nonzero(output.next)
    requires nonzero(output.emit) {
    // Whole dataset fields and write intervals are in physical byte order.
    let fields=proof_record_columns(proof);
    let full=BitRange(0u64,18446744073709551615u64);
    let filtered=output.writes!=address();
    PrefixWrite written=PrefixWrite(0,0,0);
    if(filtered){written=output.next(output.writes);}
    usize at=0u64;
    while(at<layout.width){
        let selected=field(layout.layout,at);
        if(filtered){
            while(written.present!=0 && written.end<=selected.span.word){written=output.next(output.writes);}
            if(written.present==0){return;}
        }
        if(!filtered || element_write_overlaps(ElementWriteSpan(written.start,written.end),selected.span)){
            let value=borrowed_element_proof(fields,at,address_of(full));
            emit_element_range(binding,selected,value,output);
            if(indices!=0 && u32(unsafe_position<u8>(selected.scalar))==u32(BuiltinScalar::U32) && value.domains!=address()){
                FactCursor cursor=domain_tree_cursor(value.domains);
                while(true){
                    let key=domain_tree_next(value.domains,address_of(cursor),0);
                    if(key==address()){break;}
                    if(unsafe_position<DomainKind>(key)==DomainKind::Data){
                        let target=unsafe_position<u64>(unsafe_address(address_bits(key)+8u64));
                        output.emit(output.context,ElementContractFact(binding,selected.span.word,1,target,address(),
                            BitPattern(0u64,0u64),address(),0u64));
                    }
                }
            }
        }
        at+=1u64;
    }
}
BitRange impl_proof_element_hull(address proof,usize component,address scalar) on cpu {
    let full=BitRange(0u64,18446744073709551615u64);
    let value=impl_proof_record_element(proof,component,address_of(full));
    let records=value.ranges;
    return range_set_projected_hull(address_of(records),value.count,c_function(proof_range_side),
        element_numeric_projection(inspect_fact_scalar(scalar),value.nonzero));
}
