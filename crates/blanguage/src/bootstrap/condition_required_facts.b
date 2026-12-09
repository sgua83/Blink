module bootstrap.condition_required_facts;
import bootstrap.common_facts;
import bootstrap.fact_key;
import bootstrap.numeric_bounds;
import codec.builtin_type;

extern "C" void clear_required_records(address owner) on cpu {
 release_prepared_conflicts(address_of(unsafe_position<RequiredRecords>(owner).conflicts));
 let records=unsafe_position<RequiredRecords>(owner);
 address record=records.first;
 while(record!=records.next){
  fact_tree_clear(address_of(unsafe_position<RequiredRecord>(record).facts));
  record=unsafe_address(address_bits(record)+size_of<RequiredRecord>());
 }
}

RequiredValue required_empty() on cpu { return RequiredValue(address(),address()); }

RequiredValue create_required_value(address records) on cpu {
    address record=unsafe_position<RequiredRecords>(records).free;
    if(record==address()){
        record=unsafe_position<RequiredRecords>(records).next;
        unsafe_position<RequiredRecords>(records).next=unsafe_address(address_bits(record)+size_of<RequiredRecord>());
    }else{
        unsafe_position<RequiredRecords>(records).free=unsafe_position<RequiredRecord>(record).next;
    }
    unsafe_position<RequiredRecord>(record).uses=1u64;
    return RequiredValue(address_of(unsafe_position<RequiredRecord>(record).facts),record);
}

extern "C" void retain_required(RequiredValue value) on cpu {
    if(value.record!=address()){unsafe_position<RequiredRecord>(value.record).uses+=1u64;}
}

extern "C" void release_required(address records,RequiredValue value) on cpu {
    if(value.record==address()){return;}
    usize uses=unsafe_position<RequiredRecord>(value.record).uses-1u64;
    unsafe_position<RequiredRecord>(value.record).uses=uses;
    if(uses!=0u64){return;}
    unsafe_position<OrderedTree>(value.facts).root=0u64;
    unsafe_position<OrderedTree>(value.facts).count=0u64;
    unsafe_position<RequiredRecord>(value.record).next=unsafe_position<RequiredRecords>(records).free;
    unsafe_position<RequiredRecords>(records).free=value.record;
}

extern "C" void release_required_shared(address records) on cpu {
    let shared=unsafe_position<RequiredRecords>(records).shared;
    unsafe_position<RequiredRecords>(records).shared=required_empty();
    release_required(records,shared);
}

void collect_required(address left,address right,u32 operation,address output) on cpu {
    array<FactCursor,2> cursors = array<FactCursor,2>(fact_tree_cursor(left), fact_tree_cursor(right));
    fact_tree_collect_merge(left, right, address_of(cursors[0]), operation, output);
}

extern "C" RequiredValue required_leaf_value(address records,address environment,address facts) on cpu {
    if(unsafe_position<OrderedTree>(environment).count==0u64||unsafe_position<OrderedTree>(facts).count==0u64){
        return RequiredValue(facts,address());
    }
    if(fact_tree_relation(facts,environment,0)!=0){
        return cross_conflict(environment,facts,0)==0 ? RequiredValue(facts,address()) : required_empty();
    }
    let result=create_required_value(records);
    collect_required(facts,environment,2,result.facts);
    if(cross_conflict(environment,result.facts,0)!=0){
        release_required(records,result);
        return required_empty();
    }
    return result;
}

extern "C" RequiredValue required_union_values(address records,RequiredValue left,RequiredValue right) on cpu {
    let a=left.facts;
    let b=right.facts;
    let a_count=unsafe_position<OrderedTree>(a).count;
    let b_count=unsafe_position<OrderedTree>(b).count;
    let count=fact_tree_union_count(a,b);
    if(count==b_count){release_required(records,left);return right;}
    if(count==a_count){release_required(records,right);return left;}
    if(cross_conflict(a,b,1)!=0){
        release_required(records,left);
        release_required(records,right);
        return required_empty();
    }
    let swap=a_count<b_count;
    let larger=swap ? right : left;
    let smaller=swap ? left : right;
    if(larger.record!=address()&&unsafe_position<RequiredRecord>(larger.record).uses==1u64){
        fact_tree_extend_ordered(larger.facts,smaller.facts,count);
        release_required(records,smaller);
        return larger;
    }
    let result=create_required_value(records);
    fact_tree_reserve(result.facts,count);
    collect_required(a,b,0,result.facts);
    release_required(records,left);
    release_required(records,right);
    return result;
}

extern "C" RequiredValue required_common_values(address records,RequiredInput input,
    RequiredValue left,RequiredValue right) on cpu {
    if(left.facts==address()){return right;}
    if(right.facts==address()){return left;}
    RequiredValue shared=unsafe_position<RequiredRecords>(records).shared;
    let created=shared.facts==address()&&unsafe_position<OrderedTree>(input.roots).count!=0u64
        ? create_required_value(records) : required_empty();
    let result=create_required_value(records);
    let fold=fold_disjunction(DisjunctionInput(input.environment,input.roots,input.members,
        left.facts,right.facts,shared.facts,created.facts),result.facts);
    if(fold.cache_created!=0){shared=created;unsafe_position<RequiredRecords>(records).shared=created;}
    else{release_required(records,created);}
    if(fold.kind==CommonResultKind::Left){
        release_required(records,right);
        release_required(records,result);
        return left;
    }
    if(fold.kind==CommonResultKind::Right){
        release_required(records,left);
        release_required(records,result);
        return right;
    }
    release_required(records,left);
    release_required(records,right);
    if(fold.kind==CommonResultKind::Shared){
        release_required(records,result);
        retain_required(shared);
        return shared;
    }
    return result;
}

u32 cross_contains(address tree,FactView view) on cpu {
 return fact_tree_contains_view(tree,address_of(view));
}
bool cross_range(address tree,FactView first,FactView last,u32 exclude_first,u32 exclude_last) on cpu {
 return fact_tree_range_contains_view(tree,FactBound(address_of(first),exclude_first),FactBound(address_of(last),exclude_last));
}
bool integer_limit_excludes_zero(FactView limit) on cpu {
 FactScalarView scalar=inspect_fact_scalar(limit.scalar);
 return scalar.kind<2&&(limit.kind==FactKind::Minimum ? limit.value>scalar.bias : limit.value<scalar.bias);
}

bool cross_zero_excluded(address tree,FactView zero,FactKind kind,u32 reverse) on cpu {
 // Bound keys are compared by their physical scalar byte after the identity.
 u8 first=u8(0);
 u8 last=u8(255);
 FactView lower=zero;lower.kind=kind;lower.scalar=address_of(first);
 FactView upper=lower;upper.scalar=address_of(last);upper.value=~0u64;
 FactKey low_key;
 FactKey high_key;
 address low=unsafe_address(address_bits(address_of(low_key)));
 address high=unsafe_address(address_bits(address_of(high_key)));
 materialize_fact(lower,low);
 materialize_fact(upper,high);
 FactCursor cursor=fact_tree_range(tree,FactBound(low,0),FactBound(high,0));
 while(true){
  address row=fact_tree_next(tree,address_of(cursor),reverse);
  if(row==address()){return false;}
  if(integer_limit_excludes_zero(read_fact_fields(row))){return true;}
 }
}
bool equal_has_below_conflict(address other,FactView fact,inout i32 other_has_below) on cpu {
 if(order_identity(fact.first,fact.second)>i32(0)){return false;}
 if(other_has_below<i32(0)){
  other_has_below=fact_tree_kind_range(other,u32(FactKind::Below),u32(FactKind::Below)).front==0u64 ? i32(0) : i32(1);
 }
 if(other_has_below==i32(0)){return false;}
 array<u8,4> integers=array<u8,4>(u8(u32(BuiltinScalar::U32)),u8(u32(BuiltinScalar::I32)),u8(u32(BuiltinScalar::U64)),u8(u32(BuiltinScalar::I64)));
 for(i in 0..4){
  FactView key=fact;key.kind=FactKind::Below;key.flag=1;key.scalar=address_of(integers[i]);
  if(cross_contains(other,key)!=0){return true;}
  key.first=fact.second;key.second=fact.first;
  if(cross_contains(other,key)!=0){return true;}
 }
 return false;
}

u32 cross_conflict(address left,address right,u32 may_share) on cpu {
 OrderedTree lt=unsafe_position<OrderedTree>(left);
 OrderedTree rt=unsafe_position<OrderedTree>(right);
 if(lt.count==0u64||rt.count==0u64){return 0;}
 bool left_smaller=lt.count<rt.count;
 OrderedTree side_tree=left_smaller ? lt : rt;
 address other=left_smaller ? right : left;
 u64 base=address_bits(side_tree.records)+size_of<OrderedNode>();
 u64 stride=size_of<OrderedNode>()+size_of<FactKey>();
 i32 other_has_below=-i32(1);
 u64 index=0u64;
 while(index<side_tree.count){
  address original=unsafe_address(base+index*stride);
  index+=1u64;
  if(may_share!=0&&fact_tree_contains(other,original)!=0){continue;}
  FactView fact=read_fact_fields(original);
  FactView key=fact;
  if(fact.kind==FactKind::Boolean||fact.kind==FactKind::Predicate){
   key.flag=1-fact.flag;if(cross_contains(other,key)!=0){return 1;}
  }else if(fact.kind==FactKind::NonZero||fact.kind==FactKind::Zero){
   key.kind=fact.kind==FactKind::NonZero ? FactKind::Zero : FactKind::NonZero;
   if(cross_contains(other,key)!=0){return 1;}
   if(fact.kind==FactKind::Zero&&(cross_zero_excluded(other,fact,FactKind::Minimum,1)||
       cross_zero_excluded(other,fact,FactKind::Maximum,0))){return 1;}
  }else if(fact.kind==FactKind::Index||fact.kind==FactKind::Outside){
   key.kind=fact.kind==FactKind::Index ? FactKind::Outside : FactKind::Index;
   if(cross_contains(other,key)!=0){return 1;}
  }else if(fact.kind==FactKind::Below){
   key.first=fact.second;key.second=fact.first;key.flag=1;
   if(cross_contains(other,key)!=0){return 1;}
   if(fact.flag!=0){
    key.flag=0;if(cross_contains(other,key)!=0){return 1;}
    if(cross_contains(other,ordered_fact_equal(fact,order_identity(fact.first,fact.second)))!=0){return 1;}
   }
  }else if(fact.kind==FactKind::Equal){
   key.kind=FactKind::NotEqual;if(cross_contains(other,key)!=0){return 1;}
   if(equal_has_below_conflict(other,fact,other_has_below)){return 1;}
  }else if(fact.kind==FactKind::NotEqual){
   if(cross_contains(other,ordered_fact_equal(fact,order_identity(fact.first,fact.second)))!=0){return 1;}
  }else if(fact.kind==FactKind::Minimum){
   FactScalarView scalar=inspect_fact_scalar(fact.scalar);
   key.kind=FactKind::Zero;
   if(scalar.kind<2&&fact.value>scalar.bias&&cross_contains(other,key)!=0){return 1;}
   key.kind=FactKind::Maximum;FactView lower=key;lower.value=0u64;
   if(cross_range(other,lower,key,0,1)){return 1;}
  }else if(fact.kind==FactKind::Maximum){
   FactScalarView scalar=inspect_fact_scalar(fact.scalar);
   key.kind=FactKind::Zero;
   if(scalar.kind<2&&fact.value<scalar.bias&&cross_contains(other,key)!=0){return 1;}
   key.kind=FactKind::Minimum;FactView upper=key;upper.value=scalar.mask;
   if(cross_range(other,key,upper,1,0)){return 1;}
  }
 }
 return 0;
}

extern "C" bool required_facts_consistent(address records,address environment,address facts) on cpu {
    let conflicts=address_of(unsafe_position<RequiredRecords>(records).conflicts);
    prepare_conflicts(conflicts,facts);
    return prepared_conflict(conflicts,facts)==0&&cross_conflict(environment,facts,0)==0;
}
