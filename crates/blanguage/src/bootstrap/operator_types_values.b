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
enum ConstructKind:u32 { Zero=0; Identity=1; Enumeration=2; Numeric=3; Diagonal=4; Matrix=5; };
struct ConstructPlan { ConstructStatus status; ConstructKind kind; u32 scalar; u32 splat; usize width; usize rows; usize columns; };
bool construct_has(usize count,ConstructFact fact,ConstructQueries queries) on cpu requires nonzero(queries.fact) {
    usize index=0u64;
    while (index<count) {
        if (queries.fact(queries.context,index,fact)!=0u64) { return true; }
        index+=1u64;
    }
    return false;
}
ConstructPlan construct_identity(ConstructPlan input,usize count,ConstructStatus failure,ConstructQueries queries) on cpu
    requires nonzero(queries.same) {
    ConstructPlan plan=input;
    if (count==0u64) { plan.kind=ConstructKind::Zero;return plan; }
    if (count==1u64 && queries.same(queries.context,0u64)!=0) { plan.kind=ConstructKind::Identity;return plan; }
    plan.status=failure;return plan;
}
ConstructPlan construct_matrix(ConstructPlan input,usize count,ConstructQueries queries) on cpu
    requires nonzero(queries.fact) requires nonzero(queries.same) {
    ConstructPlan plan=input;
    if (count==1u64 && queries.same(queries.context,0u64)!=0) { plan.kind=ConstructKind::Identity;return plan; }
    usize index=0u64;
    while (index<count) {
        if (queries.fact(queries.context,index,ConstructFact::Fields)!=0u64 ||
            queries.fact(queries.context,index,ConstructFact::Views)!=0u64 ||
            queries.fact(queries.context,index,ConstructFact::Array)!=0u64) {
            plan.status=ConstructStatus::MatrixInput;return plan;
        }
        index+=1u64;
    }
    plan.scalar=0;
    if (count==1u64 && queries.fact(queries.context,0u64,ConstructFact::Width)==1u64) {
        plan.kind=ConstructKind::Diagonal;return plan;
    }
    usize width=0u64;index=0u64;
    while (index<count) { width+=queries.fact(queries.context,index,ConstructFact::Width);index+=1u64; }
    if (width!=plan.rows*plan.columns) { plan.status=ConstructStatus::MatrixComponents;return plan; }
    plan.kind=ConstructKind::Matrix;return plan;
}
ConstructPlan construct_plan(Operand target,usize count,ConstructQueries queries) on cpu
    requires nonzero(queries.fact) requires nonzero(queries.same) requires nonzero(queries.scalar_identity) {
    ConstructPlan plan=ConstructPlan(ConstructStatus::Valid,ConstructKind::Numeric,target.scalar,0,
        usize(target.components),usize(target.rows),usize(target.columns));
    if (has(target,1)) { return construct_identity(plan,count,ConstructStatus::CFunctionTarget,queries); }
    if (construct_has(count,ConstructFact::CFunction,queries)) { plan.status=ConstructStatus::CFunctionInput;return plan; }
    if (has(target,2)) { return construct_identity(plan,count,ConstructStatus::AddressTarget,queries); }
    if (construct_has(count,ConstructFact::Address,queries)) { plan.status=ConstructStatus::AddressInput;return plan; }
    if (has(target,4)) { return construct_identity(plan,count,ConstructStatus::HandleTarget,queries); }
    if (construct_has(count,ConstructFact::Handle,queries)) { plan.status=ConstructStatus::HandleInput;return plan; }
    if (construct_has(count,ConstructFact::Variants,queries)) { plan.status=ConstructStatus::Variants;return plan; }
    if (construct_has(count,ConstructFact::Enumeration,queries)) {
        if (count!=1u64 || queries.scalar_identity(queries.context)==0) { plan.status=ConstructStatus::Enumeration;return plan; }
        plan.kind=ConstructKind::Enumeration;return plan;
    }
    if (has(target,128)) { return construct_matrix(plan,count,queries); }
    if (construct_has(count,ConstructFact::Array,queries)) { plan.status=ConstructStatus::Array;return plan; }
    if (construct_has(count,ConstructFact::Matrix,queries)) { plan.status=ConstructStatus::Matrix;return plan; }
    if (construct_has(count,ConstructFact::Views,queries)) { plan.status=ConstructStatus::Views;return plan; }
    if (count==1u64 && queries.same(queries.context,0u64)!=0) { plan.kind=ConstructKind::Identity;return plan; }
    usize width=0u64;usize index=0u64;
    while (index<count) { width+=queries.fact(queries.context,index,ConstructFact::Width);index+=1u64; }
    if (width==1u64 && plan.width>1u64) { plan.splat=1; }
    else if (width!=plan.width) { plan.status=ConstructStatus::Components; }
    return plan;
}
void expand_construct(ConstructPlan plan,usize count,ConstructEmitter emitter) on cpu
    requires nonzero(emitter.argument) requires nonzero(emitter.component) requires nonzero(emitter.splat) {
    if (plan.kind==ConstructKind::Numeric) {
        ConstructArgument mode=plan.width==1u64 ? ConstructArgument::ReplaceProof : ConstructArgument::Append;
        usize index=0u64;
        while (index<count) { emitter.argument(emitter.context,plan.scalar,mode);index+=1u64; }
        if (plan.splat!=0) { emitter.splat(emitter.context,plan.width); }
        return;
    }
    if (plan.kind==ConstructKind::Diagonal) {
        emitter.argument(emitter.context,0,ConstructArgument::Diagonal);
        usize row=0u64;
        while (row<plan.rows) {
            usize column=0u64;
            while (column<plan.columns) {
                if (row==column) {
                    u32 last=row+1u64==plan.rows || column+1u64==plan.columns ? 1 : 0;
                    emitter.component(emitter.context,ConstructComponent::Diagonal,0u64,last);
                } else {
                    u32 last=row*plan.columns+column+1u64==plan.width ||
                        (plan.rows==plan.columns && row+1u64==plan.rows && column+2u64==plan.columns) ? 1 : 0;
                    emitter.component(emitter.context,ConstructComponent::Zero,0u64,last);
                }
                column+=1u64;
            }
            row+=1u64;
        }
        return;
    }
    usize index=0u64;
    while (index<count) {
        usize width=emitter.argument(emitter.context,0,ConstructArgument::Matrix);
        usize component=0u64;
        while (component<width) {
            emitter.component(emitter.context,ConstructComponent::Project,component,component+1u64==width ? 1 : 0);
            component+=1u64;
        }
        index+=1u64;
    }
}
ConstructStatus impl_construct_value(Operand target,usize count,ConstructHost host) on cpu
    requires nonzero(host.queries.fact) requires nonzero(host.queries.same) requires nonzero(host.queries.scalar_identity)
    requires nonzero(host.emitter.argument) requires nonzero(host.emitter.component) requires nonzero(host.emitter.splat)
    requires nonzero(host.uniform) requires nonzero(host.action) {
    ConstructPlan plan=construct_plan(target,count,host.queries);
    if(plan.status!=ConstructStatus::Valid){return plan.status;}
    if(plan.kind==ConstructKind::Zero){
        host.action(host.emitter.context,ConstructControl::Zero,plan.width,0);return ConstructStatus::Valid;
    }
    if(plan.kind==ConstructKind::Identity){
        host.action(host.emitter.context,ConstructControl::Identity,0u64,0);return ConstructStatus::Valid;
    }
    if(plan.kind==ConstructKind::Enumeration){
        host.action(host.emitter.context,ConstructControl::Enumeration,0u64,plan.scalar);return ConstructStatus::Valid;
    }
    u32 uniform=1;
    if(plan.kind==ConstructKind::Numeric){
        usize index=0u64;
        while(index<count){
            if(host.uniform(host.queries.context,index)==0){uniform=0;break;}
            index+=1u64;
        }
    }
    host.action(host.emitter.context,ConstructControl::Begin,plan.width,uniform);
    expand_construct(plan,count,host.emitter);
    return ConstructStatus::Valid;
}
BitcastSignature impl_source_bitcast(address bytes,usize length) on cpu {
    if (source_spelling(bytes,length,"bitcast_u32")) { return BitcastSignature(1,0,1,4u64); }
    if (source_spelling(bytes,length,"bitcast_f32")) { return BitcastSignature(1,1,0,4u64); }
    if (source_spelling(bytes,length,"bitcast_u64")) { return BitcastSignature(1,6,4,1u64); }
    if (source_spelling(bytes,length,"bitcast_f64")) { return BitcastSignature(1,4,6,1u64); }
    return BitcastSignature(0,0,0,0u64);
}
BitcastPlan impl_bitcast_plan(BitcastSignature signature,usize count,address context,
    cfn<usize,address> ensures memory(read) width,
    cfn<u32,address,u32,usize> ensures memory(read) builtin) on cpu requires nonzero(width) requires nonzero(builtin) {
    BitcastPlan result=BitcastPlan(BitcastStatus::Valid,signature.source,signature.target,0u64);
    if (count!=1u64) { result.status=BitcastStatus::Arity;return result; }
    result.width=width(context);
    if (result.width<1u64 || result.width>signature.maximum || builtin(context,signature.source,result.width)==0) {
        result.status=BitcastStatus::Type;return result;
    }
    return result;
}
ConversionOutcome impl_convert_value(ConversionInput input,ConversionEmitter emitter) on cpu
    requires nonzero(emitter.source) requires nonzero(emitter.constant) requires nonzero(emitter.action) {
    bool constant=input.constant_present!=0;
    usize index=0u64;
    if (constant && input.mode==ConversionMode::Bitcast) {
        usize emitted=emitter.action(emitter.context,ConversionAction::ConstantBitcast,0u64);
        while (index<emitted) { emitter.action(emitter.context,ConversionAction::BitcastOrigin,index);index+=1u64; }
        return ConversionOutcome::Constant;
    }
    if (constant) {
        ScalarEncoding target=scalar_encoding(input.target);
        emitter.action(emitter.context,ConversionAction::BeginConstants,0u64);
        while (index<input.constant_count) {
            u64 bits=unsafe_position<u64>(unsafe_address(address_bits(input.constants)+u64(index)*8u64));
            ScalarEncoding source=scalar_encoding(emitter.source(emitter.context,index,ConversionSource::Type));
            FoldedCast value=bootstrap.scalar_values::cast(source,target,bits);
            if (value.present==0) {
                emitter.action(emitter.context,ConversionAction::DiscardConstants,0u64);constant=false;break;
            }
            bits=value.bits;
            emitter.constant(emitter.context,bits);index+=1u64;
        }
    }
    if (input.mode==ConversionMode::Numeric) {
        emitter.action(emitter.context,ConversionAction::CastProof,0u64);
        bool changed=false;index=0u64;
        while (index<input.types) {
            if (emitter.source(emitter.context,index,ConversionSource::Type)!=input.target) {
                changed=true;break;
            }
            index+=1u64;
        }
        if (changed && constant) {
            usize emitted=emitter.action(emitter.context,ConversionAction::ConstantValue,0u64);
            index=0u64;
            while (index<emitted) {
                if (emitter.source(emitter.context,index,ConversionSource::Type)!=input.target) {
                    emitter.action(emitter.context,ConversionAction::CastOrigin,index);
                }
                index+=1u64;
            }
            return ConversionOutcome::Constant;
        }
    } else { emitter.action(emitter.context,ConversionAction::BitcastProof,0u64); }
    index=0u64;
    while (index<input.registers) {
        ConversionAction action=ConversionAction::Bitcast;
        if (input.mode==ConversionMode::Numeric) {
            action=emitter.source(emitter.context,index,ConversionSource::Register)==input.target
                ? ConversionAction::Reuse : ConversionAction::Cast;
        }
        emitter.action(emitter.context,action,index);index+=1u64;
    }
    return ConversionOutcome::Registers;
}
MathPreparation impl_prepare_math(usize arity,u32 extremum,usize count,MathQueries queries) on cpu
    requires nonzero(queries.numeric) requires nonzero(queries.scalar) {
    if(count!=arity){return MathPreparation(MathPreparationStatus::Arity,MathPath::Floating,0);}
    bool integer=extremum!=0;usize index=0u64;
    while(index<count){
        if(queries.numeric(queries.context,index)==0){
            return MathPreparation(MathPreparationStatus::Type,MathPath::Floating,0);
        }
        if(integer){u32 scalar=queries.scalar(queries.context,index);if(floating(scalar)||scalar==3){integer=false;}}
        index+=1u64;
    }
    MathPath path=MathPath::Floating;
    if(integer){path=extremum==1 ? MathPath::Minimum : MathPath::Maximum;}
    return MathPreparation(MathPreparationStatus::Valid,path,count==2u64 ? 1 : 0);
}
MathShape impl_math_shape(MathPath path,usize count,MathQueries queries) on cpu
    requires nonzero(queries.scalar) requires nonzero(queries.width) {
    if (path==MathPath::Floating) { return impl_floating_math(count,queries); }
    usize first=queries.width(queries.context,0u64);usize second=queries.width(queries.context,1u64);
    return MathShape(0,queries.scalar(queries.context,0u64),first>second ? first : second);
}
MathOutcome impl_expand_math(MathPath path,u32 operation,usize count,usize width,MathEmitter emitter) on cpu
    requires nonzero(emitter.value) requires nonzero(emitter.action) {
    if (path!=MathPath::Floating) {
        MathValueFacts left=emitter.value(emitter.context,0u64);MathValueFacts right=emitter.value(emitter.context,1u64);
        u32 literal=left.literal!=0 && right.literal!=0 ? 1 : 0;
        if (emitter.action(emitter.context,MathStep(MathAction::IntegerProof,0u64,0u64,0u64,0))!=0u64) {
            usize emitted=emitter.action(emitter.context,MathStep(MathAction::IntegerConstant,0u64,0u64,0u64,0));
            usize index=0u64;
            while (index<emitted) {
                emitter.action(emitter.context,MathStep(MathAction::KnownOrigin,index,left.width==1u64 ? 0u64 : index,right.width==1u64 ? 0u64 : index,0));
                index+=1u64;
            }
            return MathOutcome(1,literal,1);
        }
        MathAction comparison=path==MathPath::Minimum ? MathAction::CompareMinimum : MathAction::CompareMaximum;
        emitter.action(emitter.context,MathStep(comparison,0u64,0u64,0u64,0));
        usize index=0u64;
        while (index<width) {
            emitter.action(emitter.context,MathStep(MathAction::Select,index,left.width==1u64 ? 0u64 : index,right.width==1u64 ? 0u64 : index,0));
            index+=1u64;
        }
        return MathOutcome(0,literal,left.uniform!=0 && right.uniform!=0 ? 1 : 0);
    }
    bool uniform=true;usize argument=0u64;
    while (argument<count) {
        if (emitter.value(emitter.context,argument).uniform==0) { uniform=false;break; }
        argument+=1u64;
    }
    emitter.action(emitter.context,MathStep(MathAction::FloatingProof,0u64,0u64,0u64,0));
    usize index=0u64;
    while (index<width) {
        emitter.action(emitter.context,MathStep(MathAction::FloatBegin,index,0u64,0u64,0));
        argument=0u64;
        while (argument<count) {
            MathValueFacts value=emitter.value(emitter.context,argument);
            emitter.action(emitter.context,MathStep(MathAction::FloatInput,index,argument,value.width==1u64 ? 0u64 : index,0));
            argument+=1u64;
        }
        u32 preserve = 1;
        if (operation == u32(BuiltinMath::Floor) || operation == u32(BuiltinMath::Sqrt)) {
            preserve = emitter.action(emitter.context,MathStep(MathAction::InputPreserve,index,0u64,0u64,0)) != 0u64 ? 1 : 0;
        }
        if (preserve == 0 && operation == u32(BuiltinMath::Sqrt)) {
            preserve = emitter.action(emitter.context,MathStep(MathAction::ResultPreserve,index,0u64,0u64,0)) != 0u64 ? 1 : 0;
        }
        emitter.action(emitter.context,MathStep(MathAction::FloatEnd,index,0u64,0u64,preserve));
        index+=1u64;
    }
    return MathOutcome(0,0,uniform ? 1 : 0);
}
ValueUnaryOutcome impl_expand_unary_value(ValueUnaryInput input,ValueUnaryEmitter emitter) on cpu
    requires nonzero(emitter.constant) requires nonzero(emitter.action) {
    if (input.constant_present!=0) {
        emitter.action(emitter.context,ValueUnaryAction::BeginConstants,0u64);
        u32 width=scalar_storage_bits(input.scalar);
        UnaryOperation operation=UnaryOperation::Negate;
        if (input.operation==1) { operation=UnaryOperation::FloatNegate; }
        else if (input.operation==4) { operation=UnaryOperation::LogicalNot; }
        else if (input.operation==5) { operation=UnaryOperation::BitNot; }
        usize index=0u64;
        while (index<input.constant_count) {
            u64 bits=unsafe_position<u64>(unsafe_address(address_bits(input.constants)+u64(index)*8u64));
            emitter.constant(emitter.context,bootstrap.scalar_values::unary(operation,width,bits));
            index+=1u64;
        }
    }
    emitter.action(emitter.context,ValueUnaryAction::Proof,0u64);
    if (input.constant_present!=0) {
        usize emitted=emitter.action(emitter.context,ValueUnaryAction::ConstantValue,0u64);
        usize index=0u64;
        while (index<emitted) { emitter.action(emitter.context,ValueUnaryAction::Origin,index);index+=1u64; }
        return ValueUnaryOutcome::Constant;
    }
    usize index=0u64;
    while (index<input.registers) { emitter.action(emitter.context,ValueUnaryAction::Emit,index);index+=1u64; }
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
ValueBinaryOutcome impl_expand_binary_value(ValueBinaryInput input,ValueBinaryEmitter emitter) on cpu
    requires nonzero(emitter.divisor)
    requires nonzero(emitter.constant) requires nonzero(emitter.action) {
    ScalarEncoding scalar=scalar_encoding(input.scalar);
    bool folded=input.left.constant_present!=0 && input.right.constant_present!=0;
    usize index=0u64;
    if (folded) {
        emitter.action(emitter.context,ValueBinaryStep(ValueBinaryAction::BeginConstants,0u64,0u64,0u64,0u64));
        while (index<input.count) {
            usize ai=input.left.constant_count==1u64 ? 0u64 : index;
            usize bi=input.right.constant_count==1u64 ? 0u64 : index;
            u64 left=unsafe_position<u64>(unsafe_address(address_bits(input.left.constants)+u64(ai)*8u64));
            u64 right=unsafe_position<u64>(unsafe_address(address_bits(input.right.constants)+u64(bi)*8u64));
            FoldedCast result;
            if (input.divisors_present!=0) {
                ValueDivisor divisor=emitter.divisor(emitter.context,input.divisor_count==1u64 ? 0u64 : index);
                if (divisor.constant!=0) {
                    result=divide_integer(scalar.width,scalar.kind==ScalarKind::Signed,
                        left,divisor.bits,input.remainder);
                }
                else { result=FoldedCast(0u64,0); }
            } else { result=numeric_binary_fold(input.operation,scalar,left,right); }
            if (result.present==0) {
                emitter.action(emitter.context,ValueBinaryStep(ValueBinaryAction::DiscardConstants,0u64,0u64,0u64,0u64));
                folded=false;break;
            }
            emitter.constant(emitter.context,result.bits);index+=1u64;
        }
    }
    ValueBinaryAction proof=input.operation>=8 && input.operation<=13 ? ValueBinaryAction::ComparisonProof : ValueBinaryAction::ArithmeticProof;
    emitter.action(emitter.context,ValueBinaryStep(proof,0u64,0u64,0u64,0u64));
    bool known=false;
    if (!folded && input.comparison!=0) {
        known=emitter.action(emitter.context,ValueBinaryStep(ValueBinaryAction::KnownComparison,0u64,0u64,0u64,0u64))!=0u64;
    }
    if (folded || known) {
        ValueBinaryAction action=folded ? ValueBinaryAction::FoldConstantValue : ValueBinaryAction::KnownConstantValue;
        usize emitted=emitter.action(emitter.context,ValueBinaryStep(action,0u64,0u64,0u64,0u64));
        index=0u64;
        while (index<emitted) {
            usize left=folded ? input.left.constant_count : input.left.registers;
            usize right=folded ? input.right.constant_count : input.right.registers;
            ValueBinaryAction origin=folded ? ValueBinaryAction::ConstantOrigin : ValueBinaryAction::KnownOrigin;
            emitter.action(emitter.context,ValueBinaryStep(origin,index,left==1u64 ? 0u64 : index,right==1u64 ? 0u64 : index,0u64));
            index+=1u64;
        }
        return ValueBinaryOutcome::Constant;
    }
    index=0u64;
    while (index<input.count) {
        usize di=input.divisor_count==1u64 ? 0u64 : index;
        ValueBinaryAction action=ValueBinaryAction::Binary;
        if (input.divisors_present!=0) {
            ValueDivisor divisor=emitter.divisor(emitter.context,di);
            if (scalar.kind==ScalarKind::Signed && divisor.constant!=0 &&
                divisor.bits==(18446744073709551615u64 >> u64(64-scalar.width))) {
                action=input.remainder!=0 ? ValueBinaryAction::Zero : ValueBinaryAction::Negate;
            } else { action=input.remainder!=0 ? ValueBinaryAction::Remainder : ValueBinaryAction::Quotient; }
        }
        usize instruction=emitter.action(emitter.context,ValueBinaryStep(action,index,
            input.left.registers==1u64 ? 0u64 : index,input.right.registers==1u64 ? 0u64 : index,di));
        if (scalar.kind==ScalarKind::Float) {
            emitter.action(emitter.context,ValueBinaryStep(ValueBinaryAction::PreserveFloat,index,instruction,0u64,0u64));
        }
        index+=1u64;
    }
    emitter.action(emitter.context,ValueBinaryStep(ValueBinaryAction::FinishRegisters,0u64,0u64,0u64,0u64));
    emitter.action(emitter.context,ValueBinaryStep(ValueBinaryAction::ObserveInteger,0u64,0u64,0u64,0u64));
    return ValueBinaryOutcome::Registers;
}
u32 impl_lower_source_binary(SourceBinaryInput input,SourceBinaryEmitter emitter) on cpu
    requires nonzero(emitter.action) requires nonzero(emitter.reenter) {
    if (input.plan.kind==1) {
        emitter.action(emitter.context,SourceBinaryAction::Identity,0);
        return emitter.reenter(emitter.context,SourceBinaryToken::Original);
    }
    if (input.plan.kind==2) {
        emitter.action(emitter.context,SourceBinaryAction::Handle,0);
        if (emitter.reenter(emitter.context,SourceBinaryToken::Xor)==0) { return 0; }
        emitter.action(emitter.context,SourceBinaryAction::HandleLeft,0);
        emitter.action(emitter.context,SourceBinaryAction::HandleRight,1);
        if (emitter.reenter(emitter.context,SourceBinaryToken::Or)==0) { return 0; }
        emitter.action(emitter.context,SourceBinaryAction::DifferenceWithZero,0);
        return emitter.reenter(emitter.context,SourceBinaryToken::Original);
    }
    if (input.plan.kind!=0) { return emitter.action(emitter.context,SourceBinaryAction::Matrix,0); }
    u32 literal=input.left_literal!=0 && input.right_literal!=0 && !floating(input.plan.scalar) && input.plan.comparison==0 ? 1 : 0;
    if (input.plan.cast_left!=0) { emitter.action(emitter.context,SourceBinaryAction::CastLeft,input.plan.scalar); }
    if (input.plan.cast_right!=0) { emitter.action(emitter.context,SourceBinaryAction::CastRight,input.plan.scalar); }
    if (input.division!=0 && !floating(input.plan.scalar)) {
        if (emitter.action(emitter.context,SourceBinaryAction::IntegerDivisors,0)==0) {
            if (emitter.action(emitter.context,SourceBinaryAction::PendingDivisors,0)!=0) {
                if (emitter.action(emitter.context,SourceBinaryAction::DeferredDivisors,0)==0) { return 0; }
            } else { return emitter.action(emitter.context,SourceBinaryAction::MissingDivisors,0); }
        }
    }
    return emitter.action(emitter.context,SourceBinaryAction::Numeric,literal);
}
u32 word_raw(u32 width) on cpu {
    return width==64 ? u32(BuiltinScalar::U64) : u32(BuiltinScalar::U32);
}
void impl_lower_variant_component(u32 source,u32 target,usize index,WordEmitter emitter) on cpu
    requires nonzero(emitter.action) {
    emitter.action(emitter.context,WordStep(WordAction::BeginComponent,index,source,WordOperation::ShiftRight,0,0u64));
    ScalarEncoding from=scalar_encoding(source);
    ScalarEncoding into=scalar_encoding(target);
    if (from.kind==ScalarKind::Float || into.kind==ScalarKind::Float) {
        if (source==target) { return; }
        if (from.kind==ScalarKind::Float) {
            emitter.action(emitter.context,WordStep(WordAction::Bitcast,0u64,word_raw(from.width),WordOperation::ShiftRight,0,0u64));
        }
        u32 raw=into.kind==ScalarKind::Float ? word_raw(into.width) : target;
        emitter.action(emitter.context,WordStep(WordAction::Cast,0u64,raw,WordOperation::ShiftRight,0,0u64));
        if (into.kind==ScalarKind::Float) {
            emitter.action(emitter.context,WordStep(WordAction::Bitcast,0u64,target,WordOperation::ShiftRight,0,0u64));
        }
        return;
    }
    WordAction action=(source==u32(BuiltinScalar::Bool) && target==u32(BuiltinScalar::U32))
        || (source==u32(BuiltinScalar::U32) && target==u32(BuiltinScalar::Bool)) ? WordAction::CastKeepProof : WordAction::Cast;
    emitter.action(emitter.context,WordStep(action,0u64,target,WordOperation::ShiftRight,0,0u64));
}
void emit_word_operation(WordOperation operation,u32 target,WordEmitter emitter) on cpu
    requires nonzero(emitter.known) requires nonzero(emitter.action) {
    WordConstants known=emitter.known(emitter.context);
    u32 present=known.left_present!=0 && known.right_present!=0 ? 1 : 0;
    u64 bits=0u64;
    if (present!=0) {
        u32 code=18;
        if (operation==WordOperation::And) { code=14; }
        else if (operation==WordOperation::ShiftLeft) { code=17; }
        else if (operation==WordOperation::Or) { code=15; }
        bits=numeric_binary_fold(code,scalar_encoding(target),known.left,known.right).bits;
    }
    emitter.action(emitter.context,WordStep(WordAction::Emit,0u64,target,operation,present,bits));
}
void emit_word_slice(WordOperation operation,u32 target,u64 bits,bool needed,WordEmitter emitter) on cpu
    requires nonzero(emitter.known) requires nonzero(emitter.action) {
    emitter.action(emitter.context,WordStep(WordAction::Cast,0u64,target,WordOperation::ShiftRight,0,0u64));
    if (!needed) { return; }
    emitter.action(emitter.context,WordStep(WordAction::RightConstant,0u64,target,WordOperation::ShiftRight,0,bits));
    emit_word_operation(operation,target,emitter);
}
void impl_lower_variant_word(WordInput input,WordEmitter emitter) on cpu
    requires nonzero(emitter.component) requires nonzero(emitter.known) requires nonzero(emitter.action) {
    ScalarEncoding target=scalar_encoding(input.target);
    u32 raw=word_raw(target.width);
    u32 raw_width=scalar_storage_bits(raw);
    u64 mask=18446744073709551615u64 >> u64(64-raw_width);
    usize index=0u64;
    while (index<input.components) {
        WordComponent source=emitter.component(emitter.context,index);
        u32 source_width=scalar_storage_bits(source.scalar);
        u32 begin=max(input.offset,source.offset);
        u32 end=min(input.offset+target.width/8,source.offset+source_width/8);
        if (begin<end) {
            if (input.offset==source.offset && target.width==source_width) {
                emitter.action(emitter.context,WordStep(WordAction::Project,index,input.target,WordOperation::ShiftRight,0,0u64));return;
            }
            u32 source_raw=word_raw(source_width);
            emitter.action(emitter.context,WordStep(WordAction::Project,index,source_raw,WordOperation::ShiftRight,0,0u64));
            u64 right=u64((begin-source.offset)*8);
            emit_word_slice(WordOperation::ShiftRight,source_raw,right,right!=0u64,emitter);
            u64 selected=mask >> u64(raw_width-(end-begin)*8);
            emit_word_slice(WordOperation::And,raw,selected,selected!=mask,emitter);
            u64 left=u64((begin-input.offset)*8);
            emit_word_slice(WordOperation::ShiftLeft,raw,left,left!=0u64,emitter);
            emitter.action(emitter.context,WordStep(WordAction::Cast,0u64,raw,WordOperation::ShiftRight,0,0u64));
            if (emitter.action(emitter.context,WordStep(WordAction::TakeJoined,0u64,raw,WordOperation::ShiftRight,0,0u64))!=0) {
                emit_word_operation(WordOperation::Or,raw,emitter);
            }
            emitter.action(emitter.context,WordStep(WordAction::Accumulate,0u64,raw,WordOperation::ShiftRight,0,0u64));
        }
        index+=1u64;
    }
    if (emitter.action(emitter.context,WordStep(WordAction::TakeAccumulated,0u64,raw,WordOperation::ShiftRight,0,0u64))==0) {
        emitter.action(emitter.context,WordStep(WordAction::Zero,0u64,raw,WordOperation::ShiftRight,0,0u64));
    }
    emitter.action(emitter.context,WordStep(WordAction::FinalComponent,0u64,input.target,WordOperation::ShiftRight,0,0u64));
    if (target.kind==ScalarKind::Unsigned || target.kind==ScalarKind::Signed) {
        if (emitter.action(emitter.context,WordStep(WordAction::NonzeroBytes,0u64,input.target,WordOperation::ShiftRight,0,0u64))!=0) {
            emitter.action(emitter.context,WordStep(WordAction::MarkNonzero,0u64,input.target,WordOperation::ShiftRight,0,0u64));
        }
    }
}
usize variant_component_at(VariantEmitter emitter,u32 offset) on cpu requires nonzero(emitter.field) {
    usize index=0u64;
    while (true) {
        if (emitter.field(emitter.context,VariantSide::Storage,index).offset==offset) { return index; }
        index+=1u64;
    }
}
void variant_borrow_map(VariantInput input,bool packing,VariantEmitter emitter) on cpu
    requires nonzero(emitter.field) requires nonzero(emitter.views) requires nonzero(emitter.next) requires nonzero(emitter.action) {
    emitter.views(emitter.context,VariantSide::Payload);
    while (true) {
        VariantView view=emitter.next(emitter.context);
        if (view.present==0) { return; }
        u32 offset=input.offset+emitter.field(emitter.context,VariantSide::Payload,view.component).offset;
        usize storage=variant_component_at(emitter,offset);
        emitter.action(emitter.context,VariantStep(VariantAction::Borrow,packing ? storage : view.component,packing ? view.component : storage,0,0,0,0u64));
    }
}
void impl_build_variant_value(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.field) requires nonzero(emitter.load) requires nonzero(emitter.views)
    requires nonzero(emitter.next) requires nonzero(emitter.active) requires nonzero(emitter.action) {
    emitter.action(emitter.context,VariantStep(VariantAction::InitializeBuild,0u64,0u64,0,0,0,0u64));
    emitter.action(emitter.context,VariantStep(VariantAction::Tag,0u64,0u64,input.scalar,0,0,input.discriminant));
    if (input.payload!=0) {
        bool known=true;usize index=1u64;
        while (index<input.components) {
            VariantField field=emitter.field(emitter.context,VariantSide::Storage,index);
            VariantWord word=emitter.load(emitter.context,field.offset-input.offset,field.scalar);
            known=known && word.constant!=0;
            emitter.action(emitter.context,VariantStep(VariantAction::StoreBuild,index,0u64,0,0,known ? 1 : 0,word.bits));index+=1u64;
        }
        variant_borrow_map(input,true,emitter);
        emitter.action(emitter.context,VariantStep(VariantAction::PayloadFacts,0u64,0u64,0,0,0,0u64));
    } else {
        usize index=1u64;
        while (index<input.components) {
            let field=emitter.field(emitter.context,VariantSide::Storage,index);
            emitter.action(emitter.context,VariantStep(VariantAction::ZeroBuild,index,0u64,field.scalar,0,0,0u64));
            index+=1u64;
        }
    }
    emitter.action(emitter.context,VariantStep(VariantAction::RetainBuild,0u64,0u64,0,0,0,0u64));
    emitter.action(emitter.context,VariantStep(VariantAction::StartActive,0u64,0u64,0,0,0,0u64));
    emitter.views(emitter.context,VariantSide::Selected);
    while (true) {
        VariantView view=emitter.next(emitter.context);if (view.present==0) { break; }
        u32 offset=input.offset+emitter.field(emitter.context,VariantSide::Selected,view.component).offset;
        usize storage=variant_component_at(emitter,offset);
        emitter.action(emitter.context,VariantStep(VariantAction::AddActive,storage,0u64,0,0,0,0u64));
    }
    emitter.views(emitter.context,VariantSide::Storage);
    while (true) {
        VariantView view=emitter.next(emitter.context);if (view.present==0) { break; }
        if (emitter.active(emitter.context,view.component)==0) {
            emitter.action(emitter.context,VariantStep(VariantAction::Inactive,view.component,0u64,0,0,0,0u64));
        }
    }
    emitter.action(emitter.context,VariantStep(VariantAction::EndActive,0u64,0u64,0,0,0,0u64));
}
void impl_read_variant_payload(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.field) requires nonzero(emitter.load) requires nonzero(emitter.views)
    requires nonzero(emitter.next) requires nonzero(emitter.action) {
    if (input.unit!=0) { return; }
    emitter.action(emitter.context,VariantStep(VariantAction::InitializeRead,0u64,0u64,0,0,0,0u64));
    bool known=true;usize index=0u64;
    while (index<input.components) {
        VariantField field=emitter.field(emitter.context,VariantSide::Payload,index);
        VariantWord word=emitter.load(emitter.context,input.offset+field.offset,field.scalar);known=known && word.constant!=0;
        emitter.action(emitter.context,VariantStep(VariantAction::StoreRead,index,0u64,0,0,known ? 1 : 0,word.bits));index+=1u64;
    }
    variant_borrow_map(input,false,emitter);
    emitter.action(emitter.context,VariantStep(VariantAction::FinishRead,0u64,0u64,0,0,0,0u64));
}
void impl_test_variant_tag(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.load) requires nonzero(emitter.action) {
    emitter.load(emitter.context,0,input.scalar);
    emitter.action(emitter.context,VariantStep(VariantAction::ExpectedTag,0u64,0u64,input.scalar,0,0,input.discriminant));
    emitter.action(emitter.context,VariantStep(VariantAction::CompareTag,0u64,0u64,0,0,0,0u64));
}
