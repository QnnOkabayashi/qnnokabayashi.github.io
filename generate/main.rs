use std::fmt::Write;
use std::path::Path;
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

fn write_redirect(out: &Path, from: &str, to: &str) -> io::Result<()> {
    let dir = out.join(from);
    fs::create_dir_all(&dir)?;
    let html = format!(
        r#"<!doctype html>
<meta charset="utf-8">
<link rel="canonical" href="/posts/{to}">
<meta http-equiv="refresh" content="0; url=../posts/{to}">
<a href="../posts/{to}">Redirecting…</a>
"#
    );
    fs::write(dir.join("index.html"), html)
}

fn write_redirects(out: &Path) -> io::Result<()> {
    write_redirect(
        out,
        "Safe-borrowing-across-FFI-with-Diplomat",
        "diplomat-borrowing.html",
    )?;
    write_redirect(out, "Google-Summer-of-Code-21-Work-Product", "gsoc-2021.html")?;
    for i in 0..=11 {
        write_redirect(out, &format!("Kanidm-{i}"), &format!("kanidm-{i}.html"))?;
    }
    Ok(())
}

fn copy_dir(src: &Path, dst: &Path, skip: &[&str]) -> io::Result<()> {
    fs::create_dir_all(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let name = entry.file_name();
        if name.as_encoded_bytes().starts_with(b".")
            || skip.iter().any(|&s| name == s)
        {
            continue;
        }
        let src_path = entry.path();
        let dst_path = dst.join(&name);
        if entry.file_type()?.is_dir() {
            copy_dir(&src_path, &dst_path, &[])?;
        } else {
            fs::copy(&src_path, &dst_path)?;
        }
    }
    Ok(())
}

fn main() -> io::Result<()> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap();
    let src = root.join("src");
    let out = root.join("out");

    match fs::remove_dir_all(&out) {
        Ok(()) => {}
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(e) => return Err(e),
    }
    copy_dir(&src, &out, &["posts", "post.html"])?;

    let out_posts = out.join("posts");
    fs::create_dir_all(&out_posts)?;

    let template = fs::read_to_string(src.join("post.html"))?;
    let ss = SyntaxSet::load_defaults_newlines();
    for entry in fs::read_dir(src.join("posts"))? {
        let path = entry?.path();
        if path.extension().and_then(|e| e.to_str()) != Some("html") {
            continue;
        }
        let input = fs::read_to_string(&path)?;
        let rendered = render_post(&input, &template, &ss);
        fs::write(out_posts.join(path.file_name().unwrap()), rendered)?;
    }

    write_redirects(&out)?;

    Ok(())
}
