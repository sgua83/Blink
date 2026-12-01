//! 4-bit LSD 基数排序。subgroup 合成逻辑序号，稳定性不依赖 LocalInvocationIndex 的硬件映射。
use super::*;
unsafe extern "C" {
    #[link_name = "bootstrap.spirv_envelope::encode_sort_gather"]
    fn encode_sort_gather(
        indices: PageAddress, layout: *const RecordCopy, active: u32, body: *mut u32,
    ) -> StageWords;
}

#[repr(C)]
struct SortKeyInput {
    target: PageInputs,
    source: PageInputs,
    scalar: ScalarCode,
    descending: u32,
    first: u32,
    active: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_envelope::sort_initialize"]
    fn initialize_sort_key(input: SortKeyInput, host: ScalarHost) -> u32;
}

impl Emitter<'_> {
    pub(super) fn sort_initialize(
        &mut self,
        s: &Sorting,
        key_index: usize,
        first: bool,
        active: u32,
    ) {
        let (word, scalar, order) = s.keys[key_index];
        let target = self.page_inputs(
            self.buffer_descriptors()[s.target], self.index(), Some(0), 0,
        );
        let source = self.page_inputs(
            self.buffer_descriptors()[s.source], self.index(), Some(word), 0,
        );
        let input = SortKeyInput {
            target, source, scalar: scalar.into(),
            descending: u32::from(order == SortOrder::Descending),
            first: u32::from(first), active,
        };
        let label = unsafe { initialize_sort_key(input, self.scalar_host()) };
        self.set_current_label(label);
    }

    pub(super) fn sort_gather(&mut self, s: &Sorting, active: u32) {
        let layout = self.record_copy_input(s.source, s.target);
        let indices = self.page_input(
            Scalar::U32, self.buffer_descriptors()[self.program.buffers.len()],
            self.index(), Some(4), 0,
        );
        // Branch, one paged u32 index load and the original record copy.
        let capacity = 13 + 109 + 6 + layout.as_ref().map_or(0, RecordCopy::word_capacity);
        self.emit_stage(capacity, |body| unsafe {
            encode_sort_gather(indices, layout.as_ref().map_or(std::ptr::null(), std::ptr::from_ref),
                active, body)
        });
    }


}
