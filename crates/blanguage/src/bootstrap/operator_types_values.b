module bootstrap.operator_types_values;
import bootstrap.scalar_values;
import codec.builtin_type;
import codec.type_layout;

bool source_spelling<const N:u32>(address bytes, usize length, read array<u8,N> expected) on cpu {
    if (length != usize(N)) { return false; }
    for (index in 0..N) {
        if (unsafe_position<u8>(unsafe_address(address_bits(bytes) + u64(index))) != expected[index]) {
            return false;
        }
    }
    return true;
}
ConstructArg construct_arg(address args,usize index) on cpu {
    return unsafe_position<ConstructArg>(unsafe_address(address_bits(args)+u64(index)*size_of<ConstructArg>()));
}
MathArg math_arg(address args,usize index) on cpu {
    return unsafe_position<MathArg>(unsafe_address(address_bits(args)+u64(index)*size_of<MathArg>()));
}
enum ConstructKind:u32 { Zero=0; Identity=1; Enumeration=2; Numeric=3; Diagonal=4; Matrix=5; };
struct ConstructPlan { ConstructStatus status; ConstructKind kind; u32 scalar; u32 splat; usize width; usize rows; usize columns; };
bool construct_has_flag(address args,usize count,u32 flag) on cpu {
    usize index=0u64;
    while (index<count) {
        if (has(construct_arg(args,index).operand,flag)) { return true; }
        index+=1u64;
    }
    return false;
}
ConstructPlan construct_identity(ConstructPlan input,address args,usize count,ConstructStatus failure) on cpu {
    ConstructPlan plan=input;
    if (count==0u64) { plan.kind=ConstructKind::Zero;return plan; }
    if (count==1u64 && construct_arg(args,0u64).same!=0) { plan.kind=ConstructKind::Identity;return plan; }
    plan.status=failure;return plan;
}
ConstructPlan construct_matrix(ConstructPlan input,address args,usize count) on cpu {
    ConstructPlan plan=input;
    if (count==1u64 && construct_arg(args,0u64).same!=0) { plan.kind=ConstructKind::Identity;return plan; }
    usize index=0u64;
    while (index<count) {
        Operand op=construct_arg(args,index).operand;
        if (has(op,64) || has(op,512) || has(op,32)) {
            plan.status=ConstructStatus::MatrixInput;return plan;
        }
        index+=1u64;
    }
    plan.scalar=0;
    if (count==1u64 && construct_arg(args,0u64).width==1u64) {
        plan.kind=ConstructKind::Diagonal;return plan;
    }
    usize width=0u64;index=0u64;
    while (index<count) { width+=construct_arg(args,index).width;index+=1u64; }
    if (width!=plan.rows*plan.columns) { plan.status=ConstructStatus::MatrixComponents;return plan; }
    plan.kind=ConstructKind::Matrix;return plan;
}
ConstructPlan construct_plan(Operand target,address args,usize count) on cpu {
    ConstructPlan plan=ConstructPlan(ConstructStatus::Valid,ConstructKind::Numeric,target.scalar,0,
        usize(target.components),usize(target.rows),usize(target.columns));
    if (has(target,1)) { return construct_identity(plan,args,count,ConstructStatus::CFunctionTarget); }
    if (construct_has_flag(args,count,1)) { plan.status=ConstructStatus::CFunctionInput;return plan; }
    if (has(target,2)) { return construct_identity(plan,args,count,ConstructStatus::AddressTarget); }
    if (construct_has_flag(args,count,2)) { plan.status=ConstructStatus::AddressInput;return plan; }
    if (has(target,4)) { return construct_identity(plan,args,count,ConstructStatus::HandleTarget); }
    if (construct_has_flag(args,count,4)) { plan.status=ConstructStatus::HandleInput;return plan; }
    if (construct_has_flag(args,count,8)) { plan.status=ConstructStatus::Variants;return plan; }
    if (construct_has_flag(args,count,16)) {
        if (count!=1u64 || construct_arg(args,0u64).scalar_identity==0) { plan.status=ConstructStatus::Enumeration;return plan; }
        plan.kind=ConstructKind::Enumeration;return plan;
    }
    if (has(target,128)) { return construct_matrix(plan,args,count); }
    if (construct_has_flag(args,count,32)) { plan.status=ConstructStatus::Array;return plan; }
    if (construct_has_flag(args,count,128)) { plan.status=ConstructStatus::Matrix;return plan; }
    if (construct_has_flag(args,count,512)) { plan.status=ConstructStatus::Views;return plan; }
    if (count==1u64 && construct_arg(args,0u64).same!=0) { plan.kind=ConstructKind::Identity;return plan; }
    usize width=0u64;usize index=0u64;
    while (index<count) { width+=construct_arg(args,index).width;index+=1u64; }
    if (width==1u64 && plan.width>1u64) { plan.splat=1; }
    else if (width!=plan.width) { plan.status=ConstructStatus::Components; }
    return plan;
}
void expand_construct(ConstructPlan plan,usize count,address context,
    cfn<usize,address,ConstructStep> step) on cpu requires nonzero(step) {
    if (plan.kind==ConstructKind::Numeric) {
        u32 mode=plan.width==1u64 ? u32(ConstructArgument::ReplaceProof) : u32(ConstructArgument::Append);
        usize index=0u64;
        while (index<count) { step(context,ConstructStep(0u64,ConstructControl::Argument,plan.scalar,mode));index+=1u64; }
        if (plan.splat!=0) { step(context,ConstructStep(plan.width,ConstructControl::Splat,0,0)); }
        return;
    }
    if (plan.kind==ConstructKind::Diagonal) {
        step(context,ConstructStep(0u64,ConstructControl::Argument,0,u32(ConstructArgument::Diagonal)));
        usize row=0u64;
        while (row<plan.rows) {
            usize column=0u64;
            while (column<plan.columns) {
                if (row==column) {
                    u32 last=row+1u64==plan.rows || column+1u64==plan.columns ? 1 : 0;
                    step(context,ConstructStep(0u64,ConstructControl::Component,last,u32(ConstructComponent::Diagonal)));
                } else {
                    u32 last=row*plan.columns+column+1u64==plan.width ||
                        (plan.rows==plan.columns && row+1u64==plan.rows && column+2u64==plan.columns) ? 1 : 0;
                    step(context,ConstructStep(0u64,ConstructControl::Component,last,u32(ConstructComponent::Zero)));
                }
                column+=1u64;
            }
            row+=1u64;
        }
        return;
    }
    usize index=0u64;
    while (index<count) {
        usize width=step(context,ConstructStep(0u64,ConstructControl::Argument,0,u32(ConstructArgument::Matrix)));
        usize component=0u64;
        while (component<width) {
            step(context,ConstructStep(component,ConstructControl::Component,component+1u64==width ? 1 : 0,u32(ConstructComponent::Project)));
            component+=1u64;
        }
        index+=1u64;
    }
}
extern "C" ConstructStatus impl_construct_value(Operand target,address args,usize count,address context,
    cfn<usize,address,ConstructStep> step) on cpu requires nonzero(step) {
    ConstructPlan plan=construct_plan(target,args,count);
    if(plan.status!=ConstructStatus::Valid){return plan.status;}
    if(plan.kind==ConstructKind::Zero){
        step(context,ConstructStep(plan.width,ConstructControl::Zero,0,0));return ConstructStatus::Valid;
    }
    if(plan.kind==ConstructKind::Identity){
        step(context,ConstructStep(0u64,ConstructControl::Identity,0,0));return ConstructStatus::Valid;
    }
    if(plan.kind==ConstructKind::Enumeration){
        step(context,ConstructStep(0u64,ConstructControl::Enumeration,plan.scalar,0));return ConstructStatus::Valid;
    }
    u32 uniform=1;
    if(plan.kind==ConstructKind::Numeric){
        usize index=0u64;
        while(index<count){
            if(construct_arg(args,index).uniform==0){uniform=0;break;}
            index+=1u64;
        }
    }
    step(context,ConstructStep(plan.width,ConstructControl::Begin,uniform,0));
    expand_construct(plan,count,context,step);
    return ConstructStatus::Valid;
}
extern "C" BitcastSignature impl_source_bitcast(address bytes,usize length) on cpu {
    if (source_spelling(bytes,length,"bitcast_u32")) { return BitcastSignature(1,0,1,4u64); }
    if (source_spelling(bytes,length,"bitcast_f32")) { return BitcastSignature(1,1,0,4u64); }
    if (source_spelling(bytes,length,"bitcast_u64")) { return BitcastSignature(1,6,4,1u64); }
    if (source_spelling(bytes,length,"bitcast_f64")) { return BitcastSignature(1,4,6,1u64); }
    return BitcastSignature(0,0,0,0u64);
}
extern "C" BitcastPlan impl_bitcast_plan(BitcastSignature signature,usize count,Operand input,usize width) on cpu {
    BitcastPlan result=BitcastPlan(BitcastStatus::Valid,signature.source,signature.target,0u64);
    if (count!=1u64) { result.status=BitcastStatus::Arity;return result; }
    result.width=width;
    if (result.width<1u64 || result.width>signature.maximum || !is_builtin_vector(input,signature.source,u64(result.width))) {
        result.status=BitcastStatus::Type;return result;
    }
    return result;
}
extern "C" ConversionOutcome impl_convert_value(ConversionInput input,address context,
    cfn<usize,address,ConversionAction,usize,u64> action) on cpu requires nonzero(action) {
    bool constant=input.constant_present!=0;
    usize index=0u64;
    if (constant && input.mode==ConversionMode::Bitcast) {
        usize emitted=action(context,ConversionAction::ConstantBitcast,0u64,0u64);
        while (index<emitted) { action(context,ConversionAction::BitcastOrigin,index,0u64);index+=1u64; }
        return ConversionOutcome::Constant;
    }
    if (constant) {
        ScalarEncoding target=scalar_encoding(input.target);
        action(context,ConversionAction::BeginConstants,0u64,0u64);
        while (index<input.constant_count) {
            u64 bits=unsafe_position<u64>(unsafe_address(address_bits(input.constants)+u64(index)*8u64));
            ScalarEncoding source=scalar_encoding(component_scalar(input.components,index));
            FoldedCast value=bootstrap.scalar_values::cast(source,target,bits);
            if (value.present==0) {
                action(context,ConversionAction::DiscardConstants,0u64,0u64);constant=false;break;
            }
            action(context,ConversionAction::PushConstant,0u64,value.bits);index+=1u64;
        }
    }
    if (input.mode==ConversionMode::Numeric) {
        action(context,ConversionAction::CastProof,0u64,0u64);
        bool changed=false;index=0u64;
        while (index<input.components.count) {
            if (component_scalar(input.components,index)!=input.target) {
                changed=true;break;
            }
            index+=1u64;
        }
        if (changed && constant) {
            usize emitted=action(context,ConversionAction::ConstantValue,0u64,0u64);
            index=0u64;
            while (index<emitted) {
                if (component_scalar(input.components,index)!=input.target) {
                    action(context,ConversionAction::CastOrigin,index,0u64);
                }
                index+=1u64;
            }
            return ConversionOutcome::Constant;
        }
    } else { action(context,ConversionAction::BitcastProof,0u64,0u64); }
    index=0u64;
    while (index<input.registers) {
        ConversionAction step=ConversionAction::Bitcast;
        if (input.mode==ConversionMode::Numeric) {
            u32 reg_scalar=u32(unsafe_position<u8>(unsafe_address(address_bits(input.register_scalars)+u64(index))));
            step=reg_scalar==input.target ? ConversionAction::Reuse : ConversionAction::Cast;
        }
        action(context,step,index,0u64);index+=1u64;
    }
    return ConversionOutcome::Registers;
}
extern "C" MathPreparation impl_prepare_math(usize arity,u32 extremum,address args,usize count) on cpu {
    if(count!=arity){return MathPreparation(MathPreparationStatus::Arity,MathPath::Floating,0);}
    bool integer=extremum!=0;usize index=0u64;
    while(index<count){
        MathArg arg=math_arg(args,index);
        if(arg.numeric==0){
            return MathPreparation(MathPreparationStatus::Type,MathPath::Floating,0);
        }
        if(integer){if(floating(arg.scalar)||arg.scalar==3){integer=false;}}
        index+=1u64;
    }
    MathPath path=MathPath::Floating;
    if(integer){path=extremum==1 ? MathPath::Minimum : MathPath::Maximum;}
    return MathPreparation(MathPreparationStatus::Valid,path,count==2u64 ? 1 : 0);
}
extern "C" MathShape impl_math_shape(MathPath path,address args,usize count) on cpu {
    if (path==MathPath::Floating) { return impl_floating_math(args,count); }
    MathArg first=math_arg(args,0u64);MathArg second=math_arg(args,1u64);
    return MathShape(0,first.scalar,first.width>second.width ? first.width : second.width);
}
extern "C" MathOutcome impl_expand_math(MathPath path,u32 operation,address args,usize count,usize width,
    address context,cfn<usize,address,MathStep> action) on cpu requires nonzero(action) {
    if (path!=MathPath::Floating) {
        MathArg left=math_arg(args,0u64);MathArg right=math_arg(args,1u64);
        u32 literal=left.literal!=0 && right.literal!=0 ? 1 : 0;
        if (action(context,MathStep(MathAction::IntegerProof,0u64,0u64,0u64,0))!=0u64) {
            usize emitted=action(context,MathStep(MathAction::IntegerConstant,0u64,0u64,0u64,0));
            usize index=0u64;
            while (index<emitted) {
                action(context,MathStep(MathAction::KnownOrigin,index,left.width==1u64 ? 0u64 : index,right.width==1u64 ? 0u64 : index,0));
                index+=1u64;
            }
            return MathOutcome(1,literal,1);
        }
        MathAction comparison=path==MathPath::Minimum ? MathAction::CompareMinimum : MathAction::CompareMaximum;
        action(context,MathStep(comparison,0u64,0u64,0u64,0));
        usize index=0u64;
        while (index<width) {
            action(context,MathStep(MathAction::Select,index,left.width==1u64 ? 0u64 : index,right.width==1u64 ? 0u64 : index,0));
            index+=1u64;
        }
        return MathOutcome(0,literal,left.uniform!=0 && right.uniform!=0 ? 1 : 0);
    }
    bool uniform=true;usize argument=0u64;
    while (argument<count) {
        if (math_arg(args,argument).uniform==0) { uniform=false;break; }
        argument+=1u64;
    }
    action(context,MathStep(MathAction::FloatingProof,0u64,0u64,0u64,0));
    usize index=0u64;
    while (index<width) {
        action(context,MathStep(MathAction::FloatBegin,index,0u64,0u64,0));
        argument=0u64;
        while (argument<count) {
            MathArg value=math_arg(args,argument);
            action(context,MathStep(MathAction::FloatInput,index,argument,value.width==1u64 ? 0u64 : index,0));
            argument+=1u64;
        }
        u32 preserve = 1;
        if (operation == u32(BuiltinMath::Floor) || operation == u32(BuiltinMath::Sqrt)) {
            preserve = action(context,MathStep(MathAction::InputPreserve,index,0u64,0u64,0)) != 0u64 ? 1 : 0;
        }
        if (preserve == 0 && operation == u32(BuiltinMath::Sqrt)) {
            preserve = action(context,MathStep(MathAction::ResultPreserve,index,0u64,0u64,0)) != 0u64 ? 1 : 0;
        }
        action(context,MathStep(MathAction::FloatEnd,index,0u64,0u64,preserve));
        index+=1u64;
    }
    return MathOutcome(0,0,uniform ? 1 : 0);
}
extern "C" ValueUnaryOutcome impl_expand_unary_value(ValueUnaryInput input,address context,
    cfn<usize,address,ValueUnaryAction,usize,u64> action) on cpu requires nonzero(action) {
    if (input.constant_present!=0) {
        action(context,ValueUnaryAction::BeginConstants,0u64,0u64);
        u32 width=scalar_storage_bits(input.scalar);
        UnaryOperation operation=UnaryOperation::Negate;
        if (input.operation==1) { operation=UnaryOperation::FloatNegate; }
        else if (input.operation==4) { operation=UnaryOperation::LogicalNot; }
        else if (input.operation==5) { operation=UnaryOperation::BitNot; }
        usize index=0u64;
        while (index<input.constant_count) {
            u64 bits=unsafe_position<u64>(unsafe_address(address_bits(input.constants)+u64(index)*8u64));
            action(context,ValueUnaryAction::PushConstant,0u64,bootstrap.scalar_values::unary(operation,width,bits));
            index+=1u64;
        }
    }
    action(context,ValueUnaryAction::Proof,0u64,0u64);
    if (input.constant_present!=0) {
        usize emitted=action(context,ValueUnaryAction::ConstantValue,0u64,0u64);
        usize index=0u64;
        while (index<emitted) { action(context,ValueUnaryAction::Origin,index,0u64);index+=1u64; }
        return ValueUnaryOutcome::Constant;
    }
    usize index=0u64;
    while (index<input.registers) { action(context,ValueUnaryAction::Emit,index,0u64);index+=1u64; }
    return ValueUnaryOutcome::Registers;
}
FoldedCast numeric_binary_fold(u32 code,ScalarEncoding scalar,u64 left,u64 right) on cpu {
    bool floating=scalar.kind==ScalarKind::Float;
    if ((!floating && code>=1 && code<=4) || (floating && ((code>=5 && code<=7) || code>=14))) {
        return FoldedCast(0u64,0);
    }
    BinaryOperation operation=BinaryOperation::Add;
    if (code==2 || code==6) { operation=BinaryOperation::Subtract; }
    else if (code==3 || code==7) { operation=BinaryOperation::Multiply; }
    else if (code==4) { operation=BinaryOperation::Divide; }
    else if (code==8) { operation=BinaryOperation::Equal; }
    else if (code==9) { operation=BinaryOperation::NotEqual; }
    else if (code==10) { operation=BinaryOperation::Less; }
    else if (code==11) { operation=BinaryOperation::Greater; }
    else if (code==12) { operation=BinaryOperation::LessEqual; }
    else if (code==13) { operation=BinaryOperation::GreaterEqual; }
    else if (code==14) { operation=BinaryOperation::And; }
    else if (code==15) { operation=BinaryOperation::Or; }
    else if (code==16) { operation=BinaryOperation::Xor; }
    else if (code==17) { operation=BinaryOperation::ShiftLeft; }
    else if (code==18) { operation=BinaryOperation::ShiftRight; }
    else if (code==19) { operation=BinaryOperation::ShiftRightSigned; }
    u64 bits;
    if (floating) { bits=bootstrap.scalar_values::float_binary(operation,scalar.width,left,right); }
    else { bits=bootstrap.scalar_values::binary(operation,scalar.width,scalar.kind==ScalarKind::Signed ? 1 : 0,left,right); }
    return FoldedCast(bits,1);
}
struct RawIntegerDivisor { u32 kind; u64 bits; };
RawIntegerDivisor read_divisor(address divisors,usize index) on cpu {
    return unsafe_position<RawIntegerDivisor>(unsafe_address(address_bits(divisors)+u64(index)*size_of<RawIntegerDivisor>()));
}
extern "C" ValueBinaryOutcome impl_expand_binary_value(ValueBinaryInput input,address context,
    cfn<usize,address,ValueBinaryStep> action) on cpu requires nonzero(action) {
    ScalarEncoding scalar=scalar_encoding(input.scalar);
    bool folded=input.left.constant_present!=0 && input.right.constant_present!=0;
    usize index=0u64;
    if (folded) {
        action(context,ValueBinaryStep(ValueBinaryAction::BeginConstants,0u64,0u64,0u64,0u64,0u64));
        while (index<input.count) {
            usize ai=input.left.constant_count==1u64 ? 0u64 : index;
            usize bi=input.right.constant_count==1u64 ? 0u64 : index;
            u64 left=unsafe_position<u64>(unsafe_address(address_bits(input.left.constants)+u64(ai)*8u64));
            u64 right=unsafe_position<u64>(unsafe_address(address_bits(input.right.constants)+u64(bi)*8u64));
            FoldedCast result;
            if (input.divisors_present!=0) {
                RawIntegerDivisor divisor=read_divisor(input.divisors,input.divisor_count==1u64 ? 0u64 : index);
                if (divisor.kind==0) {
                    result=divide_integer(scalar.width,scalar.kind==ScalarKind::Signed,
                        left,divisor.bits,input.remainder);
                }
                else { result=FoldedCast(0u64,0); }
            } else { result=numeric_binary_fold(input.operation,scalar,left,right); }
            if (result.present==0) {
                action(context,ValueBinaryStep(ValueBinaryAction::DiscardConstants,0u64,0u64,0u64,0u64,0u64));
                folded=false;break;
            }
            action(context,ValueBinaryStep(ValueBinaryAction::PushConstant,0u64,0u64,0u64,0u64,result.bits));index+=1u64;
        }
    }
    ValueBinaryAction proof=input.operation>=8 && input.operation<=13 ? ValueBinaryAction::ComparisonProof : ValueBinaryAction::ArithmeticProof;
    action(context,ValueBinaryStep(proof,0u64,0u64,0u64,0u64,0u64));
    bool known=false;
    if (!folded && input.comparison!=0) {
        known=action(context,ValueBinaryStep(ValueBinaryAction::KnownComparison,0u64,0u64,0u64,0u64,0u64))!=0u64;
    }
    if (folded || known) {
        ValueBinaryAction kind=folded ? ValueBinaryAction::FoldConstantValue : ValueBinaryAction::KnownConstantValue;
        usize emitted=action(context,ValueBinaryStep(kind,0u64,0u64,0u64,0u64,0u64));
        index=0u64;
        while (index<emitted) {
            usize left=folded ? input.left.constant_count : input.left.registers;
            usize right=folded ? input.right.constant_count : input.right.registers;
            ValueBinaryAction origin=folded ? ValueBinaryAction::ConstantOrigin : ValueBinaryAction::KnownOrigin;
            action(context,ValueBinaryStep(origin,index,left==1u64 ? 0u64 : index,right==1u64 ? 0u64 : index,0u64,0u64));
            index+=1u64;
        }
        return ValueBinaryOutcome::Constant;
    }
    index=0u64;
    while (index<input.count) {
        usize di=input.divisor_count==1u64 ? 0u64 : index;
        ValueBinaryAction kind=ValueBinaryAction::Binary;
        if (input.divisors_present!=0) {
            RawIntegerDivisor divisor=read_divisor(input.divisors,di);
            if (scalar.kind==ScalarKind::Signed && divisor.kind==0 &&
                divisor.bits==(18446744073709551615u64 >> u64(64-scalar.width))) {
                kind=input.remainder!=0 ? ValueBinaryAction::Zero : ValueBinaryAction::Negate;
            } else { kind=input.remainder!=0 ? ValueBinaryAction::Remainder : ValueBinaryAction::Quotient; }
        }
        usize instruction=action(context,ValueBinaryStep(kind,index,
            input.left.registers==1u64 ? 0u64 : index,input.right.registers==1u64 ? 0u64 : index,di,0u64));
        if (scalar.kind==ScalarKind::Float) {
            action(context,ValueBinaryStep(ValueBinaryAction::PreserveFloat,index,instruction,0u64,0u64,0u64));
        }
        index+=1u64;
    }
    action(context,ValueBinaryStep(ValueBinaryAction::FinishRegisters,0u64,0u64,0u64,0u64,0u64));
    action(context,ValueBinaryStep(ValueBinaryAction::ObserveInteger,0u64,0u64,0u64,0u64,0u64));
    return ValueBinaryOutcome::Registers;
}
extern "C" u32 impl_lower_source_binary(SourceBinaryInput input,address context,
    cfn<u32,address,SourceBinaryAction,u32> action) on cpu requires nonzero(action) {
    if (input.plan.kind==1) {
        action(context,SourceBinaryAction::Identity,0);
        return action(context,SourceBinaryAction::Reenter,0);
    }
    if (input.plan.kind==2) {
        action(context,SourceBinaryAction::Handle,0);
        if (action(context,SourceBinaryAction::Reenter,1)==0) { return 0; }
        action(context,SourceBinaryAction::HandleLeft,0);
        action(context,SourceBinaryAction::HandleRight,1);
        if (action(context,SourceBinaryAction::Reenter,2)==0) { return 0; }
        action(context,SourceBinaryAction::DifferenceWithZero,0);
        return action(context,SourceBinaryAction::Reenter,0);
    }
    if (input.plan.kind!=0) { return action(context,SourceBinaryAction::Matrix,0); }
    u32 literal=input.left_literal!=0 && input.right_literal!=0 && !floating(input.plan.scalar) && input.plan.comparison==0 ? 1 : 0;
    if (input.plan.cast_left!=0) { action(context,SourceBinaryAction::CastLeft,input.plan.scalar); }
    if (input.plan.cast_right!=0) { action(context,SourceBinaryAction::CastRight,input.plan.scalar); }
    if (input.division!=0 && !floating(input.plan.scalar)) {
        if (action(context,SourceBinaryAction::IntegerDivisors,0)==0) {
            if (action(context,SourceBinaryAction::PendingDivisors,0)!=0) {
                if (action(context,SourceBinaryAction::DeferredDivisors,0)==0) { return 0; }
            } else { return action(context,SourceBinaryAction::MissingDivisors,0); }
        }
    }
    return action(context,SourceBinaryAction::Numeric,literal);
}
u32 word_raw(u32 width) on cpu {
    return width==64 ? u32(BuiltinScalar::U64) : u32(BuiltinScalar::U32);
}
extern "C" void impl_lower_variant_component(u32 source,u32 target,usize index,address context,
    cfn<u32,address,WordStep> action) on cpu requires nonzero(action) {
    action(context,WordStep(WordAction::BeginComponent,index,source,WordOperation::ShiftRight,0,0u64));
    ScalarEncoding from=scalar_encoding(source);
    ScalarEncoding into=scalar_encoding(target);
    if (from.kind==ScalarKind::Float || into.kind==ScalarKind::Float) {
        if (source==target) { return; }
        if (from.kind==ScalarKind::Float) {
            action(context,WordStep(WordAction::Bitcast,0u64,word_raw(from.width),WordOperation::ShiftRight,0,0u64));
        }
        u32 raw=into.kind==ScalarKind::Float ? word_raw(into.width) : target;
        action(context,WordStep(WordAction::Cast,0u64,raw,WordOperation::ShiftRight,0,0u64));
        if (into.kind==ScalarKind::Float) {
            action(context,WordStep(WordAction::Bitcast,0u64,target,WordOperation::ShiftRight,0,0u64));
        }
        return;
    }
    WordAction kind=(source==u32(BuiltinScalar::Bool) && target==u32(BuiltinScalar::U32))
        || (source==u32(BuiltinScalar::U32) && target==u32(BuiltinScalar::Bool)) ? WordAction::CastKeepProof : WordAction::Cast;
    action(context,WordStep(kind,0u64,target,WordOperation::ShiftRight,0,0u64));
}
void emit_word_operation(WordOperation operation,u32 target,address context,
    cfn<WordConstants,address> ensures memory(read) known,
    cfn<u32,address,WordStep> action) on cpu requires nonzero(known) requires nonzero(action) {
    WordConstants constants=known(context);
    u32 present=constants.left_present!=0 && constants.right_present!=0 ? 1 : 0;
    u64 bits=0u64;
    if (present!=0) {
        u32 code=18;
        if (operation==WordOperation::And) { code=14; }
        else if (operation==WordOperation::ShiftLeft) { code=17; }
        else if (operation==WordOperation::Or) { code=15; }
        bits=numeric_binary_fold(code,scalar_encoding(target),constants.left,constants.right).bits;
    }
    action(context,WordStep(WordAction::Emit,0u64,target,operation,present,bits));
}
void emit_word_slice(WordOperation operation,u32 target,u64 bits,bool needed,address context,
    cfn<WordConstants,address> ensures memory(read) known,
    cfn<u32,address,WordStep> action) on cpu requires nonzero(known) requires nonzero(action) {
    action(context,WordStep(WordAction::Cast,0u64,target,WordOperation::ShiftRight,0,0u64));
    if (!needed) { return; }
    action(context,WordStep(WordAction::RightConstant,0u64,target,WordOperation::ShiftRight,0,bits));
    emit_word_operation(operation,target,context,known,action);
}
extern "C" void impl_lower_variant_word(WordInput input,address context,
    cfn<WordConstants,address> ensures memory(read) known,
    cfn<u32,address,WordStep> action) on cpu requires nonzero(known) requires nonzero(action) {
    ScalarEncoding target=scalar_encoding(input.target);
    u32 raw=word_raw(target.width);
    u32 raw_width=scalar_storage_bits(raw);
    u64 mask=18446744073709551615u64 >> u64(64-raw_width);
    usize index=0u64;
    while (index<input.components.count) {
        u32 source_scalar=component_scalar(input.components,index);
        u32 source_offset=component_offset(input.components,index);
        u32 source_width=scalar_storage_bits(source_scalar);
        u32 begin=max(input.offset,source_offset);
        u32 end=min(input.offset+target.width/8,source_offset+source_width/8);
        if (begin<end) {
            if (input.offset==source_offset && target.width==source_width) {
                action(context,WordStep(WordAction::Project,index,input.target,WordOperation::ShiftRight,0,0u64));return;
            }
            u32 source_raw=word_raw(source_width);
            action(context,WordStep(WordAction::Project,index,source_raw,WordOperation::ShiftRight,0,0u64));
            u64 right=u64((begin-source_offset)*8);
            emit_word_slice(WordOperation::ShiftRight,source_raw,right,right!=0u64,context,known,action);
            u64 selected=mask >> u64(raw_width-(end-begin)*8);
            emit_word_slice(WordOperation::And,raw,selected,selected!=mask,context,known,action);
            u64 left=u64((begin-input.offset)*8);
            emit_word_slice(WordOperation::ShiftLeft,raw,left,left!=0u64,context,known,action);
            action(context,WordStep(WordAction::Cast,0u64,raw,WordOperation::ShiftRight,0,0u64));
            if (action(context,WordStep(WordAction::TakeJoined,0u64,raw,WordOperation::ShiftRight,0,0u64))!=0) {
                emit_word_operation(WordOperation::Or,raw,context,known,action);
            }
            action(context,WordStep(WordAction::Accumulate,0u64,raw,WordOperation::ShiftRight,0,0u64));
        }
        index+=1u64;
    }
    if (action(context,WordStep(WordAction::TakeAccumulated,0u64,raw,WordOperation::ShiftRight,0,0u64))==0) {
        action(context,WordStep(WordAction::Zero,0u64,raw,WordOperation::ShiftRight,0,0u64));
    }
    action(context,WordStep(WordAction::FinalComponent,0u64,input.target,WordOperation::ShiftRight,0,0u64));
    if (target.kind==ScalarKind::Unsigned || target.kind==ScalarKind::Signed) {
        if (action(context,WordStep(WordAction::NonzeroBytes,0u64,input.target,WordOperation::ShiftRight,0,0u64))!=0) {
            action(context,WordStep(WordAction::MarkNonzero,0u64,input.target,WordOperation::ShiftRight,0,0u64));
        }
    }
}
usize variant_component_at(ComponentSlice storage,u32 offset) on cpu {
    usize index=0u64;
    while (index<storage.count) {
        if (component_offset(storage,index)==offset) { return index; }
        index+=1u64;
    }
    return 0u64;
}
void variant_borrow_map(VariantInput input,bool packing,address context,
    cfn<void,address,VariantStep> action) on cpu requires nonzero(action) {
    usize index=0u64;
    while (index<input.payload_views.count) {
        usize view_component=slice_usize(input.payload_views,index);
        u32 offset=input.offset+component_offset(input.payload,view_component);
        usize storage=variant_component_at(input.storage,offset);
        action(context,VariantStep(VariantAction::Borrow,packing ? storage : view_component,packing ? view_component : storage,0,0,0,0u64));
        index+=1u64;
    }
}
void impl_build_variant_value(VariantInput input,address context,
    cfn<VariantWord,address,u32,u32> load,
    cfn<void,address,VariantStep> action) on cpu requires nonzero(load) requires nonzero(action) {
    action(context,VariantStep(VariantAction::InitializeBuild,0u64,0u64,0,0,0,0u64));
    action(context,VariantStep(VariantAction::Tag,0u64,0u64,input.scalar,0,0,input.discriminant));
    if (input.has_payload!=0) {
        bool known=true;usize index=1u64;
        while (index<input.storage.count) {
            u32 scalar=component_scalar(input.storage,index);
            u32 offset=component_offset(input.storage,index);
            VariantWord word=load(context,offset-input.offset,scalar);
            known=known && word.constant!=0;
            action(context,VariantStep(VariantAction::StoreBuild,index,0u64,0,0,known ? 1 : 0,word.bits));index+=1u64;
        }
        variant_borrow_map(input,true,context,action);
        action(context,VariantStep(VariantAction::PayloadFacts,0u64,0u64,0,0,0,0u64));
    } else {
        usize index=1u64;
        while (index<input.storage.count) {
            u32 scalar=component_scalar(input.storage,index);
            action(context,VariantStep(VariantAction::ZeroBuild,index,0u64,scalar,0,0,0u64));
            index+=1u64;
        }
    }
    action(context,VariantStep(VariantAction::RetainBuild,0u64,0u64,0,0,0,0u64));
    usize si=0u64;
    while (si<input.storage_views.count) {
        usize view_component=slice_usize(input.storage_views,si);
        bool is_active=false;
        usize sel=0u64;
        while (sel<input.selected_views.count) {
            usize sel_comp=slice_usize(input.selected_views,sel);
            u32 sel_offset=input.offset+component_offset(input.selected,sel_comp);
            if (variant_component_at(input.storage,sel_offset)==view_component) {
                is_active=true;break;
            }
            sel+=1u64;
        }
        if (!is_active) {
            action(context,VariantStep(VariantAction::Inactive,view_component,0u64,0,0,0,0u64));
        }
        si+=1u64;
    }
}
void impl_read_variant_payload(VariantInput input,address context,
    cfn<VariantWord,address,u32,u32> load,
    cfn<void,address,VariantStep> action) on cpu requires nonzero(load) requires nonzero(action) {
    if (input.unit!=0) { return; }
    action(context,VariantStep(VariantAction::InitializeRead,0u64,0u64,0,0,0,0u64));
    bool known=true;usize index=0u64;
    while (index<input.payload.count) {
        u32 scalar=component_scalar(input.payload,index);
        u32 offset=component_offset(input.payload,index);
        VariantWord word=load(context,input.offset+offset,scalar);known=known && word.constant!=0;
        action(context,VariantStep(VariantAction::StoreRead,index,0u64,0,0,known ? 1 : 0,word.bits));index+=1u64;
    }
    variant_borrow_map(input,false,context,action);
    action(context,VariantStep(VariantAction::FinishRead,0u64,0u64,0,0,0,0u64));
}
void impl_test_variant_tag(VariantInput input,address context,
    cfn<VariantWord,address,u32,u32> load,
    cfn<void,address,VariantStep> action) on cpu requires nonzero(load) requires nonzero(action) {
    load(context,0,input.scalar);
    action(context,VariantStep(VariantAction::ExpectedTag,0u64,0u64,input.scalar,0,0,input.discriminant));
    action(context,VariantStep(VariantAction::CompareTag,0u64,0u64,0,0,0,0u64));
}
extern "C" void impl_variant_value(VariantMode mode,VariantInput input,address context,
    cfn<VariantWord,address,u32,u32> load,
    cfn<void,address,VariantStep> action) on cpu requires nonzero(load) requires nonzero(action) {
    if (mode==VariantMode::Build) { impl_build_variant_value(input,context,load,action); }
    else if (mode==VariantMode::Read) { impl_read_variant_payload(input,context,load,action); }
    else { impl_test_variant_tag(input,context,load,action); }
}
