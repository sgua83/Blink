module bootstrap.object_emit;
import bootstrap.x64_encoding;
import bootstrap.x64_tail;
import bootstrap.unwind;
import bootstrap.bindings;

extern "C" address realloc(address storage,u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address storage) on cpu from "ucrtbase.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";
extern "C" void RtlMoveMemory(address output,address input,usize bytes) on cpu from "KERNEL32.dll";

extern "C" NativeFunctionPlan function_sections(usize text,u32 end,u32 unwind,address record) on cpu {
    if(unwind==0){
        return NativeFunctionPlan(0x60501020,0x40301040,0u64,0u64,RuntimeFunctionFields(0,0,0,0));
    }
    return NativeFunctionPlan(0x60501020,0x40301040,text+1u64,text+2u64,runtime_function(end,record));
}

struct ArenaChunk { address next; usize used; usize capacity; };
struct DynamicBuffer { address data; usize count; usize capacity; };
struct EmittedOwner {
    address arena;
    DynamicBuffer sections;
    DynamicBuffer relocations;
    DynamicBuffer frames;
    DynamicBuffer calls;
    DynamicBuffer factories;
};
struct BodyBinding { usize section; usize frame; };

BindingBytes empty_bytes() on cpu { return BindingBytes(address(),0u64); }

address advance_bytes(address base,usize offset) on cpu {
    return unsafe_address(address_bits(base)+offset);
}

address arena_alloc(inout address head,usize bytes) on cpu {
    usize aligned=(bytes+7u64)&~7u64;
    if(aligned==0u64){aligned=8u64;}
    if(head!=address()){
        ArenaChunk current=unsafe_position<ArenaChunk>(head);
        if(current.used+aligned<=current.capacity){
            address slot=advance_bytes(head,size_of<ArenaChunk>()+current.used);
            unsafe_position<ArenaChunk>(head).used=current.used+aligned;
            return slot;
        }
    }
    usize cap=aligned>4096u64 ? aligned : 4096u64;
    address block=realloc(address(),size_of<ArenaChunk>()+cap);
    if(block==address()){abort();}
    unsafe_position<ArenaChunk>(block)=ArenaChunk(head,aligned,cap);
    head=block;
    return advance_bytes(block,size_of<ArenaChunk>());
}

BindingBytes arena_copy(inout address arena,address source,usize length) on cpu {
    if(length==0u64){return empty_bytes();}
    address dest=arena_alloc(arena,length);
    RtlMoveMemory(dest,source,length);
    return BindingBytes(dest,length);
}

void arena_free(address head) on cpu {
    address cursor=head;
    while(cursor!=address()){
        address next_chunk=unsafe_position<ArenaChunk>(cursor).next;
        free(cursor);
        cursor=next_chunk;
    }
}

void reserve_buffer(inout DynamicBuffer buffer,usize stride) on cpu {
    if(buffer.count<buffer.capacity){return;}
    usize next_cap=buffer.capacity==0u64 ? 8u64 : buffer.capacity*2u64;
    buffer.data=realloc(buffer.data,next_cap*stride);
    if(buffer.data==address()){abort();}
    buffer.capacity=next_cap;
}

usize push_section(inout EmittedOwner owner,EmittedSection item) on cpu {
    reserve_buffer(owner.sections,size_of<EmittedSection>());
    usize index=owner.sections.count;
    unsafe_position<EmittedSection>(advance_bytes(owner.sections.data,index*size_of<EmittedSection>()))=item;
    owner.sections.count=index+1u64;
    return index;
}

usize push_relocation(inout EmittedOwner owner,EmittedRelocation item) on cpu {
    reserve_buffer(owner.relocations,size_of<EmittedRelocation>());
    usize index=owner.relocations.count;
    unsafe_position<EmittedRelocation>(advance_bytes(owner.relocations.data,index*size_of<EmittedRelocation>()))=item;
    owner.relocations.count=index+1u64;
    return index;
}

usize push_frame(inout EmittedOwner owner,EmittedFrame item) on cpu {
    reserve_buffer(owner.frames,size_of<EmittedFrame>());
    usize index=owner.frames.count;
    unsafe_position<EmittedFrame>(advance_bytes(owner.frames.data,index*size_of<EmittedFrame>()))=item;
    owner.frames.count=index+1u64;
    return index;
}

usize push_call(inout EmittedOwner owner,EmittedCall item) on cpu {
    reserve_buffer(owner.calls,size_of<EmittedCall>());
    usize index=owner.calls.count;
    unsafe_position<EmittedCall>(advance_bytes(owner.calls.data,index*size_of<EmittedCall>()))=item;
    owner.calls.count=index+1u64;
    return index;
}

void push_factory(inout EmittedOwner owner,EmittedFactory item) on cpu {
    reserve_buffer(owner.factories,size_of<EmittedFactory>());
    usize index=owner.factories.count;
    unsafe_position<EmittedFactory>(advance_bytes(owner.factories.data,index*size_of<EmittedFactory>()))=item;
    owner.factories.count=index+1u64;
}

void append_unwind_sections(inout EmittedOwner owner,usize text,NativeFunctionPlan plan,address record,
    EmittedSectionKind xdata_kind,usize source_index,address xdata_bytes,usize xdata_length) on cpu {
    usize pdata=push_section(owner,EmittedSection(EmittedSectionKind::GeneratedPdata,plan.unwind_flags,
        0u64,record,12u64,0u64,0u64,0,0,0,0));
    RuntimeFunctionFields fields=plan.fields;
    let empty=empty_bytes();
    push_relocation(owner,EmittedRelocation(pdata,usize(fields.begin),u16(fields.relocation),u16(0),
        EmittedRelocTarget::Section,text,empty,empty));
    push_relocation(owner,EmittedRelocation(pdata,usize(fields.end),u16(fields.relocation),u16(0),
        EmittedRelocTarget::Section,text,empty,empty));
    push_relocation(owner,EmittedRelocation(pdata,usize(fields.unwind),u16(fields.relocation),u16(0),
        EmittedRelocTarget::Section,plan.xdata,empty,empty));
    push_section(owner,EmittedSection(xdata_kind,plan.unwind_flags,source_index,xdata_bytes,xdata_length,
        0u64,0u64,0,0,0,0));
}

u8 name_byte(BindingBytes bytes,u64 index) on cpu {
    return unsafe_position<u8>(advance_bytes(bytes.bytes,index));
}

bool indexed_helper<const N:u32>(BindingBytes value,read array<u8,N> prefix) on cpu {
    if(value.length<=u64(N)){return false;}
    for(index in 0..N){
        if(name_byte(value,u64(index))!=prefix[index]){return false;}
    }
    u64 at=u64(N);
    if(name_byte(value,at)==u8(43)){at+=1u64;}
    if(at==value.length){return false;}
    u64 index=0u64;
    while(at<value.length){
        u8 digit=name_byte(value,at);
        if(digit<u8(48)||digit>u8(57)){return false;}
        let next=u64(digit-u8(48));
        if(index>(18446744073709551615u64-next)/10u64){return false;}
        index=index*10u64+next;
        at+=1u64;
    }
    return true;
}

void push_helper_import(inout EmittedOwner owner,usize section,inout usize reloc_ordinal,usize offset,
    u32 tail,BindingBytes dll,BindingBytes name) on cpu {
    push_relocation(owner,EmittedRelocation(section,offset,u16(4),u16(0),EmittedRelocTarget::Import,0u64,dll,name));
    push_call(owner,EmittedCall(reloc_ordinal,tail,0));
    reloc_ordinal+=1u64;
}

void emit_startup_helper(inout EmittedOwner owner) on cpu {
    address code=arena_alloc(owner.arena,17u64);
    address unwind=arena_alloc(owner.arena,12u64);
    address record=arena_alloc(owner.arena,12u64);
    let image=application_entry(code);
    let operation=Operation(u8(image.prolog),u8(0),u16(1),image.frame);
    let unwind_len=unwind_write(address_of(operation),1u64,u8(image.prolog),unwind);
    let text=owner.sections.count;
    let plan=function_sections(text,image.length,1,record);
    push_section(owner,EmittedSection(EmittedSectionKind::GeneratedText,plan.text_flags,0u64,
        code,usize(image.length),plan.pdata,plan.xdata,1,2,0,0));
    append_unwind_sections(owner,text,plan,record,EmittedSectionKind::GeneratedXdata,0u64,unwind,unwind_len);
    usize call_start=owner.calls.count;
    usize reloc_ordinal=0u64;
    let empty=empty_bytes();
    push_relocation(owner,EmittedRelocation(text,usize(image.main_field),u16(4),u16(0),
        EmittedRelocTarget::Section,plan.xdata+1u64,empty,empty));
    push_call(owner,EmittedCall(reloc_ordinal,0,0));
    reloc_ordinal+=1u64;
    array<u8,12> kernel="KERNEL32.dll";
    array<u8,11> exit_name="ExitProcess";
    let dll=arena_copy(owner.arena,address_of(kernel[0]),12u64);
    let sym=arena_copy(owner.arena,address_of(exit_name[0]),11u64);
    push_helper_import(owner,text,reloc_ordinal,usize(image.exit_field),0,dll,sym);
    push_frame(owner,EmittedFrame(EmittedFrameKind::Startup,image.frame,text,0u64,call_start,owner.calls.count-call_start));
}

usize emit_print_helper(inout EmittedOwner owner,u32 scalar,usize source_reloc) on cpu {
    address code=arena_alloc(owner.arena,224u64);
    address unwind=arena_alloc(owner.arena,12u64);
    address record=arena_alloc(owner.arena,12u64);
    let image=print_helper(scalar,code,unwind);
    let text=owner.sections.count;
    let plan=function_sections(text,image.length,1,record);
    push_section(owner,EmittedSection(EmittedSectionKind::GeneratedText,plan.text_flags,0u64,
        code,usize(image.length),plan.pdata,plan.xdata,1,3,scalar,0));
    append_unwind_sections(owner,text,plan,record,EmittedSectionKind::GeneratedXdata,0u64,unwind,usize(image.unwind_length));
    usize call_start=owner.calls.count;
    usize reloc_ordinal=0u64;
    if(image.create_locale!=0){
        array<u8,12> ucrt="ucrtbase.dll";
        array<u8,14> create="_create_locale";
        array<u8,23> format="__stdio_common_vsprintf";
        array<u8,12> release="_free_locale";
        let dll=arena_copy(owner.arena,address_of(ucrt[0]),12u64);
        push_helper_import(owner,text,reloc_ordinal,usize(image.create_locale),0,dll,
            arena_copy(owner.arena,address_of(create[0]),14u64));
        push_helper_import(owner,text,reloc_ordinal,usize(image.format),0,dll,
            arena_copy(owner.arena,address_of(format[0]),23u64));
        push_helper_import(owner,text,reloc_ordinal,usize(image.free_locale),0,dll,
            arena_copy(owner.arena,address_of(release[0]),12u64));
    }
    array<u8,12> kernel="KERNEL32.dll";
    array<u8,12> stdout="GetStdHandle";
    array<u8,9> write="WriteFile";
    let dll=arena_copy(owner.arena,address_of(kernel[0]),12u64);
    push_helper_import(owner,text,reloc_ordinal,usize(image.stdout_handle),0,dll,
        arena_copy(owner.arena,address_of(stdout[0]),12u64));
    push_helper_import(owner,text,reloc_ordinal,usize(image.write),0,dll,
        arena_copy(owner.arena,address_of(write[0]),9u64));
    push_frame(owner,EmittedFrame(EmittedFrameKind::PrintHelper,image.local,text,source_reloc,
        call_start,owner.calls.count-call_start));
    return text;
}

usize emit_thunk_helper(inout EmittedOwner owner,BindingKey symbol,BindingBytes prefix,BindingBytes runtime,
    usize source_reloc) on cpu {
    address code=arena_alloc(owner.arena,6u64);
    let image=import_transfer(true,code);
    let text=owner.sections.count;
    let plan=function_sections(text,0,0,address());
    push_section(owner,EmittedSection(EmittedSectionKind::GeneratedText,plan.text_flags,0u64,
        code,usize(image.length),0u64,0u64,0,4,0,0));
    BindingBytes name=symbol.second;
    if(bytes_compare(symbol.first,runtime)==i32(0)){
        array<u8,15> allocate="blink_allocate_";
        array<u8,10> run="blink_run_";
        array<u8,15> complete="blink_complete_";
        if(indexed_helper(name,allocate)||indexed_helper(name,run)||indexed_helper(name,complete)){
            let suffix=advance_bytes(name.bytes,6u64);
            let suffix_length=name.length-6u64;
            let length=prefix.length+1u64+suffix_length;
            address renamed=arena_alloc(owner.arena,length);
            RtlMoveMemory(renamed,prefix.bytes,prefix.length);
            unsafe_position<u8>(advance_bytes(renamed,prefix.length))=u8(95);
            RtlMoveMemory(advance_bytes(renamed,prefix.length+1u64),suffix,suffix_length);
            name=BindingBytes(renamed,length);
        }
    }
    usize call_start=owner.calls.count;
    usize reloc_ordinal=0u64;
    push_helper_import(owner,text,reloc_ordinal,usize(image.field),1,symbol.first,name);
    push_frame(owner,EmittedFrame(EmittedFrameKind::ThunkHelper,0,text,source_reloc,
        call_start,owner.calls.count-call_start));
    return text;
}

void clear_bound_address(address code,usize offset) on cpu {
    for(byte in 0..8){
        unsafe_position<u8>(advance_bytes(code,offset+u64(byte)))=u8(0);
    }
}

void ensure_forest_capacity(inout BindingForest forest,inout usize capacity) on cpu {
    if(forest.count<capacity){return;}
    capacity=capacity==0u64 ? 8u64 : capacity*2u64;
    forest.nodes=realloc(forest.nodes,capacity*size_of<BindingNode>());
    if(forest.nodes==address()){abort();}
}

bool has_import(address imports,usize count,BindingBytes target) on cpu {
    usize low=0u64;
    usize high=count;
    while(low<high){
        usize mid=low+(high-low)/2u64;
        BindingBytes key=unsafe_position<BindingBytes>(advance_bytes(imports,mid*size_of<BindingBytes>()));
        i32 order=bytes_compare(key,target);
        if(order==i32(0)){return true;}
        if(order<i32(0)){low=mid+1u64;} else {high=mid;}
    }
    return false;
}

EmittedInputCall next_direct_call(inout EmittedOwner owner,address calls,usize call_end,inout usize cursor) on cpu {
    while(cursor<call_end){
        EmittedInputCall site=unsafe_position<EmittedInputCall>(advance_bytes(calls,cursor*size_of<EmittedInputCall>()));
        cursor+=1u64;
        if(site.direct!=0){return site;}
        push_call(owner,EmittedCall(0u64,2,0));
    }
    return EmittedInputCall(0u64,0,0);
}

EmittedObject finish_object(EmittedOwner owner,EmitObjectStatus status,u32 stack_bytes,
    usize first_factory_frame,usize main_section,u32 has_main,BindingBytes missing) on cpu {
    address box=realloc(address(),size_of<EmittedOwner>());
    if(box==address()){abort();}
    unsafe_position<EmittedOwner>(box)=owner;
    return EmittedObject(status,stack_bytes,first_factory_frame,main_section,has_main,0,missing,
        owner.sections.data,owner.sections.count,
        owner.relocations.data,owner.relocations.count,
        owner.frames.data,owner.frames.count,
        owner.calls.data,owner.calls.count,
        owner.factories.data,owner.factories.count,
        box);
}

extern "C" void release_emitted_object(address owner) on cpu {
    if(owner==address()){return;}
    EmittedOwner state=unsafe_position<EmittedOwner>(owner);
    arena_free(state.arena);
    free(state.sections.data);
    free(state.relocations.data);
    free(state.frames.data);
    free(state.calls.data);
    free(state.factories.data);
    free(owner);
}

extern "C" EmittedObject emit_native_object(EmitObjectInput input) on cpu {
    DynamicBuffer none=DynamicBuffer(address(),0u64,0u64);
    EmittedOwner owner=EmittedOwner(address(),none,none,none,none,none);
    if(input.application!=0){
        emit_startup_helper(owner);
    }
    BindingForest defs=BindingForest(address(),0u64,0u64,0u64);
    usize def_cap=0u64;
    address bodies=address();
    if(input.function_count!=0u64){
        bodies=realloc(address(),input.function_count*size_of<BodyBinding>());
        if(bodies==address()){abort();}
    }
    u32 stack_bytes=0;
    usize first_factory_frame=0u64;
    usize main_section=0u64;
    u32 has_main=0;
    usize defined_count=input.function_count-usize(input.application);
    usize first_factory=defined_count-input.factory_count;
    usize defined_index=0u64;
    usize index=0u64;
    while(index<input.function_count){
        EmittedFunctionInput func=unsafe_position<EmittedFunctionInput>(
            advance_bytes(input.functions,index*size_of<EmittedFunctionInput>()));
        if(func.function_end>4294967295u64){
            free(defs.nodes);
            free(bodies);
            return finish_object(owner,EmitObjectStatus::FunctionEndOverflow,0,0u64,0u64,0,empty_bytes());
        }
        usize text=owner.sections.count;
        usize frame_index=owner.frames.count;
        address record=arena_alloc(owner.arena,12u64);
        let plan=function_sections(text,u32(func.function_end),1,record);
        push_section(owner,EmittedSection(EmittedSectionKind::InputText,plan.text_flags,index,
            address(),0u64,plan.pdata,plan.xdata,1,1,0,0));
        append_unwind_sections(owner,text,plan,record,EmittedSectionKind::InputXdata,index,address(),0u64);
        EmittedFrameKind fkind=func.entry!=0 ? EmittedFrameKind::Entry : EmittedFrameKind::Defined;
        push_frame(owner,EmittedFrame(fkind,func.stack_bytes,text,index,0u64,0u64));
        unsafe_position<BodyBinding>(advance_bytes(bodies,index*size_of<BodyBinding>()))=BodyBinding(text,frame_index);
        if(func.entry!=0){
            main_section=text;
            has_main=1;
            stack_bytes=func.stack_bytes;
        } else {
            ensure_forest_capacity(defs,def_cap);
            defs.names=insert_binding(defs,defs.names,BindingKey(func.name,empty_bytes()),text,true).root;
            stack_bytes=max(stack_bytes,func.stack_bytes);
            if(defined_index>=first_factory){
                if(defined_index==first_factory){first_factory_frame=frame_index;}
                push_factory(owner,EmittedFactory((defined_index-first_factory)*size_of<u64>(),u16(1),u16(0),0,text));
            }
            defined_index+=1u64;
        }
        index+=1u64;
    }

    array<u8,11> scalars=array<u8,11>(u8(0),u8(1),u8(2),u8(3),u8(4),u8(5),u8(6),u8(7),u8(8),u8(9),u8(10));
    BindingForest helpers=BindingForest(address(),0u64,0u64,0u64);
    usize helper_cap=0u64;
    index=0u64;
    while(index<input.function_count){
        EmittedFunctionInput func=unsafe_position<EmittedFunctionInput>(
            advance_bytes(input.functions,index*size_of<EmittedFunctionInput>()));
        usize r=0u64;
        while(r<func.reloc_count){
            usize global_r=func.reloc_start+r;
            EmittedInputRelocation field=unsafe_position<EmittedInputRelocation>(
                advance_bytes(input.relocations,global_r*size_of<EmittedInputRelocation>()));
            if(field.kind!=NativeTargetKind::Function){
                bool is_print=field.kind==NativeTargetKind::Print;
                BindingKey key=is_print
                    ? BindingKey(BindingBytes(advance_bytes(address_of(scalars[0]),u64(field.scalar)),1u64),empty_bytes())
                    : BindingKey(field.first,field.second);
                u64 root=is_print ? helpers.names : helpers.imports;
                if(helpers.count!=helper_cap || find(helpers,root,key)==0u64){
                    ensure_forest_capacity(helpers,helper_cap);
                    root=insert_binding(helpers,root,key,global_r,false).root;
                    if(is_print){helpers.names=root;} else {helpers.imports=root;}
                }
            }
            r+=1u64;
        }
        index+=1u64;
    }

    u64 at=first(helpers,helpers.names);
    while(at!=0u64){
        BindingNode node=node_at(helpers,at);
        u32 scalar=u32(name_byte(node.key.first,0u64));
        node.value=emit_print_helper(owner,scalar,node.value);
        node_put(helpers,at,node);
        at=next(helpers,at);
    }
    at=first(helpers,helpers.imports);
    while(at!=0u64){
        BindingNode node=node_at(helpers,at);
        node.value=emit_thunk_helper(owner,node.key,input.prefix,input.runtime,node.value);
        node_put(helpers,at,node);
        at=next(helpers,at);
    }

    BindingBytes missing=empty_bytes();
    index=0u64;
    while(index<input.function_count){
        EmittedFunctionInput func=unsafe_position<EmittedFunctionInput>(
            advance_bytes(input.functions,index*size_of<EmittedFunctionInput>()));
        BodyBinding binding=unsafe_position<BodyBinding>(advance_bytes(bodies,index*size_of<BodyBinding>()));
        usize call_start=owner.calls.count;
        usize call_cursor=func.call_start;
        usize call_end=func.call_start+func.call_count;
        EmittedInputCall site=next_direct_call(owner,input.calls,call_end,call_cursor);
        usize r=0u64;
        while(r<func.reloc_count){
            usize global_r=func.reloc_start+r;
            EmittedInputRelocation field=unsafe_position<EmittedInputRelocation>(
                advance_bytes(input.relocations,global_r*size_of<EmittedInputRelocation>()));
            if(site.direct!=0 && site.offset==field.offset){
                push_call(owner,EmittedCall(r,0,0));
                site=next_direct_call(owner,input.calls,call_end,call_cursor);
            }
            if(field.kind==NativeTargetKind::Function){
                u64 found=find(defs,defs.names,BindingKey(field.first,empty_bytes()));
                if(found!=0u64){
                    clear_bound_address(func.code,field.offset);
                    push_relocation(owner,EmittedRelocation(binding.section,field.offset,u16(1),u16(0),
                        EmittedRelocTarget::Section,node_at(defs,found).value,empty_bytes(),empty_bytes()));
                } else if(has_import(input.imports,input.import_count,field.first)){
                    push_relocation(owner,EmittedRelocation(binding.section,field.offset,u16(1),u16(0),
                        EmittedRelocTarget::Symbol,0u64,empty_bytes(),field.first));
                } else if(missing.bytes==address() || bytes_compare(field.first,missing)<i32(0)){
                    missing=field.first;
                }
            } else {
                bool is_print=field.kind==NativeTargetKind::Print;
                BindingKey key=is_print
                    ? BindingKey(BindingBytes(advance_bytes(address_of(scalars[0]),u64(field.scalar)),1u64),empty_bytes())
                    : BindingKey(field.first,field.second);
                u64 root=is_print ? helpers.names : helpers.imports;
                u64 bound_section=node_at(helpers,find(helpers,root,key)).value;
                clear_bound_address(func.code,field.offset);
                push_relocation(owner,EmittedRelocation(binding.section,field.offset,u16(1),u16(0),
                    EmittedRelocTarget::Section,bound_section,empty_bytes(),empty_bytes()));
            }
            r+=1u64;
        }
        address frame_slot=advance_bytes(owner.frames.data,binding.frame*size_of<EmittedFrame>());
        unsafe_position<EmittedFrame>(frame_slot).call_start=call_start;
        unsafe_position<EmittedFrame>(frame_slot).call_count=owner.calls.count-call_start;
        index+=1u64;
    }

    free(helpers.nodes);
    free(defs.nodes);
    free(bodies);
    EmitObjectStatus status=missing.bytes==address() ? EmitObjectStatus::Ready : EmitObjectStatus::MissingFunction;
    return finish_object(owner,status,stack_bytes,first_factory_frame,main_section,has_main,missing);
}
