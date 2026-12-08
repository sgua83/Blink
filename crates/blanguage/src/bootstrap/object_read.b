module bootstrap.object_read;
import blink.windows.coff;
import bootstrap.metadata_read;
import bootstrap.bindings;
import bootstrap.coff;
import bootstrap.coff_format;
import bootstrap.coff_write;
import bootstrap.archive;
import bootstrap.names;
import bootstrap.build_digest;
import blink.text_core;

const u8 SYMBOL_IMPORT = u8(2);
const u8 SYMBOL_INVALID_IMPORT = u8(3);

ReadBytes empty_bytes() on cpu {return ReadBytes(unsafe_address(0u64),0u64);}
u32 byte_at(ReadBytes bytes,u64 index) on cpu {
    return u32(unsafe_position<u8>(unsafe_address(address_bits(bytes.bytes)+index)));
}
ReadBytes part(ReadBytes bytes,u64 start,u64 length) on cpu {
    return ReadBytes(unsafe_address(address_bits(bytes.bytes)+start),length);
}
bool matches<const N: u32>(ReadBytes value,read array<u8,N> pattern,bool whole) on cpu {
    if(whole && value.length!=u64(N)){return false;}
    if(value.length<u64(N)){return false;}
    for(index in 0..N){if(byte_at(value,u64(index))!=u32(pattern[index])){return false;}}
    return true;
}
address row_address(ObjectRows rows,u64 index) on cpu {
    return unsafe_address(address_bits(rows.values)+index*size_of<ObjectSection>());
}
ObjectSection row_at(ObjectRows rows,u64 index) on cpu {
    return unsafe_position<ObjectSection>(row_address(rows,index));
}
enum SectionKind : u32 { Code = 0; Metadata = 1; Runtime = 2; Build = 3; };
SectionKind section_kind(ReadBytes name) on cpu {
    array<u8,7> meta = array<u8,7>(u8(46),u8(98),u8(108),u8(109),u8(101),u8(116),u8(97));
    array<u8,5> runtime = array<u8,5>(u8(46),u8(98),u8(108),u8(114),u8(116));
    array<u8,8> build = array<u8,8>(u8(46),u8(98),u8(108),u8(98),u8(117),u8(105),u8(108),u8(100));
    if (matches<7>(name, meta, true)) { return SectionKind::Metadata; }
    if (matches<5>(name, runtime, true)) { return SectionKind::Runtime; }
    if (matches<8>(name, build, true)) { return SectionKind::Build; }
    return SectionKind::Code;
}
ObjectSectionResult logical_section(ReadBytes input, ReadBytes headers, u64 index,
    inout u64 mapped, inout ObjectParts parts, inout ReadSymbols table) on cpu {
    ReadSection row = resolved_section_with_symbols(input, headers, index, table);
    ObjectSection value = ObjectSection(row.name,row.bytes,row.flags,row.relocations,row.relocation_count,0u64,row.zero_fill,unsafe_address(0u64),0u64);
    if (row.error != 0) { return ObjectSectionResult(value, row.error); }
    let kind = section_kind(row.name);
    if (kind == SectionKind::Metadata) {
        if (address_bits(parts.metadata.bytes) == 0u64) { parts.metadata = row.bytes; }
    } else if (kind == SectionKind::Runtime) {
        if (address_bits(parts.runtime.bytes) == 0u64) { parts.runtime = row.bytes; }
    } else if (kind == SectionKind::Build) {
        if (parts.build_section == 0u64) { parts.build_section = index + 1u64; }
    } else {
        mapped += 1u64;
        value.mapped = mapped;
    }
    return ObjectSectionResult(value, 0);
}
address definition_address(address definitions,u64 index) on cpu {
    return unsafe_address(address_bits(definitions)+index*4u64);
}
ObjectSymbolResult object_symbol(
    ReadBytes input,ReadSymbols table,u64 index,address definitions,u64 definition_count
) on cpu {
    ReadSymbol row=symbol(input,table,index);
    u8 external=u8(0);
    if(row.storage==2u64){external=u8(1);}
    ObjectSymbol primary=ObjectSymbol(row.name,u32(row.value),i16(row.section),external,u8(row.function));
    if(row.storage==3u64 && row.section>i64(0) && u64(row.section)<=definition_count && row.auxiliary!=0u64){
        address slot=definition_address(definitions,u64(row.section)-1u64);
        unsafe_position<SectionDefinition>(slot)=SectionDefinition(u16(row.owner),u8(row.selection),u8(1));
    }
    return ObjectSymbolResult(primary,row.next,row.error);
}

bool defined_external(ObjectSymbol value) on cpu {
    return value.external!=u8(0)&&value.section>i16(0);
}

struct ObjectSectionResult {ObjectSection value;u32 error;};
struct ObjectSymbolResult {ObjectSymbol value;u64 next;u32 error;};

ObjectScanStatus scan_sections(ReadBytes input, ReadBytes headers, address rows, address loadable,
    inout ObjectParts parts, inout ReadSymbols table, address context, cfn<u32,address,ReadBytes> validate) on cpu
    requires nonzero(validate) {
    u64 mapped = 0u64;
    u64 count = headers.length / 40u64;
    bool keep_rows = address_bits(rows) != 0u64;
    bool keep_loadable = address_bits(loadable) != 0u64;
    u64 index = 0u64;
    while (index < count) {
        let section = logical_section(input, headers, index, mapped, parts, table);
        if (section.error != 0) { return ObjectScanStatus(section.error, 0); }
        if (validate(context, section.value.name) == 0) { return ObjectScanStatus(0, 0); }
        if (keep_rows) {
            address slot = unsafe_address(address_bits(rows) + index * size_of<ObjectSection>());
            unsafe_position<ObjectSection>(slot) = section.value;
        } else if (keep_loadable) {
            address slot = unsafe_address(address_bits(loadable) + index);
            unsafe_position<u8>(slot) = section.value.mapped != 0u64 ? u8(1) : u8(0);
        }
        index += 1u64;
    }
    return ObjectScanStatus(0, 1);
}

ObjectScanStatus object_sections(ReadBytes input,ReadBytes headers,address rows,
    inout ObjectParts parts,inout ReadSymbols table,address context,cfn<u32,address,ReadBytes> validate) on cpu
    requires nonzero(validate) {
    return scan_sections(input,headers,rows,address(),parts,table,context,validate);
}

extern "C" address malloc(u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address bytes) on cpu from "ucrtbase.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

extern "C" void discard_archive_names(address context,MetaNameGroup group,ReadBytes name,u64 tag) on cpu {}

ArchiveExportScan archive_kind(ReadBytes metadata,u64 format) on cpu {
    if(metadata.bytes==address()){return ArchiveExportScan(0,0,ArchiveExportState::MissingMetadata);}
    MetaCursor cursor=MetaCursor(metadata,0u64);
    MetaPrefix result=prefix(cursor,format,MetaNameSink(address(),c_function(discard_archive_names),0));
    ArchiveExportState state=result.header.kind==2u64 ? ArchiveExportState::Module : ArchiveExportState::Other;
    return ArchiveExportScan(0,result.header.error,state);
}

ArchiveExportScan select_archive_exports(ReadBytes input,ReadBytes headers,u64 format,
    address loadable,u64 section_count,ArchiveExportSink sink) on cpu
    requires nonzero(sink.validate) requires nonzero(sink.emit) {
    ObjectParts parts=ObjectParts(empty_bytes(),empty_bytes(),0u64);
    ReadSymbols table=ReadSymbols(empty_bytes(),0u64,0u64,0);
    ObjectScanStatus scanned=scan_sections(input,headers,address(),loadable,parts,table,sink.names,sink.validate);
    if(scanned.complete==0){return ArchiveExportScan(scanned.error,0,ArchiveExportState::Other);}
    ArchiveExportScan kind=archive_kind(parts.metadata,format);
    if(kind.metadata_error!=0||kind.state!=ArchiveExportState::Module){return kind;}

    if(table.strings.bytes==address()){table=symbols(input);}
    if(table.error!=0){return ArchiveExportScan(table.error,0,ArchiveExportState::Other);}
    u64 index=0u64;
    while(index<table.count){
        ObjectSymbolResult primary=object_symbol(input,table,index,address(),0u64);
        if(primary.error!=0){return ArchiveExportScan(primary.error,0,ArchiveExportState::Other);}
        ObjectSymbol value=primary.value;
        if(sink.validate(sink.names,value.name)==0){return ArchiveExportScan(0,0,ArchiveExportState::Other);}
        // Continue validating physical symbols after capturing an invalid export.
        if(defined_external(value)&&kind.state==ArchiveExportState::Module){
            u64 section=u64(value.section);
            if(section>section_count||byte_at(ReadBytes(loadable,section_count),section-1u64)==0){
                kind.state=ArchiveExportState::InvalidSection;
            }else{
                sink.emit(sink.context,value.name);
            }
        }
        index=primary.next;
    }
    return kind;
}

extern "C" ArchiveExportScan archive_exports(ReadBytes input,ReadBytes headers,u64 format,ArchiveExportSink sink) on cpu
    requires nonzero(sink.validate) requires nonzero(sink.emit) {
    u64 section_count=headers.length/40u64;
    address loadable=malloc(section_count);
    if(loadable==address()&&section_count!=0u64){
        return ArchiveExportScan(0,0,ArchiveExportState::Allocation);
    }
    ArchiveExportScan result=select_archive_exports(input,headers,format,loadable,section_count,sink);
    free(loadable);
    return result;
}

extern "C" ObjectScanStatus object_metadata_sections(ReadBytes input, ReadBytes headers, u32 include_runtime,
    inout ObjectParts parts, inout ReadSymbols table, address context, cfn<u32,address,ReadBytes> validate) on cpu
    requires nonzero(validate) {
    u64 index = 0u64;
    u64 count = headers.length / 40u64;
    while (index < count) {
        let name = section_name_with_symbols(input, headers, index, table);
        if (name.error != 0) { return ObjectScanStatus(name.error, 0); }
        if (validate(context, name.bytes) == 0) { return ObjectScanStatus(0, 0); }
        let kind = section_kind(name.bytes);
        bool metadata = kind == SectionKind::Metadata;
        if ((metadata && address_bits(parts.metadata.bytes) == 0u64)
            || (include_runtime != 0 && kind == SectionKind::Runtime && address_bits(parts.runtime.bytes) == 0u64)) {
            let row = section(input, headers, index);
            if (row.error != 0) { return ObjectScanStatus(row.error, 0); }
            if (metadata) { parts.metadata = row.bytes; }
            else { parts.runtime = row.bytes; }
        }
        index += 1u64;
    }
    return ObjectScanStatus(0, 1);
}

extern "C" ObjectScanStatus object_definitions(ReadBytes input, ReadSymbols table, address context,
    cfn<u32,address,ReadBytes> consume) on cpu requires nonzero(consume) {
    u64 index = 0u64;
    while (true) {
        let row = next_export(input, table, index);
        if (row.error != 0) { return ObjectScanStatus(row.error, 0); }
        if (row.bytes.bytes == address()) { return ObjectScanStatus(0, 1); }
        if (consume(context, row.bytes) == 0) { return ObjectScanStatus(0, 0); }
    }
}

address reuse_name_at(address rows, u64 index) on cpu {
    return unsafe_address(address_bits(rows) + index * size_of<ReuseName>());
}

i32 compare_reuse_name(ReadBytes left, ReadBytes right) on cpu {
    return bytes_compare(BindingBytes(left.bytes, left.length), BindingBytes(right.bytes, right.length));
}

extern "C" bool reuse_name_before(address left, address right, address unused) on cpu {
    return compare_reuse_name(unsafe_position<ReuseName>(left).name,
        unsafe_position<ReuseName>(right).name) < 0;
}

ObjectScanStatus retain_reuse_import_names(ReadBytes input, ReadSymbols table, address rows,
    inout u64 count, address context, cfn<u32,address,ReadBytes> validate) on cpu requires nonzero(validate) {
    u64 index = 1u64;
    while (index < count) {
        if (reuse_name_before(reuse_name_at(rows, index), reuse_name_at(rows, index - 1u64), address())) {
            sort_rows<array<u64,3>>(rows, count, address(), c_function(reuse_name_before));
            break;
        }
        index += 1u64;
    }

    u64 symbol = 0u64;
    while (true) {
        let row = next_export(input, table, symbol);
        if (row.error != 0) { return ObjectScanStatus(row.error, 0); }
        if (row.bytes.bytes == address()) { break; }
        if (validate(context, row.bytes) == 0) { return ObjectScanStatus(0, 0); }
        u64 start = 0u64;
        u64 end = count;
        while (start < end) {
            let middle = start + (end - start) / 2u64;
            let name = unsafe_position<ReuseName>(reuse_name_at(rows, middle)).name;
            if (compare_reuse_name(name, row.bytes) < 0) { start = middle + 1u64; }
            else { end = middle; }
        }
        if (start < count) {
            let slot = reuse_name_at(rows, start);
            if (compare_reuse_name(unsafe_position<ReuseName>(slot).name, row.bytes) == 0) {
                unsafe_position<ReuseName>(slot).defined = 1u64;
            }
        }
    }

    ReadBytes previous = empty_bytes();
    u64 retained = 0u64;
    index = 0u64;
    while (index < count) {
        let row = unsafe_position<ReuseName>(reuse_name_at(rows, index));
        if (previous.bytes == address() || compare_reuse_name(previous, row.name) != 0) {
            previous = row.name;
            if (row.defined == 0u64) {
                unsafe_position<ReuseName>(reuse_name_at(rows, retained)) = row;
                retained += 1u64;
            }
        }
        index += 1u64;
    }
    count = retained;
    return ObjectScanStatus(0, 1);
}

extern "C" ReuseRead reuse_import_names(ReadBytes input, ReadSymbols table, MetaCursor bindings,
    u64 binding_count, address context, cfn<u32,address,ReadBytes> validate) on cpu requires nonzero(validate) {
    // Each binding has two four-byte length fields, even when both ranges are empty.
    u64 capacity = min(binding_count, (bindings.input.length - bindings.position) / 8u64);
    address rows = address();
    if (capacity != 0u64) {
        rows = malloc(capacity * size_of<ReuseName>());
        if (rows == address()) { abort(); }
    }
    ReuseRead output = ReuseRead(ReuseNames(rows,0u64),table,0,0);
    MetaCursor cursor = bindings;
    u64 index = 0u64;
    while (index < binding_count) {
        let item = binding(cursor);
        if (item.error != 0) {
            output.metadata_error = item.error;
            return output;
        }
        if (validate(context,item.name) == 0) { return output; }
        unsafe_position<ReuseName>(reuse_name_at(rows,index)) = ReuseName(item.name,0u64);
        index += 1u64;
    }

    if (output.table.strings.bytes == address()) { output.table = symbols(input); }
    if (output.table.error != 0) {
        output.object_error = output.table.error;
        return output;
    }
    u64 retained = binding_count;
    let status = retain_reuse_import_names(input,output.table,rows,retained,context,validate);
    output.object_error = status.error;
    if (status.complete != 0) { output.names.count = retained; }
    return output;
}

extern "C" void release_reuse_names(address rows) on cpu { free(rows); }

ObjectScanStatus object_symbols(ReadBytes input, ReadSymbols table, address rows,
    address definitions, u64 definition_count, address context,
    cfn<u32,address,ReadBytes,u64> consume) on cpu requires nonzero(consume) {
    u64 index = 0u64;
    bool keep_rows = address_bits(rows) != 0u64;
    let auxiliary = ObjectSymbol(empty_bytes(), 0, i16(0), u8(0), u8(0));
    while (index < table.count) {
        let primary = object_symbol(input, table, index, definitions, definition_count);
        if (primary.error != 0) { return ObjectScanStatus(primary.error, 0); }
        let value = primary.value;
        u64 export_section = defined_external(value) ? u64(value.section) : 0u64;
        if (consume(context, value.name, export_section) == 0) { return ObjectScanStatus(0, 0); }
        if (keep_rows) {
            address slot = unsafe_address(address_bits(rows) + index * size_of<ObjectSymbol>());
            unsafe_position<ObjectSymbol>(slot) = value.section <= i16(0) ? undefined_symbol(value) : value;
            index += 1u64;
            while (index < primary.next) {
                address next = unsafe_address(address_bits(rows) + index * size_of<ObjectSymbol>());
                unsafe_position<ObjectSymbol>(next) = auxiliary;
                index += 1u64;
            }
        }
        index = primary.next;
    }
    return ObjectScanStatus(0, 1);
}

struct ObjectAssociation {u64 present;u64 owner;u32 error;};
ObjectAssociation association(ObjectRows rows,address definitions,u64 index) on cpu {
    SectionDefinition definition=unsafe_position<SectionDefinition>(definition_address(definitions,index));
    if(definition.present==u8(0)){return ObjectAssociation(0u64,0u64,16);}
    u64 selection=u64(definition.selection);
    u64 owner=u64(definition.owner);
    if(selection==1u64){return ObjectAssociation(0u64,0u64,0);}
    if(selection!=5u64){return ObjectAssociation(0u64,0u64,4);}
    if(owner==0u64){return ObjectAssociation(0u64,0u64,1);}
    if(owner>rows.count){return ObjectAssociation(0u64,0u64,2);}
    ObjectSection value=row_at(rows,owner-1u64);
    if(value.mapped==0u64){return ObjectAssociation(0u64,0u64,2);}
    if((value.flags&4096u64)==0u64){return ObjectAssociation(0u64,0u64,3);}
    return ObjectAssociation(1u64,value.mapped-1u64,0);
}
HostBuildSection host_build_error(HostBuildError error) on cpu {
    return HostBuildSection(0u64,0u64,0u64,0u64,0u64,0u64,error);
}

HostBuildSection host_build_section(ReadBytes input,ReadBytes headers,u64 index,
    read ObjectSection build,u64 symbols) on cpu {
    if(build.zero_fill>input.length){return host_build_error(HostBuildError::Truncated);}
    u64 start=address_bits(build.bytes.bytes)-address_bits(input.bytes);
    u64 end=start+build.bytes.length+build.zero_fill;
    if(start<20u64+headers.length||end>symbols){return host_build_error(HostBuildError::Placement);}
    let runtime=".blrt\0\0\0";
    u64 following=(index+1u64)*40u64;
    while(following<headers.length){
        if(!matches<8>(part(headers,following,8u64),runtime,true)){
            return host_build_error(HostBuildError::Placement);
        }
        following+=40u64;
    }
    u64 removed=40u64+end-start;
    return HostBuildSection(index,headers.length/40u64-1u64,start,end,symbols-removed,input.length-removed,HostBuildError::None);
}

extern "C" void RtlMoveMemory(address to,address from,usize bytes) on cpu from "KERNEL32.dll";

void write_host_member(ReadBytes input,read HostBuildSection build,address output) on cpu {
    u64 prefix=20u64+build.index*40u64;
    u64 body=prefix+40u64;
    u64 middle=build.start-body;
    RtlMoveMemory(output,input.bytes,prefix);
    RtlMoveMemory(unsafe_address(address_bits(output)+prefix),part(input,body,middle).bytes,middle);
    RtlMoveMemory(unsafe_address(address_bits(output)+prefix+middle),part(input,build.end,input.length-build.end).bytes,
        input.length-build.end);
    host_headers(output,build.sections,build.symbols,build.end,build.end-build.start);
}

u64 host_header_offset(ReadBytes headers,u64 index) on cpu {
    return u64(byte_at(headers,index))|u64(byte_at(headers,index+1u64))<<8u64|
        u64(byte_at(headers,index+2u64))<<16u64|u64(byte_at(headers,index+3u64))<<24u64;
}
extern "C" void entry_image_name(DigestField source, DigestField root, DigestField entry,
    DigestField target, address output) on cpu {
    DigestState state = sha256_start();
    digest_field(state, source);
    digest_field(state, root);
    digest_field(state, entry);
    digest_field(state, target);
    array<u8,32> digest = array<u8,32>(u8(0));
    address bytes = address_of(digest[0]);
    sha256_finish(state, bytes);
    write_hexadecimal(bytes, 32u64, output);
    let suffix = unsafe_address(address_bits(output) + 64u64);
    unsafe_position<array<u8,5>>(suffix) = ".blbi";
}

void host_digest_field(inout DigestState digest,ReadBytes field) on cpu {
    digest_field(digest,DigestField(field.bytes,field.length));
}

struct HostBuildPlan {HostBuildSection section;bool present;};

void host_member_identity(ReadBytes input,ReadBytes headers,HostBuildPlan build,address output) on cpu {
    DigestState digest=sha256_start();
    bool remove=build.present;
    HostBuildSection trim=build.section;
    u64 data=20u64+headers.length;
    let short_name=".blbuild";
    u64 skipped=headers.length;
    if(remove&&matches<8>(part(headers,trim.index*40u64,8u64),short_name,true)){
        skipped=trim.index*40u64;
    }
    u64 header=0u64;
    while(header<headers.length){
        if(header!=skipped){
            host_digest_field(digest,part(headers,header,20u64));
            u64 field=20u64;
            while(field<32u64){
                u64 offset=host_header_offset(headers,header+field);
                if(remove&&offset>=trim.end){offset-=trim.end-trim.start;}
                u64 normalized=offset>=data ? offset-data : 0u64;
                digest_field(digest,DigestField(address_of(normalized),8u64));
                field+=4u64;
            }
            host_digest_field(digest,part(headers,header+32u64,8u64));
        }
        header+=40u64;
    }
    if(remove){
        sha256_update(digest,part(input,data,trim.start-data).bytes,trim.start-data);
        sha256_update(digest,part(input,trim.end,input.length-trim.end).bytes,input.length-trim.end);
    }else{
        sha256_update(digest,part(input,data,input.length-data).bytes,input.length-data);
    }
    array<u8,32> bytes=array<u8,32>(u8(0));
    let scratch=address_of(bytes[0]);
    sha256_finish(digest,scratch);
    write_hexadecimal(scratch,32u64,output);
}

enum HostArchiveMode:u32 {Borrow=0;Group=1;Materialize=2;};
struct HostGroupCreate {address groups;u32 error;};
struct HostPlainExports {address symbols;u32 error;};

HostArchiveMode host_archive_mode(ObjectRows rows,ObjectSymbols symbols,BindingBytes runtime) on cpu {
    u64 index=0u64;
    while(index<rows.count){
        ObjectSection row=row_at(rows,index);
        if(row.mapped!=0u64 && needs_body(row.flags,row.relocation_count)!=0){return HostArchiveMode::Materialize;}
        index+=1u64;
    }

    index=0u64;
    while(index<symbols.count){
        address slot=unsafe_address(address_bits(symbols.values)+index*size_of<ObjectSymbol>());
        ObjectSymbol symbol=unsafe_position<ObjectSymbol>(slot);
        if(symbol.external!=u8(0) && symbol.section<=i16(0)){
            if(symbol.role!=SYMBOL_IMPORT || bytes_compare(BindingBytes(symbol.name.bytes,u64(symbol.value)),runtime)==0){
                return HostArchiveMode::Group;
            }
        }
        index+=1u64;
    }
    return HostArchiveMode::Borrow;
}

struct HostSection {u64 owner;u64 member;u64 local;};
struct HostGroupJoin {u64 first;u32 error;};
address host_section(address output,u64 index) on cpu {
    return unsafe_address(address_bits(output)+index*size_of<HostSection>());
}

struct HostGroupResult {u64 count;u32 error;};
struct HostGroupRange {u64 start;u64 count;};
struct HostGroupState {u64 start;u64 end;u64 seen;u64 required;};
struct HostGroupSpan {address rows;u64 count;};
struct HostSymbolView {HostGroupSpan external;HostGroupSpan anchors;};
struct HostSymbolStore {HostBuffer external;address anchors;};

address ensure_host_symbols(inout address owner) on cpu {
    if(owner==address()){
        owner=malloc(size_of<HostSymbolStore>());
        if(owner!=address()){
            unsafe_position<HostSymbolStore>(owner)=HostSymbolStore(HostBuffer(address(),0u64,0u64),address());
        }
    }
    return owner;
}

void host_release_symbols(address symbols) on cpu {
    if(symbols!=address()){
        HostSymbolStore store=unsafe_position<HostSymbolStore>(symbols);
        free(store.external.rows);
        free(store.anchors);
        free(symbols);
    }
}

struct HostGroupWork {
    ObjectRows source;
    u64 sections;
    u64 groups;
    address positions;
    address group_ranges;
    address physical;
    address relocations;
    address states;
    address exports;
    bool allocation_failed;
};
extern "C" address realloc(address bytes,u64 size) on cpu from "ucrtbase.dll";

HostGroupResult host_groups(ObjectRows rows,address definitions,address output,u64 count) on cpu {
    u64 unassigned=18446744073709551615u64;
    u64 index=0u64;
    while(index<rows.count){
        ObjectSection row=row_at(rows,index);
        if(row.mapped!=0u64){
            u64 owner=0u64;
            if((row.flags&4096u64)!=0u64){
                ObjectAssociation edge=association(rows,definitions,index);
                if(edge.error!=0){return HostGroupResult(0u64,edge.error);}
                if(edge.present!=0u64){owner=edge.owner+1u64;}
            }
            unsafe_position<HostSection>(host_section(output,row.mapped-1u64))=HostSection(owner,unassigned,0u64);
        }
        index+=1u64;
    }

    // Close the original owner chain in the final row. The count is outside
    // the logical index range and marks entries on the current walk.
    index=0u64;
    while(index<count){
        u64 current=index;
        address at=host_section(output,current);
        while(unsafe_position<HostSection>(at).member==unassigned){
            u64 owner=unsafe_position<HostSection>(at).owner;
            if(owner==0u64){
                unsafe_position<HostSection>(at).member=current;
                break;
            }
            unsafe_position<HostSection>(at).member=count;
            current=owner-1u64;
            at=host_section(output,current);
        }
        u64 root=unsafe_position<HostSection>(at).member;
        if(root==count){return HostGroupResult(0u64,22);}
        at=host_section(output,index);
        while(unsafe_position<HostSection>(at).member==count){
            unsafe_position<HostSection>(at).member=root;
            at=host_section(output,unsafe_position<HostSection>(at).owner-1u64);
        }
        index+=1u64;
    }

    // Until projection into members, local holds the root's group number plus one.
    u64 groups=0u64;
    index=0u64;
    while(index<count){
        address at=host_section(output,index);
        address root=host_section(output,unsafe_position<HostSection>(at).member);
        u64 member=unsafe_position<HostSection>(root).local;
        if(member==0u64){
            groups+=1u64;
            member=groups;
            unsafe_position<HostSection>(root).local=member;
        }
        unsafe_position<HostSection>(at).member=member-1u64;
        index+=1u64;
    }
    return HostGroupResult(groups,0);
}

address host_group_state(address states,u64 group) on cpu {
    return unsafe_address(address_bits(states)+group*size_of<HostGroupState>());
}
address host_group_word(address words,u64 index) on cpu {
    return unsafe_address(address_bits(words)+index*size_of<u64>());
}
address host_group_range(address ranges,u64 group) on cpu {
    return unsafe_address(address_bits(ranges)+group*size_of<HostGroupRange>());
}
address host_relocation_span(HostGroupWork work,u64 section) on cpu {
    return unsafe_address(address_bits(work.relocations)+section*size_of<HostBuffer>());
}

void project_host_groups(HostGroupWork work) on cpu {
    u64 member=0u64;
    while(member<work.groups){
        unsafe_position<HostGroupRange>(host_group_range(work.group_ranges,member))=HostGroupRange(0u64,0u64);
        member+=1u64;
    }
    u64 section=0u64;
    while(section<work.sections){
        HostSection position=unsafe_position<HostSection>(host_section(work.positions,section));
        unsafe_position<HostGroupRange>(host_group_range(work.group_ranges,position.member)).count+=1u64;
        section+=1u64;
    }
    u64 start=0u64;
    member=0u64;
    while(member<work.groups){
        address range=host_group_range(work.group_ranges,member);
        unsafe_position<HostGroupRange>(range).start=start;
        start+=unsafe_position<HostGroupRange>(range).count;
        unsafe_position<HostGroupRange>(range).count=0u64;
        member+=1u64;
    }

    u64 index=0u64;
    while(index<work.source.count){
        u64 mapped=row_at(work.source,index).mapped;
        if(mapped!=0u64){
            address position=host_section(work.positions,mapped-1u64);
            address range=host_group_range(work.group_ranges,unsafe_position<HostSection>(position).member);
            u64 local=unsafe_position<HostGroupRange>(range).count;
            u64 entry=unsafe_position<HostGroupRange>(range).start+local;
            unsafe_position<u64>(host_group_word(work.physical,entry))=index;
            unsafe_position<HostSection>(position).local=local;
            unsafe_position<HostGroupRange>(range).count=local+1u64;
        }
        index+=1u64;
    }
}

HostGroupCreate host_group_create(ObjectRows rows,address definitions,bool needs_body) on cpu {
    u64 at=rows.count;
    u64 sections=0u64;
    while(at!=0u64&&sections==0u64){
        at-=1u64;
        sections=row_at(rows,at).mapped;
    }
    u64 work_bytes=size_of<HostGroupWork>();
    u64 position_bytes=sections*size_of<HostSection>();
    u64 range_bytes=sections*size_of<HostGroupRange>();
    u64 member_bytes=sections*size_of<u64>();
    u64 relocation_bytes=sections*size_of<HostBuffer>();
    u64 state_bytes=sections*size_of<HostGroupState>();
    u64 export_bytes=sections*size_of<address>();
    address storage=malloc(work_bytes+position_bytes+range_bytes+member_bytes+relocation_bytes+state_bytes+export_bytes);
    if(storage==address()){return HostGroupCreate(address(),23);}
    address positions=unsafe_address(address_bits(storage)+work_bytes);
    HostGroupResult plan=host_groups(rows,definitions,positions,sections);
    if(plan.error!=0||(plan.count<2u64&&!needs_body)){
        free(storage);
        return HostGroupCreate(address(),plan.error);
    }
    address ranges=unsafe_address(address_bits(positions)+position_bytes);
    address physical=unsafe_address(address_bits(ranges)+range_bytes);
    address relocations=unsafe_address(address_bits(physical)+member_bytes);
    address states=unsafe_address(address_bits(relocations)+relocation_bytes);
    address exports=unsafe_address(address_bits(states)+state_bytes);
    HostGroupWork work=HostGroupWork(rows,sections,plan.count,positions,ranges,physical,relocations,states,exports,false);
    u64 member=0u64;
    while(member<plan.count){
        unsafe_position<address>(host_group_word(exports,member))=address();
        member+=1u64;
    }
    u64 section=0u64;
    while(section<sections){
        unsafe_position<HostBuffer>(host_relocation_span(work,section))=HostBuffer(address(),0u64,0u64);
        section+=1u64;
    }
    project_host_groups(work);
    unsafe_position<HostGroupWork>(storage)=work;
    return HostGroupCreate(storage,0);
}

void host_group_destroy(address groups,HostGroupWork work) on cpu {
    u64 section=0u64;
    while(section<work.sections){
        free(unsafe_position<HostBuffer>(host_relocation_span(work,section)).rows);
        section+=1u64;
    }
    u64 member=0u64;
    while(member<work.groups){
        host_release_symbols(unsafe_position<address>(host_group_word(work.exports,member)));
        member+=1u64;
    }
    free(groups);
}

HostGroupSpan group_members(HostGroupWork work,u64 member) on cpu {
    HostGroupRange span=unsafe_position<HostGroupRange>(host_group_range(work.group_ranges,member));
    return HostGroupSpan(host_group_word(work.physical,span.start),span.count);
}

HostGroupSpan group_relocations(HostGroupWork work,u64 section) on cpu {
    HostBuffer span=unsafe_position<HostBuffer>(host_relocation_span(work,section));
    return HostGroupSpan(span.rows,span.count);
}

bool reserve_host_record(inout HostBuffer span,u64 stride) on cpu requires nonzero(stride) {
    if(span.count<span.capacity){return true;}
    u64 limit=18446744073709551615u64/stride;
    if(span.count==limit){return false;}
    u64 capacity=span.capacity<=limit/2u64&&span.capacity!=0u64 ? span.capacity*2u64 : span.count+1u64;
    address rows=realloc(span.rows,capacity*stride);
    if(rows==address()){return false;}
    span.rows=rows;
    span.capacity=capacity;
    return true;
}

void host_group_append(address groups,u64 section,u64 offset,u32 kind,ObjectTarget target) on cpu {
    HostGroupWork work=unsafe_position<HostGroupWork>(groups);
    if(work.allocation_failed){return;}
    address slot=host_relocation_span(work,section);
    HostBuffer span=unsafe_position<HostBuffer>(slot);
    if(!reserve_host_record(span,size_of<BindingRelocation>())){
        unsafe_position<HostGroupWork>(groups).allocation_failed=true;
        return;
    }
    u16 binding=u16(0);
    if(target.kind!=0u64){binding=target.kind==1u64 ? u16(2) : u16(1);}
    address at=unsafe_address(address_bits(span.rows)+span.count*size_of<BindingRelocation>());
    unsafe_position<BindingRelocation>(at)=BindingRelocation(offset,u16(kind),binding,u32(target.value),target.section,
        BindingBytes(target.name.bytes,target.name.length),BindingBytes(target.dll.bytes,target.dll.length));
    span.count+=1u64;
    unsafe_position<HostBuffer>(slot)=span;
}

void reverse_host_links(HostGroupWork input,BindingBytes runtime,address edges,bool fill) on cpu {
    u64 member=0u64;
    while(member<input.groups){
        HostGroupSpan sections=group_members(input,member);
        u64 section=0u64;
        while(section<sections.count){
            u64 physical=unsafe_position<u64>(host_group_word(sections.rows,section));
            u64 logical=row_at(input.source,physical).mapped-1u64;
            HostGroupSpan relocations=group_relocations(input,logical);
            u64 i=0u64;
            while(i<relocations.count){
                address pos=unsafe_address(address_bits(relocations.rows)+i*size_of<BindingRelocation>());
                BindingRelocation relocation=unsafe_position<BindingRelocation>(pos);
                if(relocation.target==u16(0)){
                    u64 destination=unsafe_position<HostSection>(host_section(input.positions,relocation.section)).member;
                    address at=host_group_state(input.states,destination);
                    if(destination!=member && unsafe_position<HostGroupState>(at).seen!=member+1u64){
                        unsafe_position<HostGroupState>(at).seen=member+1u64;
                        u64 next=unsafe_position<HostGroupState>(at).end;
                        if(fill){unsafe_position<u64>(host_group_word(edges,next))=member;}
                        unsafe_position<HostGroupState>(at).end=next+1u64;
                    }
                }else if(!fill && (relocation.target==u16(1) || bytes_compare(relocation.dll,runtime)==0)){
                    unsafe_position<HostGroupState>(host_group_state(input.states,member)).required=1u64;
                }
                i+=1u64;
            }
            section+=1u64;
        }
        member+=1u64;
    }
}

HostGroupJoin host_group_join(address groups,BindingBytes runtime) on cpu {
    HostGroupWork input=unsafe_position<HostGroupWork>(groups);
    if(input.allocation_failed){return HostGroupJoin(input.groups,23);}
    u64 member=0u64;
    while(member<input.groups){
        unsafe_position<HostGroupState>(host_group_state(input.states,member))=HostGroupState(0u64,0u64,0u64,0u64);
        member+=1u64;
    }
    reverse_host_links(input,runtime,address(),false);
    u64 edges_count=0u64;
    member=0u64;
    while(member<input.groups){
        address at=host_group_state(input.states,member);
        u64 start=edges_count;
        edges_count+=unsafe_position<HostGroupState>(at).end;
        unsafe_position<HostGroupState>(at).start=start;
        unsafe_position<HostGroupState>(at).end=start;
        unsafe_position<HostGroupState>(at).seen=0u64;
        member+=1u64;
    }
    address edges=malloc(edges_count*size_of<u64>());
    if(edges==address()&&edges_count!=0u64){return HostGroupJoin(input.groups,23);}
    reverse_host_links(input,runtime,edges,true);

    // Counting and filling use the stamp. Once filled, the same word
    // links groups that still need to propagate their external dependency.
    u64 pending=0u64;
    member=0u64;
    while(member<input.groups){
        address at=host_group_state(input.states,member);
        if(unsafe_position<HostGroupState>(at).required!=0u64){
            unsafe_position<HostGroupState>(at).seen=pending;
            pending=member+1u64;
        }
        member+=1u64;
    }
    while(pending!=0u64){
        HostGroupState group=unsafe_position<HostGroupState>(host_group_state(input.states,pending-1u64));
        pending=group.seen;
        u64 i=group.start;
        while(i<group.end){
            u64 dependent=unsafe_position<u64>(host_group_word(edges,i));
            address at=host_group_state(input.states,dependent);
            if(unsafe_position<HostGroupState>(at).required==0u64){
                unsafe_position<HostGroupState>(at).required=1u64;
                unsafe_position<HostGroupState>(at).seen=pending;
                pending=dependent+1u64;
            }
            i+=1u64;
        }
    }

    free(edges);
    u64 first=input.groups;
    u64 closed=0u64;
    member=0u64;
    while(member<input.groups){
        if(unsafe_position<HostGroupState>(host_group_state(input.states,member)).required==0u64){
            if(closed==0u64){first=member;}
            closed+=1u64;
        }
        member+=1u64;
    }
    if(closed<2u64){return HostGroupJoin(input.groups,0);}

    u64 section=0u64;
    while(section<input.sections){
        address position=host_section(input.positions,section);
        member=unsafe_position<HostSection>(position).member;
        if(unsafe_position<HostGroupState>(host_group_state(input.states,member)).required==0u64){
            unsafe_position<HostSection>(position).member=first;
        }
        section+=1u64;
    }
    project_host_groups(input);
    return HostGroupJoin(first,0);
}

struct HostAnchorPatch { address relocation; u64 member; u64 section; u64 value; };

address host_patch_address(address rows,u64 index) on cpu {
    return unsafe_address(address_bits(rows)+index*size_of<HostAnchorPatch>());
}
HostAnchorPatch host_patch(address rows,u64 index) on cpu {
    return unsafe_position<HostAnchorPatch>(host_patch_address(rows,index));
}

extern "C" bool host_patch_before(address left,address right,address context) on cpu {
    HostAnchorPatch a=unsafe_position<HostAnchorPatch>(left);
    HostAnchorPatch b=unsafe_position<HostAnchorPatch>(right);
    if(a.member!=b.member){return a.member<b.member;}
    if(a.section!=b.section){return a.section<b.section;}
    return a.value<b.value;
}

bool same_host_anchor(HostAnchorPatch a,HostAnchorPatch b) on cpu {
    return a.section==b.section&&a.value==b.value;
}

bool record_host_patches(HostGroupWork work,inout HostBuffer patches) on cpu {
    u64 section=0u64;
    while(section<work.sections){
        HostGroupSpan span=group_relocations(work,section);
        u64 member=unsafe_position<HostSection>(host_section(work.positions,section)).member;
        u64 index=0u64;
        while(index<span.count){
            address at=unsafe_address(address_bits(span.rows)+index*size_of<BindingRelocation>());
            BindingRelocation relocation=unsafe_position<BindingRelocation>(at);
            if(relocation.target==u16(0)){
                HostSection target=unsafe_position<HostSection>(host_section(work.positions,relocation.section));
                if(target.member==member){
                    unsafe_position<BindingRelocation>(at).section=target.local;
                }else{
                    if(!reserve_host_record(patches,size_of<HostAnchorPatch>())){return false;}
                    unsafe_position<HostAnchorPatch>(host_patch_address(patches.rows,patches.count))=
                        HostAnchorPatch(at,target.member,relocation.section,u64(relocation.value));
                    patches.count+=1u64;
                }
            }
            index+=1u64;
        }
        section+=1u64;
    }
    return true;
}

address anchor_rows(address anchors) on cpu {
    return unsafe_address(address_bits(anchors)+size_of<u64>());
}

u64 write_host_anchors(HostGroupWork work,HostBuffer patches,BindingBytes identity,u64 start) on cpu {
    HostAnchorPatch first=host_patch(patches.rows,start);
    HostAnchorPatch previous=first;
    u64 end=start;
    u64 count=0u64;
    u64 string_bytes=0u64;
    while(end<patches.count){
        HostAnchorPatch patch=host_patch(patches.rows,end);
        if(patch.member!=first.member){break;}
        if(end==start||!same_host_anchor(previous,patch)){
            string_bytes+=host_anchor_name_size(HostAnchorName(identity,patch.section,u32(patch.value)));
            count+=1u64;
        }
        previous=patch;
        end+=1u64;
    }
    address owner=ensure_host_symbols(unsafe_position<address>(host_group_word(work.exports,first.member)));
    if(owner==address()){return 0u64;}
    u64 definitions_bytes=count*size_of<BindingDefinition>();
    address anchors=malloc(size_of<u64>()+definitions_bytes+string_bytes);
    if(anchors==address()){return 0u64;}
    unsafe_position<u64>(anchors)=count;
    address definitions=anchor_rows(anchors);
    address strings=unsafe_address(address_bits(definitions)+definitions_bytes);
    BindingBytes name=BindingBytes(address(),0u64);
    u64 index=start;
    u64 ordinal=0u64;
    while(index<end){
        HostAnchorPatch patch=host_patch(patches.rows,index);
        if(index==start||!same_host_anchor(previous,patch)){
            HostAnchorName key=HostAnchorName(identity,patch.section,u32(patch.value));
            u64 length=host_anchor_name_size(key);
            write_host_anchor_name(key,strings);
            name=BindingBytes(strings,length);
            strings=unsafe_address(address_bits(strings)+length);
            HostSection position=unsafe_position<HostSection>(host_section(work.positions,patch.section));
            address at=unsafe_address(address_bits(definitions)+ordinal*size_of<BindingDefinition>());
            unsafe_position<BindingDefinition>(at)=BindingDefinition(name,position.local,patch.value,0u64);
            ordinal+=1u64;
        }
        unsafe_position<BindingRelocation>(patch.relocation).target=u16(1);
        unsafe_position<BindingRelocation>(patch.relocation).name=name;
        previous=patch;
        index+=1u64;
    }
    unsafe_position<HostSymbolStore>(owner).anchors=anchors;
    return end;
}

u32 rebind_host_anchors(HostGroupWork work,inout HostBuffer patches,BindingBytes identity) on cpu {
    if(!record_host_patches(work,patches)){return 23;}
    sort_rows<array<u64,4>>(patches.rows,patches.count,address(),c_function(host_patch_before));
    u64 index=0u64;
    while(index<patches.count){
        index=write_host_anchors(work,patches,identity,index);
        if(index==0u64){return 23;}
    }
    return 0;
}

u32 host_group_rebind(HostGroupWork work,BindingBytes identity) on cpu {
    HostBuffer patches=HostBuffer(address(),0u64,0u64);
    u32 error=rebind_host_anchors(work,patches,identity);
    free(patches.rows);
    return error;
}

HostSymbolView host_symbol_view(address symbols) on cpu {
    HostGroupSpan empty=HostGroupSpan(address(),0u64);
    if(symbols==address()){return HostSymbolView(empty,empty);}
    HostSymbolStore store=unsafe_position<HostSymbolStore>(symbols);
    HostGroupSpan anchors=empty;
    if(store.anchors!=address()){
        anchors=HostGroupSpan(anchor_rows(store.anchors),unsafe_position<u64>(store.anchors));
    }
    return HostSymbolView(HostGroupSpan(store.external.rows,store.external.count),anchors);
}

bool record_host_export(inout address owner,BindingDefinition definition) on cpu {
    address symbols=ensure_host_symbols(owner);
    if(symbols==address()){return false;}
    HostBuffer records=unsafe_position<HostSymbolStore>(symbols).external;
    if(!reserve_host_record(records,size_of<BindingDefinition>())){return false;}
    address target=unsafe_address(address_bits(records.rows)+records.count*size_of<BindingDefinition>());
    unsafe_position<BindingDefinition>(target)=definition;
    records.count+=1u64;
    unsafe_position<HostSymbolStore>(symbols).external=records;
    return true;
}

u32 host_archive_exports(ObjectRows rows,ObjectSymbols symbols,address positions,address owners,inout address plain) on cpu {
    u64 index=0u64;
    while(index<symbols.count){
        address slot=unsafe_address(address_bits(symbols.values)+index*size_of<ObjectSymbol>());
        ObjectSymbol symbol=unsafe_position<ObjectSymbol>(slot);
        if(defined_external(symbol)){
            u64 physical=u64(symbol.section)-1u64;
            if(physical>=rows.count){return 20;}
            u64 logical=row_at(rows,physical).mapped;
            if(logical==0u64){return 20;}
            BindingBytes name=BindingBytes(symbol.name.bytes,symbol.name.length);
            u64 function=u64(symbol.role==u8(1));
            if(positions==address()){
                if(!record_host_export(plain,BindingDefinition(name,logical-1u64,u64(symbol.value),function))){return 23;}
            }else{
                HostSection position=unsafe_position<HostSection>(host_section(positions,logical-1u64));
                address owner=host_group_word(owners,position.member);
                if(!record_host_export(unsafe_position<address>(owner),
                    BindingDefinition(name,position.local,u64(symbol.value),function))){return 23;}
            }
        }
        index+=1u64;
    }
    return 0;
}

HostPlainExports host_plain_exports(ObjectRows rows,ObjectSymbols symbols) on cpu {
    address owner=address();
    u32 error=host_archive_exports(rows,symbols,address(),address(),owner);
    if(error!=0){host_release_symbols(owner);return HostPlainExports(address(),error);}
    return HostPlainExports(owner,0);
}

void write_host_coff_section(address sections,u64 index,ObjectSection row,HostGroupSpan relocations,u64 owner) on cpu {
    u64 length=row.bytes.length;
    u64 uninitialized=0u64;
    address body=row.bytes.bytes;
    if(row.zero_fill!=0u64){
        length=row.zero_fill;
        uninitialized=1u64;
        body=address();
    }
    address at=unsafe_address(address_bits(sections)+index*size_of<CoffSection>());
    unsafe_position<CoffSection>(at)=CoffSection(row.name.bytes,row.name.length,length,row.flags,
        relocations.count,uninitialized,0u64,0u64,relocations.rows,address(),0u64,owner,0u64,body,0u64);
}

u64 assemble_host_coff(HostGroupWork work,HostGroupSpan physical,u64 member,u64 build,address sections) on cpu {
    u64 index=0u64;
    while(index<physical.count){
        u64 raw=unsafe_position<u64>(host_group_word(physical.rows,index));
        ObjectSection row=row_at(work.source,raw);
        u64 logical=row.mapped-1u64;
        u64 parent=unsafe_position<HostSection>(host_section(work.positions,logical)).owner;
        u64 owner=0u64;
        if(parent!=0u64){owner=unsafe_position<HostSection>(host_section(work.positions,parent-1u64)).local+1u64;}
        write_host_coff_section(sections,index,row,group_relocations(work,logical),owner);
        index+=1u64;
    }
    if(member==0u64){
        u64 raw=0u64;
        while(raw<work.source.count){
            ObjectSection row=row_at(work.source,raw);
            if(row.mapped==0u64&&raw!=build){
                write_host_coff_section(sections,index,row,HostGroupSpan(address(),0u64),0u64);
                index+=1u64;
            }
            raw+=1u64;
        }
    }
    return index;
}

u64 host_decimal_digits(u64 value) on cpu {
    u64 digits=1u64;
    u64 remaining=value;
    while(remaining>=10u64){remaining/=10u64;digits+=1u64;}
    return digits;
}

void write_host_decimal(address output,u64 digits,u64 value) on cpu {
    u64 cursor=digits;
    u64 remaining=value;
    while(cursor!=0u64){
        cursor-=1u64;
        unsafe_position<u8>(unsafe_address(address_bits(output)+cursor))=u8(48u64+remaining%10u64);
        remaining/=10u64;
    }
}

BindingBytes host_group_namespace(address text,u64 member,bool closed) on cpu {
    address suffix=unsafe_address(address_bits(text)+64u64);
    u64 length=65u64;
    unsafe_position<u8>(suffix)=u8(36);
    if(closed){
        unsafe_position<array<u8,8>>(suffix)="$closed$";
        length=72u64;
    }
    let digits=host_decimal_digits(member);
    write_host_decimal(unsafe_address(address_bits(text)+length),digits,member);
    return BindingBytes(text,length+digits);
}

address archive_member_at(address rows,u64 index) on cpu {
    return unsafe_address(address_bits(rows)+index*size_of<HostArchiveMember>());
}

bool append_host_member(address members,HostArchiveMember member) on cpu {
    HostBuffer rows=unsafe_position<HostBuffer>(members);
    if(!reserve_host_record(rows,size_of<HostArchiveMember>())){return false;}
    unsafe_position<HostArchiveMember>(archive_member_at(rows.rows,rows.count))=member;
    rows.count+=1u64;
    unsafe_position<HostBuffer>(members)=rows;
    return true;
}

extern "C" void release_host_members(address rows,u64 count) on cpu {
    u64 index=0u64;
    while(index<count){
        let member=unsafe_position<HostArchiveMember>(archive_member_at(rows,index));
        if(member.kind==HostMemberKind::Generated){free(member.bytes.bytes);}
        host_release_symbols(member.symbols);
        index+=1u64;
    }
    free(rows);
}

BindingDefinition host_definition(HostGroupSpan rows,u64 index) on cpu {
    return unsafe_position<BindingDefinition>(
        unsafe_address(address_bits(rows.rows)+index*size_of<BindingDefinition>()));
}

void declare_host_definitions(HostGroupSpan rows,address writer) on cpu {
    u64 index=0u64;
    while(index<rows.count){
        let name=host_definition(rows,index).name;
        declare_symbol(writer,name.bytes,name.length);
        index+=1u64;
    }
}

extern "C" void declare_host_member(read HostArchiveMember member,address writer) on cpu {
    let symbols=host_symbol_view(member.symbols);
    declare_host_definitions(symbols.external,writer);
    declare_host_definitions(symbols.anchors,writer);
}

extern "C" void write_host_archive_member(read HostArchiveMember member,address output) on cpu {
    if(member.kind==HostMemberKind::Trimmed){write_host_member(member.bytes,member.build,output);}
    else{RtlMoveMemory(output,member.bytes.bytes,member.bytes.length);}
}

struct HostCoffWrite {
    HostSymbolView symbols;
    u64 definition;
    ReadBytes source;
    u64 ordinal;
    ReadBytes name;
    ReadBytes bytes;
};

extern "C" BindingDefinition next_host_coff_definition(address context) on cpu {
    let writer=unsafe_position<HostCoffWrite>(context);
    unsafe_position<HostCoffWrite>(context).definition=writer.definition+1u64;
    if(writer.definition<writer.symbols.external.count){
        return host_definition(writer.symbols.external,writer.definition);
    }
    return host_definition(writer.symbols.anchors,writer.definition-writer.symbols.external.count);
}

extern "C" void write_host_coff_group(address context,CoffPlan plan) on cpu {
    let writer=unsafe_position<HostCoffWrite>(context);
    let digits=host_decimal_digits(writer.ordinal);
    let name_length=writer.source.length+digits+5u64;
    let bytes=malloc(plan.layout.length+name_length);
    if(bytes==address()){return;}
    let name=unsafe_address(address_bits(bytes)+plan.layout.length);
    RtlMoveMemory(name,writer.source.bytes,writer.source.length);
    let ordinal=unsafe_address(address_bits(name)+writer.source.length+1u64);
    unsafe_position<u8>(unsafe_address(address_bits(ordinal)-1u64))=u8(46);
    write_host_decimal(ordinal,digits,writer.ordinal);
    unsafe_position<array<u8,4>>(unsafe_address(address_bits(ordinal)+digits))=".obj";

    write_layout(plan,bytes);
    u64 index=0u64;
    while(index<plan.input.section_count){
        let row=unsafe_address(address_bits(plan.input.sections)+index*size_of<CoffSection>());
        let section=unsafe_position<CoffSection>(row);
        if(section.offset!=0u64){
            let output=unsafe_address(address_bits(bytes)+section.offset);
            if(section.body!=address()){RtlMoveMemory(output,section.body,section.byte_length);}
            else{
                u64 at=0u64;
                while(at<section.byte_length){
                    unsafe_position<u8>(unsafe_address(address_bits(output)+at))=u8(0);
                    at+=1u64;
                }
            }
        }
        index+=1u64;
    }
    unsafe_position<HostCoffWrite>(context).bytes=ReadBytes(bytes,plan.layout.length);
    unsafe_position<HostCoffWrite>(context).name=ReadBytes(name,name_length);
}

struct HostEncodeStatus { u32 object; u32 coff; };

HostEncodeStatus emit_host_coff(HostGroupWork work,ReadBytes input,ReadBytes headers,ObjectSymbols symbols,HostBuildPlan build,
    u64 closed,address sections,address text,address writer,ReadBytes source,address members) on cpu {
    host_member_identity(input,headers,build,text);
    u32 error=host_group_rebind(work,BindingBytes(text,64u64));
    if(error!=0){return HostEncodeStatus(error,0);}
    address plain=address();
    error=host_archive_exports(work.source,symbols,work.positions,work.exports,plain);
    if(error!=0){return HostEncodeStatus(error,0);}
    u64 build_index=work.source.count;
    if(build.present){build_index=build.section.index;}
    u64 member=0u64;
    u64 ordinal=1u64;
    while(member<work.groups){
        HostGroupSpan physical=group_members(work,member);
        if(physical.count!=0u64){
            let count=assemble_host_coff(work,physical,member,build_index,sections);
            let scope=host_group_namespace(text,member,member==closed);
            let slot=host_group_word(work.exports,member);
            let owner=unsafe_position<address>(slot);
            let definitions=host_symbol_view(owner);
            unsafe_position<HostCoffWrite>(writer)=HostCoffWrite(definitions,0u64,source,ordinal,empty_bytes(),empty_bytes());
            let layout_input=CoffSource(scope,sections,count,physical.count,definitions.external.count+definitions.anchors.count,
                cfn<CoffSection,address>(),c_function(next_host_coff_definition),cfn<BindingRelocation,address,u64>());
            let coff=with_output(layout_input,CoffWork(writer,c_function(write_host_coff_group),address()));
            if(coff!=0){return HostEncodeStatus(0,coff);}
            let output=unsafe_position<HostCoffWrite>(writer);
            if(output.bytes.bytes==address()){return HostEncodeStatus(23,0);}
            let row=HostArchiveMember(output.name,output.bytes,owner,host_build_error(HostBuildError::None),HostMemberKind::Generated);
            if(!append_host_member(members,row)){
                free(output.bytes.bytes);
                return HostEncodeStatus(23,0);
            }
            unsafe_position<address>(slot)=address();
            ordinal+=1u64;
        }
        member+=1u64;
    }
    return HostEncodeStatus(0,0);
}

HostEncodeStatus host_group_emit(address groups,ReadBytes input,ReadBytes headers,ObjectSymbols symbols,HostBuildPlan build,
    BindingBytes runtime,ReadBytes source,address members) on cpu {
    HostGroupJoin joined=host_group_join(groups,runtime);
    if(joined.error!=0){return HostEncodeStatus(joined.error,0);}
    HostGroupWork work=unsafe_position<HostGroupWork>(groups);
    let section_bytes=work.source.count*size_of<CoffSection>();
    // One scratch allocation holds the physical table, writer cursor, and namespace.
    let sections=malloc(section_bytes+size_of<HostCoffWrite>()+64u64+8u64+20u64);
    if(sections==address()){return HostEncodeStatus(23,0);}
    let writer=unsafe_address(address_bits(sections)+section_bytes);
    let text=unsafe_address(address_bits(writer)+size_of<HostCoffWrite>());
    let status=emit_host_coff(work,input,headers,symbols,build,joined.first,sections,text,writer,source,members);
    free(sections);
    return status;
}

ObjectTarget failure(u32 error) on cpu {
    return ObjectTarget(0u64,0u64,0u64,empty_bytes(),empty_bytes(),error);
}
ObjectSymbol invalid_import(ObjectSymbol symbol, u32 error) on cpu {
    return ObjectSymbol(symbol.name,error,symbol.section,symbol.external,SYMBOL_INVALID_IMPORT);
}
ObjectSymbol undefined_symbol(ObjectSymbol symbol) on cpu {
    array<u8,15> prefix=array<u8,15>(u8(95),u8(95),u8(98),u8(108),u8(105),u8(110),u8(107),u8(95),u8(105),u8(109),u8(112),u8(111),u8(114),u8(116),u8(36));
    ReadBytes name=symbol.name;
    if(!matches<15>(name,prefix,false)){return symbol;}
    u64 index=15u64;
    u64 end=index;
    while(end<name.length && byte_at(name,end)!=36){end+=1u64;}
    if(end==name.length){return invalid_import(symbol,6);}
    if(index==end){return invalid_import(symbol,7);}
    if(byte_at(name,index)==43){index+=1u64;if(index==end){return invalid_import(symbol,8);}}
    u64 length=0u64;
    while(index<end){
        u32 digit=byte_at(name,index);
        if(digit<48 || digit>57){return invalid_import(symbol,8);}
        u64 value=u64(digit-48);
        if(length>(18446744073709551615u64-value)/10u64){return invalid_import(symbol,9);}
        length=length*10u64+value;index+=1u64;
    }
    u64 start=end+1u64;u64 available=name.length-start;
    if(length>available){return invalid_import(symbol,10);}
    u64 boundary=start+length;
    if(boundary<name.length && (byte_at(name,boundary)&192)==128){return invalid_import(symbol,10);}
    // The borrowed name lies in the COFF string table with a 32-bit size.
    return ObjectSymbol(part(name,start,available),u32(length),symbol.section,symbol.external,SYMBOL_IMPORT);
}

ObjectTarget relocation_target(ObjectRows rows, ObjectSymbols symbols, u64 index) on cpu {
    if (index >= symbols.count) { return failure(15); }
    address slot = unsafe_address(address_bits(symbols.values) + index * size_of<ObjectSymbol>());
    ObjectSymbol symbol = unsafe_position<ObjectSymbol>(slot);
    if (address_bits(symbol.name.bytes) == 0u64) { return failure(15); }
    if(symbol.section>i16(0)){
        u64 section=u64(symbol.section)-1u64;
        if(section>=rows.count){return failure(5);}
        ObjectSection row=row_at(rows,section);
        if(row.mapped==0u64){return failure(5);}
        return ObjectTarget(0u64,row.mapped-1u64,u64(symbol.value),empty_bytes(),empty_bytes(),0);
    }
    if(symbol.role==SYMBOL_INVALID_IMPORT){return failure(symbol.value);}
    if(symbol.role==SYMBOL_IMPORT){
        u64 length=u64(symbol.value);
        return ObjectTarget(1u64,0u64,0u64,part(symbol.name,0u64,length),
            part(symbol.name,length,symbol.name.length-length),0);
    }
    return ObjectTarget(2u64,0u64,0u64,empty_bytes(),symbol.name,0);
}

struct ObjectRelocationStatus {u32 format;u32 object;};
struct ObjectRelocationSink {
    address context;
    cfn<void,address,u64,u64,u32,ObjectTarget> consume;
    cfn<u32,address,ReadBytes,u32> binding;
    u32 native;
    address groups;
    address imports;
};
ObjectRelocationStatus read_object_relocations(
    ReadBytes input, ObjectRows rows, ObjectSymbols symbols, read ObjectSection row, ObjectRelocationSink sink
) on cpu {
    ReadRelocations table = relocations(input, row.relocations, row.relocation_count, row.flags);
    if (table.error != 0) { return ObjectRelocationStatus(table.error, 0); }

    u64 length = row.zero_fill == 0u64 ? row.bytes.length : row.zero_fill;
    u64 index = 0u64;
    while (index < table.count) {
        ReadRelocation record = relocation(input, table.offset, index);
        if (record.error != 0) { return ObjectRelocationStatus(record.error, 0); }
        u32 kind = u32(record.kind);
        // OutsideSection is a read error. Other kinds remain for the applicator.
        if (relocation_span(length, record.offset, kind) == 2) {
            return ObjectRelocationStatus(0, 17);
        }

        ObjectTarget target = relocation_target(rows, symbols, record.symbol);
        if (target.error != 0) { return ObjectRelocationStatus(0, target.error); }
        if(target.kind==2u64&&sink.binding!=cfn<u32,address,ReadBytes,u32>()){
            if(sink.binding(sink.context,target.name,sink.native)==0){return ObjectRelocationStatus(0,21);}
        }
        if(sink.consume!=cfn<void,address,u64,u64,u32,ObjectTarget>()){
            sink.consume(sink.context,row.mapped-1u64,record.offset,kind,target);
        }
        if(target.kind==1u64&&sink.imports!=address()){
            BindingKey key=BindingKey(BindingBytes(target.dll.bytes,target.dll.length),
                BindingBytes(target.name.bytes,target.name.length));
            if(!collect_import(sink.imports,key)){return ObjectRelocationStatus(0,24);}
        }
        if(sink.groups!=address()){
            host_group_append(sink.groups,row.mapped-1u64,record.offset,kind,target);
        }
        index += 1u64;
    }
    return ObjectRelocationStatus(0, 0);
}

address stack_frame_address(address frames,u64 index) on cpu {
    return unsafe_address(address_bits(frames)+index*size_of<MetaFrame>());
}
address stack_call_address(address calls,u64 index) on cpu {
    return unsafe_address(address_bits(calls)+index*size_of<MetaCall>());
}
u64 stack_relocation(ObjectSection section,u64 offset,u64 stride) on cpu {
    u64 start=address_bits(section.decoded_relocations);
    u64 i=0u64;
    while(i<section.decoded_count){
        if(unsafe_position<u64>(unsafe_address(start+i*stride))==offset){return i;}
        i+=1u64;
    }
    return section.decoded_count;
}
u32 recover_stack(ObjectRows rows,address frames,u64 count,address calls,address nodes,u64 stride,u32 stack_output) on cpu {
    // Resolve all section identities before interpreting positions and calls.
    u64 i=0u64;
    while(i<count){
        MetaFrame frame=unsafe_position<MetaFrame>(stack_frame_address(frames,i));
        if(frame.has_coff!=0u64){
            if(frame.section>=rows.count || row_at(rows,frame.section).mapped==0u64){return 11;}
        }
        i+=1u64;
    }
    BindingForest positions=BindingForest(nodes,0u64,0u64,0u64);
    BindingBytes empty=BindingBytes(unsafe_address(0u64),0u64);
    u64 root=0u64;
    u64 next_call=0u64;
    i=0u64;
    while(i<count){
        address row=stack_frame_address(frames,i);
        MetaFrame frame=unsafe_position<MetaFrame>(row);
        if(frame.has_coff!=0u64){
            ObjectSection section=row_at(rows,frame.section);
            if(frame.start>=section.bytes.length+section.zero_fill){return 12;}
            // The immutable section/start pair is the key until remapping.
            BindingBytes location=BindingBytes(unsafe_address(address_bits(row)+24u64),16u64);
            BindingInsert insertion=insert_binding(positions,root,BindingKey(location,empty),0u64,false);
            if(!insertion.inserted){return 12;}
            root=insertion.root;
        }
        u64 remaining=frame.calls;
        while(remaining!=0u64){
            address call_row=stack_call_address(calls,next_call);
            MetaCall call=unsafe_position<MetaCall>(call_row);
            next_call+=1u64;
            remaining-=1u64;
            if(call.kind<2u64){
                if(frame.has_coff==0u64){return 13;}
                ObjectSection section=row_at(rows,frame.section);
                u64 relocation=stack_relocation(section,call.offset,stride);
                if(relocation==section.decoded_count){return 14;}
                if(stack_output!=0){
                    call.offset=relocation;
                    unsafe_position<MetaCall>(call_row)=call;
                }
            }
        }
        i+=1u64;
    }
    if(stack_output==0){return 0;}
    i=0u64;
    while(i<count){
        address row=stack_frame_address(frames,i);
        MetaFrame frame=unsafe_position<MetaFrame>(row);
        if(frame.has_coff!=0u64){
            frame.section=row_at(rows,frame.section).mapped-1u64;
            unsafe_position<MetaFrame>(row)=frame;
        }
        i+=1u64;
    }
    return 0;
}

MetaRecovery restore_blink_metadata(RestoreSource source, ObjectParts parts, MetaNameSink names,
    MetaReceiver metadata, inout MetaStack stack) on cpu
    requires nonzero(names.emit)
    requires nonzero(metadata.kind) requires nonzero(metadata.valid_text) requires nonzero(metadata.binding)
    requires nonzero(metadata.resource) requires nonzero(metadata.code) {
    u32 archive = address_bits(parts.runtime.bytes) == 0u64 ? 0 : 1;
    u32 groups = names.groups | u32(MetaNameGroup::Export);
    if (address_bits(source.reused_prefix) != 0u64) {
        MetaCursor cursor = source.reused_cursor;
        let fields = unsafe_position<MetaPrefix>(source.reused_prefix);
        u32 error = project_names(fields, MetaNameSink(names.context, names.emit, groups));
        if (error != 0) { return MetaRecovery(error, 0); }
        return restore_metadata(cursor, fields, archive, 1, metadata, stack);
    }
    MetaCursor cursor = MetaCursor(parts.metadata, 0u64);
    let fields = prefix(cursor, source.format, MetaNameSink(names.context, names.emit, groups | u32(MetaNameGroup::Library)));
    if (fields.header.error != 0) { return MetaRecovery(fields.header.error, 0); }
    return restore_metadata(cursor, fields, archive, 0, metadata, stack);
}

u32 emit_sections(ObjectRows rows, address definitions, RestoreObjectSink sink) on cpu
    requires nonzero(sink.section) requires nonzero(sink.associate) {
    u64 index = 0u64;
    while (index < rows.count) {
        let row = row_at(rows, index);
        if (row.mapped != 0u64) {
            sink.section(sink.context, row.name, row.bytes, row.flags, row.zero_fill);
        }
        index += 1u64;
    }
    index = 0u64;
    while (index < rows.count) {
        let row = row_at(rows, index);
        if (row.mapped != 0u64 && (row.flags & 4096u64) != 0u64) {
            let associated = association(rows, definitions, index);
            if (associated.error != 0) { return associated.error; }
            if (associated.present != 0u64) {
                sink.associate(sink.context, associated.owner, row.mapped - 1u64);
            }
        }
        index += 1u64;
    }
    return 0;
}

u32 emit_definitions(ObjectRows rows, ObjectSymbols symbols, bool native, RestoreObjectSink sink) on cpu
    requires nonzero(sink.take_contract) requires nonzero(sink.definition) {
    u64 index = 0u64;
    while (index < symbols.count) {
        let symbol = unsafe_position<ObjectSymbol>(
            unsafe_address(address_bits(symbols.values) + index * size_of<ObjectSymbol>()));
        if (symbol.external != u8(0) && symbol.section > i16(0)) {
            if (!native && sink.take_contract(sink.context, symbol.name) == 0) { return 19; }
            u64 physical = u64(symbol.section) - 1u64;
            if (physical >= rows.count) { return 20; }
            let row = row_at(rows, physical);
            if (row.mapped == 0u64) { return 20; }
            sink.definition(sink.context, symbol, row.mapped - 1u64, native ? 1 : 0);
        }
        index += 1u64;
    }
    return 0;
}

u32 emit_stack(ObjectRows rows, RestoreSource source, RestoreObjectSink sink, read MetaStack stack) on cpu
    requires nonzero(sink.frame) requires nonzero(sink.call) {
    if(stack.frames.count==0u64){return 0;}
    address nodes=malloc(stack.frames.count*size_of<BindingNode>());
    if(nodes==address()){return 24;}
    u32 error=recover_stack(rows,stack.frames.values,stack.frames.count,stack.calls.values,
        nodes,source.relocation_stride,source.stack_output);
    free(nodes);
    if(error!=0||source.stack_output==0){return error;}
    u64 frame_index=0u64;
    u64 call_index=0u64;
    while(frame_index<stack.frames.count){
        let frame=unsafe_position<MetaFrame>(stack_frame_address(stack.frames.values,frame_index));
        sink.frame(sink.context,frame);
        u64 calls=frame.calls;
        while(calls!=0u64){
            let call=unsafe_position<MetaCall>(stack_call_address(stack.calls.values,call_index));
            sink.call(sink.context,call);
            call_index+=1u64;
            calls-=1u64;
        }
        frame_index+=1u64;
    }
    return 0;
}

RestoreObjectStatus restore_rows(RestoreSource source, RestoreObjectSink sink,
    MetaNameSink names, MetaReceiver metadata,ObjectRows rows,ObjectSymbols symbols,address definitions,
    inout MetaStack stack) on cpu
    requires nonzero(sink.symbol_name) requires nonzero(sink.section_name)
    requires nonzero(sink.archive)
    requires nonzero(sink.section) requires nonzero(sink.associate) requires nonzero(sink.relocation)
    requires nonzero(sink.relocated) requires nonzero(sink.bind_import) requires nonzero(sink.take_contract) requires nonzero(sink.definition)
    requires nonzero(sink.frame) requires nonzero(sink.call)
    requires nonzero(names.emit)
    requires nonzero(metadata.kind) requires nonzero(metadata.valid_text) requires nonzero(metadata.binding)
    requires nonzero(metadata.resource) requires nonzero(metadata.code) {
    ReadSymbols table=source.table;
    let scanned_symbols=object_symbols(source.input,table,symbols.values,definitions,rows.count,
        sink.name_context,sink.symbol_name);
    if (scanned_symbols.complete == 0) { return RestoreObjectStatus(scanned_symbols.error, 0, 0); }
    ObjectParts parts = ObjectParts(empty_bytes(), empty_bytes(), 0u64);
    let scanned_sections = object_sections(source.input, source.headers, rows.values, parts, table,
        sink.name_context, sink.section_name);
    if (scanned_sections.complete == 0) { return RestoreObjectStatus(scanned_sections.error, 0, 0); }
    bool native = address_bits(source.native_name.bytes) != 0u64;
    if (native) {
        let no_interface = ReadBytes(source.native_name.bytes, 0u64);
        let header = MetaHeader(source.native_name,2u64,no_interface,empty_bytes(),empty_bytes(),
            empty_bytes(),0u64,0u64,0);
        if (metadata.kind(metadata.context, header) == 0) { return RestoreObjectStatus(0, 0, 0); }
    } else {
        if (address_bits(parts.runtime.bytes) != 0u64) { sink.archive(sink.context, parts.runtime); }
        if (address_bits(source.reused_prefix) == 0u64 && address_bits(parts.metadata.bytes) == 0u64) {
            return RestoreObjectStatus(0, 18, 0);
        }
        let recovered = restore_blink_metadata(source, parts, names, metadata, stack);
        if (recovered.complete == 0) { return RestoreObjectStatus(0, 0, recovered.error); }
    }
    u32 error = emit_sections(rows, definitions, sink);
    if (error != 0) { return RestoreObjectStatus(0, error, 0); }
    u64 index = 0u64;
    while (index < rows.count) {
        let slot = row_address(rows, index);
        ObjectSection row = unsafe_position<ObjectSection>(slot);
        if (row.mapped != 0u64) {
            ObjectRelocationSink relocation=ObjectRelocationSink(sink.context,sink.relocation,sink.bind_import,
                native ? 1 : 0,address(),address());
            let status=read_object_relocations(source.input,rows,symbols,row,relocation);
            if (status.format != 0 || status.object != 0) {
                return RestoreObjectStatus(status.format, status.object, 0);
            }
            let owned = sink.relocated(sink.context, row.mapped - 1u64);
            row.decoded_relocations = owned.values;
            row.decoded_count = owned.count;
            unsafe_position<ObjectSection>(slot) = row;
        }
        index += 1u64;
    }
    error = emit_definitions(rows, symbols, native, sink);
    if (error != 0) { return RestoreObjectStatus(0, error, 0); }
    return RestoreObjectStatus(0, emit_stack(rows, source, sink, stack), 0);
}

void clear_section_definitions(address definitions,u64 section_count) on cpu {
    u64 index=0u64;
    while(index<section_count){
        address slot=unsafe_address(address_bits(definitions)+index*size_of<SectionDefinition>());
        unsafe_position<SectionDefinition>(slot)=SectionDefinition(u16(0),u8(0),u8(0));
        index+=1u64;
    }
}

extern "C" RestoreObjectStatus restore_object(RestoreSource source, RestoreObjectSink sink,
    MetaNameSink names, MetaReceiver metadata) on cpu
    requires nonzero(sink.symbol_name) requires nonzero(sink.section_name)
    requires nonzero(sink.archive)
    requires nonzero(sink.section) requires nonzero(sink.associate) requires nonzero(sink.relocation)
    requires nonzero(sink.relocated) requires nonzero(sink.bind_import) requires nonzero(sink.take_contract) requires nonzero(sink.definition)
    requires nonzero(sink.frame) requires nonzero(sink.call)
    requires nonzero(names.emit)
    requires nonzero(metadata.kind) requires nonzero(metadata.valid_text) requires nonzero(metadata.binding)
    requires nonzero(metadata.resource) requires nonzero(metadata.code) {
    u64 section_count=source.headers.length/40u64;
    u64 symbol_bytes=source.table.count*size_of<ObjectSymbol>();
    u64 section_bytes=section_count*size_of<ObjectSection>();
    address memory=malloc(symbol_bytes+section_bytes+section_count*size_of<SectionDefinition>());
    if(memory==address()){return RestoreObjectStatus(0,24,0);}
    address sections=unsafe_address(address_bits(memory)+symbol_bytes);
    address definitions=unsafe_address(address_bits(sections)+section_bytes);
    clear_section_definitions(definitions,section_count);
    MetaRows empty=MetaRows(address(),0u64,0u64);
    MetaStack stack=MetaStack(empty,empty);
    RestoreObjectStatus status=restore_rows(source,sink,names,metadata,ObjectRows(sections,section_count),
        ObjectSymbols(memory,source.table.count),definitions,stack);
    free(stack.calls.values);
    free(stack.frames.values);
    free(memory);
    return status;
}

HostArchiveStatus host_status(ArchiveExportScan scan,u32 error) on cpu {
    return HostArchiveStatus(scan,error,HostBuildError::None,0);
}
HostArchiveStatus host_input_error(u32 format,u32 error) on cpu {
    return host_status(ArchiveExportScan(format,0,ArchiveExportState::Other),error);
}
HostArchiveStatus host_module_error(u32 format,u32 error) on cpu {
    return host_status(ArchiveExportScan(format,0,ArchiveExportState::Module),error);
}
HostArchiveStatus emit_host_reader(ReadBytes input,ReadBytes headers,ObjectParts parts,ReadSymbols table,
    ObjectRows rows,ObjectSymbols symbols,BindingBytes runtime,HostArchiveSink sink,address groups,
    inout address exports) on cpu {
    ObjectRelocationSink output=ObjectRelocationSink(address(),cfn<void,address,u64,u64,u32,ObjectTarget>(),
        cfn<u32,address,ReadBytes,u32>(),0,groups,sink.imports);
    u64 index=0u64;
    while(index<rows.count){
        ObjectSection row=row_at(rows,index);
        if(row.mapped!=0u64){
            ObjectRelocationStatus status=read_object_relocations(input,rows,symbols,row,output);
            if(status.format!=0||status.object!=0){return host_module_error(status.format,status.object);}
        }
        index+=1u64;
    }

    HostBuildPlan build=HostBuildPlan(host_build_error(HostBuildError::None),parts.build_section!=0u64);
    if(build.present){
        u64 build_index=parts.build_section-1u64;
        build.section=host_build_section(input,headers,build_index,
            unsafe_position<ObjectSection>(row_address(rows,build_index)),table.offset);
        if(build.section.error!=HostBuildError::None){
            return HostArchiveStatus(ArchiveExportScan(0,0,ArchiveExportState::Module),0,build.section.error,0);
        }
    }
    if(groups!=address()){
        let status=host_group_emit(groups,input,headers,symbols,build,runtime,sink.source,sink.members);
        return HostArchiveStatus(ArchiveExportScan(0,0,ArchiveExportState::Module),status.object,HostBuildError::None,status.coff);
    }
    let kind=build.present ? HostMemberKind::Trimmed : HostMemberKind::Borrowed;
    if(!append_host_member(sink.members,HostArchiveMember(sink.source,input,exports,build.section,kind))){
        return host_module_error(0,23);
    }
    exports=address();
    return host_module_error(0,0);
}

HostArchiveStatus read_host_symbols(ReadBytes input,ReadBytes headers,ObjectParts parts,ReadSymbols table,
    ObjectRows rows,ObjectSymbols symbols,address definitions,BindingBytes runtime,HostArchiveSink sink) on cpu
    requires nonzero(sink.symbol_name) {
    ObjectScanStatus scan=object_symbols(input,table,symbols.values,definitions,rows.count,sink.names,sink.symbol_name);
    if(scan.complete==0){return host_module_error(scan.error,0);}
    HostArchiveMode mode=host_archive_mode(rows,symbols,runtime);
    if(mode!=HostArchiveMode::Borrow){
        let plan=host_group_create(rows,definitions,mode==HostArchiveMode::Materialize);
        if(plan.error!=0){return host_module_error(0,plan.error);}
        if(plan.groups!=address()){
            let work=unsafe_position<HostGroupWork>(plan.groups);
            address exports=address();
            let result=emit_host_reader(input,headers,parts,table,rows,symbols,runtime,sink,plan.groups,exports);
            host_group_destroy(plan.groups,work);
            return result;
        }
    }

    let plain=host_plain_exports(rows,symbols);
    if(plain.error!=0){return host_module_error(0,plain.error);}
    address exports=plain.symbols;
    let result=emit_host_reader(input,headers,parts,table,rows,symbols,runtime,sink,address(),exports);
    host_release_symbols(exports);
    return result;
}

HostArchiveStatus read_host_rows(ReadBytes input,ReadBytes headers,u64 format,BindingBytes runtime,
    HostArchiveSink sink,ObjectRows rows) on cpu
    requires nonzero(sink.section_name) requires nonzero(sink.symbol_name) {
    ObjectParts parts=ObjectParts(empty_bytes(),empty_bytes(),0u64);
    ReadSymbols table=ReadSymbols(empty_bytes(),0u64,0u64,0);
    ObjectScanStatus scan=object_sections(input,headers,rows.values,parts,table,sink.names,sink.section_name);
    if(scan.complete==0){return host_input_error(scan.error,0);}
    ArchiveExportScan archive=archive_kind(parts.metadata,format);
    if(archive.metadata_error!=0||archive.state!=ArchiveExportState::Module){return host_status(archive,0);}
    if(table.strings.bytes==address()){table=symbols(input);}
    if(table.error!=0){return host_module_error(table.error,0);}
    u64 symbol_bytes=table.count*size_of<ObjectSymbol>();
    address memory=malloc(symbol_bytes+rows.count*size_of<SectionDefinition>());
    if(memory==address()){return host_module_error(0,24);}
    address definitions=unsafe_address(address_bits(memory)+symbol_bytes);
    clear_section_definitions(definitions,rows.count);
    HostArchiveStatus result=read_host_symbols(input,headers,parts,table,rows,ObjectSymbols(memory,table.count),
        definitions,runtime,sink);
    free(memory);
    return result;
}

extern "C" HostArchiveStatus read_host_archive(ReadBytes input,ReadBytes headers,u64 format,
    BindingBytes runtime,HostArchiveSink sink) on cpu
    requires nonzero(sink.section_name) requires nonzero(sink.symbol_name) {
    u64 count=headers.length/40u64;
    address sections=malloc(count*size_of<ObjectSection>());
    if(sections==address()){return host_input_error(0,24);}
    HostArchiveStatus result=read_host_rows(input,headers,format,runtime,sink,ObjectRows(sections,count));
    free(sections);
    return result;
}
