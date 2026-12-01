module bootstrap.ownership_place;
struct Node {
 u32 kind; u32 flags; u64 first; u64 second;
 u64 words; u64 data; u64 owned; u64 sources;
 address word_values; address primary; address secondary; address source_values;
 address data_values; address owned_values; address layout; address ty;
 u32 low; u32 high;
};
// Reference nodes borrow their type component count in data and external identities
// in sources/source_values, or the constant base in second.
struct ReferenceWord { u32 offset; u32 size; };
struct Host {
 cfn<Node,address> inspect;
 cfn<u64,address,u64,u32> word;
 cfn<u32,u32,address,address> equal;
 cfn<u32,address,u64,address,u64> source_equal;
 cfn<ReferenceWord,address,address,u64> reference_word;
 cfn<address,address> storage;
 cfn<void,address,u64> append_component;
 cfn<void,address,u64,u32> append_element;
 cfn<void,address,address,u64,address,u32> append_view;
 cfn<void,address,u64,u64,u32> append_tile;
 cfn<void,address,address,u64> append_existing;
 cfn<void,address,address,u32> append_application;
 cfn<void,address,u64,u32> append_parameter;
 cfn<void,address,u64> append_local;
 cfn<u32,address,address,Host,cfn<u32,address,address,Host>
    requires nonzero(argument2.inspect)
    requires nonzero(argument2.word)
    requires nonzero(argument2.equal)
    requires nonzero(argument2.source_equal)
    requires nonzero(argument2.reference_word)
    requires nonzero(argument2.storage)
    requires nonzero(argument2.append_component)
    requires nonzero(argument2.append_element)
    requires nonzero(argument2.append_view)
    requires nonzero(argument2.append_tile)
    requires nonzero(argument2.append_existing)
    requires nonzero(argument2.append_application)
    requires nonzero(argument2.append_parameter)
    requires nonzero(argument2.append_local)
    requires nonzero(argument2.borrow_scope)
    requires nonzero(argument2.append_borrowed)
    requires nonzero(argument2.reference_positions)
    requires nonzero(argument2.owned_scope)
    requires nonzero(argument2.position_count)
    requires nonzero(argument2.position_equal)>
    requires nonzero(argument2.inspect)
    requires nonzero(argument2.word)
    requires nonzero(argument2.equal)
    requires nonzero(argument2.source_equal)
    requires nonzero(argument2.reference_word)
    requires nonzero(argument2.storage)
    requires nonzero(argument2.append_component)
    requires nonzero(argument2.append_element)
    requires nonzero(argument2.append_view)
    requires nonzero(argument2.append_tile)
    requires nonzero(argument2.append_existing)
    requires nonzero(argument2.append_application)
    requires nonzero(argument2.append_parameter)
    requires nonzero(argument2.append_local)
    requires nonzero(argument2.borrow_scope)
    requires nonzero(argument2.append_borrowed)
    requires nonzero(argument2.reference_positions)
    requires nonzero(argument2.owned_scope)
    requires nonzero(argument2.position_count)
    requires nonzero(argument2.position_equal)
    requires nonzero(argument3) borrow_scope;
 cfn<void,address,address,address,u32> append_borrowed;
 cfn<void,address,address,address,address,u64> reference_positions;
 cfn<u32,address,address,Host,cfn<u32,address,address,Host>
    requires nonzero(argument2.inspect)
    requires nonzero(argument2.word)
    requires nonzero(argument2.equal)
    requires nonzero(argument2.source_equal)
    requires nonzero(argument2.reference_word)
    requires nonzero(argument2.storage)
    requires nonzero(argument2.append_component)
    requires nonzero(argument2.append_element)
    requires nonzero(argument2.append_view)
    requires nonzero(argument2.append_tile)
    requires nonzero(argument2.append_existing)
    requires nonzero(argument2.append_application)
    requires nonzero(argument2.append_parameter)
    requires nonzero(argument2.append_local)
    requires nonzero(argument2.borrow_scope)
    requires nonzero(argument2.append_borrowed)
    requires nonzero(argument2.reference_positions)
    requires nonzero(argument2.owned_scope)
    requires nonzero(argument2.position_count)
    requires nonzero(argument2.position_equal)>
    requires nonzero(argument2.inspect)
    requires nonzero(argument2.word)
    requires nonzero(argument2.equal)
    requires nonzero(argument2.source_equal)
    requires nonzero(argument2.reference_word)
    requires nonzero(argument2.storage)
    requires nonzero(argument2.append_component)
    requires nonzero(argument2.append_element)
    requires nonzero(argument2.append_view)
    requires nonzero(argument2.append_tile)
    requires nonzero(argument2.append_existing)
    requires nonzero(argument2.append_application)
    requires nonzero(argument2.append_parameter)
    requires nonzero(argument2.append_local)
    requires nonzero(argument2.borrow_scope)
    requires nonzero(argument2.append_borrowed)
    requires nonzero(argument2.reference_positions)
    requires nonzero(argument2.owned_scope)
    requires nonzero(argument2.position_count)
    requires nonzero(argument2.position_equal)
    requires nonzero(argument3) owned_scope;
 cfn<u64,address> position_count;
 cfn<u32,address,u64,address,u64> position_equal;
};

extern "C" u32 has_owned(address place,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.word)
    requires nonzero(host.equal)
    requires nonzero(host.source_equal)
    requires nonzero(host.reference_word)
    requires nonzero(host.storage)
    requires nonzero(host.append_component)
    requires nonzero(host.append_element)
    requires nonzero(host.append_view)
    requires nonzero(host.append_tile)
    requires nonzero(host.append_existing)
    requires nonzero(host.append_application)
    requires nonzero(host.append_parameter)
    requires nonzero(host.append_local)
    requires nonzero(host.borrow_scope)
    requires nonzero(host.append_borrowed)
    requires nonzero(host.reference_positions)
    requires nonzero(host.owned_scope)
    requires nonzero(host.position_count)
    requires nonzero(host.position_equal);
extern "C" u32 positions(address output,address place,u32 owned,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.word)
    requires nonzero(host.equal)
    requires nonzero(host.source_equal)
    requires nonzero(host.reference_word)
    requires nonzero(host.storage)
    requires nonzero(host.append_component)
    requires nonzero(host.append_element)
    requires nonzero(host.append_view)
    requires nonzero(host.append_tile)
    requires nonzero(host.append_existing)
    requires nonzero(host.append_application)
    requires nonzero(host.append_parameter)
    requires nonzero(host.append_local)
    requires nonzero(host.borrow_scope)
    requires nonzero(host.append_borrowed)
    requires nonzero(host.reference_positions)
    requires nonzero(host.owned_scope)
    requires nonzero(host.position_count)
    requires nonzero(host.position_equal);
extern "C" u32 components(address output,address place,address owner,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.word)
    requires nonzero(host.equal)
    requires nonzero(host.source_equal)
    requires nonzero(host.reference_word)
    requires nonzero(host.storage)
    requires nonzero(host.append_component)
    requires nonzero(host.append_element)
    requires nonzero(host.append_view)
    requires nonzero(host.append_tile)
    requires nonzero(host.append_existing)
    requires nonzero(host.append_application)
    requires nonzero(host.append_parameter)
    requires nonzero(host.append_local)
    requires nonzero(host.borrow_scope)
    requires nonzero(host.append_borrowed)
    requires nonzero(host.reference_positions)
    requires nonzero(host.owned_scope)
    requires nonzero(host.position_count)
    requires nonzero(host.position_equal);
extern "C" u32 overlaps(address a,address b,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.word)
    requires nonzero(host.equal)
    requires nonzero(host.source_equal)
    requires nonzero(host.reference_word)
    requires nonzero(host.storage)
    requires nonzero(host.append_component)
    requires nonzero(host.append_element)
    requires nonzero(host.append_view)
    requires nonzero(host.append_tile)
    requires nonzero(host.append_existing)
    requires nonzero(host.append_application)
    requires nonzero(host.append_parameter)
    requires nonzero(host.append_local)
    requires nonzero(host.borrow_scope)
    requires nonzero(host.append_borrowed)
    requires nonzero(host.reference_positions)
    requires nonzero(host.owned_scope)
    requires nonzero(host.position_count)
    requires nonzero(host.position_equal);
