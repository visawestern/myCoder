//! Small HTML helpers shared by every page.

/// Escape text that comes from data or user input.
pub fn esc(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for ch in value.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            _ => out.push(ch),
        }
    }
    out
}

/// Replace `{{name}}` placeholders. Templates are plain Rust string
/// constants, so no runtime template engine is needed.
pub fn fill(template: &str, vars: &[(&str, &str)]) -> String {
    let mut out = template.to_string();
    for (key, value) in vars {
        let needle = ["{{", key, "}}"].concat();
        out = out.replace(&needle, value);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn escapes_markup() {
        assert_eq!(esc(r#"<a href="x">Tom & Jerry's</a>"#), "&lt;a href=&quot;x&quot;&gt;Tom &amp; Jerry&#39;s&lt;/a&gt;");
    }

    #[test]
    fn fills_named_placeholders_without_touching_braces() {
        let out = fill("Hi {{name}}, you have {{n}} tokens", &[("name", "Ada"), ("n", "10")]);
        assert_eq!(out, "Hi Ada, you have 10 tokens");
    }
}
