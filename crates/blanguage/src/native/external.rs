//! Windows x64普通B与C ABI：实际机器参数先进入调用槽，再交给参数寄存器。
use crate::ir::dataflow::Span;
use super::*;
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
