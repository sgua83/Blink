use super::graph_batch::planned_side_extent;
use crate::{
    Dataset, Result,
    vulkan::{Device, GpuProgram, Instance, Readback},
};
use blanguage::{ExecutableProgram, spirv::ProgramImage};
use std::{collections::BTreeMap, io, num::NonZeroU32};

pub type Image = ProgramImage<ExecutableProgram>;

const EXPORT_BINDING: usize = 17;
const SIDE_LANES_BINDING: usize = 18;

pub(super) struct Backend {
    device: Device,
    solver: GpuProgram,
    scan_lanes: NonZeroU32,
    step_limit: Option<NonZeroU32>,
    adapter: [u8; 16],
}

impl Backend {
    pub(super) fn open(
        image: &Image,
        adapter: [u8; 16],
        step_limit: Option<NonZeroU32>,
        scan_lanes: NonZeroU32,
    ) -> Result<Self> {
        let mut selected = None;
        for physical in Instance::new()?.physical_devices()? {
            if physical.device_uuid()? == adapter && selected.replace(physical).is_some() {
                return Err(io::Error::other("requested Vulkan adapter UUID is ambiguous").into());
            }
        }
        let physical =
            selected.ok_or_else(|| io::Error::other("requested Vulkan adapter UUID is absent"))?;
        let device = physical.for_program(image.program())?;
        let solver = device.load(image.clone())?;
        Ok(Self {
            device,
            solver,
            scan_lanes,
            step_limit,
            adapter,
        })
    }

    pub(super) fn available_bytes(&self) -> Option<u64> {
        let budget = self.device.memory_budget()?;
        budget
            .heaps
            .iter()
            .filter(|heap| heap.device_local)
            .map(|heap| heap.budget.min(heap.size).saturating_sub(heap.usage))
            .max()
    }

    pub(super) fn solve_outputs(
        &self,
        mut tables: [(u32, Vec<u32>); 8],
        capacity: [u32; 4],
        widest: u32,
        outputs: &[(usize, u32)],
        mut publish: impl FnMut(usize, Option<Vec<[u32; 7]>>) -> Result<()>,
    ) -> Result<()> {
        let [_, work_count, arena_count, _] = capacity;
        let [graphs, nodes, atoms, _, _, plans, layers, jobs] = &mut tables;
        let levels = layers.0;
        let job_count = jobs.0;
        let graphs = graphs.1.as_chunks::<15>().0;
        let graph_count = graphs.len();
        let nodes = nodes.1.as_chunks::<6>().0;
        let atoms = atoms.1.as_chunks::<7>().0;
        let plans = plans.1.as_chunks_mut::<7>().0;
        let mut starts = vec![u32::MAX; plans.len()];
        let mut ready = BTreeMap::<u32, OutputLayer>::new();
        let mut immediate = Vec::new();
        for (index, &(graph, root)) in outputs.iter().enumerate() {
            let row = graphs
                .get(graph)
                .filter(|row| root < row[2])
                .ok_or_else(|| io::Error::other("condition output outside graph"))?;
            let node = nodes
                .get((row[1] + root) as usize)
                .ok_or_else(|| io::Error::other("condition root outside graph"))?;
            match node[2] {
                0 => immediate.push((index, None)),
                1 | 4 => {
                    let start = node[3] as usize;
                    let rows = atoms
                        .get(start..start + node[4] as usize)
                        .ok_or_else(|| io::Error::other("condition input outside fact table"))?;
                    immediate.push((index, Some(rows.to_vec())));
                }
                _ => {
                    let slot = (row[6] + root) as usize;
                    let &[level, _, _, limit, ..] = plans.get(slot).ok_or_else(|| {
                        io::Error::other("condition root outside its device plan")
                    })?;
                    if level == 0 || level > levels {
                        return Err(
                            io::Error::other("condition root has no completion layer").into()
                        );
                    }
                    let layer = ready.entry(level).or_default();
                    let new_span = starts[slot] == u32::MAX;
                    if new_span {
                        starts[slot] = layer.rows;
                    }
                    let start = starts[slot];
                    let end = start
                        .checked_add(limit)
                        .and_then(|row| row.checked_add(1))
                        .ok_or_else(|| {
                            io::Error::other("condition output span exceeds device address space")
                        })?;
                    if new_span {
                        layer.rows = end;
                    }
                    layer.roots.push((index, start as usize..end as usize));
                }
            }
        }
        // Device jobs are already grouped by layer. The first device-plan word
        // now selects a slot in that layer's output storage, which is reused.
        for (plan, start) in plans.iter_mut().zip(starts) {
            plan[0] = start;
        }
        let export_rows = ready
            .values()
            .map(|layer| layer.rows)
            .max()
            .unwrap_or_default();
        let lanes = self.scan_lanes.get();
        let layer_rows = layers.1.as_chunks::<2>().0;
        let side_lanes =
            planned_side_extent(graphs, nodes, layer_rows, jobs.1.as_chunks::<2>().0, lanes)?;
        if levels == 0 {
            for (index, facts) in immediate {
                publish(index, facts)?;
            }
            return Ok(());
        }

        let first_count = layer_rows[0][1];
        let program = self.solver.program();
        let mut host = Vec::with_capacity(tables.len());
        for (slot, (count, words)) in tables.into_iter().enumerate() {
            host.push(crate::cpu::CpuDataset::from(Dataset::from_words(
                program, slot, count, words,
            )?));
        }
        let mut bindings = self.device.upload_domains(host)?.into_datasets();
        bindings.push(self.device.allocate(program, 8, widest)?);
        let clock = Dataset::from_words(program, 9, 1, vec![0, first_count])?;
        bindings.push(self.device.upload(clock)?);

        let scan_count = widest
            .checked_mul(lanes)
            .ok_or_else(|| io::Error::other("scan lane extent"))?;
        let side_count = widest
            .checked_mul(2)
            .ok_or_else(|| io::Error::other("projection queue extent"))?;
        let work_count = work_count
            .checked_add(side_count)
            .and_then(|count| count.checked_add(arena_count))
            .ok_or_else(|| io::Error::other("condition projection link extent"))?;
        bindings.push(self.device.zeroed(program, 10, work_count)?);
        for (slot, count) in [
            (11, arena_count),
            (12, widest),
            (13, 1),
            (14, side_count),
            (15, 1),
            (16, scan_count),
        ] {
            bindings.push(self.device.allocate(program, slot, count)?);
        }
        bindings.push(self.device.allocate(program, EXPORT_BINDING, export_rows)?);
        bindings.push(
            self.device
                .allocate(program, SIDE_LANES_BINDING, side_lanes)?,
        );

        for (index, facts) in immediate {
            publish(index, facts)?;
        }
        let values = [crate::Value::U32(lanes)];
        let mut readback = Readback::new(&self.device);
        let mut finished = 0;
        let mut bindings = bindings.into();
        for (level, output) in ready {
            while finished < level {
                let count =
                    (level - finished).min(self.step_limit.map_or(u32::MAX, NonZeroU32::get));
                let submission = self.solver.submit_steps(bindings, &values, NonZeroU32::new(count).unwrap())
                    .map_err(|cause| io::Error::other(format!(
                        "proof device {:02x?}, {graph_count} graphs, {job_count} nodes, {levels} layers, widest {widest}: {cause}",
                        self.adapter,
                    )))?;
                bindings = submission.into_bindings();
                finished += count;
            }
            // This readback waits on the buffer's actual last GPU use. It must
            // finish before the device reuses the export rows in the next layer.
            let words = readback.download_plain_prefix(
                &bindings.datasets()[EXPORT_BINDING],
                output.rows,
            )?;
            output.publish(&words, &mut publish)?;
        }
        Ok(())
    }
}

#[derive(Default)]
struct OutputLayer {
    rows: u32,
    roots: Vec<(usize, std::ops::Range<usize>)>,
}

impl OutputLayer {
    fn publish(
        self,
        words: &[u32],
        publish: &mut impl FnMut(usize, Option<Vec<[u32; 7]>>) -> Result<()>,
    ) -> Result<()> {
        let (rows, _) = words.as_chunks::<7>();
        for (index, span) in self.roots {
            let header = rows[span.start];
            let result = match header[0] {
                1 => None,
                2 | 3 => {
                    let count = header[1] as usize;
                    if count >= span.len() {
                        return Err(
                            io::Error::other("device root exceeds its result reservation").into(),
                        );
                    }
                    Some(rows[span.start + 1..span.start + 1 + count].to_vec())
                }
                _ => return Err(io::Error::other("device condition root did not finish").into()),
            };
            publish(index, result)?;
        }
        Ok(())
    }
}
