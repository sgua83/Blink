//! 本阶段真实工作借用编译会话的空闲许可，汇合后没有后台消费者。
use crate::compiler::Worker;
#[cfg(feature = "compiler")]
use std::sync::mpsc;
use std::{ffi::c_void, fmt, io, mem::size_of, ptr, sync::Mutex, thread};

#[cfg(feature = "compiler")]
enum WorkEvent {
    Exhausted,
    Permit(io::Result<jobserver::Acquired>),
}

struct StopOnUnwind<F: Fn()>(F);
impl<F: Fn()> Drop for StopOnUnwind<F> {
    fn drop(&mut self) {
        if thread::panicking() {
            (self.0)();
        }
    }
}
pub(crate) enum Error<E> {
    Resource(io::Error),
    Work(E),
}
impl<E: fmt::Display> fmt::Display for Error<E> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Resource(error) => error.fmt(f),
            Self::Work(error) => error.fmt(f),
        }
    }
}

#[repr(C)]
struct BatchOrder {
    claimed: usize,
    limit: usize,
    failure: usize,
}

#[repr(C)]
struct BatchClaim { ordinal: usize, last: u32 }

#[repr(C)]
struct BatchFailure { stop: u32, retain: u32 }

#[derive(Clone, Copy)]
#[repr(C)]
struct BatchValues {
    output: *mut c_void,
    initialized: *mut u8,
    stride: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.build_schedule::claim_batch"]
    fn claim_batch(order: &mut BatchOrder) -> BatchClaim;
    #[link_name = "bootstrap.build_schedule::stop_batch"]
    fn stop_batch(order: &mut BatchOrder) -> u32;
    #[link_name = "bootstrap.build_schedule::fail_batch"]
    fn fail_batch(order: &mut BatchOrder, ordinal: usize) -> BatchFailure;
    #[link_name = "bootstrap.build_schedule::batch_output_slot"]
    fn batch_output_slot(values: BatchValues, ordinal: usize) -> *mut c_void;
    #[link_name = "bootstrap.build_schedule::release_batch_outputs"]
    fn release_batch_outputs(values: BatchValues, count: usize, destroy: unsafe extern "C" fn(*mut c_void));
}

struct Batch<I, E> {
    jobs: Option<I>,
    error: Option<E>,
    order: BatchOrder,
}

struct BatchOutputs<R> {
    values: Vec<R>,
    initialized: Vec<u8>,
    slots: BatchValues,
}

// The owning scope joins every worker before reading or destroying the slots.
// Each ordinal is handed out once under the iterator's original lock.
unsafe impl<R: Send> Sync for BatchOutputs<R> {}

unsafe extern "C" fn drop_output<R>(value: *mut c_void) {
    unsafe { ptr::drop_in_place(value.cast::<R>()) };
}

impl<R> BatchOutputs<R> {
    fn new(count: usize) -> Self {
        let mut values = Vec::<R>::with_capacity(count);
        let mut initialized = vec![0; count];
        let slots = BatchValues {
            output: values.as_mut_ptr().cast(),
            initialized: initialized.as_mut_ptr(),
            stride: size_of::<R>(),
        };
        Self { values, initialized, slots }
    }

    fn write(&self, ordinal: usize, value: R) {
        unsafe { batch_output_slot(self.slots, ordinal).cast::<R>().write(value) };
    }

    fn finish(mut self, claimed: usize) -> Vec<R> {
        self.initialized.clear();
        unsafe { self.values.set_len(claimed) };
        std::mem::take(&mut self.values)
    }
}

impl<R> Drop for BatchOutputs<R> {
    fn drop(&mut self) {
        unsafe { release_batch_outputs(self.slots, self.initialized.len(), drop_output::<R>) };
    }
}

pub(crate) fn try_map<T, C, R, E>(
    current: &Worker,
    jobs: impl IntoIterator<Item = T, IntoIter: ExactSizeIterator + Send>,
    context: impl Fn(&Worker) -> C + Sync,
    compile: impl Fn(&mut C, T) -> Result<R, E> + Sync,
) -> Result<Vec<R>, Error<E>>
where
    T: Send,
    R: Send,
    E: Send,
{
    let jobs = jobs.into_iter();
    let count = jobs.len();
    if count == 0 {
        return Ok(Vec::new());
    }
    let queue = Mutex::new(Batch {
        jobs: Some(jobs), error: None,
        order: BatchOrder { claimed: 0, limit: count, failure: usize::MAX },
    });
    let outputs = BatchOutputs::new(count);
    #[cfg(feature = "compiler")]
    let shared = current
        .compiler()
        .bootstrap_jobserver()
        .filter(|_| count > 1)
        .map(|cargo| (cargo.clone(), mpsc::channel()));
    #[cfg(feature = "compiler")]
    let notify = shared.as_ref().map(|(_, (send, _))| send.clone());
    let exhausted = || {
        #[cfg(feature = "compiler")]
        if let Some(send) = &notify {
            let _ = send.send(WorkEvent::Exhausted);
        }
    };
    let stop = || {
        let pending = {
            let mut batch = queue.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
            if unsafe { stop_batch(&mut batch.order) } != 0 { batch.jobs.take() } else { None }
        };
        if pending.is_some() {
            exhausted();
        }
    };
    let take = || {
        let mut batch = queue.lock().unwrap();
        match batch.jobs.as_mut()?.next() {
            Some(job) => {
                let claim = unsafe { claim_batch(&mut batch.order) };
                if claim.last != 0 {
                    batch.jobs.take();
                    exhausted();
                }
                Some((claim.ordinal, job))
            }
            None => {
                unsafe { stop_batch(&mut batch.order) };
                batch.jobs.take();
                exhausted();
                None
            }
        }
    };
    let fail = |ordinal, error| {
        let (pending, discarded) = {
            let mut batch = queue.lock().unwrap();
            let decision = unsafe { fail_batch(&mut batch.order, ordinal) };
            let pending = if decision.stop != 0 { batch.jobs.take() } else { None };
            let discarded = if decision.retain != 0 { batch.error.replace(error) } else { Some(error) };
            (pending, discarded)
        };
        if pending.is_some() {
            exhausted();
        }
        drop(discarded);
    };
    let worker = |current: &Worker| {
        let _unwind = StopOnUnwind(&stop);
        let mut context = context(current);
        while let Some((ordinal, job)) = take() {
            match compile(&mut context, job) {
                Ok(value) => outputs.write(ordinal, value),
                Err(error) => fail(ordinal, error),
            }
        }
    };
    thread::scope(|scope| {
        let mut handles = Vec::new();
        for _ in 1..count {
            let Some(helper) = current.compiler().try_worker() else {
                break;
            };
            let worker = &worker;
            let stop = &stop;
            let handle = thread::Builder::new()
                .spawn_scoped(scope, move || {
                    if let Err(error) = helper.bind() {
                        stop();
                        return Err(error);
                    }
                    worker(&helper);
                    Ok(())
                })
                .map_err(|error| {
                    stop();
                    Error::Resource(error)
                })?;
            handles.push(handle);
        }
        #[cfg(feature = "compiler")]
        let dispatcher = shared
            .map(|(cargo, (send, receive))| {
                let worker = &worker;
                let queue = &queue;
                let stop = &stop;
                thread::Builder::new()
                    .spawn_scoped(scope, move || {
                        let _unwind = StopOnUnwind(stop);
                        let result = (|| {
                            let waiter = cargo.into_helper_thread(move |permit| {
                                let _ = send.send(WorkEvent::Permit(permit));
                            })?;
                            let mut helpers = Vec::new();
                            while queue.lock().unwrap().jobs.is_some() {
                                waiter.request_token();
                                let WorkEvent::Permit(permit) =
                                    receive.recv().map_err(io::Error::other)?
                                else {
                                    break;
                                };
                                let permit = permit?;
                                if queue.lock().unwrap().jobs.is_none() {
                                    break;
                                }
                                let executing = current.compiler().shared_worker(permit);
                                helpers.push(
                                    thread::Builder::new()
                                        .spawn_scoped(scope, move || worker(&executing))?,
                                );
                            }
                            drop(waiter);
                            drop(receive);
                            for handle in helpers {
                                handle.join().unwrap_or_else(|error| std::panic::resume_unwind(error));
                            }
                            Ok::<_, io::Error>(())
                        })();
                        if result.is_err() {
                            stop();
                        }
                        result
                    })
                    .map_err(|error| {
                        stop();
                        Error::Resource(error)
                    })
            })
            .transpose()?;
        worker(current);
        for handle in handles {
            handle.join().unwrap_or_else(|error| std::panic::resume_unwind(error)).map_err(Error::Resource)?;
        }
        #[cfg(feature = "compiler")]
        if let Some(dispatcher) = dispatcher {
            dispatcher.join().unwrap_or_else(|error| std::panic::resume_unwind(error)).map_err(Error::Resource)?;
        }
        Ok::<_, Error<E>>(())
    })?;
    let batch = queue.into_inner().unwrap();
    match batch.error {
        Some(error) => Err(Error::Work(error)),
        None => Ok(outputs.finish(batch.order.claimed)),
    }
}
