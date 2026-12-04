use blanguage::compiler::GraphWork;
use std::{
    collections::{HashMap, HashSet},
    io,
    sync::Arc,
};

/// Address space of the packed device representation; independent of the
/// device's memory grant. Tables already present in this batch keep their
/// existing offsets.
#[derive(Clone, Copy, Default)]
pub(super) struct BatchExtent {
    tables: [u32; 5],
    capacity: [u32; 4],
    plans: u32,
    jobs: u32,
    widest: u32,
}

impl BatchExtent {
    pub(super) fn append(
        mut self,
        input: &GraphWork,
        lanes: std::num::NonZeroU32,
        shared: [bool; 2],
    ) -> Option<Self> {
        let included = [true, true, true, !shared[0], !shared[1]];
        for ((total, (count, _)), include) in
            self.tables.iter_mut().zip(&input.inputs).zip(included)
        {
            if include {
                *total = total.checked_add(*count)?;
            }
        }
        // The high bit is reserved for native inline fact tags.
        if self.tables[3] > 0x8000_0000 {
            return None;
        }
        for (total, count) in self.capacity.iter_mut().zip(input.capacity) {
            *total = total.checked_add(count)?;
        }
        self.capacity[3] = self.capacity[3].checked_add(input.outputs.len().try_into().ok()?)?;
        self.plans = self.plans.checked_add(input.plans.len().try_into().ok()?)?;
        self.jobs = self.jobs.checked_add(input.jobs.len().try_into().ok()?)?;
        self.widest = self.widest.checked_add(input.widest)?;
        self.capacity[1]
            .checked_add(self.capacity[2])?
            .checked_add(self.widest.checked_mul(2)?)?;
        // The two projection sides consume at most one invocation per three
        // class words. The packed layer derives its exact width from its jobs.
        self.widest
            .checked_mul(2)?
            .checked_mul(lanes.get())?
            .checked_add(self.capacity[1] / 3)?;
        Some(self)
    }
}

pub(super) fn planned_side_extent(
    graphs: &[[u32; 15]],
    nodes: &[[u32; 6]],
    layers: &[[u32; 2]],
    jobs: &[[u32; 2]],
    lanes: u32,
) -> io::Result<u32> {
    let invalid = || io::Error::other("condition job outside packed layer");
    let overflow = || io::Error::other("condition side dispatch extent");
    let mut maximum = 0u32;
    for &[start, count] in layers {
        let stop = start.checked_add(count).ok_or_else(overflow)?;
        let layer = jobs
            .get(start as usize..stop as usize)
            .ok_or_else(invalid)?;
        let mut width = 0u32;
        for &[graph, node] in layer {
            let graph = graphs.get(graph as usize).ok_or_else(invalid)?;
            let index = graph[1].checked_add(node).ok_or_else(overflow)?;
            let kind = nodes.get(index as usize).ok_or_else(invalid)?[2];
            let side = if kind == 3 { graph[4].max(1) } else { lanes };
            width = width
                .checked_add(side.checked_mul(2).ok_or_else(overflow)?)
                .ok_or_else(overflow)?;
        }
        maximum = maximum.max(width);
    }
    Ok(maximum)
}

#[derive(Default)]
pub(super) struct BatchTables([HashSet<(u32, *const Vec<u32>)>; 2]);

impl BatchTables {
    pub(super) fn reused(&self, input: &GraphWork) -> ([bool; 2], u64) {
        let reused = std::array::from_fn(|slot| {
            let (rows, table) = &input.inputs[slot + 3];
            self.0[slot].contains(&(*rows, Arc::as_ptr(table)))
        });
        // GraphWork reserves the table once on the device and once for its upload.
        let bytes = input.inputs[3..]
            .iter()
            .zip(reused)
            .map(
                |((_, table), shared)| {
                    if shared { 8 * table.len() as u64 } else { 0 }
                },
            )
            .sum();
        (reused, bytes)
    }

    pub(super) fn insert(&mut self, input: &GraphWork) {
        for (owners, (rows, table)) in self.0.iter_mut().zip(&input.inputs[3..]) {
            owners.insert((*rows, Arc::as_ptr(table)));
        }
    }
}

pub struct Work {
    pub input: [(u32, Vec<u32>); 8],
    pub capacity: [u32; 4],
    pub widest: u32,
    pub outputs: Vec<(usize, u32)>,
}

#[derive(Clone, Copy)]
pub struct ReplySpan {
    pub maximum: u32,
    pub nonzero_code_base: u32,
    pub nonzero_code_count: u32,
}

impl ReplySpan {
    pub fn restore(self, value: u32) -> io::Result<u32> {
        if value == 0 || (0x8000_0000..0x8000_000b).contains(&value) {
            return Ok(value);
        }
        match value.checked_sub(self.nonzero_code_base) {
            Some(local) if local != 0 && local <= self.nonzero_code_count => Ok(local),
            _ => Err(io::Error::other("returned fact code outside its request")),
        }
    }
}

type Consumers = Vec<Vec<(usize, usize)>>;

pub fn join(jobs: Vec<GraphWork>) -> io::Result<(Work, Vec<ReplySpan>, Consumers)> {
    let mut output = Work {
        input: std::array::from_fn(|_| (0, Vec::new())),
        capacity: [0; 4],
        widest: 0,
        outputs: Vec::new(),
    };
    let mut layers = Vec::<Vec<[u32; 2]>>::new();
    let mut replies = Vec::with_capacity(jobs.len());
    let overflow = || io::Error::other("GPU batch extent overflow");
    let add = |a: u32, b: u32| a.checked_add(b).ok_or_else(overflow);
    let representatives: Vec<_> = {
        let mut code_owners = HashMap::new();
        let mut root_owners = HashMap::new();
        let mut codes_by_value = HashMap::new();
        let mut roots_by_value = HashMap::new();
        let mut tables = HashMap::new();
        let mut queries = HashMap::new();
        jobs.iter()
            .enumerate()
            .map(|(index, job)| {
                let [graph, nodes, facts, codes, roots] = &job.inputs;
                let code = *code_owners
                    .entry((codes.0, Arc::as_ptr(&codes.1)))
                    .or_insert_with(|| *codes_by_value.entry(codes).or_insert(index));
                let root = *root_owners
                    .entry((roots.0, Arc::as_ptr(&roots.1)))
                    .or_insert_with(|| *roots_by_value.entry(roots).or_insert(index));
                let table = *tables
                    .entry((graph.1.get(4), nodes, facts, code))
                    .or_insert(index);
                let query = *queries
                    .entry((table, graph, root, job.capacity, &job.outputs))
                    .or_insert(index);
                (table, code, root, query)
            })
            .collect()
    };
    let mut shared_tables = Vec::<[u32; 4]>::with_capacity(jobs.len());
    let mut output_index = Vec::<usize>::with_capacity(jobs.len());
    let mut consumers = Consumers::new();
    let subsets = [15, 6, 7, 8, 1];
    for (index, (input, (representative, code, root, query))) in
        jobs.into_iter().zip(representatives).enumerate()
    {
        if query != index {
            let output = output_index[query];
            for slot in 0..input.outputs.len() {
                consumers[output + slot].push((index, slot));
            }
            output_index.push(output);
            shared_tables.push(shared_tables[query]);
            continue;
        }
        output_index.push(consumers.len());
        let [
            (graphs, graph),
            (nodes, topology),
            (atoms, facts),
            (codes, kinds),
            (roots, values),
        ] = input.inputs;
        let incoming = [graphs, nodes, atoms, codes, roots];
        for ((count, data), stride) in incoming
            .into_iter()
            .zip([&graph, &topology, &facts, &kinds, &values])
            .zip(subsets)
        {
            if usize::try_from(count)
                .ok()
                .and_then(|n| n.checked_mul(stride))
                != Some(data.len())
            {
                return Err(io::Error::other("GPU batch input shape mismatch"));
            }
        }
        if graphs != 1 || input.capacity[0] != 1 || codes == 0 {
            return Err(io::Error::other("expected one complete raw fact request"));
        }
        let fixed_equal = [0, 0, 0, 0, 0, u32::MAX, u32::MAX, u32::MAX];
        if kinds[..8] != fixed_equal {
            return Err(io::Error::other("wrong device equality fact code"));
        }
        if output.input[3].0 == 0 {
            output.input[3].0 = 1;
            output.input[3].1.extend(fixed_equal);
        }
        let nonzero_code_count = codes - 1;
        let nonzero_code_base = if code == index {
            let (count, rows) = &mut output.input[3];
            let start = *count - 1;
            *count = add(*count, nonzero_code_count)?;
            rows.extend_from_slice(&kinds[8..]);
            start
        } else {
            shared_tables[code][2]
        };
        let root_base = if root == index {
            let (count, rows) = &mut output.input[4];
            let start = *count;
            *count = add(*count, roots)?;
            rows.extend_from_slice(&values);
            start
        } else {
            shared_tables[root][3]
        };
        let [node_base, atom_base] = if representative == index {
            let base = [output.input[1].0, output.input[2].0];
            let mut topology = Arc::unwrap_or_clone(topology);
            let mut facts = Arc::unwrap_or_clone(facts);
            for fact in facts.as_chunks_mut::<7>().0 {
                if (0x8000_0000..0x8000_000b).contains(&fact[2]) {
                    continue;
                }
                if fact[2] >= codes {
                    return Err(io::Error::other("invalid request fact tag"));
                }
                if fact[2] != 0 {
                    fact[2] = add(fact[2], nonzero_code_base)?;
                }
                if fact[2] >= 0x8000_0000 {
                    return Err(io::Error::other("GPU batch fact tag index overflow"));
                }
            }
            for node in topology.as_chunks_mut::<6>().0 {
                node[3] = add(node[3], base[1])?;
            }
            for (slot, (count, mut data)) in output.input[1..3]
                .iter_mut()
                .zip([(nodes, topology), (atoms, facts)])
            {
                slot.0 = add(slot.0, count)?;
                slot.1.append(&mut data);
            }
            base
        } else {
            let [node, atom, ..] = shared_tables[representative];
            [node, atom]
        };
        shared_tables.push([node_base, atom_base, nonzero_code_base, root_base]);
        let mut graph = Arc::unwrap_or_clone(graph);
        graph[13] = add(graph[13], atom_base)?;
        let graph_id = output.input[0].0;
        graph[1] = add(graph[1], node_base)?;
        graph[3] = add(graph[3], root_base)?;
        graph[5] = add(graph[5], output.capacity[1])?;
        graph[6] = output.input[5].0;
        graph[7] = add(graph[7], output.capacity[1])?;
        graph[8] = add(graph[8], output.capacity[2])?;
        graph[10] = add(graph[10], output.capacity[2])?;
        for (slot, root) in input.outputs.into_iter().enumerate() {
            output.outputs.push((graph_id as usize, root));
            consumers.push(vec![(index, slot)]);
            replies.push(ReplySpan {
                maximum: graph[12],
                nonzero_code_base,
                nonzero_code_count,
            });
        }
        let plans = &mut output.input[5];
        plans.0 = add(
            plans.0,
            u32::try_from(input.plans.len()).map_err(io::Error::other)?,
        )?;
        plans.1.extend(input.plans.into_iter().flatten());
        layers.resize_with(layers.len().max(input.layers.len()), Vec::new);
        for (batch, [begin, count]) in layers.iter_mut().zip(input.layers) {
            let words = input
                .jobs
                .get(begin as usize..add(begin, count)? as usize)
                .ok_or_else(|| io::Error::other("GPU job range outside its graph"))?;
            batch.extend(words.iter().map(|&node| [graph_id, node]));
        }
        let target = &mut output.input[0];
        target.0 = add(target.0, graphs)?;
        target.1.append(&mut graph);
        for (total, added) in output.capacity.iter_mut().zip(input.capacity) {
            *total = add(*total, added)?;
        }
    }
    for jobs in layers {
        let (begin, count) = (
            output.input[7].0,
            u32::try_from(jobs.len()).map_err(io::Error::other)?,
        );
        output.widest = output.widest.max(count);
        output.input[6].0 = add(output.input[6].0, 1)?;
        output.input[6].1.extend([begin, count]);
        output.input[7].0 = add(begin, count)?;
        output.input[7].1.extend(jobs.into_iter().flatten());
    }
    Ok((output, replies, consumers))
}
