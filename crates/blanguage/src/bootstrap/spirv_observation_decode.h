module bootstrap.spirv_observation_decode;
import bootstrap.spirv_observation_catalog;

ReadOutcome impl_read_module(Words input, Host host) on cpu requires nonzero(host.append);
BytesOutcome impl_read_bytes(address data, u64 length, Host host) on cpu requires nonzero(host.append);
