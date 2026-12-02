//! Ordinary, dataset and tile atomics consume one location and operation plan.
use super::*;

#[allow(dead_code)]
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
enum AtomicSourceKind { Unknown, Load, Store, Add, Sub, Exchange, CompareExchange, Min, Max, And, Or, Xor }

#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct AtomicBuiltin {
    kind: AtomicSourceKind,
    access: Access,
    arity: u32,
    order_index: u32,
}

#[allow(dead_code)]
#[repr(u32)]
enum AtomicOrder { Unknown, Relaxed, Acquire, Release, AcquireRelease }

#[allow(dead_code)]
#[derive(PartialEq, Eq)]
#[repr(u32)]
enum Location { Invalid, Parameter, Data, Tile, Array, Reference, Application }

#[repr(C)]
struct TargetPlan {
    location: Location,
    reference_effect: u32,
}

#[allow(dead_code)]
#[repr(u32)]
enum Arity { Valid, Store, Other }

#[allow(dead_code)]
#[repr(u32)]
enum Inputs { Load, Store, Update, Compare }

#[allow(dead_code)]
#[repr(u32)]
enum Update { Unknown, Add, Sub, Exchange, Min, Max, And, Or, Xor }

#[repr(C)]
struct OperationPlan {
    arity: Arity,
    inputs: Inputs,
    update: Update,
    proof_value: u32,
    result: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::source_atomic_name"]
    fn source_atomic_name(bytes: *const u8, length: usize, statement: bool) -> AtomicBuiltin;
    #[link_name = "bootstrap.operator_types::atomic_target"]
    fn atomic_target(kind: u32, access: u32, indexed: u32) -> TargetPlan;
    #[link_name = "bootstrap.operator_types::atomic_scalar_supported"]
    fn atomic_scalar_supported(scalar: u32) -> bool;
    #[link_name = "bootstrap.operator_types::source_atomic_order"]
    fn source_order(named: u32, bytes: *const u8, length: usize) -> AtomicOrder;
    #[link_name = "bootstrap.operator_types::atomic_order_allowed"]
    fn order_allowed(kind: AtomicSourceKind, order: u32, failure: u32) -> bool;
    #[link_name = "bootstrap.operator_types::atomic_operation_plan"]
    fn atomic_operation_plan(builtin: AtomicBuiltin, count: usize) -> OperationPlan;
}

fn atomic_type(ty: &Ty) -> Option<Scalar> {
    let &(scalar, _) = ty.components.first()?;
    (unsafe { atomic_scalar_supported(scalar as u32) } && *ty == Ty::scalar(scalar))
        .then_some(scalar)
}

impl AtomicBuiltin {
    pub(super) fn from_source(name: &str, statement: bool) -> Option<Self> {
        let builtin = unsafe { source_atomic_name(name.as_ptr(), name.len(), statement) };
        (builtin.kind != AtomicSourceKind::Unknown).then_some(builtin)
    }
}

type AtomicAddress = (IndexedSource, Option<Reg>, u32);

struct AtomicOperands {
    order: MemoryOrder,
    operation: AtomicOp,
    written: Option<Value>,
}

impl Builder<'_> {
    pub(super) fn require_atomic_type(&self, ty: &Ty, span: Span) -> Result<()> {
        if atomic_type(ty).is_some() {
            Ok(())
        } else {
            self.fail(span, "B215", "原子位置只支持 u32/i32/u64/i64 标量")
        }
    }

    fn atomic_target_plan(&self, place: &Place) -> TargetPlan {
        let (kind, access) = match place.storage() {
            Place::AtomicParameter(_) => (1, Access::Atomic),
            Place::Reference { access, .. } => (2, *access),
            Place::ApplicationElement { access, .. } => (3, *access),
            Place::Element { binding, .. } => (4, self.view_access[binding]),
            Place::TileElement { tile, .. } => (5, self.tiles[*tile].access),
            _ => (0, Access::Value),
        };
        let indexed = u32::from(matches!(place, Place::Indexed { .. }));
        unsafe { atomic_target(kind, access as u32, indexed) }
    }

    pub(super) fn atomic_storage(&self, place: &Place) -> bool {
        self.atomic_target_plan(place).location != Location::Invalid
    }

    pub(super) async fn atomic_place(&mut self, target: &Expr) -> Result<Option<Place>> {
        let Some(place) = (unsafe { self.world.call(self.place(target)).await })? else {
            return Ok(None);
        };
        self.atomic_place_value(place, target.span())
    }

    pub(super) fn atomic_place_value(&mut self, place: Place, span: Span) -> Result<Option<Place>> {
        if self.atomic_storage(&place) {
            Ok(Some(place))
        } else {
            self.fail(span, "B214", "原子借用需要显式 atomic dataset／tile 字段或已有原子参数")
        }
    }

    pub(super) async fn atomic_position_borrows(&self, place: &Place, span: Span) -> Result<view::Borrow> {
        let borrow = unsafe { self.world.call(self.position_borrows(place, span)).await }?;
        Ok(borrow.map_sources(|source| match source {
            view::Source::Position(mut origin) => {
                Arc::make_mut(&mut origin).writable = true;
                view::Borrow::source(view::Source::Position(origin))
            }
            source => view::Borrow::source(source),
        }))
    }

    async fn atomic_location(
        &mut self, target: &Expr, access: Access,
    ) -> Result<Option<(Place, Option<AtomicAddress>, Scalar)>> {
        let Some(place) = (unsafe { self.world.call(self.place(target)).await })? else {
            return Ok(None);
        };
        let span = target.span();
        let plan = self.atomic_target_plan(&place);
        if plan.location == Location::Invalid {
            return self.fail(span, "B214", "原子借用需要显式 atomic dataset／tile 字段或已有原子参数");
        }
        let Some(scalar) = atomic_type(place.ty()) else {
            return self.fail(span, "B215", "原子目标只支持 u32/i32/u64/i64 标量字段");
        };
        unsafe { self.world.call(self.require_place_access(&place, access, span)).await }?;
        if plan.reference_effect != 0 {
            let borrow = unsafe { self.world.call(self.atomic_position_borrows(&place, span)).await }?;
            self.check_view_requirement(view::Requirement::Dataset {
                borrow, index: None, access, atomic: true, values: None, span,
            })?;
        } else {
            self.dataset_effect(&place, access, true, span)?;
        }

        if plan.location == Location::Parameter {
            return Ok(Some((place, None, scalar)));
        }

        let (offset, word) = match &place {
            Place::Indexed { offset, words, .. } => (Some(*offset), words[0]),
            Place::Element { words, .. } | Place::TileElement { words, .. }
                | Place::Reference { words, .. } | Place::ApplicationElement { words, .. } =>
                (None, words[0]),
            _ => unreachable!(),
        };
        let address = match (plan.location, place.storage()) {
            (Location::Data, Place::Element { binding, index, .. }) =>
                (IndexedSource::Data { binding: *binding, index: *index }, offset, word),
            (Location::Tile, Place::TileElement { tile, index, .. }) =>
                (IndexedSource::Tile { tile: *tile, index: *index }, offset, word),
            (Location::Array, storage) => {
                let (source, index, byte) =
                    self.array_memory(storage, offset.unwrap(), word, scalar, access.writes(), span)?;
                (source, Some(index), byte)
            }
            (Location::Reference, Place::Reference { address, .. }) => {
                let (address, byte) = address.component(word);
                let index = self.constant(Scalar::U32, 0).regs[0];
                (IndexedSource::View { address, index, stride: ElementStride::Constant(0) }, None, byte)
            }
            (Location::Application, Place::ApplicationElement { handle, identity, index, stride, .. }) => {
                let (address, index, stride) = self.application_memory(
                    *handle, *identity, *index, *stride, access.writes(), None, [(scalar, word)], span,
                )?;
                (IndexedSource::View { address, index, stride: ElementStride::Constant(u64::from(stride)) }, offset, word)
            }
            _ => unreachable!(),
        };
        Ok(Some((place, Some(address), scalar)))
    }

    fn atomic_order(&self, expr: &Expr) -> Result<MemoryOrder> {
        let (named, bytes, length) = match expr.kind() {
            ExprKind::Name(name) => (1, name.as_ptr(), name.len()),
            _ => (0, std::ptr::null(), 0),
        };
        match unsafe { source_order(named, bytes, length) } {
            AtomicOrder::Relaxed => Ok(MemoryOrder::Relaxed),
            AtomicOrder::Acquire => Ok(MemoryOrder::Acquire),
            AtomicOrder::Release => Ok(MemoryOrder::Release),
            AtomicOrder::AcquireRelease => Ok(MemoryOrder::AcquireRelease),
            AtomicOrder::Unknown =>
                self.fail(expr.span(), "B216", "原子内存序需要显式 relaxed、acquire、release 或 acq_rel"),
        }
    }

    async fn atomic_value(&mut self, expression: &Expr, scalar: Scalar) -> Result<Option<Value>> {
        let Some(value) = (unsafe { self.world.call(self.expr(expression)).await })? else {
            return Ok(None);
        };
        self.require_same(&Ty::scalar(scalar), &value.ty, expression.span())?;
        Ok(Some(value))
    }

    async fn atomic_operands(
        &mut self, builtin: AtomicBuiltin, plan: &OperationPlan, args: &Expressions, scalar: Scalar,
        name: &str, span: Span,
    ) -> Result<Option<AtomicOperands>> {
        let order_expr = args.at(builtin.order_index as usize);
        if matches!(plan.inputs, Inputs::Store) {
            let Some(value) = (unsafe { self.world.call(self.atomic_value(&args.at(1), scalar)).await })? else {
                return Ok(None);
            };
            let order = self.atomic_order(&order_expr)?;
            if !unsafe { order_allowed(builtin.kind, order as u32, 0) } {
                return self.fail(order_expr.span(), "B216", "atomic_store 的内存序只能是 relaxed 或 release");
            }
            return Ok(Some(AtomicOperands {
                order, operation: AtomicOp::Store(value.regs[0]), written: Some(value),
            }));
        }
        let order = self.atomic_order(&order_expr)?;
        if matches!(plan.inputs, Inputs::Load) {
            if !unsafe { order_allowed(builtin.kind, order as u32, 0) } {
                return self.fail(order_expr.span(), "B216", "atomic_load 的内存序只能是 relaxed 或 acquire");
            }
            return Ok(Some(AtomicOperands { order, operation: AtomicOp::Load, written: None }));
        }

        let Some(value) = (unsafe { self.world.call(self.atomic_value(&args.at(1), scalar)).await })? else {
            return Ok(None);
        };
        let register = value.regs[0];
        if matches!(plan.inputs, Inputs::Compare) {
            let Some(desired) = (unsafe { self.world.call(self.atomic_value(&args.at(2), scalar)).await })? else {
                return Ok(None);
            };
            let failure_expr = args.at(4);
            let failure = self.atomic_order(&failure_expr)?;
            if !unsafe { order_allowed(builtin.kind, order as u32, failure as u32) } {
                return self.fail(failure_expr.span(), "B216", "比较交换失败序不得带 release，也不得强于成功序");
            }
            let operation = AtomicOp::CompareExchange { expected: register, desired: desired.regs[0], failure };
            return Ok(Some(AtomicOperands { order, operation, written: Some(desired) }));
        }

        let operation = match plan.update {
            Update::Unknown => return self.fail(span, "B158", format!("未知原子操作 {name}")),
            Update::Add => AtomicOp::Add(register),
            Update::Sub => AtomicOp::Sub(register),
            Update::Exchange => AtomicOp::Exchange(register),
            Update::Min => AtomicOp::Min(register),
            Update::Max => AtomicOp::Max(register),
            Update::And => AtomicOp::And(register),
            Update::Or => AtomicOp::Or(register),
            Update::Xor => AtomicOp::Xor(register),
        };
        let written = (plan.proof_value != 0).then_some(value);
        Ok(Some(AtomicOperands { order, operation, written }))
    }

    pub(super) async fn atomic_operation(
        &mut self, builtin: AtomicBuiltin, name: &str, args: &Expressions, span: Span,
    ) -> Result<Option<Value>> {
        let plan = unsafe { atomic_operation_plan(builtin, args.len()) };
        match plan.arity {
            Arity::Valid => {}
            Arity::Store => return self.fail(span, "B217", "atomic_store(目标, 值, 内存序) 需要三个参数"),
            Arity::Other => return self.fail(span, "B217",
                format!("{name} 需要 {} 个参数，最后显式提供内存序；比较交换提供成功与失败两种序", builtin.arity)),
        }

        let Some((place, address, scalar)) =
            (unsafe { self.world.call(self.atomic_location(&args.at(0), builtin.access)).await })?
        else {
            return Ok(None);
        };
        let Some(operands) =
            (unsafe { self.world.call(self.atomic_operands(builtin, &plan, args, scalar, name, span)).await })?
        else {
            return Ok(None);
        };

        let result = (plan.result != 0).then(|| self.reg(scalar));
        if let Some((target, offset, word)) = address {
            if builtin.access.writes() {
                let output = operands.written.as_ref().map(|value| {
                    self.path_proof(&value.ty, bounds::Proof::capture(value))
                        .element_facts(|binding| bounds::Proof::default().with_domains(Domains::from([IndexDomain::Data(binding)])))
                });
                self.data_access(&place, Access::Write, output.as_ref());
            }
            if let IndexedSource::Data { binding, .. } = &target {
                if builtin.access.reads() {
                    self.reads.insert(*binding);
                }
                if builtin.access.writes() {
                    self.writes.insert(*binding);
                    self.cross_access.insert(*binding);
                }
            }
            self.emit(InstKind::Atomic(Atomic {
                result, scalar, target, word, offset, op: operands.operation, order: operands.order,
            }));
        }

        Ok(result.map(|register| Value {
            proof: bounds::Proof::default(), literal: false, ty: Ty::scalar(scalar),
            regs: vec![register], uniform: false, constant: None,
        }))
    }
}
