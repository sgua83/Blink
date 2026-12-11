module bootstrap.resource_factory;
import bootstrap.bindings;
import bootstrap.object_emit;
import bootstrap.unwind;
import bootstrap.x64_tail;
import bootstrap.coff;
import bootstrap.coff_format;
import bootstrap.coff_write;
import blink.windows.native_rows;

address advance(address base,u64 offset) on cpu {
    return unsafe_address(address_bits(base)+offset);
}

extern "C" FactoryInfo own_factory(BindingBytes prefix,u32 types,u32 programs,bool expose_ranges) on cpu {
    let length=prefix.length+10u64;
    let ranges_length=expose_ranges ? prefix.length+7u64 : 0u64;
    let storage=alloc_bytes(length+ranges_length);
    copy_bytes(storage,prefix.bytes,prefix.length);
    array<u8,10> factory="_resources";
    copy_bytes(advance(storage,prefix.length),address_of(factory[0]),10u64);

    BindingBytes ranges=BindingBytes(address(),0u64);
    if(expose_ranges){
        let start=advance(storage,length);
        copy_bytes(start,prefix.bytes,prefix.length);
        array<u8,7> suffix="_ranges";
        copy_bytes(advance(start,prefix.length),address_of(suffix[0]),7u64);
        ranges=BindingBytes(start,ranges_length);
    }
    return FactoryInfo(BindingBytes(storage,prefix.length),FactoryNames(BindingBytes(storage,length),ranges),types,programs);
}

extern "C" void release_factory(FactoryInfo info) on cpu {
    free_bytes(info.names.factory.bytes);
}

u64 write_index(address output,u64 index) on cpu {
    array<u8,20> digits=array<u8,20>(u8(0));
    u32 first=19;
    u64 remaining=index;
    for(i in 0..20){
        first=19-i;
        digits[first]=u8(48u64+remaining%10u64);
        remaining/=10u64;
        if(remaining==0u64){break;}
    }
    u64 length=0u64;
    for(i in first..20){
        unsafe_position<u8>(advance(output,length))=digits[i];
        length+=1u64;
    }
    return length;
}

extern "C" usize write_range_name(BindingBytes prefix,usize index,address output) on cpu {
    array<u8,14> stem="__blink_range_";
    copy_bytes(output,address_of(stem[0]),14u64);
    copy_bytes(advance(output,14u64),prefix.bytes,prefix.length);
    let at=14u64+prefix.length;
    unsafe_position<u8>(advance(output,at))=u8(95);
    return at+1u64+write_index(advance(output,at+1u64),index);
}

extern "C" void emit_module_factory(FactoryInfo info,usize section,u64 bytes,u64 entries,address context,FactoryObject output)
    on cpu requires nonzero(output.section) requires nonzero(output.define) requires nonzero(output.bind) {
    let ranges=section+(entries==0u64 ? 0u64 : 1u64);
    let text=ranges+1u64;
    array<u64,8> storage=array<u64,8>(0u64);
    let code=address_of(storage[0]);
    let image=module_factory_code(bytes,entries,code);
    let plan=function_sections(text,0,0,address());
    array<FactoryRelocation,2> relocations=array<FactoryRelocation,2>(
        FactoryRelocation(image.image_field,section,u16(1)),
        FactoryRelocation(image.ranges_field,ranges,u16(1)));
    array<u8,6> data_name=".rdata";
    let data=BindingBytes(address_of(data_name[0]),6u64);
    output.section(context,FactorySection(data,address(),bytes,address(),0u64,0x40401040,FactorySectionKind::Image));
    if(entries!=0u64){
        let length=entries*size_of<address>();
        output.section(context,FactorySection(data,address(),length,address(),entries,0x40401040,FactorySectionKind::Ranges));
    }
    array<u8,5> code_name=".text";
    output.section(context,FactorySection(BindingBytes(address_of(code_name[0]),5u64),code,image.length,
        address_of(relocations[0]),2u64,plan.text_flags,FactorySectionKind::Code));
    output.define(context,info.names.factory,text,true);
    if(info.names.ranges.length!=0u64){output.define(context,info.names.ranges,ranges,false);}
    output.bind(context,info,text);
}

struct FactoryName {BindingBytes bytes;bool prefixed;bool indexed;u64 index;};

struct WrapperObject {
    BindingBytes prefix;
    address sections;address definitions;address allocations;
    u64 section_count;u64 defined;u64 next;
    address names;address code;address intervals;address relocations;
    u64 relocated;address record;address unwind;address associated;
    BindingBytes completion_target;
    BindingBytes rdata;BindingBytes text;BindingBytes pdata;BindingBytes xdata;
    EntryObject entry;
};

BindingBytes empty_name() on cpu {return BindingBytes(address(),0u64);}

BindingBytes store_literal<const N:u32>(address bytes,array<u8,N> value) on cpu {
    copy_bytes(bytes,address_of(value[0]),u64(N));
    return BindingBytes(bytes,u64(N));
}

BindingBytes own_name(address owner,FactoryName name) on cpu {
    let prefix=unsafe_position<WrapperObject>(owner).prefix;
    let bytes=unsafe_position<WrapperObject>(owner).names;
    u64 length=0u64;
    if(name.prefixed){
        copy_bytes(bytes,prefix.bytes,prefix.length);
        length=prefix.length;
    }
    copy_bytes(advance(bytes,length),name.bytes.bytes,name.bytes.length);
    length+=name.bytes.length;
    if(name.indexed){length+=write_index(advance(bytes,length),name.index);}
    unsafe_position<WrapperObject>(owner).names=advance(bytes,length);
    return BindingBytes(bytes,length);
}

address reserve_wrapper(address owner,u64 capacity,u64 intervals,u64 relocations) on cpu {
    let object=unsafe_position<WrapperObject>(owner);
    let relocation_bytes=(relocations+3u64)*size_of<BindingRelocation>();
    // A wrapper has at most three relocation names and one definition name.
    let names=4u64*(object.prefix.length+24u64+20u64);
    let block=alloc_bytes(relocation_bytes+16u64+24u64+capacity+intervals+names);
    unsafe_position<address>(advance(object.allocations,object.defined*8u64))=block;
    let associated=advance(block,relocation_bytes);
    let record=advance(associated,16u64);
    let unwind=advance(record,12u64);
    let code=advance(unwind,12u64);
    let data=advance(code,capacity);
    unsafe_position<WrapperObject>(owner).relocations=block;
    unsafe_position<WrapperObject>(owner).relocated=0u64;
    unsafe_position<WrapperObject>(owner).associated=associated;
    unsafe_position<WrapperObject>(owner).record=record;
    unsafe_position<WrapperObject>(owner).unwind=unwind;
    unsafe_position<WrapperObject>(owner).code=code;
    unsafe_position<WrapperObject>(owner).intervals=data;
    unsafe_position<WrapperObject>(owner).names=advance(data,intervals);
    return code;
}

extern "C" address reserve_program(address owner,u64 capacity) on cpu {
    return reserve_wrapper(owner,capacity,0u64,2u64);
}

void relocate(address owner,u64 offset,u16 kind,u16 target,u32 value,u64 section,BindingBytes name) on cpu {
    let object=unsafe_position<WrapperObject>(owner);
    let row=advance(object.relocations,object.relocated*size_of<BindingRelocation>());
    unsafe_position<BindingRelocation>(row)=BindingRelocation(offset,kind,target,value,section,name,empty_name());
    unsafe_position<WrapperObject>(owner).relocated=object.relocated+1u64;
}

void patch_name(address owner,u64 offset,FactoryName name) on cpu {
    let name_bytes=own_name(owner,name);
    relocate(owner,offset,u16(4),u16(1),0,0u64,name_bytes);
}

void patch_literal<const N:u32>(address owner,u64 offset,array<u8,N> name,bool prefixed) on cpu {
    patch_name(owner,offset,FactoryName(BindingBytes(address_of(name[0]),u64(N)),prefixed,false,0u64));
}

extern "C" CompletionStorage reserve_completion(address owner,u64 capacity,u64 intervals,u32 fields) on cpu {
    let code=reserve_wrapper(owner,capacity,intervals,u64(fields)*2u64);
    array<u8,20> target="blink_complete_field";
    let name=own_name(owner,FactoryName(BindingBytes(address_of(target[0]),20u64),false,false,0u64));
    unsafe_position<WrapperObject>(owner).completion_target=name;
    return CompletionStorage(code,unsafe_position<WrapperObject>(owner).intervals);
}

extern "C" void relocate_completion(address owner,u64 interval,u64 call,u32 value) on cpu {
    let section=unsafe_position<WrapperObject>(owner).section_count;
    let target=unsafe_position<WrapperObject>(owner).completion_target;
    relocate(owner,interval,u16(4),u16(0),value,section,empty_name());
    relocate(owner,call,u16(4),u16(1),0,0u64,target);
}

void append_section(address owner,BindingBytes name,BindingBytes body,u32 flags,
    address relocations,u64 count,address associated,u64 associated_count) on cpu {
    let object=unsafe_position<WrapperObject>(owner);
    let row=advance(object.sections,object.section_count*size_of<CoffSection>());
    unsafe_position<CoffSection>(row)=CoffSection(name.bytes,name.length,body.length,u64(flags),count,
        0u64,0u64,0u64,relocations,associated,associated_count,0u64,0u64,body.bytes,0u64);
    unsafe_position<WrapperObject>(owner).section_count=object.section_count+1u64;
}

void define_wrapper(address owner,FactoryName name,u64 section) on cpu {
    let text=own_name(owner,name);
    let object=unsafe_position<WrapperObject>(owner);
    let row=advance(object.definitions,object.defined*size_of<BindingDefinition>());
    unsafe_position<BindingDefinition>(row)=BindingDefinition(text,section,0u64,1u64);
    unsafe_position<WrapperObject>(owner).defined=object.defined+1u64;
}

void publish_leaf(address owner,FactoryName name,u64 length) on cpu {
    let object=unsafe_position<WrapperObject>(owner);
    let plan=function_sections(object.section_count,0,0,address());
    append_section(owner,object.text,BindingBytes(object.code,length),plan.text_flags,
        object.relocations,object.relocated,address(),0u64);
    define_wrapper(owner,name,object.section_count);
}

void publish_call(address owner,FactoryName name,ResourceCallCode code,u32 frame,u64 interval_bytes) on cpu {
    let object=unsafe_position<WrapperObject>(owner);
    if(interval_bytes!=0u64){
        append_section(owner,object.rdata,BindingBytes(object.intervals,interval_bytes),0x40401040,
            address(),0u64,address(),0u64);
    }
    let text=unsafe_position<WrapperObject>(owner).section_count;
    let plan=function_sections(text,code.function_end,1,object.record);
    let operation=Operation(u8(code.prolog),u8(0),u16(1),frame);
    let unwind_length=unwind_write(address_of(operation),1u64,u8(code.prolog),object.unwind);
    unsafe_position<u64>(object.associated)=plan.pdata;
    unsafe_position<u64>(advance(object.associated,8u64))=plan.xdata;
    append_section(owner,object.text,BindingBytes(object.code,code.length),plan.text_flags,
        object.relocations,object.relocated,object.associated,2u64);
    let runtime_relocations=advance(object.relocations,object.relocated*size_of<BindingRelocation>());
    let fields=plan.fields;
    let kind=u16(fields.relocation);
    relocate(owner,u64(fields.begin),kind,u16(0),0,text,empty_name());
    relocate(owner,u64(fields.end),kind,u16(0),0,text,empty_name());
    relocate(owner,u64(fields.unwind),kind,u16(0),0,plan.xdata,empty_name());
    append_section(owner,object.pdata,BindingBytes(object.record,12u64),plan.unwind_flags,
        runtime_relocations,3u64,address(),0u64);
    append_section(owner,object.xdata,BindingBytes(object.unwind,unwind_length),plan.unwind_flags,
        address(),0u64,address(),0u64);
    define_wrapper(owner,name,text);
}

void create_frame(address owner) on cpu {
    let code=frame_create_code(reserve_wrapper(owner,32u64,0u64,3u64));
    patch_literal(owner,code.factory_field,"__blink_module_factories",false);
    patch_literal(owner,code.count_field,"__blink_module_count",false);
    patch_literal(owner,code.target_field,"blink_create_frame",false);
    array<u8,12> name="blink_create";
    publish_leaf(owner,FactoryName(BindingBytes(address_of(name[0]),12u64),false,false,0u64),code.length);
}

void allocation_wrappers(address owner,u32 count) on cpu {
    array<u8,10> name="_allocate_";
    for(index in 0..count){
        let code=resource_allocate_code(index,reserve_wrapper(owner,32u64,0u64,2u64));
        patch_literal(owner,code.base_field,"_type_base",true);
        patch_literal(owner,code.target_field,"blink_allocate",false);
        publish_leaf(owner,FactoryName(BindingBytes(address_of(name[0]),10u64),true,true,u64(index)),code.length);
    }
}

void task_wrapper(address owner) on cpu {
    let code=task_start_code(reserve_wrapper(owner,32u64,0u64,2u64));
    patch_literal(owner,code.base_field,"_type_base",true);
    patch_literal(owner,code.target_field,"blink_task_start",false);
    array<u8,11> name="_task_start";
    publish_leaf(owner,FactoryName(BindingBytes(address_of(name[0]),11u64),true,false,0u64),code.length);
}

BindingDefinition definition_at(address owner,u64 index) on cpu {
    let rows=unsafe_position<WrapperObject>(owner).definitions;
    return unsafe_position<BindingDefinition>(advance(rows,index*size_of<BindingDefinition>()));
}

extern "C" BindingDefinition next_definition(address owner) on cpu {
    let index=unsafe_position<WrapperObject>(owner).next;
    unsafe_position<WrapperObject>(owner).next=index+1u64;
    return definition_at(owner,index);
}

extern "C" void write_wrappers(address owner,CoffPlan plan) on cpu {
    let entry=write_entry_object(plan);
    unsafe_position<WrapperObject>(owner).entry=entry;
}

struct PackedExports {
    address data;
    u64 length;
    u64 count;
};

void pack_u32_le(address dst, u32 v) on cpu {
    unsafe_position<u8>(dst) = u8(v & 255);
    unsafe_position<u8>(advance(dst, 1u64)) = u8((v >> 8) & 255);
    unsafe_position<u8>(advance(dst, 2u64)) = u8((v >> 16) & 255);
    unsafe_position<u8>(advance(dst, 3u64)) = u8((v >> 24) & 255);
}

void pack_export_item(inout PackedExports out, BindingBytes name, bool write) on cpu {
    if (write) {
        pack_u32_le(advance(out.data, out.length), u32(name.length));
        if (name.length > 0u64) {
            copy_bytes(advance(out.data, out.length + 4u64), name.bytes, name.length);
        }
    }
    out.length += 4u64 + name.length;
    out.count += 1u64;
}

void pack_literal<const N:u32>(inout PackedExports out, array<u8,N> name, bool write) on cpu {
    pack_export_item(out, BindingBytes(address_of(name[0]), u64(N)), write);
}

void collect_wrapper_exports(WrapperInput input, address owner, inout PackedExports out, bool write) on cpu {
    if(input.root!=0){
        pack_literal(out,"blink_destroy",write);
        pack_literal(out,"blink_release",write);
        pack_literal(out,"blink_upload",write);
        pack_literal(out,"blink_download",write);
        pack_literal(out,"blink_address",write);
        pack_literal(out,"blink_storage_address",write);
        pack_literal(out,"blink_allocate",write);
        pack_literal(out,"blink_resize",write);
        pack_literal(out,"blink_run",write);
        pack_literal(out,"blink_complete_field",write);
        pack_literal(out,"blink_error_message",write);
        pack_literal(out,"blink_error_destroy",write);
        pack_literal(out,"blink_error_join",write);
        pack_literal(out,"blink_error_consume",write);
        pack_literal(out,"blink_error_consumed",write);
        pack_literal(out,"blink_task_start",write);
        pack_literal(out,"blink_task_submit",write);
        pack_literal(out,"blink_task_wait",write);
        pack_literal(out,"blink_application_failed",write);
    }
    let allocate=input.root==0 ? 0u64 : 1u64;
    let task=allocate+u64(input.types);
    let run=task+u64(input.tasks);
    u64 index=allocate;
    while(index<task){
        pack_export_item(out,definition_at(owner,index).name,write);
        index+=1u64;
    }
    index=run;
    let end=run+input.programs+input.completions;
    while(index<end){
        pack_export_item(out,definition_at(owner,index).name,write);
        index+=1u64;
    }
    if(input.root!=0){
        pack_export_item(out,definition_at(owner,0u64).name,write);
        pack_literal(out,"blink_application_error",write);
    }
    if(input.tasks!=0){pack_export_item(out,definition_at(owner,task).name,write);}
    pack_export_item(out,input.factory,write);
}

PackedExports pack_wrapper_exports(WrapperInput input, address owner) on cpu {
    PackedExports out = PackedExports(address(), 0u64, 0u64);
    collect_wrapper_exports(input, owner, out, false);
    if (out.length == 0u64) { return out; }
    address buf = alloc_bytes(out.length);
    out = PackedExports(buf, 0u64, 0u64);
    collect_wrapper_exports(input, owner, out, true);
    return out;
}

WrapperStatus generate_wrappers(WrapperInput input, address programs, address completion_counts, address completion_fields, address owner, Host ir) on cpu
    requires nonzero(ir.inspect) {
    if(input.root!=0){create_frame(owner);}
    allocation_wrappers(owner,input.types);
    if(input.tasks!=0){task_wrapper(owner);}

    array<u8,5> run_name="_run_";
    u64 index=0u64;
    while(index<input.programs){
        let call=unsafe_position<ProgramCallInput>(advance(programs,index*size_of<ProgramCallInput>()));
        let image=emit_program_call(call,ProgramCallHost(ir,owner,c_function(reserve_program)));
        if(image.status==ResourceCallStatus::NumberRange){return WrapperStatus::NumberRange;}
        if(image.status==ResourceCallStatus::StackRange){return WrapperStatus::ProgramStack;}
        patch_literal(owner,image.base_field,"_program_base",true);
        patch_literal(owner,image.call_field,"blink_run",false);
        publish_call(owner,FactoryName(BindingBytes(address_of(run_name[0]),5u64),true,true,index),
            image.code,image.frame,0u64);
        index+=1u64;
    }

    array<u8,10> complete_name="_complete_";
    let completion=CompletionHost(owner,c_function(reserve_completion),c_function(relocate_completion));
    u64 field_cursor=0u64;
    index=0u64;
    while(index<input.completions){
        let group_count=unsafe_position<usize>(advance(completion_counts,index*size_of<usize>()));
        if(group_count>4294967295u64){return WrapperStatus::NumberRange;}
        let group_ptr=group_count==0u64 ? address() : advance(completion_fields,field_cursor*size_of<CompletionField>());
        field_cursor+=group_count;
        let image=emit_completion(group_ptr,u32(group_count),completion);
        if(image.status==ResourceCallStatus::NumberRange){return WrapperStatus::NumberRange;}
        if(image.status==ResourceCallStatus::StackRange){return WrapperStatus::CompletionStack;}
        publish_call(owner,FactoryName(BindingBytes(address_of(complete_name[0]),10u64),true,true,index),
            image.code,image.frame,image.interval_bytes);
        index+=1u64;
    }
    return WrapperStatus::Complete;
}

extern "C" WrapperResult encode_wrappers(
    WrapperInput input, address programs, address completion_counts, address completion_fields, Host ir
) on cpu requires nonzero(ir.inspect) {
    let leaves=u64(input.root)+u64(input.types)+u64(input.tasks);
    let count=leaves+input.programs+input.completions;
    let sections=leaves+3u64*input.programs+4u64*input.completions;
    let section_bytes=sections*size_of<CoffSection>();
    let definition_bytes=count*size_of<BindingDefinition>();
    let owner=alloc_zeroed(size_of<WrapperObject>()+section_bytes+definition_bytes+8u64*count+23u64);
    let section_rows=advance(owner,size_of<WrapperObject>());
    let definitions=advance(section_rows,section_bytes);
    let blocks=advance(definitions,definition_bytes);
    let names=advance(blocks,8u64*count);
    unsafe_position<WrapperObject>(owner).prefix=input.prefix;
    unsafe_position<WrapperObject>(owner).sections=section_rows;
    unsafe_position<WrapperObject>(owner).definitions=definitions;
    unsafe_position<WrapperObject>(owner).allocations=blocks;
    unsafe_position<WrapperObject>(owner).rdata=store_literal(names,".rdata");
    unsafe_position<WrapperObject>(owner).text=store_literal(advance(names,6u64),".text");
    unsafe_position<WrapperObject>(owner).pdata=store_literal(advance(names,11u64),".pdata");
    unsafe_position<WrapperObject>(owner).xdata=store_literal(advance(names,17u64),".xdata");
    let status=generate_wrappers(input,programs,completion_counts,completion_fields,owner,ir);
    u32 coff=0;
    PackedExports packed=PackedExports(address(),0u64,0u64);
    if(status==WrapperStatus::Complete){
        let object=unsafe_position<WrapperObject>(owner);
        let rows=CoffSource(input.prefix,section_rows,object.section_count,object.section_count,
            object.defined,cfn<CoffSection,address>(),c_function(next_definition),cfn<BindingRelocation,address,u64>());
        coff=with_output(rows,CoffWork(owner,c_function(write_wrappers),address()));
        if(coff==0 && unsafe_position<WrapperObject>(owner).entry.error==0){
            packed=pack_wrapper_exports(input,owner);
        }
    }
    let entry=unsafe_position<WrapperObject>(owner).entry;
    u64 index=0u64;
    while(index<count){
        free_bytes(unsafe_position<address>(advance(blocks,index*8u64)));
        index+=1u64;
    }
    free_bytes(owner);
    return WrapperResult(EntryArchive(entry,packed.data,packed.length,packed.count),u32(status),coff);
}

usize copy_err(address out, usize cap, address src, usize len) on cpu {
    let n = len < cap ? len : cap;
    if (n > 0u64) { copy_bytes(out, src, n); }
    return n;
}

extern "C" usize format_wrapper_error(u32 status, address out, usize cap) on cpu {
    if (status == 1) { array<u8, 47> msg = "out of range integral type conversion attempted"; return copy_err(out, cap, address_of(msg[0]), 47u64); }
    if (status == 2) { array<u8, 61> msg = "应用程序包装超出 Windows x64 栈位移或代码范围"; return copy_err(out, cap, address_of(msg[0]), 61u64); }
    if (status == 3) { array<u8, 61> msg = "应用完成包装超出 Windows x64 栈位移或代码范围"; return copy_err(out, cap, address_of(msg[0]), 61u64); }
    return 0u64;
}
