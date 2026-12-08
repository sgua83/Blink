module raw_required;

const u32 NONE = u32(4294967295);
const u32 OVERFLOW = u32(4294967294);
const u32 CONSTANT = u32(2147483648);

struct Class { u32 start; u32 raw; };
struct Limits { u64 low; u64 high; };

u32 word(atomic dataset<u32> data, u32 at) on compute {
    return at < data.length ? atomic_load(data[at], relaxed) : NONE;
}

void store(atomic dataset<u32> data, u32 at, u32 value) on compute {
    if (at < data.length) { atomic_store(data[at], value, relaxed); }
}

u32 root_word(read dataset<u32> roots, u32 at) on compute {
    return at < roots.length ? unsafe_read(roots,at) : NONE;
}

bool is_known(u32 key) on compute {
    return key>=CONSTANT && key<CONSTANT+11;
}

Fact plain_fact(u32 name,u32 another,u32 code) on compute {
    return Fact(name,another,code,0,0,0,0);
}

Code code_at(read dataset<Code> codes, u32 at) on compute {
    if(is_known(at)) { return Code(1,at-CONSTANT,0,0,0,NONE,NONE,NONE); }
    return at < codes.length ? unsafe_read(codes,at) : Code(NONE,0,0,0,0,NONE,NONE,NONE);
}

Node node_at(read dataset<Node> nodes, u32 at) on compute {
    return at < nodes.length ? unsafe_read(nodes,at) : Node(0,0,0,Span(0,0),0);
}

Fact fact_at(read dataset<Fact> atoms, atomic dataset<Fact> arena, Bag facts, u32 index) on compute {
    u32 at=facts.start+index;
    if(facts.raw!=0) { return at<atoms.length ? unsafe_read(atoms,at) : plain_fact(NONE,NONE,NONE); }
    if (at >= arena.length) { return plain_fact(NONE,NONE,NONE); }
    u32 name=atomic_load(arena[at].name,relaxed);
    u32 another=atomic_load(arena[at].another,relaxed);
    u32 code=atomic_load(arena[at].code,relaxed);
    if(is_known(code)) {
        return Fact(name,another,code,
            atomic_load(arena[at].mask_low,relaxed),atomic_load(arena[at].mask_high,relaxed),
            atomic_load(arena[at].value_low,relaxed),atomic_load(arena[at].value_high,relaxed));
    }
    return plain_fact(name,another,code);
}

void write_fact(atomic dataset<Fact> arena, u32 at, Fact value) on compute {
    if (at < arena.length) {
        atomic_store(arena[at].name,value.name,relaxed);
        atomic_store(arena[at].another,value.another,relaxed);
        atomic_store(arena[at].code,value.code,relaxed);
        if(is_known(value.code)) {
            atomic_store(arena[at].mask_low,value.mask_low,relaxed);
            atomic_store(arena[at].mask_high,value.mask_high,relaxed);
            atomic_store(arena[at].value_low,value.value_low,relaxed);
            atomic_store(arena[at].value_high,value.value_high,relaxed);
        }
    }
}

bool fact_equal(Fact a, Fact b) on compute { return a.name==b.name && a.another==b.another && a.code==b.code && (!is_known(a.code)
    || (a.mask_low==b.mask_low && a.mask_high==b.mask_high && a.value_low==b.value_low && a.value_high==b.value_high)); }

bool contains(read dataset<Fact> atoms, atomic dataset<Fact> arena, Bag facts, Fact key) on compute {
    for (i in 0..facts.count) {
        if (fact_equal(fact_at(atoms,arena,facts,i),key)) { return true; }
    }
    return false;
}

u32 insert(read dataset<Fact> atoms, atomic dataset<Fact> arena, Bag bag, u32 limit, Fact key) on compute {
    if (bag.count >= OVERFLOW) { return OVERFLOW; }
    if (contains(atoms,arena,bag,key)) { return bag.count; }
    if (bag.count >= limit) { return OVERFLOW; }
    write_fact(arena,bag.start+bag.count,key);
    return bag.count+1;
}

u64 bits(Code code) on compute { return u64(code.low) | (u64(code.high) << 32); }

u64 scalar_mask(u32 scalar) on compute {
    if (scalar == 4 || scalar == 5) { return 18446744073709551615u64; }
    if (scalar == 7 || scalar == 8) { return 255u64; }
    if (scalar == 9 || scalar == 10) { return 65535u64; }
    return u64(4294967295);
}

u64 bias(u32 scalar) on compute {
    if (scalar == 2) { return 2147483648u64; }
    if (scalar == 5) { return 9223372036854775808u64; }
    if (scalar == 8) { return 128u64; }
    if (scalar == 10) { return 32768u64; }
    return 0u64;
}

u32 class_member(read dataset<u32> roots, atomic dataset<u32> work, Class c, u32 name) on compute {
    if (name >= CONSTANT) { return NONE; }
    return c.raw != 0 ? root_word(roots,c.start+name) : word(work,c.start+name);
}

u32 representative(read dataset<u32> roots, atomic dataset<u32> work, Class c, u32 name) on compute {
    if (name >= CONSTANT) { return name; }
    u32 current = name;
    while (true) {
        u32 next = class_member(roots,work,c,current);
        if (next == NONE || next == current) { return current; }
        current = next;
    }
}

bool unite(read dataset<u32> roots, atomic dataset<u32> work, Class c, u32 a, u32 b) on compute {
    if (word(work,c.start+a)==NONE) { store(work,c.start+a,a); }
    if (word(work,c.start+b)==NONE) { store(work,c.start+b,b); }
    u32 left=representative(roots,work,c,a);
    u32 right=representative(roots,work,c,b);
    if (left==right) { return false; }
    if (left<right) { store(work,c.start+right,left); }
    else { store(work,c.start+left,right); }
    return true;
}

Fact joined_fact(read dataset<Fact> atoms, atomic dataset<Fact> arena, Bag a, Bag b, u32 index) on compute {
    return index<a.count ? fact_at(atoms,arena,a,index) : fact_at(atoms,arena,b,index-a.count);
}

void compute_equalities(read dataset<Code> codes, read dataset<u32> roots,
                        atomic dataset<u32> work, read dataset<Fact> atoms, atomic dataset<Fact> arena, Class c, Bag env, Bag facts) on compute {
    u32 length=env.count+facts.count;
    bool changed=true;
    while(changed) {
        changed=false;
        for(i in 0..length) {
            Fact a=joined_fact(atoms,arena,env,facts,i);
            Code x=code_at(codes,a.code);
            if(x.operation==NONE) { continue; }
            u32 a_left=representative(roots,work,c,x.left);
            u32 a_right=representative(roots,work,c,x.right);
            for(j in 0..i) {
                Fact b=joined_fact(atoms,arena,env,facts,j);
                Code y=code_at(codes,b.code);
                if(y.operation==x.operation && a_left==representative(roots,work,c,y.left)
                   && a_right==representative(roots,work,c,y.right)) {
                    if(representative(roots,work,c,a.name)!=representative(roots,work,c,b.name)) {
                        if(unite(roots,work,c,a.name,b.name)) { changed=true; }
                    }
                    break;
                }
            }
        }
    }
}

Class classes_for(read dataset<Code> codes, read dataset<u32> roots,
                  atomic dataset<u32> work, read dataset<Fact> atoms, atomic dataset<Fact> arena, Graph graph, Bag facts,
                  u32 offset, bool inherited) on compute {
    Class initial=Class(graph.roots.start,1);
    if(inherited) {
        bool dirty=false;
        for(i in 0..facts.count) {
            Fact item=fact_at(atoms,arena,facts,i);
            Code code=code_at(codes,item.code);
            u32 a=class_member(roots,work,initial,item.name);
            u32 b=class_member(roots,work,initial,item.another);
            if(code.operation!=NONE || (code.kind==0 && (a==NONE || b==NONE || a!=b))) { dirty=true; break; }
        }
        if(!dirty) { return initial; }
    }
    Class next=Class(offset,0);
    for(i in 0..graph.roots.count) {
        store(work,offset+i,inherited ? root_word(roots,graph.roots.start+i) : NONE);
    }
    for(i in 0..facts.count) {
        Fact item=fact_at(atoms,arena,facts,i);
        if(item.code==0) { unite(roots,work,next,item.name,item.another); }
    }
    compute_equalities(codes,roots,work,atoms,arena,next,
        Bag(graph.environment.start,inherited ? graph.environment.count : 0,1),facts);
    bool changed=false;
    for(i in 0..graph.roots.count) {
        u32 result=word(work,offset+i);
        if(result!=NONE) {
            result=representative(roots,work,next,i);
            store(work,offset+i,result);
        }
        if(inherited && result!=root_word(roots,graph.roots.start+i)) { changed=true; }
    }
    return inherited && !changed ? initial : next;
}

bool pair_conflict(Fact a, Code x, Fact b, Code y) on compute {
    if (x.kind==6 && y.kind==6) {
        return a.name==b.another && a.another==b.name && x.scalar==y.scalar && (x.flag!=0 || y.flag!=0);
    }
    if (x.kind==0 && y.kind==6) {
        return y.flag!=0 && ((a.name==b.name && a.another==b.another) || (a.name==b.another && a.another==b.name));
    }
    if (x.kind==6 && y.kind==0) {
        return x.flag!=0 && ((a.name==b.name && a.another==b.another) || (a.name==b.another && a.another==b.name));
    }
    if (a.name!=b.name) { return false; }
    if ((x.kind==0 && y.kind==9) || (x.kind==9 && y.kind==0)) { return a.another==b.another; }
    if ((x.kind==4 && y.kind==8) || (x.kind==8 && y.kind==4)) { return true; }
    if (x.kind==5 && y.kind==5) { return x.flag!=y.flag; }
    if (x.scalar!=y.scalar) { return false; }
    if (x.kind==2 && y.kind==3) { return bits(x)>bits(y); }
    if (x.kind==3 && y.kind==2) { return bits(y)>bits(x); }
    return false;
}

bool relevant_pair(Fact a, Fact b) on compute {
    return a.name==b.name || (a.name==b.another && a.another==b.name);
}

struct Scan { bool present; bool conflict; };

u32 fact_name_at(read dataset<Fact> atoms, atomic dataset<Fact> arena, Bag facts, u32 index) on compute {
    u32 at=facts.start+index;
    if(facts.raw!=0) { return at<atoms.length ? unsafe_read(atoms,at).name : NONE; }
    if(at>=arena.length) { return NONE; }
    return atomic_load(arena[at].name,relaxed);
}

Scan scan_fact(read dataset<Code> codes, read dataset<Fact> atoms, atomic dataset<Fact> arena,
               Bag existing, Fact candidate) on compute {
    Code x=code_at(codes,candidate.code);
    bool conflict=false;
    for(i in 0..existing.count) {
        u32 y_name=fact_name_at(atoms,arena,existing,i);
        if(y_name!=candidate.name && y_name!=candidate.another) { continue; }
        Fact y=fact_at(atoms,arena,existing,i);
        if(fact_equal(candidate,y)) { return Scan(true,false); }
        if(!conflict && relevant_pair(candidate,y)) {
            conflict=pair_conflict(candidate,x,y,code_at(codes,y.code));
        }
    }
    return Scan(false,conflict);
}

Span environment_for_name(read dataset<Fact> atoms, Bag environment, u32 name) on compute {
    u32 first=environment.start;
    u32 end=environment.start+environment.count;
    u32 last=end;
    while(first<last) {
        u32 at=first+(last-first)/2;
        if(unsafe_read(atoms,at).name<name) { first=at+1; }
        else { last=at; }
    }
    u32 begin=first;
    while(first<end && unsafe_read(atoms,first).name==name) { first+=1; }
    return Span(begin,first-begin);
}

bool environment_contains(read dataset<Fact> atoms, Bag environment, Fact key) on compute {
    Span rows=environment_for_name(atoms,environment,key.name);
    for(i in rows.start..rows.start+rows.count) {
        if(fact_equal(key,unsafe_read(atoms,i))) { return true; }
    }
    return false;
}

bool environment_fact_conflict(read dataset<Code> codes, read dataset<Fact> atoms,
                               Span rows, Fact addition, Code source, bool environment_first) on compute {
    for(i in rows.start..rows.start+rows.count) {
        Fact original=unsafe_read(atoms,i);
        if(!relevant_pair(addition,original)) { continue; }
        Code inherited=code_at(codes,original.code);
        Fact left=environment_first ? original : addition;
        Fact right=environment_first ? addition : original;
        Code a=environment_first ? inherited : source;
        Code b=environment_first ? source : inherited;
        // The native fixed-environment check probes these four ordering keys
        // when equality is on the side selected for iteration.
        if(a.kind==0 && b.kind==6 && b.scalar!=1 && b.scalar!=2 && b.scalar!=4 && b.scalar!=5) {
            continue;
        }
        if(pair_conflict(left,a,right,b)) { return true; }
    }
    return false;
}

bool cross_conflict(read dataset<Code> codes, read dataset<Fact> atoms, atomic dataset<Fact> arena,
                    Bag environment, Bag additions, Span rows) on compute {
    if(environment.count==0) { return false; }
    bool environment_first=environment.count<additions.count;
    for(i in rows.start..rows.start+rows.count) {
        Fact addition=fact_at(atoms,arena,additions,i);
        Code code=code_at(codes,addition.code);
        Span own=environment_for_name(atoms,environment,addition.name);
        if(environment_fact_conflict(codes,atoms,own,addition,code,environment_first)) { return true; }
        if(addition.another!=NONE && addition.another!=addition.name) {
            Span reversed=environment_for_name(atoms,environment,addition.another);
            if(environment_fact_conflict(codes,atoms,reversed,addition,code,environment_first)) { return true; }
        }
    }
    return false;
}


Fact canonical(read dataset<u32> roots, atomic dataset<u32> work, Class c, Fact item, Code code) on compute {
    u32 name=representative(roots,work,c,item.name);
    if(code.kind==0 || code.kind==6 || code.kind==9) {
        u32 other=representative(roots,work,c,item.another);
        if(code.kind!=6 && name>other) { return plain_fact(other,name,item.code); }
        return plain_fact(name,other,item.code);
    }
    return plain_fact(name,item.another,item.code);
}

Limits internal_bounds(read dataset<Code> codes, read dataset<u32> roots,
                       atomic dataset<u32> work, read dataset<Fact> atoms, atomic dataset<Fact> arena, Class c, Bag facts,
                       u32 name, u32 scalar) on compute {
    u64 lo=0u64;
    u64 hi=scalar_mask(scalar);
    u64 zero=bias(scalar);
    for(i in 0..facts.count) {
        Fact a=fact_at(atoms,arena,facts,i);
        Code code=code_at(codes,a.code);
        if(code.kind!=2 && code.kind!=3 && code.kind!=4 && code.kind!=8) { continue; }
        if(representative(roots,work,c,a.name)!=name) { continue; }
        if(code.kind==2 && code.scalar==scalar) { lo=max(lo,bits(code)); }
        if(code.kind==3 && code.scalar==scalar) { hi=min(hi,bits(code)); }
        if(code.kind==4 && zero==0u64) { lo=max(lo,1u64); }
        if(code.kind==8) { lo=max(lo,zero);hi=min(hi,zero); }
    }
    return Limits(lo,hi);
}

bool unequal_conflict(read dataset<Code> codes, read dataset<u32> roots,
                      atomic dataset<u32> work, read dataset<Fact> atoms, atomic dataset<Fact> arena, Class c, Bag facts,
                      u32 a, u32 b) on compute {
    if (a==b) { return true; }
    u32 left=0;
    u32 right=0;
    array<u64,4> a_lo=array<u64,4>(0u64,0u64,0u64,0u64);
    array<u64,4> a_hi=array<u64,4>(u64(4294967295),u64(4294967295),18446744073709551615u64,18446744073709551615u64);
    array<u64,4> b_lo=array<u64,4>(0u64,0u64,0u64,0u64);
    array<u64,4> b_hi=array<u64,4>(u64(4294967295),u64(4294967295),18446744073709551615u64,18446744073709551615u64);
    for(i in 0..facts.count) {
        Fact fact=fact_at(atoms,arena,facts,i);
        Code code=code_at(codes,fact.code);
        if(code.kind!=2 && code.kind!=3 && code.kind!=4 && code.kind!=5 && code.kind!=8) { continue; }
        u32 name=representative(roots,work,c,fact.name);
        if(name!=a && name!=b) { continue; }
        if(code.kind==5 || code.kind==8) {
            u32 flag=code.kind==8 ? 4 : 1<<code.flag;
            if(name==a) { left|=flag; }
            if(name==b) { right|=flag; }
        }
        if(code.kind==8) {
            if(name==a) {
                a_lo[0]=max(a_lo[0],0u64); a_hi[0]=min(a_hi[0],0u64);
                a_lo[1]=max(a_lo[1],2147483648u64); a_hi[1]=min(a_hi[1],2147483648u64);
                a_lo[2]=max(a_lo[2],0u64); a_hi[2]=min(a_hi[2],0u64);
                a_lo[3]=max(a_lo[3],9223372036854775808u64); a_hi[3]=min(a_hi[3],9223372036854775808u64);
            } else {
                b_lo[0]=max(b_lo[0],0u64); b_hi[0]=min(b_hi[0],0u64);
                b_lo[1]=max(b_lo[1],2147483648u64); b_hi[1]=min(b_hi[1],2147483648u64);
                b_lo[2]=max(b_lo[2],0u64); b_hi[2]=min(b_hi[2],0u64);
                b_lo[3]=max(b_lo[3],9223372036854775808u64); b_hi[3]=min(b_hi[3],9223372036854775808u64);
            }
        } else if(code.kind==4) {
            if(name==a) {
                a_lo[0]=max(a_lo[0],1u64);
                a_lo[2]=max(a_lo[2],1u64);
            } else {
                b_lo[0]=max(b_lo[0],1u64);
                b_lo[2]=max(b_lo[2],1u64);
            }
        } else if(code.kind==2 || code.kind==3) {
            u64 v=bits(code);
            if(code.scalar==1) {
                if(name==a) { if(code.kind==2) { a_lo[0]=max(a_lo[0],v); } else { a_hi[0]=min(a_hi[0],v); } }
                else { if(code.kind==2) { b_lo[0]=max(b_lo[0],v); } else { b_hi[0]=min(b_hi[0],v); } }
            } else if(code.scalar==2) {
                if(name==a) { if(code.kind==2) { a_lo[1]=max(a_lo[1],v); } else { a_hi[1]=min(a_hi[1],v); } }
                else { if(code.kind==2) { b_lo[1]=max(b_lo[1],v); } else { b_hi[1]=min(b_hi[1],v); } }
            } else if(code.scalar==4) {
                if(name==a) { if(code.kind==2) { a_lo[2]=max(a_lo[2],v); } else { a_hi[2]=min(a_hi[2],v); } }
                else { if(code.kind==2) { b_lo[2]=max(b_lo[2],v); } else { b_hi[2]=min(b_hi[2],v); } }
            } else if(code.scalar==5) {
                if(name==a) { if(code.kind==2) { a_lo[3]=max(a_lo[3],v); } else { a_hi[3]=min(a_hi[3],v); } }
                else { if(code.kind==2) { b_lo[3]=max(b_lo[3],v); } else { b_hi[3]=min(b_hi[3],v); } }
            }
        }
    }
    if((left&right)!=0) { return true; }
    for(p in 0..4) {
        if(a_lo[p]==a_hi[p] && b_lo[p]==b_hi[p] && a_lo[p]==b_lo[p]) { return true; }
    }
    return false;
}

bool internally_inconsistent(read dataset<Code> codes, read dataset<u32> roots,
                             atomic dataset<u32> work, read dataset<Fact> atoms, atomic dataset<Fact> arena,
                             Class c, Bag facts, Span rows) on compute {
    for(i in rows.start..rows.start+rows.count) {
        Fact original=fact_at(atoms,arena,facts,i);
        Code code=code_at(codes,original.code);
        if(code.kind==1 || code.kind==0) { continue; }
        Fact a=canonical(roots,work,c,original,code);
        bool bound_zero=false;
        if(code.kind==6) {
            if(code.flag!=0 && a.name==a.another) { return true; }
            Limits lhs=internal_bounds(codes,roots,work,atoms,arena,c,facts,a.name,code.scalar);
            Limits rhs=internal_bounds(codes,roots,work,atoms,arena,c,facts,a.another,code.scalar);
            if(lhs.low>rhs.high || (code.flag!=0 && lhs.low==rhs.high)) { return true; }
        } else if(code.kind==9) {
            if(unequal_conflict(codes,roots,work,atoms,arena,c,facts,a.name,a.another)) { return true; }
        } else if(code.kind==2 || code.kind==3) {
            Limits bound=internal_bounds(codes,roots,work,atoms,arena,c,facts,a.name,code.scalar);
            if(bound.low>bound.high) { return true; }
            bound_zero=bound.low==bound.high && bound.low==bias(code.scalar);
        }
        u32 checked_scalars=0;
        for(j in 0..i) {
            Fact item=fact_at(atoms,arena,facts,j);
            Code y=code_at(codes,item.code);
            if(y.kind==1 || y.kind==0) { continue; }
            Fact b=canonical(roots,work,c,item,y);
            if(pair_conflict(a,code,b,y)) { return true; }
            if(a.name==b.name) {
                if(y.kind==4 && (code.kind==2 || code.kind==3)) {
                    if(bound_zero) { return true; }
                } else if(code.kind==4 && (y.kind==2 || y.kind==3)) {
                    u32 bit=y.scalar<32 ? (1<<y.scalar) : 0;
                    if(bit==0 || (checked_scalars&bit)==0) {
                        checked_scalars|=bit;
                        Limits bound=internal_bounds(codes,roots,work,atoms,arena,c,facts,a.name,y.scalar);
                        if(bound.low==bound.high && bound.low==bias(y.scalar)) { return true; }
                    }
                }
            }
        }
    }
    return false;
}

u32 reserve_projection(atomic dataset<u32> work, u32 slot, u32 limit) on compute {
    if (slot>=work.length) { return OVERFLOW; }
    u32 count=atomic_load(work[slot],relaxed);
    while (count<limit) {
        u32 found=atomic_compare_exchange(work[slot],count,count+1,relaxed,relaxed);
        if (found==count) { return count; }
        count=found;
    }
    if (count==limit) { atomic_compare_exchange(work[slot],limit,OVERFLOW,relaxed,relaxed); }
    return OVERFLOW;
}

struct ProjectionSide {
    Class classes;
    Bag input;
    Bag environment;
    u32 source_spans;
    u32 input_index;
    u32 start;
    u32 links;
    u32 count_slot;
    u32 limit;
};

u32 projection_source_spans(Graph graph, u32 side) on compute {
    return graph.classes+2*graph.roots.count+4+2*side*graph.roots.count;
}

u32 projection_input_index(Graph graph, u32 left_count, u32 side) on compute {
    return projection_source_spans(graph,1)+2*graph.roots.count+side*(2*left_count+1);
}

u32 projection_input_bucket(Fact fact, u32 input_count) on compute {
    u64 key=(u64(fact.name)*2654435761u64)^(u64(fact.another)*2246822519u64)^(u64(fact.code)*3266489917u64);
    if(is_known(fact.code)) {
        key^=(u64(fact.mask_low)*668265263u64)^(u64(fact.mask_high)*374761393u64)
            ^(u64(fact.value_low)*1597334677u64)^(u64(fact.value_high)*3812015801u64);
    }
    return u32(u64(u32(key^(key>>32u64)))%(2u64*u64(input_count)+1u64));
}

// The side's existing rows are immutable through this lookup. Each occupied
// bucket points to an original row, so collisions compare the full fact key.
u32 projection_input_slot(read dataset<Fact> atoms, atomic dataset<Fact> arena,
                          atomic dataset<u32> work, Bag input, u32 table, Fact key) on compute {
    u32 length=2*input.count+1;
    u32 slot=projection_input_bucket(key,input.count);
    while(true) {
        u32 row=word(work,table+slot);
        if(row==NONE || fact_equal(fact_at(atoms,arena,input,row),key)) { return table+slot; }
        slot+=1;
        if(slot==length) { slot=0; }
    }
}

bool unary_projection(read dataset<Code> codes, Fact fact) on compute {
    u32 kind=code_at(codes,fact.code).kind;
    return kind!=0 && kind!=6 && kind!=9;
}

bool clear_source_spans(read dataset<u32> roots, atomic dataset<u32> work, Class classes,
                        u32 names, u32 spans) on compute {
    bool active=false;
    for(name in 0..names) {
        if(class_member(roots,work,classes,name)==name) {
            store(work,spans+2*name+1,0);
            active=true;
        }
    }
    return active;
}

u32 projection_source_root(read dataset<Code> codes, read dataset<u32> roots, atomic dataset<u32> work,
                           Class classes, Class original, Fact fact, bool inherited) on compute {
    if(!unary_projection(codes,fact)) { return NONE; }
    if(inherited) {
        u32 source=class_member(roots,work,original,fact.name);
        if(source!=NONE && source!=fact.name) { return NONE; }
    }
    return class_member(roots,work,classes,fact.name);
}

void index_projection_sources(read dataset<Code> codes, read dataset<u32> roots, atomic dataset<u32> work,
                              read dataset<Fact> atoms, atomic dataset<Fact> arena, Graph graph,
                              Class classes, Bag input, u32 side, u32 input_index) on compute {
    u32 spans=projection_source_spans(graph,side);
    if(!clear_source_spans(roots,work,classes,graph.roots.count,spans)) { return; }
    u32 buckets=2*input.count+1;
    for(i in 0..buckets) { store(work,input_index+i,NONE); }
    Class original=Class(graph.roots.start,1);
    Bag environment=Bag(graph.environment.start,graph.environment.count,1);
    u32 length=input.count+(classes.raw==0 ? environment.count : 0);
    for(i in 0..length) {
        Fact fact=joined_fact(atoms,arena,input,environment,i);
        if(i<input.count) {
            u32 input_slot=projection_input_slot(atoms,arena,work,input,input_index,fact);
            store(work,input_slot,i);
        }
        u32 root=projection_source_root(codes,roots,work,classes,original,fact,i>=input.count);
        if(root!=NONE) {
            u32 slot=spans+2*root;
            if(word(work,slot+1)==0) { store(work,slot,i); }
            store(work,slot+1,i+1);
        }
    }
}

u32 input_fact_name(read dataset<Fact> atoms, atomic dataset<Fact> arena, Bag input, u32 index) on compute {
    u32 at=input.start+index;
    if(input.raw!=0) { return at<atoms.length ? unsafe_read(atoms,at).name : NONE; }
    if(at>=arena.length) { return NONE; }
    return atomic_load(arena[at].name,relaxed);
}

bool projectable(read dataset<Code> codes, read dataset<u32> roots, atomic dataset<u32> work,
                 Class current, Class original, Fact fact, u32 target, u32 root, bool inherited) on compute {
    if (fact.name==target || class_member(roots,work,current,fact.name)!=root) { return false; }
    if (!unary_projection(codes,fact)) { return false; }
    if (!inherited) { return true; }
    u32 source=class_member(roots,work,original,fact.name);
    return source==NONE ||
        (source==fact.name && class_member(roots,work,original,target)!=source);
}

bool projected_contains(read dataset<Fact> atoms, atomic dataset<Fact> arena,
                        atomic dataset<u32> work, ProjectionSide side, u32 head, Fact alias) on compute {
    u32 at=head;
    while (at!=NONE) {
        if (fact_equal(fact_at(atoms,arena,Bag(side.start,0,0),at),alias)) { return true; }
        at=word(work,side.links+at);
    }
    return false;
}

void expand_target(read dataset<Code> codes, read dataset<u32> roots, atomic dataset<u32> work,
                   read dataset<Fact> atoms, atomic dataset<Fact> arena, Class original,
                   ProjectionSide side, u32 target) on compute {
    u32 root=class_member(roots,work,side.classes,target);
    if (root==NONE) { return; }
    u32 slot=side.source_spans+2*root;
    u32 end=word(work,slot+1);
    if(end==0) { return; }
    u32 first=word(work,slot);
    u32 head=NONE;
    for (i in first..end) {
        Fact alias=joined_fact(atoms,arena,side.input,side.environment,i);
        if (!projectable(codes,roots,work,side.classes,original,alias,target,root,i>=side.input.count)) { continue; }
        alias.name=target;
        if (environment_contains(atoms,side.environment,alias)) { continue; }
        u32 input_slot=projection_input_slot(atoms,arena,work,side.input,side.input_index,alias);
        if (word(work,input_slot)!=NONE || projected_contains(atoms,arena,work,side,head,alias)) { continue; }
        u32 row=reserve_projection(work,side.count_slot,side.limit);
        if (row==OVERFLOW) { return; }
        write_fact(arena,side.start+row,alias);
        store(work,side.links+row,head);
        head=row;
    }
}

bool stronger(Code a, Code b) on compute {
    return a.kind==2 ? bits(a)>=bits(b) : bits(a)<=bits(b);
}

Fact best_bound(read dataset<Code> codes, read dataset<Fact> atoms, atomic dataset<Fact> arena,
                Bag facts, u32 name, Code goal) on compute {
    Fact best=plain_fact(NONE,NONE,NONE);
    Code bound=Code(NONE,0,0,0,0,NONE,NONE,NONE);
    for(i in 0..facts.count) {
        Fact item=fact_at(atoms,arena,facts,i);
        if(item.name!=name) { continue; }
        Code code=code_at(codes,item.code);
        if(code.kind==goal.kind && code.scalar==goal.scalar && (best.code==NONE || stronger(code,bound))) {
            best=item;
            bound=code;
        }
    }
    return best;
}

void build_side(read dataset<Code> codes, read dataset<u32> roots,
                atomic dataset<u32> work, read dataset<Fact> atoms, atomic dataset<Fact> arena, Operation input, u32 side) on compute {
    Graph graph=input.graph;
    Bag facts=side==0 ? input.first : input.second;
    u32 offset=graph.classes+side*graph.roots.count;
    Class c=classes_for(codes,roots,work,atoms,arena,graph,facts,offset,true);
    u32 meta=graph.classes+2*graph.roots.count;
    store(work,meta+side,0);
    store(work,meta+2+side,c.raw);
    u32 input_index=projection_input_index(graph,input.first.count,side);
    index_projection_sources(codes,roots,work,atoms,arena,graph,c,facts,side,input_index);
}

void expand_side(read dataset<Code> codes, read dataset<u32> roots,
                 atomic dataset<u32> work, read dataset<Fact> atoms, atomic dataset<Fact> arena,
                 Operation input, u32 side, u32 target) on compute {
    Graph graph=input.graph;
    Bag facts=side==0 ? input.first : input.second;
    Bag env=Bag(graph.environment.start,graph.environment.count,1);
    u32 meta=graph.classes+2*graph.roots.count;
    u32 raw=word(work,meta+2+side);
    Class classes=Class(raw!=0 ? graph.roots.start : graph.classes+side*graph.roots.count,raw);
    u32 start=graph.projection.start+side*graph.projection.count;
    u32 input_index=projection_input_index(graph,input.first.count,side);
    ProjectionSide projected=ProjectionSide(classes,facts,env,projection_source_spans(graph,side),input_index,
        start,work.length-arena.length+start,meta+side,graph.projection.count);
    expand_target(codes,roots,work,atoms,arena,Class(graph.roots.start,1),projected,target);
}

Fact projected_bound(read dataset<Code> codes, read dataset<Fact> atoms, atomic dataset<Fact> arena,
                     Bag original, Bag aliases, u32 name, Code goal) on compute {
    Fact a=best_bound(codes,atoms,arena,original,name,goal);
    Fact b=best_bound(codes,atoms,arena,aliases,name,goal);
    if(b.code==NONE) { return a; }
    if(a.code==NONE || stronger(code_at(codes,b.code),code_at(codes,a.code))) { return b; }
    return a;
}

struct KnownState { u64 lower; u64 upper; u64 mask; u64 fixed; };
struct Pattern { u64 mask; u64 fixed; };

KnownState collect_known(read dataset<Code> codes, KnownState input, Fact item,
                         u32 scalar, u64 mask, u64 order) on compute {
    KnownState state=input;
    Code fields=code_at(codes,item.code);
    if(fields.kind==8) {
        state.lower=max(state.lower,order);
        state.upper=min(state.upper,order);
    } else if(fields.scalar==scalar && (fields.kind==2 || fields.kind==3)) {
        u64 bound=bits(fields);
        if(bound<=mask) {
            if(fields.kind==2) { state.lower=max(state.lower,bound); }
            else { state.upper=min(state.upper,bound); }
        }
    } else if(is_known(item.code) && fields.scalar==scalar) {
        state.mask|=(u64(item.mask_low)|(u64(item.mask_high)<<32u64))&mask;
        state.fixed|=(u64(item.value_low)|(u64(item.value_high)<<32u64))&mask;
    }
    return state;
}

Pattern side_pattern(read dataset<Code> codes, read dataset<Fact> atoms, atomic dataset<Fact> arena,
                     Bag environment, Bag original, Bag aliases, u32 name, u32 scalar) on compute {
    u64 mask=scalar_mask(scalar);
    u64 order=bias(scalar);
    KnownState state=KnownState(0u64,mask,0u64,0u64);
    Span inherited=environment_for_name(atoms,environment,name);
    for(i in inherited.start..inherited.start+inherited.count) {
        state=collect_known(codes,state,unsafe_read(atoms,i),scalar,mask,order);
    }
    for(i in 0..original.count+aliases.count) {
        Fact item=joined_fact(atoms,arena,original,aliases,i);
        if(item.name==name) { state=collect_known(codes,state,item,scalar,mask,order); }
    }
    if(state.lower<=state.upper) {
        u64 different=state.lower^state.upper;
        different|=different>>1u64; different|=different>>2u64; different|=different>>4u64;
        different|=different>>8u64; different|=different>>16u64; different|=different>>32u64;
        u64 fixed=mask&~different;
        state.mask|=fixed;
        state.fixed|=(state.lower^order)&fixed;
    }
    return Pattern(state.mask,state.fixed);
}

Fact side_fact(read dataset<Fact> atoms, atomic dataset<Fact> arena, Bag left, Bag a, Bag right, Bag b, u32 i) on compute {
    u32 left_count=left.count+a.count;
    return i<left_count ? joined_fact(atoms,arena,left,a,i) : joined_fact(atoms,arena,right,b,i-left_count);
}

u32 common_representative(read dataset<u32> roots, atomic dataset<u32> work,
                          Class left, Class right, u32 name) on compute {
    u32 x=class_member(roots,work,left,name);
    u32 y=class_member(roots,work,right,name);
    if(x==NONE || y==NONE) { return name; }
    if(x==y) { return x; }
    for(i in 0..name) {
        if(class_member(roots,work,left,i)==x && class_member(roots,work,right,i)==y) { return i; }
    }
    return name;
}

Class projected_class(atomic dataset<u32> work, Graph graph, u32 side) on compute {
    u32 raw=word(work,graph.classes+2*graph.roots.count+2+side);
    return Class(raw!=0 ? graph.roots.start : graph.classes+side*graph.roots.count,raw);
}

Bag calculate_both(read dataset<Code> codes, read dataset<Fact> atoms, atomic dataset<Fact> arena, Operation input) on compute {
    Graph graph=input.graph;
    u32 position=graph.arena.start;
    Bag left=input.first;
    Bag right=input.second;
    u32 limit=graph.arena.count;
    Bag smaller=left.count<right.count ? left : right;
    Bag larger=left.count<right.count ? right : left;
    u32 count=larger.count;
    // Both input spans are sets. The scan of the other span decides
    // both conflict and whether this row is already in the union.
    for(i in 0..smaller.count) {
        Fact previous=fact_at(atoms,arena,smaller,i);
        Scan relation=scan_fact(codes,atoms,arena,larger,previous);
        if(relation.conflict) { return Bag(position,NONE,0); }
        if(relation.present) { continue; }
        if(count<limit) { write_fact(arena,position+count,previous); }
        count+=1;
    }
    if(count==larger.count) {
        return larger;
    }
    if(count>limit) { return Bag(position,OVERFLOW,0); }
    for(i in 0..larger.count) {
        Fact previous=fact_at(atoms,arena,larger,i);
        write_fact(arena,position+i,previous);
    }
    return Bag(position,count,0);
}

bool scan_can_split(Operation input, u32 lane_count) on compute {
    u32 small=min(input.first.count,input.second.count);
    u32 large=max(input.first.count,input.second.count);
    return lane_count>1 && small>1 && large<=input.graph.arena.count
        && small<=input.graph.arena.count-large;
}

Span lane_span(u32 length,u32 lane,u32 lane_count) on compute requires nonzero(lane_count) {
    u32 width=length/lane_count;
    u32 extra=length%lane_count;
    return Span(lane*width+min(lane,extra),width+(lane<extra ? 1 : 0));
}

ScanLane scan_conjunction(read dataset<Code> codes,read dataset<Fact> atoms,
                          atomic dataset<Fact> arena,Operation input,u32 lane,u32 lane_count) on compute requires nonzero(lane_count) {
    Bag left=input.first;
    Bag right=input.second;
    Bag smaller=left.count<right.count ? left : right;
    Bag larger=left.count<right.count ? right : left;
    Span facts=lane_span(smaller.count,lane,lane_count);
    u32 start=input.graph.arena.start+larger.count+facts.start;
    u32 added=0;
    u32 conflict=0;
    for(i in facts.start..facts.start+facts.count) {
        Fact fact=fact_at(atoms,arena,smaller,i);
        Scan relation=scan_fact(codes,atoms,arena,larger,fact);
        if(relation.conflict) {
            conflict=1;
            break;
        }
        if(!relation.present) {
            write_fact(arena,start+added,fact);
            added+=1;
        }
    }
    return ScanLane(added,conflict);
}

Bag merge_conjunction(read dataset<Fact> atoms,atomic dataset<Fact> arena,
                       read dataset<ScanLane> scans,Operation input,u32 graph_index,u32 lane_count) on compute requires nonzero(lane_count) {
    Bag left=input.first;
    Bag right=input.second;
    Bag smaller=left.count<right.count ? left : right;
    Bag larger=left.count<right.count ? right : left;
    u32 start=input.graph.arena.start;
    u32 count=larger.count;
    for(lane in 0..min(lane_count,smaller.count)) {
        ScanLane result=unsafe_read(scans,graph_index*lane_count+lane);
        if(result.conflict!=0) { return Bag(start,NONE,0); }
        Span facts=lane_span(smaller.count,lane,lane_count);
        Bag group=Bag(start+larger.count+facts.start,result.count,0);
        for(i in 0..group.count) {
            Fact value=fact_at(atoms,arena,group,i);
            write_fact(arena,start+count,value);
            count+=1;
        }
    }
    if(count==larger.count) { return larger; }
    for(i in 0..larger.count) {
        write_fact(arena,start+i,fact_at(atoms,arena,larger,i));
    }
    return Bag(start,count,0);
}

struct NodeResult { u32 status; Bag facts; u32 live_until; };

const u32 IMPOSSIBLE=1;
const u32 FACTS=2;
const u32 ATOM_FACTS=3;
const u32 FAILED=4;
const u32 RESULT_MASK=7;
const u32 CHECK_PENDING=8;
const u32 CHECK_VALID=16;
const u32 CHECK_INVALID=24;
const u32 CHECK_FAILED=32;

u32 node_slot(Graph graph, u32 node) on compute {
    return graph.state+4*node;
}

NodeResult result_at(read dataset<Node> nodes, atomic dataset<u32> work, Graph graph, u32 id) on compute {
    Node node=node_at(nodes,graph.nodes.start+id);
    if(node.kind==0) { return NodeResult(IMPOSSIBLE,Bag(0,0,0),0); }
    if(node.kind==1 || node.kind==4) { return NodeResult(FACTS,Bag(node.leaf.start,node.leaf.count,1),NONE); }
    u32 slot=node_slot(graph,id);
    u32 state=word(work,slot)&RESULT_MASK;
    return NodeResult(state,Bag(word(work,slot+1),word(work,slot+2),state==ATOM_FACTS ? 1 : 0),
                      word(work,slot+3));
}

bool empty_result(NodeResult result) on compute {
    return (result.status==FACTS || result.status==ATOM_FACTS) && result.facts.count==0;
}

void publish(atomic dataset<u32> work, u32 slot, NodeResult result) on compute {
    u32 status=result.status;
    if(status==FACTS && result.facts.raw!=0 && result.facts.count!=0) { status=ATOM_FACTS; }
    store(work,slot,status);
    store(work,slot+1,result.facts.start);
    store(work,slot+2,result.facts.count);
    store(work,slot+3,result.live_until);
}

Operation operand_view(read dataset<Node> nodes, atomic dataset<u32> work, Graph input,
                       Node node, NodePlan plan) on compute {
    Graph graph=input;
    graph.arena=Span(graph.arena.start+plan.facts_begin,plan.facts_limit);
    graph.projection=Span(graph.projection.start+plan.projection_begin,plan.projection_limit);
    graph.classes+=plan.class_begin;
    u32 left_kind=node_at(nodes,graph.nodes.start+node.left).kind;
    u32 right_kind=node_at(nodes,graph.nodes.start+node.right).kind;
    u32 left=left_kind==3 || left_kind==4 ? 1 : 0;
    u32 right=right_kind==3 || right_kind==4 ? 1 : 0;
    return Operation(graph,result_at(nodes,work,graph,node.left).facts,
                     result_at(nodes,work,graph,node.right).facts,left,right);
}

u32 addition_verdict(atomic dataset<u32> work, Graph graph, u32 child,
                     u32 disjunction, Bag facts) on compute {
    if(disjunction==0 || facts.count==0) { return CHECK_VALID; }
    return word(work,node_slot(graph,child))&~RESULT_MASK;
}

u32 conjunction_verdict(atomic dataset<u32> work, Node node, Operation op) on compute {
    u32 left=addition_verdict(work,op.graph,node.left,op.left_disjunction,op.first);
    u32 right=addition_verdict(work,op.graph,node.right,op.right_disjunction,op.second);
    if(left==CHECK_INVALID || right==CHECK_INVALID) { return CHECK_INVALID; }
    if(left==CHECK_FAILED || right==CHECK_FAILED) { return CHECK_FAILED; }
    return left==CHECK_VALID && right==CHECK_VALID ? CHECK_VALID : CHECK_PENDING;
}

bool claim_additions(atomic dataset<u32> work, u32 slot) on compute {
    if(slot>=work.length) { return false; }
    u32 state=atomic_load(work[slot],relaxed);
    if((state&~RESULT_MASK)!=0) { return false; }
    return atomic_compare_exchange(work[slot],state,state|CHECK_PENDING,relaxed,relaxed)==state;
}

void finish_additions(atomic dataset<u32> work, u32 slot, u32 verdict) on compute {
    u32 published=word(work,slot)&RESULT_MASK;
    store(work,slot,published|verdict);
}

u32 addition_classes(Operation op, u32 side) on compute {
    // Each claimed operand has a private class span in its owning conjunction.
    return op.graph.classes+(side!=0 && op.left_disjunction!=0 ? op.graph.roots.count : 0);
}

void prepare_additions(read dataset<Code> codes, read dataset<u32> roots, read dataset<Fact> atoms,
                       atomic dataset<u32> work, atomic dataset<Fact> arena, Node node,
                       Operation op, u32 side) on compute {
    Bag facts=side==0 ? op.first : op.second;
    classes_for(codes,roots,work,atoms,arena,op.graph,facts,addition_classes(op,side),false);
    u32 child=side==0 ? node.left : node.right;
    // The next dispatch checks immutable alias classes. A lane that finds a
    // contradiction can replace this verdict without allocating per-lane data.
    finish_additions(work,node_slot(op.graph,child),CHECK_VALID);
}

void check_additions(read dataset<Code> codes, read dataset<u32> roots, read dataset<Fact> atoms,
                     atomic dataset<u32> work, atomic dataset<Fact> arena, Node node,
                     Operation op, u32 side, u32 lane, u32 lane_count) on compute requires nonzero(lane_count) {
    Bag facts=side==0 ? op.first : op.second;
    Span rows=lane_span(facts.count,lane,lane_count);
    if(rows.count==0) { return; }
    u32 child=side==0 ? node.left : node.right;
    u32 child_slot=node_slot(op.graph,child);
    if((word(work,child_slot)&~RESULT_MASK)==CHECK_INVALID) { return; }
    Class classes=Class(addition_classes(op,side),0);
    Bag env=Bag(op.graph.environment.start,op.graph.environment.count,1);
    if(internally_inconsistent(codes,roots,work,atoms,arena,classes,facts,rows)
       || cross_conflict(codes,atoms,arena,env,facts,rows)) {
        finish_additions(work,child_slot,CHECK_INVALID);
    }
}

bool includes_term(read dataset<Fact> atoms, atomic dataset<Fact> arena,
                   Bag original, Bag projected, Fact term) on compute {
    return contains(atoms,arena,original,term) || contains(atoms,arena,projected,term);
}

bool in_intersection(read dataset<Fact> atoms, atomic dataset<Fact> arena,
                     Bag left, Bag a, Bag right, Bag b, Fact term) on compute {
    return includes_term(atoms,arena,left,a,term) && includes_term(atoms,arena,right,b,term);
}

void emit_common_fact(atomic dataset<u32> work, atomic dataset<Fact> arena,
                      Graph graph, u32 slot, Fact fact) on compute {
    u32 count_slot=slot+2;
    if(count_slot<work.length) {
        // The fact has one logical producer. Reserve a unique index within this
        // operation's live span, independently of the order of lane completion.
        u32 at=atomic_add(work[count_slot],1,relaxed);
        if(at<graph.arena.count) { write_fact(arena,graph.arena.start+at,fact); }
        else { store(work,slot,FAILED); }
    }
}

struct CommonInput { Bag original; Bag projected; };

u32 common_input_count(CommonInput input) on compute {
    return input.original.count+input.projected.count;
}

void index_common_input(read dataset<Fact> atoms, atomic dataset<Fact> arena, atomic dataset<u32> work,
                         Graph graph, Bag original, u32 side, u32 lane, u32 width) on compute
                         requires nonzero(width) {
    u32 names=graph.roots.count;
    u32 count=word(work,graph.classes+2*names+side);
    if(count==OVERFLOW || names==0) { return; }
    Bag projected=Bag(graph.projection.start+side*graph.projection.count,count,0);
    u32 spans=projection_source_spans(graph,side);
    Span rows=lane_span(original.count+projected.count,lane,width);
    for(row in rows.start..rows.start+rows.count) {
        u32 name=row<original.count ? input_fact_name(atoms,arena,original,row) :
                                      input_fact_name(atoms,arena,projected,row-original.count);
        if(name<names) {
            u32 first=spans+2*name;
            if(first<work.length && first+1<work.length) {
                atomic_min(work[first],row,relaxed);
                atomic_max(work[first+1],row+1,relaxed);
            }
        }
    }
}

CommonInput common_named_prefix(atomic dataset<u32> work, Graph graph, CommonInput input,
                                u32 side, u32 name, u32 length) on compute {
    u32 end=length;
    u32 start=0;
    if(name<graph.roots.count) {
        u32 span=projection_source_spans(graph,side)+2*name;
        end=min(end,word(work,span+1));
        if(end!=0) { start=min(end,word(work,span)); }
    }
    u32 begin_original=min(start,input.original.count);
    u32 end_original=min(end,input.original.count);
    u32 begin_projected=start-begin_original;
    u32 end_projected=end-end_original;
    return CommonInput(
        Bag(input.original.start+begin_original,end_original-begin_original,input.original.raw),
        Bag(input.projected.start+begin_projected,end_projected-begin_projected,input.projected.raw));
}

bool known_origin_in(read dataset<Fact> atoms, atomic dataset<Fact> arena,
                     CommonInput input, Fact key) on compute {
    for(row in 0..common_input_count(input)) {
        Fact prior=joined_fact(atoms,arena,input.original,input.projected,row);
        if(prior.name==key.name && prior.code==key.code) { return true; }
    }
    return false;
}

void compute_common_terms(read dataset<Code> codes, read dataset<Fact> atoms,
                          atomic dataset<u32> work, atomic dataset<Fact> arena,
                          Operation op, Bag a, Bag b, u32 slot, Span rows) on compute {
    Bag left=op.first;
    Bag right=op.second;
    Bag env=Bag(op.graph.environment.start,op.graph.environment.count,1);
    for(i in rows.start..rows.start+rows.count) {
        Fact term=joined_fact(atoms,arena,left,a,i);
        CommonInput l=common_named_prefix(work,op.graph,CommonInput(left,a),0,term.name,left.count+a.count);
        CommonInput r=common_named_prefix(work,op.graph,CommonInput(right,b),1,term.name,right.count+b.count);
        // The left row owns its exact contribution to intersection.
        if(includes_term(atoms,arena,r.original,r.projected,term)) {
            emit_common_fact(work,arena,op.graph,slot,term);
        }
        Code goal=code_at(codes,term.code);
        if((goal.kind!=2 && goal.kind!=3) ||
           projected_bound(codes,atoms,arena,l.original,l.projected,term.name,goal).code!=term.code) { continue; }
        Fact other=projected_bound(codes,atoms,arena,r.original,r.projected,term.name,goal);
        if(other.code==NONE) { continue; }
        Fact limit_fact=stronger(goal,code_at(codes,other.code)) ? other : term;
        if(in_intersection(atoms,arena,l.original,l.projected,r.original,r.projected,limit_fact)) { continue; }
        Code limit_type=code_at(codes,limit_fact.code);
        Span inherited=environment_for_name(atoms,env,term.name);
        Fact implied=best_bound(codes,atoms,arena,Bag(inherited.start,inherited.count,1),term.name,goal);
        if(implied.code==NONE || !stronger(code_at(codes,implied.code),limit_type)) {
            emit_common_fact(work,arena,op.graph,slot,limit_fact);
        }
    }
}

void compute_common_equalities(read dataset<u32> roots, read dataset<Fact> atoms,
                               atomic dataset<u32> work, atomic dataset<Fact> arena,
                               Operation op, Bag a, Bag b, u32 slot, Span names) on compute {
    Class l=projected_class(work,op.graph,0);
    Class r=projected_class(work,op.graph,1);
    Bag env=Bag(op.graph.environment.start,op.graph.environment.count,1);
    for(name in names.start..names.start+names.count) {
        u32 rep=common_representative(roots,work,l,r,name);
        if(rep==name) { continue; }
        Fact fact=plain_fact(rep,name,0);
        if(environment_contains(atoms,env,fact)) { continue; }
        CommonInput left=common_named_prefix(work,op.graph,CommonInput(op.first,a),0,rep,op.first.count+a.count);
        CommonInput right=common_named_prefix(work,op.graph,CommonInput(op.second,b),1,rep,op.second.count+b.count);
        if(!in_intersection(atoms,arena,left.original,left.projected,right.original,right.projected,fact)) {
            emit_common_fact(work,arena,op.graph,slot,fact);
        }
    }
}

void compute_common_known_bits(read dataset<Code> codes, read dataset<Fact> atoms,
                               atomic dataset<u32> work, atomic dataset<Fact> arena,
                               Operation op, Bag a, Bag b, u32 slot, Span rows) on compute {
    Bag left=op.first;
    Bag right=op.second;
    Bag env=Bag(op.graph.environment.start,op.graph.environment.count,1);
    for(i in rows.start..rows.start+rows.count) {
        Fact key=side_fact(atoms,arena,left,a,right,b,i);
        if(!is_known(key.code)) { continue; }
        u32 left_count=left.count+a.count;
        u32 right_count=right.count+b.count;
        CommonInput left_prefix=common_named_prefix(work,op.graph,CommonInput(left,a),0,key.name,min(i,left_count));
        if(known_origin_in(atoms,arena,left_prefix,key)) { continue; }
        CommonInput right_prefix=common_named_prefix(work,op.graph,CommonInput(right,b),1,key.name,i-min(i,left_count));
        if(known_origin_in(atoms,arena,right_prefix,key)) { continue; }
        u32 scalar=key.code-CONSTANT;
        CommonInput left_named=common_named_prefix(work,op.graph,CommonInput(left,a),0,key.name,left_count);
        CommonInput right_named=common_named_prefix(work,op.graph,CommonInput(right,b),1,key.name,right_count);
        Pattern l=side_pattern(codes,atoms,arena,env,left_named.original,left_named.projected,key.name,scalar);
        Pattern r=side_pattern(codes,atoms,arena,env,right_named.original,right_named.projected,key.name,scalar);
        u64 mask=l.mask&r.mask&~(l.fixed^r.fixed);
        if(mask==0u64) { continue; }
        u64 fixed=l.fixed&mask;
        Fact result=Fact(key.name,NONE,key.code,u32(mask),u32(mask>>32u64),u32(fixed),u32(fixed>>32u64));
        if(!environment_contains(atoms,env,result) &&
           !in_intersection(atoms,arena,left_named.original,left_named.projected,right_named.original,right_named.projected,result)) {
            emit_common_fact(work,arena,op.graph,slot,result);
        }
    }
}

void compute_common(read dataset<Code> codes,read dataset<u32> roots,read dataset<Fact> atoms,
                    atomic dataset<u32> work,atomic dataset<Fact> arena,
                    Operation op,u32 slot,u32 side,u32 lane,u32 lane_count) on compute requires nonzero(lane_count) {
    Graph graph=op.graph;
    u32 meta=graph.classes+2*graph.roots.count;
    Bag a=Bag(graph.projection.start,word(work,meta),0);
    Bag b=Bag(graph.projection.start+graph.projection.count,word(work,meta+1),0);
    if(a.count==OVERFLOW || b.count==OVERFLOW) {
        if(side==0 && lane==0) { store(work,slot,FAILED); }
        return;
    }
    u32 left_count=op.first.count+a.count;
    if(side==0) {
        compute_common_terms(codes,atoms,work,arena,op,a,b,slot,lane_span(left_count,lane,lane_count));
    } else {
        u32 total=left_count+op.second.count+b.count;
        compute_common_equalities(roots,atoms,work,arena,op,a,b,slot,lane_span(graph.roots.count,lane,lane_count));
        compute_common_known_bits(codes,atoms,work,arena,op,a,b,slot,lane_span(total,lane,lane_count));
    }
}

void publish_facts(read dataset<Fact> atoms, atomic dataset<Fact> arena,
                   atomic dataset<u32> work, u32 slot, Operation op, NodePlan plan,
                   NodeResult left, NodeResult right, Bag input) on compute {
    Bag facts=input;
    if(facts.count==NONE) {
        publish(work,slot,NodeResult(IMPOSSIBLE,Bag(0,0,0),0));
        return;
    }
    if(facts.count==OVERFLOW || facts.count>plan.facts_limit) {
        publish(work,slot,NodeResult(FAILED,Bag(0,0,0),0));
        return;
    }
    if(facts.count==0) {
        publish(work,slot,NodeResult(FACTS,Bag(0,0,0),0));
        return;
    }
    if(facts.raw!=0) {
        publish(work,slot,NodeResult(FACTS,facts,NONE));
        return;
    }

    u32 start=op.graph.arena.start;
    u32 live_until=plan.last_use;
    if(facts.start!=start) {
        // The physical owner travels with aliases. If its span is released sooner
        // than this result's final reader, materialize into this operation's span.
        u32 source_until=facts.start==left.facts.start && left.facts.raw==0 &&
                         left.facts.count!=0 ? left.live_until : right.live_until;
        if(source_until>=live_until) {
            live_until=source_until;
        } else {
            for(i in 0..facts.count) { write_fact(arena,start+i,fact_at(atoms,arena,facts,i)); }
            facts.start=start;
        }
    }
    publish(work,slot,NodeResult(FACTS,facts,live_until));
}

void solve_leaf_scope(read dataset<Code> codes, read dataset<Fact> atoms,
                      atomic dataset<u32> work, atomic dataset<Fact> arena,
                      Graph graph, Span leaf, NodePlan plan, u32 slot) on compute {
    let environment=Bag(graph.environment.start,graph.environment.count,1);
    Bag additions=Bag(graph.arena.start+plan.facts_begin,0,0);
    for (index in leaf.start..leaf.start+leaf.count) {
        let fact=unsafe_read(atoms,index);
        if (!environment_contains(atoms,environment,fact)) {
            write_fact(arena,additions.start+additions.count,fact);
            additions.count+=1;
        }
    }
    if (cross_conflict(codes,atoms,arena,environment,additions,Span(0,additions.count))) {
        publish(work,slot,NodeResult(IMPOSSIBLE,Bag(0,0,0),0));
        return;
    }
    publish(work,slot,NodeResult(FACTS,additions,plan.last_use));
}

u32 prepare_operation(read dataset<Code> codes,
                      read dataset<Node> nodes, read dataset<Fact> atoms,
                      atomic dataset<u32> work, atomic dataset<Fact> arena,
                      Graph graph, Node node, NodePlan plan, u32 id, u32 lane_count) on compute {
    u32 slot=node_slot(graph,id);
    if (node.kind==5) {
        solve_leaf_scope(codes,atoms,work,arena,graph,node.leaf,plan,slot);
        return 0;
    }
    NodeResult left=result_at(nodes,work,graph,node.left);
    NodeResult right=result_at(nodes,work,graph,node.right);
    if(node.kind==2 && (left.status==IMPOSSIBLE || right.status==IMPOSSIBLE)) {
        publish(work,slot,NodeResult(IMPOSSIBLE,Bag(0,0,0),0));
        return 0;
    }
    if(node.kind==3 && graph.environment.count==0 && (empty_result(left) || empty_result(right))) {
        publish(work,slot,NodeResult(FACTS,Bag(0,0,0),0));
        return 0;
    }
    if(left.status==FAILED || right.status==FAILED) {
        publish(work,slot,NodeResult(FAILED,Bag(0,0,0),0));
        return 0;
    }
    Operation op=operand_view(nodes,work,graph,node,plan);
    if(node.kind==3) {
        if(left.status==IMPOSSIBLE || right.status==IMPOSSIBLE) {
            Bag result=left.status==right.status ? Bag(0,NONE,0) :
                       (left.status==IMPOSSIBLE ? right.facts : left.facts);
            publish_facts(atoms,arena,work,slot,op,plan,left,right,result);
            return 0;
        }
        return 3;
    }
    u32 verdict=conjunction_verdict(work,node,op);
    if(verdict==CHECK_INVALID || verdict==CHECK_FAILED) {
        publish(work,slot,NodeResult(verdict==CHECK_INVALID ? IMPOSSIBLE : FAILED,Bag(0,0,0),0));
        return 0;
    }
    if(verdict==CHECK_PENDING || scan_can_split(op,lane_count)) { return 2; }
    Bag result=calculate_both(codes,atoms,arena,op);
    publish_facts(atoms,arena,work,slot,op,plan,left,right,result);
    return 0;
}

void export_result(read dataset<Node> nodes, read dataset<Fact> atoms, atomic dataset<u32> work,
                   atomic dataset<Fact> arena, atomic dataset<Fact> exported,
                   Graph graph, u32 node, u32 start) on compute {
    if (start>=exported.length) { return; }
    NodeResult result=result_at(nodes,work,graph,node);
    atomic_store(exported[start].name,result.status,relaxed);
    atomic_store(exported[start].another,result.facts.count,relaxed);
    if (result.status==FACTS || result.status==ATOM_FACTS) {
        for (i in 0..result.facts.count) {
            u32 at=start+1+i;
            if (at<exported.length) {
                Fact fact=fact_at(atoms,arena,result.facts,i);
                atomic_store(exported[at].name,fact.name,relaxed);
                atomic_store(exported[at].another,fact.another,relaxed);
                atomic_store(exported[at].code,fact.code,relaxed);
                atomic_store(exported[at].mask_low,fact.mask_low,relaxed);
                atomic_store(exported[at].mask_high,fact.mask_high,relaxed);
                atomic_store(exported[at].value_low,fact.value_low,relaxed);
                atomic_store(exported[at].value_high,fact.value_high,relaxed);
            }
        }
    }
}

u32 side_item(atomic dataset<u32> work, u32 offsets, u32 count, u32 lane) on compute {
    u32 first=0;
    u32 last=count;
    while(first<last) {
        u32 middle=first+(last-first)/2;
        if(lane<word(work,offsets+middle)) { last=middle; }
        else { first=middle+1; }
    }
    return first;
}

void evaluate(read dataset<Graph> graphs, read dataset<Node> nodes,
              read dataset<Fact> atoms, read dataset<Code> codes, read dataset<u32> roots,
              read dataset<NodePlan> plans, read dataset<Span> layers, read dataset<GraphJob> jobs,
              read dataset<array<u32,0>> candidates, inout dataset<LayerClock,1> clock,
              atomic dataset<u32> work, atomic dataset<Fact> arena,
              inout dataset<PhaseJob> queue, inout dataset<Count,1> ready,
              inout dataset<SideJob> sides, inout dataset<SideCount,1> side_count,
              inout dataset<ScanLane> scans, atomic dataset<Fact> exported,
              read dataset<array<u32,0>> side_lanes, u32 lane_count) on compute {
    clear_prefix(queue,ready.value);
    clear_prefix(sides,side_count.value);
    // The current layer publishes exactly the immutable jobs ready to enter the queues.
    parallel(slot in candidates) {
        if(index()<unsafe_read(clock,0).count) {
            Span layer=unsafe_read(layers,unsafe_read(clock,0).depth);
            u32 offset=index();
            GraphJob job=unsafe_read(jobs,layer.start+offset);
            Graph graph=unsafe_read(graphs,job.graph);
            Node node=node_at(nodes,graph.nodes.start+job.node);
            NodePlan plan=unsafe_read(plans,graph.plans+job.node);
            u32 kind=prepare_operation(codes,nodes,atoms,work,arena,graph,node,plan,job.node,lane_count);
            if(kind!=0) {
                bool accepted=append(queue,ready.value,PhaseJob(job.graph,job.node,kind));
                if(!accepted) {
                    publish(work,node_slot(graph,job.node),NodeResult(FAILED,Bag(0,0,0),0));
                    kind=0;
                }
            }
            if(kind==3) {
                bool first=append(sides,side_count.value,SideJob(job.graph,job.node,0));
                bool second=append(sides,side_count.value,SideJob(job.graph,job.node,1));
                if(!first || !second) {
                    publish(work,node_slot(graph,job.node),NodeResult(FAILED,Bag(0,0,0),0));
                }
            } else if(kind==2) {
                Operation op=operand_view(nodes,work,graph,node,plan);
                for(side in 0..2) {
                    u32 child=side==0 ? node.left : node.right;
                    u32 disjunction=side==0 ? op.left_disjunction : op.right_disjunction;
                    Bag facts=side==0 ? op.first : op.second;
                    u32 child_state=node_slot(graph,child);
                    if(disjunction!=0 && facts.count!=0 && claim_additions(work,child_state)) {
                        bool accepted=append(sides,side_count.value,SideJob(job.graph,job.node,side));
                        if(!accepted) { finish_additions(work,child_state,CHECK_FAILED); }
                    }
                }
            }
            if (kind==0) { export_result(nodes,atoms,work,arena,exported,graph,job.node,plan.export_start); }
        }
    }
    parallel(job in prefix(sides,side_count.value)) {
        Graph graph=unsafe_read(graphs,job.graph);
        Node node=node_at(nodes,graph.nodes.start+job.node);
        NodePlan plan=unsafe_read(plans,graph.plans+job.node);
        Operation op=operand_view(nodes,work,graph,node,plan);
        if(node.kind==3) { build_side(codes,roots,work,atoms,arena,op,job.side); }
        else { prepare_additions(codes,roots,atoms,work,arena,node,op,job.side); }
    }
    // The ready sides own disjoint ranges in the zero-storage dispatch domain.
    // Projection uses one invocation per target name. Conflict scans use the
    // device's existing scan width.
    parallel(count in side_count) {
        u32 offsets=work.length-arena.length-sides.length;
        u32 end=0;
        for(item in 0..count.value) {
            SideJob job=unsafe_read(sides,item);
            Graph graph=unsafe_read(graphs,job.graph);
            Node node=node_at(nodes,graph.nodes.start+job.node);
            end+=node.kind==3 ? max(graph.roots.count,u32(1)) : lane_count;
            store(work,offsets+item,end);
        }
        count.work=end;
    }
    parallel(side_lane in side_lanes) {
        if(index()<unsafe_read(side_count,0).work) {
            u32 at=index();
            u32 offsets=work.length-arena.length-sides.length;
            u32 item=side_item(work,offsets,unsafe_read(side_count,0).value,at);
            SideJob job=unsafe_read(sides,item);
            u32 start=item==0 ? 0 : word(work,offsets+item-1);
            u32 local=at-start;
            Graph graph=unsafe_read(graphs,job.graph);
            Node node=node_at(nodes,graph.nodes.start+job.node);
            NodePlan plan=unsafe_read(plans,graph.plans+job.node);
            Operation op=operand_view(nodes,work,graph,node,plan);
            if(node.kind==3) {
                if(local<graph.roots.count) { expand_side(codes,roots,work,atoms,arena,op,job.side,local); }
            } else if(lane_count!=0) { check_additions(codes,roots,atoms,work,arena,node,op,job.side,local,lane_count); }
        }
    }
    // Only after projection has finished may the common index reuse its source spans.
    parallel(side_lane in side_lanes) {
        if(index()<unsafe_read(side_count,0).work) {
            u32 at=index();
            SideCount count=unsafe_read(side_count,0);
            u32 offsets=work.length-arena.length-sides.length;
            u32 item=side_item(work,offsets,count.value,at);
            SideJob job=unsafe_read(sides,item);
            Graph graph=unsafe_read(graphs,job.graph);
            Node node=node_at(nodes,graph.nodes.start+job.node);
            u32 start=item==0 ? 0 : word(work,offsets+item-1);
            u32 local=at-start;
            if(node.kind==3 && local<graph.roots.count) {
                graph.classes+=unsafe_read(plans,graph.plans+job.node).class_begin;
                u32 span=projection_source_spans(graph,job.side)+2*local;
                store(work,span,NONE);
                store(work,span+1,0);
            }
        }
    }
    parallel(side_lane in side_lanes) {
        if(index()<unsafe_read(side_count,0).work) {
            u32 at=index();
            SideCount count=unsafe_read(side_count,0);
            u32 offsets=work.length-arena.length-sides.length;
            u32 item=side_item(work,offsets,count.value,at);
            SideJob job=unsafe_read(sides,item);
            Graph graph=unsafe_read(graphs,job.graph);
            Node node=node_at(nodes,graph.nodes.start+job.node);
            if(node.kind==3) {
                u32 start=item==0 ? 0 : word(work,offsets+item-1);
                u32 width=word(work,offsets+item)-start;
                if(width!=0) {
                    NodePlan plan=unsafe_read(plans,graph.plans+job.node);
                    Operation op=operand_view(nodes,work,graph,node,plan);
                    Bag original=job.side==0 ? op.first : op.second;
                    index_common_input(atoms,arena,work,op.graph,original,job.side,at-start,width);
                }
            }
        }
    }
    // The projected inputs are immutable here. Reuse both scheduled sides
    // to distribute the independent common facts across their existing ranges.
    parallel(side_lane in side_lanes) {
        if(index()<unsafe_read(side_count,0).work) {
            u32 at=index();
            SideCount count=unsafe_read(side_count,0);
            u32 offsets=work.length-arena.length-sides.length;
            u32 item=side_item(work,offsets,count.value,at);
            SideJob job=unsafe_read(sides,item);
            Graph graph=unsafe_read(graphs,job.graph);
            Node node=node_at(nodes,graph.nodes.start+job.node);
            if(node.kind==3) {
                u32 start=item==0 ? 0 : word(work,offsets+item-1);
                u32 width=word(work,offsets+item)-start;
                if(width!=0) {
                    NodePlan plan=unsafe_read(plans,graph.plans+job.node);
                    Operation op=operand_view(nodes,work,graph,node,plan);
                    compute_common(codes,roots,atoms,work,arena,op,node_slot(graph,job.node),job.side,at-start,width);
                }
            }
        }
    }
    parallel(scan in scans) {
        if(lane_count!=0) {
            u32 at=index();
            u32 item=at/lane_count;
            if(item<unsafe_read(ready,0).value) {
                PhaseJob job=unsafe_read(queue,item);
                Graph graph=unsafe_read(graphs,job.graph);
                Node node=node_at(nodes,graph.nodes.start+job.node);
                NodePlan plan=unsafe_read(plans,graph.plans+job.node);
                Operation op=operand_view(nodes,work,graph,node,plan);
                u32 lane=at%lane_count;
                if(job.kind==2 && conjunction_verdict(work,node,op)==CHECK_VALID &&
                   scan_can_split(op,lane_count) && lane<min(op.first.count,op.second.count)) {
                    scan=scan_conjunction(codes,atoms,arena,op,lane,lane_count);
                }
            }
        }
    }
    parallel(job in prefix(queue,ready.value)) {
        Graph graph=unsafe_read(graphs,job.graph);
        u32 slot=node_slot(graph,job.node);
        NodePlan plan=unsafe_read(plans,graph.plans+job.node);
        if(word(work,slot)!=FAILED) {
            Node node=node_at(nodes,graph.nodes.start+job.node);
            Operation op=operand_view(nodes,work,graph,node,plan);
            Bag result=Bag(op.graph.arena.start,0,0);
            if(job.kind==2) {
                u32 verdict=conjunction_verdict(work,node,op);
                if(verdict!=CHECK_VALID) {
                    result.count=verdict==CHECK_INVALID ? NONE : OVERFLOW;
                } else if(scan_can_split(op,lane_count) && lane_count>1) {
                    result=merge_conjunction(atoms,arena,scans,op,index(),lane_count);
                } else {
                    result=calculate_both(codes,atoms,arena,op);
                }
            } else {
                result.count=word(work,slot+2);
            }
            publish_facts(atoms,arena,work,slot,op,plan,result_at(nodes,work,graph,node.left),
                          result_at(nodes,work,graph,node.right),result);
        }
        export_result(nodes,atoms,work,arena,exported,graph,job.node,plan.export_start);
    }
    parallel(step in clock) {
        u32 next=step.depth+1;
        step.depth=next;
        step.count=next<layers.length ? unsafe_read(layers,next).count : 0;
    }
}
