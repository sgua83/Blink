module bootstrap.module_load;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.names;
import bootstrap.declarations;
import codec.builtin_type;

address at(address base,u64 offset) on cpu {return unsafe_address(address_bits(base)+offset);}
T node<T>(ModuleView module,u64 offset) on cpu {
    return unsafe_position<T>(at(module.source.storage.nodes,offset));
}
u64 member(ModuleView module,Slice list,u64 index) on cpu {
    return node<u64>(module,list.offset+index*size_of<u64>());
}
NameBytes text(ModuleView module,Text name) on cpu {
    address bytes=module.source.storage.source;
    if(name.kind!=0){bytes=module.source.storage.text;}
    return NameBytes(at(bytes,name.range.start),name.range.end-name.range.start);
}
u64 import_name_bytes(ModuleView module,Slice imports) on cpu {
    u64 bytes = 0u64;
    u64 index = 0u64;
    while (index < imports.count) {
        let name = node<Text>(module,imports.offset + index * size_of<Text>());
        bytes += text(module,name).length;
        index += 1u64;
    }
    return bytes;
}

u64 write_imports(ModuleView module,Slice imports,address output,u64 start) on cpu {
    u64 index=0u64;
    while (index<imports.count) {
        let name=node<Text>(module,imports.offset+index*size_of<Text>());
        unsafe_position<NameBytes>(at(output,(start+index)*size_of<NameBytes>()))=text(module,name);
        index+=1u64;
    }
    return start+index;
}

extern "C" NameRows collect_module_imports(read ImportSources sources,u32 ordered) on cpu {
    let header=ModuleView(address(),sources.interface);
    let body=ModuleView(address(),sources.implementation);
    let declared=node<ModuleNode>(header,header.source.offset).imports;
    Slice implemented=Slice(0u64,0u64);
    if (sources.has_implementation!=0) { implemented=node<ModuleNode>(body,body.source.offset).imports; }
    let count=declared.count+implemented.count;
    let bytes=import_name_bytes(header,declared)+import_name_bytes(body,implemented);
    let rows=allocate_name_rows(count,bytes);
    let first=write_imports(header,declared,rows,0u64);
    write_imports(body,implemented,rows,first);
    return own_name_text(NameRows(rows,ordered!=0 ? order_imports(rows,count) : count),count);
}

bool named<const N:u32>(NameBytes name,read array<u8,N> expected) on cpu {
    if(name.length!=u64(N)){return false;}
    for(index in 0..N){if(unsafe_position<u8>(at(name.bytes,u64(index)))!=expected[index]){return false;}}
    return true;
}
bool reserved(NameBytes name) on cpu {
    return named(name,array<u8,12>(u8(97),u8(99),u8(99),u8(101),u8(108),u8(101),u8(114),u8(97),u8(116),u8(105),u8(111),u8(110)))
        ||named(name,array<u8,7>(u8(100),u8(97),u8(116),u8(97),u8(115),u8(101),u8(116)))
        ||named(name,array<u8,4>(u8(118),u8(105),u8(101),u8(119)))
        ||named(name,array<u8,4>(u8(116),u8(105),u8(108),u8(101)))
        ||named(name,array<u8,5>(u8(97),u8(114),u8(114),u8(97),u8(121)))
        ||named(name,array<u8,6>(u8(114),u8(101),u8(115),u8(117),u8(108),u8(116)))
        ||named(name,array<u8,9>(u8(116),u8(101),u8(120),u8(116),u8(117),u8(114),u8(101),u8(50),u8(100)))
        ||named(name,array<u8,9>(u8(116),u8(101),u8(120),u8(116),u8(117),u8(114),u8(101),u8(51),u8(100)))
        ||named(name,array<u8,4>(u8(118),u8(111),u8(105),u8(100)))
        ||named(name,array<u8,5>(u8(110),u8(101),u8(118),u8(101),u8(114)));
}
bool intrinsic(NameBytes name) on cpu {
    BuiltinType builtin=recognize(name.bytes,name.length);
    return builtin.kind==BuiltinKind::Numeric||builtin.kind==BuiltinKind::Address
        ||builtin.kind==BuiltinKind::Handle||builtin.kind==BuiltinKind::RayHit;
}
bool family(NameBytes name) on cpu {
    return named(name,array<u8,7>(u8(110),u8(117),u8(109),u8(101),u8(114),u8(105),u8(99)))
        ||named(name,array<u8,8>(u8(102),u8(108),u8(111),u8(97),u8(116),u8(105),u8(110),u8(103)))
        ||named(name,array<u8,7>(u8(105),u8(110),u8(116),u8(101),u8(103),u8(101),u8(114)))
        ||named(name,array<u8,14>(u8(115),u8(99),u8(97),u8(108),u8(97),u8(114),u8(95),u8(110),u8(117),u8(109),u8(101),u8(114),u8(105),u8(99)))
        ||named(name,array<u8,14>(u8(115),u8(99),u8(97),u8(108),u8(97),u8(114),u8(95),u8(105),u8(110),u8(116),u8(101),u8(103),u8(101),u8(114)));
}

bool duplicate_declaration(address catalog,NameBytes module,NameBytes local) on cpu {
    return find_qualified(catalog,module,local)!=address();
}

bool load_records(ModuleView module,NameBytes module_name,address frame,ModuleLoadHost host) on cpu
    requires nonzero(host.insert_type) requires nonzero(host.report) {
    NameBytes empty=NameBytes(address(),0u64);
    ModuleNode declarations=node<ModuleNode>(module,module.source.offset);
    u64 index=0u64;
    while(index<declarations.records.count){
        u64 offset=member(module,declarations.records,index);
        RecordNode record=node<RecordNode>(module,offset);
        NameBytes name=text(module,record.name);
        if(reserved(name)||intrinsic(name)){
            host.report(host.context,frame,LoadFailure::ReservedRecord,module.owner,record.span,empty,empty);
            return false;
        }
        if(duplicate_declaration(host.catalogs.records,module_name,name)){
            host.report(host.context,frame,LoadFailure::DuplicateRecord,module.owner,record.span,name,empty);
            return false;
        }
        host.insert_type(host.context,frame,module.owner,offset,name,0);
        index+=1u64;
    }
    return true;
}

bool load_sets(ModuleView module,NameBytes module_name,address frame,ModuleLoadHost host) on cpu
    requires nonzero(host.insert_type) requires nonzero(host.report) {
    NameBytes empty=NameBytes(address(),0u64);
    ModuleNode declarations=node<ModuleNode>(module,module.source.offset);
    u64 index=0u64;
    while(index<declarations.type_sets.count){
        u64 offset=member(module,declarations.type_sets,index);
        TypeSetNode set=node<TypeSetNode>(module,offset);
        NameBytes name=text(module,set.name);
        if(duplicate_declaration(host.catalogs.records,module_name,name)||
           duplicate_declaration(host.catalogs.type_sets,module_name,name)||intrinsic(name)||reserved(name)||family(name)){
            host.report(host.context,frame,LoadFailure::DuplicateSet,module.owner,set.span,name,empty);
            return false;
        }
        host.insert_type(host.context,frame,module.owner,offset,name,1);
        index+=1u64;
    }
    return true;
}

bool load_functions(ModuleView module,ModuleView interface_module,NameBytes module_name,
    u32 implementation,u32 compiled,address pairs,address frame,ModuleLoadHost host) on cpu
    requires nonzero(host.insert_function) requires nonzero(host.report) {
    NameBytes empty=NameBytes(address(),0u64);
    ModuleNode interface=node<ModuleNode>(interface_module,interface_module.source.offset);
    ModuleNode declarations=node<ModuleNode>(module,module.source.offset);
    u64 index=0u64;
    while(index<declarations.functions.count){
        u64 offset=member(module,declarations.functions,index);
        FunctionNode function=node<FunctionNode>(module,offset);
        if(implementation!=0||function.kind==2||function.external.present!=0||compiled!=0){
            if(function.body.present==0&&function.external.present==0&&compiled==0){
                host.report(host.context,frame,LoadFailure::ImplementationBody,module.owner,function.span,empty,empty);
                return false;
            }
            NameBytes name=text(module,function.name);
            if(duplicate_declaration(host.catalogs.functions,module_name,name)){
                host.report(host.context,frame,LoadFailure::DuplicateValue,module.owner,function.span,name,empty);
                return false;
            }
            Optional<FunctionRef> declaration=Optional<FunctionRef>(0,FunctionRef(0u64));
            u32 public=1;
            if(implementation!=0){
                public=0;
                if(pairs!=address()){
                    u64 paired_index=unsafe_position<u64>(at(pairs,(interface.functions.count+index)*size_of<u64>()));
                    if(paired_index<interface.functions.count){
                        declaration=Optional<FunctionRef>(1,FunctionRef(member(interface_module,interface.functions,paired_index)));
                        public=1;
                    }
                }
            }
            u32 link_body=u32(function.kind!=2&&function.external.present==0);
            if(host.insert_function(host.context,frame,module.owner,offset,name,declaration,public,link_body)==0){
                host.report(host.context,frame,LoadFailure::MissingRequirement,module.owner,function.span,name,empty);
                return false;
            }
        }
        index+=1u64;
    }
    return true;
}

void store_function_names(ModuleView module,Slice functions,address names,u64 first) on cpu {
    u64 index=0u64;
    while(index<functions.count){
        u64 offset=member(module,functions,index);
        FunctionNode function=node<FunctionNode>(module,offset);
        u64 ordinal=first+index;
        unsafe_position<FunctionName>(at(names,ordinal*size_of<FunctionName>()))=
            FunctionName(text(module,function.name),ordinal);
        index+=1u64;
    }
}

address make_function_pairs(ModuleView interface,Slice declarations,ModuleView implementation,Slice definitions) on cpu {
    u64 count=declarations.count+definitions.count;
    handle heap=GetProcessHeap();
    address pairs=HeapAlloc(heap,0,count*size_of<u64>());
    address names=HeapAlloc(heap,0,count*size_of<FunctionName>());
    if(pairs==address()||names==address()){abort();}
    store_function_names(interface,declarations,names,0u64);
    store_function_names(implementation,definitions,names,declarations.count);
    pair_functions(names,declarations.count,definitions.count,pairs);
    HeapFree(heap,0,names);
    return pairs;
}

extern "C" FunctionDeclarations prepare_function_declarations(
    ModuleView interface,ModuleView implementation,u32 has_implementation,u32 compiled) on cpu {
    let declarations=node<ModuleNode>(interface,interface.source.offset).functions;
    Slice definitions=Slice(0u64,0u64);
    if(has_implementation!=0){definitions=node<ModuleNode>(implementation,implementation.source.offset).functions;}
    address pairs=address();
    if(declarations.count!=0u64&&definitions.count!=0u64){
        pairs=make_function_pairs(interface,declarations,implementation,definitions);
    }
    u64 index=0u64;
    while(index<declarations.count){
        u64 offset=member(interface,declarations,index);
        FunctionNode function=node<FunctionNode>(interface,offset);
        if(function.kind!=2&&function.external.present==0){
            if(function.body.present!=0){
                return FunctionDeclarations(pairs,index,0u64,FunctionDeclarationIssue::InterfaceBody);
            }
            if(compiled==0){
                u64 paired=definitions.count;
                if(pairs!=address()){paired=unsafe_position<u64>(at(pairs,index*size_of<u64>()));}
                if(paired>=definitions.count){
                    return FunctionDeclarations(pairs,index,0u64,FunctionDeclarationIssue::MissingBody);
                }
                u64 body=member(implementation,definitions,paired);
                if(!same_signature(SignatureNode(interface.source.storage,offset),SignatureNode(implementation.source.storage,body))){
                    return FunctionDeclarations(pairs,index,paired,FunctionDeclarationIssue::Signature);
                }
            }
        }
        index+=1u64;
    }
    return FunctionDeclarations(pairs,0u64,0u64,FunctionDeclarationIssue::Valid);
}

extern "C" void release_function_declarations(address pairs) on cpu {
    if(pairs!=address()){HeapFree(GetProcessHeap(),0,pairs);}
}

bool accept_function_declarations(LoadInput input,Slice declarations,Slice definitions,FunctionDeclarations facts,
    address frame,ModuleLoadHost host) on cpu requires nonzero(host.report) {
    if(facts.issue==FunctionDeclarationIssue::Valid){return true;}
    NameBytes empty=NameBytes(address(),0u64);
    let function=node<FunctionNode>(input.interface,member(input.interface,declarations,facts.interface_index));
    if(facts.issue==FunctionDeclarationIssue::InterfaceBody){
        host.report(host.context,frame,LoadFailure::InterfaceBody,input.interface.owner,function.span,empty,empty);
    }else if(facts.issue==FunctionDeclarationIssue::MissingBody){
        host.report(host.context,frame,LoadFailure::MissingBody,input.interface.owner,function.span,text(input.interface,function.name),empty);
    }else{
        let body=node<FunctionNode>(input.implementation,member(input.implementation,definitions,facts.implementation_index));
        host.report(host.context,frame,LoadFailure::Signature,input.implementation.owner,body.span,text(input.interface,function.name),empty);
    }
    return false;
}

bool load_declarations(LoadInput input,NameBytes module_name,Slice declarations,Slice definitions,address frame,ModuleLoadHost host) on cpu
    requires nonzero(host.insert_type) requires nonzero(host.insert_function) requires nonzero(host.report) {
    if(!load_records(input.interface,module_name,frame,host)){return false;}
    if(input.has_implementation!=0&&!load_records(input.implementation,module_name,frame,host)){return false;}
    if(!load_sets(input.interface,module_name,frame,host)){return false;}
    if(input.has_implementation!=0&&!load_sets(input.implementation,module_name,frame,host)){return false;}
    let facts=unsafe_position<FunctionDeclarations>(input.functions);
    if(!accept_function_declarations(input,declarations,definitions,facts,frame,host)){return false;}
    if(!load_functions(input.interface,input.interface,module_name,0,input.compiled,facts.pairs,frame,host)){return false;}
    return input.has_implementation==0
        ||load_functions(input.implementation,input.interface,module_name,1,input.compiled,facts.pairs,frame,host);
}

ModuleResult load_opened(ModuleFrame frame,ModuleLoadHost host) on cpu
    requires nonzero(host.compiled) requires nonzero(host.open) requires nonzero(host.close)
    requires nonzero(host.enter)
    requires nonzero(host.insert_type) requires nonzero(host.insert_function) requires nonzero(host.report) {
    NameBytes empty=NameBytes(address(),0u64);
    ModuleResult failed=ModuleResult(0,empty);
    let input=frame.input;
    ModuleNode interface=node<ModuleNode>(input.interface,input.interface.source.offset);
    NameBytes name=text(input.interface,interface.name);
    address source_owner=input.interface.owner;
    Slice definitions=Slice(0u64,0u64);
    if(input.has_implementation!=0){
        source_owner=input.implementation.owner;
        ModuleNode body=node<ModuleNode>(input.implementation,input.implementation.source.offset);
        definitions=body.functions;
        if(compare_name(text(input.implementation,body.name),name)!=0){
            host.report(host.context,frame.owner,LoadFailure::ModuleName,source_owner,Span(0u64,0u64),empty,empty);
            return failed;
        }
    }
    let present=find(host.catalogs.modules,name);
    if(present!=address()){return ModuleResult(1,entry(present).name);}
    host.enter(host.context,frame.owner);
    u64 index=0u64;
    while(index<frame.imports.count){
        let requested=name_at(frame.imports.data,index);
        let imported=load(host,ModuleRequest::Import,requested);
        if(imported.success==0){return failed;}
        if(compare_name(imported.name,requested)!=0){
            host.report(host.context,frame.owner,LoadFailure::ImportName,source_owner,Span(0u64,0u64),requested,imported.name);
            return failed;
        }
        index+=1u64;
    }
    if(!load_declarations(input,name,interface.functions,definitions,frame.owner,host)){return failed;}
    return ModuleResult(1,name);
}

extern "C" ModuleResult load(ModuleLoadHost host,ModuleRequest request,NameBytes name) on cpu
    requires nonzero(host.compiled) requires nonzero(host.open) requires nonzero(host.close)
    requires nonzero(host.enter)
    requires nonzero(host.insert_type) requires nonzero(host.insert_function) requires nonzero(host.report) {
    address compiled=address();
    if(request!=ModuleRequest::Entry){
        let present=find(host.catalogs.modules,name);
        if(present!=address()){return ModuleResult(1,entry(present).name);}
        compiled=host.compiled(host.context,name);
        if(request==ModuleRequest::Export&&compiled==address()){return ModuleResult(1,name);}
    }
    let frame=host.open(host.context,name,request,compiled);
    if(frame.owner==address()){return ModuleResult(0,NameBytes(address(),0u64));}
    let result=load_opened(frame,host);
    host.close(frame.owner);
    return result;
}

bool source_definition(FunctionNode definition) on cpu {
    return definition.kind != 2 && definition.external.present == 0;
}

extern "C" ModulePlan native_module_plan(SignatureNode source,u32 compiled,u32 local,u32 domain,u32 exported,u32 explicit) on cpu {
    if (local == 0 || (explicit == 0 ? compiled != 0 : exported == 0)) {
        return ModulePlan(ModuleEntry::Native,0,0,0);
    }
    FunctionNode definition = unsafe_position<FunctionNode>(at(source.storage.nodes,source.offset));
    if (explicit == 0 && !source_definition(definition)) {
        return ModulePlan(ModuleEntry::Native,0,0,0);
    }
    if (definition.kind == 0 && definition.target != 2 && (explicit == 0 || definition.external.present == 0)) {

        return ModulePlan(ModuleEntry::Native,domain,exported,1);
    }
    if (explicit != 0) { return ModulePlan(ModuleEntry::Reject,domain,exported,1); }
    if (domain != 0) { return ModulePlan(ModuleEntry::DomainProgram,domain,exported,1); }
    return ModulePlan(ModuleEntry::Check,0,0,1);
}

extern "C" void plan_module_bindings(u64 declarations,ModuleBindingHost host) on cpu
    requires nonzero(host.declaration) requires nonzero(host.schedule) {
    u64 index=0u64;
    while (index<declarations) {
        let input=host.declaration(host.context,index);
        let plan=native_module_plan(input.source,input.compiled,input.local,input.domain,input.exported,0);
        if (plan.schedule!=0) { host.schedule(host.context,index,plan); }
        index+=1u64;
    }
}

extern "C" u32 source_module_entry(SignatureNode source,u32 local,u32 exported) on cpu {
    FunctionNode definition = unsafe_position<FunctionNode>(at(source.storage.nodes,source.offset));
    return local != 0 && exported != 0 && definition.kind == 0 ? 1 : 0;
}

SourcePlan source_plan(SourceCandidate candidate,SourceMode mode,bool public_root) on cpu {
    if (candidate.compiled != 0 || candidate.selected != 0) {
        return SourcePlan(SourceRoute::Function,0,0);
    }
    FunctionNode definition = unsafe_position<FunctionNode>(at(candidate.source.storage.nodes,candidate.source.offset));
    if (!source_definition(definition)) { return SourcePlan(SourceRoute::Function,0,0); }
    if (candidate.domain == 0) { return SourcePlan(SourceRoute::Function,1,0); }
    SourceRoute route = SourceRoute::ValidateProgram;
    if (mode == SourceMode::Application) { route = SourceRoute::CheckDomain; }
    else if (mode == SourceMode::Automatic && public_root) { route = SourceRoute::Program; }
    return SourcePlan(route,1,definition.target == 1 ? 1 : 0);
}

extern "C" u32 plan_source_module(SourceMode mode,SourcePlanningHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.is_open) requires nonzero(host.schedule)
    requires nonzero(host.record_open) requires nonzero(host.selected) {
    u32 open_public_domain = 0;
    while (true) {
        SourceCandidate candidate = host.next(host.context);
        if (address_bits(candidate.key.bytes) == 0u64) { break; }
        bool public_root = candidate.local != 0 && candidate.exported != 0;
        SourcePlan plan = source_plan(candidate,mode,public_root);
        bool open = false;
        if (plan.schedule != 0) {
            SourceExpansion expansion = host.schedule(host.context,candidate.key,candidate.definition,plan.route,plan.cpu_signature);
            if (expansion == SourceExpansion::Failed) { return open_public_domain; }
            open = expansion == SourceExpansion::Open;
        } else {
            open = host.is_open(host.context,candidate.definition) != 0;
        }
        if (open) {
            host.record_open(host.context,candidate.key);
            if (public_root && candidate.domain != 0) { open_public_domain = 1; }
        }
    }
    if (mode == SourceMode::SelectedProgram) { host.selected(host.context,SourceRoute::Program); }
    else if (mode == SourceMode::Application) { host.selected(host.context,SourceRoute::Application); }
    return open_public_domain;
}

extern "C" void compile_source_instance(SourceRoute route,u32 cpu_signature,SourceInstanceHost host) on cpu
    requires nonzero(host.signature) requires nonzero(host.function) requires nonzero(host.domain)
    requires nonzero(host.build_program) requires nonzero(host.application) {
    if (cpu_signature != 0) {
        SourceSignature signature = host.signature(host.context);
        if (signature == SourceSignature::Failed) { return; }
        if (signature == SourceSignature::Absent) {
            host.function(host.context);
            return;
        }
    }
    if (route == SourceRoute::Function) { host.function(host.context); }
    else if (route == SourceRoute::CheckDomain) { host.domain(host.context); }
    else if (route == SourceRoute::Application) { host.application(host.context); }
    else { host.build_program(host.context,route == SourceRoute::Program ? 1 : 0); }
}

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address rows) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

const u32 CHECK_CONSTANT=1;
const u32 CHECK_INTERFACE=2;
const u32 CHECK_EXTERNAL=4;

struct PendingCheck { u64 declaration; u32 kinds; };

address pending_at(address rows,u64 index) on cpu {
    return at(rows,index*size_of<PendingCheck>());
}

u32 required_checks(WorldSignature candidate) on cpu {
    let source=candidate.source;
    let declaration=unsafe_position<FunctionNode>(at(source.storage.nodes,source.offset));
    u32 kinds=0;
    if (declaration.kind==2) { kinds|=CHECK_CONSTANT; }
    if (candidate.owns_checks!=0 && declaration.types.count==0u64 && declaration.values.count==0u64) {
        if (candidate.paired!=0) { kinds|=CHECK_INTERFACE; }
        if (declaration.c_abi!=0) { kinds|=CHECK_EXTERNAL; }
    }
    return kinds;
}

bool prepare_constants(WorldPreparation host,Catalog functions,address rows,u64 count) on cpu
    requires nonzero(host.constant) requires nonzero(host.track) {
    host.track(host.context,1);
    u64 index=0u64;
    while (index<count) {
        let item=unsafe_position<PendingCheck>(pending_at(rows,index));
        index+=1u64;
        if ((item.kinds&CHECK_CONSTANT)!=0
            && host.constant(host.context,ordered_entry(functions.ordered,item.declaration))==0) {
            return false;
        }
    }
    host.track(host.context,0);
    return true;
}

void push_world_job(address jobs,inout u64 count,u64 index,WorldCheck kind) on cpu {
    unsafe_position<WorldJob>(at(jobs,count*size_of<WorldJob>()))=WorldJob(index,kind);
    count+=1u64;
}

void append_signature_checks(address rows,u64 count,u32 mask,WorldCheck kind,address jobs,inout u64 ready) on cpu {
    u64 index=0u64;
    while (index<count) {
        let item=unsafe_position<PendingCheck>(pending_at(rows,index));
        if ((item.kinds&mask)!=0) { push_world_job(jobs,ready,item.declaration,kind); }
        index+=1u64;
    }
}

void append_type_checks(WorldPreparation host,Catalog source,WorldCheck kind,address jobs,inout u64 ready) on cpu
    requires nonzero(host.owns_type) {
    u64 index=0u64;
    while (index<source.count) {
        let entry=ordered_entry(source.ordered,index);
        if (host.owns_type(host.context,entry,kind)!=0) { push_world_job(jobs,ready,index,kind); }
        index+=1u64;
    }
}

extern "C" u64 prepare_world(WorldPreparation host) on cpu
    requires nonzero(host.signature) requires nonzero(host.owns_type) requires nonzero(host.track)
    requires nonzero(host.constant) requires nonzero(host.ready) {
    let functions=unsafe_position<Catalog>(host.functions);
    let type_sets=unsafe_position<Catalog>(host.type_sets);
    let records=unsafe_position<Catalog>(host.records);
    u64 signature_bytes=functions.count*size_of<PendingCheck>();
    u64 bytes=signature_bytes+(2u64*functions.count+type_sets.count+records.count)*size_of<WorldJob>();
    if (bytes==0u64) { return 0u64; }
    let heap=GetProcessHeap();
    let rows=HeapAlloc(heap,0,bytes);
    if (rows==address()) { return bytes; }

    u64 count=0u64;
    u64 index=0u64;
    bool valid=true;
    while (index<functions.count) {
        let signature=host.signature(host.context,ordered_entry(functions.ordered,index));
        if (signature.valid==0) { valid=false; break; }
        let kinds=required_checks(signature);
        if (kinds!=0) {
            unsafe_position<PendingCheck>(pending_at(rows,count))=PendingCheck(index,kinds);
            count+=1u64;
        }
        index+=1u64;
    }
    if (valid && prepare_constants(host,functions,rows,count)) {
        let jobs=at(rows,signature_bytes);
        u64 ready=0u64;
        append_signature_checks(rows,count,CHECK_INTERFACE,WorldCheck::Interface,jobs,ready);
        append_type_checks(host,type_sets,WorldCheck::TypeSet,jobs,ready);
        append_type_checks(host,records,WorldCheck::Record,jobs,ready);
        append_signature_checks(rows,count,CHECK_EXTERNAL,WorldCheck::External,jobs,ready);
        host.ready(host.context,jobs,ready);
    }
    HeapFree(heap,0,rows);
    return 0u64;
}

struct ExportRange { Slice arguments; u64 remaining; };
struct ExportWalk {
    ModuleView syntax;
    ExportRange active;
    address parents;
    u64 depth;
    u64 capacity;
};

void save_export_range(inout ExportWalk walk) on cpu {
    if(walk.depth==walk.capacity){
        u64 capacity=walk.capacity==0u64?4u64:walk.capacity*2u64;
        let bytes=capacity*size_of<ExportRange>();
        let heap=GetProcessHeap();
        let rows=walk.parents==address()?HeapAlloc(heap,0,bytes):HeapReAlloc(heap,0,walk.parents,bytes);
        if(rows==address()){abort();}
        walk.parents=rows;
        walk.capacity=capacity;
    }
    unsafe_position<ExportRange>(at(walk.parents,walk.depth*size_of<ExportRange>()))=walk.active;
    walk.depth+=1u64;
}

NameBytes next_export_owner(inout ExportWalk walk) on cpu {
    while(true){
        if(walk.active.remaining==0u64){
            if(walk.depth==0u64){return NameBytes(address(),0u64);}
            walk.depth-=1u64;
            walk.active=unsafe_position<ExportRange>(at(walk.parents,walk.depth*size_of<ExportRange>()));
        }
        walk.active.remaining-=1u64;
        let slot=member(walk.syntax,walk.active.arguments,walk.active.remaining);
        let argument=node<ArgumentNode>(walk.syntax,slot);
        match(argument){
            ArgumentNode::Type(reference){
                let named=node<TypeNode>(walk.syntax,reference.offset);
                let name=text(walk.syntax,named.name);
                if(named.arguments.count!=0u64){
                    if(walk.active.remaining!=0u64){save_export_range(walk);}
                    walk.active=ExportRange(named.arguments,named.arguments.count);
                }
                let owner_end=qualification_separator(name);
                if(owner_end<name.length){return NameBytes(name.bytes,owner_end);}
            }
            ArgumentNode::Value(value){}
        }
    }
}

ExportWalk export_walk(StorageView storage,Slice arguments) on cpu {
    return ExportWalk(ModuleView(address(),SignatureNode(storage,0u64)),
        ExportRange(arguments,arguments.count),address(),0u64,0u64);
}

void close_export_walk(ExportWalk walk) on cpu {
    if(walk.parents!=address()){HeapFree(GetProcessHeap(),0,walk.parents);}
}

extern "C" u32 load_export_types(StorageView storage,Slice arguments,address context,cfn<bool,address,NameBytes> visit) on cpu
    requires nonzero(visit) {
    ExportWalk walk=export_walk(storage,arguments);
    let owner=next_export_owner(walk);
    bool success=true;
    while(owner.bytes!=address()){
        if(!visit(context,owner)){success=false;break;}
        owner=next_export_owner(walk);
    }
    close_export_walk(walk);
    return u32(success);
}

extern "C" u32 load_export_modules(StorageView storage,Slice arguments,ModuleLoadHost host) on cpu
    requires nonzero(host.compiled) requires nonzero(host.open) requires nonzero(host.close)
    requires nonzero(host.enter)
    requires nonzero(host.insert_type) requires nonzero(host.insert_function) requires nonzero(host.report) {
    ExportWalk walk=export_walk(storage,arguments);
    let owner=next_export_owner(walk);
    bool success=true;
    while(owner.bytes!=address()){
        if(load(host,ModuleRequest::Export,owner).success==0){success=false;break;}
        owner=next_export_owner(walk);
    }
    close_export_walk(walk);
    return u32(success);
}

extern "C" u32 load_captured_modules(address owners,u64 count,cfn<NameBytes,address,u64> name,ModuleLoadHost host) on cpu
    requires nonzero(name)
    requires nonzero(host.compiled) requires nonzero(host.open) requires nonzero(host.close)
    requires nonzero(host.enter)
    requires nonzero(host.insert_type) requires nonzero(host.insert_function) requires nonzero(host.report) {
    u64 index=0u64;
    while(index<count){
        if(load(host,ModuleRequest::Export,name(owners,index)).success==0){return 0;}
        index+=1u64;
    }
    return 1;
}
