//! BLanguage .h/.b 前端、类型和访问检查、并行 IR 与原生代码生成。
#[cfg(feature = "compiler")]
pub mod application;
pub mod ast;
#[cfg(feature = "compiler")]
mod syntax;
#[cfg(feature = "compiler")]
pub mod build;
#[cfg(feature = "compiler")]
pub mod compiler;
#[cfg(feature = "compiler")]
pub use compiler::{Compiler, Processor};
#[cfg(feature = "compiler")]
mod check;
#[cfg(feature = "compiler")]
pub mod dll;
#[cfg(feature = "compiler")]
mod execution;
#[cfg(feature = "compiler")]
mod function_types;
#[cfg(feature = "compiler")]
mod generics;
pub mod ir;
mod json;
mod text;
#[cfg(feature = "compiler")]
mod lexer;
#[cfg(feature = "compiler")]
mod names;
#[cfg(feature = "compiler")]
pub mod linker;
#[cfg(feature = "compiler")]
pub mod module;
pub mod native;
#[cfg(feature = "compiler")]
pub mod object;
#[cfg(feature = "compiler")]
mod optimize;
#[cfg(feature = "compiler")]
mod parser;
#[cfg(feature = "compiler")]
pub(crate) use compiler::parallel;
pub mod resource;
pub mod spirv;
mod builtin_types;
#[cfg(feature = "compiler")]
mod type_sets;

#[cfg(feature = "compiler")]
use ast::*;

#[derive(Clone, Debug)]
pub struct ExecutableProgram(ir::Program);
impl std::ops::Deref for ExecutableProgram {
    type Target = ir::Program;
    fn deref(&self) -> &Self::Target {
        &self.0
    }
}
/// 接口条件已检查的程序；只能以执行结果持有的域关系绑定，不能作为裸数据入口。
#[derive(Clone, Debug)]
pub struct TemplateProgram(ir::Program);
impl std::ops::Deref for TemplateProgram {
    type Target = ir::Program;
    fn deref(&self) -> &Self::Target {
        &self.0
    }
}
#[cfg(feature = "compiler")]
mod file_bytes;
#[cfg(feature = "compiler")]
mod source_path;
#[cfg(all(feature = "compiler", windows))]
mod process_arguments;
#[cfg(all(feature = "compiler", windows))]
#[doc(hidden)]
pub use process_arguments::{ToolArgument, ToolArguments};

#[cfg(feature = "compiler")]
#[doc(hidden)]
pub use source_path::canonicalize as canonicalize_source_path;

#[cfg(feature = "compiler")]
mod frontend;
#[cfg(feature = "compiler")]
pub use frontend::{Compilation, compile, compile_with_modules, compile_entry, compile_entry_with_modules,
    compile_application, compile_application_with_modules, check};
#[cfg(feature = "compiler")]
pub(crate) use frontend::*;
mod codec;
