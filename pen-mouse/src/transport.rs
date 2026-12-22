//! Mouse input only goes to the local paired bridge. Never discover a second Mac.
use std::net::{Ipv4Addr, SocketAddr, UdpSocket};
use crate::config::{MouseConfig, MousePacket};

pub struct MouseUdpSender {
    sock: UdpSocket,
    local_bridge_addr: SocketAddr,
    next_seq: u32,
}

impl MouseUdpSender {
    pub fn new(cfg: &MouseConfig) -> Result<Self, String> {
        let sock = UdpSocket::bind((Ipv4Addr::LOCALHOST, 0)).map_err(|e| e.to_string())?;
        let _ = sock.set_nonblocking(true);
        Ok(Self {
            sock,
            local_bridge_addr: SocketAddr::from((Ipv4Addr::LOCALHOST, cfg.local_forward_port)),
            next_seq: 1,
        })
    }

    pub fn sync_config(&mut self, cfg: &MouseConfig) {
        self.local_bridge_addr.set_port(cfg.local_forward_port);
    }

    pub fn send_packet(&mut self, pkt: &MousePacket) {
        let mut stamped = pkt.clone();
        if stamped.seq == 0 {
            stamped.seq = self.next_seq;
            self.next_seq = self.next_seq.wrapping_add(1).max(1);
        }
        let _ = self.sock.send_to(stamped.to_json().as_bytes(), self.local_bridge_addr);
    }
}
