module codec.asset_format;
import codec.asset_file;
import codec.type_layout;
import codec.value_wire;
import blink.windows.owned_words;

struct BldataLayout { u32 valid; u32 size; u32 alignment; };

struct BldataRead {
    address error;
    AssetFailure failure;
    WordAllocation allocation;
    u32 count;
    u32 stride;
};

extern "C" BldataRead read_bldata(address path,usize units,BldataLayout layout,u32 little_endian) on cpu;
extern "C" AssetFailure write_bldata(address path, usize units, u32 count, u32 stride, u32 steps,
    address words, u32 little_endian) on cpu;

struct BltexReservation { address data; address error; };
struct BltexInput {
    address context;
    cfn<u64,address,u32> select_format;
    cfn<void,address> begin;
    cfn<BltexReservation,address,u64> reserve;
    cfn<void,address,MipExtent> commit;
};
struct BltexMipInput { MipExtent extent; Bytes pixels; };
struct BltexSource {
    address context;
    cfn<BltexMipInput,address,u32> mip;
};

struct BltexRead { address native; address host; AssetFailure failure; };

extern "C" BltexRead read_bltex(address path, usize units, u32 dimensions, BltexInput input) on cpu
    requires nonzero(input.select_format) requires nonzero(input.begin)
    requires nonzero(input.reserve) requires nonzero(input.commit);
extern "C" AssetFailure write_bltex(address path, usize units, u32 dimensions, u32 format, u32 count,
    BltexSource source) on cpu requires nonzero(source.mip);
