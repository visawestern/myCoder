use std::io::{self, Write};

/// The caller owns cancellation. No bytes are written after a pre-write cancellation.
pub fn save(line: &str, cancelled: bool, out: &mut impl Write) -> io::Result<()> {
    if cancelled {
        return Err(io::Error::from(io::ErrorKind::Interrupted));
    }
    if let Some(id) = card_core::parse(line)
        .map_err(|message| io::Error::new(io::ErrorKind::InvalidInput, message))?
    {
        writeln!(out, "saved {id}")?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use io::ErrorKind::{Interrupted, PermissionDenied};

    #[derive(Default)]
    struct Denied(usize);
    impl Write for Denied {
        fn write(&mut self, _: &[u8]) -> io::Result<usize> {
            self.0 += 1;
            Err(PermissionDenied.into())
        }
        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    #[test]
    fn isolated_failure_reaches_caller() {
        let mut out = Denied::default();
        assert_eq!(
            save("card:42", false, &mut out).unwrap_err().kind(),
            PermissionDenied
        );
        assert_eq!(out.0, 1);
    }

    #[test]
    fn cancellation_and_skip_prevent_writes() {
        let mut out = Denied::default();
        assert_eq!(
            save("card:42", true, &mut out).unwrap_err().kind(),
            Interrupted
        );
        save("note:42", false, &mut out).unwrap();
        assert_eq!(out.0, 0);
    }
}
