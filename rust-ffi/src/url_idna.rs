use idna::uts46::{AsciiDenyList, DnsLength, Hyphens, Uts46};

#[unsafe(no_mangle)]
pub unsafe extern "C" fn wuhu_idna(
    to_ascii: bool,
    input: *const u8,
    input_len: usize,
    output: *mut u8,
    capacity: usize,
) -> usize {
    if input.is_null() || input_len == 0 || input_len > isize::MAX as usize {
        return 0;
    }
    let input = unsafe { std::slice::from_raw_parts(input, input_len) };
    let uts = Uts46::new();
    let result = if to_ascii {
        uts.to_ascii(
            input,
            AsciiDenyList::EMPTY,
            Hyphens::Check,
            DnsLength::VerifyAllowRootDot,
        )
        .ok()
    } else {
        let (result, status) = uts.to_unicode(input, AsciiDenyList::EMPTY, Hyphens::Allow);
        status.is_ok().then_some(result)
    };
    let Some(result) = result else { return 0 };
    let bytes = result.as_bytes();
    // Swift 6.4.1's ICU URL hook returns the source if the complete mapped
    // result differs only in ASCII case, in both directions.
    let bytes = if input.eq_ignore_ascii_case(bytes) {
        input
    } else {
        bytes
    };
    if !output.is_null() && !bytes.is_empty() && bytes.len() <= capacity {
        unsafe { std::ptr::copy_nonoverlapping(bytes.as_ptr(), output, bytes.len()) };
    }
    bytes.len()
}

#[cfg(test)]
mod tests {
    use super::wuhu_idna;
    use std::ptr::null_mut;

    fn convert(ascii: bool, input: &[u8]) -> Option<Vec<u8>> {
        let count = unsafe { wuhu_idna(ascii, input.as_ptr(), input.len(), null_mut(), 0) };
        if count == 0 {
            return None;
        }
        let mut bytes = vec![0; count];
        let written = unsafe {
            wuhu_idna(
                ascii,
                input.as_ptr(),
                input.len(),
                bytes.as_mut_ptr(),
                bytes.len(),
            )
        };
        assert_eq!(written, count);
        Some(bytes)
    }

    #[test]
    fn matches_foundation_case_when_the_mapping_only_changes_ascii_case() {
        for ascii in [false, true] {
            assert_eq!(convert(ascii, b"EXAMPLE.com").unwrap(), b"EXAMPLE.com");
        }
        assert_eq!(
            convert(true, b"XN--BCHER-KVA.example").unwrap(),
            b"XN--BCHER-KVA.example"
        );
        assert_eq!(
            convert(false, b"XN--BCHER-KVA.example").unwrap(),
            "bücher.example".as_bytes()
        );
        assert_eq!(
            convert(true, "Bücher.example".as_bytes()).unwrap(),
            b"xn--bcher-kva.example"
        );
    }

    #[test]
    fn reports_expanded_size_without_writing_on_short_buffers() {
        let input = ["㌖"; 120].join(".");
        let mapped = ["キロメートル"; 120].join(".");
        assert!(mapped.len() > 2048);
        assert!(mapped.len() > 4 * input.len());
        let mut short = vec![0xA5; mapped.len() - 1];
        let size = unsafe {
            wuhu_idna(
                false,
                input.as_ptr(),
                input.len(),
                short.as_mut_ptr(),
                short.len(),
            )
        };
        assert_eq!(size, mapped.len());
        assert!(short.iter().all(|&byte| byte == 0xA5));
        assert_eq!(convert(false, input.as_bytes()).unwrap(), mapped.as_bytes());
    }

    #[test]
    fn validates_lengths_according_to_the_operation() {
        assert!(convert(true, b"").is_none());
        assert!(convert(true, b"\xff").is_none());
        assert!(convert(false, b"xn--abc.example").is_none());
        assert!(convert(true, "\u{200d}.example".as_bytes()).is_none());
        assert!(convert(true, &[b'a'; 63]).is_some());
        assert!(convert(true, &[b'a'; 64]).is_none());
        assert_eq!(convert(false, &[b'a'; 2049]).unwrap(), vec![b'a'; 2049]);
        let invalid =
            unsafe { wuhu_idna(true, b"a".as_ptr(), isize::MAX as usize + 1, null_mut(), 0) };
        assert_eq!(invalid, 0);
    }
}
