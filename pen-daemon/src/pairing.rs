//! Pair credentials are installed locally over USB and never put on the wire.
use hmac::{Hmac, Mac};
use sha2::Sha256;
use std::io::{self, Read, Write};

pub type Key = [u8; 32];
const FILE: &str = "/userdata/vibewand/.wand-pair";

pub fn load() -> Option<Key> {
    let text = std::fs::read_to_string(FILE).ok()?;
    let (_, raw) = text.trim().split_once(':')?;
    if raw.len() != 64 || !raw.is_ascii() { return None; }
    let mut key = [0;32];
    for (i, v) in key.iter_mut().enumerate() {
        *v = u8::from_str_radix(&raw[2*i..2*i+2],16).ok()?;
    }
    Some(key)
}

fn mac(key: &Key, parts: &[&[u8]]) -> Hmac<Sha256> {
    let mut h = Hmac::<Sha256>::new_from_slice(key).expect("32-byte HMAC key");
    for part in parts { h.update(part); }
    h
}

pub fn tag(key: &Key, parts: &[&[u8]]) -> Key {
    mac(key,parts).finalize().into_bytes().into()
}

fn nonce() -> io::Result<Key> {
    let mut bytes = [0;32];
    std::fs::File::open("/dev/urandom")?.read_exact(&mut bytes)?;
    Ok(bytes)
}

pub fn discover(key: &Key) -> io::Result<Vec<u8>> {
    let mut probe = b"VW13D".to_vec();
    probe.extend(nonce()?);
    probe.extend(tag(key,&[&probe]));
    Ok(probe)
}

pub fn reply_port(key: &Key, probe: &[u8], data: &[u8]) -> Option<u16> {
    if data.len()!=39 || !data.starts_with(b"VW13R") { return None; }
    mac(key,&[probe,&data[..7]]).verify_slice(&data[7..]).ok()?;
    Some(u16::from_be_bytes([data[5],data[6]]))
}

pub fn authenticate(key: &Key, stream: &mut (impl Read+Write)) -> io::Result<Key> {
    let pen = nonce()?;
    stream.write_all(b"VW13P")?;
    stream.write_all(&pen)?;
    let mut response = [0;64];
    stream.read_exact(&mut response)?;
    let (host, proof) = response.split_at(32);
    mac(key,&[b"host",&pen,host]).verify_slice(proof)
        .map_err(|_| io::ErrorKind::PermissionDenied)?;
    stream.write_all(&tag(key,&[b"pen",&pen,host]))?;
    Ok(tag(key,&[b"session",&pen,host]))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn discovery_only_matches_this_pair_and_this_request() {
        let key=[3;32];
        let req=discover(&key).unwrap();
        let mut reply=b"VW13R".to_vec();
        reply.extend(8766u16.to_be_bytes());
        reply.extend(tag(&key,&[&req,&reply]));
        assert_eq!(reply_port(&key,&req,&reply),Some(8766));
        assert_eq!(reply_port(&[4;32],&req,&reply),None);
        assert_eq!(reply_port(&key,&discover(&key).unwrap(),&reply),None);
    }
}
