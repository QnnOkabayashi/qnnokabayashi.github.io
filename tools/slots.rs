use std::collections::{HashMap, HashSet};
use std::fs;

pub struct Slots {
    bodies: HashMap<String, String>,
    heads: Vec<String>,
}

impl Slots {
    pub fn parse_args(mut args: impl Iterator<Item = String>) -> Self {
        let mut bodies = HashMap::new();
        let mut heads = Vec::new();
        while let Some(flag) = args.next() {
            match flag.as_str() {
                "--slot" => {
                    let pair = args.next().expect("missing value after --slot");
                    let (name, path) = pair
                        .split_once('=')
                        .expect("--slot expects <name>=<path>");
                    let content = fs::read_to_string(path)
                        .unwrap_or_else(|e| panic!("failed to read slot {name} ({path}): {e}"));
                    bodies.insert(name.to_string(), content);
                }
                "--head" => {
                    let path = args.next().expect("missing value after --head");
                    let content = fs::read_to_string(&path)
                        .unwrap_or_else(|e| panic!("failed to read head ({path}): {e}"));
                    heads.push(content);
                }
                other => panic!("unexpected argument: {other}"),
            }
        }
        Self { bodies, heads }
    }

    pub fn apply_body(&self, input: &str) -> String {
        let mut out = String::with_capacity(input.len());
        let mut used = HashSet::new();
        let mut rest = input;

        while let Some(pos) = rest.find("<slot ") {
            let (before, after_start) = rest.split_at(pos);
            let Some((tag, after_tag)) = after_start.split_once("</slot>") else {
                panic!("unclosed <slot> tag");
            };
            let Some(name_start) = tag.find("name=\"") else {
                panic!("<slot> tag missing name attribute: {tag}");
            };
            let name_rest = &tag[name_start + 6..];
            let Some((name, _)) = name_rest.split_once('"') else {
                panic!("unterminated name attribute in <slot>: {tag}");
            };
            let replacement = self
                .bodies
                .get(name)
                .unwrap_or_else(|| panic!("unknown slot `{name}` (not declared in deps)"));
            used.insert(name);

            if before.ends_with("<p>") && after_tag.starts_with("</p>") {
                out.push_str(&before[..before.len() - 3]);
                out.push_str(replacement.trim_end());
                rest = &after_tag[4..];
            } else {
                out.push_str(before);
                out.push_str(replacement.trim_end());
                rest = after_tag;
            }
        }
        out.push_str(rest);

        for name in self.bodies.keys() {
            if !used.contains(name.as_str()) {
                panic!("unused slot dep `{name}` (no matching <slot name=\"{name}\"></slot>)");
            }
        }

        out
    }

    pub fn apply_head(&self, html: String) -> String {
        if self.heads.is_empty() {
            return html;
        }
        let mut extra = String::new();
        for h in &self.heads {
            extra.push_str(h.trim_end());
            extra.push('\n');
        }
        html.replacen("</head>", &format!("{extra}</head>"), 1)
    }
}
