module blink.windows.owned_words;
import blink.windows.memory;
import blink.windows.native_rows;

const usize MAX_WORDS=9223372036854775807u64/size_of<u32>();

usize word_count(usize bytes) on cpu {
    return bytes/4u64+usize(bytes%4u64!=0u64);
}

extern "C" bool matches_word_count(usize bytes,usize count) on cpu {
    return word_count(bytes)==count;
}

extern "C" WordAllocation allocate_words(usize bytes,bool zeroed) on cpu {
    let count=word_count(bytes);
    let empty=WordStorage(address(),0u64,0u64,0);
    if(count>MAX_WORDS){return WordAllocation(empty,WordStatus::Capacity);}
    if(count==0u64){return WordAllocation(empty,WordStatus::Ready);}
    let words=HeapAlloc(GetProcessHeap(),zeroed?8:0,count*4u64);
    if(words==address()){return WordAllocation(empty,WordStatus::Allocation);}
    if(!zeroed){
        let tail=unsafe_address(address_bits(words)+bytes);
        zero_bytes(tail,count*4u64-bytes);
    }
    return WordAllocation(WordStorage(words,count,count,0),WordStatus::Ready);
}

extern "C" void release_words(address owner,cfn<void,address,usize,usize> release_external) on cpu
    requires nonzero(release_external) {
    let storage=unsafe_position<WordStorage>(owner);
    if(storage.external!=0){
        release_external(storage.words,storage.count,storage.capacity);
    }else{
        free_bytes(storage.words);
    }
}

extern "C" WordStatus resize_words(address owner,usize bytes,
    cfn<void,address,usize,usize> release_external) on cpu requires nonzero(release_external) {
    let count=word_count(bytes);
    if(count>MAX_WORDS){return WordStatus::Capacity;}
    WordStorage storage=unsafe_position<WordStorage>(owner);
    if(count>storage.capacity){
        let capacity=max(count,max(4u64,min(MAX_WORDS,storage.capacity*2u64)));
        let heap=GetProcessHeap();
        let words=storage.external!=0||storage.words==address()
            ? HeapAlloc(heap,0,capacity*4u64)
            : HeapReAlloc(heap,0,storage.words,capacity*4u64);
        if(words==address()){return WordStatus::Allocation;}
        if(storage.external!=0){
            copy_bytes(words,storage.words,storage.count*4u64);
            release_external(storage.words,storage.count,storage.capacity);
        }
        storage.words=words;
        storage.capacity=capacity;
        storage.external=0;
    }
    if(count>storage.count){
        let tail=unsafe_address(address_bits(storage.words)+storage.count*4u64);
        zero_bytes(tail,(count-storage.count)*4u64);
    }
    storage.count=count;
    unsafe_position<WordStorage>(owner)=storage;
    return WordStatus::Ready;
}

struct SharedWordOwner {
    u64 references;
    address allocation;
};

address shared_word_owner(address value) on cpu {
    return unsafe_address(address_bits(value)-size_of<SharedWordOwner>());
}

extern "C" address new_shared_word_owner(usize bytes,usize alignment) on cpu requires nonzero(alignment) {
    let header=size_of<SharedWordOwner>();
    let allocation=alloc_bytes(header+bytes+alignment-1u64);
    let value=unsafe_address((address_bits(allocation)+header+alignment-1u64)&~(alignment-1u64));
    let owner=shared_word_owner(value);
    unsafe_position<SharedWordOwner>(owner)=SharedWordOwner(1u64,allocation);
    return value;
}

extern "C" void retain_word_owner(address value) on cpu {
    let owner=shared_word_owner(value);
    let prior=atomic_add(unsafe_position<atomic<u64>>(owner),1u64,relaxed);
    if(prior>9223372036854775807u64){abort_memory();}
}

extern "C" void release_word_owner(address value,cfn<void,address> destroy) on cpu requires nonzero(destroy) {
    let owner=shared_word_owner(value);
    if(atomic_sub(unsafe_position<atomic<u64>>(owner),1u64,acq_rel)==1u64){
        let allocation=unsafe_position<SharedWordOwner>(owner).allocation;
        destroy(value);
        free_bytes(allocation);
    }
}
