module bootstrap.view_liveness;

T statement_node<T>(StorageView storage,u64 offset) on cpu {
    return unsafe_position<T>(unsafe_address(address_bits(storage.nodes)+offset));
}

address edge(address live) on cpu {return address_bits(live)==0u64 ? fresh() : copy(live);}
u32 boolean(StorageView storage,ExprRef expr) on cpu {
    ExprNode value=statement_node<ExprNode>(storage,expr.offset);match(value.kind){
        ExprKind::Bool(v) {return v==0 ? 1 : 2;}
        ExprKind::Number(ignored) {return 0;}
        ExprKind::StaticU32(ignored) {return 0;}
        ExprKind::Name(ignored) {return 0;}
        ExprKind::Member(ignored) {return 0;}
        ExprKind::Index(ignored) {return 0;}
        ExprKind::Call(ignored) {return 0;}
        ExprKind::Invoke(ignored) {return 0;}
        ExprKind::Construct(ignored) {return 0;}
        ExprKind::Specialize(ignored) {return 0;}
        ExprKind::FunctionRef(ignored) {return 0;}
        ExprKind::Cooperate(ignored) {return 0;}
        ExprKind::Target(ignored) {return 0;}
        ExprKind::Unary(ignored) {return 0;}
        ExprKind::Binary(ignored) {return 0;}
        ExprKind::Select(ignored) {return 0;}
    }
}
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 size) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,u64 size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

struct StatementInput { Host host; Analysis context; StorageView storage; address outputs; };
struct ControlEdges { address broken; address continued; };
struct BodyWork { Slice body; ControlEdges edges; };
struct StatementWork { StmtRef statement; ControlEdges edges; };
struct StatementPoint { Span span; address after; };
struct FollowingIf { Slice no; ControlEdges edges; ExprRef condition; u32 known; address after; };
struct CompletedIf { ExprRef condition; u32 known; address yes; };
struct MatchWork { Slice arms; u64 index; ControlEdges edges; ExprRef value; address after; address accumulated; };
struct MatchArm { MatchWork match_work; Optional<Text> binding; };
struct WhileWork { Slice body; ExprRef condition; u32 known; address after; address head; };
struct ForWork { Slice body; Text name; ExprRef start; Optional<ExprRef> end; address after; address head; };
struct ParallelWork { Text name; u64 domain; };

enum StatementStep:u32 {
    Body(BodyWork)=0;
    Statement(StatementWork)=1;
    Point(StatementPoint)=2;
    NextIf(FollowingIf)=3;
    JoinIf(CompletedIf)=4;
    NextMatch(MatchArm)=5;
    FinishWhile(WhileWork)=6;
    FinishFor(ForWork)=7;
    FinishParallel(ParallelWork)=8;
};
struct StatementWalk { address pending; u64 count; u64 capacity; address live; };

address statement_step_at(address rows,u64 index) on cpu {
    return unsafe_address(address_bits(rows)+index*size_of<StatementStep>());
}
void schedule_statement(inout StatementWalk walk,StatementStep step) on cpu {
    if(walk.count==walk.capacity){
        u64 capacity=walk.capacity==0u64 ? 8u64 : walk.capacity*2u64;
        u64 bytes=capacity*size_of<StatementStep>();
        handle heap=GetProcessHeap();
        walk.pending=walk.capacity==0u64 ? HeapAlloc(heap,4,bytes) : HeapReAlloc(heap,4,walk.pending,bytes);
        walk.capacity=capacity;
    }
    unsafe_position<StatementStep>(statement_step_at(walk.pending,walk.count))=step;
    walk.count+=1u64;
}
StatementStep take_statement(inout StatementWalk walk) on cpu {
    walk.count-=1u64;
    return unsafe_position<StatementStep>(statement_step_at(walk.pending,walk.count));
}
void schedule_body(inout StatementWalk walk,Slice body,ControlEdges edges,address live) on cpu {
    walk.live=live;
    schedule_statement(walk,StatementStep::Body(BodyWork(body,edges)));
}
void update_expression(StatementInput input,ExprRef expr,inout StatementWalk walk) on cpu
    requires nonzero(input.host.resolve) requires nonzero(input.host.literal) {
    address after=walk.live;
    walk.live=walk_expr(input.host,input.context,input.storage,expr,after,input.outputs,0);
}
void start_match_arm(StatementInput input,MatchWork work,inout StatementWalk walk) on cpu {
    ArmNode arm=statement_node<ArmNode>(input.storage,item(input.storage,work.arms,work.index));
    schedule_statement(walk,StatementStep::NextMatch(MatchArm(work,arm.binding)));
    schedule_body(walk,arm.body,work.edges,copy(work.after));
}

void visit_statement(StatementInput input,StatementWork work,inout StatementWalk walk) on cpu
    requires nonzero(input.host.resolve) requires nonzero(input.host.literal) {
    StorageView storage=input.storage;
    StmtNode value=statement_node<StmtNode>(storage,work.statement.offset);
    address after=walk.live;
    schedule_statement(walk,StatementStep::Point(StatementPoint(value.span,after)));
    match(value.kind){
        StmtKind::Declare(c) {
            walk.live=copy(after);
            kill_name(walk.live,bootstrap.view_liveness_expression::text(storage,c.name));
        }
        StmtKind::Let(c) {
            walk.live=copy(after);
            kill_name(walk.live,bootstrap.view_liveness_expression::text(storage,c.name));
            update_expression(input,c.value,walk);
        }
        StmtKind::Assign(c) {
            walk.live=copy(after);
            address place=location(input.host.literal,input.context.query,storage,c.target);
            if(place!=address()){kill(walk.live,place);}
            update_expression(input,c.value,walk);
            if(place!=address()){
                let operation=bootstrap.view_liveness_expression::text(storage,c.operation);
                if(operation.length==1u64 && unsafe_position<u8>(operation.data)==u8(61)){
                    drop_location(place);
                }else{
                    read_place(walk.live,place);
                }
            }
            address live=walk.live;
            walk.live=walk_expr(input.host,input.context,storage,c.target,live,input.outputs,1);
        }
        StmtKind::Expr(c) {
            walk.live=copy(after);
            update_expression(input,c,walk);
        }
        StmtKind::Return(c) {
            walk.live=copy(input.outputs);
            if(c.present!=0){update_expression(input,c.value,walk);}
        }
        StmtKind::Break() {walk.live=edge(work.edges.broken);}
        StmtKind::Continue() {walk.live=edge(work.edges.continued);}
        StmtKind::Seek(c) {
            walk.live=edge(work.edges.continued);
            update_expression(input,c.value,walk);
        }
        StmtKind::If(c) {
            u32 known=boolean(storage,c.condition);
            schedule_statement(walk,StatementStep::NextIf(FollowingIf(c.no,work.edges,c.condition,known,after)));
            schedule_body(walk,c.yes,work.edges,copy(after));
        }
        StmtKind::Match(c) {
            address accumulated=fresh();
            if(c.arms.count==0u64){
                walk.live=accumulated;
                update_expression(input,c.value,walk);
            }else{
                start_match_arm(input,MatchWork(c.arms,0u64,work.edges,c.value,after,accumulated),walk);
            }
        }
        StmtKind::While(c) {
            u32 known=boolean(storage,c.condition);
            if(known==1){
                walk.live=copy(after);
                update_expression(input,c.condition,walk);
            }else{
                address head=copy(after);
                schedule_statement(walk,StatementStep::FinishWhile(WhileWork(c.body,c.condition,known,after,head)));
                schedule_body(walk,c.body,ControlEdges(after,head),copy(head));
            }
        }
        StmtKind::For(c) {
            bool empty=false;
            if(c.end.present!=0){
                Optional<u32> begin=input.host.literal(input.context.query,c.start);
                Optional<u32> end=input.host.literal(input.context.query,c.end.value);
                empty=begin.present!=0 && end.present!=0 && begin.value>=end.value;
            }
            if(empty){
                walk.live=copy(after);
                update_expression(input,c.end.value,walk);
                update_expression(input,c.start,walk);
            }else{
                address head=copy(after);
                schedule_statement(walk,StatementStep::FinishFor(ForWork(c.body,c.name,c.start,c.end,after,head)));
                schedule_body(walk,c.body,ControlEdges(after,head),copy(head));
            }
        }
        StmtKind::Parallel(c) {
            schedule_statement(walk,StatementStep::FinishParallel(ParallelWork(c.name,c.domain.offset)));
            schedule_body(walk,c.body,ControlEdges(address(),address()),copy(after));
        }
        StmtKind::Phase() {walk.live=copy(after);}
    }
}
void advance_statement(StatementInput input,inout StatementWalk walk) on cpu
    requires nonzero(input.host.resolve) requires nonzero(input.host.literal) {
    StatementStep step=take_statement(walk);
    match(step){
        StatementStep::Body(work) {
            if(work.body.count!=0u64){
                u64 at=work.body.count-1u64;
                let next=StatementWork(StmtRef(item(input.storage,work.body,at)),work.edges);
                if(at!=0u64){
                    schedule_statement(walk,StatementStep::Body(BodyWork(Slice(work.body.offset,at),work.edges)));
                }
                schedule_statement(walk,StatementStep::Statement(next));
            }
        }
        StatementStep::Statement(work) {visit_statement(input,work,walk);}
        StatementStep::Point(work) {point(input.context,work.span,walk.live,work.after);}
        StatementStep::NextIf(work) {
            let join=CompletedIf(work.condition,work.known,walk.live);
            schedule_statement(walk,StatementStep::JoinIf(join));
            schedule_body(walk,work.no,work.edges,copy(work.after));
        }
        StatementStep::JoinIf(work) {
            if(work.known==2){
                release_live_set(walk.live);
                walk.live=work.yes;
            }else if(work.known==1){
                release_live_set(work.yes);
            }else{
                unite(work.yes,walk.live);
                release_live_set(walk.live);
                walk.live=work.yes;
            }
            update_expression(input,work.condition,walk);
        }
        StatementStep::NextMatch(completed) {
            MatchWork work=completed.match_work;
            if(completed.binding.present!=0){
                kill_name(walk.live,bootstrap.view_liveness_expression::text(input.storage,completed.binding.value));
            }
            unite(work.accumulated,walk.live);
            release_live_set(walk.live);
            u64 next=work.index+1u64;
            if(next==work.arms.count){
                walk.live=work.accumulated;
                update_expression(input,work.value,walk);
            }else{
                start_match_arm(input,MatchWork(work.arms,next,work.edges,work.value,work.after,work.accumulated),walk);
            }
        }
        StatementStep::FinishWhile(work) {
            if(work.known!=2){unite(walk.live,work.after);}
            update_expression(input,work.condition,walk);
            bool done=equal(walk.live,work.head);
            release_live_set(work.head);
            if(!done){
                address head=walk.live;
                schedule_statement(walk,StatementStep::FinishWhile(WhileWork(work.body,work.condition,work.known,work.after,head)));
                schedule_body(walk,work.body,ControlEdges(work.after,head),copy(head));
            }
        }
        StatementStep::FinishFor(work) {
            unite(walk.live,work.after);
            if(equal(walk.live,work.head)){
                release_live_set(walk.live);
                walk.live=work.head;
                kill_name(walk.live,bootstrap.view_liveness_expression::text(input.storage,work.name));
                if(work.end.present!=0){update_expression(input,work.end.value,walk);}
                update_expression(input,work.start,walk);
            }else{
                release_live_set(work.head);
                address head=walk.live;
                schedule_statement(walk,StatementStep::FinishFor(ForWork(work.body,work.name,work.start,work.end,work.after,head)));
                schedule_body(walk,work.body,ControlEdges(work.after,head),copy(head));
            }
        }
        StatementStep::FinishParallel(work) {
            kill_name(walk.live,bootstrap.view_liveness_expression::text(input.storage,work.name));
            ParallelNode domain=statement_node<ParallelNode>(input.storage,work.domain);
            if(domain.selection.present!=0){update_expression(input,domain.selection.value,walk);}
            if(domain.count.present!=0){update_expression(input,domain.count.value,walk);}
            read_place(walk.live,make_location(bootstrap.view_liveness_expression::text(input.storage,domain.dataset)));
        }
    }
}
address walk_body(StatementInput input,Slice body,address live) on cpu
    requires nonzero(input.host.resolve) requires nonzero(input.host.literal) {
    StatementWalk walk=StatementWalk(address(),0u64,0u64,live);
    schedule_body(walk,body,ControlEdges(address(),address()),live);
    while(walk.count!=0u64){advance_statement(input,walk);}
    HeapFree(GetProcessHeap(),0,walk.pending);
    return walk.live;
}
extern "C" address run(SignatureNode function,Host host,address query) on cpu 
    requires nonzero(host.resolve)
    requires nonzero(host.literal)
{
    let state=create_liveness_state();
    let context=Analysis(query,state);
    StorageView storage=function.storage;FunctionNode declaration=statement_node<FunctionNode>(storage,function.offset);
    address outputs=fresh();u64 i=0u64;
    while(i<declaration.params.count){ParamNode param=statement_node<ParamNode>(storage,item(storage,declaration.params,i));if(param.access==2 || param.access==3){read_place(outputs,make_location(bootstrap.view_liveness_expression::text(storage,param.name)));}i+=1u64;}
    address current=walk_body(StatementInput(host,context,storage,outputs),declaration.body.value,copy(outputs));
    publish_liveness_state(state,current,outputs);
    return state;
}
