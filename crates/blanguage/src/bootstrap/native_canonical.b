module bootstrap.native_canonical;
extern "C" Cursor start() on cpu {return Cursor(0,0u64,0u64);}
extern "C" Step<CanonicalNeed> canonical_step(Cursor state) on cpu {
 Cursor c=state;c.phase+=1;
 if(state.phase==0){return Step<CanonicalNeed>(c,CanonicalNeed::Seed);}
 if(state.phase==1){return Step<CanonicalNeed>(c,CanonicalNeed::Parameters);}
 if(state.phase==2){return Step<CanonicalNeed>(c,CanonicalNeed::Elements);}
 if(state.phase==3){return Step<CanonicalNeed>(c,CanonicalNeed::Sources);}
 if(state.phase==4){return Step<CanonicalNeed>(c,CanonicalNeed::BindSources);}
 if(state.phase==5){return Step<CanonicalNeed>(c,CanonicalNeed::Capture);}
 if(state.phase==6){return Step<CanonicalNeed>(c,CanonicalNeed::Memory);}
 if(state.phase==7){return Step<CanonicalNeed>(c,CanonicalNeed::Models);}
 if(state.phase==8){return Step<CanonicalNeed>(c,CanonicalNeed::Names);}
 if(state.phase==9){return Step<CanonicalNeed>(c,CanonicalNeed::Initialization);}
 if(state.phase==10){return Step<CanonicalNeed>(c,CanonicalNeed::PublishNames);}
 if(state.phase==11){return Step<CanonicalNeed>(c,CanonicalNeed::PrefixBindings);}
 if(state.phase==12){return Step<CanonicalNeed>(c,CanonicalNeed::Translate);}
 return Step<CanonicalNeed>(c,CanonicalNeed::Complete);
}
extern "C" Step<OutputNeed> output_step(Cursor state,OutputMode mode,OutputFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){if(c.index<facts.count){c.phase=1;return Step<OutputNeed>(c,OutputNeed::Inspect);}return Step<OutputNeed>(c,OutputNeed::Complete);}
 if(c.phase==1){
  c.phase=3;
  if(mode==OutputMode::Models){if(facts.present!=0){return Step<OutputNeed>(c,OutputNeed::Model);}return Step<OutputNeed>(c,OutputNeed::Empty);}
  if(facts.present!=0){
   if(mode==OutputMode::Sources){return Step<OutputNeed>(c,OutputNeed::Sources);}
   if(mode==OutputMode::Capture){return Step<OutputNeed>(c,OutputNeed::Capture);}
   if(mode==OutputMode::Translate){c.phase=2;return Step<OutputNeed>(c,OutputNeed::Translate);}
  }
  return Step<OutputNeed>(c,OutputNeed::Continue);
 }
 if(c.phase==2){c.phase=3;return Step<OutputNeed>(c,OutputNeed::Prefix);}
 c.index+=1u64;c.phase=0;return Step<OutputNeed>(c,OutputNeed::Continue);
}
extern "C" Step<SourceNeed> source_step(Cursor state,SourceFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;return Step<SourceNeed>(c,SourceNeed::Next);}
 if(c.phase==1){if(facts.present==0){return Step<SourceNeed>(c,SourceNeed::Complete);}c.phase=2;return Step<SourceNeed>(c,SourceNeed::Bound);}
 if(c.phase==2){c.phase=3;if(facts.access!=SourceAccess::Value&&facts.dataset==0&&facts.tile==0){return Step<SourceNeed>(c,SourceNeed::Storage);}return Step<SourceNeed>(c,SourceNeed::Continue);}
 if(c.phase==3){c.part=0u64;c.phase=4;if(facts.access==SourceAccess::Read||facts.access==SourceAccess::InOut){return Step<SourceNeed>(c,SourceNeed::InspectContent);}c.phase=6;return Step<SourceNeed>(c,SourceNeed::Continue);}
 if(c.phase==4){if(c.part<facts.content){c.phase=5;return Step<SourceNeed>(c,SourceNeed::Content);}c.phase=6;return Step<SourceNeed>(c,SourceNeed::Continue);}
 if(c.phase==5){c.part+=1u64;c.phase=4;return Step<SourceNeed>(c,SourceNeed::Continue);}
 if(c.phase==6){c.phase=7;c.part=0u64;return Step<SourceNeed>(c,SourceNeed::InspectResources);}
 if(c.phase==7){
  u64 count=0u64;
  if(facts.resource==ResourceKind::Owned){count=facts.resources;}
  if(facts.resource==ResourceKind::Application){count=1u64;}
  if(c.part<count){c.phase=8;return Step<SourceNeed>(c,SourceNeed::Resource);}
  c.index+=1u64;c.phase=0;return Step<SourceNeed>(c,SourceNeed::Continue);
 }
 c.part+=1u64;c.phase=7;return Step<SourceNeed>(c,SourceNeed::Continue);
}
extern "C" Step<MemoryNeed> memory_step(Cursor state,MemoryFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;return Step<MemoryNeed>(c,MemoryNeed::Next);}
 if(c.phase==1){if(facts.present==0){return Step<MemoryNeed>(c,MemoryNeed::Complete);}c.phase=2;c.part=0u64;return Step<MemoryNeed>(c,MemoryNeed::Continue);}
 if(c.phase==2){
  u64 count=0u64;if(facts.kind==MemoryKind::Snapshot){count=facts.width;}if(facts.kind==MemoryKind::Dataset){count=1u64;}
  if(c.part<count){c.phase=3;return Step<MemoryNeed>(c,MemoryNeed::Bind);}
  c.index+=1u64;c.phase=0;return Step<MemoryNeed>(c,MemoryNeed::Continue);
 }
 c.part+=1u64;c.phase=2;return Step<MemoryNeed>(c,MemoryNeed::Continue);
}
extern "C" usize bind_return_model(address context, usize base, ReturnModelHost host) on cpu
    requires nonzero(host.capture) requires nonzero(host.rebind)
    requires nonzero(host.register_binding) requires nonzero(host.identity) requires nonzero(host.resources) {
    usize width = host.capture(context);
    host.rebind(context, base, width);
    usize component = 0u64;
    while (component < width) {
        usize target = base + component;
        if (host.register_binding(context, component, target) != 0) { host.identity(context, target); }
        component += 1u64;
    }
    host.resources(context);
    return base + width;
}

extern "C" void bind_return_resource(address context, usize depth, usize model, u32 borrowed,
        ReturnResourceHost host) on cpu
    requires nonzero(host.borrowed) requires nonzero(host.owned) requires nonzero(host.element)
    requires nonzero(host.nested) requires nonzero(host.root)
    requires nonzero(host.returned) requires nonzero(host.written) {
    if (borrowed != 0) { host.borrowed(context); }
    else { host.owned(context); }
    usize field = 0u64;
    while (field < depth) {
        host.element(context, field, depth - 1u64 - field);
        field += 1u64;
    }
    if (depth == 0u64) { host.root(context); }
    else { host.nested(context); }
    if (model == 0u64) { host.returned(context); }
    else { host.written(context, model - 1u64); }
}

extern "C" Step<InitialNeed> initial_step(Cursor state,InitialFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;return Step<InitialNeed>(c,InitialNeed::Next);}
 if(c.phase==1){if(facts.present==0){return Step<InitialNeed>(c,InitialNeed::Complete);}if(facts.position==0||facts.pending!=0){return Step<InitialNeed>(c,InitialNeed::Incomplete);}c.phase=2;return Step<InitialNeed>(c,InitialNeed::Keep);}
 c.phase=1;return Step<InitialNeed>(c,InitialNeed::Next);
}
extern "C" Step<BoundNeed> bound_step(Cursor state,BoundFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;return Step<BoundNeed>(c,BoundNeed::Next);}
 if(c.phase==1){if(facts.present==0){return Step<BoundNeed>(c,BoundNeed::Complete);}if(facts.local!=0){c.phase=0;return Step<BoundNeed>(c,BoundNeed::Continue);}c.phase=2;return Step<BoundNeed>(c,BoundNeed::When);}
 if(c.phase==2){c.phase=3;return Step<BoundNeed>(c,BoundNeed::Bind);}
 if(c.phase==3){c.phase=0;return Step<BoundNeed>(c,BoundNeed::Yield);}
 return Step<BoundNeed>(c,BoundNeed::Complete);
}
extern "C" Step<PrefixParameterNeed> prefix_parameter_step(Cursor state,PrefixParameterFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;return Step<PrefixParameterNeed>(c,PrefixParameterNeed::Next);}
 if(c.phase==1){if(facts.present==0){return Step<PrefixParameterNeed>(c,PrefixParameterNeed::Complete);}c.phase=3;if(facts.origin!=0){c.phase=2;return Step<PrefixParameterNeed>(c,PrefixParameterNeed::Bound);}return Step<PrefixParameterNeed>(c,PrefixParameterNeed::Continue);}
 if(c.phase==2){c.phase=3;if(facts.dataset!=0){return Step<PrefixParameterNeed>(c,PrefixParameterNeed::Bind);}return Step<PrefixParameterNeed>(c,PrefixParameterNeed::Continue);}
 if(facts.reference!=0){c.part+=2u64;}else{c.part+=facts.width;}c.index+=1u64;c.phase=0;return Step<PrefixParameterNeed>(c,PrefixParameterNeed::Continue);
}
extern "C" Step<PrefixNeed> prefix_step(Cursor state,PrefixFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){if(facts.kind==Kind::Data){c.phase=1;return Step<PrefixNeed>(c,PrefixNeed::Facts);}if(facts.kind==Kind::Owned){c.phase=2;return Step<PrefixNeed>(c,PrefixNeed::Continue);}return Step<PrefixNeed>(c,PrefixNeed::Complete);}
 if(c.phase==1){c.phase=9;return Step<PrefixNeed>(c,PrefixNeed::Elements);}
 if(c.phase==2){if(c.index<facts.payloads){c.phase=3;return Step<PrefixNeed>(c,PrefixNeed::Inspect);}return Step<PrefixNeed>(c,PrefixNeed::Complete);}
 if(c.phase==3){c.phase=4;if(facts.present!=0){return Step<PrefixNeed>(c,PrefixNeed::Payload);}return Step<PrefixNeed>(c,PrefixNeed::Continue);}
 if(c.phase==4){c.index+=1u64;c.phase=2;return Step<PrefixNeed>(c,PrefixNeed::Continue);}
 return Step<PrefixNeed>(c,PrefixNeed::Complete);
}
extern "C" void seed(address context,u32 task_source,u32 returned_view,SeedHost host) on cpu
 requires nonzero(host.count) requires nonzero(host.input) requires nonzero(host.prepare_returns)
 requires nonzero(host.next_return) requires nonzero(host.next_completion)
 requires nonzero(host.input_binding) requires nonzero(host.return_binding) requires nonzero(host.completion_binding) {
 u64 count=host.count(context);u64 index=0u64;
 while(index<count){host.input_binding(context,host.input(context,index),index);index+=1u64;}
 if(task_source!=0&&returned_view!=0){
  host.prepare_returns(context);Index item=host.next_return(context);
  while(item.present!=0){host.return_binding(context,item.value);item=host.next_return(context);}
 }
 Completion completion=host.next_completion(context);
 while(completion.present!=0){
  u64 input=0u64;while(host.input(context,input)!=completion.address){input+=1u64;}
  u64 component=0u64;
  while(component<completion.components+completion.tasks){host.completion_binding(context,completion.address,component,input);component+=1u64;}
  completion=host.next_completion(context);
 }
}
extern "C" void apply_known(address context,BindingHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.apply) {
 Known item=host.next(context);while(item.present!=0){if(item.known!=0){host.apply(context);}item=host.next(context);}
}

extern "C" Step<SourceModelNeed> element_sources_step(Cursor state,SourceModelFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;if(facts.view!=0){return Step<SourceModelNeed>(c,SourceModelNeed::View);}return Step<SourceModelNeed>(c,SourceModelNeed::Continue);}
 if(c.phase==1){
  if(facts.kind==Kind::Data){c.phase=2;return Step<SourceModelNeed>(c,SourceModelNeed::InspectElement);}
  if(facts.kind==Kind::Owned){c.phase=3;return Step<SourceModelNeed>(c,SourceModelNeed::Continue);}
  return Step<SourceModelNeed>(c,SourceModelNeed::Complete);
 }
 if(c.phase==2){c.phase=9;if(facts.present!=0){return Step<SourceModelNeed>(c,SourceModelNeed::Element);}return Step<SourceModelNeed>(c,SourceModelNeed::Complete);}
 if(c.phase==3){if(c.index<facts.payloads){c.phase=4;return Step<SourceModelNeed>(c,SourceModelNeed::InspectPayload);}return Step<SourceModelNeed>(c,SourceModelNeed::Complete);}
 if(c.phase==4){c.phase=5;if(facts.present!=0){return Step<SourceModelNeed>(c,SourceModelNeed::Payload);}return Step<SourceModelNeed>(c,SourceModelNeed::Continue);}
 if(c.phase==5){c.index+=1u64;c.phase=3;return Step<SourceModelNeed>(c,SourceModelNeed::Continue);}
 return Step<SourceModelNeed>(c,SourceModelNeed::Complete);
}
