use idna::uts46::{AsciiDenyList, DnsLength, Hyphens, Uts46};

#[unsafe(no_mangle)]
pub unsafe extern "C" fn wuhu_idna(
    to_ascii: bool,
    input: *const u8,
    input_len: usize,
    output: *mut u8,
    capacity: usize,
) -> usize {
    if input.is_null()
        || output.is_null()
        || input_len == 0
        || input_len > 2048
        || capacity > isize::MAX as usize
    {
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
    let bytes = if input.eq_ignore_ascii_case(bytes) {
        input
    } else {
        bytes
    };
    if bytes.len() > capacity {
        return 0;
    }
    unsafe { std::ptr::copy_nonoverlapping(bytes.as_ptr(), output, bytes.len()) };
    bytes.len()
}
