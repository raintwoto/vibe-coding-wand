//! Tri-mode NDJSON communication bridge (Wi-Fi TCP + UDP Discovery + USB adb-reverse + BT RFCOMM).
//! Strictly implements the shared line-delimited JSON protocol with `host-bridge`.

use std::fs;
use std::os::fd::AsRawFd;
const POLICY: &str = "/userdata/vibewand/.connection-mode";
pub fn policy() -> String {
    match fs::read_to_string(POLICY).unwrap_or_default().trim() {
        "bt" => "bt", "wifi" => "wifi", _ => "auto"
    }.into()
}
trait LinkWriter: Write + Send + AsRawFd {}
impl<T:Write + Send + AsRawFd> LinkWriter for T {}

use std::io::{BufRead, BufReader, Read, Write};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpStream, UdpSocket};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::Sender;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use crate::json::JsonValue;
use crate::pairing::{self, Key};

pub const TCP_PORT: u16 = 8766;
pub const UDP_DISCOVER_PORT: u16 = 8767;
pub const LOCAL_MOUSE_RELAY_ADDR: &str = "127.0.0.1:18768";
#[derive(Clone, Debug)]
pub enum TransportEvent {
    Motion(i64, i64),
    Connected {
        session_id: u64,
        transport: String, // "usb" | "wifi" | "bt"
        peer: String,
    },
    Disconnected {
        session_id: u64,
    },
    HostMessage {
        session_id: u64,
        line: String,
    },
}

struct ActiveWriter {
    mic: bool,
    session_key: Key,
    local_ip: Option<IpAddr>,
    session_id: u64,
    transport: String,
    peer: String,
    writer: Box<dyn LinkWriter>,
}

#[derive(Clone)]
pub struct HostBridge {
    active: Arc<Mutex<Option<ActiveWriter>>>,
    next_id: Arc<AtomicU64>,
    has_active: Arc<AtomicBool>,
}

impl HostBridge {
    pub fn new() -> Self {
        Self {
            active: Arc::new(Mutex::new(None)),
            next_id: Arc::new(AtomicU64::new(1)),
            has_active: Arc::new(AtomicBool::new(false)),
        }
    }

    pub fn is_connected(&self) -> bool {
        self.has_active.load(Ordering::Relaxed)
    }

    /// Send a single NDJSON object line to the connected host (if any).
    pub fn send_json_line(&self, json_no_newline: &str) -> bool {
        self.send_for(0, json_no_newline)
    }

    pub fn set_policy(&self, mode: &str) -> bool {
        if !matches!(mode,"auto"|"bt"|"wifi") {return false}
        let Ok(guard)=self.active.lock() else {return false};
        if guard.as_ref().is_some_and(|a| a.mic) || fs::write(POLICY, mode).is_err() {return false}
        if let Some(a)=guard.as_ref() {
            if mode!="auto" && a.transport!=mode {
                unsafe {libc::shutdown(a.writer.as_raw_fd(),libc::SHUT_RDWR);}
            }
        }
        true
    }

    pub fn send_for(&self, id:u64, json_no_newline:&str)->bool {
        let mut line = String::with_capacity(json_no_newline.len() + 1);
        line.push_str(json_no_newline);
        line.push('\n');

        let mut guard = match self.active.lock() {
            Ok(g) => g,
            Err(_) => return false,
        };
        if let Some(active) = guard.as_mut() {
            if id!=0 && id!=active.session_id {return false}
            if json_no_newline.contains(r#""type":"mic_start""#) {active.mic=true;}
            if json_no_newline.contains(r#""type":"mic_end""#) {active.mic=false;}
            if active.writer.write_all(line.as_bytes()).is_ok() && active.writer.flush().is_ok() {
                return true;
            }
            eprintln!(
                "[transport] Write failed on {} ({}), dropping session #{}",
                active.transport, active.peer, active.session_id
            );
            *guard = None;
            self.has_active.store(false, Ordering::Relaxed);
        }
        false
    }

    pub fn start(&self, ev_tx: Sender<TransportEvent>) {
        // 1. Start TCP (USB + paired Wi-Fi discovery) connector loop
        let bridge_tcp = self.clone();
        let tx_tcp = ev_tx.clone();
        thread::spawn(move || tcp_connector_loop(bridge_tcp, tx_tcp));

        // 2. Start local UDP mouse packet relay (127.0.0.1:18768 -> USB/BT NDJSON)
        let bridge_mouse = self.clone();
        let motion_tx = ev_tx.clone();
        thread::spawn(move || local_mouse_relay_loop(bridge_mouse, motion_tx));

        // 3. Start Bluetooth RFCOMM Channel 1 server loop (Linux aarch64)
        #[cfg(target_os = "linux")]
        {
            let bridge_bt = self.clone();
            let tx_bt = ev_tx;
            thread::spawn(move || bt_rfcomm_server_loop(bridge_bt, tx_bt));
        }
    }

    pub fn active_transport_kind(&self) -> Option<String> {
        self.active
            .lock()
            .ok()
            .and_then(|g| g.as_ref().map(|a| a.transport.clone()))
    }

    // The Mac only accepts PCM from the IP of the controlling TCP session.
    // DHCP renewals can leave two addresses on wlan0 after resume.
    pub fn mic_socket(&self, session_id: u64, port: u16) -> std::io::Result<UdpSocket> {
        let guard = self.active.lock().unwrap();
        let active = guard.as_ref()
            .filter(|a| a.session_id == session_id && a.transport == "wifi")
            .ok_or(std::io::ErrorKind::NotConnected)?;
        let local = active.local_ip.ok_or(std::io::ErrorKind::AddrNotAvailable)?;
        let mut dst = active.peer.parse::<SocketAddr>().map_err(|_| std::io::ErrorKind::InvalidInput)?;
        dst.set_port(port);
        let socket = UdpSocket::bind(SocketAddr::new(local, 0))?;
        socket.connect(dst)?;
        Ok(socket)
    }

    pub fn mic_key(&self, id: u64, recording: &str) -> Option<Key> {
        let guard = self.active.lock().ok()?;
        let active = guard.as_ref().filter(|a| a.session_id == id)?;
        Some(pairing::tag(&active.session_key, &[b"mic", recording.as_bytes()]))
    }

    fn attach_session(
        &self,
        transport: &str,
        peer: &str,
        session_key: Key,
        local_ip: Option<IpAddr>,
        reader: Box<dyn Read + Send>,
        writer: Box<dyn LinkWriter>,
        ev_tx: &Sender<TransportEvent>,
    ) -> u64 {
        let sid = self.next_id.fetch_add(1, Ordering::SeqCst);
        if let Ok(mut guard) = self.active.lock() {
            let mode=policy();
            if mode!="auto" && mode!=transport {return 0}
            if let Some(old)=guard.as_ref() {
                if transport!="bt" || old.transport!="wifi" || old.mic {return 0}
                unsafe {libc::shutdown(old.writer.as_raw_fd(),libc::SHUT_RDWR);}
            }
            *guard = Some(ActiveWriter {
                mic:false,
                session_key,
                local_ip,
                session_id: sid,
                transport: transport.to_string(),
                peer: peer.to_string(),
                writer,
            });
            self.has_active.store(true, Ordering::Relaxed);
        }

        let _ = ev_tx.send(TransportEvent::Connected {
            session_id: sid,
            transport: transport.to_string(),
            peer: peer.to_string(),
        });

        let bridge = self.clone();
        let tx = ev_tx.clone();
        let transport_owned = transport.to_string();
        let peer_owned = peer.to_string();

        thread::spawn(move || {
            let mut buf_reader = BufReader::new(reader);
            let mut line = String::new();
            loop {
                line.clear();
                match buf_reader.read_line(&mut line) {
                    Ok(0) => break, // EOF
                    Ok(_) => {
                        let trimmed = line.trim();
                        if !trimmed.is_empty() {
                            let _ = tx.send(TransportEvent::HostMessage {
                                session_id: sid,
                                line: trimmed.to_string(),
                            });
                        }
                    }
                    Err(_) => break,
                }
            }
            eprintln!(
                "[transport] Session #{} ({} {}) closed",
                sid, transport_owned, peer_owned
            );
            if let Ok(mut guard) = bridge.active.lock() {
                if guard.as_ref().map(|a| a.session_id) == Some(sid) {
                    *guard = None;
                    bridge.has_active.store(false, Ordering::Relaxed);
                }
            }
            let _ = tx.send(TransportEvent::Disconnected { session_id: sid });
        });

        sid
    }
}

/// Relays local `penmoused` UDP packets (`127.0.0.1:18768`) over USB adb-reverse or Bluetooth RFCOMM
/// on the verified connection, including Wi-Fi.
fn local_mouse_relay_loop(bridge: HostBridge, tx: Sender<TransportEvent>) {
    let Ok(sock) = UdpSocket::bind(LOCAL_MOUSE_RELAY_ADDR) else {
        eprintln!("[mouse-relay] Could not bind {}", LOCAL_MOUSE_RELAY_ADDR);
        return;
    };
    let mut buf = [0u8; 512];
    let mut last = Instant::now() - Duration::from_millis(40);
    let mut delta = (0i64, 0i64);
    while let Ok((n, _)) = sock.recv_from(&mut buf) {
        // The local copy exists on Wi-Fi too. Keep the display below 30 fps.
        if let Ok(line) = std::str::from_utf8(&buf[..n]) {
            if let Ok(pkt) = JsonValue::parse(line) {
                delta.0 += pkt.get_i64("dx").unwrap_or(0).clamp(-100, 100);
                delta.1 += pkt.get_i64("dy").unwrap_or(0).clamp(-100, 100);
                if last.elapsed() >= Duration::from_millis(34) || pkt.get_bool("active") == Some(false) {
                    if delta != (0, 0) {
                        let _ = tx.send(TransportEvent::Motion(delta.0, delta.1));
                        last = Instant::now();
                    }
                    delta = (0, 0);
                }
            }
        }
        if let Some(kind) = bridge.active_transport_kind() {
            if matches!(kind.as_str(), "wifi" | "usb" | "bt") {
                if let Ok(s) = std::str::from_utf8(&buf[..n]) {
                    let trimmed = s.trim();
                    if !trimmed.is_empty() {
                        bridge.send_json_line(trimmed);
                    }
                }
            }
        }
    }
}

fn try_tcp_connect(addr: SocketAddr, timeout: Duration) -> Option<(TcpStream, Key)> {
    let key = pairing::load()?;
    let mut stream = TcpStream::connect_timeout(&addr, timeout).ok()?;
    let _ = stream.set_nodelay(true);
    // Heartbeats must expire even if the old access point vanished without FIN.
    #[cfg(target_os = "linux")]
    unsafe {
        use std::os::fd::AsRawFd;
        let ms: libc::c_int = 12000;
        libc::setsockopt(stream.as_raw_fd(), libc::IPPROTO_TCP, libc::TCP_USER_TIMEOUT,
            (&ms as *const libc::c_int).cast(), std::mem::size_of_val(&ms) as libc::socklen_t);
    }
    let _ = stream.set_write_timeout(Some(Duration::from_secs(3)));
    stream.set_read_timeout(Some(Duration::from_secs(2))).ok()?;
    let session = pairing::authenticate(&key, &mut stream).ok()?;
    stream.set_read_timeout(None).ok()?;
    Some((stream, session))
}

fn tcp_connector_loop(bridge: HostBridge, ev_tx: Sender<TransportEvent>) {
    let usb_addr = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(127, 0, 0, 1)), TCP_PORT);
    let mac_name = fs::read_to_string("/userdata/vibewand/.wand-host").unwrap_or_default();
    loop {
        if bridge.is_connected() {
            thread::sleep(Duration::from_millis(600));
            continue;
        }

        if policy()=="bt" {thread::sleep(Duration::from_millis(500));continue;}
        // Priority 1: USB adb reverse (127.0.0.1:8766)
        if let Some((stream, session_key)) = try_tcp_connect(usb_addr, Duration::from_millis(300)) {
            if let Ok(writer) = stream.try_clone() {
                eprintln!("[transport] Connected over USB ({})", usb_addr);
                bridge.attach_session(
                    "usb",
                    &usb_addr.to_string(),
                    session_key, stream.local_addr().ok().map(|addr| addr.ip()),
                    Box::new(stream),
                    Box::new(writer),
                    &ev_tx,
                );
                continue;
            }
        }

        if bridge.is_connected() {
            continue;
        }

        // Priority 2: UDP LAN Broadcast Discovery (:8767 -> :8766)
        if let Some(discovered) = crate::discovery::find(mac_name.trim(), false) {
            if let Some((stream, session_key)) = try_tcp_connect(discovered, Duration::from_millis(750)) {
                if let Ok(writer) = stream.try_clone() {
                    let kind = if discovered.ip().is_loopback() {
                        "usb"
                    } else {
                        "wifi"
                    };
                    eprintln!("[transport] Discovered & connected over {} ({})", kind, discovered);
                    bridge.attach_session(
                        kind,
                        &discovered.to_string(),
                        session_key, stream.local_addr().ok().map(|addr| addr.ip()),
                        Box::new(stream),
                        Box::new(writer),
                        &ev_tx,
                    );
                    continue;
                }
            }
        }

        if !bridge.is_connected() {
            thread::sleep(Duration::from_millis(1200));
        }
    }
}

// ============================================================================
// Classic Bluetooth RFCOMM SPP Channel 1 Server (AF_BLUETOOTH=31, BTPROTO_RFCOMM=3)
// ============================================================================

#[cfg(target_os = "linux")]
#[repr(C)]
struct SockAddrRc {
    rc_family: u16,
    rc_bdaddr: [u8; 6],
    rc_channel: u8,
}

#[cfg(target_os = "linux")]
extern "C" {
    fn socket(domain: i32, ty: i32, protocol: i32) -> i32;
    fn setsockopt(fd: i32, level: i32, optname: i32, optval: *const u8, optlen: u32) -> i32;
    fn bind(fd: i32, addr: *const SockAddrRc, addrlen: u32) -> i32;
    fn listen(fd: i32, backlog: i32) -> i32;
    fn accept(fd: i32, addr: *mut SockAddrRc, addrlen: *mut u32) -> i32;
    fn close(fd: i32) -> i32;
}

#[cfg(target_os = "linux")]
fn bt_rfcomm_server_loop(bridge: HostBridge, ev_tx: Sender<TransportEvent>) {
    use std::os::unix::io::FromRawFd;

    const AF_BLUETOOTH: i32 = 31;
    const SOCK_STREAM: i32 = 1;
    const BTPROTO_RFCOMM: i32 = 3;
    const SOL_SOCKET: i32 = 1;
    const SO_REUSEADDR: i32 = 2;

    loop {
        let fd = unsafe { socket(AF_BLUETOOTH, SOCK_STREAM, BTPROTO_RFCOMM) };
        if fd < 0 {
            // Bluetooth subsystem / hci0 may still be initializing; retry quietly
            thread::sleep(Duration::from_secs(4));
            continue;
        }

        let reuse: i32 = 1;
        unsafe {
            let _ = setsockopt(
                fd,
                SOL_SOCKET,
                SO_REUSEADDR,
                &reuse as *const i32 as *const u8,
                std::mem::size_of::<i32>() as u32,
            );
        }

        let local_addr = SockAddrRc {
            rc_family: AF_BLUETOOTH as u16,
            rc_bdaddr: [0u8; 6], // BDADDR_ANY
            rc_channel: 1,       // RFCOMM Channel 1
        };

        let bind_rc = unsafe {
            bind(
                fd,
                &local_addr as *const SockAddrRc,
                std::mem::size_of::<SockAddrRc>() as u32,
            )
        };
        if bind_rc < 0 {
            unsafe {
                let _ = close(fd);
            }
            thread::sleep(Duration::from_secs(4));
            continue;
        }

        if unsafe { listen(fd, 2) } < 0 {
            unsafe {
                let _ = close(fd);
            }
            thread::sleep(Duration::from_secs(4));
            continue;
        }

        eprintln!("[bt] Listening on Bluetooth RFCOMM SPP Channel 1");

        loop {
            let mut peer_addr = SockAddrRc {
                rc_family: 0,
                rc_bdaddr: [0u8; 6],
                rc_channel: 0,
            };
            let mut addr_len = std::mem::size_of::<SockAddrRc>() as u32;
            let client_fd = unsafe { accept(fd, &mut peer_addr as *mut SockAddrRc, &mut addr_len) };
            if client_fd < 0 {
                thread::sleep(Duration::from_millis(500));
                break;
            }

            // BlueZ stores bdaddr little-endian in rc_bdaddr
            let b = peer_addr.rc_bdaddr;
            let mac_str = format!(
                "{:02X}:{:02X}:{:02X}:{:02X}:{:02X}:{:02X}#ch{}",
                b[5], b[4], b[3], b[2], b[1], b[0], peer_addr.rc_channel
            );
            eprintln!("[bt] Accepted RFCOMM connection from {}", mac_str);

            let mut reader_file = unsafe { fs::File::from_raw_fd(client_fd) };
            if policy()=="wifi" || bridge.active.lock().map(|g|g.as_ref().is_some_and(|a| a.transport!="wifi" || a.mic)).unwrap_or(true) {continue;}
            let Some(key) = pairing::load() else { continue; };
            let timeout = |seconds: i64| {
                let tv = [seconds, 0i64];
                // Linux aarch64 SO_RCVTIMEO / SO_SNDTIMEO
                [20,21].into_iter().all(|opt| unsafe {
                    setsockopt(client_fd, SOL_SOCKET, opt, tv.as_ptr().cast(), std::mem::size_of_val(&tv) as u32) == 0
                })
            };
            if !timeout(2) { continue; }
            let Ok(session_key) = pairing::authenticate(&key, &mut reader_file) else { continue; };
            // A silent link must release the pen back to Wi-Fi.
            let tv=[16i64,0i64];
            if unsafe {setsockopt(client_fd,SOL_SOCKET,20,tv.as_ptr().cast(),std::mem::size_of_val(&tv) as u32)}!=0 {continue;}
            match reader_file.try_clone() {
                Ok(writer_file) => {
                    bridge.attach_session(
                        "bt",
                        &mac_str,
                        session_key, None,
                        Box::new(reader_file),
                        Box::new(writer_file),
                        &ev_tx,
                    );
                }
                Err(e) => {
                    eprintln!("[bt] Failed to dup RFCOMM fd: {}", e);
                }
            }
        }

        unsafe {
            let _ = close(fd);
        }
        thread::sleep(Duration::from_secs(2));
    }
}

#[cfg(test)]
mod mic_tests {
    use super::*;

    #[test]
    fn idle_takeover_and_disconnect_restore_wifi() {
        use std::os::unix::net::UnixStream;
        let bridge=HostBridge::new();
        let (tx,rx)=std::sync::mpsc::channel();
        let attach=|kind:&str| {
            let (link,peer)=UnixStream::pair().unwrap();
            let id=bridge.attach_session(kind,"local",[7;32],None,
                Box::new(link.try_clone().unwrap()),Box::new(link),&tx);
            (id,peer)
        };
        let (wifi,_old)=attach("wifi");
        assert_ne!(wifi,0);
        assert!(bridge.send_for(wifi,r#"{"type":"mic_start"}"#));
        assert_eq!(attach("bt").0,0);
        assert!(bridge.send_for(wifi,r#"{"type":"mic_end"}"#));
        let (bt,mut peer)=attach("bt");
        assert_ne!(bt,0);
        assert!(!bridge.send_for(wifi,"stale"));
        assert_eq!(attach("wifi").0,0);
        assert!(bridge.send_json_line("return"));
        let mut msg=[0;7];
        peer.read_exact(&mut msg).unwrap();
        assert_eq!(&msg,b"return\n");
        drop(peer);
        loop {
            if matches!(rx.recv_timeout(Duration::from_secs(1)).unwrap(),
                        TransportEvent::Disconnected{session_id} if session_id==bt) {break}
        }
        assert!(!bridge.is_connected());
        assert_ne!(attach("wifi").0,0);
    }

    #[test]
    fn mic_uses_active_control_source_only() {
        let bridge = HostBridge::new();
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let tcp = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        let (_server, remote) = listener.accept().unwrap();
        let recv = UdpSocket::bind("127.0.0.1:0").unwrap();
        recv.set_read_timeout(Some(Duration::from_secs(1))).unwrap();
        let port = recv.local_addr().unwrap().port();
        let (tx, _rx) = std::sync::mpsc::channel();
        let id = bridge.attach_session("wifi", &tcp.peer_addr().unwrap().to_string(),
            [5;32], Some(tcp.local_addr().unwrap().ip()), Box::new(tcp.try_clone().unwrap()), Box::new(tcp), &tx);
        assert!(bridge.mic_socket(id + 1, port).is_err());
        let sock = bridge.mic_socket(id, port).unwrap();
        sock.send(b"VWM1").unwrap();
        let mut buf = [0; 4];
        let (_, src) = recv.recv_from(&mut buf).unwrap();
        assert_eq!(src.ip(), remote.ip());
        assert_eq!(&buf, b"VWM1");
    }
}
