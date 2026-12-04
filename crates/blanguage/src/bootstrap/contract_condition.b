module bootstrap.contract_condition;
import bootstrap.scalar_values;
import codec.builtin_type;

address nil() on cpu {return unsafe_address(0u64);}
bool empty(address value) on cpu {return address_bits(value)==0u64;}
u64 bit_at(address bits,u64 index) on cpu {return unsafe_position<u64>(unsafe_address(address_bits(bits)+8u64*index));}
bool text_is(Bytes text,u32 first,u32 second,u64 count) on cpu {
    if(text.count!=count){return false;}
    if(u32(unsafe_position<u8>(text.data))!=first){return false;}
    return count==1u64||u32(unsafe_position<u8>(unsafe_address(address_bits(text.data)+1u64)))==second;
}
bool returned_name(Bytes text) on cpu {
    if(text.count!=8u64){return false;}
    return unsafe_position<u64>(text.data)==7234309814316459378u64;
}
bool length_name(Bytes text) on cpu {
    if(text.count!=6u64){return false;}
    return unsafe_position<u32>(text.data)==1735288172&&unsafe_position<u16>(unsafe_address(address_bits(text.data)+4u64))==26740;
}
bool logical(Bytes op) on cpu {return text_is(op,38,38,2u64)||text_is(op,124,124,2u64);}
bool comparison(Bytes op) on cpu {
    return text_is(op,61,61,2u64)||text_is(op,33,61,2u64)||text_is(op,60,0,1u64)
        ||text_is(op,62,0,1u64)||text_is(op,60,61,2u64)||text_is(op,62,61,2u64);
}
u32 literal_scalar(LiteralKind kind) on cpu {
    if(kind==LiteralKind::F32){return 0;}if(kind==LiteralKind::F64){return 6;}
    if(kind==LiteralKind::U32){return 1;}if(kind==LiteralKind::U64){return 4;}
    if(kind==LiteralKind::I32){return 2;}return 5;
}
Term failed() on cpu {return Term(nil(),nil(),nil(),0,0);}
TypeResult failed_type() on cpu {return TypeResult(nil(),0,0);}
void drop_term(Term term,Host host) on cpu
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
{
    host.drop_node(term.value);if(!empty(term.ty)){host.drop_type(term.ty);}
}
ConstantBits create_bits(u64 count,Host host) on cpu requires nonzero(host.allocate_bits) {
    return ConstantBits(host.allocate_bits(count),count);
}

void write_bit(ConstantBits storage,u64 index,u64 value) on cpu {
    unsafe_position<u64>(working_slot(storage.data,index * size_of<u64>())) = value;
}

Term constant_term(address original,address ty,ConstantBits bits,u32 literal,Host host) on cpu
    requires nonzero(host.copy_type)
    requires nonzero(host.make_constant)
{
    address value=host.make_constant(host.copy_type(ty),bits,nil());
    return Term(value,original,ty,literal,1);
}
Term scalar_term(address original,u32 scalar,u64 bits,u32 literal,Host host) on cpu
    requires nonzero(host.allocate_bits)
    requires nonzero(host.copy_type)
    requires nonzero(host.make_constant)
    requires nonzero(host.scalar_type)
{
    ConstantBits values=create_bits(1u64,host);write_bit(values,0u64,bits);
    return constant_term(original,host.scalar_type(scalar,1u64),values,literal,host);
}
Literal number_value(address context,Bytes text,bool negative,Host host) on cpu
    requires nonzero(host.fail)
{
    Literal decoded=decode(text.data,text.count,negative);
    u32 scalar=literal_scalar(decoded.kind);
    if(decoded.error!=LiteralError::None){
        host.fail(context,100+u32(decoded.error)*16+scalar,text);
    }
    return decoded;
}
TypeResult number_type(address context,Bytes text,bool negative,Host host) on cpu
    requires nonzero(host.fail)
    requires nonzero(host.scalar_type)
{
    Literal decoded=number_value(context,text,negative,host);if(decoded.error!=LiteralError::None){return failed_type();}
    u32 scalar=literal_scalar(decoded.kind);return TypeResult(host.scalar_type(scalar,1u64),scalar_storage_bits(scalar)==32 ? 1 : 0,1);
}
Term number_term(address context,address original,Bytes text,bool negative,Host host) on cpu
    requires nonzero(host.allocate_bits)
    requires nonzero(host.copy_type)
    requires nonzero(host.fail)
    requires nonzero(host.make_constant)
    requires nonzero(host.scalar_type)
{
    Literal decoded=number_value(context,text,negative,host);if(decoded.error!=LiteralError::None){return failed();}
    u32 scalar=literal_scalar(decoded.kind);
    return scalar_term(original,scalar,decoded.bits,scalar_storage_bits(scalar)==32 ? 1 : 0,host);
}
Term cast_term(Term term,u32 scalar,Host host) on cpu
    requires nonzero(host.allocate_bits)
    requires nonzero(host.constant)
    requires nonzero(host.copy_node)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_bits)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.make_constant)
    requires nonzero(host.node)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
{
    Condition source_node=host.node(term.value);if(source_node.kind!=7){return term;}
    Constant value=host.constant(source_node.constant);TypeInfo source=host.type_info(value.ty);
    ConstantBits bits=create_bits(value.count,host);bool present=true;
    u64 i=0u64;while(i<value.count){
        u64 current=bit_at(value.bits,i);
        if(source.scalar==scalar){
            u32 width=scalar_storage_bits(scalar);if(width<64){current=current&((1u64<<u64(width))-1u64);}write_bit(bits,i,current);
        }
        else {
            FoldedCast casted=cast(scalar_encoding(source.scalar),scalar_encoding(scalar),current);
            if(casted.present==0){present=false;break;}write_bit(bits,i,casted.bits);
        }
        i+=1u64;
    }
    address ty=host.scalar_type(scalar,value.count);address result=nil();
    if(present){result=host.make_constant(host.copy_type(ty),bits,source_node.constant);}
    else {host.drop_bits(bits);result=host.copy_node(term.original);}
    host.drop_node(term.value);if(!empty(term.ty)){host.drop_type(term.ty);}
    return Term(result,term.original,ty,term.literal,1);
}
u64 unary_bits(u32 operation,u32 width,u64 bits) on cpu {
    if(operation==0){return bits;}
    UnaryOperation op=UnaryOperation::Negate;
    if(operation==1){op=UnaryOperation::FloatNegate;}
    if(operation==4){op=UnaryOperation::LogicalNot;}
    if(operation==5){op=UnaryOperation::BitNot;}
    return unary(op,width,bits);
}
BinaryOperation binary_operation(u32 op) on cpu {
    if(op==1||op==5){return BinaryOperation::Add;}
    if(op==2||op==6){return BinaryOperation::Subtract;}
    if(op==3||op==7){return BinaryOperation::Multiply;}
    if(op==4){return BinaryOperation::Divide;}
    if(op==8){return BinaryOperation::Equal;}if(op==9){return BinaryOperation::NotEqual;}
    if(op==10){return BinaryOperation::Less;}if(op==11){return BinaryOperation::Greater;}
    if(op==12){return BinaryOperation::LessEqual;}if(op==13){return BinaryOperation::GreaterEqual;}
    if(op==14){return BinaryOperation::And;}if(op==15){return BinaryOperation::Or;}
    if(op==16){return BinaryOperation::Xor;}if(op==17){return BinaryOperation::ShiftLeft;}
    if(op==18){return BinaryOperation::ShiftRight;}return BinaryOperation::ShiftRightSigned;
}
Result bind_member(address context,address base,Bytes field,Host host) on cpu
    requires nonzero(host.allocate_bits)
    requires nonzero(host.constant)
    requires nonzero(host.drop_indices)
    requires nonzero(host.drop_node)
    requires nonzero(host.fail)
    requires nonzero(host.make_constant)
    requires nonzero(host.make_member)
    requires nonzero(host.member)
    requires nonzero(host.node)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
    requires nonzero(host.variant)
{
        Condition bound=host.node(base);if(bound.kind!=7){return Result(host.make_member(base,field),1);}
        Constant constant=host.constant(bound.constant);TypeInfo info=host.type_info(constant.ty);
        address ty=nil();ConstantBits bits=ConstantBits(nil(),0u64);
        if(info.is_variant!=0){
            Variant variant=host.variant(constant.ty,field);
            if(variant.found==0){host.drop_node(base);host.fail(context,3,field);return Result(nil(),0);}
            ty=host.scalar_type(3,1u64);bits=create_bits(1u64,host);
            write_bit(bits,0u64,bit_at(constant.bits,0u64)==u64(variant.discriminant) ? 1u64 : 0u64);
        }
        else if(info.is_array!=0&&length_name(field)){
            ty=host.scalar_type(1,1u64);bits=create_bits(1u64,host);write_bit(bits,0u64,info.length);
        }
        else {
            Member member=host.member(context,constant.ty,field);
            if(member.ok==0){host.drop_node(base);return Result(nil(),0);}
            ty=member.ty;bits=create_bits(member.count,host);
            u64 i=0u64;while(i<member.count){write_bit(bits,i,bit_at(constant.bits,bit_at(member.indices,i)));i+=1u64;}
            host.drop_indices(member.owner);
        }
        address selected=host.make_constant(ty,bits,bound.constant);host.drop_node(base);return Result(selected,1);
}
Term unary_identity(address context,address value,Condition node,Term operand_input,Host host) on cpu
    requires nonzero(host.allocate_bits)
    requires nonzero(host.constant)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.make_constant)
    requires nonzero(host.make_unary)
    requires nonzero(host.node)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
    requires nonzero(host.unary_type)
{
    Term operand=operand_input;
        if(operand.literal!=0){
          Condition folded=host.node(operand.value);if(folded.kind==7){
            address typed=operand.ty;
            UnaryRule rule=host.unary_type(context,node.name,typed);
            if(rule.ok==0){drop_term(operand,host);return failed();}
            Constant constant=host.constant(folded.constant);TypeInfo info=host.type_info(typed);ConstantBits bits=create_bits(constant.count,host);
            u64 i=0u64;while(i<constant.count){write_bit(bits,i,unary_bits(rule.operation,info.width,bit_at(constant.bits,i)));i+=1u64;}
            operand.ty=nil();drop_term(operand,host);return constant_term(value,typed,bits,1,host);
          }
        }
        if(!empty(operand.ty)){host.drop_type(operand.ty);}
        address ty=nil();if(text_is(node.name,33,0,1u64)){ty=host.scalar_type(3,1u64);}
        return Term(host.make_unary(node.name,operand.value),value,ty,0,1);
}
Term binary_identity(address context,address value,Condition node,Term left_input,Term right_input,address a,address b,Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.allocate_bits)
    requires nonzero(host.broadcast_bit)
    requires nonzero(host.constant)
    requires nonzero(host.copy_node)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_bits)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.make_binary)
    requires nonzero(host.make_constant)
    requires nonzero(host.node)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
{
    Term left=left_input;Term right=right_input;
    address ty=nil();u32 literal=0;
    bool typed=!logical(node.name)&&(left.literal!=0||right.literal!=0);
    if(!typed&&(comparison(node.name)||logical(node.name))){ty=host.scalar_type(3,1u64);}
    if(typed){
        BinaryRule rule=host.binary_type(context,node.name,a,left.literal,b,right.literal);
        if(rule.ok==0){drop_term(left,host);drop_term(right,host);return failed();}
        ty=rule.ty;
        if(rule.kind==0){
            literal=left.literal!=0&&right.literal!=0&&rule.scalar!=0&&rule.scalar!=6&&rule.comparison==0 ? 1 : 0;
            if(rule.cast_left!=0){left=cast_term(left,rule.scalar,host);}
            if(rule.cast_right!=0){right=cast_term(right,rule.scalar,host);}
            if(literal!=0){
              Condition a_value=host.node(left.value);Condition b_value=host.node(right.value);
              if(a_value.kind==7&&b_value.kind==7){
                TypeInfo info=host.type_info(ty);
                ConstantBits bits=create_bits(info.components,host);
                u64 i=0u64;while(i<info.components){
                    u64 x=host.broadcast_bit(a_value.constant,i);u64 y=host.broadcast_bit(b_value.constant,i);u64 folded=0u64;
                    ScalarEncoding scalar=scalar_encoding(rule.scalar);
                    if(rule.operation!=0){
                        folded=binary(binary_operation(rule.operation),scalar.width,scalar.kind==ScalarKind::Signed ? 1 : 0,x,y);
                    }
                    else {
                        FoldedCast division=divide_integer(scalar.width,scalar.kind==ScalarKind::Signed,x,y,
                            text_is(node.name,37,0,1u64) ? 1 : 0);
                        if(division.present==0){host.fail(context,4,node.name);host.drop_bits(bits);host.drop_type(ty);drop_term(left,host);drop_term(right,host);return failed();}
                        folded=division.bits;
                    }
                    write_bit(bits,i,folded);i+=1u64;
                }
                drop_term(left,host);drop_term(right,host);return constant_term(value,ty,bits,1,host);
              }
            }
        }
        else if(rule.kind==5&&rule.cast_right!=0){right=cast_term(right,0,host);}
        else if(rule.kind==6&&rule.cast_left!=0){left=cast_term(left,0,host);}
    }
    if(!empty(left.ty)){host.drop_type(left.ty);}if(!empty(right.ty)){host.drop_type(right.ty);}
    return Term(host.make_binary(node.name,left.value,right.value),value,ty,literal,1);
}
TypeResult binary_condition(address context,Condition node,TypeResult a,TypeResult b,Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.drop_type)
    requires nonzero(host.same_type)
    requires nonzero(host.scalar_type)
{
    if(logical(node.name)){
        address boolean=host.scalar_type(3,1u64);u32 ok=host.same_type(context,boolean,a.ty);
        if(ok!=0){ok=host.same_type(context,boolean,b.ty);}
        if(ok==0){host.drop_type(boolean);return failed_type();}return TypeResult(boolean,0,1);
    }
    BinaryRule rule=host.binary_type(context,node.name,a.ty,a.literal,b.ty,b.literal);
    if(rule.ok==0){return failed_type();}
    u32 literal=rule.kind==0&&rule.comparison==0&&a.literal!=0&&b.literal!=0&&rule.scalar!=0&&rule.scalar!=6 ? 1 : 0;
    return TypeResult(rule.ty,literal,1);
}

extern "C" BindingCursor bind_start(address value,u32 is_public) on cpu {
    return BindingCursor(value,nil(),Bytes(nil(),0u64),0,is_public);
}
QueryCursor query_start(address value) on cpu {return QueryCursor(value,nil(),0,0);}
extern "C" QueryCursor identity_start(address value) on cpu {return query_start(value);}
extern "C" QueryCursor type_start(address value) on cpu {return query_start(value);}
BindingNeed give_binding(address state,BindingCursor cursor,BindingNeed need) on cpu {
    unsafe_position<BindingCursor>(state)=cursor;return need;
}
IdentityNeed give_identity(address state,QueryCursor cursor,IdentityNeed need) on cpu {
    unsafe_position<QueryCursor>(state)=cursor;return need;
}
TypeNeed give_type(address state,QueryCursor cursor,TypeNeed need) on cpu {
    unsafe_position<QueryCursor>(state)=cursor;return need;
}
address working_slot(address slots,u64 offset) on cpu {
    return unsafe_address(address_bits(slots)+offset);
}

extern "C" address take_bound(address slots,u32 index) on cpu {
    let slot = working_slot(slots,u64(index)*size_of<address>());
    let value = unsafe_position<address>(slot);
    unsafe_position<address>(slot) = nil();
    return value;
}

extern "C" void put_bound(address slots,u32 index,address value,cfn<void,address> drop_node) on cpu
    requires nonzero(drop_node) {
    let slot = working_slot(slots,u64(index)*size_of<address>());
    let previous = unsafe_position<address>(slot);
    if (!empty(previous)) { drop_node(previous); }
    unsafe_position<address>(slot) = value;
}

extern "C" void drop_bound_slots(address slots,cfn<void,address> drop_node) on cpu requires nonzero(drop_node) {
    put_bound(slots,0,nil(),drop_node);
    put_bound(slots,1,nil(),drop_node);
}

address term_slot(address slots,u32 index) on cpu { return working_slot(slots,u64(index)*size_of<Term>()); }

address type_slot(address slots,u32 index) on cpu {
    return working_slot(slots,2u64*size_of<Term>()+u64(index)*size_of<TypeSlot>());
}

Term read_term(address slots,u32 index) on cpu { return unsafe_position<Term>(term_slot(slots,index)); }

TypeResult read_type(address slots,u32 index) on cpu {
    return unsafe_position<TypeSlot>(type_slot(slots,index)).value;
}

address term_type(address slots,u32 index) on cpu {
    let ty = read_term(slots,index).ty;
    return empty(ty) ? read_type(slots,index).ty : ty;
}

extern "C" Term take_term(address slots,u32 index) on cpu {
    let slot = term_slot(slots,index);
    let value = unsafe_position<Term>(slot);
    unsafe_position<Term>(slot) = failed();
    return value;
}

extern "C" TypeSlot take_type(address slots,u32 index) on cpu {
    let slot = type_slot(slots,index);
    let value = unsafe_position<TypeSlot>(slot);
    unsafe_position<TypeSlot>(slot) = TypeSlot(failed_type(),0);
    return value;
}

extern "C" void put_term(address slots,u32 index,Term value,SlotDrops drops) on cpu
    requires nonzero(drops.node) requires nonzero(drops.ty) {
    let previous = take_term(slots,index);
    if (!empty(previous.value)) { drops.node(previous.value); }
    if (!empty(previous.ty)) { drops.ty(previous.ty); }
    unsafe_position<Term>(term_slot(slots,index)) = value;
}

extern "C" void put_type(address slots,u32 index,TypeSlot value,cfn<void,address> drop_type) on cpu
    requires nonzero(drop_type) {
    let previous = take_type(slots,index);
    if (previous.owned != 0) { drop_type(previous.value.ty); }
    unsafe_position<TypeSlot>(type_slot(slots,index)) = value;
}

extern "C" void drop_query_slots(address slots,SlotDrops drops) on cpu
    requires nonzero(drops.node) requires nonzero(drops.ty) {
    put_term(slots,0,failed(),drops);
    put_term(slots,1,failed(),drops);
    put_type(slots,0,TypeSlot(failed_type(),0),drops.ty);
    put_type(slots,1,TypeSlot(failed_type(),0),drops.ty);
}

extern "C" BindingNeed bind_step(address state,address slots,address context,Host host) on cpu
    requires nonzero(host.allocate_bits)
    requires nonzero(host.constant)
    requires nonzero(host.copy_node)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_indices)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.lookup)
    requires nonzero(host.make_binary)
    requires nonzero(host.make_constant)
    requires nonzero(host.make_member)
    requires nonzero(host.make_unary)
    requires nonzero(host.member)
    requires nonzero(host.node)
    requires nonzero(host.parameter)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
    requires nonzero(host.variant)
{
    BindingCursor cursor=unsafe_position<BindingCursor>(state);
    Condition node=host.node(cursor.source);
    if(cursor.stage==0){
        if(node.kind==0&&!returned_name(node.name)&&host.parameter(context,node.name)==0){
            Lookup found=host.lookup(context,node.name);
            if(found.found==0||found.constant==0){host.fail(context,1,node.name);return give_binding(state,cursor,BindingNeed::Done);}
            if(cursor.is_public!=0&&found.is_public==0){host.fail(context,2,node.name);return give_binding(state,cursor,BindingNeed::Done);}
            cursor.constant_name=found.key;cursor.stage=3;
            return give_binding(state,cursor,BindingNeed::Constant);
        }
        if(node.kind==6){
            Term term=scalar_term(cursor.source,1,u64(node.literal),0,host);
            host.drop_type(term.ty);put_bound(slots,0,term.value,host.drop_node);
            return give_binding(state,cursor,BindingNeed::Done);
        }
        if(node.kind==3||node.kind==4||node.kind==5){
            cursor.request=node.a;cursor.stage=1;
            return give_binding(state,cursor,BindingNeed::Child);
        }
        put_bound(slots,0,host.copy_node(cursor.source),host.drop_node);
        return give_binding(state,cursor,BindingNeed::Done);
    }
    if(cursor.stage==1){
        if(node.kind==3){
            Result result=bind_member(context,take_bound(slots,0),node.name,host);
            if(result.ok!=0){put_bound(slots,0,result.value,host.drop_node);}
            return give_binding(state,cursor,BindingNeed::Done);
        }
        if(node.kind==4){
            put_bound(slots,0,host.make_unary(node.name,take_bound(slots,0)),host.drop_node);
            return give_binding(state,cursor,BindingNeed::Done);
        }
        put_bound(slots,1,take_bound(slots,0),host.drop_node);
        cursor.request=node.b;cursor.stage=2;
        return give_binding(state,cursor,BindingNeed::Child);
    }
    if(cursor.stage==2){
        put_bound(slots,0,host.make_binary(node.name,take_bound(slots,1),take_bound(slots,0)),host.drop_node);
    }
    return give_binding(state,cursor,BindingNeed::Done);
}
void put_identity(address slots,Term value,Host host) on cpu
    requires nonzero(host.drop_node) requires nonzero(host.drop_type)
{
    if(value.ok!=0){put_term(slots,0,value,SlotDrops(host.drop_node,host.drop_type));}
}
extern "C" IdentityNeed identity_step(address state,address slots,address context,Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.allocate_bits)
    requires nonzero(host.broadcast_bit)
    requires nonzero(host.constant)
    requires nonzero(host.copy_node)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_bits)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.make_binary)
    requires nonzero(host.make_constant)
    requires nonzero(host.make_unary)
    requires nonzero(host.node)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
    requires nonzero(host.unary_type)
{
    QueryCursor cursor=unsafe_position<QueryCursor>(state);
    Condition node=host.node(cursor.source);
    if(cursor.stage==0){
        if(node.kind==1){put_identity(slots,number_term(context,cursor.source,node.name,false,host),host);return give_identity(state,cursor,IdentityNeed::Done);}
        if(node.kind==2||node.kind==6){
            put_identity(slots,scalar_term(cursor.source,node.kind==2 ? 3 : 1,u64(node.literal),0,host),host);
            return give_identity(state,cursor,IdentityNeed::Done);
        }
        if(node.kind==7){
            put_identity(slots,Term(host.copy_node(cursor.source),cursor.source,host.copy_type(host.constant(node.constant).ty),0,1),host);
            return give_identity(state,cursor,IdentityNeed::Done);
        }
        if(node.kind==0||node.kind==3){
            put_identity(slots,Term(host.copy_node(cursor.source),cursor.source,nil(),0,1),host);
            return give_identity(state,cursor,IdentityNeed::Done);
        }
        if(node.kind==4){
            Condition operand=host.node(node.a);
            if(text_is(node.name,45,0,1u64)&&operand.kind==1){
                put_identity(slots,number_term(context,cursor.source,operand.name,true,host),host);
                return give_identity(state,cursor,IdentityNeed::Done);
            }
        }
        cursor.request=node.a;cursor.slot=0;cursor.stage=node.kind==4 ? 1 : 2;
        return give_identity(state,cursor,IdentityNeed::Child);
    }
    if(cursor.stage==1){
        put_identity(slots,unary_identity(context,cursor.source,node,take_term(slots,0),host),host);
        return give_identity(state,cursor,IdentityNeed::Done);
    }
    if(cursor.stage==2){
        cursor.request=node.b;cursor.slot=1;cursor.stage=3;
        return give_identity(state,cursor,IdentityNeed::Child);
    }
    if(cursor.stage==3){
        Term left=read_term(slots,0);Term right=read_term(slots,1);
        if(logical(node.name)||(left.literal==0&&right.literal==0)){
            put_identity(slots,binary_identity(context,cursor.source,node,take_term(slots,0),take_term(slots,1),nil(),nil(),host),host);
            return give_identity(state,cursor,IdentityNeed::Done);
        }
        cursor.stage=4;
        if(empty(left.ty)){
            cursor.request=left.value;cursor.slot=0;
            return give_identity(state,cursor,IdentityNeed::Type);
        }
    }
    if(cursor.stage==4){
        cursor.stage=5;Term right=read_term(slots,1);
        if(empty(right.ty)){
            cursor.request=right.value;cursor.slot=1;
            return give_identity(state,cursor,IdentityNeed::Type);
        }
    }
    address a=term_type(slots,0);address b=term_type(slots,1);
    put_identity(slots,binary_identity(context,cursor.source,node,take_term(slots,0),take_term(slots,1),a,b,host),host);
    return give_identity(state,cursor,IdentityNeed::Done);
}
void put_condition(address slots,TypeResult value,Host host) on cpu requires nonzero(host.drop_type)
{
    if(value.ok!=0){put_type(slots,0,TypeSlot(value,1),host.drop_type);}
}
extern "C" TypeNeed type_step(address state,address slots,address context,Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.constant)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.node)
    requires nonzero(host.same_type)
    requires nonzero(host.scalar_type)
    requires nonzero(host.unary_type)
{
    QueryCursor cursor=unsafe_position<QueryCursor>(state);
    Condition node=host.node(cursor.source);
    if(cursor.stage==0){
        if(node.kind==0||node.kind==3){
            cursor.request=cursor.source;cursor.slot=0;cursor.stage=1;
            return give_type(state,cursor,TypeNeed::Path);
        }
        if(node.kind==1){put_condition(slots,number_type(context,node.name,false,host),host);return give_type(state,cursor,TypeNeed::Done);}
        if(node.kind==2||node.kind==6){
            put_condition(slots,TypeResult(host.scalar_type(node.kind==2 ? 3 : 1,1u64),0,1),host);
            return give_type(state,cursor,TypeNeed::Done);
        }
        if(node.kind==7){
            put_condition(slots,TypeResult(host.copy_type(host.constant(node.constant).ty),0,1),host);
            return give_type(state,cursor,TypeNeed::Done);
        }
        if(node.kind==4){
            Condition operand=host.node(node.a);
            if(text_is(node.name,45,0,1u64)&&operand.kind==1){
                put_condition(slots,number_type(context,operand.name,true,host),host);
                return give_type(state,cursor,TypeNeed::Done);
            }
        }
        cursor.request=node.a;cursor.slot=0;cursor.stage=node.kind==4 ? 2 : 3;
        return give_type(state,cursor,TypeNeed::Child);
    }
    if(cursor.stage==2){
        UnaryRule rule=host.unary_type(context,node.name,read_type(slots,0).ty);
        return give_type(state,cursor,TypeNeed::Done);
    }
    if(cursor.stage==3){
        cursor.request=node.b;cursor.slot=1;cursor.stage=4;
        return give_type(state,cursor,TypeNeed::Child);
    }
    if(cursor.stage==4){
        TypeResult result=binary_condition(context,node,read_type(slots,0),read_type(slots,1),host);
        if(result.ok!=0){put_condition(slots,result,host);put_type(slots,1,TypeSlot(failed_type(),0),host.drop_type);}
    }
    return give_type(state,cursor,TypeNeed::Done);
}

extern "C" void input_names(address condition,address context,cfn<Condition,address> inspect,
    cfn<void,address,Bytes> emit) on cpu requires nonzero(inspect) requires nonzero(emit) {
    address current=condition;
    while (true) {
        Condition value=inspect(current);
        if (value.kind==0) {
            if (!returned_name(value.name)) { emit(context,value.name); }
            return;
        }
        if (value.kind==3 || value.kind==4) {
            current=value.a;
        } else if (value.kind==5) {
            input_names(value.a,context,inspect,emit);
            current=value.b;
        } else {
            return;
        }
    }
}

extern "C" PathStart path_start(address value,cfn<Condition,address> inspect) on cpu requires nonzero(inspect) {
    address current=value;
    Condition child=inspect(current);
    address length=nil();
    while(child.kind==3) {
        Condition base=inspect(child.a);
        if(base.kind==0 && length_name(child.name)){length=current;}
        current=child.a;
        child=base;
    }
    if(child.kind!=0){return PathStart(Bytes(nil(),0u64),nil(),nil(),0);}
    return PathStart(child.name,current,length,returned_name(child.name)?2:1);
}

extern "C" PathValueRoot path_value_root(PathStart path,address returned,u32 is_public,address context,PathValueHost host) on cpu
    requires nonzero(host.input) requires nonzero(host.parameter) requires nonzero(host.lookup)
{
    Bytes no_key=Bytes(nil(),0u64);
    if(!empty(path.length)) {
        address length=host.input(context,path.name,1);
        if(!empty(length)){return PathValueRoot(length,no_key,PathValueKind::CapturedLength);}
    }
    if(path.kind==2) {
        if(!empty(returned)){return PathValueRoot(returned,no_key,PathValueKind::Snapshot);}
        return PathValueRoot(nil(),no_key,PathValueKind::MissingInput);
    }
    address snapshot=host.input(context,path.name,0);
    if(!empty(snapshot)){return PathValueRoot(snapshot,no_key,PathValueKind::Snapshot);}
    if(host.parameter(context,path.name)!=0){return PathValueRoot(nil(),no_key,PathValueKind::MissingInput);}
    Lookup found=host.lookup(context,path.name);
    if(found.found==0||found.constant==0){return PathValueRoot(nil(),no_key,PathValueKind::UnknownName);}
    if(is_public!=0&&found.is_public==0){return PathValueRoot(nil(),no_key,PathValueKind::PrivateConstant);}
    return PathValueRoot(nil(),found.key,PathValueKind::Constant);
}

u32 visit_path(address value,address stop,PathMode mode,address context,cfn<Condition,address> inspect,
    cfn<u32,address> layout,cfn<u32,address,PathField,Bytes> field,bool terminal) on cpu
    requires nonzero(inspect) requires nonzero(layout) requires nonzero(field)
{
    if(address_bits(value)==address_bits(stop)){return 1;}
    Condition member=inspect(value);
    if(visit_path(member.a,stop,mode,context,inspect,layout,field,false)==0){return 0;}
    PathField action=PathField::Member;
    if(mode!=PathMode::Declaration) {
        u32 facts=layout(context);
        bool array=(facts&1)!=0;
        bool dataset=(facts&2)!=0;
        bool variant=(facts&4)!=0;
        if(mode==PathMode::Type) {
            if((array||dataset)&&length_name(member.name)){action=PathField::Length;}
            else if(variant){action=PathField::Variant;}
        } else {
            if(terminal&&variant){action=PathField::Variant;}
            else if(dataset&&length_name(member.name)){action=PathField::Length;}
        }
    }
    return field(context,action,member.name);
}

extern "C" u32 path_fields(address value,address stop,PathMode mode,address context,cfn<Condition,address> inspect,
    cfn<u32,address> layout,cfn<u32,address,PathField,Bytes> field) on cpu
    requires nonzero(inspect) requires nonzero(layout) requires nonzero(field)
{
    return visit_path(value,stop,mode,context,inspect,layout,field,true);
}

extern "C" u32 output_root(Bytes value,Bytes name) on cpu {
    if(value.count<name.count){return 0;}
    u64 i=0u64;
    while(i<name.count){
        u64 a=address_bits(value.data)+i;
        u64 b=address_bits(name.data)+i;
        if(unsafe_position<u8>(unsafe_address(a))!=unsafe_position<u8>(unsafe_address(b))){return 0;}
        i+=1u64;
    }
    return u32(i==value.count || u32(unsafe_position<u8>(unsafe_address(address_bits(value.data)+i)))==46);
}

void lower_push(address stack,address value,LowerHost host) on cpu requires nonzero(host.reserve) {
    let frames = unsafe_position<LowerStack>(stack);
    if (frames.count == frames.capacity) {
        u64 capacity = frames.capacity == 0u64 ? 1u64 : frames.capacity * 2u64;
        unsafe_position<LowerStack>(stack).frames = host.reserve(host.storage,capacity);
        unsafe_position<LowerStack>(stack).capacity = capacity;
    }
    let slot = working_slot(unsafe_position<LowerStack>(stack).frames,frames.count * host.stride);
    unsafe_position<LowerFrame>(slot) = LowerFrame(value,LowerPhase::Enter);
    unsafe_position<LowerStack>(stack).count = frames.count + 1u64;
}

extern "C" void lower_drop(address stack,u64 stride,cfn<void,address> drop_left) on cpu
    requires nonzero(drop_left)
{
    let frames = unsafe_position<LowerStack>(stack);
    u64 index=0u64;
    while (index < frames.count) {
        let slot = working_slot(frames.frames,index * stride);
        if (unsafe_position<LowerFrame>(slot).phase == LowerPhase::Right) { drop_left(slot); }
        index+=1u64;
    }
    unsafe_position<LowerStack>(stack).count = 0u64;
}

extern "C" LowerRequest lower_advance(address stack,address context,address root,u32 value,LowerHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.reserve) requires nonzero(host.drop_left)
    requires nonzero(host.emit)
{
    LowerRequest end=LowerRequest(LowerNeed::End,nil(),Bytes(nil(),0u64));
    u32 result=value;
    if (unsafe_position<LowerStack>(stack).count == 0u64) { lower_push(stack,root,host); }
    while(true) {
        let frames = unsafe_position<LowerStack>(stack);
        let slot = working_slot(frames.frames,(frames.count - 1u64) * host.stride);
        LowerFrame frame=unsafe_position<LowerFrame>(slot);
        Condition node=host.inspect(frame.value);
        if(frame.phase==LowerPhase::Enter) {
            if(node.kind==0 || node.kind==3) {
                unsafe_position<LowerFrame>(slot).phase=LowerPhase::Resume;
                return LowerRequest(LowerNeed::Path,frame.value,Bytes(nil(),0u64));
            }
            if(node.kind==4) {
                Condition child=host.inspect(node.a);
                if(text_is(node.name,45,0,1u64) && child.kind==1) {
                    result=host.emit(context,slot,LowerOperation::Negative,child);
                } else {
                    unsafe_position<LowerFrame>(slot).phase=LowerPhase::Unary;
                    lower_push(stack,node.a,host);
                    continue;
                }
            } else if(node.kind==5){
                unsafe_position<LowerFrame>(slot).phase=LowerPhase::Left;
                lower_push(stack,node.a,host);
                continue;
            } else if(node.kind==1){result=host.emit(context,slot,LowerOperation::Number,node);}
            else if(node.kind==2){result=host.emit(context,slot,LowerOperation::Boolean,node);}
            else if(node.kind==6){result=host.emit(context,slot,LowerOperation::U32,node);}
            else {result=host.emit(context,slot,LowerOperation::Constant,node);}
        } else if(frame.phase==LowerPhase::Unary && result==2) {
            result=host.emit(context,slot,LowerOperation::Unary,node);
        } else if(frame.phase==LowerPhase::Left && result==2) {
            if(logical(node.name)) {
                unsafe_position<LowerFrame>(slot).phase=LowerPhase::Resume;
                return LowerRequest(LowerNeed::Logical,node.b,node.name);
            }
            host.emit(context,slot,LowerOperation::SaveLeft,node);
            unsafe_position<LowerFrame>(slot).phase=LowerPhase::Right;
            lower_push(stack,node.b,host);
            continue;
        } else if(frame.phase==LowerPhase::Right) {
            unsafe_position<LowerFrame>(slot).phase=LowerPhase::Resume;
            if(result==2){result=host.emit(context,slot,LowerOperation::Binary,node);}
            else{host.drop_left(slot);}
        }

        if(result==0){return end;}
        if(result==2){host.emit(context,slot,LowerOperation::Bound,node);}
        unsafe_position<LowerStack>(stack).count=frames.count-1u64;
        if(frames.count==1u64){return end;}
    }
}

extern "C" u32 select_guard_clauses(Bytes root,usize width,address context,GuardSelection host) on cpu
    requires nonzero(host.next) requires nonzero(host.whole)
    requires nonzero(host.member) requires nonzero(host.finish) {
    while(true) {
        let clause=host.next(context);
        if(clause.present==0) { return 1; }
        let target=clause.target;
        if(output_root(target,root)==0) { continue; }
        if(target.count==root.count) {
            let selected=host.whole(context);
            usize component=0u64;
            while(component<width) {
                unsafe_position<usize>(unsafe_address(address_bits(selected)+component*size_of<usize>()))=component;
                component+=1u64;
            }
        } else {
            usize delimiter=root.count;
            while(delimiter<target.count) {
                let begin=delimiter+1u64;
                usize end=begin;
                while(end<target.count) {
                    if(unsafe_position<u8>(unsafe_address(address_bits(target.data)+end))==46) { break; }
                    end+=1u64;
                }
                let field=Bytes(unsafe_address(address_bits(target.data)+begin),end-begin);
                let projection=host.member(context,field);
                if(projection.ok==0) { return 0; }
                if(projection.previous!=address()) {
                    usize part=0u64;
                    while(part<projection.count) {
                        let slot=unsafe_address(address_bits(projection.selected)+part*size_of<usize>());
                        let index=unsafe_position<usize>(slot);
                        unsafe_position<usize>(slot)=unsafe_position<usize>(
                            unsafe_address(address_bits(projection.previous)+index*size_of<usize>()));
                        part+=1u64;
                    }
                }
                delimiter=end;
            }
        }
        host.finish(context);
    }
}
