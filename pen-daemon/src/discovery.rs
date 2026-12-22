//! Discover the paired host on the current link. An mDNS reply is only a hint:
//! both the fresh discovery proof and the TCP handshake must still succeed.
use crate::{pairing, transport::UDP_DISCOVER_PORT};
use std::net::{Ipv4Addr, SocketAddr, UdpSocket};
use std::time::{Duration, Instant};

const MDNS: (Ipv4Addr, u16) = (Ipv4Addr::new(224, 0, 0, 251), 5353);

fn broadcast(ip: Ipv4Addr, mask: Ipv4Addr) -> Ipv4Addr {
    (u32::from(ip) | !u32::from(mask)).into()
}

fn links() -> Vec<(Ipv4Addr, Ipv4Addr)> {
    let mut out = Vec::new();
    // The returned addresses are owned by the list until freeifaddrs.
    unsafe {
        let mut head = std::ptr::null_mut();
        if libc::getifaddrs(&mut head) != 0 { return out; }
        let mut p = head;
        while !p.is_null() {
            let item = &*p;
            p = item.ifa_next;
            if item.ifa_addr.is_null() || item.ifa_netmask.is_null()
                || (*item.ifa_addr).sa_family as i32 != libc::AF_INET
                || std::ffi::CStr::from_ptr(item.ifa_name).to_bytes() != b"wlan0" { continue; }
            let addr = |a: *const libc::sockaddr| {
                Ipv4Addr::from((*(a as *const libc::sockaddr_in)).sin_addr.s_addr.to_ne_bytes())
            };
            let ip = addr(item.ifa_addr);
            out.push((ip, broadcast(ip, addr(item.ifa_netmask))));
        }
        libc::freeifaddrs(head);
    }
    out
}

fn question(name: &str, id: [u8; 2]) -> Option<Vec<u8>> {
    if name.is_empty() || name.len() > 63 ||
        !name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') { return None; }
    let mut q = vec![id[0],id[1],0,0,0,1,0,0,0,0,0,0,name.len() as u8];
    q.extend(name.as_bytes());
    q.extend(b"\x05local\0\0\x01\0\x01");
    Some(q)
}

fn mdns_hint(data: &[u8], q: &[u8]) -> bool {
    data.len() > q.len() && data[..2] == q[..2] && data[2] & 0x80 != 0
        && data[4..6] == [0,1] && data[6..8] != [0,0]
        && data[12..q.len()].eq_ignore_ascii_case(&q[12..])
}

pub fn find(name: &str, mdns_only: bool) -> Option<SocketAddr> {
    let key = pairing::load()?;
    let probe = pairing::discover(&key).ok()?;
    let query = question(name, [probe[5], probe[6]]);
    let mut addrs = links();
    if addrs.is_empty() { addrs.push((Ipv4Addr::UNSPECIFIED, Ipv4Addr::BROADCAST)); }
    let mut sockets = Vec::new();
    for (ip, subnet) in addrs {
        let Ok(sock) = UdpSocket::bind((ip,0)) else { continue; };
        if sock.set_nonblocking(true).is_err() { continue; }
        if !mdns_only {
            let _ = sock.set_broadcast(true);
            let _ = sock.send_to(&probe,(subnet,UDP_DISCOVER_PORT));
            if subnet != Ipv4Addr::BROADCAST {
                let _ = sock.send_to(&probe,(Ipv4Addr::BROADCAST,UDP_DISCOVER_PORT));
            }
        }
        // An ephemeral source port requests a unicast mDNS reply.
        if let Some(q) = &query {
            let _ = sock.set_multicast_ttl_v4(255);
            let _ = sock.send_to(q, MDNS);
        }
        sockets.push(sock);
    }
    if sockets.is_empty() { return None; }
    let mut buf = [0u8; 2048];
    let until = Instant::now() + Duration::from_millis(1500);
    while Instant::now() < until {
        for sock in &sockets {
            for _ in 0..8 {
                let Ok((n, src)) = sock.recv_from(&mut buf) else { break; };
                if let Some(port) = pairing::reply_port(&key, &probe, &buf[..n]) {
                    if port != 0 { return Some(SocketAddr::new(src.ip(),port)); }
                }
                if src.port() == MDNS.1 && query.as_ref().is_some_and(|q| mdns_hint(&buf[..n], q)) {
                    let _ = sock.send_to(&probe, SocketAddr::new(src.ip(), UDP_DISCOVER_PORT));
                }
            }
        }
        std::thread::sleep(Duration::from_millis(40));
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn subnet_changes_without_fixed_prefix() {
        for (ip,mask,want) in [("10.3.6.8","255.255.252.0","10.3.7.255"),
            ("172.18.9.70","255.255.255.192","172.18.9.127")] {
            assert_eq!(broadcast(ip.parse().unwrap(),mask.parse().unwrap()).to_string(),want);
        }
    }
    #[test]
    fn only_matching_mdns_responses_are_hints() {
        let q = question("Mac-1", [1,2]).unwrap();
        assert!(question("bad.name",[1,2]).is_none());
        let mut r = q.clone();
        r[2]=0x84; r[7]=1; r.extend([0xc0,12]);
        assert!(mdns_hint(&r,&q));
        assert!(!mdns_hint(&r[..6],&q));
        assert!(!mdns_hint(&r,&question("Mac-2",[1,2]).unwrap()));
        r[1]=3;
        assert!(!mdns_hint(&r,&q));
    }
}
