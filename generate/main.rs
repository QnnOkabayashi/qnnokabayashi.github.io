use pulldown_cmark::{CodeBlockKind, Event, HeadingLevel, Options, Parser, Tag, TagEnd, html};
use std::collections::HashMap;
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

fn render_html(input: &str, template: &str, ss: &SyntaxSet) -> String {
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

fn slugify(s: &str) -> String {
    let mut out = String::new();
    let mut prev_dash = false;
    for ch in s.chars() {
        if ch == '\'' || ch == '’' {
            continue;
        }
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_lowercase());
            prev_dash = false;
        } else if !prev_dash && !out.is_empty() {
            out.push('-');
            prev_dash = true;
        }
    }
    while out.ends_with('-') {
        out.pop();
    }
    out
}

fn strip_single_paragraph<'s, 'a>(events: &'s [Event<'a>]) -> &'s [Event<'a>] {
    if events.len() >= 2
        && matches!(events.first(), Some(Event::Start(Tag::Paragraph)))
        && matches!(events.last(), Some(Event::End(TagEnd::Paragraph)))
        && !events[1..events.len() - 1]
            .iter()
            .any(|e| matches!(e, Event::Start(Tag::Paragraph)))
    {
        &events[1..events.len() - 1]
    } else {
        events
    }
}

fn render_markdown(
    input: &str,
    title: &str,
    date: &str,
    template: &str,
    ss: &SyntaxSet,
) -> String {
    let options = Options::ENABLE_FOOTNOTES
        | Options::ENABLE_HEADING_ATTRIBUTES
        | Options::ENABLE_STRIKETHROUGH
        | Options::ENABLE_TABLES;

    let mut main_events = Vec::new();
    let mut footnote_defs: HashMap<String, Vec<Event>> = HashMap::new();
    let mut parser = Parser::new_ext(input, options);

    while let Some(event) = parser.next() {
        if let Event::Start(Tag::FootnoteDefinition(label)) = event {
            let mut def = Vec::new();
            for inner in parser.by_ref() {
                if matches!(inner, Event::End(TagEnd::FootnoteDefinition)) {
                    break;
                }
                def.push(inner);
            }
            footnote_defs.insert(label.into_string(), def);
        } else {
            main_events.push(event);
        }
    }

    let mut transformed = Vec::with_capacity(main_events.len());
    let mut note_order: Vec<String> = Vec::new();
    let mut iter = main_events.into_iter();

    while let Some(event) = iter.next() {
        match event {
            Event::Start(Tag::CodeBlock(kind)) => {
                let lang = match kind {
                    CodeBlockKind::Fenced(l) => l.split_whitespace().next().unwrap_or("").to_string(),
                    CodeBlockKind::Indented => String::new(),
                };
                let mut code = String::new();
                for inner in iter.by_ref() {
                    match inner {
                        Event::End(TagEnd::CodeBlock) => break,
                        Event::Text(t) => code.push_str(&t),
                        _ => {}
                    }
                }
                let highlighted = highlight(ss, &lang, code.trim_end_matches('\n'));
                transformed.push(Event::Html(format!("<pre><code>{highlighted}</code></pre>\n").into()));
            }
            Event::Start(Tag::BlockQuote(_)) => {
                transformed.push(Event::Html("<aside>\n".into()));
            }
            Event::End(TagEnd::BlockQuote(_)) => {
                transformed.push(Event::Html("</aside>\n".into()));
            }
            Event::Start(Tag::Heading {
                level: level @ (HeadingLevel::H2 | HeadingLevel::H3),
                id,
                ..
            }) => {
                let mut inner_events = Vec::new();
                let mut plain = String::new();
                for inner in iter.by_ref() {
                    if matches!(inner, Event::End(TagEnd::Heading(_))) {
                        break;
                    }
                    match &inner {
                        Event::Text(t) | Event::Code(t) => plain.push_str(t),
                        _ => {}
                    }
                    inner_events.push(inner);
                }
                let slug = match id {
                    Some(s) => s.into_string(),
                    None => slugify(&plain),
                };
                let mut inner_html = String::new();
                html::push_html(&mut inner_html, inner_events.into_iter());
                let tag = if level == HeadingLevel::H2 { "h2" } else { "h3" };
                transformed.push(Event::Html(
                    format!(
                        r##"<{tag} id="{slug}">{inner_html}<a class="anchor" href="#{slug}" aria-label="Link to this section">§</a></{tag}>
"##
                    )
                    .into(),
                ));
            }
            Event::FootnoteReference(label) => {
                let n = match note_order.iter().position(|l| l == label.as_ref()) {
                    Some(idx) => idx + 1,
                    None => {
                        note_order.push(label.into_string());
                        note_order.len()
                    }
                };
                transformed.push(Event::Html(
                    format!(r##"<sup id="footnoteref-{n}"><a href="#footnote-{n}">{n}</a></sup>"##)
                        .into(),
                ));
            }
            other => transformed.push(other),
        }
    }

    let mut body = format!("<h1>{}</h1>\n<p class=\"muted\">{}</p>\n\n", esc(title), esc(date));
    html::push_html(&mut body, transformed.into_iter());

    if !note_order.is_empty() {
        body.push_str(r#"<section class="footnotes"><h2>Notes</h2><ol>"#);
        for (n, label) in (1..).zip(&note_order) {
            let mut note_html = String::new();
            if let Some(def) = footnote_defs.get(label) {
                html::push_html(&mut note_html, strip_single_paragraph(def).iter().cloned());
            }
            write!(
                body,
                r##"<li id="footnote-{n}">{note_html} <a href="#footnoteref-{n}" aria-label="Back to text">↩</a></li>"##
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
    let mode = args.next().expect("usage: render_post <html|md> ...");
    let template_path = args.next().expect("missing template path");
    let input_path = args.next().expect("missing input path");
    let output_path = args.next().expect("missing output path");

    let template = fs::read_to_string(template_path)?;
    let input = fs::read_to_string(input_path)?;
    let ss = SyntaxSet::load_defaults_newlines();

    let rendered = match mode.as_str() {
        "html" => render_html(&input, &template, &ss),
        "md" => {
            let title = args.next().expect("missing title");
            let date = args.next().expect("missing date");
            render_markdown(&input, &title, &date, &template, &ss)
        }
        _ => panic!("unknown mode: {mode}"),
    };
    fs::write(output_path, rendered)
}
