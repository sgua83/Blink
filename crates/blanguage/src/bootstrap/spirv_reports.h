module bootstrap.spirv_reports;
import bootstrap.spirv_observation;

enum EncodeStatus:u32 { Ready=0; FormatError=1; NoMemory=2; };
struct Encoding {
    address data;
    u64 length;
    u64 word_offset;
    EncodeStatus status;
};
struct SpirvByteEncoding { Encoding report; bool partial_word; };

extern "C" Encoding encode_spirv(address words,u64 count) on cpu;
extern "C" SpirvByteEncoding encode_spirv_bytes(address data,u64 length) on cpu;
extern "C" Encoding encode_shader(ShaderView shader) on cpu;
extern "C" Encoding encode_spirv_image(Text name,u64 count,ImageSource source) on cpu
    requires nonzero(source.stage) requires nonzero(source.additional) requires nonzero(source.sorted);
