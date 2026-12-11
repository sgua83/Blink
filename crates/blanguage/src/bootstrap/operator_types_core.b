module bootstrap.operator_types_core;
import bootstrap.scalar_values;
import codec.builtin_type;
import codec.type_layout;

Plan decision(u32 status) on cpu {return Plan(status,0,0,0,0,0,0,0u64,0u64,0u64,0u64);}
bool floating(u32 scalar) on cpu {return scalar==0||scalar==6;}
bool signed_integer(u32 scalar) on cpu {return scalar==2||scalar==5||scalar==8||scalar==10;}
bool has(Operand value,u32 flag) on cpu {return (value.flags&flag)!=0;}
bool is_builtin_vector(Operand value,u32 scalar,u64 count) on cpu {
    return has(value,1024)&&value.scalar==scalar&&value.components==count;
}
u32 component_scalar(ComponentSlice slice,usize index) on cpu {
    return u32(unsafe_position<u8>(unsafe_address(address_bits(slice.data)+u64(index)*u64(slice.stride)+u64(slice.scalar_offset))));
}
u32 component_offset(ComponentSlice slice,usize index) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(slice.data)+u64(index)*u64(slice.stride)+u64(slice.byte_offset)));
}
usize slice_usize(UsizeSlice slice,usize index) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(slice.data)+u64(index)*size_of<usize>()));
}
u32 operation(address bytes,u64 length) on cpu {
    if(length==1u64){
        u8 first=unsafe_position<u8>(bytes);
        if(first==43){return 1;}if(first==45){return 2;}if(first==42){return 3;}
        if(first==47){return 4;}if(first==37){return 5;}if(first==38){return 12;}
        if(first==124){return 13;}if(first==94){return 14;}if(first==126){return 17;}
        if(first==33){return 18;}if(first==60){return 8;}if(first==62){return 9;}
    }
    if(length==2u64){
        u8 first=unsafe_position<u8>(bytes);
        u8 second=unsafe_position<u8>(unsafe_address(address_bits(bytes)+1u64));
        if(second==61){
            if(first==61){return 6;}if(first==33){return 7;}
            if(first==60){return 10;}if(first==62){return 11;}
        }
        if(first==60&&second==60){return 15;}
        if(first==62&&second==62){return 16;}
    }
    return 0;
}
Plan matrix_type(u32 op,Operand a,bool a_literal,Operand b,bool b_literal) on cpu {
    Plan result=decision(0);
    if(has(a,128)&&has(b,128)){
        if((op==1||op==2)&&a.rows==b.rows&&a.columns==b.columns){
            result.kind=3;result.count=a.rows*a.columns;return result;
        }
        if(op==3&&a.columns==b.rows){
            result.kind=4;result.rows=a.rows;result.inner=a.columns;result.columns=b.columns;return result;
        }
        return decision(2373);
    }
    if(has(a,128)){
        bool cast=b_literal&&b.components==1u64&&has(b,256);
        bool scalar=is_builtin_vector(b,0,1u64)||cast;
        if(scalar&&(op==3||op==4)){
            result.kind=5;result.count=a.rows*a.columns;result.cast_right=cast ? 1 : 0;return result;
        }
        if(op==3&&is_builtin_vector(b,0,a.columns)){
            result.kind=7;result.rows=a.rows;result.columns=a.columns;return result;
        }
        return decision(2371);
    }
    if(has(b,128)){
        bool cast=a_literal&&a.components==1u64&&has(a,256);
        bool scalar=is_builtin_vector(a,0,1u64)||cast;
        if(op==3&&scalar){
            result.kind=6;result.count=b.rows*b.columns;result.cast_left=cast ? 1 : 0;return result;
        }
        if(op==3&&is_builtin_vector(a,0,b.rows)){
            result.kind=8;result.rows=b.rows;result.columns=b.columns;return result;
        }
        return decision(2372);
    }
    return decision(2373);
}
u32 binary_instruction(u32 op,u32 scalar) on cpu {
    if(op==1){return floating(scalar) ? 1 : 5;}
    if(op==2){return floating(scalar) ? 2 : 6;}
    if(op==3){return floating(scalar) ? 3 : 7;}
    if(op==4&&floating(scalar)){return 4;}
    if(op>=6&&op<=11){return op+2;}
    if(op>=12&&op<=15){return op+2;}
    if(op==16){return signed_integer(scalar) ? 19 : 18;}
    return 0;
}
extern "C" Plan impl_numeric(Operand a,bool a_literal,Operand b,bool b_literal) on cpu {
    Plan result=decision(0);
    if(a.scalar==b.scalar){result.scalar=a.scalar;}
    else if(a_literal&&b_literal){
        result.scalar=a.scalar==0||b.scalar==0 ? 0 : 2;
        result.cast_left=1;result.cast_right=1;
    }
    else if(a_literal&&b.scalar!=3){result.scalar=b.scalar;result.cast_left=1;}
    else if(b_literal&&a.scalar!=3){result.scalar=a.scalar;result.cast_right=1;}
    else {return decision(148);}
    if(a.components!=b.components&&a.components!=1u64&&b.components!=1u64){return decision(149);}
    result.count=a.components>b.components ? a.components : b.components;
    return result;
}
extern "C" Plan impl_binary(address bytes,u64 length,Operand a,bool a_literal,Operand b,bool b_literal,u32 same) on cpu {
    u32 op=operation(bytes,length);
    if(has(a,7)||has(b,7)){
        if(same==0){return decision(124);}
        if(op!=6&&op!=7){
            if(has(a,1)){return decision(1471);}
            if(has(a,2)){return decision(1472);}
            return decision(1473);
        }
        Plan result=decision(0);result.kind=has(a,4) ? 2 : 1;result.scalar=3;result.count=1u64;return result;
    }
    if(has(a,8)||has(b,8)){return decision(269);}
    bool comparison=op>=6&&op<=11;
    if(has(a,16)||has(b,16)){
        if(same==0){return decision(124);}
        if(!comparison){return decision(268);}
    }
    if(has(a,128)||has(b,128)){
        Plan result=matrix_type(op,a,a_literal,b,b_literal);
        result.operation=binary_instruction(op,0);
        return result;
    }
    if(a.components==0u64||b.components==0u64||has(a,96)||has(b,96)
        ||has(a,512)||has(b,512)){return decision(1474);}
    Plan result=impl_numeric(a,a_literal,b,b_literal);
    if(result.status!=0){return result;}
    if(result.scalar==3&&op!=6&&op!=7){return decision(150);}
    if(floating(result.scalar)&&(op==5||(op>=12&&op<=16))){return decision(151);}
    result.comparison=comparison ? 1 : 0;
    if((op==4||op==5)&&!floating(result.scalar)){return result;}
    result.operation=binary_instruction(op,result.scalar);
    if(result.operation==0){return decision(178);}
    return result;
}
extern "C" Plan impl_unary(address bytes,u64 length,Operand value) on cpu {
    u32 op=operation(bytes,length);
    if(op==18){if(!is_builtin_vector(value,3,1u64)){return decision(124);}}
    else if(!has(value,256)&&!((op==1||op==2)&&has(value,128))){return decision(146);}
    Plan result=decision(0);
    if(op==1){return result;}
    if(op==2){
        result.operation=floating(value.scalar) ? 1 : (signed_integer(value.scalar) ? 2 : 3);
        return result;
    }
    if(op==18){result.operation=4;return result;}
    if(op==17&&!floating(value.scalar)){result.operation=5;return result;}
    return decision(177);
}
MathShape impl_floating_math(address args,usize count) on cpu {
    MathShape result=MathShape(0,0,0u64);
    usize index=0u64;
    while(index<count){
        MathArg arg=unsafe_position<MathArg>(unsafe_address(address_bits(args)+u64(index)*size_of<MathArg>()));
        if(index==0u64){result.scalar=arg.scalar;}
        if(!floating(arg.scalar)||arg.scalar!=result.scalar){result.status=154;return result;}
        if(arg.width>result.width){result.width=arg.width;}
        index+=1u64;
    }
    index=0u64;
    while(index<count){
        MathArg arg=unsafe_position<MathArg>(unsafe_address(address_bits(args)+u64(index)*size_of<MathArg>()));
        if(arg.width!=1u64&&arg.width!=result.width){result.status=154;return result;}
        index+=1u64;
    }
    return result;
}
