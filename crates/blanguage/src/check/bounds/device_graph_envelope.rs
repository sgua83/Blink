#[repr(C)]
pub(super) struct FactEnvelope {
    pub(super) universe: u64,
    pub(super) projection: u64,
    pub(super) copies_per_fact: u64,
    pub(super) equalities_per_join: u64,
    pub(super) known_bits: u64,
    pub(super) limits: u32,
}

#[repr(C)]
struct Input {
    facts: *const [u32; 7],
    codes: *const [u32; 8],
    roots: *const [u32; 1],
    alternatives: u64,
    count: u32,
    names: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.device_graph_layout::device_fact_envelope"]
    fn device_fact_envelope(
        input: Input,
        components: *mut [u32; 3],
        indices: *mut u32,
    ) -> FactEnvelope;
}

impl FactEnvelope {
    pub(super) fn new(
        facts: &[[u32; 7]],
        codes: &[[u32; 8]],
        roots: &[[u32; 1]],
        alternatives: u64,
    ) -> Self {
        let input = Input {
            facts: facts.as_ptr(),
            codes: codes.as_ptr(),
            roots: roots.as_ptr(),
            alternatives,
            count: facts.len() as u32,
            names: roots.len() as u32,
        };
        let mut components = Vec::with_capacity(roots.len());
        let mut indices = Vec::with_capacity(facts.len());
        // Pack has already checked table lengths and assigned every identity and code.
        // B initializes the component rows and sorts only indices it has inserted.
        unsafe { device_fact_envelope(input, components.as_mut_ptr(), indices.as_mut_ptr()) }
    }
}
