module codec.resource_pod_wire;
import codec.value_wire;

struct PodRangeResult {
    u32 tag;
    u32 reserved;
    u64 words;
};

struct PodPrefixCount {
    u64 binding;
    u32 word;
};

extern "C" void pod_write_u32_word(
    u32 value,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append);

extern "C" ReadStatus pod_read_access(Bytes input, inout u64 position, inout u32 output) on cpu;
extern "C" ReadStatus pod_read_target(Bytes input, inout u64 position, inout u32 output) on cpu;
extern "C" ReadStatus pod_read_contract_kind(Bytes input, inout u64 position, inout u32 output) on cpu;
extern "C" ReadStatus pod_read_texture_dimension(Bytes input, inout u64 position, inout u32 output) on cpu;
extern "C" ReadStatus pod_read_texture_format(Bytes input, inout u64 position, inout u32 output) on cpu;
extern "C" ReadStatus pod_read_texture_binding_kind(Bytes input, inout u64 position, inout u32 output) on cpu;
extern "C" ReadStatus pod_read_call_parameter_kind_tag(Bytes input, inout u64 position, inout u32 output) on cpu;

extern "C" void pod_write_scalar(
    u8 value,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append);

extern "C" ReadStatus pod_read_scalar(Bytes input, inout u64 position, inout u8 output) on cpu;

extern "C" void pod_write_range_result(
    address value,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append);

extern "C" ReadStatus pod_read_range_result(
    Bytes input,
    inout u64 position,
    inout PodRangeResult output
) on cpu;

extern "C" void pod_write_prefix_count(
    read PodPrefixCount value,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append);

extern "C" ReadStatus pod_read_prefix_count(
    Bytes input,
    inout u64 position,
    inout PodPrefixCount output
) on cpu;

extern "C" void pod_write_element_fact_index(
    u64 binding,
    u32 offset,
    u64 target,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append);

extern "C" ReadStatus pod_read_element_fact(
    Bytes input,
    inout u64 position,
    inout u32 is_index,
    inout u64 binding,
    inout u32 offset,
    inout u64 target
) on cpu;
