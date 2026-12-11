module bootstrap.sparse_proof_columns;
import bootstrap.clause_storage;
import bootstrap.condition_slot_fields;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_columns;
import bootstrap.proof_facts;
import bootstrap.proof_ranges;
import bootstrap.scalar_values;
import bootstrap.proof_range_storage;
import bootstrap.scalar_fold;
import codec.scalar_ranges;

bool numeric_proof_domain(DomainKind kind) on cpu {
    return kind==DomainKind::KnownBits||kind==DomainKind::Upper||kind==DomainKind::Lower
        ||kind==DomainKind::Room||kind==DomainKind::Sum||kind==DomainKind::Shifted
        ||kind==DomainKind::Offset||kind==DomainKind::CommonRange||kind==DomainKind::Computed
        ||kind==DomainKind::Floating;
}

enum ProofDomainKind:u32 { Other=0; FixedLength=1; ResourceLength=2; KnownBits=3; Numeric=4; };
struct ProofDomainView { ProofDomainKind kind; u64 value; };

ProofDomainView describe_proof_domain(address domain) on cpu {
    let kind=unsafe_position<DomainKind>(domain);
    if(kind==DomainKind::Fixed){
        let count=unsafe_position<u32>(unsafe_address(address_bits(domain)+4u64));
        return ProofDomainView(ProofDomainKind::FixedLength,u64(count));
    }
    if(kind==DomainKind::Data||kind==DomainKind::Tile||kind==DomainKind::View||kind==DomainKind::ApplicationData){
        return ProofDomainView(ProofDomainKind::ResourceLength,0u64);
    }
    if(kind==DomainKind::KnownBits){
        return ProofDomainView(ProofDomainKind::KnownBits,inspect_domain_cast(domain).value);
    }
    if(numeric_proof_domain(kind)){return ProofDomainView(ProofDomainKind::Numeric,0u64);}
    return ProofDomainView(ProofDomainKind::Other,0u64);
}

extern "C" void extend_numeric_proof_domains(address destination,address source) on cpu {
    FactCursor cursor=domain_tree_cursor(source);
    address current=domain_tree_next(source,address_of(cursor),0);
    while(current!=address()){
        if(numeric_proof_domain(unsafe_position<DomainKind>(current))){
            domain_tree_insert(destination,current);
        }
        current=domain_tree_next(source,address_of(cursor),0);
    }
}

extern "C" void restrict_proof_range(address range,u64 lower,u64 upper) on cpu {
    let count=unsafe_position<ProofRangeStorage>(range).count;
    ProofRangeStorage clipped=ProofRangeStorage(0u64,BitRange(0u64,0u64));
    let output=unsafe_address(address_bits(address_of(clipped)));
    range_set_restrict(RangeRecords(proof_range_records(range),count),output,lower,upper);
    proof_range_drop(range);
    unsafe_position<ProofRangeStorage>(range)=clipped;
}

extern "C" void bound_proof_range(address range,u64 limit) on cpu {
    if(limit==0u64){proof_range_drop(range);return;}
    restrict_proof_range(range,0u64,limit-1u64);
}

void bind_proof_domain_columns(ProofDomainColumns columns,address domain) on cpu {
    let update=proof_domain_update(domain,describe_proof_domain(domain));
    if(update.nonzero){unsafe_position<u8>(columns.nonzero)=u8(1);}
    if(update.range==ProofRangeUpdate::Bound){bound_proof_range(columns.range,update.upper);}
    domain_tree_insert(columns.domains,domain);
}

address proof_column_position(address records,usize component,usize stride) on cpu {
    return unsafe_address(address_bits(records)+component*stride);
}

address sparse_proof_domain(address proof,usize component) on cpu {
    ProofRecordColumns cols=proof_record_columns(proof);
    ProofColumn domains=unsafe_position<ProofColumn>(cols.domains);
    return component<domains.count ? proof_column_position(domains.rows,component,size_of<OrderedTree>()) : address();
}

u32 sparse_proof_scalar(ProofScalarRows rows,usize component) on cpu {
    return u32(unsafe_position<u8>(proof_column_position(rows.records,component,rows.stride)));
}

enum ProofRangeUpdate:u32 { None=0; Clip=1; Bound=2; };
struct SparseProofUpdate {
    address domain;
    ProofRangeUpdate range;
    u64 lower;
    u64 upper;
    bool nonzero;
    u32 deny_branch;
};

SparseProofUpdate proof_domain_update(address domain,ProofDomainView value) on cpu {
    bool bounded=value.kind==ProofDomainKind::FixedLength||value.kind==ProofDomainKind::ResourceLength;
    u64 limit=value.kind==ProofDomainKind::ResourceLength ? 4294967295u64 : value.value;
    bool nonzero=value.kind==ProofDomainKind::KnownBits&&value.value!=0u64;
    return SparseProofUpdate(domain,bounded?ProofRangeUpdate::Bound:ProofRangeUpdate::None,0u64,limit,nonzero,0);
}

SparseProofUpdate proof_fact_update(u32 scalar_code,FactView fact) on cpu {
    SparseProofUpdate update=SparseProofUpdate(address(),ProofRangeUpdate::None,0u64,0u64,false,0);
    ScalarEncoding scalar=scalar_encoding(scalar_code);
    if(fact.kind==FactKind::Boolean&&scalar.kind==ScalarKind::Boolean){
        update.deny_branch=fact.flag==0?2:1;
    }else if(fact.kind==FactKind::Index&&scalar.kind==ScalarKind::Unsigned){
        let value=describe_proof_domain(fact.payload);
        if(scalar.width==32||value.kind==ProofDomainKind::Numeric||value.kind==ProofDomainKind::KnownBits){
            return proof_domain_update(fact.payload,value);
        }
    }else if(fact.kind==FactKind::Minimum||fact.kind==FactKind::Maximum){
        if(scalar_code==u32(unsafe_position<u8>(fact.scalar))){
            update.range=ProofRangeUpdate::Clip;
            if(fact.kind==FactKind::Minimum){
                update.lower=fact.value;
                update.upper=fact.mask;
                update.nonzero=scalar.kind!=ScalarKind::Signed&&fact.value!=0u64;
            }else{
                update.upper=fact.value;
            }
        }
    }else if(scalar.kind==ScalarKind::Unsigned||scalar.kind==ScalarKind::Signed){
        if(fact.kind==FactKind::Zero){
            u64 zero=scalar.kind==ScalarKind::Signed ? 1u64<<(u64(scalar.width)-1u64) : 0u64;
            update.range=ProofRangeUpdate::Clip;
            update.lower=zero;
            update.upper=zero;
        }else if(fact.kind==FactKind::NonZero){
            update.nonzero=true;
        }
    }
    return update;
}

void apply_sparse_range(address ranges,usize component,usize width,SparseProofUpdate update) on cpu {
    if(unsafe_position<ProofRangeColumn>(ranges).count<width){
        proof_range_column_resize(ranges,width,true);
    }
    let range=proof_range_column_row(ranges,component);
    if(update.range==ProofRangeUpdate::Bound){bound_proof_range(range,update.upper);}
    else{restrict_proof_range(range,update.lower,update.upper);}
}

void apply_sparse_nonzero(address nonzero_col,usize component,usize width) on cpu {
    ProofColumn nz=unsafe_position<ProofColumn>(nonzero_col);
    if(nz.count<width){
        proof_column_resize(nonzero_col,ProofColumnKind::Nonzero,width);
        nz=unsafe_position<ProofColumn>(nonzero_col);
    }
    unsafe_position<u8>(proof_column_position(nz.rows,component,1u64))=u8(1);
}

void apply_sparse_domain(address domains_col,usize component,usize width,address domain) on cpu {
    ProofColumn dom=unsafe_position<ProofColumn>(domains_col);
    if(dom.count<width){
        proof_column_resize(domains_col,ProofColumnKind::Domains,width);
        dom=unsafe_position<ProofColumn>(domains_col);
    }
    domain_tree_insert(proof_column_position(dom.rows,component,size_of<OrderedTree>()),domain);
}

void apply_sparse_deny(address conditions,usize component,usize width,u32 branch) on cpu {
    if(unsafe_position<OrderedTree>(conditions).count<width){condition_slots_resize(conditions,width);}
    condition_slots_deny(conditions,component,branch);
}

void apply_sparse_proof_update(address proof,usize component,SparseProofUpdate update) on cpu {
    ProofRecordColumns columns=proof_record_columns(proof);
    let width=component+1u64;
    if(update.range!=ProofRangeUpdate::None){apply_sparse_range(columns.ranges,component,width,update);}
    if(update.nonzero){apply_sparse_nonzero(columns.nonzero,component,width);}
    if(update.domain!=address()){apply_sparse_domain(columns.domains,component,width,update.domain);}
    if(update.deny_branch!=0){apply_sparse_deny(columns.conditions,component,width,update.deny_branch-1);}
}

extern "C" void bind_sparse_proof_domain(address proof,usize component,address domain) on cpu {
    let update=proof_domain_update(domain,describe_proof_domain(domain));
    apply_sparse_proof_update(proof,component,update);
}

extern "C" void refine_sparse_proof_fact(address proof,usize component,u32 scalar,FactView fact) on cpu {
    apply_sparse_proof_update(proof,component,proof_fact_update(scalar,fact));
}

extern "C" void refine_sparse_proof_fact_key(address proof,usize component,u32 scalar,address fact) on cpu {
    apply_sparse_proof_update(proof,component,proof_fact_update(scalar,inspect_fact(fact)));
}
