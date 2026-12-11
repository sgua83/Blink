module bootstrap.dll_output;
import codec.layout;
import codec.type_layout;
import bootstrap.type_layout;
import bootstrap.object_emit;
import bootstrap.unwind;
import bootstrap.x64_tail;
import bootstrap.coff;
import bootstrap.coff_format;
import bootstrap.coff_write;
import bootstrap.bindings;
import blink.windows.native_rows;

LayoutText absent_text() on cpu { return LayoutText(address(),0u64); }

address advance_text(address bytes,usize index) on cpu {
    return unsafe_address(address_bits(bytes)+index);
}

struct DllArgument { address ty; LayoutText name; u32 size; u32 count; bool fixed_count; bool writes; };

DllArgument dataset_at(InterfaceHost host,usize index) on cpu
    requires nonzero(host.values.buffer) requires nonzero(host.layout.shape) {
    let buffer=host.values.buffer(host.source,index);
    let size=host.layout.shape(buffer.element).size;
    return DllArgument(buffer.element,buffer.name,size,buffer.count,buffer.count_present!=0,buffer.access>=2);
}

DllArgument uniform_at(InterfaceHost host,usize index) on cpu
    requires nonzero(host.values.uniform) requires nonzero(host.layout.shape) {
    let uniform=host.values.uniform(host.source,index);
    let size=host.layout.shape(uniform.value).size;
    return DllArgument(uniform.value,uniform.name,size,0,false,false);
}

bool plain_value(address ty,TypeHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) {
    return contains(ty,Property::Resources,host)==0 && contains(ty,Property::Views,host)==0;
}

u8 byte_at(LayoutText value,usize index) on cpu {
    return unsafe_position<u8>(advance_text(value.bytes,index));
}

void text<const N:u32>(LayoutOutput out,array<u8,N> value) on cpu requires nonzero(out.append) {
    out.append(out.context,address_of(value[0]),usize(N));
}

void decimal(LayoutOutput out, u64 value) on cpu requires nonzero(out.append) {
    array<u8,20> digits = array<u8,20>(u8(0));
    u32 start = 19;
    u64 remaining = value;
    for (index in 0..20) {
        start = 19 - index;
        digits[start] = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
        if (remaining == 0u64) { break; }
    }
    out.append(out.context, address_of(digits[start]), u64(20 - start));
}

void constant_name(LayoutOutput out,LayoutText source) on cpu requires nonzero(out.append) {
    array<u8,16> hex="0123456789ABCDEF";
    array<u8,3> encoded;
    usize at=0u64;
    while(at<source.length){
        let byte=byte_at(source,at);
        if(byte>=u8(97) && byte<=u8(121)){
            encoded[0]=byte-u8(32);
            out.append(out.context,address_of(encoded[0]),1u64);
        } else if(byte>=u8(48) && byte<=u8(57)){
            encoded[0]=byte;
            out.append(out.context,address_of(encoded[0]),1u64);
        } else {
            encoded[0]=u8(90);
            encoded[1]=hex[u32(byte>>u8(4))];
            encoded[2]=hex[u32(byte&u8(15))];
            out.append(out.context,address_of(encoded[0]),3u64);
        }
        at+=1u64;
    }
}

void append_const(DllLayoutHost host,LayoutText prefix,DllArgument row) on cpu
    requires nonzero(host.c.append) requires nonzero(host.rust.append) {
    text(host.c,"#define ");
    constant_name(host.c,prefix);
    text(host.c,"_");
    constant_name(host.c,row.name);
    text(host.c,"_COUNT ");
    decimal(host.c,u64(row.count));
    text(host.c,"u\n");
    text(host.rust,"pub const ");
    constant_name(host.rust,row.name);
    text(host.rust,"_COUNT: usize = ");
    decimal(host.rust,u64(row.count));
    text(host.rust,";\n");
}

LayoutText type_name(LayoutText prefix,DllArgument row,bool uniform) on cpu {
    array<u8,6> data="_data_";
    array<u8,9> parameter="_uniform_";
    let join=uniform ? LayoutText(address_of(parameter[0]),9u64) : LayoutText(address_of(data[0]),6u64);
    let length=prefix.length+join.length+row.name.length;
    let buffer=alloc_bytes(length);
    copy_bytes(buffer,prefix.bytes,prefix.length);
    copy_bytes(advance_text(buffer,prefix.length),join.bytes,join.length);
    copy_bytes(advance_text(buffer,prefix.length+join.length),row.name.bytes,row.name.length);
    return LayoutText(buffer,length);
}

LayoutText append_layout(DllLayoutHost host,LayoutText prefix,DllArgument row,bool uniform) on cpu
    requires nonzero(host.c.append) requires nonzero(host.rust.append)
    requires nonzero(host.shape) requires nonzero(host.field) {
    let name=type_name(prefix,row,uniform);
    let invalid=dll_write_layout(row.ty,name,host);
    free_bytes(name.bytes);
    return invalid;
}

enum ParameterForm:u32 { C=0; Rust=1; Call=2; Safe=3; SafeCall=4; };

void write_type(LayoutOutput out,LayoutText prefix,LayoutText name,bool uniform) on cpu
    requires nonzero(out.append) {
    out.append(out.context,prefix.bytes,prefix.length);
    if(uniform){text(out,"_uniform_");} else {text(out,"_data_");}
    out.append(out.context,name.bytes,name.length);
}

void write_param(LayoutOutput out,LayoutText name,bool uniform) on cpu requires nonzero(out.append) {
    if(uniform){text(out,"param_");} else {text(out,"data_");}
    out.append(out.context,name.bytes,name.length);
}

void write_pointer(LayoutOutput out,LayoutText prefix,DllArgument row,bool uniform,ParameterForm form) on cpu
    requires nonzero(out.append) {
    let mutable=row.writes;
    if(form==ParameterForm::C){
        if(!mutable){text(out,"const ");}
        write_type(out,prefix,row.name,uniform);
        text(out," *");
        write_param(out,row.name,uniform);
    } else {
        write_param(out,row.name,uniform);
        if(form==ParameterForm::Rust){
            if(mutable){text(out,": *mut ");} else {text(out,": *const ");}
            write_type(out,prefix,row.name,uniform);
        } else if(form==ParameterForm::Safe){
            if(uniform){
                text(out,": &");
                write_type(out,prefix,row.name,true);
            } else {
                if(mutable){text(out,": &mut [");} else {text(out,": &[");}
                write_type(out,prefix,row.name,false);
                text(out,"]");
            }
        } else if(form==ParameterForm::SafeCall && !uniform){
            if(mutable){text(out,".as_mut_ptr()");} else {text(out,".as_ptr()");}
        }
    }
}

void write_count(LayoutOutput out,DllArgument row,ParameterForm form) on cpu requires nonzero(out.append) {
    if(form==ParameterForm::SafeCall && row.size!=0){
        text(out,"u32::try_from(data_");
        out.append(out.context,row.name.bytes,row.name.length);
        text(out,".len()).map_err(|e| e.to_string())?");
    } else {
        if(form==ParameterForm::C){text(out,"uint32_t ");}
        text(out,"count_");
        out.append(out.context,row.name.bytes,row.name.length);
        if(form==ParameterForm::Rust || form==ParameterForm::Safe){text(out,": u32");}
    }
}

void parameters(LayoutOutput out,InterfaceInput input,InterfaceHost host,ParameterForm form) on cpu
    requires nonzero(out.append) requires nonzero(host.layout.shape)
    requires nonzero(host.values.buffer) requires nonzero(host.values.uniform) {
    usize index=0u64;
    while(index<input.datasets){
        let argument=dataset_at(host,index);
        if(index!=0u64){text(out,", ");}
        if(argument.size!=0){
            write_pointer(out,input.prefix,argument,false,form);
            if(form==ParameterForm::Safe){
                index+=1u64;
                continue;
            }
            text(out,", ");
        }
        write_count(out,argument,form);
        index+=1u64;
    }
    bool comma=input.datasets!=0u64;
    index=0u64;
    while(index<input.uniforms){
        let argument=uniform_at(host,index);
        if(argument.size!=0){
            if(comma){text(out,", ");}
            write_pointer(out,input.prefix,argument,true,form);
            comma=true;
        }
        index+=1u64;
    }
}

bool key_is<const N:u32>(LayoutText key, array<u8,N> pattern) on cpu {
    if(key.length!=usize(N)){return false;}
    for(index in 0..N){if(byte_at(key,usize(index))!=pattern[index]){return false;}}
    return true;
}

void render(LayoutOutput out,LayoutText template,InterfaceInput input,InterfaceHost host,usize uniforms) on cpu
    requires nonzero(out.append) requires nonzero(host.layout.shape)
    requires nonzero(host.values.buffer) requires nonzero(host.values.uniform) {
    usize start=0u64;
    usize at=0u64;
    while(at<template.length){
        if(byte_at(template,at)!=u8(64)){at+=1u64;continue;}
        let tag_start=at;
        at+=1u64;
        let key_start=at;
        while(at<template.length && byte_at(template,at)!=u8(64)){at+=1u64;}
        if(at==template.length){break;}
        let key=LayoutText(advance_text(template.bytes,key_start),at-key_start);
        if(tag_start!=start){out.append(out.context,advance_text(template.bytes,start),tag_start-start);}
        if(key_is(key,"PREFIX")){out.append(out.context,input.prefix.bytes,input.prefix.length);}
        else if(key_is(key,"COMMA")){if(input.datasets!=0u64 || uniforms!=0u64){text(out,", ");}}
        else if(key_is(key,"C_PARAMS")){parameters(out,input,host,ParameterForm::C);}
        else if(key_is(key,"R_PARAMS")){parameters(out,input,host,ParameterForm::Rust);}
        else if(key_is(key,"ARGS")){parameters(out,input,host,ParameterForm::Call);}
        else if(key_is(key,"SAFE_PARAMS")){parameters(out,input,host,ParameterForm::Safe);}
        else if(key_is(key,"SAFE_ARGS")){parameters(out,input,host,ParameterForm::SafeCall);}
        else if(!key_is(key,"TYPES")){out.append(out.context,advance_text(template.bytes,tag_start),at-tag_start+1u64);}
        at+=1u64;
        start=at;
    }
    if(start<template.length){out.append(out.context,advance_text(template.bytes,start),template.length-start);}
}

InterfaceResult write_interface(InterfaceInput input,InterfaceHost host) on cpu
    requires nonzero(host.layout.c.append) requires nonzero(host.layout.rust.append)
    requires nonzero(host.layout.shape) requires nonzero(host.layout.field)
    requires nonzero(host.values.buffer) requires nonzero(host.values.uniform)
    requires nonzero(host.types.inspect) requires nonzero(host.types.child) {
    let empty=absent_text();
    if(input.extra_resources!=0){return InterfaceResult(0u64,empty,InterfaceStatus::Resource);}
    usize index=0u64;
    while(index<input.datasets){
        if(!plain_value(host.values.buffer(host.source,index).element,host.types)){return InterfaceResult(0u64,empty,InterfaceStatus::Resource);}
        index+=1u64;
    }
    index=0u64;
    while(index<input.uniforms){
        if(!plain_value(host.values.uniform(host.source,index).value,host.types)){return InterfaceResult(0u64,empty,InterfaceStatus::Resource);}
        index+=1u64;
    }
    text(host.layout.c,"/* Generated by bc. Windows x64 C ABI. Do not edit. */\n#ifndef ");
    constant_name(host.layout.c,input.prefix);
    text(host.layout.c,"_BLINK_H\n#define ");
    constant_name(host.layout.c,input.prefix);
    text(host.layout.c,"_BLINK_H\n#include <stdint.h>\n#include <stddef.h>\n");
    text(host.layout.rust,"// Generated by bc. Do not edit.\n");
    index=0u64;
    while(index<input.datasets){
        let row=dataset_at(host,index);
        if(!dll_identifier(row.name)){return InterfaceResult(0u64,row.name,InterfaceStatus::Identifier);}
        if(row.fixed_count){append_const(host.layout,input.prefix,row);}
        unsafe_position<u8>(advance_text(host.dataset_flags,index))=row.size==0 ? u8(0) : u8(1);
        if(row.size!=0){
            let invalid=append_layout(host.layout,input.prefix,row,false);
            if(address_bits(invalid.bytes)!=0u64){return InterfaceResult(0u64,invalid,InterfaceStatus::Identifier);}
        }
        index+=1u64;
    }
    usize uniforms=0u64;
    index=0u64;
    while(index<input.uniforms){
        let row=uniform_at(host,index);
        if(row.size!=0){
            if(!dll_identifier(row.name)){return InterfaceResult(0u64,row.name,InterfaceStatus::Identifier);}
            let invalid=append_layout(host.layout,input.prefix,row,true);
            if(address_bits(invalid.bytes)!=0u64){return InterfaceResult(0u64,invalid,InterfaceStatus::Identifier);}
            uniforms+=1u64;
        }
        index+=1u64;
    }
    render(host.layout.c,input.c_template,input,host,uniforms);
    render(host.layout.rust,input.rust_template,input,host,uniforms);
    return InterfaceResult(uniforms,empty,InterfaceStatus::Complete);
}

struct DllEntryInput {
    LayoutText prefix;
    LayoutText cpu;
    LayoutText gpu;
    LayoutText range_table;
    LayoutText factory;
    address functions;
    cfn<LayoutText,address,usize> function_name;
    usize function_count;
    address dataset_flags;
    usize datasets;
    u32 uniforms;
};
struct DllPackedExports {
    address data;
    u64 length;
    u64 count;
};
struct DllObject {
    LayoutText prefix;
    address sections;
    address definitions;
    u64 count;
    u64 defined;
    u64 next;
    address relocations;
    address associated;
    address data;
    LayoutText rdata;
    LayoutText text;
    LayoutText pdata;
    LayoutText xdata;
    EntryObject entry;
};

struct DllSymbols {
    LayoutText create;
    LayoutText run;
    LayoutText destroy;
    LayoutText host;
    LayoutText factories;
    LayoutText count;
};

address entry_data(address owner,u64 length) on cpu {
    let data=unsafe_position<DllObject>(owner).data;
    unsafe_position<DllObject>(owner).data=advance_text(data,length);
    return data;
}

LayoutText entry_name<const N:u32>(address owner,array<u8,N> value) on cpu {
    let bytes=entry_data(owner,u64(N));
    copy_bytes(bytes,address_of(value[0]),u64(N));
    return LayoutText(bytes,u64(N));
}

address entry_relocations(address owner,u64 count) on cpu {
    let rows=unsafe_position<DllObject>(owner).relocations;
    unsafe_position<DllObject>(owner).relocations=advance_text(rows,count*size_of<BindingRelocation>());
    return rows;
}

void entry_relocation(address rows,u64 index,u64 offset,u16 kind,u64 section,LayoutText symbol) on cpu {
    let name=BindingBytes(symbol.bytes,symbol.length);
    let empty=BindingBytes(address(),0u64);
    let target=symbol.bytes==address() ? u16(0) : u16(1);
    unsafe_position<BindingRelocation>(advance_text(rows,index*size_of<BindingRelocation>()))=
        BindingRelocation(offset,kind,target,0,section,name,empty);
}

u64 entry_section(address owner,LayoutText name,LayoutText body,u32 flags,address relocations,u64 count) on cpu {
    let object=unsafe_position<DllObject>(owner);
    let section=advance_text(object.sections,object.count*size_of<CoffSection>());
    unsafe_position<CoffSection>(section)=CoffSection(name.bytes,name.length,body.length,u64(flags),count,
        0u64,0u64,0u64,relocations,address(),0u64,0u64,0u64,body.bytes,0u64);
    unsafe_position<DllObject>(owner).count=object.count+1u64;
    return object.count;
}

void entry_definition(address owner,LayoutText suffix,u64 section) on cpu {
    let prefix=unsafe_position<DllObject>(owner).prefix;
    let length=prefix.length+suffix.length;
    let name=entry_data(owner,length);
    copy_bytes(name,prefix.bytes,prefix.length);
    copy_bytes(advance_text(name,prefix.length),suffix.bytes,suffix.length);
    let index=unsafe_position<DllObject>(owner).defined;
    let rows=unsafe_position<DllObject>(owner).definitions;
    unsafe_position<BindingDefinition>(advance_text(rows,index*size_of<BindingDefinition>()))=
        BindingDefinition(BindingBytes(name,length),section,0u64,1u64);
    unsafe_position<DllObject>(owner).defined=index+1u64;
}

u64 entry_image(address owner,DllEntryInput input,LayoutText image,bool cpu) on cpu
    requires nonzero(input.function_name) {
    let empty=absent_text();
    let rdata=unsafe_position<DllObject>(owner).rdata;
    u64 table=0u64;
    let function_at=input.function_name;
    if(cpu && input.range_table.bytes==address() && input.function_count!=0u64) {
        let rows=entry_relocations(owner,input.function_count);
        u64 index=0u64;
        while(index<input.function_count){
            let name=function_at(input.functions,index);
            entry_relocation(rows,index,index*size_of<address>(),u16(1),0u64,name);
            index+=1u64;
        }
        table=entry_section(owner,rdata,LayoutText(address(),input.function_count*size_of<address>()),0x40401040,rows,input.function_count);
    }
    let bytes=entry_section(owner,rdata,image,0x40401040,address(),0u64);
    let descriptor=entry_data(owner,size_of<NativeImageDescriptor>());
    unsafe_position<NativeImageDescriptor>(descriptor)=NativeImageDescriptor(address(),image.length,address(),
        cpu ? input.function_count : 0u64);
    let rows=entry_relocations(owner,cpu ? 2u64 : 1u64);
    entry_relocation(rows,0u64,IMAGE_DATA,u16(1),bytes,empty);
    if(cpu){
        entry_relocation(rows,1u64,IMAGE_CODE,u16(1),table,input.range_table);
    }
    return entry_section(owner,rdata,LayoutText(descriptor,size_of<NativeImageDescriptor>()),0x40401040,rows,cpu ? 2u64 : 1u64);
}

void entry_call(address owner,LayoutText name,address body,LibraryEntryCode code,address relocations,u64 count) on cpu {
    let object=unsafe_position<DllObject>(owner);
    let unwind=entry_data(owner,12u64);
    let record=entry_data(owner,12u64);
    let operation=Operation(u8(code.prolog),u8(0),u16(1),code.frame);
    let length=unwind_write(address_of(operation),1u64,u8(code.prolog),unwind);
    let plan=function_sections(object.count,code.function_end,1,record);
    let text=entry_section(owner,object.text,LayoutText(body,code.length),plan.text_flags,relocations,count);
    let fields=plan.fields;
    let rows=entry_relocations(owner,3u64);
    let empty=absent_text();
    entry_relocation(rows,0u64,u64(fields.begin),u16(fields.relocation),text,empty);
    entry_relocation(rows,1u64,u64(fields.end),u16(fields.relocation),text,empty);
    entry_relocation(rows,2u64,u64(fields.unwind),u16(fields.relocation),plan.xdata,empty);
    entry_section(owner,object.pdata,LayoutText(record,12u64),plan.unwind_flags,rows,3u64);
    entry_section(owner,object.xdata,LayoutText(unwind,length),plan.unwind_flags,address(),0u64);
    let associated=unsafe_position<DllObject>(owner).associated;
    unsafe_position<u64>(associated)=plan.pdata;
    unsafe_position<u64>(advance_text(associated,8u64))=plan.xdata;
    unsafe_position<DllObject>(owner).associated=advance_text(associated,16u64);
    let section=advance_text(object.sections,text*size_of<CoffSection>());
    unsafe_position<CoffSection>(section).associated=associated;
    unsafe_position<CoffSection>(section).associated_count=2u64;
    entry_definition(owner,name,text);
}

void entry_code(address owner,DllEntryInput input,LibraryRunLayout layout,DllSymbols symbols) on cpu
    requires nonzero(input.function_name) {
    let empty=absent_text();
    let has_cpu=input.cpu.bytes!=address();
    let has_gpu=input.gpu.bytes!=address();
    let factories=input.range_table.bytes!=address();
    u64 cpu=0u64;
    u64 gpu=0u64;
    if(has_cpu){cpu=entry_image(owner,input,input.cpu,true);}
    if(has_gpu){gpu=entry_image(owner,input,input.gpu,false);}
    let create_data=entry_data(owner,128u64);
    let create=library_create_code(u32(has_cpu),u32(has_gpu),u32(factories),create_data);
    let create_count=2u64+u64(has_cpu)+u64(has_gpu)+2u64*u64(factories);
    let rows=entry_relocations(owner,create_count);
    entry_relocation(rows,0u64,create.entry.call,u16(4),0u64,symbols.create);
    entry_relocation(rows,1u64,create.entry.host,u16(4),0u64,symbols.host);
    u64 used=2u64;
    if(has_cpu){
        entry_relocation(rows,used,create.cpu,u16(4),cpu,empty);
        used+=1u64;
    }
    if(has_gpu){
        entry_relocation(rows,used,create.gpu,u16(4),gpu,empty);
        used+=1u64;
    }
    if(factories){
        entry_relocation(rows,used,create.factories,u16(4),0u64,symbols.factories);
        entry_relocation(rows,used+1u64,create.count,u16(4),0u64,symbols.count);
    }
    array<u8,7> create_suffix="_create";
    entry_call(owner,LayoutText(address_of(create_suffix[0]),7u64),create_data,create.entry,rows,create_count);

    let run_data=entry_data(owner,layout.capacity);
    let run=library_run_code(layout,input.dataset_flags,u32(input.datasets),input.uniforms,run_data);
    let run_rows=entry_relocations(owner,2u64);
    entry_relocation(run_rows,0u64,run.call,u16(4),0u64,symbols.run);
    entry_relocation(run_rows,1u64,run.host,u16(4),0u64,symbols.host);
    array<u8,4> run_suffix="_run";
    entry_call(owner,LayoutText(address_of(run_suffix[0]),4u64),run_data,run,run_rows,2u64);

    let destroy_data=entry_data(owner,128u64);
    let destroy=library_destroy_code(destroy_data);
    let destroy_rows=entry_relocations(owner,2u64);
    entry_relocation(destroy_rows,0u64,destroy.call,u16(4),0u64,symbols.destroy);
    entry_relocation(destroy_rows,1u64,destroy.host,u16(4),0u64,symbols.host);
    let object=unsafe_position<DllObject>(owner);
    let plan=function_sections(object.count,0,0,address());
    let section=entry_section(owner,object.text,LayoutText(destroy_data,destroy.length),plan.text_flags,destroy_rows,2u64);
    array<u8,8> destroy_suffix="_destroy";
    entry_definition(owner,LayoutText(address_of(destroy_suffix[0]),8u64),section);
}

BindingDefinition entry_definition_at(address owner,u64 index) on cpu {
    let definitions=unsafe_position<DllObject>(owner).definitions;
    return unsafe_position<BindingDefinition>(advance_text(definitions,index*size_of<BindingDefinition>()));
}

extern "C" BindingDefinition next_dll_definition(address owner) on cpu {
    let index=unsafe_position<DllObject>(owner).next;
    unsafe_position<DllObject>(owner).next=index+1u64;
    return entry_definition_at(owner,index);
}

extern "C" void write_dll_entry(address owner,CoffPlan plan) on cpu {
    let result=write_entry_object(plan);
    unsafe_position<DllObject>(owner).entry=result;
}

LayoutText dll_export(address owner,u64 index) on cpu {
    let name=entry_definition_at(owner,index).name;
    return LayoutText(name.bytes,name.length);
}

void pack_dll_u32_le(address dst, u32 v) on cpu {
    unsafe_position<u8>(dst) = u8(v & 255);
    unsafe_position<u8>(advance_text(dst, 1u64)) = u8((v >> 8) & 255);
    unsafe_position<u8>(advance_text(dst, 2u64)) = u8((v >> 16) & 255);
    unsafe_position<u8>(advance_text(dst, 3u64)) = u8((v >> 24) & 255);
}

void pack_dll_item(inout DllPackedExports out, LayoutText name, bool write) on cpu {
    if (write) {
        pack_dll_u32_le(advance_text(out.data, out.length), u32(name.length));
        if (name.length > 0u64) {
            copy_bytes(advance_text(out.data, out.length + 4u64), name.bytes, name.length);
        }
    }
    out.length += 4u64 + name.length;
    out.count += 1u64;
}

void collect_dll_exports(address owner, LayoutText factory, inout DllPackedExports out, bool write) on cpu {
    pack_dll_item(out, dll_export(owner, 0u64), write);
    pack_dll_item(out, dll_export(owner, 1u64), write);
    pack_dll_item(out, dll_export(owner, 2u64), write);
    if (factory.bytes != address()) { pack_dll_item(out, factory, write); }
}

DllPackedExports pack_dll_exports(address owner, LayoutText factory) on cpu {
    DllPackedExports out = DllPackedExports(address(), 0u64, 0u64);
    collect_dll_exports(owner, factory, out, false);
    if (out.length == 0u64) { return out; }
    address buf = alloc_bytes(out.length);
    out = DllPackedExports(buf, 0u64, 0u64);
    collect_dll_exports(owner, factory, out, true);
    return out;
}

DllEntryResult encode_entries(DllEntryInput input) on cpu
    requires nonzero(input.function_name) {
    let empty=EntryObject(address(),0u64,0);
    let no_archive=DllEntryArchive(empty,address(),0u64,0u64);
    if(input.datasets>4294967295u64){return DllEntryResult(no_archive,EntryStatus::NumberRange,0);}
    u64 index=0u64;
    u32 addresses=0;
    while(index<input.datasets){
        if(unsafe_position<u8>(advance_text(input.dataset_flags,index))!=u8(0)){addresses+=1;}
        index+=1u64;
    }
    let layout=library_run_layout(u32(input.datasets),addresses,input.uniforms);
    if(layout.capacity==0u64){return DllEntryResult(no_archive,EntryStatus::StackRange,0);}
    // At most five image sections, two three-section calls and one leaf entry.
    let section_bytes=12u64*size_of<CoffSection>();
    let definitions=3u64*size_of<BindingDefinition>();
    let relocations=(input.function_count+19u64)*size_of<BindingRelocation>();
    let associated=32u64;
    // The four section names and six runtime symbols use 192 bytes in this same allocation.
    let bytes=2u64*size_of<NativeImageDescriptor>()+256u64+layout.capacity+48u64+3u64*input.prefix.length+19u64+192u64;
    let owner=alloc_zeroed(size_of<DllObject>()+section_bytes+definitions+relocations+associated+bytes);
    let sections=advance_text(owner,size_of<DllObject>());
    let symbols=advance_text(sections,section_bytes);
    let patches=advance_text(symbols,definitions);
    let parents=advance_text(patches,relocations);
    let data=advance_text(parents,associated);
    let unnamed=absent_text();
    unsafe_position<DllObject>(owner)=DllObject(input.prefix,sections,symbols,0u64,0u64,0u64,patches,parents,data,
        unnamed,unnamed,unnamed,unnamed,empty);
    unsafe_position<DllObject>(owner).rdata=entry_name(owner,".rdata");
    unsafe_position<DllObject>(owner).text=entry_name(owner,".text");
    unsafe_position<DllObject>(owner).pdata=entry_name(owner,".pdata");
    unsafe_position<DllObject>(owner).xdata=entry_name(owner,".xdata");
    entry_code(owner,input,layout,DllSymbols(entry_name(owner,"codec.library_call::create_library"),
        entry_name(owner,"codec.library_call::run_library_packed"),entry_name(owner,"codec.library_call::destroy_library"),
        entry_name(owner,"blink_library_host"),
        entry_name(owner,"__blink_module_factories"),entry_name(owner,"__blink_module_count")));
    let object=unsafe_position<DllObject>(owner);
    let input_rows=CoffSource(BindingBytes(input.prefix.bytes,input.prefix.length),object.sections,object.count,
        object.count,object.defined,cfn<CoffSection,address>(),c_function(next_dll_definition),cfn<BindingRelocation,address,u64>());
    let coff=with_output(input_rows,CoffWork(owner,c_function(write_dll_entry),address()));
    let entry=unsafe_position<DllObject>(owner).entry;
    DllPackedExports packed=DllPackedExports(address(),0u64,0u64);
    if(coff==0 && entry.error==0){
        packed=pack_dll_exports(owner,input.factory);
    }
    free_bytes(owner);
    return DllEntryResult(DllEntryArchive(entry,packed.data,packed.length,packed.count),EntryStatus::Complete,coff);
}

extern "C" DllProduct compile_product(InterfaceInput input,DllTarget target,DllProductHost host) on cpu
    requires nonzero(host.interface.layout.c.append) requires nonzero(host.interface.layout.rust.append)
    requires nonzero(host.interface.layout.shape) requires nonzero(host.interface.layout.field)
    requires nonzero(host.interface.values.buffer)
    requires nonzero(host.interface.values.uniform) requires nonzero(host.interface.types.inspect)
    requires nonzero(host.interface.types.child) requires nonzero(host.cpu) requires nonzero(host.gpu)
    requires nonzero(host.build_factory) requires nonzero(host.function_name) {
    let empty=absent_text();
    let no_archive=DllEntryArchive(EntryObject(address(),0u64,0),address(),0u64,0u64);
    if(!dll_identifier(input.prefix)){
        return DllProduct(no_archive,input.prefix,0u64,2,0);
    }
    let interface=write_interface(input,host.interface);
    if(interface.status!=InterfaceStatus::Complete){
        return DllProduct(no_archive,interface.invalid,0u64,u32(interface.status),0);
    }
    if(interface.uniforms>4294967295u64){
        return DllProduct(no_archive,empty,0u64,3,0);
    }
    DllCpuProduct cpu=DllCpuProduct(empty,0u64,true);
    DllFactoryProduct factory=DllFactoryProduct(empty,empty,0u64,true);
    if(target!=DllTarget::Gpu){
        cpu=host.cpu(host.context);
        if(!cpu.complete){return DllProduct(no_archive,empty,0u64,0,0);}
        if(host.resources!=address()){
            factory=host.build_factory(host.context,host.resources);
            if(!factory.complete){return DllProduct(no_archive,empty,0u64,0,0);}
        }
    }
    DllGpuProduct gpu=DllGpuProduct(empty,true);
    if(target!=DllTarget::Cpu){
        gpu=host.gpu(host.context);
        if(!gpu.complete){return DllProduct(no_archive,empty,0u64,0,0);}
    }
    let functions=factory.factory.bytes==address() ? cpu.functions : factory.functions;
    let entry=encode_entries(DllEntryInput(input.prefix,cpu.image,gpu.image,factory.range_table,factory.factory,
        host.context,host.function_name,functions,host.interface.dataset_flags,input.datasets,u32(interface.uniforms)));
    u32 status = entry.status == EntryStatus::Complete ? 0 : (entry.status == EntryStatus::NumberRange ? 3 : 4);
    return DllProduct(entry.archive,empty,factory.functions,status,entry.coff);
}

usize copy_dll_err(address out, usize cap, address src, usize len) on cpu {
    let n = len < cap ? len : cap;
    if (n > 0u64) { copy_bytes(out, src, n); }
    return n;
}

extern "C" usize format_dll_error(u32 status, address out, usize cap) on cpu {
    if (status == 1) { array<u8, 113> msg = "DLL 数据接口目前支持纯值 dataset 与 uniform；view、纹理和加速结构需要原生 Rust 资源 API"; return copy_dll_err(out, cap, address_of(msg[0]), 113u64); }
    if (status == 3) { array<u8, 47> msg = "out of range integral type conversion attempted"; return copy_dll_err(out, cap, address_of(msg[0]), 47u64); }
    if (status == 4) { array<u8, 66> msg = "算法 DLL 宿主入口超出 Windows x64 栈位移或代码范围"; return copy_dll_err(out, cap, address_of(msg[0]), 66u64); }
    return 0u64;
}
