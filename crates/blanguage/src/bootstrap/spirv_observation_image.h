module bootstrap.spirv_observation_image;
import spirv.scan_roles;
import bootstrap.spirv_observation_catalog;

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

AdditionalEntries impl_select_entries(StageShaders inputs, address additional, ImageSource source) on cpu
    requires nonzero(source.words);
ReadOutcome impl_write_shader(ShaderView shader, ImageOutput output) on cpu
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear);
ReadOutcome impl_write_image(Text name, u64 stages, u64 plan, ImageSource source, ImageOutput output) on cpu
    requires nonzero(source.stage) requires nonzero(source.words) requires nonzero(source.shader)
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear);
