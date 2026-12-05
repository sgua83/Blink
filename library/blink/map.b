module blink.map;

u32 slot<V>(read dataset<MapEntry<V>> entries, u64 key) on cpu {
    for (index in 0..entries.length) {
        if (entries[index].key == key) { return index; }
    }
    return entries.length;
}

U64Map<V> create<V>() on cpu {
    return U64Map<V>(dataset<MapEntry<V>>(0));
}

MapLookup<V> lookup<V>(read U64Map<V> map, u64 key) on cpu {
    u32 index = slot(map.entries, key);
    if (index < map.entries.length) { return MapLookup::Present(map.entries[index].value); }
    return MapLookup::Missing();
}

result<U64Map<V>,U64Map<V>> put<V>(U64Map<V> map, u64 key, V value) on cpu {
    let entries = map.entries;
    u32 size = entries.length;
    u32 index = slot(entries,key);
    if (index < size) {
        entries[index].value = value;
        return Ok(U64Map<V>(entries));
    }
    if (size == 4294967295) { return Err(U64Map<V>(entries)); }
    return Ok(U64Map<V>(resize(entries,size+1,MapEntry<V>(key,value))));
}

U64Map<V> erase<V>(U64Map<V> map, u64 key) on cpu {
    let entries = map.entries;
    u32 size = entries.length;
    u32 index = slot(entries,key);
    if (index < size) {
        let last = entries[size-1];
        entries[index] = last;
        return U64Map<V>(resize(entries,size-1,last));
    }
    return U64Map<V>(entries);
}
