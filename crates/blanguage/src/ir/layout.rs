//! JSON of the original value and program interface layouts. Blink controls the
//! traversal and writes the schema. The host lends values and owns the buffers.
use super::{ProgramInterface, Scalar, Ty};
use crate::json::ArtifactSink;
#[cfg(feature = "compiler")]
use crate::ast::TypeName;
#[cfg(feature = "compiler")]
use std::collections::BTreeSet;
use std::{ffi::c_void, fmt::Write, ptr, slice, str};

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct Text {
    pub(crate) bytes: *const u8,
    length: usize,
}

impl Text {
    pub(crate) unsafe fn as_bytes(&self) -> &[u8] {
        unsafe { slice::from_raw_parts(self.bytes, self.length) }
    }

    pub(crate) unsafe fn as_str(&self) -> &str {
        unsafe { str::from_utf8_unchecked(self.as_bytes()) }
    }
}

impl From<&str> for Text {
    fn from(value: &str) -> Self {
        Self { bytes: value.as_ptr(), length: value.len() }
    }
}

#[repr(C)]
struct LayoutNode {
    name: Text,
    flags: u32,
    size: u32,
    align: u32,
    arguments: usize,
    values: usize,
    components: usize,
}

#[repr(C)]
struct LayoutComponent {
    scalar: Text,
    offset: u32,
    size: u32,
    bit_width: u32,
}

#[repr(C)]
struct LayoutField {
    name: Text,
    offset: u32,
    value: *const c_void,
}

#[repr(C)]
struct LayoutVariant {
    name: Text,
    discriminant: u32,
    offset: u32,
    value: *const c_void,
}

#[repr(u32)]
#[allow(dead_code)] // Blink produces the continuation actions.
enum PartKind { Done, Value, Fields, Variants, Array, View, Dataset, End, Close, Release }

#[repr(C)]
struct Part {
    kind: PartKind,
    value: *const c_void,
    index: usize,
}

#[cfg(feature = "compiler")]
#[repr(u32)]
#[allow(dead_code)] // Blink produces the requests.
enum Need { Done, Resolve, Release }

#[cfg(feature = "compiler")]
#[repr(C)]
struct Request {
    need: Need,
    value: *const c_void,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct LayoutSink {
    text: unsafe extern "C" fn(*mut c_void, Text),
    string: unsafe extern "C" fn(*mut c_void, Text),
    number: unsafe extern "C" fn(*mut c_void, u64),
    push: unsafe extern "C" fn(*mut c_void, Part),
    pop: unsafe extern "C" fn(*mut c_void) -> Part,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct LayoutSource {
    node: unsafe extern "C" fn(*const c_void) -> LayoutNode,
    argument: unsafe extern "C" fn(*const c_void, usize) -> Text,
    value: unsafe extern "C" fn(*const c_void, usize) -> u32,
    component: unsafe extern "C" fn(*const c_void, usize) -> LayoutComponent,
    field: unsafe extern "C" fn(*const c_void, usize) -> LayoutField,
    variant: unsafe extern "C" fn(*const c_void, usize) -> LayoutVariant,
    array: unsafe extern "C" fn(*const c_void) -> *const c_void,
    view: unsafe extern "C" fn(*const c_void) -> *const c_void,
    dataset_name: unsafe extern "C" fn(*mut c_void, *const c_void),
    cleanup: unsafe extern "C" fn(*const c_void) -> Text,
}

#[repr(C)]
struct LayoutProgram {
    name: Text,
    target: u32,
    uniform_bytes: u32,
    buffers: usize,
    uniforms: usize,
}

#[repr(C)]
struct LayoutBuffer {
    name: Text,
    access: u32,
    stride: u32,
    count_present: u32,
    count: u32,
    element: *const c_void,
}

#[repr(C)]
struct LayoutUniform {
    name: Text,
    offset: u32,
    value: *const c_void,
}

#[repr(C)]
pub(crate) struct LayoutInterface {
    owner: unsafe extern "C" fn(*const c_void) -> LayoutProgram,
    buffer: unsafe extern "C" fn(*const c_void, usize) -> LayoutBuffer,
    uniform: unsafe extern "C" fn(*const c_void, usize) -> LayoutUniform,
}

unsafe extern "C" {
    #[link_name = "codec.layout::write_value"]
    fn write_value(out: *mut c_void, value: *const c_void, sink: LayoutSink, source: LayoutSource);
    #[cfg(feature = "compiler")]
    #[link_name = "codec.layout::next_reference"]
    fn next_reference(out: *mut c_void, sink: LayoutSink, source: LayoutSource) -> Request;
    #[cfg(feature = "compiler")]
    #[link_name = "codec.layout::resolved_element"]
    fn resolved_element(out: *mut c_void, value: *const c_void, repeated: u32,
        sink: LayoutSink, source: LayoutSource);
    #[link_name = "codec.layout::write_interface"]
    fn write_interface(out: *mut c_void, program: *const c_void, sink: LayoutSink,
        source: LayoutSource, interface: LayoutInterface);
}

const SINK: LayoutSink = LayoutSink {
    text: sink_text, string: sink_string, number: sink_number, push: push_part, pop: pop_part,
};
const SOURCE: LayoutSource = LayoutSource {
    node, argument, value, component, field, variant, array, view, dataset_name, cleanup,
};

#[derive(Default)]
struct Output {
    text: String,
    parts: Vec<Part>,
}

struct Emission<'a> {
    sink: ArtifactSink,
    parts: &'a mut Vec<Part>,
}

impl Output {
    fn emit<R>(&mut self, write: impl FnOnce(*mut c_void) -> R) -> R {
        let mut emission = Emission { sink: ArtifactSink::string(&mut self.text), parts: &mut self.parts };
        write(ptr::from_mut(&mut emission).cast())
    }
}

impl Ty {
    /// Describes this actual value layout. Referenced storage is separate from its descriptor.
    pub fn layout_json(&self) -> String {
        let mut out = Output::default();
        out.emit(|output| unsafe { write_value(output, ptr::from_ref(self).cast(), SINK, SOURCE) });
        out.text
    }
}

/// The source query lends its root and holds only the nominal elements still referenced by Blink.
#[cfg(feature = "compiler")]
pub(crate) struct ExpandedLayout<'a> {
    out: Output,
    active: BTreeSet<String>,
    resolved: Vec<Box<Ty>>,
    _root: &'a Ty,
}

#[cfg(feature = "compiler")]
impl<'a> ExpandedLayout<'a> {
    pub(crate) fn new(root: &'a Ty) -> Self {
        let mut out = Output::default();
        out.parts.push(Part { kind: PartKind::Value, value: ptr::from_ref(root).cast(), index: 0 });
        Self { out, active: BTreeSet::from([root.name.clone()]), resolved: Vec::new(), _root: root }
    }

    pub(crate) fn next(&mut self) -> Option<&TypeName> {
        loop {
            let request = self.out.emit(|output| unsafe { next_reference(output, SINK, SOURCE) });
            match request.need {
                Need::Done => return None,
                Need::Resolve => return unsafe { &*request.value.cast::<Ty>() }.dataset.as_deref(),
                Need::Release => {
                    self.active.remove(&unsafe { &*request.value.cast::<Ty>() }.name);
                    self.resolved.pop();
                }
            }
        }
    }

    pub(crate) fn expand(&mut self, value: Ty) {
        let repeated = !self.active.insert(value.name.clone());
        if repeated {
            self.out.emit(|output| unsafe { resolved_element(output, ptr::from_ref(&value).cast(), 1, SINK, SOURCE) });
        } else {
            let value = Box::new(value);
            let pointer = ptr::from_ref(value.as_ref()).cast();
            self.resolved.push(value);
            self.out.emit(|output| unsafe { resolved_element(output, pointer, 0, SINK, SOURCE) });
        }
    }

    pub(crate) fn finish(self) -> String {
        self.out.text
    }
}

/// JSON of the existing interface's data layouts, including interfaces loaded from an image.
pub fn interface_layout_json<P: ProgramInterface + ?Sized>(program: &P) -> String {
    let mut output = String::new();
    interface_layout_into(program, ArtifactSink::string(&mut output));
    output
}

#[doc(hidden)]
pub fn interface_layout_into<P: ProgramInterface + ?Sized>(program: &P, sink: ArtifactSink) {
    let mut parts = Vec::new();
    let mut output = Emission { sink, parts: &mut parts };
    unsafe { write_interface(ptr::from_mut(&mut output).cast(), ptr::from_ref(&program).cast(), SINK, SOURCE,
        LayoutInterface::for_program::<P>()) };
}

impl LayoutInterface {
    pub(crate) fn for_program<P: ProgramInterface + ?Sized>() -> Self {
        Self { owner: interface_header::<P>, buffer: interface_buffer::<P>, uniform: interface_uniform::<P> }
    }
}

unsafe extern "C" fn sink_text(out: *mut c_void, value: Text) {
    unsafe { &mut *out.cast::<Emission>() }.sink.append(unsafe { value.as_str() });
}

unsafe extern "C" fn sink_string(out: *mut c_void, value: Text) {
    unsafe { &*out.cast::<Emission>() }.sink.quoted(unsafe { value.as_str() });
}

unsafe extern "C" fn sink_number(out: *mut c_void, value: u64) {
    write!(unsafe { &mut *out.cast::<Emission>() }.sink, "{value}").unwrap();
}

unsafe extern "C" fn push_part(out: *mut c_void, part: Part) {
    unsafe { &mut *out.cast::<Emission>() }.parts.push(part);
}

unsafe extern "C" fn pop_part(out: *mut c_void) -> Part {
    unsafe { &mut *out.cast::<Emission>() }.parts.pop()
        .unwrap_or(Part { kind: PartKind::Done, value: ptr::null(), index: 0 })
}

unsafe extern "C" fn node(value: *const c_void) -> LayoutNode {
    layout_node(unsafe { &*value.cast::<Ty>() })
}

fn layout_node(ty: &Ty) -> LayoutNode {
    let flags = u32::from(ty.dataset.is_some())
        | (u32::from(ty.view.is_some()) << 1)
        | (u32::from(ty.array.is_some()) << 2)
        | (u32::from(ty.result) << 3)
        | (u32::from(ty.enumeration) << 4)
        | (u32::from(ty.cleanup.is_some()) << 5)
        | (u32::from(ty.function.is_some()) << 6)
        | (u32::from(ty.name == "void") << 7)
        | (u32::from(ty.has_variants()) << 8)
        | (u32::from(!ty.fields.is_empty()) << 9);
    LayoutNode {
        name: ty.name.as_str().into(), flags, size: ty.size, align: ty.align,
        arguments: ty.arguments.len(), values: ty.values.len(), components: ty.components.len(),
    }
}

unsafe extern "C" fn argument(value: *const c_void, index: usize) -> Text {
    unsafe { &*value.cast::<Ty>() }.arguments[index].name.as_str().into()
}

unsafe extern "C" fn value(value: *const c_void, index: usize) -> u32 {
    unsafe { &*value.cast::<Ty>() }.values[index]
}

unsafe extern "C" fn component(value: *const c_void, index: usize) -> LayoutComponent {
    let (scalar, offset) = unsafe { &*value.cast::<Ty>() }.components[index];
    LayoutComponent { scalar: scalar.name().into(), offset, size: scalar.size(), bit_width: scalar.bit_width() }
}

unsafe extern "C" fn field(value: *const c_void, index: usize) -> LayoutField {
    let ty = unsafe { &*value.cast::<Ty>() };
    match ty.fields.get(index) {
        Some((name, offset, field)) => LayoutField {
            name: name.as_str().into(), offset: *offset, value: ptr::from_ref(field.as_ref()).cast(),
        },
        None => LayoutField { name: "".into(), offset: 0, value: ptr::null() },
    }
}

unsafe extern "C" fn variant(value: *const c_void, index: usize) -> LayoutVariant {
    let ty = unsafe { &*value.cast::<Ty>() };
    match ty.variants.get(index) {
        Some(variant) => LayoutVariant {
            name: variant.name.as_str().into(), discriminant: variant.discriminant,
            offset: ty.variant_payload_offset(), value: ptr::from_ref(variant.ty.as_ref()).cast(),
        },
        None => LayoutVariant { name: "".into(), discriminant: 0, offset: 0, value: ptr::null() },
    }
}

unsafe extern "C" fn array(value: *const c_void) -> *const c_void {
    unsafe { &*value.cast::<Ty>() }.array.as_deref().map_or(ptr::null(), |element| ptr::from_ref(element).cast())
}

unsafe extern "C" fn view(value: *const c_void) -> *const c_void {
    unsafe { &*value.cast::<Ty>() }.view.as_deref().map_or(ptr::null(), |element| ptr::from_ref(element).cast())
}

unsafe extern "C" fn dataset_name(out: *mut c_void, value: *const c_void) {
    let reference = unsafe { &*value.cast::<Ty>() }.dataset.as_deref().unwrap();
    let name = crate::ast::type_name(reference);
    unsafe { &*out.cast::<Emission>() }.sink.quoted(&name);
}

unsafe extern "C" fn cleanup(value: *const c_void) -> Text {
    unsafe { &*value.cast::<Ty>() }.cleanup.as_deref().unwrap_or("").into()
}

unsafe extern "C" fn interface_header<P: ProgramInterface + ?Sized>(context: *const c_void) -> LayoutProgram {
    let program = unsafe { *context.cast::<&P>() };
    LayoutProgram {
        name: program.name().into(), target: program.target() as u32, uniform_bytes: program.uniform_bytes(),
        buffers: program.buffers().len(), uniforms: program.uniforms().len(),
    }
}

unsafe extern "C" fn interface_buffer<P: ProgramInterface + ?Sized>(context: *const c_void, index: usize) -> LayoutBuffer {
    let program = unsafe { *context.cast::<&P>() };
    let buffer = &program.buffers()[index];
    LayoutBuffer {
        name: buffer.name.as_str().into(), access: buffer.access as u32, stride: buffer.stride,
        count_present: u32::from(buffer.count.is_some()), count: buffer.count.unwrap_or(0),
        element: ptr::from_ref(&buffer.ty).cast(),
    }
}

unsafe extern "C" fn interface_uniform<P: ProgramInterface + ?Sized>(context: *const c_void, index: usize) -> LayoutUniform {
    let program = unsafe { *context.cast::<&P>() };
    let uniform = &program.uniforms()[index];
    LayoutUniform { name: uniform.name.as_str().into(), offset: uniform.offset, value: ptr::from_ref(&uniform.ty).cast() }
}

#[repr(u32)]
#[allow(dead_code, reason = "The shared B layout supplies the ABI tags.")]
enum SlotChildKind { Argument, Field, Variant, Element }

#[repr(C)]
struct SlotChild { value: *mut c_void, offset: u32 }

#[repr(C)]
struct SlotType {
    arguments: usize,
    fields: usize,
    variants: usize,
    components: usize,
    array: u32,
    count: u32,
    size: u32,
    alignment: u32,
}

#[repr(C)]
struct SlotHost {
    shape: unsafe extern "C" fn(*const c_void) -> SlotType,
    child: unsafe extern "C" fn(*mut c_void, SlotChildKind, usize) -> SlotChild,
    prepare: unsafe extern "C" fn(*mut c_void, usize, usize),
    copy: unsafe extern "C" fn(*mut c_void, *const c_void, u32),
    payload_word: unsafe extern "C" fn(*mut c_void, u32),
}

unsafe extern "C" {
    #[link_name = "codec.layout::fill_value_slots"]
    fn b_fill_value_slots(value: *mut c_void, complete: u32, host: SlotHost);
}

pub(super) fn fill_value_slots(value: &mut Ty, complete: bool) {
    let host = SlotHost {
        shape: slot_type,
        child: slot_child,
        prepare: prepare_slots,
        copy: copy_slots,
        payload_word: append_payload_word,
    };
    unsafe { b_fill_value_slots(ptr::from_mut(value).cast(), u32::from(complete), host) };
}

unsafe extern "C" fn slot_type(value: *const c_void) -> SlotType {
    let ty = unsafe { &*value.cast::<Ty>() };
    let array = ty.array.is_some();
    SlotType {
        arguments: ty.arguments.len(),
        fields: ty.fields.len(),
        variants: ty.variants.len(),
        components: ty.components.len(),
        array: u32::from(array),
        count: if array { ty.values[0] } else { 0 },
        size: ty.size,
        alignment: ty.align,
    }
}

unsafe extern "C" fn slot_child(value: *mut c_void, kind: SlotChildKind, index: usize) -> SlotChild {
    let ty = unsafe { &mut *value.cast::<Ty>() };
    match kind {
        SlotChildKind::Argument => SlotChild { value: ptr::from_mut(&mut ty.arguments[index]).cast(), offset: 0 },
        SlotChildKind::Field => {
            let (_, offset, field) = &mut ty.fields[index];
            SlotChild { value: ptr::from_mut(field.as_mut()).cast(), offset: *offset }
        }
        SlotChildKind::Variant => SlotChild { value: ptr::from_mut(ty.variants[index].ty.as_mut()).cast(), offset: 0 },
        SlotChildKind::Element => SlotChild { value: ptr::from_mut(ty.array.as_deref_mut().unwrap()).cast(), offset: 0 },
    }
}

unsafe extern "C" fn prepare_slots(value: *mut c_void, keep: usize, additional: usize) {
    let slots = unsafe { &mut (*value.cast::<Ty>()).components };
    slots.truncate(keep);
    slots.reserve(additional);
}

unsafe extern "C" fn copy_slots(value: *mut c_void, child: *const c_void, base: u32) {
    let slots = unsafe { &mut (*value.cast::<Ty>()).components };
    let child_slots = unsafe { &(*child.cast::<Ty>()).components };
    slots.extend(child_slots.iter().map(|&(scalar, offset)| (scalar, base + offset)));
}

unsafe extern "C" fn append_payload_word(value: *mut c_void, offset: u32) {
    unsafe { &mut (*value.cast::<Ty>()).components }.push((super::Scalar::U32, offset));
}

#[repr(C)]
struct LayoutMatchNode {
    layout: LayoutNode,
    fields: usize,
    variants: usize,
}

#[repr(C)]
struct LayoutMatchSource {
    shape: unsafe extern "C" fn(*const c_void) -> LayoutMatchNode,
    argument: unsafe extern "C" fn(*const c_void, usize) -> *const c_void,
    value: unsafe extern "C" fn(*const c_void, usize) -> u32,
    field: unsafe extern "C" fn(*const c_void, usize) -> LayoutField,
    variant: unsafe extern "C" fn(*const c_void, usize) -> LayoutVariant,
    array_element: unsafe extern "C" fn(*const c_void) -> *const c_void,
    view_element: unsafe extern "C" fn(*const c_void) -> *const c_void,
    contracts_match: unsafe extern "C" fn(*const c_void, *const c_void) -> u32,
    slots_match: unsafe extern "C" fn(*const c_void, *const c_void, u32) -> u32,
}

unsafe extern "C" {
    #[link_name = "codec.layout::same_layout"]
    fn b_same_layout(left: *const c_void, right: *const c_void, source: LayoutMatchSource) -> u32;
}

pub(super) fn same_layout(left: &Ty, right: &Ty) -> bool {
    let source = LayoutMatchSource {
        shape: match_node,
        argument: argument_type,
        value,
        field,
        variant,
        array_element: array,
        view_element: view,
        contracts_match,
        slots_match,
    };
    unsafe { b_same_layout(ptr::from_ref(left).cast(), ptr::from_ref(right).cast(), source) != 0 }
}

unsafe extern "C" fn match_node(value: *const c_void) -> LayoutMatchNode {
    let ty = unsafe { &*value.cast::<Ty>() };
    LayoutMatchNode {
        layout: layout_node(ty),
        fields: ty.fields.len(),
        variants: ty.variants.len(),
    }
}

#[cfg(feature = "compiler")]
#[repr(C)]
struct DllComponent {
    scalar: crate::ir::layout::ScalarCode,
    offset: u32,
    size: u32,
}

#[cfg(feature = "compiler")]
#[repr(C)]
struct DllText {
    output: *mut c_void,
    append: unsafe extern "C" fn(*mut c_void, Text),
}

#[cfg(feature = "compiler")]
#[repr(C)]
pub(crate) struct DllLayoutHost {
    c: DllText,
    rust: DllText,
    shape: unsafe extern "C" fn(*const c_void) -> LayoutMatchNode,
    field: unsafe extern "C" fn(*const c_void, usize) -> LayoutField,
    array_element: unsafe extern "C" fn(*const c_void) -> *const c_void,
    value: unsafe extern "C" fn(*const c_void, usize) -> u32,
    component: unsafe extern "C" fn(*const c_void, usize) -> DllComponent,
}

#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.type_layout::dll_identifier"]
    fn b_dll_identifier(name: Text) -> bool;
}

#[cfg(feature = "compiler")]
unsafe extern "C" fn dll_append(output: *mut c_void, text: Text) {
    unsafe { &mut *output.cast::<String>() }.push_str(unsafe { text.as_str() });
}

#[cfg(feature = "compiler")]
unsafe extern "C" fn dll_component(ty: *const c_void, index: usize) -> DllComponent {
    let (scalar, offset) = unsafe { &*ty.cast::<Ty>() }.components[index];
    DllComponent { scalar: scalar.into(), offset, size: scalar.size() }
}

#[cfg(feature = "compiler")]
pub(crate) fn invalid_dll_identifier(value: &str) -> Box<dyn std::error::Error> {
    format!("DLL 接口标识符需要 ASCII 字母、数字和下划线：{value}").into()
}

#[cfg(feature = "compiler")]
pub(crate) fn dll_identifier(value: &str) -> Result<&str, Box<dyn std::error::Error>> {
    if unsafe { b_dll_identifier(value.into()) } {
        Ok(value)
    } else {
        Err(invalid_dll_identifier(value))
    }
}

#[cfg(feature = "compiler")]
impl DllLayoutHost {
    pub(crate) fn new(c: &mut String, rust: &mut String) -> Self {
        Self {
            c: DllText { output: ptr::from_mut(c).cast(), append: dll_append },
            rust: DllText { output: ptr::from_mut(rust).cast(), append: dll_append },
            shape: match_node,
            field,
            array_element: array,
            value,
            component: dll_component,
        }
    }
}

unsafe extern "C" fn argument_type(value: *const c_void, index: usize) -> *const c_void {
    let ty = unsafe { &*value.cast::<Ty>() };
    ptr::from_ref(&ty.arguments[index]).cast()
}

unsafe extern "C" fn contracts_match(left: *const c_void, right: *const c_void) -> u32 {
    let a = unsafe { &*left.cast::<Ty>() };
    let b = unsafe { &*right.cast::<Ty>() };
    u32::from(a.dataset == b.dataset && a.cleanup == b.cleanup && a.function == b.function)
}

unsafe extern "C" fn slots_match(left: *const c_void, right: *const c_void, tag_only: u32) -> u32 {
    let a = unsafe { &(*left.cast::<Ty>()).components };
    let b = unsafe { &(*right.cast::<Ty>()).components };
    u32::from(if tag_only != 0 { a.first() == b.first() } else { a == b })
}

// These discriminants are produced by the B implementation of the static C ABI.
#[allow(dead_code)]
#[repr(u32)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Kind {
    Missing = 0,
    Numeric = 1,
    Address = 2,
    Handle = 3,
    RayHit = 4,
    Array = 5,
    Result = 6,
    Owned = 7,
    Task = 8,
    TaskStartError = 9,
    Void = 10,
    Never = 11,
    CFunction = 12,
}

#[repr(u32)]
#[derive(Clone, Copy)]
pub(crate) enum ScalarCode { F32 = 0, U32 = 1, I32 = 2, Bool = 3, U64 = 4, I64 = 5, F64 = 6, U8 = 7, I8 = 8, U16 = 9, I16 = 10 }


impl From<Scalar> for ScalarCode {
    fn from(scalar: Scalar) -> Self {
        match scalar {
            Scalar::F32 => Self::F32, Scalar::U32 => Self::U32, Scalar::I32 => Self::I32,
            Scalar::Bool => Self::Bool, Scalar::U64 => Self::U64, Scalar::I64 => Self::I64,
            Scalar::F64 => Self::F64, Scalar::U8 => Self::U8, Scalar::I8 => Self::I8,
            Scalar::U16 => Self::U16, Scalar::I16 => Self::I16,
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct Builtin {
    pub kind: Kind,
    scalar: ScalarCode,
    pub rows: u32,
    pub columns: u32,
}
#[repr(u32)]
#[derive(Clone, Copy, PartialEq, Eq)]
#[allow(dead_code)] // Returned by the B value layout classifier.
pub(crate) enum BuiltinLayout { None, Scalar, Vector, Matrix, Address, Handle, RayHit }

unsafe extern "C" {
    #[link_name = "codec.builtin_type::recognize"]
    fn recognize(name: *const u8, length: u64) -> Builtin;
    #[link_name = "codec.builtin_type::value_layout"]
    fn value_layout(builtin: Builtin) -> BuiltinLayout;
}
impl Builtin {
    pub fn recognize(name: &str) -> Self { unsafe { recognize(name.as_ptr(), name.len() as u64) } }
    pub(crate) fn layout(self) -> BuiltinLayout { unsafe { value_layout(self) } }
    #[cfg(feature = "compiler")]
    pub fn is_present(self) -> bool {
        self.layout() != BuiltinLayout::None
    }
    #[cfg(feature = "compiler")]
    pub fn is_scalar(self) -> bool {
        matches!(self.layout(), BuiltinLayout::Scalar | BuiltinLayout::Address)
    }
    pub fn scalar(self) -> Scalar {
        match self.scalar {
            ScalarCode::F32 => Scalar::F32,
            ScalarCode::U32 => Scalar::U32,
            ScalarCode::I32 => Scalar::I32,
            ScalarCode::Bool => Scalar::Bool,
            ScalarCode::U64 => Scalar::U64,
            ScalarCode::I64 => Scalar::I64,
            ScalarCode::F64 => Scalar::F64,
            ScalarCode::U8 => Scalar::U8,
            ScalarCode::I8 => Scalar::I8,
            ScalarCode::U16 => Scalar::U16,
            ScalarCode::I16 => Scalar::I16,
        }
    }
    #[cfg(feature = "compiler")]
    pub fn canonical(self, name: &str) -> Option<&str> {
        match self.layout() {
            BuiltinLayout::None => None,
            BuiltinLayout::Scalar => Some(self.scalar().name()),
            _ => Some(name),
        }
    }
}

#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct AddressLayout {
    pub size: u32,
    pub align: u32,
    pub parts: std::sync::Arc<[(Scalar, u32)]>,
}
impl AddressLayout {
    pub fn of(ty: &Ty) -> Self { Self { size: ty.size, align: ty.align, parts: ty.components.clone().into() } }
}

crate::codec::contracts::projected_record!(AddressLayout,
    "bootstrap.contract_codec::contract_write_address_layout", "bootstrap.contract_codec::contract_read_address_layout", {
        size: u32,
        align: u32,
        parts: std::sync::Arc<[(Scalar, u32)]>,
    });
