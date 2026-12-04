//! Work handed from a compiler query to its selected device executor.
use super::{Compiler, Worker};
use std::{
    io,
    sync::{Arc, mpsc},
};

#[doc(hidden)]
pub struct GraphWork {
    pub inputs: [(u32, Arc<Vec<u32>>); 5],
    pub capacity: [u32; 4],
    pub plans: Vec<[u32; 7]>,
    pub layers: Vec<[u32; 2]>,
    pub jobs: Vec<u32>,
    pub widest: u32,
    // Local node IDs whose values leave this physical request.
    pub outputs: Vec<u32>,
}

impl GraphWork {
    #[doc(hidden)]
    pub fn reserved_bytes(&self) -> u64 {
        let input_words = self
            .inputs
            .iter()
            .map(|(_, words)| words.len() as u64)
            .sum::<u64>();
        let layout_words =
            7 * self.plans.len() as u64 + 2 * (self.layers.len() + self.jobs.len()) as u64;
        let [_, work, arena, readback] = self.capacity.map(u64::from);
        // Device results and their transfer storage belong to the current layer.
        let export_rows = readback + self.outputs.len() as u64;
        8 * (input_words + layout_words)
            + 4 * work
            + 32 * arena
            + 56 * export_rows
            + 44 * u64::from(self.widest)
            + 24
    }
}

#[doc(hidden)]
#[derive(Clone)]
pub enum GraphAnswer {
    Evaluated(Option<Vec<[u32; 7]>>),
    NotAdmitted,
}

pub type GraphResult = Result<GraphAnswer, String>;

#[doc(hidden)]
pub struct GraphReply {
    output: usize,
    sender: Option<mpsc::Sender<(usize, GraphResult)>>,
}

impl GraphReply {
    pub fn finish(mut self, result: GraphResult) {
        let _ = self.sender.take().unwrap().send((self.output, result));
    }
}

impl Drop for GraphReply {
    fn drop(&mut self) {
        if let Some(sender) = self.sender.take() {
            let _ = sender.send((
                self.output,
                Err("compiler device abandoned an accepted reply".into()),
            ));
        }
    }
}

type Submit = dyn Fn(GraphWork, Vec<GraphReply>) + Send + Sync;
pub(super) struct Device(Box<Submit>);

pub(crate) struct GraphBatch<'a> {
    device: &'a Device,
    sender: mpsc::Sender<(usize, GraphResult)>,
    receiver: mpsc::Receiver<(usize, GraphResult)>,
}

impl GraphBatch<'_> {
    pub(crate) fn submit(&self, outputs: impl IntoIterator<Item = usize>, work: GraphWork) {
        let replies = outputs
            .into_iter()
            .map(|output| GraphReply {
                output,
                sender: Some(self.sender.clone()),
            })
            .collect();
        (self.device.0)(work, replies);
    }

    pub(crate) fn next(&self, worker: &Worker) -> io::Result<(usize, GraphResult)> {
        match self.receiver.try_recv() {
            Ok(reply) => Ok(reply),
            Err(mpsc::TryRecvError::Empty) => worker
                .wait_for_work(|| self.receiver.recv())?
                .map_err(io::Error::other),
            Err(error) => Err(io::Error::other(error)),
        }
    }
}

impl Compiler {
    /// Adds the executor selected by this compilation invocation.
    /// The executor owes one reply for each output, including capacity refusal.
    ///
    /// # Safety
    /// Every evaluated reply must satisfy the compiler's condition-query semantics
    /// for its original request. The compiler consumes the reply as proof.
    #[doc(hidden)]
    pub unsafe fn with_graph_device(
        mut self,
        submit: impl Fn(GraphWork, Vec<GraphReply>) + Send + Sync + 'static,
    ) -> Self {
        self.device = Some(Arc::new(Device(Box::new(submit))));
        self
    }
}

impl Worker {
    pub(crate) fn graph_batch(&self) -> Option<GraphBatch<'_>> {
        let device = self.compiler().device.as_deref()?;
        let (sender, receiver) = mpsc::channel();
        Some(GraphBatch {
            device,
            sender,
            receiver,
        })
    }
}
