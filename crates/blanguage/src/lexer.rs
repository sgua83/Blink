use crate::ast::{Result, Source, Span};

#[repr(C)]
pub(crate) struct Tokens {
    pub(crate) rows: *mut Span,
    pub(crate) count: u64,
}

impl Drop for Tokens {
    fn drop(&mut self) {
        unsafe { release_tokens(self.rows) };
    }
}

// These discriminants are produced by bootstrap/lexer.b through its C ABI.
#[repr(u32)]
#[allow(dead_code)]
enum ScanError {
    None,
    BlockComment,
    SourceCharacter,
    QuotedString,
    RemovedProgram,
}
#[repr(C)]
struct ScanResult {
    tokens: Tokens,
    start: usize,
    end: usize,
    error: ScanError,
}
unsafe extern "C" {
    #[link_name = "bootstrap.lexer::scan"]
    fn scan(source: *const u8, length: usize) -> ScanResult;
    #[link_name = "bootstrap.lexer::release_tokens"]
    fn release_tokens(rows: *mut Span);
}

pub(crate) fn lex(source: &Source) -> Result<Tokens> {
    let result = unsafe { scan(source.text.as_ptr(), source.text.len()) };
    let span = Span { start: result.start, end: result.end };
    let (code, message) = match result.error {
        ScanError::None => return Ok(result.tokens),
        ScanError::BlockComment => ("B001", "块注释没有结束"),
        ScanError::SourceCharacter => ("B002", "不支持的源字符；标识符使用 ASCII，中文可写在文本字面量或注释中"),
        ScanError::QuotedString => ("B003", "字符串没有结束"),
        ScanError::RemovedProgram => ("B004", "`program` 已从源语言移除，不能用作声明关键字或标识符；请用返回类型定义函数（无返回值用 `void`），并用 `parallel` 表达并行域"),
    };
    source.fail(span, code, message)
}
