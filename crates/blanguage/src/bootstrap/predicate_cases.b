module bootstrap.predicate_cases;

import bootstrap.clause_storage;
import bootstrap.condition_evaluation;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.scalar_values;
import bootstrap.proof_range_storage;
import bootstrap.float_ranges;
import bootstrap.scalar_fold;
import bootstrap.value_conditions;
import codec.builtin_type;
import codec.scalar_ranges;

address physical_key(address value) on cpu { return unsafe_address(address_bits(value)); }
void write_domain_identity(address out,DomainKind kind,address id) on cpu {
 unsafe_position<DomainKind>(out)=kind;
 unsafe_position<IdentityKey>(domain_field(out,8u64))=unsafe_position<IdentityKey>(id);
}
void write_domain_pair(address out,DomainKind kind,address first,address second,u32 distance) on cpu {
 unsafe_position<DomainKind>(out)=kind;
 unsafe_position<IdentityKey>(domain_field(out,8u64))=unsafe_position<IdentityKey>(first);
 unsafe_position<IdentityKey>(domain_field(out,40u64))=unsafe_position<IdentityKey>(second);
 if(kind==DomainKind::Shifted){unsafe_position<u32>(domain_field(out,72u64))=distance;}
}
bool project_domain_key(address domain,u32 strict,address out) on cpu {
 DomainKind kind=unsafe_position<DomainKind>(domain);
 if(kind==DomainKind::Data||kind==DomainKind::Tile||kind==DomainKind::View
  ||kind==DomainKind::ApplicationData||kind==DomainKind::Room){
  unsafe_position<IndexDomainKey>(out)=unsafe_position<IndexDomainKey>(domain);
  return true;
 }
 if(kind==DomainKind::DataLength||kind==DomainKind::TileLength
  ||kind==DomainKind::ViewLength||kind==DomainKind::ApplicationLength){
  if(strict==0){return false;}
  unsafe_position<IndexDomainKey>(out)=unsafe_position<IndexDomainKey>(domain);
  if(kind==DomainKind::DataLength){unsafe_position<DomainKind>(out)=DomainKind::Data;}
  else if(kind==DomainKind::TileLength){unsafe_position<DomainKind>(out)=DomainKind::Tile;}
  else if(kind==DomainKind::ViewLength){unsafe_position<DomainKind>(out)=DomainKind::View;}
  else{unsafe_position<DomainKind>(out)=DomainKind::ApplicationData;}
  return true;
 }
 if(kind==DomainKind::Upper||kind==DomainKind::Shifted){
  u64 offset=kind==DomainKind::Upper ? 40u64 : 72u64;
  u64 distance=u64(unsafe_position<u32>(domain_field(domain,offset)))+u64(strict);
  if(distance<=4294967295u64){
   unsafe_position<IndexDomainKey>(out)=unsafe_position<IndexDomainKey>(domain);
   unsafe_position<u32>(domain_field(out,offset))=u32(distance);
   return true;
  }
 }
 return false;
}
extern "C" void index_domains_below(address domains,address output,u32 strict) on cpu {
 if(domains==address()){return;}
 FactCursor cursor=domain_tree_cursor(domains);
 IndexDomainKey key;
 address out=physical_key(address_of(key));
 while(true){
  address domain=domain_tree_next(domains,address_of(cursor),0);
  if(domain==address()){return;}
  if(project_domain_key(domain,strict,out)){
   domain_tree_insert(output,out);
  }
 }
}
void copy_domains(address source,address output) on cpu {
 if(source==address()){return;}
 FactCursor cursor=domain_tree_cursor(source);
 while(true){
  address domain=domain_tree_next(source,address_of(cursor),0);
  if(domain==address()){return;}
  domain_tree_insert(output,domain);
 }
}
void arithmetic_max_domains(address left_domains,address right_domains,address output) on cpu {
 OrderedTree scratch=OrderedTree(address(),0u64,0u64,0u64);
 index_domains_below(left_domains,address_of(scratch),0);
 if(right_domains!=address()){
  IndexDomainKey key;
  address slot=physical_key(address_of(key));
  FactCursor cursor=domain_tree_cursor(right_domains);
  while(true){
   address domain=domain_tree_next(right_domains,address_of(cursor),0);
   if(domain==address()){break;}
   if(project_domain_key(domain,0,slot)
    &&domain_tree_contains(address_of(scratch),slot)!=0){
    domain_tree_insert(output,slot);
   }
  }
 }
 fact_tree_clear(address_of(scratch));
}
void arithmetic_shift_upper(address source,address output,u64 amount,bool add) on cpu {
 if(source==address()){return;}
 IndexDomainKey key;
 address slot=physical_key(address_of(key));
 FactCursor cursor=domain_tree_cursor(source);
 while(true){
  address domain=domain_tree_next(source,address_of(cursor),0);
  if(domain==address()){break;}
  DomainKind kind=unsafe_position<DomainKind>(domain);
  if(kind==DomainKind::Upper||kind==DomainKind::Shifted){
   u64 offset=kind==DomainKind::Upper ? 40u64 : 72u64;
   u64 current=u64(unsafe_position<u32>(domain_field(domain,offset)));
   if(add){
    u64 distance=current+amount;
    if(distance<=4294967295u64){
     unsafe_position<IndexDomainKey>(slot)=unsafe_position<IndexDomainKey>(domain);
     unsafe_position<u32>(domain_field(slot,offset))=u32(distance);
     domain_tree_insert(output,slot);
    }
   }else if(current>=amount){
    unsafe_position<IndexDomainKey>(slot)=unsafe_position<IndexDomainKey>(domain);
    unsafe_position<u32>(domain_field(slot,offset))=u32(current-amount);
    domain_tree_insert(output,slot);
   }
  }
 }
}
void arithmetic_add_shifted(address other,address base,address output) on cpu {
 if(other==address()){return;}
 IndexDomainKey key;
 address slot=physical_key(address_of(key));
 FactCursor cursor=domain_tree_cursor(other);
 while(true){
  address domain=domain_tree_next(other,address_of(cursor),0);
  if(domain==address()){break;}
  if(unsafe_position<DomainKind>(domain)==DomainKind::Upper){
   write_domain_pair(slot,DomainKind::Shifted,base,domain_field(domain,8u64),
    unsafe_position<u32>(domain_field(domain,40u64)));
   domain_tree_insert(output,slot);
  }
 }
}
void arithmetic_add_offsets(address source,address base,address output,u64 amount) on cpu {
 IndexDomainKey key;
 address slot=physical_key(address_of(key));
 write_domain_bound(slot,DomainKind::Offset,base,u32(amount));
 domain_tree_insert(output,slot);
 if(source==address()){return;}
 FactCursor cursor=domain_tree_cursor(source);
 while(true){
  address domain=domain_tree_next(source,address_of(cursor),0);
  if(domain==address()){break;}
  if(unsafe_position<DomainKind>(domain)==DomainKind::Offset){
   u64 distance=u64(unsafe_position<u32>(domain_field(domain,40u64)))+amount;
   if(distance<=4294967295u64){
    unsafe_position<IndexDomainKey>(slot)=unsafe_position<IndexDomainKey>(domain);
    unsafe_position<u32>(domain_field(slot,40u64))=u32(distance);
    domain_tree_insert(output,slot);
   }
  }
 }
}
bool domains_have_room(address domains,address id) on cpu {
 if(domains==address()){return false;}
 IndexDomainKey key;
 address slot=physical_key(address_of(key));
 write_domain_identity(slot,DomainKind::Room,id);
 return domain_tree_contains(domains,slot)!=0;
}
BitRange arithmetic_side_bounds(ArithmeticIndexSide side) on cpu {
 ProofRangeStorage storage=ProofRangeStorage(0u64,BitRange(0u64,0u64));
 address slot=address_of(storage);
 proof_component_ranges(side.scalar,side.component,side.nonzero!=0,false,slot);
 BitRange hull=proof_range_hull(RangeRecords(proof_range_records(slot),storage.count));
 proof_range_drop(slot);
 return hull;
}
bool arithmetic_side_nonzero(ArithmeticIndexSide side) on cpu {
 u8 tag=u8(side.scalar);
 FactScalarView info=inspect_fact_scalar(address_of(tag));
 if(info.kind>=2){return false;}
 return side.nonzero!=0
  ||(side.component.constant!=0&&side.component.bits!=0u64)
  ||!range_set_contains(RangeRecords(side.component.records,side.component.count),info.bias);
}
bool arithmetic_shift_contains_zero(ArithmeticIndexSide right) on cpu {
 ProofRangeStorage ranges=ProofRangeStorage(0u64,BitRange(0u64,0u64));
 address range_slot=address_of(ranges);
 proof_component_ranges(right.scalar,right.component,right.nonzero!=0,false,range_slot);
 ProofRangeStorage counts=ProofRangeStorage(0u64,BitRange(0u64,0u64));
 address count_slot=address_of(counts);
 range_set_counts(RangeRecords(proof_range_records(range_slot),ranges.count),count_slot,u32(BuiltinScalar::U32));
 bool contains=range_set_contains(RangeRecords(proof_range_records(count_slot),counts.count),0u64);
 proof_range_drop(count_slot);
 proof_range_drop(range_slot);
 return contains;
}
extern "C" void arithmetic_index_domains(ArithmeticIndexSide left,ArithmeticIndexSide right,
 address output,u32 operation) on cpu {
 if(operation==10){index_domains_below(left.domains,output,0);index_domains_below(right.domains,output,0);return;}
 if(operation==11){arithmetic_max_domains(left.domains,right.domains,output);return;}
 if((operation==5||operation==6)&&same_origin(left.origins,right.origins)){
  copy_domains(left.domains,output);copy_domains(right.domains,output);return;
 }
 if(operation==5){index_domains_below(left.domains,output,0);index_domains_below(right.domains,output,0);return;}
 if(operation==4||operation==3){
  BitRange rb=arithmetic_side_bounds(right);if(rb.lower==0u64){return;}
  u32 strict=operation==3&&arithmetic_side_nonzero(left)&&rb.lower>1u64 ? 1 : 0;
  index_domains_below(left.domains,output,strict);
  if(operation==4){index_domains_below(right.domains,output,1);}return;
 }
 if(operation==9){
  u32 strict=arithmetic_side_nonzero(left)&&!arithmetic_shift_contains_zero(right) ? 1 : 0;
  index_domains_below(left.domains,output,strict);return;
 }
 if(operation!=0&&operation!=1){return;}
 BitRange lb=arithmetic_side_bounds(left);BitRange rb=arithmetic_side_bounds(right);
 if(operation==1){
  if(right.component.constant!=0&&lb.lower>=right.component.bits){
   index_domains_below(left.domains,output,right.component.bits!=0u64 ? 1 : 0);
  }
  if(lb.lower<rb.upper){return;}
  IndexDomainKey key;
  address slot=physical_key(address_of(key));
  write_domain_bound(slot,DomainKind::Upper,left.identity,u32(rb.lower));
  domain_tree_insert(output,slot);
  if(left.component.constant!=0&&left.component.bits==4294967295u64){
   write_domain_identity(slot,DomainKind::Room,right.identity);
   domain_tree_insert(output,slot);
  }
  if(right.component.constant!=0){arithmetic_shift_upper(left.domains,output,u64(u32(right.component.bits)),true);}
  return;
 }
 arithmetic_add_shifted(right.domains,left.identity,output);
 arithmetic_add_shifted(left.domains,right.identity,output);
 if(lb.upper+rb.upper<=4294967295u64||domains_have_room(left.domains,right.identity)||domains_have_room(right.domains,left.identity)){
  IndexDomainKey sum_key;
  address sum_slot=physical_key(address_of(sum_key));
  write_domain_pair(sum_slot,DomainKind::Sum,left.identity,right.identity,0);
  domain_tree_insert(output,sum_slot);
  if(right.component.constant!=0&&u64(u32(right.component.bits))!=0u64){
   arithmetic_add_offsets(left.domains,left.identity,output,u64(u32(right.component.bits)));
  }
  if(left.component.constant!=0&&u64(u32(left.component.bits))!=0u64){
   arithmetic_add_offsets(right.domains,right.identity,output,u64(u32(left.component.bits)));
  }
 }
 if(right.component.constant!=0){arithmetic_shift_upper(left.domains,output,u64(u32(right.component.bits)),false);}
 if(left.component.constant!=0){arithmetic_shift_upper(right.domains,output,u64(u32(left.component.bits)),false);}
}

void insert_comparison_fact(address facts,FactView value) on cpu {
    address key=fact_tree_prepare_key(facts);
    materialize_fact(value,key);
    fact_tree_insert(facts,key);
}

void insert_comparison_domain(address facts,address id,address domain) on cpu {
    insert_comparison_fact(facts,FactView(1,FactKind::Index,id,address(),domain,address(),0u64,0u64,0,0));
}

void comparison_domains(address facts,ComparisonSource target,address domains,bool common_only) on cpu {
    if(domains==address()){return;}
    FactCursor cursor=domain_tree_cursor(domains);
    while(true){
        address domain=domain_tree_next(domains,address_of(cursor),0);
        if(domain==address()){return;}
        if(!common_only||unsafe_position<DomainKind>(domain)==DomainKind::CommonRange){
            insert_comparison_domain(facts,target.identity,domain);
        }
    }
}

void comparison_project_domains(address facts,ComparisonSource target,address domains,u32 strict) on cpu {
    if(domains==address()){return;}
    FactCursor cursor=domain_tree_cursor(domains);
    IndexDomainKey key;
    address out=physical_key(address_of(key));
    while(true){
        address domain=domain_tree_next(domains,address_of(cursor),0);
        if(domain==address()){return;}
        if(project_domain_key(domain,strict,out)){
            insert_comparison_domain(facts,target.identity,out);
        }
    }
}

void comparison_constraint_ends(address facts,ComparisonSource left,ComparisonSource right,
    u32 strict,address scalar,FactScalarView info,u64 left_min,u64 right_max) on cpu {
    insert_comparison_fact(facts,FactView(1,FactKind::Below,left.identity,right.identity,address(),scalar,0u64,0u64,strict,0));
    if(right_max>=u64(strict)){
        u64 upper=right_max-u64(strict);
        if(upper!=info.mask){insert_comparison_fact(facts,fact_bound(left.identity,scalar,upper,0));}
    }
    if(info.kind!=1){
        IndexDomainKey key;
        address output=unsafe_address(address_bits(address_of(key)));
        write_domain_bound(output,DomainKind::Upper,right.identity,strict);
        insert_comparison_domain(facts,left.identity,output);
    }
    if(info.kind==0&&info.width==32){comparison_project_domains(facts,left,right.domains,strict);}
    u64 lower=left_min+u64(strict);
    if(lower>=left_min&&lower!=0u64&&lower<=info.mask){
        insert_comparison_fact(facts,fact_bound(right.identity,scalar,lower,1));
    }
}

BitRange comparison_range_at(RangeRecords spans,u64 index) on cpu {
    return proof_range_record(spans.records,index);
}

bool comparison_overlaps(RangeRecords left,RangeRecords right,u64 mask) on cpu {
    u64 a=0u64;
    u64 b=0u64;
    while(a<left.count&&b<right.count){
        BitRange low=comparison_range_at(left,a);
        BitRange high=comparison_range_at(right,b);
        u64 lower=max(low.lower,high.lower);
        if(lower>mask){return false;}
        if(lower<=min(low.upper,high.upper)){return true;}
        if(low.upper<high.upper){a+=1u64;}else{b+=1u64;}
    }
    return false;
}

u64 comparison_right_max(RangeRecords ranges,BitRange first,u64 mask) on cpu {
    u64 accepted=0u64;
    u64 end=ranges.count;
    u64 upper=first.upper;
    while(end-accepted>1u64){
        u64 middle=accepted+(end-accepted)/2u64;
        BitRange range=comparison_range_at(ranges,middle);
        if(range.lower<=mask){accepted=middle;upper=range.upper;}else{end=middle;}
    }
    return min(upper,mask);
}

address comparison_call_below(ComparisonOperands input,u32 strict) on cpu {
    if((input.same!=0&&strict!=0)||input.left.ranges.count==0u64||input.right.ranges.count==0u64){
        return clause_impossible();
    }
    FactScalarView info=inspect_fact_scalar(input.scalar);
    BitRange left=comparison_range_at(input.left.ranges,0u64);
    BitRange right=comparison_range_at(input.right.ranges,0u64);
    if(left.lower>info.mask||right.lower>info.mask){return clause_impossible();}
    if(input.same!=0&&!comparison_overlaps(input.left.ranges,input.right.ranges,info.mask)){return clause_impossible();}
    u64 upper=comparison_right_max(input.right.ranges,right,info.mask);
    if(input.same==0&&(left.lower>upper||(strict!=0&&left.lower==upper))){return clause_impossible();}
    // A right operand already bounded by the left can contradict this projected ordering.
    if(info.kind==0&&input.right.source.domains!=address()){
        FactCursor cursor=domain_tree_cursor(input.right.source.domains);
        while(true){
            let domain=domain_tree_next(input.right.source.domains,address_of(cursor),0);
            if(domain==address()){break;}
            if(unsafe_position<DomainKind>(domain)==DomainKind::Upper
                && order_identity(input.left.source.identity,domain_field(domain,8u64))==0
                && (strict!=0||unsafe_position<u32>(domain_field(domain,40u64))!=0)){
                return clause_impossible();
            }
        }
    }
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    address owner=unsafe_address(address_bits(address_of(facts)));
    comparison_constraint_ends(owner,input.left.source,input.right.source,strict,input.scalar,info,left.lower,upper);
    return checked_clause_facts(owner);
}

ComparisonKind comparison_complement(ComparisonKind operation) on cpu {
    if(operation==ComparisonKind::Equal){return ComparisonKind::NotEqual;}
    if(operation==ComparisonKind::NotEqual){return ComparisonKind::Equal;}
    if(operation==ComparisonKind::Less){return ComparisonKind::GreaterEqual;}
    if(operation==ComparisonKind::Greater){return ComparisonKind::LessEqual;}
    return operation==ComparisonKind::LessEqual ? ComparisonKind::Greater : ComparisonKind::Less;
}

bool comparison_possible(ComparisonOperands input,ComparisonKind op,BitRange left,BitRange right,bool shared_value) on cpu {
    if(input.same!=0){
        return shared_value&&(op==ComparisonKind::Equal||op==ComparisonKind::LessEqual||op==ComparisonKind::GreaterEqual);
    }
    if(op==ComparisonKind::Less){return left.lower<right.upper;}
    if(op==ComparisonKind::Greater){return left.upper>right.lower;}
    if(op==ComparisonKind::LessEqual){return left.lower<=right.upper;}
    if(op==ComparisonKind::GreaterEqual){return left.upper>=right.lower;}
    if(op==ComparisonKind::Equal){return shared_value;}
    return left.lower!=right.upper||left.upper!=right.lower;
}

void comparison_equal_side(address facts,ComparisonSource target,ComparisonSource source,address scalar,
    BitRange bounds,FactScalarView info,u32 nonzero) on cpu {
    comparison_domains(facts,target,source.domains,false);
    if(bounds.lower!=0u64){insert_comparison_fact(facts,fact_bound(target.identity,scalar,bounds.lower,1));}
    if(bounds.upper!=info.mask){insert_comparison_fact(facts,fact_bound(target.identity,scalar,bounds.upper,0));}
    if(nonzero!=0){
        insert_comparison_fact(facts,FactView(1,FactKind::NonZero,target.identity,address(),address(),address(),0u64,0u64,0,0));
    }
}

void comparison_exclude_zero(address facts,address id,address scalar,BitRange other,FactScalarView info) on cpu {
    if(other.lower==info.bias&&other.upper==info.bias){
        FactView fact=info.kind==1
            ? FactView(1,FactKind::NonZero,id,address(),address(),address(),0u64,0u64,0,0)
            : fact_bound(id,scalar,1u64,1);
        insert_comparison_fact(facts,fact);
    }
}

address comparison_integer_case(ComparisonOperands input,ComparisonKind op,BitRange left,BitRange right,
    FactScalarView info,bool shared_value,u32 left_nonzero,u32 right_nonzero) on cpu {
    if(!comparison_possible(input,op,left,right,shared_value)){return clause_impossible();}
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    address owner=unsafe_address(address_bits(address_of(facts)));
    if(op==ComparisonKind::Equal||op==ComparisonKind::NotEqual){
        address a=input.left.source.identity;
        address b=input.right.source.identity;
        bool ordered=order_identity(a,b)<=0;
        FactKind kind=op==ComparisonKind::Equal ? FactKind::Equal : FactKind::NotEqual;
        insert_comparison_fact(owner,FactView(1,kind,ordered ? a : b,ordered ? b : a,address(),address(),0u64,0u64,0,0));
        if(op==ComparisonKind::Equal){
            comparison_equal_side(owner,input.left.source,input.right.source,input.scalar,right,info,right_nonzero);
            comparison_equal_side(owner,input.right.source,input.left.source,input.scalar,left,info,left_nonzero);
        }else{
            comparison_exclude_zero(owner,a,input.scalar,right,info);
            comparison_exclude_zero(owner,b,input.scalar,left,info);
        }
    }else{
        u32 strict=u32(op==ComparisonKind::Less||op==ComparisonKind::Greater);
        if(op==ComparisonKind::Greater||op==ComparisonKind::GreaterEqual){
            comparison_constraint_ends(owner,input.right.source,input.left.source,strict,input.scalar,info,right.lower,left.upper);
        }else{
            comparison_constraint_ends(owner,input.left.source,input.right.source,strict,input.scalar,info,left.lower,right.upper);
        }
    }
    return checked_clause_facts(owner);
}

ComparisonCases comparison_case_order(address no,address yes,u32 operation) on cpu {
    return operation==u32(ComparisonKind::NotEqual) ? ComparisonCases(yes,no) : ComparisonCases(no,yes);
}

BitRange comparison_hull(RangeRecords ranges) on cpu {
    return BitRange(comparison_range_at(ranges,0u64).lower,comparison_range_at(ranges,ranges.count-1u64).upper);
}

ComparisonCases comparison_integer(ComparisonOperands input,u32 operation,u32 left_nonzero,u32 right_nonzero) on cpu {
    if(input.left.ranges.count==0u64||input.right.ranges.count==0u64){
        return ComparisonCases(clause_impossible(),clause_impossible());
    }
    ComparisonKind op=ComparisonKind(operation==u32(ComparisonKind::NotEqual) ? u32(ComparisonKind::Equal) : operation);
    FactScalarView info=inspect_fact_scalar(input.scalar);
    BitRange left=comparison_hull(input.left.ranges);
    BitRange right=comparison_hull(input.right.ranges);
    bool relevant=input.same!=0||op==ComparisonKind::Equal;
    bool shared_value=relevant&&comparison_overlaps(input.left.ranges,input.right.ranges,18446744073709551615u64);
    address no=comparison_integer_case(input,comparison_complement(op),left,right,info,shared_value,left_nonzero,right_nonzero);
    address yes=comparison_integer_case(input,op,left,right,info,shared_value,left_nonzero,right_nonzero);
    if(op==ComparisonKind::Equal&&!(left.lower==info.bias&&left.upper==info.bias)&&!(right.lower==info.bias&&right.upper==info.bias)){
        address below=comparison_integer_case(input,ComparisonKind::Less,left,right,info,shared_value,left_nonzero,right_nonzero);
        address above=comparison_integer_case(input,ComparisonKind::Greater,left,right,info,shared_value,left_nonzero,right_nonzero);
        address ordered=combine_clause_either(below,above);
        clause_release(above);
        clause_release(below);
        address refined=combine_clause_both(no,ordered);
        clause_release(ordered);
        clause_release(no);
        no=refined;
    }
    return comparison_case_order(no,yes,operation);
}

void comparison_float_side(address facts,ComparisonSource source,address scalar,BitRange finite,u32 truth) on cpu {
    comparison_domains(facts,source,source.domains,true);
    if(truth!=0){
        insert_comparison_fact(facts,fact_bound(source.identity,scalar,finite.lower,1));
        insert_comparison_fact(facts,fact_bound(source.identity,scalar,finite.upper,0));
    }
}

address comparison_float_case(address scalar,ComparisonSource left,ComparisonSource right,
    address predicate,BitRange finite,u32 truth) on cpu {
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    address owner=unsafe_address(address_bits(address_of(facts)));
    insert_comparison_fact(owner,FactView(1,FactKind::Predicate,address(),address(),predicate,address(),0u64,0u64,truth,0));
    comparison_float_side(owner,left,scalar,finite,truth);
    comparison_float_side(owner,right,scalar,finite,truth);
    return checked_clause_facts(owner);
}

PredicateKey comparison_predicate(ComparisonKind op,BuiltinScalar scalar,address left_operand,address right_operand) on cpu {
    address a=left_operand;
    address b=right_operand;
    if(op==ComparisonKind::Greater||op==ComparisonKind::GreaterEqual
        ||(op==ComparisonKind::Equal&&order_operand(a,b)>0)){
        a=right_operand;
        b=left_operand;
    }
    ComparisonKind canonical=op==ComparisonKind::Greater ? ComparisonKind::Less :
        (op==ComparisonKind::GreaterEqual ? ComparisonKind::LessEqual : op);
    return PredicateKey(u8(u32(canonical)),u8(u32(scalar)),
        unsafe_position<OperandKey>(a),unsafe_position<OperandKey>(b));
}

ComparisonCases comparison_float(address scalar,ComparisonSource left,ComparisonSource right,
    address left_operand,address right_operand,u32 operation) on cpu {
    ComparisonKind op=ComparisonKind(operation==u32(ComparisonKind::NotEqual) ? u32(ComparisonKind::Equal) : operation);
    PredicateKey key=comparison_predicate(op,fact_scalar_tag(scalar),left_operand,right_operand);
    address predicate=unsafe_address(address_bits(address_of(key)));
    u32 width=inspect_fact_scalar(scalar).width;
    u64 negative=width==32 ? 4286578688u64 : 18442240474082181120u64;
    u64 positive=width==32 ? 2139095040u64 : 9218868437227405312u64;
    BitRange finite=BitRange(float_order(width,negative),float_order(width,positive));
    address no=comparison_float_case(scalar,left,right,predicate,finite,0);
    address yes=comparison_float_case(scalar,left,right,predicate,finite,1);
    return comparison_case_order(no,yes,operation);
}

address comparison_boolean_case(address a,address b,address c,address d) on cpu {
    address first=combine_clause_both(a,b);
    address second=combine_clause_both(c,d);
    address result=combine_clause_either(first,second);
    clause_release(second);
    clause_release(first);
    return result;
}

ComparisonCases comparison_boolean(ComparisonCases left,ComparisonCases right,u32 operation) on cpu {
    address no=comparison_boolean_case(left.no,right.yes,left.yes,right.no);
    address yes=comparison_boolean_case(left.no,right.no,left.yes,right.yes);
    return comparison_case_order(no,yes,operation);
}

OrderedTree empty_facts() on cpu {
    return OrderedTree(address(),0u64,0u64,0u64);
}

address moved_case(address facts,bool possible) on cpu {
    if(possible){return checked_clause_facts(facts);}
    fact_tree_clear(facts);
    return clause_impossible();
}

ComparisonCases constant_cases(bool value) on cpu {
    OrderedTree facts=empty_facts();
    address live=clause_facts(address_of(facts));
    address blocked=clause_impossible();
    return value ? ComparisonCases(blocked,live) : ComparisonCases(live,blocked);
}

void put_bound(address facts,address identity,address scalar,u64 value,u32 minimum) on cpu {
    insert_comparison_fact(facts,fact_bound(identity,scalar,value,minimum));
}

void put_equality(address facts,address a,address b,FactKind kind) on cpu {
    bool ordered=order_identity(a,b)<=0;
    insert_comparison_fact(facts,FactView(1,kind,ordered ? a : b,ordered ? b : a,address(),address(),0u64,0u64,0,0));
}

address domain_field(address domain,u64 offset) on cpu {
    return unsafe_address(address_bits(domain)+offset);
}

address identity_at(IdentityRecords identities,usize at) on cpu {
    return unsafe_address(address_bits(identities.records)+at*size_of<IdentityKey>());
}

bool same_origin(IdentityRecords left,IdentityRecords right) on cpu {
    usize a=0u64;
    while(a<left.count){
        usize b=0u64;
        while(b<right.count){
            if(order_identity(identity_at(left,a),identity_at(right,b))==0){return true;}
            b+=1u64;
        }
        a+=1u64;
    }
    return false;
}

ComparisonRanges comparison_ranges(address id,address domains,address records,usize count) on cpu {
    return ComparisonRanges(ComparisonSource(id,domains),RangeRecords(records,count));
}

struct ComparisonInput {
    address identity;
    IdentityRecords origins;
    address domains;
    address operand;
    ProofComponentInput ranges;
    u32 nonzero;
    u32 numeric;
    address condition;
};

u32 compare_nonzero(ComparisonInput input,FactScalarView info) on cpu {
    return u32(input.numeric!=0 && (input.nonzero!=0 ||
        (input.ranges.constant!=0 && input.ranges.bits!=0u64) ||
        !range_set_contains(RangeRecords(input.ranges.records,input.ranges.count),info.bias)));
}

ComparisonCases compare_value_cases(u32 operation,address scalar,ComparisonInput left,ComparisonInput right) on cpu {
    FactScalarView info=inspect_fact_scalar(scalar);
    if(info.kind==2){
        return comparison_float(scalar,ComparisonSource(left.identity,left.domains),
            ComparisonSource(right.identity,right.domains),left.operand,right.operand,operation);
    }
    ProofRangeStorage left_ranges=ProofRangeStorage(0u64,BitRange(0u64,0u64));
    ProofRangeStorage right_ranges=left_ranges;
    let lp=unsafe_address(address_bits(address_of(left_ranges)));
    let rp=unsafe_address(address_bits(address_of(right_ranges)));
    u32 code=u32(fact_scalar_tag(scalar));
    proof_component_ranges(code,left.ranges,left.nonzero!=0,false,lp);
    proof_component_ranges(code,right.ranges,right.nonzero!=0,false,rp);
    let a=comparison_ranges(left.identity,left.domains,proof_range_records(lp),left_ranges.count);
    let b=comparison_ranges(right.identity,right.domains,proof_range_records(rp),right_ranges.count);
    let operands=ComparisonOperands(a,b,scalar,u32(same_origin(left.origins,right.origins)));
    let cases=comparison_integer(operands,operation,compare_nonzero(left,info),compare_nonzero(right,info));
    proof_range_drop(lp);
    proof_range_drop(rp);
    return attach_comparison_terms(cases,left.condition,right.condition);
}

address empty_comparison_clause() on cpu {
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    return clause_facts(address_of(facts));
}

ComparisonCases empty_comparison_cases() on cpu {
    return ComparisonCases(empty_comparison_clause(),empty_comparison_clause());
}

void project_comparison_ranges(inout ComparisonLane lane,inout ProofRangeStorage ranges) on cpu {
    let input=lane.value.component;
    let code=u32(fact_scalar_tag(lane.value.scalar));
    let output=address_of(ranges);
    lane.value.nonzero=u32(proof_component_ranges(code,input,lane.value.nonzero!=0,true,output));
    lane.value.component=ProofComponentInput(proof_range_records(output),ranges.count,input.bits,input.constant);
}

ComparisonInput comparison_operand(ComparisonLane lane,u32 numeric,address condition) on cpu {
    let value=lane.value;
    return ComparisonInput(value.identity,lane.origins,value.domains,lane.operand,
        value.component,value.nonzero,numeric,condition);
}

ComparisonCases compare_lanes(u32 operation,ComparisonLane left,ComparisonLane right,
    u32 left_numeric,u32 right_numeric,bool projected) on cpu {
    let scalar=left.value.scalar;
    if(fact_scalar_tag(scalar)!=fact_scalar_tag(right.value.scalar)){return empty_comparison_cases();}
    let kind=inspect_fact_scalar(scalar).kind;
    if(kind==2){
        return compare_value_cases(operation,scalar,comparison_operand(left,left_numeric,address()),
            comparison_operand(right,right_numeric,address()));
    }
    ComparisonLane a=left;
    ComparisonLane b=right;
    ProofRangeStorage a_ranges=ProofRangeStorage(0u64,BitRange(0u64,0u64));
    ProofRangeStorage b_ranges=a_ranges;
    if(projected){
        project_comparison_ranges(a,a_ranges);
        project_comparison_ranges(b,b_ranges);
    }
    let a_cases=bootstrap.value_conditions::value_condition(a.value);
    let b_cases=bootstrap.value_conditions::value_condition(b.value);
    ComparisonCases result;
    if(kind==3){
        result=comparison_boolean(ComparisonCases(a_cases.no,a_cases.yes),
            ComparisonCases(b_cases.no,b_cases.yes),operation);
    }else{
        result=compare_value_cases(operation,scalar,comparison_operand(a,left_numeric,address_of(a_cases)),
            comparison_operand(b,right_numeric,address_of(b_cases)));
    }
    clause_release(a_cases.no);
    clause_release(a_cases.yes);
    clause_release(b_cases.no);
    clause_release(b_cases.yes);
    if(projected){
        proof_range_drop(address_of(a_ranges));
        proof_range_drop(address_of(b_ranges));
    }
    return result;
}

extern "C" ComparisonCases compare_scalar_proof(u32 operation,bool compatible,
    ComparisonLaneSource left,ComparisonLaneSource right) on cpu
    requires nonzero(left.input) requires nonzero(right.input) {
    if(!compatible){return empty_comparison_cases();}
    return compare_lanes(operation,left.input(left.context,0u64),right.input(right.context,0u64),
        left.numeric,right.numeric,false);
}

extern "C" void compare_lane_proof(address output,u32 operation,bool scalar_compatible,
    ComparisonLaneSource left,ComparisonLaneSource right) on cpu
    requires nonzero(left.input) requires nonzero(right.input) {
    let width=max(left.width,right.width);
    if(width==1u64){
        let cases=compare_scalar_proof(operation,scalar_compatible,left,right);
        condition_slots_push(output,clause_pair(StoredClauseKind::Condition,0,cases.no,cases.yes));
        return;
    }
    if(left.width==0u64 || right.width==0u64){return;}
    usize at=0u64;
    while(at<width){
        let a=left.input(left.context,at%left.width);
        let b=right.input(right.context,at%right.width);
        let cases=compare_lanes(operation,a,b,1,1,true);
        condition_slots_push(output,clause_pair(StoredClauseKind::Condition,0,cases.no,cases.yes));
        at+=1u64;
    }
}

address compare_call_below(address scalar,u32 strict,CallComparisonInput left,CallComparisonInput right) on cpu {
    let a=comparison_ranges(left.identity,left.domains,left.ranges.records,left.ranges.count);
    let b=comparison_ranges(right.identity,right.domains,right.ranges.records,right.ranges.count);
    return comparison_call_below(ComparisonOperands(a,b,scalar,u32(same_origin(left.origins,right.origins))),strict);
}

address add_comparison_terms(address root,address left,address right) on cpu {
    address first=combine_clause_both(root,left);
    address result=combine_clause_both(first,right);
    clause_release(root);
    clause_release(first);
    return result;
}

ComparisonCases attach_comparison_terms(ComparisonCases roots,address first,address second) on cpu {
    ComparisonCases left=unsafe_position<ComparisonCases>(first);
    ComparisonCases right=unsafe_position<ComparisonCases>(second);
    address a=combine_clause_either(left.no,left.yes);
    address b=combine_clause_either(right.no,right.yes);
    address no=add_comparison_terms(roots.no,a,b);
    address yes=add_comparison_terms(roots.yes,a,b);
    clause_release(b);
    clause_release(a);
    return ComparisonCases(no,yes);
}

struct IndexOperand { u32 kind; address identity; u64 bits; };

IndexOperand index_operand(address value) on cpu {
    if(value==address()){return IndexOperand(0,address(),0u64);}
    NumericOperand operand=capture_key_operand(value);
    if(operand.kind==OperandKind::Constant){return IndexOperand(2,address(),operand.bits);}
    return IndexOperand(1,domain_field(value,8u64),0u64);
}

extern "C" ComparisonCases compare_index_equal(address left,address right) on cpu {
    IndexOperand a=index_operand(left);
    IndexOperand b=index_operand(right);
    if(a.kind==2 && b.kind==2){return constant_cases(a.bits==b.bits);}
    u8 scalar=u8(u32(BuiltinScalar::U32));
    OrderedTree yes=empty_facts();
    let passed=address_of(yes);
    if(a.kind==1 && b.kind==1){
        OrderedTree no=empty_facts();
        let failed=address_of(no);
        PredicateKey key=comparison_predicate(ComparisonKind::Equal,BuiltinScalar::U32,left,right);
        let predicate=unsafe_address(address_bits(address_of(key)));
        insert_comparison_fact(failed,FactView(1,FactKind::Predicate,address(),address(),predicate,address(),0u64,0u64,0,0));
        insert_comparison_fact(passed,FactView(1,FactKind::Predicate,address(),address(),predicate,address(),0u64,0u64,1,0));
        put_equality(failed,a.identity,b.identity,FactKind::NotEqual);
        put_equality(passed,a.identity,b.identity,FactKind::Equal);
        return ComparisonCases(checked_clause_facts(failed),checked_clause_facts(passed));
    }
    IndexOperand value=a.kind==1 ? a : b;
    IndexOperand constant=a.kind==2 ? a : b;
    put_bound(passed,value.identity,address_of(scalar),constant.bits,1);
    put_bound(passed,value.identity,address_of(scalar),constant.bits,0);
    address yes_root=checked_clause_facts(passed);
    if(unsafe_position<StoredClause>(yes_root).kind==StoredClauseKind::Impossible) {
        OrderedTree empty=empty_facts();
        return ComparisonCases(clause_facts(address_of(empty)),yes_root);
    }
    let no_root=bootstrap.condition_evaluation::negate_evaluation_facts(query_facts_read(yes_root));
    return ComparisonCases(no_root,yes_root);
}

extern "C" ComparisonCases apply_index_comparison(u32 equality,u32 reverse,u32 strict,u32 negate,
    read IndexConditionInput left,read IndexConditionInput right) on cpu {
    if (equality == 0) {
        return reverse == 0 ? compare_index_below(left,right,strict) : compare_index_below(right,left,strict);
    }
    if (left.operand == address() || right.operand == address()) { return empty_comparison_cases(); }
    let cases = compare_index_equal(left.operand,right.operand);
    return negate == 0 ? cases : ComparisonCases(cases.yes,cases.no);
}

extern "C" ComparisonCases compare_index_below(IndexConditionInput left,IndexConditionInput right,u32 original_strict) on cpu {
    IndexOperand original_left=index_operand(left.operand);
    IndexOperand original_right=index_operand(right.operand);
    if(original_left.kind==2 && original_right.kind==2){
        return constant_cases(original_strict!=0 ? original_left.bits<original_right.bits : original_left.bits<=original_right.bits);
    }
    bool invert=original_left.kind!=1 && original_right.kind==1;
    IndexConditionInput first=invert ? right : left;
    IndexConditionInput second=invert ? left : right;
    IndexOperand a=invert ? original_right : original_left;
    IndexOperand b=invert ? original_left : original_right;
    u32 strict=invert ? 1-original_strict : original_strict;
    if(a.kind==1 && b.kind==1 && order_identity(a.identity,b.identity)==0){return constant_cases((strict==0)!=invert);}
    RangeSetProjection clip=RangeSetProjection(0u64,4294967295u64,0u64,0);
    BitRange raw_a=proof_range_projected_hull(first.ranges,clip);
    BitRange raw_b=proof_range_projected_hull(second.ranges,clip);
    u64 amin=max(raw_a.lower,u64(first.nonzero));
    u64 bmin=max(raw_b.lower,u64(second.nonzero));
    bool possible_no=strict!=0 ? raw_a.upper>=bmin : raw_a.upper>bmin;
    bool possible_yes=strict!=0 ? amin<raw_b.upper : amin<=raw_b.upper;
    OrderedTree no=empty_facts();
    OrderedTree yes=empty_facts();
    let failed=address_of(no);
    let passed=address_of(yes);
    u8 scalar=u8(u32(BuiltinScalar::U32));
    let scalar_key=address_of(scalar);
    if(a.kind==1 && b.kind!=1){
        u64 minimum=b.kind==2 ? u64(u32(b.bits)) : bmin;
        u64 maximum=b.kind==2 ? u64(u32(b.bits)) : raw_b.upper;
        u64 lower=minimum+u64(1-strict);
        if(lower>4294967295u64){possible_no=false;}
        else if(possible_no){put_bound(failed,a.identity,scalar_key,lower,1);}
        if(maximum<u64(strict)){possible_yes=false;}
        else if(possible_yes){put_bound(passed,a.identity,scalar_key,maximum-u64(strict),0);}
    }else if(a.kind==1 && b.kind==1){
        FactScalarView info=inspect_fact_scalar(scalar_key);
        if(possible_no){comparison_constraint_ends(failed,ComparisonSource(b.identity,second.domains),ComparisonSource(a.identity,first.domains),
            1-strict,scalar_key,info,raw_b.lower,raw_a.upper);}
        if(possible_yes){comparison_constraint_ends(passed,ComparisonSource(a.identity,first.domains),ComparisonSource(b.identity,second.domains),
            strict,scalar_key,info,raw_a.lower,raw_b.upper);}
    }
    address no_root=moved_case(failed,possible_no);
    address yes_root=moved_case(passed,possible_yes);
    return invert ? ComparisonCases(yes_root,no_root) : ComparisonCases(no_root,yes_root);
}

bool has_call_input(CallFactInput input) on cpu {
 return input.original!=address()||input.identity!=address();
}

void call_fact_domains(address context,FactProjectionHost host,CallFactInput input,address target,FactView key,u32 mode,CallFactCommon common) on cpu
 requires nonzero(host.begin) requires nonzero(host.next) requires nonzero(host.cast_domain) requires nonzero(host.emit) {
 if(input.original==address()){return;}
 host.begin(context,input.original);ComparisonDomain domain=host.next(context);
 while(domain.present!=0){
  if(mode!=2||domain.common!=0){
   address value=domain.original;
   if(mode==1){value=host.cast_domain(context,value,common);}
   if(address_bits(value)!=0){FactView output=key;output.kind=FactKind::Index;output.first=target;output.payload=value;host.emit(context,output);}
  }
  domain=host.next(context);
 }
}
InternalOperand call_predicate_operand(InternalOperand operand,CallFactInput input,address scalar,FactProjectionHost host) on cpu
 requires nonzero(host.singleton) requires nonzero(host.scalar) {
 if(operand.is_constant!=0){return operand;}
 if(has_call_input(input)){
  CallFactRange point=host.singleton(input.original);
  if(point.lower==point.upper){
   InternalScalar encoding=host.scalar(scalar);
   u64 bits=encoding.kind==2 ? float_bits(encoding.width,point.lower) : point.lower^encoding.bias;
   return InternalOperand(address(),bits,scalar,1);
  }
 }
 return InternalOperand(input.identity,0u64,address(),0);
}

bool has_call_operand(InternalOperand operand) on cpu {
 return operand.is_constant!=0||address_bits(operand.identity)!=0;
}

extern "C" void call_fact(address context,FactView fact,FactProjectionHost host) on cpu
 requires nonzero(host.input) requires nonzero(host.range) requires nonzero(host.boolean)
 requires nonzero(host.select_case) requires nonzero(host.include) requires nonzero(host.include_cases)
 requires nonzero(host.impossible) requires nonzero(host.emit) requires nonzero(host.commit) requires nonzero(host.count)
 requires nonzero(host.comparison) requires nonzero(host.take_clause) requires nonzero(host.mapped_domain) requires nonzero(host.common) requires nonzero(host.converted)
 requires nonzero(host.begin) requires nonzero(host.next) requires nonzero(host.cast_domain) requires nonzero(host.origin)
 requires nonzero(host.emit_common) requires nonzero(host.singleton) requires nonzero(host.emit_predicate)
 requires nonzero(host.inspect_predicate) requires nonzero(host.scalar) requires nonzero(host.compare) {
 if(fact.kind==FactKind::Boolean||fact.kind==FactKind::Zero||fact.kind==FactKind::NonZero){
  u32 truth=0;if(fact.kind==FactKind::Boolean){truth=fact.flag;}if(fact.kind==FactKind::NonZero){truth=1;}
  CallFactInput input=host.input(context,fact.first);if(!has_call_input(input)){return;}
  if(truth==0&&input.nonzero!=0){host.impossible(context);return;}
  CallFactCase selected=host.select_case(input.original,truth);
  if(address_bits(selected.original)!=0&&selected.empty==0){host.include(context,selected.original);}
  if(address_bits(input.identity)!=0){FactView output=fact;output.first=input.identity;host.emit(context,output);host.commit(context);}
  return;
 }
 if(fact.kind==FactKind::Below){
  CallFactInput left=host.input(context,fact.first);CallFactInput right=host.input(context,fact.second);
  if(!has_call_input(left)||!has_call_input(right)){return;}
  if(left.identity!=address()&&right.identity!=address()){
   let first=host.comparison(left);
   let second=host.comparison(right);
   host.take_clause(context,compare_call_below(fact.scalar,fact.flag,first,second));
   return;
  }
  InternalOperand a=call_predicate_operand(InternalOperand(fact.first,0u64,address(),0),left,fact.scalar,host);
  if(!has_call_operand(a)){return;}
  InternalOperand b=call_predicate_operand(InternalOperand(fact.second,0u64,address(),0),right,fact.scalar,host);
  if(!has_call_operand(b)){return;}
  BinaryOperation operation=fact.flag!=0 ? BinaryOperation::Less : BinaryOperation::LessEqual;
  host.emit_predicate(context,InternalPredicate(fact.scalar,operation,a,b),1);
  host.commit(context);
  return;
 }
 if(fact.kind==FactKind::Equal||fact.kind==FactKind::NotEqual){
  CallFactInput left=host.input(context,fact.first);CallFactInput right=host.input(context,fact.second);
  if(fact.kind==FactKind::Equal){
   if(!has_call_input(left)||!has_call_input(right)){return;}
   CallFactRange a=host.range(left.original,18446744073709551615u64,0);CallFactRange b=host.range(right.original,18446744073709551615u64,0);
   if(a.upper<b.lower||b.upper<a.lower){host.impossible(context);return;}
   if(address_bits(left.identity)==0||address_bits(right.identity)==0){return;}
   FactView output=fact;output.first=left.identity;output.second=right.identity;
   if(host.compare(output.first,output.second)>0){output.first=right.identity;output.second=left.identity;}
   host.emit(context,output);
   call_fact_domains(context,host,left,right.identity,fact,0,CallFactCommon(address(),address(),address(),address(),address()));
   call_fact_domains(context,host,right,left.identity,fact,0,CallFactCommon(address(),address(),address(),address(),address()));
   host.commit(context);host.include_cases(context,left.original);host.include_cases(context,right.original);return;
  }
  if(has_call_input(left)&&has_call_input(right)){
   u32 same=0;if(address_bits(left.identity)!=0&&address_bits(right.identity)!=0&&host.compare(left.identity,right.identity)==0){same=1;}
   u32 a_truth=host.boolean(left.original);u32 b_truth=host.boolean(right.original);
   CallFactRange a=host.range(left.original,18446744073709551615u64,0);CallFactRange b=host.range(right.original,18446744073709551615u64,0);
   if(same!=0||(a_truth==0&&b_truth==0)||(a.lower==a.upper&&b.lower==b.upper&&a.lower==b.lower)){host.impossible(context);return;}
   if((a_truth<2&&b_truth<2&&a_truth!=b_truth)||a.upper<b.lower||b.upper<a.lower){return;}
  }
  if(address_bits(left.identity)!=0&&address_bits(right.identity)!=0){
   FactView output=fact;output.first=left.identity;output.second=right.identity;
   if(host.compare(output.first,output.second)>0){output.first=right.identity;output.second=left.identity;}
   host.emit(context,output);host.commit(context);
  }
  return;
 }
 if(fact.kind==FactKind::Index||fact.kind==FactKind::Outside){
  CallFactInput target=host.input(context,fact.first);
  if(address_bits(target.identity)==0){return;}
  if(fact.kind==FactKind::Index){
   CallFactCommon common=host.common(fact.payload);
   if(address_bits(common.source)!=0){
    CallFactInput input=host.input(context,common.source);if(!has_call_input(input)){return;}
    CallFactConverted value=host.converted(input.original,common);InternalScalar scalar=host.scalar(common.to);
    if(scalar.kind==3){u32 truth=host.boolean(input.original);if(truth<2){FactView output=fact;output.kind=FactKind::Boolean;output.first=target.identity;output.flag=truth;host.emit(context,output);}}
    u32 nonzero=input.nonzero;
    if(scalar.kind==0||scalar.kind==1){nonzero=0;if(value.contains_zero==0||(value.known!=0&&value.value!=0u64)){nonzero=1;}}
    if(nonzero!=0){FactView output=fact;output.kind=FactKind::NonZero;output.first=target.identity;host.emit(context,output);}
    if(scalar.kind!=3){
     FactView output=fact;output.first=target.identity;output.scalar=common.to;
     if(value.lower!=0u64){output.kind=FactKind::Minimum;output.value=value.lower;host.emit(context,output);}
     if(value.upper!=scalar.mask){output.kind=FactKind::Maximum;output.value=value.upper;host.emit(context,output);}
    }
    call_fact_domains(context,host,input,target.identity,fact,1,common);
    usize at=0u64;CallFactOrigin source=host.origin(input,at);
    while(address_bits(source.original)!=0){if(source.element==0){host.emit_common(context,target.identity,source.original,common);}at+=1u64;source=host.origin(input,at);}
    if(host.count(context)!=0u64){host.commit(context);}return;
   }
  }
  address mapped=host.mapped_domain(context,fact.payload);
  if(address_bits(mapped)!=0){FactView output=fact;output.first=target.identity;output.payload=mapped;host.emit(context,output);host.commit(context);}return;
 }
 if(fact.kind==FactKind::Minimum||fact.kind==FactKind::Maximum){
  CallFactInput input=host.input(context,fact.first);
  if(has_call_input(input)){
   CallFactRange value=host.range(input.original,fact.mask,1);
   if(fact.kind==FactKind::Minimum){if(value.lower>=fact.value){return;}if(value.upper<fact.value){host.impossible(context);return;}}
   else{if(value.upper<=fact.value){return;}if(value.lower>fact.value){host.impossible(context);return;}}
  }
  if(address_bits(input.identity)!=0){FactView output=fact;output.first=input.identity;host.emit(context,output);host.commit(context);}return;
 }
 if(fact.kind==FactKind::Predicate){
  InternalPredicate original=host.inspect_predicate(fact.payload);
  CallFactInput left=CallFactInput(address(),address(),0);
  if(original.left.is_constant==0){left=host.input(context,original.left.identity);}
  InternalOperand a=call_predicate_operand(original.left,left,original.scalar,host);
  if(!has_call_operand(a)){return;}
  CallFactInput right=CallFactInput(address(),address(),0);
  if(original.right.is_constant==0){right=host.input(context,original.right.identity);}
  InternalOperand b=call_predicate_operand(original.right,right,original.scalar,host);
  if(!has_call_operand(b)){return;}
  host.emit_predicate(context,InternalPredicate(original.scalar,original.operation,a,b),fact.flag);
  CallFactCommon common=CallFactCommon(address(),address(),address(),address(),address());
  if(address_bits(left.identity)!=0){call_fact_domains(context,host,left,left.identity,fact,2,common);}
  if(address_bits(right.identity)!=0){call_fact_domains(context,host,right,right.identity,fact,2,common);}
  host.commit(context);
 }
}

bool origins_contain(IdentityRecords origins,address target) on cpu {
 u64 i=0u64;
 while(i<u64(origins.count)){
  address item=unsafe_address(address_bits(origins.records)+i*size_of<IdentityKey>());
  if(order_identity(item,target)==0){return true;}
  i+=1u64;
 }
 return false;
}

u32 length_relation_index(address index_domains,IdentityRecords length_origins,address length_domains,u64 margin) on cpu {
 if(index_domains==address()){return 0;}
 IndexDomainKey sum_key;
 address sum_slot=physical_key(address_of(sum_key));
 FactCursor cursor=domain_tree_cursor(index_domains);
 while(true){
  address domain=domain_tree_next(index_domains,address_of(cursor),0);
  if(domain==address()){return 0;}
  DomainKind kind=unsafe_position<DomainKind>(domain);
  if(kind==DomainKind::Data){
   IdentityKey id=IdentityKey(IdentityKind::DataLength,0,unsafe_position<u64>(domain_field(domain,8u64)),0u64,0u64);
   if(origins_contain(length_origins,physical_key(address_of(id)))){return 1;}
  }else if(kind==DomainKind::Tile){
   IdentityKey id=IdentityKey(IdentityKind::TileLength,0,0u64,0u64,0u64);
   if(origins_contain(length_origins,physical_key(address_of(id)))){return 1;}
  }else if(kind==DomainKind::View){
   if(origins_contain(length_origins,domain_field(domain,72u64))){return 1;}
  }else if(kind==DomainKind::Upper){
   if(u64(unsafe_position<u32>(domain_field(domain,40u64)))>=margin
    &&origins_contain(length_origins,domain_field(domain,8u64))){return 1;}
  }else if(kind==DomainKind::Shifted){
   if(u64(unsafe_position<u32>(domain_field(domain,72u64)))>=margin&&length_domains!=address()){
    write_domain_pair(sum_slot,DomainKind::Sum,domain_field(domain,8u64),domain_field(domain,40u64),0);
    if(domain_tree_contains(length_domains,sum_slot)!=0){return 1;}
    write_domain_pair(sum_slot,DomainKind::Sum,domain_field(domain,40u64),domain_field(domain,8u64),0);
    if(domain_tree_contains(length_domains,sum_slot)!=0){return 1;}
   }
  }
 }
}

u32 length_relation_length(IdentityRecords index_origins,address index_domains,address length_domains,u64 margin) on cpu {
 if(length_domains==address()){return 0;}
 IndexDomainKey lo_key;
 IndexDomainKey hi_key;
 address lo=physical_key(address_of(lo_key));
 address hi=physical_key(address_of(hi_key));
 FactCursor cursor=domain_tree_cursor(length_domains);
 while(true){
  address domain=domain_tree_next(length_domains,address_of(cursor),0);
  if(domain==address()){return 0;}
  if(unsafe_position<DomainKind>(domain)==DomainKind::Offset){
   u64 dist=u64(unsafe_position<u32>(domain_field(domain,40u64)));
   address base=domain_field(domain,8u64);
   if(dist>=margin){
    if(origins_contain(index_origins,base)){return 1;}
    if(index_domains!=address()){
     write_domain_bound(lo,DomainKind::Offset,base,0);
     write_domain_bound(hi,DomainKind::Offset,base,u32(dist-margin));
     if(domain_tree_contains_range(index_domains,lo,hi)!=0){return 1;}
    }
   }
   if(index_domains!=address()){
    u32 minimum=dist>=margin ? 0 : 1;
    write_domain_bound(lo,DomainKind::Upper,base,minimum);
    write_domain_bound(hi,DomainKind::Upper,base,4294967295);
    if(domain_tree_contains_range(index_domains,lo,hi)!=0){return 1;}
   }
  }
 }
}

extern "C" u32 proof_length_relation(IdentityRecords index_origins,address index_domains,
 IdentityRecords length_origins,address length_domains,u32 strict) on cpu {
 u64 margin=u64(strict);
 if(length_relation_index(index_domains,length_origins,length_domains,margin)!=0){return 1;}
 return length_relation_length(index_origins,index_domains,length_domains,margin);
}


extern "C" void project_call_proof(address context,ProofCallWidths widths,ProofCallHost host) on cpu
 requires nonzero(host.begin) requires nonzero(host.input) requires nonzero(host.merge_input) requires nonzero(host.keep_origin)
 requires nonzero(host.domain) requires nonzero(host.direct) requires nonzero(host.common) requires nonzero(host.derived) {
 usize component=0u64;
 while(component<widths.origins||component<widths.domains) {
  bool has_origins=component<widths.origins;
  bool has_domains=component<widths.domains;
  host.begin(context,component,has_origins?1:0,(has_origins||has_domains)?1:0);
  if(has_origins) {
   CallFactInput input=host.input(context);
   while(input.original!=address()||input.identity!=address()) {
    if(input.original!=address()){host.merge_input(context,input.original);}
    else{host.keep_origin(context,input.identity);}
    input=host.input(context);
   }
  }
  if(has_domains) {
   ProofCallDomain next=host.domain(context);
   while(next.original!=address()) {
    if(next.kind==1){host.common(context,next.original);}
    else if(next.kind==2){host.derived(context,next.original);}
    else{host.direct(context,next.original);}
    next=host.domain(context);
   }
  }
  component+=1u64;
 }
}
