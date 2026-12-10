module bootstrap.spirv_reports;
import bootstrap.artifact_buffer;
import bootstrap.spirv_observation;
import bootstrap.spirv_observation_catalog;
import bootstrap.spirv_observation_image;

struct SpirvBuffers {
    ArtifactBuffer summary;
    ArtifactBuffer instructions;
    ArtifactBuffer diagnostic;
    ArtifactBuffer early;
};

SpirvBuffers spirv_buffers() on cpu {
    ArtifactBuffer empty = ArtifactBuffer(address(),0u64,0u64,false);
    return SpirvBuffers(empty,empty,empty,empty);
}

extern "C" Text view_spirv_buffer(address context) on cpu {
    let buffer = unsafe_position<ArtifactBuffer>(context);
    return Text(buffer.data,buffer.length);
}

extern "C" void clear_spirv_buffer(address context) on cpu {
    unsafe_position<ArtifactBuffer>(context).length = 0u64;
}

Encoding take_spirv_encoding(ReadOutcome decoded,SpirvBuffers buffers) on cpu {
    release_artifact_bytes(buffers.instructions.data);
    release_artifact_bytes(buffers.early.data);
    if (buffers.summary.failed || buffers.instructions.failed || buffers.diagnostic.failed || buffers.early.failed) {
        release_artifact_bytes(buffers.summary.data);
        release_artifact_bytes(buffers.diagnostic.data);
        return Encoding(address(),0u64,0xffffffffffffffffu64,EncodeStatus::NoMemory);
    }
    if (decoded.valid) {
        release_artifact_bytes(buffers.diagnostic.data);
        return Encoding(buffers.summary.data,buffers.summary.length,decoded.word_offset,EncodeStatus::Ready);
    }
    release_artifact_bytes(buffers.summary.data);
    return Encoding(buffers.diagnostic.data,buffers.diagnostic.length,decoded.word_offset,EncodeStatus::FormatError);
}

extern "C" SpirvByteEncoding encode_spirv_bytes(address data,u64 length) on cpu {
    SpirvBuffers buffers = spirv_buffers();
    Host host = Host(address_of(buffers.summary),address_of(buffers.instructions),
        address_of(buffers.diagnostic),c_function(append_encoded));
    BytesOutcome outcome = read_bytes(data,length,host);
    if (outcome.decoded.valid && !buffers.instructions.failed) {
        finish(host.summary,Text(buffers.instructions.data,buffers.instructions.length),c_function(append_encoded));
    }
    let report = take_spirv_encoding(outcome.decoded,buffers);
    let result = outcome.partial_word && report.status != EncodeStatus::Ready ? ByteResult::TextError : ByteResult::Standard;
    return SpirvByteEncoding(report,result);
}

extern "C" Encoding encode_spirv(address words,u64 count) on cpu {
    return encode_spirv_bytes(words,count * 4u64).report;
}

extern "C" Encoding encode_shader(ShaderView shader) on cpu {
    SpirvBuffers buffers = spirv_buffers();
    Host host = Host(address_of(buffers.summary),address_of(buffers.instructions),
        address_of(buffers.diagnostic),c_function(append_encoded));
    ImageOutput output = ImageOutput(host,address_of(buffers.early),
        c_function(view_spirv_buffer),c_function(clear_spirv_buffer));
    ReadOutcome decoded = write_shader(shader,output);
    return take_spirv_encoding(decoded,buffers);
}

extern "C" Encoding encode_spirv_image(Text name,u64 stages,u64 plan,ImageSource source) on cpu
    requires nonzero(source.stage) requires nonzero(source.words) requires nonzero(source.shader) {
    SpirvBuffers buffers = spirv_buffers();
    Host host = Host(address_of(buffers.summary),address_of(buffers.instructions),
        address_of(buffers.diagnostic),c_function(append_encoded));
    ImageOutput output = ImageOutput(host,address_of(buffers.early),
        c_function(view_spirv_buffer),c_function(clear_spirv_buffer));
    ReadOutcome decoded = write_image(name,stages,plan,source,output);
    return take_spirv_encoding(decoded,buffers);
}
