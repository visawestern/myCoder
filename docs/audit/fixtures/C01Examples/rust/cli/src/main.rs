use std::{env, io, process::ExitCode};

fn main() -> ExitCode {
    let mut args = env::args().skip(1);
    let line = args.next().unwrap_or_default();
    let cancelled = args.next().as_deref() == Some("--cancel");
    match storage::save(&line, cancelled, &mut io::stdout().lock()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) if error.kind() == io::ErrorKind::Interrupted => {
            eprintln!("cancelled");
            ExitCode::from(3)
        }
        Err(error) => {
            eprintln!("{error}");
            ExitCode::from(2)
        }
    }
}
