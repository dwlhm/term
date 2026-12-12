//! A peer's name: the same rules as a named grant's (src/app/cli/
//! cli_grant_store.odin, grant_name_problem), since the name is the
//! principal its streams act as, grants/<name>.lua, peers/<name>.pub and
//! peers/<name>.sock.

/// session_wire's NARROW_PRINCIPAL_MAX: a principal is at most 64 bytes.
pub const NAME_MAX: usize = 64;

/// Why name cannot name a peer, or None.
pub fn problem(name: &str) -> Option<String> {
    if name.is_empty() {
        return Some("a peer name cannot be empty".into());
    }
    if name.len() > NAME_MAX {
        return Some(format!("a peer name is at most {NAME_MAX} bytes"));
    }
    if name == "local" {
        return Some("the name \"local\" belongs to the local transport".into());
    }
    for c in name.chars() {
        let r = c as u32;
        if r < 0x20 || r == 0x7f || (0x80..0xa0).contains(&r) {
            return Some("a peer name has no control characters".into());
        }
        if c == '/' || c == '\\' {
            return Some("a peer name cannot contain a path separator".into());
        }
    }
    if name == "." || name == ".." {
        return Some("a peer name cannot be a directory entry".into());
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The cases grant_name_problem refuses, and some it takes.
    #[test]
    fn names_follow_the_grant_rules() {
        for bad in [
            "",
            "local",
            ".",
            "..",
            "a/b",
            "a\\b",
            "tab\there",
            "del\u{7f}",
            "c1\u{85}",
        ] {
            assert!(problem(bad).is_some(), "{bad:?} should be refused");
        }
        assert!(problem(&"x".repeat(NAME_MAX + 1)).is_some());
        for good in [
            "laptop",
            "ssh:server",
            "ci runner",
            "ノード",
            &"x".repeat(NAME_MAX),
        ] {
            assert_eq!(problem(good), None, "{good:?}");
        }
    }
}
