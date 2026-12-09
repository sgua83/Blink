module bootstrap.ownership_place;
import bootstrap.ownership_position;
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
 address scratch;
 PlacePositionLayout position_layout;
 cfn<Node,address> inspect;
 cfn<u32,u32,address,address> equal;
 cfn<ReferenceWord,address,address,u64> reference_word;
 cfn<address,address> storage;
 cfn<void,address,u64> append_component;
 cfn<void,address,address> push_position;
 cfn<void,address,address,u64> append_existing;
 cfn<void,address,address,u32> append_application;
 cfn<u32,address,address,Host,cfn<u32,address,address,Host>
    requires nonzero(argument2.append_borrowed)>
    requires nonzero(argument2.append_borrowed)
    requires nonzero(argument3) borrow_scope;
 cfn<void,address,address,address,u32> append_borrowed;
 cfn<void,address,address,address,address,u64> reference_positions;
 cfn<u32,address,address,Host,cfn<u32,address,address,Host>
    requires nonzero(argument2.append_component)
    requires nonzero(argument2.owned_scope)
    requires nonzero(argument2.position_equal)>
    requires nonzero(argument2.append_component)
    requires nonzero(argument2.owned_scope)
    requires nonzero(argument2.position_equal)
    requires nonzero(argument3) owned_scope;
 cfn<u32,address,address> position_equal;
};

extern "C" u32 has_owned(address place,Host host) on cpu
    requires nonzero(host.inspect);
extern "C" u32 positions(address output,address place,u32 owned,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.push_position)
    requires nonzero(host.append_existing)
    requires nonzero(host.append_application)
    requires nonzero(host.borrow_scope)
    requires nonzero(host.append_borrowed)
    requires nonzero(host.reference_positions);
extern "C" u32 components(address output,address place,address owner,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.equal)
    requires nonzero(host.append_component)
    requires nonzero(host.owned_scope)
    requires nonzero(host.position_equal);
extern "C" u32 overlaps(address a,address b,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.equal)
    requires nonzero(host.reference_word)
    requires nonzero(host.storage);
