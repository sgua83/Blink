//! 原子操作保留显式内存序；它们是内存效果，不是可转发的普通值表达式。
use super::*;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MemoryOrder {
    Relaxed,
    Acquire,
    Release,
    AcquireRelease,
}
impl MemoryOrder {
    pub fn from_source(name: &str) -> Option<Self> {
        Some(match name {
            "relaxed" => Self::Relaxed,
            "acquire" => Self::Acquire,
            "release" => Self::Release,
            "acq_rel" => Self::AcquireRelease,
            _ => return None,
        })
    }
}
#[derive(Clone, Debug)]
pub enum AtomicOp {
    Load,
    Store(Reg),
    Add(Reg),
    Sub(Reg),
    Exchange(Reg),
    CompareExchange {
        expected: Reg,
        desired: Reg,
        failure: MemoryOrder,
    },
    Min(Reg),
    Max(Reg),
    And(Reg),
    Or(Reg),
    Xor(Reg),
}
impl AtomicOp {
    pub fn reads(&self) -> bool {
        !matches!(self, Self::Store(_))
    }
    pub fn writes(&self) -> bool {
        !matches!(self, Self::Load)
    }
}
#[derive(Clone, Debug)]
pub struct Atomic {
    pub result: Option<Reg>,
    pub scalar: Scalar,
    pub target: IndexedSource,
    pub word: u32,
    pub offset: Option<Reg>,
    pub op: AtomicOp,
    pub order: MemoryOrder,
}
