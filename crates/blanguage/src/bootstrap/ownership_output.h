module bootstrap.ownership_output;
import bootstrap.ownership_position;
import bootstrap.ownership_presence;

struct OutputInitializationParts { address fact; address origin; usize count; };
struct OutputInitializationPart { address owner; address position; };
struct PresenceOps {
    cfn<void,address,address,bootstrap.ownership_presence::Host> clone_presence;
    cfn<void,address,Selection,bootstrap.ownership_presence::Host> relation;
    cfn<void,address,address,u32,bootstrap.ownership_presence::Host> combine;
    cfn<void,address,bootstrap.ownership_presence::Host> negate;
};
struct OutputInitializationHost {
    address context;
    bootstrap.ownership_position::Host positions;
    PresenceOps presence_ops;
    cfn<u32,address,PositionIndex,PositionIndex,address> compare;
    cfn<void,address> release_position;
    cfn<OutputInitializationParts,address> parts;
    cfn<OutputInitializationPart,address,address,address,usize> part;
    cfn<address,address,address> publish_part;
    cfn<void,address> release_part;
    cfn<void,address,address> publish_position;
};
extern "C" void forget_output_initialization(address previous, SharedPositionSpan writes,
    OutputInitializationHost host, bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.positions.equal) requires nonzero(host.positions.iterate)
    requires nonzero(host.positions.next) requires nonzero(host.positions.drop_iterator)
    requires nonzero(host.positions.transfer) requires nonzero(host.positions.clone_position)
    requires nonzero(host.presence_ops.clone_presence) requires nonzero(host.presence_ops.relation)
    requires nonzero(host.presence_ops.combine) requires nonzero(host.presence_ops.negate)
    requires nonzero(host.compare) requires nonzero(host.release_position)
    requires nonzero(host.parts) requires nonzero(host.part) requires nonzero(host.publish_part)
    requires nonzero(host.release_part) requires nonzero(host.publish_position)
    requires nonzero(presence.drop_payload) requires nonzero(presence.clone_input);

struct ResolutionHost {
    bootstrap.ownership_position::Host positions;
    cfn<void,address> release_position;
    cfn<void,address,Selection,bootstrap.ownership_presence::Host> relation;
    cfn<u32,address,address> truth;
    cfn<void,address,address,u32> assume;
    cfn<void,address> leave;
};
extern "C" address resolve_position(address value, address context, ResolutionHost resolver,
    bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(resolver.positions.equal)
    requires nonzero(resolver.positions.fresh_vector)
    requires nonzero(resolver.positions.push_vector)
    requires nonzero(resolver.positions.transfer)
    requires nonzero(resolver.positions.clone_position)
    requires nonzero(resolver.release_position)
    requires nonzero(resolver.relation)
    requires nonzero(resolver.truth)
    requires nonzero(resolver.assume)
    requires nonzero(resolver.leave)
    requires nonzero(presence.drop_payload);
