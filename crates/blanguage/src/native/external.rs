//! Windows x64普通B与C ABI：实际机器参数先进入调用槽，再交给参数寄存器。
use crate::ir::dataflow::Span;
use super::*;
use crate::builtin_types::ScalarEncoding;
use std::ffi::c_void;
#[repr(C)]
pub(super) struct CallValueLoan {
    components: Span,
    values: Span,
    emitter: *const c_void,
}

impl CallValueLoan {
    pub(super) fn new(fields: &[(Scalar, u32)], values: &[Reg], emitter: &Emitter<'_>) -> Self {
        Self {
            components: Span::slice(fields),
            values: Span::slice(values),
            emitter: std::ptr::from_ref(emitter).cast(),
        }
    }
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

pub(super) unsafe extern "C" fn abi_component(context: *const c_void, index: u64) -> AbiValueComponent {
    let loan = unsafe { &*context.cast::<CallValueLoan>() };
    let emitter = loan.emitter.cast::<Emitter<'_>>();
    // The B encoder lends its code buffer while this callback only reads allocation and types.
    let allocation = unsafe { &(*emitter).allocation };
    let registers = unsafe { (*emitter).registers };
    let reg = unsafe { loan.values.as_slice::<Reg>() }[index as usize];
    let (scalar, offset) = unsafe { loan.components.as_slice::<(Scalar, u32)>() }[index as usize];
    AbiValueComponent {
        location: allocation.location(PrivateSlot::Register(reg)).into(),
        scalar: registers[reg].into(),
        field_scalar: scalar.into(),
        offset,
    }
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
}
