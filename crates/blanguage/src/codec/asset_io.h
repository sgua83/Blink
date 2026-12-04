module codec.asset_io;

enum BldataLengthKind : u32 { Error=0; Unknown=1; Disk=2; };
struct BldataLength { u64 bytes; BldataLengthKind kind; };
enum FileTail : u32 { Error=0; End=1; Extra=2; };
