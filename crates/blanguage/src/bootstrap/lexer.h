module bootstrap.lexer;
struct TokenSpan { u64 start; u64 end; };
struct TokenSpans { address rows; u64 count; };
struct ScanResult { TokenSpans tokens; u64 start; u64 end; u32 error; };
// The result transfers its token storage on both success and error.
extern "C" ScanResult scan(address source, u64 length) on cpu;
extern "C" void release_tokens(address rows) on cpu;
