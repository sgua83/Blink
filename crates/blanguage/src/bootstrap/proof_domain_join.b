module bootstrap.proof_domain_join;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.fact_key;
import bootstrap.scalar_fold;
import codec.scalar_ranges;

struct DomainCursor { address domains; FactCursor position; };
struct UpperGroup { InternalUpper limit; InternalUpper following; };

InternalUpper next_upper(address input) on cpu {
    address domains=unsafe_position<DomainCursor>(input).domains;
    address cursor=address_of(unsafe_position<DomainCursor>(input).position);
    while(true){
        address key=domain_tree_next(domains,cursor,0);
        if(key==address()){return InternalUpper(address(),0,0);}
        InternalUpper limit=inspect_fact_upper(key);
        if(limit.present!=0){return limit;}
    }
}

UpperGroup upper_group(address input,InternalUpper first) on cpu {
    InternalUpper limit=first;
    InternalUpper following=next_upper(input);
    while(following.present!=0&&order_identity(first.identity,following.identity)==i32(0)){
        limit.distance=following.distance;
        following=next_upper(input);
    }
    return UpperGroup(limit,following);
}

bool has_origin(ProofDomainOperand operand,address limit) on cpu {
    usize index=0u64;
    while(index<operand.origin_count){
        address origin=unsafe_address(address_bits(operand.origins)+index*size_of<IdentityKey>());
        if(order_identity(origin,limit)==i32(0)){return true;}
        index+=1u64;
    }
    return false;
}

void add_bound(address output,DomainKind kind,address origin,u32 distance) on cpu {
    IndexDomainKey key;
    address raw=unsafe_address(address_bits(address_of(key)));
    write_domain_bound(raw,kind,origin,distance);
    domain_tree_insert(output,raw);
}

void join_upper_domains(address output,ProofDomainOperand left,ProofDomainOperand right) on cpu {
    DomainCursor a=DomainCursor(left.domains,domain_tree_cursor(left.domains));
    DomainCursor b=DomainCursor(right.domains,domain_tree_cursor(right.domains));
    InternalUpper x=next_upper(address_of(a));
    InternalUpper y=next_upper(address_of(b));
    while(x.present!=0||y.present!=0){
        i32 order=x.present==0 ? i32(1) : y.present==0 ? -i32(1) : order_identity(x.identity,y.identity);
        if(order<0){
            UpperGroup row=upper_group(address_of(a),x);
            if(has_origin(right,row.limit.identity)){add_bound(output,DomainKind::Upper,row.limit.identity,0);}
            x=row.following;
        }else if(order>0){
            UpperGroup row=upper_group(address_of(b),y);
            if(has_origin(left,row.limit.identity)){add_bound(output,DomainKind::Upper,row.limit.identity,0);}
            y=row.following;
        }else{
            UpperGroup first=upper_group(address_of(a),x);
            UpperGroup second=upper_group(address_of(b),y);
            add_bound(output,DomainKind::Upper,first.limit.identity,min(first.limit.distance,second.limit.distance));
            x=first.following;
            y=second.following;
        }
    }
}

address first_join_scalar(address left,address right) on cpu {
    FactCursor a=domain_tree_cursor(left);
    FactCursor b=domain_tree_cursor(right);
    while(true){
        address row=domain_tree_merge(left,right,address_of(a),address_of(b),0);
        if(row==address()){return address();}
        DomainCastView bits=inspect_domain_cast(row);
        if(bits.kind==DomainKind::KnownBits){return bits.low;}
    }
}

extern "C" KnownDomain next_join_known_domain(address opaque) on cpu {
    address domains=unsafe_position<DomainCursor>(opaque).domains;
    address cursor=address_of(unsafe_position<DomainCursor>(opaque).position);
    while(true){
        address row=domain_tree_next(domains,cursor,0);
        if(row==address()){return KnownDomain(0u64,0u64,BitPattern(0u64,0u64),0);}
        DomainCastView bits=inspect_domain_cast(row);
        if(bits.kind==DomainKind::KnownBits){
            FactScalarView source=inspect_fact_scalar(bits.low);
            return KnownDomain(source.mask,source.bias,BitPattern(bits.mask,bits.value),1);
        }
    }
}

BitPattern proof_join_bits(ProofDomainOperand operand,FactScalarView scalar) on cpu {
    DomainCursor domains=DomainCursor(operand.domains,domain_tree_cursor(operand.domains));
    return known_proof(scalar.mask,scalar.bias,operand.ranges,operand.range_count,
        c_function(proof_range_record),address_of(domains),c_function(next_join_known_domain));
}

u32 join_proof_domain_sets(address output,ProofDomainOperand left,ProofDomainOperand right) on cpu {
    FactCursor a=domain_tree_cursor(left.domains);
    FactCursor b=domain_tree_cursor(right.domains);
    while(true){
        address domain=domain_tree_merge(left.domains,right.domains,address_of(a),address_of(b),1);
        if(domain==address()){break;}
        if(unsafe_position<DomainKind>(domain)!=DomainKind::KnownBits){domain_tree_insert(output,domain);}
    }
    join_upper_domains(output,left,right);

    address scalar=first_join_scalar(left.domains,right.domains);
    if(scalar==address()){return 0;}
    FactScalarView encoding=inspect_fact_scalar(scalar);
    BitPattern first=proof_join_bits(left,encoding);
    if(first.mask==0u64){return 0;}
    BitPattern second=proof_join_bits(right,encoding);
    if(second.mask==0u64){return 0;}
    BitPattern common=known_common(encoding.mask,first,encoding.mask,encoding.bias,second);
    if(common.mask==0u64){return 0;}
    IndexDomainKey key;
    address raw=unsafe_address(address_bits(address_of(key)));
    unsafe_position<DomainKind>(raw)=DomainKind::KnownBits;
    write_known_bits_cast(raw,unsafe_position<u8>(scalar),common.mask,common.value);
    domain_tree_insert(output,raw);
    return u32(common.value!=0u64);
}

address numeric_row(address rows,usize component,usize stride) on cpu {
    return unsafe_address(address_bits(rows)+component*stride);
}

ProofDomainOperand numeric_operand(address domains,address row,address ranges) on cpu {
    OrderedTree origins=unsafe_position<OrderedTree>(row);
    return ProofDomainOperand(domains,origins.records,origins.count,
        proof_range_records(ranges),unsafe_position<ProofRangeStorage>(ranges).count);
}

extern "C" void join_numeric_proof(NumericProofOutput output,NumericProofInput input,usize width) on cpu {
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    ProofRangeStorage full=ProofRangeStorage(1u64,BitRange(0u64,18446744073709551615u64));
    let empty_row=unsafe_address(address_bits(address_of(empty)));
    let full_row=unsafe_address(address_bits(address_of(full)));
    usize origins=unsafe_position<OrderedTree>(input.origins).count;
    usize component=0u64;
    while(component<width){
        address left_origin=origin_row(output.origins,component);
        address right_origin=component<origins ? origin_row(input.origins,component) : empty_row;
        address left_domain=numeric_row(output.domains,component,size_of<OrderedTree>());
        address right_domain=component<input.domain_count
            ? numeric_row(input.domains,component,size_of<OrderedTree>()) : empty_row;
        address left_range=numeric_row(output.ranges,component,size_of<ProofRangeStorage>());
        address right_range=component<input.range_count
            ? numeric_row(input.ranges,component,size_of<ProofRangeStorage>()) : full_row;
        address left_nonzero=numeric_row(output.nonzero,component,1u64);
        ProofDomainOperand left=numeric_operand(left_domain,left_origin,left_range);
        ProofDomainOperand right=numeric_operand(right_domain,right_origin,right_range);

        OrderedTree domains=OrderedTree(address(),0u64,0u64,0u64);
        bool known=join_proof_domain_sets(address_of(domains),left,right)!=0;
        fact_tree_clear(left_domain);
        unsafe_position<OrderedTree>(left_domain)=domains;

        if(component<origins){origin_list_keep_common(left_origin,right_origin);}
        else{origin_list_truncate(left_origin,0u64);}

        array<address,2> sources=array<address,2>(left.ranges,right.ranges);
        address sides=unsafe_address(address_bits(address_of(sources)));
        ProofRangeStorage ranges=ProofRangeStorage(0u64,BitRange(0u64,0u64));
        range_set_union(sides,left.range_count,right.range_count,c_function(proof_range_side),
            address_of(ranges),c_function(proof_range_push));
        proof_range_drop(left_range);
        unsafe_position<ProofRangeStorage>(left_range)=ranges;

        bool right_nonzero=component<input.nonzero_count&&
            unsafe_position<u8>(numeric_row(input.nonzero,component,1u64))!=0;
        unsafe_position<u8>(left_nonzero)=u8(known||(unsafe_position<u8>(left_nonzero)!=0&&right_nonzero));
        component+=1u64;
    }
}

bool retain_loop_domains(address output,address domains,address origin,LoopProofRetention retention) on cpu {
    if(retention.lower!=0&&origin!=address()){add_bound(output,DomainKind::Lower,origin,0);}
    bool bounded=false;
    FactCursor cursor=domain_tree_cursor(domains);
    while(true){
        let key=domain_tree_next(domains,address_of(cursor),0);
        if(key==address()){break;}
        let kind=unsafe_position<DomainKind>(key);
        if(retention.lower!=0){
            if(kind==DomainKind::Lower){domain_tree_insert(output,key);}
            else if(kind==DomainKind::Offset){
                IndexDomainKey lower;
                let raw=unsafe_address(address_bits(address_of(lower)));
                project_domain_lower(raw,key);
                domain_tree_insert(output,raw);
            }
        }
        if(retention.upper!=0){
            bool resource=kind==DomainKind::Data||kind==DomainKind::Tile||kind==DomainKind::View||kind==DomainKind::ApplicationData;
            if(resource||kind==DomainKind::Room||kind==DomainKind::Upper||kind==DomainKind::Shifted){
                domain_tree_insert(output,key);
                bounded=bounded||resource;
            }
        }
    }
    if(retention.upper!=0&&origin!=address()){add_bound(output,DomainKind::Upper,origin,0);}
    return bounded;
}

extern "C" u32 retain_loop_proof(address ranges,address domains,address entry_origins,
        address entry_domains,address entry_ranges,LoopProofRetention retention) on cpu {
    if(retention.lower==0&&retention.upper==0){return 0;}

    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    ProofRangeStorage full=ProofRangeStorage(1u64,BitRange(0u64,18446744073709551615u64));
    let domain_input=entry_domains!=address() ? entry_domains : unsafe_address(address_bits(address_of(empty)));
    let range_input=entry_ranges!=address() ? entry_ranges : unsafe_address(address_bits(address_of(full)));
    let origin_rows=unsafe_position<OrderedTree>(entry_origins);
    address origin=address();
    if(origin_rows.count!=0u64){
        let first=unsafe_position<OrderedTree>(origin_rows.records);
        if(first.count!=0u64){origin=first.records;}
    }

    address initial=proof_range_records(range_input);
    let hull=range_set_projected_hull(address_of(initial),unsafe_position<ProofRangeStorage>(range_input).count,
        c_function(proof_range_side),RangeSetProjection(0u64,4294967295u64,0u64,0));
    let lower=retention.lower!=0 ? max(hull.lower,u64(retention.nonzero)) : 0u64;
    u64 upper=retention.upper!=0 ? hull.upper : 4294967295u64;
    if(retain_loop_domains(domains,domain_input,origin,retention)){upper=min(upper,4294967294u64);}

    address current=proof_range_records(ranges);
    ProofRangeStorage result=ProofRangeStorage(0u64,BitRange(0u64,0u64));
    range_set_project(address_of(current),unsafe_position<ProofRangeStorage>(ranges).count,c_function(proof_range_side),
        address_of(result),c_function(proof_range_push),RangeSetProjection(lower,upper,0u64,0));
    proof_range_drop(ranges);
    unsafe_position<ProofRangeStorage>(ranges)=result;
    return u32(lower!=0u64);
}
