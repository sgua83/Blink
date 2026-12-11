module bootstrap.contract_codec;
import bootstrap.proof_range_storage;
import bootstrap.ordered_tree;
import bootstrap.proof_origins;
import bootstrap.condition_index;
import bootstrap.contract_apply;
import bootstrap.clause_storage;
import bootstrap.condition_evaluation;
import codec.builtin_type;

void numeric_write_scalar(BuiltinScalar value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    word(u32(value),output,append);
}
ReadStatus numeric_read_scalar(Bytes input,inout u64 position,inout BuiltinScalar output) on cpu {ReadScalar value=read_scalar(input,position);if(value.status!=ReadStatus::Success){return value.status;}output=value.value;return ReadStatus::Success;}
void numeric_write_identity(NumericIdentity value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
if(value.kind==IdentityKind::Register){word(0,output,append);
wide(value.first,output,append);
}
else if(value.kind==IdentityKind::DataLength){word(1,output,append);
wide(value.first,output,append);
}
else if(value.kind==IdentityKind::TileLength){word(2,output,append);
}
else if(value.kind==IdentityKind::ParameterContent){word(3,output,append);
wide(value.first,output,append);
wide(value.second,output,append);
}
else if(value.kind==IdentityKind::ResourceParameter){word(4,output,append);
wide(value.first,output,append);
wide(value.second,output,append);
}
else if(value.kind==IdentityKind::ParameterStorage){word(5,output,append);
wide(value.first,output,append);
}
else if(value.kind==IdentityKind::ElementComponent){word(6,output,append);
wide(value.first,output,append);
}
else if(value.kind==IdentityKind::ElementParent){word(7,output,append);
wide(value.first,output,append);
wide(value.second,output,append);
}
else if(value.kind==IdentityKind::DatasetContent){word(8,output,append);
wide(value.first,output,append);
wide(value.second,output,append);
wide(value.third,output,append);
}
else if(value.kind==IdentityKind::MemoryValue){word(9,output,append);
wide(value.first,output,append);
wide(value.second,output,append);
}
else if(value.kind==IdentityKind::ElementIndex){word(10,output,append);
wide(value.first,output,append);
}
else if(value.kind==IdentityKind::LoopValue){word(11,output,append);
wide(value.first,output,append);
wide(value.second,output,append);
}
else if(value.kind==IdentityKind::TaskResult){word(12,output,append);
wide(value.first,output,append);
}
else if(value.kind==IdentityKind::TaskCompletion){word(13,output,append);
wide(value.first,output,append);
wide(value.second,output,append);
}
else if(value.kind==IdentityKind::TaskControl){word(14,output,append);
wide(value.first,output,append);
}
else if(value.kind==IdentityKind::TaskReturnSource){word(15,output,append);
wide(value.first,output,append);
}
else if(value.kind==IdentityKind::TaskWorkCompletion){word(16,output,append);
word(u32(value.first),output,append);
word(u32(value.second),output,append);
}
}
ReadStatus numeric_read_identity(Bytes input,inout u64 position,inout NumericIdentity output) on cpu {
ReadValue tag=fixed_value(input,position,4);if(tag.status!=ReadStatus::Success){return tag.status;}
if(tag.value==0u64){
output.kind=IdentityKind::Register;
ReadValue part_1=fixed_value(input,position,8);if(part_1.status!=ReadStatus::Success){return part_1.status;}output.first=part_1.value;
return ReadStatus::Success;}
else if(tag.value==1u64){
output.kind=IdentityKind::DataLength;
ReadValue part_2=fixed_value(input,position,8);if(part_2.status!=ReadStatus::Success){return part_2.status;}output.first=part_2.value;
return ReadStatus::Success;}
else if(tag.value==2u64){
output.kind=IdentityKind::TileLength;
return ReadStatus::Success;}
else if(tag.value==3u64){
output.kind=IdentityKind::ParameterContent;
ReadValue part_3=fixed_value(input,position,8);if(part_3.status!=ReadStatus::Success){return part_3.status;}output.first=part_3.value;
ReadValue part_4=fixed_value(input,position,8);if(part_4.status!=ReadStatus::Success){return part_4.status;}output.second=part_4.value;
return ReadStatus::Success;}
else if(tag.value==4u64){
output.kind=IdentityKind::ResourceParameter;
ReadValue part_5=fixed_value(input,position,8);if(part_5.status!=ReadStatus::Success){return part_5.status;}output.first=part_5.value;
ReadValue part_6=fixed_value(input,position,8);if(part_6.status!=ReadStatus::Success){return part_6.status;}output.second=part_6.value;
return ReadStatus::Success;}
else if(tag.value==5u64){
output.kind=IdentityKind::ParameterStorage;
ReadValue part_7=fixed_value(input,position,8);if(part_7.status!=ReadStatus::Success){return part_7.status;}output.first=part_7.value;
return ReadStatus::Success;}
else if(tag.value==6u64){
output.kind=IdentityKind::ElementComponent;
ReadValue part_8=fixed_value(input,position,8);if(part_8.status!=ReadStatus::Success){return part_8.status;}output.first=part_8.value;
return ReadStatus::Success;}
else if(tag.value==7u64){
output.kind=IdentityKind::ElementParent;
ReadValue part_9=fixed_value(input,position,8);if(part_9.status!=ReadStatus::Success){return part_9.status;}output.first=part_9.value;
ReadValue part_10=fixed_value(input,position,8);if(part_10.status!=ReadStatus::Success){return part_10.status;}output.second=part_10.value;
return ReadStatus::Success;}
else if(tag.value==8u64){
output.kind=IdentityKind::DatasetContent;
ReadValue part_11=fixed_value(input,position,8);if(part_11.status!=ReadStatus::Success){return part_11.status;}output.first=part_11.value;
ReadValue part_12=fixed_value(input,position,8);if(part_12.status!=ReadStatus::Success){return part_12.status;}output.second=part_12.value;
ReadValue part_13=fixed_value(input,position,8);if(part_13.status!=ReadStatus::Success){return part_13.status;}output.third=part_13.value;
return ReadStatus::Success;}
else if(tag.value==9u64){
output.kind=IdentityKind::MemoryValue;
ReadValue part_14=fixed_value(input,position,8);if(part_14.status!=ReadStatus::Success){return part_14.status;}output.first=part_14.value;
ReadValue part_15=fixed_value(input,position,8);if(part_15.status!=ReadStatus::Success){return part_15.status;}output.second=part_15.value;
return ReadStatus::Success;}
else if(tag.value==10u64){
output.kind=IdentityKind::ElementIndex;
ReadValue part_16=fixed_value(input,position,8);if(part_16.status!=ReadStatus::Success){return part_16.status;}output.first=part_16.value;
return ReadStatus::Success;}
else if(tag.value==11u64){
output.kind=IdentityKind::LoopValue;
ReadValue part_17=fixed_value(input,position,8);if(part_17.status!=ReadStatus::Success){return part_17.status;}output.first=part_17.value;
ReadValue part_18=fixed_value(input,position,8);if(part_18.status!=ReadStatus::Success){return part_18.status;}output.second=part_18.value;
return ReadStatus::Success;}
else if(tag.value==12u64){
output.kind=IdentityKind::TaskResult;
ReadValue part_19=fixed_value(input,position,8);if(part_19.status!=ReadStatus::Success){return part_19.status;}output.first=part_19.value;
return ReadStatus::Success;}
else if(tag.value==13u64){
output.kind=IdentityKind::TaskCompletion;
ReadValue part_20=fixed_value(input,position,8);if(part_20.status!=ReadStatus::Success){return part_20.status;}output.first=part_20.value;
ReadValue part_21=fixed_value(input,position,8);if(part_21.status!=ReadStatus::Success){return part_21.status;}output.second=part_21.value;
return ReadStatus::Success;}
else if(tag.value==14u64){
output.kind=IdentityKind::TaskControl;
ReadValue part_22=fixed_value(input,position,8);if(part_22.status!=ReadStatus::Success){return part_22.status;}output.first=part_22.value;
return ReadStatus::Success;}
else if(tag.value==15u64){
output.kind=IdentityKind::TaskReturnSource;
ReadValue part_23=fixed_value(input,position,8);if(part_23.status!=ReadStatus::Success){return part_23.status;}output.first=part_23.value;
return ReadStatus::Success;}
else if(tag.value==16u64){
output.kind=IdentityKind::TaskWorkCompletion;
ReadValue part_24=fixed_value(input,position,4);if(part_24.status!=ReadStatus::Success){return part_24.status;}output.first=u64(u32(part_24.value));
ReadValue part_25=fixed_value(input,position,4);if(part_25.status!=ReadStatus::Success){return part_25.status;}output.second=u64(u32(part_25.value));
return ReadStatus::Success;}
return ReadStatus::Identity;
}
void numeric_write_operand(NumericOperand value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
if(value.kind==OperandKind::Value){word(0,output,append);
numeric_write_identity(value.identity,output,append);
}
else if(value.kind==OperandKind::Constant){word(1,output,append);
numeric_write_scalar(value.scalar,output,append);
wide(value.bits,output,append);
}
}
ReadStatus numeric_read_operand_payload(u64 tag,Bytes input,inout u64 position,inout NumericOperand output) on cpu {
if(tag==0u64){
output.kind=OperandKind::Value;
ReadStatus status_26=numeric_read_identity(input,position,output.identity);if(status_26!=ReadStatus::Success){return status_26;}
return ReadStatus::Success;}
else if(tag==1u64){
output.kind=OperandKind::Constant;
ReadStatus status_27=numeric_read_scalar(input,position,output.scalar);if(status_27!=ReadStatus::Success){return status_27;}
ReadValue part_28=fixed_value(input,position,8);if(part_28.status!=ReadStatus::Success){return part_28.status;}output.bits=part_28.value;
return ReadStatus::Success;}
return ReadStatus::Operand;
}
ReadStatus numeric_read_operand(Bytes input,inout u64 position,inout NumericOperand output) on cpu {
 ReadValue tag=fixed_value(input,position,4);
 if(tag.status!=ReadStatus::Success){return tag.status;}
 return numeric_read_operand_payload(tag.value,input,position,output);
}
struct OperandSelector { u32 kind; OperandKey operand; };
struct AffineSelector { u32 kind; IdentityKey base; u64 padding; array<u64,4> coefficients; };
struct BinaryExpression { u32 form; u8 operation; u8 scalar; OperandKey left; OperandKey right; };
struct SelectionExpression { u32 form; array<u64,10> selection; };
struct FloatingKey { IdentityKey source; array<u64,5> bounds; u8 scalar; u8 form; };
NumericOperand empty_operand() on cpu {
    return NumericOperand(OperandKind::Value,empty_key_identity(),BuiltinScalar::F32,0u64);
}
ReadValue read_numeric_tag(Bytes input,inout u64 position,u64 limit,ReadStatus invalid) on cpu {
    ReadValue tag = fixed_value(input,position,4);
    if (tag.status == ReadStatus::Success && tag.value > limit) { tag.status = invalid; }
    return tag;
}
extern "C" void numeric_write_identity_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    numeric_write_identity(capture_key_identity(source),output,append);
}
extern "C" ReadStatus numeric_read_identity_key(Bytes input,inout u64 position,address output) on cpu {
    return read_domain_identity(input,position,output);
}
extern "C" void numeric_write_operand_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    numeric_write_operand(capture_key_operand(source),output,append);
}
extern "C" ReadStatus numeric_read_operand_key(Bytes input,inout u64 position,address output) on cpu {
    NumericOperand value = empty_operand();
    ReadStatus status = numeric_read_operand(input,position,value);
    if (status == ReadStatus::Success) {
        OperandKey key = make_key_operand(value);
        RtlMoveMemory(output,address_of(key),40u64);
    }
    return status;
}
extern "C" void numeric_write_selection_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    u32 kind = unsafe_position<u32>(source);
    address operand = domain_at(source,8u64);
    if (kind == 0) {
        numeric_write_operand_key(operand,output,append);
        return;
    }
    word(kind+1,output,append);
    if (kind == 2) {
        NumericOperand value = capture_key_operand(operand);
        numeric_write_identity(value.identity,output,append);
        wide(value.kind == OperandKind::Value ? 1u64 : 0u64,output,append);
        wide(0u64,output,append);
        wide(value.bits,output,append);
        wide(0u64,output,append);
        return;
    }
    numeric_write_identity_key(operand,output,append);
    wide(unsafe_position<u64>(domain_at(source,48u64)),output,append);
    wide(unsafe_position<u64>(domain_at(source,56u64)),output,append);
    wide(unsafe_position<u64>(domain_at(source,64u64)),output,append);
    wide(unsafe_position<u64>(domain_at(source,72u64)),output,append);
}
extern "C" ReadStatus numeric_read_selection_key(Bytes input,inout u64 position,address output) on cpu {
    ReadValue tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if ((tag.value >> 1u64) != 1u64) {
        NumericOperand value = empty_operand();
        ReadStatus status = numeric_read_operand_payload(tag.value,input,position,value);
        if (status == ReadStatus::Success) {
            OperandSelector key = OperandSelector(0,make_key_operand(value));
            RtlMoveMemory(output,address_of(key),48u64);
        }
        return status;
    }
    NumericIdentity base = empty_key_identity();
    ReadStatus status = numeric_read_identity(input,position,base);
    if (status != ReadStatus::Success) { return status; }
    array<u64,4> terms = array<u64,4>(0u64,0u64,0u64,0u64);
    u32 index = 0;
    while (index < 4) {
        ReadValue part = fixed_value(input,position,8);
        if (part.status != ReadStatus::Success) { return part.status; }
        terms[index] = part.value;
        index += 1;
    }
    if (tag.value == 3u64) {
        NumericOperand value = empty_operand();
        if (terms[0] == 0u64 && terms[1] == 0u64) {
            value.kind = OperandKind::Constant;
            value.scalar = BuiltinScalar::U32;
            value.bits = terms[2];
        } else {
            value.identity = base;
        }
        OperandSelector key = OperandSelector(2,make_key_operand(value));
        RtlMoveMemory(output,address_of(key),48u64);
    } else {
        AffineSelector key = AffineSelector(1,make_key_identity(base),0u64,terms);
        RtlMoveMemory(output,address_of(key),80u64);
    }
    return ReadStatus::Success;
}
extern "C" void numeric_write_integer_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    word(u32(unsafe_position<u8>(source)),output,append);
}
ReadStatus read_numeric_byte(Bytes input,inout u64 position,address output,u64 limit,ReadStatus invalid) on cpu {
    ReadValue tag = read_numeric_tag(input,position,limit,invalid);
    if (tag.status == ReadStatus::Success) { unsafe_position<u8>(output) = u8(tag.value); }
    return tag.status;
}
extern "C" ReadStatus numeric_read_integer_key(Bytes input,inout u64 position,address output) on cpu {
    return read_numeric_byte(input,position,output,9u64,ReadStatus::IntegerOperation);
}
extern "C" void numeric_write_expression_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    u32 form = unsafe_position<u32>(source);
    word(form,output,append);
    if (form == 1) {
        numeric_write_selection_key(domain_at(source,8u64),output,append);
        return;
    }
    numeric_write_integer_key(domain_at(source,4u64),output,append);
    numeric_write_scalar(fact_scalar_tag(domain_at(source,5u64)),output,append);
    numeric_write_operand_key(domain_at(source,8u64),output,append);
    numeric_write_operand_key(domain_at(source,48u64),output,append);
}
extern "C" ReadStatus numeric_read_expression_key(Bytes input,inout u64 position,address output) on cpu {
    ReadValue form = read_numeric_tag(input,position,1u64,ReadStatus::IntegerExpression);
    if (form.status != ReadStatus::Success) { return form.status; }
    if (form.value == 1u64) {
        SelectionExpression key = SelectionExpression(1,
            array<u64,10>(0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64));
        ReadStatus status = numeric_read_selection_key(input,position,address_of(key.selection[0]));
        if (status == ReadStatus::Success) { RtlMoveMemory(output,address_of(key),88u64); }
        return status;
    }
    ReadValue operation = read_numeric_tag(input,position,9u64,ReadStatus::IntegerOperation);
    if (operation.status != ReadStatus::Success) { return operation.status; }
    BuiltinScalar scalar = BuiltinScalar::F32;
    ReadStatus status = numeric_read_scalar(input,position,scalar);
    if (status != ReadStatus::Success) { return status; }
    NumericOperand left = empty_operand();
    status = numeric_read_operand(input,position,left);
    if (status != ReadStatus::Success) { return status; }
    NumericOperand right = empty_operand();
    status = numeric_read_operand(input,position,right);
    if (status != ReadStatus::Success) { return status; }
    BinaryExpression key = BinaryExpression(0,u8(operation.value),u8(u32(scalar)),make_key_operand(left),make_key_operand(right));
    RtlMoveMemory(output,address_of(key),88u64);
    return ReadStatus::Success;
}
extern "C" void numeric_write_comparison_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    numeric_write_integer_key(source,output,append);
}
extern "C" ReadStatus numeric_read_comparison_key(Bytes input,inout u64 position,address output) on cpu {
    return read_numeric_byte(input,position,output,5u64,ReadStatus::Comparison);
}
extern "C" void numeric_write_floating_form_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    numeric_write_integer_key(source,output,append);
}
extern "C" ReadStatus numeric_read_floating_form_key(Bytes input,inout u64 position,address output) on cpu {
    return read_numeric_byte(input,position,output,1u64,ReadStatus::FloatingForm);
}
extern "C" void numeric_write_floating_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    numeric_write_identity_key(source,output,append);
    u64 offset = 32u64;
    while (offset < 72u64) {
        wide(unsafe_position<u64>(domain_at(source,offset)),output,append);
        offset += 8u64;
    }
    numeric_write_scalar(fact_scalar_tag(domain_at(source,72u64)),output,append);
    numeric_write_floating_form_key(domain_at(source,73u64),output,append);
}
extern "C" ReadStatus numeric_read_floating_key(Bytes input,inout u64 position,address output) on cpu {
    NumericIdentity source = empty_key_identity();
    ReadStatus status = numeric_read_identity(input,position,source);
    if (status != ReadStatus::Success) { return status; }
    array<u64,5> bounds = array<u64,5>(0u64,0u64,0u64,0u64,0u64);
    u32 index = 0;
    while (index < 5) {
        ReadValue bits = fixed_value(input,position,8);
        if (bits.status != ReadStatus::Success) { return bits.status; }
        bounds[index] = bits.value;
        index += 1;
    }
    BuiltinScalar scalar = BuiltinScalar::F32;
    status = numeric_read_scalar(input,position,scalar);
    if (status != ReadStatus::Success) { return status; }
    ReadValue form = read_numeric_tag(input,position,1u64,ReadStatus::FloatingForm);
    if (form.status != ReadStatus::Success) { return form.status; }
    FloatingKey key = FloatingKey(make_key_identity(source),bounds,u8(u32(scalar)),u8(form.value));
    RtlMoveMemory(output,address_of(key),80u64);
    return ReadStatus::Success;
}
struct DomainKey { DomainKind kind; u32 compact; array<u64,12> payload; };
extern "C" void RtlMoveMemory(address output, address input, u64 bytes) on cpu from "KERNEL32.dll";
address domain_at(address source, u64 offset) on cpu {
    return unsafe_address(address_bits(source) + offset);
}
u32 domain_wire_tag(DomainKind kind) on cpu {
    if (kind == DomainKind::Lower) { return 15; }
    if (kind == DomainKind::Room) { return 10; }
    if (kind == DomainKind::Sum) { return 11; }
    if (kind == DomainKind::Shifted) { return 12; }
    if (kind == DomainKind::Computed) { return 14; }
    return u32(kind);
}
DomainKind domain_physical_tag(u32 tag) on cpu {
    if (tag == 15) { return DomainKind::Lower; }
    if (tag == 10) { return DomainKind::Room; }
    if (tag == 11) { return DomainKind::Sum; }
    if (tag == 12) { return DomainKind::Shifted; }
    if (tag == 14) { return DomainKind::Computed; }
    return unsafe_position<DomainKind>(address_of(tag));
}
extern "C" void numeric_write_domain(address source,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    DomainKind kind = unsafe_position<DomainKind>(source);
    word(domain_wire_tag(kind),output,append);
    address first = domain_at(source,8u64);
    if (kind == DomainKind::Tile || kind == DomainKind::TileLength) { return; }
    if (kind == DomainKind::Data || kind == DomainKind::DataLength) {
        wide(unsafe_position<u64>(first),output,append);
        return;
    }
    if (kind == DomainKind::Fixed) {
        word(unsafe_position<u32>(domain_at(source,4u64)),output,append);
        return;
    }
    if (kind == DomainKind::Computed) {
        numeric_write_expression_key(first,output,append);
        return;
    }
    if (kind == DomainKind::Floating) {
        numeric_write_floating_key(first,output,append);
        return;
    }
    if (kind == DomainKind::KnownBits) {
        numeric_write_scalar(fact_scalar_tag(domain_at(source,4u64)),output,append);
        wide(unsafe_position<u64>(first),output,append);
        wide(unsafe_position<u64>(domain_at(source,16u64)),output,append);
        return;
    }

    numeric_write_identity(capture_key_identity(first),output,append);
    if (kind == DomainKind::View || kind == DomainKind::ViewLength) {
        numeric_write_identity(capture_key_identity(domain_at(source,40u64)),output,append);
        numeric_write_identity(capture_key_identity(domain_at(source,72u64)),output,append);
    } else if (kind == DomainKind::Sum || kind == DomainKind::Shifted) {
        numeric_write_identity(capture_key_identity(domain_at(source,40u64)),output,append);
        if (kind == DomainKind::Shifted) {
            word(unsafe_position<u32>(domain_at(source,72u64)),output,append);
        }
    } else if (kind == DomainKind::Upper || kind == DomainKind::Lower || kind == DomainKind::Offset) {
        word(unsafe_position<u32>(domain_at(source,40u64)),output,append);
    } else if (kind == DomainKind::CommonRange) {
        numeric_write_scalar(fact_scalar_tag(domain_at(source,40u64)),output,append);
        numeric_write_scalar(fact_scalar_tag(domain_at(source,41u64)),output,append);
        numeric_write_scalar(fact_scalar_tag(domain_at(source,42u64)),output,append);
        numeric_write_scalar(fact_scalar_tag(domain_at(source,43u64)),output,append);
    }
}
NumericIdentity empty_key_identity() on cpu {
    return NumericIdentity(IdentityKind::Register,0u64,0u64,0u64);
}
DomainKey empty_domain_key() on cpu {
    return DomainKey(DomainKind::Tile,0,
        array<u64,12>(0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64));
}
ReadStatus read_domain_identity(Bytes input, inout u64 position, address output) on cpu {
    NumericIdentity value = empty_key_identity();
    ReadStatus status = numeric_read_identity(input,position,value);
    if (status == ReadStatus::Success) {
        IdentityKey key = make_key_identity(value);
        RtlMoveMemory(output,address_of(key),32u64);
    }
    return status;
}
ReadStatus read_domain_key(Bytes input,inout u64 position,inout DomainKey output) on cpu {
    ReadValue tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 18u64) { return ReadStatus::IndexDomain; }

    DomainKind kind = domain_physical_tag(u32(tag.value));
    output.kind = kind;
    if (kind == DomainKind::Tile || kind == DomainKind::TileLength) { return ReadStatus::Success; }
    if (kind == DomainKind::Data || kind == DomainKind::DataLength) {
        ReadValue ordinal = fixed_value(input,position,8);
        if (ordinal.status != ReadStatus::Success) { return ordinal.status; }
        output.payload[0] = ordinal.value;
        return ReadStatus::Success;
    }
    if (kind == DomainKind::Fixed) {
        ReadValue count = fixed_value(input,position,4);
        if (count.status != ReadStatus::Success) { return count.status; }
        output.compact = u32(count.value);
        return ReadStatus::Success;
    }
    if (kind == DomainKind::Computed) {
        return numeric_read_expression_key(input,position,address_of(output.payload[0]));
    }
    if (kind == DomainKind::Floating) {
        return numeric_read_floating_key(input,position,address_of(output.payload[0]));
    }
    if (kind == DomainKind::KnownBits) {
        BuiltinScalar scalar = BuiltinScalar::F32;
        ReadStatus status = numeric_read_scalar(input,position,scalar);
        if (status != ReadStatus::Success) { return status; }
        ReadValue mask = fixed_value(input,position,8);
        if (mask.status != ReadStatus::Success) { return mask.status; }
        ReadValue bits = fixed_value(input,position,8);
        if (bits.status != ReadStatus::Success) { return bits.status; }
        output.compact = u32(scalar);
        output.payload[0] = mask.value;
        output.payload[1] = bits.value;
        return ReadStatus::Success;
    }

    ReadStatus status = read_domain_identity(input,position,address_of(output.payload[0]));
    if (status != ReadStatus::Success) { return status; }
    if (kind == DomainKind::View || kind == DomainKind::ViewLength) {
        status = read_domain_identity(input,position,address_of(output.payload[4]));
        if (status != ReadStatus::Success) { return status; }
        return read_domain_identity(input,position,address_of(output.payload[8]));
    }
    if (kind == DomainKind::Sum || kind == DomainKind::Shifted) {
        status = read_domain_identity(input,position,address_of(output.payload[4]));
        if (status != ReadStatus::Success) { return status; }
        if (kind == DomainKind::Shifted) {
            ReadValue distance = fixed_value(input,position,4);
            if (distance.status != ReadStatus::Success) { return distance.status; }
            output.payload[8] = distance.value;
        }
    } else if (kind == DomainKind::Upper || kind == DomainKind::Lower || kind == DomainKind::Offset) {
        ReadValue distance = fixed_value(input,position,4);
        if (distance.status != ReadStatus::Success) { return distance.status; }
        output.payload[4] = distance.value;
    } else if (kind == DomainKind::CommonRange) {
        u64 scalars = 0u64;
        u64 shift = 0u64;
        while (shift < 32u64) {
            BuiltinScalar scalar = BuiltinScalar::F32;
            status = numeric_read_scalar(input,position,scalar);
            if (status != ReadStatus::Success) { return status; }
            scalars |= u64(u32(scalar)) << shift;
            shift += 8u64;
        }
        output.payload[4] = scalars;
    }
    return ReadStatus::Success;
}
extern "C" ReadStatus numeric_read_domain(Bytes input,inout u64 position,address output) on cpu {
    DomainKey key = empty_domain_key();
    ReadStatus status = read_domain_key(input,position,key);
    if (status == ReadStatus::Success) { RtlMoveMemory(output,address_of(key),104u64); }
    return status;
}
void numeric_write_predicate(NumericPredicate value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
word(u32(value.operation),output,append);
numeric_write_scalar(value.scalar,output,append);
numeric_write_operand(value.left,output,append);
numeric_write_operand(value.right,output,append);
}
ReadStatus numeric_read_predicate(Bytes input,inout u64 position,inout NumericPredicate output) on cpu {
ReadValue comparison = read_numeric_tag(input,position,5u64,ReadStatus::Comparison);
if (comparison.status != ReadStatus::Success) { return comparison.status; }
u32 op_code = u32(comparison.value);
output.operation = unsafe_position<ComparisonKind>(address_of(op_code));
ReadStatus status_75=numeric_read_scalar(input,position,output.scalar);if(status_75!=ReadStatus::Success){return status_75;}
ReadStatus status_76=numeric_read_operand(input,position,output.left);if(status_76!=ReadStatus::Success){return status_76;}
ReadStatus status_77=numeric_read_operand(input,position,output.right);if(status_77!=ReadStatus::Success){return status_77;}
return ReadStatus::Success;
}
extern "C" void numeric_write_predicate_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    numeric_write_predicate(capture_key_predicate(source),output,append);
}
extern "C" ReadStatus numeric_read_predicate_key(Bytes input,inout u64 position,address output) on cpu {
    NumericOperand operand = empty_operand();
    NumericPredicate value = NumericPredicate(ComparisonKind::Equal,BuiltinScalar::F32,operand,operand);
    ReadStatus status = numeric_read_predicate(input,position,value);
    if (status == ReadStatus::Success) {
        PredicateKey key = make_key_predicate(value);
        RtlMoveMemory(output,address_of(key),88u64);
    }
    return status;
}
extern "C" void numeric_write_fact(address source,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    FactView value = read_fact_fields(source);
    word(u32(value.kind),output,append);
    if (value.kind == FactKind::Predicate) {
        numeric_write_predicate(capture_key_predicate(value.payload),output,append);
        byte(u8(value.flag),output,append);
        return;
    }

    numeric_write_identity(capture_key_identity(value.first),output,append);
    if (value.kind == FactKind::Equal || value.kind == FactKind::NotEqual || value.kind == FactKind::Below) {
        numeric_write_identity(capture_key_identity(value.second),output,append);
        if (value.kind == FactKind::Below) {
            byte(u8(value.flag),output,append);
            numeric_write_scalar(fact_scalar_tag(value.scalar),output,append);
        }
    } else if (value.kind == FactKind::Index || value.kind == FactKind::Outside) {
        numeric_write_domain(value.payload,output,append);
    } else if (value.kind == FactKind::Minimum || value.kind == FactKind::Maximum) {
        numeric_write_scalar(fact_scalar_tag(value.scalar),output,append);
        wide(value.value,output,append);
    } else if (value.kind == FactKind::Boolean) {
        byte(u8(value.flag),output,append);
    }
}
ReadStatus read_fact_predicate(Bytes input, inout u64 position, address output) on cpu {
    NumericOperand empty = NumericOperand(OperandKind::Value,empty_key_identity(),BuiltinScalar::F32,0u64);
    NumericPredicate predicate = NumericPredicate(ComparisonKind::Equal,BuiltinScalar::F32,empty,empty);
    ReadStatus status = numeric_read_predicate(input,position,predicate);
    if (status != ReadStatus::Success) { return status; }
    ReadValue truth = read_boolean(input,position);
    if (truth.status != ReadStatus::Success) { return truth.status; }

    PredicateKey key = make_key_predicate(predicate);
    address payload = address_of(key);
    materialize_fact(FactView(1,FactKind::Predicate,address(),address(),payload,address(),
        0u64,0u64,u32(truth.value),0),output);
    return ReadStatus::Success;
}
extern "C" ReadStatus numeric_read_fact(Bytes input,inout u64 position,address output) on cpu {
    ReadValue tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > u64(u32(FactKind::Predicate))) { return ReadStatus::Fact; }
    u32 code = u32(tag.value);
    FactKind kind = unsafe_position<FactKind>(address_of(code));
    if (kind == FactKind::Predicate) { return read_fact_predicate(input,position,output); }

    NumericIdentity identity = empty_key_identity();
    ReadStatus status = numeric_read_identity(input,position,identity);
    if (status != ReadStatus::Success) { return status; }
    IdentityKey key = make_key_identity(identity);
    address first = address_of(key);
    FactView view = FactView(1,kind,first,address(),address(),address(),0u64,0u64,0,0);

    if (kind == FactKind::Index || kind == FactKind::Outside) {
        DomainKey domain = empty_domain_key();
        view.payload = address_of(domain);
        status = read_domain_key(input,position,domain);
        if (status != ReadStatus::Success) { return status; }
        materialize_fact(view,output);
        return ReadStatus::Success;
    }

    BuiltinScalar scalar = BuiltinScalar::F32;
    u8 scalar_code = u8(0);
    if (kind == FactKind::Equal || kind == FactKind::NotEqual || kind == FactKind::Below) {
        NumericIdentity second = empty_key_identity();
        status = numeric_read_identity(input,position,second);
        if (status != ReadStatus::Success) { return status; }
        if (kind == FactKind::Below) {
            ReadValue truth = read_boolean(input,position);
            if (truth.status != ReadStatus::Success) { return truth.status; }
            view.flag = u32(truth.value);
            status = numeric_read_scalar(input,position,scalar);
            if (status != ReadStatus::Success) { return status; }
            scalar_code = u8(u32(scalar));
            view.scalar = address_of(scalar_code);
        }
        IdentityKey other = make_key_identity(second);
        view.second = address_of(other);
        materialize_fact(view,output);
        return ReadStatus::Success;
    }

    if (kind == FactKind::Boolean) {
        ReadValue truth = read_boolean(input,position);
        if (truth.status != ReadStatus::Success) { return truth.status; }
        view.flag = u32(truth.value);
    } else if (kind == FactKind::Minimum || kind == FactKind::Maximum) {
        status = numeric_read_scalar(input,position,scalar);
        if (status != ReadStatus::Success) { return status; }
        ReadValue bits = fixed_value(input,position,8);
        if (bits.status != ReadStatus::Success) { return bits.status; }
        scalar_code = u8(u32(scalar));
        view.scalar = address_of(scalar_code);
        view.value = bits.value;
    }
    materialize_fact(view,output);
    return ReadStatus::Success;
}
extern "C" void numeric_write_ranges(address intervals,u64 count,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    wide(count,output,append);
    u64 index = 0u64;
    while (index < count) {
        BitRange value = proof_range_record(intervals,index);
        wide(value.lower,output,append);
        wide(value.upper,output,append);
        index += 1u64;
    }
}
extern "C" ReadStatus numeric_read_ranges(Bytes input,inout u64 position,address output) on cpu {
    ReadValue count = fixed_value(input,position,8);
    if (count.status != ReadStatus::Success) { return count.status; }
    u64 index = 0u64;
    while (index < count.value) {
        ReadValue lower = fixed_value(input,position,8);
        if (lower.status != ReadStatus::Success) { return lower.status; }
        ReadValue upper = fixed_value(input,position,8);
        if (upper.status != ReadStatus::Success) { return upper.status; }
        proof_range_push_ends(output,lower.value,upper.value);
        index += 1u64;
    }
    return ReadStatus::Success;
}
struct ContractDescriptions { OrderedTree scalars; OrderedTree lengths; };
struct ContractNormalizer {
    ContractDescriptions descriptions;
    OrderedTree decisions;
    ContractOperationMemo operations;
    ContractClauseMemo memo;
};
extern "C" void start_contract_normalizer(address owner) on cpu {
    OrderedTree empty_tree=OrderedTree(address(),0u64,0u64,0u64);
    IdentityTable empty_table=IdentityTable(address(),0u64,0u64);
    unsafe_position<ContractNormalizer>(owner)=ContractNormalizer(
        ContractDescriptions(empty_tree,empty_tree),empty_tree,
        ContractOperationMemo(address(),0u64,0u64),ContractClauseMemo(empty_table,empty_table,empty_table));
    start_contract_clause_memo(address_of(unsafe_position<ContractNormalizer>(owner).memo));
}
extern "C" void drop_contract_normalizer(address owner) on cpu {
    fact_tree_clear(address_of(unsafe_position<ContractNormalizer>(owner).descriptions.scalars));
    fact_tree_clear(address_of(unsafe_position<ContractNormalizer>(owner).descriptions.lengths));
    drop_contract_decisions(address_of(unsafe_position<ContractNormalizer>(owner).decisions));
    drop_contract_operations(address_of(unsafe_position<ContractNormalizer>(owner).operations));
    drop_contract_clause_memo(address_of(unsafe_position<ContractNormalizer>(owner).memo));
}
struct DescribedScalar { IdentityKey identity; u8 value; bool ambiguous; };
struct DescribedScalarRow { OrderedNode links; DescribedScalar description; };
struct DescribedLength { IdentityKey identity; IdentityKey length; };
struct DescribedLengthRow { OrderedNode links; DescribedLength description; };
extern "C" void describe_contract_scalar(address owner,u64 register,address scalar) on cpu {
    let tree=address_of(unsafe_position<ContractDescriptions>(owner).scalars);
    IdentityKey key=make_key_identity(NumericIdentity(IdentityKind::Register,register,0u64,0u64));
    u8 value=unsafe_position<u8>(scalar);
    let place=ordered_tree_seek(tree,size_of<DescribedScalarRow>(),address_of(key),c_function(order_identity));
    if(place.entry==address()){
        let entry=ordered_tree_insert_slot(tree,size_of<DescribedScalarRow>(),place.parent,place.order);
        unsafe_position<DescribedScalar>(entry)=DescribedScalar(key,value,false);
    }else if(unsafe_position<DescribedScalar>(place.entry).value!=value){
        unsafe_position<DescribedScalar>(place.entry).ambiguous=true;
    }
}
void describe_contract_keys(address owner,IdentityKey root,IdentityKey length) on cpu {
    let tree=address_of(unsafe_position<ContractDescriptions>(owner).lengths);
    let place=ordered_tree_seek(tree,size_of<DescribedLengthRow>(),address_of(root),c_function(order_identity));
    if(place.entry==address()){
        let entry=ordered_tree_insert_slot(tree,size_of<DescribedLengthRow>(),place.parent,place.order);
        unsafe_position<DescribedLength>(entry)=DescribedLength(root,length);
    }
}
extern "C" void describe_contract_length(address owner,address root,address length) on cpu {
    describe_contract_keys(owner,make_key_identity(capture_key_identity(root)),
        make_key_identity(capture_key_identity(length)));
}
extern "C" void describe_contract_input(address owner,u64 root,u64 length) on cpu {
    describe_contract_keys(owner,make_key_identity(NumericIdentity(IdentityKind::Register,root,0u64,0u64)),
        make_key_identity(NumericIdentity(IdentityKind::Register,length,0u64,0u64)));
}
address described_contract_scalar(address owner,address identity) on cpu {
    let tree=address_of(unsafe_position<ContractDescriptions>(owner).scalars);
    let place=ordered_tree_seek(tree,size_of<DescribedScalarRow>(),identity,c_function(order_identity));
    if(place.entry==address() || unsafe_position<DescribedScalar>(place.entry).ambiguous){return address();}
    return address_of(unsafe_position<DescribedScalar>(place.entry).value);
}
extern "C" address described_contract_integer(address owner,address identity,address unsigned32) on cpu {
    IdentityKind kind=unsafe_position<IdentityKind>(identity);
    if(kind==IdentityKind::DataLength || kind==IdentityKind::TileLength){return unsigned32;}
    address scalar=described_contract_scalar(owner,identity);
    if(scalar!=address() && inspect_fact_scalar(scalar).kind<2){return scalar;}
    return address();
}
extern "C" u32 described_contract_boolean(address owner,address identity) on cpu {
    address scalar=described_contract_scalar(owner,identity);
    return scalar!=address() && inspect_fact_scalar(scalar).kind==3 ? 1 : 0;
}
extern "C" address described_contract_length(address owner,address identity) on cpu {
    let tree=address_of(unsafe_position<ContractDescriptions>(owner).lengths);
    let place=ordered_tree_seek(tree,size_of<DescribedLengthRow>(),identity,c_function(order_identity));
    if(place.entry==address()){return address();}
    return address_of(unsafe_position<DescribedLength>(place.entry).length);
}
extern "C" void normalize_public_initialization(PublicInitializationSpan values,address normal,
    PublicInitializationHost host) on cpu
    requires nonzero(host.origin)
    requires nonzero(host.borrow) requires nonzero(host.condition) {
    usize index=0u64;
    while(index<values.count){
        address entry=unsafe_address(address_bits(values.data)+index*values.stride);
        address payload=unsafe_address(address_bits(entry)+values.payload);
        if(unsafe_position<u32>(entry)==0){
            host.origin(normal,payload);
        }else{
            host.borrow(normal,payload);
        }
        host.condition(normal,unsafe_address(address_bits(entry)+values.when));
        index+=1u64;
    }
}
extern "C" void write_origin_list(address list,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let row=unsafe_position<OrderedTree>(list);
    wide(row.count,output,append);
    usize index=0u64;
    while(index<row.count){
        numeric_write_identity_key(origin_list_entry(list,index),output,append);
        index+=1u64;
    }
}
extern "C" ReadStatus read_origin_list(Bytes input,inout u64 position,address list) on cpu {
    let count=fixed_value(input,position,8);
    if(count.status!=ReadStatus::Success){return count.status;}
    usize index=0u64;
    while(index<count.value){
        IdentityKey identity=IdentityKey(IdentityKind::Register,0,0u64,0u64,0u64);
        let status=numeric_read_identity_key(input,position,address_of(identity));
        if(status!=ReadStatus::Success){return status;}
        origin_list_insert(list,unsafe_position<OrderedTree>(list).count,address_of(identity));
        index+=1u64;
    }
    return ReadStatus::Success;
}
extern "C" void write_origin_rows(address rows,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let count=unsafe_position<OrderedTree>(rows).count;
    wide(count,output,append);
    usize index=0u64;
    while(index<count){
        write_origin_list(origin_row(rows,index),output,append);
        index+=1u64;
    }
}
extern "C" ReadStatus read_origin_rows(Bytes input,inout u64 position,address rows) on cpu {
    let count=fixed_value(input,position,8);
    if(count.status!=ReadStatus::Success){return count.status;}
    usize index=0u64;
    while(index<count.value){
        OrderedTree row=OrderedTree(address(),0u64,0u64,0u64);
        let status=read_origin_list(input,position,address_of(row));
        if(status!=ReadStatus::Success){
            fact_tree_clear(address_of(row));
            return status;
        }
        origin_rows_push(rows,address_of(row));
        index+=1u64;
    }
    return ReadStatus::Success;
}
