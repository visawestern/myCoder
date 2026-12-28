use std::process::Command;

fn check(args: &[&str], code: i32, stdout: &str, stderr: &str) {
    let output = Command::new(env!("CARGO_BIN_EXE_cli"))
        .args(args)
        .output()
        .unwrap();
    assert_eq!(output.status.code(), Some(code));
    assert_eq!(output.stdout, stdout.as_bytes());
    assert_eq!(output.stderr, stderr.as_bytes());
}

#[test]
fn card() {
    check(&["card:42"], 0, "saved 42\n", "");
}
#[test]
fn unrelated() {
    check(&["note:42"], 0, "", "");
}
#[test]
fn malformed() {
    check(&["card:0"], 2, "", "invalid card\n");
}
#[test]
fn cancelled() {
    check(&["card:42", "--cancel"], 3, "", "cancelled\n");
}
