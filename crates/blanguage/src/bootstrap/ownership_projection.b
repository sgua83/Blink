module bootstrap.ownership_projection;
import codec.builtin_type;

address at(address base,u64 offset) on cpu {return unsafe_address(address_bits(base)+offset);}
ExprNode expression(Source source,ExprRef reference) on cpu {return unsafe_position<ExprNode>(at(source.nodes,reference.offset));}
Bytes text(Source source,Text name) on cpu {return Bytes(at(name.kind==0 ? source.source : source.stored,name.range.start),name.range.end-name.range.start);}
extern "C" PlaceRoot place_root(Source source) on cpu {
    Bytes absent=Bytes(address(),0u64);
    ExprRef current=source.expression;
    while(true){
        ExprNode node=expression(source,current);
        match(node.kind){
            ExprKind::Name(name){return PlaceRoot(text(source,name),PlaceRootKind::Named);}
            ExprKind::Member(value){current=value.base;}
            ExprKind::Index(value){current=value.base;}
            ExprKind::Specialize(value){
                PlaceRootKind kind=unsafe_position_name(text(source,value.name)) ? PlaceRootKind::Address : PlaceRootKind::Temporary;
                return PlaceRoot(absent,kind);
            }
            ExprKind::Call(unused){return PlaceRoot(absent,PlaceRootKind::Temporary);}
            ExprKind::Invoke(unused){return PlaceRoot(absent,PlaceRootKind::Temporary);}
            ExprKind::Construct(unused){return PlaceRoot(absent,PlaceRootKind::Temporary);}
            ExprKind::Target(unused){return PlaceRoot(absent,PlaceRootKind::Temporary);}
            ExprKind::Select(unused){return PlaceRoot(absent,PlaceRootKind::Temporary);}
            ExprKind::Number(unused){break;}
            ExprKind::StaticU32(unused){break;}
            ExprKind::Bool(unused){break;}
            ExprKind::FunctionRef(unused){break;}
            ExprKind::Cooperate(unused){break;}
            ExprKind::Unary(unused){break;}
            ExprKind::Binary(unused){break;}
        }
    }
    return PlaceRoot(absent,PlaceRootKind::Other);
}
u8 byte(Bytes value,u64 index) on cpu {return unsafe_position<u8>(at(value.data,index));}
bool same(Bytes left,Bytes right) on cpu {
    if(left.count!=right.count){return false;}
    u64 i=0u64;
    while(i<left.count){if(byte(left,i)!=byte(right,i)){return false;}i+=1u64;}
    return true;
}
extern "C" LoopIndexSelection loop_index(Source source, bool preserve_value, address context,
    cfn<LoopIndexBinding,address,Bytes> bind, cfn<LoopIndexWrite,address,u64> write, u64 count) on cpu
    requires nonzero(bind) requires nonzero(write) {
    match (expression(source, source.expression).kind) {
        ExprKind::StaticU32(value) { return LoopIndexSelection::Constant(value); }
        ExprKind::Number(value) {
            Bytes spelling = text(source, value);
            Literal decoded = decode(spelling.data, spelling.count, false);
            if (decoded.error != LiteralError::None) {
                return LoopIndexSelection::Invalid(LoopIndexLiteral(value, decoded));
            }
            if (decoded.kind == BuiltinScalar::U32) { return LoopIndexSelection::Constant(u32(decoded.bits)); }
            return LoopIndexSelection::Missing();
        }
        ExprKind::Name(value) {
            Bytes name = text(source, value);
            LoopIndexBinding binding = bind(context, name);
            if (binding == LoopIndexBinding::Missing) { return LoopIndexSelection::Missing(); }
            if (preserve_value && binding == LoopIndexBinding::Value) { return LoopIndexSelection::Operand(); }
            u64 i = 0u64;
            while (i < count) {
                match (write(context, i)) {
                    LoopIndexWrite::Unchanged() {}
                    LoopIndexWrite::External() { return LoopIndexSelection::Missing(); }
                    LoopIndexWrite::Memory(changed) {
                        if (changed != 0) { return LoopIndexSelection::Missing(); }
                    }
                    LoopIndexWrite::Position(position) {
                        PlaceRoot root = place_root(position);
                        if (root.kind == PlaceRootKind::Address
                            || (root.kind == PlaceRootKind::Named && same(root.name, name))) {
                            return LoopIndexSelection::Missing();
                        }
                    }
                }
                i += 1u64;
            }
            return LoopIndexSelection::Bound();
        }
        ExprKind::Bool(unused) {}
        ExprKind::Member(unused) {}
        ExprKind::Index(unused) {}
        ExprKind::Call(unused) {}
        ExprKind::Invoke(unused) {}
        ExprKind::Construct(unused) {}
        ExprKind::Specialize(unused) {}
        ExprKind::FunctionRef(unused) {}
        ExprKind::Cooperate(unused) {}
        ExprKind::Target(unused) {}
        ExprKind::Unary(unused) {}
        ExprKind::Binary(unused) {}
        ExprKind::Select(unused) {}
    }
    return LoopIndexSelection::Missing();
}

extern "C" WriteProjectionHead write_projection_path(Source source, bool address_projection, address context,
    cfn<bool,address,ExprRef,Optional<Text>> anchor, cfn<void,address,WriteProjectionStep> push) on cpu
    requires nonzero(anchor) requires nonzero(push) {
    ExprRef current = source.expression;
    ExprNode node = expression(source, current);
    while (true) {
        match (node.kind) {
            ExprKind::Name(name) { return WriteProjectionHead::Name(name); }
            ExprKind::Member(value) {
                push(context, WriteProjectionStep::Member(WriteProjectionMember(current, value.field)));
                current = value.base;
                node = expression(source, current);
            }
            ExprKind::Index(value) {
                Optional<Text> name = Optional<Text>(0, Text(0, Span(0u64, 0u64)));
                ExprNode base = expression(source, value.base);
                match (base.kind) {
                    ExprKind::Name(root) { name = Optional<Text>(1, root); }
                    ExprKind::Bool(unused) {}
                    ExprKind::Member(unused) {}
                    ExprKind::Index(unused) {}
                    ExprKind::Call(unused) {}
                    ExprKind::Invoke(unused) {}
                    ExprKind::Construct(unused) {}
                    ExprKind::Specialize(unused) {}
                    ExprKind::FunctionRef(unused) {}
                    ExprKind::Cooperate(unused) {}
                    ExprKind::Target(unused) {}
                    ExprKind::Unary(unused) {}
                    ExprKind::Binary(unused) {}
                    ExprKind::Select(unused) {}
                    ExprKind::StaticU32(unused) {}
                    ExprKind::Number(unused) {}
                }
                if (anchor(context, value.base, name)) {
                    return WriteProjectionHead::Anchor(value.index);
                }
                push(context, WriteProjectionStep::Index(WriteProjectionIndex(current, value.index)));
                current = value.base;
                node = base;
            }
            ExprKind::Specialize(value) {
                if (address_projection && value.arguments.count == 1u64
                    && unsafe_position_name(text(source, value.name))) {
                    return WriteProjectionHead::Address(WriteProjectionAddress(current, value.types));
                }
                return WriteProjectionHead::Missing();
            }
            ExprKind::Bool(unused) { return WriteProjectionHead::Missing(); }
            ExprKind::Call(unused) { return WriteProjectionHead::Missing(); }
            ExprKind::Invoke(unused) { return WriteProjectionHead::Missing(); }
            ExprKind::Construct(unused) { return WriteProjectionHead::Missing(); }
            ExprKind::FunctionRef(unused) { return WriteProjectionHead::Missing(); }
            ExprKind::Cooperate(unused) { return WriteProjectionHead::Missing(); }
            ExprKind::Target(unused) { return WriteProjectionHead::Missing(); }
            ExprKind::Unary(unused) { return WriteProjectionHead::Missing(); }
            ExprKind::Binary(unused) { return WriteProjectionHead::Missing(); }
            ExprKind::Select(unused) { return WriteProjectionHead::Missing(); }
            ExprKind::StaticU32(unused) { return WriteProjectionHead::Missing(); }
            ExprKind::Number(unused) { return WriteProjectionHead::Missing(); }
        }
    }
}

Projection absent() on cpu {return Projection(unsafe_address(0u64),Text(0,Span(0u64,0u64)),0);}
KnownIndex decimal(Bytes value) on cpu {
    u64 i=0u64;
    if(value.count!=0u64&&byte(value,0u64)==u8(43)){i=1u64;}
    if(i==value.count){return KnownIndex(0,0);}
    u32 result=0;
    while(i<value.count){
        u32 digit=u32(byte(value,i));
        if(digit<48||digit>57){return KnownIndex(0,0);}
        digit-=48;
        if(result>429496729||(result==429496729&&digit>5)){return KnownIndex(0,0);}
        result=result*10+digit;i+=1u64;
    }
    return KnownIndex(1,result);
}
KnownIndex index(Source source,ExprRef reference,address env,Host host) on cpu requires nonzero(host.index) {
    ExprNode node=expression(source,reference);
    match(node.kind){
        ExprKind::StaticU32(value){return KnownIndex(1,value);}
        ExprKind::Number(name){return decimal(text(source,name));}
        ExprKind::Name(name){return host.index(env,text(source,name));}
        ExprKind::Bool(unused){return KnownIndex(0,0);}
        ExprKind::FunctionRef(unused){return KnownIndex(0,0);}
        ExprKind::Call(unused){return KnownIndex(0,0);}
        ExprKind::Invoke(unused){return KnownIndex(0,0);}
        ExprKind::Specialize(unused){return KnownIndex(0,0);}
        ExprKind::Cooperate(unused){return KnownIndex(0,0);}
        ExprKind::Construct(unused){return KnownIndex(0,0);}
        ExprKind::Target(unused){return KnownIndex(0,0);}
        ExprKind::Member(unused){return KnownIndex(0,0);}
        ExprKind::Unary(unused){return KnownIndex(0,0);}
        ExprKind::Index(unused){return KnownIndex(0,0);}
        ExprKind::Binary(unused){return KnownIndex(0,0);}
        ExprKind::Select(unused){return KnownIndex(0,0);}
    }
}
enum ProjectionQuery:u32 { TypeOnly=0; Static=1; Loop=2; Ownership=3; };
enum LoopPlace:u32 { Missing=0; Root=1; Child=2; };
struct ProjectionWalk { Projection value; address logical; LoopPlace place; bool wrapped; u32 has_root; Text root; };
ProjectionWalk unlocated(address logical, bool wrapped, u32 has_root, Text root) on cpu {
    return ProjectionWalk(absent(),logical,LoopPlace::Missing,wrapped,has_root,root);
}

address find_field_type(address target,Bytes name,Host host) on cpu
    requires nonzero(host.ty) requires nonzero(host.field) {
    TypeInfo info=host.ty(target);
    u64 i=0u64;
    while(i<info.fields){
        Field entry=host.field(target,i);
        if(same(name,entry.name)){return entry.ty;}
        i+=1u64;
    }
    return address();
}
ProjectionWalk project(Source source,ExprRef reference,address env,address path,Host host,ProjectionQuery query) on cpu
    requires nonzero(host.root) requires nonzero(host.index) requires nonzero(host.ty) requires nonzero(host.field)
    requires nonzero(host.element) requires nonzero(host.push) {
    ExprNode node=expression(source,reference);
    match(node.kind){
        ExprKind::Name(name){
            address ty=host.root(env,text(source,name));
            address logical=query==ProjectionQuery::Static ? address() : ty;
            if(query==ProjectionQuery::TypeOnly || query==ProjectionQuery::Ownership){return unlocated(logical,false,1,name);}
            return ProjectionWalk(Projection(ty,name,0),logical,LoopPlace::Root,false,1,name);
        }
        ExprKind::Index(value){
            ProjectionWalk selected=project(source,value.base,env,path,host,query);
            address logical=selected.logical;
            if(address_bits(logical)!=0u64){logical=host.ty(logical).array;}
            address parent=selected.value.ty;
            if(address_bits(parent)==0u64){return unlocated(logical,selected.wrapped,selected.has_root,selected.root);}
            KnownIndex chosen=index(source,value.index,env,host);
            if(chosen.present==0){return unlocated(logical,selected.wrapped,selected.has_root,selected.root);}
            TypeInfo ty=host.ty(parent);
            if(address_bits(ty.array)==0u64 || u64(chosen.value)>=ty.length){return unlocated(logical,selected.wrapped,selected.has_root,selected.root);}
            Part part=host.element(parent,u64(chosen.value));
            selected.value.ty=part.ty;
            selected.value.offset+=part.offset;
            selected.logical=logical;
            selected.place=LoopPlace::Child;
            host.push(path,u64(chosen.value));
            return selected;
        }
        ExprKind::Member(value){
            ProjectionWalk selected=project(source,value.base,env,path,host,query);
            Bytes name=text(source,value.field);
            if(address_bits(selected.logical)!=0u64){
                if(query==ProjectionQuery::Ownership && !selected.wrapped){
                    selected.wrapped=host.ty(selected.logical).cleanup;
                }
                selected.logical=find_field_type(selected.logical,name,host);
            }
            if(address_bits(selected.value.ty)==0u64){return unlocated(selected.logical,selected.wrapped,selected.has_root,selected.root);}
            TypeInfo ty=host.ty(selected.value.ty);
            u64 i=0u64;
            while(i<ty.fields){
                Field field=host.field(selected.value.ty,i);
                if(same(name,field.name)){
                    selected.value.ty=field.ty;
                    selected.value.offset+=field.offset;
                    selected.place=LoopPlace::Child;
                    host.push(path,i);
                    return selected;
                }
                i+=1u64;
            }
            return unlocated(selected.logical,selected.wrapped,selected.has_root,selected.root);
        }
        ExprKind::Number(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::StaticU32(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::Bool(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::FunctionRef(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::Call(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::Invoke(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::Specialize(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::Cooperate(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::Construct(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::Target(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::Unary(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::Binary(unused){return unlocated(address(),false,0,absent().root);}
        ExprKind::Select(unused){return unlocated(address(),false,0,absent().root);}
    }
}
bool unsafe_position_name(Bytes value) on cpu {
    if(value.count!=15u64){return false;}
    return byte(value,0u64)==u8(117)&&byte(value,1u64)==u8(110)&&byte(value,2u64)==u8(115)
        &&byte(value,3u64)==u8(97)&&byte(value,4u64)==u8(102)&&byte(value,5u64)==u8(101)
        &&byte(value,6u64)==u8(95)&&byte(value,7u64)==u8(112)&&byte(value,8u64)==u8(111)
        &&byte(value,9u64)==u8(115)&&byte(value,10u64)==u8(105)&&byte(value,11u64)==u8(116)
        &&byte(value,12u64)==u8(105)&&byte(value,13u64)==u8(111)&&byte(value,14u64)==u8(110);
}
extern "C" Projection owned(Source source,address env,address path,Host host) on cpu
    requires nonzero(host.root) requires nonzero(host.index) requires nonzero(host.ty) requires nonzero(host.field)
    requires nonzero(host.element) requires nonzero(host.push) {
    return project(source,source.expression,env,path,host,ProjectionQuery::Static).value;
}
extern "C" OwnedType owned_type(Source source,address env,bool extraction,Host host) on cpu
    requires nonzero(host.owns) requires nonzero(host.root) requires nonzero(host.index) requires nonzero(host.ty) requires nonzero(host.field)
    requires nonzero(host.element) requires nonzero(host.push) {
    ProjectionQuery query = extraction ? ProjectionQuery::Ownership : ProjectionQuery::TypeOnly;
    ProjectionWalk selected=project(source,source.expression,env,address(),host,query);
    bool requires_extraction = selected.wrapped && address_bits(selected.logical)!=0u64
        && host.owns(selected.logical);
    return OwnedType(selected.logical,requires_extraction);
}
extern "C" LoopProjectionResult initial_loop_projection(Source source,address env,address path,bool shape,Host host) on cpu
    requires nonzero(host.owns) requires nonzero(host.root) requires nonzero(host.index) requires nonzero(host.ty) requires nonzero(host.field)
    requires nonzero(host.element) requires nonzero(host.push) {
    ProjectionWalk selected=project(source,source.expression,env,path,host,ProjectionQuery::Loop);
    InitialPlace place = shape ? InitialPlace::RootShape : InitialPlace::Ready;
    if(address_bits(selected.logical)!=0u64){
        if(!host.owns(selected.logical)){place=InitialPlace::Ready;}
        else if(selected.place==LoopPlace::Child){place=InitialPlace::Child;}
        else if(selected.place==LoopPlace::Root){place=InitialPlace::Root;}
    } else if(selected.place==LoopPlace::Root){
        place=InitialPlace::Root;
    }
    return LoopProjectionResult(place,selected.has_root,selected.root);
}
extern "C" Part field_layout(address root,address fields,u64 count,Host host) on cpu
    requires nonzero(host.element) {
    Part selected=Part(0,root);
    u64 i=0u64;
    while(i<count){
        u64 index=unsafe_position<u64>(at(fields,i*8u64));
        Part child=host.element(selected.ty,index);
        selected.ty=child.ty;
        selected.offset+=child.offset;
        i+=1u64;
    }
    return selected;
}
u32 component_word(TypeInfo info,u64 index) on cpu {
    return unsafe_position<u32>(at(info.words,index*info.word_stride));
}
extern "C" void components(address root,address selected,u32 offset,address output,Host host) on cpu
    requires nonzero(host.ty) requires nonzero(host.push) {
    TypeInfo selected_info=host.ty(selected);
    u64 count=selected_info.components;
    if(count==0u64){return;}
    u32 first=offset+component_word(selected_info,0u64);
    // The value layout appends fields, array elements and variant words in byte order.
    TypeInfo root_info=host.ty(root);
    u64 found=0u64;
    u64 end=root_info.components;
    while(found<end){
        u64 middle=found+(end-found)/2u64;
        if(component_word(root_info,middle)<first){found=middle+1u64;}
        else{end=middle;}
    }
    u64 i=0u64;
    while(i<count){
        u32 word=offset+component_word(selected_info,i);
        while(component_word(root_info,found)!=word){found+=1u64;}
        host.push(output,found);i+=1u64;
    }
}

extern "C" void path_components(address root,address fields,u64 count,address output,Host host) on cpu
    requires nonzero(host.element) requires nonzero(host.ty) requires nonzero(host.push) {
    if(count==0u64){
        u64 components_count=host.ty(root).components;
        u64 index=0u64;
        while(index<components_count){host.push(output,index);index+=1u64;}
        return;
    }
    Part selected=field_layout(root,fields,count,host);
    components(root,selected.ty,selected.offset,output,host);
}

extern "C" Bytes static_function(Source source) on cpu {
    match(expression(source,source.expression).kind){
        ExprKind::Name(name){return text(source,name);}
        ExprKind::FunctionRef(value){
            if(value.types.count==0u64){return text(source,value.name);}
        }
        ExprKind::Number(unused){}
        ExprKind::StaticU32(unused){}
        ExprKind::Bool(unused){}
        ExprKind::Member(unused){}
        ExprKind::Index(unused){}
        ExprKind::Call(unused){}
        ExprKind::Invoke(unused){}
        ExprKind::Construct(unused){}
        ExprKind::Specialize(unused){}
        ExprKind::Cooperate(unused){}
        ExprKind::Target(unused){}
        ExprKind::Unary(unused){}
        ExprKind::Binary(unused){}
        ExprKind::Select(unused){}
    }
    return Bytes(address(),0u64);
}

