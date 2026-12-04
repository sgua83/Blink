use super::{Clause, Facts, RequiredFacts};
use std::{cell::RefCell, ffi::c_void, mem::MaybeUninit, ptr};

#[repr(C)]
#[derive(Default)]
struct Results {
    records: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

#[repr(u32)]
enum CacheHit {
    Miss = 0,
    Impossible = 1,
    Possible = 2,
}

unsafe extern "C" {
    #[link_name = "bootstrap.clause_storage::required_cache_lookup"]
    fn lookup(
        cache: &Results, root: *mut c_void, environment: &Facts, output: *mut RequiredFacts,
    ) -> CacheHit;
    #[link_name = "bootstrap.clause_storage::required_cache_store"]
    fn store(
        cache: &mut Results, root: *mut c_void, environment: &Facts, value: *mut RequiredFacts, keep: u32,
    );
    #[link_name = "bootstrap.clause_storage::required_cache_clear"]
    fn clear(cache: &mut Results);
}

impl Drop for Results {
    fn drop(&mut self) {
        unsafe { clear(self) };
    }
}

thread_local! {
    static RESULTS: RefCell<Option<Results>> = const { RefCell::new(None) };
}

pub(super) fn scope() -> impl Drop {
    struct Scope(Option<Results>);
    impl Drop for Scope {
        fn drop(&mut self) {
            RESULTS.replace(self.0.take());
        }
    }
    Scope(RESULTS.replace(Some(Results::default())))
}

fn cached(root: &Clause, environment: &Facts, output: *mut RequiredFacts) -> CacheHit {
    RESULTS.with_borrow(|active| {
        active.as_ref().map_or(CacheHit::Miss, |cache| {
            unsafe { lookup(cache, root.raw(), environment, output) }
        })
    })
}

fn remember(root: &Clause, environment: &Facts, value: &mut Option<RequiredFacts>, keep: bool) {
    RESULTS.with_borrow_mut(|active| {
        if let Some(cache) = active {
            let value = value.as_mut().map_or(ptr::null_mut(), ptr::from_mut);
            unsafe { store(cache, root.raw(), environment, value, u32::from(keep)) };
        }
    });
}

pub(super) fn possible(
    root: &Clause,
    environment: &Facts,
    evaluate: impl FnOnce() -> Option<RequiredFacts>,
) -> bool {
    match cached(root, environment, ptr::null_mut()) {
        CacheHit::Impossible => false,
        CacheHit::Possible => true,
        CacheHit::Miss => {
            let mut value = evaluate();
            let possible = value.is_some();
            remember(root, environment, &mut value, false);
            possible
        }
    }
}

pub(super) fn required(
    root: &Clause,
    environment: &Facts,
    evaluate: impl FnOnce() -> Option<RequiredFacts>,
) -> Option<RequiredFacts> {
    match try_required(root, environment, || Ok::<_, std::convert::Infallible>(evaluate())) {
        Ok(value) => value,
        Err(impossible) => match impossible {},
    }
}

pub(super) fn try_required<E>(
    root: &Clause,
    environment: &Facts,
    evaluate: impl FnOnce() -> Result<Option<RequiredFacts>, E>,
) -> Result<Option<RequiredFacts>, E> {
    let mut output = MaybeUninit::<RequiredFacts>::uninit();
    Ok(match cached(root, environment, output.as_mut_ptr()) {
        CacheHit::Impossible => None,
        CacheHit::Possible => Some(unsafe { output.assume_init() }),
        CacheHit::Miss => {
            let mut value = evaluate()?;
            remember(root, environment, &mut value, true);
            value
        }
    })
}
