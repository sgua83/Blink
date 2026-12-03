module bootstrap.native_canonical;

extern "C" void canonical_body(address context,CanonicalBodyHost host) on cpu
    requires nonzero(host.elements) requires nonzero(host.sources) requires nonzero(host.bind_sources)
    requires nonzero(host.capture) requires nonzero(host.memory) requires nonzero(host.models)
    requires nonzero(host.names) requires nonzero(host.initialization) requires nonzero(host.publish_names) {
    host.elements(context);
    host.sources(context);
    host.bind_sources(context);
    host.capture(context);
    host.memory(context);
    host.models(context);
    host.names(context);
    host.initialization(context);
    host.publish_names(context);
}

extern "C" void visit_canonical_outputs(address context,usize count,OutputMode mode,CanonicalOutputsHost host) on cpu
    requires nonzero(host.present) requires nonzero(host.sources) requires nonzero(host.capture)
    requires nonzero(host.model) requires nonzero(host.empty) requires nonzero(host.translate) requires nonzero(host.prefix) {
    usize index=0u64;
    while(index<count){
        let present=host.present(context,index,mode)!=0;
        if(mode==OutputMode::Models){
            if(present){host.model(context,index);}
            else{host.empty(context);}
        }else if(present){
            if(mode==OutputMode::Sources){host.sources(context,index);}
            if(mode==OutputMode::Capture){host.capture(context,index);}
            if(mode==OutputMode::Translate){
                host.translate(context,index);
                host.prefix(context,index);
            }
        }
        index+=1u64;
    }
}

extern "C" void bind_canonical_source(address context,usize index,BoundSourceFacts facts,BoundSourceHost host) on cpu
    requires nonzero(host.storage) requires nonzero(host.content_width) requires nonzero(host.content)
    requires nonzero(host.resources) requires nonzero(host.resource) {
    if(facts.access!=SourceAccess::Value && facts.dataset==0 && facts.tile==0){host.storage(context,index);}
    if(facts.access==SourceAccess::Read || facts.access==SourceAccess::InOut){
        let width=host.content_width(context);
        usize part=0u64;
        while(part<width){host.content(context,index,part);part+=1u64;}
    }
    let resources=host.resources(context);
    let width=resources.kind==ResourceKind::Application ? 1u64 : resources.kind==ResourceKind::Owned ? resources.count : 0u64;
    usize part=0u64;
    while(part<width){host.resource(context,index,part);part+=1u64;}
}

extern "C" void bind_canonical_memory(address context,usize count,cfn<MemoryInfo,address,usize> inspect,
    cfn<void,address,usize,usize> bind) on cpu requires nonzero(inspect) requires nonzero(bind) {
    usize index=0u64;
    while(index<count){
        let facts=inspect(context,index);
        let width=facts.kind==MemoryKind::Snapshot ? facts.width : facts.kind==MemoryKind::Dataset ? 1u64 : 0u64;
        usize part=0u64;
        while(part<width){bind(context,index,part);part+=1u64;}
        index+=1u64;
    }
}

extern "C" u32 collect_canonical_initializations(address context,usize count,
    cfn<InitialPositionFacts,address,usize> inspect,cfn<void,address,usize> keep) on cpu
    requires nonzero(inspect) requires nonzero(keep) {
    usize index=0u64;
    while(index<count){
        let facts=inspect(context,index);
        if(facts.position==0 || facts.pending!=0){return 0;}
        keep(context,index);
        index+=1u64;
    }
    return 1;
}

extern "C" void bind_canonical_initializations(address context,usize count,
    cfn<u32,address,usize> local,cfn<void,address,usize> bind) on cpu requires nonzero(local) requires nonzero(bind) {
    usize index=0u64;
    while(index<count){
        if(local(context,index)==0){bind(context,index);}
        index+=1u64;
    }
}

extern "C" usize bind_canonical_prefix(address context,usize slot,PrefixParameterLayout layout,
    cfn<void,address,usize,usize> bind) on cpu requires nonzero(bind) {
    if(layout.dataset!=0){bind(context,slot,layout.source);}
    return slot+(layout.reference!=0 ? 2u64 : layout.width);
}

extern "C" void visit_canonical_model(address model,address context,ModelWalkMode mode,CanonicalModelHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.payload) requires nonzero(host.element)
    requires nonzero(host.sources) requires nonzero(host.prefixes) requires nonzero(host.elements) {
    let facts=host.inspect(model);
    if(mode==ModelWalkMode::Collect && (facts.kind==CanonicalModelKind::Value || facts.kind==CanonicalModelKind::Owned)){
        host.sources(context,model);
    }
    if(facts.kind==CanonicalModelKind::Data){
        if(mode==ModelWalkMode::Prefix){
            host.prefixes(context,model);
            host.elements(context,model);
        }else{
            let element=host.element(model);
            if(element!=address()){visit_canonical_model(element,context,mode,host);}
        }
    }
    if(facts.kind==CanonicalModelKind::Owned){
        usize index=0u64;
        while(index<facts.payloads){
            let child=host.payload(model,index,mode);
            if(child!=address()){visit_canonical_model(child,context,mode,host);}
            index+=1u64;
        }
    }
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

