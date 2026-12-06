module codec.asset_format;
import codec.asset_file;
import codec.type_layout;
import codec.value_wire;

enum BldataStatus : u32 { Valid=0; Magic=1; Version=2; Binding=3; Stride=4; Short=5; Extra=6; Platform=7; };
struct BldataLayout { u32 valid; u32 size; u32 alignment; };

struct BldataInput {
    address context;
    BldataLayout layout;
    cfn<address,address,u32> allocate;
};

struct BldataRead { BldataStatus status; AssetFailure failure; };

// The format entry owns the file. The input lends the destination word storage.
extern "C" BldataRead read_bldata(address path, usize units, BldataInput host, u32 little_endian) on cpu
    requires nonzero(host.allocate);
extern "C" AssetFailure write_bldata(address path, usize units, u32 count, u32 stride, u32 steps,
    address words, u32 little_endian) on cpu;

enum BltexStatus:u32 {
    Valid=0; Input=1; Magic=2; Version=3; Dimension=4; Empty=5;
    EmptyExtent=6; Overflow=7; Extent=8; TooMany=9; Short=10; Extra=11;
};
struct BltexInput {
    address context;
    cfn<u64,address,u32> select_format;
    cfn<void,address> begin;
    cfn<address,address,u64> reserve;
    cfn<void,address,MipExtent> commit;
};
struct BltexMipInput { MipExtent extent; Bytes pixels; };
struct BltexSource {
    address context;
    cfn<BltexMipInput,address,u32> mip;
};

struct BltexRead { BltexStatus status; AssetFailure failure; };

extern "C" BltexRead read_bltex(address path, usize units, u32 dimensions, BltexInput input) on cpu
    requires nonzero(input.select_format) requires nonzero(input.begin)
    requires nonzero(input.reserve) requires nonzero(input.commit);
extern "C" AssetFailure write_bltex(address path, usize units, u32 dimensions, u32 format, u32 count,
    BltexSource source) on cpu requires nonzero(source.mip);
