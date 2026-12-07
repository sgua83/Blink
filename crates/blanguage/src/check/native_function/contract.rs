//! Normalization and serialization of compiled function contracts.
//! Source checking retains its facts. Restored object contracts transfer the
//! decoded fields directly into the same normalization.
use super::{address, application, bounds, returns::Returned, view, view_contracts};
use crate::{
    frontend::declarations::Directory,
    module::{ContractDefinitions, ContractSlot, ModuleContract, ModuleInterface},
    ir::{CallParameter, CallParameterKind, Ty},
};
use std::{cell::UnsafeCell, collections::BTreeMap, sync::{Arc, OnceLock}};

pub(super) mod domain {
    pub(crate) use crate::codec::contracts::domain::Output;
    pub(crate) type Interface = crate::codec::contracts::domain::Interface<super::bounds::Proof>;
}

pub(crate) type Contract = crate::codec::contracts::function::Contract<Returned, bounds::Proof, view_contracts::Access, address::Initialization>;

struct SourceContractModel;

impl crate::codec::contracts::function::Model for SourceContractModel {
    type Borrow = view::Borrow;
    type AddressPositions = super::ownership::SharedPositions;
    type Ownership = application::Ownership;
    type Place = super::Place;
    type Position = super::Position;
}

pub(crate) fn compiled_task_signature(bytes:&[u8]) -> std::result::Result<(Vec<CallParameter>,Option<Ty>,bool),&'static str> {
    use crate::codec::Decode;
    let mut contract=Contract::from_bytes(bytes).map_err(|_|"invalid compiled ordinary worker contract")?;
    if !contract.frame
        && matches!(contract.parameters.first().map(|parameter|&parameter.kind),Some(CallParameterKind::Value(ty)) if ty.name=="__blink_frame")
    {
        contract.parameters.remove(0);
    }
    Ok((contract.parameters,contract.result,contract.fallible))
}

impl crate::codec::Encode for Contract {
    fn encode(&self, writer: &mut crate::codec::Writer) {
        crate::codec::contracts::function::encode_contract::<SourceContractModel>(self, writer);
    }
}

pub(crate) struct ContractBuild {
    pub(crate) contract: ModuleContract,
    encodings: Vec<ContractEncoding>,
}

struct ContractEncoding {
    value: UnsafeCell<Option<Contract>>,
    output: ContractSlot,
}

// The build graph hands each contract input to a single encoder.
unsafe impl Sync for ContractEncoding {}

impl ContractBuild {
    pub(in crate::check) fn new(
        name: String,
        interface: ModuleInterface,
        mut imported: BTreeMap<String, Vec<u8>>,
        imports: BTreeMap<String, Contract>,
        exports: BTreeMap<String, Option<Contract>>,
    ) -> Self {
        let mut import_slots = Directory::default();
        let mut export_slots = Directory::default();
        let mut encodings = Vec::new();
        for (name, contract) in imports {
            imported.remove(&name);
            let output = Arc::new(OnceLock::new());
            import_slots.insert(&name, output.clone());
            encodings.push(ContractEncoding { value: UnsafeCell::new(Some(contract)), output });
        }
        for (name, bytes) in imported {
            import_slots.insert(&name, Arc::new(OnceLock::from(bytes)));
        }
        for (name, contract) in exports {
            let output = if let Some(contract) = contract {
                let output = Arc::new(OnceLock::new());
                encodings.push(ContractEncoding { value: UnsafeCell::new(Some(contract)), output: output.clone() });
                output
            } else {
                Arc::new(OnceLock::from(Vec::new()))
            };
            export_slots.insert(&name, output);
        }
        Self {
            contract: ModuleContract {
                name, header: interface.header, requirements: interface.requirements,
                definitions: Arc::new(ContractDefinitions { imports: import_slots.publish(), exports: export_slots.publish() }),
            },
            encodings,
        }
    }

    pub(crate) fn len(&self) -> usize { self.encodings.len() }

    pub(crate) unsafe fn encode(&self, index: usize) {
        use crate::codec::Encode;
        let encoding = &self.encodings[index];
        let value = unsafe { (&mut *encoding.value.get()).take().unwrap() };
        encoding.output.get_or_init(|| value.bytes());
    }

    pub(crate) fn finish(&self, worker: &crate::compiler::Worker) -> std::io::Result<()> {
        // The direct build lends these same disjoint slots to its original worker batch.
        crate::parallel::try_map(worker, 0..self.len(), |_| (), |_, index| {
            unsafe { self.encode(index) };
            Ok::<_, std::convert::Infallible>(())
        }).map_err(|error| match error {
            crate::parallel::Error::Resource(error) => error,
            crate::parallel::Error::Work(error) => match error {},
        })?;
        Ok(())
    }
}
