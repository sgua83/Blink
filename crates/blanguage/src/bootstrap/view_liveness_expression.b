module bootstrap.view_liveness_expression;

address at(address data,u64 offset) on cpu {return unsafe_address(address_bits(data)+offset);}
T node<T>(StorageView storage,u64 offset) on cpu {return unsafe_position<T>(at(storage.nodes,offset));}
u64 item(StorageView storage,Slice values,u64 index) on cpu {return node<u64>(storage,values.offset+index*8u64);}
Bytes text(StorageView storage,Text value) on cpu {
    return Bytes(at(value.kind==0 ? storage.source : storage.text,value.range.start),value.range.end-value.range.start);
}
bool word<const N:u32 in {2,3,5,7}>(Bytes name,read array<u8,N> expected) on cpu {
    if(name.length!=u64(N)){return false;}
    for(i in 0..N){if(unsafe_position<u8>(at(name.data,u64(i)))!=expected[i]){return false;}}
    return true;
}

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 size) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,u64 size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";


address location(cfn<Optional<u32>,address,ExprRef> literal,address query,StorageView storage,ExprRef expr) on cpu
    requires nonzero(literal)
{
    ExprNode value=node<ExprNode>(storage,expr.offset);
    match(value.kind){
        ExprKind::Name(name) {return make_location(text(storage,name));}
        ExprKind::Member(member) {address base=location(literal,query,storage,member.base);
            if(address_bits(base)!=0u64){append_field(base,text(storage,member.field));}return base;}
        ExprKind::Index(index) {address base=location(literal,query,storage,index.base);
            if(address_bits(base)!=0u64){append_index(base,literal(query,index.index));}return base;}
        ExprKind::Number(ignored) {return address();}
        ExprKind::StaticU32(ignored) {return address();}
        ExprKind::Bool(ignored) {return address();}
        ExprKind::Call(ignored) {return address();}
        ExprKind::Invoke(ignored) {return address();}
        ExprKind::Construct(ignored) {return address();}
        ExprKind::Specialize(ignored) {return address();}
        ExprKind::FunctionRef(ignored) {return address();}
        ExprKind::Cooperate(ignored) {return address();}
        ExprKind::Target(ignored) {return address();}
        ExprKind::Unary(ignored) {return address();}
        ExprKind::Binary(ignored) {return address();}
        ExprKind::Select(ignored) {return address();}
    }
}
void point(Analysis context,Span span,address before,address after) on cpu {
    put_point(context.state,span,copy(before),after,address());
}
bool never(StorageView storage,FunctionNode declaration) on cpu {
    TypeNode result=node<TypeNode>(storage,declaration.result.offset);
    return word(text(storage,result.name),"never") && result.arguments.count==0u64 && result.dataset==0 && result.tile==0 && result.view==0 && result.count.present==0 && result.contracts.present==0;
}
struct ExpressionInput { Host host; Analysis context; StorageView storage; address outputs; };
struct ExpressionPoint { Span span; address after; };
struct CallArguments { Slice actual; StorageView storage; Slice formal; bool ordinal; };
struct SelectOther { ExprRef no; ExprRef condition; address after; };
struct SelectJoin { ExprRef condition; address yes; };
enum ExpressionWork:u32 {
    Value(ExprRef)=0; Place(ExprRef)=1; Args(Slice)=2; CallArgs(CallArguments)=3;
    Point(ExpressionPoint)=4; Merge(address)=5; ReadName(Bytes)=6;
    Other(SelectOther)=7; Join(SelectJoin)=8;
};
struct ExpressionWalk { address rows; u64 count; u64 capacity; address live; };

void push_expression(inout ExpressionWalk walk,ExpressionWork item) on cpu {
    if(walk.count==walk.capacity){
        u64 capacity=walk.capacity==0u64 ? 8u64 : walk.capacity*2u64;
        u64 size=capacity*size_of<ExpressionWork>();
        handle heap=GetProcessHeap();
        walk.rows=walk.capacity==0u64 ? HeapAlloc(heap,4,size) : HeapReAlloc(heap,4,walk.rows,size);
        walk.capacity=capacity;
    }
    unsafe_position<ExpressionWork>(at(walk.rows,walk.count*size_of<ExpressionWork>()))=item;
    walk.count+=1u64;
}

ExpressionWork pop_expression(inout ExpressionWalk walk) on cpu {
    walk.count-=1u64;
    return unsafe_position<ExpressionWork>(at(walk.rows,walk.count*size_of<ExpressionWork>()));
}

address push_place(StorageView storage,ExprRef expr,address after,inout ExpressionWalk walk) on cpu {
    ExprNode value=node<ExprNode>(storage,expr.offset);
    match(value.kind){
        ExprKind::Name(unused) {
            push_expression(walk,ExpressionWork::Point(ExpressionPoint(value.span,after)));
            return copy(after);
        }
        ExprKind::Member(v) {
            push_expression(walk,ExpressionWork::Point(ExpressionPoint(value.span,after)));
            push_expression(walk,ExpressionWork::Place(v.base));
            return copy(after);
        }
        ExprKind::Index(v) {
            push_expression(walk,ExpressionWork::Point(ExpressionPoint(value.span,after)));
            push_expression(walk,ExpressionWork::Place(v.base));
            push_expression(walk,ExpressionWork::Value(v.index));
            return copy(after);
        }
        ExprKind::Number(unused) { }
        ExprKind::StaticU32(unused) { }
        ExprKind::Bool(unused) { }
        ExprKind::Call(unused) { }
        ExprKind::Invoke(unused) { }
        ExprKind::Construct(unused) { }
        ExprKind::Specialize(unused) { }
        ExprKind::FunctionRef(unused) { }
        ExprKind::Cooperate(unused) { }
        ExprKind::Target(unused) { }
        ExprKind::Unary(unused) { }
        ExprKind::Binary(unused) { }
        ExprKind::Select(unused) { }
    }
    push_expression(walk,ExpressionWork::Value(expr));
    return after;
}

u32 call_access(CallArguments args,u64 index) on cpu {
    ParamNode param=node<ParamNode>(args.storage,item(args.storage,args.formal,index));
    TypeNode ty=node<TypeNode>(args.storage,param.ty.offset);
    return ty.dataset==0 ? param.access : 0;
}

void call_output(ExpressionInput input,CallArguments args,address invocation,u32 access) on cpu
    requires nonzero(input.host.literal) {
    u64 count=min(args.formal.count,args.actual.count);
    u64 i=0u64;
    while(i<count){
        if(call_access(args,i)==access){
            ExprRef arg=ExprRef(item(input.storage,args.actual,i));
            address place=location(input.host.literal,input.context.query,input.storage,arg);
            if(place!=address()){
                if(access==2){kill(invocation,place);drop_location(place);}
                else{read_place(invocation,place);}
            }
        }
        i+=1u64;
    }
}

address push_call(ExpressionInput input,Text name,Slice args,Span span,address after,inout ExpressionWalk walk) on cpu
    requires nonzero(input.host.resolve)
    requires nonzero(input.host.literal) {
    Bytes called=text(input.storage,name);
    Optional<SignatureNode> function=input.host.resolve(input.context.query,called);
    CallArguments call=CallArguments(args,input.storage,Slice(0u64,0u64),word(called,"ordinal"));
    bool terminator=false;
    if(function.present!=0){
        call.storage=function.value.storage;
        FunctionNode declaration=node<FunctionNode>(call.storage,function.value.offset);
        call.formal=declaration.params;
        terminator=never(call.storage,declaration);
    }else{
        push_expression(walk,ExpressionWork::ReadName(called));
    }
    address invocation=terminator ? fresh() : copy(after);
    call_output(input,call,invocation,2);
    call_output(input,call,invocation,3);
    if(word(called,"try")){unite(invocation,input.outputs);}
    put_point(input.context.state,span,fresh(),copy(after),copy(invocation));
    if(args.count!=0u64){push_expression(walk,ExpressionWork::CallArgs(call));}
    return invocation;
}

void push_short_circuit(StorageView storage,BinaryExpr value,address after,inout ExpressionWalk walk) on cpu {
    push_expression(walk,ExpressionWork::Value(value.left));
    Bytes op=text(storage,value.operation);
    if(word(op,"&&")||word(op,"||")){push_expression(walk,ExpressionWork::Merge(after));}
    push_expression(walk,ExpressionWork::Value(value.right));
}

address push_value(ExpressionInput input,ExprRef expr,address after,inout ExpressionWalk walk) on cpu
    requires nonzero(input.host.resolve)
    requires nonzero(input.host.literal) {
    ExprNode value=node<ExprNode>(input.storage,expr.offset);
    push_expression(walk,ExpressionWork::Point(ExpressionPoint(value.span,after)));
    address place=location(input.host.literal,input.context.query,input.storage,expr);
    if(place!=address()){
        address live=copy(after);
        read_place(live,place);
        push_expression(walk,ExpressionWork::Place(expr));
        return live;
    }
    match(value.kind){
        ExprKind::Call(v) { return push_call(input,v.name,v.arguments,value.span,after,walk); }
        ExprKind::Specialize(v) { return push_call(input,v.name,v.arguments,value.span,after,walk); }
        ExprKind::Cooperate(v) { return push_call(input,v.name,v.arguments,value.span,after,walk); }
        ExprKind::Invoke(v) {
            put_point(input.context.state,value.span,fresh(),copy(after),copy(after));
            push_expression(walk,ExpressionWork::Value(v.callee));
            if(v.arguments.count!=0u64){push_expression(walk,ExpressionWork::Args(v.arguments));}
        }
        ExprKind::Construct(v) {
            if(v.arguments.count!=0u64){push_expression(walk,ExpressionWork::Args(v.arguments));}
        }
        ExprKind::Target(v) {
            push_expression(walk,ExpressionWork::Value(v.value));
        }
        ExprKind::Unary(v) {
            push_expression(walk,ExpressionWork::Value(v.value));
        }
        ExprKind::Member(v) {
            push_expression(walk,ExpressionWork::Value(v.base));
        }
        ExprKind::Index(v) {
            push_expression(walk,ExpressionWork::Value(v.base));
            push_expression(walk,ExpressionWork::Value(v.index));
        }
        ExprKind::Binary(v) {
            push_short_circuit(input.storage,v,after,walk);
        }
        ExprKind::Select(v) {
            push_expression(walk,ExpressionWork::Other(SelectOther(v.no,v.condition,after)));
            push_expression(walk,ExpressionWork::Value(v.yes));
        }
        ExprKind::Number(unused) { }
        ExprKind::StaticU32(unused) { }
        ExprKind::Bool(unused) { }
        ExprKind::Name(unused) { }
        ExprKind::FunctionRef(unused) { }
    }
    return copy(after);
}

void next_argument(StorageView storage,CallArguments args,inout ExpressionWalk walk) on cpu {
    u64 index=args.actual.count-1u64;
    ExprRef expr=ExprRef(item(storage,args.actual,index));
    bool place=args.ordinal||(index<args.formal.count&&call_access(args,index)==2);
    if(index!=0u64){
        Slice remaining=Slice(args.actual.offset,index);
        push_expression(walk,ExpressionWork::CallArgs(CallArguments(remaining,args.storage,args.formal,args.ordinal)));
    }
    push_expression(walk,place ? ExpressionWork::Place(expr) : ExpressionWork::Value(expr));
}

address apply_expression(ExpressionInput input,ExpressionWork op,address live,inout ExpressionWalk walk) on cpu
    requires nonzero(input.host.resolve)
    requires nonzero(input.host.literal) {
    match(op){
        ExpressionWork::Value(expr) { return push_value(input,expr,live,walk); }
        ExpressionWork::Place(expr) { return push_place(input.storage,expr,live,walk); }
        ExpressionWork::Args(args) {
            u64 index=args.count-1u64;
            ExprRef expr=ExprRef(item(input.storage,args,index));
            if(index!=0u64){push_expression(walk,ExpressionWork::Args(Slice(args.offset,index)));}
            push_expression(walk,ExpressionWork::Value(expr));
        }
        ExpressionWork::CallArgs(args) { next_argument(input.storage,args,walk); }
        ExpressionWork::Point(p) { point(input.context,p.span,live,p.after); }
        ExpressionWork::Merge(other) { unite(live,other); }
        ExpressionWork::ReadName(name) { read_place(live,make_location(name)); }
        ExpressionWork::Other(branch) {
            push_expression(walk,ExpressionWork::Join(SelectJoin(branch.condition,live)));
            push_expression(walk,ExpressionWork::Value(branch.no));
            return copy(branch.after);
        }
        ExpressionWork::Join(branch) {
            unite(branch.yes,live);
            release_live_set(live);
            push_expression(walk,ExpressionWork::Value(branch.condition));
            return branch.yes;
        }
    }
    return live;
}

void advance_expression(ExpressionInput input,inout ExpressionWalk walk) on cpu
    requires nonzero(input.host.resolve)
    requires nonzero(input.host.literal) {
    ExpressionWork op=pop_expression(walk);
    address live=walk.live;
    address before=apply_expression(input,op,live,walk);
    walk.live=before;
}

address walk_expression(ExpressionInput input,ExpressionWork root,address after) on cpu
    requires nonzero(input.host.resolve)
    requires nonzero(input.host.literal) {
    ExpressionWalk walk=ExpressionWalk(address(),0u64,0u64,after);
    push_expression(walk,root);
    while(walk.count!=0u64){
        advance_expression(input,walk);
    }
    HeapFree(GetProcessHeap(),0,walk.rows);
    return walk.live;
}

address expression(Host host,Analysis context,StorageView storage,ExprRef expr,address after,address outputs) on cpu
    requires nonzero(host.resolve) requires nonzero(host.literal) {
    return walk_expression(ExpressionInput(host,context,storage,outputs),ExpressionWork::Value(expr),after);
}

address address_use(Host host,Analysis context,StorageView storage,ExprRef expr,address after,address outputs) on cpu
    requires nonzero(host.resolve) requires nonzero(host.literal) {
    return walk_expression(ExpressionInput(host,context,storage,outputs),ExpressionWork::Place(expr),after);
}

