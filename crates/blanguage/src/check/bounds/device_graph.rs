use super::{
    EqualityRoots, Fact, Facts, IndexDomain, IntegerExpression, Operand, ValueIdentity,
    codec::ConditionNodes,
};
use crate::{compiler::GraphWork, ir::Scalar};
use std::{
    collections::{BTreeMap, BTreeSet},
    ffi::c_void,
    io,
    sync::Arc,
};

const ABSENT: u32 = u32::MAX;
const CONSTANT: u32 = 0x8000_0000;

#[path = "device_graph_envelope.rs"]
mod fact_envelope;
use fact_envelope::FactEnvelope;

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Code {
    Equal,
    Index(IndexDomain),
    Minimum(Scalar, u64),
    Maximum(Scalar, u64),
    NonZero,
    Boolean(bool),
    Below(bool, Scalar),
    Zero,
    NotEqual,
}

#[derive(Default)]
struct Pack {
    nodes: Vec<[u32; 6]>,
    facts: Vec<[u32; 7]>,
    dense_roots: Vec<[u32; 1]>,
    codes: Vec<[u32; 8]>,
    keys: BTreeMap<(Code, [u32; 8]), u32>,
    expressions: BTreeMap<(super::IntegerOperation, Scalar), u32>,
    constants: BTreeMap<Operand, u32>,
}

#[repr(C)]
struct Buffers {
    nodes: *const [u32; 6],
    extents: *mut [u64; 2],
    plans: *mut [u32; 7],
    levels: *mut [u32; 3],
    jobs: *mut u32,
    moves: *mut [u32; 4],
    live: *const u8,
    count: usize,
    names: u32,
    environment: u32,
}

#[repr(C)]
struct FrontierLayout {
    valid: u32,
    facts: u32,
    projection: u32,
    class_words: u32,
    levels: u32,
    jobs: u32,
    widest: u32,
    root_facts: u32,
}

struct Frontier {
    layout: FrontierLayout,
    plans: Vec<[u32; 7]>,
    layers: Vec<[u32; 2]>,
    jobs: Vec<u32>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.device_graph_layout::device_pruned_reachability"]
    fn device_pruned_reachability(
        nodes: *mut [u32; 6],
        count: usize,
        environment: u32,
        live: *mut u8,
        outputs: *const u32,
        output_count: usize,
    ) -> u32;

    #[link_name = "bootstrap.device_graph_layout::device_region_frontier_layout"]
    fn device_region_frontier_layout(
        buffers: Buffers,
        envelope: FactEnvelope,
        outputs: *const u32,
        output_count: usize,
    ) -> FrontierLayout;
}

fn graph_reachability(
    outputs: &[u32],
    nodes: &mut [[u32; 6]],
    environment: u32,
) -> Option<Vec<u8>> {
    let mut live = vec![0; nodes.len()];
    let valid = unsafe {
        device_pruned_reachability(
            nodes.as_mut_ptr(),
            nodes.len(),
            environment,
            live.as_mut_ptr(),
            outputs.as_ptr(),
            outputs.len(),
        )
    };
    (valid != 0).then_some(live)
}

fn graph_frontier_outputs(
    outputs: &[u32],
    nodes: &[[u32; 6]],
    live: &[u8],
    names: u32,
    environment: u32,
    envelope: FactEnvelope,
) -> Option<Frontier> {
    let count = nodes.len();
    let mut extents = Vec::with_capacity(count);
    let mut plans = Vec::with_capacity(count);
    let mut levels = Vec::with_capacity(count.checked_add(2)?);
    let mut jobs = Vec::with_capacity(count);
    let mut moves = Vec::with_capacity(count);
    // The input is in postorder. B initializes all plan rows and exactly the level
    // and job prefixes reported in the result.
    let layout = unsafe {
        device_region_frontier_layout(
            Buffers {
                nodes: nodes.as_ptr(),
                extents: extents.as_mut_ptr(),
                plans: plans.as_mut_ptr(),
                levels: levels.as_mut_ptr(),
                jobs: jobs.as_mut_ptr(),
                moves: moves.as_mut_ptr(),
                live: live.as_ptr(),
                count,
                names,
                environment,
            },
            envelope,
            outputs.as_ptr(),
            outputs.len(),
        )
    };
    if layout.valid == 0 {
        return None;
    }
    unsafe {
        plans.set_len(count);
        levels.set_len(layout.levels as usize);
        jobs.set_len(layout.jobs as usize);
    }
    let layers = levels
        .into_iter()
        .skip(1)
        .map(|[begin, count, _]| [begin, count])
        .collect();
    Some(Frontier {
        layout,
        plans,
        layers,
        jobs,
    })
}

fn scalar_tag(scalar: Scalar) -> io::Result<u32> {
    Ok(match scalar {
        Scalar::U32 => 1,
        Scalar::I32 => 2,
        Scalar::U64 => 4,
        Scalar::I64 => 5,
        Scalar::U8 => 7,
        Scalar::I8 => 8,
        Scalar::U16 => 9,
        Scalar::I16 => 10,
        _ => return Err(io::Error::other("unsupported scalar in this device solver")),
    })
}

fn known_scalar(tag: u32) -> Option<Scalar> {
    Some(match tag {
        1 => Scalar::U32,
        2 => Scalar::I32,
        4 => Scalar::U64,
        5 => Scalar::I64,
        7 => Scalar::U8,
        8 => Scalar::I8,
        9 => Scalar::U16,
        10 => Scalar::I16,
        _ => return None,
    })
}

fn source_fields(fact: Fact) -> io::Result<(ValueIdentity, Option<ValueIdentity>, Code)> {
    Ok(match fact {
        Fact::Equal(a, b) => (a, Some(b), Code::Equal),
        Fact::Index(
            a,
            domain @ (IndexDomain::Upper(..)
            | IndexDomain::Computed(..)
            | IndexDomain::CommonRange(..)
            | IndexDomain::KnownBits(..)),
        ) => (a, None, Code::Index(domain)),
        Fact::Minimum(a, s, x) => (a, None, Code::Minimum(s, x)),
        Fact::Maximum(a, s, x) => (a, None, Code::Maximum(s, x)),
        Fact::NonZero(a) => (a, None, Code::NonZero),
        Fact::Boolean(a, v) => (a, None, Code::Boolean(v)),
        Fact::Below(a, b, strict, s) => (a, Some(b), Code::Below(strict, s)),
        Fact::Zero(a) => (a, None, Code::Zero),
        Fact::NotEqual(a, b) => (a, Some(b), Code::NotEqual),
        _ => return Err(io::Error::other("unsupported fact in this device solver")),
    })
}

fn position(value: usize) -> io::Result<u32> {
    u32::try_from(value).map_err(|error| io::Error::new(io::ErrorKind::InvalidInput, error))
}

impl Pack {
    fn new() -> Self {
        let mut pack = Self::default();
        let equal = [0, 0, 0, 0, 0, ABSENT, ABSENT, ABSENT];
        pack.codes.push(equal);
        pack.keys.insert((Code::Equal, equal), 0);
        pack
    }

    fn operand(&mut self, operand: Operand, ids: &BTreeMap<ValueIdentity, u32>) -> io::Result<u32> {
        match operand {
            Operand::Value(value) => Ok(ids[&value]),
            Operand::Constant(..) => {
                let next = position(self.constants.len())?;
                if next >= CONSTANT {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidInput,
                        "device constant index space exhausted",
                    ));
                }
                Ok(CONSTANT | *self.constants.entry(operand).or_insert(next))
            }
        }
    }

    fn fact(&mut self, fact: Fact, ids: &BTreeMap<ValueIdentity, u32>) -> io::Result<[u32; 7]> {
        let (first, second, code) = source_fields(fact)?;
        if let Code::Index(IndexDomain::KnownBits(scalar, mask, value)) = code {
            let tag = CONSTANT + scalar_tag(scalar)?;
            return Ok([
                ids[&first],
                ABSENT,
                tag,
                mask as u32,
                (mask >> 32) as u32,
                value as u32,
                (value >> 32) as u32,
            ]);
        }
        let mut row = [0, 0, 0, 0, 0, ABSENT, ABSENT, ABSENT];
        row[0] = match code {
            Code::Equal => 0,
            Code::Index(domain) => {
                if let IndexDomain::Computed(IntegerExpression::Binary(op, scalar, left, right)) =
                    domain
                {
                    let next = position(self.expressions.len())?;
                    row[5] = *self.expressions.entry((op, scalar)).or_insert(next);
                    row[6] = self.operand(left, ids)?;
                    row[7] = self.operand(right, ids)?;
                }
                1
            }
            Code::Minimum(s, bits) | Code::Maximum(s, bits) => {
                row[1] = scalar_tag(s)?;
                row[3] = bits as u32;
                row[4] = (bits >> 32) as u32;
                if matches!(code, Code::Minimum(..)) {
                    2
                } else {
                    3
                }
            }
            Code::NonZero => 4,
            Code::Boolean(value) => {
                row[2] = u32::from(value);
                5
            }
            Code::Below(strict, scalar) => {
                row[1] = scalar_tag(scalar)?;
                row[2] = u32::from(strict);
                6
            }
            Code::Zero => 8,
            Code::NotEqual => 9,
        };
        let next = position(self.codes.len())?;
        let id = *self.keys.entry((code, row)).or_insert(next);
        if id >= CONSTANT {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "device fact code index space exhausted",
            ));
        }
        if id == next {
            self.codes.push(row);
        }
        Ok([
            ids[&first],
            second.map_or(ABSENT, |value| ids[&value]),
            id,
            0,
            0,
            0,
            0,
        ])
    }

    fn extend_facts(
        &mut self,
        source: impl Iterator<Item = Fact>,
        ids: &BTreeMap<ValueIdentity, u32>,
    ) -> io::Result<(u32, u32)> {
        let begin = position(self.facts.len())?;
        for fact in source {
            let row = self.fact(fact, ids)?;
            self.facts.push(row);
        }
        Ok((begin, position(self.facts.len())? - begin))
    }

    fn prepare(
        mut self,
        nodes: ConditionNodes,
        head: usize,
        environment: &Facts,
        roots: &EqualityRoots,
        records: *mut c_void,
    ) -> io::Result<PreparedRequired> {
        let output = [position(head)?];
        let len = position(nodes.count)?;
        // The existing query owns these canonical fields and their leaves during the round.
        let nodes =
            unsafe { std::slice::from_raw_parts(nodes.fields.cast::<RequiredNode>(), nodes.count) };
        let mut reachable = vec![false; nodes.len()];
        reachable[head] = true;
        for index in (0..=head).rev() {
            let node = &nodes[index];
            if reachable[index] && node.kind >= 2 {
                reachable[node.left] = true;
                reachable[node.right] = true;
            }
        }
        let leaves: Vec<_> = nodes
            .iter()
            .zip(&reachable)
            .map(|(node, &needed)| {
                if !needed || node.kind != 1 {
                    return None;
                }
                let value = unsafe { required_leaf_value(records, environment, node.facts) };
                Some(LeafFacts { records, value })
            })
            .collect();
        let mut names = BTreeSet::new();
        for fact in environment
            .iter()
            .chain(
                leaves
                    .iter()
                    .filter_map(|leaf| leaf.as_ref().and_then(LeafFacts::facts))
                    .flat_map(Facts::iter),
            )
            .copied()
        {
            let Ok((a, b, key)) = source_fields(fact) else {
                return Ok(PreparedRequired::Host);
            };
            let scalar = match key {
                Code::Minimum(s, _)
                | Code::Maximum(s, _)
                | Code::Below(_, s)
                | Code::Index(IndexDomain::KnownBits(s, ..)) => Some(s),
                _ => None,
            };
            if scalar.is_some_and(|tag| scalar_tag(tag).is_err()) {
                return Ok(PreparedRequired::Host);
            }
            names.insert(a);
            names.extend(b);
            if let Code::Index(IndexDomain::Computed(IntegerExpression::Binary(
                _,
                _,
                left,
                right,
            ))) = key
            {
                for operand in [left, right] {
                    if let Operand::Value(id) = operand {
                        names.insert(id);
                    }
                }
            }
        }
        names.extend(roots.iter().flat_map(|(a, b)| [*a, *b]));
        let name_count = position(names.len())?;
        if name_count >= CONSTANT {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "device identity index space exhausted",
            ));
        }
        let ids = names.iter().copied().zip(0..name_count).collect();
        let (env_start, env_len) = self.extend_facts(environment.iter().copied(), &ids)?;
        self.facts[env_start as usize..].sort_unstable();
        let node_start = position(self.nodes.len())?;
        for ((node, leaf), needed) in nodes.iter().zip(&leaves).zip(reachable) {
            let leaf = leaf.as_ref().and_then(LeafFacts::facts);
            let (start, count) =
                self.extend_facts(leaf.iter().flat_map(|facts| facts.iter()).copied(), &ids)?;
            let kind = if !needed || (node.kind == 1 && leaf.is_none()) {
                0
            } else {
                node.kind
            };
            self.nodes.push([
                position(node.left)?,
                position(node.right)?,
                kind,
                start,
                count,
                0,
            ]);
        }
        let roots_start = position(self.dense_roots.len())?;
        self.dense_roots.extend(
            names
                .iter()
                .map(|key| [roots.get(key).map_or(ABSENT, |value| ids[value])]),
        );
        let packed_nodes = &mut self.nodes[node_start as usize..];
        let alternatives = packed_nodes.iter().filter(|node| node[2] == 3).count() as u64;
        let Some(live) = graph_reachability(&output, packed_nodes, env_len) else {
            return Ok(PreparedRequired::Host);
        };
        if packed_nodes[head][2] < 2 {
            return Ok(PreparedRequired::Host);
        }
        let mut header = [
            output[0],
            node_start,
            len,
            roots_start,
            name_count,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            env_start,
            env_len,
        ];

        let mut codes = vec![Code::Equal; self.codes.len()];
        for ((kind, _), id) in std::mem::take(&mut self.keys) {
            codes[id as usize] = kind;
        }
        let mapping = GraphMap {
            names: names.into_iter().collect(),
            codes,
        };
        let facts = FactEnvelope::new(
            &self.facts[env_start as usize..],
            &self.codes,
            &self.dense_roots[roots_start as usize..],
            alternatives,
        );
        let Some(Frontier {
            layout,
            plans,
            layers,
            jobs,
        }) = graph_frontier_outputs(
            &output,
            &self.nodes[node_start as usize..],
            &live,
            name_count,
            env_len,
            facts,
        )
        else {
            return Ok(PreparedRequired::Host);
        };
        header[7] = len
            .checked_mul(4)
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "device state extent"))?;
        header[9..13].copy_from_slice(&[
            layout.facts,
            layout.facts,
            layout.projection,
            layout.root_facts,
        ]);
        let work = header[7]
            .checked_add(layout.class_words)
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "device work extent"))?;
        let arena = layout
            .facts
            .checked_add(layout.projection)
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "device arena extent"))?;
        let request = GraphWork {
            inputs: [
                input(vec![header])?,
                input(self.nodes)?,
                input(self.facts)?,
                input(self.codes)?,
                input(self.dense_roots)?,
            ],
            capacity: [1, work, arena, layout.root_facts],
            plans,
            layers,
            jobs,
            widest: layout.widest,
            outputs: output.to_vec(),
        };
        Ok(PreparedRequired::Device(request, mapping))
    }
}

impl Code {
    fn fact(self, first: ValueIdentity, second: Option<ValueIdentity>) -> Option<Fact> {
        Some(match self {
            Code::Equal => Fact::Equal(first, second?),
            Code::Index(domain) => Fact::Index(first, domain),
            Code::Minimum(s, bits) => Fact::Minimum(first, s, bits),
            Code::Maximum(s, bits) => Fact::Maximum(first, s, bits),
            Code::NonZero => Fact::NonZero(first),
            Code::Boolean(value) => Fact::Boolean(first, value),
            Code::Below(strict, s) => Fact::Below(first, second?, strict, s),
            Code::Zero => Fact::Zero(first),
            Code::NotEqual => Fact::NotEqual(first, second?),
        })
    }
}

pub(super) struct GraphMap {
    names: Vec<ValueIdentity>,
    codes: Vec<Code>,
}

pub(super) enum PreparedRequired {
    Device(GraphWork, GraphMap),
    Host,
}

#[repr(C)]
struct RequiredNode {
    kind: u32,
    facts: *const Facts,
    left: usize,
    right: usize,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct RequiredValue {
    facts: *const Facts,
    record: *mut c_void,
}

struct LeafFacts {
    records: *mut c_void,
    value: RequiredValue,
}

impl LeafFacts {
    fn facts(&self) -> Option<&Facts> {
        unsafe { self.value.facts.as_ref() }
    }
}

impl Drop for LeafFacts {
    fn drop(&mut self) {
        unsafe { release_required(self.records, self.value) };
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_required_facts::required_leaf_value"]
    fn required_leaf_value(records: *mut c_void, environment: &Facts, facts: *const Facts) -> RequiredValue;
    #[link_name = "bootstrap.condition_required_facts::release_required"]
    fn release_required(records: *mut c_void, value: RequiredValue);
}

pub(super) fn prepare_required(
    nodes: ConditionNodes,
    root: usize,
    environment: &Facts,
    roots: &EqualityRoots,
    records: *mut c_void,
) -> io::Result<PreparedRequired> {
    match Pack::new().prepare(nodes, root, environment, roots, records) {
        Err(error) if error.kind() == io::ErrorKind::InvalidInput => Ok(PreparedRequired::Host),
        result => result,
    }
}

impl GraphMap {
    pub(super) fn restore(&self, rows: Vec<[u32; 7]>, result: &mut Facts) -> Result<(), String> {
        let Self { names, codes } = self;
        for [
            first,
            second,
            variant,
            mask_low,
            mask_high,
            value_low,
            value_high,
        ] in rows
        {
            let first = *names
                .get(first as usize)
                .ok_or("device result identity is not owned by the query")?;
            let second = if second == ABSENT {
                None
            } else {
                Some(
                    *names
                        .get(second as usize)
                        .ok_or("device result pair is not owned by the query")?,
                )
            };
            let kind = if let Some(tag) = variant.checked_sub(CONSTANT) {
                let scalar =
                    known_scalar(tag).ok_or("device result uses an unknown KnownBits scalar")?;
                let mask = u64::from(mask_low) | (u64::from(mask_high) << 32);
                let value = u64::from(value_low) | (u64::from(value_high) << 32);
                Code::Index(IndexDomain::KnownBits(scalar, mask, value))
            } else {
                *codes
                    .get(variant as usize)
                    .ok_or("device result uses an unknown fact code")?
            };
            let fact = kind
                .fact(first, second)
                .ok_or("device returned an incomplete fact")?;
            if !result.insert(fact) {
                return Err("duplicate device fact".into());
            }
        }
        Ok(())
    }
}

fn input<const N: usize>(rows: Vec<[u32; N]>) -> io::Result<(u32, std::sync::Arc<Vec<u32>>)> {
    let count = position(rows.len())?;
    Ok((
        count,
        std::sync::Arc::new(rows.into_iter().flatten().collect()),
    ))
}
