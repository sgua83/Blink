mod device;
mod graph_batch;
mod pool;
use crate::Result;
use blanguage::compiler::{GraphAnswer, GraphReply, GraphResult, GraphWork};
use device::Backend;
pub use device::Image;
use std::{io, sync::Arc, thread};

fn execute_device(
    backend: &Backend,
    jobs: Vec<GraphWork>,
    replies: &mut [Vec<Option<GraphReply>>],
) -> Result<Option<Workload>> {
    let (input, spans, consumers) = graph_batch::join(jobs)?;
    let workload = Workload {
        layers: u64::from(input.input[6].0),
        jobs: u64::from(input.input[7].0),
    };
    backend.solve_outputs(
        input.input,
        input.capacity,
        input.widest,
        &input.outputs,
        |index, mut facts| {
            let span = spans[index];
            if let Some(rows) = &mut facts {
                if rows.len() > span.maximum as usize {
                    return Err(
                        io::Error::other("device root exceeds its result reservation").into(),
                    );
                }
                for row in rows {
                    row[2] = span.restore(row[2])?;
                }
            }
            let (&(first, slot), additional) = consumers[index].split_first().unwrap();
            for &(consumer, output) in additional {
                replies[consumer][output]
                    .take()
                    .unwrap()
                    .finish(Ok(GraphAnswer::Evaluated(facts.clone())));
            }
            replies[first][slot]
                .take()
                .unwrap()
                .finish(Ok(GraphAnswer::Evaluated(facts)));
            Ok(())
        },
    )?;
    if replies.iter().flatten().any(Option::is_some) {
        return Err(
            io::Error::other("device response differs from the requested graph count").into(),
        );
    }
    Ok((workload.layers != 0).then_some(workload))
}

pub use pool::Grant;
use pool::{Pool, Workload};

struct DeviceWorkers {
    pool: Arc<Pool>,
    executors: Vec<thread::JoinHandle<()>>,
}

impl DeviceWorkers {
    fn submit(&self, input: GraphWork, replies: Vec<GraphReply>) {
        self.pool.submit(input, replies);
    }
}

impl Drop for DeviceWorkers {
    fn drop(&mut self) {
        self.pool.close();
        let mut failure = None;
        for worker in self.executors.drain(..) {
            if let Err(error) = worker.join() {
                failure.get_or_insert(error);
            }
        }
        if let Some(error) = failure
            && !thread::panicking()
        {
            std::panic::resume_unwind(error);
        }
    }
}

/// Attach this compilation's device grants to the existing compiler resources.
/// The last compiler or active worker holding the device route releases it.
///
/// # Safety
/// The image must implement this compiler build's exact graph-query contract.
pub unsafe fn attach(
    compiler: blanguage::Compiler,
    mut grants: Vec<Grant>,
    image: Image,
) -> io::Result<blanguage::Compiler> {
    let mut devices = std::collections::BTreeSet::new();
    if grants.iter().any(|grant| !devices.insert(grant.adapter)) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "同一物理设备只能授权一次",
        ));
    }
    grants.retain(|grant| grant.bytes != Some(0));
    if grants.is_empty() {
        return Ok(compiler);
    }

    let solver = Arc::new(image);
    let pool = Arc::new(Pool::new(&grants));
    let mut workers = DeviceWorkers {
        pool,
        executors: Vec::with_capacity(grants.len()),
    };
    for (index, grant) in grants.into_iter().enumerate() {
        workers
            .executors
            .push(workers.pool.start(index, grant, Arc::clone(&solver))?);
    }
    Ok(unsafe { compiler.with_graph_device(move |input, replies| workers.submit(input, replies)) })
}
