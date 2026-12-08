module blink.map;

struct MapEntry<V> { u64 key; V value; };
enum U64Map<V> : u32 { Entries(dataset<MapEntry<V>>) = 1; };
enum MapLookup<V> : u32 { Missing = 1; Present(V) = 2; };

U64Map<V> create<V>() on cpu;
MapLookup<V> lookup<V>(read U64Map<V> map, u64 key) on cpu;
result<U64Map<V>,U64Map<V>> put<V>(U64Map<V> map, u64 key, V value) on cpu;
U64Map<V> erase<V>(U64Map<V> map, u64 key) on cpu;
