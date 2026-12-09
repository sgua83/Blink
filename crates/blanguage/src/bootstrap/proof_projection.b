module bootstrap.proof_projection;
import codec.scalar_ranges;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.numeric_bounds;
import bootstrap.output_bindings;
import bootstrap.proof_range_storage;
import bootstrap.proof_columns;
import bootstrap.proof_origins;

address proof_part(address base,usize index,usize stride) on cpu {
    return unsafe_address(address_bits(base)+index*stride);
}

void append_proof_fact(address facts,FactView value) on cpu {
 FactKey key;
 let raw=unsafe_address(address_bits(address_of(key)));
 materialize_fact(value,raw);
 fact_tree_insert(facts,raw);
}

address proof_fact_origin(ProofFactsInput input,usize index) on cpu {
 let original=proof_part(input.origins.data,index,size_of<IdentityKey>());
 if(input.bindings==address()){return original;}
 let mapped=find_output_binding(input.bindings,original);
 return mapped==address() ? original : mapped;
}

u32 impossible_proof_case(address payload) on cpu {
 if(payload==address()){return 0;}
 return u32(unsafe_position<StoredClause>(payload).kind==StoredClauseKind::Impossible);
}

void append_proof_domain_facts(address facts,ProofFactsInput input,address identity,u64 upper) on cpu {
 FactCursor cursor=domain_tree_cursor(input.domains);
 let position=address_of(cursor);
 IndexDomainKey scratch;
 let output=unsafe_address(address_bits(address_of(scratch)));
 while(true){
  let original=domain_tree_next(input.domains,position,0);
  if(original==address()){break;}
  let domain=input.bindings==address() ? original
   : rename_index_domain(original,output,input.bindings,c_function(find_output_binding));
  DomainKind kind=unsafe_position<DomainKind>(domain);
  bool bounded=kind==DomainKind::Upper||kind==DomainKind::Lower||kind==DomainKind::Offset;
  u32 distance=0;
  if(bounded){distance=unsafe_position<u32>(proof_part(domain,40u64,1u64));}
  if(upper==0u64&&kind==DomainKind::Upper&&distance==0){continue;}
  if(input.numeric_only!=0&&kind!=DomainKind::KnownBits){continue;}
  FactView fact=internal_key(FactKind::Index,identity,address(),0u64);
  fact.payload=domain;
  append_proof_fact(facts,fact);
  if(input.numeric_only==0&&bounded){
   address source=proof_part(domain,8u64,1u64);
   bool upper_bound=kind==DomainKind::Upper;
   FactView below=internal_key(FactKind::Below,upper_bound ? identity : source,input.scalar,0u64);
   below.second=upper_bound ? source : identity;
   below.flag=distance!=0 ? 1 : 0;
   append_proof_fact(facts,below);
  }
 }
}

struct ProofLimits {
    u64 lower;
    u64 upper;
    u32 nonzero;
};

ProofLimits proof_limits(ProofFactsInput input,FactScalarView scalar) on cpu {
    ProofLimits limits=ProofLimits(1u64,0u64,input.nonzero);
    let from_value=input.mode==ProofFactsMode::Value;
    let constrain_constant=from_value&&input.constant!=0;
    let exclude_zero=from_value&&input.nonzero!=0;
    let ordered_value=input.bits^scalar.bias;
    bool have_interval=false;
    bool contains_zero=false;
    usize index=0u64;
    while(index<input.ranges.count){
        let interval=input.ranges.data==address() ? BitRange(0u64,18446744073709551615u64)
            : proof_range_record(input.ranges.data,index);
        index+=1u64;
        u64 lower=interval.lower;
        u64 upper=min(interval.upper,scalar.mask);
        if(constrain_constant){
            lower=max(lower,ordered_value);
            upper=min(upper,ordered_value);
        }
        if(lower>upper){continue;}
        if(exclude_zero){
            if(lower==scalar.bias){
                if(lower==upper){continue;}
                lower+=1u64;
            }
            if(upper==scalar.bias){upper-=1u64;}
        }
        if(!have_interval){
            limits.lower=lower;
            have_interval=true;
        }
        limits.upper=upper;
        if(lower<=scalar.bias&&scalar.bias<=upper){contains_zero=true;}
    }
    if(from_value){
        limits.nonzero=u32(limits.nonzero!=0||!contains_zero||(input.constant!=0&&input.bits!=0u64));
    }
    return limits;
}

void append_identity_claims(address facts,ProofFactsInput input,FactScalarView scalar,ProofLimits limits,
    u32 impossible,address identity) on cpu {
    if(scalar.kind==3){
        if((impossible&2)!=0){
            append_proof_fact(facts,FactView(1,FactKind::Boolean,identity,address(),address(),address(),0u64,0u64,0,0));
        }
        if((impossible&1)!=0){
            append_proof_fact(facts,FactView(1,FactKind::Boolean,identity,address(),address(),address(),0u64,0u64,1,0));
        }
        return;
    }
    if(limits.nonzero!=0){append_proof_fact(facts,internal_key(FactKind::NonZero,identity,address(),0u64));}
    if(limits.lower==scalar.bias&&limits.upper==scalar.bias){
        append_proof_fact(facts,internal_key(FactKind::Zero,identity,address(),0u64));
    }
    if(limits.lower!=0u64){append_proof_fact(facts,internal_key(FactKind::Minimum,identity,input.scalar,limits.lower));}
    if(limits.upper!=scalar.mask){append_proof_fact(facts,internal_key(FactKind::Maximum,identity,input.scalar,limits.upper));}
    if(scalar.kind==0&&input.domains!=address()){
        append_proof_domain_facts(facts,input,identity,limits.upper);
    }
}

void append_proof_equality(address facts,address first,address second,i32 order) on cpu {
    FactView equality=internal_key(FactKind::Equal,first,address(),0u64);
    equality.second=second;
    append_proof_fact(facts,ordered_fact_equal(equality,order));
}

extern "C" void proof_facts(address facts,ProofFactsInput input) on cpu {
    let scalar=inspect_fact_scalar(input.scalar);
    if(scalar.kind==2||(scalar.kind==3&&input.numeric_only!=0)){return;}
    let from_output=input.mode==ProofFactsMode::Output;
    let explicit_identity=input.mode==ProofFactsMode::Identity;
    let primary_first=explicit_identity||(input.mode==ProofFactsMode::Value&&input.origins.count==0u64);
    if(input.origins.count==0u64&&!primary_first&&!from_output){return;}
    let impossible=scalar.kind==3 ? impossible_proof_case(input.cases.no)|(impossible_proof_case(input.cases.yes)<<1) : 0;
    let limits=scalar.kind==3 ? ProofLimits(1u64,0u64,input.nonzero) : proof_limits(input,scalar);
    address previous=address();
    if(primary_first){
        append_identity_claims(facts,input,scalar,limits,impossible,input.primary);
        previous=input.primary;
    }
    bool have_target=false;
    usize at=0u64;
    while(at<input.origins.count){
        let identity=proof_fact_origin(input,at);
        at+=1u64;
        if(from_output){
            let order=order_identity(identity,input.primary);
            if(order==i32(0)){have_target=true;}
            else{append_proof_equality(facts,identity,input.primary,order);}
        }else{
            if(explicit_identity&&order_identity(identity,input.primary)==i32(0)){continue;}
            if(input.numeric_only==0&&previous!=address()){
                append_proof_equality(facts,previous,identity,order_identity(previous,identity));
            }
            previous=identity;
        }
        append_identity_claims(facts,input,scalar,limits,impossible,identity);
    }
    if(from_output&&!have_target){
        append_identity_claims(facts,input,scalar,limits,impossible,input.primary);
    }
}

address proof_fact_row(address column,usize component,usize stride) on cpu {
    let fields=unsafe_position<ProofColumn>(column);
    if(component>=fields.count){return address();}
    return unsafe_address(address_bits(fields.rows)+component*stride);
}

ProofFactFields proof_fact_fields(ProofRecordColumns record,usize component) on cpu {
    let origins=component<unsafe_position<OrderedTree>(record.origins).count
        ? unsafe_position<OrderedTree>(origin_row(record.origins,component))
        : OrderedTree(address(),0u64,0u64,0u64);
    let ranges=proof_fact_row(record.ranges,component,size_of<ProofRangeStorage>());
    let domains=proof_fact_row(record.domains,component,size_of<OrderedTree>());
    let nonzero=proof_fact_row(record.nonzero,component,size_of<u8>());
    let intervals=ranges==address() ? ProofFactSpan(address(),1u64)
        : ProofFactSpan(proof_range_records(ranges),unsafe_position<ProofRangeStorage>(ranges).count);
    let known=u32(nonzero!=address() && unsafe_position<u8>(nonzero)!=u8(0));
    return ProofFactFields(ProofFactSpan(origins.records,origins.count),intervals,domains,known);
}
