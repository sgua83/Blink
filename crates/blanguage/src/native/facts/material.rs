//! Source-free encoding belongs to the original CPU facts, shared by BLCR and COFF.
mod source;
mod abi;
mod operations;
use crate::{codec::{Encode, Writer, record}, native::{CodeSources, TailReference}};
type Result<T> = crate::codec::Result<T>;

/// Decoded source facts contain identity and coordinates, never an invented Source or IR.
#[derive(Clone, Debug)]
pub struct SavedSources {
    function_abi: Option<abi::FunctionAbi>,
    operation_ranges: Option<Vec<operations::OperationRange>>,
}
record!(SavedSources { function_abi, operation_ranges });
record!(TailReference { target, rel32_fields });
impl Encode for CodeSources {
    fn encode(&self, writer: &mut Writer) {
        match self {
            Self::Emitted { function_abi, operation_ranges } => {
                function_abi.encode(writer); operation_ranges.encode(writer);
            }
            Self::Restored(saved) => saved.encode(writer),
            Self::Unavailable => { false.encode(writer); false.encode(writer); }
        }
    }
}
impl SavedSources {
    pub(crate) fn function_abi_json(&self, selected: Option<&std::ops::Range<usize>>) -> String {
        self.function_abi.as_ref().map_or_else(|| "null".into(), |abi| abi.json(selected))
    }
    pub(crate) fn operation_ranges_json(&self, selected: Option<&std::ops::Range<usize>>) -> String {
        self.operation_ranges.as_deref().map_or_else(|| "null".into(), |ranges| operations::ranges_json(ranges, selected))
    }
    pub(crate) fn validate(&self, main_end: usize) -> Result<()> {
        if let Some(abi) = &self.function_abi { abi.validate(main_end)?; }
        if let Some(operations) = &self.operation_ranges {
            if operations.iter().any(|range| range.start > range.end || range.end > main_end) {
                return Err("CPU operation range is outside its original main function".into());
            }
        }
        Ok(())
    }
}
#[repr(C)]
struct ReferenceSlice { data: *const u8, length: usize }

#[repr(C)]
struct NativeReference { target: usize, fields: ReferenceSlice }

#[repr(u32)]
#[allow(dead_code)]
enum ReferenceStatus { Ready, Target, Field, Displacement }

unsafe extern "C" {
    #[link_name = "bootstrap.artifact_encoding::cpu_observation_reference"]
    fn reference(code: ReferenceSlice, reference: NativeReference) -> ReferenceStatus;
}

/// Checks the saved fields against their original, already patched bytes.
pub(crate) fn references(code: &[u8], references: &[TailReference]) -> Result<()> {
    for tail in references {
        let code = ReferenceSlice { data: code.as_ptr(), length: code.len() };
        let fields = ReferenceSlice { data: tail.rel32_fields.as_ptr().cast(), length: tail.rel32_fields.len() };
        match unsafe { reference(code, NativeReference { target: tail.target, fields }) } {
            ReferenceStatus::Ready => {}
            ReferenceStatus::Target => return Err("CPU tail reference target is outside its code image".into()),
            ReferenceStatus::Field => return Err("CPU tail reference field is outside its code image".into()),
            ReferenceStatus::Displacement => return Err("CPU tail reference does not match its original rel32 field".into()),
        }
    }
    Ok(())
}
