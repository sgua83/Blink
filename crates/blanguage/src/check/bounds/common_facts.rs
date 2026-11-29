//! B merges both feasible alternatives. Rust retains the original query result owners.
use super::{Facts, QueryFacts, SharedFacts, equality::{MemberStorage, Members, Roots}};
use std::{cell::OnceCell, ptr};

#[repr(C)]
struct Side {
    facts: *const Facts,
    writable: u32,
}

impl Side {
    fn prepare(facts: &mut QueryFacts<'_>) -> Self {
        match facts {
            QueryFacts::Borrowed(facts) => Self { facts: ptr::from_ref(*facts), writable: 0 },
            QueryFacts::Owned(facts) => {
                if let Some(unique) = facts.get_mut() {
                    return Self { facts: ptr::from_mut(unique), writable: 1 };
                }
                Self { facts: ptr::from_ref(facts.as_ref()), writable: 0 }
            }
        }
    }
}

#[repr(C)]
struct Inputs<'a> {
    environment: &'a Facts,
    roots: &'a Roots,
    members: MemberStorage,
    left: Side,
    right: Side,
    cached: *const Facts,
    new_cache: *mut Facts,
}

#[repr(u32)]
enum ResultKind { Owned, Left, Right, Shared }

#[repr(C)]
struct Result { kind: ResultKind, cache_created: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.common_facts::fold_disjunction"]
    fn fold(input: Inputs<'_>, output: &mut Facts) -> Result;
}

pub(super) fn either<'a>(
    environment: &Facts,
    members: &Members<'_>,
    cache: Option<&OnceCell<SharedFacts>>,
    a: Option<QueryFacts<'a>>,
    b: Option<QueryFacts<'a>>,
) -> Option<QueryFacts<'a>> {
    let (mut a, mut b) = match (a, b) {
        (Some(a), Some(b)) => (a, b),
        (a, None) | (None, a) => return a,
    };

    let mut shared = Facts::new();
    let (cached, new_cache) = match cache {
        Some(cell) => match cell.get() {
            Some(facts) => (ptr::from_ref(facts.as_ref()), ptr::null_mut()),
            None => (ptr::null(), ptr::from_mut(&mut shared)),
        },
        None => (ptr::null(), ptr::null_mut()),
    };
    let mut output = Facts::new();
    let result = unsafe { fold(Inputs {
        environment, roots: members.roots(), members: members.storage(),
        left: Side::prepare(&mut a), right: Side::prepare(&mut b), cached, new_cache,
    }, &mut output) };
    if result.cache_created != 0 {
        cache.unwrap().get_or_init(|| SharedFacts::new(shared));
    }
    Some(match result.kind {
        ResultKind::Owned => QueryFacts::Owned(SharedFacts::new(output)),
        ResultKind::Left => a,
        ResultKind::Right => b,
        ResultKind::Shared => QueryFacts::Owned(cache.unwrap().get().unwrap().clone()),
    })
}
