module bootstrap.source_parse;
import bootstrap.ast_storage;

enum ParseMode:u32 { Module=0; Entry=1; Type=2; };

struct ParseProduct {
    address storage;
    u64 offset;
    Text name;
    Optional<Slice> arguments;
    Span span;
    u32 code;
    StorageError release_error;
};

// A successful call transfers the original syntax store. The caller retains
// its source bytes for as long as any published syntax view borrows them.
extern "C" ParseProduct parse_source(address source,u64 length,ParseMode mode,address context,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append);
