use super::*;

fn start(system: bool, mic: bool) -> u64 {
    let dir = CString::new(std::env::temp_dir().as_os_str().as_encoded_bytes()).unwrap();
    assert_eq!(unsafe { lr_begin(dir.as_ptr(), 60, system, mic, 0) }, 0);
    lr_id()
}

#[test]
fn independent_sources() {
    for mask in 0..4 {
        let id = start(mask & 1 != 0, mask & 2 != 0);
        assert_eq!(lr_audio(), mask);
        for n in [1, 2, 3, 4] {
            assert_eq!(lr_event(id, n), 0);
            assert_eq!(lr_state(), (n + 1) % 5);
        }
        assert_eq!(lr_audio(), 0);
    }
}

#[test]
fn callback_from_cancelled_capture_cannot_stop_next() {
    let first = start(false, true);
    assert_eq!(lr_event(first, 5), 0);
    let next = start(true, false);
    for n in 1..=5 {
        assert_ne!(lr_event(first, n), 0);
        assert_eq!((lr_state(), lr_audio()), (1, 1));
    }
    assert_eq!(lr_event(next, 5), 0);
}

#[test]
fn bad_input_preserves_idle() {
    assert_ne!(unsafe { lr_begin(std::ptr::null(), 60, true, true, 3) }, 0);
    assert!(!unsafe { CStr::from_ptr(lr_error()) }.is_empty());
    let mut s = Session::default();
    for (dir, fps, delay) in [(".", 30, 0), ("/", 0, 0), ("/", 30, -1), ("/", 60, 11)] {
        assert!(s.begin(dir, fps, true, false, delay).is_err());
    }
    assert_eq!(lr_state(), 0);
}

#[test]
fn abort_from_all_active_states() {
    for n in 0..=3 {
        let id = start(true, true);
        for event in 1..=n {
            assert_eq!(lr_event(id, event), 0);
        }
        assert_eq!(lr_event(id, 5), 0);
        assert_eq!(lr_state(), 0);
    }
}

#[test]
fn rejects_duplicate_start_and_out_of_order_events() {
    let id = start(true, false);
    let file = unsafe { CStr::from_ptr(lr_path()) }.to_owned();
    let dir = CString::new("/").unwrap();
    assert_ne!(unsafe { lr_begin(dir.as_ptr(), 30, false, true, 0) }, 0);
    assert_eq!(unsafe { CStr::from_ptr(lr_path()) }, file.as_c_str());
    assert_eq!((lr_id(), lr_audio()), (id, 1));
    for event in [2, 3, 4, 0] {
        assert_ne!(lr_event(id, event), 0);
    }
    assert_eq!(lr_event(id, 1), 0);
    assert_eq!(lr_event(id, 3), 0);
    assert_ne!(lr_event(id, 2), 0);
    assert_eq!(lr_event(id, 4), 0);
    assert_ne!(lr_event(id, 4), 0);
}

#[test]
fn h264_dimensions() {
    for (w, h, a, b) in [
        (0, 720, 0, 0),
        (1920, 1080, 1920, 1080),
        (6016, 3384, 4096, 2304),
        (3200, 3200, 2304, 2304),
        (2160, 3840, 2160, 3840),
        (1, 9, 2, 10),
    ] {
        assert_eq!(
            lr_dimensions(w, h),
            LRSize {
                width: a,
                height: b
            }
        );
    }
}
