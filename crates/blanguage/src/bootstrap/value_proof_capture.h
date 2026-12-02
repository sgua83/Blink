module bootstrap.value_proof_capture;

enum ValueCaptureKind:u32 { Full=0; Selected=1; Append=2; Returned=3; };
enum CaptureConditionSource:u32 { Missing=0; Stored=1; Derived=2; };
enum CaptureStorage:u32 { None=0; Project=1; ProjectAddress=2; ConditionsOnly=3; };
enum CapturePreparation:u32 { PreserveStorage=0; PreserveReturn=1; AlignAddresses=2; };
struct ValueProofCapture {
    address origins;
    address output_origins;
    address registers;
    usize registers_count;
    address indices;
    usize selected_count;
    usize selected_width;
    u32 source_addresses;
    u32 output_addresses;
};
struct ValueProofCaptureHost {
    cfn<u32,address,usize> scalar;
    cfn<void,address,CapturePreparation,usize> prepare;
    cfn<void,address,usize,CaptureConditionSource,CaptureStorage> row;
};
extern "C" CaptureConditionSource value_condition_source(u32 scalar) on cpu;
extern "C" void capture_value_proof(address context, ValueProofCapture input,
    ValueCaptureKind kind, ValueProofCaptureHost host) on cpu
    requires nonzero(host.scalar) requires nonzero(host.prepare) requires nonzero(host.row);
