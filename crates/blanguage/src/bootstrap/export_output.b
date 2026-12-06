module bootstrap.export_output;
import bootstrap.host_file;
import bootstrap.ast_storage;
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

bool bll_extension(OutputDirectory path) on cpu {
    let stem = file_stem(UnitSpan(path.data,path.length));
    if (stem.data == address()) { return false; }
    u64 suffix = address_bits(stem.data)-address_bits(path.data)+stem.length*2u64;
    if (suffix+8u64 != path.length*2u64) { return false; }
    u64 bytes = address_bits(path.data)+suffix;
    return unsafe_position<u16>(unsafe_address(bytes)) == u16(46)
        && unsafe_position<u16>(unsafe_address(bytes+2u64)) == u16(98)
        && unsafe_position<u16>(unsafe_address(bytes+4u64)) == u16(108)
        && unsafe_position<u16>(unsafe_address(bytes+6u64)) == u16(108);
}

extern "C" ImageExportResult link_entry_image(ImageExportPath source, ImageExportPath target,
    u64 input_count, ImageProduct product, ArtifactSink report,
    cfn<AssembledImage,address,EncodedBytes,EncodedBytes> assemble_cpu,
    cfn<AssembledImage,address,EncodedBytes> assemble_gpu) on cpu
    requires nonzero(report.append) requires nonzero(assemble_cpu) requires nonzero(assemble_gpu) {
    bool gpu_library = product == ImageProduct::GpuLibrary;
    if (gpu_library && !bll_extension(target.native_path)) {
        return ImageExportResult(0,0,0,0,OutputIo(0,0),3);
    }
    let file = read_host_file(source.native_path.data,source.native_path.length);
    let bytes = file.bytes;
    ImageExportResult result = ImageExportResult(file.open_status,bytes.error.kind,bytes.error.native_code,0,OutputIo(0,0),0);
    u64 length = 0u64;
    if (file.open_status == 0 && bytes.error.kind == 0) {
        let envelope = read_build_image(ReadBytes(bytes.data,bytes.length));
        result.envelope_status = envelope.status;
        if (envelope.status == 0) {
            EncodedBytes image = EncodedBytes(envelope.image.bytes,envelope.image.length);
            if (gpu_library) {
                let compiled = assemble_gpu(report.context,image);
                image = compiled.image;
                result.assembly_status = compiled.status;
            } else if (envelope.contracts.bytes != address()) {
                let compiled = assemble_cpu(report.context,image,EncodedBytes(envelope.contracts.bytes,envelope.contracts.length));
                image = compiled.image;
                result.assembly_status = compiled.status;
            } else if (input_count != 1u64) {
                result.assembly_status = 2;
            }
            if (result.assembly_status == 0) {
                length = image.length;
                let path = target.native_path;
                HostWriteResult write;
                if (gpu_library) {
                    write = write_host_output(path.data,path.length,image.data,length);
                } else {
                    write = create_host_output(path.data,path.length,image.data,length);
                }
                result.write = OutputIo(u32(write.kind),write.status);
            }
        }
    }
    if (bytes.data != address()) { release_source(bytes.data); }
    if (!gpu_library && result.open_status == 0 && result.read_kind == 0 && result.envelope_status == 0 && result.assembly_status == 0 && result.write.kind == 0) {
        image_report_text(report,"{\"kind\":\"execution_image_export\",\"source_path\":");
        image_report_path(report,source);
        image_report_text(report,",\"source_path_encoded_bytes\":");
        json_hex(report,source.name);
        image_report_text(report,",\"output_path\":");
        image_report_path(report,target);
        image_report_text(report,",\"output_path_encoded_bytes\":");
        json_hex(report,target.name);
        image_report_text(report,",\"byte_length\":");
        decimal(report,length);
        image_report_text(report,"}\n");
    }
    return result;
}
