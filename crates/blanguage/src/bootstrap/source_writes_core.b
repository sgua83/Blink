module bootstrap.source_writes_core;
import blink.windows.native_rows;
import bootstrap.clause_storage;

T node<T>(StorageView storage, u64 offset) on cpu {
    return unsafe_position<T>(at(storage.nodes, offset));
}
void reserve_loop_rows(inout LoopStorage storage, usize count, usize width) on cpu requires nonzero(width) {
    if (count<=storage.capacity) { return; }
    let limit = 9223372036854775807u64 / width;
    if (count>limit) { abort_memory(); }
    let next = min(limit,max(count,max(8u64,storage.capacity*2u64)));
    let data = realloc_bytes(storage.data,next*width);
    if (data==address()) { abort_memory(); }
    storage.data = data;
    storage.capacity = next;
}
address append_loop_row(inout LoopStorage storage, usize width) on cpu requires nonzero(width) {
    let next = storage.count+1u64;
    reserve_loop_rows(storage,next,width);
    let row = unsafe_address(address_bits(storage.data)+storage.count*width);
    storage.count += 1u64;
    return row;
}
void push_effect_binding(inout LoopStorage rows,StatementBinding row) on cpu {
    unsafe_position<StatementBinding>(append_loop_row(rows,size_of<StatementBinding>())) = row;
}
Optional<ExprRef> immutable_effect_initializer(EffectBindingTable locals,usize index,NameBytes name,
    ExpressionBindings uses) on cpu requires nonzero(uses.mutable_name) {
    if (uses.uses==address()) { return Optional<ExprRef>(0,ExprRef(0u64)); }
    let initial=effect_inferred_initializer(effect_binding_source(locals,index));
    if (initial.present!=0 && uses.mutable_name(uses.uses,name)!=0) {
        return Optional<ExprRef>(0,initial.value);
    }
    return initial;
}
address at(address base, u64 offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}
u64 member(StorageView storage, Slice list, u64 index) on cpu {
    return node<u64>(storage, list.offset + index * 8u64);
}
NameBytes source_text(StorageView storage, bootstrap.ast_storage::Text text) on cpu {
    address base = text.kind == 0 ? storage.source : storage.text;
    return NameBytes(at(base, text.range.start), text.range.end - text.range.start);
}
ExpressionStep expression_result(ExpressionAction kind) on cpu {
    return ExpressionStep(kind,ExprRef(0u64),Access::Value,WritePath::Direct,
        EvaluatedCondition(address(),address()));
}
ExpressionStep action(inout ExpressionCursor cursor,u32 phase,ExpressionAction kind) on cpu {
    cursor.phase = phase;
    cursor.argument = 0u64;
    return expression_result(kind);
}
ExpressionStep visit(inout ExpressionCursor cursor,u32 phase,ExprRef child,Access access,WritePath path) on cpu {
    ExpressionStep step=action(cursor,phase,ExpressionAction::Visit);
    step.child = child; step.access = access; step.path = path;
    return step;
}
address empty_write_clause() on cpu {
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    return clause_facts(address_of(facts));
}
EvaluatedCondition literal_write_condition(bool truth) on cpu {
    return truth ? EvaluatedCondition(clause_impossible(), empty_write_clause())
        : EvaluatedCondition(empty_write_clause(), clause_impossible());
}
EvaluatedCondition retained_write_condition(address predicate) on cpu {
    if (predicate == address()) { return EvaluatedCondition(address(), address()); }
    let condition = unsafe_position<EvaluatedCondition>(predicate);
    clause_retain(condition.no);
    clause_retain(condition.yes);
    return condition;
}
EvaluatedCondition combine_write_conditions(EvaluatedCondition a, EvaluatedCondition b, bool any) on cpu {
    return any
        ? EvaluatedCondition(combine_clause_both(a.no, b.no), combine_clause_either(a.yes, b.yes))
        : EvaluatedCondition(combine_clause_either(a.no, b.no), combine_clause_both(a.yes, b.yes));
}
StatementBinding parallel_scope_binding(bootstrap.ast_storage::Text name, bootstrap.ast_storage::Text dataset) on cpu {
    return StatementBinding(EffectLocalKind::NamedElement, name, dataset,
        Optional<TypeRef>(0, TypeRef(0u64)), ExprRef(0u64), Slice(0u64, 0u64));
}
extern "C" void impl_drop_loop_storage(inout LoopStorage storage) on cpu {
    free_bytes(storage.data);
    storage = LoopStorage(address(), 0u64, 0u64);
}
extern "C" bool impl_numeric_loop_control(StorageView storage, Slice body, u32 seek) on cpu {
    u64 i = 0u64; while (i < body.count) {
        match (node<StmtNode>(storage, member(storage, body, i)).kind) {
            StmtKind::Break() { if (seek == 0) { return true; } }
            StmtKind::Seek(value) { if (seek != 0) { return true; } }
            StmtKind::If(value) {
                if (impl_numeric_loop_control(storage, value.yes, seek) || impl_numeric_loop_control(storage, value.no, seek)) { return true; }
            }
            StmtKind::Match(value) {
                u64 arm = 0u64; while (arm < value.arms.count) {
                    if (impl_numeric_loop_control(storage, node<ArmNode>(storage, member(storage, value.arms, arm)).body, seek)) { return true; }
                    arm += 1u64;
                }
            }
            StmtKind::Declare(value) {}
            StmtKind::Let(value) {}
            StmtKind::Assign(value) {}
            StmtKind::Expr(value) {}
            StmtKind::While(value) {}
            StmtKind::For(value) {}
            StmtKind::Parallel(value) {}
            StmtKind::Return(value) {}
            StmtKind::Continue() {}
            StmtKind::Phase() {}
        }
        i += 1u64;
    }
    return false;
}
extern "C" void impl_release_write_condition(read EvaluatedCondition value) on cpu {
    clause_release(value.no);
    clause_release(value.yes);
}
