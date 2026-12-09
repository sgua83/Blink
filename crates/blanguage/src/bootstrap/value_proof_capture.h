module bootstrap.value_proof_capture;
import bootstrap.proof_columns;
import bootstrap.value_conditions;
import codec.scalar_ranges;

enum ValueCaptureKind:u32 { Full=0; Selected=1; Append=2; Returned=3; Projected=4; Cast=5; Bitcast=6; };
enum CaptureStorage:u32 { None=0; Project=1; ConditionsOnly=2; };
struct ValueProofSource {
    address proof;
    address registers;
    usize registers_count;
    address constants;
    address scalar_fields;
    usize scalar_stride;
};

struct ValueProofCapture {
    ValueProofSource source;
    address output;
    address indices;
    usize selected_count;
    usize selected_width;
};

extern "C" ProjectionCases capture_value_cases(ValueProofSource value,usize component) on cpu;
extern "C" address capture_value_condition(ValueProofSource value,usize component) on cpu;
extern "C" void capture_value_proof(ValueProofCapture input,
    ValueCaptureKind kind,u32 target,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.copy) requires nonzero(host.views.empty)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.copy)
    requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop);

extern "C" void splat_value_proof(address source,address output,usize width,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.copy)
    requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.copy);

extern "C" address declared_range_path(ValueProofSource value,address scalar,RangeInput ranges) on cpu
    requires nonzero(ranges.get);
extern "C" address observed_range_path(ValueProofSource value,address scalar) on cpu;
