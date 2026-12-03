module bootstrap.export_output;
import bootstrap.host_file;
import bootstrap.metadata_read;
import blink.windows.coff;
import blink.windows.path_core;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address allocation) on cpu from "KERNEL32.dll";
extern "C" u32 GetLastError() on cpu ensures memory(read) from "KERNEL32.dll";
extern "C" i32 MultiByteToWideChar(u32 page,u32 flags,address input,i32 bytes,
    address output,i32 units) on cpu from "KERNEL32.dll";

const u32 NO_MEMORY = 8;
const u32 LONG_NAME = 206;
const u32 OPEN_ERROR = 1;

extern "C" u32 prepare_export_directory(OutputDirectory directory) on cpu {
    return create_output_directories(directory.data,directory.length);
}

extern "C" OutputIo write_export_output(OutputDirectory directory,address name,u64 name_bytes,
    address data,u64 bytes) on cpu {
    if (name_bytes > 0x7fffffffu64) { return OutputIo(OPEN_ERROR,LONG_NAME); }
    // A valid UTF-8 name uses no more UTF-16 units than input bytes.
    address wide = HeapAlloc(GetProcessHeap(),0,name_bytes * 2u64);
    if (wide == address()) { return OutputIo(OPEN_ERROR,NO_MEMORY); }
    i32 length = MultiByteToWideChar(65001,8,name,i32(name_bytes),wide,i32(name_bytes));
    if (length == i32(0)) {
        u32 status = GetLastError();
        HeapFree(GetProcessHeap(),0,wide);
        return OutputIo(OPEN_ERROR,status);
    }
    NativePath full = join_owned_path(UnitSpan(directory.data,directory.length),UnitSpan(wide,u64(length)));
    HeapFree(GetProcessHeap(),0,wide);
    if (full.name == address()) { return OutputIo(OPEN_ERROR,NO_MEMORY); }

    HostWriteResult written = write_host_output(full.name,full.units,data,bytes);
    release_native_path(full);
    return OutputIo(u32(written.kind),written.status);
}

void image_report_text<const N:u32>(ArtifactSink report,array<u8,N> text) on cpu
    requires nonzero(report.append) {
    report.append(report.context,address_of(text[0]),u64(N));
}

void image_report_path(ArtifactSink report,ImageExportPath path) on cpu requires nonzero(report.append) {
    if (path.text) { json_string(report,path.name); }
    else { image_report_text(report,"null"); }
}

extern "C" ImageExportResult write_execution_image(EncodedBytes artifact,OutputDirectory target) on cpu {
    let envelope = read_build_image(ReadBytes(artifact.data,artifact.length));
    if (envelope.status != 0) { return ImageExportResult(envelope.status,OutputIo(0,0),0u64); }
    let result = create_host_output(target.data,target.length,envelope.image.bytes,envelope.image.length);
    return ImageExportResult(0,OutputIo(u32(result.kind),result.status),envelope.image.length);
}

extern "C" ImageExportResult export_execution_image(EncodedBytes artifact,ImageExportPath source,
    ImageExportPath target,ArtifactSink report) on cpu requires nonzero(report.append) {
    let result = write_execution_image(artifact,target.native_path);
    if (result.envelope_status == 0 && result.write.kind == 0) {
        image_report_text(report,"{\"kind\":\"execution_image_export\",\"source_path\":");
        image_report_path(report,source);
        image_report_text(report,",\"source_path_encoded_bytes\":");
        json_hex(report,source.name);
        image_report_text(report,",\"output_path\":");
        image_report_path(report,target);
        image_report_text(report,",\"output_path_encoded_bytes\":");
        json_hex(report,target.name);
        image_report_text(report,",\"byte_length\":");
        decimal(report,result.length);
        image_report_text(report,"}");
    }
    return result;
}
