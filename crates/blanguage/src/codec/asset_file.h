module codec.asset_file;
import codec.asset_io;

enum AssetFailureKind : u32 { None=0; System=1; UnexpectedEnd=2; InvalidName=3; WriteZero=4; };
struct AssetFailure { AssetFailureKind kind; u32 code; };
struct AssetFile { handle file; address buffer; usize pending; AssetFailure failure; };

// Synchronous input and output share the original file owner through close.
extern "C" AssetFile open_asset_file(address path, usize units, u32 writing) on cpu;
extern "C" void close_asset_file(address owner) on cpu;

// The original codec borrows the file as the first field of its typed receiver.
extern "C" u32 asset_read_exact(address owner, address output, u64 bytes) on cpu;
extern "C" BldataLength asset_length(address owner) on cpu;
extern "C" FileTail asset_tail(address owner) on cpu;
extern "C" u32 asset_write_all(address owner, address input, u64 bytes) on cpu;
extern "C" u32 asset_flush(address owner) on cpu;
