module bootstrap.native_canonical;
import bootstrap.ordered_tree;

struct CanonicalReturned { u32 tag; address payload; };
struct CanonicalWork { u32 kind; address ptr; };

extern "C" BorrowSourceCursor borrow_source_cursor(BorrowEdgeGroup sources) on cpu
    requires nonzero(sources.stride)
{
    FactCursor cursor = ordered_tree_cursor(sources.tree, sources.stride);
    return BorrowSourceCursor(cursor.front, cursor.back);
}

extern "C" address borrow_source_next(BorrowEdgeGroup sources, inout BorrowSourceCursor cursor) on cpu
    requires nonzero(sources.stride)
{
    FactCursor current = FactCursor(cursor.front, cursor.back);
    address edge = ordered_tree_step(sources.tree, sources.stride, address_of(current), 0);
    cursor.front = current.front;
    cursor.back = current.back;
    return edge;
}

extern "C" void canonical_list_drop(inout CanonicalList list) on cpu {
    fact_tree_clear(address_of(list));
}

void push_canonical_address(address owner, address value) on cpu {
    OrderedTree list = unsafe_position<OrderedTree>(owner);
    if (list.count == list.capacity) {
        ordered_tree_grow(owner, list, size_of<address>(), list.count + 1u64);
        list = unsafe_position<OrderedTree>(owner);
    }
    unsafe_position<address>(unsafe_address(address_bits(list.records) + list.count * size_of<address>())) = value;
    unsafe_position<OrderedTree>(owner).count = list.count + 1u64;
}

void push_canonical_work(address owner, CanonicalWork value) on cpu {
    OrderedTree list = unsafe_position<OrderedTree>(owner);
    if (list.count == list.capacity) {
        ordered_tree_grow(owner, list, size_of<CanonicalWork>(), list.count + 1u64);
        list = unsafe_position<OrderedTree>(owner);
    }
    unsafe_position<CanonicalWork>(unsafe_address(address_bits(list.records) + list.count * size_of<CanonicalWork>())) = value;
    unsafe_position<OrderedTree>(owner).count = list.count + 1u64;
}

extern "C" void collect_source_models(address model, usize owner_payloads, usize data_elements,
    cfn<address,address,address> payloads, inout CanonicalList out) on cpu
    requires nonzero(payloads)
{
    OrderedTree stack = OrderedTree(address(), 0u64, 0u64, 0u64);
    push_canonical_address(address_of(stack), model);
    while (stack.count > 0u64) {
        stack.count -= 1u64;
        address current = unsafe_position<address>(unsafe_address(address_bits(stack.records) + stack.count * size_of<address>()));
        CanonicalReturned entry = unsafe_position<CanonicalReturned>(current);
        if (entry.tag == 1 || entry.tag == 3) {
            push_canonical_address(address_of(out), current);
        }
        if (entry.tag == 2) {
            address elements = unsafe_address(address_bits(entry.payload) + data_elements);
            if (unsafe_position<u32>(elements) == 1) {
                address element = unsafe_position<address>(unsafe_address(address_bits(elements) + 8u64));
                push_canonical_address(address_of(stack), element);
            }
        } else if (entry.tag == 3) {
            usize count = 0u64;
            address list = payloads(unsafe_address(address_bits(entry.payload) + owner_payloads), address_of(count));
            usize index = count;
            while (index > 0u64) {
                index -= 1u64;
                address child = unsafe_position<address>(unsafe_address(address_bits(list) + index * size_of<address>()));
                if (child != address()) {
                    push_canonical_address(address_of(stack), child);
                }
            }
        }
    }
    fact_tree_clear(address_of(stack));
}

extern "C" void collect_prefix_models(address model, usize owner_payloads, usize data_elements,
    cfn<address,address,address> payloads, inout CanonicalList out) on cpu
    requires nonzero(payloads)
{
    OrderedTree stack = OrderedTree(address(), 0u64, 0u64, 0u64);
    push_canonical_work(address_of(stack), CanonicalWork(0, model));
    while (stack.count > 0u64) {
        stack.count -= 1u64;
        CanonicalWork work = unsafe_position<CanonicalWork>(unsafe_address(address_bits(stack.records) + stack.count * size_of<CanonicalWork>()));
        if (work.kind == 0) {
            CanonicalReturned entry = unsafe_position<CanonicalReturned>(work.ptr);
            if (entry.tag == 2) {
                push_canonical_address(address_of(out), work.ptr);
                push_canonical_work(address_of(stack), CanonicalWork(1, unsafe_address(address_bits(entry.payload) + data_elements)));
            } else if (entry.tag == 3) {
                usize count = 0u64;
                address list = payloads(unsafe_address(address_bits(entry.payload) + owner_payloads), address_of(count));
                usize index = count;
                while (index > 0u64) {
                    index -= 1u64;
                    address child = unsafe_position<address>(unsafe_address(address_bits(list) + index * size_of<address>()));
                    if (child != address()) {
                        push_canonical_work(address_of(stack), CanonicalWork(0, child));
                    }
                }
            }
        } else {
            u32 tag = unsafe_position<u32>(work.ptr);
            u64 base = address_bits(work.ptr);
            if (tag == 1) {
                push_canonical_work(address_of(stack), CanonicalWork(0, unsafe_position<address>(unsafe_address(base + 8u64))));
            } else if (tag == 3) {
                push_canonical_work(address_of(stack), CanonicalWork(1, unsafe_position<address>(unsafe_address(base + 16u64))));
                push_canonical_work(address_of(stack), CanonicalWork(1, unsafe_position<address>(unsafe_address(base + 8u64))));
            } else if (tag == 4) {
                push_canonical_work(address_of(stack), CanonicalWork(1, unsafe_position<address>(unsafe_address(base + 24u64))));
                push_canonical_work(address_of(stack), CanonicalWork(1, unsafe_position<address>(unsafe_address(base + 16u64))));
            }
        }
    }
    fact_tree_clear(address_of(stack));
}

extern "C" CanonicalSourcePlan canonical_source_plan(SourceAccess access, u32 dataset, u32 tile,
    usize content_width, usize resources) on cpu
{
    u32 storage = (access != SourceAccess::Value && dataset == 0 && tile == 0) ? 1 : 0;
    usize content = (access == SourceAccess::Read || access == SourceAccess::InOut) ? content_width : 0u64;
    return CanonicalSourcePlan(storage, content, resources);
}

extern "C" CanonicalPrefixStep canonical_prefix_step(usize slot, u32 dataset, u32 reference, usize width) on cpu {
    return CanonicalPrefixStep(dataset != 0 ? 1 : 0, slot + (reference != 0 ? 2u64 : width));
}

extern "C" CanonicalResourcePlan canonical_resource_plan(usize depth, usize model, u32 borrowed) on cpu {
    return CanonicalResourcePlan(borrowed != 0 ? 1 : 0, depth, depth == 0u64 ? 1 : 0,
        model != 0u64 ? 1 : 0, model != 0u64 ? model - 1u64 : 0u64);
}

extern "C" u64 seed_completion_input(address inputs, u64 input_count, u64 target) on cpu {
    u64 input = 0u64;
    while (input < input_count) {
        u64 candidate = unsafe_position<u64>(unsafe_address(address_bits(inputs) + input * size_of<u64>()));
        if (candidate == target) { break; }
        input += 1u64;
    }
    return input;
}
