//! FAQ page.

use axum::extract::Extension;
use axum::response::Html;

use crate::html::esc;
use crate::i18n::Lang;
use crate::layout::{PageMeta, Theme};
use crate::pages::{page, section_head};

const FAQ: &[(&str, &str)] = &[
    (
        "Is there a subscription?",
        "No. You buy tokens into a balance and spend them per request. There is no plan, no seat and no recurring charge.",
    ),
    (
        "What is the minimum top-up?",
        "$10. Any amount from $10 can be added to the balance.",
    ),
    (
        "How is a request priced?",
        "Per token, at the selected model's published rate: input tokens, completion tokens, cached reads and cache writes, each at its own per-1M price. The full rate card is on the Models page.",
    ),
    (
        "Which API formats are supported?",
        "OpenAI chat and Responses, Anthropic Messages, and embeddings. One key and one model id work across all of them.",
    ),
    (
        "What happens when my balance runs out?",
        "Requests stop being served and the API returns 402 with an insufficient_balance error. Top up and the same key keeps working.",
    ),
    (
        "Are cached tokens billed differently?",
        "Yes. Cached input that is read from cache is billed at the cached-read rate and cache writes at the cached-write rate. Models without cached pricing simply show a dash.",
    ),
    (
        "Why do some models have two prices?",
        "A few models charge a higher rate above a context threshold, such as 272K tokens. Both brackets are listed under the model and the request is billed at the bracket it falls into.",
    ),
    (
        "How do I check my key?",
        "Open the Check page, paste the key, and the site calls the free /v1/models endpoint. It reports whether the key is valid and how many models it can see, without spending balance.",
    ),
];

pub async fn faq(
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
) -> Html<String> {
    let items = FAQ
        .iter()
        .map(|(question, answer)| {
            format!(
                r#"<details class="nv-faq__item">
  <summary class="nv-faq__q"><span>{}</span><span class="nv-faq__icon" aria-hidden="true"></span></summary>
  <div class="nv-faq__a"><div class="nv-faq__a-inner">{}</div></div>
</details>"#,
                esc(question),
                esc(answer)
            )
        })
        .collect::<String>();

    let content = format!(
        r#"<section class="nv-section nv-faq-section">
  <div class="nv-shell">
    {}
    <div class="nv-faq">{items}</div>
  </div>
</section>"#,
        section_head(
            "FAQ",
            "Questions,<br /><span class=\"nv-accent\">answered</span>",
            "Operational detail for teams evaluating the gateway."
        )
    );

    let meta = PageMeta {
        title: "FAQ — myCoder",
        description: "myCoder FAQ: pay-as-you-go pricing, minimum top-up, API formats, cached tokens, context tiers and key checks.",
        path: "/faq",
        route: "faq",
    };
    page(&meta, theme, lang, "/faq", content)
}
