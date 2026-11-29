//! 四个独立元素的 SSE2 降低；计划只包含已证明的访问与可表达指令，尾部共用标量 IR。
use super::*;
use allocation::{ColorLayout, Graph, PacketAllocation, ColorPositions};
use crate::builtin_types::ScalarEncoding;
use crate::ir::dataflow::Span;
#[path="packet/control.rs"]
mod control;
pub(super) struct Plan<'a> {
    code: Span,
    _instructions: std::marker::PhantomData<&'a [Inst]>,
}

impl Drop for Plan<'_> {
    fn drop(&mut self) {
        unsafe { packet_plan_drop(self.code) };
    }
}
impl<'a> Plan<'a> {
    pub fn new(
        program: &Program, stage: &Stage, code: &'a [Inst], registers: &'a [Scalar],
        tile_scope: bool, graph: &Graph,
    ) -> Option<(Self, PacketAllocation)> {
        control::run(program, stage, code, registers, tile_scope, graph)
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::packet_plan_drop"]
    fn packet_plan_drop(code: Span);
}

#[repr(C)]
pub(super) struct PlanView {
    code: Span,
    positions: ColorPositions,
}

impl Plan<'_> {
    pub(super) fn view(&self, allocation: &PacketAllocation) -> PlanView {
        PlanView { code: self.code, positions: allocation.positions }
    }
}
