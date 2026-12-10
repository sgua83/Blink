module bootstrap.spirv_observation;
import spirv.scan_roles;
import bootstrap.spirv_observation_catalog;
import bootstrap.spirv_observation_format;
import bootstrap.spirv_observation_decode;
import bootstrap.spirv_observation_image;

extern "C" ReadOutcome read_module(Words input, Host host) on cpu requires nonzero(host.append);

// The caller owns a native file buffer with the original little-endian bytes.
extern "C" BytesOutcome read_bytes(address data, u64 length, Host host) on cpu requires nonzero(host.append);
extern "C" void finish(address output, Text instructions, cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);

AdditionalEntries select_entries(StageShaders inputs, address additional, ImageSource source) on cpu
    requires nonzero(source.words);

extern "C" ReadOutcome write_shader(ShaderView shader, ImageOutput output) on cpu
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear);
extern "C" ReadOutcome write_image(Text name, u64 stages, u64 plan, ImageSource source, ImageOutput output) on cpu
    requires nonzero(source.stage) requires nonzero(source.words) requires nonzero(source.shader)
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear);
