module codec.asset_format;
import codec.builtin_type;
import blink.windows.native_rows;
import blink.windows.native_error;

struct LittleEndianWord { u8 b0; u8 b1; u8 b2; u8 b3; };

// BLDATA v1 is a fixed little-endian header at the start of the file.
struct BldataWire {
    LittleEndianWord magic_low; LittleEndianWord magic_high; LittleEndianWord version;
    LittleEndianWord count; LittleEndianWord stride; LittleEndianWord steps;
};
struct BldataHeader { address error; u32 count; u32 stride; };

const u32 BLDATA_MAGIC_LOW = 0x41444c42;
const u32 BLDATA_MAGIC_HIGH = 0x00004154;
const u32 BLDATA_VERSION = 1;

u32 decode_le_word(LittleEndianWord word) on cpu {
    return u32(word.b0) | (u32(word.b1) << 8) | (u32(word.b2) << 16) | (u32(word.b3) << 24);
}

LittleEndianWord encode_le_word(u32 value) on cpu {
    return LittleEndianWord(u8(value), u8(value >> 8), u8(value >> 16), u8(value >> 24));
}

address asset_error<const N:u32>(array<u8,N> message) on cpu requires nonzero(N) {
    return new_native_error(address_of(message[0]),u64(N));
}


BldataHeader decode_bldata_header(read BldataWire bytes) on cpu {
    if (decode_le_word(bytes.magic_low) != BLDATA_MAGIC_LOW ||
        decode_le_word(bytes.magic_high) != BLDATA_MAGIC_HIGH) {
        return BldataHeader(asset_error("不是 BLDATA 数据"),0,0);
    }
    if (decode_le_word(bytes.version) != BLDATA_VERSION) {
        return BldataHeader(asset_error("不支持的 BLDATA 版本"),0,0);
    }
    return BldataHeader(address(),decode_le_word(bytes.count),decode_le_word(bytes.stride));
}

void encode_bldata_header(write BldataWire bytes, u32 count, u32 stride, u32 steps) on cpu {
    bytes = BldataWire(
        encode_le_word(BLDATA_MAGIC_LOW), encode_le_word(BLDATA_MAGIC_HIGH), encode_le_word(BLDATA_VERSION),
        encode_le_word(count), encode_le_word(stride), encode_le_word(steps));
}

void decode_bldata(address file,BldataLayout layout,u32 little_endian,inout BldataRead result) on cpu {
    LittleEndianWord zero=encode_le_word(0);
    BldataWire bytes=BldataWire(zero,zero,zero,zero,zero,zero);
    let head=size_of<BldataWire>();
    if(asset_read_exact(file,address_of(bytes),head)==0){return;}
    let header=decode_bldata_header(unsafe_position<BldataWire>(address_of(bytes)));
    if(header.error!=address()){result.error=header.error;return;}
    if(layout.valid==0){result.error=asset_error("数据绑定编号越界");return;}
    let alignment_mask=layout.alignment-1;
    let stride=(layout.size+alignment_mask)&~alignment_mask;
    if(stride!=header.stride){result.error=asset_error("BLDATA 步长与编译布局不一致");return;}
    let length=u64(header.stride)*u64(header.count);
    let storage=asset_length(file);
    if(storage.kind==BldataLengthKind::Error){return;}
    if(storage.kind==BldataLengthKind::Disk&&storage.bytes<head+length){
        result.failure=AssetFailure(AssetFailureKind::UnexpectedEnd,0);
        return;
    }
    result.allocation=allocate_words(length,false);
    if(result.allocation.status!=WordStatus::Ready){return;}
    let payload=result.allocation.storage.words;
    if(asset_read_exact(file,payload,length)==0){return;}
    if(little_endian==0){
        u64 at=0u64;
        while(at<length){
            let word=unsafe_address(address_bits(payload)+at);
            unsafe_position<u32>(word)=decode_le_word(unsafe_position<LittleEndianWord>(word));
            at+=4u64;
        }
    }
    let tail=asset_tail(file);
    if(tail==FileTail::Error){return;}
    if(tail==FileTail::Extra){result.error=asset_error("BLDATA 包含未声明的记录");return;}
    result.count=header.count;
    result.stride=stride;
}

extern "C" BldataRead read_bldata(address path,usize units,BldataLayout layout,u32 little_endian) on cpu {
    AssetFile file=open_asset_file(path,units,0);
    let empty=WordStorage(address(),0u64,0u64,0);
    BldataRead result=BldataRead(address(),file.failure,WordAllocation(empty,WordStatus::Ready),0,0);
    if(file.failure.kind!=AssetFailureKind::None){return result;}
    let owner=address_of(file);
    decode_bldata(owner,layout,little_endian,result);
    let file_failure=close_asset_file(owner);
    if(file_failure.kind!=AssetFailureKind::None){result.failure=file_failure;}
    if(result.error!=address()||result.failure.kind!=AssetFailureKind::None){
        free_bytes(result.allocation.storage.words);
        result.allocation.storage=empty;
    }
    return result;
}


void encode_bldata(address file, u32 count, u32 stride, u32 steps, address words, u32 little_endian) on cpu {
    BldataWire bytes;
    encode_bldata_header(bytes, count, stride, steps);
    if (asset_write_all(file, address_of(bytes), size_of<BldataWire>()) == 0) { return; }
    u64 length = u64(count) * u64(stride);
    if (little_endian != 0) {
        if (asset_write_all(file, words, length) == 0) { return; }
    } else {
        u64 at = 0u64;
        while (at < length) {
            address word = unsafe_address(address_bits(words) + at);
            LittleEndianWord encoded = encode_le_word(unsafe_position<u32>(word));
            if (asset_write_all(file, address_of(encoded), min(4u64, length - at)) == 0) { return; }
            at += 4u64;
        }
    }
    asset_flush(file);
}
extern "C" AssetFailure write_bldata(address path, usize units, u32 count, u32 stride, u32 steps,
    address words, u32 little_endian) on cpu {
    AssetFile file = open_asset_file(path, units, 1);
    if (file.failure.kind != AssetFailureKind::None) { return file.failure; }
    let owner = address_of(file);
    encode_bldata(owner, count, stride, steps, words, little_endian);
    return close_asset_file(owner);
}

const u32 BLTEX_MAGIC_LOW = 0x45544c42;
const u32 BLTEX_MAGIC_HIGH = 0x00000058;

struct BltexPiece { LittleEndianWord low; LittleEndianWord high; u32 read; };
struct BltexHeader { BltexRead result; u32 count; u64 stride; };
struct BltexExtentWire { LittleEndianWord width; LittleEndianWord height; LittleEndianWord depth; };
struct BltexWire {
    LittleEndianWord magic_low; LittleEndianWord magic_high; LittleEndianWord version;
    LittleEndianWord first; LittleEndianWord second; LittleEndianWord third;
};
struct BltexRemaining { u64 bytes; u32 disk; };

bool bltex_read_exact(address file, inout BltexRemaining remaining, address out, u64 length) on cpu {
    if (asset_read_exact(file, out, length) == 0) { return false; }
    if (remaining.disk != 0) {
        remaining.bytes = remaining.bytes >= length ? remaining.bytes - length : 0u64;
    }
    return true;
}

BltexPiece bltex_piece(address file, inout BltexRemaining remaining, u64 length) on cpu {
    LittleEndianWord zero = encode_le_word(0);
    BltexPiece value = BltexPiece(zero, zero, 0);
    if (bltex_read_exact(file, remaining, address_of(value), length)) {
        value = unsafe_position<BltexPiece>(address_of(value));
        value.read = 1;
    }
    return value;
}

BltexRead bltex_result(address native,address host) on cpu {
    return BltexRead(native,host,AssetFailure(AssetFailureKind::None,0));
}

bool bltex_failed(BltexRead result) on cpu {
    return result.native!=address()||result.host!=address()||result.failure.kind!=AssetFailureKind::None;
}

BltexRead bltex_file_error(AssetFailure failure) on cpu {
    if(failure.kind==AssetFailureKind::UnexpectedEnd){
        return bltex_result(asset_error("纹理文件不完整"),address());
    }
    return BltexRead(address(),address(),failure);
}

BltexRead bltex_input_error(address file) on cpu {
    return bltex_file_error(unsafe_position<AssetFile>(file).failure);
}

BltexHeader decode_bltex_header(address file,u32 dimensions,BltexInput input,inout BltexRemaining remaining) on cpu
    requires nonzero(input.select_format) {
    let magic=bltex_piece(file,remaining,8u64);
    if(magic.read==0){return BltexHeader(bltex_input_error(file),0,0u64);}
    if(decode_le_word(magic.low)!=BLTEX_MAGIC_LOW||decode_le_word(magic.high)!=BLTEX_MAGIC_HIGH){
        return BltexHeader(bltex_result(asset_error("不是BLTEX资产"),address()),0,0u64);
    }
    let version_word=bltex_piece(file,remaining,4u64);
    if(version_word.read==0){return BltexHeader(bltex_input_error(file),0,0u64);}
    let version=decode_le_word(version_word.low);
    if(dimensions==3){
        if(version!=3){return BltexHeader(bltex_result(asset_error("不支持的三维BLTEX版本"),address()),0,0u64);}
        let dimension_word=bltex_piece(file,remaining,4u64);
        if(dimension_word.read==0){return BltexHeader(bltex_input_error(file),0,0u64);}
        if(decode_le_word(dimension_word.low)!=3){
            return BltexHeader(bltex_result(asset_error("BLTEX体资产需要三维图像"),address()),0,0u64);
        }
    }else if(version!=1&&version!=2){
        return BltexHeader(bltex_result(asset_error("不支持的BLTEX版本"),address()),0,0u64);
    }
    u32 format=u32(TexelFormat::Rgba32Float);
    if(version!=1){
        let format_word=bltex_piece(file,remaining,4u64);
        if(format_word.read==0){return BltexHeader(bltex_input_error(file),0,0u64);}
        format=decode_le_word(format_word.low);
    }
    let stride=input.select_format(input.context,format);
    if(stride==0u64){return BltexHeader(bltex_result(asset_error("未知BLTEX texel格式"),address()),0,0u64);}
    let mip_word=bltex_piece(file,remaining,4u64);
    if(mip_word.read==0){return BltexHeader(bltex_input_error(file),0,0u64);}
    return BltexHeader(bltex_result(address(),address()),decode_le_word(mip_word.low),stride);
}

BltexRead read_bltex_mip(address file,u32 dimensions,u64 stride,BltexInput input,
    inout BltexRemaining remaining,inout TextureMipLayout layout) on cpu
    requires nonzero(input.begin) requires nonzero(input.reserve) requires nonzero(input.commit) {
    let zero=encode_le_word(0);
    BltexExtentWire bytes=BltexExtentWire(zero,zero,encode_le_word(1));
    if(!bltex_read_exact(file,remaining,address_of(bytes),u64(dimensions)*4u64)){return bltex_input_error(file);}
    let fields=unsafe_position<BltexExtentWire>(address_of(bytes));
    let extent=MipExtent(decode_le_word(fields.width),decode_le_word(fields.height),decode_le_word(fields.depth));
    let mip=texture_mip_accept(layout,extent,stride);
    if(mip.status!=TextureMipStatus::Valid){return bltex_result(texture_mip_failure(mip.status,dimensions),address());}
    if(remaining.disk!=0&&remaining.bytes<mip.bytes){
        return bltex_result(asset_error("纹理文件不完整"),address());
    }
    input.begin(input.context);
    u64 unread=mip.bytes;
    while(unread!=0u64){
        // Streams grow the typed texel store in whole texel blocks.
        let length=remaining.disk!=0?unread:min(unread,65536u64);
        let reserve=input.reserve(input.context,length);
        if(reserve.error!=address()){return bltex_result(address(),reserve.error);}
        if(!bltex_read_exact(file,remaining,reserve.data,length)){return bltex_input_error(file);}
        unread-=length;
    }
    input.commit(input.context,extent);
    return bltex_result(address(),address());
}

BltexRead decode_bltex(address file,u32 dimensions,BltexInput input) on cpu
    requires nonzero(input.select_format) requires nonzero(input.begin)
    requires nonzero(input.reserve) requires nonzero(input.commit) {
    let length=asset_length(file);
    if(length.kind==BldataLengthKind::Error){return bltex_input_error(file);}
    BltexRemaining remaining=BltexRemaining(length.bytes,u32(length.kind==BldataLengthKind::Disk));
    let header=decode_bltex_header(file,dimensions,input,remaining);
    if(bltex_failed(header.result)){return header.result;}
    if(header.count==0){return bltex_result(asset_error("纹理至少需要一个mip层"),address());}
    TextureMipLayout layout=TextureMipLayout(u64(header.count),MipExtent(0,0,0));
    for(index in 0..header.count){
        let result=read_bltex_mip(file,dimensions,header.stride,input,remaining,layout);
        if(bltex_failed(result)){return result;}
    }
    let tail=asset_tail(file);
    if(tail==FileTail::Error){return bltex_input_error(file);}
    if(tail==FileTail::Extra){return bltex_result(asset_error("纹理文件有未声明的尾部数据"),address());}
    return bltex_result(address(),address());
}

extern "C" BltexRead read_bltex(address path,usize units,u32 dimensions,BltexInput input) on cpu
    requires nonzero(input.select_format) requires nonzero(input.begin)
    requires nonzero(input.reserve) requires nonzero(input.commit) {
    AssetFile file=open_asset_file(path,units,0);
    if(file.failure.kind!=AssetFailureKind::None){return bltex_file_error(file.failure);}
    let owner=address_of(file);
    let result=decode_bltex(owner,dimensions,input);
    close_asset_file(owner);
    return result;
}


u64 encode_bltex_header(write BltexWire bytes, u32 dimensions, u32 format, u32 count) on cpu {
    bool volume = dimensions == 3;
    bytes = BltexWire(encode_le_word(BLTEX_MAGIC_LOW), encode_le_word(BLTEX_MAGIC_HIGH),
        encode_le_word(volume ? 3 : 2), encode_le_word(volume ? 3 : format),
        encode_le_word(volume ? format : count), encode_le_word(volume ? count : 0));
    return volume ? 24u64 : 20u64;
}

void encode_bltex(address file, u32 dimensions, u32 format, u32 count, BltexSource source) on cpu
    requires nonzero(source.mip) {
    BltexWire header;
    u64 length = encode_bltex_header(header, dimensions, format, count);
    if (asset_write_all(file, address_of(header), length) == 0) { return; }
    for (index in 0..count) {
        BltexMipInput mip = source.mip(source.context, index);
        LittleEndianWord width = encode_le_word(mip.extent.width);
        LittleEndianWord height = encode_le_word(mip.extent.height);
        if (asset_write_all(file, address_of(width), 4u64) == 0 ||
            asset_write_all(file, address_of(height), 4u64) == 0) { return; }
        if (dimensions == 3) {
            LittleEndianWord depth = encode_le_word(mip.extent.depth);
            if (asset_write_all(file, address_of(depth), 4u64) == 0) { return; }
        }
        if (asset_write_all(file, mip.pixels.data, mip.pixels.count) == 0) { return; }
    }
    asset_flush(file);
}

extern "C" AssetFailure write_bltex(address path, usize units, u32 dimensions, u32 format, u32 count,
    BltexSource source) on cpu requires nonzero(source.mip) {
    AssetFile file = open_asset_file(path, units, 1);
    if (file.failure.kind != AssetFailureKind::None) { return file.failure; }
    let owner = address_of(file);
    encode_bltex(owner, dimensions, format, count, source);
    return close_asset_file(owner);
}
