// Only touch the kernel WLAN phy. The vendor power rail can be shared with Bluetooth.
use std::{fs, path::PathBuf, process::{Command,Stdio}, time::{Instant,Duration}};
const OWNED:&str="/tmp/vibewand-wifi-asleep";
fn phy() -> Option<PathBuf> {
    fs::read_dir("/sys/class/rfkill").ok()?.flatten().map(|d|d.path()).find(|p|
        fs::read_to_string(p.join("type")).unwrap_or_default().trim()=="wlan" &&
        fs::read_to_string(p.join("name")).unwrap_or_default().trim()=="phy0"
    ).map(|p|p.join("soft"))
}
fn switch(off:bool)->bool {
    let Some(path)=phy() else{return false};
    if off {
        if fs::read_to_string(&path).unwrap_or_default().trim()!="0" || fs::write(OWNED,"1").is_err(){return false}
    }
    if fs::write(&path,if off{"1"}else{"0"}).is_err(){
        if off {let _=fs::remove_file(OWNED);}
        return false
    }
    if !off {
        let _=fs::remove_file(OWNED);
        std::thread::spawn(||{
            let _=Command::new("/bin/sh").args(["-c",r#"
                ifconfig wlan0 up
                iw dev wlan0 set power_save on
                wpa_cli -i wlan0 reconnect
                for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
                    [ -e /tmp/vibewand-wifi-asleep ] && exit
                    if wpa_cli -i wlan0 status | grep -q '^wpa_state=COMPLETED'; then
                        udhcpc -i wlan0 -n -q -t 3
                        exit
                    fi
                    sleep 1
                done
            "#]).stdout(Stdio::null()).stderr(Stdio::null()).status();
        });
    }
    eprintln!("[wifi] {}",if off{"sleep"}else{"wake"});
    true
}

pub struct Power {
    pub asleep:bool,
    pub since:Option<Instant>,
    pub ping:Option<Instant>,
    hold:Instant,
    retry:Instant,
}
impl Power {
    pub fn new()->Self {
        let now=Instant::now();
        Self{asleep:std::path::Path::new(OWNED).exists(),since:None,ping:None,hold:now,retry:now}
    }
    pub fn wake(&mut self,seconds:u64){
        self.hold=Instant::now()+Duration::from_secs(seconds);
        if self.asleep && switch(false){self.asleep=false;}
    }
    fn wants_sleep(&self,now:Instant,mode:&str)->bool {
        now>=self.hold && (mode=="bt" || (mode=="auto" &&
            self.since.is_some_and(|t|now.saturating_duration_since(t)>=Duration::from_secs(10)) &&
            self.ping.is_some_and(|t|now.saturating_duration_since(t)<Duration::from_secs(10))))
    }
    pub fn tick(&mut self,now:Instant,mode:&str,busy:bool)->bool {
        let off=self.wants_sleep(now,mode);
        if off==self.asleep || now<self.retry || (off && busy){return false}
        if switch(off){self.asleep=off;true}
        else{self.retry=now+Duration::from_secs(3);false}
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn radio_policy(){
        let mut p=Power::new();
        let start=Instant::now();
        let at=|n|start+Duration::from_secs(n);
        assert!(p.wants_sleep(start,"bt"));
        assert!(!p.wants_sleep(start,"auto"));
        p.since=Some(start);
        assert!(!p.wants_sleep(at(12),"auto"));
        p.ping=Some(at(8));
        assert!(!p.wants_sleep(at(9),"auto"));
        assert!(p.wants_sleep(at(10),"auto"));
        assert!(!p.wants_sleep(at(10),"wifi"));
        assert!(!p.wants_sleep(at(19),"auto"));
        p.hold=at(50);
        assert!(!p.wants_sleep(at(10),"bt"));
        assert!(!p.wants_sleep(at(10),"auto"));
        p.since=None;
        assert!(!p.wants_sleep(at(55),"auto"));
    }
}
