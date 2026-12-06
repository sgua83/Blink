module bootstrap.value_proof_capture;
import bootstrap.proof_columns;
import codec.scalar_ranges;

enum ValueCaptureKind:u32 { Full=0; Selected=1; Append=2; Returned=3; Projected=4; };
enum CaptureStorage:u32 { None=0; Project=1; ConditionsOnly=2; };
struct ValueProofSource {
    address origins;
    address registers;
    usize registers_count;
    address ranges;
    address nonzero;
    address domains;
    address views;
    address addresses;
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
    address output_views;
    address output_addresses;
    address indices;
    usize selected_count;
    usize selected_width;
};
struct ValueProofCaptureHost {
    ProofOwnedRows views;
    ProofOwnedRows addresses;
};
extern "C" address capture_value_condition(ValueProofSource source,usize component) on cpu;
extern "C" void capture_value_proof(ValueProofCapture input,
    ValueCaptureKind kind, ValueProofCaptureHost host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.copy) requires nonzero(host.views.empty)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.copy)
    requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop);

struct ValueCastInput {
    ValueProofSource source;
    address origins;
    address conditions;
    address range_column;
    address nonzero;
    address domains;
    address views;
    address addresses;
};
extern "C" void cast_value_proof(ValueCastInput input,u32 target,ValueProofCaptureHost host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.copy)
    requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop);
extern "C" void bitcast_value_proof(ValueProofSource source,u32 target,address output) on cpu;

extern "C" address declared_range_path(ValueProofSource source,address scalar,RangeInput ranges) on cpu
    requires nonzero(ranges.get);
extern "C" address observed_range_path(ValueProofSource source,address scalar) on cpu;
