//! Recording policy. The macOS adapter serializes all calls on the main thread.
use std::{
    cell::RefCell,
    ffi::{c_char, CStr, CString},
    path::Path,
    time::{SystemTime, UNIX_EPOCH},
};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(i32)]
enum Phase {
    #[default]
    Idle,
    Countdown,
    Starting,
    Recording,
    Finishing,
}

type Outcome = Result<(), &'static str>;

#[derive(Default)]
struct Session {
    phase: Phase,
    id: u64,
    audio: i32,
    path: CString,
    error: CString,
}

impl Session {
    fn begin(&mut self, dir: &str, fps: i32, system: bool, mic: bool, delay: i32) -> Outcome {
        if self.phase != Phase::Idle {
            return Err("请先结束当前录制");
        }
        if !matches!(fps, 24 | 25 | 30 | 50 | 60) || !(0..=10).contains(&delay) {
            return Err("无效的帧率或倒计时");
        }
        let dir = Path::new(dir);
        if !dir.is_absolute() || !dir.is_dir() {
            return Err("保存目录不存在，请重新选择");
        }
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|_| "请检查系统时间")?
            .as_micros();
        let id = self.id.checked_add(1).ok_or("请重新启动 Lumare")?;
        let path = dir.join(format!("Lumare-{stamp}-{id}.mp4"));
        if path.as_os_str().len() >= 1024 {
            return Err("保存路径过长，请选择其他目录");
        }
        match path.symlink_metadata() {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
            Err(_) => return Err("无法访问保存目录"),
            Ok(_) => return Err("录制文件已存在，请重试"),
        }
        self.path =
            CString::new(path.as_os_str().as_encoded_bytes()).map_err(|_| "无效的保存路径")?;
        self.id = id;
        self.phase = Phase::Countdown;
        self.audio = i32::from(system) | (i32::from(mic) << 1);
        Ok(())
    }

    fn event(&mut self, id: u64, event: i32) -> Outcome {
        use Phase::*;
        if id != self.id || self.phase == Idle {
            return Err("录制会话已结束");
        }
        self.phase = match (self.phase, event) {
            (Countdown, 1) => Starting,
            (Starting, 2) => Recording,
            (Starting | Recording, 3) => Finishing,
            // A capture target may disappear, causing a system-initiated finish.
            (Starting | Recording | Finishing, 4) | (_, 5) => Idle,
            _ => return Err("此时无法执行该操作"),
        };
        if self.phase == Idle {
            self.audio = 0;
        }
        Ok(())
    }

    fn apply(&mut self, action: impl FnOnce(&mut Self) -> Outcome) -> i32 {
        match action(self) {
            Ok(()) => {
                self.error = CString::default();
                0
            }
            Err(message) => {
                self.error = CString::new(message).unwrap_or_default();
                1
            }
        }
    }
}

thread_local! { static SESSION: RefCell<Session> = RefCell::default(); }

/// # Safety
/// Pass NULL or a readable, NUL-terminated UTF-8 string valid for this call.
#[no_mangle]
pub unsafe extern "C" fn lr_begin(
    directory: *const c_char,
    fps: i32,
    system: bool,
    mic: bool,
    delay: i32,
) -> i32 {
    SESSION.with_borrow_mut(|s| {
        s.apply(|s| {
            if directory.is_null() {
                return Err("请选择保存目录");
            }
            let dir = unsafe { CStr::from_ptr(directory) }
                .to_str()
                .map_err(|_| "目录编码无效")?;
            s.begin(dir, fps, system, mic, delay)
        })
    })
}

#[no_mangle]
pub extern "C" fn lr_event(id: u64, event: i32) -> i32 {
    SESSION.with_borrow_mut(|s| s.apply(|s| s.event(id, event)))
}
#[no_mangle]
pub extern "C" fn lr_id() -> u64 {
    SESSION.with_borrow(|s| s.id)
}
#[no_mangle]
pub extern "C" fn lr_state() -> i32 {
    SESSION.with_borrow(|s| s.phase as i32)
}
#[no_mangle]
pub extern "C" fn lr_audio() -> i32 {
    SESSION.with_borrow(|s| s.audio)
}
#[no_mangle]
pub extern "C" fn lr_path() -> *const c_char {
    SESSION.with_borrow(|s| s.path.as_ptr())
}
#[no_mangle]
pub extern "C" fn lr_error() -> *const c_char {
    SESSION.with_borrow(|s| s.error.as_ptr())
}

#[repr(C)]
#[derive(Debug, PartialEq)]
pub struct LRSize {
    pub width: i32,
    pub height: i32,
}

/// Bound each orientation to 4096x2304, preserving aspect and 4:2:0 alignment.
#[no_mangle]
pub extern "C" fn lr_dimensions(width: i32, height: i32) -> LRSize {
    if width <= 0 || height <= 0 {
        return LRSize {
            width: 0,
            height: 0,
        };
    }
    let scale = 1.0_f64
        .min(4096. / f64::from(width.max(height)))
        .min(2304. / f64::from(width.min(height)));
    let even = |v| ((f64::from(v) * scale / 2.).round() as i32).max(1) * 2;
    LRSize {
        width: even(width),
        height: even(height),
    }
}

mod movie;
#[cfg(test)]
mod tests;
