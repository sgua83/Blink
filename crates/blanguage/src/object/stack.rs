//! Stack information follows the same sections and relocations as native code.
use super::{Archive, Definition, Section, Symbol, Target};
mod analysis;
pub(crate) use analysis::{report, report_combined};

pub(crate) struct Frame {
    pub name: String,
    pub coff: Option<(usize, u32)>,
    pub local: u32,
    pub calls: Vec<Call>,
}
pub(crate) enum Call {
    Reference { relocation: usize, tail: bool },
    Indirect,
    Unreported(String),
}

pub(crate) fn uses_runtime<Bytes>(archive: Option<&Archive>, library: bool, sections: &[Section<Bytes>]) -> bool {
    archive.and_then(|archive| archive.resources.as_ref()).is_some()
        || library
        || sections.iter().flat_map(|section| &section.relocations).any(|relocation| {
            matches!(&relocation.target, Target::Import(import) if import.dll == crate::resource::RUNTIME_LIBRARY)
        })
}

pub(crate) enum Definitions<'a> {
    Compiled(&'a [Symbol]),
    Linked(&'a [Definition]),
}

impl<'a> Definitions<'a> {
    fn len(&self) -> usize {
        match self {
            Self::Compiled(symbols) => symbols.len(),
            Self::Linked(definitions) => definitions.len(),
        }
    }

    fn at(&self, index: usize) -> &'a Definition {
        match self {
            Self::Compiled(symbols) => &symbols[index].definition,
            Self::Linked(definitions) => &definitions[index],
        }
    }
}

pub(crate) enum CallTarget<'a> {
    Section(usize, u32),
    Symbol(&'a str),
    Import { dll: &'a str, name: &'a str },
}

impl<'a> From<&'a Target> for CallTarget<'a> {
    fn from(target: &'a Target) -> Self {
        match target {
            Target::Section(section, start) => Self::Section(*section, *start),
            Target::Symbol(name) => Self::Symbol(name),
            Target::Import(import) => Self::Import { dll: &import.dll, name: &import.name },
        }
    }
}

pub(crate) struct Code<'a> {
    pub target: &'a dyn Fn(usize, usize) -> CallTarget<'a>,
    pub frames: &'a [Frame],
    pub definitions: Definitions<'a>,
}
