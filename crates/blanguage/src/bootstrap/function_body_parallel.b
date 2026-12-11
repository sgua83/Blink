module bootstrap.function_body_parallel;

bool local_spelling<const N:u32>(address bytes,u64 length,read array<u8,N> expected) on cpu {
 if(length!=u64(N)){return false;}for(i in 0..N){if(unsafe_position<u8>(unsafe_address(address_bits(bytes)+u64(i)))!=expected[i]){return false;}}return true;
}
T binding_node<T>(address nodes,u64 offset) on cpu {return unsafe_position<T>(binding_at(nodes,offset));}
extern "C" StageRootRequest impl_route_stage_root(SignatureNode source, address context, cfn<u32,address,StageRootQuery,Text> query)
    on cpu requires nonzero(query) {
    let empty = Text(0, bootstrap.ast_storage::Span(0u64,0u64));
    ExprNode expression = binding_node<ExprNode>(source.storage.nodes,source.offset);
    match (expression.kind) {
        ExprKind::Name(name) {
            if (query(context,StageRootQuery::Binding,name) != 0) { return StageRootRequest(StageRootNeed::Bound,name,0); }
            if (query(context,StageRootQuery::Scope,name) != 0) { return StageRootRequest(StageRootNeed::ScopeValue,name,0); }
            let need = query(context,StageRootQuery::Constant,name) != 0 ? StageRootNeed::Constant : StageRootNeed::Unknown;
            return StageRootRequest(need,name,0);
        }
        ExprKind::Number(number) { return StageRootRequest(StageRootNeed::Number,number,0); }
        ExprKind::StaticU32(bits) { return StageRootRequest(StageRootNeed::StaticU32,empty,bits); }
        ExprKind::Bool(unused) {} ExprKind::Member(unused) {} ExprKind::Index(unused) {}
        ExprKind::Call(unused) {} ExprKind::Invoke(unused) {} ExprKind::Construct(unused) {}
        ExprKind::Specialize(unused) {} ExprKind::FunctionRef(unused) {} ExprKind::Cooperate(unused) {}
        ExprKind::Target(unused) {} ExprKind::Unary(unused) {} ExprKind::Binary(unused) {} ExprKind::Select(unused) {}
    }
    return StageRootRequest(StageRootNeed::Expression,empty,0);
}
StageSyntax empty_stage_syntax() on cpu {
    return StageSyntax(StageForm::Invalid,Text(0,bootstrap.ast_storage::Span(0u64,0u64)),0u64,
        Optional<u64>(0,0u64),Slice(0u64,0u64),Slice(0u64,0u64));
}
StageSyntax inspect_stage(SignatureNode source) on cpu {
    StageSyntax syntax = empty_stage_syntax();
    StmtNode statement = binding_node<StmtNode>(source.storage.nodes,source.offset);
    match (statement.kind) {
        StmtKind::Let(value) {
            syntax.form = StageForm::Let;
            syntax.name = value.name;
            syntax.expression = value.value.offset;
            syntax.extra = Optional<u64>(value.annotation.present,value.annotation.value.offset);
        }
        StmtKind::If(value) {
            syntax.form = StageForm::If;
            syntax.expression = value.condition.offset;
            syntax.body = value.yes;
            syntax.alternate = value.no;
        }
        StmtKind::For(value) {
            syntax.form = StageForm::For;
            syntax.name = value.name;
            syntax.expression = value.start.offset;
            syntax.extra = Optional<u64>(value.end.present,value.end.value.offset);
            syntax.body = value.body;
        }
        StmtKind::Return(value) { if (value.present == 0) { syntax.form = StageForm::Return; } }
        StmtKind::Phase() { syntax.form = StageForm::Boundary; }
        StmtKind::Parallel(value) {
            syntax.form = StageForm::Parallel;
            syntax.name = value.name;
            syntax.expression = value.domain.offset;
            syntax.body = value.body;
        }
        StmtKind::Expr(value) { syntax.form = StageForm::Expression; syntax.expression = value.offset; }
        StmtKind::Declare(unused) {} StmtKind::Assign(unused) {} StmtKind::While(unused) {}
        StmtKind::Break() {} StmtKind::Continue() {} StmtKind::Match(unused) {} StmtKind::Seek(unused) {}
    }
    return syntax;
}
extern "C" StageDispatch impl_advance_stage_sequence(inout u32 started, u32 returned, address context,
    cfn<StageSequenceSource,address> next_fn, cfn<void,address> begin, cfn<void,address> outputs)
    on cpu requires nonzero(next_fn) requires nonzero(begin) requires nonzero(outputs) {
    if (returned != 0) { return StageDispatch(0,empty_stage_syntax()); }
    if (started != 0) { outputs(context); }
    let next = next_fn(context);
    if (next.present == 0) { return StageDispatch(0,empty_stage_syntax()); }
    begin(context);
    started = 1;
    return StageDispatch(1,inspect_stage(next.source));
}
extern "C" StageControlRequest impl_advance_stage_control(inout StageControlCursor cursor, StageSyntax syntax,
    inout StageControlFacts facts, address context, cfn<u32,address,StageControlAction,u32,u64,inout<StageControlFacts>> apply)
    on cpu requires nonzero(apply) {
    let empty = Slice(0u64,0u64);
    let expression = syntax.expression;
    if (syntax.form == StageForm::Let) {
        if (cursor.phase == StageControlPhase::Start) {
            if (apply(context,StageControlAction::HasName,0,expression,facts) != 0) {
                return StageControlRequest(StageControlNeed::BadLetName,expression,empty);
            }
            if (syntax.extra.present != 0) {
                cursor.phase = StageControlPhase::Annotation;
                return StageControlRequest(StageControlNeed::Annotation,syntax.extra.value,empty);
            }
        }
        if (cursor.phase != StageControlPhase::LetValue) {
            cursor.phase = StageControlPhase::LetValue;
            return StageControlRequest(StageControlNeed::LetValue,expression,empty);
        }
        apply(context,StageControlAction::Bind,0,expression,facts);
    } else if (syntax.form == StageForm::If) {
        if (cursor.phase == StageControlPhase::Start) {
            cursor.phase = StageControlPhase::Condition;
            return StageControlRequest(StageControlNeed::Condition,expression,empty);
        }
        if (cursor.phase == StageControlPhase::Condition) {
            if (facts.literal == 0) { return StageControlRequest(StageControlNeed::BadCondition,expression,empty); }
            if (facts.same_type == 0) { return StageControlRequest(StageControlNeed::BadBoolean,expression,empty); }
            apply(context,StageControlAction::ConditionValue,0,expression,facts);
            cursor.phase = StageControlPhase::IfBody;
            return StageControlRequest(StageControlNeed::IfBody,expression,facts.bits == 0 ? syntax.alternate : syntax.body);
        }
        apply(context,StageControlAction::IfOrigin,0,expression,facts);
    } else if (syntax.form == StageForm::For) {
        if (syntax.extra.present == 0) { return StageControlRequest(StageControlNeed::Invalid,expression,empty); }
        if (cursor.phase == StageControlPhase::Start) {
            if (apply(context,StageControlAction::HasName,0,expression,facts) != 0) {
                return StageControlRequest(StageControlNeed::BadCounterName,expression,empty);
            }
            cursor.phase = StageControlPhase::First;
            return StageControlRequest(StageControlNeed::First,expression,empty);
        }
        if (cursor.phase == StageControlPhase::First) {
            if (facts.literal == 0 || facts.same_type == 0) { return StageControlRequest(StageControlNeed::BadBound,expression,empty); }
            apply(context,StageControlAction::FirstValue,0,expression,facts);
            cursor.index = facts.bits;
            cursor.phase = StageControlPhase::Last;
            return StageControlRequest(StageControlNeed::Last,syntax.extra.value,empty);
        }
        if (cursor.phase == StageControlPhase::Last) {
            if (facts.literal == 0 || facts.same_type == 0) { return StageControlRequest(StageControlNeed::BadBound,syntax.extra.value,empty); }
            apply(context,StageControlAction::LastValue,0,syntax.extra.value,facts);
            cursor.last = facts.bits;
            apply(context,StageControlAction::BeginFor,0,expression,facts);
        } else {
            apply(context,StageControlAction::IterationOrigin,cursor.index,expression,facts);
            if (facts.returned == 0) { cursor.index += 1; }
        }
        if (facts.returned == 0 && cursor.index < cursor.last) {
            cursor.phase = StageControlPhase::Iteration;
            return StageControlRequest(StageControlNeed::Iteration,expression,syntax.body);
        }
        apply(context,StageControlAction::ForOrigin,0,expression,facts);
    } else if (syntax.form == StageForm::Return) {
        return StageControlRequest(StageControlNeed::Return,expression,empty);
    } else if (syntax.form == StageForm::Boundary) {
        apply(context,StageControlAction::Boundary,0,expression,facts);
    } else {
        return StageControlRequest(StageControlNeed::Invalid,expression,empty);
    }
    return StageControlRequest(facts.returned == 0 ? StageControlNeed::Complete : StageControlNeed::Return, expression,empty);
}
extern "C" void impl_materialize_stage_roots(inout RootEnvironmentFacts facts, address context, cfn<void,address,RootEnvironmentNeed,u64,inout<RootEnvironmentFacts>> apply) on cpu requires nonzero(apply) {
    u64 root = 0u64;
    while (root < facts.roots) {
        apply(context,RootEnvironmentNeed::Entry,root,facts);
        if (facts.kind == 0) { apply(context,RootEnvironmentNeed::Texture,root,facts); }
        else if (facts.kind == 1) { apply(context,RootEnvironmentNeed::Acceleration,root,facts); }
        else if (facts.kind == 2) { apply(context,RootEnvironmentNeed::Data,root,facts); }
        else if (facts.kind == 4) { apply(context,RootEnvironmentNeed::Literal,root,facts); }
        else {
            apply(context,RootEnvironmentNeed::BeginUniform,root,facts);
            u64 part = 0u64;
            while (part < facts.components) {
                apply(context,RootEnvironmentNeed::UniformComponent,part,facts);
                part += 1u64;
            }
            apply(context,RootEnvironmentNeed::BindUniform,root,facts);
        }
        root += 1u64;
    }
}
extern "C" ParallelPrepareStep impl_advance_parallel_prepare(u32 resumed, SignatureNode source, inout ParallelPrepareFacts facts, address context, cfn<u32,address,ParallelPrepareStep,inout<ParallelPrepareFacts>> apply) on cpu requires nonzero(apply) {
    let empty = Text(0,bootstrap.ast_storage::Span(0u64,0u64));
    if (resumed == 0) {
        ParallelNode syntax = binding_node<ParallelNode>(source.storage.nodes,source.offset);
        let spelling = syntax.dataset;
        if (apply(context,ParallelPrepareStep(ParallelPrepareNeed::Root,spelling,0u64),facts) == 0) {
            return ParallelPrepareStep(ParallelPrepareNeed::Failed,spelling,0u64);
        }
        if (facts.present == 0) { return ParallelPrepareStep(ParallelPrepareNeed::BadRoot,spelling,0u64); }
        if (syntax.count.present != 0) {
            if (apply(context,ParallelPrepareStep(ParallelPrepareNeed::Prefix,spelling,syntax.count.value.offset),facts) == 0) {
                return ParallelPrepareStep(ParallelPrepareNeed::Failed,spelling,0u64);
            }
        }
        if (syntax.selection.present != 0) {
            let expression = syntax.selection.value.offset;
            if (apply(context,ParallelPrepareStep(ParallelPrepareNeed::Selection,spelling,expression),facts) == 0) {
                return ParallelPrepareStep(ParallelPrepareNeed::Failed,spelling,expression);
            }
            if (facts.access != 1 && facts.access != 3) {
                if (facts.access != 2) { return ParallelPrepareStep(ParallelPrepareNeed::BadSelection,spelling,expression); }
                apply(context,ParallelPrepareStep(ParallelPrepareNeed::Initialized,spelling,expression),facts);
                if (facts.initialized == 0) { return ParallelPrepareStep(ParallelPrepareNeed::BadSelection,spelling,expression); }
            }
            apply(context,ParallelPrepareStep(ParallelPrepareNeed::Counts,spelling,expression),facts);
            if (facts.known_domain != 0 && facts.known_selection != 0 && facts.selection_count < facts.domain_count) {
                return ParallelPrepareStep(ParallelPrepareNeed::BadCapacity,spelling,expression);
            }
        }
        return ParallelPrepareStep(ParallelPrepareNeed::Builder,spelling,0u64);
    }
    if (facts.cpu != 0) { apply(context,ParallelPrepareStep(ParallelPrepareNeed::Frame,empty,0u64),facts); }
    apply(context,ParallelPrepareStep(ParallelPrepareNeed::Context,empty,0u64),facts);
    apply(context,ParallelPrepareStep(ParallelPrepareNeed::Roots,empty,0u64),facts);
    apply(context,ParallelPrepareStep(ParallelPrepareNeed::Index,empty,0u64),facts);
    apply(context,ParallelPrepareStep(ParallelPrepareNeed::Refine,empty,0u64),facts);
    apply(context,ParallelPrepareStep(ParallelPrepareNeed::Name,empty,0u64),facts);
    if (facts.present != 0) { return ParallelPrepareStep(ParallelPrepareNeed::BadName,empty,0u64); }
    apply(context,ParallelPrepareStep(ParallelPrepareNeed::Initialize,empty,0u64),facts);
    return ParallelPrepareStep(ParallelPrepareNeed::Complete,empty,0u64);
}
extern "C" void impl_initialize_parallel_environment(inout ParallelInitializeFacts facts, address context, cfn<void,address,ParallelInitializeNeed,u64,u32,inout<ParallelInitializeFacts>> apply) on cpu requires nonzero(apply) {
    let flags = (facts.domain_access == 2 || facts.domain_access == 3 ? 1 : 0) + (facts.domain_access != 4 ? 2 : 0);
    apply(context,ParallelInitializeNeed::Element,0u64,flags,facts);
    u64 view = 0u64;
    while (view < facts.views) {
        apply(context,ParallelInitializeNeed::View,0u64,0,facts);
        u64 part = 0u64;
        while (part < facts.components) {
            apply(context,ParallelInitializeNeed::Component,part,0,facts);
            if (facts.access == 1 || facts.access == 3 || facts.access == 4) {
                apply(context,ParallelInitializeNeed::Mark,part,0,facts);
            } else {
                apply(context,ParallelInitializeNeed::Initialized,part,0,facts);
                if (facts.present != 0) { apply(context,ParallelInitializeNeed::Mark,part,0,facts); }
            }
            part += 1u64;
        }
        view += 1u64;
    }
    apply(context,ParallelInitializeNeed::BindElement,0u64,0,facts);
    apply(context,ParallelInitializeNeed::Reset,0u64,0,facts);
    view = 0u64;
    while (view < facts.views) {
        apply(context,ParallelInitializeNeed::AliasView,0u64,0,facts);
        if (facts.binding != facts.domain && (facts.access == 2 || facts.access == 3)) {
            apply(context,ParallelInitializeNeed::SameLength,0u64,0,facts);
            if (facts.present != 0) { apply(context,ParallelInitializeNeed::Alias,0u64,3,facts); }
        }
        view += 1u64;
    }
}
extern "C" void impl_produce_parallel_output(inout ParallelOutputFacts facts, address context, cfn<void,address,ParallelOutputNeed,u64,inout<ParallelOutputFacts>> apply) on cpu requires nonzero(apply) {
    if (facts.access == 4) {
        apply(context,ParallelOutputNeed::Old,0u64,facts);
        if (facts.present == 0) { return; }
        apply(context,ParallelOutputNeed::Atomic,0u64,facts);
        u64 component = 0u64;
        while (component < facts.components) {
            apply(context,ParallelOutputNeed::Component,component,facts);
            u64 region = 0u64;
            while (region < facts.regions) {
                apply(context,ParallelOutputNeed::Region,component,facts);
                let end = u64(facts.offset) + u64(facts.bytes);
                if (u64(facts.offset) < u64(facts.end) && u64(facts.start) < end) {
                    let action = facts.start == facts.offset && u64(facts.end) == end && facts.stored != 0 ?
                        ParallelOutputNeed::Join : ParallelOutputNeed::Forget;
                    apply(context,action,component,facts);
                }
                region += 1u64;
            }
            apply(context,ParallelOutputNeed::Assign,component,facts);
            component += 1u64;
        }
        return;
    }
    if (facts.prefix != 0 || facts.selection != 0) { return; }
    apply(context,ParallelOutputNeed::Appends,0u64,facts);
    u64 item = 0u64;
    while (item < facts.items) {
        apply(context,ParallelOutputNeed::Append,item,facts);
        if (facts.append_output == facts.binding || facts.append_count == facts.binding) { return; }
        item += 1u64;
    }
    apply(context,ParallelOutputNeed::Elements,0u64,facts);
    item = 0u64;
    while (item < facts.items) {
        apply(context,ParallelOutputNeed::Element,item,facts);
        if (facts.present != 0 && facts.source_binding == facts.binding && facts.source_index == facts.expected_index) {
            apply(context,ParallelOutputNeed::Type,item,facts);
            if (facts.same_type != 0) {
                apply(context,ParallelOutputNeed::Proof,item,facts);
                return;
            }
        }
        item += 1u64;
    }
}
extern "C" void impl_publish_parallel_effects(inout ParallelEffectsFacts facts, address context, cfn<void,address,ParallelEffectsNeed,u64,inout<ParallelEffectsFacts>> apply) on cpu requires nonzero(apply) {
    u64 binding = 0u64;
    while (binding < facts.writes) {
        apply(context,ParallelEffectsNeed::Binding,binding,facts);
        apply(context,ParallelEffectsNeed::Output,binding,facts);
        u64 region = 0u64;
        while (region < facts.regions) {
            apply(context,ParallelEffectsNeed::Written,region,facts);
            region += 1u64;
        }
        if (facts.output != 0) { apply(context,ParallelEffectsNeed::Elements,binding,facts); }
        binding += 1u64;
    }
    u64 guarantee = 0u64;
    while (guarantee < facts.guarantees) {
        apply(context,ParallelEffectsNeed::Grant,guarantee,facts);
        guarantee += 1u64;
    }
}
u32 domain_output_word(DomainOutput output, usize part) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(output.fields) + part * size_of<u32>()));
}
extern "C" u32 impl_stage_initialized(u32 known, u32 count, usize binding, u32 word,
        DomainOutputs outputs, address context, cfn<u32,address,usize,usize> length) on cpu
        requires nonzero(outputs.read) requires nonzero(length) {
    if (known != 0 && count == 0) { return 1; }
    usize index = 0u64;
    while (index < outputs.count) {
        let item = outputs.read(outputs.context, index);
        if (item.binding == binding) {
            usize part = 0u64;
            while (part < item.count) {
                if (domain_output_word(item, part) == word) {
                    if (item.has_domain != 0) {
                        if (length(context, item.domain, binding) != 0) { return 1; }
                    } else {
                        if (known != 0 && count == 1) { return 1; }
                    }
                    break;
                }
                part += 1u64;
            }
        }
        index += 1u64;
    }
    return 0;
}
extern "C" void impl_initialize_application_outputs(DomainOutputs outputs, address context,
        cfn<ApplicationInitializationTarget,address,usize> resolve_target,
        cfn<u32,address,usize,usize> length,
        cfn<void,address,address,u32,u32> insert) on cpu
        requires nonzero(outputs.read) requires nonzero(resolve_target)
        requires nonzero(length) requires nonzero(insert) {
    usize index = 0u64;
    while (index < outputs.count) {
        let item = outputs.read(outputs.context, index);
        index += 1u64;
        let resolved = resolve_target(context, item.binding);
        if (resolved.scope == address()) { continue; }
        if (item.has_domain != 0 && length(context, item.domain, item.binding) == 0) { continue; }
        let single = item.has_domain == 0 ? 1u : 0u;
        usize part = 0u64;
        while (part < item.count) {
            insert(context, resolved.scope, resolved.offset + domain_output_word(item, part), single);
            part += 1u64;
        }
    }
}
extern "C" void impl_promote_stage_roots(inout PromoteStageFacts facts, address context, cfn<void,address,PromoteStageNeed,u64,inout<PromoteStageFacts>> apply) on cpu requires nonzero(apply) {
    u64 root = 0u64;
    while (root < facts.roots) {
        apply(context,PromoteStageNeed::Root,root,facts);
        if (facts.access == 2) {
            u64 part = 0u64;
            while (part < facts.components) {
                apply(context,PromoteStageNeed::Component,part,facts);
                if (facts.initialized == 0) { break; }
                part += 1u64;
            }
            if (part == facts.components) { apply(context,PromoteStageNeed::Promote,root,facts); }
        }
        root += 1u64;
    }
}
extern "C" void impl_publish_parallel_initialization(inout StageWriteInitFacts facts, address context, cfn<void,address,StageWriteInitNeed,u64,inout<StageWriteInitFacts>> apply) on cpu requires nonzero(apply) {
    if (facts.prefix != 0 || facts.selection != 0) { return; }
    u64 binding = 0u64;
    while (binding < facts.writes) {
        apply(context,StageWriteInitNeed::Binding,binding,facts);
        if (facts.access == 2) {
            bool append_bound = false;
            u64 append = 0u64;
            while (append < facts.appends) {
                apply(context,StageWriteInitNeed::Append,append,facts);
                if (facts.append_output == facts.binding || facts.append_count == facts.binding) {
                    append_bound = true;
                    break;
                }
                append += 1u64;
            }
            if (!append_bound) {
                u64 part = 0u64;
                while (part < facts.components) {
                    apply(context,StageWriteInitNeed::Component,part,facts);
                    if (facts.local != 0) {
                        apply(context,StageWriteInitNeed::Known,part,facts);
                        if (facts.known == 0) { apply(context,StageWriteInitNeed::Word,part,facts); }
                    }
                    part += 1u64;
                }
                if (facts.selected != 0) { apply(context,StageWriteInitNeed::Emit,binding,facts); }
            }
        }
        binding += 1u64;
    }
}
extern "C" void impl_publish_collective_initialization(inout CollectiveInitFacts facts, address context, cfn<void,address,CollectiveInitStep,u64,inout<CollectiveInitFacts>> apply) on cpu requires nonzero(apply) {
    u64 stage = 0u64;
    while (stage < facts.stages) {
        apply(context,CollectiveInitStep(CollectiveInitNeed::Stage,0,0u64,0u64,0),stage,facts);
        bool count_output = facts.kind == 6 || facts.kind == 7 || facts.kind == 8;
        bool domain_output = facts.kind == 3 || facts.kind == 4 || facts.kind == 5;
        if (facts.kind == 1 || facts.kind == 2 || count_output || (domain_output && facts.prefix == 0)) {
            apply(context,CollectiveInitStep(CollectiveInitNeed::Descriptor,0,0u64,0u64,0),stage,facts);
            if (count_output) {
                apply(context,CollectiveInitStep(CollectiveInitNeed::Word,0,0u64,0u64,facts.count_word),stage,facts);
                apply(context,CollectiveInitStep(CollectiveInitNeed::Emit,0,facts.count,0u64,0),stage,facts);
            } else {
                u64 part = 0u64;
                while (part < facts.components) {
                    apply(context,CollectiveInitStep(CollectiveInitNeed::Component,0,0u64,0u64,0),part,facts);
                    apply(context,CollectiveInitStep(CollectiveInitNeed::Word,0,0u64,0u64,facts.target_word+facts.offset),part,facts);
                    part += 1u64;
                }
                apply(context,CollectiveInitStep(CollectiveInitNeed::Emit,domain_output ? 1 : 0,facts.target,
                    domain_output ? facts.source : 0u64,0),stage,facts);
            }
        }
        stage += 1u64;
    }
}
ParallelAccessResult earliest_append_read(address context,cfn<u32,address,usize> has_reads,
 ParallelAccessResult earliest,usize binding) on cpu requires nonzero(has_reads) {
 if((earliest.issue==ParallelAccessIssue::Clear||binding<earliest.binding)&&has_reads(context,binding)!=0){
  return ParallelAccessResult(ParallelAccessIssue::AppendRead,binding);
 }
 return earliest;
}
extern "C" ParallelAccessResult impl_parallel_access(address context,
 cfn<ParallelAccessAppend,address> next_append,
 cfn<u32,address,usize> has_reads,
 cfn<ParallelAccessBinding,address> next_binding,
 cfn<ParallelAccessRange,address> next_region_read,
 cfn<ParallelAccessRange,address> next_region_write) on cpu
 requires nonzero(next_append) requires nonzero(has_reads) requires nonzero(next_binding)
 requires nonzero(next_region_read) requires nonzero(next_region_write) {
 ParallelAccessResult append_read=ParallelAccessResult(ParallelAccessIssue::Clear,0u64);
 ParallelAccessAppend append=next_append(context);
 while(append.present!=0){
  append_read=earliest_append_read(context,has_reads,append_read,append.output);
  append_read=earliest_append_read(context,has_reads,append_read,append.counter);
  append=next_append(context);
 }
 ParallelAccessBinding binding=next_binding(context);
 while(binding.present!=0){
  // Only a real binding with reads was selected for the append conflict.
  if(append_read.issue==ParallelAccessIssue::AppendRead&&binding.binding==append_read.binding){return append_read;}
  ParallelAccessRange input=next_region_read(context);
  ParallelAccessRange output=next_region_write(context);
  while(input.present!=0&&output.present!=0){
   if(input.cross==0||input.start>=input.end){
    input=next_region_read(context);
   }else if(output.start>=output.end||output.end<=input.start){
    output=next_region_write(context);
   }else if(output.start<input.end){
    return ParallelAccessResult(ParallelAccessIssue::CrossWrite,binding.binding);
   }else{
    input=next_region_read(context);
   }
  }
  binding=next_binding(context);
 }
 return ParallelAccessResult(ParallelAccessIssue::Clear,0u64);
}
extern "C" ParallelBuildNeed impl_advance_parallel_build(inout u32 phase, inout ParallelBuildFacts facts, address context, cfn<u32,address,ParallelBuildNeed,u32,inout<ParallelBuildFacts>> apply) on cpu requires nonzero(apply) {
    if (phase == 0) {
        if (facts.prefix != 0) { apply(context,ParallelBuildNeed::Prefix,0,facts); }
        apply(context,ParallelBuildNeed::SetPrefix,0,facts);
        phase = 1;
        return ParallelBuildNeed::TileInputs;
    }
    if (phase == 1) {
        phase = 2;
        return ParallelBuildNeed::Body;
    }
    if (apply(context,ParallelBuildNeed::Access,0,facts) == 0) { return ParallelBuildNeed::Failed; }
    if (apply(context,ParallelBuildNeed::Appends,0,facts) == 0) { return ParallelBuildNeed::Failed; }
    apply(context,ParallelBuildNeed::Initialize,0,facts);
    if (apply(context,ParallelBuildNeed::Tiles,0,facts) == 0) { return ParallelBuildNeed::Failed; }
    if (facts.selection != 0) {
        if (facts.tiles != 0) { return ParallelBuildNeed::BadSparseTile; }
        apply(context,ParallelBuildNeed::Selection,0,facts);
    }
    apply(context,ParallelBuildNeed::Frame,0,facts);
    if (facts.frame != 0) { apply(context,ParallelBuildNeed::FrameUse,0,facts); }
    if (facts.used != 0) {
        let offset = facts.has_native != 0 ? facts.native_frame : (facts.uniform_bytes + 7) & 4294967288;
        apply(context,ParallelBuildNeed::BindFrame,offset,facts);
    } else if (facts.scope == 0) { apply(context,ParallelBuildNeed::Scope,0,facts); }
    return ParallelBuildNeed::Seal;
}
extern "C" void impl_publish_parallel_stage(read ParallelBuildFacts facts, address context, cfn<void,address,ParallelBuildNeed> apply) on cpu requires nonzero(apply) {
    if (facts.used != 0 || facts.scope != 0) { apply(context,ParallelBuildNeed::BindScope); }
    if (facts.used != 0) { apply(context,ParallelBuildNeed::CommitFrame); }
    apply(context,ParallelBuildNeed::Facts);
    apply(context,ParallelBuildNeed::Publish);
}
extern "C" u32 impl_produce_parallel_relations(u64 count, address context, cfn<u32,address> apply) on cpu requires nonzero(apply) {
    u64 index = 0u64;
    while (index < count) {
        if (apply(context) == 0) { return 0; }
        index += 1u64;
    }
    return 1;
}
extern "C" StageExpressionNeed impl_advance_stage_expression(inout StageExpressionState state, SignatureNode source,
    address context, cfn<u32,address,StageExpressionAction,StageExpressionSyntax,CollectiveOperator> apply)
    on cpu requires nonzero(apply) {
    let empty = Slice(0u64,0u64);
    StageExpressionSyntax syntax = StageExpressionSyntax(Text(0,bootstrap.ast_storage::Span(0u64,0u64)),empty,Optional<Slice>(0,empty));
    if (state.phase == StageExpressionPhase::Custom) {
        apply(context,StageExpressionAction::ResetBoundary,syntax,CollectiveOperator::Sum);
        return StageExpressionNeed::Complete;
    }
    if (state.phase == StageExpressionPhase::Prepared) {
        state.phase = StageExpressionPhase::Executed;
        return StageExpressionNeed::CallExecute;
    }
    if (state.phase == StageExpressionPhase::Executed) {
        apply(context,StageExpressionAction::ResetFirst,syntax,CollectiveOperator::Sum);
        return StageExpressionNeed::Complete;
    }

    ExprNode expression = binding_node<ExprNode>(source.storage.nodes,source.offset);
    match (expression.kind) {
        ExprKind::Call(value) { syntax.name = value.name; syntax.arguments = value.arguments; }
        ExprKind::Specialize(value) {
            syntax.name = value.name; syntax.arguments = value.arguments; syntax.types = Optional<Slice>(1,value.types);
        }
        ExprKind::Number(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::StaticU32(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::Bool(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::Name(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::Member(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::Index(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::Invoke(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::Construct(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::FunctionRef(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::Cooperate(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::Target(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::Unary(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::Binary(unused) { return StageExpressionNeed::Invalid; }
        ExprKind::Select(unused) { return StageExpressionNeed::Invalid; }
    }

    u32 resolution = apply(context,StageExpressionAction::Resolve,syntax,CollectiveOperator::Sum);
    if ((resolution & 1) != 0 && syntax.types.present == 0) {
        address bytes = binding_at(syntax.name.kind == 0 ? source.storage.source : source.storage.text,syntax.name.range.start);
        u64 length = syntax.name.range.end - syntax.name.range.start;
        StageExpressionAction action = StageExpressionAction::Resolve;
        CollectiveOperator operation = CollectiveOperator::Sum;
        if (local_spelling(bytes,length,"clear_prefix")) { action = StageExpressionAction::Clear; }
        else if (local_spelling(bytes,length,"stable_sort_by_key")) { action = StageExpressionAction::Sort; }
        else if (local_spelling(bytes,length,"compact")) { action = StageExpressionAction::Compact; }
        if (action != StageExpressionAction::Resolve) {
            apply(context,StageExpressionAction::BeginSegment,syntax,operation);
        } else {
            CollectiveBuiltin builtin = source_collective(bytes,usize(length));
            operation = builtin.operation;
            if (builtin.form == CollectiveForm::Reduce) { action = StageExpressionAction::Reduce; }
            else if (builtin.form == CollectiveForm::SegmentedReduce) { action = StageExpressionAction::SegmentedReduce; }
            else if (builtin.form == CollectiveForm::Scan) { action = StageExpressionAction::Scan; }
            else if (builtin.form == CollectiveForm::SegmentedScan) { action = StageExpressionAction::SegmentedScan; }
        }
        if (action != StageExpressionAction::Resolve) {
            if (apply(context,action,syntax,operation) == 0) { return StageExpressionNeed::Failed; }
            apply(context,StageExpressionAction::ResetBoundary,syntax,operation);
            return StageExpressionNeed::Complete;
        }

        u32 custom = source_custom_reduce(bytes,usize(length));
        if (custom != 0) {
            state.phase = StageExpressionPhase::Custom;
            state.custom_map = length >= 4u64 && local_spelling(binding_at(bytes,length-4u64),4u64,"_map") ? 1 : 0;
            apply(context,StageExpressionAction::BeginSegment,syntax,operation);
            if (custom == 1) { return StageExpressionNeed::CustomReduce; }
            if (custom == 2) { return StageExpressionNeed::CustomScan; }
            if (custom == 3) { return StageExpressionNeed::CustomSegmentedScan; }
            return StageExpressionNeed::CustomSegmentedReduce;
        }
    }
    if ((resolution & 2) == 0) { return StageExpressionNeed::Unknown; }
    state.phase = StageExpressionPhase::Prepared;
    return StageExpressionNeed::CallPrepare;
}
