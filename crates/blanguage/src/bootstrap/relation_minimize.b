module bootstrap.relation_minimize;
import blink.windows.native_rows;
import bootstrap.compiled_relation;
import bootstrap.relation_graph;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.condition_index;

address min_alloc_cells(usize count, u64 stride) on cpu {
    usize n = count == 0u64 ? 1u64 : count;
    return alloc_zeroed(u64(n) * stride);
}
struct MinBorrowTrees {
    OrderedTree sources;
    OrderedTree inputs;
    OrderedTree calls;
    OrderedTree reads;
};

struct MinEdge {
    usize from;
    usize frame;
    usize cap_start;
    usize cap_count;
    usize node_id;
    usize edge_idx;
    usize shape;
    address raw;
};

struct MinWrite {
    usize target;
    usize field_start;
    usize field_count;
    usize frame_id;
    usize write_idx;
    usize shape;
    address raw;
    u32 has_fields;
    u32 pad;
};

struct MinNodeMeta {
    usize edge_start;
    usize edge_count;
    u32 is_var;
    u32 active;
};

struct MinFrameMeta {
    usize parent;
    usize write_start;
    usize write_count;
    u32 active;
    u32 pad;
};

struct MinSpan {
    usize item;
    usize start;
    usize count;
    u64 hash;
};

struct MinBuf {
    address data;
    usize count;
    usize capacity;
};

void min_buf_reserve(inout MinBuf buf, usize need, u64 stride) on cpu {
    if (need <= buf.capacity) { return; }
    usize cap = buf.capacity == 0u64 ? 32u64 : buf.capacity * 2u64;
    while (cap < need) { cap *= 2u64; }
    u64 bytes = u64(cap) * stride;
    buf.data = buf.data == address() ? alloc_bytes(bytes) : realloc_bytes(buf.data, bytes);
    buf.capacity = cap;
}

void min_buf_push_word(inout MinBuf buf, usize value) on cpu {
    min_buf_reserve(buf, buf.count + 1u64, size_of<usize>());
    unsafe_position<usize>(relation_cell(buf.data, buf.count, size_of<usize>())) = value;
    buf.count += 1u64;
}

void min_buf_push_span(inout MinBuf buf, MinSpan value) on cpu {
    min_buf_reserve(buf, buf.count + 1u64, size_of<MinSpan>());
    unsafe_position<MinSpan>(relation_cell(buf.data, buf.count, size_of<MinSpan>())) = value;
    buf.count += 1u64;
}

u64 min_mix64(u64 x) on cpu {
    u64 v = (x ^ (x >> 30u64)) * 0xbf58476d1ce4e5b9u64;
    v = (v ^ (v >> 27u64)) * 0x94d049bb133111ebu64;
    return v ^ (v >> 31u64);
}

u64 min_hash_words(address words, usize start, usize count) on cpu {
    u64 h = min_mix64(u64(count) ^ 0x9e3779b97f4a7c15u64);
    usize i = 0u64;
    while (i < count) {
        usize w = unsafe_position<usize>(relation_cell(words, start + i, size_of<usize>()));
        h = min_mix64(h ^ u64(w));
        i += 1u64;
    }
    return h;
}

i32 min_compare_spans(address words, MinSpan a, MinSpan b) on cpu {
    if (a.hash != b.hash) { return a.hash < b.hash ? i32(-1) : i32(1); }
    if (a.count != b.count) { return a.count < b.count ? i32(-1) : i32(1); }
    usize i = 0u64;
    while (i < a.count) {
        usize wa = unsafe_position<usize>(relation_cell(words, a.start + i, size_of<usize>()));
        usize wb = unsafe_position<usize>(relation_cell(words, b.start + i, size_of<usize>()));
        if (wa != wb) { return wa < wb ? i32(-1) : i32(1); }
        i += 1u64;
    }
    return i32(0);
}

void min_sort_spans(address spans, address scratch, usize count, address words) on cpu {
    if (count <= 1u64) { return; }
    usize width = 1u64;
    address src = spans;
    address dst = scratch;
    while (width < count) {
        usize left = 0u64;
        while (left < count) {
            usize mid = left + width;
            if (mid > count) { mid = count; }
            usize end = mid + width;
            if (end > count) { end = count; }
            usize i = left;
            usize j = mid;
            usize out = left;
            while (i < mid && j < end) {
                MinSpan a = unsafe_position<MinSpan>(relation_cell(src, i, size_of<MinSpan>()));
                MinSpan b = unsafe_position<MinSpan>(relation_cell(src, j, size_of<MinSpan>()));
                if (min_compare_spans(words, a, b) <= i32(0)) {
                    unsafe_position<MinSpan>(relation_cell(dst, out, size_of<MinSpan>())) = a;
                    i += 1u64;
                } else {
                    unsafe_position<MinSpan>(relation_cell(dst, out, size_of<MinSpan>())) = b;
                    j += 1u64;
                }
                out += 1u64;
            }
            while (i < mid) {
                unsafe_position<MinSpan>(relation_cell(dst, out, size_of<MinSpan>())) =
                    unsafe_position<MinSpan>(relation_cell(src, i, size_of<MinSpan>()));
                i += 1u64;
                out += 1u64;
            }
            while (j < end) {
                unsafe_position<MinSpan>(relation_cell(dst, out, size_of<MinSpan>())) =
                    unsafe_position<MinSpan>(relation_cell(src, j, size_of<MinSpan>()));
                j += 1u64;
                out += 1u64;
            }
            left = end;
        }
        address tmp = src;
        src = dst;
        dst = tmp;
        width *= 2u64;
    }
    if (src != spans) {
        copy_bytes(spans, src, u64(count) * size_of<MinSpan>());
    }
}

i32 min_compare_part(address src_store, u32 part, address meta, usize a, usize b,
    cfn<i32,address,u32,usize,usize,usize,usize> compare) on cpu
    requires nonzero(compare)
{
    if (part == 0) {
        return compare(src_store, 0, a, 0u64, b, 0u64);
    }
    if (part == 1) {
        MinEdge ea = unsafe_position<MinEdge>(relation_cell(meta, a, size_of<MinEdge>()));
        MinEdge eb = unsafe_position<MinEdge>(relation_cell(meta, b, size_of<MinEdge>()));
        return compare(src_store, 1, ea.node_id, ea.edge_idx, eb.node_id, eb.edge_idx);
    }
    MinWrite wa = unsafe_position<MinWrite>(relation_cell(meta, a, size_of<MinWrite>()));
    MinWrite wb = unsafe_position<MinWrite>(relation_cell(meta, b, size_of<MinWrite>()));
    return compare_relation_write_shape(wa.raw, wb.raw);
}

struct MinHashItem {
    usize item;
    u64 hash;
};

bool min_borrow_empty(address borrow) on cpu {
    MinBorrowTrees trees = unsafe_position<MinBorrowTrees>(borrow);
    return trees.sources.count == 0u64 && trees.inputs.count == 0u64
        && trees.calls.count == 0u64 && trees.reads.count == 0u64;
}

u64 min_borrow_hash(address borrow) on cpu {
    MinBorrowTrees trees = unsafe_position<MinBorrowTrees>(borrow);
    u64 h = min_mix64(trees.sources.count ^ 0x9e3779b97f4a7c15u64);
    h = min_mix64(h ^ trees.inputs.count ^ 0x517cc1b727220a95u64);
    h = min_mix64(h ^ trees.calls.count ^ 0x94d049bb133111ebu64);
    return min_mix64(h ^ trees.reads.count);
}

u64 min_clause_hash(address clause_ref, u32 depth) on cpu {
    if (clause_ref == address()) { return 0x243f6a8885a308d3u64; }
    SourceNode sn = clause_source(clause_ref);
    u64 h = min_mix64(u64(sn.kind) ^ (u64(sn.truth) << 16u64) ^ (u64(sn.empty) << 24u64));
    if (sn.kind == 1) {
        return min_mix64(h ^ hash_facts_tree(sn.left));
    }
    if (depth == 0 || sn.kind == 0) {
        return h;
    }
    u32 nd = depth - 1;
    if (sn.kind == 2 || sn.kind == 3 || sn.kind == 5) {
        u64 hl = min_clause_hash(sn.left, nd);
        u64 hr = min_clause_hash(sn.right, nd);
        return min_mix64(h ^ min_mix64(hl ^ 0x9e3779b97f4a7c15u64) ^ min_mix64(hr ^ 0x517cc1b727220a95u64));
    }
    if (sn.kind == 4) {
        u64 hp = min_clause_hash(sn.left, nd);
        u64 hy = min_clause_hash(sn.right, nd);
        u64 hn = min_clause_hash(sn.no, nd);
        return min_mix64(h ^ min_mix64(hp ^ 0x9e3779b97f4a7c15u64)
            ^ min_mix64(hy ^ 0x517cc1b727220a95u64) ^ min_mix64(hn ^ 0x94d049bb133111ebu64));
    }
    return h;
}

bool min_edge_unconditional_identity(address edge_ptr, RelationLayout layout) on cpu {
    u32 op_tag = unsafe_position<u32>(unsafe_address(address_bits(edge_ptr) + layout.edge_op));
    if (op_tag != 0) { return false; }
    u64 wb = address_bits(edge_ptr) + layout.edge_when;
    u32 when_tag = unsafe_position<u32>(unsafe_address(wb));
    if (when_tag == 0) {
        SourceNode sn = clause_source(unsafe_address(wb + size_of<address>()));
        return sn.kind == 1 && sn.empty != 0;
    }
    if (when_tag == 1) {
        return clause_source(unsafe_address(wb + size_of<address>())).kind == 0
            && clause_source(unsafe_address(wb + size_of<address>() * 2u64)).kind != 0;
    }
    return false;
}
void min_sort_hash_items(address items, address scratch, usize count) on cpu {
    if (count <= 1u64) { return; }
    usize width = 1u64;
    address src = items;
    address dst = scratch;
    while (width < count) {
        usize left = 0u64;
        while (left < count) {
            usize mid = left + width;
            if (mid > count) { mid = count; }
            usize end = mid + width;
            if (end > count) { end = count; }
            usize i = left;
            usize j = mid;
            usize out = left;
            while (i < mid && j < end) {
                MinHashItem a = unsafe_position<MinHashItem>(relation_cell(src, i, size_of<MinHashItem>()));
                MinHashItem b = unsafe_position<MinHashItem>(relation_cell(src, j, size_of<MinHashItem>()));
                if (a.hash <= b.hash) {
                    unsafe_position<MinHashItem>(relation_cell(dst, out, size_of<MinHashItem>())) = a;
                    i += 1u64;
                } else {
                    unsafe_position<MinHashItem>(relation_cell(dst, out, size_of<MinHashItem>())) = b;
                    j += 1u64;
                }
                out += 1u64;
            }
            while (i < mid) {
                unsafe_position<MinHashItem>(relation_cell(dst, out, size_of<MinHashItem>())) =
                    unsafe_position<MinHashItem>(relation_cell(src, i, size_of<MinHashItem>()));
                i += 1u64;
                out += 1u64;
            }
            while (j < end) {
                unsafe_position<MinHashItem>(relation_cell(dst, out, size_of<MinHashItem>())) =
                    unsafe_position<MinHashItem>(relation_cell(src, j, size_of<MinHashItem>()));
                j += 1u64;
                out += 1u64;
            }
            left = end;
        }
        address tmp = src;
        src = dst;
        dst = tmp;
        width *= 2u64;
    }
    if (src != items) {
        copy_bytes(items, src, u64(count) * size_of<MinHashItem>());
    }
}

void min_assign_part_shapes(address src_store, u32 part, address meta, address items, usize count,
    address hash_items, address hash_scratch, address bucket_ids, address bucket_scratch,
    address out_seed_class, RelationLayout layout, RelationMinimizeHost host) on cpu
    requires nonzero(host.compare)
{
    usize non_trivial = 0u64;
    usize i = 0u64;
    while (i < count) {
        usize id = unsafe_position<usize>(relation_cell(items, i, size_of<usize>()));
        u64 h = 0u64;
        if (part == 0) {
            address seeds = relation_store_seed_slot(src_store, id, layout.seed_stride);
            if (min_borrow_empty(seeds)) {
                unsafe_position<usize>(relation_cell(out_seed_class, id, size_of<usize>())) = 0u64;
                i += 1u64;
                continue;
            }
            h = min_borrow_hash(seeds);
        } else if (part == 1) {
            MinEdge e = unsafe_position<MinEdge>(relation_cell(meta, id, size_of<MinEdge>()));
            u32 op_tag = unsafe_position<u32>(unsafe_address(address_bits(e.raw) + layout.edge_op));
            u64 wb = address_bits(e.raw) + layout.edge_when;
            u32 when_tag = unsafe_position<u32>(unsafe_address(wb));
            u64 h1 = min_clause_hash(unsafe_address(wb + size_of<address>()), 3);
            u64 h2 = when_tag == 0 ? 0x243f6a8885a308d3u64
                : min_clause_hash(unsafe_address(wb + size_of<address>() * 2u64), 3);
            u64 tag = u64(op_tag) | (u64(when_tag) << 63u64);
            h = min_mix64(tag ^ min_mix64(h1 ^ 0x9e3779b97f4a7c15u64) ^ min_mix64(h2 ^ 0x517cc1b727220a95u64));
        } else {
            MinWrite w = unsafe_position<MinWrite>(relation_cell(meta, id, size_of<MinWrite>()));
            u64 wb = address_bits(w.raw) + 40u64;
            u64 h1 = min_clause_hash(unsafe_address(wb), 3);
            u64 h2 = min_clause_hash(unsafe_address(wb + size_of<address>()), 3);
            u64 tag = u64(w.has_fields) | (u64(w.field_count) << 8u64);
            h = min_mix64(tag ^ min_mix64(h1 ^ 0x9e3779b97f4a7c15u64) ^ min_mix64(h2 ^ 0x517cc1b727220a95u64));
        }
        unsafe_position<MinHashItem>(relation_cell(hash_items, non_trivial, size_of<MinHashItem>())) = MinHashItem(id, h);
        non_trivial += 1u64;
        i += 1u64;
    }

    if (non_trivial == 0u64) { return; }
    min_sort_hash_items(hash_items, hash_scratch, non_trivial);

    usize next_shape = part == 0 ? 1u64 : 0u64;
    usize run_start = 0u64;
    while (run_start < non_trivial) {
        u64 h = unsafe_position<MinHashItem>(relation_cell(hash_items, run_start, size_of<MinHashItem>())).hash;
        usize run_end = run_start + 1u64;
        while (run_end < non_trivial
            && unsafe_position<MinHashItem>(relation_cell(hash_items, run_end, size_of<MinHashItem>())).hash == h)
        {
            run_end += 1u64;
        }
        usize run_len = run_end - run_start;
        if (run_len == 1u64) {
            usize id = unsafe_position<MinHashItem>(relation_cell(hash_items, run_start, size_of<MinHashItem>())).item;
            if (part == 0) {
                unsafe_position<usize>(relation_cell(out_seed_class, id, size_of<usize>())) = next_shape;
            } else if (part == 1) {
                unsafe_position<MinEdge>(relation_cell(meta, id, size_of<MinEdge>())).shape = next_shape;
            } else {
                unsafe_position<MinWrite>(relation_cell(meta, id, size_of<MinWrite>())).shape = next_shape;
            }
            next_shape += 1u64;
        } else {
            usize k = 0u64;
            while (k < run_len) {
                unsafe_position<usize>(relation_cell(bucket_ids, k, size_of<usize>())) =
                    unsafe_position<MinHashItem>(relation_cell(hash_items, run_start + k, size_of<MinHashItem>())).item;
                k += 1u64;
            }
            usize first_id = unsafe_position<usize>(bucket_ids);
            bool all_equal = true;
            k = 1u64;
            while (k < run_len) {
                usize other_id = unsafe_position<usize>(relation_cell(bucket_ids, k, size_of<usize>()));
                if (min_compare_part(src_store, part, meta, first_id, other_id, host.compare) != i32(0)) {
                    all_equal = false;
                    break;
                }
                k += 1u64;
            }
            if (all_equal) {
                k = 0u64;
                while (k < run_len) {
                    usize cur_id = unsafe_position<usize>(relation_cell(bucket_ids, k, size_of<usize>()));
                    if (part == 0) {
                        unsafe_position<usize>(relation_cell(out_seed_class, cur_id, size_of<usize>())) = next_shape;
                    } else if (part == 1) {
                        unsafe_position<MinEdge>(relation_cell(meta, cur_id, size_of<MinEdge>())).shape = next_shape;
                    } else {
                        unsafe_position<MinWrite>(relation_cell(meta, cur_id, size_of<MinWrite>())).shape = next_shape;
                    }
                    k += 1u64;
                }
            } else {
                min_sort_part(bucket_ids, bucket_scratch, run_len, src_store, part, meta, host.compare);
                k = 0u64;
                while (k < run_len) {
                    usize cur_id = unsafe_position<usize>(relation_cell(bucket_ids, k, size_of<usize>()));
                    if (k > 0u64) {
                        usize prev_id = unsafe_position<usize>(relation_cell(bucket_ids, k - 1u64, size_of<usize>()));
                        if (min_compare_part(src_store, part, meta, prev_id, cur_id, host.compare) != i32(0)) {
                            next_shape += 1u64;
                        }
                    }
                    if (part == 0) {
                        unsafe_position<usize>(relation_cell(out_seed_class, cur_id, size_of<usize>())) = next_shape;
                    } else if (part == 1) {
                        unsafe_position<MinEdge>(relation_cell(meta, cur_id, size_of<MinEdge>())).shape = next_shape;
                    } else {
                        unsafe_position<MinWrite>(relation_cell(meta, cur_id, size_of<MinWrite>())).shape = next_shape;
                    }
                    k += 1u64;
                }
            }
            next_shape += 1u64;
        }
        run_start = run_end;
    }
}

void min_sort_part(address items, address scratch, usize count, address graph, u32 part, address meta,
    cfn<i32,address,u32,usize,usize,usize,usize> compare) on cpu
    requires nonzero(compare)
{
    if (count <= 1u64) { return; }
    usize width = 1u64;
    address src = items;
    address dst = scratch;
    while (width < count) {
        usize left = 0u64;
        while (left < count) {
            usize mid = left + width;
            if (mid > count) { mid = count; }
            usize end = mid + width;
            if (end > count) { end = count; }
            usize i = left;
            usize j = mid;
            usize out = left;
            while (i < mid && j < end) {
                usize a = unsafe_position<usize>(relation_cell(src, i, size_of<usize>()));
                usize b = unsafe_position<usize>(relation_cell(src, j, size_of<usize>()));
                if (min_compare_part(graph, part, meta, a, b, compare) <= i32(0)) {
                    unsafe_position<usize>(relation_cell(dst, out, size_of<usize>())) = a;
                    i += 1u64;
                } else {
                    unsafe_position<usize>(relation_cell(dst, out, size_of<usize>())) = b;
                    j += 1u64;
                }
                out += 1u64;
            }
            while (i < mid) {
                unsafe_position<usize>(relation_cell(dst, out, size_of<usize>())) =
                    unsafe_position<usize>(relation_cell(src, i, size_of<usize>()));
                i += 1u64;
                out += 1u64;
            }
            while (j < end) {
                unsafe_position<usize>(relation_cell(dst, out, size_of<usize>())) =
                    unsafe_position<usize>(relation_cell(src, j, size_of<usize>()));
                j += 1u64;
                out += 1u64;
            }
            left = end;
        }
        address tmp = src;
        src = dst;
        dst = tmp;
        width *= 2u64;
    }
    if (src != items) {
        copy_bytes(items, src, u64(count) * size_of<usize>());
    }
}

usize min_partition_spans(address spans, address scratch, usize count, address words,
    address order_ids, address out_class, address bucket_tmp, address canon_tmp) on cpu
{
    if (count == 0u64) { return 0u64; }
    min_sort_spans(spans, scratch, count, words);
    usize bucket = 0u64;
    MinSpan prev = unsafe_position<MinSpan>(spans);
    unsafe_position<usize>(relation_cell(bucket_tmp, prev.item, size_of<usize>())) = 0u64;
    usize i = 1u64;
    while (i < count) {
        MinSpan cur = unsafe_position<MinSpan>(relation_cell(spans, i, size_of<MinSpan>()));
        if (min_compare_spans(words, prev, cur) != i32(0)) {
            bucket += 1u64;
            prev = cur;
        }
        unsafe_position<usize>(relation_cell(bucket_tmp, cur.item, size_of<usize>())) = bucket;
        i += 1u64;
    }
    usize bucket_count = bucket + 1u64;
    zero_bytes(canon_tmp, u64(bucket_count) * size_of<usize>());
    usize next_class = 0u64;
    i = 0u64;
    while (i < count) {
        usize id = unsafe_position<usize>(relation_cell(order_ids, i, size_of<usize>()));
        usize b = unsafe_position<usize>(relation_cell(bucket_tmp, id, size_of<usize>()));
        address slot = relation_cell(canon_tmp, b, size_of<usize>());
        usize mapped = unsafe_position<usize>(slot);
        if (mapped == 0u64) {
            next_class += 1u64;
            mapped = next_class;
            unsafe_position<usize>(slot) = mapped;
        }
        unsafe_position<usize>(relation_cell(out_class, id, size_of<usize>())) = mapped - 1u64;
        i += 1u64;
    }
    return next_class;
}

void min_push_edge_tuples(MinNodeMeta nm, address edges, address caps,
    address node_class, address frame_class, inout MinBuf edge_words, inout MinBuf edge_spans) on cpu
{
    edge_words.count = 0u64;
    edge_spans.count = 0u64;
    usize k = 0u64;
    while (k < nm.edge_count) {
        MinEdge e = unsafe_position<MinEdge>(relation_cell(edges, nm.edge_start + k, size_of<MinEdge>()));
        usize estart = edge_words.count;
        min_buf_push_word(edge_words, e.shape);
        min_buf_push_word(edge_words, unsafe_position<usize>(relation_cell(node_class, e.from, size_of<usize>())));
        usize fc = e.frame == WALK_END ? WALK_END
            : unsafe_position<usize>(relation_cell(frame_class, e.frame, size_of<usize>()));
        min_buf_push_word(edge_words, fc);
        min_buf_push_word(edge_words, e.cap_count);
        usize ci = 0u64;
        while (ci < e.cap_count) {
            ReadCapture cap = unsafe_position<ReadCapture>(relation_cell(caps, e.cap_start + ci, size_of<ReadCapture>()));
            usize cp = cap.position == WALK_END ? WALK_END
                : unsafe_position<usize>(relation_cell(node_class, cap.position, size_of<usize>()));
            usize cv = cap.value == WALK_END ? WALK_END
                : unsafe_position<usize>(relation_cell(node_class, cap.value, size_of<usize>()));
            min_buf_push_word(edge_words, cp);
            min_buf_push_word(edge_words, cv);
            ci += 1u64;
        }
        usize elen = edge_words.count - estart;
        u64 eh = min_hash_words(edge_words.data, estart, elen);
        min_buf_push_span(edge_spans, MinSpan(k, estart, elen, eh));
        k += 1u64;
    }
}

bool min_build_node_spans(address active_nodes, usize an, address nodes_meta, address edges, address caps,
    address node_class, address frame_class, inout MinBuf node_words, address node_spans,
    inout MinBuf edge_words, inout MinBuf edge_spans, inout MinBuf edge_scratch) on cpu
{
    node_words.count = 0u64;
    bool any_dup = false;
    usize i = 0u64;
    while (i < an) {
        usize u = unsafe_position<usize>(relation_cell(active_nodes, i, size_of<usize>()));
        MinNodeMeta nm = unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, u, size_of<MinNodeMeta>()));
        min_push_edge_tuples(nm, edges, caps, node_class, frame_class, edge_words, edge_spans);
        if (nm.edge_count > 1u64) {
            min_buf_reserve(edge_scratch, nm.edge_count, size_of<MinSpan>());
            min_sort_spans(edge_spans.data, edge_scratch.data, nm.edge_count, edge_words.data);
        }
        usize nstart = node_words.count;
        min_buf_push_word(node_words, unsafe_position<usize>(relation_cell(node_class, u, size_of<usize>())));
        usize k = 0u64;
        while (k < nm.edge_count) {
            MinSpan cur = unsafe_position<MinSpan>(relation_cell(edge_spans.data, k, size_of<MinSpan>()));
            bool duplicate = false;
            if (k > 0u64) {
                MinSpan prev = unsafe_position<MinSpan>(relation_cell(edge_spans.data, k - 1u64, size_of<MinSpan>()));
                if (min_compare_spans(edge_words.data, prev, cur) == i32(0)) {
                    duplicate = true;
                    any_dup = true;
                }
            }
            if (!duplicate) {
                usize wi = 0u64;
                while (wi < cur.count) {
                    min_buf_push_word(node_words,
                        unsafe_position<usize>(relation_cell(edge_words.data, cur.start + wi, size_of<usize>())));
                    wi += 1u64;
                }
            }
            k += 1u64;
        }
        usize nlen = node_words.count - nstart;
        u64 nh = min_hash_words(node_words.data, nstart, nlen);
        unsafe_position<MinSpan>(relation_cell(node_spans, i, size_of<MinSpan>())) = MinSpan(u, nstart, nlen, nh);
        i += 1u64;
    }
    return any_dup;
}

void min_build_frame_spans(address active_frames, usize af, address frames_meta, address writes, address fields,
    address node_class, address frame_class, inout MinBuf frame_words, address frame_spans) on cpu
{
    frame_words.count = 0u64;
    usize i = 0u64;
    while (i < af) {
        usize fr = unsafe_position<usize>(relation_cell(active_frames, i, size_of<usize>()));
        MinFrameMeta fm = unsafe_position<MinFrameMeta>(relation_cell(frames_meta, fr, size_of<MinFrameMeta>()));
        usize fstart = frame_words.count;
        min_buf_push_word(frame_words, unsafe_position<usize>(relation_cell(frame_class, fr, size_of<usize>())));
        usize pc = fm.parent == WALK_END ? WALK_END
            : unsafe_position<usize>(relation_cell(frame_class, fm.parent, size_of<usize>()));
        min_buf_push_word(frame_words, pc);
        min_buf_push_word(frame_words, fm.write_count);
        usize wi = 0u64;
        while (wi < fm.write_count) {
            MinWrite w = unsafe_position<MinWrite>(relation_cell(writes, fm.write_start + wi, size_of<MinWrite>()));
            min_buf_push_word(frame_words, w.shape);
            min_buf_push_word(frame_words, unsafe_position<usize>(relation_cell(node_class, w.target, size_of<usize>())));
            min_buf_push_word(frame_words, w.field_count);
            usize fi = 0u64;
            while (fi < w.field_count) {
                usize fn_id = unsafe_position<usize>(relation_cell(fields, w.field_start + fi, size_of<usize>()));
                min_buf_push_word(frame_words, unsafe_position<usize>(relation_cell(node_class, fn_id, size_of<usize>())));
                fi += 1u64;
            }
            wi += 1u64;
        }
        usize flen = frame_words.count - fstart;
        u64 fh = min_hash_words(frame_words.data, fstart, flen);
        unsafe_position<MinSpan>(relation_cell(frame_spans, i, size_of<MinSpan>())) = MinSpan(fr, fstart, flen, fh);
        i += 1u64;
    }
}

void min_mark_reachable(usize cur_root, address nodes_meta, address frames_meta,
    address edges, address caps, address writes, address fields, address queue) on cpu
{
    usize head = 0u64;
    usize tail = 0u64;
    unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, cur_root, size_of<MinNodeMeta>())).active = 1;
    unsafe_position<usize>(relation_cell(queue, tail, size_of<usize>())) = cur_root;
    tail += 1u64;

    while (head < tail) {
        usize u = unsafe_position<usize>(relation_cell(queue, head, size_of<usize>()));
        head += 1u64;
        MinNodeMeta nm = unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, u, size_of<MinNodeMeta>()));
        usize k = 0u64;
        while (k < nm.edge_count) {
            MinEdge e = unsafe_position<MinEdge>(relation_cell(edges, nm.edge_start + k, size_of<MinEdge>()));
            if (unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, e.from, size_of<MinNodeMeta>())).active == 0) {
                unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, e.from, size_of<MinNodeMeta>())).active = 1;
                unsafe_position<usize>(relation_cell(queue, tail, size_of<usize>())) = e.from;
                tail += 1u64;
            }
            usize ci = 0u64;
            while (ci < e.cap_count) {
                ReadCapture cap = unsafe_position<ReadCapture>(relation_cell(caps, e.cap_start + ci, size_of<ReadCapture>()));
                if (cap.position != WALK_END
                    && unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, cap.position, size_of<MinNodeMeta>())).active == 0)
                {
                    unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, cap.position, size_of<MinNodeMeta>())).active = 1;
                    unsafe_position<usize>(relation_cell(queue, tail, size_of<usize>())) = cap.position;
                    tail += 1u64;
                }
                if (cap.value != WALK_END
                    && unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, cap.value, size_of<MinNodeMeta>())).active == 0)
                {
                    unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, cap.value, size_of<MinNodeMeta>())).active = 1;
                    unsafe_position<usize>(relation_cell(queue, tail, size_of<usize>())) = cap.value;
                    tail += 1u64;
                }
                ci += 1u64;
            }
            usize fr = e.frame;
            while (fr != WALK_END) {
                address fslot = relation_cell(frames_meta, fr, size_of<MinFrameMeta>());
                if (unsafe_position<MinFrameMeta>(fslot).active != 0) { break; }
                unsafe_position<MinFrameMeta>(fslot).active = 1;
                MinFrameMeta fm = unsafe_position<MinFrameMeta>(fslot);
                usize wi = 0u64;
                while (wi < fm.write_count) {
                    MinWrite w = unsafe_position<MinWrite>(relation_cell(writes, fm.write_start + wi, size_of<MinWrite>()));
                    if (unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, w.target, size_of<MinNodeMeta>())).active == 0) {
                        unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, w.target, size_of<MinNodeMeta>())).active = 1;
                        unsafe_position<usize>(relation_cell(queue, tail, size_of<usize>())) = w.target;
                        tail += 1u64;
                    }
                    usize fi = 0u64;
                    while (fi < w.field_count) {
                        usize fn_id = unsafe_position<usize>(relation_cell(fields, w.field_start + fi, size_of<usize>()));
                        if (unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, fn_id, size_of<MinNodeMeta>())).active == 0) {
                            unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, fn_id, size_of<MinNodeMeta>())).active = 1;
                            unsafe_position<usize>(relation_cell(queue, tail, size_of<usize>())) = fn_id;
                            tail += 1u64;
                        }
                        fi += 1u64;
                    }
                    wi += 1u64;
                }
                fr = fm.parent;
            }
            k += 1u64;
        }
    }
}

void min_emit_nodes(address src_store, address dst_store, RelationLayout layout,
    usize n_classes, address node_rep, address nodes_meta, address edges, address caps,
    address node_class, address frame_class, address node_indices,
    inout MinBuf edge_words, inout MinBuf edge_spans, inout MinBuf edge_scratch, inout MinBuf keep_buf,
    RelationMinimizeHost host) on cpu
    requires nonzero(host.copy_seed) requires nonzero(host.copy_edge)
{
    unsafe_position<RelationStore>(dst_store) = RelationStore(address(), address(), 0u64, 0u64, 0u64, address(), 0u64, 0u64);
    if (n_classes == 0u64) { return; }
    relation_store_reserve_nodes(dst_store, n_classes, layout.seed_stride);
    unsafe_position<RelationStore>(dst_store).node_count = n_classes;
    usize c = 0u64;
    while (c < n_classes) {
        usize rep = unsafe_position<usize>(relation_cell(node_rep, c, size_of<usize>()));
        MinNodeMeta nm = unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, rep, size_of<MinNodeMeta>()));
        usize kept = nm.edge_count;
        if (nm.edge_count > 1u64) {
            min_push_edge_tuples(nm, edges, caps, node_class, frame_class, edge_words, edge_spans);
            min_buf_reserve(edge_scratch, nm.edge_count, size_of<MinSpan>());
            min_sort_spans(edge_spans.data, edge_scratch.data, nm.edge_count, edge_words.data);
            min_buf_reserve(keep_buf, nm.edge_count, 1u64);
            zero_bytes(keep_buf.data, u64(nm.edge_count));
            kept = 0u64;
            usize k = 0u64;
            while (k < nm.edge_count) {
                MinSpan cur = unsafe_position<MinSpan>(relation_cell(edge_spans.data, k, size_of<MinSpan>()));
                bool unique = k == 0u64;
                if (!unique) {
                    MinSpan prev = unsafe_position<MinSpan>(relation_cell(edge_spans.data, k - 1u64, size_of<MinSpan>()));
                    unique = min_compare_spans(edge_words.data, prev, cur) != i32(0);
                }
                if (unique) {
                    unsafe_position<u8>(relation_cell(keep_buf.data, cur.item, 1u64)) = u8(1);
                    kept += 1u64;
                }
                k += 1u64;
            }
        }
        host.copy_seed(relation_store_seed_slot(dst_store, c, layout.seed_stride),
            relation_store_seed_slot(src_store, rep, layout.seed_stride));
        address dst_edges = address();
        if (kept > 0u64) {
            dst_edges = alloc_bytes(u64(kept) * u64(layout.edge_stride));
            WalkSlice orig_edges = relation_store_edges_slice(src_store, rep);
            usize out_e = 0u64;
            usize k = 0u64;
            while (k < nm.edge_count) {
                if (nm.edge_count <= 1u64 || unsafe_position<u8>(relation_cell(keep_buf.data, k, 1u64)) != u8(0)) {
                    MinEdge e = unsafe_position<MinEdge>(relation_cell(edges, nm.edge_start + k, size_of<MinEdge>()));
                    usize dst_from = unsafe_position<usize>(relation_cell(node_class, e.from, size_of<usize>()));
                    usize dst_frame = e.frame == WALK_END ? WALK_END
                        : unsafe_position<usize>(relation_cell(frame_class, e.frame, size_of<usize>()));
                    host.copy_edge(relation_cell(dst_edges, out_e, u64(layout.edge_stride)),
                        relation_cell(orig_edges.data, e.edge_idx, u64(layout.edge_stride)),
                        dst_from, dst_frame, CaptureRemap(node_indices, 0u64));
                    out_e += 1u64;
                }
                k += 1u64;
            }
        }
        unsafe_position<RelationNode>(relation_store_node_slot(dst_store, c)) =
            RelationNode(dst_edges, kept, kept, nm.is_var, 0);
        if (nm.is_var != 0) {
            unsafe_position<RelationStore>(dst_store).var_count += 1u64;
        }
        c += 1u64;
    }
}

void min_emit_frames(address src_store, address dst_store,
    usize f_classes, address frame_rep, address frames_meta, address writes,
    address node_class, address frame_class, address node_indices) on cpu
{
    if (f_classes == 0u64) { return; }
    relation_store_reserve_frames(dst_store, f_classes);
    usize c = 0u64;
    while (c < f_classes) {
        usize rep = unsafe_position<usize>(relation_cell(frame_rep, c, size_of<usize>()));
        MinFrameMeta fm = unsafe_position<MinFrameMeta>(relation_cell(frames_meta, rep, size_of<MinFrameMeta>()));
        usize dst_parent = fm.parent == WALK_END ? WALK_END
            : unsafe_position<usize>(relation_cell(frame_class, fm.parent, size_of<usize>()));
        usize dst_fid = relation_store_push_frame(dst_store, dst_parent, fm.write_count);
        usize wi = 0u64;
        while (wi < fm.write_count) {
            MinWrite w = unsafe_position<MinWrite>(relation_cell(writes, fm.write_start + wi, size_of<MinWrite>()));
            usize dst_target = unsafe_position<usize>(relation_cell(node_class, w.target, size_of<usize>()));
            RelationWrite sw = unsafe_position<RelationWrite>(w.raw);
            relation_store_alloc_write_copy(dst_store, dst_fid, w.raw, dst_target, node_indices, 0u64, 0);
            clause_retain(sw.when_false);
            clause_retain(sw.when_true);
            wi += 1u64;
        }
        c += 1u64;
    }
}

void min_compress_forward(address forward, usize count, bool allow_end, address state, address stack) on cpu {
    usize z = 0u64;
    while (z < count) {
        unsafe_position<usize>(relation_cell(state, z, size_of<usize>())) = 0u64;
        z += 1u64;
    }
    usize i = 0u64;
    while (i < count) {
        if (unsafe_position<usize>(relation_cell(state, i, size_of<usize>())) == 2u64) {
            i += 1u64;
            continue;
        }
        usize sp = 0u64;
        usize cur = i;
        usize target = cur;
        while (true) {
            if (allow_end && cur == WALK_END) {
                target = WALK_END;
                break;
            }
            usize st = unsafe_position<usize>(relation_cell(state, cur, size_of<usize>()));
            if (st == 2u64) {
                target = unsafe_position<usize>(relation_cell(forward, cur, size_of<usize>()));
                break;
            }
            if (st == 1u64) {
                target = cur;
                break;
            }
            unsafe_position<usize>(relation_cell(state, cur, size_of<usize>())) = 1u64;
            unsafe_position<usize>(relation_cell(stack, sp, size_of<usize>())) = cur;
            sp += 1u64;
            usize next = unsafe_position<usize>(relation_cell(forward, cur, size_of<usize>()));
            if (next == cur) {
                target = cur;
                break;
            }
            cur = next;
        }
        while (sp > 0u64) {
            sp -= 1u64;
            usize u = unsafe_position<usize>(relation_cell(stack, sp, size_of<usize>()));
            unsafe_position<usize>(relation_cell(forward, u, size_of<usize>())) = target;
            unsafe_position<usize>(relation_cell(state, u, size_of<usize>())) = 2u64;
        }
        i += 1u64;
    }
}

extern "C" usize minimize_relation(address src_store, address dst_store, address inputs_ctx,
    usize root, RelationLayout layout, RelationMinimizeHost host) on cpu
    requires nonzero(host.edge) requires nonzero(host.compare)
    requires nonzero(host.copy_seed) requires nonzero(host.copy_edge)
    requires nonzero(host.remap_inputs)
{
    RelationStore src = unsafe_position<RelationStore>(src_store);
    if (src.node_count == 0u64) { return WALK_END; }

    usize n = src.node_count;
    usize f = src.frame_count;
    usize max_lim = n > f ? n : f;
    u64 off_nm = 0u64;
    u64 off_fm = off_nm + u64(n) * size_of<MinNodeMeta>();
    u64 off_fw = off_fm + u64(f) * size_of<MinFrameMeta>();
    u64 off_ffw = off_fw + u64(n) * size_of<usize>();
    u64 off_q = off_ffw + u64(f) * size_of<usize>();
    u64 off_an = off_q + u64(n) * size_of<usize>();
    u64 off_af = off_an + u64(n) * size_of<usize>();
    u64 off_sc = off_af + u64(f) * size_of<usize>();
    u64 off_nc = off_sc + u64(n) * size_of<usize>();
    u64 off_nnc = off_nc + u64(n) * size_of<usize>();
    u64 off_fc = off_nnc + u64(n) * size_of<usize>();
    u64 off_nfc = off_fc + u64(f) * size_of<usize>();
    u64 off_sp = off_nfc + u64(f) * size_of<usize>();
    u64 off_sps = off_sp + u64(max_lim) * size_of<MinSpan>();
    u64 off_bk = off_sps + u64(max_lim) * size_of<MinSpan>();
    u64 off_cn = off_bk + u64(max_lim) * size_of<usize>();
    u64 off_nr = off_cn + u64(max_lim) * size_of<usize>();
    u64 off_fr = off_nr + u64(n) * size_of<usize>();
    u64 off_ni = off_fr + u64(f) * size_of<usize>();
    u64 slab_bytes = off_ni + u64(n) * size_of<usize>();

    address slab = alloc_zeroed(slab_bytes);
    u64 sb = address_bits(slab);
    address nodes_meta = unsafe_address(sb + off_nm);
    address frames_meta = unsafe_address(sb + off_fm);
    address forward = unsafe_address(sb + off_fw);
    address frame_forward = unsafe_address(sb + off_ffw);
    address queue = unsafe_address(sb + off_q);
    address active_nodes = unsafe_address(sb + off_an);
    address active_frames = unsafe_address(sb + off_af);
    address seed_class = unsafe_address(sb + off_sc);
    address node_class = unsafe_address(sb + off_nc);
    address next_node_class = unsafe_address(sb + off_nnc);
    address frame_class = unsafe_address(sb + off_fc);
    address next_frame_class = unsafe_address(sb + off_nfc);
    address spans = unsafe_address(sb + off_sp);
    address span_scratch = unsafe_address(sb + off_sps);
    address bucket_tmp = unsafe_address(sb + off_bk);
    address canon_tmp = unsafe_address(sb + off_cn);
    address node_rep = unsafe_address(sb + off_nr);
    address frame_rep = unsafe_address(sb + off_fr);
    address node_indices = unsafe_address(sb + off_ni);
    MinBuf edges = MinBuf(address(), 0u64, 0u64);
    MinBuf caps = MinBuf(address(), 0u64, 0u64);
    MinBuf writes = MinBuf(address(), 0u64, 0u64);
    MinBuf fields = MinBuf(address(), 0u64, 0u64);

    // Phase A: snapshot topology and identify unconditional Op::Identity forwarders & empty frames.
    usize id = 0u64;
    while (id < n) {
        u32 is_var = relation_store_is_var(src_store, id);
        WalkSlice es = relation_store_edges_slice(src_store, id);
        unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, id, size_of<MinNodeMeta>())) =
            MinNodeMeta(edges.count, es.count, is_var, 0);
        usize dst = id;
        if (is_var == 0 && es.count == 1u64) {
            address seeds = relation_store_seed_slot(src_store, id, layout.seed_stride);
            if (min_borrow_empty(seeds) && min_edge_unconditional_identity(es.data, layout)) {
                WalkEdge fe = host.edge(es.data, 0u64);
                if (fe.source != WALK_END && fe.source != id) { dst = fe.source; }
            }
        }
        unsafe_position<usize>(relation_cell(forward, id, size_of<usize>())) = dst;

        usize ei = 0u64;
        while (ei < es.count) {
            WalkEdge e = host.edge(es.data, ei);
            usize cap_start = caps.count;
            if (e.captures.count != 0u64) {
                min_buf_reserve(caps, caps.count + e.captures.count, size_of<ReadCapture>());
                copy_bytes(relation_cell(caps.data, caps.count, size_of<ReadCapture>()),
                    e.captures.data, u64(e.captures.count) * size_of<ReadCapture>());
                caps.count += e.captures.count;
            }
            min_buf_reserve(edges, edges.count + 1u64, size_of<MinEdge>());
            address raw_edge = relation_cell(es.data, ei, layout.edge_stride);
            unsafe_position<MinEdge>(relation_cell(edges.data, edges.count, size_of<MinEdge>())) =
                MinEdge(e.source, e.frame, cap_start, e.captures.count, id, ei, 0u64, raw_edge);
            edges.count += 1u64;
            ei += 1u64;
        }
        id += 1u64;
    }
    min_compress_forward(forward, n, false, bucket_tmp, canon_tmp);

    usize fid = 0u64;
    while (fid < f) {
        WalkFrame fr = relation_store_frame_walk(src_store, fid);
        unsafe_position<MinFrameMeta>(relation_cell(frames_meta, fid, size_of<MinFrameMeta>())) =
            MinFrameMeta(fr.parent, writes.count, fr.writes.count, 0, 0);
        unsafe_position<usize>(relation_cell(frame_forward, fid, size_of<usize>())) =
            fr.writes.count == 0u64 ? fr.parent : fid;
        usize wi = 0u64;
        while (wi < fr.writes.count) {
            address raw_write = relation_cell(fr.writes.data, wi, size_of<RelationWrite>());
            RelationWrite rw = unsafe_position<RelationWrite>(raw_write);
            usize fstart = fields.count;
            usize fcount = rw.has_fields != 0 ? rw.field_count : 0u64;
            usize fi = 0u64;
            while (fi < fcount) {
                usize fn_id = relation_store_field_walk(rw.fields, fi);
                min_buf_push_word(fields, unsafe_position<usize>(relation_cell(forward, fn_id, size_of<usize>())));
                fi += 1u64;
            }
            usize wt = unsafe_position<usize>(relation_cell(forward, rw.target, size_of<usize>()));
            min_buf_reserve(writes, writes.count + 1u64, size_of<MinWrite>());
            unsafe_position<MinWrite>(relation_cell(writes.data, writes.count, size_of<MinWrite>())) =
                MinWrite(wt, fstart, fcount, fid, wi, 0u64, raw_write, rw.has_fields, 0);
            writes.count += 1u64;
            wi += 1u64;
        }
        fid += 1u64;
    }
    min_compress_forward(frame_forward, f, true, bucket_tmp, canon_tmp);

    usize cur_root = unsafe_position<usize>(relation_cell(forward, root, size_of<usize>()));
    usize ei = 0u64;
    while (ei < edges.count) {
        address eslot = relation_cell(edges.data, ei, size_of<MinEdge>());
        MinEdge e = unsafe_position<MinEdge>(eslot);
        e.from = unsafe_position<usize>(relation_cell(forward, e.from, size_of<usize>()));
        if (e.frame != WALK_END) {
            e.frame = unsafe_position<usize>(relation_cell(frame_forward, e.frame, size_of<usize>()));
        }
        unsafe_position<MinEdge>(eslot) = e;
        ei += 1u64;
    }
    usize ci = 0u64;
    while (ci < caps.count) {
        address cslot = relation_cell(caps.data, ci, size_of<ReadCapture>());
        ReadCapture cap = unsafe_position<ReadCapture>(cslot);
        if (cap.position != WALK_END) {
            cap.position = unsafe_position<usize>(relation_cell(forward, cap.position, size_of<usize>()));
        }
        if (cap.value != WALK_END) {
            cap.value = unsafe_position<usize>(relation_cell(forward, cap.value, size_of<usize>()));
        }
        unsafe_position<ReadCapture>(cslot) = cap;
        ci += 1u64;
    }
    fid = 0u64;
    while (fid < f) {
        address fslot = relation_cell(frames_meta, fid, size_of<MinFrameMeta>());
        usize p = unsafe_position<MinFrameMeta>(fslot).parent;
        if (p != WALK_END) {
            unsafe_position<MinFrameMeta>(fslot).parent =
                unsafe_position<usize>(relation_cell(frame_forward, p, size_of<usize>()));
        }
        fid += 1u64;
    }

    // Reachability from redirected root.
    min_mark_reachable(cur_root, nodes_meta, frames_meta, edges.data, caps.data, writes.data, fields.data, queue);

    usize an = 0u64;
    MinBuf active_edges = MinBuf(address(), 0u64, 0u64);
    id = 0u64;
    while (id < n) {
        MinNodeMeta nm = unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, id, size_of<MinNodeMeta>()));
        if (nm.active != 0) {
            unsafe_position<usize>(relation_cell(active_nodes, an, size_of<usize>())) = id;
            an += 1u64;
            usize k = 0u64;
            while (k < nm.edge_count) {
                min_buf_push_word(active_edges, nm.edge_start + k);
                k += 1u64;
            }
        }
        id += 1u64;
    }

    usize af = 0u64;
    MinBuf active_writes = MinBuf(address(), 0u64, 0u64);
    fid = 0u64;
    while (fid < f) {
        MinFrameMeta fm = unsafe_position<MinFrameMeta>(relation_cell(frames_meta, fid, size_of<MinFrameMeta>()));
        if (fm.active != 0) {
            unsafe_position<usize>(relation_cell(active_frames, af, size_of<usize>())) = fid;
            af += 1u64;
            usize k = 0u64;
            while (k < fm.write_count) {
                min_buf_push_word(active_writes, fm.write_start + k);
                k += 1u64;
            }
        }
        fid += 1u64;
    }

    // Phase B: Round-0 immutable shape partitioning via deterministic hash bucketing + exact compare.
    usize max_items = an;
    if (active_edges.count > max_items) { max_items = active_edges.count; }
    if (active_writes.count > max_items) { max_items = active_writes.count; }
    address item_scratch = min_alloc_cells(max_items, size_of<usize>());
    address hash_items = min_alloc_cells(max_items, size_of<MinHashItem>());
    address hash_scratch = min_alloc_cells(max_items, size_of<MinHashItem>());
    address bucket_ids = min_alloc_cells(max_items, size_of<usize>());

    min_assign_part_shapes(src_store, 0, address(), active_nodes, an,
        hash_items, hash_scratch, bucket_ids, item_scratch, seed_class, layout, host);
    if (active_edges.count > 0u64) {
        min_assign_part_shapes(src_store, 1, edges.data, active_edges.data, active_edges.count,
            hash_items, hash_scratch, bucket_ids, item_scratch, seed_class, layout, host);
    }
    if (active_writes.count > 0u64) {
        min_assign_part_shapes(src_store, 2, writes.data, active_writes.data, active_writes.count,
            hash_items, hash_scratch, bucket_ids, item_scratch, seed_class, layout, host);
    }
    free_bytes(bucket_ids);
    free_bytes(hash_scratch);
    free_bytes(hash_items);
    usize i = 0u64;

    // Phase C: Pure-B bisimulation partition refinement.
    MinBuf words = MinBuf(address(), 0u64, 0u64);
    MinBuf edge_words = MinBuf(address(), 0u64, 0u64);
    MinBuf edge_spans = MinBuf(address(), 0u64, 0u64);
    MinBuf edge_scratch = MinBuf(address(), 0u64, 0u64);

    // Initial node partition by (is_var, seed_class).
    words.count = 0u64;
    i = 0u64;
    while (i < an) {
        usize u = unsafe_position<usize>(relation_cell(active_nodes, i, size_of<usize>()));
        usize wstart = words.count;
        min_buf_push_word(words, usize(unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, u, size_of<MinNodeMeta>())).is_var));
        min_buf_push_word(words, unsafe_position<usize>(relation_cell(seed_class, u, size_of<usize>())));
        u64 h = min_hash_words(words.data, wstart, 2u64);
        unsafe_position<MinSpan>(relation_cell(spans, i, size_of<MinSpan>())) = MinSpan(u, wstart, 2u64, h);
        i += 1u64;
    }
    usize n_classes = min_partition_spans(spans, span_scratch, an, words.data, active_nodes, node_class, bucket_tmp, canon_tmp);
    usize f_classes = af == 0u64 ? 0u64 : 1u64;
    bool any_dup_edge = false;

    while (true) {
        usize next_fc = 0u64;
        if (af > 0u64) {
            min_build_frame_spans(active_frames, af, frames_meta, writes.data, fields.data,
                node_class, frame_class, words, spans);
            next_fc = min_partition_spans(spans, span_scratch, af, words.data, active_frames,
                next_frame_class, bucket_tmp, canon_tmp);
        }
        any_dup_edge = min_build_node_spans(active_nodes, an, nodes_meta, edges.data, caps.data,
            node_class, next_frame_class, words, spans, edge_words, edge_spans, edge_scratch);
        usize next_nc = min_partition_spans(spans, span_scratch, an, words.data, active_nodes,
            next_node_class, bucket_tmp, canon_tmp);

        address tmp_n = node_class;
        node_class = next_node_class;
        next_node_class = tmp_n;
        address tmp_f = frame_class;
        frame_class = next_frame_class;
        next_frame_class = tmp_f;

        if (next_nc == n_classes && next_fc == f_classes) {
            break;
        }
        n_classes = next_nc;
        f_classes = next_fc;
    }

    // Phase D: zero-copy fast path if graph is already minimal; otherwise emit quotient graph.
    usize result_root = WALK_END;
    if (n_classes < n || f_classes < f || any_dup_edge) {
        zero_bytes(canon_tmp, u64(n_classes) * size_of<usize>());
        i = 0u64;
        while (i < an) {
            usize u = unsafe_position<usize>(relation_cell(active_nodes, i, size_of<usize>()));
            usize c = unsafe_position<usize>(relation_cell(node_class, u, size_of<usize>()));
            address seen = relation_cell(canon_tmp, c, size_of<usize>());
            if (unsafe_position<usize>(seen) == 0u64) {
                unsafe_position<usize>(seen) = 1u64;
                unsafe_position<usize>(relation_cell(node_rep, c, size_of<usize>())) = u;
            }
            i += 1u64;
        }

        if (f_classes > 0u64) {
            zero_bytes(canon_tmp, u64(f_classes) * size_of<usize>());
            i = 0u64;
            while (i < af) {
                usize fr = unsafe_position<usize>(relation_cell(active_frames, i, size_of<usize>()));
                usize c = unsafe_position<usize>(relation_cell(frame_class, fr, size_of<usize>()));
                address seen = relation_cell(canon_tmp, c, size_of<usize>());
                if (unsafe_position<usize>(seen) == 0u64) {
                    unsafe_position<usize>(seen) = 1u64;
                    unsafe_position<usize>(relation_cell(frame_rep, c, size_of<usize>())) = fr;
                }
                i += 1u64;
            }
        }

        id = 0u64;
        while (id < n) {
            usize t = unsafe_position<usize>(relation_cell(forward, id, size_of<usize>()));
            if (unsafe_position<MinNodeMeta>(relation_cell(nodes_meta, t, size_of<MinNodeMeta>())).active != 0) {
                unsafe_position<usize>(relation_cell(node_indices, id, size_of<usize>())) =
                    unsafe_position<usize>(relation_cell(node_class, t, size_of<usize>())) + 1u64;
            }
            id += 1u64;
        }

        MinBuf keep_buf = MinBuf(address(), 0u64, 0u64);
        min_emit_nodes(src_store, dst_store, layout, n_classes, node_rep, nodes_meta, edges.data, caps.data,
            node_class, frame_class, node_indices, edge_words, edge_spans, edge_scratch, keep_buf, host);
        min_emit_frames(src_store, dst_store, f_classes, frame_rep, frames_meta, writes.data,
            node_class, frame_class, node_indices);
        host.remap_inputs(inputs_ctx, node_indices, n, 0u64);
        result_root = unsafe_position<usize>(relation_cell(node_class, cur_root, size_of<usize>()));

        free_bytes(keep_buf.data);
    }

    free_bytes(item_scratch);
    free_bytes(edge_scratch.data);
    free_bytes(edge_spans.data);
    free_bytes(edge_words.data);
    free_bytes(words.data);
    free_bytes(active_writes.data);
    free_bytes(active_edges.data);
    free_bytes(fields.data);
    free_bytes(writes.data);
    free_bytes(caps.data);
    free_bytes(edges.data);
    free_bytes(slab);
    return result_root;
}
