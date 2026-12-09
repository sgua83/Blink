module bootstrap.native_import;
import bootstrap.bindings;
import bootstrap.coff;
import bootstrap.coff_format;
import bootstrap.coff_write;
import bootstrap.names;
import bootstrap.archive;
import bootstrap.object_read;
import blink.unicode_scalar;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

extern "C" void RtlMoveMemory(address to,address from,usize bytes) on cpu from "KERNEL32.dll";

struct NativeImportMember { BindingBytes name; BindingBytes bytes; u64 slot_start; u64 slot_end; };
struct NativeImportArchive { address members; u64 count; u32 error; u32 coff_error; };

struct NativeImportInput { BindingBytes dll; BindingBytes name; BindingBytes runtime; };
struct NativeImportPlan { u64 slot_start; u64 slot_end; u64 member; u64 hint; u64 sections; u64 error; };

struct NativeImportOutput {
    address sections;
    address relocations;
    address associated;
    address names;
    u64 name_length;
};

u8 byte_at(address bytes,u64 i) on cpu {return unsafe_position<u8>(unsafe_address(address_bits(bytes)+i));}
void put(address bytes,u64 i,u8 value) on cpu {unsafe_position<u8>(unsafe_address(address_bits(bytes)+i))=value;}
bool equal(BindingBytes a,BindingBytes b) on cpu {
    if(a.length!=b.length){return false;}u64 i=0u64;while(i<a.length){if(byte_at(a.bytes,i)!=byte_at(b.bytes,i)){return false;}i+=1u64;}return true;
}
void copy(address output,u64 at,BindingBytes bytes) on cpu {u64 i=0u64;while(i<bytes.length){put(output,at+i,byte_at(bytes.bytes,i));i+=1u64;}}
void literal(address output,u64 at,u64 value,u64 length) on cpu {u64 i=0u64;while(i<length){put(output,at+i,u8(value>>(i*8u64)));i+=1u64;}}
void section_put(NativeImportOutput output,u64 index,u64 name_index,u64 length,u64 flags,
    u64 first,u64 count,u64 associated_count) on cpu {
    address name = unsafe_address(address_bits(output.names)+name_index*output.name_length);
    address relocations = unsafe_address(address_bits(output.relocations)+first*size_of<BindingRelocation>());
    address row = unsafe_address(address_bits(output.sections)+index*size_of<CoffSection>());
    unsafe_position<CoffSection>(row) = CoffSection(name,output.name_length,length,flags,
        count,0u64,0u64,0u64,relocations,output.associated,associated_count,0u64,0u64,
        address(),0u64);
}

void relocation_put(NativeImportOutput output,u64 index,BindingRelocation relocation) on cpu {
    address row = unsafe_address(address_bits(output.relocations)+index*size_of<BindingRelocation>());
    unsafe_position<BindingRelocation>(row) = relocation;
}

void relative_relocation(NativeImportOutput output,u64 index,u64 offset,u64 target) on cpu {
    BindingBytes empty = BindingBytes(unsafe_address(0u64),0u64);
    relocation_put(output,index,BindingRelocation(offset,u16(3),u16(0),0,target,empty,empty));
}

// Physical DLL section order. The IAT slot owns the other sections.
const u64 DLL_IAT = 0u64;
const u64 DLL_TERMINATOR = 1u64;
const u64 DLL_LOOKUP = 2u64;
const u64 DLL_DESCRIPTOR = 3u64;
const u64 DLL_NAMES = 4u64;
const u64 DLL_SECTIONS = 5u64;

NativeImportPlan plan_import(NativeImportInput input) on cpu {
    bool frame = equal(input.dll,input.runtime);
    u64 slot_start = 15u64; // "@blink.imports@"
    u64 slot_end = slot_start+import_name_size(input.dll,input.name);
    u64 hint = frame ? 0u64 : (input.dll.length+2u64)&(0u64-2u64);
    u64 names = frame ? 0u64 : hint+3u64+input.name.length;
    u64 error = names>4294967295u64 || slot_end+4u64>4294967295u64 ? 1u64 : 0u64;
    return NativeImportPlan(slot_start,slot_end,slot_end+4u64,hint,frame ? 1u64 : DLL_SECTIONS,error);
}

void write_sections(NativeImportInput input,NativeImportPlan plan,NativeImportOutput output) on cpu {
    if(plan.sections==1u64){
        section_put(output,0u64,0u64,8u64,0x40401040u64,0u64,1u64,0u64);
        BindingBytes empty = BindingBytes(unsafe_address(0u64),0u64);
        relocation_put(output,0u64,BindingRelocation(0u64,u16(1),u16(1),0,0u64,input.name,empty));
        return;
    }

    u64 index=1u64;
    while(index<DLL_SECTIONS){
        address entry = unsafe_address(address_bits(output.associated)+(index-1u64)*8u64);
        unsafe_position<u64>(entry)=index;
        index+=1u64;
    }
    section_put(output,DLL_IAT,3u64,16u64,0xc0401040u64,0u64,1u64,DLL_SECTIONS-1u64);
    section_put(output,DLL_TERMINATOR,1u64,20u64,0xc0301040u64,1u64,0u64,0u64);
    section_put(output,DLL_LOOKUP,2u64,16u64,0xc0401040u64,1u64,1u64,0u64);
    section_put(output,DLL_DESCRIPTOR,0u64,20u64,0xc0301040u64,2u64,3u64,0u64);
    u64 names=plan.hint+3u64+input.name.length;
    section_put(output,DLL_NAMES,4u64,names,0xc0201040u64,5u64,0u64,0u64);
    relative_relocation(output,0u64,0u64,DLL_NAMES);
    relative_relocation(output,1u64,0u64,DLL_NAMES);
    relative_relocation(output,2u64,0u64,DLL_LOOKUP);
    relative_relocation(output,3u64,12u64,DLL_NAMES);
    relative_relocation(output,4u64,16u64,DLL_IAT);
}

void encode_member_name(NativeImportInput input,NativeImportPlan plan,address output) on cpu {
    literal(output,0u64,7579113344870408768u64,8u64);
    literal(output,8u64,18141342482788461u64,7u64);
    import_name(input.dll,input.name,unsafe_address(address_bits(output)+plan.slot_start));
    literal(output,plan.slot_end,1784835886u64,4u64); // ".obj"
}

struct ImportMemberWrite {
    NativeImportInput input;
    NativeImportPlan plan;
    BindingDefinition definition;
    address record;
};

struct ImportMemberWorkspace {
    array<CoffSection,5> sections;
    array<BindingRelocation,5> relocations;
    array<u64,4> associated;
    array<u8,40> names;
    ImportMemberWrite writer;
};

extern "C" BindingDefinition import_definition(address context) on cpu {
    return unsafe_position<ImportMemberWrite>(context).definition;
}

extern "C" void write_import_member(address context,CoffPlan plan) on cpu {
    let member=unsafe_position<ImportMemberWrite>(context);
    let bytes=HeapAlloc(GetProcessHeap(),0,plan.layout.length);
    if(bytes==address()){return;}
    write_layout(plan,bytes);
    u64 index=0u64;
    while(index<plan.input.section_count){
        let row=unsafe_address(address_bits(plan.input.sections)+index*size_of<CoffSection>());
        let section=unsafe_position<CoffSection>(row);
        let destination=unsafe_address(address_bits(bytes)+section.offset);
        encode_import_section(member.input,member.plan,index,section.byte_length,destination);
        index+=1u64;
    }
    unsafe_position<NativeImportMember>(member.record).bytes=BindingBytes(bytes,plan.layout.length);
}

struct ImportMemberStatus { u32 error; u32 coff_error; };

ImportMemberStatus build_member(NativeImportInput input,address record) on cpu {
    let plan=plan_import(input);
    if(plan.error!=0u64){return ImportMemberStatus(u32(plan.error),0);}
    handle heap=GetProcessHeap();
    let member=HeapAlloc(heap,0,plan.member);
    if(member==address()){return ImportMemberStatus(2,0);}

    let scratch=HeapAlloc(heap,0,size_of<ImportMemberWorkspace>());
    if(scratch==address()){
        HeapFree(heap,0,member);
        return ImportMemberStatus(2,0);
    }
    let names=address_of(unsafe_position<ImportMemberWorkspace>(scratch).names[0]);
    u64 name_length=plan.sections==1u64 ? 6u64 : 8u64;
    if(plan.sections==1u64){
        literal(names,0u64,107152478073390u64,6u64); // ".rdata"
    }else{
        u64 index=0u64;
        while(index<DLL_SECTIONS){
            literal(names,index*8u64,10240251639654702u64,7u64); // ".idata$"
            put(names,index*8u64+7u64,u8(50u64+index));
            index+=1u64;
        }
    }
    let physical=address_of(unsafe_position<ImportMemberWorkspace>(scratch).sections[0]);
    let relocations=address_of(unsafe_position<ImportMemberWorkspace>(scratch).relocations[0]);
    let associated=address_of(unsafe_position<ImportMemberWorkspace>(scratch).associated[0]);
    write_sections(input,plan,NativeImportOutput(physical,relocations,associated,names,name_length));
    encode_member_name(input,plan,member);
    let symbol=BindingBytes(unsafe_address(address_bits(member)+plan.slot_start),plan.slot_end-plan.slot_start);
    unsafe_position<NativeImportMember>(record)=NativeImportMember(BindingBytes(member,plan.member),
        BindingBytes(address(),0u64),plan.slot_start,plan.slot_end);
    unsafe_position<ImportMemberWorkspace>(scratch).writer=
        ImportMemberWrite(input,plan,BindingDefinition(symbol,0u64,0u64,0u64),record);
    let writer=address_of(unsafe_position<ImportMemberWorkspace>(scratch).writer);
    let source=CoffSource(BindingBytes(member,plan.slot_end),physical,plan.sections,plan.sections,1u64,
        cfn<CoffSection,address>(),c_function(import_definition),cfn<BindingRelocation,address,u64>());
    let coff_error=with_output(source,CoffWork(writer,c_function(write_import_member),address()));
    HeapFree(heap,0,scratch);
    if(coff_error!=0 || unsafe_position<NativeImportMember>(record).bytes.bytes==address()){
        HeapFree(heap,0,member);
        return ImportMemberStatus(coff_error==0 ? 2 : 0,coff_error);
    }
    return ImportMemberStatus(0,0);
}

address member_at(address members,u64 index) on cpu {
    return unsafe_address(address_bits(members)+index*size_of<NativeImportMember>());
}

void release_members(address members,u64 count) on cpu {
    if(members==address()){return;}
    handle heap=GetProcessHeap();
    u64 at=0u64;
    while(at<count){
        let member=unsafe_position<NativeImportMember>(member_at(members,at));
        HeapFree(heap,0,member.bytes.bytes);
        HeapFree(heap,0,member.name.bytes);
        at+=1u64;
    }
    HeapFree(heap,0,members);
}

NativeImportArchive build_members(address storage,BindingBytes runtime) on cpu {
    let rows=ordered_import_rows(storage);
    if(rows.count==0u64){return NativeImportArchive(address(),0u64,0,0);}
    let count=rows.count;
    let members=HeapAlloc(GetProcessHeap(),0,count*size_of<NativeImportMember>());
    if(members==address()){return NativeImportArchive(address(),0u64,2,0);}
    u64 index=0u64;
    while(index<count){
        address at=unsafe_address(address_bits(rows.data)+index*size_of<NamePair>());
        let key=unsafe_position<NamePair>(at);
        let result=build_member(NativeImportInput(BindingBytes(key.first.bytes,key.first.length),
            BindingBytes(key.second.bytes,key.second.length),runtime),member_at(members,index));
        if(result.error!=0 || result.coff_error!=0){
            release_members(members,index);
            return NativeImportArchive(address(),0u64,result.error,result.coff_error);
        }
        index+=1u64;
    }
    return NativeImportArchive(members,count,0,0);
}

void encode_import_section(NativeImportInput input,NativeImportPlan plan,u64 section,u64 length,address output) on cpu {
    u64 begin=0u64;
    u64 end=length;
    if(plan.sections==DLL_SECTIONS){
        if(section==DLL_NAMES){
            u64 symbol=plan.hint+2u64;
            copy(output,0u64,input.dll);
            copy(output,symbol,input.name);
            put(output,symbol+input.name.length,u8(0));
            // DLL terminator, alignment and the two-byte hint.
            begin=input.dll.length;
            end=symbol;
        }else if(section==DLL_LOOKUP || section==DLL_IAT){
            literal(output,0u64,plan.hint,8u64);
            begin=8u64;
        }
    }

    while(begin<end){
        put(output,begin,u8(0));
        begin+=1u64;
    }
}

struct HostArchiveError {
    ReadBytes failed_member;
    ReadBytes invalid_name;
    u32 headers_error;
    HostArchiveStatus content;
};

struct NativeArchiveRows {
    address source;
    u64 source_count;
    u64 next_source;
    u64 format;
    BindingBytes runtime;
    HostBuffer host;
    address keys;
    NativeImportArchive imports;
    HostArchiveError error;
    address output;
    u64 listing;
    u64 writing;
};

ReadBytes empty_bytes() on cpu {return ReadBytes(address(),0u64);}
HostArchiveStatus empty_content() on cpu {
    return HostArchiveStatus(ArchiveExportScan(0,0,ArchiveExportState::Other),0,HostBuildError::None,0);
}

NativeArchiveRows archive_rows(address source,u64 count,u64 format,BindingBytes runtime,address keys) on cpu {
    let empty=empty_bytes();
    return NativeArchiveRows(source,count,0u64,format,runtime,HostBuffer(address(),0u64,0u64),keys,
        NativeImportArchive(address(),0u64,0,0),HostArchiveError(empty,empty,0,empty_content()),
        address(),0u64,0u64);
}

bool valid_archive_name(ReadBytes value) on cpu {
    u64 index=0u64;
    while(index<value.length){
        u32 first=u32(byte_at(value.bytes,index));
        if(first<0x80){index+=1u64;continue;}
        u64 available=value.length-index;
        let prefix=utf8_prefix(first,
            available>=2u64 ? u32(byte_at(value.bytes,index+1u64)) : 0,
            available>=3u64 ? u32(byte_at(value.bytes,index+2u64)) : 0,
            available>=4u64 ? u32(byte_at(value.bytes,index+3u64)) : 0,
            available);
        if(prefix.issue!=Utf8Issue::None){return false;}
        index+=u64(prefix.bytes);
    }
    return true;
}

extern "C" u32 validate_archive_name(address context,ReadBytes name) on cpu {
    if(valid_archive_name(name)){return 1;}
    unsafe_position<ReadBytes>(context)=name;
    return 0;
}

extern "C" u32 validate_archive_symbol(address context,ReadBytes name,u64 index) on cpu {
    return validate_archive_name(context,name);
}

bool scan_archive_member(address context) on cpu {
    let rows=unsafe_position<NativeArchiveRows>(context);
    let member=unsafe_position<HostArchiveSource>(unsafe_address(address_bits(rows.source)+rows.next_source*size_of<HostArchiveSource>()));
    let table=headers(member.input);
    if(table.error!=0){
        unsafe_position<NativeArchiveRows>(context).error.failed_member=member.name;
        unsafe_position<NativeArchiveRows>(context).error.headers_error=table.error;
        return false;
    }
    let invalid=address_of(unsafe_position<NativeArchiveRows>(context).error.invalid_name);
    let keys=address_of(unsafe_position<NativeArchiveRows>(context).keys);
    let members=address_of(unsafe_position<NativeArchiveRows>(context).host);
    let sink=HostArchiveSink(invalid,c_function(validate_archive_name),
        c_function(validate_archive_symbol),member.name,keys,members);
    let status=read_host_archive(member.input,table.bytes,rows.format,rows.runtime,sink);
    if(unsafe_position<ReadBytes>(invalid).bytes!=address()
        || status.scan.state!=ArchiveExportState::Module || status.scan.format_error!=0
        || status.scan.metadata_error!=0 || status.object!=0 || status.build!=HostBuildError::None || status.coff!=0){
        unsafe_position<NativeArchiveRows>(context).error.failed_member=member.name;
        unsafe_position<NativeArchiveRows>(context).error.content=status;
        return false;
    }
    unsafe_position<NativeArchiveRows>(context).next_source=rows.next_source+1u64;
    return true;
}

extern "C" ArchiveEntry native_archive_entry(address context,address writer) on cpu {
    let rows=unsafe_position<NativeArchiveRows>(context);
    let index=rows.listing;
    if(index<rows.host.count || rows.next_source<rows.source_count){
        if(index==rows.host.count && !scan_archive_member(context)){return ArchiveEntry(address(),0u64,0u64,2);}
        let host_rows=unsafe_position<NativeArchiveRows>(context).host.rows;
        let member=unsafe_position<HostArchiveMember>(archive_member_at(host_rows,index));
        declare_host_member(member,writer);
        unsafe_position<NativeArchiveRows>(context).listing=index+1u64;
        let length=member.kind==HostMemberKind::Trimmed ? member.build.length : member.bytes.length;
        return ArchiveEntry(member.name.bytes,member.name.length,length,1);
    }

    NativeImportArchive imports=rows.imports;
    if(index==rows.host.count){
        imports=build_members(rows.keys,rows.runtime);
        unsafe_position<NativeArchiveRows>(context).imports=imports;
        if(imports.error!=0 || imports.coff_error!=0){return ArchiveEntry(address(),0u64,0u64,2);}
    }
    let ordinal=index-rows.host.count;
    if(ordinal==imports.count){return ArchiveEntry(address(),0u64,0u64,0);}
    let member=unsafe_position<NativeImportMember>(member_at(imports.members,ordinal));
    let symbol=unsafe_address(address_bits(member.name.bytes)+member.slot_start);
    declare_symbol(writer,symbol,member.slot_end-member.slot_start);
    unsafe_position<NativeArchiveRows>(context).listing=index+1u64;
    return ArchiveEntry(member.name.bytes,member.name.length,member.bytes.length,1);
}

extern "C" address native_archive_output(address context,u64 length) on cpu {
    let output=HeapAlloc(GetProcessHeap(),0,length);
    unsafe_position<NativeArchiveRows>(context).output=output;
    return output;
}

extern "C" void native_archive_body(address context,address output) on cpu {
    let rows=unsafe_position<NativeArchiveRows>(context);
    let index=rows.writing;
    unsafe_position<NativeArchiveRows>(context).writing=index+1u64;
    if(index<rows.host.count){
        write_host_archive_member(unsafe_position<HostArchiveMember>(archive_member_at(rows.host.rows,index)),output);
    }else{
        let member=unsafe_position<NativeImportMember>(member_at(rows.imports.members,index-rows.host.count));
        RtlMoveMemory(output,member.bytes.bytes,member.bytes.length);
    }
}

NativeArchiveWrite write_native_rows(inout NativeArchiveRows rows) on cpu {
    let result=write_archive(address_of(rows),c_function(native_archive_entry),c_function(native_archive_output),c_function(native_archive_body));
    release_members(rows.imports.members,rows.imports.count);
    return NativeArchiveWrite(HostBytes(rows.output,result.length,HostReadError(0,0)),result.error,
        rows.imports.error,rows.imports.coff_error);
}

extern "C" NativeArchiveWrite write_native_archive(address imports,BindingBytes runtime) on cpu {
    NativeArchiveRows rows=archive_rows(address(),0u64,0u64,runtime,imports);
    return write_native_rows(rows);
}

extern "C" HostArchiveProduct collect_host_archive(address source,u64 count,u64 format,BindingBytes runtime) on cpu {
    NativeArchiveRows rows=archive_rows(source,count,format,runtime,address());
    let written=write_native_rows(rows);
    release_imports(rows.keys);
    release_host_members(rows.host.rows,rows.host.count);
    return HostArchiveProduct(rows.error.failed_member,rows.error.invalid_name,rows.error.headers_error,rows.error.content,written);
}

struct ModuleArchiveRows {
    address source;
    u64 count;
    u64 format;
    u64 listing;
    u64 writing;
    address output;
    HostArchiveError error;
};

extern "C" void emit_module_export(address writer,ReadBytes name) on cpu {
    declare_symbol(writer,name.bytes,name.length);
}

extern "C" ArchiveEntry module_archive_entry(address context,address writer) on cpu {
    let rows=unsafe_position<ModuleArchiveRows>(context);
    if(rows.listing==rows.count){return ArchiveEntry(address(),0u64,0u64,0);}
    let member=unsafe_position<HostArchiveSource>(
        unsafe_address(address_bits(rows.source)+rows.listing*size_of<HostArchiveSource>()));
    let table=headers(member.input);
    if(table.error!=0){
        unsafe_position<ModuleArchiveRows>(context).error.failed_member=member.name;
        unsafe_position<ModuleArchiveRows>(context).error.headers_error=table.error;
        return ArchiveEntry(address(),0u64,0u64,2);
    }
    let invalid=address_of(unsafe_position<ModuleArchiveRows>(context).error.invalid_name);
    let scan=archive_exports(member.input,table.bytes,rows.format,
        ArchiveExportSink(invalid,c_function(validate_archive_name),writer,c_function(emit_module_export)));
    if(unsafe_position<ReadBytes>(invalid).bytes!=address()
        || scan.format_error!=0 || scan.metadata_error!=0 || scan.state!=ArchiveExportState::Module){
        unsafe_position<ModuleArchiveRows>(context).error.failed_member=member.name;
        unsafe_position<ModuleArchiveRows>(context).error.content=
            HostArchiveStatus(scan,0,HostBuildError::None,0);
        return ArchiveEntry(address(),0u64,0u64,2);
    }
    unsafe_position<ModuleArchiveRows>(context).listing=rows.listing+1u64;
    return ArchiveEntry(member.name.bytes,member.name.length,member.input.length,1);
}

extern "C" address module_archive_output(address context,u64 length) on cpu {
    let output=HeapAlloc(GetProcessHeap(),0,length);
    unsafe_position<ModuleArchiveRows>(context).output=output;
    return output;
}

extern "C" void module_archive_body(address context,address output) on cpu {
    let rows=unsafe_position<ModuleArchiveRows>(context);
    let member=unsafe_position<HostArchiveSource>(
        unsafe_address(address_bits(rows.source)+rows.writing*size_of<HostArchiveSource>()));
    unsafe_position<ModuleArchiveRows>(context).writing=rows.writing+1u64;
    RtlMoveMemory(output,member.input.bytes,member.input.length);
}

extern "C" HostArchiveProduct collect_module_archive(address source,u64 count,u64 format) on cpu {
    let empty=empty_bytes();
    ModuleArchiveRows rows=ModuleArchiveRows(source,count,format,0u64,0u64,address(),
        HostArchiveError(empty,empty,0,empty_content()));
    let result=write_archive(address_of(rows),c_function(module_archive_entry),
        c_function(module_archive_output),c_function(module_archive_body));
    if(result.error!=0 && rows.output!=address()){
        HeapFree(GetProcessHeap(),0,rows.output);
        rows.output=address();
    }
    let written=NativeArchiveWrite(HostBytes(rows.output,result.length,HostReadError(0,0)),result.error,0,0);
    return HostArchiveProduct(rows.error.failed_member,rows.error.invalid_name,
        rows.error.headers_error,rows.error.content,written);
}
