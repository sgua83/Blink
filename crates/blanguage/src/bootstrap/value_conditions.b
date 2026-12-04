module bootstrap.value_conditions;
import bootstrap.scalar_values;
import bootstrap.clause_storage;
import bootstrap.numeric_bounds;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import codec.scalar_ranges;

void write_projected_fact(address output,FactView fact) on cpu {
    FactKey key;
    let result=unsafe_address(address_bits(address_of(key)));
    materialize_fact(fact,result);
    fact_tree_insert(output,result);
}

bool impossible_case(address payload) on cpu {
    return payload!=address() && unsafe_position<StoredClause>(payload).kind==StoredClauseKind::Impossible;
}

void project_condition_fact(address no,address yes,u32 live,FactView fact) on cpu {
    if((live&1)!=0){write_projected_fact(no,fact);}
    if((live&2)!=0){write_projected_fact(yes,fact);}
}

address finish_condition_case(address facts,address base,u32 live,u32 truth,FactView predicate) on cpu {
    if((live&(1<<truth))==0){return clause_impossible();}
    write_projected_fact(facts,predicate);
    let selected=checked_clause_facts(facts);
    if(base==address()){return selected;}
    let result=combine_clause_both(base,selected);
    clause_release(selected);
    return result;
}

address retain_condition_case(address base,u32 live,u32 truth) on cpu {
    if((live&(1<<truth))==0){return clause_impossible();}
    if(base!=address()){
        clause_retain(base);
        return base;
    }
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    return clause_facts(address_of(empty));
}

extern "C" ProjectionCases value_condition(ValueConditionInput input) on cpu {
    let scalar=inspect_fact_scalar(input.scalar);
    u32 live=u32(!impossible_case(input.base.no)) | (u32(!impossible_case(input.base.yes))<<1);
    if(input.component.constant!=0){live=live&(input.component.bits==0u64 ? 1 : 2);}
    if(scalar.kind==2){
        return ProjectionCases(retain_condition_case(input.base.no,live,0),retain_condition_case(input.base.yes,live,1));
    }
    OrderedTree no=OrderedTree(address(),0u64,0u64,0u64);
    OrderedTree yes=OrderedTree(address(),0u64,0u64,0u64);
    let no_facts=address_of(no);
    let yes_facts=address_of(yes);
    if(live!=0){
        if(input.domains!=address()){
            FactCursor cursor=domain_tree_cursor(input.domains);
            while(true){
                let domain=domain_tree_next(input.domains,address_of(cursor),0);
                if(domain==address()){break;}
                if(unsafe_position<DomainKind>(domain)==DomainKind::CommonRange){
                    FactView fact=internal_key(FactKind::Index,input.identity,address(),0u64);
                    fact.payload=domain;
                    project_condition_fact(no_facts,yes_facts,live,fact);
                }
            }
        }
        if(scalar.kind==0 || scalar.kind==1){
            let kind=scalar.kind==0 ? ScalarKind::Unsigned : ScalarKind::Signed;
            let bounds=component_hull(ScalarEncoding(kind,scalar.width),input.component,input.nonzero!=0);
            if(bounds.lower!=0u64){
                project_condition_fact(no_facts,yes_facts,live,
                    internal_key(FactKind::Minimum,input.identity,input.scalar,bounds.lower));
            }
            if(bounds.upper!=scalar.mask){
                project_condition_fact(no_facts,yes_facts,live,
                    internal_key(FactKind::Maximum,input.identity,input.scalar,bounds.upper));
            }
        }
    }
    let boolean=scalar.kind==3;
    let false_fact=internal_key(boolean ? FactKind::Boolean : FactKind::Zero,input.identity,address(),0u64);
    FactView true_fact=internal_key(boolean ? FactKind::Boolean : FactKind::NonZero,input.identity,address(),0u64);
    if(boolean){true_fact.flag=1;}
    return ProjectionCases(finish_condition_case(no_facts,input.base.no,live,0,false_fact),
        finish_condition_case(yes_facts,input.base.yes,live,1,true_fact));
}
