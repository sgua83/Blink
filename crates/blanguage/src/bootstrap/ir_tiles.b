module bootstrap.ir_tiles;
import codec.ir_dataflow;
import codec.type_layout;
import codec.builtin_type;
import bootstrap.ir_rewrite;

bool tile_phase_step(u32 tag) on cpu {
 return tag==OP_TILE_PUBLISH || tag==OP_TILE_COLLECTIVE || tag==OP_TILE_BARRIER;
}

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

extern "C" void tile_input_words(Span tiles,Host host,Span uses,address output,
 cfn<void,address,TileInputFragment> emit) on cpu
 requires nonzero(host.inspect) requires nonzero(emit) {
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
      emit(output,TileInputFragment(tile.a,byte,unit));
     }
     part+=1;
    }
    component+=1u64;
   }
  }
  index+=1u64;
 }
}
TileKey tile_key_for_view(View tile, usize index, u32 byte) on cpu {
    return tile.tag == 0 ? TileKey(0u64, tile.a, u32(tile.b) + byte) : TileKey(1u64, index, byte);
}

TileKey tile_key(Span tiles, usize index, u32 byte, Host ir) on cpu requires nonzero(ir.inspect) {
    address element = unsafe_address(address_bits(tiles.data) + index * tiles.stride);
    return tile_key_for_view(ir.inspect(Node(element, N_TILE)), index, byte);
}
