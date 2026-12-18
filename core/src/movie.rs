//! Fast structural check of a finalized local MP4. Skip media payloads, including
//! extended-size boxes in long recordings. Never allocate from a file length.
use std::{
    ffi::{c_char, CStr},
    fs::File,
    io::{self, Read, Seek, SeekFrom},
    ops::Range,
};

type Span = Range<u64>;
struct Scanner<R> {
    reader: R,
    budget: u32,
}

impl<R: Read + Seek> Scanner<R> {
    fn bytes<const N: usize>(&mut self, at: u64) -> io::Result<[u8; N]> {
        self.reader.seek(SeekFrom::Start(at))?;
        let mut buf = [0; N];
        self.reader.read_exact(&mut buf)?;
        Ok(buf)
    }

    fn next(&mut self, span: &mut Span) -> io::Result<([u8; 4], Span)> {
        let start = span.start;
        let remaining = span.end - start;
        if self.budget == 0 || remaining < 8 {
            return Err(io::ErrorKind::InvalidData.into());
        }
        self.budget -= 1;
        let head = self.bytes::<8>(start)?;
        let len = u32::from_be_bytes(head[..4].try_into().unwrap());
        let (size, header) = match len {
            0 => (remaining, 8),
            1 if remaining >= 16 => (u64::from_be_bytes(self.bytes(start + 8)?), 16),
            _ => (u64::from(len), 8),
        };
        if size < header || size > remaining {
            return Err(io::ErrorKind::InvalidData.into());
        }
        span.start += size;
        Ok((head[4..].try_into().unwrap(), start + header..span.start))
    }

    fn child(&mut self, mut parent: Span, tag: &[u8; 4]) -> io::Result<Span> {
        while !parent.is_empty() {
            let (kind, span) = self.next(&mut parent)?;
            if &kind == tag {
                return Ok(span);
            }
        }
        Err(io::ErrorKind::InvalidData.into())
    }

    fn tracks(&mut self, size: u64) -> io::Result<i32> {
        let mut movie = self.child(0..size, b"moov")?;
        let mut flags = 0;
        while !movie.is_empty() {
            let (kind, track) = self.next(&mut movie)?;
            if &kind != b"trak" {
                continue;
            }
            let media = self.child(track, b"mdia")?;
            let handler = self.child(media.clone(), b"hdlr")?;
            if handler.end - handler.start < 12 {
                return Err(io::ErrorKind::InvalidData.into());
            }
            let flag = match &self.bytes::<4>(handler.start + 8)? {
                b"vide" => 1,
                b"soun" => 2,
                _ => continue,
            };
            let info = self.child(media, b"minf")?;
            let table = self.child(info, b"stbl")?;
            let sizes = self.child(table, b"stsz")?;
            if sizes.end - sizes.start < 12 {
                return Err(io::ErrorKind::InvalidData.into());
            }
            // FullBox flags + default sample size + sample count
            if u32::from_be_bytes(self.bytes(sizes.start + 8)?) > 0 {
                flags |= flag;
            }
        }
        Ok(flags)
    }
}

/// Return a bit mask of nonempty tracks (video=1, audio=2). A negative value
/// means the file could not be inspected, not necessarily that it is corrupt.
///
/// # Safety
/// The caller supplies a NUL-terminated UTF-8 path valid for the duration.
#[no_mangle]
pub unsafe extern "C" fn lr_movie_tracks(path: *const c_char) -> i32 {
    if path.is_null() {
        return -1;
    }
    let Ok(path) = unsafe { CStr::from_ptr(path) }.to_str() else {
        return -1;
    };
    let Ok(reader) = File::open(path) else {
        return -1;
    };
    let Ok(meta) = reader.metadata() else {
        return -1;
    };
    if !meta.is_file() {
        return -1;
    }
    Scanner {
        reader,
        budget: 8192,
    }
    .tracks(meta.len())
    .unwrap_or(-1)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;
    fn atom(kind: &[u8; 4], body: &[u8]) -> Vec<u8> {
        [&((body.len() as u32 + 8).to_be_bytes())[..], kind, body].concat()
    }
    fn track(kind: &[u8; 4], count: u32) -> Vec<u8> {
        let h = atom(b"hdlr", &[&[0u8; 8][..], kind].concat());
        let s = atom(b"stsz", &[&[0u8; 8][..], &count.to_be_bytes()].concat());
        let m = atom(b"minf", &atom(b"stbl", &s));
        atom(b"trak", &atom(b"mdia", &[h, m].concat()))
    }
    fn scan(data: &[u8]) -> io::Result<i32> {
        Scanner {
            reader: Cursor::new(data),
            budget: 8192,
        }
        .tracks(data.len() as u64)
    }
    #[test]
    fn skips_empty_tracks_and_media() {
        for count in [0, 1] {
            let tracks = [track(b"vide", 4), track(b"soun", count)].concat();
            let mut bytes = b"\0\0\0\x01mdat".to_vec();
            bytes.extend(16u64.to_be_bytes());
            bytes.extend(atom(b"moov", &tracks));
            assert_eq!(scan(&bytes).unwrap(), if count == 0 { 1 } else { 3 });
            for end in 0..bytes.len() {
                assert!(scan(&bytes[..end]).is_err());
            }
        }
    }
    #[test]
    fn rejects_invalid_lengths() {
        for len in [0, 1, 3, 7, 9, u32::MAX] {
            let data = [&len.to_be_bytes()[..], b"trak"].concat();
            assert!(scan(&data).is_err());
        }
    }
}
