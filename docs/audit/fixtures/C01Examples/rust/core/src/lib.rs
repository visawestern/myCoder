use std::num::NonZeroU16;

// An unknown record kind is ineligible. A malformed card is an input error.
pub fn parse(line: &str) -> Result<Option<NonZeroU16>, &'static str> {
    line.strip_prefix("card:")
        .map(|value| value.parse().map_err(|_| "invalid card"))
        .transpose()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_card() {
        assert_eq!(parse("card:42"), Ok(NonZeroU16::new(42)));
    }

    #[test]
    fn skip_unrelated_but_reject_invalid() {
        assert_eq!(parse("note:42"), Ok(None));
        assert_eq!(parse("card:0"), Err("invalid card"));
        assert_eq!(parse("card:no"), Err("invalid card"));
    }
}
