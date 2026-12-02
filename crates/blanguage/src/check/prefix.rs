//! 函数类型作用域持有域关系与真实完成效果；模块只交接原输入／输出能力。
use super::*;
use std::borrow::Cow;
use std::ffi::c_void;

#[repr(C)]
pub(super) struct PrefixRow {
    domain: u64,
    counter: u64,
    start: u32,
    bytes: u32,
    word: u32,
    projected: u32,
}

impl From<PrefixRelation> for PrefixRow {
    fn from(relation: PrefixRelation) -> Self {
        let (start, bytes) = relation.domain_region.unwrap_or_default();
        Self {
            domain: relation.domain as u64,
            counter: relation.count.binding as u64,
            start,
            bytes,
            word: relation.count.word,
            projected: u32::from(relation.domain_region.is_some()),
        }
    }
}

impl From<PrefixRow> for PrefixRelation {
    fn from(row: PrefixRow) -> Self {
        Self {
            domain: row.domain as usize,
            domain_region: (row.projected != 0).then_some((row.start, row.bytes)),
            count: PrefixCount { binding: row.counter as usize, word: row.word },
        }
    }
}

unsafe extern "C" fn read_prefix_row(rows: *const c_void, index: u64) -> PrefixRow {
    unsafe { *rows.cast::<PrefixRelation>().add(index as usize) }.into()
}

unsafe extern "C" fn emit_prefix_row(output: *mut c_void, row: PrefixRow) {
    unsafe { &mut *output.cast::<Vec<PrefixRelation>>() }.push(row.into());
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::push_scope"]
    fn push_scope(
        parent: *mut c_void, outputs: u64, rows: *const c_void, count: u64,
        read: unsafe extern "C" fn(*const c_void, u64) -> PrefixRow,
    ) -> *mut c_void;
    #[link_name = "bootstrap.prefix_facts::pop_scope"]
    fn pop_scope(scope: *mut c_void) -> *mut c_void;
    #[link_name = "bootstrap.prefix_facts::release_scopes"]
    fn release_scopes(scope: *mut c_void);
    #[link_name = "bootstrap.prefix_facts::grant"]
    fn grant_relation(scope: *mut c_void, relation: PrefixRow);
    #[link_name = "bootstrap.prefix_facts::invalidate"]
    fn invalidate_relations(scope: *mut c_void, binding: u64, start: u32, end: u32);
    #[link_name = "bootstrap.prefix_facts::outputs_start"]
    fn outputs_start(scope: *const c_void) -> u64;
    #[link_name = "bootstrap.prefix_facts::holds"]
    fn holds_relation(scope: *const c_void, required: PrefixRow, domain_bytes: u32) -> u32;
    #[link_name = "bootstrap.prefix_facts::collect_relations"]
    fn collect_relations(
        scope: *const c_void, output: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, PrefixRow),
    );
}

pub(super) struct Scopes(*mut c_void);

impl Scopes {
    pub(super) fn holds(&self, relation: PrefixRelation, program: &Program) -> bool {
        unsafe { holds_relation(self.0, relation.into(), program.buffers[relation.domain].ty.size) != 0 }
    }

    pub(super) fn outputs_start(&self) -> usize {
        unsafe { outputs_start(self.0) as usize }
    }
}

impl Drop for Scopes {
    fn drop(&mut self) {
        unsafe { release_scopes(self.0) };
    }
}

#[repr(C)]
#[derive(Default)]
pub(crate) struct ElementProofs {
    records: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

// B owns the ordered slots. Each payload is a unique Proof and follows the
// same borrow duration as the original element map.
unsafe impl Send for ElementProofs where bounds::Proof: Send {}
unsafe impl Sync for ElementProofs where bounds::Proof: Sync {}

#[repr(C)]
struct ElementProofTree { owner: *const c_void, stride: usize, value: usize }

impl ElementProofTree {
    fn new(owner: *const ElementProofs) -> Self {
        Self { owner: owner.cast(), stride: std::mem::size_of::<ElementProofCell>(),
            value: std::mem::offset_of!(ElementProofRow, proof) }
    }
}

#[repr(C)]
struct ElementProofRow { binding: u64, proof: bounds::Proof }

#[repr(C)]
struct ElementProofCell { links: [u64; 4], row: ElementProofRow }

#[repr(C)]
struct ElementProofSlot { row: *mut ElementProofRow, created: u32 }

#[repr(C)]
struct ElementComponentSpan { word: u32, bytes: u32 }

#[repr(C)]
struct ElementWriteSpan { first: u32, last: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::element_proof_slot"]
    fn element_proof_slot(tree: ElementProofTree, binding: u64, create: u32) -> ElementProofSlot;
    #[link_name = "bootstrap.prefix_facts::drop_element_proofs"]
    fn drop_element_proofs(tree: ElementProofTree, drop: unsafe extern "C" fn(*mut bounds::Proof));
    #[link_name = "bootstrap.prefix_facts::visit_element_proofs"]
    fn visit_element_proofs(tree: ElementProofTree, context: *mut c_void,
        visit: unsafe extern "C" fn(*mut c_void, usize, *const bounds::Proof));

}

unsafe extern "C" fn release_element_proof(proof: *mut bounds::Proof) {
    unsafe { std::ptr::drop_in_place(proof) };
}

unsafe extern "C" fn element_component(layout: *const Ty, index: usize) -> ElementComponentSpan {
    let (scalar, word) = unsafe { &*layout }.components[index];
    ElementComponentSpan { word, bytes: scalar.size() }
}


#[repr(u32)]
pub(super) enum ProofFieldMode { Assign, Forget, Reset, Select, Copy, Move, Take, NumericCopy, Conjoin, Length }

#[repr(C)]
pub(super) struct ProofFieldInput {
    pub(super) origins: *const c_void,
    pub(super) conditions: *const c_void,
    pub(super) ranges: *const c_void,
    pub(super) range_count: usize,
    pub(super) domains: *const c_void,
    pub(super) domain_count: usize,
    pub(super) nonzero: *const c_void,
    pub(super) nonzero_count: usize,
}

#[repr(C)]
pub(super) struct ProofFieldOutput {
    pub(super) origins: *mut c_void,
    pub(super) conditions: *mut c_void,
    pub(super) ranges: *mut c_void,
    pub(super) domains: *mut c_void,
    pub(super) nonzero: *mut c_void,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct ProofFieldHost {
    pub(super) prepare: unsafe extern "C" fn(*mut bounds::Proof, usize, ProofFieldMode, *const bounds::Proof) -> ProofFieldOutput,
    pub(super) input: unsafe extern "C" fn(*const bounds::Proof) -> ProofFieldInput,
    pub(super) owned: unsafe extern "C" fn(*mut bounds::Proof) -> ProofFieldInput,
    pub(super) storage: unsafe extern "C" fn(*mut bounds::Proof, usize, *const bounds::Proof, usize, ProofFieldMode),
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::assign_proof_fields"]
    pub(super) fn assign_proof_fields(proof: &mut bounds::Proof, fresh: &bounds::Proof, components: *const usize,
        count: usize, width: usize, host: ProofFieldHost);
    #[link_name = "bootstrap.prefix_facts::forget_proof_fields"]
    pub(super) fn forget_proof_fields(proof: &mut bounds::Proof, components: *const usize, count: usize,
        width: usize, host: ProofFieldHost);
    #[link_name = "bootstrap.prefix_facts::copy_proof_fields"]
    pub(super) fn copy_proof_fields(output: &mut bounds::Proof, source: &bounds::Proof, host: ProofFieldHost);
    #[link_name = "bootstrap.prefix_facts::select_proof_fields"]
    pub(super) fn select_proof_fields(output: &mut bounds::Proof, source: &bounds::Proof, components: *const usize,
        count: usize, width: usize, host: ProofFieldHost);
    #[link_name = "bootstrap.prefix_facts::move_proof_fields"]
    pub(super) fn move_proof_fields(proof: &mut bounds::Proof, fresh: &mut bounds::Proof, components: *const usize,
        count: usize, width: usize, same_indices: u32, host: ProofFieldHost);
    #[link_name = "bootstrap.prefix_facts::copy_selected_proof_fields"]
    pub(super) fn copy_selected_proof_fields(output: &mut bounds::Proof, source: &bounds::Proof,
        components: *const usize, count: usize, width: usize, host: ProofFieldHost);
    #[link_name = "bootstrap.prefix_facts::copy_numeric_proof_fields"]
    pub(super) fn copy_numeric_proof_fields(output: &mut bounds::Proof, source: &bounds::Proof, host: ProofFieldHost);
    #[link_name = "bootstrap.prefix_facts::conjoin_proof_fields"]
    pub(super) fn conjoin_proof_fields(output: &mut bounds::Proof, source: &bounds::Proof, width: usize, host: ProofFieldHost);
    #[link_name = "bootstrap.prefix_facts::share_proof_length"]
    pub(super) fn share_proof_length(output: &mut bounds::Proof, source: &bounds::Proof, host: ProofFieldHost);
    #[link_name = "bootstrap.prefix_facts::write_element_proof"]
    fn write_element_proof(proofs: ElementProofTree, binding: usize, write: ElementWriteSpan, layout: *const Ty, width: usize,
        fresh: *const bounds::Proof, field: unsafe extern "C" fn(*const Ty, usize) -> ElementComponentSpan,
        initialize: unsafe extern "C" fn(*mut bounds::Proof), host: ProofFieldHost);
}

impl ElementProofs {
    pub(super) fn get(&self, binding: &usize) -> Option<&bounds::Proof> {
        let tree = ElementProofTree::new(std::ptr::from_ref(self));
        unsafe { element_proof_slot(tree, *binding as u64, 0).row.as_ref() }.map(|row| &row.proof)
    }

    fn entry(&mut self, binding: usize) -> ElementProofSlot {
        let tree = ElementProofTree::new(std::ptr::from_mut(self));
        unsafe { element_proof_slot(tree, binding as u64, 1) }
    }

    fn insert(&mut self, binding: usize, value: bounds::Proof) {
        let slot = self.entry(binding);
        unsafe {
            let proof = std::ptr::addr_of_mut!((*slot.row).proof);
            if slot.created != 0 {
                proof.write(value);
            } else {
                *proof = value;
            }
        }
    }

    pub(crate) fn for_each_mut(&mut self, mut visit: impl FnMut(&mut bounds::Proof)) {
        unsafe extern "C" fn with_proof<F: FnMut(&mut bounds::Proof)>(context: *mut c_void, _: usize, proof: *const bounds::Proof) {
            let visit = unsafe { &mut *context.cast::<F>() };
            visit(unsafe { &mut *proof.cast_mut() });
        }

        fn each<F: FnMut(&mut bounds::Proof)>(owner: &mut ElementProofs, visit: &mut F) {
            let tree = ElementProofTree::new(std::ptr::from_mut(owner));
            unsafe { visit_element_proofs(tree, std::ptr::from_mut(visit).cast(), with_proof::<F>) };
        }
        each(self, &mut visit);
    }

    unsafe fn visit(&self, context: *mut c_void, visit: unsafe extern "C" fn(*mut c_void, usize, *const bounds::Proof)) {
        let tree = ElementProofTree::new(std::ptr::from_ref(self));
        unsafe { visit_element_proofs(tree, context, visit) };
    }
}

impl Clone for ElementProofs {
    fn clone(&self) -> Self {
        unsafe extern "C" fn copy_to(output: *mut c_void, binding: usize, proof: *const bounds::Proof) {
            unsafe { &mut *output.cast::<ElementProofs>() }.insert(binding, unsafe { &*proof }.clone());
        }
        let mut result = Self::default();
        unsafe { self.visit(std::ptr::from_mut(&mut result).cast(), copy_to) };
        result
    }
}

impl crate::codec::contracts::Native for ElementProofs {
    fn empty() -> Self { Self::default() }

    unsafe fn write(&self, output: *mut c_void) {
        use crate::codec::contracts as wire;
        unsafe extern "C" fn write_entry(output: *mut c_void, binding: usize, proof: *const bounds::Proof) {
            unsafe { wire::write_pair_with(wire::address(&binding), proof.cast(), output,
                wire::write_value::<usize>, wire::write_value::<bounds::Proof>) };
        }
        // The original map count and each key/value pair keep their wire format.
        unsafe { self.count.write(output); self.visit(output, write_entry); }
    }

    unsafe fn read(context: *mut c_void, output: &mut Self) -> crate::codec::ReadStatus {
        use crate::codec::{ReadStatus, contracts as wire};
        unsafe extern "C" fn read_entry(context: *mut c_void, output: *mut c_void) -> ReadStatus {
            let mut pair = <(usize, bounds::Proof) as wire::Native>::empty();
            let status = unsafe { wire::Native::read(context, &mut pair) };
            if status == ReadStatus::Success {
                unsafe { &mut *output.cast::<ElementProofs>() }.insert(pair.0, pair.1);
            }
            status
        }
        unsafe { wire::read_entries(context, wire::slot(output), read_entry) }
    }
}

impl Drop for ElementProofs {
    fn drop(&mut self) {
        let tree = ElementProofTree::new(std::ptr::from_mut(self));
        unsafe { drop_element_proofs(tree, release_element_proof) };
    }
}

pub(super) struct Facts {
    pub(super) scopes: Scopes,
    pub outputs: Vec<crate::module::domain::Output>,
    pub elements: ElementProofs,
}

impl Facts {
    pub fn new(relations: &[PrefixRelation]) -> Self {
        let mut facts = Self {
            scopes: Scopes(std::ptr::null_mut()),
            outputs: Vec::new(),
            elements: ElementProofs::default(),
        };
        facts.enter(relations);
        facts
    }

    pub fn written(&mut self, program: &Program, binding: usize, start: u32, end: u32, output: Option<&bounds::Proof>) {
        let tree = ElementProofTree::new(std::ptr::from_mut(&mut self.elements));
        let ty = &program.buffers[binding].ty;
        let fresh = output.map_or(std::ptr::null(), std::ptr::from_ref);
        unsafe {
            write_element_proof(tree, binding, ElementWriteSpan { first: start, last: end }, ty,
                ty.components.len(), fresh, element_component, initialize_element_proof, bounds::PROOF_FIELD_HOST);
            invalidate_relations(self.scopes.0, binding as u64, start, end);
        }
    }

    pub fn grant(&mut self, relation: PrefixRelation) {
        unsafe { grant_relation(self.scopes.0, relation.into()) };
    }

    pub fn enter(&mut self, relations: &[PrefixRelation]) {
        self.scopes.0 = unsafe {
            push_scope(self.scopes.0, self.outputs.len() as u64, relations.as_ptr().cast(), relations.len() as u64, read_prefix_row)
        };
    }

    pub fn leave(&mut self) {
        self.scopes.0 = unsafe { pop_scope(self.scopes.0) };
    }

    pub fn initialized(&self, program: &Program, binding: usize, word: u32) -> bool {
        let start = self.scopes.outputs_start();
        initialized(program, &self.outputs[start..], binding, word)
    }

    pub fn relations(&self) -> Vec<PrefixRelation> {
        let mut output = Vec::new();
        unsafe { collect_relations(self.scopes.0, std::ptr::from_mut(&mut output).cast(), emit_prefix_row) };
        output
    }
}

#[repr(C)]
struct DomainOutput {
    binding: usize,
    domain: usize,
    fields: *const u32,
    count: usize,
    has_domain: u32,
}

#[repr(C)]
pub(super) struct DomainOutputs<'a> {
    context: *const c_void,
    count: usize,
    read: unsafe extern "C" fn(*const c_void, usize) -> DomainOutput,
    borrow: std::marker::PhantomData<&'a [crate::module::domain::Output]>,
}

impl<'a> DomainOutputs<'a> {
    pub(super) fn new(outputs: &'a [crate::module::domain::Output]) -> Self {
        Self { context: outputs.as_ptr().cast(), count: outputs.len(), read: read_domain_output,
            borrow: std::marker::PhantomData }
    }
}

unsafe extern "C" fn read_domain_output(outputs: *const c_void, index: usize) -> DomainOutput {
    let output = unsafe { &*outputs.cast::<crate::module::domain::Output>().add(index) };
    DomainOutput {
        binding: output.binding, domain: output.domain.unwrap_or_default(),
        fields: output.words.as_ptr(), count: output.words.len(),
        has_domain: u32::from(output.domain.is_some()),
    }
}

unsafe extern "C" fn initialized_length(context: *const c_void, domain: usize, binding: usize) -> u32 {
    let program = unsafe { &*context.cast::<Program>() };
    u32::from(program.same_length(domain, binding))
}

pub(super) fn initialized(program: &Program, outputs: &[crate::module::domain::Output], binding: usize, word: u32) -> bool {
    let count = program.buffers[binding].count;
    unsafe {
        stage_initialized(u32::from(count.is_some()), count.unwrap_or_default(), binding, word,
            DomainOutputs::new(outputs), std::ptr::from_ref(program).cast(), initialized_length) != 0
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.function_body::stage_initialized"]
    fn stage_initialized(known: u32, count: u32, binding: usize, word: u32, outputs: DomainOutputs<'_>,
        context: *const c_void, length: unsafe extern "C" fn(*const c_void, usize, usize) -> u32) -> u32;
}

pub(super) fn resolve(
    program: &Program,
    env: &BTreeMap<String, Root>,
    domain: usize,
    expr: &Expr,
    d: &Definition,
    facts: &Facts,
) -> Result<PrefixCount> {
    let (binding, word, _) = collective_field(program, env, expr, d, Scalar::U32)?;
    prove(
        &facts.scopes,
        program,
        domain,
        PrefixCount { binding, word },
        &d.source,
        expr.span(),
    )
}
pub(super) fn prove(
    scopes: &Scopes,
    program: &Program,
    domain: usize,
    count: PrefixCount,
    source: &Source,
    span: Span,
) -> Result<PrefixCount> {
    if scopes.holds(PrefixRelation { domain_region: None, domain, count },program) {
        return Ok(count);
    }
    source.fail(
        span,
        "B191",
        "prefix 计数缺少当前类型作用域中的生产证明或接口能力，或已被其他阶段改写",
    )
}
pub(super) fn required_relation(
    program: &Program,
    d: &Definition,
    data: &str,
    count: &str,
    field: &str,
    span: Span,
) -> Result<PrefixRelation> {
    // Resolve in reverse to preserve the last binding for a spelling.
    bind_relation(program, d, data, count, field, span, ContractKind::Requires, |name| {
        let index = program.buffers.iter().rposition(|buffer| buffer.name == name)?;
        Some((index, program.buffers[index].access))
    })
}
#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct ContractText { bytes: *const u8, length: usize }

impl ContractText {
    // The B selection borrows full source text or slices it on ASCII dots.
    pub(super) unsafe fn as_str(&self) -> &str {
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.bytes, self.length)) }
    }
}

impl From<&str> for ContractText {
    fn from(text: &str) -> Self { Self { bytes: text.as_ptr(), length: text.len() } }
}

#[repr(C)]
struct ContractBuffer { ty: *const Ty, binding: u64, single: u32, readable: u32 }

#[repr(u32)]
enum BindProblem { None, Domain, Counter, CounterField, CounterType, CounterShape, CounterAccess, UnsupportedContract, Unproved }

#[repr(C)]
struct BoundPrefix { row: PrefixRow, problem: BindProblem }

#[repr(C)]
struct BindHost {
    paths: crate::ir::PathHost,
    buffer: unsafe extern "C" fn(*const c_void, ContractText) -> ContractBuffer,
    counter_type: unsafe extern "C" fn(*const Ty) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::bind_prefix"]
    fn bind_prefix(data: ContractText, count: ContractText, field: ContractText,
        requires_access: u32, context: *const c_void, host: BindHost) -> BoundPrefix;
}

struct BindContext<'a, F> { program: &'a Program, binding: F }

unsafe extern "C" fn contract_buffer<F>(context: *const c_void, name: ContractText) -> ContractBuffer
where F: Fn(&str) -> Option<(usize, Access)> {
    let context = unsafe { &*context.cast::<BindContext<'_, F>>() };
    let name = unsafe { name.as_str() };
    match (context.binding)(name) {
        Some((binding, access)) => {
            let buffer = &context.program.buffers[binding];
            ContractBuffer { ty: &buffer.ty, binding: binding as u64,
                single: u32::from(buffer.count == Some(1)), readable: u32::from(access.reads()) }
        }
        None => ContractBuffer { ty: std::ptr::null(), binding: 0, single: 0, readable: 0 },
    }
}

pub(super) unsafe extern "C" fn counter_type(ty: *const Ty) -> u32 {
    u32::from(unsafe { &*ty } == &Ty::scalar(Scalar::U32))
}

fn bind_relation<F>(
    program: &Program,
    d: &Definition,
    data: &str,
    count: &str,
    field: &str,
    span: Span,
    kind: ContractKind,
    buffer: F,
) -> Result<PrefixRelation>
where F: Fn(&str) -> Option<(usize, Access)> {
    let context = BindContext { program, binding: buffer };
    let host = BindHost { paths: crate::ir::path_host(), buffer: contract_buffer::<F>, counter_type };
    let result = unsafe {
        bind_prefix(data.into(), count.into(), field.into(), u32::from(kind == ContractKind::Requires),
            std::ptr::from_ref(&context).cast(), host)
    };
    if let Some((code, message)) = bind_diagnostic(result.problem) {
        return d.source.fail(span, code, message);
    }
    Ok(result.row.into())
}

fn bind_diagnostic(problem: BindProblem) -> Option<(&'static str, &'static str)> {
    let (code, message) = match problem {
        BindProblem::None => return None,
        BindProblem::Domain => ("B192", "前缀域约束需要命名 dataset 参数"),
        BindProblem::Counter => ("B173", "未知集合运算数据集"),
        BindProblem::CounterField => ("B174", "未知集合运算字段"),
        BindProblem::CounterType => ("B175", "集合运算字段需要 U32"),
        BindProblem::CounterShape => ("B192", "前缀域约束需要独立形状 1 资源中的 u32 计数字段"),
        BindProblem::CounterAccess => ("B192", "requires prefix 的计数参数需要 read 或 inout 能力"),
        BindProblem::UnsupportedContract => ("B225",
                    "整域接口接受prefix域约束及same_length长度前提；值约束用于普通／cooperative函数"),
        BindProblem::Unproved => ("B193", "ensures prefix 未由本函数当前生产证明或有效输入能力支持"),
    };
    Some((code, message))
}

#[repr(u32)]
enum PrefixDeclarationMode { Require, BindEnsure, ProveInline }

#[repr(u32)]
enum PrefixPredicate { Prefix, SameLength, Index, Range, Nonzero, Other }

#[repr(C)]
struct PrefixDeclaration {
    data: ContractText,
    count: ContractText,
    field: ContractText,
    kind: ContractKind,
    predicate: PrefixPredicate,
}

#[repr(C)]
struct PrefixDeclarationProblem { index: u64, problem: BindProblem }

#[repr(C)]
struct PrefixDeclarationHost {
    bind: BindHost,
    read: unsafe extern "C" fn(*const c_void, u64) -> PrefixDeclaration,
    bytes: unsafe extern "C" fn(*const c_void, u64) -> u32,
    emit: unsafe extern "C" fn(*mut c_void, PrefixRow),
    emit_bound: unsafe extern "C" fn(*mut c_void, *const c_void, PrefixRow, u64),
}

unsafe extern "C" fn read_prefix_declaration(rows: *const c_void, index: u64) -> PrefixDeclaration {
    let row = unsafe { &*rows.cast::<FunctionContract>().add(index as usize) };
    let (predicate, data, count, field) = match &row.predicate {
        ContractPredicate::Prefix { data, count, field } =>
            (PrefixPredicate::Prefix, data.as_str(), count.as_str(), field.as_str()),
        ContractPredicate::SameLength { .. } => (PrefixPredicate::SameLength, "", "", ""),
        ContractPredicate::Index { value, resource } => (PrefixPredicate::Index, value.as_str(), resource.as_str(), ""),
        ContractPredicate::Range { value, .. } => (PrefixPredicate::Range, value.as_str(), "", ""),
        ContractPredicate::Nonzero(value) => (PrefixPredicate::Nonzero, value.as_str(), "", ""),
        _ => (PrefixPredicate::Other, "", "", ""),
    };
    PrefixDeclaration { data: data.into(), count: count.into(), field: field.into(), kind: row.kind, predicate }
}

unsafe extern "C" fn prefix_domain_bytes(program: *const c_void, domain: u64) -> u32 {
    unsafe { &*program.cast::<Program>() }.buffers[domain as usize].ty.size
}

unsafe extern "C" fn emit_bound_prefix(output: *mut c_void, rows: *const c_void, row: PrefixRow, index: u64) {
    let span = unsafe { &*rows.cast::<FunctionContract>().add(index as usize) }.span;
    unsafe { &mut *output.cast::<Vec<(PrefixRelation, Span)>>() }.push((row.into(), span));
}

unsafe extern "C" fn read_bound_prefix(rows: *const c_void, index: u64) -> PrefixRow {
    unsafe { &*rows.cast::<(PrefixRelation, Span)>().add(index as usize) }.0.into()
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::select_prefix_declarations"]
    fn select_prefix_declarations(
        rows: *const c_void, count: u64, mode: PrefixDeclarationMode, binding: *const c_void,
        program: *const c_void, scope: *const c_void, relations: *mut c_void, bound: *mut c_void,
        host: PrefixDeclarationHost,
    ) -> PrefixDeclarationProblem;
    #[link_name = "bootstrap.prefix_facts::prove_bound_prefixes"]
    fn prove_bound_prefixes(
        rows: *const c_void, count: u64, program: *const c_void, scope: *const c_void, output: *mut c_void,
        read: unsafe extern "C" fn(*const c_void, u64) -> PrefixRow,
        bytes: unsafe extern "C" fn(*const c_void, u64) -> u32,
        emit: unsafe extern "C" fn(*mut c_void, PrefixRow),
    ) -> PrefixDeclarationProblem;
}

fn declare_prefixes(
    program: &Program, env: &BTreeMap<String, Root>, d: &Definition, contracts: &[FunctionContract],
    mode: PrefixDeclarationMode, scope: *const c_void,
) -> Result<(Vec<PrefixRelation>, Vec<(PrefixRelation, Span)>)> {
    fn select<F: Fn(&str) -> Option<(usize, Access)>>(
        binding: BindContext<'_, F>, contracts: &[FunctionContract], mode: PrefixDeclarationMode,
        scope: *const c_void, output: &mut Vec<PrefixRelation>, bound: &mut Vec<(PrefixRelation, Span)>,
    ) -> PrefixDeclarationProblem {
        let host = PrefixDeclarationHost {
            bind: BindHost { paths: crate::ir::path_host(), buffer: contract_buffer::<F>, counter_type },
            read: read_prefix_declaration, bytes: prefix_domain_bytes,
            emit: emit_prefix_row, emit_bound: emit_bound_prefix,
        };
        unsafe { select_prefix_declarations(contracts.as_ptr().cast(), contracts.len() as u64, mode,
            std::ptr::from_ref(&binding).cast(), std::ptr::from_ref(binding.program).cast(), scope,
            std::ptr::from_mut(output).cast(), std::ptr::from_mut(bound).cast(), host) }
    }

    let binding = BindContext { program, binding: |name: &str| match env.get(name) {
        Some(Root::Data(index, access)) => Some((*index, *access)),
        _ => None,
    }};
    let mut output = Vec::new();
    let mut bound = Vec::new();
    let error = select(binding, contracts, mode, scope, &mut output, &mut bound);
    if let Some((code, message)) = bind_diagnostic(error.problem) {
        return d.source.fail(contracts[error.index as usize].span, code, message);
    }
    Ok((output, bound))
}

pub(super) fn requirements(
    program: &Program, env: &BTreeMap<String, Root>, d: &Definition, contracts: &[FunctionContract],
) -> Result<Vec<PrefixRelation>> {
    declare_prefixes(program, env, d, contracts, PrefixDeclarationMode::Require, std::ptr::null()).map(|(rows, _)| rows)
}

pub(super) fn declared_guarantees(
    program: &Program, env: &BTreeMap<String, Root>, d: &Definition, contracts: &[FunctionContract],
) -> Result<Vec<(PrefixRelation, Span)>> {
    declare_prefixes(program, env, d, contracts, PrefixDeclarationMode::BindEnsure, std::ptr::null())
        .map(|(_, bound)| bound)
}

pub(super) fn proved_inline_guarantees(
    program: &Program, env: &BTreeMap<String, Root>, d: &Definition, contracts: &[FunctionContract], facts: &Facts,
) -> Result<Vec<PrefixRelation>> {
    declare_prefixes(program, env, d, contracts, PrefixDeclarationMode::ProveInline, facts.scopes.0)
        .map(|(rows, _)| rows)
}

pub(super) fn proved_guarantees(
    program: &Program, d: &Definition, facts: &Facts, guarantees: &[(PrefixRelation, Span)],
) -> Result<Vec<PrefixRelation>> {
    let mut output = Vec::new();
    let error = unsafe {
        prove_bound_prefixes(guarantees.as_ptr().cast(), guarantees.len() as u64, std::ptr::from_ref(program).cast(),
            facts.scopes.0, std::ptr::from_mut(&mut output).cast(), read_bound_prefix, prefix_domain_bytes, emit_prefix_row)
    };
    if let Some((code, message)) = bind_diagnostic(error.problem) {
        return d.source.fail(guarantees[error.index as usize].1, code, message);
    }
    Ok(output)
}

#[repr(u32)]
enum ElementDeclarationState { End, Ready, Output, Path, Resource, Access, Member, IndexType, IndexTarget }

#[repr(C)]
struct ElementDeclaration {
    index: u64,
    binding: u64,
    target: u64,
    state: ElementDeclarationState,
}

#[repr(C)]
struct ElementDataset { binding: u64, found: u32, readable: u32 }

#[repr(C)]
struct ElementType { components: u64, numeric: u32 }

#[repr(C)]
struct ElementDeclarationHost {
    read: unsafe extern "C" fn(*const c_void, u64) -> PrefixDeclaration,
    dataset: unsafe extern "C" fn(*mut c_void, ContractText, u32) -> ElementDataset,
    member: unsafe extern "C" fn(*mut c_void, ContractText, u64) -> u32,
    selected: unsafe extern "C" fn(*const c_void) -> ElementType,
    component_u32: unsafe extern "C" fn(*const c_void, u64) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::bind_element_declaration"]
    fn bind_element_declaration(rows: *const c_void, count: u64, index: u64,
        context: *mut c_void, host: ElementDeclarationHost) -> ElementDeclaration;
}

struct ElementBinding<'a> {
    buffers: &'a [Buffer],
    env: &'a BTreeMap<String, Root>,
    source: &'a Source,
    contracts: &'a [FunctionContract],
    projected: Option<(Ty, Vec<usize>)>,
    diagnostic: Option<crate::ast::Diagnostic>,
}

unsafe extern "C" fn element_dataset(context: *mut c_void, text: ContractText, project: u32) -> ElementDataset {
    let context = unsafe { &mut *context.cast::<ElementBinding<'_>>() };
    let Some(Root::Data(binding, access)) = context.env.get(unsafe { text.as_str() }) else {
        return ElementDataset { binding: 0, found: 0, readable: 0 };
    };
    let readable = access.reads() && *access != Access::Atomic;
    if project != 0 && readable {
        let ty = context.buffers[*binding].ty.clone();
        let components = (0..ty.components.len()).collect();
        context.projected = Some((ty, components));
    }
    ElementDataset { binding: *binding as u64, found: 1, readable: u32::from(readable) }
}

unsafe extern "C" fn element_member(context: *mut c_void, field: ContractText, row: u64) -> u32 {
    let context = unsafe { &mut *context.cast::<ElementBinding<'_>>() };
    let (ty, components) = context.projected.as_mut().unwrap();
    match member_type(ty, unsafe { field.as_str() }, context.source, context.contracts[row as usize].span) {
        Ok((selected, indices)) => {
            *components = indices.into_iter().map(|index| components[index]).collect();
            *ty = selected;
            1
        }
        Err(diagnostic) => {
            context.diagnostic = Some(diagnostic);
            0
        }
    }
}

unsafe extern "C" fn element_selected(context: *const c_void) -> ElementType {
    let binding = unsafe { &*context.cast::<ElementBinding<'_>>() };
    let (ty, _) = binding.projected.as_ref().unwrap();
    ElementType { components: ty.components.len() as u64, numeric: u32::from(ty.is_numeric()) }
}

unsafe extern "C" fn element_component_u32(context: *const c_void, index: u64) -> u32 {
    let binding = unsafe { &*context.cast::<ElementBinding<'_>>() };
    let (ty, _) = binding.projected.as_ref().unwrap();
    u32::from(ty.components[index as usize].0 == Scalar::U32)
}

#[repr(C)]
struct ElementOrderHost {
    before: unsafe extern "C" fn(*const u64, *const u64, *const c_void) -> u32,
    swap: unsafe extern "C" fn(*mut c_void, u64, u64),
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::order_element_requirements"]
    fn order_element_requirements(facts: *mut c_void, count: u64, host: ElementOrderHost) -> u64;
}

unsafe extern "C" fn element_before(first: *const u64, second: *const u64, facts: *const c_void) -> u32 {
    let facts = unsafe { &*facts.cast::<Vec<ElementFact>>() };
    u32::from(facts[unsafe { *first } as usize] < facts[unsafe { *second } as usize])
}

unsafe extern "C" fn swap_elements(facts: *mut c_void, first: u64, second: u64) {
    unsafe { &mut *facts.cast::<Vec<ElementFact>>() }.swap(first as usize, second as usize);
}

pub(super) fn canonical_elements(mut requirements: Vec<ElementFact>) -> Vec<ElementFact> {
    let count = requirements.len() as u64;
    let unique = unsafe { order_element_requirements(std::ptr::from_mut(&mut requirements).cast(), count,
        ElementOrderHost { before: element_before, swap: swap_elements }) };
    requirements.truncate(unique as usize);
    requirements
}

pub(super) async fn element_requirements(world: &World, buffers: &[Buffer], env: &BTreeMap<String, Root>, instance: &crate::generics::Instance, contracts: &[FunctionContract]) -> Result<Vec<ElementFact>> {
    let d = &instance.definition;
    let mut context = ElementBinding { buffers, env, source: &d.source, contracts, projected: None, diagnostic: None };
    let mut requirements = Vec::new();
    let mut index = 0;
    loop {
        let declaration = unsafe { bind_element_declaration(contracts.as_ptr().cast(), contracts.len() as u64, index,
            std::ptr::from_mut(&mut context).cast(), ElementDeclarationHost {
                read: read_prefix_declaration, dataset: element_dataset, member: element_member,
                selected: element_selected, component_u32: element_component_u32,
            }) };
        use ElementDeclarationState as State;
        let error = match declaration.state {
            State::End => break,
            State::Ready => None,
            State::Output => Some("整域字段值条件声明实际输入前提；输出由完整真实写入推导"),
            State::Path => Some("整域字段值条件需要实际dataset共同元素的[*]字段选择"),
            State::Resource => Some("整域字段值条件需要实际dataset共同元素源"),
            State::Access => Some("共同输入字段需要普通read或inout访问"),
            State::Member => return Err(context.diagnostic.take().unwrap()),
            State::IndexType => Some("index字段需要u32标量或向量分量"),
            State::IndexTarget => Some("整域index需要独立dataset目标"),
        };
        let contract = &contracts[declaration.index as usize];
        if let Some(error) = error { return d.source.fail(contract.span, "B225", error); }

        let (ty, components) = context.projected.take().unwrap();
        let binding = declaration.binding as usize;
        let data = &buffers[binding].ty;
        match &contract.predicate {
            ContractPredicate::Nonzero(_) => {
                contracts::validate_nonzero_type(&ty, &d.source, contract.span)?;
                let mut proof = bounds::Proof::default();
                for component in components { proof.mark_nonzero(component); }
                append_element_contracts(&proof, binding, data, false, None, &mut requirements);
            }
            ContractPredicate::Index { .. } => {
                let target = declaration.target as usize;
                requirements.extend(components.into_iter().map(|component| ElementFact::Index {
                    binding, offset: data.components[component].1, target,
                }));
            }
            ContractPredicate::Range { intervals, .. } => {
                let scalar = bounds::range_scalar(&ty, &d.source, contract.span)?;
                let constants = unsafe { world.call(outputs::range_constants(world, instance.into(),
                    &LexicalScope::Function(instance.clone()), Some(scalar), intervals, contract.span)).await }?;
                let intervals = bounds::numeric_intervals(scalar, constants.iter().map(|(a,b)| (a.bits[0],b.bits[0])), &d.source, contract.span)?;
                requirements.extend(components.into_iter().map(|component| ElementFact::Range(ElementRange {
                    binding, offset: data.components[component].1, scalar, intervals: intervals.clone(), known_bits: (0,0),
                })));
            }
            _ => unreachable!(),
        }
        index = declaration.index + 1;
    }
    Ok(canonical_elements(requirements))
}

#[repr(C)]
struct ElementContractField {
    span: ElementComponentSpan,
    scalar: *const Scalar,
}

#[repr(C)]
struct ElementContractBuffer {
    layout: *const Ty,
    width: usize,
    empty: u32,
    count: u32,
}

impl ElementContractBuffer {
    fn new(layout: &Ty, count: Option<u32>) -> Self {
        Self { layout, width: layout.components.len(), empty: u32::from(count == Some(0)), count: count.unwrap_or(0) }
    }
}

#[repr(C)]
struct ElementContractFact {
    binding: usize,
    word: u32,
    index: u32,
    target: usize,
    scalar: *const Scalar,
    known: [Bits; 2],
    ranges: *const c_void,
    count: usize,
}

#[repr(C)]
pub(super) struct ElementProofView {
    pub(super) ranges: *const crate::ir::scalar_ranges::BitRange,
    pub(super) count: usize,
    pub(super) domains: *const c_void,
    pub(super) nonzero: u32,
}

#[repr(C)]
pub(super) struct ElementProjectionSlots {
    pub(super) ranges: *mut c_void,
    pub(super) domains: *mut c_void,
}

#[repr(C)]
pub(super) struct ElementTarget {
    pub(super) ranges: *const crate::ir::scalar_ranges::BitRange,
    pub(super) count: usize,
    pub(super) domains: *mut c_void,
}

#[repr(C)]
pub(super) struct ElementProjectionHost {
    pub(super) context: *mut c_void,
    pub(super) target: unsafe extern "C" fn(*mut c_void, usize) -> ElementTarget,
    pub(super) prepare: unsafe extern "C" fn(*mut bounds::Proof, usize, usize) -> ElementProjectionSlots,
    pub(super) nonzero: unsafe extern "C" fn(*mut bounds::Proof, usize),
}

#[repr(C)]
struct ElementContractInput {
    environment: *const Program,
    requirement: unsafe extern "C" fn(*const ElementFact, usize) -> ElementContractFact,
    buffer: unsafe extern "C" fn(*const Program, usize) -> ElementContractBuffer,
    field: unsafe extern "C" fn(*const Ty, usize) -> ElementContractField,
    range: unsafe extern "C" fn(*const c_void, usize) -> crate::ir::scalar_ranges::BitRange,
}

impl ElementContractInput {
    fn new(environment: &Program) -> Self {
        Self {
            environment,
            requirement: element_contract_fact,
            buffer: element_contract_buffer,
            field: element_contract_field,
            range: read_element_requirement_range,
        }
    }
}

#[repr(C)]
struct ElementProofWrite {
    initialize: unsafe extern "C" fn(*mut bounds::Proof),
    range_slot: unsafe extern "C" fn(*mut bounds::Proof, usize) -> *mut c_void,
    domain_slot: unsafe extern "C" fn(*mut bounds::Proof, usize) -> *mut c_void,
    nonzero: unsafe extern "C" fn(*mut bounds::Proof, usize),
}

#[repr(C)]
struct ElementProofRead {
    component: unsafe extern "C" fn(*const bounds::Proof, usize) -> ElementProofView,
    same_length: unsafe extern "C" fn(*const Program, usize, usize) -> u32,
}

#[repr(C)]
struct ElementContractOutput {
    context: *mut c_void,
    writes: *mut c_void,
    next: unsafe extern "C" fn(*mut c_void) -> PrefixWrite,
    emit: unsafe extern "C" fn(*mut c_void, ElementContractFact),
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::assume_element_contracts"]
    fn assume_element_contracts(proofs: ElementProofTree, required: *const ElementFact, count: usize,
        input: ElementContractInput, write: ElementProofWrite);
    #[link_name = "bootstrap.prefix_facts::prove_element_contracts"]
    fn prove_element_contracts(proofs: ElementProofTree, required: *const ElementFact, count: usize,
        input: ElementContractInput, read: ElementProofRead) -> u32;
    #[link_name = "bootstrap.prefix_facts::emit_element_contracts"]
    fn emit_element_contracts(proof: *const bounds::Proof, binding: usize, layout: ElementContractBuffer,
        indices: u32, field: unsafe extern "C" fn(*const Ty, usize) -> ElementContractField,
        component: unsafe extern "C" fn(*const bounds::Proof, usize) -> ElementProofView, output: ElementContractOutput);
    #[link_name = "bootstrap.prefix_facts::proof_element_covers"]
    fn proof_element_covers(proof: ElementProofView, scalar: &Scalar, known: crate::ir::scalar_ranges::BitPattern,
        required: crate::ir::scalar_ranges::RangeInput) -> u32;
    #[link_name = "bootstrap.prefix_facts::restrict_element_proof"]
    fn restrict_element_proof(slot: *mut c_void, required: crate::ir::scalar_ranges::RangeInput);
    #[link_name = "bootstrap.prefix_facts::proof_element_ranges"]
    pub(super) fn proof_element_ranges(proof: ElementProofView, scalar: &Scalar, output: *mut c_void);
    #[link_name = "bootstrap.prefix_facts::proof_element_hull"]
    fn proof_element_hull(proof: ElementProofView, scalar: &Scalar) -> crate::ir::scalar_ranges::BitRange;
    #[link_name = "bootstrap.prefix_facts::project_element_domains"]
    pub(super) fn project_element_domains(proof: *mut bounds::Proof, component: usize,
        original: *const bounds::domain_store::Domains, output: ElementProjectionSlots,
        host: ElementProjectionHost);
    #[link_name = "bootstrap.prefix_facts::project_element_facts"]
    pub(super) fn project_element_facts(proof: *mut bounds::Proof, original: ProofFieldInput,
        components: *const usize, count: usize, width: usize, host: ElementProjectionHost);
}

#[repr(C)]
pub(super) struct ApplicationElementSource {
    pub(super) layout: *const Ty,
    pub(super) root_offset: u32,
    pub(super) empty: u32,
}

#[repr(C)]
pub(super) struct ApplicationElementStep {
    pub(super) next: usize,
    pub(super) binding: usize,
    pub(super) component: usize,
    pub(super) present: u32,
}

#[repr(C)]
struct ApplicationElementInput {
    data: *const c_void,
    source: unsafe extern "C" fn(*const c_void, usize) -> ApplicationElementSource,
    field: unsafe extern "C" fn(*const Ty, usize) -> ElementContractField,
    requirement: unsafe extern "C" fn(*const ElementFact, usize) -> ElementContractFact,
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::next_application_element_requirement"]
    fn next_application_element_requirement(
        requirements: *const ElementFact, count: usize, start: usize, input: ApplicationElementInput,
    ) -> ApplicationElementStep;
    #[link_name = "bootstrap.prefix_facts::prove_application_element"]
    fn prove_application_element(
        requirements: *const ElementFact, at: usize, proof: ElementProofView,
        requirement: unsafe extern "C" fn(*const ElementFact, usize) -> ElementContractFact,
        range: unsafe extern "C" fn(*const c_void, usize) -> crate::ir::scalar_ranges::BitRange,
        context: *mut c_void, index: unsafe extern "C" fn(*mut c_void, usize) -> u32,
    ) -> u32;
}

pub(super) fn application_element_step(
    requirements: &[ElementFact], start: usize, data: &[application::DataReference],
    source: unsafe extern "C" fn(*const c_void, usize) -> ApplicationElementSource,
) -> ApplicationElementStep {
    let input = ApplicationElementInput {
        data: std::ptr::from_ref(&data).cast(),
        source,
        field: element_contract_field,
        requirement: element_contract_fact,
    };
    unsafe { next_application_element_requirement(requirements.as_ptr(), requirements.len(), start, input) }
}

pub(super) fn application_element_proven<F: Fn(usize) -> bool>(
    requirements: &[ElementFact], at: usize, proof: &bounds::Proof, mut test_index: F,
) -> bool {
    unsafe extern "C" fn index<F: Fn(usize) -> bool>(context: *mut c_void, target: usize) -> u32 {
        let apply = unsafe { &*context.cast::<F>() };
        u32::from(apply(target))
    }

    let proven = unsafe {
        prove_application_element(requirements.as_ptr(), at, proof.element_view(0),
            element_contract_fact, read_element_requirement_range,
            std::ptr::from_mut(&mut test_index).cast(), index::<F>)
    };
    proven != 0
}

unsafe extern "C" fn element_contract_field(ty: *const Ty, component: usize) -> ElementContractField {
    let (scalar, word) = &unsafe { &*ty }.components[component];
    ElementContractField { span: ElementComponentSpan { word: *word, bytes: scalar.size() }, scalar }
}

unsafe extern "C" fn element_contract_fact(rows: *const ElementFact, index: usize) -> ElementContractFact {
    match unsafe { &*rows.add(index) } {
        ElementFact::Range(range) => ElementContractFact {
            binding: range.binding, word: range.offset, index: 0, target: 0, scalar: &range.scalar,
            known: [range.known_bits.0, range.known_bits.1],
            ranges: std::ptr::from_ref(&range.intervals).cast(), count: range.intervals.len(),
        },
        ElementFact::Index { binding, offset, target } => ElementContractFact {
            binding: *binding, word: *offset, index: 1, target: *target, scalar: std::ptr::null(),
            known: [0, 0], ranges: std::ptr::null(), count: 0,
        },
    }
}

unsafe extern "C" fn read_element_requirement_range(intervals: *const c_void, index: usize) -> crate::ir::scalar_ranges::BitRange {
    let ranges = unsafe { &*intervals.cast::<Vec<(Bits, Bits)>>() };
    ranges[index].into()
}

unsafe extern "C" fn element_contract_buffer(program: *const Program, binding: usize) -> ElementContractBuffer {
    let Buffer { ty, count, .. } = &unsafe { &*program }.buffers[binding];
    ElementContractBuffer::new(ty, *count)
}

unsafe extern "C" fn element_same_length(program: *const Program, binding: usize, target: usize) -> u32 {
    u32::from(unsafe { &*program }.same_length(binding, target))
}

unsafe extern "C" fn initialize_element_proof(proof: *mut bounds::Proof) {
    unsafe { proof.write(bounds::Proof::default()) };
}

unsafe extern "C" fn element_range_slot(proof: *mut bounds::Proof, component: usize) -> *mut c_void {
    unsafe { &mut *proof }.element_range_slot(component)
}

unsafe extern "C" fn element_domain_slot(proof: *mut bounds::Proof, component: usize) -> *mut c_void {
    unsafe { &mut *proof }.element_domain_slot(component)
}

pub(super) unsafe extern "C" fn mark_element_nonzero(proof: *mut bounds::Proof, component: usize) {
    unsafe { &mut *proof }.mark_nonzero(component);
}

unsafe extern "C" fn element_proof_view(proof: *const bounds::Proof, component: usize) -> ElementProofView {
    unsafe { &*proof }.element_view(component)
}

fn decode_element_range(fact: ElementContractFact) -> ElementRange {
    let ElementContractFact { binding, word: offset, scalar, known: [mask, value], ranges, count, .. } = fact;
    // B borrows its projected range storage through this transfer.
    let intervals = unsafe { std::slice::from_raw_parts(ranges.cast::<crate::ir::scalar_ranges::BitRange>(), count) };
    ElementRange {
        binding, offset, scalar: unsafe { *scalar }, intervals: intervals.iter().copied().map(Into::into).collect(),
        known_bits: (mask, value),
    }
}

unsafe extern "C" fn collect_element_output(context: *mut c_void, fact: ElementContractFact) {
    let output = unsafe { &mut *context.cast::<Vec<ElementFact>>() };
    let fact = if fact.index != 0 {
        ElementFact::Index { binding: fact.binding, offset: fact.word, target: fact.target }
    } else {
        ElementFact::Range(decode_element_range(fact))
    };
    output.push(fact);
}

pub(super) fn element_ranges(proof: &bounds::Proof, binding: usize, ty: &Ty) -> Vec<ElementRange> {
    unsafe extern "C" fn append(context: *mut c_void, fact: ElementContractFact) {
        let ranges = unsafe { &mut *context.cast::<Vec<ElementRange>>() };
        ranges.push(decode_element_range(fact));
    }

    let mut ranges = Vec::new();
    unsafe {
        emit_element_contracts(proof, binding, ElementContractBuffer::new(ty, None), 0,
            element_contract_field, element_proof_view, ElementContractOutput {
                context: std::ptr::from_mut(&mut ranges).cast(), writes: std::ptr::null_mut(),
                next: next_prefix_write::<std::collections::btree_set::Iter<'_, (u32, u32)>>, emit: append,
            });
    }
    ranges
}


pub(super) fn append_element_contracts(
    proof: &bounds::Proof, binding: usize, ty: &Ty, indices: bool,
    writes: Option<&BTreeSet<(u32, u32)>>, facts: &mut Vec<ElementFact>,
) {
    let mut writes = writes.map(BTreeSet::iter);
    unsafe {
        emit_element_contracts(proof, binding, ElementContractBuffer::new(ty, None), u32::from(indices),
            element_contract_field, element_proof_view, ElementContractOutput {
                context: std::ptr::from_mut(facts).cast(),
                writes: writes.as_mut().map_or(std::ptr::null_mut(), |iter| std::ptr::from_mut(iter).cast()),
                next: next_prefix_write::<std::collections::btree_set::Iter<'_, (u32, u32)>>,
                emit: collect_element_output,
            });
    }
}

pub(super) fn element_range_covers(
    proof: ElementProofView, scalar: Scalar, intervals: &[(Bits, Bits)], bits: (Bits, Bits),
) -> bool {
    unsafe { proof_element_covers(proof, &scalar, bits.into(), crate::ir::scalar_ranges::RangeInput::borrowed(&intervals)) != 0 }
}

pub(super) fn constrain_element_range(slot: *mut c_void, intervals: &[(Bits, Bits)]) {
    unsafe { restrict_element_proof(slot, crate::ir::scalar_ranges::RangeInput::borrowed(&intervals)) };
}

pub(super) fn element_hull(proof: ElementProofView, scalar: Scalar) -> (Bits, Bits) {
    unsafe { proof_element_hull(proof, &scalar) }.into()
}

#[repr(C)]
struct CapturedElementLayout {
    root: *const Ty,
    projected: *const Ty,
    width: usize,
    binding: usize,
    targets: usize,
    base: u32,
}

#[repr(C)]
struct CapturedElementHost {
    field: unsafe extern "C" fn(*const Ty, usize) -> ElementContractField,
    observe: unsafe extern "C" fn(*const Value, usize, *mut bounds::ScalarRanges) -> *const c_void,
    index_known: unsafe extern "C" fn(*const c_void, usize, usize, Bits, u32) -> u32,
    emit: unsafe extern "C" fn(*mut c_void, ElementContractFact),
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::collect_captured_elements"]
    fn collect_captured_elements(
        layout: CapturedElementLayout, model: *const Value, context: *const c_void,
        output: *mut c_void, host: CapturedElementHost,
    );
}

pub(super) fn captured_elements<F: Fn(usize, usize, Option<Bits>) -> bool>(
    root: &Ty, (base, projected): (u32, &Ty), binding: usize, targets: usize, model: &Value,
    index: F, output: &mut Vec<ElementFact>,
) {
    unsafe extern "C" fn observe(
        model: *const Value, component: usize, range: *mut bounds::ScalarRanges,
    ) -> *const c_void {
        let model = unsafe { &*model };
        // Transfer the canonical range to B's slot; B releases it after publication.
        unsafe { range.write(model.component_ranges(component)); }
        model.proof.element_view(component).domains
    }

    unsafe extern "C" fn index_known<F: Fn(usize, usize, Option<Bits>) -> bool>(
        context: *const c_void, component: usize, target: usize, upper: Bits, present: u32,
    ) -> u32 {
        let test = unsafe { &*context.cast::<F>() };
        u32::from(test(component, target, (present != 0).then_some(upper)))
    }

    let layout = CapturedElementLayout { root, projected, width: projected.components.len(), binding, targets, base };
    let host = CapturedElementHost { field: element_contract_field, observe, index_known: index_known::<F>, emit: collect_element_output };
    unsafe { collect_captured_elements(layout, model, std::ptr::from_ref(&index).cast(),
        std::ptr::from_mut(output).cast(), host); }
}

struct ElementPublication<'a> {
    program: &'a Program,
    writes: Option<&'a BTreeMap<usize, BTreeSet<(u32, u32)>>>,
    output: Vec<ElementFact>,
}

unsafe extern "C" fn publish_element_proof(context: *mut c_void, binding: usize, proof: *const bounds::Proof) {
    let selected = unsafe { &mut *context.cast::<ElementPublication<'_>>() };
    let regions = selected.writes.and_then(|writes| writes.get(&binding));
    if selected.writes.is_some() && regions.is_none() { return; }
    let ty = &selected.program.buffers[binding].ty;
    append_element_contracts(unsafe { &*proof }, binding, ty, true, regions, &mut selected.output);
}

impl Facts {
    pub fn assume_elements(&mut self, program: &Program) {
        let tree = ElementProofTree::new(std::ptr::from_mut(&mut self.elements));
        let required = &program.element_requirements;
        unsafe {
            assume_element_contracts(tree, required.as_ptr(), required.len(), ElementContractInput::new(program),
                ElementProofWrite {
                    initialize: initialize_element_proof,
                    range_slot: element_range_slot,
                    domain_slot: element_domain_slot,
                    nonzero: mark_element_nonzero,
                });
        }
    }
    pub fn element_facts(
        &self, program: &Program, writes: Option<&BTreeMap<usize, BTreeSet<(u32, u32)>>>,
    ) -> Vec<ElementFact> {
        let mut publication = ElementPublication { program, writes, output: Vec::new() };
        unsafe { self.elements.visit(std::ptr::from_mut(&mut publication).cast(), publish_element_proof) };
        canonical_elements(publication.output)
    }
    pub fn prove_elements(&self, program: &Program, required: &[ElementFact], source: &Source, span: Span) -> Result<()> {
        let tree = ElementProofTree::new(std::ptr::from_ref(&self.elements));
        let accepted = unsafe {
            prove_element_contracts(tree, required.as_ptr(), required.len(), ElementContractInput::new(program),
                ElementProofRead { component: element_proof_view, same_length: element_same_length })
        };
        if accepted == 0 { return source.fail(span, "B226", "整域调用前尚未证明共同字段的数值／目标索引前提"); }
        Ok(())
    }
}

/// 集合输入的 prefix 是域表达式；裸字段／输出仍由既有集合类型规则检查。
pub(super) fn input(program:&Program,env:&BTreeMap<String,Root>,expr:&Expr,d:&Definition,facts:&Facts)->Result<(Expr,Option<PrefixCount>)> {
 let source=unsafe {collective_prefix_input(expr.signature_node())};
 match source.kind {
  CollectivePrefixKind::Plain=>Ok((expr.clone(),None)),
  CollectivePrefixKind::Arity=>d.source.fail(expr.span(),"B194","集合前缀域需要 dataset 和计数字段"),
  CollectivePrefixKind::WrongName=>d.source.fail(expr.child::<crate::syntax::wire::ExprNode>(source.root).span(),"B194","集合前缀域需要命名 dataset"),
  CollectivePrefixKind::Prefix=>{
   let value:Expr=expr.child(source.root);
   let Some(Root::Data(domain,_))=env.get(expr.source_view().text(source.name))else{return d.source.fail(value.span(),"B194","集合前缀域需要命名 dataset");};
   let count=resolve(program,env,*domain,&expr.child(source.count),d,facts)?;
   Ok((value,Some(count)))
  }
 }
}
pub(super) fn field(
    program: &Program,
    env: &BTreeMap<String, Root>,
    expr: &Expr,
    d: &Definition,
    facts: &Facts,
    scalar: Scalar,
) -> Result<(usize, u32, Access, Option<PrefixCount>)> {
    let (binding, word, access, prefix, ty) = typed_field(program, env, expr, d, facts)?;
    if ty != Ty::scalar(scalar) {
        return d
            .source
            .fail(expr.span(), "B175", format!("集合运算字段需要 {scalar:?}"));
    }
    Ok((binding, word, access, prefix))
}
struct FieldInitialization<'a> {program:&'a Program,facts:&'a Facts,binding:usize,word:u32,ty:&'a Ty}
unsafe extern "C" fn field_initialized(context:*const std::ffi::c_void,index:u64)->u32 {
 let context=unsafe {&*context.cast::<FieldInitialization<'_>>()};
 u32::from(context.facts.initialized(context.program,context.binding,context.word+context.ty.components[index as usize].1))
}
pub(super) fn typed_field(program:&Program,env:&BTreeMap<String,Root>,expr:&Expr,d:&Definition,facts:&Facts)->Result<(usize,u32,Access,Option<PrefixCount>,Ty)> {
 if unsafe {collective_field_syntax(expr.signature_node())}.member==0 {
  return d.source.fail(expr.span(),"B172","集合输入需要 dataset.field 或 prefix(dataset,count.field).field");
 }
 let (binding,word,access,ty,prefix)=collective_projection(expr,d,expr.span(),|base| {
  let (value,prefix)=input(program,env,base,d,facts)?;
  let source=unsafe {collective_field_syntax(value.signature_node())};
  if source.named==0 {return d.source.fail(expr.span(),"B172","集合运算参数必须是命名数据集字段");}
  let (binding,access,ty)=collective_root(program,env,value.source_view().text(source.name),d,expr.span())?;
  Ok((binding,0,access,ty,prefix))
 })?;
 let context=FieldInitialization {program,facts,binding,word,ty};
 let access=unsafe {collective_read_access(access,ty.components.len() as u64,(&context as *const FieldInitialization<'_>).cast(),field_initialized)};
 Ok((binding,word,access,prefix,ty.clone()))
}

/// 集合阶段只读取源字段并写目标的真实分量；同一独占记录的不同字不发生别名。
pub(super) fn fields_overlap(
    source: usize,
    source_word: u32,
    source_ty: &Ty,
    target: usize,
    target_word: u32,
    target_ty: &Ty,
) -> bool {
    source == target
        && source_ty.components.iter().any(|(_, a)| {
            target_ty
                .components
                .iter()
                .any(|(_, b)| source_word + *a == target_word + *b)
        })
}

// A Count field records which original resource projections have a valid prefix.
// These are compile-time facts, never access rights or runtime owners.
pub(super) fn domain(data: &application::DataReference) -> view::Borrow {
    view::Borrow::projection(view::resource_borrow(&data.data), data.projection.clone())
}
#[repr(C)]
struct CoverageBorrow {
    sources: view::BorrowEdgeGroup,
    inputs: view::BorrowEdgeGroup,
    calls: view::BorrowEdgeGroup,
    empty: u32,
}

#[repr(u32)]
enum CoverageKind { Excluded, Root, Projection }

#[repr(C)]
struct CoverageSource {
    parent: *const view::Borrow,
    fields: *const usize,
    count: usize,
    kind: CoverageKind,
}

type CoverageClause = std::mem::ManuallyDrop<bounds::Clause>;

#[repr(C)]
struct CoverageHost {
    borrow_edges: extern "C" fn(&view::Borrow) -> CoverageBorrow,
    source: extern "C" fn(&view::Source) -> CoverageSource,
    same_source: extern "C" fn(&view::Source, &view::Source) -> u32,
    input_order: extern "C" fn(&view::LoopInput, &view::LoopInput) -> i32,
    call_order: extern "C" fn(&view_contracts::CallResult, &view_contracts::CallResult) -> i32,
    unconditional: extern "C" fn() -> bounds::Clause,
    implied: extern "C" fn(CoverageClause, CoverageClause, &bounds::Clause) -> u32,
}

extern "C" fn coverage_edges(borrow: &view::Borrow) -> CoverageBorrow {
    CoverageBorrow {
        sources: (&borrow.sources).into(),
        inputs: (&borrow.inputs).into(),
        calls: (&borrow.calls).into(),
        empty: u32::from(borrow.empty()),
    }
}

extern "C" fn coverage_source(source: &view::Source) -> CoverageSource {
    let kind = match source {
        view::Source::Unresolved | view::Source::External | view::Source::Inactive => CoverageKind::Excluded,
        view::Source::Projection { parent, fields } => {
            return CoverageSource {
                parent: &**parent, fields: fields.as_ptr(), count: fields.len(),
                kind: CoverageKind::Projection,
            };
        }
        _ => CoverageKind::Root,
    };
    CoverageSource { parent: std::ptr::null(), fields: std::ptr::null(), count: 0, kind }
}

extern "C" fn coverage_equal(left: &view::Source, right: &view::Source) -> u32 {
    u32::from(left == right)
}

extern "C" fn coverage_order<K: Ord>(left: &K, right: &K) -> i32 {
    left.cmp(right) as i32
}

extern "C" fn coverage_unconditional() -> bounds::Clause {
    bounds::Clause::default()
}

extern "C" fn coverage_implied(available: CoverageClause, when: CoverageClause, path: &bounds::Clause) -> u32 {
    u32::from(bounds::Condition::guard((*available).clone()).truth_in(&bounds::Clause::both(path, &when)) == Some(true))
}

#[repr(C)]
struct PrefixWrite { start: u32, end: u32, present: u32 }

unsafe extern "C" fn next_prefix_write<'a, I: Iterator<Item = &'a (u32, u32)>>(writes: *mut c_void) -> PrefixWrite {
    match unsafe { &mut *writes.cast::<I>() }.next() {
        Some(&(start, end)) => PrefixWrite { start, end, present: 1 },
        None => PrefixWrite { start: 0, end: 0, present: 0 },
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::covers_application"]
    fn covers_application(known: &view::Borrow, required: &view::Borrow, path: &bounds::Clause, host: CoverageHost) -> u32;

    #[link_name = "bootstrap.prefix_facts::proves_domain"]
    fn proves_domain(
        scope: *const c_void, rows: *const c_void, count: u64,
        read: unsafe extern "C" fn(*const c_void, u64) -> PrefixRow,
        required: PrefixRow, domain_bytes: u32, writes: *mut c_void,
        next: unsafe extern "C" fn(*mut c_void) -> PrefixWrite,
    ) -> u32;
}

const COVERAGE_HOST: CoverageHost = CoverageHost {
    borrow_edges: coverage_edges,
    source: coverage_source,
    same_source: coverage_equal,
    input_order: coverage_order,
    call_order: coverage_order,
    unconditional: coverage_unconditional,
    implied: coverage_implied,
};

pub(super) fn covers(known: &view::Borrow, required: &view::Borrow, path: &bounds::Clause) -> bool {
    unsafe { covers_application(known, required, path, COVERAGE_HOST) != 0 }
}

pub(super) fn holds_domain(builder: &Builder<'_>, required: PrefixRelation) -> bool {
    let scope = builder.prefix_facts.map_or(std::ptr::null_mut(), |scope| scope.0);
    let rows = &builder.program.prefix_requirements;
    let writes = builder.memory_regions.get(&required.count.binding).into_iter()
        .flat_map(|(_, writes)| writes.keys());
    fn prove<'a, I: Iterator<Item = &'a (u32, u32)>>(
        scope: *const c_void, rows: &[PrefixRelation], required: PrefixRelation, bytes: u32, mut writes: I,
    ) -> bool {
        unsafe {
            proves_domain(scope, rows.as_ptr().cast(), rows.len() as u64, read_prefix_row,
                required.into(), bytes, std::ptr::from_mut(&mut writes).cast(), next_prefix_write::<I>) != 0
        }
    }
    prove(scope, rows, required, builder.program.buffers[required.domain].ty.size, writes)
}

pub(super) use super::view::PrefixFields as Fields;

#[derive(Default)]
struct JoinedPrefixFields {
    output: Fields,
    missing: view::Borrow,
}

unsafe extern "C" fn collect_prefix_field(
    result: &mut JoinedPrefixFields, word: u32, left: *const view::Borrow, right: *const view::Borrow,
    choice: Option<&bounds::Condition>,
) {
    let joined = match choice {
        Some(choice) => {
            let left = unsafe { left.as_ref() }.unwrap_or(&result.missing);
            let right = unsafe { right.as_ref() }.unwrap_or(&result.missing);
            left.clone().selected(choice, right)
        }
        None => view::common_prefix_borrow(unsafe { &*left }, unsafe { &*right }),
    };
    if !joined.empty() { *result.output.field(word) = joined; }
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::join_prefix_fields"]
    fn join_prefix_fields(
        left: view::PrefixFieldTree, right: view::PrefixFieldTree, output: &mut JoinedPrefixFields,
        choice: Option<&bounds::Condition>,
        emit: unsafe extern "C" fn(&mut JoinedPrefixFields, u32, *const view::Borrow, *const view::Borrow, Option<&bounds::Condition>),
    );
}

pub(super) fn join_fields(left: &Fields, right: &Fields, choice: Option<&bounds::Condition>) -> Fields {
    let mut result = JoinedPrefixFields::default();
    unsafe { join_prefix_fields(left.tree(), right.tree(), &mut result, choice, collect_prefix_field) };
    result.output
}

#[repr(C)]
struct CapturedLayout { ty: *const Ty, facts: view::PrefixFieldTree, base: u32, readable_single: u32 }

#[repr(C)]
struct CapturedType { fields: usize, bytes: u32 }

#[repr(C)]
struct CapturedField { ty: *const Ty, offset: u32 }

#[repr(C)]
struct CapturedRegion { domain: usize, ty: *const Ty, start: u32, projected: u32 }

#[repr(C)]
struct CapturedVisit { region: CapturedRegion, counters: *mut c_void, count: usize, rows: *mut c_void }

#[repr(C)]
struct CapturedHost {
    capture: unsafe extern "C" fn(*const c_void, usize) -> CapturedLayout,
    type_layout: extern "C" fn(&Ty) -> CapturedType,
    field: extern "C" fn(&Ty, usize) -> CapturedField,
    counter_type: unsafe extern "C" fn(*const Ty) -> u32,
    project: unsafe extern "C" fn(*const c_void, *const view::Borrow, usize, CapturedVisit),
    emit: unsafe extern "C" fn(*const c_void, PrefixRow),
}

struct CapturedPrefixes<'a> {
    parameters: &'a [(Access, &'a application::DataReference)],
    path: &'a bounds::Clause,
    output: *mut Vec<PrefixRelation>,
}

impl CapturedPrefixes<'_> {
    const HOST: CapturedHost = CapturedHost {
        capture: Self::capture,
        type_layout: Self::type_layout,
        field: Self::field,
        counter_type,
        project: Self::project,
        emit: Self::emit,
    };

    unsafe extern "C" fn capture(context: *const c_void, binding: usize) -> CapturedLayout {
        let context = unsafe { &*context.cast::<Self>() };
        let (access, data) = context.parameters[binding];
        let (base, ty) = data.element_layout();
        CapturedLayout { ty, facts: data.prefixes.tree(), base, readable_single: u32::from(data.count == Some(1) && access.reads()) }
    }

    extern "C" fn type_layout(ty: &Ty) -> CapturedType {
        CapturedType { fields: ty.fields.len(), bytes: ty.size }
    }

    extern "C" fn field(ty: &Ty, index: usize) -> CapturedField {
        let (_, offset, ty) = &ty.fields[index];
        CapturedField { ty: ty.as_ref(), offset: *offset }
    }

    unsafe extern "C" fn project(context: *const c_void, parent: *const view::Borrow, field: usize, visit: CapturedVisit) {
        let input = unsafe { &*context.cast::<Self>() };
        let resource = if let Some(parent) = unsafe { parent.as_ref() } {
            Cow::Owned(view::Borrow::projection(parent.clone(), vec![field]))
        } else {
            let data = input.parameters[visit.region.domain].1;
            let root = view::resource_borrow_ref(&data.data);
            if data.projection.is_empty() { root }
            else { Cow::Owned(view::Borrow::projection(root.into_owned(), data.projection.clone())) }
        };
        unsafe { collect_captured_region(context, &resource, input.path, visit, Self::HOST, COVERAGE_HOST) };
    }

    unsafe extern "C" fn emit(context: *const c_void, row: PrefixRow) {
        let context = unsafe { &*context.cast::<Self>() };
        unsafe { &mut *context.output }.push(row.into());
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::collect_captured_prefixes"]
    fn collect_captured_prefixes(context: *const c_void, count: usize, host: CapturedHost);

    #[link_name = "bootstrap.prefix_facts::collect_captured_region"]
    fn collect_captured_region(
        context: *const c_void, resource: &view::Borrow, path: &bounds::Clause,
        visit: CapturedVisit, host: CapturedHost, coverage: CoverageHost,
    );
}

pub(super) fn captured_requirements(parameters: &[(Access, &application::DataReference)], path: &bounds::Clause) -> Vec<PrefixRelation> {
    let mut result = Vec::new();
    let context = CapturedPrefixes { parameters, path, output: &mut result };
    unsafe { collect_captured_prefixes(std::ptr::from_ref(&context).cast(), parameters.len(), CapturedPrefixes::HOST) };
    result
}

pub(super) struct PrefixPublication {
    pub(super) binding: usize,
    pub(super) facts: Vec<(u32, usize)>,
}

struct PublicationInput<'a> {
    data: &'a [application::DataReference],
    output: *mut Vec<PrefixPublication>,
}

#[repr(C)]
struct PublicationBatch { output: *mut PrefixPublication, base: u32 }

#[repr(C)]
struct PublicationHost {
    begin: unsafe extern "C" fn(*const c_void, u64) -> PublicationBatch,
    emit: extern "C" fn(&mut PrefixPublication, u64, u32),
}

impl PublicationInput<'_> {
    unsafe extern "C" fn begin(context: *const c_void, binding: u64) -> PublicationBatch {
        let input = unsafe { &*context.cast::<Self>() };
        let binding = binding as usize;
        let base = input.data[binding].element_layout().0;
        let output = unsafe { &mut *input.output };
        let index = output.len();
        output.push(PrefixPublication { binding, facts: Vec::new() });
        PublicationBatch { output: &mut output[index], base }
    }

    extern "C" fn emit(output: &mut PrefixPublication, binding: u64, word: u32) {
        output.facts.push((word, binding as usize));
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::group_prefix_publications"]
    fn group_prefix_publications(
        rows: *const c_void, count: usize, bindings: usize,
        read: unsafe extern "C" fn(*const c_void, u64) -> PrefixRow,
        context: *const c_void, host: PublicationHost,
    );
}

pub(super) fn application_guarantees(data: &[application::DataReference], rows: &[PrefixRelation]) -> Vec<PrefixPublication> {
    let mut output = Vec::new();
    let input = PublicationInput { data, output: &mut output };
    let host = PublicationHost { begin: PublicationInput::begin, emit: PublicationInput::emit };
    unsafe { group_prefix_publications(rows.as_ptr().cast(), rows.len(), data.len(), read_prefix_row,
        std::ptr::from_ref(&input).cast(), host) };
    output
}
