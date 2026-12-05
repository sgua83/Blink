module bootstrap.spirv_observation;
import spirv.scan_roles;

struct Words { address data; u64 count; };
struct Text { address bytes; u64 count; };
struct Host {
    address summary;
    address instructions;
    address diagnostic;
    cfn<void,address,address,u64> append;
};
struct ReadOutcome {
    u64 word_offset;
    bool valid;
};
extern "C" ReadOutcome read_module(Words input,Host host) on cpu requires nonzero(host.append);

struct BytesOutcome { ReadOutcome decoded; bool partial_word; };
// The caller owns a native file buffer with the original little-endian bytes.
extern "C" BytesOutcome read_bytes(address data,u64 length,Host host) on cpu requires nonzero(host.append);
extern "C" void finish(address output,Text instructions,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);

struct ImageOutput {
    Host host;
    address early;
    cfn<Text,address> view;
    cfn<void,address> clear;
};
struct ShaderView { Words words; u64 ranks; };
struct StageView {
    StageShaders shaders;
    address additional;
    Words scan_add;
    Words finish_words;
    Text finish_name;
    Words dispatch;
    u64 shared_bytes;
};
struct ImageSource {
    address context;
    cfn<StageView,address,u64> stage;
    cfn<ShaderWords,address,u64> ensures memory(read) words;
    cfn<ShaderView,address,u64> shader;
};

AdditionalEntries select_entries(StageShaders inputs,address additional,ImageSource source) on cpu
    requires nonzero(source.words);

extern "C" ReadOutcome write_shader(ShaderView shader,ImageOutput output) on cpu
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear);
extern "C" ReadOutcome write_image(Text name,u64 stages,u64 plan,ImageSource source,ImageOutput output) on cpu
    requires nonzero(source.stage) requires nonzero(source.words) requires nonzero(source.shader)
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear);
