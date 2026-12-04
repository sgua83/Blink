use super::{Backend, GraphAnswer, GraphReply, GraphResult, GraphWork, execute_device};
use super::{
    device::Image,
    graph_batch::{BatchExtent, BatchTables},
};
use std::{
    collections::VecDeque,
    io,
    num::NonZeroU32,
    sync::{Arc, Condvar, Mutex},
    thread,
    time::{Duration, Instant},
};

#[derive(Clone, Copy)]
pub struct Grant {
    pub adapter: [u8; 16],
    pub steps: Option<NonZeroU32>,
    pub bytes: Option<u64>,
    pub lanes: NonZeroU32,
}

struct ReadyGraph {
    input: GraphWork,
    replies: Vec<GraphReply>,
    bytes: u64,
}

impl ReadyGraph {
    fn bytes(input: &GraphWork) -> u64 {
        input.reserved_bytes()
    }

    fn finish(self, result: GraphResult) {
        for reply in self.replies {
            reply.finish(result.clone());
        }
    }
}

#[derive(Clone, Copy)]
struct Capacity {
    bytes: u64,
    lanes: NonZeroU32,
}

impl Capacity {
    fn required(self, base: u64, widest: u64) -> u64 {
        let lanes = u64::from(self.lanes.get());
        // The side queue also owns the active dispatch count.
        base + 8 * lanes * widest + 4
    }

    fn fits(self, input: &GraphWork, bytes: u64) -> bool {
        self.required(bytes, u64::from(input.widest)) <= self.bytes
            && BatchExtent::default()
                .append(input, self.lanes, [false; 2])
                .is_some()
    }
}

#[derive(Clone, Copy, Default)]
pub(super) struct Workload {
    pub layers: u64,
    pub jobs: u64,
}

impl Workload {
    fn include(&mut self, input: &GraphWork) {
        self.layers = self.layers.max(input.layers.len() as u64);
        self.jobs += input.jobs.len().max(1) as u64;
    }
}

// Observations are owned by the device worker for this compilation. The
// estimated service time uses both repeated layer work and packed graph jobs.
#[derive(Clone, Copy, Default)]
struct ServiceTime {
    layers: f64,
    jobs: f64,
    job_square_per_layer: f64,
    nanoseconds: f64,
    job_nanoseconds_per_layer: f64,
}

impl ServiceTime {
    fn observe(&mut self, work: Workload, duration: Duration) {
        let layers = work.layers as f64;
        let jobs = work.jobs as f64;
        let nanos = duration.as_nanos() as f64;
        self.layers += layers;
        self.jobs += jobs;
        self.job_square_per_layer += jobs * jobs / layers;
        self.nanoseconds += nanos;
        self.job_nanoseconds_per_layer += jobs * nanos / layers;
    }

    fn predict(self, work: Workload) -> Option<f64> {
        if self.nanoseconds == 0.0 || work.layers == 0 {
            return None;
        }
        let determinant = self.layers * self.job_square_per_layer - self.jobs * self.jobs;
        let layer_only = || self.nanoseconds / self.layers * work.layers as f64;
        if determinant <= 0.0 {
            return Some(layer_only());
        }
        let layer_cost = (self.nanoseconds * self.job_square_per_layer
            - self.job_nanoseconds_per_layer * self.jobs)
            / determinant;
        let job_cost = (self.job_nanoseconds_per_layer * self.layers
            - self.nanoseconds * self.jobs)
            / determinant;
        if job_cost <= 0.0 {
            return Some(layer_only());
        }
        if layer_cost <= 0.0 {
            return Some(
                self.job_nanoseconds_per_layer / self.job_square_per_layer * work.jobs as f64,
            );
        }
        Some(layer_cost * work.layers as f64 + job_cost * work.jobs as f64)
    }
}

#[derive(Clone, Copy)]
struct Available {
    capacity: Capacity,
    service: ServiceTime,
}

#[derive(Clone, Copy)]
enum Device {
    AwaitingWork,
    Opening,
    Idle(Available),
    Busy {
        available: Available,
        work: Workload,
        since: Instant,
    },
}

struct Peer {
    available: Available,
    wait_ns: f64,
}

// Each device contributes work only after its current batch is expected to end.
// Solve for a common finish time with the ready backlog as one unit of work.
fn share(work: Workload, current: Available, peers: &mut [Peer]) -> u64 {
    if peers.is_empty() {
        return work.jobs;
    }
    let here = current.service.predict(work);
    let reference = here
        .or_else(|| {
            peers
                .iter()
                .find_map(|peer| peer.available.service.predict(work))
        })
        .unwrap_or(1.0);
    let speed = 1.0 / here.unwrap_or(reference);
    let mut combined_speed = speed;
    let mut remaining = 1.0;
    peers.sort_unstable_by(|left, right| left.wait_ns.total_cmp(&right.wait_ns));
    for peer in peers {
        if peer.wait_ns >= remaining / combined_speed {
            break;
        }
        let peer_speed = 1.0 / peer.available.service.predict(work).unwrap_or(reference);
        combined_speed += peer_speed;
        remaining += peer.wait_ns * peer_speed;
    }
    let fraction = speed * remaining / combined_speed;
    (work.jobs as f64 * fraction).ceil() as u64
}

struct State {
    pending: VecDeque<ReadyGraph>,
    devices: Vec<Device>,
    closed: bool,
    failed: Option<String>,
}

pub(super) struct Pool {
    ceilings: Box<[Capacity]>,
    state: Mutex<State>,
    changed: Condvar,
}

impl Pool {
    pub fn new(grants: &[Grant]) -> Self {
        let ceilings = grants
            .iter()
            .map(|grant| Capacity {
                bytes: grant.bytes.unwrap_or(u64::MAX),
                lanes: grant.lanes,
            })
            .collect();
        Self {
            ceilings,
            state: Mutex::new(State {
                pending: VecDeque::new(),
                devices: vec![Device::AwaitingWork; grants.len()],
                closed: false,
                failed: None,
            }),
            changed: Condvar::new(),
        }
    }

    fn wait_for_input(&self, index: usize) -> bool {
        let mut state = self.state.lock().unwrap();
        while !state.closed && state.failed.is_none() {
            if matches!(state.devices[index], Device::Opening) {
                return true;
            }
            state = self.changed.wait(state).unwrap();
        }
        false
    }

    fn assign(&self, device: usize, available: Available) -> Option<Vec<ReadyGraph>> {
        let mut state = self.state.lock().unwrap();
        let capacity = available.capacity;
        state.devices[device] = Device::Idle(available);
        self.changed.notify_all();
        while !state.closed && state.failed.is_none() {
            if !state.pending.is_empty() {
                let fits_here = |graph: &&ReadyGraph| capacity.fits(&graph.input, graph.bytes);
                let now = Instant::now();
                let mut peers: Vec<_> =
                    state
                        .devices
                        .iter()
                        .enumerate()
                        .filter(|(index, _)| *index != device)
                        .filter_map(|(index, phase)| match *phase {
                            Device::AwaitingWork => None,
                            Device::Opening => Some(Peer {
                                available: Available {
                                    capacity: self.ceilings[index],
                                    service: ServiceTime::default(),
                                },
                                wait_ns: 0.0,
                            }),
                            Device::Idle(available) => Some(Peer {
                                available,
                                wait_ns: 0.0,
                            }),
                            Device::Busy {
                                available,
                                work,
                                since,
                            } => available.service.predict(work).map(|duration| Peer {
                                available,
                                wait_ns: (duration - now.duration_since(since).as_nanos() as f64)
                                    .max(0.0),
                            }),
                        })
                        .filter(|peer| {
                            state.pending.iter().filter(fits_here).any(|graph| {
                                peer.available.capacity.fits(&graph.input, graph.bytes)
                            })
                        })
                        .collect();

                let mut work = Workload::default();
                for graph in state.pending.iter().filter(fits_here) {
                    work.include(&graph.input);
                }
                let share = share(work, available, &mut peers);
                let mut assigned = Workload::default();
                let mut used = 0;
                let mut extent = BatchExtent::default();
                let mut tables = BatchTables::default();
                let mut batch = Vec::new();
                for exclusive in [true, false] {
                    for _ in 0..state.pending.len() {
                        if !exclusive && assigned.jobs >= share {
                            break;
                        }
                        let graph = state.pending.pop_front().unwrap();
                        let elsewhere = peers
                            .iter()
                            .any(|peer| peer.available.capacity.fits(&graph.input, graph.bytes));
                        let (shared, reused) = tables.reused(&graph.input);
                        let bytes =
                            capacity.required(graph.bytes - reused, u64::from(graph.input.widest));
                        if elsewhere != exclusive
                            && bytes <= capacity.bytes - used
                            && let Some(next) = extent.append(&graph.input, capacity.lanes, shared)
                        {
                            extent = next;
                            used += bytes;
                            assigned.include(&graph.input);
                            tables.insert(&graph.input);
                            batch.push(graph);
                        } else {
                            state.pending.push_back(graph);
                        }
                    }
                }
                if !batch.is_empty() {
                    state.devices[device] = Device::Busy {
                        available,
                        work: assigned,
                        since: now,
                    };
                    self.changed.notify_all();
                    return Some(batch);
                }

                // An opening or busy device may still accept this root when
                // it becomes idle. Idle devices use their current capacity.
                for _ in 0..state.pending.len() {
                    let graph = state.pending.pop_front().unwrap();
                    let can_admit =
                        self.ceilings
                            .iter()
                            .zip(&state.devices)
                            .any(|(&ceiling, phase)| {
                                let available = match phase {
                                    Device::AwaitingWork
                                    | Device::Opening
                                    | Device::Busy { .. } => ceiling,
                                    Device::Idle(available) => available.capacity,
                                };
                                available.fits(&graph.input, graph.bytes)
                            });
                    if can_admit {
                        state.pending.push_back(graph);
                    } else {
                        graph.finish(Ok(GraphAnswer::NotAdmitted));
                    }
                }
            }
            state = self.changed.wait(state).unwrap();
        }
        None
    }

    fn fail(&self, error: String) {
        let mut state = self.state.lock().unwrap();
        let reason = state.failed.get_or_insert(error).clone();
        for item in state.pending.drain(..) {
            item.finish(Err(reason.clone()));
        }
        self.changed.notify_all();
    }

    pub fn close(&self) {
        let mut state = self.state.lock().unwrap();
        state.closed = true;
        state.pending.clear();
        self.changed.notify_all();
    }

    pub fn submit(&self, input: GraphWork, replies: Vec<GraphReply>) {
        let bytes = ReadyGraph::bytes(&input);
        let mut state = self.state.lock().unwrap();
        if let Some(error) = &state.failed {
            for reply in replies {
                reply.finish(Err(error.clone()));
            }
            return;
        }
        let mut admitted = false;
        for (device, ceiling) in state.devices.iter_mut().zip(self.ceilings.iter()) {
            let awaiting = matches!(device, Device::AwaitingWork);
            if (awaiting || !admitted) && ceiling.fits(&input, bytes) {
                admitted = true;
                if awaiting {
                    // The first compatible arrival starts device preparation
                    // even if another worker claims this particular request.
                    *device = Device::Opening;
                }
            }
        }
        if !admitted {
            for reply in replies {
                reply.finish(Ok(GraphAnswer::NotAdmitted));
            }
            return;
        }
        state.pending.push_back(ReadyGraph {
            bytes,
            input,
            replies,
        });
        self.changed.notify_all();
    }

    pub fn start(
        self: &Arc<Self>,
        index: usize,
        grant: Grant,
        solver: Arc<Image>,
    ) -> io::Result<thread::JoinHandle<()>> {
        let pool = Arc::clone(self);
        thread::Builder::new().spawn(move || {
            if !pool.wait_for_input(index) {
                return;
            }
            let device = match Backend::open(&solver, grant.adapter, grant.steps, grant.lanes) {
                Ok(device) => device,
                Err(error) => {
                    pool.fail(error.to_string());
                    return;
                }
            };
            pool.run(index, grant, device);
        })
    }

    fn run(&self, index: usize, grant: Grant, backend: Backend) {
        let mut service = ServiceTime::default();
        loop {
            let bytes = grant
                .bytes
                .unwrap_or(u64::MAX)
                .min(backend.available_bytes().unwrap_or(u64::MAX));
            let available = Available {
                capacity: Capacity {
                    bytes,
                    lanes: grant.lanes,
                },
                service,
            };
            let Some(batch) = self.assign(index, available) else {
                return;
            };
            let (jobs, mut replies): (Vec<_>, Vec<_>) = batch
                .into_iter()
                .map(|item| (item.input, item.replies.into_iter().map(Some).collect()))
                .unzip();
            let started = Instant::now();
            match execute_device(&backend, jobs, &mut replies) {
                Ok(Some(work)) => service.observe(work, started.elapsed()),
                Ok(None) => {}
                Err(error) => {
                    let reason = error.to_string();
                    self.fail(reason.clone());
                    for reply in replies.into_iter().flatten().flatten() {
                        reply.finish(Err(reason.clone()));
                    }
                }
            }
        }
    }
}
