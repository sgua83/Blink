//! Windows x64普通B与C ABI：实际机器参数先进入调用槽，再交给参数寄存器。
use super::operands::{IndexedAddressHost, MoveLocation, ScalarLocations, value_local};
use crate::ir::dataflow::{Node, Span};
use super::*;
use crate::builtin_types::ScalarEncoding;
use std::ffi::c_void;
#[repr(C)]
pub(super) struct CallValueLoan {
    components: Span,
    values: Span,
    allocation: *const Allocation,
    registers: *const c_void,
}

impl CallValueLoan {
    pub(super) fn new(fields: &[(Scalar, u32)], values: &[Reg], allocation: &Allocation, registers: &&[Scalar]) -> Self {
        Self {
            components: Span::slice(fields),
            values: Span::slice(values),
            allocation: std::ptr::from_ref(allocation),
            registers: std::ptr::from_ref(registers).cast(),
        }
    }
}

#[repr(C)]
struct CallInput {
    source: Node,
    results: Span,
    allocation: *const Allocation,
    registers: *const c_void,
}

#[repr(C)]
struct CallHost {
    addresses: IndexedAddressHost,
    local: unsafe extern "C" fn(*const c_void, usize) -> MoveLocation,
    component: AbiComponent,
    reserve: unsafe extern "C" fn(*mut c_void, usize) -> NativeCodeBuffer,
    commit: unsafe extern "C" fn(*mut c_void, usize),
}

#[repr(u32)]
#[allow(dead_code)]
enum NativeReferenceKind { External, Defined, Indirect, Print, Math }

#[repr(C)]
pub(super) struct NativeReference {
    first: Span,
    second: Span,
    offset: usize,
    source: Reg,
    kind: NativeReferenceKind,
    invoke: u32,
}

#[repr(C)]
pub(super) struct AbiValueComponent {
    pub(super) location: MoveLocation,
    pub(super) scalar: ScalarEncoding,
    pub(super) field_scalar: ScalarEncoding,
    pub(super) offset: u32,
}

pub(super) type AbiComponent = unsafe extern "C" fn(*const c_void, u64) -> AbiValueComponent;

unsafe extern "C" {
    #[link_name = "bootstrap.call_layout::emit_call"]
    fn emit_call(context: *mut c_void, input: CallInput, host: CallHost) -> NativeReference;
}

pub(super) unsafe extern "C" fn abi_component(context: *const c_void, index: u64) -> AbiValueComponent {
    let loan = unsafe { &*context.cast::<CallValueLoan>() };
    let allocation = unsafe { &*loan.allocation };
    let reg = unsafe { loan.values.as_slice::<Reg>() }[index as usize];
    let (scalar, offset) = unsafe { loan.components.as_slice::<(Scalar, u32)>() }[index as usize];
    AbiValueComponent {
        location: allocation.location(PrivateSlot::Register(reg)).into(),
        scalar: unsafe { *loan.registers.cast::<&[Scalar]>() }[reg].into(),
        field_scalar: scalar.into(),
        offset,
    }
}

unsafe extern "C" fn reserve_call(context: *mut c_void, capacity: usize) -> NativeCodeBuffer {
    NativeCodeBuffer::reserve(unsafe { &mut *context.cast::<Vec<u8>>() }, capacity)
}

unsafe extern "C" fn commit_call(context: *mut c_void, end: usize) {
    unsafe { (*context.cast::<Vec<u8>>()).set_len(end) };
}

fn native_name(name: Span) -> String {
    // B passes spans borrowed from the original typed IR strings.
    unsafe { std::str::from_utf8_unchecked(name.as_slice::<u8>()) }.to_owned()
}

impl Emitter<'_> {
    pub(super) fn record_reference(&mut self, reference: NativeReference) {
        let target = match reference.kind {
            NativeReferenceKind::External => NativeSymbol::External(crate::ast::ExternalName {
                library: native_name(reference.first), symbol: native_name(reference.second),
            }),
            NativeReferenceKind::Defined => NativeSymbol::Function(native_name(reference.first)),
            NativeReferenceKind::Print => NativeSymbol::Print(self.registers[reference.source]),
            NativeReferenceKind::Math => NativeSymbol::External(crate::ast::ExternalName {
                library: "ucrtbase.dll".into(), symbol: native_name(reference.first),
            }),
            NativeReferenceKind::Indirect => {
                self.calls.push(None);
                return;
            }
        };
        self.record_symbol_target(reference.offset, target, reference.invoke != 0);
    }

    fn record_symbol_target(&mut self, offset: usize, target: NativeSymbol, invoke: bool) {
        self.relocations.push(Relocation { offset, target });
        if invoke {
            self.calls.push(Some(offset));
        }
    }
    pub(super) fn native_call(&mut self, call: &Call) {
        let locations = ScalarLocations {
            allocation: &self.allocation, registers: self.registers, tiles: self.tiles,
            frame: &self.frame, workgroup: self.workgroup,
        };
        let host = CallHost {
            addresses: locations.indexed_host(), local: value_local,
            component: abi_component, reserve: reserve_call, commit: commit_call,
        };
        let input = CallInput {
            source: Node::call(call),
            results: Span::slice(&call.values),
            allocation: &self.allocation,
            registers: std::ptr::from_ref(&self.registers).cast(),
        };
        let reference = unsafe { emit_call(std::ptr::from_mut(&mut self.code).cast(), input, host) };
        self.record_reference(reference);
    }
}
