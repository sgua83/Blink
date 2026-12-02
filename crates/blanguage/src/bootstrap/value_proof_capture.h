module bootstrap.value_proof_capture;

enum ValueCaptureKind:u32 { Full=0; Selected=1; Append=2; Returned=3; Projected=4; };
enum CaptureStorage:u32 { None=0; Project=1; ProjectAddress=2; ConditionsOnly=3; };
enum CapturePreparation:u32 { Preserve=0; AlignAddresses=1; Project=2; };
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
    address indices;
    usize selected_count;
    usize selected_width;
    u32 source_addresses;
    u32 output_addresses;
};
struct ValueProofCaptureHost {
    cfn<ValueCaptureOutput,address,CapturePreparation,usize,ValueCaptureLengths> prepare;
    cfn<void,address,usize,CaptureStorage> storage;
};
struct ValueCaptureOutput { address ranges; address nonzero; address domains; };
struct ValueCaptureLengths { usize ranges; usize nonzero; usize domains; };
extern "C" address capture_value_condition(ValueProofSource source,usize component) on cpu;
extern "C" ValueCaptureLengths capture_value_proof(address context, ValueProofCapture input,
    ValueCaptureKind kind, ValueProofCaptureHost host) on cpu
    requires nonzero(host.prepare) requires nonzero(host.storage);

struct ValueCastInput { ValueProofSource source; address origins; address conditions; address ranges; address nonzero; address domains; };
struct ValueCastHost {
    cfn<void,address,usize,address> bind_domain;
    cfn<void,address,usize> clear_address;
};
extern "C" usize cast_value_proof(address context,ValueCastInput input,u32 target,ValueCastHost host) on cpu
    requires nonzero(host.bind_domain) requires nonzero(host.clear_address);
extern "C" void bitcast_value_proof(ValueProofSource source,u32 target,address output) on cpu;
