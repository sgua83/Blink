module blink.windows.owned_words;

struct WordStorage {
    address words;
    usize count;
    usize capacity;
    u32 external;
};

enum WordStatus:u32 { Ready=0; Capacity=1; Allocation=2; };

struct WordAllocation {
    WordStorage storage;
    WordStatus status;
};

extern "C" bool matches_word_count(usize bytes,usize count) on cpu;
extern "C" WordAllocation allocate_words(usize bytes,bool zeroed) on cpu;
extern "C" WordStatus resize_words(address owner,usize bytes,
    cfn<void,address,usize,usize> release_external) on cpu
    requires nonzero(release_external);
extern "C" void release_words(address owner,cfn<void,address,usize,usize> release_external) on cpu
    requires nonzero(release_external);

extern "C" address new_shared_word_owner(usize bytes,usize alignment) on cpu requires nonzero(alignment);
extern "C" void retain_word_owner(address value) on cpu;
extern "C" void release_word_owner(address value,cfn<void,address> destroy) on cpu requires nonzero(destroy);
