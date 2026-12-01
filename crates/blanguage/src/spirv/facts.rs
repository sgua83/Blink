//! Borrow the original GPU image and its selected shader entries for the B query.
use super::{DecodeError, ProgramImage, ShaderCode, StageCode, TerminalScan,
    decode::{Host, Output, ReadOutcome, Text, Words}};
use crate::ir::ExecutionPlan;
use std::{ffi::c_void, ptr};

#[repr(C)]
struct ImageOutput {
    host: Host,
    early: *mut c_void,
    view: unsafe extern "C" fn(*const c_void) -> Text,
    clear: unsafe extern "C" fn(*mut c_void),
}

impl ImageOutput {
    fn new(out: &mut Output, early: &mut String) -> Self {
        Self { host: out.host(), early: ptr::from_mut(early).cast(), view, clear }
    }
}

unsafe extern "C" fn view(buffer: *const c_void) -> Text {
    Text::new(unsafe { &*buffer.cast::<String>() })
}

unsafe extern "C" fn clear(buffer: *mut c_void) {
    unsafe { &mut *buffer.cast::<String>() }.clear();
}

#[repr(C)]
struct ShaderView {
    words: Words,
    ranks: u64,
}

impl From<&ShaderCode> for ShaderView {
    fn from(shader: &ShaderCode) -> Self {
        Self { words: Words::new(&shader.words), ranks: u64::from(shader.ranks) }
    }
}

impl ShaderView {
    const ABSENT: Self = Self { words: Words::ABSENT, ranks: 0 };
}

#[repr(C)]
struct StageView {
    main: Words,
    tail: Words,
    scan_add: Words,
    finish_words: Words,
    finish_name: Text,
    dispatch: Words,
    selector: Words,
}

#[repr(C)]
struct TerminalView {
    shader: ShaderView,
    kind: u32,
}

impl From<Option<TerminalScan<'_>>> for TerminalView {
    fn from(terminal: Option<TerminalScan<'_>>) -> Self {
        match terminal {
            None => Self { shader: ShaderView::ABSENT, kind: 0 },
            Some(TerminalScan::Canonical) => Self { shader: ShaderView::ABSENT, kind: 1 },
            Some(TerminalScan::Alternate(shader)) => Self { shader: shader.into(), kind: 2 },
        }
    }
}

#[repr(C)]
struct AdditionalView {
    sort: *const c_void,
    sort_count: u64,
    single_group: ShaderView,
    root: TerminalView,
    tail: TerminalView,
}

#[repr(C)]
struct ImageSource {
    context: *const c_void,
    stage: unsafe extern "C" fn(*const c_void, u64) -> StageView,
    additional: unsafe extern "C" fn(*const c_void, u64) -> AdditionalView,
    sorted: unsafe extern "C" fn(*const c_void, u64) -> ShaderView,
}

struct Original<'a> {
    plan: &'a ExecutionPlan,
    stages: &'a [StageCode],
}

unsafe extern "C" fn stage(context: *const c_void, index: u64) -> StageView {
    let original = unsafe { &*context.cast::<Original<'_>>() };
    let stage = &original.stages[index as usize];
    let optional = |words: &Option<Vec<u32>>| words.as_deref().map_or(Words::ABSENT, Words::new);
    let (finish_words, finish_name) = stage.finish.as_ref().map_or(
        (Words::ABSENT, Text::ABSENT), |(name, words)| (Words::new(words), Text::new(name)));
    StageView {
        main: Words::new(&stage.main),
        tail: optional(&stage.tail),
        scan_add: optional(&stage.scan_add),
        finish_words,
        finish_name,
        dispatch: optional(&stage.dispatch),
        selector: optional(&stage.selector),
    }
}

unsafe extern "C" fn additional(context: *const c_void, index: u64) -> AdditionalView {
    let original = unsafe { &*context.cast::<Original<'_>>() };
    let index = index as usize;
    let shaders = original.stages[index].additional_shaders(original.plan, &original.plan.stages()[index]);
    let [root, tail] = shaders.terminal_scans;
    AdditionalView {
        sort: shaders.sort.as_ptr().cast(),
        sort_count: shaders.sort.len() as u64,
        single_group: shaders.segmented_single_group.map_or(ShaderView::ABSENT, ShaderView::from),
        root: root.into(),
        tail: tail.into(),
    }
}

unsafe extern "C" fn sorted(shaders: *const c_void, index: u64) -> ShaderView {
    unsafe { &*shaders.cast::<ShaderCode>().add(index as usize) }.into()
}

unsafe extern "C" {
    #[link_name = "bootstrap.spirv_observation::write_shader"]
    fn write_shader(shader: ShaderView, output: ImageOutput) -> ReadOutcome;
    #[link_name = "bootstrap.spirv_observation::write_image"]
    fn write_image(name: Text, count: u64, source: ImageSource, output: ImageOutput) -> ReadOutcome;
}

impl ShaderCode {
    /// Reads these original words and the optional subgroup rank requirement.
    pub fn code_json(&self) -> Result<String, DecodeError> {
        let mut output = Output::default();
        let mut early = String::new();
        let outcome = unsafe { write_shader(self.into(), ImageOutput::new(&mut output, &mut early)) };
        output.into_result(outcome)
    }
}

impl<P> ProgramImage<P> {
    /// Reads every original stage/module; offsets and IDs are local to each module.
    pub fn code_json(&self) -> Result<String, DecodeError> {
        let original = Original { plan: self.program(), stages: self.stages() };
        let source = ImageSource { context: ptr::from_ref(&original).cast(), stage, additional, sorted };
        let count = original.stages.len().min(original.plan.stages().len()) as u64;
        let mut output = Output::default();
        let mut early = String::new();
        let outcome = unsafe {
            write_image(Text::new(original.plan.name()), count, source, ImageOutput::new(&mut output, &mut early))
        };
        output.into_result(outcome)
    }
}
