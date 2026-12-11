module bootstrap.function_body_loops;
import bootstrap.ownership_payload;
import bootstrap.return_scope;

extern "C" u32 impl_loop_terminal_paths(address context,address bounded,usize edges,cfn<u32,address,usize,u32> project) on cpu
    requires nonzero(project) {
    u32 reachable=0;
    usize edge=0u64;
    while(edge<edges) {
        u32 equal=unsafe_position<u32>(unsafe_address(address_bits(bounded)+u64(edge)*4u64));
        reachable|=project(context,edge,equal);
        edge+=1u64;
    }
    return reachable;
}
extern "C" LoopElementExit impl_loop_elements(address context,usize repeated,usize broken,u32 complete,u32 direct,
    cfn<u32,address,LoopElementAction,usize> action) on cpu requires nonzero(action) {
    if(complete==0||broken!=0u64) {
        action(context,LoopElementAction::SeedPartial,0u64);
        if(repeated!=0u64){action(context,LoopElementAction::JoinRepeated,0u64);}
        if(broken!=0u64){action(context,LoopElementAction::JoinBroken,0u64);}
        action(context,LoopElementAction::FinishPartial,0u64);
    }
    if(complete==0){return LoopElementExit::Partial;}

    if(direct!=0) {
        usize edge=0u64;
        while(edge<repeated) {
            if(action(context,LoopElementAction::AddNatural,edge)==0){return LoopElementExit::Skip;}
            edge+=1u64;
        }
        if(repeated==0u64){return LoopElementExit::Natural;}
    }
    action(context,LoopElementAction::FinishNatural,usize(direct));
    return LoopElementExit::Natural;
}
extern "C" void impl_loop_natural_dataset(address context,usize edges,u32 written,u32 terminal,
    cfn<void,address,NaturalDatasetAction,usize> action) on cpu requires nonzero(action) {
    if(written!=0||terminal!=0) {
        usize edge=0u64;
        while(edge<edges) {
            if(terminal!=0){action(context,NaturalDatasetAction::Terminal,edge);}
            if(written!=0){action(context,NaturalDatasetAction::Repeated,edge);}
            edge+=1u64;
        }
        if(terminal!=0){action(context,NaturalDatasetAction::PublishTerminal,0u64);}
        if(written!=0&&edges!=0u64){action(context,NaturalDatasetAction::PublishRepeated,usize(terminal));}
    }
}
extern "C" void impl_loop_natural_scalar(address context,usize components,usize edges,
    cfn<u32,address,NaturalScalarAction,usize,usize> action) on cpu requires nonzero(action) {
    usize component=0u64;
    while(component<components) {
        if(action(context,NaturalScalarAction::HeaderIdentity,component,0u64)==0
            &&action(context,NaturalScalarAction::HeaderWrite,component,0u64)==0) {
            u32 repeated=0;
            usize edge=0u64;
            while(edge<edges) {
                repeated|=action(context,NaturalScalarAction::Repeated,component,edge);
                edge+=1u64;
            }
            if(repeated!=0){action(context,NaturalScalarAction::Publish,component,0u64);}
        }
        component+=1u64;
    }
}
extern "C" u32 impl_loop_exit_join(address context,LoopExitInput input,
    cfn<usize,address,LoopExitAction,usize,u32> action) on cpu requires nonzero(action) {
    LoopExitGuard source=LoopExitGuard::Body;
    if(input.initial==0&&input.natural!=0&&input.range!=0) {
        usize terminal=action(context,LoopExitAction::Terminal,0u64,0);
        if(input.broken==1u64&&terminal==usize(u32(LoopTerminal::Unreachable))) {
            source=LoopExitGuard::Terminal;
        }
    }
    if(input.view_scope!=0){action(context,LoopExitAction::History,0u64,0);}
    if(input.initial==0&&input.natural!=0){action(context,LoopExitAction::Reconcile,usize(u32(source)),0);}
    action(context,LoopExitAction::Close,0u64,0);

    usize exits=input.broken+usize(input.natural);
    if(exits>1u64) {
        usize guard=action(context,LoopExitAction::Guards,usize(u32(source)),input.natural);
        action(context,LoopExitAction::Initialize,0u64,0);
        action(context,LoopExitAction::Adopt,0u64,0);
        usize remaining=exits-1u64;
        // The last exit supplies the seed. Earlier edges use their own guards.
        guard-=1u64;
        while(remaining!=0u64) {
            guard-=1u64;
            action(context,LoopExitAction::Merge,guard,0);
            remaining-=1u64;
        }
    }else if(exits==1u64) {
        action(context,LoopExitAction::Adopt,0u64,1);
    }
    u32 reachable=u32(exits!=0u64);
    action(context,LoopExitAction::Publish,0u64,reachable);
    return reachable;
}
extern "C" void impl_loop_entry_dataset(address context,usize index,u32 independent,u32 zero_valid,
    cfn<void,address,LoopEntryAction,usize,u32> action) on cpu requires nonzero(action) {
    if(independent!=0){action(context,LoopEntryAction::Independent,index,0);}
    action(context,LoopEntryAction::Root,index,u32(zero_valid==0));
    action(context,LoopEntryAction::Elements,0u64,0);
}
extern "C" LoopBackedgeNeed impl_loop_backedge_next(address context,cfn<LoopBackedgeFacts,address> next) on cpu
    requires nonzero(next) {
    LoopBackedgeFacts binding=next(context);
    while(binding.kind!=LoopBackedgeKind::End) {
        if(binding.kind==LoopBackedgeKind::Aggregate) {
            if(binding.same==0){return LoopBackedgeNeed::AggregateOwnership;}
            if(binding.entry==LoopBackedgeOwnership::Owned){return LoopBackedgeNeed::Compare;}
        }else if(binding.kind==LoopBackedgeKind::Dataset) {
            if(binding.same==0){return LoopBackedgeNeed::DatasetOwnership;}
            if(binding.entry!=LoopBackedgeOwnership::Moved){return LoopBackedgeNeed::Compare;}
        }
        binding=next(context);
    }
    return LoopBackedgeNeed::Done;
}
extern "C" void impl_close_loop_sources(address context,usize inputs,usize edges,usize exits,
    cfn<void,address,LoopSourceAction,usize,usize> action) on cpu requires nonzero(action) {
    usize slot=0u64;
    if(inputs!=0u64) {
        while(slot<inputs){action(context,LoopSourceAction::Seed,slot,0u64);slot+=1u64;}
        usize edge=0u64;
        while(edge<edges) {
            slot=0u64;
            while(slot<inputs){action(context,LoopSourceAction::AddEdge,slot,edge);slot+=1u64;}
            edge+=1u64;
        }
        slot=0u64;
        while(slot<inputs){action(context,LoopSourceAction::Classify,slot,0u64);slot+=1u64;}
        action(context,LoopSourceAction::Seal,0u64,0u64);
        slot=0u64;
        while(slot<inputs){action(context,LoopSourceAction::Publish,slot,0u64);slot+=1u64;}
    }
    usize environment=0u64;
    while(environment<=exits) {
        slot=0u64;
        while(slot<inputs){action(context,LoopSourceAction::WriteValue,environment,slot);slot+=1u64;}
        action(context,LoopSourceAction::WriteResources,environment,0u64);
        environment+=1u64;
    }
}
extern "C" WhileStep impl_while_step(WhileCursor cursor,WhileFacts facts) on cpu {
 WhileCursor c=cursor;
 if(c.phase==0){c.phase=1;return WhileStep(c,WhileNeed::Enter,0,0);}
 if(c.phase==1){c.phase=2;return WhileStep(c,WhileNeed::Writes,0,0);}
 if(c.phase==2){c.phase=3;return WhileStep(c,WhileNeed::Condition,0,0);}
 if(c.phase==3){if(facts.present==0){return WhileStep(c,WhileNeed::Empty,0,0);}c.phase=4;return WhileStep(c,WhileNeed::Inspect,0,0);}
 if(c.phase==4){if(facts.truth==1){return WhileStep(c,WhileNeed::Impossible,0,0);}c.phase=5;return WhileStep(c,WhileNeed::Refine,0,0);}
 if(c.phase==5){if(facts.initial==0){c.phase=6;return WhileStep(c,WhileNeed::Bounds,0,0);}c.phase=10;return WhileStep(c,WhileNeed::SaveBody,0,0);}
 if(c.phase==6){c.phase=7;return WhileStep(c,WhileNeed::NextBound,0,0);}
 if(c.phase==7){if(facts.present!=0){c.phase=6;return WhileStep(c,WhileNeed::Bound,0,0);}c.phase=8;return WhileStep(c,WhileNeed::Retain,0,0);}
 if(c.phase==8){if(facts.possible==0){return WhileStep(c,WhileNeed::Impossible,0,0);}c.phase=10;return WhileStep(c,WhileNeed::SaveBody,0,0);}
 if(c.phase==10){c.phase=11;if(facts.truth!=2){return WhileStep(c,WhileNeed::Natural,0,0);}}
 if(c.phase==11){c.phase=12;return WhileStep(c,WhileNeed::RestoreBody,0,0);}
 if(c.phase==12){c.phase=13;return WhileStep(c,WhileNeed::EnterBody,facts.outer!=0&&facts.condition!=0 ? 1 : 0,0);}
 if(c.phase==13){c.phase=14;return WhileStep(c,WhileNeed::Body,0,0);}
 if(c.phase==14){c.phase=15;if(facts.continuing!=0){return WhileStep(c,WhileNeed::CheckBackedge,0,0);}}
 if(c.phase==15){c.phase=16;return WhileStep(c,WhileNeed::Split,0,0);}
 if(c.phase==16){c.phase=17;if(facts.initial!=0){return WhileStep(c,WhileNeed::Expand,0,0);}}
 if(c.phase==17){c.phase=18;return WhileStep(c,WhileNeed::Leave,0,0);}
 return WhileStep(c,WhileNeed::Emit,0,(facts.flow&2)|(facts.next!=0 ? 1 : 0));
}
extern "C" ForStep impl_for_step(ForCursor cursor,ForFacts facts) on cpu {
 ForCursor c=cursor;
 if(c.phase==0){if(facts.minimum>=facts.maximum||facts.same!=0){c.phase=1;return ForStep(c,ForNeed::EmptyBegin,0,0);}c.phase=4;return ForStep(c,ForNeed::Seeks,0,0);}
 if(c.phase==1){c.phase=2;return ForStep(c,ForNeed::EmptyNext,0,0);}
 if(c.phase==2){if(facts.present==0){return ForStep(c,ForNeed::EmptyDone,0,0);}c.phase=1;return ForStep(c,ForNeed::EmptyInitialize,0,0);}
 if(c.phase==4){c.initial=facts.initial!=0||(facts.seeks==0&&facts.minimum+1==facts.maximum) ? 1 : 0;c.phase=5;if(facts.seeks!=0){return ForStep(c,ForNeed::ClearInitialization,0,0);}}
 if(c.phase==5){c.phase=6;return ForStep(c,ForNeed::Enter,0,0);}
 if(c.phase==6){c.phase=7;return ForStep(c,ForNeed::Cursor,facts.begin_uniform!=0&&facts.limit_uniform!=0 ? 1 : 0,0);}
 if(c.phase==7){c.phase=8;return ForStep(c,ForNeed::Test,0,0);}
 if(c.phase==8){c.phase=9;return ForStep(c,ForNeed::BodyCursor,0,0);}
 if(c.phase==9){c.phase=10;if(facts.seeks==0){return ForStep(c,ForNeed::RefineStart,0,0);}}
 if(c.phase==10){
  if(facts.domain==1){c.phase=11;return ForStep(c,ForNeed::Application,0,0);}
  if(facts.domain==2){c.phase=16;return ForStep(c,ForNeed::DatasetBinding,0,0);}
  if(facts.domain==3){c.phase=13;return ForStep(c,ForNeed::TileBinding,0,0);}
  if(facts.domain==4){c.phase=13;return ForStep(c,ForNeed::ViewBinding,0,0);}
  c.phase=16;return ForStep(c,ForNeed::IndexBinding,0,0);
 }
 if(c.phase==11){c.phase=12;if(c.initial==0&&facts.seeks==0){return ForStep(c,ForNeed::ApplicationInput,0,0);}}
 if(c.phase==12){c.phase=16;return ForStep(c,ForNeed::ApplicationBinding,0,0);}
 if(c.phase==13){c.phase=14;return ForStep(c,ForNeed::NextComponent,0,0);}
 if(c.phase==14){if(facts.present!=0){c.phase=13;return ForStep(c,ForNeed::Component,0,0);}c.phase=16;return ForStep(c,facts.domain==4 ? ForNeed::FinishView : ForNeed::FinishOwned,0,0);}
 if(c.phase==16){c.phase=17;return ForStep(c,ForNeed::Install,0,0);}
 if(c.phase==17){c.phase=18;return ForStep(c,ForNeed::Writes,0,0);}
 if(c.phase==18){c.phase=19;return ForStep(c,ForNeed::Capture,0,0);}
 if(c.phase==19){c.phase=20;return ForStep(c,ForNeed::Natural,0,0);}
 if(c.phase==20){c.phase=21;if(c.initial==0){return ForStep(c,ForNeed::Retain,0,0);}}
 if(c.phase==21){c.phase=22;return ForStep(c,ForNeed::EnterBody,facts.outer!=0&&facts.begin_uniform!=0&&facts.limit_uniform!=0 ? 1 : 0,0);}
 if(c.phase==22){c.phase=23;return ForStep(c,ForNeed::Body,0,0);}
 if(c.phase==23){c.phase=24;if((facts.flow&1)!=0){return ForStep(c,ForNeed::Advance,0,0);}}
 if(c.phase==24){c.phase=25;if((facts.flow&1)!=0){return ForStep(c,ForNeed::CheckBackedge,0,0);}}
 if(c.phase==25){c.phase=26;return ForStep(c,ForNeed::EndBody,0,0);}
 if(c.phase==26){c.phase=27;if(c.initial==0&&facts.seeks==0&&(facts.domain==0||facts.domain==1)){return ForStep(c,ForNeed::IterationElements,0,0);}}
 if(c.phase==27){c.phase=28;return ForStep(c,ForNeed::ExitInitialization,0,0);}
 if(c.phase==28){c.phase=29;if((facts.flow&9)==0){return ForStep(c,ForNeed::TestEntry,0,0);}}
 if(c.phase==29){c.phase=30;if(facts.nonempty!=0&&(c.initial!=0||(facts.flow&9)==0)){return ForStep(c,ForNeed::DropNatural,0,0);}}
 if(c.phase==30){c.phase=31;if(c.initial!=0){return ForStep(c,ForNeed::Expand,0,0);}}
 if(c.phase==31){c.phase=32;return ForStep(c,ForNeed::Leave,0,0);}
 return ForStep(c,ForNeed::Emit,0,(facts.flow&2)|(facts.next!=0 ? 1 : 0));
}
extern "C" ForInputStep impl_for_input_step(ForInputCursor cursor,ForInputFacts facts) on cpu {
 ForInputCursor c=cursor;
 if(c.phase==0){if(facts.collision!=0){return ForInputStep(c,ForInputNeed::Collision);}if(facts.range!=0){c.phase=1;return ForInputStep(c,ForInputNeed::RangeBegin);}c.phase=5;return ForInputStep(c,ForInputNeed::ApplicationReference);}
 if(c.phase==1){if(facts.present==0){return ForInputStep(c,ForInputNeed::Complete);}c.phase=2;return ForInputStep(c,ForInputNeed::RangeEnd);}
 if(c.phase==2){if(facts.present==0){return ForInputStep(c,ForInputNeed::Complete);}c.phase=3;return ForInputStep(c,ForInputNeed::BeginType);}
 if(c.phase==3){c.phase=4;return ForInputStep(c,ForInputNeed::EndType);}
 if(c.phase==4){c.phase=21;return ForInputStep(c,ForInputNeed::Bounds);}
 if(c.phase==5){if(facts.present!=0){c.phase=8;}else{c.phase=6;return ForInputStep(c,ForInputNeed::SourceKind);}}
 if(c.phase==6){c.phase=8;return ForInputStep(c,facts.name!=0 ? ForInputNeed::NameBinding : ForInputNeed::DatasetReference);}
 if(c.phase==8){c.phase=9;return ForInputStep(c,ForInputNeed::Zero);}
 if(c.phase==9){c.phase=10;return ForInputStep(c,ForInputNeed::Classify);}
 if(c.phase==10){
  c.phase=4;
  if(facts.kind==1){return ForInputStep(c,ForInputNeed::Application);}
  if(facts.kind==2){return ForInputStep(c,facts.access==1||facts.access==3||facts.access==4 ? ForInputNeed::Dataset : ForInputNeed::InvalidAccess);}
  if(facts.kind==3){return ForInputStep(c,ForInputNeed::Tile);}
  c.phase=11;return ForInputStep(c,ForInputNeed::ViewExpression);
 }
 if(c.phase==11){if(facts.present==0){return ForInputStep(c,ForInputNeed::Complete);}if(facts.view==0){return ForInputStep(c,ForInputNeed::InvalidSource);}c.phase=4;return ForInputStep(c,ForInputNeed::View);}
 if(c.phase==21){if(facts.begin_min>=facts.limit_max){return ForInputStep(c,ForInputNeed::Complete);}c.nonempty=facts.begin_max<facts.limit_min ? 1 : 0;if(facts.kind==1){c.phase=22;return ForInputStep(c,ForInputNeed::Borrowed);}c.phase=23;return ForInputStep(c,ForInputNeed::Initial);}
 if(c.phase==22){c.phase=23;return ForInputStep(c,ForInputNeed::Initial);}
 if(c.phase==23){c.phase=24;return ForInputStep(c,ForInputNeed::Slot);}
 if(c.phase==24){c.phase=25;return ForInputStep(c,ForInputNeed::Initialization);}
 if(c.phase==25){if(facts.kind==1){c.phase=26;return ForInputStep(c,ForInputNeed::BindApplication);}c.phase=27;return ForInputStep(c,ForInputNeed::Loop);}
 if(c.phase==26){c.phase=27;return ForInputStep(c,ForInputNeed::Loop);}
 if(c.phase==27){c.phase=28;if(facts.continuing!=0){return ForInputStep(c,ForInputNeed::CompleteWrites);}}
 return ForInputStep(c,ForInputNeed::Complete);
}
extern "C" u32 impl_for_written(u32 unknown,u64 storage_count,u64 local_count,address context,cfn<u32,address,u32,u64> check) on cpu
 requires nonzero(check) {
 if(unknown!=0){return 1;}u64 index=0u64;
 while(index<storage_count){if(check(context,0,index)!=0){return 1;}index+=1u64;}
 index=0u64;
 while(index<local_count){if(check(context,1,index)!=0){return 1;}index+=1u64;}return 0;
}
extern "C" JumpStep impl_jump_step(LocalCursor cursor,JumpFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){if(facts.local==0){return JumpStep(c,JumpNeed::Outside);}c.phase=1;return JumpStep(c,JumpNeed::Release);}
 if(c.phase==1){if(facts.breaking!=0){return JumpStep(c,JumpNeed::Break);}c.phase=2;return JumpStep(c,JumpNeed::Iterator);}
 if(c.phase==2){c.phase=3;if(facts.iterator!=0){return JumpStep(c,JumpNeed::Advance);}}
 if(c.phase==3){c.phase=4;return JumpStep(c,JumpNeed::Backedge);}
 return JumpStep(c,JumpNeed::Continue);
}
extern "C" SeekStep impl_seek_step(LocalCursor cursor,SeekFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){c.phase=1;return SeekStep(c,SeekNeed::Iterator);}
 if(c.phase==1){if(facts.iterator==0){return SeekStep(c,SeekNeed::Missing);}if(!seek_same_name(facts.requested,facts.current)){return SeekStep(c,SeekNeed::WrongName);}c.phase=2;return SeekStep(c,SeekNeed::Position);}
 if(c.phase==2){if(facts.present==0){return SeekStep(c,SeekNeed::Complete);}c.phase=3;return SeekStep(c,SeekNeed::Type);}
 if(c.phase==3){c.phase=4;return SeekStep(c,SeekNeed::Release);}
 if(c.phase==4){c.phase=5;return SeekStep(c,SeekNeed::Compare);}
 if(c.phase==5){if(facts.outside!=0){return SeekStep(c,SeekNeed::Break);}c.phase=6;return SeekStep(c,SeekNeed::Store);}
 if(c.phase==6){c.phase=7;return SeekStep(c,SeekNeed::Backedge);}
 return SeekStep(c,SeekNeed::Continue);
}
enum LoopProgress:u32 { Unchanged=0; Added=1; Lost=2; };
LoopProgress compare_loop_fact(u32 entry, u32 current) on cpu {
    if (entry == current) { return LoopProgress::Unchanged; }
    return entry == 0 ? LoopProgress::Added : LoopProgress::Lost;
}
LoopProgress initial_loop_resources(LoopResource entry, LoopResource current, address context,
    cfn<LoopPayload,address,address,usize> payload) on cpu
    requires nonzero(payload) {
    LoopProgress progress = compare_loop_fact(entry.owned, current.owned);
    if (progress == LoopProgress::Lost) { return progress; }

    usize count = entry.count > current.count ? entry.count : current.count;
    usize index = 0u64;
    while (index < count) {
        LoopPayload before = LoopPayload(0, LoopResource(unsafe_address(0u64), 0u64, 0, 0));
        LoopPayload after = before;
        if (index < entry.count) { before = payload(context, entry.children, index); }
        if (index < current.count) { after = payload(context, current.children, index); }
        index += 1u64;
        LoopProgress payload_progress = compare_loop_fact(entry.variant & before.present, current.variant & after.present);
        if (payload_progress == LoopProgress::Lost) { return payload_progress; }
        if (payload_progress == LoopProgress::Added) { progress = payload_progress; }
        LoopProgress child = initial_loop_resources(before.resource, after.resource, context, payload);
        if (child == LoopProgress::Lost) { return child; }
        if (child == LoopProgress::Added) { progress = child; }
    }
    return progress;
}
extern "C" InitialLoopStart impl_initial_loop_start(address nodes, Slice body, u32 resources, u32 repeated) on cpu {
    bool affected = resources != 0 && loop_exit(nodes, body, false);
    return InitialLoopStart(u32(affected), u32(repeated != 0 || !affected));
}
extern "C" InitialLoopChoice impl_initial_loop_writes(InitialLoopStart start, u32 repeated, usize count,
    address context, cfn<u32,address,usize,u32> classify) on cpu requires nonzero(classify) {
    bool affected = start.affected != 0;
    usize index = 0u64;
    while (index < count) {
        u32 write = classify(context, index, u32(!affected));
        if (write == u32(InitialWrite::Unavailable)) { return InitialLoopChoice::Expand; }
        if (write == u32(InitialWrite::IncompleteShape)) {
            if (repeated == 0) { return InitialLoopChoice::Expand; }
            affected = true;
        }
        index += 1u64;
    }
    return affected ? InitialLoopChoice::Progress : InitialLoopChoice::Ordinary;
}
extern "C" u32 impl_initial_loop_progress(address context,
    cfn<LoopProgressBinding,address> next,
    cfn<LoopFactPair,address,usize> boolean_at,
    cfn<LoopPayload,address,address,usize> payload) on cpu
    requires nonzero(next) requires nonzero(boolean_at) requires nonzero(payload) {
    u32 added = 0;
    LoopProgressBinding binding = next(context);
    while (binding.present != 0) {
        usize component = 0u64;
        while (component < binding.components) {
            LoopFactPair value = boolean_at(context, component);
            component += 1u64;
            LoopProgress boolean = compare_loop_fact(value.entry, value.current);
            if (boolean == LoopProgress::Lost) { return 0; }
            if (boolean == LoopProgress::Added) { added = 1; }
        }
        LoopProgress resources = initial_loop_resources(binding.entry, binding.current, context, payload);
        if (resources == LoopProgress::Lost) { return 0; }
        if (resources == LoopProgress::Added) { added = 1; }
        binding = next(context);
    }
    return added;
}
