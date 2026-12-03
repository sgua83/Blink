module bootstrap.participation;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.names;
import bootstrap.declarations;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address block) on cpu from "KERNEL32.dll";

struct ScanContext { StorageView storage; u32 target; address world; };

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
    return named(name, array<u8,10>(u8(115),u8(116),u8(97),u8(114),u8(116),u8(95),u8(116),u8(97),u8(115),u8(107)))
    || named(name, array<u8,9>(u8(119),u8(97),u8(105),u8(116),u8(95),u8(116),u8(97),u8(115),u8(107)));
}
bool resource_call(NameBytes name) on cpu {
    return named(name, array<u8,7>(u8(100),u8(97),u8(116),u8(97),u8(115),u8(101),u8(116)))
    || named(name, array<u8,6>(u8(117),u8(112),u8(108),u8(111),u8(97),u8(100)))
    || named(name, array<u8,8>(u8(100),u8(111),u8(119),u8(110),u8(108),u8(111),u8(97),u8(100)));
}

bool visit_call(ScanContext context, Text text, bool statement, inout BodyState state,
cfn<CallKind,address,NameBytes,u32> lookup) on cpu requires nonzero(lookup) {
    NameBytes name = source_name(context, text);
    CallKind kind = lookup(context.world, name, u32(statement));
    if (kind == CallKind::Missing && resource_call(name)) { state.host = 1; }
    else if (kind == CallKind::Stage) { state.domain = 1; return true; }
    else if (kind != CallKind::Function) { state.local |= u32(statement || context.target == 1); }
    return false;
}

void visit_arguments(ScanContext context, Slice arguments, inout BodyState state,
cfn<CallKind,address,NameBytes,u32> lookup) on cpu requires nonzero(lookup) {
    u64 argument = 0u64;
    while (argument < arguments.count) {
        visit_expression(context, ExprRef(member(context, arguments, argument)), false, state, lookup);
        argument += 1u64;
    }
}

void visit_expression(ScanContext context, ExprRef reference, bool statement, inout BodyState state,
cfn<CallKind,address,NameBytes,u32> lookup) on cpu requires nonzero(lookup) {
    ExprNode expression = source_node<ExprNode>(context, reference.offset);
    match (expression.kind) {
        ExprKind::Target(value) {
            state.host = 1;
            ExprNode call = source_node<ExprNode>(context, value.value.offset);
            match (call.kind) {
                ExprKind::Call(target_call) { visit_arguments(context, target_call.arguments, state, lookup); }
                ExprKind::Specialize(target_specialized) { visit_arguments(context, target_specialized.arguments, state, lookup); }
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
        ExprKind::Call(value) {
            if (task_call(source_name(context, value.name))) {
                state.host = 1; visit_arguments(context, value.arguments, state, lookup);
            } else if (!visit_call(context, value.name, statement, state, lookup)) {
                visit_arguments(context, value.arguments, state, lookup);
            }
        }
        ExprKind::Specialize(value) {
            if (!visit_call(context, value.name, statement, state, lookup)) {
                visit_arguments(context, value.arguments, state, lookup);
            }
        }
        ExprKind::Invoke(value) {
            state.local |= u32(statement || context.target == 1);
            visit_expression(context, value.callee, false, state, lookup);
            visit_arguments(context, value.arguments, state, lookup);
        }
        ExprKind::Construct(value) {
            state.local |= u32(context.target == 1); visit_arguments(context, value.arguments, state, lookup);
        }
        ExprKind::Cooperate(value) {
            state.local |= u32(context.target == 1); visit_arguments(context, value.arguments, state, lookup);
        }
        ExprKind::Member(value) {
            state.local |= u32(context.target == 1); visit_expression(context, value.base, false, state, lookup);
        }
        ExprKind::Unary(value) {
            state.local |= u32(context.target == 1); visit_expression(context, value.value, false, state, lookup);
        }
        ExprKind::Index(value) {
            state.local |= u32(context.target == 1);
            visit_expression(context, value.base, false, state, lookup);
            visit_expression(context, value.index, false, state, lookup);
        }
        ExprKind::Binary(value) {
            state.local |= u32(context.target == 1);
            visit_expression(context, value.left, false, state, lookup);
            visit_expression(context, value.right, false, state, lookup);
        }
        ExprKind::Select(value) {
            state.local |= u32(context.target == 1);
            visit_expression(context, value.condition, false, state, lookup);
            visit_expression(context, value.yes, false, state, lookup);
            visit_expression(context, value.no, false, state, lookup);
        }
        ExprKind::Number(unused) { }
        ExprKind::StaticU32(unused) { }
        ExprKind::Bool(unused) { }
        ExprKind::Name(unused) { }
        ExprKind::FunctionRef(unused) { }
    }
}

void visit_block(ScanContext context, Slice block, inout BodyState state,
cfn<CallKind,address,NameBytes,u32> lookup) on cpu requires nonzero(lookup) {
    u64 statement_index = 0u64;
    while (statement_index < block.count) {
        StmtNode statement = source_node<StmtNode>(context, member(context, block, statement_index));
        match (statement.kind) {
            StmtKind::Parallel(unused) { state.domain = 1; }
            StmtKind::Phase() { state.domain = 1; }
            StmtKind::Expr(value) { visit_expression(context, value, true, state, lookup); }
            StmtKind::For(value) {
                state.local |= u32(context.target == 1);
                visit_expression(context, value.start, false, state, lookup);
                if (value.end.present != 0) { visit_expression(context, value.end.value, false, state, lookup); }
                visit_block(context, value.body, state, lookup);
            }
            StmtKind::If(value) {
                state.local |= u32(context.target == 1);
                visit_expression(context, value.condition, false, state, lookup);
                visit_block(context, value.yes, state, lookup);
                visit_block(context, value.no, state, lookup);
            }
            StmtKind::Match(value) {
                state.local = 1; visit_expression(context, value.value, false, state, lookup);
                u64 arm_index = 0u64;
                while (arm_index < value.arms.count) {
                    ArmNode branch = source_node<ArmNode>(context, member(context, value.arms, arm_index));
                    visit_block(context, branch.body, state, lookup);
                    arm_index += 1u64;
                }
            }
            StmtKind::While(value) {
                state.local = 1; visit_expression(context, value.condition, false, state, lookup);
                visit_block(context, value.body, state, lookup);
            }
            StmtKind::Let(value) {
                state.local |= u32(context.target == 1); visit_expression(context, value.value, false, state, lookup);
            }
            StmtKind::Assign(value) {
                state.local = 1; visit_expression(context, value.target, false, state, lookup);
                visit_expression(context, value.value, false, state, lookup);
            }
            StmtKind::Return(value) {
                if (value.present != 0) { state.local = 1; visit_expression(context, value.value, false, state, lookup); }
            }
            StmtKind::Seek(value) { state.local = 1; visit_expression(context, value.value, false, state, lookup); }
            StmtKind::Declare(unused) { state.local = 1; }
            StmtKind::Break() { state.local = 1; }
            StmtKind::Continue() { state.local = 1; }
        }
        statement_index += 1u64;
    }
}

extern "C" BodyPlan plan_body(SignatureNode source,u32 compiled,u32 requirement) on cpu {
    FunctionNode function = unsafe_position<FunctionNode>(at(source.storage.nodes,source.offset));
    BodyState state = BodyState(u32(compiled != 0 && requirement == 1),0,
        u32(compiled != 0 && requirement == 2),function.target,0);
    Slice body = function.kind == 0 && function.body.present != 0 ? function.body.value : Slice(0u64,0u64);
    return BodyPlan(state,body);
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

extern "C" ResolvedCall resolve_call(NameBytes name,CallScope scope,
    ResolutionCatalog records,ResolutionCatalog functions) on cpu
    requires nonzero(records.visible) requires nonzero(functions.visible) {
    let record = resolve_imports(records.catalog,name,scope.module_name,scope.imports,records.visible);
    if (record.count != 0u64) { return ResolvedCall(0u64,CallKind::Record); }
    let function = resolve_imports(functions.catalog,name,scope.module_name,scope.imports,functions.visible);
    if (function.count == 0u64) { return ResolvedCall(0u64,CallKind::Missing); }
    if (function.count != 1u64) { return ResolvedCall(0u64,CallKind::Ambiguous); }
    return ResolvedCall(function_ordinal(functions.catalog,function.name),CallKind::Function);
}

extern "C" BodyState scan_body(SignatureNode source,BodyPlan plan,address context,
    cfn<CallKind,address,NameBytes,u32> lookup) on cpu requires nonzero(lookup) {
    BodyState state = plan.state;
    visit_block(ScanContext(source.storage,state.target,context),plan.body,state,lookup);
    return state;
}

address body_at(address states,u64 index) on cpu { return at(states,index*size_of<BodyState>()); }
address edge_at(address calls,u64 index) on cpu { return at(calls,index*size_of<CallEdge>()); }
address slot(address rows,u64 index) on cpu { return at(rows,index*size_of<u64>()); }

u64 register_callers(address calls,u64 count,address heads) on cpu {
    u64 edges = 0u64;
    u64 index = 0u64;
    while (index < count) {
        CallEdge current = unsafe_position<CallEdge>(edge_at(calls,index));
        index += 1u64;
        address head = slot(heads,current.callee);
        u64 previous = unsafe_position<u64>(head);
        // Work returns in declaration order, so all calls from one body are consecutive.
        if (previous != 0u64) {
            address prior = edge_at(calls,previous-1u64);
            if (unsafe_position<CallEdge>(prior).caller == current.caller) {
                unsafe_position<CallEdge>(prior).statement |= current.statement;
                continue;
            }
        }
        current.next = previous;
        unsafe_position<CallEdge>(edge_at(calls,edges)) = current;
        edges += 1u64;
        unsafe_position<u64>(head) = edges;
    }
    return edges;
}

void propagate(address states,u64 count,address calls,address heads,address ready,bool host) on cpu {
    u64 end = 0u64;
    u64 index = 0u64;
    while (index < count) {
        BodyState state = unsafe_position<BodyState>(body_at(states,index));
        if ((host ? state.host : state.domain) != 0) {
            unsafe_position<u64>(slot(ready,end)) = index;
            end += 1u64;
        }
        index += 1u64;
    }
    u64 next = 0u64;
    while (next < end) {
        u64 callee = unsafe_position<u64>(slot(ready,next));
        next += 1u64;
        u64 edge = unsafe_position<u64>(slot(heads,callee));
        while (edge != 0u64) {
            CallEdge call = unsafe_position<CallEdge>(edge_at(calls,edge-1u64));
            address caller = body_at(states,call.caller);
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

extern "C" bool solve(address states,u64 count,address calls,u64 call_count) on cpu {
    if (count == 0u64) { return true; }
    handle heap = GetProcessHeap();
    address heads = HeapAlloc(heap,8,count*2u64*size_of<u64>());
    if (address_bits(heads) == 0u64) { return false; }
    address ready = slot(heads,count);
    u64 edges = register_callers(calls,call_count,heads);
    propagate(states,count,calls,heads,ready,false);

    u64 index = 0u64;
    while (index < count) {
        address caller = body_at(states,index);
        let state = unsafe_position<BodyState>(caller);
        if (state.domain != 0 && state.local != 0) { unsafe_position<BodyState>(caller).host = 1; }
        index += 1u64;
    }
    index = 0u64;
    while (index < edges) {
        CallEdge edge = unsafe_position<CallEdge>(edge_at(calls,index));
        address caller = body_at(states,edge.caller);
        BodyState left = unsafe_position<BodyState>(caller);
        BodyState right = unsafe_position<BodyState>(body_at(states,edge.callee));
        if (left.domain != 0 && right.domain == 0 && (edge.statement != 0 || left.target == 1 || right.target == 1)) {
            unsafe_position<BodyState>(caller).host = 1;
        }
        index += 1u64;
    }
    propagate(states,count,calls,heads,ready,true);
    index = 0u64;
    while (index < count) {
        address row = body_at(states,index);
        let state = unsafe_position<BodyState>(row);
        unsafe_position<BodyState>(row).requirement = state.host != 0 ? 2 : state.domain != 0 ? 1 : 0;
        index += 1u64;
    }
    HeapFree(heap,0,heads);
    return true;
}
