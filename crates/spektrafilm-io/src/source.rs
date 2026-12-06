//! Opening a RAW file for rawler: mapped on the Mac's own disks, read once on a share.
//!
//! A mapped file is read by the kernel a page at a time, when the decoder touches it; on a share on the network a
//! page read again is a trip again, and a share that drops while the file is mapped stops the process (SIGBUS)
//! instead of failing the read. So a file on a share is read into memory in one go and dropped with the source
//! once decoded; a file too large for that margin is still mapped.

use std::path::Path;
use std::sync::Arc;

use rawler::rawsource::RawSource;

/// The largest file read into memory: 2 GB, and never more than a quarter of the Mac's memory.
fn read_limit() -> u64 {
    let quarter = physical_memory().map_or(u64::MAX, |bytes| bytes / 4);
    quarter.min(2 << 30)
}

#[cfg(target_os = "macos")]
fn physical_memory() -> Option<u64> {
    let mut bytes: u64 = 0;
    let mut size = std::mem::size_of::<u64>();
    let name = c"hw.memsize";
    // SAFETY: `bytes` and `size` are valid for the call; the name is NUL-terminated.
    let done = unsafe { libc::sysctlbyname(name.as_ptr(), (&mut bytes as *mut u64).cast(), &mut size, std::ptr::null_mut(), 0) };
    (done == 0).then_some(bytes)
}

#[cfg(not(target_os = "macos"))]
fn physical_memory() -> Option<u64> {
    None
}

/// Whether `path` lies on a share on the network (its file system isn't local). False when it can't be told.
#[cfg(target_os = "macos")]
pub fn on_network(path: &Path) -> bool {
    use std::os::unix::ffi::OsStrExt;
    let Ok(name) = std::ffi::CString::new(path.as_os_str().as_bytes()) else { return false };
    // SAFETY: `info` is plain data the call fills; the path is NUL-terminated.
    let mut info: libc::statfs = unsafe { std::mem::zeroed() };
    if unsafe { libc::statfs(name.as_ptr(), &mut info) } != 0 {
        return false;
    }
    info.f_flags & libc::MNT_LOCAL as u32 == 0
}

#[cfg(not(target_os = "macos"))]
pub fn on_network(_path: &Path) -> bool {
    false
}

/// The file's bytes, read once, as rawler's source; the path is kept for what reads it.
pub fn read_source(path: &Path) -> std::io::Result<RawSource> {
    let bytes = std::fs::read(path)?;
    Ok(RawSource::new_from_shared_vec(Arc::new(bytes)).with_path(path.canonicalize().unwrap_or_else(|_| path.to_owned())))
}

/// rawler's source for `path`: read into memory once on a share (within the memory margin), mapped elsewhere.
pub fn open_raw_source(path: &Path) -> std::io::Result<RawSource> {
    if on_network(path) && std::fs::metadata(path).map(|m| m.len() <= read_limit()).unwrap_or(false) {
        return read_source(path);
    }
    RawSource::new(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_startup_disk_is_not_a_share() {
        assert!(!on_network(&std::env::temp_dir()));
        assert!(read_limit() > 0 && read_limit() <= 2 << 30);
    }

    /// Read once or mapped, the same file decodes to the same image.
    #[test]
    fn a_file_read_once_decodes_as_a_mapped_one() {
        let Some(path) = std::env::var_os("QLICK_TEST_RAW").map(std::path::PathBuf::from).or_else(|| {
            let fixture = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../Photos/Leica M11/L1004394.DNG");
            fixture.exists().then_some(fixture)
        }) else {
            eprintln!("no RAW file to try (QLICK_TEST_RAW)");
            return;
        };
        let decode = |source: &RawSource| {
            let decoder = rawler::get_decoder(source).unwrap();
            let raw = decoder.raw_image(source, &rawler::decoders::RawDecodeParams::default(), false).unwrap();
            match raw.data {
                rawler::RawImageData::Integer(data) => data,
                rawler::RawImageData::Float(data) => data.iter().map(|v| v.to_bits() as u16).collect(),
            }
        };
        let mapped = RawSource::new(&path).unwrap();
        let read = read_source(&path).unwrap();
        assert_eq!(mapped.buf(), read.buf());
        assert_eq!(decode(&mapped), decode(&read));
    }

    /// Apple's decoder, from the file's URL or from its bytes read once: the same image. Two copies of the file, so
    /// the decoder's kept filter isn't reused.
    #[cfg(all(target_os = "macos", feature = "apple-raw"))]
    #[test]
    #[ignore = "requires a local camera RAW: set QLICK_TEST_RAW"]
    fn apple_decodes_a_file_read_once_as_from_its_url() {
        use crate::raw::{AppleRawDecoder, RawDecodeOptions, RawDecoder};
        let path = std::path::PathBuf::from(std::env::var_os("QLICK_TEST_RAW").expect("QLICK_TEST_RAW"));
        let dir = std::env::temp_dir().join(format!("qlick-read-once-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let extension = path.extension().unwrap();
        let (a, b) = (dir.join("a").with_extension(extension), dir.join("b").with_extension(extension));
        std::fs::copy(&path, &a).unwrap();
        std::fs::copy(&path, &b).unwrap();
        let options = || RawDecodeOptions { max_long_side: 1024, ..Default::default() };
        let from_url = AppleRawDecoder.decode(&a, options()).unwrap().image;
        // SAFETY: this test alone reads the variable, and it runs on its own (`--ignored`).
        unsafe { std::env::set_var("SPEKTRAFILM_READ_ONCE", "1") };
        let read_once = AppleRawDecoder.decode(&b, options()).unwrap().image;
        unsafe { std::env::remove_var("SPEKTRAFILM_READ_ONCE") };
        std::fs::remove_dir_all(&dir).ok();
        assert_eq!((from_url.width, from_url.height), (read_once.width, read_once.height));
        assert!(from_url.data == read_once.data);
    }
}
