module bootstrap.participation;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.names;
import bootstrap.declarations;
import bootstrap.operator_types;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address block,usize bytes) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address block) on cpu from "KERNEL32.dll";

struct BodyState { u32 domain; u32 local; u32 host; u32 target; u32 requirement; };
struct BodyPlan { BodyState state; Slice body; };

struct CallRows { address records; usize count; usize capacity; };
struct ParticipationRow { BodyPlan plan; CallRows calls; };

enum CallKind:u32 { Function=0; Record=1; Missing=2; Ambiguous=3; Stage=4; };
struct ResolvedCall { u64 callee; CallKind kind; };
struct CallEdge { u64 caller; u64 callee; address next; u32 statement; };
struct ScanContext { StorageView storage; u32 target; CallInputs inputs; u64 caller; address calls; };

address at(address base, u64 offset) on cpu { return unsafe_address(address_bits(base) + offset); }
T source_node<T>(ScanContext context, u64 offset) on cpu {
    return unsafe_position<T>(at(context.storage.nodes, offset));
}
u64 member(ScanContext context, Slice list, u64 index) on cpu {
    return source_node<u64>(context, list.offset + index * size_of<u64>());
}
NameBytes source_name(ScanContext context, Text text) on cpu {
    address base = context.storage.source;
    if (text.kind != 0) { base = context.storage.text; }
    return NameBytes(at(base, text.range.start), text.range.end - text.range.start);
}
bool named<const N:u32>(NameBytes name, read array<u8,N> text) on cpu {
    if (name.length != u64(N)) { return false; }
    for (index in 0..N) {
        if (unsafe_position<u8>(at(name.bytes, u64(index))) != text[index]) { return false; }
    }
    return true;
}
bool task_call(NameBytes name) on cpu {
    return named(name, "start_task") || named(name, "wait_task");
}

bool resource_call(NameBytes name) on cpu {
    return named(name, "dataset") || named(name, "upload") || named(name, "download");
}

bool stage_call(NameBytes name) on cpu {
    let form = source_collective(name.bytes, name.length).form;
    return form == CollectiveForm::Reduce || form == CollectiveForm::SegmentedReduce
        || form == CollectiveForm::Scan || form == CollectiveForm::SegmentedScan
        || source_custom_reduce(name.bytes, name.length) != 0
        || named(name, "clear_prefix") || named(name, "stable_sort_by_key") || named(name, "compact");
}

const u32 BODY_DOMAIN=1;
const u32 BODY_LOCAL=2;
const u32 BODY_HOST=4;

u32 visit_call(ScanContext context,Text text,bool statement) on cpu
    requires nonzero(context.inputs.records.visible) requires nonzero(context.inputs.functions.visible)
    requires nonzero(context.inputs.record) {
    NameBytes name=source_name(context,text);
    CallKind kind=visit_call_name(context,name,u32(statement));
    if(kind==CallKind::Stage){return BODY_DOMAIN;}
    if(kind==CallKind::Missing&&resource_call(name)){return BODY_HOST;}
    return kind!=CallKind::Function&&(statement||context.target==1) ? BODY_LOCAL : 0;
}

enum VisitKind : u32 { Expression=0; ExpressionStatement=1; Arguments=2; Statements=3; Arms=4; };
struct VisitItem { VisitKind kind; u64 offset; u64 count; };
struct VisitStack { address rows; u64 length; u64 capacity; };

void visit_push(inout VisitStack work,VisitItem item) on cpu {
    if(work.length==work.capacity){
        let heap=GetProcessHeap();
        if(work.capacity==0u64){
            work.capacity=8u64;
            work.rows=HeapAlloc(heap,0,work.capacity*size_of<VisitItem>());
        }else{
            work.capacity*=2u64;
            work.rows=HeapReAlloc(heap,0,work.rows,work.capacity*size_of<VisitItem>());
        }
        if(work.rows==address()){abort();}
    }
    unsafe_position<VisitItem>(at(work.rows,work.length*size_of<VisitItem>()))=item;
    work.length+=1u64;
}

VisitItem visit_pop(inout VisitStack work) on cpu {
    work.length-=1u64;
    return unsafe_position<VisitItem>(at(work.rows,work.length*size_of<VisitItem>()));
}

void push_expression(inout VisitStack work,ExprRef expression) on cpu {
    visit_push(work,VisitItem(VisitKind::Expression,expression.offset,1u64));
}

void push_sequence(inout VisitStack work,VisitKind kind,Slice list) on cpu {
    if(list.count!=0u64){visit_push(work,VisitItem(kind,list.offset,list.count));}
}

u32 visit_named_expression(ScanContext context,Text name,Slice arguments,bool statement,inout VisitStack work) on cpu
    requires nonzero(context.inputs.records.visible) requires nonzero(context.inputs.functions.visible)
    requires nonzero(context.inputs.record) {
    u32 result=visit_call(context,name,statement);
    if(result!=BODY_DOMAIN){push_sequence(work,VisitKind::Arguments,arguments);}
    return result;
}

void push_target_arguments(ScanContext context,ExprRef expression,inout VisitStack work) on cpu {
    ExprNode call=source_node<ExprNode>(context,expression.offset);
    match(call.kind){
        ExprKind::Call(value) { push_sequence(work,VisitKind::Arguments,value.arguments); }
        ExprKind::Specialize(value) { push_sequence(work,VisitKind::Arguments,value.arguments); }
        ExprKind::Number(unused) { }
        ExprKind::StaticU32(unused) { }
        ExprKind::Bool(unused) { }
        ExprKind::Name(unused) { }
        ExprKind::Member(unused) { }
        ExprKind::Index(unused) { }
        ExprKind::Invoke(unused) { }
        ExprKind::Construct(unused) { }
        ExprKind::FunctionRef(unused) { }
        ExprKind::Cooperate(unused) { }
        ExprKind::Target(unused) { }
        ExprKind::Unary(unused) { }
        ExprKind::Binary(unused) { }
        ExprKind::Select(unused) { }
    }
}

u32 visit_expression(ScanContext context,ExprRef reference,bool statement,inout VisitStack work) on cpu
    requires nonzero(context.inputs.records.visible) requires nonzero(context.inputs.functions.visible)
    requires nonzero(context.inputs.record) {
    ExprNode expression=source_node<ExprNode>(context,reference.offset);
    u32 local=context.target==1 ? BODY_LOCAL : 0;
    match(expression.kind){
        ExprKind::Target(value) {
            push_target_arguments(context,value.value,work);
            return BODY_HOST;
        }
        ExprKind::Call(value) {
            if(task_call(source_name(context,value.name))){
                push_sequence(work,VisitKind::Arguments,value.arguments);
                return BODY_HOST;
            }
            return visit_named_expression(context,value.name,value.arguments,statement,work);
        }
        ExprKind::Specialize(value) {
            return visit_named_expression(context,value.name,value.arguments,statement,work);
        }
        ExprKind::Invoke(value) {
            push_sequence(work,VisitKind::Arguments,value.arguments);
            push_expression(work,value.callee);
            return statement ? BODY_LOCAL : local;
        }
        ExprKind::Construct(value) {
            push_sequence(work,VisitKind::Arguments,value.arguments);
            return local;
        }
        ExprKind::Cooperate(value) {
            push_sequence(work,VisitKind::Arguments,value.arguments);
            return local;
        }
        ExprKind::Member(value) { push_expression(work,value.base); return local; }
        ExprKind::Unary(value) { push_expression(work,value.value); return local; }
        ExprKind::Index(value) {
            push_expression(work,value.index);
            push_expression(work,value.base);
            return local;
        }
        ExprKind::Binary(value) {
            push_expression(work,value.right);
            push_expression(work,value.left);
            return local;
        }
        ExprKind::Select(value) {
            push_expression(work,value.no);
            push_expression(work,value.yes);
            push_expression(work,value.condition);
            return local;
        }
        ExprKind::Number(unused) { return 0; }
        ExprKind::StaticU32(unused) { return 0; }
        ExprKind::Bool(unused) { return 0; }
        ExprKind::Name(unused) { return 0; }
        ExprKind::FunctionRef(unused) { return 0; }
    }
}

u32 visit_statement(ScanContext context,StmtNode statement,inout VisitStack work) on cpu {
    u32 local=context.target==1 ? BODY_LOCAL : 0;
    match(statement.kind){
        StmtKind::Parallel(unused) { return BODY_DOMAIN; }
        StmtKind::Phase() { return BODY_DOMAIN; }
        StmtKind::Expr(value) {
            visit_push(work,VisitItem(VisitKind::ExpressionStatement,value.offset,1u64));
            return 0;
        }
        StmtKind::For(value) {
            push_sequence(work,VisitKind::Statements,value.body);
            if(value.end.present!=0){push_expression(work,value.end.value);}
            push_expression(work,value.start);
            return local;
        }
        StmtKind::If(value) {
            push_sequence(work,VisitKind::Statements,value.no);
            push_sequence(work,VisitKind::Statements,value.yes);
            push_expression(work,value.condition);
            return local;
        }
        StmtKind::Match(value) {
            push_sequence(work,VisitKind::Arms,value.arms);
            push_expression(work,value.value);
            return BODY_LOCAL;
        }
        StmtKind::While(value) {
            push_sequence(work,VisitKind::Statements,value.body);
            push_expression(work,value.condition);
            return BODY_LOCAL;
        }
        StmtKind::Let(value) { push_expression(work,value.value); return local; }
        StmtKind::Assign(value) {
            push_expression(work,value.value);
            push_expression(work,value.target);
            return BODY_LOCAL;
        }
        StmtKind::Return(value) {
            if(value.present!=0){push_expression(work,value.value); return BODY_LOCAL;}
            return 0;
        }
        StmtKind::Seek(value) { push_expression(work,value.value); return BODY_LOCAL; }
        StmtKind::Declare(unused) { return BODY_LOCAL; }
        StmtKind::Break() { return BODY_LOCAL; }
        StmtKind::Continue() { return BODY_LOCAL; }
    }
}

u32 visit_item(ScanContext context,VisitItem item,inout VisitStack work) on cpu
    requires nonzero(context.inputs.records.visible) requires nonzero(context.inputs.functions.visible)
    requires nonzero(context.inputs.record) {
    if(item.kind==VisitKind::Expression||item.kind==VisitKind::ExpressionStatement){
        return visit_expression(context,ExprRef(item.offset),item.kind==VisitKind::ExpressionStatement,work);
    }
    // Resume the source sequence after the current child and its descendants.
    if(item.count>1u64){visit_push(work,VisitItem(item.kind,item.offset+size_of<u64>(),item.count-1u64));}
    u64 node=source_node<u64>(context,item.offset);
    if(item.kind==VisitKind::Arguments){return visit_expression(context,ExprRef(node),false,work);}
    if(item.kind==VisitKind::Statements){return visit_statement(context,source_node<StmtNode>(context,node),work);}
    ArmNode arm=source_node<ArmNode>(context,node);
    push_sequence(work,VisitKind::Statements,arm.body);
    return 0;
}

u32 visit_block(ScanContext context,Slice block) on cpu
    requires nonzero(context.inputs.records.visible) requires nonzero(context.inputs.functions.visible)
    requires nonzero(context.inputs.record) {
    VisitStack work=VisitStack(address(),0u64,0u64);
    push_sequence(work,VisitKind::Statements,block);
    u32 result=0;
    while(work.length!=0u64){
        VisitItem item=visit_pop(work);
        result|=visit_item(context,item,work);
    }
    if(work.rows!=address()){HeapFree(GetProcessHeap(),0,work.rows);}
    return result;
}

extern "C" u32 plan_body(address owner,u64 ordinal,SignatureNode source,u32 compiled,u32 requirement) on cpu {
    FunctionNode function = unsafe_position<FunctionNode>(at(source.storage.nodes,source.offset));
    BodyState state = BodyState(u32(compiled != 0 && requirement == 1),0,
        u32(compiled != 0 && requirement == 2),function.target,0);
    Slice body = function.kind == 0 && function.body.present != 0 ? function.body.value : Slice(0u64,0u64);
    unsafe_position<ParticipationRow>(row_at(batch_rows(owner),ordinal)).plan = BodyPlan(state,body);
    return u32(body.count != 0u64);
}

u64 function_ordinal(address catalog,NameBytes name) on cpu {
    Catalog entries = unsafe_position<Catalog>(catalog);
    u64 first = 0u64;
    u64 end = entries.count;
    while (first < end) {
        u64 middle = first+(end-first)/2u64;
        if (compare_name(ordered_entry(entries.ordered,middle).name,name) < i32(0)) {
            first = middle+1u64;
        } else { end = middle; }
    }
    return first;
}

ResolvedCall resolve_call(NameBytes name,CallScope scope,
    ResolutionCatalog records,ResolutionCatalog functions) on cpu
    requires nonzero(records.visible) requires nonzero(functions.visible) {
    let record = resolve_imports(records.catalog,name,scope.module_name,scope.imports,records.visible);
    if (record.count != 0u64) { return ResolvedCall(0u64,CallKind::Record); }
    let function = resolve_imports(functions.catalog,name,scope.module_name,scope.imports,functions.visible);
    if (function.count == 0u64) { return ResolvedCall(0u64,CallKind::Missing); }
    if (function.count != 1u64) { return ResolvedCall(0u64,CallKind::Ambiguous); }
    return ResolvedCall(function_ordinal(functions.catalog,function.name),CallKind::Function);
}


address edge_at(address calls,u64 index) on cpu { return at(calls,index*size_of<CallEdge>()); }
address row_at(address rows,u64 index) on cpu { return at(rows,index*size_of<ParticipationRow>()); }
address body_at(address rows,u64 index) on cpu { return address_of(unsafe_position<ParticipationRow>(row_at(rows,index)).plan.state); }
address batch_rows(address owner) on cpu { return at(owner,size_of<u64>()); }

extern "C" address create_rows(u64 count) on cpu {
    let owner = HeapAlloc(GetProcessHeap(),8,size_of<u64>()+count*size_of<ParticipationRow>());
    if (owner != address()) { unsafe_position<u64>(owner) = count; }
    return owner;
}
address slot(address rows,u64 index) on cpu { return at(rows,index*size_of<u64>()); }

void append_call(address owner,CallEdge edge) on cpu {
    CallRows calls = unsafe_position<CallRows>(owner);
    if (calls.count == calls.capacity) {
        let capacity = calls.capacity == 0u64 ? 4u64 : calls.capacity*2u64;
        let heap = GetProcessHeap();
        let bytes = capacity*size_of<CallEdge>();
        let records = calls.capacity == 0u64 ? HeapAlloc(heap,0,bytes) : HeapReAlloc(heap,0,calls.records,bytes);
        if (records == address()) { abort(); }
        calls.records = records;
        calls.capacity = capacity;
    }
    unsafe_position<CallEdge>(edge_at(calls.records,calls.count)) = edge;
    calls.count += 1u64;
    unsafe_position<CallRows>(owner) = calls;
}

CallKind visit_call_name(ScanContext context,NameBytes name,u32 statement) on cpu
    requires nonzero(context.inputs.records.visible) requires nonzero(context.inputs.functions.visible)
    requires nonzero(context.inputs.record) {
    let inputs = context.inputs;
    let call = resolve_call(name,inputs.scope,inputs.records,inputs.functions);
    if (inputs.observed != address()) {
        inputs.record(inputs.observed,name,u32(call.kind != CallKind::Record));
    }
    if (call.kind == CallKind::Function) {
        append_call(context.calls,CallEdge(context.caller,call.callee,address(),statement));
    }
    if (call.kind == CallKind::Missing && stage_call(name)) { return CallKind::Stage; }
    return call.kind;
}

extern "C" void scan_body(address owner,u64 ordinal,SignatureNode source,CallInputs inputs) on cpu
    requires nonzero(inputs.records.visible) requires nonzero(inputs.functions.visible)
    requires nonzero(inputs.record) {
    let row = row_at(batch_rows(owner),ordinal);
    let calls = address_of(unsafe_position<ParticipationRow>(row).calls);
    let plan = unsafe_position<ParticipationRow>(row).plan;
    BodyState state = plan.state;
    u32 requirements=visit_block(ScanContext(source.storage,state.target,inputs,ordinal,calls),plan.body);
    state.domain|=u32((requirements&BODY_DOMAIN)!=0);
    state.local|=u32((requirements&BODY_LOCAL)!=0);
    state.host|=u32((requirements&BODY_HOST)!=0);
    unsafe_position<ParticipationRow>(row).plan.state = state;
}

extern "C" u32 read_requirement(address owner,u64 ordinal) on cpu {
    return unsafe_position<BodyState>(body_at(batch_rows(owner),ordinal)).requirement;
}

extern "C" void release_rows(address owner) on cpu {
    let heap = GetProcessHeap();
    let rows = batch_rows(owner);
    let count = unsafe_position<u64>(owner);
    u64 index = 0u64;
    while (index < count) {
        let records = unsafe_position<ParticipationRow>(row_at(rows,index)).calls.records;
        if (records != address()) { HeapFree(heap,0,records); }
        index += 1u64;
    }
    HeapFree(heap,0,owner);
}

void register_callers(address rows,u64 count,address heads) on cpu {
    u64 row = 0u64;
    while (row < count) {
        let owner = address_of(unsafe_position<ParticipationRow>(row_at(rows,row)).calls);
        let calls = unsafe_position<CallRows>(owner);
        u64 edges = 0u64;
        u64 index = 0u64;
        while (index < calls.count) {
            CallEdge current = unsafe_position<CallEdge>(edge_at(calls.records,index));
            index += 1u64;
            let head = slot(heads,current.callee);
            let previous = unsafe_position<address>(head);
            if (previous != address() && unsafe_position<CallEdge>(previous).caller == current.caller) {
                unsafe_position<CallEdge>(previous).statement |= current.statement;
                continue;
            }
            current.next = previous;
            let destination = edge_at(calls.records,edges);
            unsafe_position<CallEdge>(destination) = current;
            unsafe_position<address>(head) = destination;
            edges += 1u64;
        }
        unsafe_position<CallRows>(owner).count = edges;
        row += 1u64;
    }
}

void propagate(address rows,u64 count,address heads,address ready,bool host) on cpu {
    u64 end = 0u64;
    u64 index = 0u64;
    while (index < count) {
        let state = unsafe_position<BodyState>(body_at(rows,index));
        if ((host ? state.host : state.domain) != 0) {
            unsafe_position<u64>(slot(ready,end)) = index;
            end += 1u64;
        }
        index += 1u64;
    }
    u64 next = 0u64;
    while (next < end) {
        let callee = unsafe_position<u64>(slot(ready,next));
        next += 1u64;
        address edge = unsafe_position<address>(slot(heads,callee));
        while (edge != address()) {
            let call = unsafe_position<CallEdge>(edge);
            let caller = body_at(rows,call.caller);
            BodyState state = unsafe_position<BodyState>(caller);
            if ((host ? state.host : state.domain) == 0) {
                if (host) { state.host = 1; } else { state.domain = 1; }
                unsafe_position<BodyState>(caller) = state;
                unsafe_position<u64>(slot(ready,end)) = call.caller;
                end += 1u64;
            }
            edge = call.next;
        }
    }
}

extern "C" bool solve(address owner) on cpu {
    let count = unsafe_position<u64>(owner);
    if (count == 0u64) { return true; }
    let rows = batch_rows(owner);
    let heap = GetProcessHeap();
    let heads = HeapAlloc(heap,8,count*2u64*size_of<u64>());
    if (heads == address()) { return false; }
    let ready = slot(heads,count);
    register_callers(rows,count,heads);
    propagate(rows,count,heads,ready,false);

    u64 index = 0u64;
    while (index < count) {
        let caller = body_at(rows,index);
        let state = unsafe_position<BodyState>(caller);
        if (state.domain != 0) {
            let calls = unsafe_position<ParticipationRow>(row_at(rows,index)).calls;
            u32 host = state.local;
            u64 edge_index = 0u64;
            while (host == 0 && edge_index < calls.count) {
                let edge = unsafe_position<CallEdge>(edge_at(calls.records,edge_index));
                let callee = unsafe_position<BodyState>(body_at(rows,edge.callee));
                host = u32(callee.domain == 0 && (edge.statement != 0 || state.target == 1 || callee.target == 1));
                edge_index += 1u64;
            }
            unsafe_position<BodyState>(caller).host |= host;
        }
        index += 1u64;
    }
    propagate(rows,count,heads,ready,true);
    index = 0u64;
    while (index < count) {
        let row = body_at(rows,index);
        let state = unsafe_position<BodyState>(row);
        unsafe_position<BodyState>(row).requirement = state.host != 0 ? 2 : state.domain != 0 ? 1 : 0;
        index += 1u64;
    }
    HeapFree(heap,0,heads);
    return true;
}
