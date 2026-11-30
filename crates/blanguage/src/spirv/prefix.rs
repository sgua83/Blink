//! 有效前缀的 GPU 间接参数与多维工作组索引；实际数量始终驻留设备。
use super::*;
use crate::spirv::{DISPATCH_CONTINUATION_SPEC_ID, DISPATCH_RECORD_BYTES, SCAN_WIDTH, sort_histogram_count};

#[repr(C)]
struct DispatchArgumentInput {
    layout: DispatchLayout,
    prefix: PageInputs,
    push: DispatchPush,
    invocation: u32,
    operation: EntryOperation,
    selected: u32,
    fixed: u32,
    has_fixed: u32,
    scan_count: u32,
    scan_width: u32,
    count_word: u32,
    histogram_byte: u32,
}

#[repr(C)]
struct DispatchArgumentResult {
    label: u32,
    collective: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_envelope::emit_dispatch_arguments"]
    fn emit_dispatch_arguments(input: DispatchArgumentInput, host: ScalarHost) -> DispatchArgumentResult;
}

impl Emitter<'_> {
    fn dispatch_push(&self, zero: u32) -> DispatchPush {
        DispatchPush {
            uint_type: self.scalar_type(Scalar::U32),
            pointer_type: self.resource_ids().push_pointer,
            block: self.resource_ids().push,
            zero,
        }
    }

    pub(super) fn linear_index(&mut self, local: u32) -> (u32, u32, [u32; 2]) {
        let scalars = self.dispatch_scalars();
        let push = self.dispatch_push(scalars.zero);
        let ty = self.scalar_type(Scalar::U64);
        let next = self.next_id();
        let emitted = self.append_body(46, |body| {
            let emitted = unsafe { encode_linear_index(push, ty, scalars.bool_type, local, scalars.one, next, body) };
            (emitted.words, emitted)
        });
        self.set_next_id(emitted.next);
        self.index = emitted.index;
        (emitted.count, emitted.active, [0; 2])
    }
    pub(super) fn dispatch_scalars(&mut self) -> DispatchScalars {
        DispatchScalars {
            uint_type: self.scalar_type(Scalar::U32),
            bool_type: self.scalar_type(Scalar::Bool),
            zero: self.constant(Scalar::U32, 0),
            one: self.constant(Scalar::U32, 1),
        }
    }

    pub(super) fn prefix_arguments(&mut self, prefix: Option<&PrefixCount>, invocation: u32) -> bool {
        let domain = self.stage.domain;
        let operation = EntryOperation::from(&self.stage.operation);
        let capacity = self.program.buffers[domain].count;
        let (scan_count, histogram_byte) = match operation {
            EntryOperation::Sort => (capacity.map_or(0, sort_histogram_count), self.continuation_byte()),
            _ => (capacity.unwrap_or(0), 0),
        };
        let zero = self.constant(Scalar::U32, 0);
        let (descriptor, word) = prefix.map_or((0, None), |count| {
            (self.buffer_descriptors()[count.binding], Some(count.word))
        });
        let input = DispatchArgumentInput {
            layout: self.dispatch_layout(),
            prefix: self.page_inputs(descriptor, zero, word, 0),
            push: self.dispatch_push(zero),
            invocation, operation,
            selected: u32::from(self.stage.selection.is_some()),
            fixed: capacity.unwrap_or(0), has_fixed: u32::from(capacity.is_some()),
            scan_count, scan_width: SCAN_WIDTH, count_word: 2 + domain as u32, histogram_byte,
        };
        let emitted = unsafe { emit_dispatch_arguments(input, self.scalar_host()) };
        self.set_current_label(emitted.label);
        emitted.collective != 0
    }

    pub(super) fn continuation_byte(&mut self) -> u32 {
        let id = self.id();
        let legacy = (PREFIX_LEVELS * DISPATCH_RECORD_BYTES) as u32;
        unsafe {
            declare_dispatch_continuation(self.scalar_type(Scalar::U64), id, DISPATCH_CONTINUATION_SPEC_ID, legacy, self.streams);
        }
        id
    }

    pub(super) fn dispatch_layout(&self) -> DispatchLayout {
        DispatchLayout {
            table_pointer: self.resource_ids().table_pointer,
            page_pointer: self.physical_pointer(Scalar::U64),
            word_pointer: self.physical_pointer(Scalar::U32),
            descriptor: self.buffer_descriptors()[self.execution_buffers.indirect],
            width: self.workgroup_width,
            width_shift: SCAN_WIDTH.trailing_zeros(),
            record_bytes: DISPATCH_RECORD_BYTES as u32,
        }
    }

    pub(super) fn prefix_index(
        &mut self,
        global: u32,
        global_x: u32,
        num_groups: u32,
        vector_type: u32,
        collective: bool,
    ) -> (u32, u32, [u32; 2]) {
        let three = self.constant(Scalar::U32, 3);
        let zero = self.constant(Scalar::U32, 0);
        let y_limit = self.constant(Scalar::U32, 1);
        let push = self.dispatch_push(zero);
        let next = self.next_id();
        let index = self.append_body(15, |body| {
            let index = unsafe { dispatch_count_index(push, y_limit, three, next, body) };
            (index.words, index)
        });
        self.set_next_id(index.next);
        let word = index.value;
        let count_pointer = self.address_scalar(Scalar::U32, self.execution_buffers.indirect, word, 0);
        let input = PrefixIndexEmission {
            uint_type: self.scalar_type(Scalar::U32),
            wide_type: self.scalar_type(Scalar::U64),
            bool_type: self.scalar_type(Scalar::Bool),
            vector_type,
            global,
            global_x,
            num_groups,
            count_pointer,
            width: if collective { self.constant(Scalar::U32, self.workgroup_width) } else { 0 },
            wide_width: self.constant(Scalar::U64, self.workgroup_width),
            zero: self.constant(Scalar::U32, 0),
            one: self.constant(Scalar::U32, 1),
            collective: u32::from(collective),
            next: self.next_id(),
        };
        let capacity = if collective { 134 } else { 88 };
        let emitted = self.append_body(capacity, |body| {
            let emitted = unsafe { encode_prefix_index(input, body) };
            (emitted.words, emitted)
        });
        self.set_next_id(emitted.next);
        self.index = emitted.index;
        if collective {
            self.set_current_label(emitted.label);
        }
        (emitted.count, emitted.active, [emitted.groups_x, emitted.groups_y])
    }
}
