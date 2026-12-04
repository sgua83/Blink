module blink.unicode_scalar;
bool is_scalar(u32 value) on cpu {
    return value<=0x10ffff&&(value<0xd800||value>0xdfff);
}
Utf8Units utf8_units(u32 value) on cpu {
    if(value<0x80){return Utf8Units(1,value);}
    if(value<0x800){return Utf8Units(2,(0xc0|(value>>6))|((0x80|(value&0x3f))<<8));}
    if(value<0x10000){return Utf8Units(3,(0xe0|(value>>12))|((0x80|((value>>6)&0x3f))<<8)|((0x80|(value&0x3f))<<16));}
    return Utf8Units(4,(0xf0|(value>>18))|((0x80|((value>>12)&0x3f))<<8)|((0x80|((value>>6)&0x3f))<<16)|((0x80|(value&0x3f))<<24));
}

bool utf8_continuation(u32 byte) on cpu { return byte>=0x80 && byte<=0xbf; }

Utf8Prefix utf8_prefix(u32 first,u32 second,u32 third,u32 fourth,u64 available) on cpu {
    if(first<0x80){return Utf8Prefix(first,1,Utf8Issue::None);}
    if(first<0xc2||first>0xf4){return Utf8Prefix(0,1,Utf8Issue::InvalidLead);}
    if(available<2u64){return Utf8Prefix(0,1,Utf8Issue::Truncated);}
    if(!utf8_continuation(second)){return Utf8Prefix(0,1,Utf8Issue::InvalidContinuation);}
    if(first<=0xdf){return Utf8Prefix(((first&0x1f)<<6)|(second&0x3f),2,Utf8Issue::None);}
    if((first==0xe0&&second<0xa0)||(first==0xed&&second>0x9f)||
        (first==0xf0&&second<0x90)||(first==0xf4&&second>0x8f)){
        return Utf8Prefix(0,1,Utf8Issue::InvalidSequence);
    }
    if(available<3u64){return Utf8Prefix(0,2,Utf8Issue::Truncated);}
    if(!utf8_continuation(third)){return Utf8Prefix(0,2,Utf8Issue::InvalidContinuation);}
    if(first<=0xef){
        return Utf8Prefix(((first&0x0f)<<12)|((second&0x3f)<<6)|(third&0x3f),3,Utf8Issue::None);
    }
    if(available<4u64){return Utf8Prefix(0,3,Utf8Issue::Truncated);}
    if(!utf8_continuation(fourth)){return Utf8Prefix(0,3,Utf8Issue::InvalidContinuation);}
    return Utf8Prefix(((first&7)<<18)|((second&0x3f)<<12)|((third&0x3f)<<6)|(fourth&0x3f),4,Utf8Issue::None);
}
