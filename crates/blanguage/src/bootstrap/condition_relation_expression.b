module bootstrap.condition_relation_expression;
import codec.builtin_type;
import bootstrap.numeric_bounds;
import bootstrap.output_bindings;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.proof_facts;

bool relation_wide_equal(IntegerWide a,IntegerWide b) on cpu {return a.low==b.low&&a.high==b.high;}
bool relation_wide_nonzero(IntegerWide a) on cpu {return a.low!=0u64||a.high!=0u64;}
IntegerWide relation_zero() on cpu {return IntegerWide(0u64,0u64);}
IntegerWide relation_one() on cpu {return IntegerWide(1u64,0u64);}
IntegerWide relation_minus_one() on cpu {return IntegerWide(18446744073709551615u64,18446744073709551615u64);}
IntegerWide relation_number(InternalScalar scalar,u64 bits) on cpu {
 u64 low=bits&scalar.mask;u64 high=0u64;
 if(scalar.kind==1&&(low&scalar.bias)!=0u64){low|=~scalar.mask;high=18446744073709551615u64;}
 return IntegerWide(low,high);
}
RelationRange relation_scalar_bounds(InternalScalar scalar) on cpu {return RelationRange(1,relation_number(scalar,scalar.bias),relation_number(scalar,scalar.mask^scalar.bias));}
IdentityKey relation_no_source() on cpu {return IdentityKey(IdentityKind::Register,0,0u64,0u64,0u64);}
RelationAffine relation_none() on cpu {return RelationAffine(0,0,relation_no_source(),relation_zero(),relation_zero());}
RelationAffine relation_constant(IntegerWide value) on cpu {return RelationAffine(1,0,relation_no_source(),relation_zero(),value);}
RelationAffine relation_symbol(address source,IntegerWide scale) on cpu {
 return RelationAffine(1,1,make_key_identity(capture_key_identity(source)),scale,relation_zero());
}
RelationAffine relation_scaled(RelationAffine input,IntegerWide factor) on cpu {
 if(input.present==0){return relation_none();}IntegerWideChecked scale=integer_wide_checked_multiply(input.scale,factor);if(scale.present==0){return relation_none();}
 IntegerWideChecked offset=integer_wide_checked_multiply(input.offset,factor);if(offset.present==0){return relation_none();}
 return RelationAffine(1,u32(input.sourced!=0&&relation_wide_nonzero(scale.value)),input.source,scale.value,offset.value);
}
bool same_relation_source(IdentityKey a, IdentityKey b) on cpu {
    return a.kind == b.kind && a.packed == b.packed &&
        a.first == b.first && a.second == b.second && a.third == b.third;
}

RelationAffine relation_plus(RelationAffine a,RelationAffine b) on cpu {
 if(a.present==0||b.present==0){return relation_none();}
 if(a.sourced!=0&&b.sourced!=0&&!same_relation_source(a.source,b.source)){return relation_none();}
 IntegerWideChecked scale=integer_wide_checked_add(a.scale,b.scale);if(scale.present==0){return relation_none();}
 IntegerWideChecked offset=integer_wide_checked_add(a.offset,b.offset);if(offset.present==0){return relation_none();}
 let sourced=u32((a.sourced!=0||b.sourced!=0)&&relation_wide_nonzero(scale.value));
 return RelationAffine(1,sourced,a.sourced!=0 ? a.source : b.source,scale.value,offset.value);
}
bool relation_affine_equal(RelationAffine a,RelationAffine b) on cpu {
 if(a.sourced!=b.sourced){return false;}
 if(a.sourced!=0&&!same_relation_source(a.source,b.source)){return false;}
 return relation_wide_equal(a.scale,b.scale)&&relation_wide_equal(a.offset,b.offset);
}
InternalScalar relation_scalar_info(address scalar) on cpu {
 FactScalarView view=inspect_fact_scalar(scalar);
 return InternalScalar(view.kind,view.width,view.mask,view.bias);
}

address relation_root(RelationBoundStore store,address id) on cpu {
 address root=find_output_binding(store.roots,id);
 return root==address() ? id : root;
}

RelationRange relation_root_bounds(address limits,address root,address scalar,InternalScalar info) on cpu {
 BitRange ordered=numeric_limits(limits,root,scalar);
 return RelationRange(1,relation_number(info,ordered.lower^info.bias),relation_number(info,ordered.upper^info.bias));
}

RelationRange relation_bounds(RelationBoundStore store,address id,address scalar,InternalScalar info) on cpu {
 return relation_root_bounds(store.limits,relation_root(store,id),scalar,info);
}

RelationRange relation_operand_range(RelationBoundStore store,InternalOperand operand,address scalar,InternalScalar info) on cpu {
 if(operand.is_constant==0){return relation_bounds(store,operand.identity,scalar,info);}
 let value=relation_number(info,operand.bits);
 return RelationRange(1,value,value);
}

RelationRange relation_interval(RelationBoundStore store,RelationAffine value,address scalar) on cpu {
 if(value.sourced==0){return RelationRange(1,value.offset,value.offset);}
 let source=unsafe_address(address_bits(address_of(value.source)));
 RelationRange bounds=relation_bounds(store,source,scalar,relation_scalar_info(scalar));
 IntegerWideChecked a=integer_wide_checked_multiply(bounds.lower,value.scale);if(a.present==0){return RelationRange(0,relation_zero(),relation_zero());}
 a=integer_wide_checked_add(a.value,value.offset);if(a.present==0){return RelationRange(0,relation_zero(),relation_zero());}
 IntegerWideChecked b=integer_wide_checked_multiply(bounds.upper,value.scale);if(b.present==0){return RelationRange(0,relation_zero(),relation_zero());}
 b=integer_wide_checked_add(b.value,value.offset);if(b.present==0){return RelationRange(0,relation_zero(),relation_zero());}
 return RelationRange(1,range_min(a.value,b.value),range_max(a.value,b.value));
}

// These views borrow the existing physical Computed domain and its binary operands.
struct ComputedRelationBinary {
 u32 kind;
 u8 operation;
 u8 scalar;
 OperandKey left;
 OperandKey right;
};

address computed_relation_definition(address domain) on cpu {
 if(unsafe_position<DomainKind>(domain)!=DomainKind::Computed){return address();}
 return unsafe_address(address_bits(domain)+8u64);
}

InternalOperand borrow_relation_operand(address value) on cpu {
 if(unsafe_position<OperandKey>(value).kind==OperandKind::Constant){
  return InternalOperand(address(),unsafe_position<OperandKey>(value).first,
      address_of(unsafe_position<OperandKey>(value).scalar),1);
 }
 return InternalOperand(unsafe_address(address_bits(address_of(unsafe_position<OperandKey>(value).first))),
     0u64,address(),0);
}

RelationExpression relation_expression_view(address definition,address selection_scalar) on cpu {
 InternalOperand empty=InternalOperand(address(),0u64,address(),0);
 if(definition==address()){return RelationExpression(0,0,address(),empty,empty,address());}
 if(unsafe_position<ComputedRelationBinary>(definition).kind!=0){
  return RelationExpression(1,10,selection_scalar,empty,empty,definition);
 }
 let left=borrow_relation_operand(address_of(unsafe_position<ComputedRelationBinary>(definition).left));
 let right=borrow_relation_operand(address_of(unsafe_position<ComputedRelationBinary>(definition).right));
 return RelationExpression(1,u32(unsafe_position<ComputedRelationBinary>(definition).operation),
     address_of(unsafe_position<ComputedRelationBinary>(definition).scalar),left,right,definition);
}

RelationExpression read_relation_expression(address domain,address selection_scalar) on cpu {
 return relation_expression_view(computed_relation_definition(domain),selection_scalar);
}

struct RelationMemoEntry {
 IdentityKey subject;
 BuiltinScalar scalar;
 RelationAffine value;
};

extern "C" i32 order_relation_memo(address left,address right) on cpu {
 let order=order_identity(left,right);
 if(order!=0){return order;}
 let a=u32(unsafe_position<RelationMemoEntry>(left).scalar);
 let b=u32(unsafe_position<RelationMemoEntry>(right).scalar);
 return a<b ? i32(-1) : (a==b ? i32(0) : i32(1));
}

enum RelationOperandStep:u32 { Find=0; Right=1; Combine=2; };

struct RelationOperandFrame {
    address subject;
    FactCursor next;
    RelationAffine symbol;
    u32 operation;
    address selector;
    InternalOperand right;
    RelationAffine left;
    RelationOperandStep step;
};

FactCursor relation_definition_cursor(address facts,address id) on cpu {
    IndexDomainKey first=IndexDomainKey(array<u64,13>(0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64));
    FactKey key;
    address start=unsafe_address(address_bits(address_of(key)));
    address domain=unsafe_address(address_bits(address_of(first)));
    materialize_fact(FactView(1,FactKind::Index,id,address(),domain,address(),0u64,0u64,0,0),start);
    return fact_tree_range(facts,FactBound(start,0),FactBound(address(),0));
}

RelationExpression next_relation_definition(address facts,address id,inout FactCursor cursor,
    address scalar,address selection_scalar) on cpu {
    address position=unsafe_address(address_bits(address_of(cursor)));
    while(true){
        address entry=fact_tree_next(facts,position,0);
        if(entry==address()){break;}
        FactView fact=inspect_fact(entry);
        if(fact.kind!=FactKind::Index||order_identity(fact.first,id)!=0){break;}
        RelationExpression expression=read_relation_expression(fact.payload,selection_scalar);
        if(expression.present!=0 && fact_scalar_tag(expression.scalar)==fact_scalar_tag(scalar)
            && (expression.operation<=2||expression.operation==10)){
            return expression;
        }
    }
    return relation_expression_view(address(),selection_scalar);
}

RelationMemoEntry relation_memo_key(address id,address scalar) on cpu {
    return RelationMemoEntry(make_key_identity(capture_key_identity(id)),fact_scalar_tag(scalar),relation_none());
}

RelationAffine start_relation_operand(RelationOperandInput input,InternalOperand operand,address scalar,
    inout TraversalStack work) on cpu {
    if(operand.is_constant!=0){
        return relation_constant(relation_number(relation_scalar_info(scalar),operand.bits));
    }
    let id=operand.identity;
    RelationMemoEntry key=relation_memo_key(id,scalar);
    address key_ref=unsafe_address(address_bits(address_of(key)));
    let stride=size_of<OrderedNode>()+size_of<RelationMemoEntry>();
    OrderedPlace location=ordered_tree_seek(input.memo,stride,key_ref,c_function(order_relation_memo));
    address root=relation_root(input.bounds,id);
    RelationAffine symbol=relation_symbol(root,relation_one());
    if(location.entry!=address()){
        let value=unsafe_position<RelationMemoEntry>(location.entry).value;
        return value.present!=0 ? value : symbol;
    }
    address inserted=ordered_tree_insert_slot(input.memo,stride,location.parent,location.order);
    RelationRange limits=relation_root_bounds(input.bounds.limits,root,scalar,relation_scalar_info(scalar));
    if(relation_wide_equal(limits.lower,limits.upper)){
        key.value=relation_constant(limits.lower);
        unsafe_position<RelationMemoEntry>(inserted)=key;
        return key.value;
    }
    unsafe_position<RelationMemoEntry>(inserted)=key;
    let next=relation_definition_cursor(input.facts,id);
    InternalOperand empty=InternalOperand(address(),0u64,address(),0);
    unsafe_position<RelationOperandFrame>(traversal_append(work,size_of<RelationOperandFrame>()))=
        RelationOperandFrame(id,next,symbol,0,address(),empty,relation_none(),RelationOperandStep::Find);
    return symbol;
}

InternalOperand relation_selection_operand(address selector) on cpu {
    let payload=unsafe_address(address_bits(selector)+8u64);
    return unsafe_position<u32>(selector)==1
        ? InternalOperand(payload,0u64,address(),0) : borrow_relation_operand(payload);
}

RelationAffine apply_relation_selection(address selector,RelationAffine affine) on cpu {
    if(unsafe_position<u32>(selector)!=1){return affine;}
    let factor=unsafe_position<IntegerWide>(unsafe_address(address_bits(selector)+48u64));
    let shift=unsafe_position<IntegerWide>(unsafe_address(address_bits(selector)+64u64));
    let scale=integer_wide_checked_multiply(affine.scale,factor);
    if(scale.present==0){return relation_none();}
    let offset=integer_wide_checked_multiply(affine.offset,factor);
    if(offset.present==0){return relation_none();}
    let sum=integer_wide_checked_add(offset.value,shift);
    if(sum.present==0){return relation_none();}
    return RelationAffine(1,affine.sourced,affine.source,scale.value,sum.value);
}

RelationAffine apply_relation_operation(u32 operation,RelationAffine left,RelationAffine right) on cpu {
    if(operation==0){return relation_plus(left,right);}
    if(operation==1){return relation_plus(left,relation_scaled(right,relation_minus_one()));}
    if(left.sourced==0){return relation_scaled(right,left.offset);}
    if(right.sourced==0){return relation_scaled(left,right.offset);}
    return relation_none();
}

RelationAffine nonwrapping_relation(RelationOperandInput input,RelationAffine value,address scalar) on cpu {
    if(value.present==0){return value;}
    let range=relation_interval(input.bounds,value,scalar);
    if(range.present==0){return relation_none();}
    let bounds=relation_scalar_bounds(relation_scalar_info(scalar));
    if(range_less(range.lower,bounds.lower)||range_less(range.upper,range.lower)||range_less(bounds.upper,range.upper)){
        return relation_none();
    }
    return value;
}

RelationAffine relation_operand(RelationOperandInput input,InternalOperand operand,address scalar) on cpu {
    TraversalStack work=TraversalStack(address(),0u64,0u64);
    u8 selection_scalar=u8(u32(BuiltinScalar::U32));
    let stride=size_of<RelationOperandFrame>();
    RelationAffine value=start_relation_operand(input,operand,scalar,work);
    while(work.length!=0u64){
        address location=stack_slot(work.records,work.length-1u64,stride);
        RelationOperandFrame frame=unsafe_position<RelationOperandFrame>(location);
        if(frame.step==RelationOperandStep::Find){
            let expression=next_relation_definition(input.facts,frame.subject,frame.next,scalar,address_of(selection_scalar));
            if(expression.present!=0){
                frame.operation=expression.operation;
                let selection=expression.operation==10;
                frame.selector=selection ? unsafe_address(address_bits(expression.definition)+8u64) : address();
                frame.right=expression.right;
                let left=selection ? relation_selection_operand(frame.selector) : expression.left;
                frame.step=selection ? RelationOperandStep::Combine : RelationOperandStep::Right;
                unsafe_position<RelationOperandFrame>(location)=frame;
                value=start_relation_operand(input,left,scalar,work);
                continue;
            }
            value=frame.symbol;
        }else if(frame.step==RelationOperandStep::Right){
            frame.left=value;
            frame.step=RelationOperandStep::Combine;
            unsafe_position<RelationOperandFrame>(location)=frame;
            value=start_relation_operand(input,frame.right,scalar,work);
            continue;
        }else{
            value=frame.operation==10
                ? apply_relation_selection(frame.selector,value)
                : apply_relation_operation(frame.operation,frame.left,value);
            value=nonwrapping_relation(input,value,scalar);
            if(value.present==0||relation_affine_equal(value,frame.symbol)){
                frame.step=RelationOperandStep::Find;
                unsafe_position<RelationOperandFrame>(location)=frame;
                continue;
            }
        }
        RelationMemoEntry key=relation_memo_key(frame.subject,scalar);
        address key_ref=unsafe_address(address_bits(address_of(key)));
        let memo_stride=size_of<OrderedNode>()+size_of<RelationMemoEntry>();
        let memo=ordered_tree_seek(input.memo,memo_stride,key_ref,c_function(order_relation_memo)).entry;
        unsafe_position<RelationMemoEntry>(memo).value=value;
        traversal_pop(work,stride);
    }
    traversal_stack_drop(work);
    return value;
}

RelationAffine relation_selection(RelationOperandInput input,address selector,address scalar) on cpu {
    return apply_relation_selection(selector,relation_operand(input,relation_selection_operand(selector),scalar));
}

void clear_selector_slot(address out_selector) on cpu {
 unsafe_position<array<u64,10>>(out_selector)=array<u64,10>(0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64);
}

extern "C" u32 relation_selector(address facts,address roots,address operand,address identity,bool normalize,address out_selector) on cpu {
 OrderedTree limits=OrderedTree(address(),0u64,0u64,0u64);
 address limits_ref=unsafe_address(address_bits(address_of(limits)));
 numeric_bounds(facts,roots,limits_ref);
 OrderedTree memo=OrderedTree(address(),0u64,0u64,0u64);
 address memo_ref=unsafe_address(address_bits(address_of(memo)));
 let input=RelationOperandInput(facts,RelationBoundStore(limits_ref,roots),memo_ref);
 u8 scalar=u8(u32(BuiltinScalar::U32));
 let value=relation_operand(input,borrow_relation_operand(operand),address_of(scalar));
 u32 found=0;
 if(value.sourced==0){
  if(value.offset.high==0u64&&value.offset.low<=4294967295u64){
   clear_selector_slot(out_selector);
   unsafe_position<u32>(out_selector)=0;
   unsafe_position<OperandKey>(unsafe_address(address_bits(out_selector)+8u64))=constant_operand_key(scalar,value.offset.low);
   found=1;
  }
 }else if(!same_relation_source(value.source,make_key_identity(capture_key_identity(identity)))||
    (normalize&&(!relation_wide_equal(value.scale,relation_one())||relation_wide_nonzero(value.offset)))){
  clear_selector_slot(out_selector);
  unsafe_position<u32>(out_selector)=1;
  unsafe_position<IdentityKey>(unsafe_address(address_bits(out_selector)+8u64))=value.source;
  unsafe_position<IntegerWide>(unsafe_address(address_bits(out_selector)+48u64))=value.scale;
  unsafe_position<IntegerWide>(unsafe_address(address_bits(out_selector)+64u64))=value.offset;
  found=1;
 }
 fact_tree_clear(memo_ref);
 fact_tree_clear(limits_ref);
 return found;
}

extern "C" u32 relation_selector_prefix(address facts,address roots,address selector,address out_selector) on cpu {
 OrderedTree limits=OrderedTree(address(),0u64,0u64,0u64);
 address limits_ref=unsafe_address(address_bits(address_of(limits)));
 numeric_bounds(facts,roots,limits_ref);
 OrderedTree memo=OrderedTree(address(),0u64,0u64,0u64);
 address memo_ref=unsafe_address(address_bits(address_of(memo)));
 let input=RelationOperandInput(facts,RelationBoundStore(limits_ref,roots),memo_ref);
 u8 scalar=u8(u32(BuiltinScalar::U32));
 let value=relation_selection(input,selector,address_of(scalar));
 let limit=unsafe_position<u32>(selector)==2 ? relation_zero() : relation_minus_one();
 u32 found=0;
 if(value.present!=0&&value.sourced!=0&&relation_wide_equal(value.scale,relation_one())&&!range_less(limit,value.offset)){
  clear_selector_slot(out_selector);
  unsafe_position<u32>(out_selector)=2;
  unsafe_position<OperandKey>(unsafe_address(address_bits(out_selector)+8u64))=value_operand_key(unsafe_address(address_bits(address_of(value.source))));
  found=1;
 }
 fact_tree_clear(memo_ref);
 fact_tree_clear(limits_ref);
 return found;
}

extern "C" u32 relation_selector_equality(address facts,address roots,address left,address right) on cpu {
 OrderedTree limits=OrderedTree(address(),0u64,0u64,0u64);
 address limits_ref=unsafe_address(address_bits(address_of(limits)));
 numeric_bounds(facts,roots,limits_ref);
 OrderedTree memo=OrderedTree(address(),0u64,0u64,0u64);
 address memo_ref=unsafe_address(address_bits(address_of(memo)));
 let input=RelationOperandInput(facts,RelationBoundStore(limits_ref,roots),memo_ref);
 u8 scalar=u8(u32(BuiltinScalar::U32));
 let scalar_ref=address_of(scalar);
 let a=relation_selection(input,left,scalar_ref);
 let b=relation_selection(input,right,scalar_ref);
 u32 result=0;
 if(a.present!=0&&b.present!=0){
  let a_prefix=unsafe_position<u32>(left)==2;
  let b_prefix=unsafe_position<u32>(right)==2;
  if(!(a_prefix&&b_prefix)){
   let same_source=a.sourced==b.sourced&&(a.sourced==0||same_relation_source(a.source,b.source));
   if(same_source&&relation_wide_equal(a.scale,b.scale)){
    if(a_prefix){result=range_less(b.offset,a.offset) ? 0 : 1;}
    else if(b_prefix){result=range_less(a.offset,b.offset) ? 0 : 1;}
    else{result=relation_wide_equal(a.offset,b.offset) ? 2 : 1;}
   }else{
    let a_bounds=relation_interval(input.bounds,a,scalar_ref);
    let b_bounds=relation_interval(input.bounds,b,scalar_ref);
    if(a_bounds.present!=0&&b_bounds.present!=0){
     if(a_prefix){result=range_less(b_bounds.lower,a_bounds.upper) ? 0 : 1;}
     else if(b_prefix){result=range_less(a_bounds.lower,b_bounds.upper) ? 0 : 1;}
     else{result=range_less(a_bounds.upper,b_bounds.lower)||range_less(b_bounds.upper,a_bounds.lower) ? 1 : 0;}
    }
   }
  }
 }
 fact_tree_clear(memo_ref);
 fact_tree_clear(limits_ref);
 return result;
}

RelationAffine evaluate_relation_expression(RelationOperandInput input,RelationExpression expression,address scalar) on cpu {
    if(fact_scalar_tag(expression.scalar)!=fact_scalar_tag(scalar)){return relation_none();}
    RelationAffine value;
    if(expression.operation==10){
        let selector=unsafe_address(address_bits(expression.definition)+8u64);
        value=relation_selection(input,selector,scalar);
    }else{
        if(expression.operation>2){return relation_none();}
        let left=relation_operand(input,expression.left,scalar);
        let right=relation_operand(input,expression.right,scalar);
        value=apply_relation_operation(expression.operation,left,right);
    }
    return nonwrapping_relation(input,value,scalar);
}

RelationExpression binary_relation_expression(address domain) on cpu {
    let definition=computed_relation_definition(domain);
    return relation_expression_view(
        definition!=address()&&unsafe_position<ComputedRelationBinary>(definition).kind==0 ? definition : address(),
        address());
}

struct TileRemainder { u32 present; address result; address source; u64 period; };

TileRemainder tile_remainder_fact(address fact) on cpu {
    FactView view = read_fact_fields(fact);
    if (view.kind != FactKind::Index) {
        return TileRemainder(0, address(), address(), 0u64);
    }
    RelationExpression expr = binary_relation_expression(view.payload);
    if (expr.present == 0 || expr.operation != 4
        || fact_scalar_tag(expr.scalar) != BuiltinScalar::U32
        || expr.left.is_constant != 0 || expr.right.is_constant == 0
        || fact_scalar_tag(expr.right.scalar) != BuiltinScalar::U32
        || expr.right.bits == 0u64) {
        return TileRemainder(0, address(), address(), 0u64);
    }
    return TileRemainder(1, view.first, expr.left.identity, expr.right.bits);
}

TileNonzeroBound compute_tile_nonzero_bound(address facts, RelationBoundStore store,
    address index, u32 width, u32 maximum) on cpu {
    u64 limit = u64(min(width, maximum)) - 1u64;
    TileNonzeroBound bound = TileNonzeroBound(0, maximum);
    u8 scalar_tag = u8(u32(BuiltinScalar::U32));
    address scalar = address_of(scalar_tag);
    InternalScalar info = relation_scalar_info(scalar);
    address global_root = relation_root(store, index);
    FactCursor lanes = fact_tree_cursor(facts);
    while (true) {
        address lane_fact = fact_tree_next(facts, address_of(lanes), 0);
        if (lane_fact == address()) { return bound; }
        TileRemainder lane = tile_remainder_fact(lane_fact);
        if (lane.present == 0 || lane.period != u64(width)
            || order_identity(relation_root(store, lane.source), global_root) != i32(0)) {
            continue;
        }
        RelationRange lane_range = relation_bounds(store, lane.result, scalar, info);
        u64 lower = lane_range.lower.low;
        u64 upper = min(lane_range.upper.low, limit);
        if (lower > upper) { return TileNonzeroBound(1, 0); }
        u32 population = u32(upper - lower + 1u64);
        address lane_root = relation_root(store, lane.result);
        FactCursor residues = fact_tree_cursor(facts);
        while (true) {
            address res_fact = fact_tree_next(facts, address_of(residues), 0);
            if (res_fact == address()) { break; }
            TileRemainder residue = tile_remainder_fact(res_fact);
            if (residue.present == 0 || residue.period == 0u64
                || order_identity(relation_root(store, residue.source), lane_root) != i32(0)) {
                continue;
            }
            RelationRange res_range = relation_bounds(store, residue.result, scalar, info);
            u64 first = res_range.lower.low;
            u64 last = min(res_range.upper.low, residue.period - 1u64);
            if (first > last) { return TileNonzeroBound(1, 0); }
            u64 selected = tile_residue_prefix(upper + 1u64, residue.period, first, last)
                - tile_residue_prefix(lower, residue.period, first, last);
            population = min(population, u32(selected));
            if (population == 0) { return TileNonzeroBound(1, 0); }
        }
        bound = TileNonzeroBound(1, min(bound.value, population));
    }
}

extern "C" u32 tile_nonzero_bound(address facts, address roots,
    address index, u32 width, u32 maximum, address out_value) on cpu {
    OrderedTree limits = OrderedTree(address(), 0u64, 0u64, 0u64);
    address limits_ref = unsafe_address(address_bits(address_of(limits)));
    numeric_bounds(facts, roots, limits_ref);
    TileNonzeroBound bound = compute_tile_nonzero_bound(facts, RelationBoundStore(limits_ref, roots), index, width, maximum);
    fact_tree_clear(limits_ref);
    unsafe_position<u32>(out_value) = bound.value;
    return bound.present;
}
