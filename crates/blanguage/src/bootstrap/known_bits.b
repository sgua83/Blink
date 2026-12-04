module bootstrap.known_bits;
import bootstrap.scalar_values;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.ordered_tree;
import codec.builtin_type;
import codec.scalar_ranges;

address cast_path_scalar(address path, u64 index) on cpu {
    return unsafe_address(address_bits(path) + index);
}

u8 unsigned_cast_scalar(address scalar) on cpu {
    BuiltinScalar tag = fact_scalar_tag(scalar);
    if (tag == BuiltinScalar::I8) { return u8(u32(BuiltinScalar::U8)); }
    if (tag == BuiltinScalar::I16) { return u8(u32(BuiltinScalar::U16)); }
    if (tag == BuiltinScalar::I32) { return u8(u32(BuiltinScalar::U32)); }
    if (tag == BuiltinScalar::I64) { return u8(u32(BuiltinScalar::U64)); }
    return unsafe_position<u8>(scalar);
}

bool cast_common_range(address domain, DomainCastView view, address path, u64 count) on cpu {
    FactScalarView source = inspect_fact_scalar(path);
    u64 at = 1u64;
    if (source.kind > 1) {
        while (at < count) {
            if (unsafe_position<u8>(path) != unsafe_position<u8>(cast_path_scalar(path, at))) { return false; }
            at += 1u64;
        }
        return true;
    }

    u32 low_width = inspect_fact_scalar(view.low).width;
    u32 extended_width = inspect_fact_scalar(view.extended).width;
    u8 low = unsafe_position<u8>(view.low);
    u8 extended = unsafe_position<u8>(view.extended);
    while (at < count) {
        address target_scalar = cast_path_scalar(path, at);
        FactScalarView target = inspect_fact_scalar(target_scalar);
        if (target.kind > 1) { return false; }
        if (target.width <= low_width) {
            low = unsafe_position<u8>(target_scalar);
            low_width = target.width;
            extended = unsigned_cast_scalar(target_scalar);
            extended_width = target.width;
        } else if (target.width < extended_width) {
            extended = unsigned_cast_scalar(target_scalar);
            extended_width = target.width;
        } else if (source.kind == 1 && source.width == extended_width) {
            if (source.width == low_width) {
                low = unsafe_position<u8>(cast_path_scalar(path, at - 1u64));
                low_width = source.width;
            }
            extended = unsigned_cast_scalar(target_scalar);
            extended_width = target.width;
        }
        source = target;
        at += 1u64;
    }
    write_common_range_cast(domain, low, extended, unsafe_position<u8>(cast_path_scalar(path, count - 1u64)));
    return true;
}

bool cast_domain_keeps_identity(DomainKind kind) on cpu {
    return kind == DomainKind::Data || kind == DomainKind::Fixed || kind == DomainKind::Tile
        || kind == DomainKind::View || kind == DomainKind::ApplicationData || kind == DomainKind::Upper
        || kind == DomainKind::Lower || kind == DomainKind::Room || kind == DomainKind::Shifted
        || kind == DomainKind::Floating;
}

extern "C" bool cast_index_domain(address domain, address path, u64 count) on cpu {
    DomainCastView view = inspect_domain_cast(domain);
    if (view.kind == DomainKind::CommonRange) { return cast_common_range(domain, view, path, count); }
    if (view.kind == DomainKind::KnownBits) {
        // The first target normalizes the original bit pattern before the first cast edge.
        BitPattern pattern = known_cast_path(view.low, path, count, 1u64, BitPattern(view.mask, view.value));
        if (pattern.mask == 0u64) { return false; }
        write_known_bits_cast(domain, unsafe_position<u8>(cast_path_scalar(path, count - 1u64)), pattern.mask, pattern.value);
        return true;
    }

    bool keep_identity = cast_domain_keeps_identity(view.kind);
    FactScalarView source = inspect_fact_scalar(path);
    u64 at = 1u64;
    while (at < count) {
        FactScalarView target = inspect_fact_scalar(cast_path_scalar(path, at));
        bool same = keep_identity && source.kind == target.kind && source.width == target.width;
        bool widened = source.kind == 0 && target.kind == 0 && target.width > source.width;
        if (!same && !widened) { return false; }
        source = target;
        at += 1u64;
    }
    return true;
}

struct BitPrefix { bool present; u64 lower; u64 upper; };
extern "C" BitRange integer_bitwise_range(IntegerBitwise operation,u32 width,u64 order_bias,BitRange left,BitRange right) on cpu {
 array<BitPrefix,16> prefixes=array<BitPrefix,16>(BitPrefix(false,0u64,0u64));
 prefixes[0]=BitPrefix(true,0u64,0u64);u32 bit=width;
 while(bit!=0) {
  bit-=1;u32 al=u32((left.lower>>u64(bit))&1u64);u32 ah=u32((left.upper>>u64(bit))&1u64);
  u32 bl=u32((right.lower>>u64(bit))&1u64);u32 bh=u32((right.upper>>u64(bit))&1u64);
  u64 sign=(order_bias>>u64(bit))&1u64;
  array<BitPrefix,16> next=array<BitPrefix,16>(BitPrefix(false,0u64,0u64));
  for(loose in 0..16) {
   BitPrefix prefix=prefixes[loose];if(!prefix.present){continue;}
   for(a in 0..2) {for(b in 0..2) {
    if(((loose&1)==0 && a<al) || ((loose&2)==0 && a>ah)
      || ((loose&4)==0 && b<bl) || ((loose&8)==0 && b>bh)){continue;}
    u32 state=loose|u32(a>al)|(u32(a<ah)<<1)|(u32(b>bl)<<2)|(u32(b<bh)<<3);
    u64 av=u64(a)^sign;u64 bv=u64(b)^sign;u64 value;
    if(operation==IntegerBitwise::And){value=av&bv;}
    else if(operation==IntegerBitwise::Or){value=av|bv;}else{value=av^bv;}
    value=value^sign;u64 lower=(prefix.lower<<1u64)|value;u64 upper=(prefix.upper<<1u64)|value;
    BitPrefix previous=next[state];
    if(previous.present){lower=min(previous.lower,lower);upper=max(previous.upper,upper);}
    next[state]=BitPrefix(true,lower,upper);
   }}
  }
  prefixes=next;
 }
 u64 lower=18446744073709551615u64>>u64(64-width);u64 upper=0u64;
 for(state in 0..16){BitPrefix prefix=prefixes[state];if(prefix.present){lower=min(lower,prefix.lower);upper=max(upper,prefix.upper);}}
 return BitRange(lower,upper);
}

BitPattern known_cast(u64 source_mask,u64 source_sign,u64 target_mask,BitPattern value) on cpu {
 u64 mask=value.mask&target_mask;u64 bits=value.value&mask;
 if(target_mask>source_mask){u64 extra=target_mask&~source_mask;
  if(source_sign==0u64){mask|=extra;}
  else if((value.mask&source_sign)!=0u64){mask|=extra;if((value.value&source_sign)!=0u64){bits|=extra;}}
 }return BitPattern(mask,bits);
}
extern "C" BitPattern known_cast_path(address source, address targets, u64 count,
    u64 first_required, BitPattern value) on cpu {
    FactScalarView current = inspect_fact_scalar(source);
    BitPattern pattern = value;
    u64 at = 0u64;
    while (at < count) {
        FactScalarView target = inspect_fact_scalar(cast_path_scalar(targets, at));
        if (target.kind > 1) { return BitPattern(0u64, 0u64); }
        pattern = known_cast(current.mask, current.bias, target.mask, pattern);
        if (at >= first_required && pattern.mask == 0u64) { return pattern; }
        current = target;
        at += 1u64;
    }
    return pattern;
}
BitPattern common_pattern(BitPattern a,BitPattern b) on cpu {
 u64 mask=a.mask&b.mask&~(a.value^b.value);return BitPattern(mask,a.value&mask);
}
extern "C" BitPattern known_common(u64 target_mask,BitPattern a,u64 bm,u64 sign_b,BitPattern b) on cpu {
 return common_pattern(a,known_cast(bm,sign_b,target_mask,b));
}
extern "C" BitPattern known_bitwise(IntegerBitwise operation,BitPattern a,BitPattern b) on cpu {
 u64 az=a.mask&~a.value;u64 bz=b.mask&~b.value;
 if(operation==IntegerBitwise::And){return BitPattern(az|bz|(a.value&b.value),a.value&b.value);}
 if(operation==IntegerBitwise::Or){return BitPattern((az&bz)|a.value|b.value,a.value|b.value);}
 return BitPattern(a.mask&b.mask,(a.value^b.value)&a.mask&b.mask);
}
BitPattern known_interval(u64 mask,u64 bias,u64 lower,u64 upper) on cpu {
    u64 different=lower^upper;
    different|=different>>1u64;different|=different>>2u64;different|=different>>4u64;
    different|=different>>8u64;different|=different>>16u64;different|=different>>32u64;
    u64 fixed=mask&~different;
    return BitPattern(fixed,(lower^bias)&fixed);
}

BitPattern known_ranges(u64 mask,u64 bias,address context,u64 count,cfn<BitRange,address,u64> read) on cpu requires nonzero(read) {
    BitPattern result=BitPattern(0u64,0u64);bool present=false;
    u64 index=0u64;while(index<count){
        BitRange range=read(context,index);index+=1u64;
        u64 upper=min(range.upper,mask);if(range.lower>upper){continue;}
        BitPattern bits=known_interval(mask,bias,range.lower,upper);if(bits.mask==0u64){return bits;}
        if(present){result=common_pattern(result,bits);}else{result=bits;present=true;}
        if(result.mask==0u64){return result;}
    }
    return result;
}

KnownProjection merge_known_domains(u64 mask,BitPattern initial,address domains,cfn<KnownDomain,address> next_domain) on cpu requires nonzero(next_domain) {
    BitPattern bits=initial;
    KnownDomain domain=next_domain(domains);
    u32 have_domain=domain.present;
    while(domain.present!=0){
        BitPattern incoming=known_cast(domain.source_mask,domain.source_sign,mask,domain.pattern);
        bits=BitPattern(bits.mask|incoming.mask,bits.value|incoming.value);
        domain=next_domain(domains);
    }
    return KnownProjection(bits,u32(have_domain!=0 || bits.mask!=0u64));
}

extern "C" BitPattern known_proof(u64 mask,u64 bias,address ranges,u64 count,
    cfn<BitRange,address,u64> read,address domains) on cpu requires nonzero(read) {
    BitPattern bits=known_ranges(mask,bias,ranges,count,read);
    if(domains==address()){return bits;}

    FactCursor cursor=domain_tree_cursor(domains);
    address key=domain_tree_next(domains,address_of(cursor),0);
    while(key!=address()){
        DomainCastView known=inspect_domain_cast(key);
        if(known.kind==DomainKind::KnownBits){
            FactScalarView scalar=inspect_fact_scalar(known.low);
            BitPattern incoming=known_cast(scalar.mask,scalar.bias,mask,BitPattern(known.mask,known.value));
            bits=BitPattern(bits.mask|incoming.mask,bits.value|incoming.value);
        }
        key=domain_tree_next(domains,address_of(cursor),0);
    }
    return bits;
}

extern "C" KnownProjection known_facts(u64 mask,u64 bias,address context,u64 count,
    cfn<KnownBounds,address,u64> read_bound,cfn<KnownDomain,address> next_domain) on cpu
    requires nonzero(read_bound) requires nonzero(next_domain) {
    u64 lower=0u64;u64 upper=mask;
    u64 index=0u64;
    while(index<count){
        KnownBounds bounds=read_bound(context,index);
        lower=max(lower,bounds.range.lower);
        upper=min(upper,bounds.range.upper);
        if(bounds.zero!=0){lower=max(lower,bias);upper=min(upper,bias);}
        index+=1u64;
    }
    BitPattern bits=BitPattern(0u64,0u64);
    if(lower<=upper){bits=known_interval(mask,bias,lower,upper);}
    return merge_known_domains(mask,bits,context,next_domain);
}

u64 shifted_pattern(u64 bits,u32 count,bool left,bool fill,u64 mask) on cpu {
 u64 moved;u64 padding;
 if(left){moved=bits<<u64(count);padding=mask&~(mask<<u64(count));}
 else{moved=bits>>u64(count);padding=mask&~(mask>>u64(count));}
 if(fill){moved|=padding;}return moved&mask;
}
extern "C" BitPattern known_shifted(u64 mask,u64 bias,u32 direction,BitPattern value,address context,u64 count,cfn<BitRange,address,u64> read) on cpu requires nonzero(read) {
 bool left=direction!=0;bool zero_fill=left || bias==0u64 || ((value.mask&bias)!=0u64 && (value.value&bias)==0u64);
 bool one_fill=!left && bias!=0u64 && (value.mask&value.value&bias)!=0u64;
 BitPattern result=BitPattern(0u64,0u64);bool present=false;
 u64 index=0u64;while(index<count){BitRange range=read(context,index);index+=1u64;u32 lower=u32(range.lower^bias);u32 upper=u32(range.upper^bias);
  u64 zero=shifted_pattern(value.mask&~value.value,lower,left,zero_fill,mask);
  u64 one=shifted_pattern(value.value,lower,left,one_fill,mask);u32 covered=1;
  while(covered<=upper-lower){u32 offset=min(covered,upper-lower+1-covered);
   zero&=shifted_pattern(zero,offset,left,zero_fill,mask);one&=shifted_pattern(one,offset,left,one_fill,mask);covered+=offset;
  }
  BitPattern bits=BitPattern(zero|one,one);
  if(present){result=common_pattern(result,bits);}else{result=bits;present=true;}
  if(result.mask==0u64){return result;}
 }return result;
}

