module bootstrap.source_writes_walk;
import bootstrap.clause_storage;

T node<T>(StorageView storage, u64 offset) on cpu {
    return unsafe_position<T>(at(storage.nodes, offset));
}
bool spelling<const N:u32>(StorageView storage, bootstrap.ast_storage::Text text, read array<u8,N> expected) on cpu {
    let token = source_text(storage, text);
    if (token.length != u64(N)) { return false; }
    for (i in 0..N) {
        if (unsafe_position<u8>(at(token.bytes, u64(i))) != expected[i]) { return false; }
    }
    return true;
}
LoopStorage impl_copy_effect_bindings(EffectBindingTable table) on cpu {
    LoopStorage rows = LoopStorage(address(),0u64,0u64);
    reserve_loop_rows(rows,table.count,size_of<StatementBinding>());
    usize index = 0u64;
    while (index<table.count) {
        let source = effect_binding_source(table,index);
        let destination = unsafe_address(address_bits(rows.data)+index*size_of<StatementBinding>());
        unsafe_position<StatementBinding>(destination) = unsafe_position<StatementBinding>(source.row);
        index += 1u64;
    }
    rows.count = table.count;
    return rows;
}
WriteComparison ordered_write_comparison(u32 reverse,u32 strict) on cpu {
    return WriteComparison(WriteComparisonKind::Ordered,reverse,strict,0);
}
WriteComparison snapshot_comparison(EffectOperator operation) on cpu {
    if (operation==EffectOperator::Equal || operation==EffectOperator::Distinct) {
        return WriteComparison(WriteComparisonKind::Equality,0,0,u32(operation==EffectOperator::Distinct));
    }
    return ordered_write_comparison(u32(operation==EffectOperator::Above || operation==EffectOperator::AtLeast),
        u32(operation==EffectOperator::Below || operation==EffectOperator::Above));
}
SnapshotSource impl_snapshot_source(SignatureNode source,EffectBindingTable locals,BindingView bindings,
    NameBytes ordinal,ExpressionBindings uses) on cpu requires nonzero(uses.mutable_name) {
    let syntax=effect_expression(source);
    SnapshotSource result=SnapshotSource(SnapshotNeed::Place,0,locals.count,syntax.left,syntax.right,
        syntax.text,syntax.types.value,ordered_write_comparison(0,0));
    if (syntax.kind==EffectExprKind::Name) {
        let name=source_text(source.storage,syntax.text);
        let value=bound_value(bindings,name);
        if (value.present!=0) {
            result.need=SnapshotNeed::Value;
            result.value=value.value;
        } else if (ordinal.bytes!=address() && compare_name(name,ordinal)==0) {
            result.need=SnapshotNeed::Ordinal;
        } else {
            let index=effect_binding(locals,name);
            if (index!=locals.count) {
                let initial=immutable_effect_initializer(locals,index,name,uses);
                if (initial.present!=0) {
                    result.need=SnapshotNeed::Initializer;
                    result.limit=index;
                    result.query=initial.value;
                }
            }
        }
    } else if (syntax.kind==EffectExprKind::Member && syntax.value==1) {
        result.need=SnapshotNeed::DatasetLength;
    } else if (syntax.kind==EffectExprKind::Call &&
        ((syntax.value==0 && syntax.call==EffectCallKind::Address) ||
            (syntax.value==1 && syntax.call==EffectCallKind::Position))) {
        if (syntax.arguments.count!=1u64) {
            result.need=SnapshotNeed::Missing;
        } else {
            result.need=syntax.call==EffectCallKind::Address ? SnapshotNeed::AddressOf : SnapshotNeed::Position;
            result.query=ExprRef(member(source.storage,syntax.arguments,0u64));
        }
    } else if (syntax.kind==EffectExprKind::Member || syntax.kind==EffectExprKind::Element) {
        let base=bootstrap.ownership_projection::Source(source.storage.nodes,source.storage.source,source.storage.text,syntax.left);
        if (bootstrap.ownership_projection::place_root(base).kind==PlaceRootKind::Address) {
            result.need=syntax.kind==EffectExprKind::Member ? SnapshotNeed::AddressMember : SnapshotNeed::AddressElement;
        }
    } else if (syntax.kind==EffectExprKind::U32) {
        result.need=SnapshotNeed::Value;
        result.value=syntax.value;
    } else if (syntax.kind==EffectExprKind::Number) {
        result.need=SnapshotNeed::Number;
    } else if (syntax.kind==EffectExprKind::Binary) {
        if (syntax.operation==EffectOperator::And || syntax.operation==EffectOperator::Or) {
            result.need=SnapshotNeed::Boolean;
            result.value=u32(syntax.operation==EffectOperator::Or);
        } else if (syntax.operation!=EffectOperator::Other) {
            result.need=SnapshotNeed::Comparison;
            result.comparison=snapshot_comparison(syntax.operation);
        }
    } else if (syntax.kind==EffectExprKind::Bool) {
        result.need=SnapshotNeed::Literal;
        result.value=syntax.value;
    }
    return result;
}
SnapshotRoot impl_snapshot_root(bootstrap.ownership_projection::Source source,EffectBindingTable locals) on cpu {
    let root=bootstrap.ownership_projection::place_root(source);
    let name=NameBytes(root.name.data,root.name.count);
    let absent=NameBytes(address(),0u64);
    if (root.kind!=PlaceRootKind::Named) { return SnapshotRoot(SnapshotRootKind::Missing,name,absent); }
    let index=effect_binding(locals,name);
    if (index==locals.count) { return SnapshotRoot(SnapshotRootKind::Current,name,absent); }
    let element=effect_named_element(effect_binding_source(locals,index));
    let prefix=EffectBindingTable(locals.storage,locals.rows,index);
    if (element.present!=0 && effect_binding(prefix,element.value)==index) {
        return SnapshotRoot(SnapshotRootKind::Element,name,element.value);
    }
    return SnapshotRoot(SnapshotRootKind::Missing,name,absent);
}
address impl_append_deferred_write(inout DeferredWrites writes,usize width) on cpu requires nonzero(width) {
    return append_loop_row(writes.storage,width);
}
address impl_take_deferred_write(inout DeferredWrites writes,usize width) on cpu {
    if (writes.next==writes.storage.count) { return address(); }
    let row=unsafe_address(address_bits(writes.storage.data)+writes.next*width);
    writes.next+=1u64;
    if (writes.next==writes.storage.count) {
        writes.next=0u64;
        writes.storage.count=0u64;
    }
    return row;
}
void impl_drop_deferred_writes(inout DeferredWrites writes,usize width,cfn<void,address> release) on cpu
    requires nonzero(release) {
    address item=impl_take_deferred_write(writes,width);
    while(item!=address()) {
        release(item);
        item=impl_take_deferred_write(writes,width);
    }
    impl_drop_loop_storage(writes.storage);
}
PlaceRoot write_root(StorageView storage, ExprRef target) on cpu {
    return bootstrap.ownership_projection::place_root(
        bootstrap.ownership_projection::Source(storage.nodes, storage.source, storage.text, target));
}
ExpressionStep control(inout ExpressionCursor cursor,ExprRef child) on cpu {
    ExpressionStep step=visit(cursor,1,child,Access::Value,WritePath::Direct);
    cursor.capture = Capture::Control;
    return step;
}
ExpressionStep resource_step(inout ExpressionCursor cursor,u32 phase,Access access,u32 resource) on cpu {
    if (access==Access::Value) {
        if (phase==4) { return action(cursor,5,ExpressionAction::Resource); }
        if (phase==5 && resource!=0) { return action(cursor,6,ExpressionAction::Move); }
    }
    return expression_result(ExpressionAction::Finish);
}
Truth write_truth(address condition) on cpu {
    if (condition == address()) { return Truth::Absent; }
    let value = unsafe_position<EvaluatedCondition>(condition);
    let no = unsafe_position<StoredClause>(value.no).kind == StoredClauseKind::Impossible;
    let yes = unsafe_position<StoredClause>(value.yes).kind == StoredClauseKind::Impossible;
    if (no == yes) { return Truth::Conditional; }
    return no ? Truth::True : Truth::False;
}
EvaluatedCondition write_path_condition(WritePath path,address predicate) on cpu {
    bool positive=path==WritePath::WhenTrue || path==WritePath::TrueMoves;
    bool negative=path==WritePath::WhenFalse || path==WritePath::FalseMoves;
    if ((!positive && !negative) || predicate==address()) {
        return EvaluatedCondition(empty_write_clause(),empty_write_clause());
    }
    let condition = retained_write_condition(predicate);
    return negative ? EvaluatedCondition(condition.yes,condition.no) : condition;
}
void impl_restrict_write_position(inout EvaluatedCondition previous,EvaluatedCondition condition) on cpu {
    if (previous.no == address()) {
        previous = condition;
        return;
    }
    let restricted = combine_write_conditions(previous,condition,false);
    impl_release_write_condition(previous);
    impl_release_write_condition(condition);
    previous = restricted;
}
void impl_restrict_write_path(WritePath path,inout EvaluatedCondition previous,address predicate) on cpu {
    impl_restrict_write_position(previous,write_path_condition(path,predicate));
}
EvaluatedCondition impl_write_boolean(address left,address right,u32 any) on cpu {
    let absent = EvaluatedCondition(address(), address());
    if (left == address() && right == address()) { return absent; }
    let empty=left==address() || right==address() ? empty_write_clause() : address();
    let unknown = EvaluatedCondition(empty, empty);
    let a = left == address() ? unknown : unsafe_position<EvaluatedCondition>(left);
    let b = right == address() ? unknown : unsafe_position<EvaluatedCondition>(right);
    let combined = combine_write_conditions(a, b, any!=0);
    if (empty != address()) { clause_release(empty); }
    if (clause_source(address_of(combined.no)).empty != 0
        && clause_source(address_of(combined.yes)).empty != 0) {
        impl_release_write_condition(combined);
        return absent;
    }
    return combined;
}
ExpressionStep impl_expression_step(SignatureNode source,inout ExpressionCursor cursor,
    Access access,ExpressionBindings bindings,u32 loop_scope,EvaluatedCondition previous,u32 fact)
    on cpu requires nonzero(bindings.mutable_name) {
    if (cursor.capture == Capture::Control) {
        cursor.control = previous;
    } else if (cursor.capture == Capture::Right) {
        cursor.right = previous;
    } else {
        impl_release_write_condition(previous);
    }
    cursor.capture = Capture::Discard;
    let branch_condition = cursor.control.no == address() ? address() :
        unsafe_address(address_bits(address_of(cursor.control)));
    let right_condition = cursor.right.no == address() ? address() :
        unsafe_address(address_bits(address_of(cursor.right)));
    let current = u32(bindings.uses!=address());
    let truth = write_truth(branch_condition);
    StorageView storage = source.storage;
    ExprNode expression = node<ExprNode>(storage, source.offset);
    let phase=cursor.phase;
    let argument=cursor.argument;
    ExpressionStep finished=expression_result(ExpressionAction::Finish);
    match (expression.kind) {
        ExprKind::Bool(value) {
            finished.condition = literal_write_condition(value != 0);
        }
        ExprKind::Name(name) {
            if (phase == 0 && (loop_scope != 0 ||
                (current != 0 && bindings.mutable_name(bindings.uses,source_text(storage,name))==0))) {
                cursor.capture = Capture::Right;
                return action(cursor,4, ExpressionAction::Name);
            }
            ExpressionStep step = resource_step(cursor,phase < 4 ? 4 : phase, access, fact);
            if (step.action==ExpressionAction::Finish) { step.condition = retained_write_condition(right_condition); }
            return step;
        }
        ExprKind::Member(value) {
            if (phase == 0) { return visit(cursor,4, value.base, Access::Read, WritePath::Direct); }
            return resource_step(cursor,phase, access, fact);
        }
        ExprKind::Index(value) {
            if (phase == 0) { return visit(cursor,1, value.base, Access::Read, WritePath::Direct); }
            if (phase == 1) { return visit(cursor,4, value.index, Access::Value, WritePath::Direct); }
            return resource_step(cursor,phase, access, fact);
        }
        ExprKind::Target(value) {
            if (phase == 0) { return visit(cursor,1, value.value, access, WritePath::Direct); }
        }
        ExprKind::Unary(value) {
            if (phase == 0) { return control(cursor,value.value); }
            if (truth != Truth::Absent && spelling(storage, value.operation, "!")) {
                finished.condition = write_path_condition(WritePath::WhenFalse, branch_condition);
            }
        }
        ExprKind::Binary(value) {
            if (phase == 0) { return control(cursor,value.left); }
            bool and = spelling(storage, value.operation, "&&");
            bool or = spelling(storage, value.operation, "||");
            if (phase == 1 && (current == 0 || !((and && truth == Truth::False) || (or && truth == Truth::True)))) {
                ExpressionStep step = visit(cursor,2, value.right, Access::Value, and ? WritePath::TrueMoves : or ? WritePath::FalseMoves : WritePath::Direct);
                if (and || or) { cursor.capture = Capture::Right; }
                return step;
            }
            if (and || or) {
                finished.condition = impl_write_boolean(branch_condition,right_condition,u32(or));
            } else {
                if (phase < 3 && current != 0 && (spelling(storage, value.operation, "==") || spelling(storage, value.operation, "!=")
                    || spelling(storage, value.operation, "<") || spelling(storage, value.operation, "<=")
                    || spelling(storage, value.operation, ">") || spelling(storage, value.operation, ">="))) {
                    cursor.capture = Capture::Right;
                    return action(cursor,3, ExpressionAction::Comparison);
                }
                finished.condition = retained_write_condition(right_condition);
            }
        }
        ExprKind::Select(value) {
            if (phase == 0) { return control(cursor,value.condition); }
            if (phase == 1 && (current == 0 || truth != Truth::False)) { return visit(cursor,2, value.yes, access, WritePath::TrueMoves); }
            if (phase < 3 && (current == 0 || truth != Truth::True)) { return visit(cursor,3, value.no, access, WritePath::FalseMoves); }
        }
        ExprKind::Construct(value) {
            if (argument < value.arguments.count) {
                ExpressionStep result = visit(cursor,1, ExprRef(member(storage, value.arguments, argument)), Access::Value, WritePath::Direct);
                cursor.argument=argument+1u64;
                return result;
            }
        }
        ExprKind::Invoke(unused) { if (phase == 0) { return action(cursor,1, ExpressionAction::Call); } }
        ExprKind::Call(unused) { if (phase == 0) { return action(cursor,1, ExpressionAction::Call); } }
        ExprKind::Specialize(unused) { if (phase == 0) { return action(cursor,1, ExpressionAction::Call); } }
        ExprKind::Cooperate(unused) { if (phase == 0) { return action(cursor,1, ExpressionAction::Call); } }
        ExprKind::Number(unused) {}
        ExprKind::StaticU32(unused) {}
        ExprKind::FunctionRef(unused) {}
    }
    return finished;
}
void impl_parallel_effect_binding(inout LoopStorage rows,SignatureNode domain,bootstrap.ast_storage::Text name) on cpu {
    let dataset = node<ParallelNode>(domain.storage, domain.offset).dataset;
    push_effect_binding(rows,parallel_scope_binding(name,dataset));
}
StatementStep impl_statement_step(StorageView storage,Slice body,inout StatementCursor cursor,
    u32 current,EvaluatedCondition previous,u32 present,inout LoopStorage locals,usize outer) on cpu {
    if (cursor.feedback == StatementFeedback::Branch) {
        impl_release_write_condition(cursor.condition);
        cursor.condition = previous;
    } else if (cursor.feedback == StatementFeedback::Range) {
        if (previous.no != address()) { impl_restrict_write_position(cursor.range,previous); }
    } else if (cursor.feedback == StatementFeedback::Routed) {
        impl_release_write_condition(cursor.range);
        cursor.range = EvaluatedCondition(address(),address());
    }
    let step = next_statement_write(storage,body,cursor,current,present,locals,outer);
    cursor.feedback = step.action == StatementAction::Expression ? StatementFeedback::Branch :
        step.action == StatementAction::Range ? StatementFeedback::Range :
        step.action == StatementAction::Block && step.path != WritePath::Direct && step.path != WritePath::Loop ?
            StatementFeedback::Routed : StatementFeedback::Discard;
    return step;
}
StatementStep next_statement_write(StorageView storage,Slice body,inout StatementCursor cursor,
    u32 current,u32 present,inout LoopStorage locals,usize outer) on cpu {
    let condition = cursor.condition.no == address() ? address() :
        unsafe_address(address_bits(address_of(cursor.condition)));
    let truth = write_truth(condition);
    let empty = bootstrap.ast_storage::Text(0, Span(0u64, 0u64));
    let none = ExprRef(0u64);
    let untyped = Optional<TypeRef>(0, TypeRef(0u64));
    let no_body = Slice(0u64, 0u64);
    while (cursor.index < body.count) {
        StatementStep step = StatementStep(StatementAction::Finish, WritePath::Direct, Access::Value,
            none, no_body, empty, current,ordered_write_comparison(0,0));
        StmtNode statement = node<StmtNode>(storage, member(storage, body, cursor.index));
        u32 phase = cursor.phase;
        cursor.phase += 1;
        match (statement.kind) {
            StmtKind::Declare(value) {
                push_effect_binding(locals, StatementBinding(EffectLocalKind::Typed, value.name, empty,
                    Optional<TypeRef>(1, value.ty), none, no_body));
            }
            StmtKind::Let(value) {
                step.value = value.value;
                if (phase == 0) { step.action = StatementAction::Expression; return step; }
                let after = cursor.index+1u64;
                push_effect_binding(locals, StatementBinding(EffectLocalKind::Initialized, value.name, empty,
                    value.annotation, value.value, Slice(body.offset + after*size_of<u64>(), body.count-after)));
            }
            StmtKind::Assign(value) {
                step.value = value.target;
                if (phase == 0 && current != 0) {
                    let root = write_root(storage, value.target);
                    if (root.kind == PlaceRootKind::Named) {
                        let table = EffectBindingTable(storage,locals.data,locals.count);
                        let index = effect_binding(table,NameBytes(root.name.data,root.name.count));
                        if (index!=table.count && effect_named_element(effect_binding_source(table,index)).present != 0) {
                            step.action = StatementAction::MemoryQuery;
                            cursor.phase = 2;
                            return step;
                        }
                    }
                }
                if (phase < 3) {
                    cursor.phase = 3;
                    step.action = phase == 2 && present != 0 ? StatementAction::Memory : StatementAction::Position;
                    return step;
                }
                if (phase == 3) { step.action = StatementAction::Expression; step.access = Access::Write; return step; }
                if (phase == 4) { step.action = StatementAction::Expression; step.value = value.value; return step; }
            }
            StmtKind::Expr(value) { if (phase == 0) { step.action = StatementAction::Expression; step.value = value; return step; } }
            StmtKind::Return(value) { if (phase == 0 && value.present != 0) { step.action = StatementAction::Expression; step.value = value.value; return step; } }
            StmtKind::Seek(value) { if (phase == 0) { step.action = StatementAction::Expression; step.value = value.value; return step; } }
            StmtKind::If(value) {
                if (phase == 0) { step.action = StatementAction::Expression; step.value = value.condition; return step; }
                if (phase == 1 && truth != Truth::False) {
                    step.action = StatementAction::Block; step.body = value.yes;
                    step.path = truth == Truth::True ? WritePath::Direct : truth == Truth::Absent ? WritePath::Unknown : WritePath::WhenTrue;
                    return step;
                }
                if (phase < 3 && truth != Truth::True) {
                    cursor.phase = 3; step.action = StatementAction::Block; step.body = value.no;
                    step.path = truth == Truth::False ? WritePath::Direct : truth == Truth::Absent ? WritePath::Unknown : WritePath::WhenFalse;
                    return step;
                }
            }
            StmtKind::Match(value) {
                if (phase == 0) { step.action = StatementAction::Expression; step.value = value.value; return step; }
                if (phase == 4) {
                    ArmNode finished = node<ArmNode>(storage, member(storage, value.arms, cursor.arm));
                    if (finished.binding.present != 0) { locals.count -= 1u64; }
                    cursor.arm += 1u64;
                }
                if (cursor.arm < value.arms.count) {
                    ArmNode arm = node<ArmNode>(storage, member(storage, value.arms, cursor.arm));
                    if (arm.binding.present != 0) {
                        push_effect_binding(locals, StatementBinding(EffectLocalKind::Payload, arm.binding.value, arm.variant,
                            untyped, value.value, no_body));
                    }
                    cursor.phase = 4; step.action = StatementAction::Block; step.body = arm.body;
                    step.path = WritePath::Unknown;
                    return step;
                }
            }
            StmtKind::While(value) {
                step.value = value.condition; step.body = value.body;
                if (phase == 0) { step.action = StatementAction::Expression; step.path = WritePath::Loop; return step; }
                if (phase == 1) { step.action = StatementAction::Block; step.path = WritePath::Loop; return step; }
                if (phase == 2 && current != 0) { step.action = StatementAction::WhileBounds; return step; }
                if (phase < 4) { cursor.phase = 4; step.action = StatementAction::Drain; return step; }
            }
            StmtKind::For(value) {
                step.value = value.start; step.body = value.body; step.name = value.name;
                if (phase == 0) { step.action = StatementAction::Expression; return step; }
                if (phase == 1 && value.end.present != 0) {
                    step.action = StatementAction::Expression; step.value = value.end.value; return step;
                }
                if (phase == 2 && current != 0 && value.end.present != 0
                    && !impl_numeric_loop_control(storage, value.body, 1)) {
                    step.action=StatementAction::Range;
                    step.comparison=ordered_write_comparison(0,0);
                    return step;
                }
                if (phase <= 3 && current != 0 && value.end.present != 0) {
                    cursor.phase = 4;
                    step.action=StatementAction::Range;
                    step.comparison=ordered_write_comparison(1,1);
                    step.value = value.end.value;
                    return step;
                }
                if (phase <= 4) {
                    let kind = value.end.present != 0 ? EffectLocalKind::Range : EffectLocalKind::Element;
                    push_effect_binding(locals, StatementBinding(kind, value.name, empty, untyped, value.start, no_body));
                    cursor.phase = 5;
                    step.action = StatementAction::Block;
                    step.path = value.end.present != 0 ? WritePath::Range : WritePath::Elements;
                    return step;
                }
                if (phase == 5) { locals.count -= 1u64; }
            }
            StmtKind::Parallel(value) {
                ParallelNode domain = node<ParallelNode>(storage, value.domain.offset);
                if (phase == 0 && domain.count.present != 0) {
                    step.action = StatementAction::Expression; step.value = domain.count.value; return step;
                }
                if (phase <= 1 && domain.selection.present != 0) {
                    cursor.phase = 2; step.action = StatementAction::Expression; step.value = domain.selection.value; return step;
                }
                if (phase <= 2) {
                    push_effect_binding(locals, parallel_scope_binding(value.name, domain.dataset));
                    cursor.phase = 4; step.action = StatementAction::Block;
                    step.body = value.body; step.path = WritePath::Unknown;
                    return step;
                }
                if (phase == 4) { locals.count -= 1u64; }
            }
            StmtKind::Break() {}
            StmtKind::Continue() {}
            StmtKind::Phase() {}
        }
        cursor.index += 1u64;
        cursor.arm = 0u64;
        cursor.phase = 0;
    }
    locals.count = outer;
    return StatementStep(StatementAction::Finish, WritePath::Direct, Access::Value,
        none, no_body, empty, current,ordered_write_comparison(0,0));
}
ElementWriteCoverage impl_begin_element_write(u32 unique, u32 exact, u32 whole, u32 singleton,
    address index, address when, address context, cfn<void,address,ElementWriteTerm,address> select) on cpu
    requires nonzero(select) {
    let scoped = unique != 0 && exact != 0;
    if (scoped) {
        select(context, ElementWriteTerm::Parents, address());
        select(context, index != address() ? ElementWriteTerm::Index : ElementWriteTerm::Unknown, index);
    } else if (when != address()) {
        select(context, ElementWriteTerm::Unknown, address());
    }
    if (when != address()) { select(context, ElementWriteTerm::When, when); }

    if (!scoped) { return ElementWriteCoverage::Partial; }
    if (whole != 0) { return ElementWriteCoverage::Whole; }
    return singleton != 0 ? ElementWriteCoverage::Singleton : ElementWriteCoverage::Partial;
}
u32 impl_finish_element_write(ElementWriteCoverage coverage, address one, address when, address context,
    cfn<void,address,ElementCoverageTerm,address> include, cfn<u32,address> complete) on cpu
    requires nonzero(include) requires nonzero(complete) {
    if (coverage == ElementWriteCoverage::Singleton) { include(context, ElementCoverageTerm::Length, one); }
    if (when != address()) { include(context, ElementCoverageTerm::When, when); }
    return complete(context) == 0 ? 1 : 0;
}
DatasetWriteCursor next_dataset_write_resource(DatasetWriteCursor previous, usize resources) on cpu {
    DatasetWriteCursor cursor = previous;
    cursor.resource += 1u64;
    cursor.need = cursor.resource < resources ? DatasetWriteNeed::Resource : DatasetWriteNeed::Commit;
    return cursor;
}
DatasetWriteCursor impl_application_dataset_write_step(DatasetWriteCursor previous,
        DatasetWriteFacts facts) on cpu {
    DatasetWriteCursor cursor = previous;
    if (cursor.need == DatasetWriteNeed::Start || cursor.need == DatasetWriteNeed::Commit) {
        if (cursor.need == DatasetWriteNeed::Commit) { cursor.binding += 1u64; }
        cursor.need = cursor.binding < facts.bindings ? DatasetWriteNeed::Binding : DatasetWriteNeed::Complete;
        return cursor;
    }
    if (cursor.need == DatasetWriteNeed::Binding) {
        cursor.resource = 0u64;
        cursor.need = facts.resources != 0u64 ? DatasetWriteNeed::Resource : DatasetWriteNeed::Commit;
        return cursor;
    }
    if (cursor.need == DatasetWriteNeed::Resource) {
        if (facts.scopes == 0u64) { return next_dataset_write_resource(cursor, facts.resources); }
        cursor.scope = 0u64;
        cursor.need = DatasetWriteNeed::Scope;
        return cursor;
    }
    if (cursor.need == DatasetWriteNeed::Scope) {
        cursor.precise = u32(facts.scopes == 1u64 && facts.exact != 0);
        cursor.action = cursor.precise == 0 ? DatasetModelAction::Merge :
            facts.projected == 0u64 ? DatasetModelAction::Replace : DatasetModelAction::Project;
        cursor.parent = 0u64;
    } else if (cursor.need == DatasetWriteNeed::Descend) {
        if (facts.present == 0) {
            cursor.need = DatasetWriteNeed::Discard;
            return cursor;
        }
        if (facts.minimum != 1 || facts.maximum != 1) { cursor.action = DatasetModelAction::Merge; }
        cursor.parent += 1u64;
    } else if (cursor.need == DatasetWriteNeed::Publish || cursor.need == DatasetWriteNeed::Discard) {
        cursor.scope += 1u64;
        if (cursor.scope >= facts.scopes) { return next_dataset_write_resource(cursor, facts.resources); }
        cursor.need = DatasetWriteNeed::Scope;
        return cursor;
    }
    cursor.need = cursor.parent < facts.parents ? DatasetWriteNeed::Descend : DatasetWriteNeed::Publish;
    return cursor;
}
Optional<NameBytes> impl_dataset_write_index(SignatureNode expression,u32 dataset,NameBytes selected) on cpu {
    if (dataset!=0) {
        let index = effect_expression(expression);
        if (index.kind == EffectExprKind::Name) {
            let name = source_text(expression.storage,index.text);
            if (selected.bytes==address() || compare_name(name,selected)==0) {
                return Optional<NameBytes>(1,name);
            }
        }
    }
    return Optional<NameBytes>(0,NameBytes(address(),0u64));
}
void impl_route_move(inout EvaluatedCondition when,address next) on cpu {
    address pending = next;
    while (pending != address()) {
        let route = unsafe_position<WriteRoute>(pending);
        impl_restrict_write_path(route.path,when,route.predicate);
        pending = route.parent;
    }
}
RoutePosition impl_route_position(inout address next,address condition,
    bootstrap.ownership_projection::Source source) on cpu {
    while (next != address()) {
        let current = next;
        let route = unsafe_position<WriteRoute>(current);
        next = route.parent;
        if ((route.path == WritePath::WhenTrue || route.path == WritePath::WhenFalse) && condition != address()) {
            impl_restrict_write_path(route.path,unsafe_position<EvaluatedCondition>(condition),route.predicate);
        } else if (route.path == WritePath::Range && condition != address() && route.range != address()) {
            return RoutePosition(RouteAction::Range,current);
        } else if (route.path == WritePath::Elements) {
            let root = bootstrap.ownership_projection::place_root(source);
            if (root.kind == PlaceRootKind::Named &&
                compare_name(route.name,NameBytes(root.name.data,root.name.count)) == 0) {
                return RoutePosition(RouteAction::Element,current);
            }
        }
    }
    return RoutePosition(RouteAction::Done,address());
}
