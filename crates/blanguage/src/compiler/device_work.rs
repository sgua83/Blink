//! Work handed from a compiler query to its selected device executor.
use super::{Compiler, Worker};
use std::{
    future::Future,
    io,
    pin::Pin,
    sync::{Arc, Mutex, mpsc},
    task::{Context, Poll, Wake, Waker},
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

#[derive(Default)]
struct ReplyState {
    result: Option<GraphResult>,
    wake: Option<Waker>,
}

#[doc(hidden)]
pub struct GraphReply {
    pending: Option<Arc<Mutex<ReplyState>>>,
}

impl GraphReply {
    pub fn finish(mut self, result: GraphResult) {
        let pending = self.pending.take().unwrap();
        let wake = {
            let mut pending = pending.lock().unwrap();
            pending.result = Some(result);
            pending.wake.take()
        };
        if let Some(wake) = wake {
            wake.wake();
        }
    }
}

impl Drop for GraphReply {
    fn drop(&mut self) {
        if let Some(pending) = self.pending.take() {
            let wake = {
                let mut pending = pending.lock().unwrap();
                pending.result = Some(Err("compiler device abandoned an accepted reply".into()));
                pending.wake.take()
            };
            if let Some(wake) = wake {
                wake.wake();
            }
        }
    }
}

type Submit = dyn Fn(GraphWork, Vec<GraphReply>) + Send + Sync;
pub(crate) struct Device(Box<Submit>);

struct PendingReply(Arc<Mutex<ReplyState>>);

impl Future for PendingReply {
    type Output = GraphResult;

    fn poll(self: Pin<&mut Self>, context: &mut Context<'_>) -> Poll<Self::Output> {
        let mut pending = self.0.lock().unwrap();
        if let Some(result) = pending.result.take() {
            Poll::Ready(result)
        } else {
            pending.wake = Some(context.waker().clone());
            Poll::Pending
        }
    }
}

impl Device {
    pub(crate) async fn evaluate(&self, work: GraphWork) -> GraphResult {
        let pending = Arc::new(Mutex::new(ReplyState::default()));
        (self.0)(work, vec![GraphReply { pending: Some(pending.clone()) }]);
        PendingReply(pending).await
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

    pub(crate) fn graph_device(&self) -> Option<Arc<Device>> {
        self.device.clone()
    }
}

impl Worker {
    pub(crate) fn wait_for_device<T>(&self, operation: impl Future<Output = T>) -> io::Result<T> {
        struct ReplyReady(mpsc::SyncSender<()>);

        impl Wake for ReplyReady {
            fn wake(self: Arc<Self>) {
                let _ = self.0.try_send(());
            }
        }

        let (sender, receiver) = mpsc::sync_channel(1);
        let wake = Waker::from(Arc::new(ReplyReady(sender)));
        let mut context = Context::from_waker(&wake);
        let mut operation = std::pin::pin!(operation);
        loop {
            match operation.as_mut().poll(&mut context) {
                Poll::Ready(result) => return Ok(result),
                Poll::Pending => self.wait_for_work(|| receiver.recv())?.map_err(io::Error::other)?,
            }
        }
    }
}
