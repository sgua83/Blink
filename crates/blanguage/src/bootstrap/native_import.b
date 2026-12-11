module bootstrap.native_import;
import blink.windows.memory;
import bootstrap.bindings;
import bootstrap.coff;
import bootstrap.coff_format;
import bootstrap.coff_write;
import bootstrap.names;
import bootstrap.archive;
import bootstrap.object_read;
import blink.unicode_scalar;
import blink.windows.path_core;
import blink.windows.system;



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

struct HostArchiveSource { ReadBytes name; ReadBytes input; };

struct HostArchiveError {
    ReadBytes failed_member;
    ReadBytes invalid_name;
    u32 headers_error;
    HostArchiveStatus content;
};

struct HostArchiveProduct {
    ReadBytes failed_member;
    ReadBytes invalid_name;
    u32 headers_error;
    HostArchiveStatus content;
    NativeArchiveWrite written;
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

HostArchiveProduct collect_host_archive(address source,u64 count,u64 format,BindingBytes runtime) on cpu {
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

HostArchiveProduct collect_module_archive(address source,u64 count,u64 format) on cpu {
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

struct ArchiveFile {
    HostBytes bytes;
    ArchiveMemberList directory;
    ReadBytes name;
};

struct ArchiveFiles { address files; u64 count; u64 members; };

address archive_file_at(address files,u64 index) on cpu {
    return unsafe_address(address_bits(files)+index*size_of<ArchiveFile>());
}

void release_archive_files(ArchiveFiles files) on cpu {
    u64 index=0u64;
    while (index<files.count) {
        let file=unsafe_position<ArchiveFile>(archive_file_at(files.files,index));
        if (file.bytes.data!=address()) { release_host_bytes(file.bytes.data); }
        release_member_list(file.directory.members);
        if (file.name.bytes!=address()) { HeapFree(GetProcessHeap(),0,file.name.bytes); }
        index+=1u64;
    }
    if (files.files!=address()) { HeapFree(GetProcessHeap(),0,files.files); }
}

struct TextBuf { address out; u64 len; u64 cap; };

void text_bytes(inout TextBuf b,address src,u64 n) on cpu {
    if (n==0u64 || b.len>=b.cap) { return; }
    u64 rem=b.cap-b.len;
    u64 take=n<rem ? n : rem;
    RtlMoveMemory(unsafe_address(address_bits(b.out)+b.len),src,take);
    b.len+=take;
}

void text_lit<const N:u32>(inout TextBuf b,read array<u8,N> s) on cpu {
    text_bytes(b,address_of(s[0]),u64(N));
}

void text_u64(inout TextBuf b,u64 value) on cpu {
    array<u8,24> digits;
    u32 pos=24;
    u64 v=value;
    if (v==0u64) {
        pos=23;
        digits[23]=u8(48);
    } else {
        while (v>0u64 && pos>0) {
            pos-=1;
            digits[pos]=u8(48u64+(v%10u64));
            v=v/10u64;
        }
    }
    text_bytes(b,unsafe_address(address_bits(address_of(digits[0]))+u64(pos)),u64(24-pos));
}

void write_coff_error(inout TextBuf b,u32 code) on cpu {
    if (code==1) { text_lit(b,"COFF节数量超过16位字段"); }
    else if (code==2) { text_lit(b,"COFF节长度超过32位字段"); }
    else if (code==3) { text_lit(b,"COFF文件偏移超过32位字段"); }
    else if (code==4) { text_lit(b,"COFF重定位数量超过32位字段"); }
    else if (code==5) { text_lit(b,"COFF符号数量超过32位字段"); }
    else if (code==6) { text_lit(b,"COFF字符串表超过32位字段"); }
    else if (code==7) { text_lit(b,"COFF符号节号超过有符号16位字段"); }
    else if (code==8) { text_lit(b,"COFF重定位偏移超过32位字段"); }
    else if (code==9) { text_lit(b,"COFF写出工作区内存分配失败"); }
}

void write_read_error(inout TextBuf b,u32 code) on cpu {
    if (code==1) { text_lit(b,"需要 Windows x64 COFF 目标文件"); }
    else if (code==2) { text_lit(b,"目标文件被截断"); }
    else if (code==4) { text_lit(b,"COFF 字符串偏移错误"); }
    else if (code==5) { text_lit(b,"COFF 符号缺少结尾"); }
    else if (code==6) { text_lit(b,"COFF 重定位数量错误"); }
    else if (code==7) { text_lit(b,"COFF auxiliary records exceed the symbol table"); }
}

void write_object_read_error(inout TextBuf b,u32 code) on cpu {
    if (code==1) { text_lit(b,"COFF关联节编号错误"); }
    else if (code==2) { text_lit(b,"COFF关联节不可装载"); }
    else if (code==3) { text_lit(b,"COFF关联所有者不是COMDAT节"); }
    else if (code==4) { text_lit(b,"不支持的Blink COFF COMDAT选择"); }
    else if (code==5) { text_lit(b,"COFF 引用了不可装载的节"); }
    else if (code==6) { text_lit(b,"DLL 符号缺少长度"); }
    else if (code==7) { text_lit(b,"cannot parse integer from empty string"); }
    else if (code==8) { text_lit(b,"invalid digit found in string"); }
    else if (code==9) { text_lit(b,"number too large to fit in target type"); }
    else if (code==10) { text_lit(b,"DLL 符号长度错误"); }
    else if (code==11) { text_lit(b,"栈信息引用不可装载的节"); }
    else if (code==12) { text_lit(b,"栈信息的函数位置无效或重复"); }
    else if (code==13) { text_lit(b,"没有COFF位置的入口不能引用COFF调用"); }
    else if (code==14) { text_lit(b,"栈调用信息缺少对应的原生重定位"); }
    else if (code==15) { text_lit(b,"COFF 重定位符号越界"); }
    else if (code==16) { text_lit(b,"COFF COMDAT节缺少定义辅助记录"); }
    else if (code==17) { text_lit(b,"COFF 重定位位置越界"); }
    else if (code==18) { text_lit(b,"缺少 Blink 目标文件元数据"); }
    else if (code==19) { text_lit(b,"导出符号缺少模块接口合同"); }
    else if (code==20) { text_lit(b,"导出符号引用不可装载的节"); }
    else if (code==21) { text_lit(b,"未定义符号缺少模块接口合同"); }
    else if (code==22) { text_lit(b,"COFF关联节形成循环"); }
    else if (code==23) { text_lit(b,"宿主分组工作区内存分配失败"); }
    else if (code==24) { text_lit(b,"COFF读回工作区内存分配失败"); }
}

void write_metadata_read_error(inout TextBuf b,u32 code) on cpu {
    if (code==1) { text_lit(b,"failed to fill whole buffer"); }
    else if (code==2) { text_lit(b,"目标文件被截断"); }
    else if (code==3) { text_lit(b,"不支持的 Blink 目标文件版本"); }
    else if (code==4) { text_lit(b,"未知目标文件种类"); }
    else if (code==5) { text_lit(b,"未知的模块参与要求"); }
    else if (code==6) { text_lit(b,"未知的栈代码位置种类"); }
    else if (code==7) { text_lit(b,"未知的栈调用引用种类"); }
    else if (code==8) { text_lit(b,"模块接口被截断"); }
    else if (code==9) { text_lit(b,"模块接口长度溢出"); }
    else if (code==10) { text_lit(b,"模块布尔值编码错误"); }
    else if (code==11) { text_lit(b,"目标文件栈元数据内存分配失败"); }
}

void write_metadata_error(inout TextBuf b,u32 code) on cpu {
    if (code==1) { text_lit(b,"对象元数据条目数量超过32位字段"); }
    else if (code==2) { text_lit(b,"对象元数据字段超过32位编码"); }
    else if (code==3) { text_lit(b,"COFF元数据节超过32位长度字段"); }
    else if (code==5) { text_lit(b,"COFF对象元数据工作区内存分配失败"); }
}

void write_archive_error(inout TextBuf b,u32 code) on cpu {
    if (code==1) { text_lit(b,"静态库成员头字段超出 COFF 格式"); }
    else if (code==2) { text_lit(b,"静态库成员偏移超出 COFF u32 范围"); }
    else if (code==3) { text_lit(b,"静态库符号数量超出 COFF u32 范围"); }
    else if (code==4) { text_lit(b,"静态库成员数量超出 COFF u32 范围"); }
    else if (code==5) { text_lit(b,"静态库符号的成员编号超出 COFF u16 范围"); }
    else if (code==6) { text_lit(b,"静态库写出内存分配失败"); }
    else if (code==7) { text_lit(b,"静态库成员生成失败"); }
}

void write_native_import_error(inout TextBuf b,u32 code) on cpu {
    if (code==1) { text_lit(b,"原生导入材料超出COFF格式范围"); }
    else if (code==2) { text_lit(b,"无法为原生导入成员分配内存"); }
    else if (code!=0) { text_lit(b,"原生导入布局失败 "); text_u64(b,u64(code)); }
}

extern "C" u64 format_object_error(u32 group,u32 code,address out,u64 cap) on cpu {
    if (code==0) { return 0u64; }
    TextBuf b=TextBuf(out,0u64,cap);
    if (group==0) { write_coff_error(b,code); }
    else if (group==1) { write_read_error(b,code); }
    else if (group==2) { write_object_read_error(b,code); }
    else if (group==3) { write_metadata_read_error(b,code); }
    else if (group==4) { write_metadata_error(b,code); }
    else if (group==5) { write_archive_error(b,code); }
    else if (group==6) { write_native_import_error(b,code); }
    return b.len;
}

extern "C" u64 format_archive_read_error(ArchiveReadResult result,address out,u64 cap) on cpu {
    if (result.error==0) { return 0u64; }
    TextBuf b=TextBuf(out,0u64,cap);
    if (result.error==12) {
        text_lit(b,"静态库目录内存分配失败");
        return b.len;
    }
    if (result.error==1) { text_lit(b,"静态库被截断"); }
    else if (result.error==2) { text_lit(b,"静态库成员头错误"); }
    else if (result.error==3) { text_lit(b,"静态库十进制成员大小或名称偏移错误"); }
    else if (result.error==4) { text_lit(b,"COFF 静态库缺少第二链接成员"); }
    else if (result.error==5) { text_lit(b,"静态库成员索引为零"); }
    else if (result.error==6) { text_lit(b,"静态库成员索引越界"); }
    else if (result.error==7) { text_lit(b,"静态库字符串偏移错误"); }
    else if (result.error==8) { text_lit(b,"静态库字符串未终止"); }
    else if (result.error==9) { text_lit(b,"静态库成员名未终止"); }
    else if (result.error==10) { text_lit(b,"静态库成员偏移超出 COFF 格式"); }
    else if (result.error==11) { text_lit(b,"静态库输出接收失败"); }
    else if (result.error==13) { text_lit(b,"COFF 静态库签名错误"); }
    text_lit(b,"（归档字节偏移 ");
    text_u64(b,result.at);
    text_lit(b,"）");
    return b.len;
}

HostBytes empty_host_bytes() on cpu { return HostBytes(address(),0u64,HostReadError(0,0)); }
HostWriteResult empty_write_result() on cpu { return HostWriteResult(HostWriteKind::Written,0); }

HostBytes alloc_host_copy(address src,u64 len) on cpu {
    if (len==0u64) { return empty_host_bytes(); }
    let buf=HeapAlloc(GetProcessHeap(),0,len);
    if (buf==address()) { return empty_host_bytes(); }
    RtlMoveMemory(buf,src,len);
    return HostBytes(buf,len,HostReadError(0,0));
}

HostBytes alloc_host_lit<const N:u32>(read array<u8,N> text) on cpu {
    return alloc_host_copy(address_of(text[0]),u64(N));
}

ArchivePathOutcome outcome_message(HostBytes message) on cpu {
    return ArchivePathOutcome(ArchivePathKind::Message,0,empty_write_result(),HostReadError(0,0),
        message,empty_host_bytes());
}

ArchivePathOutcome outcome_invalid_utf8(ReadBytes invalid,ReadBytes member) on cpu {
    return ArchivePathOutcome(ArchivePathKind::InvalidUtf8,0,empty_write_result(),HostReadError(0,0),
        alloc_host_copy(invalid.bytes,invalid.length),alloc_host_copy(member.bytes,member.length));
}

HostBytes format_member_detail(ReadBytes member,address detail,u64 detail_len) on cpu {
    array<u8,16> prefix="静态库成员 ";
    array<u8,3> colon="：";
    u64 total=16u64+member.length+3u64+detail_len;
    let buf=HeapAlloc(GetProcessHeap(),0,total);
    if (buf==address()) { return empty_host_bytes(); }
    TextBuf b=TextBuf(buf,0u64,total);
    text_bytes(b,address_of(prefix[0]),16u64);
    text_bytes(b,member.bytes,member.length);
    text_bytes(b,address_of(colon[0]),3u64);
    text_bytes(b,detail,detail_len);
    return HostBytes(buf,b.len,HostReadError(0,0));
}

HostBytes format_not_module(ReadBytes member) on cpu {
    array<u8,25> suffix=" 不是独立模块产物";
    u64 total=member.length+25u64;
    let buf=HeapAlloc(GetProcessHeap(),0,total);
    if (buf==address()) { return empty_host_bytes(); }
    TextBuf b=TextBuf(buf,0u64,total);
    text_bytes(b,member.bytes,member.length);
    text_bytes(b,address_of(suffix[0]),25u64);
    return HostBytes(buf,b.len,HostReadError(0,0));
}

ArchivePathOutcome archive_product_error(HostArchiveProduct product) on cpu {
    array<u8,256> scratch;
    let out=address_of(scratch[0]);
    if (product.failed_member.bytes==address()) {
        u64 len=product.written.coff!=0 ? format_object_error(0,product.written.coff,out,256u64)
            : (product.written.imports!=0 ? format_object_error(6,product.written.imports,out,256u64)
                : format_object_error(5,product.written.archive,out,256u64));
        return outcome_message(alloc_host_copy(out,len));
    }
    let member=product.failed_member;
    if (product.headers_error==0 && product.content.scan.format_error==0 && product.invalid_name.bytes!=address()) {
        return outcome_invalid_utf8(product.invalid_name,member);
    }
    u64 len=0u64;
    if (product.headers_error!=0) { len=format_object_error(1,product.headers_error,out,256u64); }
    else if (product.content.scan.format_error!=0) { len=format_object_error(1,product.content.scan.format_error,out,256u64); }
    else if (product.content.object!=0) { len=format_object_error(2,product.content.object,out,256u64); }
    else if (product.content.scan.metadata_error!=0) { len=format_object_error(3,product.content.scan.metadata_error,out,256u64); }
    else if (product.content.scan.state==ArchiveExportState::MissingMetadata) {
        TextBuf b=TextBuf(out,0u64,256u64); text_lit(b,"缺少 Blink 目标文件元数据"); len=b.len;
    } else if (product.content.scan.state==ArchiveExportState::InvalidSection) {
        TextBuf b=TextBuf(out,0u64,256u64); text_lit(b,"导出符号引用不可装载的节"); len=b.len;
    } else if (product.content.scan.state==ArchiveExportState::Allocation) {
        TextBuf b=TextBuf(out,0u64,256u64); text_lit(b,"归档导出暂存内存分配失败"); len=b.len;
    } else if (product.content.build==HostBuildError::Truncated) {
        len=format_object_error(1,2,out,256u64);
    } else if (product.content.build==HostBuildError::Placement) {
        TextBuf b=TextBuf(out,0u64,256u64); text_lit(b,"宿主模块的构建记录不在原COFF元数据区"); len=b.len;
    } else if (product.content.coff!=0) {
        len=format_object_error(0,product.content.coff,out,256u64);
    } else {
        return outcome_message(format_not_module(member));
    }
    return outcome_message(format_member_detail(member,out,len));
}

bool collect_archive_files(address paths,u64 count,inout ArchiveFiles files,inout ArchivePathOutcome outcome) on cpu {
    if (count==0u64) { return true; }
    files.files=HeapAlloc(GetProcessHeap(),0,count*size_of<ArchiveFile>());
    if (files.files==address()) {
        outcome=outcome_message(alloc_host_lit("静态库输入内存分配失败"));
        return false;
    }
    u64 index=0u64;
    while (index<count) {
        let row=archive_file_at(files.files,index);
        let path=unsafe_position<UnitSpan>(unsafe_address(address_bits(paths)+index*size_of<UnitSpan>()));
        let read=read_host_file(path.data,path.length);
        let bytes=ReadBytes(read.bytes.data,read.bytes.length);
        let empty=ArchiveMemberList(address(),0u64,ArchiveReadResult(0,0u64,ArchiveRange(0u64,0u64)));
        unsafe_position<ArchiveFile>(row)=ArchiveFile(read.bytes,empty,ReadBytes(address(),0u64));
        files.count+=1u64;
        if (read.open_status!=0 || read.bytes.error.kind!=0) {
            outcome=ArchivePathOutcome(ArchivePathKind::ReadIo,read.open_status,empty_write_result(),
                read.bytes.error,empty_host_bytes(),empty_host_bytes());
            return false;
        }
        if (has_signature(bytes.bytes,bytes.length)) {
            let directory=list_members(bytes.bytes,bytes.length);
            unsafe_position<ArchiveFile>(row).directory=directory;
            if (directory.read.error!=0) {
                if (directory.read.error==11 && directory.read.invalid_name.length>0u64) {
                    let invalid=ReadBytes(unsafe_address(address_bits(bytes.bytes)+directory.read.invalid_name.start),
                        directory.read.invalid_name.length);
                    outcome=outcome_invalid_utf8(invalid,empty_bytes());
                } else {
                    array<u8,256> scratch;
                    let len=format_archive_read_error(directory.read,address_of(scratch[0]),256u64);
                    outcome=outcome_message(alloc_host_copy(address_of(scratch[0]),len));
                }
                return false;
            }
            files.members+=directory.count;
        } else {
            let prefix=lexical_prefix(path,false);
            let leaf=destination_leaf(path,prefix.end,prefix.literal);
            let text=unsafe_address(address_bits(path.data)+leaf.first*size_of<u16>());
            let length=i32(leaf.last-leaf.first);
            let utf8=WideCharToMultiByte(65001,128,text,length,address(),i32(0),address(),address());
            if (utf8==i32(0)) {
                outcome=outcome_message(alloc_host_lit("静态库输入名不是 UTF-8"));
                return false;
            }
            let name=HeapAlloc(GetProcessHeap(),0,u64(utf8));
            if (name==address()) {
                outcome=outcome_message(alloc_host_lit("静态库输入内存分配失败"));
                return false;
            }
            WideCharToMultiByte(65001,128,text,length,name,utf8,address(),address());
            unsafe_position<ArchiveFile>(row).name=ReadBytes(name,u64(utf8));
            files.members+=1u64;
        }
        index+=1u64;
    }
    return true;
}

void archive_source_at(address rows,u64 index,ReadBytes name,ReadBytes input) on cpu {
    let row=unsafe_address(address_bits(rows)+index*size_of<HostArchiveSource>());
    unsafe_position<HostArchiveSource>(row)=HostArchiveSource(name,input);
}

address archive_file_sources(ArchiveFiles files) on cpu {
    if (files.members==0u64) { return address(); }
    let rows=HeapAlloc(GetProcessHeap(),0,files.members*size_of<HostArchiveSource>());
    if (rows==address()) { return address(); }

    u64 count=0u64;
    u64 index=0u64;
    while (index<files.count) {
        let file=unsafe_position<ArchiveFile>(archive_file_at(files.files,index));
        if (file.name.bytes!=address()) {
            archive_source_at(rows,count,file.name,ReadBytes(file.bytes.data,file.bytes.length));
            count+=1u64;
        } else {
            u64 index_in_file=0u64;
            while (index_in_file<file.directory.count) {
                let row=unsafe_address(address_bits(file.directory.members)+index_in_file*size_of<ArchiveReadMember>());
                let member=unsafe_position<ArchiveReadMember>(row);
                let name=ReadBytes(unsafe_address(address_bits(file.bytes.data)+member.name.start),member.name.length);
                let bytes=ReadBytes(unsafe_address(address_bits(file.bytes.data)+member.body.start),member.body.length);
                archive_source_at(rows,count,name,bytes);
                count+=1u64;
                index_in_file+=1u64;
            }
        }
        index+=1u64;
    }
    return rows;
}

ArchivePathOutcome publish_archive_files(ArchiveFiles files,UnitSpan output,u64 format,BindingBytes runtime,
    u32 host_archive) on cpu {
    let sources=archive_file_sources(files);
    if (files.members!=0u64 && sources==address()) {
        return outcome_message(alloc_host_lit("静态库输入内存分配失败"));
    }
    let product=host_archive != 0 ? collect_host_archive(sources,files.members,format,runtime)
        : collect_module_archive(sources,files.members,format);
    if (sources!=address()) { HeapFree(GetProcessHeap(),0,sources); }

    let written=product.written;
    if (product.failed_member.bytes!=address() || written.archive!=0 || written.imports!=0 || written.coff!=0) {
        if (written.bytes.data!=address()) { release_host_bytes(written.bytes.data); }
        return archive_product_error(product);
    }
    let parent=canonical_parent_length(output);
    let status=parent==0u64 ? 0 : create_output_directories(output.data,parent);
    let result=status!=0 ? HostWriteResult(HostWriteKind::OpenError,status)
        : write_host_output(output.data,output.length,written.bytes.data,written.bytes.length);
    release_host_bytes(written.bytes.data);
    return ArchivePathOutcome(ArchivePathKind::Output,0,result,HostReadError(0,0),
        empty_host_bytes(),empty_host_bytes());
}

extern "C" ArchivePathOutcome write_archive_paths(address paths,u64 count,UnitSpan output,u64 format,
    BindingBytes runtime,u32 host_archive) on cpu {
    ArchiveFiles files=ArchiveFiles(address(),0u64,0u64);
    ArchivePathOutcome outcome=ArchivePathOutcome(ArchivePathKind::Output,0,empty_write_result(),
        HostReadError(0,0),empty_host_bytes(),empty_host_bytes());
    let opened=collect_archive_files(paths,count,files,outcome);
    if (opened) {
        outcome=publish_archive_files(files,output,format,runtime,host_archive);
    }
    release_archive_files(files);
    return outcome;
}
