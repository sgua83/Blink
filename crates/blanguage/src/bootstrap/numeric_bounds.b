module bootstrap.numeric_bounds;
import codec.scalar_ranges;
import codec.builtin_type;
import bootstrap.scalar_values;
import bootstrap.float_ranges;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.output_bindings;

FactView internal_key(FactKind kind,address identity,address scalar,u64 value) on cpu {
    return FactView(1,kind,identity,address(),address(),scalar,value,0u64,0,0);
}

address find_numeric_bound(address owner,FactView bound) on cpu {
    bool lower=bound.kind==FactKind::Minimum;
    FactView limit=bound;
    limit.value=lower ? 18446744073709551615u64 : 0u64;
    address found=conflict_fact_select(owner,address_of(limit),u32(lower),0);
    if(found==address()){return address();}
    FactView previous=read_fact_fields(found);
    if(previous.kind!=bound.kind||order_identity(previous.first,bound.first)!=0
        ||fact_scalar_tag(previous.scalar)!=fact_scalar_tag(bound.scalar)){return address();}
    return found;
}

extern "C" void numeric_bounds(address source,address roots,address output) on cpu {
    FactCursor cursor=fact_tree_kind_range(source,u32(FactKind::Minimum),u32(FactKind::Maximum));
    while(true){
        address row=fact_tree_next(source,address_of(cursor),0);
        if(row==address()){return;}
        FactKind kind=unsafe_position<FactKind>(row);
        FactView bound=read_fact_fields(row);
        if(roots!=address()){
            address root=find_output_binding(roots,bound.first);
            if(root!=address()){bound.first=root;}
        }
        address current=find_numeric_bound(output,bound);
        if(current!=address()){
            FactView previous=read_fact_fields(current);
            bool stronger=kind==FactKind::Minimum ? bound.value>previous.value : bound.value<previous.value;
            if(!stronger){continue;}
            fact_tree_remove(output,current);
        }
        FactKey key;
        address raw=unsafe_address(address_bits(address_of(key)));
        materialize_fact(bound,raw);
        fact_tree_insert(output,raw);
    }
}

extern "C" BitRange numeric_limits(address owner,address identity,address scalar) on cpu {
    address lower=find_numeric_bound(owner,internal_key(FactKind::Minimum,identity,scalar,0u64));
    address upper=find_numeric_bound(owner,internal_key(FactKind::Maximum,identity,scalar,0u64));
    return BitRange(lower==address() ? 0u64 : read_fact_fields(lower).value,
          upper==address() ? inspect_fact_scalar(scalar).mask : read_fact_fields(upper).value);
}

BinaryOperation predicate_operation(ComparisonKind comparison) on cpu {
    if(comparison==ComparisonKind::Equal){return BinaryOperation::Equal;}
    if(comparison==ComparisonKind::NotEqual){return BinaryOperation::NotEqual;}
    if(comparison==ComparisonKind::Less){return BinaryOperation::Less;}
    if(comparison==ComparisonKind::Greater){return BinaryOperation::Greater;}
    if(comparison==ComparisonKind::LessEqual){return BinaryOperation::LessEqual;}
    return BinaryOperation::GreaterEqual;
}

struct ConflictFacts { address owner; FactCursor cursor; u32 aliases; u32 kinds_mask; };

const u32 KIND_MIN = 1;
const u32 KIND_MAX = 2;
const u32 KIND_NONZERO = 4;
const u32 KIND_BOOL = 8;
const u32 KIND_ZERO = 16;

FactView read_internal_fact(address key) on cpu {
 if(key!=address()){return read_fact_fields(key);}
 return FactView(0,FactKind::Equal,address(),address(),address(),address(),0u64,0u64,0,0);
}

FactView next_internal_fact(inout ConflictFacts input) on cpu {
 return read_internal_fact(conflict_fact_next(input.owner,address_of(input.cursor),input.aliases));
}

bool has_internal_fact(ConflictFacts input,FactView query) on cpu {
 return conflict_fact_contains(input.owner,address_of(query),input.aliases);
}
bool internal_same_limit(FactView fact,FactKind kind,address identity,address scalar) on cpu {
 return fact.present!=0&&fact.kind==kind
    &&order_identity(fact.first,identity)==i32(0)&&fact_scalar_tag(fact.scalar)==fact_scalar_tag(scalar);
}
FactView internal_limit(ConflictFacts input,FactView key,u32 preceding) on cpu {
 FactView found=read_internal_fact(conflict_fact_select(input.owner,address_of(key),preceding,input.aliases));
 if(!internal_same_limit(found,key.kind,key.first,key.scalar)){found.present=0;}
 return found;
}
BitRange internal_clip(ConflictFacts input,address identity,address scalar,FactScalarView info,BitRange bounds,u32 mask) on cpu {
 u64 lower=bounds.lower;u64 upper=bounds.upper;
 if(info.kind==0&&(mask&KIND_NONZERO)!=0&&has_internal_fact(input,internal_key(FactKind::NonZero,identity,scalar,0u64))){lower=max(lower,1u64);}
 if((mask&KIND_ZERO)!=0&&has_internal_fact(input,internal_key(FactKind::Zero,identity,scalar,0u64))){lower=max(lower,info.bias);upper=min(upper,info.bias);}
 return BitRange(lower,upper);
}
BitRange internal_bounds(ConflictFacts input,address identity,address scalar,FactScalarView info,u32 mask) on cpu {
 u64 lo_val=0u64;
 if((mask&KIND_MIN)!=0){
  FactView lo=internal_limit(input,internal_key(FactKind::Minimum,identity,scalar,info.mask),1);
  if(lo.present!=0){lo_val=lo.value;}
 }
 u64 hi_val=info.mask;
 if((mask&KIND_MAX)!=0){
  FactView hi=internal_limit(input,internal_key(FactKind::Maximum,identity,scalar,0u64),0);
  if(hi.present!=0){hi_val=hi.value;}
 }
 return internal_clip(input,identity,scalar,info,BitRange(lo_val,hi_val),mask);
}
BitRange internal_operand(ConflictFacts input,NumericOperand operand,address scalar,FactScalarView info,u32 mask) on cpu {
 if(operand.kind==OperandKind::Constant){
  u64 value=info.kind==2 ? float_order(info.width,operand.bits) : operand.bits^info.bias;
  return BitRange(value,value);
 }
 IdentityKey identity=make_key_identity(operand.identity);
 address raw=unsafe_address(address_bits(address_of(identity)));
 return internal_bounds(input,raw,scalar,info,mask);
}
u32 internal_not_equal(ConflictFacts input,FactView fact) on cpu {
 if(order_identity(fact.first,fact.second)==i32(0)){return 1;}
 u32 mask=input.kinds_mask;
 address nil=unsafe_address(0u64);
 bool left_zero=(mask&KIND_ZERO)!=0&&has_internal_fact(input,internal_key(FactKind::Zero,fact.first,nil,0u64));
 bool right_zero=(mask&KIND_ZERO)!=0&&has_internal_fact(input,internal_key(FactKind::Zero,fact.second,nil,0u64));
 if(left_zero&&right_zero){return 1;}
 if((mask&KIND_BOOL)!=0){
  for(truth in 0..2){
   FactView left=internal_key(FactKind::Boolean,fact.first,nil,0u64);left.flag=truth;
   FactView right=left;right.first=fact.second;
   if(has_internal_fact(input,left)&&has_internal_fact(input,right)){return 1;}
  }
 }
 if((mask&(KIND_MIN|KIND_MAX|KIND_ZERO))==0){return 0;}
 let integers=array<u8,4>(u8(u32(BuiltinScalar::U32)),u8(u32(BuiltinScalar::I32)),
     u8(u32(BuiltinScalar::U64)),u8(u32(BuiltinScalar::I64)));
 for(i in 0..4){
  address scalar=address_of(integers[i]);
  FactScalarView info=inspect_fact_scalar(scalar);
  BitRange left=left_zero ? BitRange(info.bias,info.bias) : internal_bounds(input,fact.first,scalar,info,mask);
  if(left.lower!=left.upper){continue;}
  BitRange right=right_zero ? BitRange(info.bias,info.bias) : internal_bounds(input,fact.second,scalar,info,mask);
  if(right.lower==right.upper&&left.lower==right.lower){return 1;}
 }
 return 0;
}
u32 internal_conflict(address owner,u32 aliases) on cpu {
 ConflictFacts input=ConflictFacts(owner,conflict_fact_cursor(owner,aliases),aliases,0);
 FactView fact=next_internal_fact(input);
 while(fact.present!=0){
  if(fact.kind==FactKind::Minimum){input.kinds_mask|=KIND_MIN;}
  else if(fact.kind==FactKind::Maximum){input.kinds_mask|=KIND_MAX;}
  else if(fact.kind==FactKind::NonZero){input.kinds_mask|=KIND_NONZERO;}
  else if(fact.kind==FactKind::Boolean){input.kinds_mask|=KIND_BOOL;}
  else if(fact.kind==FactKind::Zero){input.kinds_mask|=KIND_ZERO;}
  FactView key=fact;
  if(fact.kind==FactKind::Boolean||fact.kind==FactKind::Predicate){
   key.flag=1-fact.flag;if(has_internal_fact(input,key)){return 1;}
   if(fact.kind==FactKind::Predicate){
    NumericPredicate predicate=capture_key_predicate(fact.payload);
    u8 tag=u8(u32(predicate.scalar));
    address scalar=address_of(tag);
    FactScalarView info=inspect_fact_scalar(scalar);
    BitRange left=internal_operand(input,predicate.left,scalar,info,input.kinds_mask);
    BitRange right=internal_operand(input,predicate.right,scalar,info,input.kinds_mask);
    if(info.kind==2){
     if(float_comparison_possible(predicate.operation,info.width,left,right,fact.flag)==0){return 1;}
    }else if(left.lower==left.upper&&right.lower==right.upper){
     BinaryOperation operation=predicate_operation(predicate.operation);
     u64 result=binary(operation,info.width,info.kind==1 ? 1 : 0,left.lower^info.bias,right.lower^info.bias);
     if(result!=u64(fact.flag)){return 1;}
    }
   }
  }else if(fact.kind==FactKind::Zero||fact.kind==FactKind::NonZero){
   key.kind=fact.kind==FactKind::Zero ? FactKind::NonZero : FactKind::Zero;
   if(has_internal_fact(input,key)){return 1;}
  }else if(fact.kind==FactKind::Outside){
   InternalUpper upper=inspect_fact_upper(fact.payload);
   if(upper.present!=0&&upper.distance==0&&order_identity(fact.first,upper.identity)==i32(0)){return 1;}
   key.kind=FactKind::Index;
   if(has_internal_fact(input,key)){return 1;}
  }else if(fact.kind==FactKind::Minimum||fact.kind==FactKind::Maximum){
   FactView first=fact;
   FactScalarView info=inspect_fact_scalar(first.scalar);
   u64 lower=0u64;
   while(true){
    if(first.kind==FactKind::Minimum&&fact.value<=info.mask){lower=fact.value;}
    fact=next_internal_fact(input);
    if(!internal_same_limit(fact,first.kind,first.first,first.scalar)){break;}
   }
   u64 upper=first.value;
   if(first.kind==FactKind::Minimum){
    FactView hi=internal_limit(input,internal_key(FactKind::Maximum,first.first,first.scalar,0u64),0);
    upper=hi.present!=0 ? hi.value : info.mask;
   }else{
    // The Minimum segment precedes Maximum in both original ordered inputs.
    if((input.kinds_mask&KIND_MIN)!=0){
     FactView lo=internal_limit(input,internal_key(FactKind::Minimum,first.first,first.scalar,info.mask),1);
     if(lo.present!=0){continue;}
    }
   }
   if(lower>upper){return 1;}
   if(info.bias<lower||info.bias>upper){
    if(has_internal_fact(input,internal_key(FactKind::Zero,first.first,first.scalar,0u64))){return 1;}
   }else if(lower==upper&&has_internal_fact(input,internal_key(FactKind::NonZero,first.first,first.scalar,0u64))){
    return 1;
   }
   continue;
  }else if(fact.kind==FactKind::NotEqual){
   if(internal_not_equal(input,fact)!=0){return 1;}
  }else if(fact.kind==FactKind::Below){
   if(fact.flag!=0&&order_identity(fact.first,fact.second)==i32(0)){return 1;}
   key.first=fact.second;key.second=fact.first;key.flag=1;
   if(has_internal_fact(input,key)){return 1;}
   if(fact.flag!=0){key.flag=0;if(has_internal_fact(input,key)){return 1;}}
   u32 below_mask=input.kinds_mask|KIND_ZERO;
   if((below_mask&(KIND_MIN|KIND_MAX|KIND_NONZERO|KIND_ZERO))!=0){
    FactScalarView info=inspect_fact_scalar(fact.scalar);
    BitRange left=internal_bounds(input,fact.first,fact.scalar,info,below_mask);
    BitRange right=internal_bounds(input,fact.second,fact.scalar,info,below_mask);
    if(left.lower>right.upper||(fact.flag!=0&&left.lower==right.upper)){return 1;}
   }
  }
  fact=next_internal_fact(input);
 }
 return 0;
}

void prepare_conflict_roots(address roots,address facts) on cpu {
    extend_equality_roots(roots,facts);
    close_computed_facts(roots,facts,address());
}

void alias_facts_append_tree(address aliases,address source,address roots) on cpu {
    if(source==address()||unsafe_position<OrderedTree>(source).count==0u64){return;}
    FactCursor cursor=fact_tree_cursor(source);
    while(true){
        address key=fact_tree_next(source,address_of(cursor),0);
        if(key==address()){return;}
        alias_facts_insert(aliases,key,roots,c_function(find_output_binding));
    }
}

u32 conflict_with_roots_in(address owner,address facts,address roots) on cpu {
    if(unsafe_position<OrderedTree>(roots).count==0){return internal_conflict(facts,0);}
    let aliases=address_of(unsafe_position<PreparedConflicts>(owner).aliases);
    let changed=address_of(unsafe_position<PreparedConflicts>(owner).changed);
    alias_facts_build(aliases,changed,facts,roots,c_function(find_output_binding));
    return internal_conflict(aliases,1);
}

u32 conflict_delta_with_roots_in(address owner,address environment,address additions,address numeric,address roots) on cpu {
    if(unsafe_position<OrderedTree>(roots).count==0){return internal_conflict(environment,0);}
    let aliases=address_of(unsafe_position<PreparedConflicts>(owner).aliases);
    alias_facts_append_tree(aliases,additions,roots);
    alias_facts_append_tree(aliases,numeric,roots);
    return internal_conflict(aliases,1);
}

void conflict_append_slice_in(address owner,address slice_owner,address roots) on cpu {
    if(unsafe_position<OrderedTree>(roots).count==0){return;}
    FactSlice slice=unsafe_position<FactSlice>(slice_owner);
    if(slice.count==0u64){return;}
    let aliases=address_of(unsafe_position<PreparedConflicts>(owner).aliases);
    let stride=size_of<FactKey>();
    u64 i=0u64;
    while(i<slice.count){
        alias_facts_insert(aliases,unsafe_address(address_bits(slice.keys)+i*stride),
            roots,c_function(find_output_binding));
        i+=1u64;
    }
}

extern "C" u32 contradictory_with_roots(address facts,address roots) on cpu {
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    PreparedConflicts workspace=PreparedConflicts(empty,empty,empty);
    let owner=address_of(workspace);
    let result=conflict_with_roots_in(owner,facts,roots);
    release_prepared_conflicts(owner);
    return result;
}

extern "C" u32 contradictory_facts(address facts) on cpu {
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    PreparedConflicts workspace=PreparedConflicts(empty,empty,empty);
    let owner=address_of(workspace);
    prepare_conflicts(owner,facts);
    let result=prepared_conflict(owner,facts);
    release_prepared_conflicts(owner);
    return result;
}

// A prepared query uses the equality roots of the initial environment for every edit.
extern "C" void prepare_conflicts(address owner,address facts) on cpu {
    address roots=address_of(unsafe_position<PreparedConflicts>(owner).roots);
    ordered_tree_reset(roots);
    prepare_conflict_roots(roots,facts);
    if(unsafe_position<OrderedTree>(roots).count!=0){
        alias_facts_build(address_of(unsafe_position<PreparedConflicts>(owner).aliases),
            address_of(unsafe_position<PreparedConflicts>(owner).changed),
            facts,roots,c_function(find_output_binding));
    }
}

extern "C" u32 prepared_conflict(address owner,address facts) on cpu {
    if(unsafe_position<PreparedConflicts>(owner).roots.count==0){return internal_conflict(facts,0);}
    return internal_conflict(address_of(unsafe_position<PreparedConflicts>(owner).aliases),1);
}

extern "C" u32 prepared_insert_conflict_fact(address owner,address fact) on cpu {
    address roots=address_of(unsafe_position<PreparedConflicts>(owner).roots);
    if(unsafe_position<OrderedTree>(roots).count==0){return 1;}
    return alias_facts_insert(address_of(unsafe_position<PreparedConflicts>(owner).aliases),
        fact,roots,c_function(find_output_binding));
}

extern "C" void prepared_remove_conflict_fact(address owner,address fact) on cpu {
    address roots=address_of(unsafe_position<PreparedConflicts>(owner).roots);
    if(unsafe_position<OrderedTree>(roots).count!=0){
        alias_facts_remove(address_of(unsafe_position<PreparedConflicts>(owner).aliases),
            fact,roots,c_function(find_output_binding));
    }
}

extern "C" void release_prepared_conflicts(address owner) on cpu {
    fact_tree_clear(address_of(unsafe_position<PreparedConflicts>(owner).changed));
    fact_tree_clear(address_of(unsafe_position<PreparedConflicts>(owner).aliases));
    fact_tree_clear(address_of(unsafe_position<PreparedConflicts>(owner).roots));
}
