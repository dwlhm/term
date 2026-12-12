//! Exit codes, the same numbers every Term binary uses (src/app/cli/exit_code.odin,
//! docs/CLI.md). Only the ones termbridge returns are here; a code it starts
//! to return joins with the same value.

/// The operation succeeded.
pub const OK: u8 = 0;
/// The operation failed.
pub const ERROR: u8 = 1;
/// Bad arguments.
pub const USAGE: u8 = 2;

#[cfg(test)]
mod tests {
    /// The Odin binaries' table, read at build time: a number changed on one
    /// side fails here.
    const ODIN_EXIT_CODES: &str = include_str!("../../../src/app/cli/exit_code.odin");

    fn odin_value(name: &str) -> u8 {
        ODIN_EXIT_CODES
            .lines()
            .find_map(|line| {
                let (lhs, rhs) = line.split_once("::")?;
                if lhs.trim() != name {
                    return None;
                }
                rhs.split("//").next()?.trim().parse().ok()
            })
            .unwrap_or_else(|| panic!("{name} is not a number in exit_code.odin"))
    }

    #[test]
    fn codes_match_the_odin_binaries() {
        assert_eq!(super::OK, odin_value("EXIT_OK"));
        assert_eq!(super::ERROR, odin_value("EXIT_ERROR"));
        assert_eq!(super::USAGE, odin_value("EXIT_USAGE"));
    }
}
