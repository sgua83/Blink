use super::IndexDomain;
pub(in crate::check) use crate::compiled_facts::domains::{Domains, Iter};

unsafe extern "C" {
    #[link_name = "bootstrap.proof_facts::domain_tree_contains_range"]
    fn contains_range(tree: &Domains, start: &IndexDomain, end: &IndexDomain) -> u32;
}

impl Domains {
    pub(super) fn contains_range(&self, start: &IndexDomain, end: &IndexDomain) -> bool {
        unsafe { contains_range(self, start, end) != 0 }
    }
}
