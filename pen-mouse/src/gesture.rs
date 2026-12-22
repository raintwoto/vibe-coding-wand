//! Ergonomic Stylus Mouse Button & Gesture State Machine (`gesture.rs`).
//!
//! Implements the complete dual-mode gesture spec from `#7`:
//! 1. **Cursor Move**: Hold `KEY_CAMERA (212)` & slide -> `active: true`, `(dx, dy)` relative motion.
//! 2. **Left Click & Drag (Dual Coexisting Modes)**:
//!    - **Double-Tap Pen Tip (`< 320ms` interval)**:
//!      - Quick release (`<= 250ms`): emits `click: "left"`.
//!      - Hold second press `> 250ms` (or drag): emits `lb: 1` (Left Button Down) for dragging,
//!        and emits `lb: -1` (Left Button Up) when pen tip releases!
//!    - Side buttons work with the tip raised or pressed.
//! 3. Vol+ controls left and Vol- controls right. Power only switches modes.
//! 4. **Touchscreen Scroll Wheel (`event1`)**:
//!    - Finger slide on touchscreen while pen tip pressed -> emits `wheel` notches!

use crate::config::{MouseConfig, MousePacket};
use crate::input::{KEY_CAMERA, KEY_VOLUMEDOWN, KEY_VOLUMEUP, RawInputEvent};

const MAX_FIRST_TAP_MS: u64 = 300;
const MAX_FIRST_TAP_TRAVEL_PX: i32 = 22;
const TIP_DEBOUNCE_MS: u64 = 12;

pub struct GestureEngine {
    tip_down: bool,
    tip_down_ms: u64,
    last_tip_edge_ms: u64,
    last_tip_up_ms: Option<u64>,
    stroke_travel_px: i32,

    /// Armed after a clean short Tap #1 (`<= 300ms` and `<= 22px` travel); stores `t_up1`.
    first_tap_up_ms: Option<u64>,
    /// True during Press #2 when `t_down2 - t_up1 < double_tap_ms` (320ms).
    in_second_tap: bool,
    /// True once Press #2 crossed `drag_hold_ms` (250ms) and emitted `lb: 1`.
    tip_drag_locked: bool,

    side_lb_active: bool,
    side_rb_active: bool,

    /// Touchscreen scroll accumulator while `tip_down == true`.
    scroll_accum_px: i32,
}

impl Default for GestureEngine {
    fn default() -> Self {
        Self::new()
    }
}

impl GestureEngine {
    pub fn new() -> Self {
        Self {
            tip_down: false,
            tip_down_ms: 0,
            last_tip_edge_ms: 0,
            last_tip_up_ms: None,
            stroke_travel_px: 0,
            first_tap_up_ms: None,
            in_second_tap: false,
            tip_drag_locked: false,
            side_lb_active: false,
            side_rb_active: false,
            scroll_accum_px: 0,
        }
    }

    pub fn is_mouse_active(&self) -> bool {
        self.tip_down
    }

    pub fn last_tip_up_ms(&self) -> Option<u64> {
        self.last_tip_up_ms
    }

    /// Force clean release if interrupted (e.g., OS switch or shutdown).
    pub fn force_reset(&mut self, out: &mut Vec<MousePacket>) {
        let need_lb_up = self.tip_drag_locked || self.side_lb_active;
        let was_active = self.tip_down;
        let need_rb_up = self.side_rb_active;
        *self = Self::new();
        if was_active || need_lb_up || need_rb_up {
            out.push(MousePacket {
                active: false,
                lb: if need_lb_up { -1 } else { 0 },
                rb: if need_rb_up { -1 } else { 0 },
                ..MousePacket::default()
            });
        }
    }

    pub fn handle_input(
        &mut self,
        ev: RawInputEvent,
        now_ms: u64,
        cfg: &MouseConfig,
        out: &mut Vec<MousePacket>,
    ) {
        match ev {
            RawInputEvent::Key { code, pressed } => match code {
                KEY_CAMERA => self.on_pen_tip(pressed, now_ms, cfg, out),
                KEY_VOLUMEUP => self.side_button(true, pressed, out),
                KEY_VOLUMEDOWN => self.side_button(false, pressed, out),
                _ => {}
            },
            RawInputEvent::TouchDelta { dx, dy } => {
                if !self.tip_down || !cfg.enable_touch_wheel {
                    return;
                }
                // Support sliding finger along either the long pen barrel axis or vertical axis
                let dom = if dx.abs() >= dy.abs() { dx } else { dy };
                self.scroll_accum_px += dom;
                let step = cfg.scroll_step_px.max(6);
                let mut notches = self.scroll_accum_px / step;
                if notches != 0 {
                    self.scroll_accum_px -= notches * step;
                    if cfg.scroll_invert {
                        notches = -notches;
                    }
                    out.push(MousePacket {
                        active: true,
                        wheel: notches.clamp(-5, 5),
                        ..MousePacket::default()
                    });
                }
            }
            RawInputEvent::TouchUp => {
                self.scroll_accum_px = 0;
            }
        }
    }

    /// Feed optical flow `(dx, dy)` computed at 120Hz while `tip_down == true`.
    pub fn handle_motion(
        &mut self,
        dx: i32,
        dy: i32,
        now_ms: u64,
        cfg: &MouseConfig,
        out: &mut Vec<MousePacket>,
    ) {
        if !self.tip_down {
            return;
        }

        // Check if double-tap hold just crossed `drag_hold_ms` (250ms) -> engage Left Drag (`lb: 1`)!
        let mut lb_transition = 0;
        if self.in_second_tap && !self.tip_drag_locked && !self.side_lb_active {
            let held = now_ms.saturating_sub(self.tip_down_ms);
            if held >= cfg.drag_hold_ms {
                self.tip_drag_locked = true;
                lb_transition = 1;
            }
        }

        self.stroke_travel_px = self
            .stroke_travel_px
            .saturating_add(dx.abs().saturating_add(dy.abs()));

        if dx != 0 || dy != 0 || lb_transition != 0 {
            out.push(MousePacket {
                active: true,
                dx,
                dy,
                lb: lb_transition,
                ..MousePacket::default()
            });
        }
    }

    /// Periodic timer tick (e.g., every 10~20ms) so holding Press #2 stationary > 250ms
    /// immediately engages `lb: 1` even before sliding!
    pub fn handle_tick(&mut self, now_ms: u64, cfg: &MouseConfig, out: &mut Vec<MousePacket>) {
        if self.tip_down && self.in_second_tap && !self.tip_drag_locked && !self.side_lb_active {
            if now_ms.saturating_sub(self.tip_down_ms) >= cfg.drag_hold_ms {
                self.tip_drag_locked = true;
                out.push(MousePacket {
                    active: true,
                    lb: 1,
                    ..MousePacket::default()
                });
            }
        }
    }

    fn on_pen_tip(
        &mut self,
        pressed: bool,
        now_ms: u64,
        cfg: &MouseConfig,
        out: &mut Vec<MousePacket>,
    ) {
        if pressed == self.tip_down {
            return;
        }
        // Debounce mechanical microswitch bounce (< 12ms)
        if self.last_tip_edge_ms > 0 && now_ms.saturating_sub(self.last_tip_edge_ms) < TIP_DEBOUNCE_MS
        {
            return;
        }
        self.last_tip_edge_ms = now_ms;

        if pressed {
            self.tip_down = true;
            self.tip_down_ms = now_ms;
            self.stroke_travel_px = 0;
            self.scroll_accum_px = 0;
            self.tip_drag_locked = false;

            // Check if this press is within `< 320ms` of a clean Tap #1 release!
            if let Some(t_up1) = self.first_tap_up_ms.take() {
                if now_ms.saturating_sub(t_up1) < cfg.double_tap_ms {
                    self.in_second_tap = true;
                } else {
                    self.in_second_tap = false;
                }
            } else {
                self.in_second_tap = false;
            }

            // Notify host-bridge immediately that mouse mode is active
            out.push(MousePacket {
                active: true,
                ..MousePacket::default()
            });
        } else {
            // Pen-tip released!
            self.tip_down = false;
            self.last_tip_up_ms = Some(now_ms);
            self.scroll_accum_px = 0;
            let press_dur = now_ms.saturating_sub(self.tip_down_ms);

            if self.tip_drag_locked {
                // End of Double-Tap & Hold Drag -> release Left Mouse Button (`lb: -1`)
                self.tip_drag_locked = false;
                self.in_second_tap = false;
                self.first_tap_up_ms = None;
                out.push(MousePacket {
                    active: false,
                    lb: if self.side_lb_active { 0 } else { -1 },
                    ..MousePacket::default()
                });
            } else if self.in_second_tap {
                // Released 2nd tap within `<= drag_hold_ms` (250ms) -> Left Click!
                self.in_second_tap = false;
                self.first_tap_up_ms = None;
                let click_kind = if press_dur <= cfg.drag_hold_ms && !self.side_lb_active {
                    "left"
                } else {
                    ""
                };
                out.push(MousePacket {
                    active: false,
                    click: click_kind,
                    ..MousePacket::default()
                });
            } else {
                // Potential Tap #1 if short (`<= 300ms`) and minimal cursor travel (`<= 22px`)
                if press_dur <= MAX_FIRST_TAP_MS && self.stroke_travel_px <= MAX_FIRST_TAP_TRAVEL_PX
                {
                    self.first_tap_up_ms = Some(now_ms);
                } else {
                    self.first_tap_up_ms = None;
                }
                out.push(MousePacket {
                    active: false,
                    ..MousePacket::default()
                });
            }
        }
    }

    fn side_button(&mut self, left: bool, pressed: bool, out: &mut Vec<MousePacket>) {
        let state = if left { &mut self.side_lb_active } else { &mut self.side_rb_active };
        if *state == pressed { return; }
        *state = pressed;
        self.in_second_tap = false;
        self.first_tap_up_ms = None;
        // A tip drag and a physical left press share one host button.
        if left && self.tip_drag_locked { return; }
        let edge = if pressed { 1 } else { -1 };
        out.push(MousePacket {
            active: self.tip_down,
            lb: if left { edge } else { 0 },
            rb: if left { 0 } else { edge },
            ..MousePacket::default()
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_double_tap_left_click_under_320ms() {
        let cfg = MouseConfig::default();
        let mut g = GestureEngine::new();
        let mut out = Vec::new();

        // Tap 1: down @ 100ms, up @ 190ms (90ms tap)
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: true,
            },
            100,
            &cfg,
            &mut out,
        );
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: false,
            },
            190,
            &cfg,
            &mut out,
        );
        out.clear();

        // Tap 2: down @ 360ms (170ms gap < 320ms), up @ 450ms (90ms <= 250ms) -> Left Click!
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: true,
            },
            360,
            &cfg,
            &mut out,
        );
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: false,
            },
            450,
            &cfg,
            &mut out,
        );

        assert!(
            out.iter().any(|p| p.click == "left"),
            "expected click='left', got {:?}",
            out
        );
    }

    #[test]
    fn test_double_tap_hold_over_250ms_becomes_left_drag() {
        let cfg = MouseConfig::default();
        let mut g = GestureEngine::new();
        let mut out = Vec::new();

        // Tap 1: 100..180ms
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: true,
            },
            100,
            &cfg,
            &mut out,
        );
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: false,
            },
            180,
            &cfg,
            &mut out,
        );
        out.clear();

        // Tap 2: down @ 350ms, held past 610ms (260ms >= 250ms) -> lb: 1!
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: true,
            },
            350,
            &cfg,
            &mut out,
        );
        g.handle_tick(610, &cfg, &mut out);
        assert!(out.iter().any(|p| p.lb == 1), "expected lb=1 drag start: {:?}", out);

        // Move while dragging
        out.clear();
        g.handle_motion(12, -5, 630, &cfg, &mut out);
        assert_eq!(out.len(), 1);
        assert_eq!((out[0].dx, out[0].dy, out[0].active), (12, -5, true));

        // Release pen tip -> lb: -1!
        out.clear();
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: false,
            },
            800,
            &cfg,
            &mut out,
        );
        assert!(out.iter().any(|p| p.lb == -1 && !p.active), "expected lb=-1: {:?}", out);
    }

    #[test]
    fn test_rowing_reposition_after_long_swipe_does_not_false_click() {
        let cfg = MouseConfig::default();
        let mut g = GestureEngine::new();
        let mut out = Vec::new();

        // Swipe 1: travel 200px in 200ms
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: true,
            },
            100,
            &cfg,
            &mut out,
        );
        g.handle_motion(200, 0, 200, &cfg, &mut out);
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: false,
            },
            280,
            &cfg,
            &mut out,
        );
        out.clear();

        // Put pen back down 150ms later & lift -> MUST NOT false-click!
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: true,
            },
            430,
            &cfg,
            &mut out,
        );
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: false,
            },
            510,
            &cfg,
            &mut out,
        );
        assert!(out.iter().all(|p| p.click.is_empty() && p.lb == 0));
    }

    #[test]
    fn test_buttons_with_and_without_contact() {
        let cfg = MouseConfig::default();
        for contact in [false, true] {
            let mut g = GestureEngine::new();
            let mut out = Vec::new();
            g.handle_input(RawInputEvent::Key { code: KEY_CAMERA, pressed: contact }, 100, &cfg, &mut out);
            out.clear();
            for code in [KEY_VOLUMEUP, KEY_VOLUMEDOWN, crate::input::KEY_POWER] {
                for pressed in [true, true, false, false] {
                    g.handle_input(RawInputEvent::Key { code, pressed }, 200, &cfg, &mut out);
                }
            }
            assert_eq!(out.iter().map(|p| (p.lb,p.rb)).collect::<Vec<_>>(),
                       [(1,0),(-1,0),(0,1),(0,-1)]);
        }
    }

    #[test]
    fn test_switch_releases_buttons_after_lift() {
        let cfg = MouseConfig::default();
        let mut g = GestureEngine::new();
        let mut out = Vec::new();
        for (code,pressed,t) in [(KEY_CAMERA,true,100),(KEY_VOLUMEUP,true,200),
                                  (KEY_CAMERA,false,400),(KEY_VOLUMEDOWN,true,500)] {
            g.handle_input(RawInputEvent::Key { code, pressed }, t, &cfg, &mut out);
        }
        out.clear();
        g.force_reset(&mut out);
        g.force_reset(&mut out);
        assert_eq!(out.len(),1);
        assert_eq!((out[0].lb,out[0].rb),(-1,-1));
    }

    #[test]
    fn test_touch_scroll_wheel_only_in_mouse_mode() {
        let cfg = MouseConfig::default();
        let mut g = GestureEngine::new();
        let mut out = Vec::new();

        // Touch slide while pen is in the air -> ignored!
        g.handle_input(RawInputEvent::TouchDelta { dx: 40, dy: 0 }, 100, &cfg, &mut out);
        assert!(out.is_empty());

        // Touch slide while pen tip is pressed -> emits wheel!
        g.handle_input(
            RawInputEvent::Key {
                code: KEY_CAMERA,
                pressed: true,
            },
            200,
            &cfg,
            &mut out,
        );
        out.clear();
        g.handle_input(RawInputEvent::TouchDelta { dx: 38, dy: 2 }, 220, &cfg, &mut out);
        assert_eq!(out.len(), 1);
        assert_eq!(out[0].wheel, 2);
    }
}
