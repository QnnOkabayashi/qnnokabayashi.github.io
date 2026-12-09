use syntect::html::{ClassStyle, ClassedHTMLGenerator};
pub use syntect::parsing::SyntaxSet;
use syntect::util::LinesWithEndings;

pub fn esc(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

pub fn highlight(ss: &SyntaxSet, lang: &str, src: &str) -> String {
    let Some(syntax) = ss.find_syntax_by_token(lang) else {
        return esc(src);
    };
    let mut html = ClassedHTMLGenerator::new_with_class_style(syntax, ss, ClassStyle::Spaced);
    for line in LinesWithEndings::from(src) {
        html.parse_html_for_line_which_includes_newline(line)
            .unwrap();
    }
    html.finalize()
}
