use std::fmt::Write;
use std::{fs, io};
use syntect::html::{ClassStyle, ClassedHTMLGenerator};
use syntect::parsing::SyntaxSet;
use syntect::util::LinesWithEndings;

fn esc(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

fn highlight(ss: &SyntaxSet, lang: &str, src: &str) -> String {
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

fn attr<'a>(tag: &'a str, name: &str) -> Option<&'a str> {
    tag.split_whitespace().find_map(|part| {
        part.strip_prefix(name)?
            .strip_prefix("=\"")?
            .strip_suffix('"')
    })
}

enum Chunk<'a> {
    Code {
        lang: &'a str,
        src: &'a str,
    },
    Footnote(&'a str),
    Heading {
        open: &'a str,
        id: &'a str,
        inner: &'a str,
        close: &'a str,
    },
    Raw(&'a str),
}

struct Chunks<'a>(&'a str);

impl<'a> Chunks<'a> {
    fn parse_code(&mut self) -> Option<Chunk<'a>> {
        if !self.0.starts_with("<script ") && !self.0.starts_with("<script>") {
            return None;
        }
        let (open, after) = self.0.split_once('>')?;
        let (code, tail) = after.split_once("</script>")?;
        let chunk = if attr(open, "class") == Some("code") {
            Chunk::Code {
                lang: attr(open, "data-lang").unwrap_or(""),
                src: code.trim_start_matches('\n').trim_end(),
            }
        } else {
            Chunk::Raw(&self.0[..self.0.len() - tail.len()])
        };
        self.0 = tail;
        Some(chunk)
    }

    fn parse_footnote(&mut self) -> Option<Chunk<'a>> {
        let (note, tail) = self.0.strip_prefix("<footnote>")?.split_once("</footnote>")?;
        self.0 = tail;
        Some(Chunk::Footnote(note.trim()))
    }

    fn parse_heading(&mut self) -> Option<Chunk<'a>> {
        let (_, close) = [("<h2 ", "</h2>"), ("<h3 ", "</h3>")]
            .into_iter()
            .find(|(prefix, _)| self.0.starts_with(prefix))?;
        let (open, after) = self.0.split_once('>')?;
        let id = attr(open, "id")?;
        let (inner, tail) = after.split_once(close)?;
        self.0 = tail;
        Some(Chunk::Heading {
            open,
            id,
            inner,
            close,
        })
    }

    fn take_raw(&mut self) -> Chunk<'a> {
        let step = self.0.chars().next().unwrap().len_utf8();
        let next = self.0[step..].find('<').map_or(self.0.len(), |i| step + i);
        let (text, tail) = self.0.split_at(next);
        self.0 = tail;
        Chunk::Raw(text)
    }
}

impl<'a> Iterator for Chunks<'a> {
    type Item = Chunk<'a>;

    fn next(&mut self) -> Option<Self::Item> {
        if self.0.is_empty() {
            return None;
        }
        self.parse_code()
            .or_else(|| self.parse_footnote())
            .or_else(|| self.parse_heading())
            .or_else(|| Some(self.take_raw()))
    }
}

fn transform_body<'a>(input: &'a str, ss: &SyntaxSet) -> (String, Vec<&'a str>) {
    let mut body = String::with_capacity(input.len());
    let mut notes = Vec::new();

    for chunk in Chunks(input) {
        match chunk {
            Chunk::Code { lang, src } => {
                write!(body, "<pre><code>{}</code></pre>", highlight(ss, lang, src)).unwrap();
            }
            Chunk::Footnote(note) => {
                notes.push(note);
                let n = notes.len();
                write!(
                    body,
                    r##"<sup id="footnoteref-{n}"><a href="#footnote-{n}">{n}</a></sup>"##
                )
                .unwrap();
            }
            Chunk::Heading {
                open,
                id,
                inner,
                close,
            } => {
                write!(
                    body,
                    r##"{open}>{inner}<a class="anchor" href="#{id}" aria-label="Link to this section">§</a>{close}"##
                )
                .unwrap();
            }
            Chunk::Raw(text) => body.push_str(text),
        }
    }

    (body, notes)
}

fn render_post(input: &str, template: &str, ss: &SyntaxSet) -> String {
    let title = input
        .split_once("<h1>")
        .and_then(|(_, r)| r.split_once("</h1>"))
        .map_or("", |(t, _)| t.trim());
    let (mut body, notes) = transform_body(input, ss);

    if !notes.is_empty() {
        body.push_str(r#"<section class="footnotes"><h2>Notes</h2><ol>"#);
        for (n, text) in (1..).zip(notes) {
            write!(
                body,
                r##"<li id="footnote-{n}">{text} <a href="#footnoteref-{n}" aria-label="Back to text">↩</a></li>"##
            )
            .unwrap();
        }
        body.push_str("</ol></section>");
    }

    template
        .replace("{{title}}", &esc(title))
        .replace("{{body}}", body.trim_end())
}

fn main() -> io::Result<()> {
    let mut args = std::env::args().skip(1);
    let template_path = args.next().expect("usage: render_post <template> <input> <output>");
    let input_path = args.next().expect("usage: render_post <template> <input> <output>");
    let output_path = args.next().expect("usage: render_post <template> <input> <output>");

    let template = fs::read_to_string(template_path)?;
    let input = fs::read_to_string(input_path)?;
    let ss = SyntaxSet::load_defaults_newlines();
    let rendered = render_post(&input, &template, &ss);
    fs::write(output_path, rendered)
}
