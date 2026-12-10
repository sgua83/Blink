module bootstrap.spirv_observation;
import spirv.scan_roles;
import bootstrap.spirv_observation_catalog;
import bootstrap.spirv_observation_format;
import bootstrap.spirv_observation_decode;
import bootstrap.spirv_observation_image;

extern "C" ReadOutcome read_module(Words input, Host host) on cpu requires nonzero(host.append) {
    return impl_read_module(input, host);
}

extern "C" BytesOutcome read_bytes(address data, u64 length, Host host) on cpu requires nonzero(host.append) {
    return impl_read_bytes(data, length, host);
}

extern "C" void finish(address output, Text instructions, cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    impl_finish(output, instructions, append);
}

AdditionalEntries select_entries(StageShaders inputs, address additional, ImageSource source) on cpu
    requires nonzero(source.words) {
    return impl_select_entries(inputs, additional, source);
}

extern "C" ReadOutcome write_shader(ShaderView shader, ImageOutput output) on cpu
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear) {
    return impl_write_shader(shader, output);
}

extern "C" ReadOutcome write_image(Text name, u64 stages, u64 plan, ImageSource source, ImageOutput output) on cpu
    requires nonzero(source.stage) requires nonzero(source.words) requires nonzero(source.shader)
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear) {
    return impl_write_image(name, stages, plan, source, output);
}
