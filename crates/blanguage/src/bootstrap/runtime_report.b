module bootstrap.runtime_report;
import bootstrap.ast_storage;
import bootstrap.build_digest;
import bootstrap.artifact_buffer;
import bootstrap.artifact_encoding;
import blink.text_core;
import blink.unicode_scalar;
import blink.windows.file;
import blink.windows.error;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 CreateDirectoryW(address path,address security) on cpu from "KERNEL32.dll";
extern "C" i32 WideCharToMultiByte(u32 page,u32 flags,address input,i32 units,address output,i32 capacity,
    address default_character,address used_default) on cpu from "KERNEL32.dll";

struct RuntimeJsonValue { ReportPart bytes; u32 kind; };
struct RuntimeArchiveFields { RuntimeJsonValue reason; RuntimeJsonValue target; RuntimeJsonValue filenames; RuntimeJsonValue name; };
struct RuntimeReportFields { RuntimeArchiveFields fields; usize end; };
struct ReportEscape { u32 scalar; usize end; };

const u32 REPORT_STRING = 1;
const u32 REPORT_OBJECT = 2;
const u32 REPORT_ARRAY = 3;
const u32 REPORT_SCALAR = 4;
const u32 REPORT_INVALID_SCALAR = 0xffffffff;

address report_offset(address base, usize offset) on cpu {
    return unsafe_address(address_bits(base)+offset);
}

ReportPart report_part(ReportPart input, usize first, usize end) on cpu {
    return ReportPart(report_offset(input.data,first),end-first);
}

ReportPart report_absent() on cpu { return ReportPart(address(),0u64); }

u32 report_byte(ReportPart input, usize offset) on cpu {
    return u32(unsafe_position<u8>(report_offset(input.data,offset)));
}

u32 report_peek(ReportPart input, usize offset) on cpu {
    return offset < input.bytes ? report_byte(input,offset) : 0;
}

usize report_spaces(ReportPart input, usize first) on cpu {
    usize offset = first;
    while (true) {
        u32 byte = report_peek(input,offset);
        if (byte != 32 && byte != 9 && byte != 10 && byte != 13) { return offset; }
        offset += 1u64;
    }
}

bool report_digit(u32 value) on cpu { return value >= 48 && value <= 57; }

u32 report_hex4(ReportPart input, usize first) on cpu {
    u32 value = 0;
    for (index in 0..4) {
        u32 next = report_peek(input,first+u64(index));
        if (report_digit(next)) { value = value*16+next-48; }
        else if (next >= 65 && next <= 70) { value = value*16+next-55; }
        else if (next >= 97 && next <= 102) { value = value*16+next-87; }
        else { return REPORT_INVALID_SCALAR; }
    }
    return value;
}

ReportEscape report_escape(ReportPart input, usize first) on cpu {
    let code = report_peek(input,first);
    let next = first+1u64;
    let invalid = ReportEscape(REPORT_INVALID_SCALAR,0u64);
    if (code == 34 || code == 47 || code == 92) { return ReportEscape(code,next); }
    if (code == 98) { return ReportEscape(8,next); }
    if (code == 102) { return ReportEscape(12,next); }
    if (code == 110) { return ReportEscape(10,next); }
    if (code == 114) { return ReportEscape(13,next); }
    if (code == 116) { return ReportEscape(9,next); }
    if (code != 117) { return invalid; }
    let high = report_hex4(input,next);
    if (high == REPORT_INVALID_SCALAR) { return invalid; }
    let end = next+4u64;
    if (high < 0xd800 || high > 0xdfff) { return ReportEscape(high,end); }
    if (high > 0xdbff || report_peek(input,end) != 92 || report_peek(input,end+1u64) != 117) { return invalid; }
    let low = report_hex4(input,end+2u64);
    if (low < 0xdc00 || low > 0xdfff) { return invalid; }
    return ReportEscape(0x10000+(high-0xd800)*1024+low-0xdc00,end+6u64);
}

usize report_string(ReportPart input, usize first) on cpu {
    if (report_peek(input,first) != 34) { return 0u64; }
    usize offset = first+1u64;
    while (true) {
        let byte = report_peek(input,offset);
        offset += 1u64;
        if (byte < 32) { return 0u64; }
        if (byte == 34) { return offset; }
        if (byte == 92) {
            offset = report_escape(input,offset).end;
            if (offset == 0u64) { return 0u64; }
        }
    }
}

bool report_word<const N:u32>(ReportPart input, usize first, read array<u8,N> word) on cpu {
    for (index in 0..N) {
        if (report_peek(input,first+u64(index)) != u32(word[index])) { return false; }
    }
    return true;
}

usize report_digits(ReportPart input, usize first) on cpu {
    usize offset = first;
    while (report_digit(report_peek(input,offset))) { offset += 1u64; }
    return offset;
}

usize report_number(ReportPart input, usize first) on cpu {
    usize offset = report_peek(input,first) == 45 ? first+1u64 : first;
    if (report_peek(input,offset) == 48) { offset += 1u64; }
    else {
        let end = report_digits(input,offset);
        if (end == offset) { return 0u64; }
        offset = end;
    }
    if (report_peek(input,offset) == 46) {
        let start = offset+1u64;
        offset = report_digits(input,start);
        if (offset == start) { return 0u64; }
    }
    let exponent = report_peek(input,offset);
    if (exponent == 69 || exponent == 101) {
        offset += 1u64;
        let sign = report_peek(input,offset);
        if (sign == 43 || sign == 45) { offset += 1u64; }
        let end = report_digits(input,offset);
        if (end == offset) { return 0u64; }
        offset = end;
    }
    return offset;
}

u32 report_kind(u32 start) on cpu {
    if (start == 34) { return REPORT_STRING; }
    if (start == 123) { return REPORT_OBJECT; }
    if (start == 91) { return REPORT_ARRAY; }
    return REPORT_SCALAR;
}

usize report_atom(ReportPart input, usize offset, u32 start) on cpu {
    if (start == 34) { return report_string(input,offset); }
    if (start == 116) { return report_word(input,offset,"true") ? offset+4u64 : 0u64; }
    if (start == 102) { return report_word(input,offset,"false") ? offset+5u64 : 0u64; }
    if (start == 110) { return report_word(input,offset,"null") ? offset+4u64 : 0u64; }
    return report_number(input,offset);
}

usize report_key_end(ReportPart input, usize first) on cpu {
    let end = report_string(input,first);
    if (end == 0u64) { return 0u64; }
    let colon = report_spaces(input,end);
    return report_peek(input,colon) == 58 ? report_spaces(input,colon+1u64) : 0u64;
}

usize skip_report_value(ReportPart input, address containers, usize first) on cpu {
    usize offset = first;
    usize depth = 0u64;
    while (true) {
        let start = report_peek(input,offset);
        if (start == 123 || start == 91) {
            let close = start == 123 ? 125 : 93;
            offset = report_spaces(input,offset+1u64);
            if (report_peek(input,offset) != close) {
                if (close == 125) {
                    offset = report_key_end(input,offset);
                    if (offset == 0u64) { return 0u64; }
                }
                unsafe_position<u8>(report_offset(containers,depth)) = u8(close);
                depth += 1u64;
                continue;
            }
            offset += 1u64;
        } else {
            offset = report_atom(input,offset,start);
            if (offset == 0u64) { return 0u64; }
        }
        while (depth != 0u64) {
            offset = report_spaces(input,offset);
            let separator = report_peek(input,offset);
            let close = u32(unsafe_position<u8>(report_offset(containers,depth-1u64)));
            if (separator == close) {
                depth -= 1u64;
                offset += 1u64;
                continue;
            }
            if (separator != 44) { return 0u64; }
            offset = report_spaces(input,offset+1u64);
            if (close == 125) {
                offset = report_key_end(input,offset);
                if (offset == 0u64) { return 0u64; }
            }
            break;
        }
        if (depth == 0u64) { return offset; }
    }
}

bool report_text<const N:u32>(RuntimeJsonValue value, read array<u8,N> expected) on cpu {
    if (value.kind != REPORT_STRING) { return false; }
    let input = value.bytes;
    usize offset = 1u64;
    for (index in 0..N) {
        u32 byte = report_byte(input,offset);
        if (byte == 34) { return false; }
        offset += 1u64;
        if (byte == 92) {
            let escape = report_escape(input,offset);
            byte = escape.scalar;
            offset = escape.end;
        }
        if (byte != u32(expected[index])) { return false; }
    }
    return offset == input.bytes-1u64;
}

RuntimeReportFields read_report_fields(ReportPart input,address containers) on cpu {
    let absent = RuntimeJsonValue(report_absent(),0);
    RuntimeArchiveFields fields = RuntimeArchiveFields(absent,absent,absent,absent);
    usize offset = report_spaces(input,1u64);
    if (report_peek(input,offset) == 125) { return RuntimeReportFields(fields,offset+1u64); }
    while (true) {
        let key_end = report_string(input,offset);
        if (key_end == 0u64) { break; }
        let key = RuntimeJsonValue(report_part(input,offset,key_end),REPORT_STRING);
        let colon = report_spaces(input,key_end);
        if (report_peek(input,colon) != 58) { break; }
        let first = report_spaces(input,colon+1u64);
        let end = skip_report_value(input,containers,first);
        if (end == 0u64) { break; }
        let value = RuntimeJsonValue(report_part(input,first,end),report_kind(report_peek(input,first)));
        if (report_text(key,"reason")) { fields.reason = value; }
        else if (report_text(key,"target")) { fields.target = value; }
        else if (report_text(key,"filenames")) { fields.filenames = value; }
        else if (report_text(key,"name")) { fields.name = value; }
        offset = report_spaces(input,end);
        let separator = report_peek(input,offset);
        if (separator == 125) { return RuntimeReportFields(fields,offset+1u64); }
        if (separator != 44) { break; }
        offset = report_spaces(input,offset+1u64);
    }
    return RuntimeReportFields(fields,0u64);
}

bool report_runtime_target(RuntimeJsonValue value,address containers) on cpu {
    if (value.kind != REPORT_OBJECT) { return false; }
    let target = read_report_fields(value.bytes,containers);
    return report_text(target.fields.name,"blcompute");
}

void report_put(address output,usize offset,u32 byte) on cpu {
    unsafe_position<u8>(report_offset(output,offset)) = u8(byte);
}

usize report_put_scalar(address output,usize offset,u32 scalar) on cpu {
    if (scalar < 0x80) {
        report_put(output,offset,scalar);
        return offset+1u64;
    }
    if (scalar < 0x800) {
        report_put(output,offset,0xc0 | (scalar>>6));
        report_put(output,offset+1u64,0x80 | (scalar&63));
        return offset+2u64;
    }
    if (scalar < 0x10000) {
        report_put(output,offset,0xe0 | (scalar>>12));
        report_put(output,offset+1u64,0x80 | ((scalar>>6)&63));
        report_put(output,offset+2u64,0x80 | (scalar&63));
        return offset+3u64;
    }
    report_put(output,offset,0xf0 | (scalar>>18));
    report_put(output,offset+1u64,0x80 | ((scalar>>12)&63));
    report_put(output,offset+2u64,0x80 | ((scalar>>6)&63));
    report_put(output,offset+3u64,0x80 | (scalar&63));
    return offset+4u64;
}

SourceBytes report_filename(ReportPart input) on cpu {
    let absent = SourceBytes(address(),0u64,StorageError(0,0));
    let output = HeapAlloc(GetProcessHeap(),4,input.bytes);
    usize offset = 1u64;
    usize used = 0u64;
    while (offset < input.bytes-1u64) {
        let byte = report_byte(input,offset);
        offset += 1u64;
        if (byte == 92) {
            let escape = report_escape(input,offset);
            used = report_put_scalar(output,used,escape.scalar);
            offset = escape.end;
        } else {
            report_put(output,used,byte);
            used += 1u64;
        }
    }
    usize end = used;
    while (end != 0u64) {
        let last = unsafe_position<u8>(report_offset(output,end-1u64));
        if (last != u8(47) && last != u8(92)) { break; }
        end -= 1u64;
    }
    let decoded = ReportPart(output,end);
    if (end > 4u64 && report_word(decoded,end-4u64,".lib")) {
        let preceding = report_byte(decoded,end-5u64);
        if (preceding != 47 && preceding != 92 && preceding != 58) {
            return SourceBytes(output,used,StorageError(0,0));
        }
    }
    release_source(output);
    return absent;
}

usize report_line_end(ReportPart input,usize first) on cpu {
    usize end = first;
    while (end < input.bytes && report_byte(input,end) != 10) { end += 1u64; }
    return end;
}

void release_report_input(address data) on cpu { release_source(data); }

void runtime_report_message<const N:u32>(RuntimeCargoReportHost host,read array<u8,N> text) on cpu
    requires nonzero(host.diagnostic) {
    host.diagnostic(host.context,ReportPart(address_of(text[0]),u64(N)));
}

Utf8Prefix report_utf8_prefix(ReportPart text,usize start) on cpu {
    let first=report_byte(text,start);
    if (first<0x80) { return Utf8Prefix(first,1,Utf8Issue::None); }
    return utf8_prefix(first,report_peek(text,start+1u64),report_peek(text,start+2u64),
        report_peek(text,start+3u64),text.bytes-start);
}

bool valid_report_text(ReportPart text,RuntimeCargoReportHost host) on cpu
    requires nonzero(host.invalid_text) {
    usize start=0u64;
    while (start<text.bytes) {
        let prefix=report_utf8_prefix(text,start);
        if (prefix.issue!=Utf8Issue::None) {
            host.invalid_text(host.context,text);
            return false;
        }
        start+=u64(prefix.bytes);
    }
    return true;
}

void report_lossy_diagnostic(ReportPart text,RuntimeCargoReportHost host) on cpu
    requires nonzero(host.diagnostic) {
    usize start=0u64;
    usize cursor=0u64;
    while (cursor<text.bytes) {
        let prefix=report_utf8_prefix(text,cursor);
        let end=cursor+u64(prefix.bytes);
        if (prefix.issue!=Utf8Issue::None) {
            if (start!=cursor) { host.diagnostic(host.context,report_part(text,start,cursor)); }
            runtime_report_message(host,"�");
            start=end;
        }
        cursor=end;
    }
    if (start!=cursor) { host.diagnostic(host.context,report_part(text,start,cursor)); }
}

SourceBytes reject_runtime_archive<const N:u32>(SourceBytes archive,RuntimeCargoReportHost host,read array<u8,N> text) on cpu
    requires nonzero(host.diagnostic) {
    if (archive.data != address()) { release_report_input(archive.data); }
    runtime_report_message(host,text);
    return SourceBytes(address(),0u64,StorageError(0,0));
}

SourceBytes runtime_cargo_archive(ReportPart stdout,RuntimeCargoReportHost host) on cpu
    requires nonzero(host.diagnostic) {
    // Each nested array or object occupies one opening byte of the original report.
    let allocation = own(HeapAlloc(GetProcessHeap(),4,stdout.bytes),release_report_input);
    let containers = allocation.value;
    SourceBytes archive = SourceBytes(address(),0u64,StorageError(0,0));
    usize start = 0u64;
    while (start < stdout.bytes) {
        let end = report_line_end(stdout,start);
        let line = report_part(stdout,start,end);
        start = end+1u64;
        if (report_peek(line,0u64) != 123) { continue; }
        let report = read_report_fields(line,containers);
        if (report.end == 0u64 || report_spaces(line,report.end) != line.bytes) {
            return reject_runtime_archive(archive,host,"Cargo 返回的执行库构建报告不是有效的 JSON");
        }
        let fields = report.fields;
        if (!report_text(fields.reason,"compiler-artifact") || !report_runtime_target(fields.target,containers)) { continue; }
        if (fields.filenames.kind != REPORT_ARRAY) {
            return reject_runtime_archive(archive,host,"Cargo 未返回执行库的产物文件名");
        }
        let paths = fields.filenames.bytes;
        usize offset = report_spaces(paths,1u64);
        while (report_peek(paths,offset) != 93) {
            let path_end = skip_report_value(paths,containers,offset);
            if (report_peek(paths,offset) == 34) {
                let candidate = report_filename(report_part(paths,offset,path_end));
                if (candidate.data != address()) {
                    if (archive.data != address()) {
                        release_source(candidate.data);
                        return reject_runtime_archive(archive,host,"Cargo 返回了多个执行库静态归档");
                    }
                    archive = candidate;
                }
            }
            offset = report_spaces(paths,path_end);
            if (report_peek(paths,offset) != 44) { break; }
            offset = report_spaces(paths,offset+1u64);
        }
    }
    if (archive.data == address()) { runtime_report_message(host,"Cargo 未返回执行库的静态归档"); }
    return archive;
}


// The caller validated UTF-8 before borrowing the report.
struct ReportScalar { u32 value; usize bytes; };
ReportScalar report_utf8(ReportPart input,usize index) on cpu {
    let prefix=report_utf8_prefix(input,index);
    return ReportScalar(prefix.value,u64(prefix.bytes));
}

bool report_whitespace(u32 scalar) on cpu {
    return (scalar >= 9 && scalar <= 13) || scalar == 32 || scalar == 0x85 || scalar == 0xa0
        || scalar == 0x1680 || (scalar >= 0x2000 && scalar <= 0x200a) || scalar == 0x2028
        || scalar == 0x2029 || scalar == 0x202f || scalar == 0x205f || scalar == 0x3000;
}

usize report_skip_white(ReportPart input,usize position) on cpu {
    usize next = position;
    while (next < input.bytes) {
        let scalar = report_utf8(input,next);
        if (!report_whitespace(scalar.value)) { break; }
        next += scalar.bytes;
    }
    return next;
}

void cargo_unit(address arguments,u16 unit) on cpu {
    append_encoded(arguments,address_of(unit),2u64);
}

extern "C" void append_cargo_text(address arguments,address data,u64 count) on cpu {
    let text = ReportPart(data,count);
    usize offset = 0u64;
    while (offset < count) {
        let scalar = report_utf8(text,offset);
        if (scalar.value < 0x10000) {
            cargo_unit(arguments,u16(scalar.value));
        } else {
            let value = scalar.value - 0x10000;
            cargo_unit(arguments,u16(0xd800 + (value >> 10)));
            cargo_unit(arguments,u16(0xdc00 + (value & 1023)));
        }
        offset += scalar.bytes;
    }
}

void cargo_text<const N:u32>(address arguments,read array<u8,N> text) on cpu {
    append_cargo_text(arguments,address_of(text[0]),u64(N));
}

void cargo_arguments<const N:u32>(address arguments,read array<u8,N> text) on cpu {
    array<u16,N> wide = array<u16,N>(u16(0));
    for (index in 0..N) {
        wide[index] = text[index] == u8(124) ? u16(0) : u16(text[index]);
    }
    append_encoded(arguments,address_of(wide[0]),u64(N) * 2u64);
}

void cargo_path(address arguments,UnitSpan path) on cpu {
    append_encoded(arguments,path.data,path.length * 2u64);
    cargo_unit(arguments,u16(0));
}

void cargo_config<const N:u32>(address arguments,read array<u8,N> key,ReportPart value) on cpu {
    cargo_arguments(arguments,"--config|");
    cargo_text(arguments,key);
    cargo_unit(arguments,u16(61));
    append_json_string(value.data,value.bytes,arguments,c_function(append_cargo_text));
    cargo_unit(arguments,u16(0));
}

void cargo_jobs(address arguments,usize jobs) on cpu {
    cargo_text(arguments,"--jobs=");
    decimal(ArtifactSink(arguments,c_function(append_cargo_text)),jobs);
    cargo_unit(arguments,u16(0));
}

extern "C" HostProcessOutput launch_runtime_cargo(RuntimeCargoRequest request,usize jobs,usize mask,u16 group) on cpu {
    let empty = SourceBytes(address(),0u64,StorageError(0,0));
    array<u16,10> manifest_name = array<u16,10>(u16(67),u16(97),u16(114),u16(103),u16(111),
        u16(46),u16(116),u16(111),u16(109),u16(108));
    let manifest = join_owned_path(request.directory,UnitSpan(address_of(manifest_name[0]),10u64));
    if (manifest.status != 0) { return HostProcessOutput(empty,empty,0,manifest.status); }

    ArtifactBuffer arguments = ArtifactBuffer(address(),0u64,0u64,false);
    let builder = address_of(arguments);
    cargo_arguments(builder,"rustc|");
    cargo_jobs(builder,jobs);
    cargo_arguments(builder,"--offline|--locked|--release|--manifest-path|");
    cargo_path(builder,UnitSpan(manifest.name,manifest.units));
    release_native_path(manifest);
    cargo_arguments(builder,"--target-dir|");
    cargo_path(builder,request.workspace);
    cargo_arguments(builder,"--package|blcompute|");
    cargo_config(builder,"build.build-dir",request.cache);
    cargo_arguments(builder,"--lib|--no-default-features|--config|profile.release.lto=false|--color|never|--message-format=json-render-diagnostics|");
    if (request.value_archive.data != address()) {
        cargo_config(builder,"env.BLINK_DEVELOPMENT_VALUE_ARCHIVE.value",request.value_archive);
        cargo_arguments(builder,"--config|env.BLINK_DEVELOPMENT_VALUE_ARCHIVE.force=true|");
    }
    cargo_arguments(builder,"--|--print|native-static-libs|");
    let buffer = own(arguments.data,release_artifact_bytes);
    if (arguments.failed) { return HostProcessOutput(empty,empty,0,8); }
    return run_compiler_process(request.directory.data,buffer.value,arguments.length / 2u64,mask,group);
}

ReportPart runtime_native_libraries(ReportPart stderr) on cpu {
    usize start = 0u64;
    while (start < stderr.bytes) {
        let end = report_line_end(stderr,start);
        let line = report_part(stderr,start,end);
        start = end+1u64;
        let prefix = report_skip_white(line,0u64);
        let body = prefix+26u64;
        if (report_word(line,prefix,"note: native-static-libs: ") && report_skip_white(line,body) != line.bytes) {
            return report_part(line,body,line.bytes);
        }
    }
    return report_absent();
}

void collect_runtime_libraries(ReportPart first, ReportPart list, address context,
    cfn<void,address,ReportPart> emit, address identity) on cpu requires nonzero(emit) {
    DigestState state = sha256_start();
    array<u8,21> kind = "BlinkNativeLibraries1";
    sha256_update(state,address_of(kind[0]),21u64);
    if (first.bytes != 0u64) {
        digest_field(state,DigestField(first.data,first.bytes));
        emit(context,first);
    }
    usize offset = report_skip_white(list,0u64);
    while (offset < list.bytes) {
        let first_word = offset;
        while (offset < list.bytes) {
            let scalar = report_utf8(list,offset);
            if (report_whitespace(scalar.value)) { break; }
            offset += scalar.bytes;
        }
        let word = report_part(list,first_word,offset);
        digest_field(state,DigestField(word.data,word.bytes));
        emit(context,word);
        offset = report_skip_white(list,offset);
    }
    sha256_finish(state,identity);
}

ArtifactBuffer runtime_wide(ReportPart path) on cpu {
    ArtifactBuffer wide = ArtifactBuffer(address(),0u64,0u64,false);
    let buffer = address_of(wide);
    append_cargo_text(buffer,path.data,path.bytes);
    cargo_unit(buffer,u16(0));
    return wide;
}

array<u16,N> runtime_ascii_path<const N:u32>(read array<u8,N> text) on cpu {
    array<u16,N> units=array<u16,N>(u16(0));
    for (index in 0..N) {
        units[index]=text[index]==u8(47) ? u16(92) : u16(text[index]);
    }
    return units;
}

void release_runtime_workspace_paths(RuntimeWorkspace workspace) on cpu {
    if (workspace.directory.data!=address()) { release_artifact_bytes(workspace.directory.data); }
    if (workspace.cache.data!=address()) { release_source(workspace.cache.data); }
    if (workspace.path.data!=address()) { release_source(workspace.path.data); }
}

u32 prepare_workspace_cache(UnitSpan directory,inout ReportPart cache) on cpu {
    let suffix=runtime_ascii_path("target/dll");
    let name=join_owned_path(directory,UnitSpan(address_of(suffix[0]),10u64));
    let owned=own(name,release_native_path);
    if (name.status!=0) { return name.status; }
    let bytes=WideCharToMultiByte(65001,128,owned.value.name,i32(name.units),address(),i32(0),address(),address());
    if (bytes<=i32(0)) { return GetLastError(); }
    let storage=HeapAlloc(GetProcessHeap(),0,u64(bytes));
    if (storage==address()) { return 8; }
    cache=ReportPart(storage,u64(bytes));
    let written=WideCharToMultiByte(65001,128,owned.value.name,i32(name.units),storage,bytes,address(),address());
    return written==bytes ? 0 : GetLastError();
}

u32 prepare_workspace_path(inout RuntimeWorkspace workspace,ReportPart package) on cpu {
    let wide=runtime_wide(package);
    workspace.directory=UnitSpan(wide.data,0u64);
    if (wide.failed) { return 8; }
    let crates=canonical_parent_length(UnitSpan(wide.data,wide.length/2u64-1u64));
    let sdk=canonical_parent_length(UnitSpan(wide.data,crates));
    if (sdk==0u64) { return 3; }
    unsafe_position<u16>(unsafe_address(address_bits(wide.data)+sdk*2u64))=u16(0);
    workspace.directory.length=sdk;
    let cache_status=prepare_workspace_cache(workspace.directory,workspace.cache);
    if (cache_status!=0) { return cache_status; }

    let suffix=runtime_ascii_path("target/blc-object");
    let parent=own(join_owned_path(workspace.directory,UnitSpan(address_of(suffix[0]),17u64)),release_native_path);
    if (parent.value.status!=0) { return parent.value.status; }
    let created=create_output_directories(parent.value.name,parent.value.units);
    if (created!=0) { return created; }

    let identity=temporary_identity();
    if (identity.status!=0) { return identity.status; }
    let path=join_owned_path(UnitSpan(parent.value.name,parent.value.units),UnitSpan(address_of(identity.units[0]),32u64));
    if (path.status!=0) { return path.status; }
    let native=own(native_path(path.name,path.units,true),release_native_path);
    let status=native.value.status!=0 ? native.value.status :
        (CreateDirectoryW(native.value.name,address())==0 ? GetLastError() : 0);
    if (status!=0) {
        release_native_path(path);
        return status;
    }
    workspace.path=UnitSpan(path.name,path.units);
    return 0;
}

extern "C" RuntimeWorkspaceOpen prepare_runtime_workspace(ReportPart package) on cpu {
    let empty=UnitSpan(address(),0u64);
    RuntimeWorkspace workspace=RuntimeWorkspace(empty,empty,report_absent());
    let status=prepare_workspace_path(workspace,package);
    if (status!=0) {
        release_runtime_workspace_paths(workspace);
        workspace=RuntimeWorkspace(empty,empty,report_absent());
    }
    return RuntimeWorkspaceOpen(workspace,status);
}

extern "C" u32 finish_runtime_workspace(RuntimeWorkspace workspace) on cpu {
    let status=remove_runtime_workspace(workspace.path.data,workspace.path.length);
    release_runtime_workspace_paths(workspace);
    return status;
}

ArtifactBuffer runtime_shared_name(ReportPart cache,SourceBytes archive) on cpu {
    array<u8,32> digest = array<u8,32>(u8(0));
    array<u8,64> hexadecimal = array<u8,64>(u8(0));
    sha256(archive.data,archive.length,address_of(digest[0]));
    write_hexadecimal(address_of(digest[0]),32u64,address_of(hexadecimal[0]));
    ArtifactBuffer name = ArtifactBuffer(address(),0u64,0u64,false);
    let buffer = address_of(name);
    let prefix = "\\blink-runtime-";
    let suffix = ".lib";
    append_encoded(buffer,cache.data,cache.bytes);
    append_encoded(buffer,address_of(prefix[0]),15u64);
    append_encoded(buffer,address_of(hexadecimal[0]),64u64);
    append_encoded(buffer,address_of(suffix[0]),4u64);
    return name;
}

u32 runtime_cache_status(UnitSpan path) on cpu {
    let physical = native_path(path.data,path.length,true);
    if (physical.status != 0) { return physical.status; }
    let attributes = GetFileAttributesW(physical.name);
    let status = attributes == 0xffffffff ? GetLastError() : 0;
    release_native_path(physical);
    return status;
}

RuntimeArchiveDelivery runtime_delivery(RuntimeArchiveStatus status,u32 system) on cpu {
    return RuntimeArchiveDelivery(status,system,StorageError(0,0),
        HostPublishResult(HostWriteResult(HostWriteKind::Written,0),0,0));
}

RuntimeArchiveDelivery runtime_read_failure(StorageError error) on cpu {
    return RuntimeArchiveDelivery(RuntimeArchiveStatus::Read,0,error,
        HostPublishResult(HostWriteResult(HostWriteKind::Written,0),0,0));
}

RuntimeArchiveDelivery publish_runtime_archive(UnitSpan destination,ReportPart cache,UnitSpan workspace,SourceBytes archive) on cpu {
    let existing = runtime_cache_status(destination);
    if (existing == 0) { return runtime_delivery(RuntimeArchiveStatus::Ready,0); }
    if (existing != 2 && existing != 3) { return runtime_delivery(RuntimeArchiveStatus::System,existing); }

    let directory = runtime_wide(cache);
    let directory_bytes = own(directory.data,release_artifact_bytes);
    if (directory.failed) { return runtime_delivery(RuntimeArchiveStatus::System,8); }
    let created = create_output_directories(directory_bytes.value,directory.length / 2u64 - 1u64);
    if (created != 0) { return runtime_delivery(RuntimeArchiveStatus::System,created); }

    let temporary_name = array<u16,11>(u16(114),u16(117),u16(110),u16(116),u16(105),u16(109),
        u16(101),u16(46),u16(108),u16(105),u16(98));
    let temporary = join_owned_path(workspace,UnitSpan(address_of(temporary_name[0]),11u64));
    if (temporary.status != 0) { return runtime_delivery(RuntimeArchiveStatus::System,temporary.status); }
    let part = HostFilePart(archive.data,archive.length);
    let published = publish_file_parts(destination.data,destination.length,
        temporary.name,temporary.units,address_of(part),1u64,0);
    release_native_path(temporary);

    // Another publisher of this content identity may have won the atomic rename.
    let installed = published.replacement == 0 || published.replacement == 80 || published.replacement == 183;
    if (published.written.kind == HostWriteKind::Written && published.cleanup == 0 && installed) {
        return runtime_delivery(RuntimeArchiveStatus::Ready,0);
    }
    return RuntimeArchiveDelivery(RuntimeArchiveStatus::Publish,0,StorageError(0,0),published);
}

RuntimeArchiveDelivery deliver_runtime_archive(ReportPart stdout,ReportPart stderr,
    ReportPart cache,UnitSpan workspace,RuntimeCargoReportHost host,address identity) on cpu
    requires nonzero(host.library) requires nonzero(host.diagnostic) {
    let dependencies = runtime_native_libraries(stderr);
    if (dependencies.data == address()) {
        runtime_report_message(host,"Rust 未返回静态目标库的本机库依赖");
        return runtime_delivery(RuntimeArchiveStatus::Reported,0);
    }

    let selected = runtime_cargo_archive(stdout,host);
    if (selected.data == address()) { return runtime_delivery(RuntimeArchiveStatus::Reported,0); }
    let report = own(selected.data,release_report_input);

    let path = runtime_wide(ReportPart(report.value,selected.length));
    let path_bytes = own(path.data,release_artifact_bytes);
    if (path.failed) { return runtime_delivery(RuntimeArchiveStatus::System,8); }
    let opened = read_host_file(path_bytes.value,path.length / 2u64 - 1u64);
    let artifact = own(opened.bytes.data,release_report_input);
    if (opened.open_status != 0) { return runtime_delivery(RuntimeArchiveStatus::System,opened.open_status); }
    if (opened.bytes.error.kind != 0) { return runtime_read_failure(opened.bytes.error); }

    let bytes = SourceBytes(artifact.value,opened.bytes.length,opened.bytes.error);
    let shared = runtime_shared_name(cache,bytes);
    let shared_bytes = own(shared.data,release_artifact_bytes);
    if (shared.failed) { return runtime_delivery(RuntimeArchiveStatus::System,8); }
    let name = ReportPart(shared_bytes.value,shared.length);
    let destination = runtime_wide(name);
    let destination_bytes = own(destination.data,release_artifact_bytes);
    if (destination.failed) { return runtime_delivery(RuntimeArchiveStatus::System,8); }
    let result = publish_runtime_archive(UnitSpan(destination_bytes.value,destination.length / 2u64 - 1u64),
        cache,workspace,bytes);
    if (result.status == RuntimeArchiveStatus::Ready) {
        collect_runtime_libraries(name,dependencies,host.context,host.library,identity);
    }
    return result;
}

extern "C" RuntimeArchiveDelivery finish_runtime_cargo(u32 succeeded,ReportPart stdout,ReportPart stderr,
    ReportPart cache,UnitSpan workspace,RuntimeCargoReportHost host,address identity) on cpu
    requires nonzero(host.library) requires nonzero(host.invalid_text) requires nonzero(host.diagnostic) {
    if (!valid_report_text(stderr,host)) { return runtime_delivery(RuntimeArchiveStatus::InvalidText,0); }
    if (succeeded != 0) {
        if (!valid_report_text(stdout,host)) { return runtime_delivery(RuntimeArchiveStatus::InvalidText,0); }
        return deliver_runtime_archive(stdout,stderr,cache,workspace,host,identity);
    }

    runtime_report_message(host,"执行库编译失败：\n");
    usize start = 0u64;
    while (start < stdout.bytes) {
        let end = report_line_end(stdout,start);
        let next = end == stdout.bytes ? end : end+1u64;
        if (report_byte(stdout,start) != 123) { report_lossy_diagnostic(report_part(stdout,start,next),host); }
        start = next;
    }
    host.diagnostic(host.context,stderr);
    return runtime_delivery(RuntimeArchiveStatus::Reported,0);
}

extern "C" RuntimeArchiveDelivery read_installed_runtime(UnitSpan root,RuntimeCargoReportHost host,address identity) on cpu
    requires nonzero(host.library) requires nonzero(host.invalid_text) {
    let prefix = SDK_RUNTIME_PREFIX;
    let filename = "native-static-libs.txt";
    array<u16,SDK_RUNTIME_PREFIX_BYTES+22> tail = array<u16,SDK_RUNTIME_PREFIX_BYTES+22>(u16(0));
    for (index in 0..SDK_RUNTIME_PREFIX_BYTES) {
        let byte = prefix[index];
        tail[index] = byte == u8(47) ? u16(92) : u16(byte);
    }
    for (index in 0..22) {
        tail[u32(index)+SDK_RUNTIME_PREFIX_BYTES] = u16(filename[index]);
    }
    let manifest = join_owned_path(root,UnitSpan(address_of(tail[0]),u64(SDK_RUNTIME_PREFIX_BYTES)+22u64));
    if (manifest.status != 0) { return runtime_delivery(RuntimeArchiveStatus::System,manifest.status); }
    let opened = read_host_file(manifest.name,manifest.units);
    release_native_path(manifest);
    let contents = own(opened.bytes.data,release_report_input);
    if (opened.open_status != 0) { return runtime_delivery(RuntimeArchiveStatus::System,opened.open_status); }
    if (opened.bytes.error.kind != 0) { return runtime_read_failure(opened.bytes.error); }
    let list = ReportPart(contents.value,opened.bytes.length);
    if (!valid_report_text(list,host)) { return runtime_delivery(RuntimeArchiveStatus::InvalidText,0); }
    collect_runtime_libraries(report_absent(),list,host.context,host.library,identity);
    return runtime_delivery(RuntimeArchiveStatus::Ready,0);
}
