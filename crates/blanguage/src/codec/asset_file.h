module codec.asset_file;

enum AssetFailureKind : u32 { None=0; System=1; UnexpectedEnd=2; InvalidName=3; WriteZero=4; };
struct AssetFailure { AssetFailureKind kind; u32 code; };
struct AssetFile { handle file; address buffer; usize pending; AssetFailure failure; };

// Synchronous input and output share the original file owner through close.
extern "C" AssetFile open_asset_file(address path, usize units, u32 writing) on cpu;
extern "C" AssetFailure close_asset_file(address owner) on cpu;

enum BldataLengthKind : u32 { Error=0; Unknown=1; Disk=2; };
struct BldataLength { u64 bytes; BldataLengthKind kind; };
enum FileTail : u32 { Error=0; End=1; Extra=2; };

extern "C" u32 asset_read_exact(address owner, address output, u64 bytes) on cpu;
extern "C" BldataLength asset_length(address owner) on cpu;
extern "C" FileTail asset_tail(address owner) on cpu;
extern "C" u32 asset_write_all(address owner, address input, u64 bytes) on cpu;
extern "C" u32 asset_flush(address owner) on cpu;
