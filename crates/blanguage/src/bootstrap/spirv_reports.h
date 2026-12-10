module bootstrap.spirv_reports;
import bootstrap.spirv_observation;
import bootstrap.spirv_observation_catalog;
import bootstrap.spirv_observation_image;

enum EncodeStatus:u32 { Ready=0; FormatError=1; NoMemory=2; };
struct Encoding {
    address data;
    u64 length;
    u64 word_offset;
    EncodeStatus status;
};
enum ByteResult : u32 { Standard = 0; TextError = 1; };
struct SpirvByteEncoding { Encoding report; ByteResult result; };

extern "C" Encoding encode_spirv(address words,u64 count) on cpu;
extern "C" SpirvByteEncoding encode_spirv_bytes(address data,u64 length) on cpu;
extern "C" Encoding encode_shader(ShaderView shader) on cpu;
extern "C" Encoding encode_spirv_image(Text name,u64 stages,u64 plan,ImageSource source) on cpu
    requires nonzero(source.stage) requires nonzero(source.words) requires nonzero(source.shader);
