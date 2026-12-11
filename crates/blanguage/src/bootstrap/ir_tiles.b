module bootstrap.ir_tiles;
import blink.windows.native_rows;
import codec.ir_dataflow;
import codec.type_layout;
import codec.builtin_type;
import bootstrap.ir_rewrite;

void private_spans(Span code,Host host,address context,
                              cfn<void,address,usize,usize> emit) on cpu
 requires nonzero(host.inspect) requires nonzero(emit) {
 usize index=0u64;
 while(index<code.count){
  View value=host.inspect(node_at(code,index,N_INSTRUCTION));
  visit_addressable_locals(value,host,context,emit);
  if(value.tag==OP_SCOPE||value.tag==OP_BRANCH||value.tag==OP_LOOP_VALUE){
   private_spans(value.first,host,context,emit);
   private_spans(value.second,host,context,emit);
  }
  index+=1u64;
 }
}

bool tile_key_less(TileKey a, TileKey b) on cpu {
    if (a.storage != b.storage) { return a.storage < b.storage; }
    if (a.owner != b.owner) { return a.owner < b.owner; }
    return a.byte < b.byte;
}

address tile_key_row(Span rows, TileKey key) on cpu {
    usize low = 0u64;
    usize high = rows.count;
    while (low < high) {
        usize middle = low + (high - low) / 2u64;
        address row = node_at(rows, middle, 0).data;
        if (tile_key_less(unsafe_position<TileKey>(row), key)) {
            low = middle + 1u64;
        } else {
            high = middle;
        }
    }
    if (low == rows.count) { return address(); }
    address row = node_at(rows, low, 0).data;
    return tile_key_less(key, unsafe_position<TileKey>(row)) ? address() : row;
}

bool tile_word_read(Span uses, TileKey key) on cpu {
    u32 bit = u32(1) << (key.byte % 4);
    address row = tile_key_row(uses, TileKey(key.storage, key.owner, key.byte & 0xfffffffc));
    return row != address() && (unsafe_position<TileUse>(row).read_mask & bit) != 0;
}

TileInputFragment tile_input_fragment(Span fragments, usize index) on cpu {
 return unsafe_position<TileInputFragment>(node_at(fragments,index,0).data);
}

bool input_fragment_less(TileInputFragment a, TileInputFragment b) on cpu {
 if(a.binding!=b.binding) { return a.binding<b.binding; }
 if(a.byte!=b.byte) { return a.byte<b.byte; }
 return u32(a.unit)<u32(b.unit);
}

void insert_input_fragment(inout Rows rows, TileInputFragment item) on cpu {
 usize pos=0u64;
 usize stride=size_of<TileInputFragment>();
 while(pos<rows.count) {
  TileInputFragment prior=unsafe_position<TileInputFragment>(unsafe_address(address_bits(rows.data)+pos*stride));
  if(input_fragment_less(item,prior)) { break; }
  if(!input_fragment_less(prior,item)) { return; }
  pos+=1u64;
 }
 if(!reserve_one(rows,stride)) { abort_memory(); }
 shift_rows(rows,pos,stride);
 unsafe_position<TileInputFragment>(unsafe_address(address_bits(rows.data)+pos*stride))=item;
 rows.count+=1u64;
}

extern "C" TileInputFragments tile_input_words(Span tiles,Host host,Span uses) on cpu
 requires nonzero(host.inspect) {
 Rows rows=empty_rows();
 usize index=0u64;
 while(index<tiles.count) {
  View tile=host.inspect(node_at(tiles,index,N_TILE));
  if(tile.tag==0) {
   usize component=0u64;
   while(component<tile.first.count) {
    View field=host.inspect(node_at(tile.first,component,N_COMPONENT));
    u32 bytes=u32(field.b);
    u32 part=0;
    while(part<(bytes+3)/4) {
     u32 byte=u32(tile.b)+u32(field.a)+part*4;
     if(tile_word_read(uses,TileKey(0u64,tile.a,byte))) {
      BuiltinScalar unit = bytes == 1 ? BuiltinScalar::U8 :
          (bytes == 2 ? BuiltinScalar::U16 : BuiltinScalar::U32);
      insert_input_fragment(rows,TileInputFragment(tile.a,byte,unit));
     }
     part+=1;
    }
    component+=1u64;
   }
  }
  index+=1u64;
 }
 return TileInputFragments(rows.data,rows.count);
}

extern "C" void release_tile_input_fragments(address data) on cpu { free_bytes(data); }
TileKey tile_key_for_view(View tile, usize index, u32 byte) on cpu {
    return tile.tag == 0 ? TileKey(0u64, tile.a, u32(tile.b) + byte) : TileKey(1u64, index, byte);
}

TileKey tile_key(Span tiles, usize index, u32 byte, Host ir) on cpu requires nonzero(ir.inspect) {
    address element = unsafe_address(address_bits(tiles.data) + index * tiles.stride);
    return tile_key_for_view(ir.inspect(Node(element, N_TILE)), index, byte);
}

struct TilePublicationInst { u32 tag; NativePublication payload; };
struct TileCollectiveInst { u32 tag; NativeTileCollective payload; };

extern "C" void write_tile_words(Span fields,Span projection,address output) on cpu {
    bool projected=projection.data!=address();
    usize count=projected ? projection.count : fields.count;
    usize index=0u64;
    while(index<count){
        usize field=projected ? unsafe_position<usize>(node_at(projection,index,0).data) : index;
        unsafe_position<u32>(unsafe_address(address_bits(output)+index*size_of<u32>()))=
            unsafe_position<u32>(node_at(fields,field,0).data);
        index+=1u64;
    }
}

extern "C" void emit_tile_publication(usize tile,Span fields,Span registers,NativeEmitter emitter) on cpu
 requires nonzero(emitter.emit) {
    address data=fields.count==0u64 ? address() : alloc_bytes(fields.count*size_of<NativeWordReg>());
    usize index=0u64;
    while(index<fields.count){
        u32 word=unsafe_position<u32>(node_at(fields,index,0).data);
        usize reg=unsafe_position<usize>(node_at(registers,index,0).data);
        unsafe_position<NativeWordReg>(unsafe_address(address_bits(data)+index*size_of<NativeWordReg>()))=NativeWordReg(word,reg);
        index+=1u64;
    }
    unsafe_position<TilePublicationInst>(emitter.output)=TilePublicationInst(OP_TILE_PUBLISH,NativePublication(tile,NativeList(data,fields.count,fields.count)));
    emitter.emit(emitter.context,emitter.output);
}

extern "C" void emit_tile_collective(usize tile,u8 operation,Span scalars,Span fields,address registers,NativeEmitter emitter) on cpu
 requires nonzero(emitter.reg) requires nonzero(emitter.emit) {
    address data=fields.count==0u64 ? address() : alloc_bytes(fields.count*size_of<NativeWordReg>());
    usize index=0u64;
    while(index<fields.count){
        usize reg=emitter.reg(emitter.context,unsafe_position<u8>(node_at(scalars,index,0).data));
        unsafe_position<usize>(unsafe_address(address_bits(registers)+index*size_of<usize>()))=reg;
        u32 word=unsafe_position<u32>(node_at(fields,index,0).data);
        unsafe_position<NativeWordReg>(unsafe_address(address_bits(data)+index*size_of<NativeWordReg>()))=NativeWordReg(word,reg);
        index+=1u64;
    }
    unsafe_position<TileCollectiveInst>(emitter.output)=TileCollectiveInst(OP_TILE_COLLECTIVE,NativeTileCollective(operation,tile,NativeList(data,fields.count,fields.count)));
    emitter.emit(emitter.context,emitter.output);
}

usize emit_tile_register(NativeEmitter emitter,u32 tag) on cpu
 requires nonzero(emitter.reg) requires nonzero(emitter.emit) {
    usize result=emitter.reg(emitter.context,NATIVE_U32);
    write_register(emitter.output,tag,result);
    emitter.emit(emitter.context,emitter.output);
    return result;
}

extern "C" usize emit_tile_length(NativeEmitter emitter) on cpu
 requires nonzero(emitter.reg) requires nonzero(emitter.emit) {
    return emit_tile_register(emitter,OP_TILE_LENGTH);
}

extern "C" usize emit_tile_lane(NativeEmitter emitter) on cpu
 requires nonzero(emitter.reg) requires nonzero(emitter.emit) {
    return emit_tile_register(emitter,OP_TILE_LANE);
}

extern "C" void emit_tile_barrier(NativeEmitter emitter) on cpu requires nonzero(emitter.emit) {
    unsafe_position<u32>(emitter.output)=OP_TILE_BARRIER;
    emitter.emit(emitter.context,emitter.output);
}
