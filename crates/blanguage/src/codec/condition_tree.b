module codec.condition_tree;

ConditionTag condition_tag(u32 kind) on cpu {
    if(kind==0){return ConditionTag::Name;}
    if(kind==1){return ConditionTag::Number;}
    if(kind==2){return ConditionTag::Bool;}
    if(kind==3){return ConditionTag::Member;}
    if(kind==4){return ConditionTag::Unary;}
    if(kind==5){return ConditionTag::Binary;}
    if(kind==6){return ConditionTag::StaticU32;}
    return ConditionTag::Constant;
}

extern "C" void copy_ast_condition(address source,address output,cfn<Condition,address> inspect,
    ConditionConstruction host) on cpu requires nonzero(inspect) requires nonzero(host.fields)
    requires nonzero(host.text) requires nonzero(host.constant)
{
    Condition node=inspect(source);
    ConditionTag kind=condition_tag(node.kind);
    ConditionFields fields=host.fields(output,kind);
    if(kind==ConditionTag::Bool) {
        unsafe_position<u8>(fields.literal)=u8(node.literal);
    } else if(kind==ConditionTag::StaticU32) {
        unsafe_position<u32>(fields.literal)=node.literal;
    } else if(kind==ConditionTag::Constant) {
        host.constant(fields.constant,node.constant);
    } else {
        host.text(fields.text,node.name);
        if(kind==ConditionTag::Member || kind==ConditionTag::Unary || kind==ConditionTag::Binary) {
            copy_ast_condition(node.a,fields.a,inspect,host);
        }
        if(kind==ConditionTag::Binary){copy_ast_condition(node.b,fields.b,inspect,host);}
    }
}

extern "C" bool condition_from_expression(address source,address output,cfn<Expression,address> inspect,
    ConditionConstruction host) on cpu requires nonzero(inspect) requires nonzero(host.fields)
    requires nonzero(host.text)
{
    Expression node=inspect(source);
    ConditionTag kind;
    if(node.kind==0){kind=ConditionTag::Number;}
    else if(node.kind==1){kind=ConditionTag::StaticU32;}
    else if(node.kind==2){kind=ConditionTag::Bool;}
    else if(node.kind==3){kind=ConditionTag::Name;}
    else if(node.kind==4){kind=ConditionTag::Member;}
    else if(node.kind==13){kind=ConditionTag::Unary;}
    else if(node.kind==14){kind=ConditionTag::Binary;}
    else{return false;}

    ConditionFields fields=host.fields(output,kind);
    if(kind==ConditionTag::Bool) {
        unsafe_position<u8>(fields.literal)=u8(node.literal);
    } else if(kind==ConditionTag::StaticU32) {
        unsafe_position<u32>(fields.literal)=node.literal;
    } else {
        host.text(fields.text,node.name);
        if(kind==ConditionTag::Member || kind==ConditionTag::Unary || kind==ConditionTag::Binary) {
            if(!condition_from_expression(node.a,fields.a,inspect,host)){return false;}
        }
        if(kind==ConditionTag::Binary){return condition_from_expression(node.b,fields.b,inspect,host);}
    }
    return true;
}

i32 compare_condition_text(Bytes left,Bytes right) on cpu {
    u64 length=min(left.count,right.count);
    u64 i=0u64;
    while(i<length) {
        u8 a=unsafe_position<u8>(unsafe_address(address_bits(left.data)+i));
        u8 b=unsafe_position<u8>(unsafe_address(address_bits(right.data)+i));
        if(a!=b){return a<b ? i32(-1) : i32(1);}
        i+=1u64;
    }
    if(left.count==right.count){return i32(0);}
    return left.count<right.count ? i32(-1) : i32(1);
}

extern "C" i32 compare_ast_conditions(address left,address right,cfn<Condition,address> inspect,
    cfn<i32,address,address> compare_constant) on cpu requires nonzero(inspect) requires nonzero(compare_constant)
{
    Condition a=inspect(left);
    Condition b=inspect(right);
    if(a.kind!=b.kind){return a.kind<b.kind ? i32(-1) : i32(1);}
    ConditionTag kind=condition_tag(a.kind);
    if(kind==ConditionTag::Constant){return compare_constant(a.constant,b.constant);}
    if(kind==ConditionTag::Bool || kind==ConditionTag::StaticU32) {
        if(a.literal==b.literal){return i32(0);}
        return a.literal<b.literal ? i32(-1) : i32(1);
    }
    if(kind==ConditionTag::Member) {
        i32 order=compare_ast_conditions(a.a,b.a,inspect,compare_constant);
        if(order!=0){return order;}
    }
    i32 text=compare_condition_text(a.name,b.name);
    if(text!=0){return text;}
    if(kind==ConditionTag::Unary || kind==ConditionTag::Binary) {
        i32 order=compare_ast_conditions(a.a,b.a,inspect,compare_constant);
        if(order!=0){return order;}
    }
    if(kind==ConditionTag::Binary){return compare_ast_conditions(a.b,b.b,inspect,compare_constant);}
    return i32(0);
}
