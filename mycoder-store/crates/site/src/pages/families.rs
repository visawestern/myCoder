//! Model-family labels, brand marks and tiles.

pub use super::family_logos::{FamilyLogo, FAMILY_LOGOS};

pub fn family_label(family: &str) -> &str {
    match family {
        "ANTHROPIC" => "Anthropic",
        "OPENAI" => "OpenAI",
        "GOOGLE" => "Google",
        "XAI" => "xAI",
        "MOONSHOT" => "Moonshot AI",
        "DEEPSEEK" => "DeepSeek",
        "ZHIPU" => "Z.ai",
        "QWEN" => "Qwen",
        "MINIMAX" => "MiniMax",
        "MISTRAL" => "Mistral AI",
        "META" => "Meta",
        "COHERE" => "Cohere",
        "VOYAGE" => "Voyage AI",
        "BAAI" => "BAAI",
        "AMAZON" => "Amazon",
        "NVIDIA" => "NVIDIA",
        "MICROSOFT" => "Microsoft",
        "BYTEDANCE" => "ByteDance",
        "PERPLEXITY" => "Perplexity",
        "HUGGINGFACE" => "Hugging Face",
        "TENCENT" => "Tencent",
        "INCLUSIONAI" => "Inclusion AI",
        "AIONLABS" => "Aion Labs",
        "XIAOMI" => "Xiaomi",
        "LIQUID" => "Liquid AI",
        "STEPFUN" => "StepFun",
        "SAKANA" => "Sakana AI",
        "UPSTAGE" => "Upstage",
        "PRISMML" => "Prism ML",
        "THEDRUMMER" => "TheDrummer",
        "SCALEDOWN" => "ScaleDown",
        "INFERENCENET" => "Inference.net",
        "THINKINGMACHINES" => "Thinking Machines",
        "REFLECTION" => "Reflection",
        "PERCEPTRON" => "Perceptron",
        "BAIDU" => "Baidu",
        other => other,
    }
}

pub fn family_logo(family: &str) -> Option<&'static FamilyLogo> {
    FAMILY_LOGOS.iter().find(|logo| logo.family == family)
}

fn fallback_tile(family: &str) -> String {
    let mark: String = family.chars().take(3).collect();
    format!(
        r#"<span class="nv-vitem__tile nv-vitem__tile--text" style="background:#334155" aria-hidden="true">{mark}</span>"#
    )
}

/// Official square marks collected from the companies' own sites. These
/// render as images so their original colours survive.
fn official_mark(family: &str) -> Option<&'static str> {
    match family {
        "GOOGLE" => Some("/assets/brands/google.svg"),
        "ZHIPU" => Some("/assets/brands/zai.svg"),
        "COHERE" => Some("/assets/brands/cohere.png"),
        "VOYAGE" => Some("/assets/brands/voyage.ico"),
        _ => None,
    }
}

const PROVIDER_INDEX: &str = include_str!("../../public/assets/providers/index.txt");

/// Official provider marks collected from the upstream model explorer.
fn provider_mark(family: &str) -> Option<String> {
    let lower = family.to_lowercase();
    let slug = match lower.as_str() {
        "google" => "googlegemini",
        "mistral" => "mistralai",
        other => other,
    };
    let file = PROVIDER_INDEX.lines().find(|line| {
        line.strip_prefix(slug)
            .is_some_and(|rest| rest.starts_with('.'))
    })?;
    Some(format!(
        r#"<span class="nv-vitem__tile nv-vitem__tile--img" style="background:#ffffff" aria-hidden="true"><img src="/assets/providers/{file}" alt="" loading="lazy" /></span>"#
    ))
}

pub fn family_tile(family: &str) -> String {
    if let Some(src) = official_mark(family) {
        return format!(
            r#"<span class="nv-vitem__tile nv-vitem__tile--img" style="background:#ffffff" aria-hidden="true"><img src="{src}" alt="" loading="lazy" /></span>"#
        );
    }
    let Some(logo) = family_logo(family) else {
        return provider_mark(family).unwrap_or_else(|| fallback_tile(family));
    };
    if let Some(path) = logo.path {
        format!(
            r#"<span class="nv-vitem__tile" style="background:{}" aria-hidden="true"><svg viewBox="{}" aria-hidden="true"><path d="{path}"/></svg></span>"#,
            logo.bg, logo.view_box
        )
    } else if let Some(mark) = logo.mark {
        format!(
            r#"<span class="nv-vitem__tile nv-vitem__tile--text" style="background:{}" aria-hidden="true">{mark}</span>"#,
            logo.bg
        )
    } else {
        fallback_tile(family)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_catalog_family_renders_a_tile() {
        for model in mycoder_catalog::models() {
            assert!(
                family_tile(&model.family).contains("nv-vitem__tile"),
                "no tile for family {}",
                model.family
            );
        }
    }

    #[test]
    fn anthropic_uses_the_claude_starburst() {
        let logo = family_logo("ANTHROPIC").unwrap();
        assert!(logo.path.unwrap().starts_with("m4.7144"));
    }

    #[test]
    fn major_brands_use_real_svg_paths() {
        for family in ["ANTHROPIC", "OPENAI", "GOOGLE", "DEEPSEEK", "XAI", "META"] {
            let logo = family_logo(family).unwrap();
            let path = logo.path.unwrap_or_else(|| panic!("{family} has no path"));
            assert!(path.len() > 60, "{family} path is too short");
            assert_eq!(logo.view_box, "0 0 24 24");
        }
    }

    #[test]
    fn family_entries_are_unique() {
        let mut seen = std::collections::HashSet::new();
        for logo in FAMILY_LOGOS {
            assert!(seen.insert(logo.family), "duplicate logo for {}", logo.family);
        }
    }

    #[test]
    fn new_families_fall_back_to_their_provider_mark() {
        assert!(family_tile("NVIDIA").contains("/assets/providers/nvidia.svg"));
        assert!(family_tile("TOTALLY-UNKNOWN").contains("nv-vitem__tile"));
    }

    #[test]
    fn official_marks_win_over_the_generated_table() {
        assert!(family_tile("GOOGLE").contains("google.svg"));
        assert!(family_tile("ZHIPU").contains("zai.svg"));
        assert!(family_tile("COHERE").contains("cohere.png"));
        assert!(family_tile("VOYAGE").contains("voyage.ico"));
        assert!(family_tile("OPENAI").contains("<svg"));
    }
}
