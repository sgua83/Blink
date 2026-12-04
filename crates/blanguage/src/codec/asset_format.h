module codec.asset_format;
import codec.asset_file;
import codec.type_layout;
import codec.value_wire;

enum BldataStatus : u32 { Valid=0; Magic=1; Version=2; Binding=3; Stride=4; Short=5; Extra=6; Platform=7; };
struct BldataLayout { u32 valid; u32 stride; };

struct BldataInput {
    address context;
    cfn<BldataLayout,address> layout;
    cfn<address,address,u32> allocate;
};

// The input lends its initialized word storage through the end of this call.
extern "C" BldataStatus read_bldata(address file, BldataInput host, u32 little_endian) on cpu
    requires nonzero(host.layout)
    requires nonzero(host.allocate);
extern "C" u32 write_bldata(address file, u32 count, u32 stride, u32 steps,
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

extern "C" BltexStatus read_bltex(address file, u32 dimensions, BltexInput input) on cpu
    requires nonzero(input.select_format) requires nonzero(input.begin)
    requires nonzero(input.reserve) requires nonzero(input.commit);
extern "C" u32 write_bltex(u32 dimensions, u32 format, u32 count, BltexSource source, address file) on cpu
    requires nonzero(source.mip);
