module bootstrap.value_proof_capture;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.scalar_fold;

extern "C" CaptureConditionSource value_condition_source(u32 scalar) on cpu {
    return scalar_encoding(scalar).kind == ScalarKind::Float
        ? CaptureConditionSource::Stored : CaptureConditionSource::Derived;
}

struct ValueCaptureState { address context; ValueProofCapture input; ValueProofCaptureHost host; };

void append_value_origin(ValueProofCapture input, usize component, bool registered) on cpu {
    OrderedTree row = OrderedTree(address(), 0u64, 0u64, 0u64);
    let output = unsafe_address(address_bits(address_of(row)));
    if (registered) {
        if (component < unsafe_position<OrderedTree>(input.origins).count) {
            let source = origin_row(input.origins, component);
            if (unsafe_position<OrderedTree>(source).count != 0u64) { origin_list_copy(source, output); }
        }
        if (unsafe_position<OrderedTree>(output).count == 0u64) {
            let at = unsafe_address(address_bits(input.registers) + component * size_of<usize>());
            let key = make_key_identity(NumericIdentity(IdentityKind::Register,
                unsafe_position<usize>(at), 0u64, 0u64));
            origin_list_insert(output, 0u64, unsafe_address(address_bits(address_of(key))));
        }
    }
    origin_rows_push(input.output_origins, output);
}

void capture_active_row(ValueCaptureState state, usize component, CaptureStorage storage) on cpu
    requires nonzero(state.host.scalar) requires nonzero(state.host.row) {
    if (storage != CaptureStorage::ConditionsOnly) { append_value_origin(state.input, component, true); }
    let condition = value_condition_source(state.host.scalar(state.context, component));
    state.host.row(state.context, component, condition, storage);
}

void capture_active_rows(ValueCaptureState state, CaptureStorage storage) on cpu
    requires nonzero(state.host.scalar) requires nonzero(state.host.row) {
    usize component = 0u64;
    while (component < state.input.registers_count) {
        capture_active_row(state, component, storage);
        component += 1u64;
    }
}

usize selected_component(ValueProofCapture input, usize row) on cpu {
    let at = unsafe_address(address_bits(input.indices) + row * size_of<usize>());
    return unsafe_position<usize>(at);
}

bool complete_selection(ValueProofCapture input) on cpu {
    if (input.selected_count != input.selected_width) { return false; }
    usize row = 0u64;
    while (row < input.selected_count) {
        if (selected_component(input, row) != row) { return false; }
        row += 1u64;
    }
    return true;
}

void capture_projected_rows(ValueCaptureState state) on cpu
    requires nonzero(state.host.scalar) requires nonzero(state.host.row) {
    let storage = state.input.source_addresses == 0 ? CaptureStorage::Project : CaptureStorage::ProjectAddress;
    usize row = 0u64;
    while (row < state.input.selected_count) {
        let component = selected_component(state.input, row);
        if (component < state.input.registers_count) {
            capture_active_row(state, component, storage);
        } else {
            append_value_origin(state.input, component, false);
            state.host.row(state.context, component, CaptureConditionSource::Missing, storage);
        }
        row += 1u64;
    }
}

extern "C" void capture_value_proof(address context, ValueProofCapture input,
    ValueCaptureKind kind, ValueProofCaptureHost host) on cpu
    requires nonzero(host.scalar) requires nonzero(host.prepare) requires nonzero(host.row) {
    ValueCaptureState state = ValueCaptureState(context, input, host);
    if (kind == ValueCaptureKind::Selected && !complete_selection(input)) {
        capture_projected_rows(state);
    } else if (kind == ValueCaptureKind::Returned) {
        host.prepare(context, CapturePreparation::PreserveReturn, 0u64);
        origin_rows_copy(input.origins, input.output_origins);
        capture_active_rows(state, CaptureStorage::ConditionsOnly);
    } else if (kind == ValueCaptureKind::Full || kind == ValueCaptureKind::Selected) {
        host.prepare(context, CapturePreparation::PreserveStorage, 0u64);
        capture_active_rows(state, CaptureStorage::None);
    } else {
        bool addresses = input.source_addresses != 0 || input.output_addresses != 0;
        if (addresses) {
            host.prepare(context, CapturePreparation::AlignAddresses,
                unsafe_position<OrderedTree>(input.output_origins).count);
        }
        capture_active_rows(state, addresses ? CaptureStorage::ProjectAddress : CaptureStorage::Project);
    }
}
