module bootstrap.value_proof_capture;

enum ValueCaptureKind:u32 { Full=0; Selected=1; Append=2; Returned=3; Projected=4; };
enum CaptureStorage:u32 { None=0; Project=1; ProjectAddress=2; ConditionsOnly=3; };
enum CapturePreparation:u32 { Preserve=0; AlignAddresses=1; };
struct ValueProofSource {
    address origins;
    address registers;
    usize registers_count;
    address ranges;
    usize range_count;
    address nonzero;
    usize nonzero_count;
    address domains;
    usize domain_count;
    address conditions;
    address constants;
    address scalar_fields;
    usize scalar_stride;
};
struct ValueProofCapture {
    ValueProofSource source;
    address output_origins;
    address output_conditions;
    address output_ranges;
    address output_nonzero;
    address output_domains;
    address indices;
    usize selected_count;
    usize selected_width;
    u32 source_addresses;
    u32 output_addresses;
};
struct ValueProofCaptureHost {
    cfn<void,address,CapturePreparation,usize> prepare;
    cfn<void,address,usize,CaptureStorage> storage;
};
extern "C" address capture_value_condition(ValueProofSource source,usize component) on cpu;
extern "C" void capture_value_proof(address context, ValueProofCapture input,
    ValueCaptureKind kind, ValueProofCaptureHost host) on cpu
    requires nonzero(host.prepare) requires nonzero(host.storage);

struct ValueCastInput { ValueProofSource source; address origins; address conditions; address range_column; address nonzero; address domains; };
extern "C" void cast_value_proof(address addresses,ValueCastInput input,u32 target,
    cfn<void,address,usize> clear_address) on cpu requires nonzero(clear_address);
extern "C" void bitcast_value_proof(ValueProofSource source,u32 target,address output) on cpu;
