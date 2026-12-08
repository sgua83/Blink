module bootstrap.view_liveness;

T statement_node<T>(StorageView storage,u64 offset) on cpu {
    return unsafe_position<T>(unsafe_address(address_bits(storage.nodes)+offset));
}

address edge(u64 live) on cpu {return live==0u64 ? fresh() : copy(unsafe_address(live));}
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
struct ControlEdges { u64 broken; u64 continued; };
struct BodyWork { Slice body; ControlEdges edges; };
struct StatementWork { StmtRef statement; ControlEdges edges; };
struct StatementPoint { Span span; u64 after; };
struct FollowingIf { Slice no; ControlEdges edges; ExprRef condition; u32 known; u64 after; };
struct CompletedIf { ExprRef condition; u32 known; u64 yes; };
struct MatchWork { Slice arms; u64 index; ControlEdges edges; ExprRef value; u64 after; u64 accumulated; };
struct MatchArm { MatchWork match_work; Optional<Text> binding; };
struct WhileWork { Slice body; ExprRef condition; u32 known; u64 after; u64 head; };
struct ForWork { Slice body; Text name; ExprRef start; Optional<ExprRef> end; u64 after; u64 head; };
struct ParallelWork { Text name; u64 domain; };
struct EvalExprWork { ExprRef expr; u32 place; };
struct FinishAssignWork { u64 place; u32 is_eq; };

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
    EvalExpr(EvalExprWork)=9;
    FinishAssign(FinishAssignWork)=10;
    FinishWhileCheck(WhileWork)=11;
    FinishParallelRead(Text)=12;
};
struct StatementWalk { address pending; u64 count; u64 capacity; };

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
void schedule_expr(inout StatementWalk walk,ExprRef expr,u32 place) on cpu {
    schedule_statement(walk,StatementStep::EvalExpr(EvalExprWork(expr,place)));
}
address start_match_arm(StatementInput input,MatchWork work,inout StatementWalk walk) on cpu {
    ArmNode arm=statement_node<ArmNode>(input.storage,item(input.storage,work.arms,work.index));
    schedule_statement(walk,StatementStep::NextMatch(MatchArm(work,arm.binding)));
    schedule_statement(walk,StatementStep::Body(BodyWork(arm.body,work.edges)));
    return copy(unsafe_address(work.after));
}

address visit_statement(StatementInput input,StatementWork work,address after,inout StatementWalk walk) on cpu
    requires nonzero(input.host.literal) {
    StorageView storage=input.storage;
    StmtNode value=statement_node<StmtNode>(storage,work.statement.offset);
    u64 after_bits=address_bits(after);
    schedule_statement(walk,StatementStep::Point(StatementPoint(value.span,after_bits)));
    match(value.kind){
        StmtKind::Declare(c) {
            address live=copy(after);
            kill_name(live,bootstrap.view_liveness_expression::text(storage,c.name));
            return live;
        }
        StmtKind::Let(c) {
            address live=copy(after);
            kill_name(live,bootstrap.view_liveness_expression::text(storage,c.name));
            schedule_expr(walk,c.value,0);
            return live;
        }
        StmtKind::Assign(c) {
            address live=copy(after);
            address place=location(input.host.literal,input.context.query,storage,c.target);
            if(place!=address()){kill(live,place);}
            schedule_expr(walk,c.target,1);
            if(place!=address()){
                let operation=bootstrap.view_liveness_expression::text(storage,c.operation);
                u32 is_eq=u32(operation.length==1u64 && unsafe_position<u8>(operation.data)==u8(61));
                schedule_statement(walk,StatementStep::FinishAssign(FinishAssignWork(address_bits(place),is_eq)));
            }
            schedule_expr(walk,c.value,0);
            return live;
        }
        StmtKind::Expr(c) {
            schedule_expr(walk,c,0);
            return copy(after);
        }
        StmtKind::Return(c) {
            if(c.present!=0){schedule_expr(walk,c.value,0);}
            return copy(input.outputs);
        }
        StmtKind::Break() {return edge(work.edges.broken);}
        StmtKind::Continue() {return edge(work.edges.continued);}
        StmtKind::Seek(c) {
            schedule_expr(walk,c.value,0);
            return edge(work.edges.continued);
        }
        StmtKind::If(c) {
            u32 known=boolean(storage,c.condition);
            schedule_statement(walk,StatementStep::NextIf(FollowingIf(c.no,work.edges,c.condition,known,after_bits)));
            schedule_statement(walk,StatementStep::Body(BodyWork(c.yes,work.edges)));
            return copy(after);
        }
        StmtKind::Match(c) {
            address accumulated=fresh();
            if(c.arms.count==0u64){
                schedule_expr(walk,c.value,0);
                return accumulated;
            }
            return start_match_arm(input,MatchWork(c.arms,0u64,work.edges,c.value,after_bits,address_bits(accumulated)),walk);
        }
        StmtKind::While(c) {
            u32 known=boolean(storage,c.condition);
            if(known==1){
                schedule_expr(walk,c.condition,0);
                return copy(after);
            }
            address head=copy(after);
            u64 head_bits=address_bits(head);
            schedule_statement(walk,StatementStep::FinishWhile(WhileWork(c.body,c.condition,known,after_bits,head_bits)));
            schedule_statement(walk,StatementStep::Body(BodyWork(c.body,ControlEdges(after_bits,head_bits))));
            return copy(head);
        }
        StmtKind::For(c) {
            bool empty=false;
            if(c.end.present!=0){
                Optional<u32> begin=input.host.literal(input.context.query,c.start);
                Optional<u32> end=input.host.literal(input.context.query,c.end.value);
                empty=begin.present!=0 && end.present!=0 && begin.value>=end.value;
            }
            if(empty){
                schedule_expr(walk,c.start,0);
                schedule_expr(walk,c.end.value,0);
                return copy(after);
            }
            address head=copy(after);
            u64 head_bits=address_bits(head);
            schedule_statement(walk,StatementStep::FinishFor(ForWork(c.body,c.name,c.start,c.end,after_bits,head_bits)));
            schedule_statement(walk,StatementStep::Body(BodyWork(c.body,ControlEdges(after_bits,head_bits))));
            return copy(head);
        }
        StmtKind::Parallel(c) {
            schedule_statement(walk,StatementStep::FinishParallel(ParallelWork(c.name,c.domain.offset)));
            schedule_statement(walk,StatementStep::Body(BodyWork(c.body,ControlEdges(0u64,0u64))));
            return copy(after);
        }
        StmtKind::Phase() {return copy(after);}
    }
}
address advance_statement(StatementInput input,address live,inout StatementWalk walk) on cpu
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
        StatementStep::Statement(work) {return visit_statement(input,work,live,walk);}
        StatementStep::Point(work) {point(input.context,work.span,live,unsafe_address(work.after));}
        StatementStep::NextIf(work) {
            schedule_statement(walk,StatementStep::JoinIf(CompletedIf(work.condition,work.known,address_bits(live))));
            schedule_statement(walk,StatementStep::Body(BodyWork(work.no,work.edges)));
            return copy(unsafe_address(work.after));
        }
        StatementStep::JoinIf(work) {
            address yes=unsafe_address(work.yes);
            address out=live;
            if(work.known==2){
                release_live_set(live);
                out=yes;
            }else if(work.known==1){
                release_live_set(yes);
            }else{
                unite(yes,live);
                release_live_set(live);
                out=yes;
            }
            schedule_expr(walk,work.condition,0);
            return out;
        }
        StatementStep::NextMatch(completed) {
            MatchWork work=completed.match_work;
            if(completed.binding.present!=0){
                kill_name(live,bootstrap.view_liveness_expression::text(input.storage,completed.binding.value));
            }
            address acc=unsafe_address(work.accumulated);
            unite(acc,live);
            release_live_set(live);
            u64 next=work.index+1u64;
            if(next==work.arms.count){
                schedule_expr(walk,work.value,0);
                return acc;
            }
            return start_match_arm(input,MatchWork(work.arms,next,work.edges,work.value,work.after,work.accumulated),walk);
        }
        StatementStep::FinishWhile(work) {
            if(work.known!=2){unite(live,unsafe_address(work.after));}
            schedule_statement(walk,StatementStep::FinishWhileCheck(work));
            schedule_expr(walk,work.condition,0);
        }
        StatementStep::FinishWhileCheck(work) {
            address old_head=unsafe_address(work.head);
            bool done=equal(live,old_head);
            release_live_set(old_head);
            if(!done){
                u64 head_bits=address_bits(live);
                schedule_statement(walk,StatementStep::FinishWhile(WhileWork(work.body,work.condition,work.known,work.after,head_bits)));
                schedule_statement(walk,StatementStep::Body(BodyWork(work.body,ControlEdges(work.after,head_bits))));
                return copy(live);
            }
        }
        StatementStep::FinishFor(work) {
            unite(live,unsafe_address(work.after));
            address old_head=unsafe_address(work.head);
            if(equal(live,old_head)){
                release_live_set(live);
                kill_name(old_head,bootstrap.view_liveness_expression::text(input.storage,work.name));
                schedule_expr(walk,work.start,0);
                if(work.end.present!=0){schedule_expr(walk,work.end.value,0);}
                return old_head;
            }
            release_live_set(old_head);
            u64 head_bits=address_bits(live);
            schedule_statement(walk,StatementStep::FinishFor(ForWork(work.body,work.name,work.start,work.end,work.after,head_bits)));
            schedule_statement(walk,StatementStep::Body(BodyWork(work.body,ControlEdges(work.after,head_bits))));
            return copy(live);
        }
        StatementStep::FinishParallel(work) {
            kill_name(live,bootstrap.view_liveness_expression::text(input.storage,work.name));
            ParallelNode domain=statement_node<ParallelNode>(input.storage,work.domain);
            schedule_statement(walk,StatementStep::FinishParallelRead(domain.dataset));
            if(domain.count.present!=0){schedule_expr(walk,domain.count.value,0);}
            if(domain.selection.present!=0){schedule_expr(walk,domain.selection.value,0);}
        }
        StatementStep::EvalExpr(work) {
            return walk_expr(input.host,input.context,input.storage,work.expr,live,input.outputs,work.place);
        }
        StatementStep::FinishAssign(work) {
            address place=unsafe_address(work.place);
            if(work.is_eq!=0){drop_location(place);}
            else{read_place(live,place);}
        }
        StatementStep::FinishParallelRead(dataset) {
            read_place(live,make_location(bootstrap.view_liveness_expression::text(input.storage,dataset)));
        }
    }
    return live;
}
address walk_body(StatementInput input,Slice body,address live) on cpu
    requires nonzero(input.host.resolve) requires nonzero(input.host.literal) {
    StatementWalk walk=StatementWalk(address(),0u64,0u64);
    schedule_statement(walk,StatementStep::Body(BodyWork(body,ControlEdges(0u64,0u64))));
    address current=live;
    while(walk.count!=0u64){current=advance_statement(input,current,walk);}
    HeapFree(GetProcessHeap(),0,walk.pending);
    return current;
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
