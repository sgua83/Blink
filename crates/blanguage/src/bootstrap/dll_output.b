module bootstrap.dll_output;
import codec.layout;
import bootstrap.type_layout;
import bootstrap.object_emit;
import bootstrap.unwind;
import bootstrap.x64_instruction;

extern "C" address malloc(u64 length) on cpu from "ucrtbase.dll";
extern "C" void free(address buffer) on cpu from "ucrtbase.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";
extern "C" address memcpy(address destination,address source,u64 length) on cpu from "ucrtbase.dll";

LayoutText absent_text() on cpu { return LayoutText(address(),0u64); }

address advance_text(address bytes,usize index) on cpu {
    return unsafe_address(address_bits(bytes)+index);
}

DllArgument argument_at(address arguments,usize index) on cpu {
    return unsafe_position<DllArgument>(advance_text(arguments,index*size_of<DllArgument>()));
}

u8 byte_at(LayoutText value,usize index) on cpu {
    return unsafe_position<u8>(advance_text(value.bytes,index));
}

void text<const N:u32>(DllText out,array<u8,N> value) on cpu requires nonzero(out.append) {
    out.append(out.output,LayoutText(address_of(value[0]),usize(N)));
}

void decimal(DllText out, u64 value) on cpu requires nonzero(out.append) {
    array<u8,20> digits = array<u8,20>(u8(0));
    u32 start = 19;
    u64 remaining = value;
    for (index in 0..20) {
        start = 19 - index;
        digits[start] = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
        if (remaining == 0u64) { break; }
    }
    out.append(out.output, LayoutText(address_of(digits[start]), u64(20 - start)));
}

void constant_name(DllText out,LayoutText source) on cpu requires nonzero(out.append) {
    array<u8,16> hex="0123456789ABCDEF";
    array<u8,3> encoded;
    usize at=0u64;
    while(at<source.length){
        let byte=byte_at(source,at);
        if(byte>=u8(97) && byte<=u8(121)){
            encoded[0]=byte-u8(32);
            out.append(out.output,LayoutText(address_of(encoded[0]),1u64));
        } else if(byte>=u8(48) && byte<=u8(57)){
            encoded[0]=byte;
            out.append(out.output,LayoutText(address_of(encoded[0]),1u64));
        } else {
            encoded[0]=u8(90);
            encoded[1]=hex[u32(byte>>u8(4))];
            encoded[2]=hex[u32(byte&u8(15))];
            out.append(out.output,LayoutText(address_of(encoded[0]),3u64));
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
    let buffer=malloc(length);
    if(address_bits(buffer)==0u64){abort();}
    memcpy(buffer,prefix.bytes,prefix.length);
    memcpy(advance_text(buffer,prefix.length),join.bytes,join.length);
    memcpy(advance_text(buffer,prefix.length+join.length),row.name.bytes,row.name.length);
    return LayoutText(buffer,length);
}

LayoutText append_layout(DllLayoutHost host,LayoutText prefix,DllArgument row,bool uniform) on cpu
    requires nonzero(host.c.append) requires nonzero(host.rust.append)
    requires nonzero(host.shape) requires nonzero(host.field) requires nonzero(host.array_element)
    requires nonzero(host.value) requires nonzero(host.component) {
    let name=type_name(prefix,row,uniform);
    let invalid=dll_write_layout(row.ty,name,host);
    free(name.bytes);
    return invalid;
}

enum ParameterForm:u32 { C=0; Rust=1; Call=2; Safe=3; SafeCall=4; };

void write_type(DllText out,LayoutText prefix,LayoutText name,bool uniform) on cpu
    requires nonzero(out.append) {
    out.append(out.output,prefix);
    if(uniform){text(out,"_uniform_");} else {text(out,"_data_");}
    out.append(out.output,name);
}

void write_param(DllText out,LayoutText name,bool uniform) on cpu requires nonzero(out.append) {
    if(uniform){text(out,"param_");} else {text(out,"data_");}
    out.append(out.output,name);
}

void write_pointer(DllText out,LayoutText prefix,DllArgument row,bool uniform,ParameterForm form) on cpu
    requires nonzero(out.append) {
    let mutable=!uniform && row.writes!=0;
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

void write_count(DllText out,DllArgument row,ParameterForm form) on cpu requires nonzero(out.append) {
    if(form==ParameterForm::SafeCall && row.size!=0){
        text(out,"u32::try_from(data_");
        out.append(out.output,row.name);
        text(out,".len()).map_err(|e| e.to_string())?");
    } else {
        if(form==ParameterForm::C){text(out,"uint32_t ");}
        text(out,"count_");
        out.append(out.output,row.name);
        if(form==ParameterForm::Rust || form==ParameterForm::Safe){text(out,": u32");}
    }
}

void parameters(DllText out,InterfaceInput input,InterfaceHost host,ParameterForm form) on cpu
    requires nonzero(out.append) {
    usize index=0u64;
    while(index<input.datasets){
        let argument=argument_at(host.arguments,index);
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
        let argument=argument_at(host.arguments,input.datasets+index);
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

void render(DllText out,LayoutText template,InterfaceInput input,InterfaceHost host,usize uniforms) on cpu
    requires nonzero(out.append) {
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
        if(tag_start!=start){out.append(out.output,LayoutText(advance_text(template.bytes,start),tag_start-start));}
        if(key_is(key,"PREFIX")){out.append(out.output,input.prefix);}
        else if(key_is(key,"COMMA")){if(input.datasets!=0u64 || uniforms!=0u64){text(out,", ");}}
        else if(key_is(key,"C_PARAMS")){parameters(out,input,host,ParameterForm::C);}
        else if(key_is(key,"R_PARAMS")){parameters(out,input,host,ParameterForm::Rust);}
        else if(key_is(key,"ARGS")){parameters(out,input,host,ParameterForm::Call);}
        else if(key_is(key,"SAFE_PARAMS")){parameters(out,input,host,ParameterForm::Safe);}
        else if(key_is(key,"SAFE_ARGS")){parameters(out,input,host,ParameterForm::SafeCall);}
        else if(!key_is(key,"TYPES")){out.append(out.output,LayoutText(advance_text(template.bytes,tag_start),at-tag_start+1u64));}
        at+=1u64;
        start=at;
    }
    if(start<template.length){out.append(out.output,LayoutText(advance_text(template.bytes,start),template.length-start));}
}

extern "C" InterfaceResult write_interface(InterfaceInput input,InterfaceHost host) on cpu
    requires nonzero(host.layout.c.append) requires nonzero(host.layout.rust.append)
    requires nonzero(host.layout.shape) requires nonzero(host.layout.field) requires nonzero(host.layout.array_element)
    requires nonzero(host.layout.value) requires nonzero(host.layout.component) {
    let empty=absent_text();
    if(input.extra_resources!=0){return InterfaceResult(0u64,empty,InterfaceStatus::Resource);}
    usize index=0u64;
    while(index<input.datasets){
        if(argument_at(host.arguments,index).plain_value==0){return InterfaceResult(0u64,empty,InterfaceStatus::Resource);}
        index+=1u64;
    }
    index=0u64;
    while(index<input.uniforms){
        if(argument_at(host.arguments,input.datasets+index).plain_value==0){return InterfaceResult(0u64,empty,InterfaceStatus::Resource);}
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
        let row=argument_at(host.arguments,index);
        if(!dll_identifier(row.name)){return InterfaceResult(0u64,row.name,InterfaceStatus::Identifier);}
        if(row.fixed_count!=0){append_const(host.layout,input.prefix,row);}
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
        let row=argument_at(host.arguments,input.datasets+index);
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

void write_word(address output,usize offset,usize value,usize width) on cpu {
    usize index=0u64;
    while(index<width){
        unsafe_position<u8>(advance_text(output,offset+index))=u8(value>>(index*8u64));
        index+=1u64;
    }
}

extern "C" ImagePlan write_image(usize section,usize bytes,usize codes,u32 kind,ImageAbi abi,address output) on cpu {
    let table_bytes=kind==1 ? codes*abi.word : 0u64;
    let image=table_bytes==0u64 ? section : section+1u64;
    write_word(output,abi.bytes,bytes,abi.word);
    if(kind!=0){write_word(output,abi.codes,codes,abi.word);}
    return ImagePlan(image,image+1u64,section,table_bytes,abi.word,u16(1));
}

void symbol_patch(address output,usize offset,LayoutText name,EntryHost host) on cpu
    requires nonzero(host.patch) {
    host.patch(output,EntryPatch(offset,0u64,u16(4),name));
}

void section_patch(address output,usize offset,usize section,EntryHost host) on cpu
    requires nonzero(host.patch) {
    host.patch(output,EntryPatch(offset,section,u16(4),absent_text()));
}

usize publish_call(address output,usize section,LayoutText suffix,LibraryEntryCode code,EntryHost host) on cpu
    requires nonzero(host.publish) {
    array<u8,12> unwind;
    array<u8,12> record;
    let operation=Operation(u8(code.prolog),u8(0),u16(1),code.frame);
    let length=unwind_write(address_of(operation),1u64,u8(code.prolog),address_of(unwind[0]));
    let plan=function_sections(section,code.function_end,1,address_of(record[0]));
    host.publish(output,EntryOutput(suffix,code.length,LayoutText(address_of(unwind[0]),length),
        address_of(record[0]),plan));
    return plan.xdata+1u64;
}

usize create_entry(EntryInput input,address output,EntryHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.patch) requires nonzero(host.publish) {
    let absent=18446744073709551615u64;
    let cpu=input.cpu!=absent;
    let gpu=input.gpu!=absent;
    let entry=library_create_code(cpu ? 1 : 0,gpu ? 1 : 0,input.factories,host.reserve(output,128u64));
    array<u8,20> target="blink_library_create";
    array<u8,7> suffix="_create";
    symbol_patch(output,entry.entry.call,LayoutText(address_of(target[0]),20u64),host);
    if(cpu){section_patch(output,entry.cpu,input.cpu,host);}
    if(gpu){section_patch(output,entry.gpu,input.gpu,host);}
    if(input.factories!=0){
        array<u8,24> factories="__blink_module_factories";
        array<u8,20> count="__blink_module_count";
        symbol_patch(output,entry.factories,LayoutText(address_of(factories[0]),24u64),host);
        symbol_patch(output,entry.count,LayoutText(address_of(count[0]),20u64),host);
    }
    return publish_call(output,input.first,LayoutText(address_of(suffix[0]),7u64),entry.entry,host);
}

extern "C" EntryStatus write_entries(EntryInput input,address output,EntryHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.patch) requires nonzero(host.publish) {
    let run_section=create_entry(input,output,host);
    if(input.datasets>4294967295u64){return EntryStatus::NumberRange;}
    usize index=0u64;
    u32 addresses=0;
    while(index<input.datasets){
        if(unsafe_position<u8>(advance_text(input.data,index))!=u8(0)){addresses+=1;}
        index+=1u64;
    }
    let datasets=u32(input.datasets);
    let layout=library_run_layout(datasets,addresses,input.uniforms);
    if(layout.capacity==0u64){return EntryStatus::StackRange;}
    let run=library_run_code(layout,input.data,datasets,input.uniforms,host.reserve(output,layout.capacity));
    array<u8,17> run_target="blink_library_run";
    array<u8,4> run_name="_run";
    symbol_patch(output,run.call,LayoutText(address_of(run_target[0]),17u64),host);
    let destroy_section=publish_call(output,run_section,LayoutText(address_of(run_name[0]),4u64),run,host);

    let destroy=library_destroy_code(host.reserve(output,128u64));
    array<u8,21> destroy_target="blink_library_destroy";
    array<u8,8> destroy_name="_destroy";
    symbol_patch(output,destroy.field,LayoutText(address_of(destroy_target[0]),21u64),host);
    let none=address();
    let plan=function_sections(destroy_section,0,0,none);
    host.publish(output,EntryOutput(LayoutText(address_of(destroy_name[0]),8u64),destroy.length,absent_text(),none,plan));
    return EntryStatus::Complete;
}
